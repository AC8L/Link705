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

mkdir -p "$tmp/bin" "$tmp/lib/hamlib" "$tmp/py/link705tci"
: > "$tmp/py/link705tci/__main__.py"
cp "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"
radio_file="$tmp/radio.json"
# radio-config, called as radio-config env FILE --radios DIR: it counts its
# calls in keep-n, keeps the arguments of the first in keep-args, says exit 3
# (no radio, the reason on stderr) while keep-never exists or before call
# number keep-from, exit 1 while keep-fail exists, else prints keep-out.
cat > "$tmp/lib/radio-config" <<EOF
#!/usr/bin/env bash
n=\$(( \$(cat "$tmp/keep-n" 2>/dev/null || echo 0) + 1 )); echo \$n > "$tmp/keep-n"
[ \$n -ne 1 ] || echo "\$*" > "$tmp/keep-args"
[ -e "$tmp/keep-fail" ] && { echo "radio-config: it broke" >&2; exit 1; }
[ -e "$tmp/keep-never" ] && { echo "no radio set" >&2; exit 3; }
[ \$n -ge \$(cat "$tmp/keep-from" 2>/dev/null || echo 1) ] || { echo "no radio set" >&2; exit 3; }
[ -e "$tmp/keep-slow" ] && sleep 1
[ -e "$tmp/keep-noise" ] && printf 'a warning\nCAT_DEVICE=/dev/noise\n' >&2
cat "$tmp/keep-out"
EOF
chmod 0755 "$tmp/lib/radio-config"
keep_reset() { rm -f "$tmp/keep-fixed" "$tmp/keep-from" "$tmp/keep-never" "$tmp/keep-fail" "$tmp/keep-n" "$tmp/keep-args"; }
env_file="$tmp/tci.env"
rigctld="$tmp/lib/hamlib/rigctld"
: > "$rigctld"; chmod 0755 "$rigctld"
precheck() { env -i PATH="$PATH" LINK705_LIB="$tmp/lib" LINK705_RADIO_FILE="$radio_file" TCI_RADIOS="$tmp/radios" \
  TCI_ENV_FILE="$env_file" TCI_PYDIR="$tmp/py" \
  bash "$repo/deploy/helpers/tci-precheck.sh" 2>"$tmp/err"; }
lab599='CAT_DRIVER=lab599\nCAT_DEVICE=/dev/serial/by-id/usb-x\nCAT_BAUD=9600\nHAMLIB_MODEL=2060\nCAT_PTT=RIG\n'
hamlib='CAT_DRIVER=hamlib\nCAT_DEVICE=/dev/serial/by-id/usb-QMX\nCAT_BAUD=115200\nHAMLIB_MODEL=2057\nCAT_PTT=RIG\n'

# --- tci-precheck

printf 'TCI_PORT=40001\n' > "$env_file"
for radio in "$lab599" "$hamlib"; do
  keep_reset; printf "$radio" > "$tmp/keep-out"
  precheck || fail "precheck, $radio: exit $?: $(cat "$tmp/err")"
  [ -s "$tmp/err" ] && fail "precheck, $radio: said: $(cat "$tmp/err")"
done
[ "$(cat "$tmp/keep-args")" = "env $radio_file --radios $tmp/radios" ] || fail "precheck: radio-config called as: $(cat "$tmp/keep-args")"
keep_reset; : > "$tmp/keep-never"
precheck || fail "precheck, no radio: exit $?: $(cat "$tmp/err")"
[ -s "$tmp/err" ] && fail "precheck, no radio: said: $(cat "$tmp/err")"
ok "precheck passes a lab599 radio, a hamlib radio and no radio saved, saying nothing; the saved radio's port need not be there"

# Radio keys left in tci.env are not looked at, whatever they say.
printf 'CAT_DRIVER=yaesu\nCAT_BAUD=fast\n' > "$env_file"
precheck || fail "precheck, radio keys in tci.env: exit $?: $(cat "$tmp/err")"
printf 'CAT_DRIVER=hamlib\n' > "$env_file"; mv "$rigctld" "$rigctld.off"
precheck || fail "precheck, hamlib in tci.env, no radio saved, no rigctld: exit $?: $(cat "$tmp/err")"
mv "$rigctld.off" "$rigctld"
ok "precheck does not look for a radio in tci.env"

rm -f "$env_file"
precheck && fail "precheck, no file: passed"
grep -q 'tci.env is missing' "$tmp/err" || fail "precheck, no file: $(cat "$tmp/err")"
: > "$env_file"
rm "$tmp/py/link705tci/__main__.py"
precheck && fail "precheck, no server: passed"
grep -q 'link705tci is not installed' "$tmp/err" || fail "precheck, no server: $(cat "$tmp/err")"
: > "$tmp/py/link705tci/__main__.py"
keep_reset; : > "$tmp/keep-fail"
precheck && fail "precheck, radio-config fails: passed"
grep -q 'radio-config: it broke' "$tmp/err" || fail "precheck, radio-config fails: $(cat "$tmp/err")"
ok "precheck refuses without the settings file, without the server, and when the saved radio cannot be looked up"

keep_reset; rm -f "$rigctld"; printf "$hamlib" > "$tmp/keep-out"
precheck && fail "precheck, no rigctld: passed"
grep -q -F "$rigctld is not installed" "$tmp/err" || fail "precheck, no rigctld: $(cat "$tmp/err")"
printf "$lab599" > "$tmp/keep-out"
precheck || fail "precheck, lab599 without rigctld: $(cat "$tmp/err")"
grep -qxF 'lib="${LINK705_LIB:-/usr/local/lib/link705}"' "$repo/deploy/helpers/tci-precheck.sh" || fail "precheck: the default folder is not /usr/local/lib/link705"
ok "precheck refuses a saved hamlib radio without the card's own rigctld (lab599 does not need it)"

