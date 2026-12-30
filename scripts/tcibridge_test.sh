#!/usr/bin/env bash
# Tests for deploy/helpers/tcibridge.sh and tcibridge-unpack.py: TCIBridge
# (beta) on the card, on request: the install from the pinned release, the
# choice between the card's own TCI server and TCIBridge, the removal, the
# keeping of its settings and the factory reset's part. No test touches the
# network or a radio: curl, systemctl and set-mode are fakes.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/tcibridge.sh"
# The physical path: radio-config follows no link on the way to a file.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "$tmp"' EXIT
[ -f "$script" ] || fail "deploy/helpers/tcibridge.sh is missing"

V=1.0.6-link705.1
top="link705-tcibridge-$V-arm64"; file="$top.tar.gz"
root="$tmp/root"; run_dir="$tmp/run"; lib="$tmp/lib"
troot="$root/opt/link705-tcibridge"; cur="$troot/current"
pins="$root/usr/local/share/link705"; staging="$root/var/lib/link705/staging-tcibridge"
dropdir="$root/etc/systemd/system/link705-tci.service.d"; dropin="$dropdir/tcibridge.conf"
saved="$root/etc/link705/radio.json"; old="$root/etc/link705/tcibridge.json"; running="$tmp/tci-run/tcibridge/config.json"
wants="$root/etc/systemd/system/multi-user.target.wants"
status="$run_dir/tcibridge-fetch.status"
url="https://github.com/AC8L/TCIBridge/releases/download/v$V/$file"
dl="curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --max-time 1800 --retry-max-time 1800 -o $staging/$file $url"
size_call="curl -fsSIL --proto =https --proto-redir =https --max-time 15 $url"

