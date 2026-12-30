#!/usr/bin/env bash
# Tests for deploy/helpers/set-mode.sh and power.sh: which service runs, and
# that the card is open while the unit links are changed.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
fake() { printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
# systemctl logs; "reset-failed" fails as systemd does for a unit it has not
# loaded when $tmp/rf-fails exists.
fake systemctl 'case "$1" in reset-failed) [ -e '"$tmp"'/rf-fails ] && { echo "Failed to reset failed state of unit $2.service: Unit $2.service not loaded." >&2; exit 1; } ;; esac; exit 0'
fake sync
# systemd-run fails when $tmp/sdrun-fails exists.
fake systemd-run '[ -e '"$tmp"'/sdrun-fails ] && exit 1; exit 0'
# flock logs; for descriptor 8 (the radio lock) it says "taken" when $tmp/radio-busy exists.
fake flock 'case "$*" in *" 8") [ -e '"$tmp"'/radio-busy ] && exit 1 ;; esac; exit 0'
fake mount '[ -e '"$tmp"'/mount-slow ] && case "$*" in *remount,rw*) trap "" TERM; sleep 2 ;; esac; case "$*" in *remount,rw*) echo rw > '"$tmp"'/opts ;; *remount,ro*) [ -e '"$tmp"'/ro-fails ] && exit 1; echo ro > '"$tmp"'/opts ;; esac'
fake findmnt "cat $tmp/opts"
printf '#!/bin/sh\necho "bridge-precheck" >> "%s/calls"\nif [ -e "%s/precheck-fails" ]; then echo "bridge-precheck: no CAT device" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/bridge-precheck"
# The return to receive after a stop goes through card-lib's radio_rx:
# timeout and runuser pass the command on; bridge-radio logs itself with the
# RX command it was given.
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$tmp/bin/timeout"
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$tmp/bin/runuser"
printf '#!/bin/sh\necho "bridge-radio $* $QFT8_RX_COMMAND" >> "%s/calls"\n' "$tmp" > "$tmp/lib/bridge-radio"
printf '#!/bin/sh\necho "tci-precheck" >> "%s/calls"\nif [ -e "%s/tci-precheck-fails" ]; then echo "tci-precheck: no radio chosen for TCI" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/tci-precheck"
# radio logs its arguments and the two held variables; exit code from $tmp/detect-rc (default 0).
printf '#!/bin/sh\necho "radio $* radio=$LINK705_RADIO_HELD card=$LINK705_CARD_HELD" >> "%s/calls"\nexit $(cat "%s/detect-rc" 2>/dev/null || echo 0)\n' "$tmp" "$tmp" > "$tmp/lib/radio"
# tci-announce logs with the held variable; it fails when $tmp/announce-fails exists.
printf '#!/bin/sh\necho "tci-announce $1 card=$LINK705_CARD_HELD" >> "%s/calls"\nif [ -e "%s/announce-fails" ]; then echo "tci-announce: could not write the file" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/tci-announce"
printf '#!/bin/sh\necho "varanny-precheck" >> "%s/calls"\nif [ -e "%s/varanny-precheck-fails" ]; then echo "varanny-precheck: Varanny is not installed" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/varanny-precheck"
printf '#!/bin/sh\necho "hamlib-precheck" >> "%s/calls"\nif [ -e "%s/hamlib-precheck-fails" ]; then echo "hamlib-precheck: the second Hamlib is not installed" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/hamlib-precheck"
# hamlib-announce as tci-announce; it fails when $tmp/hamlib-announce-fails exists.
printf '#!/bin/sh\necho "hamlib-announce $1 card=$LINK705_CARD_HELD" >> "%s/calls"\nif [ -e "%s/hamlib-announce-fails" ]; then echo "hamlib-announce: could not write the file" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/hamlib-announce"
chmod 0755 "$tmp/bin/"* "$tmp/lib/hamlib-precheck" "$tmp/lib/hamlib-announce" "$tmp/lib/varanny-precheck" "$tmp/lib/bridge-precheck" "$tmp/lib/bridge-radio" "$tmp/lib/tci-precheck" "$tmp/lib/radio" "$tmp/lib/tci-announce"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"
reset() { rm -rf "$tmp/run" "$tmp/calls" "$tmp/precheck-fails" "$tmp/tci-precheck-fails" "$tmp/varanny-precheck-fails" "$tmp/hamlib-precheck-fails" "$tmp/hamlib-announce-fails" "$tmp/detect-rc" "$tmp/announce-fails" "$tmp/radio-busy" "$tmp/mount-slow" "$tmp/rf-fails" "$tmp/ro-fails" "$tmp/sdrun-fails"; : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"; }
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$repo/deploy/helpers/$1.sh" "${@:2}" >"$tmp/out" 2>"$tmp/err"; }

reset
run set-mode bridge || fail "bridge: exit $?: $(cat "$tmp/err")"
want='flock -n 8|bridge-precheck|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now link705d|systemctl disable --now link705-varanny|systemctl disable --now link705-hamlib|systemctl disable --now link705-tci|tci-announce off card=1|hamlib-announce off card=1|systemctl enable qft8-bridge|flock 9|sync |mount -o remount,ro /|systemctl reset-failed qft8-bridge|systemctl restart qft8-bridge|'
[ "$(calls)" = "$want" ] || fail "bridge: calls were: $(calls)"
ok "bridge: radio lock, precheck, card open only for link705d, Varanny, Hamlib Streaming and TCI off and the bridge enabled, then closed, then the bridge started"

reset
run set-mode emulator || fail "emulator: exit $?"
want='flock -n 8|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now qft8-bridge|systemctl disable --now link705-varanny|systemctl disable --now link705-hamlib|systemctl disable --now link705-tci|tci-announce off card=1|hamlib-announce off card=1|systemctl enable link705d|flock 9|sync |mount -o remount,ro /|systemctl reset-failed link705d|systemctl start link705d|'
[ "$(calls)" = "$want" ] || fail "emulator: calls were: $(calls)"
ok "emulator: card open only for the bridge, Varanny, Hamlib Streaming and TCI off and link705d enabled, then closed, then link705d started"

reset
run set-mode standby || fail "standby: exit $?"
want='flock -n 8|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now qft8-bridge|systemctl disable --now link705d|systemctl disable --now link705-varanny|systemctl disable --now link705-hamlib|systemctl disable --now link705-tci|tci-announce off card=1|hamlib-announce off card=1|flock 9|sync |mount -o remount,ro /|'
[ "$(calls)" = "$want" ] || fail "standby: calls were: $(calls)"
ok "standby: all five off with the card open, then closed"

reset
run set-mode tci || fail "tci: exit $?: $(cat "$tmp/err")"
want='flock -n 8|tci-precheck|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now qft8-bridge|systemctl disable --now link705d|systemctl disable --now link705-varanny|systemctl disable --now link705-hamlib|systemctl stop link705-tci|radio detect --if-none radio=1 card=1|systemctl enable link705-tci|tci-announce on card=1|hamlib-announce off card=1|flock 9|sync |mount -o remount,ro /|systemctl reset-failed link705-tci|systemctl restart link705-tci|'
[ "$(calls)" = "$want" ] || fail "tci: calls were: $(calls)"
ok "tci: radio lock, its precheck, card open only for the bridge, link705d, Varanny and Hamlib Streaming off, detection with both locks held, TCI enabled, then closed, then TCI started"

# A running TCI server is stopped before detection (it holds the ports).
reset
run set-mode tci || fail "tci, stop before detect: exit $?: $(cat "$tmp/err")"
stop=$(grep -n -x 'systemctl stop link705-tci' "$tmp/calls" | cut -d: -f1)
det=$(grep -n '^radio detect' "$tmp/calls" | cut -d: -f1)
[ -n "$stop" ] && [ -n "$det" ] && [ "$stop" -lt "$det" ] || fail "tci, stop before detect: calls were: $(calls)"
ok "tci: link705-tci is stopped before detection runs"

# Detection exit 3 (no radio found) goes on; any other failure stops the change.
reset; echo 3 > "$tmp/detect-rc"
run set-mode tci || fail "tci, detect exit 3: exit $?: $(cat "$tmp/err")"
grep -q -x 'systemctl enable link705-tci' "$tmp/calls" || fail "tci, detect exit 3: not enabled: $(calls)"
grep -q -x 'systemctl restart link705-tci' "$tmp/calls" || fail "tci, detect exit 3: not started: $(calls)"
reset; echo 1 > "$tmp/detect-rc"
run set-mode tci; rc=$?
[ "$rc" -eq 1 ] || fail "tci, detect exit 1: exit $rc"
grep -q 'enable link705-tci' "$tmp/calls" && fail "tci, detect exit 1: enabled: $(calls)"
grep -q 'restart link705-tci' "$tmp/calls" && fail "tci, detect exit 1: started: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "tci, detect exit 1: card left writable"
ok "tci: detection exit 3 (no radio) still enables and starts TCI; exit 1 fails the change without enabling"

# The TCI server's announcement on the network: written once TCI is enabled,
# taken away by every other mode after the radio's return to receive, always
# inside set-mode's own open of the card; a failure is said and stops nothing.
reset
run set-mode tci || fail "announce, tci: exit $?: $(cat "$tmp/err")"
en=$(grep -n -x 'systemctl enable link705-tci' "$tmp/calls" | cut -d: -f1)
an=$(grep -n -x 'tci-announce on card=1' "$tmp/calls" | cut -d: -f1)
ro=$(grep -n -x 'mount -o remount,ro /' "$tmp/calls" | cut -d: -f1)
[ -n "$en" ] && [ -n "$an" ] && [ "$en" -lt "$an" ] && [ "$an" -lt "$ro" ] || fail "announce, tci: calls were: $(calls)"
grep -q 'tci-announce off' "$tmp/calls" && fail "announce, tci: taken away: $(calls)"
for m in bridge emulator varanny hamlib standby; do
  reset
  run set-mode "$m" || fail "announce, $m: exit $?: $(cat "$tmp/err")"
  [ "$(grep -c -x 'tci-announce off card=1' "$tmp/calls")" = 1 ] || fail "announce, $m: not taken away once: $(calls)"
  grep -q 'tci-announce on' "$tmp/calls" && fail "announce, $m: written: $(calls)"
  an=$(grep -n -x 'tci-announce off card=1' "$tmp/calls" | cut -d: -f1)
  rw=$(grep -n -x 'mount -o remount,rw /' "$tmp/calls" | cut -d: -f1)
  ro=$(grep -n -x 'mount -o remount,ro /' "$tmp/calls" | cut -d: -f1)
  [ "$rw" -lt "$an" ] && [ "$an" -lt "$ro" ] || fail "announce, $m: not while the card is open: $(calls)"
done
for m in tci standby; do
  reset; : > "$tmp/announce-fails"
  run set-mode "$m" || fail "announce fails, $m: exit $?: $(cat "$tmp/err")"
  grep -q "set-mode: the TCI server's announcement on the network could not be switched" "$tmp/err" || fail "announce fails, $m: not said: $(cat "$tmp/err")"
  [ "$(cat "$tmp/opts")" = ro ] || fail "announce fails, $m: card left writable"
done
grep -q -x 'systemctl restart link705-tci' "$tmp/calls" && fail "announce fails, standby: TCI started: $(calls)"
reset; : > "$tmp/announce-fails"
run set-mode tci || fail "announce fails, tci: exit $?"
grep -q -x 'systemctl restart link705-tci' "$tmp/calls" || fail "announce fails, tci: TCI not started: $(calls)"
ok "the TCI server is announced once TCI is enabled and the announcement is taken away by bridge, emulator, varanny, hamlib and standby, with the card open; a failure is said and the mode change goes on"

# TCIBridge chosen on the TCI tab (the drop-in is in place): its own check in
# place of the card's precheck; the radio is the card's saved one, looked for as ever.
dropin="$tmp/root/etc/systemd/system/link705-tci.service.d/tcibridge.conf"
printf '#!/bin/sh\necho "tcibridge-run $*" >> "%s/calls"\nif [ -e "%s/tcibridge-check-fails" ]; then echo "tcibridge-run: TCIBridge is not installed: install it on the TCI tab, or choose Link705 there" >&2; exit 1; fi\n' "$tmp" "$tmp" > "$tmp/lib/tcibridge-run"
chmod 0755 "$tmp/lib/tcibridge-run"
reset; mkdir -p "$(dirname "$dropin")"; : > "$dropin"
run set-mode tci || fail "tci, TCIBridge chosen: exit $?: $(cat "$tmp/err")"
want='flock -n 8|tcibridge-run check|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now qft8-bridge|systemctl disable --now link705d|systemctl disable --now link705-varanny|systemctl disable --now link705-hamlib|systemctl stop link705-tci|radio detect --if-none radio=1 card=1|systemctl enable link705-tci|tci-announce on card=1|hamlib-announce off card=1|flock 9|sync |mount -o remount,ro /|systemctl reset-failed link705-tci|systemctl restart link705-tci|'
[ "$(calls)" = "$want" ] || fail "tci, TCIBridge chosen: calls were: $(calls)"
reset; mkdir -p "$(dirname "$dropin")"; : > "$dropin"; echo 3 > "$tmp/detect-rc"
run set-mode tci || fail "tci, TCIBridge chosen, detect exit 3: exit $?: $(cat "$tmp/err")"
grep -q -x 'systemctl restart link705-tci' "$tmp/calls" || fail "tci, TCIBridge chosen, detect exit 3: not started: $(calls)"
reset; mkdir -p "$(dirname "$dropin")"; : > "$dropin"; echo 1 > "$tmp/detect-rc"
run set-mode tci; rc=$?
[ "$rc" -eq 1 ] || fail "tci, TCIBridge chosen, detect exit 1: exit $rc"
grep -q 'enable link705-tci' "$tmp/calls" && fail "tci, TCIBridge chosen, detect exit 1: enabled: $(calls)"
ok "tci with TCIBridge chosen: its own check, no precheck of the card's server; the radio is looked for and the rest is as ever"

reset; mkdir -p "$(dirname "$dropin")"; : > "$dropin"; : > "$tmp/tcibridge-check-fails"
run set-mode tci; rc=$?
[ "$rc" -eq 1 ] || fail "tci, TCIBridge chosen but not installed: exit $rc"
grep -q 'TCIBridge is not installed' "$tmp/err" || fail "tci, TCIBridge not installed: its message is not on stderr: $(cat "$tmp/err")"
grep -q -x 'set-mode: TCIBridge cannot be started; nothing was changed' "$tmp/err" || fail "tci, TCIBridge not installed: $(cat "$tmp/err")"
grep -q -E '^(systemctl|mount)' "$tmp/calls" && fail "tci, TCIBridge not installed: changed things: $(calls)"
rm -rf "$tmp/root/etc/systemd" "$tmp/tcibridge-check-fails"
ok "tci with TCIBridge chosen but not installed: exit 1, said, nothing changed"

# A link in the drop-in's place is not the choice.
reset; mkdir -p "$(dirname "$dropin")"; ln -s /nonexistent "$dropin"
run set-mode tci || fail "tci, a link for the drop-in: exit $?"
grep -q '^tcibridge-run' "$tmp/calls" && fail "tci, a link for the drop-in: taken for the choice: $(calls)"
grep -q '^radio detect' "$tmp/calls" || fail "tci, a link for the drop-in: no detection: $(calls)"
rm -rf "$tmp/root/etc/systemd"
ok "tci without the drop-in (or with a link in its place) is the card's own server, as before"

reset; : > "$tmp/tci-precheck-fails"
run set-mode tci; rc=$?
[ "$rc" -eq 1 ] || fail "tci precheck refusal: exit $rc"
grep -q 'no radio chosen for TCI' "$tmp/err" || fail "tci precheck message not on stderr: $(cat "$tmp/err")"
grep -q -E '^(systemctl|mount)' "$tmp/calls" && fail "tci precheck refusal changed things: $(calls)"
ok "tci precheck refuses: exit 1, message on stderr, nothing changed"

reset
run set-mode varanny || fail "varanny: exit $?: $(cat "$tmp/err")"
want='flock -n 8|varanny-precheck|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now qft8-bridge|systemctl disable --now link705d|systemctl disable --now link705-tci|systemctl disable --now link705-hamlib|systemctl stop link705-varanny|radio detect --if-none radio=1 card=1|tci-announce off card=1|hamlib-announce off card=1|systemctl enable link705-varanny|flock 9|sync |mount -o remount,ro /|systemctl reset-failed link705-varanny|systemctl restart link705-varanny|'
[ "$(calls)" = "$want" ] || fail "varanny: calls were: $(calls)"
ok "varanny: radio lock, its precheck, card open only for the other four off, Varanny stopped, detection with both locks held, Varanny enabled, then closed, then Varanny started"

# Detection exit 3 (no radio found) goes on; any other failure stops the change.
reset; echo 3 > "$tmp/detect-rc"
run set-mode varanny || fail "varanny, detect exit 3: exit $?: $(cat "$tmp/err")"
grep -q -x 'systemctl enable link705-varanny' "$tmp/calls" || fail "varanny, detect exit 3: not enabled: $(calls)"
grep -q -x 'systemctl restart link705-varanny' "$tmp/calls" || fail "varanny, detect exit 3: not started: $(calls)"
reset; echo 1 > "$tmp/detect-rc"
run set-mode varanny; rc=$?
[ "$rc" -eq 1 ] || fail "varanny, detect exit 1: exit $rc"
grep -q 'enable link705-varanny' "$tmp/calls" && fail "varanny, detect exit 1: enabled: $(calls)"
grep -q 'restart link705-varanny' "$tmp/calls" && fail "varanny, detect exit 1: started: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "varanny, detect exit 1: card left writable"
ok "varanny: detection exit 3 (no radio) still enables and starts Varanny; exit 1 fails the change without enabling"

reset; : > "$tmp/varanny-precheck-fails"
run set-mode varanny; rc=$?
[ "$rc" -eq 1 ] || fail "varanny precheck refusal: exit $rc"
grep -q 'Varanny is not installed' "$tmp/err" || fail "varanny precheck message not on stderr: $(cat "$tmp/err")"
grep -q 'nothing was changed' "$tmp/err" || fail "varanny precheck: no 'nothing was changed': $(cat "$tmp/err")"
grep -q -E '^(systemctl|mount)' "$tmp/calls" && fail "varanny precheck refusal changed things: $(calls)"
ok "varanny precheck refuses: exit 1, message and 'nothing was changed' on stderr, no systemctl"

for m in bridge emulator tci hamlib standby; do
  reset
  run set-mode "$m" || fail "$m turns Varanny off: exit $?"
  grep -q -x 'systemctl disable --now link705-varanny' "$tmp/calls" || fail "$m does not disable Varanny: $(calls)"
done
reset
run set-mode bridge
grep -q -E '^(varanny-precheck|radio )' "$tmp/calls" && fail "bridge ran a Varanny check: $(calls)"
grep -q 'link705-varanny' "$tmp/err" && fail "a Varanny message in bridge"
ok "bridge, emulator, tci, hamlib and standby each also disable --now link705-varanny"

reset
run set-mode hamlib || fail "hamlib: exit $?: $(cat "$tmp/err")"
want='flock -n 8|hamlib-precheck|flock 9|findmnt -no OPTIONS /|mount -o remount,rw /|systemctl disable --now qft8-bridge|systemctl disable --now link705d|systemctl disable --now link705-tci|systemctl disable --now link705-varanny|systemctl stop link705-hamlib|radio detect --if-none radio=1 card=1|tci-announce off card=1|systemctl enable link705-hamlib|hamlib-announce on card=1|flock 9|sync |mount -o remount,ro /|systemctl reset-failed link705-hamlib|systemctl restart link705-hamlib|'
[ "$(calls)" = "$want" ] || fail "hamlib: calls were: $(calls)"
ok "hamlib: radio lock, its precheck, card open only for the other four off, Hamlib Streaming stopped, detection with both locks held, the TCI announcement taken away, Hamlib Streaming enabled and announced, then closed, then Hamlib Streaming started"

# Detection exit 3 (no radio found) goes on; any other failure stops the change.
reset; echo 3 > "$tmp/detect-rc"
run set-mode hamlib || fail "hamlib, detect exit 3: exit $?: $(cat "$tmp/err")"
grep -q -x 'systemctl enable link705-hamlib' "$tmp/calls" || fail "hamlib, detect exit 3: not enabled: $(calls)"
grep -q -x 'systemctl restart link705-hamlib' "$tmp/calls" || fail "hamlib, detect exit 3: not started: $(calls)"
reset; echo 1 > "$tmp/detect-rc"
run set-mode hamlib; rc=$?
[ "$rc" -eq 1 ] || fail "hamlib, detect exit 1: exit $rc"
grep -q -E '(enable|restart) link705-hamlib|hamlib-announce on' "$tmp/calls" && fail "hamlib, detect exit 1: enabled, started or announced: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "hamlib, detect exit 1: card left writable"
ok "hamlib: detection exit 3 (no radio) still enables and starts Hamlib Streaming; exit 1 fails the change without enabling"

reset; : > "$tmp/hamlib-precheck-fails"
run set-mode hamlib; rc=$?
[ "$rc" -eq 1 ] || fail "hamlib precheck refusal: exit $rc"
grep -q 'the second Hamlib is not installed' "$tmp/err" || fail "hamlib precheck message not on stderr: $(cat "$tmp/err")"
grep -q -x 'set-mode: Hamlib Streaming cannot be started; nothing was changed' "$tmp/err" || fail "hamlib precheck: $(cat "$tmp/err")"
grep -q -E '^(systemctl|mount)' "$tmp/calls" && fail "hamlib precheck refusal changed things: $(calls)"
ok "hamlib precheck refuses: exit 1, message and 'nothing was changed' on stderr, no systemctl"

# Every other mode switches Hamlib Streaming off and takes its announcement
# away, with the card open; a failure of the announcer stops no change.
for m in bridge emulator tci varanny standby; do
  reset
  run set-mode "$m" || fail "$m turns Hamlib Streaming off: exit $?"
  grep -q -x 'systemctl disable --now link705-hamlib' "$tmp/calls" || fail "$m does not disable Hamlib Streaming: $(calls)"
  [ "$(grep '^hamlib-' "$tmp/calls")" = 'hamlib-announce off card=1' ] || fail "$m: the announcement is not taken away once, or a check was run: $(calls)"
  an=$(grep -n -x 'hamlib-announce off card=1' "$tmp/calls" | cut -d: -f1)
  ro=$(grep -n -x 'mount -o remount,ro /' "$tmp/calls" | cut -d: -f1)
  [ "$an" -lt "$ro" ] || fail "$m: Hamlib Streaming's announcement not taken away while the card is open: $(calls)"
done
for m in bridge emulator tci varanny hamlib standby; do
  reset; : > "$tmp/hamlib-announce-fails"
  run set-mode "$m" || fail "hamlib-announce fails, $m: exit $?: $(cat "$tmp/err")"
  way=off; [ "$m" != hamlib ] || way=on
  grep -q -x "set-mode: Hamlib Streaming's announcement on the network could not be switched $way; the mode change goes on" "$tmp/err" || fail "hamlib-announce fails, $m: not said: $(cat "$tmp/err")"
  [ "$(cat "$tmp/opts")" = ro ] || fail "hamlib-announce fails, $m: card left writable"
  [ "$m" != hamlib ] || grep -q -x 'systemctl restart link705-hamlib' "$tmp/calls" || fail "hamlib-announce fails: Hamlib Streaming not started: $(calls)"
done
ok "bridge, emulator, tci, varanny and standby each also disable --now link705-hamlib and take its announcement away; a failing hamlib-announce is said and the mode change goes on"

# With the settings naming an RX command: in emulator and standby, the radio
# is returned to receive once the stops have returned (the bridge unit's own
# after-stop step is the first; this one finds the port free): in emulator
# right after the bridge's stop, in standby right after the second stop, the
# emulator's. Not in bridge.
mkdir -p "$tmp/root/etc/link705"
for m in emulator standby tci varanny hamlib; do
  reset
  printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=38400\nQFT8_RX_COMMAND=RX;\n' > "$tmp/root/etc/link705/qft8-bridge.env"
  run set-mode "$m" || fail "RX after the stop, $m: exit $?: $(cat "$tmp/err")"
  # After every stop, so the port is free whichever held it; before the
  # wanted mode is enabled.
  last='systemctl disable --now link705-tci'
  [ "$m" = tci ] && last='systemctl stop link705-tci'
  [ "$m" = varanny ] && last='systemctl stop link705-varanny'
  [ "$m" = hamlib ] && last='systemctl stop link705-hamlib'
  stop=$(grep -n -x "$last" "$tmp/calls" | cut -d: -f1)
  rx=$(grep -n -x 'bridge-radio rx RX;' "$tmp/calls" | cut -d: -f1)
  [ -n "$stop" ] && [ -n "$rx" ] || fail "RX after the stop, $m: calls were: $(calls)"
  [ "$rx" -eq $((stop + 1)) ] || fail "RX after the stop, $m: not right after $last: $(calls)"
  [ "$(grep -c '^bridge-radio' "$tmp/calls")" -eq 1 ] || fail "RX after the stop, $m: sent more than once: $(calls)"
done
reset
printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=38400\nQFT8_RX_COMMAND=RX;\n' > "$tmp/root/etc/link705/qft8-bridge.env"
run set-mode bridge || fail "RX, bridge: exit $?: $(cat "$tmp/err")"
grep -q '^bridge-radio' "$tmp/calls" && fail "RX, bridge: the radio was sent RX: $(calls)"
for m in emulator standby tci varanny hamlib; do
  reset
  printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=38400\nQFT8_RX_COMMAND=\n' > "$tmp/root/etc/link705/qft8-bridge.env"
  run set-mode "$m" || fail "no RX command, $m: exit $?"
  grep -q '^bridge-radio' "$tmp/calls" && fail "no RX command, $m: something was sent: $(calls)"
done
rm -f "$tmp/root/etc/link705/qft8-bridge.env"
ok "emulator, standby, tci, varanny and hamlib return the radio to receive right after the last stop; bridge does not; with no RX command nothing is sent"

for m in bridge emulator tci varanny hamlib; do
  reset; : > "$tmp/rf-fails"
  run set-mode "$m" || fail "reset-failed fails, $m: exit $?: $(cat "$tmp/err")"
  grep -q 'not loaded' "$tmp/err" && fail "reset-failed fails, $m: its message was shown: $(cat "$tmp/err")"
  grep -q -x -E 'systemctl (restart qft8-bridge|start link705d|restart link705-tci|restart link705-varanny|restart link705-hamlib)' "$tmp/calls" || fail "reset-failed fails, $m: not started: $(calls)"
  [ "$(cat "$tmp/opts")" = ro ] || fail "reset-failed fails, $m: card left writable"
done
ok "reset-failed that fails (a unit systemd has not loaded, as in standby) is ignored: bridge and emulator still start"

for m in bridge emulator; do
  reset; : > "$tmp/ro-fails"
  run set-mode "$m"; rc=$?
  [ "$rc" -eq 1 ] || fail "close fails, $m: exit $rc"
  grep -q 'read-only' "$tmp/err" || fail "close fails, $m: no message: $(cat "$tmp/err")"
  grep -q -x -E 'systemctl (restart qft8-bridge|start link705d)' "$tmp/calls" || fail "close fails, $m: the start was not attempted: $(calls)"
done
reset; : > "$tmp/ro-fails"
run set-mode standby; rc=$?
[ "$rc" -eq 1 ] || fail "close fails, standby: exit $rc"
ok "a close that fails is exit 1 with its message, after the start was still attempted"

reset; : > "$tmp/precheck-fails"
run set-mode bridge; rc=$?
[ "$rc" -eq 1 ] || fail "precheck refusal: exit $rc"
grep -q 'no CAT device' "$tmp/err" || fail "precheck message not on stderr"
grep -q -E '^(systemctl|mount)' "$tmp/calls" && fail "precheck refusal changed things: $(calls)"
ok "precheck refuses: exit 1, message on stderr, nothing changed"

for args in "bogus" "" "bridge emulator"; do
  reset
  # shellcheck disable=SC2086
  bash "$repo/deploy/helpers/set-mode.sh" $args >/dev/null 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "args '$args': exit $rc"
  [ -s "$tmp/err" ] || fail "args '$args': no message"
  [ ! -s "$tmp/calls" ] || fail "args '$args': calls: $(calls)"
done
reset
bash "$repo/deploy/helpers/set-mode.sh" bogus >/dev/null 2>"$tmp/err"; grep -q -x 'set-mode: unknown mode: bogus (use bridge, emulator, tci, varanny, hamlib or standby)' "$tmp/err" || fail "unknown-mode message: $(cat "$tmp/err")"
bash "$repo/deploy/helpers/set-mode.sh" >/dev/null 2>"$tmp/err"; grep -q -x 'usage: set-mode bridge|emulator|tci|varanny|hamlib|standby' "$tmp/err" || fail "usage: $(cat "$tmp/err")"
ok "bad word, no word, two words: exit 2, no calls; the messages name every mode"

reset
run power reboot || fail "power reboot: exit $?"
[ "$(calls)" = "systemd-run --on-active=2 --collect systemctl reboot|" ] || fail "reboot calls: $(calls)"
reset
run power poweroff || fail "power poweroff: exit $?"
[ "$(calls)" = "systemd-run --on-active=2 --collect systemctl poweroff|" ] || fail "poweroff calls: $(calls)"
reset
bash "$repo/deploy/helpers/power.sh" halt >/dev/null 2>&1; [ $? -eq 2 ] || fail "power halt: not exit 2"
[ ! -s "$tmp/calls" ] || fail "power halt made calls"
ok "power: reboot and poweroff two seconds later (so the page that asked gets its answer), and halt refused"

for a in reboot poweroff; do
  reset; : > "$tmp/sdrun-fails"
  run power "$a" || fail "power $a, systemd-run fails: exit $?"
  [ "$(calls)" = "systemd-run --on-active=2 --collect systemctl $a|systemctl $a|" ] || fail "power $a, systemd-run fails: calls: $(calls)"
done
ok "power: when systemd-run fails, systemctl reboot or poweroff at once"

for m in bridge emulator standby tci varanny hamlib; do
  reset; : > "$tmp/radio-busy"
  run set-mode "$m"; rc=$?
  [ "$rc" -eq 1 ] || fail "busy, $m: exit $rc"
  grep -q 'set-mode: another action is in progress; try again in a moment' "$tmp/err" || fail "busy, $m: message: $(cat "$tmp/err")"
  grep -q -E '^(systemctl|mount|findmnt|bridge-precheck|tci-precheck|varanny-precheck|hamlib-precheck)' "$tmp/calls" && fail "busy, $m: did something: $(calls)"
done
ok "radio busy: exit 1, 'another action is in progress', nothing checked, stopped or opened"

reset; : > "$tmp/radio-busy"
bash "$repo/deploy/helpers/set-mode.sh" bogus >/dev/null 2>&1; [ $? -eq 2 ] || fail "busy, bad word: not exit 2"
bash "$repo/deploy/helpers/set-mode.sh" >/dev/null 2>&1; [ $? -eq 2 ] || fail "busy, no word: not exit 2"
ok "radio busy and bad input: still exit 2"

reset; : > "$tmp/radio-busy"
run power reboot || fail "busy, power: exit $?"
[ "$(calls)" = "systemd-run --on-active=2 --collect systemctl reboot|" ] || fail "busy, power: calls: $(calls)"
ok "power takes no lock"

reset; : > "$tmp/mount-slow"
bash "$repo/deploy/helpers/set-mode.sh" standby >/dev/null 2>&1 &
sp=$!
sleep 0.5; kill -TERM "$sp"; wait "$sp" 2>/dev/null
sleep 2
[ "$(cat "$tmp/run/card.users" 2>/dev/null)" = 0 ] || fail "TERM during the open: card.users is $(cat "$tmp/run/card.users" 2>/dev/null)"
[ "$(cat "$tmp/opts")" = "ro" ] || fail "TERM during the open: card left writable: $(cat "$tmp/opts")"
grep -q '^systemctl' "$tmp/calls" && fail "TERM during the open: systemctl was called: $(calls)"
ok "set-mode: a signal during the open leaves the card read-only and runs no systemctl"
