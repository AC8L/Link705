#!/usr/bin/env bash
# Tests for build-xara.sh: the archives are checked against SHA256SUMS before
# docker runs; docker runs the Debian 13 arm64 image and leaves OUT/xara
# executable; an unchanged stamp means nothing runs again, a changed SHA256SUMS
# script or image (DEBIAN of deploy/build-images.conf) builds again; --native with a current stamp runs nothing. The
# patches of third_party/xara/patches (the drive patch for the QMX+) are
# checked against SHA256SUMS too, and --native applies them in name order
# before the build. No test builds anything: docker is a fake that writes
# OUT/xara, and patch, cargo, strip and tar are fakes for --native.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$here/build-xara.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/build-xara.sh is missing"

mkdir -p "$tmp/bin"
elf_arm() { printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\267\000'; }
elf_x86() { printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\076\000'; }
elf_arm > "$tmp/built"
cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a in "\$@"; do
  case "\$a" in *:/out) d=\${a%:/out}; cp "$tmp/built" "\$d/xara"; chmod 755 "\$d/xara";; esac
done
EOT
chmod +x "$tmp/bin/docker"
cat > "$tmp/bin/sync" <<EOT
#!/bin/sh
echo "sync stamp=\$([ -e "$tmp/out.xara.stamp" ] && echo there || echo none) program=\$([ -s "$tmp/out/xara" ] && echo there || echo none)" >> "$tmp/syncs"
EOT
chmod +x "$tmp/bin/sync"
export PATH="$tmp/bin:$PATH"
: > "$tmp/calls"
ncalls() { grep -c '^docker ' "$tmp/calls" || true; }

images="$tmp/build-images.conf"
debian=debian:trixie@sha256:$(printf '1%.0s' $(seq 64))
echo "DEBIAN=$debian" > "$images"
export BUILD_IMAGES="$images"

vend="$tmp/sources"; mkdir -p "$vend"
cp -R "$repo/third_party/xara/." "$vend/"
out="$tmp/out"
drive_patch=patches/xara-1.3.0-drive-max.patch
[ -f "$vend/$drive_patch" ] || fail "third_party/xara/$drive_patch is missing"
grep -q "^[0-9a-f]\{64\}  $drive_patch\$" "$vend/SHA256SUMS" || fail "$drive_patch is not in SHA256SUMS"
ok "the drive patch for the QMX+ is kept with the archives and listed in SHA256SUMS"

bash "$script" "$out" extra >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 2 ] || fail "a third argument gave exit $rc, not 2"
[ "$(ncalls)" -eq 0 ] || fail "docker ran for a refused call"
ok "refuses an extra argument (exit 2)"

echo "DEBIAN=debian:trixie" > "$tmp/bad.images"
BUILD_IMAGES="$tmp/bad.images" bash "$script" "$out" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 2 ] && [ "$(ncalls)" -eq 0 ] || fail "an image without a digest gave exit $rc, not 2, or docker ran"
ok "refuses an image without a digest (exit 2)"

for a in xara-1.3.0.tar.gz xara-1.3.0-vendor.tar.xz; do
  bad="$tmp/bad-$a"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; printf 'x' >> "$bad/$a"
  XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 1 ] || fail "altered $a gave exit $rc, not 1"
  grep -q "$a does not match" "$tmp/err" || fail "altered $a: message is: $(cat "$tmp/err")"
done
[ "$(ncalls)" -eq 0 ] || fail "docker ran for an altered archive"
[ ! -e "$tmp/out-bad/xara" ] || fail "a program was left after an altered archive"
ok "an altered archive exits 1 with 'does not match' before docker runs"

# The patches are checked as the archives are: altered, not listed, or listed
# and not there.
bad="$tmp/bad-altered-patch"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; printf 'x' >> "$bad/$drive_patch"
XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "an altered patch gave exit $rc, not 1"
grep -q "$drive_patch does not match" "$tmp/err" || fail "altered patch: message is: $(cat "$tmp/err")"
bad="$tmp/bad-unlisted-patch"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; echo "not listed" > "$bad/patches/xara-1.3.0-other.patch"
XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "a patch that is not in SHA256SUMS gave exit $rc, not 1"
grep -q "patches/xara-1.3.0-other.patch does not match" "$tmp/err" || fail "unlisted patch: message is: $(cat "$tmp/err")"
bad="$tmp/bad-missing-patch"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; rm "$bad/$drive_patch"
XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "a listed patch that is not there gave exit $rc, not 1"
grep -q "$drive_patch is missing" "$tmp/err" || fail "missing patch: message is: $(cat "$tmp/err")"
[ "$(ncalls)" -eq 0 ] || fail "docker ran for a bad patch"
[ ! -e "$tmp/out-bad/xara" ] || fail "a program was left after a bad patch"
ok "a patch that is altered, not in SHA256SUMS, or listed and missing exits 1 before docker runs"

