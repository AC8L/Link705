#!/usr/bin/env bash
# Tests for deploy/helpers/card-lib.sh, card-run.sh and remount.sh: opening and
# closing the read-only card, counting users, atomic writes, the model file.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# Fakes. findmnt prints $tmp/opts; mount logs and rewrites it; flock and sync log.
# /boot/firmware is a separate mount only while $tmp/boot-opts exists (findmnt
# fails for it otherwise); a remount of it fails when $tmp/boot-fails exists.
mkdir -p "$tmp/bin" "$tmp/root/usr/local/share/link705/radios"
cat > "$tmp/bin/findmnt" <<EOT
#!/bin/sh
echo "findmnt \$*" >> "$tmp/calls"
case "\$*" in *" /boot/firmware") [ -e "$tmp/boot-opts" ] || exit 1; cat "$tmp/boot-opts"; exit 0 ;; esac
[ -e "$tmp/findmnt-fails" ] && exit 1
cat "$tmp/opts"
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
# The hint util-linux prints when fstab is newer than systemd's last read of it.
[ -e "$tmp/hint" ] && for s in 1 2; do echo "mount: (hint) your fstab has been modified, but systemd still uses"; echo "       the old version; use 'systemctl daemon-reload' to reload." >&2; done
case "\$*" in
  *" /boot/firmware")
    [ -e "$tmp/boot-fails" ] && { echo "mount: /boot/firmware: busy" >&2; exit 32; }
    case "\$*" in *remount,rw*) echo "rw,noatime" > "$tmp/boot-opts" ;; *remount,ro*) echo "ro,noatime" > "$tmp/boot-opts" ;; esac
    exit 0 ;;
esac
[ -e "$tmp/mount-fails" ] && { echo "mount: busy" >&2; exit 32; }
[ -e "$tmp/ro-fails" ] && case "\$*" in *remount,ro*) echo "mount: busy" >&2; exit 32 ;; esac
[ -e "$tmp/mount-slow" ] && case "\$*" in *remount,rw*) trap '' TERM; sleep 2 ;; esac
case "\$*" in
  *remount,rw*) echo "rw,noatime" > "$tmp/opts" ;;
  *remount,ro*) echo "ro,noatime" > "$tmp/opts" ;;
esac
EOT
printf '#!/bin/sh\necho "sync $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/sync"
# flock logs; for descriptor 8 (the radio lock) it says "taken" when $tmp/radio-busy exists.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
cat "$tmp/active" 2>/dev/null
exit 0
EOT
chmod 0755 "$tmp/bin/"*
cp "$repo/deploy/radios/tx500mp.model" "$tmp/root/usr/local/share/link705/radios/tx500mp.model"

export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$repo/deploy/helpers"
reset() { rm -rf "$tmp/run" "$tmp/calls" "$tmp/radio-busy" "$tmp/active" "$tmp/mount-slow" "$tmp/mount-fails" "$tmp/ro-fails" "$tmp/findmnt-fails" "$tmp/boot-opts" "$tmp/boot-fails" "$tmp/hint"; _card_held=0; : > "$tmp/calls"; echo "${1:-ro,noatime}" > "$tmp/opts"; }
mounts() { grep -E '^(mount|sync)' "$tmp/calls" | tr '\n' '|'; }
. "$LINK705_LIB/card-lib.sh"

reset
card_open || fail "open failed"
card_close || fail "close failed"
[ "$(mounts)" = "mount -o remount,rw /|sync |mount -o remount,ro /|" ] || fail "calls were: $(mounts)"
ok "opens and closes a read-only card"

reset rw,noatime
card_open; card_close
grep -q '^mount' "$tmp/calls" && fail "mount called on a writable card: $(mounts)"
ok "leaves a writable card alone"

reset
card_open; card_open; card_close
[ "$(cat "$tmp/opts")" = "rw,noatime" ] || fail "card not writable after first close"
grep -q 'remount,ro' "$tmp/calls" && fail "remounted read-only with a user left"
card_close
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "card not read-only after second close"
[ "$(grep -c 'remount,rw' "$tmp/calls")" = 1 ] || fail "remounted writable more than once"
ok "two users: only the last close remounts read-only"

reset
( . "$LINK705_LIB/card-lib.sh"; card_open; trap card_close EXIT; exit 1 )
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "card left writable after a failing script"
ok "closes after a failure"

