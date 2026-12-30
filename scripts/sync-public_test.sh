#!/usr/bin/env bash
# Tests scripts/sync-public.sh on made-up repositories: what it copies to the
# public one, and that it refuses what must not be published.
set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
# bash 3.2 ends a script for an unset name with $? 0 in the trap.
finished=no tmp=
clean_up() {
  [ -z "$tmp" ] || rm -rf "${tmp:?}"
  [ "$finished" = yes ] || exit 1
}
trap clean_up EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

public=$(sed -n 's/^PUBLIC="\(.*\)"$/\1/p' "$repo/scripts/sync-public.sh")
[ -n "$public" ] || fail "no PUBLIC list in sync-public.sh"

# A private repository with one file at or under every public path, what a
# build needs of XARA, and working notes that stay private.
p=$tmp/private; mkdir -p "$p"; git -C "$p" init -q -b main
git -C "$p" config user.email private@example.invalid; git -C "$p" config user.name Private
for f in $public; do
  if [ -d "$repo/$f" ]; then mkdir -p "$p/$f"; echo x > "$p/$f/a.txt"
  else mkdir -p "$p/$(dirname "$f")"; echo x > "$p/$f"; fi
done
echo 1.0 > "$p/VERSION"
cp "$repo/scripts/sync-public.sh" "$repo/scripts/image-metadata.py" "$p/scripts/"
mkdir -p "$p/third_party/xara/patches" "$p/bench" "$p/docs"
echo sums > "$p/third_party/xara/SHA256SUMS"; echo src > "$p/third_party/xara/xara.tar.gz"
echo diff > "$p/third_party/xara/patches/xara.patch"
mkdir -p "$p/station/link705station" "$p/packaging/common"
echo py > "$p/station/link705station/__init__.py"
echo sh > "$p/packaging/common/stage.sh"
echo secret > "$p/bench/notes.txt"; echo secret > "$p/docs/bench-results.md"
echo guide > "$p/docs/packages.md"
echo secret > "$p/docs/2026-12-28-packages-design.md"; echo secret > "$p/docs/2026-12-28-packages-plan-5-release.md"
git -C "$p" add -A; git -C "$p" commit -q -m one

git init -q --bare -b main "$tmp/origin.git"
w=$tmp/public; git clone -q "$tmp/origin.git" "$w" 2>/dev/null
git -C "$w" config user.email public@example.invalid; git -C "$w" config user.name Public
git -C "$w" switch -q -c dev-AC8L; git -C "$w" commit -q --allow-empty -m start

"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 || fail "the sync: $(cat "$tmp/out")"
for f in third_party/xara/SHA256SUMS third_party/xara/xara.tar.gz third_party/xara/patches/xara.patch; do
  cmp -s "$p/$f" "$w/$f" || fail "$f is not in the public repository: make build there cannot build XARA"
done
ok "XARA's source, patches and sums are copied"
for f in station/link705station/__init__.py packaging/common/stage.sh; do
  cmp -s "$p/$f" "$w/$f" || fail "$f is not in the public repository"
done
ok "station/ and packaging/, the install packages, are copied"
[ ! -e "$w/bench" ] && [ ! -e "$w/docs/bench-results.md" ] || fail "a private file was copied"
ok "bench/ and the working notes in docs/ are not copied"
cmp -s "$p/docs/packages.md" "$w/docs/packages.md" || fail "docs/packages.md is not in the public repository"
found=$(cd "$w" && find docs -name '2026-*')
[ -z "$found" ] || fail "a design or a plan was copied: $found"
ok "docs/packages.md is published; the packages' design and plans are not"

git -C "$w" reset -q --hard
echo "by private@example.invalid" > "$p/third_party/xara/note.txt"
git -C "$p" add -A; git -C "$p" commit -q -m two
"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 && fail "the private address under third_party was not refused"
grep -q "exiftool" "$tmp/out" && fail "a refusal without a picture speaks of pictures: $(cat "$tmp/out")"
grep -q "third_party/xara/note.txt" "$tmp/out" || fail "the refusal does not name the file: $(cat "$tmp/out")"
[ -z "$(git -C "$w" status --porcelain)" ] || fail "something was copied after a refusal"
ok "the private commit address under third_party: refused, named, nothing copied"

