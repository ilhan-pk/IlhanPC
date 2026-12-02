#!/bin/sh
# Starts Xvfb (framebuffer shared as a file, no VNC) and the Xfce desktop.
# Args: WIDTH HEIGHT
W="${1:-1280}"
H="${2:-720}"

export HOME=/root
export USER=root
export LOGNAME=root
export BROWSER=/usr/local/bin/ilhanpc-browser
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
# Python / GUI toolkits installed with pip or apt: pip may install system-wide, Qt must not use shared memory with X,
# and the Chromium-based sandboxes (Qt WebEngine, Electron) cannot start inside proot.
export PIP_BREAK_SYSTEM_PACKAGES=1
export QT_X11_NO_MITSHM=1
export QTWEBENGINE_DISABLE_SANDBOX=1
export QTWEBENGINE_CHROMIUM_FLAGS="--no-sandbox --disable-gpu --disable-dev-shm-usage"
export ELECTRON_DISABLE_SANDBOX=1
# Firefox: its own sandbox cannot start inside proot (no user namespaces), so it is switched off.
export MOZ_DISABLE_CONTENT_SANDBOX=1
export MOZ_DISABLE_GMP_SANDBOX=1
export MOZ_DISABLE_RDD_SANDBOX=1
export MOZ_DISABLE_SOCKET_PROCESS_SANDBOX=1
export MOZ_FAKE_NO_SANDBOX=1
# Heavy apps (Inkscape, SuperTux, games): tune the CPU software renderer (llvmpipe) and SDL.
NCPU=$(nproc 2>/dev/null || echo 4); [ "$NCPU" -gt 8 ] && NCPU=8
export GALLIUM_DRIVER=llvmpipe
export LP_NUM_THREADS=$NCPU
export MESA_NO_ERROR=1
export vblank_mode=0
export SDL_VIDEODRIVER=x11
export SDL_AUDIODRIVER=dummy
export SDL_VIDEO_X11_XRANDR=0
export SDL_VIDEO_X11_NET_WM_BYPASS_COMPOSITOR=0
export SDL_HINT_RENDER_VSYNC=0
export GTK_CSD=0
export G_SLICE=always-malloc
export MALLOC_ARENA_MAX=2
mkdir -p "$XDG_RUNTIME_DIR" /tmp/.X11-unix
chmod 700 "$XDG_RUNTIME_DIR"
rm -f /tmp/.X0-lock /tmp/.X11-unix/X0 /tmp/Xvfb_screen0

# -fbdir: the screen is an mmap'd XWD file the Android side reads directly.
Xvfb :0 -screen 0 "${W}x${H}x24" -fbdir /tmp -nolisten tcp -ac +extension XTEST -dpi 96 -noreset &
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
    <property name="CursorBlink" type="bool" value="false"/>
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
# Ubuntu: the Yaru theme, Yaru icons and the Ubuntu font are the default once they are installed (Alpine keeps Adwaita).
if [ ! -f /etc/alpine-release ]; then
  [ -d /usr/share/themes/Yaru ] && sed -i 's|\(name="ThemeName" type="string" value=\)"[^"]*"|\1"Yaru"|' "$CONF/xsettings.xml"
  [ -d /usr/share/icons/Yaru ] && sed -i 's|\(name="IconThemeName" type="string" value=\)"[^"]*"|\1"Yaru"|' "$CONF/xsettings.xml"
  [ -d /usr/share/fonts/truetype/ubuntu ] && sed -i 's|<property name="Gtk" type="empty">|&\n    <property name="FontName" type="string" value="Ubuntu 10"/>|' "$CONF/xsettings.xml"
fi
# Optional own theme: put its folder name into /root/.theme_gtk and/or /root/.theme_icons (e.g. MacTahoe-Dark).
# Without these files nothing changes (Adwaita).
if [ -s /root/.theme_gtk ]; then
  T=$(head -n1 /root/.theme_gtk | tr -cd 'A-Za-z0-9._-')
  [ -n "$T" ] && sed -i "s|\(name=\"ThemeName\" type=\"string\" value=\)\"[^\"]*\"|\1\"$T\"|" "$CONF/xsettings.xml"
fi
if [ -s /root/.theme_icons ]; then
  T=$(head -n1 /root/.theme_icons | tr -cd 'A-Za-z0-9._-')
  [ -n "$T" ] && sed -i "s|\(name=\"IconThemeName\" type=\"string\" value=\)\"[^\"]*\"|\1\"$T\"|" "$CONF/xsettings.xml"
