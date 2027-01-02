#!/usr/bin/env bash
# Tests for image/build-image.sh's argument checks, which exit before any work
# is done: --build-label is refused when empty, too long, made of other
# characters than A-Z a-z 0-9 . _ - (a newline included), or when
# <VERSION>+<LABEL> is one the card's pages would not show (exit 2); a good
# label gets past the checks. At the end, the image's first boot
# (image/link705-firstboot.sh), run against a made-up card: its record of the
# sudo rules the image ships.
#
# The programs make build leaves in bin/linux-arm64 (Varanny's xara and
# varanny, and TCIBridge's tci-bridge, among them) are looked for before the
# build starts: one missing is exit 1, naming the file.
#
# The build itself must never start, on any system or as any user (the Linux
# container run of the tests is root). So the script is run from a copy, in a
# scratch tree with its own VERSION and stand-ins for the programs, in which a
# line "exit 77" is put right before the script's first check of the system
# (the Linux and root checks). Every case ends at that line or earlier: exit 2
# is a refusal, 1 a missing file, 77 is "past the argument checks". The test
# fails if the line cannot be put in.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
real="$here/../image/build-image.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/tree/image" "$tmp/tree/bin/linux-arm64" "$tmp/tree/scripts"
cp "$here/../image/base-image.conf" "$tmp/tree/image/"
for p in link705d benchprobe xara varanny tci-bridge; do printf '#!/bin/sh\n' > "$tmp/tree/bin/linux-arm64/$p"; done
printf '#!/bin/sh\n' > "$tmp/tree/scripts/install-card.sh"
mkdir -p "$tmp/tree/bin/hamlib-arm64"
for p in rigctl rigctld models.txt; do echo "$p" > "$tmp/tree/bin/hamlib-arm64/$p"; done
mkdir -p "$tmp/tree/bin/hamlib-stream-arm64"
for p in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do echo "$p" > "$tmp/tree/bin/hamlib-stream-arm64/$p"; done
script="$tmp/tree/image/build-image.sh"
marker='[ "$(uname -s)" = Linux ] ||'
[ "$(grep -c -F -e "$marker" "$real")" -eq 1 ] || fail "the script's first system check is not found once; the stop line cannot be put in"
awk -v m="$marker" 'index($0, m)==1 { print "exit 77" } { print }' "$real" > "$script"
grep -q '^exit 77$' "$script" || fail "the stop line was not put in"
# The stop line comes after every argument check and after the version read.
[ "$(grep -n '^exit 77$' "$script" | cut -d: -f1)" -lt "$(grep -n 'die "runs on Linux only"' "$script" | cut -d: -f1)" ] || fail "the stop line is not before the Linux check"

run() { printf '%s\n' "${VER:-1.0-Beta1}" > "$tmp/tree/VERSION"; bash "$script" --out "$tmp/out" --work "$tmp/work" "$@" >"$tmp/out.txt" 2>"$tmp/err"; }

for bad in "" "12345678901234567" "a b" "a/b" "a(b)" "a;b" 'a$b' "ü" $'ok\nanything' $'ok\n' $'\nok'; do
  run --build-label "$bad"; rc=$?
  [ "$rc" -eq 2 ] || fail "--build-label '$bad': exit $rc, not 2"
  grep -q '^usage:' "$tmp/err" || fail "--build-label '$bad': no usage on stderr"
done
ok "--build-label refused (exit 2, usage) when empty, 17 characters, with a space, slash, parenthesis, semicolon, dollar, non-ASCII letter, or a newline"

run --build-label; rc=$?
[ "$rc" -eq 2 ] || fail "--build-label without a value: exit $rc, not 2"
ok "--build-label without a value is refused"

for good in 08d1f12 a 0123456789a A.b_c-1; do
  run --build-label "$good"; rc=$?
  [ "$rc" -eq 77 ] || fail "--build-label '$good': exit $rc, not 77 (past the argument checks): $(cat "$tmp/err")"
done
ok "good labels (7 hex digits, one character, 11 characters, with . _ -) get past the argument checks"

