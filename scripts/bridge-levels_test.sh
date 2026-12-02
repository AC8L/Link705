#!/usr/bin/env bash
# Tests for deploy/qft8-bridge-levels.sh (installed as bridge-levels), run by
# the bridge's unit before every start: the receive (capture) level of every
# USB sound device that is at zero is raised to 100 %, and nothing else is
# changed. A made-up /proc/asound under LINK705_ROOT, and a fake amixer that
# answers from files under $tmp/mixer and logs each call, one argument per
# field, to $tmp/calls.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../deploy/qft8-bridge-levels.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# The fake amixer. Each control of card N is a directory $tmp/mixer/N/c/<k>
# holding: spec (the one argument amixer must be given for it), sget (what
# amixer sget prints for it) and, to make its sset fail, fail.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/amixer" <<EOF
#!/usr/bin/env bash
{ printf 'amixer'; for a in "\$@"; do printf ' [%s]' "\$a"; done; echo; } >> "$tmp/calls"
[ "\$1" = -c ] || exit 1
card=\$2; shift 2
find_control() {
  local d
  for d in "$tmp/mixer/\$card/c/"*/; do
    [ "\$(cat "\$d/spec")" = "\$1" ] && { printf '%s' "\$d"; return 0; }
  done
  echo "amixer: Unable to find simple control '\$1'" >&2; return 1
}
case "\$1" in
  scontrols) cat "$tmp/mixer/\$card/scontrols" 2>/dev/null || exit 1 ;;
  sget) d=\$(find_control "\$2") || exit 1; cat "\$d/sget" ;;
  -q) [ "\$2" = sset ] || exit 1
      d=\$(find_control "\$3") || exit 1
      [ ! -e "\$d/fail" ] || { echo "amixer: Invalid command!" >&2; exit 1; } ;;
  *) exit 1 ;;
esac
EOF
chmod 0755 "$tmp/bin/amixer"

root="$tmp/root"
# card <N> <id> <usb|other>: a sound card in the made-up /proc/asound.
card() {
  mkdir -p "$root/proc/asound/card$1" "$tmp/mixer/$1/c"
  printf '%s\n' "$2" > "$root/proc/asound/card$1/id"
  [ "$3" != usb ] || printf '0d8c:0012\n' > "$root/proc/asound/card$1/usbid"
  : > "$tmp/mixer/$1/scontrols"
}
k=0
# control <N> <name> <index> <spec> <sget lines...>: one simple control.
control() {
  local n=$1 name=$2 index=$3 spec=$4 d; shift 4
  k=$((k + 1)); d="$tmp/mixer/$n/c/$k"; mkdir -p "$d"
  printf '%s' "$spec" > "$d/spec"
  printf "Simple mixer control '%s',%s\n" "$name" "$index" >> "$tmp/mixer/$n/scontrols"
  { printf "Simple mixer control '%s',%s\n" "$name" "$index"; printf '%s\n' "$@"; } > "$d/sget"
}
PWNED="\$(touch $tmp/pwned)"

card 0 vc4hdmi other
control 0 Mic 0 "'Mic',0" '  Capabilities: cvolume cvolume-joined' '  Capture channels: Mono' \
  '  Limits: Capture 0 - 16' '  Mono: Capture 0 [0%] [-12.00dB] [on]'

card 1 Device usb
# The LiNK500MP's sound chip: Speaker is playback only, at zero.
control 1 Speaker 0 "'Speaker',0" '  Capabilities: pvolume pswitch' '  Playback channels: Front Left - Front Right' \
  '  Limits: Playback 0 - 151' '  Mono:' '  Front Left: Playback 0 [0%] [-28.37dB] [on]' \
  '  Front Right: Playback 0 [0%] [-28.37dB] [on]'
# Its Mic as a fresh card had it (2026-12-01): playback and capture, capture at zero.
control 1 Mic 0 "'Mic',0" '  Capabilities: pvolume pvolume-joined cvolume cvolume-joined pswitch pswitch-joined cswitch cswitch-joined' \
  '  Playback channels: Mono' '  Capture channels: Mono' '  Limits: Playback 0 - 32 Capture 0 - 16' \
  '  Mono: Playback 23 [72%] [0.00dB] [off] Capture 0 [0%] [0.00dB] [on]'
