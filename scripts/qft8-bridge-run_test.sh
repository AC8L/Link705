#!/usr/bin/env bash
# Tests for deploy/qft8-bridge-run.sh. Each case runs the launcher with a fake
# qFT8 that records its arguments, one per line, and the XDG_RUNTIME_DIR it
# was given. A fake pactl that fails is first on PATH: the bridge needs no
# sound server, so the launcher must neither ask for one nor wait for it.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
launcher="$here/../deploy/qft8-bridge-run.sh"
tmp="$(mktemp -d)"
# No process of a fake qFT8's group may outlive the tests, whatever they find;
# never the tests' own group (a launcher that runs qFT8 in it).
own_group=$(ps -o pgid= -p $$ | tr -d ' ')
cleanup() {
  local g n
  for g in "$tmp"/*/pgid; do
    [ -s "$g" ] || continue
    n=$(cat "$g")
    [ "$n" = "$own_group" ] || kill -KILL -- "-$n" 2>/dev/null
  done
  for g in "$tmp"/*/child; do
    n=$(cat "$g" 2>/dev/null)
    case "$n" in ''|*[!0-9]*) ;; *) kill -KILL "$n" 2>/dev/null ;; esac
  done
  rm -rf "$tmp"
}
trap cleanup EXIT
# The card's own name comes from bridge-name-default in LINK705_LIB: link705.
mkdir -p "$tmp/lib" "$tmp/root"
cp "$here/../deploy/bridge-name-default.sh" "$tmp/lib/bridge-name-default"
chmod 0755 "$tmp/lib/bridge-name-default"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# setup <case>
# Leaves $bin (fake pactl), $dir (fake qFT8), $args (qFT8's recorded
# arguments), $xdg (the XDG_RUNTIME_DIR qFT8 saw), $password (the
# QFT8_BRIDGE_PASSWORD it saw), $pactl (written when pactl is called) and
# $err (stderr).
setup() {
  local c="$tmp/$1"
  bin="$c/bin"; dir="$c/qft8"; args="$c/args"; xdg="$c/xdg"; password="$c/password"; pactl="$c/pactl-called"; err="$c/stderr"
  mkdir -p "$bin" "$dir"
  printf '#!/bin/sh\necho called > "%s"\nexit 1\n' "$pactl" > "$bin/pactl"
  printf '#!/bin/sh\necho "${XDG_RUNTIME_DIR-unset}" > "%s"\nprintf "%%s" "${QFT8_BRIDGE_PASSWORD-unset}" > "%s"\nfor a in "$@"; do echo "$a"; done > "%s"\n' "$xdg" "$c/password" "$args" > "$dir/qFT8"
  chmod 0755 "$bin/pactl" "$dir/qFT8"
}

# quiet: nothing on standard error but, now and then, the one line macOS's
# bash 3.2 may print when it starts qFT8 in a group of its own ("child setpgid
# (N to N): Operation not permitted"); qFT8's own standard error must reach
# the journal, so the launcher does not hide it. Linux does not print it.
quiet() { ! grep -v -E '^.*child setpgid \([0-9]+ to [0-9]+\): Operation not permitted$' "$err" | grep -q .; }

# run [VAR=value ...]: runs the launcher with only those QFT8_ variables set.
run() {
  env -u QFT8_TX_VOLUME -u QFT8_BRIDGE_NAME -u QFT8_WAIT_SECONDS -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD \
    -u RUNTIME_DIRECTORY -u QFT8_BIND_WAIT \
    PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/lib" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" "$@" bash "$launcher" >/dev/null 2>"$err"
}

setup exact
run QFT8_TX_VOLUME=10 || fail "exact arguments: launcher failed: $(cat "$err")"
want=$'--bridge\n--tx-volume\n10\n--name\nlink705\n--local-only'
[[ "$(cat "$args" 2>/dev/null)" == "$want" ]] || fail "exact arguments: got $(tr '\n' ' ' < "$args")"
ok "starts with the exact arguments; no QFT8_BRIDGE_NAME: the card's own name, link705"

setup hat
mkdir -p "$tmp/root/dev"; : > "$tmp/root/dev/ttySC0"; : > "$tmp/root/dev/ttySC1"
run QFT8_TX_VOLUME=10 || fail "the hat's ports: launcher failed: $(cat "$err")"
rm -f "$tmp/root/dev/ttySC0" "$tmp/root/dev/ttySC1"
[[ "$(cat "$args")" == "$want"$'\n--serial-port\n/dev/ttySC0\n--serial-port\n/dev/ttySC1' ]] || fail "the hat's ports: got $(tr '\n' ' ' < "$args")"
setup hat-a
mkdir -p "$tmp/root/dev"; : > "$tmp/root/dev/ttySC0"
run QFT8_TX_VOLUME=10 || fail "radio A's port: launcher failed: $(cat "$err")"
rm -f "$tmp/root/dev/ttySC0"
[[ "$(cat "$args")" == "$want"$'\n--serial-port\n/dev/ttySC0' ]] || fail "radio A's port only: got $(tr '\n' ' ' < "$args")"
ok "the Digirig Zero hat's ports, when there, offered with --serial-port after the other arguments, ttySC0 first"

