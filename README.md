# IlhanPC

Android app (landscape) that runs **Alpine Linux 3.24** (aarch64, armv7, x86, x86_64) with the **Xfce** desktop inside it.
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
server, the app unpacks it, then `guest/ubuntu-setup.sh` installs Xvfb, Xfce panel/desktop, Openbox and everyday tools
with apt. The helper is deleted again once Ubuntu is installed. The system is stored in `.distro` in the app data.

- Existing Alpine installs keep running as Alpine (nothing is deleted or migrated).
- 32-bit x86 phones get Alpine Linux, because Ubuntu 24.04 has no image for them.
- No web browser is installed on Ubuntu yet (Chromium/Firefox are snaps there).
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

## Ubuntu look (default)

The desktop is Xfce + Openbox (GNOME, Ubuntu's own desktop, needs a GPU compositor and systemd, neither exists in
proot, and on the CPU it would be far too slow). To still look like Ubuntu, a fresh Ubuntu install gets, with no extra step:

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

## GNOME desktop (experiment)

Applications > "Try GNOME desktop (experiment)" (Ubuntu only) opens `ilhanpc-gnome`: it downloads a minimal GNOME
(GNOME Shell, the Ubuntu dock, Yaru) with apt and can switch the running desktop to it. It is an experiment:

- GNOME only runs when asked for. The next time the app is opened it starts with Xfce again, so a GNOME that does not
  work can never lock anyone out. If the screen stays black: close the app and open it again.
- `start.sh` starts it as a separate session (`/root/session-gnome.sh`): the marker `/root/.try_gnome` is consumed by the
  session loop, GNOME runs once, and when it ends (log out, crash) the next round is Xfce. It tries
  `gnome-session-binary --builtin` (with the small session `ilhanpc-minimal`, only the Shell) and falls back to
  `gnome-shell --x11`. Everything it prints is in `/root/gnome.log`.
- First GNOME start only: animations off (no GPU), Yaru theme and icons, the Ubuntu dock, the logo wallpaper.
- Back to Xfce: "Back to Xfce desktop" in the GNOME app grid, or `ilhanpc-gnome off` in a terminal, or log out.
- Expect a few frames per second: GNOME needs a GPU compositor and here everything is drawn by the CPU. It needs several
  hundred MB of download and about 2 GB of space. Whether it starts at all inside proot (no systemd, no logind) is the
  question this experiment answers.
