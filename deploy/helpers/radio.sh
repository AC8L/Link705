#!/usr/bin/env bash
# radio save MODEL PORT BAUD PTT AUDIO | radio detect [--if-none]: the card's
# saved radio, /etc/link705/radio.json, which the TCI server, TCIBridge,
# Varanny and Hamlib Streaming all serve. Run as root: through sudo by the
# Radio tab, and by set-mode (detect --if-none) when TCI, Varanny or Hamlib
# Streaming is switched on.
#
# save: the Radio tab's five values. radio-config make checks each one against
# the lists the tab shows; no port is opened. A refusal is one line, "radio: "
# and a word: model, port, sound, hat (the Digirig Zero's sound card with
# another port) or value (a baud rate or PTT method that is not on the tab).
#
# detect: asks every radio port which radio is on it (link705tci.detect ask,
# the one program that opens serial ports to decide anything; it sends a radio
# nothing but its ID question) and saves the first one recognised. The GPS's
# ports are left alone. With none recognised nothing is written. A service that
# is on but had failed is started again too. With --if-none it does nothing
# when a radio is saved (a damaged radio.json is none), and leaves a service
# that is not running to the caller. Prints nothing.
#
# Both stop the TCI server, Varanny or Hamlib Streaming, whichever runs, before
# anything is opened or written: the stop returns the radio to receive by the
# settings it was served with. Both start it again on every way out, and after
# Hamlib Streaming's start write its announcement on the network again
# (hamlib-announce on), which names the radio; a failure there is said only.
#
# Exit 0 done, 1 failed, 2 refused or wrong use (nothing stopped, opened or
# written), 3 no radio recognised.
# LINK705_RADIO_HELD=1: the caller holds the radio lock. LINK705_CARD_HELD=1:
# the caller holds the card open. LINK705_ROOT, LINK705_LIB, LINK705_RADIOS,
# LINK705_MODELS, TCI_PYDIR and TCI_PYTHON are for tests.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RADIOS:=$LINK705_ROOT/usr/local/share/link705/radios}"
models=${LINK705_MODELS:-$LINK705_ROOT/usr/local/share/link705/hamlib-models.txt}
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}
file="$LINK705_ROOT/etc/link705/radio.json"
config="$LINK705_ROOT/etc/link705/config.json"
gpsenv="$LINK705_ROOT/etc/link705/gps.env"
radio_config="$LINK705_LIB/radio-config"

say() { echo "radio: $1" >&2; }
usage() { echo "usage: radio save MODEL PORT BAUD PTT AUDIO | radio detect [--if-none]" >&2; exit 2; }
if_none=no
case "${1:-}" in
  save) [ $# -eq 6 ] || usage ;;
  detect)
    case $# in
      1) ;;
      2) [ "$2" = --if-none ] || usage; if_none=yes ;;
      *) usage ;;
    esac ;;
  *) usage ;;
esac
verb=$1; shift

. "$LINK705_LIB/card-lib.sh"
. "$LINK705_LIB/tci-lib.sh"

# One radio action at a time; held until this script ends.
radio_lock; case $? in
  0) ;;
  1) say "another action is in progress; try again in a moment"; exit 1 ;;
  *) say "cannot use the lock in $LINK705_RUN"; exit 1 ;;
esac

# is_saved: 0 when a radio is saved, 1 when none is (no file, or not one that
# radio-config accepts with a model and a baud rate), 2 when that cannot be told.
is_saved() {
  local how key
  for how in "check $file" "get $file rig_model" "get $file baud_rate"; do
    # shellcheck disable=SC2086
    set -- $how
    "$radio_config" "$@" >/dev/null 2>&1
    case $? in 0) ;; 1|3) return 1 ;; *) return 2 ;; esac
  done
}

