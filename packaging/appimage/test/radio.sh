#!/usr/bin/env bash
# radio.sh FILE HOW...
#
# The AppImage FILE while TCI serves a radio: switched off, stopped, killed,
# its terminal closed, started again, and with a signal to everything of it at
# once, as at a shutdown. Each time the radio has to be returned to
# receive. HOW is mounted or unpacked, one after the other, as in inside.sh.
#
# It runs only in a container that test.sh made, and as root: it hands over /dev
# there to the ordinary user "tester", who runs the steps. On a computer itself
# it does nothing.
#
# The radio is Hamlib's model 1, a program that opens no device; its port is an
# empty file made here. A container has no sound card either, and /proc/asound
# cannot be made. So a changed copy of the file is tested, with the file's own
# runtime, in which two programs are replaced:
#
#   lib/radio-config   runs the real one with --root /test-root, where the port
#                      and a sound card are
#   lib/hamlib/rigctl  writes the time and its arguments to rigctl.log in the
#                      home folder, waits 2 s, writes TREE GONE there when it
#                      cannot read lib/tci-run beside it any more, then runs the
#                      real one and writes the time, its exit code and its
#                      arguments to rigctl.done
#
# No step sends the radio a command. "T 0", back to receive, is what the
# station itself sends. It counts when it was answered, exit 0.
#
# Each step that passed is an "ok - " line; the first that does not is a FAIL
# line and the end, exit 1.
set -u
export LC_ALL=C
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
how=""
fail() { echo "FAIL: $1${how:+ ($how)}" >&2; exit 1; }

# Before anything else.
in_test_container() { [ -e /.dockerenv ] && [ "$here" = /test ]; }
in_test_container || fail "radio.sh replaces files and makes a radio's port: it runs only in a container of test.sh, never on a computer itself"
bash "$here/no-serial.sh" || exit 1

port=/dev/serial/by-id/usb-Pretend_Radio_0001-if00
if [ "$(id -u)" = 0 ]; then
  mkdir -p /test-root/proc/asound/card0 "/test-root${port%/*}" &&
    ln -s card0 /test-root/proc/asound/Pretend && : > "/test-root$port" &&
    chown tester /dev || fail "setup: the pretend radio's places"
  exec setpriv --reuid=tester --regid=tester --init-groups bash "$here/radio.sh" "$@"
fi
echo "A changed test copy of the AppImage is tested, not the file itself: lib/radio-config and lib/hamlib/rigctl are replaced"
since=$SECONDS
passed() { echo "ok - $1${how:+, $how} ($((SECONDS - since)) s)"; since=$SECONDS; }
passed "no serial port"

file=$1; shift
export PATH="$PATH:/usr/sbin:/sbin"
unset TMPDIR DISPLAY WAYLAND_DISPLAY XDG_CONFIG_HOME XDG_RUNTIME_DIR XDG_SESSION_ID
uid=$(id -u)
work=$(mktemp -d /tmp/link705-radio.XXXXXX) && [ -d "$work" ] || fail "there is no temporary folder"
export HOME="$work/home"
mkdir "$HOME" "$work/runtime" && chmod 700 "$work/runtime" || fail "the test's folders"
settings=$HOME/.config/link705
asked=$HOME/rigctl.log
done=$HOME/rigctl.done
app="$work/Link 705 (1).AppImage"
opt="" started=""

ps -u "$uid" -o pid= | tr -d ' ' > "$work/processes-before"
trees() { ls -d /tmp/.mount_* /tmp/appimage_extracted_* 2>/dev/null; }
no_tree() { [ -z "$(trees)" ]; }
# others: the user's processes since then but for this test's own, in the file
# others.
others() {
  local pid parent args
  ps -u "$uid" -o pid=,ppid=,args= > "$work/ps"
  while read -r pid parent args; do
    if grep -qx "$pid" "$work/processes-before"; then continue; fi
    if [ "$parent" = $$ ] && [ "$pid" != "$started" ]; then continue; fi
    echo "$pid $args"
  done < "$work/ps" > "$work/others"
}
alone() { others; [ ! -s "$work/others" ]; }

# finished is set at the end, and nowhere else. What is left goes with the
# container.
finished=no
clean_up() {
  local code=$?
  [ "$finished" = yes ] || [ "$code" -ne 0 ] || code=1
  if [ "$code" -ne 0 ]; then
    for f in "$work/said" "$work/out" "$work/err" "$asked" "$done" "$settings/link705.log"; do
      [ ! -s "$f" ] || { echo "--- ${f##*/}:"; tail -n 30 "$f"; } >&2
    done
  fi
  exit "$code"
}
trap clean_up EXIT
trap 'exit 143' TERM INT HUP

