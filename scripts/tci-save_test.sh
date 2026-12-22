#!/usr/bin/env bash
# Tests for deploy/helpers/tci-save.sh: the TCI tab's radio choice, Automatic
# or a pin <profile>@<port>, taken from the found list that tci-detect wrote.
# The detector (its "choose" command) is a fake here; the real one is tested
# in tci/tests/test_detect.py. tci.env gets the radio's keys and TCI_PIN, the
# server's own keys stay, nothing is sent to a radio, and TCI is restarted
# only when it runs.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/tci-save.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"; var="$root/var/lib/link705"; radios="$root/usr/local/share/link705/radios"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"

cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
[ "\$1" = try-restart ] && [ -e "$tmp/gpsd-fails" ] && exit 1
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
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
# The fake detector: records its arguments, prints $tmp/choose.out, exits
# $tmp/choose.rc (0 picked, 3 not in the list).
cat > "$tmp/bin/fakepython" <<EOT
#!/bin/bash
echo "python \$*" >> "$tmp/calls"
cat "$tmp/choose.out"
exit \$(cat "$tmp/choose.rc")
EOT
# Nothing may be sent to the radio.
for p in benchprobe rigctl; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$p" "$tmp" > "$tmp/bin/$p"; done
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" \
  TCI_PYTHON="$tmp/bin/fakepython" TCI_PYDIR="$tmp/pydir" LINK705_RADIOS="$radios"
unset LINK705_RADIO_HELD LINK705_CARD_HELD
qmx_out='TCI_RADIO=qmx
CAT_DRIVER=hamlib
CAT_DEVICE=/dev/serial/by-id/usb-QMX
CAT_BAUD=115200
HAMLIB_MODEL=2057
HAMLIB_DIGU=PKTLSB
HAMLIB_DIGL=none
TCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0
TCI_AUDIO_CHANNEL=
TCI_DEVICE_NAME=QRP Labs QMX+
TCI_PIN=qmx@/dev/serial/by-id/usb-QMX
TCI_FOUND_HOW=usb name'
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}/radio-busy" "${tmp:?}/gpsd-fails" "${root:?}"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; mkdir -p "$etc" "$var"
  cp "$repo/deploy/tci.env.example" "$etc/tci.env"
  printf 'TCI_MAX_TX_SECONDS=60\n' >> "$etc/tci.env"
  chmod 0644 "$etc/tci.env"
  echo '{"found": [], "notes": []}' > "$var/tci-found.json"
  printf '%s\n' "$qmx_out" > "$tmp/choose.out"; echo 0 > "$tmp/choose.rc"
  [ -z "${1:-}" ] || echo active > "$tmp/active.$1"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
key() { sed -n "s/^$1=//p" "$etc/tci.env" | tail -n 1; }
pin=qmx@/dev/serial/by-id/usb-QMX

reset
run "$pin" || fail "pin: exit $?: $(cat "$tmp/err")"
grep -q -e '-m link705tci.detect' -e 'link705tci.detect' "$tmp/calls" || fail "pin: the detector was not asked: $(calls)"
grep -q -e 'choose' "$tmp/calls" && grep -q -e "--pin $pin" "$tmp/calls" || fail "pin: wrong arguments: $(calls)"
grep -q -e "--found $var/tci-found.json" "$tmp/calls" || fail "pin: wrong found file: $(calls)"
[ "$(key TCI_RADIO)" = qmx ] || fail "pin: TCI_RADIO=$(key TCI_RADIO)"
[ "$(key CAT_DRIVER)" = hamlib ] || fail "pin: CAT_DRIVER=$(key CAT_DRIVER)"
[ "$(key CAT_DEVICE)" = /dev/serial/by-id/usb-QMX ] || fail "pin: CAT_DEVICE=$(key CAT_DEVICE)"
[ "$(key CAT_BAUD)" = 115200 ] || fail "pin: CAT_BAUD=$(key CAT_BAUD)"
[ "$(key HAMLIB_MODEL)" = 2057 ] || fail "pin: HAMLIB_MODEL=$(key HAMLIB_MODEL)"
[ "$(key HAMLIB_DIGL)" = none ] || fail "pin: HAMLIB_DIGL=$(key HAMLIB_DIGL)"
[ "$(key TCI_AUDIO_DEVICE)" = "plughw:CARD=Transceiver,DEV=0" ] || fail "pin: TCI_AUDIO_DEVICE=$(key TCI_AUDIO_DEVICE)"
[ "$(key TCI_DEVICE_NAME)" = "QRP Labs QMX+" ] || fail "pin: TCI_DEVICE_NAME=$(key TCI_DEVICE_NAME)"
[ "$(key TCI_PIN)" = "$pin" ] || fail "pin: TCI_PIN=$(key TCI_PIN)"
[ "$(key TCI_MAX_TX_SECONDS)" = 60 ] || fail "pin: the server's own key was not kept"
[ "$(grep -c '^CAT_DRIVER=' "$etc/tci.env")" -eq 1 ] || fail "pin: CAT_DRIVER written twice"
grep -q '^# Settings for link705-tci.service' "$etc/tci.env" || fail "pin: the comments were lost"
[ "$(cat "$tmp/opts")" = ro ] || fail "pin: the card was left writable"
grep -q -E '^(benchprobe|rigctl)' "$tmp/calls" && fail "pin: something was sent to the radio: $(calls)"
grep -q 'systemctl restart' "$tmp/calls" && fail "pin: TCI restarted while it was not running: $(calls)"
ok "a pin from the found list: the radio's keys and TCI_PIN written, the server's own keys and comments kept, the card read-only again, nothing sent to a radio"

