#!/usr/bin/env bash
# Tests for deploy/helpers/bridge-name.sh (installed as bridge-name): the
# bridge's name, QFT8_BRIDGE_NAME, from the Main page. A made-up root under
# LINK705_ROOT, and fakes first on PATH that log each call, one argument per
# field, to $tmp/calls: mount, findmnt, flock, systemctl, sync.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/bridge-name.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; envfile="$root/etc/link705/qft8-bridge.env"
mkdir -p "$tmp/bin" "$tmp/lib" "$root/etc/link705"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"

log='{ printf "%s" "$0" | sed "s|.*/||"; for a in "$@"; do printf " [%s]" "$a"; done; echo; } >> "'"$tmp"'/calls"'
cat > "$tmp/bin/systemctl" <<EOF
#!/bin/sh
$log
echo "systemctl with the card \$(cat "$tmp/opts")" >> "$tmp/calls"
[ ! -e "$tmp/restart-fails" ] || exit 1
exit 0
EOF
# flock: descriptor 7 (qFT8's lock) is taken when $tmp/fetch-busy exists,
# descriptor 8 (the radio lock) when $tmp/radio-busy does.
cat > "$tmp/bin/flock" <<EOF
#!/bin/sh
$log
case "\$*" in *" 7") [ -e "$tmp/fetch-busy" ] && exit 1 ;; *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOF
cat > "$tmp/bin/mount" <<EOF
#!/bin/sh
$log
[ ! -e "$tmp/mount-fails" ] || exit 1
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOF
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
# chown: notes its arguments in $tmp/chown (not in calls), then does it.
real_chown=$(command -v chown)
printf '#!/bin/sh\necho "$*" >> "%s/chown"\nexec "%s" "$@"\n' "$tmp" "$real_chown" > "$tmp/bin/chown"
# mdns-name: logs its call and the card's state; fails when $tmp/mdns-fails exists.
cat > "$tmp/lib/mdns-name" <<EOF
#!/bin/sh
echo "mdns-name [\$*] with the card \$(cat "$tmp/opts")" >> "$tmp/calls"
[ ! -e "$tmp/mdns-fails" ] || { echo "mdns-name: avahi did not answer: no bus" >&2; exit 1; }
echo TX.local
EOF
# tailscale: logs its call and the card's state; fails when $tmp/ts-fails exists.
cat > "$tmp/lib/tailscale" <<EOF
#!/bin/sh
echo "tailscale [\$*] with the card \$(cat "$tmp/opts")" >> "$tmp/calls"
[ ! -e "$tmp/ts-fails" ] || { echo "tailscale: set-name: no answer" >&2; exit 1; }
exit 0
EOF
chmod 0755 "$tmp/bin/"* "$tmp/lib/mdns-name" "$tmp/lib/tailscale"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"

base='# Settings for qft8-bridge.service.
QFT8_TX_VOLUME=70

# Name qFT8 sees.
QFT8_BRIDGE_NAME=TX-500MP
QFT8_CAT_DEVICE=/dev/serial/by-id/usb-Radio
QFT8_RX_COMMAND=RX;
'
reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}/fetch-busy" "${tmp:?}/radio-busy" "${tmp:?}/restart-fails" \
    "${tmp:?}/mount-fails" "${tmp:?}/mdns-fails" "${tmp:?}/ts-fails" "${tmp:?}/out" "${tmp:?}/err" "${tmp:?}/chown"
  : > "$tmp/calls"; echo ro > "$tmp/opts"
  printf '%s' "$base" > "$envfile"; chmod 0644 "$envfile"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
# run <input> [args...]: the helper with <input> (printf format) on standard input.
run() {
  local input=$1; shift
  # shellcheck disable=SC2059
  (cd "$tmp" && printf -- "$input" | bash "$script" "$@" > "$tmp/out" 2> "$tmp/err"); rc=$?
}
same() { cmp -s "$envfile" <(printf '%s' "$1"); }
rule='bridge-name: a name is 1 to 32 letters, digits or - and starts and ends with a letter or a digit'
closed() { [ "$(cat "$tmp/opts")" = ro ] || fail "$1: the card was left writable"; }

