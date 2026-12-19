#!/usr/bin/env bash
# Tests for `gps chrony-conf` (deploy/helpers/gps.sh) and the shipped chrony.conf:
# chrony's generated files under /run/link705/chrony, from the two switches and
# /dev/pps0. chrony never gets a `local` directive.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/gps.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"; run_dir="$tmp/run"; out="$run_dir/chrony"
mkdir -p "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
export LINK705_ROOT="$root" LINK705_SYS="$tmp" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib"

reset() { rm -rf "${root:?}" "${run_dir:?}"; mkdir -p "$etc" "$root/dev"; }
conf() { bash "$script" chrony-conf 2>"$tmp/err"; }
names="ttyACM0 ttyACM1 ttyACM2 ttyACM3 ttyUSB0 ttyUSB1 ttyUSB2 ttyUSB3 ttyS0 ttyAMA0 ttyGPS0 ttyGPS1"

reset; conf || fail "off_off: exit $?"
[ "$(cat "$out/link705.sources")" = "pool 2.debian.pool.ntp.org iburst" ] || fail "off_off: sources: $(cat "$out/link705.sources")"
! grep -q 'refclock\|allow' "$out/link705.conf" || fail "off_off: conf has refclock or allow"
ok off_off_has_pool_only

reset; echo on > "$etc/gps"; conf || fail "gps_on: exit"
# gpsd hands each serial or USB device two NTP SHM segments in turn, NMEA time
# then PPS: 0/1, 2/3 ... chrony reads the NMEA ones of the first five devices
# (a refid has at most four characters: GPS10 would stop chrony). The I2C
# feeders write their own units, 12 + bus, outside gpsd's 0-11.
[ "$(grep -c '^refclock ' "$out/link705.conf")" = 7 ] || fail "gps_on: not 7 refclocks: $(grep '^refclock' "$out/link705.conf")"
for u in 0 2 4 6 8; do
  grep -qx "refclock SHM $u refid GPS$u offset 0.0 delay 0.2 precision 1e-1 poll 2" "$out/link705.conf" || fail "gps_on: SHM $u: $(grep '^refclock' "$out/link705.conf")"
done
! grep -q 'SOCK\|\.sock' "$out/link705.conf" || fail "gps_on: a SOCK refclock is left"
! grep -q allow "$out/link705.conf" || fail "gps_on: allow without time server"
ok gps_on_has_shm_units

grep -qx "refclock SHM 13 refid I2C1 offset 0.0 delay 0.2 precision 1e-1 poll 2" "$out/link705.conf" || fail "gps_on: I2C1: $(grep '^refclock' "$out/link705.conf")"
grep -qx "refclock SHM 15 refid I2C3 offset 0.0 delay 0.2 precision 1e-1 poll 2" "$out/link705.conf" || fail "gps_on: I2C3: $(grep '^refclock' "$out/link705.conf")"
# none of gpsd's twelve units (0-11) is the feeders'
sed -n 's/^refclock SHM \([0-9]*\) refid I2C.*/\1/p' "$out/link705.conf" | awk '$1 < 12 { bad = 1 } END { exit bad }' || fail "an I2C unit among gpsd's"
ok gps_on_has_i2c_units

# One uniform line for every NMEA unit; the refids are GPS<unit> or I2C<bus>,
# unique, and every one (PPS too, below) at most four characters.
[ "$(sed -n 's/^refclock SHM [0-9]* refid GPS[0-9]* //p' "$out/link705.conf" | sort -u | wc -l | tr -d ' ')" = 1 ] || fail "nmea lines differ"
ids=$(sed -n 's/^refclock .* refid \([^ ]*\).*/\1/p' "$out/link705.conf")
[ "$(echo "$ids" | sort -u | wc -l | tr -d " ")" = 7 ] || fail "refids not unique"
echo "$ids" | grep -v -x 'GPS[0-9]*\|I2C[13]' && fail "a refid that is not GPS<unit> or I2C<bus>"
echo "$ids" | awk 'length($0) > 4 { bad = 1 } END { exit bad }' || fail "refid longer than 4"
ok refids_gps_unit_unique

