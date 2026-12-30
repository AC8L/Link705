#!/usr/bin/env bash
# tcibridge start-install|run-install|remove|use-link705|use-tcibridge|save|reset:
# TCIBridge (beta) on the card, on request. TCIBridge is Chris Olson's (AC9KH)
# TCI server; it is not shipped in the image. The TCI tab installs it from a
# release of github.com/AC8L/TCIBridge (his source with the TX-500MP, built
# with a Hamlib that has that radio) and chooses between it and the card's own
# TCI server.
#
#   start-install  asks systemd to do "run-install" (link705-tcibridge-fetch.service),
#                  so that the work outlives the page's request. Sets the
#                  status to downloading first. Exit 1 when an install runs
#                  already or the card's software names no version.
#   run-install    installs the one version this card's software names
#                  (tcibridge.version), or updates to it: downloads
#                  link705-tcibridge-<version>-arm64.tar.gz, has
#                  tcibridge-unpack check it against the checksum shipped with
#                  the card (tcibridge.sha256) and unpack it to
#                  /opt/link705-tcibridge/<version>, points "current" at it and
#                  removes every other version. With that version in use and
#                  whole already: nothing. While TCIBridge serves, the TCI unit
#                  is stopped (under the radio lock) for the swap only, and
#                  started again: a running program whose files are removed
#                  keeps them open, and the card can then not be made
#                  read-only again.
#   use-tcibridge  the TCI unit starts TCIBridge from now on: the drop-in
#                  link705-tci.service.d/tcibridge.conf is written from the
#                  copy shipped with the card. Exit 2 when the program is not
#                  installed, 1 when the card's Hamlib is missing.
#   use-link705    the TCI unit starts the card's own server again: the
#                  drop-in is removed.
#                  Both: with TCI on (its unit enabled), the unit is stopped
#                  first, so the server that goes returns its own radio to
#                  receive and its record of the served radio goes with it;
#                  then the drop-in, systemctl daemon-reload, and TCI is
#                  switched on again by set-mode tci (which checks, finds the
#                  radio for the card's own server, and announces). With TCI
#                  off only the drop-in and the reload. Nothing when it is so
#                  already.
#   remove         takes TCIBridge off the card: as use-link705, then the
#                  program and the staging are removed. The saved radio is
#                  the card's and stays. Prints "removed". Exit 2 when
#                  nothing of it is on the card, 1 during an install.
#   save           makes the radio set on TCIBridge's own page the card's
#                  saved radio: /run/link705-tci/tcibridge/config.json, read
#                  as untrusted input (radio-config from-tcibridge), is
#                  written to /etc/link705/radio.json when it differs. Nothing
#                  when it names no radio (a start with none saved), when the
#                  file has gone or TCIBridge is not the choice. Waits for
#                  the radio lock and reads under it. Started
#                  by link705-tcibridge-save.path; not for the pages.
#   reset          the factory reset's part: the choice, the program, the
#                  staging and the status removed, and the settings file of
#                  a release before 1.5-beta4 (tcibridge.json). The saved radio is
#                  the factory reset's own step. Takes no lock (the factory
#                  reset holds them, with the TCI unit stopped and disabled).
#                  Not for the pages.
#
# A version is his, 1 to 4 groups of digits, with the card's build number:
# 1.0.6-link705.1. Anything else is not a version and is never put into an
# address or a path.
# The progress of "run-install" is one line in $LINK705_RUN/tcibridge-fetch.status:
#   downloading | checking | installing | done | failed: <reason>
# and while it downloads $LINK705_RUN/tcibridge-fetch.size holds the file's
# size in bytes, when the release page says it (for the progress bar only).
# Exit 0 done, 1 failed, 2 refused input.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
unit=link705-tcibridge-fetch.service
tci=link705-tci
release=https://github.com/AC8L/TCIBridge/releases
pins="$LINK705_ROOT/usr/local/share/link705"
troot="$LINK705_ROOT/opt/link705-tcibridge"
current="$troot/current"
dropdir="$LINK705_ROOT/etc/systemd/system/link705-tci.service.d"
dropin="$dropdir/tcibridge.conf"
dropsrc="$pins/link705-tci-tcibridge.conf"
saved="$LINK705_ROOT/etc/link705/radio.json"
old_saved="$LINK705_ROOT/etc/link705/tcibridge.json"
running="${TCIBRIDGE_RUN:-/run/link705-tci}/tcibridge/config.json"
staging="$LINK705_ROOT/var/lib/link705/staging-tcibridge"
wants="$LINK705_ROOT/etc/systemd/system/multi-user.target.wants/link705-tci.service"
status="$LINK705_RUN/tcibridge-fetch.status"
size_file="$LINK705_RUN/tcibridge-fetch.size"
want_mb=100

