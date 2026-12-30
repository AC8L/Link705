#!/usr/bin/env bash
# tci-run [rx]: the TCI server's launcher, run by link705-tci.service as the
# user link705 with the settings of /etc/link705/tci.env in its environment.
#
# tci-run      Serve. First the saved radio (/etc/link705/radio.json) is looked
#              up without opening any port: radio-config env prints it as
#              KEY=VALUE lines, which are written to $TCI_SERVING
#              (/run/link705-tci/serving) and exported. Radio keys in the
#              environment (left in tci.env) are not used. With no radio saved,
#              one that cannot be served, or its port not there, the serving
#              file names none (its radio keys empty) and it logs "no radio:
#              waiting for one", with the reason, once for each reason, and
#              asks again every TCI_WAIT_SECONDS (2) until it gets one.
#              Then, for CAT_DRIVER=hamlib, rigctld is started first
#              (-m HAMLIB_MODEL -r CAT_DEVICE -s CAT_BAUD, on 127.0.0.1 port
#              RIGCTLD_PORT, 4532 by default, with the arguments of the PTT
#              method CAT_PTT: link705tci.ptt; RTS and DTR held off but for
#              the one that is the PTT) and the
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
#              radio); 1 when rigctld ended, never answered, the PTT
#              arguments could not be had or the saved radio could not be
#              looked up, or when the server ended and its exit was lost;
#              else the server's own exit.
#              The server says in the file $TCI_RIG_STATUS (rig-status beside
#              the serving file) whether the radio answers. That file is there
#              only while the server runs: it is removed before the server is
#              started, while waiting for a radio, once the server has ended
#              and at every exit.
# tci-run rx   Return the radio to receive, once, as the unit does before
#              every start and after every stop: lab599 sends RX; with
#              benchprobe, hamlib sets PTT off with rigctl, by the radio's PTT
#              method (CAT_PTT; empty is RIG); nothing is sent for NONE. The
#              radio is the one in $TCI_SERVING when that file exists (read
#              as KEY=VALUE lines; one naming no radio sends nothing), so a
#              radio is always returned by the method it was served with;
#              else the saved one, when its port is there. When the PTT
#              method's arguments cannot be had, PTT off is sent by CAT with
#              both lines held off. While the port is busy (a port still being
#              closed) it is tried again every 0.5 s for up to 5 seconds.
#              The exit is the command's own. The file $TCI_RIG_STATUS is
#              left as it is.
#
# TCI_RIGCTLD, TCI_RIGCTL, TCI_BENCHPROBE, TCI_PYTHON and TCI_PYDIR override
# the programs and the server's directory, TCI_RIG_TRIES the 50 tries of 0.2 s
# for rigctld's port, LINK705_RADIO_FILE the saved radio
# (/etc/link705/radio.json), TCI_RADIOS the profiles
# (/usr/local/share/link705/radios), TCI_SERVING the served-radio file,
# TCI_RIG_STATUS the file that says whether the radio answers, LINK705_LIB
# (/usr/local/lib/link705) where tci-lib.sh, radio-config and Hamlib
# (hamlib/) are (tests). The saved radio's lookup, the record of no
# radio, the reading of KEY=VALUE lines and the nap are tci-lib.sh's, shared
# with varanny-run.
set -u
lib=${LINK705_LIB:-/usr/local/lib/link705}
. "$lib/tci-lib.sh" || { echo "tci-run: cannot read $lib/tci-lib.sh" >&2; exit 1; }
rigctld=${TCI_RIGCTLD:-$lib/hamlib/rigctld}
rigctl=${TCI_RIGCTL:-$lib/hamlib/rigctl}
benchprobe=${TCI_BENCHPROBE:-/usr/local/bin/benchprobe}
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}

radio_file=${LINK705_RADIO_FILE:-/etc/link705/radio.json}
radios=${TCI_RADIOS:-/usr/local/share/link705/radios}
serving=${TCI_SERVING:-/run/link705-tci/serving}
wait_s=${TCI_WAIT_SECONDS:-2}
rig_tries=${TCI_RIG_TRIES:-50}
held_off=--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF
# What the environment says of a radio (left in tci.env) is not one.
unset $TCI_RADIO_KEYS

