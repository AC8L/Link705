#!/usr/bin/env bash
# tailscale <verb>: Tailscale on the card, on request. Tailscale is not part
# of the image: the card downloads Tailscale's static archive for arm64 from
# pkgs.tailscale.com when the Install button on the Tailscale tab is pressed,
# in the manner qft8-fetch does it for qFT8.
#
#   check  looks up the latest stable version of Tailscale (TarballsVersion in
#          https://pkgs.tailscale.com/stable/?mode=json, read by python3) and
#          remembers the answer in $LINK705_RUN/tailscale-latest: one line, or
#          empty when it could not be looked up or is not a version; the
#          file's modification time is when. Prints it.
#   install installs the latest version, or updates to it. When the lookup
#          fails and no usable version is in use, the version this card was
#          tested with (tailscale.version) is installed if its archive can be
#          downloaded; with a usable version in use, the run fails and nothing
#          is downloaded, stopped or changed: a lookup that fails never takes
#          the card back to an older version. The archive
#          tailscale_<version>_arm64.tgz is downloaded into the staging
#          directory on the card (the card's /tmp is in memory, and the
#          archive is 38 MB), checked against the checksum shipped with the
#          card (tailscale.sha256) for the tested version, against the
#          archive's own <archive>.sha256 from the same place for any other
#          (64 hex characters and nothing else), and unpacked there. Only
#          tailscale and tailscaled, plain executable files, go to
#          /opt/tailscale/tailscale_<version>_arm64/, owned by root, mode 755.
#          tailscaled --version must run, within TAILSCALE_RUN_LIMIT seconds
#          (30), and name the version on its first line (the version alone,
#          or followed by - and more). The files are synced to the card, then
#          the directory is renamed and the link /opt/tailscale/current is
#          pointed at it, through a new link and a rename, and synced again,
#          so that after a power cut it points at a complete version or at
#          nothing. On an update, link705-tailscaled is restarted when it was
#          running, and only then is the version before removed; if it does
#          not start, current goes back to the version before, which is
#          started again, and the new one is removed. If the version before
#          does not start either, the unit is stopped before the new
#          directory is removed; if it cannot be stopped, the new directory is
#          left on the card for the next install to clear (a running
#          program's files are never deleted). After a successful install
#          with the switch on, when link705-tailscaled was not running (a
#          first install), systemd is asked to start it (--no-block; its
#          may-run decides).
#          Usable means: current names a version whose tailscaled runs and
#          names that version, by the rule above. A usable version that is
#          the latest or newer is up to date: nothing is downloaded, and the
#          card is opened only to clear the leftovers of a run that was cut
#          short (everything in staging, every version directory or .new that
#          current does not name), if there are any. A version in use that is
#          not usable is installed again. Wants 150 MB free.
#   start-install asks systemd to do "install" (link705-tailscale-fetch.service),
#          so that the work outlives the page's request. It makes the refusal
#          install makes (another install in progress), sets the status to
#          "downloading", starts the unit and returns at once.
# There is no verb that removes Tailscale (2026-12-13): once installed it is
# updated by install and switched off by off; only reset, the factory reset,
# takes it off the card.
#
# The switch and the join:
#   on     the switch file /etc/link705/tailscale says "on" (644), and
#          link705-tailscaled and link705-tailscale-watch are enabled, with
#          the card open; once it is closed both are started (not waited for).
#          Then, on a joined card that has sshd, those of ssh.service and
#          ssh.socket that systemctl is-enabled calls "enabled" (within 5
#          seconds each; a doubt starts nothing and is said) are started
#          (--no-block): off stopped them; also when the start of the daemon
#          and the watcher failed. Nothing is enabled or disabled, and
#          on's exit status does not depend on it.
#   off    both disabled and the switch file removed (card open), then both
#          stopped, tailscale-connected removed, and one pass of
#          tailscale-watch run so that the bridge goes back at once and
#          the pages' rule, when the watcher may have loaded it, is deleted
#          (a missing tailscale-watch is no failure). Then the kernel's
#          tables (Task 22: with the switch off the card runs no packet
#          filter, as 1.0), skipped while the switch could not be taken off:
#          on a joined card that has sshd, ssh.socket and ssh.service stopped
#          (within 10 seconds) and each asked (is-active, within 5), then
#          every process of SSH's server (a program named sshd or sshd-*:
#          open sessions survive the stop) ended; inet link705_ssh deleted
#          only when both are clearly not active and none of those processes
#          is left, or the card has not joined or has no sshd
#          (else it stays, said: SSH's rule fails closed); inet
#          link705_tailscale and inet link705_web deleted, and Tailscale's six
#          leftover tables (ip and ip6 filter, nat and mangle) deleted when
#          every chain in them is empty and accepts (nft's # remarks passed
#          over, a listing under 64 KiB), all only while tailscaled
#          is not running; a leftover with anything else in it is the
#          owner's, left and said. Every delete is checked; each failure is
#          said and makes the exit 1. The program, the saved sign-in, SSH's
#          lock, the filter's file and the drop-ins stay: nothing on the card
#          is written by this step.
#   connect starts the one-time sign-in: refused (exit 2) when the card has
#          joined already (tailscale.state is there: "this card has already
#          joined a Tailscale network; a factory reset allows another"), the
#          switch is off, Tailscale is not installed, $LINK705_RUN/net is not
#          "client", or a sign-in is running. Otherwise link705-tailscaled
#          (when it is not running) and link705-tailscale-up are started, in
#          one call, neither waited for: the sign-in unit is ordered after
#          tailscaled, so tailscale up runs once tailscaled is ready.
#          Prints nothing: the pages read the sign-in link from card-state.
#   up     link705-tailscale-up's command, not the pages': runs
#          tailscale up --accept-dns=false --accept-routes=false --ssh=false
#          --hostname=<name> --timeout=600s, the name being the bridge's
#          (QFT8_BRIDGE_NAME, the last line counting, when it is a host name)
#          or the card's own (bridge-name-default). Refused once joined.
#   save   the watcher's, once the card has joined: only when the switch is
#          on, tailscale.state is not there, tailscaled's state in memory
#          (/run/link705-tailscale/tailscaled.state) is a plain, non-empty
#          file and tailscale status --json says BackendState Running
#          (tailscaled writes its state before any sign-in); else exit 2.
#          With the card open: SSH's table, the filter and SSH's lock first
#          (lock-ssh's work, always to the end: the files may be there from a
#          save that was cut short, with SSH not yet restarted), then the
#          network's name (its MagicDNS suffix from the same answer, as
#          ts_status reads it; an empty file when there is none) to
#          tailscale.network (644), then the copy to tailscale.state (600,
#          root). They come first so that a card is never joined without
#          them, also after a power cut. No join, exit 1 (the watcher tries
#          again) when SSH's table cannot be set up (its ports cannot be read,
#          nft missing, failing or past its limit; checked before anything is
#          written; a running ssh is left alone), when sshd could not be asked
#          at all (no file for its answer, not runnable, ended by a signal,
#          its 10 second limit: a doubt, not a verdict), when the filter
#          cannot be written or loaded, or when SSH's lock or a drop-in cannot
#          be written. Then one fixed line says why in
#          $LINK705_RUN/tailscale-join.reason; every save that gets past its
#          refusals removes an older one first. What sshd's own configuration
#          cannot settle no longer stops the join (Task 15): ssh.socket
#          enabled or active, sshd -T naming another listen address, no
#          sshd_config.d (no lock file then), sshd -T -C not refusing a login
#          from a Wi-Fi address or refusing one from the Tailscale address, or
#          a -C ask that cannot be made, are each said in the log, SSH keeps
#          running, and SSH's table drops what does not come through
#          Tailscale. A card with no SSH at all is filtered and joined without
#          a lock. A card whose sshd -T says the configuration is not valid
#          still joins once a running ssh (and ssh.socket when on) has been
#          stopped and is checked not running (sshd answers nowhere), with no
#          SSH table, and save then exits 1; so does a try-restart that fails,
#          after which ssh is stopped and checked the same way.
#   lock-ssh SSH is reached through Tailscale only, from the join on, and
#          nothing reaches the Tailscale address from another network: run by
#          save, and by the watcher when the address has changed, the
#          filter's table is not loaded, or SSH's table is not. Refused (exit
#          2) unless the card has joined (or save is joining it). First, on a
#          card with sshd, SSH's table (see "SSH's table" below): its ports
#          read from sshd -T (and ssh.socket), the table loaded when nft does
#          not list a rule for each (for those ports and the ones the table
#          already holds: a port once in it stays); when it cannot be,
#          ssh.service (unless it is clearly stopped) and ssh.socket (when it
#          is on) are stopped and checked on a joined card (left alone while
#          saving), and the exit is 1, nothing written and tailscaled left
#          running. When sshd says its configuration is not valid, a running
#          ssh (and ssh.socket when on) is stopped and checked at once on a
#          joined card, and the exit is 1 whatever comes after. Then refused
#          (exit 2) unless tailscale0 has exactly one IPv4 address, in
#          100.64.0.0/10 (SSH's table is loaded all the same). Then the filter (see "the filter" below):
#          /etc/link705/tailscale-filter.nft written when it differs, its
#          table loaded (nft -f, at most 10 seconds) when nft does not list it
#          with the rule for the address; on a joined card a filter that
#          cannot be written or loaded stops link705-tailscaled, checked (its
#          address, and with it the way in, goes), and the exit is 1, nothing
#          of SSH written. Then writes, only when they differ, in one opening
#          of the card: first, on a card with sshd, the two drop-ins
#          /etc/systemd/system/ssh.service.d/10-link705-tailscale.conf and
#          ssh.socket.d/10-link705-tailscale.conf (644, ExecStartPre=
#          tailscale ssh-filter; ssh.service's has ExecCondition= tailscale
#          ssh-may-run before it), followed by systemctl daemon-reload (its
#          failure said, exit 1); a drop-in that is there but not word for
#          word today's (a card that joined with an earlier build) is written
#          anew the same way; a drop-in that cannot be written: exit 1,
#          the lock untouched. Then /etc/ssh/sshd_config.d/10-link705-listen.conf (a
#          comment, "ListenAddress <address>", and sshd's own second layer:
#          'Match Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"' with
#          "DenyUsers *") and /etc/sysctl.d/90-link705-nonlocal-bind.conf (so
#          that sshd can bind the address at boot before Tailscale has it),
#          both 644, when sshd_config.d is there (a missing one is said, and
#          passed over). On a joined card, with nothing to write and
#          both tables loaded, nothing else is done. Otherwise sysctl -w
#          net.ipv4.ip_nonlocal_bind=1, sshd -T and sshd -T -C for a login to
#          the address from 192.0.2.1 (it must hold "denyusers *") and from
#          the address itself (it must not), at most 10 seconds each; another
#          listen address, logins from outside Tailscale not refused, an ask
#          that cannot be made, and ssh.socket on are said, and stop nothing.
#          Then a running ssh.service restarted onto the files (try-restart).
#          A card with neither sshd nor sshd_config.d has no SSH to lock
#          (filtered all the same; said, exit 0). When sshd -T says its
#          configuration is not valid, the lock stays, ssh (and ssh.socket
#          when on) is stopped rather than left on its older configuration,
#          and the exit is 1. It never starts an SSH that is off and never
#          removes the lock, the filter, SSH's table or the drop-ins.
# The unit's steps (link705-tailscaled.service):
#   filter (ExecStartPre, first; not the pages') the card's packet filter
#          loaded from /etc/link705/tailscale-filter.nft when nft does not
#          list it: exit 0 when it is loaded, or when the card has not joined
#          (a file that is there is loaded all the same; its failure is said
#          and passed over); exit 1 (tailscaled is not started) on a joined
#          card whose file is missing, is not a plain file of root's holding
#          the card's own filter text, or does not load.
#   restore (ExecStartPre) copies tailscale.state into
#          /run/link705-tailscale/tailscaled.state (600); none: exit 0.
#   may-run (ExecCondition) exit 0 when the switch is on, current/tailscaled
#          is executable and net's first line is "client"; else 1.
#   set-name (ExecStartPost, and bridge-name after a new name) tailscale set
#          --hostname=<name>; a failure is said and ignored (exit 0).
# SSH's steps (the drop-ins'; root's, not the pages', not in the sudoers file):
#   ssh-may-run (ssh.service's ExecCondition, Task 22) exit 0 on a card that
#          has not joined, and on a joined card whose switch is on; exit 1
#          (systemd skips ssh.service: not started, not failed) on a joined
#          card whose switch is off or cannot be read, saying "SSH is not
#          started: Tailscale is switched off on this card, and SSH is
#          reached through Tailscale only". It runs no program, takes no lock
#          and writes nothing.
#   ssh-filter SSH's table in force before SSH starts: exit 0, with nothing
#          run and nothing said, on a card that has not joined; exit 1 with
#          ssh-may-run's line, before anything is run or loaded, on a joined
#          card whose switch is off (ssh.socket has no ExecCondition); exit 0,
#          with nothing run, on a joined card that has no sshd; exit 0 when
#          SSH's ports are read and the table is in force
#          (loaded when it was not, keeping the ports it already held);
#          exit 1 (SSH is then not started),
#          saying "SSH is not started: the card's packet filter for SSH could
#          not be set up", when the ports cannot be read, the table does not
#          load, sshd cannot be asked or says its configuration is not valid.
#          It never takes the join's lock (lock-ssh restarts ssh while holding
#          it), never opens the card, and writes nothing but its temporary
#          files in $LINK705_RUN.
# The factory reset's:
#   reset  the only verb that removes SSH's lock, the filter's file and
#          SSH's drop-ins; with them it takes the filter, SSH's table and the
#          pages' table (Task 18) out of the kernel, which off does too
#          (Task 22), never the files. First a
#          sign-out (tailscale logout, at most 10 seconds): through
#          link705-tailscaled when it runs; when it does not, on a joined
#          card whose program is there
#          and which is a Wi-Fi client, through a tailscaled of the reset's
#          own (not the unit: never enabled, no tailscale up), started from a
#          copy of the saved sign-in in /run/link705-tailscale-reset, waited
#          for at most 8 seconds to answer, and stopped, cleaned up
#          (tailscaled --cleanup) and its directory wiped afterwards whatever
#          happened. Said in one line: "signed out of Tailscale" or "could not
#          sign out: remove this card in Tailscale's console". Then off's work
#          and the sign-in unit stopped; a tailscaled still running keeps the
#          lock (asked again just before the lock comes off). Then the saved
#          sign-in, its leftovers and the network's name overwritten in place
#          (shred, else zeros by dd; one that cannot be is said and still
#          removed, exit 1) and removed, and synced; only then the filter
#          (nft delete table inet link705_tailscale, and its file; one that
#          is still there is said, exit 1, and the reset goes on), the pages'
#          table (nft delete table inet link705_web, checked gone; one that
#          is still there is said, exit 1, and the reset goes on), SSH's table
#          (nft delete table inet link705_ssh, checked gone) and its two
#          drop-ins with their leftovers (each .d directory removed when it is
#          then empty, then systemctl daemon-reload, whose failure is said and
#          not counted; a table or a drop-in that stays is said, exit 1), and
#          the lock (both files, sysctl -w
#          net.ipv4.ip_nonlocal_bind=0, a running ssh.service restarted), and
#          none of them if the sign-in could not be removed or tailscaled
#          runs. When the reset starts a tailscaled of
#          its own for the sign-out, the filter is loaded first (a failure is
#          said, and the sign-out tried all the same). Then the switch,
#          /opt/tailscale, the staging directory and the /run files removed;
#          the program only when neither tailscaled nor the sign-in unit
#          still runs (else it is left, and said); any other program of its
#          own that still runs from it is ended first, and one that cannot
#          be is said and the program removed all the same (the card's
#          restart ends it). /var/lib/tailscale goes too, its
#          tailscaled.log.conf overwritten first: tailscaled's log files
#          and the key it sends them under, there only when a tailscaled
#          was started without TS_LOGS_DIR on a writable card (the unit
#          and the reset's own tailscaled name a directory in /run).
#          Exit 0 also when nothing of Tailscale was on
#          the card. The order and a power cut: see do_reset.
# save, lock-ssh and reset take one more lock ($LINK705_RUN/tailscale-join.lock,
# waited for at most 30 seconds), so that a save or a lock-ssh never runs
# between the reset's removal of the lock and its removal of the sign-in.
#
# A version is 1 to 4 groups of 1 to 4 digits joined by dots. Anything else,
# from the network or from a directory name, is not a version and is never
# put into an address, a path or a command line.
#
# One install (or the reset's removal of the program) at a time: a lock in
# $LINK705_RUN; a second one is refused (exit 2) and changes nothing. Every
# write to the card is made with the card open (card-lib's card_open) and
# closed again on every way out, also when killed. Nothing of a running
# tailscaled is ever deleted. Before an update deletes the version before,
# and before the reset deletes the program, any of Tailscale's own programs
# still running from those files (a "tailscale status" the pages or the
# watcher started) is ended, and once more after the delete (end_programs):
# the card cannot be made read-only again while a deleted file is in use.
# The progress of install is one line in $LINK705_RUN/tailscale-fetch.status:
#   downloading | checking | installing | done | failed: <reason>
# While install downloads, $LINK705_RUN/tailscale-fetch.size holds the
# archive's size in bytes, when the server says it: for the progress bar
# only, and gone when the run ends.
# Exit 0 done, 1 failed, 2 refused.
set -u
# Bytes, not letters of some locale, so the version check means what it says.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
# Where running processes are looked for (end_programs); the tests give their own.
: "${LINK705_PROC:=/proc}"
pkgs=https://pkgs.tailscale.com/stable
pins="$LINK705_ROOT/usr/local/share/link705"
troot="$LINK705_ROOT/opt/tailscale"
current="$troot/current"
staging="$LINK705_ROOT/var/lib/link705/staging-tailscale"
status="$LINK705_RUN/tailscale-fetch.status"
latest_file="$LINK705_RUN/tailscale-latest"
size_file="$LINK705_RUN/tailscale-fetch.size"
daemon=link705-tailscaled
want_mb=150
# Every run of a downloaded or installed program ends within this many seconds.
limit=${TAILSCALE_RUN_LIMIT:-30}
case "$limit" in ''|*[!0-9]*|0) limit=30 ;; esac
# The sign-out at the factory reset ends within this many seconds.
logout_limit=${TAILSCALE_LOGOUT_LIMIT:-10}
case "$logout_limit" in ''|*[!0-9]*|0) logout_limit=10 ;; esac
# A tailscaled started at the factory reset for the sign-out alone is waited
# for at most this many seconds (and one status ask more, at most 5) to answer.
signout_wait=${TAILSCALE_SIGNOUT_WAIT:-8}
case "$signout_wait" in ''|*[!0-9]*|0) signout_wait=8 ;; esac
etc="$LINK705_ROOT/etc/link705"
switch_file="$etc/tailscale"
saved="$etc/tailscale.state"
network_file="$etc/tailscale.network"
envfile="$etc/qft8-bridge.env"
mem_dir="$LINK705_ROOT/run/link705-tailscale"
mem_state="$mem_dir/tailscaled.state"
# The factory reset's own tailscaled, for the sign-out alone: its state, its
# socket, and nothing else, in a directory of its own (not the unit's).
signout_dir="$LINK705_ROOT/run/link705-tailscale-reset"
# Where tailscaled puts its log files when nothing tells it where (reset).
ts_var="$LINK705_ROOT/var/lib/tailscale"
sshd_bin="$LINK705_ROOT/usr/sbin/sshd"
sshd_dir="$LINK705_ROOT/etc/ssh/sshd_config.d"
# The drop-ins that run ssh-filter before SSH starts (Task 15).
ssh_unit_dropin="$LINK705_ROOT/etc/systemd/system/ssh.service.d/10-link705-tailscale.conf"
ssh_socket_dropin="$LINK705_ROOT/etc/systemd/system/ssh.socket.d/10-link705-tailscale.conf"
ssh_lock="$sshd_dir/10-link705-listen.conf"
nonlocal="$LINK705_ROOT/etc/sysctl.d/90-link705-nonlocal-bind.conf"
connected="$LINK705_RUN/tailscale-connected"
reason_file="$LINK705_RUN/tailscale-join.reason"
filter_file="$etc/tailscale-filter.nft"
# Every run of nft ends within this many seconds.
nft_limit=10
watcher=link705-tailscale-watch
up_unit=link705-tailscale-up.service

