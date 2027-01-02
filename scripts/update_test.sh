#!/usr/bin/env bash
# Tests for deploy/helpers/update.sh: the card's own software, updated from
# the Link705 release page. check looks the latest release up; start makes
# its refusals and starts the unit; run downloads the update file, checks it,
# puts the card in standby, runs the file's own install-card.sh and restarts
# the card, or finishes an update cut short (the marker); resume starts the
# unit at boot when there is a marker. No test touches the network: curl is a
# fake that copies $tmp/api.json, or a file of $tmp/srv, to the file it is
# asked to write, or fails. The update files are real ones, made by
# make-update-file.sh around a made-up install-card.sh.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/update.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; run_dir="$tmp/run"
latest="$run_dir/update-latest"; notes="$run_dir/update-notes"
mkdir -p "$tmp/bin" "$root/usr/local/share/link705" "$root/etc/link705"
# Updates switched on (the Main page's switch), as every test but the
# switch's own needs.
echo on > "$root/etc/link705/updates"
# curl: the size request (-fsSIL) answers with a content-length; SHA256SUMS
# and the update file come from $tmp/srv; anything else is the API's answer,
# $tmp/api.json. It notes what the status said; it fails when $tmp/curl-fails
# exists, and the update file's download sleeps when $tmp/dl-sleeps does.
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
cat "$run_dir/update.status" >> "$tmp/seen" 2>/dev/null
[ -e "$tmp/curl-fails" ] && exit 22
out=""; url=""; head=no
while [ \$# -gt 0 ]; do
  case "\$1" in -o) out=\$2; shift ;; -fsSIL) head=yes ;; *) url=\$1 ;; esac
  shift
done
if [ \$head = yes ]; then printf 'HTTP/2 200\r\nContent-Length: 12345\r\n\r\n'; exit 0; fi
case "\$url" in
  */SHA256SUMS) cp "$tmp/srv/SHA256SUMS" "\$out" ;;
  *-update.tar.gz)
    [ -e "$tmp/dl-sleeps" ] && { echo started > "$tmp/dl-started"; exec sleep 307; }
    cp "$tmp/srv/\${url##*/}" "\$out" ;;
  *) cp "$tmp/api.json" "\$out" ;;
esac
EOT
chmod 0755 "$tmp/bin/curl"

# release <tag> <body> <asset>...: the API's answer.
release() {
  python3 -I - "$@" > "$tmp/api.json" <<'PY'
import json, sys
tag, body, *assets = sys.argv[1:]
print(json.dumps({"tag_name": tag, "body": body, "draft": False, "prerelease": False,
                  "assets": [{"name": a} for a in assets]}))
PY
}
# check: runs it with the fakes, from the repository, and keeps its output.
check() {
  : > "$tmp/calls"; rm -f "$latest" "$notes"
  env PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib" \
    ${LINK705_UPDATE_API:+LINK705_UPDATE_API="$LINK705_UPDATE_API"} \
    bash "$script" check >"$tmp/out" 2>"$tmp/err"
}

[ -f "$script" ] || fail "deploy/helpers/update.sh does not exist"

release v1.4-build.22 $'Notes\nline two' link705-1.4-update.tar.gz SHA256SUMS link705-1.4-lab.img.xz
check || fail "check with both assets: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = 1.4 ] || fail "check printed: $(cat "$tmp/out")"
[ "$(cat "$latest")" = $'1.4\nv1.4-build.22\nfile' ] || fail "latest file: $(cat "$latest")"
[ "$(cat "$notes")" = $'Notes\nline two' ] || fail "notes: $(cat "$notes")"
ok "a release with the update file and SHA256SUMS: version, tag, file; the notes are saved"

release v1.4-build.22 notes link705-1.4-update.tar.gz
check || fail "check without SHA256SUMS: exit $?"
[ "$(sed -n 3p "$latest")" = nofile ] || fail "no SHA256SUMS: $(cat "$latest")"
release v1.4-build.22 notes SHA256SUMS link705-1.3-update.tar.gz
check || fail "check with another version's file: exit $?"
[ "$(sed -n 3p "$latest")" = nofile ] || fail "another version's file: $(cat "$latest")"
release v1.4-build.22 notes link705-1.4-lab.img.xz
check || fail "check with no update asset: exit $?"
[ "$(cat "$latest")" = $'1.4\nv1.4-build.22\nnofile' ] || fail "no update asset: $(cat "$latest")"
ok "without the update file for this version, or without SHA256SUMS: nofile"

for t in 1.4 v1.4-rc1-build.2 'v1.4;rm-build.1' v1.4-build.1234567 v12345-build.1 v1.2.3.4.5-build.1 \
         v1.4-beta0-build.2 v1.4-Beta1-build.2 v1.4-beta1x-build.2 v1.4-beta100-build.2 v1.4beta1-build.2; do
  release "$t" notes link705-1.4-update.tar.gz SHA256SUMS
  if check; then fail "tag $t was accepted"; fi
  [ -e "$latest" ] && [ ! -s "$latest" ] || fail "tag $t: the file is not empty"
  [ ! -s "$notes" ] || fail "tag $t: notes were kept"
  grep -q -F "could not be looked up: is there internet?" "$tmp/err" || fail "tag $t: message: $(cat "$tmp/err")"
done
ok "tags that are not v<version>-build.<n> (1.4, an rc, a semicolon, too long, a beta 0, 100 or in capitals) leave the file empty and exit 1"

python3 -I -c 'import json; print(json.dumps({"tag_name":"v1.4-build.2","body":"x","draft":True,"assets":[]}))' > "$tmp/api.json"
if check; then fail "a draft was accepted"; fi
python3 -I -c 'import json; print(json.dumps({"tag_name":"v1.4-build.2","body":"x","prerelease":True,"assets":[]}))' > "$tmp/api.json"
if check; then fail "a prerelease was accepted"; fi
echo 'not json' > "$tmp/api.json"
if check; then fail "garbage was accepted"; fi
[ -e "$latest" ] && [ ! -s "$latest" ] || fail "garbage: the file is not empty"
ok "a draft, a prerelease and an answer that is not JSON are no answer"

release v1.4-build.22 notes link705-1.4-update.tar.gz SHA256SUMS
touch "$tmp/curl-fails"
if check; then fail "curl failing: exit 0"; fi
[ -e "$latest" ] && [ ! -s "$latest" ] || fail "curl failing: the file is not empty"
grep -q -x "update: the latest release could not be looked up: is there internet?" "$tmp/err" || fail "curl failing: message: $(cat "$tmp/err")"
rm -f "$tmp/curl-fails"
ok "curl failing: the file is empty, exit 1, the internet message"

big=$(python3 -I -c 'print("a" * 9000)')
release v1.4-build.22 "$big" link705-1.4-update.tar.gz SHA256SUMS
check || fail "long notes: exit $?"
[ "$(wc -c < "$notes" | tr -d ' ')" -le 8192 ] || fail "notes are $(wc -c < "$notes") bytes"
[ "$(wc -c < "$notes" | tr -d ' ')" -ge 8190 ] || fail "notes cut too short: $(wc -c < "$notes")"
release v1.4-build.22 $'a\033[31mb\tc\x07\nd' link705-1.4-update.tar.gz SHA256SUMS
check || fail "escape notes: exit $?"
[ "$(cat "$notes")" = $'a[31mb\tc\nd' ] || fail "control characters left: $(od -c "$notes" | head -3)"
ok "notes over 8192 bytes are cut there, and control characters other than newline and tab are removed"

