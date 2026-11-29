//! Touch/keyboard -> X11 input via the XTEST extension (pure-Rust x11rb, no VNC).
//!
//! Touch model (direct, like a touchscreen mouse):
//!   tap / drag            left button at the finger
//!   long press (no move)  right click
//!   two-finger drag       mouse wheel
//!   hover (real mouse)    pointer move
//!   Back key              toggle the on-screen keyboard

use crate::keys;
use android_activity::input::{Axis, InputEvent, KeyAction, KeyEvent, Keycode, MotionAction, MotionEvent, ToolType};
use android_activity::{AndroidApp, InputStatus};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender, TryRecvError};
use std::sync::{Arc, Mutex};
use std::path::Path;
use std::time::{Duration, Instant};
use x11rb::connection::Connection;
use x11rb::protocol::xproto::{
    convert_selection, create_window, get_property, intern_atom, AtomEnum, CreateWindowAux, WindowClass, BUTTON_PRESS_EVENT, BUTTON_RELEASE_EVENT,
    KEY_PRESS_EVENT, KEY_RELEASE_EVENT, MOTION_NOTIFY_EVENT,
};
use x11rb::protocol::Event;
use x11rb::protocol::xtest::fake_input;
use x11rb::rust_connection::{DefaultStream, RustConnection};

/// Diagnostics: touch events received / pointer moves actually sent to X, per stats interval.
pub static EV_IN: AtomicU32 = AtomicU32::new(0);
pub static EV_OUT: AtomicU32 = AtomicU32::new(0);
/// Total input events ever received (never reset): lets the render loop leave its idle power-saving rate at once.
pub static ACTIVITY: AtomicU32 = AtomicU32::new(0);

const LONG_PRESS: Duration = Duration::from_millis(450);
const MOVE_SLOP: f32 = 14.0;
const SCROLL_STEP: f32 = 40.0;

enum Cmd {
    Motion(i16, i16),
    Button(u8, bool),
    Key(u8, bool),
    Text(String),
    GetClip,
}

/// Handle to the X input worker thread. Sending never blocks the Android main thread:
/// the worker connects to X, coalesces pointer motion and does all (possibly blocking) socket writes.
pub struct XInput {
    tx: Sender<Cmd>,
    ready: Arc<AtomicBool>,
    clip: Arc<Mutex<Option<String>>>,
}

impl XInput {
    pub fn start(sock: PathBuf) -> XInput {
        let (tx, rx) = channel::<Cmd>();
        let ready = Arc::new(AtomicBool::new(false));
        let r2 = ready.clone();
        let clip = Arc::new(Mutex::new(None));
        let c2 = clip.clone();
        std::thread::spawn(move || worker(sock, rx, r2, c2));
        XInput { tx, ready, clip }
    }

    /// Type text into the focused guest window (used to paste the Android clipboard).
    pub fn type_text(&self, s: String) {
        let _ = self.tx.send(Cmd::Text(s));
    }

    /// Ask the guest for its clipboard text; fetch it later with `take_clip`.
    pub fn request_clip(&self) {
        let _ = self.tx.send(Cmd::GetClip);
    }

    pub fn take_clip(&self) -> Option<String> {
        self.clip.lock().ok().and_then(|mut g| g.take())
    }

    pub fn ready(&self) -> bool {
        self.ready.load(Ordering::SeqCst)
    }

    fn motion(&self, x: f32, y: f32) {
        let _ = self.tx.send(Cmd::Motion(x as i16, y as i16));
    }
    fn button(&self, b: u8, down: bool) {
        let _ = self.tx.send(Cmd::Button(b, down));
    }
    fn click(&self, b: u8) {
        self.button(b, true);
        self.button(b, false);
    }
    pub fn key(&self, code: u8, down: bool) {
        let _ = self.tx.send(Cmd::Key(code, down));
    }
}

fn connect(sock: &Path) -> Option<(RustConnection, u32)> {
    let s = UnixStream::connect(sock).ok()?;
    let (stream, _) = DefaultStream::from_unix_stream(s).ok()?;
    let conn = RustConnection::connect_to_stream(stream, 0).ok()?;
    let root = conn.setup().roots[0].root;
    Some((conn, root))
}

