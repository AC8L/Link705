#!/usr/bin/env bash
# Tests for deploy/helpers/hat-lib.sh: the Digirig Zero hat's sound levels.
# A made-up /proc/asound under LINK705_ROOT, and a fake amixer (QFT8_AMIXER)
# that keeps each element of card N in a file $tmp/mixer/N/<element name>
# (its cget lines, the values line last), answers cget from it, rewrites the
# values line on cset, and logs each call, one argument per field, to
# $tmp/calls. An element with a file "<name>.fail" fails its cset.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
lib="$here/../deploy/helpers/hat-lib.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin"
cat > "$tmp/bin/amixer" <<EOF
#!/usr/bin/env bash
{ printf 'amixer'; for a in "\$@"; do printf ' [%s]' "\$a"; done; echo; } >> "$tmp/calls"
[ "\$1" = -c ] || exit 1
card=\$2; shift 2
[ "\$1" != -q ] || shift
f="$tmp/mixer/\$card/\${2#name=}"
[ -f "\$f" ] || { echo "amixer: Cannot find the given element" >&2; exit 1; }
case "\$1" in
  cget) printf "numid=1,iface=MIXER,name='%s'\n" "\${2#name=}"; cat "\$f" ;;
  cset)
    [ ! -e "\$f.fail" ] || exit 1
    sed "s/^  : values=.*/  : values=\$3/" "\$f" > "\$f.new" && mv "\$f.new" "\$f" ;;
  *) exit 1 ;;
esac
EOF
chmod 755 "$tmp/bin/amixer"
export QFT8_AMIXER="$tmp/bin/amixer" LINK705_ROOT="$tmp/root"

# int <card> <name> <max> <v1>[,<v2>]; bool <card> <name> on|off;
# enum <card> <name> <value number>: one element.
int() {
  mkdir -p "$tmp/mixer/$1"
  printf '  ; type=INTEGER,access=rw---R--,values=%s,min=0,max=%s,step=0\n  : values=%s\n  | dBscale-min=-30.00dB,step=1.00dB,mute=0\n' \
    "$(tr -cd , <<< "$4" | wc -c | awk '{print $1 + 1}')" "$3" "$4" > "$tmp/mixer/$1/$2"
}
bool() { mkdir -p "$tmp/mixer/$1"; printf '  ; type=BOOLEAN,access=rw------,values=1\n  : values=%s\n' "$3" > "$tmp/mixer/$1/$2"; }
enum() {
  mkdir -p "$tmp/mixer/$1"
  printf "  ; type=ENUMERATED,access=rw------,values=1,items=4\n  ; Item #0 'Line 1'\n  ; Item #1 'Line 2'\n  ; Item #2 'Line 3'\n  ; Item #3 'Differential'\n  : values=%s\n" "$3" > "$tmp/mixer/$1/$2"
}
values() { sed -n 's/^  : values=//p' "$tmp/mixer/$1/$2"; }
# hat <card>: the hat's elements at the card's defaults.
hat() {
  rm -rf "${tmp:?}/mixer/$1"
  int "$1" "Output 1 Playback Volume" 36 27,27
  int "$1" "Output 2 Playback Volume" 36 0,0
  int "$1" "Mic PGA Volume" 8 1,1
  int "$1" "PCM Volume" 192 192,192
  int "$1" "Capture Digital Volume" 192 192,192
  enum "$1" "Left PGA Mux" 0
  enum "$1" "Right PGA Mux" 0
  for s in "Left Mixer Right Playback Switch" "Right Mixer Left Playback Switch" "Left Mixer Left Bypass Switch" \
    "Left Mixer Right Bypass Switch" "Right Mixer Left Bypass Switch" "Right Mixer Right Bypass Switch"; do
    bool "$1" "$s" off
  done
}
card() { mkdir -p "$tmp/root/proc/asound/card$1"; echo "$2" > "$tmp/root/proc/asound/card$1/id"; [ "${3:-}" != usb ] || echo 0d8c:0012 > "$tmp/root/proc/asound/card$1/usbid"; }
# in_lib <commands>: run in a fresh bash with the library read.
in_lib() { bash -c ". '$lib'; $1" > "$tmp/out" 2> "$tmp/err"; rc=$?; }

