#!/usr/bin/env bash
# tcibridge-run [rx|check]: TCIBridge's launcher (TCIBridge beta), run by
# link705-tci.service as the user link705 when the drop-in
# link705-tci.service.d/tcibridge.conf is in place (the TCI tab's choice
# "TCIBridge"), with the settings of /etc/link705/tci.env in its environment.
#
# tcibridge-run check
#     Whether the program is on the card: tci-bridge, rigctl and rigctld of
#     the build under /opt/link705-tcibridge/current, each an executable
#     file. Says nothing and exits 0 when it is; else one line and exit 1.
#     The unit's first pre-start command, and set-mode's check before TCI is
#     switched on.
#
# tcibridge-run
#     Serve. The ports folder /run/link705-tci/ports is filled
#     (tcibridge-ports) and filled again every TCI_WAIT_SECONDS (2) while
#     the program runs, so a radio plugged in later is on TCIBridge's page at
#     its next load. TCIBridge's settings, /run/link705-tci/tcibridge/config.json,
#     are kept when they are there and acceptable (a restart); else they are
#     the saved ones (/etc/link705/tcibridge.json, kept by "tcibridge save"),
#     else those of a first start: the radio the card found, when it is one
#     Hamlib can be told (tcibridge-config seed), with its name from the
#     build's "rigctl -l" and its sound device from "arecord -l". Then the
#     program takes this script's place:
#       tci-bridge --port $TCI_PORT --web-port 58080 --config-dir /run/link705-tci/tcibridge
#     with PATH = the card's stand-ins (tcibridge-bin: the rigctld filter,
#     arecord, aplay, amixer, avahi-publish-service), the build's Hamlib,
#     /usr/bin, /bin; TCIBRIDGE_SERIAL_DIR = the ports folder;
#     LINK705_REAL_RIGCTLD = the build's rigctld; LINK705_MAX_TX =
#     $TCI_MAX_TX_SECONDS (180); LINK705_TCIB_CONFIG = its config.json.
#     Exit 1 when the program is not installed or the settings cannot be
#     written; else the program's own.
#
# tcibridge-run rx
#     Return the radio to receive, once, as the unit does before every start
#     and after every stop: PTT off with the build's rigctl, RTS and DTR held
#     off, for the radio in the running settings, else the saved ones, on its
#     real device (tcibridge-config device). While the port is busy it is
#     tried again every 0.5 s, up to 10 more times. Nothing (exit 0) without
#     the program, settings, a model, a port or a baud rate, and for Hamlib's
#     dummy radio (model 1). The exit is rigctl's own.
#
# TCIBRIDGE_HOME (/opt/link705-tcibridge/current), TCIBRIDGE_RUN
# (/run/link705-tci), TCIBRIDGE_SAVED (/etc/link705/tcibridge.json),
# TCIBRIDGE_ARECORD (/usr/bin/arecord), TCIBRIDGE_RX_PAUSE (0.5) and
# LINK705_LIB (/usr/local/lib/link705) override the paths and the pause
# (tests). Exit 2: wrong use.
set -u
lib=${LINK705_LIB:-/usr/local/lib/link705}
home=${TCIBRIDGE_HOME:-/opt/link705-tcibridge/current}
rund=${TCIBRIDGE_RUN:-/run/link705-tci}
saved=${TCIBRIDGE_SAVED:-/etc/link705/tcibridge.json}
arecord=${TCIBRIDGE_ARECORD:-/usr/bin/arecord}
wait_s=${TCI_WAIT_SECONDS:-2}
rx_pause=${TCIBRIDGE_RX_PAUSE:-0.5}
ports="$rund/ports"
cfgdir="$rund/tcibridge"
cfg="$cfgdir/config.json"
bridge="$home/tci-bridge"
rigctl="$home/hamlib/bin/rigctl"
rigctld="$home/hamlib/bin/rigctld"
config="$lib/tcibridge-config"
held_off=--set-conf=rts_state=OFF,dtr_state=OFF

