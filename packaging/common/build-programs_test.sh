#!/usr/bin/env bash
# Tests for build-programs.sh with pretend build scripts, a pretend Go in a
# pretend archive, and uname and Apple's tools as fakes. The script runs in a
# tree of its own. No test builds anything or uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT

[ -f "$here/build-programs.sh" ] || fail "packaging/common/build-programs.sh is missing"

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
tree="$tmp/tree"; common="$tree/packaging/common"; out="$tmp/programs"
mkdir -p "$common" "$tree/scripts" "$tree/cmd/benchprobe" "$tree/internal/x" "$tmp/bin" "$tmp/dl"
cp "$here/build-programs.sh" "$here/fetch-source.sh" "$here/targets.sh" "$common/"
cp "$here/../../scripts/pinned-go.sh" "$tree/scripts/"
printf 'module x\n\ngo 1.99.0\n\ntoolchain go1.99.1\n' > "$tree/go.mod"
echo 'sums' > "$tree/go.sum"
echo 'package main' > "$tree/cmd/benchprobe/main.go"
echo 'package x' > "$tree/internal/x/x.go"
script="$common/build-programs.sh"
export PACKAGE_DOWNLOADS="$tmp/dl"

# program TARGET FILE [TYPE...]: the headers of an ELF program for the target,
# with one program header of each TYPE (default 1, a part to load; 2 is the
# list of libraries, 3 the interpreter); for the Mac a file the fakes of lipo
# and otool know.
cat > "$tmp/program" <<'EOT'
#!/bin/sh
target=$1 file=$2; shift 2
[ $# -gt 0 ] || set -- 1
zeros() { i=0; while [ $i -lt "$1" ]; do printf '\000'; i=$((i + 1)); done; }
{ case "$target" in
    linux-arm64) m='\267' ;;
    linux-amd64) m='\076' ;;
    *) echo 'arm64 on a mac'; m= ;;
  esac
  if [ -n "$m" ]; then
    printf '\177ELF\002\001\001'; zeros 9; printf "\\002\\000$m\\000\\001"; zeros 11
    printf '\100'; zeros 19; printf "\\100\\000\\070\\000\\00$#\\000"; zeros 6
    for t; do printf "\\00$t"; zeros 55; done
  fi; } > "$file"
chmod 755 "$file"
EOT
fake() { cat > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
# Apple's tools are where xcrun says. The caller has a lipo and an otool of
# its own, which must not be asked.
mkdir -p "$tmp/xcode/MacOSX.sdk"
fake xcrun <<EOT
#!/bin/sh
[ "\$1" = -f ] && echo "$tmp/xcode/\$2" || echo "$tmp/xcode/MacOSX.sdk"
EOT
printf '#!/bin/sh\necho "search starts here:"; echo "Library search paths:"\n' > "$tmp/xcode/clang"
cat > "$tmp/xcode/lipo" <<'EOT'
#!/bin/sh
grep -q 'arm64 on a mac' "$2" && echo arm64 || echo x86_64
EOT
cat > "$tmp/xcode/otool" <<EOT
#!/bin/sh
echo "\$2:"; cat "$tmp/libs"
EOT
chmod +x "$tmp/xcode"/{clang,lipo,otool}
for t in lipo otool; do printf '#!/bin/sh\necho "caller %s" >> "%s"\necho arm64\n' $t "$tmp/caller-tools" | fake $t; done
fake uname <<EOT
#!/bin/sh
case "\$1" in -m) cat "$tmp/machine" ;; *) cat "$tmp/system" ;; esac
EOT
printf '\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0)\n' > "$tmp/libs"
echo Linux > "$tmp/system"; echo aarch64 > "$tmp/machine"

