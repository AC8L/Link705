#!/usr/bin/env bash
# Tests for deploy/helpers/tailscale.sh. check looks the latest version up;
# install installs it or updates to it from a fake archive; remove and
# start-remove are no verbs (only the factory reset takes it off). Then
# the switch (on, off), the join (connect, up, save), SSH's lock (lock-ssh),
# the unit's steps (restore, may-run, set-name), SSH's own step (ssh-filter,
# Task 15) and the factory reset's reset. No test touches the network: curl is a fake that serves files from
# $tmp/www. Nothing here needs root: chown, flock, mount, findmnt, df,
# systemctl, ip, sysctl, nft, sshd and Tailscale's own tailscale are fakes too.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/tailscale.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

root="$tmp/root"; run_dir="$tmp/run"; www="$tmp/www"
troot="$root/opt/tailscale"; cur="$troot/current"
pins="$root/usr/local/share/link705"; staging="$root/var/lib/link705/staging-tailscale"
status="$run_dir/tailscale-fetch.status"; latest="$run_dir/tailscale-latest"
pkgs=https://pkgs.tailscale.com/stable
switch="$root/etc/link705/tailscale"; tstate="$root/etc/link705/tailscale.state"
sshlock="$root/etc/ssh/sshd_config.d/10-link705-listen.conf"
mkdir -p "$tmp/bin" "$tmp/lib" "$tmp/src"
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"

# systemctl: is-active answers from $tmp/active.<unit> (inactive without it),
# is-enabled from $tmp/enabled.<unit> (disabled without it); stop makes each
# unit it names inactive (unless $tmp/stop-fails or $tmp/stop-fails.<unit>
# exists), start and restart
# active; restart fails while $tmp/restart-fails exists, and removes that file
# (the second try works); while $tmp/restart-fails-always exists every restart
# fails and leaves the unit activating (systemd's restart loop). show (show -p
# Listen --value ssh.socket) prints $tmp/listen.ssh.socket and fails while
# $tmp/show-fails exists; daemon-reload fails while $tmp/daemon-reload-fails
# does. is-active and is-enabled for a unit hang (a real sleep, not the
# quick one below) while $tmp/hangs.<is-active|is-enabled>.<unit> exists.
real_sleep=$(command -v sleep)
cat > "$tmp/bin/systemctl" <<EOT
#!/bin/sh
echo "systemctl \$*" >> "$tmp/calls"
[ -e "$tmp/hangs.\$1.\$2" ] && exec "$real_sleep" 337
case "\$1" in
  show) [ -e "$tmp/show-fails" ] && exit 1; cat "$tmp/listen.ssh.socket" 2>/dev/null ;;
  daemon-reload) [ -e "$tmp/daemon-reload-fails" ] && exit 1 ;;
  is-active) cat "$tmp/active.\$2" 2>/dev/null || echo inactive ;;
  is-enabled) cat "$tmp/enabled.\$2" 2>/dev/null || echo disabled ;;
  stop) shift; for u in "\$@"; do [ -e "$tmp/stop-fails" ] || [ -e "$tmp/stop-fails.\$u" ] || echo inactive > "$tmp/active.\$u"; done ;;
  start) [ -e "$tmp/start-fails" ] && exit 1; [ "\$2" = --no-block ] || echo active > "$tmp/active.\$2" ;;
  try-restart) [ -e "$tmp/try-restart-fails" ] && exit 1 ;;
  restart) [ -e "$tmp/restart-fails-always" ] && { echo activating > "$tmp/active.\$2"; exit 1; }
    [ -e "$tmp/restart-fails" ] && { rm -f "$tmp/restart-fails"; exit 1; }; echo active > "$tmp/active.\$2" ;;
esac
exit 0
EOT
# rm notes every removal under /opt/tailscale and /var/lib/tailscale, and of
# the saved sign-in and SSH's lock, and does it. For each copy of the sign-in it is given (a name
# with tailscale.state in it) it notes what that file still held: "rm-saw
# secret <file>" when the word secret is still in it, "rm-saw gone <file>"
# when it is not.
cat > "$tmp/bin/rm" <<EOT
#!/bin/sh
case "\$*" in *opt/tailscale*|*tailscale.state*|*10-link705-listen*|*10-link705-tailscale*|*var/lib/tailscale*) echo "rm \$*" >> "$tmp/calls" ;; esac
# While $tmp/watch-pid exists (Task 19), a removal under /opt/tailscale also
# notes whether that process still ran: "rm-saw program alive|gone".
case "\$*" in *opt/tailscale*) [ -e "$tmp/watch-pid" ] && { if kill -0 "\$(cat "$tmp/watch-pid")" 2>/dev/null; then echo "rm-saw program alive"; else echo "rm-saw program gone"; fi >> "$tmp/calls"; } ;; esac
# While $tmp/start-on-rm-prog holds a directory, its removal starts, once, a
# client running from it (a sleep, not one of the test's jobs) whose entry
# in the process directory ends in " (deleted)"; it is watched from then on.
if [ -s "$tmp/start-on-rm-prog" ]; then
  d=\$(cat "$tmp/start-on-rm-prog")
  for a in "\$@"; do
    [ "\$a" = "\$d" ] || continue
    rm_pid=\$( (sleep 351 > /dev/null 2>&1 & echo \$!) )
    mkdir -p "$tmp/proc/\$rm_pid"; ln -s "\$d/tailscale (deleted)" "$tmp/proc/\$rm_pid/exe"
    echo "\$rm_pid" > "$tmp/watch-pid"; echo "\$rm_pid" > "$tmp/rm-pid"; : > "$tmp/start-on-rm-prog"
    break
  done
fi
for a in "\$@"; do
  case "\$a" in *tailscale.state*)
    # A page's "tailscale on" between the reset's check and this removal.
    [ -e "$tmp/start-on-rm" ] && echo active > "$tmp/active.link705-tailscaled"
    [ -f "\$a" ] || continue
    if grep -a -q secret "\$a"; then echo "rm-saw secret \$a"; else echo "rm-saw gone \$a"; fi >> "$tmp/calls" ;;
  esac
done
exec /bin/rm "\$@"
EOT
printf '#!/bin/sh\necho "chown $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/chown"
printf '#!/bin/sh\necho "sync $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/sync"
# flock: descriptor 7 (the helper's own lock) is taken while $tmp/busy exists.
cat > "$tmp/bin/flock" <<EOT
#!/bin/sh
echo "flock \$*" >> "$tmp/calls"
case "\$*" in *" 7") [ -e "$tmp/busy" ] && exit 1 ;; esac
exit 0
EOT
cat > "$tmp/bin/mount" <<EOT
#!/bin/sh
echo "mount \$*" >> "$tmp/calls"
case "\$*" in *remount,rw*) echo rw > "$tmp/opts" ;; *remount,ro*) echo ro > "$tmp/opts" ;; esac
# While $tmp/watch-pid exists (Task 19), the close notes whether that process
# still ran: "close: program alive|gone".
case "\$*" in *remount,ro*) [ -e "$tmp/watch-pid" ] && { if kill -0 "\$(cat "$tmp/watch-pid")" 2>/dev/null; then echo "close: program alive"; else echo "close: program gone"; fi >> "$tmp/calls"; } ;; esac
exit 0
EOT
printf '#!/bin/sh\ncat "%s/opts"\n' "$tmp" > "$tmp/bin/findmnt"
cat > "$tmp/bin/df" <<EOT
#!/bin/sh
echo "df \$*" >> "$tmp/calls"
echo "Filesystem 1M-blocks Used Available Capacity Mounted"
echo "/dev/x 30000 100 \$(cat "$tmp/free" 2>/dev/null || echo 2000) 1% /"
EOT
# curl serves $www/<path> for https://pkgs.tailscale.com/<path> (the JSON
# from $www/stable/index.json); 404 for anything else. -fsSIL answers with the
# file's length. Fails for everything while $tmp/offline exists, for the JSON
# while $tmp/json-fails does. The archive download notes the card's state and
# the size file, and sleeps while $tmp/dl-sleeps exists.
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
echo "curl \$*" >> "$tmp/calls"
[ -e "$tmp/offline" ] && exit 6
head=no; out=""; url=""
while [ \$# -gt 0 ]; do [ "\$1" = -fsSIL ] && head=yes; [ "\$1" = -o ] && out=\$2; url=\$1; shift; done
path=\${url#https://pkgs.tailscale.com/}
[ "\$path" != "\$url" ] || exit 22
case "\$path" in 'stable/?mode=json') [ -e "$tmp/json-fails" ] && exit 22; path=stable/index.json ;; esac
f="$www/\$path"
[ -f "\$f" ] || { echo "curl: (22) 404" >&2; exit 22; }
if [ "\$head" = yes ]; then printf 'HTTP/2 200\r\nContent-Length: %s\r\n\r\n' "\$(wc -c < "\$f" | tr -d ' ')"; exit 0; fi
case "\$path" in *.tgz)
  cat "$tmp/opts" > "$tmp/at-download"
  cat "$run_dir/tailscale-fetch.size" > "$tmp/size-at-download" 2>/dev/null
  [ -e "$tmp/dl-sleeps" ] && { echo started > "$tmp/dl-started"; exec sleep 309; } ;;
esac
if [ -n "\$out" ]; then cp "\$f" "\$out"; else cat "\$f"; fi
EOT
# ip prints $tmp/ip-out (nothing without it), as "ip -4 -o addr show dev
# tailscale0" would; sysctl only notes its call.
printf '#!/bin/sh\necho "ip $*" >> "%s/calls"\ncat "%s/ip-out" 2>/dev/null\nexit 0\n' "$tmp" "$tmp" > "$tmp/bin/ip"
printf '#!/bin/sh\necho "sysctl $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/sysctl"
# mktemp fails for sshd's answer while $tmp/mktemp-fails exists.
real_mktemp=$(command -v mktemp)
printf '#!/bin/sh\ncase "$*" in *tailscale-sshd*) [ -e "%s/mktemp-fails" ] && exit 1 ;; esac\nexec "%s" "$@"\n' "$tmp" "$real_mktemp" > "$tmp/bin/mktemp"
# make_nft: nft notes its arguments and keeps the table it loaded in
# $tmp/nft-table (the file it was given). list table inet link705_tailscale
# prints that table as nft does, with the address of the file's rule;
# delete table removes it. Every call fails while $tmp/nft-fails exists and
# hangs while $tmp/nft-hangs does; -f fails while $tmp/nft-load-fails does,
# delete while $tmp/nft-delete-fails does. list is ended by a signal (a
# doubt: no answer) while $tmp/nft-list-killed exists, and once, the first
# time, while $tmp/nft-list-killed-once does. no_nft takes it away.
# SSH's table (Task 15) is kept apart, in $tmp/nft-ssh-table: -f of a file
# that makes inet link705_ssh keeps it there; -n list table inet link705_ssh
# prints it as nft does (numbers for the ports), delete table removes it.
# Every call about SSH's table fails while $tmp/nft-ssh-fails exists and
# hangs while $tmp/nft-ssh-hangs does; its delete fails while
# $tmp/nft-ssh-delete-fails does. nft-load-fails is the first table's alone.
# The listing also prints $tmp/nft-ssh-extra, as it is, after the rules.
# The pages' table (Task 18) is there while $tmp/nft-web-table exists: list
# table inet link705_web prints it, delete table removes it, and fails while
# $tmp/nft-web-delete-fails exists.
# Tailscale's own leftovers (Task 22): list table ip|ip6 <name> prints
# $tmp/nft-other.<family>.<name> (no such table without it), and hangs (a
# real sleep) while $tmp/nft-other-hangs.<family>.<name> exists; delete
# table removes it.
make_nft() {
  cat > "$tmp/bin/nft" <<EOT
#!/bin/sh
echo "nft \$*" >> "$tmp/calls"
[ -e "$tmp/nft-hangs" ] && exec sleep 331
[ -e "$tmp/nft-fails" ] && { echo "Error: Could not process rule: Operation not permitted" >&2; exit 1; }
ssh=no
case "\$*" in
  *link705_ssh*) ssh=yes ;;
  "-f "*) grep -q 'table inet link705_ssh' "\$2" 2>/dev/null && ssh=yes ;;
esac
if [ "\$ssh" = yes ]; then
  [ -e "$tmp/nft-ssh-hangs" ] && exec sleep 333
  [ -e "$tmp/nft-ssh-fails" ] && { echo "Error: Could not process rule: Operation not permitted" >&2; exit 1; }
fi
case "\$*" in
  "-f "*)
    if [ "\$ssh" = yes ]; then cp "\$2" "$tmp/nft-ssh-table"; exit 0; fi
    [ -e "$tmp/nft-load-fails" ] && { echo "Error: syntax error" >&2; exit 1; }
    cp "\$2" "$tmp/nft-table" ;;
  "-n list table inet link705_ssh")
    [ -e "$tmp/nft-ssh-table" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    printf 'table inet link705_ssh {\n\tchain input {\n\t\ttype filter hook input priority filter; policy accept;\n'
    for p in \$(sed -n 's/.* tcp dport \([0-9]*\) drop\$/\1/p' "$tmp/nft-ssh-table"); do
      printf '\t\tiifname != { "lo", "tailscale0" } tcp dport %s drop\n' "\$p"
    done
    cat "$tmp/nft-ssh-extra" 2>/dev/null
    printf '\t}\n}\n' ;;
  "delete table inet link705_ssh")
    # While $tmp/watch-pid exists (Task 22, fix 1): whether that process still ran.
    [ -e "$tmp/watch-pid" ] && { if kill -0 "\$(cat "$tmp/watch-pid")" 2>/dev/null; then echo "nft-saw program alive"; else echo "nft-saw program gone"; fi >> "$tmp/calls"; }
    [ -e "$tmp/nft-ssh-delete-fails" ] && { echo "Error: Could not process rule: Device or resource busy" >&2; exit 1; }
    [ -e "$tmp/nft-ssh-table" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    rm -f "$tmp/nft-ssh-table" ;;
  "list table inet link705_tailscale")
    [ -e "$tmp/nft-list-killed" ] && kill -KILL \$\$
    [ -e "$tmp/nft-list-killed-once" ] && { rm -f "$tmp/nft-list-killed-once"; kill -KILL \$\$; }
    [ -e "$tmp/nft-table" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    a=\$(sed -n 's/.* ip daddr \([0-9.]*\) drop\$/\1/p' "$tmp/nft-table")
    printf 'table inet link705_tailscale {\n\tchain input {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname != { "lo", "tailscale0" } ip daddr %s drop\n\t}\n}\n' "\$a" ;;
  "delete table inet link705_tailscale")
    [ -e "$tmp/nft-delete-fails" ] && { echo "Error: Could not process rule: Device or resource busy" >&2; exit 1; }
    [ -e "$tmp/nft-table" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    rm -f "$tmp/nft-table" ;;
  "list table ip "*|"list table ip6 "*)
    [ -e "$tmp/nft-other-hangs.\$3.\$4" ] && exec "$real_sleep" 339
    [ -e "$tmp/nft-other.\$3.\$4" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    cat "$tmp/nft-other.\$3.\$4" ;;
  "delete table ip "*|"delete table ip6 "*)
    [ -e "$tmp/nft-other.\$3.\$4" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    rm -f "$tmp/nft-other.\$3.\$4" ;;
  "list table inet link705_web")
    [ -e "$tmp/nft-web-table" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    printf 'table inet link705_web {\n}\n' ;;
  "delete table inet link705_web")
    [ -e "$tmp/nft-web-delete-fails" ] && { echo "Error: Could not process rule: Device or resource busy" >&2; exit 1; }
    [ -e "$tmp/nft-web-table" ] || { echo "Error: No such file or directory" >&2; exit 1; }
    rm -f "$tmp/nft-web-table" ;;
  *) exit 1 ;;
esac
exit 0
EOT
  chmod 0755 "$tmp/bin/nft"
}
make_nft
# no_nft: no nft on the card, on any directory of PATH (nopath is PATH then).
no_nft() {
  local d IFS=:
  rm -f "$tmp/bin/nft"; nopath=""
  for d in $PATH; do [ -x "$d/nft" ] || nopath="${nopath:+$nopath:}$d"; done
}
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" LINK705_ROOT="$root" LINK705_RUN="$run_dir" LINK705_LIB="$tmp/lib"
# The helper looks for running programs in this process directory of the
# test's own (Task 19), never in the computer's.
export LINK705_PROC="$tmp/proc"

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -c1-64; }

# archive <version> [kind] [printed]: $www/stable/tailscale_<version>_arm64.tgz
# as Tailscale ships it (a top directory with tailscale, tailscaled and
# systemd/), and its .sha256 beside it. tailscaled prints <printed> (the
# version without it) and build details for --version. Kinds: good, link
# (tailscaled is a symbolic link), dotdot (a member ../evil), hangs (its
# --version never ends).
archive() {
  local v=$1 kind=${2:-good} said=${3-$1} d="$tmp/src/tailscale_$1_arm64" a="$www/stable/tailscale_$1_arm64.tgz"
  rm -rf "$tmp/src" && mkdir -p "$d/systemd" "$www/stable"
  printf '#!/bin/sh\necho tailscale\n' > "$d/tailscale"
  printf '#!/bin/sh\n[ "$1" = --version ] || exit 1\necho %s\necho "  tailscale commit: 0123abcd"\n' "$said" > "$d/tailscaled"
  echo "[Unit]" > "$d/systemd/tailscaled.service"
  chmod 0755 "$d/tailscale" "$d/tailscaled"
  case "$kind" in
    link) rm "$d/tailscaled"; ln -s /bin/sh "$d/tailscaled" ;;
    hangs) printf '#!/bin/sh\nexec sleep 311\n' > "$d/tailscaled" ;;
  esac
  if [ "$kind" = dotdot ]; then
    python3 -I - "$tmp/src" "tailscale_$1_arm64" "$a" <<'PY'
import os, sys, tarfile
src, top, out = sys.argv[1:]
with tarfile.open(out, "w:gz") as t:
    t.add(os.path.join(src, top), top)
    t.add(os.path.join(src, top, "tailscale"), top + "/../evil")
PY
  else
    (cd "$tmp/src" && tar -czf "$a" "tailscale_$1_arm64")
  fi
  sha "$a" > "$a.sha256"
}
latest_is() { mkdir -p "$www/stable"; printf '{"TarballsVersion":"%s","Tarballs":{"arm64":"tailscale_%s_arm64.tgz"}}\n' "$1" "$1" > "$www/stable/index.json"; }

reset() {
  rm -rf "$run_dir" "$root" "$www" "$tmp/calls" "$tmp"/active.* "$tmp/free" "$tmp/offline" "$tmp/json-fails" "$tmp/busy" \
    "$tmp/dl-sleeps" "$tmp/dl-started" "$tmp/at-download" "$tmp/size-at-download" "$tmp/restart-fails" \
    "$tmp/restart-fails-always" "$tmp/stop-fails"
  rm -f "$tmp/ip-out" "$tmp/sshd-fails" "$tmp/status.json" "$tmp/logout-hangs" "$tmp/logout-fails" "$tmp/set-fails" \
    "$tmp/sshd-T" "$tmp/status-hangs" "$tmp"/enabled.* "$tmp"/stop-fails.* "$tmp/mktemp-fails" "$tmp/sshd-hangs" \
    "$tmp/try-restart-fails" "$tmp/daemon-state" "$tmp/bin/shred" "$tmp/sshd-killed" "$tmp/start-on-rm"
  rm -f "$tmp/sshd-T-exits" "$tmp"/nft-* "$tmp"/sshd-C* "$tmp/listen.ssh.socket" "$tmp/show-fails" "$tmp/daemon-reload-fails"
  rm -f "$tmp"/hangs.* "$tmp/start-fails"
  rm -rf "$LINK705_PROC" "$tmp/watch-pid" "$tmp/start-on-rm-prog" "$tmp/rm-pid"; mkdir -p "$LINK705_PROC"
  make_nft
  : > "$tmp/calls"; echo ro > "$tmp/opts"
  # tailscale-watch (Task 6) notes its call; bridge-name-default is the real one.
  printf '#!/bin/sh\necho "tailscale-watch $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/lib/tailscale-watch"
  cp "$repo/deploy/bridge-name-default.sh" "$tmp/lib/bridge-name-default"
  chmod 0755 "$tmp/lib/tailscale-watch" "$tmp/lib/bridge-name-default"
  mkdir -p "$pins" "$root/var/lib"
  echo 1.106.5 > "$pins/tailscale.version"
  archive 1.106.5
  echo "$(cat "$www/stable/tailscale_1.106.5_arm64.tgz.sha256")  tailscale_1.106.5_arm64.tgz" > "$pins/tailscale.sha256"
  latest_is 1.106.5
}
# have <version>: that version installed and in use, as install leaves it.
have() {
  mkdir -p "$troot/tailscale_$1_arm64"
  printf '#!/bin/sh\necho %s\n' "$1" > "$troot/tailscale_$1_arm64/tailscaled"
  printf '#!/bin/sh\n' > "$troot/tailscale_$1_arm64/tailscale"
  chmod 0755 "$troot/tailscale_$1_arm64/"*
  ln -sfn "tailscale_$1_arm64" "$cur"
}
filterf="$root/etc/link705/tailscale-filter.nft"
# lock_text <address>, filter_text <address>: SSH's lock file and the
# filter's file, word for word as a join writes them.
lock_text() { printf '# Link-705: SSH on the Tailscale address only\nListenAddress %s\nMatch Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"\n    DenyUsers *\n' "$1"; }
filter_text() {
  printf '# Link-705: nothing reaches the Tailscale address from another network\ntable inet link705_tailscale\ndelete table inet link705_tailscale\ntable inet link705_tailscale {\n\tchain input {\n\t\ttype filter hook input priority 0; policy accept;\n\t\tiifname != { "tailscale0", "lo" } ip daddr %s drop\n\t}\n}\n' "$1"
}
# ssh_text <port...>: SSH's table (Task 15) for the ports, word for word.
ssh_text() {
  local p
  printf '# Link-705: SSH is reached through Tailscale only\ntable inet link705_ssh\ndelete table inet link705_ssh\ntable inet link705_ssh {\n\tchain input {\n\t\ttype filter hook input priority 0; policy accept;\n'
  for p in "$@"; do printf '\t\tiifname != { "tailscale0", "lo" } tcp dport %s drop\n' "$p"; done
  printf '\t}\n}\n'
}
# The two drop-ins that run "tailscale ssh-filter" before SSH starts, and
# dropin_text <section>, their text word for word.
svcd="$root/etc/systemd/system/ssh.service.d/10-link705-tailscale.conf"
sockd="$root/etc/systemd/system/ssh.socket.d/10-link705-tailscale.conf"
# Since Task 22 ssh.service's holds the condition ssh-may-run before the step;
# old_dropin_text <section> is the text an earlier build wrote.
dropin_text() {
  printf "# Link-705: on a card that has joined Tailscale, SSH starts only while Tailscale\n# is switched on, and only once the card's packet filter drops SSH from elsewhere.\n[%s]\n" "$1"
  [ "$1" != Service ] || printf 'ExecCondition=/usr/local/lib/link705/tailscale ssh-may-run\n'
  printf 'ExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n'
}
old_dropin_text() { printf "# Link-705: on a card that has joined Tailscale, SSH starts only once the\n# card's packet filter drops SSH that does not come through Tailscale.\n[%s]\nExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n" "$1"; }
dropins() {
  mkdir -p "$(dirname "$svcd")" "$(dirname "$sockd")"
  dropin_text Service > "$svcd"; dropin_text Socket > "$sockd"; chmod 0644 "$svcd" "$sockd"
}
dropprint() { local f; for f in "$svcd" "$sockd"; do echo "$f $(mode "$f") $(sha "$f" 2>/dev/null)"; done; }
# dropins_right: both drop-ins there, word for word, 644.
dropins_right() {
  [ "$(cat "$svcd" 2>/dev/null; echo x)" = "$(dropin_text Service; echo x)" ] && [ "$(mode "$svcd")" = 644 ] &&
    [ "$(cat "$sockd" 2>/dev/null; echo x)" = "$(dropin_text Socket; echo x)" ] && [ "$(mode "$sockd")" = 644 ]
}
# joined: the switch, the saved sign-in, SSH's lock and the filter (its file,
# and its table loaded), the two drop-ins and SSH's table for port 22, as a
# joined card has them.
joined() {
  mkdir -p "$(dirname "$switch")" "$(dirname "$sshlock")"
  echo on > "$switch"; chmod 0644 "$switch"
  echo "secret sign-in" > "$tstate"; chmod 0600 "$tstate"
  lock_text 100.101.102.103 > "$sshlock"; chmod 0644 "$sshlock"
  filter_text 100.101.102.103 > "$filterf"; chmod 0644 "$filterf"; cp "$filterf" "$tmp/nft-table"
  dropins; ssh_text 22 > "$tmp/nft-ssh-table"
}
# table_holds <address>: the fake's loaded table is the filter for the address.
table_holds() { [ -f "$tmp/nft-table" ] && [ "$(cat "$tmp/nft-table")" = "$(filter_text "$1")" ]; }
# ssh_holds <port...>: the fake's loaded SSH table is the one for the ports.
ssh_holds() { [ -f "$tmp/nft-ssh-table" ] && [ "$(cat "$tmp/nft-ssh-table"; echo x)" = "$(ssh_text "$@"; echo x)" ]; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
fingerprint() { local f; for f in "$switch" "$tstate" "$sshlock"; do echo "$f $(mode "$f") $(sha "$f")"; done; }
run() { bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
status_is() { [ "$(cat "$status" 2>/dev/null)" = "$1" ]; }
staging_empty() { [ -z "$(ls -A "$staging" 2>/dev/null)" ]; }
opt_empty() { [ -z "$(ls -A "$troot" 2>/dev/null)" ]; }
asked() { grep -q -F -- "$1" "$tmp/calls"; }
# card_back <case>: the card is read-only again, and was closed as often as opened.
card_back() {
  [ "$(cat "$tmp/opts")" = ro ] || fail "$1: the card was left writable"
  [ "$(grep -c 'remount,rw' "$tmp/calls")" -eq "$(grep -c 'remount,ro' "$tmp/calls")" ] || fail "$1: opened and closed unevenly: $(grep '^mount' "$tmp/calls" | tr '\n' '|')"
}
line_of() { grep -n -F -- "$1" "$tmp/calls" | head -1 | cut -d: -f1; }

# --- usage ---

for args in "" "bogus" "check extra" "install now" "on now" "off x" "connect x" "up x" "save x" "lock-ssh 1.2.3.4" \
  "filter x" "ssh-filter x" "ssh-may-run x" "restore x" "may-run x" "set-name x" "reset all"; do
  reset
  # shellcheck disable=SC2086
  bash "$script" $args >/dev/null 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "usage '$args': exit $rc"
  grep -q 'usage: tailscale check|start-install|install|on|off|connect|up|save|lock-ssh|filter|ssh-filter|ssh-may-run|restore|may-run|set-name|reset$' "$tmp/err" \
    || fail "usage '$args': said '$(cat "$tmp/err")'"
  [ ! -s "$tmp/calls" ] || fail "usage '$args': did something: $(cat "$tmp/calls")"
done
ok "usage names every verb; a wrong one, or a verb with an argument, is refused (exit 2) and does nothing"

# --- check ---

reset
run check; rc=$?
[ "$rc" -eq 0 ] || fail "check: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$tmp/out")" = 1.106.5 ] || fail "check: printed '$(cat "$tmp/out")'"
[ "$(cat "$latest")" = 1.106.5 ] || fail "check: file holds '$(cat "$latest")'"
[ "$(mode "$latest")" = 644 ] || fail "check: file mode $(mode "$latest")"
asked "$pkgs/?mode=json" || fail "check: did not ask $pkgs/?mode=json: $(cat "$tmp/calls")"
grep -q -E '^(mount|flock|systemctl)' "$tmp/calls" && fail "check: took a lock or opened the card"
ok "check: TarballsVersion from the JSON, printed and saved (0644); no lock, no card"

for body in '{"TarballsVersion":"1.2;rm"}' 'not JSON' '{"TarballsVersion":1.106}' '["1.106.5"]' \
  '{"TarballsVersion":"1.106.5\nx"}' '{"TarballsVersion":"1.106.5 "}' '{"Version":"1.106.5"}' ''; do
  reset; mkdir -p "$run_dir"; echo 1.100.0 > "$latest"
  printf '%s' "$body" > "$www/stable/index.json"
  run check; rc=$?
  [ "$rc" -eq 1 ] || fail "check '$body': exit $rc"
  [ -f "$latest" ] && [ ! -s "$latest" ] || fail "check '$body': file holds '$(cat "$latest")'"
  [ ! -s "$tmp/out" ] || fail "check '$body': printed '$(cat "$tmp/out")'"
done
reset; mkdir -p "$run_dir"; echo 1.100.0 > "$latest"; : > "$tmp/offline"
run check; rc=$?
[ "$rc" -eq 1 ] && [ ! -s "$latest" ] && [ ! -s "$tmp/out" ] || fail "check, curl fails: exit $rc, file '$(cat "$latest")'"
ok "check: a bad version, not JSON, no TarballsVersion, or curl failing: nothing printed, the file empty, exit 1"

# --- install ---

reset
run install; rc=$?
[ "$rc" -eq 0 ] || fail "install: exit $rc: $(cat "$tmp/err") status $(cat "$status")"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "install: current -> $(readlink "$cur")"
for p in tailscale tailscaled; do
  f="$troot/tailscale_1.106.5_arm64/$p"
  [ -f "$f" ] && [ ! -L "$f" ] && [ "$(mode "$f")" = 755 ] || fail "install: $p is not a plain file of mode 755"
  grep -q -x "chown root:root $troot/tailscale_1.106.5_arm64\(.new\)\{0,1\}/$p" "$tmp/calls" || fail "install: $p not given to root"
done
[ "$(ls "$troot/tailscale_1.106.5_arm64" | tr '\n' ' ')" = "tailscale tailscaled " ] || fail "install: more than the two programs: $(ls "$troot/tailscale_1.106.5_arm64")"
[ "$(ls -A "$troot" | tr '\n' ' ')" = "current tailscale_1.106.5_arm64 " ] || fail "install: /opt/tailscale holds $(ls -A "$troot")"
status_is done || fail "install: status '$(cat "$status")'"
asked ".sha256" && fail "install, tested version: a .sha256 was asked for"
asked "-o $staging/tailscale_1.106.5_arm64.tgz $pkgs/tailscale_1.106.5_arm64.tgz" || fail "install: the archive not downloaded into staging: $(grep '^curl' "$tmp/calls")"
[ "$(cat "$tmp/at-download")" = rw ] || fail "install: the card was not open for the download"
[ -n "$(cat "$tmp/size-at-download" 2>/dev/null)" ] || fail "install: no size file during the download"
[ ! -e "$run_dir/tailscale-fetch.size" ] || fail "install: the size file is left"
[ "$(cat "$latest")" = 1.106.5 ] || fail "install: tailscale-latest holds '$(cat "$latest")'"
staging_empty || fail "install: staging holds $(ls -A "$staging")"
card_back install
ok "install, tested version: current -> tailscale_1.106.5_arm64, two programs 755 root, done, the shipped checksum used, downloaded into staging with the card open"

reset; archive 1.107.0 good 1.107.0-t1234abcd; latest_is 1.107.0
run install || fail "install 1.107.0: exit $?: $(cat "$status")"
asked "$pkgs/tailscale_1.107.0_arm64.tgz.sha256" || fail "install 1.107.0: its .sha256 not asked for"
[ "$(readlink "$cur")" = tailscale_1.107.0_arm64 ] || fail "install 1.107.0: current -> $(readlink "$cur")"
status_is done || fail "install 1.107.0: status '$(cat "$status")'"
card_back "install 1.107.0"
reset; archive 1.107.0; latest_is 1.107.0; echo 0000000000000000000000000000000000000000000000000000000000000000 > "$www/stable/tailscale_1.107.0_arm64.tgz.sha256"
run install; [ $? -eq 1 ] && status_is "failed: the download did not match its checksum" || fail "install 1.107.0, wrong .sha256: status '$(cat "$status")'"
for bad in "$(sha "$www/stable/tailscale_1.107.0_arm64.tgz")  tailscale_1.107.0_arm64.tgz" "$(sha "$www/stable/tailscale_1.107.0_arm64.tgz" | cut -c1-63)" "<html>"; do
  reset; archive 1.107.0; latest_is 1.107.0; printf '%s\n' "$bad" > "$www/stable/tailscale_1.107.0_arm64.tgz.sha256"
  run install; rc=$?
  [ "$rc" -eq 1 ] && [ ! -e "$cur" ] && opt_empty || fail "install 1.107.0, .sha256 '$bad': exit $rc, installed anyway"
  card_back "install, .sha256 '$bad'"
done
ok "install, another version: its own .sha256 asked for and used; only 64 hex characters accepted; a version line with a suffix (-t...) is that version"

reset; echo "1111111111111111111111111111111111111111111111111111111111111111  tailscale_1.106.5_arm64.tgz" > "$pins/tailscale.sha256"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "checksum differs: exit $rc"
status_is "failed: the download did not match its checksum" || fail "checksum differs: status '$(cat "$status")'"
opt_empty || fail "checksum differs: /opt/tailscale holds $(ls -A "$troot")"
staging_empty || fail "checksum differs: staging holds $(ls -A "$staging")"
card_back "checksum differs"
ok "checksum differs: failed with that reason, nothing in /opt/tailscale, staging empty, card read-only"

for kind in link dotdot; do
  reset; archive 1.106.5 "$kind"
  echo "$(cat "$www/stable/tailscale_1.106.5_arm64.tgz.sha256")  tailscale_1.106.5_arm64.tgz" > "$pins/tailscale.sha256"
  run install; rc=$?
  [ "$rc" -eq 1 ] || fail "archive $kind: exit $rc"
  case "$(cat "$status")" in failed:*) ;; *) fail "archive $kind: status '$(cat "$status")'" ;; esac
  [ ! -e "$cur" ] && [ ! -L "$cur" ] && opt_empty || fail "archive $kind: something installed: $(ls -A "$troot")"
  [ ! -e "$root/var/lib/link705/evil" ] && [ ! -e "$staging/evil" ] || fail "archive $kind: a file outside the top directory was written"
  staging_empty || fail "archive $kind: staging holds $(ls -A "$staging")"
  card_back "archive $kind"
