#!/usr/bin/env bash
# varanny-cat run: the rig control's command, run by Varanny (on a client's
# "start", before the modem) with the environment varanny-run gave Varanny:
# the saved radio's keys (radio-config env) and the settings of
# /etc/link705/varanny.env. XARA keys the radio through it, and RadioMail
# tunes it, on port VARANNY_RIG_PORT (4532).
#
# CAT_DRIVER lab599 (the TX-500MP) or hamlib: the card's own rig control,
#   python3 -m link705tci.rigctld from the TCI server's directory, which reads
#   the settings from the environment itself. For a Hamlib radio it starts
#   Hamlib's rigctld behind itself, on 127.0.0.1 only, and ends it. Any other
#   driver: exit 1, nothing started.
# When something already answers on 127.0.0.1:VARANNY_RIG_PORT (a rig
# control left running), nothing is started and the radio is not touched:
# one line, exit 1. Its return to receive would open the radio's serial port
# beside the program that holds it.
# The program runs as a child. TERM, INT or HUP is passed on to it as TERM
# and it is waited for. Once it has ended, for any reason, the radio is
# returned to receive once (varanny-run rx; a failure is said, not fatal).
# The rig control says in the file $TCI_RIG_STATUS (varanny-run names it)
# whether the radio answers. That file is removed before the rig control is
# started and once it has ended or when none is started; with no name nothing
# is done.
# Exit: 143, 130 or 129 after TERM, INT or HUP; else the program's own exit.
# Without the word run: 2.
#
# TCI_PYTHON and TCI_PYDIR override the program and the server's directory
# (and TCI_RIGCTLD Hamlib's rigctld, for the rig control), LINK705_LIB
# (/usr/local/lib/link705) where varanny-run is (tests).
set -u
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}
lib=${LINK705_LIB:-/usr/local/lib/link705}

[ "${1:-} $#" = "run 1" ] || { echo "usage: varanny-cat run" >&2; exit 2; }

# drop_rig_status: no rig control runs, so nobody knows whether the radio answers.
drop_rig_status() { [ -z "${TCI_RIG_STATUS:-}" ] || rm -f "$TCI_RIG_STATUS" 2>/dev/null; }
trap drop_rig_status EXIT
drop_rig_status

child="" stopping=""
on_signal() {
  stopping=$1
  [ -z "$child" ] || kill -TERM "$child" 2>/dev/null
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

rig_port=${VARANNY_RIG_PORT:-4532}
if (exec 3<>"/dev/tcp/127.0.0.1/$rig_port") 2>/dev/null; then
  echo "varanny-cat: port $rig_port on 127.0.0.1 is held by another program: rig control not started" >&2
  exit 1
fi

case "${CAT_DRIVER:-}" in
  lab599|hamlib)
    PYTHONPATH="$pydir${PYTHONPATH:+:$PYTHONPATH}" "$python" -m link705tci.rigctld &
    child=$! ;;
  *) echo "varanny-cat: CAT_DRIVER is '${CAT_DRIVER:-}': it must be lab599 or hamlib; no rig control" >&2; exit 1 ;;
esac
# A stop that came while the program was being started found no $child.
[ -z "$stopping" ] || kill -TERM "$child" 2>/dev/null

# Wait until it has ended (a signal breaking the wait is not its end).
while :; do
  wait "$child"; rc=$?
  kill -0 "$child" 2>/dev/null || break
done

# From here on the file is another rig control's, if one is started meanwhile.
drop_rig_status
trap - EXIT
"$lib/varanny-run" rx || echo "varanny-cat: the radio could not be returned to receive (exit $?)" >&2
[ -n "$stopping" ] && exit "$stopping"
exit "$rc"