# --- hat_card ---
in_lib hat_card; [ "$rc" -eq 1 ] || fail "hat_card with no card: exit $rc, not 1"
card 0 Device usb; card 1 vc4hdmi
in_lib hat_card; [ "$rc" -eq 1 ] || fail "hat_card with no hat: exit $rc, not 1"
card 3 DigirigZero usb
in_lib hat_card; [ "$rc" -eq 1 ] || fail "hat_card took a USB device named DigirigZero"
card 2 DigirigZero
in_lib hat_card; [ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = 2 ] || fail "hat_card: exit $rc, '$(cat "$tmp/out")', not 2"
ok "hat_card: the card whose id is DigirigZero and that is not USB, else exit 1"

# --- hat_levels ---
hat 2
in_lib 'hat_levels 2'; [ "$rc" -eq 0 ] && [ "$(cat "$tmp/out")" = "75 75 13 13" ] || fail "hat_levels: '$(cat "$tmp/out")' exit $rc"
int 2 "Output 1 Playback Volume" 36 36,0; int 2 "Mic PGA Volume" 8 4,8
in_lib 'hat_levels 2'; [ "$(cat "$tmp/out")" = "100 0 50 100" ] || fail "hat_levels per channel: '$(cat "$tmp/out")'"
int 2 "Mic PGA Volume" 8 4
in_lib 'hat_levels 2'; [ "$rc" -eq 1 ] || fail "hat_levels took a one-channel Mic PGA"
rm "$tmp/mixer/2/Mic PGA Volume"
in_lib 'hat_levels 2'; [ "$rc" -eq 1 ] || fail "hat_levels with no Mic PGA: exit $rc"
ok "hat_levels: A and B transmit, A and B receive, in percent of each element's steps; 1 when one cannot be read"

# --- hat_set ---
hat 2; : > "$tmp/calls"
in_lib 'hat_set 2 B transmit 83'; [ "$rc" -eq 0 ] || fail "hat_set: exit $rc"
[ "$(values 2 "Output 1 Playback Volume")" = "27,30" ] || fail "hat_set B transmit 83: $(values 2 "Output 1 Playback Volume"), not 27,30 (0 dB on B, A kept)"
grep -q -F 'amixer [-c] [2] [-q] [cset] [name=Output 1 Playback Volume] [27,30]' "$tmp/calls" || fail "hat_set: the call: $(cat "$tmp/calls")"
in_lib 'hat_set 2 A receive 100'; [ "$(values 2 "Mic PGA Volume")" = "8,1" ] || fail "hat_set A receive 100: $(values 2 "Mic PGA Volume")"
# Every percentage comes back as itself after a set: the page shows what was saved.
for p in $(seq 0 100); do
  in_lib "hat_set 2 A transmit $p && hat_set 2 B receive $p && hat_levels 2"
  read -r tx _ _ rx < "$tmp/out"
  in_lib "hat_set 2 A transmit $tx && hat_set 2 B receive $rx && hat_levels 2"
  read -r tx2 _ _ rx2 < "$tmp/out"
  [ "$tx2" = "$tx" ] && [ "$rx2" = "$rx" ] || fail "$p %: read back $tx/$rx, set again, read $tx2/$rx2"
done
for bad in "2 C transmit 5" "2 A volume 5" "2 A transmit 101" "2 A transmit 07" "2 A transmit -1" "2 A transmit x"; do
  : > "$tmp/calls"; in_lib "hat_set $bad"
  [ "$rc" -ne 0 ] || fail "hat_set $bad: exit 0"
  ! grep -q cset "$tmp/calls" || fail "hat_set $bad: set something"
