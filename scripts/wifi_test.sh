#!/usr/bin/env bash
# Tests for deploy/helpers/wifi.sh: save and forget a Wi-Fi network, and the
# card's own network. The keyfiles are written while the card is open, and a
# password is never on a command line or in a program's environment.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/wifi.sh"
tmp="$(mktemp -d)"; trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"
conns="$root/etc/NetworkManager/system-connections"
ap="$conns/link705-ap.nmconnection"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
# Every fake logs its name and arguments to $tmp/calls.
fake() { printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
fake flock
fake findmnt "cat $tmp/opts"
# mount marks the card open or closed; sync says which it was.
fake mount 'case "$*" in *remount,rw*) echo rw > '"$tmp"'/opts ;; *remount,ro*) echo ro > '"$tmp"'/opts ;; esac'
fake sync 'echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls'
# nmcli keeps its environment. $tmp/list holds TYPE:NAME:UUID lines; "connection
# show" prints the fields asked for. A connection's FILENAME is in
# $tmp/fn/<uuid> as NetworkManager would give it (without $LINK705_ROOT), and
# is printed with : and \ escaped by a backslash, as in nmcli's terse output; no
# such file, an empty FILENAME. "connection load <file>" adds the file's
# uuid to the list, as NetworkManager does for a file it accepts; when
# $tmp/load-ignored exists it exits 0 and adds nothing, as NetworkManager 1.52
# does for a file it refuses. When $tmp/load-says exists, a load prints
# "Could not load file '<file>'", exits 0 and changes nothing (a known
# connection stays listed). When $tmp/load-locks-dir exists, a load makes the
# file's directory read-only, so nothing in it can be removed or replaced. The
# UUID listing exits 8 when $tmp/list-fails exists. "connection reload" says
# whether the card was open, and drops from the list each connection whose
# FILENAME no longer exists under $LINK705_ROOT, unless $tmp/reload-keeps
# exists; with $tmp/reload-breaks-list, the UUID listing fails from then on.
# "device" lists wlan0 on the connection whose UUID is in $tmp/on (none if no
# such file), and fails when $tmp/device-fails exists. The scan prints
# $tmp/scan as it is (SIGNAL:SSID lines, escaped as nmcli does), and fails when
# $tmp/scan-fails exists.
# read, not $(cat ...): bash 3.2 ends a $( ) at the first ) of a case pattern.
IFS= read -r -d '' nmcli_body <<'EOF'
env >> "$T/envs"
case "$*" in
  "-t -f TYPE,NAME connection show") cut -d: -f1,2 "$T/list" 2>/dev/null ;;
  "-t -f TYPE,UUID,FILENAME connection show")
    [ -e "$T/list" ] || exit 0
    while IFS=: read -r t n u; do
      f=''; [ -e "$T/fn/$u" ] && f=$(sed 's/[\\:]/\\&/g' "$T/fn/$u")
      printf '%s:%s:%s\n' "$t" "$u" "$f"
    done < "$T/list" ;;
  "-t -f UUID connection show") [ -e "$T/list-fails" ] && exit 8; cut -d: -f3 "$T/list" 2>/dev/null ;;
  "-t -f TYPE,UUID connection show") [ -e "$T/list-fails" ] && exit 8; cut -d: -f1,3 "$T/list" 2>/dev/null ;;
  "connection load "*)
    [ -e "$T/load-locks-dir" ] && chmod u-w "$(dirname "$3")"
    [ -e "$T/load-says" ] && { echo "Could not load file '$3'"; exit 0; }
    [ -e "$T/load-ignored" ] && exit 0
    u=$(sed -n "s/^uuid=//p" "$3")
    [ -z "$u" ] || grep -q ":$u\$" "$T/list" 2>/dev/null || echo "802-11-wireless:loaded:$u" >> "$T/list" ;;
  "-t -f SIGNAL,SSID device wifi list --rescan yes")
    [ -e "$T/scan-fails" ] && exit 8
    cat "$T/scan" 2>/dev/null ;;
  "-t -f DEVICE,CON-UUID device")
    [ -e "$T/device-fails" ] && exit 8
    printf 'wlan0:%s\n' "$(cat "$T/on" 2>/dev/null)"; echo 'lo:' ;;
  "connection reload")
    echo "  card was $(cat "$T/opts")" >> "$T/calls"
    [ -e "$T/reload-breaks-list" ] && : > "$T/list-fails"
    [ -e "$T/reload-keeps" ] && exit 0
    [ -e "$T/list" ] || exit 0
    : > "$T/list.new"
    while IFS= read -r line; do
      u=${line##*:}
      if [ -e "$T/fn/$u" ]; then f=$(cat "$T/fn/$u"); [ -e "$R$f" ] || continue; fi
      printf '%s\n' "$line" >> "$T/list.new"
    done < "$T/list"
    mv "$T/list.new" "$T/list" ;;
esac
exit 0
EOF
nmcli_ok="T='$tmp'; R='$root'
$nmcli_body"
fake nmcli "$nmcli_ok"
# Anything a name or password might start, if it were ever run as code.
fake id
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"

reset() {
  /bin/rm -f "$tmp/bin/rm"
  fake nmcli "$nmcli_ok"; rm -f "$tmp/bin/od" "$tmp/bin/sha256sum" "$tmp/bin/sort"; chmod 0755 "$tmp/bin/"*
  chmod -R u+w "$root" 2>/dev/null
  rm -rf "$tmp/run" "$root" "$tmp/list" "$tmp/envs" "$tmp/load-ignored" "$tmp/load-says" "$tmp/load-locks-dir" "$tmp/list-fails" \
    "$tmp/fn" "$tmp/reload-keeps" "$tmp/reload-breaks-list" "$tmp/on" "$tmp/device-fails" \
    "$tmp/scan" "$tmp/scan-fails" "$tmp/pwned"
  mkdir -p "$conns"
  # NetworkManager always lists the loopback connection.
  printf '%s\n' 'loopback:lo:6d2b7a5c-0000-4000-8000-00000000006c' > "$tmp/list"
  : > "$tmp/calls"; : > "$tmp/envs"; echo ro,noatime > "$tmp/opts"
}
calls() { tr '\n' '|' < "$tmp/calls"; }
# wifi <password-or-empty> <args...>: run the helper with the password on stdin.
wifi() { local pass=$1; shift; printf '%s\n' "$pass" | bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
home="$conns/link705-52b23b0349e9.nmconnection"
# The Wi-Fi page's switch: Access Point without the file.
mode_file="$root/etc/link705/wifi-mode"
# refused <what>: exit 2 (in $rc), a message, no file, no nmcli, no mount.
refused() {
  [ "$rc" -eq 2 ] || fail "$1: exit $rc"
  [ -s "$tmp/err" ] || fail "$1: no message"
  [ -z "$(ls -A "$conns")" ] || fail "$1: a file was written: $(ls -A "$conns")"
  grep -q -E '^(nmcli|mount)' "$tmp/calls" && fail "$1: calls: $(calls)"
  return 0
}
# opened_around <what>: the card was opened and closed again, and every flush
# (write_atomic's) happened while it was open.
opened_around() {
  grep -q '^mount -o remount,rw /$' "$tmp/calls" || fail "$1: card not opened: $(calls)"
  grep -q '^mount -o remount,ro /$' "$tmp/calls" || fail "$1: card not closed: $(calls)"
  grep -q 'card was ro' "$tmp/calls" && fail "$1: a flush with the card closed: $(calls)"
  [ "$(cat "$tmp/opts")" = ro ] || fail "$1: card left $(cat "$tmp/opts")"
  return 0
}

# --- save ---
reset
wifi 'correct horse' save HomeWiFi || fail "save: exit $?: $(cat "$tmp/err")"
[ -f "$home" ] || fail "save: no file; have: $(ls -A "$conns")"
grep -q -x 'ssid=72;111;109;101;87;105;70;105;' "$home" || fail "save: ssid line: $(cat "$home")"
grep -q -x 'psk=correct horse' "$home" || fail "save: psk line: $(cat "$home")"
grep -q -x 'id=link705-wifi-52b23b0349e9' "$home" || fail "save: id line"
grep -q -x 'uuid=52b23b03-49e9-19ae-c940-a5c90be40170' "$home" || fail "save: uuid line"
[ "$(stat -c %a "$home" 2>/dev/null || stat -f %Lp "$home")" = 600 ] || fail "save: mode is not 600"
grep -q -x "nmcli connection load $home" "$tmp/calls" || fail "save: no load: $(calls)"
calls | grep -q -F "nmcli connection load $home|nmcli -t -f UUID connection show|" || fail "save: the listing was not checked after the load: $(calls)"
grep -q 'correct horse' "$tmp/calls" && fail "save: the password is in the calls"
grep -q 'correct horse' "$tmp/envs" && fail "save: the password is in nmcli's environment"
grep -q 'correct horse' "$tmp/out" "$tmp/err" && fail "save: the password was printed"
opened_around save
[ "$(cat "$mode_file" 2>/dev/null)" = client ] || fail "save: the card was not set to Wi-Fi Client: '$(cat "$mode_file" 2>/dev/null)'"
ok "save: keyfile with the name's bytes and the password, mode 600, loaded, card open around it; the card set to Wi-Fi Client"

reset; : > "$tmp/load-ignored"
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "save, load ignored: exit $rc"
grep -q -x -F "wifi: NetworkManager did not accept this network; nothing was saved" "$tmp/err" || fail "save, load ignored: message: $(cat "$tmp/err")"
[ -z "$(ls -A "$conns")" ] || fail "save, load ignored: a file is left: $(ls -A "$conns")"
grep -q 'correct horse' "$tmp/calls" "$tmp/envs" "$tmp/out" "$tmp/err" && fail "save, load ignored: the password was shown or passed on"
opened_around "save, load ignored"
[ ! -e "$mode_file" ] || fail "save, load ignored: the card was set to Wi-Fi Client"
sed -n '/remount,rw/,/remount,ro/p' "$tmp/calls" | grep -q -x 'nmcli -t -f UUID connection show' || fail "save, load ignored: not checked with the card open: $(calls)"
ok "save: a file NetworkManager loads with exit 0 but does not list: exit 1, said so, file removed with the card open, card closed, no password shown"

reset
want='[connection]
id=link705-wifi-52b23b0349e9
uuid=52b23b03-49e9-19ae-c940-a5c90be40170
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid=72;111;109;101;87;105;70;105;

[wifi-security]
key-mgmt=wpa-psk
psk=correct horse

[ipv4]
method=auto

[ipv6]
method=auto'
wifi 'correct horse' save HomeWiFi || fail "save content: exit $?"
[ "$(cat "$home")" = "$want" ] || fail "save content: file is:
$(cat "$home")"
ok "save: the whole file as the brief shows it"

reset
wifi 'correct horse' save HomeWiFi || fail "save twice: first: exit $?"
wifi 'battery staple' save HomeWiFi || fail "save twice: second: exit $?"
[ "$(ls -A "$conns")" = "$(basename "$home")" ] || fail "save twice: files: $(ls -A "$conns")"
grep -q -x 'psk=battery staple' "$home" || fail "save twice: psk: $(grep psk "$home")"
grep -q 'correct horse' "$home" && fail "save twice: the old password is still there"
grep -q -x 'uuid=52b23b03-49e9-19ae-c940-a5c90be40170' "$home" || fail "save twice: uuid changed: $(grep uuid "$home")"
[ ! -e "$home~" ] || fail "save twice: the earlier file's ~ copy is left"
ok "save twice: one file, same id and uuid, with the new password; no ~ copy left"

# A password saved again leaves the first in no file under the root: a hard
# link the test makes to the old file shows that its blocks were
# overwritten, and rm keeps a copy of each file it is given (what was on the
# card at its removal) to show that the ~ copy was overwritten first.
removed_copies() {
  fake rm 'mkdir -p '"$tmp"'/removed; for a; do [ -f "$a" ] && [ ! -L "$a" ] && cp "$a" '"$tmp"'/removed/; done; exec /bin/rm "$@"'
  chmod 0755 "$tmp/bin/rm"; /bin/rm -rf "$tmp/removed"
}
no_old_password() {
  grep -r -l -F "$2" "$root" && fail "$1: the first password is still in a file under the root"
  [ ! -d "$tmp/removed" ] || ! grep -r -l -F "$2" "$tmp/removed" >/dev/null || fail "$1: a file was removed still holding the first password: $(grep -r -l -F "$2" "$tmp/removed")"
  ls -A "$conns" | grep -q -E '\.[A-Za-z0-9]{6}$' && fail "$1: a leftover in NetworkManager's directory: $(ls -A "$conns")"
  return 0
}
reset
wifi 'correct horse' save HomeWiFi || fail "save again: first: exit $?"
ln "$home" "$root/old-home"; removed_copies
wifi 'battery staple' save HomeWiFi || fail "save again: second: exit $?: $(cat "$tmp/err")"
grep -q -x 'psk=battery staple' "$home" || fail "save again: the new password is not saved"
[ -s "$root/old-home" ] || fail "save again: the old file's other name is empty (not overwritten in place)"
no_old_password "save again" 'correct horse'
reset
wifi longer-password ap-save Shack || fail "ap-save again: first: exit $?"
ln "$ap" "$root/old-ap"; removed_copies
wifi other-password ap-save Shack || fail "ap-save again: second: exit $?: $(cat "$tmp/err")"
grep -q -x 'psk=other-password' "$ap" || fail "ap-save again: the new password is not saved"
no_old_password "ap-save again" 'longer-password'
/bin/rm -f "$root/old-ap"; ln "$ap" "$root/old-ap"; removed_copies
wifi '' ap-default || fail "ap-default after ap-save: exit $?: $(cat "$tmp/err")"
grep -q -x 'psk=abcdefgh' "$ap" || fail "ap-default after ap-save: not abcdefgh"
no_old_password "ap-default after ap-save" 'other-password'
ok "a network saved again, the card's own network saved again, and ap-default: the first password in no file under the root (a hard link made to the old file beforehand holds none of it), no ~ copy removed holding it, no leftover"

# A ~ copy left over from before is overwritten before it is removed.
reset
wifi 'correct horse' save HomeWiFi || fail "stale copy: first save: exit $?"
printf 'psk=stale secret\n' > "$home~"; ln "$home~" "$root/old-copy"; removed_copies
wifi 'battery staple' save HomeWiFi || fail "stale copy: second save: exit $?: $(cat "$tmp/err")"
no_old_password "stale copy" 'stale secret'
no_old_password "stale copy" 'correct horse'
ok "a ~ copy left from before is overwritten before it is removed"

# The guard: a ~ copy that is the network's file itself (another name of it)
# is only removed, never overwritten: a save NetworkManager then refuses puts
# the earlier file back whole.
reset
wifi 'correct horse' save HomeWiFi || fail "~ is the file: first save: exit $?"
ln "$home" "$home~"; cp -p "$home" "$tmp/home-whole"
: > "$tmp/load-says"
wifi 'battery staple' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "~ is the file: exit $rc"
cmp -s "$home" "$tmp/home-whole" || fail "~ is the file: the earlier file is not back whole: $(od -c "$home" | head -2)"
[ ! -e "$home~" ] || fail "~ is the file: the ~ copy is left"
/bin/rm -f "$tmp/home-whole" "$tmp/load-says"
ok "a ~ copy that is another name of the network's file itself is removed without being overwritten: a refused save puts the earlier file back whole"

# A save NetworkManager refuses: the password just typed is in no file
# under the root afterwards, a hard link the test makes to the refused file
# (made by the fake load, the moment NetworkManager reads it) included.
refused_link() {
  fake nmcli 'case "$*" in "connection load "*) [ -e '"$tmp"'/refused-link ] || /bin/ln "$3" '"$tmp"'/refused-link ;; esac
'"$nmcli_ok"
  chmod 0755 "$tmp/bin/nmcli"; /bin/rm -f "$tmp/refused-link"
}
reset; : > "$tmp/load-says"; refused_link; removed_copies
wifi 'typed-secret-1' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] && [ -z "$(ls -A "$conns")" ] || fail "first save refused: exit $rc, files $(ls -A "$conns")"
[ -s "$tmp/refused-link" ] || fail "first save refused: the refused file's other name is empty (not overwritten in place)"
grep -l -F 'typed-secret-1' "$tmp/refused-link" >/dev/null && fail "first save refused: the refused file was not overwritten before it was removed"
no_old_password "first save refused" 'typed-secret-1'
reset
wifi 'correct horse' save HomeWiFi || fail "re-save refused: first save: exit $?"
: > "$tmp/load-says"; refused_link; removed_copies
wifi 'typed-secret-2' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] && grep -q -x 'psk=correct horse' "$home" || fail "re-save refused: exit $rc, or the earlier file not back: $(cat "$home")"
[ "$(stat -c %a "$home" 2>/dev/null || stat -f %Lp "$home")" = 600 ] || fail "re-save refused: the earlier file is not mode 600"
grep -l -F 'typed-secret-2' "$tmp/refused-link" >/dev/null && fail "re-save refused: the refused file was not overwritten when the earlier one was put back"
no_old_password "re-save refused" 'typed-secret-2'
[ ! -e "$home~" ] || fail "re-save refused: the ~ copy is left"
/bin/rm -f "$tmp/refused-link"
ok "a save NetworkManager refuses, first or again: the password just typed in no file under the root (a hard link to the refused file holds none of it), the earlier file back (600) and no ~ copy left"