reset
card_open
"$repo/deploy/remount.sh" >/dev/null || fail "remount failed"
card_close
grep -q 'remount,ro' "$tmp/calls" && fail "close remounted read-only after remount"
"$repo/deploy/remount.sh" ro >/dev/null || fail "remount ro failed"
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "remount ro did not make it read-only"
ok "remount during a save survives the close; remount ro restores"

reset
card_open
: > "$tmp/calls"
"$repo/deploy/remount.sh" ro 2>"$tmp/err"; [ $? = 1 ] || fail "remount ro while in use: exit status not 1"
grep -q 'in use' "$tmp/err" || fail "no 'in use' message"
grep -q '^mount' "$tmp/calls" && fail "mount called while in use"
card_close
ok "remount ro while in use is refused"

# mount's fstab hint is not shown; remount says one clear thing.
reset; : > "$tmp/hint"
"$repo/deploy/remount.sh" >"$tmp/out" 2>"$tmp/err" || fail "remount with the hint: exit $?"
[ "$(cat "$tmp/out")" = "The SD card is writable until the next reboot.
To make it read-only again now: sudo remount ro" ] || fail "remount said: $(cat "$tmp/out")"
[ ! -s "$tmp/err" ] || fail "remount printed on stderr: $(cat "$tmp/err")"
"$repo/deploy/remount.sh" ro >"$tmp/out" 2>"$tmp/err" || fail "remount ro with the hint: exit $?"
[ "$(cat "$tmp/out")" = "The SD card is read-only." ] || fail "remount ro said: $(cat "$tmp/out")"
[ ! -s "$tmp/err" ] || fail "remount ro printed on stderr: $(cat "$tmp/err")"
ok "remount and remount ro print exactly their one message, whatever mount prints"

reset; : > "$tmp/mount-fails"
"$repo/deploy/remount.sh" >"$tmp/out" 2>"$tmp/err"; rc=$?
[ "$rc" = 1 ] || fail "remount, mount fails: exit $rc"
grep -q 'mount: busy' "$tmp/err" || fail "remount, mount fails: mount's words lost: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "remount, mount fails: printed $(cat "$tmp/out")"
ok "remount: when mount fails, its message reaches stderr and the exit is 1"

reset; : > "$tmp/hint"
card_open >"$tmp/out" 2>"$tmp/err" || fail "card_open with the hint"
card_close >>"$tmp/out" 2>>"$tmp/err" || fail "card_close with the hint"
[ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "hint reached the caller: $(cat "$tmp/out" "$tmp/err")"
ok "card_open and card_close: mount's hint never reaches the caller"

reset; : > "$tmp/mount-fails"
card_open >"$tmp/out" 2>"$tmp/err" && fail "card_open succeeded though mount failed"
grep -q 'mount: busy' "$tmp/err" || fail "card_open, mount fails: mount's words lost: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "card_open, mount fails: stdout: $(cat "$tmp/out")"
reset; card_open; : > "$tmp/ro-fails"
card_close >"$tmp/out" 2>"$tmp/err" && fail "card_close succeeded though mount failed"
grep -q 'mount: busy' "$tmp/err" || fail "card_close, mount fails: mount's words lost: $(cat "$tmp/err")"
rm "$tmp/ro-fails"; card_close
ok "card_open and card_close: when mount fails, its words reach stderr"

reset; echo ro,noatime > "$tmp/boot-opts"
"$repo/deploy/remount.sh" >/dev/null || fail "remount, boot separate: exit $?"
[ "$(mounts)" = "mount -o remount,rw /|mount -o remount,rw /boot/firmware|" ] || fail "remount, boot separate: calls: $(mounts)"
[ "$(cat "$tmp/boot-opts")" = rw,noatime ] || fail "remount, boot separate: boot not writable"
[ "$(cat "$tmp/run/card.was")" = rw ] || fail "remount, boot separate: card.was is $(cat "$tmp/run/card.was")"
: > "$tmp/calls"
"$repo/deploy/remount.sh" ro >/dev/null || fail "remount ro, boot separate: exit $?"
[ "$(mounts)" = "sync |mount -o remount,ro /|mount -o remount,ro /boot/firmware|" ] || fail "remount ro, boot separate: calls: $(mounts)"
[ "$(cat "$tmp/boot-opts")" = ro,noatime ] || fail "remount ro, boot separate: boot left writable"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "remount ro, boot separate: / left writable"
ok "remount opens /boot/firmware too when it is a separate read-only mount; remount ro closes both"

reset
"$repo/deploy/remount.sh" >/dev/null || fail "remount, boot not separate: exit $?"
"$repo/deploy/remount.sh" ro >/dev/null || fail "remount ro, boot not separate: exit $?"
grep -q 'mount .*/boot/firmware' "$tmp/calls" && fail "remount, boot not separate: boot remounted: $(mounts)"
ok "remount leaves /boot/firmware alone when it is not a separate mount"

reset; echo ro,noatime > "$tmp/boot-opts"; : > "$tmp/boot-fails"
"$repo/deploy/remount.sh" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" = 1 ] || fail "remount, boot fails: exit $rc"
grep -q '/boot/firmware' "$tmp/err" || fail "remount, boot fails: not reported: $(cat "$tmp/err")"
[ "$(cat "$tmp/opts")" = rw,noatime ] || fail "remount, boot fails: / not opened"
echo rw,noatime > "$tmp/boot-opts"
"$repo/deploy/remount.sh" ro >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" = 1 ] || fail "remount ro, boot fails: exit $rc"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "remount ro, boot fails: / not closed"
ok "a /boot/firmware that will not remount is reported (exit 1) and does not stop / being opened or closed"

reset; echo ro,noatime > "$tmp/boot-opts"
card_open
"$repo/deploy/remount.sh" ro 2>/dev/null && fail "remount ro in use, boot separate: not refused"
grep -q 'mount .*/boot/firmware' "$tmp/calls" && fail "remount ro in use, boot separate: boot remounted: $(mounts)"
card_close
ok "remount ro refused while in use leaves /boot/firmware alone too"

reset
card_close; card_close
[ "$(cat "$tmp/run/card.users" 2>/dev/null || echo 0)" = 0 ] || fail "counter went wrong"
card_open; card_close
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "a stray close upset the next open/close"
ok "a close without an open does nothing"

reset
: > "$tmp/mount-fails"
card_open 2>"$tmp/err" && fail "open succeeded though mount failed"
[ -s "$tmp/err" ] || fail "no message on stderr"
[ "$(cat "$tmp/run/card.users" 2>/dev/null || echo 0)" = 0 ] || fail "failed open counted a user"
ok "a failed open is loud and counts no user"

reset
printf 'hello\n' | write_atomic "$tmp/out.txt" 0640 || fail "write_atomic failed"
[ "$(cat "$tmp/out.txt")" = hello ] || fail "content wrong"
[ "$(ls -l "$tmp/out.txt" | cut -c1-10)" = "-rw-r-----" ] || fail "mode wrong"
[ "$(ls "$tmp" | grep -c 'out.txt')" = 1 ] || fail "temporary file left behind"
printf 'x' | write_atomic "$tmp/nodir/out.txt" 0640 2>/dev/null && fail "wrote into a missing directory"
[ -e "$tmp/nodir" ] && fail "created the directory"
ok "write_atomic writes content and mode; fails cleanly"

[ "$(model_get tx500mp RX_COMMAND)" = "RX;" ] || fail "RX_COMMAND"
[ "$(model_get tx500mp NOTE_1)" = "On the radio, select DIG by hand. qFT8 never selects a mode with the TX-500 type." ] || fail "NOTE_1"
model_get ../x NAME 2>/dev/null && fail "bad model id accepted"
model_get nosuch NAME 2>/dev/null && fail "missing model accepted"
model_get tx500mp NOSUCHKEY 2>/dev/null && fail "missing key accepted"
ok "model_get reads values; refuses bad ids, missing models and keys"

reset
"$repo/deploy/helpers/card-run.sh" sh -c 'cat "'"$tmp"'/opts" > "'"$tmp"'/seen"; exit 3'
[ $? = 3 ] || fail "card-run did not pass the exit status"
[ "$(cat "$tmp/seen")" = "rw,noatime" ] || fail "command did not see a writable card"
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "card-run left the card writable"
ok "card-run opens, runs, closes, keeps the exit status"

# An unmatched close must not take another helper's hold away.
reset
card_open
bash -c '. "$LINK705_LIB/card-lib.sh"; card_close'
[ "$(cat "$tmp/opts")" = "rw,noatime" ] || fail "stranger's close made the card read-only"
[ "$(cat "$tmp/run/card.users")" = 1 ] || fail "stranger's close changed the counter"
card_close
ok "a close by a helper that never opened leaves another helper's hold"

reset
card_open; card_close; card_close
[ "$(cat "$tmp/run/card.users")" = 0 ] || fail "double close: counter not 0"
[ "$(grep -c 'remount,ro' "$tmp/calls")" = 1 ] || fail "double close: remount,ro not exactly once"
ok "a double close counts once"

# A failed remount to read-only is reported and retried.
reset
card_open
: > "$tmp/ro-fails"
card_close 2>"$tmp/err" && fail "close succeeded though remount,ro failed"
grep -q 'read-only' "$tmp/err" && grep -q 'writable' "$tmp/err" || fail "no clear message: $(cat "$tmp/err")"
rm "$tmp/ro-fails"
card_open; card_close || fail "second close failed"
[ "$(grep -c 'remount,ro' "$tmp/calls")" = 2 ] || fail "second close did not try remount,ro"
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "card still writable after the retry"
ok "a failed close is reported, and the next close retries"

reset
: > "$tmp/ro-fails"
"$repo/deploy/helpers/card-run.sh" true 2>/dev/null; [ $? = 1 ] || fail "card-run hid a failed close"
"$repo/deploy/helpers/card-run.sh" sh -c 'exit 3' 2>/dev/null; [ $? = 3 ] || fail "card-run replaced the command's own failure"
ok "card-run turns a failed close into exit 1, keeps a command failure"

# findmnt that fails or prints nothing is not "writable".
reset
: > "$tmp/findmnt-fails"
card_open 2>"$tmp/err" && fail "open succeeded with findmnt failing"
[ -s "$tmp/err" ] || fail "no message when findmnt fails"
reset; : > "$tmp/opts"
card_open 2>"$tmp/err" && fail "open succeeded with empty findmnt output"
[ -s "$tmp/err" ] || fail "no message on empty findmnt output"
grep -q '^mount' "$tmp/calls" && fail "mount called"
[ "$(cat "$tmp/run/card.users" 2>/dev/null || echo 0)" = 0 ] || fail "counted a user"
ok "an unreadable mount state fails the open and counts no user"

# write_atomic flushes the temporary file before the rename.
reset
: > "$tmp/calls"
printf 'x' | write_atomic "$tmp/o2.txt" 0600 || fail "write_atomic failed"
first=$(grep '^sync' "$tmp/calls" | sed -n 1p); last=$(grep '^sync' "$tmp/calls" | tail -n 1)
case "$first" in "sync $tmp/o2.txt."*) ;; *) fail "first sync is not of the temporary file: $first" ;; esac
[ "$last" = "sync " ] || fail "last sync is not a plain sync: $last"
ok "write_atomic syncs the temporary file before the rename"

