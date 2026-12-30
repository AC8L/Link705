#!/usr/bin/env bash
# Tests for pack.sh with small pretend trees and the real dpkg-deb. Where there
# is no dpkg-deb, as on a Mac, nothing is tested.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT
command -v dpkg-deb >/dev/null || { echo "ok - skipped: no dpkg-deb here"; exit 0; }
[ -f "$here/pack.sh" ] || fail "packaging/deb/pack.sh is missing"

# What pack.sh makes for itself is made here, and must be gone after each run.
mkdir "$tmp/work"
epoch=1700000001 when='2023-11-14 22:13:21'
pack() {
  rc=0
  TMPDIR="$tmp/work" bash "$here/pack.sh" "$@" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
  [ -z "$(ls -A "$tmp/work")" ] || fail "pack.sh $*: left $(ls -A "$tmp/work")"
}

# Names whose order is another one in most languages than in C, and a space.
files='DEBIAN/control DEBIAN/postinst usr/lib/link705/Zebra usr/lib/link705/apple usr/lib/link705/bin/run usr/lib/link705/b.c usr/lib/link705/b-a'
control='Package: link705
Version: 1.5~beta4
Architecture: arm64
Maintainer: Nobody <nobody@example.org>
Depends: bash (>= 5.1), libasound2t64 | libasound2
Description: a pretend package
 It holds nothing.'
# tree DIR FILE...: a tree with these files, made in this order.
tree() {
  local dir=$1 f; shift
  for f; do
    mkdir -p "$dir/$(dirname "$f")"
    case "$f" in
      DEBIAN/control) printf '%s\n' "$control" ;;
      DEBIAN/postinst) printf '#!/bin/sh\nexit 0\n' ;;
      *) echo "this is $f" ;;
    esac > "$dir/$f"
  done
  echo spaced > "$dir/usr/lib/link705/a name"
  find "$dir" -type d -exec chmod 755 {} +
  find "$dir" -type f -exec chmod 644 {} +
  chmod 755 "$dir/DEBIAN/postinst" "$dir/usr/lib/link705/bin/run"
}
backwards=
for f in $files; do backwards="$f $backwards"; done
one="$tmp/one" two="$tmp/two"
tree "$one" $files
tree "$two" $backwards
find "$one" -exec touch -d '2001-02-03 04:05:06' {} +
find "$two" -exec touch -d '2030-01-01 00:00:00' {} +
# Only root can give a file away.
if [ "$(id -u)" -eq 0 ]; then chown -R 1234:2345 "$two" || fail "the owner could not be changed"; fi

# state DIR: everything about its files but when they were last read.
state() { (cd "$1" && find . -printf '%p %m %U:%G %T@ %C@ %s\n' | LC_ALL=C sort && find . -type f -exec md5sum {} + | LC_ALL=C sort); }
state "$two" > "$tmp/before"

pack "$one" $epoch
[ "$rc" -eq 0 ] || fail "exit $rc: $(cat "$tmp/err")"
cp "$tmp/stdout" "$tmp/one.deb"
# A caller with other settings of everything that could be seen in the file: a
# language that sorts in another way, where the system has one.
language=$(locale -a 2>/dev/null | grep -iE '^[a-z]+_[a-z]+\.utf-?8$' | sed -n 1p)
(
  umask 077
  export TZ=Asia/Tokyo LC_ALL="${language:-C.UTF-8}" SOURCE_DATE_EPOCH=5 DPKG_DEB_COMPRESSOR_TYPE=gzip DPKG_DEB_COMPRESSOR_LEVEL=1 DPKG_DEB_THREADS_MAX=4
  pack "$two" $epoch
  [ "$rc" -eq 0 ] || fail "exit $rc: $(cat "$tmp/err")"
) || exit 1
cp "$tmp/stdout" "$tmp/two.deb"
a=$(sha256sum < "$tmp/one.deb") b=$(sha256sum < "$tmp/two.deb")
[ "$a" = "$b" ] || fail "two trees with the same files give two debs: $a $b"
pack "$one" $((epoch + 1))
[ "$rc" -eq 0 ] && ! cmp -s "$tmp/stdout" "$tmp/one.deb" || fail "another EPOCH gives the same deb"
ok "the same tree twice, made in another order and at another time: the same SHA-256"