nothing='wifi: NetworkManager did not accept this network; nothing was saved'
# refused_cleanly <what> <password>: exit 1 (in $rc), the first message, the
# card closed, the password nowhere.
refused_cleanly() {
  [ "$rc" -eq 1 ] || fail "$1: exit $rc"
  grep -q -x -F "$nothing" "$tmp/err" || fail "$1: message: $(cat "$tmp/err")"
  [ "$(cat "$tmp/opts")" = ro ] || fail "$1: card left $(cat "$tmp/opts")"
  grep -q -F "$2" "$tmp/calls" "$tmp/envs" "$tmp/out" "$tmp/err" && fail "$1: the password was shown or passed on"
  return 0
}

reset
wifi 'correct horse' save HomeWiFi || fail "re-save refused: first save: exit $?"
cp "$home" "$tmp/home-before"; : > "$tmp/load-says"; : > "$tmp/calls"
wifi 'battery staple' save HomeWiFi; rc=$?
refused_cleanly "re-save refused" 'battery staple'
cmp -s "$home" "$tmp/home-before" || fail "re-save refused: the earlier file is not back: $(cat "$home")"
[ "$(stat -c %a "$home" 2>/dev/null || stat -f %Lp "$home")" = 600 ] || fail "re-save refused: the earlier file is not mode 600"
[ "$(ls -A "$conns")" = "$(basename "$home")" ] || fail "re-save refused: files: $(ls -A "$conns")"
[ "$(grep -c -x "nmcli connection load $home" "$tmp/calls")" -eq 2 ] || fail "re-save refused: the earlier file was not loaded again: $(calls)"
grep -q 'Could not load file' "$tmp/err" || fail "re-save refused: the load's message is not shown"
ok "a re-save NetworkManager refuses (Could not load, exit 0, old uuid listed): the earlier file is back byte for byte and loaded again, exit 1"