done
ok "an archive whose tailscaled is a link, or with a member ../: failed, nothing installed"

for said in 1.108.0 1.107.01 "" "x1.107.0"; do
  reset; have 1.106.5; archive 1.107.0 good "$said"; latest_is 1.107.0
  run install; rc=$?
  [ "$rc" -eq 1 ] || fail "tailscaled says '$said': exit $rc"
  [ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "tailscaled says '$said': current -> $(readlink "$cur")"
  [ ! -e "$troot/tailscale_1.107.0_arm64" ] && [ ! -e "$troot/tailscale_1.107.0_arm64.new" ] || fail "tailscaled says '$said': the new version left: $(ls -A "$troot")"
  [ -x "$troot/tailscale_1.106.5_arm64/tailscaled" ] || fail "tailscaled says '$said': the old version gone"
  card_back "tailscaled says '$said'"
done
ok "tailscaled --version names another version (or nothing): failed, current unchanged"

reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; echo active > "$tmp/active.link705-tailscaled"
run install || fail "update, active: exit $?: $(cat "$status")"
[ "$(readlink "$cur")" = tailscale_1.107.0_arm64 ] || fail "update, active: current -> $(readlink "$cur")"
[ ! -e "$troot/tailscale_1.106.5_arm64" ] || fail "update, active: the old directory is left"
r=$(line_of "systemctl restart link705-tailscaled"); d=$(line_of "rm -rf -- $troot/tailscale_1.106.5_arm64")
[ -n "$r" ] || fail "update, active: no restart asked for: $(cat "$tmp/calls")"
[ -n "$d" ] && [ "$r" -lt "$d" ] || fail "update, active: the old directory removed before the restart ($r, $d)"
asked "systemctl stop" && fail "update, active: a stop was asked for"
status_is done || fail "update, active: status '$(cat "$status")'"
card_back "update, active"
reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0
run install || fail "update, inactive: exit $?"
[ "$(readlink "$cur")" = tailscale_1.107.0_arm64 ] && [ ! -e "$troot/tailscale_1.106.5_arm64" ] || fail "update, inactive: $(ls -A "$troot")"
asked "systemctl restart" && fail "update, inactive: a restart was asked for"
card_back "update, inactive"
ok "update 1.106.5 -> 1.107.0: with tailscaled active it is restarted, then the old directory goes; inactive, no restart"

# Final review, I1: an install with the switch on starts tailscaled when it is not running.
reset; joined; rm -f "$sshlock"
run install || fail "install, switch on: exit $?: $(cat "$status")"
asked "systemctl start --no-block link705-tailscaled" || fail "install, switch on: tailscaled not started: $(grep '^systemctl' "$tmp/calls")"
s=$(line_of "systemctl start --no-block link705-tailscaled"); c=$(grep -n 'remount,ro' "$tmp/calls" | tail -1 | cut -d: -f1)
[ "$c" -lt "$s" ] || fail "install, switch on: started before the card was closed ($c, $s)"
asked "systemctl restart" && fail "install, switch on: a restart asked for"
reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; joined; echo active > "$tmp/active.link705-tailscaled"
run install || fail "update, switch on, active: exit $?"
asked "systemctl start" && fail "update, switch on, active: a start asked for besides the restart"
reset
run install || fail "install, switch off: exit $?"
asked "systemctl start" && fail "install, switch off: tailscaled started"
reset; echo 1111111111111111111111111111111111111111111111111111111111111111  tailscale_1.106.5_arm64.tgz > "$pins/tailscale.sha256"; joined
run install; [ $? -eq 1 ] || fail "install fails, switch on: exit"
asked "systemctl start" && fail "install fails, switch on: tailscaled started"
ok "a successful install with the switch on and tailscaled not running asks systemd to start it (not waited for, after the card is closed); not with the switch off, not when it was running, not after a failure"

reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; echo active > "$tmp/active.link705-tailscaled"
echo 2222222222222222222222222222222222222222222222222222222222222222 > "$www/stable/tailscale_1.107.0_arm64.tgz.sha256"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "update, bad checksum: exit $rc"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] && [ -x "$troot/tailscale_1.106.5_arm64/tailscaled" ] || fail "update, bad checksum: the old version not kept"
grep -q -E '^systemctl (stop|restart|start) link705-tailscaled' "$tmp/calls" && fail "update, bad checksum: tailscaled touched: $(grep '^systemctl' "$tmp/calls")"
card_back "update, bad checksum"
ok "update failing at the checksum: current still the old version, its directory there, no stop asked for"

reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/restart-fails"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "update, restart fails: exit $rc"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] && [ -x "$troot/tailscale_1.106.5_arm64/tailscaled" ] || fail "update, restart fails: current -> $(readlink "$cur")"
[ ! -e "$troot/tailscale_1.107.0_arm64" ] || fail "update, restart fails: the new version left"
[ "$(grep -c 'systemctl restart link705-tailscaled' "$tmp/calls")" -eq 2 ] || fail "update, restart fails: the old version not started again"
case "$(cat "$status")" in "failed: Tailscale 1.107.0 could not be installed"*"the card still has 1.106.5") ;; *) fail "update, restart fails: status '$(cat "$status")'" ;; esac
card_back "update, restart fails"
ok "update whose new tailscaled does not start: current back to the old version, started again, the new one removed"

reset; mkdir -p "$staging" "$troot/tailscale_1.107.0_arm64" "$troot/current.new"
head -c 5000 /dev/zero > "$staging/tailscale_1.107.0_arm64.tgz"; mkdir -p "$staging/unpack/x"
printf '#!/bin/sh\n' > "$troot/tailscale_1.107.0_arm64/tailscale"
run install || fail "leftovers: exit $?: $(cat "$status")"
[ "$(ls -A "$troot" | tr '\n' ' ')" = "current tailscale_1.106.5_arm64 " ] || fail "leftovers: /opt/tailscale holds $(ls -A "$troot")"
staging_empty || fail "leftovers: staging holds $(ls -A "$staging")"
card_back leftovers
ok "the leftovers of a broken run (staging full, a half directory not named by current) are cleared by the next install, which succeeds"

reset; echo 100 > "$tmp/free"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "no space: exit $rc"
status_is "failed: not enough space: 100 MB free, 150 MB needed" || fail "no space: status '$(cat "$status")'"
asked ".tgz" && fail "no space: something was downloaded"
card_back "no space"
ok "less than 150 MB free: failed with that reason, nothing downloaded"

reset; : > "$tmp/json-fails"
run install || fail "lookup fails: exit $?: $(cat "$status")"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "lookup fails: the tested version not installed"
[ -f "$latest" ] && [ ! -s "$latest" ] || fail "lookup fails: tailscale-latest holds '$(cat "$latest")'"
card_back "lookup fails"
reset; : > "$tmp/offline"
run install; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$cur" ] || fail "offline: exit $rc"
case "$(cat "$status")" in "failed: "*"is there internet?") ;; *) fail "offline: status '$(cat "$status")'" ;; esac
card_back offline
ok "the lookup failing with nothing installed: the tested version is installed when its archive answers; offline: failed, is there internet?"

reset; have 1.106.5
run install || fail "up to date: exit $?"
status_is done || fail "up to date: status '$(cat "$status")'"
asked ".tgz" && fail "up to date: downloaded"
asked "remount" && fail "up to date: the card was opened"
ok "up to date: done, nothing downloaded, the card not opened"

reset; : > "$tmp/dl-sleeps"
bash "$script" install >/dev/null 2>&1 &
bp=$!
for _ in $(seq 1 100); do [ -e "$tmp/dl-started" ] && break; sleep 0.1; done
[ -e "$tmp/dl-started" ] || fail "TERM: the download never started"
kill -TERM "$bp"; wait "$bp"; rc=$?
[ "$rc" -ne 0 ] || fail "TERM: exit 0"
status_is "failed: interrupted" || fail "TERM: status '$(cat "$status")'"
staging_empty || fail "TERM: staging holds $(ls -A "$staging")"
[ ! -e "$run_dir/tailscale-fetch.size" ] || fail "TERM: the size file is left"
[ ! -e "$cur" ] && opt_empty || fail "TERM: something installed"
card_back TERM
sleep 0.3; pgrep -f "sleep 309" >/dev/null && { pkill -f "sleep 309"; fail "TERM: curl still alive"; }
ok "TERM during the download: failed: interrupted, staging empty, card read-only, curl ended"

# --- fix round 1 ---

# I1: the new files reach the card before the renames that make them current.
reset
run install || fail "sync: exit $?"
n=$(sed -n "1,$(line_of 'remount,ro')p" "$tmp/calls" | grep -c '^sync')
[ "$n" -ge 3 ] || fail "sync: only $n sync before the card was closed (card_close's own is one)"
c=$(grep -n '^chown' "$tmp/calls" | tail -1 | cut -d: -f1); y=$(grep -n '^sync' "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$y" ] && [ "$c" -lt "$y" ] || fail "sync: the first sync comes before the programs are in place ($c, $y)"
ok "install syncs after the programs are in place and again after current is switched, before the card is closed"

# I1: a version in use whose tailscaled is empty is not up to date: installed again.
reset; have 1.106.5; : > "$troot/tailscale_1.106.5_arm64/tailscaled"; chmod 0755 "$troot/tailscale_1.106.5_arm64/tailscaled"
echo active > "$tmp/active.link705-tailscaled"
run install || fail "damaged in use: exit $?: $(cat "$status")"
status_is done || fail "damaged in use: status '$(cat "$status")'"
asked "$pkgs/tailscale_1.106.5_arm64.tgz" || fail "damaged in use: not downloaded again"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "damaged in use: current -> $(readlink "$cur")"
[ "$("$cur/tailscaled" --version | head -1)" = 1.106.5 ] || fail "damaged in use: tailscaled not replaced"
s=$(line_of "systemctl stop link705-tailscaled"); d=$(grep -n -x -F -- "rm -rf -- $troot/tailscale_1.106.5_arm64" "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$s" ] && [ -n "$d" ] && [ "$s" -lt "$d" ] || fail "damaged in use: the running unit not stopped before its directory went ($s, $d)"
asked "systemctl restart link705-tailscaled" || fail "damaged in use: not started again"
card_back "damaged in use"
ok "a version in use whose tailscaled is empty is not up to date: downloaded, checked and installed again (the unit stopped first, started after)"

# I2: up to date, with leftovers: cleared; without: the card not opened.
reset; have 1.106.5; mkdir -p "$troot/tailscale_1.100.0_arm64" "$staging/unpack/x"; echo x > "$staging/tailscale_1.107.0_arm64.tgz"
run install || fail "up to date, leftovers: exit $?"
[ "$(ls -A "$troot" | tr '\n' ' ')" = "current tailscale_1.106.5_arm64 " ] || fail "up to date, leftovers: /opt/tailscale holds $(ls -A "$troot")"
staging_empty || fail "up to date, leftovers: staging holds $(ls -A "$staging")"
status_is done || fail "up to date, leftovers: status '$(cat "$status")'"
asked ".tgz " && fail "up to date, leftovers: downloaded"
card_back "up to date, leftovers"
reset; have 1.106.5; mkdir -p "$staging"
run install || fail "up to date, no leftovers: exit $?"
asked remount && fail "up to date, no leftovers: the card was opened"
ok "up to date: leftovers of a broken run are cleared (the card opened for that only); none: the card is not opened"

# I3: no lookup with a usable version in use: nothing changed; never older.
reset; have 1.107.0; : > "$tmp/json-fails"; echo active > "$tmp/active.link705-tailscaled"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "no lookup, 1.107.0 in use: exit $rc"
status_is "failed: the latest version could not be looked up: is the card on a network with internet?" || fail "no lookup, 1.107.0 in use: status '$(cat "$status")'"
[ "$(readlink "$cur")" = tailscale_1.107.0_arm64 ] && [ -d "$troot/tailscale_1.107.0_arm64" ] || fail "no lookup, 1.107.0 in use: changed"
asked ".tgz" && fail "no lookup, 1.107.0 in use: downloaded"
asked remount && fail "no lookup, 1.107.0 in use: the card was opened"
grep -q -E '^systemctl (stop|restart|start) ' "$tmp/calls" && fail "no lookup, 1.107.0 in use: tailscaled touched"
reset; have 1.107.0; latest_is 1.106.5
run install || fail "older latest: exit $?"
status_is done || fail "older latest: status '$(cat "$status")'"
[ "$(readlink "$cur")" = tailscale_1.107.0_arm64 ] || fail "older latest: current -> $(readlink "$cur")"
asked ".tgz" && fail "older latest: downloaded"
ok "no lookup with a usable version in use: failed, nothing downloaded or changed; a latest older than the one in use is up to date"

# A broken current: refused with the factory reset named (the pages offer no
# removal), nothing downloaded, nothing on the card changed.
for how in garbage plain; do
  reset; have 1.106.5; latest_is 1.107.0; archive 1.107.0
  if [ "$how" = garbage ]; then ln -sfn not-a-version "$cur"; want="failed: $cur points at something that is not a version of Tailscale; only a factory reset puts this right"
  else rm -f "$cur"; mkdir -p "$cur"; want="failed: $cur is not a link; only a factory reset puts this right"; fi
  tree=$(cd "$root" && find opt var | LC_ALL=C sort; readlink "$cur")
  run install; rc=$?
  [ "$rc" -eq 1 ] || fail "broken current, $how: exit $rc"
  status_is "$want" || fail "broken current, $how: status '$(cat "$status")'"
  [ "$(cd "$root" && find opt var | LC_ALL=C sort; readlink "$cur")" = "$tree" ] || fail "broken current, $how: the card changed"
  asked ".tgz" && fail "broken current, $how: downloaded"
  asked remount && fail "broken current, $how: the card was opened"
done
ok "a current that names no version, or is not a link: install fails, the status says only a factory reset puts this right, nothing downloaded or changed"

# Minor 1: a tailscaled that hangs is cut off after the limit.
reset; have 1.106.5; archive 1.107.0 hangs; latest_is 1.107.0
export TAILSCALE_RUN_LIMIT=1
t0=$(date +%s); run install; rc=$?; t1=$(date +%s)
unset TAILSCALE_RUN_LIMIT
[ "$rc" -eq 1 ] || fail "hangs: exit $rc"
[ $((t1 - t0)) -lt 10 ] || fail "hangs: took $((t1 - t0)) s"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] && [ ! -e "$troot/tailscale_1.107.0_arm64" ] || fail "hangs: switched: $(ls -A "$troot")"
card_back hangs
sleep 0.3; pgrep -f "sleep 311" >/dev/null && { pkill -f "sleep 311"; fail "hangs: tailscaled still alive"; }
ok "a downloaded tailscaled whose --version hangs is ended after TAILSCALE_RUN_LIMIT seconds: failed, nothing switched, card closed"

# Minor 6: the old version does not start again either.
reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/restart-fails-always"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "both restarts fail: exit $rc"
[ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "both restarts fail: current -> $(readlink "$cur")"
s=$(grep -n -x 'systemctl stop link705-tailscaled' "$tmp/calls" | tail -1 | cut -d: -f1); d=$(grep -n -x -F -- "rm -rf -- $troot/tailscale_1.107.0_arm64" "$tmp/calls" | tail -1 | cut -d: -f1)
[ -n "$s" ] && [ -n "$d" ] && [ "$s" -lt "$d" ] || fail "both restarts fail: the new directory not removed after a stop ($s, $d)"
[ ! -e "$troot/tailscale_1.107.0_arm64" ] || fail "both restarts fail: the new directory left"
card_back "both restarts fail"
reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/restart-fails-always"; : > "$tmp/stop-fails"
run install; rc=$?
[ "$rc" -eq 1 ] || fail "both restarts and the stop fail: exit $rc"
[ -x "$troot/tailscale_1.107.0_arm64/tailscaled" ] || fail "both restarts and the stop fail: the new directory deleted under a unit still running"
case "$(cat "$status")" in *"is left on the card"*) ;; *) fail "both restarts and the stop fail: status '$(cat "$status")'" ;; esac
card_back "both restarts and the stop fail"
ok "the old version not starting again either: the unit is stopped before the new directory goes; if it cannot be stopped, the directory is left"

# --- the lock ---

for v in install start-install; do
  reset; have 1.106.5; archive 1.107.0; latest_is 1.107.0; mkdir -p "$run_dir"; echo done > "$status"; : > "$tmp/busy"
  run "$v"; rc=$?
  [ "$rc" -eq 2 ] || fail "lock held, $v: exit $rc"
  grep -q "another install or removal is in progress" "$tmp/err" || fail "lock held, $v: said '$(cat "$tmp/err")'"
  status_is done || fail "lock held, $v: status '$(cat "$status")'"
  grep -q -E '^(curl|mount|rm|systemctl (start|stop|restart))' "$tmp/calls" && fail "lock held, $v: did something: $(cat "$tmp/calls")"
  [ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "lock held, $v: current changed"
done
ok "install or start-install while another holds the lock: exit 2, another install or removal is in progress, nothing changed"

reset; mkdir -p "$run_dir"; echo downloading > "$status"; : > "$tmp/busy"
run install; [ $? -eq 2 ] || fail "lock held, downloading: not refused"
status_is "failed: another install or removal was in progress; try again" || fail "lock held, downloading: status '$(cat "$status")'"
ok "an install refused at the lock does not leave the 'downloading' that start-install wrote"

# --- no removal: remove and start-remove are unknown verbs ---

for v in remove start-remove; do
  reset; have 1.106.5; joined; mkdir -p "$staging/x" "$run_dir"; echo done > "$status"; echo active > "$tmp/active.link705-tailscaled"
  before=$(fingerprint); tree=$(cd "$root" && find opt var | LC_ALL=C sort)
  run "$v"; rc=$?
  [ "$rc" -eq 2 ] || fail "$v: exit $rc"
  grep -q -x 'usage: tailscale check|start-install|install|on|off|connect|up|save|lock-ssh|filter|ssh-filter|ssh-may-run|restore|may-run|set-name|reset' "$tmp/err" || fail "$v: said '$(cat "$tmp/err")'"
  [ ! -s "$tmp/calls" ] || fail "$v: did something: $(cat "$tmp/calls")"
  [ "$(cd "$root" && find opt var | LC_ALL=C sort)" = "$tree" ] || fail "$v: the program or staging changed"
  [ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "$v: current changed"
  status_is done || fail "$v: status '$(cat "$status")'"
  [ "$(fingerprint)" = "$before" ] || fail "$v: the switch, the sign-in or SSH's lock changed"
done
[ ! -e "$repo/deploy/link705-tailscale-remove.service" ] || fail "the removal unit is still in deploy/"
ok "remove and start-remove are refused as unknown verbs (usage, exit 2): nothing run, the program, the link, the status, the switch, the sign-in and SSH's lock as before; no removal unit"

# --- start-install ---

reset
run start-install || fail "start-install: exit $?: $(cat "$tmp/err")"
asked "systemctl start --no-block link705-tailscale-fetch.service" || fail "start-install: unit not started: $(cat "$tmp/calls")"
status_is downloading || fail "start-install: status '$(cat "$status")'"
asked curl && fail "start-install: downloaded itself"
ok "start-install: refusals first, then the unit started without waiting"

# --- units and pins ---

grep -q -x 'ExecStart=/usr/local/lib/link705/tailscale install' "$repo/deploy/link705-tailscale-fetch.service" || fail "fetch unit: ExecStart"
grep -q -x 'TimeoutStartSec=1800' "$repo/deploy/link705-tailscale-fetch.service" || fail "fetch unit: TimeoutStartSec"
grep -q -x 'WantedBy=.*' "$repo/deploy/link705-tailscale-fetch.service" && fail "the fetch unit is enabled at boot"
[ "$(cat "$repo/deploy/tailscale.version")" = 1.106.5 ] || fail "tailscale.version"
[ "$(cat "$repo/deploy/tailscale.sha256")" = "1b73d75f98f3cbc86783b6a8354e1c1935946b025703311cf3dee2ba473b0c14  tailscale_1.106.5_arm64.tgz" ] || fail "tailscale.sha256"
ok "the fetch unit runs install, has a start time limit and is not enabled; the pins name 1.106.5 and its checksum"

# ===== Task 5: the switch, the join, SSH's lock, the unit's steps, reset =====

netw="$root/etc/link705/tailscale.network"
sysfile="$root/etc/sysctl.d/90-link705-nonlocal-bind.conf"
mem="$root/run/link705-tailscale/tailscaled.state"
connected="$run_dir/tailscale-connected"
envf="$root/etc/link705/qft8-bridge.env"
want_lock=$(lock_text 100.101.102.103)
# addr <line...>: what ip prints for tailscale0, one line per address.
ipline() { printf '5: tailscale0    inet %s/32 scope global tailscale0\\       valid_lft forever preferred_lft forever\n' "$1"; }
addr() { local a; : > "$tmp/ip-out"; for a in "$@"; do ipline "$a" >> "$tmp/ip-out"; done; }
# with_sshd: an sshd program and its sshd_config.d. sshd -T fails while
# $tmp/sshd-fails exists; it answers $tmp/sshd-T when there is one, else, as
# a real sshd would, listenaddress <the lock file's address>:22. sshd -T -C
# <spec> answers $tmp/sshd-C.<addr of the spec> when there is one, else as
# a real sshd would: the -T answer, and "denyusers *" when the lock file has
# its DenyUsers line and addr is not in 100.64.0.0/10, 127.0.0.0/8 or ::1.
# -C hangs while $tmp/sshd-C-hangs exists, exits with the number in
# $tmp/sshd-C-exits while that exists, and is not known (usage, exit 1)
# while $tmp/sshd-C-unknown does. sshd -T without -C exits with the number
# in $tmp/sshd-T-exits while that exists (1: no host key, as a real one says).
# As Debian's sshd does, -T refuses (255) unless the privilege separation
# directory $root/run/sshd is there.
with_sshd() {
  mkdir -p "$root/usr/sbin" "$(dirname "$sshlock")"
  cat > "$root/usr/sbin/sshd" <<EOT
#!/bin/sh
echo "sshd \$*" >> "$tmp/calls"
[ -e "$tmp/sshd-fails" ] && exit 255
[ "\$1" = -T ] || exit 0
[ -d "$root/run/sshd" ] || { echo "Missing privilege separation directory: /run/sshd" >&2; exit 255; }
[ -e "$tmp/sshd-hangs" ] && exec sleep 321
[ -e "$tmp/sshd-killed" ] && kill -KILL \$\$
if [ "\$2" = -C ]; then
  [ -e "$tmp/sshd-C-unknown" ] && { echo "sshd: illegal option -- C" >&2; exit 1; }
  [ -e "$tmp/sshd-C-hangs" ] && exec sleep 327
  [ -e "$tmp/sshd-C-exits" ] && exit "\$(cat "$tmp/sshd-C-exits")"
  addr=\$(printf '%s\n' "\$3" | tr ',' '\n' | sed -n 's/^addr=//p')
  if [ -e "$tmp/sshd-C.\$addr" ]; then cat "$tmp/sshd-C.\$addr"; exit 0; fi
  sed -n 's/^ListenAddress \(.*\)/listenaddress \1:22/p' "$sshlock" 2>/dev/null
  echo "port 22"
  case "\$addr" in
    100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*|127.*|::1) ;;
    *) grep -q -x '    DenyUsers \*' "$sshlock" 2>/dev/null && echo "denyusers *" ;;
  esac
  exit 0
fi
[ -e "$tmp/sshd-T-exits" ] && { echo "sshd: no hostkeys available -- exiting." >&2; exit "\$(cat "$tmp/sshd-T-exits")"; }
if [ -e "$tmp/sshd-T" ]; then cat "$tmp/sshd-T"; exit 0; fi
sed -n 's/^ListenAddress \(.*\)/listenaddress \1:22/p' "$sshlock" 2>/dev/null
echo "port 22"
exit 0
EOT
  chmod 0755 "$root/usr/sbin/sshd"
}
# cli: Tailscale's own tailscale, in the version have made, notes its arguments;
# status prints $tmp/status.json; logout hangs or fails, set fails, on request.
# A first argument --socket=<path> is noted and passed over. A logout notes
# whether SSH's lock was still there ("logout, lock there|gone").
cli() {
  cat > "$cur/tailscale" <<EOT
#!/bin/sh
echo "tailscale \$*" >> "$tmp/calls"
case "\$1" in --socket=*) shift ;; esac
case "\$1" in
  status) [ -e "$tmp/status-hangs" ] && exec sleep 319; cat "$tmp/status.json" 2>/dev/null ;;
  logout) if [ -e "$sshlock" ]; then echo "logout, lock there"; else echo "logout, lock gone"; fi >> "$tmp/calls"
    [ -e "$tmp/logout-hangs" ] && exec sleep 313; [ -e "$tmp/logout-fails" ] && exit 1 ;;
  set) [ -e "$tmp/set-fails" ] && exit 1 ;;