# A label that is fine alone but makes <VERSION>+<LABEL> longer than the pages show.
VER=1.0-Beta1 run --build-label 0123456789abcdef; rc=$?
[ "$rc" -eq 2 ] || fail "a 16-character label on 1.0-Beta1 (26 characters): exit $rc, not 2"
grep -q -E '1\.0-Beta1\+0123456789abcdef' "$tmp/err" || fail "the refusal does not show the version: $(cat "$tmp/err")"
VER=1.0-Beta1 run --build-label 0123456789a; [ $? -eq 77 ] || fail "1.0-Beta1+0123456789a (21 characters) refused"
VER=1.0 run --build-label 0123456789abcdef; [ $? -eq 77 ] || fail "1.0+0123456789abcdef (20 characters) refused"
VER=1234567890123456 run --build-label 1234567; [ $? -eq 77 ] || fail "a 24-character version+label (the most) was refused"
VER=1234567890123456 run --build-label 12345678; [ $? -eq 2 ] || fail "a 25-character version+label was accepted"
ok "a label fine alone but too long with the version is refused (exit 2, naming the version); shorter ones pass"

VER=1.0/beta run --build-label abc; [ $? -eq 2 ] || fail "a VERSION with a space was accepted with a label"
ok "a VERSION the pages would not show is refused with a label"

run; rc=$?
[ "$rc" -eq 77 ] || fail "no label: exit $rc, not 77"
VER=1.0/beta run; rc=$?
[ "$rc" -eq 77 ] || fail "no label, odd VERSION: exit $rc, not 77 (without a label nothing changes)"
ok "without --build-label nothing changes"

# A release carries Varanny's programs and TCIBridge: without any, the build stops
# before it starts, naming the file.
for prog in xara varanny tci-bridge; do
  mv "$tmp/tree/bin/linux-arm64/$prog" "$tmp/$prog.away"
  run; rc=$?
  mv "$tmp/$prog.away" "$tmp/tree/bin/linux-arm64/$prog"
  [ "$rc" -eq 1 ] || fail "no bin/linux-arm64/$prog: exit $rc, not 1"
  grep -q "bin/linux-arm64/$prog is missing" "$tmp/err" || fail "no bin/linux-arm64/$prog: the file is not named: $(cat "$tmp/err")"
done
run; [ $? -eq 77 ] || fail "with the three programs back: not past the checks: $(cat "$tmp/err")"
ok "bin/linux-arm64/xara, varanny or tci-bridge missing: exit 1, naming the file, before any check of the system"
for prog in rigctl rigctld models.txt; do
  mv "$tmp/tree/bin/hamlib-arm64/$prog" "$tmp/$prog.away"
  run; rc=$?
  mv "$tmp/$prog.away" "$tmp/tree/bin/hamlib-arm64/$prog"
  [ "$rc" -eq 1 ] || fail "no bin/hamlib-arm64/$prog: exit $rc, not 1"
  grep -q "bin/hamlib-arm64/$prog is missing" "$tmp/err" || fail "no bin/hamlib-arm64/$prog: the file is not named: $(cat "$tmp/err")"
done
run; [ $? -eq 77 ] || fail "with Hamlib back: not past the checks: $(cat "$tmp/err")"
ok "bin/hamlib-arm64/rigctl, rigctld or models.txt missing: exit 1, naming the file"
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
  mv "$tmp/tree/bin/hamlib-stream-arm64/$f" "$tmp/$f.away"
  run; rc=$?
  mv "$tmp/$f.away" "$tmp/tree/bin/hamlib-stream-arm64/$f"
  [ "$rc" -eq 1 ] || fail "no bin/hamlib-stream-arm64/$f: exit $rc, not 1"
  grep -q "bin/hamlib-stream-arm64/$f is missing" "$tmp/err" || fail "no bin/hamlib-stream-arm64/$f: the file is not named: $(cat "$tmp/err")"
done
run; [ $? -eq 77 ] || fail "with the second Hamlib back: not past the checks: $(cat "$tmp/err")"
ok "bin/hamlib-stream-arm64/rigctld, COPYING, COPYING.LIB, AVAHI-COPYRIGHT or AVAHI-VERSION missing: exit 1, naming the file"

