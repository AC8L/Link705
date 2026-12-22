#!/usr/bin/env bash
# Tests for deploy/helpers/tci-precheck.sh and tci-run.sh: what the TCI
# server's unit refuses to start without, the return to receive, and the
# launcher's order of start and stop (rigctld before the server, the server
# stopped before rigctld).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
log() { tr '\n' '|' < "$tmp/log"; }

mkdir -p "$tmp/bin" "$tmp/py/link705tci"
: > "$tmp/py/link705tci/__main__.py"
: > "$tmp/rigctld"; chmod 0755 "$tmp/rigctld"
env_file="$tmp/tci.env"
precheck() { TCI_ENV_FILE="$env_file" TCI_RIGCTLD="$tmp/rigctld" TCI_PYDIR="$tmp/py" \
  bash "$repo/deploy/helpers/tci-precheck.sh" 2>"$tmp/err"; }
lab599='CAT_DRIVER=lab599\nCAT_DEVICE=/dev/serial/by-id/usb-x\nCAT_BAUD=9600\nTCI_AUDIO_DEVICE=plughw:CARD=Device,DEV=0\n'
hamlib='CAT_DRIVER=hamlib\nCAT_DEVICE=/dev/serial/by-id/usb-QMX\nCAT_BAUD=115200\nHAMLIB_MODEL=2057\nTCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0\n'

# --- tci-precheck

printf "$lab599" > "$env_file"
precheck || fail "precheck, lab599: exit $?: $(cat "$tmp/err")"
[ -s "$tmp/err" ] && fail "precheck, lab599: said: $(cat "$tmp/err")"
printf "$hamlib" > "$env_file"
precheck || fail "precheck, hamlib: exit $?: $(cat "$tmp/err")"
ok "precheck passes a lab599 radio and a hamlib radio, saying nothing"

rm -f "$env_file"
precheck && fail "precheck, no file: passed"
grep -q 'tci.env is missing' "$tmp/err" || fail "precheck, no file: $(cat "$tmp/err")"
printf 'CAT_DRIVER=\nTCI_PORT=40001\n' > "$env_file"
precheck || fail "precheck, no radio: exit $?: $(cat "$tmp/err")"
[ -s "$tmp/err" ] && fail "precheck, no radio: said: $(cat "$tmp/err")"
printf 'TCI_PORT=40001\n' > "$env_file"
precheck || fail "precheck, no CAT_DRIVER line: exit $?: $(cat "$tmp/err")"
rm -rf "$tmp/py"; printf 'CAT_DRIVER=\n' > "$env_file"
precheck && fail "precheck, no radio, no server: passed"
grep -q 'link705tci is not installed' "$tmp/err" || fail "precheck, no radio, no server: $(cat "$tmp/err")"
mkdir -p "$tmp/py/link705tci"; : > "$tmp/py/link705tci/__main__.py"
printf 'CAT_DRIVER=yaesu\n' > "$env_file"
precheck && fail "precheck, bad driver: passed"
grep -q 'must be lab599 or hamlib' "$tmp/err" || fail "precheck, bad driver: $(cat "$tmp/err")"
ok "precheck refuses with no settings file or an unknown driver; no radio chosen is accepted"

for gone in CAT_DEVICE CAT_BAUD TCI_AUDIO_DEVICE HAMLIB_MODEL; do
  printf "$hamlib" | grep -v "^$gone=" > "$env_file"
  precheck && fail "precheck, no $gone: passed"
done
printf "$hamlib" > "$env_file"; printf 'CAT_BAUD=fast\n' >> "$env_file"
precheck && fail "precheck, a baud that is not a number: passed"
printf "$lab599" | grep -v '^HAMLIB' > "$env_file"
precheck || fail "precheck, lab599 needs no Hamlib model: $(cat "$tmp/err")"
ok "precheck refuses a radio without its port, baud, sound device or (hamlib) model; the last line of a key counts"