esac
exit 0
EOT
  chmod 0755 "$cur/tailscale"
}
net() { mkdir -p "$run_dir"; echo "$1" > "$run_dir/net"; }
switch_on() { mkdir -p "$(dirname "$switch")"; echo on > "$switch"; }
# locked: joined, with the sysctl file too, as save leaves a card.
locked() { joined; mkdir -p "$(dirname "$sysfile")"; echo 'net.ipv4.ip_nonlocal_bind = 1' > "$sysfile"; chmod 0644 "$sysfile"; }
lockprint() { local f; for f in "$sshlock" "$sysfile"; do echo "$f $(mode "$f") $(sha "$f")"; done; }
# names_ssh: a call that is about SSH: sshd run, a sysctl, or systemctl naming ssh.
names_ssh() { grep -q -E '^(sshd|sysctl) ' "$tmp/calls" || grep '^systemctl' "$tmp/calls" | grep -q -i ssh; }
# no_ssh_touched <case>: no systemctl call stopped or restarted ssh.
no_ssh_touched() { grep -q -E '^systemctl (stop|try-restart|restart|start) ssh' "$tmp/calls" && fail "$1: ssh stopped or restarted: $(grep '^systemctl' "$tmp/calls")"; return 0; }
# memstate: tailscaled's state in memory, as a joined tailscaled has it.
memstate() { mkdir -p "$(dirname "$mem")"; printf 'secret state \001 bytes\n' > "$mem"; }
running_json() { printf '{"BackendState":"Running","CurrentTailnet":{"Name":"%s","MagicDNSSuffix":"example.ts.net"}}\n' "$1" > "$tmp/status.json"; }
# ready_to_save: switch on, Tailscale installed and joined in memory, address there, SSH on the card and running.
ready_to_save() { have 1.106.5; cli; with_sshd; switch_on; memstate; addr 100.101.102.103; running_json example.ts.net; echo active > "$tmp/active.ssh.service"; }

# --- on, off ---

reset; have 1.106.5
run on; rc=$?
[ "$rc" -eq 0 ] || fail "on: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$switch")" = on ] && [ "$(mode "$switch")" = 644 ] || fail "on: switch file '$(cat "$switch" 2>/dev/null)' mode $(mode "$switch")"
e=$(line_of "systemctl enable link705-tailscaled link705-tailscale-watch"); s=$(line_of "systemctl start --no-block link705-tailscaled link705-tailscale-watch"); c=$(line_of "remount,ro")
[ -n "$e" ] && [ -n "$s" ] && [ "$e" -lt "$s" ] || fail "on: not enabled, then started: $(cat "$tmp/calls")"
[ -n "$c" ] && [ "$c" -lt "$s" ] || fail "on: the card not closed before the start ($c, $s)"
card_back on
ok "on: the switch file says on (644); both units enabled with the card open, then started without waiting once it is closed"

reset; have 1.106.5; locked; echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.link705-tailscale-watch"; mkdir -p "$run_dir"; : > "$connected"
before=$(lockprint); st=$(sha "$tstate")
run off; rc=$?
[ "$rc" -eq 0 ] || fail "off: exit $rc: $(cat "$tmp/err")"
d=$(line_of "systemctl disable link705-tailscaled link705-tailscale-watch"); s=$(line_of "systemctl stop link705-tailscaled link705-tailscale-watch")
[ -n "$d" ] && [ -n "$s" ] && [ "$d" -lt "$s" ] || fail "off: not disabled, then stopped: $(cat "$tmp/calls")"
[ ! -e "$switch" ] || fail "off: the switch file is left"
[ ! -e "$connected" ] || fail "off: tailscale-connected is left"
# Since Task 22 the kernel's tables are taken out after the watcher's pass.
w=$(line_of "tailscale-watch once"); n=$(line_of "nft ")
[ -n "$w" ] && [ "$w" -gt "$s" ] && [ -n "$n" ] && [ "$n" -gt "$w" ] || fail "off: tailscale-watch once not after the stop and before the tables: $(cat "$tmp/calls")"
[ "$(sha "$tstate")" = "$st" ] && [ "$(mode "$tstate")" = 600 ] || fail "off: the sign-in copy changed"
[ "$(lockprint)" = "$before" ] || fail "off: SSH's lock changed"
[ -L "$cur" ] && [ -x "$troot/tailscale_1.106.5_arm64/tailscaled" ] || fail "off: /opt/tailscale touched"
names_ssh && fail "off: a call names ssh: $(cat "$tmp/calls")"
card_back off
reset; switch_on; rm -f "$tmp/lib/tailscale-watch"
run off || fail "off without tailscale-watch: exit $?: $(cat "$tmp/err")"
ok "off: disabled, switch file gone, stopped, tailscale-connected gone, tailscale-watch once after them; the sign-in, the program and SSH's lock untouched; no call names ssh; a missing tailscale-watch is no failure"

# --- connect ---

connect_refused() {
  run connect; rc=$?
  [ "$rc" -eq 2 ] || fail "connect, $1: exit $rc"
  [ -n "$(cat "$tmp/err")" ] || fail "connect, $1: refused without a word"
  asked "systemctl start" && fail "connect, $1: a unit was started: $(cat "$tmp/calls")"
  return 0
}
reset; have 1.106.5; switch_on; net client; joined
connect_refused "joined"
grep -q "this card has already joined a Tailscale network; a factory reset allows another" "$tmp/err" || fail "connect, joined: said '$(cat "$tmp/err")'"
reset; have 1.106.5; net client; connect_refused "switch off"
reset; switch_on; net client; connect_refused "not installed"
reset; have 1.106.5; switch_on; net ap; connect_refused "net ap"
reset; have 1.106.5; switch_on; connect_refused "no net file"
reset; have 1.106.5; switch_on; net client; echo active > "$tmp/active.link705-tailscale-up.service"; connect_refused "up unit active"
ok "connect refused (exit 2), no unit started: joined already (join once), switch off, not installed, net not client, a sign-in already running"

reset; have 1.106.5; switch_on; net client
run connect; rc=$?
[ "$rc" -eq 0 ] || fail "connect: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/out" ] || fail "connect: printed '$(cat "$tmp/out")'"
[ "$(grep '^systemctl start' "$tmp/calls")" = "systemctl start --no-block link705-tailscaled link705-tailscale-up.service" ] \
  || fail "connect: tailscaled and the sign-in not started in one call, without waiting: $(grep '^systemctl' "$tmp/calls")"
reset; have 1.106.5; switch_on; net client; echo active > "$tmp/active.link705-tailscaled"
run connect || fail "connect, tailscaled running: exit $?"
[ "$(grep '^systemctl start' "$tmp/calls")" = "systemctl start --no-block link705-tailscale-up.service" ] \
  || fail "connect, tailscaled running: $(grep '^systemctl' "$tmp/calls")"
grep -q -x 'After=link705-tailscaled.service' "$repo/deploy/link705-tailscale-up.service" || fail "connect: the sign-in unit is not ordered after tailscaled"
ok "connect: tailscaled (when not running) and link705-tailscale-up started in one call, not waited for; the sign-in unit is ordered after tailscaled; nothing printed"

# --- up ---

reset; have 1.106.5; cli
run up || fail "up: exit $?: $(cat "$tmp/err")"
grep -q -x -F "tailscale up --accept-dns=false --accept-routes=false --ssh=false --hostname=link705 --timeout=600s" "$tmp/calls" \
  || fail "up: tailscale's arguments: $(grep '^tailscale' "$tmp/calls")"
reset; have 1.106.5; cli; mkdir -p "$(dirname "$envf")"; printf 'QFT8_BRIDGE_NAME=old\nQFT8_TX_VOLUME=10\nQFT8_BRIDGE_NAME=shack-705\n' > "$envf"
run up || fail "up, a name set: exit $?"
grep -q -x -F "tailscale up --accept-dns=false --accept-routes=false --ssh=false --hostname=shack-705 --timeout=600s" "$tmp/calls" \
  || fail "up, a name set: $(grep '^tailscale' "$tmp/calls")"
reset; have 1.106.5; cli; mkdir -p "$(dirname "$envf")"; printf 'QFT8_BRIDGE_NAME=a b;--ssh\n' > "$envf"
run up || fail "up, a name that is no host name: exit $?"
grep -q -x -F "tailscale up --accept-dns=false --accept-routes=false --ssh=false --hostname=link705 --timeout=600s" "$tmp/calls" \
  || fail "up, a name that is no host name: $(grep '^tailscale' "$tmp/calls")"
reset; have 1.106.5; cli; joined
run up; [ $? -eq 2 ] || fail "up, joined: not refused"
grep -q '^tailscale' "$tmp/calls" && fail "up, joined: tailscale ran"
ok "up: exactly up --accept-dns=false --accept-routes=false --ssh=false --hostname=<name> --timeout=600s; the name set (last line), or link705; refused once joined"

# --- save ---

reset; ready_to_save
run save; rc=$?
[ "$rc" -eq 0 ] || fail "save: exit $rc: $(cat "$tmp/err")"
[ "$(mode "$tstate")" = 600 ] && [ "$(sha "$tstate")" = "$(sha "$mem")" ] || fail "save: the copy is not the same bytes, mode 600"
grep -q -E "^chown root:root $tstate\\.[A-Za-z0-9]{6}\$" "$tmp/calls" || fail "save: the copy not given to root"
[ "$(cat "$netw")" = example.ts.net ] && [ "$(mode "$netw")" = 644 ] || fail "save: tailscale.network holds '$(cat "$netw" 2>/dev/null)'"
[ "$(cat "$sshlock")" = "$want_lock" ] && [ "$(mode "$sshlock")" = 644 ] || fail "save: the lock file holds '$(cat "$sshlock" 2>/dev/null)'"
[ "$(cat "$sysfile")" = "net.ipv4.ip_nonlocal_bind = 1" ] && [ "$(mode "$sysfile")" = 644 ] || fail "save: the sysctl file holds '$(cat "$sysfile" 2>/dev/null)'"
asked "sysctl -w net.ipv4.ip_nonlocal_bind=1" || fail "save: no sysctl -w"
asked "sshd -T" || fail "save: sshd -T not run"
asked "systemctl try-restart ssh.service" || fail "save: ssh not restarted onto the address"
l=$(line_of "chown root:root $sshlock."); t=$(line_of "chown root:root $tstate.")
[ -n "$l" ] && [ -n "$t" ] && [ "$l" -lt "$t" ] || fail "save: the lock not written before the copy ($l, $t)"
card_back save
reset; ready_to_save; rm -f "$tmp/active.ssh.service"
run save || fail "save, ssh off: exit $?"
asked "try-restart ssh" && fail "save, ssh off: ssh restarted"
asked "systemctl start ssh" && fail "save, ssh off: ssh started"
[ "$(cat "$sshlock")" = "$want_lock" ] || fail "save, ssh off: no lock"
ok "save: copy 600 root, same bytes; tailscale.network example.ts.net; the lock and the sysctl file (644) written first; sysctl -w ...=1; try-restart ssh only when it runs; card closed"

# Final review, M1: the network's MagicDNS suffix, never CurrentTailnet.Name (an e-mail address for a personal account).
netname() { run save || fail "save, network $1: exit $?: $(cat "$tmp/err")"; [ -f "$tstate" ] || fail "save, network $1: not joined"; }
reset; ready_to_save; printf '{"BackendState":"Running","CurrentTailnet":{"Name":"someone@example.com","MagicDNSSuffix":"example.ts.net"}}\n' > "$tmp/status.json"
netname "e-mail"; [ "$(cat "$netw")" = example.ts.net ] || fail "save, network e-mail: tailscale.network holds '$(cat "$netw")'"
grep -q '@' "$netw" && fail "save, network e-mail: the address saved"
reset; ready_to_save; printf '{"BackendState":"Running","MagicDNSSuffix":"example.ts.net","CurrentTailnet":{"Name":"someone@example.com"}}\n' > "$tmp/status.json"
netname "top-level suffix"; [ "$(cat "$netw")" = example.ts.net ] || fail "save, network top-level suffix: '$(cat "$netw")'"
for st in '{"BackendState":"Running","CurrentTailnet":{"Name":"someone@example.com"}}' '{"BackendState":"Running"}' \
  '{"BackendState":"Running","CurrentTailnet":{"MagicDNSSuffix":"evil\u001b[31m.ts.net"}}' \
  '{"BackendState":"Running","CurrentTailnet":{"MagicDNSSuffix":"a b.ts.net"}}' \
  "{\"BackendState\":\"Running\",\"CurrentTailnet\":{\"MagicDNSSuffix\":\"$(printf 'x%.0s' $(seq 1 61)).net\"}}" \
  '{"BackendState":"Running","CurrentTailnet":{"MagicDNSSuffix":"-x.ts.net"}}' \
  '{"BackendState":"Running","CurrentTailnet":{"MagicDNSSuffix":5}}'; do
  reset; ready_to_save; printf '%s\n' "$st" > "$tmp/status.json"
  netname "'$st'"; [ -f "$netw" ] && [ ! -s "$netw" ] || fail "save, network '$st': tailscale.network '$(cat "$netw" 2>/dev/null)'"
done
ok "save: the network's name is its MagicDNS suffix (CurrentTailnet's, else the top-level one), only a well-formed DNS name of at most 64 characters, never Name; none: an empty file, and the join stands"

save_fails() {
  run save; rc=$?
  [ "$rc" -eq 1 ] || fail "save, $1: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$tstate" ] || fail "save, $1: tailscale.state left behind"
  ls "$root/etc/link705" 2>/dev/null | grep -q '^tailscale\.state' && fail "save, $1: a copy of the sign-in left: $(ls "$root/etc/link705")"
  [ ! -e "$netw" ] || fail "save, $1: tailscale.network left behind"
  card_back "save, $1"
}
reset; ready_to_save; rm -f "$tmp/ip-out"; save_fails "no address yet"
[ ! -e "$sshlock" ] || fail "save, no address yet: a lock file"
reset; ready_to_save; addr 100.101.102.103 100.101.102.104; save_fails "two addresses"
if [ "$(id -u)" != 0 ]; then
  reset; ready_to_save; chmod 0555 "$(dirname "$sshlock")"; save_fails "sshd_config.d read-only"; chmod 0755 "$(dirname "$sshlock")"
fi
ok "save: the lock cannot be written (no address yet, two addresses, the directory read-only): exit 1, no sign-in copy left"

# The copy of the sign-in that cannot be renamed into place: its temporary
# file is overwritten before it is removed (rm sees no secret in it).
printf '#!/bin/sh\ncase "$*" in *etc/link705/tailscale.state) [ -e "%s/mv-fails-state" ] && exit 1 ;; esac\nexec /bin/mv "$@"\n' "$tmp" > "$tmp/bin/mv"
chmod 0755 "$tmp/bin/mv"
reset; ready_to_save; : > "$tmp/mv-fails-state"
save_fails "the copy cannot be renamed"
grep -q "rm-saw gone $tstate\." "$tmp/calls" || fail "save, the copy cannot be renamed: its temporary file was not removed: $(grep rm-saw "$tmp/calls")"
grep -q "rm-saw secret" "$tmp/calls" && fail "save, the copy cannot be renamed: rm was given a temporary file that still held the sign-in"
rm -f "$tmp/bin/mv" "$tmp/mv-fails-state"
ok "save: a copy of the sign-in that cannot be renamed into place: exit 1, nothing left, its temporary file overwritten before it was removed"

reset; ready_to_save; rm -rf "$root/usr/sbin/sshd" "$root/etc/ssh"
run save || fail "save, no SSH on the card: exit $?: $(cat "$tmp/err")"
[ -f "$tstate" ] || fail "save, no SSH on the card: not joined"
[ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] || fail "save, no SSH on the card: something written"
[ ! -e "$svcd" ] && [ ! -e "$sockd" ] || fail "save, no SSH on the card: a drop-in written"
grep -q link705_ssh "$tmp/calls" && fail "save, no SSH on the card: SSH's table asked or loaded"
grep -q -i "no ssh" "$tmp/err" || fail "save, no SSH on the card: not said: '$(cat "$tmp/err")'"
reset; ready_to_save; : > "$tmp/sshd-fails"
run save; rc=$?
[ "$rc" -eq 1 ] || fail "save, sshd -T fails: exit $rc"
[ -f "$tstate" ] && [ "$(cat "$sshlock")" = "$want_lock" ] || fail "save, sshd -T fails: the join or the lock is gone"
asked "try-restart ssh" && fail "save, sshd -T fails: ssh restarted"
asked "systemctl stop ssh.service" || fail "save, sshd -T fails: a running ssh not stopped"
asked "systemctl stop ssh.service ssh.socket" && fail "save, sshd -T fails: ssh.socket stopped while it is off"
grep -q link705_ssh "$tmp/calls" && fail "save, sshd -T fails: SSH's table loaded: $(grep '^nft' "$tmp/calls")"
reset; ready_to_save; : > "$tmp/sshd-fails"; echo enabled > "$tmp/enabled.ssh.socket"
run save; rc=$?
[ "$rc" -eq 1 ] && [ -f "$tstate" ] || fail "save, sshd -T fails, ssh.socket on: exit $rc, or not joined"
asked "systemctl stop ssh.service ssh.socket" || fail "save, sshd -T fails, ssh.socket on: the socket not stopped: $(grep '^systemctl' "$tmp/calls")"
ok "save: no sshd and no sshd_config.d: joined, nothing locked, no drop-in, no SSH table, said; sshd -T failing: joined, the lock in place, ssh (and ssh.socket when on) stopped, no SSH table, exit 1"
# Task 12 review, Important: sshd -T exiting 1 (no host key) is sshd's
# verdict as 255 is: the join stands with ssh stopped, exit 1.
reset; ready_to_save; echo 1 > "$tmp/sshd-T-exits"
run save; rc=$?
[ "$rc" -eq 1 ] || fail "save, sshd -T exits 1: exit $rc: $(cat "$tmp/err")"
[ -f "$tstate" ] && [ "$(cat "$sshlock")" = "$want_lock" ] || fail "save, sshd -T exits 1: the join or the lock is not there"
asked "systemctl stop ssh.service" || fail "save, sshd -T exits 1: a running ssh not stopped"
asked "try-restart ssh" && fail "save, sshd -T exits 1: ssh restarted"
grep -q 'unbound variable' "$tmp/err" && fail "save, sshd -T exits 1: the helper died: $(cat "$tmp/err")"
card_back "save, sshd -T exits 1"
ok "save: sshd -T exiting 1 is sshd's verdict: joined, the lock in place, ssh stopped, exit 1"

reset; ready_to_save; joined; st=$(sha "$tstate")
run save; [ $? -eq 2 ] || fail "save, joined: not refused"
[ "$(sha "$tstate")" = "$st" ] || fail "save, joined: the copy overwritten"
asked remount && fail "save, joined: the card was opened"
reset; ready_to_save; rm "$switch"; run save; [ $? -eq 2 ] && [ ! -e "$tstate" ] || fail "save, switch off: not refused"
reset; ready_to_save; rm "$mem"; run save; [ $? -eq 2 ] && [ ! -e "$tstate" ] || fail "save, memory state missing: not refused"
reset; ready_to_save; : > "$mem"; run save; [ $? -eq 2 ] && [ ! -e "$tstate" ] || fail "save, memory state empty: not refused"
reset; ready_to_save; echo x > "$tmp/elsewhere"; rm "$mem"; ln -s "$tmp/elsewhere" "$mem"; run save; [ $? -eq 2 ] && [ ! -e "$tstate" ] || fail "save, memory state a link: not refused"
asked remount && fail "save, refused: the card was opened"
ok "save refused (exit 2), nothing written: tailscale.state already there (never overwritten), switch off, memory state missing, empty or a link"

# --- lock-ssh ---

# On a joined card SSH's table is loaded before the address is asked for
# (Task 15): sshd -T and nft run, but nothing is written and ssh is neither
# stopped nor restarted.
lock_refused() {
  run lock-ssh; rc=$?
  [ "$rc" -eq 2 ] || fail "lock-ssh, $1: exit $rc"
  [ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] || fail "lock-ssh, $1: something written"
  asked remount && fail "lock-ssh, $1: the card was opened"
  grep -q -E '^sysctl ' "$tmp/calls" && fail "lock-ssh, $1: sysctl run"
  grep -q -E '^systemctl (stop|try-restart|restart|start|daemon-reload)' "$tmp/calls" && fail "lock-ssh, $1: ssh touched: $(cat "$tmp/calls")"
  return 0
}
reset; with_sshd; addr 100.101.102.103; lock_refused "not joined"
names_ssh && fail "lock-ssh, not joined: sshd or systemctl asked: $(cat "$tmp/calls")"
reset; with_sshd; joined; rm "$sshlock"; addr 100.101.102.103 100.101.102.104; lock_refused "two addresses"
reset; with_sshd; joined; rm "$sshlock"; addr 192.168.1.5; lock_refused "192.168.1.5"
reset; with_sshd; joined; rm "$sshlock"; { ipline 100.64.0.1; echo "PermitRootLogin yes"; } > "$tmp/ip-out"; lock_refused "an address and a second line"
reset; with_sshd; joined; rm "$sshlock"; printf '100.64.0.1\nPermitRootLogin yes\n' > "$tmp/ip-out"; lock_refused "100.64.0.1, PermitRootLogin yes"
reset; with_sshd; joined; rm "$sshlock"; lock_refused "no address"
ok "lock-ssh refused (exit 2), nothing written: not joined, two addresses, 192.168.1.5, an address with another line, no address"

reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; before=$(lockprint)
run lock-ssh || fail "lock-ssh, same address: exit $?"
[ "$(lockprint)" = "$before" ] || fail "lock-ssh, same address: rewritten"
asked remount && fail "lock-ssh, same address: the card was opened"
asked "try-restart" && fail "lock-ssh, same address: ssh restarted"
reset; with_sshd; locked; addr 100.101.102.104; echo active > "$tmp/active.ssh.service"
run lock-ssh || fail "lock-ssh, new address: exit $?: $(cat "$tmp/err")"
[ "$(cat "$sshlock")" = "$(lock_text 100.101.102.104)" ] || fail "lock-ssh, new address: '$(cat "$sshlock")'"
asked "systemctl try-restart ssh.service" || fail "lock-ssh, new address: ssh not restarted"
card_back "lock-ssh, new address"
ok "lock-ssh: the same address again: no write, no restart; a new address: rewritten, try-restart ssh"

reset; with_sshd; locked; addr 100.101.102.104; echo active > "$tmp/active.ssh.service"; : > "$tmp/sshd-fails"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, sshd -T fails: exit $rc"
grep -q -x 'ListenAddress 100.101.102.104' "$sshlock" || fail "lock-ssh, sshd -T fails: the lock file is not there with the address"
[ -f "$sysfile" ] || fail "lock-ssh, sshd -T fails: the sysctl file is gone"
asked "try-restart" && fail "lock-ssh, sshd -T fails: ssh restarted"
asked "systemctl stop ssh.service" || fail "lock-ssh, sshd -T fails: a running ssh is left listening on its old addresses"
asked "systemctl start ssh" && fail "lock-ssh, sshd -T fails: ssh started"
grep -q -i "sshd" "$tmp/err" || fail "lock-ssh, sshd -T fails: not said"
card_back "lock-ssh, sshd -T fails"
reset; with_sshd; locked; addr 100.101.102.104; : > "$tmp/sshd-fails"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, sshd -T fails, ssh off: exit"
grep -q -E '^systemctl (start|stop|restart|try-restart) ssh' "$tmp/calls" && fail "lock-ssh, sshd -T fails, ssh off: ssh touched: $(cat "$tmp/calls")"
ok "lock-ssh: sshd -T failing: exit 1, the lock file left in place, ssh not restarted (a running one is stopped), nothing put back"
reset; with_sshd; locked; addr 100.101.102.104; echo active > "$tmp/active.ssh.service"; echo 1 > "$tmp/sshd-T-exits"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, sshd -T exits 1: exit $rc"
[ "$(cat "$sshlock")" = "$(lock_text 100.101.102.104)" ] || fail "lock-ssh, sshd -T exits 1: the lock is not there with the address"
asked "systemctl stop ssh.service" || fail "lock-ssh, sshd -T exits 1: a running ssh is left on its older configuration"
asked "try-restart" && fail "lock-ssh, sshd -T exits 1: ssh restarted"
grep -q 'unbound variable' "$tmp/err" && fail "lock-ssh, sshd -T exits 1: the helper died: $(cat "$tmp/err")"
card_back "lock-ssh, sshd -T exits 1"
ok "lock-ssh: sshd -T exiting 1: exit 1, the lock stays, a running ssh stopped"

# Task 15: sshd without sshd_config.d is filtered by SSH's table, with no
# lock file; the drop-ins are written.
reset; with_sshd; joined; rm -rf "$root/etc/ssh" "$root/etc/systemd" "$tmp/nft-ssh-table"; addr 100.101.102.103
run lock-ssh; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] || fail "lock-ssh, sshd without sshd_config.d: exit $rc, or a lock written: $(cat "$tmp/err")"
ssh_holds 22 || fail "lock-ssh, sshd without sshd_config.d: SSH's table not loaded"
dropins_right || fail "lock-ssh, sshd without sshd_config.d: the drop-ins not written"
grep -q "sshd_config.d.*SSH that does not come through Tailscale is dropped by the card's packet filter" "$tmp/err" || fail "lock-ssh, sshd without sshd_config.d: not said: '$(cat "$tmp/err")'"
card_back "lock-ssh, sshd without sshd_config.d"
reset; joined; rm -rf "$root/etc/ssh"; addr 100.101.102.103
run lock-ssh; [ $? -eq 0 ] && [ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] || fail "lock-ssh, no SSH on the card: exit or written"
ok "lock-ssh: sshd without sshd_config.d: exit 0, no lock file, the drop-ins written and SSH's table loaded, said; no sshd and no sshd_config.d: exit 0, nothing written"

# --- restore, may-run, set-name ---

reset; joined
run restore || fail "restore: exit $?"
[ "$(sha "$mem")" = "$(sha "$tstate")" ] && [ "$(mode "$mem")" = 600 ] || fail "restore: the memory copy is not the copy, mode 600"
reset
run restore; [ $? -eq 0 ] && [ ! -e "$mem" ] || fail "restore, no copy: exit or something made"
asked remount && fail "restore: the card was opened"
ok "restore: the copy into /run/link705-tailscale/tailscaled.state (600); with none: exit 0, nothing made; the card never opened"

reset; have 1.106.5; switch_on; net client
run may-run || fail "may-run, all true: exit $?"
reset; have 1.106.5; net client; run may-run; [ $? -eq 1 ] || fail "may-run, switch off"
reset; have 1.106.5; switch_on; echo off > "$switch"; net client; run may-run; [ $? -eq 1 ] || fail "may-run, switch says off"
reset; switch_on; net client; run may-run; [ $? -eq 1 ] || fail "may-run, not installed"
reset; have 1.106.5; chmod 0644 "$troot/tailscale_1.106.5_arm64/tailscaled"; switch_on; net client; run may-run; [ $? -eq 1 ] || fail "may-run, tailscaled not executable"
reset; have 1.106.5; switch_on; net ap; run may-run; [ $? -eq 1 ] || fail "may-run, net ap"
reset; have 1.106.5; switch_on; run may-run; [ $? -eq 1 ] || fail "may-run, no net file"
ok "may-run: 0 with the switch on, tailscaled executable and net client; 1 when any one is not"

reset; have 1.106.5; cli
run set-name || fail "set-name: exit $?"
grep -q -x -F "tailscale set --hostname=link705" "$tmp/calls" || fail "set-name: $(grep '^tailscale' "$tmp/calls")"
reset; have 1.106.5; cli; : > "$tmp/set-fails"
run set-name; [ $? -eq 0 ] || fail "set-name, set fails: not ignored"
[ -n "$(cat "$tmp/err")" ] || fail "set-name, set fails: not said"
reset; run set-name; [ $? -eq 0 ] || fail "set-name, not installed: not ignored"
ok "set-name: tailscale set --hostname=<name>; a failure is said and ignored"

# --- SSH's lock is removed by reset and by nothing else ---