fi

# pip: Ubuntu and Alpine refuse "pip install" outside a virtual environment ("externally-managed-environment").
# This is a private single-user container, so allow it (a venv still works as usual).
cat > /etc/pip.conf <<'PIPCONF'
[global]
break-system-packages = true
root-user-action = ignore
disable-pip-version-check = true
PIPCONF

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
  <resize><drawContents>no</drawContents><popupShow>Never</popupShow></resize>
  <desktops><number>1</number></desktops>
</openbox_config>
XML
# Default window theme: Onyx, else its variant Onyx-Citrus (that is what Alpine ships), else Clearlooks.
for T in Onyx Onyx-Citrus; do
  if [ -d "/usr/share/themes/$T/openbox-3" ]; then
    sed -i "s|<name>Clearlooks</name>|<name>$T</name>|" /root/.config/openbox/rc.xml
    break
  fi
done
# Ubuntu: the left dock is a free-floating panel, which reserves no screen space. Without this, desktop icons and
# maximized windows slide under it (clipped labels). Openbox reserves the strip (the dock is 52 px wide).
if [ ! -f /etc/alpine-release ]; then
  sed -i 's|<desktops>|<margins><left>52</left></margins><desktops>|' /root/.config/openbox/rc.xml
fi
cat > /root/session.sh <<'SES'
#!/bin/sh
if ! command -v openbox >/dev/null 2>&1; then
  if command -v apk >/dev/null 2>&1; then apk add --no-cache openbox >/dev/null 2>&1
  elif command -v apt-get >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends openbox >/dev/null 2>&1; fi
fi
if command -v openbox >/dev/null 2>&1; then
  # The FPS bar shows this word: the running window manager, "openbox" (here) or "gnome" (session-gnome.sh).
  echo openbox > /tmp/wm
  openbox &
else
  echo xfwm4 > /tmp/wm
  xfwm4 --compositor=off &
fi
WM=$!

# Restart helper: panel and settings daemon come back by themselves if they ever crash.
SUPS=
sup() { ( while :; do "$@" >/dev/null 2>&1; sleep 2; done ) & SUPS="$SUPS $!"; }
cleanup() { [ -n "$SUPS" ] && kill $SUPS 2>/dev/null; pkill -x xfce4-panel; pkill -x xfsettingsd; pkill -x xfdesktop; }
trap cleanup EXIT

# Wallpaper and desktop icons come from xfdesktop; it restarts by itself if it ever dies.
# The plain colour only shows for the first second until xfdesktop has painted.
command -v xsetroot >/dev/null 2>&1 && xsetroot -solid '#000000' -cursor_name left_ptr
sup xfdesktop
sleep 1
sup xfsettingsd --no-daemon
sup xfce4-panel --disable-wm-check
# First start only: the IlhanPC wallpaper. Afterwards the choice is the user's (Desktop Settings), this never runs again.
if [ ! -e /root/.wallpaper_done ] && [ -f /usr/share/backgrounds/ilhanpc/ilhanpc-wallpaper.png ]; then
  (
    WP=/usr/share/backgrounds/ilhanpc/ilhanpc-wallpaper.png
    n=0
    keys=
    while [ $n -lt 20 ]; do
      keys=$(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep '/last-image$')
      [ -n "$keys" ] && break
      n=$((n + 1))
      sleep 1
    done
    # xfdesktop did not create its settings in time: write them for the usual monitor names.
    [ -n "$keys" ] || keys="/backdrop/screen0/monitor0/workspace0/last-image /backdrop/screen0/monitorscreen/workspace0/last-image"
    for k in $keys; do
      base=${k%/last-image}
      xfconf-query -c xfce4-desktop -p "$k" -n -t string -s "$WP" 2>/dev/null
      xfconf-query -c xfce4-desktop -p "$base/image-style" -n -t int -s 5 2>/dev/null
    done
    touch /root/.wallpaper_done
  ) &
