#!/usr/bin/env bash
# packaging/deb/build.sh TARGET PROGRAMS OUT
#
# Builds the Debian package OUT/link705-<VERSION>-linux-<arch>.deb and prints
# its name and its SHA-256. TARGET is linux-arm64 or linux-amd64. PROGRAMS is
# the folder build-programs.sh made. <VERSION> is the repository's VERSION as
# it is; only the control file has apt's form of it.
#
# tree.sh writes the package's tree in a temporary folder of bin/packages,
# which Docker on a Mac can see, and pack.sh packs it in the pinned Debian
# image, without a network. None of the package's programs is run, so any
# machine packs both.
#
# Every time in the package is SOURCE_DATE_EPOCH if it is set, else the time of
# the commit, so one commit gives the same file each time.
#
# Exit codes: 0 done; 1 failed, with OUT as it was; 2 refused, with nothing
# done: wrong use, another target, no folder PROGRAMS, no time to use.
set -euo pipefail
unset CDPATH
umask 022
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 work=''
die() { echo "deb build: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -eq 3 ] && [ -n "$2" ] && [ -n "$3" ] || die "usage: build.sh TARGET PROGRAMS OUT" 2
case "$1" in
  linux-arm64|linux-amd64) ;;
  *) die "no deb is made for '$1': there are linux-arm64 and linux-amd64" 2 ;;
esac
[ -d "$2" ] || die "there is no folder $2 with the programs" 2
case "$3" in /*) out=$3 ;; *) out=$PWD/$3 ;; esac
command -v docker >/dev/null || die "it needs Docker"
epoch=${SOURCE_DATE_EPOCH:-}
[ -n "$epoch" ] || epoch=$(git -C "$root" log -1 --format=%ct 2>/dev/null) ||
  die "there is no commit to take the time from; set SOURCE_DATE_EPOCH" 2
[[ "$epoch" =~ ^[0-9]+$ ]] || die "the time '$epoch' is not a number of seconds" 2
image=$(bash "$root/scripts/pinned-image.sh" DEBIAN) || die "there is no image to pack in"

mkdir -p "$root/bin/packages"
work=$(mktemp -d "$root/bin/packages/deb.XXXXXX") && [ -d "$work" ] || die "there is no folder to work in"
bash "$here/tree.sh" "$1" "$2" "$work/tree" || die "the package's tree could not be made"
version=$(cat "$work/tree/usr/lib/link705/share/version") || die "the version could not be read"
name=link705-$version-$1.deb
docker run --rm --network none -v "$work/tree":/tree:ro -v "$here":/deb:ro "$image" bash /deb/pack.sh /tree "$epoch" > "$work/deb" ||
  die "the tree could not be packed"
[ -s "$work/deb" ] || die "packing gave an empty file"
sum=$(sha256 < "$work/deb") || die "the checksum could not be made"
mkdir -p "$out" && mv -f "$work/deb" "$out/$name" || die "$out/$name could not be written"
echo "$name ${sum%% *}"
finished=yes
