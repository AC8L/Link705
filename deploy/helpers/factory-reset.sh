#!/usr/bin/env bash
# factory-reset RESET: the card back as a fresh install leaves it, without
# flashing the SD card again. Run through sudo by the Main page. It takes
# exactly one argument, the word RESET; anything else is refused (exit 2) and
# nothing is done.
#
# Afterwards qFT8 is not installed, there is no bridge password, no saved
# Wi-Fi network (neither the card's own saved ones nor the one set in
# Raspberry Pi Imager), no radio check, the shipped settings and no stored
# sound levels, and the card comes up as its own network, Link-705 with the
# password abcdefgh. On a card made from the image its login is as a freshly
# flashed card has it (ssh-login reset): SSH off, no password, no keys in its
# home or root's (the home is /etc/skel's again), no sudo rule added by hand,
# and the card has a new identity, new SSH host keys and a new machine id, as
# after a flash. This is the one way to a new SSH password, which the Main
# page generates only once. Tailscale is switched off, signed out and
# removed, and SSH is no longer tied to its address (tailscale reset: the one
# way that lock is ever taken off), before the SSH login is dealt with. The
# card's software, its read-only setup, the users themselves and the wired
# network are part of the image and are not touched; nor are the login, the
# SSH access and the identity of a card its owner set up with the installer.
#
# In this order, going on after a step that fails and counting it:
#   0. before anything, even the locks: an update in progress
#      (link705-update.service active) refuses the reset: exit 1, "an update
#      is in progress", nothing removed, no restart.
#   1. standby (set-mode): the bridge stopped and no longer enabled. If that
#      fails, or the bridge still runs, the reset stops here: exit 1,
#      nothing removed, no restart.
#   2. the card opened
#   3. qFT8 removed as qft8-fetch remove does it (card-lib's qft8_end_strays,
#      then qft8_clear), and also its own directory
#      /var/lib/qft8/.qft8-bridge (its password; every file in it, at any
#      depth, overwritten first when it has one name and is at most 1 MiB
#      long, see below). Then qFT8's home is the skeleton's files
#      again: every entry of /var/lib/qft8 whose name is not an entry of
#      /etc/skel removed (with /etc/skel missing or a link, nothing more, and
#      that is said), and /opt/qft8 removed when it is empty. A process of
#      the user qft8 that survives a KILL keeps all of qFT8's files; the step
#      fails.
#   4. settings: bridge-password.env (set aside, overwritten), radio-check and the
#      half-written <file>.XXXXXX leftovers (overwritten) of
#      qft8-bridge.env, config.json, bridge-password.env, sound-saved,
#      wifi-mode, tailscale, radio-check, tci.env, varanny.env,
#      hamlib.env and radio.json removed; the saved radio
#      (/etc/link705/radio.json) and the TCI server's
#      announcement (/etc/avahi/services/link705-tci.service) removed, and
#      the file an earlier release announced Hamlib Streaming with
#      (link705-hamlib.service there); Hamlib Streaming's
#      settings (/etc/link705/hamlib.env) replaced by the factory copy; Varanny's
#      settings (/etc/link705/varanny.env) replaced by the factory copy (the
#      callsign goes) and the owner's /etc/link705/xara removed with every
#      file in it; the
#      bridge's settings and config.json replaced by the factory copies in
#      /usr/local/share/link705, with the owner and mode the installer gives
#      them (a missing factory copy leaves that file as it is); and an
#      update's leftovers: its staging /var/lib/link705/staging-update
#      emptied (the directory stays), its marker update-pending, and the run
#      files update-latest, update-notes, update.status, update.size and
#      update-install.err (update.lock, a lock file, and base-os, part of
#      the image, stay); and the Main page's Updates switch
#      (/etc/link705/updates): updates are off again, as on a fresh card;
#      and the Update tab's Betas switch (/etc/link705/update-betas): the
#      default by the card's version again
#   5. the stored sound levels removed, and the list of sound devices the
#      owner saved (/etc/link705/sound-saved) emptied, as a fresh install
#      leaves it: every USB sound device gets the card's default levels again
#   6. what the first boot left on the SD card under the in-memory mounts
#      on /var/log and /var/lib/NetworkManager (under-clean): cloud-init's
#      logs (cloud-init.log holds the network set in Imager, with its
#      password; overwritten first, within the same bound), the journal,
#      NetworkManager's state
#   7. Tailscale (tailscale reset, which does the work and says what it
#      removed): switched off, signed out of the network, its program and
#      its saved sign-in removed, the card's packet filters taken off (the
#      rule for the Tailscale address and its file, the rule that keeps the
#      pages to Tailscale, and the rule that drops SSH from outside
#      Tailscale with SSH's two drop-ins), and SSH's lock to
#      the Tailscale address and the sysctl file that goes with it taken off,
#      so that SSH is no longer tied to it. Before the SSH login step: on a card made from the
#      image SSH is then switched off and locked after its Tailscale lock is
#      gone, and on a card set up with the installer the owner's SSH is back
#      on every address, as before the join. A card with nothing of Tailscale
#      on it is fine (exit 0); a failure is counted and the reset goes on.
#  7a. GPS and the time server, as a fresh install has them (the reset does
#      not call gps off; it does what the switches' files and units are): the
#      units link705-gpsd, link705-gps-i2c@3 and link705-gps-i2c@1 disabled
#      and stopped; the switches /etc/link705/gps and /etc/link705/timeserver,
#      the chosen port /etc/link705/gps.env, the Avahi files link705-gpsd.service
#      and link705-ntp.service and NetworkManager's dnsmasq file
#      link705-ntp.conf removed; then chrony restarted, so that its generated
#      configuration follows the switches. The image's own files (chrony.conf,
#      /etc/default/gpsd, the masks of Debian's gpsd units) stay. A failure is
#      counted and the reset goes on.
#  7b. TCIBridge (beta), the second TCI server of the TCI tab (tcibridge
#      reset, which does the work): the choice (the TCI unit's drop-in)
#      removed, so that TCI is the card's own server again, with the settings
#      file of a release before 1.5-beta4 (/etc/link705/tcibridge.json) and
#      what an earlier release downloaded, if it is still there
#      (/opt/link705-tcibridge, the download's staging). The program,
#      /usr/local/bin/tci-bridge, came with the card and stays. A card with
#      nothing of it is fine (exit 0); a failure is counted and the reset goes
#      on.
#   8. the SSH login of a card made from the image, as the image ships it
#      (ssh-login reset, which tells the cards apart: a card set up with the
#      installer keeps its owner's login and SSH, and that is said): SSH off,
#      the login's processes ended, no password (no hash behind a lock, and
#      /etc/shadow- overwritten), its home /etc/skel's again, root's .ssh
#      and shell history removed, the sudo rules added by hand removed, new
#      SSH host keys. Its words are shown. Before Wi-Fi, so that the card
#      never comes up as Link-705 with the public password abcdefgh and a
#      login still open. Run by hand from the login's own SSH session, that
#      session ends when the login's processes are ended, and the reset goes
#      on to its restart (it ignores HUP, and a broken pipe to whatever
#      read its output) [to be confirmed on the bench].
#   9. the machine id, only when step 8 did not find the login its owner's: a
#      new /etc/machine-id, 32 lowercase hex characters from /dev/urandom,
#      written whole by a rename (write_atomic, 0444 root:root), so that it is
#      never empty or missing (an empty one would make the next boot a "first
#      boot" for systemd on a read-only card); a plain-file
#      /var/lib/dbus/machine-id gets the same, a link there is left.
#  10. Wi-Fi, the last removal, because it is what takes the card off the
#      network the owner is on: Imager's seed file
#      /boot/firmware/network-config and what a power cut left of it set
#      aside (network-config.XXXXXX; the boot partition made writable for
#      it and read-only again); every file cloud-init wrote at the first boot
#      (every plain file under /var/lib/cloud/instances/<id>/ and
#      /var/lib/cloud/data/, at any depth, on one file system, no link
#      followed; a link there removed as a link; the directories stay), only
#      while /etc/cloud/cloud-init.disabled exists (otherwise left, said,
#      counted); every file in NetworkManager's directory but the card's own
#      network, whatever its name; every netplan file that holds a Wi-Fi
#      network (one without wifis: stays), and every <name>.yaml.XXXXXX in
#      /etc/netplan (a netplan file set aside); each of these overwritten
#      before it is removed; the Wi-Fi page's switch
#      (/etc/link705/wifi-mode) removed, so the card is an Access Point; then
#      the card's own network as shipped (wifi ap-default). No
#      NetworkManager reload: the card restarts. Imager's user-data and
#      meta-data (the login user, SSH) stay.
#  11. the unused space: the card synced (ext4 gives fstrim a freed block
#      only once its removal is committed), then the SD card asked to drop
#      every unused block of the root file system, then of the boot
#      partition when it is a separate
#      mount (made writable for it and read-only again), each by fstrim
#      within 60 seconds (card-lib's run_limited). Both done:
#      "factory-reset: the card's unused space was dropped". A missing
#      fstrim, one that fails or one ended after its limit: the fixed line
#      "factory-reset: unused space not dropped: old contents may still be
#      found on the SD card with tools" on standard error, once; not counted
#      as a failed step (the files are as a fresh flash leaves them), and the
#      exit code is unchanged by it. Whether old data can still be read from
#      the SD card afterwards is the SD card's doing [to be confirmed on the
#      bench].
#  12. the card closed
#  13. the restart asked for as power reboot asks for it, two seconds later,
#      so that the page's answer reaches the client first. It restarts also
#      after a step failed: a half-reset card that stays up is worse than one
#      that comes up and can be reset again.
#
# Every single file it removes that holds or held a secret is first renamed
# aside to <name>.XXXXXX, synced, overwritten there and removed (card-lib's
# remove_secret), so that a power cut never leaves a zeroed file under its
# live name; the sweeps of steps 4 and 10 cover what is left set aside. One
# that cannot be overwritten is said, still removed, and its step counts as
# failed. In the walks through a directory (qFT8's own, cloud-init's files),
# a file is overwritten only when it has exactly one name and is at most
# 1 MiB long (card-lib's wipe_fits): a larger one would make the reset write
# for as long as it is long, and a second name may be a file elsewhere that
# must stay. Any other is removed without being overwritten (its blocks are
# left to step 11's fstrim), said once per directory as a count, never a
# name, and not counted as a failed step. A message about a saved network's
# file never names it (its name can be the network's): "a saved network's
# file".
# Every path is a fixed one under LINK705_ROOT, or a name found in one of the
# named directories that matches the named pattern. Nothing is followed
# through a symbolic link: a link, or a directory, where a file is expected is
# left as it is, said, and the step counts as failed.
# One line per step on standard output; each failure on standard error, and
# the last line there when a step failed. It opens no serial port and sends
# the radio nothing itself: step 1, set-mode standby, returns the radio to
# receive (the bridge's own after-stop step, once every process of the
# bridge has gone, then set-mode's RX once both units' stops have returned).
# Exit 0 done, 1 failed (the card restarts all the same once step 1 is
# through), 2 refused input.
# For the tests: under a made-up root (LINK705_ROOT) nothing is remounted
# unless LINK705_BOOT names the boot partition's mount point, and
# RESET_TRIM_LIMIT, when set, is the seconds each fstrim may take; on the
# card each fstrim has 60.
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"

