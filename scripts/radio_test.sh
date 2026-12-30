#!/usr/bin/env bash
# Tests for deploy/helpers/radio.sh: "radio save" checks the five values of the
# Radio tab, stops the running service, writes radio.json and starts it again;
# "radio detect" stops it, asks the ports, saves the radio recognised and
# starts it again. A refusal stops, opens and writes nothing; whatever fails
# after a stop, the service is started again. The detector is a fake here (its
# own tests are tci/tests/test_detect.py), and so is radio-config's make and
# from-env, but for the last cases, which run the real one.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/radio.sh"
# A whole path without links: radio-config follows none.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT

root="$tmp/root"; etc="$root/etc/link705"; radios="$root/usr/local/share/link705/radios"
models="$root/usr/local/share/link705/hamlib-models.txt"; saved="$etc/radio.json"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"

# systemctl logs, and keeps what radio.json holds at each stop and start.
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
case "\$1" in
  is-active) cat "$tmp/active.\$2" 2>/dev/null || echo inactive ;;
  is-enabled) [ -e "$tmp/enabled.\$2" ] && echo enabled || { echo disabled; exit 1; } ;;
  stop|start) cat "$saved" > "$tmp/at-\$1" 2>/dev/null; [ ! -e "$tmp/\$1-fails" ] || exit 1 ;;
  try-restart) [ ! -e "$tmp/gpsd-fails" ] || exit 1 ;;
esac
exit 0
EOT
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in
  *remount,rw*) [ ! -e "$tmp/mount-fails" ] || exit 1; echo rw > "$tmp/opts" ;;
  *remount,ro*) echo ro > "$tmp/opts" ;;
esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
# radio-config: make and from-env print $tmp/<verb>.out, say $tmp/<verb>.err
# and exit with $tmp/<verb>.rc, unless $tmp/real is there; every other verb
# is the real program's.
cat > "$tmp/lib/radio-config" <<EOT
#!/bin/bash
echo "radio-config \$*" >> "$tmp/calls"
[ ! -e "$tmp/config-broken" ] || exit 126
case "\$1" in
  make|from-env)
    if [ ! -e "$tmp/real" ]; then
      [ "\$1" = make ] || cat > "$tmp/from-env.in"
      cat "$tmp/\$1.out"; cat "$tmp/\$1.err" >&2
      exit \$(cat "$tmp/\$1.rc")
    fi ;;
esac
exec python3 -I "$repo/deploy/helpers/radio-config.py" "\$@"
EOT
# The detector: its arguments, $tmp/detect.out and $tmp/detect.rc.
cat > "$tmp/bin/fakepython" <<EOT
#!/bin/bash
# The GPS lookup (config.json's gps_device) goes to the real python3.
case "\$*" in *link705tci*) ;; *) exec "$(command -v python3)" "\$@" ;; esac
echo "python \$*" >> "$tmp/calls"
cat "$tmp/detect.out"
exit \$(cat "$tmp/detect.rc")
EOT
# Nothing here may be sent to a radio.
for p in benchprobe rigctl; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$p" "$tmp" > "$tmp/bin/$p"; done
# hamlib-announce: logged with the held variable; fails when
# $tmp/announce-fails exists; says something on standard output, as the real
# one does with nothing to announce.
printf '#!/bin/sh\necho "hamlib-announce $* card=$LINK705_CARD_HELD" >> "%s/calls"\necho "hamlib-announce: a word"\n[ ! -e "%s/announce-fails" ]\n' "$tmp" "$tmp" > "$tmp/lib/hamlib-announce"
chmod 0755 "$tmp/bin/"* "$tmp/lib/radio-config" "$tmp/lib/hamlib-announce"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" \
  TCI_PYTHON="$tmp/bin/fakepython" TCI_PYDIR="$tmp/pydir"
unset LINK705_RADIO_HELD LINK705_CARD_HELD LINK705_MODELS LINK705_RADIOS

