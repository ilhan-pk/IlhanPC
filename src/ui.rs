//! Status screen shown while the desktop is not up: a scrolling text log, progress bar and COPY / RETRY buttons.
//! Text is drawn from an embedded 8x8 bitmap font straight into the ANativeWindow buffer (no Java, no UI toolkit).

use crate::boot::{self, Shared};
use android_activity::input::{InputEvent, MotionAction};
use android_activity::{AndroidApp, InputStatus};
use font8x8::legacy::BASIC_LEGACY;
use ndk_sys::{ANativeWindow, ANativeWindow_Buffer, ANativeWindow_lock, ANativeWindow_setBuffersGeometry, ANativeWindow_unlockAndPost};
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

const fn rgb(r: u32, g: u32, b: u32) -> u32 {
    0xFF00_0000 | (b << 16) | (g << 8) | r
}
const BG: u32 = rgb(0x1e, 0x1e, 0x2e);
const PANEL: u32 = rgb(0x31, 0x32, 0x44);
const TEXT: u32 = rgb(0xcd, 0xd6, 0xf4);
const DIM: u32 = rgb(0x93, 0x99, 0xb2);
const BLUE: u32 = rgb(0x89, 0xb4, 0xfa);
const GREEN: u32 = rgb(0xa6, 0xe3, 0xa1);
const RED: u32 = rgb(0xf3, 0x8b, 0xa8);
const YELLOW: u32 = rgb(0xf9, 0xe2, 0xaf);
const BTN: u32 = rgb(0x45, 0x47, 0x5a);

#[derive(Copy, Clone, Default)]
struct Rect {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
}
impl Rect {
    fn hit(&self, px: f32, py: f32) -> bool {
        px >= self.x as f32 && px < (self.x + self.w) as f32 && py >= self.y as f32 && py < (self.y + self.h) as f32
    }
}

pub enum Action {
    None,
    Copy,
    Retry,
    Storage,
}

pub struct StatusUi {
    scroll: usize,
    drag_last: Option<f32>,
    down: Option<(f32, f32)>,
    moved: bool,
    copy_btn: Rect,
    retry_btn: Rect,
    storage_btn: Rect,
    line_h: f32,
    geom_set: bool,
    toast: Option<(String, Instant)>,
}

impl StatusUi {
    pub fn new() -> Self {
        StatusUi {
            scroll: 0,
            drag_last: None,
            down: None,
            moved: false,
            copy_btn: Rect::default(),
            retry_btn: Rect::default(),
            storage_btn: Rect::default(),
            line_h: 30.0,
            geom_set: false,
            toast: None,
        }
    }

    pub fn reset_geometry(&mut self) {
        self.geom_set = false;
    }

    pub fn toast(&mut self, s: impl Into<String>) {
        self.toast = Some((s.into(), Instant::now()));
    }

    /// Touch handling for the status screen: drag = scroll the log, tap = buttons.
    pub fn handle(&mut self, app: &AndroidApp, error: bool) -> Action {
        let mut action = Action::None;
        if let Ok(mut it) = app.input_events_iter() {
            loop {
                let more = it.next(|ev| {
                    if let InputEvent::MotionEvent(m) = ev {
                        let p = m.pointer_at_index(0);
                        let (x, y) = (p.x(), p.y());
                        match m.action() {
                            MotionAction::Down => {
                                self.down = Some((x, y));
                                self.drag_last = Some(y);
                                self.moved = false;
                            }
                            MotionAction::Move => {
                                if let (Some(last), Some(d)) = (self.drag_last, self.down) {
                                    if (y - d.1).abs() > 16.0 {
                                        self.moved = true;
                                    }
                                    let n = ((y - last) / self.line_h) as i32;
                                    if n != 0 {
                                        // Dragging down shows older lines.
                                        self.scroll = (self.scroll as i32 + n).max(0) as usize;
                                        self.drag_last = Some(last + n as f32 * self.line_h);
                                    }
                                }
                            }
                            MotionAction::Up => {
                                if !self.moved {
                                    if self.copy_btn.hit(x, y) {
                                        action = Action::Copy;
                                    } else if error && self.retry_btn.hit(x, y) {
                                        action = Action::Retry;
                                    } else if self.storage_btn.hit(x, y) {
                                        action = Action::Storage;
                                    }
                                }
                                self.down = None;
                                self.drag_last = None;
                            }
                            MotionAction::Cancel => {
                                self.down = None;
                                self.drag_last = None;
                            }
                            _ => {}
                        }
                        InputStatus::Handled
                    } else {
                        InputStatus::Unhandled
                    }
                });
                if !more {
                    break;
                }
            }
        }
        action
    }

