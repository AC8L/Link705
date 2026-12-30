#!/usr/bin/env bash
# release-files.sh --version VERSION --image DIR --packages DIR --sources DIR
#                  --out OUT [--allow-missing]
#
# Puts together what a release has besides the image and the update file, and
# refuses what must not go out. It makes the folder OUT with
#
#   the package files
#   link705-<VERSION>-package-sources.tar.gz   the source of their GPL and LGPL
#                                              parts, with any package only
#   SHA256SUMS          the image's own, byte for byte, then a line for each of
#                       the files above
#   notes-packages.md   what release-notes.sh prints for OUT; empty without a
#                       package
#
# --image is the folder build-image.sh made, --packages has all package files,
# --sources has a folder link705-package-sources-<TARGET> of each package job,
# as keep-sources.sh made it. The last two need not be there. The rules:
#
#   1. The image's SHA256SUMS has two lines, the image and the update file of
#      this VERSION, both with the commit of a private build or both without,
#      and both files have these sums.
#   2. Among the packages is nothing but plain files with the names below, and
#      none is empty.
#   3. A kind whose build.sh has the words "not yet" has no file. Any other
#      has all its files; with --allow-missing one that is missing is said.
#   4. A source file that two jobs kept has the same bytes in both.
#   5. With any package there is Hamlib's archive for the commit of
#      deploy/hamlib.source, with an AppImage also appimage/, with a Mac package
#      mac/. A kind that has a source-names has every file there that
#      keep-sources.sh keeps for it; else any one file will do.
#   6. Without a package the sources are not looked at.
#
# Sources of a kind that has no package here are left out. The time in the
# archive is SOURCE_DATE_EPOCH if it is set, else that of the commit, and its
# README.txt names the commit, so the same input gives the same file each time.
#
# Prints a line for each file SHA256SUMS names, with its size, and one for each
# kind of which something is missing.
#
# Exit codes: 0 done; 1 refused by a rule, or failed; 2 wrong use, a VERSION or
# a time that is none, no commit, an OUT that exists. A run that fails leaves no
# OUT.
set -euo pipefail
unset CDPATH
umask 022
export LC_ALL=C
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
. "$here/release-sources.sh"
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 made=no work=''
die() { echo "release-files: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  [ -z "$work" ] || rm -rf "${work:?}"
  if [ "$finished" != yes ]; then
    [ "$made" = no ] || rm -rf "${out:?}"
    exit "$code"
  fi
}
trap clean_up EXIT
usage() {
  die "usage: release-files.sh --version VERSION --image DIR --packages DIR --sources DIR --out OUT [--allow-missing]" 2
}
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

version='' image='' packages='' sources='' out='' allow_missing=no
while [ "$#" -gt 0 ]; do
  if [ "$1" = --allow-missing ]; then allow_missing=yes; shift; continue; fi
  [ "$#" -ge 2 ] && [ -n "$2" ] || usage
  case "$1" in
    --version) version=$2 ;;
    --image) image=$2 ;;
    --packages) packages=$2 ;;
    --sources) sources=$2 ;;
    --out) out=$2 ;;
    *) usage ;;
  esac
  shift 2
done
[ -n "$version" ] && [ -n "$image" ] && [ -n "$packages" ] && [ -n "$sources" ] && [ -n "$out" ] || usage
# No ~, which GitHub changes in a file's name.
[[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z.+-]*$ ]] || die "'$version' is no version" 2
case "$out" in /*) ;; *) out=$PWD/$out ;; esac
# With a slash at its end, a link that leads nowhere does not look like one.
while [[ "$out" == ?*/ ]]; do out=${out%/}; done
[ ! -e "$out" ] && [ ! -L "$out" ] || die "$out exists already" 2

# The packages of a release, in the order of their lines in SHA256SUMS.
names=(
  "link705-$version-linux-arm64.deb"
  "link705-$version-linux-amd64.deb"
  "link705-$version-linux-aarch64.AppImage"
  "link705-$version-linux-x86_64.AppImage"
  "link705-$version-macos-arm64.pkg"
)
top=link705-$version-package-sources
kind_of() {
  case "$1" in *.deb) echo deb ;; *.AppImage) echo appimage ;; *.pkg) echo mac ;; esac
}

