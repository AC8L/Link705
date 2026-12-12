#!/usr/bin/env bash
# link705-firstboot: runs once, on the first boot of a card flashed from the
# Link705 image (link705-firstboot.service), and then never again.
#
# The image is built with the card still writable and cloud-init still on, so
# that the stock first boot can do its work: grow the system to the size of
# the SD card, make the SSH host keys and the machine id, and apply what was
# set in Raspberry Pi Imager (user, SSH key, Wi-Fi network, country,
# hostname), which arrives through cloud-init. (Imager 2 offers no
# customisation for an image picked with "Use custom", so a card flashed that
# way gets none of it; the handling here is for a tool that does provide it.)
# Once that is done, this makes sure of the SSH host keys, settles the card's
# login (below: SSH off and no password unless a login was chosen in Imager),
# removes cloud-init's logs (they hold the Wi-Fi password set in Imager), and
# makes the card what install-card.sh makes it on a running card:
#   - /etc/fstab read-only from the next boot (deploy/helpers/readonly-fstab),
#   - cloud-init off (it cannot write its state on a read-only card),
# and restarts the card. From the second boot on the card is read-only.
#
# It waits for cloud-init itself rather than being ordered after it:
# cloud-final.service comes after multi-user.target, so a unit wanted by that
# target cannot also come after it. The unit is Type=simple for the same
# reason: the boot does not wait for this script.
#
# A fault is said in the journal and the card is left writable: a writable
# card still works, a card that cannot boot does not.
set -u
marker=/etc/link705/firstboot-pending
lib=/usr/local/lib/link705
share=/usr/local/share/link705
fstab=/etc/fstab

[ -e "$marker" ] || { echo "link705-firstboot: nothing to do (no $marker)"; exit 0; }

# Imager's settings come through cloud-init. Wait for it to finish (at most
# ten minutes), so that the user and the Wi-Fi network are in place before
# the card turns read-only.
if command -v cloud-init >/dev/null 2>&1 && [ ! -e /etc/cloud/cloud-init.disabled ]; then
  echo "link705-firstboot: waiting for cloud-init to finish"
  timeout 600 cloud-init status --wait >/dev/null 2>&1 ||
    echo "link705-firstboot: cloud-init did not report done within ten minutes; going on" >&2
fi

# The SSH host keys. The stock first boot makes them, but the image no longer
# switches SSH on, and from the next boot /etc is read-only: the Main page's
# "Generate" (ssh-login) only starts SSH and counts on the keys being there.
# ssh-keygen -A makes only the kinds that are missing and leaves keys that
# exist alone. After cloud-init, which may make new ones itself.
if command -v ssh-keygen >/dev/null 2>&1; then
  if ssh-keygen -A >/dev/null 2>&1; then
    echo "link705-firstboot: the SSH host keys are in place"
  else
    echo "link705-firstboot: ssh-keygen could not make the SSH host keys" >&2
  fi
fi

# The card's login (README, "Logging in"). One of two:
#   the image's  Nobody chose a login: pi exists, its password is still
#                locked or empty (cloud-init locks it), and no other login
#                user (uid 1000 to 59999) was made in Imager. The card gets
#                no password at all and SSH stays off. /etc/link705/ssh-login
#                (user=pi) tells the card's pages that this login is theirs
#                to manage: "Generate" on the Main page makes a password,
#                once, and switches SSH on (deploy/helpers/ssh-login.sh).
#   the owner's  A user, or a password for pi (a real hash), was set in
#                Imager. It is kept, SSH is switched on for it as on images
#                before this one, and there is no ssh-login file: the pages
#                do not touch a login that is not theirs.
others=$(getent passwd | awk -F: '$1 != "pi" && $3 >= 1000 && $3 < 60000 { print $1 }')
login=owner
if [ -n "$others" ]; then
  echo "link705-firstboot: a user was set in Imager ($others): the login is its owner's"
elif getent passwd pi >/dev/null; then
  case "$(getent shadow pi | cut -d: -f2)" in
    ''|'!'*|'*'*) login=image ;;
    *) echo "link705-firstboot: pi has a password of its own: the login is its owner's" ;;
  esac
else
  login=none
fi
# The file the pages read: one line, a plain file, root's, readable by all.
ssh_login_file() {
  rm -f /etc/link705/ssh-login
  install -m 644 /dev/null /etc/link705/ssh-login || return 1
  printf 'user=pi\n' > /etc/link705/ssh-login
}
case "$login" in
  image)
    if ssh_login_file; then
      # The same word the factory reset uses, so a fresh card and a reset
      # card are alike: SSH off (whatever the stock first boot did) and the
      # password locked (an empty one too). LINK705_CARD_HELD=1: the card
      # is still writable on this boot, so the helper must not open or close
      # it.
      if LINK705_CARD_HELD=1 "$lib/ssh-login" reset </dev/null; then
        echo "link705-firstboot: SSH is off and pi has no password; one is generated on the Main page"
      else
        echo "link705-firstboot: ssh-login reset failed: SSH or pi's password may not be as the image ships them" >&2
      fi
    else
      echo "link705-firstboot: could not write /etc/link705/ssh-login: the Main page will not offer SSH" >&2
    fi ;;
  owner)
    if systemctl enable ssh.service >/dev/null 2>&1; then
      echo "link705-firstboot: SSH is on for the login set in Imager"
    else
      echo "link705-firstboot: SSH could not be switched on for the login set in Imager" >&2
    fi ;;
  none)
    echo "link705-firstboot: the card has no login user: SSH stays off" ;;
esac

# cloud-init's logs: cloud-init.log holds the network set in Imager, with its
# Wi-Fi password, and the login's password hash. From the next boot /var/log
# is in memory and these files would stay on the SD card unseen, so they go
# now, while cloud-init has finished and /var/log is still the card's own.
# Removed here directly (plain files only, no link followed): under-clean is
# for later, when the in-memory mounts hide them.
n=0
for f in /var/log/cloud-init*; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  rm -f -- "$f" && n=$((n + 1))
done
echo "link705-firstboot: $n of cloud-init's logs removed"

if bash "$lib/readonly-fstab" "$fstab" "$share/readonly-extras.conf" > "$fstab.link705-new"; then
  [ -e "$fstab.link705-orig" ] || cp -p "$fstab" "$fstab.link705-orig"
  chmod 644 "$fstab.link705-new"
  sync
  mv -f "$fstab.link705-new" "$fstab"
  # mount prints a hint at every boot when fstab is newer than the moment
  # systemd started, and on a card with no clock chip that moment is the time
  # in this file. Bring it up to date; a missing file is not made.
  [ ! -e /var/lib/systemd/timesync/clock ] || touch /var/lib/systemd/timesync/clock || true
  echo "link705-firstboot: $fstab set up for a read-only card (the original is $fstab.link705-orig)"
else
  rm -f "$fstab.link705-new"
  echo "link705-firstboot: readonly-fstab refused $fstab; the card stays WRITABLE" >&2
fi

if [ -d /etc/cloud ]; then
  : > /etc/cloud/cloud-init.disabled
  echo "link705-firstboot: cloud-init is off from the next boot"
fi

rm -f "$marker"
sync
echo "link705-firstboot: first boot done; restarting into the read-only card"
systemctl --no-block reboot
