#!/usr/bin/env bash
# Tests for tree.sh with a pretend PROGRAMS folder: the package's whole tree,
# its control file, the unit, the desktop file, the copyright file, and what
# is refused. Trees are made from this repository, and from a copy of its
# parts with another VERSION, other modes and things planted in it.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT
export PYTHONDONTWRITEBYTECODE=1

for f in tree.sh control.in link705.service link705.desktop copyright preinst postinst prerm postrm; do
  [ -f "$here/$f" ] || fail "packaging/deb/$f is missing"
done

# The pretend programs. Their modes are not the tree's.
programs="$tmp/programs"
mkdir -p "$programs/bin" "$programs/hamlib"
for p in bin/{varanny,xara,benchprobe} hamlib/{rigctl,rigctld}; do
  printf '#!/bin/sh\necho %s\n' "$p" > "$programs/$p"; chmod 700 "$programs/$p"
done
for p in COPYING COPYING.LIB .stamp; do echo "$p" > "$programs/hamlib/$p"; done
printf '2060\tLab599 TX-500MP\n' > "$programs/hamlib/models.txt"
# More than one KiB, and not a whole number of them.
head -c 5000 /dev/zero >> "$programs/bin/xara"

# A copy of the repository's parts. What it is given must not come along.
copy="$tmp/copy"
mkdir -p "$copy/web" "$copy/tci" "$copy/station"
cp -R "$repo/deploy" "$repo/packaging" "$repo/LICENSE" "$copy/"
cp -R "$repo/web/link705web" "$copy/web/"
cp -R "$repo/tci/link705tci" "$copy/tci/"
cp -R "$repo/station/link705station" "$copy/station/"
echo 1.5-beta4 > "$copy/VERSION"
for f in planted link705-planted.service conffiles link705.sudoers 99-link705.rules; do echo x > "$copy/packaging/deb/$f"; done
chmod -R a+rwX "$copy"
chmod 777 "$copy"/packaging/deb/*
# A checkout where files are marked as programs that are none.
chmod +x "$copy/station/link705station/serve.py" "$copy/tci/link705tci/__init__.py" "$copy/VERSION"

# make ARG...: tree.sh of $from (this repository, or the copy).
from=$repo
make() { bash "$from/packaging/deb/tree.sh" "$@" >"$tmp/out" 2>&1; rc=$?; }
# good ARG...: a run that must do it, and says nothing.
good() { make "$@"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/out" ] || fail "tree.sh $*: exit $rc: $(cat "$tmp/out")"; }

arm="$tmp/arm64" amd="$tmp/amd64"
good linux-arm64 "$programs" "$arm"
from=$copy
# A caller's umask changes no mode.
(umask 077; bash "$copy/packaging/deb/tree.sh" linux-amd64 "$programs" "$amd") || fail "umask 077: exit $?"

cat > "$tmp/wanted" <<'EOT'
DEBIAN
DEBIAN/control
DEBIAN/postinst
DEBIAN/postrm
DEBIAN/preinst
DEBIAN/prerm
usr
usr/lib
usr/lib/link705
usr/lib/systemd
usr/lib/systemd/system
usr/lib/systemd/system/link705.service
usr/share
usr/share/applications
usr/share/applications/link705.desktop
usr/share/doc
usr/share/doc/link705
usr/share/doc/link705/copyright
EOT
bash "$repo/packaging/common/stage.sh" linux-arm64 deb "$programs" "$tmp/staged" || fail "stage.sh: exit $?"
for t in "$arm" "$amd"; do
  (cd "$t" && find . ! -name . ! -path './usr/lib/link705/*') | sed 's|^\./||' | LC_ALL=C sort > "$tmp/is"
  diff "$tmp/wanted" "$tmp/is" >&2 || fail "$t is not the tree it should be (< wanted, > is)"
  diff -r -x version "$tmp/staged" "$t/usr/lib/link705" >&2 || fail "usr/lib/link705 is not what stage.sh makes"
done
cmp "$repo/VERSION" "$arm/usr/lib/link705/share/version" || fail "share/version is not VERSION"
[ "$(cat "$amd/usr/lib/link705/share/kind")" = deb ] || fail "the kind is not deb"
for p in link705.service:usr/lib/systemd/system link705.desktop:usr/share/applications copyright:usr/share/doc/link705; do
  cmp "$here/${p%%:*}" "$arm/${p#*:}/${p%%:*}" || fail "${p%%:*} is not packaging/deb's"
done
for p in preinst postinst prerm postrm; do
  cmp "$here/$p" "$arm/DEBIAN/$p" || fail "DEBIAN/$p is not packaging/deb's"
done
ok "the tree has DEBIAN, /usr/lib/link705, the unit, the desktop file and the copyright, and nothing else"

# size_of DIR: Installed-Size, counted another way than tree.sh does.
size_of() {
  python3 -I - "$1" <<'EOT'
import os, sys
top, total = sys.argv[1], 0
for folder, folders, files in os.walk(top):
    if folder == top:
        folders.remove("DEBIAN")
    total += len(folders)
    for name in files:
        path = os.path.join(folder, name)
        total += 1 if os.path.islink(path) else -(-os.path.getsize(path) // 1024)
print(total)
EOT
}
depends='Depends: bash (>= 5.1), python3 (>= 3.10), python3-flask (>= 2.2), python3-waitress (>= 2.1), alsa-utils, libasound2t64 | libasound2, libc6 (>= 2.35), libgcc-s1, adduser, iproute2'
recommends='Recommends: avahi-daemon, avahi-utils'
suggests='Suggests: xdg-utils'
# control_is DIR ARCH VERSION: DIR's control file is exactly this.
control_is() {
  local size
  size=$(size_of "$1") && [ "$size" -gt 70 ] || fail "$1 could not be counted"
  cat > "$tmp/wanted" <<EOT
Package: link705
Version: $3
Architecture: $2
Maintainer: Sardar Azari AC8L <10913954+AC8L@users.noreply.github.com>
Installed-Size: $size
Section: hamradio
Priority: optional
Homepage: https://github.com/AC8L/Link705
$depends
$recommends
$suggests
Description: TCI server and Winlink modem for an amateur radio on USB
 Link705 serves one radio, connected to this computer by USB, to TCI programs
 and to Winlink programs on the local network. It has a TCI server, Varanny
 with the XARA modem, and Hamlib with the Lab599 TX-500MP.
 .
 It is set up in a web browser on this computer: http://localhost:8705
EOT
  diff "$tmp/wanted" "$1/DEBIAN/control" >&2 || fail "$1: the control file is not as it should be (< wanted, > is)"
}
control_is "$arm" arm64 "$(bash "$repo/packaging/common/deb-version.sh" "$(cat "$repo/VERSION")")"
control_is "$amd" amd64 '1.5~beta4'
echo 1.5 > "$copy/VERSION"
good linux-arm64 "$programs" "$tmp/plain"
control_is "$tmp/plain" arm64 1.5
echo 1.5-beta4 > "$copy/VERSION"
ok "control: arm64 and amd64, the version in apt's form, every field once and in this order"

for line in "$depends" "$recommends" "$suggests"; do
  grep -qxF "$line" "$arm/DEBIAN/control" || fail "control has no line '$line'"
done
[ "$(grep -cE '^(Pre-Depends|Depends|Recommends|Suggests|Conflicts|Breaks|Replaces|Provides|Enhances):' "$arm/DEBIAN/control")" -eq 3 ] ||
  fail "control names packages in another field"
ok "control: Depends, Recommends and Suggests are exactly these"

find "$programs" "$copy" -type f -exec touch -t 200102030405 {} + || fail "the times could not be changed"
good linux-amd64 "$programs" "$tmp/again"
cmp "$amd/DEBIAN/control" "$tmp/again/DEBIAN/control" || fail "other times give another control file"
ok "Installed-Size is the same for the same files, whatever their times"

for t in "$arm" "$amd"; do
  bad=$(find "$t" \( -name 'conffiles' -o -name '*sudoers*' -o -name '*.rules' -o -name '*planted*' -o -name '*.in' \) -print) && [ -z "$bad" ] ||
    fail "the tree holds $bad"
  bad=$(find "$t" \( -perm -4000 -o -perm -2000 -o -perm -1000 -o -perm -020 -o -perm -002 \) -print) && [ -z "$bad" ] ||
    fail "setuid, setgid, or writable by others: $bad"
  bad=$(find "$t" ! -type d ! -type f -print) && [ -z "$bad" ] || fail "neither a file nor a folder: $bad"
done
ok "no conffiles, no sudoers, no udev rule, no file with setuid or setgid, none writable by others"

cat > "$tmp/run" <<'EOT'
DEBIAN/postinst
DEBIAN/postrm
DEBIAN/preinst
DEBIAN/prerm
bin/benchprobe
bin/varanny
bin/xara
lib/hamlib/rigctl
lib/hamlib/rigctld
lib/radio-config
lib/tci-precheck
lib/tci-run
lib/varanny-cat
lib/varanny-modem
lib/varanny-precheck
lib/varanny-run
EOT
# modes DIR: every folder of DIR is 755, the programs above too, the rest 644.
modes() {
  local bad
  bad=$(find "$1" -type d ! -perm 755 -print) && [ -z "$bad" ] || fail "folders that are not 755: $bad"
  bad=$(find "$1" -type f ! -perm 755 ! -perm 644 -print) && [ -z "$bad" ] || fail "files that are neither 755 nor 644: $bad"
  (cd "$1" && find . -type f -perm 755) | sed -e 's|^\./usr/lib/link705/||' -e 's|^\./||' | LC_ALL=C sort > "$tmp/is"
  diff "$tmp/run" "$tmp/is" >&2 || fail "$1: not these can be run (< wanted, > is)"
}
modes "$arm"; modes "$amd"
# On Linux a folder made in one with setgid gets it too.
mkdir "$tmp/shared"; chmod 2775 "$tmp/shared"
good linux-arm64 "$programs" "$tmp/shared/tree"
modes "$tmp/shared/tree"
[ -x "$copy/station/link705station/serve.py" ] && [ "$(find "$amd/usr/lib/link705/lib/station/link705station/serve.py" -perm 644)" ] ||
  fail "a Python file that can be run in the checkout can be run in the tree"
# What stage.sh makes a program by name, when no other file of the checkout is
# one, is what tree.sh lists.
find "$copy/station" "$copy/tci" "$copy/web" -type f -exec chmod a-x {} +
bash "$copy/packaging/common/stage.sh" linux-amd64 deb "$programs" "$tmp/named-programs" || fail "stage.sh: exit $?"
(cd "$tmp/named-programs" && find . -type f -perm -100) | sed 's|^\./||' | LC_ALL=C sort > "$tmp/is"
grep -v '^DEBIAN/' "$tmp/run" | diff - "$tmp/is" >&2 || fail "stage.sh makes other programs than tree.sh lists (< tree.sh, > stage.sh)"
ok "folders 755, programs, launchers and maintainer scripts 755, everything else 644, whatever the checkout has"

unit="$arm/usr/lib/systemd/system/link705.service"
grep -vE '^(#|$)' "$unit" > "$tmp/lines"
station='--home /usr/lib/link705 --settings /var/lib/link705-station --run /run/link705-station'
cat > "$tmp/wanted" <<EOT
[Unit]
Description=Link705: the settings pages, and the TCI server or Varanny for one radio
Documentation=https://github.com/AC8L/Link705
Wants=network-online.target
After=network-online.target avahi-daemon.service
[Service]
User=link705
Group=link705
WorkingDirectory=/usr/lib/link705
StateDirectory=link705-station
StateDirectoryMode=0700
RuntimeDirectory=link705-station
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
Environment=PYTHONPATH=/usr/lib/link705/lib/station
Environment=PYTHONUNBUFFERED=1
ExecStartPre=-/usr/bin/python3 -m link705station rx $station
ExecStart=/usr/bin/python3 -m link705station serve $station
ExecStopPost=-/usr/bin/python3 -m link705station rx $station
KillMode=mixed
TimeoutStopSec=60
Restart=on-failure
RestartSec=2
RestartPreventExitStatus=2 3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
[Install]
WantedBy=multi-user.target
EOT
while IFS= read -r line; do
  grep -qxF -- "$line" "$unit" || fail "the unit has no line '$line'"
done < "$tmp/wanted"
diff "$tmp/wanted" "$tmp/lines" >&2 || fail "the unit's settings are not these, in this order (< wanted, > is)"
ok "the unit: as link705, rx before every start and after every stop, neither can stop it"

limit=$(sed -n 's/^STOP_LIMIT = \([0-9.]*\).*/\1/p' "$repo/station/link705station/serve.py")
stop=$(sed -n 's/^TimeoutStopSec=\([0-9]*\)$/\1/p' "$unit")
[ -n "$limit" ] && [ -n "$stop" ] || fail "the two times to stop were not found"
awk -v s="$stop" -v l="$limit" 'BEGIN { exit !(s == 60 && l > 30 && l <= 42) }' ||
  fail "the unit gives $stop s to stop, the station takes up to $limit s"
