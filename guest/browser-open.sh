#!/bin/sh
# IlhanPC "Web Browser": opens Firefox (or Chromium) if one is installed. If none is installed yet, it offers to
# install Firefox in a terminal. This is what the globe icon in the panel and links in other programs call.
# Installed as /usr/local/bin/ilhanpc-browser and rewritten on every start.

if [ -x /usr/lib/firefox/firefox ] || [ -x /usr/lib/firefox-esr/firefox-esr ]; then
  exec firefox "$@"
fi
if command -v chromium-proot >/dev/null 2>&1; then
  exec chromium-proot "$@"
fi

if command -v xfce4-terminal >/dev/null 2>&1 && [ -n "$DISPLAY" ]; then
  exec xfce4-terminal --title "Install a web browser" -x sh /usr/local/bin/ilhanpc-install-firefox --ask "$@"
fi
echo "No web browser installed. Run: sh /usr/local/bin/ilhanpc-install-firefox" >&2
exit 1
