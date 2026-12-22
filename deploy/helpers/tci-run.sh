#!/usr/bin/env bash
# tci-run [rx]: the TCI server's launcher, run by link705-tci.service as the
# user link705 with the settings of /etc/link705/tci.env in its environment.
#
# tci-run      Serve. First the radio is found without opening any port:
#              link705tci.detect keep prints the radio to serve (the saved
#              one when its port is there; under Automatic or a pin, a radio
#              known by its USB name). Its KEY=VALUE lines are written to
#              $TCI_SERVING (/run/link705-tci/serving) and exported. With no
#              radio (detector exit 3) the serving file names none (its radio keys
#              empty, the pin kept) and it logs "no radio: waiting for one"
#              once and asks again every TCI_WAIT_SECONDS (2) until it gets
#              one. Then, for CAT_DRIVER=hamlib, rigctld is started first
#              (-m HAMLIB_MODEL -r CAT_DEVICE -s CAT_BAUD, on 127.0.0.1 port
#              RIGCTLD_PORT, 4532 by default, RTS and DTR held off) and the
#              server waits up to 10 seconds for its port; then the server,
#              python3 -m link705tci. While serving, every TCI_WAIT_SECONDS
#              it is checked that CAT_DEVICE still exists (it is never
#              opened); when it is gone (a USB radio unplugged) the server
#              and rigctld are stopped and it starts over, in the same run:
#              no radio, waiting for one, served again when it is back. (A
#              restart by systemd would show TCI as failed on the pages.)
#              On TERM, INT or HUP the server is stopped first (it unkeys a
#              keyed radio on its way out, which needs rigctld), then
#              rigctld. When either ends by itself the other is stopped and
#              this ends, for systemd to start it all again. Exit: 143, 130
#              or 129 after TERM, INT or HUP (also while waiting for a
#              radio); 1 when rigctld ended, never answered or the
#              detector failed; else the server's own exit.
# tci-run rx   Return the radio to receive, once, as the unit does before
#              every start and after every stop: lab599 sends RX; with
#              benchprobe, hamlib sets PTT off with rigctl (RTS and DTR held
#              off). The radio is the one in $TCI_SERVING when that file
#              exists (read as KEY=VALUE lines; one naming no radio sends
#              nothing), else the one in the environment. While the port is busy (a port still being
#              closed) it is tried again every 0.5 s for up to 5 seconds.
#              Nothing when no radio is chosen. The exit is the command's own.
#
# TCI_RIGCTLD, TCI_RIGCTL, TCI_BENCHPROBE, TCI_PYTHON and TCI_PYDIR override
# the programs and the server's directory, TCI_RIG_TRIES the 50 tries of 0.2 s
# for rigctld's port, TCI_ENV_FILE the settings (/etc/link705/tci.env),
# TCI_RADIOS the profiles (/usr/local/share/link705/radios), TCI_SERVING the
# served-radio file, LINK705_LIB (/usr/local/lib/link705) where tci-lib.sh is
# (tests). The detector's call, the record of no radio, the reading of
# KEY=VALUE lines and the nap are tci-lib.sh's, shared with varanny-run.
set -u
lib=${LINK705_LIB:-/usr/local/lib/link705}
. "$lib/tci-lib.sh" || { echo "tci-run: cannot read $lib/tci-lib.sh" >&2; exit 1; }
rigctld=${TCI_RIGCTLD:-/usr/bin/rigctld}
rigctl=${TCI_RIGCTL:-/usr/bin/rigctl}
benchprobe=${TCI_BENCHPROBE:-/usr/local/bin/benchprobe}
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}

envfile=${TCI_ENV_FILE:-/etc/link705/tci.env}
radios=${TCI_RADIOS:-/usr/local/share/link705/radios}
serving=${TCI_SERVING:-/run/link705-tci/serving}
wait_s=${TCI_WAIT_SECONDS:-2}
rig_tries=${TCI_RIG_TRIES:-50}
held_off=--set-conf=rts_state=OFF,dtr_state=OFF

# load_radio: the radio's settings, from the environment.
load_radio() {
  driver=${CAT_DRIVER:-}
  port=${CAT_DEVICE:-}
  baud=${CAT_BAUD:-}
  model=${HAMLIB_MODEL:-}
  rig_port=${RIGCTLD_PORT:-4532}
}
load_radio

rx() {
  local try=1 out r busy
  # A serving file that names no radio (written while waiting for one) means
  # nothing was served: the environment's radio is not used in its place.
  if [ -r "$serving" ]; then unset CAT_DRIVER; tci_export_lines < "$serving"; load_radio; fi
  while :; do
    case "$driver" in
      lab599) out=$("$benchprobe" cat -port "$port" -baud "$baud" -cmd "RX;" 2>&1); r=$? ;;
      hamlib) out=$("$rigctl" -m "$model" -r "$port" -s "$baud" "$held_off" T 0 2>&1); r=$? ;;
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

