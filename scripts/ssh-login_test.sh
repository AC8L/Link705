#!/usr/bin/env bash
# Tests for deploy/helpers/ssh-login.sh: the SSH login of a card made from the
# image. generate makes a password, switches SSH on and prints the password
# once, and is refused once the login has a password of its own (the card's
# pages ask nobody who they are); on and off switch SSH and keep the
# password; reset, for the factory reset and the image's first boot, leaves
# the login as a fresh flash does (SSH off, no password, the skeleton home, no
# keys of root's, no sudo rule added by hand, new host keys), so that generate
# can be run once more. The password is never on a command line, in a
# program's environment or in a message. Every program that would change the
# system is a fake; the made-up card is $tmp/root.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/ssh-login.sh"
tmp="$(mktemp -d)" || exit 1
trap 'chmod -R u+w "${tmp:?}"; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"
etc="$root/etc/link705"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
# Every fake logs its name and arguments to $tmp/calls.
fake() { printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
# flock fails (the lock is held) when $tmp/lock-held exists.
fake flock '[ -e '"$tmp"'/lock-held ] && exit 1; exit 0'
fake findmnt "cat $tmp/opts"
fake mount 'case "$*" in *remount,rw*) echo rw > '"$tmp"'/opts ;; *remount,ro*) echo ro > '"$tmp"'/opts ;; esac'
fake sync
# The logins' password entries are the lines of $root/etc/shadow. chpasswd keeps
# what it was given on standard input and its environment, says whether the
# card was open, and gives the login a made-up hash; it fails when
# $tmp/chpasswd-fails exists.
fake chpasswd 'cat > '"$tmp"'/chpasswd-in; env > '"$tmp"'/chpasswd-env
echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls
[ -e '"$tmp"'/chpasswd-fails ] && exit 1
u=$(sed "s/:.*//" '"$tmp"'/chpasswd-in)
sed "s|^$u:[^:]*:|$u:MADE-UP-HASH:|" '"$root"'/etc/shadow > '"$root"'/etc/shadow.new && mv '"$root"'/etc/shadow.new '"$root"'/etc/shadow
exit 0'
# passwd -l puts ! before the login's hash; it fails when $tmp/lock-fails exists.
fake passwd 'echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls; [ -e '"$tmp"'/lock-fails ] && exit 1
sed -e "s|^$2::|$2:!:|" -e "s|^$2:\([^!:][^:]*\):|$2:!\1:|" '"$root"'/etc/shadow > '"$root"'/etc/shadow.new && mv '"$root"'/etc/shadow.new '"$root"'/etc/shadow
exit 0'
# getent: "passwd <login>" and "shadow <login>" answer that login's line of
# $root/etc/passwd and $root/etc/shadow, and fail without one. pi and op_2-x
# are a person's logins, root, sshd and nobody are not.
fake getent 'case "$1" in
  passwd) grep "^$2:" '"$root"'/etc/passwd || exit 2 ;;
  shadow) grep "^$2:" '"$root"'/etc/shadow || exit 2 ;;
  *) exit 2 ;;
esac'
# usermod -p <field> <login>: as shadow-utils does it, the file as it was
# kept in shadow- (written in place, so its inode stays), then the login's
# field set; it fails, changing nothing, when $tmp/usermod-fails exists.
fake usermod '[ -e '"$tmp"'/usermod-fails ] && exit 1
[ "$1" = -p ] || exit 2
cat '"$root"'/etc/shadow > '"$root"'/etc/shadow-
sed "s|^$3:[^:]*:|$3:$2:|" '"$root"'/etc/shadow > '"$root"'/etc/shadow.new && mv '"$root"'/etc/shadow.new '"$root"'/etc/shadow
exit 0'
# loginctl only notes its call: reset must never call it (terminate-user
# would end the whole session, a sudo factory-reset started from it too).
fake loginctl
# The login's processes run while $tmp/procs exists: pkill -KILL ends them
# unless $tmp/procs-survive exists (exit 1 when none was running); pgrep says
# whether they run.
fake pkill '[ -e '"$tmp"'/procs ] || exit 1; [ -e '"$tmp"'/procs-survive ] || rm -f '"$tmp"'/procs; exit 0'
fake pgrep '[ -e '"$tmp"'/procs ]'
fake sleep
# stat -c %u <path>: the owner of the login's home is $tmp/home-owner's
# number (1000, pi's, without it): files in $tmp all belong to whoever runs
# the tests.
fake stat 'cat '"$tmp"'/home-owner 2>/dev/null || echo 1000'
fake chown
# find and cp are the real ones, noted. find -delete removes nothing when
# $tmp/find-keeps exists (an entry that cannot be removed: immutable, held).
real_find=$(command -v find); real_cp=$(command -v cp)
fake find 'case " $* " in *" -delete "*) [ -e '"$tmp"'/find-keeps ] && exit 1 ;; esac; exec '"$real_find"' "$@"'
fake cp 'exec '"$real_cp"' "$@"'
# rm is the real one, but for --one-file-system, which the Mac's has not. A
# host key it is given is first copied to $tmp/removed, to show what was on
# the card at its removal.
fake rm 'for a; do shift; [ "$a" = --one-file-system ] || set -- "$@" "$a"
case "$a" in '"$root"'/etc/ssh/ssh_host_*) [ -f "$a" ] && mkdir -p '"$tmp"'/removed && cp "$a" '"$tmp"'/removed/ ;; esac; done
exec /bin/rm "$@"'
# ssh-keygen -A -f <root>: a new key of each kind that is missing, with its
# .pub, unless $tmp/keygen-makes-nothing exists.
fake ssh-keygen '[ -e '"$tmp"'/keygen-makes-nothing ] && exit 0
for t in rsa ecdsa ed25519; do
  k='"$root"'/etc/ssh/ssh_host_${t}_key
  [ -e "$k" ] || { printf "NEW-%s-KEY\n" $t > "$k"; printf "NEW-%s-PUB\n" $t > "$k.pub"; }
