#!/usr/bin/env bash
# Tests for stage.sh with a pretend PROGRAMS folder: the tree of each kind of
# package, what must be in none, and what is refused. Trees are staged from
# this repository, and from a copy of its parts with things planted in it.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
script="$here/stage.sh"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT
export PYTHONDONTWRITEBYTECODE=1

[ -f "$script" ] || fail "packaging/common/stage.sh is missing"

# The pretend programs. Their modes are not the tree's.
programs="$tmp/programs"
mkdir -p "$programs"/{bin,hamlib,pylib/flask/__pycache__,tools,python/bin,python/lib}
for p in bin/{varanny,xara,benchprobe} hamlib/{rigctl,rigctld} tools/{bash,arecord} python/bin/python3.13; do
  printf '#!/bin/sh\necho %s\n' "$p" > "$programs/$p"; chmod 700 "$programs/$p"
done
for p in hamlib/{COPYING,COPYING.LIB,.stamp,hamlib-0123456789012345678901234567890123456789.tar} \
  pylib/flask/{__init__.py,__pycache__/x.pyc} python/lib/os.py .stamp; do
  echo "$p" > "$programs/$p"
done
printf '2060\tLab599 TX-500MP\n' > "$programs/hamlib/models.txt"
ln -s python3.13 "$programs/python/bin/python3"
ln -s ../lib "$programs/python/bin/lib"
chmod 666 "$programs/pylib/flask/__init__.py"

