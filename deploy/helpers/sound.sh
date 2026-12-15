#!/usr/bin/env bash
# sound list | set <ALSA id> | tx-level <1-100>: the levels of the USB sound
# devices and of the Digirig Zero hat, for the Sound page. Run through sudo by the web page: its user is
# not in the audio group and cannot touch a mixer itself.
# Exit 0 done, 1 failed, 2 refused input (nothing changed).
#
#   list          prints JSON: one entry per USB sound card, in card-number
#                 order: {"card", "name", "usbid", "port", "controls"}, each
#                 control {"name", "index", "playback", "capture",
#                 "playback_switch", "capture_switch", "monitor"}. A level is
#                 the percentage of the first channel that has it, a switch
#                 true or false; null when the control has no such thing (by
#                 its Capabilities line). monitor: true when the control's
#                 playback side is the monitor (card-lib.sh's sound_roles,
#                 the rule bridge-levels keeps it off by); the page shows no
#                 playback part for it. Changes nothing and opens nothing.
#                 The Digirig Zero hat (hat-lib.sh), when there, comes last:
#                 card DigirigZero, "hat": true, usbid and port empty, and
#                 two controls, Radio A and Radio B (index 0), each with a
#                 playback level (its transmit level) and a capture level
#                 (its receive level), no switch, no monitor.
#   set <id>      reads changes from standard input, one a line:
#                   <control><TAB><index><TAB><what><TAB><value>
#                 For the hat (id DigirigZero): control Radio A or Radio B,
#                 index 0, what playback or capture only; each sets that
#                 radio's channel alone (hat_set).
#                 what: playback or capture (0 to 100), playback-switch or
#                 capture-switch (on or off); at most 200 lines. Sets each in
#                 the order given, then keeps all levels for the next start
#                 (alsactl store, with the card open), and adds the card's
#                 id to /etc/link705/sound-saved, so that the card's default
#                 levels (bridge-levels) no longer touch it. Then the
#                 bridge's own levels in its settings file are emptied, so
#                 that it no longer sets them before a start: from then on
#                 the levels saved here are the ones in force.
#   tx-level <n>  QFT8_TX_VOLUME, the level qFT8 itself asks for; the bridge
#                 is restarted if it runs, so that the level is in force.
#
# Everything that comes from a device (ALSA ids, product names, control
# names, what amixer prints) or from standard input is checked against what
# the system lists now and compared as whole strings. Each value is passed as
# one argument, never through eval or a shell. Nothing here opens a serial
# port or sends anything to a radio.
set -u
# Bytes, not letters of some locale, so the rules below mean what they say.
export LC_ALL=C
unset CDPATH
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
asound="$LINK705_ROOT/proc/asound"
sysclass="$LINK705_ROOT/sys/class/sound"
envfile="$LINK705_ROOT/etc/link705/qft8-bridge.env"
statefile="$LINK705_ROOT/var/lib/alsa/asound.state"
savedfile="$LINK705_ROOT/etc/link705/sound-saved"
MAX_LINES=200
# The bridge's own levels: set by bridge-radio before every start when filled.
BRIDGE_LEVEL_KEYS="QFT8_SOUND_CARD QFT8_LEVEL_CONTROL QFT8_CAPTURE_CONTROL QFT8_SPEAKER_LEVEL QFT8_CAPTURE_LEVEL"

refuse() { echo "sound: $1" >&2; exit 2; }
usage() { refuse "usage: sound list | set <ALSA id> (the changes on standard input) | tx-level <1-100>"; }

# id_ok <id>: an ALSA card id, 1 to 15 of A-Z a-z 0-9 _.
id_ok() { [[ "$1" =~ ^[A-Za-z0-9_]{1,15}$ ]]; }
# name_ok <name>: a control name this page handles: 1 to 44 printable ASCII
# characters (mixer_spec refuses one holding both quotes).
printable='^[ -~]{1,44}$'
name_ok() { [[ "$1" =~ $printable ]]; }
# percent_ok <value>: a whole number 0 to 100, written plainly.
percent_ok() { [[ "$1" =~ ^(0|[1-9][0-9]?|100)$ ]]; }

