#!/usr/bin/env bash
# Tests for deploy/helpers/hamlib-announce.sh: the name Hamlib Streaming's
# rigctld is announced by, made for the saved radio and the card's host name,
# with nothing written and the card never opened.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp=
trap '[ -z "$tmp" ] || rm -rf "${tmp:?}"' EXIT
# radio-config follows no link, and macOS's temporary folder is behind one.
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"

mkdir -p "$tmp/bin" "$tmp/lib" "$tmp/root/etc/link705"
cp "$repo/deploy/helpers/radio-config.py" "$tmp/lib/radio-config"
chmod 0755 "$tmp/lib/radio-config"
fake() { printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; chmod 0755 "$tmp/bin/$1"; }
fake sync
fake flock
fake mount
fake findmnt 'echo ro,noatime'
# The kernel's host name, which avahi answers to when nothing else is read.
# Not logged: it does nothing to the card.
printf '#!/bin/sh\necho kernelhost.example.org\n' > "$tmp/bin/uname"; chmod 0755 "$tmp/bin/uname"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"
env="$tmp/root/etc/link705/hamlib.env"
radio="$tmp/root/etc/link705/radio.json"
dest="$tmp/root/etc/avahi/services/link705-hamlib.service"
# saved NAME [MODEL]: the saved radio; NAME as it stands inside a JSON string.
saved() { printf '{"rig_model": %s, "rig_name": "%s", "serial_port": "/dev/ttySC1", "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}\n' "${2:-2060}" "$1" > "$radio"; }
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/root/etc/avahi" "${tmp:?}/root/etc/hostname" "${tmp:?}/root/etc/link705/qft8-bridge.env"; : > "$tmp/calls"
  cp "$repo/deploy/hamlib.env.example" "$env"
  cp "$repo/deploy/bridge-name-default.sh" "$tmp/lib/bridge-name-default"; chmod 0755 "$tmp/lib/bridge-name-default"
  saved 'Lab599 TX-500MP'
  printf 'link705\n' > "$tmp/root/etc/hostname"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$repo/deploy/helpers/hamlib-announce.sh" "$@" >"$tmp/out" 2>"$tmp/err"; }
# listing: every file and folder under the test root, with mode and checksum.
listing() { (cd "$tmp/root" && find . -exec ls -ld {} + | awk '{print $1, $NF}' && find . -type f -exec cksum {} +) | LC_ALL=C sort; }
# named LABEL NAME: name prints that one line, exit 0, writes nothing under the
# test root or the run directory and never opens the card.
named() {
  local before; before=$(listing)
  run name || fail "$1: exit $?: $(cat "$tmp/err")"
  printf '%s\n' "$2" | cmp -s - "$tmp/out" || fail "$1: printed: $(cat "$tmp/out")"
  [ ! -s "$tmp/err" ] || fail "$1: said: $(cat "$tmp/err")"
  [ "$(listing)" = "$before" ] || fail "$1: something was written under the root: $(listing)"
  [ ! -e "$tmp/run" ] && [ ! -s "$tmp/calls" ] || fail "$1: the card was touched: $(calls)"
}
# silent LABEL EXIT: name prints nothing and touches nothing.
silent() {
  local before rc; before=$(listing)
  run name; rc=$?
  [ "$rc" -eq "$2" ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ ! -s "$tmp/out" ] || fail "$1: printed: $(cat "$tmp/out")"
  [ "$(listing)" = "$before" ] || fail "$1: something was written under the root"
  [ ! -s "$tmp/calls" ] || fail "$1: something was called: $(calls)"
}

reset; named "the TX-500MP" 'Lab599 TX-500MP (link705)'
ok "name prints '<radio's name> (<host>)', writes nothing and never opens the card"

reset; mkdir -p "$tmp/root/etc/avahi/services"; echo old > "$dest"
printf 'HAMLIB_PORT=nonsense\nHAMLIB_BIND=127.0.0.1\n' > "$env"
named "hamlib.env and an old file" 'Lab599 TX-500MP (link705)'
rm -f "$env"; named "no hamlib.env" 'Lab599 TX-500MP (link705)'
ok "name does not read hamlib.env and leaves an earlier release's file; it needs no rigctld and no template"