# write_atomic <path> <mode> <owner:group> gives the owner to the temporary file
# before the rename; a failed chown leaves the target as it was.
cat > "$tmp/bin/chown" <<EOT
#!/bin/sh
echo "chown \$*" >> "$tmp/calls"
[ -e "$tmp/chown-fails" ] && exit 1
exit 0
EOT
chmod 0755 "$tmp/bin/chown"
reset
echo old > "$tmp/o3.txt"
: > "$tmp/calls"
printf 'new\n' | write_atomic "$tmp/o3.txt" 0640 1:2 || fail "write_atomic with an owner failed"
[ "$(cat "$tmp/o3.txt")" = new ] || fail "owner: content wrong"
grep -q "^chown 1:2 $tmp/o3.txt\." "$tmp/calls" || fail "owner: temporary file not chowned: $(cat "$tmp/calls")"
grep -q "^chown.*o3.txt$" "$tmp/calls" && fail "owner: target chowned after the rename"
: > "$tmp/chown-fails"
printf 'newer\n' | write_atomic "$tmp/o3.txt" 0640 1:2 2>/dev/null && fail "owner: a failed chown was not a failure"
rm -f "$tmp/chown-fails"
[ "$(cat "$tmp/o3.txt")" = new ] || fail "owner: target changed after a failed chown"
[ "$(ls "$tmp" | grep -c 'o3.txt')" = 1 ] || fail "owner: temporary file left behind"
: > "$tmp/calls"
printf 'x' | write_atomic "$tmp/o3.txt" 0640 || fail "write_atomic without an owner failed"
grep -q '^chown' "$tmp/calls" && fail "chown called without an owner"
ok "write_atomic: optional owner is set before the rename; a failed chown fails the write"