# stage ARG...: stage.sh of $from (this repository, or the copy).
from=$repo
stage() { bash "$from/packaging/common/stage.sh" "$@" >"$tmp/out" 2>&1; rc=$?; }
# good ARG...: a run that must do it, and says nothing.
good() { stage "$@"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/out" ] || fail "stage.sh $*: exit $rc: $(cat "$tmp/out")"; }
if stat -c %a / >/dev/null 2>&1; then mode_name=(-c '%a %n'); else mode_name=(-f '%Lp %N'); fi
# tree DIR: every path below DIR with its mode, a link with its target.
tree() {
  (cd "$1" && find . -mindepth 1 -type d -exec stat "${mode_name[@]}" {} + | sed 's|$|/|' &&
    find . -type f -exec stat "${mode_name[@]}" {} + &&
    find . -type l | while IFS= read -r l; do echo "link $l -> $(readlink "$l")"; done &&
    find . -mindepth 1 ! -type d ! -type f ! -type l | sed 's|^|neither |') | sed 's|^\([^ ]*\) \./|\1 |' | LC_ALL=C sort
}
sums() { (cd "$repo" && find deploy web/link705web tci/link705tci station/link705station packaging LICENSE VERSION \
  -name __pycache__ -prune -o -type f -exec cksum {} + | LC_ALL=C sort); }
sums > "$tmp/before"; [ -s "$tmp/before" ] || fail "the repository's files cannot be read"

# MODE FOLDER NAME...: FOLDER with mode 755, and each NAME in it with MODE.
expand() {
  local mode folder names n
  while read -r mode folder names; do
    echo "755 $folder"
    for n in $names; do echo "$mode $folder$n"; done
  done | LC_ALL=C sort -u
}
cat > "$tmp/both" <<'EOT'
755 bin/ benchprobe varanny xara
755 lib/ radio-config tci-precheck tci-run varanny-cat varanny-modem varanny-precheck varanny-run
644 lib/ tci-lib.sh
755 lib/hamlib/ rigctl rigctld
755 lib/station/
644 lib/station/link705station/ __init__.py __main__.py log.py paths.py procs.py runner.py serve.py
644 lib/station/link705station/ sound.py state.py station.py system.py
755 lib/tci/
644 lib/tci/link705tci/ __init__.py __main__.py audio.py cat_lab599.py cat_rigctl.py catbase.py detect.py
644 lib/tci/link705tci/ frames.py main.py protocol.py ptt.py rigctld.py rigstatus.py safety.py serialport.py server.py
644 lib/tci/link705tci/ wsproto.py
755 lib/web/
644 lib/web/link705web/ __init__.py app.py card.py editions.py grid.py
644 lib/web/link705web/static/ apple-touch-icon.png icon-32.png logo.svg radio.js style.css
644 lib/web/link705web/templates/ base.html confirm.html factory_reset.html gps.html hamlib.html initialize.html main.html
644 lib/web/link705web/templates/ message.html qft8.html radio.html sound.html ssh.html tailscale.html tci.html
644 lib/web/link705web/templates/ update.html varanny.html wifi.html
644 share/ hamlib-models.txt kind varanny-asound.conf version
644 share/defaults/ station.conf tci.env varanny.env
644 share/licenses/ LICENSE THIRD-PARTY-LICENSES.txt hamlib-COPYING hamlib-COPYING.LIB libraries-NOTICES.txt
644 share/licenses/ varanny-LICENSE xara-LICENSE
644 share/radios/ qmx.model tx500mp.model
EOT
cat > "$tmp/own" <<'EOT'
755 lib/pylib/
644 lib/pylib/flask/ __init__.py
755 python/
755 python/bin/ python3.13
644 python/lib/ os.py
755 tools/ arecord bash
EOT
printf 'link python/bin/%s\n' 'lib -> ../lib' 'python3 -> python3.13' > "$tmp/links"
# is_tree KIND DIR: DIR is exactly the tree of KIND.
is_tree() {
  local licences="$from/packaging/$1/licenses"
  { cat "$tmp/both"
    [ "$1" = deb ] || cat "$tmp/own"
    [ "$1" = deb ] || [ ! -d "$licences" ] || echo "644 share/licenses/ $(ls "$licences" | tr '\n' ' ')"
  } | expand > "$tmp/wanted"
  [ "$1" = deb ] || LC_ALL=C sort -o "$tmp/wanted" "$tmp/wanted" "$tmp/links"
  tree "$2" > "$tmp/is"
  diff "$tmp/wanted" "$tmp/is" >&2 || fail "$2 is not the tree it should be (< wanted, > is)"
}

deb="$tmp/deb"
# A caller's umask changes no mode.
(umask 077; bash "$script" linux-arm64 deb "$programs" "$deb") || fail "deb: exit $?"
is_tree deb "$deb"
good linux-amd64 deb "$programs" "$tmp/deb-amd64" 1.5+abc1234
is_tree deb "$tmp/deb-amd64"
ok "deb: the tree is exactly this list"

# same FILE STAGED: STAGED, a path of the deb's tree, is FILE.
same() { cmp "$1" "$deb/$2" || fail "$2 is not $1"; }
for p in varanny xara benchprobe; do same "$programs/bin/$p" "bin/$p"; done
for p in rigctl rigctld; do same "$programs/hamlib/$p" "lib/hamlib/$p"; done
same "$programs/hamlib/models.txt" share/hamlib-models.txt
for p in COPYING COPYING.LIB; do same "$programs/hamlib/$p" "share/licenses/hamlib-$p"; done
for p in tci-run tci-precheck varanny-run varanny-modem varanny-cat varanny-precheck; do
  same "$repo/deploy/helpers/$p.sh" "lib/$p"
done
same "$repo/deploy/helpers/tci-lib.sh" lib/tci-lib.sh
same "$repo/deploy/helpers/radio-config.py" lib/radio-config
same "$repo/deploy/varanny-asound.conf" share/varanny-asound.conf
for p in tci varanny; do same "$repo/deploy/$p.env.example" "share/defaults/$p.env"; done
same "$here/station.conf" share/defaults/station.conf
same "$repo/LICENSE" share/licenses/LICENSE
for p in xara varanny; do same "$repo/deploy/licenses/$p-LICENSE" "share/licenses/$p-LICENSE"; done
same "$here/THIRD-PARTY-LICENSES.txt" share/licenses/THIRD-PARTY-LICENSES.txt
same "$here/licenses/libraries-NOTICES.txt" share/licenses/libraries-NOTICES.txt
same "$repo/VERSION" share/version
for p in web/link705web tci/link705tci station/link705station; do
  diff -r -x __pycache__ -x .DS_Store "$repo/$p" "$deb/lib/$p" >&2 || fail "lib/$p is not $p"
done
for f in "$repo"/deploy/radios/*; do same "$f" "share/radios/${f##*/}"; done
[ "$(cat "$tmp/deb-amd64/share/version")" = 1.5+abc1234 ] || fail "version is not the text given"
ok "each file is the repository's or PROGRAMS'; version is VERSION, or the text given; every radio's model is there"