# The three build scripts, as far as build-programs.sh sees them: a stamp of
# the target and a source, --check, and "not yet" for the Mac without a patch.
commit=0123456789012345678901234567890123456789
pretend() {
  cat > "$tree/scripts/build-$1.sh" <<EOT
name=$1 tmp=$tmp commit=$commit
[ "\$1" = --target ] || exit 9
target=\$2; shift 2
check=0; [ "\$1" != --check ] || { check=1; shift; }
out=\$1
if [ \$name = varanny ] && [ \$target = darwin-arm64 ] && [ ! -e "\$tmp/patch" ]; then
  echo "build-varanny: darwin-arm64: not yet" >&2; exit 3
fi
mkdir -p "\$out"
if [ \$name = hamlib ]; then stamp=\$out/.stamp; else stamp=\$out.\$name.stamp; fi
now="\$name \$target \$(cat "\$tmp/source-\$name")"
if [ "\$(cat "\$stamp" 2>/dev/null)" = "\$now" ]; then echo "build-\$name: up to date"; exit 0; fi
[ \$check = 0 ] || exit 3
echo "\$name \$target" >> "\$tmp/calls"
rm -f "\${stamp:?}"
[ ! -e "\$tmp/fails-\$name" ] || { echo "no \$name today" >&2; exit "\$(cat "\$tmp/fails-\$name")"; }
if [ \$name = hamlib ]; then
  for p in rigctl rigctld; do sh "\$tmp/program" \$target "\$out/\$p"; done
  for f in models.txt COPYING COPYING.LIB hamlib-\$commit.tar; do echo \$f > "\$out/\$f"; done
else
  sh "\$tmp/program" \$target "\$out/\$name"
fi
[ ! -e "\$tmp/forgets" ] || rm -f "\${out:?}/\$(cat "\$tmp/forgets")"
echo "\$now" > "\$stamp"
EOT
  echo one > "$tmp/source-$1"
}
for p in hamlib xara varanny; do pretend $p; done

