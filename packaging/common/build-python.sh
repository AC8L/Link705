#!/usr/bin/env bash
# packaging/common/build-python.sh TARGET OUT
#
# Makes the Python of the AppImage and the Mac package (the targets are in
# targets.sh):
#
#   OUT/python/   CPython, built from the cpython archive of sources.conf
#   OUT/pylib/    Flask, Waitress and what they need: requirements.txt
#
# CPython is built by the platform's file, python-linux.sh or
# python-darwin.sh, which only defines functions:
#
#   build_python_linux TARGET ARCHIVE OUT, or build_python_darwin
#       leaves OUT/python/bin/python3, with pip and zlib, or does nothing when
#       it is there already. It runs with set -e; any exit but 0 is a failure.
#       While there is no such build it calls not_yet TARGET.
#   run_new_python TARGET OUT ARG...
#       runs that Python and returns its exit code. Only needed where the
#       default below does not do: a Linux Python on a Mac. It carries no
#       environment: what a run needs is in ARG, and every path there is below
#       OUT or this repository.
#
# They have die MESSAGE [EXIT], targets.sh and the folder $work, removed at the
# end.
#
# pylib is made without the network. pip is given the py-* archives of
# sources.conf, which fetch-source.sh checks, in OUT/.pylib-src, and checks
# them again by the hashes of the two requirements files. setuptools
# (requirements-build.txt) goes to OUT/.pylib-build, to build MarkupSafe, whose
# compiled part is left out: one pylib serves every system. Both folders are
# removed at the end. A pylib with anything in it but text and PNG pictures, or
# from which the new Python cannot import flask and waitress, fails.
#
# OUT/.pylib.stamp holds the SHA-256 of this script, the two requirements files
# and the py-* lines together: with the one it would get now, and every
# requirement there, pylib stays. Else both are removed before the install and
# the stamp is written last, so a failed one leaves neither.
#
# Exit codes: 0 done or up to date, 1 failed, 2 refused, 3 not yet: there is no
# build of CPython for TARGET, and no pylib was made. What another program ends
# with is never passed on: it is 1.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# finished is set just before each successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1
die() { echo "build-python: $1" >&2; code=${2:-1}; exit "$code"; }
trap 'exit "$code"' EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

[ "$#" -eq 2 ] && [ -n "$2" ] || die "usage: build-python.sh TARGET OUT" 2
. "$here/targets.sh"
use_target "$1"
build=build_python_${target%-*}
# A function of the caller's environment is not the platform file's.
unset -f run_new_python "$build"
. "$here/python-${target%-*}.sh"
declare -F "$build" >/dev/null || die "python-${target%-*}.sh does not define $build"
declare -F run_new_python >/dev/null || run_new_python() {
  local out=$2
  shift 2
  "$out/python/bin/python3" "$@"
}
mkdir -p "$2"
out=$(cd "$2" && pwd)
src=$out/.pylib-src build_lib=$out/.pylib-build pylib=$out/pylib stamp_file=$out/.pylib.stamp