# releases <tag>[:pre][:draft]...: the API's answer as a list, as
# releases?per_page=20 gives it, in the order given. Each release has its
# update file and SHA256SUMS, and the notes "notes of <tag>".
releases() {
  python3 -I - "$@" > "$tmp/api.json" <<'PY'
import json, re, sys
out = []
for spec in sys.argv[1:]:
    tag, *flags = spec.split(":")
    m = re.fullmatch(r"v(.*)-build\.[0-9]+", tag)
    v = m.group(1) if m else "x"
    out.append({"tag_name": tag, "body": "notes of " + tag, "draft": "draft" in flags,
                "prerelease": "pre" in flags,
                "assets": [{"name": "link705-%s-update.tar.gz" % v}, {"name": "SHA256SUMS"}]})
print(json.dumps(out))
PY
}
# on <version>: the card's version file holds it (none with "").
on() {
  if [ -n "$1" ]; then echo "$1" > "$root/usr/local/share/link705/version"; else rm -f "$root/usr/local/share/link705/version"; fi
}
# offered <card version> <"version tag" wanted, or none> <release>...
offered() {
  local card=$1 want=$2; shift 2
  on "$card"; releases "$@"
  if check; then
    [ "$want" != none ] || fail "card $card: offered $(head -n 1 "$latest"), not nothing"
    [ "$(head -n 2 "$latest" | tr '\n' ' ')" = "$want " ] || fail "card $card: offered $(head -n 2 "$latest" | tr '\n' ' '), not $want"
    [ "$(cat "$notes")" = "notes of ${want#* }" ] || fail "card $card: notes $(cat "$notes")"
  else
    [ "$want" = none ] || fail "card $card: nothing offered, not $want: $(cat "$tmp/err")"
  fi
}
list="v1.3-beta2-build.31:pre v1.3-beta1-build.30:pre v1.2-build.20 v1.1-build.18"
offered 1.2 "1.2 v1.2-build.20" $list
offered "" "1.2 v1.2-build.20" $list
offered 1.2+abc1234 "1.2 v1.2-build.20" $list
offered 1.3-Beta1 "1.2 v1.2-build.20" $list
offered 1.3-beta1 "1.3-beta2 v1.3-beta2-build.31" $list
offered 1.3-beta1+abc1234 "1.3-beta2 v1.3-beta2-build.31" $list
offered 1.2 "1.2 v1.2-build.20" v1.1-build.18 v1.3-beta1-build.30:pre v1.2-build.20 v1.3-beta2-build.31:pre
offered 1.2 "1.2 v1.2-build.20" v1.4-beta1-build.40 v1.2-build.20
ok "a card on a release (or with no version, or a version that breaks the rule) is offered the newest release, never a beta, in any order, marked or not"
offered 1.3-beta2 "1.3 v1.3-build.34" v1.3-beta2-build.31:pre v1.3-build.34 v1.3-beta1-build.30:pre
offered 1.3-beta2 "1.3 v1.3-build.34" v1.3-beta3-build.33:pre v1.3-build.34
offered 1.3-beta2 "1.3.1-beta1 v1.3.1-beta1-build.36" v1.3-build.34 v1.3.1-beta1-build.36:pre
offered 1.3-beta1 "1.3-beta10 v1.3-beta10-build.40" v1.3-beta9-build.39:pre v1.3-beta10-build.40:pre
offered 1.3-beta1 "1.3-beta2 v1.3-beta2-build.35" v1.3-beta2-build.31:pre v1.3-beta2-build.35:pre v1.3-beta2-build.33:pre
offered 1.2 "1.3 v1.3-build.40" v1.3-build.40 v1.3-build.9
ok "a card on a beta is offered the newest of the betas and releases: a release above its betas, beta 10 above beta 9; of one version, the highest build"
offered 1.3-beta1 "1.3-beta1 v1.3-beta1-build.30" v1.4-build.36:pre v1.3-beta9-build.50:pre:draft v1.3-beta1-build.30:pre v1.5-rc1-build.51:pre
offered 1.2 none v1.4-build.36:pre v1.3-build.35:draft
offered 1.2 none
ok "a pre-release that is not a beta, a draft and an rc are never offered; with nothing left there is no answer"
echo '[1, "x", {"tag_name": 5}, null, {"tag_name": "v1.2-build.20", "assets": [{"name": "SHA256SUMS"}, {"name": "link705-1.2-update.tar.gz"}], "body": "notes of v1.2-build.20"}]' > "$tmp/api.json"
on 1.2; check || fail "odd entries: exit $?: $(cat "$tmp/err")"
[ "$(head -n 1 "$latest")" = 1.2 ] || fail "odd entries: $(cat "$latest")"
on ""
ok "entries of the list that are not releases are passed over"
bf="$root/etc/link705/update-betas"
echo on > "$bf"
offered 1.2 "1.3-beta2 v1.3-beta2-build.31" $list
grep -q -F "releases?per_page=20" "$tmp/calls" || fail "betas on, release card: not the list: $(cat "$tmp/calls")"
echo off > "$bf"
offered 1.3-beta1 "1.2 v1.2-build.20" $list
grep -q -F "releases/latest" "$tmp/calls" || fail "betas off, beta card: not releases/latest: $(cat "$tmp/calls")"
offered 1.3-beta1 "1.3 v1.3-build.34" v1.3-beta2-build.31:pre v1.3-build.34
echo bogus > "$bf"
offered 1.2 "1.2 v1.2-build.20" $list
offered 1.3-beta1 "1.3-beta2 v1.3-beta2-build.31" $list
rm -f "$bf"; ln -s /dev/null "$bf"
offered 1.3-beta1 "1.3-beta2 v1.3-beta2-build.31" $list
rm -f "$bf"; on ""
ok "the Betas switch: on, a card on a release follows betas; off, a card on a beta follows releases only (releases/latest); anything else, or a link, is the default by the card's version"

# The functions, without the last line that runs main.
sed '$d' "$script" > "$tmp/functions.sh"
tail -n 1 "$script" | grep -q -x 'main "\$@"' || fail "the last line of update.sh is not: main \"\$@\""
newer() { ( LINK705_ROOT="$root" LINK705_RUN="$run_dir"; . "$tmp/functions.sh"; is_newer "$1" "$2" ); }
for row in "1.4 1.3 yes" "1.3 1.3 no" "1.3 1.3+abc1234 yes" "1.3 1.4 no" "1.10 1.9 yes" "1.3.1 1.3 yes" \
           "1.3 1.3.0 no" "1.4 1.5+x no" "1.4 1.3+x yes" "1.4 bogus no" \
           "1.3-beta1 1.2 yes" "1.3 1.3-beta2 yes" "1.3-beta2 1.3-beta1 yes" "1.3-beta1 1.3-beta2 no" \
           "1.3-beta1 1.3 no" "1.3-beta2 1.3-beta2 no" "1.3-beta2 1.3-beta2+x yes" "1.3-beta10 1.3-beta9 yes" \
           "1.3.0-beta1 1.3-beta1 no" "1.3.1-beta1 1.3 yes" "1.2.9 1.3-beta1 no" \
           "1.3-Beta1 1.2 no" "1.3-beta0 1.2 no" "1.3-beta100 1.2 no" "1.3-beta01 1.2 no" "1.3 1.3-Beta1 no"; do
  set -- $row
  if newer "$1" "$2"; then got=yes; else got=no; fi
  [ "$got" = "$3" ] || fail "is_newer $1 $2: $got, not $3"
done
ok "is_newer: newer numbers, and the same numbers with a +label on the card; a release above its betas, betas in their order; no other suffix"

ver=$(head -n 1 "$repo/VERSION")
( . "$tmp/functions.sh"; is_version "$ver" ) || fail "the repository's VERSION $ver is not a release version (N.N[.N[.N]] or N.N-beta<k>)"
ok "the repository's VERSION ($ver) follows the release rule, so its release can be offered"

kind() { ( LINK705_ROOT="$root"; LINK705_RUN="$run_dir"; . "$tmp/functions.sh"; card_kind ); }
[ "$(kind)" = installer ] || fail "card_kind with no image-info: $(kind)"
echo "built=2026-12-18" > "$root/usr/local/share/link705/image-info"
[ "$(kind)" = image ] || fail "card_kind with image-info: $(kind)"
ok "card_kind: image when image-info exists, else installer"

release v1.4-build.22 notes link705-1.4-update.tar.gz SHA256SUMS
check || fail "check for the address: exit $?"
grep -q -F -- "--max-filesize 1048576 --max-time 20" "$tmp/calls" || fail "curl limits: $(cat "$tmp/calls")"
grep -q -F -- "--proto =https --proto-redir =https" "$tmp/calls" || fail "curl protocols: $(cat "$tmp/calls")"
grep -q -F -- "https://api.github.com/repos/AC8L/Link705/releases/latest" "$tmp/calls" || fail "curl address: $(cat "$tmp/calls")"
on 1.3-beta1; check
grep -q -F -- "https://api.github.com/repos/AC8L/Link705/releases?per_page=20" "$tmp/calls" || fail "beta card's address: $(cat "$tmp/calls")"
grep -q -F "releases/latest" "$tmp/calls" && fail "beta card asked releases/latest: $(cat "$tmp/calls")"
on ""
ok "without LINK705_UPDATE_API: https only, AC8L/Link705's API: releases/latest on a release card, the list of 20 on a beta card; size and time limits"

LINK705_UPDATE_API="file://$tmp/api.json" check || fail "check with LINK705_UPDATE_API: exit $?"
grep -q -F -- "file://$tmp/api.json" "$tmp/calls" || fail "override address: $(cat "$tmp/calls")"
grep -q -F -- "--proto" "$tmp/calls" && fail "override: --proto kept: $(cat "$tmp/calls")"
grep -q -F "api.github.com" "$tmp/calls" && fail "override: GitHub still asked: $(cat "$tmp/calls")"
ok "with LINK705_UPDATE_API: that address, no protocol limit"

env PATH="$tmp/bin:$PATH" bash "$script" >"$tmp/out" 2>"$tmp/err"; [ $? -eq 2 ] || fail "no verb: not exit 2"
env PATH="$tmp/bin:$PATH" bash "$script" bogus >"$tmp/out" 2>"$tmp/err"; [ $? -eq 2 ] || fail "bogus verb: not exit 2"
env PATH="$tmp/bin:$PATH" bash "$script" check extra >"$tmp/out" 2>"$tmp/err"; [ $? -eq 2 ] || fail "extra argument: not exit 2"
ok "no verb, an unknown verb or an extra argument: exit 2"

