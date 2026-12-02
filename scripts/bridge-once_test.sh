#!/usr/bin/env bash
# Tests for deploy/helpers/bridge-once.sh: run the bridge once, idle, until it
# has made its password, then stop it. Fakes: runuser runs a fake qFT8.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/bridge-once.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; pw="$root/var/lib/qft8/.qft8-bridge/password"
mkdir -p "$tmp/bin" "$root/etc/link705" "$root/opt/qft8/current"
printf 'QFT8_TX_VOLUME=10\nQFT8_BRIDGE_NAME=TestBridge\nQFT8_CAT_DEVICE=/dev/x\n' > "$root/etc/link705/qft8-bridge.env"

# systemctl: logs; "is-active" answers what $tmp/active holds.
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active" 2>/dev/null || echo inactive; fi
exit 0
EOT
# runuser -u qft8 -- <command...>: logs, then runs the command as itself.
cat > "$tmp/bin/runuser" <<EOT
#!/bin/sh
echo "runuser \$*" >> "$tmp/calls"
shift 3
exec "\$@"
EOT
# pkill -u qft8 would also end the other processes of the user qft8 (its sound
# server): this fake ends the ones listed in $tmp/qft8-others.
cat > "$tmp/bin/pkill" <<EOT
#!/bin/sh
echo "pkill \$*" >> "$tmp/calls"
case "\$*" in *"-u qft8"*) for p in \$(cat "$tmp/qft8-others" 2>/dev/null); do kill -KILL "\$p" 2>/dev/null; done ;; esac
exit 0
EOT
# id -u qft8: the user's number.
cat > "$tmp/bin/id" <<EOT
#!/bin/sh
echo "id \$*" >> "$tmp/calls"
[ "\$*" = "-u qft8" ] && { echo 1234; exit 0; }
exit 1
EOT
# The fake qFT8. $tmp/mode says how it behaves:
#   running   makes a password (a new one with --new-password), says "is running", keeps running
#   ignores-term  like running, but cannot be stopped with TERM (notes each TERM in calls)
#   exits     writes a new password and exits 0 by itself
#   unchanged leaves the password alone, says "is running", keeps running
#   hang      makes a password, never says "is running"
cat > "$root/opt/qft8/current/qFT8" <<EOT
#!/bin/sh
echo "\$\$" > "$tmp/pid"
if [ -e /dev/fd/8 ]; then echo open > "$tmp/fd8"; else echo closed > "$tmp/fd8"; fi
echo "\$*" > "$tmp/qft8-args"
printf '%s' "\${QFT8_BRIDGE_PASSWORD-unset}" > "$tmp/seen-env"
echo "\$HOME" > "$tmp/seen-home"
echo "\${XDG_RUNTIME_DIR-unset}" > "$tmp/seen-xdg"
pwd > "$tmp/cwd"
ls -l "\$LINK705_RUN/bridge-once.log" | cut -c1-10 > "$tmp/logmode"
mkdir -p "$(dirname "$pw")"
new=no; case " \$* " in *" --new-password "*) new=yes ;; esac
case "\$(cat "$tmp/mode")" in
  running)
    if [ "\$new" = yes ] || [ ! -e "$pw" ]; then echo "\${QFT8_BRIDGE_PASSWORD:-NEWPASS1}" > "$pw"; fi
    echo "password: NEWPASS1"; echo "qFT8 bridge is running"; exec sleep 300 ;;
  ignores-term)
    echo NEWPASS1 > "$pw"; echo "qFT8 bridge is running"
    trap 'echo "qFT8 got TERM" >> "$tmp/calls"' TERM
    while :; do sleep 1; done ;;
  exits)
    echo NEWPASS1 > "$pw"; echo "password: NEWPASS1"; exit 0 ;;
  unchanged)
    echo "qFT8 bridge is running"; exec sleep 300 ;;
  hang)
    echo NEWPASS1 > "$pw"; echo "password: NEWPASS1"; echo "starting up, key NEWPASS1"; exec sleep 300 ;;
