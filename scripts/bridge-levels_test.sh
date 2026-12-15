#!/usr/bin/env bash
# Tests for deploy/qft8-bridge-levels.sh (installed as bridge-levels): the
# card's default sound levels, put in force on every USB sound device the
# owner has not saved levels for. Run by the bridge's unit before every start
# and, as root, by link705-sound-defaults.service when a USB sound device
# appears. A made-up /proc/asound and /etc/link705 under LINK705_ROOT, and a
# fake amixer that keeps each control's state in files under $tmp/mixer,
# answers sget from it, changes it on sset, and logs each call, one argument
# per field, to $tmp/calls.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../deploy/qft8-bridge-levels.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# The fake amixer. Each control of card N is a directory $tmp/mixer/N/c/<k>
# holding: spec (the one argument amixer must be given for it), name, index,
# caps (the Capabilities line's words), chans (its channels, one a line) and,
# for each part it has, p, c (a percentage) and ps, cs (on or off), one value
# for every channel. A file fail makes its sset fail; a file sgetfail makes
# its sget fail; a file nocaps leaves the Capabilities line out of its sget.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/amixer" <<EOF
#!/usr/bin/env bash
{ printf 'amixer'; for a in "\$@"; do printf ' [%s]' "\$a"; done; echo; } >> "$tmp/calls"
[ "\$1" = -c ] || exit 1
card=\$2; shift 2
find_control() {
  local d
  for d in "$tmp/mixer/\$card/c/"*/; do
    [ "\$(cat "\$d/spec")" = "\$1" ] && { printf '%s' "\${d%/}"; return 0; }
  done
  echo "amixer: Unable to find simple control '\$1'" >&2; return 1
}
# part <dir> <p|c>: one channel's playback or capture part, as amixer prints it.
part() {
  local v="" s=""
  [ -e "\$1/\$2" ] && v=\$(sed -n "\${ch}p" "\$1/\$2")
  [ -e "\$1/\${2}s" ] && s=\$(sed -n "\${ch}p" "\$1/\${2}s")
  if [ -n "\$v" ]; then printf ' %s [%s%%] [0.00dB]' "\$v" "\$v"; fi
  if [ -n "\$s" ]; then printf ' [%s]' "\$s"; fi
}
sget() {
  local d=\$1 name ch=0 c
  printf "Simple mixer control '%s',%s\n" "\$(cat "\$d/name")" "\$(cat "\$d/index")"
  [ -e "\$d/nocaps" ] || printf '  Capabilities: %s\n' "\$(cat "\$d/caps")"
  printf '  Playback channels: %s\n' "\$(paste -s -d '-' "\$d/chans" | sed 's/-/ - /g')"
  printf '  Limits: Playback 0 - 100 Capture 0 - 100\n'
  while IFS= read -r c; do
    ch=\$((ch + 1))
    printf '  %s:' "\$c"
    if [ -e "\$d/p" ] || [ -e "\$d/ps" ]; then printf ' Playback'; part "\$d" p; fi
    if [ -e "\$d/c" ] || [ -e "\$d/cs" ]; then printf ' Capture'; part "\$d" c; fi
    echo
  done < "\$d/chans"
}
# setall <file> <value>: every channel to the value.
setall() { [ -e "\$1" ] || return 1; sed "s/.*/\$2/" "\$1" > "\$1.new" && mv "\$1.new" "\$1"; }
case "\$1" in
  scontrols) cat "$tmp/mixer/\$card/scontrols" 2>/dev/null || exit 1 ;;
  sget) d=\$(find_control "\$2") || exit 1
        [ ! -e "\$d/sgetfail" ] || { echo "amixer: Unable to read the control" >&2; exit 1; }
        sget "\$d" ;;
  -q) [ "\$2" = sset ] && [ \$# -eq 5 ] || exit 1
      d=\$(find_control "\$3") || exit 1
      [ ! -e "\$d/fail" ] || { echo "amixer: Invalid command!" >&2; exit 1; }
      case "\$4 \$5" in
        "playback "*%) setall "\$d/p" "\${5%\%}" ;;
        "capture "*%) setall "\$d/c" "\${5%\%}" ;;
        "playback unmute") setall "\$d/ps" on ;;
        "playback mute") setall "\$d/ps" off ;;
        "capture cap") setall "\$d/cs" on ;;
        "capture nocap") setall "\$d/cs" off ;;
        *) echo "amixer: Invalid command!" >&2; exit 1 ;;
      esac || { echo "amixer: the control has no such part" >&2; exit 1; } ;;
  *) exit 1 ;;
esac
EOF
chmod 0755 "$tmp/bin/amixer"