ok "the unit: 60 seconds to stop, more than the station's 42"

# Settings only: the comments may name them. "-", "@" and ":" may stand before
# the "+" or "!" that makes a command run as root.
bad=$(grep -E '^Exec[A-Za-z]*=[-@:]*[+!]|^PermissionsStartOnly=|^Ambient|^Conflicts=|^PrivateDevices=' "$unit") && fail "the unit has $bad"
[ -z "$bad" ] || fail "the unit could not be searched"
ok "the unit names no root step"

# The folders it names, and the module each command runs.
grep -oE '/usr/lib/link705[^ ]*' "$tmp/lines" | LC_ALL=C sort -u > "$tmp/named"
[ "$(wc -l < "$tmp/named")" -eq 2 ] || fail "the unit does not name two folders of the package: $(cat "$tmp/named")"
while IFS= read -r p; do [ -e "$arm$p" ] || fail "the unit names $p, which is not in the tree"; done < "$tmp/named"
path=$(sed -n 's/^Environment=PYTHONPATH=//p' "$unit")
[ "$(grep -cE '^Exec[A-Za-z]*=-?/usr/bin/python3 -m link705station ' "$tmp/lines")" -eq "$(grep -c '^Exec' "$tmp/lines")" ] ||
  fail "a command of the unit is not the station's"