setup empty-name
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_NAME= || fail "empty name: launcher failed: $(cat "$err")"
[[ "$(sed -n 5p "$args")" == link705 ]] || fail "empty name: the name is '$(sed -n 5p "$args")'"
ok "an empty QFT8_BRIDGE_NAME: the card's own name"

setup set-name
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_NAME=TX-500MP || fail "set name: launcher failed: $(cat "$err")"
[[ "$(sed -n 5p "$args")" == TX-500MP ]] || fail "set name: the name is '$(sed -n 5p "$args")'"
grep -q -r 'Link-705' "$here/../deploy/qft8-bridge-run.sh" && fail "the launcher still names Link-705"
ok "a name that is set is used as it is; Link-705 is no fallback any more"

setup space
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_NAME="Shack radio" || fail "name with a space: launcher failed"
[[ "$(sed -n 5p "$args")" == "Shack radio" ]] || fail "name with a space: fifth argument is '$(sed -n 5p "$args")'"
[[ "$(wc -l < "$args" | tr -d ' ')" == 6 ]] || fail "name with a space: not six arguments"
ok "name with a space stays one argument"

for v in missing 0 101 abc; do
  setup "vol-$v"
  if [[ "$v" == missing ]]; then run; else run QFT8_TX_VOLUME="$v"; fi
  [[ $? -eq 1 ]] || fail "volume $v: exit status is not 1"
  grep -q 'QFT8_TX_VOLUME' "$err" || fail "volume $v: stderr does not name QFT8_TX_VOLUME"
  [[ ! -e "$args" ]] || fail "volume $v: qFT8 was started anyway"
  ok "volume $v refused"
done

setup nosound
run QFT8_TX_VOLUME=10 || fail "no sound server: launcher failed: $(cat "$err")"
[[ -e "$args" ]] || fail "no sound server: qFT8 never ran"
[[ ! -e "$pactl" ]] || fail "no sound server: the launcher asked for a sound server (pactl)"
[[ "$(cat "$xdg")" == unset ]] || fail "no sound server: qFT8 was given XDG_RUNTIME_DIR=$(cat "$xdg")"
quiet || fail "no sound server: printed $(cat "$err")"
ok "starts qFT8 at once with no sound server: no pactl, no XDG_RUNTIME_DIR made up"

setup passthrough
run QFT8_TX_VOLUME=10 XDG_RUNTIME_DIR=/run/user/77 || fail "environment: launcher failed"
[[ "$(cat "$xdg")" == /run/user/77 ]] || fail "environment: qFT8 saw XDG_RUNTIME_DIR=$(cat "$xdg")"
ok "an XDG_RUNTIME_DIR that is given reaches qFT8 unchanged"

setup password
run QFT8_TX_VOLUME=10 QFT8_BRIDGE_PASSWORD='my-own:pass/1' || fail "password: launcher failed"
[[ "$(cat "$password")" == 'my-own:pass/1' ]] || fail "password: qFT8 saw QFT8_BRIDGE_PASSWORD=$(cat "$password")"
grep -q 'my-own' "$args" "$err" && fail "password: on qFT8's command line or in a message"
ok "a password of one's own (from bridge-password.env) reaches qFT8 in its environment, on no command line"

# The launcher stays the unit's main process until every process of qFT8's
# group has gone. The fake qFT8 below writes its process group to $c/pgid and,
# as $c/mode says:
#   exit3       exits with status 3 at once
#   stubborn    starts a child that ignores TERM (its pid in $c/child), then waits
#   orphan      starts a child (its pid in $c/child) and exits 0 itself at once
#   orphan-stubborn  the same, with a child that ignores TERM
# QFT8_STOP_WAIT is short here, 2 seconds.
group_setup() {
  setup "$1"
  local c="$tmp/$1"
  pgid="$c/pgid"; child="$c/child"
  echo "$2" > "$c/mode"
  cat > "$dir/qFT8" <<EOT
#!/bin/sh
ps -o pgid= -p \$\$ | tr -d ' ' > "$pgid"
case "\$(cat "$c/mode")" in
  exit3) exit 3 ;;
  stubborn) sh -c 'trap "" TERM; echo \$\$ > "\$1"; while :; do sleep 0.2; done' sh "$child" & wait ;;
  orphan) sleep 300 & echo \$! > "$child"; exit 0 ;;
  orphan-stubborn)
    # It exits only once its child ignores TERM.
    sh -c 'trap "" TERM; echo \$\$ > "\$1"; while :; do sleep 0.2; done' sh "$child" &
    while [ ! -s "$child" ]; do sleep 0.1; done; exit 0 ;;
