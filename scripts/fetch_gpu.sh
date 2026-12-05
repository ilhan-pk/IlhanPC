#!/usr/bin/env bash
# EXPERIMENTAL GPU bridge: fetch the virgl test server and ANGLE (OpenGL ES on top of Vulkan) from the Termux
# repository and drop them into jniLibs (arm64 only).  usage: fetch_gpu.sh [out-dir]
#   ANGLE_MODE = vulkan-null (default) | vulkan | gl      (which ANGLE build of angle-android is bundled)
#
# This script NEVER fails the build. If a package, a file or a download is missing the app is simply built
# without the bridge, and the `gpu` command in the guest says so. Nothing here changes the normal CPU desktop.
set -uo pipefail

OUT="${1:-app/src/main/jniLibs/arm64-v8a}"
MODE="${ANGLE_MODE:-vulkan-null}"
BASE="https://packages.termux.dev/apt/termux-main"
PFX="data/data/com.termux/files/usr"
WORK="$(mktemp -d)"

# Packages that must NOT be bundled: they would replace the phone's own Vulkan/GL loaders (or the ANGLE symlinks).
SKIP_PKGS=' vulkan-loader vulkan-loader-generic vulkan-loader-android vulkan-headers mesa libglvnd '
# Library names that must never be copied for the same reason.
skip_lib() {
  case "$1" in
    libvulkan.so|libEGL.so|libGL.so|libGLX.so|libGLdispatch.so|libOpenGL.so|libGLESv1_CM.so|libGLESv2.so|libGLESv3.so) return 0 ;;
  esac
  return 1
}

field() { # field <package> <FieldName>
  awk -v p="$1" -v f="$2" 'BEGIN{RS="";FS="\n"} {
    n="";v="";
    for(i=1;i<=NF;i++){ if($i ~ /^Package: /) n=substr($i,10); if(index($i, f": ")==1) v=substr($i,length(f)+3) }
    if(n==p){ print v; exit } }' "$WORK/Packages"
}
deps_of() {
  field "$1" Depends | tr ',' '\n' | sed 's/|.*//; s/(.*)//; s/[[:space:]]//g' | grep -v '^$' || true
}

declare -A SEEN=()
fetch_closure() { # fetch_closure <package>: the package and everything it depends on, unpacked into $WORK/x/<pkg>
  local QUEUE=("$1") pkg FN d
  while [ ${#QUEUE[@]} -gt 0 ]; do
    pkg="${QUEUE[0]}"; QUEUE=("${QUEUE[@]:1}")
    [ -n "${SEEN[$pkg]:-}" ] && continue
    SEEN[$pkg]=1
    case "$SKIP_PKGS" in *" $pkg "*) echo "skip $pkg (phone's own loader is used)"; continue ;; esac
    FN=$(field "$pkg" Filename)
    if [ -z "$FN" ]; then echo "skip $pkg (not in repo)"; continue; fi
    echo "fetch $pkg"
    curl -fsSL "$BASE/$FN" -o "$WORK/$pkg.deb" || { echo "download failed: $pkg"; continue; }
    mkdir -p "$WORK/x/$pkg"
    dpkg-deb -x "$WORK/$pkg.deb" "$WORK/x/$pkg" || { echo "unpack failed: $pkg"; continue; }
    for d in $(deps_of "$pkg"); do QUEUE+=("$d"); done
  done
}

main() {
  mkdir -p "$OUT" || return 1
  curl -fsSL "$BASE/dists/stable/main/binary-aarch64/Packages" -o "$WORK/Packages" || { echo "cannot read the Termux package index"; return 1; }

  fetch_closure virglrenderer
  fetch_closure virglrenderer-android
  fetch_closure angle-android

  echo "--- files in the virglrenderer packages ---"
  find "$WORK/x/virglrenderer" "$WORK/x/virglrenderer-android" -type f 2>/dev/null | sed "s|$WORK/x/||; s|$PFX/||" | head -n 60

  # The two server variants: ANGLE build (libepoxy with libEGL.so.1 names) and the Android-native one.
  local SRV SRVA
  SRV=$(find "$WORK/x/virglrenderer/$PFX/bin" -maxdepth 1 -type f -name 'virgl_test_server*' ! -name '*android*' 2>/dev/null | head -n 1)
  SRVA=$(find "$WORK/x/virglrenderer-android/$PFX/bin" -maxdepth 1 -type f -name 'virgl_test_server*' 2>/dev/null | head -n 1)
  echo "server (ANGLE) : ${SRV:-not found}"
  echo "server (native): ${SRVA:-not found}"
  if [ -z "$SRV" ] && [ -z "$SRVA" ]; then echo "no virgl test server found: GPU bridge not bundled"; return 1; fi

  # ANGLE libraries of the chosen backend (libEGL_angle.so, libGLESv2_angle.so, ...). Their names are unique, so they may replace.
  local AD n=0 f
  AD="$WORK/x/angle-android/$PFX/opt/angle-android/$MODE"
  if [ -d "$AD" ]; then
    while IFS= read -r f; do cp -L "$f" "$OUT/$(basename "$f")" && n=$((n+1)); done < <(find "$AD" -name 'lib*.so')
    echo "ANGLE ($MODE): $n libraries"
  else
    echo "ANGLE directory $MODE not found. Available:"
    find "$WORK/x/angle-android/$PFX/opt" -maxdepth 2 -type d 2>/dev/null | sed "s|$WORK/x/||"
  fi

  [ -n "$SRV" ]  && cp -L "$SRV"  "$OUT/libvirgl_test_server.so"
  [ -n "$SRVA" ] && cp -L "$SRVA" "$OUT/libvirgl_test_server_android.so"

  # Dependency libraries. Never replace a file that is already there (proot's own libraries share some names).
  for f in "$WORK"/x/*/"$PFX"/lib/lib*.so; do
    [ -e "$f" ] || continue
    skip_lib "$(basename "$f")" && continue
    [ -e "$OUT/$(basename "$f")" ] || cp -L "$f" "$OUT/$(basename "$f")"
  done
  chmod 755 "$OUT"/libvirgl_test_server*.so 2>/dev/null

  echo "--- what the servers need (NEEDED) and where the socket path is hard-coded ---"
  for b in "$OUT"/libvirgl_test_server*.so; do
    [ -e "$b" ] || continue
    echo "$(basename "$b"):"
    readelf -d "$b" 2>/dev/null | awk '/NEEDED/ {gsub(/[\[\]]/,"",$5); print "   needs " $5}'
    grep -a -o '[A-Za-z0-9_/.-]*virgl_test[A-Za-z0-9_/.-]*' "$b" | sort -u | sed 's/^/   path-string: /'
  done
  echo "--- bundled GPU files ---"
  ls -l "$OUT" | grep -i -E 'virgl|angle|epoxy' || true
  return 0
}

main || echo "GPU bridge skipped (the app is built without it; nothing else is affected)"
exit 0
