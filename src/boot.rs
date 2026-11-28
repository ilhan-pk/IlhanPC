//! First-run setup and guest lifecycle: extract Alpine rootfs, install Xfce via apk, launch Xvfb + Xfce under proot.

use android_activity::AndroidApp;
use log::{error, info, warn};
use std::ffi::CString;
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU8, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

pub const PH_INIT: u8 = 0;
pub const PH_EXTRACT: u8 = 1;
pub const PH_INSTALL: u8 = 2;
pub const PH_START: u8 = 3;
pub const PH_RUN: u8 = 4;
pub const PH_ERROR: u8 = 255;

const SETUP_SH: &str = include_str!("../guest/setup.sh");
const START_SH: &str = include_str!("../guest/start.sh");

#[derive(Default)]
pub struct Shared {
    pub phase: AtomicU8,
    /// 0..=100, only meaningful during PH_INSTALL.
    pub progress: AtomicU32,
    /// Android window size (w, h) once known; the guest screen size is derived from it.
    pub screen: Mutex<Option<(u32, u32)>>,
    /// Guest screen size actually passed to Xvfb.
    pub guest_size: Mutex<Option<(u32, u32)>>,
    pub quit: AtomicBool,
}

#[derive(Clone)]
pub struct Paths {
    pub data: PathBuf,
    pub rootfs: PathBuf,
    pub libdir: PathBuf,
    pub ptmp: PathBuf,
    pub log: PathBuf,
}

impl Paths {
    pub fn new(app: &AndroidApp) -> Option<Paths> {
        let data = app.internal_data_path()?;
        // The native library dir is where our own .so was extracted (extractNativeLibs=true).
        let maps = fs::read_to_string("/proc/self/maps").ok()?;
        let libdir = maps
            .lines()
            .filter(|l| l.contains("libilhanpc.so"))
            .filter_map(|l| l.split_whitespace().last())
            .map(|p| Path::new(p).parent().map(|d| d.to_path_buf()))
            .flatten()
            .next()?;
        Some(Paths {
            rootfs: data.join("rootfs"),
            ptmp: data.join("ptmp"),
            log: data.join("guest.log"),
            data,
            libdir,
        })
    }

    pub fn xvfb_fb(&self) -> PathBuf {
        self.rootfs.join("tmp/Xvfb_screen0")
    }

    pub fn x_socket(&self) -> PathBuf {
        self.rootfs.join("tmp/.X11-unix/X0")
    }
}

/// Pick the guest resolution: cap height at 720 (the Android compositor scales it up for free),
/// keep the display's aspect ratio. A small framebuffer is the single biggest smoothness win.
pub fn guest_size_for(w: u32, h: u32) -> (u32, u32) {
    let gh = h.min(720).max(240) & !1;
    let gw = (((gh as u64 * w as u64) / h.max(1) as u64) as u32).clamp(320, 1920);
    ((gw + 7) & !7, gh)
}

pub fn boot(app: AndroidApp, paths: Paths, sh: Arc<Shared>) {
    if let Err(e) = boot_inner(&app, &paths, &sh) {
        error!("boot failed: {e}");
        sh.phase.store(PH_ERROR, Ordering::SeqCst);
    }
}

