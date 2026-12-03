#!/usr/bin/env bash
# Tests for deploy/qft8-bridge-radio.sh, step rx: while benchprobe answers
# that the port is busy, the step tries again every 0.5 s for at most 5
# seconds; any other failure is not tried again. benchprobe and sleep are
# fakes: benchprobe logs each call to $tmp/calls and answers as $tmp/mode
# says; sleep logs and returns at once.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
radio="$here/../deploy/qft8-bridge-radio.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin"
# Modes: ok (answers), busy-N (busy for the first N calls, then answers),
# busy (always busy), other (fails another way), device-busy (a message
# with the word busy that is not benchprobe's busy port).
cat > "$tmp/bin/benchprobe" <<EOT
#!/bin/sh
echo "benchprobe \$*" >> "$tmp/calls"
n=\$(grep -c '^benchprobe' "$tmp/calls")
answer() { echo "RX;   "; exit 0; }
busy() { echo "benchprobe: Serial port busy" >&2; exit 1; }
case "\$(cat "$tmp/mode")" in
  ok) answer ;;
  busy-*) m=\$(cat "$tmp/mode"); [ "\$n" -le "\${m#busy-}" ] && busy; answer ;;
  busy) busy ;;
  other) echo "benchprobe: open /dev/x: no such file or directory" >&2; exit 1 ;;
  device-busy) echo "benchprobe: read /dev/x: device or resource busy" >&2; exit 1 ;;
esac
EOT
printf '#!/bin/sh\necho "sleep $*" >> "%s/calls"\n' "$tmp" > "$tmp/bin/sleep"
chmod 0755 "$tmp/bin/"*

# run <mode>: step rx with a full set of settings; $rc, $tmp/out, $tmp/err.
run() {
  echo "$1" > "$tmp/mode"; : > "$tmp/calls"
  env PATH="$tmp/bin:$PATH" QFT8_BENCHPROBE="$tmp/bin/benchprobe" QFT8_CAT_DEVICE=/dev/x QFT8_CAT_BAUD=38400 QFT8_RX_COMMAND='RX;' \
    bash "$radio" rx >"$tmp/out" 2>"$tmp/err"; rc=$?
}
probes() { grep -c '^benchprobe' "$tmp/calls"; }

run ok
[ "$rc" -eq 0 ] || fail "answers at once: exit $rc"
[ "$(probes)" -eq 1 ] || fail "answers at once: $(probes) calls"
grep -q '^sleep' "$tmp/calls" && fail "answers at once: it waited"
[ ! -s "$tmp/err" ] || fail "answers at once: stderr: $(cat "$tmp/err")"
grep -q '^RX;' "$tmp/out" || fail "answers at once: benchprobe's answer did not reach stdout"
grep -q -x 'benchprobe cat -port /dev/x -baud 38400 -cmd RX;' "$tmp/calls" || fail "answers at once: the call was $(head -1 "$tmp/calls")"
ok "a free port: one call, exactly the command as before, its answer on stdout, nothing on stderr"

run busy-2
[ "$rc" -eq 0 ] || fail "busy twice: exit $rc"
[ "$(probes)" -eq 3 ] || fail "busy twice: $(probes) calls, not 3"
[ "$(grep -c -x 'sleep 0.5' "$tmp/calls")" -eq 2 ] || fail "busy twice: the waits were $(grep '^sleep' "$tmp/calls" | tr '\n' ' ')"
grep -q -x 'bridge-radio: the port was busy; RX sent at try 3' "$tmp/err" || fail "busy twice: stderr: $(cat "$tmp/err")"
grep -q 'Serial port busy' "$tmp/err" && fail "busy twice: a busy answer of an earlier try was shown"
grep -q '^RX;' "$tmp/out" || fail "busy twice: benchprobe's answer did not reach stdout"
ok "busy twice, then free: three calls 0.5 s apart, exit 0, and the try that sent it said"

run busy
[ "$rc" -eq 1 ] || fail "always busy: exit $rc, not benchprobe's 1"
[ "$(probes)" -eq 11 ] || fail "always busy: $(probes) calls, not 11"
[ "$(grep -c -x 'sleep 0.5' "$tmp/calls")" -eq 10 ] || fail "always busy: $(grep -c '^sleep' "$tmp/calls") waits, not ten of 0.5 s"
grep -q -x 'bridge-radio: the port is still busy after 5 seconds; RX was not sent' "$tmp/err" || fail "always busy: stderr: $(cat "$tmp/err")"
[ "$(grep -c -x 'benchprobe: Serial port busy' "$tmp/err")" -eq 1 ] || fail "always busy: benchprobe's last answer not shown once: $(cat "$tmp/err")"
ok "always busy: eleven calls over 5 seconds, then benchprobe's exit, its last answer and the line"

run other
[ "$rc" -eq 1 ] || fail "another failure: exit $rc"
[ "$(probes)" -eq 1 ] || fail "another failure: $(probes) calls, not 1"
grep -q '^sleep' "$tmp/calls" && fail "another failure: it waited"
[ "$(cat "$tmp/err")" = "benchprobe: open /dev/x: no such file or directory" ] || fail "another failure: stderr: $(cat "$tmp/err")"
ok "another failure: one call, benchprobe's message and exit as they are"

run device-busy
[ "$(probes)" -eq 1 ] || fail "another busy message: $(probes) calls, not 1"
ok "only benchprobe's own busy port is tried again, not any message with the word busy"
