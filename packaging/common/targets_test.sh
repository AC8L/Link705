#!/usr/bin/env bash
# Tests for targets.sh: the three build scripts take their targets from it and
# from nowhere else, and the card's build does not read it; a build on the Mac
# finds nothing in the folders other programs are installed in, or is refused.
# The first part uses a tree of its own with fakes, the last one Apple's real
# compiler, on a Mac that has it. No test uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "$tmp"' EXIT

[ -f "$here/targets.sh" ] || fail "packaging/common/targets.sh is missing"
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

tree="$tmp/tree"; common="$tree/packaging/common"
mkdir -p "$tree/scripts" "$tree/deploy" "$common" "$tree/third_party" "$tmp/bin" "$tmp/dl"
cp "$repo"/scripts/{build-varanny,build-hamlib,build-xara,pinned-image,pinned-go}.sh "$tree/scripts/"
cp "$repo"/deploy/{varanny.source,hamlib.source,build-images.conf} "$tree/deploy/"
cp "$repo/go.mod" "$tree/"; cp -R "$repo/third_party/xara" "$tree/third_party/"
cp "$here/targets.sh" "$here/fetch-source.sh" "$common/"
go=$(bash "$repo/scripts/pinned-go.sh")
echo archive > "$tmp/dl/x.tar.gz"; sum=$(sha256 < "$tmp/dl/x.tar.gz" | cut -d' ' -f1)
for t in linux-arm64 linux-amd64 linux-riscv64; do
  echo "go-$t ${go#go} https://example.invalid/x.tar.gz $sum"
  echo "rust-$t 1.85.1 https://example.invalid/x.tar.gz $sum"
done > "$common/sources.conf"
# docker: leaves pretend programs whose machine field is $tmp/field.
cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a; do case "\$a" in *:/out)
  d=\${a%:/out}
  for n in varanny xara rigctl rigctld; do { printf '\177ELF56789012345678'; cat "$tmp/field"; } > "\$d/\$n"; chmod 755 "\$d/\$n"; done
  for n in models.txt COPYING COPYING.LIB hamlib-$(sed -n 's/^COMMIT=//p' "$repo/deploy/hamlib.source").tar; do echo x > "\$d/\$n"; done ;;
esac; done
EOT
chmod +x "$tmp/bin/docker"
export PATH="$tmp/bin:$PATH" PACKAGE_DOWNLOADS="$tmp/dl"
unset GO BUILD_JOBS BUILD_IMAGES VARANNY_SOURCE HAMLIB_SOURCE XARA_SOURCES
: > "$tmp/calls"
# run <script> <args...>
run() { local s=$1; shift; bash "$tree/scripts/build-$s.sh" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }

for s in varanny hamlib xara; do
  run $s --target linux-riscv64 "$tmp/new-$s"
  [ "$rc" -eq 2 ] && [ ! -e "$tmp/new-$s" ] || fail "$s: a target that is not in targets.sh: exit $rc, not 2"
done
sed 's|^    darwin-arm64)$|    linux-riscv64)\
      arch=riscv64 platform=linux/riscv64 image=UBUNTU system="Linux riscv64"\
      elf=f300 loader=ld-linux-riscv64-lp64d.so.1 triple=riscv64gc-unknown-linux-gnu ;;\
&|' "$here/targets.sh" > "$common/targets.sh"
printf '\363\000' > "$tmp/field"
for s in varanny hamlib xara; do
  : > "$tmp/calls"; run $s --target linux-riscv64 "$tmp/new-$s"
  [ "$rc" -eq 0 ] || fail "$s: a target added to targets.sh: exit $rc: $(cat "$tmp/err")"
  grep -q -e "^docker run .*--platform linux/riscv64 " "$tmp/calls" || fail "$s: the container is not for linux/riscv64: $(cat "$tmp/calls")"
  grep -q -e "bash /scripts/build-$s.sh --target linux-riscv64 --native /out" "$tmp/calls" || fail "$s: the container does not run it for linux-riscv64: $(cat "$tmp/calls")"
  run $s --target linux-mips "$tmp/none"; [ "$rc" -eq 2 ] && [ ! -e "$tmp/none" ] || fail "$s: linux-mips: exit $rc, not 2"