fn worker(sock: PathBuf, rx: Receiver<Cmd>, ready: Arc<AtomicBool>, clip: Arc<Mutex<Option<String>>>) {
    let (conn, root) = loop {
        if let Some(c) = connect(&sock) {
            break c;
        }
        if let Err(TryRecvError::Disconnected) = rx.try_recv() {
            return;
        }
        std::thread::sleep(Duration::from_millis(500));
    };
    while rx.try_recv().is_ok() {} // drop input that piled up while connecting
    ready.store(true, Ordering::SeqCst);

    loop {
        let first = match rx.recv() {
            Ok(c) => c,
            Err(_) => break,
        };
        let mut batch = vec![first];
        while let Ok(c) = rx.try_recv() {
            batch.push(c);
        }
        // Keep only the last of consecutive pointer moves: the server never gets flooded.
        let mut out: Vec<Cmd> = Vec::with_capacity(batch.len());
        for c in batch {
            if matches!(c, Cmd::Motion(..)) && matches!(out.last(), Some(Cmd::Motion(..))) {
                out.pop();
            }
            out.push(c);
        }
        let mut had_motion = false;
        for c in out {
            match c {
                Cmd::Motion(x, y) => {
                    had_motion = true;
                    EV_OUT.fetch_add(1, Ordering::Relaxed);
                    let _ = fake_input(&conn, MOTION_NOTIFY_EVENT, 0, 0, root, x, y, 0);
                }
                Cmd::Button(b, down) => {
                    let t = if down { BUTTON_PRESS_EVENT } else { BUTTON_RELEASE_EVENT };
                    let _ = fake_input(&conn, t, b, 0, root, 0, 0, 0);
                }
                Cmd::Key(k, down) => {
                    let t = if down { KEY_PRESS_EVENT } else { KEY_RELEASE_EVENT };
                    let _ = fake_input(&conn, t, k, 0, root, 0, 0, 0);
                }
                Cmd::Text(s) => {
                    for (n, ch) in s.chars().enumerate() {
                        if let Some((k, shift)) = keys::ascii(ch) {
                            if shift {
                                let _ = fake_input(&conn, KEY_PRESS_EVENT, keys::X_SHIFT, 0, root, 0, 0, 0);
                            }
                            let _ = fake_input(&conn, KEY_PRESS_EVENT, k, 0, root, 0, 0, 0);
                            let _ = fake_input(&conn, KEY_RELEASE_EVENT, k, 0, root, 0, 0, 0);
                            if shift {
                                let _ = fake_input(&conn, KEY_RELEASE_EVENT, keys::X_SHIFT, 0, root, 0, 0, 0);
                            }
                        }
                        if n % 40 == 39 {
                            let _ = conn.flush();
                            std::thread::sleep(Duration::from_millis(15)); // let the focused app keep up
                        }
                    }
                }
                Cmd::GetClip => {
                    let text = read_selection(&conn, root).unwrap_or_default();
                    if let Ok(mut g) = clip.lock() {
                        *g = Some(text);
                    }
                }
            }
        }
        if conn.flush().is_err() {
            break;
        }
        if had_motion {
            std::thread::sleep(Duration::from_millis(3)); // at most ~300 pointer updates per second
        }
    }
    ready.store(false, Ordering::SeqCst);
}

/// Read the guest clipboard (CLIPBOARD, then PRIMARY = selected text) as UTF-8 text.
fn read_selection(conn: &RustConnection, root: u32) -> Option<String> {
    let win = conn.generate_id().ok()?;
    create_window(conn, 0, win, root, 0, 0, 1, 1, 0, WindowClass::INPUT_OUTPUT, 0, &CreateWindowAux::new()).ok()?;
    let utf8 = intern_atom(conn, false, b"UTF8_STRING").ok()?.reply().ok()?.atom;
    let prop = intern_atom(conn, false, b"ILHANPC_CLIP").ok()?.reply().ok()?.atom;
    let mut result = None;
    for name in [&b"CLIPBOARD"[..], &b"PRIMARY"[..]] {
        let sel = intern_atom(conn, false, name).ok()?.reply().ok()?.atom;
        convert_selection(conn, win, sel, utf8, prop, 0u32).ok()?;
        conn.flush().ok()?;
        let t0 = Instant::now();
        while t0.elapsed() < Duration::from_millis(600) {
            match conn.poll_for_event() {
                Ok(Some(Event::SelectionNotify(e))) => {
                    if e.property != 0 {
                        if let Ok(r) = get_property(conn, true, win, prop, AtomEnum::ANY, 0, 1 << 20).ok()?.reply() {
                            let t = String::from_utf8_lossy(&r.value).to_string();
                            if !t.is_empty() {
                                result = Some(t);
                            }
                        }
                    }
                    break;
                }
                Ok(Some(_)) => {}
                Ok(None) => std::thread::sleep(Duration::from_millis(5)),
                Err(_) => break,
            }
        }
        if result.is_some() {
            break;
        }
    }
    let _ = x11rb::protocol::xproto::destroy_window(conn, win);
    let _ = conn.flush();
    result
}

