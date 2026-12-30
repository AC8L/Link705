#!/usr/bin/env bash
# Tests for release-files.sh. It runs in a repository of its own, with made-up
# files and stand-ins for each kind's build.sh, which it reads and never runs.
# No test uses the network.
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
[ -f "$here/release-files.sh" ] || fail "packaging/release/release-files.sh is missing"
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

commit=0123456789abcdef0123456789abcdef01234567
v=1.4-beta1
debs=("link705-$v-linux-arm64.deb" "link705-$v-linux-amd64.deb")
images=("link705-$v-linux-aarch64.AppImage" "link705-$v-linux-x86_64.AppImage")
pkg=link705-$v-macos-arm64.pkg
new=("${debs[@]}" "${images[@]}" "$pkg")
archive=link705-$v-package-sources.tar.gz
top=link705-$v-package-sources
# The folders' names have a space, as a checkout's may.
tree="$tmp/a tree" out="$tmp/new/release files"
image="$tmp/the image" packages="$tmp/the packages" sources="$tmp/the sources"
sums="$image/SHA256SUMS" img=link705-$v.img.xz upd=link705-$v-update.tar.gz
arm="$sources/link705-package-sources-linux-arm64"
amd="$sources/link705-package-sources-linux-amd64"
mac="$sources/link705-package-sources-darwin-arm64"
export SOURCE_DATE_EPOCH=1700000000

# A repository with one commit, always the same, for each tree.
git init -q "$tmp/repository" && GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' \
  git -C "$tmp/repository" -c user.name=x -c user.email=x@example.invalid -c commit.gpgsign=false \
  -c core.hooksPath=/dev/null commit -q --allow-empty -m x &&
  head=$(git -C "$tmp/repository" rev-parse HEAD) || fail "no commit could be made"

# listed FOLDER NAME...: the lines sha256sum gives for these files.
listed() { (cd "$1" && shift && sha256 "$@"); }
# image_folder VERSION [LABEL]: what build-image.sh leaves.
image_folder() {
  local n=link705-$1${2:+-$2}
  rm -rf "${image:?}"; mkdir -p "$image"
  echo "the image" > "$image/$n.img.xz"
  echo "the update file" > "$image/$n-update.tar.gz"
  listed "$image" "$n.img.xz" "$n-update.tar.gz" > "$sums"
}
# job FOLDER KIND...: the sources one job kept.
job() {
  local dir=$1 k
  shift
  mkdir -p "$dir/hamlib"
  echo "the source of Hamlib" > "$dir/hamlib/hamlib-$commit.tar"
  echo "the build of Hamlib" > "$dir/hamlib/build-hamlib.sh"
  for k in "$@"; do
    mkdir -p "$dir/$k"
    echo "the tool of $k" > "$dir/$k/tool-1.2.tar.gz"
    echo "the build of $k" > "$dir/$k/build.sh"
  done
}
# fresh KIND...: a repository where these kinds are ready, with their files.
fresh() {
  local k f
  rm -rf "${tree:?}" "${packages:?}" "${sources:?}" "${tmp:?}/new"
  mkdir -p "$tree/packaging/release" "$tree/deploy" "$packages" "$sources"
  cp -R "$tmp/repository/.git" "$tree/.git"
  for f in "$here"/release-*.sh; do
    case "$f" in *_test.sh) ;; *) cp "$f" "$tree/packaging/release/" ;; esac
  done
  printf 'REPO=https://example.invalid/Hamlib.git\nCOMMIT=%s\n' "$commit" > "$tree/deploy/hamlib.source"
  for k in deb appimage mac; do
    mkdir -p "$tree/packaging/$k"
    echo 'echo "not yet"; exit 9' > "$tree/packaging/$k/build.sh"
  done
  image_folder "$v"
  for k in "$@"; do
    echo 'echo "it was run"; exit 9' > "$tree/packaging/$k/build.sh"
    case "$k" in
      deb)
        for f in "${debs[@]}"; do echo "deb $f" > "$packages/$f"; done
        job "$arm"; job "$amd" ;;
      appimage)
        for f in "${images[@]}"; do echo "AppImage $f" > "$packages/$f"; done
        job "$arm" appimage; job "$amd" appimage ;;
      mac) echo "pkg" > "$packages/$pkg"; job "$mac" mac ;;
    esac
  done
}
run() {
  bash "$tree/packaging/release/release-files.sh" "$@" > "$tmp/stdout" 2> "$tmp/err"; rc=$?
}
put() {
  run --version "$v" --image "$image" --packages "$packages" --sources "$sources" --out "$out" "$@"
}
said() { cat "$tmp/stdout" "$tmp/err"; }
done_well() { [ "$rc" -eq 0 ] || fail "$1: exit $rc: $(said)"; }
# holds NAME...: OUT holds these files, in any order, and nothing else.
holds() {
  [ "$(ls -A "$out" | LC_ALL=C sort)" = "$(printf '%s\n' "$@" | LC_ALL=C sort)" ] || fail "OUT holds: $(ls -A "$out")"
}
# refused EXIT WORD WHAT: that exit code, a message of one line with the word,
# no OUT.
refused() {
  [ "$rc" -eq "$1" ] || fail "$3: exit $rc: $(said)"
  grep -q -F -e "$2" "$tmp/err" || fail "$3: it does not name $2: $(said)"
  [ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ] || fail "$3: more than one line: $(said)"
  [ ! -e "$out" ] && [ ! -L "$out" ] || fail "$3: OUT is left"
}
no_out() { rm -rf "${tmp:?}/new"; }
# members: the names in package-sources, one a line.
members() { python3 -I -c 'import sys, tarfile; print("\n".join(tarfile.open(sys.argv[1]).getnames()))' "$out/$archive"; }
readme() { tar -xzOf "$out/$archive" "$top/README.txt"; }

