#!/usr/bin/env bash
# EXPERIMENTAL GPU bridge: fetch the virgl test server and ANGLE (OpenGL ES on top of Vulkan) from the Termux
# repository and drop them into jniLibs (arm64 only).  usage: fetch_gpu.sh [out-dir]
#   ANGLE_MODE  = vulkan-null (default) | vulkan | gl      the ANGLE build of angle-android bundled as lib*_angle.so ("angle" mode)
#   ANGLE_MODE2 = vulkan (default) | gl | none             a second ANGLE build, bundled as lib*_angl2.so ("angle2" mode); none = skip it
#   ANGLE_MODE3 = gl (default) | none                      a third one (ANGLE over the phone's own OpenGL ES), lib*_angl3.so ("angle3" mode)
#   TERMUX_BASE = repository URL (default: the Termux main repository; a file:// URL is fine for local tests)
#
# This script NEVER fails the build. If a package, a file or a download is missing the app is simply built
# without the bridge, and the `gpu` command in the guest says so. Nothing here changes the normal CPU desktop.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:-app/src/main/jniLibs/arm64-v8a}"
MODE="${ANGLE_MODE:-vulkan-null}"
MODE2="${ANGLE_MODE2:-vulkan}"
MODE3="${ANGLE_MODE3:-gl}"
BASE="${TERMUX_BASE:-https://packages.termux.dev/apt/termux-main}"
PFX="data/data/com.termux/files/usr"
WORK="$(mktemp -d)"

# Packages that must NOT be bundled: they would replace the phone's own Vulkan loader or are huge (Mesa).
SKIP_PKGS=' vulkan-loader vulkan-loader-generic vulkan-loader-android vulkan-headers mesa '
# Libraries the phone itself provides (Android system libraries and its OpenGL ES / Vulkan loaders): never bundled.
is_system_lib() {
  case "$1" in
    libc.so|libm.so|libdl.so|liblog.so|libandroid.so|libz.so|libstdc++.so|libnativewindow.so|libsync.so|libjnigraphics.so|libOpenSLES.so|libmediandk.so) return 0 ;;
    libvulkan.so|libEGL.so|libGL.so|libGLX.so|libOpenGL.so|libGLESv1_CM.so|libGLESv2.so|libGLESv3.so) return 0 ;;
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
    case "$SKIP_PKGS" in *" $pkg "*) echo "skip $pkg (not bundled on purpose)"; continue ;; esac
    FN=$(field "$pkg" Filename)
    if [ -z "$FN" ]; then echo "skip $pkg (not in repo)"; continue; fi
    echo "fetch $pkg"
    curl -fsSL "$BASE/$FN" -o "$WORK/$pkg.deb" || { echo "download failed: $pkg"; continue; }
    mkdir -p "$WORK/x/$pkg"
    dpkg-deb -x "$WORK/$pkg.deb" "$WORK/x/$pkg" || { echo "unpack failed: $pkg"; continue; }
    for d in $(deps_of "$pkg"); do QUEUE+=("$d"); done
  done
}

# Bundle every library the given file needs (and what those need). Versioned names (libfoo.so.1) are turned into libfoo.so inside
# the files, because only lib*.so can be shipped in an APK. A file that is already in $OUT is never replaced (proot's own libraries).
UNRESOLVED=()
resolve_needs() { # resolve_needs <file in OUT>
  local file="$1" line new orig cand src
  while IFS=$'\t' read -r new orig; do
    [ -n "$new" ] || continue
    is_system_lib "$new" && continue
    [ -e "$OUT/$new" ] && continue
    src=""
    while IFS= read -r cand; do
      [ -e "$cand" ] || continue            # a dangling symlink
      src="$cand"; break
    done < <(find "$WORK/x" \( -name "$orig" -o -name "$new" \) \( -type f -o -type l \) 2>/dev/null | sort)
    if [ -z "$src" ]; then UNRESOLVED+=("$new (needed by $(basename "$file"))"); continue; fi
    cp -L "$src" "$OUT/$new" && chmod 755 "$OUT/$new"
    echo "bundled $new (from $(echo "$src" | sed "s|$WORK/x/||; s|$PFX/||"))"
    resolve_needs "$OUT/$new"
  done < <(python3 "$HERE/elf_unversion.py" "$file")
}

bundle_angle_variant() { # bundle_angle_variant <angle-android build name | none> <new 5-letter ending, e.g. angl2>
  local build="$1" ending="$2" dir
  dir="$WORK/x/angle-android/$PFX/opt/angle-android/$build"
  if [ "$build" = none ] || [ "$build" = "$MODE" ] || [ ! -d "$dir" ]; then
    echo "ANGLE variant $ending: skipped ($build)"
    return
  fi
  python3 - "$dir" "$OUT" "$ending" <<'PY'
import glob, os, sys
src, out, ending = sys.argv[1:4]
old, new = "_angle.so", f"_{ending}.so"
assert len(old) == len(new)  # the files must keep their size
n = 0
for f in sorted(glob.glob(os.path.join(src, "**", "lib*.so"), recursive=True)):
    name = os.path.basename(f)
    if old not in name:
        print("ANGLE variant", ending, ": skipped", name)
        continue
    dst = os.path.join(out, name.replace(old, new))
    with open(f, "rb") as r:
        data = r.read().replace(old.encode(), new.encode())
    with open(dst, "wb") as w:
        w.write(data)
    os.chmod(dst, 0o755)
    n += 1
print(f"ANGLE variant {ending}: {n} libraries from the {os.path.basename(src)} build")
PY
}

