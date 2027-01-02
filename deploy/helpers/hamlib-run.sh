#!/usr/bin/env bash
# hamlib-run [rx]: Hamlib Streaming's launcher, run by link705-hamlib.service
# as the user link705 with the settings of /etc/link705/hamlib.env in its
# environment. The radio is the saved one (/etc/link705/radio.json); radio
# keys in the environment are not used.
#
# hamlib-run     Serve. The saved radio is looked up without opening any port,
#                as tci-run does it (radio-config env), and written to serving
#                in the run directory (/run/link705-hamlib). With no radio
#                saved, one that cannot be served (also one with no Hamlib
#                model) or its port not there, the serving file names none (its
#                radio keys empty), it logs "no radio: waiting for one", with
#                the reason, once for each reason, and asks again every
#                TCI_WAIT_SECONDS (2). Then, before every start of rigctld
#                (the first too), the radio is returned to receive (tci-run rx
#                with the serving file; a failure is said and ignored): a USB
#                radio keyed by CAT can stay in transmit when its link drops,
#                and a new rigctld has seen no keying to undo. Then it starts
#                rigctld of the second Hamlib (hamlib-stream/rigctld) with the
#                radio's HAMLIB_MODEL (whatever CAT_DRIVER says, lab599 too),
#                CAT_DEVICE and CAT_BAUD, the arguments of the PTT method
#                CAT_PTT (link705tci.ptt; RTS and DTR held off but for the one
#                that is the PTT), the two sound names in the same --set-conf
#                (none, and no audio served, when a radio off the hat has no
#                TCI_AUDIO_DEVICE), the guard (no CW, CWR or CWN,
#                --max-tx=HAMLIB_MAX_TX_SECONDS, 180), port HAMLIB_PORT (4532)
#                and the address to listen on: HAMLIB_BIND when it is set,
#                else the Tailscale address while Tailscale is in force
#                (tailscale-bind, 2 s at most, asked before every start; in
#                doubt the last answer accepted in this run is used), else
#                every address (no -T). A doubt before the first accepted
#                answer of this run is every address too. What follows -T is
#                written to bind in the run directory before rigctld starts (an
#                empty file: every address); there is no such file while no
#                rigctld runs.
#                rigctld announces itself on the network (Bonjour) by the name
#                "hamlib-announce name" prints, asked before every start:
#                --announce=<name>. With no name (nothing printed, a failure,
#                or no answer in 5 s) it is started without, and that is said.
#                Before that rigctld itself is asked whether it has the option
#                (its --help, 5 s at most): one of an earlier release does not,
#                and would end at once. One that does not, or does not answer,
#                is started without, no name is asked, and that is said.
#                While serving, every TCI_WAIT_SECONDS it is checked that
#                CAT_DEVICE still exists (it is never opened) and, with
#                HAMLIB_BIND empty, tailscale-bind is asked again. When the
#                port is gone (a USB radio unplugged) or the answer differs
#                from what rigctld was given, rigctld is stopped (TERM, and
#                KILL after HAMLIB_STOP_SECONDS, 10) and it starts over, in the
#                same run. (A restart by systemd would show the mode as failed
#                on the pages.) A doubt (no answer in time, exit 3, anything
#                but exit 0 with one address of 100.64.0.0/10 or exit 1 with
#                nothing) is no change. Exit: 143, 130 or 129 after TERM, INT or
#                HUP (rigctld is stopped first; also while waiting); 1 when
#                rigctld ended by itself, the PTT arguments could not be had,
#                the sound device's name cannot be given to rigctld, or the
#                saved radio could not be looked up or a file not written.
#                rig-status in the run directory says whether the radio answers
#                (the Radio tab): one word, connected or disconnected. rigctld
#                runs on when it could not open the radio, so it is asked: one
#                connection to its port (the address after -T, else 127.0.0.1),
#                the line f (get frequency; each question is one read, FA; or
#                its like, to the radio; nothing else is ever sent), and only
#                digits and a newline back within HAMLIB_ASK_TIMEOUT (3 s) is
#                connected. It is first asked as soon as rigctld accepts a
#                connection (none within HAMLIB_LISTEN_SECONDS, 10:
#                disconnected), then no sooner than 5 seconds after the last
#                answer was taken (at once when the clock was set back
#                meanwhile), by a child whose answer a later tick takes, never
#                two at once. The file is written when the word changes, and
#                there is none before a start's first answer, while waiting for
#                a radio or once the launcher has ended.
# hamlib-run rx  Return the radio served to receive, once: tci-run rx with
#                TCI_SERVING the run directory's serving file (with no such
#                file, the saved radio). Its exit is tci-run's.
#
# The sound names: on the Digirig Zero hat (TCI_AUDIO_CHANNEL left or right)
# link705_radio_a or link705_radio_b, defined in the card's own ALSA file
# (varanny-asound.conf in LINK705_SHARE), which rigctld alone is given through
# ALSA_CONFIG_PATH; else TCI_AUDIO_DEVICE without its ",DEV=0".
#
# LINK705_LIB (/usr/local/lib/link705, where tci-run, tci-lib.sh,
# tailscale-bind, radio-config, hamlib-announce and hamlib-stream/ are),
# HAMLIB_RUN_DIR, LINK705_SHARE (/usr/local/share/link705),
# LINK705_RADIO_FILE, TCI_RADIOS,
# TCI_PYTHON, TCI_PYDIR, TCI_WAIT_SECONDS, HAMLIB_STOP_SECONDS,
# HAMLIB_ASK_TIMEOUT, HAMLIB_LISTEN_SECONDS and HAMLIB_ASK_TCP (/dev/tcp)
# override (tests).
set -u
lib=${LINK705_LIB:-/usr/local/lib/link705}
share=${LINK705_SHARE:-/usr/local/share/link705}
run_dir=${HAMLIB_RUN_DIR:-/run/link705-hamlib}
serving=$run_dir/serving
bind_file=$run_dir/bind
rig_file=$run_dir/rig-status
rigctld=$lib/hamlib-stream/rigctld
radio_file=${LINK705_RADIO_FILE:-/etc/link705/radio.json}
radios=${TCI_RADIOS:-/usr/local/share/link705/radios}
python=${TCI_PYTHON:-/usr/bin/python3}
pydir=${TCI_PYDIR:-/usr/local/lib/link705/tci}
wait_s=${TCI_WAIT_SECONDS:-2}
# number VALUE: digits as the decimal number they are (010 is 10, as the
# precheck reads it), anything else as it is.
number() { if [[ "$1" =~ ^[0-9]+$ ]]; then echo $((10#$1)); else printf '%s\n' "$1"; fi; }
tcp_port=$(number "${HAMLIB_PORT:-4532}")
max_tx=$(number "${HAMLIB_MAX_TX_SECONDS:-180}")
bind=${HAMLIB_BIND:-}
stop_s=${HAMLIB_STOP_SECONDS:-10}
ask_tcp=${HAMLIB_ASK_TCP:-/dev/tcp}
ask_timeout=${HAMLIB_ASK_TIMEOUT:-3}
listen_s=${HAMLIB_LISTEN_SECONDS:-10}
ask_every=5

case "${1:-} $#" in
  "rx 1") TCI_SERVING="$serving" exec "$lib/tci-run" rx ;;
  " 0") ;;
  *) echo "usage: hamlib-run [rx]" >&2; exit 2 ;;
