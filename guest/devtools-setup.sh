#!/bin/sh
# Installs what is needed to build programs and Python/Node packages from source: C/C++ compiler, make, cmake,
# Python headers, common libraries, Node.js + npm, git, and the libraries Qt programs from pip need.
# Run from Applications > "Install developer tools", automatically by pip when a package needs a compiler,
# or:  sh /usr/local/bin/ilhanpc-devtools
# Option --quiet: used by pip, no "press Enter" at the end.
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

QUIET=0
[ "$1" = "--quiet" ] && QUIET=1
end() { [ "$QUIET" = 1 ] || { echo; printf "Press Enter to close. "; read -r _x; }; exit "$1"; }

echo "=== Developer tools ==="
echo "Needs internet, several hundred MB. This can take a few minutes."
echo

if [ -f /etc/alpine-release ]; then
  apk update >/dev/null 2>&1 || { echo "No internet connection. Connect and try again."; end 1; }
  apk add --no-cache --no-progress build-base python3-dev pkgconf libffi-dev openssl-dev cmake git nodejs npm \
    || echo "Some packages could not be installed (see above)."
else
  apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and try again."; end 1; }
  CORE="build-essential python3-dev pkg-config libffi-dev libssl-dev zlib1g-dev libjpeg-dev cmake git"
  EXTRA="nodejs npm libgl1 libegl1 libxkbcommon-x11-0 libxcb-xinerama0 libxcb-cursor0 libxcb-icccm4 libxcb-image0 libxcb-keysyms1 libxcb-render-util0 libxcb-shape0 libxcb-xkb1"
  # shellcheck disable=SC2086
  if ! apt-get install -y --no-install-recommends $CORE $EXTRA; then
    echo
    echo "One of the packages failed, trying them one by one ..."
    for pkg in $CORE $EXTRA; do
      printf "  %s ... " "$pkg"
      if apt-get install -y --no-install-recommends "$pkg" >/dev/null 2>&1; then echo ok; else echo "not available"; fi
    done
  fi
  apt-get clean 2>/dev/null
fi

echo
if command -v gcc >/dev/null 2>&1; then
  echo "Done. The compiler is installed, pip can now build packages from source."
  end 0
fi
echo "The compiler could not be installed. Check the internet connection and run this again."
end 1
