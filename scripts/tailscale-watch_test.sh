#!/usr/bin/env bash
# Tests for deploy/helpers/tailscale-watch.sh: the connected flag, the save at
# the join, the bridge's restart when its address changes (never a bridge
# that is off, at most once in 30 seconds), and SSH's lock following a
# changed Tailscale address, and SSH's table (Task 15) kept loaded on a joined
# card that has sshd. systemctl, ip, Tailscale's own tailscale and the
# card's tailscale helper are fakes; tailscale-bind is the real one, except
# where a case puts a fake in its place.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
watch="$repo/deploy/helpers/tailscale-watch.sh"
tmp="$(mktemp -d)"
# The hanging fakes note their process in $tmp/pids; whatever is left of
# them is killed on the way out (no pkill: the Linux run has no procps).
trap 'for p in $(cat "$tmp/pids" 2>/dev/null); do kill -KILL "$p" 2>/dev/null; done; rm -rf "$tmp"' EXIT
# left: a hanging fake noted since the last call is still there.
left() { local p r=1; for p in $(cat "$tmp/pids" 2>/dev/null); do kill -0 "$p" 2>/dev/null && r=0; done; : > "$tmp/pids"; return $r; }
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin" "$tmp/lib"
# systemctl: every call to $tmp/calls and $tmp/all-calls (never cleared);
# is-active answers from $tmp/active.<unit> (inactive without it).
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
echo "systemctl \$*" >> "$tmp/all-calls"
if [ "\$1" = is-active ]; then
  if [ -e "$tmp/hang.\$2" ]; then echo \$\$ >> "$tmp/pids"; trap '' TERM; while :; do sleep 1; done; fi
  [ -e "$tmp/unrunnable.\$2" ] && exit 127
  a=\$(cat "$tmp/active.\$2" 2>/dev/null || echo inactive)
  echo "\$a"
  [ "\$a" = active ]
  exit \$?
fi
exit 0
EOT
# ip prints $tmp/ip-out and exits with the number in $tmp/ip-rc.
printf '#!/bin/sh\ncat "%s/ip-out"\nexit "$(cat "%s/ip-rc")"\n' "$tmp" "$tmp" > "$tmp/bin/ip"
# nft: notes its arguments; list table inet link705_tailscale prints the
# card's table with the rule for the address in $tmp/nft-addr (no table
# without that file); -n list table inet link705_ssh prints SSH's table with
# a rule for port 22 while $tmp/nft-ssh exists. It hangs while $tmp/nft-hang
# exists, and for SSH's table alone while $tmp/nft-ssh-hang does.
# The pages' table (Task 18): -f keeps a copy of the file it was given in
# $tmp/nft-web (the table is then there), and fails while $tmp/nft-web-fails
# exists and hangs while $tmp/nft-web-hang does; delete table inet
# link705_web removes it, says "No such file or directory" when it is not
# there, and fails otherwise while $tmp/nft-web-delete-fails exists.
cat > "$tmp/bin/nft" <<EOT
#!/bin/sh
echo "nft \$*" >> "$tmp/calls"
if [ -e "$tmp/nft-hang" ]; then echo \$\$ >> "$tmp/pids"; trap '' TERM; while :; do sleep 1; done; fi
case "\$*" in
  "list table inet link705_tailscale")
    [ -e "$tmp/nft-addr" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    printf 'table inet link705_tailscale {\n\tchain input {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname != { "lo", "tailscale0" } ip daddr %s drop\n\t}\n}\n' "\$(cat "$tmp/nft-addr")" ;;
  "-n list table inet link705_ssh")
    if [ -e "$tmp/nft-ssh-hang" ]; then echo \$\$ >> "$tmp/pids"; trap '' TERM; while :; do sleep 1; done; fi
    [ -e "$tmp/nft-ssh" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    printf 'table inet link705_ssh {\n\tchain input {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname != { "lo", "tailscale0" } tcp dport 22 drop\n\t}\n}\n' ;;
  "-f "*)
    if [ -e "$tmp/nft-web-hang" ]; then echo \$\$ >> "$tmp/pids"; trap '' TERM; while :; do sleep 1; done; fi
    [ -e "$tmp/nft-web-fails" ] && { echo "Error: Could not process rule: Operation not permitted" >&2; exit 1; }
    cp "\$2" "$tmp/nft-web" ;;
  "delete table inet link705_web")
    [ -e "$tmp/nft-web-delete-fails" ] && { echo "Error: Could not process rule: Device or resource busy" >&2; exit 1; }
    [ -e "$tmp/nft-web" ] || { echo "Error: Could not process rule: No such file or directory" >&2; exit 1; }
    rm -f "$tmp/nft-web" ;;
  *) echo "Error: syntax error" >&2; exit 1 ;;
esac
EOT
chmod 0755 "$tmp/bin/nft"
# The card's tailscale helper: notes the verb, exits 0. Its lock-ssh loads
# the filter for tailscale0's address (into $tmp/nft-addr) and SSH's table
# ($tmp/nft-ssh), as the real one does, unless $tmp/lock-ssh-fails exists:
# then it exits 1, nothing loaded.
make_helper() {
  cat > "$tmp/lib/tailscale" <<EOT
#!/bin/sh
echo "helper \$*" >> "$tmp/calls"
if [ "\$1" = lock-ssh ]; then
  [ -e "$tmp/lock-ssh-fails" ] && exit 1
  : > "$tmp/nft-ssh"
  a=\$(sed -n 's/.* inet \([0-9.]*\)\/.*/\1/p' "$tmp/ip-out" | head -n 1)
  [ -z "\$a" ] || echo "\$a" > "$tmp/nft-addr"
fi
exit 0
EOT
  chmod 0755 "$tmp/lib/tailscale"
}
make_helper
chmod 0755 "$tmp/bin/systemctl" "$tmp/bin/ip"
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$tmp/root" LINK705_RUN="$tmp/run" LINK705_LIB="$tmp/lib"
export LINK705_MONOTONIC=1000

etc="$tmp/root/etc/link705"
connected="$tmp/run/tailscale-connected"
stamp="$tmp/run/tailscale-watch.bridge"
bind="$tmp/root/run/qft8-bridge/bind"
lock="$tmp/root/etc/ssh/sshd_config.d/10-link705-listen.conf"
cli="$tmp/root/opt/tailscale/current/tailscale"
# line <address>: one line as "ip -4 -o addr show dev tailscale0" prints it.
line() { printf '5: tailscale0    inet %s/32 scope global tailscale0\\       valid_lft forever preferred_lft forever\n' "$1"; }
# status <json>: what Tailscale's tailscale prints for status --json.
status() { printf '%s\n' "$1" > "$tmp/status"; }
# lock_to <address>: SSH's lock file as tailscale lock-ssh writes it.
# dropin_text <section>: SSH's drop-ins word for word as tailscale lock-ssh
# writes them since Task 22; old_dropin_text <section>: an earlier build's.
svcd="$tmp/root/etc/systemd/system/ssh.service.d/10-link705-tailscale.conf"
sockd="$tmp/root/etc/systemd/system/ssh.socket.d/10-link705-tailscale.conf"
dropin_text() {
  printf "# Link-705: on a card that has joined Tailscale, SSH starts only while Tailscale\n# is switched on, and only once the card's packet filter drops SSH from elsewhere.\n[%s]\n" "$1"
  [ "$1" != Service ] || printf 'ExecCondition=/usr/local/lib/link705/tailscale ssh-may-run\n'
  printf 'ExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n'
}
old_dropin_text() { printf "# Link-705: on a card that has joined Tailscale, SSH starts only once the\n# card's packet filter drops SSH that does not come through Tailscale.\n[%s]\nExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n" "$1"; }
# with_sshd: the card has the sshd program, SSH's table is loaded, and the
# two drop-ins are today's.
with_sshd() {
  mkdir -p "$tmp/root/usr/sbin" "${svcd%/*}" "${sockd%/*}"
  printf '#!/bin/sh\nexit 0\n' > "$tmp/root/usr/sbin/sshd"; chmod 0755 "$tmp/root/usr/sbin/sshd"; : > "$tmp/nft-ssh"
  dropin_text Service > "$svcd"; dropin_text Socket > "$sockd"
}
lock_to() { mkdir -p "${lock%/*}"; printf '# Link-705: SSH on the Tailscale address only\nListenAddress %s\nMatch Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n    DenyUsers *\n' "$1" > "$lock"; }

