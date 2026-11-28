//! IlhanPC: Alpine Linux 3.24 aarch64 + Xfce runner. Pure Rust on the NDK (android-activity NativeActivity).

mod boot;
mod fb;
mod input;
mod keys;
mod ui;

use android_activity::{AndroidApp, MainEvent, PollEvent};
use log::LevelFilter;
use ndk::native_window::NativeWindow;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};

const FRAME: Duration = Duration::from_millis(16); // desktop: up to ~60 fps, unchanged frames are skipped
const STATUS_FRAME: Duration = Duration::from_millis(100); // status/log screen

#[no_mangle]
fn android_main(app: AndroidApp) {
    android_logger::init_once(android_logger::Config::default().with_max_level(LevelFilter::Info).with_tag("IlhanPC"));

    let shared = Arc::new(boot::Shared::default());
    let paths = match boot::Paths::new(&app) {
        Ok(p) => Some(p),
        Err(e) => {
            shared.log(format!("ERROR: {e}"));
            shared.phase.store(boot::PH_ERROR, Ordering::SeqCst);
            None
        }
    };
    if let Some(p) = &paths {
        let (a, p, s) = (app.clone(), p.clone(), shared.clone());
        std::thread::spawn(move || boot::boot(a, p, s));
    }

    let mut window: Option<NativeWindow> = None;
    let mut fb: Option<fb::Fb> = None;
    let mut xin: Option<input::XInput> = None;
    let mut inp = input::InputState::new();
    let mut status = ui::StatusUi::new();
    let mut running = true;
    let mut last_draw = Instant::now() - FRAME;
    let mut last_try = Instant::now() - Duration::from_secs(1);
    let mut bound = false;
    let mut was_desktop = false;

    while running {
        app.poll_events(Some(Duration::from_millis(8)), |ev| {
            if let PollEvent::Main(m) = ev {
                match m {
                    MainEvent::InitWindow { .. } => {
                        window = app.native_window();
                        if let Some(w) = &window {
                            *shared.screen.lock().unwrap() = Some((w.width() as u32, w.height() as u32));
                        }
                        bound = false;
                        status.reset_geometry();
                    }
                    MainEvent::TerminateWindow { .. } => {
                        window = None;
                        bound = false;
                    }
                    MainEvent::Destroy => running = false,
                    _ => {}
                }
            }
        });

        let phase = shared.phase.load(Ordering::SeqCst);

        // Connect to the guest X server (input) and its framebuffer once the desktop is starting.
        if phase == boot::PH_RUN && last_try.elapsed() > Duration::from_millis(500) {
            last_try = Instant::now();
            if let Some(p) = &paths {
                if xin.is_none() {
                    xin = input::XInput::connect(&p.x_socket());
                    if xin.is_some() {
                        shared.log("Connected to the X server (input ready)");
                    }
                }
                if fb.is_none() {
                    fb = fb::Fb::open(&p.xvfb_fb());
                    if let Some(f) = &fb {
                        shared.log(format!("Desktop framebuffer ready: {}x{}", f.w, f.h));
                    }
                    bound = false;
                }
            }
        }
        if phase != boot::PH_RUN {
            // Desktop stopped or retrying: drop stale connections.
            if fb.is_some() || xin.is_some() {
                fb = None;
                xin = None;
            }
        }

        let desktop = phase == boot::PH_RUN && fb.is_some();
        if desktop != was_desktop {
            was_desktop = desktop;
            bound = false;
            status.reset_geometry();
        }

        if desktop {
            let scale = match (&window, &fb) {
                (Some(w), Some(f)) => (f.w as f32 / w.width().max(1) as f32, f.h as f32 / w.height().max(1) as f32),
                _ => (1.0, 1.0),
            };
            inp.tick(xin.as_ref(), scale);
            input::pump(&app, &mut inp, xin.as_ref(), scale);
        } else {
            match status.handle(&app, phase == boot::PH_ERROR) {
                ui::Action::Copy => {
                    let text = shared.text();
                    match ui::copy_to_clipboard(&app, &text) {
                        Ok(()) => status.toast("Copied!"),
                        Err(e) => {
                            shared.log(format!("copy failed: {e}"));
                            status.toast("Copy failed");
                        }
                    }
                }
                ui::Action::Retry => {
                    if let Some(p) = &paths {
                        shared.log("--- retry ---");
                        let (a, p, s) = (app.clone(), p.clone(), shared.clone());
                        std::thread::spawn(move || boot::boot(a, p, s));
                    }
                }
                ui::Action::None => {}
            }
        }

        let interval = if desktop { FRAME } else { STATUS_FRAME };
        if last_draw.elapsed() < interval {
            continue;
        }
        let Some(win) = &window else { continue };
        let ptr = win.ptr().as_ptr();
        last_draw = Instant::now();

        unsafe {
            match (&mut fb, desktop) {
                (Some(f), true) => {
                    if !bound {
                        f.bind(ptr);
                        bound = true;
                    }
                    f.present(ptr);
                }
                _ => status.draw(ptr, &shared),
            }
        }
    }

    shared.quit.store(true, Ordering::SeqCst);
}
