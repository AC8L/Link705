#!/usr/bin/env bash
# Tests for build.sh with a pretend docker, pretend builders and a pretend
# appdir.sh, in a tree of its own; and for build-mksquashfs.sh with the same
# docker. No test builds anything or uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
trap 'rm -rf "${tmp:?}"' EXIT
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

for f in build.sh build-mksquashfs.sh linked-versions.sh; do
  [ -f "$here/$f" ] || fail "packaging/appimage/$f is missing"
done
! grep -qi 'not yet' "$here/build.sh" || fail "build.sh has the words that mean it builds nothing"

tree="$tmp/tree"; a="$tree/packaging/appimage" c="$tree/packaging/common" programs="$tmp/some programs" out="$tmp/an out"
mkdir -p "$a" "$c" "$tree/scripts" "$tree/deploy" "$tmp/bin" "$tmp/dl" "$programs"
cp "$here/build.sh" "$here/build-mksquashfs.sh" "$here/linked-versions.sh" "$here/elf-check.sh" "$a/"
cp "$repo/packaging/common/targets.sh" "$repo/packaging/common/fetch-source.sh" "$repo/packaging/common/THIRD-PARTY-LICENSES.txt" "$c/"
cp "$repo/scripts/pinned-image.sh" "$tree/scripts/"; cp "$repo/deploy/build-images.conf" "$tree/deploy/"
echo 9.8-test7 > "$tree/VERSION"
: > "$c/sources.conf"
echo archive > "$tmp/dl/tools.tar.gz"
echo "squashfs-tools 1 https://example.invalid/tools.tar.gz $(sha256 < "$tmp/dl/tools.tar.gz" | cut -d' ' -f1)" > "$a/sources.conf"
export PACKAGE_DOWNLOADS="$tmp/dl"

# builder FILE LINES: a pretend script that notes its call, fails when
# $tmp/fail names it, and else runs LINES.
builder() {
  { echo '#!/usr/bin/env bash'; echo "echo \"${1##*/} \$*\" >> '$tmp/calls'"
    echo "[ \"\$(cat '$tmp/fail')\" != ${1##*/} ] || { echo it broke >&2; exit 1; }"; echo "$2"; } > "$1"
}
echo none > "$tmp/fail"
builder "$c/build-python.sh" ''
builder "$a/build-alsa-tools.sh" ''
builder "$a/build-runtime.sh" 'mkdir -p "$2"; printf "runtime of $1\n" > "$2/runtime-$1"
printf "%s\n" musl-1.2.5-r12 zlib-static-1.4.9-r0 zstd-static-1.6.0-r1 mimalloc2-dev-2.1.7-r0 clang19-19.1.4-r0 gcc-14.2.0-r4 > "$2/runtime-$1.versions"
[ ! -e "'"$tmp"'/unknown" ] || echo new-lib-1.0-r0 >> "$2/runtime-$1.versions"'
builder "$a/appdir.sh" 'mkdir "$3"; echo "AppDir of $1" > "$3/AppRun"'

# The pretend docker. It notes its words, one a line. The packing it does on
# the files of this machine: the paths of the volumes are put in place of the
# container's, and a pretend mksquashfs notes what it gets. The build of
# mksquashfs leaves its three files; the look over the programs nothing.
case "$(uname -m)" in arm64|aarch64) machine='\267\000' platform=linux/arm64 ;; *) machine='\076\000' platform=linux/amd64 ;; esac
cat > "$tmp/mksquashfs" <<EOT
#!/bin/sh
printf '%s\n' "\$*" > "$tmp/packed"
echo "\${SOURCE_DATE_EPOCH-unset}" > "$tmp/epoch"
cat "\$1/AppRun" > "\$2"
[ ! -f "$tmp/big" ] || cat "$tmp/big" >> "\$2"
EOT
cat > "$tmp/bin/docker" <<EOT
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$tmp/docker.last"
name=look
for w in "\$@"; do
  case "\$w" in
    --volume=*:/appdir:ro) appdir=\${w#--volume=}; appdir=\${appdir%:/appdir:ro} ;;
    --volume=*:/out) outdir=\${w#--volume=}; outdir=\${outdir%:/out} ;;
    /t/mksquashfs) name=pack ;;
    --volume=*:/src/squashfs-tools.tar.gz:ro) name=tools ;;
  esac
