#!/bin/sh
# Runs inside Ubuntu (via proot). INCREMENTAL like the Alpine setup: installs only what is missing.
# Progress goes to /root/.progress (0-100).
p() { echo "$1" > /root/.progress; }

export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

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
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf

# proot cannot switch users or start services: run apt as root, never start daemons, skip slow fsync.
mkdir -p /etc/apt/apt.conf.d
cat > /etc/apt/apt.conf.d/99ilhanpc <<'CONF'
APT::Sandbox::User "root";
Acquire::Retries "5";
APT::Install-Recommends "false";
Dpkg::Options { "--force-unsafe-io"; "--force-confold"; };
CONF
cat > /usr/sbin/policy-rc.d <<'POL'
#!/bin/sh
exit 101
POL
chmod 755 /usr/sbin/policy-rc.d
[ -s /etc/machine-id ] || cat /proc/sys/kernel/random/uuid | tr -d '-' > /etc/machine-id
mkdir -p /run/dbus /var/lib/dbus
[ -e /var/lib/dbus/machine-id ] || cp /etc/machine-id /var/lib/dbus/machine-id 2>/dev/null

CHANGED=0
UPDATED=0
upd() {
  [ "$UPDATED" = 1 ] && return 0
  echo "Updating package index..."
  retry apt-get update || return 1
  UPDATED=1
}

installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed'; }

missing_of() {
  for x in "$@"; do installed "$x" || echo "$x"; done
}

# group <required 1|0> <pkgs...>
group() {
  req=$1; shift
  miss=$(missing_of "$@")
  [ -z "$miss" ] && return 0
  upd || { [ "$req" = 1 ] && return 1; return 0; }
  echo "Installing: $(echo $miss)"
  if retry apt-get install -y --no-install-recommends $miss; then
    CHANGED=1
  elif [ "$req" = 1 ]; then
    return 1
  else
    echo "WARNING: could not install: $(echo $miss)"
  fi
  return 0
}

p 5
group 1 ca-certificates x11-xkb-utils xkb-data xvfb dbus-x11 x11-xserver-utils fonts-dejavu-core || exit 1
p 25
group 1 xfce4-panel xfdesktop4 xfce4-settings xfce4-terminal || exit 1
p 55
group 0 thunar mousepad
group 1 adwaita-icon-theme hicolor-icon-theme shared-mime-info || exit 1
p 70
for pkg in openbox procps fonts-noto-color-emoji xfce4-taskmanager ristretto xarchiver galculator zathura mpv xfce4-screenshooter xfce4-appfinder nano htop curl wget git yaru-theme-gtk yaru-theme-icon fonts-ubuntu python3 python3-pip python3-venv python3-tk python-is-python3 pipx; do
  group 0 "$pkg"
done
p 90

# GNOME is the default desktop. Xfce (above) stays installed as the fallback if GNOME ever fails to start.
# Skipped when the user chose Xfce (ilhanpc-gnome default off) or when there is not enough space.
if [ ! -e /root/.gnome_off ]; then
  free=$(df -Pm /usr 2>/dev/null | awk 'NR==2 {print $4}')
  if [ -n "$free" ] && [ "$free" -lt 2500 ] 2>/dev/null; then
    echo "Not enough free space for GNOME ($free MB free, about 2500 MB needed): staying on Xfce."
  else
    p 92
    # xprop/xdpyinfo/glxinfo: used to tell whether GNOME Shell came up and to explain why not (see gnome-log.txt).
    group 0 x11-utils
    group 0 mesa-utils
    group 0 gnome-shell gnome-session-bin gnome-session-common dconf-gsettings-backend dconf-service gsettings-desktop-schemas libgl1-mesa-dri
    p 97
    for pkg in gnome-shell-extension-ubuntu-dock yaru-theme-gnome-shell gnome-terminal gnome-text-editor; do
      group 0 "$pkg"
    done
  fi
fi

if [ "$CHANGED" = 1 ] || [ ! -e /root/.caches_done ]; then
  echo "Updating mime database..."
  timeout 120 update-mime-database /usr/share/mime 2>/dev/null || true
  touch /root/.need_caches
fi
apt-get clean 2>/dev/null
rm -rf /var/lib/apt/lists/partial 2>/dev/null
p 100
