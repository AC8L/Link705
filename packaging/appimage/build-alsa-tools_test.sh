#!/usr/bin/env bash
# Tests for build-alsa-tools.sh with a pretend docker and a pretend archive.
# The script runs in a tree of its own. No test builds anything or uses the
# network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
trap 'rm -rf "${tmp:?}"' EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

for f in sources.conf build-alsa-tools.sh elf-check.sh; do
  [ -f "$here/$f" ] || fail "packaging/appimage/$f is missing"
done

tree="$tmp/tree"; out="$tmp/a folder"; script="$tree/packaging/appimage/build-alsa-tools.sh"
mkdir -p "$tree/packaging/appimage" "$tree/packaging/common" "$tree/scripts" "$tree/deploy" "$tmp/bin" "$tmp/dl"
cp "$here/build-alsa-tools.sh" "$here/elf-check.sh" "$tree/packaging/appimage/"
cp "$repo/packaging/common/fetch-source.sh" "$repo/packaging/common/targets.sh" "$tree/packaging/common/"
cp "$repo/scripts/pinned-image.sh" "$tree/scripts/"
cp "$repo/deploy/build-images.conf" "$tree/deploy/"
: > "$tree/packaging/common/sources.conf"
# pin: sources.conf has the pretend archive as it is now.
pin() {
  echo "alsa-utils 1 https://example.invalid/alsa.tar.bz2 $(sha256 < "$tmp/dl/alsa.tar.bz2" | cut -d' ' -f1)" \
    > "$tree/packaging/appimage/sources.conf"
}
echo archive > "$tmp/dl/alsa.tar.bz2"; pin
export PACKAGE_DOWNLOADS="$tmp/dl"

# makes NAME MACHINE: the pretend container leaves such a program of that name.
makes() { { printf '\177ELF56789012345678'; printf "$2"; echo "$1"; } > "$tmp/made/$1"; }
arm='\267\000' amd='\076\000'
mkdir "$tmp/made"
all() { local n; for n in aplay amixer alsactl; do makes $n "$1"; done; }
cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
echo "\$@" >> "$tmp/calls"
for a; do case "\$a" in --volume=*:/out) to=\${a#--volume=}; to=\${to%:/out} ;; esac; done
cp "$tmp/made/"* "\$to/"
[ ! -e "$tmp/fails" ] || { echo "no docker today" >&2; exit 5; }
EOT
printf '#!/bin/sh\necho "curl was run" >&2; exit 1\n' > "$tmp/bin/curl"
chmod +x "$tmp/bin/docker" "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH"
shell=bash
run() { : > "$tmp/calls"; "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
builds() { grep -c '^run ' "$tmp/calls"; }

ubuntu=$(bash "$repo/scripts/pinned-image.sh" UBUNTU) || fail "deploy/build-images.conf has no UBUNTU"
for t in "linux-amd64 linux/amd64 $amd ld-linux-x86-64.so.2" "linux-arm64 linux/arm64 $arm ld-linux-aarch64.so.1"; do
  read -r target platform machine loader <<<"$t"
  all "$machine"; run "$target" "$out-$target"
  [ "$rc" -eq 0 ] || fail "$target: exit $rc: $(cat "$tmp/err")"
  [ "$(builds)" -eq 1 ] && grep -q -e "--platform=$platform .* $ubuntu " "$tmp/calls" || fail "$target: $(cat "$tmp/calls")"
  grep -q "elf-check.sh .* 2\.35 libasound\.so\.2 libm\.so\.6 libc\.so\.6 " "$tmp/calls" && grep -q -e "=$loader " "$tmp/calls" ||
    fail "$target: the container does not look at what the programs need: $(cat "$tmp/calls")"
done
ok "built in the UBUNTU image for the target's platform"

out="$out-linux-arm64"
[ "$(ls -A "$out/tools" | LC_ALL=C sort | tr '\n' ' ')" = "alsactl amixer aplay arecord " ] || fail "tools has: $(ls -A "$out/tools")"
[ -L "$out/tools/arecord" ] && [ "$(readlink "$out/tools/arecord")" = aplay ] || fail "arecord is no link to aplay"
for n in aplay amixer alsactl; do
  cmp -s "$tmp/made/$n" "$out/tools/$n" && [ ! -L "$out/tools/$n" ] || fail "$n is not what was built"
  mode=$(stat -c %a "$out/tools/$n" 2>/dev/null || stat -f %Lp "$out/tools/$n")
  [ "$mode" = 755 ] || fail "$n has mode $mode"
done
[ "$(ls -A "$out" | LC_ALL=C sort | tr '\n' ' ')" = ".tools.stamp tools " ] || fail "PROGRAMS has: $(ls -A "$out")"
ok "tools holds exactly the four names, and arecord is a link to aplay beside it"

mkdir "$out/lib"; echo mine > "$out/lib/kept"
# nothing WHAT: the build failed, and PROGRAMS has no tools, but the rest.
nothing() {
  rm -f "$out/.tools.stamp"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && [ -s "$tmp/err" ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ "$(ls -A "$out")" = lib ] && [ -s "$out/lib/kept" ] || fail "$1: PROGRAMS has $(ls -A "$out")"
}
for n in aplay amixer alsactl; do
  all "$arm"; makes $n "$amd"; nothing "$n for another machine"
  all "$arm"; echo text > "$tmp/made/$n"; nothing "$n that is no program"
  all "$arm"; rm "$tmp/made/$n"; nothing "no $n"
done
all "$arm"
: > "$tmp/fails"; nothing "a container that fails"; rm "$tmp/fails"
grep -q 'no docker today' "$tmp/err" || fail "what the container said is not shown"
ok "a program for the wrong machine never reaches tools"

# again WHAT: the last change makes it build, and once.
again() {
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 1 ] || fail "$1: exit $rc: $(cat "$tmp/err")"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 0 ] || fail "$1, a second run: exit $rc"
}
again "after a failure"
echo "# more" >> "$script"; again "a changed script"
echo "# more" >> "$tree/packaging/appimage/elf-check.sh"; again "a changed check"
echo more >> "$tmp/dl/alsa.tar.bz2"; pin; again "another alsa-utils"
rm "$out/tools/amixer"; again "a program that is gone"
rm "$out/tools/arecord"; again "no arecord"
rm "$out/tools/arecord"; cp "$out/tools/aplay" "$out/tools/arecord"; again "an arecord that is no link"
echo x > "$out/tools/more"; again "a fifth name"
chmod 644 "$out/tools/alsactl"; again "a program that cannot be run"
makes aplay "$amd"; cp "$tmp/made/aplay" "$out/tools/aplay"; makes aplay "$arm"; again "a program for another machine"
for shell in bash /bin/bash; do rm "$out/.tools.stamp"; again "no stamp, by $shell"; done
shell=bash
for t in linux-riscv64 darwin-arm64 ''; do
  run "$t" "$tmp/none"; [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] && [ ! -e "$tmp/none" ] || fail "target '$t': exit $rc"
done
run linux-arm64; [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] || fail "no PROGRAMS: exit $rc"
run linux-arm64 ''; [ "$rc" -eq 2 ] && [ ! -s "$tmp/calls" ] || fail "an empty PROGRAMS: exit $rc"
ok "a second run does nothing; an unknown target is exit 2"

echo "all build-alsa-tools tests passed"
