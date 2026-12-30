#!/usr/bin/env bash
# scripts/sync-public.sh [--ref REF] [--commit] [--push] [PUBLIC_DIR]
#
# Copies the public part of this (private) repository into the public
# repository, github.com/AC8L/Link705, on its branch dev-AC8L. Pull requests
# from dev-AC8L to main there build and release the image.
#
# Only committed files are copied (git archive of REF, default HEAD), and only
# the paths in PUBLIC below, less those in PRIVATE. This repository's history
# is never copied: it holds things that must not be published (bench/, with
# GPS positions, and the working notes in docs/).
#
# This repository is the source of everything published, the README, LICENSE,
# .gitignore and the GitHub workflow included: the public repository is made
# exactly the public part of REF, and a file removed here is removed there.
# Make changes here, not there.
#
# Before anything is copied, the files are checked for things that must never
# be published: this repository's commit e-mail address, private keys,
# captures and recordings, and pictures that carry where, when or with what
# they were taken (scripts/image-metadata.py). Any find stops the sync with
# nothing copied, and so does a picture that could not be checked.
#
# Without --commit the changes are left staged in PUBLIC_DIR to look at. With
# --commit they are committed ("Sync from private <sha>"), with --push also
# pushed. The public repository must use a no-reply commit address
# (git -C PUBLIC_DIR config user.email), never this repository's.
#
# PUBLIC_DIR defaults to ../Link705 beside this repository.
# Exit 0 done (or nothing to sync), 1 failed or refused.
set -euo pipefail

# The public part. Directories are copied whole, less PRIVATE.
PUBLIC="README.md LICENSE .gitignore .github install.sh Makefile VERSION go.mod go.sum cmd internal deploy web tci station packaging scripts image third_party docs/pi-setup.md docs/development.md docs/packages.md docs/screenshots 3DPrints"
# Within PUBLIC, what stays private: bench debugging aids (one names the
# bench radio's USB serial number) and Mac-only capture helpers.
PRIVATE="scripts/capture-iphone.sh scripts/capture-mac.sh scripts/debug-watch.sh scripts/usb-cat-watch.sh"
# Never touched in the public repository.
PUBLIC_OWN=".git"
BRANCH=dev-AC8L

die() { echo "sync-public: $1" >&2; exit 1; }
usage() { echo "usage: scripts/sync-public.sh [--ref REF] [--commit] [--push] [PUBLIC_DIR]" >&2; exit 1; }

priv=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ref=HEAD; commit=no; push=no; pub="$priv/../Link705"
while [ $# -gt 0 ]; do
  case "$1" in
    --ref) [ $# -ge 2 ] || usage; ref=$2; shift 2 ;;
    --commit) commit=yes; shift ;;
    --push) commit=yes; push=yes; shift ;;
    -*) usage ;;
    *) pub=$1; shift ;;
  esac
done
[ -d "$pub/.git" ] || die "no git repository at $pub"
pub=$(cd "$pub" && pwd)
[ "$pub" != "$priv" ] || die "the public repository cannot be this one"

sha=$(git -C "$priv" rev-parse --verify --short=12 "$ref^{commit}") || die "no such commit: $ref"
priv_email=$(git -C "$priv" config user.email || true)
pub_email=$(git -C "$pub" config user.email || true)
[ "$(git -C "$pub" symbolic-ref --short HEAD 2>/dev/null)" = "$BRANCH" ] ||
  die "$pub is not on branch $BRANCH (git -C $pub switch $BRANCH)"
[ -z "$(git -C "$pub" status --porcelain)" ] || die "$pub has uncommitted changes; commit or discard them first"
if [ "$commit" = yes ]; then
  [ -n "$pub_email" ] || die "set a commit address in $pub: git -C $pub config user.email <you>@users.noreply.github.com"
  [ "$pub_email" != "$priv_email" ] || die "$pub commits with this repository's address ($priv_email); use the GitHub no-reply one"
fi
if [ "$ref" = HEAD ] && [ -n "$(git -C "$priv" status --porcelain -- $PUBLIC)" ]; then
  echo "sync-public: note: uncommitted changes in the public part are NOT synced (only $sha is)" >&2
fi

# main there is protected and wants a pull request's branch up to date with
# it: take in what main has (the merge commits of earlier pull requests).
git -C "$pub" fetch -q origin || die "could not fetch from $pub's origin"
if git -C "$pub" rev-parse -q --verify origin/main >/dev/null &&
  ! git -C "$pub" merge-base --is-ancestor origin/main HEAD; then
  git -C "$pub" merge -q --no-edit origin/main || die "could not merge origin/main into $BRANCH in $pub; resolve it there first"
  echo "sync-public: merged origin/main into $BRANCH"
fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# shellcheck disable=SC2086
git -C "$priv" archive --format=tar "$sha" -- $PUBLIC | tar -x -C "$tmp"
for p in $PRIVATE; do rm -rf "${tmp:?}/$p"; done

# The pictures. The check exits 0 for nothing found and 1 with what it found;
# anything else means that they were not all looked at.
check="$priv/scripts/image-metadata.py"
unchecked() { die "refused, nothing copied: the pictures could not be checked ($1)${2:+:
$2}"; }
work=$(mktemp -d); trap 'rm -rf "$tmp" "$work"' EXIT
rc=0; exts=$(python3 -I "$check" --extensions 2>"$work/err") || rc=$?
[ "$rc" = 0 ] && [ -n "$exts" ] || unchecked "python3 image-metadata.py --extensions, exit $rc" "$(cat "$work/err")"
names=(); an_ext='^[.][A-Za-z0-9]+$'
while IFS= read -r e; do
  [[ "$e" =~ $an_ext ]] || unchecked "image-metadata.py --extensions gave what is not a list of extensions" "$exts"
  names+=(-o -iname "*$e")
done <<<"$exts"
(cd "$tmp" && find . -type f \( "${names[@]:1}" \) -print0) > "$work/list" || unchecked "find failed"
pictures=(); found=; remedy=
while IFS= read -r -d '' f; do pictures+=("$f"); done < "$work/list"
if [ "${#pictures[@]}" -gt 0 ]; then
  rc=0; found=$(cd "$tmp" && python3 -I "$check" "${pictures[@]}" 2>"$work/err") || rc=$?
  case "$rc:${found:+found}" in
    0: | 1:found) cat "$work/err" >&2 ;;
    *) unchecked "image-metadata.py, exit $rc" "$(cat "$work/err")${found:+
$found}" ;;
  esac
  # With a finding the check's last line says what to do about it.
  [ -z "$found" ] || remedy=$(tail -n 1 "$work/err")
fi

# Nothing that must not be published.
bad=$(cd "$tmp" && {
  [ -z "$priv_email" ] || grep -r -I -l -F -i -- "$priv_email" . || true
  grep -r -I -l -E -- '-----BEGIN [A-Z ]*PRIVATE KEY-----' . || true
  find . -type f \( -name '*.pcap' -o -name '*.pcapng' -o -name '*.wav' -o -name 'nmea*.log' \
    -o -name '*.env' -o -name 'id_*' -o -name '*.nmconnection' \) -print
  [ -z "$found" ] || printf '%s\n' "$found"
} | sort -u)
[ -z "$bad" ] || die "refused, nothing copied: these must not be published:
$bad${remedy:+
$remedy}"
# TCIBridge's checksum of all zeros stands for a release that is not published
# yet: a card with it can install nothing from its TCI tab.
if grep -q -E '^0{64}([[:space:]]|$)' "$tmp/deploy/tcibridge.sha256" 2>/dev/null; then
  die "refused, nothing copied: deploy/tcibridge.sha256 still holds the placeholder (all zeros): publish the TCIBridge release for the card and put its file's SHA-256 there"
fi
# So does a commit of all zeros for the second Hamlib: nothing builds with it.
if grep -q -E '^COMMIT=0+[[:space:]]*$' "$tmp/deploy/hamlib-stream.source" 2>/dev/null; then
  die "refused, nothing copied: deploy/hamlib-stream.source still holds the placeholder (a commit of zeros): put the commit of the streaming Hamlib there"
fi

excl=()
for p in $PUBLIC_OWN; do excl+=(--exclude "/$p"); done
rsync -a --delete --checksum "${excl[@]}" "$tmp/" "$pub/"
git -C "$pub" add -A
if git -C "$pub" diff --cached --quiet; then
  echo "sync-public: $pub already holds the public part of $sha; nothing to do"
  exit 0
fi
git -C "$pub" diff --cached --stat | tail -n 25
if [ "$commit" = no ]; then
  echo "sync-public: staged in $pub (not committed). To commit: git -C $pub commit -m 'Sync from private $sha'"
  exit 0
fi
version=$(tr -d '[:space:]' < "$tmp/VERSION")
git -C "$pub" commit -q -m "Sync from private $sha (version $version)"
echo "sync-public: committed on $BRANCH: $(git -C "$pub" log -1 --format='%h %s')"
if [ "$push" = yes ]; then
  git -C "$pub" push -u origin "$BRANCH"
  echo "sync-public: pushed. Open a pull request from $BRANCH to main to build and release the image."
fi