esac
EOT
  chmod 0755 "$dir/qFT8"
}

# start_bg: the launcher in the background, its pid in $lpid; waits until
# qFT8 has written its process group and its child.
start_bg() {
  env -u QFT8_BRIDGE_NAME -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD \
    PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/lib" LINK705_ROOT="$tmp/root" \
    QFT8_TX_VOLUME=10 QFT8_STOP_WAIT=2 bash "$launcher" >/dev/null 2>"$err" &
  lpid=$!
  local i
  for ((i = 0; i < 50; i++)); do [ -s "$pgid" ] && [ -s "$child" ] && return 0; sleep 0.1; done
  fail "the fake qFT8 did not start"
}

# group_gone: no process of qFT8's group is left.
group_gone() { ! kill -0 -- "-$(cat "$pgid")" 2>/dev/null; }

# alive <pid>: running and not a zombie.
alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1; case "$s" in Z*|'') return 1 ;; esac; return 0; }

group_setup stubborn stubborn
start_bg
kill -TERM "$lpid"
sleep 1
alive "$lpid" || fail "TERM, a child that ignores it: the launcher ended while the child lived"
alive "$(cat "$child")" || fail "TERM, a child that ignores it: the child is gone before the limit"
wait "$lpid"; rc=$?
[ "$rc" -eq 143 ] || fail "TERM, a child that ignores it: exit $rc, not 143"
alive "$(cat "$child")" && fail "TERM, a child that ignores it: the child lives on after the launcher"
group_gone || fail "TERM, a child that ignores it: a process of the group is left"
grep -q -x 'qft8-bridge-run: qFT8 did not end within 2 seconds; killed' "$err" || fail "TERM, a child that ignores it: stderr was: $(cat "$err")"
ok "TERM, with a child of qFT8 that ignores it: the launcher waits for it, kills it after the limit, says so, exits 143"

group_setup hup stubborn
start_bg
kill -HUP "$lpid"
wait "$lpid"; rc=$?
[ "$rc" -eq 129 ] || fail "HUP: exit $rc, not 129"
group_gone || fail "HUP: a process of the group is left"
ok "HUP is passed on the same way; exit 129"

group_setup orphan orphan
start_bg
wait "$lpid"; rc=$?
[ "$rc" -eq 0 ] || fail "launcher exits, child lives on: exit $rc, not 0 ($(cat "$err"))"
alive "$(cat "$child")" && fail "launcher exits, child lives on: the child is still there"
group_gone || fail "launcher exits, child lives on: a process of the group is left"
quiet || fail "launcher exits, child lives on: printed $(cat "$err")"
ok "qFT8's launcher exits by itself while its child lives on: the child is ended before the launcher exits, with qFT8's status"

group_setup orphan-stubborn orphan-stubborn
start_bg
sleep 1
alive "$lpid" || fail "launcher exits, a child that ignores TERM: the launcher did not wait for it"
wait "$lpid"; rc=$?
[ "$rc" -eq 0 ] || fail "launcher exits, a child that ignores TERM: exit $rc, not 0"
group_gone || fail "launcher exits, a child that ignores TERM: a process of the group is left"
grep -q 'did not end within 2 seconds; killed' "$err" || fail "launcher exits, a child that ignores TERM: stderr was: $(cat "$err")"
ok "qFT8's launcher exits while a child that ignores TERM lives on: killed after the limit"

group_setup exit3 exit3
: > "$child"; echo none > "$child"
start_bg
wait "$lpid"; rc=$?
[ "$rc" -eq 3 ] || fail "qFT8 exits 3: the launcher's exit is $rc"
group_gone || fail "qFT8 exits 3: a process of the group is left"
ok "qFT8's own exit status is passed on (3)"

setup exit0
run QFT8_TX_VOLUME=10; rc=$?
[ "$rc" -eq 0 ] || fail "qFT8 exits 0: the launcher's exit is $rc"
ok "qFT8's own exit status is passed on (0)"

# A signal before qFT8 has been started: qFT8 is not started, and the exit is
# the signal's. The window is a few lines wide, so a copy of the launcher is
# signalled from inside it: right after the traps are set.
# inject <case> <line of the launcher> <before|after>: $c/launcher, a copy with
# "kill -TERM $$" put before or after that line.
inject() {
  local c="$tmp/$1"
  awk -v l="$2" -v w="$3" '
    $0 == l && w == "before" { print "kill -TERM $$" }
    { print }
    $0 == l && w == "after" { print "kill -TERM $$" }' "$launcher" > "$c/launcher"
  grep -q -x 'kill -TERM \$\$' "$c/launcher" || fail "inject: the line '$2' is not in the launcher"
}
# run_copy [VAR=value ...]: as run, with the copy.
run_copy() {
  env -u QFT8_BRIDGE_NAME -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD \
    PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/lib" LINK705_ROOT="$tmp/root" \
    QFT8_TX_VOLUME=10 "$@" bash "$c/launcher" >/dev/null 2>"$err"
}