# --- a change ---
reset
run 'Shack-2\n' set
[ "$rc" -eq 0 ] || fail "change: exit $rc: $(cat "$tmp/err")"
same "${base/QFT8_BRIDGE_NAME=TX-500MP/QFT8_BRIDGE_NAME=Shack-2}" || fail "change: the file is
$(cat "$envfile")"
[ "$(cat "$tmp/out")" = changed ] && [ ! -s "$tmp/err" ] || fail "change: printed $(cat "$tmp/out") $(cat "$tmp/err")"
want="flock [-n] [7]|flock [-n] [8]|flock [9]|mount [-o] [remount,rw] [/]|flock [9]|mount [-o] [remount,ro] [/]|mdns-name [--quick] with the card ro|tailscale [set-name] with the card ro|systemctl [try-restart] [qft8-bridge]|systemctl with the card ro|systemctl [try-restart] [link705-varanny]|systemctl with the card ro|"
[ "$(calls)" = "$want" ] || fail "change: calls were
$(calls)
not
$want"
[ "$(stat -c %a "$envfile" 2>/dev/null || stat -f %Lp "$envfile")" = 644 ] || fail "change: mode is not 0644"
owner=$(stat -c %u:%g "$envfile" 2>/dev/null || stat -f %u:%g "$envfile")
[[ "$(cat "$tmp/chown" 2>/dev/null)" =~ ^$owner\ $envfile\.[A-Za-z0-9]+$ ]] || fail "change: the new file was not given the old one's owner before the rename: $(cat "$tmp/chown" 2>/dev/null)"
closed change
ok "set: qFT8's lock, then the radio lock; the line replaced where it stands with the card open, the rest byte for byte, 0644, its owner kept (given to the new file before the rename); once the card is closed, mdns-name --quick once (its short waits: the page's request has 60 s), then the bridge and Varanny (whose modem goes by the card's name) try-restarted once each; prints changed"

reset; : > "$tmp/mdns-fails"
run 'Shack-2\n' set
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = changed ] || fail "mdns fails: exit $rc, printed $(cat "$tmp/out")"
grep -q -x -F "mdns-name: avahi did not answer: no bus" "$tmp/err" || fail "mdns fails: not said: $(cat "$tmp/err")"
grep -q "bridge-name: the name is saved, but the card" "$tmp/err" || fail "mdns fails: no sentence of its own: $(cat "$tmp/err")"
grep -q 'systemctl \[try-restart\]' "$tmp/calls" || fail "mdns fails: the bridge was not restarted"
ok "set: mdns-name failing is said on stderr and changes nothing else: exit 0, changed, the bridge restarted"

reset; : > "$tmp/ts-fails"
run 'Shack-2\n' set
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = changed ] || fail "tailscale fails: exit $rc, printed $(cat "$tmp/out")"
grep -q -x -F "tailscale: set-name: no answer" "$tmp/err" || fail "tailscale fails: its words are not shown: $(cat "$tmp/err")"
grep -q 'tailscale \[set-name\]' "$tmp/calls" || fail "tailscale fails: not called"
grep -q 'systemctl \[try-restart\]' "$tmp/calls" || fail "tailscale fails: the bridge was not restarted"
same "${base/QFT8_BRIDGE_NAME=TX-500MP/QFT8_BRIDGE_NAME=Shack-2}" || fail "tailscale fails: the name was not saved"
closed "tailscale fails"
ok "set: tailscale set-name is called once after the name is saved, with the card closed; its failure changes nothing: exit 0, changed, the bridge restarted"

# A bridge that is off stays off: try-restart is what leaves it off, so the
# helper never starts it and never asks for a plain restart.
grep -q -E 'systemctl \[(start|restart)\]' "$tmp/calls" && fail "change: the bridge was started or restarted outright"
ok "set: only try-restart is asked for, so a running bridge restarts (its unit returns the radio to receive) and one that is off stays off"

reset; : > "$tmp/restart-fails"
run 'Shack-2\n' set
[ "$rc" -eq 1 ] || fail "restart fails: exit $rc"
grep -q -x -F 'bridge-name: the name is saved, but the bridge could not be restarted' "$tmp/err" || fail "restart fails: $(cat "$tmp/err")"
same "${base/QFT8_BRIDGE_NAME=TX-500MP/QFT8_BRIDGE_NAME=Shack-2}" || fail "restart fails: the name was not saved"
closed "restart fails"
ok "set: a restart that fails is said, as tx-level says it; the name stays saved"

