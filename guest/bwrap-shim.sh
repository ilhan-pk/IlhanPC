#!/bin/sh
# Stand-in for bubblewrap (bwrap) inside the IlhanPC system.
# Ubuntu 26.04 loads every picture/icon through "glycin", which starts its image decoder with
#   bwrap --unshare-all ... --seccomp FD /usr/libexec/glycin-loaders/2+/glycin-image-rs --dbus-fd FD
# A sandbox cannot be created inside proot (no user namespaces), so bwrap exits with status 1 and every program that shows an
# icon (the panel, the desktop) aborts. This script reads the bwrap command line, applies what is cheap (--chdir, --setenv,
# --unsetenv) and runs the program WITHOUT a sandbox. Open file descriptors (the D-Bus socket) stay open, so the decoder works as usual.
# Fine here: one user, a private container, pictures come from the user's own system.
# Real bwrap is still /usr/bin/bwrap; this file only shadows it through /usr/local/bin.

for a in "$@"; do
  case "$a" in --version) echo "bubblewrap 0.11.1 (IlhanPC shim: no sandbox)"; exit 0 ;; --help) echo "bwrap shim: runs the command without a sandbox"; exit 0 ;; esac
done

while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    --chdir) cd "$2" 2>/dev/null || cd /; shift 2 ;;
    --setenv)
      case "$3" in /tmp-home*) v=/tmp ;; /tmp-run*) v=/tmp/xdg ;; *) v=$3 ;; esac
      export "$2=$v"
      shift 3 ;;
    --unsetenv) unset "$2"; shift 2 ;;
    --info-fd|--json-status-fd)
      case "$2" in ''|*[!0-9]*) ;; *) eval "printf '{ \"child-pid\": %s }\\n' $$ >&$2" 2>/dev/null ;; esac
      shift 2 ;;
    # options without an argument
    --unshare-all|--unshare-user|--unshare-user-try|--unshare-ipc|--unshare-pid|--unshare-net|--unshare-uts|--unshare-cgroup|--unshare-cgroup-try|--share-net|--die-with-parent|--new-session|--clearenv|--as-pid-1|--disable-userns|--assert-userns-disabled|--level-prefix)
      shift ;;
    # options with one argument
    --argv0|--seccomp|--add-seccomp-fd|--sync-fd|--block-fd|--userns-block-fd|--userns|--userns2|--pidns|--uid|--gid|--hostname|--lock-file|--remount-ro|--proc|--dev|--tmpfs|--mqueue|--dir|--perms|--size|--cap-add|--cap-drop|--exec-label|--file-label|--tmp-overlay|--ro-overlay)
      shift 2 ;;
    # options with two arguments
    --bind|--bind-try|--dev-bind|--dev-bind-try|--ro-bind|--ro-bind-try|--bind-fd|--ro-bind-fd|--symlink|--file|--bind-data|--ro-bind-data|--overlay-src)
      shift 3 ;;
    --overlay) shift 4 ;;
    --args) echo "bwrap shim: --args is not supported" >&2; exit 1 ;;
    -*) echo "bwrap shim: unknown option $1" >&2; exit 1 ;;
    *) break ;;
  esac
done

[ $# -gt 0 ] || { echo "bwrap shim: no command" >&2; exit 1; }
exec "$@"
