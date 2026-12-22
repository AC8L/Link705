#!/usr/bin/env bash
# varanny-run [rx]: Varanny's launcher, run by link705-varanny.service as the
# user link705 with the settings of /etc/link705/tci.env and
# /etc/link705/varanny.env in its environment.
#
# varanny-run     Run Varanny for the radio found. Each pass the settings
#                 are read afresh from $VARANNY_ENV_FILE (their VARANNY_,
#                 VARA_ and XARA_ keys, as KEY=VALUE lines, never run), so a
#                 callsign saved needs no restart to be seen, and the radio is
#                 found without opening any port, as tci-run finds it
#                 (link705tci.detect keep). Every pass writes the detector's
#                 answer to serving in the run directory
#                 (/run/link705-varanny), waiting or not: its KEY=VALUE lines
#                 when it found a radio, else (exit 3) the record tci-run
#                 writes for no radio (every radio key empty, TCI_PIN kept),
#                 so serving never names a radio that is not there. While
#                 there is no callsign or no radio, Varanny is not started:
#                 the file waiting there holds one word, callsign or radio
#                 (the callsign is looked at first), the reason is logged
#                 once, and it asks again every VARANNY_WAIT_SECONDS (2).
#                 Then it writes modem.ini ("[Setup]", "TCP Command Port=VARA_PORT")
#                 and varanny.json (Varanny on VARANNY_PORT, one modem named
#                 "<the card's name> HF" whose command is varanny-modem, rig
#                 control varanny-cat on VARANNY_RIG_PORT), removes waiting,
#                 exports the radio's lines and the settings, and runs
#                 Varanny (-config varanny.json) in a process group of its
#                 own (setsid) and with the card's name as its host name
#                 (as_host below), so that it announces the modem at the
#                 address the card answers at, <the card's name>.local.
#                 Varanny passes that environment to the modem
#                 and the rig control it starts, which are in that group too.
#                 While it runs, every VARANNY_WAIT_SECONDS it is checked
#                 that CAT_DEVICE still exists (it is never opened); when it
#                 is gone (a USB radio unplugged) Varanny is stopped and it
#                 starts over, in the same run: waiting for a radio, started
#                 again when it is back. (A restart by systemd would show
#                 Varanny as failed on the pages.) On TERM, INT or HUP
#                 Varanny is stopped. Stopping Varanny means its whole
#                 group: Varanny 0.3.5 ends on TERM without stopping the modem
#                 and the rig control it started, so TERM goes to the group,
#                 and the launcher waits until the group is empty; whatever
#                 is left after VARANNY_STOP_SECONDS (15) gets KILL, and is
#                 waited for up to 5 s more (inside the unit's
#                 TimeoutStopSec=30). Varanny ending by itself is followed by
#                 the same stop, for what it left behind. Exit: 143, 130 or
#                 129 after TERM, INT or HUP (also while waiting); 1 when the
#                 detector failed or a file could not be written; else
#                 Varanny's own exit, for systemd to start it all again.
#                 The card's name is QFT8_BRIDGE_NAME of the bridge's
#                 settings (its last line, raw text), else what
#                 bridge-name-default prints; link705 when that is not 1 to
#                 32 letters, digits or -.
# varanny-run rx  Return the radio served to receive, once: tci-run rx with
#                 TCI_SERVING the run directory's serving file (with no such
#                 file, the radio of the environment). Its exit is tci-run's.
#
# VARANNY_BIN (/usr/local/bin/varanny), VARANNY_RUN_DIR, VARANNY_ENV_FILE,
# VARANNY_STOP_SECONDS,
# VARANNY_BRIDGE_ENV (/etc/link705/qft8-bridge.env), LINK705_LIB
# (/usr/local/lib/link705, where tci-run and tci-lib.sh are) and tci-run's own
# TCI_ENV_FILE, TCI_RADIOS, TCI_PYTHON and TCI_PYDIR override the paths
# (tests). The detector's call, the record of no radio, the reading of
# KEY=VALUE lines and the nap are tci-lib.sh's, shared with tci-run, so the
# serving file is written as tci-run writes it.
set -u
varanny=${VARANNY_BIN:-/usr/local/bin/varanny}
run_dir=${VARANNY_RUN_DIR:-/run/link705-varanny}
settings=${VARANNY_ENV_FILE:-/etc/link705/varanny.env}
bridge_env=${VARANNY_BRIDGE_ENV:-/etc/link705/qft8-bridge.env}
lib=${LINK705_LIB:-/usr/local/lib/link705}
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}
envfile=${TCI_ENV_FILE:-/etc/link705/tci.env}
radios=${TCI_RADIOS:-/usr/local/share/link705/radios}
wait_s=${VARANNY_WAIT_SECONDS:-2}
stop_s=${VARANNY_STOP_SECONDS:-15}

