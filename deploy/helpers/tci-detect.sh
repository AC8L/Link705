#!/usr/bin/env bash
# tci-detect [--again]: find the radio the TCI server serves, and write what
# was found. Run as root: by set-mode when TCI is switched on, and by the TCI
# tab's "Detect again" (with --again). This is the one program that opens
# serial ports to decide anything (link705tci.detect ask: USB ports by name or
# by asking the radio, then the Digirig Zero hat's radio A and B). Nothing is
# written to a radio but its ID question.
#
# It merges the radio's keys into /etc/link705/tci.env (the server's own keys,
# the comments and TCI_PIN stay) and writes the found list,
# /var/lib/link705/tci-found.json, in one open of the card; removes the
# record of the radio being served (/run/link705-tci/serving).
# With no radio the radio keys are written empty.
# With --again the TCI server is stopped first, and started again afterwards
# (after reset-failed) when it is enabled; Varanny (link705-varanny), which
# also holds the radio's ports, likewise: stopped when it runs, and started
# again (after reset-failed) when it is enabled, also when it had failed.
#
# Exit 0 a radio picked, 3 no radio (the settings are written all the same),
# 1 failed (also: the bridge or link705d runs), 2 bad usage.
# LINK705_RADIO_HELD=1: the caller holds the radio lock. LINK705_CARD_HELD=1:
# the caller holds the card open. LINK705_ROOT, LINK705_LIB, LINK705_RADIOS,
# TCI_PYDIR and TCI_PYTHON are for tests.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RADIOS:=$LINK705_ROOT/usr/local/share/link705/radios}"
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}
envfile="$LINK705_ROOT/etc/link705/tci.env"
config="$LINK705_ROOT/etc/link705/config.json"
gpsenv="$LINK705_ROOT/etc/link705/gps.env"
found_file="$LINK705_ROOT/var/lib/link705/tci-found.json"
serving="$LINK705_ROOT/run/link705-tci/serving"

again=no
case $# in
  0) ;;
  1) [ "$1" = --again ] && again=yes || { echo "usage: tci-detect [--again]" >&2; exit 2; } ;;
  *) echo "usage: tci-detect [--again]" >&2; exit 2 ;;
esac

. "$LINK705_LIB/card-lib.sh"
. "$LINK705_LIB/tci-lib.sh"

radio_lock; case $? in
  0) ;;
  1) echo "tci-detect: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "tci-detect: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# The bridge and the emulator hold the radio's port; the TCI server and
# Varanny are not among them (they are stopped here with --again).
for u in qft8-bridge link705d; do
  if mode_running "$u"; then echo "tci-detect: $u is running and holds the radio; nothing was changed" >&2; exit 1; fi
done

