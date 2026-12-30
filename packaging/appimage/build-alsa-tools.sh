#!/usr/bin/env bash
# packaging/appimage/build-alsa-tools.sh TARGET PROGRAMS
#
# Builds the sound programs the station calls for TARGET (linux-arm64 or
# linux-amd64), so that the AppImage does not need the system's alsa-utils:
#
#   PROGRAMS/tools/{aplay,amixer,alsactl}   mode 755
#   PROGRAMS/tools/arecord                  a link to aplay, which is both
#
# They are alsa-utils of sources.conf (fetch-source.sh), built in the UBUNTU
# image of deploy/build-images.conf for the target's platform. The container
# gets the archive and elf-check.sh read-only. It downloads Ubuntu's packages
# only, which are not pinned. ALSA's library is the system's, never bundled.
#
# PROGRAMS/.tools.stamp holds the SHA-256 of the target, the image, the line of
# sources.conf, elf-check.sh, targets.sh and this script together. With the
# stamp it would get now, and the four names right, nothing runs. Else tools
# and the stamp are removed first, so a build that fails leaves none.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused: wrong use, an unknown
# target or a pin that is missing.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
common=$root/packaging/common
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? can be 0 in the trap.
finished=no code=1 work=
die() { echo "build-alsa-tools: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -eq 2 ] && [ -n "$2" ] || die "usage: build-alsa-tools.sh TARGET PROGRAMS" 2
. "$common/targets.sh"
use_target "$1"
[ -n "$elf" ] || die "there is no AppImage for $target" 2
image=$(bash "$root/scripts/pinned-image.sh" UBUNTU) || die "deploy/build-images.conf has no UBUNTU" 2
line=$(grep '^alsa-utils ' "$here/sources.conf") || die "sources.conf has no alsa-utils" 2

mkdir -p "$2"
programs=$(cd "$2" && pwd)
tools=$programs/tools stamp_file=$programs/.tools.stamp
built=(aplay amixer alsactl)

# whole: tools holds the four names and nothing else, each as it should be.
whole() {
  local n
  [ "$(ls -A "$tools" 2>/dev/null | sort | tr '\n' ' ')" = "alsactl amixer aplay arecord " ] || return 1
  [ -L "$tools/arecord" ] && [ "$(readlink "$tools/arecord")" = aplay ] || return 1
  for n in "${built[@]}"; do
    [ ! -L "$tools/$n" ] && [ -x "$tools/$n" ] && is_right "$tools/$n" || return 1
  done
}

stamp=$({ echo "$target $image"; echo "$line"
  cat "$here/elf-check.sh" "$common/targets.sh" "$here/build-alsa-tools.sh"; } | sha256 | cut -d' ' -f1) ||
  die "a script cannot be read"
if [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$stamp" ] && whole; then
  echo "build-alsa-tools: $tools is up to date"
  finished=yes
  exit 0
fi
rm -rf "${tools:?}" "$stamp_file"

command -v docker >/dev/null || die "Docker is needed to build the sound programs: https://docs.docker.com/get-docker/"
work=$(mktemp -d) && [ -d "$work" ] && work=$(cd "$work" && pwd -P) || die "there is no folder to work in"
mkdir "$work/out"
archive=$(bash "$common/fetch-source.sh" alsa-utils appimage) || die "the source is missing"

# What the container runs. Only the folders of the three programs are made:
# others need a newer ALSA library than Ubuntu 22.04 has, and for them configure
# asks for 1.2.13. --disable-alsatest leaves that question out: what one of the
# three needed and the library did not have would end the compile or the link.
# The build folder is always /b, so that no path in a program differs from one
# build to the next.
inside='
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential bzip2 libasound2-dev pkg-config
mkdir /b
tar -xf /src/alsa-utils.tar.bz2 -C /b --strip-components=1
cd /b
./configure --disable-alsatest --disable-alsamixer --disable-alsaconf --disable-bat --disable-nls --disable-xmlto \
  --disable-rst2man --disable-alsaloop --with-systemdsystemunitdir=no --with-udev-rules-dir=/tmp/u
for d in include aplay amixer alsactl; do
  [ "$d" != include ] || [ -f include/Makefile ] || continue
  make -C "$d" -j"$(nproc)"
done
for p in aplay amixer alsactl; do
  strip "$p/$p"
  bash /src/elf-check.sh "$p/$p" 2.35 libasound.so.2 libm.so.6 libc.so.6 "$LOADER"
  cp "$p/$p" "/out/$p"
  chown "$HOST_UID:$HOST_GID" "/out/$p"
done
'
echo "build-alsa-tools: building the sound programs for $target in a $image container"
docker run --rm --platform="$platform" \
  --volume="$archive":/src/alsa-utils.tar.bz2:ro --volume="$here/elf-check.sh":/src/elf-check.sh:ro \
  --volume="$work/out":/out --env=LOADER="$loader" --env=HOST_UID="$(id -u)" --env=HOST_GID="$(id -g)" \
  "$image" bash -c "$inside" > "$work/log" 2>&1 ||
  { tail -n 40 "$work/log" >&2; die "the sound programs did not build"; }

for p in "${built[@]}"; do
  is_right "$work/out/$p" || die "the container left no $p for $arch"
done
mkdir "$tools"
for p in "${built[@]}"; do install -m 0755 "$work/out/$p" "$tools/$p"; done
ln -s aplay "$tools/arecord"
sync # before the stamp: with it there, the programs are taken as whole
echo "$stamp" > "$stamp_file"
echo "build-alsa-tools: $tools built"
finished=yes
