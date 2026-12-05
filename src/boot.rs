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
const WINE_SH: &str = include_str!("../guest/wine-setup.sh");
const GPU_SH: &str = include_str!("../guest/gpu-check.sh");
const PERF_SH: &str = include_str!("../guest/perf-report.sh");
const UBUNTU_SETUP_SH: &str = include_str!("../guest/ubuntu-setup.sh");
const UBUNTU_FETCH_SH: &str = include_str!("../guest/ubuntu-fetch.sh");
const UBUNTU_LOOK_SH: &str = include_str!("../guest/ubuntu-look.sh");
const SUDO_SH: &str = include_str!("../guest/sudo.sh");
const FIREFOX_SH: &str = include_str!("../guest/firefox-setup.sh");
const BROWSER_SH: &str = include_str!("../guest/browser-open.sh");
const GAMES_SH: &str = include_str!("../guest/games-setup.sh");
const PIP_SH: &str = include_str!("../guest/pip-wrap.sh");
const DEVTOOLS_SH: &str = include_str!("../guest/devtools-setup.sh");
const ELECTRON_SH: &str = include_str!("../guest/electron-run.sh");
const OPENCODE_SH: &str = include_str!("../guest/opencode-setup.sh");
const BWRAP_SHIM: &str = include_str!("../guest/bwrap-shim.sh");
/// Default desktop wallpaper (applied once on the first start, see session.sh in start.sh).
const WALLPAPER_PNG: &[u8] = include_bytes!("../guest/wallpaper.png");
const CURSOR_TGZ: &[u8] = include_bytes!("../guest/cursor-VioletVOutline.tar.gz");
const SECURITY_SH: &str = include_str!("../guest/security-setup.sh");
const THEME_SH: &str = include_str!("../guest/theme-setup.sh");
const GPU_RUN_SH: &str = include_str!("../guest/gpu-run.sh");

/// Small helper programs written into the guest's /usr/local/bin on every start (executable).
const GUEST_TOOLS: &[(&str, &str)] = &[
    ("ilhanpc-wine-setup", WINE_SH),
    ("ilhanpc-gpu-check", GPU_SH),
    ("ilhanpc-perf", PERF_SH),
    ("ilhanpc-ubuntu-look", UBUNTU_LOOK_SH),
    ("sudo", SUDO_SH),
    ("ilhanpc-install-firefox", FIREFOX_SH),
    ("ilhanpc-browser", BROWSER_SH),
    ("ilhanpc-games", GAMES_SH),
    ("ilhanpc-devtools", DEVTOOLS_SH),
    ("ilhanpc-electron", ELECTRON_SH),
    ("ilhanpc-opencode", OPENCODE_SH),
    ("bwrap", BWRAP_SHIM),
    ("ilhanpc-security", SECURITY_SH),
    ("ilhanpc-theme", THEME_SH),
    ("gpu", GPU_RUN_SH),
    ("pip", PIP_SH),
    ("pip3", PIP_SH),
];
const SHARED_README: &str = "IlhanPC shared folder\n\nThis folder is visible inside Linux as /sdcard/IlhanPC.\nPut files here to use them in the desktop. Optional setup scripts:\n\n  setup-wine.sh   Windows (.exe) support through Wine.\n\nScreen sharpness: create resolution.txt here containing the word full (or a height like 720), then restart the app. Default is 576. Higher = sharper but slower.\n\nRun one in the Alpine terminal:  sh /sdcard/IlhanPC/setup-wine.sh\n(or Applications > System > Install Windows app support).\n";
const MAX_LOG_LINES: usize = 4000;
/// Ubuntu release the app installs (stored in `.ubuntu-release` next to the system).
const UBUNTU_RELEASE: &str = "26.04";
/// Changes whenever the way the image is unpacked changes, so a damaged unpack is replaced (r2: hard links became symlinks).
const UBUNTU_STAMP: &str = "26.04-r2";

/// True when the user chose Ubuntu (read from the `.distro` file when `Paths` is created).
pub static UBUNTU: AtomicBool = AtomicBool::new(false);

