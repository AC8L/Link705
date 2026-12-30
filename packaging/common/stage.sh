#!/usr/bin/env bash
# packaging/common/stage.sh TARGET KIND PROGRAMS DEST [VERSION_TEXT]
#
# Makes the tree every install package installs, HOME, as DEST:
#
#   bin/      varanny, xara, benchprobe
#   lib/      the card's launchers and radio-config, hamlib/, tci/, web/ and
#             station/; for appimage and mac also pylib/
#   python/, tools/   for appimage and mac
#   share/    radios/, defaults/, licenses/, hamlib-models.txt,
#             varanny-asound.conf, version, kind
#
# TARGET is one of targets.sh. KIND is deb or appimage, for a Linux target, or
# mac, for the Mac's. PROGRAMS is the folder build-programs.sh made; for
# appimage and mac it also has python/, pylib/ and tools/, which are taken
# whole. version is VERSION_TEXT if given, else the repository's VERSION.
#
# Of deploy/ only the files named here are taken, never a folder, so that no
# root helper, unit or sudo rule of the card can come along. In appimage and
# mac a first line that names the system's Python finds python3 on PATH
# instead; the repository's files are not changed.
#
# Programs have mode 755 and other files 644, whatever they had and whatever
# the umask is. Python's caches are left out. A link that leads out of DEST, or
# nowhere, is a failure.
#
# DEST must not exist yet: staging into an old folder would keep files that are
# no longer part of the package. A run that fails leaves none.
#
# Exit codes: 0 done, 1 failed, 2 refused, with nothing done: wrong use, an
# unknown target or kind, a pair that does not go together, a DEST that exists,
# a version text with a control character, a program missing.
set -euo pipefail
unset CDPATH
umask 022
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 work='' made=no
die() { echo "stage: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  if [ "$finished" != yes ]; then
    [ "$made" = no ] || rm -rf "${dest:?}"
    exit "$code"
  fi
}
trap clean_up EXIT

[ "$#" -ge 4 ] && [ "$#" -le 5 ] && [ -n "$3" ] && [ -n "$4" ] ||
  die "usage: stage.sh TARGET KIND PROGRAMS DEST [VERSION_TEXT]" 2
. "$here/targets.sh"
use_target "$1"
kind=$2 version_text=${5-}
case "$3" in /*) programs=$3 ;; *) programs=$PWD/$3 ;; esac
case "$4" in /*) dest=$4 ;; *) dest=$PWD/$4 ;; esac
# With a slash at its end, a link that leads nowhere does not look like one.
while [[ "$dest" == ?*/ ]]; do dest=${dest%/}; done
case "$kind" in
  deb) own=no ;;
  appimage|mac) own=yes ;;
  *) die "unknown kind '$kind': there are deb, appimage and mac" 2 ;;
esac
case "$kind:$target" in
  deb:linux-*|appimage:linux-*|mac:darwin-*) ;;
  *) die "$kind and $target do not go together" 2 ;;
esac
# The version is one line, which the pages show.
case "$version_text" in *[[:cntrl:]]*) die "the version text has a line end or another control character" 2 ;; esac
[ ! -e "$dest" ] && [ ! -L "$dest" ] || die "$dest exists already; it is not staged over" 2
for f in bin/varanny bin/xara bin/benchprobe hamlib/rigctl hamlib/rigctld \
  hamlib/models.txt hamlib/COPYING hamlib/COPYING.LIB; do
  [ -f "$programs/$f" ] && [ -s "$programs/$f" ] || die "$programs has no $f" 2
done
if [ "$own" = yes ]; then
  for f in python pylib tools; do
    [ -d "$programs/$f" ] && [ -n "$(ls -A "$programs/$f")" ] || die "$programs has no $f" 2
  done
fi

work=$(mktemp -d) && [ -d "$work" ] || die "there is no folder to work in"
mkdir -p "$(dirname "$dest")"
mkdir "$dest"
made=yes
lib=$dest/lib share=$dest/share
mkdir "$dest/bin" "$lib" "$lib/hamlib" "$lib/tci" "$lib/web" "$lib/station" \
  "$share" "$share/radios" "$share/defaults" "$share/licenses"

# put MODE FILE PLACE
put() { install -m "$1" "$2" "$3" || die "${3#"$dest/"} could not be made from $2"; }
# whole FOLDER PLACE: with its links as they are.
whole() { cp -a "$1" "$2" && chmod -R u=rwX,go=rX "$2" || die "${2#"$dest/"} could not be made from $1"; }

