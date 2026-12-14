#!/usr/bin/env bash
# Tests for deploy/helpers/qft8-fetch.sh: qFT8 on the card, on request. check
# looks the latest release up; run installs it or updates to it, keeping one
# earlier version; back goes back to that one. No test touches the network:
# curl is a fake.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/qft8-fetch.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; run_dir="$tmp/run"
qroot="$root/opt/qft8"; cur="$qroot/current"
prog="$cur/qFT8"; pw="$root/var/lib/qft8/.qft8-bridge/password"
cache="$root/var/lib/qft8/.cache/qft8"
pins="$root/usr/local/share/link705"; staging="$root/var/lib/link705/staging"
status="$run_dir/qft8-fetch.status"; latest="$run_dir/qft8-latest"
rel=https://github.com/lquesada/qFT8/releases
head_call="curl -fsSI --proto =https --proto-redir =https --max-time 8 $rel/latest"
file=qFT8-v3.39-linux-arm64.tar.gz
url=$rel/download/v3.39/$file
size_call() { echo "curl -fsSIL --proto =https --proto-redir =https --max-time 15 $rel/download/v$1/qFT8-v$1-linux-arm64.tar.gz"; }
dl() { echo "curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --max-time 1800 --retry-max-time 1800 -o $staging/qFT8-v$1-linux-arm64.tar.gz $rel/download/v$1/qFT8-v$1-linux-arm64.tar.gz"; }
sums_call() { echo "curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --retry-delay 2 --max-filesize 65536 --max-time 60 -o $staging/qFT8-v$1-SHA256SUMS.txt $rel/download/v$1/qFT8-v$1-SHA256SUMS.txt"; }
no_net="failed: the latest version could not be looked up: is there internet?"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"

# Every fake that does a step of the work notes what the status file said.
seen='cat "'$run_dir'/qft8-fetch.status" >> "'$tmp'/seen" 2>/dev/null'
# systemctl: is-active answers for the bridge from $tmp/active, for another
# unit from $tmp/active.<unit> (inactive without them); stop and start of the
# bridge change it; a start notes what the status said.
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
if [ "\$1" = is-active ]; then
  if [ "\$2" = qft8-bridge ]; then cat "$tmp/active" 2>/dev/null || echo inactive
  else cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
fi
[ "\$*" = "start --no-block link705-qft8-remove.service" ] && $seen
[ "\$*" = "stop qft8-bridge" ] && echo inactive > "$tmp/active"
[ "\$*" = "start qft8-bridge" ] && echo active > "$tmp/active"
exit 0
EOT
# rm notes every removal of a version directory or an unpacked copy, with the
# bridge's state at that moment, and does it.
# For remove it also notes whether the card was open, and it fails for a path
# that holds the text in $tmp/rm-fails, when that file exists.
cat > "$tmp/bin/rm" <<EOT
#!/bin/sh
case "\$*" in *qFT8-v*|*.cache*|*/staging/*|*/opt/qft8/current) echo "rm \$* card=\$(cat "$tmp/opts") bridge=\$(cat "$tmp/active" 2>/dev/null || echo inactive)" >> "$tmp/calls" ;; esac
if [ -e "$tmp/rm-fails" ]; then case "\$*" in *"\$(cat "$tmp/rm-fails")"*) echo "rm: cannot remove: Operation not permitted" >&2; exit 1 ;; esac; fi
exec /bin/rm "\$@"
EOT
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
# flock logs; descriptor 7 (this program's own lock) is "taken" when
# $tmp/fetch-busy exists, descriptor 8 (the radio lock) when $tmp/radio-busy does.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 7") [ -e "$tmp/fetch-busy" ] && exit 1 ;; *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) [ -e "$tmp/ro-fails" ] && exit 1; echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
cat > "$tmp/bin/df" <<EOT
#!/bin/sh
echo "df \$*" >> "$tmp/calls"
echo "Filesystem 1M-blocks Used Available Capacity Mounted"
echo "/dev/x 30000 100 \$(cat "$tmp/free" 2>/dev/null || echo 2000) 1% /"
EOT
# mv logs and does the move, to see how the current link is replaced.
printf '#!/bin/sh\necho "mv $*" >> "%s/calls"\nexec /bin/mv "$@"\n' "$tmp" > "$tmp/bin/mv"
# curl:
# - the header request (-fsSI) answers with $tmp/headers if it exists, else a
#   redirect to the tag v<$tmp/latest-v> (3.39 without it); it fails when
#   $tmp/offline exists or before try number $tmp/online-after.
# - the checksum list writes a line for the archive; fails when $tmp/sums-fails exists.
# - the archive download notes what was on the card when it started (at-download),
#   writes its -o file, fails when $tmp/dl-fails exists, sleeps when $tmp/dl-sleeps does.
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
# The size request (-fsSIL): $tmp/size-headers if it exists, else a redirect and
# an answer of 101000000 bytes; it fails when $tmp/size-fails exists.
if [ "\$1" = -fsSIL ]; then
  [ -e "$tmp/size-fails" ] && exit 22
  if [ -e "$tmp/size-headers" ]; then cat "$tmp/size-headers"; else
    printf 'HTTP/2 302\r\ncontent-length: 0\r\nlocation: https://release-assets.example/x\r\n\r\nHTTP/2 200\r\ncontent-type: application/octet-stream\r\nContent-Length: 101000000\r\n\r\n'; fi
  exit 0
fi
$seen
if [ "\$1" = -fsSI ]; then
  [ -e "$tmp/offline" ] && exit 6
  [ "\$(grep -c "^curl -fsSI " "$tmp/calls")" -lt "\$(cat "$tmp/online-after" 2>/dev/null || echo 1)" ] && exit 6
  if [ -e "$tmp/headers" ]; then cat "$tmp/headers"; else
    printf 'HTTP/2 302\r\nserver: github.com\r\nlocation: $rel/tag/v%s\r\n\r\n' "\$(cat "$tmp/latest-v" 2>/dev/null || echo 3.39)"; fi
  exit 0
fi
out=""; url=""; while [ \$# -gt 0 ]; do [ "\$1" = -o ] && out=\$2; url=\$1; shift; done
case "\$url" in *-SHA256SUMS.txt)
  [ -e "$tmp/sums-fails" ] && { echo "curl: (22) 404" >&2; exit 22; }
  echo "0000000000000000000000000000000000000000000000000000000000000000  \$(basename "\$url" -SHA256SUMS.txt)-linux-arm64.tar.gz" > "\$out"
  exit 0 ;;
esac
{ ls "$qroot"; echo --; ls -A "$cache" 2>/dev/null; echo --; ls -A "$staging" 2>/dev/null; } > "$tmp/at-download" 2>/dev/null
# The size file as the download found it, and its mode.
if [ -e "$run_dir/qft8-fetch.size" ]; then cat "$run_dir/qft8-fetch.size" > "$tmp/size-at-download"
  { stat -c %a "$run_dir/qft8-fetch.size" 2>/dev/null || stat -f %Lp "$run_dir/qft8-fetch.size"; } > "$tmp/size-mode"; fi
[ -e "$tmp/dl-sleeps" ] && { echo started > "$tmp/dl-started"; exec sleep 307; }
[ -e "$tmp/dl-fails" ] && { echo "curl: (22) 404" >&2; echo partial > "\$out"; exit 22; }
echo archive > "\$out"
EOT
# install-qft8 does what the real one does to the card: a version directory
# named after the archive with the program in qFT8/, and current pointed at
# that. Refuses (touching nothing) when $tmp/refuse exists. It notes the
# checksum file it was given.
cat > "$tmp/lib/install-qft8" <<EOT
#!/bin/sh
echo "install-qft8 \$*" >> "$tmp/calls"
echo "QFT8_ROOT=\$QFT8_ROOT" >> "$tmp/calls"
$seen
cp "\$2" "$tmp/sums-given" 2>/dev/null
[ -e "$tmp/refuse" ] && { echo "install-qft8: checksum does not match" >&2; exit 1; }
name=\$(basename "\$1" .tar.gz)
mkdir -p "\$QFT8_ROOT/\$name/qFT8"; echo program > "\$QFT8_ROOT/\$name/qFT8/qFT8"; chmod 0755 "\$QFT8_ROOT/\$name/qFT8/qFT8"
ln -sfn "\$QFT8_ROOT/\$name/qFT8" "\$QFT8_ROOT/current"
exit 0
EOT
# bridge-once notes where current pointed when it ran; it fails when
# $tmp/once-fails exists, and sleeps when $tmp/once-sleeps does.
cat > "$tmp/lib/bridge-once" <<EOT
#!/bin/sh
echo "bridge-once \$*" >> "$tmp/calls"
readlink "$cur" > "$tmp/once-saw"
$seen
[ -e "$tmp/once-sleeps" ] && { echo started > "$tmp/once-started"; exec sleep 308; }
[ -e "$tmp/once-fails" ] && { echo "bridge-once: the bridge did not come up" >&2; exit 1; }
mkdir -p "$(dirname "$pw")"; echo NEWPASS1 > "$pw"
EOT
# set-mode (standby, for remove) notes what the status said, and stops the
# bridge, unless $tmp/setmode-keeps-bridge exists; fails when $tmp/setmode-fails does.
cat > "$tmp/lib/set-mode" <<EOT
#!/bin/sh
echo "set-mode \$*" >> "$tmp/calls"
$seen
[ -e "$tmp/setmode-fails" ] && { echo "set-mode: another action is in progress; try again in a moment" >&2; exit 1; }
[ -e "$tmp/setmode-keeps-bridge" ] || echo inactive > "$tmp/active"
exit 0
EOT
# A stray qFT8: a process of the user qft8 runs while $tmp/stray exists.
# pkill -TERM ends it unless $tmp/stray-survives-term exists, pkill -KILL
# unless $tmp/stray-survives-kill does. id knows the user qft8. timeout runs
# its command; runuser and bridge-radio note their call.
printf '#!/bin/sh\ncase "$*" in "-u qft8") echo 999 ;; *) exit 1 ;; esac\n' > "$tmp/bin/id"
# With $tmp/stray-looks (a number), the stray goes after that many more looks.
cat > "$tmp/bin/pgrep" <<EOT
#!/bin/sh
[ "\$*" = "-u qft8" ] || exit 2
if [ -e "$tmp/stray-looks" ]; then
  n=\$(( \$(cat "$tmp/stray-looks") - 1 )); echo "\$n" > "$tmp/stray-looks"
  [ "\$n" -le 0 ] && rm -f "$tmp/stray" "$tmp/stray-looks"
