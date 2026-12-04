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
for pkg in librsvg2-common adwaita-icon-theme-legacy openbox procps fonts-noto-color-emoji xfce4-taskmanager ristretto xarchiver galculator zathura mpv xfce4-screenshooter xfce4-appfinder nano htop curl wget git yaru-theme-gtk yaru-theme-icon fonts-ubuntu python3 python3-pip python3-venv python3-tk python-is-python3 pipx; do
  group 0 "$pkg"
done
p 90

# GNOME was tried and removed (too slow without a GPU). Take it off an existing install, once. Needs no internet.
# Only GNOME's own packages are purged; the Xfce desktop, Yaru themes and everything the user installed stay.
if [ ! -e /root/.gnome_removed ]; then
  if installed gnome-shell || installed gnome-session-bin; then
    p 92
    echo "Removing GNOME (frees about 2 GB)..."
    GN=""
    for pkg in gnome-shell gnome-session-bin gnome-session-common gnome-shell-extension-ubuntu-dock yaru-theme-gnome-shell gnome-terminal gnome-text-editor; do
      installed "$pkg" && GN="$GN $pkg"
    done
    # shellcheck disable=SC2086
    if apt-get purge -y $GN && apt-get autoremove --purge -y; then
      touch /root/.gnome_removed
    else
      echo "WARNING: could not remove GNOME completely, will try again at the next start."
    fi
    CHANGED=1
  else
    touch /root/.gnome_removed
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
