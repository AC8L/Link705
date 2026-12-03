#!/usr/bin/env bash
# Tests for image/build-image.sh's argument checks, which exit before any work
# is done: --build-label is refused when empty, too long, made of other
# characters than A-Z a-z 0-9 . _ - (a newline included), or when
# <VERSION>+<LABEL> is one the card's pages would not show (exit 2); a good
# label gets past the checks.
#
# The build itself must never start, on any system or as any user (the Linux
# container run of the tests is root). So the script is run from a copy, in a
# scratch tree with its own VERSION, in which a line "exit 77" is put right
# before the script's first check of the system (the Linux and root checks).
# Every case ends at that line or earlier: exit 2 is a refusal, 77 is "past
# the argument checks". The test fails if the line cannot be put in.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
real="$here/../image/build-image.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/tree/image"
cp "$here/../image/base-image.conf" "$tmp/tree/image/"
script="$tmp/tree/image/build-image.sh"
marker='[ "$(uname -s)" = Linux ] ||'
[ "$(grep -c -F -e "$marker" "$real")" -eq 1 ] || fail "the script's first system check is not found once; the stop line cannot be put in"
awk -v m="$marker" 'index($0, m)==1 { print "exit 77" } { print }' "$real" > "$script"
grep -q '^exit 77$' "$script" || fail "the stop line was not put in"
# The stop line comes after every argument check and after the version read.
[ "$(grep -n '^exit 77$' "$script" | cut -d: -f1)" -lt "$(grep -n 'die "runs on Linux only"' "$script" | cut -d: -f1)" ] || fail "the stop line is not before the Linux check"

run() { printf '%s\n' "${VER:-1.0-Beta1}" > "$tmp/tree/VERSION"; bash "$script" --out "$tmp/out" --work "$tmp/work" "$@" >"$tmp/out.txt" 2>"$tmp/err"; }

for bad in "" "12345678901234567" "a b" "a/b" "a(b)" "a;b" 'a$b' "ü" $'ok\nanything' $'ok\n' $'\nok'; do
  run --build-label "$bad"; rc=$?
  [ "$rc" -eq 2 ] || fail "--build-label '$bad': exit $rc, not 2"
  grep -q '^usage:' "$tmp/err" || fail "--build-label '$bad': no usage on stderr"
done
ok "--build-label refused (exit 2, usage) when empty, 17 characters, with a space, slash, parenthesis, semicolon, dollar, non-ASCII letter, or a newline"

run --build-label; rc=$?
[ "$rc" -eq 2 ] || fail "--build-label without a value: exit $rc, not 2"
ok "--build-label without a value is refused"

for good in 08d1f12 a 0123456789a A.b_c-1; do
  run --build-label "$good"; rc=$?
  [ "$rc" -eq 77 ] || fail "--build-label '$good': exit $rc, not 77 (past the argument checks): $(cat "$tmp/err")"
done
ok "good labels (7 hex digits, one character, 11 characters, with . _ -) get past the argument checks"

# A label that is fine alone but makes <VERSION>+<LABEL> longer than the pages show.
VER=1.0-Beta1 run --build-label 0123456789abcdef; rc=$?
[ "$rc" -eq 2 ] || fail "a 16-character label on 1.0-Beta1 (26 characters): exit $rc, not 2"
grep -q -E '1\.0-Beta1\+0123456789abcdef' "$tmp/err" || fail "the refusal does not show the version: $(cat "$tmp/err")"
VER=1.0-Beta1 run --build-label 0123456789a; [ $? -eq 77 ] || fail "1.0-Beta1+0123456789a (21 characters) refused"
VER=1.0 run --build-label 0123456789abcdef; [ $? -eq 77 ] || fail "1.0+0123456789abcdef (20 characters) refused"
VER=1234567890123456 run --build-label 1234567; [ $? -eq 77 ] || fail "a 24-character version+label (the most) was refused"
VER=1234567890123456 run --build-label 12345678; [ $? -eq 2 ] || fail "a 25-character version+label was accepted"
ok "a label fine alone but too long with the version is refused (exit 2, naming the version); shorter ones pass"

VER=1.0/beta run --build-label abc; [ $? -eq 2 ] || fail "a VERSION with a space was accepted with a label"
ok "a VERSION the pages would not show is refused with a label"

run; rc=$?
[ "$rc" -eq 77 ] || fail "no label: exit $rc, not 77"
VER=1.0/beta run; rc=$?
[ "$rc" -eq 77 ] || fail "no label, odd VERSION: exit $rc, not 77 (without a label nothing changes)"
ok "without --build-label nothing changes"

grep -q -e '--build-label' "$real" || fail "the script does not mention --build-label"
sed -n '1,/^set -euo/p' "$real" | grep -q -e '--build-label' || fail "the header comment does not describe --build-label"
ok "the header comment describes --build-label"

# The script's rule for the card's version is the pages' rule (CARD_VERSION_RE).
app="$here/../web/link705web/app.py"
page=$(sed -n 's/^CARD_VERSION_RE = re.compile(r"\(.*\)")$/\1/p' "$app")
[ -n "$page" ] || fail "CARD_VERSION_RE not found in app.py"
mine=$(sed -n "s/^page_version_re='^\(.*\)\$'\$/\1/p" "$real")
[ "$page" = "$mine" ] || fail "page_version_re in build-image.sh ($mine) is not CARD_VERSION_RE in app.py ($page)"
ok "build-image.sh's rule for the card's version is app.py's CARD_VERSION_RE"
