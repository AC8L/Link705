#!/usr/bin/env bash
# Checks of deploy/link705-hat-boot.service: the boot step that finds a
# Digirig Zero whose EEPROM is blank (deploy/helpers/hat-boot.py). It must run
# the installed helper as root, once per boot, before everything that uses
# the hat (the bridge, the IC-705 emulator, the TCI server, the sound levels,
# an update's resume, the first boot, the pages), after the boot partition
# and i2c-dev, and never fail or hang a boot.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
unit="$here/../deploy/link705-hat-boot.service"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
[ -f "$unit" ] || fail "no $unit"
has() { grep -qxF -- "$2" "$1" || fail "$(basename "$1") is missing the line: $2"; }

has "$unit" "Type=oneshot"
has "$unit" "ExecStart=-/usr/local/lib/link705/hat-boot boot"
[ "$(grep -c '^Exec' "$unit")" = 1 ] || fail "the unit runs more than hat-boot boot"
grep -q '^User=' "$unit" && fail "the unit does not run as root"
has "$unit" "WantedBy=multi-user.target"
ok "the unit: a oneshot that runs the installed hat-boot as root, wanted at every boot"

after=$(sed -n 's/^After=//p' "$unit" | tr ' ' '\n')
for u in local-fs.target systemd-modules-load.service; do
  grep -qx "$u" <<< "$after" || fail "the unit is not ordered after $u"
done
before=$(sed -n 's/^Before=//p' "$unit" | tr ' ' '\n')
for u in qft8-bridge.service link705d.service link705-tci.service link705-varanny.service link705-hamlib.service link705-sound-defaults.service \
  link705-update-resume.service link705-firstboot.service link705-web.service; do
  grep -qx "$u" <<< "$before" || fail "the unit is not ordered before $u"
done
grep -q -E '^(Requires|BindsTo|Requisite|RequiredBy)=' "$unit" && fail "the unit binds something: $(grep -E '^(Requires|BindsTo|Requisite|RequiredBy)=' "$unit")"
ok "the unit comes after the file systems and i2c-dev, before every user of the hat, and binds nothing"

t=$(sed -n 's/^TimeoutStartSec=//p' "$unit")
case "$t" in ''|*[!0-9]*) fail "the unit has no TimeoutStartSec in seconds" ;; esac
[ "$t" -le 60 ] || fail "TimeoutStartSec=$t is above a minute"
ok "a failure (the - before the command) or a hang (TimeoutStartSec=$t) cannot fail a boot"
