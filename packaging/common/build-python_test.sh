#!/usr/bin/env bash
# Tests for build-python.sh with pretend platform files, a pretend Python whose
# pip only leaves files, and pretend archives in PACKAGE_DOWNLOADS. The script
# runs in a tree of its own. No test builds a Python or uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT

for f in build-python.sh python-linux.sh python-darwin.sh; do [ -f "$here/$f" ] || fail "packaging/common/$f is missing"; done

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
common="$tmp/tree/packaging/common"; script="$common/build-python.sh"
mkdir -p "$common" "$tmp/dl"
cp "$here/build-python.sh" "$here/python-linux.sh" "$here/python-darwin.sh" "$here/fetch-source.sh" "$here/targets.sh" "$common/"
export PACKAGE_DOWNLOADS="$tmp/dl"
# archive NAME FILE: a pretend one, and its line.
archive() {
  echo "$1" > "$tmp/dl/$2"
  echo "$1 1.0 https://example.invalid/$2 $(sha256 < "$tmp/dl/$2" | cut -d' ' -f1)" >> "$common/sources.conf"
}
archive cpython Python-1.0.tar.xz
archive py-flask flask-1.0-py3-none-any.whl
archive py-markupsafe markupsafe-1.0.tar.gz
archive py-setuptools setuptools-1.0-py3-none-any.whl
printf '# the pages\nflask==1.0 --hash=sha256:x\nmarkupsafe==1.0 --hash=sha256:x\n' > "$common/requirements.txt"
echo 'setuptools==1.0 --hash=sha256:x' > "$common/requirements-build.txt"
# The bash the script is run by: also the old one of macOS, below.
shell=bash
run() { : > "$tmp/calls"; "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
out="$tmp/programs"

run; [ "$rc" -eq 2 ] || fail "no argument: exit $rc"
run linux-arm64 ''; [ "$rc" -eq 2 ] || fail "an empty OUT: exit $rc"
run linux-arm64 "$out" more; [ "$rc" -eq 2 ] || fail "three arguments: exit $rc"
run linux-riscv "$out"; [ "$rc" -eq 2 ] || fail "an unknown target: exit $rc"
[ ! -e "$out" ] || fail "a refused call made OUT"
ok "wrong use or an unknown target is refused (exit 2), and nothing is made"

asked=0
for t in linux-arm64 linux-amd64 darwin-arm64; do
  grep -q '^ *not_yet' "$here/python-${t%-*}.sh" || continue
  asked=$((asked + 1)); run "$t" "$tmp/none"
  [ "$rc" -eq 3 ] && grep -q "^build-python: $t: not yet\$" "$tmp/err" || fail "$t: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$tmp/none/pylib" ] && [ ! -e "$tmp/none/.pylib.stamp" ] || fail "$t: a pylib was made"
done
if [ "$asked" -eq 0 ]; then echo "skipped - every target has its Python"
else ok "build-python.sh says not yet, exit 3, for each target"; fi

# The pretend Python: logs its arguments, the program of -c as PROGRAM, and
# what its pip can see; its import fails if $tmp/no-import is there; its pip leaves what a real one would in --target.
cat > "$tmp/python3" <<EOT
#!/bin/sh
{ printf '%s' "\${RUN_BY:-default}"
  for a; do case "\$a" in *runpy*) printf '%s' "\$a" > "$tmp/program"; a=PROGRAM ;; *import*) check=\$a a=IMPORT ;; esac; printf ' %s' "\$a"; done
  echo; } >> "$tmp/calls"
if [ -n "\$check" ]; then
  printf '%s' "\$check" > "$tmp/check"
  [ ! -e "$tmp/no-import" ] || { echo "no import today" >&2; exit 1; }
  exit 0
fi
while [ \$# -gt 0 ]; do
  case "\$1" in --target) target=\$2 ;; --find-links) (cd "\$2" && ls -A) > "$tmp/seen" ;; -r) list=\$2 ;; esac
  shift
done
[ "\$(cat "$tmp/fails" 2>/dev/null)" != "\${list##*/}" ] || { echo "no pip today" >&2; mkdir -p "\$target/half"; exit 3; }
mkdir -p "\$target/bin"
sed -n 's/^\([a-z0-9]*\)==\([0-9.]*\) .*/\1 \2/p' "\$list" | while read -r n v; do
  mkdir -p "\$target/\$n" "\$target/\$n-\$v.dist-info"
  echo "# \$n" > "\$target/\$n/__init__.py"; echo "\$n" > "\$target/\$n-\$v.dist-info/METADATA"
  printf '../../bin/%s,sha256=x,1\n%s/__init__.py,sha256=y,2\n' "\$n" "\$n" > "\$target/\$n-\$v.dist-info/RECORD"
