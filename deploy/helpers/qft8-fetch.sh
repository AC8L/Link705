#!/usr/bin/env bash
# qft8-fetch start|run|check|back|remove|start-remove: qFT8 on the card, on request. qFT8 is all
# rights reserved and not shipped in the image: the card downloads it from
# qFT8's own release page when the button on the qFT8 page is pressed.
#
#   check  looks up the latest release of qFT8 and remembers the answer in
#          $LINK705_RUN/qft8-latest: one line, or empty when it could not be
#          looked up; the file's modification time is when. Prints it.
#   run    installs the latest release, or updates to it: downloads it, has
#          install-qft8 check it and install it, then runs the bridge once,
#          idle, so that qFT8 unpacks itself while the card is open. The
#          version this card was tested with (qft8.version) is checked against
#          the checksum shipped with the card (qft8.sha256), any other against
#          its release's own checksum list. The version it replaces is kept,
#          and nothing older. If the program is there but its first run never
#          finished, only that run is done: when it never made the password
#          file, or when the version in use (known) has no unpacked copy (a
#          power cut during an update's first run; the read-only card cannot
#          unpack it at the bridge's own start), whatever the latest release
#          is and without looking it up. A bridge that runs is
#          stopped for that run and started again afterwards.
#   start  asks systemd to do "run" (link705-qft8-fetch.service), so that the
#          work outlives the page's request.
#   back   goes back to the other version kept on the card. Runs to its end.
#   remove takes qFT8 off the card: puts the card in standby (set-mode), then
#          removes every version, the link current, everything in qFT8's
#          .cache and in the staging directory (card-lib's qft8_clear).
#          qFT8's own directory with the bridge password, the settings and
#          the latest version looked up are kept, so that a later install
#          needs nothing new on the phones. Prints "removed". Refused (exit 2)
#          when nothing of qFT8 is on the card. Runs to its end. A process of
#          the user qft8 still running (a stray qFT8) is ended first
#          (card-lib's qft8_end_strays). A failure is said in the status as
#          "failed: removing qFT8: <reason>".
#   start-remove asks systemd to do "remove" (link705-qft8-remove.service),
#          so that the page can show the removal while it runs. It makes the
#          refusals remove makes before anything is changed (nothing to
#          remove; another install or removal in progress), then sets the
#          status to "removing" and starts the unit, and returns at once.
#
# A version is 1 to 4 groups of 1 to 4 digits joined by dots. Anything else,
# from the network or from a directory name, is not a version and is never
# put into an address or a path.
#
# A bridge that is running is stopped for the whole install or update (from
# just before the archive is downloaded to the end) and started again
# afterwards; one that is off stays off. No unit is enabled or disabled here.
# Nothing of qFT8 is removed from the card while the bridge is running: a
# running program whose files are deleted keeps them open, and the card can
# then not be made read-only again (bench, 2026-12-01).
# The progress of "run" and "remove" is one line in $LINK705_RUN/qft8-fetch.status:
#   downloading | checking | installing | removing | done | failed: <reason>
# While "run" downloads, $LINK705_RUN/qft8-fetch.size holds the archive's size
# in bytes, when its release page says it: for the progress bar only, and
# gone when the run ends.
# Exit 0 done, 1 failed, 2 refused input.
set -u
# Bytes, not letters of some locale, so the version check means what it says.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
unit=link705-qft8-fetch.service
release=https://github.com/lquesada/qFT8/releases
pins="$LINK705_ROOT/usr/local/share/link705"
qroot="$LINK705_ROOT/opt/qft8"
current="$qroot/current"
program="$current/qFT8"
pwfile="$LINK705_ROOT/var/lib/qft8/.qft8-bridge/password"
# Where qFT8 unpacks itself at its first start: v<version>-<16 hex>-aarch64/.
cache="$LINK705_ROOT/var/lib/qft8/.cache/qft8"
staging="$LINK705_ROOT/var/lib/link705/staging"
status="$LINK705_RUN/qft8-fetch.status"
latest_file="$LINK705_RUN/qft8-latest"
size_file="$LINK705_RUN/qft8-fetch.size"
want_mb=600
# The network may be slow to answer: look a few times before giving up.
tries=${QFT8_ONLINE_TRIES:-3}; pause=${QFT8_ONLINE_PAUSE:-5}
case "$tries" in ''|*[!0-9]*|0) tries=3 ;; esac
case "$pause" in ''|*[!0-9]*) pause=5 ;; esac

