#!/usr/bin/env bash
# packaging/common/build-autotools.sh [OUT]
#
# Builds the tools that Hamlib's bootstrap and configure need on a Mac, which
# has none of them: pkgconf, autoconf, automake and libtool, and before them m4
# if sources.conf lists it (autoconf needs a newer one than macOS has). They go
# in OUT (default bin/packages/darwin-arm64-autotools, not committed), the
# programs in OUT/bin; no package gets them. scripts/build-hamlib.sh --target
# darwin-arm64 runs this script.
#
# The archives are the lines of sources.conf, brought by fetch-source.sh. Each
# tool is built with OUT/bin first on PATH, then Apple's own programs, and with
# nothing of the caller's environment (mac_env in targets.sh), so it finds the
# ones before it. A build whose commands, headers or logs name /usr/local or a
# folder of Homebrew or MacPorts fails. libtool's programs begin with g (glibtoolize), the
# name bootstrap asks for on a Mac; pkg-config is a link to pkgconf.
#
# OUT/.stamp holds the SHA-256 of this script, targets.sh, the lines of those tools and the
# path of OUT, which is written into the tools: with the stamp it would get now
# and the programs there nothing runs; else OUT is emptied first. An OUT that
# holds something else is refused: OUT/.link705-autotools marks one of this
# script. BUILD_JOBS is how many jobs make runs (default: one a processor).
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused: not macOS on arm64,
# or wrong use.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "build-autotools: $1" >&2; exit "${2:-1}"; }
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? can be 0 in the trap,
# and the script would end with that. Any other exit code stays as it is.
finished=no work=
clean_up() {
  local rc=$?
  if [ -n "$work" ]; then
    rm -rf "$work"
    [ -s "$out/.stamp" ] || empty_out
  fi
  [ "$finished" = yes ] || [ "$rc" -ne 0 ] || exit 1
}
trap clean_up EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -le 1 ] || die "usage: build-autotools.sh [OUT]" 2
[[ "${BUILD_JOBS:-1}" =~ ^[1-9][0-9]*$ ]] || die "BUILD_JOBS is not a number from 1 up: $BUILD_JOBS" 2
system="$(uname -s) $(uname -m)"
[ "$system" = "Darwin arm64" ] || die "this builds only on macOS on arm64, and this is $system" 2
sources=$here/sources.conf
[ -f "$sources" ] || die "$sources is missing" 2
tools=(pkgconf autoconf automake libtool)
for t in "${tools[@]}"; do grep -q "^$t " "$sources" || die "$sources has no line for $t" 2; done
programs=(pkgconf pkg-config autoconf autoreconf automake aclocal glibtoolize)
if grep -q '^m4 ' "$sources"; then tools=(m4 "${tools[@]}") programs=(m4 "${programs[@]}"); fi

out=${1:-$here/../../bin/packages/darwin-arm64-autotools}
mark=.link705-autotools
if [ -n "$(ls -A "$out" 2>/dev/null)" ] && [ ! -e "$out/$mark" ]; then
  die "$out is not empty and was not made by this script" 2
fi
mkdir -p "$out"
out=$(cd "$out" && pwd)

stamp=$({ echo "$out"; cat "$here/build-autotools.sh" "$here/targets.sh"; grep -E '^(m4|pkgconf|autoconf|automake|libtool) ' "$sources"; } |
  sha256 | cut -d' ' -f1)
if [ "$(cat "$out/.stamp" 2>/dev/null)" = "$stamp" ]; then
  whole=yes
  for p in "${programs[@]}"; do [ -x "$out/bin/$p" ] || whole=no; done
  if [ "$whole" = yes ]; then
    echo "build-autotools: $out is up to date"
    finished=yes
    exit 0
  fi
fi
rm -f "$out/.stamp"
: > "$out/$mark"
# A build that fails leaves nothing but the mark.
empty_out() { find "$out" -mindepth 1 -maxdepth 1 ! -name "$mark" -exec rm -rf {} +; }
empty_out

jobs=${BUILD_JOBS:-$(sysctl -n hw.ncpu)}
work=$(mktemp -d)
. "$here/targets.sh"
mac_env "$out/bin"
# step <tool> <command...>: run in the tool's source with nothing of the
# caller's environment; its output is shown only if it fails.
step() {
  local tool=$1; shift
  (cd "$work/$tool"/*/ && "${clean[@]}" "$@") >>"$work/$tool.log" 2>&1 ||
    { tail -n 30 "$work/$tool.log" >&2; die "$tool did not build ($1)"; }
}
for t in "${tools[@]}"; do
  echo "build-autotools: building $t"
  archive=$(bash "$here/fetch-source.sh" "$t") || die "there is no source of $t"
  mkdir "$work/$t"
  tar -xf "$archive" -C "$work/$t"
  options=(--prefix="$out")
  # Where a program linked to libtool's own library would look for others when
  # it runs: on a Mac /usr/local/lib too, if configure is not told.
  [ "$t" != libtool ] || options+=(--program-prefix=g lt_cv_sys_dlsearch_path='/lib /usr/lib')
  step "$t" ./configure "${options[@]}"
  step "$t" make -j"$jobs"
  step "$t" make install
  [ "$t" != pkgconf ] || ln -s pkgconf "$out/bin/pkg-config"
  mac_check "$work/$t.log"
done
for p in "${programs[@]}"; do [ -x "$out/bin/$p" ] || die "the build left no $out/bin/$p"; done
echo "$stamp" > "$out/.stamp"
echo "build-autotools: $out built"
finished=yes
