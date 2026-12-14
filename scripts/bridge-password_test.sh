#!/usr/bin/env bash
# Tests for deploy/helpers/bridge-password.sh: show, new and set the bridge's
# password, with the bridge stopped and the card open while it is made. A
# password of one's own is kept in /etc/link705/bridge-password.env, since
# qFT8 does not keep one it is given.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/bridge-password.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; pw="$root/var/lib/qft8/.qft8-bridge/password"; envf="$root/etc/link705/bridge-password.env"
mkdir -p "$tmp/bin" "$tmp/lib" "$root"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active" 2>/dev/null || echo inactive; fi
[ "\$1" = stop ] && [ -e "$tmp/stop-fails" ] && exit 1
exit 0
EOT
# sync of one file (write_atomic) takes a second when $tmp/sync-slow exists,
# and kills the write_atomic that called it when $tmp/sync-kills exists.
printf '#!/bin/sh\n[ $# -gt 0 ] && [ -e "%s/sync-slow" ] && sleep 1\n[ $# -gt 0 ] && [ -e "%s/sync-kills" ] && kill -KILL $PPID\nexit 0\n' "$tmp" "$tmp" > "$tmp/bin/sync"
# chown logs: the tests do not run as root.
printf '#!/bin/sh\necho "chown $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/chown"
# flock logs; for descriptor 8 (the radio lock) it says "taken" when $tmp/radio-busy exists.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
# The fake bridge-once writes NEWPASS1, or fails when $tmp/once-fails exists.
# It notes in once-envfile whether bridge-password.env was there when it ran.
cat > "$tmp/lib/bridge-once" <<EOT
#!/bin/sh
echo "bridge-once \$*" >> "$tmp/calls"
printf '%s' "\${QFT8_BRIDGE_PASSWORD-unset}" > "$tmp/once-env"
echo "\$\$" > "$tmp/once-pid"
if [ -e "$envf" ]; then echo there > "$tmp/once-envfile"; else echo gone > "$tmp/once-envfile"; fi
if [ -e /dev/fd/8 ]; then echo open > "$tmp/once-fd8"; else echo closed > "$tmp/once-fd8"; fi
[ -e "$tmp/once-fails" ] && { echo "bridge-once: the bridge did not come up" >&2; exit 1; }
[ -e "$tmp/once-sleeps" ] && exec sleep 300
if [ -e "$tmp/once-slow" ]; then trap 'kill \$s; sleep 2; exit 1' TERM; sleep 300 & s=\$!; wait \$s; fi
mkdir -p "$(dirname "$pw")"
echo NEWPASS1 > "$pw"
EOT
chmod 0755 "$tmp/bin/"* "$tmp/lib/bridge-once"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"
reset() { rm -rf "$root/old-env" "$tmp/stop-fails" "$tmp/run" "$tmp/calls" "$tmp/active" "$tmp/once-fails" "$tmp/once-sleeps" "$tmp/once-slow" "$tmp/once-env" "$tmp/once-envfile" "$tmp/once-pid" "$tmp/once-fd8" "$tmp/radio-busy" "$tmp/sync-slow" "$tmp/sync-kills" "$root/var" "$root/etc"; mkdir -p "$root/etc/link705"; : > "$tmp/calls"; echo ro > "$tmp/opts"; [ "${1:-}" != active ] || echo active > "$tmp/active"; }
# Calls that matter: the card's mount calls and the systemctl and bridge-once calls.
calls() { grep -E '^(systemctl|bridge-once|mount)' "$tmp/calls" | tr '\n' '|'; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
# rm_copies: rm keeps a copy of each plain file it is given in $tmp/removed
# (what was on the card at its removal); no_copy <what> <password>: none of
# them holds the password.
rm_copies() {
  printf '#!/bin/sh\nmkdir -p "%s/removed"\nfor a; do [ -f "$a" ] && [ ! -L "$a" ] && cp "$a" "%s/removed/"; done\nexec /bin/rm "$@"\n' "$tmp" "$tmp" > "$tmp/bin/rm"
  chmod 0755 "$tmp/bin/rm"; /bin/rm -rf "$tmp/removed"
}
no_copy() {
  [ ! -d "$tmp/removed" ] || ! grep -r -l -F "$2" "$tmp/removed" >/dev/null || fail "$1: a file was removed still holding the password"
}

reset
mkdir -p "$(dirname "$pw")"; echo "correct horse" > "$pw"
run show || fail "show: exit $?"
printf 'correct horse\n' | cmp -s - "$tmp/out" || fail "show: printed $(od -c "$tmp/out" | head -3)"
rm "$pw"
run show; rc=$?
[ "$rc" -eq 1 ] || fail "show, no file: exit $rc"
grep -q 'no password yet' "$tmp/err" || fail "show, no file: message: $(cat "$tmp/err")"
ok "show: prints the file; no file is exit 1, 'no password yet'"

reset
mkdir -p "$(dirname "$pw")"; echo NEWPASS1 > "$pw"
printf 'QFT8_BRIDGE_PASSWORD=my-own-pass-1\n' > "$envf"
run show || fail "show, own: exit $?"
printf 'my-own-pass-1\n' | cmp -s - "$tmp/out" || fail "show, own: printed $(cat "$tmp/out")"
rm "$pw"
run show || fail "show, own only: exit $?"
printf 'my-own-pass-1\n' | cmp -s - "$tmp/out" || fail "show, own only: printed $(cat "$tmp/out")"
echo NEWPASS1 > "$pw"
for body in 'QFT8_BRIDGE_PASSWORD=\n' '# nothing\n' 'OTHER=x\n' ''; do
  printf "$body" > "$envf"
  run show || fail "show, no value ($body): exit $?"
  printf 'NEWPASS1\n' | cmp -s - "$tmp/out" || fail "show, no value ($body): printed $(cat "$tmp/out")"
done
ok "show: the password of one's own when bridge-password.env holds one, otherwise qFT8's own"

reset
mkdir -p "$(dirname "$pw")"; echo NEWPASS1 > "$pw"
printf 'QFT8_BRIDGE_PASSWORD=SECRETFILE\n' > "$tmp/other"; ln -s "$tmp/other" "$envf"
run show; rc=$?
[ "$rc" -eq 1 ] || fail "show, env link: exit $rc"
grep -q -e SECRETFILE -e NEWPASS1 "$tmp/err" "$tmp/out" && fail "show, env link: printed a password"
rm "$envf"; { printf 'QFT8_BRIDGE_PASSWORD='; head -c 300 /dev/zero | tr '\0' 'x'; echo; } > "$envf"
run show || fail "show, long env: exit $?"
[ "$(wc -c < "$tmp/out" | tr -d ' ')" -le 129 ] || fail "show, long env: printed more than 128 bytes"
ok "show: a bridge-password.env that is a link is refused; at most 128 bytes of it are read"
reset
mkdir -p "$(dirname "$pw")"; echo NEWPASS1 > "$pw"; mkdir -p "$envf"
run show; rc=$?
[ "$rc" -eq 1 ] || fail "show, env directory: exit $rc"
grep -q NEWPASS1 "$tmp/out" "$tmp/err" && fail "show, env directory: printed a password"
[ -s "$tmp/err" ] || fail "show, env directory: no message"
ok "show: a bridge-password.env that is a directory is refused"

reset active
run new || fail "new: exit $?: $(cat "$tmp/err")"
want='systemctl is-active qft8-bridge|systemctl stop qft8-bridge|mount -o remount,rw /|bridge-once --new-password|mount -o remount,ro /|systemctl start qft8-bridge|'
[ "$(calls)" = "$want" ] || fail "new, running: calls were: $(calls)"
printf 'NEWPASS1\n' | cmp -s - "$tmp/out" || fail "new: printed $(od -c "$tmp/out" | head -3)"
ok "new, bridge running: stop, card open, bridge-once, card closed, start; prints the password"

reset active
mkdir -p "$(dirname "$pw")"; echo OLDPASS1 > "$pw"
printf 'QFT8_BRIDGE_PASSWORD=my-own-pass-1\n' > "$envf"
run new || fail "new, own password set: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/once-envfile")" = gone ] || fail "new, own password set: bridge-password.env was still there when bridge-once ran"
[ ! -e "$envf" ] || fail "new, own password set: bridge-password.env is still there"
printf 'NEWPASS1\n' | cmp -s - "$tmp/out" || fail "new, own password set: printed $(cat "$tmp/out")"
ok "new: a password of one's own is removed before bridge-once runs, so the made one is in force"