usage() { echo "usage: tcibridge start-install|run-install|remove|use-link705|use-tcibridge|save|reset" >&2; exit 2; }
[ $# -eq 1 ] || usage
case "$1" in
  start-install|run-install|remove|use-link705|use-tcibridge|save|reset) action=$1 ;;
  *) usage ;;
esac

. "$LINK705_LIB/card-lib.sh"

is_version() { [[ "$1" =~ ^[0-9]{1,4}(\.[0-9]{1,4}){0,3}-link705\.[0-9]{1,4}$ ]]; }

# pinned: sets version to the one this card's software names; 1 when none.
version=""
pinned() {
  version=""
  [ -r "$pins/tcibridge.version" ] && IFS= read -r version < "$pins/tcibridge.version"
  is_version "$version" || { version=""; return 1; }
}

# put_line <file> <text>: as qft8-fetch's: one line, through a temporary file
# and a rename, because the pages read it while this runs. In memory.
put_line() {
  local t
  mkdir -p "$LINK705_RUN" 2>/dev/null && t=$(mktemp "$1.XXXXXX" 2>/dev/null) || return 1
  if { if [ -n "$2" ]; then printf '%s\n' "$2"; fi; } > "$t" && chmod 0644 "$t" && mv "$t" "$1"; then return 0; fi
  rm -f "$t"; return 1
}
set_status() { put_line "$status" "$1"; }

# has_program: the program under current and the card's Hamlib, as tcibridge-run checks them.
has_program() { TCIBRIDGE_HOME="$current" "$LINK705_LIB/tcibridge-run" check 2>/dev/null; }
chosen() { [ -f "$dropin" ] && [ ! -L "$dropin" ]; }
# unpublished: the checksum this card's software names for the pinned version
# is all zeros, which stands for a release that is not published yet.
unpublished() {
  [ "$(awk -v f="link705-tcibridge-$version-arm64.tar.gz" '$2 == f || $2 == "*" f { print $1; exit }' \
    "$pins/tcibridge.sha256" 2>/dev/null)" = 0000000000000000000000000000000000000000000000000000000000000000 ]
}
tci_on() { [ -L "$wants" ]; }

