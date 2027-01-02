#!/usr/bin/env bash
# hamlib-announce name: the name Hamlib Streaming's rigctld is announced by on
# the network (Bonjour, _rigctld._tcp). rigctld announces itself (hamlib-run
# starts it with --announce=<name>), for as long as it runs.
#
# name prints one line, "<radio's name> (<host>)", and writes nothing; the card
#      is never opened. The radio is the saved one (/etc/link705/radio.json), as
#      radio-config check reads it; one saved without a name is called by its
#      model number. A % in the radio's name is dropped.
#      The host name is the one avahi answers to, found as mdns-name finds the
#      name it gives avahi: QFT8_BRIDGE_NAME of the bridge's settings file, or
#      the card's default (bridge-name-default); when that is not a host name,
#      /etc/hostname's first label (the kernel's host name when that file gives
#      none). The name is one DNS label, at most 63 bytes, so the radio's name
#      is cut to what is left beside the host's.
#      With no radio saved nothing is printed: exit 0. A saved radio that cannot
#      be read, or a host name that leaves fewer than 8 bytes for the radio's
#      name: exit 1, said.
#
# Exit 0 done (or nothing to do), 1 failed, 2 refused input.
# LINK705_ROOT and LINK705_LIB are for tests.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
radiofile="$LINK705_ROOT/etc/link705/radio.json"

say() { echo "hamlib-announce: $1" >&2; }
[ "$#" -eq 1 ] && [ "$1" = name ] || { say "usage: hamlib-announce name"; exit 2; }

# refuse <why>: no name can be made, and that is a failure.
refuse() {
  say "$1; Hamlib Streaming is not announced"
  exit 1
}

# The saved radio, read by radio-config as untrusted input. Exit 3: no file;
# 1: a file it does not accept, which is no radio saved either.
radio=$("$LINK705_LIB/radio-config" check "$radiofile"); rc=$?
case "$rc" in
  0) ;;
  1|3) exit 0 ;;   # no radio saved: no name
  *) refuse "the saved radio could not be read (radio-config: exit $rc)" ;;
esac

# A service's name is one DNS label: 63 bytes in all. Left for the radio's name:
# what " (<host>)" and 3 bytes for avahi's number after a name conflict (" #2")
# do not take.
# The host name is not /etc/hostname's when mdns-name has told avahi the
# bridge's name, so it is found here as deploy/mdns-name.sh finds it (change
# both): the settings file read as raw text, the last line counting, empty or
# missing the card's default. A name that is not a host name is never set, and
# avahi keeps the system's (/etc/hostname; when that file gives none, the
# kernel's). avahi itself is not asked.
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
if [ -z "$host" ]; then
  host=$(uname -n)
  host=${host%%.*}
fi
[ -n "$host" ] || refuse "the card's host name could not be read"
host_bytes=${#host}   # LC_ALL=C: bytes
room=$((63 - 3 - host_bytes - 3))
[ "$room" -ge 8 ] || refuse "the card's host name is too long for a service's name ($host_bytes bytes)"

# The name. Exit 4: no radio (no model or no baud rate).
line=$(python3 -I - "$radio" "$host" "$room" <<'EOF'
import json
import os
import sys

radio, host, room = map(os.fsencode, sys.argv[1:])
radio = json.loads(radio.decode("utf-8"))
if "rig_model" not in radio or "baud_rate" not in radio:
    sys.exit(4)


def cut(text, limit):
    """At most limit bytes of the text, ending with a whole character."""
    return text.encode("utf-8")[:limit].decode("utf-8", "ignore")


fallback = "Hamlib model %d" % radio["rig_model"]
rig = radio.get("rig_name") or fallback
# A % is dropped, and only the bytes left beside the host's name are kept.
name = cut(rig.replace("%", ""), int(room)).strip() or cut(fallback, int(room)).strip()
sys.stdout.buffer.write(name.encode("utf-8") + b" (" + host + b")\n")
EOF
); rc=$?
case "$rc" in
  0) printf '%s\n' "$line" ;;
  4) ;;
  *) refuse "the saved radio's name could not be made" ;;
esac
