#!/usr/bin/env bash
# Checks of the bridge's service unit and its Makefile targets. The bridge
# needs no radio settings; for a card whose settings name a radio, the
# unit's start and stop must make exactly the benchprobe and amixer calls the
# unit made before 2026-12-01 (run step by step below), so that the radio's
# return to receive cannot go missing.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
unit="$here/../deploy/qft8-bridge.service"
makefile="$here/../Makefile"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
has() { grep -qxF -- "$1" "$unit" || fail "unit is missing the line: $1"; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
LIB=/usr/local/lib/link705
has "ExecStartPre=$LIB/bridge-precheck"
pre=$(grep -n 'bridge-precheck' "$unit" | head -1 | cut -d: -f1); start=$(grep -n '^ExecStart=' "$unit" | cut -d: -f1)
[[ "$pre" -lt "$start" ]] || fail "the precheck must come before ExecStart"
first_pre=$(grep -n '^ExecStartPre=' "$unit" | head -1)
[[ "${first_pre#*:}" == "ExecStartPre=$LIB/bridge-precheck" ]] || fail "the precheck is not the first ExecStartPre: ${first_pre#*:}"
ok "the precheck runs first and can stop the start"
grep '^ExecStartPre=' "$unit" | grep -v -x -F "ExecStartPre=$LIB/bridge-precheck" | grep -q -v '^ExecStartPre=-' &&
  fail "an ExecStartPre other than the precheck can stop the start: $(grep '^ExecStartPre=' "$unit" | grep -v -F bridge-precheck | grep -v '^ExecStartPre=-')"
grep '^ExecStopPost=' "$unit" | grep -q -v '^ExecStopPost=-' && fail "an ExecStopPost is not allowed to fail"
ok "every other step before the start, and after the stop, may fail without stopping anything"
has "Restart=always"; has "RestartSec=2"
ok "the bridge is restarted after any exit, two seconds later"
t=$(sed -n 's/^TimeoutStopSec=//p' "$unit")
case "$t" in ''|*[!0-9]*) fail "the unit sets no TimeoutStopSec in seconds" ;; esac
[[ "$t" -gt 15 ]] || fail "TimeoutStopSec=$t is not above the launcher's 10 + 5 seconds"
ok "systemd's own KILL comes after the launcher's 10 + 5 seconds (TimeoutStopSec=$t)"
has "EnvironmentFile=-/etc/link705/bridge-password.env"
first=$(grep -n '^EnvironmentFile=' "$unit" | head -1)
second=$(grep -n '^EnvironmentFile=' "$unit" | sed -n 2p)
[[ "${first#*:}" == "EnvironmentFile=/etc/link705/qft8-bridge.env" ]] || fail "the first EnvironmentFile= is not the bridge's settings: ${first#*:}"
[[ "${second#*:}" == "EnvironmentFile=-/etc/link705/bridge-password.env" ]] || fail "the password file is not the second EnvironmentFile=: ${second#*:}"
[[ "${second%%:*}" -eq $(( ${first%%:*} + 1 )) ]] || fail "the password file's line does not follow the settings file's line"
[[ "$(grep -c '^EnvironmentFile=' "$unit")" -eq 2 ]] || fail "the unit has other EnvironmentFile= lines"
ok "a password of one's own is read from bridge-password.env, if it is there, right after the settings"
has "RuntimeDirectory=qft8-bridge"
has "After=link705-tailscaled.service"
grep -E '^(Wants|Requires|BindsTo|PartOf|Requisite)=.*link705-tailscaled' "$unit" && fail "the unit pulls link705-tailscaled in: ordering only is allowed"
ok "the unit has a runtime directory (the bind file) and starts after link705-tailscaled, with no Wants/Requires on it"
has "Conflicts=link705d.service link705-tci.service link705-varanny.service link705-hamlib.service"
ok "the bridge and link705d conflict"
if grep -E '^Exec' "$unit" | grep -q -E 'RX;|Device|Speaker|Mic'; then fail "the unit names the radio itself"; fi
ok "the unit names nothing of the radio itself"