# own_lock [seconds]: one TCIBridge action at a time, on descriptor 7.
own_lock() {
  mkdir -p "$LINK705_RUN" || return 2
  { exec 7>>"$LINK705_RUN/tcibridge.lock"; } 2>/dev/null || return 2
  if [ $# -gt 0 ]; then flock -w "$1" 7; else flock -n 7; fi
}
busy() { echo "tcibridge: another TCIBridge action is in progress; try again in a moment" >&2; exit 1; }

# empty_staging: nothing through a link.
empty_staging() {
  [ -d "$staging" ] && [ ! -L "$staging" ] || return 0
  find "$staging" -mindepth 1 -delete 2>/dev/null
}

# remove_program: every version and the link current. 1 when something is left.
remove_program() {
  rm -rf -- "${troot:?}"
  [ ! -e "$troot" ] && [ ! -L "$troot" ]
}

# switch_on: TCI on again with whatever the unit now starts, by the one helper
# that switches modes; the radio lock is this script's. When that fails the
# unit is started all the same, so that the pages show its state and why.
switch_on() {
  LINK705_RADIO_HELD=1 "$LINK705_LIB/set-mode" tci 7>&- </dev/null && return 0
  systemctl start --no-block "$tci"
  return 1
}

# write_dropin / remove_dropin: with the card open.
write_dropin() {
  mkdir -p "$dropdir" && { [ ! -L "$dropin" ] || rm -f "$dropin"; } && write_atomic "$dropin" 644 < "$dropsrc"
}
remove_dropin() {
  rm -f "$dropin"
  if [ -d "$dropdir" ] && [ ! -L "$dropdir" ]; then rmdir "$dropdir" 2>/dev/null; fi
  sync
  [ ! -e "$dropin" ] && [ ! -L "$dropin" ]
}

# ---- start-install ----

if [ "$action" = start-install ]; then
  pinned || { echo "tcibridge: this card's software names no TCIBridge version" >&2; exit 1; }
  if unpublished; then echo "tcibridge: TCIBridge $version for the card is not published yet" >&2; exit 1; fi
  if mode_running "$unit"; then
    echo "tcibridge: an install is in progress already" >&2; exit 1
  fi
  set_status downloading || { echo "tcibridge: could not write the status" >&2; exit 1; }
  if ! systemctl start --no-block "$unit"; then
    set_status "failed: the install could not be started"
    echo "tcibridge: the install could not be started" >&2
    exit 1
  fi
  exit 0
fi

# ---- save ----

if [ "$action" = save ]; then
  chosen || exit 0
  own_lock 30 || busy
  radio_lock 120; case $? in
    0) ;;
    1) echo "tcibridge: another radio action was still running after 120 seconds" >&2; exit 1 ;;
    *) echo "tcibridge: the radio lock could not be set up" >&2; exit 1 ;;
  esac
  # Read under both locks: what was saved or chosen meanwhile counts.
  chosen || exit 0
  text=$("$LINK705_LIB/radio-config" from-tcibridge "$running"); rc=$?
  case "$rc" in
    0) ;;
    3) exit 0 ;;
    *) echo "tcibridge: TCIBridge's settings were not kept on the card" >&2; exit 1 ;;
  esac
  [ "$text" != "{}" ] || exit 0
  if [ -f "$saved" ] && [ ! -L "$saved" ] && [ "$text" = "$(cat "$saved" 2>/dev/null)" ]; then exit 0; fi
  trap card_close EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  card_open || exit 1
  rc=0
  mkdir -p "$(dirname "$saved")" && { [ ! -L "$saved" ] || rm -f "$saved"; } &&
    printf '%s\n' "$text" | write_atomic "$saved" 644 || rc=1
  card_close || { echo "tcibridge: the card could not be made read-only again" >&2; rc=1; }
  exit "$rc"
fi

# ---- reset ----

if [ "$action" = reset ]; then
  trap card_close EXIT
  card_open || exit 1
  rc=0
  remove_dropin || { echo "tcibridge: could not remove $dropin" >&2; rc=1; }
  remove_program || { echo "tcibridge: could not remove $troot" >&2; rc=1; }
  for f in "$old_saved" "$old_saved".??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    rm -f -- "$f" || { echo "tcibridge: could not remove $f" >&2; rc=1; }
  done
  empty_staging
  [ ! -d "$staging" ] || [ -L "$staging" ] || [ -z "$(ls -A "$staging" 2>/dev/null)" ] || { echo "tcibridge: the staging could not be emptied" >&2; rc=1; }
  rm -f "$status" "$size_file"
  sync
  systemctl daemon-reload || { echo "tcibridge: systemd could not be told" >&2; rc=1; }
  card_close || { echo "tcibridge: the card could not be made read-only again" >&2; rc=1; }
  exit "$rc"
fi

# ---- use-tcibridge, use-link705, remove ----

