#!/usr/bin/env bash
# Tests for keep-sources.sh. It runs in a repository of its own, with made-up
# files and a fetch-source.sh that logs and gives small ones. Of the real
# repository only the lists of names are read. No test uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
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
[ -f "$here/keep-sources.sh" ] || fail "packaging/release/keep-sources.sh is missing"

commit=0123456789abcdef0123456789abcdef01234567
other=fedcba9876543210fedcba9876543210fedcba98
# The folder's name has a space, as a checkout's may.
tree="$tmp/a tree" log="$tmp/fetched"
names="$tree/packaging/appimage/source-names"
packages="$tmp/packages" programs="$tmp/programs" out="$tmp/new/sources"

# fresh PACKAGE...: the repository, the programs, and these package files.
fresh() {
  local k f
  rm -rf "${tree:?}" "${packages:?}" "${programs:?}" "$tmp/new"
  mkdir -p "$tree/packaging/common" "$tree/packaging/release" "$tree/deploy" "$tree/scripts" "$packages" "$programs/hamlib"
  cp "$here/keep-sources.sh" "$here/release-sources.sh" "$repo/packaging/common/targets.sh" "$tree/packaging/release/"
  mv "$tree/packaging/release/targets.sh" "$tree/packaging/common/"
  printf 'REPO=https://example.invalid/Hamlib.git\nCOMMIT=%s\n' "$commit" > "$tree/deploy/hamlib.source"
  echo "the images" > "$tree/deploy/build-images.conf"
  echo "the build of Hamlib" > "$tree/scripts/build-hamlib.sh"
  echo "the source of Hamlib" > "$programs/hamlib/hamlib-$commit.tar"
  echo "a program" > "$programs/hamlib/rigctl"
  # It reads its input too, which must not be the list of names.
  cat > "$tree/packaging/common/fetch-source.sh" <<EOF
cat > /dev/null
echo "\$*" >> "$log"
case "\$1" in unknown|''|*[!a-z0-9._-]*) echo "fetch-source: no sources.conf has \$1" >&2; exit 2 ;; esac
mkdir -p "$tmp/downloads"
echo "archive \$1 of \$2" > "$tmp/downloads/\$1-1.2.tar.gz"
echo "$tmp/downloads/\$1-1.2.tar.gz"
EOF
  for k in appimage mac; do
    mkdir -p "$tree/packaging/$k"
    for f in sources.conf build.sh build-part.sh build_test.sh build-part_test.sh test.sh launch.py; do
      echo "$k $f" > "$tree/packaging/$k/$f"
    done
  done
  echo "a patch" > "$tree/packaging/appimage/some.patch"
  # A build script may be named as well; it is still kept once.
  printf '%s\n' tool runtime packaging/appimage/some.patch packaging/appimage/build-part.sh > "$names"
  printf '%s\n' bash bash-patch-001 bash-patch-002 bash-patch-003 > "$tree/packaging/mac/source-names"
  for f in "$@"; do echo "a package" > "$packages/$f"; done
  : > "$log"
}
run() {
  bash "$tree/packaging/release/keep-sources.sh" "$@" > "$tmp/stdout" 2> "$tmp/err"; rc=$?
}
keep() { run "$1" "$programs" "$packages" "$out"; }
said() { cat "$tmp/stdout" "$tmp/err"; }
# holds NAME...: OUT holds these files, given in order, and nothing else.
holds() {
  [ "$rc" -eq 0 ] || fail "exit $rc: $(said)"
  [ "$(cd "$out" && find . ! -type d | sed 's|^\./||' | LC_ALL=C sort)" = "$(printf '%s\n' "$@")" ] ||
    fail "the folder holds: $(cd "$out" && find . ! -type d | LC_ALL=C sort)"
}
hamlib=(hamlib/build-hamlib.sh hamlib/build-images.conf "hamlib/hamlib-$commit.tar" hamlib/hamlib.source)
# refused EXIT WORD WHAT: that exit code, the word in the message, no folder.
refused() {
  [ "$rc" -eq "$1" ] || fail "$3: exit $rc: $(said)"
  grep -q -F -e "$2" "$tmp/err" || fail "$3: it does not name $2: $(said)"
  [ ! -e "$out" ] || fail "$3: a folder is left"
}

