#!/usr/bin/env bash
# gps <verb>: the card's GPS helper (installed as /usr/local/lib/link705/gps).
#   devices        one line per GPS source present, tab-separated:
#                  <kind> <path for gpsd> <label>
#                  kinds in order: ublox qmx chosen i2c (bus 3 first). The Pi's
#                  serial port is not a GPS source (Sardar, 2026-12-18).
#   known <by-id>  exit 0 when the port is a u-blox or a QMX+'s GPS port.
#   on | off | timeserver-on | timeserver-off
#                  the two switches (/etc/link705/gps and /etc/link705/timeserver);
#                  timeserver-on also switches GPS on, off also the time server.
#   hotplug <ttyname>
#                  hand a hot-plugged GPS to gpsd (when the switch is on): a
#                  recognised one or the chosen port, never a radio's.
#   i2c-ok <bus>   exit 0 when the PA1010D's I2C bus may be read: 3 when
#                  /dev/i2c-3 exists; 1 when /dev/i2c-1 exists and no hat is fitted
#                  (the hat's codec is at the same address 0x10). The feeder units'
#                  ExecCondition.
#   chrony-conf    write chrony's generated files in /run/link705/chrony (ExecStartPre;
#                  no card write; unreadable switches count as off).
#   port <by-id path|none>
#                  the GPS port the owner chose (gps.env); never a radio's port.
# Exit 0 done, 1 failed, 2 refused (one line on stderr).
#   port-ok <by-id path>
#                  check only, for the installer (not in sudoers, not for the pages):
#                  exit 0 when the path may be the GPS port, 1 when not; no output.
# `devices` opens no serial port: it reads /sys, the /dev/serial/by-id links,
# gps.env and whether the I2C feeders' links exist. The Pi's serial port
# (serial0, ttyS0, ttyAMA0) is never a source, not even as the chosen port. A radio's
# CAT port (the QMX+'s -if00) is never a source, whatever the owner chose, and
# no source of any kind (u-blox, QMX+ second port, chosen) is listed,
# or handed to gpsd by hotplug, when it is the port a radio is set to
# (config.json, radio.json, qft8-bridge.env); unreadable settings list none, but
# a damaged radio.json is no radio saved.
# Tests set LINK705_ROOT (prefix of /etc, /dev, /run) and LINK705_SYS (of /sys);
# LINK705_SHARE holds the Avahi and dnsmasq files the switches install.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_SYS:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_SHARE:=/usr/local/share/link705}"
etc="$LINK705_ROOT/etc/link705"
avahi_dir="$LINK705_ROOT/etc/avahi/services"
dnsmasq_dir="$LINK705_ROOT/etc/NetworkManager/dnsmasq-shared.d"
byid="$LINK705_ROOT/dev/serial/by-id"
envfile="$LINK705_ROOT/etc/link705/gps.env"
# readlink -f resolves links in the root itself too; strip that form.
realroot=$(cd "${LINK705_ROOT:-/}" 2>/dev/null && pwd -P) || realroot=$LINK705_ROOT
[ "$realroot" != / ] || realroot=""

# shellcheck source=/dev/null
. "$LINK705_LIB/card-lib.sh"

# The QMX+'s ports are all by-id names of its USB device; -if00 is its CAT port.
is_qmx_gps() {
  case "$1" in *-if00) return 1 ;; usb-QRP_Labs_QMX*) return 0 ;; esac
  return 1
}
is_qmx_cat() {
  case "$1" in usb-QRP_Labs_QMX*-if00) return 0 ;; esac
  return 1
}

# The USB vendor of a tty: walk up from its /sys device to the idVendor file.
tty_vendor() {
  local d
  d=$(readlink -f "$LINK705_SYS/sys/class/tty/$1/device" 2>/dev/null) || return 1
  while [ -n "$d" ] && [ "$d" != / ] && [ "$d" != . ]; do
    if [ -r "$d/idVendor" ]; then cat "$d/idVendor"; return 0; fi
    d=$(dirname "$d")
  done
  return 1
}