root="$tmp/root"
mixer="$tmp/mixer"
# card <N> <id> <usb|other>: a sound card in the made-up /proc/asound.
card() {
  mkdir -p "$root/proc/asound/card$1" "$mixer/$1/c"
  printf '%s\n' "$2" > "$root/proc/asound/card$1/id"
  [ "$3" != usb ] || printf '0d8c:0012\n' > "$root/proc/asound/card$1/usbid"
  : > "$mixer/$1/scontrols"
}
k=0
# control <N> <name> <index> <spec> <caps> <channels> [p=.. c=.. ps=.. cs=..]:
# one simple control; channels separated by |, values by spaces, one each.
control() {
  local n=$1 name=$2 index=$3 spec=$4 caps=$5 chans=$6 kv d; shift 6
  k=$((k + 1)); d="$mixer/$n/c/$k"; mkdir -p "$d"
  printf '%s' "$spec" > "$d/spec"; printf '%s' "$name" > "$d/name"; printf '%s' "$index" > "$d/index"
  printf '%s' "$caps" > "$d/caps"; tr '|' '\n' <<< "$chans" > "$d/chans"
  for kv in "$@"; do tr ' ' '\n' <<< "${kv#*=}" > "$d/${kv%%=*}"; done
  printf "Simple mixer control '%s',%s\n" "$name" "$index" >> "$mixer/$n/scontrols"
}
PWNED="\$(touch $tmp/pwned)"
SEMI="x;touch $tmp/pwned2"
BOTH="Both 'and\" quotes"

# Not USB: never looked at, though it is far from the defaults.
card 0 vc4hdmi other
control 0 PCM 0 "'PCM',0" 'pvolume pswitch' Mono p=10 ps=off
control 0 Mic 0 "'Mic',0" 'cvolume' Mono c=0

# The LiNK500MP's sound chip as a fresh card found it (2026-12-02).
card 1 Device usb
control 1 Speaker 0 "'Speaker',0" 'pvolume pswitch pswitch-joined' 'Front Left|Front Right' p='29 29' ps='on on'
control 1 Mic 0 "'Mic',0" 'pvolume pvolume-joined cvolume cvolume-joined pswitch pswitch-joined cswitch cswitch-joined' \
  Mono p=0 ps=off c=0 cs=on
mic_k=$k
control 1 'Auto Gain Control' 0 "'Auto Gain Control',0" 'pswitch pswitch-joined' Mono ps=on

# Every other case on a second USB card.
card 2 Other usb
# An output at 100 % whose switch is off: only switched on.
control 2 PCM 0 "'PCM',0" 'pvolume pswitch' Mono p=100 ps=off
# A monitor that is on: switched off and set to 0; its capture switch, off, on.
control 2 Line 0 "'Line',0" 'pvolume cvolume pswitch cswitch' Mono p=50 ps=on c=100 cs=off
# Two capture channels, one below 100 %: the level is set.
control 2 Capture 1 "'Capture',1" 'cvolume cswitch' 'Front Left|Front Right' c='100 30' cs='on on'
# AGC in other letter cases: every switch off, its volume left alone.
control 2 agc 0 "'agc',0" 'cswitch' Mono cs=on
control 2 'AUTO gain Control' 1 "'AUTO gain Control',1" 'cvolume pswitch cswitch' Mono c=20 ps=on cs=on
# Not AGC by its whole name: an ordinary capture control.
control 2 'AGC Level' 0 "'AGC Level',0" 'cvolume' Mono c=40
# A playback switch only (no level of any kind): left alone, off as it is.
# An enumerated control: left alone.
control 2 Loopback 0 "'Loopback',0" 'pswitch' Mono ps=off
control 2 'Clock Source' 0 "'Clock Source',0" 'enum' Mono
# Names from a hostile device: passed as one argument each, never run.
control 2 "Line 'In'" 0 "\"Line 'In'\",0" 'cvolume' Mono c=0
control 2 "$PWNED" 0 "'$PWNED',0" 'cvolume' Mono c=0
control 2 "$SEMI" 0 "'$SEMI',0" 'cvolume' Mono c=0
control 2 Last 0 "'Last',0" 'pvolume' Mono p=60
# A capture switch and no capture level is a capture side too: with a
# playback level, an input whose playback side is the monitor: 0 and off,
# never 100 %.
control 2 Loop 0 "'Loop',0" 'pvolume pswitch cswitch' Mono p=29 ps=on cs=off
# Switches only, both ways or a capture switch alone: left alone.
control 2 'Loop Sw' 0 "'Loop Sw',0" 'pswitch cswitch' Mono ps=on cs=off
control 2 Rec 0 "'Rec',0" 'cswitch' Mono cs=off
# An exclusive capture switch (one source at a time) still makes an input,
# but is not switched.
control 2 Source 0 "'Source',0" 'pvolume cswitch cswitch-exclusive' Mono p=40 cs=off