# --- unchanged ---
reset
run 'TX-500MP\n' set
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = unchanged ] || fail "unchanged: exit $rc, printed $(cat "$tmp/out")"
same "$base" || fail "unchanged: the file changed"
grep -q -E '^(mount|systemctl|mdns-name|tailscale)' "$tmp/calls" && fail "unchanged: did something: $(calls)"
ok "set: the name the file holds already: unchanged, nothing written, the card not opened, the bridge not restarted"

# --- the empty line: back to the card's own name ---
reset
run '\n' set
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = changed ] || fail "empty: exit $rc: $(cat "$tmp/err")"
same "${base/QFT8_BRIDGE_NAME=TX-500MP/QFT8_BRIDGE_NAME=}" || fail "empty: the file is $(cat "$envfile")"
grep -q 'systemctl \[try-restart\]' "$tmp/calls" || fail "empty: no restart"
ok "set: an empty line empties the key (the card's own name) and restarts a running bridge"

reset; printf 'QFT8_TX_VOLUME=70\n' > "$envfile"
run '\n' set
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = unchanged ] || fail "empty, no key: exit $rc, printed $(cat "$tmp/out")"
[ "$(cat "$envfile")" = QFT8_TX_VOLUME=70 ] || fail "empty, no key: the file changed"
ok "set: an empty line on a file without the key: unchanged (both mean the card's own name)"

# --- a file without the key; a file without a final line break ---
reset; printf 'QFT8_TX_VOLUME=70\nQFT8_CAT_DEVICE=\n' > "$envfile"
run 'Shack\n' set
[ "$rc" -eq 0 ] || fail "no key: exit $rc"
cmp -s "$envfile" <(printf 'QFT8_TX_VOLUME=70\nQFT8_CAT_DEVICE=\nQFT8_BRIDGE_NAME=Shack\n') || fail "no key: $(od -c "$envfile")"
ok "set: a file without the key gets it at the end"

reset; printf 'QFT8_TX_VOLUME=70\nQFT8_SPEAKER_LEVEL=100%%' > "$envfile"
run 'Shack\n' set
[ "$rc" -eq 0 ] || fail "no final line break: exit $rc"
cmp -s "$envfile" <(printf 'QFT8_TX_VOLUME=70\nQFT8_SPEAKER_LEVEL=100%%\nQFT8_BRIDGE_NAME=Shack\n') || fail "no final line break: $(od -c "$envfile")"
ok "set: a file without a final line break keeps its last line and gets the key on a line of its own"

reset; printf 'QFT8_BRIDGE_NAME=Old\n# QFT8_BRIDGE_NAME=comment\nQFT8_BRIDGE_NAME=Older' > "$envfile"
run 'Shack\n' set
cmp -s "$envfile" <(printf 'QFT8_BRIDGE_NAME=Shack\n# QFT8_BRIDGE_NAME=comment\nQFT8_BRIDGE_NAME=Shack') || fail "two lines: $(od -c "$envfile")"
ok "set: every line of the key is replaced where it stands; comments and a missing final line break are left as they are"

reset
run 'No-final-line-break' set
[ "$rc" -eq 0 ] && same "${base/QFT8_BRIDGE_NAME=TX-500MP/QFT8_BRIDGE_NAME=No-final-line-break}" || fail "input without a line break: exit $rc: $(cat "$tmp/err")"
ok "set: a name without a line break after it is taken"

long32=$(printf 'B%.0s' {1..32})
for n in a A-1 9 a--b link705-2 "$long32"; do
  reset
  run "$n\\n" set
  [ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = changed ] || fail "accepted $n: exit $rc: $(cat "$tmp/err")"
  same "${base/QFT8_BRIDGE_NAME=TX-500MP/QFT8_BRIDGE_NAME=$n}" || fail "accepted $n: the file is $(cat "$envfile")"
done
reset; printf 'QFT8_BRIDGE_NAME=old_name.1\n' > "$envfile"
run 'TX-500MP\n' set
[ "$rc" -eq 0 ] && [ "$(cat "$envfile")" = QFT8_BRIDGE_NAME=TX-500MP ] || fail "old name with _: exit $rc: $(cat "$envfile")"
ok "set: a, A-1, 9, a--b, link705-2 and 32 letters are taken; a name set earlier outside the rule (old_name.1) is simply replaced"