/// Name of the chosen system for the status screen.
pub fn distro_title() -> String {
    if UBUNTU.load(Ordering::SeqCst) {
        "Ubuntu 26.04 LTS".to_string()
    } else {
        "Alpine Linux 3.24".to_string()
    }
}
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
    /// Small Alpine system used only to download the Ubuntu image.
    pub helper: PathBuf,
    pub ubuntu: bool,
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
        let ubuntu = fs::read_to_string(data.join(".distro")).map(|t| t.trim() == "ubuntu").unwrap_or(false);
        UBUNTU.store(ubuntu, Ordering::SeqCst);
        Ok(Paths {
            rootfs: data.join(if ubuntu { "rootfs-ubuntu" } else { "rootfs" }),
            helper: data.join("rootfs-boot"),
            ubuntu,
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
    // Optional override: /storage/emulated/0/IlhanPC/resolution.txt containing "full" or a height such as 720.
    let max_h = match std::fs::read_to_string("/storage/emulated/0/IlhanPC/resolution.txt") {
        Ok(t) if t.trim().eq_ignore_ascii_case("full") => 4096,
        Ok(t) => t.trim().parse::<u32>().ok().filter(|v| (240..=4096).contains(v)).unwrap_or(GUEST_MAX_HEIGHT),
        Err(_) => GUEST_MAX_HEIGHT,
    };
    let gh = h.min(max_h).max(240) & !1;
    let gw = (((gh as u64 * w as u64) / h.max(1) as u64) as u32).clamp(320, 3200);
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

/// Kill every other process of this app: leftovers (proot, Xvfb, programs) of a previous run that was closed
/// while the system kept them alive. A stale Xvfb would hold the X socket and make the new desktop fail.
fn kill_leftovers() -> usize {
    use std::os::unix::fs::MetadataExt;
    let me = std::process::id();
    let uid = unsafe { libc::getuid() };
    let mut n = 0;
    if let Ok(rd) = fs::read_dir("/proc") {
        for e in rd.flatten() {
            let Some(pid) = e.file_name().to_str().and_then(|s| s.parse::<u32>().ok()) else {
                continue;
            };
            if pid == me {
                continue;
            }
            if let Ok(m) = e.metadata() {
                if m.uid() == uid {
                    unsafe {
                        libc::kill(pid as i32, libc::SIGKILL);
                    }
                    n += 1;
                }
            }
        }
    }
    n
}

fn boot_inner(app: &AndroidApp, p: &Paths, sh: &Arc<Shared>) -> io::Result<()> {
    sh.log("IlhanPC starting");
    let stale = kill_leftovers();
    if stale > 0 {
        sh.log(format!("Stopped {stale} leftover process(es) from the previous run"));
        std::thread::sleep(Duration::from_millis(800));
    }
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

    if p.ubuntu && !prepare_ubuntu(app, p, sh)? {
        return Ok(());
    }
    let marker = p.data.join(".extracted");
    if p.ubuntu {
        sh.log("Ubuntu system ready");
    } else if !marker.exists() {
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
    let setup_text = if p.ubuntu { UBUNTU_SETUP_SH } else { SETUP_SH };
    fs::write(p.rootfs.join("root/setup.sh"), setup_text)?;
    fs::write(p.rootfs.join("root/start.sh"), START_SH)?;
    // Optional Windows (.exe) support script, inside Alpine and in the phone's shared storage folder.
    let _ = fs::create_dir_all(p.rootfs.join("usr/local/bin"));
    {
        use std::os::unix::fs::PermissionsExt;
        for (name, text) in GUEST_TOOLS {
            let path = p.rootfs.join("usr/local/bin").join(name);
            let _ = fs::write(&path, text);
            let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o755));
        }
        let wp_dir = p.rootfs.join("usr/share/backgrounds/ilhanpc");
        let _ = fs::create_dir_all(&wp_dir);
        let _ = fs::write(wp_dir.join("ilhanpc-wallpaper.png"), WALLPAPER_PNG);
        // Mouse cursor theme (VioletVOutline); start.sh unpacks it.
        let cur_dir = p.rootfs.join("usr/share/ilhanpc");
        let _ = fs::create_dir_all(&cur_dir);
        let _ = fs::write(cur_dir.join("cursor-VioletVOutline.tar.gz"), CURSOR_TGZ);
        // "sudoedit" is the same wrapper under another name.
        let _ = fs::remove_file(p.rootfs.join("usr/local/bin/sudoedit"));
        let _ = std::os::unix::fs::symlink("sudo", p.rootfs.join("usr/local/bin/sudoedit"));
    }
    let shared = Path::new("/storage/emulated/0/IlhanPC");
    if fs::create_dir_all(shared).is_ok() {
        let _ = fs::write(shared.join("setup-wine.sh"), WINE_SH);
        let _ = fs::write(shared.join("gpu-check.sh"), GPU_SH);
        let _ = fs::write(shared.join("perf-report.sh"), PERF_SH);
        let _ = fs::write(shared.join("README.txt"), SHARED_README);
    }

    // The setup script is incremental (installs only what is missing), so it simply runs again whenever its text changes.
    let rev = format!("{:016x}", setup_text.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ b as u64).wrapping_mul(0x100_0000_01b3)));
    let rev_file = p.rootfs.join("root/.setup_rev");
    if fs::read_to_string(&rev_file).ok().as_deref() != Some(rev.as_str()) {
        sh.phase.store(PH_INSTALL, Ordering::SeqCst);
        sh.log(format!(
            "Checking / installing desktop packages with {} (only missing ones are downloaded)...",
            if p.ubuntu { "apt" } else { "apk" }
        ));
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
        let _ = fs::write(&rev_file, &rev);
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
    let (ws, hs) = (w.to_string(), h.to_string());
    let mut restarts = 0u32;
    // Experimental GPU bridge: idle (no process, no cost) until a guest program is started with `gpu`.
    let mut gpu = crate::gpu::Gpu::new(p);
    loop {
        // Remove leftovers from a previous run so we never map a stale framebuffer.
        let _ = fs::remove_file(p.xvfb_fb());
        let _ = fs::remove_file(p.x_socket());
        let mut desktop = proot(p, sh, &["/bin/sh", "/root/start.sh", &ws, &hs])?;
        sh.phase.store(PH_RUN, Ordering::SeqCst);
        let started = std::time::Instant::now();

        let status = loop {
            if sh.quit.load(Ordering::SeqCst) {
                let _ = desktop.kill();
                let _ = desktop.wait();
                return Ok(());
            }
            if let Some(st) = desktop.try_wait()? {
                break st;
            }
            gpu.poll(p, sh);
            std::thread::sleep(Duration::from_millis(300));
        };

        if sh.quit.load(Ordering::SeqCst) {
            return Ok(());
        }
        // Android sometimes kills child processes (memory pressure / phantom-process limit): start the desktop again.
        if started.elapsed() > Duration::from_secs(30) {
            restarts = 0;
        }
        restarts += 1;
        if restarts > 5 {
            return Err(io::Error::new(io::ErrorKind::Other, format!("desktop keeps stopping, last status: {status}")));
        }
        {
            use std::os::unix::process::ExitStatusExt;
            let mem = fs::read_to_string("/proc/meminfo")
                .ok()
                .and_then(|t| t.lines().find(|l| l.starts_with("MemAvailable:")).and_then(|l| l.split_whitespace().nth(1)?.parse::<u64>().ok()))
                .map(|kb| format!("{} MB free", kb / 1024))
                .unwrap_or_else(|| "memory unknown".into());
            let why = match status.signal() {
                Some(9) => "killed by Android (SIGKILL)",
                Some(_) => "ended by a signal",
                None => "exited by itself",
            };
            sh.log(format!(
                "Desktop stopped after {}s: {why} [{status}], {mem}. Restarting ({restarts}/5)...",
                started.elapsed().as_secs()
            ));
            if status.signal() == Some(9) {
                sh.log("Tip: Settings > Developer options > 'Disable child process restrictions' ON, and battery 'Unrestricted' for IlhanPC. Close extra Chromium tabs if memory is low.");
            }
        }
        // A dead desktop leaves guest programs behind: their proot is gone, so every system call that proot used to handle
        // now fails with "Function not implemented", and the old Xvfb still owns display :0 ("server already running").
        // Remove them all before starting again, otherwise the restart cannot succeed. The count also shows how many
        // processes the app had (Android limits child processes to about 32 unless "Disable child process restrictions" is on).
        let left = kill_leftovers();
        sh.log(format!("Cleaned up {left} leftover process(es) of the stopped desktop"));
        sh.phase.store(PH_START, Ordering::SeqCst);
        std::thread::sleep(Duration::from_millis(2000));
    }
}

