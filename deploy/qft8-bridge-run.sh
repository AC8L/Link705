#!/usr/bin/env bash
# Start qFT8 as a bridge. Run by qft8-bridge.service as user qft8.
#
# Environment:
#   QFT8_TX_VOLUME     required by qFT8, 1 to 100: the sound level it tries
#                      to set for transmitting. On the TX-500MP's sound card
#                      it has no effect; there the real level is
#                      QFT8_SPEAKER_LEVEL, applied by the service unit when
#                      the settings name it (see docs/pi-setup.md)
#   QFT8_BRIDGE_NAME   name shown to qFT8; empty or missing: the
#                      card's own, link705 (bridge-name-default)
#   QFT8_DIR           directory holding the qFT8 program (default /opt/qft8/current)
#   QFT8_STOP_WAIT     for the tests only: the seconds given to qFT8 to end,
#                      a whole number from 1 to 10; anything else, and
#                      anything above 10, is 10 (so systemd's own KILL, at
#                      TimeoutStopSec=30, never comes first)
#   QFT8_BIND_WAIT     whole seconds from 0 to 60 (anything else is 15):
#                      how long a start waits for the Tailscale address,
#                      see below
#   LINK705_LIB        where the card's helpers are (default
#                      /usr/local/lib/link705)
#   LINK705_ROOT, LINK705_RUN
#                      for the tests only: the prefix of /etc/link705
#                      (default empty) and the directory /run/link705
#   RUNTIME_DIRECTORY  set by systemd (RuntimeDirectory=qft8-bridge): where
#                      the bind file is written
#
# qFT8 uses the sound card directly and needs no sound server (bench,
# 2026-12-01). The rest of the environment is passed on to qFT8 unchanged.
# The bridge accepts connections from the local network only (--local-only
# is always given). The Digirig Zero hat's serial ports, /dev/ttySC0 and
# /dev/ttySC1, are offered with --serial-port when they are there
# (LINK705_ROOT is put in front of the path for that check, in the tests).
#
# Which address qFT8 listens on: before every start this script asks
# $LINK705_LIB/tailscale-bind bridge. When it exits 0 and prints one line, an
# IPv4 address of 100.64.0.0/10 (this script checks that form itself), qFT8
# is also given --bind with that address, so that the bridge listens on the
# Tailscale address only. Anything else (no tailscale-bind, exit 1, a
# different answer, no answer in time) is no address, and qFT8
# starts with the arguments it has always had. Nothing is remembered between
# starts: an address qFT8 cannot bind to ends it at once, and the start two
# seconds later asks again. Only when the switch file
# $LINK705_ROOT/etc/link705/tailscale says "on" on its first line, the card
# has joined (tailscale.state exists), $LINK705_RUN/net says "client" on
# its first line and Tailscale's program is installed
# ($LINK705_ROOT/opt/tailscale/current/tailscaled is there), a start with no
# address yet waits for it, asking about once
# a second, for up to QFT8_BIND_WAIT seconds; otherwise it does not wait at
# all. Whatever the helper does, qFT8 is started at the latest QFT8_BIND_WAIT
# + 2 seconds after the first ask began (2 seconds when no wait is in
# force): an ask is cut at 2 seconds or at what is left of that time, and
# what the helper started goes with it. The limit is also kept on the clock
# (whole seconds, so at most one tick late), not on the ticks alone. The helper is run in the background
# and polled, not under the timeout program in the foreground, because the
# traps below would not run until it had ended. What was
# decided is written to $RUNTIME_DIRECTORY/bind as one line, the address or
# "all" (when RUNTIME_DIRECTORY is not set nothing is written; when the file
# cannot be written that is said on standard error and nothing else changes).
#
# qFT8 is a launcher (a shell script) that runs Java, and Java holds the
# serial port. This script does not exec qFT8: it starts it as a process
# group of its own and stays the unit's main process until every process of
# that group has gone. systemd runs the unit's after-stop step (the return to
# receive) once the main process has exited, so that step then always finds
# the port free.
# - TERM, INT and HUP to this script are passed on to the group.
# - From that signal, or from the moment qFT8's launcher exits by itself (what
#   is left of the group is then sent TERM), the group has 10 seconds to end;
#   then it is sent KILL, and this script waits up to 5 seconds more for it to
#   go. qft8-bridge.service's TimeoutStopSec is above those 15 seconds.
# - The exit is qFT8's own status when it ended by itself; 143, 130 or 129
#   after TERM, INT or HUP (qft8-bridge.service counts those as a clean stop).
# - A signal before qFT8 has been started: qFT8 is not started, and the exit
#   is that signal's. One that comes after that check, before qFT8's group is
#   known, is passed on to the group as soon as qFT8 has started.
set -eu

volume="${QFT8_TX_VOLUME:-}"
name="${QFT8_BRIDGE_NAME:-}"
dir="${QFT8_DIR:-/opt/qft8/current}"
lib="${LINK705_LIB:-/usr/local/lib/link705}"

