#!/bin/sh
# Runs once inside Alpine (via proot) on first launch. Writes progress to /root/.progress (0-100).
set -e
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

p 2
cat > /etc/apk/repositories <<EOF
http://dl-cdn.alpinelinux.org/alpine/v3.24/main
http://dl-cdn.alpinelinux.org/alpine/v3.24/community
EOF
echo "nameserver 1.1.1.1" > /etc/resolv.conf
echo "nameserver 8.8.8.8" >> /etc/resolv.conf

p 5
retry apk update

# Installed in groups so the progress bar moves.
p 10
retry apk add --no-cache --no-progress xvfb xkbcomp xkeyboard-config dbus dbus-x11 ttf-dejavu font-noto-emoji
p 30
retry apk add --no-cache --no-progress xfce4 xfce4-terminal xfce4-settings
p 70
# Nice-to-have apps: a missing one must not abort the whole setup.
retry apk add --no-cache --no-progress thunar mousepad adwaita-icon-theme || echo "WARNING: some optional apps could not be installed"
p 80
# Icon theme, mime database and xrdb (xfce4-panel aborts without an icon theme).
retry apk add --no-cache --no-progress xrdb adwaita-icon-theme hicolor-icon-theme shared-mime-info

# proot cannot create namespaces, so glycin's bubblewrap sandbox (used by gdk-pixbuf to load every icon)
# fails and Xfce aborts. Replace bwrap with a shim that just runs the command without a sandbox.
if [ -x /usr/bin/bwrap ] && [ ! -e /usr/bin/bwrap.real ]; then mv /usr/bin/bwrap /usr/bin/bwrap.real; fi
cat > /usr/bin/bwrap <<'SHIM'
#!/bin/sh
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

# Rebuild caches that apk triggers may have skipped under proot.
update-mime-database /usr/share/mime 2>/dev/null || true
gdk-pixbuf-query-loaders --update-cache 2>/dev/null || true
glib-compile-schemas /usr/share/glib-2.0/schemas 2>/dev/null || true
for d in /usr/share/icons/*; do gtk-update-icon-cache -f -t "$d" 2>/dev/null || true; done
echo "icon themes: $(ls /usr/share/icons 2>/dev/null | tr '\n' ' ')"
p 84
# Everyday desktop tools, one by one so a missing package never aborts the setup.
for pkg in openbox xsetroot procps xfce4-taskmanager ristretto xarchiver galculator zathura zathura-pdf-mupdf mpv xfce4-screenshooter xfce4-appfinder nano htop curl wget git; do
  retry apk add --no-cache --no-progress $pkg || echo "WARNING: $pkg could not be installed"
done

# Chromium web browser (large download). proot has no sandbox support, so it needs --no-sandbox.
p 88
if retry apk add --no-cache --no-progress chromium; then
  cat > /usr/local/bin/chromium-proot <<'CHR'
#!/bin/sh
exec /usr/bin/chromium --no-sandbox --disable-gpu --disable-dev-shm-usage --no-zygote --no-first-run \
  --disable-features=TranslateUI,MediaRouter --renderer-process-limit=2 --force-device-scale-factor=1 "$@"
CHR
  chmod 755 /usr/local/bin/chromium-proot
  mkdir -p /usr/local/share/applications /root/Desktop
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
  cp /usr/local/share/applications/chromium.desktop /root/Desktop/chromium.desktop
  chmod 755 /root/Desktop/chromium.desktop
  update-desktop-database /usr/local/share/applications 2>/dev/null || true
else
  echo "WARNING: Chromium could not be installed (run: apk add chromium)"
fi
p 90

# Smoothness: disable the compositor, screensaver and power manager popups.
mkdir -p /root/.config/xfce4/xfconf/xfce-perchannel-xml
cat > /root/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="use_compositing" type="bool" value="false"/>
    <property name="vblank_mode" type="string" value="off"/>
    <property name="frame_opacity" type="int" value="100"/>
    <property name="theme" type="string" value="Default"/>
  </property>
</channel>
EOF

p 100
touch /root/.setup_v7