printf "$hamlib" > "$env_file"; rm -f "$tmp/rigctld"
precheck && fail "precheck, no rigctld: passed"
grep -q 'libhamlib-utils' "$tmp/err" || fail "precheck, no rigctld: $(cat "$tmp/err")"
printf "$lab599" > "$env_file"
precheck || fail "precheck, lab599 without rigctld: $(cat "$tmp/err")"
: > "$tmp/rigctld"; chmod 0755 "$tmp/rigctld"
rm "$tmp/py/link705tci/__main__.py"
precheck && fail "precheck, no server: passed"
grep -q 'link705tci is not installed' "$tmp/err" || fail "precheck, no server: $(cat "$tmp/err")"
: > "$tmp/py/link705tci/__main__.py"
ok "precheck refuses hamlib without rigctld (lab599 does not need it) and any radio without the server"

# --- tci-run rx

# benchprobe and rigctl log their arguments; they say the port is busy while
# $tmp/busy holds a number above 0, counting it down.
for p in benchprobe rigctl; do
  cat > "$tmp/bin/$p" <<EOF
#!/usr/bin/env bash
echo "$p \$*" >> "$tmp/log"
n=\$(cat "$tmp/busy" 2>/dev/null || echo 0)
if [ "\$n" -gt 0 ]; then echo \$((n - 1)) > "$tmp/busy"; echo "$p: Serial port busy" >&2; exit 1; fi
exit 0
EOF
  chmod 0755 "$tmp/bin/$p"
done
rx() { env -i PATH="$PATH" LINK705_LIB="$repo/deploy/helpers" TCI_SERVING="$tmp/no-serving" "$@" TCI_BENCHPROBE="$tmp/bin/benchprobe" TCI_RIGCTL="$tmp/bin/rigctl" \
  bash "$repo/deploy/helpers/tci-run.sh" rx >"$tmp/out" 2>"$tmp/err"; }

: > "$tmp/log"
rx CAT_DRIVER=lab599 CAT_DEVICE=/dev/x CAT_BAUD=9600 || fail "rx, lab599: exit $?"
[ "$(log)" = "benchprobe cat -port /dev/x -baud 9600 -cmd RX;|" ] || fail "rx, lab599: $(log)"
: > "$tmp/log"
rx CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, hamlib: exit $?"
[ "$(log)" = "rigctl -m 2057 -r /dev/q -s 115200 --set-conf=rts_state=OFF,dtr_state=OFF T 0|" ] || fail "rx, hamlib: $(log)"
: > "$tmp/log"
rx CAT_DRIVER= || fail "rx, no radio: exit $?"
[ -s "$tmp/log" ] && fail "rx, no radio: sent $(log)"
ok "rx: lab599 sends RX; with benchprobe, hamlib sets PTT off with rigctl (lines held off), no radio sends nothing"

mkdir -p "$tmp/run"
printf 'TCI_RADIO=x\nCAT_DRIVER=lab599\nCAT_DEVICE=/dev/served\nCAT_BAUD=9600\nTCI_AUDIO_CHANNEL=left\n' > "$tmp/run/serving"
: > "$tmp/log"
rx TCI_SERVING="$tmp/run/serving" CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, serving file: exit $?"
[ "$(log)" = "benchprobe cat -port /dev/served -baud 9600 -cmd RX;|" ] || fail "rx, serving file: $(log)"
printf 'CAT_DRIVER=\n' > "$tmp/run/serving"; : > "$tmp/log"
rx TCI_SERVING="$tmp/run/serving" CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, empty serving file: exit $?"
[ -s "$tmp/log" ] && fail "rx, empty serving file: sent $(log)"
# A serving file written while waiting (the radio keys empty, or nothing at
# all in it) says nothing was served: nothing is unkeyed, and the environment's
# radio is not used in its place.
for content in 'TCI_RADIO=\nCAT_DRIVER=\nCAT_DEVICE=\nCAT_BAUD=\nHAMLIB_MODEL=\nTCI_PIN=x\n' ''; do
  printf "$content" > "$tmp/run/serving"; : > "$tmp/log"
  rx TCI_SERVING="$tmp/run/serving" CAT_DRIVER=lab599 CAT_DEVICE=/dev/q CAT_BAUD=9600 || fail "rx, waiting serving file: exit $?"
  [ -s "$tmp/log" ] && fail "rx, waiting serving file ($content): sent $(log)"
