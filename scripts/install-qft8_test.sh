#!/usr/bin/env bash
# Tests for install-qft8.sh. They build small fake archives in a temp dir and
# install under QFT8_ROOT there, so nothing outside that dir is touched.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/install-qft8.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# make_tarball <name> <path-of-executable-inside, or "none"> [second-path]
make_tarball() {
  local name="$1"; shift
  local src="$tmp/src-$name"
  mkdir -p "$src/qFT8"
  echo "licence" > "$src/qFT8/LICENSE.txt"
  for p in "$@"; do
    [[ "$p" == none ]] && continue
    mkdir -p "$src/$(dirname "$p")"
    printf '#!/bin/sh\necho fake-qft8 %s\n' "$name" > "$src/$p"
    chmod 0755 "$src/$p"
  done
  (cd "$src" && tar -czf "$tmp/$name.tar.gz" -- *)
}

sum_line() { (cd "$tmp" && sha256sum "$1.tar.gz"); }

make_tarball good-v1 qFT8/qFT8
make_tarball good-v2 qFT8/qFT8
make_tarball good-v3 qFT8/qFT8
make_tarball noexe none
make_tarball twoexe qFT8/qFT8 other/qFT8
{ sum_line good-v1; sum_line good-v2; sum_line good-v3; sum_line noexe; sum_line twoexe; } > "$tmp/good.sha256"
# Same file with the first digit of every hash changed.
awk '{ c = substr($0, 1, 1); print (c == "0" ? "1" : "0") substr($0, 2) }' "$tmp/good.sha256" > "$tmp/bad.sha256"
grep -v 'good-v2' "$tmp/good.sha256" > "$tmp/missing.sha256"

root="$tmp/root"
# A sync that writes down what is on the card at that moment: whether an
# unpacked program waits in a .new directory, and which program current runs.
# It fails while $tmp/sync-fails is there.
mkdir "$tmp/bin"
cat > "$tmp/bin/sync" <<EOT
#!/bin/sh
new=no
[ -n "\$(find "$root" -path '*.new/*' -name qFT8 -type f -perm -u+x 2>/dev/null)" ] && new=yes
cur=none
[ -x "$root/current/qFT8" ] && cur=\$("$root/current/qFT8")
echo "new=\$new current=\$cur" >> "$tmp/sync.log"
[ ! -e "$tmp/sync-fails" ]
EOT
chmod 0755 "$tmp/bin/sync"
run() { PATH="$tmp/bin:$PATH" QFT8_ROOT="$root" bash "$script" "$@" >/dev/null 2>"$tmp/stderr"; }

# 1. a wrong checksum is refused before anything is created
run "$tmp/good-v1.tar.gz" "$tmp/bad.sha256" && fail "bad checksum accepted"
[[ ! -e "$root" ]] || fail "bad checksum created $root"
grep -qi 'checksum' "$tmp/stderr" || fail "bad checksum: no message on stderr"
ok "wrong checksum refused, nothing created"

# 2. an archive with no line in the checksum file is refused
run "$tmp/good-v2.tar.gz" "$tmp/missing.sha256" && fail "archive without a checksum line accepted"
[[ ! -e "$root" ]] || fail "missing checksum line created $root"
ok "archive with no checksum line refused"

# 3. a good archive installs and current points at the executable's directory
run "$tmp/good-v1.tar.gz" "$tmp/good.sha256" || fail "good install failed: $(cat "$tmp/stderr")"
[[ -x "$root/current/qFT8" ]] || fail "current/qFT8 is not executable"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "current/qFT8 is not the v1 program"
[[ -d "$root/good-v1" ]] || fail "install directory is not named after the archive"
ok "good archive installed, current points at it"

# 4. running it again changes nothing and still works
run "$tmp/good-v1.tar.gz" "$tmp/good.sha256" || fail "second run failed: $(cat "$tmp/stderr")"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "second run broke current"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "second run left a .new directory"
ok "safe to run twice"

# 5. a later bad download leaves the working install alone
run "$tmp/good-v2.tar.gz" "$tmp/bad.sha256" && fail "bad checksum accepted over an install"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "bad download changed current"
[[ ! -e "$root/good-v2" ]] || fail "bad download created an install directory"
ok "bad download leaves the working install untouched"

# 6. an archive with no qFT8 executable is refused and cleaned up
run "$tmp/noexe.tar.gz" "$tmp/good.sha256" && fail "archive without qFT8 accepted"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "archive without qFT8 changed current"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "archive without qFT8 left a .new directory"
[[ ! -e "$root/noexe" ]] || fail "archive without qFT8 left an install directory"
ok "archive with no qFT8 executable refused"

# 7. an archive with two qFT8 executables is refused
run "$tmp/twoexe.tar.gz" "$tmp/good.sha256" && fail "archive with two qFT8 executables accepted"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v1" ]] || fail "ambiguous archive changed current"
ok "archive with two qFT8 executables refused"

# 8. a newer good archive replaces current
run "$tmp/good-v2.tar.gz" "$tmp/good.sha256" || fail "upgrade failed: $(cat "$tmp/stderr")"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v2" ]] || fail "upgrade did not repoint current"
ok "newer archive replaces current"

