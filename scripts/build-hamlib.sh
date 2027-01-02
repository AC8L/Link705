#!/usr/bin/env bash
# scripts/build-hamlib.sh [--target TARGET | --stream] [--native | --check] [OUT]
#
# Builds the card's Hamlib: rigctl and rigctld with the library linked into
# each, from the one commit deploy/hamlib.source names (REPO= and COMMIT=,
# AC8L/Hamlib, which has the TX-500MP; no Hamlib release has it yet). OUT
# (default bin/hamlib-arm64; bin/ is not committed) gets rigctl, rigctld,
# models.txt (rigctl -l as one "<number><TAB><Maker Model>" line a model,
# sorted by number) and Hamlib's COPYING and COPYING.LIB. The steps are those
# of link705/build-bundle.sh in AC8L/TCIBridge.
#
# Without --native it builds in a Debian 13 arm64 container (Docker, as
# build-xara.sh does): the container gets this script's directory and the
# source file read-only and OUT, runs this script again with --native, and the
# built files are handed to the caller (HOST_UID:HOST_GID). With --native it
# builds on this machine, which must be Debian 13 on arm64 (refused with exit 1
# on any other machine type) with build-essential, git, ca-certificates,
# autoconf, automake, libtool and pkg-config. Either way the network is needed
# for the source.
#
# The container's image is DEBIAN of deploy/build-images.conf, by its digest
# (pinned-image.sh); BUILD_IMAGES names another file for it.
#
# OUT/.stamp holds the SHA-256 of hamlib.source, build-images.conf and this
# script together: with the stamp it would get now, and all its files there
# (the two programs ELF files for aarch64), nothing runs; else all of them are
# removed before the build, so a failed one leaves none. A program that is not
# an ELF file for aarch64 is never put in OUT, and a Hamlib that does not list
# model 2060, Lab599 TX-500MP, is refused. HAMLIB_SOURCE names
# another file for deploy/hamlib.source (the tests).
# BUILD_JOBS is how many jobs make runs (default: one a processor); install.sh
# sets it on a Pi with little memory.
#
# --target builds for the install packages instead of the card: linux-arm64 or
# linux-amd64 in the UBUNTU image of build-images.conf, for that platform, or
# darwin-arm64 on this machine, which must be a Mac with an arm64 processor and
# Apple's command line tools. OUT is then bin/packages/<TARGET>/hamlib if not
# given, and gets one file more: hamlib-<COMMIT>.tar, Hamlib's source as it was
# built (git archive, made before bootstrap), to be published beside the
# packages. Without that file OUT is not up to date, and one of another commit
# is removed. The programs must be for that machine and need only the system's
# libraries. The stamp covers the target, its image, hamlib.source,
# packaging/common/targets.sh, which has the targets, and this script.
# --native with a Linux target is for inside that container: on a newer system
# the program may need a newer glibc, and the stamp would be the same.
#
# For darwin-arm64 packaging/common/build-autotools.sh first builds what
# bootstrap needs, into bin/packages/darwin-arm64-autotools; its lines of
# sources.conf and that script are in the stamp too. Hamlib is then built with
# those tools and Apple's own, nothing of the caller's environment, and no
# folder for pkg-config (mac_env in targets.sh). A build whose commands, headers
# or logs name /usr/local or a folder of Homebrew or MacPorts fails. The
# programs run on macOS 13 or later.
#
# --stream, as the first word, builds the card's second Hamlib instead, the one
# of Hamlib Streaming (Experimental), from the commit deploy/hamlib-stream.source
# names (HAMLIB_STREAM_SOURCE names another file). It needs libasound2-dev too,
# for the sound card stream source, and libavahi-client-dev, for rigctld's
# --announce (DNS-SD), and is built without libsamplerate, which the card does
# not have. It is built without the K4 network backend and without INDI, which
# configure would take in wherever the building machine has OpenSSL or INDI's
# libraries: the build must not depend on that. Avahi's client library is linked
# into rigctld, so that a card needs no new package. OUT is then
# bin/hamlib-stream-arm64 if not given, and gets only rigctld, COPYING,
# COPYING.LIB and two files about the Avahi that was linked in: AVAHI-COPYRIGHT,
# a copy of /usr/share/doc/libavahi-client-dev/copyright of the machine that
# built (AVAHI_COPYRIGHT names another file, for the tests), and AVAHI-VERSION,
# one line, the version of the package libavahi-client-dev there. A build where
# either cannot be made is refused. A rigctld without the configuration tokens
# stream_sndcard_capture and stream_sndcard_playback (a build that found no
# ALSA), without --guard, without --announce, or without model 2060 is
# refused; so is one that needs libavahi-client.so.3, or any library but
# libavahi-common.so.3, libdbus-1.so.3, libasound.so.2, libm.so.6, libc.so.6
# and the loader, or that names no libc.so.6 (readelf was not understood). A
# commit of zeros stands for one that is not chosen yet, and is refused. Not
# together with --target.
#
# --check builds and removes nothing: exit 0 if OUT is up to date, else 3.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused input, 3 not up to date
# (--check).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "build-hamlib: $1" >&2; exit "${2:-1}"; }
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? can be 0 in the trap,
# and the script would end with that. Any other exit code stays as it is.
finished=no work=
clean_up() {
  local rc=$?
  [ -z "$work" ] || rm -rf "$work"
  [ "$finished" = yes ] || [ "$rc" -ne 0 ] || exit 1
}
trap clean_up EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# The ELF header's machine field (bytes 18-19) is b7 00 for aarch64.
is_aarch64_elf() { [ "$(od -An -tx1 -j18 -N2 "$1" 2>/dev/null | tr -d ' \n')" = b700 ]; }