deb="$tmp/one.deb"
# Both archives in it, with the seconds, which dpkg-deb -c does not show.
for part in fsys ctrl; do
  dpkg-deb "--$part-tarfile" "$deb" > "$tmp/$part.tar" || fail "the $part archive cannot be read"
  TZ=UTC tar --full-time -tvf "$tmp/$part.tar" > "$tmp/list" || fail "the $part archive cannot be listed"
  [ "$(wc -l < "$tmp/list")" -ge 4 ] || fail "the $part archive is too short: $(cat "$tmp/list")"
  bad=$(grep -vE "^[^ ]+ +root/root +[0-9]+ $when " "$tmp/list") && fail "not root/root at $when: $bad"
  tar --numeric-owner -tvf "$tmp/$part.tar" | grep -vE '^[^ ]+ +0/0 ' && fail "an owner is not 0/0"
done
TZ=UTC dpkg-deb -c "$deb" > "$tmp/list" || fail "dpkg-deb -c: exit $?"
bad=$(grep -vE "^[^ ]+ root/root +[0-9]+ ${when%:*} " "$tmp/list") && fail "dpkg-deb -c shows $bad"
[ "$(head -c 36 "$deb" | tail -c 12 | tr -d ' ')" = $epoch ] || fail "the file's own first entry has another time"
grep -q '^-rwxr-xr-x .* \./usr/lib/link705/bin/run$' "$tmp/list" && grep -q '^-rw-r--r-- .* \./usr/lib/link705/apple$' "$tmp/list" ||
  fail "the modes are not the tree's: $(cat "$tmp/list")"
ok "every entry is root/root and has the one time"

mkdir "$tmp/out" && dpkg-deb -R "$deb" "$tmp/out" || fail "the deb cannot be unpacked"
sums="$tmp/out/DEBIAN/md5sums"
[ "$(stat -c %a "$sums")" = 644 ] || fail "md5sums has mode $(stat -c %a "$sums")"
cut -c35- "$sums" > "$tmp/named"
(cd "$one" && find usr -type f | LC_ALL=C sort) | diff - "$tmp/named" >&2 || fail "md5sums does not name these (< wanted, > is)"
(cd "$tmp/out" && md5sum --quiet --strict -c DEBIAN/md5sums) >&2 || fail "md5sums does not agree with the files"
diff -r -x md5sums "$one" "$tmp/out" >&2 || fail "the deb does not hold the tree"
ok "md5sums names every file but DEBIAN, sorted, and agrees"

state "$two" | diff "$tmp/before" - >&2 || fail "TREE was changed"
ok "TREE is not changed"

field() { [ "$(dpkg-deb -f "$deb" "$1")" = "$2" ] || fail "$1 is '$(dpkg-deb -f "$deb" "$1")'"; }
field Package link705
field Version '1.5~beta4'
field Architecture arm64
field Depends 'bash (>= 5.1), libasound2t64 | libasound2'
ok "control reads back"

# ends CODE WHY ARG...: that exit code, a message, and no byte of a deb.
ends() {
  local code=$1 why=$2; shift 2
  pack "$@"
  [ "$rc" -eq "$code" ] && [ -s "$tmp/err" ] && [ ! -s "$tmp/stdout" ] || fail "$why: exit $rc, not $code: $(cat "$tmp/err")"
}
for e in '' yesterday -1 1.5 '1 2' 0x10 $'1\n2'; do ends 2 "EPOCH '$e'" "$one" "$e"; done
mkdir -p "$tmp/empty/DEBIAN"
ends 2 "no control" "$tmp/empty" $epoch
ends 2 "no TREE" "$tmp/none" $epoch
ends 2 "an empty TREE" '' $epoch
ends 2 "no arguments"
ends 2 "one argument" "$one"
ends 2 "three arguments" "$one" $epoch more
ok "a bad EPOCH and a folder without control are refused (2)"

echo 'Package: Not A Name' > "$two/DEBIAN/control"
ends 1 "a control file dpkg-deb does not take" "$two" $epoch
ok "a tree dpkg-deb does not take is a failure (1), and gives no deb"
echo "all pack tests passed"
