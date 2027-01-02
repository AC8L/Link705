#!/usr/bin/env bash
# scripts/build-tcibridge.sh [--native | --check] [OUT]
#
# Builds TCIBridge (Chris Olson AC9KH's TCI server, from AC8L's fork) for the
# card from the one commit deploy/tcibridge.source names (REPO=, COMMIT=, and
# VERSION=, the version that commit's CMakeLists.txt has), and puts the program
# at OUT/tci-bridge (OUT default bin/linux-arm64; bin/ is not committed). The
# build is CMake's Release build, stripped; it needs a C++17 compiler, CMake
# and threads, and no other library.
#
# Without --native it builds in a Debian arm64 container (Docker): the
# container gets this script's directory and the two pin files read-only and
# OUT, installs the compiler, CMake and git, runs this script again with
# --native, and the built file is handed to the caller (HOST_UID:HOST_GID).
# With --native it builds on this machine, which must be arm64 (refused with
# exit 1 on any other machine type) with g++, make, cmake, binutils, git and
# ca-certificates. Either way the network is needed for the source.
#
# The container's image is DEBIAN of deploy/build-images.conf, by its digest
# (pinned-image.sh); BUILD_IMAGES names another file for it.
#
# <OUT>.tcibridge.stamp (beside OUT, as XARA's: everything in OUT goes to the
# card) holds the SHA-256 of tcibridge.source, this script and
# build-images.conf together: with the stamp it would get now, and an ELF
# program for aarch64 there, nothing runs; else both are removed before the
# build, so a failed one leaves none. --check builds and removes nothing:
# exit 0 if OUT is up to date, else 3.
# A source that calls itself another version than VERSION is not built. A
# program that is not an ELF file for aarch64, needs a library beyond libc's
# and the C++ compiler's own, names no libc.so.6 among those it needs (readelf
# was not understood), or does not say it is VERSION is never put in OUT, and
# a container that fails leaves none there. TCIBRIDGE_SOURCE names another file
# for deploy/tcibridge.source (the tests). BUILD_JOBS is how many jobs the
# build runs (default: one for each processor); a Pi with little memory needs
# fewer.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused input, 3 not up to date
# (--check).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "build-tcibridge: $1" >&2; exit "${2:-1}"; }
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

mode=docker
case "${1-}" in
  --native) mode=native; shift ;;
  --check) mode=check; shift ;;
esac
[ "$#" -le 1 ] || die "usage: build-tcibridge.sh [--native | --check] [OUT]" 2
root=$(cd "$here/.." && pwd)
out=${1:-$root/bin/linux-arm64}
source_file=${TCIBRIDGE_SOURCE:-$root/deploy/tcibridge.source}
images=${BUILD_IMAGES:-$root/deploy/build-images.conf}

