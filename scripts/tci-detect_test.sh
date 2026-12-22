#!/usr/bin/env bash
# Tests for deploy/helpers/tci-detect.sh: switching TCI on (and Detect again)
# asks the radios, writes the radio keys of tci.env and the found list in one
# open of the card, and keeps everything else. The detector itself is a fake
# here; its own tests are tci/tests/test_detect.py.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/tci-detect.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"; var="$root/var/lib/link705"; radios="$root/usr/local/share/link705/radios"
mkdir -p "$tmp/bin" "$tmp/lib" "$radios"
cp "$repo/deploy/helpers/card-lib.sh" "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"

cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
case "\$1" in
  is-active) cat "$tmp/active.\$2" 2>/dev/null || echo inactive ;;
  is-enabled) [ -e "$tmp/enabled.\$2" ] && echo enabled || { echo disabled; exit 1; } ;;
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
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
# The fake detector: records its arguments, writes the found file named by
# --found (only when the card is writable, as the real one writes next to it
# in a temporary place), prints $tmp/detect.out and exits $tmp/detect.rc.
cat > "$tmp/bin/fakepython" <<EOT
#!/bin/bash
# The GPS lookup (the config's gps_device) goes to the real python3.
case "\$*" in *link705tci*) ;; *) exec "$(command -v python3)" "\$@" ;; esac
echo "python \$*" >> "$tmp/calls"
f=""; prev=""
for a in "\$@"; do [ "\$prev" = --found ] && f=\$a; prev=\$a; done
[ -z "\$f" ] || echo '{"found": [], "notes": []}' > "\$f"
cat "$tmp/detect.out"
exit \$(cat "$tmp/detect.rc")
EOT
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" \
  TCI_PYTHON="$tmp/bin/fakepython" TCI_PYDIR="$tmp/pydir" LINK705_RADIOS="$radios"
unset LINK705_RADIO_HELD LINK705_CARD_HELD
picked='TCI_RADIO=qmx
CAT_DRIVER=hamlib
CAT_DEVICE=/dev/serial/by-id/usb-QMX
CAT_BAUD=115200
HAMLIB_MODEL=2057
HAMLIB_DIGU=PKTLSB
HAMLIB_DIGL=none
TCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0
TCI_AUDIO_CHANNEL=
TCI_DEVICE_NAME=QRP Labs QMX+
TCI_PIN=
TCI_FOUND_HOW=usb name'
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}"/enabled.* "${tmp:?}/radio-busy" "${root:?}"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; mkdir -p "$etc" "$var" "$root/run/link705-tci"
  cp "$repo/deploy/tci.env.example" "$etc/tci.env"
  printf 'TCI_MAX_TX_SECONDS=60\nTCI_PIN=tx500mp@/dev/ttySC0\nCAT_DEVICE=/dev/old\n' >> "$etc/tci.env"
  chmod 0644 "$etc/tci.env"
  printf '%s\n' "$picked" > "$tmp/detect.out"; echo 0 > "$tmp/detect.rc"
  [ -z "${1:-}" ] || echo active > "$tmp/active.$1"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
key() { sed -n "s/^$1=//p" "$etc/tci.env" | tail -n 1; }
line() { grep -n -m1 -e "$1" "$tmp/calls" | cut -d: -f1; }

reset
run; rc=$?
[ "$rc" -eq 0 ] || fail "picked: exit $rc: $(cat "$tmp/err")"
[ "$(key TCI_RADIO)" = qmx ] || fail "picked: TCI_RADIO=$(key TCI_RADIO)"
[ "$(key CAT_DEVICE)" = /dev/serial/by-id/usb-QMX ] || fail "picked: CAT_DEVICE=$(key CAT_DEVICE)"
[ "$(grep -c '^CAT_DEVICE=' "$etc/tci.env")" -eq 1 ] || fail "picked: CAT_DEVICE twice"
[ "$(key TCI_DEVICE_NAME)" = "QRP Labs QMX+" ] || fail "picked: TCI_DEVICE_NAME=$(key TCI_DEVICE_NAME)"
[ "$(key TCI_FOUND_HOW)" = "usb name" ] || fail "picked: TCI_FOUND_HOW=$(key TCI_FOUND_HOW)"
[ -s "$var/tci-found.json" ] || fail "picked: no found list"
[ "$(stat -f %Lp "$var/tci-found.json" 2>/dev/null || stat -c %a "$var/tci-found.json")" = 644 ] || fail "picked: found list mode"
[ "$(key TCI_MAX_TX_SECONDS)" = 60 ] || fail "picked: the server's own key was lost"
grep -q '^# Settings for link705-tci.service' "$etc/tci.env" || fail "picked: comments lost"
[ "$(cat "$tmp/opts")" = ro ] || fail "picked: card left writable"
ok "a radio found: its keys in tci.env, the found list written, comments and other keys kept, the card read-only again"