done
rm -f "$tmp/run/serving"
ok "rx: a serving file with no radio in it unkeys nothing and does not fall back to the environment"
printf 'CAT_DRIVER=lab599; touch %s/pwned\nCAT_DEVICE=/dev/served\n' "$tmp" > "$tmp/run/serving"
rx TCI_SERVING="$tmp/run/serving" CAT_DRIVER=lab599 CAT_DEVICE=/dev/q CAT_BAUD=9600
[ -e "$tmp/pwned" ] && fail "rx: the serving file was run as shell code"
rm -f "$tmp/run/serving" "$tmp/pwned"
ok "rx follows the serving file over the environment (read as KEY=VALUE lines, never run)"

: > "$tmp/log"; echo 2 > "$tmp/busy"
rx CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, busy twice: exit $?"
[ "$(grep -c rigctl "$tmp/log")" -eq 3 ] || fail "rx, busy twice: $(log)"
grep -q 'busy; returned to receive at try 3' "$tmp/err" || fail "rx, busy twice: $(cat "$tmp/err")"
: > "$tmp/log"; echo 99 > "$tmp/busy"
rx CAT_DRIVER=lab599 CAT_DEVICE=/dev/x CAT_BAUD=9600 && fail "rx, always busy: exit 0"
[ "$(grep -c benchprobe "$tmp/log")" -eq 11 ] || fail "rx, always busy: $(grep -c benchprobe "$tmp/log") tries"
grep -q 'could not be returned to receive' "$tmp/err" || fail "rx, always busy: $(cat "$tmp/err")"
rm -f "$tmp/busy"
ok "rx: a busy port is tried again every 0.5 s, 11 tries at most, and a failure is said"

# --- tci-run (serve)

# The server: logs how it was started and a TERM, then ends 0; or ends at
# once with exit 3 when $tmp/server-dies exists.
# Called as python3 -I -c ... keep ..., it is the detector: it counts its calls
# in keep-n, keeps the arguments of the first in keep-args, says exit 3 (no
# radio) while keep-never exists or before call number keep-from, exit 1 while
# keep-fail exists, else prints keep-out.
cat > "$tmp/bin/python3" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -I ]; then
  n=\$(( \$(cat "$tmp/keep-n" 2>/dev/null || echo 0) + 1 )); echo \$n > "$tmp/keep-n"
  [ \$n -ne 1 ] || echo "\$*" > "$tmp/keep-args"
  [ -e "$tmp/keep-fail" ] && exit 1
  [ -e "$tmp/keep-never" ] && exit 3
  [ \$n -ge \$(cat "$tmp/keep-from" 2>/dev/null || echo 1) ] || exit 3
  [ -e "$tmp/keep-slow" ] && sleep 1
  cat "$tmp/keep-out"; exit 0
fi
echo "server \$* PYTHONPATH=\$PYTHONPATH CAT_DRIVER=\$CAT_DRIVER CHANNEL=\$TCI_AUDIO_CHANNEL" >> "$tmp/log"
[ -e "$tmp/server-dies" ] && exit 3
trap 'echo "server TERM" >> "$tmp/log"; sleep 0.3; echo "server gone" >> "$tmp/log"; exit 0' TERM
while :; do sleep 0.1; done
EOF
# rigctld: listens on its -t port and logs; on TERM logs and ends. It ends
# by itself after 0.5 s when $tmp/rig-dies exists, and never listens when
# $tmp/rig-mute exists.
cat > "$tmp/bin/rigctld.py" <<'EOF'
import os, signal, socket, sys, time
tmp = os.environ["T"]
args = sys.argv[1:]
open(tmp + "/log", "a").write("rigctld " + " ".join(args) + "\n")
def term(*_):
    open(tmp + "/log", "a").write("rigctld TERM\n")
    sys.exit(0)
