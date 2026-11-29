#!/usr/bin/env bash
# Fetch prebuilt proot (usage: fetch_proot.sh <termux-arch> <out-dir>; arch = aarch64|arm|i686|x86_64)
# Fetch prebuilt proot + all its Termux library dependencies and drop them into jniLibs.
# proot is C (ptrace sandbox); there is no pure-Rust equivalent, so it is the one non-Rust piece.
set -euo pipefail
TARCH="${1:-aarch64}"
OUT="${2:-app/src/main/jniLibs/arm64-v8a}"
BASE="https://packages.termux.dev/apt/termux-main"
PFX="data/data/com.termux/files/usr"
WORK="$(mktemp -d)"
mkdir -p "$OUT"

curl -fsSL "$BASE/dists/stable/main/binary-${TARCH}/Packages" -o "$WORK/Packages"

field() { # field <package> <FieldName>
  awk -v p="$1" -v f="$2" 'BEGIN{RS="";FS="\n"} {
    n="";v="";
    for(i=1;i<=NF;i++){ if($i ~ /^Package: /) n=substr($i,10); if(index($i, f": ")==1) v=substr($i,length(f)+3) }
    if(n==p){ print v; exit } }' "$WORK/Packages"
}
deps_of() { # package names from the Depends line (first alternative, no versions)
  field "$1" Depends | tr ',' '\n' | sed 's/|.*//; s/(.*)//; s/[[:space:]]//g' | grep -v '^$' || true
}

declare -A SEEN=()
QUEUE=(proot)
while [ ${#QUEUE[@]} -gt 0 ]; do
  pkg="${QUEUE[0]}"; QUEUE=("${QUEUE[@]:1}")
  [ -n "${SEEN[$pkg]:-}" ] && continue
  SEEN[$pkg]=1
  FN=$(field "$pkg" Filename)
  if [ -z "$FN" ]; then echo "skip $pkg (not in repo)"; continue; fi
  echo "fetch $pkg"
  curl -fsSL "$BASE/$FN" -o "$WORK/$pkg.deb"
  mkdir -p "$WORK/x/$pkg"
  dpkg-deb -x "$WORK/$pkg.deb" "$WORK/x/$pkg"
  for d in $(deps_of "$pkg"); do QUEUE+=("$d"); done
done

cp -L "$WORK/x/proot/$PFX/bin/proot"            "$OUT/libproot.so"
cp -L "$WORK/x/proot/$PFX/libexec/proot/loader" "$OUT/libproot-loader.so"

# Every dependency's plain lib*.so (e.g. libandroid-shmem.so) keeps its name so the dynamic linker finds it.
for f in "$WORK"/x/*/"$PFX"/lib/lib*.so; do
  [ -e "$f" ] || continue
  cp -L "$f" "$OUT/$(basename "$f")"
done
# libtalloc is only shipped as libtalloc.so.2; the app copies it back to that name at runtime.
cp -L "$WORK/x/libtalloc/$PFX/lib/libtalloc.so.2" "$OUT/libtalloc.so"

chmod 755 "$OUT"/*.so
ls -l "$OUT"
