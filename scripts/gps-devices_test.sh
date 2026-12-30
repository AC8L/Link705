#!/usr/bin/env bash
# Tests for deploy/helpers/gps.sh devices/known: the GPS sources the card
# recognises (a u-blox by its USB vendor, the QMX+'s second port, the port the
# owner chose, the I2C feeders), and never a radio's CAT port. The Pi's serial
# port is not a GPS source (Sardar, 2026-12-18: one way, the STEMMA QT cable).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/gps.sh"
# A whole path without links: radio-config follows none.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT

root="$tmp/root"; sys="$tmp/sys"; byid="$root/dev/serial/by-id"
mkdir -p "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
printf '#!/bin/sh\nexec python3 -I "%s" "$@"\n' "$repo/deploy/helpers/radio-config.py" > "$tmp/lib/radio-config"; chmod 0755 "$tmp/lib/radio-config"
export LINK705_ROOT="$root" LINK705_SYS="$tmp" LINK705_LIB="$tmp/lib"

UBLOX=usb-u-blox_AG_-_www.u-blox.com_u-blox_7_-_GPS_GNSS_Receiver-if00
QMX0=usb-QRP_Labs_QMX_Transceiver-if00
QMX5=usb-QRP_Labs_QMX_Transceiver-if05
CP=usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_0001-if00-port0

# reset: a card whose GPS boot settings took effect (/dev/pps0, no serial
# console), as after the reboot that follows an install.
reset() {
  rm -rf "${root:?}" "${sys:?}"
  mkdir -p "$byid" "$root/etc/link705" "$root/run/link705" "$root/proc"
  : > "$root/dev/pps0"; echo 'console=tty1 root=PARTUUID=abcd-02 rootwait' > "$root/proc/cmdline"
}
# tty <name> <vendor>: a fake tty with its USB parent in the fake /sys.
tty() {
  mkdir -p "$sys/devices/usb1/$1-dev/$1-dev:1.0" "$sys/class/tty/$1"
  : > "$root/dev/$1"
  [ -z "$2" ] || echo "$2" > "$sys/devices/usb1/$1-dev/idVendor"
  ln -s "$sys/devices/usb1/$1-dev/$1-dev:1.0" "$sys/class/tty/$1/device"
}
link() { ln -s "../../$2" "$byid/$1"; }
# feeder <n> <pts>: /dev/ttyGPS<n> as the I2C feeder makes it, a link to a pty.
feeder() { mkdir -p "$root/dev/pts"; : > "$root/dev/pts/$2"; ln -s "pts/$2" "$root/dev/ttyGPS$1"; }
run() { bash "$script" "$@" 2>"$tmp/err"; }
noerr() { [ ! -s "$tmp/err" ] || fail "$1: stderr: $(cat "$tmp/err")"; }
tab=$'\t'

reset; tty ttyACM1 1546; link "$UBLOX" ttyACM1
[ "$(run devices)" = "ublox${tab}/dev/ttyACM1${tab}u-blox 7 (USB)" ] || fail "ublox_listed: $(run devices)"
ok "ublox_listed"

reset; tty ttyACM0 ""; link "$QMX0" ttyACM0
[ -z "$(run devices)" ] || fail "qmx_if00_never_listed: $(run devices)"
tty ttyACM5 ""; link "$QMX5" ttyACM5
out=$(run devices)
[ "$out" = "qmx${tab}/dev/ttyACM5${tab}QMX+ (USB, second port)" ] || fail "qmx if05: $out"
ok "qmx_if00_never_listed"

reset; tty ttyUSB0 10c4; link "$CP" ttyUSB0
[ -z "$(run devices)" ] || fail "unknown_cp2102n_not_listed: $(run devices)"
echo "GPS_PORT=$byid/$CP" > "$root/etc/link705/gps.env"
out=$(run devices)
case "$out" in "chosen${tab}/dev/ttyUSB0${tab}chosen port "*) ;; *) fail "chosen: $out" ;; esac
[ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ] || fail "chosen: not one line"
noerr chosen
ok "unknown_cp2102n_not_listed"

reset; tty ttyACM0 ""; link "$QMX0" ttyACM0
echo "GPS_PORT=$byid/$QMX0" > "$root/etc/link705/gps.env"
[ -z "$(run devices)" ] || fail "chosen_qmx_cat_never_listed: $(run devices)"
noerr chosen_qmx_cat
ok "chosen_qmx_cat_never_listed"