mkdir -p "$tmp/bin" "$lib/hamlib" "$pins" "$root/etc/link705" "$root/etc/systemd/system" "$root/var/lib/link705" "$root/opt" "$tmp/release"
cp "$repo/deploy/helpers/card-lib.sh" "$lib/card-lib.sh"
cp "$repo/deploy/helpers/radio-config.py" "$lib/radio-config"
cp "$repo/deploy/helpers/tcibridge-unpack.py" "$lib/tcibridge-unpack" 2>/dev/null
cp "$repo/deploy/helpers/tcibridge-run.sh" "$lib/tcibridge-run"
# The card's own Hamlib, which TCIBridge is run with.
for f in rigctl rigctld; do printf '#!/bin/sh\nexit 0\n' > "$lib/hamlib/$f"; done
chmod 755 "$lib"/* "$lib/hamlib"/*
cp "$repo/deploy/link705-tci-tcibridge.conf" "$pins/link705-tci-tcibridge.conf"
echo ro > "$tmp/opts"

# set-mode: logs how it was called: its argument, the locks it was told are
# held, whether the card was open, whether the drop-in was in place.
cat > "$lib/set-mode" <<F
#!/bin/sh
echo "set-mode \$* radio_held=\${LINK705_RADIO_HELD:-} card_held=\${LINK705_CARD_HELD:-} card=\$(cat "$tmp/opts") dropin=\$([ -f "$dropin" ] && echo yes || echo no)" >> "$tmp/calls"
[ -e "$tmp/set-mode-fails" ] && { echo "set-mode: the TCI server cannot be started; nothing was changed" >&2; exit 1; }
echo active > "$tmp/active.link705-tci"
exit 0
F
chmod 755 "$lib/set-mode"
cat > "$tmp/bin/systemctl" <<F
#!/bin/sh
echo "systemctl \$* card=\$(cat "$tmp/opts") dropin=\$([ -f "$dropin" ] && echo yes || echo no) current=\$(readlink "$cur" 2>/dev/null)" >> "$tmp/calls"
if [ "\$1" = is-active ]; then cat "$tmp/active.\$2" 2>/dev/null || echo inactive; fi
[ "\$*" = "stop link705-tci" ] && { [ -e "$tmp/stop-fails" ] && exit 1; echo inactive > "$tmp/active.link705-tci"; }
[ "\$*" = "start link705-tci" ] && echo active > "$tmp/active.link705-tci"
[ "\$1" = start ] && [ "\$2" = --no-block ] && { cat "$status" > "$tmp/status-at-start" 2>/dev/null; [ -e "$tmp/start-fails" ] && exit 1; }
[ "\$1" = daemon-reload ] && [ -e "$tmp/reload-fails" ] && exit 1
exit 0
F
cat > "$tmp/bin/flock" <<F
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 7") [ -e "$tmp/own-busy" ] && exit 1 ;; *" 8") [ -e "$tmp/radio-busy" ] && exit 1; [ -e "$tmp/while-waiting" ] && . "$tmp/while-waiting" ;; esac
exit 0
F
cat > "$tmp/bin/mount" <<F
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) [ -e "$tmp/ro-fails" ] && exit 1; echo ro > "$tmp/opts" ;; esac
exit 0
F
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
cat > "$tmp/bin/df" <<F
#!/bin/sh
echo "df \$*" >> "$tmp/calls"
echo "Filesystem 1M-blocks Used Available Capacity Mounted"
echo "/dev/x 30000 100 \$(cat "$tmp/free" 2>/dev/null || echo 2000) 1% /"
F
# curl: the size request answers a content-length; the download copies
# $tmp/release/<the file asked for> to its -o path, after noting the status.
cat > "$tmp/bin/curl" <<F
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
if [ "\$1" = -fsSIL ]; then
  [ -e "$tmp/size-fails" ] && exit 22
  printf 'HTTP/2 302\r\nlocation: https://objects.example/x\r\n\r\nHTTP/2 200\r\ncontent-length: 12345678\r\n\r\n'; exit 0
fi
cat "$status" > "$tmp/status-at-download" 2>/dev/null
echo "\$(cat "$tmp/opts") \$(cat "$tmp/active.link705-tci" 2>/dev/null || echo inactive)" > "$tmp/at-download"
[ -e "$tmp/dl-fails" ] && exit 22
out=; prev=; for a; do [ "\$prev" = -o ] && out=\$a; prev=\$a; done
for last; do :; done
cp "$tmp/release/\${last##*/}" "\$out"
F
chmod 755 "$tmp/bin"/*

# make_release <dir-in-archive> [extra python]: a release file with the program
# and its own Hamlib (which the card does not use), as the fork's workflow makes it; the pin is set to its checksum.
make_release() {
  python3 - "$tmp/release/$file" "$1" "${2:-}" <<'PY'
import io, sys, tarfile
path, top, extra = sys.argv[1:4]
def add(t, name, data=b"#!/bin/sh\nexit 0\n", mode=0o755, kind=None, link=""):
    i = tarfile.TarInfo(name); i.mode = mode
    if kind: i.type = kind; i.linkname = link; t.addfile(i)
    else: i.size = len(data); t.addfile(i, io.BytesIO(data))
with tarfile.open(path, "w:gz") as t:
    d = tarfile.TarInfo(top); d.type = tarfile.DIRTYPE; d.mode = 0o755; t.addfile(d)
    add(t, top + "/tci-bridge", b"#!/bin/sh\necho bridge\n")
    add(t, top + "/hamlib/bin/rigctl"); add(t, top + "/hamlib/bin/rigctld")
    add(t, top + "/LICENSE", b"BSD\n", 0o644); add(t, top + "/SOURCES", b"commits\n", 0o600)
    exec(extra)
PY
  pin
}
pin() { printf '%s  %s\n' "$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tmp/release/$file")" "$file" > "$pins/tcibridge.sha256"; }
echo "$V" > "$pins/tcibridge.version"

tb() { : > "$tmp/calls"; env PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$lib" \
  TCIBRIDGE_RUN="$tmp/tci-run" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
calls() { grep -v -e '^flock' -e '^df' "$tmp/calls" 2>/dev/null | sed -e "s| card=.*||" | tr '\n' '|'; }
raw() { tr '\n' '|' < "$tmp/calls" 2>/dev/null; }
st() { cat "$status" 2>/dev/null; }
tci_on() { mkdir -p "$wants"; ln -sfn /etc/systemd/system/link705-tci.service "$wants/link705-tci.service"; echo "${1:-active}" > "$tmp/active.link705-tci"; }
tci_off() { rm -f "$wants/link705-tci.service"; echo inactive > "$tmp/active.link705-tci"; }
installed() { [ -x "$cur/tci-bridge" ]; }
wipe() { rm -rf "$troot" "$dropdir" "$saved" "$old" "$staging" "$run_dir" "$tmp/tci-run" "$tmp"/*-fails "$tmp"/*-busy "$tmp/free"; echo ro > "$tmp/opts"; tci_off; }

# --- usage

wipe
for a in "" "install" "run-install now" "use" "use-other"; do
  # shellcheck disable=SC2086
  tb $a; [ $? -eq 2 ] || fail "usage '$a': not exit 2"
  [ ! -s "$tmp/calls" ] || fail "usage '$a': did something: $(raw)"
done
ok "wrong use is exit 2 and does nothing"

# --- start-install

make_release "$top"
tb start-install || fail "start-install: exit $?: $(cat "$tmp/err")"
[ "$(calls)" = "systemctl is-active link705-tcibridge-fetch.service|systemctl start --no-block link705-tcibridge-fetch.service|" ] || fail "start-install: $(calls)"
[ "$(cat "$tmp/status-at-start")" = downloading ] || fail "start-install: the status was not downloading when the unit was started"
echo activating > "$tmp/active.link705-tcibridge-fetch.service"
tb start-install; [ $? -eq 1 ] || fail "start-install, already running: not exit 1"
grep -q "start --no-block" "$tmp/calls" && fail "start-install, already running: started again"
rm "$tmp/active.link705-tcibridge-fetch.service"
: > "$tmp/start-fails"
tb start-install; [ $? -eq 1 ] || fail "start-install, start fails: not exit 1"
[ "$(st)" = "failed: the install could not be started" ] || fail "start-install, start fails: status $(st)"
rm "$tmp/start-fails"
echo "1.0.6" > "$pins/tcibridge.version"
tb start-install; [ $? -eq 1 ] || fail "start-install, a pin that is no version: not exit 1"
grep -q "start --no-block" "$tmp/calls" 2>/dev/null && fail "start-install, a pin that is no version: started"
echo "$V" > "$pins/tcibridge.version"
ok "start-install sets the status and starts the unit, once; a start that fails and a card without a version are said"

# The checksum of all zeros stands for a release that is not published yet:
# said at once, nothing started, nothing downloaded, the status untouched.
wipe; printf '%064d  %s\n' 0 "$file" > "$pins/tcibridge.sha256"
tb start-install; [ $? -eq 1 ] || fail "start-install, not published: not exit 1"
grep -q "TCIBridge $V for the card is not published yet" "$tmp/err" || fail "start-install, not published: said $(cat "$tmp/err")"
grep -q "start --no-block" "$tmp/calls" 2>/dev/null && fail "start-install, not published: started"
[ -z "$(st)" ] || fail "start-install, not published: status $(st)"
tb run-install; [ $? -eq 1 ] || fail "run-install, not published: not exit 1"
[ "$(st)" = "failed: TCIBridge $V for the card is not published yet" ] || fail "run-install, not published: status $(st)"
grep -q "curl\|mount" "$tmp/calls" 2>/dev/null && fail "run-install, not published: downloaded or opened the card: $(raw)"
pin
ok "a checksum of all zeros: the release is not published yet, said by start-install and run-install, nothing started or downloaded"

# --- run-install

wipe
tb run-install || fail "run-install: exit $?: $(cat "$tmp/err") status: $(st)"
[ "$(st)" = done ] || fail "run-install: status $(st)"
installed || fail "run-install: the program is not executable under current"
[ "$(readlink "$cur")" = "$V" ] || fail "run-install: current -> $(readlink "$cur")"
[ "$(cat "$cur/tci-bridge")" = "#!/bin/sh
echo bridge" ] || fail "run-install: the program's content"
[ "$(ls "$troot" | tr '\n' ' ')" = "$V current " ] || fail "run-install: in /opt: $(ls "$troot" | tr '\n' ' ')"
[ -z "$(ls -A "$staging")" ] || fail "run-install: the staging is not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "run-install: the card was left writable"
[ "$(cat "$tmp/at-download")" = "rw inactive" ] || fail "run-install: the card was not open at the download"
[ "$(cat "$tmp/status-at-download")" = downloading ] || fail "run-install: status at the download: $(cat "$tmp/status-at-download")"
grep -q -x -F "$size_call" "$tmp/calls" || fail "run-install: the size request: $(raw)"
grep -q -x -F "$dl" "$tmp/calls" || fail "run-install: the download: $(raw)"
grep -q "systemctl stop\|systemctl start\|set-mode" "$tmp/calls" && fail "run-install with TCIBridge not serving touched the TCI unit: $(raw)"
[ ! -e "$run_dir/tcibridge-fetch.size" ] || fail "run-install: the size file was left"
[ "$(stat -c %a "$cur/SOURCES" 2>/dev/null || stat -f %Lp "$cur/SOURCES")" = 644 ] || fail "run-install: a file is not readable by all"
ok "run-install downloads the pinned release with the card open, checks it, installs it under its version with current pointing at it, and closes the card"

tb run-install || fail "run-install again: exit $?"
grep -q curl "$tmp/calls" && fail "run-install again: downloaded again"
grep -q mount "$tmp/calls" && fail "run-install again: opened the card"
[ "$(st)" = done ] || fail "run-install again: status $(st)"
ok "run-install with the pinned version in use does nothing"

: > "$tmp/own-busy"
rm -rf "$troot"
tb run-install; [ $? -eq 0 ] || fail "run-install, another running: not exit 0"
grep -q curl "$tmp/calls" && fail "run-install, another running: downloaded"
rm "$tmp/own-busy"
ok "a second run-install while one runs does nothing"

# A wrong checksum: nothing is installed, an old version stays in use.
wipe; mkdir -p "$troot/1.0.5-link705.3"
printf '#!/bin/sh\n' > "$troot/1.0.5-link705.3/tci-bridge"; chmod 755 "$troot/1.0.5-link705.3/tci-bridge"
ln -s 1.0.5-link705.3 "$cur"
printf '%064d  %s\n' 1 "$file" > "$pins/tcibridge.sha256"
tb run-install; [ $? -eq 1 ] || fail "wrong checksum: not exit 1"
case "$(st)" in "failed: $file was refused: its checksum is not the one this card's software names"*) ;; *) fail "wrong checksum: status $(st)" ;; esac
[ "$(readlink "$cur")" = 1.0.5-link705.3 ] && installed || fail "wrong checksum: the old version is not in use any more"
[ ! -e "$troot/$V" ] && [ ! -e "$troot/$V.new" ] || fail "wrong checksum: something of the new version was left"
[ -z "$(ls -A "$staging")" ] || fail "wrong checksum: the staging is not empty"
[ "$(cat "$tmp/opts")" = ro ] || fail "wrong checksum: the card was left writable"
ok "a release file with another checksum is refused; the version in use stays"

# An update while TCIBridge serves: the unit is stopped for the swap.
pin; mkdir -p "$dropdir"; cp "$pins/link705-tci-tcibridge.conf" "$dropin"; tci_on
tb run-install || fail "update while serving: exit $?: $(st)"
[ "$(readlink "$cur")" = "$V" ] && installed || fail "update while serving: not installed"
[ "$(ls "$troot" | tr '\n' ' ')" = "$V current " ] || fail "update while serving: the old version was kept: $(ls "$troot" | tr '\n' ' ')"
stop=$(grep -n '^systemctl stop link705-tci' "$tmp/calls" | cut -d: -f1); start=$(grep -n '^systemctl start link705-tci' "$tmp/calls" | cut -d: -f1)
[ -n "$stop" ] && [ -n "$start" ] && [ "$stop" -lt "$start" ] || fail "update while serving: stop and start: $(raw)"
grep -q -x "systemctl stop link705-tci card=rw dropin=yes current=1.0.5-link705.3" "$tmp/calls" || fail "update while serving: the unit was not stopped before the swap: $(raw)"
grep -q -x "systemctl start link705-tci card=ro dropin=yes current=$V" "$tmp/calls" || fail "update while serving: the unit was not started after the swap, with the card closed: $(raw)"
grep -q "^flock -w 120 8" "$tmp/calls" || fail "update while serving: the radio lock was not taken: $(raw)"
[ "$(cat "$tmp/at-download")" = "rw active" ] || fail "update while serving: the server was stopped before the download was there"
ok "an update while TCIBridge serves: downloaded and checked first, then the unit stopped under the radio lock, the version swapped, the unit started again"

# The same with Link705 serving: the unit is not touched.
rm -rf "$troot" "$dropdir"; tci_on
tb run-install || fail "install while Link705 serves: exit $?"
grep -q "systemctl stop\|systemctl start link705-tci" "$tmp/calls" && fail "install while Link705 serves: touched the TCI unit"
ok "an install while the card's own server runs leaves it running"

for case in 'add(t, "../x")' 'add(t, "/abs")' 'add(t, top + "/../../x")' 'add(t, "other/file")' \
            'add(t, top + "/link", kind=tarfile.SYMTYPE, link="/etc/passwd")' \
            'add(t, top + "/hard", kind=tarfile.LNKTYPE, link=top + "/tci-bridge")' \
            'add(t, top + "/dev", kind=tarfile.CHRTYPE)' 'add(t, top + "/fifo", kind=tarfile.FIFOTYPE)'; do
  wipe; make_release "$top" "$case"
  tb run-install; [ $? -eq 1 ] || fail "member $case: not exit 1"
  case "$(st)" in "failed: $file was refused: "*) ;; *) fail "member $case: status $(st)" ;; esac
  [ ! -e "$troot/$V" ] && [ ! -e "$troot/$V.new" ] && [ ! -e "$cur" ] || fail "member $case: something was installed"
  [ ! -e "$root/opt/x" ] && [ ! -e "$troot/x" ] && [ ! -e "$tmp/x" ] || fail "member $case: a file left the folder"
done
ok "a release file with a member outside its folder, or one that is a link, a device or a FIFO, is refused whole"

wipe; make_release "wrong-top"
tb run-install; [ $? -eq 1 ] || fail "another top folder: not exit 1"
# only <file in the archive>: a release that holds this one program.
only() {
  python3 - "$tmp/release/$file" "$top/$1" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as t:
    i = tarfile.TarInfo(sys.argv[2]); i.mode = 0o755; i.size = 2; t.addfile(i, io.BytesIO(b"x\n"))
PY
  pin
}
wipe; only hamlib/bin/rigctl
tb run-install; [ $? -eq 1 ] || fail "a release without tci-bridge: not exit 1"
[ "$(st)" = "failed: $file was refused: it does not hold TCIBridge" ] || fail "a release without tci-bridge: status $(st)"
[ ! -e "$cur" ] && [ ! -e "$troot/$V" ] || fail "a release without tci-bridge: installed"
wipe; only tci-bridge
tb run-install || fail "a release without a Hamlib of its own: exit $?: $(st)"
installed || fail "a release without a Hamlib of its own: not installed"
wipe; mv "$lib/hamlib/rigctld" "$lib/hamlib/away"
tb run-install; [ $? -eq 1 ] || fail "the card's Hamlib missing: not exit 1"
[ "$(st)" = "failed: the card's Hamlib is missing: run the installer" ] || fail "the card's Hamlib missing: status $(st)"
[ ! -e "$cur" ] && [ "$(cat "$tmp/opts")" = ro ] || fail "the card's Hamlib missing: installed, or the card left writable"
mv "$lib/hamlib/away" "$lib/hamlib/rigctld"
printf 'not a tar file' > "$tmp/release/$file"; pin
tb run-install; [ $? -eq 1 ] || fail "not an archive: not exit 1"
ok "a release file with another folder, without tci-bridge, or that is no archive is refused; the card's own Hamlib is needed, the release's is not"

# The unpacker alone: a place it cannot unpack to is one line and exit 1, as
# every other refusal (run-install puts the line into the status).
wipe; make_release "$top"
sum=$(cut -c1-64 "$pins/tcibridge.sha256")
python3 -I "$repo/deploy/helpers/tcibridge-unpack.py" "$tmp/release/$file" "$sum" "$top" "$tmp/no-such-folder/new" >"$tmp/out" 2>"$tmp/err"
[ $? -eq 1 ] || fail "unpack, no folder to unpack into: not exit 1: $(cat "$tmp/err")"
[ "$(wc -l < "$tmp/err" | tr -d ' ')" = 1 ] && ! grep -q Traceback "$tmp/err" || fail "unpack, no folder to unpack into: not one line: $(cat "$tmp/err")"
grep -q "could not be unpacked" "$tmp/err" || fail "unpack, no folder to unpack into: $(cat "$tmp/err")"
ok "the unpacker says in one line that it could not unpack where it was told to"

wipe; make_release "$top"; : > "$tmp/dl-fails"
tb run-install; [ $? -eq 1 ] || fail "download fails: not exit 1"
[ "$(st)" = "failed: the download of $file failed: is there internet?" ] || fail "download fails: status $(st)"
[ "$(cat "$tmp/opts")" = ro ] || fail "download fails: the card was left writable"
rm "$tmp/dl-fails"; echo 99 > "$tmp/free"
tb run-install; [ $? -eq 1 ] || fail "no space: not exit 1"
[ "$(st)" = "failed: not enough space: 99 MB free, 100 MB needed" ] || fail "no space: status $(st)"
grep -q "^curl -fsSL " "$tmp/calls" && fail "no space: downloaded all the same"
rm "$tmp/free"; : > "$tmp/size-fails"
tb run-install || fail "no size: the install failed: $(st)"
rm "$tmp/size-fails"
wipe; : > "$tmp/ro-fails"
tb run-install; [ $? -eq 1 ] || fail "card stays writable: not exit 1"
case "$(st)" in "failed: the card could not be made read-only again"*) ;; *) fail "card stays writable: status $(st)" ;; esac
installed || fail "card stays writable: the install itself was undone"
rm "$tmp/ro-fails"; echo ro > "$tmp/opts"
wipe; printf 'deadbeef  %s\n' "$file" > "$pins/tcibridge.sha256"
tb run-install; [ $? -eq 1 ] || fail "a pin that is no checksum: not exit 1"
grep -q curl "$tmp/calls" && fail "a pin that is no checksum: downloaded"
rm "$pins/tcibridge.sha256"
tb run-install; [ $? -eq 1 ] || fail "no pin: not exit 1"
pin
# Leftovers of a run that was cut short are cleared first.
wipe; mkdir -p "$troot/$V.new/junk" "$staging"; : > "$staging/$file"; : > "$staging/old"
tb run-install || fail "after a cut-short run: exit $?: $(st)"
installed && [ ! -e "$troot/$V.new" ] && [ -z "$(ls -A "$staging")" ] || fail "after a cut-short run: leftovers"
ok "a failed download, too little space, a card that stays writable and a missing or broken pin are said; a size that cannot be asked does not matter; leftovers of a cut-short run go"

# --- use-tcibridge, use-link705

wipe
tb use-tcibridge; [ $? -eq 2 ] || fail "use-tcibridge, not installed: not exit 2"
[ ! -e "$dropin" ] || fail "use-tcibridge, not installed: the drop-in was written"
grep -q "mount\|systemctl" "$tmp/calls" && fail "use-tcibridge, not installed: did something: $(raw)"
ok "use-tcibridge is refused when the program is not installed"

tb run-install || fail "setup: install"
tci_on
tb use-tcibridge || fail "use-tcibridge: exit $?: $(cat "$tmp/err")"
cmp -s "$dropin" "$pins/link705-tci-tcibridge.conf" || fail "use-tcibridge: the drop-in is not the shipped one"
[ "$(calls)" = "mount -o remount,rw /|systemctl stop link705-tci|systemctl daemon-reload|mount -o remount,ro /|set-mode tci radio_held=1 card_held=|" ] || fail "use-tcibridge: $(calls)"
grep -q -x "systemctl stop link705-tci card=rw dropin=no current=$V" "$tmp/calls" || fail "use-tcibridge: the unit was not stopped before the drop-in was written: $(raw)"
grep -q -x "systemctl daemon-reload card=rw dropin=yes current=$V" "$tmp/calls" || fail "use-tcibridge: no reload after the drop-in: $(raw)"
grep -q -x "set-mode tci radio_held=1 card_held= card=ro dropin=yes" "$tmp/calls" || fail "use-tcibridge: set-mode: $(raw)"
grep -q "^flock -n 8" "$tmp/calls" || fail "use-tcibridge: the radio lock was not taken"
ok "use-tcibridge with TCI on: the unit stopped first (the going server returns its radio to receive), the drop-in written, systemd told, TCI switched on again by set-mode"

mv "$lib/hamlib/rigctld" "$tmp/rigctld-away"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, no card's Hamlib: not exit 1"
[ "$(cat "$tmp/err")" = "tcibridge: the card's Hamlib is missing: run the installer" ] || fail "use-tcibridge, no card's Hamlib: said $(cat "$tmp/err")"
grep -q "mount\|systemctl\|set-mode" "$tmp/calls" && fail "use-tcibridge, no card's Hamlib: did something: $(raw)"
mv "$tmp/rigctld-away" "$lib/hamlib/rigctld"
ok "use-tcibridge with TCIBridge installed and the card's Hamlib missing says that, and does nothing"

tb use-tcibridge || fail "use-tcibridge again: exit $?"
grep -q "mount\|systemctl stop\|set-mode" "$tmp/calls" && fail "use-tcibridge again: did something: $(raw)"
ok "use-tcibridge when it is chosen already does nothing"

tb use-link705 || fail "use-link705: exit $?: $(cat "$tmp/err")"
[ ! -e "$dropin" ] && [ ! -d "$dropdir" ] || fail "use-link705: the drop-in or its folder is left"
[ "$(calls)" = "mount -o remount,rw /|systemctl stop link705-tci|systemctl daemon-reload|mount -o remount,ro /|set-mode tci radio_held=1 card_held=|" ] || fail "use-link705: $(calls)"
grep -q -x "systemctl stop link705-tci card=rw dropin=yes current=$V" "$tmp/calls" || fail "use-link705: the unit was not stopped while the drop-in was still there: $(raw)"
grep -q -x "set-mode tci radio_held=1 card_held= card=ro dropin=no" "$tmp/calls" || fail "use-link705: set-mode: $(raw)"
tb use-link705 || fail "use-link705 again: exit $?"
grep -q "mount\|systemctl\|set-mode" "$tmp/calls" && fail "use-link705 again: did something: $(raw)"
ok "use-link705 with TCI on: stop, the drop-in removed, reload, set-mode tci; nothing when it is so already"

tci_off
tb use-tcibridge || fail "use-tcibridge, TCI off: exit $?"
[ -f "$dropin" ] || fail "use-tcibridge, TCI off: no drop-in"
[ "$(calls)" = "mount -o remount,rw /|systemctl daemon-reload|mount -o remount,ro /|" ] || fail "use-tcibridge, TCI off: $(calls)"
tb use-link705 || fail "use-link705, TCI off: exit $?"
[ "$(calls)" = "mount -o remount,rw /|systemctl daemon-reload|mount -o remount,ro /|" ] || fail "use-link705, TCI off: $(calls)"
ok "with TCI off the choice is only written: nothing is stopped or started"

tci_on; : > "$tmp/radio-busy"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, radio busy: not exit 1"
[ ! -e "$dropin" ] || fail "use-tcibridge, radio busy: changed"
rm "$tmp/radio-busy"; : > "$tmp/own-busy"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, an install running: not exit 1"
[ ! -e "$dropin" ] || fail "use-tcibridge, an install running: changed"
rm "$tmp/own-busy"; : > "$tmp/stop-fails"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, stop fails: not exit 1"
[ ! -e "$dropin" ] || fail "use-tcibridge, stop fails: the drop-in was written all the same"
[ "$(cat "$tmp/opts")" = ro ] || fail "use-tcibridge, stop fails: the card was left writable"
rm "$tmp/stop-fails"; : > "$tmp/set-mode-fails"
tb use-tcibridge; [ $? -eq 1 ] || fail "use-tcibridge, set-mode fails: not exit 1"
[ -f "$dropin" ] || fail "use-tcibridge, set-mode fails: the choice was not kept"
grep -q "set-mode: the TCI server cannot be started" "$tmp/err" || fail "use-tcibridge, set-mode fails: its words are lost: $(cat "$tmp/err")"
grep -q -x "systemctl start --no-block link705-tci card=ro dropin=yes current=$V" "$tmp/calls" || fail "use-tcibridge, set-mode fails: the unit was not started for its state to show: $(raw)"
rm "$tmp/set-mode-fails"
ok "a busy radio lock, an install in progress and a server that cannot be stopped change nothing; a switch-on that fails is said and the unit is started so that the pages show its state"

# --- save

wipe; tb run-install; tci_on; tb use-tcibridge
mkdir -p "$(dirname "$running")"
# his: his config.json for the TX-500MP as he writes it, at this baud rate.
his() { printf '{\n  "rig_model": 2060,\n  "rig_name": "Lab599 TX-500MP",\n  "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_B",\n  "baud_rate": %s,\n  "ptt_type": "RIG",\n  "audio_device": "DigirigZero (plughw:DigirigZero,0)",\n  "rigctld_port": 4532\n}\n' "$1" > "$running"; }
his 9600
tb save || fail "save: exit $?: $(cat "$tmp/err")"
printf '{\n  "rig_model": 2060,\n  "rig_name": "Lab599 TX-500MP",\n  "serial_port": "/dev/ttySC1",\n  "baud_rate": 9600,\n  "ptt_type": "RIG",\n  "audio_device": "DigirigZero"\n}\n' > "$tmp/want.json"
cmp -s "$saved" "$tmp/want.json" || fail "save: $(cat "$saved")"
[ "$(calls)" = "mount -o remount,rw /|mount -o remount,ro /|" ] || fail "save: $(calls)"
[ "$(stat -c %a "$saved" 2>/dev/null || stat -f %Lp "$saved")" = 644 ] || fail "save: the saved file's mode"
tb save || fail "save, unchanged: exit $?"
grep -q mount "$tmp/calls" && fail "save, unchanged: the card was opened"
his 19200
tb save || fail "save, a change: exit $?"
grep -q '"baud_rate": 19200,' "$saved" || fail "save, a change: $(cat "$saved")"
[ ! -e "$old" ] || fail "save: tcibridge.json was written"
ok "save keeps the radio set on TCIBridge's page as the card's saved radio, in the card's names, and opens the card only for a change"

# The settings are read under the radio lock, which is waited for: what
# changed until then counts.
his 9600; cp "$running" "$tmp/later"; his 4800
echo "cp '$tmp/later' '$running'" > "$tmp/while-waiting"
tb save || fail "save, changed while waiting: exit $?: $(cat "$tmp/err")"
[ "$(grep '^flock.* [78]$' "$tmp/calls" | tr '\n' '|')" = "flock -w 30 7|flock -w 120 8|" ] || fail "save: the locks: $(raw)"
cmp -s "$saved" "$tmp/want.json" || fail "save, changed while waiting: $(cat "$saved")"
his 4800
echo "rm -f '$dropin'" > "$tmp/while-waiting"
cp "$dropin" "$tmp/dropin-kept"
tb save || fail "save, another server chosen while waiting: exit $?"
cmp -s "$saved" "$tmp/want.json" || fail "save, another server chosen while waiting: saved all the same"
rm "$tmp/while-waiting"; cp "$tmp/dropin-kept" "$dropin"; : > "$tmp/radio-busy"
tb save; [ $? -eq 1 ] || fail "save, radio busy: not exit 1"
cmp -s "$saved" "$tmp/want.json" || fail "save, radio busy: the saved file changed"
grep -q mount "$tmp/calls" && fail "save, radio busy: the card was opened"
rm "$tmp/radio-busy"
ok "save waits for the radio lock and reads TCIBridge's settings and the choice under it; a lock that stays busy changes nothing"

# What the Radio tab cannot make: no port and the sound left on Auto-detect.
printf '{"rig_model": 1, "rig_name": "Hamlib Dummy", "serial_port": "", "baud_rate": 38400, "ptt_type": "RIG", "audio_device": "", "rigctld_port": 4532}' > "$running"
tb save || fail "save, no port and no sound: exit $?: $(cat "$tmp/err")"
[ "$(tr -d '\n' < "$saved")" = '{  "rig_model": 1,  "rig_name": "Hamlib Dummy",  "serial_port": "",  "baud_rate": 38400,  "ptt_type": "RIG",  "audio_device": ""}' ] || fail "save, no port and no sound: $(cat "$saved")"
ok "a save with no port and no sound device is kept as it is"

# The settings of a start with no radio saved name none: nothing to keep.
printf '{\n  "rigctld_port": 4532\n}\n' > "$running"; printf '{"rig_model":2060, "baud_rate":9600}' > "$saved"; cp "$saved" "$tmp/kept"
tb save || fail "save, no radio, one saved: exit $?"
cmp -s "$saved" "$tmp/kept" || fail "save, no radio, one saved: the saved radio changed: $(cat "$saved")"
grep -q mount "$tmp/calls" && fail "save, no radio, one saved: the card was opened"
rm "$saved"
tb save || fail "save, no radio, none saved: exit $?"
[ ! -e "$saved" ] || fail "save, no radio, none saved: made $(cat "$saved")"
grep -q mount "$tmp/calls" && fail "save, no radio, none saved: the card was opened"
ok "TCIBridge's settings that name no radio neither make a saved radio nor replace one"

his 9600; tb save || fail "setup: save"
before=$(cat "$saved")
for bad in 'not json' '{"rig_model": 2060, "password": "x"}' '{"rig_name": "a;b"}'; do
  printf '%s' "$bad" > "$running"
  tb save; [ $? -eq 1 ] || fail "save, '$bad': not exit 1"
  [ "$(cat "$saved")" = "$before" ] || fail "save, '$bad': the saved file changed"
  grep -q mount "$tmp/calls" && fail "save, '$bad': the card was opened"
done
rm "$running"; ln -s "$root/etc/passwd-like" "$running"; printf '{"rig_model": 1}' > "$root/etc/passwd-like"
tb save; [ $? -eq 1 ] || fail "save, a link: not exit 1"
[ "$(cat "$saved")" = "$before" ] || fail "save, a link: the saved file changed"
rm "$running"
tb save || fail "save, the file gone: exit $?"
[ "$(cat "$saved")" = "$before" ] || fail "save, the file gone: the saved file changed"
grep -q mount "$tmp/calls" && fail "save, the file gone: the card was opened"
printf '{"rig_model": 3073}' > "$running"; rm -rf "$dropdir"
tb save || fail "save, not chosen: exit $?"
[ "$(cat "$saved")" = "$before" ] || fail "save, not chosen: saved all the same"
ok "save refuses a file that is not TCIBridge's settings or is a link, and does nothing when the file has gone or TCIBridge is not the choice"

# --- remove

wipe
tb remove; [ $? -eq 2 ] || fail "remove, nothing there: not exit 2"
grep -q "mount\|systemctl stop" "$tmp/calls" && fail "remove, nothing there: did something"
tb run-install; tci_on; tb use-tcibridge; cp "$tmp/want.json" "$saved"; mkdir -p "$staging"; : > "$staging/left"
tb remove || fail "remove: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = removed ] || fail "remove: said $(cat "$tmp/out")"
[ ! -e "$troot" ] && [ ! -e "$dropin" ] && [ ! -d "$dropdir" ] && [ -z "$(ls -A "$staging")" ] || fail "remove: something is left"
cmp -s "$saved" "$tmp/want.json" || fail "remove: the saved radio was changed or removed"
[ "$(calls)" = "systemctl is-active link705-tcibridge-fetch.service|mount -o remount,rw /|systemctl stop link705-tci|systemctl daemon-reload|mount -o remount,ro /|set-mode tci radio_held=1 card_held=|" ] || fail "remove: $(calls)"
grep -q -x "systemctl stop link705-tci card=rw dropin=yes current=$V" "$tmp/calls" || fail "remove: the unit was not stopped before anything was removed: $(raw)"
grep -q -x "set-mode tci radio_held=1 card_held= card=ro dropin=no" "$tmp/calls" || fail "remove: TCI was not switched on again with the card's own server: $(raw)"
ok "remove while TCIBridge serves: the unit stopped, the choice, the program and the staging removed, the saved radio kept, TCI on again with the card's own server"

tb run-install; tci_on
tb remove || fail "remove, Link705 serving: exit $?"
[ ! -e "$troot" ] || fail "remove, Link705 serving: the program is left"
grep -q "systemctl stop\|set-mode" "$tmp/calls" && fail "remove, Link705 serving: touched the TCI unit: $(raw)"
tb run-install; echo active > "$tmp/active.link705-tcibridge-fetch.service"
tb remove; [ $? -eq 1 ] || fail "remove during an install: not exit 1"
installed || fail "remove during an install: removed"
rm "$tmp/active.link705-tcibridge-fetch.service"
# A saved radio is the card's own: alone it is nothing of TCIBridge's.
rm -rf "$troot"
tb remove; [ $? -eq 2 ] || fail "remove, only a saved radio: not exit 2"
cmp -s "$saved" "$tmp/want.json" || fail "remove, only a saved radio: changed or removed"
grep -q "mount\|systemctl stop" "$tmp/calls" && fail "remove, only a saved radio: did something: $(raw)"
# Only the choice left (the program removed by hand): still something to remove.
mkdir -p "$dropdir"; cp "$pins/link705-tci-tcibridge.conf" "$dropin"
tb remove || fail "remove, only the choice: exit $?"
[ ! -e "$dropin" ] || fail "remove, only the choice: left"
ok "remove with the card's own server running leaves it alone; it is refused during an install; the choice left alone can be removed too, a saved radio alone is not TCIBridge's"

# --- reset (the factory reset's)

wipe; tb run-install; tci_on; tb use-tcibridge; tci_off; cp "$tmp/want.json" "$saved"; echo '{}' > "$old"; : > "$old.Ab12Cd"
mkdir -p "$staging"; : > "$staging/left"; echo "failed: x" > "$status"; echo 5 > "$run_dir/tcibridge-fetch.size"
tb reset || fail "reset: exit $?: $(cat "$tmp/err")"
[ ! -e "$troot" ] && [ ! -e "$dropin" ] && [ ! -d "$dropdir" ] && [ ! -e "$old" ] && [ ! -e "$old.Ab12Cd" ] || fail "reset: something is left"
cmp -s "$saved" "$tmp/want.json" || fail "reset: the saved radio was changed or removed (it is the factory reset's own step)"
[ -z "$(ls -A "$staging")" ] && [ ! -e "$status" ] && [ ! -e "$run_dir/tcibridge-fetch.size" ] || fail "reset: staging or status left"
[ "$(calls)" = "mount -o remount,rw /|systemctl daemon-reload|mount -o remount,ro /|" ] || fail "reset: $(calls)"
grep -q "^flock.* [78]$" "$tmp/calls" && fail "reset: took its own or the radio lock (the factory reset holds them)"
tb reset || fail "reset, nothing there: exit $?"
ok "reset removes the choice, the program, the settings file of an earlier release (half-written copies too), the staging and the status, and leaves the saved radio, taking neither its own nor the radio lock"
echo "all tcibridge tests passed"
