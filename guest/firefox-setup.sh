#!/bin/sh
# Installs the Firefox web browser. Run from Applications > "Install Web Browser (Firefox)", or by the globe icon
# when no browser exists yet (then with --ask [URL]).
#
# Ubuntu: its own "firefox" package is only a stub that wants Snap, and Snap cannot run inside proot.
# So the real .deb is taken from Mozilla's own apt repository (https://packages.mozilla.org/apt), after the
# repository key was downloaded over https and its fingerprint checked against the one Mozilla publishes.
# Alpine: plain "apk add firefox".
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

ASK=0
if [ "$1" = "--ask" ]; then ASK=1; shift; fi
URL="$*"

hold() { echo; printf "Press Enter to close. "; read -r _x; }
fail() { echo; echo "ERROR: $*"; hold; exit 1; }

retry() {
  n=0
  until "$@"; do
    n=$((n + 1))
    [ "$n" -ge 4 ] && return 1
    echo "network problem, retry $n/3 in 4s..."
    sleep 4
  done
}

have_firefox() { [ -x /usr/lib/firefox/firefox ] || [ -x /usr/lib/firefox-esr/firefox-esr ]; }

start_it() {
  if [ "$ASK" = 1 ]; then
    # Open the page that was asked for, then let this terminal close.
    # shellcheck disable=SC2086
    nohup firefox $URL >/dev/null 2>&1 &
    sleep 1
  else
    echo "Open it from the globe icon in the panel, or Applications > Internet > Firefox."
  fi
}

echo "=== Firefox ==="
if have_firefox; then
  echo "Firefox is already installed."
  start_it
  [ "$ASK" = 1 ] || hold
  exit 0
fi

if [ "$ASK" = 1 ]; then
  echo "No web browser is installed yet."
  printf "Install Firefox now? It is a large download (about 100 MB), needs internet. [Y/n] "
  read -r ans
  case "$ans" in n|N|no|NO|No) exit 0 ;; esac
fi

if [ -f /etc/alpine-release ]; then
  retry apk update || fail "No internet connection."
  retry apk add --no-cache --no-progress firefox || fail "Could not install Firefox."
else
  ARCH=$(dpkg --print-architecture 2>/dev/null)
  case "$ARCH" in
    amd64|arm64) ;;
    *) fail "Mozilla publishes Firefox only for 64-bit CPUs (arm64, amd64). This phone is $ARCH." ;;
  esac

  echo "Preparing (certificates, download tools)..."
  retry apt-get update >/dev/null 2>&1 || fail "No internet connection. Connect and try again."
  retry apt-get install -y ca-certificates wget gnupg >/dev/null 2>&1 || fail "Could not install the download tools."

  echo "Downloading Mozilla's repository key (https)..."
  install -d -m 0755 /etc/apt/keyrings
  retry wget -q https://packages.mozilla.org/apt/repo-signing-key.gpg -O /etc/apt/keyrings/packages.mozilla.org.asc \
    || fail "Could not download the Mozilla repository key."

  # Fingerprint published by Mozilla: https://support.mozilla.org/kb/install-firefox-linux
  WANT=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
  GH=$(mktemp -d)
  GOT=$(GNUPGHOME="$GH" gpg -n -q --import --import-options import-show /etc/apt/keyrings/packages.mozilla.org.asc 2>/dev/null \
    | awk '/pub/{getline; gsub(/^ +| +$/,""); print; exit}')
  rm -rf "$GH"
  if [ "$GOT" != "$WANT" ]; then
    rm -f /etc/apt/keyrings/packages.mozilla.org.asc
    fail "The repository key does not match Mozilla's published fingerprint (got: ${GOT:-none}). Nothing was installed."
  fi
  echo "Key fingerprint matches Mozilla's published one."

  echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
    > /etc/apt/sources.list.d/mozilla.list
  # Mozilla's package wins over the Ubuntu stub that would pull in Snap.
  cat > /etc/apt/preferences.d/mozilla <<'PIN'
Package: firefox*
Pin: release o=Ubuntu
Pin-Priority: -1

Package: *
Pin: origin packages.mozilla.org
Pin-Priority: 1000
PIN

  echo "Installing Firefox (several minutes the first time)..."
  retry apt-get update >/dev/null 2>&1 || fail "Could not read the Mozilla package list."
  retry apt-get install -y firefox libgl1-mesa-dri || fail "Could not install Firefox."
  apt-get clean 2>/dev/null
fi

have_firefox || fail "Firefox did not install correctly."

# Settings that make Firefox usable without a GPU and inside proot (the sandbox itself cannot run here;
# the environment switches for that are set in the session by start.sh).
FFDIR=$(dirname "$(readlink -f "$(command -v firefox)")")
[ -d "$FFDIR" ] || FFDIR=/usr/lib/firefox
if [ -d "$FFDIR/browser" ]; then PD="$FFDIR/browser/defaults/preferences"; else PD="$FFDIR/defaults/pref"; fi
mkdir -p "$PD"
cat > "$PD/ilhanpc.js" <<'PREFS'
pref("browser.shell.checkDefaultBrowser", false);
pref("layers.acceleration.disabled", true);
pref("gfx.webrender.software", true);
pref("dom.ipc.processCount", 2);
pref("general.smoothScroll", false);
pref("toolkit.cosmeticAnimations.enabled", false);
pref("security.sandbox.content.level", 0);
PREFS

echo
echo "Firefox is installed."
start_it
[ "$ASK" = 1 ] || hold
exit 0