# The /dev path a by-id link resolves to, without the test root.
resolve() {
  local r
  r=$(readlink -f "$byid/$1") || return 1
  [ -e "$r" ] || return 1
  printf '%s\n' "${r#"$realroot"}"
}

ublox_label() {
  local m
  m=$(printf '%s\n' "$1" | sed -n 's/.*\(u-blox_[0-9A-Za-z.-]*\).*/\1/p' | sed -n '1p')
  m=${m#u-blox_}
  m=${m%%_*}
  case "$m" in ''|-*|*.*) printf 'u-blox (USB)\n' ;; *) printf 'u-blox %s (USB)\n' "$m" ;; esac
}

cmd_devices() {
  local seen=" " n p tty want l v short
  if [ -d "$byid" ]; then
    for l in "$byid"/*; do
      [ -L "$l" ] || continue
      n=${l##*/}
      p=$(resolve "$n") || continue
      tty=${p##*/}
      v=$(tty_vendor "$tty") || v=""
      if [ "$v" = 1546 ]; then
        if ! radio_conflict "$n" "$p"; then
          printf 'ublox\t%s\t%s\n' "$p" "$(ublox_label "$n")"
          seen="$seen$p "
        fi
      fi
    done
    for l in "$byid"/*; do
      [ -L "$l" ] || continue
      n=${l##*/}
      is_qmx_gps "$n" || continue
      p=$(resolve "$n") || continue
      case "$seen" in *" $p "*) continue ;; esac
      if ! radio_conflict "$n" "$p"; then
        printf 'qmx\t%s\tQMX+ (USB, second port)\n' "$p"
        seen="$seen$p "
      fi
    done
    want=$(chosen_name)
    if [ -n "$want" ] && ! is_qmx_cat "$want" && [ -L "$byid/$want" ] && p=$(resolve "$want") && ! is_pi_serial "$p" && ! radio_conflict "$want" "$p"; then
      case "$seen" in *" $p "*) ;; *)
        short=$want
        [ "${#short}" -le 24 ] || short=${short: -24}
        printf 'chosen\t%s\tchosen port …%s\n' "$p" "$short"
        seen="$seen$p " ;;
      esac
    fi
  fi
  # The I2C feeders' ports, bus 3 then bus 1: only as a feeder makes them, a
  # link to a pty, and through the radio check like any other port.
  feeder_port ttyGPS0 && printf 'i2c\t/dev/ttyGPS0\tPA1010D (I2C, GPIO 5/6)\n'
  feeder_port ttyGPS1 && printf 'i2c\t/dev/ttyGPS1\tPA1010D (I2C bus 1)\n'
  return 0
}

# feeder_port <ttyGPSn>: 0 when /dev/<ttyGPSn> is an I2C feeder's link to a
# pty (/dev/pts/N) and not a radio's port.
feeder_port() {
  local f="$LINK705_ROOT/dev/$1" t
  [ -L "$f" ] || return 1
  t=$(readlink -f "$f" 2>/dev/null) || return 1
  [ -e "$t" ] || return 1
  t=${t#"$realroot"}
  case "$t" in /dev/pts/[0-9]|/dev/pts/[0-9]*[0-9]) ;; *) return 1 ;; esac
  case "${t#/dev/pts/}" in *[!0-9]*) return 1 ;; esac
  ! radio_conflict "$1" "$t"
}

# is_pi_serial <device>: the Pi's own serial port (any name), never a GPS
# source: the card's one GPS wiring is the STEMMA QT cable to I2C bus 3.
is_pi_serial() {
  case "${1##*/}" in serial[0-9]|ttyS[0-9]*|ttyAMA[0-9]*) return 0 ;; *) return 1 ;; esac
}

