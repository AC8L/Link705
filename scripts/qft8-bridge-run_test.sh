#!/usr/bin/env bash
# Tests for deploy/qft8-bridge-run.sh. Each case runs the launcher with a fake
# qFT8 that records its arguments, one per line, and the XDG_RUNTIME_DIR it
# was given. A fake pactl that fails is first on PATH: the bridge needs no
# sound server, so the launcher must neither ask for one nor wait for it.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
launcher="$here/../deploy/qft8-bridge-run.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# The card's own name comes from bridge-name-default in LINK705_LIB, which
# reads the board's serial number under LINK705_ROOT (here ...12ab00ff: 0255).
mkdir -p "$tmp/lib" "$tmp/root/sys/firmware/devicetree/base"
cp "$here/../deploy/bridge-name.sh" "$tmp/lib/bridge-name-default"
chmod 0755 "$tmp/lib/bridge-name-default"
printf '0000000012ab00ff\0' > "$tmp/root/sys/firmware/devicetree/base/serial-number"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# setup <case>
# Leaves $bin (fake pactl), $dir (fake qFT8), $args (qFT8's recorded
# arguments), $xdg (the XDG_RUNTIME_DIR qFT8 saw), $password (the
# QFT8_BRIDGE_PASSWORD it saw), $pactl (written when pactl is called) and
# $err (stderr).
setup() {
  local c="$tmp/$1"
  bin="$c/bin"; dir="$c/qft8"; args="$c/args"; xdg="$c/xdg"; password="$c/password"; pactl="$c/pactl-called"; err="$c/stderr"
  mkdir -p "$bin" "$dir"
  printf '#!/bin/sh\necho called > "%s"\nexit 1\n' "$pactl" > "$bin/pactl"
  printf '#!/bin/sh\necho "${XDG_RUNTIME_DIR-unset}" > "%s"\nprintf "%%s" "${QFT8_BRIDGE_PASSWORD-unset}" > "%s"\nfor a in "$@"; do echo "$a"; done > "%s"\n' "$xdg" "$c/password" "$args" > "$dir/qFT8"
  chmod 0755 "$bin/pactl" "$dir/qFT8"
}

# run [VAR=value ...]: runs the launcher with only those QFT8_ variables set.
run() {
  env -u QFT8_TX_VOLUME -u QFT8_BRIDGE_NAME -u QFT8_WAIT_SECONDS -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD \
    PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/lib" LINK705_ROOT="$tmp/root" "$@" bash "$launcher" >/dev/null 2>"$err"
}

setup exact
run QFT8_TX_VOLUME=10 || fail "exact arguments: launcher failed: $(cat "$err")"
want=$'--bridge\n--tx-volume\n10\n--name\nqFT8-bridge-0255\n--local-only'
[[ "$(cat "$args" 2>/dev/null)" == "$want" ]] || fail "exact arguments: got $(tr '\n' ' ' < "$args")"
ok "starts with the exact arguments; no QFT8_BRIDGE_NAME: the card's own name, qFT8-bridge-0255"

setup empty-name
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_NAME= || fail "empty name: launcher failed: $(cat "$err")"
[[ "$(sed -n 5p "$args")" == qFT8-bridge-0255 ]] || fail "empty name: the name is '$(sed -n 5p "$args")'"
ok "an empty QFT8_BRIDGE_NAME: the card's own name"

setup set-name
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_NAME=TX-500MP || fail "set name: launcher failed: $(cat "$err")"
[[ "$(sed -n 5p "$args")" == TX-500MP ]] || fail "set name: the name is '$(sed -n 5p "$args")'"
grep -q -r 'Link-705' "$here/../deploy/qft8-bridge-run.sh" && fail "the launcher still names Link-705"
ok "a name that is set is used as it is; Link-705 is no fallback any more"

setup space
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_NAME="Shack radio" || fail "name with a space: launcher failed"
[[ "$(sed -n 5p "$args")" == "Shack radio" ]] || fail "name with a space: fifth argument is '$(sed -n 5p "$args")'"
[[ "$(wc -l < "$args" | tr -d ' ')" == 6 ]] || fail "name with a space: not six arguments"
ok "name with a space stays one argument"

for v in missing 0 101 abc; do
  setup "vol-$v"
  if [[ "$v" == missing ]]; then run; else run QFT8_TX_VOLUME="$v"; fi
  [[ $? -eq 1 ]] || fail "volume $v: exit status is not 1"
  grep -q 'QFT8_TX_VOLUME' "$err" || fail "volume $v: stderr does not name QFT8_TX_VOLUME"
  [[ ! -e "$args" ]] || fail "volume $v: qFT8 was started anyway"
  ok "volume $v refused"
done

setup nosound
run QFT8_TX_VOLUME=10 || fail "no sound server: launcher failed: $(cat "$err")"
[[ -e "$args" ]] || fail "no sound server: qFT8 never ran"
[[ ! -e "$pactl" ]] || fail "no sound server: the launcher asked for a sound server (pactl)"
[[ "$(cat "$xdg")" == unset ]] || fail "no sound server: qFT8 was given XDG_RUNTIME_DIR=$(cat "$xdg")"
[[ ! -s "$err" ]] || fail "no sound server: printed $(cat "$err")"
ok "starts qFT8 at once with no sound server: no pactl, no XDG_RUNTIME_DIR made up"

setup passthrough
run QFT8_TX_VOLUME=10 XDG_RUNTIME_DIR=/run/user/77 || fail "environment: launcher failed"
[[ "$(cat "$xdg")" == /run/user/77 ]] || fail "environment: qFT8 saw XDG_RUNTIME_DIR=$(cat "$xdg")"
ok "an XDG_RUNTIME_DIR that is given reaches qFT8 unchanged"

setup password
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_PASSWORD='my-own:pass/1' || fail "password: launcher failed"
[[ "$(cat "$password")" == 'my-own:pass/1' ]] || fail "password: qFT8 saw QFT8_BRIDGE_PASSWORD=$(cat "$password")"
grep -q 'my-own' "$args" "$err" && fail "password: on qFT8's command line or in a message"
ok "a password of one's own (from bridge-password.env) reaches qFT8 in its environment, on no command line"
