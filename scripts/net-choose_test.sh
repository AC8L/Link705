#!/usr/bin/env bash
# Tests for deploy/helpers/net-choose.sh and deploy/link705-net.service: at
# boot a card set to Wi-Fi Client joins a saved network or becomes Link-705,
# one set to Access Point (as shipped) becomes Link-705 at once, and a
# link705-reset file on the boot partition puts Link-705 back as shipped.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/net-choose.sh"
unit="$repo/deploy/link705-net.service"
tmp="$(mktemp -d)"; trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; boot="$tmp/boot"
conns="$root/etc/NetworkManager/system-connections"
ap="$conns/link705-ap.nmconnection"
mkdir -p "$tmp/bin" "$tmp/lib"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/helpers/wifi.sh" "$tmp/lib/wifi"
fake() { printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
fake flock
fake sync
# sleep logs and returns at once; the helper counts its polls, not the clock.
fake sleep
# findmnt answers for / from $tmp/opts and for the boot partition from $tmp/boot-opts.
# A boot-opts of "fail" makes findmnt fail for the boot partition.
fake findmnt 'case "$*" in *" /") cat '"$tmp"'/opts ;; *) [ "$(cat '"$tmp"'/boot-opts)" != fail ] || exit 1; cat '"$tmp"'/boot-opts ;; esac'
# The boot partition is writable only while remounted rw (the reset file is
# then removable); / likewise through $tmp/opts.
mount_ok='case "$*" in
  *"remount,rw /") echo rw > '"$tmp"'/opts ;;
  *"remount,ro /") echo ro > '"$tmp"'/opts ;;
  *remount,rw*) echo rw > '"$tmp"'/boot-opts; chmod u+w '"$boot"' ;;
  *remount,ro*) echo ro > '"$tmp"'/boot-opts; chmod u-w '"$boot"' ;;