# 9. the new version is written to the card before current is switched to
# it, and the switch is written too: a power cut never leaves current on a
# program whose bytes were still in memory
: > "$tmp/sync.log"
run "$tmp/good-v3.tar.gz" "$tmp/good.sha256" || fail "sync: install failed: $(cat "$tmp/stderr")"
[[ "$(head -n 1 "$tmp/sync.log")" == "new=yes current=fake-qft8 good-v2" ]] \
  || fail "sync: no sync with the new program unpacked and current still on the old one: $(cat "$tmp/sync.log")"
[[ "$(tail -n 1 "$tmp/sync.log")" == "new=no current=fake-qft8 good-v3" ]] \
  || fail "sync: no sync after current was switched: $(cat "$tmp/sync.log")"
ok "new version synced before current is switched, and the switch synced after"

# 10. a sync that fails stops the install before anything in use is touched
touch "$tmp/sync-fails"
run "$tmp/good-v1.tar.gz" "$tmp/good.sha256" && fail "sync fails: install went on"
rm -f "$tmp/sync-fails"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v3" ]] || fail "sync fails: current was changed"
[[ -x "$root/good-v1/qFT8/qFT8" ]] || fail "sync fails: the copy of that version already on the card was removed"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "sync fails: left a .new directory"
ok "a failed sync stops the install: current and the versions on the card stay as they were"

# 11. current is switched through a new link and a rename, never replaced
# in place: an ln asked to replace current itself here does what a power cut
# in the middle of "ln -sfn" leaves (current gone), and must never be asked
cat > "$tmp/bin/ln" <<EOT
#!/bin/sh
for last in "\$@"; do :; done
if [ "\$last" = "$root/current" ]; then rm -f "$root/current"; exit 1; fi
exec /bin/ln "\$@"
EOT
chmod 0755 "$tmp/bin/ln"
run "$tmp/good-v2.tar.gz" "$tmp/good.sha256" || fail "switch: install failed: $(cat "$tmp/stderr")"
[[ "$("$root/current/qFT8" 2>/dev/null)" == "fake-qft8 good-v2" ]] || fail "switch: current was replaced in place, not through a new link and a rename"
[[ ! -e "$root/current.new" && ! -L "$root/current.new" ]] || fail "switch: left current.new behind"
rm -f "$tmp/bin/ln"
ok "current is switched through a new link and a rename, so it is never missing"

# 12. a rename that fails leaves current on the version in use and no new link
cat > "$tmp/bin/mv" <<EOT
#!/bin/sh
for last in "\$@"; do :; done
[ "\$last" = "$root/current" ] && exit 1
exec /bin/mv "\$@"
EOT
chmod 0755 "$tmp/bin/mv"
run "$tmp/good-v3.tar.gz" "$tmp/good.sha256" && fail "switch fails: install said it was done"
rm -f "$tmp/bin/mv"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v2" ]] || fail "switch fails: current is not on the version in use"
[[ ! -e "$root/current.new" && ! -L "$root/current.new" ]] || fail "switch fails: left current.new behind"
grep -q 'current' "$tmp/stderr" || fail "switch fails: no message on stderr"
ok "a switch that fails leaves current on the version in use, and says so"

# 13. the version in use is installed again and its files on the card are
# whole: the directory current points into is left alone, never removed and
# made again (a power cut in between would leave current pointing at nothing)
inode() { ls -di "$1" | awk '{print $1}'; }
before="$(inode "$root/good-v2")"
: > "$tmp/sync.log"
run "$tmp/good-v2.tar.gz" "$tmp/good.sha256" || fail "again, whole: install failed: $(cat "$tmp/stderr")"
[[ "$(inode "$root/good-v2")" == "$before" ]] || fail "again, whole: the directory in use was removed and made again"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v2" ]] || fail "again, whole: current does not run the program"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "again, whole: left a .new behind"
[[ -s "$tmp/sync.log" ]] || fail "again, whole: no sync"
ok "the version in use installed again, its files whole: the directory in use is left alone"

# 14. the same, but the copy in use is damaged (a program cut short, a file
# gone): it is replaced, and the program runs again
: > "$root/good-v2/qFT8/qFT8"
rm -f "$root/good-v2/qFT8/LICENSE.txt"
run "$tmp/good-v2.tar.gz" "$tmp/good.sha256" || fail "again, damaged: install failed: $(cat "$tmp/stderr")"
[[ "$("$root/current/qFT8")" == "fake-qft8 good-v2" ]] || fail "again, damaged: the program was not put back"
[[ -f "$root/good-v2/qFT8/LICENSE.txt" ]] || fail "again, damaged: a missing file was not put back"
[[ -z "$(find "$root" -maxdepth 1 -name '*.new')" ]] || fail "again, damaged: left a .new behind"
ok "the version in use installed again over a damaged copy: the copy is replaced"

# 15. the same, the program no longer executable: replaced
chmod 0644 "$root/good-v2/qFT8/qFT8"
run "$tmp/good-v2.tar.gz" "$tmp/good.sha256" || fail "again, not executable: install failed: $(cat "$tmp/stderr")"
[[ -x "$root/current/qFT8" && "$("$root/current/qFT8")" == "fake-qft8 good-v2" ]] || fail "again, not executable: the program was not put back"
ok "the version in use installed again over a program that lost its mode: replaced"

# 16. wrong arguments are an error
run "$tmp/good-v1.tar.gz" && fail "one argument accepted"
ok "missing argument refused"
