#!/usr/bin/env bash
# mdns-name: the card answers at <bridge name>.local. Installed as
# /usr/local/lib/link705/mdns-name, run by root only: by the unit
# link705-mdns-name.service at every start of avahi, by bridge-name after a
# change, and once by the installer. Takes no argument.
#
# The bridge's name in effect is QFT8_BRIDGE_NAME of the bridge's settings
# file (the last line counting, read as text), or, empty or missing, the
# card's own (bridge-name-default). The key is read as raw text, so a value
# put in quotes by hand is refused here (the address then does not follow),
# while systemd would strip the quotes for the bridge. avahi is told to answer to it with
#   busctl --system call org.freedesktop.Avahi / org.freedesktop.Avahi.Server SetHostName s <name>
# (each call under timeout 10), and only when GetHostName does not already
# answer that name, compared without regard to case. That changes the name
# avahi answers to at once and writes nothing: the system's own host name
# (hostname, /etc/hostname, /etc/hosts) stays as it is, so nothing is
# written at boot and nothing else that looks the host name up changes.
#
# A name that is not a host name (1 to 32 letters, digits or -, the first and
# the last a letter or a digit; an older card's file may hold one with _ or
# a space) is not set: said on stderr, exit 0, and the card keeps the address
# the system gave it. avahi not answering or refusing: its reason on stderr,
# exit 1. Never changes a file. The name is one argument of busctl, never
# passed through a shell.
#
# It waits for avahi to be running (GetState answers "i 2") before it asks
# anything, and again after it has set the name, because avahi 0.8 aborts
# (an assertion in avahi_server_decrease_host_rr_pending) when SetHostName
# arrives while it is still registering its host name (state 1), as it is for
# about a second after every start. Seen on the spare card on 2026-12-01: the
# unit, started with avahi, crashed it at every start, and every question to
# the dead avahi started it, and the unit, again.
# Only one mdns-name runs at a time: a lock in the run directory (in memory),
# waited for at most LOCK_WAIT seconds, held for the whole run. Just before
# the name is sent, GetState is asked once more: avahi may have restarted
# while GetHostName was asked.
#
# --quick (bridge-name, inside a page's request of 60 s, holding its own
# locks): shorter waits, QUICK_*; everything else the same.
#
# Every wait is a deadline in real seconds (SECONDS); questions that run
# when it passes may still take their own limits. Worst case of a run: lock
# 30 + ready 30 + up to three questions past it (the GetState that began
# before it 5, GetHostName 10, the second GetState 5) + SetHostName 10 +
# settle 15 + one GetState past it 5 = about 110 seconds, under the unit's
# TimeoutStartSec=120. With --quick: 5 + 10 + 20 + 10 + 5 + 5 = about 55,
# under the page's 60.
set -u
# Bytes, not letters of some locale, so the rule below means what it says.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
envfile="$LINK705_ROOT/etc/link705/qft8-bridge.env"
# Seconds: for the lock, for avahi to be running before the name is sent,
# for it to be running again after. GetState is asked every half second,
# under timeout 5. MDNS_NAME_TEST_LOCK_WAIT, _READY_WAIT and _SETTLE_WAIT
# (the tests) set each one.
LOCK_WAIT=30
READY_WAIT=30
SETTLE_WAIT=15
QUICK_LOCK_WAIT=5
QUICK_READY_WAIT=10
QUICK_SETTLE_WAIT=5

case "$#:${1:-}" in
  0:) ;;
  1:--quick) LOCK_WAIT=$QUICK_LOCK_WAIT; READY_WAIT=$QUICK_READY_WAIT; SETTLE_WAIT=$QUICK_SETTLE_WAIT ;;
  *) echo "usage: mdns-name [--quick]" >&2; exit 2 ;;
esac
LOCK_WAIT=${MDNS_NAME_TEST_LOCK_WAIT:-$LOCK_WAIT}
READY_WAIT=${MDNS_NAME_TEST_READY_WAIT:-$READY_WAIT}
SETTLE_WAIT=${MDNS_NAME_TEST_SETTLE_WAIT:-$SETTLE_WAIT}

mkdir -p "$LINK705_RUN" || { echo "mdns-name: cannot make $LINK705_RUN" >&2; exit 1; }
exec 9>>"$LINK705_RUN/mdns-name.lock" || { echo "mdns-name: cannot open its lock file" >&2; exit 1; }
flock -w "$LOCK_WAIT" 9 || { echo "mdns-name: another mdns-name was still running after $LOCK_WAIT seconds; the address was not set" >&2; exit 1; }

name=$(sed -n 's/^QFT8_BRIDGE_NAME=//p' "$envfile" 2>/dev/null | tail -n 1)
if [ -z "$name" ]; then
  name=$("$LINK705_LIB/bridge-name-default") || { echo "mdns-name: $LINK705_LIB/bridge-name-default did not run" >&2; exit 1; }
fi
if ! [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,30}[A-Za-z0-9])?$ ]]; then
  echo "mdns-name: the bridge's name $(printf '%q' "$name") is not a host name (1 to 32 letters, digits or -, the first and the last a letter or a digit); the card keeps the address it has" >&2
  exit 0
fi

avahi() { timeout 10 busctl --system call org.freedesktop.Avahi / org.freedesktop.Avahi.Server "$@"; }

# ask_state: one GetState; 0 when it answers exactly "i 2". state is the
# answer, or "no answer"; failed holds a failure's own words.
ask_state() {
  local out
  if out=$(timeout 5 busctl --system call org.freedesktop.Avahi / org.freedesktop.Avahi.Server GetState 2>&1); then
    state=$out
    [ "$out" = "i 2" ]
  else
    state="no answer"; failed=$out
    return 1
  fi
}

# running_until <SECONDS value>: 0 as soon as GetState answers "i 2", asked
# every half second; 1 once that moment has passed without it.
running_until() {
  state="no answer"; failed=""
  while :; do
    ask_state && return 0
    [ "$SECONDS" -lt "$1" ] || return 1
    sleep 0.5
  done
}

not_ready() {
  [ -z "$failed" ] || echo "mdns-name: avahi did not answer: $failed" >&2
  echo "mdns-name: avahi is not ready (state $state); the address was not set" >&2
  exit 1
}

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
ready_end=$((SECONDS + READY_WAIT))
while :; do
  running_until "$ready_end" || not_ready
  if ! now=$(avahi GetHostName 2>&1); then
    echo "mdns-name: avahi did not answer: $now" >&2
    exit 1
  fi
  if [ "$(lower "$now")" = "$(lower "s \"$name\"")" ]; then
    echo "$name.local"
    exit 0
  fi
  # Once more, just before the name: never sent unless avahi is running now.
  ask_state && break
  [ "$SECONDS" -lt "$ready_end" ] || not_ready
  sleep 0.5
done
if ! out=$(avahi SetHostName s "$name" 2>&1); then
  echo "mdns-name: avahi did not take the name $name: $out" >&2
  exit 1
fi
# avahi registers the new name (state 1 for about a second): whoever asks
# next must not meet it half way.
if ! running_until $((SECONDS + SETTLE_WAIT)); then
  echo "mdns-name: the name $name was sent, but avahi did not come back to running (state $state)" >&2
  exit 1
fi
echo "$name.local"
exit 0
