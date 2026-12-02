#!/usr/bin/env bash
# set-mode bridge|emulator|standby: choose which service holds the radio.
# Run through sudo by the web page. Exit 0 done, 1 failed, 2 refused input.
#
# Sends nothing to the radio itself: stopping the bridge's unit is what puts
# the radio back in receive (its unit does that when it stops).
set -u
: "${LINK705_LIB:=/usr/local/lib/link705}"

if [ $# -ne 1 ]; then echo "usage: set-mode bridge|emulator|standby" >&2; exit 2; fi
mode=$1
case "$mode" in
  bridge|emulator|standby) ;;
  *) echo "set-mode: unknown mode: $mode (use bridge, emulator or standby)" >&2; exit 2 ;;
esac

# One radio action at a time; held until this script ends.
. "$LINK705_LIB/card-lib.sh"
radio_lock; case $? in
  0) ;;
  1) echo "set-mode: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "set-mode: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# Check the bridge can start before anything is stopped or the card opened.
if [ "$mode" = bridge ]; then
  "$LINK705_LIB/bridge-precheck" || { echo "set-mode: the bridge cannot be started; nothing was changed" >&2; exit 1; }
fi

# The traps come first: a signal during the open must still end in card_close.
trap card_close EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
card_open || exit 1

# step <command...>: run it, or give up with exit 1.
step() { "$@" || { echo "set-mode: failed: $*" >&2; exit 1; }; }

# With the card open, only what writes to it: the unit links. The wanted mode
# is started once the card is closed again, so it never runs while the card
# changes under it.
case "$mode" in
  bridge)
    step systemctl disable --now link705d
    step systemctl enable qft8-bridge ;;
  emulator)
    step systemctl disable --now qft8-bridge
    step systemctl enable link705d ;;
  standby)
    step systemctl disable --now qft8-bridge
    step systemctl disable --now link705d ;;
esac

rc=0
card_close || { echo "set-mode: the card could not be made read-only again" >&2; rc=1; }

# start <unit> <verb>: forget an earlier failure, then start. systemd answers a
# reset-failed for a unit it has not loaded (a disabled, stopped one, as after
# standby) with an error, so that answer means nothing here.
start() {
  systemctl reset-failed "$1" >/dev/null 2>&1
  systemctl "$2" "$1" || { echo "set-mode: failed: systemctl $2 $1" >&2; rc=1; }
}
case "$mode" in
  bridge) start qft8-bridge restart ;;
  emulator) start link705d start ;;
esac
exit "$rc"
