#!/usr/bin/env bash
# tci-save <model> <radio-port> <baud>: choose the TCI server's radio (the
# Initialize page's "Radio for the TCI Server"). Run through sudo by the web
# page. Writes the radio's keys of /etc/link705/tci.env from the radio's
# profile (radios/<model>.model, which must name a TCI_DRIVER) and the port;
# every other line of the file is kept (the server's own settings, the
# comments). Then restarts gpsd if it runs (so that it lets go of the port),
# and, when the TCI server is running, restarts it with the new radio. Nothing is sent to the radio: opening a CAT port raises DTR and RTS,
# and the server reads the radio itself when a client connects.
# Exit 0 done, 1 failed, 2 refused input (nothing opened or written).
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_SERIAL_DIRS:=/dev/serial/by-id /dev/serial/by-path}"
envfile="$LINK705_ROOT/etc/link705/tci.env"

refuse() { echo "tci-save: $1" >&2; exit 2; }
[ $# -eq 3 ] || refuse "usage: tci-save <model> <radio-port> <baud>"
model=$1 radio=$2 baud=$3

. "$LINK705_LIB/card-lib.sh"

# Everything is checked before anything is opened or written.
case "$model" in ''|*[!a-z0-9]*) refuse "bad model: $model" ;; esac
bauds=$(model_get "$model" BAUDS 2>/dev/null) || refuse "unknown model: $model"
driver=$(model_get "$model" TCI_DRIVER 2>/dev/null) || refuse "$model is not a radio for the TCI server"
name=$(model_get "$model" NAME) && sound=$(model_get "$model" SOUND_CARD) \
  || refuse "the model file for $model is incomplete"
hamlib_model="" digu="" digl=""
case "$driver" in
  lab599) ;;
  hamlib)
    hamlib_model=$(model_get "$model" HAMLIB_MODEL) || refuse "the model file for $model has no HAMLIB_MODEL"
    digu=$(model_get "$model" HAMLIB_DIGU 2>/dev/null) || digu=""
    digl=$(model_get "$model" HAMLIB_DIGL 2>/dev/null) || digl="" ;;
  *) refuse "the model file for $model names an unknown TCI_DRIVER: $driver" ;;
esac
# Only characters that mean nothing to systemd's EnvironmentFile parser.
for v in "$name" "$sound" "$hamlib_model" "$digu" "$digl"; do
  case "$v" in *[!A-Za-z0-9\ ._+/-]*) refuse "the model file for $model has a value with other characters: $v" ;; esac
done

baud_ok=no
case "$baud" in ''|*[!0-9]*) ;; *)
  for b in ${bauds//,/ }; do [ "$b" = "$baud" ] && baud_ok=yes; done ;;
esac
[ "$baud_ok" = yes ] || refuse "baud $baud is not one of the $model's: $bauds"

saved=$(sed -n 's/^CAT_DEVICE=//p' "$envfile" 2>/dev/null | tail -n 1)
# port_ok <path>: exactly <dir>/<entry> for an entry in a serial directory, or
# exactly the port already saved (it may be unplugged just now).
port_ok() {
  local p=$1 d
  case "$p" in ''|*[!A-Za-z0-9._:+@/,=-]*) return 1 ;; esac
  for d in $LINK705_SERIAL_DIRS; do
    d=${d%/}
    case "${p##*/}" in ''|.|..) continue ;; esac
    if [ "$p" = "$d/${p##*/}" ] && { [ -e "$p" ] || [ -L "$p" ]; }; then return 0; fi
  done
  [ -n "$saved" ] && [ "$p" = "$saved" ]
}
port_ok "$radio" || refuse "$radio is not a listed serial port"

# One radio action at a time; held until this script ends.
radio_lock; case $? in
  0) ;;
  1) echo "tci-save: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "tci-save: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# The new file is made before the card is opened. The trailing x keeps the
# final newline through $( ).
new_env=$(python3 -I -c '
import os, sys
path = sys.argv[1]
want = dict(a.split("=", 1) for a in sys.argv[2:])
lines = open(path).read().split("\n") if os.path.exists(path) else []
if lines and lines[-1] == "":
    lines.pop()
out, done = [], set()
for line in lines:
    key = line.split("=", 1)[0]
    if "=" in line and not line.lstrip().startswith("#") and key in want:
        if key in done:
            continue                      # one line a key: the last would count
        line = key + "=" + want[key]
        done.add(key)
    out.append(line)
out += [k + "=" + v for k, v in want.items() if k not in done]
sys.stdout.write("\n".join(out) + "\n")' "$envfile" \
  "TCI_RADIO=$model" "CAT_DRIVER=$driver" "CAT_DEVICE=$radio" "CAT_BAUD=$baud" \
  "HAMLIB_MODEL=$hamlib_model" "HAMLIB_DIGU=$digu" "HAMLIB_DIGL=$digl" \
  "TCI_AUDIO_DEVICE=plughw:CARD=$sound,DEV=0" "TCI_DEVICE_NAME=$name" && echo x) \
  || { echo "tci-save: could not prepare tci.env" >&2; exit 1; }
new_env=${new_env%x}

running=no
! mode_running link705-tci || running=yes

rc=0
trap 'card_close' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
owner=""
[ ! -e "$envfile" ] || owner=$(stat -c '%u:%g' "$envfile" 2>/dev/null || stat -f '%u:%g' "$envfile") || rc=1
if [ "$rc" -eq 0 ] && card_open && printf '%s' "$new_env" | write_atomic "$envfile" 0644 $owner; then :; else
  echo "tci-save: could not write $envfile" >&2; rc=1
fi
trap - EXIT
card_close || { echo "tci-save: the card could not be made read-only again" >&2; rc=1; }
# gpsd drops a port that has become a radio's when it starts again (gps
# devices), before the TCI server opens it; try-restart does nothing when GPS
# is off. Not a failed save.
systemctl try-restart link705-gpsd || echo "tci-save: gpsd could not be restarted; it lets go of the radio's port at its next start" >&2
if [ "$rc" -eq 0 ] && [ "$running" = yes ]; then
  systemctl restart link705-tci || { echo "tci-save: the TCI server could not be restarted" >&2; rc=1; }
fi
exit "$rc"
