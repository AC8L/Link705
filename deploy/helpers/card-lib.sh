# Opening and closing the SD card. Source this file; do not run it:
#   . "$LINK705_LIB/card-lib.sh"
#
# The card's root file system runs read-only. A helper that saves something
# calls card_open, writes, and calls card_close. Helpers may overlap, so users
# are counted and only the last one to close puts the card back.
#
# State lives in $LINK705_RUN: card.lock (held only while the two files below
# are read and changed), card.users (a number) and card.was (ro or rw: how the
# first user found the card).

: "${LINK705_RUN:=/run/link705}"
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"

# _card_locked <command...>: run a command while holding the card lock.
_card_locked() {
  mkdir -p "$LINK705_RUN" || return 1
  # The subshell ignores signals so the counter section always finishes (a
  # signal to the whole process group would otherwise kill it half way); the
  # caller's own trap acts once it returns.
  ( trap '' INT TERM HUP; flock 9 || exit 1; "$@" ) 9>>"$LINK705_RUN/card.lock"
}

_card_users() {
  local n
  n=$(cat "$LINK705_RUN/card.users" 2>/dev/null) || n=0
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  echo "$n"
}

# _card_is_ro: 0 if / is mounted read-only, 1 if writable, 2 if that cannot be
# told (findmnt failed or printed nothing). Never read "unknown" as "writable".
_card_is_ro() {
  local opts
  opts=$(findmnt -no OPTIONS /) || return 2
  [ -n "$opts" ] || return 2
  case ",$opts," in *,ro,*) return 0 ;; esac
  return 1
}

# _card_mount <options> <path>: mount -o <options> <path>, with what it prints
# held back. Everything mount prints on success is held back (when run from a
# terminal it may add a hint that fstab is newer than systemd's copy). Returns
# mount's exit; what it printed goes to stderr only when it failed.
_card_mount() {
  local out rc
  out=$(mount -o "$1" "$2" 2>&1 </dev/null) && rc=0 || rc=$?
  [ "$rc" -eq 0 ] || [ -z "$out" ] || printf '%s\n' "$out" >&2
  return "$rc"
}

_card_open_locked() {
  local n rc; n=$(_card_users)
  if [ "$n" -eq 0 ]; then
    _card_is_ro; rc=$?
    case $rc in
      0)
        _card_mount remount,rw / || { echo "card: cannot make the card writable" >&2; return 1; }
        echo ro > "$LINK705_RUN/card.was" ;;
      1)
        # Writable with nobody using it. If an earlier close could not put the
        # card back, card.was still says ro: keep it, so the next close retries.
        # Only remount sets rw on purpose, and /run is empty after a reboot.
        [ "$(cat "$LINK705_RUN/card.was" 2>/dev/null)" = ro ] || echo rw > "$LINK705_RUN/card.was" ;;
      *)
        echo "card: cannot tell whether the card is writable (findmnt failed)" >&2
        return 1 ;;
    esac
  fi
  echo $((n + 1)) > "$LINK705_RUN/card.users"
}

_card_close_locked() {
  local n; n=$(_card_users)
  [ "$n" -gt 0 ] || return 0
  n=$((n - 1))
  echo "$n" > "$LINK705_RUN/card.users"
  [ "$n" -eq 0 ] || return 0
  sync
  if [ "$(cat "$LINK705_RUN/card.was" 2>/dev/null)" = ro ]; then
    _card_mount remount,ro / || {
      echo "card: could not make the card read-only again; it stays writable" >&2
      return 1
    }
  fi
}

# How many holds this shell has on the card. The counter in $LINK705_RUN is
# shared by every helper, so a close may only take away a hold this shell made.
: "${_card_held:=0}"

# card_open: make / writable if it is not, and count one more user. This
# shell's hold is raised first and lowered again if the open fails: a signal
# that arrives while the remount runs must find the hold, so the EXIT trap's
# card_close takes the shared count down again.
# With LINK705_CARD_HELD=1 in the environment, the caller (the installer)
# holds the card itself: card_open and card_close do nothing and return 0.
card_open() {
  [ "${LINK705_CARD_HELD:-}" = 1 ] && return 0
  _card_held=$((_card_held + 1))
  _card_locked _card_open_locked && return 0
  _card_held=$((_card_held - 1))
  return 1
}

