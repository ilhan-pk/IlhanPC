//! EXPERIMENTAL GPU bridge. It stays completely off until a program in the guest is started with `gpu`.
//!
//! Chain: program in the guest -> Mesa "virpipe" -> unix socket /tmp/.virgl_test -> virgl test server (a native
//! Termux build bundled as libvirgl_test_server*.so) -> ANGLE (OpenGL ES on Vulkan) or the phone's own GLES -> GPU.
//!
//! Protocol with the guest (all files live in the guest's /tmp = <rootfs>/tmp):
//!   /tmp/.gpu-request   the guest writes "angle" or "android"; we read it, delete it and start the server
//!   /tmp/.gpu-status    we write "running <mode>" or "failed: <reason>"
//!   /tmp/.virgl_test    the server's socket
//!   /tmp/virgl-server.log   the server's own output (shown by `gpu check`)

use crate::boot::{Paths, Shared};
use std::fs::{self, File};
use std::io::Write;
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::Arc;

const REQUEST: &str = "tmp/.gpu-request";
const STATUS: &str = "tmp/.gpu-status";
const SOCKET: &str = "tmp/.virgl_test";
const SERVER_LOG: &str = "tmp/virgl-server.log";

pub struct Gpu {
    child: Option<Child>,
    mode: &'static str,
}

impl Gpu {
    pub fn new(p: &Paths) -> Gpu {
        // Leftovers of a previous run (the server died with the app): the guest must never trust them.
        for f in [SOCKET, STATUS, REQUEST] {
            let _ = fs::remove_file(p.rootfs.join(f));
        }
        // What this build contains, for `gpu check` (the guest cannot see the app's library folder).
        let mut files = String::new();
        if let Ok(rd) = fs::read_dir(&p.libdir) {
            let mut names: Vec<(String, u64)> = rd
                .flatten()
                .filter_map(|e| {
                    let n = e.file_name().to_string_lossy().to_string();
                    let wanted = [
                        "libvirgl",
                        "libEGL_angle",
                        "libEGL_angl2",
                        "libEGL_angl3",
                        "libdrm",
                        "libc++",
                        "libGLES",
                        "libepoxy",
                        "libfeature_support",
                    ]
                    .iter()
                    .any(|w| n.starts_with(w));
                    wanted.then(|| (n, e.metadata().map(|m| m.len()).unwrap_or(0)))
                })
                .collect();
            names.sort();
            for (n, len) in names {
                files.push_str(&format!("{n} ({} KB)\n", len / 1024));
            }
        }
        if files.is_empty() {
            files.push_str("none: this build has no GPU files (the download in the build failed or was skipped)\n");
        }
        let _ = fs::write(p.rootfs.join("tmp/.gpu-files"), files);
        Gpu { child: None, mode: "angle" }
    }

    /// Called a few times per second from the desktop supervision loop. Cheap: one failed file read when idle.
    pub fn poll(&mut self, p: &Paths, sh: &Arc<Shared>) {
        if let Some(c) = self.child.as_mut() {
            if let Ok(Some(st)) = c.try_wait() {
                sh.log(format!("GPU server stopped: {st}"));
                self.child = None;
                let _ = fs::remove_file(p.rootfs.join(SOCKET));
                set_status(p, &format!("failed: the server stopped ({st}), see /tmp/virgl-server.log"));
            }
        }
        let req = p.rootfs.join(REQUEST);
        let Ok(text) = fs::read_to_string(&req) else { return };
        let _ = fs::remove_file(&req);
        if text.trim() == "diag" {
            spawn_diag(p);
            return;
        }
        let mode: &'static str = match text.trim() {
            "android" => "android",
            "angle2" => "angle2",
            "angle3" => "angle3",
            _ => "angle",
        };
        if self.child.is_some() && self.mode == mode {
            return; // already running in this mode
        }
        self.stop(p);
        self.mode = mode;
        match start(p, mode) {
            Ok(child) => {
                sh.log(format!("GPU bridge: server started ({mode} mode)"));
                self.child = Some(child);
                set_status(p, &format!("running {mode}"));
            }
            Err(e) => {
                sh.log(format!("GPU bridge: {e}"));
                set_status(p, &format!("failed: {e}"));
            }
        }
    }

    fn stop(&mut self, p: &Paths) {
        if let Some(mut c) = self.child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
        let _ = fs::remove_file(p.rootfs.join(SOCKET));
        let _ = fs::remove_file(p.rootfs.join(STATUS));
    }
}

