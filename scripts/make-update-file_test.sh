#!/usr/bin/env bash
# Tests for make-update-file.sh: the tar holds the staged tree at its top level
# (no leading directory), with the MANIFEST; the MANIFEST has exactly the keys
# version, commit, raspios, kernels, in that order; the file's path is printed;
# a base-os file without both lines, a missing stage, a stage without
# Varanny's programs (bin/xara, bin/varanny) or TCIBridge's (bin/tci-bridge),
# or a bad name is refused (exit 2, nothing written). Only what both GNU tar and BSD tar give is tested.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$here/make-update-file.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/make-update-file.sh is missing"

mkdir -p "$tmp/bin"
for p in link705d benchprobe xara varanny tci-bridge; do printf '#!/bin/sh\n' > "$tmp/bin/$p"; done
bash "$repo/scripts/stage-card.sh" "$repo" "$tmp/stage" "$tmp/bin" 1.3.0+abc1234 || fail "setup: staging failed"
# (Whatever stage-card.sh found beside $tmp/bin: stand-ins for Hamlib.)
mkdir -p "$tmp/stage/hamlib"
for f in rigctl rigctld models.txt; do echo "$f" > "$tmp/stage/hamlib/$f"; done
mkdir -p "$tmp/stage/hamlib-stream"
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do echo "$f" > "$tmp/stage/hamlib-stream/$f"; done
chmod 755 "$tmp/stage/scripts/install-card.sh" "$tmp/stage/bin/link705d"; chmod 600 "$tmp/stage/VERSION"
printf '%s\n' raspios=2025-12-04 'kernels=6.12.47+rpt-rpi-2712 6.12.47+rpt-rpi-v8' > "$tmp/base-os"

bash "$script" --stage "$tmp/stage" --base-os "$tmp/base-os" --commit 0123456789ab --out "$tmp/out" --name link705-1.3.0-abc1234 >"$tmp/stdout" 2>"$tmp/err"
rc=$?
[ "$rc" -eq 0 ] || fail "exit $rc, not 0: $(cat "$tmp/err")"
file="$tmp/out/link705-1.3.0-abc1234-update.tar.gz"
[ -f "$file" ] || fail "$file was not written"
[ "$(cat "$tmp/stdout")" = "$file" ] || fail "stdout is '$(cat "$tmp/stdout")', not the file's path"
ok "writes OUT/NAME-update.tar.gz and prints its path"

tar -tzf "$file" > "$tmp/list" || fail "the file is not a readable tar.gz"
for f in MANIFEST VERSION scripts/install-card.sh bin/link705d hamlib-stream/rigctld hamlib-stream/COPYING hamlib-stream/COPYING.LIB hamlib-stream/AVAHI-COPYRIGHT hamlib-stream/AVAHI-VERSION; do
  grep -x -e "$f" "$tmp/list" >/dev/null || fail "$f is not at the tar's top level: $(head -5 "$tmp/list")"
done
# app.py imports it: without it no page is served.
grep -x -F web/link705web/editions.py "$tmp/list" >/dev/null || fail "the tar has no web/link705web/editions.py"
grep -q -e '^\./' "$tmp/list" && fail "entries start with ./"
ok "the tar lists MANIFEST, scripts/install-card.sh and bin/link705d at its top level, with no leading directory, and web/link705web/editions.py"

mkdir "$tmp/x"; tar -xzf "$file" -C "$tmp/x" || fail "cannot unpack"
[ -x "$tmp/x/scripts/install-card.sh" ] || fail "install-card.sh lost its execute bit"
[ -x "$tmp/x/bin/link705d" ] || fail "link705d lost its execute bit"
[ ! -x "$tmp/x/VERSION" ] || fail "VERSION gained an execute bit"
ok "mode bits are kept"