# card_close: count one fewer user; the last one flushes and puts the card back
# as the first one found it. Does nothing if this shell holds no open. Returns
# non-zero if the card could not be made read-only again.
card_close() {
  [ "${LINK705_CARD_HELD:-}" = 1 ] && return 0
  [ "$_card_held" -gt 0 ] || return 0
  _card_held=$((_card_held - 1))
  _card_locked _card_close_locked
}

# radio_lock [seconds]: take the one lock for actions that use the radio, on
# file descriptor 8 of this shell, until this shell exits. Nothing to release,
# and nothing stale after a kill. Without a number it does not wait; with one
# it waits at most that many seconds. Returns 0 with the lock, 1 when it is
# taken, 2 for a fault: no flock, a wait that is not a whole number, or a run
# directory or lock file that cannot be made or opened.
# Prints nothing. Call it in the shell itself, never in a $( ) or a pipe, or
# the lock goes as soon as that subshell ends. Never call it in a shell that
# already holds it: a second call would drop the first.
# With LINK705_RADIO_HELD=1 in the environment, the caller holds the lock
# itself (a helper that runs another one): it returns 0 at once, taking nothing.
# A program started later inherits the lock and keeps it while it lives, so an
# orphan left by a killed helper still blocks the next action.
radio_lock() {
  [ "${LINK705_RADIO_HELD:-}" = 1 ] && return 0
  command -v flock >/dev/null 2>&1 || return 2
  case "${1-0}" in ''|*[!0-9]*) return 2 ;; esac
  mkdir -p "$LINK705_RUN" 2>/dev/null || return 2
  { exec 8>>"$LINK705_RUN/radio.lock"; } 2>/dev/null || return 2
  if [ $# -gt 0 ]; then flock -w "$1" 8 2>/dev/null; else flock -n 8 2>/dev/null; fi && return 0
  exec 8>&-
  return 1
}

# mode_running <unit>: 0 unless the unit is stopped (inactive, failed or
# unknown, or systemctl said nothing). Anything else counts as running.
mode_running() {
  case "$(systemctl is-active "$1" 2>/dev/null)" in
    inactive|failed|unknown|'') return 1 ;;
  esac
  return 0
}

# write_atomic <path> <mode> [<owner:group>]: standard input to <path> through a
# temporary file in the same directory, so a reader never sees half a file. With
# an owner, the temporary file gets it before the rename; if that fails, the
# write fails and <path> is untouched.
write_atomic() {
  local path=$1 mode=$2 owner=${3:-} t
  t=$(mktemp "$path.XXXXXX") || { echo "write_atomic: cannot write next to $path" >&2; return 1; }
  if cat > "$t" && chmod "$mode" "$t" && { [ -z "$owner" ] || chown "$owner" "$t"; } && sync "$t" && mv "$t" "$path"; then
    sync
  else
    rm -f "$t"
    echo "write_atomic: could not write $path" >&2
    return 1
  fi
}

# wipe_file <path>: a plain file's contents overwritten in place, the file
# kept, so that its old bytes are no longer on the card once it is removed or
# written anew: shred -n 1 -z -x (the card has it; -x, --exact, keeps the
# length, which GNU shred otherwise rounds up to a whole block), and where
# that fails zeros over its whole length by dd (conv=notrunc: the length
# stays), then synced.
# Nothing there: 0. A symbolic link (one to nothing too) or anything but a
# plain file: nothing done, 1. A file that could not be overwritten: 1.
# Prints nothing, never a file's content; the caller says what failed.
wipe_file() {
  _wipe_bytes "${1:?}" || return 1
  sync
}

# _wipe_bytes <path>: wipe_file without its sync of the whole system, for a
# walk through a directory that syncs once at its end (shred syncs the file
# it writes itself). Same checks and return codes as wipe_file.
_wipe_bytes() {
  local f=${1:?} n
  [ ! -L "$f" ] || return 1
  [ -e "$f" ] || return 0
  [ -f "$f" ] || return 1
  if command -v shred >/dev/null 2>&1 && shred -n 1 -z -x -- "$f" >/dev/null 2>&1; then
    return 0
  fi
  n=$(wc -c < "$f" 2>/dev/null | tr -d ' ') || return 1
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$n" -gt 0 ]; then
    head -c "$n" /dev/zero 2>/dev/null | dd of="$f" bs=65536 conv=notrunc >/dev/null 2>&1 || return 1
  fi
}

