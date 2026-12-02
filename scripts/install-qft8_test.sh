#!/usr/bin/env bash
# Tests for install-qft8.sh. They build small fake archives in a temp dir and
# install under QFT8_ROOT there, so nothing outside that dir is touched.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/install-qft8.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# make_tarball <name> <path-of-executable-inside, or "none"> [second-path]
make_tarball() {
  local name="$1"; shift
  local src="$tmp/src-$name"
  mkdir -p "$src/qFT8"
  echo "licence" > "$src/qFT8/LICENSE.txt"
  for p in "$@"; do
    [[ "$p" == none ]] && continue
    mkdir -p "$src/$(dirname "$p")"
    printf '#!/bin/sh\necho fake-qft8 %s\n' "$name" > "$src/$p"
    chmod 0755 "$src/$p"
  done
  (cd "$src" && tar -czf "$tmp/$name.tar.gz" -- *)
}

sum_line() { (cd "$tmp" && sha256sum "$1.tar.gz"); }

make_tarball good-v1 qFT8/qFT8
make_tarball good-v2 qFT8/qFT8
make_tarball noexe none
make_tarball twoexe qFT8/qFT8 other/qFT8
{ sum_line good-v1; sum_line good-v2; sum_line noexe; sum_line twoexe; } > "$tmp/good.sha256"
# Same file with the first digit of every hash changed.
awk '{ c = substr($0, 1, 1); print (c == "0" ? "1" : "0") substr($0, 2) }' "$tmp/good.sha256" > "$tmp/bad.sha256"
grep -v 'good-v2' "$tmp/good.sha256" > "$tmp/missing.sha256"

root="$tmp/root"
run() { QFT8_ROOT="$root" bash "$script" "$@" >/dev/null 2>"$tmp/stderr"; }

# 1. a wrong checksum is refused before anything is created
run "$tmp/good-v1.tar.gz" "$tmp/bad.sha256" && fail "bad checksum accepted"
[[ ! -e "$root" ]] || fail "bad checksum created $root"
grep -qi 'checksum' "$tmp/stderr" || fail "bad checksum: no message on stderr"
ok "wrong checksum refused, nothing created"

# 2. an archive with no line in the checksum file is refused
run "$tmp/good-v2.tar.gz" "$tmp/missing.sha256" && fail "archive without a checksum line accepted"
[[ ! -e "$root" ]] || fail "missing checksum line created $root"
ok "archive with no checksum line refused"

# 3. a good archive installs and current points at the executable's directory
run "$tmp/good-v1.tar.gz" "$tmp/good.sha256" || fail "good install failed: $(cat "$tmp/stderr")"
[[ -x "$root/current/qFT8" ]] || fail "current/qFT8 is not executable"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "current/qFT8 is not the v1 program"
[[ -d "$root/good-v1" ]] || fail "install directory is not named after the archive"
ok "good archive installed, current points at it"

# 4. running it again changes nothing and still works
run "$tmp/good-v1.tar.gz" "$tmp/good.sha256" || fail "second run failed: $(cat "$tmp/stderr")"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "second run broke current"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "second run left a .new directory"
ok "safe to run twice"

# 5. a later bad download leaves the working install alone
run "$tmp/good-v2.tar.gz" "$tmp/bad.sha256" && fail "bad checksum accepted over an install"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "bad download changed current"
[[ ! -e "$root/good-v2" ]] || fail "bad download created an install directory"
ok "bad download leaves the working install untouched"

# 6. an archive with no qFT8 executable is refused and cleaned up
run "$tmp/noexe.tar.gz" "$tmp/good.sha256" && fail "archive without qFT8 accepted"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "archive without qFT8 changed current"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "archive without qFT8 left a .new directory"
[[ ! -e "$root/noexe" ]] || fail "archive without qFT8 left an install directory"
ok "archive with no qFT8 executable refused"

# 7. an archive with two qFT8 executables is refused
run "$tmp/twoexe.tar.gz" "$tmp/good.sha256" && fail "archive with two qFT8 executables accepted"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "ambiguous archive changed current"
ok "archive with two qFT8 executables refused"

# 8. a newer good archive replaces current
run "$tmp/good-v2.tar.gz" "$tmp/good.sha256" || fail "upgrade failed: $(cat "$tmp/stderr")"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v2" ]] || fail "upgrade did not repoint current"
ok "newer archive replaces current"

# 9. wrong arguments are an error
run "$tmp/good-v1.tar.gz" && fail "one argument accepted"
ok "missing argument refused"