# 1. The image's list. It is made anew from what was read, to see that there is
# nothing else in it.
sums=$image/SHA256SUMS
[ -f "$sums" ] || die "$sums is missing"
bad="$sums has not just the two lines of the image and the update file of $version"
{ IFS= read -r first && IFS= read -r second; } < "$sums" || die "$bad"
image_file=${first:66} update_file=${second:66}
label=${image_file#"link705-$version"}
label=${label%.img.xz}
[[ "$label" =~ ^(-[0-9a-f]{7,40})?$ ]] && [ "$image_file" = "link705-$version$label.img.xz" ] &&
  [ "$update_file" = "link705-$version$label-update.tar.gz" ] || die "$bad"
printf '%s  %s\n' "${first:0:64}" "$image_file" "${second:0:64}" "$update_file" | cmp -s - "$sums" || die "$bad"
for line in "$first" "$second"; do
  file=$image/${line:66}
  [ -f "$file" ] || die "$file is missing"
  sum=$(sha256 < "$file") || die "$file could not be read"
  [ "${sum%% *}" = "${line:0:64}" ] || die "$file does not have the SHA-256 of $sums"
done

# 2. What is among the packages.
shopt -s nullglob dotglob
for file in "$packages"/*; do
  known=no
  for name in "${names[@]}"; do [ "${file##*/}" != "$name" ] || known=yes; done
  [ "$known" = yes ] || die "$file has not the name of a package of $version"
  [ -f "$file" ] && [ ! -L "$file" ] && [ -s "$file" ] || die "$file is empty or not a plain file"
done

# 3. What must be there. there: the kinds with a file; to_publish: the files.
there=' ' missing='' to_publish=()
for kind in deb appimage mac; do
  build=$root/packaging/$kind/build.sh lacks=''
  [ -f "$build" ] || die "$build is missing"
  ready=yes
  ! grep -q 'not yet' "$build" || ready=no
  for name in "${names[@]}"; do
    [ "$(kind_of "$name")" = "$kind" ] || continue
    if [ -e "$packages/$name" ]; then
      [ "$ready" = yes ] || die "there is $name, and packaging/$kind/build.sh says it is not built yet"
      to_publish+=("$name")
      case "$there" in *" $kind "*) ;; *) there="$there$kind " ;; esac
    elif [ "$ready" = yes ]; then
      [ "$allow_missing" = yes ] || die "$name is missing"
      lacks="$lacks $name"
    fi
  done
  [ -z "$lacks" ] || missing="${missing}missing:$lacks"$'\n'
done

