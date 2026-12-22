#!/usr/bin/env bash
# Tests for build-xara.sh: the archives are checked against SHA256SUMS before
# docker runs; docker runs the Debian 13 arm64 image and leaves OUT/xara
# executable; an unchanged stamp means nothing runs again, a changed SHA256SUMS
# or script builds again; --native with a current stamp runs nothing. The
# patches of third_party/xara/patches (the drive patch for the QMX+) are
# checked against SHA256SUMS too, and --native applies them in name order
# before the build. No test builds anything: docker is a fake that writes
# OUT/xara, and patch, cargo, strip and tar are fakes for --native.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$here/build-xara.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/build-xara.sh is missing"

mkdir -p "$tmp/bin"
elf_arm() { printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\267\000'; }
elf_x86() { printf '\177ELF\002\001\001\000\000\000\000\000\000\000\000\000\002\000\076\000'; }
elf_arm > "$tmp/built"
cat > "$tmp/bin/docker" <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a in "\$@"; do
  case "\$a" in *:/out) d=\${a%:/out}; cp "$tmp/built" "\$d/xara"; chmod 755 "\$d/xara";; esac
done
EOT
chmod +x "$tmp/bin/docker"
export PATH="$tmp/bin:$PATH"
: > "$tmp/calls"
ncalls() { grep -c '^docker ' "$tmp/calls" || true; }

vend="$tmp/sources"; mkdir -p "$vend"
cp -R "$repo/third_party/xara/." "$vend/"
out="$tmp/out"
drive_patch=patches/xara-1.3.0-drive-max.patch
[ -f "$vend/$drive_patch" ] || fail "third_party/xara/$drive_patch is missing"
grep -q "^[0-9a-f]\{64\}  $drive_patch\$" "$vend/SHA256SUMS" || fail "$drive_patch is not in SHA256SUMS"
ok "the drive patch for the QMX+ is kept with the archives and listed in SHA256SUMS"

bash "$script" "$out" extra >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 2 ] || fail "a third argument gave exit $rc, not 2"
[ "$(ncalls)" -eq 0 ] || fail "docker ran for a refused call"
ok "refuses an extra argument (exit 2)"

for a in xara-1.3.0.tar.gz xara-1.3.0-vendor.tar.xz; do
  bad="$tmp/bad-$a"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; printf 'x' >> "$bad/$a"
  XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 1 ] || fail "altered $a gave exit $rc, not 1"
  grep -q "$a does not match" "$tmp/err" || fail "altered $a: message is: $(cat "$tmp/err")"
done
[ "$(ncalls)" -eq 0 ] || fail "docker ran for an altered archive"
[ ! -e "$tmp/out-bad/xara" ] || fail "a program was left after an altered archive"
ok "an altered archive exits 1 with 'does not match' before docker runs"

# The patches are checked as the archives are: altered, not listed, or listed
# and not there.
bad="$tmp/bad-altered-patch"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; printf 'x' >> "$bad/$drive_patch"
XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "an altered patch gave exit $rc, not 1"
grep -q "$drive_patch does not match" "$tmp/err" || fail "altered patch: message is: $(cat "$tmp/err")"
bad="$tmp/bad-unlisted-patch"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; echo "not listed" > "$bad/patches/xara-1.3.0-other.patch"
XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "a patch that is not in SHA256SUMS gave exit $rc, not 1"
grep -q "patches/xara-1.3.0-other.patch does not match" "$tmp/err" || fail "unlisted patch: message is: $(cat "$tmp/err")"
bad="$tmp/bad-missing-patch"; mkdir -p "$bad"; cp -R "$vend/." "$bad/"; rm "$bad/$drive_patch"
XARA_SOURCES="$bad" bash "$script" "$tmp/out-bad" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "a listed patch that is not there gave exit $rc, not 1"
grep -q "$drive_patch is missing" "$tmp/err" || fail "missing patch: message is: $(cat "$tmp/err")"
[ "$(ncalls)" -eq 0 ] || fail "docker ran for a bad patch"
[ ! -e "$tmp/out-bad/xara" ] || fail "a program was left after a bad patch"
ok "a patch that is altered, not in SHA256SUMS, or listed and missing exits 1 before docker runs"

