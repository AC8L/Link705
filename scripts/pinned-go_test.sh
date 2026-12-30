#!/usr/bin/env bash
# Tests for pinned-go.sh (which Go builds Link705, which archive install.sh
# downloads, whether a Go that is there is that one) with made-up source
# trees, and for the part of install.sh that finds or installs Go: that part
# is cut out of install.sh and run with /usr/local moved into a temporary
# directory and a fake curl. No test uses the network or a real Go.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/pinned-go.sh"
tmp="$(mktemp -d)" && [ -d "$tmp" ] || exit 1
trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/pinned-go.sh is missing"

sum=$(printf 'a%.0s' $(seq 64))
# tree <dir> <toolchain line> <go.sha256 line>: a source tree; an empty
# argument leaves the line (or the file) out.
tree() {
  mkdir -p "$1/deploy" "$1/scripts"
  printf 'module x\n\ngo 1.25.0\n' > "$1/go.mod"
  [ -z "$2" ] || printf '\n%s\n' "$2" >> "$1/go.mod"
  [ -z "$3" ] || printf '%s\n' "$3" > "$1/deploy/go.sha256"
  cp "$script" "$1/scripts/"
}
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }

tree "$tmp/good" 'toolchain go1.25.14' "$sum  go1.25.14.linux-arm64.tar.gz"
run "$tmp/good"
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = go1.25.14 ] || fail "the version: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
run --archive "$tmp/good"
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "go1.25.14.linux-arm64.tar.gz $sum" ] || fail "the archive: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
ok "the version is go.mod's toolchain line, the archive is that of deploy/go.sha256"

tree "$tmp/notool" '' "$sum  go1.25.14.linux-arm64.tar.gz"
tree "$tmp/nosum" 'toolchain go1.25.14' ''
for t in notool nosum; do
  run --archive "$tmp/$t"
  [ "$rc" -eq 2 ] && [ ! -s "$tmp/stdout" ] || fail "$t: exit $rc: $(cat "$tmp/stdout")"
  grep -q 'does not pin its Go' "$tmp/err" || fail "$t: message is: $(cat "$tmp/err")"
done
ok "a source without a toolchain line or without deploy/go.sha256 does not pin its Go (exit 2)"

n=0
while IFS='|' read -r tool line; do
  n=$((n + 1)); tree "$tmp/bad$n" "$tool" "$line"
  run --archive "$tmp/bad$n"
  [ "$rc" -eq 2 ] && [ ! -s "$tmp/stdout" ] || fail "'$tool' with '$line': exit $rc: $(cat "$tmp/stdout")"
done <<EOT
toolchain go1.25.14|$sum  go1.25.13.linux-arm64.tar.gz
toolchain go1.25.14|$sum  go1.25.14.linux-amd64.tar.gz
toolchain go1.25.14|$sum  ../go1.25.14.linux-arm64.tar.gz
toolchain go1.25.14|${sum%?}  go1.25.14.linux-arm64.tar.gz
toolchain go1.25.14|${sum%?}g  go1.25.14.linux-arm64.tar.gz
toolchain go1.25|$sum  go1.25.linux-arm64.tar.gz
toolchain default|$sum  default.linux-arm64.tar.gz
EOT
[ "$n" -eq 7 ] || fail "setup: $n cases"
tree "$tmp/two" 'toolchain go1.25.14' "$sum  go1.25.14.linux-arm64.tar.gz
$sum  go1.25.13.linux-arm64.tar.gz"
run --archive "$tmp/two"
[ "$rc" -eq 2 ] || fail "two lines in go.sha256: exit $rc"
ok "another version, system or path in go.sha256, a bad checksum, a second line, or a toolchain that is no exact release is refused (exit 2)"

# go_fake <file> <version>: a Go whose own version is <version>, and which, as
# the real one does with GOTOOLCHAIN not local, answers with the version go.mod
# asks for.
go_fake() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\n[ "$1 $2" = "env GOVERSION" ] || exit 1\nif [ "$GOTOOLCHAIN" = local ]; then echo %s; else echo go1.25.14; fi\n' "$2" > "$1"
  chmod +x "$1"
}
go_fake "$tmp/g/old" go1.25.0; go_fake "$tmp/g/newer" go1.27.4; go_fake "$tmp/g/exact" go1.25.14; go_fake "$tmp/g/longer" go1.25.140
run --pick "$tmp/good" '' "$tmp/g/none" "$tmp/g/old" "$tmp/g/newer" "$tmp/g/longer" "$tmp/g/exact"
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "$tmp/g/exact" ] || fail "pick: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
run --pick "$tmp/good" '' "$tmp/g/old" "$tmp/g/newer"
[ "$rc" -eq 1 ] && [ ! -s "$tmp/stdout" ] || fail "pick, none fits: exit $rc: $(cat "$tmp/stdout")"
ok "only a Go that is itself exactly that version is picked: not an older, a newer, or one that would fetch it"

