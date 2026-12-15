#!/usr/bin/env bash
# Tests for deploy/helpers/sound.sh (installed as sound): list the USB sound
# devices' levels, set them and keep them across reboots, and qFT8's own
# transmit level. A made-up /proc/asound and /sys/class/sound under
# LINK705_ROOT, and fakes first on PATH that log each call, one argument per
# field, to $tmp/calls: amixer (answering from files under $tmp/mixer),
# alsactl, mount, findmnt, flock, systemctl, sync.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/sound.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; etc="$root/etc/link705"; envfile="$etc/qft8-bridge.env"
mkdir -p "$tmp/bin" "$tmp/lib" "$etc"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/helpers/hat-lib.sh" "$tmp/lib/hat-lib.sh"

# log <name>: the line a fake writes for its call.
log='{ printf "%s" "$0" | sed "s|.*/||"; for a in "$@"; do printf " [%s]" "$a"; done; echo; } >> "'"$tmp"'/calls"'
# The fake amixer. Each control of card N is a directory $tmp/mixer/N/c/<k>
# holding: spec (the one argument amixer must be given for it), sget (what
# amixer sget prints for it) and, to make its sset fail, fail. The Digirig
# Zero hat's elements are files $tmp/hat/N/<element name>, their cget lines
# (values last), answered by cget and rewritten by cset; a file
# $tmp/hat-fail makes every cset fail.
cat > "$tmp/bin/amixer" <<EOF
#!/usr/bin/env bash
$log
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
  cget) f="$tmp/hat/\$card/\${2#name=}"; [ -f "\$f" ] || exit 1; cat "\$f" ;;
  -q) if [ "\$2" = cset ]; then
        f="$tmp/hat/\$card/\${3#name=}"
        [ -f "\$f" ] && [ ! -e "$tmp/hat-fail" ] || exit 1
        sed "s/^  : values=.*/  : values=\$4/" "\$f" > "\$f.new" && mv "\$f.new" "\$f"
        exit 0
      fi
      [ "\$2" = sset ] || exit 1
      d=\$(find_control "\$3") || exit 1
      [ ! -e "\$d/fail" ] || { echo "amixer: Invalid command!" >&2; exit 1; } ;;
  *) exit 1 ;;
esac
EOF
cat > "$tmp/bin/alsactl" <<EOF
#!/bin/sh
$log
echo "alsactl with the card \$(cat "$tmp/opts")" >> "$tmp/calls"
[ ! -e "$tmp/store-fails" ] || { echo "alsactl: cannot open file" >&2; exit 1; }
exit 0
EOF
cat > "$tmp/bin/systemctl" <<EOF
#!/bin/sh
$log
echo "systemctl with the card \$(cat "$tmp/opts")" >> "$tmp/calls"
exit 0
EOF
# flock: for descriptor 8 (the radio lock) it says "taken" when $tmp/radio-busy exists.
cat > "$tmp/bin/flock" <<EOF
#!/bin/sh
$log
case "\$*" in *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOF
cat > "$tmp/bin/mount" <<EOF
#!/bin/sh
$log
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOF
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"