old='{
  "rig_model": 2060,
  "rig_name": "Lab599 TX-500MP",
  "serial_port": "/dev/ttySC1",
  "baud_rate": 9600,
  "ptt_type": "RIG",
  "audio_device": "DigirigZero"
}'
new='{
  "rig_model": 2057,
  "rig_name": "QRP Labs QMX/QMX+",
  "serial_port": "/dev/serial/by-id/usb-QMX-if00",
  "baud_rate": 115200,
  "ptt_type": "RTS",
  "audio_device": "Transceiver"
}'
five=(2057 /dev/serial/by-id/usb-QMX-if00 115200 RTS Transceiver)
# reset [<unit>]: the old radio saved, nothing on but the unit (running and
# enabled), every program doing its part.
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}"/active.* "${tmp:?}"/enabled.* "${tmp:?}"/at-* "${tmp:?}"/*-fails \
    "${tmp:?}/radio-busy" "${tmp:?}/real" "${tmp:?}/config-broken" "${tmp:?}/from-env.in" "${root:?}"
  : > "$tmp/calls"; echo ro > "$tmp/opts"
  mkdir -p "$etc" "$radios" "$root/run/link705-tci" "$root/run/link705-varanny" "$root/run/link705-hamlib"
  cp "$repo"/deploy/radios/*.model "$radios/"
  printf '2057\tQRP Labs QMX/QMX+\n2060\tLab599 TX-500MP\n' > "$models"
  printf '%s\n' "$old" > "$saved"
  printf 'TCI_RADIO=qmx\nCAT_DEVICE=/dev/x\n' > "$tmp/detect.out"; echo 0 > "$tmp/detect.rc"
  for v in make from-env; do printf '%s\n' "$new" > "$tmp/$v.out"; : > "$tmp/$v.err"; echo 0 > "$tmp/$v.rc"; done
  [ -z "${1:-}" ] || { echo active > "$tmp/active.$1"; : > "$tmp/enabled.$1"; }
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
line() { grep -n -m1 -x -e "$1" "$tmp/calls" | cut -d: -f1; }
count() { grep -c -x -e "$1" "$tmp/calls"; }
holds() { [ "$(cat "$1")" = "$2" ]; }
# untouched <case>: nothing was stopped, started, opened or written.
untouched() {
  grep -q -E '^(mount|python|systemctl (stop|start|restart|try-restart|reset-failed))' "$tmp/calls" && fail "$1: did something: $(calls)"
  holds "$saved" "$old" || fail "$1: radio.json changed"
}
# in_order <case> <line>...: each line is among the calls, each after the one before.
in_order() {
  local what=$1 last=0 n l; shift
  for l in "$@"; do
    n=$(line "$l"); [ -n "$n" ] || fail "$what: no '$l': $(calls)"
    [ "$n" -gt "$last" ] || fail "$what: '$l' came too early: $(calls)"
    last=$n
  done
}
units="link705-tci link705-varanny link705-hamlib"
# announced <case> <unit>: Hamlib Streaming's announcement, which names the
# radio, is written again once, after the unit's start, and for no other unit.
announced() {
  if [ "$2" = link705-hamlib ]; then
    [ "$(count 'hamlib-announce .*')" -eq 1 ] || fail "$1: not announced once: $(calls)"
    in_order "$1" "systemctl start $2" 'hamlib-announce on card='
  else
    ! grep -q '^hamlib-announce' "$tmp/calls" || fail "$1: announced: $(calls)"
  fi
}

# --- save ---
for word in model port sound hat; do
  reset link705-tci; echo "$word" > "$tmp/make.err"; : > "$tmp/make.out"; echo 1 > "$tmp/make.rc"
  run save "${five[@]}"; rc=$?
  [ "$rc" -eq 2 ] || fail "refused, $word: exit $rc"
  [ "$(cat "$tmp/err")" = "radio: $word" ] || fail "refused, $word: $(cat "$tmp/err")"
  untouched "refused, $word"
done
reset link705-tci; printf 'usage: radio-config\nerror: argument baud: invalid choice\n' > "$tmp/make.err"; : > "$tmp/make.out"; echo 2 > "$tmp/make.rc"
run save 2057 /dev/x 1200 RTS Transceiver; rc=$?
[ "$rc" -eq 2 ] || fail "refused, wrong use: exit $rc"
[ "$(cat "$tmp/err")" = "radio: value" ] || fail "refused, wrong use: $(cat "$tmp/err")"
untouched "refused, wrong use"
ok "save, a value refused by radio-config make: exit 2 and its word, nothing stopped, opened or written"

reset link705-tci; echo "radio-config: no such list" > "$tmp/make.err"; : > "$tmp/make.out"; echo 1 > "$tmp/make.rc"
run save "${five[@]}"; rc=$?
[ "$rc" -eq 1 ] || fail "make fails: exit $rc"
grep -q 'no such list' "$tmp/err" || fail "make fails: $(cat "$tmp/err")"
untouched "make fails"
ok "save, radio-config failing for another reason: exit 1, said, nothing stopped, opened or written"

for unit in $units; do
  reset "$unit"; : > "$root/run/$unit/serving"
  run save "${five[@]}" || fail "$unit running: exit $?: $(cat "$tmp/err")"
  holds "$saved" "$new" || fail "$unit running: radio.json: $(cat "$saved")"
  [ "$(stat -c %a "$saved" 2>/dev/null || stat -f %Lp "$saved")" = 644 ] || fail "$unit running: mode"
  in_order "$unit running" "systemctl stop $unit" 'mount -o remount,rw /' 'mount -o remount,ro /' \
    'systemctl try-restart link705-gpsd' "systemctl start $unit"
  announced "$unit running" "$unit"
  holds "$tmp/at-stop" "$old" || fail "$unit running: written before the stop: the old radio is returned to receive by the new settings"
  holds "$tmp/at-start" "$new" || fail "$unit running: started before the write"
  [ "$(count 'mount -o remount,rw /')" -eq 1 ] || fail "$unit running: more than one open: $(calls)"
  [ "$(grep -c -E '^systemctl (stop|start) ' "$tmp/calls")" -eq 2 ] || fail "$unit running: another unit touched: $(calls)"
  [ ! -e "$root/run/$unit/serving" ] || fail "$unit running: the old run's record was left"
  [ ! -s "$tmp/out" ] || fail "$unit running: printed: $(cat "$tmp/out")"
done
grep -q -E '^(python|benchprobe|rigctl)' "$tmp/calls" && fail "save opened a port: $(calls)"
ok "save: the running service is stopped, then radio.json is written in one open of the card, then gpsd, then the service is started; no port is opened"

reset
run save "${five[@]}" || fail "none running: exit $?: $(cat "$tmp/err")"
holds "$saved" "$new" || fail "none running: not written"
grep -q -E '^systemctl (stop|start|restart|reset-failed)' "$tmp/calls" && fail "none running: a service was touched: $(calls)"
rm "$saved"; run save "${five[@]}" || fail "no file yet: exit $?"
holds "$saved" "$new" || fail "no file yet: not written"
ok "save with neither service running writes radio.json and restarts nothing; it makes the first one"

reset link705-tci; : > "$tmp/gpsd-fails"
run save "${five[@]}" || fail "gpsd fails: exit $?"
grep -q gpsd "$tmp/err" || fail "gpsd fails: not said"
[ -n "$(line 'systemctl start link705-tci')" ] || fail "gpsd fails: not started"
ok "save: a gpsd that cannot be restarted is said, and is not a failed save"

reset link705-tci; : > "$tmp/radio-busy"
for args in "save ${five[*]}" detect; do
  # shellcheck disable=SC2086
  run $args; rc=$?
  [ "$rc" -eq 1 ] || fail "busy, $args: exit $rc"
  grep -q 'another action is in progress' "$tmp/err" || fail "busy, $args: $(cat "$tmp/err")"
  untouched "busy, $args"
done
LINK705_RADIO_HELD=1 run detect || fail "the caller holds the lock: exit $?: $(cat "$tmp/err")"
ok "the radio lock taken: save and detect exit 1 and do nothing; with LINK705_RADIO_HELD=1 it is not asked for"

reset
run save "${five[@]}" || fail "arguments: exit $?"
grep -q -x -F "radio-config make --models $models --saved $saved --root $root -- ${five[*]}" "$tmp/calls" || fail "arguments: $(calls)"
reset; printf 'GPS_PORT=/dev/serial/by-id/usb-Old\nGPS_PORT=/dev/serial/by-id/usb-GPS-if00\n' > "$etc/gps.env"
LINK705_MODELS="$tmp/other-list" run save "${five[@]}" || fail "the GPS port: exit $?"
grep -q -x -F "radio-config make --models $tmp/other-list --saved $saved --root $root --skip /dev/serial/by-id/usb-GPS-if00 -- ${five[*]}" "$tmp/calls" || fail "the GPS port: $(calls)"
ok "save gives radio-config the model list, the saved file and the GPS tab's port to skip, and the five values after --"

for unit in $units; do
  reset "$unit"; : > "$tmp/mount-fails"
  run save "${five[@]}"; rc=$?
  [ "$rc" -eq 1 ] || fail "write fails, $unit: exit $rc"
  holds "$saved" "$old" || fail "write fails, $unit: radio.json changed"
  in_order "write fails, $unit" "systemctl stop $unit" "systemctl start $unit"
  reset "$unit"; : > "$tmp/stop-fails"
  run save "${five[@]}"; rc=$?
  [ "$rc" -eq 1 ] || fail "stop fails, $unit: exit $rc"
  holds "$saved" "$old" || fail "stop fails, $unit: radio.json changed"
  in_order "stop fails, $unit" "systemctl stop $unit" "systemctl start $unit"
  reset "$unit"; : > "$tmp/start-fails"
  run save "${five[@]}"; rc=$?
  [ "$rc" -eq 1 ] || fail "start fails, $unit: exit $rc"
  grep -q "$unit could not be started" "$tmp/err" || fail "start fails, $unit: $(cat "$tmp/err")"
done
ok "save: when the write or the stop fails, exit 1, the old radio kept and the service started again; a start that fails is exit 1"

# --- detect ---
for unit in qft8-bridge link705d; do
  reset "$unit"
  run detect; rc=$?
  [ "$rc" -eq 1 ] || fail "$unit running: exit $rc"
  grep -q "$unit" "$tmp/err" || fail "$unit running: no message: $(cat "$tmp/err")"
  untouched "$unit running"
done
ok "detect while the bridge or link705d runs: exit 1, nothing stopped, opened or written"

for unit in $units; do
  reset "$unit"; : > "$root/run/$unit/serving"
  run detect || fail "detect, $unit: exit $?: $(cat "$tmp/err")"
  holds "$saved" "$new" || fail "detect, $unit: radio.json: $(cat "$saved")"
  cmp -s "$tmp/from-env.in" "$tmp/detect.out" || fail "detect, $unit: from-env was given: $(cat "$tmp/from-env.in")"
  in_order "detect, $unit" "systemctl stop $unit" "python .*" "radio-config from-env --radios $radios" \
    'mount -o remount,rw /' 'mount -o remount,ro /' "systemctl start $unit"
  announced "detect, $unit" "$unit"
  [ "$(count 'mount -o remount,rw /')" -eq 1 ] || fail "detect, $unit: more than one open: $(calls)"
  [ "$(grep -c -E '^systemctl (stop|start) ' "$tmp/calls")" -eq 2 ] || fail "detect, $unit: another unit touched: $(calls)"
  [ ! -e "$root/run/$unit/serving" ] || fail "detect, $unit: the old run's record was left"
  [ ! -s "$tmp/out" ] || fail "detect, $unit: printed: $(cat "$tmp/out")"
done
[ -z "$(ls "$tmp/run" | grep '^radio\.' | grep -v -x 'radio\.lock')" ] || fail "detect: a temporary file was left: $(ls "$tmp/run")"
ok "detect: the running service stopped, the ports asked, from-env's text written in one open of the card, the service started; nothing printed"

reset
run detect || fail "detect's arguments: exit $?"
# Nothing after the profiles: the detector takes no pin and writes no list.
grep -q -e " ask --radios $radios\$" "$tmp/calls" || fail "detect's arguments: $(calls)"
reset; printf '{"gps_device": "/dev/ttyUSB7"}\n' > "$etc/config.json"; printf 'GPS_PORT=usb-GPS-if00\n' > "$etc/gps.env"
run detect || fail "detect's GPS ports: exit $?"
grep -q -e '--skip /dev/ttyUSB7 --skip /dev/serial/by-id/usb-GPS-if00' "$tmp/calls" || fail "detect's GPS ports: $(calls)"
ok "detect never has a GPS's port opened: config.json's and the GPS tab's are skipped"

for unit in $units; do
  reset "$unit"; : > "$tmp/detect.out"; echo 3 > "$tmp/detect.rc"; cp "$saved" "$tmp/before"
  run detect; rc=$?
  [ "$rc" -eq 3 ] || fail "none recognised, $unit: exit $rc: $(cat "$tmp/err")"
  cmp -s "$saved" "$tmp/before" || fail "none recognised, $unit: radio.json changed"
  grep -q '^mount' "$tmp/calls" && fail "none recognised, $unit: the card was opened: $(calls)"
  in_order "none recognised, $unit" "systemctl stop $unit" "python .*" "systemctl start $unit"
  announced "none recognised, $unit" "$unit"
done
ok "detect, none recognised: exit 3, radio.json byte for byte as it was, the service started again"

for unit in $units; do
  for what in detector from-env write stop; do
    reset "$unit"
    case $what in
      detector) echo oops > "$tmp/detect.out"; echo 1 > "$tmp/detect.rc" ;;
      from-env) : > "$tmp/from-env.out"; echo 3 > "$tmp/from-env.rc" ;;
      write) : > "$tmp/mount-fails" ;;
      stop) : > "$tmp/stop-fails" ;;
    esac
    run detect; rc=$?
    [ "$rc" -eq 1 ] || fail "$what fails, $unit: exit $rc"
    [ -s "$tmp/err" ] || fail "$what fails, $unit: no message"
    holds "$saved" "$old" || fail "$what fails, $unit: radio.json changed"
    in_order "$what fails, $unit" "systemctl stop $unit" "systemctl start $unit"
    [ "$what" != stop ] || ! grep -q '^python' "$tmp/calls" || fail "stop fails, $unit: the ports were asked: $(calls)"
  done
done
ok "detect: the detector, from-env, the write or the stop failing: exit 1, the old radio kept, the service started again"

# A service that is on and had failed is started by Detect; one that
# is off is left alone.
reset; echo failed > "$tmp/active.link705-varanny"; : > "$tmp/enabled.link705-varanny"
run detect || fail "a failed service: exit $?"
in_order "a failed service" "python .*" "systemctl reset-failed link705-varanny" "systemctl start link705-varanny"
grep -q -E 'systemctl (stop|start) link705-(tci|hamlib)|hamlib-announce' "$tmp/calls" && fail "a failed service: the other one was touched: $(calls)"
reset; run detect || fail "both off: exit $?"
grep -q -E '^systemctl (stop|start)' "$tmp/calls" && fail "both off: touched: $(calls)"
ok "detect starts a service that is on and had failed, and none that is off"

reset link705-tci
run detect --if-none || fail "--if-none, saved: exit $?: $(cat "$tmp/err")"
untouched "--if-none, saved"
[ ! -s "$tmp/out" ] || fail "--if-none, saved: printed: $(cat "$tmp/out")"
ok "detect --if-none with a radio saved: exit 0, no detector, nothing stopped or written"

n=0
for damaged in '' 'not json {' '{}' '{"rig_name": "x"}' "{\"what\": 1, \"rig_model\": 1, \"baud_rate\": 9600}" "$(printf '%5000s' x)" link none; do
  reset; n=$((n + 1))
  case $damaged in
    link) mv "$saved" "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$saved" ;;
    none) rm "$saved" ;;
    *) printf '%s' "$damaged" > "$saved" ;;
  esac
  run detect --if-none || fail "--if-none, damaged $n: exit $?: $(cat "$tmp/err")"
  grep -q '^python' "$tmp/calls" || fail "--if-none, damaged $n: taken for a radio: $(calls)"
  [ ! -L "$saved" ] && holds "$saved" "$new" || fail "--if-none, damaged $n: not replaced"
done
holds "$tmp/elsewhere" "$old" || fail "--if-none: the file behind a link was written"
ok "detect --if-none with no radio.json, a damaged one, one without a radio or a link: none is saved, the ports are asked and the file is replaced"

# The announcement that cannot be written fails neither a save nor a detect.
for args in "save ${five[*]}" detect; do
  reset link705-hamlib; : > "$tmp/announce-fails"
  # shellcheck disable=SC2086
  run $args || fail "announce fails, $args: exit $?"
  holds "$saved" "$new" || fail "announce fails, $args: not saved"
  grep -q -x "radio: Hamlib Streaming's announcement on the network could not be written again; switch Hamlib Streaming off and on to try again" "$tmp/err" || fail "announce fails, $args: not said: $(cat "$tmp/err")"
  [ "$(cat "$tmp/opts")" = ro ] || fail "announce fails, $args: card left writable"
done
ok "with Hamlib Streaming on, save and detect write its announcement again after the start; a failure there is said and fails neither"

# As set-mode calls it: a service that is on is set-mode's to start, once the card is closed.
reset; rm "$saved"; : > "$tmp/enabled.link705-tci"
LINK705_RADIO_HELD=1 LINK705_CARD_HELD=1 run detect --if-none || fail "for set-mode: exit $?: $(cat "$tmp/err")"
holds "$saved" "$new" || fail "for set-mode: not written"
grep -q -E '^(mount|systemctl (stop|start|reset-failed))' "$tmp/calls" && fail "for set-mode: $(calls)"
reset; : > "$tmp/config-broken"
run detect --if-none; rc=$?
[ "$rc" -eq 1 ] || fail "radio-config broken: exit $rc"
untouched "radio-config broken"
ok "detect --if-none for set-mode: no remount and no unit touched; a radio-config that cannot run is exit 1, no port opened"

for args in "" bogus save "save 1 2 3 4" "save 1 2 3 4 5 6" "detect --nope" "detect --if-none x" "detect x"; do
  reset link705-tci
  # shellcheck disable=SC2086
  run $args; rc=$?
  [ "$rc" -eq 2 ] || fail "usage '$args': exit $rc"
  grep -q usage "$tmp/err" || fail "usage '$args': $(cat "$tmp/err")"
  [ ! -s "$tmp/calls" ] || fail "usage '$args': $(calls)"
done
ok "wrong use: exit 2, nothing done"

# --- with the real radio-config ---
real() {
  reset link705-tci; : > "$tmp/real"
  mkdir -p "$root/dev" "$root/proc/asound/card1"; : > "$root/dev/ttySC0"; : > "$root/dev/ttySC1"
  ln -s card1 "$root/proc/asound/DigirigZero"
}
real; run save 2060 /dev/ttySC0 19200 DTR DigirigZero || fail "real save: exit $?: $(cat "$tmp/err")"
holds "$saved" '{
  "rig_model": 2060,
  "rig_name": "Lab599 TX-500MP",
  "serial_port": "/dev/ttySC0",
  "baud_rate": 19200,
  "ptt_type": "DTR",
  "audio_device": "DigirigZero"
}' || fail "real save: $(cat "$saved")"
refused() {
  local want=$1; shift
  real; run save "$@"; rc=$?
  [ "$rc" -eq 2 ] || fail "real, refused '$*': exit $rc: $(cat "$tmp/err")"
  [ "$(cat "$tmp/err")" = "radio: $want" ] || fail "real, refused '$*': $(cat "$tmp/err")"
  untouched "real, refused '$*'"
}
good=(2060 /dev/ttySC0 19200 DTR DigirigZero)
refused model 9 "${good[@]:1}"
refused port 2060 /dev/ttyUSB0 19200 DTR DigirigZero
refused sound "${good[@]:0:4}" Nothing
refused value 2060 /dev/ttySC0 1200 DTR DigirigZero
refused value 2060 /dev/ttySC0 19200 CW DigirigZero
# A value that begins with - is a value, never an option.
refused model --models=/etc/hosts "${good[@]:1}"
refused model -h "${good[@]:1}"
refused port 2060 --root=/ 19200 DTR DigirigZero
refused port 2060 -1 19200 DTR DigirigZero
refused value 2060 /dev/ttySC0 -1 DTR DigirigZero
refused value 2060 /dev/ttySC0 19200 --skip DigirigZero
refused sound "${good[@]:0:4}" --serial-dir=/tmp
refused sound "${good[@]:0:4}" ''
real
printf 'TCI_RADIO=tx500mp\nCAT_DEVICE=/dev/ttySC0\nCAT_BAUD=9600\nTCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0\nTCI_DEVICE_NAME=Lab599 TX-500MP\n' > "$tmp/detect.out"
run detect || fail "real detect: exit $?: $(cat "$tmp/err")"
holds "$saved" "${old/ttySC1/ttySC0}" || fail "real detect: $(cat "$saved")"
ok "with the real radio-config: a save, a detect, and every refusal, a value beginning with - among them: exit 2, nothing stopped, opened or written"
