#!/usr/bin/env bash
# lifecycle.sh /deb/link705-<VERSION>-linux-<arch>.deb
#
# The life of the package on one system, step by step, as root in a container
# that test.sh started: installed with apt, run, removed, purged and refused.
# Each step that passed is an "ok - " line; the first that does not is a FAIL
# line and the end, exit 1. The container is as it was at the start, but for
# the packages Link705 needs.
set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ok() { echo "ok - $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

# Before anything else.
bash "$here/no-serial.sh" || exit 1
ok "no serial port"

deb=$1
file=${deb##*/}
arch=${file##*-linux-}; arch=${arch%.deb}
version=${file#link705-}; version=${version%"-linux-$arch.deb"}
settings=/var/lib/link705-station
runs=/run/link705-station
lib=/usr/lib/link705
marker=/usr/local/share/link705/version
tmp=$(mktemp -d) && [ -d "$tmp" ] || fail "there is no temporary folder"
other=""
clean_up() {
  [ -z "$other" ] || kill "$other" 2>/dev/null
  rm -rf "${tmp:?}"
}
trap clean_up EXIT

probe() { python3 -I "$here/probe.py" "$@"; }
# apt ARG...: apt-get, silent but for a failure. What it said is in apt.log.
apt() {
  apt-get -y "$@" > "$tmp/apt.log" 2>&1 && return 0
  tail -n 40 "$tmp/apt.log" >&2
  return 1
}
# within SECONDS COMMAND...: whether the command succeeds in that time.
within() {
  local until=$((SECONDS + $1)); shift
  until "$@"; do [ "$SECONDS" -lt "$until" ] || return 1; sleep 0.5; done
}
unit() { systemctl show -p "$1" --value link705.service; }
is_active() { [ "$(systemctl is-active link705.service)" = "$1" ]; }
is_enabled() { [ "$(systemctl is-enabled link705.service 2>/dev/null)" = "$1" ]; }
user_there() { getent passwd link705 > /dev/null; }
# answers: whether the station says who it is. It holds its port for up to 85
# seconds before it answers.
answers() {
  for _ in 1 2 3 4; do probe station > "$tmp/station" 2> "$tmp/err" && return 0; done
  cat "$tmp/err" >&2
  return 1
}
page() { probe page "$1" > "$tmp/page" && status=$(head -n 1 "$tmp/page"); }
# closed PORT: whether nothing listens on it. No answer is not a closed port.
closed() {
  local at
  at=$(probe listens "$1") || fail "port $1: it cannot be seen whether something listens"
  [ -z "$at" ]
}
# turn_on MODE and turn_off: the switches of the Main page.
turn_on() {
  bash "$here/no-serial.sh" || exit 1
  probe post /mode "mode=$1" > "$tmp/page" && [ "$(head -n 1 "$tmp/page")" = 200 ]
}
turn_off() {
  probe post /mode mode=standby > "$tmp/page" && [ "$(head -n 1 "$tmp/page")" = 200 ]
}
says() { page "$1" && grep -qF "$2" "$tmp/page"; }

# tabs_answer MODE: every tab the pages show answers 200, MODE's among them.
tabs_answer() {
  local tab tabs
  page / || fail "Main does not answer"
  tabs=$(grep -o '<a href="/[a-z]*"' "$tmp/page" | cut -d'"' -f2 | sort -u)
  for tab in / /radio /sound "/$1"; do
    grep -qx "$tab" <<<"$tabs" || fail "$1 is on and there is no tab $tab, only: $tabs"
  done
  for tab in $tabs; do
    page "$tab" && [ "$status" = 200 ] || fail "$1 is on and the tab $tab answers $status"
  done
}

# ordinary: every process of the unit is the user link705's, in no group but
# its own, dialout and audio, and cannot get more rights.
ordinary() {
  local wanted uid pid n=0
  uid=$(id -u link705)
  wanted=$(for g in link705 dialout audio; do getent group "$g" | cut -d: -f3; done | sort -n | tr '\n' ' ')
  find "/sys/fs/cgroup$(unit ControlGroup)" -name cgroup.procs -exec cat {} + > "$tmp/pids"
  grep -qx "$(unit MainPID)" "$tmp/pids" || fail "the station is not among its unit's processes"
  while read -r pid; do
    # One that has ended since is no matter.
    cat "/proc/$pid/status" > "$tmp/status" 2>/dev/null || continue
    n=$((n + 1))
    [ "$(sed -n 's/^Uid:[[:space:]]*//p' "$tmp/status" | tr '\t' '\n' | sort -u)" = "$uid" ] ||
      fail "process $pid is not link705's: $(cat "$tmp/status")"
    [ "$({ sed -n 's/^Gid:[[:space:]]*//p' "$tmp/status"; sed -n 's/^Groups:[[:space:]]*//p' "$tmp/status"; } |
      tr '\t ' '\n\n' | grep . | sort -nu | tr '\n' ' ')" = "$wanted" ] ||
      fail "process $pid is in other groups than $wanted: $(cat "$tmp/status")"
    grep -q '^NoNewPrivs:[[:space:]]*1$' "$tmp/status" || fail "process $pid can get more rights"
  done < "$tmp/pids"
  [ "$n" -gt 0 ] || fail "no process of the unit was found"
}

# snapshot FILE: what no package may change, one thing a line: its path first.
snapshot() {
  local places
  places=$(ls -d /usr/local /etc/fstab /etc/sudoers* /etc/ssh /etc/NetworkManager 2>/dev/null)
  {
    # shellcheck disable=SC2086
    find $places -printf '%p\t%y %m %U:%G %l\n'
    # shellcheck disable=SC2086
    find $places -type f -exec sha256sum {} + | sed 's/^\([0-9a-f]*\)  \(.*\)$/\2\t\1/'
    find / -xdev -type f -perm /6000 -printf '%p\tsetuid or setgid: %m %U:%G\n'
    find /etc/systemd /run/systemd /usr/lib/systemd -lname /dev/null -printf '%p\tmasked\n'
    findmnt -rn -o TARGET,SOURCE,FSTYPE,OPTIONS | sed 's/^/mount /'
  } | sort > "$1"
}
# package_of PATH: the package that brought it. A file of /usr/lib may be known
# by its name in /lib.
package_of() { { dpkg -S "$1" || dpkg -S "${1#/usr}"; } 2>/dev/null | head -n 1 | cut -d: -f1; }

# sums: the settings, name and content.
sums() { (cd "$settings" && find . -type f -exec sha256sum {} + | sort -k 2); }

# not_there: no trace of an installation: the package, its files, its unit.
not_there() {
  case "$(dpkg-query -W -f '${db:Status-Status}' link705 2>/dev/null)" in ''|not-installed|config-files) ;; *) return 1 ;; esac
  [ ! -e "$lib" ] && [ "$(unit LoadState)" = not-found ] && [ "$(unit ActiveState)" = inactive ]
}

[ "$(dpkg-deb -f "$deb" Architecture)" = "$arch" ] && [ "$(dpkg --print-architecture)" = "$arch" ] ||
  fail "$file is for $(dpkg-deb -f "$deb" Architecture), and this system is $(dpkg --print-architecture)"
ok "the file is for this machine"

# The lists of the image may be older than what the mirror still has.
for try in 1 2 3 4 5 6; do
  apt update && break
  [ "$try" -lt 6 ] || fail "apt-get update"
  sleep 60
done

# systemd mounts this when it is first looked at, whoever looks.
ls /proc/sys/fs/binfmt_misc > /dev/null 2>&1
snapshot "$tmp/before"
apt install "$deb" || fail "install"
is_enabled enabled || fail "installed: the service is not enabled"
within 30 is_active active || fail "installed: the service is not active"
answers || fail "installed: the station does not answer"
grep -q '"name": *"link705"' "$tmp/station" && grep -q '"kind": *"deb"' "$tmp/station" &&
  grep -qF "\"$version\"" "$tmp/station" || fail "the station says: $(cat "$tmp/station")"
echo "  with $(dpkg-query -W -f '${Package} ${Version}, ' python3 python3-flask python3-waitress iproute2 alsa-utils avahi-daemon)$(unit FragmentPath)"
ok "install"

ordinary
[ "$(getent passwd link705 | cut -d: -f6,7)" = "$settings:/usr/sbin/nologin" ] || fail "the user is: $(getent passwd link705)"
[ "$(stat -c '%U:%G %a' "$settings")" = "link705:link705 700" ] || fail "$settings is $(stat -c '%U:%G %a' "$settings")"
[ -n "$(find "$settings" -type f)" ] || fail "there are no settings"
found=$(find "$settings" -mindepth 1 \( ! -user link705 -o ! -group link705 -o -type f ! -perm 600 \))
[ -z "$found" ] || fail "settings that others can read or change: $found"
ok "as an ordinary user"

[ "$(probe listens 8705)" = 127.0.0.1 ] || fail "port 8705 is open on: $(probe listens 8705)"
page / && [ "$status" = 200 ] || fail "Main answers $status"
for p in /wifi /ssh /update; do
  page "$p" && [ "$status" = 404 ] || fail "$p answers $status"
done
ok "only on this computer"

[ "$(cat "$settings/mode")" = standby ] || fail "the mode is $(cat "$settings/mode")"
for p in 40001 4532 8273 8300 8085; do
  closed "$p" || fail "something listens on port $p"
done
ok "everything off"

snapshot "$tmp/after"
diff "$tmp/before" "$tmp/after" > "$tmp/changes"
while IFS= read -r line; do
  case "$line" in
    '< '*) fail "changed or gone: ${line#< }" ;;
    '> mount '*) fail "new: ${line#> }" ;;
    '> '*) ;;
    *) continue ;;
  esac
  path=${line#> }; path=${path%%$'\t'*}
  # The folders for the owner's own modules, which python3 makes itself.
  if [[ "$path" =~ ^/usr/local/lib/python3\.[0-9]+(/dist-packages)?$ && -d "$path" ]]; then continue; fi
  by=$(package_of "$path")
  [ -n "$by" ] && [ "$by" != link705 ] || fail "new: ${line#> } (of the package: ${by:-none})"
done < "$tmp/changes"
ok "the machine is as it was"

# The programs are what the package has in its two folders for them. The deb's
# name and its control file do not say what machine they were built for.
dpkg -L link705 | grep -E "^$lib/(bin|lib/hamlib)/" > "$tmp/programs"
[ "$(wc -l < "$tmp/programs")" -eq 5 ] || fail "these are not the 5 programs: $(cat "$tmp/programs")"
while read -r p; do
  for_machine=$(bash "$here/machine-of.sh" "$p") || fail "$p is not a program"
  [ "$for_machine" = "$arch" ] || fail "$p is for $for_machine, and the package is for $arch"
done < "$tmp/programs"
ok "the programs are for the package's machine"

while read -r p; do
  ldd "$p" > "$tmp/ldd" 2>&1
  if grep -q 'not found' "$tmp/ldd"; then fail "$p: $(cat "$tmp/ldd")"; fi
  # --help opens nothing, in each of them.
  timeout 30 setpriv --reuid=link705 --regid=link705 --init-groups "$p" --help < /dev/null > "$tmp/said" 2>&1
  code=$?
  [ "$code" -eq 0 ] && ! grep -q 'GLIBC_' "$tmp/said" || fail "$p --help: exit $code: $(cat "$tmp/said")"
done < "$tmp/programs"
ok "the programs run"

[ -z "$(dpkg --verify link705 2>&1)" ] || fail "dpkg --verify: $(dpkg --verify link705 2>&1)"
ok "dpkg --verify link705"

# switched_on MODE NAME: MODE is on, without a radio, and the pages say so.
switched_on() {
  is_active active || fail "$1: the service is $(systemctl is-active link705.service)"
  [ "$(cat "$settings/mode")" = "$1" ] || fail "$1: the mode is $(cat "$settings/mode")"
  within 30 says / "$2 is On" || fail "$1: Main does not say $2 is On"
  within 30 says "/$1" "no radio set" || fail "$1: its tab does not say that no radio is set"
  tabs_answer "$1"
  ordinary
}
turn_on tci || fail "TCI: the form answers $(cat "$tmp/page")"
switched_on tci TCI
systemctl restart link705.service && answers || fail "TCI: restarted, the station does not answer"
switched_on tci TCI
turn_off && [ "$(cat "$settings/mode")" = standby ] || fail "TCI was not switched off"
ok "TCI on without a radio"

turn_on varanny || fail "Varanny: the form answers $(cat "$tmp/page")"
switched_on varanny Varanny
turn_off && [ "$(cat "$settings/mode")" = standby ] || fail "Varanny was not switched off"
ok "Varanny on without a radio"

systemctl disable --now link705.service 2>/dev/null || fail "disable --now"
apt install --reinstall "$deb" || fail "install over it, disabled"
is_enabled disabled || fail "disabled, it is $(systemctl is-enabled link705.service) after an installation"
is_active inactive || fail "disabled, it is $(systemctl is-active link705.service) after an installation"
systemctl enable --now link705.service 2>/dev/null && answers || fail "enabled again, it does not answer"
ok "disabled stays disabled"

systemctl stop link705.service || fail "stop"
python3 -m http.server 8705 --bind 127.0.0.1 --directory "$tmp" > /dev/null 2>&1 &
other=$!
listening() { [ -n "$(probe listens 8705)" ]; }
within 30 listening || fail "setup: the other program does not listen"
systemctl start link705.service
within 60 is_active failed || fail "the port is taken: the service is $(systemctl is-active link705.service)"
[ "$(unit ExecMainStatus)" = 3 ] && [ "$(unit NRestarts)" = 0 ] ||
  fail "the port is taken: exit $(unit ExecMainStatus), $(unit NRestarts) restarts"
kill "$other"; wait "$other" 2>/dev/null; other=""
systemctl start link705.service && answers || fail "the port is free again: the station does not answer"
ok "port taken"

# With TCI on and a setting changed by hand, both of which stay.
turn_on tci || fail "TCI before the removal"
echo "# changed by the owner" >> "$settings/varanny.env"
sums > "$tmp/settings"
mkdir "$lib/lib/station/link705station/__pycache__" && : > "$lib/lib/station/link705station/__pycache__/x.pyc"
[ -d "$runs" ] || fail "TCI on: there is no $runs"
apt remove link705 || fail "remove"
[ ! -e "$runs" ] || fail "removed: $runs is left"
not_there || fail "removed: $(dpkg-query -W -f '${Status}' link705), the unit is $(unit LoadState), $(ls -d "$lib" 2>&1)"
found=$(find /proc -maxdepth 1 -name '[0-9]*' -user link705)
[ -z "$found" ] || fail "removed: processes of link705: $found"
closed 8705 || fail "removed: port 8705 is still open"
sums | diff "$tmp/settings" - >&2 || fail "removed: the settings differ"
user_there || fail "removed: the user is gone"
ok "remove"

bash "$here/no-serial.sh" || exit 1
apt install "$deb" && answers || fail "installed again: the station does not answer"
is_enabled enabled || fail "installed again: not enabled"
sums | diff "$tmp/settings" - >&2 || fail "installed again: the settings differ"
within 30 says / "TCI is On" || fail "installed again: TCI is not on"
ok "install again"

# purged: nothing with its name is left. The logs are the system's.
purged() {
  local found
  not_there || fail "purged: the package or its unit is still there"
  found=$(find / -xdev \( -path /test -o -path /deb -o -path /var/log \) -prune -o -name '*link705*' -print)
  [ -z "$found" ] || fail "purged: left behind: $found"
  # find / does not go into /run.
  [ ! -e "$runs" ] || fail "purged: $runs is left"
  found=$(find /run -path /run/log -prune -o -name '*link705*' -print)
  [ -z "$found" ] || fail "purged: left behind: $found"
  if user_there || getent group link705 > /dev/null; then fail "purged: the user or the group is left"; fi
  found=$(grep -rl link705 /etc | grep -vxE '/etc/(passwd|group|shadow|gshadow)-')
  [ -z "$found" ] || fail "purged: still named in: $found"
  found=$(grep -rl link705 /var/lib/systemd)
  [ -z "$found" ] || fail "purged: still on record in: $found"
}
[ -d "$runs" ] || fail "installed again: there is no $runs"
apt purge link705 || fail "purge"
purged
ok "purge"

# refused SENTENCE: apt does not install it, and says why.
refused() {
  if apt-get install -y "$deb" > "$tmp/apt.pty" 2>&1; then fail "it was installed"; fi
  # apt runs dpkg on a terminal of its own, whose lines end so.
  tr -d '\r' < "$tmp/apt.pty" > "$tmp/apt.log"
  grep -qxF "link705: $1 Nothing was installed." "$tmp/apt.log" || fail "refused, but it says: $(cat "$tmp/apt.log")"
  not_there || fail "refused, but something was installed"
}
mkdir -p "${marker%/*}" && echo 1.4 > "$marker"
refused "this computer is a Link705 card or was set up by install.sh, and has all of this already."
if user_there; then fail "a card's marker: the user was made"; fi
rm -r "${marker%/*}"
ok "a card's marker"

person() { getent passwd link705; id link705; ls -lanR --time-style=full-iso /home/link705; }
useradd -m link705 || fail "setup: the other user"
person > "$tmp/person"
refused "this computer already has a user named link705 that is not this package's."
person | diff "$tmp/person" - >&2 || fail "the other user was changed"
userdel -r link705 2>/dev/null
# Backups that only a person's account makes, not the package's user.
rm -f /etc/subuid- /etc/subgid-
ok "another user link705"

apt install "$deb" && answers || fail "after the refusals: the station does not answer"
mkdir -p "${marker%/*}" && echo 1.4 > "$marker"
apt purge link705 || fail "purge beside a card's marker"
not_there && [ ! -e "$settings" ] && [ ! -e "$runs" ] || fail "purged beside a card's marker: something is left"
user_there || fail "purged beside a card's marker: the user is gone"
rm -r "${marker%/*}"
userdel link705
purged
ok "purge beside a card's marker"
