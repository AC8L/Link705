#!/usr/bin/env bash
# Tests for appdir.sh with pretend programs and a pretend docker, which for the
# new Python's compileall leaves a .pyc in each folder it is given; and for the
# files of this folder that go into the AppDir or name its parts.
set -u
# For the files made here, whose modes are compared. appdir.sh has its own.
umask 022
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$here/appdir.sh"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
trap 'rm -rf "${tmp:?}"' EXIT
export PYTHONDONTWRITEBYTECODE=1

for f in appdir.sh linked-versions.sh AppRun launch.py link705.desktop link705.png source-names; do
  [ -f "$here/$f" ] || fail "packaging/appimage/$f is missing"
done

programs="$tmp/programs" lib=python/lib/python3.13
mkdir -p "$programs"/{bin,hamlib,tools,python/bin,python/include,python/share/man,python/lib/pkgconfig} \
  "$programs"/pylib/{flask,flask-1.dist-info} \
  "$programs/$lib"/{json,lib-dynload,ensurepip,idlelib,tkinter,turtledemo,test,pydoc_data,config-3.13-any,site-packages/pip,__pycache__}
for p in bin/{varanny,xara,benchprobe} hamlib/{rigctl,rigctld} tools/{aplay,amixer,alsactl} \
  python/bin/{python3.13,pip3}; do
  printf '#!/bin/sh\necho %s\n' "$p" > "$programs/$p"; chmod 700 "$programs/$p"
done
for p in hamlib/{COPYING,COPYING.LIB,models.txt} pylib/flask/__init__.py pylib/flask-1.dist-info/METADATA \
  python/include/Python.h python/share/man/x python/lib/pkgconfig/x python/lib/libpython3.13.a \
  $lib/{os.py,LICENSE.txt,json/__init__.py,lib-dynload/math.so,__pycache__/os.pyc,site-packages/README.txt} \
  $lib/{ensurepip,idlelib,tkinter,turtledemo,test,pydoc_data,config-3.13-any,site-packages/pip}/x.py; do
  echo "$p" > "$programs/$p"
done
chmod 666 "$programs/pylib/flask/__init__.py"
ln -s python3.13 "$programs/python/bin/python3"
ln -s aplay "$programs/tools/arecord"

# The pretend docker. $tmp/no makes it fail, $tmp/nothing makes it leave no
# byte code, and $tmp/mode holds a mode for the last file it leaves.
mkdir "$tmp/bin"
cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
printf '%s\n' "\$*" >> "$tmp/calls"
[ ! -e "$tmp/no" ] || { echo "no such day" >&2; exit 1; }
[ ! -e "$tmp/nothing" ] || exit 0
seen=no
for a in "\$@"; do
  if [ "\$a" = -p ]; then seen=yes; continue; fi
  [ \$seen = yes ] && [ -d "\$a" ] || continue
  mkdir -p "\$a/__pycache__" && echo pyc > "\$a/__pycache__/x.cpython-313.pyc"
  chmod 600 "\$a/__pycache__/x.cpython-313.pyc"
done
# Only a file of a group of one's own can be made setgid.
if [ -e "$tmp/mode" ]; then
  chgrp "\$(id -g)" "\$a/__pycache__/x.cpython-313.pyc"
  /bin/chmod "\$(cat "$tmp/mode")" "\$a/__pycache__/x.cpython-313.pyc"
fi
EOT
chmod 755 "$tmp/bin/docker"
export PATH="$tmp/bin:$PATH" PACKAGE_DOWNLOADS="$tmp/dl"

if stat -c %a / >/dev/null 2>&1; then mode_name=(-c '%a %n'); else mode_name=(-f '%Lp %N'); fi
# tree DIR: every path below DIR with its mode, a link with its target.
tree() {
  (cd "$1" && find . -mindepth 1 -type d -exec stat "${mode_name[@]}" {} + | sed 's|$|/|' &&
    find . -type f -exec stat "${mode_name[@]}" {} + &&
    find . -type l | while IFS= read -r l; do echo "link $l -> $(readlink "$l")"; done &&
    find . -mindepth 1 ! -type d ! -type f ! -type l | sed 's|^|neither |') | sed 's|^\([^ ]*\) \./|\1 |' | LC_ALL=C sort
}
# contents DIR: every path with its mode, and the checksum of every file.
contents() { tree "$1" && (cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort); }
appdir() { bash "$script" "$@" > "$tmp/out" 2>&1; rc=$?; }