# --- tci-run rx

# benchprobe and rigctl log their arguments; they say the port is busy while
# $tmp/busy holds a number above 0, counting it down.
ln -s "$tmp/bin/rigctl" "$tmp/lib/hamlib/rigctl"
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
# The PTT arguments come from the real link705tci.ptt: the fake python3 (also
# the server, below) hands that call on. -I is how the detector was called;
# nothing calls it now.
real_python=$(command -v python3)
cat > "$tmp/bin/python3" <<EOF
#!/usr/bin/env bash
if [ "\${1:-} \${2:-}" = "-m link705tci.ptt" ]; then
  [ -e "$tmp/ptt-fails" ] && { echo "ptt broke" >&2; exit 1; }
  shift 2; PYTHONPATH="$repo/tci" exec "$real_python" -m link705tci.ptt "\$@"
fi
if [ "\${1:-}" = -I ]; then echo "python3 \$*" >> "$tmp/log"; exit 9; fi
echo "server \$* PYTHONPATH=\$PYTHONPATH CAT_DRIVER=\$CAT_DRIVER CHANNEL=\$TCI_AUDIO_CHANNEL\${CAT_PTT:+ PTT=\$CAT_PTT}" >> "$tmp/log"
# The radio's status file, as the server keeps it: noted here is its path and
# whether one was there already; it is written at the start and once more on
# the way out.
status=\${TCI_RIG_STATUS:-}
[ -e "\$status" ] && was=there || was=none
echo "\$status \$was" >> "$tmp/rig-status-seen"
[ -z "\$status" ] || echo connected > "\$status"
[ -e "$tmp/server-dies" ] && exit 3
# A server that handles no signal: it is gone at once. With server-stays it is
# the usual one.
[ -e "$tmp/at-once" ] && { echo \$\$ > "$tmp/server-pid"; [ -e "$tmp/server-stays" ] || exec sleep 60; }
printf '%s\\n' "\${TCI_AUDIO_DEVICE:-}" > "$tmp/server-audio"
trap 'echo "server TERM" >> "$tmp/log"; sleep 0.3; [ -z "\$status" ] || echo connected > "\$status"; echo "server gone" >> "$tmp/log"; exit 0' TERM
while :; do sleep 0.1; done
EOF
chmod 0755 "$tmp/bin/python3"
: > "$tmp/port"
off=--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF

# rx KEY=VALUE...: the return to receive with these in the environment. The
# radio is the serving file's, else the one saved (keep-out, or none while
# keep-never exists), never the environment's.
rx() { : > "$tmp/log"; env -i PATH="$PATH" LINK705_LIB="$tmp/lib" LINK705_RADIO_FILE="$radio_file" TCI_RADIOS="$tmp/radios" \
  TCI_SERVING="$tmp/no-serving" "$@" TCI_BENCHPROBE="$tmp/bin/benchprobe" TCI_PYTHON="$tmp/bin/python3" TCI_PYDIR="$tmp/py" \
  bash "$repo/deploy/helpers/tci-run.sh" rx >"$tmp/out" 2>"$tmp/err"; }
# saved KEY=VALUE...: the radio saved.
saved() { keep_reset; printf '%s\n' "$@" > "$tmp/keep-out"; }
env_radio="CAT_DRIVER=lab599 CAT_DEVICE=/dev/left CAT_BAUD=4800 HAMLIB_MODEL=2060 CAT_PTT=DTR"

saved CAT_DRIVER=lab599 CAT_DEVICE="$tmp/port" CAT_BAUD=9600 HAMLIB_MODEL=2060 CAT_PTT=RIG
rx || fail "rx, lab599: exit $?"
[ "$(log)" = "benchprobe cat -port $tmp/port -baud 9600 -cmd RX;|" ] || fail "rx, lab599: $(log)"
[ "$(cat "$tmp/keep-args")" = "env $radio_file --radios $tmp/radios" ] || fail "rx: radio-config called as: $(cat "$tmp/keep-args")"
saved CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 CAT_PTT=RIG
rx $env_radio || fail "rx, hamlib: exit $?"
[ "$(log)" = "rigctl -m 2057 -r $tmp/port -s 115200 $off T 0|" ] || fail "rx, hamlib: $(log)"
saved CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=38400 HAMLIB_MODEL=3073 CAT_PTT=DTR
rx || fail "rx, saved DTR: exit $?"
[ "$(log)" = "rigctl -m 3073 -r $tmp/port -s 38400 -p $tmp/port -P DTR --set-conf=serial_handshake=None,rts_state=OFF T 0|" ] || fail "rx, saved DTR: $(log)"
ok "rx with nothing on record returns the saved radio: lab599 sends RX; with benchprobe, hamlib sets PTT off with rigctl by the saved method"

keep_reset; : > "$tmp/keep-never"
rx $env_radio || fail "rx, no radio: exit $?"
[ -s "$tmp/log" ] && fail "rx, no radio: sent $(log)"
saved CAT_DRIVER=lab599 CAT_DEVICE="$tmp/unplugged" CAT_BAUD=9600
rx $env_radio || fail "rx, saved port unplugged: exit $?"
[ -s "$tmp/log" ] && fail "rx, saved port unplugged: sent $(log)"
keep_reset; : > "$tmp/keep-fail"
rx $env_radio && fail "rx, radio-config fails: exit 0"
[ -s "$tmp/log" ] && fail "rx, radio-config fails: sent $(log)"
grep -q 'radio-config: it broke' "$tmp/err" || fail "rx, radio-config fails: $(cat "$tmp/err")"
keep_reset; : > "$tmp/keep-never"
ok "rx with nothing on record sends nothing when no radio is saved or its port is not there; radio keys in the environment are not a radio"

