#!/usr/bin/env bash
# Install a qFT8 archive on the Pi. Run as root (via sudo):
#
#   install-qft8.sh <archive.tar.gz> <sha256-file>
#
# The archive is checked against its line in the sha256 file before anything
# is touched. It is then unpacked to /opt/qft8/<archive name>/, and
# /opt/qft8/current is pointed at the directory that holds the qFT8
# executable. A refused archive leaves an existing install as it was.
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
rm -rf "${root:?}/$name"
mv "$new" "$root/$name"
trap - EXIT

target="$root/$name"
[[ "$reldir" == "." ]] || target="$target/$reldir"
ln -sfn "$target" "$root/current"

echo "installed $file; $root/current -> $target"