done
exit 0'
# systemctl: SSH runs while $tmp/ssh holds "active". start makes it so unless
# $tmp/start-fails exists; stop ends it unless $tmp/stop-fails exists; enable
# and disable say whether the card was open, and fail when $tmp/enable-fails
# or $tmp/disable-fails exists.
fake systemctl 'case "$1" in
  enable) echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls; [ -e '"$tmp"'/enable-fails ] && exit 1 ;;
  disable) echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls; [ -e '"$tmp"'/disable-fails ] && exit 1 ;;
  start) [ -e '"$tmp"'/start-fails ] || echo active > '"$tmp"'/ssh ;;
  stop) [ -e '"$tmp"'/stop-fails ] || { [ "$2" = ssh.service ] && echo inactive > '"$tmp"'/ssh; } ;;
  is-active) [ "$3" = ssh.service ] && [ "$(cat '"$tmp"'/ssh 2>/dev/null)" = active ] && exit 0; exit 3 ;;
esac
exit 0'
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"

# A made-up hash, never a real one: the public password's of an older image.
public='$y$j9T$public$hash'
# reset: a card as the image ships it: SSH off, the logins' passwords locked,
# pi's home the skeleton, root's home empty, host keys made at the first boot,
# the sudo rules the image shipped and its record of them.
reset() {
  chmod -R u+w "${root:?}" 2>/dev/null
  rm -rf "${tmp:?}/run" "${root:?}" "${tmp:?}/chpasswd-in" "${tmp:?}/chpasswd-env" "${tmp:?}/chpasswd-fails" \
    "${tmp:?}/lock-fails" "${tmp:?}/start-fails" "${tmp:?}/stop-fails" "${tmp:?}/enable-fails" \
    "${tmp:?}/disable-fails" "${tmp:?}/ssh" "${tmp:?}/lock-held" "${tmp:?}/usermod-fails" \
    "${tmp:?}/procs" "${tmp:?}/procs-survive" "${tmp:?}/home-owner" "${tmp:?}/keygen-makes-nothing" "${tmp:?}/outside" \
    "${tmp:?}/removed" "${tmp:?}/find-keeps"
  mkdir -p "$etc" "$root/etc/skel" "$root/home/pi" "$root/root" "$root/etc/ssh" "$root/etc/sudoers.d" "$tmp/outside"
  : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"; echo inactive > "$tmp/ssh"
  printf 'root:*:19000:0:99999:7:::\npi:!:19000:0:99999:7:::\nop_2-x:!:19000:0:99999:7:::\n' > "$root/etc/shadow"
  cp "$root/etc/shadow" "$root/etc/shadow-"
  printf '%s\n' 'root:x:0:0:root:/root:/bin/bash' 'pi:x:1000:1000:,,,:/home/pi:/bin/bash' \
    'op_2-x:x:1001:1001::/home/op:/bin/bash' 'sshd:x:101:65534::/run/sshd:/usr/sbin/nologin' \
    'nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin' > "$root/etc/passwd"
  echo 'skel bashrc' > "$root/etc/skel/.bashrc"; echo 'skel profile' > "$root/etc/skel/.profile"
  cp -R "$root/etc/skel/." "$root/home/pi"
  chmod 755 "$root/etc/skel"; chmod 700 "$root/home/pi"
  for t in rsa ed25519; do
    printf 'FIRST-BOOT-%s-KEY\n' $t > "$root/etc/ssh/ssh_host_${t}_key"; printf 'FIRST-BOOT-%s-PUB\n' $t > "$root/etc/ssh/ssh_host_${t}_key.pub"
  done
  echo 'Port 22' > "$root/etc/ssh/sshd_config"
  echo readme > "$root/etc/sudoers.d/README"; echo 'web rule' > "$root/etc/sudoers.d/link705-web"
  printf 'README\nlink705-web\n' > "$etc/sudoers-shipped"
  : > "$tmp/calls"
}
image_card() { printf 'user=%s\n' "${1:-pi}" > "$etc/ssh-login"; }
# older_card: a card from an image that shipped with SSH on and a public password.
older_card() {
  printf 'user=pi\nhash=%s\n' "$public" > "$etc/default-login"
  printf 'root:*:19000:0:99999:7:::\npi:%s:19000:0:99999:7:::\n' "$public" > "$root/etc/shadow"
  echo active > "$tmp/ssh"
}
field() { grep "^$1:" "$root/etc/shadow" | cut -d: -f2; }
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
form='[A-HJ-NP-Za-km-z2-9]{4}(-[A-HJ-NP-Za-km-z2-9]{4}){3}'
# refused <what>: exit 2 (in $rc), a message, nothing printed, nothing changed.
refused() {
  [ "$rc" -eq 2 ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ -s "$tmp/err" ] || fail "$1: no message"
  [ ! -s "$tmp/out" ] || fail "$1: something was printed: $(cat "$tmp/out")"
  grep -q -E '^(chpasswd|passwd|systemctl|mount|usermod|loginctl|pkill|chown|ssh-keygen|rm)' "$tmp/calls" && fail "$1: calls: $(calls)"
  return 0
}
closed() { [ "$(cat "$tmp/opts")" = ro ] || fail "$1: the card was left $(cat "$tmp/opts")"; }

