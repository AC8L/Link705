#!/usr/bin/env bash
# power reboot|poweroff: restart or switch off the Pi. Run through sudo by the
# web page. Exit 0 done, 1 failed, 2 refused input.
#
# It happens two seconds later, through a timer of systemd's, so that the page
# that asked gets its answer before the network goes. If that timer cannot be
# set, it happens at once.
set -u
if [ $# -ne 1 ]; then echo "usage: power reboot|poweroff" >&2; exit 2; fi
case "$1" in
  reboot|poweroff)
    systemd-run --on-active=2 --collect systemctl "$1" >/dev/null 2>&1 || systemctl "$1" || exit 1 ;;
  *) echo "power: unknown action: $1 (use reboot or poweroff)" >&2; exit 2 ;;
esac
