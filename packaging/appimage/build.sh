#!/usr/bin/env bash
# packaging/appimage/build.sh TARGET PROGRAMS OUT
#
# Builds the AppImage for TARGET (linux-arm64 or linux-amd64) from PROGRAMS, the
# folder build-programs.sh made:
#
#   OUT/link705-<VERSION>-linux-<aarch64 or x86_64>.AppImage, mode 755
#
# It first makes what is missing or out of date: PROGRAMS/{python,pylib,tools},
# and in bin/packages/appimage-tools the runtime and mksquashfs. Then
# appdir.sh makes the folder that is packed, in a folder of its own below
# PROGRAMS that is removed at the end. Every program and library in it is looked
# at before it is packed: it is for the target, and needs no library but those
# named below and no glibc above 2.35 (elf-check.sh).
#
# The file is the runtime and then a squashfs image. The same input gives the
# same bytes: the image holds no time, no owner and no order of this machine.
# Nothing for updates and no signature is put in. A file over 40 MB is a
# failure: something slipped in.
#
# The two containers here are the UBUNTU image of deploy/build-images.conf for
# the machine that packs, as an ordinary user and without a network. A file of
# the same name in OUT is removed first, so a run that fails leaves none.
#
# Exit codes: 0 done, 1 failed, 2 refused: wrong use, an unknown target or one
# without an AppImage, no PROGRAMS.
set -euo pipefail
unset CDPATH
umask 022
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
common=$root/packaging/common
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 work='' part=''
die() { echo "build: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  [ -z "$part" ] || rm -f "$part"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT

[ "$#" -eq 3 ] && [ -n "$2" ] && [ -n "$3" ] || die "usage: build.sh TARGET PROGRAMS OUT" 2
. "$common/targets.sh"
use_target "$1"
[ -n "$elf" ] || die "there is no AppImage for $target" 2
[ -d "$2" ] && programs=$(cd "$2" && pwd) || die "there is no folder $2: build-programs.sh makes it" 2
version=$(cat "$root/VERSION") && [[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z.+~-]*$ ]] || die "VERSION is no version"
image=$(bash "$root/scripts/pinned-image.sh" UBUNTU) || die "deploy/build-images.conf has no UBUNTU"
mkdir -p "$3"
out=$(cd "$3" && pwd)
file=$out/link705-$version-linux-${triple%%-*}.AppImage
rm -f "$file"

tools=$root/bin/packages/appimage-tools
bash "$common/build-python.sh" "$target" "$programs" || die "there is no Python for $target"
bash "$here/build-alsa-tools.sh" "$target" "$programs" || die "there are no sound programs for $target"
bash "$here/build-runtime.sh" "$target" "$tools" || die "there is no runtime for $target"
bash "$here/build-mksquashfs.sh" "$tools" || die "there is no mksquashfs"
bash "$here/linked-versions.sh" "$tools/runtime-$target.versions" || die "the licence texts are not those of the runtime"

work=$(mktemp -d "$programs/.appimage.XXXXXX") && [ -d "$work" ] || die "there is no folder to work in"
appdir=$work/AppDir
bash "$here/appdir.sh" "$target" "$programs" "$appdir" || die "the AppDir was not made"

# The platform is that of the machine that packs, not the target's.
case "$(uname -m)" in
  arm64|aarch64) packs_on=linux/arm64 ;;
  *) packs_on=linux/amd64 ;;
esac
# What the container runs over the AppDir. grep finds the files that have the
# bytes anywhere, and the first four tell which are programs.
inside='
set -euo pipefail
die() { echo "$1" >&2; exit 1; }
. /src/targets.sh
use_target "$TARGET"
LC_ALL=C grep -rlaF "$(printf "\177ELF")" /appdir > /tmp/may-be
n=0
while IFS= read -r f; do
  [ "$(od -An -tx1 -N4 "$f" | tr -d " \n")" = 7f454c46 ] || continue
  is_right "$f" || die "$f is not for $arch"
  bash /src/elf-check.sh "$f" 2.35 libc.so.6 libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libresolv.so.2 \
    libgcc_s.so.1 libasound.so.2 "$loader" || die "$f does not run on every system"
  n=$((n + 1))
done < /tmp/may-be
[ "$n" -gt 0 ] || die "there is no program in the AppDir"
echo "$n programs and libraries looked at"
'
docker run --rm --platform="$packs_on" --network=none --user="$(id -u):$(id -g)" \
  --volume="$appdir":/appdir:ro --volume="$tools":/t:ro \
  --volume="$here/elf-check.sh":/src/elf-check.sh:ro --volume="$common/targets.sh":/src/targets.sh:ro \
  --env=TARGET="$target" --env=LD_LIBRARY_PATH=/t \
  --env=PATH=/usr/bin:/bin:/t "$image" bash -c "$inside" || die "a program in the AppDir is not as it must be"

mkdir "$work/out"
docker run --rm --platform="$packs_on" --network=none --user="$(id -u):$(id -g)" \
  --volume="$appdir":/appdir:ro --volume="$tools":/t:ro --volume="$work/out":/out "$image" \
  env -u SOURCE_DATE_EPOCH /t/mksquashfs /appdir /out/image -noappend -comp zstd -Xcompression-level 19 \
  -b 1M -all-root -no-xattrs -repro-time 0 -quiet -no-progress || die "the AppDir was not packed"
[ -s "$work/out/image" ] || die "mksquashfs left no image"

part=$(mktemp "$out/.link705.XXXXXX") || die "nothing can be written to $out"
cat "$tools/runtime-$target" "$work/out/image" > "$part" || die "the file could not be written"
size=$(wc -c < "$part" | tr -d ' ')
[ "$size" -le 40000000 ] || die "the file has $size bytes, and more than 40 MB cannot be right"
chmod 755 "$part"
mv "$part" "$file"
part=''
echo "build: $file built, $size bytes"
finished=yes