# Saved by the owner (sound-saved): only its monitor, at 100 % and on as
# stored, is turned off; Speaker and the capture level are left.
card 3 Saved usb
control 3 Speaker 0 "'Speaker',0" 'pvolume pswitch' Mono p=29 ps=on
control 3 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=100 ps=on c=0 cs=off
# Named by a settings file from before 2026-12-01 (QFT8_SOUND_CARD with
# QFT8_LEVEL_CONTROL filled), its monitor already off: no sset at all.
card 4 Bridge usb
control 4 Speaker 0 "'Speaker',0" 'pvolume pswitch' Mono p=85 ps=on
control 4 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=0 ps=off c=50 cs=on
# Named by an earlier line of QFT8_SOUND_CARD only: not the bridge's.
card 5 Named usb
control 5 Speaker 0 "'Speaker',0" 'pvolume' Mono p=29
# A codec whose playback and capture are both named PCM (ALSA joins them
# into one control): no other output, so PCM's playback side is the card's
# way out: playback 100 % and on, capture 100 % and on, nothing switched off.
card 6 Codec usb
control 6 PCM 0 "'PCM',0" 'pvolume pswitch cvolume cswitch' Mono p=50 ps=off c=20 cs=off
# Speaker, Mic and two playback switches with no level (Loopback off and on),
# all at the defaults already: no sset at all, the switches as they are.
card 8 Loopcard usb
control 8 Speaker 0 "'Speaker',0" 'pvolume pswitch' Mono p=100 ps=on
control 8 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=0 ps=off c=100 cs=on
control 8 Loopback 0 "'Loopback',0" 'pswitch' Mono ps=off
loop_off="$mixer/8/c/$k"
control 8 Loopback 1 "'Loopback',1" 'pswitch' Mono ps=on
loop_on="$mixer/8/c/$k"
# The same control on a card that also has an output with a level: a monitor.
card 7 Codec2 usb
control 7 Speaker 0 "'Speaker',0" 'pvolume' Mono p=100
control 7 PCM 0 "'PCM',0" 'pvolume pswitch cvolume cswitch' Mono p=50 ps=on c=20 cs=off

mkdir -p "$root/etc/link705"
printf '%s\n' 'Saved' 'Device!' '$(touch pwned3)' 'Other ' 'Named;x' 'a_name_that_is_much_too_long' > "$root/etc/link705/sound-saved"
printf '%s\n' 'QFT8_TX_VOLUME=70' 'QFT8_SOUND_CARD=Named' 'QFT8_LEVEL_CONTROL=Mic' 'QFT8_SOUND_CARD=Bridge' \
  'QFT8_LEVEL_CONTROL=Speaker' 'QFT8_CAPTURE_CONTROL=Mic' > "$root/etc/link705/qft8-bridge.env"

# Cards a control of which cannot be read, each with an output beside the
# LiNK500MP's Mic. They are in a root of their own (root3), run apart from
# the cards above. On such a card a control with both sides is unsure: its
# playback side (a monitor, or the card's only way out) is never changed.
# The output's name is not ASCII (the page does not show it): read all the
# same, so Mic is a monitor.
card 10 Accent usb
control 10 'Spëaker' 0 "'Spëaker',0" 'pvolume pswitch' Mono p=100 ps=on
control 10 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=100 ps=on c=100 cs=on
# The output's sget fails; Mic as the LiNK500MP's came (playback 0 and off,
# capture 0 and on): its playback stays, its capture is set to 100 %.
card 11 Sgetfail usb
control 11 Speaker 0 "'Speaker',0" 'pvolume pswitch' Mono p=100 ps=on
: > "$mixer/11/c/$k/sgetfail"
control 11 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=0 ps=off c=0 cs=on
# The output's name holds both quotes: amixer cannot be given it.
card 12 Quotes usb
control 12 "$BOTH" 0 "\"$BOTH\",0" 'pvolume pswitch' Mono p=100 ps=on
control 12 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=100 ps=on c=100 cs=on
# The output's sget has no Capabilities line; Mic's playback at 100 % and
# on stays so (the page shows it, the owner can turn it off).
card 13 Nocaps usb
control 13 Speaker 0 "'Speaker',0" 'pvolume pswitch' Mono p=100 ps=on
: > "$mixer/13/c/$k/nocaps"
control 13 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=100 ps=on c=100 cs=on
# A name with a line break: amixer prints it over two lines.
card 14 Twolines usb
printf "Simple mixer control 'Two\nLines',0\n" >> "$mixer/14/scontrols"
control 14 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=100 ps=on c=100 cs=on
# Read in full, PCM alone both ways: the same answer from both (not a monitor).
card 15 Codec3 usb
control 15 PCM 0 "'PCM',0" 'pvolume pswitch cvolume cswitch' Mono p=100 ps=on c=100 cs=on
# Saved, its only way out a joined PCM at 60 % and on, beside a control whose
# sget fails: PCM is not touched at all.
card 16 SavedP usb
control 16 PCM 0 "'PCM',0" 'pvolume pswitch cvolume cswitch' Mono p=60 ps=on c=50 cs=on
control 16 Broken 0 "'Broken',0" 'pvolume' Mono p=10
: > "$mixer/16/c/$k/sgetfail"
# A name made to print as two lines that each look like a control ('A',0
# and 'Mic',0): a control listed twice, the card not read in full.
card 17 Dup usb
control 17 A 0 "'A',0" 'pvolume pswitch' Mono p=100 ps=on
control 17 Mic 0 "'Mic',0" 'pvolume cvolume pswitch cswitch' Mono p=100 ps=on c=100 cs=on
printf "Simple mixer control 'A',0\nSimple mixer control 'Mic',0\n" >> "$mixer/17/scontrols"
mkdir -p "$tmp/root3/proc/asound" "$tmp/root3/etc/link705"
printf 'SavedP\n' > "$tmp/root3/etc/link705/sound-saved"
for n in 10 11 12 13 14 15 16 17; do mv "$root/proc/asound/card$n" "$tmp/root3/proc/asound/"; done
cp -R "$mixer" "$tmp/mixer.fresh"

