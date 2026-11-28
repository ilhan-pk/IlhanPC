//! IlhanPC: Alpine Linux 3.24 aarch64 + Xfce runner. Pure Rust on the NDK (android-activity NativeActivity).

mod boot;
mod fb;
mod input;
mod keys;

use android_activity::{AndroidApp, MainEvent, PollEvent};
use log::{error, LevelFilter};
use ndk::native_window::NativeWindow;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};

const FRAME: Duration = Duration::from_millis(16); // up to ~60 fps, unchanged frames are skipped

#[no_mangle]
fn android_main(app: AndroidApp) {
    android_logger::init_once(android_logger::Config::default().with_max_level(LevelFilter::Info).with_tag("IlhanPC"));

    let Some(paths) = boot::Paths::new(&app) else {
        error!("cannot resolve app paths");
        return;
    };
    let shared = Arc::new(boot::Shared::default());
    {
        let (a, p, s) = (app.clone(), paths.clone(), shared.clone());
        std::thread::spawn(move || boot::boot(a, p, s));
    }

    let mut window: Option<NativeWindow> = None;
    let mut fb: Option<fb::Fb> = None;
    let mut xin: Option<input::XInput> = None;
    let mut inp = input::InputState::new();
    let mut running = true;
    let mut last_draw = Instant::now() - FRAME;
    let mut last_try = Instant::now() - Duration::from_secs(1);
    let mut bound = false;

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

        // Connect to the guest X server for input once it is up.
        if phase == boot::PH_RUN && last_try.elapsed() > Duration::from_millis(500) {
            last_try = Instant::now();
            if xin.is_none() {
                xin = input::XInput::connect(&paths.x_socket());
            }
            if fb.is_none() {
                fb = fb::Fb::open(&paths.xvfb_fb());
                bound = false;
            }
        }

        // Android window pixels -> guest pixels.
        let scale = match (&window, &fb) {
            (Some(w), Some(f)) => (f.w as f32 / w.width().max(1) as f32, f.h as f32 / w.height().max(1) as f32),
            _ => (1.0, 1.0),
        };
        inp.tick(xin.as_ref(), scale);
        input::pump(&app, &mut inp, xin.as_ref(), scale);

        if last_draw.elapsed() < FRAME {
            continue;
        }
        let Some(win) = &window else { continue };
        let ptr = win.ptr().as_ptr();
        last_draw = Instant::now();

        unsafe {
            match (&mut fb, phase) {
                (Some(f), boot::PH_RUN) => {
                    if !bound {
                        f.bind(ptr);
                        bound = true;
                    }
                    f.present(ptr);
                }
                _ => {
                    let frac = match phase {
                        boot::PH_EXTRACT => 0.02,
                        boot::PH_INSTALL => shared.progress.load(Ordering::SeqCst) as f32 / 100.0,
                        boot::PH_START | boot::PH_RUN => 1.0,
                        _ => 0.0,
                    };
                    fb::draw_status(ptr, frac, phase == boot::PH_ERROR);
                    bound = false;
                }
            }
        }
    }

    shared.quit.store(true, Ordering::SeqCst);
}