dropped='bridge-password: the password that was set by hand has been removed; the bridge is back on the one it made itself. Press Show to see it.'
reset active; : > "$tmp/once-fails"
mkdir -p "$(dirname "$pw")"; echo OLDPASS1 > "$pw"
printf 'QFT8_BRIDGE_PASSWORD=my-own-pass-1\n' > "$envf"
run new; rc=$?
[ "$rc" -eq 1 ] || fail "new fails, own password removed: exit $rc"
grep -q -x -F "$dropped" "$tmp/err" || fail "new fails, own password removed: not said: $(cat "$tmp/err")"
[ ! -e "$envf" ] || fail "new fails, own password removed: bridge-password.env is still there"
grep -q -e my-own-pass-1 -e OLDPASS1 "$tmp/err" "$tmp/out" && fail "new fails, own password removed: a password was printed"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "new fails, own password removed: bridge not started again"
ok "new that fails after removing a password set by hand: exit 1, says so in one line, bridge started again"

reset; : > "$tmp/once-fails"
mkdir -p "$(dirname "$pw")"; echo OLDPASS1 > "$pw"
printf 'QFT8_BRIDGE_PASSWORD=my-own-pass-1\n' > "$envf"
run new; rc=$?
[ "$rc" -eq 1 ] || fail "new fails, bridge off, own password removed: exit $rc"
grep -q -x -F 'bridge-password: the password that was set by hand has been removed; the bridge will use the one it made itself.' "$tmp/err" || fail "new fails, bridge off, own password removed: not said: $(cat "$tmp/err")"
grep -q 'Press Show' "$tmp/err" && fail "new fails, bridge off: says the bridge is back"
grep -q 'systemctl start' "$tmp/calls" && fail "new fails, bridge off: started the bridge"
ok "new that fails after removing a password set by hand, bridge not running: says the bridge will use the one it made"

