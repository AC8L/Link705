#!/usr/bin/env bash
# gps-run: gpsd's launcher (installed as /usr/local/lib/link705/gps-run), run by
# link705-gpsd.service. gpsd gets the sources `gps devices` lists, and only
# those: never a port the card does not recognise. It also starts with none,
# because a hot-plugged GPS (gps hotplug) and the I2C feeders add theirs later.
# -N foreground, -n poll without a client, -b never write to a GPS, -G listen
# on all addresses (the firewall decides who may connect), -F the control
# socket for gpsdctl. GPS_RUN_GPSD and GPS_RUN_GPS override the programs (tests).
set -u
export LC_ALL=C
gpsd=${GPS_RUN_GPSD:-/usr/sbin/gpsd}
gps=${GPS_RUN_GPS:-/usr/local/lib/link705/gps}
devs=()
while IFS=$'\t' read -r _kind path _label; do
  [ -z "$path" ] || devs+=("$path")
done < <("$gps" devices)
exec "$gpsd" -N -n -b -G -F /run/gpsd.sock -S 2947 "${devs[@]}"
