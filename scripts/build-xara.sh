#!/usr/bin/env bash
# scripts/build-xara.sh [--target TARGET] [--native | --check] [OUT]
#
# Builds XARA (the HF modem the card's Varanny starts) for the card, from the
# source archives kept in third_party/xara (see third_party/xara/README.md), and puts
# the program at OUT/xara (OUT default bin/linux-arm64; bin/ is not committed).
# The patches in third_party/xara/patches (xara-1.3.0-*.patch) are applied to
# the unpacked source in name order before the build: patch -p1, run where
# xara/ was unpacked.
#
# Without --native it builds in a Debian 13 arm64 container (Docker, as
# image/docker-build.sh does): the container gets third_party/xara and this script's
# directory read-only and OUT, runs this script again with --native, and the
# built file is handed to the caller (HOST_UID:HOST_GID). With --native it
# builds on this machine, which must be Debian 13 on arm64 (refused with exit 1
# on any other machine type) with build-essential, patch,
# pkg-config, rustc (1.85 or later), cargo, libasound2-dev and xz-utils; that
# is what the container runs. image/docker-build.sh runs this script (without
# --native) on the host before its own container, and copies the program into
# the image's build.
#
# Both archives and every patch are checked against third_party/xara/SHA256SUMS
# first: a patch that is there and not listed, or listed and not there, is
# refused as an altered one is. The container's image is DEBIAN of
# deploy/build-images.conf, by its digest (pinned-image.sh); BUILD_IMAGES names
# another file for it. <OUT>.xara.stamp holds the SHA-256 of SHA256SUMS,
# build-images.conf and this script together: an ELF program for aarch64 with
# the stamp it would get now is up to date and nothing runs; else the stamp is
# removed before the build. A program that is not an ELF file for aarch64 is
# never put in OUT (exit 1). XARA_SOURCES names
# another directory for third_party/xara (the tests).
# BUILD_JOBS is how many jobs cargo runs (default: cargo's own choice);
# install.sh sets it on a Pi with little memory.
#
# --target builds for the install packages instead of the card: linux-arm64 or
# linux-amd64 in the UBUNTU image of build-images.conf, for that platform, or
# darwin-arm64 on this machine, which must be a Mac with an arm64 processor and
# Apple's command line tools. OUT is then bin/packages/<TARGET>/bin if not
# given. Rust is the archive of packaging/common/sources.conf (fetch-source.sh)
# and not the system's. The Mac's XARA has CoreAudio in place of ALSA, runs on
# macOS 13 or later, and is built with Apple's compiler and nothing of the
# caller's environment (mac_env in packaging/common/targets.sh, which has the
# targets); a build whose commands or log name /usr/local or a folder of
# Homebrew or MacPorts fails. The program must be for that machine and need only
# the system's libraries. The stamp covers the target, its image, its Rust,
# SHA256SUMS, targets.sh and this script.
# --native with a Linux target is for inside that container: on a newer system
# the program may need a newer glibc, and the stamp would be the same.
# The program holds the paths of its sources, so a target is built under one
# name each time: a Linux target in the folder /b, which must not be there yet
# (XARA_BUILD names another, for the tests). On a Mac an ordinary user cannot
# make a folder in /, so there the compiler writes /b for the temporary folder,
# and a program that names that folder all the same is a failure.
#
# --check builds and removes nothing: exit 0 if OUT is up to date, else 3.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused input, 3 not up to date
# (--check).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "build-xara: $1" >&2; exit "${2:-1}"; }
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
[ "$#" -le 1 ] || die "usage: build-xara.sh [--target TARGET] [--native | --check] [OUT]" 2
if [ -n "$target" ]; then out=bin/packages/$target/bin; else out=bin/linux-arm64; fi
out=${1:-$here/../$out}
vendor=${XARA_SOURCES:-$here/../third_party/xara}
source_archive=xara-1.3.0.tar.gz
vendor_archive=xara-1.3.0-vendor.tar.xz
images=${BUILD_IMAGES:-$here/../deploy/build-images.conf}
[ -z "$image" ] || image=$(bash "$here/pinned-image.sh" "$image" "$images") || exit 2
images=$(cd "$(dirname "$images")" && pwd)/$(basename "$images")

[[ "${BUILD_JOBS:-1}" =~ ^[1-9][0-9]*$ ]] || die "BUILD_JOBS is not a number from 1 up: $BUILD_JOBS" 2
[ -d "$vendor" ] || die "$vendor is not a directory"
# The patches: those there (in name order, as they are applied) and those
# SHA256SUMS lists.
patches=()
for p in "$vendor"/patches/xara-1.3.0-*.patch; do
  [ -f "$p" ] && patches+=("patches/${p##*/}")
done
while IFS= read -r p; do
  [ -f "$vendor/$p" ] || die "$vendor/$p is missing"
done < <(sed -n 's/^[0-9a-f]\{64\}  \(patches\/.*\)$/\1/p' "$vendor/SHA256SUMS" 2>/dev/null)
for a in "$source_archive" "$vendor_archive" ${patches[@]+"${patches[@]}"}; do
  [ -f "$vendor/$a" ] || die "$vendor/$a is missing"
  (cd "$vendor" && grep " $a\$" SHA256SUMS | sha256 -c - >/dev/null 2>&1) \
    || die "$a does not match third_party/xara/SHA256SUMS"
done
mkdir -p "$out"
out=$(cd "$out" && pwd)
stamp_file=$out.xara.stamp

if [ -z "$target" ]; then
  stamp=$(cat "$vendor/SHA256SUMS" "$images" "$here/build-xara.sh" | sha256 | cut -d' ' -f1)
