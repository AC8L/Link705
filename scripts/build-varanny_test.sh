#!/usr/bin/env bash
# Tests for build-varanny.sh: deploy/varanny.source, the image named in
# deploy/build-images.conf and BUILD_JOBS are checked before anything runs;
# the source must be at the pinned commit and Go the one go.mod's toolchain
# line names; only an aarch64 program that needs no library beyond libc's and
# gives the pinned version is put in OUT; an unchanged stamp means nothing runs
# again; without --native docker runs the pinned golang image. No test builds
# anything or uses the network: git, go, readelf, docker and uname are fakes,
# and the script runs in a tree of its own, with its own deploy/ and go.mod.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$here/build-varanny.sh" ] || fail "scripts/build-varanny.sh is missing"

[ "$(cat "$here/../deploy/varanny.source")" = 'REPO=https://github.com/islandmagic/varanny.git
COMMIT=66a59f99123dc6201311109ac2105610d5d6dd8f
VERSION=0.3.5' ] || fail "deploy/varanny.source is not the three pinned lines"
grep -q 66a59f99123dc6201311109ac2105610d5d6dd8f "$here/../deploy/licenses/THIRD-PARTY-LICENSES.txt" ||
  fail "THIRD-PARTY-LICENSES.txt does not name the commit Varanny is built from"
ok "deploy/varanny.source names the repository, the commit and the version, THIRD-PARTY-LICENSES.txt the commit"

# The tree the script runs in.
tree="$tmp/tree"; mkdir -p "$tree/scripts" "$tree/deploy" "$tmp/bin"
script="$tree/scripts/build-varanny.sh"
commit=0123456789012345678901234567890123456789
image=golang:1.99.1-trixie@sha256:$(printf 'ab%.0s' $(seq 32))
fresh() {
  cp "$here/build-varanny.sh" "$here/pinned-image.sh" "$here/pinned-go.sh" "$tree/scripts/"
  printf 'REPO=https://example.invalid/varanny.git\nCOMMIT=%s\nVERSION=9.8.7\n' "$commit" > "$tree/deploy/varanny.source"
  printf 'DEBIAN=debian:x\nGOLANG=%s\nBINFMT=x\n' "$image" > "$tree/deploy/build-images.conf"
  printf 'module x\n\ngo 1.99.0\n\ntoolchain go1.99.1\n' > "$tree/go.mod"
}
fresh

# program <machine byte> <version>: a script whose bytes 18-19, in a comment,
# are the ELF machine field of aarch64 (267 in octal) or not.
program() {
  printf '#!/bin/sh\n#1234567'
  printf "\\$1\\000\n"
  printf '[ "$1" = -version ] && echo "varanny version %s"\nexit 0\n' "$2"
}
fake() { cat > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
fake git <<EOT
#!/bin/sh
echo "git \$*" >> "$tmp/calls"
[ "\$1" = -C ] && shift 2
case "\$1" in
  init) for d; do :; done; mkdir -p "\$d" ;;
  rev-parse) cat "$tmp/head" ;;
esac
EOT
# go: env GOVERSION says $tmp/goversion; build leaves $tmp/built where -o says.
fake go <<EOT
#!/bin/sh
if [ "\$1" = env ]; then [ "\$GOTOOLCHAIN" = local ] && cat "$tmp/goversion"; exit 0; fi
echo "go \$* [CGO_ENABLED=\$CGO_ENABLED GOTOOLCHAIN=\$GOTOOLCHAIN GOFLAGS=\$GOFLAGS]" >> "$tmp/calls"
[ ! -e "$tmp/go-fails" ] || { echo "compile error here" >&2; exit 1; }
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { cp "$tmp/built" "\$2"; chmod 755 "\$2"; }; shift; done
EOT
fake readelf <<EOT
#!/bin/sh
cat "$tmp/needed"
EOT
fake sync <<EOT
#!/bin/sh
echo "sync stamp=\$([ -e "$tmp/out.varanny.stamp" ] && echo there || echo none) program=\$([ -s "$tmp/out/varanny" ] && echo there || echo none)" >> "$tmp/calls"
EOT
fake uname <<EOT
#!/bin/sh
cat "$tmp/machine"
EOT
fake docker <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a in "\$@"; do
  case "\$a" in *:/out) d=\${a%:/out}; cp "$tmp/built" "\$d/varanny"; chmod 755 "\$d/varanny" ;; esac