if [ "$there" != ' ' ]; then
  made_from=$(git -C "$root" log -1 --format='%H %ct' 2>/dev/null) && [[ "$made_from" =~ ^[0-9a-f]{40,64}\ [0-9]+$ ]] ||
    die "$root has no commit to name in README.txt" 2
  epoch=${SOURCE_DATE_EPOCH:-${made_from#* }}
  [[ "$epoch" =~ ^[0-9]{1,10}$ ]] || die "the time '$epoch' is not a number of seconds" 2
  work=$(mktemp -d) && [ -d "$work" ] || die "there is no folder to work in"
  tree=$work/tree
  mkdir "$tree"

  # 4. The jobs' folders, laid over one another.
  for job in "$sources"/*; do
    case "${job##*/}" in
      link705-package-sources-linux-arm64|link705-package-sources-linux-amd64|link705-package-sources-darwin-arm64) ;;
      *) die "$job is not the sources of a package job" ;;
    esac
    for dir in "$job"/*; do
      part=${dir##*/}
      case "$part" in hamlib|appimage|mac) ;; *) die "$dir is not a folder of keep-sources.sh" ;; esac
      case "$there hamlib " in *" $part "*) ;; *) continue ;; esac
      for file in "$dir"/*; do
        to=$tree/$part/${file##*/}
        [ -f "$file" ] && [ ! -L "$file" ] && [ -s "$file" ] || die "$file is empty or not a plain file"
        if [ -e "$to" ]; then
          cmp -s "$file" "$to" || die "two jobs kept $part/${file##*/} with different bytes"
        else
          mkdir -p "$tree/$part"
          cp "$file" "$to" || die "$file could not be copied"
        fi
      done
    done
  done

  # 5. The sources that must be there.
  commit=$(sed -n 's/^COMMIT=//p' "$root/deploy/hamlib.source") && [[ "$commit" =~ ^[0-9a-f]{40}$ ]] ||
    die "deploy/hamlib.source has no COMMIT= line of 40 hexadecimal digits"
  [ -f "$tree/hamlib/hamlib-$commit.tar" ] || die "there is a package, and hamlib/hamlib-$commit.tar is not among the sources"
  for part in appimage mac; do
    case "$there" in
      *" $part "*) [ -d "$tree/$part" ] || die "there is a package of packaging/$part, and no $part/ among the sources" ;;
      *) continue ;;
    esac
    [ -e "$root/packaging/$part/source-names" ] || continue
    list=$(source_files "$part") || exit 1
    while IFS= read -r file; do
      [ -f "$tree/$part/$file" ] || die "there is a package of packaging/$part, and $part/$file is not among the sources"
    done <<< "$list"
  done

  {
    cat <<EOF
The source code of the GPL and LGPL parts of the Link705 $version packages,
exactly as they were built. You do not need it to run Link705.

hamlib/    Hamlib, rigctl and rigctld: in every package. GPL-2.0-or-later and LGPL-2.1-or-later.
EOF
    [ ! -d "$tree/appimage" ] || cat <<EOF
appimage/  alsa-utils (GPL-2.0), and the AppImage runtime with libfuse (LGPL-2.1)
           and squashfuse: in the AppImage.
EOF
    [ ! -d "$tree/mac" ] || cat <<EOF
mac/       bash (GPL-3.0-or-later) and its patches: in the Mac package.
EOF
    cat <<EOF

The packages were made from this commit of Link705's own source, which has
every build script: ${made_from% *}
A release's commit is at https://github.com/AC8L/Link705 under the release's tag.
EOF
  } > "$tree/README.txt"
fi

mkdir -p "$(dirname "$out")"
mkdir "$out"
made=yes
cp "$sums" "$out/SHA256SUMS"
if [ "$there" != ' ' ]; then
  for name in "${to_publish[@]}"; do
    cp "$packages/$name" "$out/$name" || die "$out/$name could not be written"
  done
  # tar's own programs differ from system to system; this gives the same bytes.
  python3 -I - "$tree" "$out/$top.tar.gz" "$top" "$epoch" <<'EOF' || die "$top.tar.gz could not be made"
import gzip, os, sys, tarfile

tree, out, top, epoch = sys.argv[1:]
paths = {top: tree}
for folder, folders, files in os.walk(tree):
    for name in folders + files:
        path = os.path.join(folder, name)
        paths[top + "/" + os.path.relpath(path, tree)] = path
with open(out, "wb") as raw, \
        gzip.GzipFile(filename="", mode="wb", compresslevel=9, fileobj=raw, mtime=0) as packed, \
        tarfile.open(fileobj=packed, mode="w", format=tarfile.GNU_FORMAT) as tar:
    for name in sorted(paths):
        member = tarfile.TarInfo(name)
        member.mtime = int(epoch)
        if os.path.isdir(paths[name]):
            member.type, member.mode = tarfile.DIRTYPE, 0o755
            tar.addfile(member)
        else:
            member.mode = 0o755 if name.endswith(".sh") else 0o644
            member.size = os.path.getsize(paths[name])
            with open(paths[name], "rb") as f:
                tar.addfile(member, f)
EOF
  for name in "${to_publish[@]}" "$top.tar.gz"; do
    sum=$(sha256 < "$out/$name") || die "$out/$name could not be read"
    printf '%s  %s\n' "${sum%% *}" "$name" >> "$out/SHA256SUMS"
  done
fi
"$BASH" "$here/release-notes.sh" "$version" "$out" > "$out/notes-packages.md" || die "the notes could not be made"

while read -r _ name; do
  file=$out/$name
  [ -e "$file" ] || file=$image/$name
  size=$(wc -c < "$file")
  echo "$name $((size)) bytes"
done < "$out/SHA256SUMS"
printf '%s' "$missing"
finished=yes