fresh deb appimage mac
put; done_well "everything"
{ cat "$sums"; listed "$packages" "${new[@]}"; listed "$out" "$archive"; } > "$tmp/want"
cmp -s "$tmp/want" "$out/SHA256SUMS" || fail "SHA256SUMS is: $(cat "$out/SHA256SUMS")"
[ "$(wc -l < "$out/SHA256SUMS" | tr -d ' ')" = 8 ] || fail "SHA256SUMS has not eight lines"
holds SHA256SUMS notes-packages.md "${new[@]}" "$archive"
mkdir "$tmp/all"; cp "$image"/link705-* "$out"/* "$tmp/all/"
(cd "$tmp/all" && sha256 -c SHA256SUMS > /dev/null 2>&1) || fail "the sums do not match the files"
[ "$(sed 's/ .*//' "$tmp/stdout")" = "$(sed 's/^.*  //' "$out/SHA256SUMS")" ] || fail "it says: $(said)"
grep -q -x "$pkg 4 bytes" "$tmp/stdout" || fail "no size of $pkg: $(said)"
[ ! -s "$tmp/err" ] || fail "it complains: $(said)"
ok "SHA256SUMS: the image's two lines byte for byte, then the six new ones in the design's order"
# The notes name what is in OUT, the archive of the sources too.
"$BASH" "$here/release-notes.sh" "$v" "$out" > "$tmp/want" || fail "release-notes.sh failed"
[ -s "$tmp/want" ] && cmp -s "$tmp/want" "$out/notes-packages.md" || fail "the notes: $(cat "$out/notes-packages.md")"
grep -q -F -e "$archive" "$out/notes-packages.md" || fail "the notes do not name $archive"
ok "notes-packages.md is what release-notes.sh prints"

fresh deb; image_folder "$v" abc1234
put; done_well "a label"
[ "$(sed -n '1,2s/^.*  //p' "$out/SHA256SUMS")" = "link705-$v-abc1234.img.xz"$'\n'"link705-$v-abc1234-update.tar.gz" ] &&
  [ "$(head -n 2 "$out/SHA256SUMS")" = "$(cat "$sums")" ] || fail "a label: $(cat "$out/SHA256SUMS")"
[ -f "$out/${debs[0]}" ] || fail "a label: no deb"
ok "a private build's label in the image's names is kept"