    pub unsafe fn draw(&mut self, win: *mut ANativeWindow, sh: &Shared) {
        if !self.geom_set {
            ANativeWindow_setBuffersGeometry(win, 0, 0, 1); // native size, RGBA_8888
            self.geom_set = true;
        }
        let mut buf: ANativeWindow_Buffer = std::mem::zeroed();
        if ANativeWindow_lock(win, &mut buf, std::ptr::null_mut()) != 0 {
            return;
        }
        let mut c = Canvas { px: buf.bits as *mut u32, stride: buf.stride as usize, w: buf.width as i32, h: buf.height as i32 };

        let phase = sh.phase.load(Ordering::SeqCst);
        let progress = sh.progress.load(Ordering::SeqCst);
        let error = phase == boot::PH_ERROR;

        let s = ((c.h / 320).max(2)) as i32; // font scale
        let cell = 8 * s;
        let lh = cell + s * 2;
        self.line_h = lh as f32;
        let margin = cell;
        c.fill(0, 0, c.w, c.h, BG);

        // ---- header ----
        let mut y = s * 2;
        c.text(margin, y, s, &format!("IlhanPC  -  {} {} + Xfce", boot::distro_title(), boot::ALPINE_ARCH), BLUE);
        y += lh;
        let (status, col) = match phase {
            boot::PH_INIT => ("Starting...".to_string(), YELLOW),
            boot::PH_EXTRACT => ("Unpacking the Linux system...".to_string(), YELLOW),
            boot::PH_INSTALL => (format!("Setting up the desktop... {progress}%  (first run, needs internet)"), YELLOW),
            boot::PH_START => ("Starting desktop...".to_string(), GREEN),
            boot::PH_RUN => ("Waiting for the desktop screen...".to_string(), GREEN),
            _ => ("ERROR - see the log below. Tap COPY to copy it.".to_string(), RED),
        };
        c.text(margin, y, s, &status, col);
        y += lh;
        let frac = match phase {
            boot::PH_INIT => 0.01,
            boot::PH_EXTRACT => 0.05,
            boot::PH_INSTALL => progress as f32 / 100.0,
            boot::PH_ERROR => 1.0,
            _ => 1.0,
        };
        let bw = c.w - margin * 2;
        let bh = (s * 3).max(6);
        c.fill(margin, y, bw, bh, PANEL);
        c.fill(margin, y, (bw as f32 * frac) as i32, bh, if error { RED } else { BLUE });
        y += bh + s * 3;
        let log_top = y;

        // ---- footer buttons ----
        let btn_h = lh + s * 4;
        let foot_y = c.h - btn_h - s * 2;
        self.copy_btn = Rect { x: margin, y: foot_y, w: cell * 10, h: btn_h };
        c.fill(self.copy_btn.x, self.copy_btn.y, self.copy_btn.w, self.copy_btn.h, BTN);
        c.text(self.copy_btn.x + cell, foot_y + s * 2, s, "COPY LOG", TEXT);
        if error {
            self.retry_btn = Rect { x: margin + cell * 11, y: foot_y, w: cell * 8, h: btn_h };
            c.fill(self.retry_btn.x, self.retry_btn.y, self.retry_btn.w, self.retry_btn.h, BTN);
            c.text(self.retry_btn.x + cell, foot_y + s * 2, s, "RETRY", GREEN);
        }
        self.storage_btn = Rect { x: c.w - margin - cell * 12, y: foot_y, w: cell * 12, h: btn_h };
        c.fill(self.storage_btn.x, self.storage_btn.y, self.storage_btn.w, self.storage_btn.h, BTN);
        c.text(self.storage_btn.x + cell, foot_y + s * 2, s, "STORAGE", YELLOW);
        if let Some((msg, at)) = &self.toast {
            if at.elapsed() < Duration::from_millis(3000) {
                c.text(margin + cell * 20, foot_y + s * 2, s, msg, YELLOW);
            } else {
                self.toast = None;
            }
        }

        // ---- log ----
        let log_h = foot_y - log_top - s * 2;
        let rows = (log_h / lh).max(1) as usize;
        let cols = ((c.w - margin * 2) / cell).max(10) as usize;
        c.fill(margin / 2, log_top - s, c.w - margin, log_h + s * 2, PANEL);

        let need = rows + self.scroll;
        let mut out: Vec<(String, u32)> = Vec::new(); // newest first
        {
            let lines = sh.lines.lock().unwrap();
            'outer: for l in lines.iter().rev() {
                let lower = l.to_lowercase();
                let color = if l.starts_with("ERROR") || lower.contains("error") || lower.contains("fatal") || lower.contains("failed") {
                    RED
                } else if l.starts_with("$ ") {
                    BLUE
                } else if l.starts_with("found") || l.contains("finished") || l.contains("unpacked") {
                    GREEN
                } else {
                    TEXT
                };
                let chars: Vec<char> = l.chars().collect();
                let chunks: Vec<String> = if chars.is_empty() {
                    vec![String::new()]
                } else {
                    chars.chunks(cols).map(|ch| ch.iter().collect()).collect()
                };
                for ch in chunks.into_iter().rev() {
                    out.push((ch, color));
                    if out.len() >= need {
                        break 'outer;
                    }
                }
            }
        }
        let skip = self.scroll.min(out.len().saturating_sub(rows));
        self.scroll = skip;
        let end = (skip + rows).min(out.len());
        let visible = &out[skip..end];
        let mut ly = log_top + s;
        for (line, color) in visible.iter().rev() {
            c.text(margin, ly, s, line, *color);
            ly += lh;
        }
        if skip > 0 {
            c.text(c.w - margin - cell * 14, log_top + s, s, "-- scrolled --", DIM);
        }