# One whose set fails, before others that must still be handled.
control 1 Broken 0 "'Broken',0" '  Capabilities: cvolume' '  Capture channels: Mono' '  Limits: Capture 0 - 16' \
  '  Mono: Capture 0 [0%] [0.00dB] [on]'
: > "$tmp/mixer/1/c/$k/fail"
# Playback and capture both at zero: only the capture is raised.
control 1 'Mic Boost' 0 "'Mic Boost',0" '  Capabilities: pvolume cvolume' '  Playback channels: Mono' '  Capture channels: Mono' \
  '  Mono: Playback 0 [0%] [-23.00dB] [off] Capture 0 [0%] [-12.00dB] [on]'
control 1 'Line In' 0 "'Line In',0" '  Capabilities: cvolume' '  Capture channels: Mono' \
  '  Mono: Capture 3 [16%] [-6.00dB] [on]'
control 1 "Line 'In'" 0 "\"Line 'In'\",0" '  Capabilities: cvolume' '  Capture channels: Mono' \
  '  Mono: Capture 0 [0%] [-12.00dB] [on]'
control 1 "$PWNED" 0 "'$PWNED',0" '  Capabilities: cvolume' '  Capture channels: Mono' \
  '  Mono: Capture 0 [0%] [-12.00dB] [on]'
# A name with a line break: amixer prints it over two lines.
printf "Simple mixer control 'Two\nLines',0\n" >> "$tmp/mixer/1/scontrols"
control 1 Stereo 0 "'Stereo',0" '  Capabilities: cvolume' '  Capture channels: Front Left - Front Right' \
  '  Front Left: Capture 0 [0%] [-12.00dB] [on]' '  Front Right: Capture 9 [30%] [-3.00dB] [on]'
control 1 Capture 1 "'Capture',1" '  Capabilities: cvolume cswitch' '  Capture channels: Front Left - Front Right' \
  '  Limits: Capture 0 - 31' '  Front Left: Capture 0 [0%] [-17.25dB] [on]' '  Front Right: Capture 0 [0%] [-17.25dB] [on]'
control 1 'Auto Gain Control' 0 "'Auto Gain Control',0" '  Capabilities: cswitch cswitch-joined' \
  '  Capture channels: Mono' '  Mono: Capture [off]'

card 2 Headset usb
control 2 Mic 0 "'Mic',0" '  Capabilities: cvolume' '  Capture channels: Mono' '  Mono: Capture 9 [56%] [3.00dB] [on]'
# The LiNK500MP's Mic once raised: playback at zero, capture at 100 %.
control 2 Raised 0 "'Raised',0" '  Capabilities: pvolume pvolume-joined cvolume cvolume-joined' \
  '  Mono: Playback 0 [0%] [-23.00dB] [off] Capture 16 [100%] [23.81dB] [on]'

