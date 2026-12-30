#!/usr/bin/env bash
# packaging/deb/tree.sh TARGET PROGRAMS DEST
#
# Writes the whole tree of the Debian package link705 as DEST:
#
#   DEBIAN/control, preinst, postinst, prerm, postrm
#   usr/lib/link705/                          what packaging/common/stage.sh makes
#   usr/lib/systemd/system/link705.service
#   usr/share/applications/link705.desktop
#   usr/share/doc/link705/copyright
#
# TARGET is linux-arm64 or linux-amd64. PROGRAMS is the folder
# build-programs.sh made. It needs no Docker and no dpkg.
#
# Of this folder only the files named here are taken. Folders and programs have
# mode 755 and other files 644, whatever they had and whatever the umask is.
# The files' owners and times are not set here.
#
# Exit codes: 0 done; 1 failed, also when stage.sh refuses, and then there is no
# DEST; 2 refused, with nothing done: wrong use, another target, a DEST that
# exists.
set -euo pipefail
unset CDPATH
umask 022
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
common=$here/../common
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 made=no
die() { echo "deb tree: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  if [ "$finished" != yes ]; then
    [ "$made" = no ] || rm -rf "${dest:?}"
    exit "$code"
  fi
}
trap clean_up EXIT

[ "$#" -eq 3 ] && [ -n "$2" ] && [ -n "$3" ] || die "usage: tree.sh TARGET PROGRAMS DEST" 2
case "$1" in
  linux-arm64|linux-amd64) arch=${1#linux-} ;;
  *) die "no deb is made for '$1': there are linux-arm64 and linux-amd64" 2 ;;
esac
case "$3" in /*) dest=$3 ;; *) dest=$PWD/$3 ;; esac
# With a slash at its end, a link that leads nowhere does not look like one.
while [[ "$dest" == ?*/ ]]; do dest=${dest%/}; done
[ ! -e "$dest" ] && [ ! -L "$dest" ] || die "$dest exists already; it is not written over" 2

mkdir -p "$(dirname "$dest")"
mkdir "$dest"
made=yes
mkdir -p "$dest/DEBIAN" "$dest/usr/lib/systemd/system" "$dest/usr/share/applications" "$dest/usr/share/doc/link705"
bash "$common/stage.sh" "$1" deb "$2" "$dest/usr/lib/link705" || die "usr/lib/link705 could not be made"

# put FILE FOLDER: this folder's FILE into FOLDER of the tree.
put() { install -m 644 "$here/$1" "$dest/$2/$1" || die "$2/$1 could not be made"; }
put link705.service usr/lib/systemd/system
put link705.desktop usr/share/applications
put copyright usr/share/doc/link705
for f in preinst postinst prerm postrm; do put "$f" DEBIAN; done

version=$(bash "$common/deb-version.sh" "$(cat "$dest/usr/lib/link705/share/version")") ||
  die "the version has no form for apt"

# Installed-Size: each file's size in whole KiB, rounded up, and 1 for each
# folder and link. What a disk uses for them differs from one to another.
size=$(cd "$dest" && find usr -type f -exec sh -c 'for f; do wc -c < "$f" || exit 1; done' sh {} + |
  awk '{ n += int(($1 + 1023) / 1024) } END { print n + 0 }') &&
  others=$(find "$dest/usr" ! -type f | wc -l) || die "the tree could not be counted"
size=$((size + others))

control=$dest/DEBIAN/control
sed -e "s/@VERSION@/$version/" -e "s/@ARCH@/$arch/" -e "s/@SIZE@/$size/" "$here/control.in" > "$control" ||
  die "the control file could not be made"
[ "$(grep -cE '@[A-Z]+@' "$control")" = 0 ] || die "a place in control.in was not filled"

# The files that are run as programs: dpkg runs the maintainer scripts, and the
# station and its launchers the others. The list decides, not the mode a file
# has in the checkout.
run=()
for f in preinst postinst prerm postrm; do run+=("$dest/DEBIAN/$f"); done
for f in bin/{varanny,xara,benchprobe} lib/hamlib/{rigctl,rigctld} lib/radio-config \
  lib/tci-{run,precheck} lib/varanny-{run,modem,cat,precheck}; do
  run+=("$dest/usr/lib/link705/$f")
done
# A folder made in one with setgid has it too, on Linux.
find "$dest" -type d -exec chmod ug-s,u=rwx,go=rx {} + &&
  find "$dest" -type f -exec chmod 644 {} + &&
  chmod 755 "${run[@]}" || die "the modes could not be set"
finished=yes