# A radio's CAT port chosen as the GPS port (gps.env written by hand, by an old
# version's gps_device, or before the radio was set) is never listed.
ALIAS=usb-Silicon_Labs_CP2102N_alias-if00-port0
radio_case() {
  reset; tty ttyUSB0 10c4; link "$CP" ttyUSB0
  echo "GPS_PORT=$byid/$2" > "$root/etc/link705/gps.env"
  case "$1" in
    cat_device) printf '{"cat_device": "/dev/serial/by-id/%s"}\n' "$CP" > "$root/etc/link705/config.json" ;;
    radio) printf '{"serial_port": "/dev/serial/by-id/%s"}\n' "$CP" > "$root/etc/link705/radio.json" ;;
    qft8) printf 'QFT8_CAT_DEVICE=/dev/serial/by-id/%s\n' "$CP" > "$root/etc/link705/qft8-bridge.env" ;;
    qft8q) printf 'QFT8_CAT_DEVICE="/dev/serial/by-id/%s"\n' "$CP" > "$root/etc/link705/qft8-bridge.env" ;;
    alias) printf '{"cat_device": "/dev/serial/by-id/%s"}\n' "$CP" > "$root/etc/link705/config.json"; link "$ALIAS" ttyUSB0 ;;
    unreadable) printf 'not json {' > "$root/etc/link705/config.json" ;;
  esac
  [ -z "$(run devices)" ] || fail "radio_port_never_listed ($1): $(run devices)"
  noerr "radio_port_never_listed ($1)"
}
radio_case cat_device "$CP"
radio_case radio "$CP"
radio_case qft8 "$CP"
radio_case qft8q "$CP"
radio_case alias "$ALIAS"
radio_case unreadable "$CP"
# and the same port is listed when no radio is set to it
reset; tty ttyUSB0 10c4; link "$CP" ttyUSB0; echo "GPS_PORT=$byid/$CP" > "$root/etc/link705/gps.env"
printf '{"cat_device": "/dev/serial/by-id/other"}\n' > "$root/etc/link705/config.json"
printf 'QFT8_CAT_DEVICE=\n' > "$root/etc/link705/qft8-bridge.env"
case "$(run devices)" in "chosen${tab}"*) ;; *) fail "radio_port_never_listed: a free port is not listed: $(run devices)" ;; esac
# port-ok: the installer's check
[ "$(run port-ok "/dev/serial/by-id/$CP"; echo $?)" = 0 ] || fail "port-ok: a free port refused"
printf 'QFT8_CAT_DEVICE=/dev/serial/by-id/%s\n' "$CP" > "$root/etc/link705/qft8-bridge.env"
run port-ok "/dev/serial/by-id/$CP" && fail "port-ok: a radio's port passed"
run port-ok "/dev/ttyUSB0" && fail "port-ok: a non-by-id path passed"
[ ! -s "$tmp/err" ] || fail "port-ok said something: $(cat "$tmp/err")"
ok "radio_port_never_listed: cat_device, radio.json's serial_port, QFT8_CAT_DEVICE (also quoted), a second by-id alias and an unreadable settings file all drop the chosen port; a free one stays; port-ok agrees"

# Every kind of source is checked against the radios' ports, not only the chosen one.
# The QMX+'s second port answers CAT too: saved as the radio, it is not listed.
reset; tty ttyACM5 ""; link "$QMX5" ttyACM5
printf '{"serial_port": "/dev/serial/by-id/%s"}\n' "$QMX5" > "$root/etc/link705/radio.json"
[ -z "$(run devices)" ] || fail "radio_port_never_listed (qmx if05 as the saved radio): $(run devices)"
noerr "qmx if05 as the saved radio"
rm "$root/etc/link705/radio.json"
[ -n "$(run devices)" ] || fail "radio_port_never_listed: qmx if05 not listed with no radio set"
# a u-blox by-id set as the radio's cat_device
reset; tty ttyACM1 1546; link "$UBLOX" ttyACM1
printf '{"cat_device": "/dev/serial/by-id/%s"}\n' "$UBLOX" > "$root/etc/link705/config.json"
[ -z "$(run devices)" ] || fail "radio_port_never_listed (ublox as cat_device): $(run devices)"
# unreadable radio settings: every port dropped (fail closed), the I2C feeders' too
reset; tty ttyACM1 1546; link "$UBLOX" ttyACM1; printf 'not json {' > "$root/etc/link705/config.json"
[ -z "$(run devices)" ] || fail "radio_port_never_listed (unreadable settings): $(run devices)"
ok "radio_port_never_listed_any_kind: a QMX+ -if05 and a u-blox named as a radio's port are not listed; unreadable settings drop them; no settings lists them"

reset; tty ttyACM1 1546; link "$UBLOX" ttyACM1
echo "GPS_PORT=$byid/$UBLOX" > "$root/etc/link705/gps.env"
out=$(run devices)
[ "$out" = "ublox${tab}/dev/ttyACM1${tab}u-blox 7 (USB)" ] || fail "chosen_ublox_once: $out"
noerr chosen_ublox
ok "chosen_ublox_once"

reset; tty ttyUSB0 10c4; link short ttyUSB0
echo "GPS_PORT=$byid/short" > "$root/etc/link705/gps.env"
case "$(run devices)" in *"chosen port …short") ;; *) fail "short chosen label: $(run devices)" ;; esac
ok "chosen_short_label"

