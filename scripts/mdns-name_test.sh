#!/usr/bin/env bash
# Tests for deploy/mdns-name.sh (installed as mdns-name): the name avahi
# answers to follows the bridge's name. A made-up root under LINK705_ROOT,
# bridge-name-default in a made-up LINK705_LIB, a run directory under $tmp,
# and fakes first on PATH: timeout (logs its limit, runs the rest), flock (a
# real lock on the descriptor, in Python: this Mac has no flock) and busctl
# (logs one argument per field; GetState answers the first line of
# $tmp/states and drops it while more follow, "none" for no answer;
# GetHostName answers what $tmp/avahi-name holds, or link705 always when
# $tmp/name-sticky exists; SetHostName notes "set <name> begin/end" around a
# short pause; $tmp/avahi-down makes every call fail, $tmp/set-refused makes
# SetHostName fail; $tmp/state-slow makes each GetState take that many
# seconds). MDNS_NAME_TEST_READY_WAIT, _SETTLE_WAIT and _LOCK_WAIT shorten
# each wait.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/mdns-name.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; envfile="$root/etc/link705/qft8-bridge.env"
mkdir -p "$tmp/bin" "$tmp/lib" "$root/etc/link705" "$root/sys/firmware/devicetree/base"
cp "$repo/deploy/bridge-name.sh" "$tmp/lib/bridge-name-default"
printf '0000000012ab34cd\0' > "$root/sys/firmware/devicetree/base/serial-number"  # no longer read: the own name is link705

log='{ printf "%s" "$0" | sed "s|.*/||"; for a in "$@"; do printf " [%s]" "$a"; done; echo; } >> "'"$tmp"'/calls"'
cat > "$tmp/bin/timeout" <<EOF
#!/bin/sh
$log
shift
exec "\$@"
EOF
cat > "$tmp/bin/busctl" <<EOF
#!/bin/sh
$log
[ ! -e "$tmp/avahi-down" ] || { echo "Failed to connect to bus: No such file or directory" >&2; exit 1; }
case "\$6" in
  GetState)
    [ ! -e "$tmp/state-slow" ] || sleep "\$(cat "$tmp/state-slow")"
    s=\$(head -n 1 "$tmp/states")
    [ "\$(wc -l < "$tmp/states")" -le 1 ] || { tail -n +2 "$tmp/states" > "$tmp/states.n"; mv "$tmp/states.n" "$tmp/states"; }
    [ "\$s" != none ] || exit 1
    echo "i \$s" ;;
  GetHostName)
    if [ -e "$tmp/name-sticky" ]; then echo 's "link705"'; else printf 's "%s"\n' "\$(cat "$tmp/avahi-name")"; fi ;;
  SetHostName)
    [ ! -e "$tmp/set-refused" ] || { echo "Call failed: Invalid host name" >&2; exit 1; }
    echo "set \$8 begin" >> "$tmp/sets"; sleep 0.3; echo "set \$8 end" >> "$tmp/sets"
    printf '%s' "\$8" > "$tmp/avahi-name" ;;
  *) exit 1 ;;
esac
EOF
# flock [-w <s>] <fd>: a real exclusive lock on that descriptor (it stays
# with the shell that holds the descriptor open), waited for at most <s>.
cat > "$tmp/bin/flock" <<'EOF'
#!/usr/bin/env python3
import fcntl, sys, time
a = sys.argv[1:]
wait = float(a[a.index("-w") + 1]) if "-w" in a else 0
fd = int(a[-1])
end = time.monotonic() + wait
while True:
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        sys.exit(0)
    except OSError:
        if time.monotonic() >= end:
            sys.exit(1)
        time.sleep(0.05)
EOF
chmod 0755 "$tmp/bin/"* "$tmp/lib/bridge-name-default"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_LIB="$tmp/lib" LINK705_RUN="$tmp/run" MDNS_NAME_TEST_READY_WAIT=2 MDNS_NAME_TEST_SETTLE_WAIT=2

