#!/usr/bin/env bash
# Tests for the gpsd unit, the udev rules, Debian's gpsd hotplug overrides and
# `gps hotplug <ttyname>`.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/gps.sh"
# A whole path without links: radio-config follows none.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
unit="$repo/deploy/link705-gpsd.service"
rules="$repo/deploy/link705-gps.rules"
hp="$repo/deploy/link705-gps-hotplug@.service"

grep -qx 'Restart=always' "$unit" && grep -qx 'RestartSec=5' "$unit" || fail "unit_restart_always"
grep -qx 'ExecStart=/usr/local/lib/link705/gps-run' "$unit" || fail "unit_restart_always: ExecStart"
grep -qx 'After=link705-gps-i2c@3.service link705-gps-i2c@1.service' "$unit" || fail "unit: After"
grep -qx 'WantedBy=multi-user.target' "$unit" || fail "unit: WantedBy"
ok unit_restart_always

# One rule, for every USB serial port: the chosen GPS port can be any of them,
# and `gps hotplug` decides (known, or the chosen port, never a radio's).
[ "$(grep -c '^[^#]' "$rules")" -eq 1 ] || fail "rules: not one rule"
grep -qx 'ACTION=="add", SUBSYSTEM=="tty", SUBSYSTEMS=="usb", TAG+="systemd", ENV{SYSTEMD_WANTS}+="link705-gps-hotplug@%k.service"' "$rules" || fail "rules: every USB tty: $(grep '^[^#]' "$rules")"
grep -q '^[^#]*RUN' "$rules" && fail "rules: RUN is not used"
grep -q 'ExecStart=/usr/local/lib/link705/gps hotplug %i' "$hp" || fail "hotplug unit ExecStart"
# the oneshot waits up to ~3 s for the by-id link and ~30 s for gpsd's socket
t=$(sed -n 's/^TimeoutStartSec=\([0-9]*\)$/\1/p' "$hp")
[ -n "$t" ] && [ "$t" -ge 45 ] || fail "hotplug unit: TimeoutStartSec does not cover the retries: '$t'"
ok rules_fire_on_every_usb_tty

grep -qx 'USBAUTO="false"' "$repo/deploy/gpsd.default" \
  && grep -qx 'START_DAEMON="false"' "$repo/deploy/gpsd.default" \
  && grep -qx 'DEVICES=""' "$repo/deploy/gpsd.default" || fail "gpsd_default_usbauto_false"
ok gpsd_default_usbauto_false

[ -f "$repo/deploy/gpsd-no-hotplug.rules" ] || fail "override rules file missing"
if grep -qv '^[[:space:]]*\(#.*\)\?$' "$repo/deploy/gpsd-no-hotplug.rules"; then fail "override_rules_file_empty_of_rules"; fi
ok override_rules_file_empty_of_rules

# gps hotplug
root="$tmp/root"; sys="$tmp/sys"; etc="$root/etc/link705"; byid="$root/dev/serial/by-id"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
printf '#!/bin/sh\nexec python3 -I "%s" "$@"\n' "$repo/deploy/helpers/radio-config.py" > "$tmp/lib/radio-config"; chmod 0755 "$tmp/lib/radio-config"
cat > "$tmp/bin/gpsdctl" <<EOT
#!/bin/sh
echo "gpsdctl \$* socket=\${GPSD_SOCKET:-} options=\${GPSD_OPTIONS:-}" >> "$tmp/calls"
# GPSDCTL_FAILS=n: the first n calls fail, as when gpsd is not listening yet
n=\$(grep -c . "$tmp/calls")
[ "\$n" -gt "\${GPSDCTL_FAILS:-0}" ]
EOT
chmod 0755 "$tmp/bin/gpsdctl"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_SYS="$tmp" LINK705_RUN="$tmp/run" \
  LINK705_LIB="$tmp/lib" LINK705_HOTPLUG_TRIES=1 LINK705_GPSDCTL_TRIES=3 LINK705_GPSDCTL_WAIT=0
