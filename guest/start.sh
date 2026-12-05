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
# No GPU: make GTK4 and Qt Quick apps draw on the CPU directly instead of going through a slow software OpenGL path.
export GSK_RENDERER=cairo
export QT_QUICK_BACKEND=software
# Fewer wasted start-up steps (every system call is slow under proot): no desktop-portal lookups, no DRI3/GLX probing.
export GTK_USE_PORTAL=0
export LIBGL_DRI3_DISABLE=1
export QT_QPA_PLATFORM=xcb
export QT_XCB_GL_INTEGRATION=none
export MALLOC_ARENA_MAX=2
mkdir -p "$XDG_RUNTIME_DIR" /tmp/.X11-unix
chmod 700 "$XDG_RUNTIME_DIR"
rm -f /tmp/.X0-lock /tmp/.X11-unix/X0 /tmp/Xvfb_screen0

# -fbdir: the screen is an mmap'd XWD file the Android side reads directly.
Xvfb :0 -screen 0 "${W}x${H}x24" -fbdir /tmp -nolisten tcp -ac +extension XTEST -dpi 96 -noreset &
XVFB=$!

# Speed: keep the display server and the window manager (the path of every mouse move and every redraw) on the phone's fast CPU
# cores. Works only where the system lets us read the core speeds and set the affinity; otherwise nothing changes.
# To switch it off: create the file /root/.no_pin
BIGCPUS=
if [ ! -e /root/.no_pin ] && command -v taskset >/dev/null 2>&1; then
  MINF=999999999
  MAXF=0
  for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do
    [ -r "$f" ] || continue
    v=$(cat "$f" 2>/dev/null)
    case "$v" in ''|*[!0-9]*) continue ;; esac
    [ "$v" -lt "$MINF" ] && MINF=$v
    [ "$v" -gt "$MAXF" ] && MAXF=$v
  done
  if [ "$MAXF" -gt "$MINF" ]; then
    for f in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/cpuinfo_max_freq; do
      [ -r "$f" ] || continue
      v=$(cat "$f" 2>/dev/null)
      case "$v" in ''|*[!0-9]*) continue ;; esac
      c=${f#/sys/devices/system/cpu/cpu}
      c=${c%%/*}
      [ "$v" -gt "$MINF" ] && BIGCPUS="${BIGCPUS:+$BIGCPUS,}$c"
    done
    # fewer than two fast cores: pinning would hurt more than it helps
    case "$BIGCPUS" in *,*) ;; *) BIGCPUS= ;; esac
  fi
  if [ -n "$BIGCPUS" ]; then
    taskset -pc "$BIGCPUS" "$XVFB" >/dev/null 2>&1 && echo "pinned Xvfb to cpus $BIGCPUS" >> /tmp/pin.log
  fi
fi
export BIGCPUS

# Every interactive shell on Ubuntu runs "groups" for a sudo hint (one more process under proot, and it prints a warning for each
# Android group id). These two files switch that off.
touch /root/.hushlogin /root/.sudo_as_admin_successful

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
# Mouse cursor: VioletVOutline (shipped inside the app, unpacked here once per app version). Ubuntu and Alpine alike.
CURTGZ=/usr/share/ilhanpc/cursor-VioletVOutline.tar.gz
if [ -f "$CURTGZ" ]; then
  CURVER=$(wc -c < "$CURTGZ" | tr -d ' ')
  if [ "$(cat /usr/share/icons/VioletVOutline/.ilhanpc-ver 2>/dev/null)" != "$CURVER" ]; then
    mkdir -p /usr/share/icons
    rm -rf /usr/share/icons/VioletVOutline
    tar -xzf "$CURTGZ" -C /usr/share/icons 2>/dev/null && echo "$CURVER" > /usr/share/icons/VioletVOutline/.ilhanpc-ver
  fi
fi
if [ -d /usr/share/icons/VioletVOutline/cursors ]; then
  mkdir -p /usr/share/icons/default
  printf '[Icon Theme]\nInherits=VioletVOutline\n' > /usr/share/icons/default/index.theme
  export XCURSOR_THEME=VioletVOutline
  export XCURSOR_SIZE=32
  HAVE_CURSOR=1
fi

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
if [ "$HAVE_CURSOR" = 1 ]; then
  sed -i 's|<property name="CursorThemeSize" type="int" value="24"/>|<property name="CursorThemeName" type="string" value="VioletVOutline"/>\n    <property name="CursorThemeSize" type="int" value="32"/>|' "$CONF/xsettings.xml"
fi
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
  # The FPS bar shows this word: the running window manager.
  echo openbox > /tmp/wm
  openbox >> /tmp/desktop.log 2>&1 &
  [ -n "$BIGCPUS" ] && taskset -pc "$BIGCPUS" $! >/dev/null 2>&1
else
  echo xfwm4 > /tmp/wm
  xfwm4 --compositor=off &
fi
WM=$!

# Restart helper: panel and settings daemon come back by themselves if they ever crash.
SUPS=
DLOG=/tmp/desktop.log
sup() { ( while :; do echo "--- start $* $(date +%T)" >> "$DLOG"; "$@" >> "$DLOG" 2>&1; echo "--- exit $? : $1 $(date +%T)" >> "$DLOG"; sleep 2; done ) & SUPS="$SUPS $!"; }
cleanup() { [ -n "$SUPS" ] && kill $SUPS 2>/dev/null; pkill -x xfce4-panel; pkill -x xfsettingsd; pkill -x xfdesktop; }
trap cleanup EXIT

# Wallpaper and desktop icons come from xfdesktop; it restarts by itself if it ever dies.
# The plain colour only shows for the first second until xfdesktop has painted.
# No screen blanking timers, no key-repeat surprises.
command -v xset >/dev/null 2>&1 && xset s off s noblank -dpms 2>/dev/null
command -v xsetroot >/dev/null 2>&1 && xsetroot -solid '#000000' -cursor_name left_ptr
sup xfdesktop
sleep 1
# Live wallpaper was removed again: clean up what an earlier version left behind.
rm -f /root/.livewall_off /root/.livewall_always /tmp/.livewall_failed /tmp/.active /tmp/livewall-mpv.log /usr/local/bin/ilhanpc-livewall \
  /usr/local/share/applications/ilhanpc-livewall.desktop
rm -rf /usr/share/ilhanpc/live-wallpaper.mp4
sup xfsettingsd --no-daemon
sup xfce4-panel --disable-wm-check
# Once: the IlhanPC wallpaper. Afterwards the choice is the user's (Desktop Settings). Afterwards the choice is the user's (Desktop Settings), this never runs again.
if [ ! -e /root/.wallpaper_done4 ] && [ -f /usr/share/backgrounds/ilhanpc/ilhanpc-wallpaper.png ]; then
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
    touch /root/.wallpaper_done4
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

# GNOME was tried and removed (too slow without a GPU). Tidy up what it left behind in an existing install.
rm -rf /root/session-gnome.sh /root/gnome-overlay /root/system-bus.conf /root/.gnome-autostart-empty /usr/local/share/gnome-session
rm -f /root/.gnome_configured /root/.gnome_failed /root/.gnome_off /root/.try_gnome /root/.try_xfce /root/gnome.log \
  /usr/local/bin/ilhanpc-gnome /usr/local/share/applications/ilhanpc-gnome.desktop /usr/local/share/applications/ilhanpc-back-to-xfce.desktop \
  /sdcard/IlhanPC/gnome-log.txt 2>/dev/null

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

# Experimental GPU bridge (virgl + ANGLE): only on arm64 builds, which are the only ones that bundle the files.
if [ "$(uname -m)" = aarch64 ]; then
cat > /usr/local/share/applications/ilhanpc-gpu-bridge.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=GPU bridge test (experimental)
Comment=Experimental: test OpenGL through the phone GPU (virgl + ANGLE) and compare the speed. Run programs with: gpu <program>
Exec=xfce4-terminal --hold --title GPU -e "gpu check"
Icon=video-display
Terminal=false
Categories=System;
DSK
else
  rm -f /usr/local/share/applications/ilhanpc-gpu-bridge.desktop
fi

if [ ! -f /etc/alpine-release ]; then
cat > /usr/local/share/applications/ilhanpc-security.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Cyber toolkit (nmap, sqlmap, hydra, ...)
Comment=Install and start security tools. Only for systems you own or may test (needs internet)
Exec=xfce4-terminal --title Cyber -e "sh /usr/local/bin/ilhanpc-security"
Icon=security-high
Terminal=false
Categories=System;Security;
DSK
cat > /usr/local/share/applications/ilhanpc-theme.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Miserable theme (dark purple look)
Comment=Installs the Lavanda dark GTK theme, fonts and wallpapers from Miserable_Xfce (needs internet)
Exec=xfce4-terminal --title Theme -e "sh /usr/local/bin/ilhanpc-theme"
Icon=preferences-desktop-theme
Terminal=false
Categories=Settings;
DSK

# "Cyber" look for the terminal: green on black, set once (afterwards the user's own terminal settings are kept).
if [ ! -e /root/.cyber_term_done ]; then
  mkdir -p /root/.config/xfce4/terminal
  if [ ! -e /root/.config/xfce4/terminal/terminalrc ]; then
    cat > /root/.config/xfce4/terminal/terminalrc <<'RC'
[Configuration]
FontName=Monospace 11
MiscAlwaysShowTabs=FALSE
MiscMenubarDefault=FALSE
ScrollingBar=TERMINAL_SCROLLBAR_NONE
ColorForeground=#00ff41
ColorBackground=#050a05
ColorCursor=#00ff41
ColorBoldUseDefault=FALSE
ColorPalette=#000000;#ff3b3b;#00ff41;#ffd400;#3b82ff;#c040ff;#00e5ff;#cfcfcf;#555555;#ff6e6e;#5dff7a;#fff06e;#6ea8ff;#d98aff;#6efaff;#ffffff
RC
  fi
  touch /root/.cyber_term_done
fi
# Shell look: green prompt, a short banner, handy aliases. The file is rewritten on every start, bash loads it from .bashrc.
cat > /etc/ilhanpc-cyber.sh <<'CY'
# IlhanPC cyber look (interactive shells only)
case $- in *i*) ;; *) return 0 2>/dev/null || exit 0 ;; esac
[ -n "$BASH_VERSION" ] || return 0 2>/dev/null
PS1='\[\e[1;32m\]┌──(\[\e[1;31m\]root㉿ilhanpc\[\e[1;32m\])-[\[\e[0;36m\]\w\[\e[1;32m\]]\n└─\[\e[1;31m\]#\[\e[0m\] '
alias ll='ls -lah --color=auto'
alias ls='ls --color=auto'
alias grep='grep --color=auto'
alias myip='ip -brief addr'
alias ports='ss -tulpn 2>/dev/null || netstat -tulpn'
alias cyber='ilhanpc-security'
alias scan='ilhanpc-security scan'
if [ -z "$ILHANPC_BANNER" ] && [ -t 1 ]; then
  export ILHANPC_BANNER=1
  printf '\e[1;32m  IlhanPC // cyber terminal\e[0m\n'
  printf '\e[0;32m  cyber = toolkit menu   scan <host> = port scan   myip   ports\e[0m\n\n'
fi
CY
if [ -f /root/.config/xfce4/terminal/terminalrc ] && ! grep -q '^MiscCursorBlinks=' /root/.config/xfce4/terminal/terminalrc; then
  sed -i '0,/^\[Configuration\]/s//[Configuration]\nMiscCursorBlinks=FALSE/' /root/.config/xfce4/terminal/terminalrc
fi
if ! grep -q 'ilhanpc-cyber.sh' /root/.bashrc 2>/dev/null; then
  printf '\n[ -f /etc/ilhanpc-cyber.sh ] && . /etc/ilhanpc-cyber.sh\n' >> /root/.bashrc
fi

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

# Desktop report for troubleshooting: what is installed, which libraries are missing and what the desktop programs printed.
# Copied to /sdcard/IlhanPC/desktop-log.txt (needs the storage permission) a while after start and again every time the session ends.
: > /tmp/desktop.log
desktop_report() {
  R=/tmp/desktop-report.txt
  {
    echo "=== IlhanPC desktop report $(date)"
    grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release 2>/dev/null
    uname -m
    echo "--- coreutils"; ls -l /usr/bin/env /usr/bin/ls /usr/bin/coreutils 2>&1 | head -n 5
    echo "--- programs"
    for b in openbox xfce4-panel xfdesktop xfsettingsd xfce4-terminal bwrap; do
      p=$(command -v $b 2>/dev/null); echo "$b: ${p:-NOT FOUND}"
      [ -n "$p" ] && ldd "$p" 2>&1 | grep -i 'not found'
    done
    echo "--- packages"
    for pk in xfce4-panel xfdesktop4 xfce4-settings openbox adwaita-icon-theme adwaita-icon-theme-legacy yaru-theme-icon yaru-theme-gtk librsvg2-common libgdk-pixbuf-2.0-0 libglycin-2-0 glycin-loaders bubblewrap; do
      printf '%s: ' "$pk"; dpkg-query -W -f='${Status} ${Version}\n' "$pk" 2>&1 | head -n 1
    done
    echo "--- icon themes"; ls /usr/share/icons 2>&1 | tr '\n' ' '; echo
    echo "--- theme files"; cat /root/.theme_gtk /root/.theme_icons 2>&1
    echo "--- processes"; ps -eo pid,etime,args 2>/dev/null | grep -E 'openbox|xfce4-panel|xfdesktop|xfsettingsd|dbus|Xvfb' | grep -v grep | head -n 12
    echo "--- desktop.log (last 150 lines)"; tail -n 150 /tmp/desktop.log 2>&1
  } > "$R" 2>&1
  if [ -d /sdcard/IlhanPC ] && [ -w /sdcard/IlhanPC ]; then cp -f "$R" /sdcard/IlhanPC/desktop-log.txt 2>/dev/null; fi
}
( sleep 25; desktop_report; while :; do sleep 60; desktop_report; done ) &

# Keep the screen alive: the desktop session is restarted when it ends.
(
  n=0
  while [ $n -lt 5 ]; do
    xrdb -merge /dev/null 2>/dev/null
    t0=$(date +%s)
    dbus-launch --exit-with-session /root/session.sh
    t1=$(date +%s)
    # A session that ran for a while was not a crash loop: start counting again.
    if [ $((t1 - t0)) -gt 60 ]; then n=0; else n=$((n + 1)); fi
    echo "Xfce session ended ($n/5), restarting in 2s..."
    desktop_report
    sleep 2
  done
) &

wait $XVFB
