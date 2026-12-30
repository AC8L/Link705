#!/usr/bin/env bash
# Tests for release-notes.sh, with folders of made-up files. No test uses the
# network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# bash 3.2 ends a script for an unset name with $? 0 in the trap.
finished=no tmp=
clean_up() {
  [ -z "$tmp" ] || rm -rf "${tmp:?}"
  [ "$finished" = yes ] || exit 1
}
trap clean_up EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
notes="$here/release-notes.sh"
[ -f "$notes" ] || fail "packaging/release/release-notes.sh is missing"

v=1.4-beta1
arm=link705-$v-linux-arm64.deb
amd=link705-$v-linux-amd64.deb
aarch=link705-$v-linux-aarch64.AppImage
x86=link705-$v-linux-x86_64.AppImage
pkg=link705-$v-macos-arm64.pkg
archive=link705-$v-package-sources.tar.gz
dir="$tmp/the release"
sentence='These packages are experimental. The Link705 card on a Raspberry Pi Zero 2 W is the only fully tested way to run Link705 so far.'
# The owner's sentence, letter for letter, and after it how that card is made.
line="$sentence That card is made from the ready image, or by a manual build on your own Raspberry Pi OS card with \`install.sh\`."

run() { "$BASH" "$notes" "$@" > "$tmp/stdout" 2> "$tmp/err"; rc=$?; }
said() { cat "$tmp/stdout" "$tmp/err"; }
# print_for FILE...: the notes for a folder with these files.
print_for() {
  local f
  rm -rf "${dir:?}"; mkdir "$dir"
  for f in "$@"; do echo x > "$dir/$f"; done
  run "$v" "$dir"
  [ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "with $*: exit $rc: $(said)"
}
same() { diff "$tmp/want" "$tmp/stdout" > "$tmp/diff" || fail "$1: $(cat "$tmp/diff")"; }
has() { grep -q -F -e "$1" "$tmp/stdout"; }
# untried KIND...: from here on a copy of the script in which nobody has tried
# just these kinds.
untried() {
  sed "s/^untried=.*/untried=\"$*\"/" "$here/release-notes.sh" > "$tmp/release-notes.sh"
  [ "$(grep -c "^untried=\"$*\"\$" "$tmp/release-notes.sh")" = 1 ] || fail "release-notes.sh has not one line untried="
  notes="$tmp/release-notes.sh"
}

cat > "$tmp/want" <<'END'
### On a Linux computer, a Pi that does other things, or a Mac (experimental)
New: Link705's pages, TCI Server and Varanny as a program on your own computer. A Link705 card needs none of these files.

These packages are experimental. The Link705 card on a Raspberry Pi Zero 2 W is the only fully tested way to run Link705 so far. That card is made from the ready image, or by a manual build on your own Raspberry Pi OS card with `install.sh`.

- **deb**, made for Debian 12 and 13, Raspberry Pi OS 12 and 13 (64-bit) and Ubuntu 24.04: `link705-1.4-beta1-linux-arm64.deb` (a Pi) or `link705-1.4-beta1-linux-amd64.deb` (a PC). Install with `sudo apt install ./<file>`.
- **AppImage** for other Linux systems, without installation: `link705-1.4-beta1-linux-aarch64.AppImage` (ARM) or `link705-1.4-beta1-linux-x86_64.AppImage` (a PC). The guide says what it needs and how to start it.
- **Mac** with Apple Silicon, macOS 13 or later: `link705-1.4-beta1-macos-arm64.pkg`. It is not signed by Apple: the guide says how to open it.

Then open http://localhost:8705 on that computer. Guide, with what was tested: [Packages](https://github.com/AC8L/Link705/blob/main/docs/packages.md).

Not tried on a radio yet: deb, AppImage, Mac package.

`link705-1.4-beta1-package-sources.tar.gz` is the source code of the GPL and LGPL parts. You do not need it to run Link705.
END
print_for "$arm" "$amd" "$aarch" "$x86" "$pkg" "$archive"
same "everything there"
# Without the Mac: another heading, no Mac line, no Mac in the last list.
sed -e 's/^### .*/### On a Linux computer or a Pi that does other things (experimental)/' \
  -e '/^- \*\*Mac\*\*/d' -e 's/, Mac package\.$/./' "$tmp/want" > "$tmp/linux"
mv "$tmp/linux" "$tmp/want"
print_for "$arm" "$amd" "$aarch" "$x86" "$archive"
same "everything for Linux"
ok "everything there: the section, word for word"

print_for
[ ! -s "$tmp/stdout" ] || fail "an empty folder: $(said)"
print_for "link705-$v.img.xz" "link705-$v-update.tar.gz" SHA256SUMS "$archive" link705-1.3-linux-arm64.deb
[ ! -s "$tmp/stdout" ] || fail "no package of this version: $(said)"
ok "no package: nothing is printed"

print_for "$arm" "$amd" "$archive"
has "$arm" && has "$amd" || fail "only the debs: $(said)"
[ "$(head -n 1 "$tmp/stdout")" = '### On a Linux computer or a Pi that does other things (experimental)' ] ||
  fail "only the debs: the heading: $(said)"
! grep -q -i -E 'appimage|mac|\.pkg|apple' "$tmp/stdout" || fail "only the debs: $(said)"
ok "only the debs: no word of AppImage, Mac or macOS"

for f in "$arm" "$amd" "$aarch" "$x86"; do
  print_for "$f" "$archive"
  [ "$(grep -o "link705-$v-linux-[A-Za-z0-9_.]*" "$tmp/stdout")" = "$f" ] || fail "only $f: $(said)"
  ! has ' or `' && ! has '``' || fail "only $f: a word for a second file: $(said)"
done
ok "one architecture: only its file is named"

untried deb mac
print_for "$arm" "$aarch" "$pkg"
[ "$(grep '^Not tried' "$tmp/stdout")" = 'Not tried on a radio yet: deb, Mac package.' ] || fail "the AppImage was tried: $(said)"
print_for "$aarch"
! has 'Not tried' || fail "only the AppImage, tried: $(said)"
untried
print_for "$arm" "$aarch" "$pkg"
! has 'Not tried' || fail "every kind was tried: $(said)"
ok 'a kind that was tried is not in the "Not tried" line; with none left the line is gone'

# Its place: a paragraph of its own under the section's first one.
for kinds in 'deb appimage mac' ''; do
  untried $kinds
  for f in "$arm" "$amd" "$aarch" "$x86" "$pkg"; do
    print_for "$f"
    [ "$(sed -n '3,5p' "$tmp/stdout")" = $'\n'"$line" ] && [ "$(grep -c -x -F -e "$line" "$tmp/stdout")" = 1 ] ||
      fail "$f, nobody tried '$kinds': $(said)"
  done
done
print_for "$arm" "$amd" "$aarch" "$x86" "$pkg" "$archive"
grep -q -x -F -e "$line" "$tmp/stdout" || fail "everything there and tried: $(said)"
ok "the experimental sentence is in the section whenever a package is there, also when every kind was tried"

# Every choice of the five packages, with and without the archive.
notes="$here/release-notes.sh"
all=("$arm" "$amd" "$aarch" "$x86" "$pkg" "$archive")
n=1
while [ "$n" -lt 64 ]; do
  some=() i=0
  for f in "${all[@]}"; do
    [ $((n >> i & 1)) = 0 ] || some+=("$f")
    i=$((i + 1))
  done
  print_for "${some[@]}"
  if [ "$n" -ne 32 ]; then
    grep -o '`link705-[^`]*`' "$tmp/stdout" | tr -d '`' | LC_ALL=C sort > "$tmp/named"
    ls "$dir" | LC_ALL=C sort | cmp -s - "$tmp/named" || fail "with ${some[*]}: it names $(cat "$tmp/named")"
  fi
  n=$((n + 1))
done
ok "every file named is in DIR"

# wrong WHAT: exit 2, one line, nothing printed.
wrong() {
  [ "$rc" -eq 2 ] && [ ! -s "$tmp/stdout" ] && [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ] || fail "$1: exit $rc: $(said)"
}
run; wrong "no argument"
run "$v"; wrong "no DIR"
run "$v" "$dir" more; wrong "a third argument"
run "$v" "$tmp/nowhere"; wrong "a DIR that is not there"
run '1.4~beta1' "$dir"; wrong "a version that is none"
ok "wrong use: exit 2, nothing printed"

echo "all release-notes tests passed"
finished=yes
