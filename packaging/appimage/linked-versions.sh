#!/usr/bin/env bash
# packaging/appimage/linked-versions.sh FILE
#
# Compares what Alpine linked into the runtime, the first part of FILE (the
# .versions file of build-runtime.sh), with the versions in
# packaging/common/THIRD-PARTY-LICENSES.txt, which the texts in licenses/ were
# taken from. Alpine's packages are not pinned, so a build can get newer ones:
# each that differs is named, and is no failure. Clang is passed over: it
# compiles, and nothing of its own is linked in.
#
# Exit codes: 0 every library has its text, 1 one has none, one of the list is
# not in FILE, or a file cannot be read, 2 wrong use.
set -euo pipefail
export LC_ALL=C
# finished is set just before each end that is meant: when bash 3.2, macOS's
# own, ends a script for an unset name, $? can be 0 in the trap.
finished=no
trap '[ "$finished" = yes ] || exit 1' EXIT
stop() { echo "linked-versions: $1" >&2; finished=yes; exit "$2"; }
[ "$#" -eq 1 ] && [ -n "$1" ] || stop "usage: linked-versions.sh FILE" 2
list=$(dirname "${BASH_SOURCE[0]}")/../common/THIRD-PARTY-LICENSES.txt
[ -f "$1" ] && [ -f "$list" ] || stop "$1 or $list is missing" 1

seen=' ' package_re='^(.+)-([0-9][^-]*)-r[0-9]+$'
while IFS= read -r line && [ -n "$line" ]; do
  [[ "$line" =~ $package_re ]] || stop "'$line' is no package with its version" 1
  version=${BASH_REMATCH[2]}
  case "${BASH_REMATCH[1]}" in
    musl|gcc) name=${BASH_REMATCH[1]} ;;
    zlib-static) name=zlib ;;
    zstd-static) name=zstd ;;
    mimalloc2-dev) name=mimalloc ;;
    clang[0-9]*) continue ;;
    *) stop "$line is linked into the runtime and has no licence text" 1 ;;
  esac
  seen="$seen$name "
  grep -qF "    $name $version " "$list" ||
    echo "linked-versions: the runtime has $name $version, and its licence text is of another version: look whether licenses/$name still holds" >&2
done < "$1"
for name in musl zlib zstd mimalloc gcc; do
  [[ "$seen" == *" $name "* ]] || stop "$1 does not name $name" 1
done
finished=yes