fi
[ -e "$tmp/stray" ]
EOT
cat > "$tmp/bin/pkill" <<EOT
#!/bin/sh
echo "pkill \$*" >> "$tmp/calls"
case "\$*" in
  "-TERM -u qft8") [ -e "$tmp/stray-survives-term" ] || rm -f "$tmp/stray" ;;
  "-KILL -u qft8") if [ -e "$tmp/stray-slow" ]; then echo 3 > "$tmp/stray-looks"; else [ -e "$tmp/stray-survives-kill" ] || rm -f "$tmp/stray"; fi ;;
esac
exit 0
EOT
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$tmp/bin/timeout"
printf '#!/bin/sh\necho "runuser $*" >> "%s/calls"\nshift 3\nexec "$@"\n' "$tmp" > "$tmp/bin/runuser"
printf '#!/bin/sh\necho "bridge-radio $* $QFT8_CAT_DEVICE $QFT8_CAT_BAUD $QFT8_RX_COMMAND" >> "%s/calls"\n' "$tmp" > "$tmp/lib/bridge-radio"
chmod 0755 "$tmp/bin/"* "$tmp/lib/install-qft8" "$tmp/lib/bridge-once" "$tmp/lib/set-mode" "$tmp/lib/bridge-radio"
export QFT8_ONLINE_PAUSE=0 QFT8_STRAY_WAIT=1
unset QFT8_ONLINE_TRIES
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib"

reset() {
  rm -rf "$run_dir" "$root" "$tmp/calls" "$tmp/seen" "$tmp/free" "$tmp/offline" "$tmp/dl-fails" "$tmp/dl-sleeps" \
    "$tmp/dl-started" "$tmp/refuse" "$tmp/once-fails" "$tmp/fetch-busy" "$tmp/radio-busy" "$tmp/ro-fails" \
    "$tmp/online-after" "$tmp/once-sleeps" "$tmp/once-started" "$tmp/once-saw" "$tmp/headers" "$tmp/latest-v" \
    "$tmp/sums-fails" "$tmp/sums-given" "$tmp/at-download" "$tmp/active" "$tmp/size-headers" "$tmp/size-fails" \
    "$tmp/size-at-download" "$tmp/size-mode" "$tmp/rm-fails" "$tmp/setmode-fails" "$tmp/setmode-keeps-bridge" "$tmp/outside" \
    "$tmp/stray" "$tmp/stray-survives-term" "$tmp/stray-survives-kill" "$tmp"/active.* "$tmp/stray-slow" "$tmp/stray-looks"
  : > "$tmp/calls"; : > "$tmp/seen"; echo ro > "$tmp/opts"
  mkdir -p "$pins" "$root/var/lib" "$qroot"
  echo 3.39 > "$pins/qft8.version"
  echo "0cdd27249e9758b651e0bd6401320d03d3f0dcda699bba1b166943a1182f8bed  $file" > "$pins/qft8.sha256"
}
# have <version>: a version directory as install-qft8 makes it, and the copy
# qFT8 unpacks of itself at its first start.
have() {
  mkdir -p "$qroot/qFT8-v$1-linux-arm64/qFT8" "$cache/v$1-0123456789abcdef-aarch64"
  echo program > "$qroot/qFT8-v$1-linux-arm64/qFT8/qFT8"; chmod 0755 "$qroot/qFT8-v$1-linux-arm64/qFT8/qFT8"
  : > "$cache/v$1-0123456789abcdef-aarch64/.extracted_ok"
}
# use <version>: that version is the one in use, with its password file.
use() { ln -sfn "$qroot/qFT8-v$1-linux-arm64/qFT8" "$cur"; mkdir -p "$(dirname "$pw")"; echo x > "$pw"; }
versions() { (cd "$qroot" && ls -d qFT8-v* 2>/dev/null | tr '\n' ' '); }
# Nothing of qFT8 is removed while the bridge runs.
none_under_bridge() { ! grep -q '^rm .* bridge=active$' "$tmp/calls" || fail "$1: removed under a running bridge: $(grep '^rm ' "$tmp/calls")"; }
ro_advice="and the card could not be made read-only again (a reboot puts that right)"
# Calls that matter, in order.
calls() { grep -E '^(curl|install-qft8|bridge-once|set-mode|mount|pkill|runuser|bridge-radio|flock (-n 7|-w 120 8|-n 8)|systemctl (stop|start) qft8-bridge)' "$tmp/calls" | tr '\n' '|'; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
status_is() { [ "$(cat "$status" 2>/dev/null)" = "$1" ]; }
staging_empty() { [ -z "$(ls -A "$staging" 2>/dev/null)" ]; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
only_latest_asked() { [ -z "$(grep '^curl' "$tmp/calls" | grep -v -x -F "$head_call")" ]; }

# --- check ---

reset
run check; rc=$?
[ "$rc" -eq 0 ] || fail "check: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = 3.39 ] || fail "check: printed '$(cat "$tmp/out")'"
[ "$(cat "$latest")" = 3.39 ] || fail "check: file holds '$(cat "$latest")'"
[ "$(wc -l < "$latest" | tr -d ' ')" = 1 ] || fail "check: file is not one line"
[ "$(mode "$latest")" = 644 ] || fail "check: file has mode $(mode "$latest")"
[ "$(grep '^curl' "$tmp/calls")" = "$head_call" ] || fail "check: curl calls: $(grep '^curl' "$tmp/calls")"
grep -q -E '^(mount|flock|systemctl)' "$tmp/calls" && fail "check: took a lock or opened the card: $(calls)"
ls "$run_dir" | grep -q 'qft8-latest\.' && fail "check: a temporary file was left: $(ls "$run_dir")"
ok "check: the version from the location header, saved as one line (0644), printed; only releases/latest asked; no lock, no card"

reset
printf 'HTTP/2 302\r\nLocation: %s/tag/v3.40.1\r\n\r\n' "$rel" > "$tmp/headers"
run check || fail "check, Location: exit $?"
[ "$(cat "$latest")" = 3.40.1 ] || fail "check, Location: file holds '$(cat "$latest")'"
printf 'HTTP/1.1 301\nLOCATION: %s/tag/v1\nHTTP/2 302\nlocation: %s/tag/v3.41\r\n' "$rel" "$rel" > "$tmp/headers"
run check || fail "check, two headers: exit $?"
[ "$(cat "$tmp/out")" = 3.41 ] || fail "check, two headers: printed '$(cat "$tmp/out")'"
ok "check: the header in any case, with or without a carriage return; the last location header counts"

for loc in "https://github.com/someone/qFT8/releases/tag/v3.40" "$rel/tag/v3.39; rm -rf /" "$rel/tag/v3.39/../x" \
  "$rel/tag/latest" "$rel/tag/v1.2.3.4.5" "$rel/tag/v3.12345" "$rel/tag/v3.39 " "$rel/tag/3.39" \
  "http://github.com/lquesada/qFT8/releases/tag/v3.39" "$rel/tag/v3.39x" "$rel/tag/v" ; do
  reset; mkdir -p "$run_dir"; echo 3.38 > "$latest"
  printf 'HTTP/2 302\r\nlocation: %s\r\n\r\n' "$loc" > "$tmp/headers"
  run check; rc=$?
  [ "$rc" -eq 1 ] || fail "check '$loc': exit $rc"
  [ -f "$latest" ] && [ ! -s "$latest" ] || fail "check '$loc': file holds '$(cat "$latest")'"
  [ "$(cat "$tmp/err")" = "qft8-fetch: the latest qFT8 version could not be looked up: is there internet?" ] || fail "check '$loc': said '$(cat "$tmp/err")'"
  [ ! -s "$tmp/out" ] || fail "check '$loc': printed '$(cat "$tmp/out")'"
  only_latest_asked || fail "check '$loc': asked for $(grep '^curl' "$tmp/calls")"
done
reset; printf 'HTTP/2 200\r\ncontent-type: text/html\r\n\r\n' > "$tmp/headers"
run check; [ $? -eq 1 ] && [ ! -s "$latest" ] || fail "check, no header: not exit 1 with an empty file"
reset; : > "$tmp/offline"
run check; [ $? -eq 1 ] && [ -f "$latest" ] && [ ! -s "$latest" ] || fail "check, curl fails: not exit 1 with an empty file"
only_latest_asked || fail "check, curl fails: asked for $(grep '^curl' "$tmp/calls")"
ok "check: another repository, a tag that is not a version (a command, a path, latest, 5 groups, a 5-digit group), no header, curl failing: empty file, exit 1, the message; nothing else asked"

# --- run ---

reset
run run; rc=$?
[ "$rc" -eq 0 ] || fail "fetch: exit $rc: $(cat "$tmp/err")"
want="flock -n 7|$head_call|mount -o remount,rw /|flock -w 120 8|$(size_call 3.39)|$(dl 3.39)|install-qft8 $staging/$file $pins/qft8.sha256|bridge-once |mount -o remount,ro /|"
[ "$(calls)" = "$want" ] || fail "fetch: calls were: $(calls)"
grep -qx "QFT8_ROOT=$qroot" "$tmp/calls" || fail "fetch: install-qft8 did not get QFT8_ROOT: $(cat "$tmp/calls")"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "downloading downloading checking installing " ] || fail "fetch: statuses seen: $(tr '\n' ' ' < "$tmp/seen")"
status_is done || fail "fetch: status is '$(cat "$status")'"
[ "$(cat "$latest")" = 3.39 ] || fail "fetch: the latest version was not saved: '$(cat "$latest")'"
staging_empty || fail "fetch: staging not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "fetch: card left writable"
grep -q -E '^systemctl (stop|start)' "$tmp/calls" && fail "fetch: the bridge was touched: $(calls)"
ls "$run_dir" | grep -q 'status\.' && fail "fetch: a temporary status file was left"
ok "fetch, nothing installed, latest is the tested version: look up, open, radio lock, download, install-qft8 with the shipped checksum, bridge-once, close; ends done"

reset; echo 3.40 > "$tmp/latest-v"
run run || fail "newer: exit $?: $(cat "$tmp/err")"
want="flock -n 7|$head_call|mount -o remount,rw /|$(sums_call 3.40)|flock -w 120 8|$(size_call 3.40)|$(dl 3.40)|install-qft8 $staging/qFT8-v3.40-linux-arm64.tar.gz $staging/qFT8-v3.40-SHA256SUMS.txt|bridge-once |mount -o remount,ro /|"
[ "$(calls)" = "$want" ] || fail "newer: calls were: $(calls)"
grep -q 'qFT8-v3.40-linux-arm64.tar.gz$' "$tmp/sums-given" || fail "newer: install-qft8 was not given the release's list: $(cat "$tmp/sums-given")"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "downloading downloading downloading checking installing " ] || fail "newer: statuses seen: $(tr '\n' ' ' < "$tmp/seen")"
status_is done || fail "newer: status '$(cat "$status")'"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.40-linux-arm64/qFT8" ] || fail "newer: current -> $(readlink "$cur")"
staging_empty || fail "newer: staging (with the list) not empty"
ok "fetch of a version other than the tested one: its release's checksum list is downloaded first, with retries, before the radio lock and the archive, and given to install-qft8"