XARA_SOURCES="$vend" bash "$script" "$out" >/dev/null 2>"$tmp/err" || fail "build failed: $(cat "$tmp/err")"
[ "$(ncalls)" -eq 1 ] || fail "docker ran $(ncalls) times, not once"
grep -q -e '--platform linux/arm64' "$tmp/calls" || fail "no --platform linux/arm64: $(cat "$tmp/calls")"
grep -q ' debian:trixie ' "$tmp/calls" || fail "the image is not debian:trixie: $(cat "$tmp/calls")"
grep -q ":/sources:ro" "$tmp/calls" || fail "sources are not mounted read-only"
grep -q ":/scripts:ro" "$tmp/calls" || fail "the scripts are not mounted read-only"
grep -q -e "$out:/out" "$tmp/calls" || fail "OUT is not mounted at /out"
grep -q 'apt-get install .* patch ' "$tmp/calls" || fail "the container is not given the patch program: $(cat "$tmp/calls")"
[ -x "$out/xara" ] || fail "OUT/xara is not executable"
[ -s "$out.xara.stamp" ] || fail "<OUT>.xara.stamp is missing"
ok "runs docker (linux/arm64, debian:trixie) and leaves OUT/xara executable with a stamp beside it"

XARA_SOURCES="$vend" bash "$script" "$out" >"$tmp/stdout" 2>&1 || fail "second run failed"
[ "$(ncalls)" -eq 1 ] || fail "docker ran again with an unchanged stamp"
grep -q "up to date" "$tmp/stdout" || fail "no 'up to date': $(cat "$tmp/stdout")"
ok "a second run with an unchanged stamp runs nothing"

XARA_SOURCES="$vend" bash "$script" --native "$out" >"$tmp/stdout" 2>&1 || fail "--native run failed: $(cat "$tmp/stdout")"
[ "$(ncalls)" -eq 1 ] || fail "--native with a current stamp ran docker"
grep -q "up to date" "$tmp/stdout" || fail "--native: no 'up to date'"
ok "--native with a current stamp runs nothing"

echo "# a different SUMS file" >> "$vend/SHA256SUMS"
XARA_SOURCES="$vend" bash "$script" "$out" >/dev/null 2>&1 || fail "run after a changed SHA256SUMS failed"
[ "$(ncalls)" -eq 2 ] || fail "a changed SHA256SUMS did not build again"
ok "a changed SHA256SUMS builds again"

cp "$script" "$tmp/build-xara.sh"; echo "# changed" >> "$tmp/build-xara.sh"
XARA_SOURCES="$vend" bash "$tmp/build-xara.sh" "$out" >/dev/null 2>&1 || fail "run with a changed script failed"
[ "$(ncalls)" -eq 3 ] || fail "a changed script did not build again"
ok "a changed script builds again"

[ ! -e "$out/xara.stamp" ] && [ "$(ls "$out")" = xara ] || fail "OUT holds more than xara: $(ls "$out")"
ok "the stamp is beside OUT, not in it"

# A program for another machine is never left in OUT (docker mode).
elf_x86 > "$tmp/built"; rm -rf "$tmp/outx"
XARA_SOURCES="$vend" bash "$script" "$tmp/outx" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "an x86-64 program from docker gave exit $rc, not 1"
[ ! -e "$tmp/outx/xara" ] || fail "an x86-64 program was left in OUT"
[ ! -e "$tmp/outx.xara.stamp" ] || fail "a stamp was written for a wrong program"
ok "docker mode: a program that is not aarch64 is removed and refused (exit 1)"