done
echo "docker \$name" >> "$tmp/calls"
cp "$tmp/docker.last" "$tmp/docker.\$name"
[ "\$(cat "$tmp/fail")" != \$name ] || { echo "it broke" >&2; exit 1; }
case \$name in
  tools) printf '\177ELF56789012345678$machine rest\n' | tee "\$outdir/mksquashfs" "\$outdir/readelf" "\$outdir/libctf-nobfd.so.0" > /dev/null ;;
  pack)
    while [ "\$1" != env ]; do shift; done
    words=()
    for w in "\$@"; do
      case "\$w" in
        /t/mksquashfs) w="$tmp/mksquashfs" ;;
        /appdir) w=\$appdir ;;
        /out/*) w=\$outdir/\${w#/out/} ;;
      esac
      words+=("\$w")
    done
    SOURCE_DATE_EPOCH=5 "\${words[@]}" ;;
esac
EOT
chmod 755 "$tmp/mksquashfs" "$tmp/bin/docker"
export PATH="$tmp/bin:$PATH"
build() { : > "$tmp/calls"; bash "$a/build.sh" "$@" > "$tmp/out" 2>&1; rc=$?; }
if stat -c %a / >/dev/null 2>&1; then mode() { stat -c %a "$1"; }; else mode() { stat -f %Lp "$1"; }; fi

tools="$tree/bin/packages/appimage-tools"
for t in linux-arm64:aarch64 linux-amd64:x86_64; do
  target=${t%:*} file="$out/link705-9.8-test7-linux-${t#*:}.AppImage"
  SOURCE_DATE_EPOCH=7 build "$target" "$programs" "$out"
  [ "$rc" -eq 0 ] || fail "$target: exit $rc: $(cat "$tmp/out")"
  printf 'runtime of %s\nAppDir of %s\n' "$target" "$target" | cmp - "$file" || fail "$target: the file is not the runtime and the image"
  [ "$(mode "$file")" = 755 ] || fail "$target: the file's mode is $(mode "$file")"
  [ -z "$(ls -A "$programs")" ] || fail "$target: PROGRAMS holds $(ls -A "$programs")"
  for call in "build-python.sh $target $programs" "build-alsa-tools.sh $target $programs" "build-runtime.sh $target $tools" \
    "docker look" "docker pack"; do
    grep -qxF "$call" "$tmp/calls" || fail "$target: no call '$call': $(cat "$tmp/calls")"
  done
done
[ "$(ls -A "$out" | wc -l | tr -d ' ')" = 2 ] || fail "OUT has more than the two files: $(ls -A "$out")"
ok "the file is the runtime followed by the image, mode 755, with the name of its architecture"

# The words from env on, one a line in the note.
[ "$(sed -n '/^env$/,$p' "$tmp/docker.pack" | tr '\n' ' ')" = "env -u SOURCE_DATE_EPOCH /t/mksquashfs /appdir /out/image -noappend -comp zstd -Xcompression-level 19 -b 1M -all-root -no-xattrs -repro-time 0 -quiet -no-progress " ] ||
  fail "mksquashfs is called so: $(sed -n '/^env$/,$p' "$tmp/docker.pack" | tr '\n' ' ')"
grep -q ' -noappend -comp zstd .* -no-progress$' "$tmp/packed" && [ "$(cat "$tmp/epoch")" = unset ] || fail "it got: $(cat "$tmp/packed" "$tmp/epoch")"
for d in pack look; do
  grep -qx -- '--network=none' "$tmp/docker.$d" && grep -qx -- "--platform=$platform" "$tmp/docker.$d" ||
    fail "the container $d has a network or is for another machine"
done
ok "mksquashfs gets these arguments and no SOURCE_DATE_EPOCH"

# The look: these libraries and no other, and this version of glibc.
grep -qx -- '--env=TARGET=linux-amd64' "$tmp/docker.look" || fail "the look is for another target"
tr -s ' \\\n' ' ' < "$tmp/docker.look" |
  grep -qF ' 2.35 libc.so.6 libm.so.6 libpthread.so.0 libdl.so.2 librt.so.1 libresolv.so.2 libgcc_s.so.1 libasound.so.2 "$loader"' ||
  fail "the look allows other libraries: $(cat "$tmp/docker.look")"
grep -q 'is_right "$f"' "$tmp/docker.look" || fail "the look does not ask for the machine"
grep -q 'zlib 1\.4\.9' "$tmp/out" || fail "another zlib than its licence text is not told: $(cat "$tmp/out")"

# The same lines, run here on a small AppDir with a pretend elf-check.sh, which
# refuses the file $tmp/bad names. A script and a text are no programs. /tmp/ is
# replaced first: on Linux $tmp itself begins with it.
look="$tmp/look"; mkdir -p "$look/usr/bin" "$look/usr/lib"
awk 'on; /^-c$/ { on = 1 }' "$tmp/docker.look" |
  sed -e "s|/tmp/|$tmp/look.|g" -e "s|/appdir|$look|g" -e "s|/src/elf-check.sh|$tmp/pretend-check|" -e "s|/src/targets.sh|$c/targets.sh|" > "$tmp/lines"
echo 'echo "$1" >> "$0.calls"; [ "${1##*/}" != "$(cat "${0%/*}/bad")" ]' > "$tmp/pretend-check"
printf '\177ELF56789012345678\076\000 rest\n' | tee "$look/usr/bin/one" "$look/usr/lib/two.so" > /dev/null
echo 'about \177ELF' > "$look/AppRun"
looks() {
  echo "$1" > "$tmp/bad"; rm -f "$tmp/pretend-check.calls"
  TARGET=linux-amd64 bash "$tmp/lines" > "$tmp/out" 2>&1; rc=$?
}
looks none; [ "$rc" -eq 0 ] || fail "good programs are refused: exit $rc: $(cat "$tmp/out")"
[ "$(LC_ALL=C sort "$tmp/pretend-check.calls" | tr '\n' ' ')" = "$look/usr/bin/one $look/usr/lib/two.so " ] || fail "looked at: $(cat "$tmp/pretend-check.calls")"
for f in one two.so; do looks $f; [ "$rc" -ne 0 ] || fail "$f is refused by elf-check.sh, and the build goes on"; done
printf '\177ELF56789012345678\267\000 rest\n' > "$look/usr/lib/two.so"
looks none; [ "$rc" -ne 0 ] && grep -q two.so "$tmp/out" || fail "a program for another machine: exit $rc: $(cat "$tmp/out")"
rm "${look:?}/usr/bin/one" "${look:?}/usr/lib/two.so"
looks none; [ "$rc" -ne 0 ] || fail "an AppDir with no program passes"
ok "every program is looked at for its machine, its libraries and glibc, and the versions of the licence texts are compared"

