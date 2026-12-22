#!/usr/bin/env bash
# varanny-save call <CALLSIGN>: store the owner's callsign for Varanny (the
# Varanny tab's callsign field). Run through sudo by the web page.
# The argument is one word, which may be empty (it clears the callsign); spaces
# around it are dropped and lower case is made capitals. What is left must be
# a callsign as XARA takes it, narrowed: 3 to 7 of A-Z and 0-9 holding at least
# one letter and one digit, optionally followed by -1 to -15 (the SSID), and
# never N0CALL (XARA refuses it). Nothing else is stored: no other characters,
# so a callsign never means anything to systemd's EnvironmentFile parser or to
# the JSON and ini files varanny-run writes from it.
# /etc/link705/varanny.env gets VARANNY_CALL=<callsign>; every other line and
# comment of the file stays. Then, when Varanny (link705-varanny) is running,
# it is restarted so that it identifies with the new callsign; a stopped one is
# not started.
# Exit 0 done, 1 failed, 2 refused input (nothing opened or written).
# LINK705_ROOT and LINK705_LIB are for tests.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
envfile="$LINK705_ROOT/etc/link705/varanny.env"

refuse() { echo "varanny-save: $1" >&2; exit 2; }
[ $# -eq 2 ] && [ "$1" = call ] || refuse "usage: varanny-save call <CALLSIGN>"

# Spaces and tabs (not line ends) around it go; lower case becomes capitals. Done by the shell
# so that an argument holding a newline is not cut at it.
call=$2
ws=$' \t'
call=${call#"${call%%[!"$ws"]*}"}
call=${call%"${call##*[!"$ws"]}"}
call=$(printf '%s' "$call" | tr 'a-z' 'A-Z'; echo x); call=${call%x}

if [ -n "$call" ]; then
  case "$call" in *[!A-Z0-9-]*) refuse "not a callsign: use letters and digits, and an optional -1 to -15" ;; esac
  base=${call%%-*}
  [[ "$call" =~ ^[A-Z0-9]{3,7}(-([1-9]|1[0-5]))?$ ]] || refuse "not a callsign: 3 to 7 letters and digits, and an optional -1 to -15"
  [[ "$base" =~ [A-Z] && "$base" =~ [0-9] ]] || refuse "not a callsign: it needs a letter and a digit"
  [ "$base" != N0CALL ] || refuse "N0CALL is not a callsign"
fi

. "$LINK705_LIB/card-lib.sh"
. "$LINK705_LIB/tci-lib.sh"

# One radio action at a time; held until this script ends.
radio_lock; case $? in
  0) ;;
  1) echo "varanny-save: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "varanny-save: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# The new file is made before the card is opened. The trailing x keeps the
# final newline through $( ).
new_env=$(tci_env_merge "$envfile" "VARANNY_CALL=$call"; echo x) || { echo "varanny-save: could not prepare varanny.env" >&2; exit 1; }
new_env=${new_env%x}

running=no
! mode_running link705-varanny || running=yes

rc=0
trap 'card_close' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
tci_write "$envfile" "$new_env" || rc=1
trap - EXIT
if [ "$rc" -eq 0 ] && [ "$running" = yes ]; then
  systemctl restart link705-varanny || { echo "varanny-save: Varanny could not be restarted" >&2; rc=1; }
fi
exit "$rc"
