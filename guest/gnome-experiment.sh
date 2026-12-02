#!/bin/sh
# GNOME desktop (Ubuntu's own, with the Ubuntu dock). GNOME is the default desktop once it is installed;
# Xfce stays installed as the fallback and is used automatically when GNOME fails to start.
#
#   ilhanpc-gnome             asks what to do
#   ilhanpc-gnome install     downloads GNOME if it is not installed yet (Ubuntu only)
#   ilhanpc-gnome on          switches the running desktop to GNOME right now
#   ilhanpc-gnome off         back to Xfce right now (until the app is opened again)
#   ilhanpc-gnome default on  GNOME is the desktop at every start (this is the normal state)
#   ilhanpc-gnome default off Xfce is the desktop at every start
#   ilhanpc-gnome status      what is installed / running, and the end of the log
#
# If the screen stays black, close the app and open it again: a GNOME that cannot start is skipped and Xfce is used.
# Log: /root/gnome.log, a copy is kept in the phone's IlhanPC folder as gnome-log.txt

PKGS="x11-utils mesa-utils gnome-shell gnome-session-bin gnome-session-common gnome-shell-extension-ubuntu-dock yaru-theme-gnome-shell dconf-gsettings-backend dconf-service gsettings-desktop-schemas libgl1-mesa-dri gnome-terminal gnome-text-editor"
LOG=/root/gnome.log
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

is_installed() { [ -x /usr/bin/gnome-shell ]; }
is_running() { pgrep -x gnome-shell >/dev/null 2>&1; }
is_default() { [ ! -e /root/.gnome_off ]; }

pause() { echo; printf "Press Enter to close. "; read -r _x; }

ask() { # ask "question" default(y|n)
  if [ "$2" = y ]; then printf "%s [Y/n] " "$1"; else printf "%s [y/N] " "$1"; fi
  read -r a
  case "$a" in
    y|Y|yes|YES|Yes) return 0 ;;
    n|N|no|NO|No) return 1 ;;
    *) [ "$2" = y ] ;;
  esac
}

do_install() {
  if [ -f /etc/alpine-release ]; then
    echo "GNOME is only available on Ubuntu."
    return 1
  fi
  free=$(df -Pm /usr 2>/dev/null | awk 'NR==2 {print $4}')
  if [ -n "$free" ] && [ "$free" -lt 2500 ] 2>/dev/null; then
    echo "Only about $free MB of space is free. GNOME needs roughly 2 GB. Free some space first."
    return 1
  fi
  echo "Downloading GNOME (several hundred MB, needs internet). This can take 10 minutes or more..."
  apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and try again."; return 1; }
  # shellcheck disable=SC2086
  if ! apt-get install -y --no-install-recommends $PKGS; then
    echo
    echo "One of the packages failed, trying them one by one ..."
    for pkg in $PKGS; do
      printf "  %s ... " "$pkg"
      if apt-get install -y --no-install-recommends "$pkg" >/dev/null 2>&1; then echo ok; else echo "not available"; fi
    done
  fi
  apt-get clean 2>/dev/null
  if is_installed; then
    echo
    echo "GNOME is installed."
    return 0
  fi
  echo
  echo "GNOME could not be installed. Check the internet connection and try again."
  return 1
}

do_on() {
  if ! is_installed; then
    echo "GNOME is not installed yet. Run:  ilhanpc-gnome install"
    return 1
  fi
  rm -f /root/.try_xfce /root/.gnome_failed
  touch /root/.try_gnome
  echo "Switching to GNOME. The first start can take a minute or two and it will be slow (no GPU)."
  echo "Back to Xfce: \"Back to Xfce desktop\" in the app grid, or  ilhanpc-gnome off  in a terminal."
  echo "If the screen stays black: close the app and open it again."
  sleep 2
  # Ending the Xfce session makes start.sh start the GNOME session instead.
  pkill -x openbox
  pkill -x xfwm4
  pkill -x xfce4-terminal
  return 0
}

do_off() {
  # Xfce until the app is opened again (the default is not changed).
  touch /root/.try_xfce
  rm -f /root/.try_gnome
  # Ending the GNOME session makes start.sh start Xfce.
  pkill -f session-gnome.sh
  pkill -f gnome-session-binary
  pkill -x gnome-shell
  echo "Going back to Xfce ..."
}

case "${1:-menu}" in
  install)
    do_install
    [ -t 0 ] && pause
    ;;
  on)
    do_on
    ;;
  off)
    do_off
    ;;
  default)
    case "$2" in
      off) touch /root/.gnome_off; echo "Xfce is now the desktop at every start." ;;
      on|"") rm -f /root/.gnome_off /root/.gnome_failed; echo "GNOME is now the desktop at every start (Xfce is the fallback)." ;;
      *) echo "usage: ilhanpc-gnome default on|off"; exit 1 ;;
    esac
    ;;
  status)
    if is_installed; then echo "GNOME: installed"; else echo "GNOME: not installed"; fi
    if is_default; then echo "Default desktop: GNOME"; else echo "Default desktop: Xfce"; fi
    if is_running; then echo "GNOME session: running"; else echo "GNOME session: not running"; fi
    [ -e /root/.gnome_failed ] && echo "GNOME did not start with this version of the app, so Xfce is used. \"ilhanpc-gnome on\" tries again."
    echo "Log file for the phone: /sdcard/IlhanPC/gnome-log.txt (open the IlhanPC folder in the phone's file manager)"
    [ -f "$LOG" ] && { echo "--- end of $LOG:"; tail -n 25 "$LOG"; }
    ;;
  menu|*)
    echo "=== GNOME desktop ==="
    echo "Ubuntu's own desktop (GNOME Shell with the Ubuntu dock). It draws on the CPU only, so it is slower than Xfce."
    echo "Xfce stays installed as the fallback: if GNOME cannot start, Xfce is used automatically."
    echo
    if ! is_installed; then
      ask "GNOME is not installed. Download it now (several hundred MB)?" y || { pause; exit 0; }
      do_install || { pause; exit 1; }
      echo
    fi
    if ! is_default; then
      ask "Make GNOME the desktop at every start?" y && rm -f /root/.gnome_off
    fi
    if ask "Switch to GNOME now?" y; then
      do_on
    else
      pause
    fi
    ;;
esac