reset() {
  rm -f "$tmp/calls" "$tmp/avahi-down" "$tmp/set-refused" "$tmp/out" "$tmp/err" "$tmp/sets" "$tmp/name-sticky" "$tmp/state-slow"
  : > "$tmp/calls"; echo link705 > "$tmp/avahi-name"; echo 2 > "$tmp/states"
  printf 'QFT8_TX_VOLUME=70\nQFT8_BRIDGE_NAME=%s\n' "$1" > "$envfile"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { (cd "$tmp" && bash "$script" "$@" </dev/null > "$tmp/out" 2> "$tmp/err"); rc=$?; }
listing() { (cd "$root" && find . -exec ls -ld {} + | sort; find . -type f -exec cat {} +) | shasum; }
# busctl_calls: only the methods busctl was asked, in order.
busctl_calls() { sed -n 's/^busctl .*\[org\.freedesktop\.Avahi\.Server\] \[\([A-Za-z]*\)\].*/\1/p' "$tmp/calls" | tr '\n' ' '; }
call='[--system] [call] [org.freedesktop.Avahi] [/] [org.freedesktop.Avahi.Server]'

reset TX-500MP
run
[ "$rc" -eq 0 ] || fail "set: exit $rc: $(cat "$tmp/err")"
want="timeout [5] [busctl] $call [GetState]|busctl $call [GetState]|timeout [10] [busctl] $call [GetHostName]|busctl $call [GetHostName]|timeout [5] [busctl] $call [GetState]|busctl $call [GetState]|timeout [10] [busctl] $call [SetHostName] [s] [TX-500MP]|busctl $call [SetHostName] [s] [TX-500MP]|timeout [5] [busctl] $call [GetState]|busctl $call [GetState]|"
[ "$(calls)" = "$want" ] || fail "set: calls were
$(calls)
not
$want"
[ "$(cat "$tmp/avahi-name")" = TX-500MP ] || fail "set: avahi has $(cat "$tmp/avahi-name")"
ok "the key's name: GetState (running), GetHostName, GetState once more, then SetHostName with the name as one argument, then GetState again; GetState under timeout 5, the others under timeout 10"

reset ''; echo other > "$tmp/avahi-name"
run
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/avahi-name")" = link705 ] || fail "own name: exit $rc, avahi has $(cat "$tmp/avahi-name"): $(cat "$tmp/err")"
printf 'QFT8_TX_VOLUME=70\n' > "$envfile"; echo other > "$tmp/avahi-name"
run
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/avahi-name")" = link705 ] || fail "no key: exit $rc, avahi has $(cat "$tmp/avahi-name")"
ok "an empty or missing key: the card's own name, link705, whatever the board's serial number"

for same in link705 LINK705 Link705; do
  reset ''; echo "$same" > "$tmp/avahi-name"
  run
  [ "$rc" -eq 0 ] || fail "fresh card, avahi has $same: exit $rc"
  grep -q SetHostName "$tmp/calls" && fail "fresh card, avahi has $same: set again: $(calls)"
done
ok "a fresh card whose avahi already answers link705 (any case of letters): nothing asked"

reset TX-500MP; echo tx-500mp > "$tmp/avahi-name"
run
[ "$rc" -eq 0 ] || fail "same name: exit $rc"
grep -q SetHostName "$tmp/calls" && fail "same name: set again: $(calls)"
ok "avahi already answers that name (in another case): nothing set"

before=$(listing)
for bad in 'Shack radio' 'old_name' 'a.b' '-ab' '$(touch pwned)' "$(printf 'B%.0s' {1..33})"; do
  reset "$bad"; before=$(listing)
  run
  [ "$rc" -eq 0 ] || fail "bad name $bad: exit $rc"
  grep -q 'is not a host name' "$tmp/err" || fail "bad name $bad: said $(cat "$tmp/err")"
  [ ! -s "$tmp/calls" ] || fail "bad name $bad: avahi was asked: $(calls)"
  [ ! -e "$tmp/pwned" ] && [ ! -e "$root/pwned" ] || fail "bad name $bad: something was run"
  [ "$(listing)" = "$before" ] || fail "bad name $bad: a file changed"
done
ok "a name that is not a host name (a space, _, ., a leading -, \$(...), 33 characters): nothing asked, the sentence on stderr, exit 0, nothing run or changed"

reset TX-500MP; : > "$tmp/avahi-down"; before=$(listing)
run
[ "$rc" -eq 1 ] || fail "avahi down: exit $rc"
grep -q 'Failed to connect to bus' "$tmp/err" && grep -q '^mdns-name: ' "$tmp/err" || fail "avahi down: said $(cat "$tmp/err")"
[ "$(listing)" = "$before" ] || fail "avahi down: a file changed"
ok "avahi does not answer: exit 1, its reason on stderr, no file changed"

reset TX-500MP; : > "$tmp/set-refused"; before=$(listing)
run
[ "$rc" -eq 1 ] && grep -q 'Invalid host name' "$tmp/err" || fail "refused: exit $rc: $(cat "$tmp/err")"
[ "$(listing)" = "$before" ] || fail "refused: a file changed"
ok "avahi refuses the name: exit 1, its reason on stderr, no file changed"