if [ $# -ne 1 ] || [ "$1" != RESET ]; then
  echo "usage: factory-reset RESET (the word in capital letters, to confirm)" >&2
  exit 2
fi
# A reader of its output that goes away (a reset started over ssh without a
# terminal, read by a process of the login that step 8 ends) must not end
# it: a write to that pipe then fails instead of killing the reset.
trap '' PIPE

etc="$LINK705_ROOT/etc/link705"
share="$LINK705_ROOT/usr/local/share/link705"
settings="$etc/qft8-bridge.env"
config="$etc/config.json"
bridge_dir="$LINK705_ROOT/var/lib/qft8/.qft8-bridge"
asound="$LINK705_ROOT/var/lib/alsa/asound.state"
sound_saved="$etc/sound-saved"
conns="$LINK705_ROOT/etc/NetworkManager/system-connections"
ap_file="$conns/link705-ap.nmconnection"
netplan="$LINK705_ROOT/etc/netplan"
boot_dir="$LINK705_ROOT/boot/firmware"
seed="$boot_dir/network-config"
cloud="$LINK705_ROOT/var/lib/cloud"
instances="$cloud/instances"
cloud_off="$LINK705_ROOT/etc/cloud/cloud-init.disabled"
qft8_home="$LINK705_ROOT/var/lib/qft8"
skel="$LINK705_ROOT/etc/skel"
# Each fstrim ends within this many seconds: 60 on the card.
if [ -n "$LINK705_ROOT" ]; then trim_limit=${RESET_TRIM_LIMIT:-60}; else trim_limit=60; fi
case "$trim_limit" in ''|*[!0-9]*|0) trim_limit=60 ;; esac
# The boot partition's mount point, remounted for the removal of Imager's
# seed file: /boot/firmware on the card. Under a made-up root (the tests)
# nothing is remounted unless LINK705_BOOT names the mount point.
if [ -n "$LINK705_ROOT" ]; then boot_mount=${LINK705_BOOT:-}; else boot_mount=${LINK705_BOOT:-/boot/firmware}; fi

