#!/usr/bin/env bash
# Tests for build-runtime.sh with a pretend docker and pretend archives, and
# for the pins and the patch it reads. The script runs in a tree of its own. No
# test builds anything or uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
trap 'rm -rf "${tmp:?}"' EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

for f in sources.conf images.conf build-runtime.sh runtime.patch; do
  [ -f "$here/$f" ] || fail "packaging/appimage/$f is missing"
done

names=$(grep -v -e '^#' -e '^$' "$here/sources.conf" | cut -d' ' -f1 | LC_ALL=C sort | tr '\n' ' ')
[ "$names" = "alsa-utils appimage-runtime libfuse squashfs-tools squashfuse " ] || fail "sources.conf has: $names"
ok "sources.conf has the five names, once each"

images="$here/images.conf"
image() { bash "$repo/scripts/pinned-image.sh" "$@"; }
[ "$(cut -d= -f1 "$images" | LC_ALL=C sort | tr '\n' ' ')" = "ALPINE BOOKWORM JAMMY NOBLE TRIXIE " ] ||
  fail "images.conf has: $(cut -d= -f1 "$images" | tr '\n' ' ')"
for name in ALPINE JAMMY BOOKWORM TRIXIE NOBLE; do image $name "$images" >/dev/null || fail "images.conf: $name"; done
[ "$(image JAMMY "$images")" = "$(image UBUNTU)" ] || fail "JAMMY is not UBUNTU of deploy/build-images.conf"
[ "$(image TRIXIE "$images")" = "$(image DEBIAN)" ] || fail "TRIXIE is not DEBIAN of deploy/build-images.conf"
ok "images.conf has the five names with a digest; JAMMY is UBUNTU and TRIXIE is DEBIAN of deploy/build-images.conf"