        ANativeWindow_unlockAndPost(win);
    }
}

/// Ubuntu 24.04 has no 32-bit x86 image.
const UBUNTU_AVAILABLE: bool = !cfg!(target_arch = "x86");

/// The system the user picks on the first start.
#[derive(Copy, Clone, PartialEq)]
pub enum Choice {
    Alpine,
    Ubuntu,
}

/// First-start screen: two big buttons, Alpine Linux or Ubuntu.
pub struct ChooserUi {
    alpine_btn: Rect,
    ubuntu_btn: Rect,
    geom_set: bool,
    note: Option<Instant>,
}

impl ChooserUi {
    pub fn new() -> Self {
        ChooserUi { alpine_btn: Rect::default(), ubuntu_btn: Rect::default(), geom_set: false, note: None }
    }

    pub fn reset_geometry(&mut self) {
        self.geom_set = false;
    }

    /// Returns the choice when a button is tapped.
    pub fn handle(&mut self, app: &AndroidApp) -> Option<Choice> {
        let mut choice = None;
        if let Ok(mut it) = app.input_events_iter() {
            loop {
                let more = it.next(|ev| {
                    if let InputEvent::MotionEvent(m) = ev {
                        if let MotionAction::Up = m.action() {
                            let p = m.pointer_at_index(0);
                            let (x, y) = (p.x(), p.y());
                            if self.alpine_btn.hit(x, y) {
                                choice = Some(Choice::Alpine);
                            } else if self.ubuntu_btn.hit(x, y) {
                                if UBUNTU_AVAILABLE {
                                    choice = Some(Choice::Ubuntu);
                                } else {
                                    self.note = Some(Instant::now());
                                }
                            }
                        }
                        InputStatus::Handled
                    } else {
                        InputStatus::Unhandled
                    }
                });
                if !more {
                    break;
                }
            }
        }
        choice
    }