# ---- start, run and resume ----

bash -n "$script" || fail "bash -n finds an error in update.sh"
ok "bash -n: update.sh parses"

share="$root/usr/local/share/link705"; staging="$root/var/lib/link705/staging-update"
marker="$root/var/lib/link705/update-pending"; status="$run_dir/update.status"
k1=6.12.47+rpt-rpi-2712; k2=6.12.47+rpt-rpi-v8
dlbase=https://github.com/AC8L/Link705/releases/download/v1.4-build.22
real_sha=$(command -v sha256sum)
mkdir -p "$tmp/lib" "$tmp/srv"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
# Every fake that does a step of the work notes what the status said.
seen='cat "'$run_dir'/update.status" >> "'$tmp'/seen" 2>/dev/null'
# systemctl: is-active answers from $tmp/active.<unit>, is-enabled from
# $tmp/enabled.<unit>; a start notes what the status said; an enable makes
# the unit enabled and notes when it was given descriptor 7 or 8 open (the
# locks).
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
case "\$1" in
  is-active) cat "$tmp/active.\$2" 2>/dev/null || echo inactive ;;
  is-enabled) cat "$tmp/enabled.\$2" 2>/dev/null || echo disabled ;;
  start) $seen ;;
  enable) ( : >&7 ) 2>/dev/null && echo "systemctl given fd 7" >> "$tmp/calls"
          ( : >&8 ) 2>/dev/null && echo "systemctl given fd 8" >> "$tmp/calls"
          echo enabled > "$tmp/enabled.\$2" ;;
esac
exit 0
EOT
# flock: descriptor 7 (update.lock) is taken when $tmp/update-busy exists,
# descriptor 8 (the radio lock) when $tmp/radio-busy does.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 7") [ -e "$tmp/update-busy" ] && exit 1 ;; *" 8") [ -e "$tmp/radio-busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
# chown: noted (the switch file is root's); the tests do not run as root.
printf '#!/bin/sh\necho "chown $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/chown"
# df -Pk: $tmp/free-kb kilobytes free (2000000 without it).
cat > "$tmp/bin/df" <<EOT
#!/bin/sh
echo "df \$*" >> "$tmp/calls"
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "/dev/x 30000000 100 \$(cat "$tmp/free-kb" 2>/dev/null || echo 2000000) 1% /"
EOT
# sha256sum: the real one, after noting what the status said.
printf '#!/bin/sh\n%s\nexec "%s" "$@"\n' "$seen" "$real_sha" > "$tmp/bin/sha256sum"
# set-mode and power: noted, with what the status said. set-mode also notes
# when it was given descriptor 8 open: the real one takes the radio lock on
# its own descriptor 8 and would find it held by this program. set-mode <m>
# fails when $tmp/setmode-<m>-fails exists (bridge: its pre-start check with
# the radio off); when $tmp/meanwhile names a unit too, that unit is enabled
# as it fails (the owner chose that mode in the meantime). A set-mode that
# works leaves only its mode's unit enabled, as the real one does.
cat > "$tmp/lib/set-mode" <<EOT
#!/usr/bin/env bash
echo "set-mode \$*" >> "$tmp/calls"
{ : >&8; } 2>/dev/null && echo "set-mode given fd 8" >> "$tmp/calls"
$seen
if [ -e "$tmp/setmode-\$1-fails" ]; then
  [ -e "$tmp/meanwhile" ] && echo enabled > "$tmp/enabled.\$(cat "$tmp/meanwhile")"
  exit 1
fi
rm -f "$tmp"/enabled.*
case "\$1" in bridge) u=qft8-bridge ;; emulator) u=link705d ;; tci) u=link705-tci ;; varanny) u=link705-varanny ;; hamlib) u=link705-hamlib ;; *) u="" ;; esac
[ -n "\$u" ] && echo enabled > "$tmp/enabled.\$u"
exit 0
EOT
printf '#!/bin/sh\necho "power $*" >> "%s/calls"\n%s\nexit 0\n' "$tmp" "$seen" > "$tmp/lib/power"
chmod 0755 "$tmp/bin/"* "$tmp/lib/set-mode" "$tmp/lib/power"

# The made-up install-card.sh inside the update file: it notes how it was run
# (LINK705_OUTER_HOLD, whether descriptors 7 and 8 were open, whether the card
# was writable) and what the status said. It fails as apt-get would when
# $tmp/install-fails exists, and sleeps when $tmp/install-sleeps does.
mkdir -p "$tmp/stage-proto/scripts"
cat > "$tmp/stage-proto/scripts/install-card.sh" <<EOT
#!/usr/bin/env bash
fd7=closed; fd8=closed
{ : >&7; } 2>/dev/null && fd7=open
{ : >&8; } 2>/dev/null && fd8=open
echo "install-card hold=\${LINK705_OUTER_HOLD:-} fd7=\$fd7 fd8=\$fd8 card=\$(cat "$tmp/opts")" >> "$tmp/calls"
$seen
if [ -e "$tmp/install-fails-bare" ]; then
  echo "install-card: FAILED (exit 1); see the messages above" >&2
  exit 1
fi
if [ -e "$tmp/install-fails-see-above" ]; then
  echo "install-card: everything is installed, but a step of the live part failed (see above)" >&2
  echo "install-card: FAILED (exit 1); see the messages above" >&2
  exit 1
fi
if [ -e "$tmp/install-fails" ]; then
  echo "Reading package lists..."
  echo "E: Unable to fetch some archives, maybe run apt-get update" >&2
  echo "E: Unable to fetch" >&2
  echo "install-card: FAILED (exit 100); see the messages above" >&2
  exit 100
fi
[ -e "$tmp/install-sleeps" ] && { echo started > "$tmp/install-started"; exec sleep 309; }
exit 0
EOT
chmod 0644 "$tmp/stage-proto/scripts/install-card.sh"
mkdir -p "$tmp/stage-proto/deploy/helpers"; echo helper > "$tmp/stage-proto/deploy/helpers/x.sh"
# Varanny's programs, TCIBridge's and the two Hamlibs, without which make-update-file.sh makes no release.
mkdir -p "$tmp/stage-proto/bin"; for p in xara varanny tci-bridge; do printf '#!/bin/sh\n' > "$tmp/stage-proto/bin/$p"; done
mkdir -p "$tmp/stage-proto/hamlib"; for p in rigctl rigctld models.txt; do echo "$p" > "$tmp/stage-proto/hamlib/$p"; done
mkdir -p "$tmp/stage-proto/hamlib-stream"; for p in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do echo "$p" > "$tmp/stage-proto/hamlib-stream/$p"; done

# update_file <version in the file> <raspios> <kernels> [<name>]: $tmp/srv
# gets <name>-update.tar.gz (link705-1.4 when not given: the name for the
# release 1.4) and its SHA256SUMS line.
update_file() {
  local name=${4:-link705-1.4}
  rm -rf "${tmp:?}/stage" "${tmp:?}/srv"; mkdir -p "$tmp/srv"
  cp -R "$tmp/stage-proto" "$tmp/stage"
  echo "$1" > "$tmp/stage/VERSION"
  printf 'raspios=%s\nkernels=%s\n' "$2" "$3" > "$tmp/base-os.in"
  bash "$repo/scripts/make-update-file.sh" --stage "$tmp/stage" --base-os "$tmp/base-os.in" --commit abc1234 \
    --out "$tmp/srv" --name "$name" > /dev/null || fail "make-update-file.sh failed"
  (cd "$tmp/srv" && "$real_sha" "$name-update.tar.gz" > SHA256SUMS)
}

