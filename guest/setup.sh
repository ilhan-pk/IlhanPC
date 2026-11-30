#!/bin/sh
# Runs inside Alpine (via proot). INCREMENTAL: only installs what is missing, so APK updates that
# change this script finish in seconds when everything is already installed.
# Progress goes to /root/.progress (0-100).
p() { echo "$1" > /root/.progress; }

# Mobile networks drop connections: retry every network step a few times.
retry() {
  n=0
  until "$@"; do
    n=$((n + 1))
    if [ "$n" -ge 6 ]; then return 1; fi
    echo "network problem, retry $n/5 in 4s..."
    sleep 4
  done
}

CHANGED=0
UPDATED=0

p 2
cat > /etc/apk/repositories <<REPO
http://dl-cdn.alpinelinux.org/alpine/v3.24/main
http://dl-cdn.alpinelinux.org/alpine/v3.24/community
REPO
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf

# Index download happens only when something is really missing.
upd() {
  [ "$UPDATED" = 1 ] && return 0
  echo "Updating package index..."
  retry apk update || return 1
  UPDATED=1
}

# missing_of <pkgs...>: prints the packages that are not installed yet (local check, no network).
# A package that was installed successfully once is remembered in /root/.pk (some names are only aliases
# that apk does not report as installed).
mkdir -p /root/.pk
missing_of() {
  have=$(apk info -e "$@" 2>/dev/null)
  for x in "$@"; do
    [ -e "/root/.pk/$x" ] && continue
    echo "$have" | grep -qx "$x" || echo "$x"
  done
}

# group <required 1|0> <pkgs...>
group() {
  req=$1; shift
  miss=$(missing_of "$@")
  [ -z "$miss" ] && return 0
  upd || { [ "$req" = 1 ] && return 1; return 0; }
  echo "Installing: $(echo $miss)"
  if retry apk add --no-cache --no-progress $miss; then
    for x in $miss; do touch "/root/.pk/$x"; done
    CHANGED=1
  elif [ "$req" = 1 ]; then
    return 1
  else
    echo "WARNING: could not install: $(echo $miss)"
  fi
  return 0
}

p 5
group 1 xvfb xkbcomp xkeyboard-config dbus dbus-x11 ttf-dejavu font-noto-emoji || exit 1
p 25
group 1 xfce4 xfce4-terminal xfce4-settings || exit 1
p 55
group 0 thunar mousepad adwaita-icon-theme
group 1 xrdb adwaita-icon-theme hicolor-icon-theme shared-mime-info || exit 1
p 70
# Everyday tools, one by one so a missing package never blocks the others.
for pkg in openbox xsetroot procps xfce4-taskmanager ristretto xarchiver galculator zathura zathura-pdf-mupdf mpv xfce4-screenshooter xfce4-appfinder nano htop curl wget git; do
  group 0 "$pkg"
done
p 85
# Chromium is NOT installed automatically (large download). Install it on demand from the menu
# "Install Chromium (optional)" or with:  apk add chromium

# proot cannot create namespaces, so glycin's bubblewrap sandbox (used by gdk-pixbuf to load every icon)
# fails and Xfce aborts. Replace bwrap with a shim that just runs the command without a sandbox.
if [ -x /usr/bin/bwrap ] && ! grep -q IlhanPC-shim /usr/bin/bwrap 2>/dev/null; then
  mv /usr/bin/bwrap /usr/bin/bwrap.real
fi
if [ ! -e /usr/bin/bwrap ]; then
  cat > /usr/bin/bwrap <<'SHIM'
#!/bin/sh
# IlhanPC-shim
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    --unshare-*|--share-net|--die-with-parent|--new-session|--clearenv|--as-pid-1|--disable-userns|--assert-userns-disabled) shift ;;
    --setenv) export "$2=$3"; shift 3 ;;
    --unsetenv) unset "$2"; shift 2 ;;
    --chdir) cd "$2" 2>/dev/null; shift 2 ;;
    --ro-bind|--ro-bind-try|--bind|--bind-try|--dev-bind|--dev-bind-try|--symlink|--ro-bind-data|--bind-data|--file|--chmod) shift 3 ;;
    --proc|--dev|--tmpfs|--mqueue|--dir|--seccomp|--add-seccomp-fd|--perms|--size|--remount-ro|--cap-drop|--cap-add|--args|--sync-fd|--block-fd|--userns-block-fd|--info-fd|--json-status-fd|--lock-file|--hostname|--uid|--gid) shift 2 ;;
    *) break ;;
  esac
done
exec "$@"
SHIM
  chmod 755 /usr/bin/bwrap
  CHANGED=1
fi

# Caches: the quick one now, the slow ones in the background after the desktop has started (see start.sh).
if [ "$CHANGED" = 1 ] || [ ! -e /root/.caches_done ]; then
  p 92
  echo "Updating mime database..."
  timeout 120 update-mime-database /usr/share/mime 2>/dev/null || true
  touch /root/.need_caches
fi

# Chromium launcher + menu entry (cheap, always refreshed).
if [ -x /usr/bin/chromium ]; then
  mkdir -p /usr/local/share/applications
  cat > /usr/local/share/applications/chromium.desktop <<'DSK'
[Desktop Entry]
Version=1.0
Type=Application
Name=Chromium
GenericName=Web Browser
Exec=/usr/local/bin/chromium-proot %U
Icon=chromium
Terminal=false
Categories=Network;WebBrowser;
MimeType=text/html;x-scheme-handler/http;x-scheme-handler/https;
DSK
  update-desktop-database /usr/local/share/applications 2>/dev/null || true
fi

p 100
exit 0
