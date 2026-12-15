# hat-lib.sh: the sound levels of the Digirig Zero hat, read by sound (the
# Sound page) and bridge-levels (the card's defaults). Sourced, under bash;
# installed as /usr/local/lib/link705/hat-lib.sh.
#
# The hat's sound card is one stereo ES8388 codec on the Pi's I2S, ALSA id
# DigirigZero: the left channel is radio A, the right radio B. It is not a
# USB device, so the rules for those (card-lib.sh's sound_roles) are not
# used: its controls are named here, by their exact ALSA names, and read and
# set as exact values with amixer cget and cset. Nothing else of the card is
# touched.
#
# What the Sound page shows, per radio (one channel of each):
#   transmit  Output 1 Playback Volume: 0 to 36, -30 dB to +6 dB in 1 dB
#             steps (30 is 0 dB)
#   receive   Mic PGA Volume: 0 to 8, 0 dB to +24 dB in 3 dB steps
# shown in percent of the steps (0 % the lowest, 100 % the highest).
#
# The card's defaults (hat_defaults). Always, saved by the owner or not
# (none of these is on the Sound page, and the hat is meant to be used with
# them): Output 2 at 0 (not wired), both PGA muxes on Line 1 (the radio
# inputs), the cross-feed and bypass switches off (radio A and B stay
# apart), PCM and Capture Digital at 0 dB. Unless the owner saved the hat's
# levels: transmit -3 dB (75 %) and receive +3 dB (13 %) on both radios,
# the levels that worked with the TX-500MP on the bench (2026-12-15, the
# hat's DIP 8 OFF: its -20 dB input attenuator on). Digirig's own defaults,
# -20 dB and 0 dB, are for a handheld (its limiter): such a radio needs its
# transmit level lowered on the Sound page.
#
# Set before sourcing, or the defaults are used:
#   LINK705_ROOT  put in front of /proc/asound (tests)
#   QFT8_AMIXER   the amixer program (default amixer, from PATH)

HAT_ID=DigirigZero
HAT_TX="Output 1 Playback Volume"
HAT_RX="Mic PGA Volume"
# The defaults: element, then its value as cset is given it.
HAT_FIXED=(
  "PCM Volume" 192,192
  "Capture Digital Volume" 192,192
  "Output 2 Playback Volume" 0,0
  "Left PGA Mux" "Line 1"
  "Right PGA Mux" "Line 1"
  "Left Mixer Right Playback Switch" off
  "Right Mixer Left Playback Switch" off
  "Left Mixer Left Bypass Switch" off
  "Left Mixer Right Bypass Switch" off
  "Right Mixer Left Bypass Switch" off
  "Right Mixer Right Bypass Switch" off
)
HAT_UNSAVED=(
  "$HAT_TX" 27,27
  "$HAT_RX" 1,1
)

_hat_amixer() { "${QFT8_AMIXER:-amixer}" "$@"; }