XARA_SOURCES="$vend" bash "$script" "$out" >/dev/null 2>"$tmp/err" || fail "build failed: $(cat "$tmp/err")"
[ "$(ncalls)" -eq 1 ] || fail "docker ran $(ncalls) times, not once"
grep -q -e '--platform linux/arm64' "$tmp/calls" || fail "no --platform linux/arm64: $(cat "$tmp/calls")"
grep -q " $debian " "$tmp/calls" || fail "the image is not the pinned one: $(cat "$tmp/calls")"
grep -q -e "$images:/build-images.conf:ro" "$tmp/calls" || fail "the pins of the images are not mounted read-only"
grep -q ":/sources:ro" "$tmp/calls" || fail "sources are not mounted read-only"
grep -q ":/scripts:ro" "$tmp/calls" || fail "the scripts are not mounted read-only"
grep -q -e "$out:/out" "$tmp/calls" || fail "OUT is not mounted at /out"
grep -q 'apt-get install .* patch ' "$tmp/calls" || fail "the container is not given the patch program: $(cat "$tmp/calls")"
[ -x "$out/xara" ] || fail "OUT/xara is not executable"
[ -s "$out.xara.stamp" ] || fail "<OUT>.xara.stamp is missing"
[ "$(cat "$tmp/syncs")" = 'sync stamp=none program=there' ] || fail "the program is not synced before the stamp is written: $(cat "$tmp/syncs")"
ok "runs docker (linux/arm64, the pinned Debian image) and leaves OUT/xara executable with a stamp beside it"

XARA_SOURCES="$vend" bash "$script" "$out" >"$tmp/stdout" 2>&1 || fail "second run failed"
[ "$(ncalls)" -eq 1 ] || fail "docker ran again with an unchanged stamp"
grep -q "up to date" "$tmp/stdout" || fail "no 'up to date': $(cat "$tmp/stdout")"
ok "a second run with an unchanged stamp runs nothing"

XARA_SOURCES="$vend" bash "$script" --native "$out" >"$tmp/stdout" 2>&1 || fail "--native run failed: $(cat "$tmp/stdout")"
[ "$(ncalls)" -eq 1 ] || fail "--native with a current stamp ran docker"
grep -q "up to date" "$tmp/stdout" || fail "--native: no 'up to date'"
ok "--native with a current stamp runs nothing"

XARA_SOURCES="$vend" bash "$script" --check "$out" >/dev/null 2>&1 || fail "--check with a current stamp: exit $?, not 0"
for text in '' 'half a program that is no ELF file'; do
  mv "$out/xara" "$tmp/whole"; printf '%s' "$text" > "$out/xara"; chmod 755 "$out/xara"
  XARA_SOURCES="$vend" bash "$script" --check "$out" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 3 ] || fail "a damaged xara ('$text') with a current stamp: exit $rc, not 3"
  mv "$tmp/whole" "$out/xara"
done
ok "an empty or damaged xara is not up to date, whatever the stamp says"
echo "# a different SUMS file" >> "$vend/SHA256SUMS"
: > "$tmp/syncs"
XARA_SOURCES="$vend" bash "$script" --check "$out" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 3 ] || fail "--check with an old stamp: exit $rc, not 3"
[ "$(ncalls)" -eq 1 ] && [ -x "$out/xara" ] || fail "--check built or removed something"
ok "--check says whether OUT/xara is up to date (exit 0 or 3), and builds and removes nothing"

XARA_SOURCES="$vend" bash "$script" "$out" >/dev/null 2>&1 || fail "run after a changed SHA256SUMS failed"
[ "$(ncalls)" -eq 2 ] || fail "a changed SHA256SUMS did not build again"
grep -q 'stamp=none' "$tmp/syncs" || fail "the old stamp was still there while xara was built again: $(cat "$tmp/syncs")"
ok "a changed SHA256SUMS builds again, the old stamp removed first"

cp "$here/pinned-image.sh" "$tmp/"; cp "$script" "$tmp/build-xara.sh"; echo "# changed" >> "$tmp/build-xara.sh"
XARA_SOURCES="$vend" bash "$tmp/build-xara.sh" "$out" >/dev/null 2>&1 || fail "run with a changed script failed"
[ "$(ncalls)" -eq 3 ] || fail "a changed script did not build again"
ok "a changed script builds again"