reset
printf 'TCI_PIN=tx500mp@/dev/ttySC0\n' >> "$etc/tci.env"
run auto || fail "auto: exit $?: $(cat "$tmp/err")"
grep -q -e "--pin auto" "$tmp/calls" || fail "auto: wrong arguments: $(calls)"
[ "$(key TCI_PIN)" = "" ] || fail "auto: TCI_PIN=$(key TCI_PIN)"
[ "$(grep -c '^TCI_PIN=' "$etc/tci.env")" -eq 1 ] || fail "auto: TCI_PIN twice"
[ "$(key TCI_RADIO)" = qmx ] || fail "auto: TCI_RADIO=$(key TCI_RADIO)"
ok "Automatic: TCI_PIN written empty, the first radio of the found list chosen"

reset
printf '' > "$tmp/choose.out"; echo 3 > "$tmp/choose.rc"
printf 'TCI_RADIO=qmx\nTCI_PIN=qmx@/dev/x\n' >> "$etc/tci.env"
run auto || fail "auto, nothing found: exit $?: $(cat "$tmp/err")"
[ "$(key TCI_RADIO)" = "" ] || fail "auto, nothing found: TCI_RADIO=$(key TCI_RADIO)"
[ "$(key TCI_PIN)" = "" ] || fail "auto, nothing found: TCI_PIN=$(key TCI_PIN)"
ok "Automatic with nothing in the found list: the radio keys empty, no refusal"

# gpsd lets go of a port that is now the TCI radio's: try-restart (only if it
# runs), after the card is read-only again and before the TCI server starts
# on that port. Its failure does not fail the save.
reset link705-tci
run "$pin" || fail "gpsd: exit $?: $(cat "$tmp/err")"
[ "$(grep -c -x 'systemctl try-restart link705-gpsd' "$tmp/calls")" -eq 1 ] || fail "gpsd: not try-restarted once: $(calls)"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1); g=$(grep -n 'try-restart link705-gpsd' "$tmp/calls" | cut -d: -f1)
r=$(grep -n -x 'systemctl stop link705-tci' "$tmp/calls" | cut -d: -f1)
[ "$g" -gt "$w" ] && [ "$g" -lt "$r" ] || fail "gpsd: not between the card closing and the TCI server's stop and start: $(calls)"
reset; : > "$tmp/gpsd-fails"
run "$pin" || fail "gpsd fails: the save failed: exit $?: $(cat "$tmp/err")"
[ "$(key TCI_PIN)" = "$pin" ] || fail "gpsd fails: not saved"
grep -q gpsd "$tmp/err" || fail "gpsd fails: nothing said"
ok "gpsd_released_after_save: try-restart link705-gpsd after the save, before the TCI server; its failure is said, not fatal"

reset
printf '' > "$tmp/choose.out"; echo 3 > "$tmp/choose.rc"
run "$pin"; rc=$?
[ "$rc" -eq 2 ] || fail "pin not found: exit $rc"
[ -s "$tmp/err" ] || fail "pin not found: no message"
grep -q 'Detect again' "$tmp/err" || fail "pin not found: $(cat "$tmp/err")"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "pin not found: changed things: $(calls)"
[ "$(key TCI_PIN)" = "" ] && [ "$(key TCI_RADIO)" = "" ] || fail "pin not found: tci.env changed"
ok "a pin the found list no longer confirms: exit 2, nothing changed"

reset; rm "$var/tci-found.json"
for a in auto "$pin"; do
  run "$a"; rc=$?
  [ "$rc" -eq 2 ] || fail "no found list '$a': exit $rc"
  grep -q 'press Detect again first' "$tmp/err" || fail "no found list '$a': $(cat "$tmp/err")"
  grep -q -E '^(mount|systemctl|python)' "$tmp/calls" && fail "no found list '$a': did something: $(calls)"
done
ok "no found list: exit 2, \"press Detect again first\""

