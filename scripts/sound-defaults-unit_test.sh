#!/usr/bin/env bash
# Checks of the udev rule and the unit that put the card's default sound
# levels in force when a USB sound device appears (at boot or when plugged
# in): deploy/link705-sound-defaults.rules and
# deploy/link705-sound-defaults.service. The rules must match a USB sound
# card's control device, or the Digirig Zero hat's, only; the unit must run after ALSA's own restore,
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

# The rules: two lines that are not comments, one for a USB sound card, one
# for the Digirig Zero hat's sound card (not USB, id DigirigZero).
body=$(grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$rules")
[ "$(printf '%s\n' "$body" | wc -l | tr -d ' ')" = 2 ] || fail "the rule file does not hold two rules: $body"
check_rule() {
  local line=$1 m
  shift
  for m in 'ACTION=="add"' 'SUBSYSTEM=="sound"' 'KERNEL=="controlC*"' "$@"; do
    case ",$(printf '%s' "$line" | tr -d ' ')," in *",$m,"*) ;; *) fail "the rule does not match $m: $line" ;; esac
  done
  case "$line" in *'ENV{SYSTEMD_WANTS}+="link705-sound-defaults.service"'*) ;; *) fail "the rule does not start the unit through systemd: $line" ;; esac
  case "$line" in *'TAG+="systemd"'*) ;; *) fail "the rule does not tag the device for systemd: $line" ;; esac
  case "$line" in *RUN*) fail "the rule runs a program itself: $line" ;; esac
}
check_rule "$(printf '%s\n' "$body" | sed -n 1p)" 'SUBSYSTEMS=="usb"'
check_rule "$(printf '%s\n' "$body" | sed -n 2p)" 'ATTRS{id}=="DigirigZero"'
ok "the rules: on the add of a sound card's control device under a USB device, or of the Digirig Zero hat's card, they ask systemd for the unit (no RUN of their own)"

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