# The port chosen on the GPS tab (gps.env's GPS_PORT, a by-id name).
gps_tab=$(sed -n 's/^GPS_PORT=//p' "$gpsenv" 2>/dev/null | tail -n 1)
gps_tab=${gps_tab##*/}

work=""           # a file in /run for what a program says
to_start=""       # the services to start on the way out
cleanup() {
  local rc=$? u
  trap '' INT TERM HUP
  [ -z "$work" ] || rm -f "$work"
  card_close || rc=1
  for u in $to_start; do
    systemctl reset-failed "$u" >/dev/null 2>&1
    systemctl start "$u" || { say "$u could not be started"; rc=1; }
    # The card is closed: hamlib-announce opens it itself when the file
    # changes. Its word on standard output is not this program's to print.
    [ "$u" != link705-hamlib ] || "$LINK705_LIB/hamlib-announce" on >/dev/null ||
      say "Hamlib Streaming's announcement on the network could not be written again; switch Hamlib Streaming off and on to try again"
  done
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
mkdir -p "$LINK705_RUN" && work=$(mktemp "$LINK705_RUN/radio.XXXXXX") \
  || { say "cannot make a temporary file in $LINK705_RUN"; exit 1; }

# stop_services: stop the TCI server, Varanny and Hamlib Streaming where they
# run. The record of the radio served goes with the run, once its stop has
# used it.
stop_services() {
  local u
  for u in link705-tci link705-varanny link705-hamlib; do
    mode_running "$u" || continue
    to_start="$to_start $u"
    systemctl stop "$u" || { say "$u could not be stopped"; exit 1; }
    rm -f "$LINK705_ROOT/run/$u/serving"
  done
}

if [ "$verb" = save ]; then
  args=(--models "$models" --saved "$file" --root "$LINK705_ROOT")
  [ -z "$gps_tab" ] || args+=(--skip "/dev/serial/by-id/$gps_tab")
  # The rc= behind the text keeps its final newline through $( ), and is taken
  # off again. After -- a value that begins with - is a value, not an option.
  text=$("$radio_config" make "${args[@]}" -- "$@" 2>"$work"; echo "rc=$?")
  rc=${text##*rc=}; text=${text%rc=*}
  why=$(cat "$work")
  case "$rc:$why" in
    0:*) ;;
    1:model|1:port|1:sound|1:hat) say "$why"; exit 2 ;;
    2:*) say value; exit 2 ;;
    *) say "the values could not be checked (exit $rc); nothing was changed: $why"; exit 1 ;;
  esac
  stop_services
  tci_write "$file" "$text" || exit 1
  # gpsd drops a port that has become the radio's when it starts again (gps
  # devices), before the service opens it; try-restart does nothing when GPS
  # is off. Not a failed save.
  systemctl try-restart link705-gpsd || say "gpsd could not be restarted; it lets go of the radio's port at its next start"
  exit 0
fi

if [ "$if_none" = yes ]; then
  is_saved; case $? in
    0) exit 0 ;;
    1) ;;
    *) say "radio-config could not be run; nothing was changed"; exit 1 ;;
  esac
fi

# The bridge and the emulator hold the radio's port and are not stopped here.
for u in qft8-bridge link705d; do
  if mode_running "$u"; then say "$u is running and holds the radio; nothing was changed"; exit 1; fi
done

gps=$("$python" -I -c '
import json, sys
try:
    v = json.load(open(sys.argv[1])).get("gps_device")
except (OSError, ValueError, AttributeError):
    v = None
print(v if isinstance(v, str) else "")' "$config" 2>/dev/null) || gps=""

stop_services
if [ "$if_none" = no ]; then
  for u in link705-tci link705-varanny link705-hamlib; do
    case " $to_start " in *" $u "*) continue ;; esac
    ! systemctl is-enabled "$u" >/dev/null 2>&1 || to_start="$to_start $u"
  done
fi

# The u-blox and the QMX+'s second port the detector knows itself. python3 -I
# ignores PYTHONPATH, so the server's directory goes in by hand.
args=(ask --radios "$LINK705_RADIOS")
[ -z "$gps" ] || args+=(--skip "$gps")
[ -z "$gps_tab" ] || args+=(--skip "/dev/serial/by-id/$gps_tab")
picked=$("$python" -I -c 'import sys
sys.path.insert(0, sys.argv.pop(1))
from link705tci.detect import main
sys.exit(main(sys.argv[1:]))' "$pydir" "${args[@]}"; echo "rc=$?")
rc=${picked##*rc=}; picked=${picked%rc=*}
case "$rc" in
  0) ;;
  3) exit 3 ;;
  *) say "the detector failed (exit $rc); nothing was written"; exit 1 ;;
esac
text=$(printf '%s' "$picked" | "$radio_config" from-env --radios "$LINK705_RADIOS"; echo "rc=$?")
rc=${text##*rc=}; text=${text%rc=*}
[ "$rc" = 0 ] || { say "the radio found could not be saved (radio-config: exit $rc); nothing was written"; exit 1; }
tci_write "$file" "$text" || exit 1
exit 0
