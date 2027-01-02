#!/usr/bin/env bash
# Tests for build-tcibridge.sh: deploy/tcibridge.source, the image named in
# deploy/build-images.conf and BUILD_JOBS are checked before anything runs;
# the source must be at the pinned commit and call itself the pinned version;
# only an aarch64 program that needs no library beyond libc's and the C++ ones
# and gives the pinned version is put in OUT; an unchanged stamp means nothing
# runs again; without --native docker runs the pinned Debian image. No test
# builds anything or uses the network: git, cmake, strip, readelf, docker,
# nproc and uname are fakes, and the script runs in a tree of its own, with its
# own deploy/.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ -f "$here/build-tcibridge.sh" ] || fail "scripts/build-tcibridge.sh is missing"

[ "$(cat "$here/../deploy/tcibridge.source")" = 'REPO=https://github.com/AC8L/TCIBridge.git
COMMIT=eaf12b8b9649abced2941c396be64625486746c8
VERSION=1.0.6' ] || fail "deploy/tcibridge.source is not the three pinned lines"
ok "deploy/tcibridge.source names the repository, the commit and the version"

# The tree the script runs in.
tree="$tmp/tree"; mkdir -p "$tree/scripts" "$tree/deploy" "$tmp/bin"
script="$tree/scripts/build-tcibridge.sh"
commit=0123456789012345678901234567890123456789
image=debian:trixie@sha256:$(printf 'ab%.0s' $(seq 32))
fresh() {
  cp "$here/build-tcibridge.sh" "$here/pinned-image.sh" "$tree/scripts/"
  printf 'REPO=https://example.invalid/TCIBridge.git\nCOMMIT=%s\nVERSION=9.8.7\n' "$commit" > "$tree/deploy/tcibridge.source"
  printf 'DEBIAN=%s\nGOLANG=x\nBINFMT=x\n' "$image" > "$tree/deploy/build-images.conf"
}
fresh

# program <machine byte> <version>: a script whose bytes 18-19, in a comment,
# are the ELF machine field of aarch64 (267 in octal) or not.
program() {
  printf '#!/bin/sh\n#1234567'
  printf "\\$1\\000\n"
  printf '[ "$1" = --version ] && echo "%s"\nexit 0\n' "$2"
}
fake() { cat > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
# git: checkout leaves $tmp/cmakelists as the source's CMakeLists.txt.
fake git <<EOT
#!/bin/sh
echo "git \$*" >> "$tmp/calls"
dir=.
[ "\$1" = -C ] && { dir=\$2; shift 2; }
case "\$1" in
  init) for d; do :; done; mkdir -p "\$d" ;;
  fetch) [ ! -e "$tmp/fetch-fails" ] || { echo "fatal: remote error: upload-pack: not our ref" >&2; exit 128; } ;;
  checkout) cp "$tmp/cmakelists" "\$dir/CMakeLists.txt" ;;
  rev-parse) cat "$tmp/head" ;;
esac
EOT
# cmake: --build leaves $tmp/built as build/tci-bridge.
fake cmake <<EOT
#!/bin/sh
echo "cmake \$*" >> "$tmp/calls"
[ "\$1" = --build ] || exit 0
[ ! -e "$tmp/build-fails" ] || { echo "compile error here" >&2; exit 1; }
mkdir -p "\$2"; cp "$tmp/built" "\$2/tci-bridge"; chmod 755 "\$2/tci-bridge"
EOT
fake strip <<EOT
#!/bin/sh
echo "strip \$*" >> "$tmp/calls"
EOT
fake readelf <<EOT
#!/bin/sh
cat "$tmp/needed"
EOT
fake sync <<EOT
#!/bin/sh
echo "sync stamp=\$([ -e "$tmp/out.tcibridge.stamp" ] && echo there || echo none) program=\$([ -s "$tmp/out/tci-bridge" ] && echo there || echo none)" >> "$tmp/calls"
EOT
printf '#!/bin/sh\necho 3\n' > "$tmp/bin/nproc"; chmod +x "$tmp/bin/nproc"
fake uname <<EOT
#!/bin/sh
cat "$tmp/machine"
EOT
fake docker <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
[ ! -e "$tmp/docker-fails" ] || exit 125
for a in "\$@"; do
  case "\$a" in *:/out) d=\${a%:/out}; cp "$tmp/built" "\$d/tci-bridge"; chmod 755 "\$d/tci-bridge" ;; esac
