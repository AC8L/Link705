#!/usr/bin/env bash
# Tests for deb-version.sh: each form of VERSION, everything else refused, and,
# where dpkg is there, its own word on the order.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/deb-version.sh"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "packaging/common/deb-version.sh is missing"

# is VERSION WANTED
is() {
  local got rc=0
  got=$(bash "$script" "$1") || rc=$?
  [ "$rc" -eq 0 ] && [ "$got" = "$2" ] || fail "$1: exit $rc and '$got', not '$2'"
}
is 1.5-beta4 '1.5~beta4'
is 1.5 1.5
is 1.5.1 1.5.1
is 2 2
is 1.2.3.4-beta99 '1.2.3.4~beta99'
ok "1.5-beta4 is 1.5~beta4; 1.5 and 1.5.1 stay as they are"

# refused ARG...
refused() {
  local got rc=0
  got=$(bash "$script" "$@" 2>/dev/null) || rc=$?
  [ "$rc" -eq 2 ] && [ -z "$got" ] || fail "'$*': exit $rc and '$got', not 2 and nothing"
}
refused
refused 1.5 1.6
for v in '' beta4 v1.5 1.5. .5 1..5 1.2.3.4.5 12345 1.5-beta 1.5-beta0 1.5-beta04 1.5-beta100 1.5-Beta4 \
  1.5-rc1 1.5-beta4-1 1.5~beta4 1.5+abc1234 ' 1.5' '1.5 ' $'1.5\n' $'1.5\n1.6'; do
  refused "$v"
done
ok "anything that is not VERSION's form is refused (exit 2)"

is "$(cat "$here/../../VERSION")" "$(sed 's/-/~/' "$here/../../VERSION")"
ok "the repository's VERSION has its form"

order="1.5~beta4 lt 1.5~beta5 lt 1.5~beta9 lt 1.5~beta10 lt 1.5 lt 1.5.1"
if command -v dpkg >/dev/null; then
  older=
  for v in 1.5-beta4 1.5-beta5 1.5-beta9 1.5-beta10 1.5 1.5.1; do
    newer=$(bash "$script" "$v") || fail "$v is refused"
    [ -z "$older" ] || dpkg --compare-versions "$older" lt "$newer" || fail "dpkg: $older is not older than $newer"
    older=$newer
  done
  ok "dpkg: $order"
else
  ok "dpkg: $order (skipped: there is no dpkg here)"
fi
echo "all deb-version tests passed"