[ "$(ls -l "$repo/deploy/helpers/card-lib.sh" | cut -c1-10)" = "-rw-r--r--" ] || fail "card-lib.sh is not mode 0644"
ok "card-lib.sh is a plain sourced file (0644)"

# The radio lock: descriptor 8 of this shell, not waiting unless asked to.
reset
radio_lock >"$tmp/o" 2>&1 || fail "radio_lock: not 0 when free"
[ "$(grep '^flock' "$tmp/calls" | tr '\n' '|')" = "flock -n 8|" ] || fail "radio_lock: calls were: $(cat "$tmp/calls")"
[ ! -s "$tmp/o" ] || fail "radio_lock printed: $(cat "$tmp/o")"
[ -e "$tmp/run/radio.lock" ] || fail "radio_lock: no lock file in the run directory"
: > "$tmp/radio-busy"
radio_lock >"$tmp/o" 2>&1; rc=$?
[ "$rc" -eq 1 ] || fail "radio_lock taken: returned $rc"
[ ! -s "$tmp/o" ] || fail "radio_lock taken: printed: $(cat "$tmp/o")"
: > "$tmp/calls"
radio_lock 120 >/dev/null 2>&1 && fail "radio_lock 120 taken: returned 0"
[ "$(cat "$tmp/calls")" = "flock -w 120 8" ] || fail "radio_lock 120: calls were: $(cat "$tmp/calls")"
rm "$tmp/radio-busy"
radio_lock 120 || fail "radio_lock 120: not 0 when free"
ok "radio_lock: flock -n 8, or -w <seconds> 8; 1 and silent when taken"

