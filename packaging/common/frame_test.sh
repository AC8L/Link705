#!/usr/bin/env bash
# Tests the frame of the install packages: each package has its build.sh and
# test.sh, and make test runs the station's tests and the packages' shell tests.
set -u
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# A package that is built by now is tested by its own tests, not here.
for k in deb appimage mac; do
  b=$repo/packaging/$k/build.sh t=$repo/packaging/$k/test.sh
  [ -f "$b" ] || fail "packaging/$k/build.sh is missing"
  [ -f "$t" ] || fail "packaging/$k/test.sh is missing"
  grep -q 'not yet' "$b" || continue
  rm -rf "$tmp/out"; mkdir -p "$tmp/programs" "$tmp/out"; : > "$tmp/file"
  said=$(bash "$b" linux-amd64 "$tmp/programs" "$tmp/out" 2>&1) ||
    fail "packaging/$k/build.sh exited $?"
  [ "$said" = "packaging/$k: not yet" ] || fail "packaging/$k/build.sh says: $said"
  [ -z "$(ls -A "$tmp/out")" ] || fail "packaging/$k/build.sh put something in OUT"
  said=$(bash "$t" "$tmp/file" 2>&1) || fail "packaging/$k/test.sh exited $?"
  [ "$said" = "packaging/$k: not yet" ] || fail "packaging/$k/test.sh says: $said"
done
ok 'each package'\''s build.sh and test.sh say "not yet", exit 0 and leave OUT empty'

# What make test would run, read without running it.
plan=$(make -C "$repo" -n test 2>&1) || fail "make -n test: $plan"
grep -q 'pytest .*station/tests' <<<"$plan" || fail "make test does not run station/tests"
# The Makefile names each folder of packaging/ that has tests, by a pattern.
folders=0
for d in "$repo"/packaging/*/; do
  k=$(basename "$d")
  ls "$d"*_test.sh >/dev/null 2>&1 || continue
  folders=$((folders + 1))
  grep -F "packaging/$k/*_test.sh" <<<"$plan" | grep -q 'exit 1' ||
    fail "make test does not run every packaging/$k/*_test.sh, stopping at a failure"
done
[ "$folders" -ge 4 ] || fail "only $folders folders of packaging/ were found with tests"
ok "make test runs the station's tests and every packaging/*/*_test.sh"