esac'
fake mount "$mount_ok"
ap_uuid=1f70507a-0705-4a05-8705-a00000000705
home_uuid=52b23b03-49e9-19ae-c940-a5c90be40170
# nmcli: $tmp/list holds TYPE:NAME:UUID lines and "connection show" prints the
# fields asked for. "device" prints wlan0 on the network $tmp/join-name (uuid
# $tmp/join-uuid; HomeWiFi by default) from poll number $tmp/join-at on,
# disconnected before; the CONNECTION or CON-UUID field as asked. "connection
# up uuid <the access point's>" fails when $tmp/up-fails exists; "connection
# up" by name always fails (two profiles may share a name). "connection load"
# fails once when $tmp/load-fails exists; otherwise it adds the file's uuid to
# the list, as NetworkManager does for a file it accepts, except while
# $tmp/load-ignored holds a number above 0: then it exits 0 and adds nothing
# (as NetworkManager 1.52 does for a file it refuses), and the number goes
# down by one. While $tmp/load-says holds a number above 0, a load prints
# "Could not load file '<file>'", exits 0 and changes nothing (a known
# connection stays listed under its old profile), and the number goes down by
# one. The UUID listing exits 8 when $tmp/list-fails exists. "general" says
# NetworkManager is
# running, except while it is "starting": always when $tmp/nm-never exists,
# and before check number $tmp/nm-running-at. The scan (wifi scan's) lists two
# networks with their signal, and fails when $tmp/scan-fails exists.
fake nmcli 'case "$*" in
  "-t -f RUNNING general")
    n=$(($(cat '"$tmp"'/nm-checks 2>/dev/null || echo 0) + 1)); echo $n > '"$tmp"'/nm-checks
    if [ -e '"$tmp"'/nm-never ] || [ $n -lt $(cat '"$tmp"'/nm-running-at 2>/dev/null || echo 1) ]; then echo starting; else echo running; fi ;;
  "-t -f SIGNAL,SSID device wifi list --rescan yes") [ -e '"$tmp"'/scan-fails ] && exit 8; printf "%s\n" 40:HomeWiFi "70:Other\\:Net" ;;
  "-t -f TYPE,NAME connection show") cut -d: -f1,2 '"$tmp"'/list 2>/dev/null ;;
  "-t -f TYPE,UUID connection show") cut -d: -f1,3 '"$tmp"'/list 2>/dev/null ;;
  "-t -f UUID connection show") [ -e '"$tmp"'/list-fails ] && exit 8; cut -d: -f3 '"$tmp"'/list 2>/dev/null ;;
  "-t -f DEVICE,STATE,"*" device")
    n=$(($(cat '"$tmp"'/polls 2>/dev/null || echo 0) + 1)); echo $n > '"$tmp"'/polls
    case "$*" in *CON-UUID*) con=$(cat '"$tmp"'/join-uuid 2>/dev/null || echo '"$home_uuid"') ;;
      *) con=$(cat '"$tmp"'/join-name 2>/dev/null || echo HomeWiFi) ;; esac
    if [ -e '"$tmp"'/join-at ] && [ $n -ge $(cat '"$tmp"'/join-at) ]; then
      printf "%s\n" "eth0:unavailable:" "wlan0:$(cat '"$tmp"'/join-state 2>/dev/null || echo connected):$con" "lo:connected (externally):lo"
    else
      printf "%s\n" "eth0:unavailable:" "wlan0:disconnected:" "lo:connected (externally):lo"
    fi ;;
  "connection up uuid '"$ap_uuid"'") [ -e '"$tmp"'/up-fails ] && exit 4 ;;
  "connection load "*) [ -e '"$tmp"'/load-fails ] && { rm -f '"$tmp"'/load-fails; exit 3; }
    n=$(cat '"$tmp"'/load-says 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > '"$tmp"'/load-says; echo "Could not load file '"'"'$3'"'"'"; exit 0; fi
    n=$(cat '"$tmp"'/load-ignored 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > '"$tmp"'/load-ignored; exit 0; fi
    u=$(sed -n "s/^uuid=//p" "$3")
    [ -z "$u" ] || grep -q ":$u\$" '"$tmp"'/list 2>/dev/null || echo "802-11-wireless:link705-ap:$u" >> '"$tmp"'/list ;;
  "connection up "*) exit 10 ;;
esac
exit 0'
chmod 0755 "$tmp/bin/"* "$tmp/lib/wifi"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib" LINK705_BOOT="$boot" LINK705_NET_WAIT=4

reset() {
  fake mount "$mount_ok"; chmod 0755 "$tmp/bin/mount"
  chmod -R u+w "$boot" 2>/dev/null
  rm -rf "$tmp/run" "$root" "$boot" "$tmp/list" "$tmp/polls" "$tmp/join-at" "$tmp/join-state" "$tmp/join-name" "$tmp/join-uuid" "$tmp/up-fails" "$tmp/load-fails" "$tmp/load-ignored" "$tmp/load-says" "$tmp/list-fails" \
    "$tmp/nm-checks" "$tmp/nm-never" "$tmp/nm-running-at" "$tmp/scan-fails"
  mkdir -p "$conns" "$boot"
  chmod u-w "$boot"
  : > "$tmp/calls"; echo ro,noatime > "$tmp/opts"; echo ro,noatime > "$tmp/boot-opts"
  # The card's own network as shipped, written by the real helper.
  bash "$tmp/lib/wifi" ap-default </dev/null || fail "reset: ap-default failed"
  : > "$tmp/calls"
}
# ap_changed: the card's own network as ap-save leaves it (Shack, shack-password).
ap_changed() { printf '%s\n' shack-password | bash "$tmp/lib/wifi" ap-save Shack || fail "ap-save failed"; : > "$tmp/calls"; }
# old_template: an access point file without the fixed uuid line.
old_template() {
  printf '%s\n' '[connection]' 'id=link705-ap' 'type=wifi' 'interface-name=wlan0' 'autoconnect=false' '' '[wifi]' 'mode=ap' \
    'ssid=83;104;97;99;107;' 'band=bg' 'channel=6' '' '[wifi-security]' 'key-mgmt=wpa-psk' 'psk=old-template-pw' '' \
    '[ipv4]' 'method=shared' 'address1=10.42.0.1/24' '' '[ipv6]' 'method=ignore' > "$ap"
}
loopback_only() { printf '%s\n' 'loopback:lo:6d2b7a5c-0000-4000-8000-00000000006c' > "$tmp/list"; }
# client_mode: the Wi-Fi page's switch on Wi-Fi Client, as wifi mode client
# and wifi save leave it. Without it the card is an Access Point.
mode_file="$root/etc/link705/wifi-mode"
client_mode() { mkdir -p "$root/etc/link705" && echo client > "$mode_file"; }
no_saved() { printf '%s\n' "802-11-wireless:link705-ap:$ap_uuid" > "$tmp/list"; }
saved() { printf '%s\n' '802-3-ethernet:Wired connection 1:0c0c0c0c-1111-2222-3333-444444444444' "802-11-wireless:link705-ap:$ap_uuid" "802-11-wireless:netplan-wlan0-HomeWiFi:$home_uuid" > "$tmp/list"; client_mode; }
# saved_only: the same network on a card whose switch was never moved.
saved_only() { saved; rm -f "$mode_file"; }
calls() { tr '\n' '|' < "$tmp/calls"; }
run() { bash "$script" >"$tmp/out" 2>"$tmp/err"; }
net() { cat "$tmp/run/net" 2>/dev/null; }
polls() { grep -c -x 'nmcli -t -f DEVICE,STATE,CON-UUID device' "$tmp/calls"; }
# ap_up <what>: the access point's file was loaded, its uuid looked for in
# NetworkManager's list, then brought up by its uuid, and nothing was brought
# up by name.
ap_up() {
  calls | grep -q -F "nmcli connection load $ap|nmcli -t -f UUID connection show|nmcli connection up uuid $ap_uuid|" || fail "$1: no load, check, then up: $(calls)"
  [ "$(grep -c '^nmcli connection up' "$tmp/calls")" -eq 1 ] || fail "$1: more than one up: $(calls)"
}

# --- no saved network ---
reset
printf '%s\n' '802-3-ethernet:Wired connection 1:0c0c0c0c-1111-2222-3333-444444444444' "802-11-wireless:link705-ap:$ap_uuid" > "$tmp/list"
run || fail "no saved network: exit $?: $(cat "$tmp/err")"
ap_up "no saved network"
[ "$(polls)" -eq 0 ] || fail "no saved network: polled $(polls) times"
grep -q '^sleep' "$tmp/calls" && fail "no saved network: waited: $(calls)"
[ "$(net)" = ap ] || fail "no saved network: net is '$(net)'"
ok "no saved network: Link-705 at once, net says ap"

# --- Access Point: the saved networks are not waited for ---
reset; saved_only; echo 1 > "$tmp/join-at"
run || fail "access point, no mode file: exit $?: $(cat "$tmp/err")"
ap_up "access point, no mode file"
[ "$(polls)" -eq 0 ] || fail "access point, no mode file: polled $(polls) times"
grep -q '^sleep' "$tmp/calls" && fail "access point, no mode file: waited: $(calls)"
[ "$(net)" = ap ] || fail "access point, no mode file: net is '$(net)'"
[ ! -e "$mode_file" ] || fail "access point, no mode file: a mode file was written"
grep -q '^mount' "$tmp/calls" && fail "access point, no mode file: the card was opened: $(calls)"
ok "a saved network in reach, the switch never moved: Link-705 at once, nothing waited for, net says ap"

for word in ap '' Client 'client ' 'clients'; do
  reset; saved; echo 1 > "$tmp/join-at"; printf '%s\n' "$word" > "$mode_file"
  run || fail "access point, mode '$word': exit $?: $(cat "$tmp/err")"
  ap_up "access point, mode '$word'"
  [ "$(polls)" -eq 0 ] || fail "access point, mode '$word': polled $(polls) times"
  [ "$(net)" = ap ] || fail "access point, mode '$word': net is '$(net)'"
done
reset; saved; echo 1 > "$tmp/join-at"; printf 'client' > "$mode_file"
run || fail "mode without a line end: exit $?"
[ "$(net)" = client ] || fail "mode without a line end: net is '$(net)'"
ok "only the word client joins a saved network (also without a line end); ap, nothing or anything else is Link-705 at once"

# --- saved network joins ---
reset; saved; echo 2 > "$tmp/join-at"
run || fail "joins: exit $?: $(cat "$tmp/err")"
grep -q 'connection up' "$tmp/calls" && fail "joins: the access point was brought up: $(calls)"
[ "$(polls)" -eq 2 ] || fail "joins: polled $(polls) times"
grep -q -x 'sleep 2' "$tmp/calls" || fail "joins: polls not 2 seconds apart: $(calls)"
[ "$(net)" = client ] || fail "joins: net is '$(net)'"
ok "saved network joins on the second poll: no Link-705, net says client"

reset; saved; echo 1 > "$tmp/join-at"; echo 'connected (site only)' > "$tmp/join-state"
run || fail "joins, site only: exit $?"
grep -q 'connection up' "$tmp/calls" && fail "joins, site only: the access point was brought up"
[ "$(net)" = client ] || fail "joins, site only: net is '$(net)'"
reset; saved; echo 1 > "$tmp/join-at"; echo 'connecting (getting IP configuration)' > "$tmp/join-state"
run || fail "connecting: exit $?"
ap_up "connecting"
[ "$(net)" = ap ] || fail "connecting: net is '$(net)'"
ok "a network without the internet counts as joined; one still connecting does not"

# --- saved network never joins ---
reset; saved
run || fail "never joins: exit $?: $(cat "$tmp/err")"
ap_up "never joins"
# A wait of 4 seconds is polls at 0, 2 and 4.
[ "$(polls)" -eq 3 ] || fail "never joins: polled $(polls) times"
[ "$(grep -c -x 'sleep 2' "$tmp/calls")" -eq 2 ] || fail "never joins: sleeps: $(calls)"
calls | grep -q 'device|nmcli -t -f SIGNAL,SSID device wifi list --rescan yes|nmcli connection load' || fail "never joins: brought up before the wait was over: $(calls)"
[ "$(net)" = ap ] || fail "never joins: net is '$(net)'"
ok "saved network never joins: Link-705 after the wait, net says ap"

# --- names do not count, uuids do ---
reset
printf '%s\n' "802-11-wireless:link705-ap:$ap_uuid" '802-11-wireless:link705-ap:d1dec396-7b07-3712-ff08-e9e08ab706a3' > "$tmp/list"
client_mode
run || fail "client named link705-ap: exit $?: $(cat "$tmp/err")"
[ "$(polls)" -eq 3 ] || fail "client named link705-ap: not waited for: polled $(polls) times"
ap_up "client named link705-ap"
[ "$(net)" = ap ] || fail "client named link705-ap: net is '$(net)'"
reset
printf '%s\n' "802-11-wireless:link705-ap:$ap_uuid" '802-11-wireless:link705-ap:d1dec396-7b07-3712-ff08-e9e08ab706a3' > "$tmp/list"
echo 2 > "$tmp/join-at"; echo link705-ap > "$tmp/join-name"; echo d1dec396-7b07-3712-ff08-e9e08ab706a3 > "$tmp/join-uuid"
client_mode
run || fail "client named link705-ap joins: exit $?"
grep -q 'connection up' "$tmp/calls" && fail "client named link705-ap joins: the access point was brought up"
[ "$(net)" = client ] || fail "client named link705-ap joins: net is '$(net)'"
ok "a saved network named link705-ap is waited for like any other, and counts when it joins"

reset; saved; echo 1 > "$tmp/join-at"; echo Shack > "$tmp/join-name"; echo "$ap_uuid" > "$tmp/join-uuid"
run || fail "wlan0 on the access point: exit $?"
[ "$(polls)" -eq 3 ] || fail "wlan0 on the access point: polled $(polls) times"
ap_up "wlan0 on the access point"
[ "$(net)" = ap ] || fail "wlan0 on the access point: net is '$(net)'"
ok "wlan0 connected through the access point's uuid does not count as joined"

# --- the access point's file is missing ---
reset; rm -f "$ap"
printf '%s\n' "802-11-wireless:link705-ap:$ap_uuid" > "$tmp/list"
run || fail "no ap file: exit $?: $(cat "$tmp/err")"
grep -q -x 'psk=abcdefgh' "$ap" || fail "no ap file: not written: $(cat "$ap" 2>/dev/null)"
grep -q -x 'address1=10.42.0.1/24' "$ap" || fail "no ap file: not the shipped file"
ap_up "no ap file"
ok "the access point's file missing: the shipped one is written first"

# --- reset file ---
reset; saved
printf '%s\n' '[connection]' 'id=link705-ap' "uuid=$ap_uuid" '[wifi]' 'ssid=83;104;97;99;107;' '[wifi-security]' 'psk=forgotten-password' > "$ap"
chmod u+w "$boot"; : > "$boot/link705-reset"; chmod u-w "$boot"
run || fail "reset: exit $?: $(cat "$tmp/err")"
grep -q -x 'ssid=76;105;110;107;45;55;48;53;' "$ap" || fail "reset: ssid: $(grep ssid "$ap")"
grep -q -x 'psk=abcdefgh' "$ap" || fail "reset: psk: $(grep psk "$ap")"
[ ! -e "$boot/link705-reset" ] || fail "reset: the reset file is still there"
ap_up "reset"
[ "$(polls)" -eq 0 ] || fail "reset: polled $(polls) times"
grep -q '^sleep' "$tmp/calls" && fail "reset: waited"
grep -q 'connection delete' "$tmp/calls" && fail "reset: a network was deleted"
calls | grep -q -F "mount -o remount,rw $boot|sync |mount -o remount,ro $boot|" || fail "reset: boot partition not reopened and closed: $(calls)"
[ "$(cat "$tmp/boot-opts")" = ro ] || fail "reset: boot partition left writable"
[ "$(cat "$tmp/opts")" = ro ] || fail "reset: card left writable"
[ "$(net)" = ap ] || fail "reset: net is '$(net)'"
[ "$(cat "$mode_file")" = ap ] || fail "reset: the switch is still on '$(cat "$mode_file")'"
ok "reset file: Link-705 and abcdefgh again, the switch on Access Point, file gone, up at once, nothing deleted"

reset
echo rw,noatime > "$tmp/boot-opts"; chmod u+w "$boot"; : > "$boot/link705-reset"
run || fail "reset, boot writable: exit $?"
[ ! -e "$boot/link705-reset" ] || fail "reset, boot writable: file still there"
grep -q "remount.*$boot" "$tmp/calls" && fail "reset, boot writable: remounted: $(calls)"
ok "reset file on a writable boot partition: just removed"

reset
chmod u+w "$boot"; : > "$boot/link705-reset"; chmod u-w "$boot"
fake mount 'case "$*" in
  *"remount,rw /") echo rw > '"$tmp"'/opts ;;
  *"remount,ro /") echo ro > '"$tmp"'/opts ;;
  *) echo "mount: boot: permission denied" >&2; exit 32 ;;
