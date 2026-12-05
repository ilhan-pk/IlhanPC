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
                    let wanted = ["libvirgl", "libEGL_angle", "libEGL_angl2", "libGLES", "libepoxy", "libfeature_support"]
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
        let mode: &'static str = match text.trim() {
            "android" => "android",
            "angle2" => "angle2",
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

    // The server (libepoxy inside it) asks for libEGL / libGLESv2 under their usual names, with and without a version number.
    // angle   : those names lead to ANGLE (OpenGL ES on Vulkan, "vulkan-null" build), bundled in the app as lib*_angle.so
    // angle2  : the same with ANGLE's plain "vulkan" build, bundled with the name ending changed to lib*_angl2.so
    // android : those names lead to the phone's own OpenGL ES driver in /system/lib64
    let sub = mode;
    let sources: [(&str, &str, std::path::PathBuf); 3] = match mode {
        "android" => {
            let sys = Path::new("/system/lib64");
            [
                ("libEGL", "1", sys.join("libEGL.so")),
                ("libGLESv2", "2", sys.join("libGLESv2.so")),
                ("libGLESv1_CM", "1", sys.join("libGLESv1_CM.so")),
            ]
        }
        _ => {
            let end = if mode == "angle2" { "angl2" } else { "angle" };
            [
                ("libEGL", "1", p.libdir.join(format!("libEGL_{end}.so"))),
                ("libGLESv2", "2", p.libdir.join(format!("libGLESv2_{end}.so"))),
                ("libGLESv1_CM", "1", p.libdir.join(format!("libGLESv1_CM_{end}.so"))),
            ]
        }
    };
    if !sources[0].2.exists() || !sources[1].2.exists() {
        return Err(if mode == "android" {
            "the phone's own libEGL.so / libGLESv2.so were not found in /system/lib64".to_string()
        } else {
            format!("the ANGLE libraries for the {mode} mode ({}) are not part of this build", sources[0].2.display())
        });
    }
    let dir = p.data.join("gpu").join(sub);
    fs::create_dir_all(&dir).map_err(|e| format!("cannot create {}: {e}", dir.display()))?;
    for (base, ver, target) in &sources {
        if !target.exists() {
            continue;
        }
        for link in [format!("{base}.so"), format!("{base}.so.{ver}")] {
            let l = dir.join(link);
            let _ = fs::remove_file(&l);
            let _ = std::os::unix::fs::symlink(target, &l);
        }
    }
    let ld = format!("{}:{}", dir.display(), p.libdir.display());

    let mut log = File::create(p.rootfs.join(SERVER_LOG)).map_err(|e| format!("cannot write the server log: {e}"))?;
    let _ = writeln!(log, "# {name} mode={mode}\n# LD_LIBRARY_PATH={ld}\n# socket={}", sock.display());
    let log2 = log.try_clone().map_err(|e| e.to_string())?;
    Command::new(&bin)
        .env("LD_LIBRARY_PATH", &ld)
        .env("TMPDIR", p.rootfs.join("tmp"))
        .env("HOME", &p.data)
        .args(["--use-egl-surfaceless", "--use-gles"])
        // "=" form on purpose: some virglrenderer versions do not accept the path as a separate argument.
        .arg(format!("--socket-path={}", sock.display()))
        .stdin(Stdio::null())
        .stdout(Stdio::from(log))
        .stderr(Stdio::from(log2))
        .spawn()
        .map_err(|e| format!("cannot start {name}: {e}"))
}
