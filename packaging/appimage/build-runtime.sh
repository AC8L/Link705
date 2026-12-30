#!/usr/bin/env bash
# packaging/appimage/build-runtime.sh TARGET OUT
#
# Builds the AppImage runtime for TARGET (linux-arm64 or linux-amd64): the
# program that is the first part of the file, and mounts or unpacks the rest.
#
#   OUT/runtime-<TARGET>            the program, static, mode 755
#   OUT/runtime-<TARGET>.versions   Alpine's packages: those with a part in the
#                                   program, an empty line, and all that apk
#                                   added to the image for the build
#
# It is AppImage/type2-runtime with runtime.patch, libfuse with the runtime's
# own patch, and squashfuse, all from sources.conf (fetch-source.sh). They are
# built as the runtime's own scripts do it, in the ALPINE image of images.conf
# for the target's platform. The container gets the archives and the patch
# read-only. It downloads Alpine's packages only, which are not pinned.
#
# runtime.patch keeps the files until no process uses them: the radio is
# returned to receive with programs from there, also after AppRun was killed.
# Mounted, the process that serves them ends on no SIGINT, SIGTERM or SIGHUP,
# which a shutdown sends to everything at once. For --appimage-extract-and-run
# each run unpacks to a folder of its own; a tree that could not be unpacked
# whole is deleted, and AppRun does not start.
#
# OUT/.runtime-<TARGET>.stamp holds the SHA-256 of the target, the image, the
# three lines of sources.conf, the patch, targets.sh and this script together.
# With the stamp it would get now, and a right program there, nothing runs.
# Else the three files are removed first, so a build that fails leaves none.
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
die() { echo "build-runtime: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -eq 2 ] && [ -n "$2" ] || die "usage: build-runtime.sh TARGET OUT" 2
. "$common/targets.sh"
use_target "$1"
[ -n "$elf" ] || die "there is no AppImage for $target" 2
image=$(bash "$root/scripts/pinned-image.sh" ALPINE "$here/images.conf") || die "images.conf has no ALPINE" 2
lines=
for name in appimage-runtime libfuse squashfuse; do
  line=$(grep "^$name " "$here/sources.conf") || die "sources.conf has no $name" 2
  lines="$lines$line
"
done
# The runtime says this commit when it is asked for its version.
commit_re='^appimage-runtime [^ ]+ [^ ]+/([0-9a-f]{40})\.tar\.gz '
[[ "$lines" =~ $commit_re ]] || die "the appimage-runtime of sources.conf is no archive of a commit" 2
commit=${BASH_REMATCH[1]}

mkdir -p "$2"
out=$(cd "$2" && pwd)
runtime=$out/runtime-$target versions=$out/runtime-$target.versions stamp_file=$out/.runtime-$target.stamp

# number OFFSET SIZE FILE: prints that little-endian number of the file. Exit 1
# if the file does not reach so far.
number() {
  local bytes byte n=0 i=0
  bytes=$(od -An -v -tu1 -j "$1" -N "$2" "$3" 2>/dev/null) || return 1
  for byte in $bytes; do n=$((n + (byte << (8 * i)))) i=$((i + 1)); done
  [ "$i" -eq "$2" ] && echo "$n"
}

# is_runtime FILE: a 64-bit ELF program for the target with the AppImage's
# bytes AI 02 at offset 8, something to load, no interpreter and no library it
# needs. It reads the headers itself, since a Mac has no readelf. A static
# program that can be loaded anywhere has a list for the dynamic linker too,
# only no library in it.
is_runtime() {
  local at size count type loads=0 list length tag
  [ "$(od -An -tx1 -N6 "$1" 2>/dev/null | tr -d ' \n')" = 7f454c460201 ] || return 1
  [ "$(od -An -tx1 -j8 -N3 "$1" | tr -d ' \n')" = 414902 ] && is_right "$1" || return 1
  at=$(number 32 8 "$1") && size=$(number 54 2 "$1") && count=$(number 56 2 "$1") || return 1
  [ "$size" -eq 56 ] || return 1
  while [ "$count" -gt 0 ]; do
    type=$(number "$at" 4 "$1") || return 1
    case "$type" in
      1) loads=$((loads + 1)) ;;
      3) return 1 ;;
      2)
        list=$(number $((at + 8)) 8 "$1") && length=$(number $((at + 32)) 8 "$1") || return 1
        while [ "$length" -gt 0 ]; do
          tag=$(number "$list" 8 "$1") || return 1
          case "$tag" in 0) break ;; 1) return 1 ;; esac
          list=$((list + 16)) length=$((length - 16))
        done ;;
    esac
    at=$((at + size)) count=$((count - 1))
  done
  [ "$loads" -gt 0 ]
}