fresh
for folders in there missing; do
  no_out
  [ "$folders" = there ] || rm -rf "${packages:?}" "${sources:?}"
  put; done_well "nothing ready, the folders $folders"
  holds SHA256SUMS notes-packages.md
  cmp -s "$sums" "$out/SHA256SUMS" || fail "nothing ready: SHA256SUMS is: $(cat "$out/SHA256SUMS")"
  [ -f "$out/notes-packages.md" ] && [ ! -s "$out/notes-packages.md" ] || fail "nothing ready: there are notes"
done
ok "all kinds not yet: SHA256SUMS is the image's own, no package-sources, empty notes"

fresh deb
put; done_well "only the deb"
holds SHA256SUMS notes-packages.md "${debs[@]}" "$archive"
[ "$(members)" = "$(printf "$top%s\n" '' /README.txt /hamlib /hamlib/build-hamlib.sh "/hamlib/hamlib-$commit.tar")" ] ||
  fail "only the deb: package-sources has: $(members)"
readme > "$tmp/readme"
grep -q '^hamlib/ ' "$tmp/readme" && ! grep -q -E 'appimage|AppImage|mac/|Mac' "$tmp/readme" ||
  fail "only the deb: README.txt: $(cat "$tmp/readme")"
no_out; job "$arm" appimage
put; done_well "sources without their package"
members | grep -q appimage && fail "sources without their package: $(members)"
ok "only the deb ready: two debs and package-sources with hamlib/ alone"

for f in "${new[@]}"; do
  fresh deb appimage mac; rm "${packages:?}/${f:?}"
  put; refused 1 "$f" "without $f"
  put --allow-missing; done_well "without $f, allowed"
  grep -q "^missing: .*$f" "$tmp/stdout" || fail "without $f, allowed: it says: $(said)"
  grep -q -F -e "$f" "$out/SHA256SUMS" && fail "without $f, allowed: it has a line"
  [ "$(wc -l < "$out/SHA256SUMS" | tr -d ' ')" = 7 ] && [ -f "$out/$archive" ] || fail "without $f, allowed: the rest is not there"
done
fresh deb appimage; rm -rf "${packages:?}"
put; refused 1 "${debs[0]}" "no package at all"
put --allow-missing; done_well "no package at all, allowed"
[ "$(grep -c '^missing: ' "$tmp/stdout")" = 2 ] || fail "no package at all, allowed: it says: $(said)"
cmp -s "$sums" "$out/SHA256SUMS" || fail "no package at all, allowed: $(cat "$out/SHA256SUMS")"
holds SHA256SUMS notes-packages.md
ok "a ready kind without its file: exit 1, the file named, no OUT; with --allow-missing it is said and the rest goes on"

for f in link705-1.4-beta2-linux-arm64.deb link705-1.4~beta1-linux-arm64.deb "link705-$v-linux-arm64.dmg" .hidden "${debs[0]}.part"; do
  fresh deb; echo x > "$packages/$f"
  put; refused 1 "$f" "the file $f"
  put --allow-missing; refused 1 "$f" "the file $f, allowed"
done
second="$packages/${debs[1]}"
fresh deb; : > "$second"
put --allow-missing; refused 1 "${debs[1]}" "an empty file"
fresh deb; rm "${second:?}"; mkdir "$second"
put --allow-missing; refused 1 "${debs[1]}" "a folder with a package's name"
fresh deb; rm "${second:?}"; ln -s "${debs[0]}" "$second"
put --allow-missing; refused 1 "${debs[1]}" "a link with a package's name"
fresh deb; echo x > "$packages/$pkg"
put --allow-missing; refused 1 "$pkg" "a file of a kind that is not yet there"
ok "another version, a ~, an unknown name or an empty file among the packages: exit 1"

# bad_image WORD WHAT
bad_image() { put --allow-missing; refused 1 "$1" "the image: $2"; }
fresh deb; rm -rf "${image:?}"; bad_image SHA256SUMS "no folder"
fresh deb; rm "${sums:?}"; bad_image SHA256SUMS "no SHA256SUMS"
for f in "$img" "$upd"; do
  fresh deb; rm "${image:?}/${f:?}"; bad_image "$f" "without $f"
  fresh deb; echo more >> "$image/$f"; bad_image "$f" "a wrong sum of $f"