/// Ubuntu first run: a small Alpine helper downloads and verifies the official Ubuntu base image (it has curl and
/// certificates), then the app unpacks it. Ok(false) means the app was closed meanwhile.
fn prepare_ubuntu(app: &AndroidApp, p: &Paths, sh: &Arc<Shared>) -> io::Result<bool> {
    let marker = p.data.join(".extracted-ubuntu");
    // Ubuntu 26.04 replaced 24.04: an install made by an older app version (no release file) is deleted and set up again.
    let release_file = p.data.join(".ubuntu-release");
    let release_ok = fs::read_to_string(&release_file).map(|t| t.trim() == UBUNTU_STAMP).unwrap_or(false);
    if marker.exists() && !release_ok {
        sh.phase.store(PH_EXTRACT, Ordering::SeqCst);
        sh.log(format!("Replacing the old Ubuntu with Ubuntu {UBUNTU_RELEASE} (the old system is deleted)..."));
        let _ = fs::remove_dir_all(&p.rootfs);
        let _ = fs::remove_file(&marker);
    }
    if marker.exists() {
        // The small Alpine helper was only needed for the download: free its space.
        if p.helper.exists() {
            let _ = fs::remove_dir_all(&p.helper);
        }
        let _ = fs::remove_file(p.data.join(".extracted-helper"));
        sh.log("Ubuntu already unpacked");
        return Ok(true);
    }
    let deb_arch = if cfg!(target_arch = "aarch64") {
        "arm64"
    } else if cfg!(target_arch = "arm") {
        "armhf"
    } else if cfg!(target_arch = "x86_64") {
        "amd64"
    } else {
        return Err(io::Error::new(
            io::ErrorKind::Other,
            "Ubuntu 26.04 has no image for 32-bit x86. Clear the app data and choose Alpine Linux instead.",
        ));
    };

    sh.phase.store(PH_EXTRACT, Ordering::SeqCst);
    let helper_mark = p.data.join(".extracted-helper");
    if !helper_mark.exists() {
        sh.log(format!("Unpacking the small helper system ({ALPINE_ARCH})..."));
        let _ = fs::remove_dir_all(&p.helper);
        fs::create_dir_all(&p.helper)?;
        extract_rootfs(app, &p.helper, sh)?;
        fs::write(&helper_mark, b"ok")?;
    }
    fs::create_dir_all(p.helper.join("root"))?;
    fs::create_dir_all(p.helper.join("tmp"))?;
    fs::create_dir_all(p.helper.join("mnt/data"))?;
    fs::write(p.helper.join("root/ub-fetch.sh"), UBUNTU_FETCH_SH)?;

    sh.phase.store(PH_INSTALL, Ordering::SeqCst);
    sh.progress.store(0, Ordering::SeqCst);
    sh.log("Downloading the official Ubuntu 26.04 LTS base image (first run, needs internet)...");
    let binds = [(p.data.display().to_string(), "/mnt/data".to_string())];
    let progress_file = p.helper.join("root/.progress");
    let mut child = proot_in(p, sh, &p.helper, &binds, &["/bin/sh", "/root/ub-fetch.sh", deb_arch])?;
    loop {
        if sh.quit.load(Ordering::SeqCst) {
            let _ = child.kill();
            return Ok(false);
        }
        if let Ok(t) = fs::read_to_string(&progress_file) {
            if let Ok(n) = t.trim().parse::<u32>() {
                sh.progress.store(n.min(100), Ordering::SeqCst);
            }
        }
        match child.try_wait()? {
            Some(st) if st.success() => break,
            Some(st) => return Err(io::Error::new(io::ErrorKind::Other, format!("Ubuntu download failed, exit status: {st}"))),
            None => std::thread::sleep(Duration::from_millis(400)),
        }
    }

    sh.phase.store(PH_EXTRACT, Ordering::SeqCst);
    sh.log("Unpacking Ubuntu...");
    let tarball = p.data.join("ubuntu-base.tar.gz");
    let _ = fs::remove_dir_all(&p.rootfs);
    fs::create_dir_all(&p.rootfs)?;
    let n = extract_targz(File::open(&tarball)?, &p.rootfs, sh)?;
    let _ = fs::remove_file(&tarball);
    fs::write(&marker, b"ok")?;
    let _ = fs::write(&release_file, UBUNTU_STAMP);
    let _ = fs::remove_dir_all(&p.helper);
    let _ = fs::remove_file(&helper_mark);
    sh.log(format!("Ubuntu unpacked ({n} entries)"));
    Ok(true)
}