setup early; c="$tmp/early"
inject early "trap 'on_signal HUP' HUP" after
run_copy QFT8_STOP_WAIT=2; rc=$?
[ "$rc" -eq 143 ] || fail "TERM before qFT8 is started: exit $rc, not 143 ($(cat "$err"))"
[ ! -e "$args" ] || fail "TERM before qFT8 is started: qFT8 was started all the same"
quiet || fail "TERM before qFT8 is started: printed $(cat "$err")"
ok "a signal before qFT8 is started: qFT8 is not started, exit 143"

# A signal after that check but before the group is known is passed on as
# soon as qFT8 has started: no wait for the limit, no KILL.
setup late; c="$tmp/late"
printf '#!/bin/sh\nps -o pgid= -p $$ | tr -d " " > "%s"\nsleep 300 &\nwait\n' "$c/pgid" > "$dir/qFT8"
inject late "set -m" before
SECONDS=0
# A watchdog: a launcher that never passes the signal on would wait for qFT8
# for ever; its group is killed after 8 seconds so the test fails instead.
( for ((i = 0; i < 80; i++)); do sleep 0.1; [ -e "$c/done" ] && exit 0; done
  [ -s "$c/pgid" ] && kill -KILL -- "-$(cat "$c/pgid")" 2>/dev/null ) &
dog=$!
run_copy QFT8_STOP_WAIT=2; rc=$?
took=$SECONDS
: > "$c/done"; wait "$dog" 2>/dev/null
[ "$rc" -eq 143 ] || fail "TERM just before qFT8 starts: exit $rc, not 143 ($(cat "$err"))"
grep -q 'killed' "$err" && fail "TERM just before qFT8 starts: it was not passed on; qFT8 was killed after the limit"
[ "$took" -lt 2 ] || fail "TERM just before qFT8 starts: the launcher took $took seconds"
# qFT8 may have ended before it wrote its group; then nothing of it is left.
[ -s "$c/pgid" ] && kill -0 -- "-$(cat "$c/pgid")" 2>/dev/null && fail "TERM just before qFT8 starts: a process of the group is left"
ok "a signal just before qFT8 starts is passed on to it once it has: exit 143, no KILL"

# QFT8_STOP_WAIT counts only as a whole number from 1 to 10; anything else is
# 10, so systemd's own KILL (TimeoutStopSec=30) can never come first. A fake
# sleep that returns at once counts the launcher's ticks of 0.2 seconds; the
# fake qFT8 exits leaving a child that ignores TERM (its own sleep is the real
# one).
stop_wait() {
  local name=$1 value=$2 want=$3
  setup "$name"; local c="$tmp/$name"
  printf '#!/bin/sh\necho tick >> "%s"\nexit 0\n' "$c/ticks" > "$bin/sleep"
  cat > "$dir/qFT8" <<EOT
#!/bin/sh
ps -o pgid= -p \$\$ | tr -d ' ' > "$c/pgid"
sh -c 'trap "" TERM; echo \$\$ > "\$1"; while :; do /bin/sleep 0.2; done' sh "$c/child" &
while [ ! -s "$c/child" ]; do /bin/sleep 0.1; done
exit 0
EOT
  chmod 0755 "$bin/sleep" "$dir/qFT8"
  env -u QFT8_BRIDGE_NAME -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD \
    PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/lib" LINK705_ROOT="$tmp/root" \
    QFT8_TX_VOLUME=10 QFT8_STOP_WAIT="$value" bash "$launcher" >/dev/null 2>"$err"
  grep -q -x "qft8-bridge-run: qFT8 did not end within $want seconds; killed" "$err" ||
    fail "QFT8_STOP_WAIT='$value': not $want seconds: $(cat "$err")"
  local t; t=$(wc -l < "$c/ticks" | tr -d ' ')
  [ "$t" -ge $((want * 5)) ] && [ "$t" -le $((want * 5 + 25)) ] || fail "QFT8_STOP_WAIT='$value': $t ticks for $want seconds"
}
stop_wait wait11 11 10
stop_wait wait0 0 10
stop_wait waitabc abc 10
stop_wait waitempty '' 10
stop_wait wait3 3 3
ok "QFT8_STOP_WAIT: 3 is 3 seconds; 11, 0, abc and empty are 10"

grep -q '^exec \./qFT8' "$launcher" && fail "the launcher still execs qFT8"
grep -q 'QFT8_STOP_WAIT' "$launcher" || fail "the launcher's header does not name QFT8_STOP_WAIT"
ok "qFT8 is not exec'd: the launcher stays the unit's main process"