    pub unsafe fn draw(&mut self, win: *mut ANativeWindow) {
        if !self.geom_set {
            ANativeWindow_setBuffersGeometry(win, 0, 0, 1); // native size, RGBA_8888
            self.geom_set = true;
        }
        let mut buf: ANativeWindow_Buffer = std::mem::zeroed();
        if ANativeWindow_lock(win, &mut buf, std::ptr::null_mut()) != 0 {
            return;
        }
        let mut c = Canvas { px: buf.bits as *mut u32, stride: buf.stride as usize, w: buf.width as i32, h: buf.height as i32 };
        let s = ((c.h / 320).max(2)) as i32;
        let cell = 8 * s;
        let lh = cell + s * 2;
        let margin = cell * 2;
        c.fill(0, 0, c.w, c.h, BG);

        let mut y = margin;
        c.text(margin, y, s + 1, "Choose your Linux", BLUE);
        y += lh + s * 6;
        c.text(margin, y, s, "Tap one to download and set it up. This is asked only once.", DIM);
        y += lh + s * 6;

        let bw = c.w - margin * 2;
        let bh = lh * 3 + s * 8;
        let pad = cell;

        self.alpine_btn = Rect { x: margin, y, w: bw, h: bh };
        c.fill(margin, y, bw, bh, PANEL);
        c.text(margin + pad, y + s * 3, s, "Alpine Linux 3.24    (recommended)", GREEN);
        c.text(margin + pad, y + s * 3 + lh, s, "Small, fast and light on storage. Best for most phones.", TEXT);
        c.text(margin + pad, y + s * 3 + lh * 2, s, "Chromium browser can be added from the menu.", DIM);
        y += bh + s * 6;

        self.ubuntu_btn = Rect { x: margin, y, w: bw, h: bh };
        c.fill(margin, y, bw, bh, PANEL);
        if UBUNTU_AVAILABLE {
            c.text(margin + pad, y + s * 3, s, "Ubuntu 24.04 LTS", YELLOW);
            c.text(margin + pad, y + s * 3 + lh, s, "Familiar Ubuntu with apt. Larger download, a bit slower.", TEXT);
            c.text(margin + pad, y + s * 3 + lh * 2, s, "No web browser included yet.", DIM);
        } else {
            c.text(margin + pad, y + s * 3, s, "Ubuntu 24.04 LTS", DIM);
            c.text(margin + pad, y + s * 3 + lh, s, "Not available on 32-bit x86 phones.", RED);
        }
        y += bh + s * 6;

        c.text(margin, y, s, "Needs internet. The first setup takes several minutes.", DIM);
        y += lh;
        c.text(margin, y, s, "To change the system later, clear the app data in Android.", DIM);
        if let Some(t) = self.note {
            if t.elapsed() < Duration::from_millis(3000) {
                y += lh + s * 4;
                c.text(margin, y, s, "Ubuntu cannot run on this phone. Choose Alpine Linux.", RED);
            } else {
                self.note = None;
            }
        }
        ANativeWindow_unlockAndPost(win);
    }
}

pub struct Canvas {
    pub px: *mut u32,
    pub stride: usize,
    pub w: i32,
    pub h: i32,
}

impl Canvas {
    pub unsafe fn fill(&mut self, x: i32, y: i32, w: i32, h: i32, color: u32) {
        let x0 = x.max(0);
        let x1 = (x + w).min(self.w);
        let y0 = y.max(0);
        let y1 = (y + h).min(self.h);
        if x1 <= x0 {
            return;
        }
        for yy in y0..y1 {
            let row = std::slice::from_raw_parts_mut(self.px.add(yy as usize * self.stride + x0 as usize), (x1 - x0) as usize);
            row.fill(color);
        }
    }

    pub unsafe fn text(&mut self, x: i32, y: i32, s: i32, text: &str, color: u32) {
        let mut cx = x;
        for ch in text.chars() {
            if cx + 8 * s > self.w {
                break;
            }
            let idx = if (ch as u32) < 128 { ch as usize } else { b'?' as usize };
            let glyph = BASIC_LEGACY[idx];
            for (row, bits) in glyph.iter().enumerate() {
                for col in 0..8 {
                    if (bits >> col) & 1 == 1 {
                        self.fill(cx + col * s, y + row as i32 * s, s, s, color);
                    }
                }
            }
            cx += 8 * s;
        }
    }
}

fn jni_run<R>(
    app: &AndroidApp,
    f: impl FnOnce(&mut jni::JNIEnv, &jni::objects::JObject) -> jni::errors::Result<R>,
) -> Result<R, String> {
    let vm = unsafe { jni::JavaVM::from_raw(app.vm_as_ptr() as *mut jni::sys::JavaVM) }.map_err(|e| e.to_string())?;
    let mut env = vm.attach_current_thread().map_err(|e| e.to_string())?;
    let activity = unsafe { jni::objects::JObject::from_raw(app.activity_as_ptr() as jni::sys::jobject) };
    let r = f(&mut env, &activity);
    if r.is_err() {
        let _ = env.exception_clear();
    }
    r.map_err(|e| e.to_string())
}

