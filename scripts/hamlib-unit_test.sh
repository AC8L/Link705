#!/usr/bin/env bash
# Checks of Hamlib Streaming's service unit and its settings file as shipped.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
deploy="$here/../deploy"
unit="$deploy/link705-hamlib.service"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }
LIB=/usr/local/lib/link705

has "$unit" "Conflicts=qft8-bridge.service link705d.service link705-tci.service link705-varanny.service"
for u in qft8-bridge link705d link705-tci link705-varanny; do
  grep '^Conflicts=' "$deploy/$u.service" | tr '= ' '\n\n' | grep -qxF link705-hamlib.service || fail "$u.service does not name link705-hamlib.service in Conflicts="
done
ok "starting Hamlib Streaming stops the bridge, the emulator, TCI and Varanny, and starting any of them stops it"

has "$unit" "User=link705"
has "$unit" "RuntimeDirectory=link705-hamlib"
has "$unit" "RuntimeDirectoryPreserve=restart"
has "$unit" "EnvironmentFile=/etc/link705/hamlib.env"
[ "$(grep -c '^EnvironmentFile=' "$unit")" -eq 1 ] || fail "more than one EnvironmentFile"
pres=$(grep '^ExecStartPre=' "$unit" | tr '\n' '|')
[ "$pres" = "ExecStartPre=$LIB/hamlib-precheck|ExecStartPre=-$LIB/hamlib-run rx|" ] ||
  fail "ExecStartPre is not the precheck, then the return to receive (allowed to fail): $pres"
has "$unit" "ExecStart=$LIB/hamlib-run"
[ "$(grep -c '^ExecStart=' "$unit")" -eq 1 ] || fail "more than one ExecStart"
has "$unit" "ExecStopPost=-$LIB/hamlib-run rx"
grep '^ExecStopPost=' "$unit" | grep -q -v '^ExecStopPost=-' && fail "an ExecStopPost is not allowed to fail"
ok "as link705 with hamlib.env; the precheck first; the radio returned to receive before every start and after every stop"

has "$unit" "Restart=always"; has "$unit" "RestartSec=2"
has "$unit" "SuccessExitStatus=143 129 130"; has "$unit" "TimeoutStopSec=30"
has "$unit" "WantedBy=multi-user.target"
ok "restarted after any exit; a stop by a signal is not a failure"

env_example="$deploy/hamlib.env.example"
keys=$(grep -v '^#' "$env_example" | grep -v '^$' | tr '\n' '|')
[ "$keys" = "HAMLIB_PORT=4532|HAMLIB_BIND=|HAMLIB_MAX_TX_SECONDS=180|" ] || fail "hamlib.env.example: $keys"
for k in HAMLIB_PORT HAMLIB_BIND HAMLIB_MAX_TX_SECONDS; do
  grep -q "^#   $k " "$env_example" || fail "hamlib.env.example: $k is not explained"
done
ok "the settings file as shipped: the defaults, each key explained"