# wipe_fits <path>: 0 when a walk through a directory may overwrite the
# path: a plain file (not a link) with exactly one name (link count 1) and at
# most 1 MiB long (its apparent length, so a sparse file counts whole). A
# larger file would make the walk write for as long as it is long, and a
# file with a second name may be a file elsewhere that must stay. This one
# function decides it for every walk (remove_secret --tree).
wipe_fits() {
  [ -f "${1:?}" ] && [ ! -L "$1" ] || return 1
  [ -n "$(find -P "$1" -prune -type f -links 1 -size -1048577c -print 2>/dev/null)" ]
}

# remove_secret [--tree] <path> [<label>]: a file that holds or held a secret
# removed so that its bytes are not left in freed blocks.
#   A plain file: renamed aside to <path>.XXXXXX in the same directory first
#   (a name nothing reads, and that the leftover sweeps cover), synced, then
#   overwritten there (wipe_file) and removed. A power cut leaves either the
#   whole file under its live name or a file under a name set aside, never
#   a zeroed file under its live name. A path already of the form
#   <name>.XXXXXX (six letters or digits after the last dot) is not renamed
#   again. A rename that fails: overwritten where it is. 0; could not be
#   overwritten: said, still removed, 1.
#   --tree, for a walk through a directory (the caller syncs once after it):
#   no rename and no sync; only a file wipe_fits allows is overwritten (in
#   place); any other is removed without being overwritten, 2 (not said: the
#   caller says how many).
#   A symbolic link: removed as a link, never followed, 0. Nothing there: 0.
#   A directory or anything else: left, said, 1. Could not be removed: said, 1.
# Messages name the label (default: the path), never a file's content; a
# file whose name can be a network's name is given a label without it.
remove_secret() {
  local tree=no p label aside who=${0##*/} r=0
  if [ "${1:-}" = --tree ]; then tree=yes; shift; fi
  p=${1:?}; label=${2:-$p}; who=${who%.sh}
  if [ -L "$p" ]; then
    rm -f -- "${p:?}"
    [ -L "$p" ] || return 0
    echo "$who: $label could not be removed" >&2
    return 1
  fi
  [ -e "$p" ] || return 0
  if [ ! -f "$p" ]; then
    echo "$who: $label is not a plain file; it was left as it is" >&2
    return 1
  fi
  if [ "$tree" = yes ]; then
    if ! wipe_fits "$p"; then
      rm -f -- "${p:?}"
      if [ -e "$p" ]; then echo "$who: $label could not be removed" >&2; return 1; fi
      return 2
    fi
    _wipe_bytes "$p" || r=1
  else
    case "${p##*/}" in
      *.[A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9][A-Za-z0-9]) ;;
      *)
        if aside=$(mktemp -u "$p.XXXXXX" 2>/dev/null) && [ -n "$aside" ] && [ ! -e "$aside" ] && [ ! -L "$aside" ] &&
           mv -- "$p" "$aside" 2>/dev/null; then
          p=$aside
          sync
        fi ;;
    esac
    wipe_file "$p" || r=1
  fi
  [ "$r" -eq 0 ] || echo "$who: $label could not be overwritten before it was removed: its bytes may still be on the card" >&2
  rm -f -- "${p:?}"
  if [ -e "$p" ] || [ -L "$p" ]; then echo "$who: $label could not be removed" >&2; return 1; fi
  return "$r"
}

