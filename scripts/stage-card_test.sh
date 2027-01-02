#!/usr/bin/env bash
# Tests for stage-card.sh: the staged directory has every file that
# install-card.sh requires (its list is read from that script, so the two
# cannot drift), no Python caches, the version asked for, and an existing
# destination is refused. Also that install.sh and image/build-image.sh stage
# through the script and no longer copy deploy/ themselves.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$here/stage-card.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/stage-card.sh is missing"

mkdir -p "$tmp/bin"
for p in link705d benchprobe capdump xara varanny; do printf '#!/bin/sh\n' > "$tmp/bin/$p"; done

bash "$script" "$repo" "$tmp/stage" "$tmp/bin"; rc=$?
[ "$rc" -eq 0 ] || fail "staging exited $rc, not 0"

# The list continues on following lines until the one ending in "; do".
req=$(awk '/^for f in VERSION/ { on=1 } on { print; if ($0 ~ /; do$/) exit }' "$repo/scripts/install-card.sh" |
  sed -e 's/^for f in //' -e 's/; do$//' -e 's/ \\$//' | tr '\n' ' ')
[ -n "$req" ] || fail "install-card.sh's required-files list was not found"
n=0
for f in $req; do
  [ -f "$tmp/stage/$f" ] || fail "$f is required by install-card.sh and is not staged"
  n=$((n + 1))
done
[ "$n" -gt 10 ] || fail "only $n required files read from install-card.sh"
ok "every one of the $n files install-card.sh requires is staged"

# app.py imports it: without it no page is served.
[ -f "$tmp/stage/web/link705web/editions.py" ] || fail "web/link705web/editions.py is not staged"
ok "web/link705web/editions.py is staged"

[ -f "$tmp/stage/bin/capdump" ] || fail "bin/ lacks capdump from BIN_DIR"
ok "every file of BIN_DIR is in bin/"

# Hamlib: built into hamlib-arm64 beside BIN_DIR, staged as hamlib/.
[ ! -e "$tmp/stage/hamlib" ] || fail "no hamlib-arm64 beside BIN_DIR, and the stage has hamlib/"
mkdir -p "$tmp/h/linux-arm64" "$tmp/h/hamlib-arm64"
cp "$tmp/bin"/* "$tmp/h/linux-arm64/"
for f in rigctl rigctld models.txt COPYING COPYING.LIB .stamp; do echo "$f" > "$tmp/h/hamlib-arm64/$f"; done
bash "$script" "$repo" "$tmp/stage-h" "$tmp/h/linux-arm64" || fail "staging with Hamlib failed"
[ "$(ls -A "$tmp/stage-h/hamlib" | LC_ALL=C sort | tr '\n' ' ')" = "COPYING COPYING.LIB models.txt rigctl rigctld " ] ||
  fail "hamlib/ holds: $(ls -A "$tmp/stage-h/hamlib")"
for f in rigctl rigctld models.txt COPYING COPYING.LIB; do
  cmp -s "$tmp/h/hamlib-arm64/$f" "$tmp/stage-h/hamlib/$f" || fail "hamlib/$f differs"
done
ok "bin/hamlib-arm64 beside BIN_DIR is staged as hamlib/ (without its stamp); without it there is no hamlib/"

# The second Hamlib, of Hamlib Streaming (Experimental), the same way.
[ ! -e "$tmp/stage/hamlib-stream" ] && [ ! -e "$tmp/stage-h/hamlib-stream" ] || fail "no hamlib-stream-arm64 beside BIN_DIR, and the stage has hamlib-stream/"
mkdir -p "$tmp/h/hamlib-stream-arm64"
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION .stamp; do echo "stream $f" > "$tmp/h/hamlib-stream-arm64/$f"; done
bash "$script" "$repo" "$tmp/stage-s" "$tmp/h/linux-arm64" || fail "staging with the second Hamlib failed"
[ "$(ls -A "$tmp/stage-s/hamlib-stream" | LC_ALL=C sort | tr '\n' ' ')" = "AVAHI-COPYRIGHT AVAHI-VERSION COPYING COPYING.LIB rigctld " ] ||
  fail "hamlib-stream/ holds: $(ls -A "$tmp/stage-s/hamlib-stream")"
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
  cmp -s "$tmp/h/hamlib-stream-arm64/$f" "$tmp/stage-s/hamlib-stream/$f" || fail "hamlib-stream/$f differs"
done
diff -r "$tmp/stage-h/hamlib" "$tmp/stage-s/hamlib" >&2 || fail "the second Hamlib changed hamlib/"
ok "bin/hamlib-stream-arm64 beside BIN_DIR is staged as hamlib-stream/ (without its stamp); without it there is no hamlib-stream/"

[ -z "$(find "$tmp/stage" \( -name __pycache__ -o -name .pytest_cache \))" ] || fail "a Python cache is staged"
ok "no __pycache__ or .pytest_cache"

[ ! -e "$tmp/stage/station" ] && [ ! -e "$tmp/stage/packaging" ] ||
  fail "the card's stage holds station/ or packaging/"
ok "no station/ and no packaging/: the install packages are not for the card"

cmp -s "$repo/VERSION" "$tmp/stage/VERSION" || fail "VERSION is not the repository's"
bash "$script" "$repo" "$tmp/stage2" "$tmp/bin" 1.3+abc1234 || fail "staging with a version text failed"
[ "$(cat "$tmp/stage2/VERSION")" = "1.3+abc1234" ] || fail "VERSION is not 1.3+abc1234: $(cat "$tmp/stage2/VERSION")"
ok "VERSION is the repository's, or the text given"

bash "$script" "$repo" "$tmp/stage" "$tmp/bin" 2>/dev/null; rc=$?
[ "$rc" -eq 2 ] || fail "an existing destination: exit $rc, not 2"
bash "$script" "$repo" 2>/dev/null; rc=$?
[ "$rc" -eq 2 ] || fail "missing arguments: exit $rc, not 2"
bash "$script" "$repo" "$tmp/stage3" "$tmp/nobin" 2>/dev/null; rc=$?
[ "$rc" -eq 2 ] || fail "a BIN_DIR that is not a directory: exit $rc, not 2"
[ ! -e "$tmp/stage3" ] || fail "a refused run made the destination"
ok "an existing destination, missing arguments and no BIN_DIR are refused (exit 2)"

for f in install.sh image/build-image.sh; do
  grep -q 'scripts/stage-card.sh' "$repo/$f" || fail "$f does not call scripts/stage-card.sh"
  ! grep -q 'cp -a .*deploy' "$repo/$f" || fail "$f still copies deploy itself"
done
ok "install.sh and build-image.sh stage through stage-card.sh"