# off takes the tables out of the kernel since Task 22 (its own tests below).
for v in on connect up save lock-ssh filter ssh-filter restore may-run set-name check install start-install; do
  reset; have 1.106.5; cli; with_sshd; locked; net client; memstate; addr 100.101.102.103; running_json example.ts.net
  echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.ssh.service"
  before=$(lockprint); fbefore="$(mode "$filterf") $(sha "$filterf")"; dbefore=$(dropprint)
  run "$v"
  [ "$(lockprint)" = "$before" ] || fail "$v: SSH's lock changed or went: $(ls -l "$sshlock" "$sysfile" 2>&1)"
  asked "ip_nonlocal_bind=0" && fail "$v: the kernel setting taken back"
  [ "$(mode "$filterf") $(sha "$filterf")" = "$fbefore" ] || fail "$v: the filter's file changed or went"
  [ "$(dropprint)" = "$dbefore" ] || fail "$v: a drop-in changed or went"
  asked "nft delete" && fail "$v: a table deleted"
  table_holds 100.101.102.103 || fail "$v: the filter's table is no longer loaded"
  ssh_holds 22 || fail "$v: SSH's table is no longer loaded"
done
ok "with the lock in place, every verb but reset and off leaves both lock files, the drop-ins and the filter's file byte for byte, never deletes a table and never sets ip_nonlocal_bind=0"

for v in off may-run restore; do
  reset; have 1.106.5; locked; echo off > "$switch"; before=$(lockprint)
  run "$v"
  [ "$(lockprint)" = "$before" ] || fail "$v (may-run false): SSH's lock changed"
  names_ssh && fail "$v: a call names ssh: $(cat "$tmp/calls")"
done
ok "off, a may-run that says no, restore: the lock file's bytes unchanged; no call names ssh"

# --- reset ---

reset; have 1.106.5; cli; with_sshd; locked; mkdir -p "$staging/x" "$run_dir"; echo example.ts.net > "$netw"; memstate
: > "$connected"; echo done > "$status"; echo 1.106.5 > "$latest"; echo 100 > "$run_dir/tailscale-fetch.size"
printf 'half\n' > "$tstate.Ab12Cd"
echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.ssh.service"
run reset; rc=$?
[ "$rc" -eq 0 ] || fail "reset: exit $rc: $(cat "$tmp/err")"
[ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] || fail "reset: SSH's lock left"
asked "sysctl -w net.ipv4.ip_nonlocal_bind=0" || fail "reset: no sysctl -w ...=0"
asked "systemctl try-restart ssh.service" || fail "reset: ssh not restarted"
asked "systemctl start ssh" && fail "reset: ssh started"
o=$(line_of "tailscale logout"); s=$(line_of "systemctl stop link705-tailscaled")
[ -n "$o" ] && [ -n "$s" ] && [ "$o" -lt "$s" ] || fail "reset: no logout before the stop ($o, $s): $(cat "$tmp/calls")"
grep -q -x "signed out of Tailscale" "$tmp/out" || fail "reset: printed '$(cat "$tmp/out")'"
for f in "$tstate" "$tstate.Ab12Cd" "$netw" "$switch" "$troot" "$staging" "$connected" "$status" "$latest" "$run_dir/tailscale-fetch.size" "$mem" "$filterf"; do
  [ ! -e "$f" ] && [ ! -L "$f" ] || fail "reset: $f left"
done
[ ! -e "$tmp/nft-table" ] || fail "reset: the filter's table left"
asked "systemctl disable link705-tailscaled link705-tailscale-watch" || fail "reset: units not disabled"
[ "$(tail -n 1 "$tmp/calls")" = "tailscale-watch once" ] || fail "reset: tailscale-watch once not last: $(cat "$tmp/calls")"
card_back reset
ok "reset: the lock files gone, sysctl -w ...=0, try-restart ssh; logout before the stop; sign-in, network, switch, program, staging and the /run files gone"

asked "systemctl stop link705-tailscale-up.service link705-tailscale-fetch.service" || fail "reset: the sign-in and the install units not stopped: $(grep '^systemctl stop' "$tmp/calls")"
grep -q -x "systemctl stop link705-tailscale-remove.service" "$tmp/calls" || fail "reset: the removal unit of an earlier build not stopped in a call of its own"
ok "reset: the sign-in and install units stopped; the removal unit of an earlier build stopped in a call of its own, so a card without it is reset as any other"

reset; have 1.106.5; echo active > "$tmp/active.link705-tailscale-remove.service"
run reset || fail "reset, an old removal unit running: exit $?: $(cat "$tmp/err")"
[ "$(cat "$tmp/active.link705-tailscale-remove.service")" = inactive ] || fail "reset, an old removal unit running: not stopped"
[ ! -e "$troot" ] || fail "reset, an old removal unit running: the program left"
ok "reset on a card of an earlier build whose removal unit runs: the unit stopped, the program gone"

reset; have 1.106.5; cli; locked; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/logout-hangs"
export TAILSCALE_LOGOUT_LIMIT=2
t0=$(date +%s); run reset; rc=$?; t1=$(date +%s)
unset TAILSCALE_LOGOUT_LIMIT
[ "$rc" -eq 0 ] || fail "reset, logout hangs: exit $rc: $(cat "$tmp/err")"
[ $((t1 - t0)) -lt 8 ] || fail "reset, logout hangs: took $((t1 - t0)) s"
grep -q -x "could not sign out: remove this card in Tailscale's console" "$tmp/out" || fail "reset, logout hangs: printed '$(cat "$tmp/out")'"
[ ! -e "$tstate" ] && [ ! -e "$troot" ] && [ ! -e "$sshlock" ] || fail "reset, logout hangs: not everything removed"
sleep 0.3; pgrep -f "sleep 313" >/dev/null && { pkill -f "sleep 313"; fail "reset, logout hangs: logout still alive"; }
card_back "reset, logout hangs"
grep -q 'TAILSCALE_LOGOUT_LIMIT:-10}' "$script" || fail "reset: the logout's limit is not 10 seconds by default"
reset; have 1.106.5; cli; locked
run reset || fail "reset, tailscaled not running: exit $?"
asked "tailscale logout" && fail "reset, tailscaled not running: logout tried"
grep -q -x "could not sign out: remove this card in Tailscale's console" "$tmp/out" || fail "reset, tailscaled not running: printed '$(cat "$tmp/out")'"
ok "reset: a logout that hangs is ended after its limit (10 s), the console line said, everything still removed; no tailscaled: no logout"

reset
run reset; rc=$?
[ "$rc" -eq 0 ] || fail "reset, nothing of Tailscale: exit $rc: $(cat "$tmp/err")"
card_back "reset, nothing of Tailscale"
ok "reset on a card with nothing of Tailscale: exit 0"

# ===== Final review, C2: the factory reset and the sign-in =====

sodir="$root/run/link705-tailscale-reset"
# daemon: tailscaled, in the version have made: --version and --cleanup as
# the real one; otherwise it notes its arguments, keeps a copy of the state
# file it was given, and runs until it is sent TERM, when it notes whether
# SSH's lock was still there ("tailscaled ended, lock there|gone").
daemon() {
  cat > "$cur/tailscaled" <<EOT
#!/bin/sh
echo "tailscaled \$*" >> "$tmp/calls"
case "\$1" in --version) echo 1.106.5; exit 0 ;; esac
if [ -n "\${TS_LOGS_DIR:-}" ] && [ ! -d "\$TS_LOGS_DIR" ]; then echo "tailscaled's logs: \$TS_LOGS_DIR is not a directory" >> "$tmp/calls"
else echo "tailscaled's logs: \${TS_LOGS_DIR:-the default place}" >> "$tmp/calls"; fi
case "\$1" in --cleanup) exit 0 ;; esac
for a in "\$@"; do case "\$a" in --state=*) cp "\${a#--state=}" "$tmp/daemon-state" ;; esac; done
trap 'if [ -e "$sshlock" ]; then l=there; else l=gone; fi; echo "tailscaled ended, lock \$l" >> "$tmp/calls"; exit 0' TERM
sleep 323 &
wait
EOT
  chmod 0755 "$cur/tailscaled"
}
# switched_off_joined: a joined card whose switch was turned off (tailscaled
# stopped), Tailscale installed, the card a Wi-Fi client, SSH running and locked.
switched_off_joined() {
  have 1.106.5; cli; daemon; with_sshd; locked; rm -f "$switch"; net client; running_json example.ts.net
  echo active > "$tmp/active.ssh.service"
}
no_daemon_left() { sleep 0.3; pgrep -f "sleep 323" >/dev/null && { pkill -f "sleep 323"; fail "$1: tailscaled still alive"; }; return 0; }

# Part 1: every copy of the sign-in is overwritten before it is removed.
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.link705-tailscaled"
printf 'secret half\n' > "$tstate.Ab12Cd"
run reset || fail "reset, overwrite: exit $?: $(cat "$tmp/err")"
# The saved sign-in is set aside (<file>.XXXXXX) before it is overwritten
# and removed (card-lib's remove_secret); a leftover is not renamed again.
grep -q -x -E "rm-saw gone $tstate\.[A-Za-z0-9]{6}" "$tmp/calls" || fail "reset, overwrite: the copy was not set aside and overwritten before rm: $(grep rm-saw "$tmp/calls")"
grep -q -x -F "rm-saw gone $tstate" "$tmp/calls" && fail "reset, overwrite: the copy was removed under its live name"
grep -q -x -F "rm-saw gone $tstate.Ab12Cd" "$tmp/calls" || fail "reset, overwrite: the leftover was not overwritten before rm: $(grep rm-saw "$tmp/calls")"
grep -q "rm-saw secret" "$tmp/calls" && fail "reset, overwrite: rm was given a copy that still held the sign-in"
[ ! -e "$tstate" ] && [ ! -e "$tstate.Ab12Cd" ] || fail "reset, overwrite: a copy left"
card_back "reset, overwrite"
reset; have 1.106.5; cli; locked
printf '#!/bin/sh\necho "shred $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/shred"; chmod 0755 "$tmp/bin/shred"
run reset || fail "reset, shred: exit $?: $(cat "$tmp/err")"
s=$(grep -n -E "^shred -n 1 -z -x -- $tstate\.[A-Za-z0-9]{6}\$" "$tmp/calls" | head -1 | cut -d: -f1); d=$(grep -n "^rm .*$tstate" "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$s" ] && [ -n "$d" ] && [ "$s" -lt "$d" ] || fail "reset, shred: shred not run on the copy before rm ($s, $d): $(cat "$tmp/calls")"
rm -f "$tmp/bin/shred"
if [ "$(id -u)" != 0 ]; then
  reset; have 1.106.5; cli; locked; chmod 0400 "$tstate"
  run reset; rc=$?
  [ "$rc" -eq 1 ] || fail "reset, copy not writable: exit $rc"
  [ ! -e "$tstate" ] || fail "reset, copy not writable: not removed"
  grep -q "could not be overwritten" "$tmp/err" || fail "reset, copy not writable: not said: '$(cat "$tmp/err")'"
  [ ! -e "$sshlock" ] || fail "reset, copy not writable: removed, yet SSH's lock kept"
  card_back "reset, copy not writable"
fi
ok "reset: the saved sign-in is set aside, then it and its leftovers are overwritten in place (shred when there is one) before rm; one that cannot be overwritten is still removed, said, exit 1"

# Part 2: switched off, installed, a Wi-Fi client: tailscaled for the sign-out alone.
reset; switched_off_joined
mkdir -p "$root/var/lib/tailscale"; echo "log key" > "$root/var/lib/tailscale/tailscaled.log.conf"; : > "$root/var/lib/tailscale/tailscaled.log1.txt"
run reset; rc=$?
[ "$rc" -eq 0 ] || fail "reset, switched off: exit $rc: $(cat "$tmp/err")"
# The reset's own tailscaled, and its --cleanup, run while the card is
# writable: their log files go to the reset's directory in /run, not to
# /var/lib/tailscale on the SD card (bench, 2026-12-13).
[ "$(grep -c -x "tailscaled's logs: $sodir" "$tmp/calls")" -eq 2 ] || fail "reset, switched off: tailscaled and its --cleanup were not told to keep their logs in $sodir: $(grep "logs:" "$tmp/calls")"
grep -q -x "tailscaled's logs: the default place" "$tmp/calls" && fail "reset, switched off: a tailscaled ran with its logs in the default place (the SD card)"
grep -q "^tailscaled's logs: .* is not a directory\$" "$tmp/calls" && fail "reset, switched off: a tailscaled was given a log directory that is not there (Tailscale then uses its default place): $(grep "^tailscaled's logs" "$tmp/calls")"
[ ! -e "$root/var/lib/tailscale" ] || fail "reset, switched off: /var/lib/tailscale left on the card: $(ls -A "$root/var/lib/tailscale")"
asked "tailscaled --state=$sodir/tailscaled.state --statedir=$sodir --socket=$sodir/tailscaled.sock" || fail "reset, switched off: tailscaled not started for the sign-out: $(cat "$tmp/calls")"
[ "$(cat "$tmp/daemon-state")" = "secret sign-in" ] || fail "reset, switched off: tailscaled was not given the saved sign-in"
asked "tailscale --socket=$sodir/tailscaled.sock logout" || fail "reset, switched off: no sign-out on its socket: $(grep '^tailscale' "$tmp/calls")"
grep -q -x "signed out of Tailscale" "$tmp/out" || fail "reset, switched off: printed '$(cat "$tmp/out")'"
o=$(line_of "tailscale --socket=$sodir/tailscaled.sock logout"); e=$(line_of "tailscaled ended"); c=$(line_of "tailscaled --cleanup")
[ -n "$e" ] && [ "$o" -lt "$e" ] || fail "reset, switched off: tailscaled not stopped after the sign-out ($o, $e)"
[ -n "$c" ] && [ "$e" -lt "$c" ] || fail "reset, switched off: no tailscaled --cleanup after its stop ($e, $c)"
no_daemon_left "reset, switched off"
[ ! -e "$sodir" ] || fail "reset, switched off: $sodir left: $(ls -A "$sodir")"
grep -q -E '^tailscale.* up( |$)' "$tmp/calls" && fail "reset, switched off: tailscale up run"
grep -q -E '^systemctl (start|enable|restart)' "$tmp/calls" && fail "reset, switched off: a unit started or enabled: $(grep '^systemctl' "$tmp/calls")"
asked "tailscale-bind" && fail "reset, switched off: the bridge asked"
grep -q -x "logout, lock there" "$tmp/calls" && grep -q -x "tailscaled ended, lock there" "$tmp/calls" || fail "reset, switched off: SSH's lock went before the sign-out or the stop: $(cat "$tmp/calls")"
[ ! -e "$tstate" ] && [ ! -e "$sshlock" ] && [ ! -e "$troot" ] || fail "reset, switched off: not everything removed"
card_back "reset, switched off"
ok "reset, switched off, installed, a Wi-Fi client: tailscaled started for the sign-out alone with the saved sign-in, signed out on its own socket, stopped and cleaned up after, while SSH's lock is there; no up, no unit started"

# /var/lib/tailscale, where a tailscaled started by hand on a writable card keeps
# its log key, its log files and (with Tailscale's own state directory) its
# state: every plain file overwritten before the directory goes.
tsvar="$root/var/lib/tailscale"
reset; have 1.106.5; cli; locked
mkdir -p "$tsvar/files"; echo "log key" > "$tsvar/tailscaled.log.conf"; echo "node key" > "$tsvar/tailscaled.state"; echo "names" > "$tsvar/files/tailscaled.log1.txt"
ln -s "$tmp/elsewhere" "$tsvar/a-link"; echo "not the card's" > "$tmp/elsewhere"
printf '#!/bin/sh\necho "shred $*" >> "%s/calls"\nexit 0\n' "$tmp" > "$tmp/bin/shred"; chmod 0755 "$tmp/bin/shred"
run reset || fail "reset, /var/lib/tailscale: exit $?: $(cat "$tmp/err")"
d=$(grep -n -x -F "rm -rf -- $tsvar" "$tmp/calls" | head -1 | cut -d: -f1)
for f in tailscaled.log.conf tailscaled.state files/tailscaled.log1.txt; do
  w=$(grep -n -x -F "shred -n 1 -z -x -- $tsvar/$f" "$tmp/calls" | head -1 | cut -d: -f1)
  [ -n "$w" ] && [ -n "$d" ] && [ "$w" -lt "$d" ] || fail "reset, /var/lib/tailscale: $f not overwritten before the directory was removed ($w, $d): $(grep -E '^(shred|rm) ' "$tmp/calls")"
done
grep -q -F "shred -n 1 -z -x -- $tmp/elsewhere" "$tmp/calls" && fail "reset, /var/lib/tailscale: a link was followed out of the directory"
[ "$(cat "$tmp/elsewhere")" = "not the card's" ] || fail "reset, /var/lib/tailscale: the file a link pointed at was touched"
[ ! -e "$tsvar" ] || fail "reset, /var/lib/tailscale: left: $(ls -A "$tsvar")"
rm -f "$tmp/bin/shred" "$tmp/elsewhere"
card_back "reset, /var/lib/tailscale"
if [ "$(id -u)" != 0 ]; then
  reset; have 1.106.5; cli; locked
  mkdir -p "$tsvar"; echo "log key" > "$tsvar/tailscaled.log.conf"; chmod 0500 "$root/var/lib"
  run reset; rc=$?
  chmod 0755 "$root/var/lib"
  [ "$rc" -eq 1 ] || fail "reset, /var/lib/tailscale cannot be removed: exit $rc"
  grep -q "Tailscale's log files on the card could not be removed" "$tmp/err" || fail "reset, /var/lib/tailscale cannot be removed: not said: '$(cat "$tmp/err")'"
  [ ! -e "$sshlock" ] || fail "reset, /var/lib/tailscale cannot be removed: SSH's lock kept"
  card_back "reset, /var/lib/tailscale cannot be removed"
  rm -rf "$tsvar"
fi
ok "reset: every plain file in /var/lib/tailscale is overwritten before the directory is removed, no link followed; one that cannot be removed is said, exit 1, the reset goes on"

reset; switched_off_joined; : > "$tmp/logout-hangs"
export TAILSCALE_LOGOUT_LIMIT=2
t0=$(date +%s); run reset; rc=$?; t1=$(date +%s)
unset TAILSCALE_LOGOUT_LIMIT
[ "$rc" -eq 0 ] || fail "reset, switched off, logout hangs: exit $rc: $(cat "$tmp/err")"
[ $((t1 - t0)) -lt 12 ] || fail "reset, switched off, logout hangs: took $((t1 - t0)) s"
grep -q -x "could not sign out: remove this card in Tailscale's console" "$tmp/out" || fail "reset, switched off, logout hangs: printed '$(cat "$tmp/out")'"
asked "tailscaled ended" || fail "reset, switched off, logout hangs: tailscaled not stopped"
no_daemon_left "reset, switched off, logout hangs"
sleep 0.3; pgrep -f "sleep 313" >/dev/null && { pkill -f "sleep 313"; fail "reset, switched off, logout hangs: logout still alive"; }
[ ! -e "$tstate" ] && [ ! -e "$sshlock" ] && [ ! -e "$troot" ] && [ ! -e "$sodir" ] || fail "reset, switched off, logout hangs: not everything removed"
card_back "reset, switched off, logout hangs"
reset; switched_off_joined; rm -f "$tmp/status.json"
export TAILSCALE_SIGNOUT_WAIT=1
t0=$(date +%s); run reset; rc=$?; t1=$(date +%s)
unset TAILSCALE_SIGNOUT_WAIT
[ "$rc" -eq 0 ] || fail "reset, switched off, no answer: exit $rc: $(cat "$tmp/err")"
[ $((t1 - t0)) -lt 10 ] || fail "reset, switched off, no answer: took $((t1 - t0)) s"
grep -q -x "could not sign out: remove this card in Tailscale's console" "$tmp/out" || fail "reset, switched off, no answer: printed '$(cat "$tmp/out")'"
asked "logout" && fail "reset, switched off, no answer: a logout was tried without an answer"
no_daemon_left "reset, switched off, no answer"
[ ! -e "$sodir" ] && [ ! -e "$tstate" ] || fail "reset, switched off, no answer: not everything removed"
grep -q 'TAILSCALE_SIGNOUT_WAIT:-8}' "$script" || fail "reset: the wait for tailscaled is not 8 seconds by default"
ok "reset, switched off: a sign-out that hangs is cut, a tailscaled that does not answer is not asked to sign out; either way the console line, tailscaled stopped, everything removed, exit 0"

for how in ap no-program no-copy; do
  reset; switched_off_joined
  case "$how" in
    ap) net ap ;;
    no-program) rm -rf "$troot" ;;
    no-copy) rm -f "$tstate" ;;
  esac
  run reset; rc=$?
  [ "$rc" -eq 0 ] || fail "reset, switched off, $how: exit $rc: $(cat "$tmp/err")"
  grep -q '^tailscaled ' "$tmp/calls" && fail "reset, switched off, $how: tailscaled started: $(grep '^tailscaled' "$tmp/calls")"
  asked "logout" && fail "reset, switched off, $how: a logout tried"
  if [ "$how" = no-copy ]; then
    [ ! -s "$tmp/out" ] || fail "reset, not joined: printed '$(cat "$tmp/out")'"
  else
    grep -q -x "could not sign out: remove this card in Tailscale's console" "$tmp/out" || fail "reset, switched off, $how: printed '$(cat "$tmp/out")'"
  fi
  [ ! -e "$sshlock" ] || fail "reset, switched off, $how: SSH's lock left"
done
ok "reset as Access Point, or without the program: tailscaled is not started, the console line said; a card that has not joined says nothing"

# Part 3: the order. The sign-out and tailscaled's stop come while SSH's lock is there.
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.ssh.service"
run reset || fail "reset, order of the stop: exit $?: $(cat "$tmp/err")"
grep -q -x "logout, lock there" "$tmp/calls" || fail "reset, order of the stop: SSH's lock went before the sign-out"
s=$(line_of "systemctl stop link705-tailscaled"); l=$(grep -n "^rm .*10-link705-listen" "$tmp/calls" | head -1 | cut -d: -f1); t=$(line_of "systemctl try-restart ssh.service")
[ -n "$s" ] && [ -n "$l" ] && [ "$s" -lt "$l" ] || fail "reset, order of the stop: SSH's lock removed before tailscaled was stopped ($s, $l)"
[ -n "$t" ] && [ "$s" -lt "$t" ] || fail "reset, order of the stop: ssh restarted onto every address while tailscaled ran ($s, $t)"
j=$(grep -n "^rm .*tailscale\.state" "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$j" ] && [ "$s" -lt "$j" ] || fail "reset, order of the stop: the saved sign-in removed before tailscaled was stopped ($s, $j)"
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/stop-fails.link705-tailscaled"
before=$(lockprint)
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, tailscaled cannot be stopped: exit $rc"
[ "$(lockprint)" = "$before" ] || fail "reset, tailscaled cannot be stopped: SSH's lock went while tailscaled holds the sign-in"
asked "ip_nonlocal_bind=0" && fail "reset, tailscaled cannot be stopped: the kernel setting taken back"
grep -q "SSH's lock to the Tailscale address is kept" "$tmp/err" || fail "reset, tailscaled cannot be stopped: not said: '$(cat "$tmp/err")'"
[ ! -e "$tstate" ] || fail "reset, tailscaled cannot be stopped: the saved sign-in kept"
card_back "reset, tailscaled cannot be stopped"
ok "reset: the sign-out, tailscaled's stop and the copy's removal come before SSH's lock is taken off; a tailscaled that cannot be stopped keeps the lock, said, exit 1"

# --- fix of Task 4's minor (b): a child that ignores TERM ---

reset; cat > "$tmp/bin/curl.real" < "$tmp/bin/curl"; chmod 0755 "$tmp/bin/curl.real"
cat > "$tmp/bin/curl" <<EOT
#!/bin/sh
case "\$*" in *.tgz*) echo started > "$tmp/dl-started"; trap '' TERM; exec sleep 317 ;; esac
exec "$tmp/bin/curl.real" "\$@"
EOT
chmod 0755 "$tmp/bin/curl"
bash "$script" install >/dev/null 2>&1 &
bp=$!
for _ in $(seq 1 100); do [ -e "$tmp/dl-started" ] && break; sleep 0.1; done
[ -e "$tmp/dl-started" ] || fail "TERM ignored: the download never started"
t0=$(date +%s); kill -TERM "$bp"; wait "$bp"; t1=$(date +%s)
mv "$tmp/bin/curl.real" "$tmp/bin/curl"
[ $((t1 - t0)) -lt 8 ] || fail "TERM ignored: the helper took $((t1 - t0)) s to end"
status_is "failed: interrupted" || fail "TERM ignored: status '$(cat "$status")'"
card_back "TERM ignored"
sleep 0.3; pgrep -f "sleep 317" >/dev/null && { pkill -f "sleep 317"; fail "TERM ignored: the download still alive"; }
ok "TERM during a download that ignores TERM: the download is killed after a short wait, failed: interrupted, card read-only"

# ===== Task 5, fix round 1 =====

reasonf="$run_dir/tailscale-join.reason"
R_WRITE="SSH's lock could not be written"
R_SSH="the card's packet filter could not be set up, so SSH from outside Tailscale cannot be kept out"
# R_OLD: a reason an older save left (one of the four).
R_OLD="SSH's configuration could not be checked"
# DROPPED: how each finding sshd's configuration cannot settle ends (Task 15).
DROPPED="SSH that does not come through Tailscale is dropped by the card's packet filter"
reason_is() { [ "$(cat "$reasonf" 2>/dev/null)" = "$1" ] && [ "$(mode "$reasonf")" = 644 ]; }

# Important 1: a save that finds the lock files there already still restarts SSH onto them, before the copy.
reset; ready_to_save; locked; rm "$tstate"
run save || fail "save, lock files there already: exit $?: $(cat "$tmp/err")"
r=$(line_of "systemctl try-restart ssh.service"); t=$(line_of "chown root:root $tstate.")
[ -n "$r" ] && [ -n "$t" ] && [ "$r" -lt "$t" ] || fail "save, lock files there already: no try-restart before the copy ($r, $t): $(cat "$tmp/calls")"
asked "sysctl -w net.ipv4.ip_nonlocal_bind=1" && asked "sshd -T" || fail "save, lock files there already: the short cut was taken"
ok "save with the lock files already right (a save cut short): sysctl, sshd -T and try-restart ssh all the same, before the copy"

# The join needs BackendState Running.
for st in '{"BackendState":"NeedsLogin"}' '{"BackendState":"Starting","CurrentTailnet":{"Name":"example.ts.net"}}' 'garbage{' hangs; do
  reset; ready_to_save
  if [ "$st" = hangs ]; then : > "$tmp/status-hangs"; else printf '%s\n' "$st" > "$tmp/status.json"; fi
  t0=$(date +%s); run save; rc=$?; t1=$(date +%s)
  [ "$rc" -eq 2 ] || fail "save, status '$st': exit $rc"
  [ ! -e "$tstate" ] && [ ! -e "$sshlock" ] && [ ! -e "$netw" ] || fail "save, status '$st': something written"
  asked remount && fail "save, status '$st': the card was opened"
  [ $((t1 - t0)) -lt 9 ] || fail "save, status '$st': took $((t1 - t0)) s"
done
sleep 0.3; pgrep -f "sleep 319" >/dev/null && { pkill -f "sleep 319"; fail "save, status hangs: tailscale status still alive"; }
ok "save refused (exit 2), nothing written, unless tailscale status says BackendState Running (NeedsLogin, Starting, garbage, a status that hangs)"

# ssh.socket on (Task 15): the join goes through, SSH's table holds the
# socket's ports too, nothing is stopped.
for how in enabled active unanswered; do
  reset; ready_to_save
  case "$how" in
    enabled) echo enabled > "$tmp/enabled.ssh.socket" ;;
    active) echo active > "$tmp/active.ssh.socket" ;;
    unanswered) : > "$tmp/enabled.ssh.socket" ;;
  esac
  printf '[::]:22 (Stream)\n0.0.0.0:8022 (Stream)\n/run/x.sock (Stream)\n' > "$tmp/listen.ssh.socket"
  run save; rc=$?
  [ "$rc" -eq 0 ] || fail "save, ssh.socket $how: exit $rc: $(cat "$tmp/err")"
  [ -f "$tstate" ] || fail "save, ssh.socket $how: not joined"
  ssh_holds 22 8022 || fail "save, ssh.socket $how: SSH's table '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
  asked "systemctl show -p Listen --value ssh.socket" || fail "save, ssh.socket $how: the socket's ports not asked"
  grep -q -E '^systemctl stop ssh' "$tmp/calls" && fail "save, ssh.socket $how: ssh stopped: $(grep '^systemctl' "$tmp/calls")"
  [ ! -e "$reasonf" ] || fail "save, ssh.socket $how: a reason '$(cat "$reasonf")'"
  grep -q "ssh.socket.*$DROPPED" "$tmp/err" || fail "save, ssh.socket $how: not said: '$(cat "$tmp/err")'"
  card_back "save, ssh.socket $how"
done
ok "save with ssh.socket enabled, active, or a systemctl that does not answer: joined, SSH's table holds sshd's ports and the socket's (not its UNIX socket), neither unit stopped, no reason, said"

# ssh.socket on in lock-ssh on a joined card: nothing stopped, exit 0.
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; echo enabled > "$tmp/enabled.ssh.socket"
printf '22 (Stream)\n' > "$tmp/listen.ssh.socket"; before=$(lockprint)
run lock-ssh; rc=$?
[ "$rc" -eq 0 ] || fail "lock-ssh, ssh.socket on: exit $rc: $(cat "$tmp/err")"
[ "$(lockprint)" = "$before" ] || fail "lock-ssh, ssh.socket on: the lock changed"
no_ssh_touched "lock-ssh, ssh.socket on"
ok "lock-ssh with ssh.socket on: the lock kept as usual, nothing stopped, exit 0"

