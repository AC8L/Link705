#!/usr/bin/env bash
# Tests for build-autotools.sh with pretend archives: each configure logs what
# it is given and writes a Makefile, which logs too and installs pretend
# tools. The script runs in a tree of its own, with its own sources.conf and
# the archives already in PACKAGE_DOWNLOADS; uname is a fake, so that this
# runs on Linux as well. No test uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "$tmp"' EXIT

[ -f "$here/build-autotools.sh" ] || fail "packaging/common/build-autotools.sh is missing"

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
tree="$tmp/tree"; common="$tree/packaging/common"; mkdir -p "$common" "$tmp/bin" "$tmp/dl"
cp "$here/build-autotools.sh" "$here/fetch-source.sh" "$here/targets.sh" "$common/"
# Apple's tools: xcrun names a pretend compiler and SDK. clang answers what
# $tmp/clang-says has; a build's record of commands is $tmp/trace.
mkdir -p "$tmp/xcode/MacOSX.sdk"
cat > "$tmp/bin/xcrun" <<EOT
#!/bin/sh
[ "\$1" = -f ] && echo "$tmp/xcode/\$2" || echo "$tmp/xcode/MacOSX.sdk"
EOT
printf '#!/bin/sh\ncat "%s"\n' "$tmp/clang-says" > "$tmp/xcode/clang"
chmod +x "$tmp/bin/xcrun" "$tmp/xcode/clang"
printf '%s\n' 'search starts here:' "$tmp/xcode/MacOSX.sdk/usr/local/include" 'Library search paths:' > "$tmp/clang-says"
echo '"clang" "-I/sdk/MacOSX.sdk/usr/local/include"' > "$tmp/trace"
script="$common/build-autotools.sh"
export PACKAGE_DOWNLOADS="$tmp/dl"
out="$tree/bin/packages/darwin-arm64-autotools"