usage() {
  echo "usage: tailscale check|start-install|install|on|off|connect|up|save|lock-ssh|filter|ssh-filter|ssh-may-run|restore|may-run|set-name|reset" >&2
  exit 2
}
[ $# -ge 1 ] || usage
case "$1" in
  check|start-install|install|on|off|connect|up|save|lock-ssh|filter|ssh-filter|ssh-may-run|restore|may-run|set-name|reset)
    [ $# -eq 1 ] || usage ;;
  *) usage ;;
esac
action=$1

# ---- shared ----

# is_version, put_line, set_status, replace_link, run_child and the size
# lookup are copied from qft8-fetch.sh, not shared.
is_version() { [[ "$1" =~ ^[0-9]{1,4}(\.[0-9]{1,4}){0,3}$ ]]; }

# version_gt <a> <b>: 0 if version a is newer than version b, compared group
# by group as numbers (copied from qft8-fetch.sh).
version_gt() {
  local IFS=. a b i x y
  read -r -a a <<< "$1"; read -r -a b <<< "$2"
  for ((i = 0; i < 4; i++)); do
    x=${a[i]:-0}; y=${b[i]:-0}
    ((10#$x > 10#$y)) && return 0
    ((10#$x < 10#$y)) && return 1
  done
  return 1
}

# put_line <file> <text>: the file holds the text as one line (nothing at all
# for an empty text), replaced through a temporary file and a rename, because
# the web page reads it while this program runs. $LINK705_RUN is in memory,
# so the card need not be open.
put_line() {
  local t
  mkdir -p "$LINK705_RUN" 2>/dev/null && t=$(mktemp "$1.XXXXXX" 2>/dev/null) || return 1
  if { if [ -n "$2" ]; then printf '%s\n' "$2"; fi; } > "$t" && chmod 0644 "$t" && mv "$t" "$1"; then return 0; fi
  rm -f "$t"; return 1
}
set_status() { put_line "$status" "$1"; }

# replace_link <target> <link>: point the link at the target through a new
# link and a rename, so that the link is never missing. GNU mv (the card)
# needs -T, BSD mv (the tests on a Mac) -h. The target is relative: the
# directory's name beside the link.
replace_link() {
  local new="$troot/current.new"
  rm -rf "$new"
  ln -s "$1" "$new" || return 1
  mv -T "$new" "$2" 2>/dev/null || mv -h "$new" "$2" 2>/dev/null || { rm -f "$new"; return 1; }
}

child=""
# run_child <command...>: in the background and waited for, so that a signal
# is acted on at once. Without this program's lock descriptor.
run_child() {
  "$@" 6>&- 7>&- &
  child=$!
  wait "$child"; local r=$?
  child=""
  return $r
}

# run_limited <seconds> <file> <command...> is card-lib's (sourced for every
# verb below); it sets child while its command runs, and limited_out.
# end_child: the program run_child or run_limited is running, ended on the
# way out: TERM (to its group when it leads one), up to 3 seconds, then KILL,
# so that a child that ignores TERM does not keep the card open.
end_child() {
  local n=0
  [ -n "$child" ] && kill -0 "$child" 2>/dev/null || { child=""; return 0; }
  kill -TERM -- "-$child" 2>/dev/null || kill -TERM "$child" 2>/dev/null
  while kill -0 "$child" 2>/dev/null && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$child" 2>/dev/null; then
    kill -KILL -- "-$child" 2>/dev/null || kill -KILL "$child" 2>/dev/null
  fi
  wait "$child" 2>/dev/null
  child=""
}

# runs_from <pid> <directory>: the process's program is under the directory.
runs_from() {
  local exe
  exe=$(readlink "$LINK705_PROC/$1/exe" 2>/dev/null) || return 1
  exe=${exe% (deleted)}
  case "$exe" in "$2"/*) return 0 ;; esac
  return 1
}

# is_sshd <pid> [ignored]: the process's program file (its exe, a trailing
# " (deleted)" taken off) is named sshd or sshd-<something>: SSH's server,
# its listener and, with OpenSSH 10, each session's sshd-session and
# sshd-auth.
is_sshd() {
  local exe
  exe=$(readlink "$LINK705_PROC/$1/exe" 2>/dev/null) || return 1
  exe=${exe% (deleted)}
  case "${exe##*/}" in sshd|sshd-?*) return 0 ;; esac
  return 1
}

# end_programs <directory>: a card cannot be made read-only again while a
# deleted file of it is still in use, and a program whose own files were
# just deleted is one (on the bench, a "tailscale status" the pages' state
# reader had started a moment before: "mount point is busy"). So before
# Tailscale's files are deleted, and once more after, every process that
# runs a program from under the directory is ended: TERM, up to 3 seconds,
# then KILL and up to 3 more. The processes are the numbered entries of
# $LINK705_PROC (/proc; the tests give a directory of their own) whose exe
# link, a trailing " (deleted)" taken off, begins with <directory>/; an
# entry that cannot be read is not one. Never this helper itself, its
# parents or pid 1. A process is gone when kill -0 fails, or when its exe no
# longer points under the directory (it has ended: a zombie, or its number
# taken by another process, which is never signalled). 0 when none is left,
# also when none was found; 1 when one still runs, or the directory is not
# an absolute path below /.
end_programs() {
  local dir=${1%/}
  case "$dir" in /?*) ;; *) return 1 ;; esac
  end_matching runs_from "$dir" "a Tailscale program was still running; it is ended"
}

# end_matching <matcher> <argument> <line>: end_programs' walk, for every
# process for which "<matcher> <pid> <argument>" holds (runs_from for
# Tailscale's programs, is_sshd for SSH's server). The line is said once
# when one is found. 0 when none is left, 1 when one still runs.
# kept_mine: yes when one of this helper's own (itself, its parents, pid 1)
# matched; it is never signalled. found: yes when the walk found one to end.
kept_mine=no
found=no
end_matching() {
  local match=$1 dir=$2 line=$3 e pid ppid stat n sig left=() mine=" 1 $$ ${BASHPID:-$$} $PPID "
  kept_mine=no; found=no
  # This helper's parents, as far as their stat can be read.
  pid=$PPID
  for ((n = 0; n < 64; n++)); do
    stat=$(cat "$LINK705_PROC/$pid/stat" 2>/dev/null) || break
    read -r _ ppid _ <<< "${stat##*) }"
    [[ "$ppid" =~ ^[0-9]+$ ]] && [ "$ppid" -gt 1 ] || break
    mine="$mine$ppid "; pid=$ppid
  done
  for e in "$LINK705_PROC"/*; do
    pid=${e##*/}
    [[ "$pid" =~ ^[0-9]+$ ]] || continue
    case "$mine" in *" $pid "*) "$match" "$pid" "$dir" && kept_mine=yes; continue ;; esac
    "$match" "$pid" "$dir" && kill -0 "$pid" 2>/dev/null && left+=("$pid")
  done
  [ "${#left[@]}" -gt 0 ] || return 0
  found=yes
  say "$line"
  for sig in TERM KILL; do
    for pid in "${left[@]}"; do kill -"$sig" "$pid" 2>/dev/null; done
    # Looked at every 0.2 seconds, for 3 seconds.
    for ((n = 0; n <= 15; n++)); do
      [ "$n" -eq 0 ] || sleep 0.2
      local still=()
      for pid in "${left[@]}"; do
        kill -0 "$pid" 2>/dev/null && "$match" "$pid" "$dir" && still+=("$pid")
      done
      [ "${#still[@]}" -gt 0 ] || return 0
      left=("${still[@]}")
    done
  done
  return 1
}

# dir_version <name>: the version in the name of a version directory,
# tailscale_<version>_arm64, as the archive names it.
dir_version() {
  local v=${1#tailscale_}
  [ "$v" != "$1" ] && [ "${v%_arm64}" != "$v" ] || return 1
  v=${v%_arm64}
  is_version "$v" || return 1
  printf '%s\n' "$v"
}

# in_use: the version /opt/tailscale/current points at; nothing when it is
# unknown or there is no link.
in_use() {
  local target
  target=$(readlink "$current" 2>/dev/null) || return 0
  case "$target" in ''|*$'\n'*) return 0 ;; esac
  dir_version "${target##*/}" || return 0
}

# complete <directory>: a real directory holding tailscale and tailscaled as
# plain executable files, not links.
complete() {
  local p
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  for p in tailscale tailscaled; do
    [ -f "$1/$p" ] && [ ! -L "$1/$p" ] && [ -x "$1/$p" ] || return 1
  done
}