# sshd -T names another listen address, or none (Task 15): the join goes
# through, said; ssh is not stopped.
for t in $'listenaddress 100.101.102.103:22\nlistenaddress 0.0.0.0:22' $'listenaddress [::]:22' 'port 22' $'listenaddress 100.101.102.1030:22' \
  $'ListenAddress 100.101.102.103:22\nListenAddress 0.0.0.0:22' $'ListenAddress 100.101.102.103:22\nLISTENADDRESS [::]:22'; do
  reset; ready_to_save; printf '%s\n' "$t" > "$tmp/sshd-T"
  run save; rc=$?
  [ "$rc" -eq 0 ] || fail "save, sshd -T '$t': exit $rc: $(cat "$tmp/err")"
  [ -f "$tstate" ] && [ -f "$netw" ] || fail "save, sshd -T '$t': not joined"
  [ "$(cat "$sshlock")" = "$want_lock" ] && [ -f "$sysfile" ] || fail "save, sshd -T '$t': the lock files are not there"
  ssh_holds 22 || fail "save, sshd -T '$t': SSH's table '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
  grep -q -E '^systemctl stop ssh' "$tmp/calls" && fail "save, sshd -T '$t': ssh stopped: $(cat "$tmp/calls")"
  [ ! -e "$reasonf" ] || fail "save, sshd -T '$t': a reason '$(cat "$reasonf")'"
  grep -q "another ListenAddress.*$DROPPED" "$tmp/err" || fail "save, sshd -T '$t': not said: '$(cat "$tmp/err")'"
  card_back "save, sshd -T '$t'"
done
reset; with_sshd; locked; addr 100.101.102.103; rm "$sshlock"; echo active > "$tmp/active.ssh.service"
printf 'listenaddress 100.101.102.103:22\nlistenaddress 192.168.1.5:22\n' > "$tmp/sshd-T"
run lock-ssh; rc=$?
[ "$rc" -eq 0 ] || fail "lock-ssh, another listen address: exit $rc: $(cat "$tmp/err")"
grep -q -x 'ListenAddress 100.101.102.103' "$sshlock" || fail "lock-ssh, another listen address: the lock not there"
grep -q -E '^systemctl stop ssh' "$tmp/calls" && fail "lock-ssh, another listen address: ssh stopped"
grep -q "another ListenAddress.*$DROPPED" "$tmp/err" || fail "lock-ssh, another listen address: not said: '$(cat "$tmp/err")'"
reset; ready_to_save; printf 'listenaddress 100.101.102.103:2222\n' > "$tmp/sshd-T"
run save || fail "save, the Tailscale address on another port: exit $?"
[ -f "$tstate" ] || fail "save, the Tailscale address on another port: not joined"
ssh_holds 2222 || fail "save, the Tailscale address on another port: SSH's table '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
grep -q "another ListenAddress" "$tmp/err" && fail "save, the Tailscale address on another port: taken for another address"
# Coordinator's ruling: sshd -T needs /run/sshd, which only ssh.service
# makes; the helper makes it (755, root) before sshd is asked.
reset; ready_to_save; rm -f "$tmp/active.ssh.service"
[ ! -e "$root/run/sshd" ] || fail "save, no /run/sshd: the test's card has one"
run save || fail "save, no /run/sshd: exit $?: $(cat "$tmp/err")"
[ -f "$tstate" ] || fail "save, no /run/sshd: not joined"
[ -d "$root/run/sshd" ] && [ "$(mode "$root/run/sshd")" = 755 ] || fail "save, no /run/sshd: the directory not made, 755"
asked "chown root:root $root/run/sshd" || fail "save, no /run/sshd: not given to root"
reset; with_sshd; locked; addr 100.101.102.104
run lock-ssh || fail "lock-ssh, no /run/sshd: exit $?: $(cat "$tmp/err")"
[ -d "$root/run/sshd" ] || fail "lock-ssh, no /run/sshd: the directory not made"
reset; ready_to_save; mkdir -p "$root/run"; echo x > "$root/run/sshd"
run save; rc=$?
[ "$rc" -eq 1 ] || fail "save, /run/sshd a file: exit $rc: $(cat "$tmp/err")"
asked "sshd -T" || fail "save, /run/sshd a file: sshd not asked"
grep -q "run/sshd" "$tmp/err" || fail "save, /run/sshd a file: not said: '$(cat "$tmp/err")'"
[ -f "$tstate" ] && asked "systemctl stop ssh.service" || fail "save, /run/sshd a file: not sshd's refusal path (joined, ssh stopped)"
[ "$(cat "$root/run/sshd")" = x ] || fail "save, /run/sshd a file: the file touched"
ok "sshd's privilege separation directory made (755, root) before sshd is asked; a file in its place is said, and sshd is asked all the same"
# Task 12 review, Minor 1: sshd 10.5p1 prints the keyword as ListenAddress.
for t in 'ListenAddress 100.101.102.103:22' 'listenaddress 100.101.102.103:22'; do
  reset; ready_to_save; printf '%s\nport 22\n' "$t" > "$tmp/sshd-T"
  run save || fail "save, sshd -T '$t': exit $?: $(cat "$tmp/err")"
  [ -f "$tstate" ] || fail "save, sshd -T '$t': not joined, reason '$(cat "$reasonf" 2>/dev/null)'"
  grep -q "another ListenAddress" "$tmp/err" && fail "save, sshd -T '$t': taken for another address"
done
ok "sshd -T with another listen address, or none: save joins, keeps the lock files, leaves ssh alone, says it (no reason); lock-ssh the same; only the address counts, not the port; the keyword in any case"

# The other reasons, and their removal by a join.
if [ "$(id -u)" != 0 ]; then
  reset; ready_to_save; chmod 0555 "$(dirname "$sshlock")"
  run save; rc=$?; chmod 0755 "$(dirname "$sshlock")"
  [ "$rc" -eq 1 ] && reason_is "$R_WRITE" || fail "save, lock not writable: reason '$(cat "$reasonf" 2>/dev/null)'"
fi
reset; ready_to_save; mkdir -p "$run_dir"; echo "$R_OLD" > "$reasonf"
run save || fail "save after a reason: exit $?"
[ ! -e "$reasonf" ] || fail "save after a reason: the reason left"
reset; ready_to_save; rm -f "$tmp/ip-out"; mkdir -p "$run_dir"
run save; [ $? -eq 1 ] && [ ! -e "$reasonf" ] || fail "save, no address: a reason written: '$(cat "$reasonf" 2>/dev/null)'"
grep -l -r '100\.101\|example' "$run_dir" 2>/dev/null | grep -q reason && fail "a reason holds something from outside"
ok "the reason a join was not made: the lock-not-written line; none for a missing address; a join removes it"

# Minor 1: reset removes the join (synced) before SSH's lock; a sign-in that cannot be removed keeps the lock.
reset; have 1.106.5; cli; with_sshd; locked; echo example.ts.net > "$netw"; mkdir -p "$run_dir"; echo "$R_OLD" > "$reasonf"
printf 'x\n' > "$sshlock.Zz9Yy8"; printf 'x\n' > "$sysfile.Qq7Ww6"
run reset || fail "reset, order: exit $?: $(cat "$tmp/err")"
j=$(grep -n "^rm .*tailscale\.state" "$tmp/calls" | head -1 | cut -d: -f1); l=$(grep -n "^rm .*10-link705-listen" "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$j" ] && [ -n "$l" ] && [ "$j" -lt "$l" ] || fail "reset, order: the lock removed before the sign-in ($j, $l): $(cat "$tmp/calls")"
y=$(sed -n "$j,${l}p" "$tmp/calls" | grep -c '^sync')
[ "$y" -ge 1 ] || fail "reset, order: no sync between the sign-in's removal and the lock's"
[ ! -e "$sshlock.Zz9Yy8" ] && [ ! -e "$sysfile.Qq7Ww6" ] || fail "reset: the lock files' leftovers not removed"
[ ! -e "$reasonf" ] || fail "reset: the join's reason left"
if [ "$(id -u)" != 0 ]; then
  reset; have 1.106.5; cli; locked; chmod 0555 "$root/etc/link705"; before=$(lockprint)
  run reset; rc=$?; chmod 0755 "$root/etc/link705"
  [ "$rc" -eq 1 ] || fail "reset, sign-in not removable: exit $rc"
  [ -f "$tstate" ] && [ "$(lockprint)" = "$before" ] || fail "reset, sign-in not removable: the lock went while the card is joined"
  asked "ip_nonlocal_bind=0" && fail "reset, sign-in not removable: the kernel setting taken back"
fi
ok "reset: the sign-in and the network's name removed and synced before SSH's lock; a sign-in that cannot be removed keeps the lock; leftovers and the reason gone"

# Minor 2: a stop of ssh that fails is said.
reset; with_sshd; locked; addr 100.101.102.104; echo active > "$tmp/active.ssh.service"; : > "$tmp/sshd-fails"; : > "$tmp/stop-fails.ssh.service"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, ssh cannot be stopped: exit"
grep -q "ssh.service is still running" "$tmp/err" || fail "lock-ssh, ssh cannot be stopped: not said: '$(cat "$tmp/err")'"
ok "a stop of ssh that leaves it running is said"

# Minor 3: reset leaves the program when the sign-in unit cannot be stopped.
reset; have 1.106.5; cli; locked; echo active > "$tmp/active.link705-tailscale-up.service"; : > "$tmp/stop-fails.link705-tailscale-up.service"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, sign-in unit running: exit $rc"
[ -x "$troot/tailscale_1.106.5_arm64/tailscale" ] || fail "reset, sign-in unit running: the program deleted under it"
grep -q "link705-tailscale-up.service is still running" "$tmp/err" || fail "reset, sign-in unit running: not said: '$(cat "$tmp/err")'"
[ ! -e "$tstate" ] && [ ! -e "$sshlock" ] || fail "reset, sign-in unit running: the rest not done"
card_back "reset, sign-in unit running"
ok "reset: a sign-in unit that cannot be stopped keeps the program on the card, said; the rest is done"

# Minor 8: children get neither lock descriptor.
[ "$(grep -c '6>&- 7>&- &' "$script")" -ge 2 ] || fail "run_child and run_limited do not close descriptor 6 for the child"
ok "run_child and run_limited close descriptors 6 and 7 for the child"

# Final review, M11: two copies that must stay the same.
pat() { grep -E '^ *(octet|ts|re)=' "$1" | sed 's/^ *//'; }
[ "$(pat "$script" | wc -l | tr -d ' ')" -eq 3 ] || fail "the address pattern in tailscale.sh is not three lines: $(pat "$script")"
[ "$(pat "$script")" = "$(pat "$repo/deploy/helpers/tailscale-bind.sh")" ] || fail "the address pattern differs between tailscale.sh and tailscale-bind.sh"
sh_why=$(grep -o 'why="[^"$]\{1,\}"' "$script" | sed 's/^why="//; s/"$//' | sort -u)
py_why=$(sed -n '/^JOIN_REASONS = (/,/^)/p' "$repo/deploy/helpers/card-state.py" | sed -n 's/^ *"\(.*\)",$/\1/p' | sort -u)
[ "$(printf '%s\n' "$sh_why" | wc -l | tr -d ' ')" -eq 4 ] || fail "tailscale.sh does not have four reason lines: $sh_why"
[ "$sh_why" = "$py_why" ] || fail "the reason lines differ: tailscale.sh: $sh_why; card-state.py: $py_why"
printf '%s\n' "$sh_why" | grep -q -x -F "$R_SSH" || fail "tailscale.sh has not the reason for SSH's table: $sh_why"
ok "the Tailscale address pattern is the same text in tailscale.sh and tailscale-bind.sh; the four reason lines (why=) are card-state's JOIN_REASONS"

# ===== Task 5, fix round 2 =====

R_CHECK="SSH's configuration could not be checked"

# Important: sshd not asked (no temp file for its answer) is a doubt: no join.
reset; ready_to_save; : > "$tmp/mktemp-fails"
run save; rc=$?
[ "$rc" -eq 1 ] || fail "save, sshd's answer has no file: exit $rc"
[ ! -e "$tstate" ] && [ ! -e "$netw" ] || fail "save, sshd's answer has no file: joined"
reason_is "$R_CHECK" || fail "save, sshd's answer has no file: reason '$(cat "$reasonf" 2>/dev/null)'"
card_back "save, sshd's answer has no file"
reset; with_sshd; locked; rm "$sysfile"; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; : > "$tmp/mktemp-fails"
before=$(sha "$sshlock")
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, sshd's answer has no file: exit $rc"
[ "$(sha "$sshlock")" = "$before" ] || fail "lock-ssh, sshd's answer has no file: the lock changed"
asked "systemctl stop ssh.service" || fail "lock-ssh, sshd's answer has no file: a running ssh not stopped"
asked "try-restart" && fail "lock-ssh, sshd's answer has no file: ssh restarted"
ok "sshd not asked (no file for its answer): save makes no copy, exit 1, says SSH's configuration could not be checked; lock-ssh keeps the lock and stops ssh"

reset; ready_to_save; : > "$tmp/sshd-hangs"
t0=$(date +%s); run save; rc=$?; t1=$(date +%s)
[ "$rc" -eq 1 ] || fail "save, sshd -T hangs: exit $rc"
[ ! -e "$tstate" ] || fail "save, sshd -T hangs: joined"
reason_is "$R_CHECK" || fail "save, sshd -T hangs: reason '$(cat "$reasonf" 2>/dev/null)'"
[ ! -e "$filterf" ] && [ ! -e "$sshlock" ] && [ ! -e "$svcd" ] && [ ! -e "$sockd" ] || fail "save, sshd -T hangs: something written"
asked "nft -f" && fail "save, sshd -T hangs: a table loaded: $(grep '^nft' "$tmp/calls")"
no_ssh_touched "save, sshd -T hangs"
asked remount && fail "save, sshd -T hangs: the card was opened"
[ $((t1 - t0)) -lt 20 ] || fail "save, sshd -T hangs: took $((t1 - t0)) s"
sleep 0.3; pgrep -f "sleep 321" >/dev/null && { pkill -f "sleep 321"; fail "save, sshd -T hangs: sshd still alive"; }
ok "an sshd -T that hangs is a doubt, not a verdict: ended after its limit, no join, the reason said, nothing written, no nft -f"

reset; ready_to_save; : > "$tmp/sshd-fails"; : > "$tmp/stop-fails.ssh.service"
run save; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$tstate" ] || fail "save, sshd -T fails and ssh cannot be stopped: joined (exit $rc)"
ok "sshd's configuration not valid, but ssh cannot be stopped: no join"

# Final review, ledger 117: an sshd -T ended by a signal is a doubt, not "not valid".
reset; ready_to_save; : > "$tmp/sshd-killed"
run save; rc=$?
[ "$rc" -eq 1 ] || fail "save, sshd -T killed: exit $rc"
[ ! -e "$tstate" ] && [ ! -e "$netw" ] || fail "save, sshd -T killed: joined, as if sshd had said its configuration is not valid"
reason_is "$R_CHECK" || fail "save, sshd -T killed: reason '$(cat "$reasonf" 2>/dev/null)'"
grep -q -E '^systemctl (stop|try-restart|restart) ssh' "$tmp/calls" && fail "save, sshd -T killed: ssh stopped or restarted: $(cat "$tmp/calls")"
card_back "save, sshd -T killed"
reset; with_sshd; locked; addr 100.101.102.103; rm "$sysfile"; echo active > "$tmp/active.ssh.service"; : > "$tmp/sshd-killed"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, sshd -T killed: exit $rc"
asked "systemctl stop ssh.service" || fail "lock-ssh, sshd -T killed: a running ssh not stopped on a joined card"
grep -q "sshd's configuration test failed" "$tmp/err" && fail "lock-ssh, sshd -T killed: taken for a verdict: '$(cat "$tmp/err")'"
grep -q "ended by a signal" "$tmp/err" || fail "lock-ssh, sshd -T killed: not said: '$(cat "$tmp/err")'"
reset; ready_to_save; : > "$tmp/sshd-fails"
run save; [ $? -eq 1 ] && [ -f "$tstate" ] || fail "save, sshd -T exits 255: no longer its verdict"
ok "an sshd -T ended by a signal is a doubt: save makes no copy and leaves ssh alone, lock-ssh stops ssh on a joined card; sshd's own 255 is still its verdict"

# Minor d: a try-restart that fails is followed by a stop, checked.
reset; ready_to_save; : > "$tmp/try-restart-fails"
run save; rc=$?
[ "$rc" -eq 1 ] || fail "save, try-restart fails: exit $rc"
asked "systemctl stop ssh.service" || fail "save, try-restart fails: ssh not stopped"
[ -f "$tstate" ] || fail "save, try-restart fails, ssh stopped: not joined"
grep -q "ssh.service was stopped" "$tmp/err" || fail "save, try-restart fails: not said: '$(cat "$tmp/err")'"
reset; ready_to_save; : > "$tmp/try-restart-fails"; : > "$tmp/stop-fails.ssh.service"
run save; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$tstate" ] || fail "save, try-restart and stop fail: joined (exit $rc)"
ok "a try-restart of ssh that fails: ssh stopped and checked (joined only when it is stopped), said"

# Minor b: a last line without a newline is read too.
reset; ready_to_save; printf 'listenaddress 100.101.102.103:22\nlistenaddress 0.0.0.0:2200' > "$tmp/sshd-T"
run save; rc=$?
[ "$rc" -eq 0 ] && [ -f "$tstate" ] || fail "save, a second listenaddress on a last line without a newline: exit $rc: $(cat "$tmp/err")"
ssh_holds 22 2200 || fail "save, a last line without a newline: its port not in SSH's table: '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
grep -q "another ListenAddress.*$DROPPED" "$tmp/err" || fail "save, a second listenaddress on a last line without a newline: not said"
reset; ready_to_save; printf 'listenaddress 100.101.102.103:22' > "$tmp/sshd-T"
run save || fail "save, the one listenaddress on a last line without a newline: exit $?"
grep -q "another ListenAddress" "$tmp/err" && fail "save, the one listenaddress on a last line without a newline: taken for another"
ok "sshd -T's last line without a newline is read: its port is in SSH's table, a second listenaddress there is said, the one right one is not"

# Minor e: every save that is under way removes an old reason first.
reset; ready_to_save; mkdir -p "$run_dir"; echo "$R_OLD" > "$reasonf"; echo '{"BackendState":"NeedsLogin"}' > "$tmp/status.json"
run save; [ $? -eq 2 ] || fail "save, old reason, not Running: not refused"
[ ! -e "$reasonf" ] || fail "save, old reason, not Running: the old reason left"
reset; ready_to_save; mkdir -p "$run_dir"; echo "$R_OLD" > "$reasonf"; rm -f "$tmp/ip-out"
run save; [ $? -eq 1 ] || fail "save, old reason, no address: exit"
[ ! -e "$reasonf" ] || fail "save, old reason, no address: the old reason left"
ok "an old reason is removed by every save that is under way; a new one is written only when this run has one"

# Minor a: TERM while tailscale status is asked: no temporary file, no child left.
reset; ready_to_save; : > "$tmp/status-hangs"
bash "$script" save >/dev/null 2>&1 &
bp=$!
for _ in $(seq 1 100); do pgrep -f "sleep 319" >/dev/null && break; sleep 0.1; done
pgrep -f "sleep 319" >/dev/null || fail "TERM during status: the ask never started"
kill -TERM "$bp"; wait "$bp"
sleep 0.3
pgrep -f "sleep 319" >/dev/null && { pkill -f "sleep 319"; fail "TERM during status: tailscale status still alive"; }
ls "$run_dir" | grep -q '^tailscale-status\.' && fail "TERM during status: a temporary file left: $(ls "$run_dir")"
ok "TERM while tailscale status is asked: the ask ended, its temporary file removed"

# The card is opened only to write: a cause that lasts opens it at most once.
remounts() { grep -c 'remount' "$tmp/calls"; }
for cause in noaddr notrunning check sshtable; do
  reset; ready_to_save
  case "$cause" in
    noaddr) rm -f "$tmp/ip-out" ;;
    notrunning) echo '{"BackendState":"Starting"}' > "$tmp/status.json" ;;
    check) : > "$tmp/mktemp-fails" ;;
    sshtable) : > "$tmp/nft-ssh-fails" ;;
  esac
  run save; first=$(remounts)
  : > "$tmp/calls"
  run save; rc=$?
  [ "$rc" -ne 0 ] && [ ! -e "$tstate" ] || fail "save twice, $cause: joined"
  [ "$(remounts)" -eq 0 ] || fail "save twice, $cause: the card opened again: $(grep mount "$tmp/calls" | tr '\n' '|')"
  [ "$first" -eq 0 ] || fail "save, $cause: the card opened although nothing is written"
done
reset; ready_to_save; locked; rm "$tstate"
run save || fail "save, lock files there already (card count): exit $?"
[ "$(grep -c 'remount,rw' "$tmp/calls")" -eq 1 ] || fail "save, lock files there already: the card opened for the lock too: $(grep mount "$tmp/calls" | tr '\n' '|')"
ok "save opens the card only to write: never for a cause known before (no address, not Running, sshd not asked, SSH's table not loaded); not for lock files already right"

# ===== Final re-review =====

# Minor 2: the reset's directory for its own tailscaled is removed only by the run that made it.
reset; have 1.106.5; cli; with_sshd; locked; mkdir -p "$sodir"; echo "secret sign-in" > "$sodir/tailscaled.state"
run off || fail "off during a reset's sign-out: exit $?: $(cat "$tmp/err")"
[ "$(cat "$sodir/tailscaled.state" 2>/dev/null)" = "secret sign-in" ] || fail "off during a reset's sign-out: the reset's directory removed from under its tailscaled"
ok "a verb that did not make the reset's directory for its own tailscaled leaves it alone"

# Minor 3 (c): a tailscaled started between the reset's check and the removal of the sign-in keeps SSH's lock.
reset; have 1.106.5; cli; with_sshd; locked; : > "$tmp/start-on-rm"; before=$(lockprint)
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, tailscaled started meanwhile: exit $rc"
[ "$(lockprint)" = "$before" ] || fail "reset, tailscaled started meanwhile: SSH's lock went while tailscaled may hold the sign-in"
asked "ip_nonlocal_bind=0" && fail "reset, tailscaled started meanwhile: the kernel setting taken back"
grep -q "SSH's lock to the Tailscale address is kept" "$tmp/err" || fail "reset, tailscaled started meanwhile: not said: '$(cat "$tmp/err")'"
card_back "reset, tailscaled started meanwhile"
ok "reset: a tailscaled that is running again just before SSH's lock comes off keeps the lock, said, exit 1"

# ===== Task 12: the filter (final review, C1) =====

R_FILTER="the card's packet filter could not be set up, so the Wi-Fi cannot be kept away from the Tailscale address"
run_nonft() { PATH="$nopath" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }

# save: the filter's file, then its table, then SSH's lock, then the copy.
reset; ready_to_save
run save || fail "save, the filter: exit $?: $(cat "$tmp/err")"
[ "$(cat "$filterf"; echo x)" = "$(filter_text 100.101.102.103; echo x)" ] || fail "save, the filter: the file holds '$(cat "$filterf" 2>/dev/null)'"
[ "$(mode "$filterf")" = 644 ] || fail "save, the filter: mode $(mode "$filterf")"
table_holds 100.101.102.103 || fail "save, the filter: the table is not loaded"
[ "$(cat "$sshlock"; echo x)" = "$(lock_text 100.101.102.103; echo x)" ] || fail "save, the filter: the lock holds '$(cat "$sshlock")'"
w=$(line_of "chown root:root $filterf."); f=$(line_of "nft -f $filterf"); l=$(line_of "chown root:root $sshlock."); t=$(line_of "chown root:root $tstate.")
[ -n "$w" ] && [ -n "$f" ] && [ -n "$l" ] && [ -n "$t" ] && [ "$w" -lt "$f" ] && [ "$f" -lt "$l" ] && [ "$l" -lt "$t" ] \
  || fail "save, the filter: not file, table, lock, copy in that order ($w, $f, $l, $t): $(cat "$tmp/calls")"
asked "sshd -T -C user=root,host=link705,addr=192.0.2.1,laddr=100.101.102.103,lport=22" || fail "save: sshd not asked for a Wi-Fi source address: $(grep '^sshd' "$tmp/calls")"
asked "sshd -T -C user=root,host=link705,addr=100.101.102.103,laddr=100.101.102.103,lport=22" || fail "save: sshd not asked for a Tailscale source address"
c=$(line_of "sshd -T -C"); r=$(line_of "systemctl try-restart ssh.service")
[ -n "$r" ] && [ "$c" -lt "$r" ] || fail "save: ssh restarted before sshd's word on the second layer ($c, $r)"
card_back "save, the filter"
ok "save: the filter's file (644, root, word for word) and its table loaded before SSH's lock (with sshd's own rule) and before the copy; sshd asked for a Wi-Fi and a Tailscale source address before ssh is restarted"

# save: nft absent, failing, hanging, or a table that does not hold the rule
# after the load: no join. On a card with sshd, SSH's table comes first
# (Task 15): an nft that does not work at all fails there, with its reason;
# the first table's own load failing has the filter's reason.
for how in absent fails hangs load-fails; do
  reset; ready_to_save; rm -f "$root/usr/sbin/sshd"
  case "$how" in
    absent) no_nft ;;
    fails) : > "$tmp/nft-fails" ;;
    hangs) : > "$tmp/nft-hangs" ;;
    load-fails) : > "$tmp/nft-load-fails" ;;
  esac
  t0=$(date +%s)
  if [ "$how" = absent ]; then run_nonft save; else run save; fi; rc=$?
  t1=$(date +%s)
  [ "$rc" -eq 1 ] || fail "save, nft $how: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$tstate" ] && [ ! -e "$netw" ] || fail "save, nft $how: joined"
  [ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] || fail "save, nft $how: SSH's lock written"
  reason_is "$R_FILTER" || fail "save, nft $how: reason '$(cat "$reasonf" 2>/dev/null)'"
  no_ssh_touched "save, nft $how"
  [ $((t1 - t0)) -lt 30 ] || fail "save, nft $how: took $((t1 - t0)) s"
  card_back "save, nft $how"
done
sleep 0.3; pgrep -f "sleep 331" >/dev/null && { pkill -f "sleep 331"; fail "save, nft hangs: nft still alive"; }
reset; ready_to_save; : > "$tmp/nft-load-fails"
run save; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$tstate" ] || fail "save, sshd, the first table does not load: exit $rc, or joined"
reason_is "$R_FILTER" || fail "save, sshd, the first table does not load: reason '$(cat "$reasonf" 2>/dev/null)'"
[ ! -e "$sshlock" ] && [ ! -e "$svcd" ] && [ ! -e "$sockd" ] || fail "save, sshd, the first table does not load: SSH's lock or a drop-in written"
ssh_holds 22 || fail "save, sshd, the first table does not load: SSH's table not left loaded"
no_ssh_touched "save, sshd, the first table does not load"
ok "save with nft absent, failing, hanging (ended after its limit) or not loading: no join, no lock, no copy, exit 1, the filter's reason (with sshd: SSH's table loaded first, and left); a running ssh left alone"

# save on a card without SSH: filtered all the same, and joined.
reset; ready_to_save; rm -rf "$root/usr/sbin/sshd" "$root/etc/ssh"
run save || fail "save, no SSH, the filter: exit $?: $(cat "$tmp/err")"
[ -f "$tstate" ] || fail "save, no SSH, the filter: not joined"
[ "$(cat "$filterf"; echo x)" = "$(filter_text 100.101.102.103; echo x)" ] && table_holds 100.101.102.103 || fail "save, no SSH: not filtered"
reset; ready_to_save; rm -rf "$root/usr/sbin/sshd" "$root/etc/ssh"; : > "$tmp/nft-load-fails"
run save; [ $? -eq 1 ] && [ ! -e "$tstate" ] && reason_is "$R_FILTER" || fail "save, no SSH, the filter does not load: joined"
ok "save on a card without SSH: the filter written and loaded, the join stands; without the filter no join"

# save: sshd's own rule, as sshd itself says it. What it cannot settle is
# said and the join goes through (Task 15): SSH's table drops what does not
# come through Tailscale.
for how in wifi-allowed ts-refused unknown hangs killed exits-255; do
  reset; ready_to_save
  case "$how" in
    wifi-allowed) printf 'listenaddress 100.101.102.103:22\nport 22\n' > "$tmp/sshd-C.192.0.2.1" ;;
    ts-refused) printf 'listenaddress 100.101.102.103:22\nDenyUsers *\n' > "$tmp/sshd-C.100.101.102.103" ;;
    unknown) : > "$tmp/sshd-C-unknown" ;;
    hangs) : > "$tmp/sshd-C-hangs" ;;
    killed) echo 137 > "$tmp/sshd-C-exits" ;;
    exits-255) echo 255 > "$tmp/sshd-C-exits" ;;
  esac
  run save; rc=$?
  [ "$rc" -eq 0 ] || fail "save, sshd -T -C $how: exit $rc: $(cat "$tmp/err")"
  [ -f "$tstate" ] && [ -f "$netw" ] || fail "save, sshd -T -C $how: not joined"
  [ ! -e "$reasonf" ] || fail "save, sshd -T -C $how: a reason '$(cat "$reasonf")'"
  grep -q -E '^systemctl stop ssh' "$tmp/calls" && fail "save, sshd -T -C $how: ssh stopped"
  [ "$(grep -c "$DROPPED" "$tmp/err")" -eq 1 ] || fail "save, sshd -T -C $how: not said once: '$(cat "$tmp/err")'"
  card_back "save, sshd -T -C $how"