reset; have 3.38; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"; : > "$tmp/sums-fails"; echo active > "$tmp/active"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "no list: exit $rc"
status_is "failed: the checksum list of qFT8 3.40 could not be downloaded" || fail "no list: status '$(cat "$status")'"
grep -q -E '^(install-qft8|bridge-once)' "$tmp/calls" && fail "no list: installed: $(calls)"
grep -q -E '^systemctl (stop|start) qft8-bridge|^flock -w 120 8' "$tmp/calls" && fail "no list: the radio lock or the bridge was touched: $(calls)"
grep -q -F "$(dl 3.40)" "$tmp/calls" && fail "no list: the archive was downloaded"
[ "$(versions)" = "qFT8-v3.38-linux-arm64 qFT8-v3.39-linux-arm64 " ] || fail "no list: versions removed: $(versions)"
staging_empty || fail "no list: staging not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "no list: card left writable"
ok "a checksum list that cannot be downloaded: failed with its line before the bridge is touched; no archive, nothing removed, nothing installed, staging empty, card closed"

for v in "3.39; rm" "../x" "" "3.39 x"; do
  reset; printf '%s\n' "$v" > "$pins/qft8.version"
  run run || fail "pin '$v': exit $?: $(cat "$tmp/err")"
  grep -q -x -F "$(sums_call 3.39)" "$tmp/calls" || fail "pin '$v': the release's list was not used: $(calls)"
done
reset; rm "$pins/qft8.version"
run run || fail "no pin: exit $?"
grep -q -x -F "$(sums_call 3.39)" "$tmp/calls" || fail "no pin: the release's list was not used: $(calls)"
ok "a tested version that is missing or not a version: the release's own list is used"

reset; have 3.39; use 3.39; echo active > "$tmp/active"
run run || fail "up to date: exit $?"
status_is done || fail "up to date: status '$(cat "$status")'"
[ "$(calls)" = "flock -n 7|$head_call|" ] || fail "up to date: did something: $(calls)"
grep -q -E '^(mount|systemctl (stop|start))' "$tmp/calls" && fail "up to date: card or bridge touched: $(calls)"
ok "installed and up to date: done, no download, no mount, the bridge not touched"

# The update: 3.38 (older still), 3.39 in use, 3.40 the latest.
reset; have 3.38; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"; echo active > "$tmp/active"
mkdir -p "$cache/other-dir" "$cache/vx-1"
run run || fail "update: exit $?: $(cat "$tmp/err")"
want="flock -n 7|$head_call|mount -o remount,rw /|$(sums_call 3.40)|flock -w 120 8|systemctl stop qft8-bridge|$(size_call 3.40)|$(dl 3.40)|install-qft8 $staging/qFT8-v3.40-linux-arm64.tar.gz $staging/qFT8-v3.40-SHA256SUMS.txt|bridge-once |mount -o remount,ro /|systemctl start qft8-bridge|"
[ "$(calls)" = "$want" ] || fail "update: calls were: $(calls)"
[ "$(tr '\n' ' ' < "$tmp/at-download")" = "current qFT8-v3.39-linux-arm64 -- other-dir v3.39-0123456789abcdef-aarch64 vx-1 -- qFT8-v3.40-SHA256SUMS.txt " ] || fail "update: at the download the card held: $(tr '\n' ' ' < "$tmp/at-download")"
[ "$(versions)" = "qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64 " ] || fail "update: versions left: $(versions)"
[ "$(grep -c '^rm .* bridge=inactive$' "$tmp/calls")" -eq 2 ] || fail "update: removals: $(grep '^rm ' "$tmp/calls")"
none_under_bridge update
[ "$(grep -n '^rm .*qFT8-v3.38' "$tmp/calls" | cut -d: -f1)" -gt "$(grep -n -x 'systemctl stop qft8-bridge' "$tmp/calls" | cut -d: -f1)" ] || fail "update: 3.38 removed before the bridge was stopped"
[ "$(cat "$tmp/once-saw")" = "$qroot/qFT8-v3.40-linux-arm64/qFT8" ] || fail "update: bridge-once ran with current -> $(cat "$tmp/once-saw")"
grep -q -- '--new-password' "$tmp/calls" && fail "update: bridge-once was asked for a new password"
status_is done || fail "update: status '$(cat "$status")'"
[ "$(cat "$pw")" = NEWPASS1 ] || fail "update: the password file"
grep -q -E '^systemctl (enable|disable)' "$tmp/calls" && fail "update: a unit was enabled or disabled: $(calls)"
ok "update with the bridge running: an older version and its unpacked copy go after the bridge is stopped and before the download (other names stay); bridge stopped, install, first run (no new password), card closed, bridge started; two versions left"

reset; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"
run run || fail "update, bridge off: exit $?: $(cat "$tmp/err")"
grep -q -E '^systemctl (stop|start) qft8-bridge' "$tmp/calls" && fail "update, bridge off: the bridge was stopped or started: $(calls)"
grep -q '^systemctl is-active qft8-bridge' "$tmp/calls" || fail "update, bridge off: the bridge was not asked"
status_is done || fail "update, bridge off: status '$(cat "$status")'"
ok "update with the bridge off: it stays off"

for what in "install refused:refuse:qFT8-v3.40-linux-arm64.tar.gz was refused: the checksum does not match, or it is not a qFT8 archive" \
  "first run fails:once-fails:the first run of the bridge failed"; do
  label=${what%%:*}; rest=${what#*:}; flag=${rest%%:*}; why=${rest#*:}
  reset; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"; echo active > "$tmp/active"; : > "$tmp/$flag"
  run run; rc=$?
  [ "$rc" -eq 1 ] || fail "$label: exit $rc"
  status_is "failed: qFT8 3.40 could not be installed ($why); the card still has 3.39" || fail "$label: status '$(cat "$status")'"
  [ "$(readlink "$cur")" = "$qroot/qFT8-v3.39-linux-arm64/qFT8" ] || fail "$label: current -> $(readlink "$cur")"
  [ "$(versions)" = "qFT8-v3.39-linux-arm64 " ] || fail "$label: versions left: $(versions)"
  [ "$(calls | grep -o 'systemctl start qft8-bridge|' )" = "systemctl start qft8-bridge|" ] || fail "$label: bridge not started again: $(calls)"
  [ "$(cat "$tmp/opts")" = ro ] || fail "$label: card left writable"
  staging_empty || fail "$label: staging not empty"
  [ -d "$cache/v3.39-0123456789abcdef-aarch64" ] || fail "$label: the unpacked copy in use was removed"
  none_under_bridge "$label"
done
ok "install refused, or first run fails, with a version in use: current back on it, the new directory gone, the bridge started again, the status names both versions"

reset; echo 3.40 > "$tmp/latest-v"; : > "$tmp/once-fails"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "first install, first run fails: exit $rc"
status_is "failed: the first run of the bridge failed" || fail "first install, first run fails: status '$(cat "$status")'"
ok "with no earlier version a failure is said as before"

for what in "download fails:dl-fails" "checksum refused:refuse" "first run fails:once-fails"; do
  reset; : > "$tmp/${what#*:}"
  run run; rc=$?
  [ "$rc" -eq 1 ] || fail "${what%%:*}: exit $rc"
  case "$(cat "$status")" in 'failed: '?*) ;; *) fail "${what%%:*}: status '$(cat "$status")'" ;; esac
  staging_empty || fail "${what%%:*}: staging not empty"
  [ "$(cat "$tmp/opts")" = ro ] || fail "${what%%:*}: card left writable"
  grep -q 'remount,ro' "$tmp/calls" || fail "${what%%:*}: card not closed"