impl Drop for Gpu {
    fn drop(&mut self) {
        if let Some(mut c) = self.child.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }
}

fn set_status(p: &Paths, text: &str) {
    let _ = fs::write(p.rootfs.join(STATUS), text);
}

fn start(p: &Paths, mode: &str) -> Result<Child, String> {
    // Termux 1.3 ships ONE server (bin/virgl_test_server_android is a link to it); the mode only changes which EGL/GLES it finds.
    let Some(name) = ["libvirgl_test_server.so", "libvirgl_test_server_android.so"].into_iter().find(|n| p.libdir.join(n).exists()) else {
        return Err(
            "libvirgl_test_server.so is not part of this build (the GPU files could not be downloaded when the app was built)".into()
        );
    };
    let bin = p.libdir.join(name);
    let sock = p.rootfs.join(SOCKET);
    let _ = fs::remove_file(&sock);
    if sock.as_os_str().len() > 100 {
        return Err(format!("the socket path is too long for a unix socket ({} bytes): {}", sock.as_os_str().len(), sock.display()));
    }

    // The server (libepoxy inside it) asks for libEGL / libGLESv2 by their usual names (libEGL.so.1, libGLESv2.so.2 ...); the build step cut
    // the absolute Termux paths down to those bare names. This folder is searched first and decides who answers:
    // angle   : ANGLE (OpenGL ES on Vulkan, "vulkan-null" build), bundled in the app as lib*_angle.so
    // angle2  : ANGLE's plain "vulkan" build, bundled with the name ending changed to lib*_angl2.so
    // angle3  : ANGLE's "gl" build (ANGLE on top of the phone's own OpenGL ES), lib*_angl3.so. It must NOT offer plain libEGL.so / libGLESv2.so,
    //           because that backend loads the phone's libraries by those names and would find itself.
    // android : the phone's own OpenGL ES driver in /system/lib64
    let dir = p.data.join("gpu").join(mode);
    fs::create_dir_all(&dir).map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
    let mut links: Vec<(String, std::path::PathBuf)> = Vec::new();
    if mode == "android" {
        let sys = Path::new("/system/lib64");
        for (base, ver) in [("libEGL", "1"), ("libGLESv2", "2"), ("libGLESv1_CM", "1")] {
            for name in [format!("{base}.so"), format!("{base}.so.{ver}")] {
                links.push((name, sys.join(format!("{base}.so"))));
            }
        }
        if !sys.join("libEGL.so").exists() || !sys.join("libGLESv2.so").exists() {
            return Err("the phone's own libEGL.so / libGLESv2.so were not found in /system/lib64".into());
        }
    } else {
        let end = match mode {
            "angle2" => "angl2",
            "angle3" => "angl3",
            _ => "angle",
        };
        if !p.libdir.join(format!("libEGL_{end}.so")).exists() || !p.libdir.join(format!("libGLESv2_{end}.so")).exists() {
            return Err(format!(
                "the ANGLE libraries for the {mode} mode (libEGL_{end}.so, libGLESv2_{end}.so) are not part of this build"
            ));
        }
        for (base, ver) in [("libEGL", "1"), ("libGLESv2", "2"), ("libGLESv1_CM", "1")] {
            let target = p.libdir.join(format!("{base}_{end}.so"));
            links.push((format!("{base}.so.{ver}"), target.clone()));
            if mode != "angle3" {
                links.push((format!("{base}.so"), target));
            }
        }
        // ANGLE's own files, under their own names, so they find each other without the whole library folder on the search path.
        if let Ok(rd) = fs::read_dir(&p.libdir) {
            for e in rd.flatten() {
                let n = e.file_name().to_string_lossy().to_string();
                if n.ends_with(&format!("_{end}.so")) {
                    links.push((n, e.path()));
                }
            }
        }
    }
    for (name, target) in &links {
        if target.exists() {
            let l = dir.join(name);
            let _ = fs::remove_file(&l);
            let _ = std::os::unix::fs::symlink(target, &l);
        }
    }
    // Order matters: the phone's own directories come BEFORE the app's library folder, so a bundled library that happens to have the name of a
    // system one (libdrm.so, for example) can never replace what the phone's Vulkan / OpenGL drivers load themselves.
    let ld = format!("{}:/system/lib64:/vendor/lib64:{}", dir.display(), p.libdir.display());

    let mut log = File::create(p.rootfs.join(SERVER_LOG)).map_err(|e| format!("cannot write the server log: {e}"))?;
    let _ = writeln!(log, "# {name} mode={mode}\n# LD_LIBRARY_PATH={ld}\n# socket={}", sock.display());
    let log2 = log.try_clone().map_err(|e| e.to_string())?;
    Command::new(&bin)
        .env("LD_LIBRARY_PATH", &ld)
        .env("TMPDIR", p.rootfs.join("tmp"))
        .env("HOME", &p.data)
        // The phone's own EGL has no "surfaceless" platform (that is a Mesa extension), so only the ANGLE modes may ask for it.
        .args(if mode == "android" { vec!["--use-gles"] } else { vec!["--use-egl-surfaceless", "--use-gles"] })
        // "=" form on purpose: some virglrenderer versions do not accept the path as a separate argument.
        .arg(format!("--socket-path={}", sock.display()))
        .stdin(Stdio::null())
        .stdout(Stdio::from(log))
        .stderr(Stdio::from(log2))
        .spawn()
        .map_err(|e| format!("cannot start {name}: {e}"))
}

