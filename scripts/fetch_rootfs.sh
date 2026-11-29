#!/usr/bin/env bash
# Download + verify the Alpine 3.24 minirootfs for every supported CPU into the APK assets (rootfs-<arch>.bin).
set -euo pipefail
OUT="${1:-app/src/main/assets}"
BRANCH="v3.24"
mkdir -p "$OUT"

for ARCH in aarch64 armv7 x86 x86_64; do
  BASE="https://dl-cdn.alpinelinux.org/alpine/${BRANCH}/releases/${ARCH}"
  FILE=$(curl -fsSL "$BASE/latest-releases.yaml" | awk -v a="$ARCH" '$0 ~ "file: alpine-minirootfs-.*" a ".tar.gz$" {print $2; exit}') || true
  if [ -z "$FILE" ]; then echo "WARNING: no minirootfs for $ARCH, skipping" >&2; continue; fi
  echo "Using $FILE"
  curl -fsSL "$BASE/$FILE" -o "$OUT/rootfs-$ARCH.bin"
  curl -fsSL "$BASE/$FILE.sha256" -o /tmp/rootfs.sha256
  EXPECTED=$(awk '{print $1}' /tmp/rootfs.sha256)
  ACTUAL=$(sha256sum "$OUT/rootfs-$ARCH.bin" | awk '{print $1}')
  [ "$EXPECTED" = "$ACTUAL" ] || { echo "sha256 mismatch for $ARCH" >&2; exit 1; }
  echo "rootfs $ARCH OK ($ACTUAL)"
done
[ -e "$OUT/rootfs-aarch64.bin" ] || { echo "aarch64 rootfs is required" >&2; exit 1; }