run() {
  : > "$tmp/calls"
  env LINK705_ROOT="${R:-$root}" LINK705_LIB="$here/../deploy/helpers" QFT8_AMIXER="$tmp/bin/amixer" \
    bash "$script" >"$tmp/out" 2>"$tmp/err"; rc=$?
}
sets() { grep ' \[sset\] ' "$tmp/calls"; }
fresh() { rm -rf "$mixer"; cp -R "$tmp/mixer.fresh" "$mixer"; }

run
[ "$rc" -eq 0 ] || fail "first run: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "first run: said on stderr: $(cat "$tmp/err")"

grep -q -e '^amixer \[-c\] \[0\]' "$tmp/calls" && fail "card 0, not USB: amixer was asked about it: $(grep -e '\[-c\] \[0\]' "$tmp/calls")"
ok "a sound card that is not USB is not looked at"

want="amixer [-c] [1] [-q] [sset] ['Speaker',0] [playback] [100%]
amixer [-c] [1] [-q] [sset] ['Mic',0] [capture] [100%]
amixer [-c] [1] [-q] [sset] ['Auto Gain Control',0] [playback] [mute]"
[ "$(sets | grep -e '\[-c\] \[1\]')" = "$want" ] || fail "the LiNK500MP as found: the sets were
$(sets | grep -e '\[-c\] \[1\]')
not
$want"
ok "the LiNK500MP as found (Speaker 29 % on; Mic playback 0 off, capture 0 on; AGC on): Speaker playback 100 %, Mic capture 100 %, AGC off, and nothing else"