# card: an image card on 1.3, Raspberry Pi OS 2026-10-06 with two kernels,
# in bridge mode, read-only, with the answer 1.4 looked up.
card() {
  rm -rf "${root:?}" "${run_dir:?}" "${tmp:?}/seen" "${tmp:?}/calls" "${tmp:?}"/active.* "${tmp:?}"/enabled.* "${tmp:?}/free-kb" \
    "${tmp:?}/update-busy" "${tmp:?}/radio-busy" "${tmp:?}/install-fails" "${tmp:?}/install-sleeps" "${tmp:?}/install-started" \
    "${tmp:?}/dl-sleeps" "${tmp:?}/dl-started" "${tmp:?}/curl-fails" "${tmp:?}"/setmode-*-fails \
    "${tmp:?}/install-fails-bare" "${tmp:?}/install-fails-see-above" "${tmp:?}/meanwhile"
  mkdir -p "$share" "$root/var/lib/link705" "$root/lib/modules/$k1" "$root/lib/modules/$k2" "$run_dir"
  echo 1.3 > "$share/version"
  echo "built=2026-12-18" > "$share/image-info"
  printf 'raspios=2026-10-06\nkernels=%s %s\n' "$k1" "$k2" > "$share/base-os"
  printf '1.4\nv1.4-build.22\nfile\n' > "$run_dir/update-latest"
  echo enabled > "$tmp/enabled.qft8-bridge"
  mkdir -p "$root/etc/link705"; echo on > "$root/etc/link705/updates"
  echo ro > "$tmp/opts"
  : > "$tmp/calls"; : > "$tmp/seen"
}
upd() {
  env PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib" \
    ${LINK705_UPDATE_DOWNLOADS:+LINK705_UPDATE_DOWNLOADS="$LINK705_UPDATE_DOWNLOADS"} \
    bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
# steps: the calls that are steps of the work, in order, one line each.
steps() {
  grep -E '^(curl -fsSL .*(SHA256SUMS|update\.tar\.gz)$|set-mode |install-card |power )' "$tmp/calls" |
    sed -E 's/^curl .* ([^ ]+)$/download \1/; s/^(install-card) .*/\1/' | tr '\n' '|'
}
closed() { [ "$(cat "$tmp/opts")" = ro ] && [ "$(cat "$run_dir/card.users" 2>/dev/null || echo 0)" = 0 ]; }
staging_empty() { [ -z "$(ls -A "$staging" 2>/dev/null)" ]; }
good_marker() {
  mkdir -p "$staging"; cp "$tmp/srv/link705-1.4-update.tar.gz" "$staging/"
  printf 'version=1.4\nsha256=%s\nmode=bridge\ntag=v1.4-build.22\n' \
    "$("$real_sha" < "$staging/link705-1.4-update.tar.gz" | cut -c1-64)" > "$marker"
}

update_file 1.4 2026-10-06 "$k1 $k2"

# --- start ---
installer_cmd='curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash'
card; rm -f "$share/image-info"
upd start; rc=$?
[ $rc -eq 2 ] || fail "start on an installer card: exit $rc"
grep -q -F "this card was set up with the installer: update it with the installer" "$tmp/err" || fail "installer card: message: $(cat "$tmp/err")"
grep -q -F "$installer_cmd" "$tmp/err" || fail "installer card: no one-line command: $(cat "$tmp/err")"
grep -q '^systemctl start' "$tmp/calls" && fail "installer card: the unit was started"
[ ! -e "$status" ] || fail "installer card: a status was set: $(cat "$status")"
ok "start on a card set up with the installer: exit 2, the installer message and the one-line command, nothing started"

card; printf '1.4\nv1.4-build.22\nnofile\n' > "$run_dir/update-latest"
upd start; rc=$?
[ $rc -eq 2 ] || fail "start with nofile: exit $rc"
grep -q -F "this release has no update file" "$tmp/err" || fail "nofile: message: $(cat "$tmp/err")"
grep -q '^systemctl start' "$tmp/calls" && fail "nofile: the unit was started"
ok "start when the release has no update file: exit 2, \"this release has no update file\""

card; : > "$run_dir/update-latest"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "look the latest release up first" "$tmp/err" || fail "nothing looked up (empty): exit $rc: $(cat "$tmp/err")"
card; rm -f "$run_dir/update-latest"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "look the latest release up first" "$tmp/err" || fail "nothing looked up (no file): exit $rc: $(cat "$tmp/err")"
card; printf '1.4\nv1.5-build.22\nfile\n' > "$run_dir/update-latest"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "look the latest release up first" "$tmp/err" || fail "a tag that is not the version's: exit $rc: $(cat "$tmp/err")"
grep -q '^systemctl start' "$tmp/calls" && fail "nothing looked up: the unit was started"
ok "start with nothing looked up, or an answer that breaks the rules: exit 2, \"look the latest release up first\""

card; echo 1.4 > "$share/version"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "the card is up to date" "$tmp/err" || fail "not newer: exit $rc: $(cat "$tmp/err")"
grep -q '^systemctl start' "$tmp/calls" && fail "not newer: the unit was started"
ok "start when the release is not newer: exit 2, \"the card is up to date\""

for u in link705-qft8-fetch.service link705-qft8-remove.service link705-update.service; do
  card; echo active > "$tmp/active.$u"
  upd start; rc=$?
  [ $rc -eq 2 ] || fail "start with $u active: exit $rc"
  grep -q -F "another action is in progress; try again in a moment" "$tmp/err" || fail "$u active: message: $(cat "$tmp/err")"
  grep -q '^systemctl start' "$tmp/calls" && fail "$u active: the unit was started"
  [ ! -e "$status" ] || fail "$u active: a status was set"
done
card; : > "$tmp/radio-busy"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "another action is in progress" "$tmp/err" || fail "radio lock held: exit $rc: $(cat "$tmp/err")"
grep -q '^systemctl start' "$tmp/calls" && fail "radio lock held: the unit was started"
card; : > "$tmp/update-busy"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "another action is in progress" "$tmp/err" || fail "update lock held: exit $rc: $(cat "$tmp/err")"
ok "start while the qFT8 install, the qFT8 removal or an update runs, or a mode change holds the radio lock: exit 2, \"another action is in progress\", nothing changed"

card
upd start; rc=$?
[ $rc -eq 0 ] || fail "start: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$status")" = downloading ] || fail "start: status $(cat "$status")"
grep -q -x 'systemctl start --no-block link705-update.service' "$tmp/calls" || fail "start: unit not started: $(calls)"
[ "$(cat "$tmp/seen")" = downloading ] || fail "start: the status when the unit started: $(cat "$tmp/seen")"
ok "start: the status is downloading, then link705-update.service is started without waiting"

# --- run ---
card
upd run; rc=$?
[ $rc -eq 0 ] || fail "run: exit $rc: $(cat "$tmp/err")"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|install-card|set-mode bridge|power reboot|" ] ||
  fail "run: steps: $(steps)"
[ "$(uniq "$tmp/seen" | tr '\n' ' ')" = "downloading checking installing restarting " ] || fail "run: statuses: $(uniq "$tmp/seen" | tr '\n' ' ')"
[ "$(cat "$status")" = restarting ] || fail "run: last status $(cat "$status")"
[ ! -e "$marker" ] || fail "run: the marker is left"
staging_empty || fail "run: staging left: $(ls -A "$staging")"
[ "$(cat "$share/base-os")" = "raspios=2026-10-06"$'\n'"kernels=$k1 $k2" ] || fail "run: base-os: $(cat "$share/base-os")"
grep -q -x "install-card hold=1 fd7=closed fd8=closed card=rw" "$tmp/calls" || fail "run: how install-card ran: $(grep '^install-card' "$tmp/calls")"
closed || fail "run: the card was left open"
grep -q "set-mode given fd 8" "$tmp/calls" && fail "set-mode was given the radio lock's descriptor 8: $(calls)"
[ ! -e "$run_dir/update.size" ] || fail "run: the size file is left"
ok "run: download, set-mode standby, install-card (writable card, LINK705_OUTER_HOLD=1, no lock descriptors), set-mode bridge, power reboot; downloading, checking, installing, restarting; marker and staging gone, base-os written, card closed"

# A beta, by its own tag and file name: a card on 1.3-beta1 installs
# 1.3-beta2; a card on 1.3-beta2 is not offered 1.3-beta1.
update_file 1.3-beta2 2026-10-06 "$k1 $k2" link705-1.3-beta2
card; echo 1.3-beta1 > "$share/version"; printf '1.3-beta2\nv1.3-beta2-build.31\nfile\n' > "$run_dir/update-latest"
upd start; rc=$?
[ $rc -eq 0 ] || fail "beta start: exit $rc: $(cat "$tmp/err")"
upd run; rc=$?
[ $rc -eq 0 ] || fail "beta run: exit $rc: $(cat "$status")"
bb=https://github.com/AC8L/Link705/releases/download/v1.3-beta2-build.31
[ "$(steps)" = "download $bb/SHA256SUMS|download $bb/link705-1.3-beta2-update.tar.gz|set-mode standby|install-card|set-mode bridge|power reboot|" ] ||
  fail "beta run: steps $(steps)"
card; echo 1.3-beta2 > "$share/version"; printf '1.3-beta1\nv1.3-beta1-build.30\nfile\n' > "$run_dir/update-latest"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "the card is up to date" "$tmp/err" || fail "older beta: exit $rc: $(cat "$tmp/err")"
update_file 1.4 2026-10-06 "$k1 $k2"
ok "a beta: a card on 1.3-beta1 installs 1.3-beta2 from its own tag and file name; a card on 1.3-beta2 is up to date with 1.3-beta1"

