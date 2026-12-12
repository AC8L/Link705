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
# password abcdefgh. On a card made from the image SSH is off again and its
# login's password locked, as the image ships (ssh-login reset): this is the
# one way to a new SSH password, which the Main page generates only once. The card's
# software, its read-only setup, its users and the wired network are part of
# the image and are not touched; nor is the SSH access of a card its owner set
# up with the installer.
#
# In this order, going on after a step that fails and counting it:
#   1. standby (set-mode): the bridge stopped and no longer enabled. If that
#      fails, or the bridge still runs, the reset stops here: exit 1,
#      nothing removed, no restart.
#   2. the card opened
#   3. qFT8 removed as qft8-fetch remove does it (card-lib's qft8_end_strays,
#      then qft8_clear), and also its own directory
#      /var/lib/qft8/.qft8-bridge (its password). A process of the user qft8
#      that survives a KILL keeps all of qFT8's files; the step fails.
#   4. settings: bridge-password.env, radio-check and the half-written
#      <file>.XXXXXX leftovers of the three settings files removed; the
#      bridge's settings and config.json replaced by the factory copies in
#      /usr/local/share/link705, with the owner and mode the installer gives
#      them (a missing factory copy leaves that file as it is)
#   5. the stored sound levels removed, and the list of sound devices the
#      owner saved (/etc/link705/sound-saved) emptied, as a fresh install
#      leaves it: every USB sound device gets the card's default levels again
#   6. what the first boot left on the SD card under the in-memory mounts
#      on /var/log and /var/lib/NetworkManager (under-clean): cloud-init's
#      logs (cloud-init.log holds the network set in Imager, with its
#      password), the journal, NetworkManager's state
#   7. the SSH login of a card made from the image: SSH off and the login's
#      password locked (ssh-login reset, which tells the cards apart: a card
#      set up with the installer keeps its owner's login and SSH, and that is
#      said). Before Wi-Fi, so that the card never comes up as Link-705 with
#      the public password abcdefgh and a login still open.
#   8. Wi-Fi, last, because it is what takes the card off the network the
#      owner is on: Imager's seed file /boot/firmware/network-config (the
#      boot partition made writable for it and read-only again) and
#      cloud-init's copies of it (network-config.json and obj.pkl under
#      /var/lib/cloud/instances/*/); every file in NetworkManager's
#      directory but the card's own network, whatever its name; every
#      netplan file that holds a Wi-Fi network (one without wifis: stays);
#      the Wi-Fi page's switch (/etc/link705/wifi-mode) removed, so the card
#      is an Access Point; then the card's own network as shipped (wifi
#      ap-default). No
#      NetworkManager reload: the card restarts. Imager's user-data and
#      meta-data (the login user, SSH) and the rest of cloud-init's files
#      stay.
#   9. the card closed
#  10. the restart asked for as power reboot asks for it, two seconds later,
#      so that the page's answer reaches the client first. It restarts also
#      after a step failed: a half-reset card that stays up is worse than one
#      that comes up and can be reset again.
#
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
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"

if [ $# -ne 1 ] || [ "$1" != RESET ]; then
  echo "usage: factory-reset RESET (the word in capital letters, to confirm)" >&2
  exit 2
fi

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
instances="$LINK705_ROOT/var/lib/cloud/instances"
# The boot partition's mount point, remounted for the removal of Imager's
# seed file: /boot/firmware on the card. Under a made-up root (the tests)
# nothing is remounted unless LINK705_BOOT names the mount point.
if [ -n "$LINK705_ROOT" ]; then boot_mount=${LINK705_BOOT:-}; else boot_mount=${LINK705_BOOT:-/boot/firmware}; fi

. "$LINK705_LIB/card-lib.sh"

busy() { echo "factory-reset: another action is in progress; try again in a moment" >&2; exit 1; }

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
radio_lock; case $? in
  0) ;;
  1) echo "factory-reset: another action is in progress; try again in a moment; the bridge was switched off" >&2; exit 1 ;;
  *) echo "factory-reset: cannot use the lock in $LINK705_RUN; nothing was removed; the bridge was switched off" >&2; exit 1 ;;
esac
echo "factory-reset: standby: the bridge is off"

# From here the reset runs to its end: a signal does not cut it short, and
# the card is closed on every way out.
trap '' INT TERM HUP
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