fn boot_inner(app: &AndroidApp, p: &Paths, sh: &Arc<Shared>) -> io::Result<()> {
    fs::create_dir_all(&p.ptmp)?;
    stage_libs(p)?;

    let marker = p.data.join(".extracted");
    if !marker.exists() {
        sh.phase.store(PH_EXTRACT, Ordering::SeqCst);
        let _ = fs::remove_dir_all(&p.rootfs);
        fs::create_dir_all(&p.rootfs)?;
        extract_rootfs(app, &p.rootfs)?;
        fs::write(&marker, b"ok")?;
    }

    // Scripts are rewritten on every launch so app updates take effect.
    fs::create_dir_all(p.rootfs.join("root"))?;
    fs::create_dir_all(p.rootfs.join("tmp"))?;
    fs::write(p.rootfs.join("root/setup.sh"), SETUP_SH)?;
    fs::write(p.rootfs.join("root/start.sh"), START_SH)?;

    if !p.rootfs.join("root/.setup_done").exists() {
        sh.phase.store(PH_INSTALL, Ordering::SeqCst);
        let mut child = proot(p, &["/bin/sh", "/root/setup.sh"])?;
        loop {
            if sh.quit.load(Ordering::SeqCst) {
                let _ = child.kill();
                return Ok(());
            }
            if let Ok(s) = fs::read_to_string(p.rootfs.join("root/.progress")) {
                if let Ok(n) = s.trim().parse::<u32>() {
                    sh.progress.store(n.min(100), Ordering::SeqCst);
                }
            }
            match child.try_wait()? {
                Some(st) if st.success() => break,
                Some(st) => {
                    return Err(io::Error::new(io::ErrorKind::Other, format!("setup exited with {st}")))
                }
                None => std::thread::sleep(Duration::from_millis(400)),
            }
        }
    }

    // Wait for the render loop to tell us the window size.
    sh.phase.store(PH_START, Ordering::SeqCst);
    let (w, h) = loop {
        if sh.quit.load(Ordering::SeqCst) {
            return Ok(());
        }
        if let Some(s) = *sh.screen.lock().unwrap() {
            break guest_size_for(s.0, s.1);
        }
        std::thread::sleep(Duration::from_millis(100));
    };
    *sh.guest_size.lock().unwrap() = Some((w, h));

    let (ws, hs) = (w.to_string(), h.to_string());
    let mut desktop = proot(p, &["/bin/sh", "/root/start.sh", &ws, &hs])?;
    sh.phase.store(PH_RUN, Ordering::SeqCst);
    info!("desktop started at {w}x{h}");

    loop {
        if sh.quit.load(Ordering::SeqCst) {
            let _ = desktop.kill();
            let _ = desktop.wait();
            return Ok(());
        }
        if let Some(st) = desktop.try_wait()? {
            warn!("desktop exited: {st}");
            return Err(io::Error::new(io::ErrorKind::Other, "desktop exited"));
        }
        std::thread::sleep(Duration::from_millis(300));
    }
}

/// proot ships as libproot.so (executable inside the APK's native lib dir, the only place Android lets us exec from).
/// libtalloc must be called libtalloc.so.2 to satisfy proot's DT_NEEDED, so we copy it into the data dir.
fn stage_libs(p: &Paths) -> io::Result<()> {
    let dir = p.data.join("lib");
    fs::create_dir_all(&dir)?;
    fs::copy(p.libdir.join("libtalloc.so"), dir.join("libtalloc.so.2"))?;
    Ok(())
}

fn extract_rootfs(app: &AndroidApp, dest: &Path) -> io::Result<()> {
    let am = app.asset_manager();
    let name = CString::new("rootfs.tar.gz").unwrap();
    let mut asset = am
        .open(&name)
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "rootfs.tar.gz missing from assets"))?;
    let gz = flate2::read::GzDecoder::new(&mut asset);
    let mut ar = tar::Archive::new(gz);
    ar.set_preserve_permissions(true);
    ar.set_unpack_xattrs(false);
    for entry in ar.entries()? {
        let mut entry = entry?;
        // Device nodes etc. cannot be created by an app; /dev is bind-mounted by proot anyway.
        if let Err(e) = entry.unpack_in(dest) {
            warn!("skip {:?}: {e}", entry.path().ok());
        }
    }
    Ok(())
}

fn proot(p: &Paths, cmd: &[&str]) -> io::Result<Child> {
    let log = fs::OpenOptions::new().create(true).append(true).open(&p.log)?;
    let log2 = log.try_clone()?;
    let mut c = Command::new(p.libdir.join("libproot.so"));
    c.env("PROOT_LOADER", p.libdir.join("libproot-loader.so"))
        .env("PROOT_TMP_DIR", &p.ptmp)
        .env("LD_LIBRARY_PATH", p.data.join("lib"))
        .args(["--link2symlink", "-0", "--kill-on-exit", "-r"])
        .arg(&p.rootfs)
        .args(["-b", "/dev", "-b", "/proc", "-b", "/sys", "-w", "/root"])
        .arg("-b")
        .arg(format!("{}:/dev/shm", p.rootfs.join("tmp").display()))
        .args([
            "/usr/bin/env",
            "-i",
            "HOME=/root",
            "USER=root",
            "TERM=xterm-256color",
            "LANG=C.UTF-8",
            "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
        ])
        .args(cmd)
        .stdin(Stdio::null())
        .stdout(Stdio::from(File::from(log)))
        .stderr(Stdio::from(File::from(log2)));
    c.spawn()
}