want="amixer [-c] [2] [-q] [sset] ['PCM',0] [playback] [unmute]
amixer [-c] [2] [-q] [sset] ['Line',0] [playback] [0%]
amixer [-c] [2] [-q] [sset] ['Line',0] [playback] [mute]
amixer [-c] [2] [-q] [sset] ['Line',0] [capture] [cap]
amixer [-c] [2] [-q] [sset] ['Capture',1] [capture] [100%]
amixer [-c] [2] [-q] [sset] ['agc',0] [capture] [nocap]
amixer [-c] [2] [-q] [sset] ['AUTO gain Control',1] [playback] [mute]
amixer [-c] [2] [-q] [sset] ['AUTO gain Control',1] [capture] [nocap]
amixer [-c] [2] [-q] [sset] ['AGC Level',0] [capture] [100%]
amixer [-c] [2] [-q] [sset] [\"Line 'In'\",0] [capture] [100%]
amixer [-c] [2] [-q] [sset] ['$PWNED',0] [capture] [100%]
amixer [-c] [2] [-q] [sset] ['$SEMI',0] [capture] [100%]
amixer [-c] [2] [-q] [sset] ['Last',0] [playback] [100%]
amixer [-c] [2] [-q] [sset] ['Loop',0] [playback] [0%]
amixer [-c] [2] [-q] [sset] ['Loop',0] [playback] [mute]
amixer [-c] [2] [-q] [sset] ['Loop',0] [capture] [cap]
amixer [-c] [2] [-q] [sset] ['Source',0] [playback] [0%]"
[ "$(sets | grep -e '\[-c\] \[2\]')" = "$want" ] || fail "the other USB card: the sets were
$(sets | grep -e '\[-c\] \[2\]')
not
$want"
ok "an output's switch that is off is switched on; a monitor that is on is set to 0 and switched off; a capture switch that is off is switched on; a capture level below 100 % on one channel is set; agc and AUTO gain Control: every switch off, the volume left; AGC Level is no AGC"
ok "a control with switches only (a playback switch, a capture switch, or both) and an enumerated control are left alone; each change is one amixer call, the name one argument with its index"
ok "a capture switch is a capture side too: a playback level and switch with a capture switch only gets playback 0 % and off and the capture switch on, never 100 %; an exclusive capture switch is not switched"

[ -e "$tmp/pwned" ] || [ -e "$tmp/pwned2" ] || [ -e "$here/pwned3" ] || [ -e "$PWD/pwned3" ] && fail "a name was run as a command"
ok "names with a quote, \$(...) and ; are passed as text and run nothing"

want="amixer [-c] [3] [-q] [sset] ['Mic',0] [playback] [0%]
amixer [-c] [3] [-q] [sset] ['Mic',0] [playback] [mute]"
[ "$(sets | grep -e '\[-c\] \[3\]')" = "$want" ] || fail "card 3, saved: the sets were $(sets | grep -e '\[-c\] \[3\]')"
grep -q -e '^amixer \[-c\] \[4\] \[-q\]' "$tmp/calls" && fail "card 4, the bridge's own, its monitor off: changed"
grep -q -x -F "amixer [-c] [5] [-q] [sset] ['Speaker',0] [playback] [100%]" "$tmp/calls" || fail "card 5, named by an earlier line only: not set to the defaults"
ok "a card in sound-saved, or one the settings name with QFT8_LEVEL_CONTROL filled (the last line of each key counting), gets only its monitor turned off (0 % and off), and no sset at all when it is off already"

want="amixer [-c] [6] [-q] [sset] ['PCM',0] [playback] [100%]
amixer [-c] [6] [-q] [sset] ['PCM',0] [playback] [unmute]
amixer [-c] [6] [-q] [sset] ['PCM',0] [capture] [100%]
amixer [-c] [6] [-q] [sset] ['PCM',0] [capture] [cap]"
[ "$(sets | grep -e '\[-c\] \[6\]')" = "$want" ] || fail "a card whose only control is PCM, both ways: the sets were
$(sets | grep -e '\[-c\] \[6\]')"
want="amixer [-c] [7] [-q] [sset] ['PCM',0] [playback] [0%]
amixer [-c] [7] [-q] [sset] ['PCM',0] [playback] [mute]
amixer [-c] [7] [-q] [sset] ['PCM',0] [capture] [100%]
amixer [-c] [7] [-q] [sset] ['PCM',0] [capture] [cap]"
[ "$(sets | grep -e '\[-c\] \[7\]')" = "$want" ] || fail "PCM beside Speaker: the sets were
$(sets | grep -e '\[-c\] \[7\]')"
grep -q -e '^amixer \[-c\] \[8\] \[-q\]' "$tmp/calls" && fail "card 8: changed $(sets | grep -e '\[-c\] \[8\]')"
[ "$(cat "$loop_off/ps")" = off ] && [ "$(cat "$loop_on/ps")" = on ] || fail "card 8: a Loopback switch changed"
ok "a playback switch with no level beside Speaker and Mic (Loopback, off or on) is never set: no sset, it stays as it is"
ok "a control with both sides on a card with no other output with a level (PCM alone) is both an output and an input: 100 % and on both ways; beside Speaker it is an input whose playback side is the monitor: 0 % and off"

grep -q -e '^amixer \[-c\] \[1\] \[-q\]' "$tmp/calls" && grep -q -x -F "amixer [-c] [2] [-q] [sset] ['PCM',0] [playback] [unmute]" "$tmp/calls" ||
  fail "an invalid line in sound-saved (Device!, Other with a space) saved a card"
ok "an invalid line in sound-saved is ignored"

line() { printf 'bridge-levels: sound card %s (%s), control %s: %s\n' "$@"; }
want="$(line 1 Device Speaker 'playback set to 100 %')
$(line 1 Device Mic 'capture set to 100 %')
$(line 1 Device 'Auto Gain Control' 'playback switched off')"
[ "$(grep '(Device)' "$tmp/out")" = "$want" ] || fail "the lines said were
$(grep '(Device)' "$tmp/out")
not
$want"
grep -q -x -F "$(line 2 Other 'AUTO gain Control,1' 'capture switched off')" "$tmp/out" || fail "a control with an index: not said with it: $(cat "$tmp/out")"
grep -q -x -F "$(line 2 Other Line 'playback switched off')" "$tmp/out" || fail "a monitor switched off: not said"
[ "$(wc -l < "$tmp/out" | tr -d ' ')" = "$(sets | wc -l | tr -d ' ')" ] || fail "not one line for each change: $(cat "$tmp/out")"
ok "each change is said in one line"

run
[ "$rc" -eq 0 ] || fail "second run: exit $rc"
[ -z "$(sets)" ] || fail "second run: changed $(sets)"
[ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "second run: said $(cat "$tmp/out" "$tmp/err")"
ok "a second run changes nothing and prints nothing"

# No sound-saved: every USB card is unsaved.
fresh
mv "$root/etc/link705/sound-saved" "$tmp/sound-saved"
run
grep -q -x -F "amixer [-c] [3] [-q] [sset] ['Speaker',0] [playback] [100%]" "$tmp/calls" || fail "no sound-saved: card 3 not set: $(cat "$tmp/calls")"
grep -q -e '^amixer \[-c\] \[4\] \[-q\]' "$tmp/calls" && fail "no sound-saved: the bridge's own card was changed"
[ "$rc" -eq 0 ] || fail "no sound-saved: exit $rc"
mv "$tmp/sound-saved" "$root/etc/link705/sound-saved"
ok "no sound-saved file: every USB card is unsaved (the bridge's own still is not touched)"

# A sound-saved that is there but cannot be read: nothing is changed on any card.
if [ "$(id -u)" -eq 0 ]; then
  echo "# skipped as root (root reads a file of mode 000): an unreadable sound-saved"
else
  fresh
  chmod 000 "$root/etc/link705/sound-saved"
  run
  chmod 644 "$root/etc/link705/sound-saved"
  [ "$rc" -eq 1 ] || fail "unreadable sound-saved: exit $rc"
  [ -z "$(sets)" ] || fail "unreadable sound-saved: changed $(sets)"
  [ ! -s "$tmp/out" ] || fail "unreadable sound-saved: said on stdout $(cat "$tmp/out")"
  [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ] && grep -q 'sound-saved' "$tmp/err" || fail "unreadable sound-saved: not said in one line: $(cat "$tmp/err")"
  ok "a sound-saved that cannot be read: nothing is changed on any card, said in one line, exit 1"
fi

# Named with QFT8_LEVEL_CONTROL empty (as sound set leaves it): not the bridge's.
fresh
cp "$root/etc/link705/qft8-bridge.env" "$tmp/env.keep"
printf '%s\n' 'QFT8_SOUND_CARD=Bridge' 'QFT8_LEVEL_CONTROL=' 'QFT8_CAPTURE_CONTROL=Mic' > "$root/etc/link705/qft8-bridge.env"
run
grep -q -x -F "amixer [-c] [4] [-q] [sset] ['Speaker',0] [playback] [100%]" "$tmp/calls" || fail "named with no level control: card 4 not set to the defaults"
ok "a card the settings name with QFT8_LEVEL_CONTROL empty is not the bridge's own: it gets the defaults"

# A card named by its number in QFT8_SOUND_CARD counts too.
fresh
printf '%s\n' 'QFT8_SOUND_CARD=1' 'QFT8_LEVEL_CONTROL=Speaker' > "$root/etc/link705/qft8-bridge.env"
run
grep -q -e '^amixer \[-c\] \[1\] \[-q\]' "$tmp/calls" && fail "QFT8_SOUND_CARD=1: card 1 changed"
grep -q -e '^amixer \[-c\] \[4\] \[-q\]' "$tmp/calls" || fail "QFT8_SOUND_CARD=1: card 4 not handled"
cp "$tmp/env.keep" "$root/etc/link705/qft8-bridge.env"
ok "a card the settings name by its number counts as the bridge's own"

# One control whose set fails: the others are still set; exit 1.
fresh
: > "$mixer/1/c/$mic_k/fail"
run
[ "$rc" -eq 1 ] || fail "a set that fails: exit $rc"
grep -q -x -F "amixer [-c] [1] [-q] [sset] ['Speaker',0] [playback] [100%]" "$tmp/calls" &&
  grep -q -x -F "amixer [-c] [1] [-q] [sset] ['Auto Gain Control',0] [playback] [mute]" "$tmp/calls" &&
  grep -q -x -F "amixer [-c] [2] [-q] [sset] ['Last',0] [playback] [100%]" "$tmp/calls" || fail "a set that fails: the others were not set: $(cat "$tmp/calls")"
[ "$(grep '^bridge-levels' "$tmp/err")" = "bridge-levels: sound card 1 (Device), control Mic: could not set capture to 100 %" ] || fail "a set that fails: said $(cat "$tmp/err")"
grep -q '(Device), control Mic' "$tmp/out" && fail "a set that failed is said as done"
ok "an amixer that fails for one control: said, the others still set, exit 1"

# A card amixer cannot list: said, the others handled.
fresh
mkdir -p "$tmp/root2/proc/asound" "$tmp/root2/etc"
cp -R "$root/proc/asound/card1" "$tmp/root2/proc/asound/card1"
cp -R "$root/proc/asound/card1" "$tmp/root2/proc/asound/card9"
R="$tmp/root2" run
[ "$rc" -eq 1 ] || fail "a card amixer cannot list: exit $rc"
grep -q -x -F "amixer [-c] [1] [-q] [sset] ['Speaker',0] [playback] [100%]" "$tmp/calls" || fail "card 1 next to a card amixer cannot list: not handled"
grep -q 'sound card 9' "$tmp/err" || fail "a card amixer cannot list is not said: $(cat "$tmp/err")"
ok "a card amixer cannot list is said, and the other cards are handled (no settings file, no sound-saved: fine)"

# A card a control of which cannot be read: no control is taken for both an
# output and an input, nor for an input with a monitor: a control with both
# sides keeps its playback side as it is (never 100 %, never 0); its capture
# side is an input; the controls read get their defaults; one line says
# which card; exit 1.
fresh
R="$tmp/root3" run
[ "$rc" -eq 1 ] || fail "cards with a control not read: exit $rc: $(cat "$tmp/err")"
cardsets() { sets | grep -e "\[-c\] \[$1\]"; }
want="amixer [-c] [10] [-q] [sset] ['Mic',0] [playback] [0%]
amixer [-c] [10] [-q] [sset] ['Mic',0] [playback] [mute]"
[ "$(cardsets 10)" = "$want" ] || fail "card 10, read in full: the sets were $(cardsets 10)"
want="amixer [-c] [11] [-q] [sset] ['Mic',0] [capture] [100%]"
[ "$(cardsets 11)" = "$want" ] || fail "card 11: the sets were $(cardsets 11)"
for c in 12 13 14 16 17; do
  [ -z "$(cardsets $c)" ] || fail "card $c: changed $(cardsets $c)"
done
grep -q -F "$BOTH" "$tmp/calls" && fail "a name holding both quotes was passed to amixer"
grep -q -F 'Two' "$tmp/calls" && fail "a name with a line break was passed to amixer"
grep -q -e '^amixer \[-c\] \[15\] \[-q\]' "$tmp/calls" && fail "card 15, PCM alone at 100 % both ways: changed $(sets | grep -e '\[-c\] \[15\]')"
grep -q -F '(Codec3)' "$tmp/err" && fail "card 15, every control read: said $(cat "$tmp/err")"
grep -q -F '(Accent)' "$tmp/err" && fail "card 10, every control read: said $(cat "$tmp/err")"
for c in '11 (Sgetfail)' '12 (Quotes)' '13 (Nocaps)' '14 (Twolines)' '16 (SavedP)' '17 (Dup)'; do
  [ "$(grep -c -F "sound card $c" "$tmp/err")" = 1 ] && grep -F "sound card $c" "$tmp/err" | grep -q 'could not be read' ||
    fail "card $c: not said in one line: $(cat "$tmp/err")"
done
[ "$(wc -l < "$tmp/err" | tr -d ' ')" = 6 ] || fail "cards with a control not read: said $(cat "$tmp/err")"
ok "a card a control of which cannot be read (its sget fails, its name holds both quotes or a line break, its sget has no Capabilities line, or a control is listed twice): Mic's playback is left as it is (0 and off stays, 100 % and on stays), its capture set to 100 %; a saved card's joined PCM at 60 % is not touched; said in one line for the card; exit 1. An output with a name that is not ASCII is read, and its card is not said"
ok "a name holding both quotes, or a line break, is never passed to amixer"

# sound list on the same cards: Mic is a monitor only on the card read in full.
if command -v python3 >/dev/null; then
  fresh
  PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root3" LINK705_LIB="$here/../deploy/helpers" \
    bash "$here/../deploy/helpers/sound.sh" list > "$tmp/list" 2>"$tmp/list.err" || fail "sound list: exit $?: $(cat "$tmp/list.err")"
  got=$(python3 -c '
import json, sys
for card in json.load(open(sys.argv[1])):
    for c in card["controls"]:
        print(card["card"], c["name"], c["monitor"])
' "$tmp/list")
  want="Accent Mic True
Sgetfail Mic False
Quotes Mic False
Nocaps Mic False
Twolines Mic False
Codec3 PCM False
SavedP PCM False
Dup Mic False"
  [ "$(printf '%s\n' "$got" | grep -e ' Mic ' -e ' PCM ')" = "$want" ] || fail "sound list on the same cards: $got"
  printf '%s\n' "$got" | grep -q -F 'Spëaker' && fail "sound list shows a name that is not ASCII"
  ok "sound list on the same cards says monitor true for Mic only beside a readable output on a card read in full, false on a card not read in full (the page shows its playback) and for PCM alone, as bridge-levels treats them"
fi

mkdir -p "$tmp/none/proc/asound" "$tmp/nothing"
for r in "$tmp/none" "$tmp/nothing"; do
  R="$r" run
  [ "$rc" -eq 0 ] || fail "no sound card ($(basename "$r")): exit $rc"
  [ -s "$tmp/out" ] || [ -s "$tmp/err" ] && fail "no sound card ($(basename "$r")): said $(cat "$tmp/out" "$tmp/err")"
  [ -s "$tmp/calls" ] && fail "no sound card ($(basename "$r")): ran $(cat "$tmp/calls")"
done
ok "no sound card at all (or no /proc/asound): exit 0, nothing said, amixer not run"

# The Digirig Zero hat: a sound card that is not USB, id DigirigZero. Its own
# fake amixer answers cget and cset from one file per element (values last).
hroot="$tmp/hatroot"; hmix="$tmp/hatmix"
mkdir -p "$hroot/proc/asound/card0" "$hroot/proc/asound/card1" "$hroot/etc/link705" "$hmix"
echo DigirigZero > "$hroot/proc/asound/card0/id"; echo vc4hdmi > "$hroot/proc/asound/card1/id"
cat > "$tmp/bin/hatamixer" <<EOF
#!/usr/bin/env bash
{ printf 'amixer'; for a in "\$@"; do printf ' [%s]' "\$a"; done; echo; } >> "$tmp/calls"
[ "\$1 \$2" = "-c 0" ] || exit 1
shift 2; [ "\$1" != -q ] || shift
f="$hmix/\${2#name=}"; [ -f "\$f" ] || exit 1
case "\$1" in
  cget) cat "\$f" ;;
  cset) sed "s/^  : values=.*/  : values=\$3/" "\$f" > "\$f.new" && mv "\$f.new" "\$f" ;;
  *) exit 1 ;;
