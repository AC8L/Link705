#!/usr/bin/env bash
# under-clean: remove what the card's first boot left on the SD card under
# the two in-memory mounts of the read-only card. Root only: run by
# factory-reset, by install-card.sh and by the image's first boot; not in the
# sudo rule, never run by the pages.
#
# The first boot runs on a writable card without those mounts, and leaves on
# the card itself the logs from before the card became read-only:
# cloud-init's (cloud-init.log holds the network set in Raspberry Pi Imager,
# Wi-Fi password and all, and the login's password hash), the journal, the
# login records (wtmp, btmp, lastlog: the addresses the card was logged into
# from), dpkg's and apt's; and NetworkManager's state (leases, the networks
# seen, timestamps). From the next boot the tmpfs on /var/log and on
# /var/lib/NetworkManager hide those files without removing them: a removal
# in the live view never reaches them, and anyone who puts the SD card in a
# computer can read them. So this bind-mounts / on a private directory under
# $LINK705_RUN (/run/link705), which shows the SD card without the mounts on
# top of it, and under that view removes:
#   - every entry under var/log/ that is not a directory, at any depth (the
#     directories stay, so the tree is as the packages left it; one file
#     system only);
#   - everything inside var/lib/NetworkManager/ but NetworkManager-intern.conf
#     (the directory stays).
# Then it unmounts the view and removes its directory, on every way out. An
# unmount that fails is said loudly, and the exit is 1.
#
# Where /var/log or /var/lib/NetworkManager is not a mount of its own (the
# first boot, an install on a card that is still writable), the view and the
# live system are the same files. Only the var/log/cloud-init* files are then
# removed (cloud-init has finished by then); the other logs and
# NetworkManager's state are in use by the running system and are left: they
# are removed only when the live path (/var/log, /var/lib/NetworkManager) is
# a mount point (findmnt -n <path> answers). They are hidden at the next
# boot, and cleaned at the next install or reset.
#
# Nothing is followed through a symbolic link. var/log or
# var/lib/NetworkManager (or the directory holding it) a link: everything
# under it is left, said. Under a mounted /var/log every link is removed as a
# link; where /var/log is no mount, a link in place of a cloud-init log is
# left as it is and said; a link inside NetworkManager's directory is removed
# as a link. One line per place, with the number removed; never a file's
# name or content.
#
# The card must be writable: the caller opens it (card_open) before and
# closes it after. This refuses (exit 1) when / is read-only.
# For the tests: under LINK705_ROOT nothing is mounted; the view is the
# directory LINK705_UNDER, and it refuses to run without one.
# Exit 0 done, 1 failed (anything left, or the view not unmounted), 2 refused
# arguments.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_RUN:=/run/link705}"

[ $# -eq 0 ] || { echo "usage: under-clean (no arguments)" >&2; exit 2; }

if [ -n "$LINK705_ROOT" ] && { [ -z "${LINK705_UNDER:-}" ] || [ ! -d "${LINK705_UNDER:-}" ]; }; then
  echo "under-clean: LINK705_ROOT is set but LINK705_UNDER names no directory; nothing was done" >&2
  exit 1
fi

opts=$(findmnt -no OPTIONS / 2>/dev/null)
case ",$opts," in
  ,,) echo "under-clean: cannot tell whether the card is writable (findmnt failed); nothing was done" >&2; exit 1 ;;
  *,ro,*) echo "under-clean: the card is read-only; open it first (card_open). Nothing was done" >&2; exit 1 ;;
esac

view=""; mounted=no
# finish: the view unmounted and its directory removed, on every way out. The
# directory is removed only once nothing is mounted on it.
finish() {
  local rc=$?
  trap '' INT TERM HUP
  if [ "$mounted" = yes ]; then
    if umount "$view"; then
      mounted=no
    else
      {
        echo
        echo "!!! under-clean: $view could NOT be unmounted: the SD card stays visible there until the next reboot."
        echo
      } >&2
      rc=1
    fi
  fi
  [ "$mounted" = yes ] || [ -z "$view" ] || [ -n "$LINK705_ROOT" ] || rmdir "$view" 2>/dev/null
  exit "$rc"
}

