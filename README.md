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

## Alpine Linux or Ubuntu

On the very first start (fresh install) the app asks which system to set up:

- **Alpine Linux 3.24** (bundled in the APK, small and fast, Chromium can be added from the menu).
- **Ubuntu 24.04 LTS** (downloaded on demand): a small Alpine helper downloads the official `ubuntu-base` image from
  `cdimage.ubuntu.com` over https, checks its SHA-256 against the list on the same server, the app unpacks it, then
  `guest/ubuntu-setup.sh` installs Xvfb, Xfce panel/desktop, Openbox and everyday tools with apt.

The choice is stored in `.distro` in the app data; existing Alpine installs are never asked. Ubuntu has no 32-bit x86
image, so that button is disabled on x86 phones. No web browser is installed on Ubuntu yet (Chromium/Firefox are snaps there).
To switch later, clear the app data in Android (a second system is not kept side by side yet).