# The card. --target reads packaging/common/targets.sh, which sets these
# for the target.
target='' arch=aarch64 platform=linux/arm64 image=DEBIAN
is_right() { is_aarch64_elf "$1"; }
common=$here/../packaging/common
usage="usage: build-hamlib.sh [--target TARGET | --stream] [--native | --check] [OUT]"
stream=0
if [ "${1-}" = --stream ]; then
  stream=1
  shift
  for a in "$@"; do [ "$a" != --target ] || die "--stream is for the card only, not with --target" 2; done
fi
for a in "$@"; do [ "$a" != --stream ] || die "--stream is the first word, and not with --target; $usage" 2; done
if [ "${1-}" = --target ]; then
  [ -f "$common/targets.sh" ] || die "$common/targets.sh is missing" 2
  common=$(cd "$common" && pwd)
  . "$common/targets.sh"
  use_target "${2-}"
  shift 2
fi

native=0 check=0
case "${1-}" in
  --native) native=1; shift ;;
  --check) check=1; shift ;;
esac
[ "$#" -le 1 ] || die "$usage" 2
# The variable that names the source file, for the container too.
source_var=HAMLIB_SOURCE
if [ -n "$target" ]; then out=bin/packages/$target/hamlib; else out=bin/hamlib-arm64; fi
source_file=${HAMLIB_SOURCE:-$here/../deploy/hamlib.source}
programs=(rigctl rigctld)
images=${BUILD_IMAGES:-$here/../deploy/build-images.conf}
files=(rigctl rigctld models.txt COPYING COPYING.LIB)
if [ "$stream" = 1 ]; then
  source_var=HAMLIB_STREAM_SOURCE
  out=bin/hamlib-stream-arm64
  source_file=${HAMLIB_STREAM_SOURCE:-$here/../deploy/hamlib-stream.source}
  programs=(rigctld)
  files=(rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION)
fi
out=${1:-$here/../$out}