# It must hold the lock in the calling shell, not in a subshell.
reset
bash -c '. "$LINK705_LIB/card-lib.sh"; radio_lock; [ -e /dev/fd/8 ]' || fail "radio_lock: descriptor 8 not open in the calling shell"
ok "radio_lock: descriptor 8 stays open in the calling shell"

reset
for a in active activating deactivating reloading; do
  echo "$a" > "$tmp/active"
  mode_running qft8-bridge || fail "mode_running: '$a' was not running"
done
for a in inactive failed unknown ""; do
  printf '%s' "$a" > "$tmp/active"
  mode_running qft8-bridge && fail "mode_running: '$a' was running"
done
rm "$tmp/active"
mode_running qft8-bridge && fail "mode_running: no answer was running"
ok "mode_running: active, activating, deactivating, reloading are running; inactive, failed, unknown, empty are not"

# A signal while the card is being opened must not leave the hold behind.
reset
: > "$tmp/mount-slow"
cat > "$tmp/sig.sh" <<'EOT'
. "$LINK705_LIB/card-lib.sh"
trap card_close EXIT
trap 'exit 143' INT TERM
card_open
EOT
bash "$tmp/sig.sh" 2>/dev/null &
sp=$!
sleep 0.5; kill -TERM "$sp"; wait "$sp"
[ "$(cat "$tmp/run/card.users")" = 0 ] || fail "signal during open: card.users is $(cat "$tmp/run/card.users")"
grep -q 'remount,ro' "$tmp/calls" || fail "signal during open: the card was not put back: $(mounts)"
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "signal during open: card left writable"
ok "a signal during the open: the trap's close takes the hold away, the card is read-only"

reset
: > "$tmp/mount-fails"
card_open 2>/dev/null && fail "failed open: succeeded"
: > "$tmp/calls"
card_close || fail "failed open: close failed"
[ ! -s "$tmp/calls" ] || fail "failed open: a later close did something: $(cat "$tmp/calls")"
[ "$_card_held" = 0 ] || fail "failed open: hold count is $_card_held"
ok "a failed open lowers the hold again: a later close does nothing"

# A signal to the whole process group (as systemd sends when it stops a service)
# reaches the locked part too; the counter must still be written.
reset
: > "$tmp/mount-slow"
set -m
bash "$tmp/sig.sh" 2>/dev/null &
sp=$!
set +m
sleep 0.5; kill -TERM -- "-$sp"; wait "$sp" 2>/dev/null
sleep 2.5
[ "$(cat "$tmp/run/card.users" 2>/dev/null)" = 0 ] || fail "group signal during open: card.users is $(cat "$tmp/run/card.users" 2>/dev/null)"
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "group signal during open: card left writable"
ok "a signal to the whole group during the open: the counter is still written, the card is read-only"