done
EOT
export PATH="$tmp/bin:$PATH"
unset GO BUILD_JOBS BUILD_IMAGES VARANNY_SOURCE
needs() { for l; do echo " 0x0000000000000001 (NEEDED)             Shared library: [$l]"; done > "$tmp/needed"; }
needs libm.so.6 libc.so.6
echo aarch64 > "$tmp/machine"; echo "$commit" > "$tmp/head"; echo go1.99.1 > "$tmp/goversion"; : > "$tmp/calls"
program 267 9.8.7 > "$tmp/built"
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
# none <dir>: no program and no stamp there.
none() { [ ! -e "$1/varanny" ] && [ ! -e "$1.varanny.stamp" ]; }

bad="$tmp/bad.source"; r=REPO=https://example.invalid/x.git; c=COMMIT=$commit; v=VERSION=1.2.3
for text in "$c
$v" "REPO=http://example.invalid/x.git
$c
$v" "$r
$v" "$r
COMMIT=66a59f9
$v" "$r
${c%?}g
$v" "$r
${c}0
$v" "$r
$c" "$r
$c
VERSION=1" "$r
$c
VERSION=v1.2" "$r
$c
VERSION=1.2.3.4.5" "$r
$c
VERSION=1.2 -X x=y" "$r
$c
$v
VERSION=1.2.4"; do
  printf '%s\n' "$text" > "$bad"
  VARANNY_SOURCE="$bad" run --native "$tmp/out-bad"
  [ "$rc" -eq 2 ] || fail "source '$text': exit $rc, not 2"
done
VARANNY_SOURCE="$tmp/nowhere" run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "no source file: exit $rc, not 2"
run "$tmp/out-bad" extra; [ "$rc" -eq 2 ] || fail "a second argument gave exit $rc, not 2"
for j in 0 -1 two '1 -a'; do
  BUILD_JOBS=$j run --native "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "BUILD_JOBS='$j': exit $rc, not 2"
done
ok "a varanny.source with a bad or missing REPO, COMMIT or VERSION, a bad BUILD_JOBS or an extra argument is refused (exit 2)"

for line in '' GOLANG=golang:1.99-trixie "GOLANG=${image%?}" "GOLANG=$image x" "GOLANG=\$(id)@sha256:${image##*:}" "GOLANG=$image
GOLANG=$image"; do
  printf 'DEBIAN=debian:x\n%s\n' "$line" > "$tree/deploy/build-images.conf"
  run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "build-images.conf with '$line': exit $rc, not 2"
  grep -q GOLANG "$tmp/err" || fail "build-images.conf with '$line': GOLANG is not named: $(cat "$tmp/err")"
done
rm "$tree/deploy/build-images.conf"
run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "no build-images.conf: exit $rc, not 2"
BUILD_IMAGES="$tmp/nowhere" run "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "BUILD_IMAGES names no file: exit $rc, not 2"
fresh
for line in '' 'toolchain go1.99' 'toolchain default'; do
  printf 'module x\n\ngo 1.99.0\n%s\n' "$line" > "$tree/go.mod"
  run --native "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "go.mod with '$line': exit $rc, not 2"
done
fresh
[ ! -s "$tmp/calls" ] || fail "something ran for a refused call: $(calls)"
[ ! -e "$tmp/out-bad" ] || fail "OUT was made for a refused call"
ok "a build-images.conf without one GOLANG= image with its digest, or a go.mod that pins no exact Go, is refused (exit 2); nothing run for any refused call"

echo ffffffffffffffffffffffffffffffffffffffff > "$tmp/head"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q "$commit" "$tmp/err" || fail "another commit: exit $rc: $(cat "$tmp/err")"
grep -q '^go ' "$tmp/calls" && fail "another commit: it was built: $(calls)"
none "$tmp/out" || fail "another commit: something in OUT"
echo "$commit" > "$tmp/head"
ok "a fetched source that is not at COMMIT fails (exit 1), building nothing"