# go VERSION FILE NAME: a Go that says what it is given, and with what.
go() {
  cat > "$2" <<EOT
#!/bin/sh
if [ "\$1" = env ]; then [ "\$GOTOOLCHAIN" = local ] && echo $1; exit 0; fi
echo "go $3 \$PWD \$*" >> "$tmp/calls"
env > "$tmp/go-env"
# As go leaves its modules: nobody may write them.
for d in "\$GOMODCACHE" "\$GOCACHE"; do
  case "\$d" in "\$TMPDIR"/*) mkdir -p "\$d/m"; echo m > "\$d/m/f"; chmod -R a-w "\$d" ;; esac
done
[ ! -e "$tmp/fails-go" ] || { echo "no go today" >&2; exit 3; }
t=\$GOOS-\$GOARCH; [ ! -e "$tmp/wrong-machine" ] || t=linux-amd64
while [ \$# -gt 0 ]; do
  [ "\$1" != -o ] || sh "$tmp/program" "\$t" "\$2" \$(cat "$tmp/headers" 2>/dev/null)
  shift
done
EOT
  chmod +x "$2"
}
mkdir -p "$tmp/src/go/bin"
go go1.99.1 "$tmp/src/go/bin/go" archive
tar -czf "$tmp/dl/go.tar.gz" -C "$tmp/src" go
sum=$(sha256 < "$tmp/dl/go.tar.gz" | cut -d' ' -f1)
for t in linux-arm64 darwin-arm64; do
  echo "go-$t 1.99.1 https://example.invalid/go.tar.gz $sum" >> "$common/sources.conf"
done
# The caller's own Go is another version.
go go1.99.2 "$tmp/bin/go" caller
export PATH="$tmp/bin:$PATH" GOFLAGS=-tags=mine CGO_ENABLED=1 GOOS=plan9
export GOMODCACHE="$tmp/caller-modules" GOCACHE="$tmp/caller-cache" GOENV="$tmp/caller-env" GOWORK="$tmp/go.work"
unset GO VARANNY_MAC_PATCH
# The bash the script is run by: also the old one of macOS, below.
shell=bash
run() { : > "$tmp/calls"; "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
calls() { tr '\n' '|' < "$tmp/calls"; }
unstamped() { [ ! -e "$out/.stamp" ]; }
unstamp() { rm -f "${out:?}/.stamp"; }

run; [ "$rc" -eq 2 ] || fail "no argument: exit $rc"
run linux-arm64; [ "$rc" -eq 2 ] || fail "no OUT: exit $rc"
run linux-arm64 ''; [ "$rc" -eq 2 ] || fail "an empty OUT: exit $rc"
run linux-arm64 "$out" more; [ "$rc" -eq 2 ] || fail "three arguments: exit $rc"
run linux-riscv "$out"; [ "$rc" -eq 2 ] || fail "an unknown target: exit $rc"
[ ! -e "$out" ] && [ ! -s "$tmp/calls" ] || fail "a refused call did something: $(calls)"
ok "wrong use or an unknown target is refused (exit 2), and nothing is made"

(cd "$tmp" && : > calls && bash "$script" linux-arm64 programs >stdout 2>err); rc=$?
[ "$rc" -eq 0 ] || fail "the build: exit $rc: $(cat "$tmp/err")"
want="bin/benchprobe
bin/varanny
bin/xara
hamlib/COPYING
hamlib/COPYING.LIB
hamlib/hamlib-$commit.tar
hamlib/models.txt
hamlib/rigctl
hamlib/rigctld"
[ "$(cd "$out" && find bin hamlib -type f ! -name .stamp | LC_ALL=C sort)" = "$want" ] || fail "OUT has: $(find "$out" -type f)"
for f in bin/benchprobe bin/varanny bin/xara hamlib/rigctl hamlib/rigctld; do [ -x "$out/$f" ] || fail "$f is no program"; done
ok "the PROGRAMS folder has the eight files at their places, and Hamlib's source tar"

grep -q "^go archive $tree build .*-trimpath .*\./cmd/benchprobe\$" "$tmp/calls" || fail "benchprobe: $(calls)"
# go_has SETTING...: the last go had each of them.
go_has() { local v; for v; do grep -q -x -e "$v" "$tmp/go-env" || fail "go has not $v: $(cat "$tmp/go-env")"; done; }
go_has CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOTOOLCHAIN=local GOENV=off GOWORK=off 'GOFLAGS=\(.* \)*-mod=readonly\( .*\)*'
grep -E "tags=mine|$tmp/bin|caller-" "$tmp/go-env" > "$tmp/leak" && fail "go was given: $(cat "$tmp/leak")"
go go1.99.1 "$tmp/bin/go" caller; unstamp; run linux-arm64 "$out"
[ "$rc" -eq 0 ] && grep -q '^go caller' "$tmp/calls" || fail "the pinned Go that is there was not used: exit $rc: $(calls)"
cp "$tmp/bin/go" "$tmp/other-go"; go go1.99.2 "$tmp/bin/go" caller; unstamp
mv "$tmp/other-go" "$tmp/bin/other-go"; GO=other-go run linux-arm64 "$out"
[ "$rc" -eq 0 ] && grep -q '^go caller' "$tmp/calls" || fail "GO was not used: exit $rc: $(calls)"
ok "benchprobe is built without cgo by the pinned Go: the one that is there, else the archive"

# no_caches: go had two caches below the work folder, which is gone.
no_caches() {
  local work cache
  work=$(sed -n 's/^TMPDIR=//p' "$tmp/go-env")
  for cache in GOMODCACHE GOCACHE; do
    case "$(sed -n "s/^$cache=//p" "$tmp/go-env")" in "${work:?}"/?*) ;; *) fail "$cache is not below $work: $(cat "$tmp/go-env")" ;; esac
  done
  [ ! -e "$work" ] || fail "$1: $work is still there"
}
no_caches "after a build"
: > "$tmp/fails-go"; unstamp; run linux-arm64 "$out"; mv "$tmp/fails-go" "$tmp/gone"
[ "$rc" -eq 1 ] && no_caches "after a build that failed" || fail "a go that fails: exit $rc"
[ ! -s "$tmp/err" ] || ! grep -q '^rm:' "$tmp/err" || fail "the caches were not removed: $(cat "$tmp/err")"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] || fail "after that: exit $rc"
ok "go's modules and its cache are fresh, below the work folder, and gone afterwards"

# again WHAT: the last change makes it build, and once.
again() {
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && grep -q '^go ' "$tmp/calls" || fail "$1: exit $rc: $(calls) $(cat "$tmp/err")"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] && grep -q '^build-programs: .* is up to date$' "$tmp/stdout" || fail "$1, a second run: exit $rc: $(calls)"
}
run linux-arm64 "$out"
[ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] && grep -q '^build-programs: .* is up to date$' "$tmp/stdout" || fail "a second run: exit $rc: $(calls)"
for p in hamlib xara varanny; do
  echo two > "$tmp/source-$p"; run linux-arm64 "$out"
  [ "$rc" -eq 0 ] && [ "$(grep -v '^go ' "$tmp/calls")" = "$p linux-arm64" ] || fail "a changed $p: exit $rc: $(calls)"
done
echo '// more' >> "$tree/go.mod"; again "a changed go.mod"
echo more >> "$tree/go.sum"; again "a changed go.sum"
echo '// more' >> "$tree/cmd/benchprobe/main.go"; again "a changed file of cmd/"
mv "$tree/internal/x/x.go" "$tree/internal/x/y.go"; again "a renamed file of internal/"
mv "$out/bin/benchprobe" "$tmp/gone"; again "benchprobe gone"
sh "$tmp/program" linux-amd64 "$out/bin/benchprobe"; again "a benchprobe for another machine"
run linux-amd64 "$out"
[ "$rc" -eq 0 ] && [ "$(grep -c linux-amd64 "$tmp/calls")" -eq 3 ] && grep -q -x GOARCH=amd64 "$tmp/go-env" || fail "another target: exit $rc: $(calls)"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] || fail "back to linux-arm64: exit $rc"
ok "a second run does nothing; a changed source, go.mod or target builds again"

for p in hamlib xara varanny; do
  for code in 1 2 3 7; do
    echo $code > "$tmp/fails-$p"; echo "$code" > "$tmp/source-$p"; run linux-arm64 "$out"
    [ "$rc" -eq 1 ] && unstamped && grep -q "no $p today" "$tmp/err" || fail "a $p that fails ($code): exit $rc: $(cat "$tmp/err")"
  done
  mv "$tmp/fails-$p" "$tmp/gone"
done
: > "$tmp/fails-go"; run linux-arm64 "$out"
[ "$rc" -eq 1 ] && unstamped && [ ! -e "$out/bin/benchprobe" ] && grep -q 'no go today' "$tmp/err" || fail "a benchprobe that fails: exit $rc: $(cat "$tmp/err")"
mv "$tmp/fails-go" "$tmp/gone"
: > "$tmp/wrong-machine"; run linux-arm64 "$out"
[ "$rc" -eq 1 ] && unstamped && [ ! -e "$out/bin/benchprobe" ] || fail "a benchprobe for another machine: exit $rc"
mv "$tmp/wrong-machine" "$tmp/gone"
# needs WHAT TYPE...: a benchprobe with these program headers is refused.
needs() {
  local what=$1; shift
  echo "$@" > "$tmp/headers"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && unstamped && [ ! -e "$out/bin/benchprobe" ] && grep -q '^build-programs: .*benchprobe' "$tmp/err" ||
    fail "a benchprobe with $what: exit $rc: $(cat "$tmp/err")"
}
needs "a library" 1 2
needs "an interpreter" 1 3
needs "nothing to load" 4
mv "$tmp/headers" "$tmp/gone"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] || fail "after a wrong benchprobe: exit $rc: $(cat "$tmp/err")"
ok "one build that fails: exit 1 and no stamp"

for f in "hamlib hamlib-$commit.tar" "hamlib models.txt" "hamlib rigctld" "xara xara"; do
  echo "${f#* }" > "$tmp/forgets"; echo "$f" > "$tmp/source-${f%% *}"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && unstamped && grep -q '^build-programs: ' "$tmp/err" || fail "a build without ${f#* }: exit $rc: $(cat "$tmp/err")"
done
mv "$tmp/forgets" "$tmp/gone"; echo whole > "$tmp/source-hamlib"; echo whole > "$tmp/source-xara"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] || fail "a whole build again: exit $rc: $(cat "$tmp/err")"
mv "$tree/internal" "$tmp/internal"; run linux-arm64 "$out"; mv "$tmp/internal" "$tree/internal"
[ "$rc" -eq 1 ] && unstamped || fail "a source folder that is not there: exit $rc"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$tree/internal/x/y.go"; run linux-arm64 "$out"; chmod 644 "$tree/internal/x/y.go"
  [ "$rc" -eq 1 ] && unstamped || fail "a source file that cannot be read: exit $rc"
else
  echo "skipped - root reads every file, also one that cannot be read"
fi
cp "$tree/go.mod" "$tmp/mod"; sed 's/^toolchain .*/toolchain go1.99.3/' "$tmp/mod" > "$tree/go.mod"
run linux-arm64 "$out"; cp "$tmp/mod" "$tree/go.mod"
[ "$rc" -eq 1 ] && unstamped || fail "an archive of another Go than go.mod's: exit $rc"
fake tar <<'EOT'
#!/bin/sh
echo "no tar today" >&2; exit 2
EOT
run linux-arm64 "$out"; mv "$tmp/bin/tar" "$tmp/gone"
[ "$rc" -eq 1 ] && unstamped || fail "a tar that ends with 2, which is no refusal: exit $rc"
echo riscv64 > "$tmp/machine"; run linux-arm64 "$out"; echo aarch64 > "$tmp/machine"
[ "$rc" -eq 1 ] && unstamped || fail "a machine there is no Go for: exit $rc"
ok "a file that is missing, a source that cannot be read or no pinned Go: exit 1 and no stamp"

# bash 3.2 ends a script for an unset name with $? 0 in its EXIT trap.
cp "$common/targets.sh" "$tmp/targets"
echo 'is_right() { echo "$never_set"; }' >> "$common/targets.sh"
for shell in bash /bin/bash; do
  mkdir -p "$tmp/empty"; mv "$out" "$tmp/empty/$(basename "$shell")-$RANDOM"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && unstamped && [ ! -e "$out/bin/benchprobe" ] && grep -q 'never_set: unbound' "$tmp/err" ||
    fail "an unset name, by $shell: exit $rc: $(cat "$tmp/err")"
done
cp "$tmp/targets" "$common/targets.sh"
for shell in bash /bin/bash; do
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ -s "$out/.stamp" ] || fail "a build by $shell: exit $rc: $(cat "$tmp/err")"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] || fail "a second run by $shell: exit $rc"
  unstamp