# --- The bridge binds (Tailscale) ---
# Each case has a lib directory of its own with a fake tailscale-bind (or none);
# the cases above run with no tailscale-bind at all. $c/asks counts the asks.
today=$'--bridge\n--tx-volume\n10\n--name\nlink705\n--local-only'
# mklib <case> <script body>: $tmp/<case>/lib with bridge-name-default and a
# tailscale-bind that counts its asks and then runs the body.
mklib() {
  local c="$tmp/$1"
  mkdir -p "$c/lib"
  cp "$tmp/lib/bridge-name-default" "$c/lib/"
  printf '#!/bin/bash\necho ask >> "%s/asks"\n%s\n' "$c" "$2" > "$c/lib/tailscale-bind"
  chmod 0755 "$c/lib/tailscale-bind"
}
asks() { [ -f "$tmp/$1/asks" ] && wc -l < "$tmp/$1/asks" | tr -d ' ' || echo 0; }
# program <root>: Tailscale's program installed under that root, as the
# launcher looks for it (opt/tailscale/current/tailscaled).
program() { mkdir -p "$1/opt/tailscale/tailscale_1.106.5_arm64"; : > "$1/opt/tailscale/tailscale_1.106.5_arm64/tailscaled"; ln -sfn tailscale_1.106.5_arm64 "$1/opt/tailscale/current"; }
# switch <case> on|off, joined <case>, net <case> <mode>: the three files the wait reads.
mkdir -p "$tmp/run" "$tmp/root/etc/link705"
now() { date +%s; }
# hnow: seconds with milliseconds (perl exists on macOS and the Pi); lapse <t0>: seconds since.
hnow() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
lapse() { awk -v a="$1" -v b="$(hnow)" 'BEGIN { printf "%.3f", b - a }'; }
# lt <a> <b>: a < b as numbers. The margin allowed over a bound is 0.5 second.
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a < b) }'; }
MARGIN=0.5

setup bind-none; mkdir -p "$tmp/bind-none/rt"
run QFT8_TX_VOLUME=10 RUNTIME_DIRECTORY="$tmp/bind-none/rt" || fail "no helper: launcher failed"
quiet || fail "no tailscale-bind: printed $(cat "$err")"
[[ "$(cat "$tmp/bind-none/rt/bind")" == all ]] || fail "no tailscale-bind: bind file is '$(cat "$tmp/bind-none/rt/bind" 2>&1)'"
ok "no tailscale-bind in LINK705_LIB: today's arguments, bind file 'all', nothing on standard error"

setup bind-no; mklib bind-no 'exit 1'; mkdir -p "$tmp/bind-no/rt"
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-no/lib" RUNTIME_DIRECTORY="$tmp/bind-no/rt" || fail "answer no: launcher failed"
[[ "$(cat "$args")" == "$today" ]] || fail "answer no: got $(tr '\n' ' ' < "$args")"
[[ "$(cat "$tmp/bind-no/rt/bind")" == all ]] || fail "answer no: bind file is not 'all'"
ok "tailscale-bind exits 1: today's arguments, bind file 'all'"

setup bind-yes; mklib bind-yes 'echo 100.101.102.103'; mkdir -p "$tmp/bind-yes/rt"
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-yes/lib" RUNTIME_DIRECTORY="$tmp/bind-yes/rt" || fail "address: launcher failed: $(cat "$err")"
[[ "$(cat "$args")" == "$today"$'\n--bind\n100.101.102.103' ]] || fail "address: got $(tr '\n' ' ' < "$args")"
[[ "$(cat "$tmp/bind-yes/rt/bind")" == 100.101.102.103 ]] || fail "address: bind file is not the address"
quiet || fail "address: printed $(cat "$err")"
ok "an address: --bind ADDRESS after --local-only; the bind file holds it"

n=0
for answer in '100.101.102.103; rm -rf /' $'100.101.102.103\n100.101.102.104' 10.0.0.1 100.63.0.1 100.128.0.1 100.101.102.256 100.101.102 ' 100.101.102.103' '100.101.102.103 ' 100.101.102.1030 100.064.1.1 '' '$(id)' ::1; do
  n=$((n + 1)); k="bind-bad$n"
  setup "$k"; mklib "$k" "printf '%s\\n' $(printf %q "$answer")"
  run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/$k/lib" || fail "bad answer '$answer': launcher failed"
  [[ "$(cat "$args")" == "$today" ]] || fail "bad answer '$answer': got $(tr '\n' ' ' < "$args")"
