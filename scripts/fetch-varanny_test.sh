#!/usr/bin/env bash
# Tests for fetch-varanny.sh: the release zip is downloaded only when missing,
# checked against the pinned sum (a wrong file is deleted and named, exit 1),
# and only `varanny` is taken from it, executable. No test touches the network:
# curl is a fake that copies a prepared zip.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$here/fetch-varanny.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/fetch-varanny.sh is missing"

# The real pins are in place and name the URL's file.
[ "$(cat "$repo/deploy/varanny.version")" = 0.3.5 ] || fail "deploy/varanny.version is not 0.3.5"
grep -q '^7e90f288f9ef6ac7d70f586604d7c1136cdce7c315f437ba71010ff204277e78  varanny-linux-arm64.zip$' "$repo/deploy/varanny.sha256" || fail "deploy/varanny.sha256 is not the pinned sum"

mkdir -p "$tmp/bin" "$tmp/zipsrc"
printf '#!/bin/sh\necho varanny\n' > "$tmp/zipsrc/varanny"; printf '{}\n' > "$tmp/zipsrc/varanny.json"
(cd "$tmp/zipsrc" && python3 -m zipfile -c "$tmp/release.zip" varanny varanny.json) || fail "setup: cannot make the zip"
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { cp "$tmp/served.zip" "\$2"; exit 0; }; shift; done
exit 22
EOT
chmod +x "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH"
cp "$tmp/release.zip" "$tmp/served.zip"
: > "$tmp/calls"

printf '0.0.1\n' > "$tmp/version"
sum=$(cd "$tmp" && { sha256sum release.zip 2>/dev/null || shasum -a 256 release.zip; } | cut -d' ' -f1)
printf '%s  varanny-linux-arm64.zip\n' "$sum" > "$tmp/sha"
export VARANNY_VERSION_FILE="$tmp/version" VARANNY_SHA_FILE="$tmp/sha" VARANNY_DOWNLOADS="$tmp/downloads"
out="$tmp/out"

bash "$script" "$out" extra >/dev/null 2>&1; [ $? -eq 2 ] || fail "a second argument was not refused with exit 2"

bash "$script" "$out" >/dev/null 2>"$tmp/err" || fail "fetch failed: $(cat "$tmp/err")"
[ "$(wc -l < "$tmp/calls" | tr -d ' ')" -eq 1 ] || fail "curl ran $(wc -l < "$tmp/calls") times"
grep -q 'https://github.com/islandmagic/varanny/releases/download/0.0.1/varanny-linux-arm64.zip' "$tmp/calls" || fail "wrong URL: $(cat "$tmp/calls")"
[ -f "$tmp/downloads/varanny-0.0.1-linux-arm64.zip" ] || fail "the zip is not in downloads/ under its versioned name"
ok "downloads the release zip to downloads/varanny-<version>-linux-arm64.zip"

[ -x "$out/varanny" ] || fail "OUT/varanny is not executable"
[ "$(ls "$out")" = varanny ] || fail "OUT holds more than varanny: $(ls "$out")"
ok "leaves OUT/varanny executable and nothing else from the zip"

bash "$script" "$out" >"$tmp/stdout" 2>&1 || fail "second run failed"
[ "$(wc -l < "$tmp/calls" | tr -d ' ')" -eq 1 ] || fail "the second run downloaded again"
grep -q 'up to date' "$tmp/stdout" || fail "no 'up to date': $(cat "$tmp/stdout")"
ok "a second run downloads nothing"

rm -f "$out/varanny"; bash "$script" "$out" >/dev/null 2>&1 || fail "run with the zip cached failed"
[ -x "$out/varanny" ] && [ "$(wc -l < "$tmp/calls" | tr -d ' ')" -eq 1 ] || fail "cached zip: no program or a download"
ok "a cached zip is not downloaded again"

printf 'tampered' > "$tmp/served.zip"; rm -rf "$tmp/downloads" "$tmp/out2"
bash "$script" "$tmp/out2" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "a wrong file gave exit $rc, not 1"
grep -q 'varanny-0.0.1-linux-arm64.zip' "$tmp/err" || fail "the wrong file is not named: $(cat "$tmp/err")"
[ ! -e "$tmp/downloads/varanny-0.0.1-linux-arm64.zip" ] || fail "the wrong file was kept"
[ ! -e "$tmp/out2/varanny" ] || fail "a program was left from a wrong file"
ok "a file that does not match is removed, named, and exits 1"

echo "all fetch-varanny tests passed"
