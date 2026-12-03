#!/usr/bin/env bash
# Tests for bridge-env-update.sh, which creates or completes the bridge's
# settings file during provisioning.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/bridge-env-update.sh"
example="$here/../deploy/qft8-bridge.env.example"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
get() { sed -n "s/^$2=//p" "$1" | tail -n 1; }
has() { grep -q "^$2=" "$1"; }
DEV=/dev/serial/by-id/usb-Example_CAT-if00-port0
printf '{"cat_device": "%s", "cat_baud": 9600}\n' "$DEV" > "$tmp/config-set.json"
printf '{"cat_device": "", "cat_baud": 9600}\n' > "$tmp/config-empty.json"
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }

# 1. no settings file yet: created from the example, CAT device taken from the config
run "$tmp/a.env" "$example" "$tmp/config-set.json" || fail "create: script failed: $(cat "$tmp/err")"
[[ "$(get "$tmp/a.env" QFT8_CAT_DEVICE)" == "$DEV" ]] || fail "create: CAT device not filled"
[[ "$(get "$tmp/a.env" QFT8_TX_VOLUME)" == 100 ]] && has "$tmp/a.env" QFT8_BRIDGE_NAME && [[ -z "$(get "$tmp/a.env" QFT8_BRIDGE_NAME)" ]] || fail "create: example values missing (QFT8_TX_VOLUME=100, QFT8_BRIDGE_NAME= empty)"
has "$tmp/a.env" QFT8_SPEAKER_LEVEL && [[ -z "$(get "$tmp/a.env" QFT8_SPEAKER_LEVEL)" ]] || fail "create: speaker level missing or filled"
ok "missing file is created with the CAT device from the config"

# 2. the fresh-Pi case: file made while the config was still empty, config filled in later
run "$tmp/b.env" "$example" "$tmp/config-empty.json" || fail "empty config: script failed"
[[ -z "$(get "$tmp/b.env" QFT8_CAT_DEVICE)" ]] || fail "empty config: CAT device invented"
[[ -s "$tmp/err" ]] && fail "empty config: warned about: $(cat "$tmp/err")"
cmp -s "$tmp/b.env" "$example" || fail "empty config: the new file is not the example"
run "$tmp/b.env" "$example" "$tmp/config-set.json" || fail "fill later: script failed"
[[ "$(get "$tmp/b.env" QFT8_CAT_DEVICE)" == "$DEV" ]] || fail "fill later: empty CAT device was not filled on the second run"
ok "an empty CAT device is not warned about (the bridge needs none), and is filled on a later run from the config"

# 3. values a person set are never changed
printf 'QFT8_TX_VOLUME=55\nQFT8_BRIDGE_NAME=Shack\nQFT8_CAT_DEVICE=/dev/mine\nQFT8_SPEAKER_LEVEL=85%%\nQFT8_CAT_BAUD=9600\nQFT8_RX_COMMAND=RX;\nQFT8_SOUND_CARD=Device\nQFT8_LEVEL_CONTROL=Speaker\nQFT8_CAPTURE_LEVEL=60%%\nQFT8_CAPTURE_CONTROL=Mic\n' > "$tmp/c.env"
cp "$tmp/c.env" "$tmp/c.before"
run "$tmp/c.env" "$example" "$tmp/config-set.json" || fail "keep: script failed"
cmp -s "$tmp/c.env" "$tmp/c.before" || fail "keep: a complete settings file was changed"
ok "a complete settings file is left exactly as it was"

# 4. an older file without the speaker level gets it added, nothing else touched
printf 'QFT8_TX_VOLUME=55\nQFT8_BRIDGE_NAME=Shack\nQFT8_CAT_DEVICE=/dev/mine\n' > "$tmp/d.env"
run "$tmp/d.env" "$example" "$tmp/config-set.json" || fail "add key: script failed"
[[ "$(get "$tmp/d.env" QFT8_SPEAKER_LEVEL)" == "100%" ]] || fail "add key: speaker level not added"
[[ "$(get "$tmp/d.env" QFT8_CAT_DEVICE)" == /dev/mine && "$(get "$tmp/d.env" QFT8_TX_VOLUME)" == 55 ]] || fail "add key: other values changed"
ok "an older file gains the speaker level and keeps its values"