done
fresh deb; echo x > "$image/x"; listed "$image" x >> "$sums"; bad_image SHA256SUMS "a third line"
fresh deb; echo >> "$sums"; bad_image SHA256SUMS "an empty third line"
fresh deb; printf x >> "$sums"; bad_image SHA256SUMS "a third line without its end"
fresh deb; listed "$image" "$img" > "$sums"; bad_image SHA256SUMS "one line"
fresh deb; listed "$image" "$upd" "$img" > "$sums"; bad_image SHA256SUMS "the other order"
fresh deb; sed 's/  / */' "$sums" > "$tmp/star"; cp "$tmp/star" "$sums"; bad_image SHA256SUMS "a star before the names"
fresh deb; awk '{ print toupper($1) "  " $2 }' "$sums" > "$tmp/upper"; cp "$tmp/upper" "$sums"
bad_image SHA256SUMS "sums in capitals"
fresh deb; image_folder 1.4; bad_image SHA256SUMS "another version"
fresh deb; image_folder "$v" beta2; bad_image SHA256SUMS "a label that is no commit"
fresh deb; mv "$image/$upd" "$image/link705-$v-abc1234-update.tar.gz"
listed "$image" "$img" "link705-$v-abc1234-update.tar.gz" > "$sums"; bad_image SHA256SUMS "a label in one name only"
ok "an image folder without its files, with a wrong sum, or with a third line: exit 1"

for more in '' --allow-missing; do
  fresh deb appimage; rm -rf "${arm:?}/appimage" "${amd:?}/appimage"
  put $more; refused 1 appimage/ "an AppImage without its sources $more"
  mkdir "$arm/appimage"
  put $more; refused 1 appimage/ "an AppImage with an empty folder $more"
  fresh deb mac; rm -rf "${mac:?}/mac"
  put $more; refused 1 mac/ "a Mac package without its sources $more"
  fresh deb; rm "${arm:?}/hamlib/hamlib-$commit.tar" "${amd:?}/hamlib/hamlib-$commit.tar"
  put $more; refused 1 "hamlib-$commit.tar" "a deb without Hamlib's archive $more"
  echo old > "$arm/hamlib/hamlib-fedcba9876543210fedcba9876543210fedcba98.tar"
  put $more; refused 1 "hamlib-$commit.tar" "Hamlib of another commit $more"
  fresh appimage; rm "${arm:?}/hamlib/hamlib-$commit.tar" "${amd:?}/hamlib/hamlib-$commit.tar"
  put $more; refused 1 "hamlib-$commit.tar" "an AppImage without Hamlib's archive $more"
  fresh mac; rm "${mac:?}/hamlib/hamlib-$commit.tar"
  put $more; refused 1 "hamlib-$commit.tar" "a Mac package without Hamlib's archive $more"
  fresh deb; rm -rf "${sources:?}"
  put $more; refused 1 "hamlib-$commit.tar" "no sources at all $more"
done
ok "an AppImage without appimage/, or any package without Hamlib's archive: exit 1, also with --allow-missing"

# with_list: the AppImage has its list of sources, and both jobs kept them all.
with_list() {
  local k=$tree/packaging/appimage d f
  fresh deb appimage
  mkdir -p "$tree/packaging/common"
  echo "common 2.0 https://example.invalid/a/common-2.0.tar.xz 0" > "$tree/packaging/common/sources.conf"
  printf '# a remark\n\ntool 1.2 https://example.invalid/tool-1.2.tar.gz 0\nother 1 https://example.invalid/other-1.tar.gz 0\n' > "$k/sources.conf"
  echo a > "$k/build-part.sh"; echo a > "$k/build_test.sh"; echo a > "$tree/deploy/some.patch"
  printf 'tool\ncommon\ndeploy/some.patch' > "$k/source-names"
  for d in "$arm" "$amd"; do
    for f in "${kept[@]}"; do echo "$f" > "$d/appimage/$f"; done
  done
}
kept=(tool-1.2.tar.gz common-2.0.tar.xz some.patch sources.conf build.sh build-part.sh)
with_list; put; done_well "an AppImage with all its sources"
for f in "${kept[@]}"; do
  for more in '' --allow-missing; do
    with_list; rm "$arm/appimage/$f" "$amd/appimage/$f"
    put $more; refused 1 "appimage/$f" "an AppImage without $f $more"
  done