esac'; chmod 0755 "$tmp/bin/mount"
run || fail "reset, cannot remove: exit $?: $(cat "$tmp/err")"
grep -q 'could not remove .*link705-reset' "$tmp/err" || fail "reset, cannot remove: no message: $(cat "$tmp/err")"
grep -q 'permission denied' "$tmp/err" || fail "reset, cannot remove: mount's own message not shown: $(cat "$tmp/err")"
grep -q -x 'psk=abcdefgh' "$ap" || fail "reset, cannot remove: the shipped network was not written"
grep -q -x "nmcli connection up uuid $ap_uuid" "$tmp/calls" || fail "reset, cannot remove: no Link-705: $(calls)"
[ "$(net)" = ap ] || fail "reset, cannot remove: net is '$(net)'"
ok "reset file that cannot be removed: said on stderr, Link-705 as shipped still comes up"

reset; client_mode
chmod u+w "$boot"; : > "$boot/link705-reset"; chmod u-w "$boot"
fake mount 'exit 32'; chmod 0755 "$tmp/bin/mount"
run || fail "reset, card stays shut: exit $?: $(cat "$tmp/err")"
grep -q 'link705-reset is kept' "$tmp/err" || fail "reset, card stays shut: no message: $(cat "$tmp/err")"
[ "$(cat "$mode_file")" = client ] || fail "reset, card stays shut: the switch was changed"
[ -e "$boot/link705-reset" ] || fail "reset, card stays shut: the reset file was removed"
grep -q -x "nmcli connection up uuid $ap_uuid" "$tmp/calls" || fail "reset, card stays shut: no Link-705: $(calls)"
[ "$(net)" = ap ] || fail "reset, card stays shut: net is '$(net)'"
ok "shipped network cannot be written: reset file kept for the next boot, said so, Link-705 still comes up"
reset
echo fail > "$tmp/boot-opts"; chmod u+w "$boot"; : > "$boot/link705-reset"
fake mount 'case "$*" in
  *"remount,rw /") echo rw > '"$tmp"'/opts ;;
  *"remount,ro /") echo ro > '"$tmp"'/opts ;;
  *) echo "mount: boot: permission denied" >&2; exit 32 ;;