done
ok "the three scripts take their targets from targets.sh: one added there is known to all, an unknown one is exit 2 in all"

printf '\267\000' > "$tmp/field"
for s in varanny hamlib xara; do
  run $s "$tmp/card-$s"; [ "$rc" -eq 0 ] || fail "$s for the card: exit $rc: $(cat "$tmp/err")"
  run $s --target linux-arm64 "$tmp/arm-$s"; [ "$rc" -eq 0 ] || fail "$s for linux-arm64: exit $rc: $(cat "$tmp/err")"
done
echo '# changed' >> "$common/targets.sh"
for s in varanny hamlib xara; do
  run $s --target linux-arm64 --check "$tmp/arm-$s"; [ "$rc" -eq 3 ] || fail "$s: a changed targets.sh: exit $rc, not 3"
  run $s --check "$tmp/card-$s"; [ "$rc" -eq 0 ] || fail "$s: a changed targets.sh, the card's: exit $rc, not 0"
done
rm "$common/targets.sh"
for s in varanny hamlib xara; do
  run $s --check "$tmp/card-$s"; [ "$rc" -eq 0 ] || fail "$s: the card's build needs targets.sh: exit $rc"
  run $s --target linux-arm64 --check "$tmp/arm-$s"; [ "$rc" -eq 2 ] || fail "$s: no targets.sh: exit $rc, not 2"
done
ok "a changed targets.sh builds every target again; the card's build does not read it"

# in_env <xcrun> <commands>: the commands after mac_env, with that xcrun, in a
# shell that has read targets.sh. Its folder is $tmp/work.
in_env() {
  rm -rf "$tmp/work"; mkdir -p "$tmp/work" "$tmp/xbin"; cp "$1" "$tmp/xbin/xcrun"; chmod +x "$tmp/xbin/xcrun"
  PATH="$tmp/xbin:$PATH" work="$tmp/work" bash -c 'set -euo pipefail
    die() { echo "$1" >&2; exit "${2:-1}"; }
    . "$1"; mac_env; eval "$2"' - "$here/targets.sh" "$2" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
}
mkdir -p "$tmp/xcode/MacOSX.sdk"
cat > "$tmp/xcrun" <<EOT
#!/bin/sh
[ "\$1" = -f ] && echo "$tmp/xcode/\$2" || echo "$tmp/xcode/MacOSX.sdk"
EOT
printf '#!/bin/sh\ncat "%s"\n' "$tmp/says" > "$tmp/xcode/clang"; chmod +x "$tmp/xcode/clang"
says() { printf '%s\n' 'search starts here:' "$@" 'Library search paths:' > "$tmp/says"; }
says " $tmp/xcode/MacOSX.sdk/usr/local/include"
in_env "$tmp/xcrun" :; [ "$rc" -eq 0 ] || fail "the SDK's own usr/local: exit $rc: $(cat "$tmp/err")"
for d in /usr/local/include -L/usr/local/lib /opt/homebrew/include /opt/local/lib; do
  says " $d"; in_env "$tmp/xcrun" :
  [ "$rc" -eq 1 ] && grep -q -F -e "$d" "$tmp/err" || fail "a compiler that looks in $d: exit $rc: $(cat "$tmp/err")"
