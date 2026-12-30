#!/usr/bin/env bash
# Tests for deploy/helpers/varanny-run.sh: Varanny's launcher waits for a
# callsign and a radio (saying which in the waiting file), writes Varanny's
# settings, runs Varanny with the radio in its environment, stops it when the
# radio's port goes, and returns the radio to receive through tci-run rx.
# Varanny runs in a process group of its own: when the port goes or the
# launcher is stopped, what Varanny started (the modem and the rig control,
# which Varanny 0.3.5 leaves behind on TERM) ends with it.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'kill $(jobs -p) $(cat "$tmp/child-pids" 2>/dev/null) 2>/dev/null; kill -KILL $(cat "$tmp/child-pids" 2>/dev/null) 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
log() { tr '\n' '|' < "$tmp/log"; }

mkdir -p "$tmp/bin" "$tmp/lib" "$tmp/py" "$tmp/run" "$tmp/sbin"
run="$tmp/run"
: > "$tmp/port"

# setsid: util-linux's on a Linux system; elsewhere (macOS has none) a
# stand-in that does what it does: a new session and process group, after a
# fork when the caller leads a group already (the parent then ends at once).
if ! command -v setsid >/dev/null; then
  cat > "$tmp/sbin/setsid" <<'EOF2'
#!/usr/bin/env python3
import os, sys
if os.getpgrp() == os.getpid() and os.fork() > 0:
    os._exit(0)
os.setsid()
os.execvp(sys.argv[1], sys.argv[1:])
EOF2
  chmod 0755 "$tmp/sbin/setsid"
fi

# radio-config, called as radio-config env FILE --radios DIR: counts its calls
# in keep-n, says exit 3 (no radio) while keep-never exists, exit 1 while
# keep-fail exists, else prints keep-out.
cat > "$tmp/lib/radio-config" <<EOF
#!/usr/bin/env bash
n=\$(( \$(cat "$tmp/keep-n" 2>/dev/null || echo 0) + 1 )); echo \$n > "$tmp/keep-n"
[ \$n -ne 1 ] || echo "\$*" > "$tmp/keep-args"
[ -e "$tmp/keep-fail" ] && { echo "radio-config: it broke" >&2; exit 1; }
[ -e "$tmp/keep-never" ] && { echo "no radio set" >&2; exit 3; }
cat "$tmp/keep-out"
EOF
# Varanny: logs its arguments and part of its environment, and a TERM; ends
# by itself with 7 when $tmp/varanny-ends exists. Its pid and process group
# go to $tmp/groups. When $tmp/varanny-child exists it starts a child, as
# Varanny starts the rig control, and leaves it behind on TERM, as Varanny
# 0.3.5 does; the child ignores TERM when that file holds "ignore". The
# child's pid goes to $tmp/child-pids.
cat > "$tmp/bin/varanny" <<EOF
#!/usr/bin/env bash
uname -n > "$tmp/host-name"
echo "varanny \$* CAT_DRIVER=\${CAT_DRIVER:-} CAT_PTT=\${CAT_PTT:-} VARANNY_CALL=\${VARANNY_CALL:-} VARA_PORT=\${VARA_PORT:-}" >> "$tmp/log"
echo "\$\$ \$(python3 -c 'import os; print(os.getpgrp())')" >> "$tmp/groups"
# The radio's status file, as the rig control keeps it: noted here is its path
# and whether one was there already; written now and once more on TERM.
status=\${TCI_RIG_STATUS:-}
[ -e "\$status" ] && was=there || was=none
echo "\$status \$was" >> "$tmp/rig-status-seen"
[ -z "\$status" ] || echo connected > "\$status"
if [ -e "$tmp/varanny-child" ]; then
  if [ "\$(cat "$tmp/varanny-child")" = ignore ]; then
    bash -c 'trap "" TERM; while :; do sleep 0.1; done' &
  else
    bash -c 'while :; do sleep 0.1; done' &
  fi
  echo \$! >> "$tmp/child-pids"