done
echo "#!$out/python/bin/python3" > "\$target/bin/flask"
case "\$target" in
  */pylib) printf 'a\000b' > "\$target/markupsafe/_speedups.cpython-313.so"
    printf '\211PNG\r\n\032\n\000' > "\$target/flask/console.png"
    [ ! -e "$tmp/leaves" ] || . "$tmp/leaves" ;;
esac
EOT
chmod +x "$tmp/python3"
# A platform file whose Python is that one.
platform() {
  cat > "$common/python-linux.sh" <<EOT
build_python_linux() {
  echo "build \$*" >> "$tmp/calls"
  mkdir -p "\$3/python/bin"
  cp "$tmp/python3" "\$3/python/bin/python3"
}
EOT
}
platform
left() { find "$out" -maxdepth 1 -name '.pylib-*'; }
whole() { [ -f "$out/pylib/flask/__init__.py" ] && [ -s "$out/.pylib.stamp" ] && [ -z "$(left)" ]; }
nothing() { [ ! -e "$out/pylib" ] && [ ! -e "$out/.pylib.stamp" ] && [ -z "$(left)" ]; }

run linux-arm64 "$out"
[ "$rc" -eq 0 ] && whole || fail "exit $rc: $(cat "$tmp/err")"
[ -z "$(find "$out/pylib" -name '*.so')" ] || fail "the compiled part of MarkupSafe is still there"
[ -f "$out/pylib/markupsafe/__init__.py" ] || fail "MarkupSafe is not there"
[ ! -e "$out/pylib/bin" ] || fail "pylib has programs that name the folder it was built in"
[ "$(cat "$out/pylib/flask-1.0.dist-info/RECORD")" = 'flask/__init__.py,sha256=y,2' ] || fail "RECORD: $(cat "$out/pylib/flask-1.0.dist-info/RECORD")"
cp "$tmp/calls" "$tmp/first-calls"; cp "$tmp/seen" "$tmp/first-seen"
# leaves WHAT COMMAND: a pip that leaves this too fails the build.
leaves() {
  echo "$2" > "$tmp/leaves"; echo "# $1" >> "$common/requirements.txt"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && nothing && grep -q '^build-python: ' "$tmp/err" || fail "pip left $1: exit $rc: $(cat "$tmp/err")"
}
leaves 'another .so' ': > "$target/flask/other.so"'
leaves 'a .dylib' ': > "$target/flask/x.dylib"'
leaves 'a .pyd' ': > "$target/flask/x.pyd"'
leaves 'a .pyc' 'mkdir "$target/flask/__pycache__"; : > "$target/flask/__pycache__/x.pyc"'
leaves 'an empty __pycache__' 'mkdir "$target/flask/__pycache__"'
leaves 'a program under another name' 'printf "\177ELF\002\001\000\000" > "$target/flask/data"'
leaves 'a program with the name of a picture' 'printf "\177ELF\002\001\000\000" > "$target/flask/x.png"'
leaves 'a link' 'ln -s /bin/sh "$target/flask/sh"'
leaves 'no MarkupSafe' 'find "$target" -name METADATA -path "*markupsafe*" -exec sh -c '\''mv "$1" "$1.x"'\'' - {} \;'
if [ "$(id -u)" -ne 0 ]; then
  leaves 'a file that cannot be read' ': > "$target/flask/secret"; chmod 000 "$target/flask/secret"'
else
  echo "skipped - root reads every file, also one that cannot be read"
fi
mv "$tmp/leaves" "$tmp/gone"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] && whole || fail "after those: exit $rc: $(cat "$tmp/err")"
ok "pylib holds no compiled file"

