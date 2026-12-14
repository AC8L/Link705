#!/usr/bin/env bash
# bridge-password show|new|set: the bridge's password. Run through sudo by the
# web page. Each prints the password on success.
#
#   show  the password in force: a password of one's own if one is set,
#         otherwise the one qFT8 made and keeps itself
#   new   lets qFT8 make a fresh one (and forgets a password of one's own)
#   set   takes a password of one's own from standard input: 8 to 64
#         characters, each a letter, a digit or one of - _ . + = @ % : , / ! ? * ^ ~
#
# qFT8 does not keep a password it is given (bench, 2026-12-01): it holds for
# that one start. So a password of one's own is kept by the card, in
# /etc/link705/bridge-password.env (root only, one line
# QFT8_BRIDGE_PASSWORD=<password>), which the bridge's unit reads at every
# start. systemd parses that file, so only characters that mean nothing to it
# are allowed: no quotes, backslashes, #, ;, $ or spaces.
# Exit 0 done, 1 failed, 2 refused input (nothing was stopped).
set -u
# Bytes, not letters of some locale, so the rules below mean what they say.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
pwfile="$LINK705_ROOT/var/lib/qft8/.qft8-bridge/password"
envfile="$LINK705_ROOT/etc/link705/bridge-password.env"

usage() { echo "usage: bridge-password show|new|set (set reads the password from standard input)" >&2; exit 2; }
[ $# -eq 1 ] || usage
action=$1

# plain_file <path>: 0 if it is a regular file and not a symbolic link.
plain_file() { [ -f "$1" ] && [ ! -L "$1" ]; }
# not_plain <path>: 0 if something is there that is not a plain file.
not_plain() { [ -L "$1" ] || { [ -e "$1" ] && [ ! -f "$1" ]; }; }

# read_password: the first line of qFT8's password file, at most 128 bytes.
# The file sits in a folder of the closed program's user, so only a plain
# file counts: never a link to somewhere else.
read_password() {
  plain_file "$pwfile" || return 1
  head -n 1 "$pwfile" | head -c 128
}

# own_password: the value of the last QFT8_BRIDGE_PASSWORD= line (the one
# systemd uses) in the first 128 bytes of bridge-password.env; empty if none.
own_password() {
  head -c 128 "$envfile" | sed -n 's/^QFT8_BRIDGE_PASSWORD=//p' | tail -n 1
}

case "$action" in
  show)
    for f in "$envfile" "$pwfile"; do
      if not_plain "$f"; then
        echo "bridge-password: $f is not a plain file; not reading it" >&2
        exit 1
      fi
    done
    if plain_file "$envfile"; then
      own=$(own_password)
      if [ -n "$own" ]; then printf '%s\n' "$own"; exit 0; fi
    fi
    plain_file "$pwfile" || { echo "bridge-password: no password yet" >&2; exit 1; }
    printf '%s\n' "$(read_password)"
    exit ;;
  new) ;;
  set)
    IFS= read -r pass
    case "$pass" in
      *[!A-Za-z0-9_.+=@%:,/!?*^~-]*) bad=yes ;;
      *) if [ "${#pass}" -lt 8 ] || [ "${#pass}" -gt 64 ]; then bad=yes; else bad=no; fi ;;
    esac
    if [ "$bad" = yes ]; then
      echo "bridge-password: a password has 8 to 64 characters: letters, digits and - _ . + = @ % : , / ! ? * ^ ~" >&2
      exit 2
    fi ;;
  *) usage ;;
esac

. "$LINK705_LIB/card-lib.sh"
# One radio action at a time; held until this script ends.
radio_lock; case $? in
  0) ;;
  1) echo "bridge-password: another action is in progress; try again in a moment" >&2; exit 1 ;;
  *) echo "bridge-password: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# Anything but a stopped service counts as running, and is started again.
if mode_running qft8-bridge; then was_active=yes; else was_active=no; fi

rc=0; cleaned=no; once_pid=""; dropped=no
# cleanup: runs once, on every way out (also when the helper is killed): end
# bridge-once, remove what a cut-short write of the password left, put the
# card back, then start the bridge again if it was running. In that order,
# so the bridge never starts with the card changing.
cleanup() {
  # A signal now must not cut the cleanup short.
  trap '' INT TERM HUP
  [ "$cleaned" = no ] || return 0
  cleaned=yes
  if [ -n "$once_pid" ] && kill -0 "$once_pid" 2>/dev/null; then
    kill -TERM "$once_pid" 2>/dev/null
    wait "$once_pid" 2>/dev/null
  fi
  # What a cut-short write_secret or remove_secret leaves (mktemp: six
  # characters after the name): its temporary file, the earlier file's
  # second name, or the file set aside. Each is removed by card-lib's
  # remove_secret (overwritten first; a link removed as a link; one that
  # cannot be overwritten is said), but a name that is another name of the
  # password in force (the rename had not happened) is only removed. Only
  # what is still there afterwards (a directory) fails the action.
  for f in "$envfile".??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    if [ "$f" -ef "$envfile" ]; then
      rm -f -- "${f:?}"
    else
      remove_secret "$f"
    fi
    [ ! -e "$f" ] && [ ! -L "$f" ] || rc=1
  done
  card_close || rc=1
  if [ "$was_active" = yes ]; then
    systemctl start qft8-bridge || { echo "bridge-password: the bridge could not be started again" >&2; rc=1; }
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# The bridge is stopped while its password changes: started again, it reads
# the new one. For new, two bridges must never run, so the service stops
# while bridge-once starts one.
if systemctl stop qft8-bridge && card_open; then
  if [ "$action" = set ]; then
    # printf is built in: the password is on no command line. write_secret's
    # temporary file is made by mktemp, 0600 from the start, and the earlier
    # password's file is overwritten before it is removed.
    printf 'QFT8_BRIDGE_PASSWORD=%s\n' "$pass" | write_secret "$envfile" 0600 root:root || {
      echo "bridge-password: the password could not be saved" >&2
      rc=1
    }
  else
    had_own=no
    if [ -e "$envfile" ] || [ -L "$envfile" ]; then had_own=yes; fi
    # The password set by hand: set aside, overwritten and removed
    # (card-lib's remove_secret, which says one it could not overwrite); a
    # link is removed as a link, a directory is left and said.
    remove_secret "$envfile"
    if [ ! -e "$envfile" ] && [ ! -L "$envfile" ]; then
      # The password qFT8 makes is the one in force only without one's own.
      # In the background, so that a signal is acted on at once.
      # It keeps the radio lock while it lives, even if this script is killed.
      "$LINK705_LIB/bridge-once" --new-password &
      once_pid=$!
      # A failed run leaves the bridge on the password qFT8 made before; one
      # set by hand is gone all the same, and the person is told.
      wait "$once_pid" || { rc=1; dropped=$had_own; }
      once_pid=""
    else
      echo "bridge-password: could not remove $envfile" >&2
      rc=1
    fi
  fi
else
  rc=1
fi
cleanup
if [ "$dropped" = yes ]; then
  if [ "$was_active" = yes ]; then
    echo "bridge-password: the password that was set by hand has been removed; the bridge is back on the one it made itself. Press Show to see it." >&2
  else
    echo "bridge-password: the password that was set by hand has been removed; the bridge will use the one it made itself." >&2
  fi
fi
[ "$rc" -eq 0 ] || exit 1

if [ "$action" = set ]; then
  printf '%s\n' "$pass"
  exit 0
fi
password=$(read_password) && [ -n "$password" ] || { echo "bridge-password: no password file after the run" >&2; exit 1; }
printf '%s\n' "$password"
