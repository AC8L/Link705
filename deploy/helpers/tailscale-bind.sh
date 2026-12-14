#!/usr/bin/env bash
# tailscale-bind [bridge]: is Tailscale in force on this card, and on which
# address? The one place that decides; the bridge's launcher, the watcher and
# card-state all ask it and nothing else.
#
# In force: prints the Tailscale IPv4 address on one line, exit 0.
# Not in force, or any doubt: prints nothing, exit 1; exit 3 when ip could
# not be run or was ended by a signal (a doubt that the watcher tells apart:
# it then changes nothing; for every other caller it is "not in force", as
# any exit but 0). Exit 2: bad usage (nothing printed). With "bridge" the qFT8 in use must also be 3.45 or later
# (the first with --bind). Messages: none; this is asked every few seconds.
# Reads only, runs as any user.
#
# In force is all of: the first line of $LINK705_ROOT/etc/link705/tailscale is
# "on"; etc/link705/tailscale.state exists (only its existence is asked);
# the first line of $LINK705_RUN/net is "client"; $LINK705_RUN/tailscale-connected
# exists (the watcher makes it while Tailscale says BackendState "Running"
# and Self.Online true, and removes it when Tailscale says "Running" and
# Self.Online false or tailscaled is clearly not active: so with the
# internet gone the card is not in force); "ip -4 -o addr show dev
# tailscale0" prints exactly one line, an
# inet address in 100.64.0.0/10, and nothing else of it reaches the output.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_RUN:=/run/link705}"

bridge=0
case $# in
  0) ;;
  1) [ "$1" = bridge ] && bridge=1 || exit 2 ;;
  *) exit 2 ;;
esac

# first_line <file>: the first line of the file, nothing when it is unreadable.
first_line() { local l=; { IFS= read -r l < "$1"; } 2>/dev/null; printf '%s' "$l"; }

# The next three are copied from qft8-fetch.sh (is_version, version_gt and the
# link part of in_use), not shared: card-lib.sh is left alone on purpose.
is_version() { [[ "$1" =~ ^[0-9]{1,4}(\.[0-9]{1,4}){0,3}$ ]]; }

# version_gt <a> <b>: 0 if version a is newer than version b, compared group
# by group as numbers (3.100 is newer than 3.39).
version_gt() {
  local IFS=. a b i x y
  read -r -a a <<< "$1"; read -r -a b <<< "$2"
  for ((i = 0; i < 4; i++)); do
    x=${a[i]:-0}; y=${b[i]:-0}
    ((10#$x > 10#$y)) && return 0
    ((10#$x < 10#$y)) && return 1
  done
  return 1
}

# in_use: the version the link opt/qft8/current points at, from its path
# component qFT8-v<version>-linux-arm64. Nothing when it is unknown.
in_use() {
  local target parts part v
  target=$(readlink "$LINK705_ROOT/opt/qft8/current" 2>/dev/null) || return 0
  [ -n "$target" ] || return 0
  IFS=/ read -r -a parts <<< "$target"
  for part in "${parts[@]}"; do
    case "$part" in
      qFT8-v*-linux-arm64)
        v=${part#qFT8-v}; v=${v%-linux-arm64}
        is_version "$v" && printf '%s\n' "$v"
        return 0 ;;
    esac
  done
  return 0
}

[ "$(first_line "$LINK705_ROOT/etc/link705/tailscale")" = on ] || exit 1
[ -e "$LINK705_ROOT/etc/link705/tailscale.state" ] || exit 1
[ "$(first_line "$LINK705_RUN/net")" = client ] || exit 1
[ -e "$LINK705_RUN/tailscale-connected" ] || exit 1

if [ "$bridge" = 1 ]; then
  v=$(in_use)
  [ -n "$v" ] || exit 1
  ! version_gt 3.45 "$v" || exit 1
fi

# An ip that could not be run (126, 127) or was ended by a signal (128 and
# more) is a doubt: exit 3. Any other failure (no tailscale0) is an answer.
out=$(ip -4 -o addr show dev tailscale0 2>/dev/null); r=$?
if [ "$r" -ne 0 ]; then [ "$r" -lt 126 ] || exit 3; exit 1; fi
# Exactly one line: "<n>: tailscale0 inet <a.b.c.d>/<len> <plain words>".
case "$out" in ''|*$'\n'*) exit 1 ;; esac
octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
ts="100\\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.$octet\\.$octet"
re="^[0-9]+: +tailscale0 +inet ($ts)/[0-9]{1,2}( [A-Za-z0-9_./\\\\ -]*)?\$"
[[ "$out" =~ $re ]] || exit 1
printf '%s\n' "${BASH_REMATCH[1]}"