signal.signal(signal.SIGTERM, term)
if not os.path.exists(tmp + "/rig-mute"):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", int(args[args.index("-t") + 1])))
    s.listen(5)
end = time.time() + (0.5 if os.path.exists(tmp + "/rig-dies") else 60)
while time.time() < end:
    time.sleep(0.05)
sys.exit(7)
EOF
printf '#!/bin/sh\nT="%s" exec python3 "%s/bin/rigctld.py" "$@"\n' "$tmp" "$tmp" > "$tmp/bin/rigctld"
chmod 0755 "$tmp/bin/python3" "$tmp/bin/rigctld"
: > "$tmp/port"
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

# serve KEY=VALUE...: the launcher with these in its environment. Unless
# keep-fixed exists, the detector answers with the same radio keys. keep-from,
# keep-never and keep-fail are set before serve (see the fake detector).
serve() {
  rm -f "$tmp/keep-n" "$tmp/keep-args"
  [ -e "$tmp/keep-fixed" ] || printf '%s\n' "$@" | grep -E '^(CAT_|HAMLIB_|TCI_AUDIO)' > "$tmp/keep-out"
  rm -f "$tmp/run/serving"
  env -i PATH="$PATH" LINK705_LIB="$repo/deploy/helpers" TCI_SERVING="$tmp/run/serving" TCI_WAIT_SECONDS=0.2 "$@" TCI_PYTHON="$tmp/bin/python3" TCI_RIGCTLD="$tmp/bin/rigctld" \
  TCI_ENV_FILE="$tmp/tci.env" \
  TCI_PYDIR="$tmp/py" TCI_RIG_TRIES=10 bash "$repo/deploy/helpers/tci-run.sh" >"$tmp/out" 2>"$tmp/err" & sp=$!
}
until_log() { for _ in $(seq 1 50); do grep -q "$1" "$tmp/log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
# finish: the launcher's exit, once it has ended; one still running after 6
# seconds is killed (with what it started) and is exit 99.
finish() {
  for _ in $(seq 1 60); do kill -0 "$sp" 2>/dev/null || { wait "$sp"; return; }; sleep 0.1; done
  pkill -KILL -P "$sp" 2>/dev/null; kill -KILL "$sp" 2>/dev/null; pkill -f "$tmp/bin" 2>/dev/null
  wait "$sp" 2>/dev/null; return 99
}

: > "$tmp/log"
serve CAT_DRIVER=lab599 CAT_DEVICE="$tmp/port" CAT_BAUD=9600
until_log '^server' || fail "serve, lab599: no server: $(log)"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, lab599: TERM gave exit $rc"
[ "$(log)" = "server -m link705tci PYTHONPATH=$tmp/py CAT_DRIVER=lab599 CHANNEL=|server TERM|server gone|" ] || fail "serve, lab599: $(log)"
ok "serve, lab599: the server alone, from its directory with the settings; TERM stops it and is exit 143"

: > "$tmp/log"; rp=$(free_port)
serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
until_log '^server' || fail "serve, hamlib: no server: $(log) $(cat "$tmp/err")"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, hamlib: TERM gave exit $rc"
[ "$(log)" = "rigctld -m 2057 -r $tmp/port -s 115200 -T 127.0.0.1 -t $rp --set-conf=rts_state=OFF,dtr_state=OFF|server -m link705tci PYTHONPATH=$tmp/py CAT_DRIVER=hamlib CHANNEL=|server TERM|server gone|rigctld TERM|" ] || fail "serve, hamlib: $(log)"
ok "serve, hamlib: rigctld on localhost first, the server once its port answers; on TERM the server goes before rigctld"

: > "$tmp/log"; rp=$(free_port); : > "$tmp/rig-dies"
serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?
rm -f "$tmp/rig-dies"
[ "$rc" -eq 1 ] || fail "serve, rigctld dies: exit $rc"
grep -q 'rigctld ended' "$tmp/err" || fail "serve, rigctld dies: $(cat "$tmp/err")"
grep -q '^server gone' "$tmp/log" || fail "serve, rigctld dies: the server was not stopped: $(log)"
ok "serve: rigctld ending stops the server, exit 1"

: > "$tmp/log"; rp=$(free_port); : > "$tmp/server-dies"
serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?
rm -f "$tmp/server-dies"
[ "$rc" -eq 3 ] || fail "serve, the server dies: exit $rc"
grep -q '^rigctld TERM' "$tmp/log" || fail "serve, the server dies: rigctld left running: $(log)"
ok "serve: the server ending stops rigctld, with the server's exit"

: > "$tmp/log"; rp=$(free_port); : > "$tmp/rig-mute"
serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?
rm -f "$tmp/rig-mute"
[ "$rc" -eq 1 ] || fail "serve, rigctld mute: exit $rc"
grep -q 'did not answer' "$tmp/err" || fail "serve, rigctld mute: $(cat "$tmp/err")"
grep -q '^server' "$tmp/log" && fail "serve, rigctld mute: the server was started: $(log)"
grep -q '^rigctld TERM' "$tmp/log" || fail "serve, rigctld mute: rigctld left running: $(log)"
ok "serve: a rigctld whose port never answers is stopped, the server never started, exit 1"

# --- keep, wait, pick up, serving file, port watch

# keep_says FILE: the detector answers with these lines from now on.
keep_says() { cp "$1" "$tmp/keep-out"; : > "$tmp/keep-fixed"; }
keep_reset() { rm -f "$tmp/keep-fixed" "$tmp/keep-from" "$tmp/keep-never" "$tmp/keep-fail"; }
printf 'TCI_RADIO=tx500mp@x\nCAT_DRIVER=lab599\nCAT_DEVICE=%s\nCAT_BAUD=9600\nTCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0\nTCI_AUDIO_CHANNEL=left\n' "$tmp/port" > "$tmp/kept"

: > "$tmp/log"; keep_says "$tmp/kept"
serve
until_log '^server' || fail "serve, saved radio: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, saved radio: serving file: $(cat "$tmp/run/serving" 2>&1)"
grep -q 'CAT_DRIVER=lab599 CHANNEL=left' "$tmp/log" || fail "serve, saved radio: $(log)"
case "$(cat "$tmp/keep-args")" in "-I -c "*" $tmp/py keep --saved $tmp/tci.env --radios "*) ;; *) fail "serve, saved radio: detector called as: $(cat "$tmp/keep-args")" ;; esac
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, saved radio: TERM gave exit $rc"
ok "serve: the detector's keep lines are served, written to the serving file, and the audio channel reaches the server"

