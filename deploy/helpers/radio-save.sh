#!/usr/bin/env bash
# radio-save <model> <radio-port> <baud>: save the radio's
# settings and ask the radio to identify itself, to catch a wrong port. Run
# through sudo by the web page. Prints "answered" or "no-answer"; both are
# exit 0 (the settings are saved either way).
# Exit 0 done, 1 failed, 2 refused input (nothing stopped, opened or written).
#
# The only thing sent to the radio is the model's ID command, through
# benchprobe, with the mode (qft8-bridge or link705d) stopped; it is sent a
# second time only when the first answer is wrong. This script never opens
# a serial port itself.
set -u
# Bytes, not letters of some locale, so the rules below mean what they say.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_SERIAL_DIRS:=/dev/serial/by-id /dev/serial/by-path}"
etc="$LINK705_ROOT/etc/link705"
cfg="$etc/config.json"
envfile="$etc/qft8-bridge.env"
checkfile="$etc/radio-check"

refuse() { echo "radio-save: $1" >&2; exit 2; }
[ $# -eq 3 ] || refuse "usage: radio-save <model> <radio-port> <baud>"
model=$1 radio=$2 baud=$3

. "$LINK705_LIB/card-lib.sh"

# Everything is checked before anything is stopped, opened or written.
case "$model" in ''|*[!a-z0-9]*) refuse "bad model: $model" ;; esac
bauds=$(model_get "$model" BAUDS 2>/dev/null) || refuse "unknown model: $model"
id_cmd=$(model_get "$model" ID_COMMAND) && id_reply=$(model_get "$model" ID_REPLY) \
  && rx_cmd=$(model_get "$model" RX_COMMAND) && sound=$(model_get "$model" SOUND_CARD) \
  && level=$(model_get "$model" LEVEL_CONTROL) && audio=$(model_get "$model" AUDIO_DEVICE) \
  || refuse "the model file for $model is incomplete"
# The receive level's control is optional: a model file without it writes
# neither capture key. One with it must give the level too.
capture_control=$(model_get "$model" CAPTURE_CONTROL 2>/dev/null) || capture_control=""
capture_level=""
if [ -n "$capture_control" ]; then
  capture_level=$(model_get "$model" CAPTURE_LEVEL) || refuse "the model file for $model is incomplete"
fi

baud_ok=no
case "$baud" in ''|*[!0-9]*) ;; *)
  for b in ${bauds//,/ }; do [ "$b" = "$baud" ] && baud_ok=yes; done ;;
esac
[ "$baud_ok" = yes ] || refuse "baud $baud is not one of the $model's: $bauds"

[ -r "$cfg" ] || { echo "radio-save: cannot read $cfg" >&2; exit 1; }
saved=$(python3 -I -c '
import json, sys
c = json.load(open(sys.argv[1]))
v = c.get("cat_device")
print(v if isinstance(v, str) else "")' "$cfg") || { echo "radio-save: $cfg is not valid JSON" >&2; exit 1; }
saved_cat=$saved

# port_ok <path>: exactly <dir>/<entry> for an entry in a serial directory, or
# exactly a port that is already saved (it may be unplugged just now).
port_ok() {
  local p=$1 d
  # Only characters that mean nothing to systemd's EnvironmentFile parser.
  case "$p" in ''|*[!A-Za-z0-9._:+@/,=-]*) return 1 ;; esac
  for d in $LINK705_SERIAL_DIRS; do
    d=${d%/}
    case "${p##*/}" in ''|.|..) continue ;; esac
    if [ "$p" = "$d/${p##*/}" ] && { [ -e "$p" ] || [ -L "$p" ]; }; then return 0; fi
  done
  [ -n "$saved_cat" ] && [ "$p" = "$saved_cat" ]
}
port_ok "$radio" || refuse "$radio is not a listed serial port"

# One radio action at a time; held until this script ends.
radio_lock; case $? in
  0) ;;
  1) echo "radio-save: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "radio-save: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# The new file contents are made now, so a broken file is found before anything