# write_serving TEXT: the record of what is served, written whole (a failure
# starts nothing). While no radio is served it names none, with the keys empty
# (the pin kept, tci_no_radio_record): the pages then say no radio, and rx
# returns nothing.
write_serving() {
  if mkdir -p "$(dirname "$serving")" 2>/dev/null && printf '%s' "$1" > "$serving.tmp" 2>/dev/null \
     && mv -f "$serving.tmp" "$serving" 2>/dev/null; then return 0; fi
  rm -f "$serving.tmp" 2>/dev/null
  echo "tci-run: could not write $serving; not starting" >&2
  return 1
}
# Find the radio (or wait for one), then serve it. When its port goes, the
# server and rigctld are stopped and this starts over.
while :; do
  announced=no
  while :; do
    [ -z "$stopping" ] || exit "$stopping"
    # The radio to serve (exit 0, lines in $tci_kept), none (3), or a failure
    # (1, also when the detector was killed with this script: a stop).
    tci_keep "$python" "$pydir" "$envfile" "$radios"; krc=$?
    # A stop kills the detector with everything else: that is a stop, not a failure.
    [ -z "$stopping" ] || exit "$stopping"
    case "$krc" in
      0) break ;;
      3) ;;
      *) echo "tci-run: the detector failed (exit $krc)" >&2; exit 1 ;;
    esac
    # Only once the detector has said "no radio" is that put on record: until
    # then the pages read tci.env (just written by detection) or the radio of
    # the run before.
    if [ "$announced" = no ]; then
      write_serving "$(tci_no_radio_record "${TCI_PIN:-}")"$'\n' || exit 1
      echo "tci-run: no radio: waiting for one" >&2; announced=yes
    fi
    tci_nap "$wait_s"
  done
  [ -z "$stopping" ] || exit "$stopping"
  # The radio served must be on record (ExecStopPost rx reads it): without it,
  # nothing starts and systemd tries again.
  write_serving "$tci_kept" || exit 1
  tci_export_lines <<<"$tci_kept"
  load_radio

  # answers: rigctld's port takes a connection.
  answers() { (exec 3<>"/dev/tcp/127.0.0.1/$rig_port") 2>/dev/null; }

  if [ "$driver" = hamlib ]; then
    "$rigctld" -m "$model" -r "$port" -s "$baud" -T 127.0.0.1 -t "$rig_port" "$held_off" &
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
  # A stop that came while the server was being started found no $srv to stop.
  [ -z "$stopping" ] || kill -TERM "$srv" 2>/dev/null

  rc=0 rig_died=no gone=no tick=""
  # While serving, the radio's port is looked at (never opened) every wait_s
  # seconds: wait -n has no timeout, so a sleep takes part in it.
  start_tick() { sleep "$wait_s" & tick=$!; }
  [ -z "$port" ] || start_tick
  while :; do
    ended=""
    ids=("$srv"); [ -z "$rig" ] || ids+=("$rig"); [ -z "$tick" ] || ids+=("$tick")
    wait -n -p ended "${ids[@]}"
    r=$?
    ended=${ended:-}   # unset by bash when a signal broke the wait
    if [ "$ended" = "$srv" ]; then
      rc=$r
      # Ended because its radio went (before the port check saw it): unplugged.
      [ -z "$port" ] || [ -e "$port" ] || [ -n "$stopping" ] || gone=yes
      break
    fi
    if [ -n "$rig" ] && [ "$ended" = "$rig" ]; then
      rig=""
      if [ -n "$port" ] && [ ! -e "$port" ] && [ "$gone" = no ]; then
        echo "tci-run: the radio's port is gone: stopping" >&2
        gone=yes
      else
        echo "tci-run: rigctld ended (exit $r); stopping the TCI server" >&2
        rig_died=yes
      fi
      kill -TERM "$srv" 2>/dev/null
    fi
    if [ -n "$tick" ] && [ "$ended" = "$tick" ]; then
      tick=""
      if [ -e "$port" ]; then start_tick; elif [ "$gone" = no ]; then
        echo "tci-run: the radio's port is gone: stopping" >&2
        gone=yes
        kill -TERM "$srv" 2>/dev/null
      fi
    fi
    # Anything else: a signal broke the wait; its trap has stopped the server.
  done
  [ -z "$tick" ] || kill "$tick" 2>/dev/null
  if [ -n "$rig" ]; then
    kill -TERM "$rig" 2>/dev/null
    wait "$rig" 2>/dev/null
  fi
  [ -n "$stopping" ] && exit "$stopping"
  [ "$rig_died" = yes ] && exit 1
  # The radio was unplugged: back to finding it or waiting, in this same
  # run (a restart by systemd would show TCI as failed on the pages).
  if [ "$gone" = yes ]; then srv="" rig=""; continue; fi
  exit "$rc"
done
