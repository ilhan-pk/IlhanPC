#!/bin/sh
# Starts Xvfb (framebuffer shared as a file, no VNC) and the Xfce desktop.
# Args: WIDTH HEIGHT
W="${1:-1280}"
H="${2:-720}"

export HOME=/root
export DISPLAY=:0
export XDG_RUNTIME_DIR=/tmp/xdg
export XDG_DATA_DIRS=/usr/local/share:/usr/share
export LIBGL_ALWAYS_SOFTWARE=1
export GDK_BACKEND=x11
export NO_AT_BRIDGE=1
# Startup speed: no dconf/gvfs probing (they do not exist here and every GTK app waits for them).
export GSETTINGS_BACKEND=memory
export GIO_USE_VFS=local
export GVFS_DISABLE_FUSE=1
export GTK_OVERLAY_SCROLLING=0
export GTK_A11Y=none
export XDG_CACHE_HOME=/root/.cache
export MOZ_ENABLE_WAYLAND=0
mkdir -p "$XDG_RUNTIME_DIR" /tmp/.X11-unix
chmod 700 "$XDG_RUNTIME_DIR"
rm -f /tmp/.X0-lock /tmp/.X11-unix/X0 /tmp/Xvfb_screen0

# -fbdir: the screen is an mmap'd XWD file the Android side reads directly.
Xvfb :0 -screen 0 "${W}x${H}x24" -fbdir /tmp -nolisten tcp -ac +extension XTEST -dpi 96 &
XVFB=$!

i=0
while [ ! -S /tmp/.X11-unix/X0 ] && [ $i -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done

# Phone storage (bind-mounted by the app) and a Storage shortcut in the home folder.
[ -e /root/Storage ] || ln -s /sdcard /root/Storage

# Speed: drop background services that are useless in a container.
rm -f /etc/xdg/autostart/gnome-keyring-*.desktop /etc/xdg/autostart/xfce4-power-manager.desktop \
      /etc/xdg/autostart/xfce4-screensaver.desktop /etc/xdg/autostart/print-applet.desktop 2>/dev/null

CONF=/root/.config/xfce4/xfconf/xfce-perchannel-xml
mkdir -p "$CONF"
cat > "$CONF/xfwm4.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="use_compositing" type="bool" value="false"/>
    <property name="vblank_mode" type="string" value="off"/>
    <property name="box_move" type="bool" value="true"/>
    <property name="box_resize" type="bool" value="true"/>
    <property name="double_click_action" type="string" value="maximize"/>
    <property name="show_dock_shadow" type="bool" value="false"/>
    <property name="show_frame_shadow" type="bool" value="false"/>
    <property name="show_popup_shadow" type="bool" value="false"/>
    <property name="snap_to_border" type="bool" value="false"/>
    <property name="snap_to_windows" type="bool" value="false"/>
    <property name="theme" type="string" value="Default"/>
  </property>
</channel>
XML
cat > "$CONF/xsettings.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="ThemeName" type="string" value="Adwaita"/>
    <property name="IconThemeName" type="string" value="Adwaita"/>
    <property name="EnableEventSounds" type="bool" value="false"/>
  </property>
  <property name="Gtk" type="empty">
    <property name="EnableAnimations" type="bool" value="false"/>
    <property name="CursorThemeSize" type="int" value="24"/>
  </property>
  <property name="Xft" type="empty">
    <property name="DPI" type="int" value="96"/>
    <property name="Antialias" type="int" value="1"/>
  </property>
</channel>
XML

# Light session instead of xfce4-session + xfwm4: xfwm4 redraws a size/position tooltip on every
# pointer move, which dropped window dragging to ~1 fps here. Openbox moves windows instantly.
mkdir -p /root/.config/openbox
cat > /root/.config/openbox/rc.xml <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_config xmlns="http://openbox.org/3.4/rc">
  <focus><focusNew>yes</focusNew><followMouse>no</followMouse></focus>
  <theme>
    <name>Clearlooks</name>
    <titleLayout>NLIMC</titleLayout>
    <keepBorder>yes</keepBorder>
    <animateIconify>no</animateIconify>
    <font place="ActiveWindow"><name>DejaVu Sans</name><size>9</size><weight>Bold</weight></font>
    <font place="InactiveWindow"><name>DejaVu Sans</name><size>9</size><weight>Bold</weight></font>
  </theme>
  <resistance><strength>0</strength><screen_edge_strength>0</screen_edge_strength></resistance>
  <resize><drawContents>yes</drawContents><popupShow>Never</popupShow></resize>
  <desktops><number>1</number></desktops>
</openbox_config>
XML
cat > /root/session.sh <<'SES'
#!/bin/sh
command -v openbox >/dev/null 2>&1 || apk add --no-cache openbox >/dev/null 2>&1
if command -v openbox >/dev/null 2>&1; then
  echo openbox > /tmp/wm
  openbox &
else
  echo xfwm4 > /tmp/wm
  xfwm4 --compositor=off &
fi
WM=$!
sleep 1
xfsettingsd &
xfdesktop &
xfce4-panel --disable-wm-check &
# Slim panel (applies live).
sleep 3
xfconf-query -c xfce4-panel -p /panels/panel-1/size -n -t int -s 24 2>/dev/null
xfconf-query -c xfce4-panel -p /panels/panel-1/icon-size -n -t int -s 16 2>/dev/null
wait $WM
SES
chmod 755 /root/session.sh

# One-time font cache rebuild in the background (a stale cache makes every new program slow to start).
if [ ! -e /root/.fc_done ]; then
  ( fc-cache -f >/dev/null 2>&1; touch /root/.fc_done ) &
fi

# Keep the screen alive even if the Xfce session crashes: restart it a few times.
(
  n=0
  while [ $n -lt 5 ]; do
    xrdb -merge /dev/null 2>/dev/null
    dbus-launch --exit-with-session /root/session.sh
    n=$((n + 1))
    echo "Xfce session ended ($n/5), restarting in 2s..."
    sleep 2
  done
) &

wait $XVFB