done
touch "$tmp/mixer/2/Output 1 Playback Volume.fail"
in_lib 'hat_set 2 A transmit 5'; [ "$rc" -ne 0 ] || fail "hat_set with a failing cset: exit 0"
ok "hat_set: one channel by its exact value, the other kept; a level read back is the one set; bad radio, level or percent refused; a failed cset is 1"

# --- hat_defaults ---
hat 2; : > "$tmp/calls"
in_lib 'hat_defaults 2 unsaved'; [ "$rc" -eq 0 ] && [ ! -s "$tmp/out" ] || fail "hat_defaults on defaults: exit $rc, said: $(cat "$tmp/out")"
! grep -q cset "$tmp/calls" || fail "hat_defaults set what was already at its default"
int 2 "Output 1 Playback Volume" 36 30,36; int 2 "Mic PGA Volume" 8 3,3; int 2 "PCM Volume" 192 152,152
enum 2 "Right PGA Mux" 3; bool 2 "Left Mixer Right Playback Switch" on; int 2 "Output 2 Playback Volume" 36 5,0
in_lib 'hat_defaults 2 saved'; [ "$rc" -eq 0 ] || fail "hat_defaults saved: exit $rc: $(cat "$tmp/err")"
[ "$(values 2 "Output 1 Playback Volume")" = "30,36" ] && [ "$(values 2 "Mic PGA Volume")" = "3,3" ] || fail "hat_defaults saved changed the owner's levels"
[ "$(values 2 "PCM Volume")" = "192,192" ] && [ "$(values 2 "Right PGA Mux")" = 0 ] && [ "$(values 2 "Left Mixer Right Playback Switch")" = off ] &&
  [ "$(values 2 "Output 2 Playback Volume")" = "0,0" ] || fail "hat_defaults saved: the fixed ones not put back"
[ "$(wc -l < "$tmp/out")" -eq 4 ] || fail "hat_defaults saved: not one line a change: $(cat "$tmp/out")"
grep -q -x 'hat: DigirigZero: Right PGA Mux set to Line 1 (was 3)' "$tmp/out" || fail "hat_defaults: the mux line: $(cat "$tmp/out")"
in_lib 'hat_defaults 2 unsaved'
[ "$(values 2 "Output 1 Playback Volume")" = "27,27" ] && [ "$(values 2 "Mic PGA Volume")" = "1,1" ] || fail "hat_defaults unsaved: the levels not put to the defaults (-3 dB, +3 dB)"
ok "hat_defaults: only what differs, one line each; saved keeps transmit and receive, unsaved sets them too"

hat 2; rm "$tmp/mixer/2/PCM Volume"; touch "$tmp/mixer/2/Left PGA Mux.fail"; enum 2 "Left PGA Mux" 1
int 2 "Mic PGA Volume" 8 5,5
in_lib 'hat_defaults 2 unsaved'; [ "$rc" -eq 1 ] || fail "hat_defaults with failures: exit $rc"
grep -q 'PCM Volume cannot be read' "$tmp/err" && grep -q 'Left PGA Mux could not be set' "$tmp/err" || fail "hat_defaults: failures not said: $(cat "$tmp/err")"
[ "$(values 2 "Mic PGA Volume")" = "1,1" ] || fail "hat_defaults stopped at the first failure"
int 2 "Output 2 Playback Volume" 36 4
in_lib 'hat_defaults 2 saved'; grep -q 'Output 2 Playback Volume has 1 channel' "$tmp/err" || fail "hat_defaults: a one-channel element not refused: $(cat "$tmp/err")"
[ "$(values 2 "Output 2 Playback Volume")" = 4 ] || fail "hat_defaults set a one-channel element with two values"
ok "hat_defaults: an element that cannot be read or set, or has other channels, is said and makes it 1; the rest are still done"
