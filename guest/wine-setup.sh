#!/bin/sh
# IlhanPC - OPTIONAL Windows (.exe) support through Wine.
# Run it inside Alpine:  sh /usr/local/bin/ilhanpc-wine-setup
# (or tap Applications > System > "Install Windows app support (Wine)").
# Needs internet. Windows apps run slowly under proot; simple programs work best.

echo "=== IlhanPC: Windows app support (Wine) ==="
ARCH=$(uname -m)
echo "CPU: $ARCH"

retry() {
  n=0
  until "$@"; do
    n=$((n + 1))
    [ "$n" -ge 4 ] && return 1
    echo "network problem, retry $n/3 in 4s..."
    sleep 4
  done
}

retry apk update || { echo "No internet / apk update failed."; exit 1; }

WINE=""
case "$ARCH" in
  x86_64|i686|i386)
    echo "Installing Wine (runs x86 Windows programs natively on this CPU)..."
    retry apk add --no-cache wine || { echo "Could not install wine."; exit 1; }
    ;;
  *)
    echo "ARM phone: x86 Windows programs need an emulator layer (box64 + Wine, 'hangover')."
    echo "Trying hangover-wine from the Alpine testing repository (experimental)..."
    if retry apk add --no-cache box64 -X http://dl-cdn.alpinelinux.org/alpine/edge/testing hangover-wine; then
      echo "hangover-wine installed."
    else
      echo "hangover-wine could not be installed on this Alpine version."
      echo "Falling back to plain Wine (runs only ARM Windows programs)..."
      retry apk add --no-cache wine || { echo "Could not install wine either. Windows apps are not available on this setup."; exit 1; }
    fi
    ;;
esac

for c in wine wine64 hangover-wine; do
  if command -v "$c" >/dev/null 2>&1; then WINE="$c"; break; fi
done
if [ -z "$WINE" ]; then
  # hangover keeps its binaries in its own folder
  WINE=$(ls /usr/lib/hangover*/bin/wine /usr/lib/hangover*/wine 2>/dev/null | head -n 1)
fi
[ -n "$WINE" ] || { echo "Wine was installed but no 'wine' command was found."; exit 1; }
echo "Using: $WINE"

# Helpers for winetricks (optional).
retry apk add --no-cache winetricks cabextract p7zip >/dev/null 2>&1 || true

cat > /usr/local/bin/run-exe <<RUN
#!/bin/sh
# Usage: run-exe /path/to/program.exe
export WINEDEBUG=-all
export WINEDLLOVERRIDES="mscoree,mshtml="
export WINEPREFIX=\${WINEPREFIX:-/root/.wine}
exec $WINE "\$@"
RUN
chmod 755 /usr/local/bin/run-exe

# Double-click / "Open With" support for .exe and .msi files.
mkdir -p /usr/local/share/applications /root/.config
cat > /usr/local/share/applications/run-exe.desktop <<'DSK'
[Desktop Entry]
Type=Application
Name=Windows Program (Wine)
Exec=/usr/local/bin/run-exe %f
Icon=wine
Terminal=false
NoDisplay=true
MimeType=application/x-ms-dos-executable;application/x-msdownload;application/vnd.microsoft.portable-executable;application/x-msi;application/x-dosexec;
DSK
update-desktop-database /usr/local/share/applications 2>/dev/null || true
for m in application/x-ms-dos-executable application/x-msdownload application/vnd.microsoft.portable-executable application/x-msi application/x-dosexec; do
  grep -q "^$m=" /root/.config/mimeapps.list 2>/dev/null || {
    [ -f /root/.config/mimeapps.list ] || echo "[Default Applications]" > /root/.config/mimeapps.list
    echo "$m=run-exe.desktop" >> /root/.config/mimeapps.list
  }
done

echo "Preparing the Wine folder (first time takes a few minutes)..."
WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=" WINEPREFIX=/root/.wine timeout 600 "$WINE" wineboot --init >/dev/null 2>&1 || true

echo
echo "=== Done ==="
echo "Run a Windows program:   run-exe /sdcard/Download/program.exe"
echo "or open the .exe in Thunar (double-click / right-click > Open With > Windows Program)."
echo "Press Enter to close."
read _x
