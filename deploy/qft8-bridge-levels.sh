#!/usr/bin/env bash
# bridge-levels: the card's default sound levels, put in force on every USB
# sound device whose levels the owner has not saved. Run as the user qft8 by
# qft8-bridge.service before every start (after the levels the settings
# name), and as root by link705-sound-defaults.service when a USB sound
# device appears, at boot or when it is plugged in (after ALSA's own restore
# of that device). A failure never stops either.
#
# Why: a fresh card's LiNK500MP sound chip came up with Speaker at 29 % (the
# TX-500MP gives 0 W at 40 % and below), its Mic capture at 0 % and Auto
# Gain Control on (2026-12-02): the radio neither transmitted nor received.
#
# What each simple mixer control of each ALSA sound card that is a USB
# device (it has /proc/asound/card<N>/usbid) is, is decided by card-lib.sh's
# sound_roles, the same answer the Sound page gets. The defaults:
#   - an output's playback side (an output, or the playback side of a
#     control that is both): playback 100 %, its playback switch on.
#   - an input's capture side (an input, a monitor's, a both's or an
#     unsure's): capture
#     100 %, its capture switch on (an exclusive one, one source at a time,
#     is left alone).
#   - a monitor (the playback side of an input, which feeds the radio's
#     receive sound back into the transmit sound): playback 0 %, its
#     playback switch off. Set before the capture side is raised.
#   - unsure (both sides, on a card not read in full: a monitor or the
#     card's only way out, which cannot be told): its playback side is
#     left as it is, on every card, saved or not.
#   - AGC: every switch off; its volumes are left alone.
#   - none (no level of any kind: switches only, an enumerated control):
#     left alone.
# Only what differs from the default (read with sget first) is set, one
# amixer call each, and each change is said in one line: a run that changes
# nothing prints nothing.
#
# A card the owner saved keeps its levels: its ALSA id is a line of
# /etc/link705/sound-saved (written by the Sound page's Save; a line that is
# not an id is ignored, no file means none is saved), or it is the card the
# bridge's settings name with its own levels (QFT8_SOUND_CARD, by id or
# number, with QFT8_LEVEL_CONTROL filled: a card set up before 2026-12-01,
# whose levels bridge-radio sets). Only its monitor is kept off, as on every
# USB card: the Sound page does not show the monitor, so the owner cannot
# turn it off himself. A sound-saved that is there but cannot be read
# changes nothing on any card, and the exit is 1. Nothing is written
# anywhere: the defaults are put in force again each time, until the owner
# saves.
#
# A control's name comes from the device. It is handed to amixer as one
# argument, quoted the way amixer reads it (card-lib.sh's mixer_spec), never
# through eval or an unquoted expansion; a name mixer_spec refuses is left
# alone. A control that cannot be read (a name mixer_spec refuses or that
# amixer prints over two lines, an sget that fails or shows no Capabilities
# line, or a control listed twice: a name made to print as two lines that
# each look like a control) is left alone too, and the card is then not
# read in full: a control of it with both sides is unsure (sound_roles
# partial), its playback side left as it is; the card is said in one line
# and the exit is 1.
#
# The Digirig Zero hat, a sound card on the Pi's header and not USB, gets
# its own defaults (for the TX-500MP) from hat-lib.sh (read from LINK705_LIB; see there): a
# saved hat (its id DigirigZero in sound-saved) keeps its transmit and
# receive levels, and only what the Sound page does not show is put back.
#
# LINK705_ROOT is put in front of /proc/asound and /etc/link705 (tests);
# QFT8_AMIXER replaces /usr/bin/amixer (tests); card-lib.sh is read from
# LINK705_LIB. Exit 0, or 1 when amixer failed for a card or a control (the
# others are still handled).
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
amixer=${QFT8_AMIXER:-/usr/bin/amixer}
asound="$LINK705_ROOT/proc/asound"
saved_file="$LINK705_ROOT/etc/link705/sound-saved"
settings="$LINK705_ROOT/etc/link705/qft8-bridge.env"
rc=0

# setting <KEY>: the key's value in the bridge's settings (its last line),
# read as text, never sourced; empty without the file.
setting() { sed -n "s/^$1=//p" "$settings" 2>/dev/null | tail -n 1; }