QMX0=usb-QRP_Labs_QMX_Transceiver-if00
QMX5=usb-QRP_Labs_QMX_Transceiver-if05
UBLOX=usb-u-blox_AG_-_www.u-blox.com_u-blox_7_-_GPS_GNSS_Receiver-if00
OTHER=usb-FTDI_FT232R_USB_UART_A1234-if00-port0
# gpsd's control socket, as link705-gpsd makes it.
sock() { mkdir -p "$root/run"; python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$root/run/gpsd.sock"; }
reset() {
  rm -rf "${root:?}" "${sys:?}" "${tmp:?}/calls"
  mkdir -p "$byid" "$etc"; : > "$tmp/calls"; sock
}
added() { grep -qx "gpsdctl add /dev/$1 socket=$root/run/gpsd.sock options=-b -n" "$tmp/calls"; }
tty() {
  mkdir -p "$sys/devices/usb1/$1-dev/$1-dev:1.0" "$sys/class/tty/$1"
  : > "$root/dev/$1"
  [ -z "${2:-}" ] || echo "$2" > "$sys/devices/usb1/$1-dev/idVendor"
  ln -s "$sys/devices/usb1/$1-dev/$1-dev:1.0" "$sys/class/tty/$1/device"
}
link() { ln -s "../../$2" "$byid/$1"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }

reset; tty ttyACM0 1546; link "$UBLOX" ttyACM0
run hotplug ttyACM0 || fail "hotplug_ignored_when_switch_off: exit"
[ ! -s "$tmp/calls" ] || fail "hotplug_ignored_when_switch_off: gpsdctl called"
printf 'off\n' > "$etc/gps"; run hotplug ttyACM0
[ ! -s "$tmp/calls" ] || fail "hotplug_ignored_when_switch_off: gpsdctl called for 'off'"
ok hotplug_ignored_when_switch_off

# a hot-plugged GPS that is a radio's port is not handed to gpsd
reset; tty ttyACM0 1546; link "$UBLOX" ttyACM0; printf 'on\n' > "$etc/gps"
printf '{"cat_device": "/dev/serial/by-id/%s"}\n' "$UBLOX" > "$etc/config.json"
run hotplug ttyACM0 || fail "hotplug_skips_radio_port: exit"
[ ! -s "$tmp/calls" ] || fail "hotplug_skips_radio_port: gpsdctl called: $(cat "$tmp/calls")"
rm "$etc/config.json"; run hotplug ttyACM0
[ -s "$tmp/calls" ] || fail "hotplug_skips_radio_port: with no radio set, gpsdctl was not called"
ok hotplug_skips_radio_port

reset; printf 'on\n' > "$etc/gps"
tty ttyACM0 1546; link "$UBLOX" ttyACM0       # known: used as the control below
tty ttyUSB0 0403; link "$OTHER" ttyUSB0       # unknown vendor
tty ttyACM1 2341                               # no by-id link at all
for t in ttyUSB0 ttyACM1 nosuchtty; do
  run hotplug "$t"
  [ ! -s "$tmp/calls" ] || fail "hotplug_refuses_unknown_port: gpsdctl called for $t"
done
reset; printf 'on\n' > "$etc/gps"; tty ttyACM0 99; link "$QMX0" ttyACM0
run hotplug ttyACM0
[ ! -s "$tmp/calls" ] || fail "hotplug_refuses_unknown_port: QMX+ if00 reached gpsdctl"
ok hotplug_refuses_unknown_port

reset; printf 'on\n' > "$etc/gps"; tty ttyACM0 1546; link "$UBLOX" ttyACM0
run hotplug ttyACM0 || fail "hotplug_adds_known_port: u-blox exit: $(cat "$tmp/err")"
added ttyACM0 || fail "hotplug_adds_known_port: u-blox: $(cat "$tmp/calls")"
reset; printf 'on\n' > "$etc/gps"; tty ttyACM1 99; link "$QMX5" ttyACM1
run hotplug ttyACM1 || fail "hotplug_adds_known_port: QMX+ exit"
added ttyACM1 || fail "hotplug_adds_known_port: QMX+: $(cat "$tmp/calls")"
ok hotplug_adds_known_port

# The port the owner chose on the GPS tab, plugged in after GPS is on.
reset; printf 'on\n' > "$etc/gps"; tty ttyUSB0 0403; link "$OTHER" ttyUSB0
printf 'GPS_PORT=/dev/serial/by-id/%s\n' "$OTHER" > "$etc/gps.env"
run hotplug ttyUSB0 || fail "hotplug_adds_chosen_port: exit: $(cat "$tmp/err")"
added ttyUSB0 || fail "hotplug_adds_chosen_port: $(cat "$tmp/calls")"
reset; printf 'on\n' > "$etc/gps"; tty ttyUSB0 0403; link "$OTHER" ttyUSB0
printf 'GPS_PORT=/dev/serial/by-id/usb-FTDI_other-if00-port0\n' > "$etc/gps.env"
run hotplug ttyUSB0
[ ! -s "$tmp/calls" ] || fail "hotplug_adds_chosen_port: a port that is not the chosen one was added"
ok hotplug_adds_chosen_port

# The chosen port is still never handed over when it is a radio's port, by
# name or by device, or when the radio settings cannot be read.
for radio in "config.json|{\"cat_device\": \"/dev/serial/by-id/$OTHER\"}" \
             "radio.json|{\"serial_port\": \"/dev/ttyUSB0\"}" \
             "qft8-bridge.env|QFT8_CAT_DEVICE=\"/dev/serial/by-id/$OTHER\"" \
             "config.json|not json {"; do
  reset; printf 'on\n' > "$etc/gps"; tty ttyUSB0 0403; link "$OTHER" ttyUSB0
  printf 'GPS_PORT=/dev/serial/by-id/%s\n' "$OTHER" > "$etc/gps.env"
  printf '%s\n' "${radio#*|}" > "$etc/${radio%%|*}"
  run hotplug ttyUSB0 || fail "hotplug_chosen_port_never_a_radios: exit ($radio)"
  [ ! -s "$tmp/calls" ] || fail "hotplug_chosen_port_never_a_radios: gpsdctl called ($radio): $(cat "$tmp/calls")"
done
# the QMX+'s CAT port, written into gps.env by hand
reset; printf 'on\n' > "$etc/gps"; tty ttyACM0 99; link "$QMX0" ttyACM0
printf 'GPS_PORT=/dev/serial/by-id/%s\n' "$QMX0" > "$etc/gps.env"
run hotplug ttyACM0
[ ! -s "$tmp/calls" ] || fail "hotplug_chosen_port_never_a_radios: QMX+ if00 reached gpsdctl"
ok hotplug_chosen_port_never_a_radios

# gpsd not listening yet (boot): gpsdctl is asked again, a bounded number of
# times; it is never run without gpsd's socket (it would start a gpsd of its own).
reset; printf 'on\n' > "$etc/gps"; tty ttyACM0 1546; link "$UBLOX" ttyACM0
GPSDCTL_FAILS=1 run hotplug ttyACM0 || fail "hotplug_retries_gpsdctl: exit: $(cat "$tmp/err")"
[ "$(grep -c '^gpsdctl add /dev/ttyACM0 ' "$tmp/calls")" -eq 2 ] || fail "hotplug_retries_gpsdctl: not asked twice: $(cat "$tmp/calls")"
reset; printf 'on\n' > "$etc/gps"; tty ttyACM0 1546; link "$UBLOX" ttyACM0
GPSDCTL_FAILS=9 run hotplug ttyACM0 && fail "hotplug_retries_gpsdctl: exit 0 though gpsd never took it"
[ "$(grep -c '^gpsdctl ' "$tmp/calls")" -eq 3 ] || fail "hotplug_retries_gpsdctl: not bounded to 3 tries: $(cat "$tmp/calls")"
reset; rm -f "$root/run/gpsd.sock"; printf 'on\n' > "$etc/gps"; tty ttyACM0 1546; link "$UBLOX" ttyACM0
run hotplug ttyACM0 && fail "hotplug_retries_gpsdctl: exit 0 with no gpsd"
[ ! -s "$tmp/calls" ] || fail "hotplug_retries_gpsdctl: gpsdctl run with no socket: $(cat "$tmp/calls")"
ok hotplug_retries_gpsdctl

# gps i2c-ok <bus>: the feeder units' ExecCondition
cp "$repo/deploy/helpers/hat-lib.sh" "$tmp/lib/hat-lib.sh"
i2c_reset() { reset; mkdir -p "$root/dev" "$root/proc/asound"; }
i2c_dev() { : > "$root/dev/i2c-$1"; }
i2c_hat() { mkdir -p "$root/proc/asound/card1"; echo DigirigZero > "$root/proc/asound/card1/id"; }
i2c_run() { bash "$script" i2c-ok "$1" >"$tmp/out" 2>"$tmp/err"; }

i2c_reset; i2c_dev 1; i2c_dev 3
i2c_run 1 || fail "i2c_ok_bus1_true_without_hat"
ok i2c_ok_bus1_true_without_hat
i2c_reset; i2c_dev 1; i2c_hat
i2c_run 1 && fail "i2c_ok_bus1_false_with_hat"
ok i2c_ok_bus1_false_with_hat
i2c_reset; i2c_dev 1; mkdir -p "$root/proc/device-tree/hat"
i2c_run 1 && fail "i2c_ok_bus1_false_with_hat_eeprom"
ok i2c_ok_bus1_false_with_hat_eeprom
i2c_reset; i2c_run 1 && fail "i2c_ok_bus1_false_without_device"
ok i2c_ok_bus1_false_without_device
i2c_reset; i2c_dev 3; i2c_hat
i2c_run 3 || fail "i2c_ok_bus3_true_with_hat"
ok i2c_ok_bus3_true_with_hat
i2c_reset; i2c_run 3 && fail "i2c_ok_bus3_false_without_device"
ok i2c_ok_bus3_false_without_device
i2c_reset; i2c_dev 0; i2c_dev 2; i2c_dev 4
for b in 0 2 4 13 x ""; do
  i2c_run "$b" && fail "i2c_ok_other_bus_false: $b"
done
ok i2c_ok_other_bus_false
