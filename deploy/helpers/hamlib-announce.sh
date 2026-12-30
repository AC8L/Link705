#!/usr/bin/env bash
# hamlib-announce on|off: announce Hamlib Streaming's rigctld on the network by
# Bonjour (mDNS / DNS-SD, service type _rigctld._tcp), or stop announcing it,
# so that a program that browses for it finds the card and learns which radio
# is there.
#
# on   writes /etc/avahi/services/link705-hamlib.service: the shipped
#      /usr/local/share/link705/avahi-hamlib.service with
#        the name "<radio's name> (%h)", %h being the card's own name,
#        the port HAMLIB_PORT of /etc/link705/hamlib.env (4532 when the file
#        has none),
#        the TXT records txtvers=1, protocol=hamlib,<major.minor> (as
#        hamlib-stream/rigctld --version says), model=<the radio's Hamlib
#        number> and rig=<the radio's name>.
#      The radio is the saved one (/etc/link705/radio.json), as radio-config
#      check reads it. avahi-daemon watches that directory and announces the
#      service at once. A file that already says the same is left.
#      The host name is the one avahi answers to (%h), found as mdns-name
#      finds the name it gives avahi: QFT8_BRIDGE_NAME of the bridge's settings
#      file, or the card's default (bridge-name-default); when that is not a
#      host name, /etc/hostname. A service's name is at most 63 bytes, so the
#      radio's name is cut to what is left beside the host's.
#      Nothing is announced, and a file left from before is removed, with no
#      radio saved or with HAMLIB_BIND a loopback address (127.x, ::1,
#      localhost): exit 0. Also with a HAMLIB_PORT or HAMLIB_BIND that
#      hamlib-precheck refuses, a version that cannot be read, or a host name
#      that leaves fewer than 8 bytes for the radio's name: exit 1.
# off  removes the file. Nothing there: nothing done.
#
# After a change of HAMLIB_PORT by hand, switch Hamlib Streaming off and on (as
# for the server itself): the switch writes the file again.
# Exit 0 done (or nothing to do), 1 failed, 2 refused input.
# LINK705_ROOT, LINK705_LIB and LINK705_SHARE are for tests and the installer.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_SHARE:=/usr/local/share/link705}"
envfile="$LINK705_ROOT/etc/link705/hamlib.env"
radiofile="$LINK705_ROOT/etc/link705/radio.json"
dest="$LINK705_ROOT/etc/avahi/services/link705-hamlib.service"
template="$LINK705_SHARE/avahi-hamlib.service"
rigctld="$LINK705_LIB/hamlib-stream/rigctld"

say() { echo "hamlib-announce: $1" >&2; }
[ $# -eq 1 ] || { say "usage: hamlib-announce on|off"; exit 2; }
case "$1" in on|off) ;; *) say "usage: hamlib-announce on|off"; exit 2 ;; esac

. "$LINK705_LIB/card-lib.sh"

# setting <KEY>: the value of the last KEY= line of hamlib.env, as systemd reads
# it for the unit: the spaces around it and one pair of quotes dropped. Empty
# when the file or the line is missing. hamlib-precheck.sh holds the same port
# and bind rules (as below): change both.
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

# quiet <why>: nothing to announce, which is no failure.
quiet() {
  remove || exit 1
  echo "hamlib-announce: $1; it is not announced on the network"
  exit 0
}
# refuse <why>: nothing can be announced, and that is a failure.
refuse() {
  remove
  say "$1; Hamlib Streaming is not announced"
  exit 1
}

if [ "$1" = off ]; then
  remove; exit $?
fi

# The bind and port rules are also in hamlib-precheck.sh.
bind=$(setting HAMLIB_BIND)
case "$bind" in
  127.*|::1|localhost) quiet "HAMLIB_BIND keeps rigctld to this card" ;;
esac
octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
if [[ -n "$bind" ]] && ! [[ "$bind" =~ ^$octet\.$octet\.$octet\.$octet$ ]]; then
  refuse "HAMLIB_BIND in $envfile is not an IPv4 address"
fi