# install.sh's part, from its comment to the comment of the next part, with
# /usr/local in the temporary directory.
awk '/^# Go, /{on=1} /^# The programs are built into a directory/{exit} on' "$here/../install.sh" > "$tmp/part"
grep -q '/usr/local/go' "$tmp/part" || fail "install.sh's Go part could not be read out of it"
grep -q 'mode=json' "$here/../install.sh" && fail "install.sh still asks go.dev which Go there is"
local_dir="$tmp/usr-local"
{ echo 'set -euo pipefail
die() { echo "install: $1" >&2; exit 1; }
say() { echo "== $*"; }
plan_programs() { echo "plan go=$go" >> "$calls"; }'
  sed "s#/usr/local/#$local_dir/#g" "$tmp/part"
  echo 'echo "go=$go"'; } > "$tmp/part.sh"
grep -q '/usr/local' "$tmp/part.sh" && fail "setup: the part would still touch /usr/local; not run"
mkdir -p "$tmp/bin" "$tmp/pack/go/bin"
go_fake "$tmp/pack/go/bin/go" go1.25.14
tar -czf "$tmp/archive" -C "$tmp/pack" go
real=$(shasum -a 256 "$tmp/archive" 2>/dev/null || sha256sum "$tmp/archive"); real=${real%% *}
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && cp "$tmp/archive" "\$2"; shift; done
EOT
command -v sha256sum >/dev/null || printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$tmp/bin/sha256sum"
# A Go on PATH that is newer than the pin: it must not be used.
go_fake "$tmp/bin/go" go1.27.4
chmod +x "$tmp/bin/"*
# part <tree>: install.sh's part for that source.
part() {
  : > "$tmp/calls"; mkdir -p "$tmp/work" "$local_dir"
  PATH="$tmp/bin:$PATH" src="$1" work="$tmp/work" calls="$tmp/calls" bash "$tmp/part.sh" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
}

# A source that pins no Go, or whose pins disagree.
tree "$tmp/noscript" '' ''; rm "$tmp/noscript/scripts/pinned-go.sh"
for t in noscript notool nosum bad1; do
  part "$tmp/$t"
  [ "$rc" -eq 1 ] && [ ! -s "$tmp/calls" ] || fail "install.sh with $t: exit $rc: $(cat "$tmp/calls")"
  [ "$t" = bad1 ] || grep -q 'does not pin its Go' "$tmp/err" || fail "install.sh with $t: message is: $(cat "$tmp/err")"
done
[ ! -e "$local_dir/go" ] || fail "a Go was installed for a source that pins none"
ok "install.sh: a source that does not pin its Go stops the installer, which says so before it looks at the free space, and downloads nothing"

tree "$tmp/src" 'toolchain go1.25.14' "$real  go1.25.14.linux-arm64.tar.gz"
go_fake "$local_dir/go/bin/go" go1.25.13
part "$tmp/good"
[ "$rc" -eq 1 ] && grep -q 'does not match' "$tmp/err" || fail "a wrong checksum: exit $rc: $(cat "$tmp/err")"
[ "$(GOTOOLCHAIN=local "$local_dir/go/bin/go" env GOVERSION)" = go1.25.13 ] || fail "a wrong checksum: the Go that was there is gone"
ok "install.sh: an archive that does not match deploy/go.sha256 is refused, and the Go that was there stays"

part "$tmp/src"
[ "$rc" -eq 0 ] && grep -q "^go=$local_dir/go/bin/go\$" "$tmp/stdout" || fail "install: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
[ "$(GOTOOLCHAIN=local "$local_dir/go/bin/go" env GOVERSION)" = go1.25.14 ] || fail "the pinned Go was not installed"
[ "$(sed -n 1p "$tmp/calls")" = "plan go=" ] && [ "$(wc -l < "$tmp/calls" | tr -d ' ')" -eq 2 ] || fail "not the look at the space, then one download: $(cat "$tmp/calls")"
grep -q -e '--proto =https --proto-redir =https .*https://go.dev/dl/go1.25.14.linux-arm64.tar.gz' "$tmp/calls" || fail "the download: $(cat "$tmp/calls")"
part "$tmp/src"
[ "$rc" -eq 0 ] && [ "$(cat "$tmp/calls")" = "plan go=$local_dir/go/bin/go" ] || fail "the pinned Go is there: exit $rc: $(cat "$tmp/calls" "$tmp/err")"
ok "install.sh: the pinned Go is downloaded once, over HTTPS only, checked and installed; then it is used as it is"

echo "all pinned-go tests passed"