# archive <name> <programs...>: its pretend archive and its line.
archive() {
  local name=$1 d="$tmp/src/$1-1.0"; shift
  mkdir -p "$d"
  cat > "$d/configure" <<EOC
#!/bin/sh
echo "configure $name \$*" >> "$tmp/calls"
env > "$tmp/env-$name"; cat "$tmp/trace" >> "\$CC_PRINT_OPTIONS_FILE"
for t in m4 pkgconf autoconf automake glibtoolize; do command -v \$t; done | grep "^$out/" > "$tmp/found-$name"
for a; do case "\$a" in --prefix=*) p=\${a#*=} ;; --program-prefix=*) g=\${a#*=} ;; esac; done
[ ! -e "$tmp/fails-$name" ] || { echo "no $name today" >&2; exit 1; }
{
  printf 'all:\n\t@echo "make $name" >> "$tmp/calls"\n'
  printf 'install:\n\t@echo "install $name" >> "$tmp/calls"\n\t@mkdir -p %s/bin\n' "\$p"
  for t in $*; do printf '\t@echo "#!/bin/sh" > %s\n\t@chmod 755 %s\n' "\$p/bin/\$g\$t" "\$p/bin/\$g\$t"; done
} > Makefile
EOC
  chmod +x "$d/configure"
  tar -czf "$tmp/dl/$name-1.0.tar.gz" -C "$tmp/src" "$name-1.0"
  echo "$name 1.0 https://example.invalid/$name-1.0.tar.gz $(sha256 < "$tmp/dl/$name-1.0.tar.gz" | cut -d' ' -f1)" >> "$common/sources.conf"
}
# Not in the order they are built in.
echo "# tools" > "$common/sources.conf"
archive libtool libtool libtoolize
archive automake automake aclocal
archive autoconf autoconf autoreconf
archive pkgconf pkgconf
archive m4 m4
cat > "$tmp/bin/uname" <<EOC
#!/bin/sh
case "\$1" in -m) cat "$tmp/machine" ;; *) cat "$tmp/system" ;; esac
EOC
printf '#!/bin/sh\necho 2\n' > "$tmp/bin/sysctl"
# A caller with tools of its own.
for t in m4 pkgconf autoconf automake glibtoolize cc; do printf '#!/bin/sh\necho "caller %s" >> "%s"\n' "$t" "$tmp/calls" > "$tmp/bin/$t"; done
chmod +x "$tmp/bin"/*
export PATH="$tmp/bin:$PATH" CFLAGS=-I/opt/homebrew/include PKG_CONFIG_PATH=/opt/homebrew/lib/pkgconfig
unset BUILD_JOBS
echo Darwin > "$tmp/system"; echo arm64 > "$tmp/machine"; : > "$tmp/calls"
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }

for what in 'Linux aarch64' 'Darwin x86_64'; do
  echo "${what% *}" > "$tmp/system"; echo "${what#* }" > "$tmp/machine"
  run; [ "$rc" -eq 2 ] && [ ! -e "$tree/bin" ] && [ ! -s "$tmp/calls" ] || fail "$what: exit $rc: $(cat "$tmp/err")"
done
echo Darwin > "$tmp/system"; echo arm64 > "$tmp/machine"
ok "refused on Linux"
run "$out" more; [ "$rc" -eq 2 ] || fail "two arguments: exit $rc"
BUILD_JOBS=two run; [ "$rc" -eq 2 ] || fail "BUILD_JOBS=two: exit $rc"
mkdir "$tmp/full"; echo mine > "$tmp/full/file"
run "$tmp/full"; [ "$rc" -eq 2 ] && [ -s "$tmp/full/file" ] || fail "a folder with something else in it: exit $rc"
ok "an extra argument, a bad BUILD_JOBS or a folder with something else in it is refused (exit 2)"

BUILD_JOBS=2 run
[ "$rc" -eq 0 ] || fail "the build: exit $rc: $(cat "$tmp/err")"
want=
for t in m4 pkgconf autoconf automake libtool; do
  g=; [ $t != libtool ] || g=' --program-prefix=g lt_cv_sys_dlsearch_path=/lib /usr/lib'
  want="${want}configure $t --prefix=$out$g|make $t|install $t|"
done
[ "$(calls)" = "$want" ] || fail "ran: $(calls)"
before=
for t in m4 pkgconf autoconf automake libtool; do
  [ "$(cat "$tmp/found-$t")" = "$before" ] || fail "$t found: $(cat "$tmp/found-$t")"
  [ -z "$before" ] && before="$out/bin/$t" || before="$before
$out/bin/$t"
done
ok "the tools are built in order, each with the ones before it first on PATH"

for t in m4 pkgconf autoconf automake libtool; do
  grep -q -x "PATH=$out/bin:$tmp/xcode:$tmp/xcode:/usr/bin:/bin:/usr/sbin:/sbin" "$tmp/env-$t" || fail "$t: $(grep ^PATH= "$tmp/env-$t")"
  grep -q -x "CC=$tmp/xcode/clang" "$tmp/env-$t" && grep -q -x "SDKROOT=$tmp/xcode/MacOSX.sdk" "$tmp/env-$t" || fail "$t has not Apple's compiler: $(cat "$tmp/env-$t")"
  grep -E "homebrew|^CFLAGS=|^PKG_CONFIG_PATH|$tmp/bin" "$tmp/env-$t" >"$tmp/leak" && fail "$t was given: $(cat "$tmp/leak")"
done
ok "nothing of the caller's PATH reaches a build"

[ -x "$out/bin/glibtoolize" ] && [ ! -e "$out/bin/libtoolize" ] || fail "no glibtoolize: $(ls "$out/bin")"
[ "$(readlink "$out/bin/pkg-config")" = pkgconf ] && [ -x "$out/bin/pkg-config" ] || fail "no pkg-config: $(ls -l "$out/bin")"
ok "glibtoolize and pkg-config are there under those names"

: > "$tmp/calls"; run
[ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] && grep -q 'up to date' "$tmp/stdout" || fail "a second run: exit $rc: $(calls)"
echo "cpython 3 https://example.invalid/p.tar.xz $(printf '0%.0s' $(seq 64))" >> "$common/sources.conf"; run
[ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] || fail "a line of another source built again: exit $rc: $(calls)"
rm "$out/bin/autoconf"; run
[ "$rc" -eq 0 ] && [ -x "$out/bin/autoconf" ] || fail "a missing tool: exit $rc"
sed 's/^automake 1.0/automake 1.1/' "$common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$common/sources.conf"
: > "$tmp/calls"; echo old > "$out/old"; run
[ "$rc" -eq 0 ] && grep -q '^configure m4' "$tmp/calls" && [ ! -e "$out/old" ] || fail "a changed pin: exit $rc: $(calls)"
echo '# changed' >> "$script"; : > "$tmp/fails-automake"; run
[ "$rc" -eq 1 ] && grep -q 'no automake today' "$tmp/err" && [ ! -e "$out/.stamp" ] || fail "a failed build: exit $rc: $(cat "$tmp/err")"
rm "$tmp/fails-automake"; cp "$tmp/trace" "$tmp/good-trace"; echo '"ld" "-L/usr/local/lib"' >> "$tmp/trace"; run
[ "$rc" -eq 1 ] && grep -q /usr/local/lib "$tmp/err" && [ ! -e "$out/.stamp" ] || fail "a build that looked in /usr/local: exit $rc: $(cat "$tmp/err")"
nothing_kept() { [ "$(ls -A "$out")" = .link705-autotools ]; }
nothing_kept || fail "a build that looked in /usr/local: left $(ls -A "$out")"
mv "$tmp/good-trace" "$tmp/trace"
# broken <tool> <words>: one in the compiler's folder, before the system's, that
# exits 2 when its arguments have those words and is the system's else.
broken() {
  printf '#!/bin/sh\ncase "$*" in *"%s"*) echo "%s is broken" >&2; exit 2 ;; esac\nexec "%s" "$@"\n' "$2" "$1" "$(command -v "$1")" > "$tmp/xcode/$1"
  chmod +x "$tmp/xcode/$1"
}
for t in 'sed cc-options' 'grep opt/homebrew'; do
  broken $t; run; rm "$tmp/xcode/${t%% *}"
  [ "$rc" -eq 1 ] && grep -q "build-autotools: .*${t%% *} " "$tmp/err" && nothing_kept || fail "a check whose ${t%% *} fails: exit $rc, not 1, or $(ls -A "$out") kept: $(cat "$tmp/err")"
done
run
[ "$rc" -eq 0 ] && [ -s "$out/.stamp" ] || fail "after a failed build: exit $rc: $(cat "$tmp/err")"
ok "a second run does nothing, a changed pin builds again, a failed build, or a check that cannot be made, leaves nothing"

# bash 3.2, macOS's own, ends a script that has a trap on EXIT and stops for an
# unset name with exit 0, if the trap does not see to it. BASH_ENV puts a
# function in the script in place of a program it runs; it reads such a name.
shells=(bash)
case "$(/bin/bash -c 'echo "$BASH_VERSION"' 2>/dev/null)" in
  3.2.*) shells+=(/bin/bash) ;;
  *) echo "skipped: bash 3.2, which is not /bin/bash on this system" ;;
esac
# mkdir stops it at the third tool: two are in OUT then.
cat > "$tmp/stop" <<'EOT'
mkdir() { case "$1" in */autoconf) echo "$never_set" ;; esac; command mkdir "$@"; }
EOT
for shell in "${shells[@]}"; do
  rm -f "$out/.stamp"; : > "$tmp/calls"
  BASH_ENV="$tmp/stop" "$shell" "$script" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  grep -q 'never_set: unbound variable' "$tmp/err" && grep -q 'install pkgconf' "$tmp/calls" || fail "setup: $shell did not stop for the unset name: exit $rc: $(cat "$tmp/err")"
  [ "$rc" -eq 1 ] && nothing_kept || fail "an unset name, by $shell: exit $rc, not 1, or $(ls -A "$out") kept"
  for what in ' built$' 'up to date$'; do
    "$shell" "$script" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
    [ "$rc" -eq 0 ] && [ -s "$out/.stamp" ] && grep -q "$what" "$tmp/stdout" || fail "a build by $shell: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
  done
  "$shell" "$script" "$tmp/full" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "a folder with something else in it, by $shell: exit $rc, not 2"
done
ok "a script that stops for an unset name is exit 1 with nothing kept, by ${shells[*]}; the other exit codes are as they are"

grep -v '^m4 ' "$common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$common/sources.conf"; : > "$tmp/calls"; run
[ "$rc" -eq 0 ] && ! grep -q m4 "$tmp/calls" && [ ! -e "$out/bin/m4" ] || fail "without the m4 line: exit $rc: $(calls)"
grep -v '^libtool ' "$common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$common/sources.conf"; run
[ "$rc" -eq 2 ] || fail "without the libtool line: exit $rc, not 2"
ok "m4 is built when sources.conf lists it; without one of the other lines the call is refused (exit 2)"

echo "all build-autotools tests passed"