file="$out/link705-9.8-test7-linux-aarch64.AppImage"
for step in build-python.sh build-alsa-tools.sh build-runtime.sh appdir.sh look pack; do
  # An old file of the same name does not outlive a run that fails.
  rm -rf "${out:?}"; mkdir "$out"; echo old > "$file"
  echo "$step" > "$tmp/fail"
  build linux-arm64 "$programs" "$out"
  [ "$rc" -eq 1 ] && grep -q '^build: ' "$tmp/out" || fail "$step fails: exit $rc: $(cat "$tmp/out")"
  [ -z "$(ls -A "$out")" ] && [ -z "$(ls -A "$programs")" ] || fail "$step fails: OUT or PROGRAMS has $(ls -A "$out" "$programs")"
done
echo none > "$tmp/fail"; : > "$tmp/unknown"; echo old > "$file"
build linux-arm64 "$programs" "$out"
[ "$rc" -eq 1 ] && grep -q new-lib "$tmp/out" && [ -z "$(ls -A "$out")" ] && [ -z "$(ls -A "$programs")" ] ||
  fail "a runtime with a library that has no licence text: exit $rc, OUT has $(ls -A "$out"): $(cat "$tmp/out")"
rm "${tmp:?}/unknown"
rm -rf "${tree:?}/bin"; echo tools > "$tmp/fail"
build linux-arm64 "$programs" "$out"
[ "$rc" -eq 1 ] && [ -z "$(ls -A "$out")" ] || fail "no mksquashfs: exit $rc"
echo none > "$tmp/fail"
build linux-arm64 "$programs" "$out"; [ "$rc" -eq 0 ] && [ -f "$file" ] || fail "after the failures: exit $rc: $(cat "$tmp/out")"
dd if=/dev/zero of="$tmp/big" bs=1000000 count=40 2>/dev/null
build linux-arm64 "$programs" "$out"
[ "$rc" -eq 1 ] && [ -z "$(ls -A "$out")" ] || fail "a file over 40 MB: exit $rc, OUT has $(ls -A "$out")"
rm "${tmp:?}/big"
ok "a step that fails leaves no file in OUT"

