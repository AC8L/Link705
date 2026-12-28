#!/usr/bin/env bash
# tcibridge-ports FOLDER: the serial ports TCIBridge's page lists on the card
# (TCIBridge beta). TCIBridge lists the folder TCIBRIDGE_SERIAL_DIR names;
# tcibridge-run points that at FOLDER (/run/link705-tci/ports) and runs this
# at its start and every few seconds, as the unit's user link705.
#
# FOLDER is made, and its links made to match the ports there are:
#   <name>                  for every entry of /dev/serial/by-id, pointing at
#                           /dev/serial/by-id/<name> (the name that stays
#                           when the cable is plugged in again);
#   Digirig_Zero-Radio_A    /dev/ttySC0, and
#   Digirig_Zero-Radio_B    /dev/ttySC1, when both are there: the Digirig Zero
#                           hat's two radio ports, which have no by-id name.
# A link that is right is left alone; anything else in FOLDER is removed.
# No port is opened.
#
# TCIBRIDGE_BY_ID, TCIBRIDGE_HAT_A and TCIBRIDGE_HAT_B override the three
# paths (tests). Exit 0 done, 1 the folder could not be made, 2 wrong use.
set -u
[ $# -eq 1 ] && [ -n "$1" ] || { echo "usage: tcibridge-ports FOLDER" >&2; exit 2; }
folder=$1
by_id=${TCIBRIDGE_BY_ID:-/dev/serial/by-id}
hat_a=${TCIBRIDGE_HAT_A:-/dev/ttySC0}
hat_b=${TCIBRIDGE_HAT_B:-/dev/ttySC1}

mkdir -p "$folder" 2>/dev/null && [ -d "$folder" ] || { echo "tcibridge-ports: cannot make $folder" >&2; exit 1; }

names=() targets=()
if [ -e "$hat_a" ] && [ -e "$hat_b" ]; then
  names+=(Digirig_Zero-Radio_A Digirig_Zero-Radio_B); targets+=("$hat_a" "$hat_b")
fi
for p in "$by_id"/*; do
  [ -e "$p" ] || [ -L "$p" ] || continue
  n=${p##*/}
  case "$n" in *$'\n'*|Digirig_Zero-Radio_[AB]) continue ;; esac
  names+=("$n"); targets+=("$p")
done

# wanted <name>: sets target to where that name must point; 1 when it is not wanted.
wanted() {
  local i
  for i in "${!names[@]}"; do
    if [ "${names[i]}" = "$1" ]; then target=${targets[i]}; return 0; fi
  done
  return 1
}

for p in "$folder"/* "$folder"/.[!.]*; do
  [ -e "$p" ] || [ -L "$p" ] || continue
  if wanted "${p##*/}" && [ -L "$p" ] && [ "$(readlink "$p")" = "$target" ]; then continue; fi
  rm -rf -- "$p"
done
for i in "${!names[@]}"; do
  [ -L "$folder/${names[i]}" ] || ln -s "${targets[i]}" "$folder/${names[i]}"
done
exit 0
