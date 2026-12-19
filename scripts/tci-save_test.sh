#!/usr/bin/env bash
# Tests for deploy/helpers/tci-save.sh: the Initialize page's "Radio for the
# TCI Server". The radio's keys of tci.env from its profile and the chosen
# port, the server's own keys kept, nothing sent to the radio, and TCI
# restarted only when it runs.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/tci-save.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"; serial="$tmp/serial"; radios="$root/usr/local/share/link705/radios"
mkdir -p "$tmp/bin" "$tmp/lib" "$radios" "$serial"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/radios/tx500mp.model" "$repo/deploy/radios/qmx.model" "$radios/"
printf 'NAME=Emulator Only\nBAUDS=9600\nSOUND_CARD=Device\n' > "$radios/plain.model"
: > "$serial/usb-QMX"; : > "$serial/usb-other"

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
# Nothing may be sent to the radio.
for p in benchprobe rigctl; do printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n' "$p" "$tmp" > "$tmp/bin/$p"; done
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" LINK705_SERIAL_DIRS="$serial"
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}/radio-busy" "${tmp:?}/gpsd-fails" "${etc:?}"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; mkdir -p "$etc"
  cp "$repo/deploy/tci.env.example" "$etc/tci.env"
  printf 'TCI_MAX_TX_SECONDS=60\n' >> "$etc/tci.env"
  chmod 0644 "$etc/tci.env"
  [ -z "${1:-}" ] || echo active > "$tmp/active.$1"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
key() { sed -n "s/^$1=//p" "$etc/tci.env" | tail -n 1; }
qmx="$serial/usb-QMX"

reset
run qmx "$qmx" 115200 || fail "qmx: exit $?: $(cat "$tmp/err")"
[ "$(key TCI_RADIO)" = qmx ] || fail "qmx: TCI_RADIO=$(key TCI_RADIO)"
[ "$(key CAT_DRIVER)" = hamlib ] || fail "qmx: CAT_DRIVER=$(key CAT_DRIVER)"
[ "$(key CAT_DEVICE)" = "$qmx" ] || fail "qmx: CAT_DEVICE=$(key CAT_DEVICE)"
[ "$(key CAT_BAUD)" = 115200 ] || fail "qmx: CAT_BAUD=$(key CAT_BAUD)"
[ "$(key HAMLIB_MODEL)" = 2057 ] || fail "qmx: HAMLIB_MODEL=$(key HAMLIB_MODEL)"
[ "$(key HAMLIB_DIGU)" = PKTLSB ] || fail "qmx: HAMLIB_DIGU=$(key HAMLIB_DIGU)"
[ "$(key HAMLIB_DIGL)" = none ] || fail "qmx: HAMLIB_DIGL=$(key HAMLIB_DIGL)"
[ "$(key TCI_AUDIO_DEVICE)" = "plughw:CARD=Transceiver,DEV=0" ] || fail "qmx: TCI_AUDIO_DEVICE=$(key TCI_AUDIO_DEVICE)"
[ "$(key TCI_DEVICE_NAME)" = "QRP Labs QMX+" ] || fail "qmx: TCI_DEVICE_NAME=$(key TCI_DEVICE_NAME)"
[ "$(key TCI_MAX_TX_SECONDS)" = 60 ] || fail "qmx: the server's own key was not kept"
[ "$(grep -c '^CAT_DRIVER=' "$etc/tci.env")" -eq 1 ] || fail "qmx: CAT_DRIVER written twice"
grep -q '^# Settings for link705-tci.service' "$etc/tci.env" || fail "qmx: the comments were lost"
[ "$(cat "$tmp/opts")" = ro ] || fail "qmx: the card was left writable"
grep -q -E '^(benchprobe|rigctl)' "$tmp/calls" && fail "qmx: something was sent to the radio: $(calls)"
grep -q 'systemctl restart' "$tmp/calls" && fail "qmx: TCI restarted while it was not running: $(calls)"
ok "a Hamlib radio: its profile's keys and the port, the server's own keys and the comments kept, the card read-only again, nothing sent to the radio"