mkdir -p "$tmp/run"
printf 'TCI_RADIO=x\nCAT_DRIVER=lab599\nCAT_DEVICE=/dev/served\nCAT_BAUD=9600\nTCI_AUDIO_CHANNEL=left\n' > "$tmp/run/serving"
: > "$tmp/log"
rx TCI_SERVING="$tmp/run/serving" CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, serving file: exit $?"
[ "$(log)" = "benchprobe cat -port /dev/served -baud 9600 -cmd RX;|" ] || fail "rx, serving file: $(log)"
printf 'CAT_DRIVER=\n' > "$tmp/run/serving"
rx TCI_SERVING="$tmp/run/serving" CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, empty serving file: exit $?"
[ -s "$tmp/log" ] && fail "rx, empty serving file: sent $(log)"
# A serving file written while waiting (the radio keys empty, or nothing at
# all in it) says nothing was served: nothing is unkeyed, and the environment's
# radio is not used in its place.
for content in 'TCI_RADIO=\nCAT_DRIVER=\nCAT_DEVICE=\nCAT_BAUD=\nHAMLIB_MODEL=\n' ''; do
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

# The record's PTT method is the one the radio was served with: it is returned
# to receive by that one, whatever the environment or the saved radio says now.
# served_rx WHAT WANT KEY=VALUE...: rx with this record sends WANT.
served_rx() {
  local what=$1 want=$2; shift 2
  printf '%s\n' "$@" > "$tmp/run/serving"
  saved CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=9600 HAMLIB_MODEL=1 CAT_PTT=DTR
  rx TCI_SERVING="$tmp/run/serving" $env_radio || fail "rx, served, $what: exit $?: $(cat "$tmp/err")"
  [ "$(log)" = "$want" ] || fail "rx, served, $what: sent '$(log)', not '$want'"
  [ -s "$tmp/err" ] && fail "rx, served, $what: said: $(cat "$tmp/err")"
}
ham="CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=38400"
rigctl_q() { echo "rigctl -m $1 -r /dev/q -s 38400 $2 T 0|"; }
served_rx RIG "$(rigctl_q 3073 "$off")" $ham HAMLIB_MODEL=3073 CAT_PTT=RIG
served_rx RTS "$(rigctl_q 3073 "-p /dev/q -P RTS --set-conf=serial_handshake=None,dtr_state=OFF")" $ham HAMLIB_MODEL=3073 CAT_PTT=RTS
served_rx DTR "$(rigctl_q 3073 "-p /dev/q -P DTR --set-conf=serial_handshake=None,rts_state=OFF")" $ham HAMLIB_MODEL=3073 CAT_PTT=DTR
served_rx NONE "" $ham HAMLIB_MODEL=3073 CAT_PTT=NONE
served_rx "empty CAT_PTT" "$(rigctl_q 3073 "$off")" $ham HAMLIB_MODEL=3073 CAT_PTT=
served_rx "no CAT_PTT" "$(rigctl_q 3073 "$off")" $ham HAMLIB_MODEL=3073
for m in RIG RTS DTR NONE; do
  served_rx "2050 $m" "$(rigctl_q 2050 "$off")" $ham HAMLIB_MODEL=2050 CAT_PTT=$m
  served_rx "2060 $m" "$(rigctl_q 2060 "$off")" $ham HAMLIB_MODEL=2060 CAT_PTT=$m
  served_rx "lab599 $m" "benchprobe cat -port /dev/q -baud 9600 -cmd RX;|" CAT_DRIVER=lab599 CAT_DEVICE=/dev/q CAT_BAUD=9600 HAMLIB_MODEL=2060 CAT_PTT=$m
done
ok "rx returns the served radio by the record's CAT_PTT (none or empty is RIG, NONE sends nothing), the Lab599 radios always by CAT"

# The arguments cannot be worked out: the return to receive is still tried,
# with both lines off and by CAT, and it is said.
: > "$tmp/ptt-fails"
printf '%s\n' $ham HAMLIB_MODEL=3073 CAT_PTT=RTS > "$tmp/run/serving"
rx TCI_SERVING="$tmp/run/serving" || fail "rx, link705tci.ptt fails: exit $?"
rm -f "$tmp/ptt-fails" "$tmp/run/serving"
[ "$(log)" = "$(rigctl_q 3073 "$off")" ] || fail "rx, link705tci.ptt fails: $(log)"
grep -q 'PTT method' "$tmp/err" || fail "rx, link705tci.ptt fails: not said: $(cat "$tmp/err")"
ok "rx: when the PTT arguments cannot be had, both lines are held off and PTT off is sent by CAT all the same"