reset; : > "$tmp/load-says"
wifi 'correct horse' save HomeWiFi; rc=$?
refused_cleanly "first save refused" 'correct horse'
[ -z "$(ls -A "$conns")" ] || fail "first save refused: files: $(ls -A "$conns")"
# The listing is read before anything is written (the limit of saved
# networks needs it): one that fails stops the save with the card unopened.
reset; : > "$tmp/list-fails"
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "listing fails: exit $rc"
grep -q -x -F "wifi: cannot list the saved networks (nmcli failed); nothing was saved" "$tmp/err" || fail "listing fails: message: $(cat "$tmp/err")"
grep -q -E '^(mount|nmcli connection load)' "$tmp/calls" && fail "listing fails: the card was opened or a file loaded: $(calls)"
grep -q -F 'correct horse' "$tmp/calls" "$tmp/envs" "$tmp/out" "$tmp/err" && fail "listing fails: the password was shown or passed on"
[ -z "$(ls -A "$conns" 2>/dev/null)" ] || fail "listing fails: files: $(ls -A "$conns")"
ok "a first save that is refused, or whose listing cannot be read, leaves no file"

reset; : > "$tmp/load-locks-dir"; : > "$tmp/load-says"
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "removal fails: exit $rc"
grep -q -x -F "wifi: NetworkManager did not accept this network, and the file could not be put back: $home" "$tmp/err" || fail "removal fails: message: $(cat "$tmp/err")"
grep -q -F "$nothing" "$tmp/err" && fail "removal fails: says nothing was saved"
[ "$(cat "$tmp/opts")" = ro ] || fail "removal fails: card left $(cat "$tmp/opts")"
grep -q 'correct horse' "$tmp/calls" "$tmp/out" "$tmp/err" && fail "removal fails: the password was shown"
reset
wifi 'correct horse' save HomeWiFi || fail "put back fails: first save: exit $?"
: > "$tmp/load-locks-dir"; : > "$tmp/load-says"
wifi 'battery staple' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "put back fails: exit $rc"
grep -q -x -F "wifi: NetworkManager did not accept this network, and the file could not be put back: $home" "$tmp/err" || fail "put back fails: message: $(cat "$tmp/err")"
[ "$(cat "$tmp/opts")" = ro ] || fail "put back fails: card left $(cat "$tmp/opts")"
ok "a refused file that cannot be removed or put back: exit 1, the message names the file, card closed"

# --- odd characters ---
reset
odd=' a\b#c;d=e"f'"'"'$(id) '
wifi "$odd" save HomeWiFi || fail "odd password: exit $?: $(cat "$tmp/err")"
want='psk=\sa\\b#c;d=e"f'"'"'$(id) '
grep -q -x -F "$want" "$home" || fail "odd password: psk line: $(grep psk "$home")"
others=$(grep -v '^ ' "$tmp/calls" | sed 's/ .*//' | grep -v -x -E 'nmcli|mount|findmnt|flock|sync')
[ -z "$others" ] || fail "odd password: other commands ran: $others"
ok "odd password: escaped as \\s and \\\\, nothing in it run"

reset
wifi 'correct horse' save 'Café "5G"' || fail "odd name: exit $?: $(cat "$tmp/err")"
f=$(ls "$conns"/link705-*.nmconnection) || fail "odd name: no file"
grep -q -x 'ssid=67;97;102;195;169;32;34;53;71;34;' "$f" || fail "odd name: ssid: $(grep ssid "$f")"
grep -q 'Caf' "$f" && fail "odd name: the name is in the file outside ssid="
ok "odd name: its UTF-8 bytes in ssid=, and nowhere else"