esac
EOT
# timeout -k <s> <limit> <command...>: runs the command in a process group of
# its own and ends that group after FAKE_TIMEOUT seconds (the limit itself,
# 20, without it), exiting 124 as timeout does; notes the call.
cat > "$tmp/bin/timeout" <<EOT
#!/bin/bash
echo "timeout \$1 \$2 \$3" >> "$tmp/calls"
limit=\${FAKE_TIMEOUT:-\$3}; shift 3
set -m
"\$@" & p=\$!
set +m
for ((i = 0; i < limit * 10; i++)); do kill -0 "\$p" 2>/dev/null || { wait "\$p"; exit \$?; }; sleep 0.1; done
kill -TERM -- "-\$p" 2>/dev/null; sleep 0.2; kill -KILL -- "-\$p" 2>/dev/null
exit 124
EOT
mkdir -p "$tmp/lib"; cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/bridge-name.sh" "$tmp/lib/bridge-name-default"; chmod 0755 "$tmp/lib/bridge-name-default"
mkdir -p "$root/sys/firmware/devicetree/base"; printf '0000000012ab34cd\0' > "$root/sys/firmware/devicetree/base/serial-number"
chmod 0755 "$tmp/bin/"* "$root/opt/qft8/current/qFT8"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"
reset() {
  rm -rf "$tmp/run" "$tmp/calls" "$tmp/active" "$tmp/pid" "$tmp/seen-env" "$tmp/logmode" "$pw"
  : > "$tmp/calls"; echo "$1" > "$tmp/mode"
  if [ -n "${2:-}" ]; then mkdir -p "$(dirname "$pw")"; echo "$2" > "$pw"; fi
}
run() { BRIDGE_ONCE_SECONDS=${SECS:-20} bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
stopped() { [ -s "$tmp/pid" ] && ! kill -0 "$(cat "$tmp/pid")" 2>/dev/null; }

reset running OLDPASS
XDG_RUNTIME_DIR=/run/user/501 run || fail "running: exit $?: $(cat "$tmp/err")"
stopped || fail "running: the started program is still alive"
[ ! -e "$tmp/run/bridge-once.log" ] || fail "running: log not deleted"
want='runuser -u qft8 -- env -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD HOME=/var/lib/qft8 ./qFT8 --bridge --tx-volume 10 --name TestBridge --local-only'
grep -q -x -F "$want" "$tmp/calls" || fail "running: command was: $(grep runuser "$tmp/calls")"
[ "$(cat "$tmp/cwd")" = "$(cd "$root/opt/qft8/current" && pwd -P)" ] || [ "$(cat "$tmp/cwd")" = "$root/opt/qft8/current" ] || fail "running: ran from $(cat "$tmp/cwd")"
[ "$(cat "$tmp/seen-home")" = /var/lib/qft8 ] || fail "running: HOME was $(cat "$tmp/seen-home")"
[ "$(cat "$tmp/seen-xdg")" = unset ] || fail "running: XDG_RUNTIME_DIR was $(cat "$tmp/seen-xdg")"
[ ! -s "$tmp/err" ] && [ ! -s "$tmp/out" ] || fail "running: printed something: $(cat "$tmp/out" "$tmp/err")"
[ "$(cat "$tmp/logmode")" = "-rw-------" ] || fail "running: log mode was $(cat "$tmp/logmode")"
ok "success: password there and 'is running' in the log; started as qft8 with no XDG_RUNTIME_DIR, log 0600 and deleted, process stopped"

reset running OLDPASS
rm -f "$tmp/fd8"
run 8>"$tmp/lockfile" || fail "descriptor 8: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/fd8")" = closed ] || fail "descriptor 8: qFT8 got the radio lock's descriptor"
ok "the program started as qft8 does not get descriptor 8"