work=$(mktemp -d) && [ -d "$work" ] || die "there is no folder to work in"
installing=no
clean_up() {
  rm -rf "${work:?}" "${src:?}" "${build_lib:?}"
  # An install that did not end well leaves nothing.
  [ "$installing" = no ] || rm -rf "${pylib:?}" "${stamp_file:?}"
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT

# not_yet TARGET: for a platform's file that cannot build one. The mark tells
# it from a tool of a build that ends with 3.
not_yet() {
  echo "build-python: $1: not yet" >&2
  : > "$work/not-yet"
  exit 3
}
archive=$(bash "$here/fetch-source.sh" cpython) || die "there is no source of CPython"
# Not "$build" || ...: that would switch set -e off inside it.
set +e
(set -e; "$build" "$target" "$archive" "$out")
rc=$?
set -e
if [ "$rc" -eq 3 ] && [ -f "$work/not-yet" ]; then code=3; exit 3; fi
[ "$rc" -eq 0 ] || die "CPython did not build for $target (exit $rc)"
[ -x "$out/python/bin/python3" ] || die "$build left no $out/python/bin/python3"

LC_ALL=C grep '^py-' "$here/sources.conf" > "$work/lines" || die "sources.conf has no py- lines"
stamp=$(cat "$here/build-python.sh" "$here/requirements.txt" "$here/requirements-build.txt" "$work/lines" |
  sha256 | cut -d' ' -f1)

# whole: every requirement is in pylib. Else missing names the first that is not.
LC_ALL=C sed -n 's/^\([a-z0-9]*\)==\([0-9.]*\) .*/\1-\2/p' "$here/requirements.txt" > "$work/wanted"
[ -s "$work/wanted" ] || die "requirements.txt names nothing"
whole() {
  while IFS= read -r missing; do
    [ -s "$pylib/$missing.dist-info/METADATA" ] || return 1
  done < "$work/wanted"
}
if [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$stamp" ] && whole; then
  echo "build-python: $pylib is up to date"
  finished=yes
  exit 0
fi

echo "build-python: making $pylib"
installing=yes
rm -rf "${pylib:?}" "${stamp_file:?}" "${src:?}" "${build_lib:?}"
mkdir "$src" "$build_lib"
while read -r name _; do
  archive=$(bash "$here/fetch-source.sh" "$name") || die "there is no archive of $name"
  cp "$archive" "$src/"
done < "$work/lines"

# Runs pip with an environment of its own, which the build of MarkupSafe gets
# too: setuptools on PYTHONPATH, no settings of the caller or the system, and
# no compiler, so that MarkupSafe leaves its compiled part out.
pip_program='import os, runpy, sys
build = sys.argv.pop(1)
os.environ.clear()
os.environ.update(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=build,
                  PYTHONPATH=build, PYTHONDONTWRITEBYTECODE="1",
                  PIP_CONFIG_FILE=os.devnull, CC="/usr/bin/false")
runpy.run_module("pip", run_name="__main__", alter_sys=True)'
# install_in FOLDER REQUIREMENTS [OPTION...]: its output is shown only if it
# fails.
install_in() {
  local folder=$1 list=$2; shift 2
  run_new_python "$target" "$out" -I -B -c "$pip_program" "$build_lib" install \
    --no-index --find-links "$src" --require-hashes --no-deps \
    --no-compile --no-cache-dir --disable-pip-version-check "$@" \
    --target "$folder" -r "$here/$list" > "$work/pip.log" 2>&1 ||
    { tail -n 30 "$work/pip.log" >&2; die "pip did not install $list"; }
}
install_in "$build_lib" requirements-build.txt
install_in "$pylib" requirements.txt --no-binary markupsafe --no-build-isolation

# The commands flask and waitress-serve: nothing runs them, and they, and their
# checksums in RECORD, name the folder they were made in.
rm -rf "${pylib:?}/bin"
for f in "$pylib"/*.dist-info/RECORD; do
  [ -f "$f" ] || continue
  LC_ALL=C sed '/^\.\.\/\.\.\/bin\//d' "$f" > "$work/record" && cat "$work/record" > "$f" || die "$f cannot be written"
done
find "$pylib" -type f -name '_speedups*.so' -exec rm -f {} + || die "$pylib cannot be looked through"
whole || die "pip left no $missing"
# With nothing else to import from but the standard library (-S). -B, here and
# above: a run writes no .pyc.
run_new_python "$target" "$out" -I -B -S -c 'import sys
sys.path.insert(0, sys.argv[1])
import flask, waitress' "$pylib" > "$work/import.log" 2>&1 ||
  { tail -n 30 "$work/import.log" >&2; die "flask and waitress cannot be imported from $pylib"; }
# is_png FILE: it has the name and the first eight bytes of one.
is_png() { [[ "$1" == *.png ]] && [ "$(od -An -tx1 -N8 "$1" | tr -d ' \n')" = 89504e470d0a1a0a ]; }
# Compiled code, under any name, has a zero byte. Text has none, and of the
# rest only pictures are let through: Werkzeug has three.
find "$pylib" ! -type d -o -name __pycache__ > "$work/files" || die "$pylib cannot be looked through"
while IFS= read -r f; do
  [ -f "$f" ] && [ ! -L "$f" ] || die "$f is no plain file"
  case "$f" in *.so|*.dylib|*.pyd|*.pyc|*.o|*.a) die "$f is a compiled file" ;; esac
  LC_ALL=C tr -d '\000' < "$f" | cmp -s - "$f" || is_png "$f" ||
    die "$f is neither text nor a picture, or cannot be read"
done < "$work/files"

echo "$stamp" > "$stamp_file"
installing=no
echo "build-python: $pylib built"
finished=yes
