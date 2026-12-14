#!/usr/bin/env bash
# Tests for deploy/helpers/under-clean.sh: what the first boot left on the SD
# card under the two in-memory mounts. Under LINK705_ROOT the view of the card
# is the directory LINK705_UNDER, planted here. Fakes first on PATH, each
# logging to $tmp/calls: findmnt answers "-no OPTIONS /" with $tmp/opts and
# "-n <path>" only for a path listed in $tmp/mounts; mount and umount (which
# fails when $tmp/umount-fails exists) do nothing. rm keeps the first 4 KiB
# of every plain file it is given in $tmp/removed (what the file held at its
# removal); dd and sync log and do it.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../deploy/helpers/under-clean.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin"
cat > "$tmp/bin/findmnt" <<EOT
#!/bin/sh
echo "findmnt \$*" >> "$tmp/calls"
case "\$1" in
  -no) cat "$tmp/opts" ;;
  -n) grep -q -x -F -- "\$2" "$tmp/mounts" 2>/dev/null && echo "\$2 tmpfs tmpfs rw" ;;
esac
exit 0
EOT
printf '#!/bin/sh\necho "mount $*" >> "%s/calls"\n' "$tmp" > "$tmp/bin/mount"
printf '#!/bin/sh\necho "umount $*" >> "%s/calls"\n[ -e "%s/umount-fails" ] && exit 1\nexit 0\n' "$tmp" "$tmp" > "$tmp/bin/umount"
cat > "$tmp/bin/rm" <<EOT
#!/bin/sh
echo "rm \$*" >> "$tmp/calls"
/bin/mkdir -p "$tmp/removed"
for a; do [ -f "\$a" ] && [ ! -L "\$a" ] && head -c 4096 "\$a" > "$tmp/removed/\${a##*/}"; done
exec /bin/rm "\$@"
EOT
printf '#!/bin/sh\necho "dd $*" >> "%s/calls"\nexec /bin/dd "$@"\n' "$tmp" > "$tmp/bin/dd"
printf '#!/bin/sh\necho "sync $*" >> "%s/calls"\n' "$tmp" > "$tmp/bin/sync"
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"