envf="$root/etc/link705/qft8-bridge.env"; cp "$envf" "$tmp/env.saved"
for body in 'QFT8_TX_VOLUME=10\nQFT8_BRIDGE_NAME=\n' 'QFT8_TX_VOLUME=10\n' 'QFT8_TX_VOLUME=10\nQFT8_BRIDGE_NAME=x\nQFT8_BRIDGE_NAME=\n'; do
  printf "$body" > "$envf"
  reset running OLDPASS
  run || fail "own name ($body): exit $?: $(cat "$tmp/err")"
  grep -q -F -- '--name qFT8-bridge-3517 --local-only' "$tmp/calls" || fail "own name ($body): command was: $(grep runuser "$tmp/calls")"
done
cp "$tmp/env.saved" "$envf"
ok "an empty or missing QFT8_BRIDGE_NAME (the last line counting) is no longer refused: the card's own name, qFT8-bridge-3517"

reset exits OLDPASS
run --new-password || fail "exits: exit $?: $(cat "$tmp/err")"
grep -q -F -- '--local-only --new-password' "$tmp/calls" || fail "exits: no --new-password: $(grep runuser "$tmp/calls")"
[ ! -e "$tmp/run/bridge-once.log" ] || fail "exits: log not deleted"
ok "success: the program exits 0 by itself after writing a changed password"

reset unchanged OLDPASS
SECS=2 run --new-password; rc=$?
[ "$rc" -eq 1 ] || fail "unchanged: exit $rc"
stopped || fail "unchanged: process still alive"
ok "--new-password with an unchanged password file is not success"

reset hang
SECS=2 run; rc=$?
[ "$rc" -eq 1 ] || fail "timeout: exit $rc"
stopped || fail "timeout: process still alive"
grep -q 'starting up' "$tmp/err" || fail "timeout: log lines not printed: $(cat "$tmp/err")"
grep -q 'NEWPASS1' "$tmp/err" "$tmp/out" && fail "timeout: password shown"
grep -q '\*\*\*\*' "$tmp/err" || fail "timeout: no mask"
[ "$(cat "$tmp/logmode")" = "-rw-------" ] || fail "timeout: log mode was $(cat "$tmp/logmode")"
grep -q '^pkill' "$tmp/calls" && fail "timeout: pkill was called: $(grep '^pkill' "$tmp/calls")"
[ ! -e "$tmp/run/bridge-once.log" ] || fail "timeout: log not deleted after it was shown"
ok "timeout: exit 1, last log lines shown with the password masked, log deleted, process stopped, no pkill"

reset hang
sleep 300 & other=$!
echo "$other" > "$tmp/qft8-others"
SECS=2 run; rc=$?
alive=no; kill -0 "$other" 2>/dev/null && alive=yes
kill -KILL "$other" 2>/dev/null; wait "$other" 2>/dev/null; rm -f "$tmp/qft8-others"
[ "$rc" -eq 1 ] || fail "other process: exit $rc"
stopped || fail "other process: the started program is still alive"
[ "$alive" = yes ] || fail "other process: a process bridge-once did not start was ended"
ok "only what bridge-once started is stopped: another process of the same user lives on"

reset running OLDPASS
mkdir -p "$tmp/kids"; cp "$root/opt/qft8/current/qFT8" "$tmp/qFT8.orig"
cat > "$root/opt/qft8/current/qFT8" <<EOT2
#!/bin/sh
echo "\$\$" > "$tmp/pid"
mkdir -p "$(dirname "$pw")"; echo NEWPASS1 > "$pw"
sleep 301 & echo "\$!" > "$tmp/kids/child"
echo "qFT8 bridge is running"; exec sleep 300
EOT2
run; rc=$?
cp "$tmp/qFT8.orig" "$root/opt/qft8/current/qFT8"
[ "$rc" -eq 0 ] || fail "child: exit $rc: $(cat "$tmp/err")"
child=$(cat "$tmp/kids/child")
if kill -0 "$child" 2>/dev/null; then kill -KILL "$child"; fail "child: a process the program started is still alive"; fi
stopped || fail "child: the started program is still alive"
ok "a process the started program starts itself (as qFT8's launcher starts Java) is stopped too"

