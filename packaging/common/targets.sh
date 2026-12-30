# packaging/common/targets.sh: the targets the install packages are built for,
# and how one is built on a Mac. It is read, not run, by the three
# scripts/build-*.sh when they get --target, and by build-autotools.sh. It
# only defines names and functions. The caller has die MESSAGE [EXIT] and, for
# all but use_target and is_right, a folder $work that it removes at the end.
#
# Every check here fails closed: only one that looked at everything passes, and
# a step that cannot be done is a die that names it. The tools read with
# LC_ALL=C: in a UTF-8 locale macOS's sed and tr stop at a byte that is not
# UTF-8, and Hamlib's source has such bytes, which a warning can quote.

targets='linux-arm64 linux-amd64 darwin-arm64'

# use_target NAME: sets target and what follows from it. An unknown one is
# refused (exit 2).
#   arch      the machine, for messages
#   platform  Docker's name of it; empty: built on this machine, a Mac
#   image     the image of deploy/build-images.conf; empty with no container
#   system    uname -s and -m of the machine that builds it
#   elf       the ELF header's machine field (bytes 18-19); empty: Mach-O
#   loader    the dynamic linker a Linux program may name
#   triple    Rust's name of it
use_target() {
  case "$1" in
    linux-arm64)
      arch=aarch64 platform=linux/arm64 image=UBUNTU system='Linux aarch64'
      elf=b700 loader=ld-linux-aarch64.so.1 triple=aarch64-unknown-linux-gnu ;;
    linux-amd64)
      arch=x86-64 platform=linux/amd64 image=UBUNTU system='Linux x86_64'
      elf=3e00 loader=ld-linux-x86-64.so.2 triple=x86_64-unknown-linux-gnu ;;
    darwin-arm64)
      arch='arm64 on a Mac' platform='' image='' system='Darwin arm64'
      elf='' loader='' triple=aarch64-apple-darwin ;;
    *) die "unknown target '$1': there are $targets" 2 ;;
  esac
  target=$1
}

# is_right FILE: a program for the target's machine. One that is not there or
# cannot be read is not.
is_right() {
  local is
  [ -f "$1" ] || return 1
  if [ -n "$elf" ]; then
    is=$(set -o pipefail; od -An -tx1 -j18 -N2 "$1" | tr -d ' \n') || return 1
    [ "$is" = "$elf" ]
  else
    is=$(lipo -archs "$1") || return 1
    [ "$is" = arm64 ]
  fi
}

# right_machine: this machine can build the target, or exit 1.
right_machine() {
  local here_is
  here_is="$(uname -s) $(uname -m)"
  [ "$here_is" = "$system" ] || die "$target is not built on this machine, which is $here_is"
}

# only_system_libs FILE [LIBRARY...]: it needs no library but those on every
# system the target is for, and on Linux the ones named here.
only_system_libs() {
  local file=$1 lib more; shift
  more=" $loader $* "
  if [ -n "$elf" ]; then
    LC_ALL=C readelf -d "$file" > "$work/dynamic" || die "readelf cannot read ${file##*/}"
    LC_ALL=C sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p' "$work/dynamic" > "$work/needed"
  else
    LC_ALL=C otool -L "$file" > "$work/dynamic" || die "otool cannot read ${file##*/}"
    LC_ALL=C awk 'NR > 1 { print $1 }' "$work/dynamic" > "$work/needed"
  fi || die "the libraries of ${file##*/} cannot be listed"
  # Every program built here needs the system's C library at least.
  [ -s "$work/needed" ] || die "${file##*/} names no library: its list cannot be right"
  while IFS= read -r lib; do
    case "${elf:+elf}:$lib" in
      :/usr/lib/*|:/System/*) continue ;;
      elf:libc.so.6|elf:libm.so.6|elf:libdl.so.2|elf:libpthread.so.0) continue ;;
    esac
    [ -n "$elf" ] && [[ "$more" == *" $lib "* ]] ||
      die "the ${file##*/} built here needs $lib, which is not on every system"
  done < "$work/needed" || die "the libraries of ${file##*/} cannot be read"
}

# find_lines REGEX FILE OUT: the lines of FILE that match go to OUT. Exit 0:
# there are some, 1: none. Anything else is a die: only grep's own 1 is "none".
find_lines() {
  local rc=0
  : > "$3" || die "${3##*/} cannot be written"
  LC_ALL=C grep -a -E -e "$1" "$2" > "$3" || rc=$?
  [ "$rc" -le 1 ] || die "grep failed (exit $rc) on ${2##*/}"
  return "$rc"
}

