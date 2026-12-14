#!/usr/bin/env bash
# Tests for deploy/helpers/tailscale-bind.sh: whether Tailscale is in force and
# on which address. A fake ip prints what each case sets; no real ip is used.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin"
# The fake ip prints $tmp/ip-out as it is and exits with the number in $tmp/ip-rc.
printf '#!/bin/sh\necho "$*" > "%s/ip-args"\ncat "%s/ip-out"\nexit "$(cat "%s/ip-rc")"\n' "$tmp" "$tmp" "$tmp" > "$tmp/bin/ip"
chmod 0755 "$tmp/bin/ip"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run"

etc="$tmp/root/etc/link705"
# line <address>: one line as "ip -4 -o addr show dev tailscale0" prints it.
line() { printf '5: tailscale0    inet %s scope global tailscale0\\       valid_lft forever preferred_lft forever\n' "$1"; }
# reset: every condition holds, address 100.101.102.103, qFT8 3.45 in use.
reset() {
  rm -rf "$tmp/root" "$tmp/run"
  mkdir -p "$etc" "$tmp/run" "$tmp/root/opt/qft8/qFT8-v3.45-linux-arm64"
  echo on > "$etc/tailscale"; : > "$etc/tailscale.state"
  echo client > "$tmp/run/net"; : > "$tmp/run/tailscale-connected"
  ln -s qFT8-v3.45-linux-arm64 "$tmp/root/opt/qft8/current"
  line 100.101.102.103/32 > "$tmp/ip-out"; echo 0 > "$tmp/ip-rc"
}
run() { bash "$repo/deploy/helpers/tailscale-bind.sh" "$@" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
# yes <name> [args]: prints 100.101.102.103 (or $want) and exits 0.
yes() { local name=$1; shift; run "$@"; [ "$rc" = 0 ] && [ "$(cat "$tmp/out")" = "${want:-100.101.102.103}" ] || fail "$name: rc=$rc out=$(cat "$tmp/out")"; ok "$name"; }
# no <name> [args]: prints nothing, exit 1.
no() { local name=$1; shift; run "$@"; [ "$rc" = 1 ] && [ ! -s "$tmp/out" ] || fail "$name: rc=$rc out=$(cat "$tmp/out")"; [ ! -s "$tmp/err" ] || fail "$name: stderr not empty: $(cat "$tmp/err")"; ok "$name"; }

reset; yes "all conditions hold: the address is printed"
[ "$(cat "$tmp/ip-args")" = "-4 -o addr show dev tailscale0" ] || fail "ip was asked: $(cat "$tmp/ip-args")"
ok "ip is asked for the IPv4 addresses of tailscale0"
reset; yes "bridge with qFT8 3.45" bridge

reset; rm "$etc/tailscale"; no "switch file missing"
reset; rm "$etc/tailscale"; mkdir "$etc/tailscale"; no "switch file is a directory"
reset; chmod 000 "$etc/tailscale"; [ "$(id -u)" = 0 ] || no "switch file unreadable"
reset; echo off > "$etc/tailscale"; no "switch off"
reset; echo "" > "$etc/tailscale"; no "switch empty"
reset; printf 'on \nx\n' > "$etc/tailscale"; no "switch first line 'on ' is not on"
reset; printf 'on\nx\n' > "$etc/tailscale"; yes "switch: first line on counts, a second line does not matter"
reset; printf 'off\non\n' > "$etc/tailscale"; no "switch: first line off, a later on does not count"
reset; rm "$etc/tailscale.state"; no "tailscale.state missing"
reset; echo ap > "$tmp/run/net"; no "net says ap"
reset; rm "$tmp/run/net"; no "net file missing"
reset; rm "$tmp/run/net"; mkdir "$tmp/run/net"; no "net file is a directory"
reset; printf 'client\nap\n' > "$tmp/run/net"; yes "net: first line client counts"
reset; rm "$tmp/run/tailscale-connected"; no "no tailscale-connected"

reset; echo 1 > "$tmp/ip-rc"; no "ip fails"
# doubt <name>: prints nothing, exit 3, says nothing.
doubt() { local name=$1; shift; run "$@"; [ "$rc" = 3 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "$name: rc=$rc out=$(cat "$tmp/out") err=$(cat "$tmp/err")"; ok "$name"; }
for r in 126 127 137 255; do reset; echo "$r" > "$tmp/ip-rc"; doubt "ip exits $r (not run, or ended by a signal): a doubt, exit 3"; done
reset; echo 2 > "$tmp/ip-rc"; no "ip exits 2: not in force"
reset; echo 1 > "$tmp/ip-rc"; line 100.101.102.103/32 > "$tmp/ip-out"; no "ip fails even though it printed an address"
reset; : > "$tmp/ip-out"; no "ip prints nothing"
reset; line 192.168.1.5/24 > "$tmp/ip-out"; no "192.168.1.5"
reset; line 100.63.255.1/32 > "$tmp/ip-out"; no "100.63.255.1 (below the range)"
reset; line 100.128.0.1/32 > "$tmp/ip-out"; no "100.128.0.1 (above the range)"
reset; line 101.100.0.1/32 > "$tmp/ip-out"; no "101.100.0.1 (first octet is not 100)"
reset; line 100.100.0.256/32 > "$tmp/ip-out"; no "100.100.0.256 (not an address)"
reset; line 100.100.0.1 > "$tmp/ip-out"; no "no prefix length"
reset; { line 100.101.102.103/32; line 100.101.102.104/32; } > "$tmp/ip-out"; no "two addresses"
reset; { line 100.101.102.103/32; line 192.168.1.5/24; } > "$tmp/ip-out"; no "a Tailscale address and another"
reset; line '100.64.0.1/32 garbage;rm' > "$tmp/ip-out"; no "100.64.0.1/32 garbage;rm"
reset; echo "100.101.102.103" > "$tmp/ip-out"; no "the bare address is not ip's line"
reset; echo 'inet6 fd7a:115c:a1e0::1/128 scope global' > "$tmp/ip-out"; no "IPv6 only"
reset; line 100.64.0.1/32 > "$tmp/ip-out"; want=100.64.0.1 yes "100.64.0.1 is in the range"
reset; line 100.127.255.254/32 > "$tmp/ip-out"; want=100.127.255.254 yes "100.127.255.254 is in the range"

# With "bridge" the qFT8 in use must be 3.45 or later.
setq() { rm -rf "$tmp/root/opt/qft8"; mkdir -p "$tmp/root/opt/qft8/$1"; ln -s "$1" "$tmp/root/opt/qft8/current"; }
reset; setq qFT8-v3.44-linux-arm64; no "bridge: qFT8 3.44" bridge
reset; setq qFT8-v3.44-linux-arm64; yes "without bridge, qFT8 3.44 does not matter"
reset; setq qFT8-v3.100-linux-arm64; yes "bridge: qFT8 3.100" bridge
reset; setq qFT8-v4.0-linux-arm64; yes "bridge: qFT8 4.0" bridge
reset; setq qFT8-v3.46-linux-arm64; yes "bridge: qFT8 3.46" bridge
reset; rm "$tmp/root/opt/qft8/current"; no "bridge: link missing" bridge
reset; rm "$tmp/root/opt/qft8/current"; mkdir "$tmp/root/opt/qft8/current"; no "bridge: current is a plain directory" bridge
reset; setq qFT8-vX-linux-arm64; no "bridge: qFT8-vX-linux-arm64" bridge
reset; ln -sfn /somewhere/else/qFT8-v3.45-linux-arm64 "$tmp/root/opt/qft8/current"; yes "bridge: the version comes from a component of an absolute link" bridge
reset; rm "$etc/tailscale"; setq qFT8-v3.45-linux-arm64; no "bridge: qFT8 fine but Tailscale not in force" bridge

reset; run bogus; [ "$rc" = 2 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "other argument: rc=$rc"; ok "any other argument: nothing, exit 2"
reset; run bridge extra; [ "$rc" = 2 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "two arguments: rc=$rc"; ok "two arguments: nothing, exit 2"
reset; run ""; [ "$rc" = 2 ] && [ ! -s "$tmp/out" ] && [ ! -s "$tmp/err" ] || fail "empty argument: rc=$rc"; ok "an empty argument: nothing, exit 2"
reset; run bridge; [ ! -s "$tmp/err" ] || fail "stderr not empty: $(cat "$tmp/err")"; ok "no message when the answer is yes"