# --- generate ---
reset; image_card
run generate || fail "generate: exit $?: $(cat "$tmp/err")"
pass=$(cat "$tmp/out")
[ "$(wc -l < "$tmp/out" | tr -d ' ')" = 1 ] || fail "generate: not one line: $(cat "$tmp/out")"
printf '%s\n' "$pass" | grep -q -x -E "$form" || fail "generate: the password is not four groups of four: $pass"
[ "$(cat "$tmp/chpasswd-in")" = "pi:$pass" ] || fail "generate: chpasswd was given: $(cat "$tmp/chpasswd-in")"
grep -q -F "$pass" "$tmp/calls" && fail "generate: the password is on a command line: $(calls)"
grep -q -F "$pass" "$tmp/chpasswd-env" && fail "generate: the password is in a program's environment"
grep -q -F "$pass" "$tmp/err" && fail "generate: the password is in a message"
calls | grep -q -F 'chpasswd |  card was rw|systemctl enable ssh.service|  card was rw|systemctl start ssh.service|systemctl is-active --quiet ssh.service|' ||
  fail "generate: not password, enable, start, check, with the card open: $(calls)"
[ "$(cat "$tmp/ssh")" = active ] || fail "generate: SSH is not running"
[ "$(grep -n -E '^(flock|chpasswd)' "$tmp/calls" | head -1 | cut -d: -f2 | cut -d' ' -f1)" = flock ] || fail "generate: its own lock is not taken before the password is set: $(calls)"
closed generate
ok "generate: a password of four groups to chpasswd on standard input, SSH enabled and started with the card open, the password printed once and nowhere else, card closed"

# --- generate is done once ---
# Still the card of the test above: its login has a password now.
: > "$tmp/calls"; cp "$root/etc/shadow" "$tmp/shadow.before"
run generate; rc=$?; refused "generate a second time"
grep -q 'generated only once' "$tmp/err" && grep -q 'factory reset' "$tmp/err" || fail "generate a second time: message: $(cat "$tmp/err")"
cmp -s "$root/etc/shadow" "$tmp/shadow.before" || fail "generate a second time: the password changed"
# Not after SSH was switched off either: off keeps the password.
run off || fail "off after generate: exit $?: $(cat "$tmp/err")"
: > "$tmp/calls"
run generate; rc=$?; refused "generate after off"
cmp -s "$root/etc/shadow" "$tmp/shadow.before" || fail "generate after off: the password changed"
# Nor with a password set by hand on a card of an older image.
reset; older_card; printf 'root:*:1::::::\npi:SET-BY-HAND:19000:0:99999:7:::\n' > "$root/etc/shadow"
run generate; rc=$?; refused "generate over a password set by hand"
ok "generate with a password already there (generated before, also after 'off', or set by hand): refused, said with the way out (a factory reset), nothing changed"

# After the factory reset's word it is possible once more.
reset; image_card
run generate || fail "reset: generate: exit $?"; one=$(cat "$tmp/out")
run reset || fail "reset: exit $?: $(cat "$tmp/err")"
[ "$(field pi)" = '!' ] || fail "reset: the password field is not exactly !: $(field pi)"
[ "$(cat "$tmp/ssh")" = inactive ] || fail "reset: SSH is still running"
run generate || fail "reset: generate again: exit $?: $(cat "$tmp/err")"; two=$(cat "$tmp/out")
[ -n "$two" ] && [ "$one" != "$two" ] || fail "reset: the same password again: $one"
[ "$(cat "$tmp/chpasswd-in")" = "pi:$two" ] || fail "reset: the login does not have the new password"
run generate; rc=$?
[ "$rc" -eq 2 ] || fail "reset: a third generate was not refused: exit $rc"
ok "after 'reset' (the factory reset) the field is exactly ! and generate works once more, with another password, and is then refused again"

# --- a card of an older image: the public password is replaced, once ---
reset; older_card
run generate || fail "older image: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/chpasswd-in")" = "pi:$(cat "$tmp/out")" ] || fail "older image: chpasswd was given: $(cat "$tmp/chpasswd-in")"
[ "$(field pi)" != "$public" ] || fail "older image: the public password is still there"
grep -q -F "$public" "$tmp/calls" "$tmp/err" "$tmp/out" && fail "older image: the hash was printed or put on a command line"
run generate; rc=$?
[ "$rc" -eq 2 ] || fail "older image: a second generate was not refused: exit $rc"
# The noted hash counts only for the login it was noted for.
reset; image_card op_2-x; printf 'user=pi\nhash=%s\n' "$public" > "$etc/default-login"
printf 'op_2-x:%s:19000::::::\n' "$public" > "$root/etc/shadow"
run generate; rc=$?; refused "another login with the noted hash"
reset; image_card op_2-x; printf 'user=pi\nhash=x\n' > "$etc/default-login"
run generate || fail "both markers: exit $?: $(cat "$tmp/err")"
grep -q '^op_2-x:' "$tmp/chpasswd-in" || fail "both markers: ssh-login does not win: $(cat "$tmp/chpasswd-in")"
ok "a card from an older image (default-login): its public password is replaced, once; the hash is never printed; with both markers ssh-login names the login"