# card <N> <id> <usb|other> [<port> [<product>]]: a sound card in the made-up
# /proc/asound and, for USB, /sys/class/sound/card<N>/device: a link to its
# USB interface <port>:1.0, whose parent directory holds the product file.
card() {
  local n=$1 id=$2 kind=$3 port=${4:-} iface
  mkdir -p "$root/proc/asound/card$n" "$tmp/mixer/$n/c"
  printf '%s\n' "$id" > "$root/proc/asound/card$n/id"
  : > "$tmp/mixer/$n/scontrols"
  [ "$kind" = usb ] || return 0
  printf '0d8c:013c\n' > "$root/proc/asound/card$n/usbid"
  iface="$root/sys/devices/platform/soc/3f980000.usb/usb1/1-1/$port/$port:1.0"
  mkdir -p "$iface/sound/card$n" "$root/sys/class/sound"
  [ $# -lt 5 ] || printf '%s\n' "$5" > "${iface%/*}/product"
  ln -s "../../../$port:1.0" "$iface/sound/card$n/device"
  ln -s "../../devices/platform/soc/3f980000.usb/usb1/1-1/$port/$port:1.0/sound/card$n" "$root/sys/class/sound/card$n"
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

card 0 vc4hdmi other
control 0 PCM 0 "'PCM',0" '  Capabilities: pvolume pvolume-joined pswitch pswitch-joined' '  Playback channels: Mono' \
  '  Limits: Playback -10239 - 400' '  Mono: Playback -2000 [77%] [-20.00dB] [on]'

# The LiNK500MP's sound chip, as amixer -c Device scontents printed it (2026-12-01).
card 1 Device usb 1-1.2 'USB PnP Sound Device'
control 1 Speaker 0 "'Speaker',0" \
  '  Capabilities: pvolume pswitch pswitch-joined' \
  '  Playback channels: Front Left - Front Right' \
  '  Limits: Playback 0 - 151' \
  '  Mono:' \
  '  Front Left: Playback 151 [100%] [-0.06dB] [on]' \
  '  Front Right: Playback 151 [100%] [-0.06dB] [on]'
speaker_dir="$tmp/mixer/1/c/$k"
control 1 Mic 0 "'Mic',0" \
  '  Capabilities: pvolume pvolume-joined cvolume cvolume-joined pswitch pswitch-joined cswitch cswitch-joined' \
  '  Playback channels: Mono' \
  '  Capture channels: Mono' \
  '  Limits: Playback 0 - 127 Capture 0 - 16' \
  '  Mono: Playback 0 [0%] [0.00dB] [off] Capture 16 [100%] [23.81dB] [on]'
control 1 'Auto Gain Control' 0 "'Auto Gain Control',0" \
  '  Capabilities: pswitch pswitch-joined' \
  '  Playback channels: Mono' \
  '  Mono: Playback [on]'

# A second USB device, numbered after the first, with names from a hostile
# device: none of them may run anything, and those the rule refuses are left out.
mkdir -p "$tmp/a-folder-with-a-long-name-so-the-control-name-is-too-long"
PWNED="\$(touch $tmp/a-folder-with-a-long-name-so-the-control-name-is-too-long/pwned)"
SHORT='$(touch pwned2)'
card 3 Headset usb 1-1.3 "$(printf 'Head\tset\001 Pro\033[31m %s' "$(printf 'x%.0s' $(seq 1 80))")"
control 3 "$PWNED" 0 "'$PWNED',0" '  Capabilities: cvolume' '  Capture channels: Mono' '  Mono: Capture 3 [20%] [0.00dB] [on]'
control 3 "$SHORT" 0 "'$SHORT',0" '  Capabilities: cvolume' '  Capture channels: Mono' '  Mono: Capture 3 [20%] [0.00dB] [on]'
# A name with a line break: amixer prints it over two lines.
printf "Simple mixer control 'Two\nLines',0\n" >> "$tmp/mixer/3/scontrols"
control 3 "Line 'In'" 2 "\"Line 'In'\",2" '  Capabilities: cvolume cswitch' '  Capture channels: Front Left - Front Right' \
  '  Front Left: Capture 9 [56%] [3.00dB] [off]' '  Front Right: Capture 3 [19%] [-3.00dB] [on]'
control 3 "Both 'and\" quotes" 0 "\"Both 'and\" quotes\",0" '  Capabilities: cvolume' '  Mono: Capture 3 [20%] [0.00dB] [on]'
control 3 "$(printf 'x%.0s' $(seq 1 45))" 0 "'$(printf 'x%.0s' $(seq 1 45))',0" '  Capabilities: cvolume' '  Mono: Capture 3 [20%] [0.00dB] [on]'
control 3 "Caf$(printf '\303\251')" 0 "'Caf$(printf '\303\251')',0" '  Capabilities: cvolume' '  Mono: Capture 3 [20%] [0.00dB] [on]'
# A device with a common volume only: nothing this page sets.
control 3 Master 0 "'Master',0" '  Capabilities: volume volume-joined switch switch-joined' '  Mono: 5 [50%] [on]'
# A USB card numbered 10 comes after 3 (not after 1), with no product file.
card 10 Ten usb 1-1.4
control 10 Capture 1 "'Capture',1" '  Capabilities: cvolume cswitch' '  Capture channels: Front Left - Front Right' \
  '  Limits: Capture 0 - 31' '  Front Left: Capture 31 [100%] [12.00dB] [on]' '  Front Right: Capture 31 [100%] [12.00dB] [on]'
# A USB card whose ALSA id breaks the rule is not listed.
card 11 'bad id!' usb 1-1.5 'Bad'
# A card whose Speaker amixer lists but cannot show (its sget fails): Mic
# beside it is unsure (a monitor, or the card's way out), so not marked as
# a monitor: the page shows its playback for the owner to set.
card 12 Partial usb 1-1.6 'Partial'
printf "Simple mixer control 'Speaker',0\n" >> "$tmp/mixer/12/scontrols"
control 12 Mic 0 "'Mic',0" \
  '  Capabilities: pvolume pvolume-joined cvolume cvolume-joined pswitch pswitch-joined cswitch cswitch-joined' \
  '  Mono: Playback 0 [0%] [0.00dB] [off] Capture 16 [100%] [23.81dB] [on]'

reset() {
  rm -rf "${tmp:?}/run" "${tmp:?}/calls" "${tmp:?}/store-fails" "${tmp:?}/radio-busy" "${tmp:?}/out" "${tmp:?}/err"
  rm -f "$speaker_dir/fail"
  : > "$tmp/calls"; echo ro > "$tmp/opts"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
# run <args...>: the helper, its standard input from $tmp/in, from $tmp.
: > "$tmp/in"
run() { (cd "$tmp" && bash "$script" "$@" < "$tmp/in" > "$tmp/out" 2> "$tmp/err"); rc=$?; }
lines() { printf '%s\n' "$@" | tr '|' '\t' > "$tmp/in"; }
nothing_done() {
  grep -q -E '^(amixer .*\[sset\]|alsactl|mount|systemctl)' "$tmp/calls" && fail "$1: did something: $(calls)"
  return 0
}

# --- list ---
reset
run list
[ "$rc" -eq 0 ] || fail "list: exit $rc: $(cat "$tmp/err")"
python3 - "$tmp/out" <<'EOF' || fail "list: $(cat "$tmp/out")"
import json, sys
got = json.load(open(sys.argv[1]))
want = [
    {"card": "Device", "name": "USB PnP Sound Device", "usbid": "0d8c:013c", "port": "1-1.2", "controls": [
        {"name": "Speaker", "index": 0, "playback": 100, "capture": None,
         "playback_switch": True, "capture_switch": None, "monitor": False},
        {"name": "Mic", "index": 0, "playback": 0, "capture": 100,
         "playback_switch": False, "capture_switch": True, "monitor": True},
        {"name": "Auto Gain Control", "index": 0, "playback": None, "capture": None,
         "playback_switch": True, "capture_switch": None, "monitor": False}]},
    {"card": "Headset", "name": "Headset Pro[31m " + "x" * 48, "usbid": "0d8c:013c", "port": "1-1.3", "controls": [
        {"name": "$(touch pwned2)", "index": 0, "playback": None, "capture": 20,
         "playback_switch": None, "capture_switch": None, "monitor": False},
        {"name": "Line 'In'", "index": 2, "playback": None, "capture": 56,
         "playback_switch": None, "capture_switch": False, "monitor": False},
        {"name": "Master", "index": 0, "playback": None, "capture": None,
         "playback_switch": None, "capture_switch": None, "monitor": False}]},
    {"card": "Ten", "name": "Ten", "usbid": "0d8c:013c", "port": "1-1.4", "controls": [
        {"name": "Capture", "index": 1, "playback": None, "capture": 100,
         "playback_switch": None, "capture_switch": True, "monitor": False}]},
    {"card": "Partial", "name": "Partial", "usbid": "0d8c:013c", "port": "1-1.6", "controls": [
        {"name": "Mic", "index": 0, "playback": 0, "capture": 100,
         "playback_switch": False, "capture_switch": True, "monitor": False}]},
]
if got != want:
    print(json.dumps(got, indent=1))
    sys.exit(1)
EOF
ok "list: each USB card in card-number order, its name, usbid and port, each control's first-channel levels and switches, null for what it has not, and whether its playback side is the monitor (card-lib's sound_roles: Mic beside Speaker, not Mic on a card a control of which cannot be read)"
grep -q -e '^amixer \[-c\] \[0\]' "$tmp/calls" && fail "list: the HDMI card was asked about"
ok "list: a sound card that is not USB is not looked at"
[ -e "$tmp/a-folder-with-a-long-name-so-the-control-name-is-too-long/pwned" ] || [ -e "$tmp/pwned2" ] && fail "list: a control name was run"
grep -q 'Two' "$tmp/calls" && fail "list: a name with a line break was passed to amixer"
ok "list: names holding \$(...) run nothing; a name too long, with a line break, with both quotes or not ASCII is left out"
grep -q -E '^(amixer .*\[sset\]|alsactl|mount|findmnt|flock|systemctl)' "$tmp/calls" && fail "list: changed or opened something: $(calls)"
ok "list: changes nothing, takes no lock and does not open the card"

for r in "$tmp/none" "$tmp/nothing"; do
  mkdir -p "$r/proc/asound"; [ "$r" = "$tmp/nothing" ] && rm -rf "$r/proc"
  reset
  LINK705_ROOT="$r" run list
  [ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = "[]" ] || fail "list, no sound card ($(basename "$r")): exit $rc, printed $(cat "$tmp/out")"
done
ok "list: no sound card (or no /proc/asound): [] and exit 0"

# --- set ---
reset
lines 'Speaker|0|playback|80' 'Speaker|0|playback-switch|off' 'Mic|0|capture|50' 'Mic|0|capture-switch|on' \
  'Mic|0|playback-switch|on' 'Mic|0|playback|0' 'Auto Gain Control|0|playback-switch|off'
run set Device
[ "$rc" -eq 0 ] || fail "set: exit $rc: $(cat "$tmp/err")"
want="amixer [-c] [1] [scontrols]|amixer [-c] [1] [sget] ['Speaker',0]|amixer [-c] [1] [sget] ['Mic',0]|amixer [-c] [1] [sget] ['Auto Gain Control',0]|flock [-n] [8]|\
amixer [-c] [1] [-q] [sset] ['Speaker',0] [playback] [80%]|\
amixer [-c] [1] [-q] [sset] ['Speaker',0] [playback] [mute]|\
amixer [-c] [1] [-q] [sset] ['Mic',0] [capture] [50%]|\
amixer [-c] [1] [-q] [sset] ['Mic',0] [capture] [cap]|\
amixer [-c] [1] [-q] [sset] ['Mic',0] [playback] [unmute]|\
amixer [-c] [1] [-q] [sset] ['Mic',0] [playback] [0%]|\
amixer [-c] [1] [-q] [sset] ['Auto Gain Control',0] [playback] [mute]|\
flock [9]|mount [-o] [remount,rw] [/]|alsactl [-f] [$root/var/lib/alsa/asound.state] [store]|alsactl with the card rw|flock [9]|mount [-o] [remount,ro] [/]|"
[ "$(calls)" = "$want" ] || fail "set: calls were
$(calls)
not
$want"
[ ! -s "$tmp/out" ] || fail "set with no settings file: printed $(cat "$tmp/out")"
ok "set: the card's controls read first; then, under the radio lock, each line one amixer call in the order given (volume as a percentage, playback mute/unmute, capture cap/nocap), then alsactl store with the card open, then closed"

reset
lines "$SHORT|0|capture|5" "Line 'In'|2|capture-switch|on"
run set Headset
[ "$rc" -eq 0 ] || fail "set, odd names: exit $rc: $(cat "$tmp/err")"
grep -q -x -F "amixer [-c] [3] [-q] [sset] ['$SHORT',0] [capture] [5%]" "$tmp/calls" || fail "set: \$(...) name not passed as text: $(calls)"
grep -q -x -F "amixer [-c] [3] [-q] [sset] [\"Line 'In'\",2] [capture] [cap]" "$tmp/calls" || fail "set: a name with a ' not passed in double quotes: $(calls)"
[ -e "$tmp/pwned2" ] && fail "set: a control name was run"
ok "set: a name holding \$(...) or a ' is one argument in amixer's quoting, and runs nothing"

# Every refusal: exit 2, no sset, no store, no mount.
refuse() {
  local what=$1; shift
  reset
  run "$@"
  [ "$rc" -eq 2 ] || fail "$what: exit $rc, not 2: $(cat "$tmp/err")"
  [ -s "$tmp/err" ] || fail "$what: no message"
  nothing_done "$what"
}
lines 'Mic|0|capture|50'
refuse "an id not present" set Nope
refuse "the HDMI card's id" set vc4hdmi
refuse "an id not of the rule" set 'bad id!'
refuse "an id with a slash" set ../card1
refuse "no id" set
refuse "two ids" set Device Ten
lines 'Bass|0|capture|50'; refuse "a control not listed" set Device
lines 'Capture|1|capture|7'; refuse "a control of another card" set Headset
lines 'Mic|1|capture|50'; refuse "a listed control with another index" set Device
lines 'Speaker|0|capture|50'; refuse "capture on Speaker" set Device
lines 'Speaker|0|capture-switch|on'; refuse "a capture switch on Speaker" set Device
lines 'Auto Gain Control|0|playback|50'; refuse "a volume on a switch-only control" set Device
lines 'Master|0|playback|50'; refuse "a common volume" set Headset
for v in 101 -1 1e2 '' ' 5' 5% 007 on; do
  lines "Mic|0|capture|$v"; refuse "capture $v" set Device
done
for v in yes 1 '' ON; do
  lines "Mic|0|capture-switch|$v"; refuse "capture-switch $v" set Device
done
lines 'Mic|0|volume|50'; refuse "an unknown kind" set Device
: > "$tmp/in"; refuse "an empty file of lines" set Device
lines 'Mic|0|capture'; refuse "a line with three fields" set Device
lines 'Mic|0|capture|50|x'; refuse "a line with five fields" set Device
lines 'Mic|0|capture|50' ''; refuse "an empty line" set Device
lines 'Mic||capture|50'; refuse "an empty index" set Device
printf 'Mic\t0\tcapture\t50\r\n' > "$tmp/in"; refuse "a line ending in CR" set Device
for _ in $(seq 1 201); do printf 'Mic\t0\tcapture\t50\n'; done > "$tmp/in"; refuse "201 lines" set Device
lines 'Mic|0|capture|50' 'Bass|0|capture|50'; refuse "one good line and one bad" set Device
ok "set: every refusal (id not present, not USB, not of the rule; control not listed or of another card; capability missing; 101, -1, 1e2; empty input; three or five fields; 201 lines) exits 2 with no sset, no store and no mount"

reset
for _ in $(seq 1 200); do printf 'Mic\t0\tcapture\t50\n'; done > "$tmp/in"
run set Device
[ "$rc" -eq 0 ] || fail "200 lines: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '\[sset\]' "$tmp/calls")" = 200 ] || fail "200 lines: not 200 sets"
printf 'Mic\t0\tcapture\t50' > "$tmp/in"
reset; run set Device
[ "$rc" -eq 0 ] && grep -q -F "['Mic',0] [capture] [50%]" "$tmp/calls" || fail "a last line without a line break: exit $rc: $(calls)"
ok "set: 200 lines are taken, and a last line without a line break"

reset; : > "$speaker_dir/fail"
lines 'Speaker|0|playback|80' 'Mic|0|capture|50'
run set Device
[ "$rc" -eq 1 ] || fail "a failing sset: exit $rc"
grep -q -F "['Mic',0] [capture] [50%]" "$tmp/calls" || fail "a failing sset: the next line was not set: $(calls)"
grep -q 'Speaker' "$tmp/err" || fail "a failing sset: not named: $(cat "$tmp/err")"
grep -q '^alsactl' "$tmp/calls" || fail "a failing sset: what was set is not kept: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "a failing sset: card left writable"
ok "set: a failing amixer call is named, the rest still set and kept, and the exit is 1"

reset
lines 'Mic|0|capture|50'
: > "$tmp/radio-busy"
run set Device
[ "$rc" -eq 1 ] || fail "set, lock held: exit $rc"
nothing_done "set, lock held"
ok "set: with the radio lock held by another action, exit 1 and nothing set"

# --- the card's saved file ---
saved="$etc/sound-saved"
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
reset; rm -f "$saved"
lines 'Mic|0|capture|50'
run set Device
[ "$rc" -eq 0 ] || fail "saved: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$saved")" = Device ] || fail "saved: the file holds $(cat "$saved" 2>&1)"
[ "$(mode_of "$saved")" = 644 ] || fail "saved: mode $(mode_of "$saved")"
ok "set: the card's id is added to /etc/link705/sound-saved (mode 0644), so the defaults no longer touch it"

reset
run set Device
[ "$(cat "$saved")" = Device ] || fail "saved twice: the file holds $(cat "$saved")"
lines "Line 'In'|2|capture|5"
reset; run set Headset
[ "$(cat "$saved")" = $'Device\nHeadset' ] || fail "a second card: the file holds $(cat "$saved")"
printf 'Device\nnot an id!' > "$saved"
reset; run set Headset
[ "$rc" -eq 0 ] && [ "$(cat "$saved")" = $'Device\nnot an id!\nHeadset' ] || fail "a file without a final line break: exit $rc, holds $(cat "$saved")"
ok "set: an id saved twice is one line; another card's id is added after it; the other lines are kept, a missing final line break added"

reset; printf 'Device\n' > "$saved"; ls -i "$saved" | awk '{print $1}' > "$tmp/inode"
lines 'Mic|0|capture|50'
run set Device
[ "$(ls -i "$saved" | awk '{print $1}')" = "$(cat "$tmp/inode")" ] || fail "an id already saved: the file was rewritten"
ok "set: a file that already holds the id is not rewritten"

reset; rm -f "$saved"; : > "$tmp/store-fails"
run set Device
[ "$rc" -eq 1 ] || fail "store fails, saved: exit $rc"
[ ! -e "$saved" ] || fail "store fails: the id was saved: $(cat "$saved")"
ok "set: when the store fails the id is not added"

reset; rm -f "$saved"
# The id is written with the card open: a chmod first on PATH sees the card's state.
printf '#!/bin/sh\necho "chmod with the card $(cat "%s/opts")" >> "%s/calls"\nexec /bin/chmod "$@"\n' "$tmp" "$tmp" > "$tmp/bin/chmod"
/bin/chmod 0755 "$tmp/bin/chmod"
run set Device
rm -f "$tmp/bin/chmod"
grep -q -x 'chmod with the card rw' "$tmp/calls" || fail "saved: not written with the card open: $(calls)"
grep -q -x 'chmod with the card ro' "$tmp/calls" && fail "saved: written with the card closed: $(calls)"
ok "set: the id is written atomically with the card open"

# --- the bridge's own levels handed over ---
mkdir -p "$etc"
filled='# Settings for qft8-bridge.service.
QFT8_TX_VOLUME=70
QFT8_BRIDGE_NAME=Shack radio
QFT8_CAT_DEVICE=/dev/serial/by-id/usb-radio
QFT8_CAT_BAUD=9600
QFT8_RX_COMMAND=RX;
QFT8_SOUND_CARD=Device
QFT8_LEVEL_CONTROL=Speaker
QFT8_CAPTURE_CONTROL=Mic
# QFT8_SPEAKER_LEVEL=50%
QFT8_SPEAKER_LEVEL=100%
QFT8_CAPTURE_LEVEL=100%
QFT8_SOUND_CARD_OTHER=kept'
emptied='# Settings for qft8-bridge.service.
QFT8_TX_VOLUME=70
QFT8_BRIDGE_NAME=Shack radio
QFT8_CAT_DEVICE=/dev/serial/by-id/usb-radio
QFT8_CAT_BAUD=9600
QFT8_RX_COMMAND=RX;
QFT8_SOUND_CARD=
QFT8_LEVEL_CONTROL=
QFT8_CAPTURE_CONTROL=
# QFT8_SPEAKER_LEVEL=50%
QFT8_SPEAKER_LEVEL=
QFT8_CAPTURE_LEVEL=
QFT8_SOUND_CARD_OTHER=kept'
handover='sound: from now on the levels on this page are the ones in force; the bridge no longer sets its own before a start'
# Without a final line break, and with one: kept as it was.
for end in '' $'\n'; do
  reset
  printf '%s%s' "$filled" "$end" > "$envfile"; chmod 0644 "$envfile"
  lines 'Mic|0|capture|50'
  run set Device
  [ "$rc" -eq 0 ] || fail "handover: exit $rc: $(cat "$tmp/err")"
  [ "$(cat "$envfile"; echo x)" = "$emptied$end"x ] || fail "handover: the file is
$(cat "$envfile")"
  [ "$(cat "$tmp/out")" = "$handover" ] || fail "handover: printed $(cat "$tmp/out")"
  [ "$(stat -c %a "$envfile" 2>/dev/null || stat -f %Lp "$envfile")" = 644 ] || fail "handover: mode changed"
  # The file is written with the card open, after the store.
  c=$(calls)
  case "$c" in *"alsactl with the card rw|"*"flock [9]|mount [-o] [remount,ro] [/]|") ;; *) fail "handover: order: $c" ;; esac
  [ "$(cat "$tmp/opts")" = ro ] || fail "handover: card left writable"
