#!/usr/bin/env bash
# packaging/common/fetch-source.sh NAME [KIND]
#
# Prints the path of the source archive NAME, downloading it first if it is
# not there. NAME is looked up in packaging/common/sources.conf and, with KIND
# (deb, appimage or mac), in packaging/<KIND>/sources.conf as well. Their lines
# are "NAME VERSION URL SHA256" with one space between them; an empty line and
# one that begins with # say nothing.
#
# The archive is kept in downloads/packages/ (not committed), or in the folder
# PACKAGE_DOWNLOADS names, under the last part of its URL. Its SHA-256 is
# checked every time, also when it was there already; a file with another one
# is removed.
#
# Exit codes: 0 printed, 1 the download failed or the checksum is wrong,
# 2 refused: a name that is unknown or there twice, a malformed line, wrong use.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "fetch-source: $1" >&2; exit "${2:-1}"; }
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? can be 0 in the trap,
# and the script would end with that. Any other exit code stays as it is.
finished=no part=
clean_up() {
  local rc=$?
  [ -z "$part" ] || rm -f "$part"
  [ "$finished" = yes ] || [ "$rc" -ne 0 ] || exit 1
}
trap clean_up EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

name_re='^[a-z0-9][a-z0-9._-]*$'
[ "$#" -ge 1 ] && [ "$#" -le 2 ] && [[ "$1" =~ $name_re ]] || die "usage: fetch-source.sh NAME [KIND]" 2
name=$1
files=("$here/sources.conf")
if [ "$#" -eq 2 ]; then
  [[ "$2" =~ ^[a-z]+$ ]] && [ "$2" != common ] && [ -d "$here/../$2" ] || die "there is no package kind $2" 2
  [ ! -f "$here/../$2/sources.conf" ] || files+=("$here/../$2/sources.conf")
fi

line_re='^([a-z0-9][a-z0-9._-]*) ([A-Za-z0-9][A-Za-z0-9._+-]*) (https://[A-Za-z0-9.-]+/([A-Za-z0-9._+-]+/)*([A-Za-z0-9][A-Za-z0-9._+-]*)) ([0-9a-f]{64})$'
found=0 url='' file='' want=''
for f in "${files[@]}"; do
  [ -f "$f" ] || die "$f is missing" 2
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    [[ "$line" =~ $line_re ]] || die "$f has a line that is not NAME VERSION URL SHA256: $line" 2
    [ "${BASH_REMATCH[1]}" = "$name" ] || continue
    found=$((found + 1))
    url=${BASH_REMATCH[3]} file=${BASH_REMATCH[5]} want=${BASH_REMATCH[6]}
  done < "$f"
done
[ "$found" -ne 0 ] || die "no sources.conf has $name" 2
[ "$found" -eq 1 ] || die "$name is in sources.conf more than once" 2

# right FILE: its SHA-256 is the pinned one.
right() { [ "$(sha256 < "$1" | cut -d' ' -f1)" = "$want" ]; }

dir=${PACKAGE_DOWNLOADS:-$here/../../downloads/packages}
mkdir -p "$dir"
dir=$(cd "$dir" && pwd)
if [ -e "$dir/$file" ]; then
  right "$dir/$file" || { rm -f "$dir/$file"; die "$dir/$file did not have the SHA-256 of sources.conf"; }
else
  command -v curl >/dev/null || die "curl is needed to download $url"
  part=$(mktemp "$dir/.part.XXXXXX")
  echo "fetch-source: downloading $url" >&2
  curl -fsSL --proto '=https' --proto-redir '=https' --retry 3 -o "$part" "$url" || die "could not download $url"
  right "$part" || die "$url does not have the SHA-256 of sources.conf"
  chmod 644 "$part"
  mv "$part" "$dir/$file"
fi
printf '%s\n' "$dir/$file"
finished=yes
