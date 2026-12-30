#!/usr/bin/env bash
# radio.sh /deb/link705-<VERSION>-linux-<arch>.deb
#
# The package while TCI serves a radio, as root in a container that test.sh
# started, with nothing of Link705 installed: switched off, killed, upgraded
# from an older package, refused, stopped and purged. The radio is Hamlib's
# model 1, a program that opens no device; its port is an empty file made here.
# A container has no sound card either, and /proc/asound cannot be made. So the
# older package, made here from the file, has two programs replaced:
#
#   lib/radio-config       runs the real one with --root /test-root, where the
#                          port and a sound card are
#   lib/hamlib/rigctl      runs the real one, then writes the time, what the
#                          unit was doing (systemd's SubState: start-pre,
#                          running, stop-post), its arguments and its exit code
#                          to rigctl.log in the settings; does not answer, exit
#                          5, while rigctl.refuses there names that state or
#                          says "always"
#
# No step sends the radio a command. "T 0", back to receive, is what the
# station itself sends, and is read from rigctl.log. It counts when it was
# answered, exit 0.
#
# Each step that passed is an "ok - " line; the first that does not is a FAIL
# line and the end, exit 1.
set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ok() { echo "ok - $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

# Before anything else.
bash "$here/no-serial.sh" || exit 1
echo "Replaced in the installed copy in this container, and nowhere else: /usr/lib/link705/lib/radio-config and /usr/lib/link705/lib/hamlib/rigctl (a pretend radio)"
ok "no serial port"

deb=$1
file=${deb##*/}
arch=${file##*-linux-}; arch=${arch%.deb}
version=${file#link705-}; version=${version%"-linux-$arch.deb"}
settings=/var/lib/link705-station
runs=/run/link705-station
lib=/usr/lib/link705/lib
marker=/usr/local/share/link705/version
port=/dev/serial/by-id/usb-Pretend_Radio_0001-if00
log=$settings/rigctl.log
refuses=$settings/rigctl.refuses
tmp=$(mktemp -d) && [ -d "$tmp" ] || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT
# apt reads the older package as a user of its own.
chmod 755 "$tmp"

probe() { python3 -I "$here/probe.py" "$@"; }
# apt ARG...: apt-get, silent but for a failure. What it said is in apt.log;
# dpkg's lines end in CR, since apt runs it on a terminal.
apt() {
  local rc=0
  apt-get -y "$@" > "$tmp/apt.pty" 2>&1 || rc=$?
  tr -d '\r' < "$tmp/apt.pty" > "$tmp/apt.log"
  return "$rc"
}
apt_said() { tail -n 40 "$tmp/apt.log"; }
# within SECONDS COMMAND...: whether the command succeeds in that time.
within() {
  local until=$((SECONDS + $1)); shift
  until "$@"; do [ "$SECONDS" -lt "$until" ] || return 1; sleep 0.5; done
}
unit() { systemctl show -p "$1" --value link705.service; }
# answers VERSION: whether the station says that it is this version.
answers() {
  for _ in 1 2 3 4; do
    probe station > "$tmp/station" 2> "$tmp/err" && break
  done
  grep -qF "\"version\":\"$1\"" "$tmp/station" || { cat "$tmp/station" "$tmp/err" >&2; return 1; }
}
says() { probe page "$1" > "$tmp/page" 2> "$tmp/err" && grep -qF "$2" "$tmp/page"; }

# closed PORT: whether nothing listens on it. No answer is not a closed port.
closed() {
  local at
  at=$(probe listens "$1") || fail "port $1: it cannot be seen whether something listens"
  [ -z "$at" ]
}

# running PROGRAM: the command lines of the processes that run it.
running() {
  local p line
  for p in /proc/[0-9]*/cmdline; do
    line=$({ tr '\0' ' ' < "$p"; } 2>/dev/null)
    case "$line" in "$1 "*) printf '%s\n' "$line" ;; esac
  done
}
count() { running "$1" | wc -l; }

# only_the_dummy: the end of everything if a Hamlib program runs, or has run,
# for another radio than model 1, or another radio is saved.
only_the_dummy() {
  local p line
  for p in /proc/[0-9]*/cmdline; do
    line=$({ tr '\0' ' ' < "$p"; } 2>/dev/null)
    case "$line" in
      *" -m 1 "*) ;;
      *"$lib/hamlib/rigctl"*) fail "a Hamlib program runs for another radio than the pretend one: $line" ;;
    esac
  done
  if [ -e "$log" ] && grep -v ' -m 1 ' "$log" >&2; then fail "rigctl ran for another radio than the pretend one"; fi
  if [ -e "$settings/radio.json" ]; then
    grep -q '"rig_model": 1,' "$settings/radio.json" && grep -qF "\"$port\"" "$settings/radio.json" ||
      fail "another radio than the pretend one is saved: $(cat "$settings/radio.json")"
  fi
}

# turn_on and turn_off: the switches of the Main page. With no radio saved
# the station asks every port it finds, so then there must be none.
turn_on() {
  only_the_dummy
  if [ ! -e "$settings/radio.json" ]; then
    bash "$here/no-serial.sh" || exit 1
  fi
  probe post /mode mode=tci > "$tmp/page" && [ "$(head -n 1 "$tmp/page")" = 200 ] || fail "TCI on: $(cat "$tmp/page")"
}
turn_off() {
  probe post /mode mode=standby > "$tmp/page" && [ "$(head -n 1 "$tmp/page")" = 200 ] || fail "TCI off: $(cat "$tmp/page")"
}

# greets PORT: whether the TCI server there says all of its greeting.
greets() {
  only_the_dummy
  probe greeting "$1" > "$tmp/greeting" 2> "$tmp/err" &&
    grep -q '^protocol:esdr,' "$tmp/greeting" && grep -q '^device:link705' "$tmp/greeting" &&
    grep -qx 'ready;' "$tmp/greeting"
}
greeted() { within "$2" greets "$1" || fail "no greeting on port $1 in $2 s: $(cat "$tmp/greeting" "$tmp/err")"; }

# lines: how many calls rigctl.log has. received N: the times, a line each, at
# which the radio was returned to receive, and answered, after the first N
# calls. asked N: after the first N calls, who asked for it and what came of
# it, each time: "stop-post=5 start-pre=0 ".
lines() { if [ -e "$log" ]; then wc -l < "$log"; else echo 0; fi; }
received() { if [ -e "$log" ]; then tail -n "+$(($1 + 1))" "$log" | sed -n 's/^\([0-9]*\) .* T 0 = 0$/\1/p'; fi; }

asked() { if [ -e "$log" ]; then tail -n "+$(($1 + 1))" "$log" | sed -n 's/^[0-9]* \([^ ]*\) .* T 0 = \([0-9]*\)$/\1=\2/p' | tr '\n' ' '; fi; }

# pretend HOME: the two programs of the copy in HOME replaced.
pretend() {
  mv "$1/lib/radio-config" "$1/lib/radio-config.real" &&
    mv "$1/lib/hamlib/rigctl" "$1/lib/hamlib/rigctl.real" || fail "setup: the two programs"
  cat > "$1/lib/radio-config" <<'EOF'
#!/usr/bin/python3 -I
import os
import sys

real = "/usr/lib/link705/lib/radio-config.real"
args = sys.argv[1:]
if args and args[0] in ("env", "choices", "make"):
    args[1:1] = ["--root", "/test-root"]
os.execv(real, [real] + args)
EOF
  cat > "$1/lib/hamlib/rigctl" <<'EOF'
#!/bin/sh
who=$(systemctl show -p SubState --value link705.service)
refuses=$(cat /var/lib/link705-station/rigctl.refuses 2>/dev/null)
case " $* " in
  *" -m 1 "*) case "$refuses" in always|"$who") rc=5 ;; *) /usr/lib/link705/lib/hamlib/rigctl.real "$@"; rc=$? ;; esac ;;
  *) echo "only the pretend radio is asked" >&2; rc=1 ;;