[ -f "$arm$path/link705station/__main__.py" ] || fail "the station is not in $path"
# As the unit does it, but with folders of this test.
mkdir "$tmp/settings" "$tmp/rundir"
(cd "$arm/usr/lib/link705" && env -i PATH="$PATH" HOME="$tmp" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$arm$path" \
  python3 -m link705station rx --home "$arm/usr/lib/link705" --settings "$tmp/settings" --run "$tmp/rundir") > "$tmp/out" 2>&1 ||
  fail "rx: exit $?: $(cat "$tmp/out")"
ok "every file the unit runs from the package is in the tree"

desktop="$arm/usr/share/applications/link705.desktop"
cat > "$tmp/wanted" <<'EOT'
[Desktop Entry]
Type=Application
Name=Link705
Exec=xdg-open http://localhost:8705
TryExec=xdg-open
Icon=network-wireless
Terminal=false
Categories=Network;HamRadio;
EOT
diff "$tmp/wanted" "$desktop" >&2 || fail "the desktop file is not as it should be (< wanted, > is)"
port=$(sed -n 's/^PORT = \([0-9]*\)$/\1/p' "$repo/station/link705station/__main__.py")
[ -n "$port" ] || fail "the station's port was not found"
grep -qxF "Exec=xdg-open http://localhost:$port" "$desktop" || fail "the desktop file does not open port $port"
grep -qF "http://localhost:$port" "$arm/DEBIAN/control" || fail "the description does not name port $port"
ok "the desktop file opens the pages' address, the same port as the station's default"

copyright="$arm/usr/share/doc/link705/copyright" licenses="$arm/usr/lib/link705/share/licenses"
sed -n 's/^Files: //p' "$copyright" > "$tmp/named"
printf '%s\n' '*' usr/lib/link705/bin/xara usr/lib/link705/bin/varanny 'usr/lib/link705/lib/hamlib/*' > "$tmp/wanted"
diff "$tmp/wanted" "$tmp/named" >&2 || fail "the copyright file does not speak of these files (< wanted, > is)"
while IFS= read -r p; do
  # Unquoted, since a name may have a *.
  for f in "$arm"/$p; do [ -e "$f" ] || fail "the copyright file names $p, which is not in the tree"; done
done < "$tmp/named"
[ "$(grep -c . "$licenses/THIRD-PARTY-LICENSES.txt")" -gt 50 ] || fail "share/licenses lacks the list of parts"
grep -qF /usr/lib/link705/share/licenses "$copyright" || fail "the copyright file does not say where the texts are"
grep -qF 'link705-<VERSION>-package-sources.tar.gz' "$copyright" || fail "the copyright file does not name Hamlib's source"
# Each licence named has a paragraph of its own with its text.
sed -n '/^Files:/,/^$/s/^License: //p' "$copyright" | sed 's/ and /\
/g' | LC_ALL=C sort -u > "$tmp/named"
awk '/^$/ { first = 1; next } first && /^License: / { print substr($0, 10) } { first = 0 }' "$copyright" | LC_ALL=C sort > "$tmp/is"
printf '%s\n' Expat GPL-2+ LGPL-2.1+ > "$tmp/wanted"
diff "$tmp/wanted" "$tmp/named" >&2 && diff "$tmp/wanted" "$tmp/is" >&2 || fail "a licence is named without its text"
for f in GPL-2 LGPL-2.1; do
  grep -qE "/usr/share/common-licenses/$f([^0-9.]|\.?$)" "$copyright" || fail "the copyright file does not say where $f is"
done
# The Expat text is LICENSE's, whole; so are the others' but for the holder.
awk '/^License: Expat$/ { getline line; if (line ~ /^ /) { on = 1; $0 = line } } /^$/ { on = 0 } on { sub(/^ /, ""); sub(/^\.$/, ""); print }' \
  "$copyright" > "$tmp/expat"
for f in LICENSE xara-LICENSE varanny-LICENSE; do
  sed -n '/^Permission is/,$p' "$licenses/$f" | diff - "$tmp/expat" >&2 || fail "the Expat text is not $f's"
  holder=$(sed -n 's/^Copyright (c) //p' "$licenses/$f")
  [ -n "$holder" ] && grep -qxF "Copyright: $holder" "$copyright" || fail "the copyright file does not name '$holder'"
done
ok "every licence the copyright file speaks of is there"

# ends CODE WHY ARG...: that exit code, a message, and no $tmp/none.
ends() {
  local code=$1 why=$2; shift 2
  make "$@"
  [ "$rc" -eq "$code" ] && [ -s "$tmp/out" ] || fail "$why: exit $rc, not $code: $(cat "$tmp/out")"
  [ ! -e "$tmp/none" ] || fail "$why: DEST was left"
}
from=$repo
ends 2 "no arguments"
ends 2 "two arguments" linux-arm64 "$programs"
ends 2 "four arguments" linux-arm64 "$programs" "$tmp/none" more
ends 2 "an empty DEST" linux-arm64 "$programs" ''
ends 2 "an empty PROGRAMS" linux-arm64 '' "$tmp/none"
ends 2 "the Mac" darwin-arm64 "$programs" "$tmp/none"
ends 2 "an unknown target" linux-riscv64 "$programs" "$tmp/none"
mkdir "$tmp/there"; echo mine > "$tmp/there/file"; echo mine > "$tmp/file"; ln -s nowhere "$tmp/dangling"
for d in there file dangling; do
  for s in '' /; do ends 2 "DEST is $d$s" linux-arm64 "$programs" "$tmp/$d$s"; done
done
[ "$(ls -A "$tmp/there")" = file ] && [ "$(cat "$tmp/there/file" "$tmp/file")" = $'mine\nmine' ] && [ -L "$tmp/dangling" ] &&
  [ ! -e "$tmp/nowhere" ] || fail "a refused run changed DEST"
ends 1 "no PROGRAMS" linux-arm64 "$tmp/no-programs" "$tmp/none"
mv "$programs/bin/xara" "$tmp/away"
ends 1 "a program missing" linux-arm64 "$programs" "$tmp/none"
grep -qF bin/xara "$tmp/out" || fail "the missing program is not named: $(cat "$tmp/out")"
mv "$tmp/away" "$programs/bin/xara"
from=$copy
for f in deploy/helpers/tci-run.sh packaging/deb/copyright packaging/deb/control.in packaging/deb/link705.service packaging/deb/prerm; do
  mv "$copy/$f" "$tmp/away"
  ends 1 "without $f" linux-arm64 "$programs" "$tmp/none"
  mv "$tmp/away" "$copy/$f"
done
echo 1.5-rc1 > "$copy/VERSION"
ends 1 "a version apt's form is not known of" linux-arm64 "$programs" "$tmp/none"
echo 1.5-beta4 > "$copy/VERSION"
sed 's/@SIZE@/@SIZES@/' "$here/control.in" > "$copy/packaging/deb/control.in"
ends 1 "a place in control.in that is not filled" linux-arm64 "$programs" "$tmp/none"
cp "$here/control.in" "$copy/packaging/deb/control.in"
(cd "$tmp" && bash "$copy/packaging/deb/tree.sh" linux-amd64 programs new/folder/tree/) || fail "a relative DEST: exit $?"
diff -r "$amd" "$tmp/new/folder/tree" >&2 || fail "a relative DEST gives another tree"
ok "darwin-arm64, an unknown target and a DEST that exists are refused (2), and a failed stage leaves no DEST (1)"
echo "all tree tests passed"