/// Collects what the phone says about its graphics stack for `gpu check`: the C++ probe (once as a separate process, like the virgl server,
/// and once inside the app process, where the phone's graphics environment is set up), then properties, driver files and the app's own
/// log. Runs in a thread, because none of this may ever stall the desktop loop. The guest reads /tmp/gpu-android.txt.
fn spawn_diag(p: &Paths) {
    let out = p.rootfs.join("tmp/gpu-android.txt");
    let tmp = p.rootfs.join("tmp/.gpu-android.tmp");
    let tmpdir = p.rootfs.join("tmp");
    let libdir = p.libdir.clone();
    std::thread::spawn(move || {
        let mut text = String::new();
        text.push_str(&probe_process(&libdir, &tmpdir));
        text.push_str(&probe_in_app(&libdir, &tmpdir));
        let script = r#"
echo "== phone"
for k in ro.product.model ro.build.version.release ro.build.version.sdk ro.board.platform ro.hardware ro.hardware.vulkan ro.hardware.egl ro.soc.model ro.soc.manufacturer; do echo "$k = $(getprop $k)"; done
echo "== Vulkan / EGL files"
ls -l /system/lib64/libvulkan.so /system/lib64/libEGL.so 2>&1
ls /vendor/lib64/hw 2>&1 | grep -i -E 'vulkan|gralloc'
ls /vendor/lib64/egl 2>&1 | head -n 8
echo "== the app's own log about graphics (logcat)"
logcat -d -t 1500 2>&1 | grep -i -E 'vulkan|angle|libEGL|virgl|mali|libhardware|sphal|gralloc|denied|vk_|egl' | tail -n 40
"#;
        match Command::new("/system/bin/sh").arg("-c").arg(script).stdin(Stdio::null()).output() {
            Ok(o) => {
                text.push_str(&String::from_utf8_lossy(&o.stdout));
                text.push_str(&String::from_utf8_lossy(&o.stderr));
            }
            Err(e) => text.push_str(&format!("cannot run /system/bin/sh: {e}\n")),
        }
        let _ = fs::write(&tmp, text);
        let _ = fs::rename(&tmp, &out);
    });
}

