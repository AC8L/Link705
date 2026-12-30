#!/usr/bin/env bash
# machine-of.sh FILE
#
# Prints the machine a Linux program is for, read from its ELF header, in
# dpkg's words: arm64 or amd64; "machine 0x..." for another. That a program
# starts does not tell: Docker may run a foreign one through emulation.
#
# Exit codes: 0 printed; 1 not such a program, or not readable.
set -u
bytes() { od -An -v -tx1 -j "$1" -N "$2" -- "$file" 2>/dev/null | tr -d ' \n'; }
file=$1
[ "$(bytes 0 4)" = 7f454c46 ] || { echo "$file is not a program" >&2; exit 1; }
# e_machine, two bytes, the lower one first.
machine=$(bytes 18 2)
case "$machine" in
  b700) echo arm64 ;;
  3e00) echo amd64 ;;
  ????) echo "machine 0x${machine#??}${machine%??}" ;;
  *) echo "$file ends in its header" >&2; exit 1 ;;
esac