esac
echo "$(date +%s) ${who:--} $* = $rc" >> /var/lib/link705-station/rigctl.log
exit "$rc"
EOF
  chmod 755 "$1/lib/radio-config" "$1/lib/hamlib/rigctl"
}
# real HOME: the package's own two are back.
real() {
  mv -f "$1/lib/radio-config.real" "$1/lib/radio-config" &&
    mv -f "$1/lib/hamlib/rigctl.real" "$1/lib/hamlib/rigctl" || fail "setup: the two programs back"
}

older="$tmp/older"
dpkg-deb -R "$deb" "$older" || fail "setup: the package cannot be taken apart"
sed -i 's/^Version: .*/Version: 0.0~older/' "$older/DEBIAN/control"
echo 0.0-older > "$older/usr/lib/link705/share/version"
pretend "$older/usr/lib/link705"
dpkg-deb --root-owner-group --build "$older" "$tmp/older.deb" > /dev/null || fail "setup: the older package cannot be made"
rm -r "$older"
apt install "$tmp/older.deb" || fail "the older package: $(apt_said)"
answers 0.0-older || fail "the older package: the station is another"
ok "older installed"

# The Radio tab is there while TCI is on. The port is made after that: there is
# none while the station looks for a radio.
turn_on
mkdir -p /test-root/proc/asound/card0 "/test-root${port%/*}" "${port%/*}" &&
  ln -s card0 /test-root/proc/asound/Pretend && : > "/test-root$port" && : > "$port" || fail "setup: the pretend port"