done
[ ! -e "$tmp/docker-fails-late" ] || exit 1
EOT
export PATH="$tmp/bin:$PATH"
unset BUILD_JOBS BUILD_IMAGES TCIBRIDGE_SOURCE
needs() { for l; do echo " 0x0000000000000001 (NEEDED)             Shared library: [$l]"; done > "$tmp/needed"; }
libs='libstdc++.so.6 libgcc_s.so.1 libm.so.6 libc.so.6 ld-linux-aarch64.so.1'
needs $libs
says() { printf 'cmake_minimum_required(VERSION 3.16)\nproject(tci-bridge VERSION %s LANGUAGES CXX)\n' "$1" > "$tmp/cmakelists"; }
says 9.8.7
echo aarch64 > "$tmp/machine"; echo "$commit" > "$tmp/head"; : > "$tmp/calls"
program 267 9.8.7 > "$tmp/built"
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
# none <dir>: no program and no stamp there.
none() { [ ! -e "$1/tci-bridge" ] && [ ! -e "$1.tcibridge.stamp" ]; }

bad="$tmp/bad.source"; r=REPO=https://example.invalid/x.git; c=COMMIT=$commit; v=VERSION=1.0.6
for text in "$c
$v" "REPO=http://example.invalid/x.git
$c
$v" "$r
$v" "$r
COMMIT=01ad8df
$v" "$r
${c%?}g
$v" "$r
${c}0
$v" "$r
$c" "$r
$c
VERSION=1" "$r
$c
VERSION=v1.0.6" "$r
$c
VERSION=1.0.6 x" "$r
$c
$v
VERSION=1.0.7"; do
  printf '%s\n' "$text" > "$bad"
  TCIBRIDGE_SOURCE="$bad" run --native "$tmp/out-bad"
  [ "$rc" -eq 2 ] || fail "source '$text': exit $rc, not 2"
done
TCIBRIDGE_SOURCE="$tmp/nowhere" run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "no source file: exit $rc, not 2"
run "$tmp/out-bad" extra
[ "$rc" -eq 2 ] && grep -q -F 'usage: build-tcibridge.sh [--native | --check] [OUT]' "$tmp/err" || fail "a second argument: exit $rc: $(cat "$tmp/err")"
for j in 0 -1 two '1 -a'; do
  BUILD_JOBS=$j run --native "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "BUILD_JOBS='$j': exit $rc, not 2"
done
ok "a tcibridge.source with a bad or missing REPO, COMMIT or VERSION, a bad BUILD_JOBS or an extra argument is refused (exit 2)"

for line in '' DEBIAN=debian:trixie "DEBIAN=${image%?}" "DEBIAN=$image x" "DEBIAN=$image
DEBIAN=$image"; do
  printf '%s\n' "$line" > "$tree/deploy/build-images.conf"
  run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "build-images.conf with '$line': exit $rc, not 2"
  grep -q DEBIAN "$tmp/err" || fail "build-images.conf with '$line': DEBIAN is not named: $(cat "$tmp/err")"
done
rm "$tree/deploy/build-images.conf"
run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "no build-images.conf: exit $rc, not 2"
BUILD_IMAGES="$tmp/nowhere" run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "BUILD_IMAGES names no file: exit $rc, not 2"
fresh
[ ! -s "$tmp/calls" ] || fail "something ran for a refused call: $(calls)"
[ ! -e "$tmp/out-bad" ] || fail "OUT was made for a refused call"
ok "a build-images.conf without one DEBIAN= image with its digest is refused (exit 2); nothing run for any refused call"

