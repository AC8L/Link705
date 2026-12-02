#!/usr/bin/env bash
# bridge-radio rx|transmit-level|receive-level: one step of qft8-bridge.service
# for a radio the card looks after. Run by the unit as the user qft8, with the
# bridge's settings in the environment (EnvironmentFile=). Each step runs
# exactly the command the unit itself ran before 2026-12-01, with the same
# arguments, when the settings name everything that command needs, and
# otherwise does nothing and says nothing: the bridge needs no radio settings.
#
#   rx              /usr/local/bin/benchprobe cat -port $QFT8_CAT_DEVICE
#                     -baud $QFT8_CAT_BAUD -cmd $QFT8_RX_COMMAND
#                   when QFT8_RX_COMMAND is not empty (the precheck has made
#                   sure of the port and the baud rate then)
#   transmit-level  /usr/bin/amixer -c $QFT8_SOUND_CARD -q sset
#                     $QFT8_LEVEL_CONTROL $QFT8_SPEAKER_LEVEL
#   receive-level   /usr/bin/amixer -c $QFT8_SOUND_CARD -q sset
#                     $QFT8_CAPTURE_CONTROL capture $QFT8_CAPTURE_LEVEL
#                   each when all three of its keys are not empty
#
# Each value is one argument, as systemd gave it. It never sends anything but
# the RX command. QFT8_BENCHPROBE and QFT8_AMIXER override the programs (tests).
# The exit is the command's own, or 0 when nothing is to be done; 2 for an
# unknown step.
set -u
benchprobe=${QFT8_BENCHPROBE:-/usr/local/bin/benchprobe}
amixer=${QFT8_AMIXER:-/usr/bin/amixer}

port=${QFT8_CAT_DEVICE:-}
baud=${QFT8_CAT_BAUD:-}
rx=${QFT8_RX_COMMAND:-}
card=${QFT8_SOUND_CARD:-}
level_control=${QFT8_LEVEL_CONTROL:-}
level=${QFT8_SPEAKER_LEVEL:-}
capture_control=${QFT8_CAPTURE_CONTROL:-}
capture_level=${QFT8_CAPTURE_LEVEL:-}

case "${1:-} $#" in
  "rx 1")
    [ -n "$rx" ] || exit 0
    exec "$benchprobe" cat -port "$port" -baud "$baud" -cmd "$rx" ;;
  "transmit-level 1")
    [ -n "$card" ] && [ -n "$level_control" ] && [ -n "$level" ] || exit 0
    exec "$amixer" -c "$card" -q sset "$level_control" "$level" ;;
  "receive-level 1")
    [ -n "$card" ] && [ -n "$capture_control" ] && [ -n "$capture_level" ] || exit 0
    exec "$amixer" -c "$card" -q sset "$capture_control" capture "$capture_level" ;;
  *)
    echo "usage: bridge-radio rx|transmit-level|receive-level" >&2
    exit 2 ;;
esac