done
ok "set: the five keys are emptied when filled, every other line byte for byte, with the card open; the handover line is printed"

reset
printf '%s\n' 'QFT8_TX_VOLUME=70' 'QFT8_SOUND_CARD=' 'QFT8_LEVEL_CONTROL=' 'QFT8_CAPTURE_CONTROL=' 'QFT8_SPEAKER_LEVEL=' 'QFT8_CAPTURE_LEVEL=100%' > "$envfile"
lines 'Mic|0|capture|50'
run set Device
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = "$handover" ] || fail "one key filled: exit $rc, printed $(cat "$tmp/out")"
grep -q -x 'QFT8_CAPTURE_LEVEL=' "$envfile" || fail "one key filled: not emptied: $(cat "$envfile")"
ok "set: one of the five filled is enough for the handover"

reset
printf '%s\n' 'QFT8_TX_VOLUME=70' 'QFT8_SOUND_CARD=' 'QFT8_LEVEL_CONTROL=' 'QFT8_CAPTURE_CONTROL=' 'QFT8_SPEAKER_LEVEL=' 'QFT8_CAPTURE_LEVEL=' > "$envfile"
before=$(ls -i "$envfile" | awk '{print $1}'); cp "$envfile" "$tmp/env.before"
run set Device
[ "$rc" -eq 0 ] || fail "five empty: exit $rc"
[ "$(ls -i "$envfile" | awk '{print $1}')" = "$before" ] && cmp -s "$envfile" "$tmp/env.before" || fail "five empty: the file was rewritten"
[ ! -s "$tmp/out" ] || fail "five empty: printed $(cat "$tmp/out")"
ok "set: a file with the five already empty is not rewritten and nothing is said"