done
ok "download fails, checksum refused, first run fails: exit 1, status 'failed: ...', staging empty, card closed"

for what in "download fails:dl-fails" "too little space:free"; do
  reset; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"; echo active > "$tmp/active"
  if [ "${what#*:}" = free ]; then echo 300 > "$tmp/free"; else : > "$tmp/dl-fails"; fi
  run run; rc=$?
  [ "$rc" -eq 1 ] || fail "${what%%:*}, bridge running: exit $rc"
  [ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "${what%%:*}, bridge running: not started again once: $(calls)"
  [ "$(cat "$tmp/active")" = active ] || fail "${what%%:*}, bridge running: left stopped"
  [ "$(readlink "$cur")" = "$qroot/qFT8-v3.39-linux-arm64/qFT8" ] || fail "${what%%:*}, bridge running: current -> $(readlink "$cur")"
done
ok "a failure after the bridge was stopped (download, space) starts it again; current unchanged"

reset; mkdir -p "$qroot/elsewhere/qFT8" "$(dirname "$pw")"; echo p > "$qroot/elsewhere/qFT8/qFT8"; chmod 0755 "$qroot/elsewhere/qFT8/qFT8"
ln -sfn "$qroot/elsewhere/qFT8" "$cur"; echo x > "$pw"; echo 3.40 > "$tmp/latest-v"; : > "$tmp/once-fails"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "unknown version, first run fails: exit $rc"
status_is "failed: qFT8 3.40 could not be installed (the first run of the bridge failed); the card still has the version it had" || fail "unknown version: status '$(cat "$status")'"
[ "$(readlink "$cur")" = "$qroot/elsewhere/qFT8" ] || fail "unknown version: current -> $(readlink "$cur")"
[ ! -e "$qroot/qFT8-v3.40-linux-arm64" ] || fail "unknown version: the new directory is left"
ok "a failed update from an installed version of unknown number goes back to where current pointed, and says 'the version it had'"

reset; : > "$tmp/offline"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "offline: exit $rc"
status_is "$no_net" || fail "offline: status '$(cat "$status")'"
[ "$(grep -c -x -F "$head_call" "$tmp/calls")" -eq 3 ] || fail "offline: tries: $(grep -c '^curl -fsSI ' "$tmp/calls")"
grep -q -E '^(curl -fsSL|mount)' "$tmp/calls" && fail "offline: downloaded or opened the card: $(calls)"
grep -q waiting "$tmp/seen" "$status" && fail "offline: said waiting"
[ -f "$latest" ] && [ ! -s "$latest" ] || fail "offline: the latest file is not empty"
ok "no internet: three tries, then failed with its line, never waiting; the card never opened"

reset; : > "$tmp/offline"
QFT8_ONLINE_TRIES=4 run run
[ "$(grep -c '^curl -fsSI ' "$tmp/calls")" -eq 4 ] || fail "four tries: $(grep -c '^curl -fsSI ' "$tmp/calls")"
reset; echo 3 > "$tmp/online-after"
run run || fail "online on the third try: exit $?"
[ "$(grep -c '^curl -fsSI ' "$tmp/calls")" -eq 3 ] || fail "third try: tries: $(grep -c '^curl -fsSI ' "$tmp/calls")"
status_is done || fail "third try: status '$(cat "$status")'"
ok "QFT8_ONLINE_TRIES is honoured; an answer on the third try goes on to the end"

reset; echo 300 > "$tmp/free"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "space: exit $rc"
case "$(cat "$status")" in 'failed: '*space*) ;; *) fail "space: status '$(cat "$status")'" ;; esac
grep -q '^curl -fsSL' "$tmp/calls" && fail "space: went on: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "space: card left writable"
grep -q "df -Pm $root/var/lib" "$tmp/calls" || fail "space: df call: $(grep '^df' "$tmp/calls")"
ok "too little space (300 MB): failed with 'space', no download"

reset; have 3.38; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"
mv "$cache" "$tmp/elsewhere-cache"; ln -s "$tmp/elsewhere-cache" "$cache"
run run || fail "cache link: exit $?: $(cat "$tmp/err")"
[ -d "$tmp/elsewhere-cache/v3.38-0123456789abcdef-aarch64" ] || fail "cache link: removed through the link"
rm -rf "$cache" "$tmp/elsewhere-cache"
reset; have 3.38; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"
c=$(dirname "$cache"); mv "$c" "$tmp/elsewhere-cache"; ln -s "$tmp/elsewhere-cache" "$c"
run run || fail ".cache link: exit $?: $(cat "$tmp/err")"
[ -d "$tmp/elsewhere-cache/qft8/v3.38-0123456789abcdef-aarch64" ] || fail ".cache link: removed through the link"
[ "$(versions)" = "qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64 " ] || fail ".cache link: versions left: $(versions)"
rm -rf "$c" "$tmp/elsewhere-cache"
ok "when .cache or .cache/qft8 is a symbolic link, no unpacked copy is removed there (version directories still are)"

reset; mkdir -p "$staging" "$qroot/x.new/inner"; echo half > "$staging/$file"; echo half > "$staging/.hidden"
run run || fail "leftovers: exit $?: $(cat "$tmp/err")"
[ "$(tr '\n' ' ' < "$tmp/at-download")" = "-- -- " ] || fail "leftovers: at the download the card held: $(tr '\n' ' ' < "$tmp/at-download")"
ok "leftovers: a half-written archive and x.new are gone before the download"

reset; mkdir -p "$staging" "$qroot/x.new"; echo half > "$staging/$file"; echo 300 > "$tmp/free"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "space after sweep: exit $rc"
staging_empty || fail "space after sweep: staging not swept"
[ ! -e "$qroot/x.new" ] || fail "space after sweep: x.new not swept"
ok "leftovers are swept before the space check"

reset; have 3.39; ln -sfn "$qroot/elsewhere/qFT8" "$cur"; have 3.38; echo 3.40 > "$tmp/latest-v"
run run || fail "unknown in use: exit $?: $(cat "$tmp/err")"
[ "$(versions)" = "qFT8-v3.38-linux-arm64 qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64 " ] || fail "unknown in use: versions left: $(versions)"
[ -d "$cache/v3.38-0123456789abcdef-aarch64" ] || fail "unknown in use: an unpacked copy was removed"
ok "with the version in use unknown, no version directory and no unpacked copy is removed"

reset; : > "$tmp/fetch-busy"
run run; rc=$?
[ "$rc" -eq 0 ] || fail "started twice: exit $rc"
grep -q '^curl' "$tmp/calls" && fail "started twice: curl was called"
ok "started twice: the second run exits 0 without curl"

reset
run start || fail "start: exit $?"
[ "$(cat "$tmp/calls")" = "systemctl start --no-block link705-qft8-fetch.service" ] || fail "start: calls: $(cat "$tmp/calls")"
run bogus; [ $? -eq 2 ] || fail "bad word: not exit 2"
run; [ $? -eq 2 ] || fail "no word: not exit 2"
run check extra; [ $? -eq 2 ] || fail "two words: not exit 2"
ok "start: systemctl start --no-block, nothing else; bad word, no word, two words: exit 2"

reset; : > "$tmp/radio-busy"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "radio busy: exit $rc"
case "$(cat "$status")" in 'failed: '*another*) ;; *) fail "radio busy: status '$(cat "$status")'" ;; esac
grep -q -E '^(bridge-once|install-qft8)' "$tmp/calls" && fail "radio busy: went on"
staging_empty || fail "radio busy: staging not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "radio busy: card left writable"
ok "radio lock taken: failed, nothing installed, card closed"

reset; : > "$tmp/ro-fails"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "close fails: exit $rc"
status_is "failed: the card could not be made read-only again (a reboot puts that right)" || fail "close fails: status '$(cat "$status")'"
reset; : > "$tmp/ro-fails"; : > "$tmp/dl-fails"
run run
status_is "failed: the download of $file failed; $ro_advice" || fail "close fails after a failure: status '$(cat "$status")'"
ok "card cannot be made read-only again: said with advice, and after another failure its reason is kept first"

reset; : > "$tmp/dl-sleeps"
bash "$script" run >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -e "$tmp/dl-started" ] && break; sleep 0.2; done
[ -e "$tmp/dl-started" ] || fail "TERM: download never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM: exit 0"
status_is "failed: interrupted" || fail "TERM: status '$(cat "$status")'"
staging_empty || fail "TERM: staging not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "TERM: card left writable"
[ "$(grep -c 'remount,ro' "$tmp/calls")" -eq 1 ] || fail "TERM: card closed more than once"
[ "$(cat "$tmp/size-at-download" 2>/dev/null)" = 101000000 ] || fail "TERM: the size file was not there at the download"
[ ! -e "$run_dir/qft8-fetch.size" ] || fail "TERM: the size file is left"
sleep 0.3; pgrep -f "sleep 307" >/dev/null && { pkill -f "sleep 307"; fail "TERM: curl still alive"; }
ok "TERM during the download: failed: interrupted, staging empty, card read-only, curl ended"

