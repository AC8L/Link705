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
precheck && fail "precheck, no radio: passed"
grep -q 'no radio is chosen for TCI: choose it on the Initialize page' "$tmp/err" || fail "precheck, no radio: $(cat "$tmp/err")"
grep -q 'not starting the TCI server' "$tmp/err" || fail "precheck, no radio: no last line: $(cat "$tmp/err")"
printf 'CAT_DRIVER=yaesu\n' > "$env_file"
precheck && fail "precheck, bad driver: passed"
grep -q 'must be lab599 or hamlib' "$tmp/err" || fail "precheck, bad driver: $(cat "$tmp/err")"
ok "precheck refuses with no settings file, no radio chosen, or an unknown driver"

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
rx() { env -i PATH="$PATH" "$@" TCI_BENCHPROBE="$tmp/bin/benchprobe" TCI_RIGCTL="$tmp/bin/rigctl" \
  bash "$repo/deploy/helpers/tci-run.sh" rx >"$tmp/out" 2>"$tmp/err"; }

: > "$tmp/log"
rx CAT_DRIVER=lab599 CAT_DEVICE=/dev/x CAT_BAUD=9600 || fail "rx, lab599: exit $?"
[ "$(log)" = "benchprobe cat -port /dev/x -baud 9600 -cmd RX;|" ] || fail "rx, lab599: $(log)"
: > "$tmp/log"
rx CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 || fail "rx, hamlib: exit $?"
[ "$(log)" = "rigctl -m 2057 -r /dev/q -s 115200 T 0|" ] || fail "rx, hamlib: $(log)"
: > "$tmp/log"
rx CAT_DRIVER= || fail "rx, no radio: exit $?"
[ -s "$tmp/log" ] && fail "rx, no radio: sent $(log)"
ok "rx: lab599 sends RX; with benchprobe, hamlib sets PTT off with rigctl, no radio sends nothing"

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
cat > "$tmp/bin/python3" <<EOF
#!/usr/bin/env bash
echo "server \$* PYTHONPATH=\$PYTHONPATH CAT_DRIVER=\$CAT_DRIVER" >> "$tmp/log"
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
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

serve() { env -i PATH="$PATH" "$@" TCI_PYTHON="$tmp/bin/python3" TCI_RIGCTLD="$tmp/bin/rigctld" \
  TCI_PYDIR="$tmp/py" TCI_RIG_TRIES=10 bash "$repo/deploy/helpers/tci-run.sh" >"$tmp/out" 2>"$tmp/err" & sp=$!; }
until_log() { for _ in $(seq 1 50); do grep -q "$1" "$tmp/log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
# finish: the launcher's exit, once it has ended; one still running after 6
# seconds is killed (with what it started) and is exit 99.
finish() {
  for _ in $(seq 1 60); do kill -0 "$sp" 2>/dev/null || { wait "$sp"; return; }; sleep 0.1; done
  pkill -KILL -P "$sp" 2>/dev/null; kill -KILL "$sp" 2>/dev/null; pkill -f "$tmp/bin" 2>/dev/null
  wait "$sp" 2>/dev/null; return 99
}

: > "$tmp/log"
serve CAT_DRIVER=lab599 CAT_DEVICE=/dev/x CAT_BAUD=9600
until_log '^server' || fail "serve, lab599: no server: $(log)"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, lab599: TERM gave exit $rc"
[ "$(log)" = "server -m link705tci PYTHONPATH=$tmp/py CAT_DRIVER=lab599|server TERM|server gone|" ] || fail "serve, lab599: $(log)"
ok "serve, lab599: the server alone, from its directory with the settings; TERM stops it and is exit 143"

: > "$tmp/log"; rp=$(free_port)
serve CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
until_log '^server' || fail "serve, hamlib: no server: $(log) $(cat "$tmp/err")"
kill -TERM "$sp"; finish; rc=$?
[ "$rc" -eq 143 ] || fail "serve, hamlib: TERM gave exit $rc"
[ "$(log)" = "rigctld -m 2057 -r /dev/q -s 115200 -T 127.0.0.1 -t $rp|server -m link705tci PYTHONPATH=$tmp/py CAT_DRIVER=hamlib|server TERM|server gone|rigctld TERM|" ] || fail "serve, hamlib: $(log)"
ok "serve, hamlib: rigctld on localhost first, the server once its port answers; on TERM the server goes before rigctld"

: > "$tmp/log"; rp=$(free_port); : > "$tmp/rig-dies"
serve CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?
rm -f "$tmp/rig-dies"
[ "$rc" -eq 1 ] || fail "serve, rigctld dies: exit $rc"
grep -q 'rigctld ended' "$tmp/err" || fail "serve, rigctld dies: $(cat "$tmp/err")"
grep -q '^server gone' "$tmp/log" || fail "serve, rigctld dies: the server was not stopped: $(log)"
ok "serve: rigctld ending stops the server, exit 1"

: > "$tmp/log"; rp=$(free_port); : > "$tmp/server-dies"
serve CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?
rm -f "$tmp/server-dies"
[ "$rc" -eq 3 ] || fail "serve, the server dies: exit $rc"
grep -q '^rigctld TERM' "$tmp/log" || fail "serve, the server dies: rigctld left running: $(log)"
ok "serve: the server ending stops rigctld, with the server's exit"

: > "$tmp/log"; rp=$(free_port); : > "$tmp/rig-mute"
serve CAT_DRIVER=hamlib CAT_DEVICE=/dev/q CAT_BAUD=115200 HAMLIB_MODEL=2057 RIGCTLD_PORT="$rp"
finish; rc=$?
rm -f "$tmp/rig-mute"
[ "$rc" -eq 1 ] || fail "serve, rigctld mute: exit $rc"
grep -q 'did not answer' "$tmp/err" || fail "serve, rigctld mute: $(cat "$tmp/err")"
grep -q '^server' "$tmp/log" && fail "serve, rigctld mute: the server was started: $(log)"
grep -q '^rigctld TERM' "$tmp/log" || fail "serve, rigctld mute: rigctld left running: $(log)"
ok "serve: a rigctld whose port never answers is stopped, the server never started, exit 1"

bash "$repo/deploy/helpers/tci-run.sh" bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail "bad word: not exit 2"
ok "tci-run with an unknown word: exit 2"
