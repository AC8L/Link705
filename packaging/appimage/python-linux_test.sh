#!/usr/bin/env bash
# Tests for packaging/common/python-linux.sh with a pretend docker and a
# pretend archive. Its functions run in a tree of their own, in a frame like
# that of build-python.sh. No test builds a Python or uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"
trap 'rm -rf "${tmp:?}"' EXIT

tree="$tmp/tree"; common="$tree/packaging/common"; out="$tmp/a folder"
mkdir -p "$common" "$tree/packaging/appimage" "$tree/scripts" "$tree/deploy" "$tmp/bin" "$tmp/dl" "$out"
cp "$repo/packaging/common/python-linux.sh" "$repo/packaging/common/targets.sh" "$common/"
cp "$here/elf-check.sh" "$tree/packaging/appimage/"
cp "$repo/scripts/pinned-image.sh" "$tree/scripts/"
cp "$repo/deploy/build-images.conf" "$tree/deploy/"
echo 'cpython 3.13.99 https://example.invalid/Python.tar.xz 0123' > "$common/sources.conf"
echo archive > "$tmp/dl/Python.tar.xz"
export PACKAGE_DOWNLOADS="$tmp/dl"

# The frame: frame.sh TARGET OUT builds, frame.sh TARGET OUT ARG... runs.
cat > "$tmp/frame.sh" <<EOT
set -euo pipefail
here="$tmp"
work=\$(mktemp -d)
trap 'rm -rf "\${work:?}"' EXIT
die() { echo "build-python: \$1" >&2; exit "\${2:-1}"; }
. "$common/targets.sh"
use_target "\$1"
. "$common/python-linux.sh"
if [ \$# -gt 2 ]; then run_new_python "\$@"; exit; fi
set +e
(set -e; build_python_linux "\$1" "$tmp/dl/Python.tar.xz" "\$2")
rc=\$?
exit "\$rc"
EOT

# makes MACHINE: the pretend container leaves such a Python.
arm='\267\000' amd='\076\000'
made="$tmp/made"
makes() {
  rm -rf "${made:?}"; mkdir -p "$made/bin" "$made/lib/python3.13"/{lib-dynload,encodings,site-packages/pip}
  { printf '\177ELF56789012345678'; printf "$1"; } > "$made/bin/python3.13"
  chmod 755 "$made/bin/python3.13"; ln -s python3.13 "$made/bin/python3"
  : > "$made/lib/python3.13/encodings/__init__.py"; : > "$made/lib/python3.13/lib-dynload/math.cpython-313-any.so"
  : > "$made/lib/python3.13/os.py"; : > "$made/lib/python3.13/site-packages/pip/__init__.py"
}
cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
for a; do printf '%s\n' "\$a"; done >> "$tmp/calls"
to=
for a; do case "\$a" in --volume=*:/out) to=\${a#--volume=}; to=\${to%:/out} ;; esac; done
[ -n "\$to" ] || exit 7
[ -e "$tmp/no-tar" ] || tar -C "$made" -cf "\$to/python.tar" .
[ -e "$tmp/no-versions" ] || printf 'zlib1g-dev 1:1.2.11\ngcc-11 11.4\n' > "\$to/versions"
[ ! -e "$tmp/fails" ] || { echo "no docker today" >&2; exit 5; }
EOT
# A removal of OUT/python that is cut short.
cat > "$tmp/bin/rm" <<EOT
#!/bin/sh
for a; do [ ! -e "$tmp/no-rm" ] || [ "\$a" != "$out/python" ] || exit 1; done
exec /bin/rm "\$@"
EOT
chmod +x "$tmp/bin/docker" "$tmp/bin/rm"
export PATH="$tmp/bin:$PATH"
shell=bash
run() { : > "$tmp/calls"; "$shell" "$tmp/frame.sh" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
builds() { grep -c '^run$' "$tmp/calls"; }
# has LINE...: each is one whole argument of docker, or one line of it.
has() { local l; for l in "$@"; do grep -q -x -F -e "$l" "$tmp/calls" || fail "docker was not given $l: $(cat "$tmp/calls")"; done; }
python="$out/python"
whole() { [ -f "$python/lib/python3.13/os.py" ] && [ -x "$python/bin/python3" ] && [ -s "$out/.python-linux.stamp" ] &&
  [ "$(sed -n 1p "$out/.python-linux.versions")" = 'zlib1g-dev 1:1.2.11' ]; }

ubuntu=$(bash "$repo/scripts/pinned-image.sh" UBUNTU) || fail "deploy/build-images.conf has no UBUNTU"
for t in "linux-amd64 linux/amd64 $amd ld-linux-x86-64.so.2" "linux-arm64 linux/arm64 $arm ld-linux-aarch64.so.1"; do
  read -r target platform machine loader <<<"$t"
  makes "$machine"; run "$target" "$out"
  [ "$rc" -eq 0 ] && whole || fail "$target: exit $rc: $(cat "$tmp/err")"
  [ "$(builds)" -eq 1 ] || fail "$target: $(builds) builds"
  has "--platform=$platform" "$ubuntu" "--volume=$tmp/dl/Python.tar.xz:/src/Python.tar.xz:ro" "--env=LOADER=$loader"
done
[ "$(ls -A "$out" | LC_ALL=C sort | tr '\n' ' ')" = ".python-linux.stamp .python-linux.versions python " ] || fail "OUT has: $(ls -A "$out")"
has 'dpkg-query -W -f "\${Package} \${Version}\n" zlib1g-dev "gcc-$(gcc -dumpversion)" > /out/versions'
ok "build_python_linux builds in the UBUNTU image for the target's platform, from the pinned archive, and keeps zlib's version"

for m in _ssl _hashlib _ctypes _sqlite3 _curses _curses_panel readline _bz2 _lzma _tkinter _dbm _gdbm _uuid nis; do
  grep -q -E "(^|[ (])py_cv_module_$m=n/a( |\$)" "$tmp/calls" || fail "$m is not left out by its name"
done
grep -q -F 'ZLIB_LIBS="-l:libz.a"' "$tmp/calls" || fail "zlib is not linked in"
grep -q -F '"*static*" "zlib zlibmodule.c" "binascii binascii.c" > Modules/Setup.local' "$tmp/calls" ||
  fail "the modules that use zlib are not part of the program"
ok "every module that is left out is named, and zlib is linked in"

for o in --prefix=/python --disable-test-modules --with-ensurepip=install --without-doc-strings --without-readline \
  --without-static-libpython; do
  grep -q -E -e "(^|[ ])$o( |\$)" "$tmp/calls" || fail "configure is not given $o"
done

# The container's own lines that look at the files, run here on a small folder
# with a pretend strip and elf-check.sh, which refuses the file $tmp/bad names.
look="$tmp/look"
sed -n '/^LC_ALL=C grep -rlaF /,/^echo "looked at /p' "$tmp/calls" |
  sed -e "s|/tmp/|$look/|g" -e "s|/python\([ /]\)|$look/python\1|g" -e "s|/src/elf-check.sh|$tmp/pretend-check|" > "$tmp/lines"
[ "$(wc -l < "$tmp/lines")" -ge 8 ] || fail "the container's look at the files is not found: $(cat "$tmp/lines")"
echo 'echo "$@" >> "$0.calls"; [ "${1##*/}" != "$(cat "${0%/*}/bad")" ]' > "$tmp/pretend-check"
printf '#!/bin/sh\n' > "$tmp/bin/strip"; chmod +x "$tmp/bin/strip"
elfs="bin/python3.13 lib/python3.13/lib-dynload/math.so lib/python3.13/lib-dynload/zz.so"
mkdir -p "$look/python/bin" "$look/python/lib/python3.13/lib-dynload"
for f in $elfs; do printf '\177ELF more\n' > "$look/python/$f"; done
echo 'about \177ELF' > "$look/python/lib/python3.13/text.py"
# looks NAME: the lines with the file NAME refused.
looks() {
  echo "$1" > "$tmp/bad"; rm -f "$tmp/pretend-check.calls" "$look/elf"
  VERSION=3.13 LOADER=ld.so bash -c "set -euo pipefail; $(cat "$tmp/lines")" > "$tmp/stdout" 2>"$tmp/err"; rc=$?
}
looks none; [ "$rc" -eq 0 ] || fail "good files are refused: exit $rc: $(cat "$tmp/err")"
for f in $elfs; do echo "$look/python/$f 2.35 libc.so.6 libm.so.6 ld.so"; done | LC_ALL=C sort > "$tmp/wanted"
LC_ALL=C sort "$tmp/pretend-check.calls" | diff "$tmp/wanted" - >&2 || fail "not every file is looked at so (< wanted, > is)"
for f in $elfs; do looks "${f##*/}"; [ "$rc" -ne 0 ] || fail "$f is refused by elf-check.sh, and the build goes on"; done
ok "no test modules and no static library are asked for, and every program and module is looked at"

has 'assert sys.prefix == sys.exec_prefix == here, sys.prefix' \
  'assert all(p.startswith(here + os.sep) for p in sys.path), sys.path' 'for name in os.environ:' \
  '    if name.startswith(\"py_cv_module_\"):' '        assert importlib.util.find_spec(name) is None, name'
ok "the moved Python is asked for its folder, and for every module that is left out"

run linux-arm64 "$out" -I -c 'print(1)' "two words"
[ "$rc" -eq 7 ] || fail "the exit code of the run is $rc, not its own"
has --network=none "--user=$(id -u):$(id -g)" --platform=linux/arm64 "$ubuntu" "--volume=$out:$out" \
  "--volume=$tree:$tree:ro" "--volume=$tmp/dl:$tmp/dl:ro"
[ "$(tail -n 5 "$tmp/calls")" = "$python/bin/python3
-I
-c
print(1)
two words" ] || fail "it runs: $(tail -n 5 "$tmp/calls")"
! grep -q -e '^--env' "$tmp/calls" || fail "the run carries an environment"
ok "run_new_python has no network and the caller's user number"

# again WHAT: the last change makes it build, and once.
again() {
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 1 ] && whole || fail "$1: exit $rc: $(cat "$tmp/err")"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 0 ] && whole || fail "$1, a second run: exit $rc"
}
# nothing WHAT: the build fails and leaves no Python, but the rest of OUT.
echo mine > "$out/kept"
nothing() {
  rm -f "$out/.python-linux.stamp"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && grep -q '^build-python: ' "$tmp/err" || fail "$1: exit $rc: $(cat "$tmp/err")"
  [ "$(ls -A "$out")" = kept ] || fail "$1: OUT has $(ls -A "$out")"
}
: > "$tmp/fails"; nothing "a container that fails"; rm "$tmp/fails"
grep -q 'no docker today' "$tmp/err" || fail "what the container said is not shown"
: > "$tmp/no-tar"; nothing "a container that leaves nothing"; rm "$tmp/no-tar"
makes "$amd"; nothing "a Python for another machine"
makes "$arm"; rm "$made/bin/python3"; nothing "no python3"
makes "$arm"; rm -r "$made/lib/python3.13/site-packages/pip"; nothing "no pip"
makes "$arm"; : > "$made/bin/pip3"; nothing "a command that names the folder of the build"
makes "$arm"; : > "$made/lib/libpython3.13.a"; nothing "a static library"
makes "$arm"; : > "$tmp/no-versions"; nothing "no word of the zlib"; rm "${tmp:?}/no-versions"
makes "$arm"; rm -r "${made:?}/lib/python3.13/encodings"; nothing "no encodings"
makes "$arm"; rm -r "${made:?}/lib/python3.13/lib-dynload"; nothing "no modules"
makes "$arm"; again "after a failure"
# With an old stamp still there, which no failure may leave.
echo old > "$out/.python-linux.stamp"; : > "$tmp/fails"; run linux-arm64 "$out"; rm "${tmp:?}/fails"
[ "$rc" -eq 1 ] && [ "$(ls -A "$out")" = kept ] || fail "a failure with an old stamp there: exit $rc, OUT has $(ls -A "$out")"
again "after an old stamp"
echo old > "$out/.python-linux.stamp"; : > "$tmp/no-rm"; run linux-arm64 "$out"; rm "${tmp:?}/no-rm"
[ "$rc" -ne 0 ] && [ -d "$python" ] && [ ! -e "$out/.python-linux.stamp" ] || fail "a removal cut short leaves the stamp: exit $rc"
again "after a removal cut short"
echo '# more' >> "$common/python-linux.sh"; again "a changed script"
echo '# more' >> "$common/targets.sh"; again "a changed targets.sh"
echo '# more' >> "$tree/packaging/appimage/elf-check.sh"; again "a changed check"
echo 'cpython 3.13.99 https://example.invalid/Python.tar.xz 4567' > "$common/sources.conf"; again "another CPython"
rm "$python/bin/python3"; again "no python3"
rm -r "${python:?}/lib/python3.13/encodings"; again "no encodings"
rm -r "${python:?}/lib/python3.13/lib-dynload"; again "no modules"
rm "${out:?}/.python-linux.versions"; again "no versions"
echo 'py-more 1 https://example.invalid/x 0' >> "$common/sources.conf"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] && [ "$(builds)" -eq 0 ] || fail "a line of another source made it build"
for shell in bash /bin/bash; do rm "$out/.python-linux.stamp"; again "no stamp, by $shell"
  : > "$tmp/fails"; nothing "a failure, by $shell"; rm "$tmp/fails"; again "after it, by $shell"; done
ok "a second run does nothing; a failed build leaves no python"

echo "all python-linux tests passed"