reset
wifi 'correct horse' save link705-ap || fail "named link705-ap: exit $?: $(cat "$tmp/err")"
f="$conns/link705-d1dec3967b07.nmconnection"
[ -f "$f" ] || fail "named link705-ap: no file; have: $(ls -A "$conns")"
[ ! -e "$ap" ] || fail "named link705-ap: the access point's file was written"
grep -q -x 'id=link705-wifi-d1dec3967b07' "$f" || fail "named link705-ap: id: $(grep '^id' "$f")"
grep -q -x 'uuid=d1dec396-7b07-3712-ff08-e9e08ab706a3' "$f" || fail "named link705-ap: uuid: $(grep uuid "$f")"
grep -q -x 'mode=infrastructure' "$f" || fail "named link705-ap: not a client file"
ok "a network named link705-ap is an ordinary saved network with its own id and uuid"

reset
fake od 'exit 1'; chmod 0755 "$tmp/bin/od"
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "od fails: exit $rc"
[ -z "$(ls -A "$conns")" ] || fail "od fails: a file was written: $(ls -A "$conns")"
wifi longer-password ap-save Shack; rc=$?
[ "$rc" -eq 1 ] || fail "od fails, ap-save: exit $rc"
[ ! -e "$ap" ] || fail "od fails, ap-save: a file was written"
reset
fake sha256sum 'exit 1'; chmod 0755 "$tmp/bin/sha256sum"
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "sha256sum fails: exit $rc"
[ -z "$(ls -A "$conns")" ] || fail "sha256sum fails: a file was written: $(ls -A "$conns")"
ok "od or sha256sum failing: exit 1, no file"

# --- name length in bytes ---
reset
n16=''; for _ in $(seq 16); do n16="${n16}ß"; done
wifi 'correct horse' save "$n16" || fail "16 x ß: exit $?: $(cat "$tmp/err")"
ok "a name of 32 bytes (sixteen ß) is accepted"

for bad in "${n16}ß" "" "$(printf 'Home\nWiFi')" "$(printf 'Home\tWiFi')" "$(printf 'Home\177')" "123456789012345678901234567890123"; do
  reset
  wifi 'correct horse' save "$bad"; rc=$?
  refused "name '$bad'"
done
ok "names of 34 bytes, 33 bytes, none, with a line break, a tab or a DEL: refused, nothing written"

reset
bash "$script" save </dev/null >/dev/null 2>"$tmp/err"; rc=$?
refused "save with no name"
bash "$script" save a b </dev/null >/dev/null 2>"$tmp/err"; rc=$?
refused "save with two names"
ok "save with no name or two: refused"

# --- password length ---
for good in 12345678 "$(printf '%063d' 0)"; do
  reset
  wifi "$good" save HomeWiFi || fail "password of ${#good}: exit $?"
done
ok "passwords of 8 and 63 characters are accepted"

for bad in 1234567 "$(printf '%064d' 0)" "$(printf 'correct\thorse')" "$(printf 'correct horse\177')" "$(printf 'caf\303\251 horse')" ""; do
  reset
  wifi "$bad" save HomeWiFi; rc=$?
  refused "password '$bad'"
  grep -q -F "$bad" "$tmp/err" && [ -n "$bad" ] && fail "password '$bad' is in the message"
done
reset
bash "$script" save HomeWiFi </dev/null >/dev/null 2>"$tmp/err"; rc=$?
refused "no password at all"
ok "passwords of 7 and 64, with a tab, a DEL, a non-ASCII letter, empty or missing: refused"

# --- the card's own network ---
reset
wifi longer-password ap-save Shack || fail "ap-save: exit $?: $(cat "$tmp/err")"
want='[connection]
id=link705-ap
uuid=1f70507a-0705-4a05-8705-a00000000705
type=wifi
interface-name=wlan0
autoconnect=false

[wifi]
mode=ap
ssid=83;104;97;99;107;
band=bg
channel=6

[wifi-security]
key-mgmt=wpa-psk
pmf=1
proto=rsn
pairwise=ccmp
group=ccmp
psk=longer-password

[ipv4]
method=shared
address1=10.42.0.1/24

[ipv6]
method=ignore'
[ "$(cat "$ap")" = "$want" ] || fail "ap-save: file is:
$(cat "$ap")"
[ "$(stat -c %a "$ap" 2>/dev/null || stat -f %Lp "$ap")" = 600 ] || fail "ap-save: mode is not 600"
grep -q '^nmcli' "$tmp/calls" && fail "ap-save called nmcli: $(calls)"
grep -q 'longer-password' "$tmp/calls" && fail "ap-save: password in the calls"
opened_around ap-save
ok "ap-save: the access point's file with the new name and password, WPA2 (rsn, ccmp) only, pmf=1 (protected frames off), no nmcli"

wifi '' ap-default || fail "ap-default: exit $?: $(cat "$tmp/err")"
want=${want/ssid=83;104;97;99;107;/ssid=76;105;110;107;45;55;48;53;}
want=${want/psk=longer-password/psk=abcdefgh}
[ "$(cat "$ap")" = "$want" ] || fail "ap-default: file is:
$(cat "$ap")"
grep -q '^nmcli' "$tmp/calls" && fail "ap-default called nmcli: $(calls)"
ok "ap-default: the whole file, back to Link-705 and abcdefgh, WPA2 only, pmf=1"

reset
wifi 1234567 ap-save Shack; rc=$?
refused "ap-save short password"
wifi longer-password ap-save ''; rc=$?
refused "ap-save no name"
bash "$script" ap-default extra </dev/null >/dev/null 2>"$tmp/err"; rc=$?
refused "ap-default with a word"
ok "ap-save and ap-default refuse bad input"

# --- forget ---
home_uuid=52b23b03-49e9-19ae-c940-a5c90be40170
ap_uuid=1f70507a-0705-4a05-8705-a00000000705
plan_uuid=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
other_uuid=bbbbbbbb-cccc-dddd-eeee-ffffffffffff
wired_uuid=0c0c0c0c-1111-2222-3333-444444444444
run_conns="$root/run/NetworkManager/system-connections"
plan_run="$run_conns/netplan-wlan0-HomeWiFi.nmconnection"
plan_yaml="$root/etc/netplan/90-NM-$plan_uuid.yaml"
other_yaml="$root/etc/netplan/90-NM-$other_uuid.yaml"
# filename <uuid> <path>: the FILENAME NetworkManager gives for a connection.
filename() { mkdir -p "$tmp/fn"; printf '%s\n' "$2" > "$tmp/fn/$1"; }
# files: every file and link under $root, sorted.
files() { (cd "$root" && find . \( -type f -o -type l \) | LC_ALL=C sort); }
snapshot() { files > "$tmp/files-before"; : > "$tmp/calls"; }
# listing: a network saved here, two from Imager (netplan), the card's own and
# a wired one, each with its file; /etc/passwd as something never to remove.
# rm is logged, with whether the card was open.
listing() {
  printf '%s\n' "802-3-ethernet:Wired connection 1:$wired_uuid" \
    "802-11-wireless:link705-wifi-52b23b0349e9:$home_uuid" \
    "802-11-wireless:netplan-wlan0-HomeWiFi:$plan_uuid" \
    "802-11-wireless:netplan-wlan0-Shack:$other_uuid" \
    "802-11-wireless:link705-ap:$ap_uuid" > "$tmp/list"
  mkdir -p "$run_conns" "$root/etc/netplan"
  for f in "$home" "$ap" "$plan_run" "$plan_yaml" "$other_yaml" "$run_conns/netplan-wlan0-Shack.nmconnection" "$run_conns/wired.nmconnection" "$root/etc/passwd"; do
    echo x > "$f"
  done
  filename "$home_uuid" /etc/NetworkManager/system-connections/link705-52b23b0349e9.nmconnection
  filename "$plan_uuid" /run/NetworkManager/system-connections/netplan-wlan0-HomeWiFi.nmconnection
  filename "$other_uuid" /run/NetworkManager/system-connections/netplan-wlan0-Shack.nmconnection
  filename "$ap_uuid" /etc/NetworkManager/system-connections/link705-ap.nmconnection
  filename "$wired_uuid" /run/NetworkManager/system-connections/wired.nmconnection
  fake rm 'echo "  card was $(cat '"$tmp"'/opts)" >> '"$tmp"'/calls; exec /bin/rm "$@"'; chmod 0755 "$tmp/bin/rm"
  snapshot
}
# only_gone <what> [<path>...]: of the files there before, exactly these are gone.
only_gone() {
  local what=$1 p want; shift
  want=$(cat "$tmp/files-before")
  for p in "$@"; do want=$(printf '%s\n' "$want" | grep -v -x -F ".${p#"$root"}"); done
  [ "$(files)" = "$want" ] || fail "$what: files are:
$(files)"
}
# closed <what>: the card is read-only (again, if it was opened) and nobody
# holds it.
closed() {
  case "$(cat "$tmp/opts")" in ro|ro,*) ;; *) fail "$1: card left $(cat "$tmp/opts")" ;; esac
  [ "$(cat "$tmp/run/card.users" 2>/dev/null || echo 0)" = 0 ] || fail "$1: card.users is $(cat "$tmp/run/card.users" 2>/dev/null)"
}
no_delete() { grep -q 'connection delete' "$tmp/calls" && fail "$1: nmcli connection delete was called: $(calls)"; return 0; }