rm -rf "${out:?}"
for t in darwin-arm64 linux-riscv64; do
  build "$t" "$programs" "$out"
  [ "$rc" -eq 2 ] && [ ! -e "$out" ] && [ ! -s "$tmp/calls" ] || fail "$t: exit $rc: $(cat "$tmp/out" "$tmp/calls")"
done
build linux-arm64 "$programs"; [ "$rc" -eq 2 ] || fail "two arguments: exit $rc"
build linux-arm64 "$tmp/no-such" "$out"; [ "$rc" -eq 2 ] && [ ! -e "$out" ] || fail "no PROGRAMS: exit $rc"
ok "darwin-arm64 and an unknown target are exit 2"

# build-mksquashfs.sh by itself.
t="$tmp/the tools"
pack() { : > "$tmp/calls"; bash "$a/build-mksquashfs.sh" "$@" > "$tmp/out" 2>&1; rc=$?; }
pack "$t"
[ "$rc" -eq 0 ] && [ "$(mode "$t/mksquashfs")" = 755 ] && [ -f "$t/.mksquashfs.stamp" ] || fail "mksquashfs: exit $rc: $(cat "$tmp/out")"
tr -s ' \\\n' ' ' < "$tmp/docker.tools" |
  grep -qF "mksquashfs CONFIG=1 GZIP_SUPPORT=0 XZ_SUPPORT=0 LZO_SUPPORT=0 LZ4_SUPPORT=0 LZMA_XZ_SUPPORT=0 ZSTD_SUPPORT=1 COMP_DEFAULT=zstd USE_PREBUILT_MANPAGES=y" ||
  fail "make is called in another way: $(cat "$tmp/docker.tools")"
grep -qx -- "--platform=$platform" "$tmp/docker.tools" || fail "mksquashfs is not built for the machine that packs"
pack "$t"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] || fail "it is built again: $(cat "$tmp/calls")"
for f in mksquashfs readelf libctf-nobfd.so.0 .mksquashfs.stamp; do
  rm "${t:?}/${f:?}"
  pack "$t"; [ "$rc" -eq 0 ] && [ -s "$tmp/calls" ] && [ -f "$t/$f" ] || fail "without $f it is not built again"
done
echo '# changed' >> "$a/build-mksquashfs.sh"; echo tools > "$tmp/fail"
pack "$t"; [ "$rc" -eq 1 ] && [ -z "$(ls -A "$t")" ] || fail "a build that fails: exit $rc, and leaves $(ls -A "$t")"
pack; [ "$rc" -eq 2 ] || fail "no OUT: exit $rc"
ok "build-mksquashfs.sh builds once, for the machine that packs, and a failed build leaves nothing"
echo "all build tests passed"