run --check "$tmp/out"
[ "$rc" -eq 3 ] && [ ! -s "$tmp/calls" ] || fail "--check without a program: exit $rc: $(calls)"
ok "--check without a program is exit 3, building nothing"

echo ffffffffffffffffffffffffffffffffffffffff > "$tmp/head"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q "$commit" "$tmp/err" || fail "another commit: exit $rc: $(cat "$tmp/err")"
grep -q '^cmake ' "$tmp/calls" && fail "another commit: it was built: $(calls)"
none "$tmp/out" || fail "another commit: something in OUT"
echo "$commit" > "$tmp/head"
ok "a fetched source that is not at COMMIT fails (exit 1), building nothing"

program 076 9.8.7 > "$tmp/built"; run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q aarch64 "$tmp/err" && none "$tmp/out" || fail "x86-64 program: exit $rc: $(cat "$tmp/err")"
program 267 9.8.6 > "$tmp/built"; run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q '9\.8\.6' "$tmp/err" && grep -q '9\.8\.7' "$tmp/err" && none "$tmp/out" || fail "another version: exit $rc: $(cat "$tmp/err")"
program 267 9.8.7 > "$tmp/built"; needs $libs libhamlib.so.4; run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q 'libhamlib\.so\.4' "$tmp/err" && none "$tmp/out" || fail "libhamlib: exit $rc: $(cat "$tmp/err")"
# readelf's answer that names no library, or not libc, was not understood.
for l in '' libstdc++.so.6; do
  needs $l; run --native "$tmp/out"
  [ "$rc" -eq 1 ] && grep -q "names no libc\.so\.6" "$tmp/err" && none "$tmp/out" || fail "needs only '$l': exit $rc: $(cat "$tmp/err")"
done
needs $libs
ok "a program that is not aarch64, gives another version, needs another library or names no libc.so.6 is never put in OUT (exit 1)"

: > "$tmp/calls"; run --native "$tmp/out"
[ "$rc" -eq 0 ] || fail "native build: exit $rc: $(cat "$tmp/err")"
[ -x "$tmp/out/tci-bridge" ] && [ -s "$tmp/out.tcibridge.stamp" ] || fail "no program or no stamp"
[ "$(ls -A "$tmp/out")" = tci-bridge ] || fail "OUT holds more than tci-bridge: $(ls -A "$tmp/out")"
grep -q -x "git -C .* fetch -q --depth 1 https://example.invalid/TCIBridge.git $commit" "$tmp/calls" || fail "not a shallow fetch of the commit: $(calls)"
grep -q -x 'cmake -S \. -B build -DCMAKE_BUILD_TYPE=Release' "$tmp/calls" || fail "cmake's configuring: $(calls)"
grep -q -x 'cmake --build build -j3' "$tmp/calls" || fail "the build, with nproc's jobs: $(calls)"
grep -q -x 'strip build/tci-bridge' "$tmp/calls" || fail "the program is not stripped: $(calls)"
[ "$(tail -n 1 "$tmp/calls")" = 'sync stamp=none program=there' ] || fail "the program is not synced before the stamp is written: $(calls)"
want=$(cd "$tree" && cat deploy/tcibridge.source scripts/build-tcibridge.sh deploy/build-images.conf | sha256 | cut -d' ' -f1)
[ "$(cat "$tmp/out.tcibridge.stamp")" = "$want" ] || fail "the stamp is not that of the pin, the script and the images file"
ok "--native fetches the one commit, builds and strips it, and puts only the program in OUT, the stamp beside it"

: > "$tmp/calls"
for a in --native --check ''; do
  run $a "$tmp/out"
  [ "$rc" -eq 0 ] && grep -q 'up to date' "$tmp/stdout" || fail "second run '$a': exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
done
[ ! -s "$tmp/calls" ] || fail "something ran with a current stamp: $(calls)"
ok "with the stamp of these files, and the program there, nothing runs"
for text in '' 'half a program that is no ELF file'; do
  mv "$tmp/out/tci-bridge" "$tmp/whole"; printf '%s' "$text" > "$tmp/out/tci-bridge"; chmod 755 "$tmp/out/tci-bridge"
  run --check "$tmp/out"; [ "$rc" -eq 3 ] || fail "a damaged tci-bridge ('$text') with a current stamp: exit $rc, not 3"
  mv "$tmp/whole" "$tmp/out/tci-bridge"