reset TX-500MP
run extra
[ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] || fail "an argument: exit $rc"
ok "it takes no argument"

code=$(grep -v '^[[:space:]]*#' "$script")
grep -q -E 'eval|sh -c|bash -c' <<< "$code" && fail "the script passes something to a shell"
grep -q -E 'hostnamectl|/etc/hostname|/etc/hosts' <<< "$code" && fail "the script names the system's host name"
ok "the name never goes through a shell again, and the system's host name is not touched"

# --- avahi 0.8 aborts on SetHostName while it registers (seen on the card,
# 2026-12-01): the name is sent only in state 2, running ---

for v in LOCK_WAIT=30 READY_WAIT=30 SETTLE_WAIT=15 QUICK_LOCK_WAIT=5 QUICK_READY_WAIT=10 QUICK_SETTLE_WAIT=5; do
  grep -q -x "$v" "$script" || fail "the default $v is not in the program"
done
ok "by default it waits up to 30 seconds for the lock, 30 for avahi to run, 15 for it to settle after the name; with --quick 5, 10 and 5"

# Each test variable drives its own wait, in real seconds (SECONDS).
reset TX-500MP; echo 1 > "$tmp/states"
start=$SECONDS; MDNS_NAME_TEST_READY_WAIT=1 run; t1=$((SECONDS - start))
start=$SECONDS; MDNS_NAME_TEST_READY_WAIT=4 run; t4=$((SECONDS - start))
[ "$t1" -le 2 ] && [ "$t4" -ge 3 ] || fail "the ready wait: $t1 s with 1, $t4 s with 4"
reset TX-500MP; printf '2\n2\n1\n' > "$tmp/states"
start=$SECONDS; MDNS_NAME_TEST_SETTLE_WAIT=3 MDNS_NAME_TEST_READY_WAIT=9 run; t=$((SECONDS - start))
[ "$rc" -eq 1 ] && [ "$t" -ge 2 ] && [ "$t" -le 5 ] || fail "the settle wait: exit $rc after $t s"
mkdir -p "$tmp/run"; exec 8>>"$tmp/run/mdns-name.lock"; flock -w 0 8 || fail "setup: the test could not take the lock"
reset TX-500MP
start=$SECONDS; MDNS_NAME_TEST_LOCK_WAIT=1 run; t=$((SECONDS - start))
exec 8>&-
[ "$rc" -eq 1 ] && [ "$t" -le 3 ] && grep -q 'another mdns-name was still running' "$tmp/err" && [ ! -s "$tmp/calls" ] ||
  fail "the lock wait: exit $rc after $t s: $(cat "$tmp/err")"
ok "each wait has its own variable: the ready wait, the settle wait and the lock wait each end when theirs says"

reset TX-500MP; echo 1 > "$tmp/states"; echo 1 > "$tmp/state-slow"
start=$SECONDS; MDNS_NAME_TEST_READY_WAIT=2 run; t=$((SECONDS - start))
[ "$rc" -eq 1 ] && [ "$t" -le 4 ] || fail "slow asks: exit $rc after $t s (the wait counts asks, not seconds)"
ok "the waits are real seconds: asks that each take a second do not stretch a 2-second wait"

reset TX-500MP; printf '2\n1\n2\n' > "$tmp/states"
run
[ "$rc" -eq 0 ] || fail "look again: exit $rc: $(cat "$tmp/err")"
[ "$(busctl_calls)" = "GetState GetHostName GetState GetState GetHostName GetState SetHostName GetState " ] ||
  fail "look again: calls $(busctl_calls)"
ok "state 2, then 1 at the look just before the name, then 2: it waits again and sets the name only after the later 2"

reset TX-500MP
run --quick
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/avahi-name")" = TX-500MP ] || fail "--quick: exit $rc: $(cat "$tmp/err")"
for a in --slow -q 'quick' '--quick --quick'; do
  reset TX-500MP
  # shellcheck disable=SC2086
  run $a
  [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] || fail "argument '$a': exit $rc"
done
ok "--quick is the one argument it takes; anything else is a usage error and asks nothing"

reset TX-500MP; printf '1\n1\n2\n' > "$tmp/states"
run
[ "$rc" -eq 0 ] || fail "registering: exit $rc: $(cat "$tmp/err")"
[ "$(busctl_calls)" = "GetState GetState GetState GetHostName GetState SetHostName GetState " ] || fail "registering: calls $(busctl_calls)"
[ "$(cat "$tmp/avahi-name")" = TX-500MP ] || fail "registering: not set"
ok "state 1, 1, then 2: the name asked and set once, only after the third state answer"