good linux-arm64 appimage "$programs" "$tmp/appimage"; is_tree appimage "$tmp/appimage"
good linux-amd64 appimage "$programs" "$tmp/appimage-amd64"; is_tree appimage "$tmp/appimage-amd64"
good darwin-arm64 mac "$programs" "$tmp/mac"; is_tree mac "$tmp/mac"
for k in deb appimage mac; do [ "$(cat "$tmp/$k/share/kind")" = $k ] || fail "kind is not $k"; done

# refused WHY ARG...: exit 2 with a message, and no DEST (the 4th argument).
refused() {
  local why=$1; shift
  stage "$@"
  [ "$rc" -eq 2 ] && [ -s "$tmp/out" ] || fail "$why: exit $rc, not 2: $(cat "$tmp/out")"
  [ ! -e "$tmp/none" ] || fail "$why: a refused run made DEST"
}
for part in python pylib tools; do
  mv "$programs/$part" "$tmp/away"
  refused "appimage without $part" linux-arm64 appimage "$programs" "$tmp/none"
  refused "mac without $part" darwin-arm64 mac "$programs" "$tmp/none"
  mkdir "$programs/$part"; refused "appimage with an empty $part" linux-arm64 appimage "$programs" "$tmp/none"
  rmdir "${programs:?}/${part:?}"
  good linux-arm64 deb "$programs" "$tmp/deb-without-$part"
  mv "$tmp/away" "$programs/$part"
done
ok "appimage and mac: python, pylib and tools too, and refused without them"

# What no tree may hold. All of deploy/ is the card's but what is named here,
# so a helper, unit or rule added later is covered. Of each file its name in
# the repository and its installed name, without .sh or .py, are forbidden.
ours="helpers/tci-run.sh helpers/tci-lib.sh helpers/tci-precheck.sh helpers/varanny-run.sh helpers/varanny-modem.sh
  helpers/varanny-cat.sh helpers/varanny-precheck.sh helpers/radio-config.py radios/qmx.model radios/tx500mp.model
  tci.env.example varanny.env.example varanny-asound.conf licenses/xara-LICENSE licenses/varanny-LICENSE
  licenses/THIRD-PARTY-LICENSES.txt"
(cd "$repo/deploy" && find . -type f ! -name .DS_Store) | sed 's|^\./||' | LC_ALL=C sort > "$tmp/deploy"
for f in $ours; do echo "$f"; done | LC_ALL=C sort > "$tmp/ours"
[ -z "$(LC_ALL=C comm -13 "$tmp/deploy" "$tmp/ours")" ] || fail "deploy/ lacks a file a package needs"
LC_ALL=C comm -23 "$tmp/deploy" "$tmp/ours" > "$tmp/cards"
# TCIBridge's stand-ins have the names of the programs they stand for. They are
# found by what is in them, below.
grep -v '^tcibridge-bin/' "$tmp/cards" | sed -e 's|.*/||' -e p -e 's/\.sh$//' -e 's/\.py$//' > "$tmp/names"
printf '%s\n' install-card install-card.sh >> "$tmp/names"
# The helpers of the sudo rules.
sed -n 's|^link705web .*NOPASSWD: /usr/local/lib/link705/\([^ ]*\).*|\1|p' "$repo/deploy/link705-web.sudoers" |
  LC_ALL=C sort -u > "$tmp/sudo"