if [ "$action" = use-tcibridge ] || [ "$action" = use-link705 ] || [ "$action" = remove ]; then
  if [ "$action" = use-tcibridge ]; then
    if ! has_program; then
      # The program there: it is the card's Hamlib that is not.
      if [ -f "$current/tci-bridge" ] && [ -x "$current/tci-bridge" ]; then
        echo "tcibridge: the card's Hamlib is missing: run the installer" >&2; exit 1
      fi
      echo "tcibridge: TCIBridge is not installed: install it first" >&2; exit 2
    fi
    [ -f "$dropsrc" ] || { echo "tcibridge: $dropsrc is missing: run the installer" >&2; exit 1; }
    if chosen && cmp -s "$dropin" "$dropsrc"; then exit 0; fi
  fi
  if [ "$action" = use-link705 ] && [ ! -e "$dropin" ] && [ ! -L "$dropin" ]; then exit 0; fi
  if [ "$action" = remove ]; then
    present=no
    { [ -e "$troot" ] || [ -L "$troot" ] || [ -e "$dropin" ] || [ -L "$dropin" ]; } && present=yes
    [ "$present" = yes ] || { echo "tcibridge: TCIBridge is not installed" >&2; exit 2; }
    if mode_running "$unit"; then echo "tcibridge: an install is in progress; try again when it is done" >&2; exit 1; fi
  fi
  own_lock; case $? in 0) ;; 1) busy ;; *) echo "tcibridge: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;; esac
  radio_lock; case $? in
    0) ;;
    1) echo "tcibridge: another action is in progress; try again in a moment" >&2; exit 1 ;;
    *) echo "tcibridge: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
  esac
  trap card_close EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  card_open || exit 1
  rc=0; again=no
  # The choice changes only when the drop-in is written or removed; the unit
  # is stopped for that, and only when TCI is on.
  change=yes
  [ "$action" = remove ] && [ ! -e "$dropin" ] && [ ! -L "$dropin" ] && change=no
  if [ "$change" = yes ]; then
    if tci_on; then
      systemctl stop "$tci" || { echo "tcibridge: the TCI server could not be stopped; nothing was changed" >&2; exit 1; }
      again=yes
    fi
    if [ "$action" = use-tcibridge ]; then
      write_dropin || { echo "tcibridge: the choice could not be written; the card's own TCI server stays" >&2; rc=1; }
    else
      remove_dropin || { echo "tcibridge: the choice could not be removed; TCIBridge stays the TCI server" >&2; rc=1; }
    fi
    systemctl daemon-reload || { echo "tcibridge: systemd could not be told of the change" >&2; rc=1; }
  fi
  if [ "$action" = remove ] && [ "$rc" -eq 0 ]; then
    remove_program || { echo "tcibridge: could not remove $troot" >&2; rc=1; }
    empty_staging
    rm -f "$status" "$size_file"
    sync
  fi
  card_close || { echo "tcibridge: the card could not be made read-only again" >&2; rc=1; }
  if [ "$again" = yes ]; then
    switch_on || { echo "tcibridge: TCI could not be switched on again: see the Main page" >&2; rc=1; }
  fi
  [ "$action" = remove ] && [ "$rc" -eq 0 ] && echo removed
  exit "$rc"
fi

# ---- run-install ----

own_lock; case $? in 0) ;; 1) exit 0 ;; *) echo "tcibridge: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;; esac

reason="stopped unexpectedly"; settled=no; work_ok=no; opened=no; cleaned=no; rc=1
stopped=no; close_failed=no; start_failed=no; child=""
# run_child <command...>: in the background and waited for, so that a signal
# is acted on at once. Without this script's lock descriptors.
run_child() {
  "$@" 7>&- 8>&- &
  child=$!
  wait "$child"; local r=$?
  child=""
  return $r
}
# clear_new: what an unfinished unpack or swap left beside the versions.
clear_new() {
  [ -n "$version" ] || return 0
  rm -rf -- "${troot:?}/${version:?}.new" "${troot:?}/current.new"
}
# cleanup: runs once, on every way out (also when killed): end the program
# that is running, clear what a failed run left, put the card back, start the
# TCI unit again if this run stopped it, and only then say done or failed.
cleanup() {
  trap '' INT TERM HUP
  [ "$cleaned" = no ] || return 0
  cleaned=yes
  if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
    kill -TERM "$child" 2>/dev/null
    wait "$child" 2>/dev/null
  fi
  rm -f "$size_file"
  if [ "$opened" = yes ]; then
    clear_new
    empty_staging
  fi
  card_close || close_failed=yes
  if [ "$stopped" = yes ]; then systemctl start "$tci" || start_failed=yes; fi
  if [ "$settled" = no ]; then
    local extra=""
    [ "$start_failed" = no ] || extra="$extra; and the TCI server could not be started again"
    [ "$close_failed" = no ] || extra="$extra; and the card could not be made read-only again (a reboot puts that right)"
    if [ "$work_ok" = yes ] && [ -z "$extra" ]; then set_status done; rc=0
    elif [ "$work_ok" = yes ]; then set_status "failed: ${extra#; and }"; rc=1
    else set_status "failed: $reason$extra"; rc=1; fi
    settled=yes
  fi
}
trap cleanup EXIT
trap 'reason=interrupted; exit 130' INT
trap 'reason=interrupted; exit 143' TERM
trap 'reason=interrupted; exit 129' HUP
die() { reason=$1; exit 1; }