program 076 9.8.7 > "$tmp/built"; run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q aarch64 "$tmp/err" && none "$tmp/out" || fail "x86-64 program: exit $rc: $(cat "$tmp/err")"
program 267 9.8.6 > "$tmp/built"; run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q 'varanny version 9.8.6' "$tmp/err" && none "$tmp/out" || fail "another version: exit $rc: $(cat "$tmp/err")"
program 267 9.8.7 > "$tmp/built"; needs libc.so.6 libatomic.so.1; run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q 'libatomic.so.1' "$tmp/err" && none "$tmp/out" || fail "libatomic: exit $rc: $(cat "$tmp/err")"
needs libm.so.6 libdl.so.2 libpthread.so.0 libc.so.6 ld-linux-aarch64.so.1
ok "a program that is not aarch64, gives another version or needs another library is never put in OUT (exit 1)"

: > "$tmp/calls"; run --native "$tmp/out"
[ "$rc" -eq 0 ] || fail "native build: exit $rc: $(cat "$tmp/err")"
[ -x "$tmp/out/varanny" ] && [ -s "$tmp/out.varanny.stamp" ] || fail "no program or no stamp"
[ "$(ls -A "$tmp/out")" = varanny ] || fail "OUT holds more than varanny: $(ls -A "$tmp/out")"
grep -q -x "git -C .* fetch -q --depth 1 https://example.invalid/varanny.git $commit" "$tmp/calls" || fail "not a shallow fetch of the commit: $(calls)"
grep -q -x 'go build -trimpath -ldflags -X main.version=9.8.7 -o varanny \. \[CGO_ENABLED=1 GOTOOLCHAIN=local GOFLAGS=-mod=readonly\]' "$tmp/calls" || fail "the build: $(calls)"
[ "$(tail -n 1 "$tmp/calls")" = 'sync stamp=none program=there' ] || fail "the program is not synced before the stamp is written: $(calls)"
ok "--native fetches the one commit, builds it with its version, and puts only the program in OUT, the stamp beside it"

: > "$tmp/calls"
for a in --native --check ''; do
  run $a "$tmp/out"
  [ "$rc" -eq 0 ] && grep -q 'up to date' "$tmp/stdout" || fail "second run '$a': exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
done
[ ! -s "$tmp/calls" ] || fail "something ran with a current stamp: $(calls)"
ok "with the stamp of these files, and the program there, nothing runs"
for text in '' 'half a program that is no ELF file'; do
  mv "$tmp/out/varanny" "$tmp/whole"; printf '%s' "$text" > "$tmp/out/varanny"; chmod 755 "$tmp/out/varanny"
  run --check "$tmp/out"; [ "$rc" -eq 3 ] || fail "a damaged varanny ('$text') with a current stamp: exit $rc, not 3"
  mv "$tmp/whole" "$tmp/out/varanny"
done
ok "an empty or damaged varanny is not up to date, whatever the stamp says"

for f in deploy/varanny.source scripts/build-varanny.sh deploy/build-images.conf go.mod; do
  printf '# changed\n' >> "$tree/$f"; : > "$tmp/calls"
  run --check "$tmp/out"
  [ "$rc" -eq 3 ] && [ -x "$tmp/out/varanny" ] && [ ! -s "$tmp/calls" ] || fail "a changed $f: --check: exit $rc, or it did something"
  run --native "$tmp/out"
  [ "$rc" -eq 0 ] && grep -q '^go build' "$tmp/calls" || fail "a changed $f did not build again: exit $rc: $(calls)"
done
rm "$tmp/out/varanny"; : > "$tmp/calls"; run --native "$tmp/out"
[ "$rc" -eq 0 ] && grep -q '^go build' "$tmp/calls" || fail "a missing program did not build again"
ok "a changed pin, script, images file or go.mod, or a missing program, builds again; --check only says so (exit 3)"

printf '# changed again\n' >> "$tree/go.mod"; : > "$tmp/go-fails"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q 'compile error here' "$tmp/err" || fail "a build that fails: exit $rc: $(cat "$tmp/err")"
none "$tmp/out" || fail "a build that fails left the program or stamp of the one before"
rm "$tmp/go-fails"
ok "a build that fails shows its output and leaves no program (exit 1)"

