#!/usr/bin/env bash
# scripts/pinned-image.sh NAME [FILE]
#
# Prints the container image NAME (DEBIAN, GOLANG, BINFMT, UBUNTU) of FILE
# (default deploy/build-images.conf), for the builds that run in one. The file
# is read, never sourced: NAME must be there once, and its value must be an
# image with its full digest, <name>[:<tag>]@sha256:<64 hexadecimal digits>.
#
# Exit codes: 0 printed, 2 refused (nothing printed).
set -euo pipefail
export LC_ALL=C
die() { echo "pinned-image: $1" >&2; exit 2; }

[ "$#" -ge 1 ] && [ "$#" -le 2 ] && [[ "$1" =~ ^[A-Z]+$ ]] || die "usage: pinned-image.sh NAME [FILE]"
file=${2:-$(dirname "${BASH_SOURCE[0]}")/../deploy/build-images.conf}
[ -f "$file" ] || die "$file is missing"
# A name that is there twice gives two lines, which do not match.
image=$(sed -n "s/^$1=//p" "$file")
re='^[a-z0-9./-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$'
[[ "$image" != -* && "$image" =~ $re ]] || die "$file has no one $1= line with an image and its @sha256: digest"
printf '%s\n' "$image"