esac'; chmod 0755 "$tmp/bin/mount"
run || fail "reset, findmnt and remount fail: exit $?: $(cat "$tmp/err")"
[ ! -e "$boot/link705-reset" ] || fail "reset, findmnt and remount fail: rm was not tried on the writable partition"
grep -q 'could not remove' "$tmp/err" && fail "reset, findmnt and remount fail: says it could not remove: $(cat "$tmp/err")"
grep -q 'permission denied' "$tmp/err" && fail "reset, findmnt and remount fail: mount's message shown although the file went: $(cat "$tmp/err")"
ap_up "reset, findmnt and remount fail"
ok "reset file: findmnt cannot answer and the remount fails, the file is still removed when it can be"

# --- an access point file net-choose cannot use ---
reset; no_saved; old_template
run || fail "no uuid line: exit $?: $(cat "$tmp/err")"
grep -q -x "uuid=$ap_uuid" "$ap" || fail "no uuid line: not rewritten: $(cat "$ap")"
grep -q -x 'psk=abcdefgh' "$ap" || fail "no uuid line: not the shipped password"
grep -q -x 'ssid=76;105;110;107;45;55;48;53;' "$ap" || fail "no uuid line: not the shipped name"
grep -q 'shipped' "$tmp/err" || fail "no uuid line: nothing said: $(cat "$tmp/err")"
ap_up "no uuid line"
[ "$(net)" = ap ] || fail "no uuid line: net is '$(net)'"
ok "an access point file without the fixed uuid: the shipped one written, said so, brought up by uuid"