probe post /radio/save model=1 "port=$port" baud=9600 ptt=RIG audio=Pretend > "$tmp/page" || fail "the radio was not saved"
[ "$(head -n 1 "$tmp/page")" = 200 ] || fail "the radio: the form answers $(cat "$tmp/page")"
[ -f "$settings/radio.json" ] || fail "there is no radio.json"
only_the_dummy
[ "$(stat -c '%U:%G %a' "$settings/radio.json")" = "link705:link705 600" ] ||
  fail "radio.json is $(stat -c '%U:%G %a' "$settings/radio.json")"
ok "radio saved through the page"

avahi=/usr/bin/avahi-publish-service
greeted 40001 30
[ "$(count "$lib/hamlib/rigctld")" -eq 1 ] || fail "not one rigctld runs: $(running "$lib/hamlib/rigctld")"
running "$lib/hamlib/rigctld" | grep -q "^$lib/hamlib/rigctld -m 1 -r $port " || fail "rigctld runs so: $(running "$lib/hamlib/rigctld")"
[ "$(count "$avahi")" -eq 1 ] || fail "not one avahi-publish-service runs: $(running "$avahi")"
running "$avahi" | grep -q ' _tci\._tcp 40001 $' || fail "it is announced so: $(running "$avahi")"
[ "$(unit NRestarts)" = 0 ] || fail "the service was started again $(unit NRestarts) times"
ok "TCI answers"

# nothing_serves PORT: TCI on PORT and what belongs to it is gone.
nothing_serves() {
  local p
  for p in "$1" 4532; do closed "$p" || fail "something still listens on port $p"; done
  [ "$(count "$lib/hamlib/rigctld")" -eq 0 ] || fail "rigctld still runs"
  [ "$(count "$avahi")" -eq 0 ] || fail "it is still announced"
}
before=$(lines)
turn_off
nothing_serves 40001
[ -n "$(received "$before")" ] || fail "off: the radio was not returned to receive: $(cat "$log")"
ok "off"

# again: whether a station that is not process $pid serves the radio.
again() { case "$(unit MainPID)" in "$pid"|0) return 1 ;; esac; greets 40001; }
# killed NAME OPTION...: the station killed while it serves the radio.
killed() {
  local name=$1 pid before began; shift
  turn_on
  greeted 40001 30
  before=$(lines) pid=$(unit MainPID) began=$SECONDS
  # Debian 12's says "Input/output error" for processes that ended meanwhile.
  systemctl kill "$@" -s KILL link705.service 2> "$tmp/err"
  within 60 again || fail "$name: no greeting in 60 s: $(cat "$tmp/err")"
  [ $((SECONDS - began)) -le 60 ] || fail "$name: the greeting took $((SECONDS - began)) s"
  [ -n "$(received "$before")" ] || fail "$name: the radio was not returned to receive: $(cat "$log")"
  [ "$(count "$lib/hamlib/rigctld")" -eq 1 ] || fail "$name: not one rigctld runs: $(running "$lib/hamlib/rigctld")"
  echo "  the greeting is back after $((SECONDS - began)) s"
  ok "$name"
}
killed "the station killed" --kill-whom=main
killed "everything killed" --kill-whom=all

# first_asked WANTED ASKED: whether ASKED, of asked, begins with WANTED, or with
# one of the two in WANTED, "stop-post=0|start-pre=0".
first_asked() { case "$2" in "${1%%|*} "*|"${1##*|} "*) return 0 ;; *) return 1 ;; esac; }

# Two ways to kill every process of the unit at once. at_once: systemd does it,
# through the cgroup's cgroup.kill where it knows that file. On some kernels,
# Raspberry Pi OS's 6.18 is one, a process that systemd 257 then starts in the
# same cgroup is killed too, and that is the ExecStopPost; the cgroup of the
# next start is a new one. one_by_one: a signal to each process, after which
# the ExecStopPost runs on every system.
at_once() { systemctl kill --kill-whom=all -s KILL link705.service 2> "$tmp/err"; }
one_by_one() {
  local group pids
  group=$(unit ControlGroup)
  [ -n "$group" ] && pids=$(cat "/sys/fs/cgroup$group/cgroup.procs") && [ -n "$pids" ] ||
    fail "the unit's processes are not found"
  # A process that ended meanwhile is no failure.
  # shellcheck disable=SC2086
  kill -KILL $pids 2> "$tmp/err" || true
}

