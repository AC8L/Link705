#!/usr/bin/env bash
# set-mode bridge|emulator|tci|varanny|hamlib|standby: choose which service holds the
# radio: the qFT8 bridge, the IC-705 emulator (link705d), the TCI server
# (link705-tci), Varanny (link705-varanny) or Hamlib Streaming (Experimental)
# (link705-hamlib); never two at once. Run through sudo by the web page.
# Exit 0 done, 1 failed, 2 refused input.
#
# tci, varanny and hamlib also run "radio detect --if-none" (with the radio lock and
# the open card held), after the other units are off and before their unit is
# enabled: with no radio saved the ports are asked once which radio is there;
# with one saved no port is opened. varanny first runs varanny-precheck and
# hamlib hamlib-precheck, as tci runs tci-precheck.
#
# With TCIBridge (beta) chosen on the TCI tab (the drop-in
# /etc/systemd/system/link705-tci.service.d/tcibridge.conf is in place), tci
# runs "tcibridge-run check" in place of tci-precheck. Everything else is the
# same: TCIBridge serves the card's saved radio too.
#
# tci also announces the TCI server on the network (tci-announce on: Bonjour,
# _tci._tcp, for programs that browse for a TCI server), and every other mode
# takes the announcement away (tci-announce off), with the card still open
# and after the radio's return to receive, which never waits for it. A failure
# there is said and the mode change goes on: the server's address can always
# be typed.
#
# hamlib does the same with Hamlib Streaming's announcement (hamlib-announce
# on: _rigctld._tcp, naming the saved radio), and every other mode takes that
# one away (hamlib-announce off).
#
# The TCI server's unit returns its own radio to receive after every stop
# (tci-run rx, from its settings); Varanny's unit does the same (varanny-run
# rx), and Hamlib Streaming's (hamlib-run rx).
#
# Stopping the bridge's unit puts the radio back in receive: qFT8 does it
# itself, and the unit's after-stop step sends the settings' RX command once
# every process of the bridge has gone. In emulator, tci, varanny, hamlib and standby nothing
# starts the bridge again, so this sends the RX command once more (card-lib's
# radio_rx; nothing when the settings name no RX command; a failure is said
# and the mode change goes on), once every stop has returned, so the port is
# free whichever held it, and before the wanted mode is enabled. Not in bridge.
set -u
: "${LINK705_LIB:=/usr/local/lib/link705}"

if [ $# -ne 1 ]; then echo "usage: set-mode bridge|emulator|tci|varanny|hamlib|standby" >&2; exit 2; fi
mode=$1
case "$mode" in
  bridge|emulator|tci|varanny|hamlib|standby) ;;
  *) echo "set-mode: unknown mode: $mode (use bridge, emulator, tci, varanny, hamlib or standby)" >&2; exit 2 ;;
esac

# One radio action at a time; held until this script ends.
. "$LINK705_LIB/card-lib.sh"
radio_lock; case $? in
  0) ;;
  1) echo "set-mode: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "set-mode: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# Check the bridge (or TCI, Varanny or Hamlib Streaming) can start before anything is stopped or the card opened.
if [ "$mode" = bridge ]; then
  "$LINK705_LIB/bridge-precheck" || { echo "set-mode: the bridge cannot be started; nothing was changed" >&2; exit 1; }
fi
# TCIBridge (beta) chosen on the TCI tab: the drop-in that makes the TCI unit
# start it is in place, a plain file (the helper tcibridge writes it).
tcibridge_dropin="$LINK705_ROOT/etc/systemd/system/link705-tci.service.d/tcibridge.conf"
tcibridge=no
if [ -f "$tcibridge_dropin" ] && [ ! -L "$tcibridge_dropin" ]; then tcibridge=yes; fi
if [ "$mode" = tci ]; then
  if [ "$tcibridge" = yes ]; then
    "$LINK705_LIB/tcibridge-run" check || { echo "set-mode: TCIBridge cannot be started; nothing was changed" >&2; exit 1; }
  else
    "$LINK705_LIB/tci-precheck" || { echo "set-mode: the TCI server cannot be started; nothing was changed" >&2; exit 1; }
  fi
fi

