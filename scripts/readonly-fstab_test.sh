#!/usr/bin/env bash
# Tests for deploy/helpers/readonly-fstab.sh: the read-only version of an fstab.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../deploy/helpers/readonly-fstab.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

cat > "$tmp/fstab" <<'EOT'
proc                  /proc           proc    defaults          0       0
PARTUUID=abcd1234-01  /boot/firmware  vfat    defaults          0       2
PARTUUID=abcd1234-02  /               ext4    defaults,noatime  0       1
EOT
printf '# a comment\n\n/var/cache/x\n  \n/srv/data 0700 64m\n/srv/k 1777\n' > "$tmp/extras"

bash "$script" "$tmp/fstab" > "$tmp/out" || fail "refused a good table"
grep -qx 'proc                  /proc           proc    defaults          0       0' "$tmp/out" || fail "proc line changed"
awk '$2=="/boot/firmware"{print $4}' "$tmp/out" | grep -qx 'defaults,ro' || fail "boot options"
awk '$2=="/"{print $4}' "$tmp/out" | grep -qx 'defaults,noatime,ro' || fail "root options"
ok "adds ro to / and /boot/firmware, leaves proc alone"

tail -n 4 "$tmp/out" > "$tmp/tail"
expect='# link705: read-only card
tmpfs /tmp tmpfs nosuid,nodev,mode=1777,size=200m 0 0
tmpfs /var/tmp tmpfs nosuid,nodev,mode=1777,size=200m 0 0
tmpfs /var/log tmpfs nosuid,nodev,mode=0755,size=100m 0 0'
[ "$(cat "$tmp/tail")" = "$expect" ] || fail "tmpfs block wrong: $(cat "$tmp/tail")"
ok "adds the comment and the three tmpfs lines, each with its mode"

bash "$script" "$tmp/out" > "$tmp/out2" || fail "second run refused"
cmp -s "$tmp/out" "$tmp/out2" || fail "not idempotent"
ok "run on its own output, the output is identical"

bash "$script" "$tmp/fstab" "$tmp/extras" > "$tmp/outx" || fail "extras refused"
tail -n 3 "$tmp/outx" > "$tmp/tail"
[ "$(cat "$tmp/tail")" = "tmpfs /var/cache/x tmpfs nosuid,nodev,mode=0755,size=20m 0 0
tmpfs /srv/data tmpfs nosuid,nodev,mode=0700,size=64m 0 0
tmpfs /srv/k tmpfs nosuid,nodev,mode=1777,size=20m 0 0" ] || fail "extras lines wrong: $(cat "$tmp/tail")"
grep -c '^tmpfs' "$tmp/outx" | grep -qx 6 || fail "expected six tmpfs lines"
bash "$script" "$tmp/outx" "$tmp/extras" > "$tmp/outx2" || fail "second run with extras refused"
cmp -s "$tmp/outx" "$tmp/outx2" || fail "not idempotent with extras"
ok "extra paths each get a tmpfs line with their mode and size (default 0755 and 20m), after the fixed ones"

for bad in '/x 755x' '/x 75' '/x 07555' '/x 0800' '/x 0700 20' '/x 0700 20g' '/x 0700 m' '/x 0700 20m extra' '/x -0700'; do
  printf '%s\n' "$bad" > "$tmp/badx"
  bash "$script" "$tmp/fstab" "$tmp/badx" > "$tmp/o" 2>"$tmp/e"; rc=$?
  [ "$rc" = 2 ] || fail "extras line '$bad': exit $rc"
  [ -s "$tmp/o" ] && fail "extras line '$bad': printed output"
  [ -s "$tmp/e" ] || fail "extras line '$bad': no message"
done
ok "an extras line with a bad mode or size, or a fourth field, is refused with exit 2 and nothing printed"

old='# link705: read-only card
tmpfs /tmp tmpfs nosuid,nodev,size=200m 0 0
tmpfs /var/tmp tmpfs nosuid,nodev,size=200m 0 0
tmpfs /var/log tmpfs nosuid,nodev,size=100m 0 0'
{ bash "$script" "$tmp/fstab" | sed '/^# link705: read-only card$/,$d'; printf '%s\n' "$old"; } > "$tmp/older"
bash "$script" "$tmp/older" > "$tmp/upd" || fail "earlier table refused"
cmp -s "$tmp/upd" "$tmp/out" || fail "earlier table not brought up to date: $(cat "$tmp/upd")"
ok "a table converted by the earlier version (no mode=) is brought up to date by a second run"

printf 'proc /proc proc defaults 0 0\n' > "$tmp/noroot"
bash "$script" "$tmp/noroot" > "$tmp/o" 2>/dev/null && fail "table without / accepted"
[ -s "$tmp/o" ] && fail "printed something for a table without /"
ok "a table with no / line: exit 1, nothing printed"

printf 'relative/path\n' > "$tmp/bad"
bash "$script" "$tmp/fstab" "$tmp/bad" > "$tmp/o" 2>/dev/null; [ $? = 2 ] || fail "relative extras path not refused with 2"
[ -s "$tmp/o" ] && fail "printed output for refused input"
ok "a relative extras path is refused"

printf '/with space\n' > "$tmp/sp"
bash "$script" "$tmp/fstab" "$tmp/sp" > "$tmp/o" 2>/dev/null; [ $? = 2 ] || fail "path with a space not refused with 2"
printf '/with\ttab\n' > "$tmp/tb"
bash "$script" "$tmp/fstab" "$tmp/tb" > "$tmp/o2" 2>/dev/null; [ $? = 2 ] || fail "path with a tab not refused with 2"
[ -s "$tmp/o" ] || [ -s "$tmp/o2" ] && fail "printed output for refused input"
ok "an extras path with a space or tab is refused"

printf 'proc /proc proc defaults 0 0\nPARTUUID=x /  ext4\n' > "$tmp/short"
bash "$script" "$tmp/short" > "$tmp/o" 2>/dev/null; [ $? = 1 ] || fail "short / line not refused with 1"
[ -s "$tmp/o" ] && fail "printed output for a short / line"
ok "a / line with fewer than four fields is refused"

bash "$script" "$tmp/fstab" "$here/../deploy/readonly-extras.conf" > "$tmp/o" || fail "the shipped extras file is refused"
grep -qx 'tmpfs /var/lib/NetworkManager tmpfs nosuid,nodev,mode=0700,size=20m 0 0' "$tmp/o" || fail "shipped extras: no NetworkManager line: $(grep '^tmpfs' "$tmp/o")"
ok "the shipped extras file: NetworkManager's state in memory, 0700"
