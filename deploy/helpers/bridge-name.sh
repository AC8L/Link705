#!/usr/bin/env bash
# bridge-name set: the name the bridge goes by, QFT8_BRIDGE_NAME in its
# settings file. Run through sudo by the Main page.
# Exit 0 done, 1 failed, 2 refused input (nothing changed, nothing stopped).
#
# The new name is one line on standard input, never an argument (sudo logs
# its command lines). An empty line means the card's own name again
# (bridge-name-default): the key is written empty. A name is what a host
# name allows (the card's network address is to follow it): 1 to 32
# characters, letters, digits and - only, the first and the last a letter or
# a digit; so no spaces either, which systemd and the helpers would read
# differently in a settings line. More than one line, or bytes that are not
# ASCII, are refused the same way. A name already in the file that does not
# fit is left as it is until a new one is set.
#
# It changes its key as sound's tx-level does its own, and in addition takes
# qFT8's lock first and then the radio lock, both without waiting, as
# qft8-fetch and factory-reset take them (so it is refused while qFT8 is
# being installed or removed, or another action runs); the card opened, the file written
# atomically with its owner and 0644, every other line byte for byte as it
# was, the key's line replaced where it stands (added at the end, after a
# line break if the file has none, when there is none); the card closed; then
# a running bridge is restarted through its unit, whose stop step returns the
# radio to receive, and one that is off stays off; so is a running Varanny,
# whose modem goes by the card's name ("<name> HF"). Before that, mdns-name
# tells avahi the new name, so the card answers at <name>.local (a failure
# is said and changes nothing else), and tailscale set-name gives Tailscale
# the same name as its device name (it says its own failures, and they are
# ignored here too). Prints "changed", or
# "unchanged" (nothing written, nothing restarted) when the file holds that
# name already. Never touches a serial port or the password, and prints no
# other key's value.
set -u
# Bytes, not letters of some locale, so the rules below mean what they say.
export LC_ALL=C
unset CDPATH
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
envfile="$LINK705_ROOT/etc/link705/qft8-bridge.env"

rule() { echo "bridge-name: a name is 1 to 32 letters, digits or - and starts and ends with a letter or a digit" >&2; exit 2; }
[ $# -eq 1 ] && [ "$1" = set ] || { echo "usage: bridge-name set (the name on standard input)" >&2; exit 2; }

# Standard input, at most 64 bytes read; a NUL byte becomes a byte the rule
# refuses (a shell variable cannot hold one), and the x keeps a final line
# break that $( ) would drop.
input=$(head -c 64 | tr '\000' '\001'; echo x)
input=${input%x}
[ -n "$input" ] || { echo "bridge-name: no name on standard input" >&2; exit 2; }
name=${input%$'\n'}
case "$name" in *$'\n'*) rule ;; esac
[ -z "$name" ] || [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,30}[A-Za-z0-9])?$ ]] || rule

. "$LINK705_LIB/card-lib.sh"

busy() { echo "bridge-name: another action is in progress; try again in a moment" >&2; exit 1; }
# qFT8's lock first (as qft8-fetch and factory-reset take it, on descriptor
# 7), then the radio lock (the settings file is also written by radio-save and
# tx-level under it); both held until this script ends.
mkdir -p "$LINK705_RUN" || { echo "bridge-name: cannot make $LINK705_RUN" >&2; exit 1; }
exec 7>>"$LINK705_RUN/qft8-fetch.lock" || { echo "bridge-name: cannot open qFT8's lock file" >&2; exit 1; }
flock -n 7 || busy
radio_lock; case $? in
  0) ;;
  1) busy ;;
  *) echo "bridge-name: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

[ -f "$envfile" ] || { echo "bridge-name: $envfile is missing" >&2; exit 1; }

# The file as it is to be, followed by an x (so that $( ) keeps a final line
# break); exit 3 when nothing is to change: every line of the key holds the
# name already, or the name is empty and there is no line of the key (both
# mean the card's own name).
new=$(BRIDGE_NAME="$name" python3 -I -c '
import os, sys
path, key, value = sys.argv[1], b"QFT8_BRIDGE_NAME", os.environb[b"BRIDGE_NAME"]
data = open(path, "rb").read()
if b"\0" in data:
    sys.exit("bridge-name: %s holds a NUL byte" % path)
lines = data.split(b"\n")
found = changed = False
for i, line in enumerate(lines):
    k, sep, v = line.partition(b"=")
    if sep and k == key:
        found = True
        if v != value:
            lines[i] = key + b"=" + value
            changed = True
if not found and value:
    if lines[-1] == b"":
        lines.pop()
    lines += [key + b"=" + value, b""]
    changed = True
if not changed:
    sys.exit(3)
sys.stdout.buffer.write(b"\n".join(lines) + b"x")
' "$envfile"); r=$?
case $r in
  0) new=${new%x} ;;
  3) echo unchanged; exit 0 ;;
  *) echo "bridge-name: could not read $envfile" >&2; exit 1 ;;
esac

# owner_of <file>: uid:gid of a file (GNU stat, or BSD stat on a Mac).
owner_of() { stat -c '%u:%g' "$1" 2>/dev/null || stat -f '%u:%g' "$1"; }

# The traps come first: a signal during the open must still end in card_close.
trap card_close EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
rc=0
if card_open && owner=$(owner_of "$envfile") && printf '%s' "$new" | write_atomic "$envfile" 0644 "$owner"; then :; else
  echo "bridge-name: the name could not be saved" >&2
  rc=1
fi
card_close || { echo "bridge-name: the card could not be made read-only again" >&2; rc=1; }
[ "$rc" -eq 0 ] || exit 1
# The card answers at the new name (mdns-name tells avahi; nothing is
# written), also when the bridge is off. A failure is said and changes
# nothing else: the unit link705-mdns-name sets it again at the next start.
# --quick: its short waits, since a page waits 60 s for this helper, which
# holds qFT8's lock and the radio lock meanwhile.
"$LINK705_LIB/mdns-name" --quick </dev/null >/dev/null 7>&- 8>&- ||
  echo "bridge-name: the name is saved, but the card's address could not be changed now; it follows at the next start" >&2
# Tailscale's device name follows the bridge's name (set-name says and ignores
# its own failures, and so does this: the name is saved either way). Run on
# every new name, also when Tailscale is off. Without Tailscale's program it
# only says so; with the program but no tailscaled running (switched off, or
# the card its own network) it runs tailscale set --hostname, which fails at
# once (at most 10 seconds), and says on standard error that the name is set
# at Tailscale's next start; its exit is 0 either way.
"$LINK705_LIB/tailscale" set-name </dev/null 7>&- 8>&- || true
# Once the card is closed: the bridge, if it runs, starts again under the new
# name. try-restart leaves a stopped bridge stopped.
systemctl try-restart qft8-bridge || { echo "bridge-name: the name is saved, but the bridge could not be restarted" >&2; exit 1; }
# Varanny's modem is "<the card's name> HF": a running Varanny starts again
# to advertise the new name. A stopped one stays stopped.
systemctl try-restart link705-varanny || { echo "bridge-name: the name is saved, but Varanny could not be restarted" >&2; exit 1; }
echo changed
exit 0