[ $# -ge 1 ] || usage
action=$1; shift
case "$action" in
  list) [ $# -eq 0 ] || usage ;;
  set)
    [ $# -eq 1 ] || usage
    id_ok "$1" || refuse "not a sound card's id: $1" ;;
  tx-level)
    [ $# -eq 1 ] || usage
    [[ "$1" =~ ^([1-9][0-9]?|100)$ ]] || refuse "qFT8's transmit level is a whole number from 1 to 100" ;;
  *) usage ;;
esac

. "$LINK705_LIB/card-lib.sh"
. "$LINK705_LIB/hat-lib.sh"

# usb_cards: "<N> <id>" for each USB sound card whose id is of the rule, in
# card-number order. A card that is not USB (no usbid) is never named.
usb_cards() {
  local dir n id
  for dir in "$asound"/card*; do
    n=${dir##*/card}
    [[ "$n" =~ ^(0|[1-9][0-9]{0,2})$ ]] || continue
    [ -d "$dir" ] && [ -e "$dir/usbid" ] || continue
    id=$(head -n 1 "$dir/id" 2>/dev/null) || continue
    id_ok "$id" || continue
    printf '%s %s\n' "$n" "$id"
  done | sort -n
}

# parse_levels <sget output>: sets lv_p, lv_c (a percentage or empty) and
# lv_ps, lv_cs (on, off or empty) from the first channel line that has each,
# and lv_caps (" <word> <word> ", the Capabilities line). The heading line,
# which holds the device's name, is never read.
parse_levels() {
  local line part
  lv_caps=" " lv_p="" lv_c="" lv_ps="" lv_cs=""
  while IFS= read -r line; do
    case "$line" in
      "Simple mixer control "*) continue ;;
      "  Capabilities:"*) lv_caps=" ${line#*:} "; continue ;;
      *" channels:"*|*"Limits:"*) continue ;;
    esac
    # "  Mono: Playback 0 [0%] [0.00dB] [off] Capture 16 [100%] [23.81dB] [on]":
    # the playback part ends where the capture part begins.
    if [[ "$line" == *": Playback"* ]]; then
      part=${line#*: Playback}; part=${part%% Capture*}
      if [ -z "$lv_p" ] && [[ "$part" =~ ^\ -?[0-9]+\ \[([0-9]{1,3})%\] ]]; then lv_p=${BASH_REMATCH[1]}; fi
      if [ -z "$lv_ps" ] && [[ "$part" =~ \[(on|off)\] ]]; then lv_ps=${BASH_REMATCH[1]}; fi
    fi
    if [[ "$line" == *" Capture"* ]]; then
      part=${line#* Capture}
      if [ -z "$lv_c" ] && [[ "$part" =~ ^\ -?[0-9]+\ \[([0-9]{1,3})%\] ]]; then lv_c=${BASH_REMATCH[1]}; fi
      if [ -z "$lv_cs" ] && [[ "$part" =~ \[(on|off)\] ]]; then lv_cs=${BASH_REMATCH[1]}; fi
    fi
  done <<< "$1"
  percent_ok "$lv_p" || lv_p=""
  percent_ok "$lv_c" || lv_c=""
  case "$lv_caps" in *" pvolume "*) ;; *) lv_p="" ;; esac
  case "$lv_caps" in *" cvolume "*) ;; *) lv_c="" ;; esac
  case "$lv_caps" in *" pswitch "*) ;; *) lv_ps="" ;; esac
  case "$lv_caps" in *" cswitch "*) ;; *) lv_cs="" ;; esac
}

