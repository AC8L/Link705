#!/usr/bin/env bash
# packaging/appimage/elf-check.sh FILE MAX_GLIBC [ALLOWED_LIBRARY...]
#
# Checks that an ELF program or library needs no library but those named, by
# their exact names, and no version of glibc above MAX_GLIBC (2.35). Every
# folder it names for its libraries (RPATH, RUNPATH) must begin with $ORIGIN.
# The loader a program names must be glibc's, at its standard place, with its
# name among those allowed. The lists are read with objdump, or with readelf
# where there is no objdump, in a build container as on the machine that
# builds. It says nothing when all is well, else every reason. A static program
# needs nothing and passes.
#
# Not looked at: the machine the file is for, and the versions of libraries
# other than glibc (ALSA_..., GLIBCXX_...), which is right only for a program
# built in the image that has the oldest of those libraries.
#
# only_system_libs of packaging/common/targets.sh is not used: it reads with
# readelf only, allows libdl and libpthread always, and refuses a program that
# needs no library.
#
# Exit codes: 0 all is well, 1 it needs something else, is not an ELF file or
# cannot be read, 2 nothing was looked at: wrong use, no such file, or neither
# objdump nor readelf.
set -euo pipefail
export LC_ALL=C
# finished is set just before each end that is meant, and nowhere else: when
# bash 3.2, macOS's own, ends a script for an unset name, $? can be 0 in the
# trap.
finished=no
trap '[ "$finished" = yes ] || exit 1' EXIT
stop() { echo "elf-check: $1" >&2; finished=yes; exit "$2"; }

[ "$#" -ge 2 ] || stop "usage: elf-check.sh FILE MAX_GLIBC [ALLOWED_LIBRARY...]" 2
file=$1 max=$2; shift 2
version_re='^[0-9]+\.[0-9]+(\.[0-9]+)?$'
[[ "$max" =~ $version_re ]] || stop "'$max' is no version of glibc" 2
[ -f "$file" ] || stop "there is no file $file" 2
allowed=" $* "

[ "$(od -An -tx1 -N4 "$file" | tr -d ' \n')" = 7f454c46 ] || stop "$file is not an ELF file" 1
if command -v objdump >/dev/null; then
  list=(objdump -p)
elif command -v readelf >/dev/null; then
  list=(readelf -W -l -d -V)
else
  stop "objdump or readelf is needed (binutils)" 2
fi
said=$("${list[@]}" "$file" 2>&1) || stop "$file cannot be read by ${list[0]}: $said" 1

# newer VERSION: it is above MAX_GLIBC.
newer() {
  local IFS=. a b i
  a=($1) b=($max)
  for i in 0 1 2; do
    [ "${a[i]:-0}" -eq "${b[i]:-0}" ] || { [ "${a[i]:-0}" -gt "${b[i]:-0}" ]; return; }
  done
  return 1
}

# hex: its input as hexadecimal digits.
hex() { od -An -v -tx1 "$@" | tr -d ' \n'; }
# good_loader AT SIZE: the path of SIZE bytes at AT in the file, which ends with
# a zero byte, is where glibc has a loader that is allowed.
good_loader() {
  local at=$1 size=$2 is x
  [ "$((size))" -gt 1 ] && [ "$((size))" -le 4096 ] || return 1
  is=$(hex -j "$((at))" -N "$((size))" "$file" 2>/dev/null) || return 1
  for x in /lib/ld-linux-aarch64.so.1 /lib64/ld-linux-x86-64.so.2; do
    [[ "$allowed" == *" ${x##*/} "* ]] || continue
    [ "$is" != "$(printf '%s\0' "$x" | hex)" ] || return 0
  done
  return 1
}
# good_folders LIST: each of its parts, with a : between them, is $ORIGIN or
# begins with $ORIGIN/. An empty one is the folder the program is started from.
good_folders() {
  local rest=$1: part
  while [ -n "$rest" ]; do
    part=${rest%%:*} rest=${rest#*:}
    case "$part" in '$ORIGIN'|'$ORIGIN/'*) ;; *) return 1 ;; esac
  done
}

# Of most lines only the parts both tools print alike are looked at.
headers_re='^Program Headers?:'
interpreter_re='^ +INTERP '
# Where the loader's path is, and its size: objdump has the size on the line
# below, readelf on the same one.
place_re='^ +INTERP +(off +)?(0x[0-9a-f]+) +(0x[0-9a-f]+ +0x[0-9a-f]+ +(0x[0-9a-f]+) )?'
size_re='^ +filesz +(0x[0-9a-f]+) '
folders_re='^ +(RPATH|RUNPATH) +(.*)$|\((RPATH|RUNPATH)\)[^[]*\[(.*)\]$'
needed_re='^ +NEEDED +([^ ]+)|\(NEEDED\).*\[(.*)\]'
glibc_re='^ .*GLIBC_([A-Za-z0-9_.]+)'
headers=no interpreter=no at='' size='' above=no needed=' ' glibc=' ' bad=no
wrong() { echo "elf-check: $file $1" >&2; bad=yes; }
while IFS= read -r line; do
  if [[ "$line" =~ $headers_re ]]; then
    headers=yes
  elif [[ "$line" =~ $interpreter_re ]]; then
    interpreter=yes
    if [[ "$line" =~ $place_re ]]; then at=${BASH_REMATCH[2]} size=${BASH_REMATCH[4]} above=yes; fi
    continue
  elif [ "$above" = yes ] && [ -z "$size" ] && [[ "$line" =~ $size_re ]]; then
    size=${BASH_REMATCH[1]}
  elif [[ "$line" =~ $folders_re ]]; then
    kind=${BASH_REMATCH[1]}${BASH_REMATCH[3]} folders=${BASH_REMATCH[2]}${BASH_REMATCH[4]}
    good_folders "$folders" || wrong "has the $kind '$folders', which is not only from \$ORIGIN"
  elif [[ "$line" =~ $needed_re ]]; then
    lib=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
    needed="$needed$lib "
    [[ "$allowed" == *" $lib "* ]] || wrong "needs $lib"
  elif [[ "$line" =~ $glibc_re ]]; then
    version=${BASH_REMATCH[1]}
    [[ "$glibc" != *" $version "* ]] || continue
    glibc="$glibc$version "
    if ! [[ "$version" =~ $version_re ]] || newer "$version"; then
      wrong "needs GLIBC_$version, and $max is the newest it may need"
    fi
  fi
  above=no
done <<<"$said"

# A list that is not whole must not pass.
[ "$headers" = yes ] || wrong "cannot be read by ${list[0]}: it shows no program header"
[ "$interpreter" = no ] || { [ -n "$size" ] && good_loader "$at" "$size"; } ||
  wrong "does not name the loader of glibc at its standard place"
[ "$interpreter" = no ] || [ "$needed" != ' ' ] || wrong "names an interpreter and no library"
[[ "$needed" != *" libc.so.6 "* ]] || [ "$glibc" != ' ' ] || wrong "needs libc.so.6 and names no version of it"
[ "$bad" = no ] || { finished=yes; exit 1; }
finished=yes