fi
trap 'echo "varanny TERM" >> "$tmp/log"; [ -z "\$status" ] || echo connected > "\$status"; exit 0' TERM
[ -e "$tmp/varanny-ends" ] && { sleep 0.3; exit 7; }
while :; do sleep 0.1; done
EOF
printf '#!/bin/sh\necho link705\n' > "$tmp/lib/bridge-name-default"
cp "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"
cat > "$tmp/lib/tci-run" <<EOF
#!/bin/sh
echo "tci-run \$* TCI_SERVING=\$TCI_SERVING" >> "$tmp/log"
EOF
chmod 0755 "$tmp/lib/radio-config" "$tmp/bin/varanny" "$tmp/lib/bridge-name-default" "$tmp/lib/tci-run"

printf 'TCI_RADIO=tx500mp@x\nCAT_DRIVER=lab599\nCAT_DEVICE=%s\nCAT_BAUD=9600\nHAMLIB_MODEL=2060\nTCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0\nTCI_AUDIO_CHANNEL=left\nCAT_PTT=RIG\n' "$tmp/port" > "$tmp/keep-out"
settings() { printf 'VARANNY_CALL=%s\nVARANNY_PORT=%s\nVARA_PORT=%s\nVARANNY_RIG_PORT=%s\nXARA_HF_BANDWIDTH=2300\nXARA_DRIVE_DB=\nXARA_REGISTERED=\n' \
  "$1" "${2:-8273}" "${3:-8300}" "${4:-4532}" > "$tmp/varanny.env"; }
printf 'QFT8_TX_VOLUME=70\nQFT8_BRIDGE_NAME=tx500mp\n' > "$tmp/bridge.env"