[[ "${BUILD_JOBS:-1}" =~ ^[1-9][0-9]*$ ]] || die "BUILD_JOBS is not a number from 1 up: $BUILD_JOBS" 2
[ -f "$source_file" ] || die "$source_file is missing" 2
repo=$(sed -n 's/^REPO=//p' "$source_file")
commit=$(sed -n 's/^COMMIT=//p' "$source_file")
[[ "$repo" =~ ^https://[^[:space:]]+$ ]] || die "$source_file has no REPO=https://... line" 2
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "$source_file has no COMMIT= line of 40 hexadecimal digits" 2
[ "$stream" = 0 ] || [[ ! "$commit" =~ ^0+$ ]] ||
  die "the streaming Hamlib is not pinned yet: $source_file has a COMMIT of zeros" 2
source_file=$(cd "$(dirname "$source_file")" && pwd)/$(basename "$source_file")
[ -z "$image" ] || image=$(bash "$here/pinned-image.sh" "$image" "$images") || exit 2
source_tar=hamlib-$commit.tar
[ -z "$target" ] || files+=("$source_tar")
images=$(cd "$(dirname "$images")" && pwd)/$(basename "$images")
mkdir -p "$out"
out=$(cd "$out" && pwd)

if [ "$stream" = 1 ]; then
  stamp=$({ echo stream; cat "$source_file" "$images" "$here/build-hamlib.sh"; } | sha256 | cut -d' ' -f1)
elif [ -z "$target" ]; then
  stamp=$(cat "$source_file" "$images" "$here/build-hamlib.sh" | sha256 | cut -d' ' -f1)
else
  stamp=$({ echo "$target $image"; cat "$source_file" "$here/build-hamlib.sh" "$common/targets.sh"
    if [ -z "$platform" ]; then
      cat "$common/build-autotools.sh"
      grep -E '^(m4|pkgconf|autoconf|automake|libtool) ' "$common/sources.conf"
    fi; } | sha256 | cut -d' ' -f1)
fi
# all_right <dir>: each program there is one for the machine it is built for.
all_right() {
  local p
  for p in "${programs[@]}"; do is_right "$1/$p" || return 1; done
}
if [ "$(cat "$out/.stamp" 2>/dev/null)" = "$stamp" ]; then
  whole=yes
  for f in "${files[@]}"; do [ -s "$out/$f" ] || whole=no; done
  all_right "$out" || whole=no
  if [ "$whole" = yes ]; then
    echo "build-hamlib: $out is up to date"
    finished=yes
    exit 0
  fi
fi
[ "$check" = 0 ] || exit 3
# A build that fails leaves nothing of the one before.
clear_out() {
  (cd "$out" && rm -f "${files[@]}" .stamp)
  [ -z "$target" ] || rm -f "$out"/hamlib-*.tar
}
clear_out

if [ "$native" = 0 ] && [ -n "$platform" ]; then
  command -v docker >/dev/null || die "Docker is needed to build Hamlib: https://docs.docker.com/get-docker/"
  echo "build-hamlib: building Hamlib $commit in a $image container"
  # What the container is given and runs, for the card and for a target.
  more=()
  inside='
      set -euo pipefail
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential git ca-certificates autoconf automake libtool pkg-config >/dev/null
      bash /scripts/build-hamlib.sh --native /out
      cd /out && chown "$HOST_UID:$HOST_GID" rigctl rigctld models.txt COPYING COPYING.LIB .stamp'
  if [ -n "$target" ]; then
    more=(-v "$common":/packaging/common:ro)
    inside='
      set -euo pipefail
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential git ca-certificates autoconf automake libtool pkg-config >/dev/null
      bash /scripts/build-hamlib.sh --target '"$target"' --native /out
      cd /out && chown "$HOST_UID:$HOST_GID" rigctl rigctld models.txt COPYING COPYING.LIB .stamp hamlib-*.tar'
  fi
  if [ "$stream" = 1 ]; then
    inside='
      set -euo pipefail
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential git ca-certificates autoconf automake libtool pkg-config libasound2-dev libavahi-client-dev >/dev/null
      bash /scripts/build-hamlib.sh --stream --native /out
      cd /out && chown "$HOST_UID:$HOST_GID" rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION .stamp'
  fi
  docker run --rm --platform "$platform" \
    -v "$here":/scripts:ro -v "$source_file":/hamlib.source:ro -v "$images":/build-images.conf:ro -v "$out":/out \
    -e "$source_var=/hamlib.source" -e BUILD_IMAGES=/build-images.conf -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
    -e BUILD_JOBS ${more[@]+"${more[@]}"} \
    "$image" bash -c "$inside"
  for f in "${files[@]}"; do
    [ -s "$out/$f" ] || { { [ -z "$target" ] && [ "$stream" = 0 ]; } || clear_out; die "the container did not leave $out/$f"; }
  done
  if ! all_right "$out"; then
    clear_out
    die "the container built programs that are not for $arch"
  fi
  sync # before the stamp, as below
  echo "$stamp" > "$out/.stamp"
  echo "build-hamlib: $out built"
  finished=yes
  exit 0
fi

machine=$(uname -m)
if [ -n "$target" ]; then
  right_machine
else
  case "$machine" in
    aarch64|arm64) ;;
    *) die "--native builds only on an arm64 machine, and this one is $machine" ;;
  esac
