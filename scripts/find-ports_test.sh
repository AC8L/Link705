#!/usr/bin/env bash
# Tests for deploy/helpers/find-ports.sh: which port is the radio, which the GPS.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/find-ports.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
# flock logs; for descriptor 8 (the radio lock) it says "taken" when $tmp/radio-busy exists.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
exit 0
EOT
# Fake benchprobe prints what "benchprobe ports" prints, or fails.
cat > "$tmp/bin/benchprobe" <<EOT
#!/bin/sh
echo "benchprobe \$*" >> "$tmp/calls"
[ -e "$tmp/probe-fails" ] && { echo "benchprobe: no serial ports found" >&2; exit 1; }
echo "opening ports with DTR low, RTS low"
echo
printf '%-60s %-8s %-6s %s\n' PORT ROLE BAUD EVIDENCE
printf '%-60s %-8s %-6s %s\n' /dev/serial/by-id/usb-Lab599_TX-500-if00 cat 9600 'answered ID;'
[ -e "$tmp/no-gps" ] || printf '%-60s %-8s %-6s %s\n' /dev/serial/by-id/usb-u-blox_GPS-if00 gps 9600 'NMEA seen'
printf '%-60s %-8s %-6s %s\n' /dev/serial/by-id/usb-Other-if00 unknown 0 'silent'
echo
echo "gps is not the last word"
EOT
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_LIB="$tmp/lib" LINK705_RUN="$tmp/run"
reset() { rm -rf "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}/probe-fails" "${tmp:?}/no-gps" "${tmp:?}/radio-busy" "${tmp:?}/run"; : > "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }

reset
run || fail "exit $?: $(cat "$tmp/err")"
printf 'cat /dev/serial/by-id/usb-Lab599_TX-500-if00\ngps /dev/serial/by-id/usb-u-blox_GPS-if00\n' | cmp -s - "$tmp/out" || fail "printed: $(cat "$tmp/out")"
grep -qx 'flock -n 8' "$tmp/calls" || fail "the radio lock was not taken: $(cat "$tmp/calls")"
grep -qx 'benchprobe ports' "$tmp/calls" || fail "benchprobe was called as: $(grep benchprobe "$tmp/calls")"
ok "prints exactly the cat and gps lines"

for unit in qft8-bridge link705d; do
  reset; echo active > "$tmp/active.$unit"
  run; rc=$?
  [ "$rc" -eq 1 ] || fail "$unit active: exit $rc"
  grep -q 'switch the mode off first' "$tmp/err" || fail "$unit active: message: $(cat "$tmp/err")"
  grep -q benchprobe "$tmp/calls" && fail "$unit active: benchprobe was called"
  [ ! -s "$tmp/out" ] || fail "$unit active: printed something"
done
reset; echo failed > "$tmp/active.qft8-bridge"; echo unknown > "$tmp/active.link705d"
run || fail "failed and unknown count as stopped: exit $?"
ok "with the bridge or link705d running: exit 1, 'switch the mode off first', benchprobe never called"

reset; : > "$tmp/no-gps"
run || fail "no gps: exit $?"
[ "$(cat "$tmp/out")" = "cat /dev/serial/by-id/usb-Lab599_TX-500-if00" ] || fail "no gps: printed $(cat "$tmp/out")"
ok "no gps row: only the cat line"

reset; : > "$tmp/probe-fails"
run; rc=$?
[ "$rc" -eq 1 ] || fail "benchprobe fails: exit $rc"
grep -q 'no serial ports found' "$tmp/err" || fail "benchprobe fails: its error was lost: $(cat "$tmp/err")"
ok "benchprobe failing: exit 1 with its error"

reset; : > "$tmp/radio-busy"
run; rc=$?
[ "$rc" -eq 1 ] || fail "busy: exit $rc"
grep -q 'find-ports: another action is in progress; try again in a moment' "$tmp/err" || fail "busy: message: $(cat "$tmp/err")"
grep -q -E '^(systemctl|benchprobe)' "$tmp/calls" && fail "busy: did something: $(cat "$tmp/calls")"
[ ! -s "$tmp/out" ] || fail "busy: printed something"
run extra; [ $? -eq 2 ] || fail "busy, bad usage: not exit 2"
ok "radio busy: exit 1, 'another action is in progress', nothing checked or probed; bad usage still exit 2"