fi
# Slim panel (applies live).
sleep 3
xfconf-query -c xfce4-panel -p /panels/panel-1/size -n -t int -s 24 2>/dev/null
xfconf-query -c xfce4-panel -p /panels/panel-1/icon-size -n -t int -s 16 2>/dev/null
# Ubuntu: dark panels and the bottom dock moved to the left edge, like the Ubuntu desktop. Done once; afterwards
# Panel Preferences (right-click a panel) is the user's. Mode 1 = vertical, position p=14 = free vertical panel.
if [ ! -f /etc/alpine-release ] && [ ! -e /root/.dock_done ] && xfconf-query -c xfce4-panel -p /panels/panel-2/position >/dev/null 2>&1; then
  setp() { xfconf-query -c xfce4-panel -p "$1" -s "$3" 2>/dev/null || xfconf-query -c xfce4-panel -p "$1" -n -t "$2" -s "$3" 2>/dev/null; }
  setp /panels/dark-mode bool true
  setp /panels/panel-2/mode uint 1
  setp /panels/panel-2/length-adjust bool false
  setp /panels/panel-2/length uint 94
  setp /panels/panel-2/size uint 52
  setp /panels/panel-2/icon-size uint 36
  setp /panels/panel-2/autohide-behavior uint 0
  setp /panels/panel-2/position string 'p=14;x=0;y=26'
  touch /root/.dock_done
fi
wait $WM
SES
chmod 755 /root/session.sh

# GNOME desktop (see ilhanpc-gnome): the default once installed, Xfce is the fallback.
cat > /root/session-gnome.sh <<'GSES'
#!/bin/sh
# GNOME session. Exit code 0 = GNOME Shell came up (and has ended since), 1 = no way of starting it worked.
# Everything is logged to /root/gnome.log. The end of the log is also copied to /sdcard/IlhanPC/gnome-log.txt, so it
# can be opened (and sent) from the phone's file manager.
LOG=/root/gnome.log
SHARED=/sdcard/IlhanPC
STATUS="IlhanPC: starting GNOME"
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null || echo 0)" -gt 200000 ]; then
  tail -n 400 "$LOG" > "$LOG.new" && mv -f "$LOG.new" "$LOG"
fi
echo "=== GNOME session $(date) ===" >> "$LOG"
echo "Starting GNOME. This can take a minute. If it does not start, Xfce comes back by itself." >> "$LOG"
copy_log() { [ -d "$SHARED" ] && tail -n 700 "$LOG" > "$SHARED/gnome-log.txt" 2>/dev/null; return 0; }
stop_gnome() { pkill -x gnome-shell; pkill -f gnome-session-binary; pkill -x dconf-service; pkill -x gjs; return 0; }
stop_status() { pkill -f "$STATUS" 2>/dev/null; return 0; }
trap 'exit 143' TERM INT HUP
trap 'stop_gnome; stop_status; copy_log' EXIT

pkill -x openbox; pkill -x xfwm4; pkill -x xfce4-panel; pkill -x xfdesktop; pkill -x xfsettingsd
# The FPS bar shows this word: "gnome starting" until GNOME Shell is up, then "gnome".
echo "gnome starting" > /tmp/wm
export XDG_SESSION_TYPE=x11
export XDG_CURRENT_DESKTOP=GNOME
export XDG_SESSION_DESKTOP=gnome
export DESKTOP_SESSION=gnome
# GNOME needs the real dconf (the memory backend used for Xfce forgets everything).
unset GSETTINGS_BACKEND
mkdir -p /root/.gnome-autostart-empty

# Instead of a black screen: a small window with the end of the log while GNOME starts (closed again once it is up).
if command -v xfce4-terminal >/dev/null 2>&1; then
  xfce4-terminal --disable-server --title "$STATUS" --geometry=90x18+110+40 -e "tail -n 30 -F $LOG" >/dev/null 2>&1 &
fi
# A copy of the log for the phone's file manager, refreshed while GNOME starts.
( while :; do copy_log; sleep 5; done ) &
COPIER=$!
SYSBUS=
trap 'kill $COPIER $SYSBUS 2>/dev/null; stop_gnome; stop_status; copy_log' EXIT

