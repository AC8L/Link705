#!/usr/bin/env bash
# Tests for deploy/helpers/varanny-save.sh: the callsign the Varanny tab
# stores in /etc/link705/varanny.env. A callsign is trimmed and put in
# capitals, then checked (XARA's rule, narrowed); anything else is refused with
# exit 2 and nothing opened or written. Every other line of the file stays;
# Varanny is restarted when it runs, and not started when it does not.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/varanny-save.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+rwx "${tmp:?}" 2>/dev/null; rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$repo/deploy/helpers/tci-lib.sh" "$tmp/lib/"
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
[ "\$1" = restart ] && [ -e "$tmp/restart-fails" ] && exit 1
exit 0
EOT
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) [ -e "$tmp/rw-fails" ] && exit 1; echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"
unset LINK705_RADIO_HELD LINK705_CARD_HELD
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}/radio-busy" "${tmp:?}/restart-fails" "${tmp:?}/rw-fails" "${root:?}"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; mkdir -p "$etc"
  cp "$repo/deploy/varanny.env.example" "$etc/varanny.env"
  printf 'XARA_DRIVE_DB=-6\n' >> "$etc/varanny.env"
  chmod 0644 "$etc/varanny.env"
  cp "$etc/varanny.env" "$tmp/env.before"
  [ -z "${1:-}" ] || echo active > "$tmp/active.$1"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
key() { sed -n "s/^$1=//p" "$etc/varanny.env" | tail -n 1; }

for pair in "ac8l:AC8L" "AC8L-7:AC8L-7" " W1AW :W1AW" "w1aw-15:W1AW-15" "K1ABC-1:K1ABC-1" "3DA0AB:3DA0AB" "ABCDEF1:ABCDEF1" "A1B:A1B"; do
  reset
  run "call" "${pair%%:*}" || fail "'${pair%%:*}': exit $?: $(cat "$tmp/err")"
  [ "$(key VARANNY_CALL)" = "${pair#*:}" ] || fail "'${pair%%:*}': VARANNY_CALL=$(key VARANNY_CALL)"
  [ "$(grep -c '^VARANNY_CALL=' "$etc/varanny.env")" -eq 1 ] || fail "'${pair%%:*}': VARANNY_CALL written twice"
  [ "$(key XARA_DRIVE_DB)" = -6 ] && [ "$(key VARANNY_PORT)" = 8273 ] || fail "'${pair%%:*}': another key was lost"
  grep -q '^# Settings for link705-varanny.service' "$etc/varanny.env" || fail "'${pair%%:*}': the comments were lost"
  [ "$(cat "$tmp/opts")" = ro ] || fail "'${pair%%:*}': the card was left writable"
done
ok "a callsign is trimmed and put in capitals, with or without an SSID; every other line and comment stays; the card is read-only again"

# Only VARANNY_CALL differs from the file before.
reset
run call ac8l || fail "diff: exit $?"
d=$(diff "$tmp/env.before" "$etc/varanny.env" | grep -c '^[<>]')
[ "$d" -eq 2 ] || fail "diff: $d changed lines: $(diff "$tmp/env.before" "$etc/varanny.env")"
ok "only the VARANNY_CALL line changes"

reset
run call AC8L || fail "set: exit $?"
run call "" || fail "clear: exit $?: $(cat "$tmp/err")"
[ "$(grep -c '^VARANNY_CALL=$' "$etc/varanny.env")" -eq 1 ] || fail "clear: not empty: $(grep VARANNY_CALL "$etc/varanny.env")"
cmp -s "$tmp/env.before" "$etc/varanny.env" || fail "clear: the file is not as it was"
ok "an empty argument clears the callsign"