done
shell=bash
ok "a script that ends for an unset name: exit 1 and no stamp, by the bash on PATH and by /bin/bash"

echo Darwin > "$tmp/system"; echo arm64 > "$tmp/machine"
run darwin-arm64 "$tmp/mac"
[ "$rc" -eq 3 ] && [ ! -s "$tmp/calls" ] && grep -q 'not yet' "$tmp/err" || fail "exit $rc: $(calls) $(cat "$tmp/err")"
[ -z "$(find "$tmp" -maxdepth 1 -name 'mac*' ! -name machine)" ] || fail "OUT, or something beside it, was made"
ok "darwin-arm64 without the patch: exit 3, OUT not made"

: > "$tmp/patch"; go go1.99.1 "$tmp/bin/go" caller
run darwin-arm64 "$tmp/mac"
[ "$rc" -eq 0 ] && grep -q '^go archive' "$tmp/calls" || fail "exit $rc: $(calls) $(cat "$tmp/err")"
go_has CGO_ENABLED=0 GOOS=darwin GOARCH=arm64
no_caches "after a Mac's build"
run darwin-arm64 "$tmp/mac"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] || fail "a second run: exit $rc: $(calls)"
printf '\t/usr/local/lib/libx.dylib (compatibility version 1.0.0)\n' >> "$tmp/libs"; mv "$tmp/mac/.stamp" "$tmp/gone"
run darwin-arm64 "$tmp/mac"; [ "$rc" -eq 1 ] && [ ! -e "$tmp/mac/.stamp" ] || fail "a benchprobe that needs /usr/local/lib: exit $rc"
[ ! -e "$tmp/caller-tools" ] || fail "asked of the caller's: $(sort -u "$tmp/caller-tools")"
ok "with the patch the Mac's programs are built and checked, by the archive's Go and Apple's tools, never the caller's"

echo 3 > "$tmp/fails-varanny"; echo mac > "$tmp/source-varanny"
VARANNY_MAC_PATCH="$tmp/patch" run darwin-arm64 "$tmp/mac"
[ "$rc" -eq 1 ] && ! grep -q 'build-programs: .*not yet' "$tmp/err" || fail "VARANNY_MAC_PATCH: exit $rc: $(cat "$tmp/err")"
mkdir -p "$tree/packaging/mac"; : > "$tree/packaging/mac/varanny-macos.patch"
run darwin-arm64 "$tmp/mac"
[ "$rc" -eq 1 ] && ! grep -q 'build-programs: .*not yet' "$tmp/err" || fail "the patch of the repository: exit $rc: $(cat "$tmp/err")"
ok "a Mac's Varanny that fails with 3 although its patch is there: exit 1, not \"not yet\""

echo "all build-programs tests passed"