main() {
  mkdir -p "$OUT" || return 1
  curl -fsSL "$BASE/dists/stable/main/binary-aarch64/Packages" -o "$WORK/Packages" || { echo "cannot read the Termux package index"; return 1; }

  fetch_closure virglrenderer
  fetch_closure virglrenderer-android
  fetch_closure angle-android

  echo "--- virgl files found (symlinks shown with their target) ---"
  find "$WORK/x" \( -iname '*virgl*' -o -iname '*epoxy*' \) \( -type f -o -type l \) -printf '%P -> %l\n' 2>/dev/null | sed "s|$PFX/||" | head -n 40

  # The server: a regular file anywhere (Termux keeps it in libexec/virglrenderer and only links it from bin/), else a symlink that resolves.
  local SRV="" f
  SRV=$(find "$WORK/x" -type f -name 'virgl_test_server*' 2>/dev/null | sort | head -n 1)
  if [ -z "$SRV" ]; then
    while IFS= read -r f; do
      [ -f "$(readlink -f "$f")" ] && { SRV="$(readlink -f "$f")"; break; }
    done < <(find "$WORK/x" -type l -name 'virgl_test_server*' 2>/dev/null | sort)
  fi
  echo "server: ${SRV:-not found}"
  if [ -z "$SRV" ]; then echo "no virgl test server found: GPU bridge not bundled"; return 1; fi

  # ANGLE libraries of the chosen backend (libEGL_angle.so, libGLESv2_angle.so, ...). Their names are unique, so they may replace.
  local AD n=0
  AD="$WORK/x/angle-android/$PFX/opt/angle-android/$MODE"
  if [ -d "$AD" ]; then
    while IFS= read -r f; do cp -L "$f" "$OUT/$(basename "$f")" && n=$((n+1)); done < <(find "$AD" -name 'lib*.so')
    echo "ANGLE ($MODE): $n libraries"
  else
    echo "ANGLE directory $MODE not found. Available:"
    find "$WORK/x/angle-android/$PFX/opt" -maxdepth 2 -type d 2>/dev/null | sed "s|$WORK/x/||"
  fi

  # More ANGLE builds: the same file names would collide in jniLibs, so "_angle.so" becomes "_angl2.so" / "_angl3.so" (same length: 9
  # characters) in the names AND inside the files (they reference each other by name).
  #   second build (default "vulkan") -> mode angle2 ; third build (default "gl", ANGLE on top of the phone's own OpenGL ES) -> mode angle3
  bundle_angle_variant "$MODE2" angl2
  bundle_angle_variant "$MODE3" angl3

  cp -L "$SRV" "$OUT/libvirgl_test_server.so" && chmod 755 "$OUT/libvirgl_test_server.so"
  resolve_needs "$OUT/libvirgl_test_server.so"
  for f in "$OUT"/libEGL_angle.so "$OUT"/libGLESv2_angle.so "$OUT"/libGLESv1_CM_angle.so \
           "$OUT"/libEGL_angl2.so "$OUT"/libGLESv2_angl2.so "$OUT"/libGLESv1_CM_angl2.so \
           "$OUT"/libEGL_angl3.so "$OUT"/libGLESv2_angl3.so "$OUT"/libGLESv1_CM_angl3.so; do
    [ -e "$f" ] && resolve_needs "$f"
  done

  echo "--- what the files need now (NEEDED), RUNPATH, hard-coded socket strings ---"
  for f in "$OUT"/libvirgl_test_server.so "$OUT"/libvirglrenderer.so "$OUT"/libEGL_angle.so "$OUT"/libGLESv2_angle.so; do
    [ -e "$f" ] || continue
    echo "$(basename "$f"):"
    readelf -d "$f" 2>/dev/null | awk '/NEEDED|RUNPATH|RPATH|SONAME/ {print "   " $0}' | sed 's/^   *0x[0-9a-f]* */   /'
  done
  grep -a -o '[A-Za-z0-9_/.-]*\.virgl_test[A-Za-z0-9_/.-]*' "$OUT/libvirgl_test_server.so" | sort -u | sed 's/^/   socket string: /'
  if [ ${#UNRESOLVED[@]} -gt 0 ]; then
    echo "--- NOT FOUND (the server will not start unless the phone provides them) ---"
    printf '   %s\n' "${UNRESOLVED[@]}"
  fi
  echo "--- bundled GPU files ---"
  ls -l "$OUT" | grep -i -E 'virgl|angle|epoxy|drm|c\+\+' || true
  return 0
}

main || echo "GPU bridge skipped (the app is built without it; nothing else is affected)"
exit 0
