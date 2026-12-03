#!/usr/bin/env bash
# Checks of the udev rule and the unit that put the card's default sound
# levels in force when a USB sound device appears (at boot or when plugged
# in): deploy/link705-sound-defaults.rules and
# deploy/link705-sound-defaults.service. The rule must match a USB sound
# card's control device only; the unit must run after ALSA's own restore,
# run the installed bridge-levels, and never fail a boot.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rules="$here/../deploy/link705-sound-defaults.rules"
unit="$here/../deploy/link705-sound-defaults.service"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
[ -f "$rules" ] || fail "no $rules"
[ -f "$unit" ] || fail "no $unit"
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }

# The rule: its one line that is not a comment.
body=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$rules")
[ "$(printf '%s\n' "$body" | wc -l | tr -d ' ')" = 1 ] || fail "the rule file holds more than one rule: $body"
for m in 'ACTION=="add"' 'SUBSYSTEM=="sound"' 'KERNEL=="controlC*"' 'SUBSYSTEMS=="usb"'; do
  case ",$(printf '%s' "$body" | tr -d ' ')," in *",$m,"*) ;; *) fail "the rule does not match $m: $body" ;; esac
done
case "$body" in *'ENV{SYSTEMD_WANTS}+="link705-sound-defaults.service"'*) ;; *) fail "the rule does not start the unit through systemd: $body" ;; esac
case "$body" in *'TAG+="systemd"'*) ;; *) fail "the rule does not tag the device for systemd: $body" ;; esac
case "$body" in *RUN*) fail "the rule runs a program itself: $body" ;; esac
ok "the rule: on the add of a sound card's control device under a USB device only, it asks systemd for the unit (no RUN of its own)"

has "$unit" "Type=oneshot"
has "$unit" "ExecStart=-/usr/local/lib/link705/bridge-levels"
[ "$(grep -c '^Exec' "$unit")" = 1 ] || fail "the unit runs more than bridge-levels"
grep -q '^RemainAfterExit=yes' "$unit" && fail "the unit stays active: a device plugged in later would not start it again"
grep -q '^User=' "$unit" && fail "the unit does not run as root"
ok "the unit: a oneshot that runs the installed bridge-levels as root, and is started again for every device"

after=$(sed -n 's/^After=//p' "$unit" | tr ' ' '\n')
grep -qx 'alsa-restore.service' <<< "$after" || fail "the unit is not ordered after alsa-restore.service"
grep -qx 'alsa-state.service' <<< "$after" || fail "the unit is not ordered after alsa-state.service"
grep -q -E '^(Requires|BindsTo|Requisite|Before|RequiredBy)=' "$unit" && fail "the unit holds up or binds something: $(grep -E '^(Requires|BindsTo|Requisite|Before|RequiredBy)=' "$unit")"
has "$unit" "WantedBy=sound.target"
ok "the unit comes after ALSA's own restore (alsa-restore.service, alsa-state.service), is wanted by sound.target, and requires nothing"

t=$(sed -n 's/^TimeoutStartSec=//p' "$unit")
case "$t" in ''|*[!0-9]*) fail "the unit has no TimeoutStartSec in seconds" ;; esac
[ "$t" -le 60 ] || fail "TimeoutStartSec=$t is above a minute"
ok "a failure (the - before the command), a hang (TimeoutStartSec=$t) or a missing device cannot fail a boot"
