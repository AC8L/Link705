#!/usr/bin/env bash
# image/docker-build.sh [build-image.sh options]
#
# Builds the Link705 SD card image with nothing but Docker: the Go programs
# are compiled and image/build-image.sh is run inside a privileged container;
# XARA is built first by scripts/build-xara.sh in its own arm64 container.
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

command -v docker >/dev/null || die "Docker is needed: https://docs.docker.com/get-docker/"
docker info >/dev/null 2>&1 || die "Docker is installed but not running (or needs sudo)"

case "$(uname -m)" in
  arm64|aarch64) ;;
  *)
    echo "docker-build: x86-64 host: registering qemu for arm64 programs"
    docker run --privileged --rm tonistiigi/binfmt --install arm64 >/dev/null ;;
esac

go_version=$(sed -n 's/^go \([0-9]*\.[0-9]*\).*/\1/p' "$src/go.mod")
[ -n "$go_version" ] || die "cannot read the Go version from go.mod"
mkdir -p "$src/dist" "$src/.image-work"

# XARA is built in its own arm64 Debian container (through the qemu above on
# x86-64), so it is an arm64 program on every host; the build container below
# only copies it in.
bash "$src/scripts/build-xara.sh" "$src/.image-work/programs"

docker run --rm --privileged \
  -v "$src":/src:ro -v "$src/dist":/out -v "$src/.image-work":/work \
  -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  "golang:$go_version-trixie" bash -c '
    set -euo pipefail
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends parted xz-utils e2fsprogs fdisk util-linux curl ca-certificates \
      unzip >/dev/null
    mkdir /build
    tar -C /src --exclude=./.image-work --exclude=./dist --exclude=./downloads --exclude=./.venv --exclude=./bin -cf - . | tar -C /build -xf -
    git config --global --add safe.directory /build
    cd /build
    echo "== building the Go programs for linux/arm64"
    CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -o bin/linux-arm64/ ./cmd/...
    echo "== taking XARA from the host build, fetching Varanny"
    [ -f /work/programs/xara ] || { echo "docker-build: /work/programs/xara is missing" >&2; exit 1; }
    [ "$(od -An -tx1 -j18 -N2 /work/programs/xara | tr -d " \n")" = b700 ] \
      || { echo "docker-build: /work/programs/xara is not an aarch64 program" >&2; exit 1; }
    install -m 0755 /work/programs/xara bin/linux-arm64/xara
    bash scripts/fetch-varanny.sh bin/linux-arm64
    rc=0
    bash image/build-image.sh --out /out --work /work "$@" || rc=$?
    rm -f /work/*.img
    chown -R "$HOST_UID:$HOST_GID" /out /work
    exit "$rc"
  ' bash "$@"

echo
echo "docker-build: done. Flash dist/*.img.xz with Raspberry Pi Imager (Choose OS, Use custom)."