. "$LINK705_LIB/card-lib.sh"

busy() { echo "factory-reset: another action is in progress; try again in a moment" >&2; exit 1; }

# An update installing the card's software (link705-update.service) is not
# interrupted: nothing is done, not even the locks.
if mode_running link705-update.service; then
  echo "factory-reset: an update is in progress; try again when it is done; nothing was removed" >&2
  exit 1
fi

# qFT8's lock (as qft8-fetch takes it, on descriptor 7), held to the end: no
# install, update or removal of qFT8 can run during the reset. Then the radio
# lock, tried before anything is changed, and let go again because set-mode
# takes it itself; it is taken again for good once the bridge is off.
mkdir -p "$LINK705_RUN" || { echo "factory-reset: cannot make $LINK705_RUN" >&2; exit 1; }
exec 7>>"$LINK705_RUN/qft8-fetch.lock" || { echo "factory-reset: cannot open qFT8's lock file" >&2; exit 1; }
flock -n 7 || busy
radio_lock; case $? in
  0) exec 8>&- ;;
  1) busy ;;
  *) echo "factory-reset: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
esac

# 1. standby
if ! "$LINK705_LIB/set-mode" standby 7>&- </dev/null; then
  echo "factory-reset: the bridge could not be switched off; nothing was removed" >&2
  exit 1
fi
if mode_running qft8-bridge; then
  echo "factory-reset: the bridge is still running; nothing was removed" >&2
  exit 1
fi
if mode_running link705-tci; then
  echo "factory-reset: the TCI server is still running; nothing was removed" >&2
  exit 1
fi
if mode_running link705-varanny; then
  echo "factory-reset: Varanny is still running; nothing was removed" >&2
  exit 1
fi
if mode_running link705-hamlib; then
  echo "factory-reset: Hamlib Streaming is still running; nothing was removed" >&2
  exit 1
fi
radio_lock; case $? in
  0) ;;
  1) echo "factory-reset: another action is in progress; try again in a moment; the bridge was switched off" >&2; exit 1 ;;
  *) echo "factory-reset: cannot use the lock in $LINK705_RUN; nothing was removed; the bridge was switched off" >&2; exit 1 ;;
esac
echo "factory-reset: standby: the bridge is off"

# From here the reset runs to its end: a signal does not cut it short, and
# the card is closed on every way out.
trap '' INT TERM HUP PIPE
trap card_close EXIT

failed=0
# step <ok> <done-line> <failed-line>: one line for the step; a failure counted.
step() {
  if [ "$1" -eq 0 ]; then echo "factory-reset: $2"
  else echo "factory-reset: failed: $3" >&2; failed=$((failed + 1)); fi
}

# linked_dir <directory>: 0 (and said) when the directory is a symbolic link:
# nothing in it is read, removed or written.
linked_dir() {
  [ -L "$1" ] || return 1
  echo "factory-reset: $1 is a symbolic link; it was not followed, and nothing in it was changed" >&2
}

