#!/usr/bin/env bash
# varanny-modem: the modem's command, run by Varanny (on a client's "start")
# with the environment varanny-run gave Varanny: the saved radio's keys (from
# radio-config env) and the settings of /etc/link705/varanny.env.
# Its argument (Varanny's Args, "hf") is ignored.
#
# It waits for the rig control (varanny-cat, which Varanny starts first) to
# take a connection on 127.0.0.1:VARANNY_RIG_PORT, 50 tries of 0.2 s, and then
# runs XARA as its child:
#   xara --call VARANNY_CALL --hf XARA_HF_BANDWIDTH --audio XARA_AUDIO
#        --capture DEV --playback DEV --radio
#        --ptt rigctld:127.0.0.1:VARANNY_RIG_PORT --addr 0.0.0.0
#        --port VARA_PORT --kiss-port off
#        --ui-addr 0.0.0.0 --ui-port XARA_UI_PORT
# then the drive (below), --registered unless
# XARA_REGISTERED is no, and --hf-keying-dir /etc/link705/xara/keying-hf when
# that directory exists (the owner's VARA tables, put there by hand).
# XARA_AUDIO is the sound system, alsa (also when not set) or coreaudio.
# XARA's own web page (--ui-port, 8085 when not set) is to look at only: the
# waterfall, the levels, the link. It is never given --ui-control, with which
# the page can key the radio: the card's pages have no login.
# The drive, XARA's transmit level in dB, is XARA_DRIVE_DB of the settings,
# else XARA_DRIVE_DB of the radio's profile
# (/usr/local/share/link705/radios/<TCI_RADIO>.model, read as text), else
# none is given and XARA uses its own (-5). 0 or less is given as
# --drive-db D. Above 0 it is --drive-max-db MOST --drive-db D, where MOST is
# the profile's XARA_DRIVE_MAX_DB, a whole number 0 to 12 (anything else, or
# no profile, counts as 0): --drive-max-db is the card's patch to XARA
# (third_party/xara/patches), made for the QMX+, which needs a full-scale
# signal for full power; above 0 XARA clips the signal's peaks. A radio
# whose profile names no XARA_DRIVE_MAX_DB (the TX-500MP, which is linear and
# must not be overdriven) is never driven above 0.
# DEV is the radio's sound device TCI_AUDIO_DEVICE; for a radio on one side
# of the Digirig Zero hat (TCI_AUDIO_CHANNEL left or right) it is
# link705_radio_a or link705_radio_b, defined in the card's own ALSA file,
# which XARA alone is given through ALSA_CONFIG_PATH. That file is
# varanny-asound.conf in LINK705_SHARE (/usr/local/share/link705).
# TERM, INT or HUP (Varanny stopping the modem) is passed on to XARA as TERM,
# and XARA is waited for. Once XARA has ended, for any reason (a stop, a
# crash, the kernel killing it for memory), the rig control is told to
# receive: one line, T 0, to 127.0.0.1:VARANNY_RIG_PORT, within about 2 s,
# its answer or failure ignored (no serial port is opened here, and nothing
# else is ever sent). The rig control unkeys by itself when the client that
# keyed goes away; this is the second way back to receive when XARA dies
# while keyed.
# Exit 1 with one line when VARANNY_CALL, TCI_AUDIO_DEVICE or CAT_DRIVER is
# empty, when XARA_AUDIO is another word, when the drive is not a plain number
# of dB (-30, 4, 2.5) or is above what the profile allows, or when the rig
# control never answers (XARA not started, no T 0);
# 143, 130 or 129 after TERM, INT or HUP; else XARA's own exit.
#
# XARA_BIN (/usr/local/bin/xara), VARANNY_KEYING_DIR, VARANNY_RIG_TRIES and
# TCI_RADIOS override the program, the directory, the tries and the profiles'
# directory (tests). LINK705_SHARE and XARA_AUDIO, above, are for a computer
# and not set on a card.
set -u
xara=${XARA_BIN:-/usr/local/bin/xara}
radios=${TCI_RADIOS:-/usr/local/share/link705/radios}
keying=${VARANNY_KEYING_DIR:-/etc/link705/xara/keying-hf}
tries=${VARANNY_RIG_TRIES:-50}
rig_port=${VARANNY_RIG_PORT:-4532}
share=${LINK705_SHARE:-/usr/local/share/link705}
audio=${XARA_AUDIO:-alsa}

[ -n "${VARANNY_CALL:-}" ] || { echo "varanny-modem: no callsign: enter it on the Varanny tab" >&2; exit 1; }
[ -n "${TCI_AUDIO_DEVICE:-}" ] || { echo "varanny-modem: no radio sound device: press Detect on the Radio tab" >&2; exit 1; }
[ -n "${CAT_DRIVER:-}" ] || { echo "varanny-modem: no radio: press Detect on the Radio tab" >&2; exit 1; }
case "$audio" in
  alsa|coreaudio) ;;
  *) echo "varanny-modem: the sound system (XARA_AUDIO) is not alsa or coreaudio: $audio; XARA not started" >&2; exit 1 ;;