# write_secret <path> <mode> [<owner:group>]: as write_atomic, for a file that
# holds a secret (a password, a sign-in), so that no old copy of it is left
# in freed blocks. When <path> is a plain file, the file it replaces is given
# a second name <path>.XXXXXX (a hard link) before the rename, and once the
# new file is in place that old file is overwritten (wipe_file) and removed.
# A second name that cannot be made: nothing is written, 1. At every instant
# <path> is the whole old or the whole new file. A temporary file that is not
# renamed (any step fails) is overwritten before it is removed. When <path>
# is not there, or is not a plain file, it is written as write_atomic writes
# it (the callers check what is there first).
# A power cut leaves at most <path> whole and one <path>.XXXXXX, the pattern
# the factory reset sweeps (NetworkManager ignores such names); before the
# rename that name is another name of <path> itself, after it the old file.
# Never prints a file's content.
write_secret() {
  local path=$1 mode=$2 owner=${3:-} t old=''
  t=$(mktemp "$path.XXXXXX") || { echo "write_secret: cannot write next to $path" >&2; return 1; }
  if cat > "$t" && chmod "$mode" "$t" && { [ -z "$owner" ] || chown "$owner" "$t"; } && sync "$t"; then
    if [ -f "$path" ] && [ ! -L "$path" ]; then
      if ! { old=$(mktemp -u "$path.XXXXXX") && [ -n "$old" ] && ln -- "$path" "$old"; }; then
        old=''
        _secret_drop "$t" "$path"
        echo "write_secret: could not keep the earlier $path aside to overwrite it; $path was not written" >&2
        return 1
      fi
    fi
    if mv "$t" "$path"; then
      sync
      [ -n "$old" ] || return 0
      wipe_file "$old" || echo "write_secret: the earlier $path could not be overwritten before it was removed" >&2
      rm -f -- "${old:?}"
      sync
      return 0
    fi
  fi
  # <path> is still the old file: its second name is only removed.
  [ -z "$old" ] || rm -f -- "${old:?}"
  _secret_drop "$t" "$path"
  echo "write_secret: could not write $path" >&2
  return 1
}

# _secret_drop <file> <path>: a temporary file of write_secret (for <path>)
# overwritten, then removed; one that cannot be overwritten is said.
_secret_drop() {
  wipe_file "${1:?}" || echo "write_secret: a temporary file of $2 could not be overwritten before it was removed: its bytes may still be on the card" >&2
  rm -f -- "${1:?}"
}

# run_limited <seconds> <file> <command...>: the command's standard output to
# the file; it leads a process group of its own (job control on around its
# start only, as qft8-bridge-run's ask_bind does), and the whole group is
# killed if it runs longer than that. Fails when it was killed or failed.
# Not coreutils timeout: the tests also run where there is none. While the
# command runs, child is its process number (tailscale's end_child ends it on
# the way out); limited_out is yes when it was killed for its time. The
# command is not given descriptors 6 and 7.
limited_out=no
run_limited() {
  local cap=$(($1 * 10)) out=$2 n=0 r
  limited_out=no
  shift 2
  # bash itself may say something about the new group (seen on macOS, as in
  # tailscale-watch): not a word of it reaches the caller.
  set -m
  { "$@" > "$out" 2>/dev/null < /dev/null 6>&- 7>&- & } 2>/dev/null
  child=$!
  set +m
  while kill -0 "$child" 2>/dev/null && [ "$n" -lt "$cap" ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$child" 2>/dev/null; then
    # The child itself when it leads no group, so that the wait ends.
    kill -KILL -- "-$child" 2>/dev/null || kill -KILL "$child" 2>/dev/null
    wait "$child" 2>/dev/null
    child=""
    limited_out=yes
    return 1
  fi
  wait "$child"; r=$?
  child=""
  return $r
}

# model_get <model-id> <KEY>: print KEY's value from the radio model file.
# The file is read as text, never sourced; the value is everything after the
# first =.
model_get() {
  local id=$1 key=$2 file line
  case "$id" in ''|*[!a-z0-9]*) echo "model_get: bad model id: $id" >&2; return 1 ;; esac
  file="$LINK705_ROOT/usr/local/share/link705/radios/$id.model"
  [ -r "$file" ] || { echo "model_get: no model file for $id" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "${line%%=*}" = "$key" ] && [ "$line" != "${line#*=}" ]; then
      printf '%s\n' "${line#*=}"
      return 0
    fi
  done < "$file"
  echo "model_get: $id has no $key" >&2
  return 1
}