# remove_file <path> [wipe|keep [<label>]]: a plain file removed; nothing
# there is fine. A symbolic link or anything but a plain file, or a file in a
# directory that is a symbolic link, is left as it is and said (checked here,
# before remove_secret, which would remove a link). With wipe (a file that
# holds or held a secret), card-lib's remove_secret: set aside, overwritten,
# removed; one that cannot be overwritten is said and still removed. The
# label names the file in what remove_secret says (default: its path); the
# messages of a link or a file left are the older ones, with the path. 1 if
# left or not overwritten.
remove_file() {
  local p=${1:?} label=${3:-$1}
  ! linked_dir "$(dirname "$p")" || return 1
  if [ -L "$p" ]; then
    echo "factory-reset: $p is a symbolic link; it was not followed and was left as it is" >&2
    return 1
  fi
  [ -e "$p" ] || return 0
  if [ ! -f "$p" ]; then
    echo "factory-reset: $p is not a plain file; it was left as it is" >&2
    return 1
  fi
  if [ "${2:-}" = wipe ]; then
    remove_secret "$p" "$label"
    return $?
  fi
  rm -f -- "${p:?}"
  if [ -e "$p" ]; then echo "factory-reset: could not remove $p" >&2; return 1; fi
  return 0
}

# walk_clean <directory> <what> <label> [strict]: under it, at any depth, on
# its own file system (find -xdev) and following no link (find -P, its
# default): every plain file removed by remove_secret --tree (overwritten
# only when it has one name and is at most 1 MiB), every symbolic link
# removed as a link; the directories stay; then one sync. The files removed
# without being overwritten are said once as a count, named <what>; not a
# failure. With strict, anything else (a fifo, a device) is left, said, 1,
# and whatever plain file or link is still there afterwards is said, 1;
# without it, such entries are left to the caller's rm -rf. A file that could
# not be overwritten: said as <label>, 1. The caller has checked that the
# directory is not a link. Counts the files removed in n_walked.
walk_clean() {
  local p r=0 big=0 rc
  while IFS= read -r -d '' p; do
    if [ -L "$p" ]; then
      rm -f -- "${p:?}"
    elif [ -f "$p" ]; then
      remove_secret --tree "$p" "$3"; rc=$?
      case $rc in 0) ;; 2) big=$((big + 1)) ;; *) r=1 ;; esac
      [ -e "$p" ] || n_walked=$((n_walked + 1))
    elif [ ! -d "$p" ] && [ "${4:-}" = strict ]; then
      echo "factory-reset: $p is not a plain file, a directory or a link; it was left as it is" >&2
      r=1
    fi
  done < <(find "${1:?}" -xdev -mindepth 1 ! -type d -print0 2>/dev/null)
  sync
  [ "$big" -eq 0 ] || echo "factory-reset: $2: $big file$([ "$big" -eq 1 ] && echo ' was' || echo 's were') removed without being overwritten: too large, or with a second name"
  # Whatever plain file or link is still there (find could not read a
  # directory, or a removal failed).
  if [ "${4:-}" = strict ] && [ -n "$(find "${1:?}" -xdev -mindepth 1 \( -type f -o -type l \) -print 2>/dev/null | head -n 1)" ]; then
    echo "factory-reset: not every file under $1 could be removed" >&2
    r=1
  fi
  return "$r"
}

# factory <name> <path> <mode> <owner>: the file replaced by its factory copy,
# with that mode and owner. The copy must be a plain file, and the file a
# plain file or not there; otherwise it is left as it is.
factory() {
  local copy="$share/$1" p=$2
  ! linked_dir "$(dirname "$p")" || return 1
  if [ -L "$copy" ] || [ ! -f "$copy" ]; then
    echo "factory-reset: the factory copy $copy is missing; $p was left as it is" >&2
    return 1
  fi
  if [ -L "$p" ] || { [ -e "$p" ] && [ ! -f "$p" ]; }; then
    echo "factory-reset: $p is a symbolic link or not a plain file; it was left as it is" >&2
    return 1
  fi
  write_atomic "$p" "$3" "$4" < "$copy"
}

# remove_seed: Imager's seed file /boot/firmware/network-config (it holds the
# Wi-Fi network set in Imager, with its password), only a plain file, and any
# network-config.XXXXXX (the seed set aside by a power cut in remove_secret).
# When
# the boot partition is a separate mount that is read-only, it is made
# writable for this one removal and read-only again straight after, whether
# or not the removal worked; one that is writable is left so. 1 if the file
# is left.
remove_seed() {
  local opts opened=no r=0 f aside=no
  ! linked_dir "$boot_dir" || return 1
  for f in "$seed".??????; do [ -e "$f" ] || [ -L "$f" ] && aside=yes; done
  [ -e "$seed" ] || [ -L "$seed" ] || [ "$aside" = yes ] || return 0
  if [ -L "$seed" ] || { [ -e "$seed" ] && [ ! -f "$seed" ]; }; then
    echo "factory-reset: $seed is a symbolic link or not a plain file; it was left as it is" >&2
    return 1
  fi
  if [ -n "$boot_mount" ] && opts=$(findmnt -no OPTIONS "$boot_mount" 2>/dev/null) && [ -n "$opts" ]; then
    case ",$opts," in
      *,ro,*)
        if ! mount -o remount,rw "$boot_mount"; then
          echo "factory-reset: $boot_mount could not be made writable; $seed was left as it is" >&2
          return 1
        fi
        opened=yes ;;
    esac
  fi
  remove_file "$seed" wipe || r=1
  # What a power cut in remove_secret left of it, set aside.
  for f in "$seed".??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    remove_file "$f" wipe || r=1
  done
  if [ "$opened" = yes ]; then
    sync
    if ! mount -o remount,ro "$boot_mount"; then
      echo "factory-reset: $boot_mount could not be made read-only again (the restart puts that right)" >&2
      r=1
    fi
  fi
  return "$r"
}

