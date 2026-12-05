# IlhanPC

Android app (landscape) that runs **Ubuntu 26.04 LTS** (arm64, x86_64) with the **Xfce** desktop (Openbox, Yaru look) inside it;
32-bit x86 phones and old installs run **Alpine Linux 3.24** with Xfce.
App code is pure Rust on the NDK (`android-activity` NativeActivity). No Java/Kotlin, no VNC.

## How it works
- Alpine minirootfs is bundled in the APK and unpacked on first launch (Rust: `flate2` + `tar`).
- `proot` (prebuilt, shipped as `libproot.so`) runs the rootfs without root.
- First launch runs `guest/setup.sh`: `apk add` Xvfb + Xfce + Thunar/Mousepad/terminal (needs internet, a few minutes; progress bar on screen).
- `guest/start.sh` starts **Xvfb with `-fbdir`**, so the screen is a memory-mapped file. The app reads it directly and blits to the Android surface (only when the picture changed), and sends input through the X **XTEST** extension using `x11rb`.
- Smoothness: guest screen capped at 720p (Android scales it in hardware), xfwm4 compositor off, unchanged frames skipped.

## Controls
| Gesture | Action |
|---|---|
| Tap / drag | Left click / drag |
| Long press | Right click |
| Two-finger drag | Mouse wheel |
| Back button | Show / hide on-screen keyboard |
| Bluetooth/USB keyboard | Typed into the desktop |

## Build
Push to GitHub; `.github/workflows/build.yml` builds the APK (Actions tab -> artifact `IlhanPC-apk`, or attach to a release by pushing a `v*` tag).

Local: `./scripts/fetch_rootfs.sh && ./scripts/fetch_proot.sh && cargo ndk -t arm64-v8a -o app/src/main/jniLibs build --release && gradle assembleRelease`

## Notes
- `targetSdk` is 28 so the guest may exec from app storage. Sideload only.
- Logs from the guest: `files/guest.log` in the app's private storage.
- Android may kill the background process; there is no foreground service (that needs Java).

## Beta release for testers

1. Push your changes to `main`, then create and push a tag:
   `git tag v0.1.0-beta.1 && git push origin v0.1.0-beta.1`
2. GitHub Actions builds the APK and publishes a **pre-release** named `IlhanPC v0.1.0-beta.1` with
   `IlhanPC-v0.1.0-beta.1.apk` and a `.sha256` checksum attached. Tags with a `-` (like `-beta.1`) are pre-releases.
   The next beta uses a new tag, for example `v0.1.0-beta.2`.
3. Download page: put the repository on GitHub Pages (Settings > Pages > Deploy from a branch > `main` > `/docs`).
   The page in `docs/` reads the newest release by itself, nothing to edit per release.
4. Testers need to be able to open the releases: the repository must be public. If it is public, keep the signing
   key out of it: add the repository secrets `KEYSTORE_B64` (`base64 -w0 ilhanpc.keystore`) and `KEYSTORE_PASSWORD`,
   then remove `ilhanpc.keystore` from the repository (CI signs with the secrets, same key, updates still install).

## Ubuntu by default

A fresh install sets up **Ubuntu 26.04 LTS** (Resolute Raccoon): a small Alpine helper (the only thing bundled in the APK) downloads the
official `ubuntu-base` image from `cdimage.ubuntu.com` over https and checks its SHA-256 against the list on the same
server, the app unpacks it, then `guest/ubuntu-setup.sh` installs Xvfb, the Xfce panel/desktop, Openbox and everyday tools
with apt. The helper is deleted again once Ubuntu is installed. The system is stored in `.distro` in the app data.

- Existing Alpine installs keep running as Alpine (nothing is deleted or migrated).
- 32-bit x86 phones get Alpine Linux, because Ubuntu 26.04 has no image for them.
- No web browser is installed on Ubuntu automatically (Chromium/Firefox are snaps there), see below.
- Optional: Applications > "Ubuntu look" installs the Yaru theme, icons and Ubuntu wallpaper.

## Web browser, games and sudo

- **Web browser:** none is installed automatically. The globe icon in the panel (and links in other programs) runs
  `ilhanpc-browser`: it opens Firefox or Chromium if one exists, otherwise it offers to install Firefox in a terminal.
  On Ubuntu the browser comes from Mozilla's own apt repository (https://packages.mozilla.org/apt), because Ubuntu's
  Firefox/Chromium packages are Snap stubs and Snap cannot run in proot. The repository key is fingerprint-checked
  before use. Only 64-bit CPUs (arm64, amd64) are supported. Also in the menu: Applications > "Install Web Browser (Firefox)".
