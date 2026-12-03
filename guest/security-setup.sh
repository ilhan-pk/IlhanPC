#!/bin/sh
# Cyber security toolkit for learning, CTFs and testing systems you own or have written permission to test.
#
#   ilhanpc-security              menu
#   ilhanpc-security install      install the tools (needs internet, a few hundred MB)
#   ilhanpc-security list         which tools are installed
#   ilhanpc-security scan <host>  quick TCP port scan of one host (asks for confirmation first)
#
# Limits of this phone system: there is no root on the phone, so raw sockets and Wi-Fi monitor mode do not work.
# nmap must use TCP connect scans (-sT -Pn), tools such as aircrack-ng cannot capture Wi-Fi, tcpdump/tshark can usually
# not capture packets. Everything that works over normal connections (scans, web tests, DNS, hashes, files) works.
export DEBIAN_FRONTEND=noninteractive
export LANG=C.UTF-8
export LC_ALL=C.UTF-8

CORE="nmap netcat-openbsd socat whois dnsutils traceroute net-tools iproute2 iputils-ping curl openssh-client openssl"
OFFENSIVE="nikto sqlmap hydra john hashid sslscan smbclient snmp whatweb gobuster ffuf masscan proxychains4 python3-scapy"
FILES="binwalk libimage-exiftool-perl steghide foremost xxd file"
EXTRA_GUI="wireshark"

pause() { [ -t 0 ] || return 0; echo; printf "Press Enter to close. "; read -r _x; }
ask() { if [ "$2" = y ]; then printf "%s [Y/n] " "$1"; else printf "%s [y/N] " "$1"; fi; read -r a
  case "$a" in y|Y|yes|YES) return 0 ;; n|N|no|NO) return 1 ;; *) [ "$2" = y ] ;; esac; }

do_install() {
  if [ -f /etc/alpine-release ]; then echo "The toolkit is only set up for the Ubuntu system."; return 1; fi
  echo "=== Cyber security toolkit ==="
  echo "Needs internet, a few hundred MB. This can take several minutes."
  echo
  apt-get update >/dev/null 2>&1 || { echo "No internet connection. Connect and try again."; return 1; }
  ALL="$CORE $OFFENSIVE $FILES"
  # shellcheck disable=SC2086
  if ! apt-get install -y --no-install-recommends $ALL; then
    echo
    echo "One of the packages failed, trying them one by one ..."
    for pkg in $ALL; do
      printf "  %s ... " "$pkg"
      if apt-get install -y --no-install-recommends "$pkg" >/dev/null 2>&1; then echo ok; else echo "not available"; fi
    done
  fi
  if ask "Also install Wireshark (graphical packet analyser for .pcap files, large)?" n; then
    apt-get install -y --no-install-recommends $EXTRA_GUI tshark || echo "Wireshark could not be installed."
  fi
  apt-get clean 2>/dev/null
  echo
  do_list
  return 0
}

do_list() {
  echo "Installed tools:"
  for t in nmap ncat nc socat whois dig traceroute curl ssh openssl nikto sqlmap hydra john hashid sslscan smbclient whatweb gobuster ffuf masscan proxychains4 binwalk exiftool steghide foremost tshark wireshark; do
    if command -v "$t" >/dev/null 2>&1; then printf "  [x] %s\n" "$t"; else printf "  [ ] %s\n" "$t"; fi
  done
}

do_scan() {
  host=$1
  [ -n "$host" ] || { printf "Host or IP to scan: "; read -r host; }
  [ -n "$host" ] || return 1
  command -v nmap >/dev/null 2>&1 || { echo "nmap is not installed. Run: ilhanpc-security install"; return 1; }
  echo "Only scan systems you own or have written permission to test."
  ask "Do you have that permission for $host?" n || { echo "Cancelled."; return 1; }
  echo
  nmap -sT -Pn -T4 --top-ports 100 -sV --version-light "$host"
}

net_info() {
  echo "--- addresses"; ip -brief addr 2>/dev/null || ifconfig 2>/dev/null
  echo "--- default route"; ip route 2>/dev/null | head -n 3
  echo "--- DNS"; grep nameserver /etc/resolv.conf 2>/dev/null
}

case "${1:-menu}" in
  install) do_install; rc=$?; pause; exit $rc ;;
  list) do_list; exit 0 ;;
  scan) do_scan "$2"; rc=$?; pause; exit $rc ;;
esac

while :; do
  clear 2>/dev/null
  echo "=== Cyber toolkit ==="
  echo " 1) Install / update the tools"
  echo " 2) Installed tools"
  echo " 3) My network"
  echo " 4) Port scan one host (nmap, TCP connect)"
  echo " 5) Open a shell"
  echo " 0) Close"
  printf "> "
  read -r c || exit 0
  case "$c" in
    1) do_install; pause ;;
    2) do_list; pause ;;
    3) net_info; pause ;;
    4) do_scan ""; pause ;;
    5) exec "${SHELL:-/bin/bash}" ;;
    0|q) exit 0 ;;
  esac
done
