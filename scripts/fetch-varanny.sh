#!/usr/bin/env bash
# scripts/fetch-varanny.sh [OUT]
#
# Gets the upstream Varanny launcher (https://github.com/islandmagic/varanny)
# for the card and puts the program at OUT/varanny (OUT default
# bin/linux-arm64; bin/ is not committed). The release zip for the version in
# deploy/varanny.version is downloaded to downloads/varanny-<version>-linux-arm64.zip
# only when it is not there, and checked against deploy/varanny.sha256; a file
# that does not match is deleted and the script exits 1 naming it. Only
# `varanny` is taken from the zip (not its sample varanny.json). A second run
# finds the zip in downloads/ and downloads nothing; it leaves an OUT/varanny
# that is the same file as it is. If downloads/ was emptied, the zip is
# downloaded again.
#
# Overrides, for the tests: VARANNY_VERSION_FILE, VARANNY_SHA_FILE,
# VARANNY_DOWNLOADS (the download directory).
#
# Exit codes: 0 done, 1 failed, 2 refused input.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "fetch-varanny: $1" >&2; exit "${2:-1}"; }
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -le 1 ] || die "usage: fetch-varanny.sh [OUT]" 2
out=${1:-$here/../bin/linux-arm64}
version_file=${VARANNY_VERSION_FILE:-$here/../deploy/varanny.version}
sha_file=${VARANNY_SHA_FILE:-$here/../deploy/varanny.sha256}
downloads=${VARANNY_DOWNLOADS:-$here/../downloads}

version=$(tr -d '[:space:]' < "$version_file")
[ -n "$version" ] || die "$version_file is empty"
asset=varanny-linux-arm64.zip
url=https://github.com/islandmagic/varanny/releases/download/$version/$asset
zip=$downloads/varanny-$version-linux-arm64.zip

mkdir -p "$out" "$downloads"
if [ ! -f "$zip" ]; then
  echo "fetch-varanny: downloading $url"
  curl -fL --proto =https --proto-redir =https -o "$zip" "$url" || { rm -f "$zip"; die "the download of $url failed"; }
fi
want=$(grep " $asset\$" "$sha_file" | cut -d' ' -f1)
[ -n "$want" ] || die "$sha_file has no line for $asset"
have=$(sha256 "$zip" | cut -d' ' -f1)
if [ "$have" != "$want" ]; then
  rm -f "$zip"
  die "$zip does not match $sha_file (deleted)"
fi

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
if command -v unzip >/dev/null; then
  unzip -o -j "$zip" varanny -d "$work" >/dev/null
else
  python3 -I -c 'import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
open(sys.argv[2], "wb").write(z.read("varanny"))' "$zip" "$work/varanny"
fi
[ -f "$work/varanny" ] || die "$zip holds no file named varanny"
if [ -x "$out/varanny" ] && cmp -s "$work/varanny" "$out/varanny"; then
  echo "fetch-varanny: $out/varanny is up to date ($version)"
  exit 0
fi
install -m 0755 "$work/varanny" "$out/varanny"
echo "fetch-varanny: $out/varanny ($version)"