# --native: refused on another machine type, before any build work.
cat > "$tmp/bin/uname" <<EOT
#!/bin/sh
cat "$tmp/machine"
EOT
chmod +x "$tmp/bin/uname"
for t in cargo strip; do printf '#!/bin/sh\n%s\n' "$([ $t = cargo ] && echo 'echo cargo >> "'"$tmp"'/native-log"; mkdir -p target/release && cp "'"$tmp"'/built" target/release/xara' || echo :)" > "$tmp/bin/$t"; chmod +x "$tmp/bin/$t"; done
# patch: a fake that records its arguments and whether it was run where xara/
# is, and fails when $tmp/patch-fails exists.
cat > "$tmp/bin/patch" <<EOT
#!/bin/sh
echo "patch \$* xara-here=\$([ -d xara ] && echo yes || echo no)" >> "$tmp/native-log"
[ ! -e "$tmp/patch-fails" ]
EOT
chmod +x "$tmp/bin/patch"
cat > "$tmp/bin/tar" <<EOT
#!/bin/sh
while [ \$# -gt 0 ]; do [ "\$1" = -C ] && mkdir -p "\$2/xara"; shift; done
EOT
chmod +x "$tmp/bin/tar"
echo x86_64 > "$tmp/machine"; elf_arm > "$tmp/built"; rm -rf "$tmp/outn"
XARA_SOURCES="$vend" bash "$script" --native "$tmp/outn" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "--native on x86_64 gave exit $rc, not 1"
grep -q 'x86_64' "$tmp/err" || fail "the machine type is not named: $(cat "$tmp/err")"
[ ! -e "$tmp/outn/xara" ] || fail "--native on x86_64 left a program"
ok "--native on another machine type exits 1 naming it, building nothing"

echo aarch64 > "$tmp/machine"; elf_x86 > "$tmp/built"
XARA_SOURCES="$vend" bash "$script" --native "$tmp/outn" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$tmp/outn/xara" ] || fail "--native put an x86-64 program in OUT (exit $rc)"
elf_arm > "$tmp/built"
XARA_SOURCES="$vend" bash "$script" --native "$tmp/outn" >/dev/null 2>"$tmp/err" || fail "--native on aarch64 failed: $(cat "$tmp/err")"
[ -x "$tmp/outn/xara" ] || fail "--native did not install xara"
ok "--native installs an aarch64 program and refuses another"

# --native: every patch, in name order, with patch -p1 where xara/ was
# unpacked, before cargo; a patch that does not apply stops the build.
two="$tmp/two-patches"; mkdir -p "$two"; cp -R "$repo/third_party/xara/." "$two/"
echo "an earlier patch" > "$two/patches/xara-1.3.0-aaa.patch"
(cd "$two" && shasum -a 256 patches/xara-1.3.0-aaa.patch >> SHA256SUMS)
: > "$tmp/native-log"; rm -rf "$tmp/outp"
XARA_SOURCES="$two" bash "$script" --native "$tmp/outp" >/dev/null 2>"$tmp/err" || fail "--native with two patches failed: $(cat "$tmp/err")"
[ "$(wc -l < "$tmp/native-log" | tr -d ' ')" -eq 3 ] || fail "--native ran: $(cat "$tmp/native-log")"
sed -n 1p "$tmp/native-log" | grep -q "^patch -p1 .*$two/patches/xara-1.3.0-aaa.patch xara-here=yes\$" || fail "first patch: $(cat "$tmp/native-log")"
sed -n 2p "$tmp/native-log" | grep -q "^patch -p1 .*$two/$drive_patch xara-here=yes\$" || fail "second patch: $(cat "$tmp/native-log")"
[ "$(sed -n 3p "$tmp/native-log")" = cargo ] || fail "cargo did not come after the patches: $(cat "$tmp/native-log")"
ok "--native applies every patch in name order (patch -p1, where xara/ is) before the build"

: > "$tmp/native-log"; : > "$tmp/patch-fails"; rm -rf "$tmp/outp" "$tmp/outp.xara.stamp"
XARA_SOURCES="$two" bash "$script" --native "$tmp/outp" >/dev/null 2>"$tmp/err"; rc=$?
rm -f "$tmp/patch-fails"
[ "$rc" -eq 1 ] || fail "a patch that does not apply gave exit $rc, not 1"
grep -q 'xara-1.3.0-aaa.patch does not apply' "$tmp/err" || fail "failed patch: message is: $(cat "$tmp/err")"
grep -q cargo "$tmp/native-log" && fail "cargo ran after a patch that did not apply"
[ ! -e "$tmp/outp/xara" ] && [ ! -e "$tmp/outp.xara.stamp" ] || fail "a program or stamp was left after a patch that did not apply"
ok "--native: a patch that does not apply exits 1, building nothing"

echo "all build-xara tests passed"