# outside FILE...: the lines that name a folder other programs are installed
# in go to $work/outside. Exit 0: there are some, 1: none. The SDK has a
# usr/local of its own, which is not one.
outside_folders='/(usr/local|opt/homebrew|opt/local)([^A-Za-z0-9._-]|$)'
outside() {
  LC_ALL=C sed 's|\.sdk/usr/local|.sdk|g' "$@" > "$work/looked-at" ||
    die "sed failed: not all of $(printf '%s ' "${@##*/}")could be looked through"
  find_lines "$outside_folders" "$work/looked-at" "$work/outside"
}

# mac_env [DIR]: puts DIR, Apple's own programs and the system's folders on
# PATH, and sets mac_cc, the compiler, and the array clean, the start of every
# command of a build: an environment with nothing of the caller's.
#
# /usr/bin/cc and its like are not the compiler: they start it, and if SDKROOT
# does not name the SDK, with /usr/local/include and /usr/local/lib searched
# first. So SDKROOT is set, and the compiler, make and the rest are taken from
# where xcrun finds them, in Xcode or the Command Line Tools. A first compile
# and link that still look in a folder of other programs, or do not say where
# they look, end the build.
#
# clang writes every command and every header it reads to cc-options and
# cc-headers in $work, for mac_check.
mac_env() {
  local xcrun plain=/usr/bin:/bin:/usr/sbin:/sbin make said
  xcrun=$(command -v xcrun) || die "Apple's command line tools are needed: xcode-select --install"
  mac_cc=$(env -i PATH="$plain" "$xcrun" -f clang) && make=$(env -i PATH="$plain" "$xcrun" -f make) &&
    SDKROOT=$(env -i PATH="$plain" "$xcrun" --show-sdk-path) && [ -x "$mac_cc" ] && [ -d "$SDKROOT" ] ||
    die "xcrun does not find Apple's compiler and SDK"
  export PATH="${1:+$1:}${mac_cc%/*}:${make%/*}:$plain"
  mkdir -p "$work/home" "$work/no-pkg-config"
  clean=(env -i HOME="$work/home" TMPDIR="$work" PATH="$PATH" MACOSX_DEPLOYMENT_TARGET=13.0
    SDKROOT="$SDKROOT" CC="$mac_cc" CXX="$mac_cc++" PKG_CONFIG_LIBDIR="$work/no-pkg-config")
  echo 'int main(void) { return 0; }' > "$work/probe.c"
  "${clean[@]}" "$mac_cc" -v -Wl,-v "$work/probe.c" -o "$work/probe" > "$work/probe.log" 2>&1 ||
    { tail -n 30 "$work/probe.log" >&2; die "Apple's compiler does not work"; }
  for said in 'search starts here' 'Library search paths'; do
    find_lines "$said" "$work/probe.log" "$work/said" || die "Apple's compiler does not say where it looks ($said)"
  done
  if outside "$work/probe.log"; then
    cat "$work/outside" >&2
    die "Apple's compiler looks in folders of other programs"
  fi
  clean+=(CC_PRINT_OPTIONS=1 CC_PRINT_OPTIONS_FILE="$work/cc-options"
    CC_PRINT_HEADERS=1 CC_PRINT_HEADERS_FILE="$work/cc-headers")
}

# mac_check LOG...: no command clang ran since mac_env, no header it read and
# no line of these logs names a folder of other programs, or exit 1. A log may
# be empty (go says nothing when all is well), the record of commands may not,
# nor that of headers if clang compiled anything: XARA's build only links.
mac_check() {
  local f
  [ -s "$work/cc-options" ] || die "clang left no record of what it ran"
  for f in "$@"; do [ -f "$f" ] || die "there is no ${f##*/} to look through"; done
  if find_lines '"-cc1"' "$work/cc-options" "$work/compiled"; then
    [ -s "$work/cc-headers" ] || die "clang left no record of the headers it read"
  fi
  [ ! -e "$work/cc-headers" ] || set -- "$work/cc-headers" "$@"
  outside "$work/cc-options" "$@" || return 0
  # Only the words that name one: a command of clang's is long.
  { LC_ALL=C tr ' "' '\n\n' < "$work/outside" | LC_ALL=C grep -a -E "$outside_folders" |
    LC_ALL=C sort -u | LC_ALL=C sed -n 1,10p; } >&2 || echo "(those lines cannot be shown)" >&2
  die "the build used folders of other programs"
}
