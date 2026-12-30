#!/usr/bin/env bash
# scripts/build-varanny.sh [--target TARGET] [--native | --check] [OUT]
#
# Builds Varanny (islandmagic/varanny, the launcher RadioMail talks to) for the
# card from the one commit deploy/varanny.source names (REPO=, COMMIT=, and
# VERSION=, the version that commit has upstream), and puts the program at
# OUT/varanny (OUT default bin/linux-arm64; bin/ is not committed). Its Go
# modules are pinned by the go.sum of that commit. The build is upstream's own
# (its .github/workflows/go.yml) without -latomic, which nothing on arm64
# needs: a program without it needs the same libraries.
#
# Without --native it builds in a golang arm64 container (Docker): the container
# gets this script's directory, the two pin files and go.mod read-only and OUT,
# runs this script again with --native, and the built file is handed to the
# caller (HOST_UID:HOST_GID). With --native it builds on this machine, which
# must be arm64 (refused with exit 1 on any other machine type) with gcc,
# binutils, git, ca-certificates and Go. GO names the Go program (default go);
# it must be exactly the one go.mod's toolchain line names (pinned-go.sh).
# Either way the network is needed for the source and its modules.
#
# The container's image is GOLANG of deploy/build-images.conf, by its digest
# (pinned-image.sh); BUILD_IMAGES names another file for it.
#
# <OUT>.varanny.stamp (beside OUT, as XARA's: everything in OUT goes to the
# card) holds the SHA-256 of varanny.source, this script, build-images.conf
# and go.mod together: with the stamp it would get now, and an ELF program for
# aarch64 there, nothing runs; else both are removed before the build, so a
# failed one leaves none. --check builds and removes nothing: exit 0 if OUT is
# up to date, else 3.
# A program that is not an ELF file for aarch64, needs a library beyond libc's
# own, or does not say it is VERSION is never put in OUT. VARANNY_SOURCE names
# another file for deploy/varanny.source (the tests). BUILD_JOBS is how many
# jobs go runs (default: go's own choice); install.sh sets it on a Pi with
# little memory.
#
# --target builds for the install packages instead of the card: linux-arm64 or
# linux-amd64 in the UBUNTU image of build-images.conf, for that platform, or
# darwin-arm64 on this machine, which must be a Mac with an arm64 processor and
# Apple's command line tools. OUT is then bin/packages/<TARGET>/bin if not
# given. Go is the archive of packaging/common/sources.conf (fetch-source.sh),
# which must be go.mod's version; GO is not read. The Mac's Varanny gets the
# patch packaging/mac/varanny-macos.patch (VARANNY_MAC_PATCH names another file)
# and -checklinkname=0, runs on macOS 13 or later, and is built with
# Apple's compiler and nothing of the caller's environment (mac_env in
# packaging/common/targets.sh, which has the targets); a build whose commands,
# headers or log name /usr/local or a folder of Homebrew or MacPorts fails.
# While there is no patch the script says "not yet" (exit 3). The stamp covers
# the target, its image, its Go, varanny.source, targets.sh, this script and,
# for the Mac only, the patch.
# --native with a Linux target is for inside that container: on a newer system
# the program may need a newer glibc, and the stamp would be the same.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused input, 3 not up to date
# (--check), or not yet (the Mac without its patch).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "build-varanny: $1" >&2; exit "${2:-1}"; }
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
target='' arch=aarch64 platform=linux/arm64 image=GOLANG
is_right() { is_aarch64_elf "$1"; }
common=$here/../packaging/common
if [ "${1-}" = --target ]; then
  [ -f "$common/targets.sh" ] || die "$common/targets.sh is missing" 2
  common=$(cd "$common" && pwd)
  . "$common/targets.sh"
  use_target "${2-}"
  shift 2
fi

mode=docker
case "${1-}" in
  --native) mode=native; shift ;;
  --check) mode=check; shift ;;