esac
EOF
chmod 755 "$tmp/bin/hatamixer"
hint() { printf '  ; type=INTEGER,access=rw---R--,values=2,min=0,max=%s,step=0\n  : values=%s\n' "$2" "$3" > "$hmix/$1"; }
hat_state() {
  hint "Output 1 Playback Volume" 36 30,30; hint "Output 2 Playback Volume" 36 0,0; hint "Mic PGA Volume" 8 6,6
  hint "PCM Volume" 192 152,152; hint "Capture Digital Volume" 192 192,192
  for m in "Left PGA Mux" "Right PGA Mux"; do
    printf "  ; type=ENUMERATED,access=rw------,values=1,items=2\n  ; Item #0 'Line 1'\n  ; Item #1 'Line 2'\n  : values=1\n" > "$hmix/$m"
  done
  for s in "Left Mixer Right Playback Switch" "Right Mixer Left Playback Switch" "Left Mixer Left Bypass Switch" \
    "Left Mixer Right Bypass Switch" "Right Mixer Left Bypass Switch" "Right Mixer Right Bypass Switch"; do
    printf '  ; type=BOOLEAN,access=rw------,values=1\n  : values=on\n' > "$hmix/$s"
  done
}
hval() { sed -n 's/^  : values=//p' "$hmix/$1"; }
hrun() {
  : > "$tmp/calls"
  env LINK705_ROOT="$hroot" LINK705_LIB="$here/../deploy/helpers" QFT8_AMIXER="$tmp/bin/hatamixer" \
    bash "$script" >"$tmp/out" 2>"$tmp/err"; rc=$?
}
hat_state; hrun
[ "$rc" -eq 0 ] || fail "the hat, not saved: exit $rc: $(cat "$tmp/err")"
[ "$(hval "Output 1 Playback Volume")" = 27,27 ] && [ "$(hval "Mic PGA Volume")" = 1,1 ] && [ "$(hval "PCM Volume")" = 192,192 ] &&
  [ "$(hval "Left PGA Mux")" = 0 ] && [ "$(hval "Right Mixer Right Bypass Switch")" = off ] || fail "the hat, not saved: not at its defaults"
