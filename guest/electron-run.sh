#!/bin/sh
# Electron / Chromium based programs (Visual Studio Code, Discord, Chrome, ...) inside proot.
#
#   ilhanpc-electron <program> [arguments]   start the program with the flags that make it work here:
#        --no-sandbox            the Chromium sandbox cannot start in proot
#        --disable-gpu           there is no GPU: draw in software (without this the window stays grey/blank)
#        --disable-dev-shm-usage use /tmp instead of shared memory
#      Visual Studio Code also needs its own data folder when it runs as root (and a simple password store).
#
#   ilhanpc-electron --fix-menu              run on every start (background): for every menu entry of such a program
#        in /usr/share/applications a copy that starts it through this wrapper is put into
#        /usr/local/share/applications (that folder wins over the system one, and survives package updates).
#        Also creates /usr/local/bin/code (and codium) so "code ." in a terminal works.

if [ "$1" = "--fix-menu" ]; then
  APPS=${ILHANPC_APPS:-/usr/share/applications}
  OVR=${ILHANPC_OVR:-/usr/local/share/applications}
  BIN=${ILHANPC_BIN:-/usr/local/bin}
  ME=/usr/local/bin/ilhanpc-electron
  MARK='# ilhanpc-electron'
  mkdir -p "$OVR"

  # Forget copies whose program was uninstalled.
  for f in "$OVR"/*.desktop; do
    [ -f "$f" ] || continue
    grep -q "^$MARK\$" "$f" 2>/dev/null || continue
    [ -f "$APPS/$(basename "$f")" ] || rm -f "$f"
  done

  for f in "$APPS"/*.desktop; do
    [ -f "$f" ] || continue
    name=$(basename "$f")
    # Never replace a launcher that something else put there (for example the Chromium launcher of start.sh).
    if [ -f "$OVR/$name" ] && ! grep -q "^$MARK\$" "$OVR/$name" 2>/dev/null; then continue; fi
    cmd=$(grep -m1 '^Exec=' "$f" 2>/dev/null | sed 's/^Exec=//')
    [ -n "$cmd" ] || continue
    prog=${cmd%% *}
    prog=$(printf '%s' "$prog" | tr -d '"')
    case "$prog" in
      "$ME"|env|sh|bash) continue ;;
      /*) ;;
      *) prog=$(command -v "$prog" 2>/dev/null) || continue ;;
    esac
    [ -f "$prog" ] || continue
    dir=$(dirname "$(readlink -f "$prog")")
    # Electron and Chrome-style programs ship a chrome-sandbox helper (or an app.asar) next to the program.
    if [ ! -e "$dir/chrome-sandbox" ] && [ ! -e "$dir/chrome_sandbox" ] && [ ! -e "$dir/resources/app.asar" ] && [ ! -e "$dir/resources/electron.asar" ]; then
      continue
    fi
    sed "s|^Exec=|Exec=$ME |" "$f" > "$OVR/$name.tmp" && {
      printf '\n%s\n' "$MARK" >> "$OVR/$name.tmp"
      mv -f "$OVR/$name.tmp" "$OVR/$name"
    }
  done

  # "code ." in a terminal.
  for c in code code-insiders codium; do
    if [ -x "/usr/bin/$c" ]; then
      printf '#!/bin/sh\nexec %s /usr/bin/%s "$@"\n' "$ME" "$c" > "$BIN/$c"
      chmod 755 "$BIN/$c"
    elif [ -f "$BIN/$c" ] && grep -q "ilhanpc-electron /usr/bin/$c" "$BIN/$c" 2>/dev/null; then
      rm -f "$BIN/$c"
    fi
  done
  exit 0
fi

if [ $# -eq 0 ]; then
  echo "usage: ilhanpc-electron <program> [arguments]" >&2
  echo "       ilhanpc-electron --fix-menu" >&2
  exit 1
fi

PROG=$1
shift
EXTRA="--no-sandbox --disable-gpu --disable-dev-shm-usage"
case "${PROG##*/}" in
  code|code-insiders|codium|vscodium)
    case " $* " in
      *" --user-data-dir"*) ;;
      *) EXTRA="$EXTRA --user-data-dir=/root/.config/Code-IlhanPC" ;;
    esac
    EXTRA="$EXTRA --password-store=basic"
    ;;
esac
# shellcheck disable=SC2086
exec "$PROG" $EXTRA "$@"