# mixer_spec <name> <index>: print the one argument amixer is given for a
# simple mixer control, in amixer's own quoting: 'Name',index, or
# "Name",index for a name holding a '. amixer knows no escapes, so a name
# holding both quotes, or a line break, cannot be given: return 1, print
# nothing. Used by bridge-levels and sound; the name comes from the device
# and is never put through eval or an unquoted expansion.
mixer_spec() {
  case "$1" in
    *$'\n'*) return 1 ;;
    *"'"*) case "$1" in *'"'*) return 1 ;; esac
           printf '"%s",%s\n' "$1" "$2" ;;
    *) printf "'%s',%s\n" "$1" "$2" ;;
  esac
}

# sound_roles: what each simple mixer control of one sound card is, for the
# card's default levels (bridge-levels) and the Sound page (sound list): the
# one place this is decided. sound_roles full|partial: full when every
# control the card lists was read (its name could be given to amixer, its
# sget answered, with a Capabilities line, and no control listed twice),
# partial (or any other word, or none) when one was not. Reads one line per control on standard input,
# the words of its Capabilities line as amixer prints them, a tab, its name;
# prints one word per control, in the same order:
#   agc      its name is Auto Gain Control or AGC (the whole name, any letter
#            case): never anything else, whatever sides it has
#   none     no level of any kind (no pvolume, no cvolume): switches only, a
#            common volume, an enumerated control. Never set, never an
#            output for the rule of monitor below, never a monitor: a
#            playback switch alone (Loopback) switched on would be just the
#            monitor this card does without.
# The rest have at least one level. A side is a level or a switch:
#   output   a playback side (pvolume or pswitch) and no capture side
#   input    a capture side (cvolume or cswitch, an exclusive one too) and no
#            playback side
#   monitor  both sides: an input whose playback side is the monitor (it
#            feeds the radio's receive sound back into the transmit sound),
#            when the card has at least one output with a playback level
#   both     both sides, on a card with no such output: its playback side is
#            an output, its capture side an input, and nothing is a monitor.
#            ALSA joins a device's "X Playback Volume" and "X Capture Volume"
#            into one simple control when both carry the same name (PCM on a
#            codec whose two paths are both named PCM): there the playback
#            side is the card's only way out, and switching it off would
#            silence the transmitter.
#   unsure   both sides, on a card not read in full: monitor and both are
#            decided by whether the card has another output with a level,
#            and an output that could not be read may be just that. Neither
#            guess is safe: taken for both, a monitor goes to 100 % and the
#            radio's receive sound into the transmission; taken for a
#            monitor, a codec's only way out goes to 0 % and off and the
#            radio gets no power. Its playback side is never changed (and
#            the page shows it, for the owner to set); its capture side is
#            an input.
sound_roles() {
  local caps name p c out=no k full=no
  [ "${1:-}" != full ] || full=yes
  local -a kinds=()
  while IFS=$'\t' read -r caps name || [ -n "$caps$name" ]; do
    caps=" $caps "
    p=no c=no
    case "$caps" in *" pvolume "*|*" pswitch "*) p=yes ;; esac
    case "$caps" in *" cvolume "*|*" cswitch "*) c=yes ;; esac
    if _sound_is_agc "$name"; then kinds+=(agc)
    elif case "$caps" in *" pvolume "*|*" cvolume "*) false ;; *) true ;; esac; then kinds+=(none)
    elif [ "$p" = yes ] && [ "$c" = no ]; then
      kinds+=(output)
      out=yes
    elif [ "$c" = yes ] && [ "$p" = no ]; then kinds+=(input)
    elif [ "$p" = yes ]; then kinds+=(pair)
    else kinds+=(none)
    fi
  done
  for k in ${kinds[@]+"${kinds[@]}"}; do
    if [ "$k" = pair ]; then
      if [ "$full" = no ]; then k=unsure
      elif [ "$out" = yes ]; then k=monitor
      else k=both
      fi
    fi
    printf '%s\n' "$k"
  done
}

# _sound_is_agc <name>: 0 for Auto Gain Control or AGC, the whole name, any case.
_sound_is_agc() {
  local r=1
  shopt -s nocasematch
  [[ "$1" == "auto gain control" || "$1" == agc ]] && r=0
  shopt -u nocasematch
  return "$r"
}