diag() {
  echo "--- diagnostics"
  echo "arch: $(uname -m)   kernel: $(uname -r)"
  echo "DISPLAY=$DISPLAY  XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR  DBUS=${DBUS_SESSION_BUS_ADDRESS:-none}"
  echo "free space: $(df -Pm /usr 2>/dev/null | awk 'NR==2 {print $4}') MB   memory: $(awk '/MemAvailable/ {print int($2 / 1024) " MB available"}' /proc/meminfo 2>/dev/null)"
  dpkg -l gnome-shell gnome-session-bin mutter-common libmutter-14-0 libgl1-mesa-dri 2>/dev/null | awk '/^ii/ {print "  " $2 " " $3}'
  gnome-shell --version 2>&1 | head -2
  ldd /usr/bin/gnome-shell 2>&1 | grep -i 'not found'
  command -v xrandr >/dev/null 2>&1 && xrandr 2>&1 | head -3
  command -v xdpyinfo >/dev/null 2>&1 && xdpyinfo 2>&1 | grep -E 'GLX|RANDR|Composite|DAMAGE|XInputExtension|XKEYBOARD|SYNC|Present|XFIXES' | head -12
  command -v glxinfo >/dev/null 2>&1 && glxinfo -B 2>&1 | head -12
  command -v dbus-send >/dev/null 2>&1 && dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>&1 | head -4
  echo "--- end diagnostics"
}
diag >> "$LOG" 2>&1

# GNOME Shell talks to the system D-Bus (login1, UPower, colord ...). Without systemd there is no system bus, and the
# Shell then stops at the first place that asks for it ("Could not connect: No such file or directory", seen in the log
# of the first tests). A plain permissive bus with no services behind it makes the missing services fail the normal
# way, like on a desktop without systemd.
start_system_bus() {
  mkdir -p /run/dbus
  if [ -S /run/dbus/system_bus_socket ] && dbus-send --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
    echo "system bus: already running"
    return 0
  fi
  rm -f /run/dbus/system_bus_socket
  cat > /root/system-bus.conf <<'BUSCONF'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <type>system</type>
  <listen>unix:path=/run/dbus/system_bus_socket</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow user="*"/>
    <allow own="*"/>
    <allow send_type="method_call"/>
    <allow send_type="signal"/>
    <allow send_type="method_return"/>
    <allow send_type="error"/>
    <allow receive_type="method_call"/>
    <allow receive_type="signal"/>
    <allow receive_type="method_return"/>
    <allow receive_type="error"/>
  </policy>
</busconfig>
BUSCONF
  dbus-daemon --config-file=/root/system-bus.conf --nofork --nopidfile >> "$LOG" 2>&1 &
  SYSBUS=$!
  i=0
  while [ ! -S /run/dbus/system_bus_socket ] && [ $i -lt 50 ]; do
    sleep 0.1
    i=$((i + 1))
  done
  if [ -S /run/dbus/system_bus_socket ]; then echo "system bus: started (pid $SYSBUS)"; else echo "system bus: could not be started"; fi
}