[ "$(wc -l < "$tmp/sudo")" -ge 10 ] || fail "the helpers of link705-web.sudoers were not found"
cat "$tmp/sudo" >> "$tmp/names"
# The helpers of the design's rows that do not say yes, a * standing for the
# files of deploy/ it fits. The design and CLAUDE.md are not published.
design="$repo/docs/2026-12-28-packages-design.md" said=
if [ -f "$design" ] || [ -f "$repo/CLAUDE.md" ]; then
  awk -F'|' '/^### /{ on = /launchers and helpers/ } on && /^\| *`/ && $4 !~ /^ *yes/ { print $2 }' "$design" |
    grep -o '`[^`]*`' | tr -d '`' > "$tmp/design"
  [ "$(wc -l < "$tmp/design")" -ge 20 ] && grep -qx card-lib.sh "$tmp/design" && grep -qx set-mode "$tmp/design" ||
    fail "the design's rows were not found: $(cat "$tmp/design")"
  while IFS= read -r glob; do
    case "$glob" in
      *'*')
        while IFS= read -r n; do case "$n" in $glob) echo "$n" ;; esac; done < "$tmp/names" > "$tmp/fits"
        [ -s "$tmp/fits" ] || fail "the design's $glob fits no file of deploy/" ;;
      *) echo "$glob" >> "$tmp/names" ;;
    esac
  done < "$tmp/design"
else
  said="; the design is not in this repository"
fi
LC_ALL=C sort -u -o "$tmp/names" "$tmp/names"
for n in install-card.sh readonly-fstab readonly-fstab.sh card-lib.sh set-mode sound radio link705-web.sudoers; do
  grep -qxF "$n" "$tmp/names" || fail "$n is not among the forbidden names"
done
# Without the first line, which stage.sh may change.
body() { tail -n +2 "$1" | cksum; }
empty=$(cksum < /dev/null)
while IFS= read -r f; do body "$repo/deploy/$f"; done < "$tmp/cards" | grep -vxF "$empty" > "$tmp/bodies"
body "$repo/scripts/install-card.sh" >> "$tmp/bodies"
[ "$(wc -l < "$tmp/bodies")" -gt 60 ] || fail "the card's files were not read"
for k in deb appimage mac; do
  find "$tmp/$k" -type f > "$tmp/files" || fail "$k cannot be listed"
  [ "$(wc -l < "$tmp/files")" -gt 70 ] || fail "$k: too few files listed"
  sed 's|.*/||' "$tmp/files" | LC_ALL=C sort -u > "$tmp/staged-names"
  bad=$(LC_ALL=C comm -12 "$tmp/names" "$tmp/staged-names") && [ -z "$bad" ] || fail "$k holds the card's: $bad"
  while IFS= read -r f; do
    case "$f" in *.service|*.path|*.timer|*.socket|*.rules|*.sudoers) fail "$k holds $f" ;; esac
    sum=$(body "$f") && ! grep -qxF "$sum" "$tmp/bodies" || fail "$k: $f is one of the card's own files"
  done < "$tmp/files"
  grep -rlE 'NOPASSWD|^\[Unit\]|^\[Service\]' "$tmp/$k" > "$tmp/found"; rc=$?
  [ "$rc" -eq 1 ] && [ ! -s "$tmp/found" ] || fail "$k: a sudo rule or a unit (grep $rc): $(cat "$tmp/found")"
done
ok "no install-card.sh, readonly-fstab or card-lib.sh in any tree, and none of the card's root helpers, units or sudo rules ($(wc -l < "$tmp/names" | tr -d ' ') names$said)"

word='(^|[^A-Za-z0-9_-])(sudo|systemctl)([^A-Za-z0-9_-]|$)'
grep -qE "$word" "$deb/lib/web/link705web/card.py" || fail "the search does not find sudo where it is"
for k in deb appimage mac; do
  (cd "$tmp/$k" && find bin lib share -path lib/web -prune -o -path lib/pylib -prune -o -path share/licenses -prune -o -type f -print) > "$tmp/files"
  [ "$(wc -l < "$tmp/files")" -gt 40 ] || fail "$k: too few files listed"
  while IFS= read -r f; do
    grep -nE "$word" "$tmp/$k/$f" > "$tmp/found" 2>&1; rc=$?
    [ "$rc" -eq 1 ] || fail "$k: $f calls sudo or systemctl (grep $rc): $(cat "$tmp/found")"
  done < "$tmp/files"