reset
run || fail "one open: exit $?"
[ "$(grep -c 'remount,rw' "$tmp/calls")" -eq 1 ] || fail "one open: $(calls)"
[ "$(grep -c 'remount,ro' "$tmp/calls")" -eq 1 ] || fail "one open: $(calls)"
ok "tci.env and the found list are written in one open of the card"

reset
run
grep -q -e '-m link705tci.detect' "$tmp/calls" || grep -q 'link705tci.detect' "$tmp/calls" || fail "args: $(calls)"
grep -q -e '--pin tx500mp@/dev/ttySC0' "$tmp/calls" || fail "the saved pin was not passed: $(calls)"
grep -q -e '--radios '"$radios" "$tmp/calls" || fail "args: $(calls)"
grep -q -e ' --skip ' "$tmp/calls" && fail "--skip without a GPS port: $(calls)"
reset
printf '{"gps_device": "/dev/ttyUSB7"}\n' > "$etc/config.json"
run
grep -q -e '--skip /dev/ttyUSB7' "$tmp/calls" || fail "the GPS port was not skipped: $(calls)"
reset
printf '{"gps_device": ""}\n' > "$etc/config.json"
run
grep -q -e ' --skip ' "$tmp/calls" && fail "--skip with an empty GPS port: $(calls)"
ok "the detector is asked with the saved pin, and --skip only for a saved GPS port"

reset
printf 'GPS_PORT=usb-Some_GPS-if00\n' > "$etc/gps.env"
run
grep -q -e '--skip /dev/serial/by-id/usb-Some_GPS-if00' "$tmp/calls" || fail "the GPS tab's port was not skipped: $(calls)"
reset
printf 'GPS_PORT=/dev/serial/by-id/usb-Other_GPS-if00\nGPS_PORT=usb-Last_GPS-if00\n' > "$etc/gps.env"
run
grep -q -e '--skip /dev/serial/by-id/usb-Last_GPS-if00' "$tmp/calls" || fail "the last GPS_PORT line wins: $(calls)"
grep -q -e 'usb-Other_GPS' "$tmp/calls" && fail "an earlier GPS_PORT line was used: $(calls)"
reset
printf 'GPS_PORT=\n' > "$etc/gps.env"
run
grep -q -e ' --skip ' "$tmp/calls" && fail "--skip with an empty GPS tab port: $(calls)"
rm -f "$etc/gps.env"
ok "the port chosen on the GPS tab is skipped too, never opened"

reset
printf '' > "$tmp/detect.out"; echo 3 > "$tmp/detect.rc"
run; rc=$?
[ "$rc" -eq 3 ] || fail "no radio: exit $rc"
for k in TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL TCI_AUDIO_DEVICE TCI_AUDIO_CHANNEL TCI_DEVICE_NAME TCI_FOUND_HOW; do
  grep -q "^$k=\$" "$etc/tci.env" || fail "no radio: $k is not empty: $(grep "^$k=" "$etc/tci.env")"
done
[ "$(key TCI_PIN)" = tx500mp@/dev/ttySC0 ] || fail "no radio: TCI_PIN=$(key TCI_PIN)"
[ "$(key TCI_MAX_TX_SECONDS)" = 60 ] || fail "no radio: other key lost"
[ -s "$var/tci-found.json" ] || fail "no radio: found list not written"
[ "$(cat "$tmp/opts")" = ro ] || fail "no radio: card left writable"
ok "no radio: exit 3, the radio keys empty, the pin kept, the found list still written"

reset
printf 'oops\n' > "$tmp/detect.out"; echo 1 > "$tmp/detect.rc"
run; rc=$?
[ "$rc" -eq 1 ] || fail "detector failed: exit $rc"
[ "$(key CAT_DEVICE)" = /dev/old ] || fail "detector failed: tci.env changed"
grep -q 'remount' "$tmp/calls" && fail "detector failed: the card was opened: $(calls)"
ok "the detector failing: exit 1, nothing written, the card not opened"

for unit in qft8-bridge link705d; do
  reset "$unit"
  run; rc=$?
  [ "$rc" -eq 1 ] || fail "$unit running: exit $rc"
  grep -q "$unit" "$tmp/err" || fail "$unit running: no message: $(cat "$tmp/err")"
  grep -q -e 'python' -e 'remount' -e 'systemctl stop' "$tmp/calls" && fail "$unit running: did something: $(calls)"
