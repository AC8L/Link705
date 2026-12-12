#!/usr/bin/env bash
# Tests for deploy/helpers/ssh-login.sh: the SSH login of a card made from the
# image. generate makes a password, switches SSH on and prints the password
# once, and is refused once the login has a password of its own (the card's
# pages ask nobody who they are); on and off switch SSH and keep the
# password; reset, for the factory reset, switches SSH off and locks the
# password, so that generate can be run once more. The password is never on a
# command line, in a program's environment or in a message.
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
# The logins' password entries are the lines of $tmp/shadow. chpasswd keeps
# what it was given on standard input and its environment, says whether the
# card was open, and gives the login a made-up hash; it fails when
# $tmp/chpasswd-fails exists.
fake chpasswd 'cat > '"$tmp"'/chpasswd-in; env > '"$tmp"'/chpasswd-env
echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls
[ -e '"$tmp"'/chpasswd-fails ] && exit 1
u=$(sed "s/:.*//" '"$tmp"'/chpasswd-in)
sed "s|^$u:[^:]*:|$u:MADE-UP-HASH:|" '"$tmp"'/shadow > '"$tmp"'/shadow.new && mv '"$tmp"'/shadow.new '"$tmp"'/shadow
exit 0'
# passwd -l puts ! before the login's hash; it fails when $tmp/lock-fails exists.
fake passwd 'echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls; [ -e '"$tmp"'/lock-fails ] && exit 1
sed -e "s|^$2::|$2:!:|" -e "s|^$2:\([^!:][^:]*\):|$2:!\1:|" '"$tmp"'/shadow > '"$tmp"'/shadow.new && mv '"$tmp"'/shadow.new '"$tmp"'/shadow
exit 0'
# getent: pi and op_2-x are a person's logins, root, sshd and nobody are not,
# and nobody else exists. "shadow <login>" answers that login's line of
# $tmp/shadow, and fails without one.
fake getent 'case "$*" in
  "passwd pi") echo "pi:x:1000:1000:,,,:/home/pi:/bin/bash" ;;
  "passwd op_2-x") echo "op_2-x:x:1001:1001::/home/op:/bin/bash" ;;
  "passwd root") echo "root:x:0:0:root:/root:/bin/bash" ;;
  "passwd sshd") echo "sshd:x:101:65534::/run/sshd:/usr/sbin/nologin" ;;
  "passwd nobody") echo "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin" ;;
  "shadow "*) grep "^$2:" '"$tmp"'/shadow || exit 2 ;;
  *) exit 2 ;;
