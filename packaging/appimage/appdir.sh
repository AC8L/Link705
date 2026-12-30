#!/usr/bin/env bash
# packaging/appimage/appdir.sh TARGET PROGRAMS DEST
#
# Makes the folder that is packed into the AppImage for TARGET (linux-arm64 or
# linux-amd64), as DEST:
#
#   AppRun, launch.py             what the runtime starts
#   link705.desktop, link705.png, .DirIcon, and the same picture in
#   usr/share/icons/hicolor/256x256/apps/
#   usr/lib/link705/              HOME, as stage.sh makes it from PROGRAMS
#
# Of HOME's python/ only what runs Link705 stays: no header files, no pip, no
# tests, no Tk. PROGRAMS itself is not changed. build-python.sh has stripped
# the programs and modules already.
#
# All of HOME's Python is compiled here, by the new Python itself: the AppImage
# is read-only when it runs, so what has no byte code would be compiled at every
# start. The byte code names /link705 as its folder and never looks at the
# source's time (unchecked-hash).
#
# DEST must not exist, its folder must, and be PROGRAMS or below it: the new
# Python runs in a container that can write nowhere else (run_new_python of
# packaging/common/python-linux.sh). Programs and folders get mode 755, other
# files 644. A setuid file, a file others can write to, a file that names the
# repository's folder, PROGRAMS or a temporary folder (/tmp/tmp.), and a library
# that must be the system's (libasound) or is not needed (libssl, libcrypto) are
# each a failure. One that fails leaves no DEST.
#
# Exit codes: 0 done, 1 failed, 2 refused, with nothing done: wrong use, an
# unknown target, a DEST that exists or is elsewhere, a program missing.
set -euo pipefail
unset CDPATH
umask 022
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
common=$root/packaging/common
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 made=no dest=
die() { echo "appdir: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ "$finished" != yes ] || return 0
  [ "$made" = no ] || rm -rf "${dest:?}"
  exit "$code"
}
trap clean_up EXIT

[ "$#" -eq 3 ] && [ -n "$2" ] && [ -n "$3" ] || die "usage: appdir.sh TARGET PROGRAMS DEST" 2
. "$common/targets.sh"
use_target "$1"
[ -n "$elf" ] || die "there is no AppImage for $target" 2
. "$common/python-linux.sh"
[ -d "$2" ] && programs=$(cd "$2" && pwd -P) || die "there is no folder $2" 2
name=$(basename "$3")
case "$name" in .|..|/) die "$3 is no name for a new folder" 2 ;; esac
folder=$(dirname "$3")
[ -d "$folder" ] && folder=$(cd "$folder" && pwd -P) || die "there is no folder for $3" 2
case "$folder/" in "$programs"/*) ;; *) die "$3 is not below $programs" 2 ;; esac
dest=$folder/$name
[ ! -e "$dest" ] && [ ! -L "$dest" ] || die "$dest exists already" 2

made=yes
rc=0
home=$dest/usr/lib/link705
bash "$common/stage.sh" "$target" appimage "$programs" "$home" || rc=$?
[ "$rc" -eq 0 ] || die "stage.sh did not make HOME (exit $rc)" "$([ "$rc" -eq 2 ] && echo 2 || echo 1)"

python=$home/python lib=$home/python/lib/python3.13
[ -x "$python/bin/python3.13" ] && [ -f "$lib/os.py" ] && [ -d "$lib/lib-dynload" ] && [ -d "$lib/site-packages" ] ||
  die "python/ is not the Python 3.13 this script knows"
find "$python/bin" -mindepth 1 ! -name python3 ! -name python3.13 -exec rm -rf {} + &&
  find "$python/lib" -mindepth 1 -maxdepth 1 -name 'libpython*' -exec rm -rf {} + &&
  find "$lib/site-packages" -mindepth 1 -maxdepth 1 -exec rm -rf {} + &&
  find "$lib" -mindepth 1 -maxdepth 1 -name 'config-3.13*' -exec rm -rf {} + &&
  rm -rf "${python:?}/include" "${python:?}/share" "${python:?}/lib/pkgconfig" ||
  die "python/ could not be cut down"
for part in ensurepip idlelib tkinter turtledemo test pydoc_data; do rm -rf "${lib:?}/${part:?}"; done

put() { install -m "$1" "$here/$2" "$dest/$3" || die "$3 could not be made"; }
icons=usr/share/icons/hicolor/256x256/apps
mkdir -p "$dest/$icons"
put 755 AppRun AppRun
put 644 launch.py launch.py
put 644 link705.desktop link705.desktop
for place in link705.png .DirIcon "$icons/link705.png"; do put 644 link705.png "$place"; done

find "$dest" -name __pycache__ -prune -exec rm -rf {} + || die "the old byte code could not be removed"
said=$(run_new_python "$target" "$programs" -I -B -m compileall -q -j1 --invalidation-mode unchecked-hash \
  -s "$dest" -p /link705 "$python" "$home/lib/station" "$home/lib/web" "$home/lib/tci" "$home/lib/pylib" 2>&1) ||
  { printf '%s\n' "$said" >&2; die "the new Python did not compile the tree"; }
[ -n "$(find "$python" -name '*.pyc' -print)" ] || die "the new Python left no byte code"
chmod -R u=rwX,go=rX "$dest" || die "the modes could not be set"

# none WHAT FIND-ARGS...: nothing in the tree is so.
none() {
  local what=$1 found; shift
  found=$(find "$dest" "$@" -print) || die "the tree cannot be looked through"
  [ -z "$found" ] || die "$what: $found"
}
none "a file runs as its owner" ! -type l \( -perm -4000 -o -perm -2000 \)
none "others can write" ! -type l \( -perm -020 -o -perm -002 \)
none "neither a file, a folder nor a link" ! -type f ! -type d ! -type l
none "a library that does not belong in it" \( -name 'libasound*' -o -name 'libssl*' -o -name 'libcrypto*' \)
# /tmp/tmp. begins the name of a folder of mktemp's on Linux: a program built in
# one can name it, and is another program each time.
for path in "$root/" "$programs/" /tmp/tmp.; do
  rc=0
  found=$(LC_ALL=C grep -rlaF -e "$path" "$dest") || rc=$?
  [ "$rc" -eq 1 ] || die "a file names $path, or grep failed (exit $rc): $found"
done
finished=yes