# radio_lock: 2 when the lock cannot be set up, 1 only when it is taken.
reset
mkdir -p "$tmp/plain"; : > "$tmp/plain/file"
( LINK705_RUN="$tmp/plain/file/run"; radio_lock >/dev/null 2>&1; echo $? > "$tmp/rc" )
[ "$(cat "$tmp/rc")" = 2 ] || fail "radio_lock, no run directory: returned $(cat "$tmp/rc")"
( radio_lock; echo $? > "$tmp/rc" )
[ "$(cat "$tmp/rc")" = 0 ] || fail "radio_lock free: returned $(cat "$tmp/rc")"
: > "$tmp/radio-busy"
( radio_lock; echo $? > "$tmp/rc" )
[ "$(cat "$tmp/rc")" = 1 ] || fail "radio_lock taken: returned $(cat "$tmp/rc")"
ok "radio_lock: 2 for a fault, 1 for taken, 0 for held"

# The lock file is never truncated.
reset
mkdir -p "$tmp/run"; echo keep > "$tmp/run/radio.lock"
( radio_lock )
[ "$(cat "$tmp/run/radio.lock")" = keep ] || fail "radio_lock truncated the lock file"
ok "radio_lock opens the lock file for appending"

# A missing flock, or a wait that is not a whole number, is a setup fault: 2.
reset
for w in x 1.5 -3 ""; do
  ( radio_lock "$w" >/dev/null 2>&1; echo $? > "$tmp/rc" )
  [ "$(cat "$tmp/rc")" = 2 ] || fail "radio_lock '$w': returned $(cat "$tmp/rc")"
done
mkdir -p "$tmp/noflock"; for c in sh cat mkdir dirname; do ln -sf "$(command -v $c)" "$tmp/noflock/$c"; done
( PATH="$tmp/noflock"; radio_lock >/dev/null 2>&1; echo $? > "$tmp/rc" )
[ "$(cat "$tmp/rc")" = 2 ] || fail "radio_lock without flock: returned $(cat "$tmp/rc")"
ok "radio_lock: no flock, or a wait that is not a whole number, returns 2"

# card-run and set-mode: a TERM during the open must leave the card as it was.
reset
: > "$tmp/mount-slow"
"$repo/deploy/helpers/card-run.sh" sleep 5 2>/dev/null &
sp=$!
sleep 0.5; kill -TERM "$sp"; wait "$sp" 2>/dev/null
sleep 2
[ "$(cat "$tmp/run/card.users" 2>/dev/null)" = 0 ] || fail "card-run, TERM during the open: card.users is $(cat "$tmp/run/card.users" 2>/dev/null)"
[ "$(cat "$tmp/opts")" = "ro,noatime" ] || fail "card-run, TERM during the open: card left writable"
ok "card-run: a signal during the open leaves the card read-only"

# A caller that holds the card itself (the installer) sets LINK705_CARD_HELD=1:
# open and close then do nothing at all, so they work where nothing runs.
reset
# findmnt would fail, so an open that asked it would fail too.
mkdir -p "$tmp/run"; echo 2 > "$tmp/run/card.users"; echo ro > "$tmp/run/card.was"; : > "$tmp/findmnt-fails"
LINK705_CARD_HELD=1 bash -c '. "$LINK705_LIB/card-lib.sh"; card_open && card_close' >"$tmp/o" 2>&1 || fail "held: open or close failed: $(cat "$tmp/o")"
grep -q -E '^(findmnt|mount|flock|sync)' "$tmp/calls" && fail "held: calls were: $(cat "$tmp/calls")"
[ "$(cat "$tmp/run/card.users")" = 2 ] || fail "held: the counter changed to $(cat "$tmp/run/card.users")"
[ "$(cat "$tmp/run/card.was")" = ro ] || fail "held: card.was changed"
[ ! -s "$tmp/o" ] || fail "held: printed: $(cat "$tmp/o")"
ok "LINK705_CARD_HELD=1: card_open and card_close do nothing: no findmnt, no mount, no counter change"