fresh link705-1.0-linux-arm64.deb
keep linux-arm64
holds "${hamlib[@]}"
[ "$(ls "$out")" = hamlib ] || fail "a deb alone: there is also: $(ls "$out")"
cmp -s "$out/hamlib/hamlib-$commit.tar" "$programs/hamlib/hamlib-$commit.tar" &&
  cmp -s "$out/hamlib/hamlib.source" "$tree/deploy/hamlib.source" &&
  cmp -s "$out/hamlib/build-images.conf" "$tree/deploy/build-images.conf" &&
  cmp -s "$out/hamlib/build-hamlib.sh" "$tree/scripts/build-hamlib.sh" || fail "hamlib/ has other bytes"
[ ! -s "$log" ] || fail "a deb alone: fetched: $(cat "$log")"
ok "a deb alone: hamlib/ and nothing else"

fresh link705-1.0-linux-arm64.deb link705-1.0-linux-aarch64.AppImage
keep linux-arm64
holds appimage/build-part.sh appimage/build.sh appimage/runtime-1.2.tar.gz appimage/some.patch \
  appimage/sources.conf appimage/tool-1.2.tar.gz "${hamlib[@]}"
[ "$(cat "$log")" = $'tool appimage\nruntime appimage' ] || fail "an AppImage: fetched: $(cat "$log")"
[ "$(cat "$out/appimage/tool-1.2.tar.gz")" = "archive tool of appimage" ] &&
  cmp -s "$out/appimage/some.patch" "$tree/packaging/appimage/some.patch" &&
  cmp -s "$out/appimage/sources.conf" "$tree/packaging/appimage/sources.conf" || fail "appimage/ has other bytes"
# The last name counts without a line end too.
printf 'tool\nruntime' > "$names"; rm -rf "$out"
keep linux-arm64
[ "$rc" -eq 0 ] && [ -f "$out/appimage/runtime-1.2.tar.gz" ] || fail "a last line without its end: exit $rc: $(said)"
ok "an AppImage: hamlib/ and appimage/ with every name of source-names, the patch, sources.conf and the build scripts, no test"

for suffix in pkg dmg; do
  fresh "link705-1.0-macos-arm64.$suffix"
  keep darwin-arm64
  holds "${hamlib[@]}" mac/bash-1.2.tar.gz mac/bash-patch-001-1.2.tar.gz mac/bash-patch-002-1.2.tar.gz \
    mac/bash-patch-003-1.2.tar.gz mac/build-part.sh mac/build.sh mac/sources.conf
  [ "$(head -n 1 "$log")" = "bash mac" ] || fail "a Mac package: fetched: $(cat "$log")"
done
ok "a Mac package: bash and all its patches"

fresh
rm "$tree/packaging/mac/source-names" "$names" "$programs/hamlib/hamlib-$commit.tar"
for t in linux-arm64 linux-amd64 darwin-arm64; do
  keep "$t"
  [ "$rc" -eq 0 ] && [ ! -e "$tmp/new" ] || fail "no package for $t: exit $rc: $(said)"
  [ "$(said | wc -l | tr -d ' ')" = 1 ] || fail "no package for $t: it says: $(said)"
done
ok "no package: no folder, exit 0"

for name in link705-1.0.appimage link705-1.0-linux-arm64.deb.part; do
  fresh "$name"; keep linux-arm64
  refused 1 "$name" "only $name"
  fresh link705-1.0-linux-arm64.deb "$name"; keep linux-arm64
  refused 1 "$name" "a deb and $name"
done
ok "a file that is no package by its name: exit 1, the file named, no folder left"