# read_controls <N>: the controls of sound card N whose names pass the rule,
# in amixer's order, into the arrays c_name, c_index, c_spec, c_caps, c_p,
# c_c, c_ps, c_cs, and c_mon (yes when its playback side is the monitor).
# A control amixer cannot show is left out. What a control is comes from
# card-lib's sound_roles over every control amixer can be given and can
# show, those the rule leaves out too, as bridge-levels reads them: a card
# one control of which cannot be read (a name amixer cannot be given, or
# printed over two lines; an sget that fails or has no Capabilities line; a
# control listed twice) is not read in full: a control of it with both
# sides is unsure, not a monitor, so the page shows its playback side.
# Returns 1 if amixer cannot list the card's controls.
read_controls() {
  local n=$1 list line name index spec info i dup full=full roles=() all="" seen=() pos=() k=0
  c_name=() c_index=() c_spec=() c_caps=() c_p=() c_c=() c_ps=() c_cs=() c_mon=()
  list=$(amixer -c "$n" scontrols 2>/dev/null) || return 1
  while IFS= read -r line; do
    if ! [[ "$line" =~ ^Simple\ mixer\ control\ \'(.*)\',([0-9]+)$ ]]; then
      [ -z "$line" ] || full=partial
      continue
    fi
    name=${BASH_REMATCH[1]}
    index=${BASH_REMATCH[2]}
    spec=$(mixer_spec "$name" "$index") || { full=partial; continue; }
    # The same control twice (only a name made to look like two lines could
    # do that): the first is kept, and the card is not read in full.
    dup=no
    for i in ${seen[@]+"${!seen[@]}"}; do [ "${seen[$i]}" != "$spec" ] || dup=yes; done
    [ "$dup" = no ] || { full=partial; continue; }
    seen+=("$spec")
    info=$(amixer -c "$n" sget "$spec" 2>/dev/null) || { full=partial; continue; }
    parse_levels "$info"
    [[ "$lv_caps" == *[![:space:]]* ]] || { full=partial; continue; }
    info=${lv_caps# }; info=${info% }
    all="$all$info"$'\t'"$name"$'\n'
    k=$((k + 1))
    name_ok "$name" && [[ "$index" =~ ^(0|[1-9][0-9]{0,3})$ ]] || continue
    pos+=("$k")
    c_name+=("$name") c_index+=("$index") c_spec+=("$spec") c_caps+=("$lv_caps")
    c_p+=("$lv_p") c_c+=("$lv_c") c_ps+=("$lv_ps") c_cs+=("$lv_cs")
  done <<< "$list"
  while IFS= read -r line; do roles+=("$line"); done < <(printf '%s' "$all" | sound_roles "$full")
  for i in ${pos[@]+"${!pos[@]}"}; do
    if [ "${roles[$((pos[i] - 1))]:-}" = monitor ]; then c_mon+=(yes); else c_mon+=(no); fi
  done
}

# owner_of <file>: uid:gid of a file (GNU stat, or BSD stat on a Mac).
owner_of() { stat -c '%u:%g' "$1" 2>/dev/null || stat -f '%u:%g' "$1"; }

# env_edit empty|set <args>: the bridge's settings file as it is to be, on
# standard output, followed by an x (so that $( ) keeps a final line break).
#   empty <KEY>...   each of these keys whose value is not empty, emptied;
#                    exit 3 when there is none (nothing to write)
#   set <KEY> <value>  every line of that key gets the value; a file without
#                    one gets it added at the end
# Only lines KEY=... count, as for the bridge; comment lines are left alone.
# Every other byte stays as it was.
env_edit() {
  python3 -I -c '
import sys
path, mode, args = sys.argv[1], sys.argv[2], sys.argv[3:]
data = open(path, "rb").read()
if b"\0" in data:
    sys.exit("sound: %s holds a NUL byte" % path)
lines = data.split(b"\n")
changed = False
if mode == "empty":
    keys = {a.encode() for a in args}
    for i, line in enumerate(lines):
        key, sep, value = line.partition(b"=")
        if sep and key in keys and value:
            lines[i] = key + b"="
            changed = True
    if not changed:
        sys.exit(3)
else:
    key, value = args[0].encode(), args[1].encode()
    for i, line in enumerate(lines):
        k, sep, _ = line.partition(b"=")
        if sep and k == key:
            lines[i] = key + b"=" + value
            changed = True
    if not changed:
        if lines[-1] == b"":
            lines.pop()
        lines += [key + b"=" + value, b""]
sys.stdout.buffer.write(b"\n".join(lines) + b"x")
' "$envfile" "$@"
}

# env_write <content>: the settings file, written atomically, keeping its
# owner and group.
env_write() {
  local owner
  owner=$(owner_of "$envfile") || return 1
  printf '%s' "$1" | write_atomic "$envfile" 0644 "$owner"
}

# saved_add <id>: the id added to the saved file, once, written atomically
# (0644, root's as the helper's); the other lines kept as they are. A file
# that already holds the id is left alone. Call it with the card open.
saved_add() {
  local line content=""
  if [ -f "$savedfile" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [ "$line" != "$1" ] || return 0
      content="$content$line"$'\n'
    done < "$savedfile" || return 1
  fi
  printf '%s%s\n' "$content" "$1" | write_atomic "$savedfile" 0644
}

take_radio_lock() {
  # One radio action at a time (the bridge's settings file is also written by
  # radio-save and tx-level under it); held until this script ends.
  radio_lock; case $? in
    0) ;;
    1) echo "sound: another action is in progress; try again in a moment" >&2; exit 1 ;;
    *) echo "sound: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
  esac
}

open_card() {
  # The traps come first: a signal during the open must still end in card_close.
  trap card_close EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  card_open
}

# --- list ---

if [ "$action" = list ]; then
  args=()
  while read -r n id; do
    usbid=$(head -n 1 "$asound/card$n/usbid" 2>/dev/null)
    [[ "$usbid" =~ ^[0-9a-f]{4}:[0-9a-f]{4}$ ]] || usbid=""
    # /sys/class/sound/card<N>/device is the USB interface (1-1.2:1.0); the
    # device above it (1-1.2) holds the product name.
    iface=$(cd -P "$sysclass/card$n/device" 2>/dev/null && pwd -P) || iface=""
    port=${iface##*/}; port=${port%%:*}
    [[ "$port" =~ ^[0-9]+-[0-9]+(\.[0-9]+)*$ ]] || port=""
    product=""
    [ -z "$iface" ] || product="${iface%/*}/product"
    args+=(card "$id" "$usbid" "$port" "$product")
    if read_controls "$n"; then
      for i in "${!c_name[@]}"; do
        args+=(control "${c_name[$i]}" "${c_index[$i]}" "${c_p[$i]}" "${c_c[$i]}" "${c_ps[$i]}" "${c_cs[$i]}" "${c_mon[$i]}")
      done
    fi
  done < <(usb_cards)
  if n=$(hat_card) && levels=$(hat_levels "$n"); then
    read -r tx_a tx_b rx_a rx_b <<< "$levels"
    args+=(hat "$HAT_ID" "$tx_a" "$tx_b" "$rx_a" "$rx_b")
  elif n=$(hat_card); then
    echo "sound: the levels of the Digirig Zero hat could not be read" >&2
  fi
  # The product name is shown as text only: the first line of the file, its
  # control characters removed, at most 64 characters; the ALSA id without one.
  exec python3 -I -c '
import json, sys, unicodedata

def product(path, fallback):
    try:
        with open(path, "rb") as f:
            raw = f.read(512)
    except OSError:
        return fallback
    text = raw.split(b"\n")[0].decode("utf-8", "replace")
    text = "".join(c for c in text if unicodedata.category(c) != "Cc").strip()[:64]
    return text or fallback

def level(v):
    return int(v) if v else None

def switch(v):
    return {"on": True, "off": False}.get(v)

cards, a = [], sys.argv[1:]
while a:
    if a[0] == "hat":
        _, cid, tx_a, tx_b, rx_a, rx_b, *a = a
        cards.append({"card": cid, "name": "Digirig Zero (hat)", "usbid": "", "port": "", "hat": True,
                      "controls": [
                          {"name": "Radio " + r, "index": 0, "playback": int(tx), "capture": int(rx),
                           "playback_switch": None, "capture_switch": None, "monitor": False}
                          for r, tx, rx in (("A", tx_a, rx_a), ("B", tx_b, rx_b))]})
    elif a[0] == "card":
        _, cid, usbid, port, path, *a = a
        cards.append({"card": cid, "name": product(path, cid) if path else cid,
                      "usbid": usbid, "port": port, "controls": []})
    else:
        _, name, index, p, c, ps, cs, mon, *a = a
        cards[-1]["controls"].append({
            "name": name, "index": int(index), "playback": level(p), "capture": level(c),
            "playback_switch": switch(ps), "capture_switch": switch(cs), "monitor": mon == "yes"})
print(json.dumps(cards))
' ${args[@]+"${args[@]}"}
fi

# --- tx-level ---

if [ "$action" = tx-level ]; then
  level=$1
  take_radio_lock
  [ -f "$envfile" ] || { echo "sound: $envfile is missing" >&2; exit 1; }
  new=$(env_edit set QFT8_TX_VOLUME "$level") || { echo "sound: could not read $envfile" >&2; exit 1; }
  new=${new%x}
  rc=0
  if open_card && env_write "$new"; then :; else
    echo "sound: qFT8's transmit level could not be saved" >&2
    rc=1
  fi
  card_close || { echo "sound: the card could not be made read-only again" >&2; rc=1; }
  [ "$rc" -eq 0 ] || exit 1
  # Once the card is closed: the bridge, if it runs, starts again with the new
  # level. try-restart leaves a stopped bridge stopped.
  systemctl try-restart qft8-bridge || { echo "sound: the level is saved, but the bridge could not be restarted" >&2; exit 1; }
  echo "$level"
  exit 0
fi

# --- set ---

id=$1
n="" hat=no
while read -r cn cid; do
  [ "$cid" = "$id" ] && { n=$cn; break; }
done < <(usb_cards)
if [ -z "$n" ] && [ "$id" = "$HAT_ID" ] && n=$(hat_card); then hat=yes; fi
[ -n "$n" ] || refuse "$id is not a USB sound device that is plugged in, nor the Digirig Zero hat"

changes=()
while IFS= read -r line || [ -n "$line" ]; do
  [ "${#changes[@]}" -lt "$MAX_LINES" ] || refuse "more than $MAX_LINES changes"
  changes+=("$line")
done
[ "${#changes[@]}" -gt 0 ] || refuse "no change was given"

# The hat: Radio A and Radio B, a playback and a capture level each, every
# line checked before anything is set.
if [ "$hat" = yes ]; then
  tab=$'\t'
  form="^Radio (A|B)${tab}0${tab}(playback|capture)${tab}([^$tab]+)\$"
  h_radio=() h_what=() h_value=()
  for line in "${changes[@]}"; do
    [[ "$line" =~ $form ]] || refuse "not a change of the Digirig Zero hat: $(printf '%q' "$line")"
    radio=${BASH_REMATCH[1]} what=${BASH_REMATCH[2]} value=${BASH_REMATCH[3]}
    percent_ok "$value" || refuse "a level is a whole number from 0 to 100, not $(printf '%q' "$value")"
    h_radio+=("$radio") h_value+=("$value")
    if [ "$what" = playback ]; then h_what+=(transmit); else h_what+=(receive); fi
  done
fi

[ "$hat" = yes ] || read_controls "$n" || { echo "sound: amixer could not list the controls of $id" >&2; exit 1; }

# Every line is checked before anything is set. Each becomes one amixer call:
# the control's name in amixer's quoting, the direction, the value.
tab=$'\t'
form="^([^$tab]+)$tab([0-9]+)$tab(playback|capture|playback-switch|capture-switch)$tab([^$tab]+)\$"
op_spec=() op_dir=() op_value=() op_said=()
for line in "${changes[@]}"; do
  [ "$hat" = no ] || break
  [[ "$line" =~ $form ]] || refuse "not a change: $(printf '%q' "$line")"
  name=${BASH_REMATCH[1]} index=${BASH_REMATCH[2]} what=${BASH_REMATCH[3]} value=${BASH_REMATCH[4]}
  found=""
  for i in "${!c_name[@]}"; do
    if [ "${c_name[$i]}" = "$name" ] && [ "${c_index[$i]}" = "$index" ]; then found=$i; break; fi
  done
  [ -n "$found" ] || refuse "$id has no control $(printf '%q' "$name"),$index"
  caps=${c_caps[$found]}
  case "$what" in
    playback|capture)
      need=${what:0:1}volume
      percent_ok "$value" || refuse "a level is a whole number from 0 to 100, not $(printf '%q' "$value")"
      dir=$what; value="$value%" ;;
    playback-switch)
      need=pswitch dir=playback
      case "$value" in on) value=unmute ;; off) value=mute ;; *) refuse "a switch is on or off" ;; esac ;;
    capture-switch)
      need=cswitch dir=capture
      case "$value" in on) value=cap ;; off) value=nocap ;; *) refuse "a switch is on or off" ;; esac ;;
  esac
  case "$caps" in *" $need "*) ;; *) refuse "$name,$index has no $what" ;; esac
  op_spec+=("${c_spec[$found]}") op_dir+=("$dir") op_value+=("$value") op_said+=("$name,$index $what")