run() { env LINK705_ROOT="${R:-$root}" LINK705_LIB="$here/../deploy/helpers" QFT8_AMIXER="$tmp/bin/amixer" bash "$script" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
: > "$tmp/calls"
run
sets=$(grep ' \[sset\] ' "$tmp/calls")

grep -q -e '^amixer \[-c\] \[0\]' "$tmp/calls" && fail "card 0, not USB: amixer was asked about it: $(grep -e '\[-c\] \[0\]' "$tmp/calls")"
ok "a sound card that is not USB is not looked at"

line() { printf 'bridge-levels: the receive level of sound card %s (%s), control %s, was at zero: set to 100 %%\n' "$@"; }
want_sets="amixer [-c] [1] [-q] [sset] ['Mic',0] [capture] [100%]
amixer [-c] [1] [-q] [sset] ['Broken',0] [capture] [100%]
amixer [-c] [1] [-q] [sset] ['Mic Boost',0] [capture] [100%]
amixer [-c] [1] [-q] [sset] [\"Line 'In'\",0] [capture] [100%]
amixer [-c] [1] [-q] [sset] ['$PWNED',0] [capture] [100%]
amixer [-c] [1] [-q] [sset] ['Capture',1] [capture] [100%]"
[ "$sets" = "$want_sets" ] || fail "the sets were
$sets
not
$want_sets"
ok "each control of a USB card whose every capture channel is at 0 % is set to capture 100 %, one argument with its index, in the form amixer accepts"

want_out="$(line 1 Device Mic)
$(line 1 Device 'Mic Boost')
$(line 1 Device "Line 'In'")
$(line 1 Device "$PWNED")
$(line 1 Device 'Capture,1')"
[ "$(cat "$tmp/out")" = "$want_out" ] || fail "the lines printed were
$(cat "$tmp/out")
not
$want_out"
ok "each raise is said in one line; the one that failed is not said as done"

grep -q 'Broken' "$tmp/err" || fail "the failed set is not said: $(cat "$tmp/err")"
[ "$rc" -ne 0 ] || fail "a set that failed: exit 0"
ok "a set that fails is said, the controls after it are still handled, and the exit is not 0"

[ -e "$tmp/pwned" ] && fail "a control name was run as a command"
grep -q -F "['$PWNED',0]" "$tmp/calls" || fail "the name holding \$(...) was not passed as text"
ok "names with spaces, quotes and \$(...) are passed as text and run nothing"

grep -q -F 'Two' "$tmp/calls" && fail "a name with a line break was passed to amixer: $(grep -F Two "$tmp/calls")"
grep -q -F "['Stereo',0]" "$tmp/calls" || fail "the control after a name with a line break was not looked at"
ok "a name with a line break is left alone, and the controls after it are still handled"

for c in "'Speaker',0" "'Line In',0" "'Stereo',0" "'Auto Gain Control',0"; do
  grep -q -F "[sset] [$c]" "$tmp/calls" && fail "$c was changed"
done
grep -q -e '^amixer \[-c\] \[2\] \[-q\]' "$tmp/calls" && fail "card 2, nothing at zero, was changed"
grep -v -q -e '\[capture\] \[100%\]$' <<< "$sets" && fail "a set that is not of the capture level: $sets"
ok "playback levels, a capture level at 16 % or 56 %, two channels of which one is at zero, and a capture switch are left as they are"

# The same card a second time, with an amixer that fails for every call of
# one card: the other cards are still handled.
mkdir -p "$tmp/root2/proc/asound"
cp -R "$root/proc/asound/card1" "$tmp/root2/proc/asound/card1"
cp -R "$root/proc/asound/card1" "$tmp/root2/proc/asound/card3"
: > "$tmp/calls"
R="$tmp/root2" run
grep -q -e '^amixer \[-c\] \[1\] \[-q\] \[sset\] \[.Mic.,0\]' "$tmp/calls" || fail "card 1 after a card whose amixer fails: not handled: $(cat "$tmp/calls")"
grep -q 'card 3' "$tmp/err" || fail "a card amixer cannot list is not said: $(cat "$tmp/err")"
ok "a card amixer cannot list is said, and the other cards are handled"

mkdir -p "$tmp/none/proc/asound" "$tmp/nothing"
for r in "$tmp/none" "$tmp/nothing"; do
  : > "$tmp/calls"
  R="$r" run
  [ "$rc" -eq 0 ] || fail "no sound card ($(basename "$r")): exit $rc"
  [ -s "$tmp/out" ] || [ -s "$tmp/err" ] && fail "no sound card ($(basename "$r")): said $(cat "$tmp/out" "$tmp/err")"
  [ -s "$tmp/calls" ] && fail "no sound card ($(basename "$r")): ran $(cat "$tmp/calls")"
done
ok "no sound card at all (or no /proc/asound): exit 0, nothing said, amixer not run"

mkdir -p "$tmp/fine/proc/asound"; cp -R "$root/proc/asound/card2" "$tmp/fine/proc/asound/card2"
R="$tmp/fine" run
[ "$rc" -eq 0 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "a USB card with nothing at zero: exit $rc, said $(cat "$tmp/out" "$tmp/err")"
ok "a USB card with nothing at zero: exit 0, nothing said"

grep -v '^[[:space:]]*#' "$script" | grep -q -E '\b(eval|benchprobe|/dev/tty|/dev/serial)' && fail "the script names eval, benchprobe or a serial port"
grep -q -x -F 'amixer=${QFT8_AMIXER:-/usr/bin/amixer}' "$script" || fail "the script does not run /usr/bin/amixer"
ok "the script runs amixer only, never eval, and names no serial port"