# remove_cloud_files: cloud-init's files of the first boot, which hold
# Imager's settings (its network with the password among them): every plain
# file under each /var/lib/cloud/instances/<id>/ and under
# /var/lib/cloud/data/, at any depth, removed (walk_clean: overwritten first
# within its bound); the directories stay. Only while /etc/cloud/cloud-init.disabled exists (cloud-init
# then never runs again); otherwise nothing is touched, said, 1. A link in
# place of /var/lib/cloud, the instances directory, an instance or data is
# not followed. Their count is said.
remove_cloud_files() {
  local d r=0
  n_walked=0
  if [ ! -e "$cloud_off" ] && [ ! -L "$cloud_off" ]; then
    echo "factory-reset: cloud-init is not switched off ($cloud_off is missing): its files in $cloud were left as they are" >&2
    return 1
  fi
  if linked_dir "$cloud"; then return 1; fi
  [ -d "$cloud" ] || return 0
  if linked_dir "$instances"; then
    r=1
  elif [ -d "$instances" ]; then
    for d in "$instances"/* "$instances"/.[!.]* "$instances"/..?*; do
      [ -e "$d" ] || [ -L "$d" ] || continue
      if linked_dir "$d"; then r=1; continue; fi
      [ -d "$d" ] || continue
      walk_clean "$d" "cloud-init's files" "a file of cloud-init's first boot" strict || r=1
    done
  fi
  if linked_dir "$cloud/data"; then
    r=1
  elif [ -d "$cloud/data" ]; then
    walk_clean "$cloud/data" "cloud-init's files" "a file of cloud-init's first boot" strict || r=1
  fi
  echo "factory-reset: $n_walked file$([ "$n_walked" -eq 1 ] || echo s) of cloud-init's first boot removed"
  return "$r"
}

# home_as_skel: qFT8's home (/var/lib/qft8) the skeleton's files again, as
# useradd --create-home made it: every entry whose name is not an entry of
# /etc/skel is removed (a directory with all in it, a link as a link); an
# entry whose name is one of /etc/skel's stays as it is. Called after
# qft8_clear and the removal of .qft8-bridge; a .cache or .qft8-bridge that
# is a symbolic link was said and counted there and is left. /etc/skel
# missing or a link: nothing more of the home is touched (said, 0). The home
# a link or not a directory: said, 1.
home_as_skel() {
  local p name r=0
  if [ -L "$skel" ] || [ ! -d "$skel" ]; then
    echo "factory-reset: /etc/skel is missing or a symbolic link: of qFT8's home only qFT8's own files were removed"
    return 0
  fi
  if linked_dir "$qft8_home" || linked_dir "$(dirname "$qft8_home")"; then return 1; fi
  [ -e "$qft8_home" ] || return 0
  if [ ! -d "$qft8_home" ]; then
    echo "factory-reset: $qft8_home is not a directory; it was left as it is" >&2
    return 1
  fi
  for p in "$qft8_home"/* "$qft8_home"/.[!.]* "$qft8_home"/..?*; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    name=${p##*/}
    [ -e "$skel/$name" ] || [ -L "$skel/$name" ] && continue
    case "$name" in .cache|.qft8-bridge) [ -L "$p" ] && continue ;; esac
    _qft8_rm factory-reset "$p" || r=1
  done
  return "$r"
}

# drop_unused: the SD card asked to drop every unused block (fstrim) of the
# root file system, then of the boot partition when it is a separate mount
# (made writable for it when read-only, and read-only again straight after,
# whether or not fstrim worked; one that is not a separate mount is not
# trimmed). Each fstrim under run_limited, at most trim_limit seconds. Both
# done: said. A missing fstrim, one that fails or one that is ended after its
# limit: the fixed line, once, on standard error; not a failure of the reset
# (its files are as a fresh flash leaves them). Returns 1 only when the boot
# partition could not be made read-only again.
drop_unused() {
  local opts opened=no done=yes r=0
  if ! command -v fstrim >/dev/null 2>&1; then
    done=no
  else
    # ext4 gives fstrim a freed block only once its removal is committed.
    sync
    run_limited "$trim_limit" /dev/null fstrim "$LINK705_ROOT/" || done=no
    if [ -n "$boot_mount" ] && opts=$(findmnt -no OPTIONS "$boot_mount" 2>/dev/null) && [ -n "$opts" ]; then
      case ",$opts," in
        *,ro,*) if mount -o remount,rw "$boot_mount" 2>/dev/null; then opened=yes; else done=no; fi ;;
        *) opened=rw ;;
      esac
      if [ "$opened" != no ]; then
        run_limited "$trim_limit" /dev/null fstrim "$boot_mount" || done=no
      fi
      if [ "$opened" = yes ]; then
        sync
        if ! mount -o remount,ro "$boot_mount"; then
          echo "factory-reset: $boot_mount could not be made read-only again (the restart puts that right)" >&2
          r=1
        fi
      fi
    fi
  fi
  if [ "$done" = yes ]; then
    echo "factory-reset: the card's unused space was dropped"
  else
    echo "factory-reset: unused space not dropped: old contents may still be found on the SD card with tools" >&2
  fi
  return "$r"
}