- **Games:** Applications > "Install games (Neverball, SuperTux)" installs them on demand. A program that is not
  installed (for example typing `neverball` in the program launcher) simply fails with "No such file or directory".
- **sudo:** `sudo` works in the terminal and in scripts. The whole system already runs as root inside proot, so
  `/usr/local/bin/sudo` is a small wrapper that accepts the usual options (`-i`, `-s`, `-E`, `-H`, `-n`, `-S`, `-e`,
  `-l`, `VAR=value`) and runs the command with no password. `sudo -u <other user>` is refused (there are no other users).

## Wallpaper

The IlhanPC logo wallpaper (`guest/wallpaper.png`, stored in the guest as
`/usr/share/backgrounds/ilhanpc/`) is applied once (marker `/root/.wallpaper_done4`). A video "live wallpaper" was tried and removed
again: repainting it behind moving windows was too slow without a GPU. After that the choice belongs to the user: right-click the desktop >
Desktop Settings. To get the default back, delete `/root/.wallpaper_done` inside the system and restart the app.

## Ubuntu look

The desktop is Xfce + Openbox. (GNOME was tried and removed again: with CPU-only drawing it was far too slow, about
1 frame per second. `ubuntu-setup.sh` takes it off existing installs once.) To look like Ubuntu, a fresh Ubuntu install gets, with no extra step:

- the Yaru theme, Yaru icons and the Ubuntu font (installed by `guest/ubuntu-setup.sh`, applied by `start.sh`),
- dark panels, and the bottom dock moved to the left edge (done once on the first start, marker `/root/.dock_done`).

Both can be changed in Settings afterwards. To go back to the plain look: put `Adwaita` into `/root/.theme_gtk` and
`/root/.theme_icons`, and delete `/root/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml` (then restart the app).
Applications > "Ubuntu look" still installs the Ubuntu wallpapers.

## Python, pip and building from source

- `pip install` works anywhere. Ubuntu and Alpine normally refuse it ("externally-managed-environment", PEP 668); this
  is a private single-user container, so `/etc/pip.conf` (written on every start) allows it. Virtual environments
  (`python3 -m venv`) work as usual, `python3-venv`, `python3-pip`, `python3-tk`, `pipx` and `python` are installed on Ubuntu.
- `/usr/local/bin/pip` (and `pip3`) is a thin wrapper around the real pip: `pip install tkinter` explains that tkinter
  comes with Python (python3-tk), a package that needs a compiler gets the build tools installed once (then retried),
  and "installed by debian" upgrade errors are retried with `--ignore-installed`.
- Applications > "Install developer tools" (`ilhanpc-devtools`): compiler, make, cmake, Python headers, common
  libraries, Node.js + npm, git, and the libraries Qt programs from pip need.
- Qt WebEngine and Electron apps run without their sandbox (it cannot start in proot); `QT_X11_NO_MITSHM=1` is set.

## Electron programs (Visual Studio Code, Discord, ...)

Electron and Chrome-style programs show a grey/blank window or refuse to start in proot unless they run with
`--no-sandbox --disable-gpu --disable-dev-shm-usage`. On every start `ilhanpc-electron --fix-menu` looks through
`/usr/share/applications` for such programs (a `chrome-sandbox` or `app.asar` next to the binary) and puts a copy of their
menu entry into `/usr/local/share/applications` that starts them through `/usr/local/bin/ilhanpc-electron`, which adds
those flags (Visual Studio Code also gets its own `--user-data-dir`, which it requires as root). It also creates
`/usr/local/bin/code`, so `code .` works in a terminal. Launchers that were not made by this tool are left alone.

## OpenCode (AI coding agent)

Applications > "OpenCode (AI coding agent)" (Ubuntu only) runs `ilhanpc-opencode` in a terminal. The first time it asks
to install OpenCode with the installer from its documentation (`curl -fsSL https://opencode.ai/v2/install | bash`,
needs internet and a few hundred MB). The program ends up in `~/.opencode/bin` and is linked as `/usr/local/bin/opencode`,
so `opencode` also works in any terminal. If the installer's program does not start here, the npm package `@opencode/cli`
is tried (needs Node.js: Applications > "Install developer tools"). OpenCode has no model of its own: inside it type
`/connect` and choose a provider (API key or account); `ilhanpc-opencode auth login` does the same from the shell, and any
other arguments are passed on to `opencode`. Only 64-bit CPUs are supported; whether the Linux arm64 build runs inside
proot has not been confirmed on a device yet.