keys=$(sed 's/=.*//' "$tmp/x/MANIFEST" | tr '\n' ' ')
[ "$keys" = "version commit raspios kernels " ] || fail "MANIFEST keys: $keys"
[ "$(sed -n 1p "$tmp/x/MANIFEST")" = "version=1.3.0+abc1234" ] || fail "version line: $(sed -n 1p "$tmp/x/MANIFEST")"
[ "$(sed -n 2p "$tmp/x/MANIFEST")" = "commit=0123456789ab" ] || fail "commit line"
[ "$(sed -n 3,4p "$tmp/x/MANIFEST")" = "$(cat "$tmp/base-os")" ] || fail "the base-os lines are not copied as they are"
[ "$(cat "$tmp/stage/MANIFEST")" = "$(cat "$tmp/x/MANIFEST")" ] || fail "the stage's MANIFEST differs from the packed one"
ok "MANIFEST: exactly version, commit, raspios, kernels, in that order, from VERSION, --commit and the base-os file"

# Owner root: only checked where the tar prints owners the same way (both do, as name or number).
# GNU tar prints root/root, or 0/0 for an archive made with --numeric-owner;
# BSD tar prints 0 0 (or root wheel).
tar -tvzf "$file" | grep -E ' MANIFEST$' | grep -E 'root/root| 0/0 | 0 +0 | root +(root|wheel) ' >/dev/null || fail "MANIFEST is not owned by root: $(tar -tvzf "$file" | grep ' MANIFEST$')"
ok "files are owned by root in the tar"