# nm_load <file> <uuid>: 0 accepted, 1 refused, 2 cannot tell. The fake
# nmcli: the load exits with $tmp/nm/load-exit (0 by default) and prints
# "Could not load file '<file>'" when $tmp/nm/load-says exists; the UUID
# listing prints $tmp/nm/list, and exits 8 when $tmp/nm/list-fails exists.
# Every call is logged; sleep logs and returns at once.
nm=$tmp/nm
cat > "$tmp/bin/nmcli" <<EOT
#!/bin/sh
echo "nmcli \$*" >> "$tmp/calls"
case "\$*" in
  "connection load "*)
    [ -e "$nm/load-says" ] && echo "Could not load file '\$3'"
    exit \$(cat "$nm/load-exit" 2>/dev/null || echo 0) ;;
  "-t -f UUID connection show")
    [ -e "$nm/list-fails" ] && exit 8
    cat "$nm/list" 2>/dev/null ;;
esac
exit 0
EOT
printf '#!/bin/sh\necho "sleep $*" >> "%s/calls"\n' "$tmp" > "$tmp/bin/sleep"
chmod 0755 "$tmp/bin/nmcli" "$tmp/bin/sleep"
# Earlier cases ran the real sleep: forget where it was.
hash -r
u=52b23b03-49e9-19ae-c940-a5c90be40170
nm_case() { reset; rm -rf "$nm"; mkdir -p "$nm"; printf '%s\n' 6d2b7a5c-0000-4000-8000-00000000006c "$u" > "$nm/list"; }
nm_run() { nm_load /x/link705-52b23b0349e9.nmconnection "$u" >"$tmp/o" 2>"$tmp/e"; nm_rc=$?; }
lists() { grep -c -x 'nmcli -t -f UUID connection show' "$tmp/calls"; }

nm_case; nm_run
[ "$nm_rc" -eq 0 ] || fail "nm_load accepted: returned $nm_rc"
[ "$(lists)" -eq 1 ] || fail "nm_load accepted: listed $(lists) times"
[ ! -s "$tmp/o" ] || fail "nm_load accepted: printed on stdout: $(cat "$tmp/o")"
nm_case; printf '%s\n' "x$u" "${u}x" 6d2b7a5c-0000-4000-8000-00000000006c > "$nm/list"; nm_run
[ "$nm_rc" -eq 1 ] || fail "nm_load, uuid not a whole line: returned $nm_rc"
ok "nm_load: 0 when the load is fine and the uuid is a whole line of the listing; 1 when it is only part of one"

nm_case; echo 3 > "$nm/load-exit"; nm_run
[ "$nm_rc" -eq 1 ] || fail "nm_load, load exits 3: returned $nm_rc"
nm_case; : > "$nm/load-says"; nm_run
[ "$nm_rc" -eq 1 ] || fail "nm_load, Could not load with exit 0 and the uuid listed: returned $nm_rc"
grep -q "Could not load file '/x/link705-52b23b0349e9.nmconnection'" "$tmp/e" || fail "nm_load: the load's message is not on stderr: $(cat "$tmp/e")"
[ ! -s "$tmp/o" ] || fail "nm_load, Could not load: printed on stdout: $(cat "$tmp/o")"
nm_case; printf '%s\n' 6d2b7a5c-0000-4000-8000-00000000006c > "$nm/list"; nm_run
[ "$nm_rc" -eq 1 ] || fail "nm_load, uuid absent: returned $nm_rc"
ok "nm_load: 1 for a load that exits non-zero, one that says Could not load (exit 0, old uuid still listed), and a uuid not listed"

nm_case; : > "$nm/list-fails"; nm_run
[ "$nm_rc" -eq 2 ] || fail "nm_load, listing exits 8: returned $nm_rc"
[ "$(lists)" -eq 2 ] || fail "nm_load, listing exits 8: listed $(lists) times"
grep -q -x 'sleep 1' "$tmp/calls" || fail "nm_load, listing exits 8: no second's wait between tries: $(tr '\n' '|' < "$tmp/calls")"
nm_case; : > "$nm/list"; nm_run
[ "$nm_rc" -eq 2 ] || fail "nm_load, listing empty: returned $nm_rc"
[ "$(lists)" -eq 2 ] || fail "nm_load, listing empty: listed $(lists) times"
ok "nm_load: 2 when the listing exits non-zero or prints nothing, after a second try a second later"

