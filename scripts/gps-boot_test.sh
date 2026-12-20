#!/usr/bin/env bash
# Tests for deploy/helpers/gps-boot.sh: the GPS's lines for config.txt, printed
# as text (the installer writes the file). cmdline.txt is not the GPS's: the
# Pi's serial port is no GPS source (Sardar, 2026-12-18).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../deploy/helpers/gps-boot.sh"
tmp="$(mktemp -d)"
case "$tmp" in ''|/) echo "FAIL: mktemp -d gave '$tmp'" >&2; exit 1 ;; esac
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

marker='# link705: GPS (PPS on GPIO 4, I2C bus 3 on GPIO 5/6)'
oldmarker='# link705: GPS (serial port, PPS on GPIO 4, I2C bus 3 on GPIO 5/6)'
cat > "$tmp/config.txt" <<'EOT'
# For more options see the documentation
dtparam=audio=on
dtoverlay=vc4-kms-v3d
[all]
arm_boost=1
EOT

# appends_block_once
bash "$script" config "$tmp/config.txt" > "$tmp/c1" || fail "config refused a good file"
bash "$script" config "$tmp/c1" > "$tmp/c2" || fail "config refused its own output"
cmp -s "$tmp/c1" "$tmp/c2" || fail "a second run changed the text: $(diff "$tmp/c1" "$tmp/c2")"
[ "$(grep -c -x -F "$marker" "$tmp/c1")" = 1 ] || fail "marker not exactly once"
for l in dtoverlay=pps-gpio,gpiopin=4,pull=down dtparam=i2c_arm=on dtoverlay=i2c-gpio,bus=3,i2c_gpio_sda=5,i2c_gpio_scl=6; do
  [ "$(grep -c -x -F "$l" "$tmp/c1")" = 1 ] || fail "$l not exactly once"
done
head -n 5 "$tmp/c1" | cmp -s - "$tmp/config.txt" || fail "the original lines changed"
grep -q 'enable_uart' "$tmp/c1" && fail "the block turns the UART on"
[ "$(grep -A1 -x -F "$marker" "$tmp/c1" | tail -n 1)" = '[all]' ] || fail "the line after the marker is not [all]"
printf '[pi4]\narm_boost=1\n' > "$tmp/pi4"
bash "$script" config "$tmp/pi4" > "$tmp/p4" || fail "pi4 refused"
[ "$(grep -A1 -x -F "$marker" "$tmp/p4" | tail -n 1)" = '[all]' ] || fail "under [pi4], the block does not open with [all]"
ok "appends_block_once: the block is added once, a second run gives the same text, the rest is untouched"

# replaces_old_block: blocks of earlier versions (the serial-port marker,
# enable_uart=1) give way to the new one: one block, no enable_uart.
cat > "$tmp/old" <<EOT
dtparam=audio=on
$oldmarker
enable_uart=1
dtoverlay=pps-gpio,gpiopin=18
EOT
# and a block of the version before [all] was added
cat > "$tmp/old2" <<EOT
dtparam=audio=on
$oldmarker
[all]
enable_uart=1
dtoverlay=pps-gpio,gpiopin=4
dtparam=i2c_arm=on
dtoverlay=i2c-gpio,bus=3,i2c_gpio_sda=5,i2c_gpio_scl=6
EOT
bash "$script" config "$tmp/old2" > "$tmp/o2" || fail "old2 refused"
[ "$(grep -c -x '\[all\]' "$tmp/o2")" = 1 ] || fail "[all] duplicated by a rerun"
bash "$script" config "$tmp/o2" | cmp -s - "$tmp/o2" || fail "rerun changed the text"
bash "$script" config "$tmp/old" > "$tmp/o1" || fail "old block refused"
[ "$(grep -c -x -F "$marker" "$tmp/o1")" = 1 ] || fail "old block duplicated"
grep -q -x -F "$oldmarker" "$tmp/o1" && fail "the old marker stayed"
grep -q -x -F "$oldmarker" "$tmp/o2" && fail "the old marker stayed (old2)"
grep -q 'enable_uart' "$tmp/o1" "$tmp/o2" && fail "enable_uart=1 of the old block stayed"
grep -q 'gpiopin=18' "$tmp/o1" && fail "the old pps line stayed"
grep -q -x 'dtoverlay=pps-gpio,gpiopin=4,pull=down' "$tmp/o1" || fail "new block missing"
bash "$script" config "$tmp/o1" | cmp -s - "$tmp/o1" || fail "not stable after replacing"
printf 'dtparam=audio=on\n' | cmp -s <(head -n 1 "$tmp/o1") - || fail "line before the block changed"
ok "replaces_old_block: an earlier block is replaced, not duplicated"