# The Shell picks its "login manager" with a check for /run/systemd/seats and then needs systemd's login1 service.
# There is no login1 here, so the dummy login manager (the one the Shell itself uses without systemd) is forced:
# loginManager.js is read out of the Shell's resource file, patched, and loaded instead of the original through
# G_RESOURCE_OVERLAYS. Done at every start, so it follows package updates.
patch_login_manager() {
  OVL=/root/gnome-overlay
  rm -rf "$OVL"
  mkdir -p "$OVL/misc"
  got=0
  for res in /usr/share/gnome-shell/gnome-shell-js.gresource /usr/lib/gnome-shell/*.gresource; do
    [ -f "$res" ] || continue
    if gresource extract "$res" /org/gnome/shell/misc/loginManager.js > "$OVL/misc/orig.js" 2>/dev/null && [ -s "$OVL/misc/orig.js" ]; then got=1; break; fi
  done
  if [ $got = 0 ]; then
    echo "login manager patch: loginManager.js not found in the resource files"
    rm -rf "$OVL"
    return 1
  fi
  sed -E "s#GLib\.access\(['\"]/run/systemd/seats['\"], *0\) *>= *0#false#" "$OVL/misc/orig.js" > "$OVL/misc/loginManager.js"
  if cmp -s "$OVL/misc/orig.js" "$OVL/misc/loginManager.js"; then
    sed -E 's#new LoginManagerSystemd\(\)#new LoginManagerDummy()#' "$OVL/misc/orig.js" > "$OVL/misc/loginManager.js"
  fi
  if cmp -s "$OVL/misc/orig.js" "$OVL/misc/loginManager.js"; then
    echo "login manager patch: loginManager.js looks different than expected, not patched"
    rm -rf "$OVL"
    return 1
  fi
  rm -f "$OVL/misc/orig.js"
  export G_RESOURCE_OVERLAYS="/org/gnome/shell=$OVL"
  echo "login manager patch: done (dummy login manager, no systemd needed)"
  return 0
}

if [ -e /run/systemd/seats ]; then
  echo "removing /run/systemd/seats (it makes the Shell expect systemd)" >> "$LOG"
  rm -rf /run/systemd/seats
fi
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket
{ start_system_bus; patch_login_manager; } >> "$LOG" 2>&1

# First GNOME start only: settings that suit a phone without a GPU (animations off), Yaru, Ubuntu dock, logo wallpaper.
if [ ! -e /root/.gnome_configured ]; then
  (
    n=0
    while [ $n -lt 60 ]; do
      gsettings get org.gnome.shell enabled-extensions >/dev/null 2>&1 && break
      n=$((n + 1))
      sleep 1
    done
    gsettings set org.gnome.desktop.interface enable-animations false
    gsettings set org.gnome.desktop.session idle-delay 0
    [ -d /usr/share/themes/Yaru ] && gsettings set org.gnome.desktop.interface gtk-theme Yaru
    [ -d /usr/share/icons/Yaru ] && gsettings set org.gnome.desktop.interface icon-theme Yaru
    [ -d /usr/share/gnome-shell/extensions/ubuntu-dock@ubuntu.com ] && gsettings set org.gnome.shell enabled-extensions "['ubuntu-dock@ubuntu.com']"
    W=/usr/share/backgrounds/ilhanpc/ilhanpc-wallpaper.png
    if [ -f "$W" ]; then
      gsettings set org.gnome.desktop.background picture-uri "file://$W"
      gsettings set org.gnome.desktop.background picture-uri-dark "file://$W"
      gsettings set org.gnome.desktop.background picture-options zoom
    fi
    touch /root/.gnome_configured
  ) >> "$LOG" 2>&1 &
fi

# True (0) when another window manager than Openbox/Xfwm4 now owns the screen, which means GNOME Shell is up.
# 2 = cannot tell (xprop is not installed yet).
ready() {
  command -v xprop >/dev/null 2>&1 || return 2
  wid=$(xprop -root _NET_SUPPORTING_WM_CHECK 2>/dev/null | sed -n 's/.*window id # *//p')
  [ -n "$wid" ] || return 1
  wname=$(xprop -id "$wid" _NET_WM_NAME 2>/dev/null | sed -n 's/^[^=]*= *"\(.*\)"$/\1/p')
  [ -n "$wname" ] || return 1
  case "$wname" in
    *[Oo]penbox*|*[Xx]fwm*) return 1 ;;
  esac
  return 0
}

# Runs one way of starting GNOME. Succeeds when GNOME Shell came up. A way that shows no GNOME Shell window within
# 150 seconds is stopped (otherwise a hung start would leave the screen black for good).
try() {
  echo "--- $*" >> "$LOG"
  t0=$(date +%s)
  "$@" >> "$LOG" 2>&1 &
  pid=$!
  ok=0
  while kill -0 "$pid" 2>/dev/null; do
    sleep 2
    now=$(date +%s)
    ready
    r=$?
    # Without xprop the only sign is that the program is still running after 20 seconds.
    if [ $r = 0 ] || { [ $r = 2 ] && [ $((now - t0)) -ge 20 ]; }; then
      echo "--- GNOME Shell window after $((now - t0))s (window manager: ${wname:-unknown}), checking that it stays up" >> "$LOG"
      # The window manager name shows up before the Shell has built its own screen (the first tests crashed 1-2 seconds
      # after it), so it only counts as working when the process is still running 16 seconds later.
      k=0
      while [ $k -lt 8 ] && kill -0 "$pid" 2>/dev/null; do
        sleep 2
        k=$((k + 1))
      done
      if kill -0 "$pid" 2>/dev/null; then
        ok=1
        echo "--- GNOME Shell is up and stable" >> "$LOG"
        echo gnome > /tmp/wm
        ( sleep 3; stop_status ) &
      else
        echo "--- GNOME Shell stopped within 16 seconds of its window appearing" >> "$LOG"
      fi
      break
    fi
    if [ $((now - t0)) -ge 150 ]; then
      echo "--- no GNOME Shell window after 150s, stopping this way" >> "$LOG"
      kill "$pid" 2>/dev/null
      sleep 2
      kill -9 "$pid" 2>/dev/null
      break
    fi
  done
  if [ $ok = 1 ]; then
    wait "$pid"
    rc=$?
    echo "--- GNOME ended rc=$rc after $(($(date +%s) - t0))s" >> "$LOG"
    return 0
  fi
  wait "$pid" 2>/dev/null
  echo "--- did not start (rc=$?) after $(($(date +%s) - t0))s" >> "$LOG"
  stop_gnome
  sleep 1
  return 1
}

