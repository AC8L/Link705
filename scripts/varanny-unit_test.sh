#!/usr/bin/env bash
# Checks of Varanny's service unit, the units it must never run beside, and
# its settings file and ALSA file as installed.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
deploy="$here/../deploy"
unit="$deploy/link705-varanny.service"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }
LIB=/usr/local/lib/link705

has "$unit" "Conflicts=qft8-bridge.service link705d.service link705-tci.service link705-hamlib.service"
ok "starting Varanny stops the bridge, the emulator, TCI and Hamlib Streaming"

has "$unit" "User=link705"
has "$unit" "RuntimeDirectory=link705-varanny"
has "$unit" "RuntimeDirectoryPreserve=restart"
envs=$(grep '^EnvironmentFile=' "$unit" | tr '\n' '|')
[ "$envs" = "EnvironmentFile=/etc/link705/tci.env|EnvironmentFile=/etc/link705/varanny.env|" ] ||
  fail "the settings files are not tci.env then varanny.env: $envs"
pres=$(grep '^ExecStartPre=' "$unit" | tr '\n' '|')
[ "$pres" = "ExecStartPre=$LIB/varanny-precheck|ExecStartPre=-$LIB/varanny-run rx|" ] ||
  fail "ExecStartPre is not the precheck, then the return to receive (allowed to fail): $pres"
has "$unit" "ExecStart=$LIB/varanny-run"
[ "$(grep -c '^ExecStart=' "$unit")" -eq 1 ] || fail "more than one ExecStart"
has "$unit" "ExecStopPost=-$LIB/varanny-run rx"
grep '^ExecStopPost=' "$unit" | grep -q -v '^ExecStopPost=-' && fail "an ExecStopPost is not allowed to fail"
ok "as link705 with tci.env then varanny.env; the precheck first; the radio returned to receive before every start and after every stop"

has "$unit" "Restart=always"; has "$unit" "RestartSec=2"
has "$unit" "SuccessExitStatus=143 129 130"
ok "restarted after any exit; a stop by a signal is not a failure"

env_example="$deploy/varanny.env.example"
keys=$(grep -v '^#' "$env_example" | grep -v '^$' | tr '\n' '|')
[ "$keys" = "VARANNY_CALL=|VARANNY_PORT=8273|VARA_PORT=8300|VARANNY_RIG_PORT=4532|XARA_UI_PORT=8085|XARA_HF_BANDWIDTH=2300|XARA_DRIVE_DB=|XARA_REGISTERED=yes|" ] ||
  fail "varanny.env.example: $keys"
for k in VARANNY_CALL VARANNY_PORT VARA_PORT VARANNY_RIG_PORT XARA_UI_PORT XARA_HF_BANDWIDTH XARA_DRIVE_DB XARA_REGISTERED; do
  grep -q "^#   $k " "$env_example" || fail "varanny.env.example: $k is not explained"
done
ok "the settings file as shipped has no callsign and the defaults, each key explained"

asound="$deploy/varanny-asound.conf"
for dev in "link705_radio_a:ttable.0.0 1" "link705_radio_b:ttable.0.1 1"; do
  sed -n "/^pcm.${dev%%:*} {/,/^}/p" "$asound" | grep -qxF "    ${dev#*:}" || fail "varanny-asound.conf: ${dev%%:*} does not take ${dev#*:}"
done
[ "$(grep -c 'hw:CARD=DigirigZero,DEV=0' "$asound")" -eq 2 ] || fail "varanny-asound.conf: not both on the hat's sound card"
ok "the ALSA file: Radio A the hat's left channel, Radio B its right"
