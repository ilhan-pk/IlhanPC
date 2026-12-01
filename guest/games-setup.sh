#!/bin/sh
# Optional: installs a few light games (Neverball and SuperTux). Run from Applications > "Install games",
# or:  sh /usr/local/bin/ilhanpc-games
# They run on the CPU (software OpenGL), so expect a modest frame rate.
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

echo "=== Install games ==="
echo "Needs internet. Neverball and SuperTux, about 150-250 MB."
echo

if [ -f /etc/alpine-release ]; then
  apk update >/dev/null 2>&1 || { echo "No internet connection. Connect and run this again."; exit 1; }
  for pkg in mesa-dri-gallium neverball supertux; do
    printf "Installing %s ... " "$pkg"
    if apk add --no-cache --no-progress "$pkg" >/dev/null 2>&1; then echo ok; else echo "not available"; fi
  done
else
  apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and run this again."; exit 1; }
  for pkg in libgl1-mesa-dri neverball supertux; do
    printf "Installing %s ... (can take a few minutes) " "$pkg"
    if apt-get install -y --no-install-recommends "$pkg" >/dev/null 2>&1; then echo ok; else echo "not available"; fi
  done
  apt-get clean 2>/dev/null
fi

echo
if command -v neverball >/dev/null 2>&1 || command -v supertux2 >/dev/null 2>&1; then
  echo "Done. Start them from Applications > Games (or run: neverball, supertux2)."
  echo "If a game does not appear in the menu yet, close the app and open it again."
else
  echo "Nothing was installed. Check the internet connection and run this again."
fi