fi
clean=()
if [ -z "$platform" ]; then
  bash "$common/build-autotools.sh" || die "Hamlib's build tools did not build"
  tools=$(cd "$here/../bin/packages/darwin-arm64-autotools/bin" && pwd)
fi

work=$(mktemp -d)
if [ -z "$platform" ]; then
  mac_env "$tools"
  # autoreconf looks for libtoolize if it is not told the name.
  clean+=(LIBTOOLIZE=glibtoolize)
  jobs=${BUILD_JOBS:-$(sysctl -n hw.ncpu)}
else
  jobs=${BUILD_JOBS:-$(nproc)}
fi
git init -q "$work/hamlib"
git -C "$work/hamlib" fetch -q --depth 1 "$repo" "$commit"
git -C "$work/hamlib" checkout -q --detach FETCH_HEAD
[ "$(git -C "$work/hamlib" rev-parse HEAD)" = "$commit" ] || die "Hamlib is not at $commit"
# step <name> <command...>: its output is shown only if it fails.
step() {
  local name=$1; shift
  ${clean[@]+"${clean[@]}"} "$@" >"$work/$name.log" 2>&1 || { tail -n 30 "$work/$name.log" >&2; die "Hamlib did not build ($name)"; }
}
cd "$work/hamlib"
# The source as it is built. Nobody's git settings may change the file.
[ -z "$target" ] || GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git -c tar.umask=0002 \
  archive --format=tar --prefix="hamlib-$commit/" -o "$work/$source_tar" "$commit"
step bootstrap ./bootstrap
options=(--enable-static --disable-shared --without-cxx-binding --without-libusb --without-readline)
# Avahi's client library goes into rigctld, so that a card needs no package for
# --announce: what it needs then comes with avahi-daemon.
# The K4 network backend (OpenSSL, libopus) and INDI are taken from whatever the
# building machine has: off, so that a Pi builds what the container builds.
[ "$stream" = 0 ] || options+=(--without-samplerate --without-k4-network --without-indi
  'AVAHI_CLIENT_LIBS=-l:libavahi-client.a -lavahi-common -ldbus-1')
step configure ./configure --prefix="$work/inst" "${options[@]}"
step make make -j"$jobs"
step install make install
[ -n "$platform" ] || mac_check "$work"/{bootstrap,configure,make,install}.log config.log
cd "$work"
strip "$work/inst/bin/rigctl" "$work/inst/bin/rigctld"
for p in "${programs[@]}"; do
  is_right "$work/inst/bin/$p" || die "the build made a $p that is not for $arch"
  [ -z "$target" ] || only_system_libs "$work/inst/bin/$p"