# A release with the install packages: nine files and a list of eight lines.
# long_release: $tmp/srv has such a release 1.4. Its SHA256SUMS is made by
# packaging/release/release-files.sh, in a made-up repository where every kind
# of package is ready.
long_release() {
  local t="$tmp/packages-repo" jobs="$tmp/from-jobs" c=0123456789abcdef0123456789abcdef01234567 kept k f
  kept="$jobs/sources/link705-package-sources-linux-arm64"
  update_file 1.4 2026-10-06 "$k1 $k2"
  mkdir -p "$t/packaging/release" "$t/deploy" "$jobs/packages" "$kept/hamlib" "$kept/appimage" "$kept/mac"
  for f in "$repo"/packaging/release/release-*.sh; do
    case "$f" in *_test.sh) ;; *) cp "$f" "$t/packaging/release/" ;; esac
  done
  [ -f "$t/packaging/release/release-files.sh" ] || fail "packaging/release/release-files.sh is missing"
  for k in deb appimage mac; do
    mkdir -p "$t/packaging/$k"
    echo "exit 9" > "$t/packaging/$k/build.sh"
  done
  echo "COMMIT=$c" > "$t/deploy/hamlib.source"
  echo "Hamlib" > "$kept/hamlib/hamlib-$c.tar"
  echo "a source" > "$kept/appimage/a.tar"
  echo "a source" > "$kept/mac/a.tar"
  for f in linux-arm64.deb linux-amd64.deb linux-aarch64.AppImage linux-x86_64.AppImage macos-arm64.pkg; do
    echo "$f" > "$jobs/packages/link705-1.4-$f"
  done
  echo "an image" > "$tmp/srv/link705-1.4.img.xz"
  (cd "$tmp/srv" && "$real_sha" link705-1.4.img.xz link705-1.4-update.tar.gz > SHA256SUMS)
  # The archive of the sources names the repository's commit.
  git init -q "$t" && git -C "$t" -c user.name=x -c user.email=x@example.invalid -c commit.gpgsign=false \
    -c core.hooksPath=/dev/null commit -q --allow-empty -m x || fail "no commit could be made"
  SOURCE_DATE_EPOCH=1700000000 bash "$t/packaging/release/release-files.sh" --version 1.4 --image "$tmp/srv" \
    --packages "$jobs/packages" --sources "$jobs/sources" --out "$tmp/release-files" > /dev/null || fail "release-files.sh failed"
  cp "$tmp/release-files/SHA256SUMS" "$tmp/srv/SHA256SUMS"
}
long_release
[ "$(wc -l < "$tmp/srv/SHA256SUMS" | tr -d ' ')" -eq 8 ] || fail "long list: not eight lines"
card; upd run; rc=$?
[ $rc -eq 0 ] || fail "long list: exit $rc: $(cat "$tmp/err") $(cat "$status")"
grep -q '^install-card' "$tmp/calls" || fail "long list: install-card did not run"
[ "$(cat "$status")" = restarting ] || fail "long list: status $(cat "$status")"
ok "run: a release with the packages: the card finds its own line among eight and installs"

nine=(SHA256SUMS $(awk '{print $2}' "$tmp/srv/SHA256SUMS"))
grep -v -F ' link705-1.4-update.tar.gz' "$tmp/release-files/SHA256SUMS" > "$tmp/srv/SHA256SUMS"
[ "$(wc -l < "$tmp/srv/SHA256SUMS" | tr -d ' ')" -eq 7 ] || fail "no own line: not seven lines"
card; upd run; rc=$?
[ $rc -eq 1 ] || fail "no own line: exit $rc"
grep -q -F "SHA256SUMS has no line for link705-1.4-update.tar.gz" "$status" || fail "no own line: status $(cat "$status")"
grep -q -E '^(set-mode|install-card|power)' "$tmp/calls" && fail "no own line: $(calls)"
closed && staging_empty || fail "no own line: the card is open or staging is left"
ok "run: the same list without the update file's line: refused, \"SHA256SUMS has no line for link705-1.4-update.tar.gz\""

[ ${#nine[@]} -eq 9 ] || fail "nine files: there are ${#nine[@]}"
card; release v1.4-build.22 notes "${nine[@]}"
check || fail "nine files: exit $?: $(cat "$tmp/err")"
[ "$(cat "$latest")" = $'1.4\nv1.4-build.22\nfile' ] || fail "nine files: $(cat "$latest")"
update_file 1.4 2026-10-06 "$k1 $k2"
ok "check: nine files on the release: version, tag, file"

card
upd run
grep -q -F -- "--proto =https --proto-redir =https" "$tmp/calls" || fail "run: no protocol limit: $(calls)"
grep -E '^curl -fsSL .*SHA256SUMS$' "$tmp/calls" | grep -q -F -- "--max-filesize 65536" || fail "run: SHA256SUMS size limit: $(calls)"
grep -E '^curl -fsSL .*update\.tar\.gz$' "$tmp/calls" | grep -q -F -- "--max-filesize 104857600" || fail "run: update file size limit: $(calls)"
grep -q -E "^curl -fsSIL .*$dlbase/link705-1.4-update.tar.gz$" "$tmp/calls" || fail "run: no size request: $(calls)"
grep -q -E '^curl .*api\.github\.com' "$tmp/calls" && fail "run: looked the release up again: $(calls)"
card
LINK705_UPDATE_DOWNLOADS="http://127.0.0.1:8000" upd run; rc=$?
[ $rc -eq 0 ] || fail "run with LINK705_UPDATE_DOWNLOADS: exit $rc: $(cat "$tmp/err")"
grep -q -x -E "curl -fsSL .* http://127.0.0.1:8000/v1.4-build.22/link705-1.4-update.tar.gz" "$tmp/calls" || fail "override: $(calls)"
grep -q -F -- "--proto" "$tmp/calls" && fail "override: --proto kept"
ok "run: downloads from AC8L/Link705's release by its tag, https only, SHA256SUMS at most 64 KiB and the file 100 MiB; LINK705_UPDATE_DOWNLOADS: that address, no protocol limit"

card; update_file 1.4 2026-10-06 "$k1 $k2"
echo "0000000000000000000000000000000000000000000000000000000000000000  link705-1.4-update.tar.gz" > "$tmp/srv/SHA256SUMS"
upd run; rc=$?
[ $rc -eq 1 ] || fail "sha mismatch: exit $rc"
case "$(cat "$status")" in "failed: "*"does not match"*) ;; *) fail "sha mismatch: status $(cat "$status")" ;; esac
grep -q '^set-mode' "$tmp/calls" && fail "sha mismatch: set-mode was called"
grep -q '^install-card' "$tmp/calls" && fail "sha mismatch: install-card ran"
[ ! -e "$marker" ] || fail "sha mismatch: marker written"
staging_empty || fail "sha mismatch: staging left"
closed || fail "sha mismatch: the card was left open"
ok "a SHA-256 that does not match: failed, \"does not match\", no set-mode, nothing installed, staging emptied, card closed"
update_file 1.4 2026-10-06 "$k1 $k2"

card; update_file 1.3 2026-10-06 "$k1 $k2"
upd run; rc=$?
[ $rc -eq 1 ] || fail "manifest 1.3: exit $rc"
case "$(cat "$status")" in "failed: "*1.3*) ;; *) fail "manifest 1.3: status $(cat "$status")" ;; esac
grep -q -E '^(set-mode|install-card|power)' "$tmp/calls" && fail "manifest 1.3: $(calls)"
closed || fail "manifest 1.3: card left open"
ok "a MANIFEST version of 1.3 against a latest of 1.4: refused, nothing changed"

card; update_file 1.4 2027-03-01 "$k1 $k2"
upd run; rc=$?
[ $rc -eq 1 ] || fail "raspios: exit $rc"
case "$(cat "$status")" in "failed: this release needs a fresh flash: 1.4 is made for Raspberry Pi OS 2027-03-01"*) ;; *) fail "raspios: status $(cat "$status")" ;; esac
grep -q -E '^(set-mode|install-card|power)' "$tmp/calls" && fail "raspios: $(calls)"
[ ! -e "$marker" ] || fail "raspios: marker"
closed || fail "raspios: card left open"
ok "base-os raspios=2026-10-06 and a MANIFEST of 2027-03-01: \"failed: this release needs a fresh flash: 1.4 is made for ...\" (the release named, for the page), no set-mode"

card; rm -f "$share/base-os"; update_file 1.4 2027-03-01 "$k1 $k2"
upd run; rc=$?
[ $rc -eq 0 ] || fail "no base-os, same kernels: exit $rc: $(cat "$status")"
grep -q '^install-card' "$tmp/calls" || fail "no base-os, same kernels: not installed"
[ "$(cat "$share/base-os")" = "raspios=2027-03-01"$'\n'"kernels=$k1 $k2" ] || fail "no base-os: base-os after: $(cat "$share/base-os" 2>&1)"
card; rm -f "$share/base-os"; update_file 1.4 2026-10-06 "$k1 6.12.99+rpt-rpi-v8"
upd run; rc=$?
[ $rc -eq 1 ] || fail "no base-os, other kernels: exit $rc"
case "$(cat "$status")" in "failed: this release needs a fresh flash: 1.4 is made for the kernels"*) ;; *) fail "other kernels: status $(cat "$status")" ;; esac
grep -q -E '^(set-mode|install-card|power)' "$tmp/calls" && fail "other kernels: $(calls)"
ok "a card without base-os: kernels equal to the MANIFEST's pass (and base-os is written), one kernel different is refused"
update_file 1.4 2026-10-06 "$k1 $k2"