reset TX-500MP; echo 1 > "$tmp/states"
run
[ "$rc" -eq 1 ] || fail "never running: exit $rc"
grep -q -x -F 'mdns-name: avahi is not ready (state i 1); the address was not set' "$tmp/err" || fail "never running: said $(cat "$tmp/err")"
grep -q -E 'GetHostName|SetHostName' "$tmp/calls" && fail "never running: asked or set: $(busctl_calls)"
ok "state 1 for ever: nothing asked or set, exit 1, the state said"

reset TX-500MP; echo none > "$tmp/states"
run
[ "$rc" -eq 1 ] || fail "no state: exit $rc"
grep -q -x -F 'mdns-name: avahi is not ready (state no answer); the address was not set' "$tmp/err" || fail "no state: said $(cat "$tmp/err")"
grep -q SetHostName "$tmp/calls" && fail "no state: set: $(busctl_calls)"
ok "no answer to GetState: nothing set, exit 1, said"

reset TX-500MP; printf '0\n3\n' > "$tmp/states"
run
[ "$rc" -eq 1 ] && ! grep -q SetHostName "$tmp/calls" || fail "other states: exit $rc, calls $(busctl_calls)"
ok "a state other than 2 (0, 3): nothing set"

reset TX-500MP; printf '2\n2\n1\n2\n' > "$tmp/states"
run
[ "$rc" -eq 0 ] || fail "settles: exit $rc: $(cat "$tmp/err")"
[ "$(busctl_calls)" = "GetState GetHostName GetState SetHostName GetState GetState " ] || fail "settles: calls $(busctl_calls)"
ok "after the name, state 1 then 2: it waits for 2 and exits 0"

reset TX-500MP; printf '2\n2\n1\n' > "$tmp/states"
run
[ "$rc" -eq 1 ] || fail "never settles: exit $rc"
grep -q 'avahi did not come back to running' "$tmp/err" || fail "never settles: said $(cat "$tmp/err")"
ok "after the name, never state 2 again: exit 1, said"

reset TX-500MP; : > "$tmp/name-sticky"
(cd "$tmp" && bash "$script" </dev/null >/dev/null 2>"$tmp/err1") & p1=$!
(cd "$tmp" && bash "$script" </dev/null >/dev/null 2>"$tmp/err2") & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] || fail "two at once: exits $r1 $r2: $(cat "$tmp/err1" "$tmp/err2")"
[ "$(tr '\n' '|' < "$tmp/sets")" = "set TX-500MP begin|set TX-500MP end|set TX-500MP begin|set TX-500MP end|" ] ||
  fail "two at once: the sets overlap: $(tr '\n' '|' < "$tmp/sets")"
[ -e "$tmp/run/mdns-name.lock" ] || fail "two at once: the lock is not in the run directory"
ok "two runs at once: one waits for the other's lock (in the run directory); their SetHostName calls do not overlap"

# --quick's own values, without the tests' overrides of the waits it uses.
quick() { (cd "$tmp" && env -u MDNS_NAME_TEST_READY_WAIT -u MDNS_NAME_TEST_SETTLE_WAIT -u MDNS_NAME_TEST_LOCK_WAIT \
  bash "$script" --quick </dev/null >"$tmp/out" 2>"$tmp/err"); rc=$?; }
mkdir -p "$tmp/run"; exec 8>>"$tmp/run/mdns-name.lock"; flock -w 0 8 || fail "setup: the test could not take the lock"
reset TX-500MP
start=$SECONDS; quick; t=$((SECONDS - start))
exec 8>&-
[ "$rc" -eq 1 ] && [ "$t" -ge 4 ] && [ "$t" -le 7 ] && grep -q 'after 5 seconds' "$tmp/err" || fail "--quick lock: exit $rc after $t s: $(cat "$tmp/err")"
reset TX-500MP; echo 1 > "$tmp/states"
start=$SECONDS; quick; t=$((SECONDS - start))
[ "$rc" -eq 1 ] && [ "$t" -ge 9 ] && [ "$t" -le 12 ] && ! grep -q SetHostName "$tmp/calls" || fail "--quick ready: exit $rc after $t s"
ok "--quick uses its own waits: a held lock ends it after about 5 s, avahi never running after about 10 s (not 30)"
