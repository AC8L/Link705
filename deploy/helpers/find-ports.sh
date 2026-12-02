#!/usr/bin/env bash
# find-ports: print "cat <path>" and "gps <path>", each only if found. Run
# through sudo by the web page. Opens the serial ports (through benchprobe), so
# neither the bridge nor link705d may be running.
# Exit 0 done, 1 failed or a mode is running (nothing was opened), 2 bad usage.
set -u
export LC_ALL=C
: "${LINK705_LIB:=/usr/local/lib/link705}"

[ $# -eq 0 ] || { echo "usage: find-ports" >&2; exit 2; }

. "$LINK705_LIB/card-lib.sh"
radio_lock; case $? in
  0) ;;
  1) echo "find-ports: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "find-ports: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

for unit in qft8-bridge link705d; do
  if mode_running "$unit"; then
    echo "find-ports: $unit is running; switch the mode off first" >&2; exit 1
  fi
done

out=$(benchprobe ports) || exit 1

# The table follows a header line that starts with PORT and ends at the first
# blank line. Its first column is the path, its second the role.
printf '%s\n' "$out" | awk '
  $1 == "PORT" && $2 == "ROLE" { table = 1; next }
  table && NF == 0 { exit }
  table && $2 == "cat" && !c { print "cat " $1; c = 1 }
  table && $2 == "gps" && !g { print "gps " $1; g = 1 }'
