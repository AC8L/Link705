#!/usr/bin/env bash
# Tests scripts/sync-public.sh on made-up repositories: what it copies to the
# public one, and that it refuses what must not be published.
set -u
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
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
echo secret > "$p/bench/notes.txt"; echo secret > "$p/docs/bench-results.md"
git -C "$p" add -A; git -C "$p" commit -q -m one

git init -q --bare -b main "$tmp/origin.git"
w=$tmp/public; git clone -q "$tmp/origin.git" "$w" 2>/dev/null
git -C "$w" config user.email public@example.invalid; git -C "$w" config user.name Public
git -C "$w" switch -q -c dev-AC8L; git -C "$w" commit -q --allow-empty -m start

bash "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 || fail "the sync: $(cat "$tmp/out")"
for f in third_party/xara/SHA256SUMS third_party/xara/xara.tar.gz third_party/xara/patches/xara.patch; do
  cmp -s "$p/$f" "$w/$f" || fail "$f is not in the public repository: make build there cannot build XARA"
done
ok "XARA's source, patches and sums are copied"
[ ! -e "$w/bench" ] && [ ! -e "$w/docs/bench-results.md" ] || fail "a private file was copied"
ok "bench/ and the working notes in docs/ are not copied"

git -C "$w" reset -q --hard
echo "by private@example.invalid" > "$p/third_party/xara/note.txt"
git -C "$p" add -A; git -C "$p" commit -q -m two
bash "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 && fail "the private address under third_party was not refused"
grep -q "third_party/xara/note.txt" "$tmp/out" || fail "the refusal does not name the file: $(cat "$tmp/out")"
[ -z "$(git -C "$w" status --porcelain)" ] || fail "something was copied after a refusal"
ok "the private commit address under third_party: refused, named, nothing copied"

# TCIBridge's checksum of all zeros stands for a release that is not published
# yet: a card with it could install nothing, so it is not synced.
git -C "$p" rm -q third_party/xara/note.txt
mkdir -p "$p/deploy"
printf '%064d  link705-tcibridge-1.0.6-link705.1-arm64.tar.gz\n' 0 > "$p/deploy/tcibridge.sha256"
git -C "$p" add -A; git -C "$p" commit -q -m three
bash "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 && fail "TCIBridge's placeholder checksum was not refused"
grep -q "deploy/tcibridge.sha256" "$tmp/out" || fail "the refusal does not name the checksum file: $(cat "$tmp/out")"
[ -z "$(git -C "$w" status --porcelain)" ] || fail "something was copied after the placeholder was refused"
printf '%064d  link705-tcibridge-1.0.6-link705.1-arm64.tar.gz\n' 1 > "$p/deploy/tcibridge.sha256"
git -C "$p" add -A; git -C "$p" commit -q -m four
bash "$p/scripts/sync-public.sh" "$w" > "$tmp/out" 2>&1 || fail "a real TCIBridge checksum was refused: $(cat "$tmp/out")"
cmp -s "$p/deploy/tcibridge.sha256" "$w/deploy/tcibridge.sha256" || fail "the checksum file was not copied"
ok "TCIBridge's checksum of all zeros (release not published): refused, named, nothing copied; a real one is synced"