# --- generate that fails ---
reset; image_card; : > "$tmp/chpasswd-fails"
run generate; rc=$?
[ "$rc" -eq 1 ] || fail "chpasswd fails: exit $rc"
[ ! -s "$tmp/out" ] || fail "chpasswd fails: a password was printed"
grep -q '^systemctl' "$tmp/calls" && fail "chpasswd fails: SSH was touched: $(calls)"
closed "chpasswd fails"
for what in enable start; do
  reset; image_card; : > "$tmp/$what-fails"
  run generate; rc=$?
  [ "$rc" -eq 1 ] || fail "$what fails: exit $rc"
  [ ! -s "$tmp/out" ] || fail "$what fails: a password was printed"
  grep -q 'no password was generated: press Generate again' "$tmp/err" || fail "$what fails: message: $(cat "$tmp/err")"
  # The password nobody was shown is taken back, so that generate is not refused from now on.
  case "$(field pi)" in '!'*) ;; *) fail "$what fails: the password was not taken back: $(field pi)" ;; esac
  closed "$what fails"
  rm -f "${tmp:?}/$what-fails"
  run generate || fail "$what fails: generate afterwards: exit $?: $(cat "$tmp/err")"
done
reset; image_card; : > "$tmp/start-fails"; : > "$tmp/lock-fails"
run generate; rc=$?
[ "$rc" -eq 1 ] || fail "start and lock fail: exit $rc"
[ ! -s "$tmp/out" ] || fail "start and lock fail: a password was printed"
grep -q 'could not be taken back: do a factory reset' "$tmp/err" || fail "start and lock fail: message: $(cat "$tmp/err")"
closed "start and lock fail"
reset; image_card; : > "$root/etc/shadow"
run generate; rc=$?
[ "$rc" -eq 1 ] || fail "no password entry: exit $rc"
grep -q -E '^(chpasswd|passwd|systemctl|mount)' "$tmp/calls" && fail "no password entry: calls: $(calls)"
reset; image_card; : > "$tmp/lock-held"
run generate; rc=$?
[ "$rc" -eq 1 ] || fail "lock held: exit $rc"
grep -q 'another action is in progress' "$tmp/err" || fail "lock held: message: $(cat "$tmp/err")"
grep -q -E '^(chpasswd|passwd|systemctl|mount)' "$tmp/calls" && fail "lock held: calls: $(calls)"
ok "a password that cannot be set, SSH that cannot be enabled or does not start (the password taken back, generate possible again), an entry that cannot be read, another ssh-login running: exit 1, said so, no password printed, card closed"

# --- off and on ---
reset; image_card
run generate || fail "off: generate: exit $?"
: > "$tmp/calls"; cp "$root/etc/shadow" "$tmp/shadow.before"
run off || fail "off: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "off: something was printed: $(cat "$tmp/out")"
calls | grep -q -F 'systemctl disable ssh.service ssh.socket|  card was rw|systemctl stop ssh.socket|systemctl stop ssh.service|' || fail "off: not disabled then stopped, with the card open: $(calls)"
grep -q -E '^(chpasswd|passwd)' "$tmp/calls" && fail "off: the password was touched: $(calls)"
cmp -s "$root/etc/shadow" "$tmp/shadow.before" || fail "off: the password changed"
[ "$(cat "$tmp/ssh")" = inactive ] || fail "off: SSH is still running"
closed off
: > "$tmp/calls"
run on || fail "on: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "on: something was printed: $(cat "$tmp/out")"
calls | grep -q -F 'systemctl enable ssh.service|  card was rw|systemctl start ssh.service|systemctl is-active --quiet ssh.service|' || fail "on: not enabled then started, with the card open: $(calls)"
grep -q -E '^(chpasswd|passwd)' "$tmp/calls" && fail "on: the password was touched: $(calls)"
cmp -s "$root/etc/shadow" "$tmp/shadow.before" || fail "on: the password changed"
[ "$(cat "$tmp/ssh")" = active ] || fail "on: SSH is not running"
closed on
ok "off: SSH disabled and stopped; on: enabled and started; both with the card open, the password kept as it is, nothing printed, card closed"

reset; image_card
run on; rc=$?; refused "on without a password"
grep -q 'generate one first' "$tmp/err" || fail "on without a password: message: $(cat "$tmp/err")"
[ "$(cat "$tmp/ssh")" = inactive ] || fail "on without a password: SSH runs"
ok "on while no password was generated: refused, SSH stays off"

reset; image_card; run generate; : > "$tmp/stop-fails"
run off; rc=$?
[ "$rc" -eq 1 ] || fail "off, still running: exit $rc"
grep -q 'still running' "$tmp/err" || fail "off, still running: message: $(cat "$tmp/err")"
closed "off, still running"
reset; image_card; run generate; run off; : > "$tmp/start-fails"
run on; rc=$?
[ "$rc" -eq 1 ] || fail "on, does not start: exit $rc"
grep -q 'SSH did not start' "$tmp/err" || fail "on, does not start: message: $(cat "$tmp/err")"
closed "on, does not start"
ok "off where SSH keeps running, on where it does not start: exit 1, said so, card closed"

