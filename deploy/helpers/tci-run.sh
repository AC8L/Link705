#!/usr/bin/env bash
# tci-run [rx]: the TCI server's launcher, run by link705-tci.service as the
# user link705 with the settings of /etc/link705/tci.env in its environment.
#
# tci-run      Serve. For CAT_DRIVER=hamlib, rigctld is started first
#              (-m HAMLIB_MODEL -r CAT_DEVICE -s CAT_BAUD, on 127.0.0.1 port
#              RIGCTLD_PORT, 4532 by default) and the server waits up to 10
#              seconds for its port; then the server, python3 -m link705tci.
#              On TERM, INT or HUP the server is stopped first (it unkeys a
#              keyed radio on its way out, which needs rigctld), then
#              rigctld. When either ends by itself the other is stopped and
#              this ends, for systemd to start it all again. Exit: 143, 130
#              or 129 after TERM, INT or HUP; 1 when rigctld ended or never
#              answered; else the server's own exit.
# tci-run rx   Return the radio to receive, once, as the unit does before
#              every start and after every stop: lab599 sends RX; with
#              benchprobe, hamlib sets PTT off with rigctl. While the port is
#              busy (a port still being closed) it is tried again every 0.5 s
#              for up to 5 seconds. Nothing when no radio is chosen. The exit
#              is the command's own.
#
# TCI_RIGCTLD, TCI_RIGCTL, TCI_BENCHPROBE, TCI_PYTHON and TCI_PYDIR override
# the programs and the server's directory, TCI_RIG_TRIES the 50 tries of 0.2 s
# for rigctld's port (tests).
set -u
rigctld=${TCI_RIGCTLD:-/usr/bin/rigctld}
rigctl=${TCI_RIGCTL:-/usr/bin/rigctl}
benchprobe=${TCI_BENCHPROBE:-/usr/local/bin/benchprobe}
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}

driver=${CAT_DRIVER:-}
port=${CAT_DEVICE:-}
baud=${CAT_BAUD:-}
model=${HAMLIB_MODEL:-}
rig_port=${RIGCTLD_PORT:-4532}
rig_tries=${TCI_RIG_TRIES:-50}

rx() {
  local try=1 out r busy
  while :; do
    case "$driver" in
      lab599) out=$("$benchprobe" cat -port "$port" -baud "$baud" -cmd "RX;" 2>&1); r=$? ;;
      hamlib) out=$("$rigctl" -m "$model" -r "$port" -s "$baud" T 0 2>&1); r=$? ;;
      *) return 0 ;;
    esac
    busy=no
    if [ "$r" -ne 0 ]; then
      case "$out" in *[Bb]usy*|*"Resource temporarily unavailable"*) busy=yes ;; esac
    fi
    [ "$busy" = yes ] && [ "$try" -le 10 ] || break
    sleep 0.5
    try=$((try + 1))
  done
  [ -z "$out" ] || printf '%s\n' "$out"
  if [ "$r" -ne 0 ]; then
    echo "tci-run: the radio could not be returned to receive (exit $r)" >&2
  elif [ "$try" -gt 1 ]; then
    echo "tci-run: the port was busy; returned to receive at try $try" >&2
  fi
  return "$r"
}

case "${1:-} $#" in
  "rx 1") rx; exit $? ;;
  " 0") ;;
  *) echo "usage: tci-run [rx]" >&2; exit 2 ;;
esac

srv="" rig="" stopping=""
on_signal() {
  stopping=$1
  [ -z "$srv" ] || kill -TERM "$srv" 2>/dev/null
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

# answers: rigctld's port takes a connection.
answers() { (exec 3<>"/dev/tcp/127.0.0.1/$rig_port") 2>/dev/null; }

if [ "$driver" = hamlib ]; then
  "$rigctld" -m "$model" -r "$port" -s "$baud" -T 127.0.0.1 -t "$rig_port" &
  rig=$!
  up=no
  for _ in $(seq 1 "$rig_tries"); do
    [ -z "$stopping" ] || break
    if answers; then up=yes; break; fi
    kill -0 "$rig" 2>/dev/null || break
    sleep 0.2
  done
  if [ "$up" != yes ]; then
    kill -TERM "$rig" 2>/dev/null; wait "$rig" 2>/dev/null
    [ -n "$stopping" ] && exit "$stopping"
    echo "tci-run: rigctld did not answer on port $rig_port within 10 seconds" >&2
    exit 1
  fi
fi
[ -z "$stopping" ] || { [ -z "$rig" ] || { kill -TERM "$rig"; wait "$rig"; }; exit "$stopping"; }

PYTHONPATH="$pydir${PYTHONPATH:+:$PYTHONPATH}" "$python" -m link705tci &
srv=$!

rc=0 rig_died=no
while :; do
  ended=""
  if [ -n "$rig" ]; then wait -n -p ended "$srv" "$rig"; else wait -n -p ended "$srv"; fi
  r=$?
  ended=${ended:-}   # unset by bash when a signal broke the wait
  if [ "$ended" = "$srv" ]; then rc=$r; break; fi
  if [ -n "$rig" ] && [ "$ended" = "$rig" ]; then
    echo "tci-run: rigctld ended (exit $r); stopping the TCI server" >&2
    rig="" rig_died=yes
    kill -TERM "$srv" 2>/dev/null
  fi
  # Anything else: a signal broke the wait; its trap has stopped the server.
done
if [ -n "$rig" ]; then
  kill -TERM "$rig" 2>/dev/null
  wait "$rig" 2>/dev/null
fi
[ -n "$stopping" ] && exit "$stopping"
[ "$rig_died" = yes ] && exit 1
exit "$rc"