done

take_radio_lock

failed=""
for i in ${h_radio[@]+"${!h_radio[@]}"}; do
  hat_set "$n" "${h_radio[$i]}" "${h_what[$i]}" "${h_value[$i]}" \
    || failed="$failed${failed:+; }Radio ${h_radio[$i]} ${h_what[$i]}"
done
for i in ${op_spec[@]+"${!op_spec[@]}"}; do
  amixer -c "$n" -q sset "${op_spec[$i]}" "${op_dir[$i]}" "${op_value[$i]}" \
    || failed="$failed${failed:+; }${op_said[$i]}"
done

rc=0
[ -z "$failed" ] || { echo "sound: could not set: $failed" >&2; rc=1; }

# With the card open: every level is kept for the next start (ALSA restores
# them at boot), and then, only if that worked, the bridge's own levels are
# handed over to this page.
handed=no
if open_card && alsactl -f "$statefile" store; then
  saved_add "$id" || { echo "sound: the levels are kept, but $id could not be marked as saved: the card's defaults may still be put over them" >&2; rc=1; }
  if [ -f "$envfile" ]; then
    new=$(env_edit empty $BRIDGE_LEVEL_KEYS); r=$?
    if [ "$r" -eq 0 ]; then
      if env_write "${new%x}"; then handed=yes; else
        echo "sound: the levels are kept, but the bridge's own levels could not be switched off" >&2
        rc=1
      fi
    elif [ "$r" -ne 3 ]; then
      echo "sound: the levels are kept, but $envfile could not be read" >&2
      rc=1
    fi
  fi
else
  echo "sound: the levels are set, but could not be kept for the next start" >&2
  rc=1
fi
card_close || { echo "sound: the card could not be made read-only again" >&2; rc=1; }
[ "$handed" = no ] || echo "sound: from now on the levels on this page are the ones in force; the bridge no longer sets its own before a start"
exit "$rc"
