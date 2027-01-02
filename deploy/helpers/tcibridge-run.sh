#!/usr/bin/env bash
# tcibridge-run [rx|check]: TCIBridge's launcher (TCIBridge beta), run by
# link705-tci.service as the user link705 when the drop-in
# link705-tci.service.d/tcibridge.conf is in place (the TCI tab's choice
# "TCIBridge"), with the settings of /etc/link705/tci.env in its environment.
#
# tcibridge-run check
#     Whether TCIBridge can run: /usr/local/bin/tci-bridge (it comes with the
#     card's software) and the card's own Hamlib (rigctl and rigctld in
#     /usr/local/lib/link705/hamlib), each an executable file.
#     Says nothing and exits 0 when it can; else one line and exit 1.
#     The unit's first pre-start command, and set-mode's check before TCI is
#     switched on.
#
# tcibridge-run
#     Serve. The ports folder /run/link705-tci/ports is filled
#     (tcibridge-ports) and filled again every TCI_WAIT_SECONDS (2) while
#     the program runs, so a radio plugged in later is on TCIBridge's page at
#     its next load. TCIBridge's settings, /run/link705-tci/tcibridge/config.json,
#     are written at every start from the card's saved radio
#     (/etc/link705/radio.json, set on the Radio tab or, through "tcibridge
#     save", on TCIBridge's own page): radio-config to-tcibridge, with the
#     sound card's name from "arecord -l". With no radio saved they name
#     none. Then the program takes this script's place:
#       tci-bridge --port $TCI_PORT --web-port 58081 --config-dir /run/link705-tci/tcibridge
#     Its page on 58081 is for the card's own use (card-state asks it); port
#     58080 is tci-page's.
#     with PATH = the card's stand-ins (tcibridge-bin: the rigctld filter,
#     arecord, aplay, amixer, avahi-publish-service), the card's Hamlib,
#     /usr/bin, /bin; TCIBRIDGE_SERIAL_DIR = the ports folder;
#     LINK705_REAL_RIGCTLD = the card's rigctld; LINK705_MAX_TX =
#     $TCI_MAX_TX_SECONDS (180); LINK705_TCIB_CONFIG = its config.json.
#     Exit 1 when the program or the card's Hamlib is missing or the settings
#     cannot be written; else the program's own.
#
# tcibridge-run rx
#     Return the radio to receive, once, as the unit does before every start
#     and after every stop: PTT off with the card's rigctl, RTS and DTR held
#     off, for the radio in the running settings, else the saved radio, on its
#     real device (radio-config device). While the port is busy it is
#     tried again every 0.5 s, up to 10 more times. Nothing (exit 0) without
#     the program, the card's Hamlib, settings, a model, a port or a baud
#     rate, and for Hamlib's dummy radio (model 1). The exit is rigctl's own.
#
# TCIBRIDGE_HOME (/usr/local/bin, the folder of tci-bridge), TCIBRIDGE_RUN
# (/run/link705-tci), TCIBRIDGE_SAVED (/etc/link705/radio.json),
# TCIBRIDGE_ARECORD (/usr/bin/arecord), TCIBRIDGE_RX_PAUSE (0.5) and
# LINK705_LIB (/usr/local/lib/link705) override the paths and the pause
# (tests). Exit 2: wrong use.
set -u
lib=${LINK705_LIB:-/usr/local/lib/link705}
home=${TCIBRIDGE_HOME:-/usr/local/bin}
rund=${TCIBRIDGE_RUN:-/run/link705-tci}
saved=${TCIBRIDGE_SAVED:-/etc/link705/radio.json}
arecord=${TCIBRIDGE_ARECORD:-/usr/bin/arecord}
wait_s=${TCI_WAIT_SECONDS:-2}
rx_pause=${TCIBRIDGE_RX_PAUSE:-0.5}
ports="$rund/ports"
cfgdir="$rund/tcibridge"
cfg="$cfgdir/config.json"
bridge="$home/tci-bridge"
hamlib="$lib/hamlib"
rigctl="$hamlib/rigctl"
rigctld="$hamlib/rigctld"
config="$lib/radio-config"
held_off=--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF

