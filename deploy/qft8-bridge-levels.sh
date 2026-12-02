#!/usr/bin/env bash
# bridge-levels: raise the receive level of every USB sound device that is at
# zero. Run by qft8-bridge.service as the user qft8 before every start, after
# the levels the settings name; a failure never stops the start.
#
# Why: a fresh card's LiNK500MP sound chip (ALSA card "Device") came up with
# its Mic capture level at 0 %, and the bridge received nothing until it was
# raised (2026-12-01). On the read-only card a level set by hand does not
# survive a reboot. The bridge no longer knows which radio is plugged in, so
# it cannot know which chip needs this: every USB sound device is looked at.
#
# For each ALSA sound card that is a USB device (it has
# /proc/asound/card<N>/usbid), for each simple mixer control that has a
# capture volume: if every capture channel reads [0%], the control's capture
# level is set to 100 %, and that is said in one line. A playback (transmit)
# level is never changed, nor a capture level that is not at zero, nor
# anything of a sound card that is not USB. It talks to amixer only.
#
# A control's name comes from the device. It is handed to amixer as one
# argument, quoted the way amixer reads it ('Name',index, or "Name",index for
# a name holding a '), never through eval or an unquoted expansion. A name
# amixer cannot be given that way (holding both quotes, or a line break) is
# left alone. The quoting is card-lib.sh's mixer_spec, shared with the Sound
# page's helper.
#
# LINK705_ROOT is put in front of /proc/asound (tests); QFT8_AMIXER replaces
# /usr/bin/amixer (tests); card-lib.sh is read from LINK705_LIB. Exit 0, or 1
# when amixer failed for a card or a control (the others are still handled).
set -u
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
amixer=${QFT8_AMIXER:-/usr/bin/amixer}
asound="$LINK705_ROOT/proc/asound"
rc=0

# capture_at_zero <sget output>: 0 when the control has a capture volume and
# every capture channel reads [0%]. A channel line holds the word Capture
# and, after it, the level in square brackets; on a line that also holds the
# playback side ("Mono: Playback 0 [0%] ... Capture 16 [100%] ...") only the
# part after the word counts.
capture_at_zero() {
  local line rest seen=no
  while IFS= read -r line; do
    case "$line" in "Simple mixer control "*) continue ;; esac
    case "$line" in *Capture*) ;; *) continue ;; esac
    rest=${line#*Capture}
    [[ "$rest" =~ \[([0-9]+)%\] ]] || continue
    seen=yes
    [ "${BASH_REMATCH[1]}" = 0 ] || return 1
  done <<< "$1"
  [ "$seen" = yes ]
}

for dir in "$asound"/card*; do
  n=${dir##*/card}
  case "$n" in ''|*[!0-9]*) continue ;; esac
  [ -d "$dir" ] && [ -e "$dir/usbid" ] || continue
  # card-lib.sh (mixer_spec) is read once a USB card is found: with none,
  # nothing of it is needed.
  if ! declare -F mixer_spec >/dev/null; then
    . "$LINK705_LIB/card-lib.sh" || { echo "bridge-levels: cannot read $LINK705_LIB/card-lib.sh" >&2; exit 1; }
  fi
  name=$(head -n 1 "$dir/id" 2>/dev/null)
  if ! controls=$("$amixer" -c "$n" scontrols 2>/dev/null); then
    echo "bridge-levels: amixer could not list the controls of sound card $n ($name)" >&2
    rc=1
    continue
  fi
  while IFS= read -r line; do
    [[ "$line" =~ ^Simple\ mixer\ control\ \'(.*)\',([0-9]+)$ ]] || continue
    control=${BASH_REMATCH[1]}
    index=${BASH_REMATCH[2]}
    spec=$(mixer_spec "$control" "$index") || continue
    said=$control
    [ "$index" = 0 ] || said="$control,$index"
    info=$("$amixer" -c "$n" sget "$spec" 2>/dev/null) || continue
    capture_at_zero "$info" || continue
    if "$amixer" -c "$n" -q sset "$spec" capture 100%; then
      echo "bridge-levels: the receive level of sound card $n ($name), control $said, was at zero: set to 100 %"
    else
      echo "bridge-levels: could not set the receive level of sound card $n ($name), control $said" >&2
      rc=1
    fi
  done <<< "$controls"
done
exit "$rc"