if [ "$mode" = varanny ]; then
  "$LINK705_LIB/varanny-precheck" || { echo "set-mode: Varanny cannot be started; nothing was changed" >&2; exit 1; }
fi

if [ "$mode" = hamlib ]; then
  "$LINK705_LIB/hamlib-precheck" || { echo "set-mode: Hamlib Streaming cannot be started; nothing was changed" >&2; exit 1; }
fi

# The traps come first: a signal during the open must still end in card_close.
trap card_close EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
card_open || exit 1

# step <command...>: run it, or give up with exit 1.
step() { "$@" || { echo "set-mode: failed: $*" >&2; exit 1; }; }
# announce on|off: the TCI server's announcement on the network, written or
# removed inside this script's own open of the card. Never stops a mode change.
announce() {
  LINK705_CARD_HELD=1 "$LINK705_LIB/tci-announce" "$1" ||
    echo "set-mode: the TCI server's announcement on the network could not be switched $1; the mode change goes on" >&2
}
# announce_hamlib on|off: the same for Hamlib Streaming's announcement.
announce_hamlib() {
  LINK705_CARD_HELD=1 "$LINK705_LIB/hamlib-announce" "$1" ||
    echo "set-mode: Hamlib Streaming's announcement on the network could not be switched $1; the mode change goes on" >&2
}

# find_radio: find and save a radio when none is saved, with both locks already
# held. 3 is "no radio", a normal state (the service waits for one); any other
# exit fails the change.
find_radio() {
  LINK705_RADIO_HELD=1 LINK705_CARD_HELD=1 "$LINK705_LIB/radio" detect --if-none
  case $? in
    0|3) ;;
    *) echo "set-mode: failed: radio detect" >&2; exit 1 ;;
  esac
}

# With the card open, only what writes to it: the unit links, a radio found
# and the announcements on the network. The wanted mode
# is started once the card is closed again, so it never runs while the card
# changes under it.
case "$mode" in
  bridge)
    step systemctl disable --now link705d
    step systemctl disable --now link705-varanny
    step systemctl disable --now link705-hamlib
    step systemctl disable --now link705-tci
    announce off
    announce_hamlib off
    step systemctl enable qft8-bridge ;;
  emulator)
    step systemctl disable --now qft8-bridge
    step systemctl disable --now link705-varanny
    step systemctl disable --now link705-hamlib
    step systemctl disable --now link705-tci
    radio_rx set-mode
    announce off
    announce_hamlib off
    step systemctl enable link705d ;;
  tci)
    step systemctl disable --now qft8-bridge
    step systemctl disable --now link705d
    step systemctl disable --now link705-varanny
    step systemctl disable --now link705-hamlib
    # A running TCI server still holds the ports detection must open; its own
    # stop returns the radio to receive. Enabled again just below.
    step systemctl stop link705-tci
    radio_rx set-mode
    find_radio
    step systemctl enable link705-tci
    announce on
    announce_hamlib off ;;
  varanny)
    step systemctl disable --now qft8-bridge
    step systemctl disable --now link705d
    step systemctl disable --now link705-tci
    step systemctl disable --now link705-hamlib
    # A running Varanny still holds the ports detection must open; its own
    # stop returns the radio to receive. Enabled again just below.
    step systemctl stop link705-varanny
    radio_rx set-mode
    find_radio
    announce off
    announce_hamlib off
    step systemctl enable link705-varanny ;;
  hamlib)
    step systemctl disable --now qft8-bridge
    step systemctl disable --now link705d
    step systemctl disable --now link705-tci
    step systemctl disable --now link705-varanny
    # A running Hamlib Streaming still holds the ports detection must open; its
    # own stop returns the radio to receive. Enabled again just below.
    step systemctl stop link705-hamlib
    radio_rx set-mode
    find_radio
    announce off
    step systemctl enable link705-hamlib
    announce_hamlib on ;;
  standby)
    step systemctl disable --now qft8-bridge
    step systemctl disable --now link705d
    step systemctl disable --now link705-varanny
    step systemctl disable --now link705-hamlib
    step systemctl disable --now link705-tci
    radio_rx set-mode
    announce off
    announce_hamlib off ;;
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
  tci) start link705-tci restart ;;
  varanny) start link705-varanny restart ;;
  hamlib) start link705-hamlib restart ;;
esac
exit "$rc"
