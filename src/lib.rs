//! IlhanPC: Alpine Linux 3.24 (aarch64/armv7/x86/x86_64) + Xfce runner. Pure Rust on the NDK (android-activity NativeActivity).

mod boot;
mod fb;
mod input;
mod keys;
mod osk;
mod ui;

use android_activity::{AndroidApp, MainEvent, PollEvent};
use log::LevelFilter;
use ndk::native_window::NativeWindow;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};

const FRAME: Duration = Duration::from_millis(7); // desktop: up to ~140 fps (matches 90/120 Hz phones), unchanged frames are skipped
const STATUS_FRAME: Duration = Duration::from_millis(100); // status/log screen

#[no_mangle]
fn android_main(app: AndroidApp) {
    android_logger::init_once(android_logger::Config::default().with_max_level(LevelFilter::Info).with_tag("IlhanPC"));

    // Render/input thread gets a higher scheduling priority (silently ignored if the system refuses).
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS as _, libc::gettid() as _, -8);
    }

    let shared = Arc::new(boot::Shared::default());
    let mut paths = match boot::Paths::new(&app) {
        Ok(p) => Some(p),
        Err(e) => {
            shared.log(format!("ERROR: {e}"));
            shared.phase.store(boot::PH_ERROR, Ordering::SeqCst);
            None
        }
    };
    // First start of a fresh install: ask which Linux to set up (Alpine or Ubuntu) before anything is downloaded.
    // Existing installs (already unpacked, or a choice was made before) go straight to the normal start.
    let mut chooser: Option<ui::ChooserUi> = None;
    if let Some(p) = &paths {
        let fresh = !p.data.join(".distro").exists() && !p.data.join(".extracted").exists();
        if fresh {
            chooser = Some(ui::ChooserUi::new());
        } else {
            let (a, p, s) = (app.clone(), p.clone(), shared.clone());
            std::thread::spawn(move || boot::boot(a, p, s));
        }
    }

    let mut window: Option<NativeWindow> = None;
    let mut fb: Option<fb::Fb> = None;
    let mut xin: Option<input::XInput> = None;
    let mut inp = input::InputState::new();
    let mut status = ui::StatusUi::new();
    let mut osk = osk::Osk::new();
    let mut storage_checked = false;
    let mut running = true;
    let mut last_draw = Instant::now() - FRAME;
    let mut last_try = Instant::now() - Duration::from_secs(1);
    let mut bound = false;
    let mut was_desktop = false;
    let mut x_logged = false;
    let mut frame_cost = Duration::ZERO;
    let mut frames_posted = 0u32;
    let mut last_stat = Instant::now();
    let mut idle_frames = 0u32; // consecutive checks without a changed frame
    let mut last_activity = 0u32;

    while running {
        app.poll_events(Some(Duration::from_millis(if window.is_none() { 250 } else if was_desktop && idle_frames < 40 { 2 } else { 8 })), |ev| {
            if let PollEvent::Main(m) = ev {
                match m {
                    MainEvent::InitWindow { .. } => {
                        window = app.native_window();
                        if let Some(w) = &window {
                            *shared.screen.lock().unwrap() = Some((w.width() as u32, w.height() as u32));
                        }
                        bound = false;
                        status.reset_geometry();
                        if let Some(c) = chooser.as_mut() {
                            c.reset_geometry();
                        }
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

        // First-start chooser: nothing else runs until the user taps Alpine Linux or Ubuntu.
        if chooser.is_some() {
            let picked = chooser.as_mut().and_then(|c| c.handle(&app));
            if let Some(choice) = picked {
                if let Some(p) = &paths {
                    let name = if choice == ui::Choice::Ubuntu { "ubuntu" } else { "alpine" };
                    let _ = std::fs::write(p.data.join(".distro"), name);
                }
                // Read the paths again so they point to the chosen system.
                paths = boot::Paths::new(&app).ok();
                if let Some(p) = &paths {
                    shared.log(format!("System chosen: {}", boot::distro_title()));
                    let (a, p, s) = (app.clone(), p.clone(), shared.clone());
                    std::thread::spawn(move || boot::boot(a, p, s));
                }
                chooser = None;
                status.reset_geometry();
            } else {
                if last_draw.elapsed() >= STATUS_FRAME {
                    if let Some(win) = &window {
                        if let Some(c) = chooser.as_mut() {
                            unsafe { c.draw(win.ptr().as_ptr()) };
                        }
                        last_draw = Instant::now();
                    }
                }
                continue;
            }
        }

        // Ask for access to the phone's storage once (shown to the user as an Android settings page).
        if !storage_checked && window.is_some() {
            storage_checked = true;
            let granted = ui::storage_granted(&app);
            shared.log(format!("Storage access: {}", if granted { "granted" } else { "NOT granted" }));
            if !granted {
                if let Some(p) = &paths {
                    let marker = p.data.join(".storage_prompted");
                    if !marker.exists() {
                        let _ = std::fs::write(&marker, b"1");
                        shared.log("Opening Android settings: allow storage / 'All files access' for IlhanPC, then come back.");
                        if let Err(e) = ui::open_storage_settings(&app) {
                            shared.log(format!("cannot open storage settings: {e}"));
                        }
                    } else {
                        shared.log("Tap STORAGE on this screen to grant storage access.");
                    }
                }
            }
        }

        // Connect to the guest X server (input) and its framebuffer once the desktop is starting.
        if phase == boot::PH_RUN && last_try.elapsed() > Duration::from_millis(500) {
            last_try = Instant::now();
            if let Some(p) = &paths {
                if xin.is_none() {
                    xin = Some(input::XInput::start(p.x_socket()));
                    x_logged = false;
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
        if let Some(x) = &xin {
            if x.ready() && !x_logged {
                x_logged = true;
                shared.log("Connected to the X server (input ready)");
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
            // The window size recorded before the buffer size was changed (NativeWindow::width() reports the buffer size afterwards).
            let win_size = *shared.screen.lock().unwrap();
            let scale = match (win_size, &fb) {
                (Some((ww, wh)), Some(f)) => (f.w as f32 / ww.max(1) as f32, f.h as f32 / wh.max(1) as f32),
                _ => (1.0, 1.0),
            };
            if let Some(f) = &fb {
                osk.layout(f.w as i32, f.h as i32);
            }
            osk.tick(xin.as_ref());
            inp.tick(xin.as_ref(), scale);
            input::pump(&app, &mut inp, xin.as_ref(), scale, &mut osk);

            // Clipboard buttons: Android clipboard -> typed into the guest, guest clipboard/selection -> Android.
            match osk.take_action() {
                Some(osk::OskAction::Paste) => match ui::paste_from_clipboard(&app) {
                    Ok(t) if !t.is_empty() => {
                        if let Some(x) = &xin {
                            x.type_text(t);
                        }
                        osk.flash("Pasted");
                    }
                    Ok(_) => osk.flash("Clipboard empty"),
                    Err(_) => osk.flash("Paste failed"),
                },
                Some(osk::OskAction::Copy) => {
                    if let Some(x) = &xin {
                        x.request_clip();
                        osk.flash("Copying...");
                    }
                }
                None => {}
            }
            if let Some(x) = &xin {
                if let Some(t) = x.take_clip() {
                    if t.is_empty() {
                        osk.flash("Nothing to copy");
                    } else {
                        match ui::copy_to_clipboard(&app, &t) {
                            Ok(()) => osk.flash("Copied"),
                            Err(_) => osk.flash("Copy failed"),
                        }
                    }
                }
            }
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
                ui::Action::Storage => match ui::open_storage_settings(&app) {
                    Ok(()) => status.toast("Allow storage access, then come back"),
                    Err(e) => {
                        shared.log(format!("cannot open storage settings: {e}"));
                        status.toast("Cannot open settings");
                    }
                },
                ui::Action::None => {}
            }
        }

        // Adaptive pacing: never spend more than ~half the time drawing, so touch input stays responsive.
        // Idle power saving: when nothing changed for a while, look at the guest screen less often (saves CPU for the apps);
        // any touch/key/mouse input brings the full rate back immediately.
        let act = input::ACTIVITY.load(Ordering::Relaxed);
        if act != last_activity {
            last_activity = act;
            idle_frames = 0;
        }
        let mut interval = if desktop { FRAME.max(frame_cost * 2).min(Duration::from_millis(100)) } else { STATUS_FRAME };
        if desktop && idle_frames >= 40 {
            interval = interval.max(Duration::from_millis(24));
        }
        if last_draw.elapsed() < interval {
            continue;
        }
        let Some(win) = &window else { continue };
        let ptr = win.ptr().as_ptr();
        last_draw = Instant::now();

        unsafe {
            match (&mut fb, desktop) {
                (Some(f), true) => {
                    let mut force = osk.take_dirty();
                    if !bound {
                        f.bind(ptr);
                        bound = true;
                        force = true;
                    }
                    let t0 = Instant::now();
                    if f.present(ptr, force, &mut |c| osk.draw(c)) {
                        frame_cost = t0.elapsed();
                        frames_posted += 1;
                        idle_frames = 0;
                    } else {
                        idle_frames = idle_frames.saturating_add(1);
                    }
                    if last_stat.elapsed() >= Duration::from_secs(1) {
                        let wm = paths.as_ref().and_then(|p| std::fs::read_to_string(p.rootfs.join("tmp/wm")).ok()).unwrap_or_default();
                        let ev_in = input::EV_IN.swap(0, Ordering::Relaxed);
                        let ev_out = input::EV_OUT.swap(0, Ordering::Relaxed);
                        osk.set_stats(format!("{} fps {} ms in{} out{} {}", frames_posted, frame_cost.as_millis(), ev_in, ev_out, wm.trim()));
                        frames_posted = 0;
                        last_stat = Instant::now();
                    }
                }
                _ => status.draw(ptr, &shared),
            }
        }
    }

    shared.quit.store(true, Ordering::SeqCst);
    std::thread::sleep(Duration::from_millis(600)); // let the boot thread stop the guest before we return
}
