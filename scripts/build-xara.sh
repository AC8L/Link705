#!/usr/bin/env bash
# scripts/build-xara.sh [--native] [OUT]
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
# refused as an altered one is. <OUT>.xara.stamp
# holds the SHA-256 of SHA256SUMS and this script together: a program with the
# stamp it would get now is up to date and nothing runs. A program that is not
# an ELF file for aarch64 is never put in OUT (exit 1). XARA_SOURCES names
# another directory for third_party/xara (the tests).
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused input.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "build-xara: $1" >&2; exit "${2:-1}"; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# The ELF header's machine field (bytes 18-19) is b7 00 for aarch64.
is_aarch64_elf() { [ "$(od -An -tx1 -j18 -N2 "$1" 2>/dev/null | tr -d ' \n')" = b700 ]; }

native=0
if [ "${1-}" = --native ]; then native=1; shift; fi
[ "$#" -le 1 ] || die "usage: build-xara.sh [--native] [OUT]" 2
out=${1:-$here/../bin/linux-arm64}
vendor=${XARA_SOURCES:-$here/../third_party/xara}
source_archive=xara-1.3.0.tar.gz
vendor_archive=xara-1.3.0-vendor.tar.xz
image=debian:trixie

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

stamp=$(cat "$vendor/SHA256SUMS" "$here/build-xara.sh" | sha256 | cut -d' ' -f1)
if [ -x "$out/xara" ] && [ "$(cat "$stamp_file" 2>/dev/null)" = "$stamp" ]; then
  echo "build-xara: $out/xara is up to date"
  exit 0
fi

if [ "$native" = 0 ]; then
  command -v docker >/dev/null || die "Docker is needed to build XARA: https://docs.docker.com/get-docker/"
  echo "build-xara: building XARA in a $image container"
  docker run --rm --platform linux/arm64 \
    -v "$vendor":/sources:ro -v "$here":/scripts:ro -v "$out":/out \
    -e XARA_SOURCES=/sources -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
    "$image" bash -c '
      set -euo pipefail
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential patch pkg-config rustc cargo libasound2-dev xz-utils ca-certificates >/dev/null
      bash /scripts/build-xara.sh --native /out
      chown "$HOST_UID:$HOST_GID" /out/xara'
  [ -x "$out/xara" ] || die "the container did not leave $out/xara"
  is_aarch64_elf "$out/xara" || { rm -f "$out/xara"; die "the container built a program that is not for aarch64"; }
  echo "$stamp" > "$stamp_file"
  echo "build-xara: $out/xara built"
  exit 0
fi

machine=$(uname -m)
case "$machine" in
  aarch64|arm64) ;;
  *) die "--native builds only on an arm64 machine, and this one is $machine" ;;
esac

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
tar -xzf "$vendor/$source_archive" -C "$work"
tar -xJf "$vendor/$vendor_archive" -C "$work"
for p in ${patches[@]+"${patches[@]}"}; do
  (cd "$work" && patch -p1 -s -i "$vendor/$p") || die "$p does not apply"
done
(cd "$work/xara" && cargo build --release --locked --offline -p xara --no-default-features --features alsa,registered)
strip "$work/xara/target/release/xara"
is_aarch64_elf "$work/xara/target/release/xara" || die "the build made a program that is not for aarch64"
install -m 0755 "$work/xara/target/release/xara" "$out/xara"
echo "$stamp" > "$stamp_file"
echo "build-xara: $out/xara built"