card; : > "$tmp/radio-busy"
upd run; rc=$?
[ $rc -eq 1 ] || fail "radio busy: exit $rc"
[ "$(cat "$status")" = "failed: another action is in progress; nothing was installed" ] || fail "radio busy: status $(cat "$status")"
[ ! -e "$marker" ] || fail "radio busy: marker left"
staging_empty || fail "radio busy: staging left"
grep -q '^install-card' "$tmp/calls" && fail "radio busy: installed"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|set-mode bridge|" ] || fail "radio busy: steps $(steps)"
closed || fail "radio busy: card left open"
grep -q "set-mode given fd 8" "$tmp/calls" && fail "set-mode was given the radio lock's descriptor 8: $(calls)"
ok "a radio lock already taken: \"failed: another action is in progress; nothing was installed\", no marker left, the mode back, card closed"

card; rm -f "$tmp/enabled.qft8-bridge"; good_marker
upd run; rc=$?
[ $rc -eq 0 ] || fail "marker: exit $rc: $(cat "$status")"
[ "$(steps)" = "set-mode standby|install-card|set-mode bridge|power reboot|" ] || fail "marker: steps $(steps)"
grep -q '^curl' "$tmp/calls" && fail "marker: downloaded"
[ ! -e "$marker" ] || fail "marker: left"
staging_empty || fail "marker: staging left"
closed || fail "marker: card left open"
ok "(Review Focus 4) a marker with mode=bridge, a good staged file, the card now in standby: run installs and switches bridge on at the end"

# A card in Varanny mode keeps it: the marker holds mode=varanny, the update
# switches it on again; a card with only link705-varanny enabled is in that mode.
card; rm -f "$tmp/enabled.qft8-bridge"; good_marker
sed -i.bak 's/^mode=bridge$/mode=varanny/' "$marker"; rm -f "$marker.bak"
upd run; rc=$?
[ $rc -eq 0 ] || fail "varanny marker: exit $rc: $(cat "$status")"
[ "$(steps)" = "set-mode standby|install-card|set-mode varanny|power reboot|" ] || fail "varanny marker: steps $(steps)"
card; rm -f "$tmp/enabled.qft8-bridge"; echo enabled > "$tmp/enabled.link705-varanny"
upd run; rc=$?
[ $rc -eq 0 ] || fail "varanny enabled: exit $rc: $(cat "$status")"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|install-card|set-mode varanny|power reboot|" ] || fail "varanny enabled: the mode is not kept: $(steps)"
ok "a card in Varanny mode keeps it over an update: the marker's mode=varanny is switched on again, and the mode is read from link705-varanny"

# The same for Hamlib Streaming; and one that still runs after standby stops
# the update before anything is installed.
card; rm -f "$tmp/enabled.qft8-bridge"; good_marker
sed -i.bak 's/^mode=bridge$/mode=hamlib/' "$marker"; rm -f "$marker.bak"
upd run; rc=$?
[ $rc -eq 0 ] || fail "hamlib marker: exit $rc: $(cat "$status")"
[ "$(steps)" = "set-mode standby|install-card|set-mode hamlib|power reboot|" ] || fail "hamlib marker: steps $(steps)"
card; rm -f "$tmp/enabled.qft8-bridge"; echo enabled > "$tmp/enabled.link705-hamlib"
upd run; rc=$?
[ $rc -eq 0 ] || fail "hamlib enabled: exit $rc: $(cat "$status")"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|install-card|set-mode hamlib|power reboot|" ] || fail "hamlib enabled: the mode is not kept: $(steps)"
card; rm -f "$tmp/enabled.qft8-bridge"; echo enabled > "$tmp/enabled.link705-hamlib"; : > "$tmp/setmode-hamlib-fails"
upd run; rc=$?
[ $rc -eq 0 ] || fail "hamlib cannot start: exit $rc: $(cat "$status")"
grep -q -x 'systemctl enable link705-hamlib' "$tmp/calls" || fail "hamlib cannot start: its unit is not enabled: $(cat "$tmp/calls")"
card; rm -f "$tmp/enabled.qft8-bridge"; echo enabled > "$tmp/enabled.link705-hamlib"; echo active > "$tmp/active.link705-hamlib"
upd run; rc=$?
rm -f "$tmp/active.link705-hamlib"
[ $rc -ne 0 ] || fail "hamlib still runs: exit 0"
[ "$(cat "$status")" = "failed: the radio could not be put in standby; nothing was installed" ] || fail "hamlib still runs: status $(cat "$status")"
grep -q '^install-card' "$tmp/calls" && fail "hamlib still runs: installed: $(steps)"
ok "a card in Hamlib Streaming keeps it over an update (the marker, the enabled unit, and enabled alone when it cannot start now); link705-hamlib still running after standby: nothing is installed"

card; good_marker; echo x >> "$staging/link705-1.4-update.tar.gz"; rm -f "$tmp/enabled.qft8-bridge"
upd run; rc=$?
[ $rc -eq 1 ] || fail "damaged: exit $rc"
[ "$(cat "$status")" = "failed: the update was cut short and its copy is damaged; press Update again" ] || fail "damaged: status $(cat "$status")"
[ ! -e "$marker" ] || fail "damaged: marker left"
staging_empty || fail "damaged: staging left"
[ "$(steps)" = "set-mode bridge|" ] || fail "damaged: steps $(steps)"
closed || fail "damaged: card left open"
card; good_marker; echo "mode=bogus" > "$marker"
upd run; rc=$?
[ $rc -eq 1 ] && [ ! -e "$marker" ] || fail "a marker that breaks the rules: exit $rc, marker $(cat "$marker" 2>&1)"
grep -q -E '^(set-mode|install-card|power)' "$tmp/calls" && fail "bad marker: $(calls)"
ok "a marker with a damaged staged file: marker and staging removed, set-mode bridge, the \"cut short\" status, no reboot"

card; : > "$tmp/install-fails"
upd run; rc=$?
[ $rc -eq 1 ] || fail "install fails: exit $rc"
[ "$(cat "$status")" = "failed: installing: E: Unable to fetch" ] || fail "install fails: status $(cat "$status")"
[ ! -e "$marker" ] || fail "install fails: marker left"
staging_empty || fail "install fails: staging left"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|install-card|set-mode bridge|" ] || fail "install fails: steps $(steps)"
closed || fail "install fails: card left open"
grep -q "set-mode given fd 8" "$tmp/calls" && fail "set-mode was given the radio lock's descriptor 8: $(calls)"
grep -q -F "E: Unable to fetch some archives" "$tmp/err" || fail "install fails: the installer's errors are not passed on: $(cat "$tmp/err")"
ok "(Review Focus 5) install-card fails with \"E: Unable to fetch\": that status, marker gone, mode restored, no power"

# An installer whose only words are its closing line, or "see above": the
# reason points at the journal, where the messages are.
card; : > "$tmp/install-fails-bare"
upd run; rc=$?
[ $rc -eq 1 ] || fail "bare install failure: exit $rc"
[ "$(cat "$status")" = "failed: installing: the installer stopped with exit 1 (see journalctl -u link705-update)" ] ||
  fail "bare install failure: status $(cat "$status")"
card; : > "$tmp/install-fails-see-above"
upd run; rc=$?
[ $rc -eq 1 ] || fail "see-above install failure: exit $rc"
[ "$(cat "$status")" = "failed: installing: install-card: everything is installed, but a step of the live part failed (see above) (see journalctl -u link705-update)" ] ||
  fail "see-above install failure: status $(cat "$status")"
ok "an installer that says only its exit, or \"see above\": the reason adds (see journalctl -u link705-update)"

# The mode of before when set-mode cannot switch it on (the bridge's pre-start
# check, with the radio off or unplugged): its unit is enabled instead, so
# that it starts with the card, as after a plain restart.
card; : > "$tmp/setmode-bridge-fails"
upd run; rc=$?
[ $rc -eq 0 ] || fail "set-mode bridge fails after the install: exit $rc: $(cat "$status")"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|install-card|set-mode bridge|power reboot|" ] ||
  fail "set-mode bridge fails after the install: steps $(steps)"
grep -q -x 'systemctl enable qft8-bridge' "$tmp/calls" || fail "set-mode bridge fails after the install: qft8-bridge not enabled: $(calls)"
[ "$(grep -n -x 'systemctl enable qft8-bridge' "$tmp/calls" | cut -d: -f1)" -lt "$(grep -n '^power reboot' "$tmp/calls" | cut -d: -f1)" ] ||
  fail "set-mode bridge fails after the install: enabled after the reboot: $(calls)"