grep -q -e '--build-label' "$real" || fail "the script does not mention --build-label"
sed -n '1,/^set -euo/p' "$real" | grep -q -e '--build-label' || fail "the header comment does not describe --build-label"
ok "the header comment describes --build-label"

# The script's rule for the card's version is the pages' rule (CARD_VERSION_RE).
app="$here/../web/link705web/app.py"
page=$(sed -n 's/^CARD_VERSION_RE = re.compile(r"\(.*\)")$/\1/p' "$app")
[ -n "$page" ] || fail "CARD_VERSION_RE not found in app.py"
mine=$(sed -n "s/^page_version_re='^\(.*\)\$'\$/\1/p" "$real")
[ "$page" = "$mine" ] || fail "page_version_re in build-image.sh ($mine) is not CARD_VERSION_RE in app.py ($page)"
ok "build-image.sh's rule for the card's version is app.py's CARD_VERSION_RE"

# The update file and the base OS (image/build-image.sh): base-os is written
# after the Digirig driver step, make-update-file.sh is called, and sha256sum
# is given both files.
bo=$(grep -n '> "\$mnt/usr/local/share/link705/base-os"' "$real" | head -1 | cut -d: -f1)
dg=$(grep -n 'digirig-zero-driver.sh" "\$stage/deploy' "$real" | head -1 | cut -d: -f1)
[ -n "$bo" ] && [ -n "$dg" ] && [ "$bo" -gt "$dg" ] || fail "base-os is not written after the Digirig driver step (base-os line '$bo', driver line '$dg')"
grep -q 'scripts/make-update-file.sh' "$real" || fail "build-image.sh does not call make-update-file.sh"
grep -q '^(cd "\$out" && sha256sum "\$name.img.xz" "\$name-update.tar.gz" > SHA256SUMS)$' "$real" || fail "sha256sum is not given both the .img.xz and the -update.tar.gz"
ok "build-image.sh writes base-os after the driver step, calls make-update-file.sh and sums both files"

# ===== The image's first boot (image/link705-firstboot.sh) =====
# Its record of the sudo rules the image ships (/etc/link705/sudoers-shipped),
# which the factory reset's ssh-login reset reads. The first boot is run
# against a made-up card in $tmp/fb (LINK705_ROOT, LINK705_LIB); every program
# that would change a running system is a fake, and ssh-login notes whether
# the record was there when it was called.
fb_script="$here/../image/link705-firstboot.sh"
fbr="$tmp/fb"; fbbin="$tmp/fbbin"; fblib="$tmp/fblib"
mkdir -p "$fbbin" "$fblib"
fbfake() { printf '#!/bin/sh\necho "%s $*" >> "%s/fbcalls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$fbbin/$1"; }
fbfake cloud-init
fbfake timeout 'shift; exec "$@"'
fbfake ssh-keygen
fbfake systemctl
fbfake sync
# sort is the real one, but when $tmp/fbsort-fails exists it gives back one
# line and fails (a card that is full).
real_sort=$(command -v sort)
fbfake sort '[ -e '"$tmp"'/fbsort-fails ] && { head -n 1; exit 2; }; exec '"$real_sort"' "$@"'
fbfake getent 'case "$*" in
  passwd) echo "root:x:0:0:root:/root:/bin/bash"; echo "pi:x:1000:1000:,,,:/home/pi:/bin/bash" ;;
  "passwd pi") echo "pi:x:1000:1000:,,,:/home/pi:/bin/bash" ;;
  "shadow pi") echo "pi:!:19000:0:99999:7:::" ;;
  *) exit 2 ;;