done
sleep 0.3; pgrep -f "sleep 327" >/dev/null && { pkill -f "sleep 327"; fail "save, sshd -T -C hangs: sshd still alive"; }
reset; ready_to_save; printf 'listenaddress 100.101.102.103:22\nport 22\n' > "$tmp/sshd-C.192.0.2.1"
run save; grep -q "does not refuse logins from outside Tailscale: $DROPPED" "$tmp/err" || fail "save, sshd -T -C allows Wi-Fi: the finding not named: '$(cat "$tmp/err")'"
reset; ready_to_save; printf 'DENYUSERS *\n' > "$tmp/sshd-C.192.0.2.1"
run save || fail "save, DENYUSERS in capitals: exit $?: $(cat "$tmp/err")"
[ -f "$tstate" ] || fail "save, DENYUSERS in capitals: not joined"
grep -q "$DROPPED" "$tmp/err" && fail "save, DENYUSERS in capitals: something said: '$(cat "$tmp/err")'"
ok "save: sshd -T -C that does not refuse a Wi-Fi source (denyusers *, any case) or refuses a Tailscale one, or cannot be asked (no -C, hangs, a signal, its 255): said once, ssh left running, joined, no reason"

# lock-ssh on a joined card: nothing to do, the table back, a new address, a filter that does not load.
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; before=$(lockprint); fbefore=$(sha "$filterf")
run lock-ssh || fail "lock-ssh, all right: exit $?: $(cat "$tmp/err")"
[ "$(lockprint)" = "$before" ] && [ "$(sha "$filterf")" = "$fbefore" ] || fail "lock-ssh, all right: something rewritten"
asked remount && fail "lock-ssh, all right: the card was opened"
asked "nft -f" && fail "lock-ssh, all right: the table loaded again"
asked "try-restart" && fail "lock-ssh, all right: ssh restarted"
reset; with_sshd; locked; addr 100.101.102.103; rm -f "$tmp/nft-table"; fbefore=$(sha "$filterf")
run lock-ssh || fail "lock-ssh, table deleted by hand: exit $?: $(cat "$tmp/err")"
table_holds 100.101.102.103 || fail "lock-ssh, table deleted by hand: not loaded again"
asked "nft -f $filterf" || fail "lock-ssh, table deleted by hand: not loaded from the file"
[ "$(sha "$filterf")" = "$fbefore" ] && ! asked remount || fail "lock-ssh, table deleted by hand: the file rewritten"
reset; with_sshd; locked; addr 100.101.102.104; echo active > "$tmp/active.ssh.service"
run lock-ssh || fail "lock-ssh, new address, the filter: exit $?: $(cat "$tmp/err")"
[ "$(cat "$filterf"; echo x)" = "$(filter_text 100.101.102.104; echo x)" ] && table_holds 100.101.102.104 || fail "lock-ssh, new address: the filter not moved"
f=$(line_of "chown root:root $filterf."); n=$(line_of "nft -f $filterf"); l=$(line_of "chown root:root $sshlock.")
[ -n "$f" ] && [ -n "$n" ] && [ -n "$l" ] && [ "$f" -lt "$n" ] && [ "$n" -lt "$l" ] || fail "lock-ssh, new address: not the filter first, then the lock ($f, $n, $l)"
card_back "lock-ssh, new address, the filter"
reset; with_sshd; locked; addr 100.101.102.103; rm -f "$tmp/nft-table"; : > "$tmp/nft-load-fails"
echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.ssh.service"; before=$(lockprint)
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, the filter does not load: exit $rc"
asked "systemctl stop link705-tailscaled" || fail "lock-ssh, the filter does not load: tailscaled not stopped: $(grep '^systemctl' "$tmp/calls")"
[ "$(cat "$tmp/active.link705-tailscaled")" = inactive ] || fail "lock-ssh, the filter does not load: tailscaled still running"
[ "$(lockprint)" = "$before" ] || fail "lock-ssh, the filter does not load: SSH's lock changed"
grep -q "packet filter" "$tmp/err" || fail "lock-ssh, the filter does not load: not said: '$(cat "$tmp/err")'"
reset; with_sshd; locked; addr 100.101.102.103; rm -f "$tmp/nft-table"; : > "$tmp/nft-load-fails"
echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/stop-fails.link705-tailscaled"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, the filter does not load, tailscaled cannot be stopped: exit"
grep -q "link705-tailscaled is still running" "$tmp/err" || fail "lock-ssh, tailscaled cannot be stopped: not said: '$(cat "$tmp/err")'"
# Task 12 review, Minor 2: nft list gives no answer. The file is loaded and
# nft asked again; only a table still not shown stops tailscaled.
reset; with_sshd; locked; addr 100.101.102.103; : > "$tmp/nft-list-killed-once"
echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.ssh.service"
run lock-ssh || fail "lock-ssh, nft list once no answer: exit $?: $(cat "$tmp/err")"
asked "nft -f $filterf" || fail "lock-ssh, nft list once no answer: no load tried"
table_holds 100.101.102.103 || fail "lock-ssh, nft list once no answer: the table not loaded"
asked "systemctl stop link705-tailscaled" && fail "lock-ssh, nft list once no answer: tailscaled stopped"
[ "$(grep -c '^nft list table inet link705_tailscale' "$tmp/calls")" -eq 2 ] || fail "lock-ssh, nft list once no answer: nft not asked again: $(grep '^nft' "$tmp/calls")"
reset; with_sshd; locked; addr 100.101.102.103; : > "$tmp/nft-list-killed"
echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.ssh.service"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, nft list never answers: exit $rc"
asked "nft -f $filterf" || fail "lock-ssh, nft list never answers: no load tried"
[ "$(cat "$tmp/active.link705-tailscaled")" = inactive ] || fail "lock-ssh, nft list never answers: tailscaled not stopped"
ok "lock-ssh: an nft list that gives no answer: the file is loaded and nft asked again; tailscaled stays when the table is then shown, and is stopped when it is not"
ok "lock-ssh: nothing done when the files are right and the table is loaded; a table deleted by hand loaded again; a new address moves the filter first, then the lock; a filter that does not load stops tailscaled (checked), exit 1"

# filter, the unit's step: the four cases.
reset; joined; rm -f "$tmp/nft-table"
run filter || fail "filter, joined, not loaded: exit $?: $(cat "$tmp/err")"
table_holds 100.101.102.103 || fail "filter, joined, not loaded: not loaded"
asked remount && fail "filter: the card was opened"
reset; joined
run filter || fail "filter, joined, loaded: exit $?"
asked "nft -f" && fail "filter, joined, loaded: loaded again"
reset
run filter || fail "filter, not joined, no file: exit $?"
grep -q "^nft " "$tmp/calls" && fail "filter, not joined, no file: nft run"
reset; joined; rm -f "$tstate" "$tmp/nft-table"; : > "$tmp/nft-load-fails"
run filter || fail "filter, not joined, a file that does not load: exit $?"
asked "nft -f $filterf" || fail "filter, not joined, a file: not loaded"
[ -n "$(cat "$tmp/err")" ] || fail "filter, not joined, a file that does not load: not said"
for how in missing link other dir does-not-load absent; do
  reset; joined; rm -f "$tmp/nft-table"
  case "$how" in
    missing) rm "$filterf" ;;
    link) mv "$filterf" "$tmp/elsewhere.nft"; ln -s "$tmp/elsewhere.nft" "$filterf" ;;
    other) printf 'table inet link705_tailscale {\n}\n' > "$filterf" ;;
    dir) rm "$filterf"; mkdir "$filterf" ;;
    does-not-load) : > "$tmp/nft-load-fails" ;;
    absent) no_nft ;;
  esac
  if [ "$how" = absent ]; then run_nonft filter; else run filter; fi; rc=$?
  [ "$rc" -eq 1 ] || fail "filter, joined, $how: exit $rc"
  [ -n "$(cat "$tmp/err")" ] || fail "filter, joined, $how: not said"
  case "$how" in link|other|dir) asked "nft -f" && fail "filter, joined, $how: loaded all the same" ;; esac
done
ok "filter: 0 when the table is loaded (from the file when it was not) or the card has not joined (a file there is loaded, its failure said); 1 on a joined card whose file is missing, a link, not the card's own text, or does not load"

# reset: the filter goes after the sign-out, after tailscaled's stop and after the copy.
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.link705-tailscaled"
run reset || fail "reset, the filter: exit $?: $(cat "$tmp/err")"
[ ! -e "$filterf" ] && [ ! -e "$tmp/nft-table" ] || fail "reset, the filter: left"
o=$(line_of "tailscale logout"); s=$(line_of "systemctl stop link705-tailscaled"); j=$(grep -n "^rm .*tailscale\.state" "$tmp/calls" | head -1 | cut -d: -f1)
d=$(line_of "nft delete table inet link705_tailscale"); l=$(grep -n "^rm .*10-link705-listen" "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$o" ] && [ -n "$s" ] && [ -n "$j" ] && [ -n "$d" ] && [ -n "$l" ] && [ "$o" -lt "$d" ] && [ "$s" -lt "$d" ] && [ "$j" -lt "$d" ] && [ "$d" -lt "$l" ] \
  || fail "reset, the filter: not after the sign-out, the stop and the copy, before the lock ($o, $s, $j, $d, $l): $(cat "$tmp/calls")"
reset; have 1.106.5; cli; with_sshd; locked; : > "$tmp/nft-delete-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, the table cannot be deleted: exit $rc"
grep -q "filter" "$tmp/err" || fail "reset, the table cannot be deleted: not said: '$(cat "$tmp/err")'"
[ ! -e "$sshlock" ] && [ ! -e "$tstate" ] && [ ! -e "$troot" ] || fail "reset, the table cannot be deleted: the reset did not go on"
reset; have 1.106.5; cli; with_sshd; locked; rm "$filterf"; mkdir -p "$filterf/x"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, the file cannot be removed: exit $rc"
grep -q "filter" "$tmp/err" || fail "reset, the file cannot be removed: not said: '$(cat "$tmp/err")'"
[ ! -e "$sshlock" ] && [ ! -e "$troot" ] || fail "reset, the file cannot be removed: the reset did not go on"
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/stop-fails.link705-tailscaled"
run reset; [ $? -eq 1 ] || fail "reset, tailscaled cannot be stopped, the filter: exit"
[ -f "$filterf" ] && table_holds 100.101.102.103 || fail "reset, tailscaled cannot be stopped: the filter went while tailscaled runs"
asked "nft delete" && fail "reset, tailscaled cannot be stopped: the table deleted"
ok "reset: the filter's table deleted and its file removed after the sign-out, tailscaled's stop and the copy, before SSH's lock; one that cannot be removed is said, exit 1, the reset goes on; a tailscaled still running keeps the filter"

# reset, switched off: the filter loaded before the reset's own tailscaled starts.
reset; switched_off_joined; rm -f "$tmp/nft-table"
run reset || fail "reset, switched off, the filter: exit $?: $(cat "$tmp/err")"
f=$(line_of "nft -f $filterf"); d=$(line_of "tailscaled --state=$sodir")
[ -n "$f" ] && [ -n "$d" ] && [ "$f" -lt "$d" ] || fail "reset, switched off: the filter not loaded before the reset's tailscaled ($f, $d): $(cat "$tmp/calls")"
reset; switched_off_joined; rm -f "$tmp/nft-table"; : > "$tmp/nft-load-fails"
run reset || fail "reset, switched off, the filter does not load: exit $?: $(cat "$tmp/err")"
grep -q "packet filter" "$tmp/err" || fail "reset, switched off, the filter does not load: not said: '$(cat "$tmp/err")'"
asked "tailscale --socket=$sodir/tailscaled.sock logout" || fail "reset, switched off, the filter does not load: the sign-out not tried"
no_daemon_left "reset, switched off, the filter does not load"
ok "reset, switched off: the filter loaded before the reset's own tailscaled starts; one that does not load is said and the sign-out tried all the same"

# ===== Task 15: SSH that does not come through Tailscale is dropped by the filter =====

# save, an ordinary card: SSH's table first, then the first table, the
# drop-ins and daemon-reload, the lock, ssh restarted, and only then the
# sign-in (fix round 1: the drop-ins before the lock).
reset; ready_to_save
run save || fail "save, SSH's table: exit $?: $(cat "$tmp/err")"
ssh_holds 22 || fail "save, SSH's table: the loaded text is not the table for port 22: '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
dropins_right || fail "save, SSH's table: the drop-ins: $(cat "$svcd" "$sockd" 2>&1)"
asked "chown root:root $svcd." && asked "chown root:root $sockd." || fail "save, SSH's table: a drop-in not given to root"
ls "$run_dir" | grep -q '^tailscale-sshnft\.' && fail "save, SSH's table: its temporary file left: $(ls "$run_dir")"
q=$(line_of "sshd -T"); n=$(grep -n "^nft -f $run_dir/tailscale-sshnft\." "$tmp/calls" | head -1 | cut -d: -f1)
w=$(line_of "chown root:root $filterf."); f=$(line_of "nft -f $filterf"); l=$(line_of "chown root:root $sshlock.")
d1=$(line_of "chown root:root $svcd."); d2=$(line_of "chown root:root $sockd."); dr=$(line_of "systemctl daemon-reload")
r=$(line_of "systemctl try-restart ssh.service"); t=$(line_of "chown root:root $tstate.")
for v in "$q" "$n" "$w" "$f" "$l" "$d1" "$d2" "$dr" "$r" "$t"; do [ -n "$v" ] || fail "save, SSH's table: a step missing ($q $n $w $f $l $d1 $d2 $dr $r $t): $(cat "$tmp/calls")"; done
[ "$q" -lt "$n" ] && [ "$n" -lt "$w" ] && [ "$w" -lt "$f" ] && [ "$f" -lt "$d1" ] && [ "$f" -lt "$d2" ] &&
  [ "$d1" -lt "$dr" ] && [ "$d2" -lt "$dr" ] && [ "$dr" -lt "$l" ] && [ "$l" -lt "$r" ] && [ "$r" -lt "$t" ] ||
  fail "save, SSH's table: not sshd -T, SSH's table, the filter's file and table, the drop-ins, daemon-reload, the lock, try-restart, the sign-in ($q $n $w $f $d1 $d2 $dr $l $r $t): $(cat "$tmp/calls")"
[ "$(grep -c '^systemctl daemon-reload' "$tmp/calls")" -eq 1 ] || fail "save, SSH's table: not one daemon-reload"
[ "$(grep -c 'remount,rw' "$tmp/calls")" -eq 3 ] || fail "save, SSH's table: the card not opened once for the filter, once for the lock and the drop-ins, once for the sign-in: $(grep mount "$tmp/calls" | tr '\n' '|')"
card_back "save, SSH's table"
ok "save: sshd -T, SSH's table loaded (word for word, port 22, from a temporary file in memory), the filter, the two drop-ins (644, root, word for word), one daemon-reload, the lock, try-restart ssh, then the sign-in"

# save: SSH's ports from every port and listenaddress line, ascending, each once.
reset; ready_to_save; printf 'port 2222\nPort 22\nlistenaddress 0.0.0.0:22\nListenAddress [::]:2200\n' > "$tmp/sshd-T"
run save || fail "save, several ports: exit $?: $(cat "$tmp/err")"
ssh_holds 22 2200 2222 || fail "save, several ports: SSH's table '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
[ -f "$tstate" ] || fail "save, several ports: not joined"
ok "save: SSH's table has a rule for each of sshd's ports (port and listenaddress lines, any case), ascending, each once"

# save without sshd_config.d: no lock file, the drop-ins and SSH's table all the same.
reset; ready_to_save; rmdir "$(dirname "$sshlock")"
run save; rc=$?
[ "$rc" -eq 0 ] && [ -f "$tstate" ] || fail "save, no sshd_config.d: exit $rc, or not joined: $(cat "$tmp/err")"
[ ! -e "$sshlock" ] && [ ! -e "$(dirname "$sshlock")" ] || fail "save, no sshd_config.d: a lock file or the directory made"
[ ! -e "$sysfile" ] || fail "save, no sshd_config.d: the sysctl file written"
dropins_right && ssh_holds 22 || fail "save, no sshd_config.d: the drop-ins or SSH's table missing"
grep -q -E '^systemctl stop ssh' "$tmp/calls" && fail "save, no sshd_config.d: ssh stopped"
[ ! -e "$reasonf" ] || fail "save, no sshd_config.d: a reason '$(cat "$reasonf")'"
grep -q "sshd_config.d.*$DROPPED" "$tmp/err" || fail "save, no sshd_config.d: not said: '$(cat "$tmp/err")'"
ok "save without sshd_config.d: joined, no lock file, the drop-ins written and SSH's table loaded, ssh not stopped, no reason, said"

# save: SSH's table cannot be loaded, or its ports cannot be read: no join, nothing written.
for how in fails absent hangs show-fails show-garbage; do
  reset; ready_to_save
  case "$how" in
    fails) : > "$tmp/nft-ssh-fails" ;;
    absent) no_nft ;;
    hangs) : > "$tmp/nft-ssh-hangs" ;;
    show-fails) echo enabled > "$tmp/enabled.ssh.socket"; : > "$tmp/show-fails" ;;
    show-garbage) echo enabled > "$tmp/enabled.ssh.socket"; printf 'foo (Stream)\n' > "$tmp/listen.ssh.socket" ;;
  esac
  t0=$(date +%s)
  if [ "$how" = absent ]; then run_nonft save; else run save; fi; rc=$?
  t1=$(date +%s)
  [ "$rc" -eq 1 ] || fail "save, SSH's table $how: exit $rc: $(cat "$tmp/err")"
  reason_is "$R_SSH" || fail "save, SSH's table $how: reason '$(cat "$reasonf" 2>/dev/null)'"
  [ ! -e "$filterf" ] && [ ! -e "$sshlock" ] && [ ! -e "$sysfile" ] && [ ! -e "$svcd" ] && [ ! -e "$sockd" ] || fail "save, SSH's table $how: something written"
  [ ! -e "$tstate" ] && [ ! -e "$netw" ] || fail "save, SSH's table $how: joined"
  asked remount && fail "save, SSH's table $how: the card was opened"
  no_ssh_touched "save, SSH's table $how"
  [ $((t1 - t0)) -lt 30 ] || fail "save, SSH's table $how: took $((t1 - t0)) s"
  case "$how" in show-*) asked "nft -f" && fail "save, SSH's table $how: loaded without its ports" ;; esac
  card_back "save, SSH's table $how"
done
sleep 0.3; pgrep -f "sleep 333" >/dev/null && { pkill -f "sleep 333"; fail "save, SSH's table hangs: nft still alive"; }
ok "save with SSH's table not loading (nft failing, absent, hanging) or ssh.socket's ports not readable (show failing, not a port): exit 1, the new reason, nothing written, the card not opened, ssh left alone"

# lock-ssh on a joined card.
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; rm -f "$tmp/nft-ssh-table"; before=$(lockprint); dbefore=$(dropprint)
run lock-ssh || fail "lock-ssh, SSH's table gone: exit $?: $(cat "$tmp/err")"
ssh_holds 22 || fail "lock-ssh, SSH's table gone: not loaded again"
asked remount && fail "lock-ssh, SSH's table gone: the card was opened"
asked "daemon-reload" && fail "lock-ssh, SSH's table gone: daemon-reload"
asked "try-restart" && fail "lock-ssh, SSH's table gone: ssh restarted"
[ "$(lockprint)" = "$before" ] && [ "$(dropprint)" = "$dbefore" ] || fail "lock-ssh, SSH's table gone: a file rewritten"
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/nft-ssh-fails"
echo enabled > "$tmp/enabled.ssh.socket"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, SSH's table fails: exit $rc"
asked "systemctl stop ssh.service ssh.socket" || fail "lock-ssh, SSH's table fails: ssh.service and ssh.socket not stopped: $(grep '^systemctl' "$tmp/calls")"
[ "$(cat "$tmp/active.ssh.service")" = inactive ] || fail "lock-ssh, SSH's table fails: ssh still running"
grep -q "ssh.service was stopped" "$tmp/err" && grep -q "ssh.socket was stopped" "$tmp/err" || fail "lock-ssh, SSH's table fails: the stop not checked and said: '$(cat "$tmp/err")'"
asked "systemctl stop link705-tailscaled" && fail "lock-ssh, SSH's table fails: tailscaled stopped"
[ "$(cat "$tmp/active.link705-tailscaled")" = active ] || fail "lock-ssh, SSH's table fails: tailscaled not running"
asked "nft -f $filterf" && fail "lock-ssh, SSH's table fails: went on to the first table"
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; printf 'listenaddress 100.101.102.103:22\nlistenaddress 0.0.0.0:22\n' > "$tmp/sshd-T"
run lock-ssh || fail "lock-ssh, another ListenAddress: exit $?: $(cat "$tmp/err")"
no_ssh_touched "lock-ssh, another ListenAddress"
for which in service socket-changed; do
  reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"
  case "$which" in service) rm "$svcd" ;; socket-changed) echo '[Socket]' > "$sockd" ;; esac
  run lock-ssh || fail "lock-ssh, drop-in $which: exit $?: $(cat "$tmp/err")"
  dropins_right || fail "lock-ssh, drop-in $which: not rewritten"
  [ "$(grep -c '^systemctl daemon-reload' "$tmp/calls")" -eq 1 ] || fail "lock-ssh, drop-in $which: not one daemon-reload: $(grep '^systemctl' "$tmp/calls")"
  card_back "lock-ssh, drop-in $which"
done
reset; with_sshd; locked; addr 100.101.102.103; rm "$svcd"; : > "$tmp/daemon-reload-fails"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, daemon-reload fails: exit $rc"
dropins_right || fail "lock-ssh, daemon-reload fails: the drop-in not written"
grep -q "daemon-reload" "$tmp/err" || fail "lock-ssh, daemon-reload fails: not said: '$(cat "$tmp/err")'"
reset; with_sshd; locked; rm -f "$tmp/ip-out" "$tmp/nft-ssh-table"
run lock-ssh; rc=$?
[ "$rc" -eq 2 ] || fail "lock-ssh, no address: exit $rc"
ssh_holds 22 || fail "lock-ssh, no address: SSH's table not loaded all the same"
# sshd says its configuration is not valid: nothing is loaded, so a running
# ssh is stopped on a joined card also when the work ends before step 6.
for how in no-address filter-fails; do
  reset; with_sshd; locked; addr 100.101.102.103; rm -f "$tmp/nft-ssh-table"; : > "$tmp/sshd-fails"; echo active > "$tmp/active.ssh.service"
  case "$how" in no-address) rm -f "$tmp/ip-out" ;; filter-fails) rm -f "$tmp/nft-table"; : > "$tmp/nft-load-fails" ;; esac
  run lock-ssh; rc=$?
  [ "$rc" -ne 0 ] || fail "lock-ssh, sshd not valid, $how: exit 0"
  [ "$(cat "$tmp/active.ssh.service")" = inactive ] || fail "lock-ssh, sshd not valid, $how: ssh left running without SSH's table: $(grep '^systemctl' "$tmp/calls")"
done
reset; with_sshd; locked; addr 100.101.102.103; : > "$tmp/sshd-fails"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, sshd not valid, ssh off: exit"
grep -q -E '^systemctl (start|stop|restart|try-restart) ssh' "$tmp/calls" && fail "lock-ssh, sshd not valid, ssh off: ssh touched: $(grep '^systemctl' "$tmp/calls")"
ok "lock-ssh on a joined card: SSH's table gone is loaded again (no write, no daemon-reload, no restart); one that cannot be loaded stops ssh.service and ssh.socket (checked), exit 1, tailscaled left; another ListenAddress or ssh.socket stops nothing; a drop-in missing or changed is rewritten with one daemon-reload (its failure said, exit 1); without an address SSH's table is loaded all the same, exit 2; sshd's \"not valid\" stops a running ssh whatever comes after (an ssh that is off is not touched)"

# ssh-filter: SSH's own step before it starts.
reset; with_sshd; switch_on; addr 100.101.102.103
run ssh-filter; rc=$?
[ "$rc" -eq 0 ] || fail "ssh-filter, not joined: exit $rc"
grep -q -E '^(sshd|nft|systemctl) ' "$tmp/calls" && fail "ssh-filter, not joined: something run: $(cat "$tmp/calls")"
[ ! -s "$tmp/err" ] && [ ! -s "$tmp/out" ] || fail "ssh-filter, not joined: said '$(cat "$tmp/out" "$tmp/err")'"
reset; with_sshd; joined; rm -f "$tmp/nft-ssh-table"
run ssh-filter || fail "ssh-filter, joined: exit $?: $(cat "$tmp/err")"
ssh_holds 22 || fail "ssh-filter, joined: SSH's table not loaded"
asked flock && fail "ssh-filter: the join's lock taken: $(grep '^flock' "$tmp/calls")"
asked remount && fail "ssh-filter: the card was opened"
ls "$run_dir" | grep -q '^tailscale-ssh' && fail "ssh-filter: a temporary file left: $(ls "$run_dir")"
reset; with_sshd; joined
run ssh-filter || fail "ssh-filter, in force: exit $?"
asked "nft -f" && fail "ssh-filter, in force: loaded again"
reset; with_sshd; joined; printf 'listenaddress 100.101.102.103:22\nport 22\nport 2200\n' > "$tmp/sshd-T"
run ssh-filter || fail "ssh-filter, a port added: exit $?: $(cat "$tmp/err")"
ssh_holds 22 2200 || fail "ssh-filter, a port added: '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
for how in nft-fails not-valid; do
  reset; with_sshd; joined; rm -f "$tmp/nft-ssh-table"
  case "$how" in nft-fails) : > "$tmp/nft-ssh-fails" ;; not-valid) : > "$tmp/sshd-fails" ;; esac
  run ssh-filter; rc=$?
  [ "$rc" -eq 1 ] || fail "ssh-filter, $how: exit $rc"
  grep -q -x "tailscale: SSH is not started: the card's packet filter for SSH could not be set up" "$tmp/err" || fail "ssh-filter, $how: said '$(cat "$tmp/err")'"
  grep -q -E '^systemctl (stop|start|restart|try-restart|daemon-reload)' "$tmp/calls" && fail "ssh-filter, $how: a unit touched"
done
reset; joined; rm -f "$tmp/nft-ssh-table"
run ssh-filter; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "ssh-filter, no sshd: exit $rc, said '$(cat "$tmp/err")'"
grep -q '^nft ' "$tmp/calls" && fail "ssh-filter, no sshd: nft run"
# Another process holding the join's lock: ssh-filter does not wait for it.
reset; with_sshd; joined; rm -f "$tmp/nft-ssh-table"; mkdir -p "$run_dir"
printf '#!/bin/sh\necho "flock $*" >> "%s/calls"\nexec sleep 30\n' "$tmp" > "$tmp/bin/flock"
t0=$(date +%s); run ssh-filter; rc=$?; t1=$(date +%s)
printf '#!/bin/sh\necho "flock $*" >> "%s/calls"\ncase "$*" in *" 7") [ -e "%s/busy" ] && exit 1 ;; esac\nexit 0\n' "$tmp" "$tmp" > "$tmp/bin/flock"
[ "$rc" -eq 0 ] && [ $((t1 - t0)) -lt 15 ] && ssh_holds 22 || fail "ssh-filter, the join's lock held: exit $rc after $((t1 - t0)) s"
grep -q -x 'tailscale ssh-filter' "$repo/deploy/link705-web.sudoers" && fail "ssh-filter in the sudoers file"
ok "ssh-filter: not joined: exit 0, nothing run or said; joined: SSH's table loaded (not again when in force; again for a new port); nft failing or sshd's configuration not valid: exit 1, said; no sshd: exit 0; never the join's lock, never the card"