# The Pi's serial port is never a source: not with /dev/serial0 there, not
# with the boot settings in force, not with its console gone.
for c in "console=tty1 root=/dev/x" "console=serial0,115200 console=tty1 root=/dev/x"; do
  reset; : > "$root/dev/ttyAMA0"; ln -s ttyAMA0 "$root/dev/serial0"; : > "$root/dev/ttyS0"
  echo "$c" > "$root/proc/cmdline"
  [ -z "$(run devices)" ] || fail "no_serial_source: listed with '$c': $(run devices)"
done
ok "no_serial_source_even_with_serial0"

# gps port refuses the Pi's serial port by any name, and a by-id link that
# leads to it (no such link is made by udev; refused all the same).
reset; : > "$root/dev/ttyS0"; : > "$root/dev/ttyAMA0"; ln -s ttyS0 "$root/dev/serial0"
for p in /dev/ttyS0 /dev/serial0 /dev/ttyAMA0 /dev/ttyGPS0; do
  out=$(bash "$script" port "$p" 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "port_refuses_pi_serial: $p: exit $rc: $out"
  run port-ok "$p" && fail "port_refuses_pi_serial: port-ok passed $p"
done
ln -s ../../ttyS0 "$byid/odd-serial-link"
out=$(bash "$script" port "/dev/serial/by-id/odd-serial-link" 2>&1); rc=$?
[ "$rc" = 2 ] || fail "port_refuses_pi_serial: a by-id link to ttyS0: exit $rc: $out"
run port-ok "/dev/serial/by-id/odd-serial-link" && fail "port_refuses_pi_serial: port-ok passed a by-id link to ttyS0"
echo "GPS_PORT=$byid/odd-serial-link" > "$root/etc/link705/gps.env"
[ -z "$(run devices)" ] || fail "port_refuses_pi_serial: chosen by hand, listed: $(run devices)"
[ ! -e "$root/etc/link705/gps.env.new" ] || fail "port_refuses_pi_serial: a file written"
ok "port_refuses_pi_serial"

reset
[ -z "$(run devices)" ] || fail "i2c: listed without link"
feeder 1 4
[ "$(run devices)" = "i2c${tab}/dev/ttyGPS1${tab}PA1010D (I2C bus 1)" ] || fail "i2c1: $(run devices)"
feeder 0 3
out=$(run devices)
[ "$(printf '%s\n' "$out" | head -n1)" = "i2c${tab}/dev/ttyGPS0${tab}PA1010D (I2C, GPIO 5/6)" ] || fail "i2c3 first: $out"
ok "i2c_listed_only_with_link"

# /dev/ttyGPS<n> reaches gpsd only as the feeder's link to a pty: not a plain
# file, not a link to a USB serial port (a radio's), and it is put through
# the radio check like any other port.
reset; : > "$root/dev/ttyGPS0"
[ -z "$(run devices)" ] || fail "i2c_only_a_pty: a plain file listed: $(run devices)"
reset; tty ttyUSB0 10c4; ln -s ttyUSB0 "$root/dev/ttyGPS0"
[ -z "$(run devices)" ] || fail "i2c_only_a_pty: a link to ttyUSB0 listed: $(run devices)"
reset; tty ttyACM0 1546; ln -s ttyACM0 "$root/dev/ttyGPS1"
[ -z "$(run devices)" ] || fail "i2c_only_a_pty: a link to ttyACM0 listed: $(run devices)"
reset; feeder 0 3; printf 'not json {' > "$root/etc/link705/config.json"
[ -z "$(run devices)" ] || fail "i2c_only_a_pty: listed with unreadable radio settings (fail closed): $(run devices)"
reset; feeder 0 3; printf 'QFT8_CAT_DEVICE=/dev/ttyGPS0\n' > "$root/etc/link705/qft8-bridge.env"
[ -z "$(run devices)" ] || fail "i2c_only_a_pty: listed though saved as a radio's port: $(run devices)"
ok "i2c_only_a_pty"

reset; tty ttyACM1 1546; link "$UBLOX" ttyACM1
tty ttyACM0 ""; link "$QMX0" ttyACM0; tty ttyACM5 ""; link "$QMX5" ttyACM5
tty ttyUSB0 10c4; link "$CP" ttyUSB0; echo "GPS_PORT=$byid/$CP" > "$root/etc/link705/gps.env"
: > "$root/dev/ttyAMA0"; ln -s ttyAMA0 "$root/dev/serial0"
feeder 1 4; feeder 0 3
got=$(run devices | cut -f1 | tr '\n' ' ')
[ "$got" = "ublox qmx chosen i2c i2c " ] || fail "order: $got"
[ "$(run devices | grep '^i2c' | cut -f2 | tr '\n' ' ')" = "/dev/ttyGPS0 /dev/ttyGPS1 " ] || fail "order: bus 3 before 1"
ok "order"

run known "$byid/$UBLOX" || fail "known: ublox"
run known "$byid/$QMX5" || fail "known: qmx if05"
run known "$byid/$QMX0" && fail "known: qmx if00 accepted"
run known "$byid/$CP" && fail "known: cp2102n accepted"
ok "known"
echo "all gps-devices tests passed"