done
setup bind-ok-edge; mklib bind-ok-edge 'echo 100.127.255.255'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-ok-edge/lib" || fail "edge: launcher failed"
[[ "$(tail -n 2 "$args" | tr '\n' ' ')" == "--bind 100.127.255.255 " ]] || fail "100.127.255.255 is in 100.64.0.0/10: got $(tr '\n' ' ' < "$args")"
setup bind-ok-edge2; mklib bind-ok-edge2 'echo 100.64.0.0'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-ok-edge2/lib" || fail "edge: launcher failed"
[[ "$(tail -n 2 "$args" | tr '\n' ' ')" == "--bind 100.64.0.0 " ]] || fail "100.64.0.0 is in 100.64.0.0/10"
ok "an answer that is not one line with an address of 100.64.0.0/10 is ignored; the edges 100.64.0.0 and 100.127.255.255 are accepted"

setup bind-fail-exit; mklib bind-fail-exit 'echo 100.101.102.103; exit 3'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-fail-exit/lib" || fail "address with failing exit: launcher failed"
[[ "$(cat "$args")" == "$today" ]] || fail "an address with exit status 3 is no answer: got $(tr '\n' ' ' < "$args")"
ok "an address printed by a helper that exits other than 0 is no answer"

# A hanging helper: the start goes on at the latest QFT8_BIND_WAIT + 2 seconds
# after the launcher began asking (2 seconds when no wait is in force), and no
# process of the helper is left behind (its sleep, in its own pid file).
hang_body='echo $$ > "'"$tmp"'/$CASE.pid"; sleep 30 & echo $! > "'"$tmp"'/$CASE.sleep"; wait'
setup bind-hang; mklib bind-hang "${hang_body//\$CASE/bind-hang}"
printf 'off\n' > "$tmp/root/etc/link705/tailscale"
t0=$(hnow)
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-hang/lib" || fail "hanging helper: launcher failed"
t=$(lapse "$t0")
[[ "$(cat "$args")" == "$today" ]] || fail "hanging helper: got $(tr '\n' ' ' < "$args")"
lt "$t" "$(awk -v m=$MARGIN 'BEGIN{print 2+m}')" || fail "hanging helper, switch off: the start took $t seconds (2 + $MARGIN allowed)"
quiet || fail "hanging helper: printed $(cat "$err")"
sleep 0.3
kill -0 "$(cat "$tmp/bind-hang.sleep")" 2>/dev/null && fail "hanging helper: its sleep was left behind"
ok "a hanging tailscale-bind, no wait in force: today's arguments within 2 seconds (took $t), no process left"

# Switch on, joined, client; the helper hangs; QFT8_BIND_WAIT=1: within 3 seconds.
k=bind-hang-wait; setup "$k"; mklib "$k" "${hang_body//\$CASE/$k}"
r="$tmp/$k/root"; u="$tmp/$k/run"; mkdir -p "$r/etc/link705" "$u"
printf 'on\n' > "$r/etc/link705/tailscale"; : > "$r/etc/link705/tailscale.state"; printf 'client\n' > "$u/net"; program "$r"
t0=$(hnow)
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/$k/lib" LINK705_ROOT="$r" LINK705_RUN="$u" QFT8_BIND_WAIT=1 || fail "hanging helper in a wait: launcher failed"
t=$(lapse "$t0")
[[ "$(cat "$args")" == "$today" ]] || fail "hanging helper in a wait: got $(tr '\n' ' ' < "$args")"
lt "$t" "$(awk -v m=$MARGIN 'BEGIN{print 3+m}')" || fail "hanging helper in a wait: the start took $t seconds (3 + $MARGIN allowed)"
quiet || fail "hanging helper in a wait: printed $(cat "$err")"
sleep 0.3
kill -0 "$(cat "$tmp/$k.sleep")" 2>/dev/null && fail "hanging helper in a wait: its sleep was left behind"
ok "a hanging tailscale-bind during a wait of 1 second: today's arguments within 3 seconds (took $t), no process left"

# Drift: with a slow sleep every tick costs three times what the launcher counts
# (0.1 s counted, 0.3 s spent), so a limit kept on ticks alone would hold the
# start for about 9 seconds. The clock limit must still hold: within 3 seconds
# + one slow tick (0.3) + the margin = 3.8 seconds. Only the launcher gets the
# slow sleep first on PATH (the helper's own sleep is killed with its group).
k=bind-hang-slow; setup "$k"; mklib "$k" "${hang_body//\$CASE/$k}"
printf '#!/bin/sh\n/bin/sleep "$@"\n/bin/sleep 0.2\n' > "$bin/sleep"; chmod 0755 "$bin/sleep"
r="$tmp/$k/root"; u="$tmp/$k/run"; mkdir -p "$r/etc/link705" "$u"
printf 'on\n' > "$r/etc/link705/tailscale"; : > "$r/etc/link705/tailscale.state"; printf 'client\n' > "$u/net"; program "$r"
t0=$(hnow)
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/$k/lib" LINK705_ROOT="$r" LINK705_RUN="$u" QFT8_BIND_WAIT=1 || fail "slow sleep: launcher failed"
t=$(lapse "$t0")
[[ "$(cat "$args")" == "$today" ]] || fail "slow sleep: got $(tr '\n' ' ' < "$args")"
lt "$t" 3.8 || fail "slow sleep: the start took $t seconds (3.8 allowed): the limit is kept on ticks, not on the clock"
quiet || fail "slow sleep: printed $(cat "$err")"
/bin/sleep 0.5
kill -0 "$(cat "$tmp/$k.sleep")" 2>/dev/null && fail "slow sleep: the helper's sleep was left behind"
ok "slow sleep (3 times the counted time per tick), hanging helper, wait of 1 second: today's arguments within 3.8 seconds (took $t)"

