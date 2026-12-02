#!/usr/bin/env bash
# bridge-once [--new-password]: run the qFT8 bridge once, idle, as the user
# qft8, until it has made its password file and says it is running (or has
# exited by itself with status 0), then stop it. qFT8 unpacks itself and makes
# its password on a start, and the card is read-only once the Pi has booted,
# so the caller (bridge-password, the installer) opens the card first. An idle
# bridge opens no serial port.
#
# qFT8 never gets QFT8_BRIDGE_PASSWORD from here, so that a run always ends
# with qFT8's own kept password (a password of one's own lives in
# /etc/link705/bridge-password.env and is given by the bridge's unit).
# BRIDGE_ONCE_SECONDS is the time limit (default 180). The log is
# $LINK705_RUN/bridge-once.log, mode 0600, because qFT8 prints a new password
# into it; it is deleted on success.
#
# The bridge it starts is a real one, under its usual name and password, and
# a phone may get in and key the radio before it is stopped. So once it has
# been started, on every way out (done, time limit, failure, a signal), after
# it is stopped, the radio is returned to receive exactly as the unit's stop
# step does it: bridge-radio rx, as the user qft8, with the settings file's
# QFT8_CAT_DEVICE, QFT8_CAT_BAUD and QFT8_RX_COMMAND (the last line of a key
# counting), through card-lib's radio_rx, which gives that step at most 20
# seconds. Nothing is sent when the settings name no RX command. A failure of
# that step, or its time limit, is said on stderr and does not change the exit.
# Exit 0 done, 1 failed, 2 refused input.
set -u
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
limit=${BRIDGE_ONCE_SECONDS:-180}

new=no
case $# in
  0) ;;
  1) if [ "$1" = --new-password ]; then new=yes; else echo "usage: bridge-once [--new-password]" >&2; exit 2; fi ;;
  *) echo "usage: bridge-once [--new-password]" >&2; exit 2 ;;
esac
case "$limit" in ''|*[!0-9]*) echo "bridge-once: BRIDGE_ONCE_SECONDS must be a number" >&2; exit 2 ;; esac

env_file="$LINK705_ROOT/etc/link705/qft8-bridge.env"
dir="$LINK705_ROOT/opt/qft8/current"
pwfile="$LINK705_ROOT/var/lib/qft8/.qft8-bridge/password"
log="$LINK705_RUN/bridge-once.log"
. "$LINK705_LIB/card-lib.sh"

# Two bridges must never run at once. Only a stopped service allows a start:
# while it is starting, stopping or waiting to restart (Restart=always) a
# second bridge would run beside it.
case "$(systemctl is-active qft8-bridge 2>/dev/null)" in
  inactive|failed|unknown) ;;
  *) echo "bridge-once: the bridge service is not stopped; stop the bridge first" >&2; exit 1 ;;
esac

[ -r "$env_file" ] || { echo "bridge-once: $env_file is missing" >&2; exit 1; }
# setting <KEY>: the value, read from the settings file as text (not sourced).
setting() { sed -n "s/^$1=//p" "$env_file" 2>/dev/null | tail -n 1; }
volume=$(setting QFT8_TX_VOLUME)
name=$(setting QFT8_BRIDGE_NAME)
case "$volume" in ''|*[!0-9]*) echo "bridge-once: QFT8_TX_VOLUME is missing or not a number in $env_file" >&2; exit 1 ;; esac
# Empty or missing: the card's own name, as the launcher gives it.
if [ -z "$name" ]; then
  name=$("$LINK705_LIB/bridge-name-default") || { echo "bridge-once: $LINK705_LIB/bridge-name-default did not run" >&2; exit 1; }
fi
[ -x "$dir/qFT8" ] || { echo "bridge-once: $dir/qFT8 is not installed" >&2; exit 1; }
id -u qft8 >/dev/null 2>&1 || { echo "bridge-once: there is no user qft8" >&2; exit 1; }

# read_password: the first line of the password file, at most 128 bytes. The
# file sits in a folder of the closed program's user, so only a plain file
# counts: never a link to somewhere else.
read_password() {
  [ -f "$pwfile" ] && [ ! -L "$pwfile" ] || return 1
  head -n 1 "$pwfile" | head -c 128
}

