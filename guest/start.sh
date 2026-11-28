#!/bin/sh
# Starts Xvfb (framebuffer shared as a file, no VNC) and the Xfce desktop.
# Args: WIDTH HEIGHT
W="${1:-1280}"
H="${2:-720}"

export HOME=/root
export DISPLAY=:0
export XDG_RUNTIME_DIR=/tmp/xdg
export LIBGL_ALWAYS_SOFTWARE=1
export GDK_BACKEND=x11
export NO_AT_BRIDGE=1
mkdir -p "$XDG_RUNTIME_DIR" /tmp/.X11-unix
chmod 700 "$XDG_RUNTIME_DIR"
rm -f /tmp/.X0-lock /tmp/.X11-unix/X0 /tmp/Xvfb_screen0

# -fbdir: the screen is an mmap'd XWD file the Android side reads directly.
Xvfb :0 -screen 0 "${W}x${H}x24" -fbdir /tmp -nolisten tcp -ac +extension XTEST -dpi 120 &

i=0
while [ ! -S /tmp/.X11-unix/X0 ] && [ $i -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done

exec dbus-launch --exit-with-session startxfce4
