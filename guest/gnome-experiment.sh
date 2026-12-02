#!/bin/sh
# GNOME desktop (Ubuntu's own, with the Ubuntu dock): an EXPERIMENT. Usually it stays off, Xfce is the desktop.
#
#   ilhanpc-gnome            asks what to do (install / start)
#   ilhanpc-gnome install    downloads a minimal GNOME (Ubuntu only)
#   ilhanpc-gnome on         switches the running desktop to GNOME right now
#   ilhanpc-gnome off        back to Xfce right now
#   ilhanpc-gnome status     what is installed / running, and the end of the log
#
# GNOME only runs when asked for: the next time IlhanPC is opened it starts with Xfce again, so a GNOME that does
# not work can never lock you out. If the screen stays black, close the app and open it again.
# Log: /root/gnome.log

PKGS="gnome-shell gnome-session-bin gnome-session-common gnome-shell-extension-ubuntu-dock yaru-theme-gnome-shell dconf-gsettings-backend dconf-service gsettings-desktop-schemas libgl1-mesa-dri gnome-terminal gnome-text-editor"
LOG=/root/gnome.log
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

is_installed() { [ -x /usr/bin/gnome-shell ]; }
is_running() { pgrep -x gnome-shell >/dev/null 2>&1; }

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
    echo "The GNOME experiment is only available on Ubuntu."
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
  touch /root/.try_gnome
  echo "Switching to GNOME. The first start can take a minute or two and it will be slow (no GPU)."
  echo "Back to Xfce: log out in GNOME, or run  ilhanpc-gnome off  in a terminal."
  echo "If the screen stays black: close the app and open it again, it starts with Xfce."
  sleep 2
  # Ending the Xfce session makes start.sh start the GNOME session instead.
  pkill -x openbox
  pkill -x xfwm4
  pkill -x xfce4-terminal
  return 0
}

do_off() {
  rm -f /root/.try_gnome
  # Ending the GNOME session makes start.sh start Xfce again.
  pkill -f session-gnome.sh
  pkill -x gnome-session-binary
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
  status)
    if is_installed; then echo "GNOME: installed"; else echo "GNOME: not installed"; fi
    if is_running; then echo "GNOME session: running"; else echo "GNOME session: not running"; fi
    [ -f "$LOG" ] && { echo "--- end of $LOG:"; tail -n 25 "$LOG"; }
    ;;
  menu|*)
    echo "=== GNOME desktop (experiment) ==="
    echo "Ubuntu's own desktop (GNOME Shell with the Ubuntu dock) instead of Xfce."
    echo
    echo "  - It draws on the CPU only (the phone GPU cannot be used), so expect a few frames per second."
    echo "  - Big download (several hundred MB) and about 2 GB of space."
    echo "  - Nothing else changes: the next time you open IlhanPC it starts with Xfce again."
    echo "  - It may not work at all inside proot. Then just close the app and open it again."
    echo
    if ! is_installed; then
      ask "Download and install GNOME now?" n || { pause; exit 0; }
      do_install || { pause; exit 1; }
      echo
    fi
    if ask "Start GNOME now?" y; then
      do_on
    else
      pause
    fi
    ;;
esac