# only_the_dummy: the end of everything if a Hamlib program runs, or has run,
# for another radio than model 1, or another radio is saved.
only_the_dummy() {
  local p line
  for p in /proc/[0-9]*/cmdline; do
    line=$({ tr '\0' ' ' < "$p"; } 2>/dev/null)
    case "$line" in
      *" -m 1 "*) ;;
      *lib/hamlib/rigctl*) fail "a Hamlib program runs for another radio than the pretend one: $line" ;;
    esac
  done
  if [ -e "$asked" ] && grep -v -e ' -m 1 ' -e ' TREE GONE$' "$asked" >&2; then
    fail "rigctl ran for another radio than the pretend one"
  fi
  if [ -e "$settings/radio.json" ]; then
    grep -q '"rig_model": 1,' "$settings/radio.json" && grep -qF "\"$port\"" "$settings/radio.json" ||
      fail "another radio than the pretend one is saved: $(cat "$settings/radio.json")"
  fi
}
# safe: before each start, and before a service is switched on. There is no
# port at all; or the empty file alone, with the pretend radio saved.
safe() {
  if [ ! -e /dev/serial ] && [ ! -L /dev/serial ]; then
    bash "$here/no-serial.sh" || exit 1
  else
    [ "$(find /dev/serial /dev/ttySC* /dev/ttyUSB* /dev/ttyACM* ! -type d 2>/dev/null)" = "$port" ] &&
      [ -f "$port" ] && [ ! -L "$port" ] && [ ! -s "$port" ] && [ -e "$settings/radio.json" ] ||
      fail "there is another port than the pretend one, or no radio is saved"
  fi
  only_the_dummy
}

# --- starting and asking ----------------------------------------------------

start() {
  safe
  # bash has what it starts so ignore SIGINT, which a person's shell does not.
  env --default-signal=INT "$app" $opt "$@" < /dev/null > "$work/said" 2>&1 &
  started=$!
}
run() {
  safe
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
# killed NUMBER...: bash would tell of the started one's end.
killed() {
  {
    kill -9 "$@"
    case " $* " in *" $started "*) wait "$started" ;; esac
  } 2>/dev/null
}
# closed PORT...: whether nothing listens on them. No answer is not a closed
# port.
closed() {
  local at p
  for p; do
    at=$(probe listens "$p") || fail "port $p: it cannot be seen whether something listens"
    [ -z "$at" ] || return 1
  done
}
form() { probe post "$@" > "$work/page" 2> "$work/err" && [ "$(head -n 1 "$work/page")" = 200 ]; }
turn_on() { safe; form /mode "mode=$1" || fail "$1 on: $(cat "$work/page" "$work/err")"; }
turn_off() { form /mode mode=standby || fail "off: $(cat "$work/page" "$work/err")"; }

# one WHAT PATTERN: the number of the only process of that kind.
one() {
  local n
  n=$(pgrep -u "$uid" -f "$2") && [ "$(wc -w <<<"$n")" -eq 1 ] || { echo "FAIL: there is not one $1: $n" >&2; return 1; }
  echo "$n"
}
# serving: the pages answer. Finds the numbers of launch.py and the station.
serving() {
  probe station > "$work/station" 2> "$work/err" || fail "the pages do not answer within 30 s: $(cat "$work/err")"
  launcher=$(cat "$run/appimage.lock") && runs "$launcher" || fail "no launch.py holds $run/appimage.lock"
  station=$(one station 'link705station serve') || exit 1
}
# greets: whether the TCI server says all of its greeting, by a rigctld that is
# not $old, a number from before.
old=""
rigctlds() { pgrep -u "$uid" -f 'lib/hamlib/rigctld '; }
no_rigctld() { [ -z "$(rigctlds)" ]; }
greets() {
  only_the_dummy
  probe greeting 40001 > "$work/greeting" 2> "$work/err" &&
    grep -q '^protocol:esdr,' "$work/greeting" && grep -qx 'ready;' "$work/greeting" &&
    ! no_rigctld && [ "$(rigctlds)" != "$old" ]
}
greeted() {
  within "${1:-30}" greets || fail "no greeting on port 40001 in ${1:-30} s: $(cat "$work/greeting" "$work/err")"
  rigctld=$(one rigctld 'lib/hamlib/rigctld ') || exit 1
  tr '\0' ' ' < "/proc/$rigctld/cmdline" | grep -qF " -m 1 -r $port " || fail "rigctld runs so: $(tr '\0' ' ' < "/proc/$rigctld/cmdline")"
}

