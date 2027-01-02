#!/usr/bin/env bash
# Checks of the units of the TCIBridge beta: the drop-in that makes
# link705-tci.service start TCIBridge and the pair that keeps its settings on
# the card. No unit installs it: it comes with the card's software.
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
Requires=link705-tcibridge-page.service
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

# TCIBridge's own page answers the card itself only: a unit of root's loads
# one packet filter table before the TCI unit starts, and the TCI unit
# requires it while TCIBridge is the server.
f="$deploy/link705-tcibridge-page.service"; n="$deploy/tcibridge-page.nft"
[ -f "$f" ] || fail "deploy/link705-tcibridge-page.service is missing"
[ -f "$n" ] || fail "deploy/tcibridge-page.nft is missing"
want="[Unit]
Description=Link-705: TCIBridge's own page (port 58081) answers the card itself only
PartOf=link705-tci.service
Before=link705-tci.service
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /usr/local/share/link705/tcibridge-page.nft
ExecStop=-/usr/sbin/nft delete table inet link705_tcibridge"
[ "$(lines "$f")" = "$want" ] || fail "the page's unit is not as designed: $(lines "$f" | tr '\n' '|')"
grep -q '^\[Install\]' "$f" && fail "link705-tcibridge-page.service can be enabled"
grep -q '^Requires=link705-tcibridge-page.service$' "$u" && fail "the card's own TCI server requires TCIBridge's rule"
ok "the page's unit: root loads the rule before the TCI unit starts and deletes it after; required by the TCI unit with TCIBridge only (no rule, no TCIBridge), stopped and restarted with it, never enabled"
want='table inet link705_tcibridge
delete table inet link705_tcibridge
table inet link705_tcibridge {
	chain input {
		type filter hook input priority filter; policy accept;
		iifname != "lo" tcp dport 58081 drop
	}
}'
[ "$(lines "$n")" = "$want" ] || fail "the page's rule is not as designed: $(lines "$n" | tr '\n' '|')"
ok "the page's rule: the table link705_tcibridge, replaced whole at each load, drops TCP to port 58081 that does not come through lo"

[ ! -e "$deploy/link705-tcibridge-fetch.service" ] || fail "deploy/link705-tcibridge-fetch.service is still there"
ok "there is no unit that downloads TCIBridge"

p="$deploy/link705-tcibridge-save.path"; s="$deploy/link705-tcibridge-save.service"
has "$p" "PathChanged=/run/link705-tci/tcibridge/config.json"
has "$p" "PartOf=link705-tci.service"
grep -q '^\[Install\]' "$p" && fail "the path unit can be enabled: only the drop-in may want it"
has "$s" "Type=oneshot"; has "$s" "ExecStart=$LIB/tcibridge save"
grep -q '^User=' "$s" && fail "the save unit is not root's"
ok "a change of TCIBridge's settings starts the save, only while TCI runs with the drop-in"
echo "all tcibridge-unit tests passed"