case "$volume" in
  ''|*[!0-9]*) volume_ok=no ;;
  *) if [ "$volume" -ge 1 ] && [ "$volume" -le 100 ]; then volume_ok=yes; else volume_ok=no; fi ;;
esac
if [ "$volume_ok" = no ]; then
  echo "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100 (got '${volume}')" >&2
  exit 1
fi

if [ -z "$name" ]; then
  name=$("$lib/bridge-name-default") || { echo "qft8-bridge-run: $lib/bridge-name-default did not run" >&2; exit 1; }
fi

bind_wait=${QFT8_BIND_WAIT:-15}
case "$bind_wait" in
  ''|*[!0-9]*|???*) bind_wait=15 ;;
  *) bind_wait=$((10#$bind_wait)); [ "$bind_wait" -le 60 ] || bind_wait=15 ;;
esac

wait_limit=${QFT8_STOP_WAIT:-10}
case "$wait_limit" in
  ''|*[!0-9]*|???*) wait_limit=10 ;;
  *) wait_limit=$((10#$wait_limit)); [ "$wait_limit" -ge 1 ] && [ "$wait_limit" -le 10 ] || wait_limit=10 ;;
esac

cd "$dir"
set +e

# The first signal decides the exit; each one is passed on to the group.
sig=""; group=""
on_signal() {
  [ -n "$sig" ] || sig=$1
  [ -z "$group" ] || kill -s "$1" -- "-$group" 2>/dev/null
}
trap 'on_signal TERM' TERM
trap 'on_signal INT' INT
trap 'on_signal HUP' HUP

# exit_for_signal: the exit after a signal, if one came.
exit_for_signal() {
  case "$sig" in
    TERM) exit 143 ;;
    INT) exit 130 ;;
    HUP) exit 129 ;;
  esac
}
# A signal so far: qFT8 is not started.
exit_for_signal

# The address to bind to, if Tailscale is in force: asked of tailscale-bind,
# which says it on one line and exits 0, or says nothing and exits 1. It
# comes between this question and qFT8's start; a signal that comes while
# waiting for it ends the launcher as one before the start does.
root="${LINK705_ROOT:-}"
run_dir="${LINK705_RUN:-/run/link705}"
addr_re='^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
bind_answer=""
bind_out=$(mktemp "${RUNTIME_DIRECTORY:-/tmp}/bind-answer.XXXXXX" 2>/dev/null || mktemp 2>/dev/null) || bind_out=""
helper_pid=""
cleanup_ask() {
  [ -z "$helper_pid" ] || kill -KILL -- "-$helper_pid" 2>/dev/null
  [ -z "$bind_out" ] || rm -f "$bind_out"
}
trap cleanup_ask EXIT

# Time is counted in ticks of 0.1 second ($ticks; sleep and the polling below
# are the only things that wait). qFT8 is started at the latest $bind_wait + 2
# seconds after the first ask began, whatever the helper does: bind_budget is
# that, in ticks, and each ask is cut at 2 seconds or at what is left of it
# (never under 0.2 second).
ticks=0; bind_budget=0
# The clock is the limit that always holds: a tick costs more than the 0.1
# second counted (starting sleep and the other commands of a pass), more so
# on a slow card. bash's SECONDS steps at whole seconds of the system clock,
# so when SECONDS - s0 reaches N the real time gone is more than N-1 and at
# most N seconds: a healthy helper always gets more than 1 second, even with
# no wait in force, and qFT8 is started at the latest $bind_wait + 2 seconds
# after the asking began, plus at most one tick. clock_up is true then.
s0=$SECONDS; bind_limit=2
clock_up() { [ $((SECONDS - s0)) -ge "$bind_limit" ]; }