# 2. the card opened
card_open; step $? "the card is open" "the card could not be made writable"

# 3. qFT8, and its own directory with the bridge password
# A stray qFT8 that cannot be ended could change qFT8's directories under the
# removal: then none of qFT8's files are removed.
r=0
if ! qft8_end_strays factory-reset; then
  echo "factory-reset: qFT8's files were not removed" >&2
  r=1
else
  qft8_clear factory-reset || r=1
  if [ -L "$bridge_dir" ] || [ -L "$(dirname "$bridge_dir")" ]; then
    echo "factory-reset: $bridge_dir is under or is a symbolic link; it was not followed and was left as it is" >&2
    r=1
  elif [ -e "$bridge_dir" ]; then
    # Its files (the password qFT8 makes and keeps) overwritten first.
    if [ -d "$bridge_dir" ]; then
      n_walked=0
      walk_clean "$bridge_dir" "qFT8's directory" "a file in qFT8's directory" || r=1
      rm -rf -- "${bridge_dir:?}"
    fi
    if [ -e "$bridge_dir" ] || [ -L "$bridge_dir" ]; then echo "factory-reset: could not remove $bridge_dir" >&2; r=1; fi
  fi
  home_as_skel || r=1
  # /opt/qft8 itself, when nothing is left in it (rmdir removes nothing else).
  q="$LINK705_ROOT/opt/qft8"
  if [ -d "$q" ] && [ ! -L "$q" ] && [ -z "$(ls -A "$q" 2>/dev/null)" ]; then
    rmdir -- "${q:?}" 2>/dev/null || { echo "factory-reset: could not remove the empty $q" >&2; r=1; }
  fi
fi
step "$r" "qFT8 removed" "qFT8 or its password was not removed completely"

# 4. settings: the installer makes the bridge's settings root:root 0644 and
# config.json root:link705 0640.
r=0
remove_file "$etc/bridge-password.env" wipe || r=1
remove_file "$etc/radio-check" || r=1
# What write_atomic and write_secret leave after a power cut in mid-write
# (<file>.XXXXXX), which can hold a password: each overwritten and removed.
# (Every file of these names is removed or replaced here or later, so an
# overwritten leftover that is another name of the file itself does no harm.)
if ! linked_dir "$etc"; then
  for n in qft8-bridge.env config.json bridge-password.env sound-saved wifi-mode tailscale radio-check tci.env varanny.env hamlib.env radio.json; do
    for f in "$etc/$n".??????; do
      [ -e "$f" ] || [ -L "$f" ] || continue
      remove_file "$f" wipe || r=1
    done
  done
fi
factory qft8-bridge.env.example "$settings" 644 root:root || r=1
factory config.example.json "$config" 640 root:link705 || r=1
# The saved radio (the Radio tab's): a fresh card has none.
remove_file "$etc/radio.json" || r=1
# The TCI server's settings.
factory tci.env.example "$etc/tci.env" 644 root:root || r=1
# The TCI server's announcement on the network (tci-announce). Step 1's
# standby has taken it away already; this is for one that outlived it.
remove_file "$LINK705_ROOT/etc/avahi/services/link705-tci.service" || r=1
# Hamlib Streaming's settings, and the announcement file an earlier release
# wrote (rigctld announces itself now).
factory hamlib.env.example "$etc/hamlib.env" 644 root:root || r=1
remove_file "$LINK705_ROOT/etc/avahi/services/link705-hamlib.service" || r=1
# Varanny's settings: the callsign saved on the Varanny tab goes. The owner's
# own /etc/link705/xara (VARA tables for XARA) is removed with everything in
# it, as a fresh flash has none. (/run/link705-varanny is memory.)
factory varanny.env.example "$etc/varanny.env" 644 root:root || r=1
xd="$etc/xara"
if [ -L "$xd" ]; then
  echo "factory-reset: $xd is a symbolic link; it was not followed and was left as it is" >&2
  r=1
elif linked_dir "$etc"; then
  r=1
elif [ -e "$xd" ]; then
  if [ -d "$xd" ]; then
    n_walked=0
    walk_clean "$xd" "XARA's directory" "a file in XARA's directory" || r=1
    rm -rf -- "${xd:?}"
  fi
  if [ -e "$xd" ] || [ -L "$xd" ]; then echo "factory-reset: could not remove $xd" >&2; r=1; fi
fi
# An update's leftovers (never an update in progress: refused above), and
# its switch: off, as on a fresh card.
remove_file "$etc/updates" || r=1
remove_file "$etc/update-betas" || r=1
remove_file "$LINK705_ROOT/var/lib/link705/update-pending" || r=1
for n in update-latest update-notes update.status update.size update-install.err; do
  remove_file "$LINK705_RUN/$n" || r=1
done
us="$LINK705_ROOT/var/lib/link705/staging-update"
if [ -d "$us" ] && ! linked_dir "$us"; then
  n_walked=0
  walk_clean "$us" "the update's staging" "the update's staging" strict || r=1
  find "$us" -xdev -mindepth 1 -depth -type d -exec rmdir -- {} + 2>/dev/null
  [ -z "$(ls -A "$us" 2>/dev/null)" ] || { echo "factory-reset: the update's staging could not be emptied" >&2; r=1; }
fi
step "$r" "settings as shipped" "the settings were not all put back as shipped"