# With no radio: waits, says so once, asks again, serves when it answers on call 3.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; echo 3 > "$tmp/keep-from"
serve
until_log '^server' || fail "serve, wait: no server: $(log) $(cat "$tmp/err")"
[ "$(cat "$tmp/keep-n")" -eq 3 ] || fail "serve, wait: detector called $(cat "$tmp/keep-n") times"
[ "$(grep -c 'no radio: waiting for one' "$tmp/err")" -eq 1 ] || fail "serve, wait: $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, wait: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, wait: TERM gave exit $rc"
ok "serve: with no radio it waits (saying so once), asks again, and serves when one is found"

# While it waits the serving file exists with the radio keys empty (the pin
# kept), so the pages say no radio is served; a radio picked up replaces it.
: > "$tmp/log"; keep_reset; : > "$tmp/keep-never"; serve TCI_PIN=qmx@/dev/x
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; sleep 0.1; done
for k in TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL TCI_AUDIO_DEVICE TCI_AUDIO_CHANNEL TCI_FOUND_HOW; do
  grep -qx "$k=" "$tmp/run/serving" 2>/dev/null || fail "serve, waiting: no empty $k in $(cat "$tmp/run/serving" 2>&1)"
done
grep -qx 'TCI_PIN=qmx@/dev/x' "$tmp/run/serving" || fail "serve, waiting: pin not kept in $(cat "$tmp/run/serving")"
grep -qv '=' "$tmp/run/serving" && fail "serve, waiting: a line that is no KEY=VALUE in $(od -c "$tmp/run/serving" | tail -3)"
[ -s "$tmp/log" ] && fail "serve, waiting: started $(log)"
rm -f "$tmp/keep-never"; keep_says "$tmp/kept"
until_log '^server' || fail "serve, waiting then pickup: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, pickup: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; keep_reset
ok "serve: while waiting the serving file names no radio; picking one up rewrites it with that radio"