# load_radio: the radio's settings, from the environment.
load_radio() {
  driver=${CAT_DRIVER:-}
  port=${CAT_DEVICE:-}
  baud=${CAT_BAUD:-}
  model=${HAMLIB_MODEL:-}
  ptt=${CAT_PTT:-RIG}
  rig_port=${RIGCTLD_PORT:-4532}
}

rx() {
  local try=1 out r busy
  # A serving file that names no radio (written while waiting for one) means
  # nothing was served: the saved radio is not used in its place.
  if [ -r "$serving" ]; then
    tci_export_lines < "$serving"
  else
    tci_radio_there "$lib" "$radio_file" "$radios"; r=$?
    case "$r" in
      0) tci_export_lines <<<"$tci_kept" ;;
      3) return 0 ;;
      *) echo "tci-run: the saved radio could not be looked up (exit $r): $tci_why" >&2; return 1 ;;
    esac
  fi
  load_radio
  if [ "$driver" = hamlib ]; then
    if ! tci_ptt_args "$python" "$pydir" "$ptt" "$port" "$model"; then
      echo "tci-run: no arguments for the PTT method $ptt: PTT off is sent by CAT, RTS and DTR held off" >&2
      tci_ptt=("$held_off")
    fi
    # VOX, or keyed by hand: nothing to unkey. (A Lab599 radio is never this.)
    [ "${tci_ptt[*]:0:2}" != "-P NONE" ] || return 0
  fi
  while :; do
    case "$driver" in
      lab599) out=$("$benchprobe" cat -port "$port" -baud "$baud" -cmd "RX;" 2>&1); r=$? ;;
      hamlib) out=$("$rigctl" -m "$model" -r "$port" -s "$baud" "${tci_ptt[@]}" T 0 2>&1); r=$? ;;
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

export TCI_RIG_STATUS=${TCI_RIG_STATUS:-$(dirname "$serving")/rig-status}
# drop_rig_status: no server runs, so nobody knows whether the radio answers.
drop_rig_status() { rm -f "$TCI_RIG_STATUS" 2>/dev/null; }
trap drop_rig_status EXIT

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
# (tci_no_radio_record): the pages then say no radio, and rx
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
  drop_rig_status
  announced=""
  while :; do
    [ -z "$stopping" ] || exit "$stopping"
    # The radio to serve (exit 0, lines in $tci_kept), none or its port not
    # there (3, why in $tci_why), or a failure.
    tci_radio_there "$lib" "$radio_file" "$radios"; krc=$?
    # A stop kills radio-config with everything else: that is a stop, not a failure.
    [ -z "$stopping" ] || exit "$stopping"
    case "$krc" in
      0) break ;;
      3) ;;
      *) echo "tci-run: the saved radio could not be looked up (exit $krc): $tci_why" >&2; exit 1 ;;
    esac
    # Only once "no radio" is the answer is that put on record: until then
    # the record is that of the run before.
    if [ "$announced" != "($tci_why)" ]; then
      write_serving "$(tci_no_radio_record)"$'\n' || exit 1
      announced="($tci_why)"
      echo "tci-run: no radio: waiting for one $announced" >&2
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
    if ! tci_ptt_args "$python" "$pydir" "$ptt" "$port" "$model"; then
      [ -z "$stopping" ] || exit "$stopping"
      echo "tci-run: no arguments for the PTT method $ptt; not starting" >&2
      exit 1
    fi
    "$rigctld" -m "$model" -r "$port" -s "$baud" -T 127.0.0.1 -t "$rig_port" "${tci_ptt[@]}" &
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
    # bash can collect a child's end while it handles a signal or another
    # child's end, and wait -n then never names it. So on every pass: do
    # rigctld (here) and the server (below) still live? kill -0 also finds one
    # that has ended and is not collected yet: the next wait names it.
    if [ -n "$rig" ] && { [ "$ended" = "$rig" ] || ! kill -0 "$rig" 2>/dev/null; }; then
      [ "$ended" = "$rig" ] || r=unknown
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
    # The server ended and was not named. Its exit is not asked for: a wait
    # for a server already collected can hang.
    if ! kill -0 "$srv" 2>/dev/null; then
      rc=1
      [ -z "$port" ] || [ -e "$port" ] || [ -n "$stopping" ] || gone=yes
      break
    fi
  done
  drop_rig_status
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