reset; : > "$tmp/store-fails"
printf '%s' "$filled" > "$envfile"
run set Device
[ "$rc" -eq 1 ] || fail "store fails: exit $rc"
grep -q -x -F 'sound: the levels are set, but could not be kept for the next start' "$tmp/err" || fail "store fails: message: $(cat "$tmp/err")"
[ "$(cat "$envfile")" = "$filled" ] || fail "store fails: the settings file was changed"
[ ! -s "$tmp/out" ] || fail "store fails: printed $(cat "$tmp/out")"
[ "$(cat "$tmp/opts")" = ro ] || fail "store fails: card left writable"
ok "set: a failing store ends 1 with its message, the card closed and the bridge's keys left alone"

# --- tx-level ---
txenv='# Settings
QFT8_TX_VOLUME=70
QFT8_BRIDGE_NAME=Shack radio
QFT8_SOUND_CARD=Device'
reset
printf '%s' "$txenv" > "$envfile"
run tx-level 85
[ "$rc" -eq 0 ] || fail "tx-level: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$envfile")" = "${txenv/QFT8_TX_VOLUME=70/QFT8_TX_VOLUME=85}" ] || fail "tx-level: the file is
$(cat "$envfile")"
[ "$(cat "$tmp/out")" = 85 ] || fail "tx-level: printed $(cat "$tmp/out")"
want="flock [-n] [8]|flock [9]|mount [-o] [remount,rw] [/]|flock [9]|mount [-o] [remount,ro] [/]|systemctl [try-restart] [qft8-bridge]|systemctl with the card ro|"
[ "$(calls)" = "$want" ] || fail "tx-level: calls were
$(calls)
not
$want"
ok "tx-level: the line written with the card open under the radio lock, the rest byte for byte; the bridge try-restarted once the card is closed; the level printed"