# --- reset (the factory reset's word) ---
# used_login: what a holder of the card leaves behind after generate: keys
# and history in pi's home, a file, a directory, a link to a file outside the
# home; root's keys and history; a sudo rule added by hand and one named like
# the card's own.
used_login() {
  mkdir -p "$root/home/pi/.ssh" "$root/home/pi/projects/sub" "$root/root/.ssh"
  echo 'ssh-ed25519 AAAA-FORMER-HOLDER' > "$root/home/pi/.ssh/authorized_keys"
  echo 'sudo cat /etc/shadow' > "$root/home/pi/.bash_history"
  echo notes > "$root/home/pi/notes.txt"; echo code > "$root/home/pi/projects/sub/main.c"
  echo 'outside the home' > "$tmp/outside/target"; ln -s "$tmp/outside/target" "$root/home/pi/link-out"
  ln -s "$tmp/outside" "$root/home/pi/dir-link-out"
  echo 'changed by hand' > "$root/home/pi/.bashrc"
  echo 'ssh-ed25519 AAAA-ROOT' > "$root/root/.ssh/authorized_keys"; echo 'history' > "$root/root/.bash_history"
  echo 'root keep' > "$root/root/.profile"
  echo 'pi ALL=(ALL) NOPASSWD: ALL' > "$root/etc/sudoers.d/010_pi-nopasswd"
  echo 'later rule' > "$root/etc/sudoers.d/link705-later"
}
# skeleton_home <what>: pi's home holds exactly the skeleton's files, as they are.
skeleton_home() {
  [ "$(ls -ld "$root/home/pi" | cut -c1-10)" = drwx------ ] || fail "$1: the home's mode changed: $(ls -ld "$root/home/pi" | cut -c1-10)"
  [ "$(cd "$root/home/pi" && ls -A | tr '\n' ' ')" = ".bashrc .profile " ] || fail "$1: the home is not the skeleton: $(cd "$root/home/pi" && ls -A | tr '\n' ' ')"
  cmp -s "$root/home/pi/.bashrc" "$root/etc/skel/.bashrc" && cmp -s "$root/home/pi/.profile" "$root/etc/skel/.profile" || fail "$1: the skeleton's files are not as in /etc/skel"
}
inode() { ls -i "$1" | awk '{print $1}'; }

reset; image_card; run generate; used_login
ino=$(inode "$root/etc/shadow-")
: > "$tmp/calls"
run reset || fail "reset: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "reset: said on standard error: $(cat "$tmp/err")"
calls | grep -q -F 'systemctl disable ssh.service ssh.socket|  card was rw|systemctl stop ssh.socket|systemctl stop ssh.service|' || fail "reset: not disabled then stopped, with the card open: $(calls)"
order=$(grep -E '^(systemctl disable|loginctl|pkill|usermod|chown|ssh-keygen)' "$tmp/calls" | sed 's/^\(chown -h 1000:1000\) .*/\1/' | uniq | tr '\n' '|')
[ "$order" = "systemctl disable ssh.service ssh.socket|pkill -KILL -u 1000|usermod -p ! pi|chown -h 1000:1000|ssh-keygen -A -f $root|" ] ||
  fail "reset: not SSH off, processes ended, password, home owned by pi, host keys, in that order: $order"
grep -q -E '^(chpasswd|passwd)' "$tmp/calls" && fail "reset: chpasswd or passwd was called: $(calls)"
closed reset
[ "$(field pi)" = '!' ] || fail "reset: the field is not exactly !: $(field pi)"
grep -q MADE-UP-HASH "$root/etc/shadow-" && fail "reset: shadow- still holds the hash"
cmp -s "$root/etc/shadow-" "$root/etc/shadow" || fail "reset: shadow- is not a copy of shadow"
[ "$(inode "$root/etc/shadow-")" = "$ino" ] || fail "reset: shadow- was replaced, not written in place"
ok "reset: the field is exactly ! (usermod -p '!'), shadow- no longer holds the hash, equals shadow and is the same file (inode); SSH off first, then the processes, the password, the home, the host keys; the card open and closed"

skeleton_home reset
# cp -n: GNU cp then opens a free destination exclusively and leaves a taken
# one alone, so a link put there after the check is not written through.
[ "$(grep -c "^cp .* $root/home/pi/" "$tmp/calls")" -ge 2 ] || fail "reset: the skeleton was not copied by cp: $(calls)"
grep "^cp .* $root/home/pi/" "$tmp/calls" | grep -v -E '^cp( -[A-Za-z]+)* -n( -[A-Za-z]+)* -- ' && fail "reset: a cp into the home without -n: $(grep '^cp' "$tmp/calls")"
grep '^chown' "$tmp/calls" | grep -v -E "^chown -h 1000:1000 ($root/home/pi/[^ ]+ ?)+\$" && fail "reset: a chown other than -h on entries of the home: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown .*$root/home/pi/\.bashrc( |\$)" "$tmp/calls" && grep -q -E "^chown .*$root/home/pi/\.profile( |\$)" "$tmp/calls" || fail "reset: the skeleton's files were not given to pi: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown .* $root/home/pi( |\$)" "$tmp/calls" && fail "reset: the home itself was chowned"
[ "$(cat "$tmp/outside/target")" = 'outside the home' ] || fail "reset: the link's target changed"
[ -d "$tmp/outside" ] && [ -f "$tmp/outside/target" ] || fail "reset: the directory a link pointed to was emptied"
grep -q -x "ssh-login: the home of pi is as the image ships it (/etc/skel)" "$tmp/out" || fail "reset: no line for the home: $(cat "$tmp/out")"
ok "reset: pi's home is the skeleton again: authorized_keys, history, a file, a directory and links gone (no link followed: the files they pointed to are untouched), /etc/skel's files copied in and given to pi"

[ ! -e "$root/root/.ssh" ] && [ ! -e "$root/root/.bash_history" ] || fail "reset: root's .ssh or history is left"
[ "$(cat "$root/root/.profile")" = 'root keep' ] || fail "reset: another file of root's was touched"
ok "reset: root's .ssh (with all in it) and .bash_history removed, root's other files kept"