# received: how often the radio was returned to receive, and answered.
# returned N: whether that is more than N, each call having been logged.
received() { if [ -e "$done" ]; then grep -c '^[0-9]* 0 .* T 0$' "$done"; else echo 0; fi; }
returned() {
  local n
  n=$(received)
  [ "$n" -gt "$1" ] && [ "$(grep -c ' T 0$' "$asked")" -ge "$n" ]
}
whole() { if grep 'TREE GONE' "$asked" >&2; then fail "$1: the program's files were gone before the radio was returned"; fi; }

# ended STEP N: launch.py is gone, by a kill or with its terminal: within 45 s
# the radio is returned, for the time that is more than N, by a rigctl whose
# files were there to the end; then nothing is left.
ended() {
  local began=$SECONDS left
  within 45 returned "$2" || fail "$1: the radio was not returned to receive in 45 s"
  took=$((SECONDS - began))
  whole "$1"
  only_the_dummy
  within 15 no_rigctld || fail "$1: rigctld still runs"
  for left in "closed 8705 40001 4532" alone no_tree; do
    within 60 $left || fail "$1: after 60 s, not so: $left; processes: $(cat "$work/others"); folders: $(trees)"
  done
  whole "$1"
  echo "  the radio was returned after $took s"
}

# all_signalled SIGNAL: a shutdown and a logout send it to every process of the
# user at once, also to the one that serves the files of a mounted AppImage.
all_signalled() {
  start serve
  serving
  greeted
  before=$(received)
  others
  kill -s "$1" $(cut -d' ' -f1 "$work/others")
  ended "everything signalled at once: $1" "$before"
}

# --- the changed copy -------------------------------------------------------

lib=$work/squashfs-root/usr/lib/link705/lib
cd "$work" && cp "$file" "$app" && chmod 755 "$app" || fail "setup: the file cannot be copied"
offset=$("$app" --appimage-offset) && [ "$offset" -gt 0 ] || fail "setup: --appimage-offset: $offset"
"$app" --appimage-extract > /dev/null || fail "setup: --appimage-extract"
for f in radio-config hamlib/rigctl; do
  [ -f "$lib/$f" ] && mv "$lib/$f" "$lib/$f.real" || fail "setup: the file has no lib/$f"
done
cat > "$lib/radio-config" <<'END'
#!/usr/bin/env -S python3 -I
import os
import sys

real = os.path.realpath(__file__) + ".real"
args = sys.argv[1:]
if args and args[0] in ("env", "choices", "make"):
    args[1:1] = ["--root", "/test-root"]
os.execv(real, [real] + args)
END
cat > "$lib/hamlib/rigctl" <<'END'
#!/bin/sh
here=$(dirname "$0")
echo "$(date +%s) $*" >> "$HOME/rigctl.log"
sleep 2
cat "$here/../tci-run" > /dev/null 2>&1 || echo "$(date +%s) TREE GONE" >> "$HOME/rigctl.log"
case " $* " in
  *" -m 1 "*) "$here/rigctl.real" "$@"; rc=$? ;;
  *) echo "only the pretend radio is asked" >&2; rc=1 ;;
esac
echo "$(date +%s) $rc $*" >> "$HOME/rigctl.done"
exit "$rc"
END
chmod 755 "$lib/radio-config" "$lib/hamlib/rigctl" || fail "setup: the two programs"
mksquashfs "$work/squashfs-root" "$work/tree" -all-root -noappend -comp zstd -no-progress > "$work/out" 2>&1 &&
  { head -c "$offset" "$file"; cat "$work/tree"; } > "$app" && rm "$work/tree" "$work/out" || fail "setup: the changed copy cannot be packed"

# --- the steps --------------------------------------------------------------