pub struct InputState {
    left_down: bool,
    finger_active: bool,
    moved: bool,
    down_at: Instant,
    start: (f32, f32),
    last_pos: (f32, f32),
    scroll_last_y: Option<f32>,
    scroll_acc: f32,
    shift_down: bool,
    wrapped_shift: bool,
    mouse_left: bool,
    mouse_right: bool,
}

impl InputState {
    pub fn new() -> Self {
        InputState {
            left_down: false,
            finger_active: false,
            moved: false,
            down_at: Instant::now(),
            start: (0.0, 0.0),
            last_pos: (0.0, 0.0),
            scroll_last_y: None,
            scroll_acc: 0.0,
            shift_down: false,
            wrapped_shift: false,
            mouse_left: false,
            mouse_right: false,
        }
    }

    /// Call once per loop iteration: fires the long-press right click.
    pub fn tick(&mut self, x: Option<&XInput>, scale: (f32, f32)) {
        if let Some(x) = x {
            if self.finger_active && self.left_down && !self.moved && self.down_at.elapsed() >= LONG_PRESS {
                x.button(1, false);
                self.left_down = false;
                x.motion(self.last_pos.0 * scale.0, self.last_pos.1 * scale.1);
                x.click(3);
            }
        }
    }
}

/// `scale` converts Android window pixels to guest screen pixels.
pub fn pump(app: &AndroidApp, st: &mut InputState, x: Option<&XInput>, scale: (f32, f32), osk: &mut crate::osk::Osk) {
    if let Ok(mut it) = app.input_events_iter() {
        loop {
            let more = it.next(|ev| match ev {
                InputEvent::MotionEvent(m) => {
                    motion(st, x, scale, m, osk);
                    InputStatus::Handled
                }
                InputEvent::KeyEvent(k) => key(osk, st, x, k),
                _ => InputStatus::Unhandled,
            });
            if !more {
                break;
            }
        }
    }
}

