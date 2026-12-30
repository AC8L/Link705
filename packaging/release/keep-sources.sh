#!/usr/bin/env bash
# packaging/release/keep-sources.sh TARGET PROGRAMS PACKAGES OUT
#
# Makes OUT, the source of the GPL and LGPL parts of the packages for TARGET
# (the targets are in packaging/common/targets.sh), to be published beside
# them. PROGRAMS is the folder build-programs.sh made, PACKAGES the one the
# packages were built into. What it holds decides:
#
#   any package       OUT/hamlib/    hamlib-<COMMIT>.tar of PROGRAMS, for the
#                     commit of deploy/hamlib.source, with hamlib.source,
#                     build-images.conf and build-hamlib.sh
#   a .AppImage       OUT/appimage/  what packaging/appimage/source-names
#                     names, sources.conf, and every build*.sh but the tests
#   a .pkg or .dmg    OUT/mac/       the same of packaging/mac
#   nothing           OUT is not made, and that is no failure
#   any other file    a failure: a build leaves nothing but its package, so
#                     this may be one whose name was changed
#
# The build scripts are there because the GPL counts "the scripts used to
# control compilation" as source.
#
# source-names has one name a line, and no comment or empty line: a name of
# sources.conf, whose archive fetch-source.sh gives and checks, or the path of
# a file in this repository, which has a / in it. Every file is kept under its
# own name without its folder; two different files of one name are a failure.
#
# Exit codes: 0 done, 1 failed, 2 refused: wrong use, an unknown target, no
# PROGRAMS or PACKAGES, an OUT that exists. A run that fails leaves no OUT.
set -euo pipefail
unset CDPATH
umask 022
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 made=no
die() { echo "keep-sources: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  if [ "$finished" != yes ]; then
    [ "$made" = no ] || rm -rf "${out:?}"
    exit "$code"
  fi
}
trap clean_up EXIT

[ "$#" -eq 4 ] && [ -n "$2" ] && [ -n "$3" ] && [ -n "$4" ] ||
  die "usage: keep-sources.sh TARGET PROGRAMS PACKAGES OUT" 2
. "$root/packaging/common/targets.sh"
. "$here/release-sources.sh"
use_target "$1"
[ -d "$2" ] && programs=$(cd "$2" && pwd) || die "there is no folder $2" 2
[ -d "$3" ] && packages=$(cd "$3" && pwd) || die "there is no folder $3" 2
case "$4" in /*) out=$4 ;; *) out=$PWD/$4 ;; esac
# With a slash at its end, a link that leads nowhere does not look like one.
while [[ "$out" == ?*/ ]]; do out=${out%/}; done
[ ! -e "$out" ] && [ ! -L "$out" ] || die "$out exists already" 2

any=no appimage=no mac=no
for file in "$packages"/*; do
  case "$file" in
    *.deb) any=yes ;;
    *.AppImage) any=yes appimage=yes ;;
    *.pkg|*.dmg) any=yes mac=yes ;;
    # In an empty folder the pattern itself comes here.
    *) [ ! -e "$file" ] && [ ! -L "$file" ] || die "$file has not the name of a package" ;;
  esac
done
if [ "$any" = no ]; then
  echo "keep-sources: there is no package for $target, so no source to keep"
  finished=yes
  exit 0
fi

# put FILE FOLDER: a copy of FILE in that folder of OUT.
put() {
  local to=$out/$2/${1##*/}
  [ -f "$1" ] && [ -s "$1" ] || die "$1 is missing or empty"
  if [ -e "$to" ]; then
    cmp -s "$1" "$to" || die "$2 would get two different files with the name ${1##*/}"
  else
    cp "$1" "$to" || die "$to could not be written"
  fi
}

# keep_kind KIND: what a package of that kind has besides Hamlib.
keep_kind() {
  local list name file
  list=$(source_list "$1") || exit 1
  mkdir "$out/$1" || die "$out/$1 could not be made"
  while IFS= read -r name; do
    case "$name" in
      */*) file=$root/$name ;;
      *) file=$(bash "$root/packaging/common/fetch-source.sh" "$name" "$1" < /dev/null) ||
        die "packaging/$1/source-names: there is no archive for '$name'" ;;
    esac
    put "$file" "$1"
  done <<< "$list"
}

commit=$(sed -n 's/^COMMIT=//p' "$root/deploy/hamlib.source") && [[ "$commit" =~ ^[0-9a-f]{40}$ ]] ||
  die "deploy/hamlib.source has no COMMIT= line of 40 hexadecimal digits"
mkdir -p "$(dirname "$out")"
mkdir "$out"
made=yes
mkdir "$out/hamlib"
for file in "$programs/hamlib/hamlib-$commit.tar" "$root/deploy/hamlib.source" \
  "$root/deploy/build-images.conf" "$root/scripts/build-hamlib.sh"; do
  put "$file" hamlib
done
[ "$appimage" = no ] || keep_kind appimage
[ "$mac" = no ] || keep_kind mac
echo "keep-sources: $out has the sources of the packages for $target"
finished=yes