## Cursor, theme and cyber look

- **Mouse cursor:** the VioletVOutline cursor theme (MIT, trimmed to sizes 24-64) is inside the app (`guest/cursor-VioletVOutline.tar.gz`)
  and is unpacked on every start when the app version changed. It is set through `XCURSOR_THEME`, `/usr/share/icons/default` and
  the Xfce settings (size 32).
- **Miserable theme (opt-in):** Applications > "Miserable theme" (`ilhanpc-theme`, Ubuntu only, needs internet) builds the Lavanda GTK theme
  (dark, compact) from vinceliuice/Lavanda-gtk-theme and copies the fonts, wallpapers (under 3 MB each), `gtk.css` and terminal colours from
  https://github.com/mehedirm6244/Miserable_Xfce (branch Serenade). `ilhanpc-theme undo` goes back. The eww widgets, picom animations, skippy-xd, rofi
  and Kvantum of that setup are not used on purpose: they need an animated compositor and GPU drawing, which is slow without a GPU.
  The Miserable_Xfce repository itself does not contain the GTK/window themes, so the script builds Lavanda; whether the exact "Tokyo" variant
  exists depends on the upstream repository and has not been tested on a device.
- **Cyber look:** the terminal is green on black (set once; your own terminal settings are kept afterwards) and bash gets a two-line
  prompt, a short banner and the aliases `cyber`, `scan <host>`, `myip`, `ports` (`/etc/ilhanpc-cyber.sh`).
- **Cyber toolkit:** Applications > "Cyber toolkit" (`ilhanpc-security`) installs nmap, netcat, socat, whois, dig, nikto, sqlmap, hydra, john,
  gobuster, ffuf, masscan, sslscan, whatweb, binwalk, exiftool, steghide, foremost and more (one by one, with a fallback if a package is missing;
  Wireshark optional). Use it only on systems you own or have written permission to test. There is no root on the phone, so raw sockets and Wi-Fi
  monitor mode do not work: nmap runs as a TCP connect scan, aircrack-style Wi-Fi capture and most packet sniffing are not possible.

## Speed notes

- The whole guest may use all CPU cores at a raised priority (set when proot starts, best effort).
- `start.sh` pins Xvfb and the window manager to the phone's fast cores when the core speeds can be read from
  `/sys/devices/system/cpu/cpu*/cpufreq/cpuinfo_max_freq` and at least two cores are faster than the slowest ones (`/tmp/pin.log` says
  what was pinned). Create `/root/.no_pin` to switch it off. Not measured on a device yet.
- GTK4 and Qt Quick programs draw on the CPU directly (`GSK_RENDERER=cairo`, `QT_QUICK_BACKEND=software`).
- `/root/.hushlogin` and `/root/.sudo_as_admin_successful` are created so that new terminals do not run `groups` (it printed one warning per
  Android group id and cost an extra process under proot).