printf 'module x\n\ngo 1.99.0\n\ntoolchain go1.99.2\n' > "$tree/go.mod"; : > "$tmp/calls"
run --native "$tmp/out"
[ "$rc" -eq 1 ] && grep -q 'go1.99.2' "$tmp/err" && grep -q 'go1.99.1' "$tmp/err" || fail "another Go: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/calls" ] || fail "another Go: something ran: $(calls)"
echo go1.99.2 > "$tmp/goversion"; mv "$tmp/bin/go" "$tmp/other-go"
GO="$tmp/other-go" run --native "$tmp/out"
[ "$rc" -eq 0 ] || fail "the toolchain line's Go, named by GO: exit $rc: $(cat "$tmp/err")"
mv "$tmp/other-go" "$tmp/bin/go"
ok "a Go that is not go.mod's toolchain line's is refused, naming both (exit 1); GO names the Go program"

BUILD_JOBS=1 run --native "$tmp/outj"
[ "$rc" -eq 0 ] && grep -q '^go build -p 1 ' "$tmp/calls" || fail "BUILD_JOBS=1: exit $rc: $(calls)"
: > "$tmp/calls"
BUILD_JOBS=2 run "$tmp/outd"
[ "$rc" -eq 0 ] || fail "docker build: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^docker run ' "$tmp/calls")" -eq 1 ] || fail "docker did not run once: $(calls)"
for a in '--platform linux/arm64' "$tree/scripts:/scripts:ro" "$tree/deploy/build-images.conf:/build-images.conf:ro" "$tree/go.mod:/go.mod:ro" \
  "$tree/deploy/varanny.source:/varanny.source:ro" "$tmp/outd:/out" '-e BUILD_JOBS' '-e BUILD_IMAGES=/build-images.conf' "$image"; do
  grep -q -F -e " $a " "$tmp/calls" || fail "docker is not given '$a': $(calls)"
done
[ -x "$tmp/outd/varanny" ] && [ -s "$tmp/outd.varanny.stamp" ] || fail "docker build: no program or no stamp"
ok "without --native it is built in the golang image of build-images.conf; BUILD_JOBS sets go's jobs, there too"

program 076 9.8.7 > "$tmp/built"; run "$tmp/outx"
[ "$rc" -eq 1 ] && none "$tmp/outx" || fail "x86-64 from docker: exit $rc, or something kept"
program 267 9.8.7 > "$tmp/built"
ok "a container that leaves a program that is not aarch64 is refused (exit 1), nothing kept"

echo x86_64 > "$tmp/machine"; : > "$tmp/calls"
run --native "$tmp/outn"
[ "$rc" -eq 1 ] && grep -q x86_64 "$tmp/err" && [ ! -s "$tmp/calls" ] || fail "--native on x86_64: exit $rc: $(cat "$tmp/err") $(calls)"
ok "--native on another machine type exits 1 naming it, building nothing"

echo aarch64 > "$tmp/machine"; fresh; program 267 9.8.7 > "$tmp/built"; : > "$tmp/calls"
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
run
[ "$rc" -eq 0 ] || fail "without --target and OUT: exit $rc: $(cat "$tmp/err")"
cat > "$tmp/want" <<EOT
docker run --rm --platform linux/arm64 -v $tree/scripts:/scripts:ro -v $tree/go.mod:/go.mod:ro -v $tree/deploy/varanny.source:/varanny.source:ro -v $tree/deploy/build-images.conf:/build-images.conf:ro -v $tree/bin/linux-arm64:/out -e VARANNY_SOURCE=/varanny.source -e BUILD_IMAGES=/build-images.conf -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) -e BUILD_JOBS $image bash -c 
      set -euo pipefail
      bash /scripts/build-varanny.sh --native /out
      chown "\$HOST_UID:\$HOST_GID" /out/varanny
EOT
grep -v '^sync' "$tmp/calls" | diff "$tmp/want" - >"$tmp/diff" || fail "the docker command changed: $(cat "$tmp/diff")"
want=$(cd "$tree" && cat deploy/varanny.source scripts/build-varanny.sh deploy/build-images.conf go.mod | sha256 | cut -d' ' -f1)
[ -x "$tree/bin/linux-arm64/varanny" ] && [ "$(cat "$tree/bin/linux-arm64.varanny.stamp")" = "$want" ] || fail "without --target: the output folder or the stamp changed"
ok "without --target the docker command, the output folder and the stamp are as they were"