# --- What a start and a stop send, run step by step ---
# The unit's Exec lines are run in their order, as systemd runs them for a
# start followed by a stop, with the settings file's keys in the environment
# (as EnvironmentFile= gives them). The scripts in /usr/local/lib/link705 are
# run from deploy/; benchprobe and amixer are fakes at their real paths under
# $tmp that log the path and each argument. The precheck has its own test;
# qFT8 itself is not run.
# The lines of the unit before 2026-12-01, the calls a card whose settings
# name every key must still make, in this order.
OLD_RX='/usr/local/bin/benchprobe cat -port ${QFT8_CAT_DEVICE} -baud ${QFT8_CAT_BAUD} -cmd ${QFT8_RX_COMMAND}'
OLD_SPEAKER='/usr/bin/amixer -c ${QFT8_SOUND_CARD} -q sset ${QFT8_LEVEL_CONTROL} ${QFT8_SPEAKER_LEVEL}'
OLD_CAPTURE='/usr/bin/amixer -c ${QFT8_SOUND_CARD} -q sset ${QFT8_CAPTURE_CONTROL} capture ${QFT8_CAPTURE_LEVEL}'
radio="$here/../deploy/qft8-bridge-radio.sh"
grep -q -x -F 'benchprobe=${QFT8_BENCHPROBE:-/usr/local/bin/benchprobe}' "$radio" || fail "bridge-radio does not run /usr/local/bin/benchprobe"
grep -q -x -F 'amixer=${QFT8_AMIXER:-/usr/bin/amixer}' "$radio" || fail "bridge-radio does not run /usr/bin/amixer"
mkdir -p "$tmp/usr/local/bin" "$tmp/usr/bin" "$tmp/empty-root"
for f in usr/local/bin/benchprobe usr/bin/amixer; do
  printf '#!/bin/sh\n{ printf "%%s" "/%s"; for a in "$@"; do printf "|%%s" "$a"; done; echo; } >> "%s/calls"\n' "$f" "$tmp" > "$tmp/$f"
  chmod 0755 "$tmp/$f"
done
# value <file> <KEY>: the last value of a key, as systemd reads it.
value() { sed -n "s/^$2=//p" "$1" | tail -n 1; }
# expand <file> <line>: an old line with each ${KEY} replaced by its value, one
# argument each, as systemd does; the arguments joined by |.
expand() {
  local w out=''
  for w in $2; do
    if [[ "$w" =~ ^\$\{([A-Z0-9_]+)\}$ ]]; then w=$(value "$1" "${BASH_REMATCH[1]}"); fi
    out="$out${out:+|}$w"
  done
  printf '%s\n' "$out"
}
# simulate <settings file>: the calls in $tmp/calls, each step's stderr in $tmp/err.
simulate() {
  local line cmd args envs=()
  : > "$tmp/calls"; : > "$tmp/err"
  while IFS= read -r line; do
    [[ "$line" =~ ^[A-Z][A-Z0-9_]*= ]] && envs+=("$line")
  done < "$1"
  while IFS= read -r line; do
    line=${line#*=}; line=${line#-}
    read -r cmd args <<< "$line"
    case "$cmd" in
      "$LIB/bridge-precheck") continue ;;
      "$LIB/qft8-bridge-run") echo START >> "$tmp/calls"; continue ;;
      "$LIB/bridge-radio") cmd="$here/../deploy/qft8-bridge-radio.sh" ;;
      "$LIB/bridge-levels") cmd="$here/../deploy/qft8-bridge-levels.sh" ;;
      *) fail "the unit runs something this test does not know: $line" ;;
    esac
    # shellcheck disable=SC2086
    env -i PATH="$PATH" "${envs[@]}" QFT8_BENCHPROBE="$tmp/usr/local/bin/benchprobe" QFT8_AMIXER="$tmp/usr/bin/amixer" \
      LINK705_ROOT="$tmp/empty-root" bash "$cmd" $args 2>> "$tmp/err" || fail "$(basename "$1"): $line: exit $?"
  done < <(grep -E '^Exec(StartPre|Start|StopPost)=' "$unit")
}
DEV=/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_709d-if00-port0
# A card's settings as on the owner's two cards (all keys filled).
printf '%s\n' 'QFT8_TX_VOLUME=10' 'QFT8_BRIDGE_NAME=TX-500MP' "QFT8_CAT_DEVICE=$DEV" 'QFT8_SPEAKER_LEVEL=85%' \
  'QFT8_CAPTURE_LEVEL=100%' 'QFT8_CAT_BAUD=9600' 'QFT8_RX_COMMAND=RX;' 'QFT8_SOUND_CARD=Device' \
  'QFT8_LEVEL_CONTROL=Speaker' 'QFT8_CAPTURE_CONTROL=Mic' > "$tmp/filled.env"