cmd_known() {
  local n v p
  [ $# -eq 1 ] || { echo "usage: gps known <by-id path>" >&2; return 2; }
  n=${1##*/}
  is_qmx_gps "$n" && return 0
  p=$(resolve "$n") || return 1
  v=$(tty_vendor "${p##*/}") || return 1
  [ "$v" = 1546 ]
}

say() { echo "gps: $1" >&2; }
refuse() { say "$1"; exit 2; }
# first_line <file>: its first line; nothing when it cannot be read.
first_line() { local l=; { IFS= read -r l < "$1"; } 2>/dev/null; printf '%s' "$l"; }
gps_on() { [ "$(first_line "$etc/gps")" = on ]; }
timeserver_on() { [ "$(first_line "$etc/timeserver")" = on ]; }

gps_units="link705-gps-i2c@3 link705-gps-i2c@1 link705-gpsd"

# open_card: the card writable; the trap puts it back should this shell die.
open_card() {
  trap 'card_close' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  card_open || { say "the card could not be made writable"; trap - EXIT; return 1; }
}
shut_card() {
  trap - EXIT
  card_close || { say "the card could not be made read-only again (a reboot puts that right)"; return 1; }
}
# install_share <file> <dest>: a copy of a shipped file, atomically.
install_share() {
  mkdir -p "$(dirname "$2")" && write_atomic "$2" 0644 < "$LINK705_SHARE/$1"
}
need_share() {
  local f
  for f in "$@"; do
    [ -r "$LINK705_SHARE/$f" ] || { say "$LINK705_SHARE/$f is missing"; return 1; }
  done
}

do_on() {
  local r=0
  need_share avahi-gpsd.service || return 1
  open_card || return 1
  { mkdir -p "$etc" && printf 'on\n' | write_atomic "$etc/gps" 0644; } || { say "could not write $etc/gps"; r=1; }
  if [ "$r" -eq 0 ]; then
    # shellcheck disable=SC2086
    systemctl enable $gps_units >/dev/null 2>&1 || { say "the GPS units could not be enabled"; r=1; }
    install_share avahi-gpsd.service "$avahi_dir/link705-gpsd.service" || { say "could not write the Avahi file"; r=1; }
  fi
  shut_card || r=1
  [ "$r" -eq 0 ] || return 1
  # shellcheck disable=SC2086
  systemctl start $gps_units || { say "the GPS units could not be started"; return 1; }
  systemctl restart chrony || { say "chrony could not be restarted"; return 1; }
}

do_timeserver_off() {
  local r=0
  open_card || return 1
  rm -f "$etc/timeserver" "$avahi_dir/link705-ntp.service" "$dnsmasq_dir/link705-ntp.conf"
  { [ ! -e "$etc/timeserver" ] && [ ! -e "$avahi_dir/link705-ntp.service" ] && [ ! -e "$dnsmasq_dir/link705-ntp.conf" ]; } \
    || { say "the time server's files could not be removed"; r=1; }
  shut_card || r=1
  systemctl restart chrony || { say "chrony could not be restarted"; r=1; }
  return "$r"
}

do_off() {
  local r=0
  if timeserver_on; then do_timeserver_off || r=1; fi
  open_card || return 1
  # shellcheck disable=SC2086
  systemctl disable $gps_units >/dev/null 2>&1 || { say "the GPS units could not be disabled"; r=1; }
  rm -f "$etc/gps" "$avahi_dir/link705-gpsd.service"
  { [ ! -e "$etc/gps" ] && [ ! -e "$avahi_dir/link705-gpsd.service" ]; } || { say "the GPS switch could not be removed"; r=1; }
  shut_card || r=1
  # shellcheck disable=SC2086
  systemctl stop $gps_units >/dev/null 2>&1 || { say "the GPS units could not be stopped"; r=1; }
  systemctl restart chrony || { say "chrony could not be restarted"; r=1; }
  return "$r"
}

do_timeserver_on() {
  local r=0
  need_share avahi-ntp.service nm-dnsmasq-ntp.conf || return 1
  gps_on || do_on || return 1
  open_card || return 1
  { mkdir -p "$etc" && printf 'on\n' | write_atomic "$etc/timeserver" 0644; } || { say "could not write $etc/timeserver"; r=1; }
  if [ "$r" -eq 0 ]; then
    install_share avahi-ntp.service "$avahi_dir/link705-ntp.service" &&
      install_share nm-dnsmasq-ntp.conf "$dnsmasq_dir/link705-ntp.conf" || { say "could not write the time server's files"; r=1; }
  fi
  shut_card || r=1
  [ "$r" -eq 0 ] || return 1
  systemctl restart chrony || { say "chrony could not be restarted"; return 1; }
}

# radio_settings: radio_devs = the CAT ports set in config.json (cat_device),
# radio.json (the Radio tab's serial_port) and qft8-bridge.env
# (QFT8_CAT_DEVICE), one word each. Fails when a file that exists cannot be
# read or parsed; but a damaged radio.json is no radio saved, as it is for the
# services that serve it.
radio_devs=""
radio_settings() {
  local v
  radio_devs=""
  if [ -e "$etc/config.json" ] || [ -L "$etc/config.json" ]; then
    v=$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
v = d.get("cat_device") if isinstance(d, dict) else None
print(v if isinstance(v, str) else "")' "$etc/config.json" 2>/dev/null) || return 1
    radio_devs=$v
  fi
  v=$("$LINK705_LIB/radio-config" get "$etc/radio.json" serial_port 2>/dev/null)
  case $? in
    0) radio_devs="$radio_devs $v" ;;
    1|3) ;;
    *) return 1 ;;
  esac
  # The bridge's radio (radio-save writes QFT8_CAT_DEVICE here).
  if [ -e "$etc/qft8-bridge.env" ] || [ -L "$etc/qft8-bridge.env" ]; then
    [ -f "$etc/qft8-bridge.env" ] && [ -r "$etc/qft8-bridge.env" ] || return 1
    v=$(sed -n 's/^QFT8_CAT_DEVICE=//p' "$etc/qft8-bridge.env") || return 1
    v=$(printf '%s\n' "$v" | tail -n 1)
    v=${v#[\"\']}; v=${v%[\"\']}
    radio_devs="$radio_devs $v"
  fi
  return 0
}