setup bind-off; mklib bind-off 'exit 1'
printf 'off\n' > "$tmp/root/etc/link705/tailscale"; : > "$tmp/root/etc/link705/tailscale.state"; printf 'client\n' > "$tmp/run/net"; program "$tmp/root"
t0=$(hnow)
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-off/lib" QFT8_BIND_WAIT=5 || fail "switch off: launcher failed"
t=$(lapse "$t0")
[[ "$(asks bind-off)" == 1 ]] || fail "switch off: asked $(asks bind-off) times"
lt "$t" 1 || fail "switch off: waited ($t s)"
ok "switch off: asked once, no wait"

# Joined and on and client: the launcher waits, asking once a second.
printf 'on\n' > "$tmp/root/etc/link705/tailscale"
setup bind-third; mklib bind-third 'if [ "$(wc -l < "'"$tmp"'/bind-third/asks" | tr -d " ")" -ge 3 ]; then echo 100.101.102.103; else exit 1; fi'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-third/lib" QFT8_BIND_WAIT=5 || fail "third ask: launcher failed"
[[ "$(cat "$args")" == "$today"$'\n--bind\n100.101.102.103' ]] || fail "third ask: got $(tr '\n' ' ' < "$args")"
[[ "$(asks bind-third)" == 3 ]] || fail "third ask: asked $(asks bind-third) times"
ok "switch on, joined, client: waits, asks again, binds when the answer arrives (3rd ask)"

setup bind-never; mklib bind-never 'exit 1'
t0=$(now)
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-never/lib" QFT8_BIND_WAIT=1 || fail "never: launcher failed"
t=$(( $(now) - t0 ))
[[ "$(cat "$args")" == "$today" ]] || fail "never: got $(tr '\n' ' ' < "$args")"
[[ "$t" -ge 1 && "$t" -le 3 ]] || fail "never: waited $t seconds for QFT8_BIND_WAIT=1"
ok "the answer never arrives: today's arguments after about QFT8_BIND_WAIT seconds ($t s)"

setup bind-wait0; mklib bind-wait0 'exit 1'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-wait0/lib" QFT8_BIND_WAIT=0 || fail "wait 0: launcher failed"
[[ "$(asks bind-wait0)" == 1 ]] || fail "QFT8_BIND_WAIT=0: asked $(asks bind-wait0) times"
ok "QFT8_BIND_WAIT=0: asked once, no wait"

# No wait unless all three say so.
for missing in switch state net notclient program link; do
  k="bind-nowait-$missing"; setup "$k"; mklib "$k" 'exit 1'
  r="$tmp/$k/root"; u="$tmp/$k/run"; mkdir -p "$r/etc/link705" "$u"
  printf 'on\n' > "$r/etc/link705/tailscale"; : > "$r/etc/link705/tailscale.state"; printf 'client\n' > "$u/net"; program "$r"
  case "$missing" in
    switch) rm "$r/etc/link705/tailscale" ;;
    state) rm "$r/etc/link705/tailscale.state" ;;
    net) rm "$u/net" ;;
    notclient) printf 'ap\n' > "$u/net" ;;
    program) rm -rf "$r/opt/tailscale" ;;
    link) rm -rf "$r/opt/tailscale/tailscale_1.106.5_arm64" ;;
  esac
  t0=$(hnow)
  run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/$k/lib" LINK705_ROOT="$r" LINK705_RUN="$u" QFT8_BIND_WAIT=5 || fail "$missing missing: launcher failed"
  t=$(lapse "$t0")
  lt "$t" 1 && [[ "$(asks "$k")" == 1 ]] || fail "$missing: waited ($t s, $(asks "$k") asks)"
  quiet || fail "$missing: printed on standard error: $(cat "$err")"
done
ok "no wait when the switch is not on, tailscale.state is missing, net is not client, or Tailscale's program is not installed (no current, or a link to nothing); a missing file prints nothing"

setup bind-again; mklib bind-again 'if [ ! -e "'"$tmp"'/bind-again/first" ]; then touch "'"$tmp"'/bind-again/first"; echo 100.101.102.103; else exit 1; fi'
printf 'off\n' > "$tmp/root/etc/link705/tailscale"
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-again/lib" || fail "first start failed"
[[ "$(tail -n 1 "$args")" == 100.101.102.103 ]] || fail "first start did not bind"
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/bind-again/lib" || fail "second start failed"
[[ "$(cat "$args")" == "$today" ]] || fail "second start: got $(tr '\n' ' ' < "$args")"
ok "nothing is remembered between starts: the second start asks again and gets today's arguments"