# pps_pulled_down: a fresh config.txt, and one that holds the 1.3 block
# without pull=down (a card updated from it), both end with one PPS line,
# pulled down, so an unwired GPIO 4 gives no pulses.
for f in "$tmp/config.txt" "$tmp/old2"; do
  bash "$script" config "$f" > "$tmp/pd" || fail "pps_pulled_down: refused $f"
  [ "$(grep -c '^dtoverlay=pps-gpio' "$tmp/pd")" = 1 ] || fail "pps_pulled_down: not one PPS line for $f: $(grep pps "$tmp/pd")"
  grep -q -x 'dtoverlay=pps-gpio,gpiopin=4,pull=down' "$tmp/pd" || fail "pps_pulled_down: no pull=down for $f"
  [ "$(grep -c -x -F "$marker" "$tmp/pd")" = 1 ] || fail "pps_pulled_down: marker for $f"
  bash "$script" config "$tmp/pd" | cmp -s - "$tmp/pd" || fail "pps_pulled_down: rerun changed $f"
done
# a pps-gpio line the owner wrote outside the block is not the card's to change
printf 'dtoverlay=pps-gpio,gpiopin=18,pull=up\n' > "$tmp/own"
bash "$script" config "$tmp/own" | grep -q -x 'dtoverlay=pps-gpio,gpiopin=18,pull=up' || fail "pps_pulled_down: the owner's own line changed"
ok "pps_pulled_down: the block's PPS line has pull=down; an old block without it is replaced, not duplicated"

# a file without a final newline, and an empty one
printf 'dtparam=audio=on' > "$tmp/nonl"
bash "$script" config "$tmp/nonl" > "$tmp/n1" || fail "no final newline refused"
head -n 1 "$tmp/n1" | grep -q -x 'dtparam=audio=on' || fail "no-newline file: first line broken"
[ "$(grep -c -x -F "$marker" "$tmp/n1")" = 1 ] || fail "no-newline file: marker"
ok "a config.txt without a final newline gets the block on its own lines"

# no_cmdline_verb: cmdline.txt is left as it is; the verb is gone.
printf 'console=serial0,115200 console=tty1 root=/dev/x\n' > "$tmp/cmdline"
out=$(bash "$script" cmdline "$tmp/cmdline" 2>/dev/null); rc=$?
[ "$rc" = 2 ] && [ -z "$out" ] || fail "no_cmdline_verb: rc $rc, output '$out'"
ok "no_cmdline_verb: gps-boot has nothing to say about cmdline.txt"

# keeps_hat_block: the Digirig Zero's block (hat-boot, for a hat whose EEPROM
# is blank) is not the GPS's: it stays, once, where it is, before the GPS
# block, and a second run gives the same text (no restart at every update).
hatmarker='# Digirig Zero without a programmed HAT EEPROM'
printf 'dtparam=audio=on\n\n[all]\n%s\ndtoverlay=digirig-zero\n' "$hatmarker" > "$tmp/hat"
bash "$script" config "$tmp/hat" > "$tmp/h1" || fail "keeps_hat_block: refused"
bash "$script" config "$tmp/h1" > "$tmp/h2" || fail "keeps_hat_block: refused its own output"
cmp -s "$tmp/h1" "$tmp/h2" || fail "keeps_hat_block: a second run changed the text"
[ "$(grep -c -x -F "$hatmarker" "$tmp/h1")" = 1 ] && [ "$(grep -c -x 'dtoverlay=digirig-zero' "$tmp/h1")" = 1 ] || fail "keeps_hat_block: the hat's lines not kept once: $(cat "$tmp/h1")"
[ "$(grep -A1 -x -F "$hatmarker" "$tmp/h1" | tail -n 1)" = dtoverlay=digirig-zero ] || fail "keeps_hat_block: the hat's block split"
[ "$(grep -n -x -F "$hatmarker" "$tmp/h1" | cut -d: -f1)" -lt "$(grep -n -x -F "$marker" "$tmp/h1" | cut -d: -f1)" ] || fail "keeps_hat_block: the hat's block moved after the GPS block"
ok "keeps_hat_block: the Digirig Zero's block stays once, in place, before the GPS block"

# refusals print nothing
out=$(bash "$script" config "$tmp/missing" 2>/dev/null); rc=$?
[ "$rc" -ne 0 ] && [ -z "$out" ] || fail "missing file: rc $rc"
out=$(bash "$script" nonsense "$tmp/config.txt" 2>/dev/null); rc=$?
[ "$rc" -ne 0 ] && [ -z "$out" ] || fail "bad verb: rc $rc"
ok "a missing file and an unknown verb print nothing and exit non-zero"
