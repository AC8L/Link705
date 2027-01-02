#!/usr/bin/env bash
# Checks of the TCI server's service unit, the units it must never run
# beside, and its settings file as installed.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
deploy="$here/../deploy"
unit="$deploy/link705-tci.service"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }
LIB=/usr/local/lib/link705

has "$unit" "Conflicts=qft8-bridge.service link705d.service link705-varanny.service link705-hamlib.service"
has "$deploy/qft8-bridge.service" "Conflicts=link705d.service link705-tci.service link705-varanny.service link705-hamlib.service"
has "$deploy/link705d.service" "Conflicts=link705-tci.service link705-varanny.service link705-hamlib.service"
ok "TCI, the bridge and the emulator each stop the others, Varanny and Hamlib Streaming too, when started"

has "$unit" "User=link705"
has "$unit" "RuntimeDirectory=link705-tci"
has "$unit" "RuntimeDirectoryPreserve=restart"
has "$unit" "EnvironmentFile=/etc/link705/tci.env"
first_pre=$(grep -n '^ExecStartPre=' "$unit" | head -1)
[[ "${first_pre#*:}" == "ExecStartPre=$LIB/tci-precheck" ]] || fail "the precheck is not the first ExecStartPre: ${first_pre#*:}"
grep '^ExecStartPre=' "$unit" | grep -v -x -F "ExecStartPre=$LIB/tci-precheck" | grep -q -v '^ExecStartPre=-' &&
  fail "an ExecStartPre other than the precheck can stop the start"
has "$unit" "ExecStartPre=-$LIB/tci-run rx"
has "$unit" "ExecStart=$LIB/tci-run"
has "$unit" "ExecStopPost=-$LIB/tci-run rx"
grep '^ExecStopPost=' "$unit" | grep -q -v '^ExecStopPost=-' && fail "an ExecStopPost is not allowed to fail"
ok "as link705 with tci.env; the precheck first; the radio returned to receive before every start and after every stop"

has "$unit" "Restart=always"; has "$unit" "RestartSec=2"
has "$unit" "SuccessExitStatus=143 129 130"
ok "restarted after any exit; a stop by a signal is not a failure"

# Port 58080 opens the Radio tab (tci-page), while this unit is on and with
# either TCI server. Wants=, not Requires=: a redirector that fails stops no TCI.
page="$deploy/link705-tci-page.service"
has "$unit" "Wants=link705-tci-page.service"
has "$page" "PartOf=link705-tci.service"; has "$page" "After=link705-tci.service"
has "$page" "StartLimitIntervalSec=0"
has "$page" "User=link705"; has "$page" "NoNewPrivileges=yes"
has "$page" "ExecStart=$LIB/tci-page"; has "$page" "Restart=always"
grep -q '^\[Install\]' "$page" && fail "link705-tci-page.service can be enabled"
ok "the redirector is wanted by the TCI unit, stopped and restarted with it, starts after it, and is not enabled"

env_example="$deploy/tci.env.example"
keys=$(grep -v '^#' "$env_example" | grep -v '^$' | tr '\n' '|')
[ "$keys" = "TCI_PORT=40001|TCI_MAX_TX_SECONDS=180|TCI_TX_BUFFER_MS=300|RIGCTLD_PORT=4532|" ] || fail "tci.env.example: $keys"
has "$env_example" "TCI_PORT=40001"
has "$env_example" "TCI_MAX_TX_SECONDS=180"
has "$env_example" "TCI_TX_BUFFER_MS=300"
ok "the settings file as shipped has the server's own four keys with their defaults, and no radio key"