before=$(read_password)

# The log exists, with mode 0600, before anything is written to it.
mkdir -p "$LINK705_RUN" || exit 1
rm -f "$log"
( umask 077; : > "$log" ) || { echo "bridge-once: cannot create $log" >&2; exit 1; }
chmod 0600 "$log" || exit 1

args=(--bridge --tx-volume "$volume" --name "$name" --local-only)
[ "$new" = yes ] && args+=(--new-password)
pid=""; group=""; rx_due=no

# return_to_receive: the unit's stop step, bridge-radio rx, run as the user
# qft8 with the settings file's values, as systemd gives them to it
# (card-lib's radio_rx, with its time limit). Once, and only after a start.
# Not given the lock descriptors.
return_to_receive() {
  [ "$rx_due" = yes ] || return 0
  rx_due=no
  radio_rx bridge-once
}

# stop_it: stop the program and everything it started: it leads a process
# group of its own (qFT8 runs Java under a launcher of its own), and only that
# group is signalled, never other processes of the user qft8. Then the radio
# is returned to receive. Runs on every way out, so a killed helper leaves no
# bridge behind and no radio keyed by it.
stop_it() {
  local waited=0
  # A signal now must not cut the stop short: the program would be left running.
  trap '' INT TERM HUP
  if [ -n "$group" ]; then
    local g=$group; group=""
    kill -TERM -- "-$g" 2>/dev/null
    while kill -0 -- "-$g" 2>/dev/null && [ "$waited" -lt 15 ]; do sleep 1; waited=$((waited + 1)); done
    kill -KILL -- "-$g" 2>/dev/null
  fi
  [ -z "$pid" ] || wait "$pid" 2>/dev/null
  pid=""
  return_to_receive
}
trap stop_it EXIT
trap 'rm -f "$log"; exit 130' INT
trap 'rm -f "$log"; exit 143' TERM
trap 'rm -f "$log"; exit 129' HUP

# Started with job control on, so that it leads its own process group.
# 8>&- : this script keeps the radio lock its caller holds, but the closed
# program, running as an ordinary user, must not get the descriptor.
# < /dev/null: with job control on, bash no longer does that for a job itself.
# The bridge needs no sound server, so no XDG_RUNTIME_DIR either: with no user
# manager for qft8, that directory does not exist. No QFT8_BRIDGE_PASSWORD:
# qFT8 would run with it and make no password of its own.
set -m
rx_due=yes
( cd "$dir" && exec runuser -u qft8 -- env -u XDG_RUNTIME_DIR -u QFT8_BRIDGE_PASSWORD HOME=/var/lib/qft8 ./qFT8 "${args[@]}" ) \
  < /dev/null >> "$log" 2>&1 8>&- &
pid=$!; group=$pid
set +m

# password_ready: the file is there, and is a new one when one was asked for.
password_ready() {
  local now
  now=$(read_password) || return 1
  [ -n "$now" ] || return 1
  [ "$new" = yes ] || return 0
  [ "$now" != "$before" ]
}

ok=no; waited=0
while [ "$waited" -lt "$limit" ]; do
  if password_ready && grep -q "is running" "$log" 2>/dev/null; then ok=yes; break; fi
  if ! kill -0 "$pid" 2>/dev/null; then
    # It ended by itself: fine only with status 0 and a password.
    if wait "$pid" 2>/dev/null && password_ready; then ok=yes; fi
    pid=""
    break
  fi
  sleep 1
  waited=$((waited + 1))
done

stop_it

if [ "$ok" = yes ]; then
  rm -f "$log"
  exit 0
fi

echo "bridge-once: the bridge did not come up. Its last lines (password masked):" >&2
secret=$(read_password)
tail -n 20 "$log" | sed -E 's/(password: )[^ ]+/\1********/' \
  | SECRET="$secret" awk '
      { s = ENVIRON["SECRET"]
        while (s != "" && (i = index($0, s)) > 0) $0 = substr($0, 1, i - 1) "********" substr($0, i + length(s))
        print "  | " $0 }' >&2
rm -f "$log"
exit 1