start() {
  rm -f "$tmp/keep-n" "$tmp/keep-args" "$run"/*
  [ -z "${STALE:-}" ] || echo "$STALE" > "$run/rig-status"
  env -i PATH="$tmp/sbin:$PATH" VARANNY_WAIT_SECONDS=0.2 VARANNY_STOP_SECONDS="${STOP_S:-15}" VARANNY_BIN="$tmp/bin/varanny" VARANNY_RUN_DIR="$run" \
    VARANNY_ENV_FILE="$tmp/varanny.env" VARANNY_BRIDGE_ENV="$tmp/bridge.env" LINK705_LIB="$tmp/lib" \
    LINK705_RADIO_FILE="$tmp/radio.json" TCI_RADIOS="$tmp/radios" ${LEFT:-} \
    bash "$repo/deploy/helpers/varanny-run.sh" "$@" >"$tmp/out" 2>"$tmp/err" & sp=$!
}
until_log() { for _ in $(seq 1 50); do grep -q "$1" "$tmp/log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
until_err() { for _ in $(seq 1 50); do grep -q "$1" "$tmp/err" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
until_keeps() { for _ in $(seq 1 50); do [ "$(cat "$tmp/keep-n" 2>/dev/null || echo 0)" -ge "$1" ] && return 0; sleep 0.1; done; return 1; }
finish() {
  for _ in $(seq 1 60); do kill -0 "$sp" 2>/dev/null || { wait "$sp"; return; }; sleep 0.1; done
  pkill -KILL -P "$sp" 2>/dev/null; kill -KILL "$sp" 2>/dev/null; pkill -f "$tmp/bin" 2>/dev/null
  wait "$sp" 2>/dev/null; return 99
}
stop() { kill -TERM "$sp"; finish; }

# What an old tci.env leaves in the unit's environment: never a radio.
left="CAT_DRIVER=hamlib CAT_DEVICE=$tmp/port CAT_BAUD=115200 HAMLIB_MODEL=2057 CAT_PTT=RTS TCI_PIN=qmx@/dev/x"

# --- waiting for a callsign, then a radio

: > "$tmp/log"; settings ""
start
until_keeps 3 || fail "no callsign: radio-config was not asked three times: $(cat "$tmp/err")"
[ "$(cat "$run/waiting" 2>/dev/null)" = callsign ] || fail "no callsign: waiting holds $(cat "$run/waiting" 2>&1)"
[ "$(grep -c 'no callsign' "$tmp/err")" -eq 1 ] || fail "no callsign: not said once: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "no callsign: started $(log)"
cmp -s "$run/serving" "$tmp/keep-out" || fail "no callsign, a radio: serving is not radio-config's lines: $(cat "$run/serving" 2>&1)"
settings AC8L
until_log '^varanny' || fail "callsign saved: Varanny not started: $(cat "$tmp/err")"
[ -e "$run/waiting" ] && fail "callsign saved: waiting still holds $(cat "$run/waiting")"
stop
ok "no callsign: waiting holds callsign, said once, Varanny not started, serving holds the radio found; a callsign saved is seen without a restart"

: > "$tmp/log"; settings AC8L; : > "$tmp/keep-never"
LEFT=$left start
until_keeps 3 || fail "no radio: radio-config was not asked three times"
# no_radio_on_record WHAT: serving names no radio: the eleven radio keys, each empty, and nothing else.
no_radio_on_record() {
  printf '%s=\n' TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL TCI_AUDIO_DEVICE \
    TCI_AUDIO_CHANNEL TCI_DEVICE_NAME CAT_PTT | cmp - "$run/serving" || fail "$1: serving: $(cat "$run/serving" 2>&1)"
}
no_radio_on_record "no radio"
[ "$(cat "$run/waiting" 2>/dev/null)" = radio ] || fail "no radio: waiting holds $(cat "$run/waiting" 2>&1)"
[ "$(grep -c 'no radio' "$tmp/err")" -eq 1 ] || fail "no radio: not said once: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "no radio: started $(log)"
[ "$(cat "$tmp/keep-args")" = "env $tmp/radio.json --radios $tmp/radios" ] || fail "radio-config called as: $(cat "$tmp/keep-args")"
rm -f "$tmp/keep-never"
until_log '^varanny' || fail "radio found: Varanny not started: $(cat "$tmp/err")"
stop
ok "no radio: waiting holds radio, said once, serving names no radio, radio keys left in the environment are not used; radio-config is asked as tci-run asks it; a radio saved starts Varanny"

: > "$tmp/log"; : > "$tmp/keep-fail"
start; finish; rc=$?; rm -f "$tmp/keep-fail"
[ "$rc" -eq 1 ] || fail "radio-config fails: exit $rc"
grep -q 'radio-config: it broke' "$tmp/err" || fail "radio-config fails: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "radio-config fails: started $(log)"
ok "a failing radio-config is exit 1, its message said, nothing started"

: > "$tmp/log"; settings ""; : > "$tmp/keep-never"
start
until_keeps 2 || fail "neither: radio-config was not asked"
[ "$(cat "$run/waiting" 2>/dev/null)" = callsign ] || fail "neither: waiting holds $(cat "$run/waiting" 2>&1)"
stop; rm -f "$tmp/keep-never"
ok "neither callsign nor radio: waiting holds callsign (checked first)"

# The record of no radio is tci-run's: the two launchers, each with no radio
# saved, write the same serving file, byte for byte.
: > "$tmp/log"; settings AC8L; : > "$tmp/keep-never"
start
until_err 'no radio' || fail "same record: varanny-run did not wait: $(cat "$tmp/err")"
stop
rm -rf "$tmp/tci-run-dir"
env -i PATH="$PATH" LINK705_LIB="$tmp/lib" TCI_SERVING="$tmp/tci-run-dir/serving" TCI_WAIT_SECONDS=0.2 \
  LINK705_RADIO_FILE="$tmp/radio.json" TCI_RADIOS="$tmp/radios" \
  bash "$repo/deploy/helpers/tci-run.sh" >"$tmp/tci-out" 2>"$tmp/tci-err" & tp=$!
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/tci-err" 2>/dev/null && break; sleep 0.1; done
kill -TERM "$tp"; wait "$tp" 2>/dev/null
grep -q 'waiting for one' "$tmp/tci-err" || fail "same record: tci-run did not wait: $(cat "$tmp/tci-err")"
cmp "$tmp/tci-run-dir/serving" "$run/serving" >/dev/null 2>&1 ||
  fail "same record: tci-run wrote $(od -c "$tmp/tci-run-dir/serving" | tr -s ' ') but varanny-run $(od -c "$run/serving" | tr -s ' ')"
rm -f "$tmp/keep-never"
ok "no radio: varanny-run's serving is tci-run's record of no radio, byte for byte"

# --- what it writes and how Varanny is run

: > "$tmp/log"; settings AC8L
LEFT=$left start
until_log '^varanny' || fail "start: no Varanny: $(cat "$tmp/err")"
python3 -m json.tool "$run/varanny.json" >/dev/null 2>&1 || fail "varanny.json does not parse: $(cat "$run/varanny.json")"
python3 - "$run/varanny.json" "$tmp/lib" "$run" <<'EOF' || fail "varanny.json: $(cat "$run/varanny.json")"
import json, sys
j = json.load(open(sys.argv[1])); lib, run = sys.argv[2], sys.argv[3]
m = j["Modems"]
assert j["Port"] == 8273 and j["Delay"] == 0 and len(m) == 1, j
m = m[0]
assert m["Name"] == "tx500mp HF" and m["Type"] == "hf", m
assert m["Cmd"] == lib + "/varanny-modem" and m["Args"] == "hf", m
assert m["DefaultConfig"] == run + "/modem.ini", m
c = m["CatCtrl"]
assert c == {"Port": 4532, "Dialect": "hamlib", "Cmd": lib + "/varanny-cat", "Args": "run"}, c
EOF
[ "$(cat "$run/modem.ini")" = "$(printf '[Setup]\nTCP Command Port=8300')" ] || fail "modem.ini: $(cat "$run/modem.ini")"
cmp -s "$run/serving" "$tmp/keep-out" || fail "serving: $(cat "$run/serving" 2>&1)"
[ -e "$run/waiting" ] && fail "started: waiting still there"
[ "$(log)" = "varanny -config $run/varanny.json CAT_DRIVER=lab599 CAT_PTT=RIG VARANNY_CALL=AC8L VARA_PORT=8300|" ] || fail "Varanny run as: $(log)"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "TERM gave exit $rc"
[ "$(log)" = "varanny -config $run/varanny.json CAT_DRIVER=lab599 CAT_PTT=RIG VARANNY_CALL=AC8L VARA_PORT=8300|varanny TERM|" ] || fail "TERM: $(log)"
ok "started: varanny.json, modem.ini and serving written, waiting gone, Varanny run with -config and the radio and settings in its environment; TERM stops it, exit 143"

: > "$tmp/log"; settings AC8L 9273 9300 5532
start
until_log '^varanny' || fail "ports: no Varanny: $(cat "$tmp/err")"
python3 -c 'import json, sys
j = json.load(open(sys.argv[1]))
assert j["Port"] == 9273 and j["Modems"][0]["CatCtrl"]["Port"] == 5532, j' "$run/varanny.json" || fail "ports: $(cat "$run/varanny.json")"
grep -qx 'TCP Command Port=9300' "$run/modem.ini" || fail "ports: modem.ini: $(cat "$run/modem.ini")"
stop
ok "ports changed in the settings appear in varanny.json and modem.ini"

for c in 'my card!:link705' 'Link-705:Link-705' ':link705' 'a-name-that-is-longer-than-32-chars:link705'; do
  printf 'QFT8_BRIDGE_NAME=other\nQFT8_BRIDGE_NAME=%s\n' "${c%%:*}" > "$tmp/bridge.env"
  : > "$tmp/log"; start
  until_log '^varanny' || fail "name ${c%%:*}: no Varanny: $(cat "$tmp/err")"
  name=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["Modems"][0]["Name"])' "$run/varanny.json")
  [ "$name" = "${c##*:} HF" ] || fail "bridge name '${c%%:*}': modem named '$name'"
  stop
done
printf 'QFT8_BRIDGE_NAME=tx500mp\n' > "$tmp/bridge.env"

# Varanny announces the modem at the host name it sees, and avahi answers for
# the card's name only: Varanny is given that name as its host name, and
# nothing else on the card is. Linux only; where it cannot be done Varanny
# runs all the same, and the log says which name was not given.
outside=$(uname -n)
: > "$tmp/log"; rm -f "$tmp/host-name"; settings AC8L; start
until_log '^varanny' || fail "host name: no Varanny: $(cat "$tmp/err")"
if [ "$(cat "$tmp/host-name")" = tx500mp ]; then
  grep -q 'host name' "$tmp/err" && fail "host name given, and the log says: $(cat "$tmp/err")"
else
  [ "$(cat "$tmp/host-name")" = "$outside" ] || fail "host name: Varanny sees '$(cat "$tmp/host-name")'"
  [ -z "${VARANNY_TEST_NEEDS_NAME:-}" ] || fail "host name: not given: $(cat "$tmp/err")"
  [ "$(grep -c 'varanny-run: Varanny keeps the host name of the system, not tx500mp: ' "$tmp/err")" -eq 1 ] || fail "host name not given, and not said: $(cat "$tmp/err")"
fi
[ "$(uname -n)" = "$outside" ] || fail "host name: the system's own was changed to $(uname -n)"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "host name: TERM gave exit $rc"
ok "Varanny runs with the card's name as its host name (Linux; else it is said and Varanny runs with the system's); the system's own name is not changed"
ok "the modem is named after the card (its last QFT8_BRIDGE_NAME, else bridge-name-default), link705 when that is no name"

# LINK705_NAME (a computer, which answers only for its own name): the modem is
# named after it, and Varanny is started as it is, with no host name of its own.
outside=$(uname -n)
modem_name() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["Modems"][0]["Name"])' "$run/varanny.json"; }
# It still leads a process group of its own, which a stop ends whole: the
# modem and the rig control in it would outlive a stop of Varanny alone.
# named VALUE WANT: with LINK705_NAME=VALUE the modem is WANT HF.
named() {
  : > "$tmp/log"; rm -f "$tmp/host-name" "$tmp/groups"
  LEFT="LINK705_NAME=$1" start
  until_log '^varanny' || fail "LINK705_NAME=$1: no Varanny: $(cat "$tmp/err")"
  for _ in $(seq 1 50); do [ -s "$tmp/host-name" ] && break; sleep 0.1; done
  [ "$(modem_name)" = "$2 HF" ] || fail "LINK705_NAME=$1: modem named '$(modem_name)', not '$2 HF'"
  [ "$(cat "$tmp/host-name")" = "$outside" ] || fail "LINK705_NAME=$1: Varanny sees the host name '$(cat "$tmp/host-name")'"
  grep -q 'host name' "$tmp/err" && fail "LINK705_NAME=$1: a host name was tried: $(cat "$tmp/err")"
  [ "$(log)" = "varanny -config $run/varanny.json CAT_DRIVER=lab599 CAT_PTT=RIG VARANNY_CALL=AC8L VARA_PORT=8300|" ] || fail "LINK705_NAME=$1: Varanny run as: $(log)"
  for _ in $(seq 1 50); do [ -s "$tmp/groups" ] && break; sleep 0.1; done
  vpid= vgroup=; read -r vpid vgroup < "$tmp/groups"
  [ -n "$vpid" ] && [ "$vpid" = "$vgroup" ] || fail "LINK705_NAME=$1: Varanny (pid $vpid) is in the process group $vgroup, not in one of its own"
  stop; rc=$?
  [ "$rc" -eq 143 ] || fail "LINK705_NAME=$1: TERM gave exit $rc"
}
named Shack-Pi Shack-Pi
ok "LINK705_NAME names the modem, and Varanny runs with the system's own host name, in a process group of its own"
long=abcdefghijklmnopqrstuvwxyz-012345
[ "${#long}" -eq 33 ] || fail "setup: the long name has ${#long} characters"
named "$long" link705
ok "LINK705_NAME of 33 characters: the modem is link705"
named "" link705
ok "LINK705_NAME set and empty: the modem is link705"

# --- Varanny ending, the radio unplugged

: > "$tmp/log"; : > "$tmp/varanny-ends"
start
finish; rc=$?
rm -f "$tmp/varanny-ends"
[ "$rc" -eq 7 ] || fail "Varanny ending with 7: exit $rc"
ok "Varanny ending by itself: its exit"

: > "$tmp/log"
start
until_log '^varanny' || fail "unplug: no Varanny: $(cat "$tmp/err")"
rm -f "$tmp/port"
until_log '^varanny TERM' || fail "unplug: Varanny not stopped: $(log)"
for _ in $(seq 1 50); do [ "$(cat "$run/waiting" 2>/dev/null)" = radio ] && break; sleep 0.1; done
[ "$(cat "$run/waiting" 2>/dev/null)" = radio ] || fail "unplug: waiting holds $(cat "$run/waiting" 2>&1)"
no_radio_on_record "unplug"
grep -q -F "$tmp/port is not there" "$tmp/err" || fail "unplug: the port not named: $(cat "$tmp/err")"
kill -0 "$sp" 2>/dev/null || { finish; fail "unplug: it ended (exit $?) instead of waiting"; }
: > "$tmp/port"
for _ in $(seq 1 50); do [ "$(grep -c '^varanny -config' "$tmp/log")" -ge 2 ] && break; sleep 0.1; done
[ "$(grep -c '^varanny -config' "$tmp/log")" -eq 2 ] || fail "plugged back: not started again: $(log)"
[ -e "$run/waiting" ] && fail "plugged back: waiting still there"
cmp -s "$run/serving" "$tmp/keep-out" || fail "plugged back: serving: $(cat "$run/serving" 2>&1)"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "unplug and back: TERM gave exit $rc"
ok "the radio's port gone: Varanny stopped, waiting holds radio, serving names no radio, no exit; started again when it is back"

# alive PID...: how many of these processes are still there.
alive() { local n=0 p; for p in "$@"; do kill -0 "$p" 2>/dev/null && n=$((n + 1)); done; echo "$n"; }
until_none() { for _ in $(seq 1 "${2:-50}"); do [ "$(alive $1)" -eq 0 ] && return 0; sleep 0.1; done; return 1; }

# Varanny leaves a child behind (as 0.3.5 leaves the rig control): the port
# going ends the child too, and a second Varanny is the only one running.
: > "$tmp/log"; rm -f "$tmp/groups" "$tmp/child-pids"; echo leave > "$tmp/varanny-child"
start
until_log '^varanny' || fail "child: no Varanny: $(cat "$tmp/err")"
for _ in $(seq 1 50); do [ -s "$tmp/child-pids" ] && break; sleep 0.1; done
first_child=$(cat "$tmp/child-pids")
[ "$(alive "$first_child")" -eq 1 ] || fail "child: setup: Varanny's child is not running"
read -r vpid vgroup < "$tmp/groups"
[ "$vpid" = "$vgroup" ] || fail "child: Varanny ($vpid) is not the leader of its own process group ($vgroup)"
rm -f "$tmp/port"
for _ in $(seq 1 50); do [ "$(cat "$run/waiting" 2>/dev/null)" = radio ] && break; sleep 0.1; done
[ "$(cat "$run/waiting" 2>/dev/null)" = radio ] || fail "child: unplug: waiting holds $(cat "$run/waiting" 2>&1)"
[ "$(alive "$first_child")" -eq 0 ] || fail "child: unplug: Varanny's child $first_child is still running while the launcher waits for the radio"
[ "$(alive "$vpid")" -eq 0 ] || fail "child: unplug: Varanny $vpid is still running"
: > "$tmp/port"
for _ in $(seq 1 50); do [ "$(wc -l < "$tmp/groups")" -ge 2 ] && [ "$(wc -l < "$tmp/child-pids")" -ge 2 ] && break; sleep 0.1; done
[ "$(wc -l < "$tmp/groups")" -eq 2 ] || fail "child: plugged back: Varanny started $(wc -l < "$tmp/groups") times"
varannys=$(cut -d' ' -f1 "$tmp/groups")
[ "$(alive $varannys)" -eq 1 ] || fail "child: plugged back: $(alive $varannys) Varanny running, not one"
second_child=$(sed -n 2p "$tmp/child-pids")
[ "$(alive "$second_child")" -eq 1 ] || fail "child: plugged back: the new Varanny's child is not running"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "child: TERM gave exit $rc"
[ "$(alive $varannys $(cat "$tmp/child-pids"))" -eq 0 ] || fail "child: after TERM to the launcher something of Varanny's is still running"
ok "Varanny leaving a child behind: the port gone ends Varanny and its child before the launcher waits; plugged back, one Varanny runs; TERM to the launcher ends both, exit 143"

# A child that ignores TERM: KILL to the group after VARANNY_STOP_SECONDS.
: > "$tmp/log"; rm -f "$tmp/groups" "$tmp/child-pids"; echo ignore > "$tmp/varanny-child"
STOP_S=1 start
for _ in $(seq 1 50); do [ -s "$tmp/child-pids" ] && break; sleep 0.1; done
stubborn=$(cat "$tmp/child-pids")
[ "$(alive "$stubborn")" -eq 1 ] || fail "stubborn: setup: the child is not running"
rm -f "$tmp/port"
until_none "$stubborn" 40 || fail "stubborn: a child that ignores TERM was not ended by KILL within 4 s"
grep -q 'KILL' "$tmp/err" || fail "stubborn: the KILL not said: $(cat "$tmp/err")"
kill -0 "$sp" 2>/dev/null || { finish; fail "stubborn: the launcher ended (exit $?) instead of waiting"; }
stop; rc=$?
: > "$tmp/port"; rm -f "$tmp/varanny-child"
[ "$rc" -eq 143 ] || fail "stubborn: TERM gave exit $rc"
ok "a child of Varanny's that ignores TERM is ended with KILL to the group after VARANNY_STOP_SECONDS, said; the launcher goes on waiting"

for sig in TERM:143 HUP:129; do
  : > "$tmp/log"; settings ""; start
  until_keeps 2 || fail "${sig%%:*} while waiting: radio-config was not asked"
  kill -"${sig%%:*}" "$sp"; finish; rc=$?
  [ "$rc" -eq "${sig##*:}" ] || fail "${sig%%:*} while waiting: exit $rc"
done
settings AC8L
ok "TERM or HUP while waiting: exit 143 or 129"

# --- the radio's status file: there only while the rig control may run

rig_status="$run/rig-status"
seen() { tr '\n' '|' < "$tmp/rig-status-seen"; rm -f "$tmp/rig-status-seen"; }
until_there() { for _ in $(seq 1 50); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
until_waiting() { for _ in $(seq 1 50); do [ "$(cat "$run/waiting" 2>/dev/null)" = "$1" ] && return 0; sleep 0.1; done; return 1; }

rm -f "$tmp/rig-status-seen"; : > "$tmp/log"
STALE=disconnected start
until_log '^varanny' || fail "status file: no Varanny: $(cat "$tmp/err")"
until_there "$rig_status" || fail "status file: not there while Varanny runs"
[ "$(seen)" = "$rig_status none|" ] || fail "status file: not the run directory's path, or an old file was left"
rm -f "$tmp/port"
until_waiting radio || fail "status file, unplugged: not waiting: $(cat "$tmp/err")"
[ -e "$rig_status" ] && fail "status file, unplugged: still there while waiting"
: > "$tmp/port"
until_there "$rig_status" || fail "status file, plugged back: no Varanny: $(cat "$tmp/err")"
[ "$(seen)" = "$rig_status none|" ] || fail "status file, plugged back: an old file was left"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "status file: TERM gave exit $rc"
[ -e "$rig_status" ] && fail "status file: still there after TERM"
: > "$tmp/varanny-ends"; start; finish; rc=$?; rm -f "$tmp/varanny-ends"
[ "$rc" -eq 7 ] || fail "status file, Varanny ends: exit $rc"
[ -e "$rig_status" ] && fail "status file, Varanny ends: still there"
settings ""; STALE=connected start
until_waiting callsign || fail "status file, no callsign: not waiting: $(cat "$tmp/err")"
[ -e "$rig_status" ] && fail "status file, no callsign: an old one is still there"
stop; settings AC8L
ok "TCI_RIG_STATUS is rig-status in the run directory; the file is gone before Varanny starts, while waiting, after Varanny ended and after TERM"

# --- rx

: > "$tmp/log"
start rx; finish; rc=$?
[ "$rc" -eq 0 ] || fail "rx: exit $rc"
[ "$(log)" = "tci-run rx TCI_SERVING=$run/serving|" ] || fail "rx: $(log)"
ok "varanny-run rx runs tci-run rx on the run directory's serving file"
STALE=connected start rx; finish
[ "$(cat "$rig_status" 2>/dev/null)" = connected ] || fail "rx: the status file was changed or removed"
ok "varanny-run rx leaves the status file alone"

bash "$repo/deploy/helpers/varanny-run.sh" bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail "bad word: not exit 2"
ok "varanny-run with an unknown word: exit 2"
