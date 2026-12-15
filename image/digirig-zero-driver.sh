#!/usr/bin/env bash
# image/digirig-zero-driver.sh <deploy/digirig-zero folder>: the Digirig Zero
# hat's codec driver and overlay, put into the image. Run by build-image.sh
# as root inside the image (chroot), after install-card.sh, with network.
#
# Raspberry Pi's kernels leave out the ES8328/ES8388 driver the hat's codec
# needs. For every Raspberry Pi kernel in /lib/modules (rpi-v8 for the Pi
# Zero 2 W, 3 and 4; rpi-2712 for the Pi 5) this:
#   - installs the headers of that exact kernel, and what building needs,
#     where the image does not have them already;
#   - fetches es8328.c, es8328.h and es8328-i2c.c of raspberrypi/linux at
#     the commit of sources.conf, refused unless each SHA-256 matches;
#   - applies Digirig's es8388-shared-lrck.patch, refused unless the result
#     matches its SHA-256 too;
#   - builds snd-soc-es8328 and snd-soc-es8328-i2c, checks that each was
#     built for that kernel (vermagic), and installs them into
#     /lib/modules/<kernel>/updates/digirig-zero/, then depmod.
# Then it compiles the hat's overlay into
# /boot/firmware/overlays/digirig-zero.dtbo: a hat with a programmed EEPROM
# names it, and the firmware loads it. config.txt is not touched.
#
# Every package it installed is removed again at the end (the card is
# read-only and never upgrades its kernel, so it never builds a module
# itself). Any failure ends it with exit 1, and the image is not built.
set -euo pipefail
export LC_ALL=C

die() { echo "digirig-zero-driver: $1" >&2; exit 1; }
say() { echo "digirig-zero-driver: $1"; }

[ $# -eq 1 ] || die "usage: digirig-zero-driver.sh <deploy/digirig-zero folder>"
src=$(cd "$1" && pwd)
for f in sources.conf Makefile es8388-shared-lrck.patch digirig-zero-overlay.dts; do
  [ -f "$src/$f" ] || die "$src/$f is missing"
done
# sources.conf is ours and holds only KEY=value lines; read as text, never sourced.
conf() { sed -n "s/^$1=\([0-9a-f]*\)\$/\1/p" "$src/sources.conf" | tail -n 1; }
commit=$(conf ES8328_COMMIT)
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "sources.conf: ES8328_COMMIT is not a full commit id"

boot=/boot/firmware
[ -d "$boot/overlays" ] || die "$boot/overlays is missing"

kernels=()
for d in /lib/modules/*; do
  k=${d##*/}
  case "$k" in *+rpt-rpi-*) kernels+=("$k") ;; esac
done
[ "${#kernels[@]}" -gt 0 ] || die "no Raspberry Pi kernel in /lib/modules"
say "kernels: ${kernels[*]}"

# The packages added here, removed again at the end.
before=$(dpkg-query -W -f '${Package}\n' | sort)
needed=(build-essential device-tree-compiler curl patch)
for k in "${kernels[@]}"; do needed+=("linux-headers-$k"); done
# Only what is missing: the stock image of 2026-10-06 already has all of it,
# and naming an installed package would upgrade it.
missing=()
for p in "${needed[@]}"; do
  [ "$(dpkg-query -W -f '${db:Status-Status}' "$p" 2>/dev/null)" = installed ] || missing+=("$p")
done
if [ "${#missing[@]}" -gt 0 ]; then
  apt-get update -q || die "apt-get update failed"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${missing[@]}" ||
    die "could not install ${missing[*]}"
fi
after=$(dpkg-query -W -f '${Package}\n' | sort)
added=$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after"))

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/src"

base="https://raw.githubusercontent.com/raspberrypi/linux/$commit/sound/soc/codecs"
for f in es8328.c es8328.h es8328-i2c.c; do
  want=$(conf "ES8328_SHA256_$(printf '%s' "$f" | tr '.-' '__')")
  [[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "sources.conf: no SHA-256 for $f"
  curl -fsSL --retry 3 -o "$work/src/$f" "$base/$f" || die "could not fetch $f of raspberrypi/linux $commit"
  echo "$want  $work/src/$f" | sha256sum -c --status || die "$f of raspberrypi/linux $commit does not match its SHA-256; refused"
done
(cd "$work/src" && patch -p0 -s < "$src/es8388-shared-lrck.patch") || die "Digirig's patch does not apply"
want=$(conf ES8328_SHA256_es8328_c_patched)
echo "$want  $work/src/es8328.c" | sha256sum -c --status || die "es8328.c after the patch does not match its SHA-256; refused"
cp "$src/Makefile" "$work/src/Makefile"
say "sources: raspberrypi/linux ${commit:0:12}, with Digirig's ES8388 patch"

for k in "${kernels[@]}"; do
  [ -d "/lib/modules/$k/build" ] || die "no headers for $k (/lib/modules/$k/build)"
  make -s -C "$work/src" KVER="$k" clean >/dev/null
  make -s -C "$work/src" KVER="$k" -j"$(nproc)" >"$work/make.log" 2>&1 ||
    { tail -n 30 "$work/make.log" >&2; die "the driver did not build for $k"; }
  dest="/lib/modules/$k/updates/digirig-zero"
  install -d -m 755 "$dest"
  for m in snd-soc-es8328 snd-soc-es8328-i2c; do
    magic=$(modinfo -F vermagic "$work/src/$m.ko") || die "$m.ko for $k cannot be read"
    [ "${magic%% *}" = "$k" ] || die "$m.ko was built for ${magic%% *}, not $k"
    install -m 644 "$work/src/$m.ko" "$dest/$m.ko"
  done
  depmod -a "$k"
  modinfo -k "$k" -F filename snd-soc-es8328-i2c | grep -q "^$dest/" ||
    die "modprobe would not find the driver for $k"
  say "built and installed for $k"
done

dtc -@ -q -I dts -O dtb -o "$boot/overlays/digirig-zero.dtbo" "$src/digirig-zero-overlay.dts" ||
  die "the overlay did not compile"
chmod 644 "$boot/overlays/digirig-zero.dtbo"
say "overlay: $boot/overlays/digirig-zero.dtbo"

if [ -n "$added" ]; then
  # shellcheck disable=SC2086 # one package name a line
  DEBIAN_FRONTEND=noninteractive apt-get purge -y -q $added >/dev/null ||
    die "could not remove the build packages again"
  say "removed again: $(printf '%s' "$added" | wc -l | tr -d ' ') build package(s)"
fi
