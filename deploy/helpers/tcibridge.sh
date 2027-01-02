#!/usr/bin/env bash
# tcibridge use-link705|use-tcibridge|save|reset: which TCI server the card
# runs, its own or TCIBridge (beta). TCIBridge is Chris Olson's (AC9KH) TCI
# server; its program, /usr/local/bin/tci-bridge, comes with the card's
# software (from github.com/AC8L/TCIBridge: his source with the TX-500MP), and
# the TCI tab chooses between it and the card's own TCI server.
#
#   use-tcibridge  the TCI unit starts TCIBridge from now on: the drop-in
#                  link705-tci.service.d/tcibridge.conf is written from the
#                  copy shipped with the card. Exit 1 when the program or the
#                  card's Hamlib is missing.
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
#   save           makes the radio set on TCIBridge's own page the card's
#                  saved radio: /run/link705-tci/tcibridge/config.json, read
#                  as untrusted input (radio-config from-tcibridge), is
#                  written to /etc/link705/radio.json when it differs. Nothing
#                  when it names no radio (a start with none saved), when the
#                  file has gone or TCIBridge is not the choice. Waits for
#                  the radio lock and reads under it. Started
#                  by link705-tcibridge-save.path; not for the pages.
#   reset          the factory reset's part: the choice removed, the settings
#                  file of a release before 1.5-beta4 (tcibridge.json), and
#                  what an earlier release downloaded, if it is still there
#                  (/opt/link705-tcibridge and the contents of
#                  /var/lib/link705/staging-tcibridge). The program stays. The
#                  saved radio is the factory reset's own step. Takes no lock
#                  (the factory reset holds them, with the TCI unit stopped and
#                  disabled). Not for the pages.
#
# TCIBRIDGE_HOME (/usr/local/bin, as for tcibridge-run) and TCIBRIDGE_RUN
# (/run/link705-tci) override the paths (tests).
# Exit 0 done, 1 failed, 2 refused input.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
tci=link705-tci
program="${TCIBRIDGE_HOME:-/usr/local/bin}/tci-bridge"
pins="$LINK705_ROOT/usr/local/share/link705"
# The download of an earlier release, for reset only.
troot="$LINK705_ROOT/opt/link705-tcibridge"
staging="$LINK705_ROOT/var/lib/link705/staging-tcibridge"
dropdir="$LINK705_ROOT/etc/systemd/system/link705-tci.service.d"
dropin="$dropdir/tcibridge.conf"
dropsrc="$pins/link705-tci-tcibridge.conf"
saved="$LINK705_ROOT/etc/link705/radio.json"
old_saved="$LINK705_ROOT/etc/link705/tcibridge.json"
running="${TCIBRIDGE_RUN:-/run/link705-tci}/tcibridge/config.json"
wants="$LINK705_ROOT/etc/systemd/system/multi-user.target.wants/link705-tci.service"

usage() { echo "usage: tcibridge use-link705|use-tcibridge|save|reset" >&2; exit 2; }
[ $# -eq 1 ] || usage
case "$1" in
  use-link705|use-tcibridge|save|reset) action=$1 ;;
  *) usage ;;
esac

. "$LINK705_LIB/card-lib.sh"

# has_program: the program and the card's Hamlib, as tcibridge-run checks them.
has_program() { "$LINK705_LIB/tcibridge-run" check 2>/dev/null; }
chosen() { [ -f "$dropin" ] && [ ! -L "$dropin" ]; }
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

# remove_download: an earlier release's program under /opt. 1 when something is
# left.
remove_download() {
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
  remove_download || { echo "tcibridge: could not remove $troot" >&2; rc=1; }
  for f in "$old_saved" "$old_saved".??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    rm -f -- "$f" || { echo "tcibridge: could not remove $f" >&2; rc=1; }
  done
  empty_staging
  [ ! -d "$staging" ] || [ -L "$staging" ] || [ -z "$(ls -A "$staging" 2>/dev/null)" ] || { echo "tcibridge: the staging could not be emptied" >&2; rc=1; }
  sync
  systemctl daemon-reload || { echo "tcibridge: systemd could not be told" >&2; rc=1; }
  card_close || { echo "tcibridge: the card could not be made read-only again" >&2; rc=1; }
  exit "$rc"
fi

# ---- use-tcibridge, use-link705 ----

if [ "$action" = use-tcibridge ]; then
  if ! has_program; then
    # The program there: it is the card's Hamlib that is not.
    if [ -f "$program" ] && [ -x "$program" ]; then
      echo "tcibridge: the card's Hamlib is missing: run the installer" >&2; exit 1
    fi
    echo "tcibridge: TCIBridge's program is missing: run the installer" >&2; exit 1
  fi
  [ -f "$dropsrc" ] || { echo "tcibridge: $dropsrc is missing: run the installer" >&2; exit 1; }
  if chosen && cmp -s "$dropin" "$dropsrc"; then exit 0; fi
fi
if [ "$action" = use-link705 ] && [ ! -e "$dropin" ] && [ ! -L "$dropin" ]; then exit 0; fi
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
# The unit is stopped for the change of the choice, and only when TCI is on.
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
card_close || { echo "tcibridge: the card could not be made read-only again" >&2; rc=1; }
if [ "$again" = yes ]; then
  switch_on || { echo "tcibridge: TCI could not be switched on again: see the Main page" >&2; rc=1; }
fi
exit "$rc"