pin=$(sed -n 's/^TCI_PIN=//p' "$envfile" 2>/dev/null | tail -n 1)
gps=$("$python" -I -c '
import json, sys
try:
    v = json.load(open(sys.argv[1])).get("gps_device")
except (OSError, ValueError, AttributeError):
    v = None
print(v if isinstance(v, str) else "")' "$config" 2>/dev/null) || gps=""
# The port chosen on the GPS tab (gps.env's GPS_PORT, a by-id name): left
# alone too. The u-blox and the QMX+'s second port the detector knows itself.
gps_tab=$(sed -n 's/^GPS_PORT=//p' "$gpsenv" 2>/dev/null | tail -n 1)
gps_tab=${gps_tab##*/}

tmpf=""
# On every way out: the temporary file goes, the card is closed, and a unit
# that --again stopped (the TCI server, Varanny) is started again (when enabled), after reset-failed. On
# a failure tci.env is as it was, so it serves the old radio.
stopped=no
varanny_stopped=no
cleanup() {
  local rc=$?
  [ -z "$tmpf" ] || rm -f "$tmpf"
  card_close || rc=1
  if [ "$stopped" = yes ] && systemctl is-enabled link705-tci >/dev/null 2>&1; then
    systemctl reset-failed link705-tci
    systemctl start link705-tci || { echo "tci-detect: the TCI server could not be started" >&2; rc=1; }
  fi
  if [ "$varanny_stopped" = yes ] && systemctl is-enabled link705-varanny >/dev/null 2>&1; then
    systemctl reset-failed link705-varanny
    systemctl start link705-varanny || { echo "tci-detect: Varanny could not be started" >&2; rc=1; }
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
mkdir -p "$LINK705_RUN" && tmpf=$(mktemp "$LINK705_RUN/tci-found.XXXXXX") \
  || { echo "tci-detect: cannot make a temporary file in $LINK705_RUN" >&2; exit 1; }

if [ "$again" = yes ]; then
  stopped=yes
  systemctl stop link705-tci || { echo "tci-detect: the TCI server could not be stopped" >&2; exit 1; }
  if mode_running link705-varanny; then
    varanny_stopped=yes
    systemctl stop link705-varanny || { echo "tci-detect: Varanny could not be stopped" >&2; exit 1; }
  elif systemctl is-enabled link705-varanny >/dev/null 2>&1; then
    # Enabled but not running (it had failed): started again afterwards, as
    # the TCI server is.
    varanny_stopped=yes
  fi
fi

# python3 -I ignores PYTHONPATH, so the server's directory goes in by hand.
args=(ask --radios "$LINK705_RADIOS" --pin "$pin" --found "$tmpf")
[ -z "$gps" ] || args+=(--skip "$gps")
[ -z "$gps_tab" ] || args+=(--skip "/dev/serial/by-id/$gps_tab")
picked=$("$python" -I -c 'import sys
sys.path.insert(0, sys.argv.pop(1))
from link705tci.detect import main
sys.exit(main(sys.argv[1:]))' "$pydir" "${args[@]}"; echo "rc=$?")
drc=${picked##*rc=}; picked=${picked%rc=*}
case "$drc" in
  0) ;;
  3) picked="" ;;
  *) echo "tci-detect: the detector failed (exit $drc); nothing was written" >&2; exit 1 ;;
esac

kv=()
if [ "$drc" -eq 0 ]; then
  while IFS= read -r l; do [ -z "$l" ] || kv+=("$l"); done <<<"$picked"
else
  for k in TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL \
           TCI_AUDIO_DEVICE TCI_AUDIO_CHANNEL TCI_DEVICE_NAME TCI_FOUND_HOW; do kv+=("$k="); done
fi
# Only characters that mean nothing to systemd's EnvironmentFile parser.
for l in "${kv[@]}"; do
  case "$l" in *[!A-Za-z0-9\ ._+/:,=@-]*|=*|[!A-Z]*) echo "tci-detect: the detector gave a value with other characters: $l" >&2; exit 1 ;; esac
done
new_env=$(tci_env_merge "$envfile" "${kv[@]}"; echo x) || { echo "tci-detect: could not prepare tci.env" >&2; exit 1; }
new_env=${new_env%x}
found_json=$(cat "$tmpf"; echo x) && found_json=${found_json%x}
[ -n "$found_json" ] || { echo "tci-detect: the detector wrote no found list" >&2; exit 1; }

rc=0
card_open || { echo "tci-detect: the card could not be opened" >&2; exit 1; }
mkdir -p "$(dirname "$found_file")" || rc=1
[ "$rc" -ne 0 ] || tci_write "$envfile" "$new_env" || rc=1
[ "$rc" -ne 0 ] || tci_write "$found_file" "$found_json" || rc=1
[ "$rc" -ne 0 ] || rm -f "$serving" || rc=1
card_close || { echo "tci-detect: the card could not be made read-only again" >&2; rc=1; }
[ "$rc" -eq 0 ] || exit 1

[ "$drc" -eq 0 ] && exit 0 || exit 3