echo "DEBIAN=${debian%?}2" > "$images"
XARA_SOURCES="$vend" bash "$script" "$out" >/dev/null 2>&1 || fail "run with a changed image failed"
[ "$(ncalls)" -eq 4 ] && grep -q " ${debian%?}2 " "$tmp/calls" || fail "a changed image did not build again"
ok "a changed image builds again"

[ ! -e "$out/xara.stamp" ] && [ "$(ls "$out")" = xara ] || fail "OUT holds more than xara: $(ls "$out")"
ok "the stamp is beside OUT, not in it"

# A program for another machine is never left in OUT (docker mode).
elf_x86 > "$tmp/built"; rm -rf "$tmp/outx"
XARA_SOURCES="$vend" bash "$script" "$tmp/outx" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "an x86-64 program from docker gave exit $rc, not 1"
[ ! -e "$tmp/outx/xara" ] || fail "an x86-64 program was left in OUT"
[ ! -e "$tmp/outx.xara.stamp" ] || fail "a stamp was written for a wrong program"
ok "docker mode: a program that is not aarch64 is removed and refused (exit 1)"

# --native: refused on another machine type, before any build work.
cat > "$tmp/bin/uname" <<EOT
#!/bin/sh
cat "$tmp/machine"
EOT
chmod +x "$tmp/bin/uname"
for t in cargo strip; do printf '#!/bin/sh\n%s\n' "$([ $t = cargo ] && echo 'echo cargo >> "'"$tmp"'/native-log"; echo "cargo $*" >> "'"$tmp"'/cargo-args"; mkdir -p target/release && cp "'"$tmp"'/built" target/release/xara' || echo :)" > "$tmp/bin/$t"; chmod +x "$tmp/bin/$t"; done
# patch: a fake that records its arguments and whether it was run where xara/
# is, and fails when $tmp/patch-fails exists.
cat > "$tmp/bin/patch" <<EOT
#!/bin/sh
echo "patch \$* xara-here=\$([ -d xara ] && echo yes || echo no)" >> "$tmp/native-log"
[ ! -e "$tmp/patch-fails" ]
EOT
chmod +x "$tmp/bin/patch"
cat > "$tmp/bin/tar" <<EOT
#!/bin/sh
while [ \$# -gt 0 ]; do [ "\$1" = -C ] && mkdir -p "\$2/xara"; shift; done
EOT
chmod +x "$tmp/bin/tar"
echo x86_64 > "$tmp/machine"; elf_arm > "$tmp/built"; rm -rf "$tmp/outn"
XARA_SOURCES="$vend" bash "$script" --native "$tmp/outn" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "--native on x86_64 gave exit $rc, not 1"
grep -q 'x86_64' "$tmp/err" || fail "the machine type is not named: $(cat "$tmp/err")"
[ ! -e "$tmp/outn/xara" ] || fail "--native on x86_64 left a program"
ok "--native on another machine type exits 1 naming it, building nothing"

echo aarch64 > "$tmp/machine"; elf_x86 > "$tmp/built"
XARA_SOURCES="$vend" bash "$script" --native "$tmp/outn" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$tmp/outn/xara" ] || fail "--native put an x86-64 program in OUT (exit $rc)"
elf_arm > "$tmp/built"
XARA_SOURCES="$vend" bash "$script" --native "$tmp/outn" >/dev/null 2>"$tmp/err" || fail "--native on aarch64 failed: $(cat "$tmp/err")"
[ -x "$tmp/outn/xara" ] || fail "--native did not install xara"
ok "--native installs an aarch64 program and refuses another"

# --native: every patch, in name order, with patch -p1 where xara/ was
# unpacked, before cargo; a patch that does not apply stops the build.
two="$tmp/two-patches"; mkdir -p "$two"; cp -R "$repo/third_party/xara/." "$two/"
echo "an earlier patch" > "$two/patches/xara-1.3.0-aaa.patch"
(cd "$two" && shasum -a 256 patches/xara-1.3.0-aaa.patch >> SHA256SUMS)
: > "$tmp/native-log"; rm -rf "$tmp/outp"
XARA_SOURCES="$two" bash "$script" --native "$tmp/outp" >/dev/null 2>"$tmp/err" || fail "--native with two patches failed: $(cat "$tmp/err")"
[ "$(wc -l < "$tmp/native-log" | tr -d ' ')" -eq 3 ] || fail "--native ran: $(cat "$tmp/native-log")"
sed -n 1p "$tmp/native-log" | grep -q "^patch -p1 .*$two/patches/xara-1.3.0-aaa.patch xara-here=yes\$" || fail "first patch: $(cat "$tmp/native-log")"
sed -n 2p "$tmp/native-log" | grep -q "^patch -p1 .*$two/$drive_patch xara-here=yes\$" || fail "second patch: $(cat "$tmp/native-log")"
[ "$(sed -n 3p "$tmp/native-log")" = cargo ] || fail "cargo did not come after the patches: $(cat "$tmp/native-log")"
ok "--native applies every patch in name order (patch -p1, where xara/ is) before the build"

: > "$tmp/native-log"; : > "$tmp/patch-fails"; rm -rf "$tmp/outp" "$tmp/outp.xara.stamp"
XARA_SOURCES="$two" bash "$script" --native "$tmp/outp" >/dev/null 2>"$tmp/err"; rc=$?
rm -f "$tmp/patch-fails"
[ "$rc" -eq 1 ] || fail "a patch that does not apply gave exit $rc, not 1"
grep -q 'xara-1.3.0-aaa.patch does not apply' "$tmp/err" || fail "failed patch: message is: $(cat "$tmp/err")"
grep -q cargo "$tmp/native-log" && fail "cargo ran after a patch that did not apply"
[ ! -e "$tmp/outp/xara" ] && [ ! -e "$tmp/outp.xara.stamp" ] || fail "a program or stamp was left after a patch that did not apply"
ok "--native: a patch that does not apply exits 1, building nothing"

# Without --target the build is in a folder of mktemp's, removed at the end.
# Functions note what mktemp was asked and gave, where cargo ran, and what of
# its environment changes how it builds.
cat > "$tmp/notes" <<EOT
mktemp() { local d; d=\$(command mktemp "\$@") && echo "mktemp \$* \$d" >> "$tmp/folders" && echo "\$d"; }
cargo() { echo "cargo in \$PWD" >> "$tmp/folders"; env | grep -E '^(RUSTFLAGS|CARGO_[A-Za-z0-9_]*)=' > "$tmp/cargo-env" || true; command cargo "\$@"; }
EOT
: > "$tmp/folders"
(for v in $(env | sed -n -e 's/^\(RUSTFLAGS\)=.*/\1/p' -e 's/^\(CARGO_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
  XARA_BUILD="$tmp/not-this" XARA_SOURCES="$vend" BASH_ENV="$tmp/notes" bash "$script" --native "$tmp/outm") >/dev/null 2>"$tmp/err" || fail "--native: $(cat "$tmp/err")"
d=$(sed -n 's/^mktemp -d //p' "$tmp/folders")
[ -n "$d" ] && [ ! -e "$d" ] && [ ! -e "$tmp/not-this" ] || fail "--native without --target: the folder is '$d', or was left"
printf 'mktemp -d %s\ncargo in %s/xara\n' "$d" "$d" | diff - "$tmp/folders" >"$tmp/diff" || fail "--native without --target builds elsewhere: $(cat "$tmp/diff")"
[ -f "$tmp/cargo-env" ] && [ ! -s "$tmp/cargo-env" ] || fail "--native without --target gives cargo: $(cat "$tmp/cargo-env")"
ok "without --target the build is in a folder of mktemp -d, as it was, and cargo is given no RUSTFLAGS and no CARGO_ variable"

# BUILD_JOBS: how many jobs cargo runs, and the container is told it too.
grep -q -e ' -j' "$tmp/cargo-args" && fail "without BUILD_JOBS cargo is given a number of jobs: $(cat "$tmp/cargo-args")"
: > "$tmp/cargo-args"
BUILD_JOBS=1 XARA_SOURCES="$vend" bash "$script" --native "$tmp/outj" >/dev/null 2>"$tmp/err" || fail "BUILD_JOBS=1: $(cat "$tmp/err")"
grep -q -e '^cargo build .* -j 1$' "$tmp/cargo-args" || fail "BUILD_JOBS=1: $(cat "$tmp/cargo-args")"
: > "$tmp/calls"
BUILD_JOBS=2 XARA_SOURCES="$vend" bash "$script" "$tmp/outk" >/dev/null 2>"$tmp/err" || fail "BUILD_JOBS=2: $(cat "$tmp/err")"
grep -q -e ' -e BUILD_JOBS ' "$tmp/calls" || fail "BUILD_JOBS is not given to the container: $(cat "$tmp/calls")"
: > "$tmp/calls"
for j in 0 -1 two '1 -k'; do
  BUILD_JOBS=$j XARA_SOURCES="$vend" bash "$script" "$tmp/outl" >/dev/null 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "BUILD_JOBS='$j' gave exit $rc, not 2"
done
[ ! -s "$tmp/calls" ] || fail "docker ran for a refused BUILD_JOBS"
ok "BUILD_JOBS sets cargo's jobs, here and in the container; one that is no number from 1 up is refused (exit 2)"

# --target, in a tree of its own.
unset BUILD_IMAGES BUILD_JOBS XARA_SOURCES
export XARA_BUILD="$tmp/fixed"
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
tree="$tmp/tree"; mkdir -p "$tree/scripts" "$tree/deploy" "$tree/packaging/common" "$tree/third_party/xara"
cp "$here/build-xara.sh" "$here/pinned-image.sh" "$tree/scripts/"
cp -R "$repo/third_party/xara/." "$tree/third_party/xara/"
script="$tree/scripts/build-xara.sh"
ubuntu=ubuntu:22.04@sha256:$(printf '3%.0s' $(seq 64))
printf 'DEBIAN=%s\nUBUNTU=%s\n' "$debian" "$ubuntu" > "$tree/deploy/build-images.conf"
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
elf_arm > "$tmp/built"; : > "$tmp/calls"
run
[ "$rc" -eq 0 ] || fail "without --target and OUT: exit $rc: $(cat "$tmp/err")"
cat > "$tmp/want" <<EOT
docker run --rm --platform linux/arm64 -v $tree/scripts/../third_party/xara:/sources:ro -v $tree/scripts:/scripts:ro -v $tree/deploy/build-images.conf:/build-images.conf:ro -v $tree/bin/linux-arm64:/out -e XARA_SOURCES=/sources -e BUILD_IMAGES=/build-images.conf -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) -e BUILD_JOBS $debian bash -c 
      set -euo pipefail
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential patch pkg-config rustc cargo libasound2-dev xz-utils ca-certificates >/dev/null
      bash /scripts/build-xara.sh --native /out
      chown "\$HOST_UID:\$HOST_GID" /out/xara
EOT
diff "$tmp/want" "$tmp/calls" >"$tmp/diff" || fail "the docker command changed: $(cat "$tmp/diff")"
want=$(cd "$tree" && cat third_party/xara/SHA256SUMS deploy/build-images.conf scripts/build-xara.sh | sha256 | cut -d' ' -f1)
[ -x "$tree/bin/linux-arm64/xara" ] && [ "$(cat "$tree/bin/linux-arm64.xara.stamp")" = "$want" ] || fail "without --target: the output folder or the stamp changed"
ok "without --target the docker command, the output folder and the stamp are as they were"

# The pretend Rust archive has an install.sh that puts this test's fakes in
# PREFIX/bin: on the Mac the script has only that folder and the system's on
# PATH.
cp "$repo/packaging/common/fetch-source.sh" "$repo/packaging/common/targets.sh" "$tree/packaging/common/"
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
mkdir -p "$tmp/dl" "$tmp/src/rust-1/tools"; export PACKAGE_DOWNLOADS="$tmp/dl"
tool() { cat > "$tmp/src/rust-1/tools/$1"; }
tool cargo <<EOT
#!/bin/sh
echo "cargo \$*" >> "$tmp/calls"; env > "$tmp/env"
[ -z "\$CC_PRINT_OPTIONS_FILE" ] || cat "$tmp/trace" > "\$CC_PRINT_OPTIONS_FILE"
mkdir -p target/release && cp "$tmp/built" target/release/xara
[ ! -e "$tmp/leak-by" ] || case "\$(cat "$tmp/leak-by")" in
  real) echo "\$(pwd -P)/vendor/x.rs" ;;
  given) echo "\$TMPDIR/xara/vendor/x.rs" ;;