done
with_list; printf '\nunknown\n' >> "$tree/packaging/appimage/source-names"
put; refused 1 unknown "a name that no sources.conf has"
with_list; : > "$tree/packaging/appimage/source-names"
put; refused 1 source-names "an empty source-names"
ok "appimage/ with one file of its list missing: exit 1, the file named, also with --allow-missing"

# The name fetch-source.sh keeps an archive under is the one asked for here.
with_list
cp "$here/../common/fetch-source.sh" "$tree/packaging/common/"
mkdir "$tmp/downloads"; echo "the tool" > "$tmp/downloads/tool-1.2.tar.gz"
sum=$(sha256 < "$tmp/downloads/tool-1.2.tar.gz")
echo "tool 1.2 https://example.invalid/tool-1.2.tar.gz ${sum%% *}" > "$tree/packaging/appimage/sources.conf"
: > "$tree/packaging/common/sources.conf"; echo tool > "$tree/packaging/appimage/source-names"
file=$(PACKAGE_DOWNLOADS="$tmp/downloads" "$BASH" "$tree/packaging/common/fetch-source.sh" tool appimage) || fail "fetch-source.sh failed"
rm "$arm/appimage/${file##*/}" "$amd/appimage/${file##*/}"
put; refused 1 "appimage/${file##*/}" "the archive fetch-source.sh gives"
ok "an archive is asked for by the name fetch-source.sh gives it"

fresh deb appimage; echo other > "$amd/appimage/tool-1.2.tar.gz"
put; refused 1 appimage/tool-1.2.tar.gz "two archives of one name"
put --allow-missing; refused 1 appimage/tool-1.2.tar.gz "two archives of one name, allowed"
fresh deb appimage; echo other > "$arm/hamlib/hamlib-$commit.tar"
put; refused 1 "hamlib/hamlib-$commit.tar" "two archives of Hamlib"
ok "the same source file with other bytes from two jobs: exit 1, the file named"

# odd WORD WHAT
odd() { put --allow-missing; refused 1 "$1" "among the sources: $2"; }
fresh deb; : > "$arm/hamlib/empty"; odd hamlib/empty "an empty file"
fresh deb; ln -s build-hamlib.sh "$arm/hamlib/link"; odd hamlib/link "a link"
fresh deb; mkdir "$arm/hamlib/folder"; odd hamlib/folder "a folder in a folder"
fresh deb; mkdir "$arm/other"; odd other "a folder of no kind"
fresh deb; mkdir "$sources/link705-package-sources-linux-riscv"; odd linux-riscv "a job of no target"
ok "an empty file, a link or an unknown folder among the sources: exit 1"

fresh deb appimage mac
put; done_well "package-sources"
cat > "$tmp/look.py" <<'EOF'
import sys, tarfile
for m in tarfile.open(sys.argv[1]):
    kind = "dir" if m.isdir() else "file" if m.isreg() else "other"
    print(m.name, kind, "%o" % m.mode, m.uid, m.gid, m.uname + m.gname, m.mtime)
with open(sys.argv[1], "rb") as f:
    raw = f.read(10)
print("header", raw[3], int.from_bytes(raw[4:8], "little"))
EOF
line() { echo "$top$1 $2 $3 0 0  1700000000"; }
{
  line '' dir 755; line /README.txt file 644
  for k in appimage hamlib mac; do
    line "/$k" dir 755
    if [ "$k" = hamlib ]; then
      line /hamlib/build-hamlib.sh file 755; line "/hamlib/hamlib-$commit.tar" file 644
    else
      line "/$k/build.sh" file 755; line "/$k/tool-1.2.tar.gz" file 644
    fi
  done
  echo "header 0 0"
} > "$tmp/want"
python3 -I "$tmp/look.py" "$out/$archive" > "$tmp/got" || fail "package-sources cannot be read"
cmp -s "$tmp/want" "$tmp/got" || fail "package-sources: $(diff "$tmp/want" "$tmp/got")"
[ "$(tar -xzOf "$out/$archive" "$top/hamlib/hamlib-$commit.tar")" = "the source of Hamlib" ] || fail "package-sources: other bytes"
cat > "$tmp/want" <<EOF
The source code of the GPL and LGPL parts of the Link705 $v packages,
exactly as they were built. You do not need it to run Link705.