esac
. "$lib/tci-lib.sh" || { echo "hamlib-run: cannot read $lib/tci-lib.sh" >&2; exit 1; }
# What the environment says of a radio is not one.
unset $TCI_RADIO_KEYS

rig="" tick="" stopping=""
on_signal() {
  stopping=$1
  [ -z "$rig" ] || kill -TERM "$rig" 2>/dev/null
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

# stop_rig SECONDS: TERM to rigctld, KILL when it still runs SECONDS later.
# Nothing when none runs. rigctld is not waited for: bash collects it during the
# sleeps, and a wait for a child already collected can hang (tci-run.sh).
stop_rig() {
  local n=0
  [ -n "$rig" ] || return 0
  kill -TERM "$rig" 2>/dev/null
  while kill -0 "$rig" 2>/dev/null && [ "$n" -lt $(($1 * 10)) ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$rig" 2>/dev/null; then
    echo "hamlib-run: rigctld had not ended $1 s after TERM: KILL" >&2
    kill -KILL "$rig" 2>/dev/null
    n=0
    while kill -0 "$rig" 2>/dev/null && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
  fi
  rig=""
}
# The question whether the radio answers (rig-status). While one is open probe
# is the child's pid and its answer comes on fd 4. answered_at (when the last
# answer was taken), asked_at and ask_end (of the open question) are
# microseconds of the wall clock, as now_us sets now: it can be set back, and a
# recorded time later than now then says nothing.
probe="" answered_at=0 asked_at=0 ask_end=0 ask_first=no
now_us() { now=${EPOCHREALTIME//[!0-9]/}; }

# question HOST FIRST: the child. Prints the word. FIRST yes: a connection
# that is refused is tried again for listen_s seconds.
question() {
  local line="" now end
  now_us; end=$((now + listen_s * 1000000))
  until { exec 5<>"$ask_tcp/$1/$tcp_port"; } 2>/dev/null; do
    now_us
    if [ "$2" != yes ] || [ "$now" -ge "$end" ]; then echo disconnected; return; fi
    sleep 0.2
  done
  printf 'f\n' >&5
  # What came with no newline (time up, or the connection's end) is no answer.
  IFS= read -r -t "$ask_timeout" line <&5 || line=""
  if [[ "$line" =~ ^[0-9]+$ ]]; then echo connected; else echo disconnected; fi
}

# ask_rig FIRST: opens a question and returns. The child bounds itself; ask_end
# is for one stuck in connect.
ask_rig() {
  local now wait_for=$((ask_timeout + 2))
  [ "$1" != yes ] || wait_for=$((wait_for + listen_s))
  now_us; ask_first=$1 asked_at=$now ask_end=$((now + wait_for * 1000000))
  exec 4< <(question "${listen:-127.0.0.1}" "$1" 2>/dev/null)
  probe=$!
}

# drop_question: no question is open afterwards. A child that has printed
# nothing yet is killed; none is waited for.
drop_question() {
  [ -n "$probe" ] || return 0
  read -r -t 0 -u 4 || kill -KILL "$probe" 2>/dev/null
  exec 4<&-
  probe=""
}

# rig_tick: on a serving tick, takes an answer, or opens the next question.
rig_tick() {
  local word="" old="" now
  now_us
  if [ -n "$probe" ]; then
    # read -t 0: there is something to read (the answer, or the pipe's end).
    if read -r -t 0 -u 4; then
      IFS= read -r -t 1 -u 4 word
    elif [ "$now" -lt "$asked_at" ]; then
      # The clock was set back: neither ask_end nor the child's own bound holds.
      drop_question
      ask_rig "$ask_first"
      return 0
    elif [ "$now" -lt "$ask_end" ]; then
      return 0
    fi
    drop_question
    answered_at=$now   # the next one is counted from here
    [ "$word" = connected ] || word=disconnected
    { IFS= read -r old < "$rig_file"; } 2>/dev/null
    [ "$old" = "$word" ] || put "$rig_file" "$word"$'\n' ""
  elif [ "$now" -lt "$answered_at" ] || [ $((now - answered_at)) -ge $((ask_every * 1000000)) ]; then
    ask_rig no
  fi
}

# No way out leaves a rigctld behind, or says that one listens or answers.
at_exit() {
  [ -z "$tick" ] || kill "$tick" 2>/dev/null
  drop_question
  stop_rig 2
  rm -f "$bind_file" "$rig_file" 2>/dev/null
}
trap at_exit EXIT

# put FILE TEXT [AFTER]: TEXT to FILE of the run directory, written whole. A
# failure is said, with AFTER ("; not starting" when not given) behind it.
put() {
  if mkdir -p "$run_dir" 2>/dev/null && printf '%s' "$2" > "$1.tmp" 2>/dev/null \
     && mv -f "$1.tmp" "$1" 2>/dev/null; then return 0; fi
  rm -f "$1.tmp" 2>/dev/null
  echo "hamlib-run: could not write $1${3-; not starting}" >&2
  return 1
}

# ask_tailscale: asks tailscale-bind once, 2 s in all at most. It only reads
# files and runs ip. 0 with the answer in tailscale: the address (exit 0, one
# line of 100.64.0.0/10), or nothing when Tailscale is not in force (exit 1,
# nothing printed; also without the helper). 1 on a doubt, tailscale empty:
# any other answer, or none in time (the helper is then killed).
ts_re='^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
ask_tailscale() {
  local out="" asker r rc
  tailscale=""
  [ -x "$lib/tailscale-bind" ] || return 0
  # exec: $! is the helper itself.
  exec 3< <(exec "$lib/tailscale-bind" 2>/dev/null)
  asker=$!
  # All it prints, to its end: there is no NUL, so read ends with 1 there, and
  # with more than 128 when the time is up.
  IFS= read -r -d '' -t 2 out <&3; r=$?
  exec 3<&-
  if [ "$r" -gt 128 ]; then
    kill -KILL "$asker" 2>/dev/null
    return 1
  fi
  # A stop: nobody needs the answer, and a wait after a signal can hang.
  [ -z "$stopping" ] || return 1
  wait "$asker"; rc=$?
  out=${out%$'\n'}
  if [ "$rc" -eq 0 ] && [[ "$out" =~ $ts_re ]]; then tailscale=$out; return 0; fi
  [ "$rc" -eq 1 ] && [ -z "$out" ]
}

# Find the radio (or wait for one), then serve it. When its port goes or
# Tailscale's answer changes, rigctld is stopped and this starts over.
said_no_sound=""
# The last answer of Tailscale's accepted in this run: the address, or empty
# (not in force, and before the first answer). A doubt leaves it as it is, so
# no doubt widens where rigctld listens.
kept=""
while :; do
  rm -f "$bind_file" "$rig_file" 2>/dev/null
  announced=""
  while :; do
    [ -z "$stopping" ] || exit "$stopping"
    # The radio to serve (exit 0, lines in $tci_kept), none or its port not
    # there (3, why in $tci_why), or a failure.
    tci_radio_there "$lib" "$radio_file" "$radios"; krc=$?
    # A stop kills radio-config with everything else: that is a stop, not a failure.
    [ -z "$stopping" ] || exit "$stopping"
    if [ "$krc" -eq 0 ] && ! grep -qE '^HAMLIB_MODEL=[0-9]+$' <<<"$tci_kept"; then
      krc=3 tci_why="the radio has no Hamlib model"
    fi
    case "$krc" in
      0) break ;;
      3) ;;
      *) echo "hamlib-run: the saved radio could not be looked up (exit $krc): $tci_why" >&2; exit 1 ;;
    esac
    if [ "$announced" != "($tci_why)" ]; then
      put "$serving" "$(tci_no_radio_record)"$'\n' || exit 1
      announced="($tci_why)"
      echo "hamlib-run: no radio: waiting for one $announced" >&2
    fi
    tci_nap "$wait_s"
  done
  # The radio served must be on record (ExecStopPost rx reads it): without it,
  # nothing starts and systemd tries again.
  put "$serving" "$tci_kept" || exit 1
  TCI_SERVING="$serving" "$lib/tci-run" rx ||
    echo "hamlib-run: the radio could not be returned to receive before the start (exit $?)" >&2
  [ -z "$stopping" ] || exit "$stopping"
  tci_export_lines <<<"$tci_kept"
  port=${CAT_DEVICE:-}

  if ! tci_ptt_args "$python" "$pydir" "${CAT_PTT:-RIG}" "$port" "$HAMLIB_MODEL"; then
    [ -z "$stopping" ] || exit "$stopping"
    echo "hamlib-run: no arguments for the PTT method ${CAT_PTT:-RIG}; not starting" >&2
    exit 1
  fi
  alsa=()
  case "${TCI_AUDIO_CHANNEL:-}" in
    left) sound=link705_radio_a ;;
    right) sound=link705_radio_b ;;
    *) sound=${TCI_AUDIO_DEVICE:-}; sound=${sound%,DEV=0} ;;
  esac
  case "${TCI_AUDIO_CHANNEL:-}" in
    left|right) alsa=(env "ALSA_CONFIG_PATH=/usr/share/alsa/alsa.conf:$share/varanny-asound.conf") ;;
  esac
  # A comma would end the value in --set-conf.
  if [[ "$sound" == *,* ]]; then
    echo "hamlib-run: the sound device's name cannot be given to rigctld: $sound" >&2
    exit 1
  fi
  if [ -n "$sound" ]; then
    # The sound names go into the PTT method's own --set-conf.
    names=stream_sndcard_capture=$sound,stream_sndcard_playback=$sound
    merged=no
    for i in "${!tci_ptt[@]}"; do
      case "${tci_ptt[i]}" in --set-conf=*) tci_ptt[i]+=,$names; merged=yes ;; esac
    done
    [ "$merged" = yes ] || tci_ptt+=("--set-conf=$names")
  elif [ -z "$said_no_sound" ]; then
    echo "hamlib-run: the saved radio has no sound device: no audio is served" >&2
    said_no_sound=yes
  fi

  listen=$bind
  if [ -z "$listen" ]; then
    ! ask_tailscale || kept=$tailscale
    listen=$kept
  fi
  # Whether this rigctld has --announce, and the name to announce, asked anew
  # for each start of rigctld.
  # Bounded: the announcement must never keep the radio from being served.
  announce=()
  help=$(timeout -k 1 5 "$rigctld" --help 2>/dev/null) || help=""
  [ -z "$stopping" ] || exit "$stopping"
  if grep -q -- --announce <<<"$help"; then
    name=$(timeout -k 1 5 "$lib/hamlib-announce" name) || name=""
    [ -z "$stopping" ] || exit "$stopping"
    if [ -n "$name" ]; then
      announce=("--announce=$name")
    else
      echo "hamlib-run: Hamlib Streaming is not announced on the network: no name for it" >&2
    fi
  else
    echo "hamlib-run: Hamlib Streaming is not announced on the network: this rigctld has no --announce" >&2
  fi
  put "$bind_file" "${listen:+$listen$'\n'}" || exit 1
  rm -f "$rig_file" 2>/dev/null   # no word outlives the rigctld it described

  # env becomes rigctld in the same process: $! is rigctld's.
  ${alsa[@]+"${alsa[@]}"} "$rigctld" -m "$HAMLIB_MODEL" -r "$port" -s "${CAT_BAUD:-}" -t "$tcp_port" \
    ${listen:+-T "$listen"} "${tci_ptt[@]}" --guard --refuse-modes=CW,CWR,CWN --max-tx="$max_tx" ${announce[@]+"${announce[@]}"} &
  rig=$!
  # A stop that came while rigctld was being started found no $rig to stop.
  [ -z "$stopping" ] || kill -TERM "$rig" 2>/dev/null

  gone=no changed=no r=unknown
  # While serving, every wait_s seconds the radio's port is looked at (never
  # opened) and Tailscale is asked: wait -n has no timeout, so a sleep takes
  # part in it.
  start_tick() { sleep "$wait_s" & tick=$!; }
  start_tick
  [ -n "$stopping" ] || ask_rig yes
  while [ -z "$stopping" ]; do
    ended=""
    ids=("$rig"); [ -z "$tick" ] || ids+=("$tick")
    wait -n -p ended "${ids[@]}"
    status=$?
    ended=${ended:-}   # unset by bash when a signal broke the wait
    if [ "$ended" = "$rig" ]; then r=$status rig=""; break; fi
    if [ -n "$tick" ] && [ "$ended" = "$tick" ]; then
      tick=""
      if [ -n "$port" ] && [ ! -e "$port" ]; then
        echo "hamlib-run: the radio's port is gone: stopping" >&2
        gone=yes
        break
      fi
      rig_tick
      if [ -z "$bind" ] && ask_tailscale && [ "$tailscale" != "$listen" ] && [ -z "$stopping" ]; then
        echo "hamlib-run: Tailscale's address changed: starting rigctld again" >&2
        changed=yes kept=$tailscale
        break
      fi
      start_tick
    fi
    # bash can collect a child's end while it handles a signal or another
    # child's end, and wait -n then never names it.
    # One that is gone is collected: a wait for it can hang.
    kill -0 "$rig" 2>/dev/null || { rig=""; break; }
  done
  [ -z "$tick" ] || kill "$tick" 2>/dev/null
  tick=""
  drop_question
  rm -f "$rig_file" 2>/dev/null
  # Ended because its radio went (before the port check saw it): unplugged.
  [ -z "$port" ] || [ -e "$port" ] || gone=yes
  ran_out=no
  [ "$gone" = yes ] || [ "$changed" = yes ] || [ -n "$stopping" ] || ran_out=yes
  stop_rig "$stop_s"
  [ -z "$stopping" ] || exit "$stopping"
  if [ "$ran_out" = yes ]; then
    echo "hamlib-run: rigctld ended (exit $r)" >&2
    exit 1
  fi
done