# --target. The pretend Go archive has a go/bin with this test's fakes in it:
# on the Mac the script has only that folder and the system's on PATH.
mkdir -p "$tree/packaging/common" "$tmp/dl" "$tmp/src/go/bin"
cp "$here/../packaging/common/fetch-source.sh" "$here/../packaging/common/targets.sh" "$tree/packaging/common/"
# Apple's tools: xcrun names a pretend compiler and SDK. clang answers what
# $tmp/clang-says has; a build's record of commands is $tmp/trace.
mkdir -p "$tmp/xcode/MacOSX.sdk"
cat > "$tmp/bin/xcrun" <<EOT
#!/bin/sh
[ "\$1" = -f ] && echo "$tmp/xcode/\$2" || echo "$tmp/xcode/MacOSX.sdk"
EOT
printf '#!/bin/sh\ncat "%s"\n' "$tmp/clang-says" > "$tmp/xcode/clang"
chmod +x "$tmp/bin/xcrun" "$tmp/xcode/clang"
printf '%s\n' 'search starts here:' "$tmp/xcode/MacOSX.sdk/usr/local/include" 'Library search paths:' > "$tmp/clang-says"
echo '"clang" "-I/sdk/MacOSX.sdk/usr/local/include"' > "$tmp/trace"
export PACKAGE_DOWNLOADS="$tmp/dl"
ubuntu=ubuntu:22.04@sha256:$(printf 'cd%.0s' $(seq 32))
echo "UBUNTU=$ubuntu" >> "$tree/deploy/build-images.conf"
run; [ "$rc" -eq 0 ] || fail "setup, the card's: exit $rc: $(cat "$tmp/err")"
fake uname <<EOT
#!/bin/sh
case "\$1" in -m) cat "$tmp/machine" ;; *) cat "$tmp/system" ;; esac
EOT
fake lipo <<EOT
#!/bin/sh
grep -q MACHO "\$2" && echo arm64
EOT
fake otool <<EOT
#!/bin/sh
echo "\$2:"; cat "$tmp/otool"
EOT
fake patch <<EOT
#!/bin/sh
echo "patch \$* in \${PWD##*/}" >> "$tmp/calls"
EOT
cp "$tmp/bin/go" "$tmp/real-go"
{ sed 1q "$tmp/real-go"; echo "env > \"$tmp/env\""; echo "[ -z \"\$CC_PRINT_OPTIONS_FILE\" ] || cat \"$tmp/trace\" > \"\$CC_PRINT_OPTIONS_FILE\""; sed 1d "$tmp/real-go"; } > "$tmp/src/go/bin/go"
cp "$tmp/bin/git" "$tmp/bin/lipo" "$tmp/bin/otool" "$tmp/bin/patch" "$tmp/src/go/bin/"; chmod +x "$tmp/src/go/bin"/*
for t in linux-arm64 linux-amd64 darwin-arm64; do
  tar -czf "$tmp/dl/go-$t.tar.gz" -C "$tmp/src" go
  echo "go-$t 1.99.1 https://example.invalid/go-$t.tar.gz $(sha256 < "$tmp/dl/go-$t.tar.gz" | cut -d' ' -f1)"
done > "$tree/packaging/common/sources.conf"
echo Linux > "$tmp/system"; echo go1.99.1 > "$tmp/goversion"
export VARANNY_MAC_PATCH="$tmp/none.patch"
pk="$tree/bin/packages"

: > "$tmp/calls"
for t in linux-riscv64 '' linux darwin-amd64 ../x; do
  for m in '' --native --check; do
    run --target "$t" $m "$tmp/out-t"; [ "$rc" -eq 2 ] || fail "--target '$t' $m: exit $rc, not 2"
  done
done
run --target; [ "$rc" -eq 2 ] || fail "--target alone: exit $rc, not 2"
run --target linux-arm64 "$tmp/out-t" more; [ "$rc" -eq 2 ] || fail "--target with an extra argument: exit $rc, not 2"
[ ! -s "$tmp/calls" ] && [ ! -e "$tmp/out-t" ] && [ ! -e "$pk" ] || fail "something ran for an unknown target: $(calls)"
ok "an unknown target is exit 2, nothing run"

program 076 9.8.7 > "$tmp/built"; run --target linux-amd64
[ "$rc" -eq 0 ] || fail "--target linux-amd64: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^docker run ' "$tmp/calls")" -eq 1 ] || fail "docker did not run once: $(calls)"
for a in '--platform linux/amd64' "$ubuntu" "$tree/packaging/common:/packaging/common:ro" \
  "$tmp/dl/go-linux-amd64.tar.gz:/downloads/go-linux-amd64.tar.gz:ro" '-e PACKAGE_DOWNLOADS=/downloads' "$pk/linux-amd64/bin:/out"; do
  grep -q -F -e " $a " "$tmp/calls" || fail "docker is not given '$a': $(calls)"
done
grep -q 'build-varanny.sh --target linux-amd64 --native /out' "$tmp/calls" || fail "the container's own call: $(calls)"
[ -x "$pk/linux-amd64/bin/varanny" ] && [ -s "$pk/linux-amd64/bin.varanny.stamp" ] || fail "no program or no stamp in bin/packages"
run --target linux-amd64 --check; [ "$rc" -eq 0 ] || fail "--check of it: exit $rc, not 0"
: > "$tmp/calls"; program 267 9.8.7 > "$tmp/built"; run --target linux-arm64
[ "$rc" -eq 0 ] && grep -q -e " --platform linux/arm64 .* $ubuntu " "$tmp/calls" && [ -x "$pk/linux-arm64/bin/varanny" ] || fail "--target linux-arm64: exit $rc: $(calls)"
ok "--target linux-amd64 builds in the UBUNTU image for linux/amd64"

run --target linux-amd64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "arm64 from the container for amd64: exit $rc, or something kept"
program 076 9.8.7 > "$tmp/built"; run --target linux-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "amd64 from the container for arm64: exit $rc, or something kept"
echo x86_64 > "$tmp/machine"; needs libc.so.6 ld-linux-x86-64.so.2; run --target linux-amd64 --native "$tmp/natv"
[ "$rc" -eq 0 ] && [ -x "$tmp/natv/varanny" ] || fail "--target linux-amd64 --native: exit $rc: $(cat "$tmp/err")"
program 267 9.8.7 > "$tmp/built"; run --target linux-amd64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "--native made arm64 for amd64: exit $rc, or something kept"
program 076 9.8.7 > "$tmp/built"; needs libc.so.6 ld-linux-aarch64.so.1; run --target linux-amd64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "amd64 with arm64's ld-linux: exit $rc, or something kept"
run --target linux-arm64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q x86_64 "$tmp/err" && none "$tmp/wrong" || fail "--target linux-arm64 --native on x86_64: exit $rc: $(cat "$tmp/err")"
ok "a program for the wrong machine never reaches OUT"

cp -R "$pk/linux-arm64/bin" "$tmp/mixed"
cp "$pk/linux-arm64/bin.varanny.stamp" "$tmp/mixed.varanny.stamp"
run --target linux-arm64 --check "$tmp/mixed"; [ "$rc" -eq 0 ] || fail "setup: exit $rc"
for t in linux-amd64 ''; do
  run ${t:+--target "$t"} --check "$tmp/mixed"; [ "$rc" -eq 3 ] || fail "linux-arm64's output for '$t': exit $rc, not 3"
done
cp "$tree/bin/linux-arm64.varanny.stamp" "$tmp/mixed.varanny.stamp"
run --target linux-arm64 --check "$tmp/mixed"; [ "$rc" -eq 3 ] || fail "the card's output for linux-arm64: exit $rc, not 3"
ok "an output of another target is not up to date"

# bash 3.2, macOS's own, ends a script that has a trap on EXIT and stops for an
# unset name with exit 0, if the trap does not see to it. BASH_ENV puts a
# function in the script in place of a program it runs; it reads such a name.
shells=(bash)
case "$(/bin/bash -c 'echo "$BASH_VERSION"' 2>/dev/null)" in
  3.2.*) shells+=(/bin/bash) ;;
  *) echo "skipped: bash 3.2, which is not /bin/bash on this system" ;;
esac
# stopped <program> <args...>: the script by $shell, stopped at that program.
stopped() {
  echo "$1() { echo \"\$never_set\"; }" > "$tmp/stop"; shift
  BASH_ENV="$tmp/stop" "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  grep -q 'never_set: unbound variable' "$tmp/err" || fail "setup: $shell did not stop for the unset name: exit $rc: $(cat "$tmp/err")"
}
echo aarch64 > "$tmp/machine"; program 267 9.8.7 > "$tmp/built"; needs libc.so.6 ld-linux-aarch64.so.1
for shell in "${shells[@]}"; do
  for t in '' linux-arm64; do
    rm -rf "$tmp/stop-dir"*; d="$tmp/stop-dir"
    stopped install ${t:+--target $t} --native "$d"
    [ "$rc" -eq 1 ] && none "$d" || fail "an unset name, '$t' by $shell: exit $rc, not 1, or something kept: $(ls -A "$d")"
    stopped sync ${t:+--target $t} "$d"
    [ "$rc" -eq 1 ] && [ ! -e "$d.varanny.stamp" ] || fail "an unset name after the container, '$t' by $shell: exit $rc, not 1, or a stamp"
    for m in --native ''; do
      rm -rf "$d" "$d.varanny.stamp"
      "$shell" "$script" ${t:+--target $t} --check "$d" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
      [ "$rc" -eq 3 ] || fail "--check of nothing, '$t' by $shell: exit $rc, not 3"
      "$shell" "$script" ${t:+--target $t} $m "$d" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
      [ "$rc" -eq 0 ] && grep -q ' built$' "$tmp/stdout" || fail "a build, '$t' $m by $shell: exit $rc: $(cat "$tmp/err")"
      for c in --check "$m"; do
        "$shell" "$script" ${t:+--target $t} $c "$d" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
        [ "$rc" -eq 0 ] && grep -q 'up to date$' "$tmp/stdout" || fail "a second run, '$t' $c by $shell: exit $rc: $(cat "$tmp/err")"
      done
    done
  done
  "$shell" "$script" --target nothere "$tmp/none" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "an unknown target by $shell: exit $rc, not 2"
done
ok "a script that stops for an unset name is exit 1 with no stamp, by ${shells[*]}; the other exit codes are as they are"

echo Darwin > "$tmp/system"; echo arm64 > "$tmp/machine"; : > "$tmp/calls"
for m in '' --native --check; do
  run --target darwin-arm64 $m
  [ "$rc" -eq 3 ] && [ ! -e "$pk/darwin-arm64" ] || fail "without the patch, '$m': exit $rc, not 3, or OUT was made"
  [ "$m" = --check ] || grep -q 'not yet' "$tmp/err" || fail "without the patch: $(cat "$tmp/err")"
done
[ ! -s "$tmp/calls" ] || fail "without the patch something ran: $(calls)"
ok "darwin-arm64 without the Mac patch says not yet, exit 3"

# With it. The program is a script that says MACHO, which is lipo's answer here.
echo "a patch" > "$tmp/mac.patch"; export VARANNY_MAC_PATCH="$tmp/mac.patch"
{ program 267 9.8.7; echo '# MACHO'; } > "$tmp/built"
printf '\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n\t/System/Library/Frameworks/CoreAudio.framework/Versions/A/CoreAudio (x)\n' > "$tmp/otool"
CGO_CFLAGS=-I/opt/homebrew/include run --target darwin-arm64
[ "$rc" -eq 0 ] && [ -x "$pk/darwin-arm64/bin/varanny" ] || fail "darwin-arm64: exit $rc: $(cat "$tmp/err")"
grep -q -x "patch -p1 .*$tmp/mac.patch in varanny" "$tmp/calls" || fail "the patch is not applied at the top of the source: $(calls)"
grep -q -e '^go build .*-ldflags -checklinkname=0 -X main.version=9.8.7 ' "$tmp/calls" || fail "the Mac's build: $(calls)"
grep -q '^docker' "$tmp/calls" && fail "docker ran for the Mac: $(calls)"
grep -q -x MACOSX_DEPLOYMENT_TARGET=13.0 "$tmp/env" || fail "no MACOSX_DEPLOYMENT_TARGET: $(cat "$tmp/env")"
grep -E "homebrew|/usr/local|$tmp/bin" "$tmp/env" >"$tmp/leak" && fail "the Mac's build was given: $(cat "$tmp/leak")"
for v in "SDKROOT=$tmp/xcode/MacOSX.sdk" "CC=$tmp/xcode/clang" "CXX=$tmp/xcode/clang++"; do
  grep -q -x "$v" "$tmp/env" || fail "no $v: $(cat "$tmp/env")"
done
run --target darwin-arm64 --check; [ "$rc" -eq 0 ] || fail "--check of the Mac's: exit $rc, not 0"
cp "$tmp/trace" "$tmp/good-trace"; echo '"ld" "-L/usr/local/lib"' >> "$tmp/trace"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q /usr/local/lib "$tmp/err" && none "$tmp/wrong" || fail "a build that looked in /usr/local: exit $rc: $(cat "$tmp/err")"
mv "$tmp/good-trace" "$tmp/trace"
# broken <tool> <words>: one in the compiler's folder, before the system's, that
# exits 2 when its arguments have those words and is the system's else.
broken() {
  printf '#!/bin/sh\ncase "$*" in *"%s"*) echo "%s is broken" >&2; exit 2 ;; esac\nexec "%s" "$@"\n' "$2" "$1" "$(command -v "$1")" > "$tmp/xcode/$1"
  chmod +x "$tmp/xcode/$1"
}
for t in 'sed cc-options' 'grep opt/homebrew'; do
  broken $t; run --target darwin-arm64 "$tmp/wrong"; rm "$tmp/xcode/${t%% *}"
  [ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "a check whose ${t%% *} fails: exit $rc, not 1, or something kept: $(cat "$tmp/err")"
  grep -q "build-varanny: .*${t%% *} " "$tmp/err" || fail "a check whose ${t%% *} fails does not say so: $(cat "$tmp/err")"
done
printf '\t/opt/homebrew/lib/libx.dylib (x)\n' >> "$tmp/otool"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q /opt/homebrew/lib/libx.dylib "$tmp/err" && none "$tmp/wrong" || fail "a library of Homebrew: exit $rc: $(cat "$tmp/err")"
sed 1d "$tmp/otool" > "$tmp/otool2"; sed '$d' "$tmp/otool2" > "$tmp/otool"
program 267 9.8.7 > "$tmp/built"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "a program that is not Mach-O arm64: exit $rc, or something kept"
echo Linux > "$tmp/system"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "darwin-arm64 on Linux: exit $rc, not 1"
ok "darwin-arm64 is built here with the patch and nothing of Homebrew, links only the system's libraries, and only on a Mac"

echo changed >> "$tmp/mac.patch"
run --target darwin-arm64 --check; [ "$rc" -eq 3 ] || fail "a changed patch: exit $rc, not 3"
run --target linux-arm64 --check; [ "$rc" -eq 0 ] || fail "a changed patch, linux-arm64: exit $rc, not 0"
run --check; [ "$rc" -eq 0 ] || fail "a changed patch, the card's: exit $rc, not 0"
[ "$(cat "$tree/bin/linux-arm64.varanny.stamp")" = "$(cd "$tree" && cat deploy/varanny.source scripts/build-varanny.sh deploy/build-images.conf go.mod | sha256 | cut -d' ' -f1)" ] || fail "the card's stamp is another"
ok "the Mac patch does not change the card's stamp"

sed 's/ 1.99.1 / 1.99.2 /' "$tree/packaging/common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$tree/packaging/common/sources.conf"
run --target linux-arm64 --check; [ "$rc" -eq 2 ] || fail "another Go in sources.conf: exit $rc, not 2"
run --check; [ "$rc" -eq 0 ] || fail "another Go in sources.conf, the card's: exit $rc, not 0"
ok "a sources.conf whose Go is not go.mod's is refused with --target (exit 2), and is nothing to the card's build"

echo "all build-varanny tests passed"