done
says
in_env "$tmp/xcrun" 'mac_check'; [ "$rc" -eq 1 ] || fail "no record of clang's: exit $rc, not 1"
in_env "$tmp/xcrun" 'echo clang > "$work/cc-options"; mac_check "$work/no.log"'; [ "$rc" -eq 1 ] || fail "a log that is not there: exit $rc, not 1"
in_env "$tmp/xcrun" 'echo "clang -I/x/MacOSX.sdk/usr/local/include" > "$work/cc-options"; echo fine > "$work/a.log"; mac_check "$work/a.log"'
[ "$rc" -eq 0 ] || fail "a clean build: exit $rc: $(cat "$tmp/err")"
for f in cc-options cc-headers a.log; do
  in_env "$tmp/xcrun" 'echo clang > "$work/cc-options"; : > "$work/a.log"; echo "x /usr/local/include/y.h" >> "$work/'$f'"; mac_check "$work/a.log"'
  [ "$rc" -eq 1 ] && grep -q /usr/local/include/y.h "$tmp/err" || fail "/usr/local in $f: exit $rc: $(cat "$tmp/err")"
done
ok "a compiler that looks in /usr/local, Homebrew's or MacPorts' folder, or a build that names one, is refused (exit 1)"

# The check fails closed. A byte that is not UTF-8 ends macOS's sed in a UTF-8
# locale: 0xe9, a Latin-1 e with an accent, in a log beside a record that names
# /usr/local.
utf8=C.UTF-8; [ "$(uname -s)" != Darwin ] || utf8=en_US.UTF-8
latin1() {
  in_env "$tmp/xcrun" "export LC_ALL=$utf8; echo '\"clang\" \"-I/usr/local/include\"' > \"\$work/cc-options\"; printf 'warning: caf\\351 $1\\n' > \"\$work/a.log\"; mac_check \"\$work/a.log\""
}
for more in '' /usr/local/share; do
  latin1 "$more"
  [ "$rc" -eq 1 ] && grep -q "folders of other programs" "$tmp/err" && grep -q "${more:-/usr/local/include}" "$tmp/err" ||
    fail "a byte that is not UTF-8 in a log hides /usr/local: exit $rc: $(cat "$tmp/err")"
done
in_env "$tmp/xcrun" "export LC_ALL=$utf8; echo clang > \"\$work/cc-options\"; printf 'caf\\351\\n' > \"\$work/a.log\"; mac_check \"\$work/a.log\""
[ "$rc" -eq 0 ] || fail "a byte that is not UTF-8 in a clean build: exit $rc: $(cat "$tmp/err")"
ok "a byte that is not UTF-8 in a log hides nothing and refuses nothing"

# broken <tool> <exit code>: a pretend one, first on PATH during the check.
broken() { printf '#!/bin/sh\nexit %s\n' "$2" > "$tmp/xcode/$1"; chmod +x "$tmp/xcode/$1"; }
check='echo clang > "$work/cc-options"; echo fine > "$work/a.log"; mac_check "$work/a.log"'
for t in sed grep; do
  broken $t 2
  in_env "$tmp/xcrun" :; [ "$rc" -eq 1 ] && grep -q "$t " "$tmp/err" || fail "$t fails on the first compile: exit $rc, not 1: $(cat "$tmp/err")"
  mv "$tmp/xcode/$t" "$tmp/broken-$t"
  in_env "$tmp/xcrun" "PATH=$tmp/late:\$PATH; mkdir -p $tmp/late; cp $tmp/broken-$t $tmp/late/$t; $check"; rm -rf "$tmp/late"
  [ "$rc" -eq 1 ] && grep -q "$t " "$tmp/err" || fail "$t fails after the build: exit $rc, not 1: $(cat "$tmp/err")"
done
if [ "$(id -u)" -ne 0 ]; then
  for f in cc-options cc-headers a.log; do
    in_env "$tmp/xcrun" "echo clang > \"\$work/cc-options\"; echo x > \"\$work/cc-headers\"; echo x > \"\$work/a.log\"; chmod 000 \"\$work/$f\"; mac_check \"\$work/a.log\""
    [ "$rc" -eq 1 ] && grep -q "failed.*$f" "$tmp/err" || fail "$f that cannot be read: exit $rc, not 1: $(cat "$tmp/err")"
  done
else
  echo "skipped: a record or log that cannot be read: root reads all of them"