# --- refusals ---
for input in "$(printf 'a%.0s' {1..33})\\n" '-start\n' '.start\n' '_start\n' 'a_b\n' 'a.b\n' '-ab\n' 'ab-\n' 'end.\n' 'Shack radio\n' 'name!\n' 'tx/500\n' \
    '\303\251t\303\251\n' 'abc\200\n' 'two\nlines\n' 'one\n\n' 'tab\there\n' ' lead\n' 'trail \n' 'cr\r\n' 'nul\000x\n' \
    "$(printf 'a%.0s' {1..80})" 'x=y\n' '$(id)\n'; do
  reset
  run "$input" set
  [ "$rc" -eq 2 ] || fail "refused $input: exit $rc"
  [ "$(cat "$tmp/err")" = "$rule" ] || fail "refused $input: stderr $(cat "$tmp/err")"
  [ ! -s "$tmp/out" ] || fail "refused $input: printed $(cat "$tmp/out")"
  same "$base" || fail "refused $input: the file changed"
  [ ! -s "$tmp/calls" ] || fail "refused $input: did something: $(calls)"
done
ok "set: 33 characters, a first or last character that is not a letter or digit, _ or ., a space, other characters, bytes that are not ASCII, two lines, a NUL: exit 2 with the rule, the file byte for byte, nothing locked, opened or restarted"

for args in '' 'show' 'set extra' 'set TX-500MP'; do
  reset
  # shellcheck disable=SC2086
  run 'Shack\n' $args
  [ "$rc" -eq 2 ] || fail "usage '$args': exit $rc"
  same "$base" && [ ! -s "$tmp/calls" ] || fail "usage '$args': did something"
done
reset; run '' set
[ "$rc" -eq 2 ] && same "$base" && [ ! -s "$tmp/calls" ] || fail "no input: exit $rc"
ok "set only, with no argument (the name is never on the command line), and something on standard input: otherwise exit 2, nothing done"

# --- locks ---
reset; : > "$tmp/fetch-busy"
run 'Shack\n' set
[ "$rc" -eq 1 ] || fail "fetch lock: exit $rc"
grep -q -x -F 'bridge-name: another action is in progress; try again in a moment' "$tmp/err" || fail "fetch lock: $(cat "$tmp/err")"
same "$base" || fail "fetch lock: the file changed"
grep -q -E '^(mount|systemctl)|\[8\]' "$tmp/calls" && fail "fetch lock: did something: $(calls)"
ok "set: refused (exit 1) while qFT8 is being installed or removed (its lock held): nothing written"

reset; : > "$tmp/radio-busy"
run 'Shack\n' set
[ "$rc" -eq 1 ] || fail "radio lock: exit $rc"
grep -q -x -F 'bridge-name: another action is in progress; try again in a moment' "$tmp/err" || fail "radio lock: $(cat "$tmp/err")"
same "$base" || fail "radio lock: the file changed"
grep -q -E '^(mount|systemctl|mdns-name)' "$tmp/calls" && fail "radio lock: did something: $(calls)"
ok "set: refused (exit 1) while another radio action runs: nothing written"

# --- the card closed on every way out ---
reset; rm -f "$envfile"
run 'Shack\n' set
[ "$rc" -eq 1 ] && grep -q 'is missing' "$tmp/err" || fail "no file: exit $rc: $(cat "$tmp/err")"
grep -q '^mount' "$tmp/calls" && fail "no file: the card was opened"
ok "set: no settings file: exit 1, the card not opened"

if [ "$(id -u)" -eq 0 ]; then
  echo "ok - skipped: a write that fails (root can write into a read-only directory)"
else
  reset; chmod 0555 "$root/etc/link705"
  run 'Shack\n' set
  chmod 0755 "$root/etc/link705"
  [ "$rc" -eq 1 ] || fail "write fails: exit $rc"
  grep -q -x -F 'bridge-name: the name could not be saved' "$tmp/err" || fail "write fails: $(cat "$tmp/err")"
  same "$base" || fail "write fails: the file changed"
  grep -q -E '^(systemctl|mdns-name)' "$tmp/calls" && fail "write fails: the bridge was restarted"
  closed "write fails"
  [ "$(tr -d '\n' < "$tmp/calls" | grep -o 'remount,ro' | wc -l | tr -d ' ')" = 1 ] || fail "write fails: the card was not closed once: $(calls)"
  ok "set: a write that fails: exit 1, the file as it was, the card closed once, no restart"
fi