# reset: SSH's table, the drop-ins and their leftovers go with SSH's lock.
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.ssh.service"
printf 'x\n' > "$svcd.Ab12Cd"; printf 'x\n' > "$sockd.Cd34Ef"; printf '[Service]\nNice=5\n' > "$(dirname "$sockd")/20-owner.conf"
run reset || fail "reset, SSH's table: exit $?: $(cat "$tmp/err")"
[ ! -e "$tmp/nft-table" ] && [ ! -e "$tmp/nft-ssh-table" ] || fail "reset, SSH's table: a table left"
asked "nft delete table inet link705_ssh" || fail "reset, SSH's table: not deleted"
for f in "$svcd" "$sockd" "$svcd.Ab12Cd" "$sockd.Cd34Ef"; do [ ! -e "$f" ] || fail "reset, SSH's table: $f left"; done
[ ! -e "$(dirname "$svcd")" ] || fail "reset, SSH's table: the empty ssh.service.d left"
[ -f "$(dirname "$sockd")/20-owner.conf" ] || fail "reset, SSH's table: the owner's drop-in removed"
asked "systemctl daemon-reload" || fail "reset, SSH's table: no daemon-reload"
dr=$(line_of "systemctl daemon-reload"); t=$(line_of "systemctl try-restart ssh.service"); j=$(grep -n "^rm .*tailscale\.state" "$tmp/calls" | head -1 | cut -d: -f1)
[ -n "$dr" ] && [ -n "$t" ] && [ -n "$j" ] && [ "$j" -lt "$dr" ] && [ "$dr" -lt "$t" ] || fail "reset, SSH's table: not after the sign-in, daemon-reload before ssh's restart ($j, $dr, $t)"
card_back "reset, SSH's table"
reset; have 1.106.5; cli; with_sshd; locked; rm "$svcd"; mkdir -p "$svcd/x"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, a drop-in that cannot be removed: exit $rc"
grep -q "drop-in" "$tmp/err" || fail "reset, a drop-in that cannot be removed: not said: '$(cat "$tmp/err")'"
[ ! -e "$sshlock" ] && [ ! -e "$tstate" ] && [ ! -e "$troot" ] || fail "reset, a drop-in that cannot be removed: the reset did not go on"
reset; have 1.106.5; cli; with_sshd; locked; : > "$tmp/nft-ssh-delete-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, SSH's table cannot be deleted: exit $rc"
grep -q "packet filter for SSH" "$tmp/err" || fail "reset, SSH's table cannot be deleted: not said: '$(cat "$tmp/err")'"
[ ! -e "$svcd" ] && [ ! -e "$sshlock" ] || fail "reset, SSH's table cannot be deleted: the reset did not go on"
reset; have 1.106.5; cli; with_sshd; locked; echo active > "$tmp/active.link705-tailscaled"; : > "$tmp/stop-fails.link705-tailscaled"; dbefore=$(dropprint)
run reset; [ $? -eq 1 ] || fail "reset, tailscaled cannot be stopped, SSH's table: exit"
ssh_holds 22 && [ "$(dropprint)" = "$dbefore" ] || fail "reset, tailscaled cannot be stopped: SSH's table or a drop-in went"
ok "reset: SSH's table deleted, both drop-ins and their leftovers removed, an empty .d directory removed and one with the owner's file kept, daemon-reload before ssh's restart, after the sign-in; a drop-in or a table that stays is said, exit 1, the reset goes on; a tailscaled still running keeps them"

# reset: the pages' table (Task 18) is removed beside the other two.
reset; have 1.106.5; cli; with_sshd; locked; : > "$tmp/nft-web-table"
run reset || fail "reset, the pages' table: exit $?: $(cat "$tmp/err")"
asked "nft delete table inet link705_web" || fail "reset, the pages' table: not deleted"
[ ! -e "$tmp/nft-web-table" ] || fail "reset, the pages' table: still there"
asked "nft list table inet link705_web" || fail "reset, the pages' table: not checked gone"
card_back "reset, the pages' table"
reset; have 1.106.5; cli; with_sshd; locked
run reset || fail "reset, no pages' table: exit $?: $(cat "$tmp/err")"
grep -q "pages" "$tmp/err" && fail "reset, no pages' table: said '$(cat "$tmp/err")'"
reset; have 1.106.5; cli; with_sshd; locked; : > "$tmp/nft-web-table"; : > "$tmp/nft-web-delete-fails"
run reset; rc=$?
[ "$rc" -eq 1 ] || fail "reset, the pages' table cannot be deleted: exit $rc"
grep -q -x "tailscale: the card's packet filter for the pages could not be removed from the kernel" "$tmp/err" ||
  fail "reset, the pages' table cannot be deleted: not said: '$(cat "$tmp/err")'"
[ ! -e "$sshlock" ] && [ ! -e "$tstate" ] && [ ! -e "$troot" ] && [ ! -e "$tmp/nft-ssh-table" ] ||
  fail "reset, the pages' table cannot be deleted: the reset did not go on"
card_back "reset, the pages' table cannot be deleted"
ok "reset: the pages' table deleted and checked gone; none there is nothing; one still listed afterwards is said, exit 1, the reset goes on"

# ===== Task 15, fix round 1 =====

# A port once in SSH's table stays in it: loading the table again is for the
# ports sshd names now and those the loaded table holds.
reset; with_sshd; joined; printf 'port 2222\n' > "$tmp/sshd-T"
run ssh-filter || fail "ssh-filter, a port changed: exit $?: $(cat "$tmp/err")"
ssh_holds 22 2222 || fail "ssh-filter, a port changed: the old port taken out: '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
reset; with_sshd; locked; addr 100.101.102.103; printf 'listenaddress 100.101.102.103:2222\n' > "$tmp/sshd-T"
run lock-ssh || fail "lock-ssh, a port changed: exit $?: $(cat "$tmp/err")"
ssh_holds 22 2222 || fail "lock-ssh, a port changed: the old port taken out: '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
reset; with_sshd; joined; printf 'port 2222\n' > "$tmp/sshd-T"
printf '\t\tiifname != { "lo", "tailscale0" } tcp dport ssh drop\n\t\tiifname != { "lo", "tailscale0" } tcp dport 99999 drop\n\t\ttcp dport 0 drop\n' > "$tmp/nft-ssh-extra"
run ssh-filter || fail "ssh-filter, a listing with names and no ports: exit $?: $(cat "$tmp/err")"
ssh_holds 22 2222 || fail "ssh-filter, a listing with names and no ports: '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
reset; with_sshd; joined; ssh_text 22 2200 > "$tmp/nft-ssh-table"
run ssh-filter || fail "ssh-filter, one more port in the table: exit $?"
asked "nft -f" && fail "ssh-filter, one more port in the table: loaded again"
reset; with_sshd; joined; printf 'port 2222\n' > "$tmp/sshd-T"; : > "$tmp/nft-ssh-hangs"
run ssh-filter; [ $? -eq 1 ] || fail "ssh-filter, nft hangs: not exit 1"
sleep 0.3; pgrep -f "sleep 333" >/dev/null && pkill -f "sleep 333"
ok "a port once in SSH's table stays in it: ssh-filter and lock-ssh load the ports named now with those loaded (22 and 2222); a listed name or a number that is not a port adds nothing; every named port there and one more: nothing loaded"

# The reset removes both .d directories when they are empty, whatever was found in them.
reset; have 1.106.5; cli; with_sshd; locked; rm -f "$svcd" "$sockd"; printf '[Socket]\nBacklog=8\n' > "$(dirname "$sockd")/20-owner.conf"
run reset || fail "reset, empty ssh.service.d: exit $?: $(cat "$tmp/err")"
[ ! -e "$(dirname "$svcd")" ] || fail "reset, empty ssh.service.d: the directory left"
[ -f "$(dirname "$sockd")/20-owner.conf" ] || fail "reset, empty ssh.service.d: the owner's file removed"
ok "reset: an empty ssh.service.d with no drop-in is removed; ssh.socket.d with another file is kept"

# A failed daemon-reload in the reset is said and not counted.
reset; have 1.106.5; cli; with_sshd; locked; : > "$tmp/daemon-reload-fails"
run reset; rc=$?
[ "$rc" -eq 0 ] || fail "reset, daemon-reload fails: exit $rc: $(cat "$tmp/err")"
grep -q "daemon-reload" "$tmp/err" || fail "reset, daemon-reload fails: not said: '$(cat "$tmp/err")'"
[ ! -e "$svcd" ] && [ ! -e "$sockd" ] && [ ! -e "$tmp/nft-ssh-table" ] || fail "reset, daemon-reload fails: something left"
ok "reset: a daemon-reload that fails is said, exit 0 when the table and the drop-ins are gone"

# lock-ssh that stopped SSH at step 2 exits 1, not 2.
reset; with_sshd; locked; rm -f "$tmp/ip-out" "$tmp/nft-ssh-table"; : > "$tmp/sshd-fails"; echo active > "$tmp/active.ssh.service"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, not valid and no address: exit $rc"
[ "$(cat "$tmp/active.ssh.service")" = inactive ] || fail "lock-ssh, not valid and no address: ssh still running"
ok "lock-ssh: sshd's \"not valid\" with no Tailscale address: ssh stopped, exit 1 (not 2)"

# A new address and a drop-in that cannot be written: the lock is not touched.
reset; with_sshd; locked; addr 100.101.102.104; echo active > "$tmp/active.ssh.service"; rm -f "$svcd"; chmod 0555 "$(dirname "$svcd")"
run lock-ssh; rc=$?
chmod 0755 "$(dirname "$svcd")"
[ "$rc" -eq 1 ] || fail "lock-ssh, a drop-in cannot be written: exit $rc"
[ "$(cat "$sshlock")" = "$(lock_text 100.101.102.103)" ] || fail "lock-ssh, a drop-in cannot be written: the lock moved: $(cat "$sshlock")"
grep -q "drop-in" "$tmp/err" || fail "lock-ssh, a drop-in cannot be written: not said: '$(cat "$tmp/err")'"
card_back "lock-ssh, a drop-in cannot be written"
ok "lock-ssh: a new address with a drop-in that cannot be written: exit 1, said, the lock still names the old address"

# ssh.socket is stopped and named only when it is on.
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; : > "$tmp/nft-ssh-fails"
run lock-ssh; rc=$?
[ "$rc" -eq 1 ] || fail "lock-ssh, no ssh.socket: exit $rc"
grep '^systemctl stop' "$tmp/calls" | grep -q ssh.socket && fail "lock-ssh, no ssh.socket: stopped it: $(grep '^systemctl' "$tmp/calls")"
grep -q ssh.socket "$tmp/err" && fail "lock-ssh, no ssh.socket: said: '$(cat "$tmp/err")'"
asked "systemctl stop ssh.service" && grep -q "ssh.service was stopped" "$tmp/err" || fail "lock-ssh, no ssh.socket: ssh.service not stopped and checked"
reset; with_sshd; locked; addr 100.101.102.103; : > "$tmp/nft-ssh-fails"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, ssh off, no ssh.socket: exit"
grep -q '^systemctl stop' "$tmp/calls" && fail "lock-ssh, ssh off, no ssh.socket: a stop: $(grep '^systemctl' "$tmp/calls")"
reset; with_sshd; locked; addr 100.101.102.103; : > "$tmp/active.ssh.service"; : > "$tmp/nft-ssh-fails"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, is-active says nothing: exit"
asked "systemctl stop ssh.service" || fail "lock-ssh, is-active says nothing: not stopped (a doubt stops it)"
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; echo enabled > "$tmp/enabled.ssh.socket"; : > "$tmp/nft-ssh-fails"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, ssh.socket on: exit"
asked "systemctl stop ssh.service ssh.socket" && grep -q "ssh.socket was stopped" "$tmp/err" || fail "lock-ssh, ssh.socket on: not stopped and checked: $(cat "$tmp/err")"
reset; with_sshd; locked; addr 100.101.102.103; echo active > "$tmp/active.ssh.service"; : > "$tmp/sshd-fails"
run lock-ssh; [ $? -eq 1 ] || fail "lock-ssh, not valid, no ssh.socket: exit"
grep -q ssh.socket "$tmp/err" && fail "lock-ssh, not valid, no ssh.socket: said: '$(cat "$tmp/err")'"
grep '^systemctl stop' "$tmp/calls" | grep -q ssh.socket && fail "lock-ssh, not valid, no ssh.socket: stopped it"
ok "ssh.socket is stopped and named only when it is on; ssh.service only when it runs or is-active gives no clear answer; a socket that is on is stopped and checked"

# ===== Task 19: Tailscale's own programs that still run are ended before their files are deleted =====

# A card cannot be made read-only again while a deleted file of it is in use.
# The processes are real ones of this test (a sleep); the helper finds them
# through entries of the test's own process directory, $LINK705_PROC.
# prog <exe target>: a sleep whose entry's exe link is the target; its
# number in $pid. stubborn <exe target>: the same, but it ignores TERM.
# Both are started from a subshell, so that they are not jobs of this shell
# and their end is not reported here, under any bash. Every one is noted in
# $started and ended on the way out, if it still runs.
started=""
# end_started: every process this test started that still runs is ended.
end_started() { local p; for p in $started; do kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null; done; started=""; return 0; }
trap 'end_started; rm -rf "$tmp"' EXIT
entry() { mkdir -p "$LINK705_PROC/$pid"; ln -s "$1" "$LINK705_PROC/$pid/exe"; }
prog() { pid=$( (sleep 347 > /dev/null 2>&1 & echo $!) ); started="$started $pid"; entry "$1"; }
stubborn() {
  pid=$( (sh -c "trap '' TERM; exec sleep 349" > /dev/null 2>&1 & echo $!) ); started="$started $pid"; entry "$1"; sleep 0.3
}
# zombie <exe target>: a process that has ended but whose parent (a sleep,
# noted in $started) has not collected it: kill -0 still finds it and KILL
# cannot end it, so it never goes; its entry stays, as the target says.
zombie() {
  local parent
  rm -f "$tmp/zombie-pid"
  parent=$( (sh -c "sleep 0 & echo \$! > '$tmp/zombie-pid'; exec sleep 355" > /dev/null 2>&1 & echo $!) )
  started="$started $parent"
  for _ in $(seq 1 50); do [ -s "$tmp/zombie-pid" ] && break; sleep 0.1; done
  pid=$(cat "$tmp/zombie-pid"); sleep 0.3; entry "$1"
}
alive() { kill -0 "$1" 2>/dev/null; }
finish() { end_started; }
old="$troot/tailscale_1.2.3_arm64"
said_ended() { grep -q -x "tailscale: a Tailscale program was still running; it is ended" "$tmp/err"; }
# gone_at_rm <removal>: the fake rm's note right after that removal says the
# watched process no longer ran.
gone_at_rm() { [ "$(grep -x -F -A 1 -- "rm $1" "$tmp/calls" | sed -n 2p)" = "rm-saw program gone" ]; }
# updated <case>: the update from 1.2.3 to 1.106.5 ended as a successful one does.
updated() {
  [ "$rc" -eq 0 ] || fail "$1: exit $rc: $(cat "$tmp/err") status $(cat "$status")"
  status_is done || fail "$1: status '$(cat "$status")'"
  [ "$(readlink "$cur")" = tailscale_1.106.5_arm64 ] || fail "$1: current -> $(readlink "$cur")"
  card_back "$1"
}
# A sleep that returns at once, first on PATH for one run, so that the
# helper's 6 seconds of looking (TERM, then KILL) take no time.
mkdir -p "$tmp/fast"; printf '#!/bin/sh\nexit 0\n' > "$tmp/fast/sleep"; chmod 0755 "$tmp/fast/sleep"
run_fast() { PATH="$tmp/fast:$PATH" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }

for kind in plain deleted; do
  reset; have 1.2.3
  if [ "$kind" = plain ]; then prog "$old/tailscale"; else prog "$old/tailscale (deleted)"; fi
  echo "$pid" > "$tmp/watch-pid"
  run install; rc=$?
  updated "update, a client of the version before ($kind)"
  alive "$pid" && fail "update, a client of the version before ($kind): still running"
  [ ! -e "$old" ] || fail "update, a client of the version before ($kind): its directory left"
  gone_at_rm "-rf -- $old" || fail "update, a client of the version before ($kind): not ended before the removal: $(grep -A 1 -F "rm -rf -- $old" "$tmp/calls")"
  grep -q -x "close: program gone" "$tmp/calls" && ! grep -q -x "close: program alive" "$tmp/calls" ||
    fail "update, a client of the version before ($kind): still running at the close: $(grep '^close' "$tmp/calls")"
  [ "$(grep -c -x "tailscale: a Tailscale program was still running; it is ended" "$tmp/err")" -eq 1 ] ||
    fail "update, a client of the version before ($kind): not said once: '$(cat "$tmp/err")'"
  finish
done
ok "update: a client still running from the version before (its exe as it is, or ending in ' (deleted)') is ended before that version's directory is removed and before the card is closed; said once; the update succeeds"

reset; have 1.2.3; prog /usr/bin/python3; outside=$pid
prog "$troot/tailscale_1.106.5_arm64/tailscale"; newer=$pid
prog "$old-other/tailscale"; sibling=$pid
prog "$old"; itself=$pid
run install; rc=$?
updated "update, programs not under the version before"
for p in "$outside" "$newer" "$sibling" "$itself"; do alive "$p" || fail "update, programs not under the version before: $p was ended"; done
said_ended && fail "update, programs not under the version before: said '$(cat "$tmp/err")'"
[ ! -e "$old" ] || fail "update, programs not under the version before: its directory left"
finish
ok "update: a program outside Tailscale's tree, one from the new version, one from a directory whose name only begins like the old one's, and the directory itself are left running"

# The helper's parent is this shell ($$): an entry for it under the version
# before, and its stat naming a sleep of the test as its parent, whose entry
# is under the version before too. Neither is signalled.
reset; have 1.2.3; prog "$old/tailscale"; grand=$pid
mkdir -p "$LINK705_PROC/$$"; ln -s "$old/tailscale" "$LINK705_PROC/$$/exe"
printf '%s (bash) S %s 0 0 0\n' "$$" "$grand" > "$LINK705_PROC/$$/stat"
rm -f "$tmp/got-term"; trap ': > "$tmp/got-term"' TERM
run install; rc=$?
trap - TERM
updated "update, the helper's own parents"
[ ! -e "$tmp/got-term" ] || fail "update, the helper's own parents: the helper's parent was sent TERM"
alive "$grand" || fail "update, the helper's own parents: the parent's parent was ended"
said_ended && fail "update, the helper's own parents: said '$(cat "$tmp/err")'"
finish
ok "update: the helper's parent and the parent's parent (by its stat) are never signalled, whatever their exe says"

reset; have 1.2.3; prog "$old/tailscale"; real=$pid
mkdir -p "$LINK705_PROC/self" "$LINK705_PROC/${real}x" "$LINK705_PROC/$real.1"
ln -s "$old/tailscale" "$LINK705_PROC/self/exe"; ln -s "$old/tailscale" "$LINK705_PROC/${real}x/exe"; ln -s "$old/tailscale" "$LINK705_PROC/$real.1/exe"
rm -f "$LINK705_PROC/$real/exe"
run install; rc=$?
updated "update, entries that are not processes of the version before"
alive "$real" || fail "update, entries that are not processes of the version before: $real was ended"
said_ended && fail "update, entries that are not processes of the version before: said '$(cat "$tmp/err")'"
finish
ok "update: entries whose name is not a number and one with no exe change nothing (an empty process directory: every update test above)"

for nothing in missing unreadable; do
  reset; have 1.2.3
  case "$nothing" in
    missing) rm -rf "$LINK705_PROC" ;;
    unreadable) prog "$old/tailscale"; chmod 000 "$LINK705_PROC" ;;
  esac
  run install; rc=$?
  chmod 755 "$LINK705_PROC" 2>/dev/null
  updated "update, the process directory $nothing"
  [ ! -e "$old" ] || fail "update, the process directory $nothing: the old directory left"
  finish
done
ok "update: a process directory that is missing (or a file: the same path) or cannot be read: the update goes on as before"

reset; have 1.2.3; stubborn "$old/tailscale"; echo "$pid" > "$tmp/watch-pid"
t0=$(date +%s); run install; rc=$?; t1=$(date +%s)
updated "update, a client that ignores TERM"
alive "$pid" && fail "update, a client that ignores TERM: still running"
grep -q -x "close: program alive" "$tmp/calls" && fail "update, a client that ignores TERM: running at the close"
[ ! -e "$old" ] || fail "update, a client that ignores TERM: the old directory left"
[ $((t1 - t0)) -ge 3 ] && [ $((t1 - t0)) -lt 12 ] || fail "update, a client that ignores TERM: took $((t1 - t0)) s"
finish
ok "update: a client that ignores TERM is ended by KILL after 3 seconds; the update succeeds"

# The second call: a client started during the removal is ended before the close.
reset; have 1.2.3; echo "$old" > "$tmp/start-on-rm-prog"
run install; rc=$?
[ -s "$tmp/rm-pid" ] || fail "update, a client started during the removal: the fake did not start it: $(grep '^rm' "$tmp/calls")"
started="$started $(cat "$tmp/rm-pid")"
updated "update, a client started during the removal"
alive "$(cat "$tmp/rm-pid")" && fail "update, a client started during the removal: still running"
grep -q -x "close: program gone" "$tmp/calls" && ! grep -q -x "close: program alive" "$tmp/calls" ||
  fail "update, a client started during the removal: running at the close: $(grep '^close' "$tmp/calls")"
finish
reset; have 1.2.3; cli; locked; echo "$troot" > "$tmp/start-on-rm-prog"
run reset; rc=$?
[ -s "$tmp/rm-pid" ] || fail "reset, a client started during the removal: the fake did not start it"
started="$started $(cat "$tmp/rm-pid")"
[ "$rc" -eq 0 ] || fail "reset, a client started during the removal: exit $rc: $(cat "$tmp/err")"
alive "$(cat "$tmp/rm-pid")" && fail "reset, a client started during the removal: still running"
grep -q -x "close: program gone" "$tmp/calls" && ! grep -q -x "close: program alive" "$tmp/calls" ||
  fail "reset, a client started during the removal: running at the close: $(grep '^close' "$tmp/calls")"
card_back "reset, a client started during the removal"
finish
ok "update and reset: a client started while the files are removed is ended after the removal, before the card is closed"

# A program that cannot be ended (a zombie, with a sleep of no time).
reset; have 1.2.3; zombie "$old/tailscale"
run_fast install; rc=$?
updated "update, a program that cannot be ended"
grep -q -x "tailscale: a program of Tailscale 1.2.3 is still running, so its files are left for the next install to clear" "$tmp/err" ||
  fail "update, a program that cannot be ended: not said: '$(cat "$tmp/err")'"
[ -x "$old/tailscaled" ] || fail "update, a program that cannot be ended: the old directory removed"
finish
ok "update: a program of the version before that cannot be ended keeps its directory for the next install; said; the update is done"

reset; have 1.2.3; cli; locked; zombie "$old/tailscale (deleted)"
run_fast reset; rc=$?
[ "$rc" -eq 0 ] || fail "reset, a program that cannot be ended: exit $rc: $(cat "$tmp/err")"
grep -q -x "tailscale: a Tailscale program is still running; Tailscale's program is removed all the same, and the card's restart after the reset ends it" "$tmp/err" ||
  fail "reset, a program that cannot be ended: not said: '$(cat "$tmp/err")'"
[ ! -e "$troot" ] && [ ! -L "$troot" ] || fail "reset, a program that cannot be ended: the program left"
[ "$(grep -c "tailscale: a Tailscale program is still running" "$tmp/err")" -eq 2 ] ||
  fail "reset, a program that cannot be ended: the call after the removal not said in one line: '$(cat "$tmp/err")'"
card_back "reset, a program that cannot be ended"
finish
ok "reset: a Tailscale program that cannot be ended is said, the program removed all the same, and the reset does not fail for it"

reset; have 1.2.3; cli; locked; prog "$troot/tailscale_1.2.3_arm64/tailscale (deleted)"; echo "$pid" > "$tmp/watch-pid"
prog "$root/opt/tailscale-other/tailscale"; other=$pid
run reset; rc=$?
[ "$rc" -eq 0 ] || fail "reset, a client still running: exit $rc: $(cat "$tmp/err")"
alive "$(cat "$tmp/watch-pid")" && fail "reset, a client still running: still running"
alive "$other" || fail "reset, a client still running: a program outside /opt/tailscale was ended"
[ ! -e "$troot" ] || fail "reset, a client still running: the program left"
gone_at_rm "-rf -- $troot $staging" || fail "reset, a client still running: not ended before the removal: $(grep -A 1 -F "rm -rf -- $troot" "$tmp/calls")"
grep -q -x "close: program alive" "$tmp/calls" && fail "reset, a client still running: running at the close"
card_back "reset, a client still running"
finish
ok "reset: a Tailscale program still running is ended before the program is removed and the card closed; one outside /opt/tailscale is left"

# ===== Task 22: no packet filter while Tailscale is switched off =====

# A sleep of a hundredth of a second first on PATH for one run, so that the
# helper's time limits (run_limited looks every 0.1 seconds) pass in a
# tenth of their time; the hanging fakes use the real sleep.
mkdir -p "$tmp/quick"; printf '#!/bin/sh\nexec "%s" 0.01\n' "$real_sleep" > "$tmp/quick/sleep"; chmod 0755 "$tmp/quick/sleep"
run_quick() { PATH="$tmp/quick:$PATH" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
SSH_OFF_LINE="tailscale: SSH is not started: Tailscale is switched off on this card, and SSH is reached through Tailscale only"
# off_card: a joined card, switched on, SSH on it and running, Tailscale
# running, the three tables of the card's own loaded.
off_card() {
  reset; have 1.106.5; cli; with_sshd; locked; net client
  echo active > "$tmp/active.link705-tailscaled"; echo active > "$tmp/active.link705-tailscale-watch"
  echo active > "$tmp/active.ssh.service"; : > "$tmp/nft-web-table"
}
# bench_tables: Tailscale's six leftovers as the bench found them after a
# switch-off (2026-12-13): empty chains that accept, as nft prints them.
bench_tables() {
  local f
  for f in ip ip6; do
    printf 'table %s filter {\n\tchain FORWARD {\n\t\ttype filter hook forward priority filter; policy accept;\n\t}\n\n\tchain INPUT {\n\t\ttype filter hook input priority filter; policy accept;\n\t}\n}\n' "$f" > "$tmp/nft-other.$f.filter"
    printf 'table %s nat {\n\tchain POSTROUTING {\n\t\ttype nat hook postrouting priority srcnat; policy accept;\n\t}\n}\n' "$f" > "$tmp/nft-other.$f.nat"
    printf 'table %s mangle {\n\tchain PREROUTING {\n\t\ttype filter hook prerouting priority mangle; policy accept;\n\t}\n\n\tchain OUTPUT {\n\t\ttype route hook output priority mangle; policy accept;\n\t}\n}\n' "$f" > "$tmp/nft-other.$f.mangle"
  done
}
SIX="ip.filter ip6.filter ip.nat ip6.nat ip.mangle ip6.mangle"
# after <a> <b>: the first call holding <b> comes after the first holding <a>.
after() { local a b; a=$(line_of "$1"); b=$(line_of "$2"); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
# files_of_the_lock: SSH's lock, the sysctl file, the filter's file, the
# drop-ins and the sign-in, as fingerprints.
files_of_the_lock() { lockprint; dropprint; echo "$(mode "$filterf") $(sha "$filterf") $(mode "$tstate") $(sha "$tstate")"; }

# --- off: the kernel's tables taken out ---

off_card; before=$(files_of_the_lock)
run off; rc=$?
[ "$rc" -eq 0 ] || fail "off, joined: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "off, joined: said '$(cat "$tmp/err")'"
w=$(line_of "tailscale-watch once")
after "tailscale-watch once" "systemctl stop ssh.socket ssh.service" || fail "off, joined: SSH not stopped after the watcher's pass: $(cat "$tmp/calls")"
for pair in "systemctl stop ssh.socket ssh.service|systemctl is-active ssh.socket" \
  "systemctl is-active ssh.socket|systemctl is-active ssh.service" \
  "systemctl is-active ssh.service|nft delete table inet link705_ssh" \
  "nft delete table inet link705_ssh|nft -n list table inet link705_ssh" \
  "nft -n list table inet link705_ssh|nft delete table inet link705_tailscale" \
  "nft delete table inet link705_tailscale|nft list table inet link705_tailscale" \
  "nft list table inet link705_tailscale|nft delete table inet link705_web" \
  "nft delete table inet link705_web|nft list table inet link705_web"; do
  after "${pair%|*}" "${pair#*|}" || fail "off, joined: '${pair%|*}' not before '${pair#*|}': $(cat "$tmp/calls")"
done
after "systemctl is-active ssh.service" "nft " || fail "off, joined: nft ran before SSH was asked: $(cat "$tmp/calls")"
[ ! -e "$tmp/nft-ssh-table" ] && [ ! -e "$tmp/nft-table" ] && [ ! -e "$tmp/nft-web-table" ] || fail "off, joined: a table left: $(ls "$tmp" | grep nft-)"
[ "$(cat "$tmp/active.ssh.service")" = inactive ] || fail "off, joined: ssh still running"
[ "$(files_of_the_lock)" = "$before" ] || fail "off, joined: a file of the lock changed"
tail -n +"$w" "$tmp/calls" | grep -q -E '^(mount|chown|sync) ' && fail "off, joined: the step wrote to the card: $(tail -n +"$w" "$tmp/calls")"
grep -q -E '^systemctl (disable|enable|daemon-reload|start)' <(tail -n +"$w" "$tmp/calls") && fail "off, joined: the step changed a unit: $(tail -n +"$w" "$tmp/calls")"
asked "sysctl" && fail "off, joined: sysctl run: $(grep '^sysctl' "$tmp/calls")"
card_back "off, joined"
ok "off on a joined card: after the watcher's pass SSH's two units stopped and asked, then SSH's table, the filter and the pages' table deleted and checked, in that order; exit 0, nothing said; the lock, the filter's file, the sysctl file, the drop-ins and the sign-in unchanged, nothing written by the step"

for how in active cut; do
  off_card; before=$(files_of_the_lock)
  case "$how" in
    active) : > "$tmp/stop-fails.ssh.service"; run off; rc=$? ;;
    cut) : > "$tmp/hangs.is-active.ssh.service"; t0=$(date +%s); run_quick off; rc=$?; t1=$(date +%s)
      [ $((t1 - t0)) -lt 5 ] || fail "off, SSH's question cut: took $((t1 - t0)) s" ;;
  esac
  [ "$rc" -eq 1 ] || fail "off, SSH $how: exit $rc"
  asked "nft delete table inet link705_ssh" && fail "off, SSH $how: SSH's table deleted: $(cat "$tmp/calls")"
  [ -e "$tmp/nft-ssh-table" ] || fail "off, SSH $how: SSH's table gone"
  grep -q -x "tailscale: SSH could not be stopped, so its packet filter stays loaded" "$tmp/err" || fail "off, SSH $how: said '$(cat "$tmp/err")'"
  [ ! -e "$tmp/nft-table" ] && [ ! -e "$tmp/nft-web-table" ] || fail "off, SSH $how: the filter or the pages' table left"
  [ "$(files_of_the_lock)" = "$before" ] || fail "off, SSH $how: a file of the lock changed"
