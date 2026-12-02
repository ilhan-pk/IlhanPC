# IlhanPC

Android app (landscape) that runs **Ubuntu 24.04** (arm64, x86_64) with the **GNOME** desktop inside it (Xfce as the fallback);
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

A fresh install sets up **Ubuntu 24.04 LTS**: a small Alpine helper (the only thing bundled in the APK) downloads the
official `ubuntu-base` image from `cdimage.ubuntu.com` over https and checks its SHA-256 against the list on the same
server, the app unpacks it, then `guest/ubuntu-setup.sh` installs Xvfb, GNOME, the Xfce panel/desktop (fallback), Openbox and everyday tools
with apt. The helper is deleted again once Ubuntu is installed. The system is stored in `.distro` in the app data.

- Existing Alpine installs keep running as Alpine (nothing is deleted or migrated).
- 32-bit x86 phones get Alpine Linux, because Ubuntu 24.04 has no image for them.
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

The first start sets the IlhanPC logo wallpaper (`guest/wallpaper.png`, stored in the guest as
`/usr/share/backgrounds/ilhanpc/`). After that the choice belongs to the user: right-click the desktop >
Desktop Settings. To get the default back, delete `/root/.wallpaper_done` inside the system and restart the app.

## Ubuntu look (Xfce fallback)

GNOME (see below) is the desktop once it is installed. The look in this section belongs to the Xfce + Openbox desktop,
which is installed as the fallback and is what runs until GNOME is installed, or when GNOME cannot start. To look like
Ubuntu, a fresh Ubuntu install gets, with no extra step:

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

## GNOME desktop (default on Ubuntu)

GNOME (GNOME Shell with the Ubuntu dock and the Yaru theme) is the desktop at every start once it is installed.
`guest/ubuntu-setup.sh` adds its packages to the Ubuntu install (existing installs download them on the next start, with
internet: several hundred MB, about 2 GB of space; if there is not enough space the step is skipped). Xfce is **not**
removed. It stays installed as the fallback, so a GNOME that cannot start never leaves a black screen:

- `start.sh` starts GNOME as a separate session (`/root/session-gnome.sh`, through `dbus-launch`). The Xfce session
  (`/root/session.sh`) runs instead when GNOME is not installed, when `/root/.gnome_off` exists, or when GNOME did not
  start twice in a row. A GNOME that does not start is not tried again at every app start (that would be a black
  screen of a minute or more each time): `/root/.gnome_failed` holds the checksum of the session script that failed,
  so GNOME is tried again after an app update, with "Switch to GNOME desktop", `ilhanpc-gnome on` or `ilhanpc-gnome default on`.
- While GNOME starts, a small window shows the end of the log instead of a black screen (closed again once GNOME Shell
  is up). The FPS bar says `gnome starting` until then, and `gnome` afterwards.
- Ways of starting, in this order: `gnome-shell --x11 --replace`, then `gnome-session-binary --builtin` (with the small
  session `ilhanpc-minimal`, only the Shell; once with and once without `--disable-acceleration-check`). A way counts as
  working when another window manager than Openbox/Xfwm4 has taken the screen (checked with `xprop`, package
  `x11-utils`) **and** the Shell is still running 16 seconds later (the window manager name shows up before the Shell has
  built its own screen); one that shows no GNOME Shell window within 150 seconds is stopped.
- What the first test log showed (mutter 46.2 starts fine as an X11 compositor on Xvfb with llvmpipe, GLX is not the
  problem): the Shell died 3 seconds in with `Gio.IOErrorEnum: Could not connect: No such file or directory` from
  `loginManager.js` (`LoginManagerSystemd`), because there is no systemd and so no system D-Bus. Two things in
  `session-gnome.sh` deal with that, and both are logged:
  - a plain system bus (`dbus-daemon` with `/root/system-bus.conf`, no services behind it, listening on
    `/run/dbus/system_bus_socket`) is started for the session, so every service that is missing fails the normal way;
  - the Shell's own `loginManager.js` is read from `/usr/share/gnome-shell/gnome-shell-js.gresource`, patched so that it
    uses the dummy login manager (the one the Shell uses on systems without systemd), and loaded instead of the original
    through `G_RESOURCE_OVERLAYS=/org/gnome/shell=/root/gnome-overlay`. Also `/run/systemd/seats` is removed if it exists.
- Log: `/root/gnome.log`, including a diagnostics block (versions, missing libraries, X extensions, `glxinfo`). The end of
  it is copied to the phone's shared folder as `IlhanPC/gnome-log.txt` (internal storage), so it can be opened and sent
  from the file manager. `ilhanpc-gnome status` shows the end of the log too.
- First GNOME start only: animations off (no GPU), Yaru theme and icons, the Ubuntu dock, the logo wallpaper.
- Back to Xfce: "Back to Xfce desktop" in the GNOME app grid, or `ilhanpc-gnome off`: Xfce until the app is opened again
  (marker `/root/.try_xfce`). "Switch to GNOME desktop" in the Xfce menu, or `ilhanpc-gnome on`, switches back.
- Xfce at every start instead: `ilhanpc-gnome default off` (creates `/root/.gnome_off`); `ilhanpc-gnome default on` undoes it.
- Expect a few frames per second: GNOME needs a GPU compositor and here everything is drawn by the CPU. Whether it starts at
  all inside proot (no systemd, no logind) has not been confirmed on a device yet.
- Alpine (32-bit x86 and old installs) has no GNOME and keeps Xfce.

The FPS line at the top of the screen ends with the name of the running window manager: `openbox` for the Xfce desktop,
`gnome` for GNOME (read from `/tmp/wm` in the guest).

## OpenCode (AI coding agent)

Applications > "OpenCode (AI coding agent)" (Ubuntu only) runs `ilhanpc-opencode` in a terminal. The first time it asks
to install OpenCode with the installer from its documentation (`curl -fsSL https://opencode.ai/v2/install | bash`,
needs internet and a few hundred MB). The program ends up in `~/.opencode/bin` and is linked as `/usr/local/bin/opencode`,
so `opencode` also works in any terminal. If the installer's program does not start here, the npm package `@opencode/cli`
is tried (needs Node.js: Applications > "Install developer tools"). OpenCode has no model of its own: inside it type
`/connect` and choose a provider (API key or account); `ilhanpc-opencode auth login` does the same from the shell, and any
other arguments are passed on to `opencode`. Only 64-bit CPUs are supported; whether the Linux arm64 build runs inside
proot has not been confirmed on a device yet.
