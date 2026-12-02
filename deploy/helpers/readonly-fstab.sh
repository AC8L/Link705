#!/usr/bin/env bash
# readonly-fstab <fstab> [extras-file]: print the read-only version of an
# /etc/fstab. Mounts / and /boot/firmware read-only and adds memory (tmpfs)
# mounts for the places that must stay writable. Running it on its own output
# changes nothing. Exit 1 with no output if the table has no line for /;
# exit 2 for input it cannot use.
#
# The extras file holds one line per path: "<path> [mode] [size]", the mode
# three or four octal digits (default 0755), the size digits followed by k or m
# (default 20m). Blank lines and lines starting with # are ignored. Each path
# gets a tmpfs of that mode and size. Every tmpfs line says its mode: without
# one a tmpfs comes up 1777, writable by everyone.
export LC_ALL=C
fstab=${1:-}; extras=${2:-}
[ -r "$fstab" ] || { echo "readonly-fstab: cannot read '$fstab'" >&2; exit 2; }

block="# link705: read-only card
tmpfs /tmp tmpfs nosuid,nodev,mode=1777,size=200m 0 0
tmpfs /var/tmp tmpfs nosuid,nodev,mode=1777,size=200m 0 0
tmpfs /var/log tmpfs nosuid,nodev,mode=0755,size=100m 0 0"
if [ -n "$extras" ]; then
  [ -r "$extras" ] || { echo "readonly-fstab: cannot read '$extras'" >&2; exit 2; }
  while IFS= read -r line || [ -n "$line" ]; do
    p='' mode='' size='' more=''
    read -r p mode size more <<< "$line"
    case "$p" in
      ''|'#'*) continue ;;
      /*) ;;
      *) echo "readonly-fstab: not an absolute path: $p" >&2; exit 2 ;;
    esac
    [ -z "$more" ] || { echo "readonly-fstab: too many fields (path, mode, size): $line" >&2; exit 2; }
    mode=${mode:-0755}; size=${size:-20m}
    [[ "$mode" =~ ^[0-7]{3,4}$ ]] || { echo "readonly-fstab: not a mode (three or four octal digits): $mode" >&2; exit 2; }
    [[ "$size" =~ ^[0-9]+[km]$ ]] || { echo "readonly-fstab: not a size (digits, then k or m): $size" >&2; exit 2; }
    block="$block
tmpfs $p tmpfs nosuid,nodev,mode=$mode,size=$size 0 0"
  done < "$extras"
fi

out=$(BLOCK="$block" awk '
  # Drop the block from an earlier run: the marker and the tmpfs lines after it.
  skipping && $1 == "tmpfs" { next }
  { skipping = 0 }
  $0 == "# link705: read-only card" { skipping = 1; next }
  $0 !~ /^[ \t]*#/ && NF < 4 && ($2 == "/" || $2 == "/boot/firmware") { bad = 1 }
  $0 !~ /^[ \t]*#/ && NF >= 4 && ($2 == "/" || $2 == "/boot/firmware") {
    if ($2 == "/") root = 1
    match($0, /^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+/)
    pre = substr($0, 1, RLENGTH); rest = substr($0, RLENGTH + 1)
    match(rest, /^[^ \t]+/)
    opts = substr(rest, 1, RLENGTH); post = substr(rest, RLENGTH + 1)
    if (("," opts ",") !~ /,ro,/) opts = opts ",ro"
    print pre opts post; next
  }
  { print; if ($0 !~ /^[ \t]*#/ && NF >= 2 && $2 == "/") root = 1 }
  END { print ENVIRON["BLOCK"]; exit (root && !bad) ? 0 : 1 }
' "$fstab") || { echo "readonly-fstab: no usable line for / (or a short / or /boot/firmware line) in $fstab" >&2; exit 1; }
printf '%s\n' "$out"
