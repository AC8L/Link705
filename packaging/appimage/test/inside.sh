#!/usr/bin/env bash
# inside.sh FILE WHAT HOW...
#
# The steps that test.sh runs with the built AppImage FILE, which is copied
# under a name with spaces. HOW is mounted or unpacked, one after the other:
# as a double click starts the file, or with --appimage-extract-and-run. WHAT:
#
#   all    everything an ordinary user does, in a container of its own
#   here   the same on a computer that others use too: what these do is not
#          looked at, and so not whether something was written elsewhere. The
#          file is mounted and unpacked in this test's own folder, by TMPDIR,
#          so that another AppImage's folders in /tmp are not taken for its
#   root   refused as root
#   card   refused on a computer with a card's marker
#   full   not started when TMPDIR=/small has no room for the unpacked files
#
# Each step that passed is an "ok - " line; the first that does not is a FAIL
# line and the end, exit 1. The file is started only on a computer without a
# serial port, which is looked at before anything else and before each start.
# Its settings and running files are in a folder of this test's own, never in
# the user's.
set -u
export LC_ALL=C
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fail() { echo "FAIL: $1${how:+ ($how)}" >&2; exit 1; }
how="" since=$SECONDS
passed() { echo "ok - $1${how:+, $how} ($((SECONDS - since)) s)"; since=$SECONDS; }
no_serial() { bash "$here/no-serial.sh" || exit 1; }
no_serial
passed "no serial port"