reset
echo 1 > "$tmp/choose.rc"; printf 'oops\n' > "$tmp/choose.out"
run "$pin"; rc=$?
[ "$rc" -eq 1 ] || fail "detector fails: exit $rc"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "detector fails: changed things: $(calls)"
ok "the detector failing: exit 1, nothing changed"

for a in "" "AUTO" "qmx" "qmx@" "@/dev/x" "QMX@/dev/x" "../x@/dev/x" "qmx@/dev/a b" "qmx@/dev/a;b" 'qmx@/dev/a"b' "auto x" "qmx@/dev/x y"; do
  reset
  # shellcheck disable=SC2086
  if [ "$a" = "auto x" ] || [ "$a" = "qmx@/dev/x y" ]; then run "${a%% *}" "${a#* }"; else run "$a"; fi; rc=$?
  [ "$rc" -eq 2 ] || fail "refused '$a': exit $rc"
  [ -s "$tmp/err" ] || fail "refused '$a': no message"
  grep -q -E '^(mount|systemctl|python)' "$tmp/calls" && fail "refused '$a': changed things: $(calls)"
done
run; [ $? -eq 2 ] || fail "no argument: not refused"
ok "refused, nothing run: no argument, two, a bad profile, a missing part, characters tci.env must not hold"

reset link705-tci
mkdir -p "$root/run/link705-tci"; printf 'CAT_DRIVER=hamlib\nCAT_DEVICE=/dev/old\n' > "$root/run/link705-tci/serving"
run "$pin" || fail "running: exit $?: $(cat "$tmp/err")"
grep -q 'systemctl restart' "$tmp/calls" && fail "running: restarted (its stop must come first): $(calls)"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1)
s=$(grep -n -x 'systemctl stop link705-tci' "$tmp/calls" | cut -d: -f1)
b=$(grep -n -x 'systemctl start link705-tci' "$tmp/calls" | cut -d: -f1)
[ -n "$s" ] && [ -n "$b" ] || fail "running: not stopped and started: $(calls)"
[ "$s" -gt "$w" ] && [ "$b" -gt "$s" ] || fail "running: order (card closed, stop, start): $(calls)"
[ -e "$root/run/link705-tci/serving" ] && fail "running: the old run's serving file was left for the pages"
ok "TCI running: stopped (its stop returns the radio it served to receive), its serving record cleared, started with the new radio, once the card is read-only again"

reset link705-varanny
mkdir -p "$root/run/link705-varanny"; printf 'CAT_DRIVER=hamlib\nCAT_DEVICE=/dev/old\n' > "$root/run/link705-varanny/serving"
run "$pin" || fail "varanny running: exit $?: $(cat "$tmp/err")"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1)
s=$(grep -n -x 'systemctl stop link705-varanny' "$tmp/calls" | cut -d: -f1)
b=$(grep -n -x 'systemctl start link705-varanny' "$tmp/calls" | cut -d: -f1)
[ -n "$s" ] && [ -n "$b" ] || fail "varanny running: not stopped and started: $(calls)"
[ "$s" -gt "$w" ] && [ "$b" -gt "$s" ] || fail "varanny running: order (card closed, stop, start): $(calls)"
[ -e "$root/run/link705-varanny/serving" ] && fail "varanny running: the old run's serving file was left for the pages"
grep -q -E 'systemctl (start|stop|restart) link705-tci' "$tmp/calls" && fail "varanny running: the TCI server was touched: $(calls)"
reset
run "$pin" || fail "varanny stopped: exit $?"
grep -q -E 'systemctl (start|stop|restart) link705-varanny' "$tmp/calls" && fail "varanny stopped: touched: $(calls)"
reset link705-varanny; : > "$tmp/radio-busy"
run "$pin"; grep -q -E 'systemctl (start|stop|restart) link705-varanny' "$tmp/calls" && fail "varanny, radio busy: touched: $(calls)"
ok "Varanny running: stopped, its serving record cleared, started with the new radio, once the card is read-only again; the TCI server left alone; a stopped Varanny not started"

reset
rm "$etc/tci.env"
run "$pin" || fail "no file: exit $?: $(cat "$tmp/err")"
[ "$(key CAT_DRIVER)" = hamlib ] || fail "no file: CAT_DRIVER=$(key CAT_DRIVER)"
[ "$(stat -f %Lp "$etc/tci.env" 2>/dev/null || stat -c %a "$etc/tci.env")" = 644 ] || fail "no file: mode"
ok "without a settings file, one is made (0644)"

reset; : > "$tmp/radio-busy"
run "$pin"; rc=$?
[ "$rc" -eq 1 ] || fail "busy: exit $rc"
grep -q 'another action is in progress' "$tmp/err" || fail "busy: $(cat "$tmp/err")"
grep -q -E '^(mount|systemctl|python)' "$tmp/calls" && fail "busy: changed things: $(calls)"
ok "radio busy: exit 1, nothing changed"
