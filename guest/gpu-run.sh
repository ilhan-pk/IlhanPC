#!/bin/sh
# IlhanPC - EXPERIMENTAL GPU bridge (virgl + ANGLE). It may not work on every phone; nothing runs unless you use it.
#
#   gpu <program> [args]      run ONE OpenGL program through the phone GPU (on the CPU if the bridge is not available)
#   gpu --android <program>   same, but through the phone's own OpenGL ES driver instead of ANGLE
#   gpu --mode=angle2 <prog>  choose the way yourself: angle (ANGLE vulkan-null), angle2 (ANGLE vulkan), angle3 (ANGLE gl), android
#   gpu check                 test the bridge, compare CPU and GPU speed, save /sdcard/IlhanPC/gpu-report.txt
#   gpu status                show what the app's GPU server says
#
# Chain:  program -> Mesa "virpipe" -> /tmp/.virgl_test -> virgl server (inside the app) -> ANGLE -> Vulkan -> GPU
# The app starts the server when this script asks for it (/tmp/.gpu-request) and answers in /tmp/.gpu-status.

SOCK=/tmp/.virgl_test
REQ=/tmp/.gpu-request
STAT=/tmp/.gpu-status
SLOG=/tmp/virgl-server.log
SAVED_MODE=/root/.gpu_mode
SAVED_VAR=/root/.gpu_variant

usage() {
  echo "usage:  gpu <program> [args]     run a program with the phone GPU (experimental)"
  echo "        gpu --android <program>  use the phone's own OpenGL ES driver (instead of ANGLE)"
  echo "        gpu --mode=angle|angle2|angle3|android <program>   choose the way yourself"
  echo "        gpu check                test it and save a report to /sdcard/IlhanPC/gpu-report.txt"
  echo "        gpu status               show the GPU server status"
  exit 1
}

# Ask the app for the server and wait until it is listening. 0 = ready, 1 = failed (reason in $STAT).
request_server() {
  _m="$1"
  case "$(cat "$STAT" 2>/dev/null)" in failed*) rm -f "$STAT" ;; esac
  echo "$_m" > "$REQ.tmp" && mv "$REQ.tmp" "$REQ"
  _i=0
  while [ "$_i" -lt 40 ]; do
    _s=$(cat "$STAT" 2>/dev/null)
    case "$_s" in
      "running $_m") [ -S "$SOCK" ] && return 0 ;;
      failed*) return 1 ;;
    esac
    sleep 0.5
    _i=$((_i + 1))
  done
  echo "timeout: the app did not answer (is this the IlhanPC desktop?)" > "$STAT.local" 2>/dev/null
  return 1
}

# Run a command with Mesa pointed at the bridge.  genv <sw|nosw> command...
# sw   keeps LIBGL_ALWAYS_SOFTWARE=1 (the documented way for virpipe), nosw removes it. `gpu check` finds out which one works.
genv() {
  _v="$1"
  shift
  if [ "$_v" = nosw ]; then
    env -u LIBGL_ALWAYS_SOFTWARE GALLIUM_DRIVER=virpipe MESA_GL_VERSION_OVERRIDE=4.1COMPAT \
      MESA_GLSL_VERSION_OVERRIDE=410 MESA_GLES_VERSION_OVERRIDE=3.1 ${GPU_DEBUG:+LIBGL_DEBUG=verbose} "$@"
  else
    env LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=virpipe MESA_GL_VERSION_OVERRIDE=4.1COMPAT \
      MESA_GLSL_VERSION_OVERRIDE=410 MESA_GLES_VERSION_OVERRIDE=3.1 ${GPU_DEBUG:+LIBGL_DEBUG=verbose} "$@"
  fi
}

renderer() { # renderer <cpu|sw|nosw>: the lines of glxinfo that matter, and how it ended (a crash prints nothing else)
  if [ "$1" = cpu ]; then
    _o=$(timeout -k 2 20 glxinfo -B 2>&1; echo "exit status: $?")
  else
    _o=$(GPU_DEBUG=1; genv "$1" timeout -k 2 20 glxinfo -B 2>&1; echo "exit status: $?")
  fi
  printf '%s\n' "$_o" | grep -E "OpenGL renderer|OpenGL version|direct rendering|rror|ailed|exit status|libGL|MESA|irgl|vtest|driver" | head -n 14
}

bench() { # bench <cpu|sw|nosw>: prints the FPS number of glxgears (empty if it could not run)
  if [ "$1" = cpu ]; then
    _o=$(timeout -k 2 12 glxgears 2>&1)
  else
    _o=$(genv "$1" timeout -k 2 12 glxgears 2>&1)
  fi
  printf '%s\n' "$_o" | grep -i 'fps' | tail -n 1 | sed 's/.*= *\([0-9.]*\) *FPS.*/\1/'
}

try_mode() { # try_mode <angle|android> <cpu fps>: 0 when OpenGL really goes through virgl
  echo
  echo "--- mode: $1 ---"
  if ! request_server "$1"; then
    echo "The GPU server did not start: $(cat "$STAT" 2>/dev/null || cat "$STAT.local" 2>/dev/null)"
    case "$(cat "$STAT" 2>/dev/null)" in
      *virgl-server.log*)
        echo "Server log:"
        tail -n 25 "$SLOG" 2>/dev/null | sed 's/^/   /'
        ;;
    esac
    return 1
  fi
  echo "The server is listening ($SOCK)."
  for v in sw nosw; do
    r=$(renderer "$v")
    echo "variant $v:"
    echo "$r" | sed 's/^/   /'
    rl=$(printf '%s\n' "$r" | grep "OpenGL renderer")
    case "$rl" in
      *[Vv]irgl* | *VIRGL*)
        f=$(bench "$v")
        echo "glxgears through the GPU bridge: ${f:-?} FPS   (CPU: ${2:-?} FPS)"
        echo "$1" > "$SAVED_MODE"
        echo "$v" > "$SAVED_VAR"
        echo "RESULT: the GPU bridge works ($1 mode). Start programs with:  gpu <program>"
        return 0
        ;;
    esac
  done
  echo "OpenGL did not go through virgl. Server log:"
  tail -n 25 "$SLOG" 2>/dev/null | sed 's/^/   /'
  return 1
}