# returned_by STEP KILL WANTED [STATE]: every process of the unit killed by
# KILL, while the radio does not answer in STATE. WANTED is who asks for receive
# first and what comes of it; the radio must be returned within 10 seconds of
# the kill, 2 of which are the wait before the restart. The station and its
# runner ask too, a little later, as "running": without its place in the unit,
# an rx would not be missed.
returned_by() {
  local killed_at first
  turn_on
  greeted 40001 30
  [ "$#" -lt 4 ] || echo "$4" > "$refuses" || fail "setup: rigctl.refuses"
  before=$(lines) pid=$(unit MainPID) killed_at=$(date +%s)
  "$2"
  within 60 again || fail "$1: no greeting in 60 s: $(cat "$tmp/err")"
  first_asked "$3" "$(asked "$before")" || fail "$1: not '$3' first, but '$(asked "$before")'"
  first=$(received "$before" | head -n 1)
  [ $((first - killed_at)) -le 10 ] || fail "$1: the radio was returned after $((first - killed_at)) s"
  rm -f "$refuses"
  echo "  asked for receive: $(asked "$before"), returned after $((first - killed_at)) s"
  ok "$1"
}
returned_by "everything killed: returned by the unit, at the stop or at the next start" at_once "stop-post=0|start-pre=0"
returned_by "everything killed and no answer after the stop: returned by the unit before the start" one_by_one "stop-post=5 start-pre=0" stop-post

# unreturned STEP: TCI served and switched off, and the service stopped, while
# the radio does not answer: it stays on record.
record=$runs/tci/serving
unreturned() {
  turn_on
  greeted 40001 30
  echo always > "$refuses" || fail "setup: rigctl.refuses"
  turn_off
  systemctl stop link705.service || fail "$1: stop"
  [ "$(unit ActiveState) $(unit Result) $(unit ExecMainStatus)" = "failed exit-code 1" ] ||
    fail "$1: stopped, the service is: $(unit ActiveState) $(unit Result) $(unit ExecMainStatus)"
  [ -s "$record" ] || fail "$1: after the stop the radio is not on record: $(ls -lR "$runs" 2>&1)"
}
# started VERSION: the service started, and it answers. systemd refuses a sixth
# start within 10 seconds, and these steps make many: the count begins anew.
started() { systemctl reset-failed link705.service && systemctl start link705.service && answers "$1"; }
# prerm: what the installed package's prerm says at a removal.
prerm() { sh /var/lib/dpkg/info/link705.prerm remove 2>&1 || fail "prerm: exit $?"; }

name="not returned before a stop: returned at the next start"
unreturned "$name"
rm "$refuses"
before=$(lines)
started 0.0-older || fail "$name: started again, the station does not answer"
case "$(asked "$before")" in "start-pre=0 "*) ;; *) fail "$name: asked so: $(asked "$before")" ;; esac
[ ! -e "$record" ] || fail "$name: the radio is still on record"
said=$(prerm) || fail "$name: $said"
[ -z "$said" ] || fail "$name: a removal after that says: $said"
started 0.0-older || fail "$name: the station does not answer"
ok "not returned before a stop: returned at the next start"

name="not returned by the next stop either: said at the removal"
unreturned "$name"
before=$(lines)
started 0.0-older || fail "$name: started again, the station does not answer"
case "$(asked "$before")" in "start-pre=5 "*) ;; *) fail "$name: asked so: $(asked "$before")" ;; esac
case "$(asked "$before")" in *=0*) fail "$name: the radio answered: $(asked "$before")" ;; esac
said=$(prerm) || fail "$name: $said"
[ "$said" = "link705: the service did not stop cleanly; the radio may not be in receive: check it. See: journalctl -u link705" ] ||
  fail "$name: a removal says '$said'; the service is: $(unit ActiveState) $(unit Result) $(unit ExecMainStatus)"
rm "$refuses"
before=$(lines)
started 0.0-older || fail "$name: the station does not answer"
[ -n "$(received "$before")" ] || fail "$name: the radio was not returned to receive: $(cat "$log")"
turn_on
ok "not returned by the next stop either: said at the removal"

# The starts so far are not counted for the steps that follow either.
systemctl reset-failed link705.service || fail "setup: the count of the starts"