# The path of a by-id link and the radio ports it must never be.
chosen_port_check() {
  local p=$1 n t
  case "$p" in
    /dev/serial/by-id/*) ;;
    *) refuse "$p is not a serial port under /dev/serial/by-id" ;;
  esac
  n=${p#/dev/serial/by-id/}
  case "$n" in ''|*[!A-Za-z0-9._:+@,=-]*|.|..) refuse "$p is not a listed serial port" ;; esac
  [ -L "$byid/$n" ] || refuse "$p is not a listed serial port"
  t=$(resolve "$n") || refuse "$p does not lead to a device"
  is_pi_serial "$t" && refuse "$p leads to the Pi's serial port, which is not a GPS source"
  if cmd_known "$n"; then refuse "$n is a GPS the card recognises by itself"; fi
  radio_conflict "$n" "$t" && refuse "$radio_why"
  return 0
}

# radio_conflict <by-id name> <resolved device>: 0 if the port is a radio's
# (or cannot be shown not to be), with the reason in radio_why. No exit and
# no message: gps devices asks it at every start and drops such a port
# silently; gps port refuses with the reason. Fails closed, but for a damaged
# radio.json (radio_settings).
radio_why=""; radio_state=""
radio_conflict() {
  local n=$1 t=$2 other ot
  is_qmx_cat "$n" && { radio_why="$n is the QMX+'s CAT port"; return 0; }
  case "$n" in ttySC*) radio_why="$n is a radio's port"; return 0 ;; esac
  case "${t##*/}" in ttySC*) radio_why="$n is a radio's port"; return 0 ;; esac
  # The radios the card is set to: config.json's cat_device, radio.json's
  # serial_port, qft8-bridge.env's QFT8_CAT_DEVICE. A file that is there but
  # cannot be read or parsed counts as a conflict: a missing one means no
  # radio is chosen there, and so does a damaged radio.json.
  if [ -z "$radio_state" ]; then
    if radio_settings; then radio_state=ok; else radio_state=bad; fi
  fi
  [ "$radio_state" = ok ] || { radio_why="cannot read the radio settings"; return 0; }
  for other in $radio_devs; do
    ot=$(readlink -f "$LINK705_ROOT$other" 2>/dev/null) || ot=""
    ot=${ot#"$realroot"}
    if [ -n "$ot" ] && [ "$ot" = "$t" ]; then radio_why="$n is the radio's CAT port ($other)"; return 0; fi
    if [ "${other##*/}" = "$n" ]; then radio_why="$n is the radio's CAT port"; return 0; fi
  done
  # Any other name of a QMX+'s CAT port that leads to the same device.
  for other in "$byid"/usb-QRP_Labs_QMX*-if00; do
    [ -L "$other" ] || continue
    ot=$(resolve "${other##*/}" 2>/dev/null) || continue
    if [ "$ot" = "$t" ]; then radio_why="$n leads to the QMX+'s CAT port"; return 0; fi
  done
  return 1
}

