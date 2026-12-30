#!/usr/bin/env bash
# Tests for deploy/helpers/gps.sh on/off/timeserver-on/timeserver-off/port: the
# two switches and how they pair, the Avahi and dnsmasq files that follow them,
# and the GPS port the owner chose (never a radio's port, never a GPS the card
# recognises by itself).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/gps.sh"
# A whole path without links: radio-config follows none.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT

root="$tmp/root"; sys="$tmp/sys"; etc="$root/etc/link705"; byid="$root/dev/serial/by-id"
avahi="$root/etc/avahi/services"; dnsm="$root/etc/NetworkManager/dnsmasq-shared.d"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
printf '#!/bin/sh\nexec python3 -I "%s" "$@"\n' "$repo/deploy/helpers/radio-config.py" > "$tmp/lib/radio-config"; chmod 0755 "$tmp/lib/radio-config"

cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
exit 0
EOT
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/flock"
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_SYS="$tmp" LINK705_RUN="$tmp/run" \
  LINK705_LIB="$tmp/lib" LINK705_SHARE="$repo/deploy"

UBLOX=usb-u-blox_AG_-_www.u-blox.com_u-blox_7_-_GPS_GNSS_Receiver-if00
QMX0=usb-QRP_Labs_QMX_Transceiver-if00
QMX5=usb-QRP_Labs_QMX_Transceiver-if05
CP=usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_0001-if00-port0
OTHER=usb-FTDI_FT232R_USB_UART_A1234-if00-port0
TCIR=usb-1a86_USB_Serial-if00-port0

reset() {
  rm -rf "${root:?}" "${sys:?}" "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}"/active.*
  mkdir -p "$byid" "$etc" "$avahi" "$dnsm"
  : > "$tmp/calls"; echo ro > "$tmp/opts"
}
# tty <name> [vendor]: a fake tty with its USB parent in the fake /sys.
tty() {
  mkdir -p "$sys/devices/usb1/$1-dev/$1-dev:1.0" "$sys/class/tty/$1"
  : > "$root/dev/$1"
  [ -z "${2:-}" ] || echo "$2" > "$sys/devices/usb1/$1-dev/idVendor"
  ln -s "$sys/devices/usb1/$1-dev/$1-dev:1.0" "$sys/class/tty/$1/device"
}
link() { ln -s "../../$2" "$byid/$1"; }
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
noerr() { [ ! -s "$tmp/err" ] || fail "$1: stderr: $(cat "$tmp/err")"; }
called() { grep -q -x -- "$1" "$tmp/calls"; }

reset
run on || fail "on_writes_switch_and_enables: exit $?: $(cat "$tmp/err")"
[ "$(cat "$etc/gps")" = on ] || fail "on_writes_switch_and_enables: switch file"
called 'systemctl enable link705-gps-i2c@3 link705-gps-i2c@1 link705-gpsd' || fail "on_writes_switch_and_enables: enable: $(calls)"
called 'systemctl start link705-gps-i2c@3 link705-gps-i2c@1 link705-gpsd' || fail "on_writes_switch_and_enables: start: $(calls)"
called 'systemctl restart chrony' || fail "on_writes_switch_and_enables: chrony: $(calls)"
s=$(grep -n 'systemctl start' "$tmp/calls" | cut -d: -f1); c=$(grep -n 'systemctl restart chrony' "$tmp/calls" | cut -d: -f1)
[ "$c" -gt "$s" ] || fail "on_writes_switch_and_enables: chrony restarted before the units started"
[ ! -e "$etc/timeserver" ] || fail "on_writes_switch_and_enables: time server switched on too"
noerr on_writes_switch_and_enables
ok "on_writes_switch_and_enables"

reset; run on; run timeserver-on || fail "off_also_turns_timeserver_off: exit $?"
: > "$tmp/calls"
run off || fail "off_also_turns_timeserver_off: exit $?: $(cat "$tmp/err")"
[ ! -e "$etc/gps" ] && [ ! -e "$etc/timeserver" ] || fail "off_also_turns_timeserver_off: a switch is left"
[ ! -e "$avahi/link705-gpsd.service" ] && [ ! -e "$avahi/link705-ntp.service" ] && [ ! -e "$dnsm/link705-ntp.conf" ] \
  || fail "off_also_turns_timeserver_off: a file is left"
called 'systemctl disable link705-gps-i2c@3 link705-gps-i2c@1 link705-gpsd' || fail "off_also_turns_timeserver_off: disable: $(calls)"
called 'systemctl stop link705-gps-i2c@3 link705-gps-i2c@1 link705-gpsd' || fail "off_also_turns_timeserver_off: stop: $(calls)"
called 'systemctl restart chrony' || fail "off_also_turns_timeserver_off: chrony: $(calls)"
ok "off_also_turns_timeserver_off"

