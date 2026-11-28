#!/usr/bin/env bash
# Download + verify the Alpine 3.24 aarch64 minirootfs into the APK assets.
set -euo pipefail
OUT="${1:-app/src/main/assets}"
BRANCH="v3.24"
BASE="https://dl-cdn.alpinelinux.org/alpine/${BRANCH}/releases/aarch64"
mkdir -p "$OUT"

# Newest 3.24.x point release is listed in latest-releases.yaml.
FILE=$(curl -fsSL "$BASE/latest-releases.yaml" | awk '/file: alpine-minirootfs-.*aarch64.tar.gz$/ {print $2; exit}')
[ -n "$FILE" ] || { echo "could not find alpine-minirootfs in $BASE" >&2; exit 1; }
echo "Using $FILE"

curl -fsSL "$BASE/$FILE" -o "$OUT/rootfs.tar.gz"
curl -fsSL "$BASE/$FILE.sha256" -o /tmp/rootfs.sha256
EXPECTED=$(awk '{print $1}' /tmp/rootfs.sha256)
ACTUAL=$(sha256sum "$OUT/rootfs.tar.gz" | awk '{print $1}')
[ "$EXPECTED" = "$ACTUAL" ] || { echo "sha256 mismatch" >&2; exit 1; }
echo "rootfs OK ($ACTUAL)"
