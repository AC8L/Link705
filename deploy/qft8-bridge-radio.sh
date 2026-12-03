#!/usr/bin/env bash
# bridge-radio rx|transmit-level|receive-level: one step of qft8-bridge.service
# for a radio the card looks after. Run by the unit as the user qft8, with the
# bridge's settings in the environment (EnvironmentFile=). Each step runs the
# command the unit itself ran before 2026-12-01, with the same arguments,
# when the settings name everything that command needs, and otherwise does
# nothing and says nothing: the bridge needs no radio settings.
#
#   rx              /usr/local/bin/benchprobe cat -port $QFT8_CAT_DEVICE
#                     -baud $QFT8_CAT_BAUD -cmd $QFT8_RX_COMMAND
#                   when QFT8_RX_COMMAND is not empty (the precheck has made
#                   sure of the port and the baud rate then). While
#                   benchprobe answers that the port is busy (exit 1 and the
#                   line "benchprobe: Serial port busy": a port still being
#                   closed), it is run again every 0.5 s, for at most 5
#                   seconds; then it gives up with benchprobe's exit and a
#                   line on stderr. Any other failure is not tried again.
#                   benchprobe's output of the last try is shown as it was.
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
    # Its standard output goes straight through; its standard error is kept
    # back and shown after the last try only.
    try=1
    while :; do
      { err=$("$benchprobe" cat -port "$port" -baud "$baud" -cmd "$rx" 2>&1 1>&3 3>&-); r=$?; } 3>&1
      busy=no
      if [ "$r" -eq 1 ]; then
        while IFS= read -r line; do
          [ "$line" = "benchprobe: Serial port busy" ] && busy=yes
        done <<< "$err"
      fi
      [ "$busy" = yes ] && [ "$try" -le 10 ] || break
      sleep 0.5
      try=$((try + 1))
    done
    [ -z "$err" ] || printf '%s\n' "$err" >&2
    if [ "$busy" = yes ]; then
      echo "bridge-radio: the port is still busy after 5 seconds; RX was not sent" >&2
    elif [ "$r" -eq 0 ] && [ "$try" -gt 1 ]; then
      echo "bridge-radio: the port was busy; RX sent at try $try" >&2
    fi
    exit "$r" ;;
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
