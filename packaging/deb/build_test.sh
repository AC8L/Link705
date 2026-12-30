#!/usr/bin/env bash
# Tests for build.sh in a copy of this repository's parts, with pretend
# programs and a pretend docker that logs what it is given and prints a text
# in place of a deb. pack_test.sh tests the packing.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
unset SOURCE_DATE_EPOCH GIT_DIR GIT_WORK_TREE
# Only the copy's own repository, and nobody's settings.
export GIT_CEILING_DIRECTORIES="$tmp" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

programs="$tmp/programs"
mkdir -p "$programs/bin" "$programs/hamlib"
for p in bin/{varanny,xara,benchprobe} hamlib/{rigctl,rigctld}; do
  printf '#!/bin/sh\necho %s\n' "$p" > "$programs/$p"; chmod 755 "$programs/$p"
done
for p in COPYING COPYING.LIB models.txt; do echo "$p" > "$programs/hamlib/$p"; done

copy="$tmp/copy"
mkdir -p "$copy/web" "$copy/tci" "$copy/station" "$copy/scripts"
cp -R "$repo/deploy" "$repo/packaging" "$repo/LICENSE" "$copy/"
cp "$repo/scripts/pinned-image.sh" "$copy/scripts/"
cp -R "$repo/web/link705web" "$copy/web/"
cp -R "$repo/tci/link705tci" "$copy/tci/"
cp -R "$repo/station/link705station" "$copy/station/"
echo 1.5-beta4 > "$copy/VERSION"
commit_time=1600000000
(cd "$copy" && git init -q && GIT_COMMITTER_DATE="$commit_time +0000" GIT_AUTHOR_DATE='1500000000 +0000' \
  git -c user.name=nobody -c user.email=nobody@example.org commit -q --allow-empty -m one) || fail "setup: git"

mkdir "$tmp/bin"
export PRETEND="$tmp/pretend"
mkdir "$PRETEND"
cat > "$tmp/bin/docker" <<'EOT'
#!/bin/sh
printf '%s\n' "$@" > "$PRETEND/args"
# The tree as it is while the container runs.
for a; do case "$a" in *:/tree:ro) cp "${a%:/tree:ro}/DEBIAN/control" "$PRETEND/control" ;; esac; done
case "$(cat "$PRETEND/does")" in
  empty) exit 0 ;;
  fail) echo half; echo "docker: it failed" >&2; exit 125 ;;
esac
echo "a pretend deb"
EOT
chmod +x "$tmp/bin/docker"
export PATH="$tmp/bin:$PATH"

out="$tmp/dist"
# build ARG...: build.sh of the copy. Whatever it ends with, it leaves nothing
# in bin/packages.
build() {
  rm -f "$PRETEND/args" "$PRETEND/control"
  rc=0
  "$BASH" "$copy/packaging/deb/build.sh" "$@" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
  [ -z "$(ls -A "$copy/bin/packages" 2>/dev/null)" ] || fail "build.sh $*: left $(ls -A "$copy/bin/packages") in bin/packages"
}
good() { build "$@"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "build.sh $*: exit $rc: $(cat "$tmp/err")"; }
echo work > "$PRETEND/does"

