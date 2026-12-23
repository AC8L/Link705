#!/usr/bin/env bash
# tci-announce on|off: announce the TCI server on the network by Bonjour
# (mDNS / DNS-SD, service type _tci._tcp), or stop announcing it, so that a
# TCI program that browses for servers finds the card without its address
# being typed. Run by set-mode (on for tci, off for every other mode) and by
# the installer (a card that updates with TCI switched on).
#
# on   writes /etc/avahi/services/link705-tci.service: the shipped
#      /usr/local/share/link705/avahi-tci.service with its port line changed
#      to TCI_PORT of /etc/link705/tci.env (40001 when the file has none).
#      avahi-daemon watches that directory and announces the service at once,
#      under the card's own name. A file that already says the same is left.
#      With TCI_BIND a loopback address (127.x, ::1, localhost) no other
#      computer can reach the server, so nothing is announced and a file left
#      from before is removed.
# off  removes the file. Nothing there: nothing done.
#
# The file is there while TCI is the card's mode, also while the server waits
# for a radio. After a change of TCI_PORT by hand, switch TCI off and on (as
# for the server itself): the switch writes the file again.
# Exit 0 done (or nothing to do), 1 failed, 2 refused input.
# LINK705_ROOT, LINK705_LIB and LINK705_SHARE are for tests and the installer.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_SHARE:=/usr/local/share/link705}"
envfile="$LINK705_ROOT/etc/link705/tci.env"
dest="$LINK705_ROOT/etc/avahi/services/link705-tci.service"
template="$LINK705_SHARE/avahi-tci.service"

say() { echo "tci-announce: $1" >&2; }
[ $# -eq 1 ] || { say "usage: tci-announce on|off"; exit 2; }
case "$1" in on|off) ;; *) say "usage: tci-announce on|off"; exit 2 ;; esac

. "$LINK705_LIB/card-lib.sh"

# setting <KEY>: the value of the last KEY= line of tci.env, as systemd reads
# it for the unit: the spaces around it and one pair of quotes dropped. Empty
# when the file or the line is missing.
setting() {
  local v
  v=$(sed -n "s/^[[:space:]]*$1=//p" "$envfile" 2>/dev/null | tail -n 1)
  v=${v#"${v%%[![:space:]]*}"}; v=${v%"${v##*[![:space:]]}"}
  case "$v" in
    \"*\") v=${v#\"}; v=${v%\"} ;;
    \'*\') v=${v#\'}; v=${v%\'} ;;
  esac
  printf '%s' "$v"
}

# open_card / shut_card: the card writable for one write, closed again on
# every way out. Inside an open of the caller's own (LINK705_CARD_HELD=1)
# neither does anything.
open_card() {
  trap 'card_close' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  card_open || { say "the card could not be made writable"; trap - EXIT; return 1; }
}
shut_card() {
  trap - EXIT
  card_close || { say "the card could not be made read-only again (a reboot puts that right)"; return 1; }
}

# remove: the announcement taken away; 0 when it is gone afterwards.
remove() {
  local r=0
  [ -e "$dest" ] || [ -L "$dest" ] || return 0
  open_card || return 1
  rm -f "$dest"
  { [ ! -e "$dest" ] && [ ! -L "$dest" ]; } || { say "could not remove $dest"; r=1; }
  shut_card || r=1
  return "$r"
}

if [ "$1" = off ]; then
  remove; exit $?
fi

case "$(setting TCI_BIND)" in
  127.*|::1|localhost)
    remove || exit 1
    echo "tci-announce: TCI_BIND keeps the TCI server to this card; it is not announced on the network"
    exit 0 ;;
esac

port=$(setting TCI_PORT)
[ -n "$port" ] || port=40001
case "$port" in
  *[!0-9]*) port='' ;;
  *) if [ "${#port}" -gt 5 ]; then port=''; else port=$((10#$port)); [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || port=''; fi ;;
esac
if [ -z "$port" ]; then
  # The server refuses to start with this port, so there is nothing to find.
  remove
  say "TCI_PORT in $envfile is not a port from 1 to 65535; the TCI server is not announced"
  exit 1
fi

[ -r "$template" ] || { say "$template is missing"; exit 1; }
content=$(sed "s|<port>[0-9]*</port>|<port>$port</port>|" "$template") || { say "could not read $template"; exit 1; }
case "$content" in
  *"<port>$port</port>"*) ;;
  *) say "$template has no <port> line to put the port in"; exit 1 ;;
esac

# Nothing to write: the card is not opened, and avahi is not made to announce again.
if [ -f "$dest" ] && [ ! -L "$dest" ] && [ "$(cat "$dest" 2>/dev/null)" = "$content" ]; then
  exit 0
fi

r=0
open_card || exit 1
{ mkdir -p "$(dirname "$dest")" && printf '%s\n' "$content" | write_atomic "$dest" 0644; } || { say "could not write $dest"; r=1; }
shut_card || r=1
exit "$r"