reset; : > "$tmp/offline"
QFT8_ONLINE_PAUSE=307 bash "$script" run >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ "$(grep -c '^curl -fsSI ' "$tmp/calls")" -ge 1 ] && break; sleep 0.2; done
sleep 0.5
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM in the pause: exit 0"
status_is "failed: interrupted" || fail "TERM in the pause: status '$(cat "$status")'"
sleep 0.3; pgrep -f "sleep 307" >/dev/null && { pkill -f "sleep 307"; fail "TERM in the pause: sleep still alive"; }
ok "TERM during the pause between lookups: ends at once, failed: interrupted"

reset; have 3.39; use 3.39; echo 3.40 > "$tmp/latest-v"; echo active > "$tmp/active"; : > "$tmp/once-sleeps"
bash "$script" run >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -e "$tmp/once-started" ] && break; sleep 0.2; done
[ -e "$tmp/once-started" ] || fail "TERM in bridge-once: it never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM in bridge-once: exit 0"
status_is "failed: qFT8 3.40 could not be installed (interrupted); the card still has 3.39" || fail "TERM in bridge-once: status '$(cat "$status")'"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.39-linux-arm64/qFT8" ] || fail "TERM in bridge-once: current -> $(readlink "$cur")"
[ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "TERM in bridge-once: bridge not started again exactly once: $(calls)"
[ "$(grep -n 'remount,ro' "$tmp/calls" | cut -d: -f1)" -lt "$(grep -n -x 'systemctl start qft8-bridge' "$tmp/calls" | cut -d: -f1)" ] || fail "TERM in bridge-once: the bridge started before the card was closed: $(calls)"
staging_empty || fail "TERM in bridge-once: staging not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "TERM in bridge-once: card left writable"
sleep 0.3; pgrep -f "sleep 308" >/dev/null && { pkill -f "sleep 308"; fail "TERM in bridge-once: bridge-once still alive"; }
none_under_bridge "TERM in bridge-once"
ok "TERM during the update's first run, bridge running: bridge-once ended, current back on 3.39, card closed, then the bridge started again"

reset; mkdir -p "$(dirname "$prog")"; echo p > "$prog"; chmod 0755 "$prog"
run run || fail "first run only: exit $?: $(cat "$tmp/err")"
want="flock -n 7|mount -o remount,rw /|flock -w 120 8|bridge-once |mount -o remount,ro /|"
[ "$(calls)" = "$want" ] || fail "first run only: calls were: $(calls)"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "installing " ] || fail "first run only: statuses seen: $(tr '\n' ' ' < "$tmp/seen")"
status_is done || fail "first run only: status '$(cat "$status")'"
ok "program installed but no password file: no lookup, no download, only the first run (installing), then done"

reset; mkdir -p "$(dirname "$prog")"; echo p > "$prog"; chmod 0755 "$prog"; mkdir -p "$(dirname "$pw")"; echo active > "$tmp/active"
rm -f "$pw"
run run || fail "first run only, bridge running: exit $?: $(cat "$tmp/err")"
want="flock -n 7|mount -o remount,rw /|flock -w 120 8|systemctl stop qft8-bridge|bridge-once |mount -o remount,ro /|systemctl start qft8-bridge|"
[ "$(calls)" = "$want" ] || fail "first run only, bridge running: calls were: $(calls)"
status_is done || fail "first run only, bridge running: status '$(cat "$status")'"
ok "program installed but no password file, bridge running: the bridge is stopped for the first run and started again"

# A power cut during an update's first run: 3.40 in use and the latest, its
# password file there, but no unpacked copy of it: only the first run is done.
reset; have 3.39; have 3.40; use 3.40; echo 3.40 > "$tmp/latest-v"; echo active > "$tmp/active"
rm -f "$cache/v3.40-0123456789abcdef-aarch64/.extracted_ok"
run run || fail "not unpacked: exit $?: $(cat "$tmp/err")"
want="flock -n 7|mount -o remount,rw /|flock -w 120 8|systemctl stop qft8-bridge|bridge-once |mount -o remount,ro /|systemctl start qft8-bridge|"
[ "$(calls)" = "$want" ] || fail "not unpacked: calls were: $(calls)"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "installing " ] || fail "not unpacked: statuses seen: $(tr '\n' ' ' < "$tmp/seen")"
status_is done || fail "not unpacked: status '$(cat "$status")'"
[ "$(versions)" = "qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64 " ] || fail "not unpacked: versions changed: $(versions)"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.40-linux-arm64/qFT8" ] || fail "not unpacked: current -> $(readlink "$cur")"
grep -q -- '--new-password' "$tmp/calls" && fail "not unpacked: a new password was asked for"
[ "$(cat "$tmp/opts")" = ro ] || fail "not unpacked: card left writable"
reset; have 3.40; use 3.40; echo 3.40 > "$tmp/latest-v"
rm -f "$cache/v3.40-0123456789abcdef-aarch64/.extracted_ok"; mkdir -p "$cache/v3.4-0123456789abcdef-aarch64"; : > "$cache/v3.4-0123456789abcdef-aarch64/.extracted_ok"
run run || fail "not unpacked, bridge off: exit $?: $(cat "$tmp/err")"
want="flock -n 7|mount -o remount,rw /|flock -w 120 8|bridge-once |mount -o remount,ro /|"
[ "$(calls)" = "$want" ] || fail "not unpacked, bridge off: calls were: $(calls)"
reset; have 3.40; use 3.40; echo 3.40 > "$tmp/latest-v"; : > "$tmp/once-fails"
rm -f "$cache/v3.40-0123456789abcdef-aarch64/.extracted_ok"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "not unpacked, first run fails: exit $rc"
status_is "failed: the first run of the bridge failed" || fail "not unpacked, first run fails: status '$(cat "$status")'"
[ "$(versions)" = "qFT8-v3.40-linux-arm64 " ] || fail "not unpacked, first run fails: versions changed: $(versions)"
ok "the version in use installed but never unpacked (a power cut in its first run): no lookup, only the first run, the bridge stopped and started again if it ran; another version's copy (3.4) does not count"

reset; have 3.39; have 3.40; use 3.40; : > "$tmp/offline"
rm -f "$cache/v3.40-0123456789abcdef-aarch64/.extracted_ok"
run run || fail "not unpacked, offline: exit $?: $(cat "$tmp/err")"
status_is done || fail "not unpacked, offline: status '$(cat "$status")'"
grep -q '^curl' "$tmp/calls" && fail "not unpacked, offline: the network was used: $(calls)"
grep -q -x 'bridge-once ' "$tmp/calls" || fail "not unpacked, offline: no first run"
reset; have 3.39; use 3.39; echo 3.41 > "$tmp/latest-v"
rm -f "$cache/v3.39-0123456789abcdef-aarch64/.extracted_ok"
run run || fail "not unpacked, newer on offer: exit $?: $(cat "$tmp/err")"
[ "$(calls)" = "flock -n 7|mount -o remount,rw /|flock -w 120 8|bridge-once |mount -o remount,ro /|" ] || fail "not unpacked, newer on offer: calls were: $(calls)"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.39-linux-arm64/qFT8" ] && [ "$(versions)" = "qFT8-v3.39-linux-arm64 " ] || fail "not unpacked, newer on offer: it became an update"
reset; mkdir -p "$qroot/elsewhere/qFT8" "$(dirname "$pw")"; echo p > "$qroot/elsewhere/qFT8/qFT8"; chmod 0755 "$qroot/elsewhere/qFT8/qFT8"
ln -sfn "$qroot/elsewhere/qFT8" "$cur"; echo x > "$pw"
run run || fail "version unknown: exit $?: $(cat "$tmp/err")"
grep -q -x -F "$head_call" "$tmp/calls" || fail "version unknown: the lookup was skipped: $(calls)"
ok "Finish installing needs no internet (done with curl failing) and never becomes an update (a newer release on offer: only the first run of the version in use); with the version in use unknown, the run goes on as before"

reset; mkdir -p "$(dirname "$prog")"; echo p > "$prog"
run run || fail "not executable: exit $?"
grep -q '^curl -fsSL' "$tmp/calls" || fail "not executable: no download"
ok "a program that is not executable, without a password file: the fetch goes ahead"

# --- back ---

reset; have 3.39; have 3.40; use 3.40; echo active > "$tmp/active"
mkdir -p "$run_dir"; echo "failed: an old reason" > "$status"
run back; rc=$?
[ "$rc" -eq 0 ] || fail "back: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = 3.39 ] || fail "back: printed '$(cat "$tmp/out")'"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.39-linux-arm64/qFT8" ] || fail "back: current -> $(readlink "$cur")"
[ "$(cat "$tmp/once-saw")" = "$qroot/qFT8-v3.39-linux-arm64/qFT8" ] || fail "back: bridge-once ran with current -> $(cat "$tmp/once-saw")"
want="flock -n 7|flock -n 8|mount -o remount,rw /|systemctl stop qft8-bridge|bridge-once |mount -o remount,ro /|systemctl start qft8-bridge|"
[ "$(calls)" = "$want" ] || fail "back: calls were: $(calls)"
grep -q -E "^mv -[Th] $qroot/current.new $cur\$" "$tmp/calls" || fail "back: current was not replaced by a rename: $(grep '^mv' "$tmp/calls")"
[ "$(versions)" = "qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64 " ] || fail "back: versions left: $(versions)"
[ -d "$cache/v3.40-0123456789abcdef-aarch64" ] && [ -d "$cache/v3.39-0123456789abcdef-aarch64" ] || fail "back: an unpacked copy was removed"
[ ! -e "$qroot/current.new" ] || fail "back: current.new left"
[ "$(cat "$tmp/opts")" = ro ] || fail "back: card left writable"
status_is done || fail "back: status '$(cat "$status")'"
ok "back: the bridge stopped, current renamed onto the earlier version, the first run, the card closed, the bridge started; prints 3.39; nothing removed; the status is done"

