#!/usr/bin/env bash
# Tests for deploy/helpers/radio-save.sh: save the radio settings, ask the radio
# to identify itself with the mode stopped, and put the mode back.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/radio-save.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"; serial="$tmp/serial"
mkdir -p "$tmp/bin" "$tmp/lib" "$root/usr/local/share/link705/radios" "$serial"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/radios/tx500mp.model" "$root/usr/local/share/link705/radios/"
: > "$serial/usb-radio"; : > "$serial/usb-gps"; : > "$serial/usb-other"

cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
[ "\$1" = try-restart ] && [ -e "$tmp/gpsd-fails" ] && exit 1
exit 0
EOT
# sync notes each file it is asked to flush: the order of the writes.
printf '#!/bin/sh\n[ $# -eq 0 ] || echo "sync $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/sync"
# flock logs; for descriptor 8 (the radio lock) it says "taken" when $tmp/radio-busy exists.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
# Fake benchprobe: answers as the TX-500MP, stays silent, fails, or sleeps.
cat > "$tmp/bin/benchprobe" <<EOT
#!/bin/sh
echo "benchprobe \$*" >> "$tmp/calls"
echo "\$\$" > "$tmp/probe-pid"
if [ -e /dev/fd/8 ]; then echo open > "$tmp/probe-fd8"; else echo closed > "$tmp/probe-fd8"; fi
[ -e "$tmp/probe-sleeps" ] && exec sleep 300
[ -e "$tmp/probe-fails" ] && { echo "benchprobe: no such port" >&2; exit 1; }
# probe-garbled-first: the first answer is II; (as a radio just switched on gave), the next ID019;.
if [ -e "$tmp/probe-garbled-first" ] && [ ! -e "$tmp/probe-asked" ]; then : > "$tmp/probe-asked"; printf 'ID;   II;\n'; exit 0; fi
if [ -e "$tmp/probe-id505" ]; then printf 'ID;   ID505;\n'; exit 0; fi
if [ -e "$tmp/probe-silent" ]; then printf 'ID;   timeout\n'; else printf 'ID;   ID019;\n'; fi
EOT
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" LINK705_SERIAL_DIRS="$serial"
reset() {
  chmod -R u+rwx "${tmp:?}/root" 2>/dev/null
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}/probe-sleeps" "${tmp:?}/probe-fails" "${tmp:?}/probe-silent" "${tmp:?}/probe-garbled-first" "${tmp:?}/probe-id505" "${tmp:?}/probe-asked" "${tmp:?}/probe-pid" "${tmp:?}/probe-fd8" "${tmp:?}/radio-busy" "${tmp:?}/gpsd-fails" "${etc:?}"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; mkdir -p "$etc"
  printf '{\n  "cat_device": "",\n  "username": "u",\n  "allow_tx": false\n}\n' > "$etc/config.json"
  chmod 0640 "$etc/config.json"
  printf '# a comment line\nQFT8_SPEAKER_LEVEL=85%%\nQFT8_CAT_BAUD=4800\n' > "$etc/qft8-bridge.env"
  chmod 0644 "$etc/qft8-bridge.env"
  [ -z "${1:-}" ] || echo active > "$tmp/active.$1"
}
calls() { grep -E '^(systemctl|benchprobe|mount)' "$tmp/calls" | tr '\n' '|'; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
radio="$serial/usb-radio"; gps="$serial/usb-gps"  # gps: a port the old page offered; no longer an argument

reset
run tx500mp "$radio" 9600 || fail "save: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = answered ] || fail "save: printed $(cat "$tmp/out")"
python3 - "$etc/config.json" "$radio" <<'EOT' || fail "save: config.json is wrong"
import json, sys
c = json.load(open(sys.argv[1]))
assert c["radio_model"] == "tx500mp", c
assert c["cat_device"] == sys.argv[2], c
assert c["cat_baud"] == 9600 and isinstance(c["cat_baud"], int), c
assert "gps_device" not in c, c
assert c["audio_device"] == "hw:CARD=Device,DEV=0", c
assert c["username"] == "u" and c["allow_tx"] is False, c
EOT
[ "$(tail -c 2 "$etc/config.json" | od -An -c | tr -d ' ')" = '}\n' ] || fail "save: config.json has no final newline"
grep -q '^  "username"' "$etc/config.json" || fail "save: config.json not indented by 2"
env="$etc/qft8-bridge.env"
for l in "QFT8_CAT_DEVICE=$radio" QFT8_CAT_BAUD=9600 'QFT8_RX_COMMAND=RX;' QFT8_SOUND_CARD=Device QFT8_LEVEL_CONTROL=Speaker QFT8_CAPTURE_CONTROL=Mic QFT8_CAPTURE_LEVEL=100% QFT8_SPEAKER_LEVEL=85% '# a comment line'; do
  grep -qxF -- "$l" "$env" || fail "save: settings file lacks '$l': $(cat "$env")"
done
[ "$(grep -c '^QFT8_CAT_BAUD=' "$env")" -eq 1 ] || fail "save: QFT8_CAT_BAUD repeated"
[ "$(cat "$etc/radio-check")" = answered ] || fail "save: radio-check holds $(cat "$etc/radio-check")"
ok "saves and reports the answer"

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
[ "$(mode_of "$etc/config.json")" = 640 ] || fail "modes: config.json is $(mode_of "$etc/config.json")"
[ "$(mode_of "$env")" = 644 ] || fail "modes: env is $(mode_of "$env")"
[ "$(mode_of "$etc/radio-check")" = 644 ] || fail "modes: radio-check is $(mode_of "$etc/radio-check")"
[ "$(cat "$tmp/opts")" = ro ] || fail "modes: card left writable"
ok "modes 0640, 0644, 0644; the card is read-only again"

written=$(sed -n 's|^sync .*/\([a-z0-9.-]*\)\.[A-Za-z0-9]\{6\}$|\1|p' "$tmp/calls" | tr '\n' ' ')
[ "$written" = "qft8-bridge.env config.json radio-check " ] || fail "order: files written in the order: $written"
ok "the bridge's settings file is written first, then config.json, then radio-check"

reset
rm "$etc/qft8-bridge.env"
run tx500mp "$radio" 9600 || fail "no settings file: exit $?: $(cat "$tmp/err")"
[ "$(cat "$etc/qft8-bridge.env")" = "QFT8_CAT_DEVICE=$radio
QFT8_CAT_BAUD=9600
QFT8_RX_COMMAND=RX;
QFT8_SOUND_CARD=Device
QFT8_LEVEL_CONTROL=Speaker
QFT8_CAPTURE_CONTROL=Mic
QFT8_CAPTURE_LEVEL=100%" ] || fail "no settings file: made as: $(cat "$etc/qft8-bridge.env")"
[ "$(mode_of "$etc/qft8-bridge.env")" = 644 ] || fail "no settings file: mode $(mode_of "$etc/qft8-bridge.env")"
ok "a settings file that does not exist yet is made with the six keys and the capture level, mode 0644"

reset
printf 'QFT8_CAPTURE_LEVEL=60%%\nQFT8_CAPTURE_CONTROL=Old\n' > "$etc/qft8-bridge.env"
run tx500mp "$radio" 9600 || fail "capture level kept: exit $?: $(cat "$tmp/err")"
grep -qxF 'QFT8_CAPTURE_LEVEL=60%' "$etc/qft8-bridge.env" || fail "capture level kept: changed: $(cat "$etc/qft8-bridge.env")"
[ "$(grep -c '^QFT8_CAPTURE_LEVEL=' "$etc/qft8-bridge.env")" -eq 1 ] || fail "capture level kept: repeated: $(cat "$etc/qft8-bridge.env")"
grep -qxF 'QFT8_CAPTURE_CONTROL=Mic' "$etc/qft8-bridge.env" || fail "capture level kept: the capture control not written from the model: $(cat "$etc/qft8-bridge.env")"
[ "$(grep -c '^QFT8_CAPTURE_CONTROL=' "$etc/qft8-bridge.env")" -eq 1 ] || fail "capture level kept: capture control repeated"
ok "QFT8_CAPTURE_CONTROL is written from the model at every save; a QFT8_CAPTURE_LEVEL already there is kept"

reset
grep -v '^CAPTURE_' "$repo/deploy/radios/tx500mp.model" > "$root/usr/local/share/link705/radios/tx500mp.model"
run tx500mp "$radio" 9600; rc=$?
cp "$repo/deploy/radios/tx500mp.model" "$root/usr/local/share/link705/radios/"
[ "$rc" -eq 0 ] || fail "model without capture: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = answered ] || fail "model without capture: printed $(cat "$tmp/out")"
grep -q 'CAPTURE' "$etc/qft8-bridge.env" && fail "model without capture: a capture key was written: $(cat "$etc/qft8-bridge.env")"
grep -qxF 'QFT8_LEVEL_CONTROL=Speaker' "$etc/qft8-bridge.env" || fail "model without capture: the other keys were not written"
ok "a model file without CAPTURE_CONTROL writes neither capture key, and the save succeeds"

reset
printf '# QFT8_CAT_BAUD=19200\nQFT8_SPEAKER_LEVEL=85%%\n' > "$etc/qft8-bridge.env"
run tx500mp "$radio" 9600 || fail "commented key: exit $?: $(cat "$tmp/err")"
grep -qxF '# QFT8_CAT_BAUD=19200' "$etc/qft8-bridge.env" || fail "commented key: the comment changed: $(cat "$etc/qft8-bridge.env")"
grep -qxF 'QFT8_CAT_BAUD=9600' "$etc/qft8-bridge.env" || fail "commented key: no QFT8_CAT_BAUD line added: $(cat "$etc/qft8-bridge.env")"
[ "$(grep -c 'QFT8_CAT_BAUD=' "$etc/qft8-bridge.env")" -eq 2 ] || fail "commented key: $(cat "$etc/qft8-bridge.env")"
ok "a commented '# QFT8_CAT_BAUD=' line stays as it is; the key is added below"

reset
: > "$tmp/probe-silent"
run tx500mp "$radio" 9600 || fail "no answer: exit $?"
[ "$(cat "$tmp/out")" = no-answer ] || fail "no answer: printed $(cat "$tmp/out")"
grep -q "\"cat_device\": \"$radio\"" "$etc/config.json" || fail "no answer: not saved"
[ "$(cat "$etc/radio-check")" = no-answer ] || fail "no answer: radio-check holds $(cat "$etc/radio-check")"
reset; : > "$tmp/probe-fails"
run tx500mp "$radio" 9600 || fail "probe fails: exit $?"
[ "$(cat "$tmp/out")" = no-answer ] || fail "probe fails: printed $(cat "$tmp/out")"
ok "no answer, and a failing benchprobe, still save"

probes() { grep -c '^benchprobe' "$tmp/calls"; }
reset; : > "$tmp/probe-garbled-first"
run tx500mp "$radio" 9600 || fail "garbled first: exit $?"
[ "$(cat "$tmp/out")" = answered ] || fail "garbled first: printed $(cat "$tmp/out")"
[ "$(probes)" -eq 2 ] || fail "garbled first: benchprobe called $(probes) times"
[ "$(cat "$etc/radio-check")" = answered ] || fail "garbled first: radio-check holds $(cat "$etc/radio-check")"
reset; : > "$tmp/probe-silent"
run tx500mp "$radio" 9600 || fail "never answers: exit $?"
[ "$(cat "$tmp/out")" = no-answer ] || fail "never answers: printed $(cat "$tmp/out")"
[ "$(probes)" -eq 2 ] || fail "never answers: benchprobe called $(probes) times"
reset; : > "$tmp/probe-id505"
run tx500mp "$radio" 9600 || fail "ID505: exit $?"
[ "$(cat "$tmp/out")" = answered ] || fail "ID505: printed $(cat "$tmp/out")"
[ "$(probes)" -eq 1 ] || fail "ID505: benchprobe called $(probes) times"
reset; : > "$tmp/probe-fails"
run tx500mp "$radio" 9600 || fail "fails twice: exit $?"
[ "$(probes)" -eq 2 ] || fail "fails twice: benchprobe called $(probes) times"
reset
run tx500mp "$radio" 9600 || fail "answers at once: exit $?"
[ "$(probes)" -eq 1 ] || fail "answers at once: benchprobe called $(probes) times"
ok "the radio is asked a second time only when the first answer is wrong: II; then ID019; is answered (two asks), silence twice is no-answer (two asks), a right first answer is one ask"

reset qft8-bridge
run tx500mp "$radio" 9600 || fail "running: exit $?"
want="systemctl is-active qft8-bridge|systemctl is-active link705d|systemctl stop qft8-bridge|benchprobe cat -port $radio -baud 9600 -cmd ID;|mount -o remount,rw /|mount -o remount,ro /|systemctl try-restart link705-gpsd|systemctl start qft8-bridge|"
[ "$(calls)" = "$want" ] || fail "running: calls were: $(calls)"
reset
run tx500mp "$radio" 9600 || fail "idle: exit $?"
grep -qE 'systemctl (stop|start)' "$tmp/calls" && fail "idle: stopped or started something: $(calls)"
reset link705d
run tx500mp "$radio" 9600 || fail "emulator: exit $?"
grep -qx 'systemctl stop link705d' "$tmp/calls" && grep -qx 'systemctl start link705d' "$tmp/calls" || fail "emulator: $(calls)"
grep -E 'systemctl (stop|start)' "$tmp/calls" | grep -q 'qft8-bridge' && fail "emulator: touched the bridge"
ok "order with the bridge running: stop, probe, save, gpsd restarted if running, start; nothing running: no stop, no start; link705d too"

# gpsd lets go of a port that is now the radio's: try-restart (only if it
# runs), after the card is read-only again and before the mode starts. Its
# failure does not fail the save.
reset
run tx500mp "$radio" 9600 || fail "gpsd: exit $?"
[ "$(grep -c -x 'systemctl try-restart link705-gpsd' "$tmp/calls")" -eq 1 ] || fail "gpsd: not try-restarted once: $(calls)"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1); r=$(grep -n 'try-restart' "$tmp/calls" | cut -d: -f1)
[ "$r" -gt "$w" ] || fail "gpsd: restarted before the card was read-only: $(calls)"
reset qft8-bridge; : > "$tmp/gpsd-fails"
run tx500mp "$radio" 9600 || fail "gpsd fails: the save failed: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = answered ] || fail "gpsd fails: printed $(cat "$tmp/out")"
grep -qF "\"cat_device\": \"$radio\"" "$etc/config.json" || fail "gpsd fails: not saved"
grep -qx 'systemctl start qft8-bridge' "$tmp/calls" || fail "gpsd fails: bridge not started again"
grep -q gpsd "$tmp/err" || fail "gpsd fails: nothing said"
ok "gpsd_released_after_save: try-restart link705-gpsd after the save, before the mode starts; its failure is said, not fatal"

reset
printf '{\n  "cat_device": "",\n  "gps_device": "%s",\n  "username": "u"\n}\n' "$gps" > "$etc/config.json"
run tx500mp "$radio" 9600 || fail "old gps_device: exit $?"
grep -q gps_device "$etc/config.json" && fail "old gps_device: still there: $(cat "$etc/config.json")"
grep -qF "\"cat_device\": \"$radio\"" "$etc/config.json" || fail "old gps_device: cat_device not saved"
grep -qF '"username": "u"' "$etc/config.json" || fail "old gps_device: another key lost"
ok "an old gps_device in config.json is dropped (the GPS port is in gps.env since 1.3)"

refuse() { # refuse <label> <args...>
  local label=$1; shift
  reset qft8-bridge
  run "$@"; local rc=$?
  [ "$rc" -eq 2 ] || fail "$label: exit $rc"
  [ -s "$tmp/err" ] || fail "$label: no message"
  grep -qE 'systemctl (stop|start|try-restart)|benchprobe|mount' "$tmp/calls" && fail "$label: stopped or opened something: $(calls)"
  grep -q cat_baud "$etc/config.json" && fail "$label: config.json was written"
  [ ! -e "$etc/radio-check" ] || fail "$label: radio-check was written"
}
refuse "unlisted port" tx500mp /dev/ttyUSB0 9600
refuse "port outside the directory" tx500mp "$serial/../serial/usb-radio" 9600
refuse "missing entry" tx500mp "$serial/usb-missing" 9600
refuse "baud 1200" tx500mp "$radio" 1200
refuse "baud not a number" tx500mp "$radio" 96x
refuse "model nosuch" nosuch "$radio" 9600
refuse "model ../x" ../x "$radio" 9600
refuse "two arguments" tx500mp "$radio"
refuse "four arguments" tx500mp "$radio" 9600 "$gps"
refuse "four arguments, none" tx500mp "$radio" 9600 none
refuse "newline in a port" tx500mp $'/dev/x\n' 9600
ok "refused with exit 2, nothing written, stopped or opened"

for bad in "$serial/usb radio" "$serial/usb'radio" "$serial/usb\"radio" "$serial/usb\$radio" "$serial/usb\\radio"; do
  : > "$bad"
  refuse "unsafe characters: $bad" tx500mp "$bad" 9600
  rm -f "$bad"
done
reset qft8-bridge
printf '{"cat_device": "/dev/it has space", "username": "u"}\n' > "$etc/config.json"
run tx500mp "/dev/it has space" 9600; [ $? -eq 2 ] || fail "saved unsafe port was accepted"
ok "ports with a space, quote, dollar or backslash are refused, also when already saved"

reset qft8-bridge
printf '{"cat_device": null, "username": "u"}\n' > "$etc/config.json"
run tx500mp None 9600; [ $? -eq 2 ] || fail "a null saved port made 'None' acceptable"
printf '{"cat_device": 7, "username": "u"}\n' > "$etc/config.json"
run tx500mp 7 9600; [ $? -eq 2 ] || fail "a number saved as port made '7' acceptable"
ok "a null or non-string saved port does not count"

if [ "$(id -u)" -eq 0 ]; then
  ok "the radio check's file cannot be made (skipped: running as root)"
else
  reset qft8-bridge
  # A run directory that exists (the radio lock is in it) but takes no new files.
  mkdir -p "$tmp/run"; : > "$tmp/run/radio.lock"; chmod 0555 "$tmp/run"
  run tx500mp "$radio" 9600; rc=$?
  chmod 0755 "$tmp/run"
  [ "$rc" -eq 1 ] || fail "no run dir: exit $rc"
  grep -q 'radio check' "$tmp/err" || fail "no run dir: message: $(cat "$tmp/err")"
  grep -q benchprobe "$tmp/calls" && fail "no run dir: benchprobe called"
  [ ! -s "$tmp/out" ] || fail "no run dir: printed $(cat "$tmp/out")"
  grep -q cat_baud "$etc/config.json" && fail "no run dir: config.json written"
  [ ! -e "$etc/radio-check" ] || fail "no run dir: radio-check written"
  grep -qx 'systemctl start qft8-bridge' "$tmp/calls" || fail "no run dir: bridge not started again"
  ok "the radio check's file cannot be made: message, exit 1, nothing saved, bridge started again"
fi

reset
run tx500mp "$radio" 9600 || fail "probe file: exit $?"
[ -z "$(ls "$tmp/run" | grep -v -e card -e radio.lock)" ] || fail "probe file left in the run directory: $(ls "$tmp/run")"
ok "the probe's file is removed"

reset qft8-bridge
printf '{"cat_device": "/dev/gone", "username": "u"}\n' > "$etc/config.json"
run tx500mp /dev/gone 9600 || fail "saved port: exit $?: $(cat "$tmp/err")"
grep -q '"cat_device": "/dev/gone"' "$etc/config.json" || fail "saved port: not saved"
ok "a saved port that is unplugged is accepted"

reset qft8-bridge
chmod 0555 "$etc"
run tx500mp "$radio" 9600; rc=$?
chmod 0755 "$etc"
[ "$rc" -eq 1 ] || fail "failed write: exit $rc"
grep -q '"username": "u"' "$etc/config.json" && ! grep -q cat_baud "$etc/config.json" || fail "failed write: config.json changed"
grep -qx 'systemctl start qft8-bridge' "$tmp/calls" || fail "failed write: bridge not started again"
[ "$(cat "$tmp/opts")" = ro ] || fail "failed write: card left writable"
ok "a failed write: exit 1, old config.json intact, bridge started again, card read-only"

reset qft8-bridge; : > "$tmp/probe-sleeps"
bash "$script" tx500mp "$radio" 9600 >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -s "$tmp/probe-pid" ] && break; sleep 0.2; done
[ -s "$tmp/probe-pid" ] || fail "TERM: benchprobe never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM: exit 0"
[ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "TERM: bridge not started exactly once: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "TERM: card left writable"
kill -0 "$(cat "$tmp/probe-pid")" 2>/dev/null && fail "TERM: benchprobe still alive"
grep -q cat_baud "$etc/config.json" && fail "TERM: config.json written"
ok "TERM during benchprobe: probe ended, bridge started again once, card read-only"

reset qft8-bridge
run tx500mp "$radio" 9600 || fail "lock: exit $?"
grep -qx 'flock -n 8' "$tmp/calls" || fail "lock: not taken: $(cat "$tmp/calls")"
[ "$(cat "$tmp/probe-fd8")" = open ] || fail "lock: benchprobe does not hold the lock descriptor"
ok "the radio lock is taken, and benchprobe keeps it while it lives"

reset qft8-bridge; : > "$tmp/radio-busy"
run tx500mp "$radio" 9600; rc=$?
[ "$rc" -eq 1 ] || fail "busy: exit $rc"
grep -q 'radio-save: another action is in progress; try again in a moment' "$tmp/err" || fail "busy: message: $(cat "$tmp/err")"
grep -qE '^(systemctl|mount|benchprobe)' "$tmp/calls" && fail "busy: did something: $(cat "$tmp/calls")"
grep -q cat_baud "$etc/config.json" && fail "busy: config.json was written"
[ ! -e "$etc/radio-check" ] || fail "busy: radio-check was written"
[ ! -s "$tmp/out" ] || fail "busy: printed something"
ok "radio busy: exit 1, 'another action is in progress', nothing stopped, probed, opened or written"

reset qft8-bridge; : > "$tmp/radio-busy"
run tx500mp /dev/ttyUSB0 9600; [ $? -eq 2 ] || fail "busy, bad port: not exit 2"
run tx500mp "$radio" 1200; [ $? -eq 2 ] || fail "busy, bad baud: not exit 2"
run nosuch "$radio" 9600; [ $? -eq 2 ] || fail "busy, bad model: not exit 2"
ok "radio busy and bad input: still exit 2"