# The workflow takes a build.sh with these words for one that makes nothing.
grep -q 'not yet' "$here/build.sh" && fail "build.sh says that there is no package"
good linux-arm64 "$programs" "$out"
[ -f "$PRETEND/args" ] || fail "docker was not run"
image=$(sed -n 's/^DEBIAN=//p' "$repo/deploy/build-images.conf")
case "$image" in *@sha256:*) ;; *) fail "setup: the DEBIAN image is '$image'" ;; esac
tree=$(sed -n 's|:/tree:ro$||p' "$PRETEND/args")
case "$tree" in "$copy"/bin/packages/*/*) ;; *) fail "the tree is not in a folder of bin/packages: $tree" ;; esac
cat > "$tmp/wanted" <<EOT
run
--rm
--network
none
-v
$tree:/tree:ro
-v
$copy/packaging/deb:/deb:ro
$image
bash
/deb/pack.sh
/tree
$commit_time
EOT
diff "$tmp/wanted" "$PRETEND/args" >&2 || fail "docker was not run so (< wanted, > is)"
ok "packed in the DEBIAN image of build-images.conf, by its digest, without a network, the tree read-only"

name=link705-1.5-beta4-linux-arm64.deb
[ "$(ls -A "$out")" = $name ] && [ "$(cat "$out/$name")" = "a pretend deb" ] || fail "OUT holds $(ls -A "$out")"
sum=$(sha256 < "$out/$name"); sum=${sum%% *}
[ "$(cat "$tmp/stdout")" = "$name $sum" ] || fail "it says: $(cat "$tmp/stdout")"
grep -qx 'Architecture: arm64' "$PRETEND/control" && grep -qx 'Version: 1.5~beta4' "$PRETEND/control" || fail "arm64: $(cat "$PRETEND/control")"
[ -n "$(find "$out/$name" -perm 644)" ] || fail "the deb's mode is not 644"
good linux-amd64 "$programs" "$out"
grep -qx 'Architecture: amd64' "$PRETEND/control" || fail "amd64: $(cat "$PRETEND/control")"
[ "$(ls -A "$out")" = "link705-1.5-beta4-linux-amd64.deb
$name" ] || fail "OUT holds $(ls -A "$out")"
# From another folder, with names that start there, over an older file.
echo old > "$out/$name"
(cd "$tmp" && umask 077 && good linux-arm64 programs dist) || exit 1
[ "$(cat "$out/$name")" = "a pretend deb" ] && [ -n "$(find "$out/$name" -perm 644)" ] || fail "an older file was not replaced"
ok "the file is link705-1.5-beta4-linux-arm64.deb and -linux-amd64.deb"

epoch_is() { [ "$(tail -n 1 "$PRETEND/args")" = "$1" ] || fail "the time is $(tail -n 1 "$PRETEND/args"), not $1"; }
export SOURCE_DATE_EPOCH=1700000000
good linux-arm64 "$programs" "$out"; epoch_is 1700000000
rm -rf "$out"
# refused WHY ARG...: exit 2, one line, docker not run, no OUT.
refused() {
  local why=$1; shift
  build "$@"
  [ "$rc" -eq 2 ] && [ "$(wc -l < "$tmp/err")" -eq 1 ] || fail "$why: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$PRETEND/args" ] || fail "$why: docker was run"
  [ ! -e "$out" ] || fail "$why: OUT was made"
}
for e in yesterday -1 1.5; do SOURCE_DATE_EPOCH=$e refused "the time $e" linux-arm64 "$programs" "$out"; done
unset SOURCE_DATE_EPOCH
mv "$copy/.git" "$tmp/git"
refused "no time" linux-arm64 "$programs" "$out"
SOURCE_DATE_EPOCH=5 good linux-arm64 "$programs" "$out"; epoch_is 5
mv "$tmp/git" "$copy/.git"
rm -rf "$out"
ok "the time is SOURCE_DATE_EPOCH, else the commit's; with neither it is refused"

# failed WHY ARG...: exit 1 and a message; OUT is not made, and one that is
# there is as it was.
failed() {
  local why=$1; shift
  build "$@"
  [ "$rc" -eq 1 ] && [ -s "$tmp/err" ] || fail "$why: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$out" ] || fail "$why: OUT was made"
  mkdir "$out"; echo old > "$out/$name"
  build "$@"
  [ "$rc" -eq 1 ] && [ "$(ls -A "$out")" = $name ] && [ "$(cat "$out/$name")" = old ] || fail "$why: exit $rc, OUT holds $(ls -A "$out")"
  rm -rf "$out"
}
for does in fail empty; do
  echo $does > "$PRETEND/does"
  failed "docker: $does" linux-arm64 "$programs" "$out"
  [ -e "$PRETEND/args" ] || fail "docker was not run"
done
echo work > "$PRETEND/does"
ok "a docker that fails, or that prints nothing: exit 1, nothing in OUT, no temporary folder left"

mv "$programs/bin/xara" "$tmp/away"
failed "a program missing" linux-arm64 "$programs" "$out"
[ ! -e "$PRETEND/args" ] || fail "a program missing: docker was run"
mv "$tmp/away" "$programs/bin/xara"
mv "$copy/deploy/build-images.conf" "$tmp/away"
failed "no image" linux-arm64 "$programs" "$out"
[ ! -e "$PRETEND/args" ] || fail "no image: docker was run"
mv "$tmp/away" "$copy/deploy/build-images.conf"
# A PATH with no docker: only what is needed as far as the question for it.
mkdir "$tmp/few"; ln -s "$(command -v dirname)" "$tmp/few/dirname"
rc=0
PATH="$tmp/few" "$BASH" "$copy/packaging/deb/build.sh" linux-arm64 "$programs" "$out" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
[ "$rc" -eq 1 ] && grep -qi 'needs docker' "$tmp/err" && [ ! -e "$out" ] || fail "no docker: exit $rc: $(cat "$tmp/err")"
ok "a tree that fails, no image or no docker: exit 1, nothing in OUT"

refused "the Mac" darwin-arm64 "$programs" "$out"
refused "an unknown target" linux-riscv64 "$programs" "$out"
refused "no PROGRAMS" linux-arm64 "$tmp/none" "$out"
refused "PROGRAMS is a file" linux-arm64 "$copy/VERSION" "$out"
refused "an empty PROGRAMS" linux-arm64 '' "$out"
refused "an empty OUT" linux-arm64 "$programs" ''
refused "no arguments"
refused "two arguments" linux-arm64 "$programs"
refused "four arguments" linux-arm64 "$programs" "$out" more
ok "darwin-arm64, an unknown target or a missing PROGRAMS: exit 2, docker not run"
echo "all build tests passed"