fi
in_env "$tmp/xcrun" "echo '\"clang\" \"-cc1\" \"x.c\"' > \"\$work/cc-options\"; echo fine > \"\$work/a.log\"; mac_check \"\$work/a.log\""
[ "$rc" -eq 1 ] && grep -q headers "$tmp/err" || fail "a compile with no record of its headers: exit $rc, not 1: $(cat "$tmp/err")"
cp "$tmp/says" "$tmp/said"
for l in 'search starts here' 'Library search paths'; do
  grep -v "$l" "$tmp/said" > "$tmp/says"; in_env "$tmp/xcrun" :
  [ "$rc" -eq 1 ] && grep -q "does not say where" "$tmp/err" || fail "a compiler that does not say '$l': exit $rc, not 1: $(cat "$tmp/err")"
done
cp "$tmp/said" "$tmp/says"
ok "a check that cannot be made is a failure (exit 1): a tool that fails, a record or log that is missing"

# libs <elf or empty> <libraries as the tool prints them>: only_system_libs.
libs() {
  printf '#!/bin/sh\ncat "%s"\n' "$tmp/listed" > "$tmp/xcode/readelf"; cp "$tmp/xcode/readelf" "$tmp/xcode/otool"; chmod +x "$tmp/xcode/readelf" "$tmp/xcode/otool"
  in_env "$tmp/xcrun" "elf='$1' loader=ld.so; $2 only_system_libs a.out"
}
printf 'a.out:\n\t/usr/lib/libSystem.B.dylib (x)\n' > "$tmp/listed"; libs '' ''; [ "$rc" -eq 0 ] || fail "libSystem alone: exit $rc: $(cat "$tmp/err")"
printf ' 0x1 (NEEDED)  Shared library: [libc.so.6]\n' > "$tmp/listed"; libs b700 ''; [ "$rc" -eq 0 ] || fail "libc alone: exit $rc: $(cat "$tmp/err")"
for e in '' b700; do
  echo a.out: > "$tmp/listed"; libs "$e" ''
  [ "$rc" -eq 1 ] && grep -q "no library" "$tmp/err" || fail "no library listed ('$e'): exit $rc, not 1: $(cat "$tmp/err")"
done
for t in awk: sed:b700; do
  broken ${t%:*} 2; mv "$tmp/xcode/${t%:*}" "$tmp/xcode/off"
  printf 'a.out:\n\t/usr/lib/libSystem.B.dylib (x)\n 0x1 (NEEDED)  Shared library: [libc.so.6]\n' > "$tmp/listed"
  libs "${t#*:}" "cp $tmp/xcode/off $tmp/xcode/${t%:*}; hash -r;"; rm "$tmp/xcode/${t%:*}"
  [ "$rc" -eq 1 ] && grep -q "libraries of a.out cannot be listed" "$tmp/err" || fail "the libraries, ${t%:*} fails: exit $rc, not 1: $(cat "$tmp/err")"
done
ok "a program whose libraries cannot be listed, or that lists none, is refused (exit 1)"

if [ "$(uname -s) $(uname -m)" != "Darwin arm64" ] || ! xcrun -f clang >/dev/null 2>&1; then
  echo "skipped: Apple's real compiler, which is not on this system"
  echo "all targets tests passed"
  exit 0
