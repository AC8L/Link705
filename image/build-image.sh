#!/usr/bin/env bash
# image/build-image.sh [--out DIR] [--work DIR] [--release YYYY-MM-DD --sha256 HEX]
#                      [--wifi-country CC] [--hostname NAME] [--build-label LABEL]
#
# --build-label LABEL (1 to 16 of A-Z a-z 0-9 . _ -) marks a test image: the
# file is link705-<VERSION>-<LABEL>.img.xz, and the version the card shows at
# the foot of its pages is <VERSION>+<LABEL> (the pages show only letters,
# digits and . _ + -, so no space or parenthesis). The workflow gives the
# commit's first 7 hex digits in a private repository. A release build does not
# use it: without the option the file name and the version are those of VERSION.
#
# --hostname NAME (default link705) is the system's host name, which is only
# the name the card gives the router: once installed, the card answers at
# link705.local, or at <bridge name>.local once the bridge has a name,
# whatever NAME is.
#
# Builds the Link705 SD card image: the stock Raspberry Pi OS Lite (64-bit)
# image from downloads.raspberrypi.com, with scripts/install-card.sh run inside
# it (--no-live: files, packages, users and units, nothing that needs a running
# system), packed again as a .img.xz that Raspberry Pi Imager can write.
#
# Run as root on Linux, from a checkout where "make build" has been run (the
# programs in bin/linux-arm64/, TCIBridge's tci-bridge among them,
# bin/hamlib-arm64/ and bin/hamlib-stream-arm64/), or with
# image/docker-build.sh, which needs only Docker. On an arm64 machine (the GitHub runner ubuntu-24.04-arm, an
# Apple Silicon Mac, a Raspberry Pi 4/5) the image's programs run natively;
# on x86-64 it needs qemu-user-static with binfmt_misc registered for aarch64
# (docker-build.sh registers it).
#
# What the image does differently from a card set up with make card-install:
# its first boot stays writable with cloud-init on, so that the stock first
# boot and Raspberry Pi Imager's settings (user, SSH key, Wi-Fi, country) can
# do their work; link705-firstboot then makes the card read-only and restarts
# it (image/link705-firstboot.sh). SSH is off and its login, pi, has no
# password until one is generated on the card's SSH page, unless a login is
# set in Imager (see link705-firstboot.sh; Imager 2 offers no customisation
# for an image picked with "Use custom"). The image contains no qFT8: qFT8 is
# installed from the card's qFT8 page.
#
# The image also carries the driver of the Digirig Zero hat's codec, built
# for the image's kernels (image/digirig-zero-driver.sh), and the hat's
# overlay: a hat with a programmed EEPROM is found at boot.
#
# Writes <out>/link705-<VERSION>[-<LABEL>].img.xz, the update file
# <out>/link705-<VERSION>[-<LABEL>]-update.tar.gz (the same staged files, packed
# by scripts/make-update-file.sh, for a card to install from the release page),
# and <out>/SHA256SUMS with the checksums of both. (The name leaves out
# Raspberry Pi OS on purpose: the file must not be mistaken for the stock
# image.) The image records its base OS in /usr/local/share/link705/base-os
# (raspios= and kernels=), and the update file's MANIFEST repeats it: a card
# updates only from a file made for the base OS it has. The downloaded image is
# kept in <work> and reused if its checksum still matches.
# Exit 0 done, 1 failed, 2 refused arguments.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$(cd "$here/.." && pwd)
# shellcheck source=base-image.conf
. "$here/base-image.conf"

out="$src/dist"; work="$src/.image-work"
release=$RPIOS_RELEASE; sha256=$RPIOS_SHA256; release_given=no; sha_given=no
wifi_country=US; host_name=link705; build_label=''
# Room added to the system partition for the packages install-card.sh adds.
# The card grows to the whole SD card at its first boot anyway.
GROW=1G

