#!/usr/bin/env bash
# Tests for deploy/helpers/tcibridge-ports.sh: the folder of serial ports
# TCIBridge's page lists on the card.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

byid="$tmp/dev/serial/by-id"; ports="$tmp/run/ports"
mkdir -p "$tmp/dev"
run() { TCIBRIDGE_BY_ID="$byid" TCIBRIDGE_HAT_A="$tmp/dev/ttySC0" TCIBRIDGE_HAT_B="$tmp/dev/ttySC1" \
  bash "$repo/deploy/helpers/tcibridge-ports.sh" "$@" 2>"$tmp/err"; }
listing() { (cd "$ports" && for n in *; do [ -L "$n" ] && printf '%s -> %s|' "$n" "$(readlink "$n")"; done); }

run "$ports" || fail "no ports at all: exit $?: $(cat "$tmp/err")"
[ -d "$ports" ] && [ -z "$(ls -A "$ports")" ] || fail "no ports at all: the folder is not there and empty"
ok "with no port on the card the folder is made and empty"

: > "$tmp/dev/ttySC0"; : > "$tmp/dev/ttySC1"
run "$ports" || fail "hat: exit $?"
[ "$(listing)" = "Digirig_Zero-Radio_A -> $tmp/dev/ttySC0|Digirig_Zero-Radio_B -> $tmp/dev/ttySC1|" ] || fail "hat: $(listing)"
ok "the hat's two ports are listed as Digirig_Zero-Radio_A and Digirig_Zero-Radio_B"

mkdir -p "$byid"; : > "$tmp/dev/ttyUSB0"
ln -s ../../ttyUSB0 "$byid/usb-QRP_Labs_QMX_Transceiver-if00"
ln -s ../../ttyUSB1 "$byid/usb-Silicon_Labs_CP2102N_709d-if00-port0"
run "$ports" || fail "usb: exit $?"
want="Digirig_Zero-Radio_A -> $tmp/dev/ttySC0|Digirig_Zero-Radio_B -> $tmp/dev/ttySC1|usb-QRP_Labs_QMX_Transceiver-if00 -> $byid/usb-QRP_Labs_QMX_Transceiver-if00|usb-Silicon_Labs_CP2102N_709d-if00-port0 -> $byid/usb-Silicon_Labs_CP2102N_709d-if00-port0|"
[ "$(listing)" = "$want" ] || fail "usb: $(listing)"
ok "every USB serial port is listed under its own name and points at its stable name"

# A link that is right is not made again (its inode stays).
before=$(ls -i "$ports/Digirig_Zero-Radio_B" | awk '{print $1}')
run "$ports" || fail "again: exit $?"
[ "$(ls -i "$ports/Digirig_Zero-Radio_B" | awk '{print $1}')" = "$before" ] || fail "again: a link that was right was made anew"
[ "$(listing)" = "$want" ] || fail "again: $(listing)"
ok "a second run changes nothing"

rm "$byid/usb-QRP_Labs_QMX_Transceiver-if00"
ln -sfn /somewhere/else "$ports/usb-Silicon_Labs_CP2102N_709d-if00-port0"
: > "$ports/stray-file"; mkdir "$ports/stray-dir"; ln -s /etc/passwd "$ports/stray-link"
run "$ports" || fail "changed: exit $?"
[ "$(listing)" = "Digirig_Zero-Radio_A -> $tmp/dev/ttySC0|Digirig_Zero-Radio_B -> $tmp/dev/ttySC1|usb-Silicon_Labs_CP2102N_709d-if00-port0 -> $byid/usb-Silicon_Labs_CP2102N_709d-if00-port0|" ] || fail "changed: $(listing)"
[ "$(ls -A "$ports" | wc -l | tr -d ' ')" = 3 ] || fail "changed: strays are left: $(ls -A "$ports" | tr '\n' ' ')"
ok "a port that went is taken away, a wrong link put right, and anything else in the folder removed"

rm "$tmp/dev/ttySC0"
run "$ports" || fail "half a hat: exit $?"
case "$(listing)" in *Digirig_Zero*) fail "half a hat: $(listing)" ;; esac
ok "without both of the hat's ports neither is listed"

rm -rf "$byid"; : > "$tmp/dev/ttySC0"
ln -s x "$ports/usb-gone"
run "$ports" || fail "no by-id folder: exit $?"
[ "$(listing)" = "Digirig_Zero-Radio_A -> $tmp/dev/ttySC0|Digirig_Zero-Radio_B -> $tmp/dev/ttySC1|" ] || fail "no by-id folder: $(listing)"
ok "with no USB serial port at all (no by-id folder) only the hat's are listed"

run; [ $? -eq 2 ] || fail "no argument: not exit 2"
run a b; [ $? -eq 2 ] || fail "two arguments: not exit 2"
run ""; [ $? -eq 2 ] || fail "an empty argument: not exit 2"
: > "$tmp/file"
run "$tmp/file/ports"; [ $? -eq 1 ] || fail "a folder that cannot be made: not exit 1"
ok "wrong use is exit 2, a folder that cannot be made exit 1"
echo "all tcibridge-ports tests passed"
