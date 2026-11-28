#!/bin/sh
# Runs once inside Alpine (via proot) on first launch. Writes progress to /root/.progress (0-100).
set -e
p() { echo "$1" > /root/.progress; }

p 2
cat > /etc/apk/repositories <<EOF
https://dl-cdn.alpinelinux.org/alpine/v3.24/main
https://dl-cdn.alpinelinux.org/alpine/v3.24/community
EOF
echo "nameserver 1.1.1.1" > /etc/resolv.conf
echo "nameserver 8.8.8.8" >> /etc/resolv.conf

p 5
apk update

# Installed in groups so the progress bar moves.
p 10
apk add --no-cache xvfb xkbcomp xkeyboard-config dbus dbus-x11 ttf-dejavu font-noto-emoji
p 30
apk add --no-cache xfce4 xfce4-terminal xfce4-settings
p 70
# Nice-to-have apps: a missing one must not abort the whole setup.
apk add --no-cache thunar mousepad adwaita-icon-theme || echo "WARNING: some optional apps could not be installed"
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
touch /root/.setup_done