/// Copy text to the Android clipboard through JNI (ClipboardManager.setPrimaryClip).
pub fn copy_to_clipboard(app: &AndroidApp, text: &str) -> Result<(), String> {
    use jni::objects::JValue;
    jni_run(app, |env, activity| {
        let name = env.new_string("clipboard")?;
        let cm = env
            .call_method(activity, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;", &[JValue::Object(&name)])?
            .l()?;
        let label = env.new_string("IlhanPC")?;
        let body = env.new_string(text)?;
        let clip = env
            .call_static_method(
                "android/content/ClipData",
                "newPlainText",
                "(Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Landroid/content/ClipData;",
                &[JValue::Object(&label), JValue::Object(&body)],
            )?
            .l()?;
        env.call_method(&cm, "setPrimaryClip", "(Landroid/content/ClipData;)V", &[JValue::Object(&clip)])?;
        Ok(())
    })
}

/// Read the text on the Android clipboard (empty string if there is none).
pub fn paste_from_clipboard(app: &AndroidApp) -> Result<String, String> {
    use jni::objects::{JObject, JString, JValue};
    jni_run(app, |env, activity| {
        let name = env.new_string("clipboard")?;
        let cm = env
            .call_method(activity, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;", &[JValue::Object(&name)])?
            .l()?;
        let clip = env.call_method(&cm, "getPrimaryClip", "()Landroid/content/ClipData;", &[])?.l()?;
        if clip.is_null() {
            return Ok(String::new());
        }
        let count = env.call_method(&clip, "getItemCount", "()I", &[])?.i()?;
        if count < 1 {
            return Ok(String::new());
        }
        let item = env.call_method(&clip, "getItemAt", "(I)Landroid/content/ClipData$Item;", &[JValue::Int(0)])?.l()?;
        let ctx: JObject = unsafe { JObject::from_raw(activity.as_raw()) };
        let cs = env
            .call_method(&item, "coerceToText", "(Landroid/content/Context;)Ljava/lang/CharSequence;", &[JValue::Object(&ctx)])?
            .l()?;
        if cs.is_null() {
            return Ok(String::new());
        }
        let st = env.call_method(&cs, "toString", "()Ljava/lang/String;", &[])?.l()?;
        let js = JString::from(st);
        let r: String = env.get_string(&js)?.into();
        Ok(r)
    })
}

/// True if the app may read/write shared storage (All-files access on Android 11+, legacy permission before).
pub fn storage_granted(app: &AndroidApp) -> bool {
    use jni::objects::JValue;
    jni_run(app, |env, activity| match env.call_static_method("android/os/Environment", "isExternalStorageManager", "()Z", &[]) {
        Ok(v) => v.z(),
        Err(_) => {
            let _ = env.exception_clear();
            let perm = env.new_string("android.permission.WRITE_EXTERNAL_STORAGE")?;
            let r = env
                .call_method(activity, "checkSelfPermission", "(Ljava/lang/String;)I", &[JValue::Object(&perm)])?
                .i()?;
            Ok(r == 0)
        }
    })
    .unwrap_or(false)
}

/// Open the system page where the user grants storage access (or ask for the legacy permission on Android 10-).
pub fn open_storage_settings(app: &AndroidApp) -> Result<(), String> {
    use jni::objects::{JObject, JValue};
    jni_run(app, |env, activity| {
        let sdk = env.get_static_field("android/os/Build$VERSION", "SDK_INT", "I")?.i()?;
        if sdk >= 30 {
            let action = env.new_string("android.settings.MANAGE_APP_ALL_FILES_ACCESS_PERMISSION")?;
            let intent = env.new_object("android/content/Intent", "(Ljava/lang/String;)V", &[JValue::Object(&action)])?;
            let pkg = env.new_string("package:dev.ilhan.pc")?;
            let uri = env
                .call_static_method("android/net/Uri", "parse", "(Ljava/lang/String;)Landroid/net/Uri;", &[JValue::Object(&pkg)])?
                .l()?;
            env.call_method(&intent, "setData", "(Landroid/net/Uri;)Landroid/content/Intent;", &[JValue::Object(&uri)])?;
            env.call_method(activity, "startActivity", "(Landroid/content/Intent;)V", &[JValue::Object(&intent)])?;
        } else {
            let cls = env.find_class("java/lang/String")?;
            let arr = env.new_object_array(2, &cls, JObject::null())?;
            let a = env.new_string("android.permission.READ_EXTERNAL_STORAGE")?;
            let b = env.new_string("android.permission.WRITE_EXTERNAL_STORAGE")?;
            env.set_object_array_element(&arr, 0, &a)?;
            env.set_object_array_element(&arr, 1, &b)?;
            env.call_method(activity, "requestPermissions", "([Ljava/lang/String;I)V", &[JValue::Object(&arr), JValue::Int(1)])?;
        }
        Ok(())
    })
}