case "${1:-} $#" in
  "rx 1") TCI_SERVING="$run_dir/serving" exec "$lib/tci-run" rx ;;
  " 0") ;;
  *) echo "usage: varanny-run [rx]" >&2; exit 2 ;;
esac
. "$lib/tci-lib.sh" || { echo "varanny-run: cannot read $lib/tci-lib.sh" >&2; exit 1; }

# read_settings: the settings file's keys, afresh; the defaults for those
# missing or empty. A file that cannot be read leaves the environment's.
read_settings() {
  if [ -r "$settings" ]; then
    unset VARANNY_CALL
    tci_export_lines < <(grep -E '^(VARANNY|VARA|XARA)_' "$settings")
  fi
  export VARANNY_CALL=${VARANNY_CALL:-}
  export VARANNY_PORT=${VARANNY_PORT:-8273}
  export VARA_PORT=${VARA_PORT:-8300}
  export VARANNY_RIG_PORT=${VARANNY_RIG_PORT:-4532}
  export XARA_UI_PORT=${XARA_UI_PORT:-8085}
  export XARA_HF_BANDWIDTH=${XARA_HF_BANDWIDTH:-2300}
}

# card_name: the name the modem goes by, before " HF".
card_name() {
  local n
  n=$(sed -n 's/^QFT8_BRIDGE_NAME=//p' "$bridge_env" 2>/dev/null | tail -n 1)
  [ -n "$n" ] || n=$("$lib/bridge-name-default" 2>/dev/null)
  if [[ "$n" =~ ^[A-Za-z0-9-]{1,32}$ ]]; then echo "$n"; else echo link705; fi
}

# as_host, run as python3 -I -c "$as_host" NAME PROGRAM ARGS...: becomes
# PROGRAM, which sees NAME as the system's host name; nothing else on the card
# does. Varanny announces the modem at <host name>.local and does not answer
# for that name's address itself (0.3.5), so it has to be the name avahi
# answers for, the card's (mdns-name), not the Pi's own: a client that was
# told link705.local on a card named otherwise found nothing there. A
# namespace of host names needs one of users when not made by root; the user
# and group stay what they are, and so does the access to the radio's port and
# sound device. When it cannot be done, that is said and PROGRAM run as it is.
as_host='import os, socket, sys
name, args = sys.argv[1], sys.argv[2:]
try:
    uid, gid = os.getuid(), os.getgid()
    os.unshare(os.CLONE_NEWUSER | os.CLONE_NEWUTS)
    for file, text in (("setgroups", "deny"), ("uid_map", f"{uid} {uid} 1"), ("gid_map", f"{gid} {gid} 1")):
        with open("/proc/self/" + file, "w") as f:
            f.write(text)
    socket.sethostname(name)
except (OSError, AttributeError) as e:
    print(f"varanny-run: Varanny keeps the host name of the system, not {name}: {e}", file=sys.stderr, flush=True)
os.execv(args[0], args)'

# put NAME TEXT: TEXT to the run directory's file NAME, written whole.
put() {
  if mkdir -p "$run_dir" 2>/dev/null && printf '%s' "$2" > "$run_dir/$1.tmp" 2>/dev/null \
     && mv -f "$run_dir/$1.tmp" "$run_dir/$1" 2>/dev/null; then return 0; fi
  rm -f "$run_dir/$1.tmp" 2>/dev/null
  echo "varanny-run: could not write $run_dir/$1; not starting" >&2
  return 1
}