reset
printf 'QFT8_BRIDGE_NAME=x\n' > "$envfile"
run tx-level 100
[ "$rc" -eq 0 ] && [ "$(cat "$envfile")" = $'QFT8_BRIDGE_NAME=x\nQFT8_TX_VOLUME=100' ] || fail "tx-level, no line yet: exit $rc: $(cat "$envfile")"
ok "tx-level: a file without the line gets it"

reset
printf 'QFT8_BRIDGE_NAME=x\nQFT8_SPEAKER_LEVEL=100%%' > "$envfile"
run tx-level 100
printf 'QFT8_BRIDGE_NAME=x\nQFT8_SPEAKER_LEVEL=100%%\nQFT8_TX_VOLUME=100\n' > "$tmp/want.env"
[ "$rc" -eq 0 ] && cmp -s "$envfile" "$tmp/want.env" || fail "tx-level, no final line break: exit $rc: $(od -c "$envfile")"
ok "tx-level: a file without a final line break keeps its last line and gets the new line on its own"

for v in 0 101 70% '' -5 1e2 007 'x'; do
  reset; printf '%s' "$txenv" > "$envfile"
  run tx-level "$v"
  [ "$rc" -eq 2 ] || fail "tx-level $v: exit $rc"
  [ "$(cat "$envfile")" = "$txenv" ] || fail "tx-level $v: the file changed"
  grep -q -E '^(flock|mount|systemctl)' "$tmp/calls" && fail "tx-level $v: did something: $(calls)"
