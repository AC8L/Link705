#!/usr/bin/env bash
# Tests for deploy/helpers/tcibridge.sh: the choice between the card's own TCI
# server and TCIBridge (beta), the keeping of TCIBridge's settings and the
# factory reset's part. No test touches the network or a radio: systemctl and
# set-mode are fakes.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/tcibridge.sh"
# The physical path: radio-config follows no link on the way to a file.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "$tmp"' EXIT
[ -f "$script" ] || fail "deploy/helpers/tcibridge.sh is missing"

root="$tmp/root"; run_dir="$tmp/run"; lib="$tmp/lib"
bindir="$root/usr/local/bin"; bridge="$bindir/tci-bridge"
troot="$root/opt/link705-tcibridge"; staging="$root/var/lib/link705/staging-tcibridge"
pins="$root/usr/local/share/link705"
dropdir="$root/etc/systemd/system/link705-tci.service.d"; dropin="$dropdir/tcibridge.conf"
saved="$root/etc/link705/radio.json"; old="$root/etc/link705/tcibridge.json"; running="$tmp/tci-run/tcibridge/config.json"
wants="$root/etc/systemd/system/multi-user.target.wants"

mkdir -p "$tmp/bin" "$lib/hamlib" "$pins" "$root/etc/link705" "$root/etc/systemd/system" "$root/var/lib/link705" "$root/opt" "$bindir"
cp "$repo/deploy/helpers/card-lib.sh" "$lib/card-lib.sh"
cp "$repo/deploy/helpers/radio-config.py" "$lib/radio-config"
cp "$repo/deploy/helpers/tcibridge-run.sh" "$lib/tcibridge-run"
# The card's own Hamlib, which TCIBridge is run with.
for f in rigctl rigctld; do printf '#!/bin/sh\nexit 0\n' > "$lib/hamlib/$f"; done
chmod 755 "$lib"/* "$lib/hamlib"/*
cp "$repo/deploy/link705-tci-tcibridge.conf" "$pins/link705-tci-tcibridge.conf"
echo ro > "$tmp/opts"

# set-mode: logs how it was called: its argument, the locks it was told are
# held, whether the card was open, whether the drop-in was in place.
cat > "$lib/set-mode" <<F
#!/bin/sh
echo "set-mode \$* radio_held=\${LINK705_RADIO_HELD:-} card_held=\${LINK705_CARD_HELD:-} card=\$(cat "$tmp/opts") dropin=\$([ -f "$dropin" ] && echo yes || echo no)" >> "$tmp/calls"
[ -e "$tmp/set-mode-fails" ] && { echo "set-mode: the TCI server cannot be started; nothing was changed" >&2; exit 1; }
echo active > "$tmp/active.link705-tci"
exit 0
F
chmod 755 "$lib/set-mode"
cat > "$tmp/bin/systemctl" <<F
#!/bin/sh
echo "systemctl \$* card=\$(cat "$tmp/opts") dropin=\$([ -f "$dropin" ] && echo yes || echo no)" >> "$tmp/calls"
[ "\$*" = "stop link705-tci" ] && [ -e "$tmp/stop-fails" ] && exit 1
[ "\$1" = daemon-reload ] && [ -e "$tmp/reload-fails" ] && exit 1
exit 0
F
cat > "$tmp/bin/flock" <<F
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 7") [ -e "$tmp/own-busy" ] && exit 1 ;; *" 8") [ -e "$tmp/radio-busy" ] && exit 1; [ -e "$tmp/while-waiting" ] && . "$tmp/while-waiting" ;; esac
exit 0
F
cat > "$tmp/bin/mount" <<F
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) [ -e "$tmp/ro-fails" ] && exit 1; echo ro > "$tmp/opts" ;; esac
exit 0
F
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
chmod 755 "$tmp/bin"/*

# program: the card's software's tci-bridge, where the installer puts it.
program() { printf '#!/bin/sh\necho bridge\n' > "$bridge"; chmod 755 "$bridge"; }

tb() { : > "$tmp/calls"; env PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$lib" \
  TCIBRIDGE_HOME="$bindir" TCIBRIDGE_RUN="$tmp/tci-run" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
calls() { grep -v '^flock' "$tmp/calls" 2>/dev/null | sed -e "s| card=.*||" | tr '\n' '|'; }
raw() { tr '\n' '|' < "$tmp/calls" 2>/dev/null; }
tci_on() { mkdir -p "$wants"; ln -sfn /etc/systemd/system/link705-tci.service "$wants/link705-tci.service"; }
tci_off() { rm -f "$wants/link705-tci.service"; }
wipe() { rm -rf "$troot" "$dropdir" "$saved" "$old" "$staging" "$run_dir" "$tmp/tci-run" "$tmp"/*-fails "$tmp"/*-busy; echo ro > "$tmp/opts"; tci_off; program; }
# snapshot: everything under the made-up root, with what each file holds.
snapshot() { find "$root" | sort; find "$root" -type f -exec cksum {} + | sort; }

# --- usage

wipe
for a in "" "install" "reset now" "use" "use-other"; do
  # shellcheck disable=SC2086
  tb $a; [ $? -eq 2 ] || fail "usage '$a': not exit 2"
  [ ! -s "$tmp/calls" ] || fail "usage '$a': did something: $(raw)"
done
ok "wrong use is exit 2 and does nothing"

# --- the download is gone

# A card with something of everything, so that a change would show.
wipe; mkdir -p "$dropdir" "$troot/1.0.6-link705.1" "$staging"
cp "$pins/link705-tci-tcibridge.conf" "$dropin"; : > "$troot/1.0.6-link705.1/tci-bridge"; : > "$staging/left"
before=$(snapshot)
for a in start-install run-install remove; do
  tb "$a"; rc=$?
  [ "$rc" -eq 2 ] || fail "$a: exit $rc, not 2"
  grep -q -x -F "usage: tcibridge use-link705|use-tcibridge|save|reset" "$tmp/err" || fail "$a: said $(cat "$tmp/err")"
  [ ! -s "$tmp/calls" ] || fail "$a: did something: $(raw)"
  [ "$(snapshot)" = "$before" ] && [ ! -e "$run_dir" ] || fail "$a: something changed"
done
ok "start-install, run-install and remove are no longer actions: usage, exit 2, nothing changed"

# --- use-tcibridge, use-link705

wipe; tci_on
missing="tcibridge: TCIBridge's program is missing: run the installer"
chmod 644 "$bridge"
tb use-tcibridge; rc=$?
[ "$rc" -eq 1 ] && [ "$(cat "$tmp/err")" = "$missing" ] || fail "use-tcibridge, the program not executable: exit $rc, said $(cat "$tmp/err")"
rm "$bridge"
tb use-tcibridge; rc=$?
[ "$rc" -eq 1 ] && [ "$(cat "$tmp/err")" = "$missing" ] || fail "use-tcibridge, no program: exit $rc, said $(cat "$tmp/err")"
[ ! -e "$dropin" ] || fail "use-tcibridge, no program: the drop-in was written"
grep -q "mount\|systemctl\|set-mode" "$tmp/calls" && fail "use-tcibridge, no program: did something: $(raw)"
ok "use-tcibridge without the program is exit 1, said, and does nothing"

program
# On the card nothing names the program's folder (sudo resets the environment).
env -u TCIBRIDGE_HOME PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$lib" \
  bash -x "$script" reset >"$tmp/out" 2>"$tmp/err" || fail "reset, traced: $(cat "$tmp/err")"
grep -q -x -F "+ program=/usr/local/bin/tci-bridge" "$tmp/err" || fail "the program is not looked for in /usr/local/bin"
ok "the program is looked for in /usr/local/bin"

tci_on
tb use-tcibridge || fail "use-tcibridge: exit $?: $(cat "$tmp/err")"
cmp -s "$dropin" "$pins/link705-tci-tcibridge.conf" || fail "use-tcibridge: the drop-in is not the shipped one"
[ "$(calls)" = "mount -o remount,rw /|systemctl stop link705-tci|systemctl daemon-reload|mount -o remount,ro /|set-mode tci radio_held=1 card_held=|" ] || fail "use-tcibridge: $(calls)"
grep -q -x "systemctl stop link705-tci card=rw dropin=no" "$tmp/calls" || fail "use-tcibridge: the unit was not stopped before the drop-in was written: $(raw)"
grep -q -x "systemctl daemon-reload card=rw dropin=yes" "$tmp/calls" || fail "use-tcibridge: no reload after the drop-in: $(raw)"
grep -q -x "set-mode tci radio_held=1 card_held= card=ro dropin=yes" "$tmp/calls" || fail "use-tcibridge: set-mode: $(raw)"
grep -q "^flock -n 8" "$tmp/calls" || fail "use-tcibridge: the radio lock was not taken"
ok "use-tcibridge with TCI on: the unit stopped first (the going server returns its radio to receive), the drop-in written, systemd told, TCI switched on again by set-mode"

mv "$lib/hamlib/rigctld" "$tmp/rigctld-away"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, no card's Hamlib: not exit 1"
[ "$(cat "$tmp/err")" = "tcibridge: the card's Hamlib is missing: run the installer" ] || fail "use-tcibridge, no card's Hamlib: said $(cat "$tmp/err")"
grep -q "mount\|systemctl\|set-mode" "$tmp/calls" && fail "use-tcibridge, no card's Hamlib: did something: $(raw)"
mv "$tmp/rigctld-away" "$lib/hamlib/rigctld"
ok "use-tcibridge with the program there and the card's Hamlib missing says that, and does nothing"

tb use-tcibridge || fail "use-tcibridge again: exit $?"
grep -q "mount\|systemctl stop\|set-mode" "$tmp/calls" && fail "use-tcibridge again: did something: $(raw)"
ok "use-tcibridge when it is chosen already does nothing"

tb use-link705 || fail "use-link705: exit $?: $(cat "$tmp/err")"
[ ! -e "$dropin" ] && [ ! -d "$dropdir" ] || fail "use-link705: the drop-in or its folder is left"
[ "$(calls)" = "mount -o remount,rw /|systemctl stop link705-tci|systemctl daemon-reload|mount -o remount,ro /|set-mode tci radio_held=1 card_held=|" ] || fail "use-link705: $(calls)"
grep -q -x "systemctl stop link705-tci card=rw dropin=yes" "$tmp/calls" || fail "use-link705: the unit was not stopped while the drop-in was still there: $(raw)"
grep -q -x "set-mode tci radio_held=1 card_held= card=ro dropin=no" "$tmp/calls" || fail "use-link705: set-mode: $(raw)"
tb use-link705 || fail "use-link705 again: exit $?"
grep -q "mount\|systemctl\|set-mode" "$tmp/calls" && fail "use-link705 again: did something: $(raw)"
ok "use-link705 with TCI on: stop, the drop-in removed, reload, set-mode tci; nothing when it is so already"

tci_off
tb use-tcibridge || fail "use-tcibridge, TCI off: exit $?"
[ -f "$dropin" ] || fail "use-tcibridge, TCI off: no drop-in"
[ "$(calls)" = "mount -o remount,rw /|systemctl daemon-reload|mount -o remount,ro /|" ] || fail "use-tcibridge, TCI off: $(calls)"
tb use-link705 || fail "use-link705, TCI off: exit $?"
[ "$(calls)" = "mount -o remount,rw /|systemctl daemon-reload|mount -o remount,ro /|" ] || fail "use-link705, TCI off: $(calls)"
ok "with TCI off the choice is only written: nothing is stopped or started"

tci_on; : > "$tmp/radio-busy"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, radio busy: not exit 1"
[ ! -e "$dropin" ] || fail "use-tcibridge, radio busy: changed"
rm "$tmp/radio-busy"; : > "$tmp/own-busy"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, another action running: not exit 1"
[ ! -e "$dropin" ] || fail "use-tcibridge, another action running: changed"
rm "$tmp/own-busy"; : > "$tmp/stop-fails"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, stop fails: not exit 1"
[ ! -e "$dropin" ] || fail "use-tcibridge, stop fails: the drop-in was written all the same"
[ "$(cat "$tmp/opts")" = ro ] || fail "use-tcibridge, stop fails: the card was left writable"
rm "$tmp/stop-fails"; : > "$tmp/set-mode-fails"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, set-mode fails: not exit 1"
[ -f "$dropin" ] || fail "use-tcibridge, set-mode fails: the choice was not kept"
grep -q "set-mode: the TCI server cannot be started" "$tmp/err" || fail "use-tcibridge, set-mode fails: its words are lost: $(cat "$tmp/err")"
grep -q -x "systemctl start --no-block link705-tci card=ro dropin=yes" "$tmp/calls" || fail "use-tcibridge, set-mode fails: the unit was not started for its state to show: $(raw)"
rm "$tmp/set-mode-fails"
ok "a busy radio lock, another TCIBridge action and a server that cannot be stopped change nothing; a switch-on that fails is said and the unit is started so that the pages show its state"

# --- save

wipe; tci_on; tb use-tcibridge || fail "setup: use-tcibridge"
mkdir -p "$(dirname "$running")"
# his: his config.json for the TX-500MP as he writes it, at this baud rate.
his() { printf '{\n  "rig_model": 2060,\n  "rig_name": "Lab599 TX-500MP",\n  "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_B",\n  "baud_rate": %s,\n  "ptt_type": "RIG",\n  "audio_device": "DigirigZero (plughw:DigirigZero,0)",\n  "rigctld_port": 4532\n}\n' "$1" > "$running"; }
his 9600
tb save || fail "save: exit $?: $(cat "$tmp/err")"
printf '{\n  "rig_model": 2060,\n  "rig_name": "Lab599 TX-500MP",\n  "serial_port": "/dev/ttySC1",\n  "baud_rate": 9600,\n  "ptt_type": "RIG",\n  "audio_device": "DigirigZero"\n}\n' > "$tmp/want.json"
cmp -s "$saved" "$tmp/want.json" || fail "save: $(cat "$saved")"
[ "$(calls)" = "mount -o remount,rw /|mount -o remount,ro /|" ] || fail "save: $(calls)"
[ "$(stat -c %a "$saved" 2>/dev/null || stat -f %Lp "$saved")" = 644 ] || fail "save: the saved file's mode"
tb save || fail "save, unchanged: exit $?"
grep -q mount "$tmp/calls" && fail "save, unchanged: the card was opened"
his 19200
tb save || fail "save, a change: exit $?"
grep -q '"baud_rate": 19200,' "$saved" || fail "save, a change: $(cat "$saved")"
[ ! -e "$old" ] || fail "save: tcibridge.json was written"
ok "save keeps the radio set on TCIBridge's page as the card's saved radio, in the card's names, and opens the card only for a change"

# The settings are read under the radio lock, which is waited for: what
# changed until then counts.
his 9600; cp "$running" "$tmp/later"; his 4800
echo "cp '$tmp/later' '$running'" > "$tmp/while-waiting"
tb save || fail "save, changed while waiting: exit $?: $(cat "$tmp/err")"
[ "$(grep '^flock.* [78]$' "$tmp/calls" | tr '\n' '|')" = "flock -w 30 7|flock -w 120 8|" ] || fail "save: the locks: $(raw)"
cmp -s "$saved" "$tmp/want.json" || fail "save, changed while waiting: $(cat "$saved")"
his 4800
echo "rm -f '$dropin'" > "$tmp/while-waiting"
cp "$dropin" "$tmp/dropin-kept"
tb save || fail "save, another server chosen while waiting: exit $?"
cmp -s "$saved" "$tmp/want.json" || fail "save, another server chosen while waiting: saved all the same"
rm "$tmp/while-waiting"; cp "$tmp/dropin-kept" "$dropin"; : > "$tmp/radio-busy"
tb save; [ $? -eq 1 ] || fail "save, radio busy: not exit 1"
cmp -s "$saved" "$tmp/want.json" || fail "save, radio busy: the saved file changed"
grep -q mount "$tmp/calls" && fail "save, radio busy: the card was opened"
rm "$tmp/radio-busy"
ok "save waits for the radio lock and reads TCIBridge's settings and the choice under it; a lock that stays busy changes nothing"

# What the Radio tab cannot make: no port and the sound left on Auto-detect.
printf '{"rig_model": 1, "rig_name": "Hamlib Dummy", "serial_port": "", "baud_rate": 38400, "ptt_type": "RIG", "audio_device": "", "rigctld_port": 4532}' > "$running"
tb save || fail "save, no port and no sound: exit $?: $(cat "$tmp/err")"
[ "$(tr -d '\n' < "$saved")" = '{  "rig_model": 1,  "rig_name": "Hamlib Dummy",  "serial_port": "",  "baud_rate": 38400,  "ptt_type": "RIG",  "audio_device": ""}' ] || fail "save, no port and no sound: $(cat "$saved")"
ok "a save with no port and no sound device is kept as it is"

# The settings of a start with no radio saved name none: nothing to keep.
printf '{\n  "rigctld_port": 4532\n}\n' > "$running"; printf '{"rig_model":2060, "baud_rate":9600}' > "$saved"; cp "$saved" "$tmp/kept"
tb save || fail "save, no radio, one saved: exit $?"
cmp -s "$saved" "$tmp/kept" || fail "save, no radio, one saved: the saved radio changed: $(cat "$saved")"
grep -q mount "$tmp/calls" && fail "save, no radio, one saved: the card was opened"
rm "$saved"
tb save || fail "save, no radio, none saved: exit $?"
[ ! -e "$saved" ] || fail "save, no radio, none saved: made $(cat "$saved")"
grep -q mount "$tmp/calls" && fail "save, no radio, none saved: the card was opened"
ok "TCIBridge's settings that name no radio neither make a saved radio nor replace one"

his 9600; tb save || fail "setup: save"
before=$(cat "$saved")
for bad in 'not json' '{"rig_model": 2060, "password": "x"}' '{"rig_name": "a;b"}'; do
  printf '%s' "$bad" > "$running"
  tb save; [ $? -eq 1 ] || fail "save, '$bad': not exit 1"
  [ "$(cat "$saved")" = "$before" ] || fail "save, '$bad': the saved file changed"
  grep -q mount "$tmp/calls" && fail "save, '$bad': the card was opened"
done
rm "$running"; ln -s "$root/etc/passwd-like" "$running"; printf '{"rig_model": 1}' > "$root/etc/passwd-like"
tb save; [ $? -eq 1 ] || fail "save, a link: not exit 1"
[ "$(cat "$saved")" = "$before" ] || fail "save, a link: the saved file changed"
rm "$running"
tb save || fail "save, the file gone: exit $?"
[ "$(cat "$saved")" = "$before" ] || fail "save, the file gone: the saved file changed"
grep -q mount "$tmp/calls" && fail "save, the file gone: the card was opened"
printf '{"rig_model": 3073}' > "$running"; rm -rf "$dropdir"
tb save || fail "save, not chosen: exit $?"
[ "$(cat "$saved")" = "$before" ] || fail "save, not chosen: saved all the same"
ok "save refuses a file that is not TCIBridge's settings or is a link, and does nothing when the file has gone or TCIBridge is not the choice"

# --- reset (the factory reset's)

# A card that had the downloaded TCIBridge of an earlier release.
wipe; tci_on; tb use-tcibridge || fail "setup: use-tcibridge"; tci_off; cp "$tmp/want.json" "$saved"; echo '{}' > "$old"; : > "$old.Ab12Cd"
mkdir -p "$troot/1.0.6-link705.1" "$staging/sub"; : > "$troot/1.0.6-link705.1/tci-bridge"; ln -s 1.0.6-link705.1 "$troot/current"
: > "$staging/left"; : > "$staging/sub/deeper"
tb reset || fail "reset: exit $?: $(cat "$tmp/err")"
[ ! -e "$troot" ] && [ ! -e "$dropin" ] && [ ! -d "$dropdir" ] && [ ! -e "$old" ] && [ ! -e "$old.Ab12Cd" ] || fail "reset: something is left"
cmp -s "$saved" "$tmp/want.json" || fail "reset: the saved radio was changed or removed (it is the factory reset's own step)"
[ -z "$(ls -A "$staging")" ] || fail "reset: the old staging is not empty"
[ -x "$bridge" ] && [ "$("$bridge")" = bridge ] || fail "reset: the card's tci-bridge was touched"
[ "$(calls)" = "mount -o remount,rw /|systemctl daemon-reload|mount -o remount,ro /|" ] || fail "reset: $(calls)"
grep -q "^flock.* [78]$" "$tmp/calls" && fail "reset: took its own or the radio lock (the factory reset holds them)"
tb reset || fail "reset, nothing there: exit $?"
[ -x "$bridge" ] || fail "reset, nothing there: the card's tci-bridge was removed"
ok "reset removes the choice, the settings file of an earlier release (half-written copies too) and what is left of the download, leaves tci-bridge and the saved radio, and takes neither its own nor the radio lock"

# A link where the download was: the link goes, what it points at stays.
wipe; mkdir -p "$tmp/elsewhere"; : > "$tmp/elsewhere/kept"; ln -s "$tmp/elsewhere" "$troot"
tb reset || fail "reset, a link: exit $?: $(cat "$tmp/err")"
[ ! -L "$troot" ] && [ ! -e "$troot" ] && [ -f "$tmp/elsewhere/kept" ] || fail "reset, a link: the link is left, or its target was removed"
ok "reset removes a link in the download's place and leaves its target"
echo "all tcibridge tests passed"
