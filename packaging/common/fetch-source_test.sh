#!/usr/bin/env bash
# Tests for fetch-source.sh and for the sources.conf files. The script runs in
# a tree of its own, with made-up sources.conf files; curl is a fake that
# gives the files of a folder. No test uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$here/fetch-source.sh" ] || fail "packaging/common/fetch-source.sh is missing"

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
tree="$tmp/tree"; mkdir -p "$tree/packaging/common" "$tree/packaging/mac" "$tmp/bin" "$tmp/site"
cp "$here/fetch-source.sh" "$tree/packaging/common/"
script="$tree/packaging/common/fetch-source.sh"
common="$tree/packaging/common/sources.conf"
# curl: gives $tmp/site/<last part of the address> where -o says.
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
while [ \$# -gt 0 ]; do
  case "\$1" in -o) out=\$2; shift ;; https://*) url=\$1 ;; esac
  shift
done
[ -f "$tmp/site/\${url##*/}" ] || { echo "curl: 404" >&2; exit 22; }
cp "$tmp/site/\${url##*/}" "\$out"
EOT
chmod +x "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH"
unset PACKAGE_DOWNLOADS
run() { : > "$tmp/calls"; bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
# line <name> <file>: the line that pins this file of the site.
line() { echo "$1 1.2 https://example.invalid/dl/$2 $(sha256 < "$tmp/site/$2" | cut -d' ' -f1)"; }
echo "archive one" > "$tmp/site/one-1.2.tar.gz"; echo "archive two" > "$tmp/site/two-1.2.tar.xz"
{ echo "# a comment"; echo; line one one-1.2.tar.gz; } > "$common"
line two two-1.2.tar.xz > "$tree/packaging/mac/sources.conf"

dl="$tree/downloads/packages"
run one
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$dl/one-1.2.tar.gz" ] || fail "a good archive: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
cmp -s "$tmp/site/one-1.2.tar.gz" "$dl/one-1.2.tar.gz" && [ "$(ls -A "$dl")" = one-1.2.tar.gz ] || fail "downloads/packages holds: $(ls -A "$dl")"
run one
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$dl/one-1.2.tar.gz" ] && [ ! -s "$tmp/calls" ] || fail "the second time: exit $rc: $(cat "$tmp/calls")"
PACKAGE_DOWNLOADS="$tmp/other" run one
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$tmp/other/one-1.2.tar.gz" ] && [ -f "$tmp/other/one-1.2.tar.gz" ] || fail "PACKAGE_DOWNLOADS: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
ok "a good archive is downloaded once, under its own name, and its path printed; PACKAGE_DOWNLOADS names another folder"

echo altered >> "$dl/one-1.2.tar.gz"
run one
[ "$rc" -eq 1 ] && [ ! -s "$tmp/stdout" ] && [ ! -e "$dl/one-1.2.tar.gz" ] && [ ! -s "$tmp/calls" ] || fail "an altered file: exit $rc: $(cat "$tmp/stdout" "$tmp/err" "$tmp/calls")"
grep -q one-1.2.tar.gz "$tmp/err" || fail "an altered file is not named: $(cat "$tmp/err")"
ok "a file already there and altered is refused and removed (exit 1)"

cp "$tmp/site/one-1.2.tar.gz" "$tmp/keep"; echo "something else" > "$tmp/site/one-1.2.tar.gz"
run one
[ "$rc" -eq 1 ] && [ ! -s "$tmp/stdout" ] && [ -z "$(ls -A "$dl")" ] || fail "a wrong checksum: exit $rc, left: $(ls -A "$dl")"
rm "$tmp/site/one-1.2.tar.gz"; run one
[ "$rc" -eq 1 ] && [ ! -s "$tmp/stdout" ] && [ -z "$(ls -A "$dl")" ] || fail "no such file at the site: exit $rc, left: $(ls -A "$dl")"
mv "$tmp/keep" "$tmp/site/one-1.2.tar.gz"
ok "a download that fails or has a wrong checksum is removed (exit 1)"

run two mac
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$dl/two-1.2.tar.xz" ] || fail "two mac: exit $rc: $(cat "$tmp/err")"
run one mac
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$dl/one-1.2.tar.gz" ] || fail "one mac: exit $rc: $(cat "$tmp/err")"
run two
[ "$rc" -eq 2 ] && [ ! -s "$tmp/stdout" ] || fail "two without its kind: exit $rc"
ok "a kind's own sources.conf is read after the common one, and only for that kind"

cp "$common" "$tmp/good"
line two two-1.2.tar.xz >> "$common"; run two mac
[ "$rc" -eq 2 ] || fail "a name in both files: exit $rc"
cp "$tmp/good" "$common"; line one one-1.2.tar.gz >> "$common"; run one
[ "$rc" -eq 2 ] || fail "a name twice in one file: exit $rc"
ok "a name that is there twice is refused (exit 2)"

h=$(printf '0%.0s' $(seq 64)); u=https://example.invalid/x-1.tar.gz
for l in "x 1 $u" "x 1 $u $h more" "x 1 http://example.invalid/x-1.tar.gz $h" "x 1 $u ${h%?}" "x 1 $u ${h%?}G" "x  1 $u $h" \
  "x 1 https://example.invalid/ $h" "x 1 https://example.invalid/.. $h" "x 1 https://example.invalid/a\$(id) $h" "x -1 $u $h" "X 1 $u $h"; do
  echo "$l" > "$common"; run x
  [ "$rc" -eq 2 ] && [ ! -s "$tmp/stdout" ] && [ ! -s "$tmp/calls" ] || fail "'$l' was taken: exit $rc"
done
cp "$tmp/good" "$common"
for a in '' nothere 'o.e' '../one' '-o'; do run "$a"; [ "$rc" -eq 2 ] || fail "name '$a': exit $rc, not 2"; done
run; [ "$rc" -eq 2 ] || fail "no name: exit $rc"
run one mac more; [ "$rc" -eq 2 ] || fail "three arguments: exit $rc"
run one ../mac; [ "$rc" -eq 2 ] || fail "a kind that is a path: exit $rc"
run one nokind; [ "$rc" -eq 2 ] || fail "an unknown kind: exit $rc"
rm "$common"; run one; [ "$rc" -eq 2 ] || fail "no sources.conf: exit $rc"
ok "an unknown name, a malformed line or a wrong call is refused (exit 2), nothing downloaded"

# bash 3.2, macOS's own, ends a script that has a trap on EXIT and stops for an
# unset name with exit 0, if the trap does not see to it. BASH_ENV puts a
# function in the script in place of a program it runs; it reads such a name.
shells=(bash)
case "$(/bin/bash -c 'echo "$BASH_VERSION"' 2>/dev/null)" in
  3.2.*) shells+=(/bin/bash) ;;
  *) echo "skipped: bash 3.2, which is not /bin/bash on this system" ;;
