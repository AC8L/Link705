#!/usr/bin/env bash
# The card's licence list, deploy/licenses/THIRD-PARTY-LICENSES.txt: each
# library named as built into a program has its text there, each text is named,
# and a text that the packages have too is the same in both. Run:
# bash scripts/licenses_test.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "no temporary folder"
finished=no
clean_up() {
  local rc=$?
  rm -rf "${tmp:?}"
  [ "$finished" = yes ] || [ "$rc" -ne 0 ] || exit 1
}
trap clean_up EXIT
export LC_ALL=C

card=$repo/deploy/licenses/THIRD-PARTY-LICENSES.txt
packages=$repo/packaging/common/licenses/libraries-NOTICES.txt
for f in "$card" "$packages"; do [ -s "$f" ] || fail "$f is missing"; done

# listed <list>: "PROGRAM: NAME (LICENCE)" for each line of its part of names.
listed() {
  awk "/^Built into the card's programs\$/"' { on = 1; next } on && /^[^ ]/ { on = 0 }
    on && /^  In / { program = substr($0, 6); next }
    on && /^    [^ ]/ { line = substr($0, 5); at = match(line, /   */)
      if (!at) { print "no licence: " line; next }
      print program ": " substr(line, at + RLENGTH) " (" substr(line, 1, at - 1) ")" }' "$1" | sort
}
# headings <list>: the same for each heading of a text.
headings() {
  awk '/^-+$/ && length($0) == 72 { heading = !heading; n = 0; next } !heading { next }
    /^In / { name[++n] = substr($0, 4); next }
    n && /^https?:\/\/[^ ]+ \(.*\)$/ { sub(/^[^ ]+ /, ""); for (i = 1; i <= n; i++) print name[i] " " $0; n = 0; next }
    { print "not a heading: " $0 }' "$1" | sort
}
# same <list>: exit 0 if the names and the headings are the same.
same() { listed "$1" > "$tmp/names"; headings "$1" > "$tmp/headings"; diff "$tmp/names" "$tmp/headings" > "$tmp/diff"; }
# plant <what> <file>: the file has to differ from the card's list.
plant() { ! cmp -s "$card" "$2" || fail "$1 could not be tried: the list does not have the line it changes"; }

listed "$card" > "$tmp/listed"
[ "$(wc -l < "$tmp/listed")" -ge 40 ] || fail "the list's names were not found: $(cat "$tmp/listed")"
[ -z "$(uniq -d "$tmp/listed")" ] || fail "listed twice: $(uniq -d "$tmp/listed")"
for p in link705d benchprobe capdump varanny xara rigctl rigctld; do
  sed 's/: .*//' "$tmp/listed" | grep -qw "$p" || fail "the list names nothing in $p"
done
grep -q '^  Hamlib, for Hamlib Streaming (Experimental)' "$card" && grep -q 'deploy/hamlib-stream.source' "$card" &&
  grep -q 'hamlib-stream-COPYING.LIB' "$card" || fail "the list does not name the second Hamlib, its source and its licences"
# entry <list> <start>: the entry that begins with <start>, up to the next one
# after its links.
entry() {
  awk -v start="$2" 'index($0, start) == 1 { on = 1; print; next }
    on && links && /^  [^ ]/ { exit }
    on && /^[^ ]/ { exit }
    on && /^    https/ { links = 1 }
    on' "$1"
}
# stream_commit <list>: the commits its paragraph on the second Hamlib names.
stream_commit() { entry "$1" '  Hamlib, for Hamlib Streaming (Experimental)' | grep -o -w -E '[0-9a-f]{40}'; }
pin=$(sed -n 's/^COMMIT=//p' "$repo/deploy/hamlib-stream.source")
[[ "$pin" =~ ^[0-9a-f]{40}$ ]] || fail "deploy/hamlib-stream.source names no commit"
found=$(stream_commit "$card")
[ -n "$found" ] || fail "the list's paragraph on the second Hamlib names no commit; deploy/hamlib-stream.source has $pin"
[ "$found" = "$pin" ] || fail "the list's paragraph on the second Hamlib names $found, and deploy/hamlib-stream.source has $pin"
other=$(printf '%s' "$pin" | tr '0-9a-f' '1-9a-f0')
sed "s/$pin/$other/" "$card" > "$tmp/other-commit"
plant "another commit of the second Hamlib" "$tmp/other-commit"
[ "$(stream_commit "$tmp/other-commit")" = "$other" ] || fail "another commit of the second Hamlib is not seen"
sed "s/$pin/a commit/" "$card" > "$tmp/no-commit"
[ -z "$(stream_commit "$tmp/no-commit")" ] || fail "a paragraph that names no commit of the second Hamlib is not seen"
ok "the list names the commit of the second Hamlib that deploy/hamlib-stream.source pins"
# What this project changed in it, and Avahi's client library, linked into that
# rigctld: where it comes from, its licence, whose text is the second Hamlib's
# COPYING.LIB, and the two files with its version and its copyright notice.
# Whole phrases, so that each fails when its own words go.
stream_entry=$(entry "$card" '  Hamlib, for Hamlib Streaming (Experimental)' | tr '\n' ' ' | sed 's/   */ /g')
for w in "a sound card stream source, a guard in rigctld and rigctld's announcement on the network by DNS-SD (--announce), added by this project" \
  "Avahi's client library, LGPL-2.1-or-later, is linked into hamlib-stream/rigctld, from Debian 13's package libavahi-client-dev (source package avahi)" \
  'its licence text is the LGPL in hamlib-stream-COPYING.LIB' \
  'The version of Avahi linked in is named in hamlib-stream-AVAHI-VERSION' \
  'its copyright notice is hamlib-stream-AVAHI-COPYRIGHT, both beside this file' \
  "Debian's source for that version is at https://sources.debian.org/src/avahi/"; do
  printf '%s\n' "$stream_entry" | grep -q -F -- "$w" || fail "the list's paragraph on the second Hamlib does not say: $w"