done
ok "neither the station nor a launcher calls sudo or systemctl"

first() { head -n 1 "$1"; }
[ "$(first "$deb/lib/radio-config")" = '#!/usr/bin/python3 -I' ] || fail "deb: radio-config starts with $(first "$deb/lib/radio-config")"
for k in appimage mac; do
  [ "$(first "$tmp/$k/lib/radio-config")" = '#!/usr/bin/env -S python3 -I' ] || fail "$k: radio-config starts with $(first "$tmp/$k/lib/radio-config")"
  [ "$(body "$tmp/$k/lib/radio-config")" = "$(body "$deb/lib/radio-config")" ] || fail "$k: more than radio-config's first line changed"
  grep -rlE '^#!/usr/bin/python3' "$tmp/$k" > "$tmp/found"; rc=$?
  [ "$rc" -eq 1 ] || fail "$k: the system's Python in (grep $rc): $(cat "$tmp/found")"
  (cd "$deb" && find . -type f ! -path ./lib/radio-config ! -path ./share/kind) > "$tmp/files"
  while IFS= read -r f; do cmp "$deb/$f" "$tmp/$k/$f" || fail "$k: $f is not as in the deb"; done < "$tmp/files"
done
sums > "$tmp/after"
diff "$tmp/before" "$tmp/after" >&2 || fail "staging changed the repository's files"
ok "first lines: as in the repository for the deb, env -S for the others; the repository's files are unchanged"