nm_case; : > "$nm/list-fails"
cat > "$tmp/bin/nmcli" <<EOT
#!/bin/sh
echo "nmcli \$*" >> "$tmp/calls"
case "\$*" in
  "-t -f UUID connection show")
    [ -e "$nm/list-fails" ] && { rm -f "$nm/list-fails"; exit 8; }
    cat "$nm/list" ;;
esac
exit 0
EOT
nm_run
[ "$nm_rc" -eq 0 ] || fail "nm_load, listing fails once: returned $nm_rc"
[ "$(lists)" -eq 2 ] || fail "nm_load, listing fails once: listed $(lists) times"
ok "nm_load: a listing that fails once and then answers is read the second time"

# --- sound_roles: what each simple mixer control of a sound card is ---
# roles <control>...: every control read (sound_roles full); rolesp: not all
# of the card's controls could be read (sound_roles partial).
roles() { (. "$repo/deploy/helpers/card-lib.sh"; printf '%s\n' "$@" | tr '|' '\t' | sound_roles full | tr '\n' ' '); }
rolesp() { (. "$repo/deploy/helpers/card-lib.sh"; printf '%s\n' "$@" | tr '|' '\t' | sound_roles ${P-partial} | tr '\n' ' '); }
got=$(roles 'pvolume pswitch pswitch-joined|Speaker' \
  'pvolume pvolume-joined cvolume cvolume-joined pswitch pswitch-joined cswitch cswitch-joined|Mic' \
  'pswitch pswitch-joined|Auto Gain Control' 'cswitch|agc' 'pvolume cvolume pswitch cswitch|AUTO GAIN control' \
  'cvolume cswitch|Capture' 'pswitch cswitch|Loop' 'cswitch cswitch-exclusive|Source' 'pswitch|Loopback' \
  'enum|Clock Source' 'volume switch|Master' '|Nothing' 'cvolume|AGC Level')
[ "$got" = "output monitor agc agc agc input none none none none none none input " ] || fail "sound_roles: $got"
ok "sound_roles: AGC (whole name, any case) first and nothing else; a control with no level of any kind (switches only: Loop, Source, Loopback) none; a playback side alone an output; a capture side alone an input; both sides an input whose playback side is the monitor when the card has an output with a level; a common volume or an enumerated control none"
got=$(roles 'pvolume|Speaker' 'pvolume pswitch cswitch|A' 'cvolume pswitch|B' 'pswitch|Loopback')
[ "$got" = "output monitor monitor none " ] || fail "sound_roles, one level and a switch the other way: $got"
ok "sound_roles: a playback level with only a capture switch, or a capture level with only a playback switch, is an input whose playback side is the monitor beside an output with a level"
got=$(roles 'pvolume pswitch cvolume cswitch|PCM')
[ "$got" = "both " ] || fail "sound_roles, PCM alone: $got"
got=$(roles 'pswitch|Loopback' 'pvolume pswitch cvolume cswitch|PCM')
[ "$got" = "none both " ] || fail "sound_roles, PCM beside a playback switch only: $got"
got=$(roles 'pvolume pswitch cvolume cswitch|PCM' 'pvolume|Speaker')
[ "$got" = "monitor output " ] || fail "sound_roles, PCM before Speaker: $got"
ok "sound_roles: both sides on a card with no other output with a playback level (PCM alone, or beside a playback switch only) is both, never a monitor; the output may come after it"
got=$(rolesp 'pvolume pswitch cvolume cswitch|PCM')
[ "$got" = "unsure " ] || fail "sound_roles partial, PCM alone: $got"
got=$(rolesp 'pvolume pswitch cvolume cswitch|Mic' 'cvolume|Capture' 'pvolume|Speaker' 'pswitch|AGC')
[ "$got" = "unsure input output agc " ] || fail "sound_roles partial, the other roles: $got"
got=$(P= rolesp 'pvolume pswitch cvolume cswitch|Mic')
[ "$got" = "unsure " ] || fail "sound_roles with no word: $got"
got=$(P=Full rolesp 'pvolume pswitch cvolume cswitch|Mic')
[ "$got" = "unsure " ] || fail "sound_roles Full: $got"
ok "sound_roles partial (a control of the card could not be read), or anything but the word full: both sides is unsure (neither a monitor nor both, beside an output or not); the other roles are as with full"