# The Shell on its own first (fewest parts), then through the session manager.
try gnome-shell --x11 --replace && exit 0
if command -v gnome-session-binary >/dev/null 2>&1; then
  try gnome-session-binary --builtin --disable-acceleration-check --session=ilhanpc-minimal --autostart=/root/.gnome-autostart-empty && exit 0
  try gnome-session-binary --builtin --session=ilhanpc-minimal --autostart=/root/.gnome-autostart-empty && exit 0
fi
echo "--- GNOME could not be started, Xfce is used instead" >> "$LOG"
exit 1
GSES
chmod 755 /root/session-gnome.sh
mkdir -p /usr/local/share/gnome-session/sessions
cat > /usr/local/share/gnome-session/sessions/ilhanpc-minimal.session <<'GSS'
[GNOME Session]
Name=IlhanPC minimal GNOME
RequiredComponents=org.gnome.Shell;
GSS

# Desktop icons (launchers must be executable to show up).
mkdir -p /root/Desktop
for f in xfce4-terminal thunar mousepad; do
  [ -f "/usr/share/applications/$f.desktop" ] && [ ! -e "/root/Desktop/$f.desktop" ] && cp "/usr/share/applications/$f.desktop" /root/Desktop/
done
[ -f /usr/local/share/applications/chromium.desktop ] && cp /usr/local/share/applications/chromium.desktop /root/Desktop/
[ -f /usr/share/applications/firefox.desktop ] && [ -x /usr/lib/firefox/firefox ] && [ ! -e /root/Desktop/firefox.desktop ] && cp /usr/share/applications/firefox.desktop /root/Desktop/
# Short labels under the icons ("Thunar File Manager" wrapped into two clipped lines).
[ -f /root/Desktop/thunar.desktop ] && sed -i '0,/^Name=/s|^Name=.*|Name=Files|' /root/Desktop/thunar.desktop
[ -f /root/Desktop/xfce4-terminal.desktop ] && sed -i '0,/^Name=/s|^Name=.*|Name=Terminal|' /root/Desktop/xfce4-terminal.desktop
[ -f /root/Desktop/mousepad.desktop ] && sed -i '0,/^Name=/s|^Name=.*|Name=Text Editor|' /root/Desktop/mousepad.desktop
chmod 755 /root/Desktop/*.desktop 2>/dev/null

# Default web browser. The globe icon in the panel and links in other programs call "exo-open --launch WebBrowser",
# which fails with "Input/output error" when no browser exists. Point it at ilhanpc-browser instead: that opens
# Firefox/Chromium, or offers to install Firefox. A choice made later in Settings > Preferred Applications is kept.
mkdir -p /root/.local/share/xfce4/helpers /root/.config/xfce4
cat > /root/.local/share/xfce4/helpers/custom-WebBrowser.desktop <<'HLP'
[Desktop Entry]
NoDisplay=true
Version=1.0
Encoding=UTF-8
Type=X-XFCE-Helper
X-XFCE-Category=WebBrowser
X-XFCE-CommandsWithParameter=/usr/local/bin/ilhanpc-browser "%s"
Icon=web-browser
Name=custom-WebBrowser
X-XFCE-Commands=/usr/local/bin/ilhanpc-browser
HLP
if ! grep -q '^WebBrowser=' /root/.config/xfce4/helpers.rc 2>/dev/null; then
  echo 'WebBrowser=custom-WebBrowser' >> /root/.config/xfce4/helpers.rc
fi
if command -v update-alternatives >/dev/null 2>&1 && [ "$(readlink -f /etc/alternatives/x-www-browser 2>/dev/null)" != /usr/local/bin/ilhanpc-browser ]; then
  update-alternatives --install /usr/bin/x-www-browser x-www-browser /usr/local/bin/ilhanpc-browser 90 >/dev/null 2>&1
fi

mkdir -p /usr/local/share/applications
cat > /usr/local/share/applications/ilhanpc-install-firefox.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Install Web Browser (Firefox)
Comment=Download the Firefox web browser (large, needs internet)
Exec=xfce4-terminal --title "Install Firefox" -x sh /usr/local/bin/ilhanpc-install-firefox
Icon=firefox
Terminal=false
Categories=System;Network;
DSK
cat > /usr/local/share/applications/ilhanpc-games.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Install games (Neverball, SuperTux)
Comment=Download a few light games (needs internet)
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-games"
Icon=applications-games
Terminal=false
Categories=System;Game;
DSK

# Optional Windows (.exe) support: menu entry that runs the setup script in a terminal.
mkdir -p /usr/local/share/applications
if [ -f /etc/alpine-release ]; then
cat > /usr/local/share/applications/ilhanpc-wine-setup.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Install Windows app support (Wine)
Comment=Optional: download Wine so .exe programs can run
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-wine-setup"
Icon=wine
Terminal=false
Categories=System;
DSK
fi

if [ -f /etc/alpine-release ]; then
cat > /usr/local/share/applications/ilhanpc-gpu-check.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=GPU experiment (check / Turnip)
Comment=Experimental: test whether the phone GPU can be used
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-gpu-check"
Icon=utilities-system-monitor
Terminal=false
Categories=System;
DSK
fi

if [ ! -f /etc/alpine-release ]; then
cat > /usr/local/share/applications/ilhanpc-gnome.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Switch to GNOME desktop
Comment=Ubuntu's own desktop (GNOME) instead of Xfce
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-gnome"
Icon=ubuntu-logo-icon
Terminal=false
Categories=System;Settings;
NotShowIn=GNOME;
DSK
cat > /usr/local/share/applications/ilhanpc-back-to-xfce.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Back to Xfce desktop
Comment=Leave GNOME and use the lighter Xfce desktop until the app is opened again
Exec=sh /usr/local/bin/ilhanpc-gnome off
Icon=system-log-out
Terminal=false
Categories=System;
OnlyShowIn=GNOME;
DSK
cat > /usr/local/share/applications/ilhanpc-opencode.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=OpenCode (AI coding agent)
Comment=AI coding agent in the terminal. Installs itself on first use (needs internet and an account or API key)
Exec=xfce4-terminal --title OpenCode -e "sh /usr/local/bin/ilhanpc-opencode"
Icon=utilities-terminal
Terminal=false
Categories=Development;
DSK
fi

cat > /usr/local/share/applications/ilhanpc-devtools.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Install developer tools (compiler, Node.js)
Comment=Compiler, Python headers, Node.js and libraries for building programs (needs internet)
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-devtools"
Icon=applications-development
Terminal=false
Categories=System;Development;
DSK

cat > /usr/local/share/applications/ilhanpc-perf.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Performance report
Comment=Measure CPU, memory and proot overhead (changes nothing)
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-perf"
Icon=utilities-system-monitor
Terminal=false
Categories=System;
DSK

if [ ! -f /etc/alpine-release ]; then
cat > /usr/local/share/applications/ilhanpc-ubuntu-look.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Ubuntu look (Yaru theme and wallpaper)
Comment=Make the desktop look like stock Ubuntu (needs internet)
Exec=xfce4-terminal --hold -e "sh /usr/local/bin/ilhanpc-ubuntu-look"
Icon=preferences-desktop-theme
Terminal=false
Categories=System;Settings;
DSK
fi

if [ -f /etc/alpine-release ]; then
cat > /usr/local/share/applications/ilhanpc-install-chromium.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Install Chromium (optional)
Comment=Download the Chromium web browser (large, needs internet)
Exec=xfce4-terminal --hold -e "sh -c 'apk update && apk add chromium && echo && echo Chromium installed. Close the app and open it again.'"
Icon=chromium
Terminal=false
Categories=System;Network;
DSK
fi

# Chromium launcher (rewritten on every start so tuning changes apply without reinstalling).
if [ -x /usr/bin/chromium ]; then
  cat > /usr/local/bin/chromium-proot <<'CHR'
#!/bin/sh
exec /usr/bin/chromium --no-sandbox --disable-gpu --disable-dev-shm-usage --no-zygote --no-first-run \
  --enable-low-end-device-mode --renderer-process-limit=2 --disable-background-networking --disable-sync \
  --disable-component-update --disable-breakpad --disable-crash-reporter --disable-smooth-scrolling \
  --in-process-gpu --disable-lcd-text --num-raster-threads=2 \
  --enable-features=NetworkServiceInProcess2 \
  --disable-features=TranslateUI,MediaRouter,OptimizationHints,BackForwardCache,CalculateNativeWinOcclusion,AudioServiceOutOfProcess --force-device-scale-factor=1 "$@"
CHR
  chmod 755 /usr/local/bin/chromium-proot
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
  cp /usr/local/share/applications/chromium.desktop /root/Desktop/ 2>/dev/null
  chmod 755 /root/Desktop/chromium.desktop 2>/dev/null
fi

# Electron/Chromium based programs (Visual Studio Code, Discord, Chrome, ...): menu entries that start them with the
# flags that work in proot (no sandbox, no GPU), and a "code" command for the terminal. Runs in the background.
( sh /usr/local/bin/ilhanpc-electron --fix-menu >/dev/null 2>&1 ) &

# Slow caches (installed packages changed): rebuilt in the background so they never delay the desktop.
if [ -e /root/.need_caches ]; then
  (
    echo "Updating icon/schema caches in the background..."
    timeout 300 glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1
    timeout 300 gdk-pixbuf-query-loaders --update-cache >/dev/null 2>&1
    for d in /usr/share/icons/*; do timeout 600 gtk-update-icon-cache -t "$d" >/dev/null 2>&1; done
    rm -f /root/.need_caches
    touch /root/.caches_done
    echo "Caches updated"
  ) &
fi

# One-time font cache rebuild in the background (a stale cache makes every new program slow to start).
if [ ! -e /root/.fc_done ]; then
  ( fc-cache -f >/dev/null 2>&1; touch /root/.fc_done ) &
fi

# Keep the screen alive: desktop sessions are restarted when they end.
# GNOME is the default desktop once it is installed (opt out: ilhanpc-gnome default off). Xfce is the fallback: it is
# used when GNOME is not installed, when GNOME did not start twice in a row, or when "Back to Xfce" was chosen
# (/root/.try_xfce, only until the app is opened again). A GNOME that did not start is not tried again at every start
# (that would be a long black screen each time): /root/.gnome_failed holds the checksum of the GNOME session script
# that failed, so it is tried again after an app update (new script), with "Switch to GNOME desktop" or with
# "ilhanpc-gnome default on".
rm -f /root/.try_xfce
(
  n=0
  gn_fail=0
  gcheck=$(cksum < /root/session-gnome.sh 2>/dev/null)
  while [ $n -lt 5 ]; do
    xrdb -merge /dev/null 2>/dev/null
    want_gnome=0
    if [ -x /usr/bin/gnome-shell ]; then
      if [ -e /root/.try_gnome ]; then
        want_gnome=1
        rm -f /root/.try_gnome
      elif [ ! -e /root/.gnome_off ] && [ ! -e /root/.try_xfce ] && [ $gn_fail -lt 2 ]; then
        if [ "$(cat /root/.gnome_failed 2>/dev/null)" = "$gcheck" ]; then
          echo "GNOME did not start with this version before, using Xfce (log: /sdcard/IlhanPC/gnome-log.txt). Applications > Switch to GNOME desktop tries again."
          gn_fail=2
        else
          want_gnome=1
        fi
      fi
    fi
    if [ $want_gnome = 1 ]; then
      echo "Starting the GNOME session (log: /root/gnome.log, copy: /sdcard/IlhanPC/gnome-log.txt)..."
      g0=$(date +%s)
      dbus-launch --exit-with-session /root/session-gnome.sh
      grc=$?
      g1=$(date +%s)
      if [ -e /root/.try_xfce ]; then
        echo "GNOME left on request"
      elif [ $grc -ne 0 ] || [ $((g1 - g0)) -lt 30 ]; then
        gn_fail=$((gn_fail + 1))
        echo "GNOME did not start (code $grc, $((g1 - g0))s), $gn_fail/2, see /sdcard/IlhanPC/gnome-log.txt"
        if [ $gn_fail -ge 2 ]; then echo "$gcheck" > /root/.gnome_failed; fi
      else
        gn_fail=0
        rm -f /root/.gnome_failed
        echo "GNOME session ended"
      fi
      sleep 2
      continue
    fi
    t0=$(date +%s)
    dbus-launch --exit-with-session /root/session.sh
    t1=$(date +%s)
    # A session that ran for a while was not a crash loop: start counting again.
    if [ $((t1 - t0)) -gt 60 ]; then n=0; else n=$((n + 1)); fi
    echo "Xfce session ended ($n/5), restarting in 2s..."
    sleep 2
  done
) &

wait $XVFB