# Before the detector has answered, no "no radio" record is written: the pages
# fall back to tci.env (just written by detection) instead of saying no radio.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; : > "$tmp/keep-slow"
serve
sleep 0.5
[ -e "$tmp/run/serving" ] && fail "serve, detector still deciding: serving file already says $(tr '\n' ' ' < "$tmp/run/serving")"
until_log '^server' || fail "serve, slow detector: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, slow detector: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; rm -f "$tmp/keep-slow"; keep_reset
ok "serve: no record of no radio is written while the detector is still deciding"

# The same while waiting, with a serving file that cannot be written: exit 1.
: > "$tmp/log"; keep_reset; : > "$tmp/keep-never"; : > "$tmp/not-a-dir"
serve TCI_SERVING="$tmp/not-a-dir/serving"
finish; rc=$?
keep_reset
[ "$rc" -eq 1 ] || fail "serve, waiting, serving unwritable: exit $rc"
grep -q 'could not write' "$tmp/err" || fail "serve, waiting, serving unwritable: $(cat "$tmp/err")"
ok "serve: waiting with a serving file that cannot be written is exit 1"

# A signal while waiting ends it at once (143, 129), nothing started. (INT is
# not tried: a background job of a script ignores it from the start.)
for sig in TERM:143 HUP:129; do
  : > "$tmp/log"; keep_reset; : > "$tmp/keep-never"; serve
  for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; sleep 0.1; done
  t0=$SECONDS; kill -"${sig%%:*}" "$sp"; finish; rc=$?
  [ "$rc" -eq "${sig##*:}" ] || fail "serve, wait, ${sig%%:*}: exit $rc"
  [ $((SECONDS - t0)) -le 2 ] || fail "serve, wait, ${sig%%:*}: took $((SECONDS - t0)) s"
  [ -s "$tmp/log" ] && fail "serve, wait, ${sig%%:*}: started $(log)"
done
ok "serve: TERM or HUP while waiting for a radio ends it within 2 s with 143 or 129, starting nothing"

: > "$tmp/log"; keep_reset; : > "$tmp/keep-fail"; serve
finish; rc=$?
[ "$rc" -eq 1 ] || fail "serve, the detector fails: exit $rc"
[ -s "$tmp/log" ] && fail "serve, the detector fails: started $(log)"
ok "serve: a failing detector is exit 1, nothing started"

