#!/usr/bin/env bash
# make-update-file.sh --stage DIR --base-os FILE --commit HEX --out DIR --name NAME
#
# Packs the update file: OUT/NAME-update.tar.gz, a tar of the staged directory
# (scripts/stage-card.sh) with its contents at the top level, no leading
# directory, owner root, mode bits kept, so that a card can unpack it and run
# scripts/install-card.sh from it. Before that it writes STAGE/MANIFEST:
#   version=<STAGE/VERSION>
#   commit=<HEX>
#   raspios=YYYY-MM-DD                   (these two lines are those of FILE,
#   kernels=<names of /lib/modules/*>     the base OS the file was made for)
# FILE is the image's /usr/local/share/link705/base-os. It must have both lines.
# The stage must hold bin/xara, bin/varanny, bin/tci-bridge, hamlib/rigctl,
# hamlib/rigctld, hamlib/models.txt, and rigctld, COPYING, COPYING.LIB,
# AVAHI-COPYRIGHT and AVAHI-VERSION of hamlib-stream/.
# Prints the file's path. Used by image/build-image.sh and, for the bench,
# make update-file.
# Exit 0 done, 1 failed, 2 refused arguments (nothing written).
set -euo pipefail

usage() { echo "usage: make-update-file.sh --stage DIR --base-os FILE --commit HEX --out DIR --name NAME" >&2; exit 2; }
refuse() { echo "make-update-file: $1" >&2; exit 2; }

stage=''; base_os=''; commit=''; out=''; name=''
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case "$1" in
    --stage) stage=$2 ;;
    --base-os) base_os=$2 ;;
    --commit) commit=$2 ;;
    --out) out=$2 ;;
    --name) name=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$stage" ] && [ -n "$base_os" ] && [ -n "$commit" ] && [ -n "$out" ] && [ -n "$name" ] || usage

[ -f "$stage/VERSION" ] || refuse "$stage/VERSION is missing: $stage is not a staged directory"
# A release carries Varanny's programs (make build puts them in
# bin/linux-arm64); install-card.sh would install a stage without them, and
# the cards that update from it would have no Varanny.
for prog in xara varanny; do
  [ -f "$stage/bin/$prog" ] || refuse "$stage/bin/$prog is missing: a release carries Varanny's programs (run make build first)"
done
# And TCIBridge's program: a card whose TCI server is TCIBridge and that has no
# program of its own refuses a stage without it.
[ -f "$stage/bin/tci-bridge" ] || refuse "$stage/bin/tci-bridge is missing: a release carries TCIBridge's program (run make build first)"
# The same for Sardar's Hamlib, the only one the card's services use.
for f in rigctl rigctld models.txt; do
  [ -f "$stage/hamlib/$f" ] || refuse "$stage/hamlib/$f is missing: a release carries Hamlib (run make build first)"
done
# And for the second Hamlib, of Hamlib Streaming: all five files, as
# install-card.sh wants them.
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
  [ -f "$stage/hamlib-stream/$f" ] || refuse "$stage/hamlib-stream/$f is missing: a release carries the second Hamlib (run make build first)"
done
[ -f "$base_os" ] || refuse "$base_os is not a file"
# "unknown" is what build-image.sh has when the checkout is not a git one.
[[ "$commit" =~ ^[0-9a-f]{7,40}$ || "$commit" = unknown ]] || refuse "--commit is not 7 to 40 lower-case hexadecimal digits: $commit"
[[ "$name" =~ ^[A-Za-z0-9._+-]{1,80}$ ]] || refuse "--name has other characters than A-Z a-z 0-9 . _ + -: $name"
raspios=$(grep -m1 '^raspios=[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}$' "$base_os" || true)
kernels=$(grep -m1 '^kernels=' "$base_os" || true)
[ -n "$raspios" ] || refuse "$base_os has no raspios=YYYY-MM-DD line"
[ -n "$kernels" ] || refuse "$base_os has no kernels= line"

version=$(tr -d '[:space:]' < "$stage/VERSION")
printf '%s\n' "version=$version" "commit=$commit" "$raspios" "$kernels" > "$stage/MANIFEST"
chmod 644 "$stage/MANIFEST"

# Owner root: GNU tar's options when it is GNU tar, else BSD tar's. On a Mac,
# BSD tar would also pack each file's extended attributes, as ._<name> members
# and xattr headers: the card would install the ._ files, and compileall fails
# on them. COPYFILE_DISABLE (below) and BSD tar's own options leave them out.
if tar --version 2>/dev/null | grep -q 'GNU tar'; then
  owner=(--owner=0 --group=0 --numeric-owner)
else
  owner=(--uid 0 --gid 0 --no-mac-metadata --no-xattrs)
fi
mkdir -p "$out"
file="$out/$name-update.tar.gz"
# The names are listed, not "." , so that no entry starts with ./ .
entries=()
while IFS= read -r e; do entries+=("$e"); done < <(cd "$stage" && LC_ALL=C ls -A | LC_ALL=C sort)
COPYFILE_DISABLE=1 tar "${owner[@]}" -czf "$file.part" -C "$stage" "${entries[@]}"
mv -f "$file.part" "$file"
echo "$file"
