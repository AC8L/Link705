#!/usr/bin/env bash
# tci-save auto|<profile>@<port>: choose the TCI server's radio from what
# tci-detect found (the TCI tab's "Radio" choice). Run through sudo by the web
# page. "auto" serves the first radio found; <profile>@<port> pins one, for
# example qmx@/dev/serial/by-id/usb-QRP_Labs_QMX-if00 or tx500mp@/dev/ttySC0,
# and is served only while detection confirms it.
# The choice is checked against /var/lib/link705/tci-found.json by the
# detector's "choose" command, which opens no port and sends nothing to a
# radio. The radio's keys of /etc/link705/tci.env and TCI_PIN (empty for auto)
# are written; every other line of the file is kept (the server's own
# settings, the comments). Then gpsd is restarted if it runs (so that it lets
# go of the port), and, when the TCI server is running, it is stopped and
# started with the new radio; so is Varanny (link705-varanny), which serves
# the same radio.
# Exit 0 done, 1 failed, 2 refused input (nothing opened or written).
# LINK705_ROOT, LINK705_LIB, LINK705_RADIOS, TCI_PYDIR and TCI_PYTHON are for
# tests.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RADIOS:=$LINK705_ROOT/usr/local/share/link705/radios}"
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}
envfile="$LINK705_ROOT/etc/link705/tci.env"
found_file="$LINK705_ROOT/var/lib/link705/tci-found.json"
serving="$LINK705_ROOT/run/link705-tci/serving"
varanny_serving="$LINK705_ROOT/run/link705-varanny/serving"

refuse() { echo "tci-save: $1" >&2; exit 2; }
[ $# -eq 1 ] || refuse "usage: tci-save auto|<profile>@<port>"
choice=$1

. "$LINK705_LIB/card-lib.sh"
. "$LINK705_LIB/tci-lib.sh"

# Everything is checked before anything is opened or written.
if [ "$choice" != auto ]; then
  profile=${choice%%@*} port=${choice#*@}
  [ "$profile@$port" = "$choice" ] && [ "$profile" != "$choice" ] || refuse "not auto or <profile>@<port>: $choice"
  case "$profile" in ''|*[!a-z0-9]*) refuse "bad profile: $profile" ;; esac
  case "$port" in ''|*[!A-Za-z0-9._:+@/,=-]*) refuse "bad port: $port" ;; esac
fi
[ -s "$found_file" ] || refuse "nothing has been detected yet; press Detect again first"

# One radio action at a time; held until this script ends.
radio_lock; case $? in
  0) ;;
  1) echo "tci-save: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "tci-save: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# python3 -I ignores PYTHONPATH, so the server's directory goes in by hand.
picked=$("$python" -I -c 'import sys
sys.path.insert(0, sys.argv.pop(1))
from link705tci.detect import main
sys.exit(main(sys.argv[1:]))' "$pydir" choose --radios "$LINK705_RADIOS" --found "$found_file" --pin "$choice"; echo "rc=$?")
drc=${picked##*rc=}; picked=${picked%rc=*}
kv=()
case "$drc" in
  0) while IFS= read -r l; do [ -z "$l" ] || kv+=("$l"); done <<<"$picked" ;;
  3) if [ "$choice" != auto ]; then
       refuse "$choice is not among the radios found; press Detect again first"
     fi
     for k in TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL \
              TCI_AUDIO_DEVICE TCI_AUDIO_CHANNEL TCI_DEVICE_NAME TCI_FOUND_HOW; do kv+=("$k="); done ;;
  *) echo "tci-save: the detector failed (exit $drc); nothing was changed" >&2; exit 1 ;;
esac
# TCI_PIN is what was chosen, whatever the detector printed.
new_kv=()
for l in "${kv[@]}"; do
  case "$l" in TCI_PIN=*|'') ;; *) new_kv+=("$l") ;; esac
done
[ "$choice" = auto ] && new_kv+=("TCI_PIN=") || new_kv+=("TCI_PIN=$choice")

# Only characters that mean nothing to systemd's EnvironmentFile parser.
for l in "${new_kv[@]}"; do
  case "$l" in *[!A-Za-z0-9\ ._+/:,=@-]*|=*|[!A-Z]*) echo "tci-save: the detector gave a value with other characters: $l" >&2; exit 1 ;; esac
done

# The new file is made before the card is opened. The trailing x keeps the
# final newline through $( ).
new_env=$(tci_env_merge "$envfile" "${new_kv[@]}"; echo x) || { echo "tci-save: could not prepare tci.env" >&2; exit 1; }
new_env=${new_env%x}

running=no
! mode_running link705-tci || running=yes
varanny_running=no
! mode_running link705-varanny || varanny_running=yes

rc=0
trap 'card_close' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
tci_write "$envfile" "$new_env" || rc=1
trap - EXIT
# gpsd drops a port that has become a radio's when it starts again (gps
# devices), before the TCI server opens it; try-restart does nothing when GPS
# is off. Not a failed save.
systemctl try-restart link705-gpsd || echo "tci-save: gpsd could not be restarted; it lets go of the radio's port at its next start" >&2
# Stopped, not restarted: its stop returns the radio it served to receive
# (from the serving record), and the record goes with it, so the pages read
# the new radio from tci.env until the server has put its own on record.
if [ "$rc" -eq 0 ] && [ "$running" = yes ]; then
  if systemctl stop link705-tci; then
    rm -f "$serving"
    systemctl start link705-tci || { echo "tci-save: the TCI server could not be started" >&2; rc=1; }
  else
    echo "tci-save: the TCI server could not be stopped" >&2; rc=1
  fi
fi
if [ "$rc" -eq 0 ] && [ "$varanny_running" = yes ]; then
  if systemctl stop link705-varanny; then
    rm -f "$varanny_serving"
    systemctl start link705-varanny || { echo "tci-save: Varanny could not be started" >&2; rc=1; }
  else
    echo "tci-save: Varanny could not be stopped" >&2; rc=1
  fi
fi
exit "$rc"
