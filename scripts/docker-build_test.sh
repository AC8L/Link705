#!/usr/bin/env bash
# Tests for image/docker-build.sh: the images it runs are those of
# deploy/build-images.conf, and it refuses, before docker runs anything, when
# the golang image is not of go.mod's toolchain version. Run in a made-up
# source tree with fakes for docker, uname and the programs' build scripts.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)" && [ -d "$tmp" ] || exit 1
trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

src="$tmp/src"; mkdir -p "$src/image" "$src/scripts" "$src/deploy" "$tmp/bin"
cp "$here/../image/docker-build.sh" "$src/image/"
cp "$here/pinned-go.sh" "$here/pinned-image.sh" "$src/scripts/" || fail "the readers of the pins are missing"
for s in "$here"/build-*.sh; do
  case "$s" in *_test.sh) ;; *) echo 'exit 0' > "$src/scripts/${s##*/}" ;; esac
done
hex=$(printf '0%.0s' $(seq 64))
printf 'module x\n\ngo 1.25.0\n\ntoolchain go1.25.14\n' > "$src/go.mod"
conf() { printf 'DEBIAN=debian:trixie@sha256:%s\nGOLANG=%s\nBINFMT=%s\n' "$hex" "$1" "$2" > "$src/deploy/build-images.conf"; }
printf '#!/bin/sh\necho "docker $*" >> "%s"\n' "$tmp/calls" > "$tmp/bin/docker"
printf '#!/bin/sh\ncat "%s"\n' "$tmp/machine" > "$tmp/bin/uname"
chmod +x "$tmp/bin/"*
run() { : > "$tmp/calls"; PATH="$tmp/bin:$PATH" bash "$src/image/docker-build.sh" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }

golang="golang:1.25.14-trixie@sha256:$hex"; binfmt="tonistiigi/binfmt@sha256:$hex"
conf "$golang" "$binfmt"
echo x86_64 > "$tmp/machine"; run
[ "$rc" -eq 0 ] || fail "exit $rc: $(cat "$tmp/err")"
grep -q -F "docker run --privileged --rm $binfmt --install arm64" "$tmp/calls" || fail "qemu is not registered with the pinned image: $(cat "$tmp/calls")"
grep -q -F " $golang bash -c" "$tmp/calls" || fail "the build does not run in the pinned golang image: $(cat "$tmp/calls")"
echo aarch64 > "$tmp/machine"; run
[ "$rc" -eq 0 ] && grep -q -F " $golang bash -c" "$tmp/calls" || fail "on arm64: exit $rc"
grep -q binfmt "$tmp/calls" && fail "qemu is registered on an arm64 machine"
ok "the build and qemu's registration run in the images of deploy/build-images.conf"

for g in "golang:1.25.13-trixie@sha256:$hex" "golang:1.25-trixie@sha256:$hex" "golang:1.25.140-trixie@sha256:$hex" "golang@sha256:$hex" "golang:1.25.14-trixie"; do
  conf "$g" "$binfmt"; run
  [ "$rc" -ne 0 ] && [ ! -s "$tmp/calls" ] || fail "$g: exit $rc: $(cat "$tmp/calls")"
done
conf "$golang" tonistiigi/binfmt; run
[ "$rc" -ne 0 ] && [ ! -s "$tmp/calls" ] || fail "binfmt without a digest: exit $rc"
conf "golang:1.25.13-trixie@sha256:$hex" "$binfmt"; run
grep -q 'go1.25.14' "$tmp/err" && grep -q '1.25.13' "$tmp/err" || fail "the two versions are not named: $(cat "$tmp/err")"
ok "a golang image of another version than go.mod's toolchain, or an image without a digest, is refused before docker runs"

echo "all docker-build tests passed"