esac
[ "$#" -le 1 ] || die "usage: build-varanny.sh [--target TARGET] [--native | --check] [OUT]" 2
root=$(cd "$here/.." && pwd)
if [ -n "$target" ]; then out=bin/packages/$target/bin; else out=bin/linux-arm64; fi
out=${1:-$root/$out}
source_file=${VARANNY_SOURCE:-$root/deploy/varanny.source}
images=${BUILD_IMAGES:-$root/deploy/build-images.conf}

[[ "${BUILD_JOBS:-1}" =~ ^[1-9][0-9]*$ ]] || die "BUILD_JOBS is not a number from 1 up: $BUILD_JOBS" 2
[ -f "$source_file" ] || die "$source_file is missing" 2
repo=$(sed -n 's/^REPO=//p' "$source_file")
commit=$(sed -n 's/^COMMIT=//p' "$source_file")
version=$(sed -n 's/^VERSION=//p' "$source_file")
[[ "$repo" =~ ^https://[^[:space:]]+$ ]] || die "$source_file has no REPO=https://... line" 2
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "$source_file has no COMMIT= line of 40 hexadecimal digits" 2
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || die "$source_file has no VERSION= line such as 0.3.5" 2
source_file=$(cd "$(dirname "$source_file")" && pwd)/$(basename "$source_file")
[ -z "$image" ] || image=$(bash "$here/pinned-image.sh" "$image" "$images") || exit 2
images=$(cd "$(dirname "$images")" && pwd)/$(basename "$images")
want=$(bash "$here/pinned-go.sh" "$root") || exit 2
patch=
if [ -n "$target" ]; then
  go_line=$(grep "^go-$target ${want#go} " "$common/sources.conf") || die "$common/sources.conf has no go-$target ${want#go}, go.mod's version" 2
fi
if [ -z "$platform" ]; then
  patch=${VARANNY_MAC_PATCH:-$root/packaging/mac/varanny-macos.patch}
  [ -f "$patch" ] || die "darwin-arm64: not yet, $patch is missing" 3
  patch=$(cd "$(dirname "$patch")" && pwd)/$(basename "$patch")
fi
mkdir -p "$out"
out=$(cd "$out" && pwd)
stamp_file=$out.varanny.stamp

if [ -z "$target" ]; then
  stamp=$(cat "$source_file" "$here/build-varanny.sh" "$images" "$root/go.mod" | sha256 | cut -d' ' -f1)
else
  stamp=$({ echo "$target $image $go_line"
    cat "$source_file" "$here/build-varanny.sh" "$common/targets.sh" ${patch:+"$patch"}; } | sha256 | cut -d' ' -f1)
fi
if [ -x "$out/varanny" ] && is_right "$out/varanny" && [ "$(cat "$stamp_file" 2>/dev/null)" = "$stamp" ]; then
  echo "build-varanny: $out/varanny is up to date"
  finished=yes
  exit 0
fi
[ "$mode" != check ] || exit 3
# A build that fails leaves nothing of the one before.
rm -f "$out/varanny" "$stamp_file"

if [ "$mode" = docker ] && [ -n "$platform" ]; then
  command -v docker >/dev/null || die "Docker is needed to build Varanny: https://docs.docker.com/get-docker/"
  echo "build-varanny: building Varanny $version in a $image container"
  # What the container is given and runs, for the card and for a target.
  more=()
  inside='
      set -euo pipefail
      bash /scripts/build-varanny.sh --native /out
      chown "$HOST_UID:$HOST_GID" /out/varanny'
  if [ -n "$target" ]; then
    archive=$(bash "$common/fetch-source.sh" "go-$target") || die "there is no Go for $target"
    more=(-v "$common":/packaging/common:ro -v "$archive:/downloads/${archive##*/}:ro"
      -e PACKAGE_DOWNLOADS=/downloads)
    inside='
      set -euo pipefail
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends gcc libc6-dev binutils git ca-certificates >/dev/null
      bash /scripts/build-varanny.sh --target '"$target"' --native /out
      chown "$HOST_UID:$HOST_GID" /out/varanny'
  fi
  docker run --rm --platform "$platform" \
    -v "$here":/scripts:ro -v "$root/go.mod":/go.mod:ro -v "$source_file":/varanny.source:ro \
    -v "$images":/build-images.conf:ro -v "$out":/out \
    -e VARANNY_SOURCE=/varanny.source -e BUILD_IMAGES=/build-images.conf \
    -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" -e BUILD_JOBS ${more[@]+"${more[@]}"} \
    "$image" bash -c "$inside"
  [ -x "$out/varanny" ] || die "the container did not leave $out/varanny"
  is_right "$out/varanny" || { rm -f "$out/varanny"; die "the container built a program that is not for $arch"; }
  sync # before the stamp, as below
  echo "$stamp" > "$stamp_file"
  echo "build-varanny: $out/varanny built"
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
work=$(mktemp -d)
go=${GO:-go}
clean=()
goflags=-mod=readonly
ldflags="-X main.version=$version"
if [ -n "$target" ]; then
  archive=$(bash "$common/fetch-source.sh" "go-$target") || die "there is no Go for $target"
  tar -xf "$archive" -C "$work"
  go=$work/go/bin/go
  if [ -z "$platform" ]; then
    mac_env "$work/go/bin"
    # Go's modules go below $work, writable, so that they can be removed.
    goflags="$goflags -modcacherw"
    ldflags="-checklinkname=0 $ldflags"
  fi
fi
# GOTOOLCHAIN=local: the Go that is here, not one it would download.
have=$(GOTOOLCHAIN=local "$go" env GOVERSION) || die "$go does not run"
[ "$have" = "$want" ] || die "go.mod names the toolchain $want, and $go is $have"

git init -q "$work/varanny"
git -C "$work/varanny" fetch -q --depth 1 "$repo" "$commit"
git -C "$work/varanny" checkout -q --detach FETCH_HEAD
[ "$(git -C "$work/varanny" rev-parse HEAD)" = "$commit" ] || die "Varanny is not at $commit"
# step <name> <command...>: its output is shown only if it fails.
step() {
  local name=$1; shift
  "$@" >"$work/$name.log" 2>&1 || { tail -n 30 "$work/$name.log" >&2; die "Varanny did not build ($name)"; }
}
cd "$work/varanny"
[ -z "$patch" ] || step patch patch -p1 -i "$patch"
step build ${clean[@]+"${clean[@]}"} env CGO_ENABLED=1 GOTOOLCHAIN=local GOFLAGS="$goflags" \
  "$go" build ${BUILD_JOBS:+-p "$BUILD_JOBS"} -trimpath -ldflags "$ldflags" -o varanny .
[ -n "$platform" ] || mac_check "$work/build.log"
is_right varanny || die "the build made a program that is not for $arch"
if [ -n "$target" ]; then
  only_system_libs varanny
else
  # Only what is on every card: libc and what comes with it.
  readelf -d varanny > "$work/dynamic" || die "readelf cannot read the program built here"
  while IFS= read -r lib; do
    case "$lib" in
      libc.so.6|libm.so.6|libdl.so.2|libpthread.so.0|ld-linux-aarch64.so.1) ;;
      *) die "the program built here needs $lib, which is not on every card" ;;
    esac
  done < <(sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' "$work/dynamic")
fi
said=$(./varanny -version 2>&1) || die "varanny -version failed: $said"
[ "$said" = "varanny version $version" ] || die "varanny -version says '$said', not 'varanny version $version'"

install -m 0755 varanny "$out/varanny"
# On the disk before the stamp says so: a power cut must not leave a stamp
# beside a program that is not whole.
sync
echo "$stamp" > "$stamp_file"
echo "build-varanny: $out/varanny built"
finished=yes