reset; no_saved; ap_changed; : > "$tmp/load-fails"
run || fail "load fails: exit $?: $(cat "$tmp/err")"
[ "$(grep -c -x "nmcli connection load $ap" "$tmp/calls")" -eq 2 ] || fail "load fails: not loaded again: $(calls)"
grep -q -x 'psk=abcdefgh' "$ap" || fail "load fails: not rewritten"
grep -q 'shipped' "$tmp/err" || fail "load fails: nothing said: $(cat "$tmp/err")"
ap_up "load fails"
[ "$(net)" = ap ] || fail "load fails: net is '$(net)'"
[ -f "$ap~" ] || fail "load fails: the refused file was not kept"
grep -q -x 'psk=shack-password' "$ap~" || fail "load fails: the kept file is not the refused one: $(cat "$ap~")"
[ "$(stat -c %a "$ap~" 2>/dev/null || stat -f %Lp "$ap~")" = 600 ] || fail "load fails: the kept file is not mode 600"
[ "$(cat "$tmp/opts")" = ro ] || fail "load fails: card left writable"
ok "NetworkManager refuses the access point's file: it is kept as ~, the shipped one written, loaded again, brought up"

# NetworkManager 1.52 loads a file it refuses with exit 0: only its list
# tells. None of these lists the access point before the load; each lists
# the loopback connection, as NetworkManager always does.
reset; loopback_only; ap_changed; echo 1 > "$tmp/load-ignored"
run || fail "load ignored: exit $?: $(cat "$tmp/err")"
[ "$(grep -c -x "nmcli connection load $ap" "$tmp/calls")" -eq 2 ] || fail "load ignored: not loaded again: $(calls)"
[ "$(grep -c -x 'nmcli -t -f UUID connection show' "$tmp/calls")" -eq 2 ] || fail "load ignored: the list not checked after each load: $(calls)"
grep -q -x 'psk=abcdefgh' "$ap" || fail "load ignored: not rewritten"
grep -q -x 'psk=shack-password' "$ap~" || fail "load ignored: the refused file was not kept as ~: $(cat "$ap~" 2>/dev/null)"
grep -q 'shipped' "$tmp/err" || fail "load ignored: nothing said: $(cat "$tmp/err")"
ap_up "load ignored"
[ "$(net)" = ap ] || fail "load ignored: net is '$(net)'"
[ "$(cat "$tmp/opts")" = ro ] || fail "load ignored: card left writable"
ok "a file loaded with exit 0 but not listed counts as refused: kept as ~, the shipped one written, loaded again, brought up"