[ "$(cd "$root/etc/sudoers.d" && ls -A | tr '\n' ' ')" = "README link705-later link705-web " ] || fail "reset: sudoers.d holds $(ls -A "$root/etc/sudoers.d" | tr '\n' ' ')"
grep -q -x "ssh-login: 1 sudo rule file added by hand removed" "$tmp/out" || fail "reset: the count of sudo rules: $(cat "$tmp/out")"
grep -q 'NOPASSWD' "$tmp/out" "$tmp/err" && fail "reset: a rule's content was said"
ok "reset: of /etc/sudoers.d only the file neither in the image's record nor named link705-* is removed, and their number said, never their content"

grep -r -l -F 'FIRST-BOOT-' "$root" >/dev/null && fail "reset: an old host key's bytes are still in a file: $(grep -r -l -F 'FIRST-BOOT-' "$root")"
[ -f "$tmp/removed/ssh_host_ed25519_key" ] && [ -f "$tmp/removed/ssh_host_rsa_key" ] || fail "reset: the old keys were not removed by rm"
for k in ssh_host_ed25519_key ssh_host_rsa_key; do
  [ -s "$tmp/removed/$k" ] && [ "$(tr -d '\000' < "$tmp/removed/$k" | wc -c | tr -d ' ')" = 0 ] || fail "reset: $k was not overwritten before it was removed"
done
[ "$(grep -c '^ssh-keygen' "$tmp/calls")" = 1 ] || fail "reset: ssh-keygen not called once: $(calls)"
[ -f "$root/etc/ssh/ssh_host_ed25519_key" ] && grep -q NEW "$root/etc/ssh/ssh_host_ed25519_key" || fail "reset: no new host key"
[ "$(cat "$root/etc/ssh/sshd_config")" = 'Port 22' ] || fail "reset: sshd_config changed"
grep -q -x "ssh-login: the card has new SSH host keys" "$tmp/out" || fail "reset: no line for the host keys: $(cat "$tmp/out")"
ok "reset: the old host keys overwritten (zeros at their removal) and removed with their .pub (their bytes in no file under the root), ssh-keygen -A called once, new keys there; sshd_config kept"

run generate || fail "reset: generate right after: exit $?: $(cat "$tmp/err")"
ok "reset: generate straight after is accepted (the field ! counts as no password)"

# The login's processes: none, no session, or one that survives the KILL.
reset; image_card; : > "$tmp/procs"
run reset || fail "processes: exit $?: $(cat "$tmp/err")"
[ ! -e "$tmp/procs" ] || fail "processes: not ended"
grep -q '^loginctl' "$tmp/calls" && fail "processes: loginctl was called: $(calls)"
reset; image_card; used_login; : > "$tmp/procs"; : > "$tmp/procs-survive"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "a process survives: exit $rc"
grep -q 'a process of pi still runs after it was killed' "$tmp/err" || fail "a process survives: not said: $(cat "$tmp/err")"
[ "$(grep -c '^pgrep' "$tmp/calls")" -le 7 ] || fail "a process survives: waited more than five seconds: $(grep -c '^pgrep' "$tmp/calls") looks"
# A process of the login that lives on could put a link in the home between
# the check that a name is free and the copy: nothing is copied in and
# nothing given to the login; the home is left empty.
[ -d "$root/home/pi" ] && [ -z "$(ls -A "$root/home/pi")" ] || fail "a process survives: the home is not empty: $(ls -A "$root/home/pi" | tr '\n' ' ')"
grep -q -E "^(cp .*$root/home/pi|chown )" "$tmp/calls" && fail "a process survives: something was copied into the home or chowned: $(calls)"
grep -q 'nothing was copied into the home of pi' "$tmp/err" || fail "a process survives: the empty home is not said: $(cat "$tmp/err")"
[ "$(field pi)" = '!' ] && [ ! -e "$root/etc/sudoers.d/010_pi-nopasswd" ] || fail "a process survives: the other parts were not done"
ok "reset: the login's processes are ended with pkill -KILL -u <uid> only (loginctl is never called: it would end a sudo started from the login's session too); one that still runs after five seconds: said, exit 1, the home emptied and left empty (no cp, no chown), the other parts done"

# A home it must not empty: a link, outside /home, deeper than /home/<name>,
# owned by someone else. Nothing in it removed, said which, exit 1.
reset; image_card; rm -rf "$root/home/pi"; mkdir -p "$tmp/outside/home"; echo keep > "$tmp/outside/home/f"
ln -s "$tmp/outside/home" "$root/home/pi"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "home a link: exit $rc"
grep -q 'the home of pi (/home/pi) is a symbolic link; nothing in it was removed' "$tmp/err" || fail "home a link: not said: $(cat "$tmp/err")"
[ "$(cat "$tmp/outside/home/f")" = keep ] && [ "$(ls -A "$tmp/outside/home")" = f ] || fail "home a link: its target was changed"
grep -q '^chown' "$tmp/calls" && fail "home a link: chown was called: $(calls)"
for h in /srv/pi /home/pi/sub /home /; do
  reset; image_card; mkdir -p "$root$h"; echo keep > "$root$h/keep-me"
  sed "s|:/home/pi:|:$h:|" "$root/etc/passwd" > "$tmp/passwd" && cat "$tmp/passwd" > "$root/etc/passwd"
  run reset; rc=$?
  [ "$rc" -eq 1 ] || fail "home $h: exit $rc"
  grep -q -F "the home of pi ($h) is not a directory directly under /home; nothing in it was removed" "$tmp/err" || fail "home $h: not said: $(cat "$tmp/err")"
  [ "$(cat "$root$h/keep-me")" = keep ] || fail "home $h: a file in it was removed"
  [ -f "$root/home/pi/.bashrc" ] || fail "home $h: /home/pi was touched"