esac'
cat > "$fblib/ssh-login" <<EOT
#!/bin/sh
if [ -f "$fbr/etc/link705/sudoers-shipped" ]; then r=yes; else r=no; fi
echo "ssh-login \$* held=\$LINK705_CARD_HELD record=\$r" >> "$tmp/fbcalls"
EOT
printf '#!/bin/sh\ncat "$1"\n' > "$fblib/readonly-fstab"
chmod 0755 "$fbbin/"* "$fblib/"*
# fb_card: a card on its first boot: the marker, an fstab, cloud-init's
# directory, and the two sudo rules the image ships.
fb_card() {
  rm -rf "${fbr:?}"
  mkdir -p "$fbr/etc/link705" "$fbr/etc/sudoers.d" "$fbr/etc/cloud" "$fbr/var/log" "$fbr/usr/local/share/link705"
  : > "$fbr/etc/link705/firstboot-pending"
  printf 'proc /proc proc defaults 0 0\n' > "$fbr/etc/fstab"
  echo readme > "$fbr/etc/sudoers.d/README"; echo rule > "$fbr/etc/sudoers.d/010_pi-nopasswd"
  rm -f "$tmp/fbsort-fails"
  : > "$tmp/fbcalls"
}
fb_run() { PATH="$fbbin:$PATH" LINK705_ROOT="$fbr" LINK705_LIB="$fblib" bash "$fb_script" >"$tmp/fbout" 2>"$tmp/fberr"; }
fbmode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
for f in cloud-init timeout ssh-keygen systemctl getent; do
  [ "$(PATH="$fbbin:$PATH" command -v "$f")" = "$fbbin/$f" ] || fail "setup: $f is not the fake"
done

fb_card
fb_run || fail "first boot: exit $?: $(cat "$tmp/fberr")"
rec="$fbr/etc/link705/sudoers-shipped"
[ -f "$rec" ] && [ ! -L "$rec" ] || fail "first boot: no record of the sudo rules"
[ "$(cat "$rec")" = "$(printf '010_pi-nopasswd\nREADME')" ] || fail "first boot: the record holds: $(cat "$rec")"
[ "$(fbmode "$rec")" = 644 ] || fail "first boot: the record's mode is $(fbmode "$rec")"
grep -q -x 'ssh-login reset held=1 record=yes' "$tmp/fbcalls" || fail "first boot: ssh-login reset was not called after the record was written: $(cat "$tmp/fbcalls")"
[ ! -e "$fbr/etc/link705/firstboot-pending" ] || fail "first boot: the marker is still there"
ls "$fbr/etc/link705" | grep -q 'sudoers-shipped\.' && fail "first boot: a temporary file was left"
ok "the first boot records the names in /etc/sudoers.d (one per line, sorted, 0644) in /etc/link705/sudoers-shipped before it calls ssh-login reset"

# A record already there is not rewritten: a second run must not adopt names
# added since.
fb_card; printf 'README\n' > "$rec"; chmod 644 "$rec"
echo 'added by hand' > "$fbr/etc/sudoers.d/zz-added"
fb_run || fail "first boot, record there: exit $?: $(cat "$tmp/fberr")"
[ "$(cat "$rec")" = README ] || fail "first boot, record there: rewritten: $(cat "$rec")"
# No /etc/sudoers.d: an empty record.
fb_card; rm -rf "${fbr:?}/etc/sudoers.d"
fb_run || fail "first boot, no sudoers.d: exit $?: $(cat "$tmp/fberr")"
[ -f "$rec" ] && [ ! -s "$rec" ] || fail "first boot, no sudoers.d: the record is not an empty file: $(cat "$rec" 2>&1)"
ok "a record already there is kept as it is (names added since are not adopted); without /etc/sudoers.d the record is empty"

# A sort that fails: no record at all (a short one would make a reset remove
# shipped rules), said in the journal; the card is as one whose image kept
# none.
fb_card; : > "$tmp/fbsort-fails"
fb_run || fail "first boot, sort fails: exit $?: $(cat "$tmp/fberr")"
[ ! -e "$rec" ] && [ ! -L "$rec" ] || fail "first boot, sort fails: a record was written: $(cat "$rec")"
ls "$fbr/etc/link705" | grep -q 'sudoers-shipped' && fail "first boot, sort fails: a temporary file was left"
grep -q -x 'link705-firstboot: could not record the sudo rules the image ships: a factory reset will leave /etc/sudoers.d as it is' "$tmp/fberr" || fail "first boot, sort fails: not said: $(cat "$tmp/fberr")"
grep -q -x 'ssh-login reset held=1 record=no' "$tmp/fbcalls" || fail "first boot, sort fails: ssh-login reset not called: $(cat "$tmp/fbcalls")"
ok "a listing whose sort fails: no record is written (no short one), said in the journal, and the first boot goes on"