reset; have 3.39; have 3.40; use 3.39
run back || fail "back again: exit $?"
[ "$(cat "$tmp/out")" = 3.40 ] || fail "back again: printed '$(cat "$tmp/out")'"
grep -q -E '^systemctl (stop|start) qft8-bridge' "$tmp/calls" && fail "back, bridge off: the bridge was stopped or started: $(calls)"
ok "back from the earlier version goes to the other one; a bridge that is off stays off"

reset; have 3.40; use 3.40
mkdir -p "$qroot/qFT8-v3.39-linux-arm64/qFT8"                                  # no executable
mkdir -p "$qroot/qFT8-v3.38-linux-arm64/a" "$qroot/qFT8-v3.38-linux-arm64/b"    # two executables
for d in a b; do echo p > "$qroot/qFT8-v3.38-linux-arm64/$d/qFT8"; chmod 0755 "$qroot/qFT8-v3.38-linux-arm64/$d/qFT8"; done
mkdir -p "$qroot/qFT8-vlatest-linux-arm64/qFT8"; echo p > "$qroot/qFT8-vlatest-linux-arm64/qFT8/qFT8"; chmod 0755 "$qroot/qFT8-vlatest-linux-arm64/qFT8/qFT8"
run back; rc=$?
[ "$rc" -eq 2 ] || fail "back, none: exit $rc"
[ "$(cat "$tmp/err")" = "qft8-fetch: there is no earlier version on the card" ] || fail "back, none: said '$(cat "$tmp/err")'"
grep -q -E '^(mount|flock|systemctl|bridge-once)' "$tmp/calls" && fail "back, none: did something: $(calls)"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.40-linux-arm64/qFT8" ] || fail "back, none: current changed"
ok "back with no earlier version (none without an executable, with two, or with a name that is not a version): refused, exit 2, nothing done"

reset; have 3.39; have 3.40; use 3.40; : > "$tmp/fetch-busy"
run back; rc=$?
[ "$rc" -eq 1 ] || fail "back, busy: exit $rc"
[ "$(cat "$tmp/err")" = "qft8-fetch: another qFT8 action is in progress; try again in a moment" ] || fail "back, busy: said '$(cat "$tmp/err")'"
grep -q -E '^(mount|systemctl|bridge-once)' "$tmp/calls" && fail "back, busy: did something: $(calls)"
ok "back while another qFT8 action holds the lock: exit 1, its message, nothing done"

reset; have 3.39; have 3.40; use 3.40; echo active > "$tmp/active"; : > "$tmp/once-fails"
run back; rc=$?
[ "$rc" -eq 1 ] || fail "back, first run fails: exit $rc"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.40-linux-arm64/qFT8" ] || fail "back, first run fails: current -> $(readlink "$cur")"
grep -q '3\.39' "$tmp/err" && grep -q '3\.40' "$tmp/err" || fail "back, first run fails: the message does not name both versions: $(cat "$tmp/err")"
grep -q -x 'systemctl start qft8-bridge' "$tmp/calls" || fail "back, first run fails: bridge not started again: $(calls)"
[ "$(versions)" = "qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64 " ] || fail "back, first run fails: versions left: $(versions)"
[ "$(cat "$tmp/opts")" = ro ] || fail "back, first run fails: card left writable"
[ ! -s "$tmp/out" ] || fail "back, first run fails: printed $(cat "$tmp/out")"
ok "back whose first run fails: current back where it was, both versions named, the bridge started again, nothing removed"

reset; have 3.39; have 3.40; use 3.40; : > "$tmp/radio-busy"
run back; rc=$?
[ "$rc" -eq 1 ] || fail "back, radio busy: exit $rc"
grep -q -E '^(mount|bridge-once)' "$tmp/calls" && fail "back, radio busy: did something: $(calls)"
ok "back while another radio action runs: exit 1, nothing done"

reset; have 3.39; have 3.40; use 3.40; echo active > "$tmp/active"; : > "$tmp/once-sleeps"
bash "$script" back >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -e "$tmp/once-started" ] && break; sleep 0.2; done
[ -e "$tmp/once-started" ] || fail "TERM in back: bridge-once never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM in back: exit 0"
[ "$(readlink "$cur")" = "$qroot/qFT8-v3.40-linux-arm64/qFT8" ] || fail "TERM in back: current -> $(readlink "$cur")"
[ "$(grep -c -x 'systemctl start qft8-bridge' "$tmp/calls")" -eq 1 ] || fail "TERM in back: bridge not started again once: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "TERM in back: card left writable"
sleep 0.3; pgrep -f "sleep 308" >/dev/null && { pkill -f "sleep 308"; fail "TERM in back: bridge-once still alive"; }
ok "TERM during back: bridge-once ended, current back where it was, card closed, the bridge started again"

# --- the archive's size, for the progress bar ---

reset
run run || fail "size: exit $?: $(cat "$tmp/err")"
[ "$(grep '^curl' "$tmp/calls" | tr '\n' '|')" = "$head_call|$(size_call 3.39)|$(dl 3.39)|" ] || fail "size: curl calls: $(grep '^curl' "$tmp/calls" | tr '\n' '|')"
[ "$(cat "$tmp/size-at-download" 2>/dev/null)" = 101000000 ] || fail "size: at the download the size file held '$(cat "$tmp/size-at-download" 2>/dev/null)'"
[ "$(cat "$tmp/size-mode")" = 644 ] || fail "size: the size file had mode $(cat "$tmp/size-mode")"
[ ! -e "$run_dir/qft8-fetch.size" ] || fail "size: the size file is left after the run"
ls "$run_dir" | grep -q 'qft8-fetch\.size\.' && fail "size: a temporary file was left: $(ls "$run_dir")"
status_is done || fail "size: status '$(cat "$status")'"
ok "the archive's size is asked for (curl -fsSIL, 15 seconds) just before the download and nothing else new is asked; the last content-length (any case, after a redirect) is in qft8-fetch.size (0644) during the download, and gone after the run"