setup rt-unset; mklib rt-unset 'echo 100.101.102.103'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/rt-unset/lib" || fail "RUNTIME_DIRECTORY unset: launcher failed"
quiet || fail "RUNTIME_DIRECTORY unset: printed $(cat "$err")"
[[ "$(tail -n 1 "$args")" == 100.101.102.103 ]] || fail "RUNTIME_DIRECTORY unset: no --bind"
setup rt-bad; mklib rt-bad 'echo 100.101.102.103'
run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/rt-bad/lib" RUNTIME_DIRECTORY="$tmp/rt-bad/no/such/dir" || fail "RUNTIME_DIRECTORY not writable: launcher failed"
[[ "$(tail -n 1 "$args")" == 100.101.102.103 ]] || fail "RUNTIME_DIRECTORY not writable: no --bind"
grep -q 'qft8-bridge-run: ' "$err" || fail "RUNTIME_DIRECTORY not writable: not said on standard error"
[[ "$(grep -c -v 'child setpgid (' "$err")" == 1 ]] || fail "RUNTIME_DIRECTORY not writable: more than one line: $(cat "$err")"
ok "RUNTIME_DIRECTORY unset: silent; not writable: one line on standard error; the start goes on"

# QFT8_BIND_WAIT that is not a whole number from 0 to 60 is 15. What this proves:
# a wait is in force (the helper answers on its 2nd ask, a second later, so the
# value is not 0 and not unusable). It does not tell 15 from another value.
for v in 61 abc '' 100 -1; do
  k="bind-parse-${v:-empty}"; setup "$k"
  mklib "$k" 'if [ "$(wc -l < "'"$tmp/$k"'/asks" | tr -d " ")" -ge 2 ]; then echo 100.101.102.103; else exit 1; fi'
  r="$tmp/$k/root"; u="$tmp/$k/run"; mkdir -p "$r/etc/link705" "$u"
  printf 'on\n' > "$r/etc/link705/tailscale"; : > "$r/etc/link705/tailscale.state"; printf 'client\n' > "$u/net"; program "$r"
  run QFT8_TX_VOLUME=10 LINK705_LIB="$tmp/$k/lib" LINK705_ROOT="$r" LINK705_RUN="$u" QFT8_BIND_WAIT="$v" || fail "QFT8_BIND_WAIT='$v': launcher failed"
  [[ "$(tail -n 1 "$args")" == 100.101.102.103 ]] || fail "QFT8_BIND_WAIT='$v': no wait was in force"
done
ok "QFT8_BIND_WAIT 61, abc, empty, 100 and -1: a wait is in force (15), not 0"

# A signal during the wait: qFT8 is not started.
for sg in TERM INT HUP; do
  k="bind-sig-$sg"; setup "$k"; mklib "$k" 'exit 1'
  r="$tmp/$k/root"; u="$tmp/$k/run"; mkdir -p "$r/etc/link705" "$u"
  printf 'on\n' > "$r/etc/link705/tailscale"; : > "$r/etc/link705/tailscale.state"; printf 'client\n' > "$u/net"; program "$r"
  # Job control on: a background job of a script otherwise starts with INT ignored.
  set -m
  env -u RUNTIME_DIRECTORY PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/$k/lib" LINK705_ROOT="$r" LINK705_RUN="$u" \
    QFT8_TX_VOLUME=10 QFT8_BIND_WAIT=30 bash "$launcher" >/dev/null 2>"$err" &
  lp=$!
  set +m
  for _ in $(seq 1 50); do [ "$(asks "$k")" -ge 2 ] && break; sleep 0.1; done
  [ "$(asks "$k")" -ge 2 ] || { kill -KILL "$lp" 2>/dev/null; fail "$sg during the wait: the launcher never waited"; }
  kill -s "$sg" "$lp"
  t0=$(now)
  wait "$lp"; rc=$?
  [[ $(( $(now) - t0 )) -le 2 ]] || fail "$sg during the wait: the launcher did not end at once"
  case "$sg" in TERM) want_rc=143 ;; INT) want_rc=130 ;; HUP) want_rc=129 ;; esac
  [[ "$rc" == "$want_rc" ]] || fail "$sg during the wait: exit $rc, not $want_rc"
  [[ ! -e "$args" ]] || fail "$sg during the wait: qFT8 was started"
done
ok "TERM, INT or HUP during the wait: exit 143, 130 or 129, qFT8 not started"

grep -q 'QFT8_BIND_WAIT' "$launcher" || fail "the launcher's header does not name QFT8_BIND_WAIT"
ok "the launcher's header names QFT8_BIND_WAIT"