# ready: whether the program and the card's Hamlib are there; else a line and 1.
ready() {
  local f
  if ! { [ -f "$bridge" ] && [ -x "$bridge" ]; }; then
    echo "tcibridge-run: TCIBridge's program is missing: run the installer, or choose Link705 on the TCI tab" >&2
    return 1
  fi
  for f in "$rigctl" "$rigctld"; do
    [ -f "$f" ] && [ -x "$f" ] && continue
    echo "tcibridge-run: the card's Hamlib is missing: run the installer" >&2
    return 1
  done
}

rx() {
  local file model baud dev try=1 out r busy
  ready 2>/dev/null || return 0
  if "$config" check "$cfg" --tcibridge >/dev/null 2>&1; then file=$cfg
  elif "$config" check "$saved" >/dev/null 2>&1; then file=$saved
  else return 0; fi
  model=$("$config" get "$file" rig_model 2>/dev/null) || return 0
  baud=$("$config" get "$file" baud_rate 2>/dev/null) || return 0
  dev=$("$config" device "$file" 2>/dev/null) || return 0
  [ -n "$dev" ] && [ "$model" != 1 ] || return 0
  while :; do
    out=$("$rigctl" -m "$model" -r "$dev" -s "$baud" "$held_off" T 0 2>&1); r=$?
    busy=no
    if [ "$r" -ne 0 ]; then
      case "$out" in *[Bb]usy*|*"Resource temporarily unavailable"*) busy=yes ;; esac
    fi
    [ "$busy" = yes ] && [ "$try" -le 10 ] || break
    sleep "$rx_pause"
    try=$((try + 1))
  done
  [ -z "$out" ] || printf '%s\n' "$out"
  if [ "$r" -ne 0 ]; then
    echo "tcibridge-run: the radio could not be returned to receive (exit $r)" >&2
  elif [ "$try" -gt 1 ]; then
    echo "tcibridge-run: the port was busy; returned to receive at try $try" >&2
  fi
  return "$r"
}

case "${1:-} $#" in
  "rx 1") rx; exit $? ;;
  "check 1") ready; exit $? ;;
  " 0") ;;
  *) echo "usage: tcibridge-run [rx|check]" >&2; exit 2 ;;
esac

ready || exit 1

mkdir -p "$cfgdir" || { echo "tcibridge-run: cannot make $cfgdir" >&2; exit 1; }
"$lib/tcibridge-ports" "$ports" || echo "tcibridge-run: the ports folder $ports could not be filled; TCIBridge will find no port" >&2
text=$("$arecord" -l 2>/dev/null | "$config" to-tcibridge "$saved" "$ports") || text=""
[ -n "$text" ] || { echo "tcibridge-run: no settings could be made for TCIBridge" >&2; exit 1; }
# Whatever is in the file's place (a link, a folder) goes first.
rm -rf -- "$cfg" "$cfg.new"
if ! { printf '%s\n' "$text" > "$cfg.new" && mv -f "$cfg.new" "$cfg"; }; then
  echo "tcibridge-run: could not write $cfg" >&2; exit 1
fi

# The ports folder again every few seconds, for as long as the program (which
# keeps this script's process number) lives.
main=$$
( while sleep "$wait_s" && kill -0 "$main" 2>/dev/null; do "$lib/tcibridge-ports" "$ports" 2>/dev/null; done ) </dev/null >/dev/null 2>&1 &

export PATH="$lib/tcibridge-bin:$hamlib:/usr/bin:/bin"
export TCIBRIDGE_SERIAL_DIR="$ports"
export LINK705_REAL_RIGCTLD="$rigctld"
export LINK705_MAX_TX="${TCI_MAX_TX_SECONDS:-180}"
export LINK705_TCIB_CONFIG="$cfg"
exec "$bridge" --port "${TCI_PORT:-40001}" --web-port 58081 --config-dir "$cfgdir"
