#!/usr/bin/env bash
# Tests for deploy/helpers/card-lib.sh and deploy/remount.sh against a real
# flock (util-linux): the card's count of users and the radio lock, with
# several shells at once. Only findmnt, mount and sync are fakes. Where there
# is no flock (this Mac), it says so and passes; "make test-linux" runs it in
# a Linux container.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
if ! command -v flock >/dev/null 2>&1; then
  echo "ok - skipped: no flock on this system"
  exit 0
fi
tmp="$(mktemp -d)"
case "$tmp" in ''|/) echo "FAIL: mktemp -d gave '$tmp'" >&2; exit 1 ;; esac
pids=""
trap 'for p in $pids; do kill -KILL "$p" 2>/dev/null; done; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin" "$tmp/root"
# findmnt prints $tmp/opts; mount logs and rewrites it; sync does nothing.
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw,noatime > "$tmp/opts" ;; *remount,ro*) echo ro,noatime > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$repo/deploy/helpers"
lib="$repo/deploy/helpers/card-lib.sh"
reset() { rm -rf "$tmp/run" "$tmp/calls" "$tmp"/flag.*; : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"; }
# wait_for <file>: up to ten seconds.
wait_for() { local n=0; while [ ! -e "$1" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done; [ -e "$1" ]; }
# shell <script> <dir>: a separate bash with card-lib loaded, in the
# background, with <dir> as its $0; its pid in $!.
shell() { bash -c ". '$lib'; $1" "$2" & pids="$pids $!"; }

# --- two shells hold the card at once ---
reset
shell 'card_open || exit 1; touch "$0/flag.a-open"; while [ ! -e "$0/flag.b-open" ]; do sleep 0.1; done
  card_close || exit 1; touch "$0/flag.a-closed"' "$tmp"
a=$!
wait_for "$tmp/flag.a-open" || fail "two shells: the first never opened"
shell 'card_open || exit 1; touch "$0/flag.b-open"; while [ ! -e "$0/flag.b-go" ]; do sleep 0.1; done
  card_close || exit 1; touch "$0/flag.b-closed"' "$tmp"
b=$!
wait_for "$tmp/flag.a-closed" || fail "two shells: the first never closed"
grep -q 'remount,ro' "$tmp/calls" && fail "two shells: the first close made the card read-only under the second"
[ "$(cat "$tmp/opts")" = rw,noatime ] || fail "two shells: not writable after the first close"
[ "$(cat "$tmp/run/card.users")" = 1 ] || fail "two shells: card.users is $(cat "$tmp/run/card.users") after the first close"
touch "$tmp/flag.b-go"
wait "$a" || fail "two shells: the first failed"
wait "$b" || fail "two shells: the second failed"
[ "$(grep -c 'remount,rw' "$tmp/calls")" = 1 ] || fail "two shells: made writable $(grep -c 'remount,rw' "$tmp/calls") times"
[ "$(grep -c 'remount,ro' "$tmp/calls")" = 1 ] || fail "two shells: made read-only $(grep -c 'remount,ro' "$tmp/calls") times"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "two shells: not read-only after the second close"
ok "two shells hold the card at once: the second close, not the first, makes it read-only"

# --- remount ro while one holds the card ---
reset
shell 'card_open || exit 1; touch "$0/flag.open"; while [ ! -e "$0/flag.go" ]; do sleep 0.1; done; card_close' "$tmp"
a=$!
wait_for "$tmp/flag.open" || fail "remount ro: the holder never opened"
bash "$repo/deploy/remount.sh" ro 2>"$tmp/err"; rc=$?
[ "$rc" = 1 ] || fail "remount ro while held: exit $rc"
grep -q 'in use' "$tmp/err" || fail "remount ro while held: message: $(cat "$tmp/err")"
grep -q 'remount,ro' "$tmp/calls" && fail "remount ro while held: the card was made read-only"
touch "$tmp/flag.go"; wait "$a"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "remount ro: the holder's close did not make the card read-only"
ok "remount ro is refused while a shell holds the card"

# --- the radio lock ---
reset
shell 'radio_lock || exit 9; touch "$0/flag.locked"; exec sleep 300' "$tmp"
a=$!
wait_for "$tmp/flag.locked" || fail "radio lock: the first shell never took it"
bash -c ". '$lib'; radio_lock"; rc=$?
[ "$rc" = 1 ] || fail "radio lock: a second shell got it (returned $rc)"
kill -KILL "$a"; wait "$a" 2>/dev/null
bash -c ". '$lib'; radio_lock"; rc=$?
[ "$rc" = 0 ] || fail "radio lock: not free after the holder was killed with SIGKILL (returned $rc)"
ok "radio_lock held by one shell is refused in a second, and free again once the first is killed with SIGKILL"

reset
shell 'radio_lock || exit 9; touch "$0/flag.locked"; exec sleep 1' "$tmp"
a=$!
wait_for "$tmp/flag.locked" || fail "radio lock 3: the first shell never took it"
start=$(date +%s.%N)
bash -c ". '$lib'; radio_lock 3"; rc=$?
waited=$(awk -v a="$start" -v b="$(date +%s.%N)" 'BEGIN { printf "%.1f", b - a }')
wait "$a" 2>/dev/null
[ "$rc" = 0 ] || fail "radio lock 3: not taken within the wait (returned $rc)"
awk -v w="$waited" 'BEGIN { exit !(w >= 0.3 && w < 3) }' || fail "radio lock 3: took $waited s; it did not wait for the holder"
ok "radio_lock 3 waits, and succeeds when the holder ends within the wait (${waited} s)"

reset
shell 'radio_lock || exit 9; sleep 2 & echo $! > "$0/flag.child"; touch "$0/flag.locked"' "$tmp"
a=$!
wait_for "$tmp/flag.locked" || fail "background: the holder never took the lock"
wait "$a" || fail "background: the holder failed"
child=$(cat "$tmp/flag.child")
kill -0 "$child" 2>/dev/null || fail "background: the started program ended too soon for the test"
bash -c ". '$lib'; radio_lock"; rc=$?
[ "$rc" = 1 ] || fail "background: the lock was free while the started program lived (returned $rc)"
while kill -0 "$child" 2>/dev/null; do sleep 0.1; done
bash -c ". '$lib'; radio_lock"; rc=$?
[ "$rc" = 0 ] || fail "background: the lock stayed taken after the started program ended (returned $rc)"
ok "a program the holder started in the background keeps the radio lock until it ends"
