#!/usr/bin/env bash
# Tests for deploy/helpers/hamlib-run.sh and hamlib-precheck.sh: what Hamlib
# Streaming's unit refuses to start without, the arguments the second rigctld
# gets for the saved radio, the listen address, waiting for a radio, the port
# going, Tailscale's address changing, the signals, the return to receive
# through tci-run rx and the rig-status file.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
# fail: the fakes that sleep for minutes (every one of the run, also of earlier
# cases) are killed first, so a failing run leaves nothing behind.
fail() { [ ! -s "$tmp/sleepers" ] || kill -KILL $(cat "$tmp/sleepers") 2>/dev/null; echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
log() { tr '\n' '|' < "$tmp/log"; }

mkdir -p "$tmp/lib/hamlib-stream" "$tmp/run"
cp "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"
run="$tmp/run"
: > "$tmp/port"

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
# rigctld --help: logs the question to help-log, prints rig-help, and hangs
# while help-hang exists or fails while help-fails does.
# rigctld: logs its arguments and its ALSA_CONFIG_PATH, and what the bind file
# holds as it starts; on TERM logs and ends 0, or goes on while rig-stubborn
# exists; ends by itself with exit 0 after 0.5 s while rig-dies exists.
rigctld="$tmp/lib/hamlib-stream/rigctld"
cat > "$rigctld" <<EOF
#!/usr/bin/env bash
if [ "\$*" = --help ]; then
  echo "rigctld --help" >> "$tmp/help-log"
  cat "$tmp/rig-help"
  [ ! -e "$tmp/help-hang" ] || { sleep 600 & echo \$! | tee -a "$tmp/sleepers" > "$tmp/help-pid"; wait; }
  [ ! -e "$tmp/help-fails" ]; exit
fi
trap 'echo "rigctld TERM" >> "$tmp/log"; [ -e "$tmp/rig-stubborn" ] || exit 0' TERM
echo \$\$ > "$tmp/rig-pid"
cat "$run/bind" > "$tmp/bind-at-start" 2>/dev/null || echo missing > "$tmp/bind-at-start"
if [ -e "$run/rig-status" ]; then echo there; else echo missing; fi >> "$tmp/status-at-start"
echo "ALSA=\${ALSA_CONFIG_PATH:-}" > "$tmp/alsa"
printf '%s\n' "\$@" > "$tmp/args"
echo "rigctld \$*" >> "$tmp/log"
n=0
while :; do
  [ -e "$tmp/rig-dies" ] && [ \$n -ge 5 ] && exit 0
  sleep 0.1; n=\$((n + 1))
done
EOF
# tailscale-bind: answers as ts-answer says (its first line the exit, the rest
# what is printed; exit 1 without it); hangs while ts-hang exists. When
# ts-once exists, it is the answer of this one ask, and the asks after it get
# what ts-next names: hang, or exit 3.
cat > "$tmp/lib/tailscale-bind" <<EOF
#!/usr/bin/env bash
echo "tailscale-bind \$#\${1:+ \$*}" >> "$tmp/ts-log"
[ -e "$tmp/ts-hang" ] && { echo \$\$ >> "$tmp/ts-pids"; echo \$\$ >> "$tmp/sleepers"; exec sleep 600; }
answer="$tmp/ts-answer"
if mv "$tmp/ts-once" "$tmp/ts-taken" 2>/dev/null; then
  answer="$tmp/ts-taken"
  if [ "\$(cat "$tmp/ts-next")" = hang ]; then : > "$tmp/ts-hang"; else printf '3\\n' > "$tmp/ts-answer"; fi
fi
{ IFS= read -r rc; cat; } 2>/dev/null < "\$answer"
exit \${rc:-1}
EOF
cat > "$tmp/lib/tci-run" <<EOF
#!/usr/bin/env bash
echo "tci-run \$* TCI_SERVING=\$TCI_SERVING" >> "$tmp/log"
[ ! -e "$tmp/rx-fails" ]
EOF
# hamlib-announce: logs how it was called to announce-log, prints announce-name
# (when there is one) and fails while announce-fails exists; hangs while
# announce-hang exists.
cat > "$tmp/lib/hamlib-announce" <<EOF
#!/usr/bin/env bash
echo "hamlib-announce \$*" >> "$tmp/announce-log"
[ ! -e "$tmp/announce-hang" ] || { sleep 600 & echo \$! | tee -a "$tmp/sleepers" > "$tmp/announce-pid"; wait; }
cat "$tmp/announce-name" 2>/dev/null
[ ! -e "$tmp/announce-fails" ]
EOF
chmod 0755 "$tmp/lib/radio-config" "$rigctld" "$tmp/lib/tailscale-bind" "$tmp/lib/tci-run" "$tmp/lib/hamlib-announce"
name='Lab599 TX-500MP (tx500mp)'

real_python=$(command -v python3)
off=serial_handshake=None,rts_state=OFF,dtr_state=OFF
# saved CHANNEL [KEY=VALUE...]: the radio saved: the TX-500MP on the test's
# port, its sound device on that side of the hat (or mono), changed by the
# KEY=VALUE given.
saved() {
  local ch=$1 kv k; shift
  printf 'TCI_RADIO=tx500mp\nCAT_DRIVER=lab599\nCAT_DEVICE=%s\nCAT_BAUD=9600\nHAMLIB_MODEL=2060\nTCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0\nTCI_AUDIO_CHANNEL=%s\nCAT_PTT=RIG\n' "$tmp/port" "$ch" > "$tmp/keep-out"
  for kv in "$@"; do
    k=${kv%%=*}
    grep -v "^$k=" "$tmp/keep-out" > "$tmp/keep-new"; echo "$kv" >> "$tmp/keep-new"; mv "$tmp/keep-new" "$tmp/keep-out"
  done
}
# rig_help: the --help of a rigctld that can announce itself, as Hamlib words it.
rig_help() { printf 'Usage: rigctld [OPTION]...\n      --guard                   x\n      --announce[=NAME]         x\n' > "$tmp/rig-help"; }
reset() { rm -f "$tmp/rx-fails" "$tmp/rig-stubborn" "$tmp/ts-pids" "$tmp/bind-at-start" "$tmp/keep-n" "$tmp/keep-args" "$tmp/keep-never" "$tmp/keep-fail" "$tmp/rig-dies" "$tmp/rig-pid" "$tmp/alsa" "$tmp/args" "$tmp/ts-answer" "$tmp/ts-hang" "$tmp/ts-once" "$tmp/starting" "$tmp/announce-fails" "$tmp/announce-hang" "$tmp/announce-pid" "$tmp/help-hang" "$tmp/help-fails" "$tmp/help-pid" "$tmp/status-at-start" "$tmp/requests" "$run"/*; rm -rf "$tmp/tcp"; : > "$tmp/log"; : > "$tmp/ts-log"; : > "$tmp/port"; : > "$tmp/announce-log"; echo "$name" > "$tmp/announce-name"; : > "$tmp/help-log"; rig_help; }
# tailscale_says OUTPUT [EXIT]: changed in one step, as an ask may come at any time.
tailscale_says() { printf '%s\n%s\n' "${2:-0}" "$1" > "$tmp/ts-new"; mv "$tmp/ts-new" "$tmp/ts-answer"; }
# start [KEY=VALUE...]: the launcher with these in its environment.
launcher="$repo/deploy/helpers/hamlib-run.sh"
start() {
  env -i PATH="$PATH" LINK705_LIB="$tmp/lib" LINK705_SHARE="$tmp/share" LINK705_RADIO_FILE="$tmp/radio.json" \
    TCI_RADIOS="$tmp/radios" HAMLIB_RUN_DIR="$run" TCI_WAIT_SECONDS=0.2 HAMLIB_ASK_TCP="$tmp/tcp" TCI_PYTHON="$real_python" TCI_PYDIR="$repo/tci" "$@" \
    bash "$launcher" >"$tmp/out" 2>"$tmp/err" & sp=$!
}
# Every wait for something to happen is a poll of 30 s at most (tries of 0.1 s):
# a slow machine takes longer, and only a failure takes it all.
tries=300
until_log() { for _ in $(seq 1 $tries); do grep -q -- "$1" "$tmp/log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
until_err() { for _ in $(seq 1 $tries); do grep -q -- "$1" "$tmp/err" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
finish() {
  for _ in $(seq 1 $tries); do kill -0 "$sp" 2>/dev/null || { wait "$sp"; return; }; sleep 0.1; done
  pkill -KILL -P "$sp" 2>/dev/null; kill -KILL "$sp" 2>/dev/null; pkill -f "$tmp/" 2>/dev/null
  wait "$sp" 2>/dev/null; return 99
}
stop() { kill -TERM "$sp"; finish; }
# count PATTERN: how many lines of the calls log match.
count() { grep -c -- "$1" "$tmp/log"; }
until_count() { for _ in $(seq 1 $tries); do [ "$(count "$1")" -ge "$2" ] && return 0; sleep 0.1; done; return 1; }
rx_call="tci-run rx TCI_SERVING=$run/serving"
rig_gone() { ! kill -0 "$(cat "$tmp/rig-pid")" 2>/dev/null; }
# until_lines FILE N: FILE has N lines or more.
until_lines() { for _ in $(seq 1 $tries); do [ "$(cat "$1" 2>/dev/null | wc -l)" -ge "$2" ] && return 0; sleep 0.1; done; return 1; }
# asked_again: two more asks of tailscale-bind have begun, so one that began
# after this call has been answered and acted on.
asked_again() { until_lines "$tmp/ts-log" $(($(wc -l < "$tmp/ts-log") + 2)); }
# until_dead PID...: none of these processes is left. What should have been
# killed sleeps far longer than this waits; what is left is killed here, so a
# failing run leaves nothing behind.
until_dead() {
  local p left
  for _ in $(seq 1 $tries); do
    left=no
    for p in "$@"; do ! kill -0 "$p" 2>/dev/null || left=yes; done
    [ "$left" = yes ] || return 0
    sleep 0.1
  done
  kill -KILL "$@" 2>/dev/null
  return 1
}

# serves WHAT [KEY=VALUE...]: started, rigctld up; stopped with TERM (exit
# 143, rigctld ended with it). Its arguments stay in line.
serves() {
  local what=$1 rc; shift
  start "$@"
  until_log '^rigctld -m' || { stop; fail "$what: no rigctld: $(cat "$tmp/err")"; }
  for _ in $(seq 1 $tries); do [ -s "$tmp/args" ] && break; sleep 0.1; done
  line=$(grep -m 1 '^rigctld -m' "$tmp/log")
  [ "$(head -n 1 "$tmp/log")" = "$rx_call" ] || fail "$what: the radio not returned to receive before the first start: $(log)"
  cmp -s "$run/serving" "$tmp/keep-out" || fail "$what: serving: $(cat "$run/serving" 2>&1)"
  stop; rc=$?
  [ "$rc" -eq 143 ] || fail "$what: TERM gave exit $rc"
  grep -qx 'rigctld TERM' "$tmp/log" || fail "$what: rigctld got no TERM: $(log)"
  rig_gone || fail "$what: rigctld is still running"
}
guard="--guard --refuse-modes=CW,CWR,CWN"
# want SOUND [PORT [ADDRESS [MAX_TX]]]: what rigctld is started with for the
# TX-500MP.
want() { echo "rigctld -m 2060 -r $tmp/port -s 9600 -t ${2:-4532}${3:+ -T $3} --set-conf=$off,stream_sndcard_capture=$1,stream_sndcard_playback=$1 $guard --max-tx=${4:-180} --announce=$name"; }

reset; saved right
serves "TX-500MP on Radio B"
[ "$line" = "$(want link705_radio_b)" ] || fail "Radio B: $line"
[ "$(grep -c -- '--set-conf=' "$tmp/args")" -eq 1 ] || fail "not one --set-conf argument: $(cat "$tmp/args")"
[ "$(cat "$tmp/alsa")" = "ALSA=/usr/share/alsa/alsa.conf:$tmp/share/varanny-asound.conf" ] || fail "Radio B: $(cat "$tmp/alsa")"
[ "$(cat "$tmp/keep-args")" = "env $tmp/radio.json --radios $tmp/radios" ] || fail "radio-config called as: $(cat "$tmp/keep-args")"
[ "$(sort -u "$tmp/ts-log")" = "tailscale-bind 0" ] || fail "tailscale-bind asked as: $(cat "$tmp/ts-log")"
ok "the TX-500MP on Radio B: model 2060 though CAT_DRIVER is lab599, port, baud, 4532, no -T, one --set-conf with the lines held off and both sound names, the guard, 180 s, the card's ALSA file; TERM ends rigctld, exit 143"

reset; saved left
serves "Radio A"
[ "$line" = "$(want link705_radio_a)" ] || fail "Radio A: $line"
reset; saved mono 'TCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0'
serves "USB radio"
[ "$line" = "$(want plughw:CARD=Transceiver)" ] || fail "USB radio: $line"
[ "$(cat "$tmp/alsa")" = "ALSA=" ] || fail "USB radio: ALSA_CONFIG_PATH set: $(cat "$tmp/alsa")"
ok "Radio A is link705_radio_a; a USB radio is plughw:CARD=<id> with no ALSA_CONFIG_PATH of the card's"

# The PTT method's own arguments, the sound names joined to their --set-conf.
reset; saved mono CAT_DRIVER=hamlib HAMLIB_MODEL=3073 CAT_PTT=RTS 'TCI_AUDIO_DEVICE=plughw:CARD=CODEC,DEV=0'
serves "RTS"
[ "$line" = "rigctld -m 3073 -r $tmp/port -s 9600 -t 4532 -p $tmp/port -P RTS --set-conf=serial_handshake=None,dtr_state=OFF,stream_sndcard_capture=plughw:CARD=CODEC,stream_sndcard_playback=plughw:CARD=CODEC $guard --max-tx=180 --announce=$name" ] || fail "RTS: $line"
ok "a radio keyed by RTS: the PTT method's arguments, with the sound names in its --set-conf"

reset; saved mono 'TCI_AUDIO_DEVICE=plughw:CARD=X,DEV=1'
start; finish; rc=$?
[ "$rc" -eq 1 ] || fail "comma in the sound name: exit $rc"
grep -q "the sound device's name cannot be given to rigctld" "$tmp/err" || fail "comma: $(cat "$tmp/err")"
grep -q '^rigctld' "$tmp/log" && fail "comma: started $(log)"
ok "a sound device name that still holds a comma is refused, exit 1, nothing started"

# --- where it listens
reset; saved right; tailscale_says 100.101.102.103
serves "Tailscale"
[ "$line" = "$(want link705_radio_b 4532 100.101.102.103)" ] || fail "Tailscale: $line"
for a in "192.168.1.5 0" "100.101.102.103 1" "100.101.102.103x 0" $'100.101.102.103\n100.101.102.104 0'; do
  reset; saved right; tailscale_says "${a% *}" "${a##* }"
  serves "not in force ($a)"
  [ "$line" = "$(want link705_radio_b)" ] || fail "not in force ($a): $line"
done
reset; saved right; : > "$tmp/ts-hang"
serves "tailscale-bind hangs"
[ "$line" = "$(want link705_radio_b)" ] || fail "tailscale-bind hangs: $line"
ok "HAMLIB_BIND empty: -T with the address tailscale-bind gives, none for another answer, exit 1 or no answer in time"

for b in 192.168.1.5 127.0.0.1; do
  reset; saved right; tailscale_says 100.101.102.103
  serves "HAMLIB_BIND=$b" HAMLIB_BIND=$b
  [ "$line" = "$(want link705_radio_b 4532 $b)" ] || fail "HAMLIB_BIND=$b: $line"
  [ -s "$tmp/ts-log" ] && fail "HAMLIB_BIND=$b: tailscale-bind was asked"
done
ok "HAMLIB_BIND with an address is -T, and Tailscale is not asked"

reset; saved right
serves "settings" HAMLIB_PORT=5000 HAMLIB_MAX_TX_SECONDS=60
[ "$line" = "$(want link705_radio_b 5000 "" 60)" ] || fail "settings: $line"
ok "HAMLIB_PORT and HAMLIB_MAX_TX_SECONDS are passed on"

reset; saved right
serves "leading zeros" HAMLIB_PORT=04532 HAMLIB_MAX_TX_SECONDS=010
[ "$line" = "$(want link705_radio_b 4532 "" 10)" ] || fail "leading zeros: $line"
ok "a number with leading zeros is that decimal number on the command line"

reset; saved mono TCI_AUDIO_DEVICE=
start
until_log '^rigctld -m' || { stop; fail "no sound device: no rigctld: $(cat "$tmp/err")"; }
line=$(grep -m 1 '^rigctld -m' "$tmp/log")
[ "$line" = "rigctld -m 2060 -r $tmp/port -s 9600 -t 4532 --set-conf=$off $guard --max-tx=180 --announce=$name" ] || fail "no sound device: $line"
rm -f "$tmp/port"; until_err "is not there" || { stop; fail "no sound device: unplug"; }
: > "$tmp/port"; until_count '^rigctld -m' 2 || { stop; fail "no sound device: replug: $(log)"; }
stop
[ "$(grep -c 'the saved radio has no sound device: no audio is served' "$tmp/err")" -eq 1 ] || fail "no sound device: not said once: $(cat "$tmp/err")"
ok "a radio off the hat with no sound device: CAT only, no sound names, said once"

# --- the name it is announced by
reset; saved right
serves "announced"
[ "$(tail -n 1 "$tmp/args")" = "--announce=$name" ] || fail "announced: the last argument: $(cat "$tmp/args")"
[ "$(grep -c -- '--announce' "$tmp/args")" -eq 1 ] || fail "announced: not once: $(cat "$tmp/args")"
[ "$(cat "$tmp/announce-log")" = "hamlib-announce name" ] || fail "announced: asked as: $(cat "$tmp/announce-log")"
[ "$(cat "$tmp/help-log")" = "rigctld --help" ] || fail "announced: rigctld not asked once whether it has --announce: $(cat "$tmp/help-log")"
grep -q 'not announced' "$tmp/err" && fail "announced: $(cat "$tmp/err")"
ok "rigctld is started with --announce=<the name hamlib-announce name prints>, one argument, the last, asked once"

for how in nothing fails; do
  reset; saved right
  if [ "$how" = nothing ]; then rm "$tmp/announce-name"; else : > "$tmp/announce-fails"; fi
  serves "no name ($how)"
  grep -q -- '--announce' "$tmp/args" && fail "no name ($how): $(cat "$tmp/args")"
  [ "$line" = "${line%--max-tx=180}--max-tx=180" ] || fail "no name ($how): $line"
  [ "$(grep -c -x 'hamlib-run: Hamlib Streaming is not announced on the network: no name for it' "$tmp/err")" -eq 1 ] || fail "no name ($how): not said: $(cat "$tmp/err")"
done
ok "no name (nothing printed, or hamlib-announce fails): rigctld is started without --announce, and that is said"

# The launcher gives the ask 5 s; nothing shortens that for a test.
reset; saved right; : > "$tmp/announce-hang"
serves "hamlib-announce hangs"
grep -q -- '--announce' "$tmp/args" && fail "hamlib-announce hangs: $(cat "$tmp/args")"
[ "$(grep -c -x 'hamlib-run: Hamlib Streaming is not announced on the network: no name for it' "$tmp/err")" -eq 1 ] || fail "hamlib-announce hangs: not said: $(cat "$tmp/err")"
[ -s "$tmp/announce-pid" ] || fail "hamlib-announce hangs: setup: it did not hang"
until_dead "$(cat "$tmp/announce-pid")" || fail "hamlib-announce hangs: what it started is still running"
ok "a hamlib-announce that hangs is ended after 5 s, with what it started, and rigctld is started without --announce"

# The rigctld of an earlier release has no --announce and ends at once when it
# is given it. One whose --help fails or hangs is taken for one of those.
no_option='hamlib-run: Hamlib Streaming is not announced on the network: this rigctld has no --announce'
for how in lacks empty fails hangs; do
  reset; saved right
  case "$how" in
    lacks) printf 'Usage: rigctld [OPTION]...\n      --guard                   x\n' > "$tmp/rig-help" ;;
    empty) : > "$tmp/rig-help" ;;
    fails) : > "$tmp/help-fails" ;;
    hangs) : > "$tmp/help-hang" ;;
  esac
  serves "no --announce ($how)"
  [ "$line --announce=$name" = "$(want link705_radio_b)" ] || fail "no --announce ($how): $line"
  [ "$(grep -c -x -e "$no_option" "$tmp/err")" -eq 1 ] || fail "no --announce ($how): not said once: $(cat "$tmp/err")"
  grep -q 'no name for it' "$tmp/err" && fail "no --announce ($how): a name is spoken of: $(cat "$tmp/err")"
  [ ! -s "$tmp/announce-log" ] || fail "no --announce ($how): the name was asked"
  [ "$(cat "$tmp/help-log")" = "rigctld --help" ] || fail "no --announce ($how): rigctld asked as: $(cat "$tmp/help-log")"
done
[ -s "$tmp/help-pid" ] || fail "rigctld --help hangs: setup: it did not hang"
until_dead "$(cat "$tmp/help-pid")" || fail "rigctld --help hangs: what it started is still running"
ok "a rigctld whose --help has no --announce, prints nothing, fails or hangs (ended after 5 s, with what it started) is started without --announce, the guard as ever; said once, and no name is asked"

reset; saved right
start
until_log '^rigctld -m' || { stop; fail "name again: no rigctld: $(cat "$tmp/err")"; }
echo 'QRP Labs QMX+ (shack)' > "$tmp/announce-name"
rm -f "$tmp/port"; until_err "is not there" || { stop; fail "name again: unplug"; }
: > "$tmp/port"; until_count '^rigctld -m' 2 || { stop; fail "name again: replug: $(log)"; }
grep '^rigctld -m' "$tmp/log" | tail -n 1 | grep -q -F -- ' --announce=QRP Labs QMX+ (shack)' || { stop; fail "name again: $(log)"; }
[ "$(grep -c -x 'hamlib-announce name' "$tmp/announce-log")" -eq 2 ] || { stop; fail "name again: asked: $(cat "$tmp/announce-log")"; }
[ "$(grep -c -x 'rigctld --help' "$tmp/help-log")" -eq 2 ] || { stop; fail "name again: rigctld asked: $(cat "$tmp/help-log")"; }
stop
ok "every start of rigctld asks anew whether it has --announce, and the name"

# --- the return to receive before every start
reset; saved right; : > "$tmp/rx-fails"
start
until_log '^rigctld -m' || { stop; fail "rx fails: no rigctld: $(cat "$tmp/err")"; }
stop
grep -q 'could not be returned to receive before the start (exit 1)' "$tmp/err" || fail "rx fails: $(cat "$tmp/err")"
ok "a return to receive that fails is said, and rigctld is started all the same"

# --- the bind file and Tailscale while serving
bind_is() { [ -e "$run/bind" ] && [ "$(cat "$run/bind"; echo .)" = "$1." ]; }
reset; saved right
start
until_log '^rigctld -m' || { stop; fail "follow: no rigctld: $(cat "$tmp/err")"; }
bind_is "" || fail "follow: bind with every address: $(cat "$run/bind" 2>&1)"
[ "$(cat "$tmp/bind-at-start")" = "" ] || fail "follow: bind not written before rigctld: $(cat "$tmp/bind-at-start")"
: > "$tmp/log"; tailscale_says 100.101.102.103
until_count '^rigctld -m' 1 || { stop; fail "follow: an address appeared, no restart: $(log)"; }
[ "$(log)" = "rigctld TERM|$rx_call|$(want link705_radio_b 4532 100.101.102.103)|" ] || fail "follow, appeared: $(log)"
bind_is $'100.101.102.103\n' || fail "follow: bind: $(cat "$run/bind" 2>&1)"
[ "$(cat "$tmp/bind-at-start")" = 100.101.102.103 ] || fail "follow: bind not written before rigctld: $(cat "$tmp/bind-at-start")"
# A doubt: nothing changes.
: > "$tmp/log"
for d in '"" 3' '"" 0' '100.101.102.104 1'; do
  eval "tailscale_says $d"
  asked_again || { stop; fail "follow, a doubt ($d): not asked again"; }
  [ -s "$tmp/log" ] && fail "follow, a doubt ($d): $(log)"
done
# A second hanging ask: the first one's time ran out and serving went on.
: > "$tmp/ts-hang"
until_lines "$tmp/ts-pids" 2 || { stop; fail "follow: a hanging tailscale-bind was not asked twice"; }
rm -f "$tmp/ts-hang"
[ -s "$tmp/log" ] && fail "follow, a doubt: $(log)"
bind_is $'100.101.102.103\n' || fail "follow, a doubt: bind: $(cat "$run/bind" 2>&1)"
until_dead $(cat "$tmp/ts-pids") || fail "follow: a hanging tailscale-bind was not killed: $(cat "$tmp/ts-pids")"
tailscale_says 100.101.102.104
until_count '^rigctld -m' 1 || { stop; fail "follow: another address, no restart: $(log)"; }
[ "$(log)" = "rigctld TERM|$rx_call|$(want link705_radio_b 4532 100.101.102.104)|" ] || fail "follow, another: $(log)"
: > "$tmp/log"; tailscale_says "" 1
until_count '^rigctld -m' 1 || { stop; fail "follow: the address went, no restart: $(log)"; }
[ "$(log)" = "rigctld TERM|$rx_call|$(want link705_radio_b)|" ] || fail "follow, went: $(log)"
bind_is "" || fail "follow, went: bind: $(cat "$run/bind" 2>&1)"
grep -q "Tailscale's address changed: starting rigctld again" "$tmp/err" || fail "follow: not said: $(cat "$tmp/err")"
grep -q 'port' "$tmp/err" && fail "follow: the port is spoken of: $(cat "$tmp/err")"
rm -f "$tmp/port"; until_err "is not there" || { stop; fail "follow: unplug"; }
[ -e "$run/bind" ] && fail "waiting for a radio: the bind file is there"
: > "$tmp/port"; until_count '^rigctld -m' 2 || { stop; fail "follow: replug: $(log)"; }
stop; rc=$?
[ "$rc" -eq 143 ] || fail "follow: TERM gave exit $rc"
[ -e "$run/bind" ] && fail "ended: the bind file is there"
rig_gone || fail "follow: rigctld is still running"
ok "HAMLIB_BIND empty: rigctld started again, after a return to receive, when Tailscale's address appears, changes or goes; a doubt changes nothing and a hanging tailscale-bind is killed; bind holds what follows -T and is gone with no rigctld"

reset; saved right; tailscale_says 100.101.102.103
start HAMLIB_BIND=127.0.0.1
until_log '^rigctld -m' || { stop; fail "bind set: no rigctld"; }
sleep 1
bind_is $'127.0.0.1\n' || fail "bind set: bind file: $(cat "$run/bind" 2>&1)"
[ "$(count '^rigctld -m')" -eq 1 ] || fail "bind set: $(log)"
[ -s "$tmp/ts-log" ] && fail "bind set: tailscale-bind was asked"
stop
ok "HAMLIB_BIND set: never asked, also while serving"

# The restart takes the answer the tick got: a second ask that is a doubt must
# not put rigctld on every address.
for next in "exit 3" hang; do
  reset; saved right; tailscale_says 100.101.102.103
  start
  until_log '^rigctld -m' || { stop; fail "carried ($next): no rigctld: $(cat "$tmp/err")"; }
  : > "$tmp/log"
  echo "$next" > "$tmp/ts-next"
  printf '0\n100.101.102.104\n' > "$tmp/ts-new"; mv "$tmp/ts-new" "$tmp/ts-once"
  until_count '^rigctld -m' 1 || { stop; fail "carried ($next): no restart: $(log)"; }
  [ "$(log)" = "rigctld TERM|$rx_call|$(want link705_radio_b 4532 100.101.102.104)|" ] || fail "carried ($next): $(log)"
  bind_is $'100.101.102.104\n' || fail "carried ($next): bind: $(cat "$run/bind" 2>&1)"
  stop; rc=$?
  [ "$rc" -eq 143 ] || fail "carried ($next): TERM gave exit $rc"
done
ok "a restart for Tailscale's new address takes the answer of the tick, whatever a second ask would say"

# The radio goes and comes back while tailscale-bind is in doubt: the start
# that follows uses the last answer accepted, not every address.
for doubt in "exit 3" hang; do
  reset; saved right; tailscale_says 100.101.102.103
  start
  until_log '^rigctld -m' || { stop; fail "kept ($doubt): no rigctld: $(cat "$tmp/err")"; }
  if [ "$doubt" = hang ]; then : > "$tmp/ts-hang"; else tailscale_says "" 3; fi
  rm -f "$tmp/port"; until_err "is not there" || { stop; fail "kept ($doubt): unplug"; }
  : > "$tmp/log"; : > "$tmp/port"
  until_count '^rigctld -m' 1 || { stop; fail "kept ($doubt): replug: $(log)"; }
  [ "$(log)" = "$rx_call|$(want link705_radio_b 4532 100.101.102.103)|" ] || fail "kept ($doubt): $(log)"
  bind_is $'100.101.102.103\n' || fail "kept ($doubt): bind: $(cat "$run/bind" 2>&1)"
  stop; rc=$?
  [ "$rc" -eq 143 ] || fail "kept ($doubt): TERM gave exit $rc"
done
ok "after a replug a doubt of tailscale-bind (exit 3, no answer) keeps the last accepted address"

reset; saved right
start HAMLIB_STOP_SECONDS=1; until_log '^rigctld -m' || { stop; fail "stubborn: no rigctld"; }
: > "$tmp/rig-stubborn"; tailscale_says 100.101.102.103
first=$(cat "$tmp/rig-pid")
until_count '^rigctld -m' 2 || { stop; fail "stubborn, bind change: $(log) $(cat "$tmp/err")"; }
kill -0 "$first" 2>/dev/null && fail "stubborn: the first rigctld is still running"
grep -q 'had not ended 1 s after TERM: KILL' "$tmp/err" || fail "stubborn: $(cat "$tmp/err")"
rm -f "$tmp/port"
until_err "is not there" || { stop; fail "stubborn, unplug: not waiting: $(cat "$tmp/err")"; }
rig_gone || fail "stubborn, unplug: rigctld is still running"
stop
ok "a rigctld that ignores TERM is given KILL, after a bind change and after an unplug"


# --- rig-status
# Nothing above reaches a network: HAMLIB_ASK_TCP stands for /dev/tcp, a
# directory with no file for an address is a connection refused. Below, the
# questions go to a real listener on 127.0.0.1, in rigctld's place.
cat > "$tmp/rig-port.py" <<'EOF'
import socket, sys, threading, time
port, tmp = int(sys.argv[1]), sys.argv[2]

def note(text):
    with open(tmp + "/requests", "a") as f:
        f.write(text + "\n")

def serve(c):
    f = c.makefile("rb")
    for line in f:
        note("REQ %r %d" % (line, time.monotonic() * 1000))
        mode = open(tmp + "/rig-says").read().strip()
        if mode == "freq":
            c.sendall(b"14074000\n")
        elif mode == "rprt":
            c.sendall(b"RPRT -5\n")
        elif mode == "partial":
            c.sendall(b"14074000")
    note("CLOSED")

s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(8)
open(tmp + "/listening", "w").close()
while True:
    threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
EOF
listener=""
rig_port=$("$real_python" -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
listen_start() {
  rm -f "$tmp/listening"
  "$real_python" "$tmp/rig-port.py" "$rig_port" "$tmp" & listener=$!
  for _ in $(seq 1 $tries); do [ -e "$tmp/listening" ] && return 0; sleep 0.1; done
  fail "setup: the listener did not start"
}
listen_stop() { kill "$listener" 2>/dev/null; wait "$listener" 2>/dev/null; listener=""; }
rig_says() { echo "$1" > "$tmp/rig-says.new"; mv "$tmp/rig-says.new" "$tmp/rig-says"; }
status_is() { [ "$(cat "$run/rig-status" 2>/dev/null; echo .)" = "$1"$'\n.' ]; }
until_status() { for _ in $(seq 1 $tries); do status_is "$1" && return 0; sleep 0.1; done; return 1; }
asked() { [ "$(cat "$tmp/requests" 2>/dev/null | grep -c '^REQ')" -ge "$1" ]; }
until_asked() { for _ in $(seq 1 $tries); do asked "$1" && return 0; sleep 0.1; done; return 1; }
# start_real [KEY=VALUE...]: the launcher asking over real sockets.
start_real() { start HAMLIB_ASK_TCP=/dev/tcp HAMLIB_PORT="$rig_port" "$@"; }

reset; saved right; rig_says freq; echo connected > "$run/rig-status"
start_real HAMLIB_LISTEN_SECONDS=60
until_log '^rigctld -m' || { stop; fail "status: no rigctld: $(cat "$tmp/err")"; }
[ "$(cat "$tmp/status-at-start")" = missing ] || fail "status: an old word was there as rigctld started"
[ -e "$run/rig-status" ] && fail "status: a word before rigctld listens: $(cat "$run/rig-status")"
listen_start
until_status connected || { stop; fail "status: not connected: $(cat "$run/rig-status" 2>&1) $(cat "$tmp/err")"; }
[ -r "$run/rig-status" ] || fail "status: not readable"
inode=$(ls -i "$run/rig-status" | awk '{print $1}')
# With the third question the second one's answer has been taken and acted on.
until_asked 3 || { stop; fail "status: not asked again"; }
[ "$(ls -i "$run/rig-status" | awk '{print $1}')" = "$inode" ] || fail "status: the same word written again"
awk '/^REQ/ { if (n++ && $NF - last < 4500) bad = 1; last = $NF } END { exit bad }' "$tmp/requests" || fail "status: asked more often than every 5 s: $(cat "$tmp/requests")"
rig_says rprt
until_status disconnected || { stop; fail "status: not disconnected after RPRT -5: $(cat "$run/rig-status")"; }
rig_says freq
until_status connected || { stop; fail "status: not connected again"; }
[ "$(grep '^REQ' "$tmp/requests" | awk '{print $2}' | sort -u)" = "b'f\n'" ] || fail "status: something else was sent: $(cat "$tmp/requests")"
rm -f "$tmp/port"; until_err "is not there" || { stop; fail "status: unplug"; }
[ -e "$run/rig-status" ] && fail "status: a word while waiting for a radio"
: > "$tmp/port"; until_count '^rigctld -m' 2 || { stop; fail "status: replug"; }
[ "$(sort -u "$tmp/status-at-start")" = missing ] || fail "status: an old word was there as rigctld started again"
until_status connected || { stop; fail "status: not connected after the restart"; }
stop; rc=$?
[ "$rc" -eq 143 ] || fail "status: TERM gave exit $rc"
[ -e "$run/rig-status" ] && fail "status: a word after the end"
listen_stop
ok "rig-status: none before rigctld listens, connected for a frequency, disconnected for RPRT -5 and back, only f sent, at most every 5 s, not rewritten for the same word, gone with rigctld"

reset; saved right; rig_says silent; listen_start
start_real HAMLIB_ASK_TIMEOUT=1
until_status disconnected || { stop; fail "silent: $(cat "$run/rig-status" 2>&1) $(cat "$tmp/err")"; }
asked 1 || fail "silent: setup: nothing asked"
stop; listen_stop
ok "rig-status: a rigctld that says nothing in time is disconnected"

reset; saved right; rig_says partial; listen_start
start_real HAMLIB_ASK_TIMEOUT=1
until_status disconnected || { stop; fail "digits without a newline: not disconnected: $(cat "$tmp/err")"; }
asked 1 || fail "digits without a newline: setup: nothing asked"
stop; listen_stop
ok "rig-status: digits with no newline, the connection held open, are no answer: disconnected"

# The wall clock set back an hour, so that the times recorded are in the
# future: a copy of the launcher whose clock is the real one plus the seconds
# in the file clock-offset.
sed "s|^now_us() .*|now_us() { now=\$((\${EPOCHREALTIME//[!0-9]/} + \$(cat '$tmp/clock-offset') * 1000000)); }|" "$launcher" > "$tmp/hamlib-run-clock.sh"
[ "$(grep -c 'clock-offset' "$tmp/hamlib-run-clock.sh")" -eq 1 ] || fail "clock: setup: now_us is not in the launcher as this test has it"
clock_is() { echo "$1" > "$tmp/clock-offset.new"; mv "$tmp/clock-offset.new" "$tmp/clock-offset"; }
own_launcher=$launcher launcher="$tmp/hamlib-run-clock.sh"
reset; saved right; rig_says freq; clock_is 0; listen_start
start_real
until_status connected || { stop; fail "clock: not connected: $(cat "$tmp/err")"; }
rig_says rprt; clock_is -3600
until_status disconnected || { stop; fail "clock set back between questions: not asked again"; }
stop
# With a question open: it is asked anew, and no word is made up.
reset; saved right; rig_says silent; clock_is 0
start_real HAMLIB_ASK_TIMEOUT=60
until_asked 1 || { stop; fail "clock: not asked: $(cat "$tmp/err")"; }
clock_is -3600
until_asked 2 || { stop; fail "clock set back with a question open: not asked anew"; }
[ -e "$run/rig-status" ] && fail "clock set back with a question open: a word with no answer: $(cat "$run/rig-status")"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "clock: TERM gave exit $rc"
listen_stop
launcher=$own_launcher
ok "rig-status: with the clock set back an hour the radio is asked again at once, between questions and with one open"

reset; saved right
start_real HAMLIB_LISTEN_SECONDS=1
until_status disconnected || { stop; fail "nothing listens: $(cat "$run/rig-status" 2>&1) $(cat "$tmp/err")"; }
stop
ok "rig-status: a rigctld that never listens is disconnected once the start bound is over"

reset; saved right; rig_says silent; listen_start
start_real HAMLIB_ASK_TIMEOUT=60
until_asked 1 || { stop; fail "TERM while asking: not asked: $(cat "$tmp/err")"; }
grep -q '^CLOSED' "$tmp/requests" && fail "TERM while asking: setup: the question is not open"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "TERM while asking: exit $rc"
# The asker is the connection's only holder: closed means it is gone.
for _ in $(seq 1 $tries); do grep -q '^CLOSED' "$tmp/requests" && break; sleep 0.1; done
grep -q '^CLOSED' "$tmp/requests" || fail "TERM while asking: the asker still holds its connection"
[ -e "$run/rig-status" ] && fail "TERM while asking: a word is left"
rig_gone || fail "TERM while asking: rigctld is still running"
listen_stop
ok "rig-status: TERM with a question open ends the launcher and the asker"

# The address asked: what follows -T, else 127.0.0.1. Stand-ins for /dev/tcp:
# a file an address; the question overwrites its first two bytes and reads on.
for a in "127.0.0.1:" "100.101.102.103:100.101.102.103" "192.168.1.5:"; do
  reset; saved right
  mkdir -p "$tmp/tcp/${a%%:*}"; printf 'XX14074000\n' > "$tmp/tcp/${a%%:*}/4532"
  [ -z "${a#*:}" ] || tailscale_says "${a#*:}"
  if [ "${a%%:*}" = 192.168.1.5 ]; then start HAMLIB_BIND=192.168.1.5; else start; fi
  until_status connected || { stop; fail "address ${a%%:*}: $(cat "$run/rig-status" 2>&1) $(cat "$tmp/err")"; }
  [ "$(head -n 1 "$tmp/tcp/${a%%:*}/4532")" = f ] || fail "address ${a%%:*}: not asked there"
  stop
done
grep -qxF 'ask_tcp=${HAMLIB_ASK_TCP:-/dev/tcp}' "$repo/deploy/helpers/hamlib-run.sh" || fail "hamlib-run: asks elsewhere than /dev/tcp"
ok "rig-status: the address asked is the one after -T (Tailscale's or HAMLIB_BIND), else 127.0.0.1"

# --- no radio
reset; saved right; : > "$tmp/keep-never"
start CAT_DEVICE="$tmp/port" HAMLIB_MODEL=2060
until_err 'no radio' || { stop; fail "no radio: not said: $(cat "$tmp/err")"; }
# Asked again and again, said once.
for _ in $(seq 1 $tries); do [ "$(cat "$tmp/keep-n")" -ge 4 ] 2>/dev/null && break; sleep 0.1; done
[ "$(cat "$tmp/keep-n")" -ge 4 ] || { stop; fail "no radio: not asked again"; }
[ "$(grep -c 'no radio: waiting for one' "$tmp/err")" -eq 1 ] || fail "no radio: not said once: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "no radio: started $(log)"
printf '%s=\n' TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL TCI_AUDIO_DEVICE \
  TCI_AUDIO_CHANNEL TCI_DEVICE_NAME CAT_PTT | cmp - "$run/serving" || fail "no radio: serving: $(cat "$run/serving" 2>&1)"
rm -f "$tmp/keep-never"
until_log '^rigctld -m' || { stop; fail "radio found: no rigctld: $(cat "$tmp/err")"; }
cmp -s "$run/serving" "$tmp/keep-out" || fail "radio found: serving: $(cat "$run/serving")"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "radio found: TERM gave exit $rc"
ok "no radio: the record of no radio, said once, nothing started; a radio that appears is served in the same run"

reset; saved right HAMLIB_MODEL=
start
until_err 'no Hamlib model' || { stop; fail "no model: $(cat "$tmp/err")"; }
[ -s "$tmp/log" ] && fail "no model: started $(log)"
grep -qx 'HAMLIB_MODEL=' "$run/serving" && grep -qx 'CAT_DEVICE=' "$run/serving" || fail "no model: serving: $(cat "$run/serving")"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "waiting: TERM gave exit $rc"
ok "a radio with no Hamlib model is waited out, and why is said; TERM while waiting is exit 143"

# --- the port going, rigctld ending, signals
reset; saved right
start
until_log '^rigctld -m' || { stop; fail "unplug: no rigctld: $(cat "$tmp/err")"; }
rm -f "$tmp/port"
until_err "$tmp/port is not there" || { stop; fail "unplug: not waiting: $(cat "$tmp/err")"; }
grep -qx 'rigctld TERM' "$tmp/log" || fail "unplug: rigctld got no TERM: $(log)"
rig_gone || fail "unplug: rigctld is still running"
grep -qx 'CAT_DEVICE=' "$run/serving" || fail "unplug: serving: $(cat "$run/serving")"
kill -0 "$sp" 2>/dev/null || { finish; fail "unplug: it ended (exit $?) instead of waiting"; }
: > "$tmp/port"
until_count '^rigctld -m' 2
[ "$(grep -c '^rigctld -m' "$tmp/log")" -eq 2 ] || fail "plugged back: $(log)"
[ "$(sed -n '4p' "$tmp/log")" = "$rx_call" ] && [ "$(count '^tci-run rx')" -eq 2 ] || fail "plugged back: no return to receive before the second start: $(log)"
stop; rc=$?
[ "$rc" -eq 143 ] || fail "unplug and back: TERM gave exit $rc"
rig_gone || fail "unplug and back: rigctld is still running"
ok "the port gone: rigctld gets TERM and the launcher waits, no exit; served again when it is back"

reset; saved right; : > "$tmp/rig-dies"
start; finish; rc=$?
[ "$rc" -eq 1 ] || fail "rigctld ended by itself: exit $rc"
grep -q 'rigctld ended' "$tmp/err" || fail "rigctld ended: $(cat "$tmp/err")"
cmp -s "$run/serving" "$tmp/keep-out" || fail "rigctld ended: serving (rx reads it): $(cat "$run/serving")"
ok "rigctld ending by itself: exit 1, the serving file kept for rx"

for s in "INT 130" "HUP 129"; do
  reset; saved right
  # A background job of a script ignores INT: a new one that does not.
  env -i PATH="$PATH" LINK705_LIB="$tmp/lib" LINK705_RADIO_FILE="$tmp/radio.json" HAMLIB_RUN_DIR="$run" TCI_WAIT_SECONDS=0.2 HAMLIB_ASK_TCP="$tmp/tcp" \
    TCI_PYTHON="$real_python" TCI_PYDIR="$repo/tci" "$real_python" -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("bash", ["bash", sys.argv[1]])' \
    "$repo/deploy/helpers/hamlib-run.sh" >"$tmp/out" 2>"$tmp/err" & sp=$!
  until_log '^rigctld -m' || { stop; fail "${s% *}: no rigctld: $(cat "$tmp/err")"; }
  kill -"${s% *}" "$sp"; finish; rc=$?
  [ "$rc" -eq "${s#* }" ] || fail "${s% *}: exit $rc"
  rig_gone || fail "${s% *}: rigctld is still running"
done
ok "INT and HUP end rigctld too, exit 130 and 129"

# A stop while rigctld is being started: on the hat it is started through env,
# here one that never gets as far as rigctld.
mkdir -p "$tmp/slow"
printf '#!/bin/bash\necho $$ >> "%s/sleepers"\necho $$ > "%s/rig-pid"\n: > "%s/starting"\nexec sleep 600\n' "$tmp" "$tmp" "$tmp" > "$tmp/slow/env"
chmod 0755 "$tmp/slow/env"
reset; saved right
start PATH="$tmp/slow:$PATH"
for _ in $(seq 1 $tries); do [ -e "$tmp/starting" ] && break; sleep 0.1; done
[ -e "$tmp/starting" ] || { stop; fail "TERM during the start: setup: nothing started"; }
stop; rc=$?
[ "$rc" -eq 143 ] || fail "TERM during the start: exit $rc"
grep -q '^rigctld' "$tmp/log" && fail "TERM during the start: rigctld ran: $(log)"
until_dead "$(cat "$tmp/rig-pid")" || fail "TERM during the start: it is still running"
ok "TERM while rigctld is being started: nothing is left, exit 143"

reset; saved right; : > "$tmp/ts-hang"
start
until_lines "$tmp/ts-pids" 1
[ -s "$tmp/ts-pids" ] || { stop; fail "TERM during the ask: setup: tailscale-bind not asked"; }
stop; rc=$?
[ "$rc" -eq 143 ] || fail "TERM during the ask: exit $rc"
grep -q '^rigctld' "$tmp/log" && fail "TERM during the ask: rigctld started: $(log)"
until_dead $(cat "$tmp/ts-pids") || fail "TERM during the ask: tailscale-bind is still running"
ok "TERM while tailscale-bind hangs: exit 143, no rigctld, the helper killed"

reset; saved right; : > "$tmp/keep-fail"
start; finish; rc=$?
[ "$rc" -eq 1 ] || fail "radio-config fails: exit $rc"
grep -q 'radio-config: it broke' "$tmp/err" || fail "radio-config fails: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "radio-config fails: started $(log)"
ok "a radio that cannot be looked up: exit 1, its message, nothing started"

reset
env -i PATH="$PATH" LINK705_LIB="$tmp/lib" HAMLIB_RUN_DIR="$run" bash "$repo/deploy/helpers/hamlib-run.sh" rx || fail "rx: exit $?"
[ "$(log)" = "tci-run rx TCI_SERVING=$run/serving|" ] || fail "rx: $(log)"
for line in 'lib=${LINK705_LIB:-/usr/local/lib/link705}' 'share=${LINK705_SHARE:-/usr/local/share/link705}' 'run_dir=${HAMLIB_RUN_DIR:-/run/link705-hamlib}'; do
  grep -qxF "$line" "$repo/deploy/helpers/hamlib-run.sh" || fail "hamlib-run: no line $line"
done
ok "hamlib-run rx is tci-run rx with this mode's serving file"

# --- the precheck
# precheck [KEY=VALUE...]: with these in the environment.
precheck() { env -i PATH="$PATH" LINK705_LIB="$tmp/lib" HAMLIB_ENV_FILE="$tmp/hamlib.env" "$@" \
  bash "$repo/deploy/helpers/hamlib-precheck.sh" >"$tmp/out" 2>"$tmp/err"; }
passes() { precheck "$@" || fail "precheck $*: exit $?: $(cat "$tmp/err")"; [ -s "$tmp/err" ] && fail "precheck $*: said: $(cat "$tmp/err")"; }
refuses() { local what=$1; shift; precheck "$@"; local rc=$?; [ "$rc" -eq 1 ] || fail "precheck $*: exit $rc"; grep -q -F -- "$what" "$tmp/err" || fail "precheck $*: $(cat "$tmp/err")"; }
rm -f "$tmp/hamlib.env"
passes
passes HAMLIB_PORT=1 HAMLIB_MAX_TX_SECONDS=1 HAMLIB_BIND=
passes HAMLIB_PORT=65535 HAMLIB_MAX_TX_SECONDS=600 HAMLIB_BIND=192.168.1.5
for v in 0 65536 x 45x32 -1; do refuses HAMLIB_PORT HAMLIB_PORT=$v; done
for v in 0 601 x 1.5; do refuses HAMLIB_MAX_TX_SECONDS HAMLIB_MAX_TX_SECONDS=$v; done
for v in localhost 1.2.3 256.1.1.1 1.2.3.4.5 '::1' ' 1.2.3.4'; do refuses HAMLIB_BIND "HAMLIB_BIND=$v"; done
chmod 0644 "$rigctld"; refuses "$rigctld is not installed"; chmod 0755 "$rigctld"
mv "$rigctld" "$rigctld.off"; refuses "$rigctld is not installed"; mv "$rigctld.off" "$rigctld"
ok "precheck refuses a missing or non-executable rigctld, a port, a limit or an address that is not one, with a reason; else passes, saying nothing"

# Run by hand (set-mode), the settings are not in the environment: the file's.
printf '# HAMLIB_PORT=1\nHAMLIB_PORT=4532\nHAMLIB_BIND=\nHAMLIB_MAX_TX_SECONDS=999\n' > "$tmp/hamlib.env"
refuses HAMLIB_MAX_TX_SECONDS
passes HAMLIB_MAX_TX_SECONDS=180
passes HAMLIB_MAX_TX_SECONDS=010
printf '  HAMLIB_PORT= "4532" \nHAMLIB_BIND=""\nHAMLIB_MAX_TX_SECONDS=\047180\047\n' > "$tmp/hamlib.env"
passes
printf 'HAMLIB_MAX_TX_SECONDS= "601" \n' > "$tmp/hamlib.env"
refuses "HAMLIB_MAX_TX_SECONDS is '601'"
ok "precheck reads the settings file for what the environment does not say"