# 4b. an older file with a port, without the radio's four keys, gets the TX-500MP's
# former values: it keeps sending RX; (its old unit hard-coded it)
printf 'QFT8_TX_VOLUME=55\nQFT8_CAT_DEVICE=/dev/mine\nQFT8_SPEAKER_LEVEL=85%%\n' > "$tmp/f.env"
run "$tmp/f.env" "$example" "$tmp/config-set.json" || fail "radio keys: script failed"
[[ "$(get "$tmp/f.env" QFT8_CAT_BAUD)" == 9600 && "$(get "$tmp/f.env" QFT8_RX_COMMAND)" == 'RX;' && "$(get "$tmp/f.env" QFT8_SOUND_CARD)" == Device && "$(get "$tmp/f.env" QFT8_LEVEL_CONTROL)" == Speaker ]] || fail "radio keys: not added with the TX-500MP's former values: $(cat "$tmp/f.env")"
[[ "$(get "$tmp/f.env" QFT8_TX_VOLUME)" == 55 && "$(get "$tmp/f.env" QFT8_SPEAKER_LEVEL)" == "85%" && "$(get "$tmp/f.env" QFT8_CAT_DEVICE)" == /dev/mine ]] || fail "radio keys: existing lines changed"
grep -q -x -F "added QFT8_RX_COMMAND=RX; to $tmp/f.env" "$tmp/out" || fail "radio keys: the added RX line is not named: $(cat "$tmp/out")"
ok "an older file with a port gains the radio's four keys with the TX-500MP's former values, says so, and keeps its lines"

# 4c. a file from a card set up before the receive level gets both capture keys
grep -v '^QFT8_CAPTURE_' "$tmp/c.before" > "$tmp/g.env"
run "$tmp/g.env" "$example" "$tmp/config-set.json" || fail "capture keys: script failed"
[[ "$(get "$tmp/g.env" QFT8_CAPTURE_CONTROL)" == Mic && "$(get "$tmp/g.env" QFT8_CAPTURE_LEVEL)" == "100%" ]] || fail "capture keys: not added: $(cat "$tmp/g.env")"
[[ "$(get "$tmp/g.env" QFT8_SPEAKER_LEVEL)" == "85%" ]] || fail "capture keys: existing lines changed"
ok "an older file with a port gains QFT8_CAPTURE_CONTROL=Mic and QFT8_CAPTURE_LEVEL=100%"

# 4d. an older file without a port gains the radio keys empty, as the example has them
printf 'QFT8_TX_VOLUME=55\nQFT8_BRIDGE_NAME=Shack\n' > "$tmp/h.env"
run "$tmp/h.env" "$example" "$tmp/config-empty.json" || fail "no port: script failed"
for k in QFT8_CAT_DEVICE QFT8_CAT_BAUD QFT8_RX_COMMAND QFT8_SOUND_CARD QFT8_LEVEL_CONTROL QFT8_CAPTURE_CONTROL QFT8_SPEAKER_LEVEL QFT8_CAPTURE_LEVEL; do
  has "$tmp/h.env" "$k" && [[ -z "$(get "$tmp/h.env" "$k")" ]] || fail "no port: $k not added empty: $(cat "$tmp/h.env")"
done
ok "an older file without a port gains the radio keys empty"

# 4e. a port with QFT8_RX_COMMAND present and empty: someone chose that; it stays empty
printf 'QFT8_CAT_DEVICE=/dev/mine\nQFT8_RX_COMMAND=\n' > "$tmp/i.env"
run "$tmp/i.env" "$example" "$tmp/config-set.json" || fail "empty RX kept: script failed"
has "$tmp/i.env" QFT8_RX_COMMAND && [[ -z "$(get "$tmp/i.env" QFT8_RX_COMMAND)" ]] || fail "empty RX kept: changed: $(cat "$tmp/i.env")"
[[ "$(grep -c '^QFT8_RX_COMMAND=' "$tmp/i.env")" == 1 ]] || fail "empty RX kept: a second RX line"
[[ "$(get "$tmp/i.env" QFT8_CAT_BAUD)" == 9600 ]] || fail "empty RX kept: the missing baud was not added"
ok "a port with an RX command present and empty keeps it empty; the keys it lacks are added"

# 4f. an older file with an empty port, no RX key, and a port in config.json: ends with RX;
printf 'QFT8_TX_VOLUME=55\nQFT8_CAT_DEVICE=\n' > "$tmp/j.env"
run "$tmp/j.env" "$example" "$tmp/config-set.json" || fail "port from config: script failed"
[[ "$(get "$tmp/j.env" QFT8_CAT_DEVICE)" == "$DEV" && "$(get "$tmp/j.env" QFT8_RX_COMMAND)" == 'RX;' && "$(get "$tmp/j.env" QFT8_CAT_BAUD)" == 9600 ]] || fail "port from config: $(cat "$tmp/j.env")"
ok "an older file whose port comes from config.json gains RX; and the other former values"