[[ "${BUILD_JOBS:-1}" =~ ^[1-9][0-9]*$ ]] || die "BUILD_JOBS is not a number from 1 up: $BUILD_JOBS" 2
[ -f "$source_file" ] || die "$source_file is missing" 2
repo=$(sed -n 's/^REPO=//p' "$source_file")
commit=$(sed -n 's/^COMMIT=//p' "$source_file")
version=$(sed -n 's/^VERSION=//p' "$source_file")
[[ "$repo" =~ ^https://[^[:space:]]+$ ]] || die "$source_file has no REPO=https://... line" 2
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "$source_file has no COMMIT= line of 40 hexadecimal digits" 2
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || die "$source_file has no VERSION= line such as 1.0.6" 2
source_file=$(cd "$(dirname "$source_file")" && pwd)/$(basename "$source_file")
image=$(bash "$here/pinned-image.sh" DEBIAN "$images") || exit 2
images=$(cd "$(dirname "$images")" && pwd)/$(basename "$images")
mkdir -p "$out"
out=$(cd "$out" && pwd)
stamp_file=$out.tcibridge.stamp

stamp=$(cat "$source_file" "$here/build-tcibridge.sh" "$images" | sha256 | cut -d' ' -f1)
if [ -x "$out/tci-bridge" ] && is_aarch64_elf "$out/tci-bridge" && [ "$(cat "$stamp_file" 2>/dev/null)" = "$stamp" ]; then
  echo "build-tcibridge: $out/tci-bridge is up to date"
  finished=yes
  exit 0
fi
[ "$mode" != check ] || exit 3
# A build that fails leaves nothing of the one before.
rm -f "$out/tci-bridge" "$stamp_file"

if [ "$mode" = docker ]; then
  command -v docker >/dev/null || die "Docker is needed to build TCIBridge: https://docs.docker.com/get-docker/"
  echo "build-tcibridge: building TCIBridge $version in a $image container"
  docker run --rm --platform linux/arm64 \
    -v "$here":/scripts:ro -v "$source_file":/tcibridge.source:ro -v "$images":/build-images.conf:ro -v "$out":/out \
    -e TCIBRIDGE_SOURCE=/tcibridge.source -e BUILD_IMAGES=/build-images.conf \
    -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" -e BUILD_JOBS \
    "$image" bash -c '
      set -euo pipefail
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential cmake git ca-certificates >/dev/null
      bash /scripts/build-tcibridge.sh --native /out
      chown "$HOST_UID:$HOST_GID" /out/tci-bridge' || { rm -f "$out/tci-bridge"; die "the build in the container failed"; }
  [ -x "$out/tci-bridge" ] || die "the container did not leave $out/tci-bridge"
  is_aarch64_elf "$out/tci-bridge" || { rm -f "$out/tci-bridge"; die "the container built a program that is not for aarch64"; }
  sync # before the stamp, as below
  echo "$stamp" > "$stamp_file"
  echo "build-tcibridge: $out/tci-bridge built"
  finished=yes
  exit 0
fi

machine=$(uname -m)
case "$machine" in
  aarch64|arm64) ;;
  *) die "--native builds only on an arm64 machine, and this one is $machine" ;;
esac
work=$(mktemp -d)
git init -q "$work/tcibridge"
git -C "$work/tcibridge" fetch -q --depth 1 "$repo" "$commit" || die "could not fetch $commit from $repo"
git -C "$work/tcibridge" checkout -q --detach FETCH_HEAD
[ "$(git -C "$work/tcibridge" rev-parse HEAD)" = "$commit" ] || die "TCIBridge is not at $commit"
cd "$work/tcibridge"
have=$(sed -n 's/^project(tci-bridge VERSION \([0-9.]*\).*/\1/p' CMakeLists.txt)
[ "$have" = "$version" ] || die "the source at $commit calls itself version '$have', and $source_file says $version"
# step <name> <command...>: its output is shown only if it fails.
step() {
  local name=$1; shift
  "$@" >"$work/$name.log" 2>&1 || { tail -n 30 "$work/$name.log" >&2; die "TCIBridge did not build ($name)"; }
}
step configure cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
step build cmake --build build "-j${BUILD_JOBS:-$(nproc)}"
step strip strip build/tci-bridge
is_aarch64_elf build/tci-bridge || die "the build made a program that is not for aarch64"
# Only what is on every card: libc and the C++ compiler's own.
readelf -d build/tci-bridge > "$work/dynamic" || die "readelf cannot read the program built here"
libc=no
while IFS= read -r lib; do
  case "$lib" in
    libc.so.6) libc=yes ;;
    libstdc++.so.6|libgcc_s.so.1|libm.so.6|ld-linux-aarch64.so.1) ;;
    *) die "the program built here needs $lib, which is not on every card" ;;
  esac
done < <(sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' "$work/dynamic")
[ "$libc" = yes ] || die "the program built here names no libc.so.6 among the libraries it needs: what readelf says of it was not understood"
said=$(build/tci-bridge --version 2>&1) || die "tci-bridge --version failed: $said"
[ "$said" = "$version" ] || die "tci-bridge --version says '$said', not '$version'"

install -m 0755 build/tci-bridge "$out/tci-bridge"
# On the disk before the stamp says so: a power cut must not leave a stamp
# beside a program that is not whole.
sync
echo "$stamp" > "$stamp_file"
echo "build-tcibridge: $out/tci-bridge built"
finished=yes
