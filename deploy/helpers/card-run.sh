#!/usr/bin/env bash
# card-run <command...>: open the card, run the command, close the card, and
# exit with the command's status.
. "${LINK705_LIB:-/usr/local/lib/link705}/card-lib.sh"
[ $# -gt 0 ] || { echo "usage: card-run <command...>" >&2; exit 2; }
# A failed close turns a successful run into exit 1; a command's own failure wins.
_finish() { local rc=$?; card_close || [ "$rc" -ne 0 ] || exit 1; }
# The traps come first: a signal during the open must still end in card_close.
trap _finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
card_open || exit 1
"$@"
exit $?