# 4g. an older file with a port and no final line break (a hand edit): every
# added key on its own line, the old last line kept byte for byte with a line
# break after it
printf 'QFT8_TX_VOLUME=55\nQFT8_CAT_DEVICE=/dev/mine\nQFT8_SPEAKER_LEVEL=100%%' > "$tmp/k.env"
cp "$tmp/k.env" "$tmp/k.before"
run "$tmp/k.env" "$example" "$tmp/config-set.json" || fail "no final line break: script failed: $(cat "$tmp/err")"
n=$(wc -c < "$tmp/k.before" | tr -d ' ')
head -c "$n" "$tmp/k.env" | cmp -s - "$tmp/k.before" || fail "no final line break: the old lines changed: $(cat "$tmp/k.env")"
[ "$(tail -c +"$((n + 1))" "$tmp/k.env" | head -c 1 | od -An -c | tr -d ' ')" = '\n' ] || fail "no final line break: the old last line was not ended: $(cat "$tmp/k.env")"
grep -q -x 'QFT8_SPEAKER_LEVEL=100%' "$tmp/k.env" || fail "no final line break: the speaker level line is spoiled: $(cat "$tmp/k.env")"
[[ "$(get "$tmp/k.env" QFT8_CAT_BAUD)" == 9600 && "$(get "$tmp/k.env" QFT8_RX_COMMAND)" == 'RX;' ]] || fail "no final line break: the radio keys: $(cat "$tmp/k.env")"
grep -v -q -E '^[A-Z0-9_]+=' "$tmp/k.env" && fail "no final line break: a line that is not KEY=value: $(grep -v -E '^[A-Z0-9_]+=' "$tmp/k.env")"
grep -E '^[A-Z0-9_]+=' "$example" | while IFS= read -r line; do
  [ "$(grep -c "^${line%%=*}=" "$tmp/k.env")" = 1 ] || { echo "${line%%=*}"; break; }
done | grep -q . && fail "no final line break: a key missing or twice: $(cat "$tmp/k.env")"
ok "a file without a final line break: the old last line is kept and ended, every added key is on its own line"

# 4h. the result passes the bridge's precheck, as the unit runs it before a start
mkdir -p "$tmp/qft8"; printf '#!/bin/sh\n' > "$tmp/qft8/qFT8"; printf '#!/bin/sh\n' > "$tmp/benchprobe"
chmod 0755 "$tmp/qft8/qFT8" "$tmp/benchprobe"
precheck() { QFT8_ENV_FILE="$1" QFT8_BENCHPROBE="$tmp/benchprobe" QFT8_DIR="$tmp/qft8" bash "$here/../deploy/qft8-bridge-precheck.sh" 2>"$tmp/precheck.err"; }
for f in k c f; do
  precheck "$tmp/$f.env" || fail "precheck: $f.env refused: $(cat "$tmp/precheck.err")"
done
ok "the precheck passes the result for a file without a final line break, a complete file, and an older file with a port and the radio keys missing"

# 5. a missing config file is not an error
run "$tmp/e.env" "$example" "$tmp/no-such.json" || fail "no config: script failed"
[[ -f "$tmp/e.env" ]] || fail "no config: settings file not created"
ok "a missing config file still gives a settings file"

# 6. the bridge's name: a name that is set (TX-500MP on the owner's cards,
# Link-705 on a card installed before the name was the card's own) stays as
# it is, even though the example's is now empty
for n in TX-500MP Link-705; do
  printf 'QFT8_TX_VOLUME=70\nQFT8_BRIDGE_NAME=%s\n' "$n" > "$tmp/n.env"
  run "$tmp/n.env" "$example" "$tmp/config-empty.json" || fail "name $n: script failed"
  [[ "$(grep -c '^QFT8_BRIDGE_NAME=' "$tmp/n.env")" == 1 && "$(get "$tmp/n.env" QFT8_BRIDGE_NAME)" == "$n" ]] || fail "name $n: changed: $(cat "$tmp/n.env")"
done
ok "a bridge name that is set (TX-500MP, Link-705) is neither changed nor added again"

# 7. qFT8's level: the example's is now 100 (2026-12-02), but a card that has
# the key keeps its value, 70 (the former default, or the owner's choice) too.
printf 'QFT8_TX_VOLUME=70\nQFT8_BRIDGE_NAME=\n' > "$tmp/v.env"
run "$tmp/v.env" "$example" "$tmp/config-empty.json" || fail "level 70: script failed"
[[ "$(grep -c '^QFT8_TX_VOLUME=' "$tmp/v.env")" == 1 && "$(get "$tmp/v.env" QFT8_TX_VOLUME)" == 70 ]] || fail "level 70: changed: $(cat "$tmp/v.env")"
ok "a card whose settings have QFT8_TX_VOLUME=70 keeps it on an upgrade; only a new file gets the example's 100"
