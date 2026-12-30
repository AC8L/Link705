#!/usr/bin/env bash
# Tests that a shell test which gets no temporary folder ends there. In the
# bash 3.2 of macOS cd "" succeeds and stays where it is, so a test that went
# into the folder without looking took the current one, the checkout, for its
# own and removed it at its end.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
# bash 3.2 ends a script for an unset name with $? 0 in the trap.
finished=no tmp=
clean_up() {
  [ -z "$tmp" ] || rm -rf "${tmp:?}"
  [ "$finished" = yes ] || exit 1
}
trap clean_up EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"

# The form itself. First, so that no test that has it is run below. (The
# pattern is written so that it does not find this file.)
found=$(cd "$repo" && grep -l 'cd "[$](mktemp' packaging/*/*_test.sh scripts/*_test.sh)
[ -z "$found" ] || fail "these go into a temporary folder without looking whether there is one: $(echo $found)"
ok "no test goes into a temporary folder without looking whether there is one"

# Every test that goes into its folder for the whole path, run with a mktemp
# that fails. Each is run as a copy, in a made-up folder: one that is wrong
# removes that. The other tests are not run: some do not look at all, and with
# an empty name would work on the folders of this computer (/etc, /opt).
mkdir "$tmp/bin"
printf '#!/bin/sh\necho "mktemp: no space left" >&2\nexit 1\n' > "$tmp/bin/mktemp"; chmod +x "$tmp/bin/mktemp"
count=0
for t in "$repo"/packaging/*/*_test.sh "$repo"/scripts/*_test.sh; do
  grep -q '^tmp=.*mktemp -d.*pwd -P' "$t" || continue
  name=${t#"$repo"/}; place="$tmp/place"
  rm -rf "${place:?}"; mkdir -p "$place/$(dirname "$name")"
  cp "$t" "$place/$name"; echo here > "$place/marker"
  said=$(cd "$place" && PATH="$tmp/bin:$PATH" /bin/bash "$name" 2>&1 </dev/null); rc=$?
  [ "$(cat "$place/marker" 2>/dev/null)" = here ] && [ -f "$place/$name" ] ||
    fail "$name without a temporary folder removed the folder it was run from"
  [ "$rc" -ne 0 ] || fail "$name without a temporary folder exited 0"
  grep -q '^FAIL: .*folder' <<<"$said" || fail "$name without a temporary folder says: $said"
  count=$((count + 1))
done
[ "$count" -ge 12 ] || fail "only $count tests were run"
ok "$count tests end without a temporary folder, and leave the folder they are run from alone"
finished=yes