reset active; mkdir -p "$envf"
run new; rc=$?
[ "$rc" -eq 1 ] || fail "new, removal fails: exit $rc"
grep -q '^bridge-once' "$tmp/calls" && fail "new, removal fails: bridge-once ran: $(calls)"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "new, removal fails: bridge not started again: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "new, removal fails: card left writable"
grep -q -x -F "$dropped" "$tmp/err" && fail "new, removal fails: says the password was removed"
[ -s "$tmp/err" ] || fail "new, removal fails: no message"
ok "new when bridge-password.env cannot be removed (a directory): exit 1, no bridge-once, bridge started again, card closed"

# The password set by hand, forgotten by new: overwritten before it is
# removed. A hard link made after set shows what became of its blocks.
reset active
printf 'own-pass-to-go\n' | run set || fail "set then new: set: exit $?"
ln "$envf" "$root/old-env"; rm_copies
run new || fail "set then new: new: exit $?: $(cat "$tmp/err")"
[ ! -e "$envf" ] || fail "set then new: bridge-password.env is still there"
[ -s "$root/old-env" ] || fail "set then new: the file's other name is empty (not overwritten in place)"
grep -r -l -F 'own-pass-to-go' "$root" && fail "set then new: the password set by hand is still in a file under the root"
no_copy "set then new" 'own-pass-to-go'
/bin/rm -f "$tmp/bin/rm"
reset active; printf 'QFT8_BRIDGE_PASSWORD=outside-pass-1\n' > "$tmp/outside-env"; ln -s "$tmp/outside-env" "$envf"
printf 'x\n' > "$tmp/outside-left"; ln -s "$tmp/outside-left" "$envf.Lk01Lk"
run new; rc=$?
[ "$rc" -eq 0 ] || fail "new, a link: exit $rc: $(cat "$tmp/err")"
[ ! -L "$envf" ] && [ ! -L "$envf.Lk01Lk" ] || fail "new, a link: the link or the leftover link is still there"
grep -q outside-pass-1 "$tmp/outside-env" && [ "$(cat "$tmp/outside-left")" = x ] || fail "new, a link: a link's target was changed"
grep -q '^bridge-once' "$tmp/calls" || fail "new, a link: bridge-once did not run"
/bin/rm -f "$tmp/outside-env" "$tmp/outside-left"
ok "new after set: the password set by hand is set aside, overwritten and removed (a hard link made after set holds none of it); a bridge-password.env or a leftover of it that is a symbolic link is removed as a link, its target untouched, and new goes on"

