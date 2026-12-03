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
#
# qFT8 uses the sound card directly and needs no sound server (bench,
# 2026-12-01). The rest of the environment is passed on to qFT8 unchanged.
# The bridge accepts connections from the local network only.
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

# Started with job control on, so that it leads its own process group. With
# job control on, bash leaves standard input as it is (as exec did).
set -m
./qFT8 --bridge --tx-volume "$volume" --name "$name" --local-only &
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
