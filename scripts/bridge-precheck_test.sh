#!/usr/bin/env bash
# Tests for deploy/qft8-bridge-precheck.sh. The bridge needs no radio
# settings: it starts with none. But a settings file that names a
# return-to-receive command names a radio the card looks after, and then the
# pieces that command depends on must all be there.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../deploy/qft8-bridge-precheck.sh"
example="$here/../deploy/qft8-bridge.env.example"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
mkdir -p "$tmp/qft8"; printf '#!/bin/sh\n' > "$tmp/qft8/qFT8"; printf '#!/bin/sh\n' > "$tmp/benchprobe"
chmod 0755 "$tmp/qft8/qFT8" "$tmp/benchprobe"
printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=/dev/serial/by-id/x\nQFT8_CAT_BAUD=9600\nQFT8_RX_COMMAND=RX;\n' > "$tmp/good.env"
printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=\nQFT8_CAT_BAUD=9600\nQFT8_RX_COMMAND=RX;\n' > "$tmp/nodev.env"
printf 'QFT8_CAT_BAUD=9600\nQFT8_RX_COMMAND=RX;\n' > "$tmp/nodevkey.env"
printf 'QFT8_CAT_DEVICE=/dev/x\nQFT8_RX_COMMAND=RX;\n' > "$tmp/nobaud.env"
printf 'QFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=\nQFT8_RX_COMMAND=RX;\n' > "$tmp/emptybaud.env"
# No radio keys at all, and all of them empty.
printf 'QFT8_TX_VOLUME=70\nQFT8_BRIDGE_NAME=Link-705\n' > "$tmp/bare.env"
printf 'QFT8_TX_VOLUME=70\nQFT8_BRIDGE_NAME=Link-705\nQFT8_CAT_DEVICE=\nQFT8_CAT_BAUD=\nQFT8_RX_COMMAND=\nQFT8_SOUND_CARD=\n' > "$tmp/empty.env"
# A port, or a port and a baud, without a return-to-receive command.
printf 'QFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=9600\n' > "$tmp/norx.env"
printf 'QFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=\nQFT8_RX_COMMAND=\n' > "$tmp/emptyrx.env"
run() { env QFT8_ENV_FILE="${E:-$tmp/good.env}" QFT8_BENCHPROBE="${B:-$tmp/benchprobe}" QFT8_DIR="${D:-$tmp/qft8}" bash "$script" >"$tmp/out" 2>"$tmp/err"; }

run || fail "all present: refused: $(cat "$tmp/err")"
ok "passes when everything is in place"

for e in "$tmp/bare.env" "$tmp/empty.env" "$example"; do
  E="$e" run || fail "no radio keys ($(basename "$e")): refused: $(cat "$tmp/err")"
  E="$e" B="$tmp/no-benchprobe" run || fail "no radio keys ($(basename "$e")), no benchprobe: refused: $(cat "$tmp/err")"
  [ -s "$tmp/err" ] && fail "no radio keys ($(basename "$e")): said something: $(cat "$tmp/err")"
done
ok "starts with no radio keys, all of them empty, or the shipped example, benchprobe or not, and says nothing"

for e in norx emptyrx; do
  E="$tmp/$e.env" B="$tmp/no-benchprobe" run || fail "$e: a port without an RX command was not ignored: $(cat "$tmp/err")"
done
ok "a port or a baud without a return-to-receive command is ignored"

E="$tmp/nodev.env" run && fail "empty CAT device accepted"
grep -q 'QFT8_CAT_DEVICE is empty' "$tmp/err" || fail "empty CAT device: message does not name the field"
E="$tmp/nodevkey.env" run && fail "missing CAT device accepted"
grep -q 'QFT8_CAT_DEVICE is empty' "$tmp/err" || fail "missing CAT device: message does not name the field"
ok "with an RX command, refuses an empty or missing CAT device"

for c in "nobaud:QFT8_CAT_BAUD" "emptybaud:QFT8_CAT_BAUD"; do
  E="$tmp/${c%%:*}.env" run && fail "${c%%:*}: accepted"
  grep -q "${c##*:} is empty or missing" "$tmp/err" || fail "${c%%:*}: message does not name ${c##*:}"
done
ok "with an RX command, refuses a settings file without the baud rate"

ADVICE='/etc/link705/qft8-bridge.env (docs/pi-setup.md, "The radio the card looks after (by hand, for a TX-500MP)"), or empty QFT8_RX_COMMAND there if the card should send this radio nothing'
for e in nodev nobaud; do
  E="$tmp/$e.env" run && fail "$e: accepted"
  grep -q -F "$ADVICE" "$tmp/err" || fail "$e: the advice is not the settings file and docs/pi-setup.md: $(cat "$tmp/err")"
  grep -q 'Initialize' "$tmp/err" && fail "$e: still points at the hidden Initialize page: $(cat "$tmp/err")"
  grep -q 'Without it the radio is not returned to receive' "$tmp/err" || fail "$e: the reason is gone"
done
ok "a missing port or baud beside an RX command: the advice is to fill it in the settings file or empty the RX command, not the Initialize page"

B="$tmp/no-benchprobe" run && fail "missing benchprobe accepted"
grep -q 'make deploy' "$tmp/err" || fail "missing benchprobe: message does not say make deploy"
ok "with an RX command, refuses when benchprobe is not installed"

E="$tmp/missing.env" run && fail "missing settings file accepted"
grep -q 'make card-install' "$tmp/err" || fail "missing settings file: message does not say make card-install"
ok "refuses a missing settings file"

for e in good bare; do
  E="$tmp/$e.env" D="$tmp/no-qft8" run && fail "$e: missing qFT8 accepted"
  grep -q 'install qFT8 on the qFT8 page' "$tmp/err" || fail "$e: missing qFT8: message does not say install qFT8 on the qFT8 page: $(cat "$tmp/err")"
  grep -q 'make bridge-install' "$tmp/err" && fail "$e: missing qFT8: message still says make bridge-install"
done
ok "refuses when qFT8 is not installed, with or without radio keys"