deb=link705-1.0-linux-amd64.deb image=link705-1.0-linux-x86_64.AppImage
fresh "$deb"; rm "$programs/hamlib/hamlib-$commit.tar"; keep linux-amd64
refused 1 "hamlib-$commit.tar" "no archive of Hamlib"
echo old > "$programs/hamlib/hamlib-$other.tar"; keep linux-amd64
refused 1 "hamlib-$commit.tar" "an archive of another commit"
: > "$programs/hamlib/hamlib-$commit.tar"; keep linux-amd64
refused 1 "hamlib-$commit.tar" "an empty archive"
fresh "$deb"; echo "COMMIT=main" > "$tree/deploy/hamlib.source"; keep linux-amd64
refused 1 hamlib.source "no commit in hamlib.source"
ok "Hamlib's archive is missing, or is of another commit than deploy/hamlib.source: exit 1, no folder left"

echo outside > "$tmp/outside"
for name in unknown packaging/appimage/none.patch packaging/appimage \
  ../outside packaging/../../outside packaging/appimage/.. .. "$tmp/outside" '' '# a comment'; do
  fresh "$image"; echo "$name" >> "$names"; keep linux-amd64
  refused 1 "$name" "the name '$name'"
done
ok "a name that fetch-source.sh refuses, a path that is not there, a path with .. or a leading /: exit 1, no folder left"

fresh "$image"; rm "$names"; keep linux-amd64
refused 1 source-names "an AppImage without source-names"
: > "$names"; keep linux-amd64
refused 1 source-names "an empty source-names"
fresh "$image"; rm "$tree/packaging/appimage/sources.conf"; keep linux-amd64
refused 1 sources.conf "an AppImage without sources.conf"
fresh "$image"; echo "another patch" > "$tree/deploy/some.patch"; echo deploy/some.patch >> "$names"; keep linux-amd64
refused 1 some.patch "two files of one name"
ok "an AppImage without its lists, or two different files of one name: exit 1, no folder left"

fresh "$deb"
run linux-amd64 "$programs" "$packages"; refused 2 usage "three arguments"
run linux-amd64 "$programs" "$packages" ""; refused 2 usage "an empty OUT"
keep linux-riscv; refused 2 linux-riscv "an unknown target"
run linux-amd64 "$tmp/none" "$packages" "$out"; refused 2 "$tmp/none" "no PROGRAMS"
run linux-amd64 "$programs" "$tmp/none" "$out"; refused 2 "$tmp/none" "no PACKAGES"
mkdir -p "$out"; echo mine > "$out/file"; keep linux-amd64
[ "$rc" -eq 2 ] && [ "$(cat "$out/file")" = mine ] && [ "$(ls "$out")" = file ] || fail "OUT there already: exit $rc: $(said)"
rm -rf "$out"; ln -s "$tmp/nowhere" "$out"; keep linux-amd64
[ "$rc" -eq 2 ] && [ -L "$out" ] && [ ! -e "$tmp/nowhere" ] || fail "OUT a link to nowhere: exit $rc: $(said)"
ok "wrong use, an unknown target, or OUT there already: exit 2, and what was there stays"

# The deb has no list: of its programs only Hamlib is GPL or LGPL.
skipped=
for k in appimage mac; do
  dir="$repo/packaging/$k"
  if grep -q 'not yet' "$dir/build.sh"; then skipped="$skipped, $k is not yet there"; continue; fi
  [ -s "$dir/source-names" ] || fail "packaging/$k is ready and has no source-names"
  while IFS= read -r name || [ -n "$name" ]; do
    case "$name" in
      */*) [ -f "$repo/$name" ] || fail "packaging/$k/source-names: there is no $name" ;;
      *) [ "$(cut -d' ' -f1 "$dir/sources.conf" | grep -c -x -F -e "$name")" = 1 ] ||
        fail "packaging/$k/source-names: sources.conf has not one line for '$name'" ;;
    esac
  done < "$dir/source-names"
done
ok "in the real repository: every kind that is ready has a source-names, and all its names are lines of its sources.conf$skipped"

echo "all keep-sources tests passed"
finished=yes
