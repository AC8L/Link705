#!/usr/bin/env bash
# stage-card.sh SRC DEST BIN_DIR [VERSION_TEXT]
#
# Makes the directory that scripts/install-card.sh installs from: DEST gets
# bin/ (every file of BIN_DIR), deploy/, web/link705web/, tci/link705tci/,
# VERSION and the four scripts install-card.sh needs, and, if these folders are
# beside BIN_DIR, hamlib/ (the five files of hamlib-arm64) and hamlib-stream/
# (the five files of hamlib-stream-arm64, the second Hamlib). SRC is the
# repository.
# VERSION is VERSION_TEXT if given, else SRC/VERSION. Python caches are left
# out.
#
# One script for every way onto a card (make card-install, install.sh, the
# image build and the update file), so that no way can forget a part: install.sh
# once lacked tci/, which install-card.sh requires.
#
# DEST must not exist yet: staging into an old directory would keep files
# that are no longer part of the release.
# Exit 0 done, 1 failed, 2 refused arguments (nothing done).
set -euo pipefail

usage() { echo "usage: stage-card.sh SRC DEST BIN_DIR [VERSION_TEXT]" >&2; exit 2; }
[ $# -ge 3 ] && [ $# -le 4 ] || usage
src=$1 dest=$2 bin=$3 version_text=${4-}

[ -d "$src" ] || { echo "stage-card: $src is not a directory" >&2; exit 2; }
[ -d "$bin" ] || { echo "stage-card: $bin is not a directory" >&2; exit 2; }
if [ -e "$dest" ] || [ -L "$dest" ]; then
  echo "stage-card: $dest exists already; it is not staged over" >&2
  exit 2
fi

mkdir -p "$dest/bin" "$dest/web" "$dest/tci" "$dest/scripts"
cp -a "$bin"/. "$dest/bin/"
# Sardar's Hamlib (build-hamlib.sh) is beside BIN_DIR, not in it: its programs
# do not go to /usr/local/bin. make build and install.sh put it
# there.
hamlib=$(dirname "$bin")/hamlib-arm64
if [ -d "$hamlib" ]; then
  mkdir "$dest/hamlib"
  for f in rigctl rigctld models.txt COPYING COPYING.LIB; do cp -a "$hamlib/$f" "$dest/hamlib/$f"; done
fi
# The second one, of Hamlib Streaming (build-hamlib.sh --stream), the same.
stream=$(dirname "$bin")/hamlib-stream-arm64
if [ -d "$stream" ]; then
  mkdir "$dest/hamlib-stream"
  for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do cp -a "$stream/$f" "$dest/hamlib-stream/$f"; done
fi
cp -a "$src/deploy" "$dest/deploy"
cp -a "$src/web/link705web" "$dest/web/link705web"
cp -a "$src/tci/link705tci" "$dest/tci/link705tci"
if [ -n "$version_text" ]; then
  printf '%s\n' "$version_text" > "$dest/VERSION"
else
  cp -a "$src/VERSION" "$dest/VERSION"
fi
for f in install-card.sh install-qft8.sh bridge-env-update.sh watch-cat.sh; do
  cp -a "$src/scripts/$f" "$dest/scripts/$f"
done
find "$dest" \( -name __pycache__ -o -name .pytest_cache \) -prune -exec rm -rf {} +