tree="$tmp/tree"; out="$tmp/out"; script="$tree/packaging/appimage/build-runtime.sh"
mkdir -p "$tree/packaging/appimage" "$tree/packaging/common" "$tree/scripts" "$tmp/bin" "$tmp/dl"
cp "$here/build-runtime.sh" "$here/images.conf" "$here/runtime.patch" "$tree/packaging/appimage/"
cp "$repo/packaging/common/fetch-source.sh" "$repo/packaging/common/targets.sh" "$tree/packaging/common/"
cp "$repo/scripts/pinned-image.sh" "$tree/scripts/"
: > "$tree/packaging/common/sources.conf"
commit=0123456789012345678901234567890123456789
for n in "appimage-runtime $commit.tar.gz" "libfuse fuse.tar.xz" "squashfuse 1.tar.gz"; do
  echo "$n" > "$tmp/dl/${n#* }"
  echo "${n%% *} 1 https://example.invalid/archive/${n#* } $(sha256 < "$tmp/dl/${n#* }" | cut -d' ' -f1)"
done > "$tree/packaging/appimage/sources.conf"
export PACKAGE_DOWNLOADS="$tmp/dl"

# elf MACHINE MAGIC TYPE...: a 64-bit ELF program with one program header of
# each TYPE: 1 a part to load, 3 the interpreter, 2 a list for the dynamic
# linker that names no library, 9 (written as 2) one that names a library.
cat > "$tmp/elf" <<'E2'
machine=$1 magic=$2; shift 2
zeros() { i=0; while [ $i -lt "$1" ]; do printf '\000'; i=$((i + 1)); done; }
printf '\177ELF\002\001\001\000'; printf "$magic"; zeros 5
printf "\\003\\000$machine\\000\\001"; zeros 11
printf '\100'; zeros 19; printf "\\100\\000\\070\\000\\00$#\\000"; zeros 6
tag='\005'
for t; do
  [ $t != 9 ] || { t=2; tag='\001'; }
  printf "\\00$t"; zeros 7; printf '\360'; zeros 23; printf '\040'; zeros 15; zeros 8
done
zeros $((240 - 64 - 56 * $#))
printf "$tag"; zeros 31
E2
arm='\267' amd='\076' magic='AI\002'
# makes MACHINE MAGIC TYPE...: what the pretend container builds from now on.
makes() { sh "$tmp/elf" "$@" > "$tmp/program"; }

cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
echo "\$@" >> "$tmp/calls"
for a; do case "\$a" in *:/out) to=\${a%:/out} ;; esac; done
printf 'musl-1\ngcc-3\n\nabuild-9\nmusl-1\n' > "\$to/versions"
[ ! -e "$tmp/fails" ] || { echo "no docker today" >&2; exit 5; }
[ -e "$tmp/no-program" ] || cat "$tmp/program" > "\$to/runtime"
EOT
printf '#!/bin/sh\necho "curl was run" >&2; exit 1\n' > "$tmp/bin/curl"
chmod +x "$tmp/bin/docker" "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH"
shell=bash
run() { : > "$tmp/calls"; "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
builds() { grep -c '^run ' "$tmp/calls"; }

alpine=$(image ALPINE "$images")
for t in "linux-arm64 linux/arm64 $arm" "linux-amd64 linux/amd64 $amd"; do
  read -r target platform machine <<<"$t"
  makes "$machine" "$magic" 1 2
  run "$target" "$out"
  [ "$rc" -eq 0 ] || fail "$target: exit $rc: $(cat "$tmp/err")"
  [ "$(builds)" -eq 1 ] && grep -q -e "--platform $platform .* $alpine " "$tmp/calls" || fail "$target: $(cat "$tmp/calls")"
  cmp -s "$tmp/program" "$out/runtime-$target" && [ -x "$out/runtime-$target" ] || fail "$target: no runtime"
  [ "$(tr '\n' ' ' < "$out/runtime-$target.versions")" = "musl-1 gcc-3  abuild-9 musl-1 " ] || fail "$target: the versions are not kept"
  grep -q -x gcc-3 "$tmp/stdout" && ! grep -q abuild "$tmp/stdout" || fail "$target: said was: $(cat "$tmp/stdout")"
  for p in musl zlib-static zstd-static mimalloc2-dev clang19 gcc; do
    grep -q -E "^for p in (.* )?$p( .*)?; do apk info" "$tmp/calls" || fail "$target: $p is not listed"
  done
done
ok "each target builds for its own platform, in the ALPINE image, by its digest"

makes "$arm" "$magic" 1 2
run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 0 ] || fail "a second run: exit $rc: $(cat "$tmp/calls")"
# again WHAT: the last change makes it build, and once.
again() {
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 1 ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 0 ] || fail "$1, a second run: exit $rc"
}
echo "# more" >> "$tree/packaging/appimage/runtime.patch"; again "a changed patch"
echo "# more" >> "$script"; again "a changed script"
echo more >> "$tmp/dl/fuse.tar.xz"
sum=$(sha256 < "$tmp/dl/fuse.tar.xz" | cut -d' ' -f1)
sed "s/^\(libfuse .*\) .*/\1 $sum/" "$tree/packaging/appimage/sources.conf" > "$tmp/conf"
cp "$tmp/conf" "$tree/packaging/appimage/sources.conf"; again "another libfuse"
rm "$out/runtime-linux-arm64.versions"; again "no list of versions"
printf x > "$out/runtime-linux-arm64"; again "a runtime that is none"
for shell in bash /bin/bash; do rm "$out/.runtime-linux-arm64.stamp"; again "no stamp, by $shell"; done
shell=bash
[ -x "$out/runtime-linux-amd64" ] && [ -s "$out/.runtime-linux-amd64.stamp" ] || fail "the other target's runtime was removed"
ok "a second run does nothing; a changed patch builds again"

# nothing WHAT: the build failed, and OUT has nothing of this target.
nothing() {
  rm -f "$out/.runtime-linux-arm64.stamp"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && [ -s "$tmp/err" ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ -z "$(find "$out" -name '*arm64*')" ] || fail "$1: OUT has $(find "$out" -name '*arm64*')"
}
makes "$amd" "$magic" 1 2; nothing "a runtime for another machine"
makes "$arm" '\000\000\000' 1 2; nothing "a runtime without AI 02"
makes "$arm" "$magic" 1 3; nothing "a runtime with an interpreter"
makes "$arm" "$magic" 1 9; nothing "a runtime that needs a library"
makes "$arm" "$magic" 2; nothing "a runtime with nothing to load"
echo "no program" > "$tmp/program"; nothing "a file that is no ELF"
: > "$tmp/program"; nothing "an empty file"
: > "$tmp/no-program"; nothing "a container that leaves nothing"; rm "$tmp/no-program"
makes "$arm" "$magic" 1 2
: > "$tmp/fails"; nothing "a container that fails"; rm "$tmp/fails"
grep -q 'no docker today' "$tmp/err" || fail "what the container said is not shown"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] || fail "after that: exit $rc: $(cat "$tmp/err")"
ok "a file that is not a static ELF of the target with AI 02 at offset 8 never reaches OUT"

for t in linux-riscv64 darwin-arm64 ''; do
  run "$t" "$tmp/none"; [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] && [ ! -e "$tmp/none" ] || fail "target '$t': exit $rc"
done
run linux-arm64; [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] || fail "no OUT: exit $rc"
run linux-arm64 ''; [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] || fail "an empty OUT: exit $rc"
ok "an unknown target is exit 2, docker not run"

[ "$(grep -E '^(---|\+\+\+|diff|rename|new file|deleted file) ' "$here/runtime.patch")" = "--- a/src/runtime/runtime.c
+++ b/src/runtime/runtime.c" ] || fail "the patch changes: $(grep -E '^(---|\+\+\+) ' "$here/runtime.patch")"
ok "the patch changes one file, src/runtime/runtime.c"

echo "all build-runtime tests passed"