# reset: a card that has joined, Tailscale running and connected on
# 100.101.102.103, qFT8 3.45 in use, the bridge active and bound to that
# address, SSH locked to it, the card's filter loaded for it. A pass then
# has nothing to do.
reset() {
  rm -rf "$tmp/root" "$tmp/run" "$tmp"/active.* "$tmp/calls" "$tmp/status-hang" "$tmp"/hang.* "$tmp"/unrunnable.* "$tmp"/nft-* "$tmp/lock-ssh-fails"
  : > "$tmp/journal"
  mkdir -p "$etc" "$tmp/run" "${bind%/*}" "${cli%/*}" "$tmp/root/opt/qft8/qFT8-v3.45-linux-arm64"
  ln -s qFT8-v3.45-linux-arm64 "$tmp/root/opt/qft8/current"
  echo on > "$etc/tailscale"; : > "$etc/tailscale.state"
  echo client > "$tmp/run/net"; : > "$connected"
  line 100.101.102.103 > "$tmp/ip-out"; echo 0 > "$tmp/ip-rc"
  status '{"Version":"1.106.5","BackendState":"Running","Self":{"HostName":"link705"}}'
  # Tailscale's tailscale: prints $tmp/status; with $tmp/status-hang it
  # ignores TERM and never ends.
  cat > "$cli" <<EOT
#!/bin/sh
echo "tailscale \$*" >> "$tmp/calls"
if [ -e "$tmp/status-hang" ]; then echo \$\$ >> "$tmp/pids"; trap '' TERM; while :; do sleep 1; done; fi
cat "$tmp/status"
EOT
  chmod 0755 "$cli"
  cp "$repo/deploy/helpers/tailscale-bind.sh" "$tmp/lib/tailscale-bind"; chmod 0755 "$tmp/lib/tailscale-bind"
  echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.qft8-bridge"
  echo 100.101.102.103 > "$bind"
  lock_to 100.101.102.103
  echo 100.101.102.103 > "$tmp/nft-addr"
  : > "$tmp/calls"
}
now() { python3 -c 'import time; print(int(time.time() * 1000))'; }
# The three journal lines of the pages' step (Task 18), on the standard output.
J1="tailscale-watch: the pages answer through Tailscale only"
J2="tailscale-watch: the pages answer on the Wi-Fi again"
J3="tailscale-watch: the pages' rule could not be loaded; they answer on the Wi-Fi"
# once: one pass; it exits 0, says nothing but those journal lines (kept in
# $tmp/journal, which reset empties), and ends within $limit seconds (3).
once() {
  local t0 t1
  t0=$(now)
  bash "$watch" once > "$tmp/out" 2> "$tmp/err"; rc=$?
  t1=$(now)
  elapsed=$((t1 - t0))
  [ "$rc" = 0 ] || fail "$name: exit $rc: $(cat "$tmp/err")"
  [ ! -s "$tmp/err" ] || fail "$name: output: $(cat "$tmp/out" "$tmp/err")"
  grep -v -x -F -e "$J1" -e "$J2" -e "$J3" "$tmp/out" | grep -q . && fail "$name: output: $(cat "$tmp/out")"
  cat "$tmp/out" >> "$tmp/journal"
  [ "$elapsed" -le $((${limit:-3} * 1000)) ] || fail "$name: the pass took $elapsed ms"
}
count() { grep -c -x -F -- "$1" "$tmp/calls"; }
restarts() { grep -c 'try-restart' "$tmp/calls"; }
saves() { count "helper save"; }
locks() { count "helper lock-ssh"; }