- Research notes (what was looked at and not used): the main slowness of proot is `ptrace` (every system call goes through the tracer), so
  start-up of programs and anything that touches many files is slow, while pure CPU work is not. "Proroot"-style replacements
  (https://github.com/termux/termux-app/issues/5245) are closed source / unproven, GPU drivers for the phone's Mali do not work in a
  proot, so the CPU renderer (llvmpipe) stays (an opt-in virgl/ANGLE bridge is described in "GPU bridge" below). What was added instead: fewer start-up probes (`GTK_USE_PORTAL=0`, `LIBGL_DRI3_DISABLE=1`,
  `QT_XCB_GL_INTEGRATION=none`), no screen-blanking timers (`xset s off -dpms`), no blinking terminal cursor (every blink repaints and
  wakes the X server), Android "game" app category and sustained-performance mode (steadier CPU clocks, where the phone supports it).

## Ubuntu 26.04 (replaces 24.04)

The app installs **Ubuntu 26.04 LTS** (`ubuntu-base-26.04.1` from cdimage.ubuntu.com, SHA-256 checked). An install made by an older app
version (24.04) is **deleted and set up again** on the first start of the new version (the release is stored in `.ubuntu-release` in the app data).
Files under `/sdcard` (the phone's storage) are not touched; files in the system's own `/root` are lost. 26.04 uses newer
base tools (for example Rust-based `sudo`/coreutils variants); the guest scripts were written for 24.04 and this has not been
tried on a device yet. Ubuntu keeps the same package names used here (checked on packages.ubuntu.com: xvfb, dbus-x11, xfce4-panel,
xfdesktop4, xfce4-terminal, openbox, yaru-theme-gtk, x11-xserver-utils).

Ubuntu 26.04 ships the Rust coreutils (`/usr/lib/cargo/bin/coreutils/*`, `perl5.40.1`, ...) as **hard links**, and Android refuses hard links
in app storage ("failed to unpack"): the first 26.04 start therefore ended with `/usr/bin/env not found`. The unpacker now turns a
failed hard-link entry into a symbolic link to the same file (`unpack_entry` in `src/boot.rs`), and the release stamp is `26.04-r2`, so a system
unpacked by the first 26.04 build is deleted and unpacked again. `coreutils-from-gnu` (apt) can switch to GNU tools if a Rust tool misbehaves
(`apt install coreutils-from-gnu coreutils-from-uutils- --allow-remove-essential`); not needed by the scripts so far.

## GPU bridge for OpenGL games (experimental, NOT tested on a device)

Default is and stays the CPU renderer (llvmpipe). Zink/Vulkan was rejected on purpose: inside proot the only Vulkan device is the CPU
(lavapipe), so GL -> Vulkan -> CPU would be slower. The bridge below tries to reach the real GPU instead:

```
program (guest) -> Mesa "virpipe" -> /tmp/.virgl_test -> virgl test server (native, inside the app)
                -> ANGLE (OpenGL ES on Vulkan) -> Mali/Adreno driver of the phone
```

- `scripts/fetch_gpu.sh` (CI, arm64 only, **never fails the build**) takes `virglrenderer`, `virglrenderer-android` and `angle-android` from
  the Termux repository and puts them into `jniLibs` as `libvirgl_test_server.so`, `libEGL_angle.so`, `libGLESv2_angle.so` and the libraries
  they need. Termux's `virglrenderer` 1.3.0 keeps the server in `libexec/virglrenderer/` and only links it from `bin/` (the first version of the
  script looked at `bin/` for regular files and found nothing, so the first test build had no GPU files). The script now finds the server anywhere,
  follows the `NEEDED` entries (`scripts/elf_unversion.py` turns `libfoo.so.1` into `libfoo.so` inside the files, because an APK can only carry
  `lib*.so`), never replaces a file that proot already uses and never bundles `libvulkan.so`/`libEGL.so`/`libGLESv2.so` (the phone's own Vulkan loader is
  used). Tested only against a fake repository made on the dev machine (symlinked server, versioned libraries, an existing file that had to survive).
  The first device test (server running, Mesa has `virpipe`) failed with `Couldn't open /data/data/com.termux/files/usr/lib/libEGL.so.1`: the
  Termux build asks `dlopen` for libraries by absolute path. `elf_unversion.py` now cuts such strings down to the bare file name (same length,
  padded with NULs), so the search goes through `LD_LIBRARY_PATH`, where the app links ANGLE or the phone's own library.
  Two ANGLE builds are bundled: `vulkan-null` as `lib*_angle.so` (mode `angle`) and `vulkan` as `lib*_angl2.so` (mode `angle2`; the name ending
  is changed inside the files too, same length). `ANGLE_MODE` / `ANGLE_MODE2=none` change that. The CI log lists the files found, what the
  server needs, and anything it could not find ("NOT FOUND").
- `src/gpu.rs`: nothing runs until a guest program asks. `gpu` writes `/tmp/.gpu-request`; the desktop loop in `boot.rs` starts the server
  (`--use-egl-surfaceless --use-gles --socket-path=<rootfs>/tmp/.virgl_test`) with `libEGL.so(.1)` / `libGLESv2.so(.2)` linked in `<data>/gpu/angle` or `gpu/angle2`
  (to ANGLE) or `<data>/gpu/android` (to `/system/lib64`, the phone's own driver) and answers in `/tmp/.gpu-status`; the server's own output is
  `/tmp/virgl-server.log`.
- `guest/gpu-run.sh` -> `/usr/local/bin/gpu`:
  - `gpu check` (also in the menu: *GPU bridge test*): looks for `virpipe` in Mesa, runs `glxinfo`/`glxgears` on the CPU and through the bridge
    (ANGLE `vulkan-null`, ANGLE `vulkan`, then the phone's own GLES), picks the variant that really reports a `virgl` renderer, remembers it
    (`/root/.gpu_mode`, `/root/.gpu_variant`) and writes everything to `/sdcard/IlhanPC/gpu-report.txt`.
  - `gpu <program>` (for example `gpu neverball`) runs one program through the bridge; if the bridge is not available it says why and starts the
    program on the CPU. `gpu --android <program>` forces the phone's own GLES driver, `gpu --mode=angle|angle2|android <program>` picks the way, `gpu status` shows the state.
- Second device report (the Termux library paths were fixed): ANGLE loads, but its Vulkan back end fails inside the server with
  `Internal Vulkan error (-3)` (`VK_ERROR_INITIALIZATION_FAILED`), and the phone's own EGL fails at `failed to initialize vrend winsys`
  (probably because the phone's EGL has no *surfaceless* platform, which `--use-egl-surfaceless` needs; mode `android` now starts the server
  without that flag). Changes made for the next test: `LD_LIBRARY_PATH` now lists `/system/lib64:/vendor/lib64` before the app's library
  folder (a bundled `libdrm.so` must never replace what the phone's Vulkan/GL drivers load), a third ANGLE build `gl` (`angle3`, ANGLE on top of
  the phone's own OpenGL ES, no Vulkan involved), and a C++ probe.
- `native/gpuprobe.cpp` (built by the CI with the NDK, no headers needed, everything through `dlopen`): creates a Vulkan instance, lists the GPUs,
  initialises the phone's EGL and makes an OpenGL ES context current, then does the same through each bundled ANGLE build. It runs twice - as a
  separate process (like the server) and in a forked copy of the app process (where Android has set up the graphics environment). If it works
  in the app but not as a separate process, the server has to run inside the app. `gpu check` prints both results, plus phone properties and the
  app's own `logcat` lines, when no mode works.
- What is **not** known (no device test, no Termux index reachable from the build machine of this session; only the `virglrenderer` build script
  was read): the exact contents of the Termux packages, which libraries the server needs, whether the server accepts `--socket-path` in this build, whether Ubuntu 26.04's Mesa has `virpipe`, and whether it works on the Galaxy
  A17's Mali-G68 (the only public report is a Mali-G57 tablet, about 10 % of native GPU speed because every frame is read back to the CPU, around
  15 fps in a WebGL test). The report file is made to answer exactly these questions. Only programs started with `gpu` use it; the desktop does not.

## When Android kills the desktop (SIGKILL)

Seen on a device: `Desktop stopped after 16s: killed by Android (SIGKILL)`. The guest programs that were running under that proot are left
behind without their tracer: every system call proot used to handle now fails with `Function not implemented` (`cannot create /dev/null`,
`pkill`, `Pipe call failed`, `Cannot fork`), and the old Xvfb still owns display :0, so the automatic restart failed with `server already running`.
The restart loop now first stops every leftover process of the app (`kill_leftovers`, the same call that runs at app start) and logs how many
there were. If that number is near 30, the cause is Android's child-process limit: switch *Settings > Developer options > Disable child
process restrictions* on. Not yet confirmed on a device.

## Desktop report (troubleshooting)

`start.sh` keeps what the desktop programs print in `/tmp/desktop.log` and writes `/tmp/desktop-report.txt` 25 s after start, every 60 s,
and whenever the session ends: Ubuntu version, missing libraries of openbox/xfce4-panel/xfdesktop, installed state of the key packages, icon
themes, running processes and the last 150 log lines. It is copied to `/sdcard/IlhanPC/desktop-log.txt` (needs the storage permission).
Suspected on Ubuntu 26.04: gdk-pixbuf 2.44 loads images through *glycin*, which starts a `bwrap` sandbox that cannot work inside proot, so
icons would be missing. Confirmed by the first report: `bwrap ... glycin-image-rs` exited with status 1, the panel and xfdesktop aborted
(`Failed to load .../image-missing.png: Loader process exited early`). Fix: `guest/bwrap-shim.sh` is written to `/usr/local/bin/bwrap` on every
start; it reads the bwrap command line and runs the image decoder without a sandbox (open file descriptors stay open).