reset running OLDPASS
QFT8_BRIDGE_PASSWORD=my-own-pass-1 run --new-password || fail "env: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/seen-env")" = unset ] || fail "env: program saw QFT8_BRIDGE_PASSWORD='$(cat "$tmp/seen-env")'"
[ "$(cat "$pw")" = NEWPASS1 ] || fail "env: the password file holds $(cat "$pw"), not the one qFT8 made"
grep -q 'my-own-pass-1' "$tmp/calls" "$tmp/qft8-args" "$tmp/out" "$tmp/err" && fail "env: the password was passed on or printed"
ok "QFT8_BRIDGE_PASSWORD in its own environment never reaches the program: it always makes its own"

for state in activating deactivating reloading; do
  reset running OLDPASS
  echo "$state" > "$tmp/active"
  run; rc=$?
  [ "$rc" -eq 1 ] || fail "$state: exit $rc"
  grep -q 'stop the bridge first' "$tmp/err" || fail "$state: message: $(cat "$tmp/err")"
  grep -q '^runuser' "$tmp/calls" && fail "$state: started a second bridge"
done
ok "refuses while the service is starting, stopping or restarting"

reset running OLDPASS
echo failed > "$tmp/active"
run || fail "failed unit: exit $?: $(cat "$tmp/err")"
ok "a failed (stopped) service does not block"

reset running OLDPASS
echo active > "$tmp/active"
run; rc=$?
[ "$rc" -eq 1 ] || fail "active: exit $rc"
grep -q 'stop the bridge first' "$tmp/err" || fail "active: message: $(cat "$tmp/err")"
grep -q '^runuser' "$tmp/calls" && fail "active: started a second bridge"
grep -q -x 'systemctl is-active qft8-bridge' "$tmp/calls" || fail "active: did not ask systemctl"
ok "refuses while the bridge service is active"

reset hang
SECS=60 bash "$script" >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -s "$tmp/pid" ] && break; sleep 0.2; done
[ -s "$tmp/pid" ] || fail "TERM: the program never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM: exit 0"
stopped || fail "TERM: the started program is still alive"
[ ! -e "$tmp/run/bridge-once.log" ] || fail "TERM: log left behind"
ok "TERM while waiting: the started program is stopped, exit non-zero, log deleted"

reset unchanged
mkdir -p "$(dirname "$pw")"; echo SECRETFILE > "$tmp/other"; ln -s "$tmp/other" "$pw"
SECS=2 run; rc=$?
[ "$rc" -eq 1 ] || fail "symlink: exit $rc"
grep -q SECRETFILE "$tmp/err" "$tmp/out" && fail "symlink: read the file behind the link"
ok "a password file that is a symbolic link is not read"

reset ignores-term
: > "$tmp/calls"
bash "$script" >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 100); do grep -q -x 'qFT8 got TERM' "$tmp/calls" && break; sleep 0.2; done
grep -q -x 'qFT8 got TERM' "$tmp/calls" || { kill -KILL "$bp" "$(cat "$tmp/pid")" 2>/dev/null; fail "TERM in stop_it: it never began stopping"; }
kill -TERM "$bp"; wait "$bp"; rc=$?
if ! stopped; then kill -KILL "$(cat "$tmp/pid")" 2>/dev/null; fail "TERM in stop_it: the started program is still alive"; fi
grep -q '^pkill' "$tmp/calls" && fail "TERM in stop_it: pkill was called"
ok "a program that ignores TERM is still killed, and a TERM while stopping does not cut the stop short"

