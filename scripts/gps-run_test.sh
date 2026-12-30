#!/usr/bin/env bash
# Tests for deploy/helpers/gps-run.sh: gpsd's command line, with the device
# paths `gps devices` lists and with none.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/gps-run.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# A fake gpsd that records its arguments, one per line.
cat > "$tmp/gpsd" <<EOT
#!/bin/sh
for a in "\$@"; do printf '%s\\n' "\$a"; done > "$tmp/args"
EOT
# A fake gps whose devices output is set per test.
cat > "$tmp/gps" <<EOT
#!/bin/sh
[ "\$1" = devices ] || exit 2
cat "$tmp/devices"
EOT
chmod 0755 "$tmp/gpsd" "$tmp/gps"
run() { GPS_RUN_GPSD="$tmp/gpsd" GPS_RUN_GPS="$tmp/gps" bash "$script" >"$tmp/out" 2>"$tmp/err"; }
args() { tr '\n' ' ' < "$tmp/args"; }

printf 'ublox\t/dev/ttyACM0\tu-blox 7 (USB)\ni2c\t/dev/ttyGPS0\tPA1010D (I2C, GPIO 5/6)\n' > "$tmp/devices"
run || fail "runs_gpsd_with_device_list: exit"
[ "$(args)" = "-N -n -b -G -F /run/gpsd.sock -S 2947 /dev/ttyACM0 /dev/ttyGPS0 " ] \
  || fail "runs_gpsd_with_device_list: $(args)"
ok runs_gpsd_with_device_list

: > "$tmp/devices"
run || fail "runs_gpsd_with_no_devices: exit"
[ "$(args)" = "-N -n -b -G -F /run/gpsd.sock -S 2947 " ] || fail "runs_gpsd_with_no_devices: $(args)"
ok runs_gpsd_with_no_devices

printf 'i2c\t/dev/ttyGPS0\tPA1010D (I2C, GPIO 5/6)\n' > "$tmp/devices"
run || fail "flags_exact: exit"
for f in -N -n -b -G; do grep -qx -- "$f" "$tmp/args" || fail "flags_exact: $f missing"; done
grep -qx -- -F "$tmp/args" && grep -qx /run/gpsd.sock "$tmp/args" || fail "flags_exact: -F"
grep -qx -- -S "$tmp/args" && grep -qx 2947 "$tmp/args" || fail "flags_exact: -S"
grep -qx -- -D "$tmp/args" && fail "flags_exact: -D present"
grep -q '^-D' "$tmp/args" && fail "flags_exact: -D present"
ok flags_exact