reset; listing
wifi '' forget "$home_uuid" || fail "forget saved: exit $?: $(cat "$tmp/err")"
only_gone "forget saved" "$home"
[ ! -s "$tmp/out" ] || fail "forget saved: printed: $(cat "$tmp/out")"
# remove_secret sets the file aside (<file>.XXXXXX) before it removes it.
calls | sed -E 's#(\.nmconnection)\.[A-Za-z0-9]{6}\|#\1.ASIDE|#g' | grep -q -F "rm -f -- $home.ASIDE|  card was rw|nmcli connection reload|  card was rw|" || fail "forget saved: no removal then reload: $(calls)"
no_delete "forget saved"
opened_around "forget saved"
sed -n '/remount,rw/,/remount,ro/p' "$tmp/calls" | grep -q -x 'nmcli -t -f UUID connection show' || fail "forget saved: not checked with the card open: $(calls)"
closed "forget saved"
ok "forget a network saved here: its file removed with the card open, reloaded, no delete, card closed, exit 0"

reset; listing
wifi '' forget "$plan_uuid" || fail "forget netplan: exit $?: $(cat "$tmp/err")"
only_gone "forget netplan" "$plan_yaml" "$plan_run"
grep -F "rm -f -- $plan_yaml." "$tmp/calls" | grep -q -E '\.yaml\.[A-Za-z0-9]{6}$' || fail "forget netplan: netplan file not set aside and removed by rm: $(calls)"
grep -q -x 'nmcli connection reload' "$tmp/calls" || fail "forget netplan: no reload: $(calls)"
no_delete "forget netplan"
opened_around "forget netplan"
ok "forget a network set in Imager: its /etc/netplan file and its /run file removed, another's netplan file untouched, reloaded, exit 0"

# forget: each file overwritten in place before it is removed; a link there
# is removed as a link, its target untouched.
reset; listing
printf 'psk=forget-secret-1\n' > "$home"; ln "$home" "$tmp/home-link"
wifi '' forget "$home_uuid" || fail "forget, overwritten: exit $?: $(cat "$tmp/err")"
[ -s "$tmp/home-link" ] && ! grep -q -F 'forget-secret-1' "$tmp/home-link" || fail "forget, overwritten: the file was not overwritten before it was removed"
grep -r -l -F 'forget-secret-1' "$root" && fail "forget, overwritten: the password is still in a file under the root"
reset; listing
printf 'psk=forget-secret-2\n' > "$plan_yaml"; printf 'psk=forget-secret-2\n' > "$plan_run"; ln "$plan_yaml" "$tmp/plan-link"; ln "$plan_run" "$tmp/run-link"
wifi '' forget "$plan_uuid" || fail "forget netplan, overwritten: exit $?: $(cat "$tmp/err")"
for l in "$tmp/plan-link" "$tmp/run-link"; do
  [ -s "$l" ] && ! grep -q -F 'forget-secret-2' "$l" || fail "forget netplan, overwritten: ${l##*/} was not overwritten"
done
reset; listing
echo 'outside-secret' > "$tmp/outside-target"; /bin/rm -f "$home"; ln -s "$tmp/outside-target" "$home"
wifi '' forget "$home_uuid" || fail "forget, a link: exit $?: $(cat "$tmp/err")"
[ ! -L "$home" ] && [ "$(cat "$tmp/outside-target")" = outside-secret ] || fail "forget, a link: not removed as a link, or its target written"
/bin/rm -f "$tmp/home-link" "$tmp/plan-link" "$tmp/run-link" "$tmp/outside-target"
ok "forget: the network's files (saved here, or set in Imager: the netplan file and its /run copy) overwritten in place before they are removed; a link there removed as a link, its target untouched"

reset; listing; /bin/rm "$plan_yaml"; snapshot
wifi '' forget "$plan_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "netplan file missing: exit $rc"
grep -q -x -F "wifi: this network is gone for now, but the file that brings it back at the next boot was not found in /etc/netplan" "$tmp/err" || fail "netplan file missing: message: $(cat "$tmp/err")"
only_gone "netplan file missing" "$plan_run"
grep -q -x 'nmcli connection reload' "$tmp/calls" || fail "netplan file missing: no reload: $(calls)"
opened_around "netplan file missing"
ok "a netplan network whose /etc/netplan file is missing: the /run file removed, reloaded, exit 1, said so"

cannot='wifi: cannot find the file that holds this network; it was not forgotten'
for fn in '' /etc/passwd /etc/NetworkManager/system-connections/../../passwd /run/NetworkManager/system-connections/../../../etc/passwd \
  /etc/NetworkManager/system-connections/.. /etc/NetworkManager/system-connections/ /etc/NetworkManager/system-connectionsX \
  etc/NetworkManager/system-connections/link705-52b23b0349e9.nmconnection /etc/NetworkManager/system-connections/sub/x.nmconnection \
  /etc/NetworkManager/system-connections/missing.nmconnection /etc/NetworkManager/system-connections/link705-ap.nmconnection \
  "/etc/netplan/90-NM-$other_uuid.yaml"; do
  reset; listing
  if [ -n "$fn" ]; then filename "$home_uuid" "$fn"; else /bin/rm "$tmp/fn/$home_uuid"; fi
  mkdir -p "$conns/sub"; echo x > "$conns/sub/x.nmconnection"; echo x > "$root/etc/NetworkManager/system-connectionsX"
  snapshot
  wifi '' forget "$home_uuid"; rc=$?
  [ "$rc" -eq 1 ] || fail "FILENAME '$fn': exit $rc"
  grep -q -x -F "$cannot" "$tmp/err" || fail "FILENAME '$fn': message: $(cat "$tmp/err")"
  only_gone "FILENAME '$fn'"
  grep -q -E '^(rm |nmcli connection reload)' "$tmp/calls" && fail "FILENAME '$fn': calls: $(calls)"
  closed "FILENAME '$fn'"
done
ok "a FILENAME that is empty, outside the three directories, holds /../ or a subdirectory, names no file or the card's own network: exit 1, said so, nothing removed, no reload"

