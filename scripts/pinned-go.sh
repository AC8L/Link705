#!/usr/bin/env bash
# scripts/pinned-go.sh [SRC]
# scripts/pinned-go.sh --archive [SRC]
# scripts/pinned-go.sh --pick SRC GO...
#
# The one Go that builds Link705: the "toolchain" line of SRC/go.mod (SRC is
# this repository if not given). The Makefile, install.sh,
# image/docker-build.sh and the workflow all ask here.
#
#   (nothing)   prints it, as go1.25.14
#   --archive   prints "<file> <SHA-256>" of the archive install.sh downloads
#               from go.dev, from SRC/deploy/go.sha256: one line, which must
#               name <toolchain>.linux-arm64.tar.gz
#   --pick      prints the first GO (a path; an empty one is passed over) that
#               is exactly that version itself. GOTOOLCHAIN=local, or an older
#               Go would answer with the version it would download.
#
# Exit codes: 0 printed, 1 no GO is that version, 2 SRC does not pin its Go,
# or its pins do not agree (nothing printed).
set -euo pipefail
export LC_ALL=C
die() { echo "pinned-go: $1" >&2; exit 2; }

mode=version
case "${1-}" in --archive|--pick) mode=${1#--}; shift ;; esac
src=${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
[ "$#" -eq 0 ] || shift
[ "$mode" = pick ] || [ "$#" -eq 0 ] || die "usage: pinned-go.sh [--archive] [SRC] | --pick SRC GO..."

[ -f "$src/go.mod" ] || die "$src/go.mod is missing"
want=$(sed -n 's/^toolchain //p' "$src/go.mod")
[ -n "$want" ] || die "this source does not pin its Go: $src/go.mod has no toolchain line"
[[ "$want" =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the toolchain line of $src/go.mod is not one exact Go release: $want"

case "$mode" in
  version) printf '%s\n' "$want" ;;
  archive)
    sums=$src/deploy/go.sha256
    [ -f "$sums" ] || die "this source does not pin its Go: $sums is missing"
    line=$(cat "$sums")
    file=$want.linux-arm64.tar.gz
    [[ "$line" =~ ^[0-9a-f]{64}\ \ [^[:space:]]+$ ]] || die "$sums is not one line, a SHA-256 and a file name"
    [ "${line#*  }" = "$file" ] || die "$sums names ${line#*  }, and go.mod's toolchain needs $file"
    printf '%s %s\n' "$file" "${line%%  *}" ;;
  pick)
    for g in "$@"; do
      [ -n "$g" ] && [ "$(GOTOOLCHAIN=local "$g" env GOVERSION 2>/dev/null)" = "$want" ] || continue
      printf '%s\n' "$g"
      exit 0
    done
    exit 1 ;;
esac
