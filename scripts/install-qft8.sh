#!/usr/bin/env bash
# Install a qFT8 archive on the Pi. Run as root (via sudo):
#
#   install-qft8.sh <archive.tar.gz> <sha256-file>
#
# The archive is checked against its line in the sha256 file before anything
# is touched. It is then unpacked to /opt/qft8/<archive name>/, and
# /opt/qft8/current is pointed at the directory that holds the qFT8
# executable. A refused archive leaves an existing install as it was.
# The unpacked files are written to the card (sync) before current is
# switched, and the switch is written after it, so that a power cut never
# leaves current on a program whose bytes were still in memory. A sync that
# fails stops the install.
# current is switched through a new link and a rename, so it is never missing.
# A version that is installed again and is whole on the card is left as it is.
# Safe to run twice. QFT8_ROOT overrides /opt/qft8 (used by the tests).
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: install-qft8.sh <archive.tar.gz> <sha256-file>" >&2
  exit 1
fi

tarball="$1"
sums="$2"
root="${QFT8_ROOT:-/opt/qft8}"
file="$(basename "$tarball")"
name="${file%.tar.gz}"

if [[ ! -f "$tarball" || ! -f "$sums" ]]; then
  echo "install-qft8: $tarball or $sums not found" >&2
  exit 1
fi

# Verify first. Only the line for this archive is used, so the sha256 file
# may list other files that are not here.
line="$(awk -v f="$file" '$2 == f || $2 == "*" f' "$sums")"
if [[ -z "$line" ]]; then
  echo "install-qft8: no checksum for $file in $sums; refusing to install" >&2
  exit 1
fi
if ! (cd "$(dirname "$tarball")" && printf '%s\n' "$line" | sha256sum -c - >/dev/null 2>&1); then
  echo "install-qft8: checksum of $file does not match $sums; refusing to install" >&2
  exit 1
fi

mkdir -p "$root"
new="$root/$name.new"
rm -rf "$new"
mkdir "$new"
cleanup() { rm -rf "$new"; }
trap cleanup EXIT

tar -xzf "$tarball" -C "$new" --no-same-owner

exes="$(find "$new" -mindepth 1 -maxdepth 2 -type f -name qFT8 -perm -u+x)"
count="$(printf '%s' "$exes" | grep -c . || true)"
if [[ "$count" -ne 1 ]]; then
  echo "install-qft8: expected one qFT8 executable in $file, found $count; refusing to install" >&2
  exit 1
fi
rel="${exes#"$new"/}"
reldir="$(dirname "$rel")"

chmod -R a+rX "$new"
# On the card before anything in use is touched.
sync
# A directory of this name already on the card (this version installed again)
# cannot be swapped for the new one in one step. If its files are the same as
# the archive's and its program can run, it is left alone, so the directory
# current may point into is never removed while it is whole. Only a copy that
# differs (damaged, cut short) is removed and made again.
old="$root/$name"
if [[ -d "$old" && ! -L "$old" && -f "$old/$rel" && -x "$old/$rel" ]] && diff -r "$old" "$new" >/dev/null 2>&1; then
  rm -rf "$new"
else
  rm -rf "${root:?}/$name"
  mv "$new" "$root/$name"
fi
trap - EXIT

target="$root/$name"
[[ "$reldir" == "." ]] || target="$target/$reldir"
# Through a new link and a rename, so that current is never missing: "ln -sfn"
# removes the link before it makes it again. GNU mv (the card) needs -T, BSD
# mv (the tests on a Mac) -h, not to move into the directory current points at.
link="$root/current.new"
rm -rf "$link"
ln -s "$target" "$link"
mv -T "$link" "$root/current" 2>/dev/null || mv -h "$link" "$root/current" 2>/dev/null || {
  rm -f "$link"
  echo "install-qft8: $root/current could not be pointed at $target" >&2
  exit 1
}
sync

echo "installed $file; $root/current -> $target"