stamp=$({ echo "$target $image"; printf '%s' "$lines"
  cat "$here/runtime.patch" "$common/targets.sh" "$here/build-runtime.sh"; } | sha256 | cut -d' ' -f1) ||
  die "the patch or a script cannot be read"
if [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$stamp" ] && [ -x "$runtime" ] &&
  is_runtime "$runtime" && [ -s "$versions" ]; then
  echo "build-runtime: $runtime is up to date"
  finished=yes
  exit 0
fi
rm -f "$runtime" "$versions" "$stamp_file"

command -v docker >/dev/null || die "Docker is needed to build the runtime: https://docs.docker.com/get-docker/"
work=$(mktemp -d) && [ -d "$work" ] && work=$(cd "$work" && pwd -P) || die "there is no folder to work in"
mkdir "$work/out"
runtime_source=$(bash "$common/fetch-source.sh" appimage-runtime appimage) &&
  libfuse_source=$(bash "$common/fetch-source.sh" libfuse appimage) &&
  squashfuse_source=$(bash "$common/fetch-source.sh" squashfuse appimage) || die "a source is missing"

# What the container runs. The packages are those of the runtime's Dockerfile.
# The build folder is always /b, so that no path in the program differs from
# one build to the next. The bytes AI 02 come last: strip would not keep them.
inside='
set -eu
apk info -v | sort > /before
apk add --no-cache --quiet \
  bash alpine-sdk util-linux strace file autoconf automake libtool xz \
  eudev-dev gettext-dev linux-headers meson \
  zstd-dev zstd-static zlib-dev zlib-static clang musl-dev mimalloc-dev
for p in musl zlib-static zstd-static mimalloc2-dev clang19 gcc; do apk info -e -v "$p"; done > /out/versions
echo >> /out/versions
apk info -v | sort | grep -v -x -F -f /before >> /out/versions

mkdir /b /b/runtime /b/libfuse /b/squashfuse
tar -xf /src/runtime.tar.gz -C /b/runtime --strip-components=1
tar -xf /src/libfuse.tar.xz -C /b/libfuse --strip-components=1
tar -xf /src/squashfuse.tar.gz -C /b/squashfuse --strip-components=1

cd /b/libfuse
patch -p1 -F0 < /b/runtime/patches/libfuse/mount.c.diff
meson setup --prefix=/usr -Dutils=false -Dexamples=false --default-library static build
ninja -C build install

cd /b/squashfuse
export CFLAGS="-ffunction-sections -fdata-sections -Os"
./autogen.sh
./configure LDFLAGS=-static > /b/configure.log || { cat /b/configure.log; exit 1; }
grep "^Compression support .*: ZLIB ZSTD *$" /b/configure.log
make -j"$(nproc)"
make install
install -m 644 ./*.h /usr/local/include/squashfuse
unset CFLAGS

cd /b/runtime
patch -p1 -F0 < /src/runtime.patch
printf "%s-link705\n" "$COMMIT" > src/runtime/version
cd src/runtime
make runtime
file runtime
strip --strip-debug --strip-unneeded runtime
printf "AI\002" | dd of=runtime bs=1 count=3 seek=8 conv=notrunc
cp runtime /out/runtime
chown "$HOST_UID:$HOST_GID" /out/runtime /out/versions
'
echo "build-runtime: building the runtime for $target in a $image container"
docker run --rm --platform "$platform" \
  -v "$runtime_source":/src/runtime.tar.gz:ro -v "$libfuse_source":/src/libfuse.tar.xz:ro \
  -v "$squashfuse_source":/src/squashfuse.tar.gz:ro -v "$here/runtime.patch":/src/runtime.patch:ro \
  -v "$work/out":/out -e COMMIT="$commit" -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  "$image" sh -c "$inside" > "$work/log" 2>&1 ||
  { tail -n 40 "$work/log" >&2; die "the runtime did not build"; }

[ -f "$work/out/runtime" ] && is_runtime "$work/out/runtime" ||
  die "the container left no static runtime for $arch"
[ -s "$work/out/versions" ] || die "the container did not say what it linked"
install -m 0755 "$work/out/runtime" "$runtime"
install -m 0644 "$work/out/versions" "$versions"
echo "build-runtime: linked in from Alpine:"
sed '/^$/,$d' "$versions"
sync # before the stamp: with it there, the program is taken as whole
echo "$stamp" > "$stamp_file"
echo "build-runtime: $runtime built"
finished=yes