# ask_bind: asks tailscale-bind once; leaves the address in bind_answer if
# the answer is one, empty otherwise. The helper leads a process group of
# its own (job control on around its start only), so that what it started
# goes with it when it is cut.
ask_bind() {
  bind_answer=""
  [ -n "$bind_out" ] && [ -x "$lib/tailscale-bind" ] || return 0
  : > "$bind_out"
  local cap=$((bind_budget - ticks)) n=0 rc=1 size line
  [ "$cap" -le 20 ] || cap=20
  [ "$cap" -ge 2 ] || cap=2
  # bash itself may say something about the new group (seen on macOS):
  # not a word of it reaches the journal.
  set -m
  { "$lib/tailscale-bind" bridge > "$bind_out" 2>/dev/null & } 2>/dev/null
  helper_pid=$!
  set +m
  while kill -0 "$helper_pid" 2>/dev/null && [ "$n" -lt "$cap" ] && [ -z "$sig" ] && ! clock_up; do
    sleep 0.1; n=$((n + 1)); ticks=$((ticks + 1))
  done
  if kill -0 "$helper_pid" 2>/dev/null; then
    kill -KILL -- "-$helper_pid" 2>/dev/null
    wait "$helper_pid" 2>/dev/null
  else
    wait "$helper_pid" 2>/dev/null; rc=$?
    kill -KILL -- "-$helper_pid" 2>/dev/null
  fi
  helper_pid=""
  [ "$rc" -eq 0 ] && [ -z "$sig" ] || return 0
  # An address is at most 15 characters and a newline: nothing longer is read.
  size=$(wc -c < "$bind_out" 2>/dev/null | tr -d ' ')
  case "$size" in ''|*[!0-9]*) return 0 ;; esac
  [ "$size" -ge 9 ] && [ "$size" -le 16 ] || return 0
  line=$(cat "$bind_out" 2>/dev/null)
  case "$line" in *$'\n'*|*$'\r'*) return 0 ;; esac
  # The file must hold that one line and nothing more.
  [ "$size" -eq $((${#line} + 1)) ] || return 0
  [[ "$line" =~ $addr_re ]] && bind_answer=$line
  return 0
}

# first_line <file>: the first line of a file; nothing, and nothing on
# standard error, when it is not there.
first_line() { local l=""; { IFS= read -r l < "$1"; } 2>/dev/null; printf '%s' "$l"; }

# bind_waits: the card is set to have the address soon. Without Tailscale's
# program (opt/tailscale/current/tailscaled) no address can come.
bind_waits() {
  [ "$(first_line "$root/etc/link705/tailscale")" = on ] &&
    [ -e "$root/etc/link705/tailscale.state" ] &&
    [ "$(first_line "$run_dir/net")" = client ] &&
    [ -e "$root/opt/tailscale/current/tailscaled" ]
}

# The wait is in force only when the three files say so and the program is
# there (checked before the first ask); otherwise the first ask is the only
# one.
if bind_waits && [ "$bind_wait" -gt 0 ]; then w=$bind_wait; else w=0; fi
bind_budget=$(((w + 2) * 10)); bind_limit=$((w + 2)); s0=$SECONDS
ask_bind
while [ -z "$bind_answer" ] && [ -z "$sig" ] && [ "$ticks" -lt $((w * 10)) ] && ! clock_up && bind_waits; do
  t=0; while [ "$t" -lt 10 ] && [ -z "$sig" ] && ! clock_up; do sleep 0.1; t=$((t + 1)); ticks=$((ticks + 1)); done
  [ -z "$sig" ] || break
  ask_bind
done
cleanup_ask; bind_out=""
exit_for_signal

bind_args=()
bind_said=all
if [ -n "$bind_answer" ]; then bind_args=(--bind "$bind_answer"); bind_said=$bind_answer; fi
if [ -n "${RUNTIME_DIRECTORY:-}" ]; then
  { printf '%s\n' "$bind_said" > "$RUNTIME_DIRECTORY/bind"; } 2>/dev/null ||
    echo "qft8-bridge-run: could not write $RUNTIME_DIRECTORY/bind" >&2
fi

# The Digirig Zero hat's serial ports have no /dev/serial/by-id name, and
# qFT8 does not find them by itself: each one that is there is offered with
# --serial-port, radio A's (ttySC0) first. Opening one raises its RTS, which
# keys that radio while the hat's DIP 7 is ON (README, "Digirig Zero hat").
port_args=()
for p in /dev/ttySC0 /dev/ttySC1; do
  [ ! -e "${LINK705_ROOT:-}$p" ] || port_args+=(--serial-port "$p")
done

# Started with job control on, so that it leads its own process group. With
# job control on, bash leaves standard input as it is (as exec did).
set -m
./qFT8 --bridge --tx-volume "$volume" --name "$name" --local-only ${bind_args[@]+"${bind_args[@]}"} \
  ${port_args[@]+"${port_args[@]}"} &
pid=$!; group=$pid
set +m
# A signal between the check above and this line found no group to pass it
# on to: it is passed on now, and once a second while the group is waited for
# below (a signal that reaches qFT8 before it has left this shell's copy is
# lost).
late=$sig
[ -z "$late" ] || kill -s "$late" -- "-$group" 2>/dev/null

# group_left: some process of qFT8's group is still there.
group_left() { kill -0 -- "-$group" 2>/dev/null; }

# Until a signal comes, or the launcher exits by itself. A signal interrupts
# wait; the launcher is then left to the wait for the group below.
rc=0
while [ -z "$sig" ]; do
  wait "$pid"; rc=$?
  kill -0 "$pid" 2>/dev/null || break
done
# The launcher ended by itself: what is left of the group is ended too.
[ -n "$sig" ] || ! group_left || kill -TERM -- "-$group" 2>/dev/null

# ticks of 0.2 seconds
n=0
while group_left && [ "$n" -lt $((wait_limit * 5)) ]; do
  sleep 0.2; n=$((n + 1))
  [ -z "$late" ] || [ $((n % 5)) -ne 0 ] || kill -s "$late" -- "-$group" 2>/dev/null
done
if group_left; then
  kill -KILL -- "-$group" 2>/dev/null
  echo "qft8-bridge-run: qFT8 did not end within $wait_limit seconds; killed" >&2
  n=0
  while group_left && [ "$n" -lt 25 ]; do sleep 0.2; n=$((n + 1)); done
  group_left && echo "qft8-bridge-run: qFT8's processes were still there 5 seconds after the kill" >&2
fi
wait "$pid" 2>/dev/null

exit_for_signal
exit "$rc"