# is stopped. The trailing x keeps the final newline through $( ).
new_cfg=$(python3 -I -c '
import json, sys
path, model, cat, baud, audio = sys.argv[1:6]
c = json.load(open(path))
c["radio_model"] = model
c["cat_device"] = cat
c["cat_baud"] = int(baud)
c["audio_device"] = audio
# The GPS port is in gps.env since 1.3; the installer carried this one over.
c.pop("gps_device", None)
sys.stdout.write(json.dumps(c, indent=2) + "\n")' "$cfg" "$model" "$radio" "$baud" "$audio" && echo x) \
  || { echo "radio-save: could not prepare config.json" >&2; exit 1; }
new_cfg=${new_cfg%x}
# KEY=value is always written; ?KEY=value only when the file has no KEY line
# (a level someone tuned by hand is kept).
env_keys=("QFT8_CAT_DEVICE=$radio" "QFT8_CAT_BAUD=$baud" "QFT8_RX_COMMAND=$rx_cmd"
  "QFT8_SOUND_CARD=$sound" "QFT8_LEVEL_CONTROL=$level")
[ -z "$capture_control" ] || env_keys+=("QFT8_CAPTURE_CONTROL=$capture_control" "?QFT8_CAPTURE_LEVEL=$capture_level")
new_env=$(python3 -I -c '
import os, sys
path = sys.argv[1]
want, missing_only = {}, {}
for a in sys.argv[2:]:
    key, value = a.split("=", 1)
    if key.startswith("?"):
        missing_only[key[1:]] = value
    else:
        want[key] = value
lines = open(path).read().split("\n") if os.path.exists(path) else []
if lines and lines[-1] == "":
    lines.pop()
done = set()
for i, line in enumerate(lines):
    key = line.split("=", 1)[0]
    if "=" in line and not line.lstrip().startswith("#"):
        if key in want:
            lines[i] = key + "=" + want[key]
        done.add(key)
for key, value in list(want.items()) + list(missing_only.items()):
    if key not in done:
        lines.append(key + "=" + value)
sys.stdout.write("\n".join(lines) + "\n")' "$envfile" "${env_keys[@]}" && echo x) \
  || { echo "radio-save: could not prepare qft8-bridge.env" >&2; exit 1; }
new_env=${new_env%x}

# Anything but a stopped service counts as running, and is started again.
running=""
for unit in qft8-bridge link705d; do
  ! mode_running "$unit" || running="$running $unit"
done

rc=0; cleaned=no; probe_pid=""; probe_out=""; wrote=no
# cleanup: runs once, on every way out (also when the helper is killed): end
# the radio check, put the card back, let gpsd go of the port if it was
# written, then start again what was stopped. In that order, so the mode never
# starts with the card changing or with gpsd holding its port.
cleanup() {
  # A signal now must not cut the cleanup short.
  trap '' INT TERM HUP
  [ "$cleaned" = no ] || return 0
  cleaned=yes
  if [ -n "$probe_pid" ] && kill -0 "$probe_pid" 2>/dev/null; then
    kill -TERM "$probe_pid" 2>/dev/null
    wait "$probe_pid" 2>/dev/null
  fi
  [ -z "$probe_out" ] || rm -f "$probe_out"
  card_close || rc=1
  # gpsd drops a port that has become a radio's when it starts again (gps
  # devices); try-restart does nothing when GPS is off. Not a failed save.
  if [ "$wrote" = yes ]; then
    systemctl try-restart link705-gpsd || echo "radio-save: gpsd could not be restarted; it lets go of the radio's port at its next start" >&2
  fi
  for unit in $running; do
    systemctl start "$unit" || { echo "radio-save: $unit could not be started again" >&2; rc=1; }
  done
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# owner_of <file>: uid:gid of a file (GNU stat, or BSD stat on a Mac).
owner_of() { stat -c '%u:%g' "$1" 2>/dev/null || stat -f '%u:%g' "$1"; }

# save <path> <mode> <content>: write atomically and keep the owner and group.
save() {
  local path=$1 mode=$2 content=$3 owner=""
  [ ! -e "$path" ] || owner=$(owner_of "$path") || return 1
  printf '%s' "$content" | write_atomic "$path" "$mode" $owner
}

answer=no-answer
stopped_all=yes
for unit in $running; do
  systemctl stop "$unit" || { echo "radio-save: could not stop $unit" >&2; stopped_all=no; break; }
done
if [ "$stopped_all" = yes ]; then
  # In the background, so that a signal is acted on at once. It keeps the radio
  # lock while it lives, even if this script is killed.
  # The output goes to a private file in the run directory.
  if mkdir -p "$LINK705_RUN" && probe_out=$(umask 077; mktemp "$LINK705_RUN/radio-save.XXXXXX"); then
    # A radio just switched on can garble its first answer (II; for ID019;),
    # so a wrong or missing answer is asked once more, and only then counts.
    for _ in 1 2; do
      benchprobe cat -port "$radio" -baud "$baud" -cmd "$id_cmd" > "$probe_out" 2>/dev/null &
      probe_pid=$!
      if wait "$probe_pid"; then
        # ID_REPLY lists the answers that identify the radio, separated by |.
        probe_text=$(cat "$probe_out")
        old_ifs=$IFS; IFS='|'
        for alt in $id_reply; do
          case "$probe_text" in *"$alt"*) answer=answered ;; esac
        done
        IFS=$old_ifs
      fi
      probe_pid=""
      [ "$answer" = no-answer ] || break
    done
  else
    probe_out=""
    echo "radio-save: cannot make the file for the radio check in $LINK705_RUN; nothing was saved" >&2
    rc=1
  fi
  # The bridge's settings file first: it is what the return to receive
  # (RX;) uses. A power cut before config.json follows leaves the two
  # disagreeing, and card-state reports that ("mismatch") to the Main page.
  [ "$rc" -ne 0 ] || wrote=yes
  if [ "$rc" -eq 0 ] && card_open \
    && save "$envfile" 0644 "$new_env" \
    && save "$cfg" 0640 "$new_cfg" \
    && save "$checkfile" 0644 "$answer
"; then :; else rc=1; fi
else
  rc=1
fi
cleanup
[ "$rc" -eq 0 ] || exit 1
echo "$answer"