reset
mkdir -p "$serial"; : > "$serial/usb-Digirig"
run tx500mp "$serial/usb-Digirig" 9600 || fail "tx500mp: exit $?: $(cat "$tmp/err")"
[ "$(key CAT_DRIVER)" = lab599 ] || fail "tx500mp: CAT_DRIVER=$(key CAT_DRIVER)"
[ "$(key HAMLIB_MODEL)" = "" ] || fail "tx500mp: HAMLIB_MODEL=$(key HAMLIB_MODEL)"
[ "$(key HAMLIB_DIGU)" = "" ] || fail "tx500mp: HAMLIB_DIGU=$(key HAMLIB_DIGU)"
[ "$(key TCI_AUDIO_DEVICE)" = "plughw:CARD=Device,DEV=0" ] || fail "tx500mp: TCI_AUDIO_DEVICE=$(key TCI_AUDIO_DEVICE)"
ok "the TX-500MP: the built-in driver, and no Hamlib keys left from an earlier radio"

reset link705-tci
run qmx "$qmx" 115200 || fail "running: exit $?: $(cat "$tmp/err")"
grep -q -x 'systemctl restart link705-tci' "$tmp/calls" || fail "running: not restarted: $(calls)"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1); r=$(grep -n 'systemctl restart' "$tmp/calls" | cut -d: -f1)
[ "$r" -gt "$w" ] || fail "running: restarted before the card was closed: $(calls)"
ok "TCI running: restarted with the new radio, once the card is read-only again"

# gpsd lets go of a port that is now the TCI radio's: try-restart (only if it
# runs), after the card is read-only again and before the TCI server starts
# on that port. Its failure does not fail the save.
reset link705-tci
run qmx "$qmx" 115200 || fail "gpsd: exit $?: $(cat "$tmp/err")"
[ "$(grep -c -x 'systemctl try-restart link705-gpsd' "$tmp/calls")" -eq 1 ] || fail "gpsd: not try-restarted once: $(calls)"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1); g=$(grep -n 'try-restart link705-gpsd' "$tmp/calls" | cut -d: -f1)
r=$(grep -n 'systemctl restart link705-tci' "$tmp/calls" | cut -d: -f1)
[ "$g" -gt "$w" ] && [ "$g" -lt "$r" ] || fail "gpsd: not between the card closing and the TCI restart: $(calls)"
reset; : > "$tmp/gpsd-fails"
run qmx "$qmx" 115200 || fail "gpsd fails: the save failed: exit $?: $(cat "$tmp/err")"
[ "$(key CAT_DEVICE)" = "$qmx" ] || fail "gpsd fails: not saved"
grep -q gpsd "$tmp/err" || fail "gpsd fails: nothing said"
ok "gpsd_released_after_save: try-restart link705-gpsd after the save, before the TCI server; its failure is said, not fatal"

reset
rm "$etc/tci.env"
run qmx "$qmx" 115200 || fail "no file: exit $?: $(cat "$tmp/err")"
[ "$(key CAT_DRIVER)" = hamlib ] || fail "no file: CAT_DRIVER=$(key CAT_DRIVER)"
[ "$(stat -f %Lp "$etc/tci.env" 2>/dev/null || stat -c %a "$etc/tci.env")" = 644 ] || fail "no file: mode"
ok "without a settings file, one is made (0644)"

for args in "plain $qmx 9600" "qmx $qmx 9600" "qmx $serial/usb-gone 115200" "qmx /etc/passwd 115200" "QMX $qmx 115200" "../x $qmx 115200" "nosuch $qmx 115200" "qmx $qmx" "qmx $serial/../serial/usb-QMX 115200"; do
  reset
  # shellcheck disable=SC2086
  run $args; rc=$?
  [ "$rc" -eq 2 ] || fail "refused '$args': exit $rc"
  [ -s "$tmp/err" ] || fail "refused '$args': no message"
  grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "refused '$args': changed things: $(calls)"
done
ok "refused, nothing opened or written: a profile without a TCI driver, a baud not the profile's, a port not listed, a bad or unknown profile, too few words"

reset
printf 'CAT_DRIVER=hamlib\nCAT_DEVICE=%s/usb-unplugged\n' "$serial" > "$etc/tci.env"
run qmx "$serial/usb-unplugged" 115200 || fail "saved port: exit $?: $(cat "$tmp/err")"
ok "the port already saved is accepted while it is unplugged"

reset; : > "$tmp/radio-busy"
run qmx "$qmx" 115200; rc=$?
[ "$rc" -eq 1 ] || fail "busy: exit $rc"
grep -q 'another action is in progress' "$tmp/err" || fail "busy: $(cat "$tmp/err")"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "busy: changed things: $(calls)"
ok "radio busy: exit 1, nothing changed"