grep -q -E '^systemctl given fd [78]' "$tmp/calls" && fail "set-mode bridge fails after the install: systemctl enable was given a lock descriptor: $(calls)"
grep -q 'qft8-bridge is enabled' "$tmp/err" || fail "set-mode bridge fails after the install: not said: $(cat "$tmp/err")"
card; : > "$tmp/setmode-bridge-fails"; : > "$tmp/install-fails"
upd run; rc=$?
[ $rc -eq 1 ] || fail "set-mode bridge fails after a failed install: exit $rc"
[ "$(cat "$status")" = "failed: installing: E: Unable to fetch" ] || fail "set-mode bridge fails after a failed install: status $(cat "$status")"
grep -q -x 'systemctl enable qft8-bridge' "$tmp/calls" || fail "set-mode bridge fails after a failed install: qft8-bridge not enabled: $(calls)"
grep -q -E '^systemctl given fd [78]' "$tmp/calls" && fail "set-mode bridge fails after a failed install: systemctl enable was given a lock descriptor: $(calls)"
grep -q '^power' "$tmp/calls" && fail "set-mode bridge fails after a failed install: restarted: $(calls)"
grep -q 'qft8-bridge is enabled' "$tmp/err" || fail "set-mode bridge fails after a failed install: not said: $(cat "$tmp/err")"
closed || fail "set-mode bridge fails after a failed install: card left open"
ok "set-mode bridge failing (radio off): qft8-bridge is enabled instead without the lock descriptors, said; after a good install the card restarts, after a failed one it does not"

# The enable is made under the radio lock, as set-mode makes it: while
# another action holds it (a mode being chosen), no unit is enabled, so that
# two modes are never enabled at once.
card; : > "$tmp/setmode-bridge-fails"
upd run
[ "$(grep -n -E '^flock -w [0-9]+ 8$' "$tmp/calls" | tail -1 | cut -d: -f1)" -lt "$(grep -n -x 'systemctl enable qft8-bridge' "$tmp/calls" | cut -d: -f1)" ] 2>/dev/null ||
  fail "the enable is not made under the radio lock: $(calls)"
card; : > "$tmp/setmode-bridge-fails"; : > "$tmp/radio-busy"
upd run; rc=$?
[ $rc -eq 1 ] || fail "radio lock held, set-mode bridge fails: exit $rc"
[ "$(cat "$status")" = "failed: another action is in progress; nothing was installed; and the mode bridge could not be switched on again" ] ||
  fail "radio lock held, set-mode bridge fails: status $(cat "$status")"
grep -q '^systemctl enable' "$tmp/calls" && fail "radio lock held, set-mode bridge fails: a unit was enabled: $(calls)"
closed || fail "radio lock held, set-mode bridge fails: card left open"
ok "the fallback enable is made under the radio lock; with the lock held by another action, nothing is enabled and the status says the mode was not switched on"

# A mode the owner chose in the meantime (between the end of the install and
# the fallback enable) is kept: the mode of before is not enabled beside it.
card; : > "$tmp/setmode-bridge-fails"; echo link705-tci > "$tmp/meanwhile"
upd run; rc=$?
[ $rc -eq 0 ] || fail "mode chosen meanwhile: exit $rc: $(cat "$status")"
grep -q -x 'systemctl enable qft8-bridge' "$tmp/calls" && fail "mode chosen meanwhile: qft8-bridge enabled beside it: $(calls)"
[ -e "$tmp/enabled.qft8-bridge" ] && fail "mode chosen meanwhile: two modes enabled"
grep -q 'the mode tci was chosen in the meantime; it is kept' "$tmp/err" || fail "mode chosen meanwhile: not said: $(cat "$tmp/err")"
grep -q '^power reboot' "$tmp/calls" || fail "mode chosen meanwhile: the card was not restarted: $(calls)"
card; : > "$tmp/setmode-bridge-fails"; echo qft8-bridge > "$tmp/meanwhile"
upd run; rc=$?
[ $rc -eq 0 ] || fail "same mode chosen meanwhile: exit $rc: $(cat "$status")"
grep -q 'qft8-bridge is enabled' "$tmp/err" || fail "same mode chosen meanwhile: not said: $(cat "$tmp/err")"
ok "a mode chosen while the mode of before was being switched on again is kept; only one mode is enabled"

# A set-mode standby that fails: the mode was never switched off, so it is
# not switched on again.
card; : > "$tmp/setmode-standby-fails"
upd run; rc=$?
[ $rc -eq 1 ] || fail "standby fails: exit $rc"
[ "$(cat "$status")" = "failed: the radio could not be put in standby; nothing was installed" ] || fail "standby fails: status $(cat "$status")"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|" ] || fail "standby fails: steps $(steps)"
grep -q '^systemctl enable' "$tmp/calls" && fail "standby fails: a unit was enabled: $(calls)"
[ ! -e "$marker" ] || fail "standby fails: marker left"
staging_empty || fail "standby fails: staging left"
closed || fail "standby fails: card left open"
ok "set-mode standby failing: no second set-mode (the mode was never switched off), marker and staging gone, card closed"

# A signal before the marker exists (while it is written): nothing is kept
# for a next start that has no marker to find.
cp "$tmp/lib/card-lib.sh" "$tmp/card-lib.saved"
cat >> "$tmp/lib/card-lib.sh" <<'EOT'
# For this test: the marker is not written, and a TERM comes meanwhile.
write_atomic() { cat > /dev/null; kill -TERM $$; sleep 1; return 1; }
EOT
card
upd run; rc=$?
cp "$tmp/card-lib.saved" "$tmp/lib/card-lib.sh"
[ $rc -ne 0 ] || fail "TERM before the marker: exit 0"
[ ! -e "$marker" ] || fail "TERM before the marker: a marker is there"
case "$(cat "$status")" in *"finished at the next start"*) fail "TERM before the marker: status promises the next start: $(cat "$status")" ;; "failed: "*) ;;
  *) fail "TERM before the marker: status $(cat "$status")" ;; esac
staging_empty || fail "TERM before the marker: staging kept: $(ls -A "$staging")"
grep -q -E '^(set-mode|install-card|power)' "$tmp/calls" && fail "TERM before the marker: $(calls)"
closed || fail "TERM before the marker: card left open"
ok "a TERM while the marker is written, before it exists: no promise of the next start, staging removed, card closed"

card; echo 150000 > "$tmp/free-kb"
upd run; rc=$?
[ $rc -eq 1 ] && [ "$(cat "$status")" = "failed: less than 200 MB free on the card" ] || fail "space: exit $rc: $(cat "$status")"
grep -q -E '^(mount|curl|set-mode)' "$tmp/calls" && fail "space: $(calls)"
ok "less than 200 MB free: refused before the card is opened or anything downloaded"

card; rm -f "$share/image-info"
upd run; rc=$?
[ $rc -eq 1 ] && grep -q -F "this card was set up with the installer" "$status" || fail "run on an installer card: exit $rc: $(cat "$status")"
grep -q -E '^(mount|curl|set-mode)' "$tmp/calls" && fail "run on an installer card: $(calls)"
card; : > "$tmp/update-busy"
upd run; rc=$?
[ $rc -eq 0 ] || fail "run while another runs: exit $rc"
grep -q -E '^(mount|curl|set-mode)' "$tmp/calls" && fail "run while another runs: $(calls)"
[ ! -e "$status" ] || fail "run while another runs: status $(cat "$status")"
ok "run on an installer card is refused; a second run while one holds update.lock does nothing, exit 0"

# A file with a member outside the tree, with a matching SHA256SUMS.
card
python3 -I - "$tmp/srv/link705-1.4-update.tar.gz" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as t:
    for name, data in (("MANIFEST", b"version=1.4\n"), ("../evil", b"x\n")):
        i = tarfile.TarInfo(name); i.size = len(data); t.addfile(i, io.BytesIO(data))
PY
(cd "$tmp/srv" && "$real_sha" link705-1.4-update.tar.gz > SHA256SUMS)
upd run; rc=$?
[ $rc -eq 1 ] || fail "member outside: exit $rc"
case "$(cat "$status")" in "failed: "*"outside its folder"*) ;; *) fail "member outside: status $(cat "$status")" ;; esac
[ ! -e "$root/var/lib/link705/evil" ] && [ ! -e "$staging/evil" ] || fail "member outside: unpacked"
grep -q -E '^(set-mode|install-card)' "$tmp/calls" && fail "member outside: $(calls)"
ok "an update file with a member outside its tree is refused before unpacking"
update_file 1.4 2026-10-06 "$k1 $k2"

