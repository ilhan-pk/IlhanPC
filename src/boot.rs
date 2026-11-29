//! First-run setup and guest lifecycle: extract Alpine rootfs, install Xfce via apk, launch Xvfb + Xfce under proot.
//! Everything that happens is written to `Shared::log`, which the status screen shows on the display.

use android_activity::AndroidApp;
use log::{error, info};
use std::ffi::CString;
use std::fs::{self, File};
use std::io::{self, Read, Write};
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
const MAX_LOG_LINES: usize = 4000;
/// Guest screen height cap. Lower = faster/smoother (Android scales it up in hardware), higher = sharper.
const GUEST_MAX_HEIGHT: u32 = 576;

#[derive(Default)]
pub struct Shared {
    pub phase: AtomicU8,
    /// 0..=100, only meaningful during PH_INSTALL.
    pub progress: AtomicU32,
    /// Android window size (w, h) once known; the guest screen size is derived from it.
    pub screen: Mutex<Option<(u32, u32)>>,
    pub guest_size: Mutex<Option<(u32, u32)>>,
    pub quit: AtomicBool,
    /// Everything shown on the status screen.
    pub lines: Mutex<Vec<String>>,
}

impl Shared {
    pub fn log(&self, s: impl AsRef<str>) {
        let s = s.as_ref();
        info!("{s}");
        let mut v = self.lines.lock().unwrap();
        for l in s.lines() {
            v.push(l.to_string());
        }
        if v.len() > MAX_LOG_LINES {
            let cut = v.len() - MAX_LOG_LINES + 500;
            v.drain(0..cut);
        }
    }

    pub fn text(&self) -> String {
        self.lines.lock().unwrap().join("\n")
    }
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
    pub fn new(app: &AndroidApp) -> Result<Paths, String> {
        let data = app.internal_data_path().ok_or("no internal data path")?;
        // The native library dir is where our own .so was extracted (extractNativeLibs=true).
        let maps = fs::read_to_string("/proc/self/maps").map_err(|e| format!("cannot read /proc/self/maps: {e}"))?;
        let libdir = maps
            .lines()
            .filter(|l| l.contains("libilhanpc.so"))
            .filter_map(|l| l.split_whitespace().last())
            .filter_map(|p| Path::new(p).parent().map(|d| d.to_path_buf()))
            .next()
            .ok_or("cannot find native lib dir (libilhanpc.so not in /proc/self/maps)")?;
        Ok(Paths {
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

/// Guest resolution: cap the height (Android scales it in hardware), keep the display aspect ratio.
/// Alpine architecture matching this build (the APK bundles one rootfs per CPU).
pub const ALPINE_ARCH: &str = if cfg!(target_arch = "aarch64") {
    "aarch64"
} else if cfg!(target_arch = "arm") {
    "armv7"
} else if cfg!(target_arch = "x86") {
    "x86"
} else {
    "x86_64"
};
const ROOTFS_ASSET: &str = if cfg!(target_arch = "aarch64") {
    "rootfs-aarch64.bin"
} else if cfg!(target_arch = "arm") {
    "rootfs-armv7.bin"
} else if cfg!(target_arch = "x86") {
    "rootfs-x86.bin"
} else {
    "rootfs-x86_64.bin"
};

pub fn guest_size_for(w: u32, h: u32) -> (u32, u32) {
    let gh = h.min(GUEST_MAX_HEIGHT).max(240) & !1;
    let gw = (((gh as u64 * w as u64) / h.max(1) as u64) as u32).clamp(320, 1920);
    ((gw + 7) & !7, gh)
}

pub fn boot(app: AndroidApp, paths: Paths, sh: Arc<Shared>) {
    sh.quit.store(false, Ordering::SeqCst);
    sh.phase.store(PH_INIT, Ordering::SeqCst);
    if let Err(e) = boot_inner(&app, &paths, &sh) {
        error!("boot failed: {e}");
        sh.log(format!("ERROR: {e}"));
        sh.phase.store(PH_ERROR, Ordering::SeqCst);
    }
}

fn boot_inner(app: &AndroidApp, p: &Paths, sh: &Arc<Shared>) -> io::Result<()> {
    sh.log("IlhanPC starting");
    sh.log(format!("data dir : {}", p.data.display()));
    sh.log(format!("lib dir  : {}", p.libdir.display()));
    fs::create_dir_all(&p.ptmp)?;

    for f in ["libproot.so", "libproot-loader.so", "libtalloc.so"] {
        let path = p.libdir.join(f);
        match fs::metadata(&path) {
            Ok(m) => sh.log(format!("found {f} ({} bytes)", m.len())),
            Err(e) => return Err(io::Error::new(e.kind(), format!("{f} missing in {}: {e}", p.libdir.display()))),
        }
    }
    stage_libs(p)?;

    let marker = p.data.join(".extracted");
    if !marker.exists() {
        sh.phase.store(PH_EXTRACT, Ordering::SeqCst);
        sh.log(format!("Unpacking Alpine Linux 3.24 {ALPINE_ARCH} rootfs (first run)..."));
        let _ = fs::remove_dir_all(&p.rootfs);
        fs::create_dir_all(&p.rootfs)?;
        let n = extract_rootfs(app, &p.rootfs, sh)?;
        fs::write(&marker, b"ok")?;
        sh.log(format!("Rootfs unpacked ({n} entries)"));
    } else {
        sh.log("Rootfs already unpacked");
    }

    // Scripts are rewritten on every launch so app updates take effect.
    fs::create_dir_all(p.rootfs.join("root"))?;
    fs::create_dir_all(p.rootfs.join("tmp"))?;
    let _ = fs::create_dir_all(p.rootfs.join("sdcard"));
    fs::write(p.rootfs.join("root/setup.sh"), SETUP_SH)?;
    fs::write(p.rootfs.join("root/start.sh"), START_SH)?;

    if !p.rootfs.join("root/.setup_v5").exists() {
        sh.phase.store(PH_INSTALL, Ordering::SeqCst);
        sh.log("Installing Xfce desktop with apk (needs internet, a few minutes)...");
        let mut child = proot(p, sh, &["/bin/sh", "/root/setup.sh"])?;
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
                    return Err(io::Error::new(io::ErrorKind::Other, format!("setup failed, exit status: {st}")))
                }
                None => std::thread::sleep(Duration::from_millis(400)),
            }
        }
        sh.log("Install finished");
    } else {
        sh.log("Desktop already installed");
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

    sh.log(format!("Starting Xvfb + Xfce at {w}x{h}..."));
    // Remove leftovers from a previous run so we never map a stale framebuffer.
    let _ = fs::remove_file(p.xvfb_fb());
    let _ = fs::remove_file(p.x_socket());
    let (ws, hs) = (w.to_string(), h.to_string());
    let mut desktop = proot(p, sh, &["/bin/sh", "/root/start.sh", &ws, &hs])?;
    sh.phase.store(PH_RUN, Ordering::SeqCst);

    loop {
        if sh.quit.load(Ordering::SeqCst) {
            let _ = desktop.kill();
            let _ = desktop.wait();
            return Ok(());
        }
        if let Some(st) = desktop.try_wait()? {
            return Err(io::Error::new(io::ErrorKind::Other, format!("desktop exited, status: {st}")));
        }
        std::thread::sleep(Duration::from_millis(300));
    }
}

/// libtalloc must be called libtalloc.so.2 to satisfy proot's DT_NEEDED, so we copy it into the data dir.
fn stage_libs(p: &Paths) -> io::Result<()> {
    let dir = p.data.join("lib");
    fs::create_dir_all(&dir)?;
    fs::copy(p.libdir.join("libtalloc.so"), dir.join("libtalloc.so.2"))?;
    Ok(())
}

fn extract_rootfs(app: &AndroidApp, dest: &Path, sh: &Shared) -> io::Result<usize> {
    let am = app.asset_manager();
    let name = CString::new(ROOTFS_ASSET).unwrap();
    let mut asset = am
        .open(&name)
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, format!("{ROOTFS_ASSET} missing from assets")))?;
    let gz = flate2::read::GzDecoder::new(&mut asset);
    let mut ar = tar::Archive::new(gz);
    ar.set_preserve_permissions(true);
    ar.set_unpack_xattrs(false);
    let mut n = 0usize;
    for entry in ar.entries()? {
        let mut entry = entry?;
        if let Err(e) = entry.unpack_in(dest) {
            sh.log(format!("skip {:?}: {e}", entry.path().ok()));
        }
        n += 1;
        if n % 100 == 0 {
            sh.log(format!("  unpacked {n} entries"));
        }
    }
    Ok(n)
}