# 5. sound: the levels, and the list of devices whose levels the owner saved,
# emptied (written 0644 root:root, as the installer leaves it) rather than
# removed: a fresh install has it empty.
r=0
remove_file "$asound" || r=1
if linked_dir "$etc"; then
  r=1
elif [ -L "$sound_saved" ] || { [ -e "$sound_saved" ] && [ ! -f "$sound_saved" ]; }; then
  echo "factory-reset: $sound_saved is a symbolic link or not a plain file; it was left as it is" >&2
  r=1
else
  write_atomic "$sound_saved" 644 root:root < /dev/null || r=1
fi
step "$r" "stored sound levels removed" "the stored sound levels were not removed"

# 6. the first boot's files under the in-memory mounts: the owner's network
# and password in cloud-init's log, the networks NetworkManager saw.
"$LINK705_LIB/under-clean" 7>&- 8>&- </dev/null
step $? "the first boot's logs and NetworkManager's state under the in-memory mounts removed" \
  "the first boot's logs and NetworkManager's state under the in-memory mounts were not all removed"

# 7. Tailscale, before the SSH login: tailscale reset removes SSH's lock to
# the Tailscale address itself (nothing else ever does). Its own words go to
# the output; a failure is counted and the reset goes on.
ts_said=$("$LINK705_LIB/tailscale" reset 7>&- 8>&- </dev/null 2>&1)
ts_rc=$?
[ -z "$ts_said" ] || { if [ "$ts_rc" -eq 0 ]; then printf '%s\n' "$ts_said"; else printf '%s\n' "$ts_said" >&2; fi; }
step "$ts_rc" "Tailscale switched off, signed out and removed; SSH is no longer tied to it" "Tailscale was not removed completely"

# 7a. GPS and the time server, as a fresh install has them: the units
# disabled and stopped, the switches and their files removed, chrony
# restarted (its generated configuration follows the switches). Done here
# directly, not through gps off. A failure is counted and the reset goes on.
r=0
# A unit that is not installed (systemctl cat fails) is nothing to do; one
# that is installed and cannot be disabled or stopped is a failure.
for u in link705-gpsd link705-gps-i2c@3 link705-gps-i2c@1; do
  systemctl cat "$u" >/dev/null 2>&1 || continue
  systemctl disable "$u" >/dev/null 2>&1 || { echo "factory-reset: $u could not be disabled" >&2; r=1; }
  systemctl stop "$u" >/dev/null 2>&1 || { echo "factory-reset: $u could not be stopped" >&2; r=1; }
done
for f in "$etc/gps" "$etc/timeserver" "$etc/gps.env" \
  "$LINK705_ROOT/etc/avahi/services/link705-gpsd.service" "$LINK705_ROOT/etc/avahi/services/link705-ntp.service" \
  "$LINK705_ROOT/etc/NetworkManager/dnsmasq-shared.d/link705-ntp.conf"; do
  remove_file "$f" || r=1
done
if systemctl cat chrony >/dev/null 2>&1; then
  systemctl restart chrony >/dev/null 2>&1 || { echo "factory-reset: chrony could not be restarted" >&2; r=1; }
fi
step "$r" "GPS and the time server switched off, their files removed" "GPS and the time server were not switched off completely"

# 7b. TCIBridge (beta), the second TCI server of the TCI tab: tcibridge reset
# removes the choice (the TCI unit's drop-in), and an earlier release's
# settings file and download; the program stays. The TCI unit is stopped
# (standby). Its own words go to the output; a failure is counted and the
# reset goes on.
tb_said=$("$LINK705_LIB/tcibridge" reset 7>&- 8>&- </dev/null 2>&1)
tb_rc=$?
[ -z "$tb_said" ] || { if [ "$tb_rc" -eq 0 ]; then printf '%s\n' "$tb_said"; else printf '%s\n' "$tb_said" >&2; fi; }
step "$tb_rc" "the TCI server is the card's own again" "the choice of TCI server was not put back completely"

# 8. the SSH login of a card made from the image, as the image ships it.
# ssh-login tells the cards apart itself: exit 2 is a card whose login is its
# owner's.
ssh_said=$("$LINK705_LIB/ssh-login" reset 7>&- 8>&- </dev/null 2>&1)
ssh_rc=$?
case $ssh_rc in
  0) [ -z "$ssh_said" ] || printf '%s\n' "$ssh_said"
     step 0 "the SSH login is as the image ships it: SSH off, no password, no keys, none of its own files; a new password can be generated" "" ;;
  2) echo "factory-reset: the SSH login is the owner's (the card was not made from the image): left as it is" ;;
  *) [ -z "$ssh_said" ] || printf '%s\n' "$ssh_said" >&2
     step 1 "" "the SSH login was not all put back as the image ships it" ;;
esac