# runs_as <directory> <version>: the directory is complete, and its
# tailscaled runs within the limit and names the version on its first line:
# the version alone, or followed by - and more (1.106.5-t1234abcd).
runs_as() {
  local f first="" r=1
  complete "$1" || return 1
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-version.XXXXXX" 2>/dev/null) || return 1
  if run_limited "$limit" "$f" "$1/tailscaled" --version; then
    IFS= read -r first < "$f"
    case "$first" in "$2"|"$2"-*) r=0 ;; esac
  fi
  rm -f "$f"
  return $r
}

# leftovers: something a run that was cut short left: anything in staging,
# or a version directory or .new under /opt/tailscale that current does not
# name ($before_dir). clear_leftovers removes them; the card must be open.
leftovers() {
  local p
  [ -z "$(ls -A "$staging" 2>/dev/null)" ] || return 0
  for p in "$troot"/tailscale_* "$troot"/*.new; do
    { [ -e "$p" ] || [ -L "$p" ]; } && [ "${p##*/}" != "$before_dir" ] && return 0
  done
  return 1
}
clear_leftovers() {
  local p
  find "$staging" -mindepth 1 -delete 2>/dev/null
  for p in "$troot"/tailscale_* "$troot"/*.new; do
    { [ -e "$p" ] || [ -L "$p" ]; } || continue
    [ "${p##*/}" = "$before_dir" ] && continue
    rm -rf -- "$p"
  done
}

# sha256_of <file>: its SHA-256 in hex. sha256sum on the card; shasum where
# there is no sha256sum.
sha256_of() {
  local out
  if command -v sha256sum >/dev/null 2>&1; then out=$(sha256sum < "$1") || return 1
  else out=$(shasum -a 256 < "$1") || return 1; fi
  printf '%s\n' "${out%% *}"
}

# lookup: asks pkgs.tailscale.com for the latest stable version. The JSON is
# read by python3 and only TarballsVersion, a string, is taken from it. Sets
# found; fails without an answer or with anything that is not a version.
found=""
lookup() {
  local f v
  found=""
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-json.XXXXXX" 2>/dev/null) || return 1
  if ! run_child curl -fsSL --proto =https --proto-redir =https --max-time 15 --max-filesize 65536 -o "$f" "$pkgs/?mode=json" 2>/dev/null; then
    rm -f "$f"; return 1
  fi
  v=$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1], "rb"))
v = d.get("TarballsVersion") if isinstance(d, dict) else None
if isinstance(v, str):
    sys.stdout.write(v)
' "$f" 2>/dev/null)
  rm -f "$f"
  is_version "$v" || return 1
  found=$v
}

