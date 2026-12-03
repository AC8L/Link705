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

# run [VAR=value ...]: runs the launcher with only those QFT8_ variables set.
run() {
  env -u QFT8_TX_VOLUME -u QFT8_BRIDGE_NAME -u QFT8_WAIT_SECONDS -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD \
    PATH="$bin:$PATH" QFT8_DIR="$dir" LINK705_LIB="$tmp/lib" LINK705_ROOT="$tmp/root" "$@" bash "$launcher" >/dev/null 2>"$err"
}

setup exact
run QFT8_TX_VOLUME=10 || fail "exact arguments: launcher failed: $(cat "$err")"
want=$'--bridge\n--tx-volume\n10\n--name\nlink705\n--local-only'
[[ "$(cat "$args" 2>/dev/null)" == "$want" ]] || fail "exact arguments: got $(tr '\n' ' ' < "$args")"
ok "starts with the exact arguments; no QFT8_BRIDGE_NAME: the card's own name, link705"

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
[[ ! -s "$err" ]] || fail "no sound server: printed $(cat "$err")"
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
[ ! -s "$err" ] || fail "launcher exits, child lives on: printed $(cat "$err")"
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
[ ! -s "$err" ] || fail "TERM before qFT8 is started: printed $(cat "$err")"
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