reset; listing
odd="$conns/odd:na\\me.nmconnection"; echo x > "$odd"; snapshot
filename "$home_uuid" '/etc/NetworkManager/system-connections/odd:na\me.nmconnection'
grep -q -F 'odd\:na\\me' <(nmcli -t -f TYPE,UUID,FILENAME connection show) || fail "escaped FILENAME: the fake does not escape"
: > "$tmp/calls"
wifi '' forget "$home_uuid" || fail "escaped FILENAME: exit $?: $(cat "$tmp/err")"
only_gone "escaped FILENAME" "$odd"
ok "a FILENAME with an escaped : and \\ in it is found and removed"

reset; listing; : > "$tmp/reload-keeps"
wifi '' forget "$home_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "still listed: exit $rc"
grep -q -x -F "wifi: the network's file was removed, but NetworkManager still lists it; reboot the card" "$tmp/err" || fail "still listed: message: $(cat "$tmp/err")"
only_gone "still listed" "$home"
closed "still listed"
reset; listing; : > "$tmp/reload-breaks-list"
wifi '' forget "$home_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "listing fails: exit $rc"
grep -q -x -F "wifi: the network's file was removed; could not confirm that NetworkManager dropped it" "$tmp/err" || fail "listing fails: message: $(cat "$tmp/err")"
closed "listing fails"
ok "still listed after the reload, or a listing that fails after it: exit 1, said so, card closed"

reset; listing; chmod u-w "$conns"
wifi '' forget "$home_uuid"; rc=$?
chmod u+w "$conns"
[ "$rc" -eq 1 ] || fail "removal fails: exit $rc"
grep -q -F "$home" "$tmp/err" || fail "removal fails: the path is not in the message: $(cat "$tmp/err")"
only_gone "removal fails"
grep -q -x 'nmcli connection reload' "$tmp/calls" && fail "removal fails: reloaded: $(calls)"
closed "removal fails"
reset; listing; chmod u-w "$root/etc/netplan"
wifi '' forget "$plan_uuid"; rc=$?
chmod u+w "$root/etc/netplan"
[ "$rc" -eq 1 ] || fail "netplan removal fails: exit $rc"
grep -q -F "$plan_yaml" "$tmp/err" || fail "netplan removal fails: the path is not in the message: $(cat "$tmp/err")"
only_gone "netplan removal fails"
closed "netplan removal fails"
ok "a removal that fails: exit 1, the path in the message, nothing else removed, no reload, card closed"

# --- forget the network the card is on ---
reset; listing; echo "$home_uuid" > "$tmp/on"
wifi '' forget "$home_uuid" || fail "forget active: exit $?: $(cat "$tmp/err")"
only_gone "forget active" "$home"
[ "$(cat "$tmp/out")" = reboot ] || fail "forget active: printed '$(cat "$tmp/out")', not reboot"
grep -q 'connection reload' "$tmp/calls" && fail "forget active: reloaded: $(calls)"
grep -q -x 'nmcli -t -f UUID connection show' "$tmp/calls" && fail "forget active: the listing was checked: $(calls)"
no_delete "forget active"
opened_around "forget active"
closed "forget active"
reset; listing; echo "$plan_uuid" > "$tmp/on"
wifi '' forget "$plan_uuid" || fail "forget active netplan: exit $?: $(cat "$tmp/err")"
only_gone "forget active netplan" "$plan_yaml" "$plan_run"
[ "$(cat "$tmp/out")" = reboot ] || fail "forget active netplan: printed '$(cat "$tmp/out")'"
grep -q 'connection reload' "$tmp/calls" && fail "forget active netplan: reloaded: $(calls)"
closed "forget active netplan"
ok "forget the network wlan0 is on: its files removed, no reload, 'reboot' printed, exit 0, card closed"

reset; listing; echo "$plan_uuid" > "$tmp/on"; /bin/rm "$plan_yaml"; snapshot
wifi '' forget "$plan_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "active, no netplan file: exit $rc"
grep -q -x -F "wifi: cannot find the file that brings this network back at boot; it was not forgotten" "$tmp/err" || fail "active, no netplan file: message: $(cat "$tmp/err")"
only_gone "active, no netplan file"
grep -q -E '^(rm |nmcli connection reload)' "$tmp/calls" && fail "active, no netplan file: calls: $(calls)"
[ ! -s "$tmp/out" ] || fail "active, no netplan file: printed $(cat "$tmp/out")"
closed "active, no netplan file"
ok "the network wlan0 is on, with no /etc/netplan file: nothing removed, exit 1, said so"

reset; listing; : > "$tmp/device-fails"
wifi '' forget "$home_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "device listing fails: exit $rc"
grep -q -x -F "wifi: cannot tell which network the card is on (nmcli failed); it was not forgotten" "$tmp/err" || fail "device listing fails: message: $(cat "$tmp/err")"
only_gone "device listing fails"
grep -q -E '^(rm |nmcli connection reload|mount)' "$tmp/calls" && fail "device listing fails: calls: $(calls)"
ok "cannot tell which network wlan0 is on: exit 1, nothing opened or removed"

reset; listing; /bin/rm "$plan_yaml" "$plan_run"; snapshot
wifi '' forget "$plan_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "netplan, both gone: exit $rc"
grep -q -x -F "$cannot" "$tmp/err" || fail "netplan, both gone: message: $(cat "$tmp/err")"
grep -q -E '^(rm |nmcli connection reload)' "$tmp/calls" && fail "netplan, both gone: calls: $(calls)"
closed "netplan, both gone"
ok "a netplan network whose two files are both gone already: the 'cannot find' message, no reload"

reset; listing; chmod u-w "$run_conns"
wifi '' forget "$plan_uuid"; rc=$?
chmod u+w "$run_conns"
[ "$rc" -eq 1 ] || fail "run removal fails: exit $rc"
grep -q -x -F "wifi: could not remove $plan_run; the network is gone from the next boot" "$tmp/err" || fail "run removal fails: message: $(cat "$tmp/err")"
only_gone "run removal fails" "$plan_yaml"
grep -q 'connection reload' "$tmp/calls" && fail "run removal fails: reloaded"
closed "run removal fails"
ok "the /run file cannot be removed after the netplan file went: said, with 'gone from the next boot'"

# Malformed: no nmcli call at all.
for bad in netplan-wlan0-HomeWiFi HomeWiFi 52B23B03-49E9-19AE-C940-A5C90BE40170 52b23b03-49e9-19ae-c940-a5c90be4017 \
  52b23b0349e919aec940a5c90be40170 "x$home_uuid" "$home_uuid " "$(printf '%s\nx' "$home_uuid")" ''; do
  reset; listing
  wifi '' forget "$bad"; rc=$?
  [ "$rc" -eq 2 ] || fail "forget '$bad': exit $rc"
  [ -s "$tmp/err" ] || fail "forget '$bad': no message"
  grep -q -E '^(nmcli|rm )' "$tmp/calls" && fail "forget '$bad': calls: $(calls)"
  only_gone "forget '$bad'"
done
ok "forget with a name, an upper-case or malformed uuid, nothing: exit 2, no nmcli, nothing removed"

for bad in "$ap_uuid" 99999999-8888-7777-6666-555555555555 "$wired_uuid"; do
  reset; listing
  wifi '' forget "$bad"; rc=$?
  [ "$rc" -eq 2 ] || fail "forget '$bad': exit $rc"
  [ -s "$tmp/err" ] || fail "forget '$bad': no message"
  grep -q -E '^(nmcli connection (delete|reload)|mount|rm )' "$tmp/calls" && fail "forget '$bad': calls: $(calls)"
  only_gone "forget '$bad'"
done
ok "forget the access point's uuid, an unknown uuid, a wired connection's uuid: exit 2, nothing removed"

