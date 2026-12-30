#!/usr/bin/env bash
# no-serial.sh [DEV]
#
# Stops a test on a computer with a serial port that may be a radio's. When TCI
# or Varanny is switched on with no radio saved, the station asks every port it
# finds, and opening a radio's port can key it. A privileged container sees the
# ports of the computer it runs on. DEV is /dev but in tests.
#
# Exit codes: 0 there is none; 1 there is one, which is named, or DEV cannot be
# looked through.
set -u
dev=${1:-/dev}
if ! { [ -d "$dev" ] && [ -r "$dev" ] && [ -x "$dev" ]; }; then
  echo "FAIL: $dev cannot be looked through, and may have a radio's port: nothing is tested here" >&2
  exit 1
fi
for p in "$dev"/serial/by-id "$dev"/ttySC0 "$dev"/ttySC1 "$dev"/ttyUSB* "$dev"/ttyACM*; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    echo "FAIL: this computer has $p, which may be a radio: nothing is tested here" >&2
    exit 1
  fi
done