reset
run timeserver-on || fail "timeserver_on_turns_gps_on: exit $?: $(cat "$tmp/err")"
[ "$(cat "$etc/gps")" = on ] && [ "$(cat "$etc/timeserver")" = on ] || fail "timeserver_on_turns_gps_on: switches"
called 'systemctl start link705-gps-i2c@3 link705-gps-i2c@1 link705-gpsd' || fail "timeserver_on_turns_gps_on: gps not started: $(calls)"
reset; run on; : > "$tmp/calls"
run timeserver-on || fail "timeserver_on_turns_gps_on: second exit $?"
grep -q 'systemctl enable' "$tmp/calls" && fail "timeserver_on_turns_gps_on: GPS switched on again: $(calls)"
ok "timeserver_on_turns_gps_on"

reset
run on || fail "avahi: on"
cmp -s "$repo/deploy/avahi-gpsd.service" "$avahi/link705-gpsd.service" || fail "avahi_files_follow_switches: gpsd file"
[ ! -e "$avahi/link705-ntp.service" ] || fail "avahi_files_follow_switches: ntp file with the time server off"
run timeserver-on || fail "avahi: timeserver-on"
cmp -s "$repo/deploy/avahi-ntp.service" "$avahi/link705-ntp.service" || fail "avahi_files_follow_switches: ntp file"
run timeserver-off || fail "avahi: timeserver-off"
[ ! -e "$avahi/link705-ntp.service" ] && [ -e "$avahi/link705-gpsd.service" ] || fail "avahi_files_follow_switches: after timeserver-off"
[ "$(cat "$etc/gps")" = on ] || fail "avahi_files_follow_switches: GPS went off with the time server"
run off || fail "avahi: off"
[ ! -e "$avahi/link705-gpsd.service" ] || fail "avahi_files_follow_switches: gpsd file after off"
grep -q '_gpsd._tcp' "$repo/deploy/avahi-gpsd.service" && grep -q '<port>2947' "$repo/deploy/avahi-gpsd.service" \
  && grep -q '_ntp._udp' "$repo/deploy/avahi-ntp.service" && grep -q '<port>123<' "$repo/deploy/avahi-ntp.service" \
  || fail "avahi_files_follow_switches: service types or ports"
ok "avahi_files_follow_switches"

reset
run on; run timeserver-on || fail "dnsmasq: timeserver-on"
grep -q -x 'dhcp-option=option:ntp-server,0.0.0.0' "$dnsm/link705-ntp.conf" || fail "dnsmasq_ntp_follows_timeserver: file"
run timeserver-off || fail "dnsmasq: off"
[ ! -e "$dnsm/link705-ntp.conf" ] || fail "dnsmasq_ntp_follows_timeserver: left after timeserver-off"
reset; run on
[ ! -e "$dnsm/link705-ntp.conf" ] || fail "dnsmasq_ntp_follows_timeserver: present with GPS only"
ok "dnsmasq_ntp_follows_timeserver"

# Ports: a by-id link to a tty; the radios the card is set to.
reset
tty ttyUSB0 10c4; link "$CP" ttyUSB0
tty ttyUSB1 0403; link "$OTHER" ttyUSB1
tty ttyUSB2 1a86; link "$TCIR" ttyUSB2
tty ttyACM0 1546; link "$UBLOX" ttyACM0
tty ttyACM1 20a0; link "$QMX0" ttyACM1
tty ttyACM2 20a0; link "$QMX5" ttyACM2
tty ttySC0 ""; link usb-sc0 ttySC0
printf '{"cat_device": "/dev/serial/by-id/%s"}\n' "$CP" > "$etc/config.json"
printf '{"rig_model": 1, "serial_port": "/dev/serial/by-id/%s"}\n' "$TCIR" > "$etc/radio.json"
for n in "$CP" "$TCIR" "$QMX0" usb-sc0 "$UBLOX" "$QMX5"; do
  : > "$tmp/calls"
  run port "/dev/serial/by-id/$n"; rc=$?
  [ "$rc" -eq 2 ] || fail "refuses_radio_port: $n: exit $rc"
  [ -s "$tmp/err" ] || fail "refuses_radio_port: $n: no message"
  [ ! -e "$etc/gps.env" ] || fail "refuses_radio_port: $n: gps.env written"
  grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "refuses_radio_port: $n: changed things: $(calls)"
done
# Another name for the same device as the radio's, and bad paths.
link "$CP-again" ttyUSB0
for p in "/dev/serial/by-id/$CP-again" "/dev/serial/by-id/nosuch" "/dev/ttyUSB1" "$byid/$OTHER" "/dev/serial/by-id/../by-id/$OTHER" "/dev/serial/by-id/" "" "/dev/serial/by-id/$OTHER;x"; do
  run port "$p"; rc=$?
  [ "$rc" -eq 2 ] || fail "refuses_radio_port: '$p': exit $rc"
  [ ! -e "$etc/gps.env" ] || fail "refuses_radio_port: '$p': gps.env written"
done
run port; [ $? -eq 2 ] || fail "refuses_radio_port: no argument"
ok "refuses_radio_port"

