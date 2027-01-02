#!/usr/bin/env bash
# image/docker-build.sh [build-image.sh options]
#
# Builds the Link705 SD card image with nothing but Docker: the Go programs
# are compiled and image/build-image.sh is run inside a privileged container;
# XARA, Varanny, TCIBridge, Hamlib and the second Hamlib (Hamlib Streaming) are
# built first, by scripts/build-xara.sh, scripts/build-varanny.sh,
# scripts/build-tcibridge.sh and scripts/build-hamlib.sh, each in its own arm64
# container.
# From a fresh clone:
#
#   git clone https://github.com/AC8L/Link705.git && cd Link705 && ./image/docker-build.sh
#
# The image lands in dist/. Options go to build-image.sh, for example
# ./image/docker-build.sh --wifi-country DE. The stock Raspberry Pi OS image is
# downloaded into .image-work/ once and reused.
#
# Works on macOS (Docker Desktop, OrbStack) and Linux. An arm64 machine (Apple
# Silicon, Raspberry Pi 4/5) builds at full speed; on x86-64 the image's
# programs run under qemu, which this script registers for you, and the build
# takes several times longer.
set -euo pipefail
src=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
die() { echo "docker-build: $1" >&2; exit 1; }

# The images, by their digests (deploy/build-images.conf), and in the golang
# one exactly the Go that go.mod names.
golang=$(bash "$src/scripts/pinned-image.sh" GOLANG) || exit
binfmt=$(bash "$src/scripts/pinned-image.sh" BINFMT) || exit
go_version=$(bash "$src/scripts/pinned-go.sh") || exit
case "$golang" in
  "golang:${go_version#go}-"*@*) ;;
  *) die "go.mod's toolchain is $go_version, and the image in deploy/build-images.conf is $golang" ;;
esac

command -v docker >/dev/null || die "Docker is needed: https://docs.docker.com/get-docker/"
docker info >/dev/null 2>&1 || die "Docker is installed but not running (or needs sudo)"

case "$(uname -m)" in
  arm64|aarch64) ;;
  *)
    echo "docker-build: x86-64 host: registering qemu for arm64 programs"
    docker run --privileged --rm "$binfmt" --install arm64 >/dev/null ;;
esac

mkdir -p "$src/dist" "$src/.image-work"

# XARA is built in its own arm64 Debian container (through the qemu above on
# x86-64), so it is an arm64 program on every host; the build container below
# only copies it in. Varanny, TCIBridge and both Hamlibs (Sardar's) are built and
# taken the same way.
bash "$src/scripts/build-xara.sh" "$src/.image-work/programs"
bash "$src/scripts/build-varanny.sh" "$src/.image-work/programs"
bash "$src/scripts/build-tcibridge.sh" "$src/.image-work/programs"
bash "$src/scripts/build-hamlib.sh" "$src/.image-work/programs/hamlib"
bash "$src/scripts/build-hamlib.sh" --stream "$src/.image-work/programs/hamlib-stream"

docker run --rm --privileged \
  -v "$src":/src:ro -v "$src/dist":/out -v "$src/.image-work":/work \
  -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  "$golang" bash -c '
    set -euo pipefail
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends parted xz-utils e2fsprogs fdisk util-linux curl ca-certificates >/dev/null
    mkdir /build
    tar -C /src --exclude=./.image-work --exclude=./dist --exclude=./downloads --exclude=./.venv --exclude=./bin -cf - . | tar -C /build -xf -
    git config --global --add safe.directory /build
    cd /build
    echo "== building the Go programs for linux/arm64"
    CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -o bin/linux-arm64/ ./cmd/...
    echo "== taking XARA, Varanny, TCIBridge and both Hamlibs from the host build"
    for p in xara varanny tci-bridge; do
      [ -f "/work/programs/$p" ] || { echo "docker-build: /work/programs/$p is missing" >&2; exit 1; }
      [ "$(od -An -tx1 -j18 -N2 "/work/programs/$p" | tr -d " \n")" = b700 ] \
        || { echo "docker-build: /work/programs/$p is not an aarch64 program" >&2; exit 1; }
      install -m 0755 "/work/programs/$p" "bin/linux-arm64/$p"
    done
    mkdir -p bin/hamlib-arm64 bin/hamlib-stream-arm64
    for p in hamlib/rigctl hamlib/rigctld hamlib-stream/rigctld; do
      [ -f "/work/programs/$p" ] || { echo "docker-build: /work/programs/$p is missing" >&2; exit 1; }
      [ "$(od -An -tx1 -j18 -N2 "/work/programs/$p" | tr -d " \n")" = b700 ] \
        || { echo "docker-build: /work/programs/$p is not an aarch64 program" >&2; exit 1; }
      install -m 0755 "/work/programs/$p" "bin/${p%/*}-arm64/${p#*/}"
    done
    for f in models.txt COPYING COPYING.LIB; do install -m 0644 "/work/programs/hamlib/$f" "bin/hamlib-arm64/$f"; done
    for f in COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do install -m 0644 "/work/programs/hamlib-stream/$f" "bin/hamlib-stream-arm64/$f"; done
    rc=0
    bash image/build-image.sh --out /out --work /work "$@" || rc=$?
    rm -f /work/*.img
    chown -R "$HOST_UID:$HOST_GID" /out /work
    exit "$rc"
  ' bash "$@"

echo
echo "docker-build: done. Flash dist/*.img.xz with Raspberry Pi Imager (Choose OS, Use custom)."
