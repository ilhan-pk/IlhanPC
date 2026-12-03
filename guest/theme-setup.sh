#!/bin/sh
# Dark purple "Miserable_Xfce" look (https://github.com/mehedirm6244/Miserable_Xfce), the light-weight part of it:
#   - the Lavanda GTK theme, dark + compact (https://github.com/vinceliuice/Lavanda-gtk-theme)
#   - the fonts, the wallpapers and the GTK/terminal settings from the Miserable_Xfce repository
# NOT included on purpose: eww widgets, the picom animation compositor, skippy-xd, rofi and Kvantum. They need an animated
# compositor and GPU drawing; on this phone (CPU drawing only) that makes the desktop slow.
#
#   ilhanpc-theme          install and switch to it (needs internet); then close and open the app again
#   ilhanpc-theme undo     back to the Ubuntu (Yaru) look
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8
BK=/root/.ilhanpc-theme-backup
W=/tmp/ilhanpc-theme-work

pause() { [ -t 0 ] || return 0; echo; printf "Press Enter to close. "; read -r _x; }

if [ -f /etc/alpine-release ]; then echo "The theme is only set up for the Ubuntu system."; pause; exit 1; fi

if [ "$1" = undo ]; then
  rm -f /root/.theme_gtk
  if [ -d "$BK" ]; then
    for f in .config/gtk-3.0/gtk.css .config/xfce4/terminal/terminalrc; do
      rm -f "/root/$f"
      [ -f "$BK/$f" ] && cp -f "$BK/$f" "/root/$f"
    done
  fi
  echo "Back to the Ubuntu look. Close the app and open it again."
  pause; exit 0
fi

echo "=== Miserable theme ==="
echo "Needs internet, about 100 MB."
echo
apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and try again."; pause; exit 1; }
apt-get install -y --no-install-recommends git sassc libglib2.0-dev-bin ca-certificates >/dev/null 2>&1
command -v git >/dev/null 2>&1 || { echo "git could not be installed."; pause; exit 1; }

rm -rf "$W"; mkdir -p "$W"
echo "Downloading the Lavanda GTK theme ..."
git clone --depth 1 https://github.com/vinceliuice/Lavanda-gtk-theme "$W/lavanda" >/dev/null 2>&1 || { echo "Download failed."; pause; exit 1; }
echo "Building it (dark, compact) ..."
( cd "$W/lavanda" && sh ./install.sh -d /usr/share/themes -t standard -c dark -s compact ) 2>&1 | tail -n 5
THEME=$(ls -d /usr/share/themes/Lavanda*[Dd]ark*[Cc]ompact* 2>/dev/null | head -n 1)
THEME=${THEME##*/}
if [ -z "$THEME" ]; then
  echo "The Lavanda theme could not be built here (see the lines above). Nothing was changed."
  pause; exit 1
fi
echo "Theme: $THEME"

echo "Downloading the Miserable_Xfce files (fonts, wallpapers, settings) ..."
if git clone --depth 1 -b Serenade https://github.com/mehedirm6244/Miserable_Xfce "$W/mis" >/dev/null 2>&1; then
  H="$W/mis/home"
  mkdir -p "$BK/.config/gtk-3.0" "$BK/.config/xfce4/terminal"
  if [ -d "$H/.local/share/fonts" ]; then
    mkdir -p /usr/local/share/fonts/miserable
    cp -r "$H/.local/share/fonts/." /usr/local/share/fonts/miserable/ 2>/dev/null
    fc-cache -f >/dev/null 2>&1
    echo "  fonts installed"
  fi
  if [ -d "$H/.local/share/backgrounds" ]; then
    mkdir -p /usr/share/backgrounds/miserable
    # the largest picture is 16 MB: only the ones under 3 MB are kept
    find "$H/.local/share/backgrounds" -type f -size -3000k -exec cp {} /usr/share/backgrounds/miserable/ \; 2>/dev/null
    echo "  wallpapers: /usr/share/backgrounds/miserable (choose one with a right click on the desktop)"
  fi
  if [ -f "$H/.config/gtk-3.0/gtk.css" ]; then
    [ -f /root/.config/gtk-3.0/gtk.css ] && cp -f /root/.config/gtk-3.0/gtk.css "$BK/.config/gtk-3.0/gtk.css"
    mkdir -p /root/.config/gtk-3.0
    cp -f "$H/.config/gtk-3.0/gtk.css" /root/.config/gtk-3.0/gtk.css
    echo "  GTK settings"
  fi
  if [ -f "$H/.config/xfce4/terminal/terminalrc" ]; then
    [ -f /root/.config/xfce4/terminal/terminalrc ] && cp -f /root/.config/xfce4/terminal/terminalrc "$BK/.config/xfce4/terminal/terminalrc"
    mkdir -p /root/.config/xfce4/terminal
    cp -f "$H/.config/xfce4/terminal/terminalrc" /root/.config/xfce4/terminal/terminalrc
    echo "  terminal colours"
  fi
else
  echo "The Miserable_Xfce files could not be downloaded; only the GTK theme is applied."
fi

echo "$THEME" > /root/.theme_gtk
rm -rf "$W"
echo
echo "Done. Close the app and open it again to see it. Undo: ilhanpc-theme undo"
pause
