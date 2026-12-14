#!/usr/bin/env bash
# Checks of Tailscale's two units: link705-tailscaled.service (tailscaled from
# /opt/tailscale/current, its state in memory, filled from the card's copy at
# every start) and link705-tailscale-up.service (the one-time sign-in).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
d="$here/../deploy"
unit="$d/link705-tailscaled.service"
up="$d/link705-tailscale-up.service"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }
[ -f "$unit" ] || fail "no $unit"
[ -f "$up" ] || fail "no $up"
LIB=/usr/local/lib/link705

has "$unit" "After=link705-net.service network-online.target"
grep -E '^(Wants|Requires|BindsTo|Requisite)=.*network-online' "$unit" && fail "tailscaled's unit pulls network-online.target in"
grep -E '^Before=' "$unit" && fail "tailscaled's unit orders itself before something"
grep -E '^(Wants|Requires|BindsTo|Requisite)=' "$unit" && fail "tailscaled's unit pulls another unit in"
has "$unit" "TimeoutStartSec=30"
ok "tailscaled starts after the network and pulls nothing in; one that never says it is ready holds multi-user.target up for 30 s at most"

has "$unit" "RuntimeDirectory=tailscale link705-tailscale"
has "$unit" "RuntimeDirectoryMode=0700"
has "$unit" "ExecCondition=$LIB/tailscale may-run"
has "$unit" "ExecStartPre=$LIB/tailscale filter"
has "$unit" "ExecStartPre=$LIB/tailscale restore"
has "$unit" "ExecStart=/opt/tailscale/current/tailscaled --state=/run/link705-tailscale/tailscaled.state --statedir=/run/link705-tailscale --socket=/run/tailscale/tailscaled.sock"
has "$unit" "ExecStartPost=-$LIB/tailscale set-name"
has "$unit" "Restart=on-failure"
has "$unit" "RestartSec=5"
has "$unit" "WantedBy=multi-user.target"
[ "$(grep -c '^ExecStart=' "$unit")" -eq 1 ] || fail "tailscaled's unit has more than one ExecStart"
[ "$(grep -c '^ExecStartPre=' "$unit")" -eq 2 ] || fail "tailscaled's unit has another step before the start"
c=$(grep -n '^ExecCondition=' "$unit" | cut -d: -f1); f=$(grep -n -x "ExecStartPre=$LIB/tailscale filter" "$unit" | cut -d: -f1)
p=$(grep -n -x "ExecStartPre=$LIB/tailscale restore" "$unit" | cut -d: -f1); s=$(grep -n '^ExecStart=' "$unit" | cut -d: -f1)
[ "$c" -lt "$f" ] && [ "$f" -lt "$p" ] && [ "$p" -lt "$s" ] || fail "tailscaled's unit: the condition, the filter, the restore and the start are out of order"
ok "tailscaled: skipped unless may-run; the card's packet filter loaded first (a joined card without it does not start: no '-'); its state in /run, restored from the copy before the start; the name set after it (a failure ignored); restarted after a failure; enabled with the switch"

# tailscaled keeps its log files, and the key it sends them under, where
# TS_LOGS_DIR says. Without it, started on a card that is writable at that
# moment (the update starts it before the card is closed), it makes
# /var/lib/tailscale on the SD card and holds two files open there: the card
# cannot be made read-only again (seen on the bench, 2026-12-13).
has "$unit" "Environment=TS_LOGS_DIR=/run/link705-tailscale"
[ "$(grep -n -x 'Environment=TS_LOGS_DIR=/run/link705-tailscale' "$unit" | cut -d: -f1)" -gt "$(grep -n '^\[Service\]' "$unit" | cut -d: -f1)" ] || fail "tailscaled's unit: TS_LOGS_DIR is not in [Service]"
grep -q 'RuntimeDirectory=.*\blink705-tailscale\b' "$unit" || fail "tailscaled's unit: the directory TS_LOGS_DIR names is not one systemd makes for it"
ok "tailscaled keeps its log files in /run/link705-tailscale (memory), never on the SD card: a card that is writable when it starts can still be made read-only"

# Type=notify: tailscaled tells systemd when it is ready (Tailscale's own unit
# does the same), so set-name runs once its socket answers.
has "$unit" "Type=notify"
ok "tailscaled is Type=notify, so set-name runs once it is ready"

svc=$(grep -n '^\[Service\]' "$unit" | cut -d: -f1)
for l in StartLimitIntervalSec=120 StartLimitBurst=5; do
  has "$unit" "$l"
  [ "$(grep -n -x "$l" "$unit" | cut -d: -f1)" -lt "$svc" ] || fail "tailscaled's unit: $l is not in [Unit]"
done
ok "tailscaled is started at most five times in two minutes (a restore that keeps failing does not loop for ever)"

has "$up" "After=link705-tailscaled.service"
has "$up" "Type=oneshot"
has "$up" "ExecStart=$LIB/tailscale up"
has "$up" "TimeoutStartSec=660"
grep -q -E '^WantedBy=|^\[Install\]' "$up" && fail "the sign-in unit can be enabled"
grep -E '^(Wants|Requires|BindsTo|Requisite)=' "$up" && fail "the sign-in unit pulls another unit in"
ok "link705-tailscale-up: a oneshot running tailscale up, ended after 660 s, never enabled"