# hat_card: the number of the hat's sound card, on standard output; exit 1
# when there is none. Only a card whose id is DigirigZero and that is not a
# USB device (no usbid).
hat_card() {
  local dir n
  for dir in "${LINK705_ROOT:-}"/proc/asound/card*; do
    n=${dir##*/card}
    [[ "$n" =~ ^(0|[1-9][0-9]{0,2})$ ]] || continue
    [ -d "$dir" ] && [ ! -e "$dir/usbid" ] || continue
    [ "$(head -n 1 "$dir/id" 2>/dev/null)" = "$HAT_ID" ] || continue
    printf '%s\n' "$n"
    return 0
  done
  return 1
}

# hat_get <N> <element>: reads one element of card N into hat_type
# (INTEGER, BOOLEAN or ENUMERATED), hat_min, hat_max (integers only),
# hat_vals (an array, one value a channel: a number, on or off, or an item's
# number) and hat_items (an array, an enumerated element's item names by
# number). Returns 1 if amixer fails or prints something else.
hat_get() {
  local out line
  hat_type="" hat_min="" hat_max="" hat_vals=() hat_items=()
  out=$(_hat_amixer -c "$1" cget "name=$2" 2>/dev/null) || return 1
  while IFS= read -r line; do
    if [[ "$line" =~ ^\ \ \;\ type=([A-Z]+),.*values=[0-9]+(,min=(-?[0-9]+),max=(-?[0-9]+))? ]]; then
      hat_type=${BASH_REMATCH[1]} hat_min=${BASH_REMATCH[3]} hat_max=${BASH_REMATCH[4]}
    elif [[ "$line" =~ ^\ \ \;\ Item\ \#([0-9]+)\ \'(.*)\'$ ]]; then
      hat_items[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
    elif [[ "$line" =~ ^\ \ :\ values=([A-Za-z0-9,-]+)$ ]]; then
      IFS=, read -r -a hat_vals <<< "${BASH_REMATCH[1]}"
    fi
  done <<< "$out"
  [ -n "$hat_type" ] && [ "${#hat_vals[@]}" -gt 0 ] || return 1
  if [ "$hat_type" = INTEGER ]; then
    [[ "$hat_min" =~ ^-?[0-9]+$ && "$hat_max" =~ ^-?[0-9]+$ ]] && [ "$hat_max" -gt "$hat_min" ] || return 1
  fi
  return 0
}

# hat_value <value as cset is given it>: that value as hat_get reads it, for
# the element just read: an enumerated item's name becomes its number.
hat_value() {
  local i
  if [ "$hat_type" = ENUMERATED ]; then
    for i in "${!hat_items[@]}"; do
      [ "${hat_items[$i]}" != "$1" ] || { printf '%s' "$i"; return 0; }
    done
    return 1
  fi
  printf '%s' "$1"
}

# hat_percent <raw>: the percentage of the element just read (INTEGER).
hat_percent() { echo $(( (($1 - hat_min) * 100 + (hat_max - hat_min) / 2) / (hat_max - hat_min) )); }
# hat_raw <percent>: the raw value of a percentage, for the element just read.
hat_raw() { echo $(( hat_min + ($1 * (hat_max - hat_min) + 50) / 100 )); }

# hat_levels <N>: prints the four levels, in percent, as four words: radio A
# transmit, radio B transmit, radio A receive, radio B receive. Returns 1
# if one cannot be read (two channels, integers).
hat_levels() {
  local e out=()
  for e in "$HAT_TX" "$HAT_RX"; do
    hat_get "$1" "$e" && [ "$hat_type" = INTEGER ] && [ "${#hat_vals[@]}" -eq 2 ] || return 1
    [[ "${hat_vals[0]}" =~ ^-?[0-9]+$ && "${hat_vals[1]}" =~ ^-?[0-9]+$ ]] || return 1
    out+=("$(hat_percent "${hat_vals[0]}")" "$(hat_percent "${hat_vals[1]}")")
  done
  echo "${out[*]}"
}

# hat_set <N> A|B transmit|receive <percent 0-100>: one channel of one level;
# the other channel is kept as it is. Returns 1 on failure.
hat_set() {
  local e ch raw
  case "$3" in transmit) e=$HAT_TX ;; receive) e=$HAT_RX ;; *) return 1 ;; esac
  case "$2" in A) ch=0 ;; B) ch=1 ;; *) return 1 ;; esac
  [[ "$4" =~ ^(0|[1-9][0-9]?|100)$ ]] || return 1
  hat_get "$1" "$e" && [ "$hat_type" = INTEGER ] && [ "${#hat_vals[@]}" -eq 2 ] || return 1
  raw=$(hat_raw "$4")
  hat_vals[$ch]=$raw
  _hat_amixer -c "$1" -q cset "name=$e" "${hat_vals[0]},${hat_vals[1]}" >/dev/null
}

# hat_defaults <N> saved|unsaved: puts the card's defaults in force (see
# above): saved, the ones that always hold; unsaved, the levels too. Only
# what differs is set; each change is said in one line on standard output,
# each failure on standard error. Returns 1 if anything failed (the rest are
# still done).
hat_defaults() {
  local n=$1 rc=0 i e want got list=("${HAT_FIXED[@]}")
  [ "$2" = saved ] || list+=("${HAT_UNSAVED[@]}")
  for ((i = 0; i < ${#list[@]}; i += 2)); do
    e=${list[$i]}
    if ! hat_get "$n" "$e"; then
      echo "hat: $HAT_ID: $e cannot be read" >&2; rc=1; continue
    fi
    if ! want=$(hat_value "${list[$((i + 1))]}"); then
      echo "hat: $HAT_ID: $e has no item ${list[$((i + 1))]}" >&2; rc=1; continue
    fi
    # One value for each channel the element has (a boolean or an enum: one).
    got=$(IFS=,; echo "${hat_vals[*]}")
    [ "$hat_type" != INTEGER ] || [ "$(tr -cd , <<< "$want" | wc -c)" -eq $((${#hat_vals[@]} - 1)) ] || {
      echo "hat: $HAT_ID: $e has ${#hat_vals[@]} channel(s), not as expected" >&2; rc=1; continue; }
    [ "$got" != "$want" ] || continue
    if _hat_amixer -c "$n" -q cset "name=$e" "$want" >/dev/null; then
      echo "hat: $HAT_ID: $e set to ${list[$((i + 1))]} (was $got)"
    else
      echo "hat: $HAT_ID: $e could not be set to ${list[$((i + 1))]}" >&2; rc=1
    fi
  done
  return "$rc"
}