fn motion(st: &mut InputState, x: Option<&XInput>, sc: (f32, f32), m: &MotionEvent, osk: &mut crate::osk::Osk) {
    EV_IN.fetch_add(1, Ordering::Relaxed);
    ACTIVITY.fetch_add(1, Ordering::Relaxed);
    let n = m.pointer_count();
    let p0 = m.pointer_at_index(0);
    let (px, py) = (p0.x(), p0.y());
    let gx = px * sc.0;
    let gy = py * sc.1;

    // The on-screen keyboard gets its touches first.
    let act = match m.action() {
        MotionAction::Down => Some(0u8),
        MotionAction::Move => Some(1u8),
        MotionAction::Up | MotionAction::Cancel => Some(2u8),
        _ => None,
    };
    if let Some(a) = act {
        if osk.touch(a, gx, gy, x) {
            return;
        }
    } else if osk.captured() {
        return; // extra fingers while typing
    }
    let Some(x) = x else { return };

    // A real (USB / Bluetooth) mouse behaves like on a PC: hover moves, left/right buttons, wheel.
    if matches!(p0.tool_type(), ToolType::Mouse) {
        mouse(st, x, gx, gy, m);
        return;
    }

    match m.action() {
        MotionAction::Down => {
            st.finger_active = true;
            st.moved = false;
            st.start = (px, py);
            st.last_pos = (px, py);
            st.down_at = Instant::now();
            x.motion(gx, gy);
            x.button(1, true);
            st.left_down = true;
        }
        MotionAction::PointerDown if n >= 2 => {
            // Second finger: switch to wheel mode and release the left button.
            if st.left_down {
                x.button(1, false);
                st.left_down = false;
            }
            st.moved = true;
            let p1 = m.pointer_at_index(1);
            st.scroll_last_y = Some((py + p1.y()) / 2.0);
            st.scroll_acc = 0.0;
        }
        MotionAction::Move => {
            if n >= 2 {
                let p1 = m.pointer_at_index(1);
                let y = (py + p1.y()) / 2.0;
                if let Some(last) = st.scroll_last_y {
                    st.scroll_acc += y - last;
                    while st.scroll_acc <= -SCROLL_STEP {
                        x.click(5); // fingers up -> scroll down
                        st.scroll_acc += SCROLL_STEP;
                    }
                    while st.scroll_acc >= SCROLL_STEP {
                        x.click(4);
                        st.scroll_acc -= SCROLL_STEP;
                    }
                }
                st.scroll_last_y = Some(y);
            } else if st.finger_active {
                let d = ((px - st.start.0).powi(2) + (py - st.start.1).powi(2)).sqrt();
                if d > MOVE_SLOP {
                    st.moved = true;
                }
                st.last_pos = (px, py);
                if st.left_down {
                    x.motion(gx, gy);
                }
            }
        }
        MotionAction::PointerUp => {
            if n <= 2 {
                st.scroll_last_y = None;
            }
        }
        MotionAction::Up | MotionAction::Cancel => {
            if st.left_down {
                x.motion(gx, gy);
                x.button(1, false);
            }
            st.left_down = false;
            st.finger_active = false;
            st.scroll_last_y = None;
        }
        MotionAction::HoverMove => x.motion(gx, gy),
        _ => {}
    }
}

fn mouse(st: &mut InputState, x: &XInput, gx: f32, gy: f32, m: &MotionEvent) {
    x.motion(gx, gy);
    if matches!(m.action(), MotionAction::Scroll) {
        let p = m.pointer_at_index(0);
        let (v, h) = (p.axis_value(Axis::Vscroll), p.axis_value(Axis::Hscroll));
        let steps = |a: f32| (a.abs().ceil() as u32).clamp(0, 6);
        for _ in 0..steps(v) {
            x.click(if v > 0.0 { 4 } else { 5 }); // wheel up = button 4, down = 5
        }
        for _ in 0..steps(h) {
            x.click(if h > 0.0 { 7 } else { 6 });
        }
        return;
    }
    let bs = m.button_state();
    let (l, r) = (bs.primary(), bs.secondary());
    if l != st.mouse_left {
        x.button(1, l);
        st.mouse_left = l;
    }
    if r != st.mouse_right {
        x.button(3, r);
        st.mouse_right = r;
    }
}

fn key(osk: &mut crate::osk::Osk, st: &mut InputState, x: Option<&XInput>, k: &KeyEvent) -> InputStatus {
    let code = k.key_code();
    let down = match k.action() {
        KeyAction::Down => true,
        KeyAction::Up => false,
        _ => return InputStatus::Unhandled,
    };

    if code == Keycode::Back {
        if down {
            osk.toggle();
        }
        return InputStatus::Handled;
    }

    let Some(x) = x else { return InputStatus::Unhandled };
    let Some((xk, needs_shift)) = keys::map(code) else {
        return InputStatus::Unhandled;
    };

    if code == Keycode::ShiftLeft || code == Keycode::ShiftRight {
        st.shift_down = down;
    }

    // Soft keyboards report capitals as the key + SHIFT meta, without separate shift key events.
    let meta_shift = k.meta_state().shift_on() && !st.shift_down;
    if (meta_shift || needs_shift) && !st.shift_down {
        if down {
            x.key(keys::X_SHIFT, true);
            x.key(xk, true);
            x.key(xk, false);
            x.key(keys::X_SHIFT, false);
            st.wrapped_shift = true;
        } else {
            st.wrapped_shift = false; // matching Up is swallowed
        }
        return InputStatus::Handled;
    }
    if !down && st.wrapped_shift {
        st.wrapped_shift = false;
        return InputStatus::Handled;
    }
    x.key(xk, down);
    InputStatus::Handled
}