reset
fake nmcli 'exit 8'; chmod 0755 "$tmp/bin/nmcli"
wifi '' forget "$home_uuid"; rc=$?
[ "$rc" -eq 1 ] || fail "forget, nmcli fails: exit $rc"
grep -q -E '^(nmcli connection (delete|reload)|mount)' "$tmp/calls" && fail "forget, nmcli fails: calls: $(calls)"
reset
# The listing answers (nothing saved yet); it is the load that fails.
fake nmcli 'case "$*" in "connection load "*) exit 8 ;; esac; exit 0'; chmod 0755 "$tmp/bin/nmcli"
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 1 ] || fail "save, load fails: exit $rc"
[ "$(cat "$tmp/opts")" = ro ] || fail "save, load fails: card left open"
grep -q -x -F "wifi: NetworkManager did not accept this network; nothing was saved" "$tmp/err" || fail "save, load fails: message: $(cat "$tmp/err")"
[ -z "$(ls -A "$conns")" ] || fail "save, load fails: a file is left: $(ls -A "$conns")"
grep -q 'correct horse' "$tmp/calls" "$tmp/out" "$tmp/err" && fail "save, load fails: the password was shown"
ok "nmcli failing: exit 1, card closed again; a load that fails leaves no file and says nothing was saved"

# --- scan ---
reset
printf '%s\n' '40:Weak' '81:HomeWiFi' '55:Caf\:e\\x' '30:HomeWiFi' '90:HomeWiFi2' '70:' '60:   ' \
  '65:$(touch '"$tmp"'/pwned)' "50:$(printf 'Bad\rName')" "45:$(printf 'Tab\tName')" > "$tmp/scan"
bash "$script" scan </dev/null >"$tmp/out" 2>"$tmp/err" || fail "scan: exit $?: $(cat "$tmp/err")"
want='HomeWiFi2
HomeWiFi
$(touch '"$tmp"'/pwned)
Caf:e\x
Weak'
[ "$(cat "$tmp/run/nearby")" = "$want" ] || fail "scan: nearby is:
$(cat "$tmp/run/nearby")"
[ "$(tail -c 1 "$tmp/run/nearby" | od -An -c | tr -d ' ')" = '\n' ] || fail "scan: the last name has no line end"
[ ! -e "$tmp/pwned" ] || fail "scan: a name was run"
grep -q -E '^(mount|findmnt|flock)' "$tmp/calls" && fail "scan: the card was opened: $(calls)"
grep -q -x 'nmcli -t -f SIGNAL,SSID device wifi list --rescan yes' "$tmp/calls" || fail "scan: no scan: $(calls)"
[ -z "$(ls -A "$tmp/run" | grep -v -x nearby)" ] || fail "scan: left in the run directory: $(ls -A "$tmp/run")"
ok "scan: names strongest first, each once at its strongest, unescaped; blank names and names with control bytes dropped; nothing run; card not opened"

reset
for i in $(seq 1 45); do echo "$((100 - i)):net$i"; done > "$tmp/scan"
bash "$script" scan </dev/null >/dev/null 2>"$tmp/err" || fail "scan 45: exit $?"
[ "$(wc -l < "$tmp/run/nearby" | tr -d ' ')" = 40 ] || fail "scan 45: $(wc -l < "$tmp/run/nearby") lines"
[ "$(head -n 1 "$tmp/run/nearby")" = net1 ] && [ "$(tail -n 1 "$tmp/run/nearby")" = net40 ] || fail "scan 45: not the 40 strongest"
reset; : > "$tmp/scan"
bash "$script" scan </dev/null >/dev/null 2>"$tmp/err" || fail "scan empty: exit $?"
[ -f "$tmp/run/nearby" ] && [ ! -s "$tmp/run/nearby" ] || fail "scan empty: not an empty file"
ok "scan: more than 40 names are cut to the 40 strongest; nothing found gives an empty file"

reset; mkdir -p "$tmp/run"; echo OldNet > "$tmp/run/nearby"; : > "$tmp/scan-fails"
bash "$script" scan </dev/null >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "scan fails: exit $rc"
grep -q -x -F "wifi: could not look for networks now; the list is from the last time the card looked" "$tmp/err" || fail "scan fails: message: $(cat "$tmp/err")"
[ "$(cat "$tmp/run/nearby")" = OldNet ] || fail "scan fails: the old list changed: $(cat "$tmp/run/nearby")"
reset
bash "$script" scan now </dev/null >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 2 ] || fail "scan with an argument: exit $rc"
grep -q '^nmcli' "$tmp/calls" && fail "scan with an argument: nmcli was called"
ok "scan: nmcli failing leaves the old list, exit 1, said so; an argument: exit 2"