# Fail closed: radio settings that exist but cannot be read refuse the port.
reset
tty ttyUSB1 0403; link "$OTHER" ttyUSB1
printf '{ not json' > "$etc/config.json"
run port "/dev/serial/by-id/$OTHER"; rc=$?
[ "$rc" -eq 2 ] || fail "corrupt_config_refuses: exit $rc"
grep -q 'cannot read the radio settings' "$tmp/err" || fail "corrupt_config_refuses: message: $(cat "$tmp/err")"
[ ! -e "$etc/gps.env" ] || fail "corrupt_config_refuses: gps.env written"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "corrupt_config_refuses: changed things: $(calls)"
rm "$etc/config.json"; mkdir "$etc/config.json"
run port "/dev/serial/by-id/$OTHER"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$etc/gps.env" ] || fail "corrupt_config_refuses: unreadable config: exit $rc"
rmdir "$etc/config.json"
mv "$tmp/lib/radio-config" "$tmp/lib/aside"
run port "/dev/serial/by-id/$OTHER"; rc=$?
mv "$tmp/lib/aside" "$tmp/lib/radio-config"
[ "$rc" -eq 2 ] || fail "unknown_saved_radio_refuses: exit $rc"
[ ! -e "$etc/gps.env" ] || fail "unknown_saved_radio_refuses: gps.env written"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "unknown_saved_radio_refuses: changed things: $(calls)"
printf '{ not json' > "$etc/radio.json"
run port "/dev/serial/by-id/$OTHER" || fail "a damaged radio.json is no radio saved: exit $?: $(cat "$tmp/err")"
run port none; rm "$etc/radio.json"
run port "/dev/serial/by-id/$OTHER" || fail "missing settings files are fine: exit $?"
ok "corrupt_config_refuses (a directory in place of the file too; chmod 000 does not stop root), unknown_saved_radio_refuses (radio-config cannot be run); a damaged radio.json is no radio saved"

# A radio setting in any path form: the plain /dev/tty path, or radio.json's.
reset
tty ttyUSB1 0403; link "$OTHER" ttyUSB1
printf '{"cat_device": "/dev/ttyUSB1"}\n' > "$etc/config.json"
run port "/dev/serial/by-id/$OTHER"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$etc/gps.env" ] || fail "radio_setting_plain_tty_path: config.json: exit $rc"
rm "$etc/config.json"; printf '{"serial_port": "/dev/ttyUSB1"}\n' > "$etc/radio.json"
run port "/dev/serial/by-id/$OTHER"; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$etc/gps.env" ] || fail "radio_setting_plain_tty_path: radio.json: exit $rc"
ok "radio_setting_plain_tty_path"

reset
tty ttyUSB1 0403; link "$OTHER" ttyUSB1
run port "/dev/serial/by-id/$OTHER" || fail "port: exit $?: $(cat "$tmp/err")"
[ "$(cat "$etc/gps.env")" = "GPS_PORT=/dev/serial/by-id/$OTHER" ] || fail "port: gps.env: $(cat "$etc/gps.env")"
noerr port
bash "$script" devices | grep -q "^chosen" || fail "port: devices does not list the chosen port"
run port none || fail "port_none_removes: exit $?"
[ ! -e "$etc/gps.env" ] || fail "port_none_removes: file left"
run port none || fail "port_none_removes: again: exit $?"
ok "port_none_removes"

reset
tty ttyUSB1 0403; link "$OTHER" ttyUSB1
run port "/dev/serial/by-id/$OTHER" || fail "port_restarts: exit $?"
grep -q 'restart link705-gpsd' "$tmp/calls" && fail "port_restarts_gpsd_only_when_active: restarted while inactive: $(calls)"
echo active > "$tmp/active.link705-gpsd"
run port none || fail "port_restarts: none: exit $?"
called 'systemctl restart link705-gpsd' || fail "port_restarts_gpsd_only_when_active: not restarted: $(calls)"
w=$(grep -n 'remount,ro' "$tmp/calls" | tail -n 1 | cut -d: -f1); r=$(grep -n 'systemctl restart' "$tmp/calls" | cut -d: -f1)
[ "$r" -gt "$w" ] || fail "port_restarts_gpsd_only_when_active: restarted before the card was closed"
ok "port_restarts_gpsd_only_when_active"

reset
tty ttyUSB1 0403; link "$OTHER" ttyUSB1
for v in on timeserver-on timeserver-off off "port /dev/serial/by-id/$OTHER" "port none"; do
  : > "$tmp/calls"
  # shellcheck disable=SC2086
  run $v || fail "card_closed_after_each_verb: $v: exit $?: $(cat "$tmp/err")"
  [ "$(findmnt -no OPTIONS /)" = ro ] || fail "card_closed_after_each_verb: left writable after $v"
done
# A refusal and a failure leave it read-only too.
run port /etc/passwd; [ "$(findmnt -no OPTIONS /)" = ro ] || fail "card_closed_after_each_verb: after a refusal"

ok "card_closed_after_each_verb"
