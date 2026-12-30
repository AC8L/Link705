#!/usr/bin/env bash
# packaging/common/build-programs.sh TARGET OUT
#
# Makes the folder of programs the install packages for TARGET are staged from
# (the targets are in targets.sh):
#
#   OUT/bin/      varanny, xara, benchprobe
#   OUT/hamlib/   rigctl, rigctld, models.txt, COPYING, COPYING.LIB, and
#                 hamlib-<COMMIT>.tar, Hamlib's source, which goes in no package
#
# Varanny, XARA and Hamlib are built by scripts/build-*.sh --target, each with
# a stamp of its own. benchprobe is built here, without cgo, from this source
# and with nothing of the caller's environment. Its modules are downloaded for
# each build and checked by go.sum: go does not check again what a cache of the
# caller's already has. Its Go is the one go.mod's toolchain line names: on
# Linux the first of GO and the go on PATH that is that version, else the
# archive of sources.conf; on a Mac always the archive, so that no Go of
# Homebrew or MacPorts is used. A Linux benchprobe that needs a library or an
# interpreter fails, a Mac's that needs a library not on every system.
#
# OUT/.stamp holds the SHA-256 of the target, the three scripts' stamps,
# go.mod, go.sum, cmd/, internal/ and this script together. If it is the one it
# would get now, the three scripts say they are up to date and every file is
# there, nothing is built. Else it is removed first and written last.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused: wrong use or an
# unknown target, 3 not yet: the Mac's Varanny has no patch (the file of
# build-varanny.sh, VARANNY_MAC_PATCH names another), and nothing was built.
# Only die gives 2 or 3. What another program ends with is never passed on: it
# is 1.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 work=
die() { echo "build-programs: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  if [ -n "$work" ]; then
    # go leaves its modules read-only.
    chmod -R u+w "$work" && rm -rf "${work:?}" || echo "build-programs: $work could not be removed" >&2
  fi
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT
# By their whole path: on a Mac PATH changes below.
if sha256=("$(command -v sha256sum)"); then :
else sha256=("$(command -v shasum)" -a 256) || die "sha256sum or shasum is needed"; fi

[ "$#" -eq 2 ] && [ -n "$2" ] || die "usage: build-programs.sh TARGET OUT" 2
. "$here/targets.sh"
use_target "$1"
# OUT is not made yet: with "not yet" it never is.
case "$2" in /*) out=$2 ;; *) out=$PWD/$2 ;; esac
work=$(mktemp -d) && [ -d "$work" ] || die "there is no folder to work in"

# part NAME [--check]: the build script of a program, for its folder in OUT.
part() {
  local folder=bin
  [ "$1" != hamlib ] || folder=hamlib
  bash "$root/scripts/build-$1.sh" --target "$target" ${2:+"$2"} "$out/$folder"
}

# whole: every file is there, and each program is for the target. Else missing
# names the first that is not.
whole() {
  local tars
  for missing in bin/varanny bin/xara bin/benchprobe hamlib/rigctl hamlib/rigctld; do
    [ -x "$out/$missing" ] && is_right "$out/$missing" || return 1
  done
  for missing in hamlib/models.txt hamlib/COPYING hamlib/COPYING.LIB; do
    [ -s "$out/$missing" ] || return 1
  done
  missing="hamlib/hamlib-<COMMIT>.tar"
  tars=("$out"/hamlib/hamlib-*.tar)
  [ "${#tars[@]}" -eq 1 ] && [[ "${tars[0]##*/}" =~ ^hamlib-[0-9a-f]{40}\.tar$ ]] && [ -s "${tars[0]}" ]
}

# number OFFSET SIZE FILE: prints that little-endian number of the file. Exit 1
# if the file does not reach so far.
number() {
  local bytes byte n=0 i=0
  bytes=$(od -An -v -tu1 -j "$1" -N "$2" "$3") || return 1
  for byte in $bytes; do n=$((n + (byte << (8 * i)))) i=$((i + 1)); done
  [ "$i" -eq "$2" ] && echo "$n"
}

# is_static FILE: a 64-bit ELF program with something to load, no interpreter
# and no list of libraries. It reads the program headers itself, since a Mac
# has no readelf.
is_static() {
  local at size count type loads=0
  [ "$(od -An -tx1 -N6 "$1" | tr -d ' \n')" = 7f454c460201 ] &&
    at=$(number 32 8 "$1") && size=$(number 54 2 "$1") && count=$(number 56 2 "$1") || return 1
  [ "$size" -eq 56 ] || return 1
  while [ "$count" -gt 0 ]; do
    type=$(number "$at" 4 "$1") || return 1
    case "$type" in 1) loads=$((loads + 1)) ;; 2|3) return 1 ;; esac
    at=$((at + size)) count=$((count - 1))
  done
  [ "$loads" -gt 0 ]
}