for h in "no header:HTTP/2 200\r\ncontent-type: x\r\n\r\n" "not a number:HTTP/2 200\r\ncontent-length: abc\r\n\r\n" \
  "11 digits:HTTP/2 200\r\ncontent-length: 12345678901\r\n\r\n" "empty:HTTP/2 200\r\ncontent-length: \r\n\r\n" \
  "a good one, then a bad one:HTTP/2 302\r\ncontent-length: 4242\r\n\r\nHTTP/2 200\r\ncontent-length: 1x\r\n\r\n" \
  "a sign:HTTP/2 200\r\ncontent-length: -5\r\n\r\n" "the request fails:"; do
  label=${h%%:*}; body=${h#*:}
  reset
  if [ -n "$body" ]; then printf "$body" > "$tmp/size-headers"; else : > "$tmp/size-fails"; fi
  run run || fail "size, $label: exit $?: $(cat "$tmp/err")"
  [ ! -e "$tmp/size-at-download" ] || fail "size, $label: a size file was written: $(cat "$tmp/size-at-download")"
  grep -q -x -F "$(dl 3.39)" "$tmp/calls" || fail "size, $label: the archive was not downloaded"
  status_is done || fail "size, $label: status '$(cat "$status")'"
done
reset; printf 'HTTP/1.1 200 OK\nContent-Length: 7\n\n' > "$tmp/size-headers"
run run || fail "size, no carriage return: exit $?"
[ "$(cat "$tmp/size-at-download" 2>/dev/null)" = 7 ] || fail "size, no carriage return: '$(cat "$tmp/size-at-download" 2>/dev/null)'"
ok "no content-length, one that is not 1 to 10 digits (abc, 11 digits, empty, a sign, the last one bad), or a size request that fails: no size file, and the download goes on all the same"

reset; mkdir -p "$run_dir"; echo 999 > "$run_dir/qft8-fetch.size"; : > "$tmp/dl-fails"
run run; rc=$?
[ "$rc" -eq 1 ] || fail "size, download fails: exit $rc"
[ ! -e "$run_dir/qft8-fetch.size" ] || fail "size, download fails: the size file is left"
reset; mkdir -p "$run_dir"; echo 999 > "$run_dir/qft8-fetch.size"; have 3.39; use 3.39
run run || fail "size, up to date: exit $?"
[ ! -e "$run_dir/qft8-fetch.size" ] || fail "size, up to date: an old size file is left"
ok "the size file is gone after a failed run, and an old one after a run that had nothing to do"

# --- remove ---

# outside: a file beside each place remove empties, which must stay.
plant_outside() {
  mkdir -p "$root/opt/keep" "$root/var/lib/qft8/keep" "$root/var/lib/link705/staging-manual" "$root/etc/link705"
  echo k > "$root/opt/keep/f"; echo k > "$root/opt/qFT8-v3.39-linux-arm64"; echo k > "$root/var/lib/qft8/keep/f"
  echo k > "$root/var/lib/qft8/.cache-x"; echo k > "$root/var/lib/link705/staging-manual/qFT8-v3.39-linux-arm64.tar.gz"
  echo k > "$root/var/lib/link705/keep"; echo "QFT8_TX_VOLUME=10" > "$root/etc/link705/qft8-bridge.env"
  echo '{"x": 1}' > "$root/etc/link705/config.json"; echo "QFT8_BRIDGE_PASSWORD=mine" > "$root/etc/link705/bridge-password.env"
}
outside_kept() {
  local f
  for f in opt/keep/f opt/qFT8-v3.39-linux-arm64 var/lib/qft8/keep/f var/lib/qft8/.cache-x \
    var/lib/link705/staging-manual/qFT8-v3.39-linux-arm64.tar.gz var/lib/link705/keep; do
    [ "$(cat "$root/$f" 2>/dev/null)" = k ] || fail "$1: $f outside the places emptied is gone or changed"
  done
  [ "$(cat "$root/etc/link705/qft8-bridge.env")" = "QFT8_TX_VOLUME=10" ] || fail "$1: the settings changed"
  [ "$(cat "$root/etc/link705/config.json")" = '{"x": 1}' ] || fail "$1: config.json changed"
  [ "$(cat "$root/etc/link705/bridge-password.env")" = "QFT8_BRIDGE_PASSWORD=mine" ] || fail "$1: bridge-password.env changed"
}
# a whole card: two versions, an unfinished one, a leftover link, unpacked
# copies and other things qFT8 keeps in .cache, a half download, the password.
full_card() {
  have 3.38; have 3.39; use 3.39
  mkdir -p "$qroot/qFT8-v3.40-linux-arm64.new/qFT8" "$staging" "$root/var/lib/qft8/.cache/fontconfig" "$root/var/lib/qft8/.cache/.hidden"
  ln -s "$qroot/qFT8-v3.39-linux-arm64/qFT8" "$qroot/current.new"
  echo half > "$staging/qFT8-v3.40-linux-arm64.tar.gz"; echo l > "$staging/.partial"
  echo f > "$root/var/lib/qft8/.cache/fontconfig/x"; echo a > "$(dirname "$pw")/access"
  mkdir -p "$run_dir"; echo 3.40 > "$latest"; echo "failed: an old reason" > "$status"
}

reset; full_card; plant_outside; echo active > "$tmp/active"
cp -p "$latest" "$tmp/latest.before"
run remove; rc=$?
[ "$rc" -eq 0 ] || fail "remove: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = removed ] || fail "remove: printed '$(cat "$tmp/out")'"
want="flock -n 7|set-mode standby|flock -n 8|mount -o remount,rw /|mount -o remount,ro /|"
[ "$(calls)" = "$want" ] || fail "remove: calls were: $(calls)"
[ -z "$(ls -A "$qroot")" ] || fail "remove: $qroot still holds: $(ls -A "$qroot")"
[ -d "$root/var/lib/qft8/.cache" ] && [ -z "$(ls -A "$root/var/lib/qft8/.cache")" ] || fail "remove: .cache is not there and empty: $(ls -A "$root/var/lib/qft8/.cache" 2>&1)"
[ -d "$staging" ] && staging_empty || fail "remove: staging is not there and empty: $(ls -A "$staging" 2>&1)"
[ "$(cat "$pw")" = x ] && [ "$(cat "$(dirname "$pw")/access")" = a ] || fail "remove: the password directory was touched"
cmp -s "$latest" "$tmp/latest.before" || fail "remove: the latest-version file changed"
outside_kept remove
status_is done || fail "remove: status '$(cat "$status")'"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "removing " ] || fail "remove: statuses seen by set-mode: $(tr '\n' ' ' < "$tmp/seen")"
grep -q '^rm ' "$tmp/calls" || fail "remove: no removal was noted"
grep '^rm ' "$tmp/calls" | grep -v -q ' card=rw bridge=inactive$' && fail "remove: removed with the card closed or the bridge running: $(grep '^rm ' "$tmp/calls")"
[ "$(cat "$tmp/opts")" = ro ] || fail "remove: card left writable"
ok "remove: under its lock, standby first (removing), the radio lock, then with the card open and the bridge off every version, *.new, current, all of .cache and the staging directory emptied; the password directory, the settings, the latest version and everything beside those places kept; done, prints removed, card closed"

reset
run remove; rc=$?
[ "$rc" -eq 2 ] || fail "remove, nothing there: exit $rc"
[ "$(cat "$tmp/err")" = "qft8-fetch: qFT8 is not installed" ] || fail "remove, nothing there: said '$(cat "$tmp/err")'"
grep -q -E '^(flock|set-mode|mount|systemctl)' "$tmp/calls" && fail "remove, nothing there: did something: $(calls)"
[ ! -e "$status" ] || fail "remove, nothing there: a status was written"
reset; mkdir -p "$staging" "$root/var/lib/qft8/.cache"; ln -s "$qroot/qFT8-v3.39-linux-arm64/qFT8" "$cur"
run remove || fail "remove, a dangling current: exit $?: $(cat "$tmp/err")"
[ ! -L "$cur" ] || fail "remove, a dangling current: the link is left"
ok "remove with nothing of qFT8 on the card: refused (exit 2), nothing done, no status; a dangling current link counts as something"

reset; full_card; : > "$tmp/fetch-busy"
run remove; rc=$?
[ "$rc" -eq 1 ] || fail "remove, busy: exit $rc"
[ "$(cat "$tmp/err")" = "qft8-fetch: another qFT8 action is in progress; try again in a moment" ] || fail "remove, busy: said '$(cat "$tmp/err")'"
grep -q -E '^(set-mode|mount|rm )' "$tmp/calls" && fail "remove, busy: did something: $(calls)"
[ "$(versions)" = "qFT8-v3.38-linux-arm64 qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64.new " ] || fail "remove, busy: versions: $(versions)"
ok "remove while another qFT8 action holds the lock: exit 1, its message, nothing done"

for what in "set-mode fails:setmode-fails" "the bridge still runs:setmode-keeps-bridge" "radio lock taken:radio-busy"; do
  label=${what%%:*}
  reset; full_card; echo active > "$tmp/active"; : > "$tmp/${what#*:}"
  run remove; rc=$?
  [ "$rc" -eq 1 ] || fail "remove, $label: exit $rc"
  grep -q -E '^(mount|rm )' "$tmp/calls" && fail "remove, $label: the card was opened or something removed: $(calls)"
  [ "$(versions)" = "qFT8-v3.38-linux-arm64 qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64.new " ] || fail "remove, $label: versions: $(versions)"
  [ -L "$cur" ] && [ -n "$(ls -A "$staging")" ] && [ -n "$(ls -A "$cache")" ] || fail "remove, $label: something was removed"
  case "$(cat "$status")" in 'failed: removing qFT8: '?*) ;; *) fail "remove, $label: status '$(cat "$status")'" ;; esac
  [ -s "$tmp/err" ] || fail "remove, $label: nothing said"
done
reset; full_card; : > "$tmp/radio-busy"
run remove
grep -q -x 'qft8-fetch: another action is in progress, so nothing was removed; try again in a moment; the bridge was switched off' "$tmp/err" || fail "remove, radio lock: said '$(cat "$tmp/err")'"
ok "remove when set-mode fails, when the bridge still runs after it, or when the radio lock is taken (said with: the bridge was switched off): exit 1, said, the card never opened, nothing removed"

reset; full_card; mkdir -p "$tmp/outside/qft8"; echo keep > "$tmp/outside/qft8/v3.39-x"
rm -rf "$root/var/lib/qft8/.cache"; ln -s "$tmp/outside" "$root/var/lib/qft8/.cache"
run remove; rc=$?
[ "$rc" -eq 1 ] || fail "remove, .cache a link: exit $rc"
[ "$(cat "$tmp/outside/qft8/v3.39-x")" = keep ] || fail "remove, .cache a link: removed through the link"
[ -L "$root/var/lib/qft8/.cache" ] || fail "remove, .cache a link: the link itself was removed"
grep -q -F "$root/var/lib/qft8/.cache" "$tmp/err" || fail "remove, .cache a link: the path is not named: $(cat "$tmp/err")"
[ -z "$(ls -A "$qroot")" ] && staging_empty || fail "remove, .cache a link: the rest was not removed"
[ "$(cat "$tmp/opts")" = ro ] || fail "remove, .cache a link: card left writable"
reset; full_card; mkdir -p "$tmp/outside"; echo keep > "$tmp/outside/v3.39-x"
rm -rf "$cache"; ln -s "$tmp/outside" "$cache"
run remove || fail "remove, .cache/qft8 a link: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/outside/v3.39-x")" = keep ] || fail "remove, .cache/qft8 a link: removed through the link"
[ -z "$(ls -A "$root/var/lib/qft8/.cache")" ] || fail "remove, .cache/qft8 a link: .cache not emptied"
ok "remove with .cache a symbolic link: nothing under it removed, the path named, exit 1, the rest removed, card closed; with .cache/qft8 a link: only the link goes"

reset; full_card; echo qFT8-v3.38 > "$tmp/rm-fails"
run remove; rc=$?
[ "$rc" -eq 1 ] || fail "remove, rm fails: exit $rc"
grep -q -F "$qroot/qFT8-v3.38-linux-arm64" "$tmp/err" || fail "remove, rm fails: the path is not named: $(cat "$tmp/err")"
case "$(cat "$status")" in 'failed: removing qFT8: '*qFT8-v3.38*) ;; *) fail "remove, rm fails: status '$(cat "$status")'" ;; esac
[ "$(cat "$tmp/opts")" = ro ] || fail "remove, rm fails: card left writable"
[ ! -e "$qroot/qFT8-v3.39-linux-arm64" ] || fail "remove, rm fails: the other removals stopped"
ok "a removal that fails: exit 1 naming the path, the status says it, the others still removed, the card closed"

