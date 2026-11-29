#!/bin/sh
# IlhanPC - EXPERIMENTAL GPU test. Run inside Alpine:  sh /usr/local/bin/ilhanpc-gpu-check
# It only CHECKS whether this phone's GPU can be reached from Alpine and, if you confirm, installs a
# third-party Turnip (Qualcomm Adreno Vulkan) driver. Nothing is enabled by default.

echo "=== IlhanPC GPU experiment ==="
ARCH=$(uname -m)
echo "CPU: $ARCH"
echo
echo "--- GPU device files visible inside Alpine ---"
FOUND=""
for d in /dev/kgsl-3d0 /dev/mali0 /dev/mali /dev/dri/renderD128 /dev/dri/card0 /dev/pvrsrvkm /dev/nvhost-gpu; do
  [ -e "$d" ] || continue
  if ( exec 3<>"$d" ) 2>/dev/null; then
    echo "$d : present, can be opened"
    FOUND="$FOUND $d"
  else
    echo "$d : present, but this app is NOT allowed to open it"
  fi
done
[ -n "$FOUND" ] || echo "(no GPU device could be opened)"

case "$FOUND" in
  *kgsl-3d0*) echo "-> Qualcomm Adreno GPU is reachable: the experiment below can work." ;;
  *)
    echo "-> No Qualcomm Adreno device (kgsl) is reachable. On Mali / other GPUs there is no known way to"
    echo "   use the GPU from proot, so nothing more can be done here. The desktop stays on the CPU."
    echo "Press Enter to close."; read _x; exit 0 ;;
esac
[ "$ARCH" = "aarch64" ] || { echo "Only aarch64 is supported for this test."; echo "Press Enter to close."; read _x; exit 0; }

echo
echo "--- Tools ---"
apk add --no-cache vulkan-loader vulkan-tools mesa-demos mesa-dri-gallium curl ca-certificates zstd >/dev/null 2>&1 \
  || echo "WARNING: some tools could not be installed (network?)"

echo
echo "--- Looking for a Turnip build for Alpine 3.24 (github.com/lfdevs/mesa-for-android-container) ---"
curl -fsSL "https://api.github.com/repos/lfdevs/mesa-for-android-container/releases?per_page=10" -o /tmp/turnip-rel.json 2>/dev/null \
  || { echo "Could not reach GitHub."; echo "Press Enter to close."; read _x; exit 1; }
grep -o '"browser_download_url": *"[^"]*"' /tmp/turnip-rel.json | sed 's/.*"\(http[^"]*\)"/\1/' \
  | grep -i alpine | grep -i '3[._]24' > /tmp/turnip-urls.txt
URL=$(grep -vi devel /tmp/turnip-urls.txt | head -n 1)
[ -n "$URL" ] || URL=$(head -n 1 /tmp/turnip-urls.txt)
if [ -z "$URL" ]; then
  echo "No Alpine 3.24 package found in the latest releases. Nothing installed."
  echo "Press Enter to close."; read _x; exit 1
fi
echo "Package: $URL"
echo
echo "SECURITY NOTE: this installs a binary graphics driver from a third party as root inside Alpine"
echo "and enlarges the attack surface. Use it only if you accept that."
printf "Download and install it? [y/N] "
read ans
case "$ans" in y|Y) ;; *) echo "Cancelled. Nothing installed."; echo "Press Enter to close."; read _x; exit 0 ;; esac

F="/tmp/turnip-pkg"
curl -fL "$URL" -o "$F" || { echo "Download failed."; read _x; exit 1; }
echo "sha256: $(sha256sum "$F" | cut -d' ' -f1)"
case "$URL" in
  *.apk) apk add --allow-untrusted "$F" ;;
  *.zst|*.zstd) zstd -dc "$F" | tar -x -C / ;;
  *) tar -xzf "$F" -C / ;;
esac

echo
echo "--- Vulkan test ---"
ICD=$(ls /usr/share/vulkan/icd.d/*freedreno*.json /usr/share/vulkan/icd.d/*turnip*.json 2>/dev/null | head -n 1)
echo "ICD: ${ICD:-not found}"
[ -n "$ICD" ] && export VK_ICD_FILENAMES="$ICD"
vulkaninfo --summary 2>&1 | head -n 30

echo
echo "--- OpenGL through Zink on Vulkan (needs the desktop to be running) ---"
DISPLAY=:0 MESA_LOADER_DRIVER_OVERRIDE=zink glxinfo -B 2>&1 | head -n 15

echo
echo "How to try it for one program:"
echo "  VK_ICD_FILENAMES=$ICD MESA_LOADER_DRIVER_OVERRIDE=zink <program>"
echo "If vulkaninfo shows an 'Adreno' device, the GPU is reachable. Whether a program gets faster"
echo "depends on the program - Chromium may not benefit. Press Enter to close."
read _x