hamlib/    Hamlib, rigctl and rigctld: in every package. GPL-2.0-or-later and LGPL-2.1-or-later.
appimage/  alsa-utils (GPL-2.0), and the AppImage runtime with libfuse (LGPL-2.1)
           and squashfuse: in the AppImage.
mac/       bash (GPL-3.0-or-later) and its patches: in the Mac package.

The packages were made from this commit of Link705's own source, which has
every build script: $head
A release's commit is at https://github.com/AC8L/Link705 under the release's tag.
EOF
readme | cmp -s - "$tmp/want" || fail "README.txt: $(readme)"
one=$(sha256 < "$out/$archive")
# Again, from files with other times and modes.
fresh deb appimage mac
find "$sources" -type f -exec touch -t 200101010101 {} + -exec chmod 600 {} +
put; done_well "package-sources again"
[ "$(sha256 < "$out/$archive")" = "$one" ] || fail "package-sources: twice gave two files"
no_out; SOURCE_DATE_EPOCH=1700000001; put; done_well "another time"
[ "$(sha256 < "$out/$archive")" != "$one" ] || fail "SOURCE_DATE_EPOCH is not used"
no_out; unset SOURCE_DATE_EPOCH
put; done_well "the commit's time"
[ "$(sha256 < "$out/$archive")" = "$one" ] || fail "without SOURCE_DATE_EPOCH the time is not the commit's"
export SOURCE_DATE_EPOCH=1700000000
no_out; rm -rf "${tree:?}/.git"
put; refused 2 commit "no commit to name"
ok "package-sources: exactly this list of members, owner 0, sorted; twice the same SHA-256"

fresh deb
mkdir "$tmp/bin"; printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/python3"; chmod +x "$tmp/bin/python3"
usual=$PATH; PATH="$tmp/bin:$PATH"; put; PATH=$usual
refused 1 "$archive" "package-sources cannot be written"
echo 'exit 1' > "$tree/packaging/release/release-notes.sh"
put; refused 1 notes "the notes cannot be made"
ok "a failure after OUT was made: exit 1, no OUT"

fresh deb
rest=(--image "$image" --packages "$packages" --sources "$sources")
run; refused 2 usage "no argument"
run --version "$v" "${rest[@]}"; refused 2 usage "no --out"
run --version "$v" "${rest[@]}" --out; refused 2 usage "--out without a value"
run --version "$v" "${rest[@]}" --out ""; refused 2 usage "an empty OUT"
run --version "$v" "${rest[@]}" --out "$out" --other; refused 2 usage "an unknown option"
for w in 'a b' ../x '1.4~beta1' -x; do
  run --version "$w" "${rest[@]}" --out "$out"; refused 2 "$w" "the version '$w'"
done
SOURCE_DATE_EPOCH=now; put; refused 2 now "a time that is no number"
SOURCE_DATE_EPOCH=1700000000
mkdir -p "$out"; echo mine > "$out/file"; put
[ "$rc" -eq 2 ] && [ "$(cat "$out/file")" = mine ] && [ "$(ls -A "$out")" = file ] || fail "OUT there already: exit $rc: $(said)"
no_out; mkdir "$tmp/new"; ln -s "$tmp/nowhere" "$out"; put
[ "$rc" -eq 2 ] && [ -L "$out" ] && [ ! -e "$tmp/nowhere" ] || fail "OUT a link to nowhere: exit $rc: $(said)"
ok "wrong use, or OUT there already: exit 2, and what was there stays"

echo "all release-files tests passed"
finished=yes