each() {
  # As a session has it, and without one.
  if [ "$how" = mounted ]; then
    export XDG_RUNTIME_DIR="$work/runtime"
    run=$XDG_RUNTIME_DIR/link705
  else
    unset XDG_RUNTIME_DIR
    run=$settings/run
  fi
  rm -rf "${HOME:?}/.config" "${work:?}/runtime/link705" "$asked" "$done"

  # The Radio tab is there while TCI is on. The port is made after that: there
  # is none while a service is on without a radio.
  start serve
  serving
  turn_on tci
  mkdir -p "${port%/*}" && : > "$port" || fail "setup: the pretend port"
  form /radio/save model=1 "port=$port" baud=9600 ptt=RIG audio=Pretend || fail "the radio: the form answers $(cat "$work/page" "$work/err")"
  [ -f "$settings/radio.json" ] || fail "there is no radio.json"
  only_the_dummy
  [ "$(stat -c %a "$settings/radio.json")" = 600 ] || fail "radio.json has mode $(stat -c %a "$settings/radio.json")"
  passed "radio saved through the page"

  greeted
  passed "TCI answers"

  before=$(received)
  turn_off
  returned "$before" || fail "off: the radio was not returned to receive"
  closed 40001 4532 || fail "off: something still listens on port 40001 or 4532"
  no_rigctld || fail "off: rigctld still runs"
  whole off
  passed "off"

  turn_on tci
  greeted
  before=$(received)
  run stop
  [ "$rc" -eq 0 ] || fail "stop: exit $rc"
  returned "$before" || fail "stop: it is done, and the radio was not returned to receive"
  closed 8705 40001 4532 || fail "stop: it is done, and something still listens"
  within 10 gone "$started" || fail "stop: it is done, and the started one runs on"
  ended stop "$before" > /dev/null
  passed "stop while TCI is on"

  start serve
  serving
  greeted
  before=$(received)
  killed "$launcher" "$station"
  ended "the window killed" "$before"
  passed "the window killed"

  # script gives it a terminal, which is gone when script is killed.
  mkfifo "$work/keys" && exec 9<> "$work/keys" || fail "setup: the terminal's keys"
  safe
  script -q -c "$(printf '%q ' "$app" $opt serve)" /dev/null <&9 9>&- > "$work/said" 2>&1 &
  started=$!
  serving
  [ "$(ps -o tty= -p "$launcher")" != "?" ] || fail "setup: it has no terminal"
  greeted
  before=$(received)
  killed "$started"
  ended "the terminal closed" "$before"
  exec 9>&-
  rm "$work/keys"
  passed "the terminal closed"

  start serve
  serving
  greeted
  before=$(received) old=$rigctld
  runner=$(one runner 'link705station.runner tci') || exit 1
  killed "$launcher" "$station"
  start serve
  serving
  greeted 90
  old=""
  gone "$runner" || fail "started again: it serves the radio, and the runner before is still at work"
  returned "$before" || fail "started again: the radio was not returned to receive"
  whole "started again"
  passed "started again at once after the kill"

  run stop
  [ "$rc" -eq 0 ] || fail "stop: exit $rc"
  ended stop "$before" > /dev/null
  all_signalled TERM
  passed "everything signalled at once: TERM"
  all_signalled HUP
  passed "everything signalled at once: HUP"
  all_signalled INT
  passed "everything signalled at once: INT"

  # The tab, and so the call, is there while Varanny is on.
  start serve
  serving
  turn_on varanny
  form /varanny/call call=K1ABC && grep -qx 'VARANNY_CALL=K1ABC' "$settings/varanny.env" || fail "the callsign was not saved: $(cat "$work/page" "$work/err")"
  takes() { (exec 3<> "/dev/tcp/127.0.0.1/$1") 2> /dev/null; }
  within 30 takes 8273 || fail "Varanny takes no connection on port 8273"
  # A client asks for the modem and stays connected. XARA is started, and ends
  # since it cannot open the pretend sound card.
  modem=$(sed -n 's/.*"Modems": \[{"Name": "\([^"]*\)".*/\1/p' "$run/varanny/varanny.json") && [ -n "$modem" ] || fail "setup: Varanny has no modem"
  exec 8<> /dev/tcp/127.0.0.1/8273 && printf 'start %s\n' "$modem" >&8 || fail "Varanny cannot be asked for its modem"
  no_sound() { grep -q ' xara: .*CARD=Pretend.*: No such device' "$settings/link705.log"; }
  within 10 no_sound || fail "XARA was not started, or did not end for want of a sound card"
  within 10 takes 4532 || fail "Varanny's rig control takes no connection on port 4532"
  only_the_dummy
  before=$(received)
  turn_off
  exec 8>&-
  closed 8273 8300 4532 || fail "Varanny is off, and something still listens on port 8273, 8300 or 4532"
  returned "$before" || fail "Varanny is off, and the radio was not returned to receive"
  passed "Varanny and its rig control; XARA starts and ends, since no sound card is there"

  run stop
  [ "$rc" -eq 0 ] || fail "the last stop: exit $rc"
  within 30 alone && within 30 no_tree || fail "the last stop: left: $(cat "$work/others") $(trees)"
  whole "the last stop"
  rm -r /dev/serial
}

for how; do
  case "$how" in
    mounted) opt="" ;;
    unpacked) opt=--appimage-extract-and-run ;;
    *) fail "HOW is mounted or unpacked" ;;
  esac
  each
done
finished=yes