usage() {
  echo "usage: build-image.sh [--out DIR] [--work DIR] [--release YYYY-MM-DD --sha256 HEX] [--wifi-country CC] [--hostname NAME] [--build-label LABEL]" >&2
  echo "  --hostname NAME: the name the card gives the router (default link705); the card answers at" >&2
  echo "  link705.local, or <bridge name>.local once the bridge has a name, whatever NAME is" >&2
  echo "  --build-label LABEL: marks a test image (1 to 16 of A-Z a-z 0-9 . _ -): the file is link705-<VERSION>-<LABEL>.img.xz" >&2
  echo "  and the card's version is <VERSION>+<LABEL>; a release build does not use it" >&2
  exit 2
}
refuse() { echo "build-image: $1" >&2; exit 2; }
die() { echo "build-image: $1" >&2; exit 1; }
say() { echo; echo "== $*"; }

while [ $# -gt 0 ]; do
  [ $# -ge 2 ] && [ -n "$2" ] || usage
  case "$1" in
    --out) out=$2 ;;
    --work) work=$2 ;;
    --release) release=$2; release_given=yes ;;
    --sha256) sha256=$2; sha_given=yes ;;
    --wifi-country) wifi_country=$2 ;;
    --hostname) host_name=$2 ;;
    --build-label) build_label=$2 ;;
    *) usage ;;
  esac
  shift 2
done
# A release other than the pinned one must come with its own checksum.
[ "$release_given" = "$sha_given" ] || [ "$release" = "$RPIOS_RELEASE" ] ||
  refuse "--release and --sha256 go together"