done
reset; image_card; used_login; echo 1001 > "$tmp/home-owner"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "home of another: exit $rc"
grep -q 'the home of pi (/home/pi) is not owned by pi; nothing in it was removed' "$tmp/err" || fail "home of another: not said: $(cat "$tmp/err")"
[ -f "$root/home/pi/.ssh/authorized_keys" ] && [ -f "$root/home/pi/notes.txt" ] || fail "home of another: files were removed"
[ "$(field pi)" = '!' ] && [ ! -e "$root/etc/sudoers.d/010_pi-nopasswd" ] || fail "home of another: the other parts were not done"
# A link that survives the emptying: nothing is copied or given through it.
reset; image_card; echo 'outside the home' > "$tmp/outside/target"; rm -f "$root/home/pi/.bashrc"
ln -s "$tmp/outside/target" "$root/home/pi/.bashrc"; : > "$tmp/find-keeps"; : > "$tmp/calls"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "a survivor: exit $rc"
[ "$(cat "$tmp/outside/target")" = 'outside the home' ] || fail "a survivor: the file the link points to was written: $(cat "$tmp/outside/target")"
grep -q -E "^(cp .*$root/home/pi|chown )" "$tmp/calls" && fail "a survivor: something was copied into the home or chowned: $(calls)"
grep -q 'the home of pi could not be emptied; nothing was copied into it' "$tmp/err" || fail "a survivor: not said: $(cat "$tmp/err")"
[ ! -e "$root/etc/sudoers.d/010_pi-nopasswd" ] && [ "$(field pi)" = '!' ] || fail "a survivor: the other parts were not done"
ok "reset: an entry that survives the emptying (a link to a file outside): said, exit 1, nothing copied and nothing chowned, the file outside byte for byte as before"

ok "reset: a home that is a symbolic link, outside /home, deeper than /home/<name>, /home itself, / or owned by someone else: nothing in it removed, said which, exit 1, the other parts done"

# Without the image's record of its sudo rules: nothing removed, said, no failure.
reset; image_card; used_login; rm -f "$etc/sudoers-shipped"
run reset; rc=$?
[ "$rc" -eq 0 ] || fail "no record: exit $rc: $(cat "$tmp/err")"
[ "$(cd "$root/etc/sudoers.d" && ls -A | tr '\n' ' ')" = "010_pi-nopasswd README link705-later link705-web " ] || fail "no record: sudoers.d holds $(ls -A "$root/etc/sudoers.d" | tr '\n' ' ')"
[ "$(cat "$tmp/err")" = "ssh-login: this card's image kept no record of its sudo rules: /etc/sudoers.d was left as it is" ] || fail "no record: the line: $(cat "$tmp/err")"
# A link or a directory in sudoers.d that is not in the record: left, said, failed.
reset; image_card; ln -s "$tmp/outside/target" "$root/etc/sudoers.d/zz-link"; echo 'outside the home' > "$tmp/outside/target"
mkdir "$root/etc/sudoers.d/zz-dir"; echo 'x' > "$root/etc/sudoers.d/zz-dir/f"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "sudoers link and directory: exit $rc"
[ -L "$root/etc/sudoers.d/zz-link" ] && [ -f "$root/etc/sudoers.d/zz-dir/f" ] && [ -f "$tmp/outside/target" ] || fail "sudoers link and directory: removed"
grep -q 'zz-link is a symbolic link or not a plain file; it was left as it is' "$tmp/err" && grep -q 'zz-dir is a symbolic link or not a plain file; it was left as it is' "$tmp/err" || fail "sudoers link and directory: not said: $(cat "$tmp/err")"
ok "reset without the image's record (/etc/link705/sudoers-shipped): /etc/sudoers.d left as it is, the fixed line, exit 0; a link or a directory there not in the record: left, said, exit 1"

# shadow- a link or not a plain file: left, said, failed.
reset; image_card; rm -f "$root/etc/shadow-"; echo 'outside the home' > "$tmp/outside/target"; ln -s "$tmp/outside/target" "$root/etc/shadow-"
fake usermod '[ "$1" = -p ] || exit 2
sed "s|^$3:[^:]*:|$3:$2:|" '"$root"'/etc/shadow > '"$root"'/etc/shadow.new && mv '"$root"'/etc/shadow.new '"$root"'/etc/shadow'
chmod 0755 "$tmp/bin/usermod"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "shadow- a link: exit $rc"
grep -q -F "$root/etc/shadow- is a symbolic link or not a plain file; it was left as it is" "$tmp/err" || fail "shadow- a link: not said: $(cat "$tmp/err")"
[ "$(cat "$tmp/outside/target")" = 'outside the home' ] && [ -L "$root/etc/shadow-" ] || fail "shadow- a link: its target was written"
fake usermod '[ -e '"$tmp"'/usermod-fails ] && exit 1
[ "$1" = -p ] || exit 2
cat '"$root"'/etc/shadow > '"$root"'/etc/shadow-
sed "s|^$3:[^:]*:|$3:$2:|" '"$root"'/etc/shadow > '"$root"'/etc/shadow.new && mv '"$root"'/etc/shadow.new '"$root"'/etc/shadow
exit 0'
chmod 0755 "$tmp/bin/usermod"
ok "reset: a shadow- that is a symbolic link is left (its target untouched), said, exit 1"