: > "$tmp/log"; echo 2 > "$tmp/busy"
saved CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 CAT_PTT=RIG
rx || fail "rx, busy twice: exit $?"
[ "$(grep -c rigctl "$tmp/log")" -eq 3 ] || fail "rx, busy twice: $(log)"
grep -q 'busy; returned to receive at try 3' "$tmp/err" || fail "rx, busy twice: $(cat "$tmp/err")"
: > "$tmp/log"; echo 99 > "$tmp/busy"
saved CAT_DRIVER=lab599 CAT_DEVICE="$tmp/port" CAT_BAUD=9600
rx && fail "rx, always busy: exit 0"
[ "$(grep -c benchprobe "$tmp/log")" -eq 11 ] || fail "rx, always busy: $(grep -c benchprobe "$tmp/log") tries"
grep -q 'could not be returned to receive' "$tmp/err" || fail "rx, always busy: $(cat "$tmp/err")"
rm -f "$tmp/busy"
ok "rx: a busy port is tried again every 0.5 s, 11 tries at most, and a failure is said"

# --- tci-run (serve)

# The server: logs how it was started and a TERM, then ends 0; or ends at
# once with exit 3 when $tmp/server-dies exists.
# It is the fake python3 made for rx above.
# rigctld: listens on its -t port and logs; on TERM logs and ends. It ends
# by itself after 0.5 s when $tmp/rig-dies exists, and never listens when
# $tmp/rig-mute exists. While $tmp/at-once exists it becomes a sleep
# that holds the port: a signal ends it at once.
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
    if os.path.exists(tmp + "/at-once"):
        open(tmp + "/rig-pid", "w").write(str(os.getpid()) + "\n")
        signal.signal(signal.SIGTERM, signal.SIG_DFL)
        s.set_inheritable(True)
        os.execvp("sleep", ["sleep", "60"])
end = time.time() + (0.5 if os.path.exists(tmp + "/rig-dies") else 60)
while time.time() < end:
    time.sleep(0.05)
sys.exit(7)
EOF
printf '#!/bin/sh\nT="%s" exec python3 "%s/bin/rigctld.py" "$@"\n' "$tmp" "$tmp" > "$rigctld"
chmod 0755 "$rigctld"
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