esac
# stopped <program> <args...>: the script by $shell, stopped at that program.
stopped() {
  echo "$1() { echo \"\$never_set\"; }" > "$tmp/stop"; shift
  BASH_ENV="$tmp/stop" "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  grep -q 'never_set: unbound variable' "$tmp/err" || fail "setup: $shell did not stop for the unset name: exit $rc: $(cat "$tmp/err")"
}
cp "$tmp/good" "$common"
for shell in "${shells[@]}"; do
  rm -rf "$dl"; stopped chmod one
  [ "$rc" -eq 1 ] && [ ! -s "$tmp/stdout" ] && [ -z "$(ls -A "$dl")" ] || fail "an unset name, by $shell: exit $rc, not 1, or $(ls -A "$dl") left"
  for n in 1 2; do
    "$shell" "$script" one >"$tmp/stdout" 2>"$tmp/err"; rc=$?
    [ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$dl/one-1.2.tar.gz" ] || fail "a good archive, by $shell: exit $rc: $(cat "$tmp/err")"
  done
  "$shell" "$script" nothere >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "an unknown name, by $shell: exit $rc, not 2"
  rm "$dl/one-1.2.tar.gz"; mv "$tmp/site/one-1.2.tar.gz" "$tmp/keep"
  "$shell" "$script" one >"$tmp/stdout" 2>"$tmp/err"; rc=$?; mv "$tmp/keep" "$tmp/site/one-1.2.tar.gz"
  [ "$rc" -eq 1 ] || fail "a download that fails, by $shell: exit $rc, not 1"
done
ok "a script that stops for an unset name is exit 1, nothing printed or left, by ${shells[*]}; the other exit codes are as they are"

# The real files.
[ -f "$here/sources.conf" ] || fail "packaging/common/sources.conf is missing"
for f in "$repo"/packaging/*/sources.conf; do
  bad=$(grep -v -E '^(#.*)?$' "$f" |
    grep -v -E '^[a-z0-9][a-z0-9._-]* [A-Za-z0-9][A-Za-z0-9._+-]* https://[A-Za-z0-9.-]+/[A-Za-z0-9._/+-]*[A-Za-z0-9] [0-9a-f]{64}$')
  [ -z "$bad" ] || fail "${f#"$repo"/}: $bad"
  files=("$f"); [ "${f%/common/sources.conf}" != "$f" ] || files+=("$here/sources.conf")
  twice=$(grep -h -v -E '^(#.*)?$' "${files[@]}" | cut -d' ' -f1 | sort | uniq -d)
  [ -z "$twice" ] || fail "${f#"$repo"/}: more than once: $twice"
done
ok "every line of every packaging/*/sources.conf has a version, an https address and a SHA-256"
for n in go-linux-arm64 go-linux-amd64 go-darwin-arm64 rust-linux-arm64 rust-linux-amd64 rust-darwin-arm64 \
  cpython m4 pkgconf autoconf automake libtool; do
  [ "$(grep -c "^$n " "$here/sources.conf")" -eq 1 ] || fail "packaging/common/sources.conf has no one line for $n"
done
ok "packaging/common/sources.conf has the compilers, CPython and the tools of the Mac's Hamlib build"

echo "all fetch-source tests passed"