contents "$programs" > "$tmp/before"
app="$programs/a build/AppDir"
mkdir "$programs/a build"
(umask 077; bash "$script" linux-arm64 "$programs" "$app") > "$tmp/out" 2>&1 || fail "exit $?: $(cat "$tmp/out")"
[ ! -s "$tmp/out" ] || fail "it says: $(cat "$tmp/out")"
home="$app/usr/lib/link705"

cat > "$tmp/wanted" <<'EOT'
644 .DirIcon
644 launch.py
644 link705.desktop
644 link705.png
644 usr/share/icons/hicolor/256x256/apps/link705.png
755 AppRun
755 usr/
755 usr/lib/
755 usr/lib/link705/
755 usr/share/
755 usr/share/icons/
755 usr/share/icons/hicolor/
755 usr/share/icons/hicolor/256x256/
755 usr/share/icons/hicolor/256x256/apps/
EOT
tree "$app" | grep -v '^[^ ]* usr/lib/link705/.' > "$tmp/is"
diff "$tmp/wanted" "$tmp/is" >&2 || fail "the root is not this list (< wanted, > is)"
[ "$(stat "${mode_name[@]}" "$app" | cut -d' ' -f1)" = 755 ] || fail "the AppDir has another mode than 755"
for f in AppRun launch.py link705.desktop; do cmp "$here/$f" "$app/$f" || fail "$f is not this folder's"; done
ok "the root of the AppDir is exactly this list"

bash "$here/../common/stage.sh" linux-arm64 appimage "$programs" "$tmp/home" || fail "setup: stage.sh"
(cd "$tmp/home/python" && rm -r include share lib/pkgconfig lib/libpython3.13.a bin/pip3)
(cd "$tmp/home/$lib" && rm -r ensurepip idlelib tkinter turtledemo test pydoc_data config-3.13-any \
  site-packages/README.txt site-packages/pip)
for d in python lib/station lib/web lib/tci lib/pylib; do
  mkdir "$tmp/home/$d/__pycache__"; echo pyc > "$tmp/home/$d/__pycache__/x.cpython-313.pyc"
done
contents "$tmp/home" > "$tmp/wanted"; contents "$home" > "$tmp/is"
diff "$tmp/wanted" "$tmp/is" >&2 || fail "HOME is not as it should be (< wanted, > is)"
[ "$(wc -l < "$tmp/calls" | tr -d ' ')" = 1 ] || fail "docker ran more than once: $(cat "$tmp/calls")"
said="-m compileall -q -j1 --invalidation-mode unchecked-hash -s $app -p /link705 $home/python $home/lib/station $home/lib/web $home/lib/tci $home/lib/pylib"
grep -qF -- "/python/bin/python3 -I -B $said" "$tmp/calls" || fail "the new Python was not called so: $(cat "$tmp/calls")"
ok "HOME is what stage.sh made, less the parts of Python that are left out"

rm -r "${programs:?}/a build"
contents "$programs" | diff "$tmp/before" - >&2 || fail "PROGRAMS changed"
ok "PROGRAMS is unchanged"

