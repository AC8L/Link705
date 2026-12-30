#!/usr/bin/env bash
# packaging/appimage/build-mksquashfs.sh OUT
#
# Builds what build.sh packs and looks with, for the machine that packs,
# whatever the AppImage is for. Nothing of it is in the AppImage.
#
#   OUT/mksquashfs             of squashfs-tools (sources.conf), zstd only
#   OUT/readelf, OUT/libctf-nobfd.so.0
#                              Ubuntu's own, taken from the image it was built
#                              in: build.sh looks over the programs in the same
#                              image without a network, and has no readelf there
#
# It is built in the UBUNTU image of deploy/build-images.conf, whose libzstd it
# uses when it runs there. The container downloads Ubuntu's packages, which are
# not pinned.
#
# OUT/.mksquashfs.stamp holds the SHA-256 of the platform, the image, the line
# of sources.conf, targets.sh and this script together. With the stamp it would
# get now, and the three files there, nothing runs. Else the stamp is removed
# first and then the files, so a build that fails leaves none.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused: wrong use, a machine
# that is no arm64 or x86-64, or a pin that is missing.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
common=$root/packaging/common
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? can be 0 in the trap.
finished=no code=1 work=
die() { echo "build-mksquashfs: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -eq 1 ] && [ -n "$1" ] || die "usage: build-mksquashfs.sh OUT" 2
. "$common/targets.sh"
case "$(uname -m)" in
  arm64|aarch64) use_target linux-arm64 ;;
  x86_64) use_target linux-amd64 ;;
  *) die "there is no mksquashfs for this machine, which is $(uname -m)" 2 ;;
esac
image=$(bash "$root/scripts/pinned-image.sh" UBUNTU) || die "deploy/build-images.conf has no UBUNTU" 2
line=$(grep '^squashfs-tools ' "$here/sources.conf") || die "sources.conf has no squashfs-tools" 2

mkdir -p "$1"
out=$(cd "$1" && pwd)
stamp_file=$out/.mksquashfs.stamp
files=(mksquashfs readelf libctf-nobfd.so.0)
# whole FOLDER: the three files are there, for this machine.
whole() {
  local f
  for f in "${files[@]}"; do is_right "$1/$f" || return 1; done
}
stamp=$({ echo "$platform $image"; echo "$line"; cat "$common/targets.sh" "$here/build-mksquashfs.sh"; } |
  sha256 | cut -d' ' -f1) || die "a script cannot be read"
if [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$stamp" ] && [ -x "$out/mksquashfs" ] && whole "$out"; then
  echo "build-mksquashfs: $out/mksquashfs is up to date"
  finished=yes
  exit 0
fi
rm -f "$stamp_file"
for f in "${files[@]}"; do rm -f "${out:?}/${f:?}"; done

command -v docker >/dev/null || die "Docker is needed to build mksquashfs: https://docs.docker.com/get-docker/"
work=$(mktemp -d) && [ -d "$work" ] && work=$(cd "$work" && pwd -P) || die "there is no folder to work in"
mkdir "$work/out"
archive=$(bash "$common/fetch-source.sh" squashfs-tools appimage) || die "the source is missing"

inside='
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential libzstd-dev zlib1g-dev
mkdir /b
tar -xf /src/squashfs-tools.tar.gz -C /b --strip-components=1
cd /b/squashfs-tools
make -j"$(nproc)" mksquashfs CONFIG=1 GZIP_SUPPORT=0 XZ_SUPPORT=0 LZO_SUPPORT=0 LZ4_SUPPORT=0 LZMA_XZ_SUPPORT=0 \
  ZSTD_SUPPORT=1 COMP_DEFAULT=zstd USE_PREBUILT_MANPAGES=y
cp mksquashfs /usr/bin/readelf /out/
cp -L "$(ldd /usr/bin/readelf | sed -n "s/.*libctf-nobfd\.so\.0 => \([^ ]*\) .*/\1/p")" /out/libctf-nobfd.so.0
chown "$HOST_UID:$HOST_GID" /out/*
'
echo "build-mksquashfs: building mksquashfs in a $image container"
docker run --rm --platform="$platform" \
  --volume="$archive":/src/squashfs-tools.tar.gz:ro --volume="$work/out":/out \
  --env=HOST_UID="$(id -u)" --env=HOST_GID="$(id -g)" \
  "$image" bash -c "$inside" > "$work/log" 2>&1 ||
  { tail -n 40 "$work/log" >&2; die "mksquashfs did not build"; }
whole "$work/out" || die "the container left no mksquashfs for $arch"
for f in "${files[@]}"; do install -m 0755 "$work/out/$f" "$out/$f"; done
sync # before the stamp: with it there, the files are taken as whole
echo "$stamp" > "$stamp_file"
echo "build-mksquashfs: $out/mksquashfs built"
finished=yes