# $pid is Varanny's, and the id of its process group (see where it starts).
pid="" stopping=""
# term_group: TERM to Varanny's group; to Varanny alone in the moment before
# setsid has made the group.
term_group() { kill -s TERM -- "-$pid" 2>/dev/null || kill -s TERM "$pid" 2>/dev/null; }
# group_alive: anything of Varanny's group still there (or Varanny itself,
# before the group is made).
group_alive() { kill -0 -- "-$pid" 2>/dev/null || kill -0 "$pid" 2>/dev/null; }
on_signal() {
  stopping=$1
  [ -z "$pid" ] || term_group
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

# stop_varanny: TERM to Varanny's whole group (Varanny, the modem, the rig
# control), and wait until the group is empty; after stop_s seconds KILL to
# the group, and up to 5 s more. Varanny's exit in rc.
stop_varanny() {
  local n=0
  term_group
  while group_alive && [ "$n" -lt $((stop_s * 10)) ]; do sleep 0.1; n=$((n + 1)); done
  if group_alive; then
    echo "varanny-run: Varanny's programs had not ended $stop_s s after TERM: KILL" >&2
    kill -s KILL -- "-$pid" 2>/dev/null || kill -s KILL "$pid" 2>/dev/null
    n=0
    while group_alive && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  fi
  wait_varanny
}
# wait_varanny: wait until Varanny has ended (a signal breaking the wait is
# not its end). Its exit in rc.
wait_varanny() {
  while :; do
    wait "$pid"; rc=$?
    kill -0 "$pid" 2>/dev/null || break
  done
  pid=""
}

while :; do
  said=""
  while :; do
    [ -z "$stopping" ] || exit "$stopping"
    read_settings
    # The radio (exit 0, lines in $tci_kept), none (3), or a failure (1, also
    # when the detector was killed with this script: a stop).
    tci_keep "$python" "$pydir" "$envfile" "$radios"; krc=$?
    [ -z "$stopping" ] || exit "$stopping"
    case "$krc" in
      0|3) ;;
      *) echo "varanny-run: the detector failed (exit $krc)" >&2; exit 1 ;;
    esac
    # The detector's answer of this pass is on record, waiting or not: the
    # pages show the radio while only the callsign is missing, and after an
    # unplug the old radio's record is replaced by none (as tci-run writes it).
    if [ "$krc" -eq 0 ]; then
      put serving "$tci_kept" || exit 1
    else
      put serving "$(tci_no_radio_record "${TCI_PIN:-}")"$'\n' || exit 1
    fi
    if [ -z "$VARANNY_CALL" ]; then why=callsign
    elif [ "$krc" -eq 3 ]; then why=radio
    else break
    fi
    put waiting "$why"$'\n' || exit 1
    if [ "$said" != "$why" ]; then
      case "$why" in
        callsign) echo "varanny-run: no callsign: waiting for one (the Varanny tab)" >&2 ;;
        radio) echo "varanny-run: no radio: waiting for one" >&2 ;;
      esac
      said=$why
    fi
    tci_nap "$wait_s"
  done

  for p in VARANNY_PORT VARA_PORT VARANNY_RIG_PORT XARA_UI_PORT; do
    [[ "${!p}" =~ ^[0-9]{1,5}$ ]] || { echo "varanny-run: $p is ${!p}, not a port number; not starting" >&2; exit 1; }
  done
  card=$(card_name); name="$card HF"
  put modem.ini "$(printf '[Setup]\nTCP Command Port=%s' "$VARA_PORT")"$'\n' || exit 1
  put varanny.json "$(printf '{"Port": %s, "Delay": 0, "Modems": [{"Name": "%s", "Type": "hf", "Cmd": "%s", "Args": "hf", "DefaultConfig": "%s", "CatCtrl": {"Port": %s, "Dialect": "hamlib", "Cmd": "%s", "Args": "run"}}]}' \
    "$((10#$VARANNY_PORT))" "$name" "$lib/varanny-modem" "$run_dir/modem.ini" "$((10#$VARANNY_RIG_PORT))" "$lib/varanny-cat")"$'\n' || exit 1
  rm -f "$run_dir/waiting"
  tci_export_lines <<<"$tci_kept"
  port=${CAT_DEVICE:-}

  # Its own process group, which the modem and the rig control it starts
  # join: a stop reaches them all. A child started with & by a script
  # (no job control) is in the script's group and does not lead one, so
  # setsid makes the new group in that same process, without a fork, and
  # $! is Varanny's pid and the group's id.
  # Python takes Varanny's place in that process the same way (as_host).
  setsid python3 -I -c "$as_host" "$card" "$varanny" -config "$run_dir/varanny.json" &
  pid=$!
  # A stop that came while Varanny was being started found no $pid to stop.
  if [ -n "$stopping" ]; then stop_varanny; exit "$stopping"; fi

  gone=no
  while :; do
    tci_nap "$wait_s"
    if [ -n "$stopping" ]; then stop_varanny; exit "$stopping"; fi
    # Varanny ended by itself: what it left behind is ended too.
    if ! kill -0 "$pid" 2>/dev/null; then stop_varanny; exit "$rc"; fi
    if [ -n "$port" ] && [ ! -e "$port" ]; then
      echo "varanny-run: the radio's port is gone: stopping Varanny" >&2
      stop_varanny
      [ -z "$stopping" ] || exit "$stopping"
      gone=yes
      break
    fi
  done
  # The radio was unplugged: back to finding it or waiting, in this same run.
  [ "$gone" = yes ] && continue
done