done
ok "an empty or damaged tci-bridge is not up to date, whatever the stamp says"

for f in deploy/tcibridge.source scripts/build-tcibridge.sh deploy/build-images.conf; do
  printf '# changed\n' >> "$tree/$f"; : > "$tmp/calls"
  run --check "$tmp/out"
  [ "$rc" -eq 3 ] && [ -x "$tmp/out/tci-bridge" ] && [ ! -s "$tmp/calls" ] || fail "a changed $f: --check: exit $rc, or it did something"
  run --native "$tmp/out"
  [ "$rc" -eq 0 ] && grep -q '^cmake --build' "$tmp/calls" || fail "a changed $f did not build again: exit $rc: $(calls)"
done
rm "$tmp/out/tci-bridge"; : > "$tmp/calls"; run --native "$tmp/out"
[ "$rc" -eq 0 ] && grep -q '^cmake --build' "$tmp/calls" || fail "a missing program did not build again"
ok "a changed pin, script or images file, or a missing program, builds again; --check only says so (exit 3)"

printf '# changed again\n' >> "$tree/deploy/tcibridge.source"; : > "$tmp/build-fails"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q 'compile error here' "$tmp/err" || fail "a build that fails: exit $rc: $(cat "$tmp/err")"
none "$tmp/out" || fail "a build that fails left the program or stamp of the one before"
rm "$tmp/build-fails"
ok "a build that fails shows its output and leaves no program (exit 1)"

# The pin moved: to a source that calls itself another version, or to a commit
# the repository does not have.
fresh; run --native "$tmp/out"; [ "$rc" -eq 0 ] || fail "setup: exit $rc: $(cat "$tmp/err")"
says 9.9.0; printf '# moved\n' >> "$tree/deploy/tcibridge.source"; : > "$tmp/calls"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q '9\.9\.0' "$tmp/err" && grep -q '9\.8\.7' "$tmp/err" || fail "another version in CMakeLists.txt: exit $rc: $(cat "$tmp/err")"
grep -q '^cmake ' "$tmp/calls" && fail "another version in CMakeLists.txt: it was built: $(calls)"
none "$tmp/out" || fail "another version in CMakeLists.txt: the program or stamp of the build before is there"
says 9.8.7; run --native "$tmp/out"; [ "$rc" -eq 0 ] || fail "setup: exit $rc"
printf '# moved again\n' >> "$tree/deploy/tcibridge.source"; : > "$tmp/fetch-fails"; : > "$tmp/calls"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q "could not fetch $commit" "$tmp/err" || fail "a commit that is not there: exit $rc: $(cat "$tmp/err")"
grep -q '^cmake ' "$tmp/calls" && fail "a commit that is not there: something was built: $(calls)"
none "$tmp/out" || fail "a commit that is not there: the program or stamp of the build before is there"
rm "$tmp/fetch-fails"
ok "a source of another version than VERSION, naming both, or a commit that cannot be fetched fails (exit 1) and leaves nothing"

fresh; : > "$tmp/calls"
BUILD_JOBS=1 run --native "$tmp/outj"
[ "$rc" -eq 0 ] && grep -q -x 'cmake --build build -j1' "$tmp/calls" || fail "BUILD_JOBS=1: exit $rc: $(calls)"
: > "$tmp/calls"
BUILD_JOBS=2 run "$tmp/outd"
[ "$rc" -eq 0 ] || fail "docker build: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^docker run ' "$tmp/calls")" -eq 1 ] || fail "docker did not run once: $(calls)"
[ -x "$tmp/outd/tci-bridge" ] && [ -s "$tmp/outd.tcibridge.stamp" ] || fail "docker build: no program or no stamp"
grep -q '^docker run --rm --platform linux/arm64 ' "$tmp/calls" || fail "not for linux/arm64: $(calls)"
for a in "$tree/scripts:/scripts:ro" "$tree/deploy/tcibridge.source:/tcibridge.source:ro" "$tree/deploy/build-images.conf:/build-images.conf:ro" \
  "$tmp/outd:/out" '-e TCIBRIDGE_SOURCE=/tcibridge.source' '-e BUILD_IMAGES=/build-images.conf' "-e HOST_UID=$(id -u)" "-e HOST_GID=$(id -g)" \
  '-e BUILD_JOBS' "$image"; do
  grep -q -F -e " $a " "$tmp/calls" || fail "docker is not given '$a': $(calls)"
