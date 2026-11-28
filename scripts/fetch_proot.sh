#!/usr/bin/env bash
# Fetch prebuilt aarch64 proot + libtalloc from the Termux repo and drop them into jniLibs.
# proot is C (ptrace sandbox); there is no pure-Rust equivalent, so it is the one non-Rust piece.
set -euo pipefail
OUT="${1:-app/src/main/jniLibs/arm64-v8a}"
BASE="https://packages.termux.dev/apt/termux-main"
WORK="$(mktemp -d)"
mkdir -p "$OUT"

curl -fsSL "$BASE/dists/stable/main/binary-aarch64/Packages" -o "$WORK/Packages"

deb_path() {
  awk -v p="$1" 'BEGIN{RS="";FS="\n"} {
    n="";f="";
    for(i=1;i<=NF;i++){ if($i ~ /^Package: /) n=substr($i,10); if($i ~ /^Filename: /) f=substr($i,11) }
    if(n==p){ print f; exit } }' "$WORK/Packages"
}

for pkg in proot libtalloc; do
  P=$(deb_path "$pkg"); [ -n "$P" ] || { echo "package $pkg not found" >&2; exit 1; }
  curl -fsSL "$BASE/$P" -o "$WORK/$pkg.deb"
  mkdir -p "$WORK/$pkg"
  dpkg-deb -x "$WORK/$pkg.deb" "$WORK/$pkg"
done

PFX="data/data/com.termux/files/usr"
cp -L "$WORK/proot/$PFX/bin/proot"            "$OUT/libproot.so"
cp -L "$WORK/proot/$PFX/libexec/proot/loader" "$OUT/libproot-loader.so"
cp -L "$WORK/libtalloc/$PFX/lib/libtalloc.so.2" "$OUT/libtalloc.so"
chmod 755 "$OUT"/*.so
ls -l "$OUT"