done
reset; run tx-level; [ "$rc" -eq 2 ] || fail "tx-level with no level: exit $rc"
reset; run tx-level 5 6; [ "$rc" -eq 2 ] || fail "tx-level with two levels: exit $rc"
ok "tx-level: 0, 101, 70%, nothing, two levels refused: exit 2, nothing done"

reset; printf '%s' "$txenv" > "$envfile"; : > "$tmp/radio-busy"
run tx-level 50
[ "$rc" -eq 1 ] || fail "tx-level, lock held: exit $rc"
[ "$(cat "$envfile")" = "$txenv" ] || fail "tx-level, lock held: the file changed"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "tx-level, lock held: did something: $(calls)"
ok "tx-level: with the lock held by another action, exit 1 and nothing written"

# --- the Digirig Zero hat ---
# Card 20, not USB, id DigirigZero: its two levels as hat-lib reads them.
mkdir -p "$root/proc/asound/card20" "$tmp/hat/20"
echo DigirigZero > "$root/proc/asound/card20/id"
hint() { printf '  ; type=INTEGER,access=rw---R--,values=2,min=0,max=%s,step=0\n  : values=%s\n' "$2" "$3" > "$tmp/hat/20/$1"; }
hat_vals() { sed -n 's/^  : values=//p' "$tmp/hat/20/$1"; }
hint "Output 1 Playback Volume" 36 10,30; hint "Mic PGA Volume" 8 0,8
reset; run list
[ "$rc" -eq 0 ] || fail "list with the hat: exit $rc: $(cat "$tmp/err")"
got=$(python3 -I -c '
import json, sys
cards = json.load(open(sys.argv[1]))
h = cards[-1]
print(h["card"], h["name"], repr(h["usbid"]), repr(h["port"]), h.get("hat"))
for c in h["controls"]:
    print(c["name"], c["index"], c["playback"], c["capture"], c["playback_switch"], c["capture_switch"], c["monitor"])
print(sum(1 for c in cards if c["card"] == "DigirigZero"))
' "$tmp/out")
want="DigirigZero Digirig Zero (hat) '' '' True
Radio A 0 28 0 None None False
Radio B 0 83 100 None None False
1"
[ "$got" = "$want" ] || fail "list: the hat: $got"
nothing_done "list with the hat"
ok "list: the hat last, as Radio A and Radio B, each its transmit (playback) and receive (capture) level in percent, no switch, no monitor"

reset; printf 'Device\n' > "$etc/sound-saved"
lines 'Radio A|0|playback|50' 'Radio B|0|capture|25'
run set DigirigZero
[ "$rc" -eq 0 ] || fail "set on the hat: exit $rc: $(cat "$tmp/err")"
[ "$(hat_vals "Output 1 Playback Volume")" = 18,30 ] && [ "$(hat_vals "Mic PGA Volume")" = 0,2 ] ||
  fail "set on the hat: $(hat_vals "Output 1 Playback Volume") / $(hat_vals "Mic PGA Volume")"
grep -q '^alsactl with the card rw$' "$tmp/calls" || fail "set on the hat: the levels not stored with the card open: $(calls)"
[ "$(cat "$etc/sound-saved")" = "Device
DigirigZero" ] || fail "set on the hat: sound-saved: $(cat "$etc/sound-saved")"
ok "set on the hat: each radio's channel alone, by its exact value; stored with the card open; DigirigZero added to sound-saved"

for bad in 'Radio C|0|playback|5' 'Radio A|1|playback|5' 'Radio A|0|playback-switch|on' 'Radio A|0|capture|101' 'Speaker|0|playback|5' \
  "Radio A|0|playback|5|x"; do
  hint "Output 1 Playback Volume" 36 10,30
  reset; lines 'Radio B|0|playback|0' "$bad"; run set DigirigZero
  [ "$rc" -eq 2 ] || fail "set on the hat, '$bad': exit $rc"
  [ "$(hat_vals "Output 1 Playback Volume")" = 10,30 ] || fail "set on the hat, '$bad': the line before it was set"
  nothing_done "set on the hat, '$bad'"
done
ok "set on the hat: another radio, index, part, a level over 100 or another control refused (exit 2) before anything is set"

reset; : > "$tmp/hat-fail"; lines 'Radio A|0|playback|50'; run set DigirigZero
[ "$rc" -eq 1 ] && grep -q 'could not set: Radio A transmit' "$tmp/err" || fail "set on the hat, a failing cset: exit $rc: $(cat "$tmp/err")"
rm -f "$tmp/hat-fail"
rm -rf "$root/proc/asound/card20"
reset; lines 'Radio A|0|playback|50'; run set DigirigZero
[ "$rc" -eq 2 ] || fail "set on a hat that is not there: exit $rc"
ok "set on the hat: a failed cset is said (exit 1); a hat that is not there is refused (exit 2)"

# --- the rest ---
for a in '' bogus 'list x'; do
  reset
  # shellcheck disable=SC2086
  (cd "$tmp" && bash "$script" $a </dev/null >/dev/null 2>"$tmp/err"); rc=$?
  [ "$rc" -eq 2 ] && [ -s "$tmp/err" ] || fail "args '$a': exit $rc"
  nothing_done "args '$a'"
done
ok "no action, an unknown one, or list with an argument: exit 2"

grep -q -E '/dev/' "$tmp/calls" && fail "a call named something under /dev"
grep -v '^[[:space:]]*#' "$script" | grep -q -E '\b(eval|benchprobe)\b|/dev/tty|/dev/serial' && fail "the helper names eval, benchprobe or a serial port"
ok "no call opens anything under /dev; the helper never names eval, benchprobe or a serial port"