done
ok "the list says what was added to the second Hamlib, and names Avahi's client library as linked into its rigctld, from libavahi-client-dev, LGPL-2.1-or-later, with its version's and its copyright notice's files and Debian's source"
# TCIBridge, which comes with the card: its entry, its licence and its pin.
bridge_entry() { entry "$1" '  TCIBridge '; }
bridge_commit() { bridge_entry "$1" | grep -o -w -E '[0-9a-f]{40}'; }
[ -f "$repo/deploy/licenses/tcibridge-LICENSE" ] || fail "deploy/licenses/tcibridge-LICENSE is missing"
[ "$(head -n 1 "$repo/deploy/licenses/tcibridge-LICENSE")" = 'BSD 3-Clause License' ] || fail "tcibridge-LICENSE does not begin 'BSD 3-Clause License'"
grep -q -F 'Copyright (c) 2026, Chris Olson' "$repo/deploy/licenses/tcibridge-LICENSE" || fail "tcibridge-LICENSE does not name Chris Olson"
for w in 'Chris Olson' AC9KH 'BSD 3-Clause' tcibridge-LICENSE deploy/tcibridge.source https://github.com/AC8L/TCIBridge 'branch link705' /usr/local/bin/tci-bridge; do
  bridge_entry "$card" | tr '\n' ' ' | sed 's/   */ /g' | grep -q -F -- "$w" || fail "the list's entry on TCIBridge does not name $w"
done
awk '/^Not included; downloaded/ { on = 1; next } on && /^[^ ]/ { exit } on' "$card" | grep -q -i tcibridge &&
  fail "the list still has TCIBridge under what is not included"
pin=$(sed -n 's/^COMMIT=//p' "$repo/deploy/tcibridge.source")
[[ "$pin" =~ ^[0-9a-f]{40}$ ]] || fail "deploy/tcibridge.source names no commit"
found=$(bridge_commit "$card")
[ "$found" = "$pin" ] || fail "the list's entry on TCIBridge names '$found', and deploy/tcibridge.source has $pin"
other=$(printf '%s' "$pin" | tr '0-9a-f' '1-9a-f0')
sed "s/$pin/$other/" "$card" > "$tmp/other-bridge"
plant "another commit of TCIBridge" "$tmp/other-bridge"
[ "$(bridge_commit "$tmp/other-bridge")" = "$other" ] || fail "another commit of TCIBridge is not seen"
ok "the list has TCIBridge among the included programs, with its licence and the commit that deploy/tcibridge.source pins"
# The modules of the card's own Go programs, with the versions of go.mod.
awk '/^\t/ && $2 ~ /^v/ { print $1 " " $2 }' "$repo/go.mod" > "$tmp/modules"
[ -s "$tmp/modules" ] || fail "go.mod's modules were not found"
grep -E '^[^:]*(link705d|benchprobe|capdump)' "$tmp/listed" > "$tmp/own"
while IFS= read -r m; do
  grep -qF ": $m (" "$tmp/own" || fail "the list does not name $m of go.mod"
done < "$tmp/modules"
ok "the list names the libraries of each program, and the modules of go.mod with their versions"

same "$card" || fail "the list and its texts do not name the same (< the list, > the texts): $(cat "$tmp/diff")"
grep -v '^In capdump: github.com/gopacket' "$card" > "$tmp/no-text"
plant "a name without its text" "$tmp/no-text"
same "$tmp/no-text" && fail "a name without its text is not seen"
grep -v '^    .*  github.com/gopacket' "$card" > "$tmp/no-name"
plant "a text without its name" "$tmp/no-name"
same "$tmp/no-name" && fail "a text without its name is not seen"
grep -nE '^Not listed|without its text' "$card" >&2 && fail "the list names a part without its text"
ok "each library the card's list names has its text, and each text is named"

