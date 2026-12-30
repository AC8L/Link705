#!/usr/bin/env bash
# Checks of the units of the TCIBridge beta: the drop-in that makes
# link705-tci.service start TCIBridge, the unit that installs it, and the
# pair that keeps its settings on the card.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
deploy="$here/../deploy"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }
LIB=/usr/local/lib/link705
lines() { grep -v -e '^#' -e '^$' "$1"; }

d="$deploy/link705-tci-tcibridge.conf"
[ -f "$d" ] || fail "deploy/link705-tci-tcibridge.conf is missing"
want="[Unit]
Wants=link705-tcibridge-save.path
[Service]
ExecStartPre=
ExecStartPre=$LIB/tcibridge-run check
ExecStartPre=-$LIB/tcibridge-run rx
ExecStart=
ExecStart=$LIB/tcibridge-run
ExecStopPost=
ExecStopPost=-$LIB/tcibridge-run rx"
[ "$(lines "$d")" = "$want" ] || fail "the drop-in is not as designed: $(lines "$d" | tr '\n' '|')"
ok "the drop-in clears the unit's three lists and names tcibridge-run: the check first and alone able to stop a start, the return to receive before every start and after every stop"

# What the drop-in relies on in the unit, and must not undo.
u="$deploy/link705-tci.service"
for l in "User=link705" "RuntimeDirectory=link705-tci" "RuntimeDirectoryPreserve=restart" "EnvironmentFile=/etc/link705/tci.env" \
         "Restart=always" "Conflicts=qft8-bridge.service link705d.service link705-varanny.service link705-hamlib.service"; do has "$u" "$l"; done
grep -q -E '^(User|Group|RuntimeDirectory|EnvironmentFile|Restart|Conflicts|BindPaths|BindReadOnlyPaths)' "$d" && fail "the drop-in sets what the unit already sets, or a mount"
grep -q -E '^Exec[A-Za-z]*=[-@:!]*\+' "$d" && fail "the drop-in runs a command with full rights"
ok "it runs as the unit's user with the unit's settings and folder, with no mount and no command of root's"

f="$deploy/link705-tcibridge-fetch.service"
has "$f" "Type=oneshot"; has "$f" "ExecStart=$LIB/tcibridge run-install"; has "$f" "After=link705-net.service"
grep -q '^\[Install\]' "$f" && fail "the fetch unit can be enabled"
ok "the install runs as a oneshot unit that nothing enables"

p="$deploy/link705-tcibridge-save.path"; s="$deploy/link705-tcibridge-save.service"
has "$p" "PathChanged=/run/link705-tci/tcibridge/config.json"
has "$p" "PartOf=link705-tci.service"
grep -q '^\[Install\]' "$p" && fail "the path unit can be enabled: only the drop-in may want it"
has "$s" "Type=oneshot"; has "$s" "ExecStart=$LIB/tcibridge save"
grep -q '^User=' "$s" && fail "the save unit is not root's"
ok "a change of TCIBridge's settings starts the save, only while TCI runs with the drop-in"
echo "all tcibridge-unit tests passed"
