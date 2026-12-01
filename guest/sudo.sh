#!/bin/sh
# sudo for IlhanPC.
# Everything in this system already runs as root inside proot (no setuid programs, no other users),
# so this only has to accept the usual sudo options and run the command. No password is ever asked.
# It is installed as /usr/local/bin/sudo and is rewritten on every start.

usage() {
  cat <<'USAGE'
usage: sudo [-EHnSbkKv] [-D dir] [-u root] [VAR=value ...] command [args ...]
       sudo [-EHn] -i | -s [command [args ...]]
       sudo -l | -e file ...

IlhanPC note: you are already root here, so sudo just runs the command (no password needed).
USAGE
}

DIR=
LOGIN=0
SHELLMODE=0
EDIT=0
LIST=0
BG=0
READPW=0
NOOP=0
TARGET=root

# Short options that take a value: u g p C D r t T U h R. Everything else is a plain flag.
while [ $# -gt 0 ]; do
  case "$1" in
    --) shift; break ;;
    --help) usage; exit 0 ;;
    --version) echo "sudo (IlhanPC compatibility wrapper; this system already runs as root)"; exit 0 ;;
    --login) LOGIN=1 ;;
    --shell) SHELLMODE=1 ;;
    --edit) EDIT=1 ;;
    --list) LIST=1 ;;
    --background) BG=1 ;;
    --stdin) READPW=1 ;;
    --user=*) TARGET=${1#--user=} ;;
    --user) shift; TARGET=$1 ;;
    --chdir=*) DIR=${1#--chdir=} ;;
    --group=*|--prompt=*|--close-from=*|--role=*|--type=*|--other-user=*|--host=*|--chroot=*|--command-timeout=*) ;;
    --reset-timestamp|--remove-timestamp|--validate) NOOP=1 ;;
    --preserve-env|--preserve-env=*|--set-home|--non-interactive|--askpass|--bell|--preserve-groups|--login-class=*) ;;
    --*) echo "sudo: unrecognized option '$1'" >&2; usage >&2; exit 1 ;;
    -?*)
      rest=${1#-}
      while [ -n "$rest" ]; do
        c=${rest%"${rest#?}"}
        rest=${rest#?}
        case "$c" in
          h) usage; exit 0 ;;
          u|g|p|C|D|r|t|T|U|R)
            if [ -n "$rest" ]; then val=$rest; rest=; else shift; val=$1; fi
            case "$c" in
              u) TARGET=$val ;;
              D) DIR=$val ;;
            esac ;;
          i) LOGIN=1 ;;
          s) SHELLMODE=1 ;;
          e) EDIT=1 ;;
          l) LIST=1 ;;
          b) BG=1 ;;
          S) READPW=1 ;;
          k|K|v) NOOP=1 ;;
          E|H|n|A|B|P) ;;
          V) echo "sudo (IlhanPC compatibility wrapper; this system already runs as root)"; exit 0 ;;
          *) echo "sudo: invalid option -- '$c'" >&2; usage >&2; exit 1 ;;
        esac
      done ;;
    *) break ;;
  esac
  shift
done

# Only root is available (proot cannot switch to other users).
case "$TARGET" in
  root|0|"#0") ;;
  *) echo "sudo: running as '$TARGET' is not supported in IlhanPC, everything runs as root. Use: sudo <command>" >&2; exit 1 ;;
esac

# -S reads the password from stdin: swallow that one line so it does not reach the command.
if [ "$READPW" = 1 ] && [ ! -t 0 ]; then read -r _pw || true; fi

if [ "$LIST" = 1 ]; then
  h=$(hostname 2>/dev/null || echo ilhanpc)
  echo "Matching Defaults entries for root on $h:"
  echo "    !authenticate"
  echo
  echo "User root may run the following commands on $h:"
  echo "    (ALL : ALL) NOPASSWD: ALL"
  exit 0
fi

# -v, -k and -K (password cache) have nothing to do here: succeed quietly.
if [ $# -eq 0 ] && [ "$NOOP" = 1 ] && [ "$LOGIN" = 0 ] && [ "$SHELLMODE" = 0 ]; then exit 0; fi
if [ $# -eq 0 ] && [ "$LOGIN" = 0 ] && [ "$SHELLMODE" = 0 ] && [ "$EDIT" = 0 ]; then
  usage >&2
  exit 1
fi

# Environment that scripts sometimes look at.
export SUDO_USER=root SUDO_UID=0 SUDO_GID=0
[ $# -gt 0 ] && export SUDO_COMMAND="$*"

[ -n "$DIR" ] && { cd "$DIR" || exit 1; }

# VAR=value before the command.
while [ $# -gt 0 ]; do
  case "$1" in
    [A-Za-z_]*=*) export "$1"; shift ;;
    *) break ;;
  esac
done

if [ "$EDIT" = 1 ] || { [ "${0##*/}" = sudoedit ] && [ $# -gt 0 ]; }; then
  ED=${SUDO_EDITOR:-${VISUAL:-${EDITOR:-}}}
  if [ -z "$ED" ]; then
    for e in nano vi; do command -v "$e" >/dev/null 2>&1 && { ED=$e; break; }; done
  fi
  [ -n "$ED" ] || { echo "sudo: no editor found (install nano)" >&2; exit 1; }
  exec $ED "$@"
fi

SH=${SHELL:-/bin/sh}
[ -x "$SH" ] || SH=/bin/sh
if [ "$LOGIN" = 1 ] || [ "$SHELLMODE" = 1 ]; then
  if [ "$LOGIN" = 1 ]; then
    HOME=/root; export HOME
    cd /root || true
    if [ $# -eq 0 ]; then exec "$SH" -l; fi
    if [ $# -eq 1 ]; then exec "$SH" -lc "$1"; fi
    exec "$SH" -lc 'exec "$@"' sh "$@"
  fi
  if [ $# -eq 0 ]; then exec "$SH"; fi
  if [ $# -eq 1 ]; then exec "$SH" -c "$1"; fi
  exec "$SH" -c 'exec "$@"' sh "$@"
fi

command -v "$1" >/dev/null 2>&1 || { echo "sudo: $1: command not found" >&2; exit 1; }
if [ "$BG" = 1 ]; then
  "$@" &
  exit 0
fi
exec "$@"