# entry GROUP KEY: that value of the desktop file.
entry() { awk -v g="[$1]" -v k="$2=" '/^\[/ { on = $0 == g } on && index($0, k) == 1 { print substr($0, length(k) + 1) }' "$here/link705.desktop"; }
[ "$(entry 'Desktop Entry' Icon)" = link705 ] && [ "$(entry 'Desktop Entry' Name)" = Link705 ] || fail "the desktop file's Icon or Name"
[ "$(entry 'Desktop Entry' Exec)" = link705 ] && [ "$(entry 'Desktop Entry' Actions)" = 'stop;' ] || fail "the desktop file does not start link705, or has other actions"
[ "$(entry 'Desktop Action stop' Exec)" = 'link705 stop' ] && [ "$(entry 'Desktop Action stop' Name)" = 'Stop Link705' ] || fail "the action stop"
[ "$(grep -c '^\[' "$here/link705.desktop")" -eq 2 ] || fail "the desktop file has another number of groups"
if command -v desktop-file-validate >/dev/null; then desktop-file-validate "$here/link705.desktop" || fail "desktop-file-validate"; fi
ok "the desktop file has the name of its icon, Exec without a path, and the two actions: start and stop"

appdir linux-amd64 "$programs" "$programs/AppDir"; [ "$rc" -eq 0 ] || fail "amd64: exit $rc: $(cat "$tmp/out")"
app="$programs/AppDir"
for f in link705.png .DirIcon usr/share/icons/hicolor/256x256/apps/link705.png; do
  cmp "$here/link705.png" "$app/$f" && [ ! -L "$app/$f" ] || fail "$f is not a copy of link705.png"
done
# The PNG's first bytes, then its first chunk: length, IHDR, width, height.
[ "$(od -An -v -tx1 -N24 "$here/link705.png" | tr -d ' \n')" = 89504e470d0a1a0a0000000d494844520000010000000100 ] ||
  fail "link705.png is no PNG of 256 by 256"
ok "the icon is a PNG of 256 by 256, the same at its three places"