file=$1 what=$2
shift 2
name=${file##*/}
version=${name#link705-}; version=${version%-linux-*}
commit=fedfad51acc2860b2916a1eef32ba4a500ff31ef
export PATH="$PATH:/usr/sbin:/sbin"
unset TMPDIR DISPLAY WAYLAND_DISPLAY XDG_CONFIG_HOME XDG_RUNTIME_DIR XDG_SESSION_ID
uid=$(id -u) || fail "there is no user"
tmp=$(mktemp -d /tmp/link705-test.XXXXXX) && [ -d "$tmp" ] || fail "there is no temporary folder"
work=$tmp/work
mkdir "$work" "$tmp/home" "$tmp/runtime" && chmod 700 "$tmp/runtime" || fail "the test's folders"
export HOME="$tmp/home"
settings=$HOME/.config/link705
app="$work/Link 705 (1).AppImage"
opt="" started="" server=""

# --- what was there before, and what is there since --------------------------

# places: where the runtime makes its folders.
places=/tmp
if [ "$what" = here ]; then
  places=$tmp/places
  mkdir "$places" && export TMPDIR="$places" || fail "the folder for the file's own"
fi
ls -d "$places"/.mount_* "$places"/appimage_extracted_* > "$work/trees-before" 2>/dev/null
ps -u "$uid" -o pid= | tr -d ' ' > "$work/processes-before"
# trees: the folders of the runtime since then, one a line.
trees() { ls -d "$places"/.mount_* "$places"/appimage_extracted_* 2>/dev/null | grep -vxF -f "$work/trees-before"; }
no_tree() { [ -z "$(trees)" ]; }
# ours NUMBER: whether the process has this test's folder in its environment,
# as all that Link705 starts has.
ours() { grep -qF "$tmp" "/proc/$1/environ" 2>/dev/null; }
# others: the user's processes since then but for this test's own, in the file
# others.
others() {
  local pid parent args
  ps -u "$uid" -o pid=,ppid=,args= > "$work/ps"
  while read -r pid parent args; do
    if grep -qx "$pid" "$work/processes-before"; then continue; fi
    if [ "$parent" = $$ ] && [ "$pid" != "$started" ]; then continue; fi
    if [ "$what" = here ] && ! ours "$pid"; then continue; fi
    echo "$pid $args"
  done < "$work/ps" > "$work/others"
}
alone() { others; [ ! -s "$work/others" ]; }

# finished is set at the end, and nowhere else.
finished=no
clean_up() {
  local code=$? pid tree
  [ "$finished" = yes ] || [ "$code" -ne 0 ] || code=1
  [ -z "$server" ] || kill "$server" 2>/dev/null
  if [ "$code" -ne 0 ]; then
    for f in "$work/said" "$work/out" "$work/err" "$settings/link705.log"; do
      [ ! -s "$f" ] || { echo "--- ${f##*/}:"; tail -n 30 "$f"; } >&2
    done
  fi
  others
  while read -r pid _; do if ours "$pid"; then kill -9 "$pid" 2>/dev/null; fi; done < "$work/others"
  # Only below this test's folder. What a container has in /tmp goes with it.
  for tree in "$tmp"/places/.mount_*; do
    [ ! -d "$tree" ] || fusermount3 -u -z "$tree" 2>/dev/null
  done
  rm -rf "${tmp:?}"
  exit "$code"
}
trap clean_up EXIT
trap 'exit 143' TERM INT HUP

# --- starting and asking ----------------------------------------------------

# start ARG...: the file in the background. What it says is in the file said.
start() {
  no_serial
  "$app" $opt "$@" < /dev/null > "$work/said" 2>&1 &
  started=$!
}
# run ARG...: the file to its end: rc, and the files out and err. "stop" may
# take 100 s before it says itself that something went wrong.
run() {
  no_serial
  rc=0
  timeout 120 "$app" $opt "$@" < /dev/null > "$work/out" 2> "$work/err" || rc=$?
}
python=$work/squashfs-root/usr/lib/link705/python/bin/python3
probe() { "$python" -I "$here/probe.py" "$@"; }
# within SECONDS COMMAND...: whether the command succeeds in that time.
within() {
  local until=$((SECONDS + $1)); shift
  until "$@"; do [ "$SECONDS" -lt "$until" ] || return 1; sleep 0.2; done
}
runs() { kill -0 "$1" 2>/dev/null; }
gone() { ! runs "$1"; }
# ended SECONDS: whether the started file ends in that time; its exit is in rc.
ended() {
  within "$1" gone "$started" || return 1
  rc=0
  { wait "$started"; } 2>/dev/null || rc=$?
}
# killed NUMBER...: bash would tell of the started one's end.
killed() {
  {
    kill -9 "$@"
    case " $* " in *" $started "*) wait "$started" ;; esac
  } 2>/dev/null
}
# answers: whether the station says within 30 s who it is.
answers() { probe station > "$work/station" 2> "$work/err"; }
page() { probe page "$1" > "$work/page" 2> "$work/err" && status=$(head -n 1 "$work/page"); }
says() { page "$1" && grep -qF "$2" "$work/page"; }
# closed PORT: whether nothing listens on it. No answer is not a closed port.
closed() {
  local at
  at=$(probe listens "$1") || fail "port $1: it cannot be seen whether something listens"
  [ -z "$at" ]
}
turn_on() {
  no_serial
  probe post /mode "mode=$1" > "$work/page" && [ "$(head -n 1 "$work/page")" = 200 ]
}
turn_off() {
  probe post /mode mode=standby > "$work/page" && [ "$(head -n 1 "$work/page")" = 200 ]
}
mode_is() { [ "$(cat "$settings/mode")" = "$1" ] || fail "the mode is $(cat "$settings/mode"), not $1"; }

# serving ARG...: started, and the pages answer. Finds the numbers of launch.py
# and the station, and the folder of the program.
serving() {
  start "$@"
  answers || fail "the pages do not answer within 30 s: $(cat "$work/err")"
  launcher=$(cat "$run/appimage.lock") && runs "$launcher" || fail "no launch.py holds $run/appimage.lock"
  station=$(pgrep -u "$uid" -f 'link705station serve') && [ "$(wc -w <<<"$station")" -eq 1 ] || fail "there is not one station: $station"
  tree=$(tr '\0' '\n' < "/proc/$launcher/cmdline" | sed -n 's#/launch\.py$##p')
  whole || fail "the program's folder is not whole"
  # The three signals that end a run come through.
  for pid in "$launcher" "$station"; do
    mask=$(sed -n 's/^SigBlk:[[:space:]]*//p' "/proc/$pid/status")
    [ -n "$mask" ] && [ $((0x$mask & 0x4003)) -eq 0 ] || fail "process $pid has signals blocked: $mask"
  done
}
# whole: whether every file of the program can be read, and is as packed.
whole() { [ -n "$tree" ] && diff -r "$work/squashfs-root" "$tree" > "$work/differs" 2>&1; }
# cleared SECONDS: the port free, no process and no folder left in that time.
cleared() {
  local until=$((SECONDS + $1)) left
  for left in "closed 8705" alone no_tree; do
    within $((until - SECONDS)) $left || { others; fail "after $1 s, not so: $left; processes: $(cat "$work/others"); folders: $(trees)"; }
  done
}
# stopped: "stop" given to a running one, which ends well and leaves nothing.
stopped() {
  local began=$SECONDS
  run stop
  [ "$rc" -eq 0 ] && [ $((SECONDS - began)) -le 50 ] || fail "stop: exit $rc after $((SECONDS - began)) s"
  ended 10 || fail "stop is done, and the started one runs on"
  [ "$rc" -eq 0 ] && grep -qxF "Stopping: the radio is returned to receive." "$work/said" || fail "stopped, it ended with $rc"
  cleared 15
}

# --- the steps --------------------------------------------------------------

refused() {
  run serve
  [ "$rc" -eq 1 ] && [ "$(cat "$work/err")" = "$1" ] || fail "$2: exit $rc"
  [ -z "$(ls -A "$HOME")" ] || fail "$2, and made $(find "$HOME" -mindepth 1)"
  within 10 no_tree || fail "$2, and left $(trees)"
}

once() {
  [ "$(od -An -tx1 -j8 -N3 "$app" | tr -d ' \n')" = 414902 ] || fail "it has not the mark of an AppImage"
  opt="" run --appimage-version
  [ "$rc" -eq 0 ] && grep -qF "$commit" "$work/out" "$work/err" || fail "--appimage-version: exit $rc"
  run --version
  [ "$rc" -eq 0 ] && [ "$(cat "$work/out")" = "Link705 $version" ] || fail "--version: exit $rc"
  passed "it is an AppImage"

  (cd "$work" && opt="" run --appimage-extract && exit "$rc") || fail "--appimage-extract: exit $?"
  find "$work/squashfs-root" -type f > "$work/files"
  n=0
  while IFS= read -r f; do
    [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
    n=$((n + 1))
    ldd "$f" > "$work/out" 2>&1
    if grep -q 'not found' "$work/out"; then fail "${f##*/} lacks something"; fi
  done < "$work/files"
  [ "$n" -gt 20 ] || fail "only $n programs and libraries were found"
  for p in "tools/arecord --version" "tools/aplay --version" "tools/amixer --version" "tools/alsactl --version" \
    "lib/hamlib/rigctl --version" "lib/hamlib/rigctld --version" "python/bin/python3 --version" \
    "bin/varanny --help" "bin/xara --help" "bin/benchprobe --help"; do
    f=$work/squashfs-root/usr/lib/link705/${p% *}
    rc=0
    timeout 60 "$f" "${p#* }" < /dev/null > "$work/out" 2>&1 || rc=$?
    [ "$rc" -eq 0 ] && [ -s "$work/out" ] && ! grep -q 'GLIBC_' "$work/out" || fail "$p: exit $rc"
    case "$p" in python*) grep -q '^Python 3\.13\.' "$work/out" || fail "another Python" ;; esac
  done
  passed "the programs run"
}

each() {
  # As a session has it, and without one.
  if [ "$how" = mounted ]; then
    export XDG_RUNTIME_DIR="$tmp/runtime"
    run=$XDG_RUNTIME_DIR/link705
  else
    unset XDG_RUNTIME_DIR
    run=$settings/run
  fi
  rm -rf "${HOME:?}/.config" "${tmp:?}/runtime/link705"
  touch "$work/mark"

  serving serve
  grep -q '"name": *"link705"' "$work/station" && grep -q '"kind": *"appimage"' "$work/station" &&
    grep -qF "\"$version\"" "$work/station" || fail "the station says: $(cat "$work/station")"
  [ "$(probe listens 8705)" = 127.0.0.1 ] || fail "port 8705 is open on: $(probe listens 8705)"
  page / && [ "$status" = 200 ] || fail "Main answers $status"
  for p in /wifi /update; do
    page "$p" && [ "$status" = 404 ] || fail "$p answers $status"
  done
  within 5 grep -qxF "Link705 is running: http://localhost:8705" "$work/said" || fail "it does not say its address"
  grep -qF "To stop it: Ctrl-C here, or \"'$app' stop\"." "$work/said" || fail "it does not say how to stop it"
  passed "serve"

  mode_is standby
  for p in 40001 4532 8273 8300 8085; do
    closed "$p" || fail "something listens on port $p"
  done
  passed "everything off"

  run
  [ "$rc" -eq 0 ] && grep -qxF "Link705 is already running: http://localhost:8705" "$work/out" || fail "a second start: exit $rc"
  run serve
  [ "$rc" -eq 1 ] && grep -qxF "Link705 is already running: http://localhost:8705" "$work/err" || fail "a second serve: exit $rc"
  answers && runs "$launcher" && whole || fail "after a second start the first does not run as before"
  only_ours() { [ "$(trees)" = "$tree" ]; }
  within 10 only_ours || fail "a second start left something: $(trees)"
  passed "a second start"

  turn_on tci || fail "TCI: the form answers $(cat "$work/page")"
  mode_is tci
  within 30 says / "TCI is On" || fail "Main does not say TCI is On"
  within 30 says /tci "no radio set" || fail "its tab does not say that no radio is set"
  turn_off || fail "off: the form answers $(cat "$work/page")"
  mode_is standby
  passed "TCI on without a radio"

  stopped
  run stop
  [ "$rc" -eq 0 ] && [ "$(cat "$work/out")" = "Link705 is not running." ] || fail "a second stop: exit $rc"
  passed "stop"

  rm -rf "$work/downloads"; mkdir "$work/downloads"
  echo "open('$work/downloads/loaded', 'w')" > "$work/downloads/json.py"
  cd "$work/downloads" || fail "the folder of downloads"
  export PYTHONPATH=/nowhere PYTHONHOME=/nowhere
  serving serve
  page / && [ "$status" = 200 ] || fail "a hostile shell: Main answers $status"
  stopped
  unset PYTHONPATH PYTHONHOME
  cd / && [ ! -e "$work/downloads/loaded" ] || fail "the current folder's json.py was loaded"
  passed "a hostile shell"

  serving serve
  turn_on tci && within 30 says / "TCI is On" || fail "TCI was not switched on"
  stopped
  serving serve
  mode_is tci
  within 30 says / "TCI is On" || fail "started again, TCI is not on"
  turn_off || fail "TCI was not switched off"
  stopped
  passed "the mode is kept"

  # The station held up, so that it is seen that its files stay for it.
  serving serve
  kill -STOP "$station"
  killed "$launcher"
  sleep 3
  runs "$station" && whole || fail "launch.py killed: the station still runs, and its files are not whole"
  kill -CONT "$station"
  ended 60 || fail "launch.py killed: the started one runs on"
  cleared 60
  passed "killed"

  # The same for the runner, which has to return the radio.
  serving serve
  turn_on tci && within 30 says / "TCI is On" || fail "TCI was not switched on"
  runner=$(pgrep -u "$uid" -f 'link705station.runner tci') && [ "$(wc -w <<<"$runner")" -eq 1 ] || fail "there is not one runner: $runner"
  kill -STOP "$runner"
  killed "$launcher" "$station"
  sleep 3
  if runs "$station"; then fail "the station outlives a kill"; fi
  runs "$runner" && whole || fail "launch.py and the station killed: the runner still runs, and its files are not whole"
  kill -CONT "$runner"
  ended 60 || fail "launch.py and the station killed: the started one runs on"
  cleared 60
  echo standby > "$settings/mode"
  passed "killed with its station"

  if [ "$how" = unpacked ]; then
    # systemd-tmpfiles leaves a folder in /tmp alone while it is locked.
    serving serve
    killed "$started"
    if flock -n -x "$tree" true; then fail "the runtime killed: the files are not locked, and the station runs"; fi
    answers && runs "$launcher" && whole || fail "the runtime killed: the station does not run as before"
    run stop
    [ "$rc" -eq 0 ] || fail "the runtime killed: stop: exit $rc"
    within 15 closed 8705 && within 60 alone || fail "the runtime killed: something is left: $(cat "$work/others")"
    flock -n -x "$tree" true || fail "the runtime killed: the files stay locked"
    rm -rf "${tree:?}"
    no_tree || fail "the runtime killed: more folders are left: $(trees)"
    passed "the runtime killed"

    for try in 1 2 3 4 5; do
      start serve
      until ! no_tree || gone "$started"; do sleep 0.01; done
      kill -STOP "$started"
      # The last file that is unpacked.
      if [ -e "$(trees)/usr/share/icons/hicolor/256x256/apps/link705.png" ]; then
        kill -CONT "$started"
        answers && run stop && [ "$rc" -eq 0 ] && ended 10 && [ "$rc" -eq 0 ] ||
          fail "setup: started and not seen unpacking, it does not stop well: exit $rc"
        cleared 15
        [ "$try" -lt 5 ] || fail "setup: it was never seen unpacking"
        continue
      fi
      break
    done
    kill -TERM "$started"
    kill -CONT "$started"
    ended 30 && [ "$rc" -eq 143 ] && [ ! -s "$work/said" ] || fail "ended while it unpacks: exit $rc"
    cleared 5
    passed "ended while it unpacks"
  else
    # Only a kill ends this one. The runner then stops the service.
    serving serve
    turn_on tci && within 30 says / "TCI is On" || fail "TCI was not switched on"
    kill -STOP "$station"
    hung="Link705 did not stop within 50 seconds. The radio may not be in receive: check it. See $settings/link705.log"
    run stop
    [ "$rc" -eq 1 ] && [ "$(cat "$work/err")" = "$hung" ] || fail "a hung station: stop: exit $rc"
    ended 10 && [ "$rc" -eq 1 ] && grep -qxF "$hung" "$work/said" || fail "a hung station: the started one: exit $rc"
    cleared 60
    echo standby > "$settings/mode"
    passed "a hung station"
  fi

  "$python" -I -m http.server 8705 --bind 127.0.0.1 --directory "$work/downloads" > /dev/null 2>&1 &
  server=$!
  listening() { ! closed 8705; }
  within 30 listening || fail "setup: the other program does not listen"
  run serve
  [ "$rc" -eq 1 ] && [ "$(tail -n 1 "$work/err")" = "Port 8705 is used by another program. Link705 needs it." ] || fail "a taken port: exit $rc"
  kill "$server"; { wait "$server"; } 2>/dev/null; server=""
  cleared 10
  passed "a taken port"

  if [ "$what" = all ]; then
    find / /dev/shm -xdev -newer "$work/mark" -user "$uid" 2>/dev/null |
      grep -vE "^($tmp|$work(/.*)?|$HOME|$HOME/\.config|$settings(/.*)?|$tmp/runtime|$run(/.*)?)\$" > "$work/written"
    [ ! -s "$work/written" ] || fail "written elsewhere: $(cat "$work/written")"
    passed "nothing else written"
  fi
}

cp "$file" "$app" && chmod 755 "$app" || fail "the file cannot be copied"
first=yes
for how; do
  case "$how" in
    mounted) opt="" ;;
    unpacked) opt=--appimage-extract-and-run ;;
    *) fail "HOW is mounted or unpacked" ;;
  esac
  case "$what" in
    all|here)
      [ "$first" = no ] || once
      each
      ;;
    root)
      [ "$uid" = 0 ] || fail "setup: the user is not root"
      refused "Link705 does not run as root. Start it as your own user, without sudo." "started as root"
      run stop
      [ "$rc" -eq 1 ] && grep -q '^Link705 does not run as root\.' "$work/err" || fail "stop as root: exit $rc"
      passed "refused as root"
      ;;
    card)
      refused "This computer is a Link705 card, or was set up by install.sh. It has all of this already: open its own pages." "a card's marker"
      passed "refused on a card"
      ;;
    full)
      export TMPDIR=/small
      [ -d "$TMPDIR" ] || fail "setup: there is no $TMPDIR"
      run serve
      [ "$rc" -eq 127 ] && [ ! -s "$work/out" ] && [ -z "$(ls -A "$HOME")" ] || fail "no room to unpack: exit $rc"
      [ -z "$(ls -A "$TMPDIR")" ] || fail "no room to unpack, and it left $(ls -A "$TMPDIR")"
      passed "no room to unpack"
      ;;
    *) fail "WHAT is all, here, root, card or full" ;;
  esac
  first=no
done
finished=yes