done
ok "the bridge or link705d running: exit 1, nothing opened or written"

reset; : > "$tmp/radio-busy"
run; rc=$?
[ "$rc" -eq 1 ] || fail "busy: exit $rc"
grep -q 'another action is in progress' "$tmp/err" || fail "busy: $(cat "$tmp/err")"
grep -q -e 'python' -e 'remount' "$tmp/calls" && fail "busy: did something"
LINK705_RADIO_HELD=1 run; rc=$?
[ "$rc" -eq 0 ] || fail "radio held by the caller: exit $rc: $(cat "$tmp/err")"
ok "radio busy: exit 1; with LINK705_RADIO_HELD=1 the lock is not taken"

reset
LINK705_CARD_HELD=1 run || fail "card held: exit $?: $(cat "$tmp/err")"
grep -q 'mount' "$tmp/calls" && fail "card held: remounted: $(calls)"
[ "$(key TCI_RADIO)" = qmx ] || fail "card held: not written"
ok "with LINK705_CARD_HELD=1 there is no remount"

reset; touch "$root/run/link705-tci/serving"
run || fail "serving: exit $?"
[ ! -e "$root/run/link705-tci/serving" ] || fail "the serving record was not removed"
ok "the record of the radio being served is removed"

reset link705-tci; touch "$tmp/enabled.link705-tci"
run --again || fail "again: exit $?: $(cat "$tmp/err")"
s=$(line 'systemctl stop link705-tci'); p=$(line 'python'); st=$(line 'systemctl start link705-tci'); rf=$(line 'systemctl reset-failed link705-tci')
[ -n "$s" ] && [ -n "$p" ] && [ -n "$st" ] && [ -n "$rf" ] || fail "again: missing calls: $(calls)"
[ "$s" -lt "$p" ] || fail "again: stopped after the detector ran: $(calls)"
[ "$p" -lt "$rf" ] && [ "$rf" -lt "$st" ] || fail "again: reset-failed/start order: $(calls)"
ro=$(line 'remount,ro'); [ "$st" -gt "$ro" ] || fail "again: started before the card was closed: $(calls)"
ok "--again: the unit is stopped first, started (after reset-failed and the card closing) when enabled"

reset
run --again || fail "again, not enabled: exit $?"
grep -q 'systemctl stop link705-tci' "$tmp/calls" || fail "again, not enabled: not stopped"
grep -q 'systemctl start' "$tmp/calls" && fail "again, not enabled: started: $(calls)"
reset link705-tci; touch "$tmp/enabled.link705-tci"
run || fail "no again: exit $?"
grep -q -e 'systemctl stop' -e 'systemctl start' "$tmp/calls" && fail "without --again the unit was touched: $(calls)"
ok "--again stops the unit but starts it only when enabled; without --again the unit is not touched"

reset
printf '' > "$tmp/detect.out"; echo 3 > "$tmp/detect.rc"; touch "$tmp/enabled.link705-tci"
run --again; rc=$?
[ "$rc" -eq 3 ] || fail "again, no radio: exit $rc"
grep -q 'systemctl start link705-tci' "$tmp/calls" || fail "again, no radio: the unit was not started (it waits for a radio): $(calls)"
ok "--again with no radio: exit 3, the unit still started (it waits for a radio)"

# Varanny holds the same ports: with --again it is stopped before the detector
# and, when enabled, started after reset-failed and the card closing; the TCI
# server (not enabled) is not started.
reset link705-varanny; touch "$tmp/enabled.link705-varanny"
run --again || fail "varanny again: exit $?: $(cat "$tmp/err")"
s=$(line 'systemctl stop link705-varanny'); p=$(line 'python'); rf=$(line 'systemctl reset-failed link705-varanny'); st=$(line 'systemctl start link705-varanny')
[ -n "$s" ] && [ -n "$p" ] && [ -n "$rf" ] && [ -n "$st" ] || fail "varanny again: missing calls: $(calls)"
[ "$s" -lt "$p" ] && [ "$p" -lt "$rf" ] && [ "$rf" -lt "$st" ] || fail "varanny again: order: $(calls)"
ro=$(line 'remount,ro'); [ "$st" -gt "$ro" ] || fail "varanny again: started before the card was closed: $(calls)"
grep -q 'systemctl start link705-tci' "$tmp/calls" && fail "varanny again: the TCI server was started: $(calls)"
reset
run --again || fail "varanny off, again: exit $?"
grep -q -E 'systemctl (start|stop|restart|reset-failed) link705-varanny' "$tmp/calls" && fail "varanny off, again: the unit was touched: $(calls)"
reset link705-varanny
run --again || fail "varanny not enabled, again: exit $?"
grep -q 'systemctl stop link705-varanny' "$tmp/calls" || fail "varanny not enabled: not stopped"
grep -q 'systemctl start link705-varanny' "$tmp/calls" && fail "varanny not enabled: started: $(calls)"
reset link705-varanny; touch "$tmp/enabled.link705-varanny"
run || fail "varanny, no again: exit $?"
grep -q -E 'systemctl (start|stop|restart|reset-failed) link705-varanny' "$tmp/calls" && fail "varanny, no again: the unit was touched: $(calls)"
ok "--again: Varanny is stopped first and started again when enabled (after reset-failed and the card closing), left alone when it was not running, never started when not enabled; without --again untouched"