esac

# profile_get KEY: KEY's value in the radio's profile, or nothing. The file
# is read as text, never run; the value is everything after the first =.
profile_get() {
  local line
  case "${TCI_RADIO:-}" in ''|*[!a-z0-9]*) return 0 ;; esac
  [ -r "$radios/$TCI_RADIO.model" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "${line%%=*}" = "$1" ] && [ "$line" != "${line#*=}" ]; then
      printf '%s\n' "${line#*=}"
      return 0
    fi
  done < "$radios/$TCI_RADIO.model"
}
# hundredths D: a checked drive (-DD.DD) as a whole number of hundredths.
hundredths() {
  local v=${1#-} f=0
  [ "$v" = "${v%%.*}" ] || f=${v#*.}
  f=${f}0
  v=$((10#${v%%.*} * 100 + 10#${f:0:2}))
  [ "$1" = "${1#-}" ] || v=$((-v))
  echo "$v"
}

drive=${XARA_DRIVE_DB:-}
[ -n "$drive" ] || drive=$(profile_get XARA_DRIVE_DB)
drive_most=$(profile_get XARA_DRIVE_MAX_DB)
case "$drive_most" in [0-9]|1[0-2]) ;; *) drive_most=0 ;; esac
if [ -n "$drive" ]; then
  [[ "$drive" =~ ^-?[0-9]{1,2}(\.[0-9]{1,2})?$ ]] ||
    { echo "varanny-modem: the drive (XARA_DRIVE_DB) is not a number of dB: $drive; XARA not started" >&2; exit 1; }
  if [ "$(hundredths "$drive")" -gt $((drive_most * 100)) ]; then
    radio_name=$(profile_get NAME)
    echo "varanny-modem: the drive (XARA_DRIVE_DB) is $drive dB, and ${radio_name:-this radio} may be driven to $drive_most dB at most; XARA not started" >&2
    exit 1
  fi
fi

case "${TCI_AUDIO_CHANNEL:-}" in
  left) dev=link705_radio_a ;;
  right) dev=link705_radio_b ;;
  *) dev=$TCI_AUDIO_DEVICE ;;
esac
if [ "$dev" != "$TCI_AUDIO_DEVICE" ]; then
  export ALSA_CONFIG_PATH=/usr/share/alsa/alsa.conf:$share/varanny-asound.conf
fi

up=no
for _ in $(seq 1 "$tries"); do
  if (exec 3<>"/dev/tcp/127.0.0.1/$rig_port") 2>/dev/null; then up=yes; break; fi
  sleep 0.2
done
if [ "$up" != yes ]; then
  echo "varanny-modem: the rig control did not answer on 127.0.0.1 port $rig_port; XARA not started" >&2
  exit 1
fi

args=(--call "$VARANNY_CALL" --hf "${XARA_HF_BANDWIDTH:-2300}" --audio "$audio"
  --capture "$dev" --playback "$dev" --radio --ptt "rigctld:127.0.0.1:$rig_port"
  --addr 0.0.0.0 --port "${VARA_PORT:-8300}" --kiss-port off
  --ui-addr 0.0.0.0 --ui-port "${XARA_UI_PORT:-8085}")
if [ -n "$drive" ]; then
  [ "$(hundredths "$drive")" -le 0 ] || args+=(--drive-max-db "$drive_most")
  args+=(--drive-db "$drive")
fi
[ "${XARA_REGISTERED:-}" = no ] || args+=(--registered)
[ ! -d "$keying" ] || args+=(--hf-keying-dir "$keying")

child="" stopping=""
on_signal() {
  stopping=$1
  [ -z "$child" ] || kill -TERM "$child" 2>/dev/null
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

"$xara" "${args[@]}" &
child=$!
# A stop that came while XARA was being started found no $child.
[ -z "$stopping" ] || kill -TERM "$child" 2>/dev/null

# Wait until it has ended (a signal breaking the wait is not its end).
while :; do
  wait "$child"; rc=$?
  kill -0 "$child" 2>/dev/null || break
done

# Receive: T 0 to the rig control, about 2 s at most, whatever comes of it.
python3 -I -c 'import socket, sys, time
end = time.monotonic() + 2
try:
    with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=2) as s:
        s.sendall(b"T 0\n")
        s.settimeout(max(0.1, end - time.monotonic()))
        s.recv(64)
except (OSError, ValueError):
    pass' "$rig_port" 2>/dev/null || true

[ -n "$stopping" ] && exit "$stopping"
exit "$rc"