# saved <N> <id>: 0 when the owner's levels rule this card.
bridge_card=$(setting QFT8_SOUND_CARD)
[ -n "$(setting QFT8_LEVEL_CONTROL)" ] || bridge_card=""
saved() {
  local line
  if [ -n "$bridge_card" ] && { [ "$bridge_card" = "$1" ] || [ "$bridge_card" = "$2" ]; }; then return 0; fi
  [ -r "$saved_file" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    [[ "$line" =~ ^[A-Za-z0-9_]{1,15}$ ]] && [ "$line" = "$2" ] && return 0
  done < "$saved_file"
  return 1
}

# read_parts <sget output>: sets caps_words (the Capabilities line's words),
# has_p, has_c, has_ps, has_cs (yes or no, from the Capabilities line), and p_ok, c_ok, ps_on, ps_off, cs_on, cs_off:
# yes when every channel line read has that level at 100 % (p_ok, c_ok) or
# that switch on or off; also p_zero, every playback level at 0 %. A part
# with no channel reading counts as not at its default. The heading line,
# which holds the device's name, is never read.
read_parts() {
  local line caps="" part
  local p_n=0 p_100=0 p_0=0 c_n=0 c_100=0 sp_n=0 sp_on=0 sc_n=0 sc_on=0
  while IFS= read -r line; do
    case "$line" in
      "Simple mixer control "*) continue ;;
      "  Capabilities:"*) caps=" ${line#*:} "; continue ;;
      "  Limits:"*) continue ;;
    esac
    [[ "$line" =~ ^\ \ [A-Za-z0-9\ ]+:\ (Playback|Capture)(\ |$) ]] || continue
    if [[ "$line" == *": Playback"* ]]; then
      part=${line#*: Playback}; part=${part%% Capture*}
      if [[ "$part" =~ \[([0-9]{1,3})%\] ]]; then
        p_n=$((p_n + 1))
        [ "${BASH_REMATCH[1]}" != 100 ] || p_100=$((p_100 + 1))
        [ "${BASH_REMATCH[1]}" != 0 ] || p_0=$((p_0 + 1))
      fi
      if [[ "$part" =~ \[(on|off)\] ]]; then
        sp_n=$((sp_n + 1)); [ "${BASH_REMATCH[1]}" != on ] || sp_on=$((sp_on + 1))
      fi
    fi
    if [[ "$line" == *" Capture"* ]]; then
      part=${line#* Capture}
      if [[ "$part" =~ \[([0-9]{1,3})%\] ]]; then
        c_n=$((c_n + 1)); [ "${BASH_REMATCH[1]}" != 100 ] || c_100=$((c_100 + 1))
      fi
      if [[ "$part" =~ \[(on|off)\] ]]; then
        sc_n=$((sc_n + 1)); [ "${BASH_REMATCH[1]}" != on ] || sc_on=$((sc_on + 1))
      fi
    fi
  done <<< "$1"
  caps_words=${caps# }; caps_words=${caps_words% }
  has_p=no has_c=no has_ps=no has_cs=no
  case "$caps" in *" pvolume "*) has_p=yes ;; esac
  case "$caps" in *" cvolume "*) has_c=yes ;; esac
  case "$caps" in *" pswitch "*) has_ps=yes ;; esac
  # A capture switch of an exclusive group (one source at a time) is not a
  # plain on and off: left alone.
  case "$caps" in *" cswitch-exclusive "*) ;; *" cswitch "*) has_cs=yes ;; esac
  p_ok=no p_zero=no c_ok=no ps_on=no ps_off=no cs_on=no cs_off=no
  all "$p_n" "$p_100" && p_ok=yes
  all "$p_n" "$p_0" && p_zero=yes
  all "$c_n" "$c_100" && c_ok=yes
  all "$sp_n" "$sp_on" && ps_on=yes
  [ "$sp_n" -gt 0 ] && [ "$sp_on" -eq 0 ] && ps_off=yes
  all "$sc_n" "$sc_on" && cs_on=yes
  [ "$sc_n" -gt 0 ] && [ "$sc_on" -eq 0 ] && cs_off=yes
  return 0
}

# all <count> <of them>: 0 when there is at least one, and every one is.
all() { [ "$1" -gt 0 ] && [ "$1" -eq "$2" ]; }

# change <direction> <value> <what was done>: one amixer call for the control
# in hand (n, name, spec, said); said in one line, or its failure on stderr.
change() {
  if "$amixer" -c "$n" -q sset "$spec" "$1" "$2"; then
    echo "bridge-levels: sound card $n ($name), control $said: $3"
  else
    echo "bridge-levels: sound card $n ($name), control $said: could not set $4" >&2
    rc=1
  fi
}

# A list of saved devices that cannot be read could hold the one whose levels
# the owner saved: nothing is changed anywhere rather than 100 % put over them.
if [ -e "$saved_file" ] && [ ! -r "$saved_file" ]; then
  echo "bridge-levels: $saved_file cannot be read: no sound levels were changed" >&2
  exit 1
fi