check() {
  DISPLAY="${DISPLAY:-:0}"
  export DISPLAY
  OUT=/sdcard/IlhanPC/gpu-report.txt
  mkdir -p /sdcard/IlhanPC 2>/dev/null
  : > "$OUT" 2>/dev/null || OUT=/tmp/gpu-report.txt
  {
    echo "=== IlhanPC GPU bridge report ($(date)) ==="
    echo "cpu: $(uname -m)   $(grep -m1 PRETTY_NAME /etc/os-release 2>/dev/null)"
    echo "files bundled in the app:"
    sed 's/^/   /' /tmp/.gpu-files 2>/dev/null || echo "   (list not available)"
    if command -v dpkg >/dev/null 2>&1; then
      dpkg -l 2>/dev/null | awk '/mesa|libgallium|libepoxy/ {print "   " $2 " " $3}' | head -n 12
    else
      apk info -v 2>/dev/null | grep -i mesa | sed 's/^/   /'
    fi

    if ! command -v glxgears >/dev/null 2>&1 || ! command -v glxinfo >/dev/null 2>&1; then
      echo "Installing the OpenGL test tools (needs internet)..."
      if command -v apt-get >/dev/null 2>&1; then
        apt-get update >/dev/null 2>&1
        apt-get install -y --no-install-recommends mesa-utils >/dev/null 2>&1
      else
        apk add --no-cache mesa-demos >/dev/null 2>&1
      fi
    fi
    if ! command -v glxgears >/dev/null 2>&1 || ! command -v glxinfo >/dev/null 2>&1; then
      echo "RESULT: glxinfo/glxgears could not be installed (no internet?). Connect and run 'gpu check' again."
      return 1
    fi

    echo
    echo "--- is the virgl driver inside this Mesa? ---"
    found=0
    for f in /usr/lib/*/dri/*_dri.so /usr/lib/*/libgallium*.so /usr/lib/dri/*_dri.so /usr/lib/xorg/modules/dri/*_dri.so; do
      [ -f "$f" ] || continue
      if grep -a -q virpipe "$f" 2>/dev/null; then
        echo "yes: $f"
        found=1
        break
      fi
    done
    [ "$found" = 1 ] || echo "NOT FOUND in the usual Mesa files (the test below will show whether it works anyway)."

    echo
    echo "--- CPU (llvmpipe), for comparison ---"
    renderer cpu | sed 's/^/   /'
    cpu_fps=$(bench cpu)
    echo "glxgears on the CPU: ${cpu_fps:-?} FPS"

    ok=0
    for m in angle angle2 angle3 android; do
      if try_mode "$m" "$cpu_fps"; then
        ok=1
        break
      fi
    done
    echo
    if [ "$ok" = 1 ]; then
      echo "Example:  gpu neverball      (works only for programs started from a terminal or a launcher with 'gpu')"
    else
      echo "RESULT: the GPU bridge does not work on this phone / build. Everything keeps running on the CPU as before."
      echo
      echo "--- what the phone says about its graphics (collected by the app) ---"
      rm -f /tmp/gpu-android.txt
      echo diag > "$REQ.tmp" && mv "$REQ.tmp" "$REQ"
      _i=0
      while [ ! -f /tmp/gpu-android.txt ] && [ "$_i" -lt 30 ]; do
        sleep 0.5
        _i=$((_i + 1))
      done
      cat /tmp/gpu-android.txt 2>/dev/null || echo "(no answer from the app)"
      echo
      echo "Please send $OUT to the developer."
    fi
  } 2>&1 | tee "$OUT"
  echo
  echo "Report saved: $OUT"
}

MODE=""
case "$1" in
  "" | -h | --help) usage ;;
  check) check; exit 0 ;;
  status)
    echo "status : $(cat "$STAT" 2>/dev/null || echo 'no request yet')"
    echo "socket : $(ls "$SOCK" 2>/dev/null || echo 'not listening')"
    echo "mode   : $(cat "$SAVED_MODE" 2>/dev/null || echo 'not tested yet (run: gpu check)')"
    tail -n 10 "$SLOG" 2>/dev/null | sed 's/^/log    : /'
    exit 0
    ;;
  --android) MODE=android; shift ;;
  --mode=angle | --mode=angle2 | --mode=angle3 | --mode=android) MODE="${1#--mode=}"; shift ;;
esac
[ $# -gt 0 ] || usage
[ -n "$MODE" ] || MODE=$(cat "$SAVED_MODE" 2>/dev/null)
[ -n "$MODE" ] || MODE=angle
VARIANT=$(cat "$SAVED_VAR" 2>/dev/null)
[ -n "$VARIANT" ] || VARIANT=sw

if request_server "$MODE"; then
  genv "$VARIANT" "$@"
  exit $?
fi
echo "GPU bridge not available: $(cat "$STAT" 2>/dev/null || cat "$STAT.local" 2>/dev/null)" >&2
echo "(run 'gpu check' for details) - starting the program on the CPU instead." >&2
exec "$@"