# TCIBridge's checksum of all zeros stands for a release that is not published
# yet: a card with it could install nothing, so it is not synced.
git -C "$p" rm -q third_party/xara/note.txt
mkdir -p "$p/deploy"
printf '%064d  link705-tcibridge-1.0.6-link705.1-arm64.tar.gz\n' 0 > "$p/deploy/tcibridge.sha256"
git -C "$p" add -A; git -C "$p" commit -q -m three
"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 && fail "TCIBridge's placeholder checksum was not refused"
grep -q "deploy/tcibridge.sha256" "$tmp/out" || fail "the refusal does not name the checksum file: $(cat "$tmp/out")"
[ -z "$(git -C "$w" status --porcelain)" ] || fail "something was copied after the placeholder was refused"
printf '%064d  link705-tcibridge-1.0.6-link705.1-arm64.tar.gz\n' 1 > "$p/deploy/tcibridge.sha256"
git -C "$p" add -A; git -C "$p" commit -q -m four
"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 || fail "a real TCIBridge checksum was refused: $(cat "$tmp/out")"
cmp -s "$p/deploy/tcibridge.sha256" "$w/deploy/tcibridge.sha256" || fail "the checksum file was not copied"
# The second Hamlib's commit of all zeros: not pinned yet, the same.
git -C "$w" add -A; git -C "$w" commit -q -m synced
printf 'REPO=https://github.com/AC8L/Hamlib.git\nCOMMIT=%040d\n' 0 > "$p/deploy/hamlib-stream.source"
git -C "$p" add -A; git -C "$p" commit -q -m zeros
"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 && fail "the second Hamlib's commit of zeros was not refused"
grep -q "refused, nothing copied: deploy/hamlib-stream.source" "$tmp/out" || fail "the refusal does not name the source file: $(cat "$tmp/out")"
[ -z "$(git -C "$w" status --porcelain)" ] || fail "something was copied after the commit of zeros was refused"
printf 'REPO=https://github.com/AC8L/Hamlib.git\nCOMMIT=%040d\n' 1 > "$p/deploy/hamlib-stream.source"
git -C "$p" add -A; git -C "$p" commit -q -m pinned
"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 || fail "a real commit of the second Hamlib was refused: $(cat "$tmp/out")"
cmp -s "$p/deploy/hamlib-stream.source" "$w/deploy/hamlib-stream.source" || fail "the second Hamlib's source file was not copied"
ok "the second Hamlib's commit of all zeros (not pinned yet): refused, named, nothing copied; a real one is synced"
ok "TCIBridge's checksum of all zeros (release not published): refused, named, nothing copied; a real one is synced"

# Pictures: what scripts/image-metadata.py finds, cannot read or is not there
# to look at is not published. A made-up JPEG: \377\330 starts it, \377\332 is
# the image data, \377\331 ends it.
git -C "$w" add -A; git -C "$w" commit -q -m synced
pic="$p/docs/screenshots/pic.jpg"
clean='\377\330\377\332\000\002data\377\331'
# refused WHAT WORDS [PATH]: a sync that must be refused, with WORDS in its
# message, and leave the public repository as it was.
refused() {
  PATH="${3:-$PATH}" "$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 && fail "$1: not refused"
  grep -q "refused, nothing copied" "$tmp/out" && grep -q -e "$2" "$tmp/out" ||
    fail "$1: the refusal does not say \"$2\": $(cat "$tmp/out")"
  [ -z "$(git -C "$w" status --porcelain)" ] || fail "$1: something was copied after the refusal"
}
commit() { git -C "$p" add -A; git -C "$p" commit -q -m "$1"; }

printf '\377\330\377\341\000\034http://x\000<exif:GPSLatitude\377\332\000\002data\377\331' > "$pic"; commit position
refused "a picture with a position" "docs/screenshots/pic.jpg: GPS position"
remedy="Remove the picture's metadata (for example with exiftool -all= FILE) and try again."
[ "$(tail -n 1 "$tmp/out")" = "$remedy" ] || fail "a picture with a position: the refusal does not end with what to do: $(cat "$tmp/out")"
printf 'x' > "$p/docs/screenshots/photo.AVIF"; printf "$clean" > "$pic"; commit avif
refused "an AVIF" "docs/screenshots/photo.AVIF: "
git -C "$p" rm -q docs/screenshots/photo.AVIF
printf '\377\330\377\341' > "$pic"; commit cut
refused "a picture that is cut short" "exit 2"
grep -q "docs/screenshots/pic.jpg: cannot read" "$tmp/out" || fail "the refusal does not name the picture that cannot be read: $(cat "$tmp/out")"
ok "a picture with a position, of a format the check cannot read, or cut short: refused, named, nothing copied"

# A python3 that cannot be started, and one that starts and ends without an
# answer: for every call, or only when it is given pictures.
printf "$clean" > "$pic"; echo new > "$p/docs/screenshots/new.txt"; commit clean
mkdir "$tmp/none" "$tmp/quiet" "$tmp/late" || fail "no folders for the pretend python3"
printf '#!/nonexistent/python3\n' > "$tmp/none/python3"
real=$(command -v python3) || fail "there is no python3"
chmod +x "$tmp/none/python3"
refused "a python3 that cannot be started" "image-metadata.py" "$tmp/none:$PATH"
for rc in 0 1 2 3 127; do
  printf '#!/bin/sh\nexit %s\n' $rc > "$tmp/quiet/python3"
  chmod +x "$tmp/quiet/python3"
  refused "a python3 that only exits $rc" "image-metadata.py" "$tmp/quiet:$PATH"
  [ $rc != 0 ] || continue
  printf '#!/bin/sh\ncase "$*" in *--extensions) exec "%s" "$@" ;; esac\nexit %s\n' "$real" $rc > "$tmp/late/python3"
  chmod +x "$tmp/late/python3"
  refused "a check of the pictures that only exits $rc" "exit $rc" "$tmp/late:$PATH"
done
# A list of extensions that is none: a word, a pattern, a line of two, a blank.
for list in warning '.*' '.jpg .png' '.jpg\n\n.png' .; do
  printf '#!/bin/sh\nprintf "%s\\n"\n' "$list" > "$tmp/quiet/python3"
  refused "a python3 that prints $list for the extensions" "not a list of extensions" "$tmp/quiet:$PATH"
done
ok "a check that cannot be started or gives no answer: refused, its exit code named, nothing copied"

"$BASH" "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 || fail "a clean picture was refused: $(cat "$tmp/out")"
cmp -s "$pic" "$w/docs/screenshots/pic.jpg" || fail "the clean picture was not copied"
ok "a clean picture is synced"
finished=yes