# Signals: TERM while downloading, and while installing.
card; : > "$tmp/dl-sleeps"
env PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib" bash "$script" run >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -e "$tmp/dl-started" ] && break; sleep 0.2; done
[ -e "$tmp/dl-started" ] || fail "TERM: the download never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ $rc -ne 0 ] || fail "TERM in the download: exit 0"
case "$(cat "$status")" in "failed: "*) ;; *) fail "TERM in the download: status $(cat "$status")" ;; esac
grep -q '^set-mode' "$tmp/calls" && fail "TERM in the download: set-mode called"
staging_empty || fail "TERM in the download: staging left"
closed || fail "TERM in the download: card left open"
sleep 0.3; pgrep -f "sleep 307" >/dev/null && { pkill -f "sleep 307"; fail "TERM: curl still alive"; }
card; : > "$tmp/install-sleeps"
env PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib" bash "$script" run >"$tmp/out" 2>"$tmp/err" &
bp=$!
for _ in $(seq 50); do [ -e "$tmp/install-started" ] && break; sleep 0.2; done
[ -e "$tmp/install-started" ] || fail "TERM: the install never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ $rc -ne 0 ] || fail "TERM in the install: exit 0"
case "$(cat "$status")" in "failed: "*) ;; *) fail "TERM in the install: status $(cat "$status")" ;; esac
[ -e "$marker" ] || fail "TERM in the install: the marker is gone"
[ -e "$staging/link705-1.4-update.tar.gz" ] || fail "TERM in the install: the staged file is gone"
[ "$(steps)" = "download $dlbase/SHA256SUMS|download $dlbase/link705-1.4-update.tar.gz|set-mode standby|install-card|" ] || fail "TERM in the install: steps $(steps)"
closed || fail "TERM in the install: card left open"
sleep 0.3; pgrep -f "sleep 309" >/dev/null && { pkill -f "sleep 309"; fail "TERM: install-card still alive"; }
ok "TERM while downloading: staging emptied, card closed, no set-mode; TERM while installing: the marker and the staged file kept for the next start, card closed, no reboot"

# --- the switch ---
sw="$root/etc/link705/updates"
rm -f "$sw"; release v1.4-build.22 notes link705-1.4-update.tar.gz SHA256SUMS
check; rc=$?
[ $rc -eq 2 ] || fail "check while off: exit $rc"
grep -q -F "updates are switched off: switch them on on the Main page" "$tmp/err" || fail "check while off: $(cat "$tmp/err")"
grep -q '^curl' "$tmp/calls" && fail "check while off: looked up: $(calls)"
card; rm -f "$sw"
upd start; rc=$?
[ $rc -eq 2 ] && grep -q -F "updates are switched off" "$tmp/err" || fail "start while off: exit $rc: $(cat "$tmp/err")"
grep -q '^systemctl start' "$tmp/calls" && fail "start while off: the unit was started"
card; echo off > "$sw"
upd start; rc=$?
[ $rc -eq 2 ] || fail "start with the file saying off: exit $rc"
card; rm -f "$sw"; ln -s /dev/null "$sw"
upd start; rc=$?
[ $rc -eq 2 ] || fail "start with the file a link: exit $rc"
card; rm -f "$sw"
upd run; rc=$?
[ $rc -eq 1 ] || fail "run while off: exit $rc"
[ "$(cat "$status")" = "failed: updates are switched off; nothing was installed" ] || fail "run while off: status $(cat "$status")"
grep -q -E '^(curl|set-mode|install-card|power)' "$tmp/calls" && fail "run while off: $(calls)"
ok "while updates are off (no file, \"off\" or a link): check and start are refused with exit 2, run begins nothing"
card; rm -f "$tmp/enabled.qft8-bridge"; good_marker; rm -f "$sw"
upd run; rc=$?
[ $rc -eq 0 ] || fail "marker while off: exit $rc: $(cat "$status")"
[ "$(steps)" = "set-mode standby|install-card|set-mode bridge|power reboot|" ] || fail "marker while off: steps $(steps)"
card; good_marker; rm -f "$sw"
upd resume; rc=$?
[ "$(calls)" = "systemctl start --no-block link705-update.service|" ] || fail "resume while off: $(calls)"
ok "an update cut short is finished whatever the switch says: resume starts it, run installs it"
card; rm -f "$sw"
upd on; rc=$?
[ $rc -eq 0 ] || fail "on: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$sw")" = on ] || fail "on: file $(cat "$sw")"
[ "$(stat -c %a "$sw" 2>/dev/null || stat -f %Lp "$sw")" = 644 ] || fail "on: mode"
grep -q 'remount,rw' "$tmp/calls" || fail "on: the card was not opened: $(calls)"
grep -q -E '^chown root:root .*updates\.' "$tmp/calls" || fail "on: not given to root: $(calls)"
closed || fail "on: the card was left open"
upd on; rc=$?
[ $rc -eq 0 ] && [ "$(cat "$sw")" = on ] || fail "on twice: exit $rc"
ok "on: /etc/link705/updates says on (644), written with the card open, which is closed again; twice is fine"
card
upd off; rc=$?
[ $rc -eq 0 ] || fail "off: exit $rc: $(cat "$tmp/err")"
[ ! -e "$sw" ] || fail "off: the file is left"
closed || fail "off: the card was left open"
: > "$tmp/calls"
upd off; rc=$?
[ $rc -eq 0 ] || fail "off twice: exit $rc"
grep -q 'remount' "$tmp/calls" && fail "off when already off: the card was opened: $(calls)"
ok "off: the file is removed with the card open, then closed; off again changes nothing"
card; echo active > "$tmp/active.link705-update.service"
upd off; rc=$?
[ $rc -eq 2 ] && grep -q -F "an update is in progress" "$tmp/err" || fail "off while the unit runs: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$sw")" = on ] || fail "off while the unit runs: the file changed"
card; good_marker
upd off; rc=$?
[ $rc -eq 2 ] && [ "$(cat "$sw")" = on ] || fail "off with a marker: exit $rc"
card; : > "$tmp/update-busy"
upd off; rc=$?
[ $rc -eq 2 ] && [ "$(cat "$sw")" = on ] || fail "off with update.lock held: exit $rc"
grep -q 'remount' "$tmp/calls" && fail "off refused: the card was opened: $(calls)"
ok "off is refused while an update is in progress (its unit, its marker, update.lock), nothing changed"

# --- the Betas switch ---
bf="$root/etc/link705/update-betas"
for w in on off; do
  card
  upd "betas-$w"; rc=$?
  [ $rc -eq 0 ] || fail "betas-$w: exit $rc: $(cat "$tmp/err")"
  [ "$(cat "$bf")" = "$w" ] || fail "betas-$w: file $(cat "$bf")"
  [ "$(stat -c %a "$bf" 2>/dev/null || stat -f %Lp "$bf")" = 644 ] || fail "betas-$w: mode"
  [ -e "$latest" ] && [ ! -s "$latest" ] || fail "betas-$w: the answer looked up is kept: $(cat "$latest")"
  closed || fail "betas-$w: the card was left open"
done
ok "betas-on and betas-off: /etc/link705/update-betas says on or off (644), written with the card open; the answer looked up is emptied"
card; echo active > "$tmp/active.link705-update.service"
upd betas-on; rc=$?
[ $rc -eq 2 ] && grep -q -F "an update is in progress" "$tmp/err" || fail "betas-on while the unit runs: exit $rc"
[ ! -e "$bf" ] || fail "betas-on while the unit runs: saved"
[ -s "$latest" ] || fail "betas-on while the unit runs: the answer was emptied"
card; : > "$tmp/update-busy"
upd betas-off; rc=$?
[ $rc -eq 2 ] && [ ! -e "$bf" ] || fail "betas-off with update.lock held: exit $rc"
ok "the Betas switch is refused while an update is in progress, nothing changed"

# --- resume ---
card
upd resume; rc=$?
[ $rc -eq 0 ] || fail "resume without a marker: exit $rc"
[ ! -s "$tmp/calls" ] || fail "resume without a marker: $(calls)"
card; good_marker
upd resume; rc=$?
[ $rc -eq 0 ] || fail "resume with a marker: exit $rc"
[ "$(calls)" = "systemctl start --no-block link705-update.service|" ] || fail "resume with a marker: $(calls)"
ok "resume: nothing without a marker; with one it starts link705-update.service"

# --- the units ---
u="$repo/deploy/link705-update.service"; r="$repo/deploy/link705-update-resume.service"
for l in Type=oneshot After=link705-net.service 'ExecStart=/usr/local/lib/link705/update run'; do
  grep -q -x "$l" "$u" || fail "link705-update.service: no line $l"
done
grep -q '^WantedBy=' "$u" && fail "link705-update.service is wanted at boot"
for l in Type=oneshot After=link705-net.service 'ExecStart=/usr/local/lib/link705/update resume' WantedBy=multi-user.target; do
  grep -q -x "$l" "$r" || fail "link705-update-resume.service: no line $l"
done
ok "the units: link705-update.service runs the update and is not wanted at boot; link705-update-resume.service resumes at boot"

env PATH="$tmp/bin:$PATH" bash "$script" start extra >"$tmp/out" 2>"$tmp/err"; [ $? -eq 2 ] || fail "start extra: not exit 2"
grep -q -F "usage: update check|start|run|resume|on|off|betas-on|betas-off" "$tmp/err" || fail "usage: $(cat "$tmp/err")"
ok "the usage names check, start, run, resume, on, off, betas-on and betas-off"
echo "all update tests passed"