esac >> target/release/xara
EOT
tool tar <<EOT
#!/bin/sh
while [ \$# -gt 0 ]; do [ "\$1" = -C ] && mkdir -p "\$2/xara"; shift; done
EOT
tool strip <<EOT
#!/bin/sh
EOT
tool patch <<EOT
#!/bin/sh
echo "patch \$*" >> "$tmp/calls"
EOT
tool readelf <<EOT
#!/bin/sh
cat "$tmp/needed"
EOT
tool lipo <<EOT
#!/bin/sh
grep -q MACHO "\$2" && echo arm64
EOT
tool otool <<EOT
#!/bin/sh
echo "\$2:"; cat "$tmp/otool"
EOT
cat > "$tmp/src/rust-1/install.sh" <<EOT
#!/bin/sh
echo "rust \$*" >> "$tmp/calls"
for a; do case "\$a" in --prefix=*) p=\${a#*=} ;; esac; done
mkdir -p "\$p/bin"; cp "\$(dirname "\$0")"/tools/* "\$p/bin/"
EOT
chmod +x "$tmp/src/rust-1/install.sh" "$tmp/src/rust-1/tools"/*
cp "$tmp/src/rust-1/tools/lipo" "$tmp/bin/"
rm "$tmp/bin/tar" # the script's own unpacks the pretend archive
for t in linux-arm64 linux-amd64 darwin-arm64; do
  tar -czf "$tmp/dl/rust-$t.tar.gz" -C "$tmp/src" rust-1
  echo "rust-$t 1.85.1 https://example.invalid/rust-$t.tar.gz $(sha256 < "$tmp/dl/rust-$t.tar.gz" | cut -d' ' -f1)"
done > "$tree/packaging/common/sources.conf"
cat > "$tmp/bin/uname" <<EOT
#!/bin/sh
case "\$1" in -m) cat "$tmp/machine" ;; *) cat "$tmp/system" ;; esac
EOT
needs() { for l; do echo " 0x0000000000000001 (NEEDED)             Shared library: [$l]"; done > "$tmp/needed"; }
none() { [ ! -e "$1/xara" ] && [ ! -e "$1.xara.stamp" ]; }
echo Linux > "$tmp/system"; echo aarch64 > "$tmp/machine"; pk="$tree/bin/packages"

: > "$tmp/calls"
for t in linux-riscv64 '' linux darwin-amd64 ../x; do
  for m in '' --native --check; do
    run --target "$t" $m "$tmp/out-t"; [ "$rc" -eq 2 ] || fail "--target '$t' $m: exit $rc, not 2"
  done
done
run --target; [ "$rc" -eq 2 ] || fail "--target alone: exit $rc, not 2"
run --target linux-arm64 "$tmp/out-t" more; [ "$rc" -eq 2 ] || fail "--target with an extra argument: exit $rc, not 2"
[ ! -s "$tmp/calls" ] && [ ! -e "$tmp/out-t" ] && [ ! -e "$pk" ] || fail "something ran for an unknown target: $(cat "$tmp/calls")"
ok "an unknown target is exit 2, nothing run"

elf_x86 > "$tmp/built"; run --target linux-amd64
[ "$rc" -eq 0 ] || fail "--target linux-amd64: exit $rc: $(cat "$tmp/err")"
[ "$(ncalls)" -eq 1 ] || fail "docker did not run once: $(cat "$tmp/calls")"
for a in '--platform linux/amd64' "$ubuntu" "$tree/packaging/common:/packaging/common:ro" \
  "$tmp/dl/rust-linux-amd64.tar.gz:/downloads/rust-linux-amd64.tar.gz:ro" '-e PACKAGE_DOWNLOADS=/downloads' "$pk/linux-amd64/bin:/out"; do
  grep -q -F -e " $a " "$tmp/calls" || fail "docker is not given '$a': $(cat "$tmp/calls")"
done
grep -q 'build-xara.sh --target linux-amd64 --native /out' "$tmp/calls" || fail "the container's own call: $(cat "$tmp/calls")"
grep 'apt-get install' "$tmp/calls" | grep -q -E 'rustc|cargo' && fail "the container's own Rust is installed: $(cat "$tmp/calls")"
[ -x "$pk/linux-amd64/bin/xara" ] && [ -s "$pk/linux-amd64/bin.xara.stamp" ] || fail "no program or no stamp in bin/packages"
run --target linux-amd64 --check; [ "$rc" -eq 0 ] || fail "--check of it: exit $rc, not 0"
: > "$tmp/calls"; elf_arm > "$tmp/built"; run --target linux-arm64
[ "$rc" -eq 0 ] && grep -q -e " --platform linux/arm64 .* $ubuntu " "$tmp/calls" && [ -x "$pk/linux-arm64/bin/xara" ] || fail "--target linux-arm64: exit $rc: $(cat "$tmp/calls")"
ok "--target linux-amd64 builds in the UBUNTU image for linux/amd64"

run --target linux-amd64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "arm64 from the container for amd64: exit $rc, or something kept"
elf_x86 > "$tmp/built"; run --target linux-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "amd64 from the container for arm64: exit $rc, or something kept"
echo x86_64 > "$tmp/machine"; : > "$tmp/calls"
needs libasound.so.2 libgcc_s.so.1 libm.so.6 libc.so.6 ld-linux-x86-64.so.2; run --target linux-amd64 --native "$tmp/natv"
[ "$rc" -eq 0 ] && [ -x "$tmp/natv/xara" ] || fail "--target linux-amd64 --native: exit $rc: $(cat "$tmp/err")"
grep -q -e '^rust --prefix=.* --components=rustc,cargo,rust-std-x86_64-unknown-linux-gnu ' "$tmp/calls" || fail "Rust is not that of sources.conf: $(cat "$tmp/calls")"
grep -q -e '^cargo build .* --features alsa,registered' "$tmp/calls" || fail "XARA's features on Linux: $(cat "$tmp/calls")"
elf_arm > "$tmp/built"; run --target linux-amd64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "--native made arm64 for amd64: exit $rc, or something kept"
elf_x86 > "$tmp/built"
for l in ld-linux-aarch64.so.1 libpulse.so.0; do
  needs libc.so.6 $l; run --target linux-amd64 --native "$tmp/wrong"
  [ "$rc" -eq 1 ] && grep -q $l "$tmp/err" && none "$tmp/wrong" || fail "amd64 that needs $l: exit $rc: $(cat "$tmp/err")"
done
run --target linux-arm64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q x86_64 "$tmp/err" && none "$tmp/wrong" || fail "--target linux-arm64 --native on x86_64: exit $rc: $(cat "$tmp/err")"
ok "a program for the wrong machine never reaches OUT"

# The folder of a Linux target's build. A function stands for mkdir: no test
# makes or removes /b.
elf_x86 > "$tmp/built"; needs libc.so.6 ld-linux-x86-64.so.2; : > "$tmp/folders"
for n in 1 2; do
  BASH_ENV="$tmp/notes" run --target linux-amd64 --native "$tmp/fixed-out$n"
  [ "$rc" -eq 0 ] && [ ! -e "$tmp/fixed" ] || fail "a build in the fixed folder: exit $rc, or the folder was left: $(cat "$tmp/err")"
done
printf 'cargo in %s/xara\n' "$tmp/fixed" "$tmp/fixed" | diff - "$tmp/folders" >"$tmp/diff" || fail "two builds are not in the one folder: $(cat "$tmp/diff")"
mkdir "$tmp/fixed"; echo mine > "$tmp/fixed/file"; run --target linux-amd64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -qF "$tmp/fixed" "$tmp/err" && none "$tmp/wrong" || fail "a build folder that is there: exit $rc: $(cat "$tmp/err")"
[ "$(ls -A "$tmp/fixed")" = file ] && [ "$(cat "$tmp/fixed/file")" = mine ] || fail "a build folder that was there is changed"
rm -r "${tmp:?}/fixed"
echo "mkdir() { case \" \$* \" in *' /b '*) echo \"mkdir \$*\" >> '$tmp/folders'; return 1 ;; esac; command mkdir \"\$@\"; }" > "$tmp/no-b"
: > "$tmp/folders"; XARA_BUILD='' BASH_ENV="$tmp/no-b" run --target linux-amd64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q ' /b ' "$tmp/err" && [ "$(cat "$tmp/folders")" = 'mkdir /b' ] && none "$tmp/wrong" ||
  fail "the folder is not /b: exit $rc: $(cat "$tmp/err" "$tmp/folders")"
ok "a Linux target is built in one folder, /b, the same each time; one that is there already is refused and left as it is"

cp -R "$pk/linux-arm64/bin" "$tmp/mixed"; cp "$pk/linux-arm64/bin.xara.stamp" "$tmp/mixed.xara.stamp"
run --target linux-arm64 --check "$tmp/mixed"; [ "$rc" -eq 0 ] || fail "setup: exit $rc"
for t in linux-amd64 ''; do
  run ${t:+--target "$t"} --check "$tmp/mixed"; [ "$rc" -eq 3 ] || fail "linux-arm64's output for '$t': exit $rc, not 3"
done
cp "$tree/bin/linux-arm64.xara.stamp" "$tmp/mixed.xara.stamp"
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
echo aarch64 > "$tmp/machine"; elf_arm > "$tmp/built"; needs libc.so.6 ld-linux-aarch64.so.1
for shell in "${shells[@]}"; do
  for t in '' linux-arm64; do
    rm -rf "$tmp/stop-dir"*; d="$tmp/stop-dir"
    stopped install ${t:+--target $t} --native "$d"
    [ "$rc" -eq 1 ] && none "$d" || fail "an unset name, '$t' by $shell: exit $rc, not 1, or something kept: $(ls -A "$d")"
    stopped sync ${t:+--target $t} "$d"
    [ "$rc" -eq 1 ] && [ ! -e "$d.xara.stamp" ] || fail "an unset name after the container, '$t' by $shell: exit $rc, not 1, or a stamp"
    for m in --native ''; do
      rm -rf "$d" "$d.xara.stamp"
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
echo MACHO > "$tmp/built"
printf '\t/usr/lib/libSystem.B.dylib (x)\n\t/System/Library/Frameworks/CoreAudio.framework/Versions/A/CoreAudio (x)\n' > "$tmp/otool"
RUSTFLAGS=-L/opt/homebrew/lib run --target darwin-arm64
[ "$rc" -eq 0 ] && [ -x "$pk/darwin-arm64/bin/xara" ] || fail "darwin-arm64: exit $rc: $(cat "$tmp/err")"
[ "$(ncalls)" -eq 0 ] || fail "docker ran for the Mac"
grep -q -e '^patch -p1 .*drive-max.patch' "$tmp/calls" || fail "the card's patches are not applied: $(cat "$tmp/calls")"
grep -q -e '^cargo build .* --no-default-features --features registered' "$tmp/calls" || fail "XARA's features on the Mac: $(cat "$tmp/calls")"
grep -q -x MACOSX_DEPLOYMENT_TARGET=13.0 "$tmp/env" || fail "no MACOSX_DEPLOYMENT_TARGET: $(cat "$tmp/env")"
grep -E "homebrew|/usr/local|$tmp/bin" "$tmp/env" >"$tmp/leak" && fail "the Mac's build was given: $(cat "$tmp/leak")"
for v in "SDKROOT=$tmp/xcode/MacOSX.sdk" "CC=$tmp/xcode/clang" "CXX=$tmp/xcode/clang++" "CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER=$tmp/xcode/clang"; do
  grep -q -x "$v" "$tmp/env" || fail "no $v: $(cat "$tmp/env")"
done
# The program gets /b for the folder of this build, whatever its name was.
: > "$tmp/folders"; BASH_ENV="$tmp/notes" run --target darwin-arm64 "$tmp/remapped"
[ "$rc" -eq 0 ] || fail "darwin-arm64 again: exit $rc: $(cat "$tmp/err")"
d=$(sed -n 's/^mktemp -d //p' "$tmp/folders")
case "$(sed -n 's/^CARGO_ENCODED_RUSTFLAGS=//p' "$tmp/env")" in
  "--remap-path-prefix=$d=/b"|"--remap-path-prefix=/private$d=/b") ;;
  *) fail "the Mac's build folder '$d' is not replaced: $(cat "$tmp/env")" ;;
esac
for by in real given; do
  echo $by > "$tmp/leak-by"; : > "$tmp/folders"; BASH_ENV="$tmp/notes" run --target darwin-arm64 "$tmp/wrong"
  [ "$rc" -eq 1 ] && grep -q 'names the folder it was built in' "$tmp/err" && none "$tmp/wrong" || fail "a program with its build folder's $by path: exit $rc: $(cat "$tmp/err")"
  d=$(sed -n 's/^mktemp -d //p' "$tmp/folders"); [ -n "$d" ] && ! grep -qF "$d" "$tmp/err" || fail "the folder is told: $(cat "$tmp/err")"
done
rm "${tmp:?}/leak-by"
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
  grep -q "build-xara: .*${t%% *} " "$tmp/err" || fail "a check whose ${t%% *} fails does not say so: $(cat "$tmp/err")"
done
printf '\t/opt/homebrew/lib/libx.dylib (x)\n' >> "$tmp/otool"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q /opt/homebrew/lib/libx.dylib "$tmp/err" && none "$tmp/wrong" || fail "a library of Homebrew: exit $rc: $(cat "$tmp/err")"
printf '\t/usr/lib/libSystem.B.dylib (x)\n' > "$tmp/otool"; elf_arm > "$tmp/built"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "a program that is not Mach-O arm64: exit $rc, or something kept"
echo Linux > "$tmp/system"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && none "$tmp/wrong" || fail "darwin-arm64 on Linux: exit $rc, not 1"
ok "darwin-arm64 is built here without alsa, with nothing of Homebrew and no name of its build folder, links only the system's libraries, and only on a Mac"

echo "# another source" >> "$tree/packaging/common/sources.conf"
run --target linux-arm64 --check; [ "$rc" -eq 0 ] || fail "another line of sources.conf: exit $rc, not 0"
sed 's/^rust-linux-arm64 1.85.1/rust-linux-arm64 1.86.0/' "$tree/packaging/common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$tree/packaging/common/sources.conf"
run --target linux-arm64 --check; [ "$rc" -eq 3 ] || fail "another Rust: exit $rc, not 3"
run --check; [ "$rc" -eq 0 ] || fail "another Rust, the card's: exit $rc, not 0"
ok "another Rust in sources.conf builds that target again, and not the card's"

echo "all build-xara tests passed"