reset; saved 'A&B <\"x\"> '\''y'\'''
named "no escaping" "A&B <\"x\"> 'y' (link705)"
reset; saved '100% %h %d @MODEL@ \\1'
named "percent" '100 h d @MODEL@ \1 (link705)'
ok "the radio's name stands as it is, but for a %, which is dropped"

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
# cut_to LABEL N HOST: the long name keeps N characters before " (HOST)" on
# the card as set up since reset.
cut_to() {
  saved "$(euros 100)"
  named "long, $1" "$(euros "$2") ($3)"
}
# whole LABEL HOST: the TX-500MP's name is not cut.
whole() { named "$1" "Lab599 TX-500MP ($2)"; }
reset; bridge tx500mp; hostfile "$(chars 49)"; whole "bridge tx500mp" tx500mp; cut_to "bridge tx500mp" 16 tx500mp
reset; bridge "$(chars 32)"; cut_to "bridge of 32" 8 "$(chars 32)"
reset; bridge short; bridge "$(chars 32)"; cut_to "the last line" 8 "$(chars 32)"
ok "a very long name is cut at a character, to what 63 bytes leave beside the host's name"

for set in '' 'QFT8_BRIDGE_NAME='; do
  reset; default "$(chars 32)"; printf '%s\n' "$set" > "$tmp/root/etc/link705/qft8-bridge.env"; hostfile raspberrypi
  cut_to "default, '$set'" 8 "$(chars 32)"
done
reset; default shack; hostfile "$(chars 49)"; whole "default shack" shack
reset; cut_to "no settings file" 16 link705
ok "no bridge name set: the card's default, as bridge-name-default prints it"

for bad in my_card '"tx500mp"' -x "$(chars 33)"; do
  reset; bridge "$bad"; hostfile "$(chars 40)"; cut_to "bridge $bad" 5 "$(chars 40)"
done
reset; bridge my_card; hostfile link705.example.org; cut_to "first label" 16 link705
reset; default -; hostfile "$(chars 40)"; cut_to "no bridge-name-default" 5 "$(chars 40)"
reset; bridge my_card; hostfile "$(chars 49)"; named "host of 49" "Lab599 T ($(chars 49))"
ok "a bridge name that is no host name (or no default): /etc/hostname's first label; 8 bytes left still make a name"

reset; default -; rm "$tmp/root/etc/hostname"; named "nothing to read" 'Lab599 TX-500MP (kernelhost)'
reset; bridge my_card; : > "$tmp/root/etc/hostname"; named "empty /etc/hostname" 'Lab599 TX-500MP (kernelhost)'
ok "with no host name in the files, the kernel's (uname -n), first label"

for n in 50 60; do
  reset; bridge my_card; hostfile "$(chars "$n")"; silent "host of $n" 1
  grep -q -x "hamlib-announce: the card's host name is too long for a service's name ($n bytes); Hamlib Streaming is not announced" "$tmp/err" || fail "host of $n: not said: $(cat "$tmp/err")"
done
ok "a host name that leaves under 8 bytes: no name, exit 1, said"

reset; saved ''
named "a radio with no name" 'Hamlib model 2060 (link705)'
ok "a radio saved without a name is called by its model number, as radio-config env calls it"

reset; rm -f "$radio"; silent "no radio" 0
reset; echo '{' > "$radio"; silent "not JSON" 0
reset; echo '{"rig_model": 2060}' > "$radio"; silent "no baud" 0
reset; mv "$radio" "$tmp/r"; ln -s "$tmp/r" "$radio"; silent "linked radio.json" 0; rm -f "$radio"
reset; saved 'a\u0001b'; silent "control character" 0
ok "no radio saved (or a radio.json radio-config refuses): nothing printed, exit 0"

reset; printf '#!/bin/sh\nexit 7\n' > "$tmp/lib/radio-config"
silent "radio-config fails" 1
grep -q 'the saved radio could not be read (radio-config: exit 7)' "$tmp/err" || fail "radio-config fails: $(cat "$tmp/err")"
cp "$repo/deploy/helpers/radio-config.py" "$tmp/lib/radio-config"
ok "a saved radio that cannot be read: nothing printed, exit 1, said"

# old: the file an earlier release announced with.
old() { mkdir -p "$tmp/root/etc/avahi/services"; echo old > "$dest"; }

for a in "" "status" "on" "off" "name off"; do
  reset; old
  before=$(listing)
  # shellcheck disable=SC2086
  run $a; rc=$?
  [ "$rc" -eq 2 ] || fail "arguments '$a': exit $rc"
  [ ! -s "$tmp/calls" ] && [ "$(listing)" = "$before" ] || fail "arguments '$a': something was touched"
  grep -q -x 'hamlib-announce: usage: hamlib-announce name' "$tmp/err" || fail "arguments '$a': $(cat "$tmp/err")"
done
ok "anything but name, off and on among them, is a usage error (exit 2) with nothing touched"
