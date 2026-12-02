#!/bin/sh
# OpenCode: an AI coding agent that runs in the terminal (https://opencode.ai).
#
#   ilhanpc-opencode              start OpenCode (offers to install it first when it is missing)
#   ilhanpc-opencode --install    install it, or run the installer again to update it
#   ilhanpc-opencode <arguments>  passed on to opencode, for example:  ilhanpc-opencode auth login
#
# Needs internet. OpenCode has no model of its own: inside it type /connect and choose a provider (API key or account).
# Installer (from the OpenCode documentation): curl -fsSL https://opencode.ai/v2/install | bash
# If the installer does not give a program that runs on this phone, the npm package @opencode/cli is tried
# (needs Node.js: Applications > "Install developer tools").
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
export HOME=${HOME:-/root}
[ -n "$TERM" ] && [ "$TERM" != dumb ] || export TERM=xterm-256color

INSTALLER_URL=https://opencode.ai/v2/install
LINK=/usr/local/bin/opencode
OC=

pause() { [ -t 0 ] || return 0; echo; printf "Press Enter to close. "; read -r _x; }

ask() { # ask "question" default(y|n)
  if [ "$2" = y ]; then printf "%s [Y/n] " "$1"; else printf "%s [y/N] " "$1"; fi
  read -r a
  case "$a" in
    y|Y|yes|YES|Yes) return 0 ;;
    n|N|no|NO|No) return 1 ;;
    *) [ "$2" = y ] ;;
  esac
}

# Sets OC to the opencode program when there is one.
find_oc() {
  OC=
  for p in "$LINK" "$HOME/.opencode/bin/opencode" "$HOME/.local/bin/opencode" "$HOME/bin/opencode" /usr/bin/opencode; do
    if [ -f "$p" ] && [ -x "$p" ]; then OC=$p; return 0; fi
  done
  return 1
}

# The installer puts the program in the home folder; make it reachable as plain "opencode" for every shell.
link_oc() {
  for p in "$HOME/.opencode/bin/opencode" "$HOME/.local/bin/opencode" "$HOME/bin/opencode"; do
    if [ -f "$p" ] && [ -x "$p" ]; then
      [ "$p" = "$LINK" ] && return 0
      ln -sf "$p" "$LINK" 2>/dev/null
      return 0
    fi
  done
  return 1
}

works() { [ -n "$OC" ] && "$OC" --version >/dev/null 2>&1; }

do_install() {
  if [ -f /etc/alpine-release ]; then
    echo "OpenCode is only set up for the Ubuntu system."
    return 1
  fi
  case "$(uname -m)" in
    aarch64|arm64|x86_64|amd64) ;;
    *) echo "OpenCode has no build for this CPU ($(uname -m))."; return 1 ;;
  esac
  free=$(df -Pm "$HOME" 2>/dev/null | awk 'NR==2 {print $4}')
  if [ -n "$free" ] && [ "$free" -lt 500 ] 2>/dev/null; then
    echo "Only about $free MB of space is free. OpenCode needs a few hundred MB. Free some space first."
    return 1
  fi

  echo "=== Installing OpenCode ==="
  echo "Needs internet, a few hundred MB."
  echo
  apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and try again."; return 1; }
  apt-get install -y --no-install-recommends curl ca-certificates bash tar gzip unzip >/dev/null 2>&1
  if ! command -v curl >/dev/null 2>&1; then
    echo "curl could not be installed. Check the internet connection and try again."
    return 1
  fi

  tmp=$(mktemp 2>/dev/null) || tmp=/tmp/opencode-install.$$
  echo "Running the OpenCode installer ..."
  if curl -fsSL -o "$tmp" "$INSTALLER_URL" && bash "$tmp"; then :; else
    echo "The installer did not finish."
  fi
  rm -f "$tmp"
  link_oc
  if find_oc && works; then
    echo
    echo "OpenCode is installed ($("$OC" --version 2>/dev/null | head -n 1))."
    return 0
  fi

  # The installer's program is missing or does not start here: try the npm package.
  if [ -n "$OC" ]; then
    echo
    echo "The installed program does not start on this phone:"
    "$OC" --version 2>&1 | head -n 5
    rm -f "$LINK"
  fi
  if command -v npm >/dev/null 2>&1; then
    echo
    echo "Trying the npm package @opencode/cli instead ..."
    npm install -g @opencode/cli
    if find_oc && works; then
      echo
      echo "OpenCode is installed ($("$OC" --version 2>/dev/null | head -n 1))."
      return 0
    fi
  else
    echo
    echo "Node.js (npm) is not installed, so the second way is not possible yet."
    echo "Run Applications > \"Install developer tools\", then try again."
  fi
  echo
  echo "OpenCode could not be installed. Check the internet connection and try again."
  echo "If it keeps failing, there may be no OpenCode build that works on this phone yet."
  return 1
}

case "$1" in
  --install)
    do_install
    rc=$?
    pause
    exit $rc
    ;;
  -h|--help)
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
    ;;
esac

if ! find_oc || ! works; then
  if [ -n "$OC" ]; then
    echo "OpenCode is installed but does not start. Output:"
    "$OC" --version 2>&1 | head -n 5
    echo
    ask "Install it again?" y || { pause; exit 1; }
  else
    echo "OpenCode is not installed yet."
    ask "Download and install it now?" y || exit 0
  fi
  do_install || { pause; exit 1; }
  find_oc || { pause; exit 1; }
fi

# First start with no provider connected: say what to do (the program clears the screen when it starts).
if [ $# -eq 0 ] && [ ! -s "$HOME/.local/share/opencode/auth.json" ] && [ -t 0 ]; then
  echo "OpenCode has no model of its own."
  echo "When it opens, type  /connect  and choose a provider (API key or account)."
  echo "Quit with  /exit  or Ctrl+C."
  echo
  printf "Press Enter to start OpenCode. "
  read -r _x
fi

"$OC" "$@"
rc=$?
case "$rc" in
  0|130|143) ;;
  *)
    echo
    echo "OpenCode ended with code $rc."
    pause
    ;;
esac
exit $rc