for f in varanny xara benchprobe; do put 755 "$programs/bin/$f" "$dest/bin/$f"; done
for f in rigctl rigctld; do put 755 "$programs/hamlib/$f" "$lib/hamlib/$f"; done

helpers=$root/deploy/helpers
for f in tci-run tci-precheck varanny-run varanny-modem varanny-cat varanny-precheck; do
  put 755 "$helpers/$f.sh" "$lib/$f"
done
put 644 "$helpers/tci-lib.sh" "$lib/tci-lib.sh"
put 755 "$helpers/radio-config.py" "$lib/radio-config"
whole "$root/tci/link705tci" "$lib/tci/link705tci"
whole "$root/web/link705web" "$lib/web/link705web"
whole "$root/station/link705station" "$lib/station/link705station"

if [ "$own" = yes ]; then
  # Before pylib is there: only Link705's own files are changed.
  find "$lib" -type f > "$work/files" || die "lib/ cannot be listed"
  while IFS= read -r f; do
    line=
    IFS= read -r line < "$f" || true
    [ "$line" = '#!/usr/bin/python3 -I' ] || continue
    # Into the same file, which keeps its mode.
    { echo '#!/usr/bin/env -S python3 -I' && tail -n +2 "$f"; } > "$work/changed" && cat "$work/changed" > "$f" ||
      die "the first line of ${f#"$dest/"} could not be changed"
  done < "$work/files"
  whole "$programs/pylib" "$lib/pylib"
  whole "$programs/python" "$dest/python"
  whole "$programs/tools" "$dest/tools"
fi

for f in qmx tx500mp; do put 644 "$root/deploy/radios/$f.model" "$share/radios/$f.model"; done
put 644 "$programs/hamlib/models.txt" "$share/hamlib-models.txt"
put 644 "$root/deploy/varanny-asound.conf" "$share/varanny-asound.conf"
for f in tci varanny; do put 644 "$root/deploy/$f.env.example" "$share/defaults/$f.env"; done
put 644 "$here/station.conf" "$share/defaults/station.conf"
echo "$kind" > "$share/kind"
if [ -n "$version_text" ]; then
  printf '%s\n' "$version_text" > "$share/version"
else
  put 644 "$root/VERSION" "$share/version"
fi

licenses=$share/licenses
put 644 "$here/THIRD-PARTY-LICENSES.txt" "$licenses/THIRD-PARTY-LICENSES.txt"
put 644 "$here/licenses/libraries-NOTICES.txt" "$licenses/libraries-NOTICES.txt"
put 644 "$root/LICENSE" "$licenses/LICENSE"
for f in xara varanny; do put 644 "$root/deploy/licenses/$f-LICENSE" "$licenses/$f-LICENSE"; done
for f in COPYING COPYING.LIB; do put 644 "$programs/hamlib/$f" "$licenses/hamlib-$f"; done
# The texts of what only this kind has.
if [ "$own" = yes ] && [ -d "$here/../$kind/licenses" ]; then
  for f in "$here/../$kind/licenses"/*; do
    [ ! -e "$licenses/${f##*/}" ] || die "two licences have the name ${f##*/}"
    put 644 "$f" "$licenses/${f##*/}"
  done
fi

find "$dest" \( -name __pycache__ -o -name .pytest_cache -o -name .DS_Store \) -prune -exec rm -rf {} + ||
  die "the caches could not be removed"

top=$(cd "$dest" && pwd -P)
find "$dest" -type l > "$work/links" || die "the links cannot be listed"
while IFS= read -r link; do
  name=${link#"$dest/"}
  to=$(readlink "$link") || die "the link $name cannot be read"
  case "$to" in /*) die "the link $name leads to $to, out of the tree" ;; esac
  [ -e "$link" ] || die "the link $name leads nowhere"
  if [ -d "$link" ]; then
    at=$(cd "$link" && pwd -P)
  else
    at=$(cd "$(dirname "$link")" && cd "./$(dirname "$to")" && pwd -P)
  fi || die "the link $name cannot be followed"
  case "$at/" in "$top"/*) ;; *) die "the link $name leads to $to, out of the tree" ;; esac
done < "$work/links"
finished=yes