sums() { (cd "$settings" && sha256sum radio.json tci.env varanny.env station.conf mode); }
same() { sums | diff "$tmp/sums" - >&2 || fail "$1: the settings differ"; }
is_active() { [ "$(systemctl is-active link705.service)" = active ] || fail "$1: the service is $(systemctl is-active link705.service)"; }
# waits: the real radio-config finds no sound card, so TCI is on without a radio.
waits() {
  within 30 says / "TCI is On" && within 30 says /tci "the sound card Pretend is not there" ||
    fail "$1: the pages do not say what TCI waits for"
}
sed -i 's/^TCI_PORT=.*/TCI_PORT=40011/' "$settings/tci.env"
grep -qx 'TCI_PORT=40011' "$settings/tci.env" || fail "setup: tci.env has no TCI_PORT"
greeted 40001 30
sums > "$tmp/sums"
before=$(lines)
apt install "$deb" || fail "upgrade: $(apt_said)"
if grep '^link705: ' "$tmp/apt.log" >&2; then fail "upgrade: a clean stop, and the package has something to say"; fi
# The package's old files are still all there when dpkg writes this line.
unpacked=$(sed -n 's/^\([^ ]* [^ ]*\) status half-installed link705:[^ ]* 0\.0~older$/\1/p' /var/log/dpkg.log | tail -n 1)
[ -n "$unpacked" ] || fail "upgrade: dpkg.log does not say when it unpacked: $(grep link705 /var/log/dpkg.log)"
first=$(received "$before" | head -n 1)
[ -n "$first" ] || fail "upgrade: the radio was not returned to receive: $(cat "$log")"
# Whole seconds: the same one is not later.
[ "$first" -le "$(date -d "$unpacked" +%s)" ] || fail "upgrade: receive at $first, unpacked at $unpacked"
answers "$version" || fail "upgrade: the station is another"
same upgrade
[ "$(cat "$settings/mode")" = tci ] || fail "upgrade: the mode is $(cat "$settings/mode")"
is_active upgrade
[ -z "$(dpkg --verify link705 2>&1)" ] && [ ! -e "$lib/radio-config.real" ] && [ ! -e "$lib/hamlib/rigctl.real" ] ||
  fail "upgrade: not all files are the new package's: $(dpkg --verify link705 2>&1)"
waits upgrade
ok "upgrade with TCI on"

mkdir -p "${marker%/*}" && echo 1.4 > "$marker"
if apt install --reinstall "$deb"; then fail "beside a card's marker it was installed"; fi
grep -qxF "link705: this computer is a Link705 card or was set up by install.sh, and has all of this already. Nothing was installed." "$tmp/apt.log" ||
  fail "refused, but it says: $(apt_said)"
answers "$version" || fail "refused: the station does not answer"
is_active refused
[ "$(dpkg-query -W -f '${Status}' link705)" = "install ok installed" ] || fail "refused: the package is: $(dpkg-query -W -f '${Status}' link705)"
same refused
waits refused
rm -r "${marker%/*}"
ok "refused upgrade"

# With the radio served once more, now on the port changed by hand.
systemctl stop link705.service || fail "stop"
pretend /usr/lib/link705
systemctl start link705.service && answers "$version" || fail "started again: the station does not answer"
greeted 40011 30
before=$(lines) began=$SECONDS
systemctl stop link705.service || fail "stop at shutdown"
took=$((SECONDS - began))
[ "$took" -lt 60 ] || fail "the stop took $took s"
[ "$(unit Result)" = success ] || fail "stopped: the result is $(unit Result)"
nothing_serves 40011
[ -n "$(received "$before")" ] || fail "stopped: the radio was not returned to receive: $(cat "$log")"
only_the_dummy
real /usr/lib/link705
echo "  stopped after $took s"
ok "stop at shutdown"

apt purge link705 || fail "purge: $(apt_said)"
rm -r /test-root "$port"
[ ! -e /usr/lib/link705 ] && [ "$(unit LoadState)" = not-found ] || fail "purged: the package or its unit is still there"
found=$(find / -xdev \( -path /test -o -path /deb -o -path /var/log -o -path "$tmp" \) -prune -o -name '*link705*' -print
  find /run -path /run/log -prune -o -name '*link705*' -print)
[ -z "$found" ] && [ ! -e "$runs" ] && [ ! -e "$log" ] || fail "purged: left behind: $found"
if getent passwd link705 || getent group link705; then fail "purged: the user or the group is left"; fi
found=$(grep -rl link705 /etc /var/lib/systemd | grep -vxE '/etc/(passwd|group|shadow|gshadow)-')
[ -z "$found" ] || fail "purged: still named in: $found"
ok "purge"