usage() { echo "usage: qft8-fetch start|run|check|back|remove|start-remove" >&2; exit 2; }
[ $# -eq 1 ] || usage
case "$1" in
  start) exec systemctl start --no-block "$unit" ;;
  run|check|back|remove|start-remove) action=$1 ;;
  *) usage ;;
esac

is_version() { [[ "$1" =~ ^[0-9]{1,4}(\.[0-9]{1,4}){0,3}$ ]]; }

# version_gt <a> <b>: 0 if version a is newer than version b, compared group
# by group as numbers (3.100 is newer than 3.39).
version_gt() {
  local IFS=. a b i x y
  read -r -a a <<< "$1"; read -r -a b <<< "$2"
  for ((i = 0; i < 4; i++)); do
    x=${a[i]:-0}; y=${b[i]:-0}
    ((10#$x > 10#$y)) && return 0
    ((10#$x < 10#$y)) && return 1
  done
  return 1
}

# dir_version <name>: the version in the name of a version directory,
# qFT8-v<version>-linux-arm64 (as install-qft8 names it after the archive).
dir_version() {
  local v=${1#qFT8-v}
  [ "$v" != "$1" ] && [ "${v%-linux-arm64}" != "$v" ] || return 1
  v=${v%-linux-arm64}
  is_version "$v" || return 1
  printf '%s\n' "$v"
}

# in_use: the version /opt/qft8/current points at, from the path component
# qFT8-v<version>-linux-arm64 of the link. Nothing when it is unknown.
in_use() {
  local target parts part
  target=$(readlink "$current" 2>/dev/null) || return 0
  [ -n "$target" ] || return 0
  case "$target" in *$'\n'*) return 0 ;; esac
  IFS=/ read -r -a parts <<< "$target"
  for part in "${parts[@]}"; do
    case "$part" in qFT8-v*-linux-arm64) dir_version "$part"; return 0 ;; esac
  done
  return 0
}

# exe_dir <directory>: the directory that holds the one executable qFT8 in a
# version directory, found as install-qft8 finds it. Fails unless there is
# exactly one.
exe_dir() {
  local found
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  found=$(find "$1" -mindepth 1 -maxdepth 2 -type f -name qFT8 -perm -u+x 2>/dev/null)
  [ -n "$found" ] && [ "$(printf '%s\n' "$found" | grep -c .)" -eq 1 ] || return 1
  dirname "$found"
}

# earlier: the version "back" goes to: of the version directories other than
# the one in use, with exactly one executable qFT8, the newest. After a run
# there is at most one.
earlier() {
  local use d v best=""
  use=$(in_use)
  for d in "$qroot"/qFT8-v*-linux-arm64; do
    v=$(dir_version "${d##*/}") || continue
    [ "$v" != "$use" ] || continue
    exe_dir "$d" >/dev/null || continue
    if [ -z "$best" ] || version_gt "$v" "$best"; then best=$v; fi
  done
  [ -n "$best" ] || return 1
  printf '%s\n' "$best"
}

# put_line <file> <text>: the file holds the text as one line (nothing at all
# for an empty text), replaced through a temporary file and a rename, because
# the web page reads it while this program runs. $LINK705_RUN is in memory,
# so the card need not be open. Not card-lib's write_atomic: that syncs.
put_line() {
  local t
  mkdir -p "$LINK705_RUN" 2>/dev/null && t=$(mktemp "$1.XXXXXX" 2>/dev/null) || return 1
  if { if [ -n "$2" ]; then printf '%s\n' "$2"; fi; } > "$t" && chmod 0644 "$t" && mv "$t" "$1"; then return 0; fi
  rm -f "$t"; return 1
}
set_status() { put_line "$status" "$1"; }

# replace_link <target> <link>: point the link at the target through a new
# link and a rename, so that the link is never missing. GNU mv (the card)
# needs -T, BSD mv (the tests on a Mac) -h, not to move into the directory
# the old link points at.
replace_link() {
  local new="$qroot/current.new"
  rm -rf "$new"
  ln -s "$1" "$new" || return 1
  mv -T "$new" "$2" 2>/dev/null || mv -h "$new" "$2" 2>/dev/null || { rm -f "$new"; return 1; }
}

child=""
# run_child <command...>: in the background and waited for, so that a signal
# is acted on at once. Without this program's lock descriptor.
run_child() {
  "$@" 7>&- &
  child=$!
  wait "$child"; local r=$?
  child=""
  return $r
}

# lookup: asks qFT8's release page for its latest release: releases/latest
# redirects to releases/tag/v<version>, and that address is the answer. Sets
# found; fails without an answer or with any other address.
found=""
lookup() {
  local h line loc="" v
  found=""
  mkdir -p "$LINK705_RUN" 2>/dev/null && h=$(mktemp "$LINK705_RUN/qft8-headers.XXXXXX" 2>/dev/null) || return 1
  if ! run_child curl -fsSI --proto =https --proto-redir =https --max-time 8 "$release/latest" > "$h" 2>/dev/null; then
    rm -f "$h"; return 1
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in [Ll][Oo][Cc][Aa][Tt][Ii][Oo][Nn]:*) loc=${line#*:} ;; esac
  done < "$h"
  rm -f "$h"
  loc=${loc#"${loc%%[![:space:]]*}"}
  case "$loc" in "$release/tag/v"*) v=${loc#"$release/tag/v"} ;; *) return 1 ;; esac
  is_version "$v" || return 1
  found=$v
}

if [ "$action" = check ]; then
  if lookup; then
    put_line "$latest_file" "$found" || { echo "qft8-fetch: could not save the answer in $latest_file" >&2; exit 1; }
    printf '%s\n' "$found"
    exit 0
  fi
  put_line "$latest_file" ""
  echo "qft8-fetch: the latest qFT8 version could not be looked up: is there internet?" >&2
  exit 1
fi

# back is refused before anything is done when there is nothing to go back to.
if [ "$action" = back ] && ! earlier >/dev/null; then
  echo "qft8-fetch: there is no earlier version on the card" >&2
  exit 2
fi

# present: something of qFT8 is on the card that remove takes away. Only looks.
present() {
  local p d
  for p in "$current" "$qroot"/qFT8-v*-linux-arm64 "$qroot"/*.new; do
    if [ -e "$p" ] || [ -L "$p" ]; then return 0; fi
  done
  for d in "$LINK705_ROOT/var/lib/qft8/.cache" "$staging"; do
    [ -L "$d" ] && return 0
    if [ -d "$d" ] && [ -n "$(ls -A "$d" 2>/dev/null)" ]; then return 0; fi
  done
  return 1
}

# remove is refused before anything is done when there is nothing to remove.
# Started by the unit after start-remove set the status to removing, it must
# not leave that standing: nothing to remove is then done.
if { [ "$action" = remove ] || [ "$action" = start-remove ]; } && ! present; then
  if [ "$action" = remove ] && [ "$(head -n 1 "$status" 2>/dev/null)" = removing ]; then set_status done; fi
  echo "qft8-fetch: qFT8 is not installed" >&2
  exit 2
fi

. "$LINK705_LIB/card-lib.sh"

# One qFT8 action at a time: run started twice (a button pressed twice) does
# nothing the second time; back says so. The lock goes with this shell, on
# descriptor 7.
mkdir -p "$LINK705_RUN" || { echo "qft8-fetch: cannot make $LINK705_RUN" >&2; exit 1; }
exec 7>>"$LINK705_RUN/qft8-fetch.lock" || { echo "qft8-fetch: cannot open the lock file" >&2; exit 1; }
if ! flock -n 7; then
  [ "$action" = run ] && exit 0
  # The unit's remove, started by start-remove, must not leave "removing"
  # standing when another action holds the lock; any other status is that
  # action's own and is left alone.
  if [ "$action" = remove ] && [ "$(head -n 1 "$status" 2>/dev/null)" = removing ]; then
    set_status "failed: removing qFT8: another qFT8 action was in progress; try again"
  fi
  echo "qft8-fetch: another qFT8 action is in progress; try again in a moment" >&2
  exit 1
fi

# Installed means what the pages mean by it: the program, executable, and the
# password file its first run makes, a plain file.
have_program() { [ -f "$program" ] && [ -x "$program" ]; }
have_password() { [ -f "$pwfile" ] && [ ! -L "$pwfile" ]; }

# start_bridge: the bridge again, if this program stopped it.
stopped=no
start_bridge() {
  [ "$stopped" = yes ] || return 0
  stopped=no
  systemctl start qft8-bridge
}

# ---- back ----

if [ "$action" = back ]; then
  to=$(earlier) || { echo "qft8-fetch: there is no earlier version on the card" >&2; exit 2; }
  to_dir=$(exe_dir "$qroot/qFT8-v$to-linux-arm64") || { echo "qft8-fetch: there is no earlier version on the card" >&2; exit 2; }
  from=$(in_use)
  from_target=$(readlink "$current" 2>/dev/null)
  radio_lock; case $? in
    0) ;;
    1) echo "qft8-fetch: another action is in progress; try again in a moment" >&2; exit 1 ;;
    *) echo "qft8-fetch: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
  esac
  switched=no; done_ok=no; cleaned=no; rc=1
  # cleanup: runs once, on every way out (also when killed): end bridge-once,
  # put current back unless the run went through, put the card back, then
  # start the bridge again if it was running. In that order, so the bridge
  # never starts with the card changing.
  cleanup() {
    trap '' INT TERM HUP
    [ "$cleaned" = no ] || return 0
    cleaned=yes
    if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
      kill -TERM "$child" 2>/dev/null
      wait "$child" 2>/dev/null
    fi
    if [ "$switched" = yes ] && [ "$done_ok" = no ]; then
      if [ -n "$from_target" ]; then
        replace_link "$from_target" "$current" || { echo "qft8-fetch: $current could not be put back" >&2; rc=1; }
      else
        rm -f "$current"
      fi
    fi
    card_close || { echo "qft8-fetch: the card could not be made read-only again" >&2; rc=1; }
    start_bridge || { echo "qft8-fetch: the bridge could not be started again" >&2; rc=1; }
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP

  card_open || { echo "qft8-fetch: the card could not be made writable" >&2; exit 1; }
  if mode_running qft8-bridge; then
    stopped=yes
    run_child systemctl stop qft8-bridge || { echo "qft8-fetch: the bridge could not be stopped" >&2; exit 1; }
  fi
  replace_link "$to_dir" "$current" || { echo "qft8-fetch: $current could not be pointed at qFT8 $to" >&2; exit 1; }
  switched=yes
  # The earlier version's unpacked copy may be gone: its first run makes it again.
  if ! run_child "$LINK705_LIB/bridge-once"; then
    echo "qft8-fetch: qFT8 $to did not start, so the card stays on qFT8 ${from:-of unknown version}" >&2
    exit 1
  fi
  done_ok=yes; rc=0
  cleanup
  [ "$rc" -eq 0 ] || exit 1
  # An earlier failure no longer stands on the page.
  set_status done
  printf '%s\n' "$to"
  exit 0
fi

# ---- start-remove ----

if [ "$action" = start-remove ]; then
  # An install or a removal already started as a unit counts as in progress
  # even before it has taken the lock.
  if mode_running link705-qft8-fetch.service || mode_running link705-qft8-remove.service; then
    echo "qft8-fetch: another qFT8 action is in progress; try again in a moment" >&2
    exit 1
  fi
  # The status first, while the lock is still held, so that no other action
  # can come between; then the lock is let go: the unit's remove takes it.
  set_status removing || { echo "qft8-fetch: could not write the status" >&2; exit 1; }
  exec 7>&-
  if ! systemctl start --no-block link705-qft8-remove.service; then
    set_status "failed: removing qFT8: the removal could not be started"
    echo "qft8-fetch: the removal could not be started" >&2
    exit 1
  fi
  exit 0
fi

# ---- remove ----

if [ "$action" = remove ]; then
  removed=no; cleaned=no; closed=yes; reason=interrupted
  # cleanup: runs once, on every way out (also when killed): put the card
  # back, then say done, or failed with the reason.
  cleanup() {
    trap '' INT TERM HUP
    [ "$cleaned" = no ] || return 0
    cleaned=yes
    if ! card_close; then
      closed=no
      echo "qft8-fetch: the card could not be made read-only again (a reboot puts that right)" >&2
      if [ "$removed" = yes ]; then reason="the card could not be made read-only again (a reboot puts that right)"
      else reason="$reason; and the card could not be made read-only again (a reboot puts that right)"; fi
    fi
    if [ "$removed" = yes ] && [ "$closed" = yes ]; then set_status done; else set_status "failed: removing qFT8: $reason"; fi
  }
  # give_up <reason>: said, and the run ends with exit 1.
  give_up() { reason=$1; echo "qft8-fetch: $1" >&2; exit 1; }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  set_status removing
  # Standby: the bridge stopped and no longer enabled, by the one helper that
  # chooses the mode (its unit returns the radio to receive). It takes the
  # radio lock itself, so this program takes it only afterwards; with it,
  # no mode can be switched on until the removal is done.
  "$LINK705_LIB/set-mode" standby 7>&- </dev/null || give_up "the bridge could not be switched off, so nothing was removed"
  radio_lock; case $? in
    0) ;;
    1) give_up "another action is in progress, so nothing was removed; try again in a moment; the bridge was switched off" ;;
    *) give_up "the radio lock could not be set up, so nothing was removed; the bridge was switched off" ;;
  esac
  ! mode_running qft8-bridge || give_up "the bridge is still running, so nothing was removed"
  qft8_end_strays qft8-fetch || give_up "a process of the user qft8 still runs after it was killed, so nothing was removed"
  card_open || give_up "the card could not be made writable, so nothing was removed"
  left=$(qft8_clear qft8-fetch 2>&1 >/dev/null)
  if [ -n "$left" ]; then
    printf '%s\n' "$left" >&2
    left=$(printf '%s\n' "$left" | sed 's/^qft8-fetch: //' | tr '\n' ';')
    reason="qFT8 was not removed completely: ${left%;}"
    reason=${reason//;/; }
    exit 1
  fi
  removed=yes
  cleanup
  [ "$closed" = yes ] || exit 1
  echo removed
  exit 0
fi

# ---- run ----

reason="stopped unexpectedly"; settled=no; work_ok=no; opened=no; cleaned=no; rc=1
latest=""; before=""; before_target=""; switching=no; kept=no; close_failed=no; start_failed=no
# put_back: after a failed update, current points at the version that was in
# use again, and the new version's directory and unpacked copy go.
put_back() {
  local new="$qroot/qFT8-v$latest-linux-arm64"
  if replace_link "$before_target" "$current"; then
    rm -rf -- "$new" "$new.new"
    cache_safe && rm -rf -- "$cache/v$latest-"*
    kept=yes
  else
    reason="$reason; and ${before:-the version it had} could not be put back"
  fi
}
# cleanup: runs once, on every way out (also when killed): end the program that
# is running, go back to the version in use if an update failed, empty the
# staging directory, put the card back, start the bridge again if it was
# stopped, and only then say done. Anything short of done leaves "failed: <reason>".
cleanup() {
  # A signal now must not cut the cleanup short.
  trap '' INT TERM HUP
  [ "$cleaned" = no ] || return 0
  cleaned=yes
  if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
    kill -TERM "$child" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  rm -f "$size_file"
  if [ "$switching" = yes ] && [ "$work_ok" = no ] && [ -n "$before_target" ]; then
    put_back
  fi
  if [ "$opened" = yes ]; then
    find "$staging" -mindepth 1 -delete 2>/dev/null
  fi
  card_close || close_failed=yes
  start_bridge || start_failed=yes
  if [ "$settled" = no ]; then
    # What went wrong first is said first; a card left writable or a bridge
    # left off is added to it, never put in its place.
    local said="" extra=""
    [ "$start_failed" = no ] || extra="$extra; and the bridge could not be started again"
    [ "$close_failed" = no ] || extra="$extra; and the card could not be made read-only again (a reboot puts that right)"
    if [ "$work_ok" = yes ] && [ -z "$extra" ]; then set_status done; rc=0
    else
      if [ "$work_ok" = yes ]; then said=${extra#; and }
      elif [ "$kept" = yes ]; then said="qFT8 $latest could not be installed ($reason); the card still has ${before:-the version it had}$extra"
      else said="$reason$extra"; fi
      set_status "failed: $said"; rc=1
    fi
    settled=yes
  fi
}
trap cleanup EXIT
trap 'reason=interrupted; exit 130' INT
trap 'reason=interrupted; exit 143' TERM
trap 'reason=interrupted; exit 129' HUP

# settle <status> <exit code>: a way out that is not a failure.
settle() { set_status "$1"; settled=yes; exit "$2"; }
die() { reason=$1; exit 1; }

# radio: the one lock for actions that use the radio, waited for.
radio() {
  radio_lock 120; case $? in
    0) ;;
    1) die "another radio action was still running after 120 seconds" ;;
    *) die "the radio lock could not be set up" ;;
  esac
}

# cache_safe: the unpacked copies are in a folder of the user qft8: never
# remove anything there through a symbolic link.
cache_safe() {
  [ ! -L "$LINK705_ROOT/var/lib/qft8/.cache" ] && [ ! -L "$cache" ]
}

# unpacked <version>: qFT8 has unpacked that version of itself: a copy
# v<version>-<hex>-aarch64/ with the file it makes when it has finished.
unpacked() {
  local d
  cache_safe || return 0
  for d in "$cache/v$1-"*; do
    [ -f "$d/.extracted_ok" ] && [ ! -L "$d" ] && return 0
  done
  return 1
}

# first_run_only: the program is there but its first run never finished:
# only that run is done, with the card open, under the radio lock, and with
# the bridge stopped if it runs (two bridges must never run).
first_run_only() {
  card_open || die "the card could not be made writable"
  opened=yes
  set_status installing
  radio
  if mode_running qft8-bridge; then
    stopped=yes
    run_child systemctl stop qft8-bridge || die "the bridge could not be stopped"
  fi
  run_child "$LINK705_LIB/bridge-once" || die "the first run of the bridge failed"
  work_ok=yes
  cleanup
  exit "$rc"
}

# The program is there but its first run never made the password file; or
# the version in use is known and has no unpacked copy (a power cut during
# an install's or update's first run). Then only that first run is done,
# before any lookup: Finish installing needs no internet and never becomes
# an update. With the version in use unknown, the run goes on as before.
if have_program && ! have_password; then
  first_run_only
fi
use=$(in_use)
if have_program && have_password && [ -n "$use" ] && ! unpacked "$use"; then
  first_run_only
fi

# The latest release. The pause is a child that is waited for, so that a
# signal ends the run at once.
set_status downloading
n=0
while :; do
  n=$((n + 1))
  lookup && break
  if [ "$n" -ge "$tries" ]; then
    put_line "$latest_file" ""
    die "the latest version could not be looked up: is there internet?"
  fi
  run_child sleep "$pause"
done
latest=$found
put_line "$latest_file" "$latest"

# An install that is up to date is never disturbed (one never unpacked was
# finished above). With the version in use unknown, $use is empty and this
# does not apply.
if have_program && have_password && [ "$use" = "$latest" ]; then
  settle done 0
fi
# Where to go back to if the update fails: wherever current pointed, when a
# program was installed, even if its version cannot be told.
if have_program; then
  before=$use
  before_target=$(readlink "$current")
fi

name="qFT8-v$latest-linux-arm64.tar.gz"
url="$release/download/v$latest/$name"
archive="$staging/$name"

card_open || die "the card could not be made writable"
opened=yes
# Leftovers of an earlier run that was cut short.
find "$staging" -mindepth 1 -delete 2>/dev/null
find "$qroot" -mindepth 1 -maxdepth 1 -name '*.new' -exec rm -rf {} + 2>/dev/null
mkdir -p "$staging" || die "cannot make the staging directory"

# The checksum: the one shipped with the card for the version it was tested
# with, the release's own list for any other, fetched first, while failing
# costs seconds and the bridge still runs. The list guards against a damaged
# download, not against a release that was changed at its source.
tested=""
[ -r "$pins/qft8.version" ] && IFS= read -r tested < "$pins/qft8.version"
if is_version "$tested" && [ "$tested" = "$latest" ]; then
  sums="$pins/qft8.sha256"
  [ -f "$sums" ] || die "the checksum file shipped with the card is missing"
else
  list="qFT8-v$latest-SHA256SUMS.txt"
  sums="$staging/$list"
  run_child curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --retry-delay 2 --max-filesize 65536 --max-time 60 \
    -o "$sums" "$release/download/v$latest/$list" \
    || die "the checksum list of qFT8 $latest could not be downloaded"
fi

# From here to the end the radio lock is held and the bridge is off: it is
# stopped for the whole download and install, not only for its last minute.
# Two bridges must never run, and bridge-once runs one of its own.
radio
if mode_running qft8-bridge; then
  stopped=yes
  run_child systemctl stop qft8-bridge || die "the bridge could not be stopped"
fi

# Every version but the one in use, with its unpacked copy, so that after this
# run only that one and the new one are on the card. Only now, with no bridge
# running, and before the free-space check they count against. With the
# version in use unknown, nothing is removed.
if [ -n "$use" ]; then
  for d in "$qroot"/qFT8-v*-linux-arm64; do
    v=$(dir_version "${d##*/}") || continue
    [ "$v" = "$use" ] || rm -rf -- "$d"
  done
  if cache_safe; then
    for d in "$cache"/v*-*; do
      v=${d##*/}; v=${v#v}; v=${v%%-*}
      is_version "$v" || continue
      [ "$v" = "$use" ] || rm -rf -- "$d"
    done
  fi
fi
free=$(df -Pm "$LINK705_ROOT/var/lib" 2>/dev/null | awk 'NR==2 {print $4}')
case "$free" in ''|*[!0-9]*) die "could not tell how much space is free" ;; esac
[ "$free" -ge "$want_mb" ] || die "not enough space: ${free} MB free, $want_mb MB needed"

# archive_size <address>: the archive's size, asked for just before the
# download, for the progress bar on the qFT8 page only: the last
# content-length header of the answer (after any redirects), 1 to 10 digits,
# goes to the size file. No answer, or no such number: no size file, and the
# download goes on all the same.
archive_size() {
  local h line len=""
  mkdir -p "$LINK705_RUN" 2>/dev/null && h=$(mktemp "$LINK705_RUN/qft8-headers.XXXXXX" 2>/dev/null) || return 0
  if run_child curl -fsSIL --proto =https --proto-redir =https --max-time 15 "$1" > "$h" 2>/dev/null; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      case "$line" in [Cc][Oo][Nn][Tt][Ee][Nn][Tt]-[Ll][Ee][Nn][Gg][Tt][Hh]:*) len=${line#*:} ;; esac
    done < "$h"
  fi
  rm -f "$h"
  len=${len#"${len%%[![:space:]]*}"}
  if [[ "$len" =~ ^[0-9]{1,10}$ ]]; then put_line "$size_file" "$len"; fi
  return 0
}
archive_size "$url"

# --retry-all-errors: a name lookup that fails once must not end the run.
run_child curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --max-time 1800 --retry-max-time 1800 -o "$archive" "$url" \
  || die "the download of $name failed"

# install-qft8 checks the archive before it touches anything, then installs it.
set_status checking
switching=yes
QFT8_ROOT="$qroot" run_child "$LINK705_LIB/install-qft8" "$archive" "$sums" \
  || die "$name was refused: the checksum does not match, or it is not a qFT8 archive"
# The password is kept: no --new-password.
set_status installing
run_child "$LINK705_LIB/bridge-once" || die "the first run of the bridge failed"

work_ok=yes
cleanup
exit "$rc"