done
"$work/inst/bin/${programs[0]}" -l > "$work/list" || die "${programs[0]} -l failed"
# The columns start where the header's titles do.
awk '
  function trim(s) { sub(/^ +/, "", s); sub(/ +$/, "", s); return s }
  /Rig #.*Mfg.*Model.*Version/ { m = index($0, "Mfg"); d = index($0, "Model"); v = index($0, "Version"); next }
  m {
    n = trim(substr($0, 1, m - 1))
    if (n ~ /^[0-9]+$/) printf "%d\t%s %s\n", n, trim(substr($0, m, d - m)), trim(substr($0, d, v - d))
  }' "$work/list" | sort -n > "$work/models.txt"
grep -q "^2060$(printf '\t')Lab599 TX-500MP\$" "$work/models.txt" ||
  die "the Hamlib built here does not list model 2060, Lab599 TX-500MP"

if [ "$stream" = 1 ]; then
  "$work/inst/bin/rigctld" -L -m 1 > "$work/tokens" || die "rigctld -L failed"
  for t in stream_sndcard_capture stream_sndcard_playback; do
    grep -q -w -e "$t" "$work/tokens" ||
      die "the rigctld built here has no $t: it was built without ALSA (libasound2-dev), or its commit has no sound card stream source"
  done
  "$work/inst/bin/rigctld" --help > "$work/help" || die "rigctld --help failed"
  grep -q -w -e '--guard' "$work/help" || die "the rigctld built here has no --guard"
  # configure only warns when its test of Avahi fails, and builds without it.
  grep -q -w -e '--announce' "$work/help" ||
    die "the rigctld built here was built without DNS-SD: libavahi-client-dev is missing, or its link test failed"
  LC_ALL=C readelf -d "$work/inst/bin/rigctld" > "$work/dynamic" || die "readelf -d rigctld failed"
  needed=$(sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' "$work/dynamic")
  for l in $needed; do
    case "$l" in
      libavahi-client.so.3) die "the rigctld built here needs $l: Avahi's client library was not linked in" ;;
      libavahi-common.so.3|libdbus-1.so.3|libasound.so.2|libm.so.6|libc.so.6|ld-linux-aarch64.so.1) ;;
      *) die "the rigctld built here needs $l, which a card does not have" ;;
    esac
  done
  grep -q -x -F libc.so.6 <<<"$needed" ||
    die "the rigctld built here names no libc.so.6 among the libraries it needs: what readelf says of it was not understood"
  # What was linked in: Debian's package is not pinned, so its version and its
  # copyright notice go with the program.
  avahi_copyright=${AVAHI_COPYRIGHT:-/usr/share/doc/libavahi-client-dev/copyright}
  avahi_version=$(dpkg-query -W -f='${Version}\n' libavahi-client-dev) || avahi_version=''
  [[ "$avahi_version" =~ ^[0-9][0-9A-Za-z.+:~-]*$ ]] ||
    die "the version of libavahi-client-dev, which is linked in, could not be read"
  [ -s "$avahi_copyright" ] || die "Avahi's copyright notice, $avahi_copyright, is missing"
fi

for p in "${programs[@]}"; do install -m 0755 "$work/inst/bin/$p" "$out/"; done
[ "$stream" = 1 ] || install -m 0644 "$work/models.txt" "$out/"
install -m 0644 "$work/hamlib/COPYING" "$work/hamlib/COPYING.LIB" "$out/"
if [ "$stream" = 1 ]; then
  install -m 0644 "$avahi_copyright" "$out/AVAHI-COPYRIGHT"
  printf '%s\n' "$avahi_version" > "$out/AVAHI-VERSION"
fi
[ -z "$target" ] || install -m 0644 "$work/$source_tar" "$out/"
# On the disk before the stamp says so: a power cut must not leave a stamp
# beside a program that is not whole.
sync
echo "$stamp" > "$out/.stamp"
echo "build-hamlib: $out built"
finished=yes