bad=$(find "$app" ! -type l \( -perm -4000 -o -perm -2000 -o -perm -020 -o -perm -002 \)) && [ -z "$bad" ] || fail "modes: $bad"
top=$(cd "$app" && pwd -P)
find "$app" -type l > "$tmp/links"; [ -s "$tmp/links" ] || fail "setup: no link in the tree"
while IFS= read -r l; do
  [ -e "$l" ] && at=$(cd "$(dirname "$l")" && cd "$(dirname "$(readlink "$l")")" && pwd -P) || fail "$l leads nowhere"
  case "$at/" in "$top"/*) ;; *) fail "$l leaves the tree" ;; esac
done < "$tmp/links"
for p in "$tmp" "$repo"; do
  grep -rlF -- "$p" "$app" > "$tmp/found"; rc=$?
  [ "$rc" -eq 1 ] || fail "a file names $p (grep $rc): $(cat "$tmp/found")"
done
rm -r "${app:?}"
# refuses CODE WHY ARG...: exit CODE with a message, and no DEST (the last).
refuses() {
  local code=$1 why=$2 last; shift 2
  appdir "$@"; last=${!#}
  [ "$rc" -eq "$code" ] && [ -s "$tmp/out" ] || fail "$why: exit $rc, not $code: $(cat "$tmp/out")"
  [ ! -e "$last" ] || fail "$why: it left DEST"
}
for p in "$programs" "$repo" /tmp/tmp.; do
  echo "made in $p/x" > "$programs/pylib/flask/planted.py"
  refuses 1 "a file that names $p" linux-arm64 "$programs" "$app"
  grep -qF "a file names $p" "$tmp/out" || fail "a file that names $p: $(cat "$tmp/out")"
done
rm "${programs:?}/pylib/flask/planted.py"
ok "no setuid file, nothing writable by others, no link that leaves the tree, no name of a build folder in a text file"

# appdir.sh sets every mode before it looks at them, so here its chmod does
# nothing, and only the one file has a wrong mode.
chmod 644 "$programs/pylib/flask/__init__.py"
mkdir "$tmp/no-chmod"; printf '#!/bin/sh\n' > "$tmp/no-chmod/chmod"; chmod 755 "$tmp/no-chmod/chmod"
for m in '4755 a file runs as its owner' '2755 a file runs as its owner' '775 others can write' '757 others can write'; do
  echo "${m%% *}" > "$tmp/mode"
  PATH="$tmp/no-chmod:$PATH" refuses 1 "a file of mode ${m%% *}" linux-arm64 "$programs" "$app"
  grep -qF "${m#* }: " "$tmp/out" || fail "a file of mode ${m%% *}: $(cat "$tmp/out")"
done
rm "${tmp:?}/mode"
PATH="$tmp/no-chmod:$PATH" appdir linux-arm64 "$programs" "$app"; [ "$rc" -eq 0 ] || fail "right modes: exit $rc: $(cat "$tmp/out")"
rm -r "${app:?}"
chmod 666 "$programs/pylib/flask/__init__.py"
ok "a mode that could not be set is found: setuid, setgid, or writable by others"

for l in libasound.so.2 libssl.so.3 libcrypto.so.3; do
  echo x > "$programs/tools/$l"
  refuses 1 "$l" linux-arm64 "$programs" "$app"; grep -qF "$l" "$tmp/out" || fail "$l is not named: $(cat "$tmp/out")"
  rm "${programs:?}/tools/${l:?}"
done
ok "no libasound, libssl or libcrypto"

: > "$tmp/no"; refuses 1 "a Python that does not compile" linux-arm64 "$programs" "$app"
grep -q 'no such day' "$tmp/out" || fail "what Python said is not shown: $(cat "$tmp/out")"
rm "${tmp:?}/no"
: > "$tmp/nothing"; refuses 1 "a Python that leaves no byte code" linux-arm64 "$programs" "$app"
grep -q 'left no byte code' "$tmp/out" || fail "a Python that leaves no byte code: $(cat "$tmp/out")"
rm "${tmp:?}/nothing"
mv "$programs/$lib/lib-dynload" "$tmp/away"; refuses 1 "a Python without modules" linux-arm64 "$programs" "$app"
mv "$tmp/away" "$programs/$lib/lib-dynload"
mv "$programs/bin/xara" "$tmp/away"; refuses 2 "no xara" linux-arm64 "$programs" "$app"; mv "$tmp/away" "$programs/bin/xara"
refuses 2 "a DEST outside PROGRAMS" linux-arm64 "$programs" "$tmp/elsewhere"
refuses 2 "a DEST outside PROGRAMS by .." linux-arm64 "$programs" "$programs/../elsewhere"
refuses 2 "a DEST in no folder" linux-arm64 "$programs" "$programs/none/AppDir"
refuses 2 "the Mac" darwin-arm64 "$programs" "$app"
refuses 2 "an unknown target" linux-riscv64 "$programs" "$app"
appdir linux-arm64 "$programs"; [ "$rc" -eq 2 ] || fail "two arguments: exit $rc"
mkdir "$app"; echo mine > "$app/file"; appdir linux-arm64 "$programs" "$app"
[ "$rc" -eq 2 ] && [ "$(cat "$app/file")" = mine ] || fail "a DEST that exists: exit $rc"
rm -r "${app:?}"
contents "$programs" | diff "$tmp/before" - >&2 || fail "a run that failed changed PROGRAMS"
ok "a run that fails is exit 1, one that is refused exit 2, and neither leaves DEST"

# The licence texts, and the list that names them.
list="$here/../common/THIRD-PARTY-LICENSES.txt" texts="$here/licenses"
awk '/^  In the AppImage only\./ { on = 1 } /^[^ ]/ { on = 0 } on' "$list" > "$tmp/part"
[ "$(wc -l < "$tmp/part")" -ge 20 ] || fail "the list has no part for the AppImage"
sed -n 's/^\([a-z][a-z0-9-]*\) .*/\1/p' "$here/sources.conf" | grep -vx squashfs-tools > "$tmp/shipped"
sed -n 's/^\([a-z0-9]*\)==.*/\1/p' "$here/../common/requirements.txt" > "$tmp/requirements"
[ "$(wc -l < "$tmp/shipped" | tr -d ' ')" = 4 ] && [ "$(wc -l < "$tmp/requirements" | tr -d ' ')" = 8 ] ||
  fail "setup: not four sources and eight requirements"
{ cat "$tmp/shipped" "$tmp/requirements"; printf '%s\n' cpython musl zlib zstd mimalloc gcc; } | LC_ALL=C sort > "$tmp/wanted"
ls -A "$texts" | LC_ALL=C sort | diff "$tmp/wanted" - >&2 || fail "licenses/ has other texts (< wanted, > there)"
while IFS= read -r n; do
  [ "$(wc -c < "$texts/$n")" -gt 900 ] || fail "licenses/$n is no licence text"
  grep -qE "(^|[ :,])$n([ ,.:]|\$)" "$tmp/part" || fail "the list does not name $n"