# serve KEY=VALUE...: the launcher with these in its environment. Unless
# keep-fixed exists, radio-config answers with the same radio keys. keep-from,
# keep-never and keep-fail are set before serve (see the fake radio-config).
serve() {
  rm -f "$tmp/keep-n" "$tmp/keep-args"
  [ -e "$tmp/keep-fixed" ] || printf '%s\n' "$@" | grep -E '^(CAT_|HAMLIB_|TCI_AUDIO)' > "$tmp/keep-out"
  rm -f "$tmp/run/serving"
  env -i PATH="$PATH" LINK705_LIB="$tmp/lib" LINK705_RADIO_FILE="$radio_file" TCI_RADIOS="$tmp/radios" \
  TCI_SERVING="$tmp/run/serving" TCI_WAIT_SECONDS=0.2 "$@" TCI_PYTHON="$tmp/bin/python3" \
  TCI_PYDIR="$tmp/py" TCI_RIG_TRIES=10 bash "$repo/deploy/helpers/tci-run.sh" >"$tmp/out" 2>"$tmp/err" & sp=$!
}
until_log() { for _ in $(seq 1 50); do grep -q "$1" "$tmp/log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
# finish: the launcher's exit, once it has ended; one still running after 6
# seconds is killed (with what it started) and is exit 99.
finish() {
  for _ in $(seq 1 60); do kill -0 "$sp" 2>/dev/null || { wait "$sp"; return; }; sleep 0.1; done
  pkill -KILL -P "$sp" 2>/dev/null; kill -KILL "$sp" 2>/dev/null; pkill -f "$tmp/" 2>/dev/null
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
[ "$(log)" = "rigctld -m 2057 -r $tmp/port -s 115200 -T 127.0.0.1 -t $rp --set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF|server -m link705tci PYTHONPATH=$tmp/py CAT_DRIVER=hamlib CHANNEL=|server TERM|server gone|rigctld TERM|" ] || fail "serve, hamlib: $(log)"
ok "serve, hamlib: rigctld on localhost first, the server once its port answers; on TERM the server goes before rigctld"
grep -qxF 'lib=${LINK705_LIB:-/usr/local/lib/link705}' "$repo/deploy/helpers/tci-run.sh" || fail "tci-run: the default folder is not /usr/local/lib/link705"

# rigctld gets the saved PTT method's arguments, the server the method itself.
# serves_ptt METHOD MODEL ARGS: rigctld is started with ARGS.
serves_ptt() {
  : > "$tmp/log"; rp=$(free_port)
  serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=38400 HAMLIB_MODEL="$2" CAT_PTT="$1" RIGCTLD_PORT="$rp"
  until_log '^server' || fail "serve, PTT '$1', $2: no server: $(log) $(cat "$tmp/err")"
  kill -TERM "$sp"; finish
  [ "$(head -n 1 "$tmp/log")" = "rigctld -m $2 -r $tmp/port -s 38400 -T 127.0.0.1 -t $rp $3" ] || fail "serve, PTT '$1', $2: $(log)"
  grep -q "^server .*CHANNEL=${1:+ PTT=$1}\$" "$tmp/log" || fail "serve, PTT '$1', $2: the server got $(log)"
}
serves_ptt RTS 3073 "-p $tmp/port -P RTS --set-conf=serial_handshake=None,dtr_state=OFF"
serves_ptt DTR 3073 "-p $tmp/port -P DTR --set-conf=serial_handshake=None,rts_state=OFF"
serves_ptt NONE 3073 "-P NONE $off"
serves_ptt "" 3073 "$off"
serves_ptt RTS 2050 "$off"
ok "serve, hamlib: rigctld is started with the saved PTT method (RTS, DTR, NONE; empty is RIG; Lab599 always by CAT)"

: > "$tmp/log"; : > "$tmp/ptt-fails"
serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=38400 HAMLIB_MODEL=3073 CAT_PTT=RTS
finish; rc=$?; rm -f "$tmp/ptt-fails"
[ "$rc" -eq 1 ] || fail "serve, link705tci.ptt fails: exit $rc"
[ -s "$tmp/log" ] && fail "serve, link705tci.ptt fails: started $(log)"
ok "serve: when the PTT arguments cannot be had nothing is started, exit 1"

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

# keep_says FILE: radio-config answers with these lines from now on.
keep_says() { cp "$1" "$tmp/keep-out"; : > "$tmp/keep-fixed"; }
printf 'TCI_RADIO=tx500mp@x\nCAT_DRIVER=lab599\nCAT_DEVICE=%s\nCAT_BAUD=9600\nTCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0\nTCI_AUDIO_CHANNEL=left\n' "$tmp/port" > "$tmp/kept"

: > "$tmp/log"; keep_says "$tmp/kept"
serve
until_log '^server' || fail "serve, saved radio: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, saved radio: serving file: $(cat "$tmp/run/serving" 2>&1)"
grep -q 'CAT_DRIVER=lab599 CHANNEL=left' "$tmp/log" || fail "serve, saved radio: $(log)"
[ "$(cat "$tmp/keep-args")" = "env $radio_file --radios $tmp/radios" ] || fail "serve, saved radio: radio-config called as: $(cat "$tmp/keep-args")"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, saved radio: TERM gave exit $rc"
ok "serve: radio-config's lines are served, written to the serving file, and the audio channel reaches the server"

# What radio-config says on standard error beside a radio is no part of it.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; : > "$tmp/keep-noise"
serve
until_log '^server' || fail "serve, a warning beside the radio: no server: $(log) $(cat "$tmp/err")"
kill -TERM "$sp"; finish
rm -f "$tmp/keep-noise"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, a warning beside the radio: serving file: $(cat "$tmp/run/serving" 2>&1)"
said=$(printf '#!/bin/sh\necho CAT_DEVICE=/dev/half\necho "first line" >&2\necho "second line" >&2\nexit 4\n' > "$tmp/bin/radio-config"
  chmod 0755 "$tmp/bin/radio-config"; . "$tmp/lib/tci-lib.sh"; tci_radio "$tmp/bin" x y; echo "$?|$tci_kept|$tci_why")
[ "$said" = "4||first line"$'\n'"second line" ] || fail "tci_radio, a failure: $said"
ok "the saved radio's lines are radio-config's standard output alone; what it says on standard error is the reason when it fails"

# With no radio: waits, says so once, asks again, serves when it answers on call 3.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; echo 3 > "$tmp/keep-from"
serve
until_log '^server' || fail "serve, wait: no server: $(log) $(cat "$tmp/err")"
[ "$(cat "$tmp/keep-n")" -eq 3 ] || fail "serve, wait: radio-config called $(cat "$tmp/keep-n") times"
[ "$(grep -c 'no radio: waiting for one' "$tmp/err")" -eq 1 ] || fail "serve, wait: $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, wait: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, wait: TERM gave exit $rc"
ok "serve: with no radio it waits (saying so once), asks again, and serves when one is found"

# While it waits the serving file exists with the eleven radio keys empty and
# nothing else, so the pages say no radio is served; a radio picked up replaces
# it. Radio keys left in the environment (an old tci.env) are not a radio.
: > "$tmp/log"; keep_reset; : > "$tmp/keep-never"; serve $env_radio TCI_PIN=qmx@/dev/x
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; sleep 0.1; done
printf '%s=\n' TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL TCI_AUDIO_DEVICE \
  TCI_AUDIO_CHANNEL TCI_DEVICE_NAME CAT_PTT > "$tmp/no-radio"
cmp "$tmp/run/serving" "$tmp/no-radio" || fail "serve, waiting: serving file: $(cat "$tmp/run/serving" 2>&1)"
rx TCI_SERVING="$tmp/run/serving" $env_radio || fail "rx, waiting: exit $?"
[ -s "$tmp/log" ] && fail "serve, waiting: started or sent $(log)"
rm -f "$tmp/keep-never"; keep_says "$tmp/kept"
until_log '^server' || fail "serve, waiting then pickup: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, pickup: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; keep_reset
ok "serve: while waiting the serving file names no radio; picking one up rewrites it with that radio"

# Before radio-config has answered, no "no radio" record is written.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; : > "$tmp/keep-slow"
serve
sleep 0.5
[ -e "$tmp/run/serving" ] && fail "serve, radio-config still deciding: serving file already says $(tr '\n' ' ' < "$tmp/run/serving")"
until_log '^server' || fail "serve, slow radio-config: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/kept" || fail "serve, slow radio-config: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; rm -f "$tmp/keep-slow"; keep_reset
ok "serve: no record of no radio is written while radio-config is still deciding"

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
[ "$rc" -eq 1 ] || fail "serve, radio-config fails: exit $rc"
[ -s "$tmp/log" ] && fail "serve, radio-config fails: started $(log)"
grep -q 'radio-config: it broke' "$tmp/err" || fail "serve, radio-config fails: $(cat "$tmp/err")"
ok "serve: a failing radio-config is exit 1, its message said, nothing started"

# The saved radio's port is not there at the start (radio-config names the
# radio all the same): waited for, no radio on record, served when it appears.
: > "$tmp/log"; keep_reset; rm -f "$tmp/late-port"
printf 'TCI_RADIO=tx500mp\nCAT_DRIVER=lab599\nCAT_DEVICE=%s\nCAT_BAUD=9600\nCAT_PTT=RIG\n' "$tmp/late-port" > "$tmp/late.kept"
keep_says "$tmp/late.kept"; serve
for _ in $(seq 1 50); do [ "$(cat "$tmp/keep-n" 2>/dev/null || echo 0)" -ge 3 ] && break; sleep 0.1; done
[ "$(grep -c 'no radio: waiting for one' "$tmp/err")" -eq 1 ] || fail "serve, port not there: $(cat "$tmp/err")"
grep -q -F "$tmp/late-port" "$tmp/err" || fail "serve, port not there: the port not named: $(cat "$tmp/err")"
cmp "$tmp/run/serving" "$tmp/no-radio" || fail "serve, port not there: serving file: $(cat "$tmp/run/serving" 2>&1)"
[ -s "$tmp/log" ] && fail "serve, port not there: started $(log)"
: > "$tmp/late-port"
until_log '^server' || fail "serve, port appears: no server: $(log) $(cat "$tmp/err")"
cmp -s "$tmp/run/serving" "$tmp/late.kept" || fail "serve, port appears: serving file: $(cat "$tmp/run/serving" 2>&1)"
kill -TERM "$sp"; finish; rc=$?; keep_reset
[ "$rc" -eq 143 ] || fail "serve, port appears: TERM gave exit $rc"
ok "serve: a saved radio whose port is not there is waited for (said once, naming the port), and served when the port appears"

# The served USB radio is unplugged: server, then rigctld, stopped; no exit (a
# restart would show TCI as failed): back to waiting, "no radio" on record,
# and the radio served again when it is back.
: > "$tmp/log"; keep_reset; rp=$(free_port); : > "$tmp/gone-port"
printf 'TCI_RADIO=qmx@x\nCAT_DRIVER=hamlib\nCAT_DEVICE=%s\nCAT_BAUD=115200\nHAMLIB_MODEL=2057\n' "$tmp/gone-port" > "$tmp/gone.kept"
keep_says "$tmp/gone.kept"; serve RIGCTLD_PORT="$rp"
until_log '^server' || fail "serve, port gone: no server: $(log) $(cat "$tmp/err")"
rm -f "$tmp/gone-port"
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; sleep 0.1; done
kill -0 "$sp" 2>/dev/null || { finish; fail "serve, port gone: it ended (exit $?) instead of waiting"; }
[ "$(grep -c "the radio's port is gone: stopping" "$tmp/err")" -eq 1 ] || fail "serve, port gone: $(cat "$tmp/err")"
grep -q 'waiting for one' "$tmp/err" || fail "serve, port gone: not waiting: $(cat "$tmp/err")"
case "$(log)" in *"server TERM|server gone|rigctld TERM|") ;; *) fail "serve, port gone: $(log)" ;; esac
grep -qx 'CAT_DEVICE=' "$tmp/run/serving" || fail "serve, port gone: serving file still says $(tr '\n' ' ' < "$tmp/run/serving")"
: > "$tmp/gone-port"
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
: > "$tmp/log"; keep_reset; rp=$(free_port); : > "$tmp/gone-port"; : > "$tmp/rig-dies"
keep_says "$tmp/gone.kept"; serve RIGCTLD_PORT="$rp" TCI_WAIT_SECONDS=5
until_log '^rigctld -m' || fail "serve, rigctld ends, port gone: no rigctld: $(log) $(cat "$tmp/err")"
rm -f "$tmp/gone-port"
for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && break; kill -0 "$sp" 2>/dev/null || break; sleep 0.1; done
rm -f "$tmp/rig-dies"
kill -0 "$sp" 2>/dev/null || { finish; fail "serve, rigctld ends, port gone: it ended (exit $?) instead of waiting: $(cat "$tmp/err")"; }
grep -q 'waiting for one' "$tmp/err" || fail "serve, rigctld ends, port gone: not waiting: $(cat "$tmp/err")"
kill -TERM "$sp"; finish; rc=$?; keep_reset
[ "$rc" -eq 143 ] || fail "serve, rigctld ends, port gone: TERM gave exit $rc"
ok "serve: rigctld ending because the radio's port went is the radio unplugged too: back to waiting, no exit"

# A stop kills the whole process group, radio-config too, while it runs: 143.
: > "$tmp/log"; keep_reset; keep_says "$tmp/kept"; : > "$tmp/keep-slow"
set -m; serve; set +m
sleep 0.4; kill -TERM -- "-$sp"; finish; rc=$?
rm -f "$tmp/keep-slow"; keep_reset
[ "$rc" -eq 143 ] || fail "serve, group TERM during radio-config: exit $rc"
grep -q 'could not be looked up' "$tmp/err" && fail "serve, group TERM during radio-config: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "serve, group TERM during radio-config: started $(log)"
ok "serve: a stop that kills radio-config with the launcher is exit 143, not a failure"

# The serving file cannot be written: nothing is started, exit 1, no leftover.
: > "$tmp/log"; keep_says "$tmp/kept"; : > "$tmp/not-a-dir"
serve TCI_SERVING="$tmp/not-a-dir/serving"
finish; rc=$?
keep_reset
[ "$rc" -eq 1 ] || fail "serve, serving unwritable: exit $rc"
grep -q 'could not write' "$tmp/err" || fail "serve, serving unwritable: $(cat "$tmp/err")"
[ -s "$tmp/log" ] && fail "serve, serving unwritable: started $(log)"
ok "serve: a serving file that cannot be written starts nothing, exit 1"

# A computer's sound device, named in the file LINK705_SOUNDS, with spaces and
# colons (and what a shell would expand): through the real radio-config env to
# the serving file and the server's environment, byte for byte.
real=$(cd "$tmp" && pwd -P)
mkdir -p "$tmp/computer"
cp "$repo/deploy/helpers/tci-lib.sh" "$tmp/computer/"
cp "$repo/deploy/helpers/radio-config.py" "$tmp/computer/radio-config"
chmod 0755 "$tmp/computer/radio-config"
uid='AppleUSBAudioEngine:Maker  Name:USB Audio: * $HOME "x" \y;:14100000:1'
printf 'Mac-1\t%s\tUSB sound\n' "$uid" > "$real/sounds"
printf '{"rig_model": 2060, "serial_port": "%s", "baud_rate": 9600, "audio_device": "Mac-1"}\n' "$tmp/port" > "$real/computer.json"
: > "$tmp/log"; rm -f "$tmp/server-audio"
serve LINK705_LIB="$tmp/computer" LINK705_RADIO_FILE="$real/computer.json" LINK705_SOUNDS="$real/sounds" \
  TCI_RADIOS="$repo/deploy/radios"
until_log '^server' || fail "serve, sounds file: no server: $(log) $(cat "$tmp/err")"
for _ in $(seq 1 50); do [ -s "$tmp/server-audio" ] && break; sleep 0.1; done
kill -TERM "$sp"; finish
grep -qxF "TCI_AUDIO_DEVICE=$uid" "$tmp/run/serving" || fail "serve, sounds file: serving file: $(cat "$tmp/run/serving")"
[ "$(cat "$tmp/server-audio")" = "$uid" ] || fail "serve, sounds file: the server got: $(cat "$tmp/server-audio")"
ok "a sound device with spaces and colons reaches the serving file and the server unchanged"

# --- the radio's status file: there only while the server runs

rig_status="$tmp/run/rig-status"
# seen: what the servers started since the last call found: the path each was
# given and whether a file was there.
seen() { tr '\n' '|' < "$tmp/rig-status-seen"; rm -f "$tmp/rig-status-seen"; }
until_waiting() { for _ in $(seq 1 50); do grep -q 'waiting for one' "$tmp/err" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
until_there() { for _ in $(seq 1 50); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }

rm -f "$tmp/rig-status-seen"; keep_reset; keep_says "$tmp/kept"
for sig in TERM:143 HUP:129; do
  : > "$tmp/log"; echo disconnected > "$rig_status"; serve
  until_log '^server' || fail "status file: no server: $(cat "$tmp/err")"
  until_there "$rig_status" || fail "status file: the server's own was removed while it runs"
  [ "$(seen)" = "$rig_status none|" ] || fail "status file: not the path beside the serving file, or an old file was left for the server"
  kill -"${sig%%:*}" "$sp"; finish; rc=$?
  [ "$rc" -eq "${sig##*:}" ] || fail "status file, ${sig%%:*}: exit $rc"
  [ -e "$rig_status" ] && fail "status file, ${sig%%:*}: still there"
done
: > "$tmp/log"; serve TCI_RIG_STATUS="$tmp/elsewhere"
until_log '^server' || fail "status file, named: no server: $(cat "$tmp/err")"
until_there "$tmp/elsewhere" || fail "status file, named: not given to the server"
[ "$(seen)" = "$tmp/elsewhere none|" ] || fail "status file, named: another path was given"
kill -TERM "$sp"; finish
[ -e "$tmp/elsewhere" ] && fail "status file, named: still there after TERM"
ok "serve: TCI_RIG_STATUS is rig-status beside the serving file, or the one named; an old file is gone before the server starts, and the server's own after TERM or HUP"

: > "$tmp/log"; : > "$tmp/server-dies"; serve; finish; rc=$?; rm -f "$tmp/server-dies"
[ "$rc" -eq 3 ] || fail "status file, the server dies: exit $rc"
[ "$(seen)" = "$rig_status none|" ] || fail "status file, the server dies: it was not started"
[ -e "$rig_status" ] && fail "status file, the server dies: still there"
keep_reset; : > "$tmp/keep-fail"; echo connected > "$rig_status"; serve; finish; rc=$?; keep_reset
[ "$rc" -eq 1 ] || fail "status file, radio-config fails: exit $rc"
[ -e "$rig_status" ] && fail "status file, radio-config fails: still there"
: > "$tmp/log"; rp=$(free_port); : > "$tmp/rig-dies"; echo connected > "$rig_status"
serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?; rm -f "$tmp/rig-dies" "$tmp/rig-status-seen"
[ "$rc" -eq 1 ] || fail "status file, rigctld dies: exit $rc"
[ -e "$rig_status" ] && fail "status file, rigctld dies: still there"
ok "serve: the status file is gone when the server or rigctld ended by itself and when the saved radio cannot be looked up; the exits are as before"

: > "$tmp/log"; keep_reset; : > "$tmp/keep-never"; echo connected > "$rig_status"; serve
until_waiting || fail "status file, waiting: not waiting: $(cat "$tmp/err")"
[ -e "$rig_status" ] && fail "status file, waiting: an old one is still there"
kill -TERM "$sp"; finish; rc=$?; keep_reset
[ "$rc" -eq 143 ] || fail "status file, waiting: TERM gave exit $rc"
: > "$tmp/log"; : > "$tmp/gone-port"
printf 'TCI_RADIO=tx500mp\nCAT_DRIVER=lab599\nCAT_DEVICE=%s\nCAT_BAUD=9600\n' "$tmp/gone-port" > "$tmp/gone.kept"
keep_says "$tmp/gone.kept"; serve
until_there "$rig_status" || fail "status file, unplugged: no server: $(cat "$tmp/err")"
rm -f "$tmp/gone-port"
until_waiting || fail "status file, unplugged: not waiting: $(cat "$tmp/err")"
[ -e "$rig_status" ] && fail "status file, unplugged: still there while waiting"
: > "$tmp/gone-port"
until_there "$rig_status" || fail "status file, plugged back: no server: $(cat "$tmp/err")"
[ "$(seen)" = "$rig_status none|$rig_status none|" ] || fail "status file, plugged back: an old file was left for the server"
kill -TERM "$sp"; finish; rc=$?; keep_reset
[ "$rc" -eq 143 ] || fail "status file, plugged back: TERM gave exit $rc"
[ -e "$rig_status" ] && fail "status file, plugged back: still there after TERM"
ok "serve: no status file while it waits for a radio, also after an unplug; written again when the radio is back"

saved CAT_DRIVER=lab599 CAT_DEVICE="$tmp/port" CAT_BAUD=9600
cp "$tmp/keep-out" "$tmp/run/serving"; echo connected > "$rig_status"
rx TCI_SERVING="$tmp/run/serving" TCI_RIG_STATUS="$rig_status" || fail "status file, rx: exit $?"
rx TCI_SERVING="$tmp/run/serving" || fail "status file, rx: exit $?"
[ "$(cat "$rig_status")" = connected ] || fail "status file, rx: it was changed or removed"
rm -f "$rig_status" "$tmp/run/serving"
rx TCI_SERVING="$tmp/run/serving" TCI_RIG_STATUS="$rig_status" || fail "status file, rx: exit $?"
[ -e "$rig_status" ] && fail "status file, rx: it was written"
ok "rx neither writes nor removes the status file"

# --- the end of the server or rigctld, when bash does not name it

# bash can collect the end of a child while it handles a signal or the end
# of another child, and wait -n then never names it. The launcher ends all the
# same, and the radio is returned after it, as the unit does. Whether bash
# misses an end is chance, and depends on its version: each is tried 20 times.
# all_at_once WHAT EXITS COMMAND...: with a server and a rigctld that a signal
# ends at once, COMMAND ends them (or rigctld alone); the launcher's exit is one of EXITS.
all_at_once() {
  local what=$1 exits=$2 n rc; shift 2
  for n in $(seq 1 20); do
    : > "$tmp/log"; rm -f "$tmp/server-pid" "$tmp/rig-pid"; rp=$(free_port)
    # A group of its own. bash on macOS now and then says that the group is
    # there already ("child setpgid"): not shown.
    { set -m
      serve CAT_DRIVER=hamlib CAT_DEVICE="$tmp/port" CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
      set +m; } 2>/dev/null
    for _ in $(seq 1 100); do [ -s "$tmp/server-pid" ] && break; sleep 0.1; done
    [ -s "$tmp/server-pid" ] || { finish; fail "$what, try $n: no server: $(log) $(cat "$tmp/err")"; }
    "$@"; finish; rc=$?
    [ "$rc" -ne 99 ] || fail "$what, try $n: the launcher still ran after 6 s"
    case " $exits " in *" $rc "*) ;; *) fail "$what, try $n: exit $rc: $(cat "$tmp/err")" ;; esac
    kill -0 "$(cat "$tmp/server-pid")" 2>/dev/null && fail "$what, try $n: the server was left running"
    kill -0 "$(cat "$tmp/rig-pid")" 2>/dev/null && fail "$what, try $n: rigctld was left running"
    [ -e "$rig_status" ] && fail "$what, try $n: the status file is still there"
    rx TCI_SERVING="$tmp/run/serving" || fail "$what, try $n: rx: exit $?: $(cat "$tmp/err")"
    [ "$(log)" = "rigctl -m 2057 -r $tmp/port -s 115200 $off T 0|" ] || fail "$what, try $n: rx sent $(log)"
  done
}
signal_group() { kill -s "$1" -- "-$sp"; }
kill_both() { kill -s KILL "$(cat "$tmp/server-pid")" "$(cat "$tmp/rig-pid")"; }
keep_reset; : > "$tmp/at-once"
all_at_once "HUP to the group" 129 signal_group HUP
ok "serve: HUP to the whole group with a server that is gone at once: the launcher ends with 129 and the radio is returned, 20 times"
all_at_once "TERM to the group" 143 signal_group TERM
ok "serve: TERM to the whole group with a server that is gone at once: the launcher ends with 143 and the radio is returned, 20 times"
# 137: bash named the server's end; 1: it named rigctld's first, or neither.
all_at_once "server and rigctld killed" "1 137" kill_both
ok "serve: the server and rigctld killed together, no signal to the launcher: it ends and the radio is returned, 20 times"
# The sleeps the launcher started are rigctld and the one that times the port
# check. The server ends because the launcher stops it.
kill_sleeps() { pkill -KILL -P "$sp" -x sleep; }
: > "$tmp/server-stays"
all_at_once "rigctld killed" 1 kill_sleeps
ok "serve: rigctld killed at the moment of the port check: the server is stopped, exit 1, and the radio is returned, 20 times"
rm -f "$tmp/at-once" "$tmp/server-stays"

LINK705_LIB="$tmp/lib" bash "$repo/deploy/helpers/tci-run.sh" bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail "bad word: not exit 2"
ok "tci-run with an unknown word: exit 2"
