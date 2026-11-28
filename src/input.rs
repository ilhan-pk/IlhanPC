//! Touch/keyboard -> X11 input via the XTEST extension (pure-Rust x11rb, no VNC).
//!
//! Touch model (direct, like a touchscreen mouse):
//!   tap / drag            left button at the finger
//!   long press (no move)  right click
//!   two-finger drag       mouse wheel
//!   hover (real mouse)    pointer move
//!   Back key              toggle the on-screen keyboard

use crate::keys;
use android_activity::input::{InputEvent, KeyAction, KeyEvent, Keycode, MotionAction, MotionEvent};
use android_activity::{AndroidApp, InputStatus};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::{Duration, Instant};
use x11rb::connection::Connection;
use x11rb::protocol::xproto::{BUTTON_PRESS_EVENT, BUTTON_RELEASE_EVENT, KEY_PRESS_EVENT, KEY_RELEASE_EVENT, MOTION_NOTIFY_EVENT};
use x11rb::protocol::xtest::fake_input;
use x11rb::rust_connection::{DefaultStream, RustConnection};

const LONG_PRESS: Duration = Duration::from_millis(450);
const MOVE_SLOP: f32 = 14.0;
const SCROLL_STEP: f32 = 40.0;

pub struct XInput {
    conn: RustConnection,
    root: u32,
}

impl XInput {
    pub fn connect(sock: &Path) -> Option<XInput> {
        let s = UnixStream::connect(sock).ok()?;
        let (stream, _) = DefaultStream::from_unix_stream(s).ok()?;
        let conn = RustConnection::connect_to_stream(stream, 0).ok()?;
        let root = conn.setup().roots[0].root;
        Some(XInput { conn, root })
    }

    fn send(&self, t: u8, detail: u8, x: i16, y: i16) {
        let _ = fake_input(&self.conn, t, detail, 0, self.root, x, y, 0);
        let _ = self.conn.flush();
    }
    fn motion(&self, x: f32, y: f32) {
        self.send(MOTION_NOTIFY_EVENT, 0, x as i16, y as i16);
    }
    fn button(&self, b: u8, down: bool) {
        self.send(if down { BUTTON_PRESS_EVENT } else { BUTTON_RELEASE_EVENT }, b, 0, 0);
    }
    fn click(&self, b: u8) {
        self.button(b, true);
        self.button(b, false);
    }
    pub fn key(&self, code: u8, down: bool) {
        self.send(if down { KEY_PRESS_EVENT } else { KEY_RELEASE_EVENT }, code, 0, 0);
    }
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
