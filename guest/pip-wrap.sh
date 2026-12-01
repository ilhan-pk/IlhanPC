#!/bin/sh
# pip for IlhanPC (installed as /usr/local/bin/pip and pip3, rewritten on every start).
# It runs the normal pip and quietly fixes the usual problems of pip on Ubuntu/Alpine inside proot:
#   - "externally-managed-environment": allowed through /etc/pip.conf, nothing to do here.
#   - "pip install tkinter": tkinter is not a pip package, it comes from the system (python3-tk).
#   - a package has to be compiled but there is no compiler yet: installs the build tools once, then retries.
#   - "Cannot uninstall ... installed by debian": retries with --ignore-installed.
# Inside a virtual environment the venv's own pip is used instead, this file is not involved.

PY=$(command -v python3 2>/dev/null)
if [ -z "$PY" ]; then
  echo "pip: Python is not installed. Install it with:" >&2
  echo "  Ubuntu:  apt install python3 python3-pip python3-venv python3-tk" >&2
  echo "  Alpine:  apk add python3 py3-pip" >&2
  exit 127
fi

sys_install() { # package names for apt (Ubuntu) and apk (Alpine) are given by the caller
  if [ -f /etc/alpine-release ]; then
    apk add --no-cache --no-progress "$2"
  else
    apt-get install -y "$1" || { apt-get update && apt-get install -y "$1"; }
  fi
}

# 1) "pip install tkinter" -> tkinter belongs to Python itself.
has_tk=0
for a in "$@"; do
  shift
  if [ "$a" = tkinter ]; then has_tk=1; else set -- "$@" "$a"; fi
done
if [ "$has_tk" = 1 ]; then
  echo "pip: tkinter is not a pip package. It is part of Python and comes from the system (python3-tk)."
  if "$PY" -c 'import tkinter' 2>/dev/null; then
    echo "pip: tkinter is already installed, nothing to do."
  else
    echo "pip: installing it now ..."
    sys_install python3-tk py3-tkinter || echo "pip: could not install tkinter (internet?)." >&2
  fi
  rest=0
  for a in "$@"; do
    case "$a" in -*|install) ;; *) rest=1 ;; esac
  done
  [ "$rest" = 0 ] && exit 0
fi

# 2) Everything except "install" is plain pip (colours, progress, prompts all work).
cmd=
for a in "$@"; do
  case "$a" in -*) ;; *) cmd=$a; break ;; esac
done
if [ "$cmd" != install ]; then
  exec "$PY" -m pip "$@"
fi

LOG=$(mktemp /tmp/pip-log.XXXXXX)
run() { { "$PY" -m pip "$@" 2>&1; echo $? > "$LOG.rc"; } | tee "$LOG"; return "$(cat "$LOG.rc")"; }
done_() { rm -f "$LOG" "$LOG.rc"; exit "$1"; }

run "$@"
rc=$?
[ $rc -eq 0 ] && done_ 0

# 3) Installed by apt (Debian) and pip cannot remove it first.
if grep -q "Cannot uninstall" "$LOG" && grep -qiE "installed by debian|RECORD file not found|distutils" "$LOG"; then
  echo
  echo "pip: that package came from apt, installing over it ..."
  run "$@" --ignore-installed
  rc=$?
  [ $rc -eq 0 ] && done_ 0
fi

# 4) Needs a compiler (or the Python headers) that is not installed yet.
if grep -qE "subprocess-exited-with-error|Failed building wheel|Python\.h|gcc|cc1|compiler" "$LOG"; then
  need=0
  command -v gcc >/dev/null 2>&1 || need=1
  ls /usr/include/python3*/Python.h >/dev/null 2>&1 || need=1
  if [ "$need" = 1 ]; then
    echo
    echo "pip: this package has to be compiled and the build tools are not installed yet."
    if [ -t 0 ]; then
      printf "Install them now (a few hundred MB, needs internet)? [Y/n] "
      read -r ans
      case "$ans" in n|N|no|NO|No) done_ $rc ;; esac
      if sh /usr/local/bin/ilhanpc-devtools --quiet; then
        echo "pip: trying again ..."
        run "$@"
        rc=$?
      fi
    else
      echo "pip: run  sh /usr/local/bin/ilhanpc-devtools  and then try again." >&2
    fi
  fi
fi

done_ $rc