# ===== The return to receive after the bridge it started =====
# The real bridge-radio, as the unit's stop step runs it, with a fake
# benchprobe that notes each argument on its own line and whether the bridge
# was still alive when it ran.
mkdir -p "$tmp/lib"
cp "$repo/deploy/qft8-bridge-radio.sh" "$tmp/lib/bridge-radio"; chmod 0755 "$tmp/lib/bridge-radio"
cat > "$tmp/bin/benchprobe" <<EOT
#!/bin/sh
{ echo benchprobe; for a in "\$@"; do echo "  [\$a]"; done
  if kill -0 "\$(cat "$tmp/pid" 2>/dev/null)" 2>/dev/null; then echo "  bridge alive"; else echo "  bridge stopped"; fi
} >> "$tmp/calls"
[ -e "$tmp/bp-fails" ] && { echo "benchprobe: no such port" >&2; exit 1; }
[ -e "$tmp/bp-hangs" ] && exec sleep 309
exit 0
EOT
chmod 0755 "$tmp/bin/benchprobe"
export LINK705_LIB="$tmp/lib" QFT8_BENCHPROBE="$tmp/bin/benchprobe"
envf="$root/etc/link705/qft8-bridge.env"; cp "$envf" "$tmp/env.plain"
radio_env() {
  printf 'QFT8_TX_VOLUME=10\nQFT8_BRIDGE_NAME=TestBridge\nQFT8_CAT_DEVICE=/dev/old\nQFT8_CAT_DEVICE=/dev/serial/by-id/usb-Radio port\nQFT8_CAT_BAUD=9600\nQFT8_RX_COMMAND=%s\n' "$1" > "$envf"
}
rx_want="  [cat]|  [-port]|  [/dev/serial/by-id/usb-Radio port]|  [-baud]|  [9600]|  [-cmd]|  [RX;]|  bridge stopped|"
# rx_once <label>: the return to receive ran once, after the stop, as qft8,
# through bridge-radio, with the settings file's values (the last line of a key).
rx_once() {
  [ "$(grep -c '^benchprobe' "$tmp/calls")" = 1 ] || fail "$1: benchprobe ran $(grep -c '^benchprobe' "$tmp/calls") times: $(cat "$tmp/calls")"
  [ "$(sed -n '/^benchprobe/,$p' "$tmp/calls" | sed 1d | grep '^  ' | tr '\n' '|')" = "$rx_want" ] || fail "$1: benchprobe got: $(sed -n '/^benchprobe/,$p' "$tmp/calls")"
  grep -q -x "runuser -u qft8 -- env QFT8_CAT_DEVICE=/dev/serial/by-id/usb-Radio port QFT8_CAT_BAUD=9600 QFT8_RX_COMMAND=RX; $tmp/lib/bridge-radio rx" "$tmp/calls" ||
    fail "$1: not run through bridge-radio as qft8: $(grep '^runuser' "$tmp/calls")"
}

reset running OLDPASS; radio_env 'RX;'
run || fail "rx, success: exit $?: $(cat "$tmp/err")"
rx_once "rx, success"
[ ! -s "$tmp/err" ] || fail "rx, success: printed: $(cat "$tmp/err")"
ok "success: after the bridge it started is stopped, the radio is sent its RX command through bridge-radio as qft8, port, baud and command as separate arguments"

reset hang; radio_env 'RX;'
SECS=2 run; rc=$?
[ "$rc" -eq 1 ] || fail "rx, time limit: exit $rc"
rx_once "rx, time limit"
ok "time limit: the RX command is sent after the stop; the exit stays 1"

reset running OLDPASS; radio_env 'RX;'
cat > "$root/opt/qft8/current/qFT8" <<EOT2
#!/bin/sh
echo "\$\$" > "$tmp/pid"
echo "qFT8: cannot start" ; exit 3
EOT2
run; rc=$?
cp "$tmp/qFT8.orig" "$root/opt/qft8/current/qFT8"
[ "$rc" -eq 1 ] || fail "rx, failure: exit $rc"
rx_once "rx, failure"
ok "a bridge that fails by itself: the RX command is sent after it; the exit stays 1"