reset; echo on > "$etc/gps"; conf
! grep -q PPS "$out/link705.conf" || fail "pps line without device"
ok no_pps_line_without_device

reset; echo on > "$etc/gps"; : > "$root/dev/pps0"; conf
grep -qx 'refclock PPS /dev/pps0 refid PPS poll 2 prefer trust' "$out/link705.conf" || fail "pps line missing"
sed -n 's/^refclock .* refid \([^ ]*\).*/\1/p' "$out/link705.conf" | awk 'length($0) > 4 { bad = 1 } END { exit bad }' || fail "pps: refid longer than 4"
# An I2C board and its PPS wire, with no internet: the I2C unit is beside it.
grep -q '^refclock SHM 15 refid I2C3 ' "$out/link705.conf" || fail "pps without the I2C unit beside it"
! grep -q '^refclock PPS.* lock' "$out/link705.conf" || fail "pps has lock"
# Without lock, chrony takes a pulse only once the clock is within half a
# second: the NMEA units are what get it there when there is no internet.
grep -q '^refclock SHM 0 ' "$out/link705.conf" || fail "pps without an NMEA unit beside it"
grep -q '^#.*half a second' "$out/link705.conf" || fail "pps: the conf does not say why PPS has no lock"
ok pps_line_with_device

reset; echo on > "$etc/gps"; echo on > "$etc/timeserver"; conf
[ "$(cat "$out/link705.sources")" = "pool 2.debian.pool.ntp.org iburst noselect" ] || fail "noselect missing"
grep -qx 'allow all' "$out/link705.conf" || fail "allow all missing"
ok timeserver_on_pool_noselect_and_allow

# time server on, GPS file missing, then with a pps device: never a local directive
for setup in "ts" "ts+pps" "gps" "both+pps" "none"; do
  reset
  case $setup in ts*|both*) echo on > "$etc/timeserver" ;; esac
  case $setup in gps|both*) echo on > "$etc/gps" ;; esac
  case $setup in *pps) : > "$root/dev/pps0" ;; esac
  conf || fail "local: exit for $setup"
  ! grep -rq '^[[:space:]]*local' "$out" || fail "local directive for $setup"
done
ok timeserver_without_gps_has_no_local

grep -qx 'confdir /run/link705/chrony' "$repo/deploy/chrony.conf" || fail "shipped: confdir"
grep -qx 'sourcedir /run/link705/chrony' "$repo/deploy/chrony.conf" || fail "shipped: sourcedir"
grep -qx 'driftfile /run/chrony/chrony.drift' "$repo/deploy/chrony.conf" || fail "shipped: driftfile"
grep -qx 'makestep 1 -1' "$repo/deploy/chrony.conf" || fail "shipped: makestep"
grep -qx 'maxupdateskew 100.0' "$repo/deploy/chrony.conf" || fail "shipped: maxupdateskew"
! grep -Eq '^[[:space:]]*(pool|server|allow|local|logdir|refclock)' "$repo/deploy/chrony.conf" || fail "shipped: forbidden directive"
grep -qx 'ExecStartPre=+/usr/local/lib/link705/gps chrony-conf' "$repo/deploy/chrony-link705.conf" || fail "dropin"
ok shipped_conf_has_no_pool_allow_local

# unreadable switch files count as off; no temp file left; exit 0
reset; mkdir "$etc/gps"; echo on > "$etc/timeserver"; chmod 0 "$etc/timeserver"
conf || fail "unreadable: exit"
! grep -q refclock "$out/link705.conf" || fail "unreadable gps treated on"
[ -z "$(ls -A "$out" | grep -v '^link705\.\(conf\|sources\)$')" ] || fail "temp file left: $(ls -A "$out")"
ok unreadable_switches_are_off

# cannot write /run/link705/chrony: non-zero
reset; mkdir -p "$run_dir"; : > "$run_dir/chrony"
conf && fail "unwritable run dir exited 0"
ok unwritable_run_dir_fails