# The guard: a leftover that is another name of the password in force (a power
# cut in write_secret before its rename) is only removed, never overwritten,
# also when the action stops before the password is changed.
reset active
printf 'QFT8_BRIDGE_PASSWORD=in-force-pass\n' > "$envf"; ln "$envf" "$envf.Zz11Yy"; : > "$tmp/stop-fails"
printf 'other-pass\n' | run set; rc=$?
[ "$rc" -eq 1 ] || fail "guard: exit $rc"
[ ! -e "$envf.Zz11Yy" ] || fail "guard: the leftover is still there"
grep -q -x 'QFT8_BRIDGE_PASSWORD=in-force-pass' "$envf" || fail "guard: the password in force was overwritten: $(od -c "$envf" | head -2)"
ok "a leftover bridge-password.env.XXXXXX that is another name of the password in force is removed without being overwritten: the password in force stays whole"

reset
run new || fail "new, off: exit $?"
grep -q 'systemctl start' "$tmp/calls" && fail "new, off: started the bridge"
grep -q 'systemctl stop qft8-bridge' "$tmp/calls" || fail "new, off: did not stop it (harmless but expected)"
ok "new, bridge off: not started again"

reset active
printf 'my-own-pass-1\n' | run set || fail "set: exit $?: $(cat "$tmp/err")"
want='systemctl is-active qft8-bridge|systemctl stop qft8-bridge|mount -o remount,rw /|mount -o remount,ro /|systemctl start qft8-bridge|'
[ "$(calls)" = "$want" ] || fail "set: calls were: $(calls)"
printf 'QFT8_BRIDGE_PASSWORD=my-own-pass-1\n' | cmp -s - "$envf" || fail "set: bridge-password.env holds $(od -c "$envf" | head -3)"
[ "$(stat -f %Lp "$envf" 2>/dev/null || stat -c %a "$envf")" = 600 ] || fail "set: bridge-password.env is not mode 0600"
grep -q -E '^chown root:root .*/etc/link705/bridge-password\.env\.' "$tmp/calls" || fail "set: not made root:root before the rename: $(grep '^chown' "$tmp/calls")"
grep -q 'my-own-pass-1' "$tmp/calls" "$tmp/err" && fail "set: the password is on a command line or in a message"
ls "$root/etc/link705" | grep -q -v -x 'bridge-password.env' && fail "set: something else was left in /etc/link705: $(ls "$root/etc/link705")"
printf 'my-own-pass-1\n' | cmp -s - "$tmp/out" || fail "set: printed $(od -c "$tmp/out" | head -3)"
ok "set: stop, card open, bridge-password.env written (0600, root:root, one line), card closed, start; no run of qFT8; prints the password"

reset
printf 'my-own-pass-1\n' | run set || fail "set, off: exit $?"
grep -q 'systemctl start' "$tmp/calls" && fail "set, off: started the bridge"
grep -q -x 'QFT8_BRIDGE_PASSWORD=my-own-pass-1' "$envf" || fail "set, off: not written"
ok "set, bridge off: written, bridge not started"

reset active
printf 'QFT8_BRIDGE_PASSWORD=old-pass-12\n' > "$envf"
printf 'Aa0-_.+=@%%:,/!?*^~\n' | run set || fail "set, every allowed character: exit $?: $(cat "$tmp/err")"
printf 'QFT8_BRIDGE_PASSWORD=Aa0-_.+=@%%:,/!?*^~\n' | cmp -s - "$envf" || fail "set, every allowed character: file holds $(cat "$envf")"
for n in 8 64; do
  p=$(printf 'k%.0s' $(seq "$n"))
  reset; printf '%s\n' "$p" | run set || fail "set, $n characters: exit $?"
done
ok "set: every allowed character, 8 and 64 characters are taken; an earlier password is replaced"

reset active
printf 'first-pass-1\n' | run set || fail "set again: first: exit $?"
ln "$envf" "$root/old-env"; rm_copies
printf 'second-pass-2\n' | run set || fail "set again: second: exit $?: $(cat "$tmp/err")"
grep -q -x 'QFT8_BRIDGE_PASSWORD=second-pass-2' "$envf" || fail "set again: the new password is not saved"
[ -s "$root/old-env" ] || fail "set again: the old file's other name is empty (not overwritten in place)"
grep -r -l -F 'first-pass-1' "$root" && fail "set again: the first password is still in a file under the root"
no_copy "set again" 'first-pass-1'
ls "$root/etc/link705" | grep -q -v -x 'bridge-password.env' && fail "set again: something else was left in /etc/link705: $(ls "$root/etc/link705")"
/bin/rm -f "$tmp/bin/rm"
ok "set a second time: the first password in no file under the root (a hard link made to the old file beforehand holds none of it), nothing left beside the file"