reset; full_card; rm -rf "$qroot"; mkdir -p "$tmp/outside/qFT8-v3.39-linux-arm64"; ln -s "$tmp/outside" "$qroot"
run remove; rc=$?
[ "$rc" -eq 1 ] || fail "remove, /opt/qft8 a link: exit $rc"
[ -d "$tmp/outside/qFT8-v3.39-linux-arm64" ] || fail "remove, /opt/qft8 a link: removed through the link"
grep -q -F "$qroot" "$tmp/err" || fail "remove, /opt/qft8 a link: not named: $(cat "$tmp/err")"
ok "remove with /opt/qft8 a symbolic link: nothing under it removed, exit 1"

# --- a stray qFT8, before remove ---

rx_settings() { mkdir -p "$root/etc/link705"; printf 'QFT8_CAT_DEVICE=/dev/x\nQFT8_CAT_BAUD=9600\nQFT8_RX_COMMAND=RX;\n' > "$root/etc/link705/qft8-bridge.env"; }
reset; full_card; rx_settings
run remove || fail "remove, nothing stray: exit $?: $(cat "$tmp/err")"
grep -q -E '^(pkill|runuser|bridge-radio)' "$tmp/calls" && fail "remove, nothing stray: killed or sent: $(calls)"
reset; full_card; rx_settings; : > "$tmp/stray"
run remove || fail "remove, a stray: exit $?: $(cat "$tmp/err")"
want="flock -n 7|set-mode standby|flock -n 8|pkill -TERM -u qft8|runuser -u qft8 -- env QFT8_CAT_DEVICE=/dev/x QFT8_CAT_BAUD=9600 QFT8_RX_COMMAND=RX; $tmp/lib/bridge-radio rx|bridge-radio rx /dev/x 9600 RX;|mount -o remount,rw /|mount -o remount,ro /|"
[ "$(calls)" = "$want" ] || fail "remove, a stray: calls were: $(calls)"
[ -z "$(ls -A "$qroot")" ] || fail "remove, a stray: not removed"
reset; full_card; rx_settings; : > "$tmp/stray"; : > "$tmp/stray-survives-term"
run remove || fail "remove, a stray that needs KILL: exit $?: $(cat "$tmp/err")"
[ "$(grep -E '^pkill' "$tmp/calls" | tr '\n' '|')" = "pkill -TERM -u qft8|pkill -KILL -u qft8|" ] || fail "remove, KILL: $(calls)"
[ "$(grep -c '^bridge-radio rx' "$tmp/calls")" = 1 ] || fail "remove, KILL: rx not once: $(calls)"
reset; full_card; rx_settings; : > "$tmp/stray"; : > "$tmp/stray-survives-term"; : > "$tmp/stray-survives-kill"
run remove; rc=$?
[ "$rc" -eq 1 ] || fail "remove, a stray that survives: exit $rc"
grep -q -E '^(mount|rm )' "$tmp/calls" && fail "remove, a stray that survives: the card was opened or something removed: $(calls)"
[ "$(versions)" = "qFT8-v3.38-linux-arm64 qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64.new " ] || fail "remove, a stray that survives: versions: $(versions)"
case "$(cat "$status")" in 'failed: removing qFT8: '*qft8*) ;; *) fail "remove, a stray that survives: status '$(cat "$status")'" ;; esac
ok "remove with a stray process of the user qft8: none, nothing killed and nothing sent; one, ended with TERM (then KILL if needed) and the radio returned to receive once, then the removal; one that survives KILL: exit 1, nothing removed, the reason in the status"

# --- start-remove: the removal in the background, as the unit runs it ---

reset
run start-remove; rc=$?
[ "$rc" -eq 2 ] && [ "$(cat "$tmp/err")" = "qft8-fetch: qFT8 is not installed" ] || fail "start-remove, nothing there: exit $rc, said '$(cat "$tmp/err")'"
grep -q -E '^(systemctl|flock|set-mode)' "$tmp/calls" && fail "start-remove, nothing there: did something: $(cat "$tmp/calls")"
[ ! -e "$status" ] || fail "start-remove, nothing there: a status was written"
reset; full_card; : > "$tmp/fetch-busy"
run start-remove; rc=$?
[ "$rc" -eq 1 ] && [ "$(cat "$tmp/err")" = "qft8-fetch: another qFT8 action is in progress; try again in a moment" ] || fail "start-remove, busy: exit $rc, said '$(cat "$tmp/err")'"
grep -q '^systemctl start' "$tmp/calls" && fail "start-remove, busy: a unit was started"
for u in link705-qft8-fetch.service link705-qft8-remove.service; do
  reset; full_card; echo activating > "$tmp/active.$u"
  run start-remove; rc=$?
  [ "$rc" -eq 1 ] && grep -q 'another qFT8 action is in progress' "$tmp/err" || fail "start-remove, $u running: exit $rc, said '$(cat "$tmp/err")'"
  grep -q '^systemctl start' "$tmp/calls" && fail "start-remove, $u running: a unit was started"
  [ "$(cat "$status")" = "failed: an old reason" ] || fail "start-remove, $u running: the status changed"
done
ok "start-remove refuses as remove does before anything is changed: nothing to remove (exit 2), qFT8's lock held, or the install or removal unit already running (exit 1); no unit started, the status untouched"

reset; full_card
run start-remove || fail "start-remove: exit $?: $(cat "$tmp/err")"
[ "$(grep -E '^(systemctl start|set-mode|mount|flock -n 8)' "$tmp/calls" | tr '\n' '|')" = "systemctl start --no-block link705-qft8-remove.service|" ] || fail "start-remove: calls: $(cat "$tmp/calls")"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "removing " ] || fail "start-remove: the status at the unit's start: $(tr '\n' ' ' < "$tmp/seen")"
[ "$(versions)" = "qFT8-v3.38-linux-arm64 qFT8-v3.39-linux-arm64 qFT8-v3.40-linux-arm64.new " ] || fail "start-remove: something was removed"
unit="$repo/deploy/link705-qft8-remove.service"
grep -q -x 'Type=oneshot' "$unit" && grep -q -x 'ExecStart=/usr/local/lib/link705/qft8-fetch remove' "$unit" || fail "start-remove: the unit: $(cat "$unit" 2>&1)"
grep -q '^\[Install\]' "$unit" && fail "start-remove: the unit can be enabled"
ok "start-remove: the status says removing before the unit is started (systemctl start --no-block link705-qft8-remove.service), and returns; the unit is a oneshot of qft8-fetch remove that cannot be enabled"

reset; mkdir -p "$run_dir"; echo removing > "$status"
run remove; rc=$?
[ "$rc" -eq 2 ] || fail "remove after start-remove, nothing left: exit $rc"
status_is done || fail "remove after start-remove, nothing left: the status stays '$(cat "$status")'"
ok "remove started by the unit when nothing is left any more: refused, and the status 'removing' that start-remove wrote does not stay"

# --- re-review points ---

reset; full_card; rx_settings; : > "$tmp/stray"; : > "$tmp/stray-survives-term"; : > "$tmp/stray-slow"
run remove || fail "remove, a stray slow to go after KILL: exit $?: $(cat "$tmp/err")"
[ -z "$(ls -A "$qroot")" ] || fail "remove, a stray slow to go: taken for a survivor, nothing removed"
grep -q 'still runs' "$tmp/err" && fail "remove, a stray slow to go: called a survivor: $(cat "$tmp/err")"
ok "a stray that is gone only on the third look after the KILL is not a survivor (looked at every second for up to 5 seconds)"

# start-remove sets the status while it still holds qFT8's lock.
block=$(sed -n '/^if \[ "\$action" = start-remove \]; then/,/^fi/p' "$script")
st=$(printf '%s\n' "$block" | grep -n 'set_status removing' | head -1 | cut -d: -f1)
go=$(printf '%s\n' "$block" | grep -n 'exec 7>&-' | head -1 | cut -d: -f1)
[ -n "$st" ] && [ -n "$go" ] && [ "$st" -lt "$go" ] || fail "start-remove: the status is not set before the lock is let go (lines $st, $go)"
reset; full_card
run start-remove || fail "start-remove, order: exit $?"
[ "$(tr '\n' ' ' < "$tmp/seen")" = "removing " ] || fail "start-remove, order: status at the start: $(tr '\n' ' ' < "$tmp/seen")"
ok "start-remove: the status is removing before qFT8's lock is let go and the unit started"

reset; full_card; mkdir -p "$run_dir"; echo removing > "$status"; : > "$tmp/fetch-busy"
run remove; rc=$?
[ "$rc" -eq 1 ] || fail "remove, lock held, removing: exit $rc"
status_is "failed: removing qFT8: another qFT8 action was in progress; try again" || fail "remove, lock held, removing: status '$(cat "$status")'"
reset; full_card; mkdir -p "$run_dir"; echo downloading > "$status"; : > "$tmp/fetch-busy"
run remove; rc=$?
[ "$rc" -eq 1 ] && status_is downloading || fail "remove, lock held, another status: exit $rc, status '$(cat "$status")'"
ok "remove that meets a held lock: a status of removing becomes 'failed: removing qFT8: another qFT8 action was in progress; try again'; any other status is left alone"