# port-ok <path>: exit 0 if the path may be the GPS port, 1 if it may not, with
# no change and no output. For the installer (not in sudoers).
cmd_port_ok() {
  local p=${1:-} n t
  [ $# -eq 1 ] || return 2
  case "$p" in /dev/serial/by-id/*) ;; *) return 1 ;; esac
  n=${p#/dev/serial/by-id/}
  case "$n" in ''|*[!A-Za-z0-9._:+@,=-]*|.|..) return 1 ;; esac
  [ -L "$byid/$n" ] || return 1
  t=$(resolve "$n") || return 1
  ! is_pi_serial "$t" || return 1
  ! cmd_known "$n" || return 1
  ! radio_conflict "$n" "$t"
}

cmd_port() {
  local arg r=0 active=no
  [ $# -eq 1 ] || refuse "usage: gps port <by-id path|none>"
  arg=$1
  [ "$arg" = none ] || chosen_port_check "$arg"
  radio_lock; case $? in
    0) ;;
    1) say "another action is in progress; try again in a moment"; exit 1 ;;
    *) say "cannot use the lock in $LINK705_RUN"; exit 1 ;;
  esac
  ! mode_running link705-gpsd || active=yes
  open_card || return 1
  if [ "$arg" = none ]; then
    rm -f "$envfile"
    [ ! -e "$envfile" ] || { say "could not remove $envfile"; r=1; }
  else
    { mkdir -p "$etc" && printf 'GPS_PORT=%s\n' "$arg" | write_atomic "$envfile" 0644; } || { say "could not write $envfile"; r=1; }
  fi
  shut_card || r=1
  if [ "$r" -eq 0 ] && [ "$active" = yes ]; then
    systemctl restart link705-gpsd || { say "gpsd could not be restarted"; r=1; }
  fi
  return "$r"
}

# The GPS port the owner chose (gps.env), by its by-id name; nothing if none.
chosen_name() {
  local want=""
  [ -r "$envfile" ] && want=$(sed -n 's/^GPS_PORT=//p' "$envfile" | tail -n 1)
  printf '%s' "${want##*/}"
}