# The login: a key for pi set when the card was flashed (a line in its
# authorized_keys that is neither empty nor a comment) makes the login its
# owner's, as a password set then does: no ssh-login file, no ssh-login reset,
# the key file untouched, SSH switched on. The record is written all the same.
fb_key() { mkdir -p "$fbr/home/pi/.ssh"; printf '%s' "$1" > "$fbr/home/pi/.ssh/authorized_keys"; }
fb_card; fb_key $'# a comment\n\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKEY flashed@tool\n'
cp "$fbr/home/pi/.ssh/authorized_keys" "$tmp/fbkey.before"
fb_run || fail "first boot, a key for pi: exit $?: $(cat "$tmp/fberr")"
[ ! -e "$fbr/etc/link705/ssh-login" ] || fail "first boot, a key for pi: the ssh-login file was written"
grep -q '^ssh-login' "$tmp/fbcalls" && fail "first boot, a key for pi: ssh-login was called: $(cat "$tmp/fbcalls")"
cmp -s "$fbr/home/pi/.ssh/authorized_keys" "$tmp/fbkey.before" || fail "first boot, a key for pi: the key file changed"
grep -q -x 'systemctl enable ssh.service' "$tmp/fbcalls" || fail "first boot, a key for pi: SSH was not switched on: $(cat "$tmp/fbcalls")"
grep -q -x "link705-firstboot: pi has an SSH key set when the card was flashed: the login is its owner's" "$tmp/fbout" || fail "first boot, a key for pi: not said: $(cat "$tmp/fbout")"
[ -f "$rec" ] || fail "first boot, a key for pi: no record of the sudo rules"
ok "a key for pi set when the card was flashed (a line not empty and not a comment in its authorized_keys): the login is its owner's, said; no ssh-login file, no ssh-login reset, the key file untouched, SSH switched on; the sudo record written all the same"

for keys in '' $'\n\n' $'# only a comment\n   \n# another\n'; do
  fb_card; fb_key "$keys"
  fb_run || fail "first boot, authorized_keys '$keys': exit $?: $(cat "$tmp/fberr")"
  [ -f "$fbr/etc/link705/ssh-login" ] || fail "first boot, authorized_keys '$keys': no ssh-login file"
  grep -q -x 'ssh-login reset held=1 record=yes' "$tmp/fbcalls" || fail "first boot, authorized_keys '$keys': ssh-login reset not called: $(cat "$tmp/fbcalls")"
  grep -q -x 'systemctl enable ssh.service' "$tmp/fbcalls" && fail "first boot, authorized_keys '$keys': SSH was switched on"
done
# A key file that is a symbolic link, or under a .ssh that is one, is not read.
fb_card; mkdir -p "$fbr/home/pi"; printf 'ssh-ed25519 AAAA elsewhere\n' > "$tmp/fbkey-elsewhere"
mkdir -p "$fbr/home/pi/.ssh"; ln -s "$tmp/fbkey-elsewhere" "$fbr/home/pi/.ssh/authorized_keys"
fb_run || fail "first boot, key file a link: exit $?"
grep -q -x 'ssh-login reset held=1 record=yes' "$tmp/fbcalls" || fail "first boot, key file a link: it was followed: $(cat "$tmp/fbcalls")"
fb_card; mkdir -p "$fbr/home/pi" "$tmp/fbssh-elsewhere"; printf 'ssh-ed25519 AAAA elsewhere\n' > "$tmp/fbssh-elsewhere/authorized_keys"
ln -s "$tmp/fbssh-elsewhere" "$fbr/home/pi/.ssh"
fb_run || fail "first boot, .ssh a link: exit $?"
grep -q -x 'ssh-login reset held=1 record=yes' "$tmp/fbcalls" || fail "first boot, .ssh a link: it was followed: $(cat "$tmp/fbcalls")"
ok "an authorized_keys that is empty, blank or comments only, or reached only through a symbolic link: the image's login, as before (ssh-login file, ssh-login reset, SSH not switched on)"