lookfail='wifi: could not look for networks now; the list is from the last time the card looked'
reset; mkdir -p "$tmp/run"; printf '%s\n' OldNet Other > "$tmp/run/nearby"; printf '%s\n' '70:' '60:   ' > "$tmp/scan"
bash "$script" scan </dev/null >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "empty scan over a list: exit $rc"
grep -q -x -F "$lookfail" "$tmp/err" || fail "empty scan over a list: message: $(cat "$tmp/err")"
[ "$(cat "$tmp/run/nearby")" = "OldNet
Other" ] || fail "empty scan over a list: the list changed: $(cat "$tmp/run/nearby")"
[ -z "$(ls -A "$tmp/run" | grep -v -x nearby)" ] || fail "empty scan over a list: left: $(ls -A "$tmp/run")"
reset; mkdir -p "$tmp/run"; printf '\n  \n' > "$tmp/run/nearby"; : > "$tmp/scan"
bash "$script" scan </dev/null >/dev/null 2>"$tmp/err" || fail "empty scan over an empty list: exit $?"
[ -f "$tmp/run/nearby" ] && [ ! -s "$tmp/run/nearby" ] || fail "empty scan over an empty list: not an empty file"
ok "scan: no name found keeps a list that has names (exit 1, said so); over a list with none, or no list, an empty file"

reset; mkdir -p "$tmp/run"; echo OldNet > "$tmp/run/nearby"; echo 70:NewNet > "$tmp/scan"
fake sort 'cat >/dev/null; exit 1'; chmod 0755 "$tmp/bin/sort"
bash "$script" scan </dev/null >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "sort fails: exit $rc"
grep -q -x -F "$lookfail" "$tmp/err" || fail "sort fails: message: $(cat "$tmp/err")"
[ "$(cat "$tmp/run/nearby")" = OldNet ] || fail "sort fails: the list changed: $(cat "$tmp/run/nearby")"
[ -z "$(ls -A "$tmp/run" | grep -v -x nearby)" ] || fail "sort fails: left: $(ls -A "$tmp/run")"
ok "scan: a stage of the pipeline that fails counts as a failed scan: the old list kept, exit 1"

# --- mode ---
ap_uuid=1f70507a-0705-4a05-8705-a00000000705
reset
wifi '' mode client; rc=$?
[ "$rc" -eq 2 ] || fail "mode client, nothing saved: exit $rc"
grep -q 'no network is saved' "$tmp/err" || fail "mode client, nothing saved: message: $(cat "$tmp/err")"
[ ! -e "$mode_file" ] || fail "mode client, nothing saved: written"
grep -q '^mount' "$tmp/calls" && fail "mode client, nothing saved: the card was opened"
echo "802-11-wireless:link705-ap:$ap_uuid" >> "$tmp/list"
wifi '' mode client; rc=$?
[ "$rc" -eq 2 ] || fail "mode client, only the card's own network: exit $rc"
[ ! -e "$mode_file" ] || fail "mode client, only the card's own network: written"
ok "mode client with no saved network (the card's own does not count): refused, nothing opened or written"

reset; echo '802-11-wireless:home:52b23b03-49e9-19ae-c940-a5c90be40170' >> "$tmp/list"
wifi '' mode client || fail "mode client: exit $?: $(cat "$tmp/err")"
[ "$(cat "$mode_file")" = client ] || fail "mode client: file is '$(cat "$mode_file")'"
[ "$(stat -c %a "$mode_file" 2>/dev/null || stat -f %Lp "$mode_file")" = 644 ] || fail "mode client: mode is not 644"
opened_around "mode client"
: > "$tmp/calls"
wifi '' mode ap || fail "mode ap: exit $?: $(cat "$tmp/err")"
[ "$(cat "$mode_file")" = ap ] || fail "mode ap: file is '$(cat "$mode_file")'"
opened_around "mode ap"
grep -q '^nmcli' "$tmp/calls" && fail "mode ap: nmcli was asked: $(calls)"
[ "$(ls -A "$conns")" = "" ] || fail "mode: a network file was written: $(ls -A "$conns")"
ok "mode client and mode ap: the word in /etc/link705/wifi-mode, mode 644, card open around it; ap asks nmcli nothing"

reset
wifi '' mode ap || fail "mode ap, nothing saved: exit $?"
[ "$(cat "$mode_file")" = ap ] || fail "mode ap, nothing saved: file is '$(cat "$mode_file")'"
ok "mode ap needs no saved network"

# The card's own network is saved from the Access Point side of the page.
reset; echo '802-11-wireless:home:52b23b03-49e9-19ae-c940-a5c90be40170' >> "$tmp/list"
wifi '' mode client || fail "ap-save over client: mode client: exit $?"
wifi 'new-ap-pass' ap-save Shack || fail "ap-save over client: exit $?: $(cat "$tmp/err")"
[ "$(cat "$mode_file")" = ap ] || fail "ap-save over client: the card is still '$(cat "$mode_file")'"
opened_around "ap-save over client"
wifi '' mode client || fail "ap-default over client: mode client: exit $?"
wifi '' ap-default || fail "ap-default over client: exit $?"
[ "$(cat "$mode_file")" = client ] || fail "ap-default over client: the switch was changed to '$(cat "$mode_file")'"
ok "ap-save also sets the card to Access Point; ap-default (net-choose, the installer, the factory reset) leaves the switch alone"

reset; echo '802-11-wireless:home:52b23b03-49e9-19ae-c940-a5c90be40170' >> "$tmp/list"; : > "$tmp/list-fails"
wifi '' mode client; rc=$?
[ "$rc" -eq 1 ] || fail "mode client, nmcli fails: exit $rc"
[ ! -e "$mode_file" ] || fail "mode client, nmcli fails: written"
grep -q '^mount' "$tmp/calls" && fail "mode client, nmcli fails: the card was opened"
ok "mode client when the saved networks cannot be listed: exit 1, nothing opened or written"

for args in 'mode' 'mode AP' 'mode Client' 'mode client ap' 'mode both' 'mode ../x'; do
  reset
  # shellcheck disable=SC2086
  wifi '' $args; rc=$?
  [ "$rc" -eq 2 ] || fail "wifi $args: exit $rc"
  [ ! -e "$mode_file" ] || fail "wifi $args: written"
  grep -q -E '^(nmcli|mount)' "$tmp/calls" && fail "wifi $args: calls: $(calls)"
done
ok "mode with no word, two, or any word but ap and client: exit 2, nothing asked, opened or written"

reset
wifi 'correct horse' save HomeWiFi || fail "save over ap: first save: exit $?"
wifi '' mode ap || fail "save over ap: mode ap: exit $?"
wifi 'correct horse' save Other || fail "save over ap: second save: exit $?"
[ "$(cat "$mode_file")" = client ] || fail "save over ap: file is '$(cat "$mode_file")'"
ok "a save on a card set to Access Point sets it to Wi-Fi Client again"

# --- usage ---
for args in "" "bogus" "forget" "forget a b"; do
  reset
  # shellcheck disable=SC2086
  bash "$script" $args </dev/null >/dev/null 2>"$tmp/err"; rc=$?
  refused "args '$args'"
done
ok "no word, an unknown word, forget with no id or two: exit 2"

# --- signals ---
reset
fake mount 'case "$*" in *remount,rw*) trap "" TERM; sleep 2; echo rw > '"$tmp"'/opts ;; *remount,ro*) echo ro > '"$tmp"'/opts ;; esac'; chmod 0755 "$tmp/bin/mount"
printf '%s\n' 'correct horse' > "$tmp/pass"
bash "$script" save HomeWiFi < "$tmp/pass" >/dev/null 2>&1 &
sp=$!
sleep 0.5; kill -TERM "$sp"; wait "$sp" 2>/dev/null
sleep 2
[ "$(cat "$tmp/run/card.users" 2>/dev/null)" = 0 ] || fail "TERM during the open: card.users is $(cat "$tmp/run/card.users" 2>/dev/null)"
[ "$(cat "$tmp/opts")" = ro ] || fail "TERM during the open: card left $(cat "$tmp/opts")"
# The listing for the limit of saved networks comes before the open; nothing after it.
grep '^nmcli' "$tmp/calls" | grep -q -v -x 'nmcli -t -f TYPE,UUID connection show' && fail "TERM during the open: nmcli was called for more than the listing: $(calls)"
ok "a signal during the open leaves the card read-only and loads nothing"

# --- the limit: the card keeps 15 saved networks ---
# full <n>: a list of n saved Wi-Fi networks besides the card's own and a wired one.
full() {
  local i
  { printf '802-3-ethernet:Wired connection 1:%s\n' "$wired_uuid"
    printf '802-11-wireless:link705-ap:%s\n' "$ap_uuid"
    for i in $(seq 1 "$1"); do printf '802-11-wireless:net-%s:00000000-0000-4000-8000-%012d\n' "$i" "$i"; done
  } > "$tmp/list"
}
reset; full 14
wifi 'correct horse' save HomeWiFi || fail "limit: the 15th network was refused: $(cat "$tmp/err")"
[ -e "$home" ] || fail "limit: the 15th network has no file"
reset; full 15
wifi 'correct horse' save HomeWiFi; rc=$?
[ "$rc" -eq 2 ] || fail "limit: a 16th network: exit $rc: $(cat "$tmp/err")"
grep -q -x -F "wifi: the card has 15 Wi-Fi networks saved, the most it keeps: forget one first" "$tmp/err" || fail "limit: message: $(cat "$tmp/err")"
[ -z "$(ls -A "$conns" 2>/dev/null)" ] || fail "limit: a file was written: $(ls -A "$conns")"
grep -q -E '^(mount|nmcli connection (load|reload))' "$tmp/calls" && fail "limit: the card was opened or a file loaded: $(calls)"
grep -q -F 'correct horse' "$tmp/calls" "$tmp/envs" "$tmp/out" "$tmp/err" && fail "limit: the password was shown or passed on"
[ ! -e "$mode_file" ] || fail "limit: the card was made a Wi-Fi Client"
# One of the 15 may be saved again (a new password), and the card's own network is never counted or refused.
reset; full 14; printf '802-11-wireless:link705-wifi-52b23b0349e9:%s\n' "$home_uuid" >> "$tmp/list"
wifi 'battery staple' save HomeWiFi || fail "limit: a saved network could not be saved again: $(cat "$tmp/err")"
grep -q -x 'psk=battery staple' "$home" || fail "limit: the new password is not in the file"
reset; full 15
wifi 'new-ap-pass' ap-save Link-705 || fail "limit: the card's own network was refused: $(cat "$tmp/err")"
ok "the card keeps 15 saved networks: the 15th is saved, a 16th is refused (exit 2, said, nothing written, card unopened), one of the 15 can be saved again, and the card's own network is not counted"