else
  rust=$(grep "^rust-$target " "$common/sources.conf") || die "$common/sources.conf has no rust-$target" 2
  stamp=$({ echo "$target $image $rust"
    cat "$vendor/SHA256SUMS" "$here/build-xara.sh" "$common/targets.sh"; } | sha256 | cut -d' ' -f1)
fi
if [ -x "$out/xara" ] && is_right "$out/xara" && [ "$(cat "$stamp_file" 2>/dev/null)" = "$stamp" ]; then
  echo "build-xara: $out/xara is up to date"
  finished=yes
  exit 0
fi
[ "$check" = 0 ] || exit 3
rm -f "$stamp_file"
[ -z "$target" ] || rm -f "$out/xara"

if [ "$native" = 0 ] && [ -n "$platform" ]; then
  command -v docker >/dev/null || die "Docker is needed to build XARA: https://docs.docker.com/get-docker/"
  echo "build-xara: building XARA in a $image container"
  # What the container is given and runs, for the card and for a target.
  more=()
  inside='
      set -euo pipefail
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential patch pkg-config rustc cargo libasound2-dev xz-utils ca-certificates >/dev/null
      bash /scripts/build-xara.sh --native /out
      chown "$HOST_UID:$HOST_GID" /out/xara'
  if [ -n "$target" ]; then
    archive=$(bash "$common/fetch-source.sh" "rust-$target") || die "there is no Rust for $target"
    more=(-v "$common":/packaging/common:ro -v "$archive:/downloads/${archive##*/}:ro"
      -e PACKAGE_DOWNLOADS=/downloads)
    inside='
      set -euo pipefail
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential patch pkg-config libasound2-dev xz-utils >/dev/null
      bash /scripts/build-xara.sh --target '"$target"' --native /out
      chown "$HOST_UID:$HOST_GID" /out/xara'
  fi
  docker run --rm --platform "$platform" \
    -v "$vendor":/sources:ro -v "$here":/scripts:ro -v "$images":/build-images.conf:ro -v "$out":/out \
    -e XARA_SOURCES=/sources -e BUILD_IMAGES=/build-images.conf -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
    -e BUILD_JOBS ${more[@]+"${more[@]}"} \
    "$image" bash -c "$inside"
  [ -x "$out/xara" ] || die "the container did not leave $out/xara"
  is_right "$out/xara" || { rm -f "$out/xara"; die "the container built a program that is not for $arch"; }
  sync # before the stamp, as below
  echo "$stamp" > "$stamp_file"
  echo "build-xara: $out/xara built"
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

if [ -n "$target" ] && [ -n "$platform" ]; then
  # Not -p: what is there already is not this build's, and is not removed.
  folder=${XARA_BUILD:-/b}
  mkdir "$folder" || die "$folder is not a new folder: XARA is built there, in a new container"
  work=$folder
else
  work=$(mktemp -d)
fi
clean=()
features=alsa,registered
if [ -n "$target" ]; then
  archive=$(bash "$common/fetch-source.sh" "rust-$target") || die "there is no Rust for $target"
  mkdir "$work/archive"
  tar -xf "$archive" -C "$work/archive"
  bash "$work/archive"/*/install.sh --prefix="$work/rust" --components="rustc,cargo,rust-std-$triple" \
    --disable-ldconfig > "$work/rust.log" 2>&1 || { tail -n 30 "$work/rust.log" >&2; die "Rust could not be unpacked"; }
  rm -rf "$work/archive"
  export PATH="$work/rust/bin:$PATH"
  if [ -z "$platform" ]; then
    features=registered
    mac_env "$work/rust/bin"
    # The compiler sees the folder by its path without links.
    real=$(cd "$work" && pwd -P) || die "$work cannot be read"
    clean+=(CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER="$mac_cc"
      CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$real=/b")
  fi
fi
tar -xzf "$vendor/$source_archive" -C "$work"
tar -xJf "$vendor/$vendor_archive" -C "$work"
for p in ${patches[@]+"${patches[@]}"}; do
  (cd "$work" && patch -p1 -s -i "$vendor/$p") || die "$p does not apply"
done
build=(cargo build --release --locked --offline -p xara --no-default-features --features "$features"
  ${BUILD_JOBS:+-j "$BUILD_JOBS"})
cd "$work/xara"
if [ -n "$platform" ]; then
  "${build[@]}"
else
  # -v: the log has every command.
  "${clean[@]}" "${build[@]}" -v > "$work/cargo.log" 2>&1 ||
    { tail -n 30 "$work/cargo.log" >&2; die "XARA did not build"; }
  mac_check "$work/cargo.log"
fi
strip "$work/xara/target/release/xara"
is_right "$work/xara/target/release/xara" || die "the build made a program that is not for $arch"
if [ -z "$platform" ]; then
  rc=0
  LC_ALL=C grep -qaF -e "$real" -e "$work" "$work/xara/target/release/xara" || rc=$?
  [ "$rc" -ne 0 ] || die "the program names the folder it was built in"
  [ "$rc" -eq 1 ] || die "the program cannot be looked through (grep: exit $rc)"
fi
[ -z "$target" ] || only_system_libs "$work/xara/target/release/xara" libasound.so.2 libgcc_s.so.1
install -m 0755 "$work/xara/target/release/xara" "$out/xara"
# On the disk before the stamp says so: a power cut must not leave a stamp
# beside a program that is not whole.
sync
echo "$stamp" > "$stamp_file"
echo "build-xara: $out/xara built"
finished=yes