fn proot(p: &Paths, sh: &Arc<Shared>, cmd: &[&str]) -> io::Result<Child> {
    sh.log(format!("$ proot ... {}", cmd.join(" ")));
    // Phone storage inside the guest as /sdcard (needs the storage permission in Android).
    let sdcard_bind: Vec<String> = if Path::new("/storage/emulated/0").exists() {
        vec!["-b".to_string(), "/storage/emulated/0:/sdcard".to_string()]
    } else {
        vec![]
    };
    let mut c = Command::new(p.libdir.join("libproot.so"));
    c.env("PROOT_LOADER", p.libdir.join("libproot-loader.so"))
        .env("PROOT_TMP_DIR", &p.ptmp)
        .env("LD_LIBRARY_PATH", format!("{}:{}", p.data.join("lib").display(), p.libdir.display()))
        .args(["--link2symlink", "-0", "--kill-on-exit", "-r"])
        .arg(&p.rootfs)
        .args(["-b", "/dev", "-b", "/proc", "-b", "/sys", "-w", "/root"])
        .arg("-b")
        .arg(format!("{}:/dev/shm", p.rootfs.join("tmp").display()))
        .args(&sdcard_bind)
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
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = c
        .spawn()
        .map_err(|e| io::Error::new(e.kind(), format!("cannot start proot ({}): {e}", p.libdir.join("libproot.so").display())))?;

    let logfile = fs::OpenOptions::new().create(true).append(true).open(&p.log).ok();
    if let Some(out) = child.stdout.take() {
        pump(out, sh.clone(), logfile.as_ref().and_then(|f| f.try_clone().ok()));
    }
    if let Some(err) = child.stderr.take() {
        pump(err, sh.clone(), logfile);
    }
    Ok(child)
}

/// Forward a child's output (split on \n and \r) into the on-screen log and guest.log.
fn pump<R: Read + Send + 'static>(mut r: R, sh: Arc<Shared>, mut file: Option<File>) {
    std::thread::spawn(move || {
        let mut buf = [0u8; 4096];
        let mut line: Vec<u8> = Vec::new();
        loop {
            let n = match r.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => n,
            };
            for &b in &buf[..n] {
                if b == b'\n' || b == b'\r' {
                    if !line.is_empty() {
                        let s = String::from_utf8_lossy(&line).to_string();
                        if let Some(f) = file.as_mut() {
                            let _ = writeln!(f, "{s}");
                        }
                        sh.log(s);
                        line.clear();
                    }
                } else {
                    line.push(b);
                }
            }
        }
        if !line.is_empty() {
            sh.log(String::from_utf8_lossy(&line).to_string());
        }
    });
}