# compare <the packages' notices> <the card's list> [<name>]: a line for each
# text that is empty, is not the packages' text of that name, or is only in one
# of them; with a name, the card's text of that name instead.
# Where a licence can be chosen, the packages have the text of each, with a
# line "- - -" between them or a line that names the Apache text at the end of
# the file. There the card has the MIT one of these texts, whole.
compare() {
  awk -v show="${3-}" '
    function trim(b) { sub(/^\n+/, "", b); sub(/\n+$/, "", b); return b }
    function keep(  i) {
      for (i = 1; i <= n; i++) if (file == 1) theirs[name[i]] = trim(body); else ours[name[i]] = trim(body)
      n = 0; body = ""
    }
    function chosen(b,  part, k, i) {
      sub(/\nSee the text of the Apache License 2\.0 \([A-Z]\), at the end of this file\.$/, "", b)
      k = split(b, part, /\n(- )+-\n/)
      if (k == 1) return trim(b)
      for (i = 1; i <= k; i++) if (part[i] ~ /Permission is hereby granted, free of charge/) return trim(part[i])
      return ""
    }
    FNR == 1 { if (file) keep(); file++; heading = 0; n = 0; body = "" }
    (/^-+$/ || /^=+$/) && length($0) == 72 { if (!heading) keep(); heading = !heading; next }
    heading && /^In / { sub(/^In [^:]*: /, ""); sub(/, (Linux|go1\.[0-9.]+|1\.[0-9.]+)$/, ""); name[++n] = $0; next }
    heading && /^Text of / { name[++n] = $0; next }
    heading { next }
    { body = body $0 "\n" }
    END { keep()
      if (show != "") { print ours[show]; exit }
      for (k in ours) {
        if (ours[k] == "") print "no text: " k
        else if (!(k in theirs)) print "only the card: " k
        else if (ours[k] != theirs[k] && ours[k] != chosen(theirs[k])) print "another text: " k
      }
      for (k in theirs) if (!(k in ours) && k !~ /, Mac$/ && k !~ /^Text of the Apache/) print "only the packages: " k
    }' "$1" "$2"
}
# capdump is not in the packages.
printf '%s\n' 'only the card: github.com/gopacket/gopacket v1.8.1' 'only the card: golang.org/x/net v0.55.0' > "$tmp/want"
compare "$packages" "$card" | sort > "$tmp/found"
diff "$tmp/want" "$tmp/found" >&2 || fail "the card's texts and the packages' differ (> found)"

# seen <name>: the planted list has another text of that name, and no other fault.
seen() {
  plant "a change in the text of $1" "$tmp/planted"
  compare "$packages" "$tmp/planted" | grep -vxF -f "$tmp/want" > "$tmp/found"
  [ "$(cat "$tmp/found")" = "another text: $1" ] || fail "a change in the text of $1 is not seen: $(cat "$tmp/found")"
}
# after <heading> <awk>: the card's list, with awk's change below that heading.
after() { awk -v h="$1" '$0 == h { on = 1 } '"$2"' { print }' "$card" > "$tmp/planted"; }
after 'In benchprobe: go.bug.st/serial v1.8.0' 'on && /^Copyright/ { on = 0; next }'
seen 'go.bug.st/serial v1.8.0'
after 'In rigctl and rigctld: cJSON 1.7.15 (lib/cJSON.c)' 'on && /THE SOFTWARE IS PROVIDED/ { on = 0; cut = 1 } /^-+$/ { cut = 0 } cut { next }'
seen 'cJSON 1.7.15 (lib/cJSON.c)'
after 'In xara: libc 0.2.191' 'on && /^Copyright/ { on = 0; next }'
seen 'libc 0.2.191'
after 'In xara: adler2 2.0.1' 'on && sub(/free of charge/, "for a charge") { on = 0 }'
seen 'adler2 2.0.1'
ok "a text that the packages have too is the same in both; a lost line, a lost paragraph and a changed word are seen"

# The two others have the checksums of the LICENSE files of their modules.
sums() {
  compare "$packages" "$1" 'github.com/gopacket/gopacket v1.8.1' | cksum
  compare "$packages" "$1" 'golang.org/x/net v0.55.0' | cksum
}
printf '%s\n' '3782592615 1555' '1288326327 1453' > "$tmp/sums"
sums "$card" | diff "$tmp/sums" - >&2 || fail "a text of capdump's libraries has changed (> found)"
for h in 'In capdump: github.com/gopacket/gopacket v1.8.1' 'In capdump: golang.org/x/net v0.55.0'; do
  after "$h" 'on && sub(/must retain/, "may retain") { on = 0 }'
  plant "a change below $h" "$tmp/planted"
  sums "$tmp/planted" | cmp -s "$tmp/sums" - && fail "a changed word is not seen below: $h"
done
ok "the texts of capdump's own libraries are those of their modules, and a changed word is seen"

# A text named as at the end of the file is there, and no other.
sed -n 's/^See the text \(.*\), at the end of this file\.$/\1/p' "$card" | sort -u > "$tmp/used"
sed -n 's/^Text \(.*\):$/\1/p' "$card" | sort > "$tmp/there"
[ -s "$tmp/used" ] && diff "$tmp/used" "$tmp/there" >&2 || fail "a text at the end is missing or not used (< used, > there)"
ok "the text at the end of the list is there"
finished=yes
echo "all licence tests passed"