reset active; rm -rf "$root/etc/link705"
printf 'my-own-pass-1\n' | run set; rc=$?
[ "$rc" -eq 1 ] || fail "set, write fails: exit $rc"
[ "$(cat "$tmp/opts")" = ro ] || fail "set, write fails: card left writable"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "set, write fails: bridge not started again"
grep -q 'my-own-pass-1' "$tmp/err" "$tmp/out" && fail "set, write fails: the password was printed"
grep -q 'may have changed' "$tmp/err" && fail "set, write fails: says the password may have changed"
[ -s "$tmp/err" ] || fail "set, write fails: no message"
ok "set: a write that fails is exit 1, nothing printed, card closed, bridge started again"

reset active; : > "$tmp/sync-kills"; rm_copies
printf 'my-own-pass-1\n' | run set; rc=$?
[ "$rc" -eq 1 ] || fail "set, write killed: exit $rc"
ls "$root/etc/link705" | grep -q 'bridge-password.env' && fail "set, write killed: left $(ls "$root/etc/link705")"
ls "$tmp/removed" 2>/dev/null | grep -q 'bridge-password.env.' || fail "set, write killed: the temporary file was not removed by rm"
no_copy "set, write killed" 'my-own-pass-1'
/bin/rm -f "$tmp/bin/rm"
[ "$(cat "$tmp/opts")" = ro ] || fail "set, write killed: card left writable"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "set, write killed: bridge not started again"
ok "set: a write killed half way leaves no temporary file with the password (it is overwritten before it is removed); card closed, bridge started again"