# Made on a Mac: no AppleDouble member (._<name>, which the card would install
# and compileall fail on) and no extended attribute in the members' headers.
if [ "$(uname -s)" = Darwin ]; then
  rm -rf "$tmp/stage3" "$tmp/out3"; cp -a "$tmp/stage" "$tmp/stage3"
  xattr -w com.example.test 1 "$tmp/stage3/web/link705web/app.py" || fail "mac: could not set an extended attribute"
  bash "$script" --stage "$tmp/stage3" --base-os "$tmp/base-os" --commit 0123456789ab --out "$tmp/out3" --name link705-mac >/dev/null 2>"$tmp/err" ||
    fail "mac: exit $?: $(cat "$tmp/err")"
  bad=$(python3 -I -c '
import os, sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as t:
    for m in t.getmembers():
        if os.path.basename(m.name.rstrip("/")).startswith("._"):
            print("member", m.name)
        for k in m.pax_headers:
            if "xattr" in k.lower():
                print("header", m.name, k)
' "$tmp/out3/link705-mac-update.tar.gz") || fail "mac: the file could not be listed"
  [ -z "$bad" ] || fail "mac: Mac metadata in the update file: $bad"
  ok "made on a Mac with an extended attribute on a staged file: no ._ member and no xattr header"
else
  ok "skipped - the Mac metadata test runs on macOS only"
fi

# Refusals: nothing is written.
printf 'raspios=2025-12-04\n' > "$tmp/no-kernels"
printf 'kernels=6.12.47\n' > "$tmp/no-raspios"
for case_ in "$tmp/no-kernels" "$tmp/no-raspios" "$tmp/missing"; do
  rm -rf "$tmp/out2" "$tmp/stage2"; cp -a "$tmp/stage" "$tmp/stage2"; rm -f "$tmp/stage2/MANIFEST"
  bash "$script" --stage "$tmp/stage2" --base-os "$case_" --commit 0123456789ab --out "$tmp/out2" --name link705-1.3.0 >"$tmp/stdout" 2>"$tmp/err"
  rc=$?
  [ "$rc" -eq 2 ] || fail "base-os $case_: exit $rc, not 2"
  [ ! -e "$tmp/out2" ] || fail "base-os $case_: something was written to OUT"
  [ ! -e "$tmp/stage2/MANIFEST" ] || fail "base-os $case_: MANIFEST was written"
done
ok "a base-os file without raspios= or kernels=, or missing, exits 2 and writes nothing"

for args in "--commit xyz" "--name a/b" "--name ''" "--stage $tmp/nonexistent"; do
  rm -rf "$tmp/out2"
  eval bash "$script" --stage "$tmp/stage" --base-os "$tmp/base-os" --commit 0123456789ab --out "$tmp/out2" --name link705-1.3.0 $args >"$tmp/stdout" 2>"$tmp/err"
  rc=$?
  [ "$rc" -eq 2 ] || fail "$args: exit $rc, not 2"
done
# A release carries Varanny's programs: a stage without either one
# is refused before MANIFEST or the file is written,
# naming the file.
for prog in xara varanny tci-bridge; do
  rm -rf "$tmp/out2" "$tmp/stage2"; cp -a "$tmp/stage" "$tmp/stage2"; rm -f "$tmp/stage2/MANIFEST" "$tmp/stage2/bin/$prog"
  bash "$script" --stage "$tmp/stage2" --base-os "$tmp/base-os" --commit 0123456789ab --out "$tmp/out2" --name link705-1.3.0 >"$tmp/stdout" 2>"$tmp/err"
  rc=$?
  [ "$rc" -eq 2 ] || fail "no bin/$prog: exit $rc, not 2"
  grep -q "bin/$prog" "$tmp/err" || fail "no bin/$prog: the file is not named: $(cat "$tmp/err")"
  [ ! -e "$tmp/out2" ] || fail "no bin/$prog: something was written to OUT"
  [ ! -e "$tmp/stage2/MANIFEST" ] || fail "no bin/$prog: MANIFEST was written"
done
ok "a stage without bin/xara, bin/varanny or bin/tci-bridge exits 2, naming the file, and writes nothing"
# Nor without Sardar's Hamlib: the cards that update from it would have none.
for prog in rigctl rigctld models.txt; do
  rm -rf "$tmp/out2" "$tmp/stage2"; cp -a "$tmp/stage" "$tmp/stage2"; rm -f "$tmp/stage2/MANIFEST" "$tmp/stage2/hamlib/$prog"
  bash "$script" --stage "$tmp/stage2" --base-os "$tmp/base-os" --commit 0123456789ab --out "$tmp/out2" --name link705-1.3.0 >"$tmp/stdout" 2>"$tmp/err"
  rc=$?
  [ "$rc" -eq 2 ] || fail "no hamlib/$prog: exit $rc, not 2"
  grep -q "hamlib/$prog " "$tmp/err" || fail "no hamlib/$prog: the file is not named: $(cat "$tmp/err")"
  [ ! -e "$tmp/out2" ] || fail "no hamlib/$prog: something was written to OUT"
  [ ! -e "$tmp/stage2/MANIFEST" ] || fail "no hamlib/$prog: MANIFEST was written"
done
ok "a stage without hamlib/rigctl, hamlib/rigctld or hamlib/models.txt exits 2, naming the file, and writes nothing"
# Nor without any file of the second Hamlib: the card takes all five or none.
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
  rm -rf "$tmp/out2" "$tmp/stage2"; cp -a "$tmp/stage" "$tmp/stage2"; rm -f "$tmp/stage2/MANIFEST" "$tmp/stage2/hamlib-stream/$f"
  bash "$script" --stage "$tmp/stage2" --base-os "$tmp/base-os" --commit 0123456789ab --out "$tmp/out2" --name link705-1.3.0 >"$tmp/stdout" 2>"$tmp/err"
  rc=$?
  [ "$rc" -eq 2 ] || fail "no hamlib-stream/$f: exit $rc, not 2"
  grep -q "hamlib-stream/$f " "$tmp/err" || fail "no hamlib-stream/$f: the file is not named: $(cat "$tmp/err")"
  [ ! -e "$tmp/out2" ] || fail "no hamlib-stream/$f: something was written to OUT"
  [ ! -e "$tmp/stage2/MANIFEST" ] || fail "no hamlib-stream/$f: MANIFEST was written"
done
ok "a stage without hamlib-stream/rigctld, COPYING, COPYING.LIB, AVAHI-COPYRIGHT or AVAHI-VERSION exits 2, naming the file, and writes nothing"

bash "$script" --stage "$tmp/stage" >"$tmp/stdout" 2>"$tmp/err"; [ $? -eq 2 ] || fail "missing options: not exit 2"
grep -q '^usage:' "$tmp/err" || fail "no usage on stderr"
ok "a bad commit or name, a missing stage or a missing option exits 2"