esac'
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
# reset: a card as the image ships it: SSH off, the logins' passwords locked.
reset() {
  chmod -R u+w "${root:?}" 2>/dev/null
  rm -rf "${tmp:?}/run" "${root:?}" "${tmp:?}/chpasswd-in" "${tmp:?}/chpasswd-env" "${tmp:?}/chpasswd-fails" \
    "${tmp:?}/lock-fails" "${tmp:?}/start-fails" "${tmp:?}/stop-fails" "${tmp:?}/enable-fails" \
    "${tmp:?}/disable-fails" "${tmp:?}/ssh" "${tmp:?}/lock-held"
  mkdir -p "$etc"
  : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"; echo inactive > "$tmp/ssh"
  printf 'root:*:19000:0:99999:7:::\npi:!:19000:0:99999:7:::\nop_2-x:!:19000:0:99999:7:::\n' > "$tmp/shadow"
}
image_card() { printf 'user=%s\n' "${1:-pi}" > "$etc/ssh-login"; }
# older_card: a card from an image that shipped with SSH on and a public password.
older_card() {
  printf 'user=pi\nhash=%s\n' "$public" > "$etc/default-login"
  printf 'root:*:19000:0:99999:7:::\npi:%s:19000:0:99999:7:::\n' "$public" > "$tmp/shadow"
  echo active > "$tmp/ssh"
}
field() { grep "^$1:" "$tmp/shadow" | cut -d: -f2; }
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
form='[A-HJ-NP-Za-km-z2-9]{4}(-[A-HJ-NP-Za-km-z2-9]{4}){3}'
# refused <what>: exit 2 (in $rc), a message, nothing printed, nothing changed.
refused() {
  [ "$rc" -eq 2 ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ -s "$tmp/err" ] || fail "$1: no message"
  [ ! -s "$tmp/out" ] || fail "$1: something was printed: $(cat "$tmp/out")"
  grep -q -E '^(chpasswd|passwd|systemctl|mount)' "$tmp/calls" && fail "$1: calls: $(calls)"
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
: > "$tmp/calls"; cp "$tmp/shadow" "$tmp/shadow.before"
run generate; rc=$?; refused "generate a second time"
grep -q 'generated only once' "$tmp/err" && grep -q 'factory reset' "$tmp/err" || fail "generate a second time: message: $(cat "$tmp/err")"
cmp -s "$tmp/shadow" "$tmp/shadow.before" || fail "generate a second time: the password changed"
# Not after SSH was switched off either: off keeps the password.
run off || fail "off after generate: exit $?: $(cat "$tmp/err")"
: > "$tmp/calls"
run generate; rc=$?; refused "generate after off"
cmp -s "$tmp/shadow" "$tmp/shadow.before" || fail "generate after off: the password changed"
# Nor with a password set by hand on a card of an older image.
reset; older_card; printf 'root:*:1::::::\npi:SET-BY-HAND:19000:0:99999:7:::\n' > "$tmp/shadow"
run generate; rc=$?; refused "generate over a password set by hand"
ok "generate with a password already there (generated before, also after 'off', or set by hand): refused, said with the way out (a factory reset), nothing changed"

# After the factory reset's word it is possible once more.
reset; image_card
run generate || fail "reset: generate: exit $?"; one=$(cat "$tmp/out")
run reset || fail "reset: exit $?: $(cat "$tmp/err")"
case "$(field pi)" in '!'*) ;; *) fail "reset: the password is not locked: $(field pi)" ;; esac
[ "$(cat "$tmp/ssh")" = inactive ] || fail "reset: SSH is still running"
run generate || fail "reset: generate again: exit $?: $(cat "$tmp/err")"; two=$(cat "$tmp/out")
[ -n "$two" ] && [ "$one" != "$two" ] || fail "reset: the same password again: $one"
[ "$(cat "$tmp/chpasswd-in")" = "pi:$two" ] || fail "reset: the login does not have the new password"
run generate; rc=$?
[ "$rc" -eq 2 ] || fail "reset: a third generate was not refused: exit $rc"
ok "after 'reset' (the factory reset) generate works once more, with another password, and is then refused again"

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
printf 'op_2-x:%s:19000::::::\n' "$public" > "$tmp/shadow"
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
reset; image_card; : > "$tmp/shadow"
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
: > "$tmp/calls"; cp "$tmp/shadow" "$tmp/shadow.before"
run off || fail "off: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "off: something was printed: $(cat "$tmp/out")"
calls | grep -q -F 'systemctl disable ssh.service ssh.socket|  card was rw|systemctl stop ssh.socket|systemctl stop ssh.service|' || fail "off: not disabled then stopped, with the card open: $(calls)"
grep -q -E '^(chpasswd|passwd)' "$tmp/calls" && fail "off: the password was touched: $(calls)"
cmp -s "$tmp/shadow" "$tmp/shadow.before" || fail "off: the password changed"
[ "$(cat "$tmp/ssh")" = inactive ] || fail "off: SSH is still running"
closed off
: > "$tmp/calls"
run on || fail "on: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "on: something was printed: $(cat "$tmp/out")"
calls | grep -q -F 'systemctl enable ssh.service|  card was rw|systemctl start ssh.service|systemctl is-active --quiet ssh.service|' || fail "on: not enabled then started, with the card open: $(calls)"
grep -q -E '^(chpasswd|passwd)' "$tmp/calls" && fail "on: the password was touched: $(calls)"
cmp -s "$tmp/shadow" "$tmp/shadow.before" || fail "on: the password changed"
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
reset; image_card; run generate
: > "$tmp/calls"
run reset || fail "reset: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "reset: something was printed: $(cat "$tmp/out")"
calls | grep -q -F 'systemctl disable ssh.service ssh.socket|  card was rw|systemctl stop ssh.socket|systemctl stop ssh.service|' || fail "reset: not disabled then stopped, with the card open: $(calls)"
calls | grep -q -F 'passwd -l pi|  card was rw|' || fail "reset: the password was not locked with the card open: $(calls)"
grep -q '^chpasswd' "$tmp/calls" && fail "reset: a password was set"
closed reset
# On a card as shipped it changes nothing that matters and does not fail.
reset; image_card
run reset || fail "reset of a fresh card: exit $?: $(cat "$tmp/err")"
[ "$(field pi)" = '!' ] || fail "reset of a fresh card: the entry changed: $(field pi)"
reset; image_card; run generate; : > "$tmp/stop-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, still running: exit $rc"
grep -q -x 'passwd -l pi' "$tmp/calls" || fail "reset, still running: the password was not locked all the same"
closed "reset, still running"
reset; image_card; run generate; : > "$tmp/lock-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, lock fails: exit $rc"
grep -q 'could not be locked' "$tmp/err" || fail "reset, lock fails: message: $(cat "$tmp/err")"
[ "$(cat "$tmp/ssh")" = inactive ] || fail "reset, lock fails: SSH was not stopped first"
closed "reset, lock fails"
ok "reset: SSH disabled and stopped, the password locked, with the card open; where SSH keeps running or the lock fails: exit 1, said so, the other step still done, card closed"

# The image's first boot runs reset too (image/link705-firstboot.sh): the card
# is still writable and held by the caller (LINK705_CARD_HELD=1), standard
# input is closed, and SSH was never enabled or started. It must do its work
# without opening or closing the card, and not fail. An empty password is
# locked like any other.
reset; image_card; printf 'pi::19000:0:99999:7:::\n' > "$tmp/shadow"; echo rw,noatime > "$tmp/opts"
LINK705_CARD_HELD=1 bash "$script" reset <&- >"$tmp/out" 2>"$tmp/err" || fail "first boot: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "first boot: something was said: $(cat "$tmp/out" "$tmp/err")"
grep -q -E '^(mount|findmnt)' "$tmp/calls" && fail "first boot: the card was opened or closed: $(calls)"
[ "$(cat "$tmp/opts")" = rw,noatime ] || fail "first boot: the card's mount changed"
[ "$(field pi)" = '!' ] || fail "first boot: an empty password was not locked: $(field pi)"
calls | grep -q -F 'systemctl disable ssh.service ssh.socket|' || fail "first boot: SSH was not disabled: $(calls)"
ok "reset as the image's first boot runs it (card held by the caller, standard input closed, SSH never on, an empty password): done without opening the card, nothing said, the password locked"

# --- cards and logins it is not for ---
for word in generate on off reset; do
  reset
  run "$word"; rc=$?; refused "no marker, $word"
  grep -q "its owner's" "$tmp/err" || fail "no marker, $word: message: $(cat "$tmp/err")"
done
ok "a card with no marker (set up with the installer): every word refused, nothing touched"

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
