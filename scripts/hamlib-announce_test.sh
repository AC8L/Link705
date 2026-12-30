#!/usr/bin/env bash
# Tests for deploy/helpers/hamlib-announce.sh: Hamlib Streaming's announcement
# on the network (Bonjour, _rigctld._tcp), written for the saved radio, the port
# of hamlib.env and the second Hamlib's version, and removed again, the card
# opened only for a write.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp=
trap '[ -z "$tmp" ] || rm -rf "${tmp:?}"' EXIT
# radio-config follows no link, and macOS's temporary folder is behind one.
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"

mkdir -p "$tmp/bin" "$tmp/lib/hamlib-stream" "$tmp/share" "$tmp/root/etc/link705"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/helpers/radio-config.py" "$tmp/lib/radio-config"
chmod 0755 "$tmp/lib/radio-config"
cp "$repo/deploy/avahi-hamlib.service" "$tmp/share/avahi-hamlib.service"
fake() { printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; chmod 0755 "$tmp/bin/$1"; }
fake sync
fake flock
fake mount 'case "$*" in *remount,rw*) [ -e '"$tmp"'/rw-fails ] && exit 1; echo rw > '"$tmp"'/opts ;; *remount,ro*) echo ro > '"$tmp"'/opts ;; esac'
fake findmnt "cat $tmp/opts"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" LINK705_SHARE="$tmp/share"
unset LINK705_CARD_HELD
env="$tmp/root/etc/link705/hamlib.env"
radio="$tmp/root/etc/link705/radio.json"
dest="$tmp/root/etc/avahi/services/link705-hamlib.service"
rigctld="$tmp/lib/hamlib-stream/rigctld"
# version TEXT: what the second Hamlib's rigctld --version prints.
version() { printf '#!/bin/sh\n[ "$*" = --version ] || exit 9\necho "%s"\n' "$1" > "$rigctld"; chmod 0755 "$rigctld"; }
# saved NAME [MODEL]: the saved radio; NAME as it stands inside a JSON string.
saved() { printf '{"rig_model": %s, "rig_name": "%s", "serial_port": "/dev/ttySC1", "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}\n' "${2:-2060}" "$1" > "$radio"; }
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/rw-fails" "${tmp:?}/root/etc/avahi" "${tmp:?}/root/etc/hostname" "${tmp:?}/root/etc/link705/qft8-bridge.env"; : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"
  cp "$repo/deploy/hamlib.env.example" "$env"
  cp "$repo/deploy/bridge-name-default.sh" "$tmp/lib/bridge-name-default"; chmod 0755 "$tmp/lib/bridge-name-default"
  saved 'Lab599 TX-500MP'
  version 'rigctld Hamlib 5.0.0~git Sun Dec 27 2026 SHA=abc 64-bit'
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$repo/deploy/helpers/hamlib-announce.sh" "$@" >"$tmp/out" 2>"$tmp/err"; }
opened() { grep -c -x 'mount -o remount,rw /' "$tmp/calls"; }
# txt TAG: the text of each such element of the file, read by an XML parser.
txt() { python3 -c 'import xml.dom.minidom,sys
for e in xml.dom.minidom.parse(sys.argv[1]).getElementsByTagName(sys.argv[2]): print(e.firstChild.data if e.firstChild else "")' "$dest" "$1"; }
well() { python3 -c 'import xml.dom.minidom,sys; xml.dom.minidom.parse(sys.argv[1])' "$dest"; }

f="$repo/deploy/avahi-hamlib.service"
[ "$(grep -c '<port>' "$f")" = 1 ] && grep -q -x '    <port>4532</port>' "$f" || fail "shipped file: one <port>4532</port> line"
[ "$(grep -c '<service>' "$f")" = 1 ] || fail "shipped file: more than one service"
grep -q -x '    <type>_rigctld._tcp</type>' "$f" || fail "shipped file: the type"
ok "the shipped file is one service, _rigctld._tcp on port 4532"

reset
run on || fail "on: exit $?: $(cat "$tmp/err")"
[ -f "$dest" ] || fail "on: no file"
grep -q -x '  <name replace-wildcards="yes">Lab599 TX-500MP (%h)</name>' "$dest" || fail "on: the name: $(cat "$dest")"
[ "$(txt type)" = _rigctld._tcp ] && [ "$(txt port)" = 4532 ] || fail "on: type $(txt type), port $(txt port)"
[ "$(txt txt-record)" = "$(printf 'txtvers=1\nprotocol=hamlib,5.0\nmodel=2060\nrig=Lab599 TX-500MP')" ] || fail "on: TXT: $(txt txt-record)"
[ "$(grep -c '<txt-record>' "$dest")" = 4 ] || fail "on: not four txt-record lines"
grep -q '@' "$dest" && fail "on: a placeholder is left"
[ "$(stat -c %a "$dest" 2>/dev/null || stat -f %Lp "$dest")" = 644 ] || fail "on: mode"
[ "$(opened)" = 1 ] && [ "$(cat "$tmp/opts")" = ro ] || fail "on: card: $(calls)"
ls "$tmp/root/etc/avahi/services" | grep -q -v -x 'link705-hamlib.service' && fail "on: something else was left: $(ls "$tmp/root/etc/avahi/services")"
ok "on writes /etc/avahi/services/link705-hamlib.service (0644) with the radio's name, port 4532 and the four TXT records, through one open of the card"

: > "$tmp/calls"
run on || fail "on again: exit $?"
[ ! -s "$tmp/calls" ] || fail "on again: something was called: $(calls)"
ok "on with the same file already there opens nothing and writes nothing"

for c in 'HAMLIB_PORT=5000|5000' 'HAMLIB_PORT="5001"|5001' "HAMLIB_PORT= '5002' |5002" 'HAMLIB_PORT=|4532' 'HAMLIB_PORT=05003|5003'; do
  reset; printf '%s\n' "${c%%|*}" >> "$env"
  run on || fail "port ${c%%|*}: exit $?: $(cat "$tmp/err")"
  [ "$(txt port)" = "${c##*|}" ] || fail "port ${c%%|*}: the file says $(txt port)"
done
reset; rm -f "$env"
run on || fail "no hamlib.env: exit $?: $(cat "$tmp/err")"
[ "$(txt port)" = 4532 ] || fail "no hamlib.env: $(txt port)"
ok "the file carries HAMLIB_PORT (the last line counts), and 4532 when there is none"

reset; saved 'A&B <\"x\"> '\''y'\'''
run on || fail "escape: exit $?: $(cat "$tmp/err")"
well || fail "escape: not well-formed: $(cat "$dest")"
grep -q -F 'A&amp;B &lt;&quot;x&quot;&gt;' "$dest" || fail "escape: $(cat "$dest")"
[ "$(txt name)" = "A&B <\"x\"> 'y' (%h)" ] || fail "escape: name $(txt name)"
[ "$(txt txt-record | sed -n 4p)" = "rig=A&B <\"x\"> 'y'" ] || fail "escape: rig $(txt txt-record)"
ok "a radio's name with &, <, > and quotes is escaped and the file is well-formed"

reset; saved '100% %h %d @MODEL@ \\1'
run on || fail "percent: exit $?: $(cat "$tmp/err")"
[ "$(txt name)" = '100 h d @MODEL@ \1 (%h)' ] || fail "percent: name $(txt name)"
[ "$(txt txt-record | sed -n 4p)" = 'rig=100% %h %d @MODEL@ \1' ] || fail "percent: rig $(txt txt-record)"
ok "a % in the radio's name is dropped from the service's name (its only wildcard is %h); TXT keeps it"

# euros N: N times a character of 3 bytes.
euros() { local i s=''; for ((i = 0; i < $1; i++)); do s+='€'; done; printf '%s' "$s"; }
# chars N: a host name of N bytes.
chars() { printf "%${1}s" '' | tr ' ' h; }
# bridge NAME: the bridge's name in its settings file.
bridge() { printf 'QFT8_BRIDGE_NAME=%s\n' "$1" > "$tmp/root/etc/link705/qft8-bridge.env"; }
# default NAME: what bridge-name-default prints ("-": it is not there).
default() { if [ "$1" = - ]; then rm -f "${tmp:?}/lib/bridge-name-default"; else printf '#!/bin/sh\necho %s\n' "$1" > "$tmp/lib/bridge-name-default"; fi; }
# hostfile LINE: /etc/hostname.
hostfile() { printf '%s\n' "$1" > "$tmp/root/etc/hostname"; }
# cut_to LABEL N: the long name keeps N characters before " (%h)" on the card
# as set up since reset, and 83 in its TXT record.
cut_to() {
  saved "$(euros 100)"
  run on || fail "long, $1: exit $?: $(cat "$tmp/err")"
  well || fail "long, $1: not well-formed"
  [ "$(txt name)" = "$(euros "$2") (%h)" ] || fail "long, $1: name $(txt name)"
  [ "$(txt txt-record | sed -n 4p)" = "rig=$(euros 83)" ] || fail "long, $1: rig $(txt txt-record | sed -n 4p)"
}
# whole LABEL: the TX-500MP's name is not cut.
whole() {
  run on || fail "$1: exit $?: $(cat "$tmp/err")"
  [ "$(txt name)" = 'Lab599 TX-500MP (%h)' ] || fail "$1: name $(txt name)"
}
reset; bridge tx500mp; hostfile "$(chars 49)"; whole "bridge tx500mp"; cut_to "bridge tx500mp" 16
reset; bridge "$(chars 32)"; cut_to "bridge of 32" 8
reset; bridge short; bridge "$(chars 32)"; cut_to "the last line" 8
ok "a very long name is cut at a character: to what 63 bytes leave beside the bridge's name, and to a TXT record of 253"

for set in '' 'QFT8_BRIDGE_NAME='; do
  reset; default "$(chars 32)"; printf '%s\n' "$set" > "$tmp/root/etc/link705/qft8-bridge.env"; hostfile raspberrypi
  cut_to "default, '$set'" 8
done
reset; default shack; hostfile "$(chars 49)"; whole "default shack"
reset; cut_to "no settings file" 16
ok "no bridge name set: the card's default, as bridge-name-default prints it"

for bad in my_card '"tx500mp"' -x "$(chars 33)"; do
  reset; bridge "$bad"; hostfile "$(chars 40)"; cut_to "bridge $bad" 5
done
reset; bridge my_card; hostfile link705.example.org; cut_to "first label" 16
reset; default -; hostfile "$(chars 40)"; cut_to "no bridge-name-default" 5
reset; bridge my_card; hostfile "$(chars 49)"; run on || fail "host of 49: exit $?: $(cat "$tmp/err")"
[ "$(txt name)" = 'Lab599 T (%h)' ] || fail "host of 49: name $(txt name)"
ok "a bridge name that is no host name (or no default): /etc/hostname's first label; 8 bytes left are still announced"

reset; default -; cut_to "nothing to read" 8
reset; bridge my_card; cut_to "invalid name, no /etc/hostname" 8
ok "with no host name to be read, 32 bytes are assumed"

for n in 50 60; do
  reset; run on || fail "host of $n: first on"
  bridge my_card; hostfile "$(chars "$n")"; run on; rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$dest" ] || fail "host of $n: exit $rc"
  grep -q 'host name is too long' "$tmp/err" || fail "host of $n: not said: $(cat "$tmp/err")"
done
ok "a host name that leaves under 8 bytes: nothing announced, an old file removed, exit 1"

reset; saved ''
run on || fail "no name: exit $?: $(cat "$tmp/err")"
[ "$(txt name)" = 'Hamlib model 2060 (%h)' ] && [ "$(txt txt-record | sed -n 4p)" = 'rig=Hamlib model 2060' ] || fail "no name: $(cat "$dest")"
ok "a radio saved without a name is called by its model number, as radio-config env calls it"

reset; version 'rigctld Hamlib 4.6 Hamlib 9.9'
run on || fail "version: exit $?"
[ "$(txt txt-record | sed -n 2p)" = protocol=hamlib,4.6 ] || fail "version: $(txt txt-record)"
ok "the version is the first Hamlib <major>.<minor> of rigctld --version"

# gone <label> <exit>: after a first announcement, on leaves no file.
gone() {
  run on; local rc=$?
  [ "$rc" -eq "$2" ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$dest" ] || fail "$1: a file is there"
  [ "$(cat "$tmp/opts")" = ro ] || fail "$1: card left writable"
}
before() { reset; run on || fail "$1: first on: $(cat "$tmp/err")"; }

before "no radio"; rm -f "$radio"; gone "no radio" 0
grep -q 'not announced' "$tmp/out" || fail "no radio: not said: $(cat "$tmp/out")"
before "not JSON"; echo '{' > "$radio"; gone "not JSON" 0
before "no baud"; echo '{"rig_model": 2060}' > "$radio"; gone "no baud" 0
before "linked radio.json"; mv "$radio" "$tmp/r"; ln -s "$tmp/r" "$radio"; gone "linked radio.json" 0; rm -f "$radio"
before "control character"; saved 'a\u0001b'; gone "control character" 0
reset; rm -f "$radio"; run on || fail "never a radio: exit $?"
[ ! -s "$tmp/calls" ] || fail "never a radio: something was called: $(calls)"
ok "no radio saved (or a radio.json radio-config refuses): nothing announced, an old file removed, exit 0"

for b in 127.0.0.1 127.1.2.3 ::1 localhost; do
  before "bind $b"; printf 'HAMLIB_BIND=%s\n' "$b" >> "$env"; gone "bind $b" 0
  grep -q 'not announced' "$tmp/out" || fail "bind $b: not said: $(cat "$tmp/out")"
done
reset; printf 'HAMLIB_BIND=192.168.4.1\n' >> "$env"
run on || fail "bind 192.168.4.1: exit $?"
[ -f "$dest" ] || fail "bind 192.168.4.1: not announced"
ok "a server kept to the card itself (HAMLIB_BIND 127.x, ::1, localhost) is not announced; another address is"

for b in card.local 256.0.0.1 '1.2.3.4 # x'; do
  before "bad bind $b"; printf 'HAMLIB_BIND=%s\n' "$b" >> "$env"; gone "bad bind $b" 1
  grep -q 'HAMLIB_BIND' "$tmp/err" || fail "bad bind $b: not said: $(cat "$tmp/err")"
done
ok "a HAMLIB_BIND that hamlib-precheck refuses announces nothing and fails with the reason"

for v in 0 65536 123456 45o2 -1 '4532 # the port'; do
  before "bad port $v"; printf 'HAMLIB_PORT=%s\n' "$v" >> "$env"; gone "bad port $v" 1
  grep -q 'is not a port from 1 to 65535' "$tmp/err" || fail "bad port $v: not said: $(cat "$tmp/err")"
done
ok "a bad HAMLIB_PORT announces nothing, removes an old file, and fails with the reason"

before "no version"; version 'rigctld something'; gone "no version" 1
grep -q 'version' "$tmp/err" || fail "no version: not said: $(cat "$tmp/err")"
before "rigctld fails"; printf '#!/bin/sh\necho "rigctld Hamlib 5.0"\nexit 1\n' > "$rigctld"; gone "rigctld fails" 1
before "no rigctld"; rm -f "$rigctld"; gone "no rigctld" 1
before "rigctld hangs"; printf '#!/bin/sh\nexec sleep 60\n' > "$rigctld"
start=$SECONDS; gone "rigctld hangs" 1
[ $((SECONDS - start)) -lt 20 ] || fail "rigctld hangs: waited $((SECONDS - start)) s"
ok "a version that cannot be read (other text, a failure, no rigctld, one that hangs): nothing announced, exit 1"

reset; run on || fail "off: first on"
: > "$tmp/calls"
run off || fail "off: exit $?: $(cat "$tmp/err")"
[ ! -e "$dest" ] || fail "off: the file is still there"
[ "$(opened)" = 1 ] && [ "$(cat "$tmp/opts")" = ro ] || fail "off: card: $(calls)"
: > "$tmp/calls"
run off || fail "off again: exit $?"
[ ! -s "$tmp/calls" ] || fail "off again: something was called: $(calls)"
ok "off removes the file through one open of the card; with no file it does nothing"

reset; mkdir -p "$tmp/root/etc/avahi/services"; echo keep > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$dest"
run on || fail "link, on: exit $?: $(cat "$tmp/err")"
[ ! -L "$dest" ] && [ "$(txt port)" = 4532 ] && [ "$(cat "$tmp/elsewhere")" = keep ] || fail "link, on: followed or left"
ln -sf "$tmp/elsewhere" "$dest"
run off || fail "link, off: exit $?"
[ ! -L "$dest" ] && [ "$(cat "$tmp/elsewhere")" = keep ] || fail "link, off: followed or left"
ok "a symbolic link at the file's place is replaced or removed, never written through"

reset; echo rw > "$tmp/opts"
LINK705_CARD_HELD=1 run on || fail "held, on: exit $?: $(cat "$tmp/err")"
[ -f "$dest" ] || fail "held, on: no file"
LINK705_CARD_HELD=1 run off || fail "held, off: exit $?"
[ ! -e "$dest" ] || fail "held, off: file left"
grep -q -E '^(mount|findmnt|flock)' "$tmp/calls" && fail "held: the card was touched: $(calls)"
ok "with LINK705_CARD_HELD=1 the file is written and removed with no remount of the helper's own"

reset; : > "$tmp/rw-fails"
run on; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$dest" ] || fail "card cannot be opened: exit $rc"
grep -q 'the card could not be made writable' "$tmp/err" || fail "card cannot be opened: $(cat "$tmp/err")"
ok "a card that cannot be made writable: nothing written, exit 1, said"

reset; mv "$tmp/share/avahi-hamlib.service" "$tmp/share/gone"
run on; rc=$?
[ "$rc" -eq 1 ] && grep -q 'avahi-hamlib.service is missing' "$tmp/err" || fail "no shipped file: exit $rc: $(cat "$tmp/err")"
grep -v '<port>' "$tmp/share/gone" > "$tmp/share/avahi-hamlib.service"
run on; rc=$?
[ "$rc" -eq 1 ] && grep -q 'is not the file' "$tmp/err" || fail "shipped file without a port: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/calls" ] || fail "shipped file faults: the card was opened: $(calls)"
mv "$tmp/share/gone" "$tmp/share/avahi-hamlib.service"
ok "a missing shipped file, or one with no port line, fails before the card is opened"

for a in "" "status" "on off"; do
  reset
  # shellcheck disable=SC2086
  run $a; rc=$?
  [ "$rc" -eq 2 ] || fail "arguments '$a': exit $rc"
  [ ! -s "$tmp/calls" ] || fail "arguments '$a': something was called"
done
ok "anything but on or off is refused (exit 2) with nothing touched"
