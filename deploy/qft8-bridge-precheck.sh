#!/usr/bin/env bash
# Refuse to start the qFT8 bridge without what it needs. Run by
# qft8-bridge.service before every start, and by set-mode (the Main page,
# "make use-bridge").
#
# The bridge itself needs its settings file and the qFT8 program, and no
# radio settings at all. A settings file that names a return-to-receive
# command (QFT8_RX_COMMAND) names a radio the card looks after: the unit
# sends it that command before every start and after every stop, so then the
# port, the baud rate and benchprobe must all be there too, or the bridge
# does not start. A port or a baud rate without an RX command is ignored.
#
# QFT8_ENV_FILE, QFT8_BENCHPROBE and QFT8_DIR override the paths (tests).
#
# The advice for a missing port or baud rate points at the settings file
# itself: the Initialize page is hidden until the emulator is built.
set -u
advice='/etc/link705/qft8-bridge.env (docs/pi-setup.md, "The radio the card looks after (by hand, for a TX-500MP)"), or empty QFT8_RX_COMMAND there if the card should send this radio nothing'

env_file="${QFT8_ENV_FILE:-/etc/link705/qft8-bridge.env}"
benchprobe="${QFT8_BENCHPROBE:-/usr/local/bin/benchprobe}"
dir="${QFT8_DIR:-/opt/qft8/current}"
problems=0
problem() { echo "bridge-precheck: $1" >&2; problems=$((problems + 1)); }
# setting <KEY>: its value in the settings file, the last line counting.
setting() { sed -n "s/^$1=//p" "$env_file" | tail -n 1; }

if [[ ! -r "$env_file" ]]; then
  problem "$env_file is missing: run the installer (make card-install)"
elif [[ -n "$(setting QFT8_RX_COMMAND)" ]]; then
  if [[ -z "$(setting QFT8_CAT_DEVICE)" ]]; then
    problem "QFT8_CAT_DEVICE is empty in $env_file: set it to the radio's CAT port (/dev/serial/by-id/..., from 'make probe') in $advice. Without it the radio is not returned to receive promptly when the bridge dies"
  fi
  if [[ -z "$(setting QFT8_CAT_BAUD)" ]]; then
    problem "QFT8_CAT_BAUD is empty or missing in $env_file: fill it in $advice. Without it the radio is not returned to receive when the bridge dies"
  fi
  if [[ ! -x "$benchprobe" ]]; then
    problem "$benchprobe is not installed: run 'make deploy'. It is what sends RX; to the radio when the bridge stops"
  fi
fi
if [[ ! -x "$dir/qFT8" ]]; then
  problem "$dir/qFT8 is not installed: install qFT8 on the qFT8 page"
fi

if [[ "$problems" -gt 0 ]]; then
  echo "bridge-precheck: not starting the qFT8 bridge" >&2
  exit 1
fi