name="nothing changed"; reset; once
[ "$(restarts)" = 0 ] && [ "$(saves)" = 0 ] && [ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"
[ -e "$connected" ] || fail "$name: the flag went"
ok "$name: no restart, no save, no lock-ssh, the flag stays"

# ---- 1. the connected flag ----
name="Running, flag missing"; reset; rm "$connected"
status '{"Version":"1.106.5","BackendState":"Running","Self":{"HostName":"link705","Online":true}}'; once
[ -e "$connected" ] || fail "$name: no flag"
[ "$(count "tailscale status --json")" = 1 ] || fail "$name: status asked: $(cat "$tmp/calls")"
ok "$name: flag made"

name="tailscaled inactive"; reset; echo inactive > "$tmp/active.link705-tailscaled"; status ''; once
[ ! -e "$connected" ] || fail "$name: flag still there"
ok "$name: flag removed"
name="tailscaled failed"; reset; echo failed > "$tmp/active.link705-tailscaled"; status 'not json'; once
[ ! -e "$connected" ] || fail "$name: flag still there"
ok "$name: flag removed"

# unchanged <name> <json>: the flag stays as it was, present and missing.
unchanged() {
  name=$1
  reset; status "$2"; once; [ -e "$connected" ] || fail "$name: the flag went"
  reset; status "$2"; rm "$connected"; once; [ ! -e "$connected" ] || fail "$name: a flag was made"
  ok "$name: the flag unchanged"
}
unchanged "status prints {" '{'
unchanged "BackendState NeedsLogin" '{"BackendState":"NeedsLogin"}'
unchanged "BackendState Starting" '{"BackendState":"Starting"}'
unchanged "BackendState 'Running ' with a space" '{"BackendState":"Running "}'
unchanged "BackendState running in small letters" '{"BackendState":"running"}'
unchanged "BackendState a list" '{"BackendState":["Running"]}'
unchanged "no BackendState" '{"Version":"1.106.5"}'
unchanged "a JSON list" '["Running"]'
unchanged "a JSON string" '"Running"'
unchanged "status prints nothing" ''
unchanged "Running nested deeper" '{"Self":{"BackendState":"Running"}}'
unchanged "absurdly deep nesting" "$(python3 -c 'print("[" * 100000 + "]" * 100000)')"
name="Tailscale not installed"; reset; rm "$cli"; once; [ -e "$connected" ] || fail "$name: the flag went"
reset; rm "$cli"; rm "$connected"; once; [ ! -e "$connected" ] || fail "$name: a flag was made"
ok "$name: the flag unchanged"

# A tailscale that never ends and ignores TERM: the pass still ends in time.
for had in yes no; do
  name="status hangs, flag $had"; reset; : > "$tmp/status-hang"; [ "$had" = yes ] || rm "$connected"
  limit=8 once
  if [ "$had" = yes ]; then [ -e "$connected" ] || fail "$name: the flag went"
  else [ ! -e "$connected" ] || fail "$name: a flag was made"; fi
  left && fail "$name: tailscale was left running"
  ok "$name: flag unchanged, the pass ended in ${elapsed} ms, tailscale killed"
done

# ---- 2. save ----
name="Running, switch on, no copy"; reset; rm "$etc/tailscale.state"; once
[ "$(saves)" = 1 ] || fail "$name: $(cat "$tmp/calls")"
ok "$name: tailscale save run once"
name="copy there"; reset; once; [ "$(saves)" = 0 ] || fail "$name: save run"; ok "$name: save not run"
name="no copy, switch off"; reset; rm "$etc/tailscale.state"; echo off > "$etc/tailscale"; once
[ "$(saves)" = 0 ] || fail "$name: save run"; ok "$name: save not run"
name="no copy, NeedsLogin"; reset; rm "$etc/tailscale.state"; status '{"BackendState":"NeedsLogin"}'; once
[ "$(saves)" = 0 ] || fail "$name: save run"; ok "$name: save not run"
name="no copy, status hangs"; reset; rm "$etc/tailscale.state"; : > "$tmp/status-hang"; limit=8 once
[ "$(saves)" = 0 ] || fail "$name: save run"; ok "$name: save not run"
name="save fails"; reset; rm "$etc/tailscale.state"
printf '#!/bin/sh\necho "helper $*" >> "%s/calls"\necho "tailscale: no" >&2\nexit 1\n' "$tmp" > "$tmp/lib/tailscale"
bash "$watch" once > "$tmp/out" 2> /dev/null; rc=$?
make_helper
[ "$rc" = 0 ] && [ "$(saves)" = 1 ] || fail "$name: rc=$rc $(cat "$tmp/calls")"
ok "$name: the pass still exits 0 (tried again at the next)"

# ---- 3. the bridge ----
name="bind all, want 100.101.102.103, bridge active"; reset; echo all > "$bind"; once
[ "$(restarts)" = 1 ] || fail "$name: $(cat "$tmp/calls")"
grep -q -x 'systemctl try-restart --no-block qft8-bridge' "$tmp/calls" || fail "$name: $(grep try-restart "$tmp/calls")"
[ "$(cat "$stamp")" = 1000 ] || fail "$name: stamp: $(cat "$stamp")"
ok "$name: one try-restart, the stamp written"
name="same answer as the bind file"; reset; once; [ "$(restarts)" = 0 ] || fail "$name"; ok "$name: no restart"
name="bind all, not in force"; reset; echo all > "$bind"; echo ap > "$tmp/run/net"; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: no restart"
name="bound to the address, Tailscale gone (net ap)"; reset; echo ap > "$tmp/run/net"; once
[ "$(restarts)" = 1 ] || fail "$name"; ok "$name: one restart back to all"
name="bound to the address, qFT8 3.44 (no --bind)"; reset
rm "$tmp/root/opt/qft8/current"; mkdir "$tmp/root/opt/qft8/qFT8-v3.44-linux-arm64"; ln -s qFT8-v3.44-linux-arm64 "$tmp/root/opt/qft8/current"
once; [ "$(restarts)" = 1 ] || fail "$name"; ok "$name: one restart back to all"
name="bound to 100.101.102.103, now 100.101.102.104"; reset; line 100.101.102.104 > "$tmp/ip-out"; once
[ "$(restarts)" = 1 ] || fail "$name"; ok "$name: one restart"

for state in inactive failed activating deactivating; do
  name="bridge $state"; reset; echo all > "$bind"; echo "$state" > "$tmp/active.qft8-bridge"; once
  [ "$(restarts)" = 0 ] || fail "$name: restarted"
done
ok "a bridge that is not active (inactive, failed, activating, deactivating): no restart"
name="bind file missing"; reset; rm "$bind"; once; [ "$(restarts)" = 0 ] || fail "$name"; ok "$name: no restart"
name="bind file missing, Tailscale gone"; reset; rm "$bind"; echo off > "$etc/tailscale"; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: no restart"

# The bind file lies in a directory of the user qft8: whatever is put in its
# place, the pass ends in time and restarts nothing.
hostile() {
  name=$1; shift
  reset; rm -f "$bind"; "$@"; once
  [ "$(restarts)" = 0 ] || fail "$name: restarted"
  ok "bind file $name: no restart, the pass ended in ${elapsed} ms"
}
hostile "a FIFO with no writer" mkfifo "$bind"
mklink() { echo all > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$bind"; }
hostile "a link to a file saying all" mklink
mklinkfifo() { rm -f "$tmp/fifo"; mkfifo "$tmp/fifo"; ln -s "$tmp/fifo" "$bind"; }
hostile "a link to a FIFO" mklinkfifo
hostile "a directory" mkdir "$bind"
big() { { echo all; head -c 100000 /dev/zero | tr '\0' x; } > "$bind"; }
hostile "of 100 kB starting with all" big
long65() { { printf 'all\n'; printf '%060d\n' 0; } > "$bind"; }
hostile "of 65 bytes starting with all" long65
garbage() { printf 'all --from-anywhere\n' > "$bind"; }
hostile "saying 'all --from-anywhere'" garbage
twolines() { printf 'all\nall\n' > "$bind"; }
hostile "of two lines" twolines
other() { echo 192.168.1.5 > "$bind"; }
hostile "naming 192.168.1.5" other
empty() { : > "$bind"; }
hostile "empty" empty
nul() { printf 'all\0' > "$bind"; }
hostile "all with a NUL byte" nul
name="bind file 'all' without a newline"; reset; printf 'all' > "$bind"; once
[ "$(restarts)" = 1 ] || fail "$name"; ok "$name: still counts (one restart)"

# At most once in 30 seconds. The clock is LINK705_MONOTONIC (1000).
name="restart 10 s ago, still differs"; reset; echo all > "$bind"; echo 990 > "$stamp"; once
[ "$(restarts)" = 0 ] || fail "$name: restarted"; [ "$(cat "$stamp")" = 990 ] || fail "$name: stamp changed"
ok "$name: no restart"
name="restart 31 s ago"; reset; echo all > "$bind"; echo 969 > "$stamp"; once
[ "$(restarts)" = 1 ] && [ "$(cat "$stamp")" = 1000 ] || fail "$name"; ok "$name: restart"
name="restart 30 s ago"; reset; echo all > "$bind"; echo 970 > "$stamp"; once
[ "$(restarts)" = 1 ] || fail "$name"; ok "$name: restart"
name="restart 29 s ago"; reset; echo all > "$bind"; echo 971 > "$stamp"; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: no restart"
for s in 1100 abc '' 99999999999999999999 '-5' '1e3'; do
  name="stamp '$s'"; reset; echo all > "$bind"; echo "$s" > "$stamp"; once
  [ "$(restarts)" = 1 ] && [ "$(cat "$stamp")" = 1000 ] || fail "$name: $(restarts) $(cat "$stamp")"
done
ok "a stamp in the future or not a number: one restart, the stamp written anew"
name="stamp cannot be written"; reset; echo all > "$bind"; mkdir "$stamp"; once
[ "$(restarts)" = 0 ] || fail "$name: restarted"; ok "$name: no restart (else no limit would hold)"
# Two passes in a row, the clock not moving: one restart only.
name="two passes"; reset; echo all > "$bind"; once; once
[ "$(restarts)" = 1 ] || fail "$name: $(restarts)"; ok "$name, the bind file unchanged: one restart"

# A hostile answer from tailscale-bind is no address: want is all.
fake_bind() { printf '#!/bin/sh\n%s\n' "$1" > "$tmp/lib/tailscale-bind"; chmod 0755 "$tmp/lib/tailscale-bind"; }
name="tailscale-bind says '1.2.3.4\\n--from-anywhere'"; reset; echo all > "$bind"
fake_bind 'printf "1.2.3.4\n--from-anywhere\n"'; once
[ "$(restarts)" = 0 ] || fail "$name: restarted"; ok "$name: taken as all, no restart"
name="tailscale-bind says '100.101.102.103\\n--from-anywhere'"; reset
fake_bind 'printf "100.101.102.103\n--from-anywhere\n"'; once
[ "$(restarts)" = 1 ] || fail "$name"; ok "$name: taken as all, a restart back to all"
name="tailscale-bind says the address and exits 1"; reset; echo all > "$bind"; fake_bind 'echo 100.101.102.103; exit 1'; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: taken as all"
name="tailscale-bind says '100.101.102.103 '"; reset; fake_bind 'echo "100.101.102.103 "'; once
[ "$(restarts)" = 1 ] || fail "$name"; ok "$name: taken as all"
name="tailscale-bind hangs"; reset; echo all > "$bind"; fake_bind "echo \$\$ >> '$tmp/pids'; trap '' TERM; while :; do sleep 1; done"; limit=6 once
[ "$(restarts)" = 0 ] || fail "$name"; left && fail "$name: left running"
ok "$name: taken as all, killed, the pass ended in ${elapsed} ms"
name="tailscale-bind missing"; reset; rm "$tmp/lib/tailscale-bind"; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: a doubt, no restart"

# Final review, M2: a doubt changes nothing; only a clear answer moves the bridge.
name="bound to the address, tailscale-bind hangs"; reset; fake_bind "echo \$\$ >> '$tmp/pids'; trap '' TERM; while :; do sleep 1; done"; limit=6 once
[ "$(restarts)" = 0 ] || fail "$name: restarted onto every address"; left && fail "$name: left running"
ok "$name: a doubt, no restart"
for rc in 126 127 137; do
  name="bound to the address, ip exits $rc"; reset; : > "$tmp/ip-out"; echo "$rc" > "$tmp/ip-rc"; once
  [ "$(restarts)" = 0 ] || fail "$name: restarted onto every address"
  [ "$(locks)" = 0 ] || fail "$name: lock-ssh run"
done
ok "bound to the address, an ip that cannot be run or was ended by a signal (126, 127, 137): a doubt, no restart"
name="bound to the address, ip exits 1 (no tailscale0)"; reset; : > "$tmp/ip-out"; echo 1 > "$tmp/ip-rc"; once
[ "$(restarts)" = 1 ] || fail "$name: $(restarts)"; ok "$name: a clear answer, one restart back to all"
name="tailscale-bind exits 2"; reset; fake_bind 'exit 2'; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: a doubt, no restart"
name="flag there, status silent, is-active of tailscaled hangs"; reset; status ''; : > "$tmp/hang.link705-tailscaled"; limit=8 once
[ -e "$connected" ] || fail "$name: the flag went"; left && fail "$name: left running"
ok "$name: a doubt, the flag kept"
name="flag there, status silent, systemctl cannot be run for tailscaled"; reset; status ''; : > "$tmp/unrunnable.link705-tailscaled"; once
[ -e "$connected" ] || fail "$name: the flag went"; ok "$name: a doubt, the flag kept"
name="flag there, status silent, is-active says nothing"; reset; status ''; : > "$tmp/active.link705-tailscaled"; once
[ -e "$connected" ] || fail "$name: the flag went"; ok "$name: a doubt, the flag kept"
name="is-active of the bridge hangs"; reset; echo all > "$bind"; : > "$tmp/hang.qft8-bridge"; limit=8 once
[ "$(restarts)" = 0 ] || fail "$name"; left && fail "$name: left running"; ok "$name: no restart"

# tailscale off runs one pass after stopping tailscaled and the watcher and
# removing the switch: the bridge goes back to all at once, even within 30
# seconds of a restart, and nothing else happens.
name="switch off (tailscale off's pass)"; reset; rm "$etc/tailscale" "$connected"
echo inactive > "$tmp/active.link705-tailscaled"; echo 990 > "$stamp"; : > "$tmp/ip-out"; echo 1 > "$tmp/ip-rc"
cp "$lock" "$tmp/lock-before"; once
[ "$(restarts)" = 1 ] || fail "$name: $(cat "$tmp/calls")"
[ "$(saves)" = 0 ] && [ "$(locks)" = 0 ] || fail "$name: a verb ran"
grep -q '^tailscale ' "$tmp/calls" && fail "$name: Tailscale asked"
grep -v -E '^systemctl (is-active (link705-tailscaled|qft8-bridge)|try-restart --no-block qft8-bridge)$' "$tmp/calls" && fail "$name: another call"
cmp -s "$lock" "$tmp/lock-before" || fail "$name: the lock changed"
ok "$name: the bridge back to all at once, nothing else"
# Final re-review, Minor 1: off's single pass wants every address whatever tailscale-bind says.
name="switch off (tailscale off's pass), tailscale-bind hangs"; reset; rm "$etc/tailscale" "$connected"
echo inactive > "$tmp/active.link705-tailscaled"; echo 990 > "$stamp"
fake_bind "echo \$\$ >> '$tmp/pids'; trap '' TERM; while :; do sleep 1; done"; limit=6 once
[ "$(restarts)" = 1 ] || fail "$name: $(restarts) restarts: the bridge left on an address that is gone"
left && fail "$name: tailscale-bind left running"
ok "$name: the bridge back to all, one restart"
name="switch off, the bridge already on all"; reset; rm "$etc/tailscale"; echo all > "$bind"; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: no restart"
name="switch on, bound to the address, net ap, within 30 s"; reset; echo ap > "$tmp/run/net"; echo 990 > "$stamp"; once
[ "$(restarts)" = 0 ] || fail "$name"; ok "$name: the 30 s hold (the switch is on)"

# ---- 4. SSH's lock ----
name="joined, lock names 100.101.102.103, tailscale0 has it"; reset; once
[ "$(locks)" = 0 ] || fail "$name"; ok "$name: lock-ssh not run"
name="joined, tailscale0 now 100.101.102.104"; reset; line 100.101.102.104 > "$tmp/ip-out"; once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: tailscale lock-ssh run once"
name="joined, lock file missing, address there"; reset; rm "$lock"; once
[ "$(locks)" = 1 ] || fail "$name"; ok "$name: lock-ssh run"
name="joined, lock names something else"; reset; printf 'ListenAddress 0.0.0.0\n' > "$lock"; once
[ "$(locks)" = 1 ] || fail "$name"; ok "$name: lock-ssh run"
name="joined, lock is a link to a file naming the address"; reset; mv "$lock" "$tmp/real-lock"; ln -s "$tmp/real-lock" "$lock"; once
[ "$(locks)" = 1 ] || fail "$name"; ok "$name: lock-ssh run"
name="the save in this pass"; reset; rm "$etc/tailscale.state" "$lock"; once
[ "$(saves)" = 1 ] && [ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"
ok "$name: save runs, lock-ssh not (save locks SSH itself)"

# no_lock <name> <setup...>: lock-ssh not run, the lock file untouched.
no_lock() {
  name=$1; shift
  reset; line 100.101.102.104 > "$tmp/ip-out"; "$@"
  cp -p "$lock" "$tmp/lock-before"; once
  [ "$(locks)" = 0 ] || fail "$name: lock-ssh run"
  cmp -s "$lock" "$tmp/lock-before" || fail "$name: the lock file changed"
  [ ! "$lock" -nt "$tmp/lock-before" ] || fail "$name: the lock file was written"
  ok "$name: lock-ssh not run, the lock file untouched"
}
no_addr() { : > "$tmp/ip-out"; echo 1 > "$tmp/ip-rc"; }
no_lock "joined, no address" no_addr
two_addr() { { line 100.101.102.104; line 100.101.102.105; } > "$tmp/ip-out"; }
no_lock "joined, two addresses" two_addr
not_ts() { line 192.168.1.5 > "$tmp/ip-out"; }
no_lock "joined, 192.168.1.5 on tailscale0" not_ts
ts_down() { echo inactive > "$tmp/active.link705-tailscaled"; status ''; }
no_lock "joined, tailscaled down" ts_down
sw_off() { echo off > "$etc/tailscale"; }
no_lock "joined, switch off" sw_off
net_ap() { echo ap > "$tmp/run/net"; }
no_lock "joined, net ap" net_ap
not_joined() { rm "$etc/tailscale.state"; status '{"BackendState":"NeedsLogin"}'; }
no_lock "not joined" not_joined
hang() { : > "$tmp/status-hang"; rm "$connected"; }
limit=8 no_lock "joined, status hangs, not yet connected" hang

# ---- 3. the filter, with SSH's lock, before the bridge ----
name="tailscale0 now 100.101.102.104: lock-ssh before the bridge's restart"; reset; line 100.101.102.104 > "$tmp/ip-out"; once
l=$(grep -n -x 'helper lock-ssh' "$tmp/calls" | head -1 | cut -d: -f1); r=$(grep -n 'try-restart' "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$l" ] && [ -n "$r" ] && [ "$l" -lt "$r" ] || fail "$name: lock-ssh ($l) not before the restart ($r): $(cat "$tmp/calls")"
ok "$name: the filter and SSH's lock move before the bridge does"
name="in force, the filter's table gone"; reset; rm "$tmp/nft-addr"; once
[ "$(locks)" = 1 ] && [ "$(restarts)" = 0 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: lock-ssh run (it loads the table again)"
name="in force, the table holds another address"; reset; echo 100.101.102.104 > "$tmp/nft-addr"; once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: lock-ssh run"
name="in force, nft hangs"; reset; : > "$tmp/nft-hang"; limit=6 once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; left && fail "$name: nft left running"
ok "$name: killed, the pass ended in ${elapsed} ms, lock-ssh run (it decides)"
# Task 12 review, Minor 3: on a joined card the bridge is never restarted
# onto a Tailscale address the loaded filter does not cover.
name="tailscale0 now 100.101.102.104, lock-ssh fails"; reset; line 100.101.102.104 > "$tmp/ip-out"; : > "$tmp/lock-ssh-fails"; once
[ "$(locks)" = 1 ] || fail "$name: lock-ssh not run: $(cat "$tmp/calls")"
[ "$(restarts)" = 0 ] || fail "$name: the bridge restarted onto an address the filter does not cover: $(cat "$tmp/calls")"
rm "$tmp/lock-ssh-fails"; : > "$tmp/calls"; LINK705_MONOTONIC=1030 once
[ "$(locks)" = 1 ] && [ "$(restarts)" = 1 ] || fail "$name, the next pass: $(cat "$tmp/calls")"
ok "$name: the bridge stays where it is; the first pass 30 seconds later (the lock-ssh pause), lock-ssh working, moves it"
name="bind all, the filter not loaded for the address"; reset; echo all > "$bind"; echo 100.101.102.104 > "$tmp/nft-addr"; : > "$tmp/lock-ssh-fails"; once
[ "$(restarts)" = 0 ] || fail "$name: restarted: $(cat "$tmp/calls")"; ok "$name: no restart onto the address"
name="bound to the address, Tailscale gone (net ap), the table gone"; reset; echo ap > "$tmp/run/net"; rm "$tmp/nft-addr"; : > "$tmp/lock-ssh-fails"; once
[ "$(restarts)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: one restart back to all (no filter needed)"
name="joined, not in force (net ap), tailscaled running, the table gone"; reset; echo ap > "$tmp/run/net"; rm "$tmp/nft-addr"; once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: lock-ssh run"
name="joined, not in force, tailscaled stopped, the table gone"; reset; echo ap > "$tmp/run/net"; rm "$tmp/nft-addr"
echo inactive > "$tmp/active.link705-tailscaled"; status ''; once
[ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: lock-ssh not run (nothing has the address)"
name="not joined"; reset; rm "$etc/tailscale.state"; status '{"BackendState":"NeedsLogin"}'; rm "$tmp/nft-addr"; once
grep -q '^nft ' "$tmp/calls" && fail "$name: nft asked"; [ "$(locks)" = 0 ] || fail "$name: lock-ssh run"
ok "$name: nft not asked, lock-ssh not run"

# ---- 3. SSH's table (Task 15), on a joined card that has sshd ----
sshasks() { count "nft -n list table inet link705_ssh"; }
name="sshd, all in order"; reset; with_sshd; once
[ "$(sshasks)" = 1 ] && [ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"
ok "$name: SSH's table asked once, no lock-ssh"
name="sshd, SSH's table missing"; reset; with_sshd; rm "$tmp/nft-ssh"; once
[ "$(locks)" = 1 ] && [ "$(sshasks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"
ok "$name: lock-ssh run once"
name="sshd, nft hangs for SSH's table"; reset; with_sshd; : > "$tmp/nft-ssh-hang"; limit=6 once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; left && fail "$name: nft left running"
ok "$name: killed, the pass ended in ${elapsed} ms, lock-ssh run"
name="sshd, every nft hangs"; reset; with_sshd; : > "$tmp/nft-hang"; limit=10 once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; left && fail "$name: nft left running"
ok "$name: one lock-ssh in the pass, the pass ended in ${elapsed} ms"
name="sshd, a new address and SSH's table missing"; reset; with_sshd; rm "$tmp/nft-ssh"; line 100.101.102.104 > "$tmp/ip-out"; once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: one lock-ssh in the pass"
not_in_force() { echo ap > "$tmp/run/net"; echo inactive > "$tmp/active.link705-tailscaled"; status ''; }
name="sshd, not in force, tailscaled not active, SSH's table missing"; reset; with_sshd; not_in_force; rm "$tmp/nft-ssh"; once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: lock-ssh run"
name="sshd, not in force, tailscaled not active, SSH's table there"; reset; with_sshd; not_in_force; once
[ "$(locks)" = 0 ] && [ "$(sshasks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: SSH's table asked, no lock-ssh"
name="sshd, not in force, nft hangs for SSH's table"; reset; with_sshd; not_in_force; : > "$tmp/nft-ssh-hang"; limit=6 once
[ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; left && fail "$name: nft left running"; ok "$name: lock-ssh run"
name="no sshd program"; reset; rm -f "$tmp/nft-ssh"; once
[ "$(sshasks)" = 0 ] && [ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: SSH's table not asked"
name="sshd, no sshd_config.d, the tables hold"; reset; with_sshd; rm -rf "$tmp/root/etc/ssh"; once
[ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: no lock-ssh (no lock file to compare)"
name="sshd, not joined"; reset; with_sshd; rm "$etc/tailscale.state" "$tmp/nft-ssh"; status '{"BackendState":"NeedsLogin"}'; once
[ "$(sshasks)" = 0 ] && [ "$(locks)" = 0 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: SSH's table not asked"

# A lock-ssh that failed is not run again for 30 seconds (the stamp
# $LINK705_RUN/tailscale-watch.lock-ssh); the bridge's step runs in every pass.
lstamp="$tmp/run/tailscale-watch.lock-ssh"
bridge_asked() { count "systemctl is-active qft8-bridge"; }
name="sshd, lock-ssh fails"; reset; with_sshd; rm "$tmp/nft-ssh"; : > "$tmp/lock-ssh-fails"
LINK705_MONOTONIC=1000 once; [ "$(locks)" = 1 ] && [ "$(bridge_asked)" = 1 ] || fail "$name, first pass: $(cat "$tmp/calls")"
: > "$tmp/calls"; LINK705_MONOTONIC=1010 once; [ "$(locks)" = 0 ] && [ "$(bridge_asked)" = 1 ] || fail "$name, 10 s later: $(cat "$tmp/calls")"
: > "$tmp/calls"; LINK705_MONOTONIC=1029 once; [ "$(locks)" = 0 ] && [ "$(bridge_asked)" = 1 ] || fail "$name, 29 s later: $(cat "$tmp/calls")"
: > "$tmp/calls"; LINK705_MONOTONIC=1030 once; [ "$(locks)" = 1 ] || fail "$name, 30 s later: $(cat "$tmp/calls")"
ok "$name: run once in three passes within 30 seconds, the bridge's step in each; again after them"
name="sshd, lock-ssh works"; reset; with_sshd; rm "$tmp/nft-ssh"; mkdir -p "$tmp/run"; echo 995 > "$lstamp"
rm -f "$lstamp"; LINK705_MONOTONIC=1000 once; [ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"
[ ! -e "$lstamp" ] || fail "$name: a pause left: $(cat "$lstamp")"
rm "$tmp/nft-ssh"; : > "$tmp/calls"; LINK705_MONOTONIC=1001 once; [ "$(locks)" = 1 ] || fail "$name, the next pass: $(cat "$tmp/calls")"
ok "$name: no pause after it"
name="sshd, lock-ssh fails, no stamp can be written"; reset; with_sshd; rm "$tmp/nft-ssh"; : > "$tmp/lock-ssh-fails"; mkdir -p "$lstamp/x"
LINK705_MONOTONIC=1000 once; : > "$tmp/calls"; LINK705_MONOTONIC=1001 once; [ "$(locks)" = 1 ] || fail "$name: $(cat "$tmp/calls")"
ok "$name: no pause"

# ---- Task 22: with the switch off a pass loads no table and runs no lock-ssh ----
pages_state="$tmp/run/tailscale-watch.pages"
name="switch off, joined, sshd, the tables gone (tailscale off's pass)"; reset; with_sshd; sw_off; rm -f "$tmp/nft-addr" "$tmp/nft-ssh" "$connected"
echo inactive > "$tmp/active.link705-tailscaled"; once
[ "$(locks)" = 0 ] && [ "$(saves)" = 0 ] || fail "$name: a verb ran: $(cat "$tmp/calls")"
grep -q '^nft ' "$tmp/calls" && fail "$name: nft run: $(cat "$tmp/calls")"
ok "$name: no lock-ssh, no nft at all"
name="switch off, joined, sshd, the tables gone, tailscaled still active"; reset; with_sshd; sw_off; rm -f "$tmp/nft-addr" "$tmp/nft-ssh"; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run: $(cat "$tmp/calls")"
grep -q '^nft ' "$tmp/calls" && fail "$name: nft run: $(cat "$tmp/calls")"
ok "$name: no lock-ssh, no nft at all"
name="switch off, the pages' rule may be loaded"; reset; with_sshd; sw_off; rm -f "$tmp/nft-addr" "$tmp/nft-ssh"; : > "$tmp/nft-web"; echo "tailscale loaded" > "$pages_state"; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run"
grep '^nft ' "$tmp/calls" | grep -q -v -x 'nft delete table inet link705_web' && fail "$name: another nft: $(cat "$tmp/calls")"
[ ! -e "$tmp/nft-web" ] || fail "$name: the pages' rule left"
ok "$name: deleted, nothing loaded, no lock-ssh"
name="switch off, not joined"; reset; with_sshd; sw_off; rm "$etc/tailscale.state" "$tmp/nft-addr" "$tmp/nft-ssh"; once
[ "$(locks)" = 0 ] && [ "$(saves)" = 0 ] || fail "$name: a verb ran"
grep -q '^nft ' "$tmp/calls" && fail "$name: nft run: $(cat "$tmp/calls")"
ok "$name: no nft, no verb"
name="sshd, the drop-ins today's"; reset; with_sshd; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run: $(cat "$tmp/calls")"; ok "$name: no lock-ssh"
for which in service socket; do
  name="sshd, an earlier build's $which drop-in"; reset; with_sshd
  case "$which" in service) old_dropin_text Service > "$svcd" ;; socket) old_dropin_text Socket > "$sockd" ;; esac
  once; [ "$(locks)" = 1 ] || fail "$name: lock-ssh not run once: $(cat "$tmp/calls")"; ok "$name: lock-ssh run"
done
name="sshd, the ssh.service drop-in missing"; reset; with_sshd; rm "$svcd"; once
[ "$(locks)" = 1 ] || fail "$name: lock-ssh not run once: $(cat "$tmp/calls")"; ok "$name: lock-ssh run"
name="sshd, the ssh.socket drop-in a link to today's text"; reset; with_sshd; mv "$sockd" "$tmp/real-sockd"; ln -s "$tmp/real-sockd" "$sockd"; once
[ "$(locks)" = 1 ] || fail "$name: lock-ssh not run once: $(cat "$tmp/calls")"; ok "$name: lock-ssh run"
name="no sshd, no drop-ins"; reset; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run"; ok "$name: no lock-ssh"
name="sshd, an earlier build's drop-in, switch off"; reset; with_sshd; old_dropin_text Service > "$svcd"; sw_off; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run"; ok "$name: no lock-ssh"
# Fix round 1: without an address in the pass lock-ssh refuses before it
# writes the drop-ins, so an earlier build's drop-in is no reason then.
name="sshd, an earlier build's drop-in, no address, tailscaled not active, SSH's table there"; reset; with_sshd; not_in_force; no_addr; old_dropin_text Service > "$svcd"; old_dropin_text Socket > "$sockd"; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run: $(cat "$tmp/calls")"; ok "$name: no lock-ssh"

# ---- 5. the pages answer through Tailscale only while the card can be reached through it (Task 18) ----
# web_text <limit>: the pages' table, exactly as the watcher loads it.
web_text() { printf '# Link-705: the pages, gpsd and the time server answer through Tailscale only while the card can be reached through it\ntable inet link705_web\ndelete table inet link705_web\ntable inet link705_web {\n\tset closed {\n\t\ttype inet_service\n\t\tflags timeout\n\t\telements = { 80 timeout %s, 2947 timeout %s }\n\t}\n\tset closed_udp {\n\t\ttype inet_service\n\t\tflags timeout\n\t\telements = { 123 timeout %s }\n\t}\n\tchain input {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname != { "tailscale0", "lo" } tcp dport @closed drop\n\t\tiifname != { "tailscale0", "lo" } udp dport @closed_udp drop\n\t}\n}\n' "$1" "$1" "$1"; }
loads() { grep -c '^nft -f ' "$tmp/calls"; }
deletes() { count "nft delete table inet link705_web"; }
said() { grep -c -x -F -- "$1" "$tmp/journal"; }
online() { status '{"Version":"1.106.5","BackendState":"Running","Self":{"HostName":"link705","Online":true}}'; }
offline() { status '{"Version":"1.106.5","BackendState":"Running","Self":{"HostName":"link705","Online":false}}'; }
# loaded_with <limit>: the table last loaded is exactly web_text <limit>.
loaded_with() { web_text "$1" > "$tmp/want"; cmp -s "$tmp/want" "$tmp/nft-web"; }

name="pages: reached"; reset; online; once
[ "$(loads)" = 1 ] && [ "$(deletes)" = 0 ] || fail "$name: $(cat "$tmp/calls")"
loaded_with 30s || fail "$name: loaded '$(cat "$tmp/nft-web")'"
[ "$(said "$J1")" = 1 ] || fail "$name: said '$(cat "$tmp/journal")'"
ok "$name (Running, Online true, tailscale-bind 0): the table loaded, exactly, with timeout 30s"
name="web_table_closes_gpsd_port"; reset; online; once
grep -qF 'elements = { 80 timeout 30s, 2947 timeout 30s }' "$tmp/nft-web" || fail "$name: loaded '$(cat "$tmp/nft-web")'"
grep -qF 'tcp dport @closed drop' "$tmp/nft-web" || fail "$name: no TCP rule"
ok "$name: gpsd's port 2947 is in the set closed beside 80, with the same timeout"
name="web_table_closes_ntp_udp"
grep -qF 'set closed_udp {' "$tmp/nft-web" && grep -qF 'elements = { 123 timeout 30s }' "$tmp/nft-web" || fail "$name: loaded '$(cat "$tmp/nft-web")'"
grep -qF 'iifname != { "tailscale0", "lo" } udp dport @closed_udp drop' "$tmp/nft-web" || fail "$name: no UDP rule"
ok "$name: UDP 123 is in the set closed_udp, same timeout, dropped off tailscale0 and lo"
name="web_table_still_closes_80"
grep -qF 'iifname != { "tailscale0", "lo" } tcp dport @closed drop' "$tmp/nft-web" && grep -qE '80 timeout 30s' "$tmp/nft-web" || fail "$name: loaded '$(cat "$tmp/nft-web")'"
ok "$name: port 80 and its TCP rule are still there"
name="pages: reached, a second pass"; once
[ "$(loads)" = 2 ] && [ "$(deletes)" = 0 ] && loaded_with 30s || fail "$name: $(cat "$tmp/calls")"
ok "$name: loaded again (which renews the 30 seconds)"
for s in 20:60s 10:30s 1:30s 3600:10800s; do
  name="pages: LINK705_WATCH_SECONDS=${s%%:*}"; reset; online; LINK705_WATCH_SECONDS=${s%%:*} once
  loaded_with "${s#*:}" || fail "$name: loaded '$(cat "$tmp/nft-web")'"
done
ok "pages: the limit is 30 s for a pass of 10 s or shorter, else three passes (20: 60s, 10: 30s, 1: 30s, 3600: 10800s)"

# pages_state: what the watcher keeps of the pages in /run (empty: no file).
pages_state() { cat "$tmp/run/tailscale-watch.pages" 2>/dev/null; }
# reached_first: a reached pass, so that the rule is loaded; the calls emptied.
reached_first() { online; once; [ -e "$tmp/nft-web" ] || fail "$name: not loaded first"; : > "$tmp/calls"; }
# clearly_not <name> <setup...>: the rule loaded by a pass before, then the
# table deleted, nothing loaded.
clearly_not() {
  name=$1; shift
  reset; reached_first; "$@"; once
  [ "$(deletes)" = 1 ] && [ "$(loads)" = 0 ] || fail "$name: $(cat "$tmp/calls")"
  [ ! -e "$tmp/nft-web" ] || fail "$name: the table is still there"
  ok "pages, $name: the table deleted, nothing loaded"
}
clearly_not "Online false" offline
clearly_not "Online missing" status '{"BackendState":"Running","Self":{"HostName":"link705"}}'
clearly_not "Online \"true\" (a string)" status '{"BackendState":"Running","Self":{"Online":"true"}}'
clearly_not "BackendState Starting" status '{"BackendState":"Starting","Self":{"Online":true}}'
clearly_not "BackendState NeedsLogin" status '{"BackendState":"NeedsLogin","Self":{"Online":true}}'
clearly_not "tailscale-bind exits 1 (Access Point)" net_ap
clearly_not "the switch off" sw_off
grep -q '^tailscale ' "$tmp/calls" && fail "pages, the switch off: Tailscale asked"
ok "pages, the switch off: Tailscale not asked"
web_off_daemon() { status ''; echo inactive > "$tmp/active.link705-tailscaled"; fake_bind 'exit 3'; }
clearly_not "tailscaled clearly not active (no answer, tailscale-bind 3)" web_off_daemon

# Fix round 1: no rule loaded since the boot (no state in /run), no nft and
# no tailscale-bind for the pages.
# web_nothing <name> <setup...>: a clearly-not pass on a card that never
# loaded the rule starts no nft for the pages.
web_nothing() {
  name=$1; shift
  reset; "$@"; once
  grep -E '^nft (-f |delete table inet link705_web)' "$tmp/calls" && fail "$name: nft run for the pages"
  [ -z "$(pages_state)" ] || fail "$name: a state written: $(pages_state)"
  ok "pages, never loaded, $name: no nft for the pages"
}
not_joined_ts() { rm "$etc/tailscale.state"; status '{"BackendState":"NeedsLogin"}'; fake_bind "echo \"bind:\$*\" >> '$tmp/calls'; exit 1"; }
web_nothing "switch on and not joined (NeedsLogin)" not_joined_ts
# (the bridge's step asks "tailscale-bind bridge"; step 3 is for a joined card)
grep -q -x "bind:" "$tmp/calls" && fail "pages, NeedsLogin: tailscale-bind started by the step"
ok "pages, never loaded, NeedsLogin: tailscale-bind not started by the step"
web_nothing "Access Point" net_ap
web_nothing "offline from the start" offline
web_nothing "the switch off (once)" sw_off
name="pages: loaded, then clearly not three times"; reset; reached_first; offline; once; once; once
[ "$(deletes)" = 1 ] && [ "$(said "$J2")" = 1 ] || fail "$name: $(cat "$tmp/calls") '$(cat "$tmp/journal")'"
ok "$name: exactly one delete, \"Wi-Fi again\" said once"
name="pages: a delete that fails"; reset; reached_first; before=$(pages_state); offline; : > "$tmp/nft-web-delete-fails"; once
[ "$(deletes)" = 1 ] && [ "$(pages_state)" = "$before" ] && [ "$(said "$J2")" = 0 ] || fail "$name: $(cat "$tmp/calls") '$(pages_state)' '$(cat "$tmp/journal")'"
once; [ "$(deletes)" = 2 ] && [ "$(pages_state)" = "$before" ] || fail "$name, the next pass: $(cat "$tmp/calls")"
rm "$tmp/nft-web-delete-fails"; once; once
[ "$(deletes)" = 3 ] && [ "$(said "$J2")" = 1 ] || fail "$name, then working: $(cat "$tmp/calls") '$(cat "$tmp/journal")'"
ok "$name: the state kept, nothing said, tried again in the next pass; once it works, said once and not tried again"
name="pages: a delete answered \"No such file or directory\""; reset; reached_first; rm "$tmp/nft-web"; offline; once
[ "$(deletes)" = 1 ] && [ "$(said "$J2")" = 1 ] || fail "$name: $(cat "$tmp/calls") '$(cat "$tmp/journal")'"
once; [ "$(deletes)" = 1 ] || fail "$name, the next pass: deleted again"
ok "$name: counts as gone, \"Wi-Fi again\" said once, no delete in the next pass"
name="pages: back from a rule that could not be loaded"; reset; reached_first; : > "$tmp/nft-web-fails"; once
[ "$(said "$J3")" = 1 ] || fail "$name: the failed load not said: '$(cat "$tmp/journal")'"
rm "$tmp/nft-web-fails"; : > "$tmp/calls"; offline; once
[ "$(deletes)" = 1 ] && [ "$(said "$J2")" = 0 ] || fail "$name: $(cat "$tmp/calls") '$(cat "$tmp/journal")'"
ok "$name: the earlier rule deleted, no \"Wi-Fi again\""
name="pages: a failed first load"; reset; : > "$tmp/nft-web-fails"; online; once; rm "$tmp/nft-web-fails"; : > "$tmp/calls"; offline; once
[ "$(deletes)" = 0 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: nothing loaded, nothing deleted"

# The switch off in a pass of the loop, and in tailscale off's single pass.
name="pages: the switch off, the loop"; reset; reached_first; sw_off
LINK705_WATCH_SECONDS=1 bash "$watch" > "$tmp/out" 2> "$tmp/err" &
pid=$!; sleep 1.5; kill -TERM "$pid"; wait "$pid"
[ "$(deletes)" -ge 1 ] && [ "$(loads)" = 0 ] && [ ! -e "$tmp/nft-web" ] || fail "$name: $(cat "$tmp/calls")"
grep -q '^tailscale ' "$tmp/calls" && fail "$name: Tailscale asked"
ok "$name: the table deleted without asking Tailscale"
name="pages: once, the switch off"; reset; online; once; [ -e "$tmp/nft-web" ] || fail "$name: not loaded first"
sw_off; : > "$tmp/calls"; once
[ "$(deletes)" = 1 ] && [ ! -e "$tmp/nft-web" ] || fail "$name: $(cat "$tmp/calls")"
[ "$(said "$J2")" = 1 ] || fail "$name: said '$(cat "$tmp/journal")'"
ok "$name (tailscale off's pass): the table deleted at once"

# doubt <name> <setup...>: neither loaded nor deleted.
doubt() {
  name=$1; shift
  reset; reached_first; "$@"; once
  [ "$(deletes)" = 0 ] && [ "$(loads)" = 0 ] || fail "$name: $(cat "$tmp/calls")"
  [ -e "$tmp/nft-web" ] || fail "$name: the table went"
  ok "pages, $name: a doubt, neither loaded nor deleted"
}
status_hangs() { : > "$tmp/status-hang"; }
limit=8 doubt "Tailscale cut" status_hangs
left && fail "pages, Tailscale cut: tailscale left running"
doubt "Tailscale's answer not JSON" status 'not json'
doubt "Tailscale silent" status ''
doubt "tailscale-bind exits 3" fake_bind 'exit 3'
bind_hangs() { fake_bind "echo \$\$ >> '$tmp/pids'; trap '' TERM; while :; do sleep 1; done"; }
limit=8 doubt "tailscale-bind cut" bind_hangs
left && fail "pages, tailscale-bind cut: left running"

# A failed nft: one journal line, the pass's other steps as before.
name="pages: nft -f fails"; reset; online; echo all > "$bind"; : > "$tmp/nft-web-fails"
once; once; once
[ "$(said "$J3")" = 1 ] && [ "$(said "$J1")" = 0 ] || fail "$name: said '$(cat "$tmp/journal")'"
[ "$(count "systemctl is-active qft8-bridge")" = 3 ] && [ "$(restarts)" = 1 ] || fail "$name: the bridge's step: $(cat "$tmp/calls")"
ok "$name: said once in three passes, the bridge's step in each, exit 0"
name="pages: nft -f fails, then loads"; rm "$tmp/nft-web-fails"; once
[ "$(said "$J1")" = 1 ] || fail "$name: said '$(cat "$tmp/journal")'"
ok "$name: the pages to Tailscale only said"
name="pages: nft -f hangs"; reset; online; : > "$tmp/nft-web-hang"; limit=5 once
left && fail "$name: nft left running"
[ "$elapsed" -ge 1900 ] || fail "$name: cut after $elapsed ms"
[ "$(count "systemctl is-active qft8-bridge")" = 1 ] && [ "$(said "$J3")" = 1 ] || fail "$name: $(cat "$tmp/calls") '$(cat "$tmp/journal")'"
ok "$name: cut at 2 seconds, the pass ended in ${elapsed} ms, exit 0"
rm "$tmp/nft-web-hang"; : > "$tmp/calls"; offline; once
[ "$(deletes)" = 1 ] || fail "$name, then clearly not: $(cat "$tmp/calls")"
ok "$name: a cut load may have loaded: the next clearly-not pass deletes"

# The journal lines, once per change.
name="pages: three reached passes"; reset; online; once; once; once
[ "$(said "$J1")" = 1 ] && [ "$(wc -l < "$tmp/journal")" -eq 1 ] || fail "$name: said '$(cat "$tmp/journal")'"
ok "$name: one line"
name="pages: reached, not, reached"; reset; online; once; offline; once; online; once
[ "$(said "$J1")" = 2 ] && [ "$(said "$J2")" = 1 ] && [ "$(wc -l < "$tmp/journal")" -eq 3 ] || fail "$name: said '$(cat "$tmp/journal")'"
[ "$(sed -n 2p "$tmp/journal")" = "$J2" ] || fail "$name: in another order: '$(cat "$tmp/journal")'"
ok "$name: three lines"

# The port is the pages' own.
name="pages: the port"
p=$(sed -n 's/^web_port=\([0-9][0-9]*\)$/\1/p' "$watch"); u=$(sed -n 's/.*--listen=\*:\([0-9][0-9]*\).*/\1/p' "$repo/deploy/link705-web.service")
[ -n "$p" ] && [ "$p" = "$u" ] || fail "$name: the watcher's $p, the pages' unit's $u"
ok "$name: the watcher's port ($p) is the one deploy/link705-web.service listens on"

# ---- 1. the connected flag follows Self.Online too (Task 18) ----
name="flag: Running, Online true"; reset; rm "$connected"; online; once
[ -e "$connected" ] || fail "$name: no flag"; ok "$name: made"
name="flag: Running, Online false"; reset; offline; once
[ ! -e "$connected" ] || fail "$name: the flag stays"
[ "$(restarts)" = 1 ] || fail "$name: the bound bridge not restarted: $(cat "$tmp/calls")"
: > "$tmp/calls"; once
[ "$(restarts)" = 0 ] || fail "$name, the next pass: restarted again"
ok "$name: removed; the bridge, bound to the address, restarted once, not again in the next pass"
# left_alone <name> <json>: the flag stays as it was, present and missing.
left_alone() {
  name=$1
  reset; status "$2"; once; [ -e "$connected" ] || fail "$name: the flag went"
  reset; status "$2"; rm "$connected"; once; [ ! -e "$connected" ] || fail "$name: a flag was made"
  ok "flag: $name: left as it is"
}
left_alone "Running, Online missing" '{"BackendState":"Running","Self":{"HostName":"link705"}}'
left_alone "Running, Online null" '{"BackendState":"Running","Self":{"Online":null}}'
left_alone "Running, Online \"false\" (a string)" '{"BackendState":"Running","Self":{"Online":"false"}}'
left_alone "Running, Self not an object" '{"BackendState":"Running","Self":[false]}'
left_alone "no answer" ''
name="flag: tailscaled clearly not active"; reset; status '{"BackendState":"Stopped"}'; echo inactive > "$tmp/active.link705-tailscaled"; once
[ ! -e "$connected" ] || fail "$name: the flag stays"; ok "$name: removed as before"
name="flag: switch off, Online true"; reset; rm "$connected"; online; sw_off; once
[ ! -e "$connected" ] || fail "$name: a flag was made"; ok "$name: not made"
name="just joined, Online false"; reset; rm "$etc/tailscale.state"; offline; once
[ "$(saves)" = 1 ] || fail "$name: $(cat "$tmp/calls")"; ok "$name: still saved (the save asks for Running alone)"
name="Running, Online false, the lock and the tables in order"; reset; with_sshd; offline; cp -p "$lock" "$tmp/lock-before"; once
[ "$(locks)" = 0 ] || fail "$name: lock-ssh run: $(cat "$tmp/calls")"
grep -i -E '^systemctl .*ssh' "$tmp/calls" && fail "$name: SSH touched"
cmp -s "$lock" "$tmp/lock-before" || fail "$name: the lock changed"
ok "$name: no lock-ssh, no SSH stopped, the lock unchanged"

name="no systemctl call names ssh"; grep -i ssh "$tmp/all-calls" && fail "$name"
ok "no systemctl call in this file named ssh"

# ---- usage ----
for a in bogus "once once" ""; do
  # shellcheck disable=SC2086
  bash "$watch" $a x > "$tmp/out" 2> "$tmp/err"; rc=$?
  [ "$rc" = 2 ] || fail "usage '$a x': exit $rc"
done
ok "any other argument: exit 2"

# ---- the loop ----
name="loop"; reset; : > "$tmp/calls"
LINK705_WATCH_SECONDS=1 bash "$watch" > "$tmp/out" 2> "$tmp/err" &
pid=$!
sleep 3.5
n=$(count "tailscale status --json")
[ "$n" -ge 2 ] || fail "$name: $n passes in 3.5 s"
kill -TERM "$pid"; t0=$(now)
i=0; while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.05; i=$((i + 1)); done
kill -0 "$pid" 2>/dev/null && fail "$name: still running 1 s after TERM"
wait "$pid"; rc=$?; t1=$(now)
[ "$rc" = 0 ] || fail "$name: exit $rc after TERM"
[ ! -s "$tmp/err" ] || fail "$name: said: $(cat "$tmp/err")"
ls "$tmp/run" | grep -q 'tailscale-watch\.[^b]' && fail "$name: temporary files left: $(ls "$tmp/run")"
ok "$name: a pass every second; TERM ends it in $((t1 - t0)) ms, exit 0, nothing left behind"

name="loop, TERM while status hangs"; reset; : > "$tmp/status-hang"
LINK705_WATCH_SECONDS=1 bash "$watch" > "$tmp/out" 2> "$tmp/err" &
pid=$!
sleep 1
kill -TERM "$pid"
i=0; while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 20 ]; do sleep 0.05; i=$((i + 1)); done
kill -0 "$pid" 2>/dev/null && fail "$name: still running 1 s after TERM"
wait "$pid"; rc=$?
[ "$rc" = 0 ] || fail "$name: exit $rc"
sleep 0.2; left && fail "$name: tailscale left running"
ok "$name: ends within a second, exit 0, tailscale ended"

name="LINK705_WATCH_SECONDS not a number"; reset; : > "$tmp/calls"
LINK705_WATCH_SECONDS=x bash "$watch" > /dev/null 2>&1 &
pid=$!; sleep 2.5; kill -TERM "$pid"; wait "$pid"
[ "$(count "tailscale status --json")" = 1 ] || fail "$name: $(count "tailscale status --json") passes in 2.5 s"
ok "$name: every 5 seconds"

# ---- the unit ----
unit="$repo/deploy/link705-tailscale-watch.service"
has() { grep -qxF -- "$1" "$unit" || fail "the watcher's unit is missing the line: $1"; }
[ -f "$unit" ] || fail "no $unit"
has "ExecStart=/usr/local/lib/link705/tailscale-watch"
[ "$(grep -c '^ExecStart=' "$unit")" -eq 1 ] || fail "the watcher's unit has more than one ExecStart"
has "Restart=always"; has "RestartSec=5"
has "After=link705-net.service"; has "WantedBy=multi-user.target"
grep -E '^Exec(StopPost|StartPre|StartPost|Stop|Condition)=' "$unit" && fail "the watcher's unit has another step"
grep -E '^(Wants|Requires|BindsTo|Requisite|Before)=' "$unit" && fail "the watcher's unit pulls in or holds up another unit"
grep -v -E '^(#|Description=)' "$unit" | grep -i ssh && fail "the watcher's unit names ssh"
ok "the unit: tailscale-watch, restarted always 5 s later, after the network, enabled for the boot, no other step"