done < "$tmp/wanted"
for n in alsa-utils libfuse squashfuse; do
  v=$(sed -n "s/^$n \([^ ]*\) .*/\1/p" "$here/sources.conf")
  grep -qF "    $n $v" "$tmp/part" || fail "the list does not have $n $v"
done
commit=$(sed -n 's|^appimage-runtime .*/\([0-9a-f]\{40\}\)\.tar.*|\1|p' "$here/sources.conf")
[ -n "$commit" ] && grep -qF "$commit" "$tmp/part" && grep -qF "$commit" "$texts/appimage-runtime" || fail "another commit of the runtime"
v=$(sed -n 's/^cpython \([^ ]*\) .*/\1/p' "$here/../common/sources.conf")
grep -qF "CPython $v " "$texts/cpython" || fail "licenses/cpython is not of $v"
ok "every part of sources.conf that is shipped has its licence text, and so has each of the eight requirements"

# What Alpine linked into the runtime is known only once it is built.
for v in "$repo"/bin/packages/appimage-tools/runtime-*.versions; do
  [ -f "$v" ] || continue
  bash "$here/linked-versions.sh" "$v" || fail "$v has a library without a licence text"
done
printf '%s\n' musl-1.2.5-r12 zlib-static-1.4-r0 zstd-static-1.6.0-r1 mimalloc2-dev-2.1.7-r0 clang19-19.1.4-r0 gcc-14.2.0-r4 '' \
  zlib-9.9-r0 > "$tmp/versions"
said=$(bash "$here/linked-versions.sh" "$tmp/versions" 2>&1) && [ -z "$said" ] || fail "the versions of the texts: $said"
sed 's/^zlib-static-1\.4-/zlib-static-1.4.1-/' "$tmp/versions" > "$tmp/newer"
said=$(bash "$here/linked-versions.sh" "$tmp/newer" 2>&1) || fail "another version is exit $?"
[[ "$said" == *'zlib 1.4.1'* ]] && [[ "$said" != *musl* ]] || fail "another zlib: $said"
sed '/^musl/d' "$tmp/versions" > "$tmp/newer"
bash "$here/linked-versions.sh" "$tmp/newer" > "$tmp/out" 2>&1; rc=$?
[ "$rc" -eq 1 ] && grep -q musl "$tmp/out" || fail "a runtime without musl: exit $rc: $(cat "$tmp/out")"
{ echo new-lib-1.0-r0; cat "$tmp/versions"; } > "$tmp/newer"
bash "$here/linked-versions.sh" "$tmp/newer" > "$tmp/out" 2>&1; rc=$?
[ "$rc" -eq 1 ] && grep -q new-lib "$tmp/out" || fail "a library with no licence text: exit $rc: $(cat "$tmp/out")"
ok "a runtime with another version of a library than its licence text is told, and one with another library fails"

while IFS= read -r n; do
  case "$n" in
    */*) [ -f "$repo/$n" ] || fail "source-names: there is no $n" ;;
    *) grep -q "^$n " "$here/sources.conf" || fail "source-names: sources.conf has no $n" ;;
  esac
done < "$here/source-names"
printf '%s\n' alsa-utils appimage-runtime libfuse squashfuse packaging/appimage/runtime.patch packaging/appimage/build-runtime.sh \
  packaging/appimage/images.conf deploy/build-images.conf |
  diff - "$here/source-names" >&2 || fail "source-names is not this list"
ok "source-names names only lines of sources.conf and files that are there"
echo "all appdir tests passed"
