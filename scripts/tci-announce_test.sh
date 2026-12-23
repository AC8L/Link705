#!/usr/bin/env bash
# Tests for deploy/helpers/tci-announce.sh: the TCI server's announcement on
# the network (Bonjour, _tci._tcp), written with the port of tci.env and
# removed again, the card opened only for a write.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin" "$tmp/lib" "$tmp/share" "$tmp/root/etc/link705"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/avahi-tci.service" "$tmp/share/avahi-tci.service"
fake() { printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; chmod 0755 "$tmp/bin/$1"; }
fake sync
fake flock
fake mount 'case "$*" in *remount,rw*) [ -e '"$tmp"'/rw-fails ] && exit 1; echo rw > '"$tmp"'/opts ;; *remount,ro*) echo ro > '"$tmp"'/opts ;; esac'
fake findmnt "cat $tmp/opts"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" LINK705_SHARE="$tmp/share"
unset LINK705_CARD_HELD
env="$tmp/root/etc/link705/tci.env"
dest="$tmp/root/etc/avahi/services/link705-tci.service"
reset() { rm -rf "$tmp/run" "$tmp/rw-fails" "$tmp/root/etc/avahi"; : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"; cp "$repo/deploy/tci.env.example" "$env"; }
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$repo/deploy/helpers/tci-announce.sh" "$@" >"$tmp/out" 2>"$tmp/err"; }
port() { sed -n 's|.*<port>\(.*\)</port>.*|\1|p' "$dest"; }
opened() { grep -c -x 'mount -o remount,rw /' "$tmp/calls"; }

# The shipped file is what OpenX6X00 and other TCI radios announce: the type
# _tci._tcp, under a name with the card's own in it.
f="$repo/deploy/avahi-tci.service"
grep -q -x '    <type>_tci._tcp</type>' "$f" || fail "shipped file: the type is not _tci._tcp"
grep -q -x '    <port>40001</port>' "$f" || fail "shipped file: no port line of its own"
grep -q -x '  <name replace-wildcards="yes">Link705 on %h</name>' "$f" || fail "shipped file: the name"
[ "$(grep -c '<port>' "$f")" = 1 ] || fail "shipped file: more than one <port> (a comment must not hold one)"
[ "$(grep -c '<service>' "$f")" = 1 ] || fail "shipped file: more than one service"
ok "the shipped file announces one service, _tci._tcp on port 40001, as \"Link705 on <the card's name>\""

reset
run on || fail "on: exit $?: $(cat "$tmp/err")"
[ -f "$dest" ] || fail "on: no file"
cmp -s "$dest" "$repo/deploy/avahi-tci.service" || fail "on: with the example's port the file is not the shipped one"
[ "$(stat -c %a "$dest" 2>/dev/null || stat -f %Lp "$dest")" = 644 ] || fail "on: mode"
[ "$(cat "$tmp/opts")" = ro ] || fail "on: card left writable"
[ "$(opened)" = 1 ] || fail "on: the card was not opened once: $(calls)"
ls "$tmp/root/etc/avahi/services" | grep -q -v -x 'link705-tci.service' && fail "on: something else was left in the directory: $(ls "$tmp/root/etc/avahi/services")"
ok "on writes /etc/avahi/services/link705-tci.service (0644) through one open of the card and leaves it read-only"

: > "$tmp/calls"
run on || fail "on again: exit $?"
[ ! -s "$tmp/calls" ] || fail "on again: something was called: $(calls)"
ok "on with the same file already there opens nothing and writes nothing"

# The port is the server's: the last TCI_PORT line, as systemd reads it.
for c in 'TCI_PORT=50001|50001' 'TCI_PORT=40001\nTCI_PORT=50123|50123' 'TCI_PORT="50002"|50002' "TCI_PORT='50003'|50003" 'TCI_PORT= 50004 |50004' 'TCI_PORT=|40001' '#TCI_PORT=7|40001' 'TCI_PORT=00080|80'; do
  reset
  grep -v '^TCI_PORT=' "$repo/deploy/tci.env.example" > "$env"; printf "${c%%|*}\n" >> "$env"
  run on || fail "port ${c%%|*}: exit $?: $(cat "$tmp/err")"
  [ "$(port)" = "${c##*|}" ] || fail "port ${c%%|*}: the file says $(port)"
done
reset; rm -f "$env"
run on || fail "no tci.env: exit $?: $(cat "$tmp/err")"
[ "$(port)" = 40001 ] || fail "no tci.env: the file says $(port)"
ok "the file carries TCI_PORT (the last line counts, quotes and spaces dropped), and 40001 when there is none"

reset; run on || fail "port change: first on"
printf 'TCI_PORT=50001\n' >> "$env"; : > "$tmp/calls"
run on || fail "port change: exit $?"
[ "$(port)" = 50001 ] && [ "$(opened)" = 1 ] || fail "port change: port $(port), calls $(calls)"
ok "on after a change of TCI_PORT writes the file again"

for v in 0 65536 123456 4o001 -1 '40001 # the port'; do
  reset; run on || fail "bad port $v: first on"
  printf 'TCI_PORT=%s\n' "$v" >> "$env"
  run on; rc=$?
  [ "$rc" -eq 1 ] || fail "bad port $v: exit $rc"
  [ ! -e "$dest" ] || fail "bad port $v: the old file was left"
  grep -q 'is not a port from 1 to 65535' "$tmp/err" || fail "bad port $v: not said: $(cat "$tmp/err")"
  [ "$(cat "$tmp/opts")" = ro ] || fail "bad port $v: card left writable"
done
ok "a TCI_PORT the server refuses (0, 65536, not a number) announces nothing, removes an old file, and fails with the reason"

for b in 127.0.0.1 127.1.2.3 ::1 localhost; do
  reset; run on || fail "bind $b: first on"
  printf 'TCI_BIND=%s\n' "$b" >> "$env"
  run on || fail "bind $b: exit $?: $(cat "$tmp/err")"
  [ ! -e "$dest" ] || fail "bind $b: announced"
  grep -q 'not announced' "$tmp/out" || fail "bind $b: not said: $(cat "$tmp/out")"
done
reset; printf 'TCI_BIND=192.168.4.1\n' >> "$env"
run on || fail "bind 192.168.4.1: exit $?"
[ -f "$dest" ] || fail "bind 192.168.4.1: not announced"
ok "a server kept to the card itself (TCI_BIND 127.x, ::1, localhost) is not announced and an old file is removed; any other address is"

reset; run on || fail "off: first on"
: > "$tmp/calls"
run off || fail "off: exit $?: $(cat "$tmp/err")"
[ ! -e "$dest" ] || fail "off: the file is still there"
[ "$(opened)" = 1 ] && [ "$(cat "$tmp/opts")" = ro ] || fail "off: card: $(calls)"
: > "$tmp/calls"
run off || fail "off again: exit $?"
[ ! -s "$tmp/calls" ] || fail "off again: something was called: $(calls)"
ok "off removes the file through one open of the card; with no file it does nothing"

# A link left at the file's place is replaced by on and removed by off, never followed.
reset; mkdir -p "$tmp/root/etc/avahi/services"; echo keep > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$dest"
run on || fail "link, on: exit $?: $(cat "$tmp/err")"
[ ! -L "$dest" ] && [ "$(port)" = 40001 ] && [ "$(cat "$tmp/elsewhere")" = keep ] || fail "link, on: the link was followed or left"
ln -sf "$tmp/elsewhere" "$dest"
run off || fail "link, off: exit $?"
[ ! -L "$dest" ] && [ "$(cat "$tmp/elsewhere")" = keep ] || fail "link, off: the link was followed or left"
ok "a symbolic link at the file's place is replaced or removed, never written through"

# Inside the caller's own open (set-mode, the installer's --root) nothing is remounted.
reset; echo rw > "$tmp/opts"
LINK705_CARD_HELD=1 run on || fail "held, on: exit $?"
[ -f "$dest" ] || fail "held, on: no file"
LINK705_CARD_HELD=1 run off || fail "held, off: exit $?"
[ ! -e "$dest" ] || fail "held, off: file left"
grep -q -E '^(mount|findmnt|flock)' "$tmp/calls" && fail "held: the card was touched: $(calls)"
ok "with LINK705_CARD_HELD=1 the file is written and removed with no remount of the helper's own"

reset; : > "$tmp/rw-fails"
run on; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$dest" ] || fail "card cannot be opened: exit $rc"
grep -q 'the card could not be made writable' "$tmp/err" || fail "card cannot be opened: not said: $(cat "$tmp/err")"
ok "a card that cannot be made writable: nothing written, exit 1, said"

reset; mv "$tmp/share/avahi-tci.service" "$tmp/share/gone"
run on; rc=$?
[ "$rc" -eq 1 ] && grep -q 'avahi-tci.service is missing' "$tmp/err" || fail "no shipped file: exit $rc: $(cat "$tmp/err")"
grep -v '<port>' "$tmp/share/gone" > "$tmp/share/avahi-tci.service"
run on; rc=$?
[ "$rc" -eq 1 ] && grep -q 'has no <port> line' "$tmp/err" || fail "shipped file without a port: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/calls" ] || fail "shipped file faults: the card was opened: $(calls)"
mv "$tmp/share/gone" "$tmp/share/avahi-tci.service"
ok "a missing shipped file, or one with no port line, fails before the card is opened"

for a in "" "status" "on off"; do
  reset
  # shellcheck disable=SC2086
  run $a; rc=$?
  [ "$rc" -eq 2 ] || fail "arguments '$a': exit $rc"
  [ ! -s "$tmp/calls" ] || fail "arguments '$a': something was called"
done
ok "anything but on or off is refused (exit 2) with nothing touched"