port=$(setting HAMLIB_PORT)
port=${port:-4532}
if [[ "$port" =~ ^[0-9]{1,5}$ ]] && (( 10#$port >= 1 && 10#$port <= 65535 )); then
  port=$((10#$port))
else
  refuse "HAMLIB_PORT in $envfile is not a port from 1 to 65535"
fi

# The saved radio, read by radio-config as untrusted input. Exit 3: no file;
# 1: a file it does not accept, which is no radio saved either.
radio=$("$LINK705_LIB/radio-config" check "$radiofile"); rc=$?
case "$rc" in
  0) ;;
  1|3) quiet "no radio is saved" ;;
  *) refuse "the saved radio could not be read (radio-config: exit $rc)" ;;
esac

[ -r "$template" ] || { say "$template is missing"; exit 1; }

version=''
if said=$(timeout -k 1 5 "$rigctld" --version 2>/dev/null) && [[ "$said" =~ Hamlib\ ([0-9]{1,4}\.[0-9]{1,4}) ]]; then
  version=${BASH_REMATCH[1]}
fi
[ -n "$version" ] || refuse "the version of $rigctld could not be read"

# avahi puts the card's host name where %h stands, and a service's name is one
# DNS label: 63 bytes in all. Left for the radio's name: what " (<host>)" and 3
# bytes for avahi's number after a name conflict (" #2") do not take.
# The host name is not /etc/hostname's when mdns-name has told avahi the
# bridge's name, so it is found here as deploy/mdns-name.sh finds it (change
# both): the settings file read as raw text, the last line counting, empty or
# missing the card's default. A name that is not a host name is never set, and
# avahi keeps the system's (/etc/hostname). With neither to be read: 32 bytes,
# the longest a bridge's name can be. avahi itself is not asked.
host=$(sed -n 's/^QFT8_BRIDGE_NAME=//p' "$LINK705_ROOT/etc/link705/qft8-bridge.env" 2>/dev/null | tail -n 1)
[ -n "$host" ] || host=$("$LINK705_LIB/bridge-name-default" 2>/dev/null) || host=''
if ! [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,30}[A-Za-z0-9])?$ ]]; then
  host=''
  hostfile="$LINK705_ROOT/etc/hostname"
  if [ -f "$hostfile" ] && [ -r "$hostfile" ]; then
    IFS= read -r host < "$hostfile"
    host=${host%%.*}
    host=${host//[[:space:]]/}
  fi
fi
host_bytes=${#host}   # LC_ALL=C: bytes
[ "$host_bytes" -gt 0 ] || host_bytes=32
room=$((63 - 3 - host_bytes - 3))
[ "$room" -ge 8 ] || refuse "the card's host name is too long for a service's name ($host_bytes bytes)"

# The template filled in, in one pass, so nothing in a radio's name is filled in
# again. Exit 4: no radio (no model or no baud rate); 1: not the template.
content=$(python3 -I - "$template" "$radio" "$port" "$version" "$room" <<'EOF'
import json
import os
import re
import sys
from xml.sax.saxutils import escape

template, radio, port, version, room = sys.argv[1:]
radio = json.loads(os.fsencode(radio).decode("utf-8"))
if "rig_model" not in radio or "baud_rate" not in radio:
    sys.exit(4)


def cut(text, limit):
    """At most limit bytes of the text, ending with a whole character."""
    return text.encode("utf-8")[:limit].decode("utf-8", "ignore")


def xml(text):
    return escape(text, {'"': "&quot;", "'": "&apos;"})


model = radio["rig_model"]
fallback = "Hamlib model %d" % model
rig = radio.get("rig_name") or fallback
# avahi reads %h in the name as the host's: the radio's name brings no % of its
# own, and only the bytes left beside the host's name. A TXT record is at most
# 255 bytes, "rig=" included.
name = cut(rig.replace("%", ""), int(room)).strip() or cut(fallback, int(room)).strip()
values = {"NAME": xml(name), "MODEL": str(model), "RIG": xml(cut(rig, 251)), "VERSION": version}

with open(template, encoding="utf-8") as f:
    text = f.read()
if sorted(re.findall(r"@([A-Z]+)@", text)) != sorted(values) or len(re.findall(r"<port>[0-9]+</port>", text)) != 1:
    sys.exit(1)
text = re.sub(r"<port>[0-9]+</port>", "<port>%s</port>" % port, text)
text = re.sub(r"@([A-Z]+)@", lambda m: values[m.group(1)], text)
sys.stdout.buffer.write(text.encode("utf-8"))
EOF
); rc=$?
case "$rc" in
  0) ;;
  4) quiet "no radio is saved" ;;
  *) say "$template is not the file the announcement can be made from"; exit 1 ;;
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
