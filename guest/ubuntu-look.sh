#!/bin/sh
# Optional: gives the Ubuntu desktop the stock Ubuntu look (Yaru theme, Yaru icons, Ubuntu wallpaper).
# Run it from Applications > System > "Ubuntu look", or:  sh /usr/local/bin/ilhanpc-ubuntu-look
export DEBIAN_FRONTEND=noninteractive

echo "=== Ubuntu look ==="
echo "Needs internet. Nothing is removed, you can undo it at the end of this page."
echo
apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and run this again."; exit 1; }

inst() {
  printf "Installing %s ... " "$1"
  if apt-get install -y --no-install-recommends "$1" >/dev/null 2>&1; then echo ok; else echo "not available"; fi
}
inst yaru-theme-gtk
inst yaru-theme-icon
inst ubuntu-wallpapers-focal
CODENAME=$(. /etc/os-release 2>/dev/null; echo "$VERSION_CODENAME")
[ -n "$CODENAME" ] && inst "ubuntu-wallpapers-$CODENAME"

# Theme + icons: applied now and again on every start (the app reads these two files).
if [ -d /usr/share/themes/Yaru ]; then
  echo Yaru > /root/.theme_gtk
  xfconf-query -c xsettings -p /Net/ThemeName -s Yaru 2>/dev/null
  echo "Theme: Yaru"
else
  echo "Yaru theme missing, theme not changed."
fi
if [ -d /usr/share/icons/Yaru ]; then
  echo Yaru > /root/.theme_icons
  xfconf-query -c xsettings -p /Net/IconThemeName -s Yaru 2>/dev/null
  echo "Icons: Yaru"
else
  echo "Yaru icons missing, icons not changed."
fi

# Wallpaper: the purple Focal Fossa cat if present, else any Ubuntu wallpaper.
WALL=$(find /usr/share/backgrounds -type f \( -name '*.jpg' -o -name '*.png' \) 2>/dev/null | grep -i focal | head -n1)
[ -n "$WALL" ] || WALL=$(find /usr/share/backgrounds -type f \( -name '*.jpg' -o -name '*.png' \) 2>/dev/null | grep -i -E "${CODENAME:-noble}|ubuntu" | head -n1)
if [ -n "$WALL" ]; then
  for k in $(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep last-image); do
    xfconf-query -c xfce4-desktop -p "$k" -s "$WALL"
  done
  for k in $(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep image-style); do
    xfconf-query -c xfce4-desktop -p "$k" -s 5
  done
  echo "Wallpaper: $WALL"
else
  echo "No Ubuntu wallpaper found, wallpaper not changed."
fi

echo
echo "Done. If some windows still look old, close the app and open it again."
echo
echo "To undo:  rm /root/.theme_gtk /root/.theme_icons   and pick another wallpaper"
echo "(right-click the desktop > Desktop Settings)."