/// Unpacks one tar entry. Android does not let an app create hard links in its own storage, so a hard-link entry that fails
/// becomes a symbolic link to the same file inside the system (Ubuntu 26.04 stores the whole Rust coreutils set as hard links).
fn unpack_entry<R: Read>(entry: &mut tar::Entry<R>, dest: &Path) -> io::Result<()> {
    let is_hard = entry.header().entry_type().is_hard_link();
    let own_path = entry.path().ok().map(|c| c.to_path_buf());
    let link_target = if is_hard { entry.link_name().ok().flatten().map(|c| c.to_path_buf()) } else { None };
    match entry.unpack_in(dest) {
        Ok(_) => Ok(()),
        Err(e) => {
            // Keep only plain path parts ("./usr/bin/x" -> "usr/bin/x"); anything with ".." or an absolute start is refused.
            let plain = |q: &Path| -> Option<PathBuf> {
                let mut out = PathBuf::new();
                for c in q.components() {
                    match c {
                        std::path::Component::Normal(s) => out.push(s),
                        std::path::Component::CurDir => {}
                        _ => return None,
                    }
                }
                if out.as_os_str().is_empty() {
                    None
                } else {
                    Some(out)
                }
            };
            if let (Some(own), Some(target)) = (own_path.as_deref().and_then(plain), link_target.as_deref().and_then(plain)) {
                let dst = dest.join(&own);
                if let Some(parent) = dst.parent() {
                    let _ = fs::create_dir_all(parent);
                }
                let _ = fs::remove_file(&dst);
                if std::os::unix::fs::symlink(Path::new("/").join(&target), &dst).is_ok() {
                    return Ok(());
                }
            }
            Err(e)
        }
    }
}