# In /, since python3 -m looks in the current folder first.
mkdir "$tmp/settings" "$tmp/run" "$tmp/devices"
tree "$deb" > "$tmp/before-run"
(cd / && env -i PATH="$PATH" HOME="$tmp" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$deb/lib/station" \
  python3 -m link705station rx --home "$deb" --settings "$tmp/settings" --run "$tmp/run") > "$tmp/out" 2>&1 ||
  fail "rx: exit $?: $(cat "$tmp/out")"
for f in tci.env varanny.env station.conf; do
  cmp "$deb/share/defaults/$f" "$tmp/settings/$f" || fail "rx did not put the default $f in the settings"
done
# is_choices FILE: JSON with the lists of the Radio tab, here empty.
is_choices() { python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); assert d["ports"] == [] and d["sounds"] == []' "$1"; }
none=(choices "$tmp/no-radio.json" --root "$tmp/devices" --serial-dir "$tmp/devices")
(cd / && python3 -I "$deb/lib/radio-config" "${none[@]}") > "$tmp/json" && is_choices "$tmp/json" ||
  fail "deb: radio-config choices: $(cat "$tmp/json")"
(cd / && "$tmp/appimage/lib/radio-config" "${none[@]}") > "$tmp/json" && is_choices "$tmp/json" ||
  fail "appimage: radio-config choices by its own first line: $(cat "$tmp/json")"
tree "$deb" | diff "$tmp/before-run" - >&2 || fail "running it changed the tree"
ok "the staged tree works"

# A copy of the repository's parts, with things that must not come along.
copy="$tmp/copy"
mkdir -p "$copy/web" "$copy/tci" "$copy/station"
cp -R "$repo/deploy" "$repo/packaging" "$repo/LICENSE" "$repo/VERSION" "$copy/"
cp -R "$repo/web/link705web" "$repo/web/tests" "$copy/web/"
cp -R "$repo/tci/link705tci" "$repo/tci/tests" "$copy/tci/"
cp -R "$repo/station/link705station" "$repo/station/tests" "$copy/station/"
for d in web/link705web web/link705web/templates tci/link705tci station/link705station; do
  mkdir -p "$copy/$d/__pycache__" "$copy/$d/.pytest_cache"
  touch "$copy/$d/__pycache__/x.pyc" "$copy/$d/.pytest_cache/x" "$copy/$d/.DS_Store"
done
echo '#!/bin/sh' > "$copy/deploy/helpers/new-helper.sh"; echo x > "$copy/deploy/licenses/new"
chmod -R a+rwX "$copy"
for k in appimage mac; do
  mkdir -p "$copy/packaging/$k/licenses"; echo "$k" > "$copy/packaging/$k/licenses/of-a-kind"
done
from=$copy
good linux-arm64 deb "$programs" "$tmp/copy-deb"; is_tree deb "$tmp/copy-deb"
good linux-arm64 appimage "$programs" "$tmp/copy-appimage"; is_tree appimage "$tmp/copy-appimage"
good darwin-arm64 mac "$programs" "$tmp/copy-mac"; is_tree mac "$tmp/copy-mac"
for k in appimage mac; do
  [ "$(cat "$tmp/copy-$k/share/licenses/of-a-kind")" = $k ] || fail "$k: the licences are not packaging/$k/licenses"
done
for k in deb appimage mac copy-deb copy-appimage copy-mac; do
  bad=$(find "$tmp/$k" \( -name __pycache__ -o -name '*.pyc' -o -name .pytest_cache -o -name .DS_Store -o -name tests -o -name 'test_*' \
    -o -name '*_test.*' -o -name '*.env.example' \) -print) && [ -z "$bad" ] || fail "$k holds $bad"
  bad=$(find "$tmp/$k" ! -type l \( -perm -020 -o -perm -002 \) -print) && [ -z "$bad" ] || fail "$k: others can write $bad"
done
# failed WHY ARG...: exit 1 with a message, and nothing left at DEST.
failed() {
  local why=$1; shift
  stage "$@"
  [ "$rc" -eq 1 ] && [ -s "$tmp/out" ] || fail "$why: exit $rc, not 1: $(cat "$tmp/out")"
  [ ! -e "$tmp/none" ] || fail "$why: a failed run left DEST"
}
echo outside > "$tmp/outside"
for to in /etc/hosts ../../../outside ../../.. "$programs/python/lib/os.py" nothing; do
  ln -s "$to" "$programs/python/lib/planted"
  failed "a link to $to" linux-arm64 appimage "$programs" "$tmp/none"
  rm "${programs:?}/python/lib/planted"
done
ln -s "$copy/deploy" "$copy/web/link705web/planted"
failed "a link in the pages" linux-arm64 deb "$programs" "$tmp/none"
rm "${copy:?}/web/link705web/planted"
ok "no caches, no tests, no .env.example names, nothing writable by others, no link that leaves the tree"

mv "$copy/deploy/helpers/varanny-cat.sh" "$tmp/away"
failed "a launcher that is missing" linux-arm64 deb "$programs" "$tmp/none"
mv "$tmp/away" "$copy/deploy/helpers/varanny-cat.sh"
from=$repo
ok "a run that fails is exit 1 and leaves no DEST"

mkdir "$tmp/there"; echo mine > "$tmp/there/file"; ln -s nowhere "$tmp/dangling"; echo mine > "$tmp/plain"
for d in there dangling plain; do
  for s in '' / //; do refused "DEST is $d$s" linux-arm64 deb "$programs" "$tmp/$d$s"; done
done
[ "$(ls -A "$tmp/there")" = file ] && [ "$(cat "$tmp/there/file" "$tmp/plain")" = $'mine\nmine' ] && [ ! -e "$tmp/nowhere" ] ||
  fail "a refused run changed DEST"
[ -L "$tmp/dangling" ] || fail "a refused run changed the link"
refused "DEST is /" linux-arm64 deb "$programs" /
good linux-arm64 deb "$programs" "$tmp/slashed//"; is_tree deb "$tmp/slashed"
ok "DEST that exists is refused"

refused "no arguments"
refused "three arguments" linux-arm64 deb "$programs"
refused "six arguments" linux-arm64 deb "$programs" "$tmp/none" 1.5 more
refused "an empty DEST" linux-arm64 deb "$programs" ''
refused "an unknown target" linux-riscv64 deb "$programs" "$tmp/none"
refused "an unknown kind" linux-arm64 rpm "$programs" "$tmp/none"
refused "a deb for the Mac" darwin-arm64 deb "$programs" "$tmp/none"
refused "an AppImage for the Mac" darwin-arm64 appimage "$programs" "$tmp/none"
for t in linux-arm64 linux-amd64; do refused "mac with $t" "$t" mac "$programs" "$tmp/none"; done
refused "no PROGRAMS" linux-arm64 deb "$tmp/no-programs" "$tmp/none"
for p in bin/{varanny,xara,benchprobe} hamlib/{rigctl,rigctld,models.txt,COPYING,COPYING.LIB}; do
  mv "$programs/$p" "$tmp/away"; refused "without $p" linux-arm64 deb "$programs" "$tmp/none"
  grep -qF "$p" "$tmp/out" || fail "without $p: it is not named: $(cat "$tmp/out")"
  : > "$programs/$p"; refused "an empty $p" linux-arm64 deb "$programs" "$tmp/none"
  mv "$tmp/away" "$programs/$p"
done
for v in $'1.5\nevil/x' $'1.5\n' $'\n' $'1.5\t' $'1.5\r' $'1.5\033[1m' $'1.5\177'; do
  refused "a version with a control character ($(printf %q "$v"))" linux-arm64 deb "$programs" "$tmp/none" "$v"
done
ok "refused (exit 2): a version with a line end or another control character"
ok "refused (exit 2): an unknown target or kind, a pair that does not go together, a program missing"

# A DEST below folders that are not there yet, given from the current folder.
(cd "$tmp" && bash "$script" linux-arm64 deb programs new/folder/tree) || fail "a relative DEST: exit $?"
is_tree deb "$tmp/new/folder/tree"
ok "DEST and PROGRAMS may be relative, and DEST's folder is made"

# The two licence files. In the list each line of these parts is
# "    LICENCE  NAME", under "  In PROGRAM". In the notices each text has a
# heading between two rules: a line "In PROGRAM: NAME" or more, and then
# "ADDRESS (LICENCE)".
list="$here/THIRD-PARTY-LICENSES.txt" notices="$here/licenses/libraries-NOTICES.txt"
awk '/^Built into the programs$/ { on = 1; next } on && /^[^ ]/ { on = 0 }
  on && /^  In / { program = substr($0, 6); next }
  on && /^    [^ ]/ { line = substr($0, 5); at = match(line, /   */)
    if (!at) { print "no licence: " line; next }
    print program ": " substr(line, at + RLENGTH) " (" substr(line, 1, at - 1) ")" }' "$list" | LC_ALL=C sort > "$tmp/listed"
awk '/^-+$/ { heading = !heading; n = 0; next } !heading { next }
  /^In / { name[++n] = substr($0, 4); next }
  n && /^https?:\/\/[^ ]+ \(.*\)$/ { sub(/^[^ ]+ /, ""); for (i = 1; i <= n; i++) print name[i] " " $0; n = 0; next }
  n { print "no address and licence: " name[n] }' "$notices" | LC_ALL=C sort > "$tmp/headings"
[ "$(wc -l < "$tmp/listed")" -ge 30 ] || fail "the list's names were not found: $(cat "$tmp/listed")"
[ -z "$(uniq -d "$tmp/listed")" ] || fail "listed twice: $(uniq -d "$tmp/listed")"
diff "$tmp/listed" "$tmp/headings" >&2 || fail "the two licence files do not name the same (< the list, > the notices)"
for p in varanny benchprobe xara 'rigctl and rigctld'; do
  grep -qF "$p: " "$tmp/listed" || fail "the list names nothing in $p"
done
# A text that several share is at the end, once.
grep -o '^See the text .*, at the end of this file\.$' "$notices" | sed -e 's/^See the text //' -e 's/, at the end of this file\.$//' |
  LC_ALL=C sort -u > "$tmp/shared"
sed -n 's/^Text \(.*\):$/\1/p' "$notices" | LC_ALL=C sort > "$tmp/texts"
[ -s "$tmp/shared" ] && diff "$tmp/shared" "$tmp/texts" >&2 || fail "a shared text is missing or not used (< used, > there)"
ok "the licence list and the notices name the same libraries, with the same licences"
echo "all stage tests passed"