grep -q -x 'hat: DigirigZero: Output 1 Playback Volume set to 27,27 (was 30,30)' "$tmp/out" || fail "the hat: the change not said: $(cat "$tmp/out")"
grep -q -e '\[1\]' "$tmp/calls" && fail "the hat run touched card 1"
hrun; [ ! -s "$tmp/out" ] && ! grep -q cset "$tmp/calls" || fail "the hat at its defaults: something set again: $(cat "$tmp/out")"
ok "the hat, not saved: the card's defaults put in force, each change said; a second run sets nothing; no other card touched"

hat_state; printf 'Device\nDigirigZero\n' > "$hroot/etc/link705/sound-saved"; hrun
[ "$rc" -eq 0 ] || fail "the hat, saved: exit $rc"
[ "$(hval "Output 1 Playback Volume")" = 30,30 ] && [ "$(hval "Mic PGA Volume")" = 6,6 ] || fail "the hat, saved: the owner's levels changed"
[ "$(hval "PCM Volume")" = 192,192 ] && [ "$(hval "Left Mixer Right Playback Switch")" = off ] && [ "$(hval "Right PGA Mux")" = 0 ] ||
  fail "the hat, saved: routing and cross-feed not put back"
ok "the hat, saved: its transmit and receive levels kept; routing, cross-feed and the hidden levels still put back"
rm -f "$hroot/etc/link705/sound-saved"

grep -v '^[[:space:]]*#' "$script" | grep -q -E '\b(eval|benchprobe|alsactl)\b|/dev/tty|/dev/serial' && fail "the script names eval, benchprobe, alsactl or a serial port"
grep -q -x -F 'amixer=${QFT8_AMIXER:-/usr/bin/amixer}' "$script" || fail "the script does not run /usr/bin/amixer"
grep -v '^[[:space:]]*#' "$script" | grep -q -E 'write_atomic|card_open|mktemp|\btee\b' && fail "the script writes something"
ok "the script runs amixer only, writes nothing, never eval, and names no serial port"
