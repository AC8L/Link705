#!/usr/bin/env bash
# Show what the qFT8 bridge writes to and reads from the radio's CAT port.
# Run on the Pi as root (make bridge-cat does that). Nothing is written to
# the port. It does slow the bridge, because strace pauses it at every read
# and write: use it on the dummy load, not on the air. Stop with Ctrl-C.
#
# Each line is one read or write by qFT8 on the CAT port, for example
#   10:31:07.123456 write(42, "FA00014074000;", 14) = 14
set -euo pipefail

env_file=/etc/link705/qft8-bridge.env
unit=qft8-bridge.service

if [[ $EUID -ne 0 ]]; then
  echo "watch-cat: must run as root (use sudo)" >&2
  exit 1
fi

device="$(sed -n 's/^QFT8_CAT_DEVICE=//p' "$env_file" 2>/dev/null | tail -n 1)"
if [[ -z "$device" ]]; then
  echo "watch-cat: QFT8_CAT_DEVICE is empty in $env_file" >&2
  exit 1
fi
# readlink fails outright when the port's directory is missing (cable out).
real="$(readlink -f "$device" || true)"
if [[ -z "$real" || ! -e "$real" ]]; then
  echo "watch-cat: the CAT port $device is not there (is the LiNK500MP plugged in?)" >&2
  exit 1
fi

if ! systemctl is-active --quiet "$unit"; then
  echo "watch-cat: $unit is not running (make use-bridge starts it)" >&2
  exit 1
fi
group="$(systemctl show -p ControlGroup --value "$unit")"
pids="$(cat "/sys/fs/cgroup${group}/cgroup.procs")"
if [[ -z "$pids" ]]; then
  echo "watch-cat: $unit has no processes" >&2
  exit 1
fi

attach=()
for pid in $pids; do
  attach+=(-p "$pid")
done

echo "watching $real (processes: $(echo $pids)); Ctrl-C to stop" >&2
exec strace -f -tt -s 64 -e trace=read,write -P "$real" "${attach[@]}"