# archive_size <address>: the archive's size, for the progress bar only: the
# last content-length header of the answer (after any redirects), 1 to 10
# digits, goes to the size file. No answer: no size file.
archive_size() {
  local h line len=""
  mkdir -p "$LINK705_RUN" 2>/dev/null && h=$(mktemp "$LINK705_RUN/tailscale-headers.XXXXXX" 2>/dev/null) || return 0
  if run_child curl -fsSIL --proto =https --proto-redir =https --max-time 15 "$1" > "$h" 2>/dev/null; then
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line%$'\r'}
      case "$line" in [Cc][Oo][Nn][Tt][Ee][Nn][Tt]-[Ll][Ee][Nn][Gg][Tt][Hh]:*) len=${line#*:} ;; esac
    done < "$h"
  fi
  rm -f "$h"
  len=${len#"${len%%[![:space:]]*}"}
  if [[ "$len" =~ ^[0-9]{1,10}$ ]]; then put_line "$size_file" "$len"; fi
  return 0
}

busy() { echo "tailscale: another install or removal is in progress; try again in a moment" >&2; exit 2; }

# take_lock: one install at a time (reset takes the same lock before it
# removes the program). The lock goes with this shell,
# on descriptor 7; held: refused, nothing changed.
take_lock() {
  . "$LINK705_LIB/card-lib.sh"
  mkdir -p "$LINK705_RUN" || { echo "tailscale: cannot make $LINK705_RUN" >&2; exit 1; }
  exec 7>>"$LINK705_RUN/tailscale-fetch.lock" || { echo "tailscale: cannot open the lock file" >&2; exit 1; }
  flock -n 7 && return 0
  # The unit's install, started by start-install, must not leave the
  # "downloading" that start-install wrote standing; any other status is the
  # other action's own and is left alone.
  if [ "$action" = install ] && [ "$(head -n 1 "$status" 2>/dev/null)" = downloading ]; then
    set_status "failed: another install or removal was in progress; try again"
  fi
  busy
}

# start_unit <unit> <status> <failure>: an install already started as a unit
# counts as in progress even before it has taken the lock. The status first,
# while the lock is held; then the lock is let go: the unit takes it.
start_unit() {
  if mode_running link705-tailscale-fetch.service; then busy; fi
  set_status "$2" || { echo "tailscale: could not write the status" >&2; exit 1; }
  exec 7>&-
  if ! systemctl start --no-block "$1"; then
    set_status "failed: $3"
    echo "tailscale: $3" >&2
    exit 1
  fi
  exit 0
}

# ---- check ----

do_check() {
  if lookup; then
    put_line "$latest_file" "$found" || { echo "tailscale: could not save the answer in $latest_file" >&2; exit 1; }
    printf '%s\n' "$found"
    exit 0
  fi
  put_line "$latest_file" ""
  echo "tailscale: the latest Tailscale version could not be looked up: is there internet?" >&2
  exit 1
}

# ---- install ----

do_install() {
  reason="stopped unexpectedly"; settled=no; work_ok=no; opened=no; cleaned=no; rc=1
  latest=""; new=""; before=""; before_dir=""; switched=no; restarted=no; kept=no; close_failed=no; looked=no
  usable=no; was_running=no
  # put_back: after a failed update, current points at the version before
  # again, which is started again if it was restarted; the new one goes.
  # If the new version's tailscaled was started and the version before is not
  # running again, the unit is stopped before the new directory goes (a start
  # that failed can leave it in systemd's restart loop); if it cannot be
  # stopped, the directory is left for the next install to clear.
  put_back() {
    local back=no
    if [ -n "$before_dir" ]; then
      replace_link "$before_dir" "$current" || { reason="$reason; and $before could not be put back"; return; }
      sync
      kept=yes
      if [ "$restarted" = yes ]; then
        if run_child systemctl restart "$daemon"; then back=yes
        else reason="$reason; and Tailscale $before could not be started again"; fi
      fi
    else
      rm -f "$current"
    fi
    if [ "$restarted" = yes ] && [ "$back" = no ]; then
      run_child systemctl stop "$daemon"
      if mode_running "$daemon"; then
        reason="$reason; and Tailscale could not be stopped, so $new is left on the card"
        return
      fi
    fi
    rm -rf -- "${troot:?}/$new"
  }
  # cleanup: runs once, on every way out (also when killed): end the program
  # that is running, go back to the version before if an update failed,
  # remove what this run unpacked, empty the staging directory, put the card
  # back, and only then say done or failed: <reason>.
  cleanup() {
    trap '' INT TERM HUP
    [ "$cleaned" = no ] || return 0
    cleaned=yes
    end_child
    rm -f "$size_file"
    if [ "$work_ok" = no ] && [ "$opened" = yes ] && [ -n "$new" ]; then
      # Not switched: what this run made. The directory in use, damaged and
      # waiting to be installed again under the same name, is not this run's.
      if [ "$switched" = yes ]; then put_back
      else
        rm -rf -- "${troot:?}/$new.new"
        [ "$new" = "$before_dir" ] || rm -rf -- "${troot:?}/$new"
      fi
    fi
    [ "$opened" = no ] || find "$staging" -mindepth 1 -delete 2>/dev/null
    card_close || close_failed=yes
    if [ "$settled" = no ]; then
      local extra=""
      [ "$close_failed" = no ] || extra="; and the card could not be made read-only again (a reboot puts that right)"
      if [ "$work_ok" = yes ] && [ -z "$extra" ]; then set_status done; rc=0
      elif [ "$work_ok" = yes ]; then set_status "failed: ${extra#; and }"; rc=1
      elif [ "$kept" = yes ]; then set_status "failed: Tailscale $latest could not be installed ($reason); the card still has $before$extra"; rc=1
      else set_status "failed: $reason$extra"; rc=1; fi
      settled=yes
    fi
  }
  trap cleanup EXIT
  trap 'reason=interrupted; exit 130' INT
  trap 'reason=interrupted; exit 143' TERM
  trap 'reason=interrupted; exit 129' HUP
  settle() { set_status "$1"; settled=yes; exit "$2"; }
  die() { reason=$1; exit 1; }

  set_status downloading
  local tested="" want got listing m p free name url archive src dest
  [ -r "$pins/tailscale.version" ] && IFS= read -r tested < "$pins/tailscale.version"
  is_version "$tested" || tested=""

  # What is in use; a link that names no version is not guessed at.
  if [ -L "$current" ]; then
    before=$(in_use)
    [ -n "$before" ] || die "$current points at something that is not a version of Tailscale; only a factory reset puts this right"
    before_dir="tailscale_${before}_arm64"
    runs_as "$troot/$before_dir" "$before" && usable=yes
  elif [ -e "$current" ]; then
    die "$current is not a link; only a factory reset puts this right"
  fi

  if lookup; then
    latest=$found; looked=yes
    put_line "$latest_file" "$latest"
  else
    put_line "$latest_file" ""
    # The tested version stands in only when no usable version is in use.
    [ "$usable" = no ] && [ -n "$tested" ] || die "the latest version could not be looked up: is the card on a network with internet?"
    latest=$tested
  fi

  # Up to date: never to an older version. The card is opened only to clear
  # leftovers, when there are any.
  if [ "$usable" = yes ] && ! version_gt "$latest" "$before"; then
    leftovers || settle done 0
    card_open || die "the card could not be made writable"
    opened=yes
    clear_leftovers
    work_ok=yes
    cleanup
    exit "$rc"
  fi

  new="tailscale_${latest}_arm64"
  name="$new.tgz"; url="$pkgs/$name"; archive="$staging/$name"
  dest="$troot/$new"

  card_open || die "the card could not be made writable"
  opened=yes
  clear_leftovers
  mkdir -p "$staging" "$troot" || die "cannot make the staging directory"
  free=$(df -Pm "$LINK705_ROOT/var/lib" 2>/dev/null | awk 'NR==2 {print $4}')
  case "$free" in ''|*[!0-9]*) die "could not tell how much space is free" ;; esac
  [ "$free" -ge "$want_mb" ] || die "not enough space: ${free} MB free, $want_mb MB needed"

  # The checksum: shipped with the card for the tested version, the
  # archive's own .sha256 for any other. Either way 64 hex characters.
  if [ "$latest" = "$tested" ]; then
    want=$(awk -v f="$name" '$2 == f {print $1; exit}' "$pins/tailscale.sha256" 2>/dev/null)
  else
    run_child curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --max-filesize 1024 --max-time 60 \
      -o "$staging/$name.sha256" "$url.sha256" || die "the checksum of Tailscale $latest could not be downloaded"
    want=$(cat "$staging/$name.sha256" 2>/dev/null)
  fi
  [[ "$want" =~ ^[0-9a-fA-F]{64}$ ]] || die "there is no usable checksum for Tailscale $latest"
  want=$(printf '%s' "$want" | tr A-F a-f)

  archive_size "$url"
  if ! run_child curl -fsSL --proto =https --proto-redir =https --retry 3 --retry-all-errors --max-time 1800 --retry-max-time 1800 -o "$archive" "$url"; then
    [ "$looked" = yes ] || die "the latest version could not be looked up, and Tailscale $latest could not be downloaded: is there internet?"
    die "the download of $name failed"
  fi

  set_status checking
  got=$(sha256_of "$archive") || die "the download could not be checked"
  [ "$got" = "$want" ] || die "the download did not match its checksum"
  # Every member under the top directory, none with a .. in its path.
  listing=$(tar -tzf "$archive" 2>/dev/null) || die "the download is not a Tailscale archive"
  while IFS= read -r m; do
    case "$m" in "$new"|"$new/"*) ;; *) die "the download is not a Tailscale archive" ;; esac
    case "/$m/" in */../*) die "the download is not a Tailscale archive" ;; esac
  done <<< "$listing"
  mkdir "$staging/unpack" && tar --no-same-owner -xzf "$archive" -C "$staging/unpack" 2>/dev/null \
    || die "the download could not be unpacked"
  src="$staging/unpack/$new"
  complete "$src" || die "the download does not hold tailscale and tailscaled as programs"

  set_status installing
  rm -rf -- "$dest.new"
  mkdir "$dest.new" || die "cannot make $dest.new"
  for p in tailscale tailscaled; do
    mv "$src/$p" "$dest.new/$p" && chown root:root "$dest.new/$p" && chmod 0755 "$dest.new/$p" \
      || die "Tailscale could not be put in place"
  done
  chmod 0755 "$dest.new"
  runs_as "$dest.new" "$latest" || die "the downloaded tailscaled did not run, or named another version"
  # The files on the card before the renames that make them current: a power
  # cut must not leave current pointing at a cut-short tailscaled.
  sync
  if [ "$new" = "$before_dir" ]; then
    # The version in use is damaged and is installed again under its own
    # name: its unit stopped first (a running program's files are never
    # deleted), then current and its directory removed; this is then an
    # install on an empty card.
    if mode_running "$daemon"; then
      was_running=yes
      run_child systemctl stop "$daemon"
      ! mode_running "$daemon" || die "Tailscale $before could not be stopped, so it was not installed again"
    fi
    rm -f "$current"; rm -rf -- "$dest"
    [ ! -e "$dest" ] || die "the damaged Tailscale $before could not be removed"
    before=""; before_dir=""
  elif [ -n "$before_dir" ] && mode_running "$daemon"; then
    was_running=yes
  fi
  mv "$dest.new" "$dest" || die "Tailscale could not be put in place"
  replace_link "$new" "$current" || die "$current could not be pointed at Tailscale $latest"
  sync
  switched=yes
  if [ "$was_running" = yes ]; then
    restarted=yes
    run_child systemctl restart "$daemon" || die "Tailscale $latest did not start"
  fi
  work_ok=yes
  # The version before is not running any more: it goes, once nothing runs
  # from it (a client the pages started), and what started meanwhile is
  # ended after. One that cannot be ended keeps it on the card for the next
  # install to clear; the update stands.
  if [ -n "$before_dir" ]; then
    if end_programs "$troot/$before_dir"; then
      rm -rf -- "${troot:?}/$before_dir"
      end_programs "$troot/$before_dir"
    else
      say "a program of Tailscale $before is still running, so its files are left for the next install to clear"
    fi
  fi
  cleanup
  # Installed with the switch on and tailscaled not running (a first install):
  # systemd is asked to start it, not waited for; its may-run decides.
  if [ "$rc" -eq 0 ] && [ "$was_running" = no ] && switched_on && ! mode_running "$daemon"; then
    systemctl start --no-block "$daemon" || say "Tailscale is installed, but could not be started now"
  fi
  exit "$rc"
}

# ---- shared by the switch, the join and the reset ----

say() { echo "tailscale: $*" >&2; }
refuse() { say "$1"; exit 2; }
# first_line <file>: its first line; nothing when it cannot be read.
first_line() { local l=; { IFS= read -r l < "$1"; } 2>/dev/null; printf '%s' "$l"; }
switched_on() { [ "$(first_line "$switch_file")" = on ]; }
on_client() { [ "$(first_line "$LINK705_RUN/net")" = client ]; }
has_joined() { [ -e "$saved" ] || [ -L "$saved" ]; }
is_name() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,30}[A-Za-z0-9])?$ ]]; }

# ts_patterns: the Tailscale address pattern, the same three lines as in
# tailscale-bind (a test holds them together): ts_ip_re for an address alone,
# ts_line_re for ip's line, with the address as its first group.
ts_ip_re=""; ts_line_re=""
ts_patterns() {
  local octet ts re
  octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
  ts="100\\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.$octet\\.$octet"
  re="^[0-9]+: +tailscale0 +inet ($ts)/[0-9]{1,2}( [A-Za-z0-9_./\\\\ -]*)?\$"
  ts_ip_re="^$ts\$"; ts_line_re=$re
}
# is_ts_ip <text>: the text is a Tailscale IPv4 address and nothing else.
is_ts_ip() { ts_patterns; [[ "$1" =~ $ts_ip_re ]]; }

# ts_address: the one Tailscale IPv4 address of tailscale0, checked as
# tailscale-bind checks it: ip prints exactly one line, an inet address in
# 100.64.0.0/10. Nothing else of ip's answer is ever printed.
ts_address() {
  local out
  out=$(ip -4 -o addr show dev tailscale0 2>/dev/null) || return 1
  case "$out" in ''|*$'\n'*) return 1 ;; esac
  ts_patterns
  [[ "$out" =~ $ts_line_re ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# bridge_name: the name Tailscale is given: the bridge's (QFT8_BRIDGE_NAME,
# the last line counting, read as text) when it is a host name, else the
# card's own.
bridge_name() {
  local n
  n=$(sed -n 's/^QFT8_BRIDGE_NAME=//p' "$envfile" 2>/dev/null | tail -n 1)
  if [ -n "$n" ] && ! is_name "$n"; then
    say "the bridge's name is not a host name; Tailscale is given the card's own name"
    n=""
  fi
  [ -n "$n" ] || n=$("$LINK705_LIB/bridge-name-default" 2>/dev/null)
  is_name "$n" || n=link705
  printf '%s\n' "$n"
}

# close_up: on every way out of a verb that opens the card: the program
# running ended, the card put back. A card that cannot be put back is a
# failure, whatever came before.
scratch=""
close_up() {
  trap '' INT TERM HUP
  end_child
  end_signout
  [ -z "$scratch" ] || rm -f "$scratch"
  card_close || { say "the card could not be made read-only again (a reboot puts that right)"; exit 1; }
}
guard() {
  trap close_up EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
}

# join_lock: save, lock-ssh and reset one at a time, on descriptor 6.
join_lock() {
  mkdir -p "$LINK705_RUN" && exec 6>>"$LINK705_RUN/tailscale-join.lock" || return 1
  flock -w 30 6
}

# same_as <file> <text>: the file is a plain file holding exactly the text.
same_as() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(cat "$1" 2>/dev/null; echo x)" = "${2}x" ]; }

# watch_once: one pass of the watcher, so that the bridge follows now. A
# missing watcher is no failure.
watch_once() {
  [ -x "$LINK705_LIB/tailscale-watch" ] || return 0
  "$LINK705_LIB/tailscale-watch" once < /dev/null > /dev/null 6>&- 7>&- ||
    say "the bridge could not be told now; it follows within seconds"
}

# ---- on, off ----

do_on() {
  guard
  card_open || { say "the card could not be made writable; Tailscale was not switched on"; exit 1; }
  { mkdir -p "$etc" && printf 'on\n' | write_atomic "$switch_file" 0644 root:root; } ||
    { say "the switch could not be saved"; exit 1; }
  systemctl enable "$daemon" "$watcher" > /dev/null 2>&1 ||
    { say "Tailscale could not be switched on for the next boot"; exit 1; }
  card_close || { say "the card could not be made read-only again (a reboot puts that right)"; exit 1; }
  # SSH's start does not depend on tailscaled's: on_ssh also after a start
  # that failed.
  systemctl start --no-block "$daemon" "$watcher" ||
    { say "Tailscale is switched on, but could not be started now"; on_ssh; exit 1; }
  on_ssh
  exit 0
}

# on_ssh: on's last step (Task 22). off stopped SSH on a joined card; on a
# joined card that has sshd, those of ssh.service and ssh.socket that
# systemctl is-enabled calls "enabled" (asked within 5 seconds each) are
# started, not waited for (their drop-ins load SSH's table before sshd runs).
# A unit whose answer is a doubt (cut, not runnable) is not started, said.
# Nothing is enabled or disabled; on's exit status is not changed by it.
on_ssh() {
  local u f rc units=""
  has_joined && [ -x "$sshd_bin" ] || return 0
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-ssh.XXXXXX" 2>/dev/null) ||
    { say "SSH could not be asked whether it is on, so it was not started"; return 0; }
  scratch=$f
  for u in ssh.service ssh.socket; do
    run_limited 5 "$f" systemctl is-enabled "$u"; rc=$?
    if [ "$limited_out" = yes ] || [ "$rc" -ge 126 ]; then
      say "systemd could not be asked whether $u is on, so it was not started"
    elif [ "$(head -c 32 "$f")" = enabled ]; then
      units="${units:+$units }$u"
    fi
  done
  rm -f "$f"; scratch=""
  [ -n "$units" ] || return 0
  # Unit names alone, one word each.
  # shellcheck disable=SC2086
  systemctl start --no-block $units || say "SSH ($units) could not be started"
  return 0
}

# off_units: off's work but the watcher's pass and the kernel's tables.
# Every step is tried; returns 1 when one failed. daemon_left: yes when
# tailscaled is still running afterwards.
daemon_left=no
off_units() {
  local r=0
  daemon_left=no
  if card_open; then
    systemctl disable "$daemon" "$watcher" > /dev/null 2>&1 ||
      { say "Tailscale could not be switched off for the next boot"; r=1; }
    rm -f "$switch_file"
    [ ! -e "$switch_file" ] || { say "the switch could not be removed"; r=1; }
    card_close || { say "the card could not be made read-only again (a reboot puts that right)"; r=1; }
  else
    say "the card could not be made writable: Tailscale stays switched on for the next boot"; r=1
  fi
  systemctl stop "$daemon" "$watcher" > /dev/null 2>&1
  ! mode_running "$daemon" || { say "Tailscale could not be stopped"; daemon_left=yes; r=1; }
  rm -f "$connected"
  return $r
}

# ssh_stopped: off's first part on a joined card that has sshd (Task 22):
# systemctl stop ssh.socket ssh.service (within 10 seconds), then each asked
# (systemctl is-active, within 5 seconds). 0, SSH is stopped, only when
# systemd says clearly, in time, for both that they are not active
# (inactive, failed, or unknown: a unit systemd does not know is not
# active). A stop or a question that is cut or cannot be run, or any other
# answer (active, activating, deactivating, reloading, nothing): 1. A stop
# that fails in time is not a verdict by itself: the questions decide (a
# card without ssh.socket fails its stop and is stopped all the same).
# Then every process of SSH's server is ended (end_matching is_sshd), for
# ssh.service's KillMode=process leaves open sessions running after the
# stop (seen on the card, 2026-12-13): a session opened from the Wi-Fi before
# the join, frozen by SSH's table, would answer again once the table goes.
# Stopped also needs none of them left, this helper's own parents included
# (a session it runs in is never ended, so the table then stays). When the
# walk left none, it is done once more, for a process of SSH's server
# started after the first walk looked: stopped only when this second walk
# finds none at all. One it finds is ended too, but SSH counts as not
# stopped in this run (the table stays); the next off finds none.
ssh_stopped() {
  local f u rc r=0
  run_limited 10 /dev/null systemctl stop ssh.socket ssh.service; rc=$?
  if [ "$limited_out" = yes ] || [ "$rc" -ge 126 ]; then
    say "SSH could not be stopped: systemctl stop did not end within 10 seconds, or could not be run"; r=1
  fi
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-ssh.XXXXXX" 2>/dev/null) || return 1
  scratch=$f
  for u in ssh.socket ssh.service; do
    run_limited 5 "$f" systemctl is-active "$u"; rc=$?
    if [ "$limited_out" = yes ] || [ "$rc" -ge 126 ]; then r=1
    else
      case "$(head -c 32 "$f")" in inactive|failed|unknown) ;; *) r=1 ;; esac
    fi
  done
  rm -f "$f"; scratch=""
  end_matching is_sshd "" "an SSH session was still open; it is ended" || r=1
  [ "$kept_mine" = no ] || r=1
  if [ "$r" -eq 0 ]; then
    end_matching is_sshd "" "an SSH session was still open; it is ended" || r=1
    [ "$found" = no ] && [ "$kept_mine" = no ] || r=1
  fi
  return $r
}

# The six tables Tailscale's cleanup leaves behind when it stops (seen on the
# bench, 2026-12-13): empty chains that accept, their hooks still in every
# packet's path, the two nat tables keeping connection tracking counting.
ts_leftovers="ip:filter ip6:filter ip:nat ip6:nat ip:mangle ip6:mangle"

# leftover_off <family> <name>: one of them listed (nft list table, within
# the limit). No such table (or no nft): nothing. A listing in which every
# line, its leading blanks taken off, is the table line, a "chain <name> {"
# line, a line that begins with "type " and ends "policy accept;", a "}",
# empty, or one of nft's own remarks (a line that begins with #, such as
# "# Warning: table ip filter is managed by iptables-nft, do not touch!"),
# and that is shorter than 64 KiB, is Tailscale's leftover: deleted and checked gone (table_off). Any
# other line: left, said once, not a failure. A listing that cannot be had
# in time (cut, not runnable, ended by a signal): left, said, returns 1.
leftover_off() {
  local f rc l own=yes
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-nft.XXXXXX" 2>/dev/null) ||
    { say "the packet filter table $1 $2 could not be listed (no temporary file); it is left as it is"; return 1; }
  scratch=$f
  run_limited "$nft_limit" "$f" nft list table "$1" "$2"; rc=$?
  if [ "$limited_out" = yes ] || [ "$rc" -eq 126 ] || { [ "$rc" -gt 127 ] && [ "$rc" -lt 256 ]; }; then
    rm -f "$f"; scratch=""
    say "the packet filter table $1 $2 could not be listed (nft did not answer within $nft_limit seconds, could not be run, or was ended by a signal); it is left as it is"
    return 1
  fi
  if [ "$rc" -ne 0 ]; then rm -f "$f"; scratch=""; return 0; fi
  # A listing of 64 KiB or more is not what Tailscale leaves.
  [ "$(wc -c < "$f" 2>/dev/null || echo 65536)" -lt 65536 ] || own=no
  while [ "$own" = yes ] && { IFS= read -r l || [ -n "$l" ]; }; do
    l=${l#"${l%%[![:space:]]*}"}
    case "$l" in
      ''|'}'|'#'*|"table $1 $2 {") ;;
      "chain "*" {") [[ "$l" =~ ^chain\ [^\ ]+\ \{$ ]] || own=no ;;
      "type "*"policy accept;") ;;
      *) own=no ;;
    esac
    [ "$own" = yes ] || break
  done < <(head -c 65536 "$f")
  rm -f "$f"; scratch=""
  if [ "$own" = no ]; then
    say "the packet filter table $1 $2 holds rules that are not this card's; it is left as it is"
    return 0
  fi
  table_off "the packet filter table $1 $2" "$1" "$2"
}

# off_kernel: off's last step (Task 22): while the switch is off the kernel
# holds none of the card's tables and none of Tailscale's leftovers. Every
# part is tried, each failure said; returns 1 when one failed. In order:
#  1. on a joined card that has sshd, SSH stopped and asked, and its
#     server's processes ended (ssh_stopped);
#  2. SSH's table deleted when SSH is stopped, or the card has not joined,
#     or has no sshd; otherwise it stays (SSH's rule fails closed), said;
#  3. the filter and the pages' table deleted when tailscaled is not running
#     (what off_units found); otherwise they stay, said;
#  4. Tailscale's six leftovers, only when tailscaled is not running.
# Every delete is checked as the reset's (table_off). Nothing on the card is
# written: the filter's file, SSH's lock, the sysctl file and the drop-ins
# stay, the lock's own until the factory reset.
off_kernel() {
  local r=0 t ssh_down=yes
  if has_joined && [ -x "$sshd_bin" ]; then
    ssh_stopped || ssh_down=no
  fi
  if [ "$ssh_down" = yes ]; then
    ssh_table_off || r=1
  else
    say "SSH could not be stopped, so its packet filter stays loaded"; r=1
  fi
  if [ "$daemon_left" = yes ]; then
    say "Tailscale is still running, so its packet filter tables stay loaded"; return 1
  fi
  table_off "the card's packet filter" inet link705_tailscale || r=1
  web_filter_off || r=1
  for t in $ts_leftovers; do leftover_off "${t%%:*}" "${t#*:}" || r=1; done
  return $r
}

do_off() {
  local r=0
  guard
  off_units || r=1
  watch_once
  # A switch that could not be taken off: Tailscale stays on for the next
  # boot, so nothing of SSH is stopped and no table deleted.
  switched_on || off_kernel || r=1
  exit $r
}

# ---- the join ----

do_connect() {
  ! has_joined || refuse "this card has already joined a Tailscale network; a factory reset allows another"
  switched_on || refuse "Tailscale is switched off: switch it on first"
  [ -x "$current/tailscale" ] && [ -x "$current/tailscaled" ] || refuse "Tailscale is not installed"
  on_client || refuse "the card is not on a Wi-Fi network with internet (it may be its own network, Link-705)"
  ! mode_running "$up_unit" || refuse "a sign-in is already in progress"
  # Neither start is waited for: the page's request must end within seconds.
  # The sign-in unit is ordered after tailscaled (After=), so its job waits
  # until tailscaled has said it is ready (Type=notify) when both are queued.
  if mode_running "$daemon"; then
    systemctl start --no-block "$up_unit" || { say "the sign-in could not be started"; exit 1; }
  else
    systemctl start --no-block "$daemon" "$up_unit" || { say "Tailscale and its sign-in could not be started"; exit 1; }
  fi
  exit 0
}

do_up() {
  ! has_joined || refuse "this card has already joined a Tailscale network; a factory reset allows another"
  [ -x "$current/tailscale" ] || refuse "Tailscale is not installed"
  local name
  name=$(bridge_name)
  exec "$current/tailscale" up --accept-dns=false --accept-routes=false --ssh=false --hostname="$name" --timeout=600s
}

# ts_cli <arguments...>: Tailscale's own tailscale, on the factory reset's
# own socket while its tailscaled for the sign-out runs (ts_socket), else on
# Tailscale's default one.
ts_socket=""
ts_cli() {
  if [ -n "$ts_socket" ]; then "$current/tailscale" --socket="$ts_socket" "$@"
  else "$current/tailscale" "$@"; fi
}

# ts_status: one ask of tailscale status --json (at most 5 seconds), read by
# python3. Sets backend (BackendState, letters only, or nothing) and tnet
# (the network's MagicDNS suffix: CurrentTailnet.MagicDNSSuffix, else the
# top-level MagicDNSSuffix, only when it is a well-formed DNS name of at most
# 64 characters; never CurrentTailnet.Name, which for a personal account is
# the owner's e-mail address; or nothing). Nothing else of the answer is kept.
backend=""; tnet=""
ts_status() {
  local f
  backend=""; tnet=""
  [ -x "$current/tailscale" ] || return 0
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-status.XXXXXX" 2>/dev/null) || return 0
  scratch=$f
  if run_limited 5 "$f" ts_cli status --json; then
    { IFS= read -r backend; IFS= read -r tnet; } < <(python3 -I -c '
import json, re, sys
try:
    d = json.loads(open(sys.argv[1], "rb").read(1 << 20))
except Exception:
    sys.exit(0)
if not isinstance(d, dict):
    sys.exit(0)
b = d.get("BackendState")
b = b if isinstance(b, str) and re.fullmatch(r"[A-Za-z]{1,32}", b) else ""
# The network: its MagicDNS suffix, never CurrentTailnet.Name (for a personal
# account the e-mail address of the owner). The same rule as card-state.py.
DNS_RE = r"[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*"
t = d.get("CurrentTailnet")
n = ""
for v in ((t.get("MagicDNSSuffix") if isinstance(t, dict) else None), d.get("MagicDNSSuffix")):
    if isinstance(v, str) and len(v) <= 64 and re.fullmatch(DNS_RE, v):
        n = v
        break
sys.stdout.write(b + "\n" + n + "\n")
' "$f" 2>/dev/null)
  fi
  rm -f "$f"; scratch=""
}

# socket_on: ssh.socket is enabled or active. Only a clear answer that it is
# off counts as off; a systemctl that answers nothing counts as on.
socket_on() {
  case "$(systemctl is-enabled ssh.socket 2>/dev/null)" in
    disabled|masked|masked-runtime|not-found) ;;
    *) return 0 ;;
  esac
  case "$(systemctl is-active ssh.socket 2>/dev/null)" in
    inactive|failed) return 1 ;;
  esac
  return 0
}

# stop_ssh <unit...>: stopped now (not for the next boot); a stop that fails,
# or a unit still running afterwards, is said.
stop_ssh() {
  local u r=0
  systemctl stop "$@" || say "$* could not be stopped"
  for u in "$@"; do
    if mode_running "$u"; then say "$u is still running"; r=1
    else say "$u was stopped, so that SSH does not answer on other addresses"; fi
  done
  return $r
}

# listens_only <file> <address>: sshd -T's answer in the file has at least
# one listenaddress line (the keyword in any case: OpenSSH 10.5 prints
# ListenAddress), and every one of them is <address>:<port>.
listens_only() {
  local k v rest n=0
  while read -r k v rest || [ -n "$k" ]; do
    case "$k" in [Ll][Ii][Ss][Tt][Ee][Nn][Aa][Dd][Dd][Rr][Ee][Ss][Ss]) ;; *) continue ;; esac
    n=$((n + 1))
    [ "${v%:*}" = "$2" ] || return 1
  done < "$1"
  [ "$n" -gt 0 ]
}

# ---- the filter: nothing reaches the Tailscale address from another network ----
#
# Linux answers a packet addressed to any of the card's own addresses
# whatever interface it came in on: listening on the Tailscale address alone
# would still let a device on the same Wi-Fi, with one host route through
# the card's Wi-Fi address, reach sshd and the bridge there. The filter is
# one nftables table of the card's own, inet link705_tailscale, with one
# rule: a packet for the card's Tailscale IPv4 address that did not come in
# through tailscale0 or from the card itself (lo) is dropped. Nothing else of
# the card's traffic is touched. The one address, not 100.64.0.0/10: some
# providers and hotspots hand out that range on the Wi-Fi itself.
#
# Its file, /etc/link705/tailscale-filter.nft (644, root), names the same
# address as SSH's lock and is written in the same step, before it: at the
# join before the sign-in is saved, and when the address changes. tailscaled's
# unit loads it before tailscaled starts ("filter"); lock-ssh loads it again
# when the table has gone; only reset removes the file (off takes the table
# out of the kernel while Tailscale is switched off, Task 22).

# filter_text <address>: the filter's file, word for word. nft -f reads it
# as one change: the table made (empty, if it is not there), deleted, and
# made again with the rule, so that loading it again replaces the table.
filter_text() {
  printf '# Link-705: nothing reaches the Tailscale address from another network\ntable inet link705_tailscale\ndelete table inet link705_tailscale\ntable inet link705_tailscale {\n\tchain input {\n\t\ttype filter hook input priority 0; policy accept;\n\t\tiifname != { "tailscale0", "lo" } ip daddr %s drop\n\t}\n}\n' "$1"
}

# filter_loaded <address>: 0 when nft list table inet link705_tailscale
# exits 0 and its answer holds "ip daddr <address> drop"; 1 when nft answers
# and that is not so (no such table, another address); 2, a doubt, when nft
# could not be asked (no file for its answer, not installed or not
# runnable, its time limit, ended by a signal).
filter_loaded() {
  local f rc r=1
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-nft.XXXXXX" 2>/dev/null) || return 2
  scratch=$f
  run_limited "$nft_limit" "$f" nft list table inet link705_tailscale; rc=$?
  if [ "$limited_out" = yes ] || [ "$rc" -ge 126 ]; then r=2
  elif [ "$rc" -eq 0 ] && [[ "$(head -c 65536 "$f")" == *"ip daddr $1 drop"* ]]; then r=0; fi
  rm -f "$f"; scratch=""
  return $r
}

# filter_in_force <address>: the table holds the rule for the address,
# loaded from the file (nft -f, within the limit) when it does not, and also
# when nft could not be asked (the file replaces the table whatever is
# there), then asked again. 0 in force; 1 not, said.
filter_in_force() {
  filter_loaded "$1"
  case $? in
    0) return 0 ;;
    2) say "nft could not be asked whether the card's packet filter is loaded (not installed, could not be run, or no answer within $nft_limit seconds): it is loaded and asked again" ;;
  esac
  run_limited "$nft_limit" /dev/null nft -f "$filter_file"
  if [ "$limited_out" = no ] && filter_loaded "$1"; then return 0; fi
  say "the card's packet filter $filter_file did not load"
  return 1
}

# filter_work <address>: the filter for the address in force: its file
# written, with the card open, when its text differs; its table loaded when
# it is not. 0 in force; 1 not, said. A card that cannot be made read-only
# again afterwards sets filter_side: the filter is in force all the same.
filter_side=no
filter_work() {
  local text
  filter_side=no
  text=$(filter_text "$1"; echo x); text=${text%x}
  if ! same_as "$filter_file" "$text"; then
    card_open || { say "the card could not be made writable: the packet filter could not be written"; return 1; }
    if ! { mkdir -p "$etc" && printf '%s' "$text" | write_atomic "$filter_file" 0644 root:root; }; then
      card_close || say "the card could not be made read-only again (a reboot puts that right)"
      say "the card's packet filter $filter_file could not be written"
      return 1
    fi
    card_close || { say "the card could not be made read-only again (a reboot puts that right)"; filter_side=yes; }
  fi
  filter_in_force "$1"
}

# filter_file_address: the address the filter's file names, when the file is
# a plain file (not a link) owned by the user this runs as (root, on the
# card: the helper runs as root; the tests run it as their own user) and
# holds exactly the filter's text for one Tailscale address. Nothing, and 1,
# otherwise: such a file is never given to nft.
filter_file_address() {
  local a text
  [ -f "$filter_file" ] && [ ! -L "$filter_file" ] && [ -O "$filter_file" ] || return 1
  a=$(sed -n 's/.* ip daddr \([0-9.]*\) drop$/\1/p' "$filter_file" 2>/dev/null | head -n 1)
  is_ts_ip "$a" || return 1
  text=$(filter_text "$a"; echo x); text=${text%x}
  same_as "$filter_file" "$text" || return 1
  printf '%s\n' "$a"
}

# table_off <what> <family> <name> [list option]: the kernel's half of
# taking a table out, shared by the reset (filter_off, web_filter_off,
# ssh_filter_off) and off (off_kernel): nft delete table <family> <name>,
# then nft [option] list table <family> <name>, each within the limit. Gone
# (the listing fails as nft does for no such table; "no such table" at the
# delete is success): 0. A table that nft still lists afterwards, or an nft
# that could not be asked (cut, not runnable, ended by a signal), is said,
# naming <what>; returns 1. No nft at all (127) means no table.
table_off() {
  local rc
  run_limited "$nft_limit" /dev/null nft delete table "$2" "$3"
  run_limited "$nft_limit" /dev/null nft ${4:+"$4"} list table "$2" "$3"; rc=$?
  if [ "$limited_out" = yes ] || [ "$rc" -eq 126 ] || { [ "$rc" -gt 127 ] && [ "$rc" -lt 256 ]; }; then
    say "nft could not be asked whether $1 is gone from the kernel"; return 1
  elif [ "$rc" -eq 0 ]; then
    say "$1 could not be removed from the kernel"; return 1
  fi
  return 0
}

# filter_off: the reset's alone. The table deleted from the kernel and
# checked gone (table_off), and the file removed; a file still there is
# said; returns 1 when either stays.
filter_off() {
  local r=0
  table_off "the card's packet filter" inet link705_tailscale || r=1
  rm -f "$filter_file" "$filter_file".??????
  if [ -e "$filter_file" ] || [ -L "$filter_file" ]; then
    say "the card's packet filter $filter_file could not be removed"; r=1
  fi
  return $r
}

# web_filter_off: the pages' table (Task 18, which the watcher loads, in the
# kernel only) deleted and checked gone (table_off); used by the reset and
# by off. Returns 1 when it stays or nft could not be asked (said).
web_filter_off() { table_off "the card's packet filter for the pages" inet link705_web; }

# do_filter: link705-tailscaled's step before tailscaled starts. On a card
# that has not joined, a missing file is nothing, and a file that is there
# is loaded all the same, its failure said and passed over (exit 0). On a
# joined card, exit 1 (tailscaled is then not started) when the file is
# missing, is not the card's own (filter_file_address), or does not load.
do_filter() {
  local a=""
  guard
  if [ ! -e "$filter_file" ] && [ ! -L "$filter_file" ]; then
    has_joined || exit 0
    say "this card has joined Tailscale, but its packet filter $filter_file is missing: Tailscale is not started"
    exit 1
  fi
  if a=$(filter_file_address); then
    filter_in_force "$a" && exit 0
  else
    say "$filter_file is not the card's own packet filter, so it was not loaded"
  fi
  if has_joined; then say "Tailscale is not started without its packet filter"; exit 1; fi
  say "this card has not joined Tailscale: it goes on without the packet filter"
  exit 0
}

# ---- SSH's table: SSH that does not come through Tailscale is dropped ----
#
# A second table of the card's own, inet link705_ssh, on every joined card
# that has sshd: a TCP packet for one of SSH's ports that did not come in
# through tailscale0 or from the card itself (lo) is dropped, IPv4 and IPv6.
# It holds whatever sshd's own configuration cannot: SSH started by
# ssh.socket, another ListenAddress, no sshd_config.d, logins from outside
# Tailscale not refused. It is in the kernel only, built every time from
# sshd's configuration as it is then (ssh_ports) and the ports the loaded
# table already holds (a port once in it stays until the card restarts or is
# reset: a running sshd may still listen on it), never from a file. Loaded
# first at the join (lock_work), again by lock-ssh when the watcher finds it
# gone, and before SSH starts by ssh-filter, which the two drop-ins run
# (ExecStartPre of ssh.service and ssh.socket). Only reset removes the
# drop-ins; off takes the table out of the kernel once SSH is clearly
# stopped (Task 22), and ssh-filter loads it again when SSH next starts.

# ssh_text <port...>: SSH's table, word for word, for the ports (ascending,
# each once). nft -f reads it as one change, as filter_text's.
ssh_text() {
  local p
  printf '# Link-705: SSH is reached through Tailscale only\ntable inet link705_ssh\ndelete table inet link705_ssh\ntable inet link705_ssh {\n\tchain input {\n\t\ttype filter hook input priority 0; policy accept;\n'
  for p in "$@"; do printf '\t\tiifname != { "tailscale0", "lo" } tcp dport %s drop\n' "$p"; done
  printf '\t}\n}\n'
}

# ssh_port_ok <text>: the text is a port: 1 to 5 digits, 1 to 65535.
ssh_port_ok() { [[ "$1" =~ ^[0-9]{1,5}$ ]] && [ $((10#$1)) -ge 1 ] && [ $((10#$1)) -le 65535 ]; }

# ssh_ports <file>: SSH's ports, in ssh_port_list (ascending, each once, as plain
# numbers): from sshd -T's answer in the file, the second word of every port
# line and the text after the last : of the second word of every
# listenaddress line (keywords in any case); and, when ssh.socket is enabled
# or active (socket_on), from systemctl show -p Listen --value ssh.socket (at
# most 5 seconds; its answer goes to the same file, which has been read by
# then): the first word of each line that is not empty, passed over when it
# begins with / or @ (a UNIX socket), otherwise the text after its last :.
# 0 read; 7, a doubt: a port that is not one, a systemctl that failed or was
# cut, or no port at all.
ssh_port_list=""
ssh_ports() {
  local k v rest p list=""
  ssh_port_list=""
  while read -r k v rest || [ -n "$k" ]; do
    case "$k" in
      [Pp][Oo][Rr][Tt]) p=$v ;;
      [Ll][Ii][Ss][Tt][Ee][Nn][Aa][Dd][Dd][Rr][Ee][Ss][Ss]) p=${v##*:} ;;
      *) continue ;;
    esac
    ssh_port_ok "$p" || return 7
    list+="$((10#$p))"$'\n'
  done < "$1"
  if socket_on; then
    run_limited 5 "$1" systemctl show -p Listen --value ssh.socket || return 7
    while read -r v rest || [ -n "$v" ]; do
      case "$v" in ''|/*|@*) continue ;; esac
      p=${v##*:}
      ssh_port_ok "$p" || return 7
      list+="$((10#$p))"$'\n'
    done < "$1"
  fi
  ssh_port_list=$(printf '%s' "$list" | sort -n -u | tr '\n' ' ')
  ssh_port_list=${ssh_port_list% }
  [ -n "$ssh_port_list" ] || return 7
}

# ssh_loaded <port...>: 0 when nft -n list table inet link705_ssh exits 0
# and its answer holds "tcp dport <port> drop" for every port; 1 when nft
# answers and that is not so; 2, a doubt, when nft could not be asked (as
# filter_loaded). ssh_held_list: the ports the answer holds (every "tcp
# dport <N> drop" whose N is a port, ascending, each once; anything else in
# that place passed over); empty when nft did not answer.
ssh_held_list=""
ssh_loaded() {
  local f rc r=1 l n p held=""
  ssh_held_list=""
  mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-nft.XXXXXX" 2>/dev/null) || return 2
  scratch=$f
  run_limited "$nft_limit" "$f" nft -n list table inet link705_ssh; rc=$?
  if [ "$limited_out" = yes ] || [ "$rc" -ge 126 ]; then r=2
  elif [ "$rc" -eq 0 ]; then
    while IFS= read -r l || [ -n "$l" ]; do
      [[ "$l" =~ tcp\ dport\ ([^ ]+)\ drop ]] || continue
      n=${BASH_REMATCH[1]}
      ssh_port_ok "$n" && held+=" $((10#$n)) "
    done < <(head -c 65536 "$f")
    r=0
    for p in "$@"; do [[ "$held" == *" $p "* ]] || r=1; done
    ssh_held_list=$(printf '%s' "$held" | tr ' ' '\n' | sed '/^$/d' | sort -n -u | tr '\n' ' ')
    ssh_held_list=${ssh_held_list% }
  fi
  rm -f "$f"; scratch=""
  return $r
}

# ssh_in_force <port...>: SSH's table holds the rules for the ports; loaded
# (nft -f of its text in a temporary file in memory, within the limit) when
# it does not, and also when nft could not be asked, then asked again. In
# force already (more rules are fine): no nft -f. A port once in the table
# stays in it: the text loaded is for the ports given and those the loaded
# table holds (ascending, each once); for the ports given alone when nft
# could not be asked. 0 in force; 1 not, said.
ssh_in_force() {
  local t all
  ssh_loaded "$@"
  case $? in
    0) return 0 ;;
    2) say "nft could not be asked whether the card's packet filter for SSH is loaded (not installed, could not be run, or no answer within $nft_limit seconds): it is loaded and asked again" ;;
  esac
  # shellcheck disable=SC2086
  all=$(printf '%s\n' "$@" $ssh_held_list | sort -n -u | tr '\n' ' ')
  all=${all% }
  if mkdir -p "$LINK705_RUN" 2>/dev/null && t=$(mktemp "$LINK705_RUN/tailscale-sshnft.XXXXXX" 2>/dev/null); then
    scratch=$t
    # Numbers alone, one word each, checked by ssh_ports and ssh_loaded.
    # shellcheck disable=SC2086
    if ssh_text $all > "$t"; then
      run_limited "$nft_limit" /dev/null nft -f "$t"
      rm -f "$t"; scratch=""
      # shellcheck disable=SC2086
      if [ "$limited_out" = no ] && ssh_loaded $all; then return 0; fi
    else
      rm -f "$t"; scratch=""
    fi
  fi
  say "the card's packet filter for SSH did not load"
  return 1
}

# ssh_filter_work: SSH's table in force for SSH's ports as sshd -T (and
# ssh.socket) say them now. Returns 0 in force; 4 sshd says its configuration
# is not valid (nothing loaded); 7 sshd could not be asked (no file for its
# answer, not runnable, its 10 second limit, ended by a signal); 1 the ports
# could not be read or the table did not load (said).
ssh_filter_work() {
  local f c
  privsep_dir
  if ! { mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-sshd.XXXXXX" 2>/dev/null); }; then
    say "SSH's configuration could not be checked: no temporary file could be made in $LINK705_RUN"
    return 7
  fi
  scratch=$f
  sshd_check "$f" -T; c=$?
  if [ "$c" -ne 0 ]; then
    rm -f "$f"; scratch=""
    [ "$c" -eq 4 ] && return 4
    say "SSH's configuration could not be checked: sshd -T did not answer within 10 seconds, could not be run, or was ended by a signal"
    return 7
  fi
  if ! ssh_ports "$f"; then
    rm -f "$f"; scratch=""
    say "SSH's ports could not be read (from sshd -T, or from systemctl show for ssh.socket)"
    return 1
  fi
  rm -f "$f"; scratch=""
  # One word for each port: numbers alone, checked by ssh_ports.
  # shellcheck disable=SC2086
  ssh_in_force $ssh_port_list || return 1
}

# do_ssh_filter: the step the two drop-ins run before SSH starts. Exit 0,
# with nothing run and nothing said, on a card that has not joined or has no
# sshd; 0 when SSH's table is in force; 1 (SSH is then not started)
# otherwise. Never the join's lock (lock_work restarts ssh while holding it),
# never the card: nothing written but its temporary files in $LINK705_RUN.
do_ssh_filter() {
  local r
  has_joined || exit 0
  # Task 22: on a joined card SSH is not started while Tailscale is switched
  # off (the socket has no ExecCondition): before anything is run or loaded.
  switched_on || ssh_off_said
  [ -x "$sshd_bin" ] || exit 0
  guard
  ssh_filter_work; r=$?
  [ "$r" -eq 0 ] && exit 0
  [ "$r" -ne 4 ] || say "sshd says its configuration is not valid"
  say "SSH is not started: the card's packet filter for SSH could not be set up"
  exit 1
}

# ssh_off_said: SSH stays off on a joined card whose switch is off: the line
# said, exit 1. Nothing run, nothing written.
ssh_off_said() {
  say "SSH is not started: Tailscale is switched off on this card, and SSH is reached through Tailscale only"
  exit 1
}

# do_ssh_may_run: ssh.service's ExecCondition (Task 22; root's, run by
# systemd, not the pages'). 0 on a card that has not joined, 0 on a joined
# card whose switch is on; 1 on a joined card whose switch is off or cannot
# be read (systemd then skips the unit: not started, not failed). It runs no
# program, takes no lock and writes nothing.
do_ssh_may_run() {
  has_joined || exit 0
  switched_on && exit 0
  ssh_off_said
}

# ssh_table_off: SSH's table deleted from the kernel and checked gone
# (table_off, listed with -n); the reset's and off's.
ssh_table_off() { table_off "the card's packet filter for SSH" inet link705_ssh -n; }

# ssh_filter_off: the reset's alone. SSH's table deleted from the kernel and
# checked gone (ssh_table_off); both drop-ins and their .XXXXXX
# leftovers removed; each .d directory removed when it is then empty (never
# one that holds another file), whatever was found in it; systemctl
# daemon-reload when a drop-in was there. A table or a drop-in that stays is
# said and returns 1; a daemon-reload that fails is said and not counted
# (the reset restarts the card, and systemd reads its units afresh then).
ssh_filter_off() {
  local r=0 d had=no
  ssh_table_off || r=1
  for d in "$ssh_unit_dropin" "$ssh_socket_dropin"; do
    if [ -e "$d" ] || [ -L "$d" ] || [ -n "$(ls -d "$d".?????? 2>/dev/null)" ]; then
      had=yes
      rm -f "$d" "$d".??????
      if [ -e "$d" ] || [ -L "$d" ]; then say "SSH's drop-in $d could not be removed"; r=1; fi
    fi
    rmdir "${d%/*}" 2>/dev/null
  done
  if [ "$had" = yes ]; then
    systemctl daemon-reload || say "systemd could not be told that SSH's drop-ins are gone (daemon-reload): the card's restart after the reset puts that right"
  fi
  return $r
}

# ---- SSH's lock ----

# sshd_check <file> <arguments...>: sshd -T with the arguments (at most 10
# seconds), its answer in the file. 0 answered; 4 sshd refuses its
# configuration (its own exit 255); 7 a doubt: it could not be run, was cut
# at its limit, or ended by a signal (129 to 254: 128 plus its number; a
# kill for lack of memory is 137), or, with -C, any other exit (an sshd that
# does not know -C exits 1). Without -C any other exit is sshd's verdict (4).
sshd_check() {
  local f=$1 rc
  shift
  run_limited 10 "$f" "$sshd_bin" "$@"; rc=$?
  if [ "$limited_out" = yes ] || [ "$rc" -eq 126 ] || [ "$rc" -eq 127 ] ||
     { [ "$rc" -gt 128 ] && [ "$rc" -lt 255 ]; }; then return 7; fi
  [ "$rc" -eq 0 ] && return 0
  [ "$rc" -eq 255 ] && return 4
  [ "${2:-}" = -C ] && return 7
  return 4
}

# privsep_dir: sshd's privilege separation directory /run/sshd there before
# sshd is asked. Debian's sshd -T refuses without it, and only ssh.service
# makes it, so on a card whose SSH was never switched on every check would
# take the "not valid" path [to be confirmed on the bench]. It is in memory:
# made 755, root's, without opening the card. A path of that name that is not
# a directory (a link included), or one that cannot be made, is said; sshd is
# asked all the same and its answer decides.
privsep_dir() {
  local d="$LINK705_ROOT/run/sshd"
  if [ -d "$d" ] && [ ! -L "$d" ]; then return 0; fi
  if [ -e "$d" ] || [ -L "$d" ]; then
    say "$d is there but is not a directory: sshd is asked all the same"; return 1
  fi
  if mkdir -p "${d%/*}" 2>/dev/null && mkdir -m 0755 "$d" 2>/dev/null && chown root:root "$d"; then return 0; fi
  say "sshd's directory $d could not be made: sshd is asked all the same"
  return 1
}

# denies_all <file>: sshd -T's answer in the file has the line
# "denyusers *" (the keyword in any case).
denies_all() {
  local k v rest
  while read -r k v rest || [ -n "$k" ]; do
    case "$k" in [Dd][Ee][Nn][Yy][Uu][Ss][Ee][Rr][Ss]) [ "$v" = '*' ] && [ -z "$rest" ] && return 0 ;; esac
  done < "$1"
  return 1
}

# not_valid <address>: sshd refused its configuration (with the lock in it,
# when there is one). The lock stays and ssh is not restarted; a running
# ssh.service, and ssh.socket when it is on, are stopped and checked: returns
# 4, or 7 (why said) when they could not be stopped.
not_valid() {
  say "sshd's configuration test failed after SSH was locked to $1: the lock stays, and SSH is not restarted"
  if ! stop_running_ssh; then
    why="SSH's configuration could not be checked"; return 7
  fi
  why=""
  return 4
}

# stop_running_ssh: ssh.service unless systemctl says clearly that it is
# stopped (inactive or failed: a doubt stops it), and ssh.socket when it is
# on (socket_on: a doubt counts as on), stopped and checked (stop_ssh); a
# unit that is off is neither stopped nor named. 1 when one is still
# running. ssh_stop_tried: yes once a unit was to be stopped.
ssh_stop_tried=no
stop_running_ssh() {
  local units=""
  case "$(systemctl is-active ssh.service 2>/dev/null)" in
    inactive|failed) ;;
    *) units="ssh.service" ;;
  esac
  socket_on && units="${units:+$units }ssh.socket"
  [ -n "$units" ] || return 0
  ssh_stop_tried=yes
  # Unit names alone, one word each.
  # shellcheck disable=SC2086
  stop_ssh $units
}

# dropin_text <section>: a drop-in's text, word for word: Service for
# ssh.service's, Socket for ssh.socket's. ssh.service's has the condition
# ssh-may-run first (Task 22: systemd skips the unit while Tailscale is
# switched off on a joined card); systemd has no ExecCondition for a socket,
# whose ssh-filter refuses then. tailscale-watch holds the same function (a
# test keeps the two the same): a drop-in that is not word for word this
# text sends its pass to lock-ssh, which writes it anew.
dropin_text() {
  printf "# Link-705: on a card that has joined Tailscale, SSH starts only while Tailscale\n# is switched on, and only once the card's packet filter drops SSH from elsewhere.\n[%s]\n" "$1"
  [ "$1" != Service ] || printf 'ExecCondition=/usr/local/lib/link705/tailscale ssh-may-run\n'
  printf 'ExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n'
}

# How every finding that sshd's own configuration cannot settle ends.
dropped="SSH that does not come through Tailscale is dropped by the card's packet filter"

# lock_findings <address>: sshd's own word on the lock (lock_work's step 7):
# sshd -T, then sshd -T -C for a login to the address from 192.0.2.1 (it
# must hold "denyusers *") and from the address itself (it must not), at
# most 10 seconds each. Another listen address, logins from outside Tailscale
# not refused, and an ask that cannot be made or answered (no file for its
# answer, not runnable, its limit, a signal, no -C, -C's own "not valid") are
# each said in one line and change nothing: SSH's table holds. Returns 4 when
# sshd -T says its configuration is not valid; 0 otherwise.
lock_findings() {
  local f c
  if ! { mkdir -p "$LINK705_RUN" 2>/dev/null && f=$(mktemp "$LINK705_RUN/tailscale-sshd.XXXXXX" 2>/dev/null); }; then
    say "SSH's configuration could not be checked (no temporary file could be made in $LINK705_RUN): $dropped"
    return 0
  fi
  scratch=$f
  sshd_check "$f" -T; c=$?
  if [ "$c" -ne 0 ]; then
    rm -f "$f"; scratch=""
    [ "$c" -eq 4 ] && return 4
    say "SSH's configuration could not be checked (sshd -T did not answer within 10 seconds, could not be run, or was ended by a signal): $dropped"
    return 0
  fi
  listens_only "$f" "$1" || say "SSH's configuration has another ListenAddress than $1: $dropped"
  # The second layer, sshd's own: what it would do with a login to the
  # Tailscale address from a Wi-Fi address (192.0.2.1, an address kept for
  # examples) and from the Tailscale address itself. Refused from the one,
  # not from the other; only sshd's own answer counts.
  sshd_check "$f" -T -C "user=root,host=link705,addr=192.0.2.1,laddr=$1,lport=22"; c=$?
  if [ "$c" -eq 0 ]; then
    if denies_all "$f"; then
      sshd_check "$f" -T -C "user=root,host=link705,addr=$1,laddr=$1,lport=22"; c=$?
      [ "$c" -ne 0 ] || ! denies_all "$f" || c=1
    else
      c=1
    fi
  fi
  rm -f "$f"; scratch=""
  case $c in
    0) ;;
    1) say "SSH's configuration does not refuse logins from outside Tailscale: $dropped" ;;
    *) say "SSH's own refusal of logins from outside Tailscale could not be checked (sshd -T -C did not answer within 10 seconds, could not be run, was ended by a signal, does not know -C, or said the configuration is not valid): $dropped" ;;
  esac
  return 0
}

# lock_work: SSH's table, the filter and SSH's lock (see lock-ssh above).
# Opens the card itself when it writes (inside save's open too: the card
# counts its users), once for the filter's file and once for SSH's files.
# In this order:
#  1. not joined and not saving: 2.
#  2. on a card with sshd: SSH's table (ssh_filter_work). It cannot be set up
#     (9) or sshd could not be asked (7): while saving SSH is left alone (the
#     card does not join), on a joined card ssh.service and ssh.socket are
#     stopped and checked, each when it runs or is on. sshd says "not valid":
#     nothing is loaded, so on a joined card a running ssh (and ssh.socket
#     when on) is stopped and checked here (7 when it cannot be), whatever
#     steps 3 and 4 then find; remembered for step 6. lock-ssh then exits 1.
#  3. the Tailscale address (2 without one), the filter (8), no SSH (3).
#  4. the files, each written only when its text differs, in one opening of
#     the card: the two drop-ins on a card with sshd, then systemctl
#     daemon-reload when a drop-in was written; then SSH's lock and the
#     sysctl file when sshd_config.d is there (a missing one is said and
#     passed over). A drop-in that cannot be written returns before the lock
#     is touched.
#  5. not saving, nothing written, SSH's table in force: done (0 or 6).
#  6. sysctl -w; sshd said "not valid" in step 2: not_valid.
#  7. ssh.socket on, and sshd's own word on the lock (lock_findings): said,
#     SSH not stopped, the work goes on; only sshd -T's "not valid" counts.
#  8. a running ssh.service restarted (try-restart), while saving or when
#     step 4 wrote a file.
# Returns
#   0 SSH's table in force (on a card with sshd), filtered, and SSH's files
#     written (or, on a joined card, nothing to write and nothing done)
#   1 a file of SSH's could not be written (SSH's lock, a drop-in)
#   2 refused (not joined, no single Tailscale address)
#   3 no SSH on this card (filtered all the same)
#   4 locked; sshd's own check said its configuration is not valid, and ssh
#     (and ssh.socket when on) has been stopped and is checked not running
#   6 as 0, but a step on the side failed (the sysctl file, sysctl -w,
#     closing the card, daemon-reload, a try-restart after which ssh was
#     stopped and checked)
#   7 a doubt: sshd could not be asked (no file for its answer, it could not
#     be run, its time limit, ended by a signal), or ssh could not be stopped
#     when it had to be
#   8 the filter could not be written or loaded; nothing of SSH was written
#   9 SSH's table could not be set up (its ports could not be read, or it
#     did not load); nothing was written
# why: the fixed line for tailscale-join.reason when the owner can act on it.
# While saving, the short cut for files that already say the right thing is
# never taken: a save cut short after the write must still restart SSH.
saving=no
why=""
lock_work() {
  local a lock_text sys_text svc_text sock_text r=0 sf=0 wrote=no
  local put_lock=no put_sys=no put_svc=no put_sock=no
  why=""
  if ! has_joined && [ "$saving" != yes ]; then
    say "this card has not joined a Tailscale network: there is nothing to lock SSH to"; return 2
  fi
  # 2. SSH's table, before anything else is asked or written.
  if [ -x "$sshd_bin" ]; then
    ssh_filter_work; sf=$?
    case $sf in
      1) why="the card's packet filter could not be set up, so SSH from outside Tailscale cannot be kept out"
         say "$why"; lock_doubt; return 9 ;;
      7) why="SSH's configuration could not be checked"
         lock_doubt; return 7 ;;
      4) if [ "$saving" != yes ] && ! stop_running_ssh; then
           why="SSH's configuration could not be checked"; return 7
         fi ;;
    esac
  fi
  # 3. The address, the filter (also on a card without SSH: the bridge
  # listens on the same address), SSH at all.
  a=$(ts_address) || { say "tailscale0 has not exactly one Tailscale address: SSH was not locked to it"; return 2; }
  if ! filter_work "$a"; then
    why="the card's packet filter could not be set up, so the Wi-Fi cannot be kept away from the Tailscale address"
    say "$why"; return 8
  fi
  [ "$filter_side" = no ] || r=6
  if [ ! -x "$sshd_bin" ] && [ ! -d "$sshd_dir" ]; then
    say "this card has no SSH server: there is no SSH to lock"; return 3
  fi
  # 4. SSH's files, each only when its text differs.
  lock_text="# Link-705: SSH on the Tailscale address only"$'\n'"ListenAddress $a"$'\n'
  lock_text+='Match Address "*,!100.64.0.0/10,!127.0.0.0/8,!::1"'$'\n''    DenyUsers *'$'\n'
  sys_text="net.ipv4.ip_nonlocal_bind = 1"$'\n'
  if [ -d "$sshd_dir" ]; then
    same_as "$ssh_lock" "$lock_text" || put_lock=yes
    same_as "$nonlocal" "$sys_text" || put_sys=yes
  else
    say "SSH's configuration directory /etc/ssh/sshd_config.d is missing, so SSH is not told to listen on the Tailscale address alone: $dropped"
  fi
  if [ -x "$sshd_bin" ]; then
    svc_text=$(dropin_text Service; echo x); svc_text=${svc_text%x}
    sock_text=$(dropin_text Socket; echo x); sock_text=${sock_text%x}
    same_as "$ssh_unit_dropin" "$svc_text" || put_svc=yes
    same_as "$ssh_socket_dropin" "$sock_text" || put_sock=yes
  fi
  if [ "$put_lock$put_sys$put_svc$put_sock" != nononono ]; then
    card_open || { why="SSH's lock could not be written"; say "the card could not be made writable: $why"; return 1; }
    wrote=yes
    # The drop-ins first: one that cannot be written returns before the
    # lock is touched, so that sshd and the lock never part.
    if { [ "$put_svc" = yes ] && ! { mkdir -p "${ssh_unit_dropin%/*}" && printf '%s' "$svc_text" | write_atomic "$ssh_unit_dropin" 0644 root:root; }; } ||
       { [ "$put_sock" = yes ] && ! { mkdir -p "${ssh_socket_dropin%/*}" && printf '%s' "$sock_text" | write_atomic "$ssh_socket_dropin" 0644 root:root; }; }; then
      card_close
      why="SSH's lock could not be written"
      say "SSH's drop-in could not be written, so SSH could start without its packet filter: $why"
      return 1
    fi
    if [ "$put_svc$put_sock" != nono ]; then
      systemctl daemon-reload || { say "systemd could not be told of SSH's drop-ins (daemon-reload): they count from the next boot"; r=6; }
    fi
    if [ "$put_lock" = yes ] && ! printf '%s' "$lock_text" | write_atomic "$ssh_lock" 0644 root:root; then
      card_close
      why="SSH's lock could not be written"
      say "$why"
      return 1
    fi
    if [ "$put_sys" = yes ]; then
      { mkdir -p "${nonlocal%/*}" && printf '%s' "$sys_text" | write_atomic "$nonlocal" 0644 root:root; } ||
        { say "$nonlocal could not be written: sshd may not start at boot before the Tailscale address is there"; r=6; }
    fi
    card_close || { say "the card could not be made read-only again (a reboot puts that right)"; r=6; }
  fi
  # 5. The short cut.
  if [ "$saving" != yes ] && [ "$wrote" = no ] && [ "$sf" -eq 0 ]; then return $r; fi
  if [ -d "$sshd_dir" ]; then
    sysctl -w net.ipv4.ip_nonlocal_bind=1 > /dev/null || { say "net.ipv4.ip_nonlocal_bind could not be set"; r=6; }
  fi
  [ -x "$sshd_bin" ] || return $r
  # 6. sshd's verdict from step 2.
  if [ "$sf" -eq 4 ]; then not_valid "$a"; return; fi
  # 7. What sshd's configuration cannot settle: said, and SSH's table holds.
  if socket_on; then
    say "SSH on this card is started by ssh.socket, which listens where systemd tells it, not on the Tailscale address alone: $dropped"
  fi
  if [ -d "$sshd_dir" ]; then
    lock_findings "$a" || { not_valid "$a"; return; }
  fi
  # 8. ssh onto its new configuration.
  why=""
  if { [ "$saving" = yes ] || [ "$wrote" = yes ]; } && mode_running ssh.service && ! systemctl try-restart ssh.service; then
    say "SSH could not be restarted onto its new configuration: it is stopped rather than left on its older one"
    if stop_ssh ssh.service; then r=6
    else why="SSH's configuration could not be checked"; return 7; fi
  fi
  return $r
}

# lock_doubt: SSH's table could not be set up, or sshd could not be asked.
# While saving, ssh is left alone (the card does not join; the owner needs
# SSH); on a joined card ssh.service and ssh.socket, each when it runs or is
# on (stop_running_ssh), are stopped and checked.
lock_doubt() {
  [ "$saving" = yes ] && return 0
  stop_running_ssh
}

# do_lock_ssh: a filter that cannot be set up on a joined card stops
# tailscaled, checked: its address, and with it the way in, goes. SSH's table
# that cannot be set up (9) stops SSH itself (lock_work), not tailscaled. When
# step 2 stopped SSH (or tried to), the exit is 1 whatever lock_work returns:
# 2 says nothing changed.
do_lock_ssh() {
  local rc
  join_lock || { say "another step of Tailscale's join or reset is in progress; try again"; exit 1; }
  guard
  lock_work; rc=$?
  [ "$ssh_stop_tried" = yes ] && [ "$rc" -ne 8 ] && exit 1
  case $rc in
    0|3) exit 0 ;;
    2) exit 2 ;;
    8) say "Tailscale is stopped: without the packet filter the Wi-Fi could reach its address"
       systemctl stop "$daemon" > /dev/null 2>&1
       ! mode_running "$daemon" || say "$daemon is still running"
       exit 1 ;;
    *) exit 1 ;;
  esac
}

do_save() {
  local r
  switched_on || refuse "Tailscale is switched off"
  ! has_joined || refuse "this card has joined a Tailscale network already; its sign-in is saved"
  [ -f "$mem_state" ] && [ ! -L "$mem_state" ] && [ -s "$mem_state" ] || refuse "there is no sign-in to save"
  join_lock || { say "another step of Tailscale's join or reset is in progress; try again"; exit 1; }
  # Again under the lock: a reset may have run meanwhile.
  switched_on && ! has_joined || refuse "Tailscale was switched off, or the card has joined, meanwhile"
  guard
  # Under way: an older reason is no longer this run's.
  rm -f "$reason_file"
  # tailscaled writes its state before any sign-in: only Running is a join.
  ts_status
  [ "$backend" = Running ] || refuse "Tailscale is not connected, so there is no join to save"
  # The card is opened only to write: lock_work opens it itself, and only
  # when the filter's file or one of SSH's files must be written (it syncs
  # and closes it again before nft and sshd are asked); SSH's table, and
  # every refusal it knows beforehand, come first. The card is opened here
  # once both tables are loaded and SSH's files written, for the network's
  # name and the copy. A power cut: write_atomic and write_secret sync each
  # file before the next step, so the filter's file, then the lock and the
  # drop-ins, are on the card before the copy is; a cut before the copy
  # leaves no join (the next save writes nothing that is right already),
  # and a cut after it leaves a joined card with all of them.
  saving=yes
  lock_work; r=$?
  case $r in
    0|3|4|6) ;;
    *)
      [ -z "$why" ] || put_line "$reason_file" "$why"
      say "SSH's packet filter, the card's filter or SSH's lock is not in place, so the sign-in was not saved; it is tried again"
      exit 1 ;;
  esac
  card_open || { say "the card could not be made writable; the sign-in was not saved"; exit 1; }
  mkdir -p "$etc"
  { if [ -n "$tnet" ]; then printf '%s\n' "$tnet"; fi; } | write_atomic "$network_file" 0644 root:root ||
    say "the Tailscale network's name could not be saved"
  # write_secret: a copy that is not renamed into place is overwritten before
  # it is removed, so a failed save leaves no sign-in in freed blocks.
  if ! write_secret "$saved" 0600 root:root < "$mem_state"; then
    rm -f "$network_file"
    say "the sign-in could not be saved; it is tried again"
    exit 1
  fi
  rm -f "$reason_file"
  card_close || { say "the card could not be made read-only again (a reboot puts that right)"; exit 1; }
  [ "$r" -ne 4 ] && [ "$r" -ne 6 ] || exit 1
  exit 0
}

# ---- the unit's steps ----

do_restore() {
  has_joined || exit 0
  [ -f "$saved" ] && [ ! -L "$saved" ] || { say "$saved is not a plain file; the sign-in was not restored"; exit 1; }
  [ -d "$mem_dir" ] || mkdir -p -m 0700 "$mem_dir" || { say "cannot make $mem_dir"; exit 1; }
  write_atomic "$mem_state" 0600 < "$saved" || { say "the sign-in could not be restored"; exit 1; }
  exit 0
}

do_may_run() {
  switched_on || { say "Tailscale is switched off"; exit 1; }
  [ -x "$current/tailscaled" ] || { say "Tailscale is not installed"; exit 1; }
  on_client || { say "the card is not a Wi-Fi client: Tailscale is not started"; exit 1; }
  exit 0
}

do_set_name() {
  local name
  [ -x "$current/tailscale" ] || { say "Tailscale is not installed; its name is set when it starts"; exit 0; }
  name=$(bridge_name)
  run_limited 10 /dev/null "$current/tailscale" set --hostname="$name" ||
    say "Tailscale's name could not be set to $name now; it is set at its next start"
  exit 0
}

# ---- reset ----

# wipe <file>: a plain file (not a link) overwritten in place over its whole
# length and synced (card-lib's wipe_file), so that its bytes are no longer
# on the card once it is removed. A file that cannot be overwritten is said;
# returns 1. Anything that is not a plain file is left to rm.
wipe() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 0
  wipe_file "$1" && return 0
  say "$1 could not be overwritten before it was removed: its bytes may still be on the card"
  return 1
}

# The sign-out when tailscaled is not running but could be: a tailscaled of
# the reset's own, from the program in use, with a copy of the saved sign-in
# and a socket in signout_dir; not the unit (its may-run says no while the
# switch is off, and stays as it is), never enabled, never "tailscale up".
# It leads a process group of its own; end_signout ends it (TERM, up to 3
# seconds, then KILL), runs tailscaled --cleanup as the unit's ExecStopPost
# does, and wipes and removes signout_dir, on every way out (close_up). Only
# the run that made signout_dir (signout_made) removes it: a page's
# "tailscale on" or "off" during a reset must not take the directory from
# under the reset's running tailscaled.
signout_pid=""; signout_made=no
end_signout() {
  local n=0
  if [ -n "$signout_pid" ]; then
    kill -TERM -- "-$signout_pid" 2>/dev/null || kill -TERM "$signout_pid" 2>/dev/null
    while kill -0 "$signout_pid" 2>/dev/null && [ "$n" -lt 30 ]; do sleep 0.1; n=$((n + 1)); done
    # Whatever is left of its group.
    kill -KILL -- "-$signout_pid" 2>/dev/null || kill -KILL "$signout_pid" 2>/dev/null
    wait "$signout_pid" 2>/dev/null
    signout_pid=""; ts_socket=""
    run_limited 5 /dev/null env TS_LOGS_DIR="$signout_dir" "$current/tailscaled" --cleanup || say "tailscaled --cleanup did not end well after the sign-out"
  fi
  [ "$signout_made" = yes ] || return 0
  [ -e "$signout_dir" ] || [ -L "$signout_dir" ] || return 0
  wipe "$signout_dir/tailscaled.state"
  rm -rf -- "$signout_dir"
}

# signout_alone: the reset's tailscaled started, waited for until it answers
# with a state that is not Starting (at most signout_wait seconds, and one
# ask more of at most 5), then tailscale logout on its socket (at most
# logout_limit seconds). 0 when signed out. The caller ends it (end_signout).
# The card's Tailscale address is up while it runs: on a card that has the
# filter's file, the filter is loaded first; one that does not load is said
# and the sign-out tried all the same (the bridge is off by then, and sshd's
# own rule refuses logins from outside Tailscale).
signout_alone() {
  local st="$signout_dir/tailscaled.state" t0 fa
  signout_made=yes
  rm -rf -- "$signout_dir"
  mkdir -p -m 0700 "$signout_dir" && write_atomic "$st" 0600 < "$saved" 2>/dev/null || return 1
  if [ -e "$filter_file" ] || [ -L "$filter_file" ]; then
    if ! { fa=$(filter_file_address) && filter_in_force "$fa"; }; then
      say "the card's packet filter could not be loaded; the sign-out is tried all the same"
    fi
  fi
  # TS_LOGS_DIR: the card is writable during a reset. Without it tailscaled
  # makes /var/lib/tailscale on the SD card for its log files and the key it
  # sends them under; with it they are in signout_dir (in memory), removed
  # with it when the sign-out ends.
  set -m
  { TS_LOGS_DIR="$signout_dir" "$current/tailscaled" --state="$st" --statedir="$signout_dir" --socket="$signout_dir/tailscaled.sock" \
      > /dev/null 2>&1 < /dev/null 6>&- 7>&- & } 2>/dev/null
  signout_pid=$!
  set +m
  ts_socket="$signout_dir/tailscaled.sock"
  t0=$SECONDS
  while kill -0 "$signout_pid" 2>/dev/null; do
    ts_status
    case "$backend" in ''|NoState|Starting) ;; *) break ;; esac
    [ $((SECONDS - t0)) -lt "$signout_wait" ] || break
    sleep 0.5
  done
  [ -n "$backend" ] && kill -0 "$signout_pid" 2>/dev/null || return 1
  run_limited "$logout_limit" /dev/null ts_cli logout
}

# The order, and a power cut at any step (the card is open throughout):
#  1. the sign-out, with the saved sign-in and SSH's lock both on the card;
#  2. Tailscale stopped: the reset's own tailscaled, off's work (switch file
#     and units, tailscaled stopped), the sign-in unit; a tailscaled that is
#     still running keeps the lock (step 4 is skipped);
#  3. every copy of the sign-in overwritten, removed, synced; one that is
#     still there keeps the lock and the filter, and so does a tailscaled
#     that is running again (asked a second time, just before them);
#  4. only then the filter (its table, then its file; one that cannot be
#     removed is said, and the reset goes on), SSH's table and its drop-ins
#     (daemon-reload), and SSH's lock (a running ssh restarted onto every
#     address).
# Cut in 1 or 2: the sign-in, the filter's file and the lock are all still on
# the card (a switch that is already off keeps tailscaled from starting at
# boot). Cut in 3: the filter's file and the lock are there, and of the
# sign-in at most a copy, whole or overwritten. Cut after 3's sync: no
# sign-in on the card, the filter's file and the lock still there. Cut in 4
# or later: no sign-in on the card and no tailscaled. So no power cut leaves
# a card that holds a usable saved sign-in with SSH's lock, the filter's file
# or SSH's drop-ins gone, and the sign-in in tailscaled's memory never
# outlives either. A drop-in left by a cut in 4 does nothing on a card that
# has not joined (ssh-filter exits 0 there); the next reset removes it.
# The table is in the kernel only: a reboot empties it, and tailscaled's unit
# loads it again before tailscaled starts.
do_reset() {
  local r=0 had_lock=no was_joined=no keep_lock=no u f big rc
  guard
  # The watcher first, so that it starts no save or lock-ssh from here on.
  systemctl stop "$watcher" > /dev/null 2>&1
  join_lock || say "another step of Tailscale's join was still running; the reset goes on"
  card_open || { say "the card could not be made writable: nothing of Tailscale was removed"; exit 1; }
  has_joined && was_joined=yes

  # 1. The sign-out: through the running tailscaled, or one started for it
  # alone when Tailscale's program is there, the saved sign-in is a plain
  # file and the card is a Wi-Fi client.
  if mode_running "$daemon" && [ -x "$current/tailscale" ]; then
    if run_limited "$logout_limit" /dev/null "$current/tailscale" logout; then echo "signed out of Tailscale"
    else echo "could not sign out: remove this card in Tailscale's console"; fi
  elif [ "$was_joined" = yes ] && [ -x "$current/tailscale" ] && [ -x "$current/tailscaled" ] &&
       [ -f "$saved" ] && [ ! -L "$saved" ] && on_client; then
    if signout_alone; then echo "signed out of Tailscale"
    else echo "could not sign out: remove this card in Tailscale's console"; fi
  elif [ "$was_joined" = yes ]; then
    echo "could not sign out: remove this card in Tailscale's console"
  fi

  # 2. Tailscale stopped, whatever the sign-out did.
  end_signout
  off_units || r=1
  systemctl stop "$up_unit" link705-tailscale-fetch.service > /dev/null 2>&1
  # The removal unit of a build before Tailscale could no longer be removed
  # from the pages, on a card that still has it: stopped in a call of its
  # own, so that a card without it (a stop that fails) changes nothing above.
  systemctl stop link705-tailscale-remove.service > /dev/null 2>&1
  if mode_running "$daemon"; then
    say "Tailscale is still running with the sign-in, so SSH's lock to the Tailscale address is kept"
    r=1; keep_lock=yes
  fi

  # 3. Every copy of the sign-in removed by card-lib's remove_secret (set
  # aside to <file>.XXXXXX, overwritten, removed; a link removed as a link;
  # one that cannot be overwritten is said), then synced; the copy in memory
  # overwritten (it is removed below). A file set aside by a power cut here
  # matches "$saved".?????? and goes at the next reset.
  for f in "$saved" "$saved".?????? "$network_file" "$network_file".??????; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    remove_secret "$f" || r=1
  done
  wipe "$mem_state" || r=1
  sync
  if has_joined; then
    say "the saved sign-in could not be removed, so SSH's lock to the Tailscale address is kept"
    r=1; keep_lock=yes
  fi
  # Asked again: a page's "tailscale on" between step 2's check and the
  # removal above can have started tailscaled with the saved sign-in.
  if [ "$keep_lock" = no ] && mode_running "$daemon"; then
    say "Tailscale is running again with the sign-in, so SSH's lock to the Tailscale address is kept"
    r=1; keep_lock=yes
  fi

  # 4. The filter, the pages' table, SSH's table and its drop-ins, then
  # SSH's lock: here and nowhere else.
  if [ "$keep_lock" = no ]; then
    filter_off || r=1
    web_filter_off || r=1
    ssh_filter_off || r=1
    if [ -e "$ssh_lock" ] || [ -L "$ssh_lock" ] || [ -e "$nonlocal" ] || [ -L "$nonlocal" ]; then had_lock=yes; fi
    rm -f "$ssh_lock" "$ssh_lock".?????? "$nonlocal" "$nonlocal".??????
    if [ -e "$ssh_lock" ] || [ -L "$ssh_lock" ] || [ -e "$nonlocal" ] || [ -L "$nonlocal" ]; then
      say "SSH's lock to the Tailscale address could not be removed"; r=1
    elif [ "$had_lock" = yes ]; then
      sysctl -w net.ipv4.ip_nonlocal_bind=0 > /dev/null || { say "net.ipv4.ip_nonlocal_bind could not be set back"; r=1; }
      if mode_running ssh.service; then
        systemctl try-restart ssh.service || { say "SSH could not be restarted"; r=1; }
      fi
    fi
  fi

  rm -f "$switch_file" "$mem_state"
  if [ -e "$network_file" ] || [ -e "$switch_file" ]; then
    say "the network's name or the switch could not be removed"; r=1
  fi
  # tailscaled's log files and the key it sends them under: the units and
  # this helper keep them in /run (TS_LOGS_DIR), so there are none on the SD
  # card. A tailscaled started by hand on a writable card, or an earlier build
  # of this one, leaves them in /var/lib/tailscale, and one started by hand
  # without --state keeps its sign-in there too (tailscaled.state). Every
  # plain file under it is overwritten before it is removed (card-lib's
  # remove_secret --tree: one name, at most 1 MiB; a larger one, a log file
  # that has grown, is removed without being overwritten and said as a
  # count), no link is followed, then the directory goes.
  if [ -e "$ts_var" ] || [ -L "$ts_var" ]; then
    if [ -d "$ts_var" ] && [ ! -L "$ts_var" ]; then
      big=0
      while IFS= read -r -d '' f; do
        remove_secret --tree "$f"; rc=$?
        case $rc in 0) ;; 2) big=$((big + 1)) ;; *) r=1 ;; esac
      done < <(find "$ts_var" -xdev -type f -print0 2>/dev/null)
      sync
      [ "$big" -eq 0 ] || say "Tailscale's files in /var/lib/tailscale: $big removed without being overwritten: too large, or with a second name"
    fi
    rm -rf -- "$ts_var"
    if [ -e "$ts_var" ] || [ -L "$ts_var" ]; then say "Tailscale's log files on the card could not be removed"; r=1; fi
  fi
  # Nothing of a running Tailscale unit is deleted: while tailscaled or the
  # sign-in unit cannot be stopped the program is left (a client that cannot
  # be ended does not keep it: below).
  if mkdir -p "$LINK705_RUN" && exec 7>>"$LINK705_RUN/tailscale-fetch.lock" && flock -w 30 7; then
    u=""
    for u in "$daemon" "$up_unit" ""; do [ -n "$u" ] && mode_running "$u" && break; done
    if [ -n "$u" ]; then
      say "$u is still running, so Tailscale's program is left on the card"; r=1
    else
      # A client the pages or the watcher started keeps the card from being
      # made read-only again once its files are deleted. One that cannot be
      # ended does not keep the program: the factory reset leaves the card
      # as a fresh flash does, and its restart ends that program.
      end_programs "$troot" ||
        say "a Tailscale program is still running; Tailscale's program is removed all the same, and the card's restart after the reset ends it"
      rm -rf -- "$troot" "$staging" 2>/dev/null
      end_programs "$troot" ||
        say "a Tailscale program is still running from the removed files; the card's restart after the reset ends it"
      if [ -e "$troot" ] || [ -L "$troot" ] || [ -e "$staging" ] || [ -L "$staging" ]; then
        say "Tailscale's program was not removed completely"; r=1
      fi
    fi
  else
    say "an install or removal of Tailscale was still running, so its program was not removed"; r=1
  fi
  rm -f "$connected" "$status" "$size_file" "$latest_file" "$reason_file"
  card_close || { say "the card could not be made read-only again (a reboot puts that right)"; r=1; }
  watch_once
  exit $r
}

# ---- the verbs ----

# card-lib for every verb: run_limited is there.
. "$LINK705_LIB/card-lib.sh"
case "$action" in
  on) do_on ;;
  off) do_off ;;
  connect) do_connect ;;
  up) do_up ;;
  save) do_save ;;
  lock-ssh) do_lock_ssh ;;
  filter) do_filter ;;
  ssh-filter) do_ssh_filter ;;
  ssh-may-run) do_ssh_may_run ;;
  restore) do_restore ;;
  may-run) do_may_run ;;
  set-name) do_set_name ;;
  reset) do_reset ;;
  check) do_check ;;
  install) take_lock; do_install ;;
  start-install) take_lock; start_unit link705-tailscale-fetch.service downloading "the install could not be started" ;;
esac