# The served USB radio is unplugged: server, then rigctld, stopped; no exit (a
# restart would show TCI as failed): back to waiting, "no radio" on record,
# and the radio served again when it is back.
: > "$tmp/log"; keep_reset; rp=$(free_port); : > "$tmp/gone-port"
printf 'TCI_RADIO=qmx@x\nCAT_DRIVER=hamlib\nCAT_DEVICE=%s\nCAT_BAUD=115200\nHAMLIB_MODEL=2057\n' "$tmp/gone-port" > "$tmp/gone.kept"
keep_says "$tmp/gone.kept"; serve RIGCTLD_PORT="$rp"
until_log '^server' || fail "serve, port gone: no server: $(log) $(cat "$tmp/err")"
: > "$tmp/keep-never"; rm -f "$tmp/gone-port"
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; sleep 0.1; done
kill -0 "$sp" 2>/dev/null || { finish; fail "serve, port gone: it ended (exit $?) instead of waiting"; }
[ "$(grep -c "the radio's port is gone: stopping" "$tmp/err")" -eq 1 ] || fail "serve, port gone: $(cat "$tmp/err")"
grep -q 'waiting for one' "$tmp/err" || fail "serve, port gone: not waiting: $(cat "$tmp/err")"
case "$(log)" in *"server TERM|server gone|rigctld TERM|") ;; *) fail "serve, port gone: $(log)" ;; esac
grep -qx 'CAT_DEVICE=' "$tmp/run/serving" || fail "serve, port gone: serving file still says $(tr '\n' ' ' < "$tmp/run/serving")"
: > "$tmp/gone-port"; rm -f "$tmp/keep-never"
for _ in $(seq 1 50); do [ "$(grep -c '^server -m' "$tmp/log")" -ge 2 ] && break; sleep 0.1; done
[ "$(grep -c '^server -m' "$tmp/log")" -eq 2 ] || fail "serve, port back: not served again: $(log)"
[ "$(grep -c '^rigctld -m' "$tmp/log")" -eq 2 ] || fail "serve, port back: rigctld not started again: $(log)"
cmp -s "$tmp/run/serving" "$tmp/gone.kept" || fail "serve, port back: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; rc=$?
keep_reset
[ "$rc" -eq 143 ] || fail "serve, port gone and back: TERM gave exit $rc"
ok "serve: a served radio whose port vanishes stops the server, then rigctld, and waits (no exit); it is served again when it is back"

# The port goes and rigctld ends because of it before the port check (every 5
# s here) has looked: that too is the radio unplugged, back to waiting, no exit.
: > "$tmp/log"; keep_reset; rp=$(free_port); rm -f "$tmp/gone-port"; : > "$tmp/rig-dies"
keep_says "$tmp/gone.kept"; serve RIGCTLD_PORT="$rp" TCI_WAIT_SECONDS=5
until_log '^rigctld -m' || fail "serve, rigctld ends, port gone: no rigctld: $(log) $(cat "$tmp/err")"
: > "$tmp/keep-never"; rm -f "$tmp/rig-dies"
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; kill -0 "$sp" 2>/dev/null || break; sleep 0.1; done
kill -0 "$sp" 2>/dev/null || { finish; fail "serve, rigctld ends, port gone: it ended (exit $?) instead of waiting: $(cat "$tmp/err")"; }
grep -q 'waiting for one' "$tmp/err" || fail "serve, rigctld ends, port gone: not waiting: $(cat "$tmp/err")"
kill -TERM "$sp"; finish; rc=$?; keep_reset
[ "$rc" -eq 143 ] || fail "serve, rigctld ends, port gone: TERM gave exit $rc"
ok "serve: rigctld ending because the radio's port went is the radio unplugged too: back to waiting, no exit"

# A stop kills the whole process group, the detector too, while it runs: 143.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; : > "$tmp/keep-slow"
set -m; serve; set +m
sleep 0.4; kill -TERM -- "-$sp"; finish; rc=$?
rm -f "$tmp/keep-slow"; keep_reset
[ "$rc" -eq 143 ] || fail "serve, group TERM during detection: exit $rc"
grep -q 'detector failed' "$tmp/err" && fail "serve, group TERM during detection: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "serve, group TERM during detection: started $(log)"
ok "serve: a stop that kills the detector with the launcher is exit 143, not a failure"

# The serving file cannot be written: nothing is started, exit 1, no leftover.
: > "$tmp/log"; keep_says "$tmp/kept"; : > "$tmp/not-a-dir"
serve TCI_SERVING="$tmp/not-a-dir/serving"
finish; rc=$?
keep_reset
[ "$rc" -eq 1 ] || fail "serve, serving unwritable: exit $rc"
grep -q 'could not write' "$tmp/err" || fail "serve, serving unwritable: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "serve, serving unwritable: started $(log)"
ok "serve: a serving file that cannot be written starts nothing, exit 1"

LINK705_LIB="$repo/deploy/helpers" bash "$repo/deploy/helpers/tci-run.sh" bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail "bad word: not exit 2"
ok "tci-run with an unknown word: exit 2"