options="--no-index --find-links $out/.pylib-src --require-hashes --no-deps --no-compile --no-cache-dir --disable-pip-version-check"
want="build linux-arm64 $tmp/dl/Python-1.0.tar.xz $out
default -I -B -c PROGRAM $out/.pylib-build install $options --target $out/.pylib-build -r $common/requirements-build.txt
default -I -B -c PROGRAM $out/.pylib-build install $options --no-binary markupsafe --no-build-isolation --target $out/pylib -r $common/requirements.txt
default -I -B -S -c IMPORT $out/pylib"
[ "$(cat "$tmp/first-calls")" = "$want" ] || fail "ran: $(cat "$tmp/first-calls")"
[ "$(cat "$tmp/first-seen")" = "flask-1.0-py3-none-any.whl
markupsafe-1.0.tar.gz
setuptools-1.0-py3-none-any.whl" ] || fail "pip saw: $(cat "$tmp/first-seen")"
for f in requirements.txt requirements-build.txt; do
  echo $f > "$tmp/fails"; echo "# $f" >> "$common/$f"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && nothing && grep -q 'no pip today' "$tmp/err" || fail "pip fails for $f: exit $rc: $(cat "$tmp/err")"
done
mv "$tmp/fails" "$tmp/gone"
run linux-arm64 "$out"; [ "$rc" -eq 0 ] && whole || fail "after a failure: exit $rc: $(cat "$tmp/err")"
ok "pip gets --no-index and --find-links, sees only the py-* archives, and nothing of them is left behind"

: > "$tmp/no-import"; echo '# import' >> "$common/requirements.txt"; run linux-arm64 "$out"
[ "$rc" -eq 1 ] && nothing && grep -q 'no import today' "$tmp/err" || fail "exit $rc: $(cat "$tmp/err")"
mv "$tmp/no-import" "$tmp/gone"; run linux-arm64 "$out"
[ "$rc" -eq 0 ] && whole || fail "after that: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/check")" = 'import sys
sys.path.insert(0, sys.argv[1])
import flask, waitress' ] || fail "the check is: $(cat "$tmp/check")"
ok "a pylib that flask or waitress cannot be imported from: exit 1, no stamp and no pylib"
if command -v python3 >/dev/null; then
  mkdir -p "$tmp/lib/flask"; : > "$tmp/lib/flask/__init__.py"
  python3 -I -B -S -c "$(cat "$tmp/check")" "$tmp/lib" >"$tmp/said" 2>&1 && fail "the check passes without waitress"
  grep -q "waitress" "$tmp/said" || fail "the check says: $(cat "$tmp/said")"
  : > "$tmp/lib/waitress.py"
  python3 -I -B -S -c "$(cat "$tmp/check")" "$tmp/lib" >"$tmp/said" 2>&1 || fail "the check: $(cat "$tmp/said")"
  ok "a real Python fails that check without waitress, and passes it with both"
else
  echo "skipped - there is no python3 to run the import check with"
fi

# The program of -c, with a pip that says what it was given.
if command -v python3 >/dev/null; then
  mkdir "$tmp/fake"; echo 'import os, sys; print(sys.argv[1:], sorted(os.environ.items()))' > "$tmp/fake/pip.py"
  said=$(cd / && PYTHONPATH="$tmp/fake" PIP_INDEX_URL=https://example.invalid HTTPS_PROXY=x python3 -c "$(cat "$tmp/program")" /the/build install --x 2>&1)
  case "$said" in "['install', '--x'] "*"('PYTHONPATH', '/the/build')"*) ;; *) fail "pip was given: $said" ;; esac
  case "$said" in *PIP_INDEX_URL*|*HTTPS_PROXY*|*"$tmp"*) fail "pip was given the caller's: $said" ;; esac
  case "$said" in *"('CC', '/usr/bin/false')"*"('PIP_CONFIG_FILE', '/dev/null')"*) ;; *) fail "pip was given: $said" ;; esac
  ok "pip finds the build folder on PYTHONPATH, no compiler, and nothing of the caller's environment or settings"
else
  echo "skipped - there is no python3 to run pip's program with"
fi

run linux-arm64 "$out"
[ "$rc" -eq 0 ] && [ "$(grep -c PROGRAM "$tmp/calls")" -eq 0 ] && grep -q 'pylib is up to date' "$tmp/stdout" || fail "a second run: exit $rc: $(cat "$tmp/calls")"
echo '# more' >> "$common/sources.conf"; run linux-arm64 "$out"
[ "$rc" -eq 0 ] && [ "$(grep -c PROGRAM "$tmp/calls")" -eq 0 ] || fail "a line of another source made pylib again"
for what in script requirements-build.txt py-line gone; do
  case $what in
    script) echo '# more' >> "$script" ;;
    py-line) archive py-more more-1.0-py3-none-any.whl ;;
    gone) mv "$out/pylib/flask-1.0.dist-info/METADATA" "$tmp/gone" ;;
    *) echo '# more' >> "$common/$what" ;;
  esac
  run linux-arm64 "$out"
  [ "$rc" -eq 0 ] && [ "$(grep -c PROGRAM "$tmp/calls")" -eq 2 ] && whole || fail "$what changed: exit $rc: $(cat "$tmp/err")"
