#!/usr/bin/env bash
# remount: make the card writable until the next reboot.
# remount ro: put it back to read-only now (refused while a helper is at work).
# The boot partition (/boot/firmware), when it is a separate mount, is opened
# and closed with it; a fault there is reported but does not stop / being
# opened or closed. The helpers' count of users is about / only.
. "${LINK705_LIB:-/usr/local/lib/link705}/card-lib.sh"
boot=${LINK705_BOOT:-/boot/firmware}

# Only this command asks who is running it. LINK705_ROOT is set by the tests.
if [ -z "$LINK705_ROOT" ] && [ "$(id -u)" -ne 0 ]; then
  echo "remount: run as root (sudo remount)" >&2
  exit 1
fi

_remount_rw() {
  _card_mount remount,rw / || return 1
  echo rw > "$LINK705_RUN/card.was"
}

_remount_ro() {
  if [ "$(_card_users)" -gt 0 ]; then
    echo "remount: card in use by a helper; try again in a moment" >&2
    return 1
  fi
  echo ro > "$LINK705_RUN/card.was"
  sync
  _card_mount remount,ro /
}

# _boot <rw|ro>: remount the boot partition, if it is a separate mount that is
# not that way already. Nothing to do if it is not a separate mount.
_boot() {
  local opts now=rw
  opts=$(findmnt -no OPTIONS "$boot" 2>/dev/null) || return 0
  case ",$opts," in *,ro,*) now=ro ;; esac
  [ "$now" != "$1" ] || return 0
  _card_mount "remount,$1" "$boot" || { echo "remount: $boot could not be made $( [ "$1" = rw ] && echo writable || echo read-only )" >&2; return 1; }
}

case "${1:-}" in
  '')
    _card_locked _remount_rw || exit 1
    rc=0; _boot rw || rc=1
    echo "The SD card is writable until the next reboot."
    echo "To make it read-only again now: sudo remount ro"
    exit "$rc" ;;
  ro)
    _card_locked _remount_ro || exit 1
    rc=0; _boot ro || rc=1
    echo "The SD card is read-only."
    exit "$rc" ;;
  *)   echo "usage: remount [ro]" >&2; exit 2 ;;
esac