for dir in "$asound"/card*; do
  n=${dir##*/card}
  case "$n" in ''|*[!0-9]*) continue ;; esac
  [ -d "$dir" ] && [ -e "$dir/usbid" ] || continue
  name=$(head -n 1 "$dir/id" 2>/dev/null)
  is_saved=no
  saved "$n" "$name" && is_saved=yes
  # card-lib.sh (mixer_spec, sound_roles) is read once a USB card is found:
  # with none, nothing of it is needed.
  if ! declare -F mixer_spec >/dev/null; then
    . "$LINK705_LIB/card-lib.sh" || { echo "bridge-levels: cannot read $LINK705_LIB/card-lib.sh" >&2; exit 1; }
  fi
  if ! controls=$("$amixer" -c "$n" scontrols 2>/dev/null); then
    echo "bridge-levels: amixer could not list the controls of sound card $n ($name)" >&2
    rc=1
    continue
  fi
  # Every control read first: what one is depends on the others. A control
  # that cannot be read (a name amixer cannot be given, or printed over two
  # lines; an sget that fails or has no Capabilities line; a control listed
  # twice) is left alone, and the card is not read in full: then a control
  # with both sides is unsure (sound_roles partial), its playback side left
  # as it is.
  c_spec=() c_said=() c_info=() list="" full=full seen=$'\n'
  while IFS= read -r line; do
    if ! [[ "$line" =~ ^Simple\ mixer\ control\ \'(.*)\',([0-9]+)$ ]]; then
      [ -z "$line" ] || full=partial
      continue
    fi
    control=${BASH_REMATCH[1]}
    index=${BASH_REMATCH[2]}
    spec=$(mixer_spec "$control" "$index") || { full=partial; continue; }
    case "$seen" in *$'\n'"$spec"$'\n'*) full=partial; continue ;; esac
    seen="$seen$spec"$'\n'
    info=$("$amixer" -c "$n" sget "$spec" 2>/dev/null) || { full=partial; continue; }
    read_parts "$info"
    [ -n "$caps_words" ] || { full=partial; continue; }
    said=$control
    [ "$index" = 0 ] || said="$control,$index"
    c_spec+=("$spec") c_said+=("$said") c_info+=("$info")
    list="$list$caps_words"$'\t'"$control"$'\n'
  done <<< "$controls"
  if [ "$full" = partial ]; then
    echo "bridge-levels: sound card $n ($name): a control could not be read; the others get their defaults, but a control with both sides keeps its playback side as it is (a monitor or the way out, which cannot be told)" >&2
    rc=1
  fi
  [ "${#c_spec[@]}" -gt 0 ] || continue
  roles=()
  while IFS= read -r role; do roles+=("$role"); done < <(printf '%s' "$list" | sound_roles "$full")
  for i in "${!c_spec[@]}"; do
    spec=${c_spec[$i]} said=${c_said[$i]} role=${roles[$i]:-none}
    read_parts "${c_info[$i]}"
    # A saved card: only its monitor.
    [ "$is_saved" = no ] || [ "$role" = monitor ] || continue
    case "$role" in
      agc)
        [ "$has_ps" = no ] || [ "$ps_off" = yes ] || change playback mute "playback switched off" "the playback switch off"
        [ "$has_cs" = no ] || [ "$cs_off" = yes ] || change capture nocap "capture switched off" "the capture switch off" ;;
      monitor)
        [ "$has_p" = no ] || [ "$p_zero" = yes ] || change playback 0% "playback set to 0 %" "playback to 0 %"
        [ "$has_ps" = no ] || [ "$ps_off" = yes ] || change playback mute "playback switched off" "the playback switch off" ;;
      output|both)
        [ "$has_p" = no ] || [ "$p_ok" = yes ] || change playback 100% "playback set to 100 %" "playback to 100 %"
        [ "$has_ps" = no ] || [ "$ps_on" = yes ] || change playback unmute "playback switched on" "the playback switch on" ;;
    esac
    [ "$is_saved" = no ] || continue
    case "$role" in
      input|monitor|both|unsure)
        [ "$has_c" = no ] || [ "$c_ok" = yes ] || change capture 100% "capture set to 100 %" "capture to 100 %"
        [ "$has_cs" = no ] || [ "$cs_on" = yes ] || change capture cap "capture switched on" "the capture switch on" ;;
    esac
  done
done

# The Digirig Zero hat (a sound card on the Pi's header, not USB): its own
# defaults, from hat-lib.sh. Saved or not, what the Sound page does not show
# (routing, cross-feed off); not saved, the transmit and receive levels too.
if [ -r "$LINK705_LIB/hat-lib.sh" ]; then
  QFT8_AMIXER=$amixer
  . "$LINK705_LIB/hat-lib.sh"
  if n=$(hat_card); then
    if saved "$n" "$HAT_ID"; then hat_defaults "$n" saved || rc=1
    else hat_defaults "$n" unsaved || rc=1
    fi
  fi
fi
exit "$rc"