reset; loopback_only; ap_changed; echo 2 > "$tmp/load-ignored"; : > "$tmp/up-fails"
run; rc=$?
[ "$rc" -eq 1 ] || fail "load ignored twice: exit $rc"
[ "$(grep -c -x "nmcli connection load $ap" "$tmp/calls")" -eq 2 ] || fail "load ignored twice: loads: $(calls)"
grep -q 'did not accept the shipped file either' "$tmp/err" || fail "load ignored twice: nothing said: $(cat "$tmp/err")"
grep -q -x "nmcli connection up uuid $ap_uuid" "$tmp/calls" || fail "load ignored twice: the up was not tried: $(calls)"
ok "the shipped file not listed either: said so, the up is still tried, exit 1 when it fails"

reset; loopback_only; ap_changed; cp "$ap" "$tmp/ap-before"
run || fail "good file, listed after its load: exit $?: $(cat "$tmp/err")"
cmp -s "$ap" "$tmp/ap-before" || fail "good file, listed after its load: changed: $(cat "$ap")"
[ "$(grep -c -x "nmcli connection load $ap" "$tmp/calls")" -eq 1 ] || fail "good file, listed after its load: loads: $(calls)"
[ ! -e "$ap~" ] || fail "good file, listed after its load: a ~ file was made"
grep -q '^mount' "$tmp/calls" && fail "good file, listed after its load: the card was opened: $(calls)"
ap_up "good file, listed after its load"
ok "a file listed after its load is accepted: not touched, loaded once"

