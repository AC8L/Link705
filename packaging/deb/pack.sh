#!/usr/bin/env bash
# packaging/deb/pack.sh TREE EPOCH
#
# Packs TREE, which tree.sh made, and writes the deb to standard output. All
# messages go to standard error. It needs dpkg-deb 1.21.9 or newer and GNU's
# tools; build.sh runs it in the pinned Debian image.
#
# The same tree and EPOCH give the same bytes with the same dpkg-deb: every
# owner is root and every time is EPOCH, in seconds since 1970; dpkg-deb puts
# the names in order; one thread and one level give one xz stream. The modes
# are TREE's.
#
# TREE is only read. DEBIAN/md5sums is written in a copy of it.
#
# Exit codes: 0 done; 1 failed; 2 refused, with nothing done: wrong use, an
# EPOCH that is not a number, a TREE without DEBIAN/control.
set -euo pipefail
export LC_ALL=C
umask 022
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 work=''
die() { echo "deb pack: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT

[ "$#" -eq 2 ] || die "usage: pack.sh TREE EPOCH" 2
[[ "$2" =~ ^[0-9]+$ ]] || die "the time '$2' is not a number of seconds" 2
[ -n "$1" ] && [ -f "$1/DEBIAN/control" ] || die "'$1' has no DEBIAN/control" 2
epoch=$2

work=$(mktemp -d) && [ -d "$work" ] || die "there is no folder to work in"
copy=$work/tree
cp -a "$1/." "$copy" || die "the tree could not be copied"
(cd "$copy" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' | sort -z | xargs -0 -r md5sum) > "$work/md5sums" &&
  cp "$work/md5sums" "$copy/DEBIAN/md5sums" || die "the checksums could not be made"
find "$copy" -exec touch -h -d "@$epoch" {} + || die "the times could not be set"
SOURCE_DATE_EPOCH=$epoch dpkg-deb --root-owner-group -Zxz -z6 --threads-max=1 --build "$copy" "$work/deb" >&2 ||
  die "dpkg-deb did not pack the tree"
cat "$work/deb" || die "the deb could not be written out"
finished=yes
