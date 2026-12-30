#!/usr/bin/env bash
# Tests for elf-check.sh with a pretend objdump and readelf, which print a made
# up list of what a program needs. No test needs binutils.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
trap 'rm -rf "${tmp:?}"' EXIT
script="$here/elf-check.sh"
[ -f "$script" ] || fail "packaging/appimage/elf-check.sh is missing"

# PATH is one folder with what the script may use: no real objdump is found.
mkdir "$tmp/bin"
for p in od tr cat; do ln -s "$(command -v $p)" "$tmp/bin/$p" || fail "there is no $p"; done
# One that fails has printed its whole list before.
tool() {
  printf '#!/bin/sh\ncat "%s"\n[ ! -e "%s" ] || { echo "it broke off" >&2; exit 1; }\n' \
    "$tmp/says" "$tmp/fails" > "$tmp/bin/$1"
  chmod +x "$tmp/bin/$1"
}
tool objdump
# interpreter PATH: the program names that loader, 16 bytes from its start.
interpreter() {
  { printf '\177ELF and more   '; printf '%s\0' "$1"; echo rest; } > "$tmp/a program"
  size=$(printf '0x%06x' $((${#1} + 1)))
}
interpreter /lib/ld-linux-aarch64.so.1
# check ARG...: elf-check.sh by each bash; they agree, or the test fails.
check() {
  local shell first=
  for shell in "$(command -v bash)" /bin/bash; do
    PATH="$tmp/bin" "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
    [ -z "$first" ] || [ "$first" = "$rc" ] || fail "$shell ends with $rc, the other with $first"
    first=$rc
    [ ! -s "$tmp/stdout" ] || fail "it printed: $(cat "$tmp/stdout")"
  done
}
allowed=(2.35 libasound.so.2 libc.so.6 ld-linux-aarch64.so.1)
# needs LIBRARY... -- VERSION...: what objdump -p prints of such a program.
# With $path set, "RPATH FOLDERS" or "RUNPATH FOLDERS", it has that entry too.
path=
needs() {
  local version=no x
  {
    printf '\na program:     file format elf64-littleaarch64\n\nProgram Header:\n'
    printf '    PHDR off    0x0000000000000040 vaddr 0x0000000000000040 paddr 0x0000000000000040 align 2**3\n'
    printf '         filesz 0x00000000000001f8 memsz 0x00000000000001f8 flags r--\n'
    printf '  INTERP off    0x0000000000000010 vaddr 0x0000000000000238 paddr 0x0000000000000238 align 2**0\n'
    printf '         filesz %s memsz %s flags r--\n' "$size" "$size"
    printf '\nDynamic Section:\n'
    [ -z "$path" ] || printf '  %-20s %s\n' "${path%% *}" "${path#* }"
    for x; do
      case "$version:$x" in
        no:--) version=yes; printf '  INIT                 0x00000000000005b8\n\nVersion References:\n  required from libc.so.6:\n' ;;
        no:*) printf '  NEEDED               %s\n' "$x" ;;
        *) printf '    0x06969197 0x00 03 %s\n' "$x" ;;
      esac
    done
  } > "$tmp/says"
}
# refused WHY TEXT: exit 1, and what is said has TEXT.
refused() {
  check "$tmp/a program" "${allowed[@]}"
  [ "$rc" -eq 1 ] && grep -q -F -e "$2" "$tmp/err" || fail "$1: exit $rc: $(cat "$tmp/err")"
}
fine() {
  check "$tmp/a program" "${allowed[@]}"
  [ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "$1: exit $rc: $(cat "$tmp/err")"
}

needs libasound.so.2 libc.so.6 ld-linux-aarch64.so.1 -- GLIBC_2.17 GLIBC_2.35 GLIBC_2.2.5 ALSA_0.9
fine "a program that is right"
printf '\nx:	file format elf64-x86-64\n\nProgram Header:\n    LOAD off    0x0 vaddr 0x0\n' > "$tmp/says"
fine "a static program"
ok "a program that needs only the libraries named and no newer glibc passes, and so does a static one"

needs libasound.so.2 libfoo.so.1 libc.so.6 -- GLIBC_2.17
refused "a library that is not named" libfoo.so.1
needs libc.so.6.1 libc.so.6 -- GLIBC_2.17; refused "a name that only begins like one" libc.so.6.1
needs libcxso.6 libc.so.6 -- GLIBC_2.17; refused "a dot that stands for any letter" libcxso.6
needs libc.so libc.so.6 -- GLIBC_2.17; refused "a part of a name that is allowed" "needs libc.so"
grep -q 'needs libc\.so$' "$tmp/err" || fail "it says: $(cat "$tmp/err")"
needs libfoo.so.1 libbar.so.2 libc.so.6 -- GLIBC_2.38
refused "two libraries and a version" libfoo.so.1
grep -q libbar.so.2 "$tmp/err" && grep -q GLIBC_2.38 "$tmp/err" || fail "not all of it is said: $(cat "$tmp/err")"
ok "a program that needs another library is refused, and each is named"

for v in 2.38 2.36 3.0 2.35.1 2.100 PRIVATE ABI_DT_RELR; do
  needs libc.so.6 -- GLIBC_2.17 "GLIBC_$v" GLIBC_2.34; refused "GLIBC_$v" "GLIBC_$v"
done
ok "a program that needs a newer glibc, or a version of it that is no number, is refused"

# paths LIST: the function LIST prints what a tool says of a program with
# $path. Only folders given from the program's own place pass.
paths() {
  local kind x
  for kind in RUNPATH RPATH; do
    for x in '$ORIGIN/../lib' '$ORIGIN' '$ORIGIN/../lib:$ORIGIN/a b'; do
      path="$kind $x"; "$1"; fine "$1, $path"
    done
    for x in /b/lib '$ORIGIN/../lib:/b/lib' '/b/lib:$ORIGIN' '$ORIGIN:' lib '$ORIGINAL/lib' '/b/$ORIGIN'; do
      path="$kind $x"; "$1"; refused "$1, $path" "$kind"
    done
  done
  path=
}
by_objdump() { needs libc.so.6 -- GLIBC_2.17; }
paths by_objdump
ok "a program with an RPATH or RUNPATH to a folder of the system is refused"

# loaders LIST: only the standard place of the loader that is allowed passes.
loaders() {
  local x
  for x in /nix/ld-linux-aarch64.so.1 /lib/ld-linux-aarch64.so.1.x /lib/ld-linux-aarch64.so /lib64/ld-linux-x86-64.so.2 \
    /lib/ld-musl-aarch64.so.1 ''; do
    interpreter "$x"; "$1"; refused "$1, the loader '$x'" "the loader"
  done
  interpreter /lib64/ld-linux-x86-64.so.2; "$1"
  check "$tmp/a program" 2.35 libasound.so.2 libc.so.6 ld-linux-x86-64.so.2
  [ "$rc" -eq 0 ] || fail "$1, the loader of the other machine: exit $rc: $(cat "$tmp/err")"
  check "$tmp/a program" 2.35 libasound.so.2 libc.so.6
  [ "$rc" -eq 1 ] || fail "$1, a loader and none allowed: exit $rc"
  interpreter /lib/ld-linux-aarch64.so.1; "$1"; fine "$1, the loader"
  size=0x0fffff; "$1"; refused "$1, a loader past the end of the file" "the loader"
  interpreter /lib/ld-linux-aarch64.so.1
}
loaders by_objdump
ok "a program that names another loader, or the right one in another place, is refused"

needs -- ; refused "an interpreter and no library" "no library"
needs libc.so.6 -- ; refused "libc.so.6 and no version" "no version"
echo "nothing to see" > "$tmp/says"; refused "a list that is none" "cannot be read"
: > "$tmp/says"; refused "an empty list" "cannot be read"
needs libc.so.6 -- GLIBC_2.17
: > "$tmp/fails"; refused "an objdump that fails" "cannot be read"; rm "$tmp/fails"
ok "a list that cannot be whole is refused"

for text in '#!/bin/sh' '' ELF; do
  printf '%s' "$text" > "$tmp/text"; check "$tmp/text" "${allowed[@]}"
  [ "$rc" -eq 1 ] && grep -q 'not an ELF' "$tmp/err" || fail "a file with '$text': exit $rc: $(cat "$tmp/err")"
done
ok "a file that is not ELF is refused"

rm "$tmp/bin/objdump"
check "$tmp/a program" "${allowed[@]}"
[ "$rc" -eq 2 ] && grep -q 'objdump' "$tmp/err" && grep -q readelf "$tmp/err" || fail "neither tool: exit $rc: $(cat "$tmp/err")"
ok "without objdump and readelf it says so (exit 2)"

tool readelf
# As readelf prints it: every version in the first table, then one a line.
readelf_says() {
  cat > "$tmp/says" <<EOT

Program Headers:
  Type           Offset   VirtAddr           PhysAddr           FileSiz  MemSiz   Flg Align
  PHDR           0x000040 0x0000000000000040 0x0000000000000040 0x0001f8 0x0001f8 R   0x8
  INTERP         0x000010 0x0000000000000238 0x0000000000000238 $size $size R   0x1

Dynamic section at offset 0xfd90 contains 2 entries:
  Tag        Type                         Name/Value
 0x0000000000000001 (NEEDED)             Shared library: [$1]
 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]${path:+
 0x000000000000001d (${path%% *})            Library runpath: [${path#* }]}

Version symbols section '.gnu.version' contains 2 entries:
  000:   0 (*local*)       2 ($2)

Version needs section '.gnu.version_r' contains 1 entry:
  000000: Version: 1  File: libc.so.6  Cnt: 2
  0x0010:   Name: GLIBC_2.17  Flags: none  Version: 2
  0x0020:   Name: $2  Flags: none  Version: 3
EOT
}
readelf_says libasound.so.2 GLIBC_2.34; fine "readelf, a program that is right"
readelf_says libfoo.so.1 GLIBC_2.34; refused "readelf, another library" libfoo.so.1
readelf_says libasound.so.2 GLIBC_2.38; refused "readelf, a newer glibc" GLIBC_2.38
readelf_says libasound.so.2 GLIBC_2.34
: > "$tmp/fails"; refused "a readelf that fails" "cannot be read"; rm "$tmp/fails"
by_readelf() { readelf_says libasound.so.2 GLIBC_2.34; }
paths by_readelf
loaders by_readelf
ok "readelf serves where there is no objdump"

for args in '' "$tmp/a program" "$tmp/none|2.35" "$tmp|2.35" "$tmp/a program|" "$tmp/a program|2" "$tmp/a program|libc.so.6|2.35"; do
  list=(); while [ -n "$args" ]; do
    list+=("${args%%|*}"); case "$args" in *'|'*) args=${args#*|}; [ -n "$args" ] || list+=('') ;; *) args= ;; esac
  done
  check ${list[@]+"${list[@]}"}
  [ "$rc" -eq 2 ] && [ -s "$tmp/err" ] || fail "wrong use (${list[*]-}): exit $rc: $(cat "$tmp/err")"
done
ok "wrong use, or no such file, is exit 2"

echo "all elf-check tests passed"