reset active; : > "$tmp/sync-slow"
printf 'my-own-pass-1\n' | bash "$script" set >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do ls "$root/etc/link705" | grep -q 'bridge-password.env.' && break; sleep 0.1; done
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "set, TERM: exit 0"
[ "$(cat "$tmp/opts")" = ro ] || fail "set, TERM: card left writable"
[ "$(grep -c 'remount,ro' "$tmp/calls")" -eq 1 ] || fail "set, TERM: card closed $(grep -c 'remount,ro' "$tmp/calls") times: $(calls)"
[ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "set, TERM: bridge not started exactly once: $(calls)"
ls "$root/etc/link705" | grep -q 'bridge-password.env.' && fail "set, TERM: a temporary file is left: $(ls "$root/etc/link705")"
[ ! -s "$tmp/out" ] || fail "set, TERM: printed $(cat "$tmp/out")"
ok "TERM during set: card closed and bridge started again, each once; no temporary file left; nothing printed"

long=$(printf 'a%.0s' $(seq 65))
allowed='bridge-password: a password has 8 to 64 characters: letters, digits and - _ . + = @ % : , / ! ? * ^ ~'
for c in "7 characters:abcdefg" "65 characters:$long" "with a space:abcd efgh" "empty:" "non-ASCII:pässwörd" \
  'a double quote:abcd"efgh' "a single quote:abcd'efgh" 'a backslash:abcd\efgh' 'a hash:abcd#efgh' 'a semicolon:abcd;efgh' \
  'a dollar:abcd$efgh' 'a backquote:abcd`efgh' 'an ampersand:abcd&efgh' 'brackets:abcd[efg]h' 'a tab:abcd	efgh'; do
  reset active
  printf '%s\n' "${c#*:}" | run set; rc=$?
  [ "$rc" -eq 2 ] || fail "set, ${c%%:*}: exit $rc"
  grep -q '^systemctl' "$tmp/calls" && fail "set, ${c%%:*}: called systemctl: $(calls)"
  grep -q -x -F "$allowed" "$tmp/err" || fail "set, ${c%%:*}: message: $(cat "$tmp/err")"
  [ -e "$envf" ] && fail "set, ${c%%:*}: bridge-password.env written"
done
run set < /dev/null; [ $? -eq 2 ] || fail "set, no input: not exit 2"
ok "set: 7 and 65 characters, a space, empty, quotes, backslash, # ; \$ and others: exit 2 with the allowed characters listed, nothing stopped or written"

reset active; : > "$tmp/once-fails"
run new; rc=$?
[ "$rc" -eq 1 ] || fail "bridge-once fails: exit $rc"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "bridge-once fails: bridge not started again"
[ "$(cat "$tmp/opts")" = ro ] || fail "bridge-once fails: card left writable"
grep -q 'did not come up' "$tmp/err" || fail "bridge-once fails: message lost"
grep -q 'set by hand' "$tmp/err" && fail "bridge-once fails: says a password set by hand was removed, but there was none"
ok "bridge-once fails: exit 1, bridge started again, card closed"

reset
run bogus; [ $? -eq 2 ] || fail "bad word: not exit 2"
run; [ $? -eq 2 ] || fail "no word: not exit 2"
ok "bad word and no word: exit 2"

reset active; : > "$tmp/once-sleeps"
bash "$script" new >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -s "$tmp/once-pid" ] && break; sleep 0.2; done
[ -s "$tmp/once-pid" ] || fail "TERM: bridge-once never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM: exit 0"
[ "$(cat "$tmp/opts")" = ro ] || fail "TERM: card left writable"
[ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "TERM: bridge not started exactly once: $(calls)"
[ "$(grep -c 'remount,ro' "$tmp/calls")" -eq 1 ] || fail "TERM: card closed more than once: $(calls)"
kill -0 "$(cat "$tmp/once-pid")" 2>/dev/null && fail "TERM: bridge-once still alive"
ok "TERM during the run: bridge-once ended, card closed, bridge started again, each once"

reset
mkdir -p "$(dirname "$pw")"; echo SECRETFILE > "$tmp/other"; ln -s "$tmp/other" "$pw"
run show; rc=$?
[ "$rc" -eq 1 ] || fail "symlink: exit $rc"
grep -q SECRETFILE "$tmp/err" "$tmp/out" && fail "symlink: printed the file behind the link"
ok "show: a password file that is a symbolic link is refused"

reset
mkdir -p "$(dirname "$pw")"; head -c 300 /dev/zero | tr '\0' 'x' > "$pw"; echo >> "$pw"
run show || fail "long file: exit $?"
[ "$(wc -c < "$tmp/out" | tr -d ' ')" -le 129 ] || fail "long file: printed more than 128 bytes"
ok "show: reads at most 128 bytes"

reset; echo activating > "$tmp/active"
run new || fail "activating: exit $?"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "activating: bridge not started again"
ok "new, bridge starting: counted as running, started again"

reset active; : > "$tmp/once-slow"
bash "$script" new >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -s "$tmp/once-pid" ] && break; sleep 0.2; done
[ -s "$tmp/once-pid" ] || fail "two TERMs: bridge-once never started"
sleep 0.3
kill -TERM "$bp"; sleep 0.5; kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "two TERMs: exit 0"
[ "$(cat "$tmp/opts")" = ro ] || fail "two TERMs: card left writable"
[ "$(grep -c 'remount,ro' "$tmp/calls")" -eq 1 ] || fail "two TERMs: card closed $(grep -c 'remount,ro' "$tmp/calls") times: $(calls)"
[ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "two TERMs: bridge not started exactly once: $(calls)"
ok "two TERMs during the run: the cleanup still finishes, in order"

reset
run new || fail "lock: exit $?"
grep -qx 'flock -n 8' "$tmp/calls" || fail "lock: not taken: $(cat "$tmp/calls")"
[ "$(cat "$tmp/once-fd8")" = open ] || fail "lock: bridge-once does not hold the lock descriptor"
ok "new: the radio lock is taken, and bridge-once keeps it while it lives"

for w in new set; do
  reset active; : > "$tmp/radio-busy"
  printf 'my-own-pass-1\n' | run "$w"; rc=$?
  [ "$rc" -eq 1 ] || fail "busy, $w: exit $rc"
  grep -q 'bridge-password: another action is in progress; try again in a moment' "$tmp/err" || fail "busy, $w: message: $(cat "$tmp/err")"
  grep -q -E '^(systemctl|mount|bridge-once|bridge-precheck)' "$tmp/calls" && fail "busy, $w: did something: $(cat "$tmp/calls")"
  [ ! -s "$tmp/out" ] || fail "busy, $w: printed something"
done
ok "radio busy: new and set are exit 1, 'another action is in progress', nothing stopped or opened"

reset active; : > "$tmp/radio-busy"
printf 'short\n' | run set; [ $? -eq 2 ] || fail "busy, bad password: not exit 2"
run bogus; [ $? -eq 2 ] || fail "busy, bad word: not exit 2"
ok "radio busy and bad input: still exit 2"

reset; : > "$tmp/radio-busy"
mkdir -p "$(dirname "$pw")"; echo "correct horse" > "$pw"
run show || fail "busy, show: exit $?"
printf 'correct horse\n' | cmp -s - "$tmp/out" || fail "busy, show: printed $(cat "$tmp/out")"
ok "show takes no lock"