reset; no_saved; ap_changed; echo 1 > "$tmp/load-says"
run || fail "known file, now broken: exit $?: $(cat "$tmp/err")"
grep -q "Could not load file" "$tmp/err" || fail "known file, now broken: the load's message is not shown: $(cat "$tmp/err")"
grep -q -x 'psk=shack-password' "$ap~" || fail "known file, now broken: not kept as ~: $(cat "$ap~" 2>/dev/null)"
grep -q -x 'psk=abcdefgh' "$ap" || fail "known file, now broken: the shipped one not written"
[ "$(grep -c -x "nmcli connection load $ap" "$tmp/calls")" -eq 2 ] || fail "known file, now broken: not loaded again: $(calls)"
ap_up "known file, now broken"
[ "$(cat "$tmp/opts")" = ro ] || fail "known file, now broken: card left writable"
ok "a load that says Could not load with exit 0, while the old uuid stays listed, counts as refused: kept as ~, the shipped one written"

reset; no_saved; ap_changed; cp "$ap" "$tmp/ap-before"; : > "$tmp/list-fails"
run || fail "listing fails: exit $?: $(cat "$tmp/err")"
cmp -s "$ap" "$tmp/ap-before" || fail "listing fails: the file was changed: $(cat "$ap")"
[ ! -e "$ap~" ] || fail "listing fails: a ~ file was made"
grep -q 'cannot tell' "$tmp/err" || fail "listing fails: nothing said: $(cat "$tmp/err")"
grep -q '^mount' "$tmp/calls" && fail "listing fails: the card was opened: $(calls)"
[ "$(grep -c -x "nmcli connection load $ap" "$tmp/calls")" -eq 1 ] || fail "listing fails: loaded again: $(calls)"
grep -q -x "nmcli connection up uuid $ap_uuid" "$tmp/calls" || fail "listing fails: the up was not attempted: $(calls)"
[ "$(net)" = ap ] || fail "listing fails: net is '$(net)'"
ok "a listing that fails after a good load: nothing replaced, no ~, said so, the access point brought up"

reset; no_saved; ap_changed; cp "$ap" "$tmp/ap-before"
run || fail "good file: exit $?: $(cat "$tmp/err")"
cmp -s "$ap" "$tmp/ap-before" || fail "good file: changed: $(cat "$ap")"
grep -q '^mount' "$tmp/calls" && fail "good file: the card was opened: $(calls)"
ap_up "good file"
ok "a good access point file is brought up as it is, not rewritten"

reset; no_saved; ap_changed; cp "$ap" "$tmp/ap-before"; : > "$tmp/up-fails"
run; rc=$?
[ "$rc" -eq 1 ] || fail "good file, up fails: exit $rc"
cmp -s "$ap" "$tmp/ap-before" || fail "good file, up fails: the changed network was replaced: $(cat "$ap")"
grep -q -x 'psk=shack-password' "$ap" || fail "good file, up fails: password lost"
ok "a good file whose up fails: exit 1, the changed name and password kept"

# --- the access point does not come up ---
reset; : > "$tmp/up-fails"
run; rc=$?
[ "$rc" -eq 1 ] || fail "up fails: exit $rc"
[ -s "$tmp/err" ] || fail "up fails: no message"
ok "the access point does not come up: exit 1"