fi
# The real compiler, and a header and a library planted where the caller's
# environment and the cc first on the caller's PATH find them.
real=$(command -v xcrun)
printf '#!/bin/sh\nexec %s "$@"\n' "$real" > "$tmp/real-xcrun"
p="$tmp/planted"; mkdir -p "$p/include" "$p/lib" "$p/bin"
echo '#define PLANTED 1' > "$p/include/planted.h"
echo 'int planted(void) { return 0; }' > "$tmp/lib.c"
cc -c "$tmp/lib.c" -o "$tmp/lib.o" && ar rc "$p/lib/libplanted.a" "$tmp/lib.o" 2>/dev/null || fail "setup: cc"
printf '#!/bin/sh\nexec /usr/bin/cc -I%s/include -L%s/lib "$@"\n' "$p" "$p" > "$p/bin/cc"; chmod +x "$p/bin/cc"
printf '#include <planted.h>\nint main(void) { return !PLANTED; }\n' > "$tmp/header.c"
printf 'int planted(void);\nint main(void) { return planted(); }\n' > "$tmp/library.c"
echo 'int main(void) { return 0; }' > "$tmp/plain.c"
export PATH="$p/bin:$PATH" CPATH="$p/include" LIBRARY_PATH="$p/lib" CPPFLAGS="-I$p/include" LDFLAGS="-L$p/lib"
cc "$tmp/header.c" -o "$tmp/a.out" && cc "$tmp/library.c" -lplanted -o "$tmp/a.out" || fail "setup: the caller's cc does not find what was planted"
cat > "$tmp/Makefile" <<EOT
header: ; \$(CC) \$(CPPFLAGS) $tmp/header.c -o $tmp/a.out
library: ; \$(CC) $tmp/library.c \$(LDFLAGS) -lplanted -o $tmp/a.out
plain: ; \$(CC) \$(CPPFLAGS) $tmp/plain.c \$(LDFLAGS) -o $tmp/a.out
EOT
in_env "$tmp/real-xcrun" '
  for cc in "$mac_cc" cc clang gcc "$mac_cc++ -x c"; do
    "${clean[@]}" $cc "'"$tmp"'/plain.c" -o "$work/a.out"
    ! "${clean[@]}" $cc "'"$tmp"'/header.c" -o "$work/a.out" || die "$cc finds the planted header"
    ! "${clean[@]}" $cc "'"$tmp"'/library.c" -lplanted -o "$work/a.out" || die "$cc finds the planted library"
  done
  "${clean[@]}" make -f "'"$tmp"'/Makefile" plain
  ! "${clean[@]}" make -f "'"$tmp"'/Makefile" header || die "make finds the planted header"
  ! "${clean[@]}" make -f "'"$tmp"'/Makefile" library || die "make finds the planted library"
  mac_check'
[ "$rc" -eq 0 ] || fail "in the build's environment: exit $rc: $(cat "$tmp/err")"
ok "a header or library planted in the caller's folders is not found in the build's environment, by cc or through make"

in_env "$tmp/real-xcrun" '"${clean[@]}" cc -I/usr/local/include "'"$tmp"'/plain.c" -L/usr/local/lib -o "$work/a.out" 2>/dev/null; mac_check'
[ "$rc" -eq 1 ] && grep -q '/usr/local' "$tmp/err" || fail "clang's own record of -I/usr/local/include: exit $rc: $(cat "$tmp/err")"
in_env "$tmp/real-xcrun" 'export LC_ALL=en_US.UTF-8; "${clean[@]}" cc -I/usr/local/include "'"$tmp"'/plain.c" -o "$work/a.out"; printf "caf\351\n" > "$work/a.log"; mac_check "$work/a.log"'
[ "$rc" -eq 1 ] && grep -q '/usr/local/include' "$tmp/err" || fail "the same beside a log that is not UTF-8: exit $rc: $(cat "$tmp/err")"
# /usr/bin/clang, not told the SDK, adds /usr/local where a Mac has that
# folder: the build's record shows it.
env -i PATH=/usr/bin:/bin /usr/bin/clang -v -Wl,-v "$tmp/plain.c" -o "$tmp/a.out" >"$tmp/shim" 2>&1
if sed 's|\.sdk/usr/local||g' "$tmp/shim" | grep -q /usr/local; then
  in_env "$tmp/real-xcrun" '"${clean[@]}" env -u SDKROOT /usr/bin/clang "'"$tmp"'/plain.c" -o "$work/a.out"; mac_check'
  [ "$rc" -eq 1 ] && grep -q /usr/local/include "$tmp/err" && grep -q /usr/local/lib "$tmp/err" ||
    fail "/usr/bin/clang without SDKROOT: exit $rc: $(cat "$tmp/err")"
fi
ok "a real compile that names /usr/local is refused, and so is Apple's /usr/bin/clang where it adds that folder by itself"

echo "all targets tests passed"