root="$tmp/root"; under="$tmp/under"
# plant: the files a first boot leaves, as found on a card (names only), with
# the stand-in password in the cloud-init log.
plant() {
  rm -rf "$root" "$under" "$tmp/outside" "$tmp/calls" "$tmp/umount-fails"
  mkdir -p "$root" "$under/var/log/journal/0123abcd" "$under/var/log/apt" "$under/var/lib/NetworkManager" "$tmp/outside"
  printf 'network config: wifis: HomeWiFi: password: correct horse\n' > "$under/var/log/cloud-init.log"
  printf 'cloud-init output\n' > "$under/var/log/cloud-init-output.log"
  printf 'dpkg\n' > "$under/var/log/dpkg.log"
  printf 'x\n' > "$under/var/log/apt/history.log"
  printf 'journal\n' > "$under/var/log/journal/0123abcd/system.journal"
  # The login records: the addresses the card was logged into from.
  for f in wtmp btmp lastlog; do printf 'from 192.0.2.1\n' > "$under/var/log/$f"; done
  printf 'keep\n' > "$tmp/outside/target"
  ln -s "$tmp/outside/target" "$under/var/log/outlink"
  for f in internal-0000-wlan0.lease dnsmasq-wlan0.leases seen-bssids timestamps NetworkManager.state .hidden; do
    printf 'state\n' > "$under/var/lib/NetworkManager/$f"
  done
  printf '[main]\n' > "$under/var/lib/NetworkManager/NetworkManager-intern.conf"
  echo rw,noatime > "$tmp/opts"
  printf '%s\n' "$root/var/log" "$root/var/lib/NetworkManager" > "$tmp/mounts"
  /bin/rm -rf "$tmp/removed"
  : > "$tmp/calls"
}
run() { env LINK705_ROOT="$root" LINK705_UNDER="$under" LINK705_RUN="$tmp/run" LINK705_LIB="$here/../deploy/helpers" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
# journal_link: a hard link, outside the view, to the journal (whose content
# shows whether it was overwritten). zeros_at_removal <what> <name...>: what
# rm was given for each is zeros over its whole length: overwritten in place
# before it was removed. (No second name for those: a file with a second
# name is never overwritten.)
journal_link() { /bin/rm -rf "$tmp/links"; mkdir -p "$tmp/links"; ln "$under/var/log/journal/0123abcd/system.journal" "$tmp/links/system.journal"; }
zeros_at_removal() {
  local what=$1 f; shift
  for f in "$@"; do
    [ -s "$tmp/removed/$f" ] && [ "$(tr -d '\000' < "$tmp/removed/$f" | wc -c | tr -d ' ')" = 0 ] || fail "$what: $f was not overwritten before it was removed"
  done
}
secret() { grep -q 'correct horse' "$tmp/out" "$tmp/err" && fail "$1: the stand-in password was printed"; }

plant; journal_link
run
[ "$rc" -eq 0 ] || fail "under both mounts: exit $rc: $(cat "$tmp/err")"
zeros_at_removal "under both mounts" cloud-init.log cloud-init-output.log
[ "$(cat "$tmp/links/system.journal")" = journal ] || fail "under both mounts: the journal was overwritten (only cloud-init's logs are)"
grep '^dd ' "$tmp/calls" | grep -q -v 'cloud-init' && fail "under both mounts: a log other than cloud-init's was overwritten: $(grep '^dd ' "$tmp/calls")"
[ "$(grep -c '^sync' "$tmp/calls")" = 1 ] || fail "under both mounts: not one sync after the walk: $(grep -c '^sync' "$tmp/calls")"
[ ! -e "$under/var/log/cloud-init.log" ] && [ ! -e "$under/var/log/cloud-init-output.log" ] || fail "under both mounts: cloud-init's logs are still there"
left=$(find "$under/var/log" ! -type d | wc -l | tr -d ' ')
[ "$left" -eq 0 ] || fail "under both mounts: $left files are left under /var/log"
[ -d "$under/var/log/apt" ] && [ -d "$under/var/log/journal/0123abcd" ] || fail "under both mounts: a directory of /var/log was removed"
[ -e "$tmp/outside/target" ] || fail "under both mounts: the target of a link was removed"
[ -d "$under/var/lib/NetworkManager" ] || fail "under both mounts: NetworkManager's directory is gone"
[ "$(ls -A "$under/var/lib/NetworkManager")" = NetworkManager-intern.conf ] || fail "under both mounts: NetworkManager's directory holds $(ls -A "$under/var/lib/NetworkManager")"
grep -q -x 'under-clean: /var/log: 9 files removed (the directories kept)' "$tmp/out" || fail "under both mounts: no count for /var/log: $(cat "$tmp/out")"
grep -q -x 'under-clean: /var/lib/NetworkManager: 6 removed (NetworkManager-intern.conf kept)' "$tmp/out" || fail "under both mounts: no count for NetworkManager: $(cat "$tmp/out")"
grep -q -E '^(mount|umount) ' "$tmp/calls" && fail "under both mounts: mounted under LINK705_ROOT: $(cat "$tmp/calls")"
grep -q -E 'seen-bssids|lease|cloud-init-output|wtmp|lastlog|history' "$tmp/out" "$tmp/err" && fail "under both mounts: a file's name was printed"
grep -q '192\.0\.2\.1' "$tmp/out" "$tmp/err" && fail "under both mounts: a login record's content was printed"
secret "under both mounts"
ok "under both mounts: every file of the old logs (cloud-init's, the journal, wtmp, btmp, lastlog, dpkg, apt) and NetworkManager's state gone, only cloud-init's logs overwritten first (the journal removed as it is), one sync, a link removed as a link, intern.conf and the directories kept, counts said, nothing mounted, no name or content printed"

# The bound: a cloud-init log larger than 1 MiB (apparent length: sparse)
# or with a second name is removed without being overwritten; said once as
# a count; not a failure. The file outside, the second name, is unchanged.
plant
printf 'FIRST' > "$under/var/log/cloud-init-output.log"; /bin/dd if=/dev/null of="$under/var/log/cloud-init-output.log" bs=1 seek=2097152 2>/dev/null
mkdir -p "$tmp/outside2"; printf 'OUTSIDE-KEEP\n' > "$tmp/outside2/kept"; ln "$tmp/outside2/kept" "$under/var/log/cloud-init.1.log"
run
[ "$rc" -eq 0 ] || fail "bound: exit $rc: $(cat "$tmp/err")"
[ ! -e "$under/var/log/cloud-init-output.log" ] && [ ! -e "$under/var/log/cloud-init.1.log" ] || fail "bound: not removed"
[ "$(head -c 5 "$tmp/removed/cloud-init-output.log")" = FIRST ] || fail "bound: the large log was overwritten"
[ "$(cat "$tmp/outside2/kept")" = OUTSIDE-KEEP ] || fail "bound: the file outside (a second name) changed"
zeros_at_removal "bound" cloud-init.log
grep -q -x "under-clean: /var/log: 2 of cloud-init's logs were removed without being overwritten: too large, or with a second name" "$tmp/out" || fail "bound: the count is not said: $(cat "$tmp/out")"
/bin/rm -rf "$tmp/outside2"
ok "a cloud-init log larger than 1 MiB (a sparse one too) or with a second name is removed without being overwritten, said once as a count, not a failure; the file outside unchanged"

plant; : > "$tmp/mounts"; journal_link
run
[ "$rc" -eq 0 ] || fail "no mounts: exit $rc: $(cat "$tmp/err")"
zeros_at_removal "no mounts" cloud-init.log
grep -q 'journal' "$tmp/links/system.journal" || fail "no mounts: the journal in use was overwritten"
[ ! -e "$under/var/log/cloud-init.log" ] || fail "no mounts: cloud-init.log is still there"
for f in journal/0123abcd/system.journal wtmp btmp lastlog dpkg.log apt/history.log; do
  [ -e "$under/var/log/$f" ] || fail "no mounts: $f, in use by the running system, was removed"
done
[ -L "$under/var/log/outlink" ] || fail "no mounts: a link in /var/log was removed"
[ "$(ls -A "$under/var/lib/NetworkManager" | wc -l | tr -d ' ')" -eq 7 ] || fail "no mounts: NetworkManager's state in use was removed"
grep -q -x "under-clean: /var/log: 2 of cloud-init's logs removed; /var/log is not a mount of its own here, so the rest is in use by the running system and was left" "$tmp/out" || fail "no mounts: not said for /var/log: $(cat "$tmp/out")"
grep -q 'under-clean: /var/lib/NetworkManager: /var/lib/NetworkManager is not a mount of its own' "$tmp/out" || fail "no mounts: not said for NetworkManager: $(cat "$tmp/out")"
grep -q -x "findmnt -n $root/var/log" "$tmp/calls" && grep -q -x "findmnt -n $root/var/lib/NetworkManager" "$tmp/calls" || fail "no mounts: the mount points were not asked about: $(cat "$tmp/calls")"
ok "where the live paths are no mounts (a first boot, a writable card): cloud-init's logs go, the other logs and NetworkManager's state in use stay, said"

plant
mv "$under/var/log/cloud-init.log" "$tmp/outside/cloud-init.log"
ln -s "$tmp/outside/cloud-init.log" "$under/var/log/cloud-init.log"
mkdir -p "$tmp/outside/journal"; echo keep > "$tmp/outside/journal/x"
rm -rf "$under/var/log/journal"; ln -s "$tmp/outside/journal" "$under/var/log/journal"
mkdir -p "$tmp/outside/nm"; echo keep > "$tmp/outside/nm/seen-bssids"
rm -rf "$under/var/lib/NetworkManager"; ln -s "$tmp/outside/nm" "$under/var/lib/NetworkManager"
run
[ "$rc" -eq 1 ] || fail "links: exit $rc, not 1"
[ ! -L "$under/var/log/cloud-init.log" ] && [ -e "$tmp/outside/cloud-init.log" ] || fail "links: the link in place of cloud-init.log was not removed as a link, or its target was removed"
[ ! -L "$under/var/log/journal" ] && [ -e "$tmp/outside/journal/x" ] || fail "links: the journal's link was not removed as a link, or was followed"
[ -L "$under/var/lib/NetworkManager" ] && [ -e "$tmp/outside/nm/seen-bssids" ] || fail "links: the NetworkManager link was removed or followed"
[ ! -e "$under/var/log/cloud-init-output.log" ] || fail "links: the plain log beside the link was not removed"
grep -q 'symbolic link' "$tmp/err" || fail "links: not said: $(cat "$tmp/err")"
secret "links"
ok "under the mounts, a link in place of a log or of the journal is removed as a link, never followed; NetworkManager's directory a link: not followed, said, exit 1; the rest is done"

plant; : > "$tmp/mounts"
rm "$under/var/log/cloud-init.log"; ln -s "$tmp/outside/target" "$under/var/log/cloud-init.log"
run
[ "$rc" -eq 1 ] || fail "a link, no mounts: exit $rc, not 1"
[ -L "$under/var/log/cloud-init.log" ] && [ -e "$tmp/outside/target" ] || fail "a link, no mounts: the link or its target was removed"
grep -q 'symbolic link' "$tmp/err" || fail "a link, no mounts: not said: $(cat "$tmp/err")"
ok "no mounts: a link in place of a cloud-init log is left as it is, said, exit 1"

plant
mkdir -p "$tmp/outside/log"; echo keep > "$tmp/outside/log/wtmp"
rm -rf "$under/var/log"; ln -s "$tmp/outside/log" "$under/var/log"
run
[ "$rc" -eq 1 ] || fail "/var/log a link: exit $rc, not 1"
[ -e "$tmp/outside/log/wtmp" ] || fail "/var/log a link: followed"
grep -q 'symbolic link' "$tmp/err" || fail "/var/log a link: not said: $(cat "$tmp/err")"
ok "/var/log itself a symbolic link: not followed, said, exit 1"

plant
mkdir -p "$tmp/outside/deep"; echo keep > "$tmp/outside/deep/f"
ln -s "$tmp/outside/deep" "$under/var/log/journal/link"
ln -s "$tmp/outside/deep/f" "$under/var/lib/NetworkManager/flink"
run
[ "$rc" -eq 0 ] || fail "links inside: exit $rc: $(cat "$tmp/err")"
[ ! -L "$under/var/log/journal/link" ] && [ ! -L "$under/var/lib/NetworkManager/flink" ] || fail "links inside: not removed"
[ -e "$tmp/outside/deep/f" ] || fail "links inside: followed"
ok "a link inside the journal or NetworkManager's directory is removed as a link, its target untouched"

plant
env -u LINK705_UNDER LINK705_ROOT="$root" LINK705_RUN="$tmp/run" bash "$script" >"$tmp/out" 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "no LINK705_UNDER: exit $rc"
grep -q 'LINK705_UNDER' "$tmp/err" || fail "no LINK705_UNDER: not said: $(cat "$tmp/err")"
[ -e "$under/var/log/cloud-init.log" ] || fail "no LINK705_UNDER: something was removed"
[ ! -s "$tmp/calls" ] || fail "no LINK705_UNDER: called $(cat "$tmp/calls")"
ok "under LINK705_ROOT without LINK705_UNDER: refused, exit 1, nothing done"

plant; echo ro,noatime > "$tmp/opts"
run
[ "$rc" -eq 1 ] || fail "read-only: exit $rc"
grep -q 'read-only' "$tmp/err" || fail "read-only: not said: $(cat "$tmp/err")"
[ -e "$under/var/log/cloud-init.log" ] || fail "read-only: something was removed"
ok "a read-only card: refused, exit 1, nothing removed"

plant
run extra; [ "$rc" -eq 2 ] || fail "an argument: exit $rc"
[ -e "$under/var/log/cloud-init.log" ] || fail "an argument: something was removed"
ok "any argument: exit 2, nothing done"

# On the card itself (no LINK705_ROOT): / bind-mounted on a new directory
# under LINK705_RUN, unmounted and the directory removed afterwards. The fake
# mount does nothing, so the view is an empty directory and nothing is removed.
plant
env -u LINK705_ROOT -u LINK705_UNDER LINK705_RUN="$tmp/run" bash "$script" >"$tmp/out" 2>"$tmp/err"; rc=$?
[ "$rc" -eq 0 ] || fail "on the card: exit $rc: $(cat "$tmp/err")"
m=$(grep '^mount ' "$tmp/calls"); u=$(grep '^umount ' "$tmp/calls")
[[ "$m" =~ ^mount\ --bind\ /\ $tmp/run/under\.[A-Za-z0-9]+$ ]] || fail "on the card: mount was '$m'"
[ "$u" = "umount ${m#mount --bind / }" ] || fail "on the card: umount was '$u' after '$m'"
[ -z "$(ls -A "$tmp/run")" ] || fail "on the card: the view's directory is left: $(ls -A "$tmp/run")"
ok "on the card: / bind-mounted on a new directory under the run directory, unmounted, the directory removed"

plant; : > "$tmp/umount-fails"
env -u LINK705_ROOT -u LINK705_UNDER LINK705_RUN="$tmp/run" bash "$script" >"$tmp/out" 2>"$tmp/err"; rc=$?
[ "$rc" -eq 1 ] || fail "unmount fails: exit $rc"
grep -q '!!! under-clean: .* could NOT be unmounted' "$tmp/err" || fail "unmount fails: not said loudly: $(cat "$tmp/err")"
[ -n "$(ls -A "$tmp/run")" ] || fail "unmount fails: the directory of a view still mounted was removed"
rmdir "$tmp/run"/under.* 2>/dev/null
ok "an unmount that fails: said loudly, exit 1, and the directory of the mounted view is not touched"

# The image's first boot (no mounts yet; under-clean is for later) removes
# cloud-init's logs itself, after cloud-init has finished and before the card
# is set up to be read-only.
fb="$here/../image/link705-firstboot.sh"
rm_line=$(grep -n -F 'for f in "$R"/var/log/cloud-init*; do' "$fb" | cut -d: -f1)
wait_line=$(grep -n -F 'cloud-init status --wait' "$fb" | cut -d: -f1)
fstab_line=$(grep -n -F 'readonly-fstab' "$fb" | grep -v '^[0-9]*:#' | head -1 | cut -d: -f1)
[ -n "$rm_line" ] || fail "first boot: cloud-init's logs are not removed"
[ "$rm_line" -gt "$wait_line" ] && [ "$rm_line" -lt "$fstab_line" ] || fail "first boot: the removal is not between the wait for cloud-init and the read-only setup"
loop=$(sed -n "${rm_line},\$p" "$fb" | sed -n '1,/^done/p')
printf '%s\n' "$loop" | grep -q 'remove_secret --tree "$f"' || fail "first boot: cloud-init's logs are not removed by remove_secret --tree: $loop"
printf '%s\n' "$loop" | grep -q -E '(^|[^_])rm ' && fail "first boot: a log is removed beside remove_secret: $loop"
sed -n "${rm_line},\$p" "$fb" | sed -n '/^done/,/^echo/p' | grep -q '^sync$' || fail "first boot: no sync after the loop"
grep -q -E '^\. "\$lib/card-lib\.sh"' "$fb" || fail "first boot: card-lib.sh is not sourced"
ok "the image's first boot removes cloud-init's logs after cloud-init has finished and before the card is made read-only, each overwritten first within the bound (card-lib's remove_secret --tree), then one sync"