# own_tools: on a Mac lipo and otool, for the checks of a program, are Apple's
# from here on, and not what the caller's PATH has.
own_tools() { [ -n "$platform" ] || mac_env; }

# stamp_now: prints the stamp OUT would get. Exit 1 if a file cannot be read.
stamp_now() {
  local sources parts
  sources=$(cd "$root" && find cmd internal -type f -exec "${sha256[@]}" {} + | LC_ALL=C sort) &&
    parts=$("${sha256[@]}" < "$out/bin.varanny.stamp" && "${sha256[@]}" < "$out/bin.xara.stamp" &&
      "${sha256[@]}" < "$out/hamlib/.stamp" && "${sha256[@]}" < "$root/go.mod" &&
      "${sha256[@]}" < "$root/go.sum" && "${sha256[@]}" < "$here/build-programs.sh") &&
    printf '%s\n' "$target" "$parts" "$sources" | "${sha256[@]}" | cut -d' ' -f1
}

# In a shell of its own, so that PATH is the caller's for the build scripts.
up_to_date() (
  # What is wrong with a part is said when it is built, below.
  for name in varanny xara hamlib; do part "$name" --check >/dev/null 2>&1 || exit 1; done
  own_tools
  whole && stamp=$(stamp_now) && [ "$(cat "$out/.stamp")" = "$stamp" ]
)
if [ -f "$out/.stamp" ]; then
  if up_to_date; then
    echo "build-programs: $out is up to date"
    finished=yes
    exit 0
  fi
  rm -f "${out:?}/.stamp"
fi

# Varanny first: only it can say "not yet", for a Mac without the patch, and it
# does before it makes OUT. Any other 3, and any 2, is a build that failed.
no_patch() {
  [ "$target" = darwin-arm64 ] && [ ! -f "${VARANNY_MAC_PATCH:-$root/packaging/mac/varanny-macos.patch}" ]
}
for name in varanny xara hamlib; do
  rc=0
  part "$name" || rc=$?
  [ "$rc" -ne 0 ] || continue
  if [ "$name:$rc" = varanny:3 ] && no_patch; then die "$target: not yet" 3; fi
  die "$name did not build (exit $rc)"
done

stamp=$(stamp_now) || die "the sources and the stamps of the programs cannot all be read"
rm -f "${out:?}/bin/benchprobe"

# pick GO...: sets go to the first that is the pinned one. Exit 1: none is.
pick() {
  local rc=0
  go=$(bash "$root/scripts/pinned-go.sh" --pick "$root" "$@") || rc=$?
  [ "$rc" -le 1 ] || die "this source does not pin its Go"
  return "$rc"
}
machine="$(uname -s) $(uname -m)" builds_on=
for t in $targets; do
  [ "$(use_target "$t"; echo "$system")" != "$machine" ] || builds_on=$t
done
case "$machine" in
  Darwin\ *) found=no ;;
  *) if pick "$(command -v "${GO:-go}" || true)" "$(command -v go || true)"; then found=yes; else found=no; fi ;;
esac
if [ "$found" = no ]; then
  [ -n "$builds_on" ] || die "there is no pinned Go for this machine, which is $machine"
  archive=$(bash "$here/fetch-source.sh" "go-$builds_on") || die "there is no Go for $builds_on"
  tar -xf "$archive" -C "$work" || die "$archive cannot be unpacked"
  pick "$work/go/bin/go" || die "go-$builds_on of sources.conf is not the Go of go.mod's toolchain line"
fi

own_tools
echo "build-programs: building benchprobe for $target"
(cd "$root" && env -i HOME="$work/go-home" GOMODCACHE="$work/go-modules" GOCACHE="$work/go-cache" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$work" \
  GOENV=off GOWORK=off GOTOOLCHAIN=local GOFLAGS='-mod=readonly -modcacherw' \
  CGO_ENABLED=0 GOOS="${target%-*}" GOARCH="${target#*-}" \
  "$go" build -trimpath -buildvcs=false -o "$work/benchprobe" ./cmd/benchprobe) || die "benchprobe did not build"
is_right "$work/benchprobe" || die "the build made a benchprobe that is not for $arch"
if [ -n "$elf" ]; then
  is_static "$work/benchprobe" || die "the benchprobe built here needs a library or an interpreter, or cannot be read"
else
  only_system_libs "$work/benchprobe"
fi
install -m 0755 "$work/benchprobe" "$out/bin/benchprobe"

whole || die "the builds left no $missing, or one that is not for $arch"
echo "$stamp" > "$out/.stamp"
echo "build-programs: $out built"
finished=yes