done
ok "a second run leaves pylib as it is; a changed script, requirement or py- line makes it again"

run_new_python() { echo "the caller's" >> "$tmp/calls"; }; export -f run_new_python
echo '# default' >> "$common/requirements.txt"; run linux-arm64 "$out"
[ "$rc" -eq 0 ] && [ "$(grep -c '^default -I' "$tmp/calls")" -eq 3 ] || fail "the default: exit $rc: $(cat "$tmp/calls")"
unset -f run_new_python
cat >> "$common/python-linux.sh" <<EOT
run_new_python() {
  echo "ours \$1 \$2" >> "$tmp/calls"
  local out=\$2; shift 2
  RUN_BY=ours "\$out/python/bin/python3" "\$@"
}
EOT
echo '# ours' >> "$common/requirements.txt"; run linux-arm64 "$out"
[ "$rc" -eq 0 ] && whole && [ "$(grep -c "^ours linux-arm64 $out\$" "$tmp/calls")" -eq 3 ] && ! grep -q '^default' "$tmp/calls" || fail "the platform's: exit $rc: $(cat "$tmp/calls") $(cat "$tmp/err")"
ok "run_new_python of the platform's file is used when there is one, else the Python just built"

# bash 3.2 ends a script for an unset name with $? 0 in its EXIT trap.
platform; echo 'run_new_python() { echo "$never_set"; }' >> "$common/python-linux.sh"
for shell in bash /bin/bash; do
  echo '# unset' >> "$common/requirements.txt"; run linux-arm64 "$out"
  [ "$rc" -eq 1 ] && nothing || fail "an unset name, by $shell: exit $rc: $(cat "$tmp/err")"
done
platform
for shell in bash /bin/bash; do
  echo '# whole' >> "$common/requirements.txt"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && whole || fail "a build by $shell: exit $rc: $(cat "$tmp/err")"
  run linux-arm64 "$out"; [ "$rc" -eq 0 ] && whole && grep -q 'is up to date' "$tmp/stdout" || fail "a second run by $shell: exit $rc"
done
printf 'build_python_linux() { not_yet "$1"; }\n' > "$common/python-linux.sh"
for shell in bash /bin/bash; do
  run linux-arm64 "$tmp/later"; [ "$rc" -eq 3 ] && [ ! -e "$tmp/later/pylib" ] || fail "not yet, by $shell: exit $rc"
done
shell=bash
ok "a script that ends for an unset name: exit 1, no stamp and no pylib, by the bash on PATH and by /bin/bash"

# broken WHAT BODY: a platform's function that does not finish.
broken() {
  printf 'build_python_linux() {\n%s\n}\n' "$2" > "$common/python-linux.sh"; run linux-arm64 "$tmp/broken"
  [ "$rc" -eq 1 ] && [ ! -e "$tmp/broken/pylib" ] && grep -q '^build-python: ' "$tmp/err" || fail "$1: exit $rc: $(cat "$tmp/err")"
}
broken "a command that fails in the middle" "  false
  mkdir -p \"\$3/python/bin\"; cp \"$tmp/python3\" \"\$3/python/bin/python3\""
broken "a tool's own exit 3 is not \"not yet\"" '  sh -c "exit 3"'
broken "a build that ends with 2, which is no refusal" '  exit 2'
broken "no Python made" '  :'
echo ': nothing' > "$common/python-linux.sh"; run linux-arm64 "$tmp/broken"
[ "$rc" -eq 1 ] || fail "a platform file without its function: exit $rc"
platform; grep -v '^py-' "$common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$common/sources.conf"
run linux-arm64 "$tmp/broken"; [ "$rc" -eq 1 ] && [ ! -e "$tmp/broken/pylib" ] || fail "no py- line at all: exit $rc"
ok "a Python that did not build, or no archives: exit 1 and no pylib"

echo "all build-python tests passed"