simulate "$tmp/filled.env"
want="$(expand "$tmp/filled.env" "$OLD_RX")
$(expand "$tmp/filled.env" "$OLD_SPEAKER")
$(expand "$tmp/filled.env" "$OLD_CAPTURE")
START
$(expand "$tmp/filled.env" "$OLD_RX")"
[[ "$(cat "$tmp/calls")" == "$want" ]] || fail "filled settings: the calls were
$(cat "$tmp/calls")
not
$want"
[[ -s "$tmp/err" ]] && fail "filled settings: a step said something: $(cat "$tmp/err")"
ok "with every key filled: RX; before the start, the transmit then the receive level, RX; after the stop: today's calls, arguments and order"

simulate "$here/../deploy/qft8-bridge.env.example"
[[ "$(cat "$tmp/calls")" == START ]] || fail "the shipped settings: calls were $(tr '\n' ' ' < "$tmp/calls")"
[[ -s "$tmp/err" ]] && fail "the shipped settings: a step logged: $(cat "$tmp/err")"
ok "with the shipped settings (no radio keys): nothing is sent to any port, no amixer line runs, nothing is logged"

# Some keys empty: only the lines that have all theirs run.
sed 's/^QFT8_SOUND_CARD=.*/QFT8_SOUND_CARD=/' "$tmp/filled.env" > "$tmp/nocard.env"
simulate "$tmp/nocard.env"
[[ "$(cat "$tmp/calls")" == "$(expand "$tmp/filled.env" "$OLD_RX")
START
$(expand "$tmp/filled.env" "$OLD_RX")" ]] || fail "no sound card: calls were $(cat "$tmp/calls")"
[[ -s "$tmp/err" ]] && fail "no sound card: a step logged: $(cat "$tmp/err")"
sed 's/^QFT8_LEVEL_CONTROL=.*/QFT8_LEVEL_CONTROL=/' "$tmp/filled.env" > "$tmp/nolevel.env"
simulate "$tmp/nolevel.env"
[[ "$(sed -n 2p "$tmp/calls")" == "$(expand "$tmp/filled.env" "$OLD_CAPTURE")" && "$(wc -l < "$tmp/calls" | tr -d ' ')" == 4 ]] ||
  fail "no level control: calls were $(cat "$tmp/calls")"
grep -v '^QFT8_CAPTURE_CONTROL=' "$tmp/filled.env" > "$tmp/nocapture.env"
simulate "$tmp/nocapture.env"
[[ "$(sed -n 2p "$tmp/calls")" == "$(expand "$tmp/filled.env" "$OLD_SPEAKER")" && "$(wc -l < "$tmp/calls" | tr -d ' ')" == 4 ]] ||
  fail "no capture control: calls were $(cat "$tmp/calls")"
[[ -s "$tmp/err" ]] && fail "a control empty: a step logged: $(cat "$tmp/err")"
sed 's/^QFT8_RX_COMMAND=.*/QFT8_RX_COMMAND=/' "$tmp/filled.env" > "$tmp/norx.env"
simulate "$tmp/norx.env"
grep -q benchprobe "$tmp/calls" && fail "no RX command, a port: something was sent: $(cat "$tmp/calls")"
[[ "$(grep -c amixer "$tmp/calls")" == 2 ]] || fail "no RX command: the levels were not set: $(cat "$tmp/calls")"
ok "an empty sound card or control leaves out that amixer line only; an empty RX command sends nothing, even with a port; nothing is logged for either"

# The new step: the receive level of any USB sound device that is at zero.
LEVELS="ExecStartPre=-$LIB/bridge-levels"
has "$LEVELS"
levels=$(grep -n -x -F -- "$LEVELS" "$unit" | cut -d: -f1)
for l in transmit-level receive-level; do
  n=$(grep -n -x -F -- "ExecStartPre=-$LIB/bridge-radio $l" "$unit" | cut -d: -f1)
  [[ -n "$n" && "$n" -lt "$levels" ]] || fail "bridge-levels does not come after bridge-radio $l"
done
[[ "$levels" -lt "$start" ]] || fail "bridge-levels does not come before ExecStart"
ok "bridge-levels runs before every start, after the two amixer lines, and cannot stop the start"

env="$here/../deploy/qft8-bridge.env.example"
for k in QFT8_CAT_DEVICE QFT8_CAT_BAUD QFT8_RX_COMMAND QFT8_SOUND_CARD QFT8_LEVEL_CONTROL QFT8_CAPTURE_CONTROL \
  QFT8_SPEAKER_LEVEL QFT8_CAPTURE_LEVEL; do
  [[ "$(grep -c "^$k=" "$env")" == 1 ]] || fail "the example settings do not have one $k line"
  grep -qxF -- "$k=" "$env" || fail "the example settings fill in $k: $(grep "^$k=" "$env")"
done
grep -qxF 'QFT8_BRIDGE_NAME=' "$env" || fail "the example settings' bridge name is not empty (the card's own)"
grep -qxF 'QFT8_TX_VOLUME=100' "$env" || fail "the example settings' QFT8_TX_VOLUME is not 100"
grep -q -E 'RX;|TX-500|Device|Speaker|=Mic' <(grep -E '^[A-Z]' "$env") && fail "the example settings name a radio"
ok "the example settings name no radio: the eight radio keys empty, the bridge's name empty (the card's own), QFT8_TX_VOLUME=100"
# set-mode runs the precheck before anything else (scripts/set-mode_test.sh).
grep -A2 '^use-bridge:' "$makefile" | grep -q 'sudo /usr/local/lib/link705/set-mode bridge$' || fail "make use-bridge does not go through set-mode, which runs the precheck"
grep -q 'bridge-precheck' "$here/../deploy/helpers/set-mode.sh" || fail "set-mode does not run the precheck"
ok "make use-bridge runs the precheck, through set-mode"
grep -E '^ExecSt[a-z]+Pr?e?=' "$unit" | grep -q -E 'MD[0-9]' && fail "the unit must never send a mode command"
ok "the unit sends no mode command"
fetch="$here/../deploy/link705-qft8-fetch.service"
grep -q '^\[Install\]' "$fetch" && fail "the qFT8 download unit has an [Install] section: it would be enabled at boot"
grep -q 'network-online' "$fetch" && fail "the qFT8 download unit waits for network-online.target"
grep -qxF 'ExecStart=/usr/local/lib/link705/qft8-fetch run' "$fetch" || fail "the qFT8 download unit does not run qft8-fetch run"
grep -q -i 'button' "$fetch" || fail "the qFT8 download unit's comments do not say it is started by the button"
ok "the qFT8 download unit is started by the button only: no [Install], no wait for network-online.target"
grep -A3 '^bridge-password:' "$makefile" | grep -q 'sudo /usr/local/lib/link705/bridge-password show$' || fail "make bridge-password does not run bridge-password show"
grep -A3 '^bridge-password:' "$makefile" | grep -q 'cat /var/lib/qft8' && fail "make bridge-password prints qFT8's own file"
ok "make bridge-password prints the password in force, through bridge-password show"
grep -q -x 'Description=qFT8 bridge: the radios plugged into the card, for qFT8 on the clients' "$unit" ||
  fail "the unit's description: $(grep '^Description=' "$unit")"
ok "the unit's description (in the card's log, and as a failed bridge's reason) speaks of the clients, not the phone"
grep -q -i 'phone' "$unit" && fail "the unit's comments speak of the phone: $(grep -n -i phone "$unit")"
grep -q -i 'phone' "$here/../deploy/helpers/factory-reset.sh" && fail "factory-reset's comments speak of the phone: $(grep -n -i phone "$here/../deploy/helpers/factory-reset.sh")"
ok "the unit's and the factory reset's comments speak of the client, not the phone"
# The launcher ends with 143, 130 or 129 after TERM, INT or HUP once qFT8 has
# gone: a clean stop. The unit counts every one of those as success, or each
# stop would leave the bridge "failed". The numbers are taken from the
# launcher itself, so the two cannot drift apart.
launcher="$here/../deploy/qft8-bridge-run.sh"
codes=$(grep -E '^[[:space:]]*(TERM|INT|HUP)\) exit [0-9]+' "$launcher" | grep -oE '[0-9]+')
[[ "$(echo "$codes" | wc -w | tr -d ' ')" -eq 3 ]] || fail "the launcher's exits after TERM, INT and HUP were not found: $codes"
success=$(grep '^SuccessExitStatus=' "$unit")
[[ -n "$success" ]] || fail "the unit names no SuccessExitStatus: every stop would leave the bridge failed"
for c in $codes; do
  [[ " ${success#SuccessExitStatus=} " == *" $c "* ]] || fail "the unit's $success does not name $c, the launcher's exit after a signal"
done
has "Restart=always"
ok "the unit counts the launcher's exits after TERM, INT and HUP ($(echo $codes)) as a clean stop, and still restarts after any exit"
