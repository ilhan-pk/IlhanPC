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
