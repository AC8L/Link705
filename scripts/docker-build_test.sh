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
  case "$s" in *_test.sh) ;; *) echo "echo \"${s##*/} \$*\" >> '$tmp/calls'" > "$src/scripts/${s##*/}" ;; esac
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

programs="$src/.image-work/programs"
[ "$(grep '^build-' "$tmp/calls")" = "build-xara.sh $programs
build-varanny.sh $programs
build-tcibridge.sh $programs
build-hamlib.sh $programs/hamlib
build-hamlib.sh --stream $programs/hamlib-stream" ] || fail "the programs' builds: $(cat "$tmp/calls")"
# What the container runs to take the programs in, with a folder in /work's
# place: both Hamlibs, and a missing or a wrong program stops it.
sed -n '/^    echo "== taking XARA/,/^    rc=0$/p' "$src/image/docker-build.sh" | sed "s|/work/|$tmp/work/|g" > "$tmp/take.sh"
grep -q hamlib "$tmp/take.sh" || fail "setup: the lines that take the programs in were not found"
elf() { printf 'ELF45678901234567\n%b' "$1" > "$2"; }
fill() {
  rm -rf "$tmp/work" "$tmp/build"; mkdir -p "$tmp/work/programs/hamlib" "$tmp/work/programs/hamlib-stream" "$tmp/build/bin/linux-arm64"
  for p in xara varanny tci-bridge hamlib/rigctl hamlib/rigctld hamlib-stream/rigctld; do elf '\0267\0000' "$tmp/work/programs/$p"; done
  for p in hamlib/models.txt hamlib/COPYING hamlib/COPYING.LIB hamlib-stream/COPYING hamlib-stream/COPYING.LIB hamlib-stream/AVAHI-COPYRIGHT hamlib-stream/AVAHI-VERSION; do echo "$p" > "$tmp/work/programs/$p"; done
}
take() { (cd "$tmp/build" && bash -c "set -euo pipefail; $(cat "$tmp/take.sh")") >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
fill; take
[ "$rc" -eq 0 ] || fail "taking the programs in: exit $rc: $(cat "$tmp/err")"
diff -r "$tmp/work/programs/hamlib" "$tmp/build/bin/hamlib-arm64" && diff -r "$tmp/work/programs/hamlib-stream" "$tmp/build/bin/hamlib-stream-arm64" ||
  fail "the two Hamlibs are not in bin/ as they were built"
[ -x "$tmp/build/bin/hamlib-stream-arm64/rigctld" ] || fail "the second rigctld is not executable"
for p in xara varanny tci-bridge; do [ -x "$tmp/build/bin/linux-arm64/$p" ] || fail "$p is not taken into bin/linux-arm64"; done
fill; rm "$tmp/work/programs/tci-bridge"; take
[ "$rc" -eq 1 ] && grep -q 'programs/tci-bridge is missing' "$tmp/err" || fail "no tci-bridge: exit $rc: $(cat "$tmp/err")"
fill; rm "$tmp/work/programs/hamlib-stream/rigctld"; take
[ "$rc" -eq 1 ] && grep -q 'hamlib-stream/rigctld is missing' "$tmp/err" || fail "no second rigctld: exit $rc: $(cat "$tmp/err")"
fill; elf '\0076\0000' "$tmp/work/programs/hamlib-stream/rigctld"; take
[ "$rc" -eq 1 ] && grep -q 'hamlib-stream/rigctld is not an aarch64 program' "$tmp/err" || fail "an x86-64 second rigctld: exit $rc: $(cat "$tmp/err")"
for f in COPYING AVAHI-COPYRIGHT AVAHI-VERSION; do
  fill; rm "$tmp/work/programs/hamlib-stream/$f"; take
  [ "$rc" -ne 0 ] || fail "no $f of the second Hamlib: exit 0"
done
ok "XARA, Varanny, TCIBridge and both Hamlibs are built, each into its folder, and taken into bin/; a second rigctld that is missing or not for aarch64 stops the build"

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