if [ -n "$LINK705_ROOT" ]; then
  view=$LINK705_UNDER
else
  trap finish EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  mkdir -p "$LINK705_RUN" || { echo "under-clean: cannot make $LINK705_RUN" >&2; exit 1; }
  view=$(mktemp -d "$LINK705_RUN/under.XXXXXX") || { echo "under-clean: cannot make a directory in $LINK705_RUN" >&2; exit 1; }
  chmod 700 "$view"
  # Raised before the mount: a signal during it still ends in the unmount
  # (an unmount of nothing fails and is said).
  mounted=yes
  if ! mount --bind / "$view"; then
    mounted=no
    echo "under-clean: / could not be bind-mounted on $view; nothing was done" >&2
    exit 1
  fi
fi

failed=0

# linked <path>: 0 (and said) when the path, or the directory holding it, is
# a symbolic link.
linked() {
  if [ -L "$1" ] || [ -L "$(dirname "$1")" ]; then
    echo "under-clean: ${1#"$view"} is or is under a symbolic link; it was not followed, and nothing under it was removed" >&2
    return 0
  fi
  return 1
}

# is_mount <live path>: the live path is a mount point.
is_mount() { [ -n "$(findmnt -n "$LINK705_ROOT$1" 2>/dev/null)" ]; }

# /var/log: under a mount, every file of the old logs; otherwise only
# cloud-init's.
d="$view/var/log"
if linked "$d"; then
  failed=1
elif [ ! -d "$d" ]; then
  echo "under-clean: /var/log: not there; nothing to remove"
elif is_mount /var/log; then
  # find follows no link (-P) and stays on this file system (-xdev); a
  # name is printed (NUL-ended, to be counted) only once it is removed.
  n=$(find -P "$d" -xdev ! -type d -delete -print0 2>/dev/null | tr -cd '\000' | wc -c | tr -d ' ')
  if [ -n "$(find -P "$d" -xdev ! -type d -print 2>/dev/null | head -c 1)" ]; then
    echo "under-clean: /var/log: some files could not be removed" >&2
    failed=1
  fi
  echo "under-clean: /var/log: $n files removed (the directories kept)"
else
  n=0
  for f in "$d"/cloud-init*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    if [ -L "$f" ] || [ ! -f "$f" ]; then
      echo "under-clean: a cloud-init log in /var/log is a symbolic link or not a plain file; it was left as it is" >&2
      failed=1; continue
    fi
    rm -f -- "${f:?}"
    if [ -e "$f" ]; then echo "under-clean: a cloud-init log in /var/log could not be removed" >&2; failed=1; else n=$((n + 1)); fi
  done
  echo "under-clean: /var/log: $n of cloud-init's logs removed; /var/log is not a mount of its own here, so the rest is in use by the running system and was left"
fi

# empty <directory under the view> <live mount point> [<name kept>]: every
# entry in the directory removed, names beginning with a dot too, but the one
# kept; the directory stays. Only when the live mount point is a mount.
empty() {
  local dir=$1 live=$2 keep=${3:-} p n=0 r=0 rel=${1#"$view"}
  if ! is_mount "$live"; then
    echo "under-clean: $rel: $live is not a mount of its own here, so it is in use by the running system; left as it is"
    return 0
  fi
  if linked "$dir"; then return 1; fi
  [ -e "$dir" ] || { echo "under-clean: $rel: not there; nothing to remove"; return 0; }
  if [ ! -d "$dir" ]; then
    echo "under-clean: $rel is not a directory; it was left as it is" >&2
    return 1
  fi
  for p in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    [ -z "$keep" ] || [ "${p##*/}" != "$keep" ] || continue
    # rm -rf removes a link as a link and follows none below.
    rm -rf -- "${p:?}" 2>/dev/null
    if [ -e "$p" ] || [ -L "$p" ]; then r=1; else n=$((n + 1)); fi
  done
  [ "$r" -eq 0 ] || echo "under-clean: $rel: some entries could not be removed" >&2
  echo "under-clean: $rel: $n removed${keep:+ ($keep kept)}"
  return "$r"
}

empty "$view/var/lib/NetworkManager" /var/lib/NetworkManager NetworkManager-intern.conf || failed=1

exit "$failed"