done
for a in 'apt-get install -y -qq --no-install-recommends build-essential cmake git ca-certificates' \
  'bash /scripts/build-tcibridge.sh --native /out' 'chown "$HOST_UID:$HOST_GID" /out/tci-bridge'; do
  grep -q -F -e "$a" "$tmp/calls" || fail "the container does not run '$a': $(calls)"
done
ok "without --native it is built in the Debian image of build-images.conf; BUILD_JOBS sets the jobs, there too"

program 076 9.8.7 > "$tmp/built"; run "$tmp/outx"
[ "$rc" -eq 1 ] && none "$tmp/outx" || fail "x86-64 from docker: exit $rc, or something kept"
program 267 9.8.7 > "$tmp/built"; : > "$tmp/docker-fails"; run "$tmp/outx"
[ "$rc" -eq 1 ] && none "$tmp/outx" || fail "a container that fails: exit $rc, not 1, or something kept"
rm "$tmp/docker-fails"; : > "$tmp/docker-fails-late"; run "$tmp/outx"
[ "$rc" -eq 1 ] && grep -q 'the build in the container failed' "$tmp/err" && none "$tmp/outx" || fail "a container that fails after it wrote the program: exit $rc, not 1, or something kept: $(ls -A "$tmp/outx")"
rm "$tmp/docker-fails-late"
ok "a container that fails, also after it wrote the program, or leaves a program that is not aarch64, is exit 1, nothing kept"

run
[ "$rc" -eq 0 ] || fail "without OUT: exit $rc: $(cat "$tmp/err")"
[ -x "$tree/bin/linux-arm64/tci-bridge" ] && [ -s "$tree/bin/linux-arm64.tcibridge.stamp" ] || fail "without OUT: not in bin/linux-arm64"
ok "without OUT the program goes to bin/linux-arm64"

echo x86_64 > "$tmp/machine"; : > "$tmp/calls"
run --native "$tmp/outn"
[ "$rc" -eq 1 ] && grep -q x86_64 "$tmp/err" && [ ! -s "$tmp/calls" ] || fail "--native on x86_64: exit $rc: $(cat "$tmp/err") $(calls)"
ok "--native on another machine type exits 1 naming it, building nothing"

# bash 3.2, macOS's own, ends a script that has a trap on EXIT and stops for an
# unset name with exit 0, if the trap does not see to it. BASH_ENV puts a
# function in the script in place of a program it runs; it reads such a name.
echo aarch64 > "$tmp/machine"; echo 'sync() { echo "$never_set"; }' > "$tmp/stop"
shells=(bash)
case "$(/bin/bash -c 'echo "$BASH_VERSION"' 2>/dev/null)" in
  3.2.*) shells+=(/bin/bash) ;;
  *) echo "skipped: bash 3.2, which is not /bin/bash on this system" ;;
esac
for shell in "${shells[@]}"; do
  rm -rf "$tmp/stop-dir"*
  BASH_ENV="$tmp/stop" "$shell" "$script" --native "$tmp/stop-dir" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  grep -q 'never_set: unbound variable' "$tmp/err" || fail "setup: $shell did not stop for the unset name: exit $rc: $(cat "$tmp/err")"
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/stop-dir.tcibridge.stamp" ] || fail "an unset name by $shell: exit $rc, not 1, or a stamp"
done
ok "a script that stops for an unset name is exit 1 with no stamp, by ${shells[*]}"

echo "all build-tcibridge tests passed"