case "$release" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) refuse "--release is not YYYY-MM-DD: $release" ;; esac
[[ "$sha256" =~ ^[0-9a-f]{64}$ ]] || refuse "--sha256 is not 64 lower-case hexadecimal digits"
[[ "$wifi_country" =~ ^[A-Z]{2}$ ]] || refuse "--wifi-country is not two capital letters (ISO 3166, e.g. US, DE, GB): $wifi_country"
[[ "$host_name" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || refuse "--hostname is not a valid host name: $host_name"
# The rule of the pages for the version at the foot (CARD_VERSION_RE in
# web/link705web/app.py): the card's version must match it or nothing is shown.
# scripts/build-image_test.sh fails if the two differ.
page_version_re='^[A-Za-z0-9._+-]{1,24}$'
# matches STRING REGEX: in the C locale, so that A-Z is only the capital
# letters, and as a whole (not line by line: a newline never matches).
matches() { local LC_ALL=C; [[ $1 =~ $2 ]]; }
version=$(tr -d '[:space:]' < "$src/VERSION" 2>/dev/null) || version=''
card_version=$version
if [ -n "$build_label" ]; then
  matches "$build_label" '^[A-Za-z0-9._-]{1,16}$' ||
    { echo "build-image: --build-label is not 1 to 16 of A-Z a-z 0-9 . _ -" >&2; usage; }
  card_version="$version+$build_label"
  matches "$card_version" "$page_version_re" ||
    refuse "the card's version $card_version would not be shown by the pages (1 to 24 of A-Z a-z 0-9 . _ + -): use a shorter label"
fi

# The programs make build puts in bin/linux-arm64, Varanny's xara and varanny
# and TCIBridge's tci-bridge among them, Hamlib in bin/hamlib-arm64 and the
# second Hamlib (of Hamlib Streaming) in bin/hamlib-stream-arm64, looked for
# before anything else is: a release without them would give the cards that
# update from it no Varanny, no TCIBridge, no Hamlib, or no Hamlib Streaming.
for f in VERSION bin/linux-arm64/link705d bin/linux-arm64/benchprobe bin/linux-arm64/xara bin/linux-arm64/varanny bin/linux-arm64/tci-bridge bin/hamlib-arm64/rigctl bin/hamlib-arm64/rigctld bin/hamlib-arm64/models.txt bin/hamlib-stream-arm64/rigctld bin/hamlib-stream-arm64/COPYING bin/hamlib-stream-arm64/COPYING.LIB bin/hamlib-stream-arm64/AVAHI-COPYRIGHT bin/hamlib-stream-arm64/AVAHI-VERSION scripts/install-card.sh; do
  [ -f "$src/$f" ] || die "$src/$f is missing (run make build first)"
done
[ "$(uname -s)" = Linux ] || die "runs on Linux only"
[ "$(id -u)" -eq 0 ] || die "run as root (sudo $0)"
for t in curl sha256sum xz losetup partx parted e2fsck resize2fs mount umount chroot findmnt truncate; do
  command -v "$t" >/dev/null || die "$t is missing"
done
commit=$(git -C "$src" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)

base="$release-raspios-trixie-arm64-lite"
url="https://downloads.raspberrypi.com/raspios_lite_arm64/images/raspios_lite_arm64-$release/$base.img.xz"
name="link705-$version"
[ -z "$build_label" ] || name="$name-$build_label"
img="$work/$name.img"
mnt="$work/mnt"
mkdir -p "$work" "$out"

boot_loop=''; root_loop=''
cleanup() {
  local rc=$?
  set +e
  if mountpoint -q "$mnt" 2>/dev/null; then umount -R "$mnt" || umount -R -l "$mnt"; fi
  [ -z "$boot_loop" ] || losetup -d "$boot_loop"
  [ -z "$root_loop" ] || losetup -d "$root_loop"
  [ "$rc" -eq 0 ] || echo "build-image: FAILED (exit $rc)" >&2
  exit "$rc"
}
trap cleanup EXIT

say "stock image: Raspberry Pi OS Lite $release (64-bit)"
if [ -f "$work/$base.img.xz" ] && echo "$sha256  $work/$base.img.xz" | sha256sum -c --status; then
  echo "already downloaded: $work/$base.img.xz"
else
  curl -fL --retry 3 -o "$work/$base.img.xz.part" "$url"
  mv -f "$work/$base.img.xz.part" "$work/$base.img.xz"
  echo "$sha256  $work/$base.img.xz" | sha256sum -c - || die "the downloaded image does not match its SHA-256; refused"
fi

say "unpacking and growing the system partition by $GROW"
xz -dc "$work/$base.img.xz" > "$img"
truncate -s "+$GROW" "$img"
parted -s "$img" resizepart 2 100%
# part_loop <n>: a loop device over partition n of the image alone. Found by
# its offset, not with losetup -P, whose partition devices need udev (a
# container has none).
part_loop() {
  local start sectors
  read -r start sectors < <(partx -g -o START,SECTORS -n "$1" "$img") || die "no partition $1 in $img"
  losetup -f --show -o $((start * 512)) --sizelimit $((sectors * 512)) "$img"
}
boot_loop=$(part_loop 1)
root_loop=$(part_loop 2)
e2fsck -f -y "$root_loop" || [ $? -le 1 ] || die "e2fsck failed on the system partition"
resize2fs "$root_loop"

say "mounting"
mkdir -p "$mnt"
mount "$root_loop" "$mnt"
mount "$boot_loop" "$mnt/boot/firmware"
chroot "$mnt" /bin/true 2>/dev/null ||
  die "cannot run the image's arm64 programs here: on x86-64, register qemu for aarch64 (apt-get install qemu-user-static binfmt-support, or use image/docker-build.sh)"
mount -t proc proc "$mnt/proc"
mount -t sysfs sysfs "$mnt/sys"
mount --bind /dev "$mnt/dev"
mount --bind /dev/pts "$mnt/dev/pts"
# /run in memory, as on a booted card. install-card.sh makes /etc/resolv.conf
# a link to NetworkManager's copy in /run; that copy is given the build
# machine's name servers so that apt-get can reach the mirrors.
mount -t tmpfs -o mode=0755 tmpfs "$mnt/run"
mkdir -p "$mnt/run/NetworkManager"
if [ -s /run/systemd/resolve/resolv.conf ]; then
  cp /run/systemd/resolve/resolv.conf "$mnt/run/NetworkManager/resolv.conf"
else
  cp -L /etc/resolv.conf "$mnt/run/NetworkManager/resolv.conf"
fi
# The image's own /etc/resolv.conf is left alone: install-card.sh keeps it as
# resolv.conf.link705-orig, and the build machine's name servers must not end
# up in it. Nothing inside the image looks a name up before that link exists.
# The machine's identity must stay as shipped (empty), so that every card
# makes its own at its first boot.
cp -a "$mnt/etc/machine-id" "$work/machine-id.stock" 2>/dev/null || :
# No service is started by a package installed inside the image.
printf '#!/bin/sh\nexit 101\n' > "$mnt/usr/sbin/policy-rc.d"
chmod 755 "$mnt/usr/sbin/policy-rc.d"

say "installing Link705 $card_version ($commit) with scripts/install-card.sh --no-live"
stage=/var/tmp/link705-install
rm -rf "$mnt$stage"
# Staged on the host first, by the one script every way onto a card uses; the
# host copy is what the update file is packed from.
rm -rf "$work/stage"
stage_version=''
[ -z "$build_label" ] || stage_version=$card_version
"$src/scripts/stage-card.sh" "$src" "$work/stage" "$src/bin/linux-arm64" $stage_version
mkdir -p "$mnt$stage"
cp -a "$work/stage/." "$mnt$stage/"
chroot "$mnt" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  HOME=/root LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive \
  bash "$stage/scripts/install-card.sh" --no-live

say "the Digirig Zero hat: codec driver for the image's kernels, and its overlay"
# image/digirig-zero-driver.sh: built here, once, for every kernel of the
# image; the build tools are removed again.
install -m 755 "$here/digirig-zero-driver.sh" "$mnt$stage/scripts/digirig-zero-driver.sh"
chroot "$mnt" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  HOME=/root LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive \
  bash "$stage/scripts/digirig-zero-driver.sh" "$stage/deploy/digirig-zero"

say "the base OS the update file is made for"
# What the Digirig driver (built for these kernels) and the packages depend on:
# the release of Raspberry Pi OS and its kernels. The update file's MANIFEST
# carries the same two lines (scripts/make-update-file.sh).
kernels=$(ls "$mnt/lib/modules" | LC_ALL=C sort | tr '\n' ' ')
printf 'raspios=%s\nkernels=%s\n' "$release" "${kernels% }" > "$mnt/usr/local/share/link705/base-os"
chmod 644 "$mnt/usr/local/share/link705/base-os"
cp "$mnt/usr/local/share/link705/base-os" "$work/base-os"
cat "$work/base-os"

say "first boot"
# install-card.sh made fstab read-only and switched cloud-init off. On the
# image both wait for the first boot (link705-firstboot.sh): the stock first
# boot rewrites fstab (new partition ids) and needs cloud-init for Imager's
# settings.
if [ -e "$mnt/etc/fstab.link705-orig" ]; then
  mv -f "$mnt/etc/fstab.link705-orig" "$mnt/etc/fstab"
  echo "fstab: back to the stock one; read-only from the second boot"
fi
rm -f "$mnt/etc/cloud/cloud-init.disabled"
install -m 755 "$here/link705-firstboot.sh" "$mnt/usr/local/lib/link705/firstboot"
install -m 644 "$here/link705-firstboot.service" "$mnt/etc/systemd/system/link705-firstboot.service"
chroot "$mnt" systemctl enable link705-firstboot.service
: > "$mnt/etc/link705/firstboot-pending"
install -d -m 755 "$mnt/etc/systemd/system/link705-net.service.d"
install -m 644 "$here/link705-net-wifi.conf" "$mnt/etc/systemd/system/link705-net.service.d/link705-image.conf"

say "login: user pi, no password, SSH off"
# The image's login is pi, with no password and SSH off (README, "Logging
# in"): "Generate" on the card's SSH page makes a password, once, and
# switches SSH on (deploy/helpers/ssh-login.sh). Raspberry Pi OS's cloud-init
# makes pi its default user with the password locked, and it stays locked;
# the first boot (link705-firstboot.sh) tells the pages that this login is
# theirs, or, for a login set in Imager, switches SSH on for it. Here the
# rest of what Raspberry Pi's userconf does for a chosen user: a shell, no
# first-boot dialog asking for a user, no "rename the user" banner on SSH.
chroot "$mnt" usermod -s /bin/bash pi
rm -f "$mnt/etc/ssh/sshd_config.d/rename_user.conf"
chroot "$mnt" systemctl disable userconfig.service
chroot "$mnt" systemctl enable getty@tty1.service
# SSH off, whatever the stock image has. ssh.socket is not in every image.
chroot "$mnt" systemctl disable ssh.service
chroot "$mnt" systemctl disable ssh.socket 2>/dev/null || true

say "Wi-Fi country $wifi_country, host name $host_name"
cmdline="$mnt/boot/firmware/cmdline.txt"
if grep -q 'cfg80211.ieee80211_regdom=' "$cmdline"; then
  sed -i "s/cfg80211\.ieee80211_regdom=[A-Z]*/cfg80211.ieee80211_regdom=$wifi_country/" "$cmdline"
else
  sed -i "1s/\$/ cfg80211.ieee80211_regdom=$wifi_country/" "$cmdline"
fi
# The blocked state Raspberry Pi OS restores until a country is set.
for f in "$mnt"/var/lib/systemd/rfkill/*:wlan; do
  [ -e "$f" ] && echo 0 > "$f"
done
echo "$host_name" > "$mnt/etc/hostname"
if grep -q '^127\.0\.1\.1' "$mnt/etc/hosts"; then
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$host_name/" "$mnt/etc/hosts"
else
  printf '127.0.1.1\t%s\n' "$host_name" >> "$mnt/etc/hosts"
fi

say "tidying up"
printf '%s\n' "link705=$card_version" "commit=$commit" "raspios=$release" \
  "wifi_country=$wifi_country" "built=$(date -u +%Y-%m-%dT%H:%MZ)" > "$mnt/usr/local/share/link705/image-info"
chmod 644 "$mnt/usr/local/share/link705/image-info"
rm -rf "$mnt$stage" "$mnt/usr/sbin/policy-rc.d"
chroot "$mnt" apt-get clean
rm -rf "$mnt"/var/lib/apt/lists/* "$mnt"/var/cache/debconf/*-old
[ ! -e "$work/machine-id.stock" ] || cp -a "$work/machine-id.stock" "$mnt/etc/machine-id"
find "$mnt/root" -maxdepth 1 -name .bash_history -delete
umount -R "$mnt"
e2fsck -f -y "$root_loop" || [ $? -le 1 ] || die "e2fsck failed on the finished system partition"
losetup -d "$root_loop"; root_loop=''
losetup -d "$boot_loop"; boot_loop=''

say "packing"
xz -T0 -6 -c "$img" > "$out/$name.img.xz.part"
mv -f "$out/$name.img.xz.part" "$out/$name.img.xz"
rm -f "$img"
say "the update file"
"$src/scripts/make-update-file.sh" --stage "$work/stage" --base-os "$work/base-os" \
  --commit "$commit" --out "$out" --name "$name"
(cd "$out" && sha256sum "$name.img.xz" "$name-update.tar.gz" > SHA256SUMS)
cat "$out/SHA256SUMS"
echo "built $out/$name.img.xz and $out/$name-update.tar.gz"