installed() {
  local f
  for f in "$bridge" "$rigctl" "$rigctld"; do
    [ -f "$f" ] && [ -x "$f" ] || return 1
  done
}
not_installed() {
  echo "tcibridge-run: TCIBridge is not installed: install it on the TCI tab, or choose Link705 there" >&2
}

rx() {
  local file="" f model baud dev try=1 out r busy
  installed || return 0
  for f in "$cfg" "$saved"; do
    if "$config" check "$f" >/dev/null 2>&1; then file=$f; break; fi
  done
  [ -n "$file" ] || return 0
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
  "check 1") installed && exit 0; not_installed; exit 1 ;;
  " 0") ;;
  *) echo "usage: tcibridge-run [rx|check]" >&2; exit 2 ;;
esac

installed || { not_installed; exit 1; }

# first_settings: the settings of a first start, from the radio the card found.
first_settings() {
  local model="" name="" audio="" card=""
  case "${CAT_DRIVER:-}" in
    lab599) [ "${TCI_RADIO:-}" = tx500mp ] && model=2060 ;;
    hamlib) model=${HAMLIB_MODEL:-} ;;
  esac
  case "$model" in ''|*[!0-9]*) model="" ;; esac
  if [ -n "$model" ]; then
    # The name as TCIBridge's own list shows it: maker and model of Hamlib's list.
    name=$("$rigctl" -l 2>/dev/null |
      sed -n -E "s/^[[:space:]]*${model}[[:space:]]+([^[:space:]]+)[[:space:]]+(.*[^[:space:]])[[:space:]]+[0-9]{8}.*/\1 \2/p" | head -n 1)
    # The sound device as TCIBridge names it: "<name> (plughw:<card>,<device>)".
    card=$(printf '%s\n' "${TCI_AUDIO_DEVICE:-}" | sed -n -E 's/^(plug)?hw:(CARD=)?([A-Za-z0-9_]+).*/\3/p')
    if [ -n "$card" ]; then
      audio=$("$arecord" -l 2>/dev/null |
        sed -n -E "s/^card[[:space:]]+[0-9]+:[[:space:]]*${card}[[:space:]]+\[([^]]+)\],[[:space:]]*device[[:space:]]+([0-9]+):.*/\1 (plughw:${card},\2)/p" | head -n 1)
    fi
  fi
  "$config" seed "$ports" "$name" "$audio"
}

mkdir -p "$cfgdir" || { echo "tcibridge-run: cannot make $cfgdir" >&2; exit 1; }
"$lib/tcibridge-ports" "$ports" || echo "tcibridge-run: the ports folder $ports could not be filled; TCIBridge's page will list no port" >&2
if ! "$config" check "$cfg" >/dev/null 2>&1; then
  text=$("$config" check "$saved" 2>/dev/null) || text=$(first_settings) || text=""
  [ -n "$text" ] || { echo "tcibridge-run: no settings could be made for TCIBridge" >&2; exit 1; }
  # Whatever is in the file's place (a link, a folder) goes first.
  rm -rf -- "$cfg" "$cfg.new"
  if ! { printf '%s\n' "$text" > "$cfg.new" && mv -f "$cfg.new" "$cfg"; }; then
    echo "tcibridge-run: could not write $cfg" >&2; exit 1
  fi
fi

# The ports folder again every few seconds, for as long as the program (which
# keeps this script's process number) lives.
main=$$
( while sleep "$wait_s" && kill -0 "$main" 2>/dev/null; do "$lib/tcibridge-ports" "$ports" 2>/dev/null; done ) </dev/null >/dev/null 2>&1 &

export PATH="$lib/tcibridge-bin:$home/hamlib/bin:/usr/bin:/bin"
export TCIBRIDGE_SERIAL_DIR="$ports"
export LINK705_REAL_RIGCTLD="$rigctld"
export LINK705_MAX_TX="${TCI_MAX_TX_SECONDS:-180}"
export LINK705_TCIB_CONFIG="$cfg"
exec "$bridge" --port "${TCI_PORT:-40001}" --web-port 58080 --config-dir "$cfgdir"
