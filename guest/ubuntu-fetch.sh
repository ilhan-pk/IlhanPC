#!/bin/sh
# Runs inside the small Alpine helper system (via proot). Downloads the official Ubuntu 24.04 LTS base image
# for this CPU, checks its SHA-256 against the checksum list from the same https server, and leaves it in
# /mnt/data/ubuntu-base.tar.gz. The app unpacks it afterwards.
# Arg 1: Ubuntu architecture name (arm64, armhf or amd64). Progress (0-100) goes to /root/.progress.
set -e
ARCH="$1"
OUT=/mnt/data/ubuntu-base.tar.gz
BASE=https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release
p() { echo "$1" > /root/.progress; }

retry() {
  n=0
  until "$@"; do
    n=$((n + 1))
    if [ "$n" -ge 6 ]; then return 1; fi
    echo "network problem, retry $n/5 in 4s..."
    sleep 4
  done
}

[ -n "$ARCH" ] || { echo "ERROR: no architecture given"; exit 1; }
p 2
cat > /etc/apk/repositories <<REPO
http://dl-cdn.alpinelinux.org/alpine/v3.24/main
http://dl-cdn.alpinelinux.org/alpine/v3.24/community
REPO
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf

echo "Installing download tools (curl, certificates)..."
retry apk update
retry apk add --no-cache --no-progress ca-certificates curl
p 8

echo "Looking up the newest Ubuntu 24.04 base image for $ARCH..."
retry curl -fsSL --max-time 60 "$BASE/SHA256SUMS" -o /tmp/SHA256SUMS
FILE=$(grep -E "ubuntu-base-[0-9.]+-base-$ARCH\.tar\.gz\$" /tmp/SHA256SUMS | awk '{print $2}' | tr -d '*' | sort -V | tail -n1)
if [ -z "$FILE" ]; then
  FILE=$(grep -E "ubuntu-base-[0-9.]+-base-$ARCH\.tar\.gz\$" /tmp/SHA256SUMS | awk '{print $2}' | tr -d '*' | sort | tail -n1)
fi
[ -n "$FILE" ] || { echo "ERROR: no Ubuntu base image for $ARCH in the list"; exit 1; }
HASH=$(grep -E "[ *]$FILE\$" /tmp/SHA256SUMS | awk '{print $1}' | head -n1)
[ -n "$HASH" ] || { echo "ERROR: no checksum for $FILE"; exit 1; }
echo "Image: $FILE"

check() { [ -f "$OUT" ] && echo "$HASH  $OUT" | sha256sum -c - >/dev/null 2>&1; }

if check; then
  echo "Already downloaded and verified"
else
  SIZE=$(curl -sIL --max-time 60 "$BASE/$FILE" | awk 'tolower($1)=="content-length:" {gsub("\r","",$2); s=$2} END {print s}')
  echo "Downloading $FILE (${SIZE:-?} bytes)..."
  n=0
  while :; do
    curl -fsSL --retry 3 --retry-delay 3 -C - -o "$OUT" "$BASE/$FILE" &
    CP=$!
    while kill -0 "$CP" 2>/dev/null; do
      if [ -n "$SIZE" ] && [ "$SIZE" -gt 0 ] 2>/dev/null && [ -f "$OUT" ]; then
        have=$(wc -c < "$OUT")
        p $((10 + have * 85 / SIZE))
      fi
      sleep 2
    done
    if wait "$CP"; then break; fi
    n=$((n + 1))
    [ "$n" -ge 5 ] && { echo "ERROR: download failed"; exit 1; }
    echo "download interrupted, retry $n/5 in 4s..."
    sleep 4
  done
fi

p 96
echo "Checking SHA-256..."
if ! check; then
  rm -f "$OUT"
  echo "ERROR: checksum mismatch, the download was damaged. Tap RETRY."
  exit 1
fi
p 100
echo "Ubuntu base image verified"