# hotplug <ttyname>: give /dev/<ttyname> to the running gpsd when the GPS switch
# is on and the port is one the card recognises (`known`) or the port the owner
# chose, and in either case not a radio's port. Run by
# link705-gps-hotplug@.service, from link705-gps.rules, for every USB serial
# port. The by-id link can appear a moment after the tty, so it is looked for a
# few times. gpsdctl runs only once gpsd's control socket is there (without
# it, gpsdctl would start a gpsd of its own), and is asked again every 2 s for
# up to 30 s while gpsd is starting (at boot); GPSD_OPTIONS keeps any gpsd it
# might still start read-only.
cmd_hotplug() {
  local t tries n l i=0 chosen sock="$LINK705_ROOT/run/gpsd.sock"
  [ $# -eq 1 ] || refuse "usage: gps hotplug <ttyname>"
  t=${1##*/}
  case "$t" in ''|*[!A-Za-z0-9._-]*|.|..) refuse "$1 is not a tty name" ;; esac
  gps_on || return 0
  chosen=$(chosen_name)
  tries=${LINK705_HOTPLUG_TRIES:-10}
  while :; do
    for l in "$byid"/*; do
      [ -L "$l" ] || continue
      n=${l##*/}
      [ "$(resolve "$n" 2>/dev/null)" = "/dev/$t" ] || continue
      if cmd_known "$n" || { [ -n "$chosen" ] && [ "$n" = "$chosen" ]; }; then
        # A radio's port (the QMX+'s second port can be the TCI radio's, a
        # u-blox-vendor port or the chosen one can be set as a radio's) is
        # never handed to gpsd.
        radio_conflict "$n" "/dev/$t" && return 0
        gpsd_add "/dev/$t" "$sock"
        return $?
      fi
    done
    i=$((i + 1))
    [ "$i" -lt "$tries" ] || break
    sleep 0.3
  done
  return 0
}

# gpsd_add <device> <socket>: `gpsdctl add`, retried while gpsd starts.
gpsd_add() {
  local i=0 tries=${LINK705_GPSDCTL_TRIES:-15} wait=${LINK705_GPSDCTL_WAIT:-2}
  while :; do
    if [ -S "$2" ] && GPSD_SOCKET=$2 GPSD_OPTIONS="-b -n" gpsdctl add "$1"; then
      return 0
    fi
    i=$((i + 1))
    [ "$i" -lt "$tries" ] || break
    sleep "$wait"
  done
  say "gpsd did not take $1"
  return 1
}

# i2c-ok <bus>: 0 when a PA1010D may be looked for on that bus. Bus 1 belongs to
# the hat when its ID EEPROM is there (it can be there before the sound card is
# registered, at boot) or its sound card is.
cmd_i2c_ok() {
  [ $# -eq 1 ] || return 1
  case "$1" in
    3) [ -e "$LINK705_ROOT/dev/i2c-3" ] ;;
    1)
      [ -e "$LINK705_ROOT/dev/i2c-1" ] || return 1
      [ ! -e "$LINK705_ROOT/proc/device-tree/hat" ] || return 1
      # shellcheck source=/dev/null
      . "$LINK705_LIB/hat-lib.sh" || return 1
      ! hat_card >/dev/null
      ;;
    *) return 1 ;;
  esac
}