# An enabled Varanny that had failed is revived by Detect again, as the TCI
# server is: reset-failed and started once the card is closed.
reset; echo failed > "$tmp/active.link705-varanny"; touch "$tmp/enabled.link705-varanny"
run --again || fail "varanny failed, again: exit $?: $(cat "$tmp/err")"
p=$(line 'python'); rf=$(line 'systemctl reset-failed link705-varanny'); st=$(line 'systemctl start link705-varanny'); ro=$(line 'remount,ro')
[ -n "$rf" ] && [ -n "$st" ] || fail "varanny failed, again: not revived: $(calls)"
[ "$p" -lt "$rf" ] && [ "$rf" -lt "$st" ] && [ "$st" -gt "$ro" ] || fail "varanny failed, again: order: $(calls)"
reset; echo failed > "$tmp/active.link705-varanny"
run --again || fail "varanny failed, not enabled, again: exit $?"
grep -q -E 'systemctl (start|reset-failed) link705-varanny' "$tmp/calls" && fail "varanny failed, not enabled: started: $(calls)"
ok "--again: an enabled Varanny that had failed is reset and started again once the card is closed, as the TCI server is; a failed one that is not enabled is not"

for args in "--nope" "again" "--again x"; do
  reset
  # shellcheck disable=SC2086
  run $args; rc=$?
  [ "$rc" -eq 2 ] || fail "usage '$args': exit $rc"
  [ -s "$tmp/err" ] || fail "usage '$args': no message"
  grep -q -e 'python' -e 'remount' "$tmp/calls" && fail "usage '$args': did something"
done
ok "bad usage: exit 2, nothing done"

reset link705-tci; touch "$tmp/enabled.link705-tci"
printf 'oops\n' > "$tmp/detect.out"; echo 1 > "$tmp/detect.rc"
cp "$etc/tci.env" "$tmp/env.before"
run --again; rc=$?
[ "$rc" -eq 1 ] || fail "again, detector fails: exit $rc"
s=$(line 'systemctl stop link705-tci'); p=$(line 'python'); st=$(line 'systemctl start link705-tci')
[ -n "$s" ] && [ -n "$p" ] && [ -n "$st" ] && [ "$s" -lt "$p" ] && [ "$p" -lt "$st" ] || fail "again, detector fails: stop/python/start: $(calls)"
cmp -s "$tmp/env.before" "$etc/tci.env" || fail "again, detector fails: tci.env changed"
ok "--again with a failing detector: exit 1, the unit stopped before python and started after, tci.env unchanged"

reset link705-tci; touch "$tmp/enabled.link705-tci"
printf 'TCI_RADIO=qmx"x\n' > "$tmp/detect.out"
cp "$etc/tci.env" "$tmp/env.before"
run --again; rc=$?
[ "$rc" -eq 1 ] || fail "again, unsafe value: exit $rc"
grep -q 'systemctl start link705-tci' "$tmp/calls" || fail "again, unsafe value: not started: $(calls)"
cmp -s "$tmp/env.before" "$etc/tci.env" || fail "again, unsafe value: tci.env changed"
ok "--again with an unsafe value: exit 1, the unit started again, tci.env unchanged"

reset link705-tci
printf 'oops\n' > "$tmp/detect.out"; echo 1 > "$tmp/detect.rc"
run --again; rc=$?
[ "$rc" -eq 1 ] || fail "again, disabled, detector fails: exit $rc"
grep -q 'systemctl stop link705-tci' "$tmp/calls" || fail "again, disabled: not stopped"
grep -q 'systemctl start' "$tmp/calls" && fail "again, disabled: started: $(calls)"
ok "--again on a disabled unit with a failing detector: not started"