# new_machine_id: a new /etc/machine-id (and D-Bus's own copy, when it is a
# plain file), written whole: 32 lowercase hex characters from /dev/urandom,
# checked before anything is written. A link or a directory in its place is
# left as it is and said. 1 if the id is not new.
new_machine_id() {
  local mid="$LINK705_ROOT/etc/machine-id" dbus="$LINK705_ROOT/var/lib/dbus/machine-id" id
  if [ -L "$mid" ]; then
    echo "factory-reset: $mid is a symbolic link; it was not followed and was left as it is" >&2
    return 1
  fi
  if [ -e "$mid" ] && [ ! -f "$mid" ]; then
    echo "factory-reset: $mid is not a plain file; it was left as it is" >&2
    return 1
  fi
  id=$(od -An -tx1 -N16 /dev/urandom 2>/dev/null | tr -d ' \n')
  case "$id" in *[!0-9a-f]*) id='' ;; esac
  if [ "${#id}" -ne 32 ]; then
    echo "factory-reset: no new machine id could be made from /dev/urandom" >&2
    return 1
  fi
  printf '%s\n' "$id" | write_atomic "$mid" 444 root:root || return 1
  if [ -L "$dbus" ] || [ ! -e "$dbus" ]; then return 0; fi
  if [ ! -f "$dbus" ]; then
    echo "factory-reset: $dbus is not a plain file; it was left as it is" >&2
    return 1
  fi
  printf '%s\n' "$id" | write_atomic "$dbus" 444 root:root
}

# 9. the machine id, not on a card whose login is its owner's.
if [ "$ssh_rc" -ne 2 ]; then
  new_machine_id
  mid_rc=$?
  # The host keys are new only when ssh-login reset did all it had to.
  if [ "$ssh_rc" -eq 0 ]; then
    step "$mid_rc" "the card has a new identity (SSH host keys, machine id)" "the card's machine id was not renewed"
  else
    step "$mid_rc" "the card has a new machine id" "the card's machine id was not renewed"
  fi
fi

# 10. Wi-Fi, last
r=0
# Imager's network, in its seed file and in cloud-init's copies.
remove_seed || r=1
remove_cloud_files || r=1
# NetworkManager's directory holds nothing but networks: every file in it
# goes, whatever its name (a card imaged the older way keeps its network in
# preconfigured.nmconnection), but the card's own. Only their number is
# said: a file's name can be the network's name.
if linked_dir "$conns"; then
  r=1
else
  n=0
  for f in "$conns"/* "$conns"/.[!.]* "$conns"/..?*; do
    [ "$f" != "$ap_file" ] || continue
    [ -e "$f" ] || [ -L "$f" ] || continue
    # Each overwritten first, but a leftover that is another name of the
    # card's own network's file (a power cut in write_secret) is only removed:
    # that file is written anew below.
    if [ "$f" -ef "$ap_file" ]; then w=keep; else w=wipe; fi
    if remove_file "$f" "$w" "a saved network's file"; then n=$((n + 1)); else r=1; fi
  done
  echo "factory-reset: $n file$([ "$n" -eq 1 ] || echo s) of saved networks removed"
fi
# Every netplan file that holds a Wi-Fi network, whatever its name; one that
# holds a wired one too goes whole (a wired port gets its address without
# a file). Files without wifis: stay.
if linked_dir "$netplan"; then
  r=1
else
  for f in "$netplan"/*.yaml; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    if [ -L "$f" ] || [ ! -f "$f" ]; then
      echo "factory-reset: $f is a symbolic link or not a plain file; it was not read and was left as it is" >&2
      r=1
    elif grep -q -E '^[[:space:]]*wifis:' "$f"; then
      if remove_file "$f" wipe; then echo "factory-reset: netplan file removed: ${f##*/}"; else r=1; fi
    fi
  done
  # A netplan file set aside by a power cut in remove_secret (netplan reads
  # only *.yaml): overwritten and removed.
  for f in "$netplan"/*.yaml.??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    remove_file "$f" wipe || r=1
  done
fi
# The switch on the Wi-Fi page: without its file the card is an Access Point.
remove_file "$etc/wifi-mode" || r=1
if [ -L "$conns" ]; then
  : # said above; the card's own network is not written through it
elif [ -L "$ap_file" ] || [ -d "$ap_file" ]; then
  echo "factory-reset: $ap_file is a symbolic link or a directory; the card's own network was not written" >&2
  r=1
elif ! "$LINK705_LIB/wifi" ap-default 7>&- 8>&- </dev/null; then
  echo "factory-reset: the card's own network could not be written" >&2
  r=1
fi
step "$r" "Wi-Fi networks removed; the card's own network is Link-705 with the password abcdefgh" \
  "the Wi-Fi networks were not all removed, or the card's own network not written"

# 11. the unused space: not counted when fstrim cannot do it (said in its
# fixed line); counted only when the boot partition stays writable.
if ! drop_unused; then
  step 1 "" "the boot partition could not be made read-only again (a reboot puts that right)"
fi

# 12. the card closed
trap - EXIT
# Read-only again is said only when it is so: a card someone made writable
# (sudo remount) before the reset stays writable until the restart.
if ! card_close; then
  step 1 "" "the card could not be made read-only again (a reboot puts that right)"
elif _card_is_ro; then
  echo "factory-reset: the card is read-only again"
elif [ "$(cat "$LINK705_RUN/card.was" 2>/dev/null)" = rw ]; then
  echo "factory-reset: the card was writable before the reset and stays writable until the restart"
else
  echo "factory-reset: the card stays writable while another action uses it; the restart makes it read-only"
fi

# 13. the restart
if ! "$LINK705_LIB/power" reboot 7>&- 8>&- </dev/null; then
  step 1 "" "the restart could not be asked for"
  echo "factory-reset: finished with $failed step$([ "$failed" -eq 1 ] || echo s) failed; the card did not restart: restart it by hand" >&2
  exit 1
fi
if [ "$failed" -eq 0 ]; then
  echo "factory-reset: done; the card restarts as Link-705"
  exit 0
fi
echo "factory-reset: finished with $failed step$([ "$failed" -eq 1 ] || echo s) failed; the card restarts" >&2
exit 1
