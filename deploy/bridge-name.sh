#!/usr/bin/env bash
# bridge-name-default: prints the card's own name for the bridge,
# qFT8-bridge-NNNN, and exits 0, always. Installed as
# /usr/local/lib/link705/bridge-name-default. The bridge goes by it when
# QFT8_BRIDGE_NAME in its settings file is empty or missing (a fresh card,
# and a card after a factory reset). Run by qft8-bridge-run (as the user
# qft8), bridge-once and bridge-name; takes no argument.
#
# NNNN comes from the board's serial number, so that two cards made from one
# image differ and a card keeps its name, with nothing written at boot (the
# card is read-only):
# - the serial number is /sys/firmware/devicetree/base/serial-number (readable
#   by anyone): its first 64 bytes, NUL bytes and line breaks left out, when
#   that is 1 to 32 hexadecimal characters; otherwise the first line of
#   /proc/cpuinfo of the form "Serial : <1 to 32 hexadecimal characters>"
#   (spaces and tabs around the colon and at the end, and a carriage return
#   at the end, allowed); otherwise there is none;
# - NNNN is its last four hexadecimal characters read as a number, modulo
#   10000, with four digits (00ff gives 0255, ffff gives 5535); 0000 without
#   a serial number.
# card-state.py makes the same name in Python (own_bridge_name); a test
# checks that the two agree. Reads nothing else; LINK705_ROOT is put before
# both paths, as in the helpers.
set -u
# Bytes, not letters of some locale, so the rules below mean what they say.
export LC_ALL=C
: "${LINK705_ROOT:=}"

hex='^[0-9A-Fa-f]{1,32}$'
serial=$(head -c 64 "$LINK705_ROOT/sys/firmware/devicetree/base/serial-number" 2>/dev/null | tr -d '\000\n')
if ! [[ "$serial" =~ $hex ]]; then
  serial=""
  form=$'^Serial[ \t]*:[ \t]*([0-9A-Fa-f]{1,32})[ \t\r]*$'
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ $form ]]; then serial=${BASH_REMATCH[1]}; break; fi
  done 2>/dev/null < "$LINK705_ROOT/proc/cpuinfo"
fi

n=0
[ "${#serial}" -le 4 ] || serial=${serial:${#serial}-4}
[ -z "$serial" ] || n=$(( 16#$serial % 10000 ))
printf 'qFT8-bridge-%04d\n' "$n"
exit 0