reset hang; radio_env 'RX;'
SECS=60 bash "$script" >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -s "$tmp/pid" ] && break; sleep 0.2; done
[ -s "$tmp/pid" ] || fail "rx, TERM: the program never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "rx, TERM: exit 0"
rx_once "rx, TERM"
ok "a TERM while waiting: the RX command is sent after the stop"

reset running OLDPASS; radio_env 'RX;'; : > "$tmp/bp-fails"
run; rc=$?; rm -f "$tmp/bp-fails"
[ "$rc" -eq 0 ] || fail "rx fails: exit $rc: $(cat "$tmp/err")"
grep -q 'receive' "$tmp/err" || fail "rx fails: not said: $(cat "$tmp/err")"
ok "a return to receive that fails is said on stderr and does not change the exit"

reset running OLDPASS; radio_env 'RX;'; : > "$tmp/bp-hangs"
FAKE_TIMEOUT=1 run; rc=$?; rm -f "$tmp/bp-hangs"
[ "$rc" -eq 0 ] || fail "rx hangs: exit $rc: $(cat "$tmp/err")"
grep -q -x 'timeout -k 5 20' "$tmp/calls" || fail "rx hangs: not run under timeout -k 5 20: $(grep '^timeout' "$tmp/calls")"
grep -q -F 'bridge-once: the radio could not be returned to receive (bridge-radio rx, ended after its limit of 20 seconds):' "$tmp/err" || fail "rx hangs: not said: $(cat "$tmp/err")"
sleep 0.3; pgrep -f "sleep 309" >/dev/null && { pkill -f "sleep 309"; fail "rx hangs: the radio step is still running"; }
reset hang; radio_env 'RX;'; : > "$tmp/bp-hangs"
FAKE_TIMEOUT=1 SECS=2 run; rc=$?; rm -f "$tmp/bp-hangs"
[ "$rc" -eq 1 ] || fail "rx hangs after a time limit: exit $rc"
ok "a return to receive that hangs is ended by its limit (timeout -k 5 20), said, and the exit is what it would have been"

reset running OLDPASS; radio_env ''
run || fail "no RX command: exit $?: $(cat "$tmp/err")"
grep -q -E '^benchprobe|bridge-radio' "$tmp/calls" && fail "no RX command: the radio step ran: $(cat "$tmp/calls")"
cp "$tmp/env.plain" "$envf"
run || fail "no radio keys: exit $?: $(cat "$tmp/err")"
grep -q -E '^benchprobe|bridge-radio' "$tmp/calls" && fail "no radio keys: the radio step ran: $(cat "$tmp/calls")"
ok "a card whose settings name no RX command: no radio step at all"

for state in active activating; do
  reset running OLDPASS; radio_env 'RX;'; echo "$state" > "$tmp/active"
  run; rc=$?
  [ "$rc" -eq 1 ] || fail "rx, refused ($state): exit $rc"
  grep -q -E '^benchprobe|bridge-radio' "$tmp/calls" && fail "rx, refused ($state): the radio step ran: $(cat "$tmp/calls")"
done
reset running OLDPASS; radio_env 'RX;'
run extra args; rc=$?
[ "$rc" -eq 2 ] || fail "rx, bad arguments: exit $rc"
grep -q -E '^benchprobe|bridge-radio' "$tmp/calls" && fail "rx, bad arguments: the radio step ran"
mv "$root/opt/qft8/current/qFT8" "$tmp/qFT8.away"
run; rc=$?
mv "$tmp/qFT8.away" "$root/opt/qft8/current/qFT8"
[ "$rc" -eq 1 ] || fail "rx, no qFT8: exit $rc"
grep -q -E '^benchprobe|bridge-radio' "$tmp/calls" && fail "rx, no qFT8: the radio step ran"
cp "$tmp/env.plain" "$envf"
ok "refusals before the bridge is started (service not stopped, bad arguments, no qFT8) send nothing to the radio"