/// Waits for a child for at most `secs` seconds (a graphics driver can hang); returns how it ended.
fn wait_limited(c: &mut Child, secs: u64) -> String {
    let start = std::time::Instant::now();
    loop {
        match c.try_wait() {
            Ok(Some(st)) => return format!("ended: {st}"),
            Ok(None) => {}
            Err(e) => return format!("cannot wait: {e}"),
        }
        if start.elapsed().as_secs() >= secs {
            let _ = c.kill();
            let _ = c.wait();
            return format!("did not finish in {secs} s, killed");
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}

/// The probe as a separate process: the same situation the virgl server is in.
fn probe_process(libdir: &Path, tmpdir: &Path) -> String {
    let exe = libdir.join("libgpuprobe_exe.so");
    if !exe.exists() {
        return "##### probe as a separate process: libgpuprobe_exe.so is not part of this build\n".into();
    }
    let file = tmpdir.join(".probe-exe.txt");
    let Ok(f) = File::create(&file) else {
        return "##### probe as a separate process: cannot create the output file\n".into();
    };
    let Ok(f2) = f.try_clone() else {
        return "##### probe as a separate process: cannot share the output file\n".into();
    };
    let ld = format!("/system/lib64:/vendor/lib64:{}", libdir.display());
    let how = match Command::new(&exe).arg(libdir).env("LD_LIBRARY_PATH", ld).stdin(Stdio::null()).stdout(f).stderr(f2).spawn() {
        Ok(mut c) => wait_limited(&mut c, 30),
        Err(e) => format!("cannot start: {e}"),
    };
    format!("##### probe as a separate process (like the virgl server) - {how}\n{}\n", fs::read_to_string(&file).unwrap_or_default())
}

/// The probe inside the app process (in a forked copy, so a crashing driver cannot take the app down).
fn probe_in_app(libdir: &Path, tmpdir: &Path) -> String {
    use std::ffi::{CStr, CString};
    use std::os::unix::ffi::OsStrExt;
    let so = libdir.join("libgpuprobe.so");
    if !so.exists() {
        return "##### probe inside the app: libgpuprobe.so is not part of this build\n".into();
    }
    let file = tmpdir.join(".probe-app.txt");
    let _ = fs::remove_file(&file);
    let (Ok(so_c), Ok(out_c), Ok(dir_c)) =
        (CString::new(so.as_os_str().as_bytes()), CString::new(file.as_os_str().as_bytes()), CString::new(libdir.as_os_str().as_bytes()))
    else {
        return "##### probe inside the app: bad path\n".into();
    };
    type Run = unsafe extern "C" fn(*const libc::c_char, *const libc::c_char) -> libc::c_int;
    let how = unsafe {
        let handle = libc::dlopen(so_c.as_ptr(), libc::RTLD_NOW);
        if handle.is_null() {
            let e = libc::dlerror();
            let msg = if e.is_null() { String::new() } else { CStr::from_ptr(e).to_string_lossy().to_string() };
            return format!("##### probe inside the app: dlopen failed: {msg}\n");
        }
        let sym = libc::dlsym(handle, c"gpuprobe_run".as_ptr());
        if sym.is_null() {
            return "##### probe inside the app: gpuprobe_run not found\n".into();
        }
        let run: Run = std::mem::transmute(sym);
        let pid = libc::fork();
        if pid < 0 {
            return "##### probe inside the app: fork failed\n".into();
        }
        if pid == 0 {
            run(out_c.as_ptr(), dir_c.as_ptr());
            libc::_exit(0);
        }
        let start = std::time::Instant::now();
        let mut status: libc::c_int = 0;
        loop {
            if libc::waitpid(pid, &mut status, libc::WNOHANG) == pid {
                break if libc::WIFEXITED(status) {
                    format!("ended: exit {}", libc::WEXITSTATUS(status))
                } else {
                    format!("CRASHED: signal {}", libc::WTERMSIG(status))
                };
            }
            if start.elapsed().as_secs() >= 30 {
                libc::kill(pid, libc::SIGKILL);
                libc::waitpid(pid, &mut status, 0);
                break "did not finish in 30 s, killed".to_string();
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
    };
    format!("##### probe inside the app process - {how}\n{}\n", fs::read_to_string(&file).unwrap_or_default())
}
