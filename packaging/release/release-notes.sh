#!/usr/bin/env bash
# release-notes.sh VERSION DIR
#
# Prints the packages' section of a release's notes, in Markdown, for the
# package files of VERSION that DIR holds, or nothing when it holds none. A
# kind or a file that is not there is not named.
#
# Exit codes: 0 done; 2 wrong use, or a VERSION that is none.
set -euo pipefail

# The kinds nobody has tried on a radio, of deb, appimage and mac. One that was
# tried is taken out here and in docs/packages.md.
untried="deb appimage mac"

die() { echo "release-notes: $1" >&2; exit 2; }
[ "$#" -eq 2 ] || die "usage: release-notes.sh VERSION DIR"
version=$1 dir=$2
[[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z.+-]*$ ]] || die "'$version' is no version"
[ -d "$dir" ] || die "$dir is not a folder"
repo=https://github.com/AC8L/Link705

# either NAME WORD NAME WORD: those of the two files that are there, each with
# its word.
either() {
  local found=''
  while [ "$#" -gt 0 ]; do
    [ ! -f "$dir/$1" ] || found="$found${found:+ or }\`$1\` ($2)"
    shift 2
  done
  echo "$found"
}
deb=$(either "link705-$version-linux-arm64.deb" "a Pi" "link705-$version-linux-amd64.deb" "a PC")
appimage=$(either "link705-$version-linux-aarch64.AppImage" ARM "link705-$version-linux-x86_64.AppImage" "a PC")
mac=link705-$version-macos-arm64.pkg
[ -f "$dir/$mac" ] || mac=''
sources=link705-$version-package-sources.tar.gz

[ -n "$deb$appimage$mac" ] || exit 0

if [ -z "$mac" ]; then
  where="a Linux computer or a Pi that does other things"
elif [ -n "$deb$appimage" ]; then
  where="a Linux computer, a Pi that does other things, or a Mac"
else
  where="a Mac"
fi
cat <<END
### On $where (experimental)
New: Link705's pages, TCI Server and Varanny as a program on your own computer. A Link705 card needs none of these files.

These packages are experimental. The Link705 card on a Raspberry Pi Zero 2 W is the only fully tested way to run Link705 so far. That card is made from the ready image, or by a manual build on your own Raspberry Pi OS card with \`install.sh\`.

END
[ -z "$deb" ] || cat <<END
- **deb**, made for Debian 12 and 13, Raspberry Pi OS 12 and 13 (64-bit) and Ubuntu 24.04: $deb. Install with \`sudo apt install ./<file>\`.
END
[ -z "$appimage" ] || cat <<END
- **AppImage** for other Linux systems, without installation: $appimage. The guide says what it needs and how to start it.
END
[ -z "$mac" ] || cat <<END
- **Mac** with Apple Silicon, macOS 13 or later: \`$mac\`. It is not signed by Apple: the guide says how to open it.
END
cat <<END

Then open http://localhost:8705 on that computer. Guide, with what was tested: [Packages]($repo/blob/main/docs/packages.md).
END

list=''
for kind in $untried; do
  case "$kind" in
    deb) [ -z "$deb" ] || list="$list, deb" ;;
    appimage) [ -z "$appimage" ] || list="$list, AppImage" ;;
    mac) [ -z "$mac" ] || list="$list, Mac package" ;;
  esac
done
[ -z "$list" ] || printf '\nNot tried on a radio yet: %s.\n' "${list#, }"
[ ! -f "$dir/$sources" ] || printf '\n`%s` is the source code of the GPL and LGPL parts. You do not need it to run Link705.\n' "$sources"