for a in 'AC8L;reboot' '"AC8L"' '"' 'AC8L"' 'AC8L-16' 'AC8L-0' 'AC8L-07' 'AC8L-' 'AC8L--7' 'A' 'AB' 'ABCDEFG1' '12345' 'ABCDE' 'N0CALL' 'n0call-3' 'AC8L W1AW' 'AC8L,W1AW' 'AC8L&W1AW' '$(id)' '`id`' "AC8L'" 'AC8L\' 'AC8L#' 'AC8L=1' 'AC8L/P' 'AC8L.' $'AC8L\nVARANNY_PORT=1' $'AC8L\r' 'ÄC8L' '-7' 'AC8L-7-1'; do
  reset
  run call "$a"; rc=$?
  [ "$rc" -eq 2 ] || fail "refused '$a': exit $rc"
  [ -s "$tmp/err" ] || fail "refused '$a': no message"
  grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "refused '$a': changed things: $(calls)"
  cmp -s "$tmp/env.before" "$etc/varanny.env" || fail "refused '$a': the file changed"
done
ok "refused with exit 2, a message, nothing opened, the file untouched: shell, JSON and ini characters, a bad or missing SSID, too short or long, no letter or no digit, N0CALL, two callsigns, a newline"

for args in "" "call" "call AC8L W1AW" "set AC8L" "AC8L" "call= AC8L"; do
  reset
  # shellcheck disable=SC2086
  run $args; rc=$?
  [ "$rc" -eq 2 ] || fail "usage '$args': exit $rc"
  [ -s "$tmp/err" ] || fail "usage '$args': no message"
  grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "usage '$args': changed things: $(calls)"
  cmp -s "$tmp/env.before" "$etc/varanny.env" || fail "usage '$args': the file changed"
done
ok "no argument, two, another verb: exit 2, nothing changed"

reset link705-varanny
run call ac8l || fail "running: exit $?: $(cat "$tmp/err")"
w=$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1); r=$(grep -n -x 'systemctl restart link705-varanny' "$tmp/calls" | cut -d: -f1)
[ -n "$r" ] && [ -n "$w" ] && [ "$r" -gt "$w" ] || fail "running: not restarted after the card closed: $(calls)"
[ "$(grep -c 'systemctl restart' "$tmp/calls")" -eq 1 ] || fail "running: restarted more than once: $(calls)"
reset
run call ac8l || fail "stopped: exit $?"
grep -q -E 'systemctl (start|restart|stop) ' "$tmp/calls" && fail "stopped: Varanny was touched: $(calls)"
ok "a running Varanny is restarted once the card is read-only again; a stopped one is not started"

reset link705-varanny; : > "$tmp/restart-fails"
run call ac8l; rc=$?
[ "$rc" -eq 1 ] || fail "restart fails: exit $rc"
[ "$(key VARANNY_CALL)" = AC8L ] || fail "restart fails: not stored"
ok "a restart that fails: exit 1, the callsign stored"

reset; : > "$tmp/rw-fails"
run call ac8l; rc=$?
[ "$rc" -eq 1 ] || fail "card cannot be opened: exit $rc"
[ -s "$tmp/err" ] || fail "card cannot be opened: no message"
cmp -s "$tmp/env.before" "$etc/varanny.env" || fail "card cannot be opened: the file changed"
grep -q 'systemctl restart' "$tmp/calls" && fail "card cannot be opened: restarted: $(calls)"
ok "a card that cannot be opened: exit 1, nothing changed, no restart"

reset; : > "$tmp/radio-busy"
run call ac8l; rc=$?
[ "$rc" -eq 1 ] || fail "busy: exit $rc"
grep -q 'another action is in progress' "$tmp/err" || fail "busy: $(cat "$tmp/err")"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "busy: changed things: $(calls)"
ok "radio busy: exit 1, nothing changed"

reset; rm "$etc/varanny.env"
run call ac8l || fail "no file: exit $?: $(cat "$tmp/err")"
[ "$(key VARANNY_CALL)" = AC8L ] || fail "no file: not stored"
ok "without a settings file, one is made"