pinned || die "this card's software names no TCIBridge version"
top="link705-tcibridge-$version-arm64"
name="$top.tar.gz"
url="$release/download/v$version/$name"
archive="$staging/$name"

# The pinned version in use and whole: nothing to do.
if [ "$(readlink "$current" 2>/dev/null)" = "$version" ] && has_program; then
  set_status done; settled=yes; rc=0; exit 0
fi

unpublished && die "TCIBridge $version for the card is not published yet"
sum=$(awk -v f="$name" '$2 == f || $2 == "*" f { print $1; exit }' "$pins/tcibridge.sha256" 2>/dev/null)
[[ "$sum" =~ ^[0-9a-f]{64}$ ]] || die "the checksum shipped with the card for $name is missing"

set_status downloading
card_open || die "the card could not be made writable"
opened=yes
# Leftovers of an earlier run that was cut short.
clear_new
mkdir -p "$staging" "$troot" || die "cannot make the folders for the install"
empty_staging

free=$(df -Pm "$LINK705_ROOT/opt" 2>/dev/null | awk 'NR==2 {print $4}')
case "$free" in ''|*[!0-9]*) die "could not tell how much space is free" ;; esac
[ "$free" -ge "$want_mb" ] || die "not enough space: ${free} MB free, $want_mb MB needed"

# The file's size, for the progress bar only: the last content-length of the
# answer (after any redirects), 1 to 10 digits. No answer: no bar, no matter.
h=$(mktemp "$LINK705_RUN/tcibridge-headers.XXXXXX" 2>/dev/null) || h=""
if [ -n "$h" ]; then
  len=""
  if run_child curl -fsSIL --proto =https --proto-redir =https --max-time 15 "$url" > "$h" 2>/dev/null; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      case "$line" in [Cc][Oo][Nn][Tt][Ee][Nn][Tt]-[Ll][Ee][Nn][Gg][Tt][Hh]:*) len=${line#*:} ;; esac
    done < "$h"
  fi
  rm -f "$h"
  len=${len#"${len%%[![:space:]]*}"}
  if [[ "$len" =~ ^[0-9]{1,10}$ ]]; then put_line "$size_file" "$len"; fi
fi

run_child curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --max-time 1800 --retry-max-time 1800 -o "$archive" "$url" \
  || die "the download of $name failed: is there internet?"

# Checked before anything of it is used, and unpacked beside the version in
# use, which still runs.
set_status checking
why=$(run_child "$LINK705_LIB/tcibridge-unpack" "$archive" "$sum" "$top" "$troot/$version.new" 2>&1 >/dev/null) \
  || die "$name was refused: ${why:-it could not be checked}"
{ [ -f "$troot/$version.new/tci-bridge" ] && [ -x "$troot/$version.new/tci-bridge" ]; } \
  || die "$name was refused: it does not hold TCIBridge"
TCIBRIDGE_HOME="$troot/$version.new" "$LINK705_LIB/tcibridge-run" check 2>/dev/null \
  || die "the card's Hamlib is missing: run the installer"
chmod -R a+rX "$troot/$version.new" || die "the new version's files could not be made readable"
sync

# The swap. While TCIBridge serves, its unit is off for it.
set_status installing
if chosen && mode_running "$tci"; then
  radio_lock 120; case $? in
    0) ;;
    1) die "another radio action was still running after 120 seconds" ;;
    *) die "the radio lock could not be set up" ;;
  esac
  run_child systemctl stop "$tci" || die "the TCI server could not be stopped"
  stopped=yes
fi
rm -rf -- "${troot:?}/${version:?}"
mv "$troot/$version.new" "$troot/$version" || die "the new version could not be put in place"
ln -s "$version" "$troot/current.new" || die "the link to the new version could not be made"
mv -T "$troot/current.new" "$current" 2>/dev/null || mv -h "$troot/current.new" "$current" 2>/dev/null \
  || die "$current could not be pointed at TCIBridge $version"
sync
# Every other version goes: one version is on the card.
for d in "$troot"/*; do
  [ -e "$d" ] || [ -L "$d" ] || continue
  case "${d##*/}" in "$version"|current) ;; *) rm -rf -- "${d:?}" ;; esac
done

work_ok=yes
cleanup
exit "$rc"