done
off_card; : > "$tmp/stop-fails.ssh.socket"; echo active > "$tmp/active.ssh.socket"
run off; [ $? -eq 1 ] && [ -e "$tmp/nft-ssh-table" ] || fail "off, ssh.socket still active: SSH's table deleted or exit 0"
for word in activating deactivating reloading; do
  off_card; : > "$tmp/stop-fails.ssh.service"; echo "$word" > "$tmp/active.ssh.service"
  run off; [ $? -eq 1 ] && [ -e "$tmp/nft-ssh-table" ] || fail "off, ssh.service $word: SSH's table deleted or exit 0"
done
off_card; : > "$tmp/stop-fails.ssh.service"; echo unknown > "$tmp/active.ssh.service"
run off; [ $? -eq 0 ] && [ ! -e "$tmp/nft-ssh-table" ] || fail "off, ssh.service unknown to systemd: exit $?, SSH's table '$(cat "$tmp/nft-ssh-table" 2>/dev/null)'"
ok "off: SSH still active after the stop (ssh.service or ssh.socket, also activating, deactivating, reloading), or systemctl cut at the question: SSH's table stays, said, exit 1, the filter and the pages' table deleted; a unit systemd does not know is not active"

off_card; : > "$tmp/stop-fails.link705-tailscaled"; bench_tables
run off; rc=$?
[ "$rc" -eq 1 ] || fail "off, tailscaled still running: exit $rc"
[ -e "$tmp/nft-table" ] && [ -e "$tmp/nft-web-table" ] || fail "off, tailscaled still running: the filter or the pages' table deleted"
asked "nft delete table inet link705_tailscale" && fail "off, tailscaled still running: the filter deleted"
asked "nft delete table inet link705_web" && fail "off, tailscaled still running: the pages' table deleted"
grep -q '^nft list table ip' "$tmp/calls" && fail "off, tailscaled still running: Tailscale's tables asked: $(cat "$tmp/calls")"
for t in $SIX; do [ -e "$tmp/nft-other.$t" ] || fail "off, tailscaled still running: $t deleted"; done
grep -q -x "tailscale: Tailscale is still running, so its packet filter tables stay loaded" "$tmp/err" || fail "off, tailscaled still running: said '$(cat "$tmp/err")'"
[ ! -e "$tmp/nft-ssh-table" ] || fail "off, tailscaled still running: SSH's table left (SSH was stopped)"
ok "off: tailscaled still running: the filter, the pages' table and Tailscale's six left, said, exit 1; SSH's table deleted once SSH is stopped"

off_card; bench_tables
run off; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "off, the bench's six: exit $rc, said '$(cat "$tmp/err")'"
for t in $SIX; do
  f=${t%%.*}; n=${t#*.}
  after "nft list table $f $n" "nft delete table $f $n" || fail "off, the bench's six: $f $n not listed, then deleted: $(cat "$tmp/calls")"
  [ "$(grep -c -x "nft list table $f $n" "$tmp/calls")" -eq 2 ] || fail "off, the bench's six: $f $n not listed again after the delete"
  [ ! -e "$tmp/nft-other.$t" ] || fail "off, the bench's six: $f $n left"
done
ok "off: each of the six tables Tailscale leaves (empty chains that accept) is listed, deleted and checked gone; exit 0"

off_card; bench_tables
printf 'table ip filter {\n\tchain FORWARD {\n\t\ttype filter hook forward priority filter; policy accept;\n\t}\n\n\tchain INPUT {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname "eth0" accept\n\t}\n}\n' > "$tmp/nft-other.ip.filter"
printf 'table ip6 nat {\n\tchain POSTROUTING {\n\t\ttype nat hook postrouting priority srcnat; policy drop;\n\t}\n}\n' > "$tmp/nft-other.ip6.nat"
printf 'table ip mangle {\n\tset blocked {\n\t\ttype ipv4_addr\n\t}\n\n\tchain PREROUTING {\n\t\ttype filter hook prerouting priority mangle; policy accept;\n\t}\n}\n' > "$tmp/nft-other.ip.mangle"
grep -q 'iifname "eth0" accept' "$tmp/nft-other.ip.filter" || fail "off, the owner's tables: the test's rule not written"
run off; rc=$?
[ "$rc" -eq 0 ] || fail "off, the owner's tables: exit $rc: $(cat "$tmp/err")"
for t in ip.filter ip6.nat ip.mangle; do
  f=${t%%.*}; n=${t#*.}
  [ -e "$tmp/nft-other.$t" ] || fail "off, the owner's tables: $f $n deleted"
  asked "nft delete table $f $n" && fail "off, the owner's tables: $f $n deleted"
  [ "$(grep -c -x "tailscale: the packet filter table $f $n holds rules that are not this card's; it is left as it is" "$tmp/err")" -eq 1 ] ||
    fail "off, the owner's tables: $f $n not said once: '$(cat "$tmp/err")'"
done
for t in ip6.filter ip.nat ip6.mangle; do [ ! -e "$tmp/nft-other.$t" ] || fail "off, the owner's tables: $t left"; done
ok "off: a table of those names with a rule, a chain that drops or a set is left, said once, not a failure; the others deleted"

off_card; bench_tables; : > "$tmp/nft-other-hangs.ip.filter"
t0=$(date +%s); run_quick off; rc=$?; t1=$(date +%s)
[ "$rc" -eq 1 ] || fail "off, a listing cut: exit $rc"
[ -e "$tmp/nft-other.ip.filter" ] || fail "off, a listing cut: ip filter deleted"
for t in ip6.filter ip.nat ip6.nat ip.mangle ip6.mangle; do [ ! -e "$tmp/nft-other.$t" ] || fail "off, a listing cut: $t left"; done
grep -q "tailscale: the packet filter table ip filter could not be listed" "$tmp/err" || fail "off, a listing cut: not said: '$(cat "$tmp/err")'"
[ $((t1 - t0)) -lt 10 ] || fail "off, a listing cut: took $((t1 - t0)) s"
ok "off: a listing of one of Tailscale's tables that cannot be had in time: that one left, said, exit 1; the others deleted"

off_card; run off; rc=$?
[ "$rc" -eq 0 ] || fail "off, none of the six: exit $rc"
grep -q '^nft delete table ip' "$tmp/calls" && fail "off, none of the six: a delete: $(cat "$tmp/calls")"
: > "$tmp/calls"; run off; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "off a second time: exit $rc, said '$(cat "$tmp/err")'"
grep -q '^nft delete table ip' "$tmp/calls" && fail "off a second time: a delete of Tailscale's"
ok "off: no such table: no delete, nothing said; off a second time finds nothing and exits 0"

reset; have 1.106.5; cli; with_sshd; switch_on; echo active > "$tmp/active.ssh.service"
ssh_text 22 > "$tmp/nft-ssh-table"; : > "$tmp/nft-web-table"; bench_tables
run off; rc=$?
[ "$rc" -eq 0 ] || fail "off, not joined: exit $rc: $(cat "$tmp/err")"
grep '^systemctl' "$tmp/calls" | grep -q ssh && fail "off, not joined: SSH asked or stopped: $(grep '^systemctl' "$tmp/calls")"
[ ! -e "$tmp/nft-ssh-table" ] && [ ! -e "$tmp/nft-web-table" ] || fail "off, not joined: a table left"
for t in $SIX; do [ ! -e "$tmp/nft-other.$t" ] || fail "off, not joined: $t left"; done
[ "$(cat "$tmp/active.ssh.service")" = active ] || fail "off, not joined: ssh stopped"
reset; have 1.106.5; cli; locked; echo active > "$tmp/active.ssh.service"
run off; rc=$?
[ "$rc" -eq 0 ] || fail "off, joined without sshd: exit $rc: $(cat "$tmp/err")"
grep '^systemctl' "$tmp/calls" | grep -q ssh && fail "off, joined without sshd: SSH asked or stopped"
[ ! -e "$tmp/nft-ssh-table" ] && [ ! -e "$tmp/nft-table" ] || fail "off, joined without sshd: a table left"
ok "off on a card that has not joined, or joined without sshd: SSH neither stopped nor asked, the tables deleted, exit 0"

# --- on: SSH started again ---

reset; have 1.106.5; cli; with_sshd; locked; rm -f "$switch"; echo enabled > "$tmp/enabled.ssh.service"
run on; rc=$?
[ "$rc" -eq 0 ] || fail "on, joined: exit $rc: $(cat "$tmp/err")"
after "systemctl start --no-block link705-tailscaled link705-tailscale-watch" "systemctl start --no-block ssh.service" ||
  fail "on, joined: ssh.service not started after the daemon: $(cat "$tmp/calls")"
grep -q -x "systemctl start --no-block ssh.service" "$tmp/calls" || fail "on, joined: not exactly ssh.service started: $(grep '^systemctl' "$tmp/calls")"
grep '^systemctl start' "$tmp/calls" | grep -q ssh.socket && fail "on, joined: ssh.socket started"
grep -q -E '^systemctl (enable|disable) .*ssh' "$tmp/calls" && fail "on, joined: SSH enabled or disabled"
reset; have 1.106.5; cli; with_sshd; locked; rm -f "$switch"
run on; [ $? -eq 0 ] || fail "on, joined, SSH not enabled: exit"
grep -q '^systemctl start --no-block ssh' "$tmp/calls" && fail "on, joined, SSH not enabled: SSH started"
reset; have 1.106.5; cli; with_sshd; locked; rm -f "$switch"; echo enabled > "$tmp/enabled.ssh.service"; echo enabled > "$tmp/enabled.ssh.socket"
: > "$tmp/hangs.is-enabled.ssh.service"; : > "$tmp/hangs.is-enabled.ssh.socket"
t0=$(date +%s); run_quick on; rc=$?; t1=$(date +%s)
[ "$rc" -eq 0 ] || fail "on, is-enabled cut: exit $rc"
grep -q '^systemctl start --no-block ssh' "$tmp/calls" && fail "on, is-enabled cut: SSH started"
grep -q "ssh.service" "$tmp/err" && grep -q "ssh.socket" "$tmp/err" || fail "on, is-enabled cut: not said: '$(cat "$tmp/err")'"
[ $((t1 - t0)) -lt 5 ] || fail "on, is-enabled cut: took $((t1 - t0)) s"
reset; have 1.106.5; cli; with_sshd; echo enabled > "$tmp/enabled.ssh.service"
run on; [ $? -eq 0 ] || fail "on, not joined: exit"
grep '^systemctl' "$tmp/calls" | grep -q ssh && fail "on, not joined: SSH asked: $(grep '^systemctl' "$tmp/calls")"
ok "on: on a joined card the SSH units that are enabled are started (--no-block) after the daemon; none enabled: none; is-enabled cut: none, said, exit 0; not joined: SSH not asked"

# --- ssh-may-run and ssh-filter with the switch off ---

reset; run ssh-may-run; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] && [ ! -s "$tmp/err" ] || fail "ssh-may-run, not joined: exit $rc, '$(cat "$tmp/calls" "$tmp/err")'"
reset; with_sshd; locked; run ssh-may-run; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] && [ ! -s "$tmp/err" ] || fail "ssh-may-run, joined, on: exit $rc, '$(cat "$tmp/calls" "$tmp/err")'"
for sw in off missing unreadable; do
  reset; with_sshd; locked
  case "$sw" in off) echo off > "$switch" ;; missing) rm -f "$switch" ;; unreadable) chmod 000 "$switch" ;; esac
  run ssh-may-run; rc=$?
  chmod 644 "$switch" 2>/dev/null
  [ "$rc" -eq 1 ] || fail "ssh-may-run, joined, switch $sw: exit $rc"
  [ "$(cat "$tmp/err")" = "$SSH_OFF_LINE" ] || fail "ssh-may-run, joined, switch $sw: said '$(cat "$tmp/err")'"
  [ ! -s "$tmp/calls" ] || fail "ssh-may-run, joined, switch $sw: ran '$(cat "$tmp/calls")'"
  [ -z "$(ls -A "$run_dir" 2>/dev/null)" ] || fail "ssh-may-run, joined, switch $sw: wrote $(ls "$run_dir")"
done
grep -q 'ssh-may-run' "$repo/deploy/link705-web.sudoers" && fail "ssh-may-run in the sudoers file"
grep -q 'ssh-may-run' "$repo/web/link705web/card.py" && fail "ssh-may-run in card.py"
ok "ssh-may-run: 0 on a card that has not joined and on a joined card switched on; 1 on a joined card whose switch is off, missing or unreadable, with the line; it runs nothing and writes nothing; not the pages'"

for sw in off missing; do
  reset; with_sshd; locked; rm -f "$tmp/nft-ssh-table"
  case "$sw" in off) echo off > "$switch" ;; missing) rm -f "$switch" ;; esac
  run ssh-filter; rc=$?
  [ "$rc" -eq 1 ] || fail "ssh-filter, joined, switch $sw: exit $rc"
  [ "$(cat "$tmp/err")" = "$SSH_OFF_LINE" ] || fail "ssh-filter, joined, switch $sw: said '$(cat "$tmp/err")'"
  [ ! -s "$tmp/calls" ] || fail "ssh-filter, joined, switch $sw: ran '$(cat "$tmp/calls")'"
  [ ! -e "$tmp/nft-ssh-table" ] || fail "ssh-filter, joined, switch $sw: SSH's table loaded"
done
ok "ssh-filter on a joined card whose switch is off: exit 1, the line, nothing run, nothing loaded (switched on: the tests above)"

# --- the drop-ins ---

[ "$(dropin_text Service)" = "# Link-705: on a card that has joined Tailscale, SSH starts only while Tailscale
# is switched on, and only once the card's packet filter drops SSH from elsewhere.
[Service]
ExecCondition=/usr/local/lib/link705/tailscale ssh-may-run
ExecStartPre=/usr/local/lib/link705/tailscale ssh-filter" ] || fail "the test's own ssh.service drop-in text"
[ "$(dropin_text Socket)" = "# Link-705: on a card that has joined Tailscale, SSH starts only while Tailscale
# is switched on, and only once the card's packet filter drops SSH from elsewhere.
[Socket]
ExecStartPre=/usr/local/lib/link705/tailscale ssh-filter" ] || fail "the test's own ssh.socket drop-in text"
reset; with_sshd; locked; addr 100.101.102.103; rm -f "$svcd" "$sockd"
run lock-ssh || fail "lock-ssh, the drop-ins missing: exit $?: $(cat "$tmp/err")"
dropins_right || fail "lock-ssh, the drop-ins missing: not written word for word: $(cat "$svcd" "$sockd" 2>&1)"
[ "$(grep -c '^systemctl daemon-reload' "$tmp/calls")" -eq 1 ] || fail "lock-ssh, the drop-ins missing: not one daemon-reload"
reset; with_sshd; locked; addr 100.101.102.103; old_dropin_text Service > "$svcd"; old_dropin_text Socket > "$sockd"
run lock-ssh || fail "lock-ssh, an earlier build's drop-ins: exit $?: $(cat "$tmp/err")"
dropins_right || fail "lock-ssh, an earlier build's drop-ins: not rewritten: $(cat "$svcd" "$sockd")"
[ "$(grep -c '^systemctl daemon-reload' "$tmp/calls")" -eq 1 ] || fail "lock-ssh, an earlier build's drop-ins: not one daemon-reload"
reset; with_sshd; locked; addr 100.101.102.103; old_dropin_text Service > "$svcd"
run lock-ssh || fail "lock-ssh, an earlier build's ssh.service drop-in: exit $?"
dropins_right && [ "$(grep -c '^systemctl daemon-reload' "$tmp/calls")" -eq 1 ] || fail "lock-ssh, an earlier build's ssh.service drop-in: not rewritten with one daemon-reload"
reset; with_sshd; locked; addr 100.101.102.103; dbefore=$(dropprint)
run lock-ssh || fail "lock-ssh, today's drop-ins: exit $?"
asked "daemon-reload" && fail "lock-ssh, today's drop-ins: daemon-reload"
grep -q -F "$svcd." "$tmp/calls" && fail "lock-ssh, today's drop-ins: written again"
[ "$(dropprint)" = "$dbefore" ] || fail "lock-ssh, today's drop-ins: changed"
ok "the drop-ins: ssh.service's holds ExecCondition=ssh-may-run before ExecStartPre=ssh-filter, ssh.socket's the step alone; lock-ssh writes missing ones and rewrites an earlier build's, with one daemon-reload; today's are not written again"

dt() { sed -n '/^dropin_text() {/,/^}/p' "$1"; }
[ -n "$(dt "$script")" ] && [ "$(dt "$script")" = "$(dt "$repo/deploy/helpers/tailscale-watch.sh")" ] ||
  fail "dropin_text differs between tailscale.sh and tailscale-watch.sh"
ok "dropin_text is the same text in tailscale.sh and tailscale-watch.sh"

# ===== Task 22, fix round 1 =====

# A. Open SSH sessions survive a stop of ssh.service (KillMode=process, seen
# on the card): every process of SSH's server is ended before SSH's table
# goes. The processes are the test's own sleeps behind entries of its
# process directory, as Task 19's tests make them.
SESSION_LINE="tailscale: an SSH session was still open; it is ended"
STOPPED_NOT="tailscale: SSH could not be stopped, so its packet filter stays loaded"
off_card; prog /usr/lib/openssh/sshd-session; echo "$pid" > "$tmp/watch-pid"
run_quick off; rc=$?
[ "$rc" -eq 0 ] || fail "off, an open session: exit $rc: $(cat "$tmp/err")"
alive "$pid" && fail "off, an open session: still running"
[ "$(grep -x -F -A 1 "nft delete table inet link705_ssh" "$tmp/calls" | sed -n 2p)" = "nft-saw program gone" ] ||
  fail "off, an open session: not ended before SSH's table was deleted: $(cat "$tmp/calls")"
after "systemctl is-active ssh.service" "nft delete table inet link705_ssh" || fail "off, an open session: order"
grep -q -x "$SESSION_LINE" "$tmp/err" || fail "off, an open session: not said: '$(cat "$tmp/err")'"
[ ! -e "$tmp/nft-ssh-table" ] || fail "off, an open session: SSH's table left"
asked "sysctl" && fail "off, an open session: sysctl run"
rm -f "$tmp/watch-pid"; finish
for exe in /usr/sbin/sshd "/usr/lib/openssh/sshd-auth (deleted)"; do
  off_card; prog "$exe"
  run_quick off; rc=$?
  [ "$rc" -eq 0 ] && ! alive "$pid" && [ ! -e "$tmp/nft-ssh-table" ] || fail "off, $exe: exit $rc, not ended or the table left"
  finish
done
ok "off on a joined card: a process of SSH's server (sshd, sshd-session, sshd-auth, also deleted) still running after the stop is ended before SSH's table is deleted; said"

off_card; zombie /usr/lib/openssh/sshd-session
run_quick off; rc=$?
[ "$rc" -eq 1 ] || fail "off, a session that cannot be ended: exit $rc"
[ -e "$tmp/nft-ssh-table" ] || fail "off, a session that cannot be ended: SSH's table deleted"
asked "nft delete table inet link705_ssh" && fail "off, a session that cannot be ended: SSH's table deleted"
grep -q -x "$STOPPED_NOT" "$tmp/err" || fail "off, a session that cannot be ended: said '$(cat "$tmp/err")'"
[ ! -e "$tmp/nft-table" ] && [ ! -e "$tmp/nft-web-table" ] || fail "off, a session that cannot be ended: the other tables left"
asked "sysctl" && fail "off, a session that cannot be ended: sysctl run"
finish
ok "off: an SSH process that cannot be ended keeps SSH's table, said, exit 1; the other tables deleted"

off_card; mkdir -p "$LINK705_PROC/$$"; ln -s /usr/lib/openssh/sshd-session "$LINK705_PROC/$$/exe"
rm -f "$tmp/got-term"; trap ': > "$tmp/got-term"' TERM
run_quick off; rc=$?
trap - TERM
[ ! -e "$tmp/got-term" ] || fail "off, run from an SSH session: the helper's parent was sent TERM"
[ "$rc" -eq 1 ] && [ -e "$tmp/nft-ssh-table" ] || fail "off, run from an SSH session: exit $rc, SSH's table '$(ls "$tmp" | grep nft-ssh)'"
grep -q -x "$STOPPED_NOT" "$tmp/err" || fail "off, run from an SSH session: said '$(cat "$tmp/err")'"
ok "off run from an SSH session: the helper's parent is not signalled, and SSH's table stays (exit 1)"

off_card; prog /usr/sbin/sshdx; a=$pid; prog /opt/mysshd; b=$pid
run_quick off; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$tmp/nft-ssh-table" ] || fail "off, sshdx and mysshd: exit $rc or the table left"
alive "$a" && alive "$b" || fail "off, sshdx and mysshd: one was ended"
grep -q -F "$SESSION_LINE" "$tmp/err" && fail "off, sshdx and mysshd: said '$(cat "$tmp/err")'"
finish
reset; have 1.106.5; cli; with_sshd; switch_on; prog /usr/lib/openssh/sshd-session
run_quick off; rc=$?
[ "$rc" -eq 0 ] && alive "$pid" || fail "off, not joined: exit $rc, or SSH's process ended"
finish
ok "off: programs named sshdx or mysshd are not touched; on a card that has not joined no SSH process is ended"

# B. nft's own remarks in a listing; a listing of 64 KiB or more.
WARN="# Warning: table ip filter is managed by iptables-nft, do not touch!"
off_card; bench_tables; { echo "$WARN"; cat "$tmp/nft-other.ip.filter"; } > "$tmp/x" && mv "$tmp/x" "$tmp/nft-other.ip.filter"
run off; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$tmp/nft-other.ip.filter" ] || fail "off, a remark first: exit $rc, or left: $(cat "$tmp/err")"
off_card; bench_tables
{ echo "$WARN"; printf 'table ip filter {\n\tchain INPUT {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname "eth0" accept\n\t}\n}\n'; } > "$tmp/nft-other.ip.filter"
run off; rc=$?
[ "$rc" -eq 0 ] && [ -e "$tmp/nft-other.ip.filter" ] || fail "off, a remark and a rule: exit $rc, or deleted"
grep -q -x "tailscale: the packet filter table ip filter holds rules that are not this card's; it is left as it is" "$tmp/err" || fail "off, a remark and a rule: said '$(cat "$tmp/err")'"
off_card; bench_tables
# Exactly 65536 bytes of whole lines, the last "}": a reader that read only
# the first 64 KiB would see a whole, empty table.
{ printf 'table ip nat {\n'; i=0; while [ "$i" -lt 800 ]; do printf '\tchain C%s {\n\t\ttype nat hook postrouting priority srcnat; policy accept;\n\t}\n' "$i"; i=$((i + 1)); done; } > "$tmp/x"
n=$((65536 - 2 - $(wc -c < "$tmp/x"))); { cat "$tmp/x"; head -c "$n" /dev/zero | tr '\0' '\n'; printf '}\n'; } > "$tmp/nft-other.ip.nat"; rm -f "$tmp/x"
[ "$(wc -c < "$tmp/nft-other.ip.nat")" -eq 65536 ] || fail "off, 64 KiB: the test's listing is not 65536 bytes"
run off; rc=$?
[ "$rc" -eq 0 ] && [ -e "$tmp/nft-other.ip.nat" ] || fail "off, 64 KiB of empty chains: exit $rc, or deleted"
asked "sysctl" && fail "off, 64 KiB: sysctl run"
grep -q -x "tailscale: the packet filter table ip nat holds rules that are not this card's; it is left as it is" "$tmp/err" || fail "off, 64 KiB: said '$(cat "$tmp/err")'"
ok "off: nft's remark lines (#) are passed over: an empty leftover with one is deleted, one with a rule is left; a listing of 64 KiB or more is left, said"

# C. The minors.
off_card; : > "$tmp/hangs.stop.ssh.socket"
run_quick off; rc=$?
[ "$rc" -eq 1 ] && [ -e "$tmp/nft-ssh-table" ] || fail "off, the stop of SSH cut: exit $rc, or SSH's table deleted"
grep -q -x "$STOPPED_NOT" "$tmp/err" || fail "off, the stop of SSH cut: said '$(cat "$tmp/err")'"
asked "sysctl" && fail "off, the stop of SSH cut: sysctl run"
off_card; chmod 0555 "$(dirname "$switch")"
run off; rc=$?
chmod 0755 "$(dirname "$switch")"
[ "$rc" -eq 1 ] && [ -e "$switch" ] || fail "off, the switch not removed: exit $rc, or the switch gone"
grep '^systemctl' "$tmp/calls" | grep -q ssh && fail "off, the switch not removed: SSH stopped or asked"
asked "nft " && fail "off, the switch not removed: nft run: $(grep '^nft' "$tmp/calls")"
[ -e "$tmp/nft-ssh-table" ] && [ -e "$tmp/nft-table" ] && [ -e "$tmp/nft-web-table" ] || fail "off, the switch not removed: a table deleted"
reset; have 1.106.5; cli; with_sshd; locked; rm -f "$switch"; echo enabled > "$tmp/enabled.ssh.service"; : > "$tmp/start-fails"
run on; rc=$?
[ "$rc" -eq 1 ] || fail "on, the daemon's start fails: exit $rc"
grep -q -x "tailscale: Tailscale is switched on, but could not be started now" "$tmp/err" || fail "on, the daemon's start fails: said '$(cat "$tmp/err")'"
asked "systemctl start --no-block ssh.service" || fail "on, the daemon's start fails: SSH not started: $(grep '^systemctl' "$tmp/calls")"
ok "off: a stop of SSH that is cut keeps SSH's table, exit 1; a switch that could not be removed: SSH not touched and no table deleted, exit 1; on: SSH is started also when the daemon's start failed, its exit and line as before"

# ===== Task 22, fix round 2 =====

# A process of SSH's server that starts after the first walk looked: the
# walk's own wait (sleep 0.2) starts it, through a sleep double that, while
# $tmp/late-exe names a target, starts a sleep of its own with an entry for
# that target in the process directory, notes its number in $tmp/late-pid
# and removes the flag; every other sleep is a short one, as run_quick's.
mkdir -p "$tmp/late"
cat > "$tmp/late/sleep" <<LATE
#!/bin/sh
if [ "\$1" = 0.2 ] && [ -s "$tmp/late-exe" ]; then
  p=\$( ("$real_sleep" 359 > /dev/null 2>&1 & echo \$!) )
  mkdir -p "$LINK705_PROC/\$p"; ln -s "\$(cat "$tmp/late-exe")" "$LINK705_PROC/\$p/exe"
  echo "\$p" > "$tmp/late-pid"; rm -f "$tmp/late-exe"
fi
exec "$real_sleep" 0.01
LATE
chmod 0755 "$tmp/late/sleep"
run_late() { PATH="$tmp/late:$PATH" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; }
off_card; stubborn /usr/lib/openssh/sshd-session; first=$pid
rm -f "$tmp/late-pid"; echo /usr/lib/openssh/sshd-session > "$tmp/late-exe"
run_late off; rc=$?
[ -s "$tmp/late-pid" ] || fail "off, a session started after the first walk: the test's late process was not started"
late=$(cat "$tmp/late-pid"); started="$started $late"
[ "$rc" -eq 1 ] || fail "off, a session started after the first walk: exit $rc: $(cat "$tmp/err")"
[ -e "$tmp/nft-ssh-table" ] || fail "off, a session started after the first walk: SSH's table deleted"
grep -q -x "$STOPPED_NOT" "$tmp/err" || fail "off, a session started after the first walk: said '$(cat "$tmp/err")'"
alive "$first" && fail "off, a session started after the first walk: the first one still runs"
alive "$late" && fail "off, a session started after the first walk: the late one still runs"
run_quick off; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$tmp/nft-ssh-table" ] || fail "off again: exit $rc, or SSH's table left: $(cat "$tmp/err")"
finish
ok "off: a process of SSH's server started after the first walk is found by a second walk and ended, SSH's table stays, exit 1; the next off deletes it, exit 0"