# qft8_clear <name>: qFT8 itself off the card, as qft8-fetch remove and
# factory-reset both do it: the link /opt/qft8/current, every
# /opt/qft8/qFT8-v*-linux-arm64 and /opt/qft8/*.new, everything in
# /var/lib/qft8/.cache (the copies qFT8 unpacks of itself, and whatever else
# it keeps there; the directory itself stays, with its owner) and everything
# in the staging directory. qFT8's own directory, /var/lib/qft8/.qft8-bridge
# (its password), is not touched here.
# Call it with the card open and the bridge stopped: a running program whose
# files are deleted keeps them open, and the card can then not be made
# read-only again.
# Only those names in those directories, every path a fixed one under
# LINK705_ROOT or a name found in one of them. Nothing is followed through a
# symbolic link: a link in place of /opt/qft8, /var/lib/qft8, its .cache,
# /var/lib/link705 or the staging directory is left as it is; a link inside
# them is removed as a link. Each path that is left is said on standard
# error, after "<name>: ". Returns 1 if any was.
qft8_clear() {
  local who=$1 q="$LINK705_ROOT/opt/qft8" p rc=0
  if [ -L "$q" ]; then
    echo "$who: $q is a symbolic link; nothing under it was removed" >&2
    rc=1
  elif [ -d "$q" ]; then
    if [ -L "$q/current" ]; then
      _qft8_rm "$who" "$q/current" || rc=1
    elif [ -e "$q/current" ]; then
      echo "$who: $q/current is not a symbolic link; it was left as it is" >&2
      rc=1
    fi
    for p in "$q"/qFT8-v*-linux-arm64 "$q"/*.new; do
      _qft8_rm "$who" "$p" || rc=1
    done
  fi
  _qft8_empty "$who" "$LINK705_ROOT/var/lib/qft8/.cache" || rc=1
  _qft8_empty "$who" "$LINK705_ROOT/var/lib/link705/staging" || rc=1
  return "$rc"
}

# _qft8_rm <name> <path>: the path removed, a directory with all in it, a
# symbolic link as a link (rm is never given a path that ends in /). Nothing
# there (a pattern that matched nothing) is no failure.
_qft8_rm() {
  local p=${2:?}
  [ -e "$p" ] || [ -L "$p" ] || return 0
  rm -rf -- "${p:?}" 2>/dev/null
  if [ -e "$p" ] || [ -L "$p" ]; then
    echo "$1: could not remove $p" >&2
    return 1
  fi
}

# _qft8_empty <name> <directory>: everything in the directory removed, names
# beginning with a dot too; the directory itself stays. Not there: nothing to
# do. The directory or the one holding it a symbolic link, or not a
# directory: left, said, a failure.
_qft8_empty() {
  local d=${2:?} p rc=0
  if [ -L "$d" ] || [ -L "$(dirname "$d")" ]; then
    echo "$1: $d is under or is a symbolic link; nothing under it was removed" >&2
    return 1
  fi
  [ -e "$d" ] || return 0
  if [ ! -d "$d" ]; then
    echo "$1: $d is not a directory; it was left as it is" >&2
    return 1
  fi
  for p in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    _qft8_rm "$1" "$p" || rc=1
  done
  return "$rc"
}

# radio_rx <name>: the radio returned to receive as the bridge's unit does it
# at its stop: bridge-radio rx, as the user qft8, with the settings file's
# QFT8_CAT_DEVICE, QFT8_CAT_BAUD and QFT8_RX_COMMAND (the last line of a key
# counting; read as text, never sourced). Nothing is sent when the settings
# name no RX command. At most 20 seconds (and 5 more for a KILL): a radio
# step that hangs must not hold up the caller. bridge-radio may take up to
# about 5 seconds of that on a busy port, trying again while it is being
# closed; the limit still covers it. A failure, or the limit, is
# said on stderr after "<name>: "; it always returns 0. Not given the lock
# descriptors 7 and 8.
radio_rx() {
  local who=$1 env_file="$LINK705_ROOT/etc/link705/qft8-bridge.env" port baud cmd out r=0
  cmd=$(sed -n 's/^QFT8_RX_COMMAND=//p' "$env_file" 2>/dev/null | tail -n 1)
  [ -n "$cmd" ] || return 0
  port=$(sed -n 's/^QFT8_CAT_DEVICE=//p' "$env_file" 2>/dev/null | tail -n 1)
  baud=$(sed -n 's/^QFT8_CAT_BAUD=//p' "$env_file" 2>/dev/null | tail -n 1)
  out=$(timeout -k 5 20 runuser -u qft8 -- env QFT8_CAT_DEVICE="$port" QFT8_CAT_BAUD="$baud" QFT8_RX_COMMAND="$cmd" \
    "$LINK705_LIB/bridge-radio" rx < /dev/null 2>&1 7>&- 8>&-) || r=$?
  case "$r" in
    0) ;;
    124|137) echo "$who: the radio could not be returned to receive (bridge-radio rx, ended after its limit of 20 seconds):" >&2 ;;
    *) echo "$who: the radio could not be returned to receive (bridge-radio rx, exit $r):" >&2 ;;
  esac
  [ "$r" -eq 0 ] || printf '%s\n' "$out" | tail -n 5 | sed 's/^/  | /' >&2
  return 0
}

# qft8_end_strays <name>: a qFT8 left running outside the bridge's unit (a
# bridge-once killed with KILL leaves its qFT8 behind) holds no lock, keeps
# files open and, as the user qft8, could change qFT8's directories under a
# removal. So before qFT8 is removed, with the bridge stopped: every process
# whose user is qft8 is ended (TERM, up to QFT8_STRAY_WAIT seconds, 10 by
# default, then KILL, after which it is looked for every second for up to 5
# seconds: a Java program can take that long to go on a Pi Zero 2 W) and,
# when one was found, the radio is returned to receive (radio_rx). The
# helpers run as root and are never among them.
# Returns 1 (and says so) if one still runs after the KILL. No user qft8:
# nothing to do.
qft8_end_strays() {
  local who=$1 wait=${QFT8_STRAY_WAIT:-10} waited=0
  case "$wait" in ''|*[!0-9]*) wait=10 ;; esac
  id -u qft8 >/dev/null 2>&1 || return 0
  pgrep -u qft8 >/dev/null 2>&1 || return 0
  echo "$who: a process of the user qft8 was still running; it is ended" >&2
  pkill -TERM -u qft8 2>/dev/null
  while pgrep -u qft8 >/dev/null 2>&1 && [ "$waited" -lt "$wait" ]; do sleep 1; waited=$((waited + 1)); done
  if pgrep -u qft8 >/dev/null 2>&1; then
    pkill -KILL -u qft8 2>/dev/null
    waited=0
    while [ "$waited" -lt 5 ]; do
      sleep 1; waited=$((waited + 1))
      pgrep -u qft8 >/dev/null 2>&1 || break
    done
  fi
  radio_rx "$who"
  if pgrep -u qft8 >/dev/null 2>&1; then
    echo "$who: a process of the user qft8 still runs after it was killed" >&2
    return 1
  fi
  return 0
}

# nm_load <file> <uuid>: have NetworkManager load a keyfile, and tell whether
# it took it. Returns 0 accepted, 1 refused, 2 cannot tell.
# NetworkManager 1.52 reports a load of a file it refuses as a success: it
# prints "Could not load file '<file>'" and exits 0, and a connection it knew
# already stays listed under its old profile. So a file is refused when the
# load exits non-zero, says "Could not load" (callers run with LC_ALL=C, so the
# text is untranslated), or the UUID is not a whole line of the listing; it is
# accepted only when the load looked fine and the UUID is listed. A listing
# that fails or prints nothing (it always holds the loopback connection) is
# tried once more a second later, and then means "cannot tell".
# Prints nothing on standard output; the load's own message goes to stderr.
nm_load() {
  local out rc list line try
  out=$(nmcli connection load "$1" 2>&1); rc=$?
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  [ "$rc" -eq 0 ] || return 1
  case "$out" in *"Could not load"*) return 1 ;; esac
  for try in 1 2; do
    if list=$(nmcli -t -f UUID connection show 2>/dev/null) && [ -n "$list" ]; then
      while IFS= read -r line; do
        [ "$line" = "$2" ] && return 0
      done <<< "$list"
      return 1
    fi
    [ "$try" -eq 2 ] || sleep 1
  done
  return 2
}