# remove_file <path>: a plain file removed; nothing there is fine. A symbolic
# link or anything but a plain file, or a file in a directory that is a
# symbolic link, is left as it is and said. 1 if left.
remove_file() {
  local p=${1:?}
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
  rm -f -- "${p:?}"
  if [ -e "$p" ]; then echo "factory-reset: could not remove $p" >&2; return 1; fi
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
# Wi-Fi network set in Imager, with its password), only a plain file. When
# the boot partition is a separate mount that is read-only, it is made
# writable for this one removal and read-only again straight after, whether
# or not the removal worked; one that is writable is left so. 1 if the file
# is left.
remove_seed() {
  local opts opened=no r=0
  ! linked_dir "$boot_dir" || return 1
  [ -e "$seed" ] || [ -L "$seed" ] || return 0
  if [ -L "$seed" ] || [ ! -f "$seed" ]; then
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
  remove_file "$seed" || r=1
  if [ "$opened" = yes ]; then
    sync
    if ! mount -o remount,ro "$boot_mount"; then
      echo "factory-reset: $boot_mount could not be made read-only again (the restart puts that right)" >&2
      r=1
    fi
  fi
  return "$r"
}

# remove_cloud_copies: cloud-init's copies of Imager's network, in every
# /var/lib/cloud/instances/<id>/: network-config.json and obj.pkl, plain
# files only. Nothing else of cloud-init is touched: with
# /etc/cloud/cloud-init.disabled in place it never runs again. A link in
# place of the instances directory or of an instance is not followed. 1 if
# anything is left.
remove_cloud_copies() {
  local d r=0
  if linked_dir "$instances" || linked_dir "$(dirname "$instances")"; then return 1; fi
  [ -d "$instances" ] || return 0
  for d in "$instances"/* "$instances"/.[!.]* "$instances"/..?*; do
    [ -e "$d" ] || [ -L "$d" ] || continue
    if linked_dir "$d"; then r=1; continue; fi
    [ -d "$d" ] || continue
    remove_file "$d/network-config.json" || r=1
    remove_file "$d/obj.pkl" || r=1
  done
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
    if [ -d "$bridge_dir" ]; then rm -rf -- "${bridge_dir:?}"; fi
    if [ -e "$bridge_dir" ] || [ -L "$bridge_dir" ]; then echo "factory-reset: could not remove $bridge_dir" >&2; r=1; fi
  fi
fi
step "$r" "qFT8 removed" "qFT8 or its password was not removed completely"

# 4. settings: the installer makes the bridge's settings root:root 0644 and
# config.json root:link705 0640.
r=0
remove_file "$etc/bridge-password.env" || r=1
remove_file "$etc/radio-check" || r=1
# What write_atomic leaves after a power cut in mid-write (<file>.XXXXXX),
# which can hold a password.
if ! linked_dir "$etc"; then
  for f in "$etc"/qft8-bridge.env.?????? "$etc"/config.json.?????? "$etc"/bridge-password.env.??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    remove_file "$f" || r=1
  done
fi
factory qft8-bridge.env.example "$settings" 644 root:root || r=1
factory config.example.json "$config" 640 root:link705 || r=1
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

# 7. the SSH login of a card made from the image: off, as the image ships.
# ssh-login tells the cards apart itself: exit 2 is a card whose login is its
# owner's.
ssh_said=$("$LINK705_LIB/ssh-login" reset 7>&- 8>&- </dev/null 2>&1)
case $? in
  0) step 0 "SSH is off and its login's password is locked, as the image ships: a new password can be generated" "" ;;
  2) echo "factory-reset: the SSH login is the owner's (the card was not made from the image): left as it is" ;;
  *) [ -z "$ssh_said" ] || printf '%s\n' "$ssh_said" >&2
     step 1 "" "SSH was not switched off, or its login's password not locked" ;;
esac

# 8. Wi-Fi, last
r=0
# Imager's network, in its seed file and in cloud-init's copies.
remove_seed || r=1
remove_cloud_copies || r=1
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
    if remove_file "$f"; then n=$((n + 1)); else r=1; fi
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
      if remove_file "$f"; then echo "factory-reset: netplan file removed: ${f##*/}"; else r=1; fi
    fi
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

# 9. the card closed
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

# 10. the restart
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