# Host keys: an ssh-keygen that makes none.
reset; image_card; : > "$tmp/keygen-makes-nothing"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "no new keys: exit $rc"
grep -q 'the card has no SSH host key' "$tmp/err" || fail "no new keys: not said: $(cat "$tmp/err")"
grep -r -l -F 'FIRST-BOOT-' "$root" >/dev/null && fail "no new keys: the old keys are still there"
ok "reset: an ssh-keygen -A that makes no key: said, exit 1 (the old keys are gone all the same)"

# Every part is tried after one fails.
reset; image_card; run generate; used_login; : > "$tmp/usermod-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "usermod fails: exit $rc"
grep -q 'the password of pi could not be removed' "$tmp/err" || fail "usermod fails: not said: $(cat "$tmp/err")"
skeleton_home "usermod fails"
[ ! -e "$root/root/.ssh" ] && [ ! -e "$root/etc/sudoers.d/010_pi-nopasswd" ] || fail "usermod fails: root's or the sudo part not done"
grep -r -l -F 'FIRST-BOOT-' "$root" >/dev/null && fail "usermod fails: the host keys were not renewed"
ok "reset: a usermod that fails: said, exit 1, and the home, root's files, the sudo rules and the host keys are done all the same"

reset; image_card; run generate; : > "$tmp/stop-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, still running: exit $rc"
grep -q -x 'usermod -p ! pi' "$tmp/calls" || fail "reset, still running: the password was not removed all the same"
[ "$(field pi)" = '!' ] || fail "reset, still running: the field: $(field pi)"
closed "reset, still running"
ok "reset: where SSH keeps running: exit 1, said so, the other parts still done, card closed"

# The image's first boot runs reset too (image/link705-firstboot.sh): the card
# is still writable and held by the caller (LINK705_CARD_HELD=1), standard
# input is closed, SSH was never enabled or started, the home is the
# skeleton, the host keys were made moments before and the record was just
# written. It must do its work without opening or closing the card, say
# nothing on standard error and not fail. An empty password becomes ! too.
reset; image_card; printf 'pi::19000:0:99999:7:::\n' > "$root/etc/shadow"; echo rw,noatime > "$tmp/opts"
LINK705_CARD_HELD=1 bash "$script" reset <&- >"$tmp/out" 2>"$tmp/err" || fail "first boot: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "first boot: said on standard error: $(cat "$tmp/err")"
grep -q -E '^(mount|findmnt)' "$tmp/calls" && fail "first boot: the card was opened or closed: $(calls)"
[ "$(cat "$tmp/opts")" = rw,noatime ] || fail "first boot: the card's mount changed"
[ "$(field pi)" = '!' ] || fail "first boot: an empty password is not !: $(field pi)"
calls | grep -q -F 'systemctl disable ssh.service ssh.socket|' || fail "first boot: SSH was not disabled: $(calls)"
skeleton_home "first boot"
[ "$(cd "$root/etc/sudoers.d" && ls -A | tr '\n' ' ')" = "README link705-web " ] || fail "first boot: sudoers.d changed"
grep -q -x "ssh-login: 0 sudo rule files added by hand removed" "$tmp/out" || fail "first boot: the count: $(cat "$tmp/out")"
[ -f "$root/etc/ssh/ssh_host_ed25519_key" ] || fail "first boot: no host key"
ok "reset as the image's first boot runs it (card held by the caller, standard input closed, SSH never on, the skeleton home, keys just made, the record just written, an empty password): done without opening the card, nothing on standard error, the field !, the home still the skeleton, no sudo rule removed"

# --- cards and logins it is not for ---
for word in generate on off reset; do
  reset
  run "$word"; rc=$?; refused "no marker, $word"
  grep -q "its owner's" "$tmp/err" || fail "no marker, $word: message: $(cat "$tmp/err")"
  [ ! -s "$tmp/calls" ] || fail "no marker, $word: a program was called: $(calls)"
done
reset; used_login; listing_before=$(cd "$root" && find . | LC_ALL=C sort)
run reset; rc=$?; refused "no marker, reset of a used login"
[ "$(cd "$root" && find . | LC_ALL=C sort)" = "$listing_before" ] || fail "no marker, reset of a used login: the card changed"
ok "a card with no marker (set up with the installer): every word refused, not one program called, nothing touched"

for name in root sshd nobody ghost 'pi;id' 'Pi' '-pi' '' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; do
  reset; printf 'user=%s\n' "$name" > "$etc/ssh-login"
  run generate; rc=$?; refused "login '$name', generate"
  run reset; rc=$?; refused "login '$name', reset"
done
ok "root, a service's login, one that does not exist, or a name no login can have: refused, nothing touched"

reset; printf 'user=pi\n' > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$etc/ssh-login"
run generate; rc=$?; refused "marker a symbolic link"
reset; mkdir "$etc/ssh-login"
run generate; rc=$?; refused "marker a directory"
reset; printf 'hash=x\n' > "$etc/default-login"
run generate; rc=$?; refused "marker without user="
ok "a marker that is a symbolic link, a directory or names no user: refused"

# --- usage ---
for args in '' 'show' 'generate now' 'off pi' 'Generate' 'regenerate'; do
  reset; image_card
  # shellcheck disable=SC2086
  run $args; rc=$?; refused "ssh-login $args"
done
ok "no word, an unknown word or one too many: exit 2, nothing touched"