# chrony-conf: chrony's generated files in $LINK705_RUN/chrony, from the two
# switches and /dev/pps0. Run by chrony's ExecStartPre as root; writes only to
# /run (memory), so no card_open. Unreadable switches count as off. There is no
# `local` directive: a time server without GPS time says "not synchronised".
# NMEA time comes from gpsd's NTP shared memory. gpsd attaches all twelve
# segments as root when it starts, so a device added later (hotplug, the I2C
# feeders) gets one too, and chrony attaches as root before it drops to
# _chrony. gpsd gives each serial or USB device two segments in the order it
# opens them, NMEA time then PPS (from DCD, which none of the card's receivers
# has): 0/1, 2/3 ... up to its six devices. So chrony reads the even units,
# refid GPS<unit>, of the first five (a refid has at most four characters, and
# GPS10 would stop chrony), all with one offset and delay: NMEA arrives some
# tens to a few hundred milliseconds after the second, by a different amount
# on each receiver, which `delay 0.2 precision 1e-1` declares without tuning
# any. A pseudo-terminal (the I2C feeders' links) gets no segment from gpsd, so
# each I2C feeder writes its RMC time itself, to unit 12 + bus, outside gpsd's
# 0-11: unit 13, refid I2C1, and unit 15, refid I2C3. Like gpsd, it stamps
# each RMC with the start of that second's burst of sentences (the first read
# with data after the bus ran dry), not with the moment the RMC line is
# complete, which comes after GGA, GSA and GSV and moves with the satellite
# count. The bus is polled every 0.1 s while dry, so the start is known to a
# tenth: `delay 0.2 precision 1e-1`, the same as gpsd's units. With an I2C unit
# as the reference, the root distance chrony declares (delay/2 + dispersion) is
# about 0.2 s, under the half second a PPS without lock needs. That check uses
# the declared distance, not the real error, which is the module's lag from the
# second to its burst plus up to 0.1 s of polling: not yet measured, so offset
# 0.0 is an expectation. Before a PA1010D on I2C plus its PPS wire is relied on
# to set the clock with no internet, the bench measures I2C3's offset against
# the internet (chronyc sourcestats) and sets `offset` here.
nmea_units="0 2 4 6 8"
i2c_units="13:I2C1 15:I2C3"
cmd_chrony_conf() {
  local d="$LINK705_RUN/chrony" gps=0 ts=0 u ctmp stmp
  gps_on && gps=1
  timeserver_on && ts=1
  mkdir -p "$d" && chmod 0755 "$d" || { say "cannot write $d"; return 1; }
  ctmp=$(mktemp "$d/.conf.XXXXXX") || { say "cannot write $d"; return 1; }
  stmp=$(mktemp "$d/.sources.XXXXXX") || { rm -f "$ctmp"; say "cannot write $d"; return 1; }
  {
    echo "# generated by gps chrony-conf; do not edit"
    if [ "$gps" = 1 ]; then
      echo "# NMEA time from gpsd's shared memory, one unit per GPS gpsd has open."
      for u in $nmea_units; do
        echo "refclock SHM $u refid GPS$u offset 0.0 delay 0.2 precision 1e-1 poll 2"
      done
      echo "# NMEA time of a PA1010D on I2C bus 1 or 3, written by its feeder."
      for u in $i2c_units; do
        echo "refclock SHM ${u%%:*} refid ${u#*:} offset 0.0 delay 0.2 precision 1e-1 poll 2"
      done
      if [ -e "$LINK705_ROOT/dev/pps0" ]; then
        echo "# PPS without lock: chrony takes a pulse only once the clock is within"
        echo "# half a second, which an NMEA or I2C unit above (or the internet) gives it."
        echo "refclock PPS /dev/pps0 refid PPS poll 2 prefer trust"
      fi
    fi
    [ "$ts" = 0 ] || echo "allow all"
  } > "$ctmp"
  if [ "$ts" = 1 ]; then echo "pool 2.debian.pool.ntp.org iburst noselect"; else echo "pool 2.debian.pool.ntp.org iburst"; fi > "$stmp"
  # Both new files complete before either replaces the old one.
  chmod 0644 "$ctmp" "$stmp" 2>/dev/null
  if ! { [ -s "$ctmp" ] && [ -s "$stmp" ]; }; then rm -f "$ctmp" "$stmp"; say "cannot write $d"; return 1; fi
  mv -f "$ctmp" "$d/link705.conf" && mv -f "$stmp" "$d/link705.sources" \
    || { rm -f "$ctmp" "$stmp"; say "cannot write $d"; return 1; }
}

verb=${1:-}
[ $# -eq 0 ] || shift
case "$verb" in
  devices) cmd_devices "$@" ;;
  known) cmd_known "$@" ;;
  on) do_on ;;
  off) do_off ;;
  timeserver-on) do_timeserver_on ;;
  timeserver-off) do_timeserver_off ;;
  port) cmd_port "$@" ;;
  port-ok) cmd_port_ok "$@" ;;
  hotplug) cmd_hotplug "$@" ;;
  i2c-ok) cmd_i2c_ok "$@" ;;
  chrony-conf) cmd_chrony_conf ;;
  *) echo "usage: gps devices|known|on|off|timeserver-on|timeserver-off|port|port-ok|hotplug|i2c-ok|chrony-conf" >&2; exit 2 ;;
esac