fn extract_targz<R: Read>(r: R, dest: &Path, sh: &Shared) -> io::Result<usize> {
    let gz = flate2::read::GzDecoder::new(r);
    let mut ar = tar::Archive::new(gz);
    ar.set_preserve_permissions(true);
    ar.set_unpack_xattrs(false);
    let mut n = 0usize;
    for entry in ar.entries()? {
        let mut entry = entry?;
        if let Err(e) = unpack_entry(&mut entry, dest) {
            sh.log(format!("skip {:?}: {e}", entry.path().ok()));
        }
        n += 1;
        if n % 200 == 0 {
            sh.log(format!("  unpacked {n} entries"));
        }
    }
    Ok(n)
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
        if let Err(e) = unpack_entry(&mut entry, dest) {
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
    proot_in(p, sh, &p.rootfs, &[], cmd)
}

/// Starts `cmd` inside the system at `root`; `extra` are additional (phone path, guest path) bind mounts.
fn proot_in(p: &Paths, sh: &Arc<Shared>, root: &Path, extra: &[(String, String)], cmd: &[&str]) -> io::Result<Child> {
    sh.log(format!("$ proot ... {}", cmd.join(" ")));
    let extra_binds: Vec<String> = extra.iter().flat_map(|(a, b)| ["-b".to_string(), format!("{a}:{b}")]).collect();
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
        .arg(root)
        .args(["-b", "/dev", "-b", "/proc", "-b", "/sys", "-w", "/root"])
        .arg("-b")
        .arg(format!("{}:/dev/shm", root.join("tmp").display()))
        .args(&sdcard_bind)
        .args(&extra_binds)
        .args([
            "/usr/bin/env",
            "-i",
            "HOME=/root",
            "USER=root",
            "TERM=xterm-256color",
            "LANG=C.UTF-8",
            "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/root/.local/bin",
        ])
        .args(cmd)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    // Performance mode: the whole guest (Xvfb, desktop, apps) may use ALL cores and runs at a raised priority
    // (inherited by every guest process). Both calls are best effort: the system may refuse, nothing breaks then.
    {
        use std::os::unix::process::CommandExt;
        let ncpu = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(1).min(64);
        let mask: u64 = if ncpu >= 64 { u64::MAX } else { (1u64 << ncpu) - 1 };
        unsafe {
            c.pre_exec(move || {
                libc::sched_setaffinity(0, 8, &mask as *const u64 as *const libc::cpu_set_t);
                libc::setpriority(libc::PRIO_PROCESS as _, 0, -6);
                Ok(())
            });
        }
        sh.log(format!("Performance mode: guest may use all {ncpu} CPU cores, raised priority"));
    }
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
                        // Harmless GLib/proot warnings that appear hundreds of times: not worth the log space or time.
                        if s.contains("faccessat doesn't support") || s.contains("SESSION_MANAGER") {
                            line.clear();
                            continue;
                        }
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