reset; : > "$tmp/mount-fails"
run 'Shack\n' set
[ "$rc" -eq 1 ] && same "$base" || fail "open fails: exit $rc"
grep -q -E '^(systemctl|mdns-name)' "$tmp/calls" && fail "open fails: the bridge was restarted"
ok "set: a card that cannot be opened: exit 1, nothing written, no restart"

# A TERM while the card is open: the EXIT trap still closes it.
reset
cat > "$tmp/bin/sync" <<EOF
#!/bin/sh
[ "\$(cat "$tmp/opts")" = rw ] && [ -e "$tmp/term-me" ] && { rm -f "$tmp/term-me"; kill -TERM "\$(cat "$tmp/helper-pid")" 2>/dev/null; sleep 1; }
exit 0
EOF
chmod 0755 "$tmp/bin/sync"; : > "$tmp/term-me"
(cd "$tmp" && printf 'Shack\n' | bash -c 'echo $$ > "'"$tmp"'/helper-pid"; exec bash "$0" set' "$script" > "$tmp/out" 2> "$tmp/err"); rc=$?
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
[ ! -e "$tmp/term-me" ] || fail "term: the TERM was never sent"
grep -q 'remount,rw' "$tmp/calls" || fail "term: the card was never opened"
[ "$rc" -ne 0 ] || fail "term: exit 0"
closed term
grep -q -E '^(systemctl|mdns-name)' "$tmp/calls" && fail "term: the bridge was restarted"
ok "set: killed with TERM while the card is open: the card is closed all the same, no restart"

# --- nothing else is touched or said ---
reset; printf '%s' "${base}QFT8_SECRET_LOOKING=hunter2\n" > "$envfile"
run 'Shack\n' set
grep -q -e hunter2 -e RX\; -e usb-Radio "$tmp/out" "$tmp/err" && fail "printed another key's value"
grep -q -i -e tty -e serial -e benchprobe -e password "$tmp/calls" && fail "touched a port or the password: $(calls)"
grep -q -E 'ttyUSB|/dev/serial|benchprobe|bridge-password|\.qft8-bridge' "$script" && fail "the helper names a serial port or the password"
ok "set: no serial port, no password, no other key's value printed"

# --- the card's own name: deploy/bridge-name-default.sh (bridge-name-default) ---
# link705, the same on every card: it reads no serial number and no file.
own="$repo/deploy/bridge-name-default.sh"
droot="$tmp/own-root"; mkdir -p "$droot/sys/firmware/devicetree/base" "$droot/proc"
out=$(env -i PATH="$PATH" LINK705_ROOT="$droot" bash "$own"); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = link705 ] || fail "own name, no serial files: exit $rc, printed '$out'"
printf '0000000012ab34cd\0' > "$droot/sys/firmware/devicetree/base/serial-number"
printf 'processor\t: 0\nSerial\t\t: 00000000deadbeef\n' > "$droot/proc/cpuinfo"
out=$(env -i PATH="$PATH" LINK705_ROOT="$droot" bash "$own"); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = link705 ] || fail "own name, a made-up serial: exit $rc, printed '$out'"
rm -f "$droot/sys/firmware/devicetree/base/serial-number"; rm -rf "$droot/proc/cpuinfo"; mkdir "$droot/proc/cpuinfo"
out=$(env -i PATH="$PATH" LINK705_ROOT="$droot" bash "$own"); rc=$?
[ "$rc" -eq 0 ] && [ "$out" = link705 ] || fail "own name, an unreadable /proc/cpuinfo: exit $rc, printed '$out'"
printf 'link705\n' > "$tmp/want-own"; bash "$own" > "$tmp/got-own"
cmp -s "$tmp/want-own" "$tmp/got-own" || fail "own name: not exactly link705 and a line feed"
ok "bridge-name-default prints exactly link705 and a line feed, exit 0, with no serial files, a made-up serial and an unreadable /proc/cpuinfo"

# --- no numbered name is left in what is published or installed ---
stale=$(cd "$repo" && grep -rn -I -i -E "qFT8-bridge-([0-9]|N)|from the board's serial|four digits" deploy web/link705web scripts/install-card.sh docs/pi-setup.md docs/development.md README.md Makefile 2>/dev/null)
[ -z "$stale" ] || fail "a numbered bridge name is still in the texts: $stale"
ok "no file under deploy/, web/link705web/, scripts/install-card.sh, docs/pi-setup.md, docs/development.md, README.md or Makefile names a numbered qFT8-bridge-NNNN or says the name comes from the board's serial"