# --- NetworkManager not answering yet ---
reset; no_saved; ap_changed; cp "$ap" "$tmp/ap-before"; echo 3 > "$tmp/nm-running-at"
run || fail "NetworkManager late: exit $?: $(cat "$tmp/err")"
[ "$(grep -c -x 'nmcli -t -f RUNNING general' "$tmp/calls")" -eq 3 ] || fail "NetworkManager late: checks: $(calls)"
[ "$(grep -c -x 'sleep 1' "$tmp/calls")" -eq 2 ] || fail "NetworkManager late: not once a second: $(calls)"
calls | grep -q '^nmcli -t -f RUNNING general|' || fail "NetworkManager late: something came before the check: $(calls)"
cmp -s "$ap" "$tmp/ap-before" || fail "NetworkManager late: the file was changed"
ap_up "NetworkManager late"
ok "NetworkManager not running yet: asked once a second until it is, then on as usual"

reset; no_saved; ap_changed; cp "$ap" "$tmp/ap-before"; : > "$tmp/nm-never"
chmod u+w "$boot"; : > "$boot/link705-reset"; chmod u-w "$boot"
run; rc=$?
[ "$rc" -eq 1 ] || fail "NetworkManager never: exit $rc"
[ "$(grep -c -x 'sleep 1' "$tmp/calls")" -eq 30 ] || fail "NetworkManager never: waited $(grep -c -x 'sleep 1' "$tmp/calls") seconds"
grep -q 'NetworkManager' "$tmp/err" || fail "NetworkManager never: nothing said: $(cat "$tmp/err")"
grep -q -E '^(mount|nmcli connection)' "$tmp/calls" && fail "NetworkManager never: did something: $(calls)"
cmp -s "$ap" "$tmp/ap-before" || fail "NetworkManager never: the file was replaced"
[ -e "$boot/link705-reset" ] || fail "NetworkManager never: the reset file was acted on"
ok "NetworkManager never answers in 30 seconds: exit 1, nothing replaced, the reset file kept"

# --- the scan saved for the pages ---
reset; no_saved
run || fail "scan: exit $?: $(cat "$tmp/err")"
calls | grep -q -F "nmcli -t -f SIGNAL,SSID device wifi list --rescan yes|" || fail "scan: no wifi scan: $(calls)"
calls | grep -q -F "list --rescan yes|nmcli connection load $ap|nmcli -t -f UUID connection show|nmcli connection up uuid $ap_uuid|" || fail "scan: not just before the access point: $(calls)"
# wifi scan's list: names as they are, strongest first.
[ "$(cat "$tmp/run/nearby" 2>/dev/null)" = 'Other:Net
HomeWiFi' ] || fail "scan: nearby is: $(cat "$tmp/run/nearby" 2>/dev/null)"
reset; no_saved; : > "$tmp/scan-fails"
run || fail "scan fails: exit $?: $(cat "$tmp/err")"
ap_up "scan fails"
[ ! -e "$tmp/run/nearby" ] || fail "scan fails: a nearby file was written"
grep -q 'could not look for networks' "$tmp/err" && fail "scan fails: the helper's message is shown: $(cat "$tmp/err")"
reset; saved; echo 1 > "$tmp/join-at"
run || fail "scan, joined: exit $?"
grep -q 'rescan' "$tmp/calls" && fail "scan, joined: scanned though the card joined a network"
ok "one scan is saved in nearby just before the access point comes up; a failed scan is ignored"

# --- a wait that is not a number ---
reset; saved
LINK705_NET_WAIT=soon run || fail "bad wait: exit $?"
[ "$(polls)" -eq 31 ] || fail "bad wait: polled $(polls) times, not the 60 seconds' 31"
grep -q 'LINK705_NET_WAIT' "$tmp/err" || fail "bad wait: no message"
ok "a wait that is not a number: 60 seconds, and said so"

# --- the unit ---
for line in 'Type=oneshot' 'RemainAfterExit=yes' 'After=NetworkManager.service' 'Wants=NetworkManager.service' \
  'Restart=on-failure' 'RestartSec=10' 'WantedBy=multi-user.target' 'ExecStart=/usr/local/lib/link705/net-choose'; do
  grep -q -x -F "$line" "$unit" || fail "unit: no line $line"
done
ok "link705-net.service: oneshot after NetworkManager, restarted on failure"
