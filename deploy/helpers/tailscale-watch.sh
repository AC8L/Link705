#!/usr/bin/env bash
# tailscale-watch [once]: has the bridge, SSH, the card's packet filter and
# the pages follow Tailscale as it comes and goes, and keeps SSH's table
# loaded. Run by link705-tailscale-watch.service (as root, no argument: a
# pass every LINK705_WATCH_SECONDS seconds, a whole number from 1 to 3600,
# default 5, until TERM, which ends it at once with exit 0), and by
# "tailscale off" (once: one pass, exit 0). Exit 2: any other argument.
#
# A pass, in this order:
#  1. The connected flag ($LINK705_RUN/tailscale-connected). Asks Tailscale's
#     tailscale status --json (cut at 5 seconds) and reads BackendState and
#     Self.Online from that one answer with python3 (Task 18): BackendState
#     "Running" exactly with Self.Online exactly true makes the flag;
#     "Running" with Self.Online exactly false removes it (the internet is
#     gone: the bridge goes back to every address), and so does systemctl
#     saying clearly, in time, that link705-tailscaled is not active;
#     anything else (no answer, not JSON, another state, Self.Online missing
#     or of another type, a systemctl that was cut or could not be run)
#     leaves it as it is. With the switch off Tailscale is not asked at all.
#  2. The save. Running (whatever Self.Online says), the switch on and no
#     tailscale.state yet (the card has just joined): runs "tailscale save"
#     (the sign-in to the card, and SSH locked to the Tailscale address).
#  3. The filter and SSH's lock follow the Tailscale address, before the
#     bridge moves onto it, and SSH's table stays loaded. Only while the
#     switch is on (Task 22: with it off a pass, and so tailscale off's
#     once, runs no nft and no lock-ssh, and loads no table). At most one
#     "tailscale lock-ssh" in a pass, on a joined card, run when any of these
#     does not hold. When Tailscale is in force ("tailscale-bind" exits 0,
#     which reads tailscale0's address from ip with the strict check): that
#     address is the ListenAddress in 10-link705-listen.conf (not compared on
#     a card without /etc/ssh/sshd_config.d, which has no lock file; else a
#     file missing or not a plain file does not hold), and nft says, within 2
#     seconds, that the card's table inet link705_tailscale holds the rule
#     for that address ("ip daddr <address> drop"). When Tailscale is not in
#     force but systemctl says link705-tailscaled is active: nft says that
#     the table holds the rule for some Tailscale address. On a card that
#     has sshd, in every pass, also with Tailscale not in force and
#     tailscaled not active: nft -n says, within 2 seconds, that SSH's table
#     inet link705_ssh is there with a line holding "tcp dport" and "drop".
#     On such a card, only in a pass in which the card has a Tailscale
#     address (Tailscale in force; without one lock-ssh refuses before it
#     writes the drop-ins): SSH's two drop-ins are plain files holding word
#     for word today's text (dropin_text: a card that joined with an earlier
#     build has them without ssh.service's ExecCondition, and lock-ssh
#     writes them anew).
#     A lock-ssh that the watcher ran and that did not exit 0 is not run
#     again for 30 seconds (the stamp $LINK705_RUN/tailscale-watch.lock-ssh,
#     written after it on the same clock as the bridge's; one that cannot be
#     written means no pause; a lock-ssh that exits 0 removes it): while SSH's
#     table cannot be set up, SSH is stopped and stays so, without a stop and
#     its journal lines in every pass. The pause holds back lock-ssh only:
#     the bridge's step runs in every pass, and never onto an address the
#     first table does not cover.
#     lock-ssh writes and loads the filter and the lock and loads SSH's
#     table; it stops tailscaled when the filter cannot be loaded, and SSH
#     when SSH's table cannot. The watcher itself never writes, removes or
#     bypasses the lock, the filter or SSH's table and never names ssh to
#     systemctl.
#  4. The bridge. want is what "tailscale-bind bridge" answers (exit 0, one
#     line, a Tailscale IPv4 address and nothing else) or "all" (exit 1, or
#     another answer). A doubt (tailscale-bind missing, cut, or any other
#     exit, such as its 3 for an ip that could not be run) changes nothing in
#     that pass. With the switch off want is "all" and tailscale-bind is not
#     asked: that is tailscale off's single pass. A Tailscale address is
#     wanted only when nft says, within 2 seconds, that the card's table
#     holds the rule for it; otherwise nothing changes in that pass (the
#     filter did not follow, for example a lock-ssh that failed), and the
#     next pass tries again. Only when qft8-bridge is active,
#     /run/qft8-bridge/bind says "all" or a Tailscale address that differs
#     from want, and the watcher has not restarted the bridge in the last 30
#     seconds (the stamp $LINK705_RUN/tailscale-watch.bridge,
#     written before the restart: when it cannot be written there is no
#     restart): systemctl try-restart --no-block qft8-bridge. A bridge that is
#     off stays off. The 30 seconds do not hold back a return to "all" when
#     the switch is off: that is tailscale off's pass, after which no watcher
#     runs.
#  5. The pages (Task 18): they answer through Tailscale only while the card
#     can be reached through it, and on the Wi-Fi in every other case (this
#     rule fails open). Reached: the switch on, and in this pass Tailscale
#     answered BackendState "Running" and Self.Online true, and
#     tailscale-bind exited 0: the table inet link705_web, in the kernel
#     only, is loaded (again) whole with nft -f, within 2 seconds; it drops
#     what is sent to the pages' port ($web_port, as link705-web.service
#     listens; also $gpsd_port, gpsd's TCP port, and UDP $ntp_port, the time
#     server's, in a second set) and does not come in on tailscale0 or lo,
#     for T seconds (30 for a pass of 10 seconds or shorter, else three
#     passes), and loading it again renews them. Clearly not: the switch off (Tailscale not
#     asked); or Tailscale answered in this pass, and not "Running" with
#     Self.Online true; or tailscale-bind exited 1; or systemctl says
#     clearly, in time, that link705-tailscaled is not active: nft delete
#     table inet link705_web, within 2 seconds ("No such file or directory"
#     is success), but only while the rule may be loaded (below). Anything
#     else is a doubt and changes nothing: the rule lapses by itself when
#     doubts last, and when the watcher stops. tailscale-bind is asked by
#     this step only when its answer can change the verdict (Tailscale
#     answered online, or gave no answer), and only when step 3 did not ask
#     it. A failed nft changes no other step and not the exit status.
#     The state, one line in $LINK705_RUN/tailscale-watch.pages: what was
#     said last ("wifi", "tailscale" or "failed"), then whether the rule
#     may be loaded ("loaded" or "gone"), for example "tailscale loaded".
#     No file, or anything else in it, is "wifi gone": nothing loaded since
#     the boot (/run is empty then, and only the watcher loads this table).
#     A load that worked, or that was cut (it may have loaded), makes it
#     "loaded"; one that failed leaves that word as it was (an earlier load
#     may still stand). A delete that worked or answered "No such file or
#     directory" makes it "gone"; one that failed for another reason or was
#     cut leaves it, and the next clearly-not pass tries again. While it is
#     "gone" the step starts no process at all, so a card that never had
#     the rule (its own network, switched on and not joined, offline) runs
#     no nft for it; tailscale-watch once (tailscale off) deletes at once
#     only when the rule may be loaded. A state file that is lost while the
#     table is loaded costs nothing but the rule's own T seconds. One line
#     to the standard output (the journal; tailscale off sends it nowhere)
#     when the pages go to Tailscale only, one when they come back to the
#     Wi-Fi from it (not from a rule that could not be loaded: the pages
#     were said to be on the Wi-Fi then), one when the table could not be
#     loaded, each once per change.
# The verbs' failures are ignored: the next pass tries again (lock-ssh after
# its pause). Every other
# program a pass runs is cut in time (its whole process group: TERM, then
# KILL half a second later), so that a pass ends within seconds whatever
# they do.
#
# /run/qft8-bridge/bind is in a directory of the user qft8. It is read by
# python3 without following a link and without waiting (a regular file only,
# at most 64 bytes); anything but "all" or a Tailscale address, on one line,
# is no bind file.
#
# For the tests: LINK705_ROOT (prefix of /etc, /opt, /usr/sbin and /run/qft8-bridge),
# LINK705_RUN (/run/link705), LINK705_LIB (/usr/local/lib/link705), and
# LINK705_MONOTONIC (whole seconds: the clock of the 30 seconds; else
# /proc/uptime, else the system clock).
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
etc="$LINK705_ROOT/etc/link705"
switch_file="$etc/tailscale"
saved="$etc/tailscale.state"
connected="$LINK705_RUN/tailscale-connected"
stamp="$LINK705_RUN/tailscale-watch.bridge"
lock_stamp="$LINK705_RUN/tailscale-watch.lock-ssh"
pages_said="$LINK705_RUN/tailscale-watch.pages"
bind_file="$LINK705_ROOT/run/qft8-bridge/bind"
sshd_bin="$LINK705_ROOT/usr/sbin/sshd"
sshd_dir="$LINK705_ROOT/etc/ssh/sshd_config.d"
ssh_lock="$sshd_dir/10-link705-listen.conf"
ssh_unit_dropin="$LINK705_ROOT/etc/systemd/system/ssh.service.d/10-link705-tailscale.conf"
ssh_socket_dropin="$LINK705_ROOT/etc/systemd/system/ssh.socket.d/10-link705-tailscale.conf"
ts_cli="$LINK705_ROOT/opt/tailscale/current/tailscale"
daemon=link705-tailscaled
bridge=qft8-bridge
gap=30
# The pages' port: the one deploy/link705-web.service listens on (--listen=*:80).
web_port=80
# gpsd (TCP) and the time server (UDP) follow the pages' rule.
gpsd_port=2947
ntp_port=123

usage() { echo "usage: tailscale-watch [once]" >&2; exit 2; }
case $# in
  0) mode=loop ;;
  1) [ "$1" = once ] || usage; mode=once ;;
  *) usage ;;
esac

octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
ts_re="100\\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\\.$octet\\.$octet"
addr_re="^$ts_re\$"

child=""; limited_child=""; cut=""; sleeper=""; out=""; status=""; rules=""
# $out: the answer of the program limited last ran; $status: Tailscale's
# status, while python3 reads it; $rules: the pages' table, while nft reads
# it. All three made once, gone on the way out.
cleanup() { rm -f ${out:+"$out"} ${status:+"$status"} ${rules:+"$rules"}; }
# TERM, INT, HUP: what runs is ended (a bounded read killed with its group, a
# verb sent TERM, as systemd does too), and the watcher exits 0 at once.
on_signal() {
  trap '' TERM INT HUP
  [ -z "$limited_child" ] || kill -KILL -- "-$limited_child" 2>/dev/null || kill -KILL "$limited_child" 2>/dev/null
  [ -z "$child" ] || kill -TERM "$child" 2>/dev/null
  [ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null
  cleanup
  exit 0
}
trap on_signal TERM INT HUP
trap cleanup EXIT

# limited <seconds> <command...>: the command's standard output to $out. It
# leads a process group of its own (job control on around its start only, as
# qft8-bridge-run's ask_bind does); past the time the group is sent TERM, and
# KILL half a second later. Fails when it was cut (cut is then "yes") or failed.
# Not coreutils timeout: the tests also run where there is none.
limited() {
  local cap=$(($1 * 20)) n=0 r
  shift
  cut=""
  # bash itself may say something about the new group (seen on macOS):
  # not a word of it reaches the journal or tailscale off's caller.
  set -m
  { "$@" > "$out" 2>/dev/null < /dev/null & } 2>/dev/null
  limited_child=$!
  set +m
  while kill -0 "$limited_child" 2>/dev/null && [ "$n" -lt "$cap" ]; do sleep 0.05; n=$((n + 1)); done
  if kill -0 "$limited_child" 2>/dev/null; then
    kill -TERM -- "-$limited_child" 2>/dev/null || kill -TERM "$limited_child" 2>/dev/null
    n=0
    while kill -0 "$limited_child" 2>/dev/null && [ "$n" -lt 10 ]; do sleep 0.05; n=$((n + 1)); done
    kill -KILL -- "-$limited_child" 2>/dev/null || kill -KILL "$limited_child" 2>/dev/null
    wait "$limited_child" 2>/dev/null
    limited_child=""; cut=yes
    return 1
  fi
  wait "$limited_child"; r=$?
  # Whatever it left running in its group goes with it.
  kill -KILL -- "-$limited_child" 2>/dev/null
  limited_child=""
  return $r
}

# verb <verb>: the card's tailscale helper, in the background and waited for
# (so that a TERM is acted on at once); not cut in time. Returns its exit,
# which only the lock-ssh pause looks at.
verb() {
  local r
  "$LINK705_LIB/tailscale" "$1" < /dev/null > /dev/null &
  child=$!
  wait "$child"; r=$?
  child=""
  return $r
}

# first_line <file>: its first line; nothing when it cannot be read. For
# root's files only.
first_line() { local l=; { IFS= read -r l < "$1"; } 2>/dev/null; printf '%s' "$l"; }
switched_on() { [ "$(first_line "$switch_file")" = on ]; }
has_joined() { [ -e "$saved" ] || [ -L "$saved" ]; }

# is_active <unit>: 0 when systemctl says "active", in time; 1 when it says
# another state (a word of small letters and hyphens), in time; 2, a doubt,
# when it was cut, could not be run or was ended by a signal (exit 126 and
# more), or said nothing of that kind.
is_active() {
  local a r
  limited 5 systemctl is-active "$1"; r=$?
  [ -z "$cut" ] && [ "$r" -lt 126 ] || return 2
  a=$(head -c 16 "$out")
  [ "$a" = active ] && return 0
  case "$a" in ''|*[!a-z-]*) return 2 ;; esac
  return 1
}

# daemon_active: is_active for link705-tailscaled, asked once in a pass
# (daemon_rc, emptied at the start of each), so that one that hangs costs
# one cut per pass.
daemon_rc=""
daemon_active() {
  if [ -z "$daemon_rc" ]; then is_active "$daemon"; daemon_rc=$?; fi
  return "$daemon_rc"
}

# ask_tailscale: Tailscale's tailscale status --json, in time, in ts_state:
# "online" (BackendState "Running" and Self.Online true, exactly), "offline"
# ("Running" and Self.Online false, exactly), "running" ("Running" and
# Self.Online missing or of another type), "other" (JSON, but not
# "Running"), or "none" (no program, no answer in time, not JSON).
ts_state=none
ask_tailscale() {
  local r
  ts_state=none
  [ -x "$ts_cli" ] || return 0
  limited 5 "$ts_cli" status --json && cp "$out" "$status" 2>/dev/null || return 0
  limited 3 python3 -I -B -c '
import json, sys
try:
    with open(sys.argv[1], "rb") as f:
        d = json.loads(f.read(4 << 20))
except Exception:
    sys.exit(0)
if not isinstance(d, dict) or d.get("BackendState") != "Running":
    sys.stdout.write("other")
    sys.exit(0)
me = d.get("Self")
online = me.get("Online") if isinstance(me, dict) else None
sys.stdout.write("online" if online is True else "offline" if online is False else "running")
' "$status"
  r=$?
  : > "$status"
  [ "$r" -eq 0 ] || return 0
  case "$(head -c 16 "$out")" in
    online) ts_state=online ;; offline) ts_state=offline ;; running) ts_state=running ;; other) ts_state=other ;;
  esac
}

# ask_bind [bridge]: tailscale-bind's address, in time, in answer: exit 0
# and its output exactly one line, a Tailscale address: returns 0. Returns 1
# for a clear "not in force" (exit 1, or exit 0 with anything but such a
# line), 2 for a doubt: tailscale-bind missing, cut, ended by anything else
# (its exit 3: ip could not be run). A tailscale-bind that had to be cut is
# not asked again in the same pass (bind_cut), so that it costs one cut per
# pass, not two.
answer=""; bind_cut=no
ask_bind() {
  local c a r
  answer=""
  [ -x "$LINK705_LIB/tailscale-bind" ] && [ "$bind_cut" = no ] || return 2
  limited 2 "$LINK705_LIB/tailscale-bind" "$@"; r=$?
  if [ -n "$cut" ]; then bind_cut=yes; return 2; fi
  case "$r" in 0) ;; 1) return 1 ;; *) return 2 ;; esac
  c=$(head -c 32 "$out"; echo x); c=${c%x}
  case "$c" in *$'\n') a=${c%$'\n'} ;; *) return 1 ;; esac
  [[ "$a" =~ $addr_re ]] || return 1
  answer=$a
}

# filter_holds [address]: nft lists the card's table, in time, and its
# answer holds the rule for the address, or, with none, for some Tailscale
# address. nft runs as root here, as the watcher does.
filter_holds() {
  local text re
  limited 2 nft list table inet link705_tailscale || return 1
  text=$(head -c 65536 "$out")
  if [ $# -eq 1 ]; then [[ "$text" == *"ip daddr $1 drop"* ]]; return; fi
  re="ip daddr ($ts_re) drop"
  [[ "$text" =~ $re ]]
}

# ssh_holds: nft -n lists SSH's table (Task 15), in time, and a line of its
# answer holds both "tcp dport" and "drop". nft runs as root here.
ssh_holds() {
  local l
  limited 2 nft -n list table inet link705_ssh || return 1
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in *"tcp dport"*drop*) return 0 ;; esac
  done < <(head -c 65536 "$out")
  return 1
}

# read_bind: what the running bridge bound to, in bound: "all" or a
# Tailscale address; nothing when the file is not there or not one of those.
# Opened without following a link and without waiting, its type checked on
# what was opened, at most 64 bytes read.
bound=""
read_bind() {
  local v
  bound=""
  limited 3 python3 -I -B -c '
import os, re, stat, sys
try:
    fd = os.open(sys.argv[1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_NOCTTY)
except OSError:
    sys.exit(0)
try:
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        sys.exit(0)
    data = os.read(fd, 65)
except OSError:
    sys.exit(0)
finally:
    os.close(fd)
if len(data) <= 64:
    m = re.fullmatch(rb"(all|" + sys.argv[2].encode() + rb")\n?", data)
    if m:
        sys.stdout.write(m.group(1).decode())
' "$bind_file" "$ts_re" || return 0
  v=$(head -c 16 "$out")
  if [ "$v" = all ] || [[ "$v" =~ $addr_re ]]; then bound=$v; fi
}

# now: whole seconds on a clock that does not jump (see above).
now() {
  local t
  case "${LINK705_MONOTONIC:-}" in
    ''|*[!0-9]*) ;;
    *) printf '%s' "$LINK705_MONOTONIC"; return ;;
  esac
  t=$(first_line /proc/uptime); t=${t%%[!0-9]*}
  [ -n "$t" ] || t=$(date +%s)
  printf '%s' "$t"
}

# held [stamp]: the stamp (the bridge's by default) was written less than 30
# seconds ago. A stamp that is missing, not a number of at most 12 digits,
# or in the future does not hold.
held() {
  local s t
  s=$(first_line "${1:-$stamp}")
  case "$s" in ''|*[!0-9]*|?????????????*) return 1 ;; esac
  t=$(now)
  [ $((10#$t - 10#$s)) -ge 0 ] && [ $((10#$t - 10#$s)) -lt "$gap" ]
}

# restart_bridge: the stamp first, read back; no stamp, no restart.
restart_bridge() {
  local t
  t=$(now)
  { printf '%s\n' "$t" > "$stamp"; } 2>/dev/null
  [ "$(first_line "$stamp")" = "$t" ] || return 0
  limited 5 systemctl try-restart --no-block "$bridge"
}

# lock_ssh: tailscale lock-ssh, unless one the watcher ran failed less than
# 30 seconds ago. A lock-ssh that fails writes the stamp (one that cannot be
# written: no pause); one that exits 0 removes it.
lock_ssh() {
  held "$lock_stamp" && return 0
  if verb lock-ssh; then rm -f "$lock_stamp" 2>/dev/null
  else { printf '%s\n' "$(now)" > "$lock_stamp"; } 2>/dev/null
  fi
  return 0
}

# dropin_text <section>: SSH's drop-in, word for word, as tailscale lock-ssh
# writes it (the same function as in tailscale.sh; a test keeps the two the
# same).
dropin_text() {
  printf "# Link-705: on a card that has joined Tailscale, SSH starts only while Tailscale\n# is switched on, and only once the card's packet filter drops SSH from elsewhere.\n[%s]\n" "$1"
  [ "$1" != Service ] || printf 'ExecCondition=/usr/local/lib/link705/tailscale ssh-may-run\n'
  printf 'ExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n'
}

# dropin_today <file> <section>: the drop-in is a plain file (not a link)
# holding exactly today's text. Read by the shell itself: no program started.
dropin_today() {
  local c="" want
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  # read finds a NUL only in a file that is not text: not today's.
  if IFS= read -r -d '' c < "$1" 2>/dev/null; then return 1; fi
  want=$(dropin_text "$2"; echo x)
  [ "${c}x" = "$want" ]
}

# locked_to: the ListenAddress in SSH's lock; nothing when the file is
# missing, not a plain file, or names none.
locked_to() {
  local l
  [ -f "$ssh_lock" ] && [ ! -L "$ssh_lock" ] || return 0
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in "ListenAddress "*) printf '%s' "${l#ListenAddress }"; return 0 ;; esac
  done < "$ssh_lock" 2>/dev/null
}

pass() {
  local on=no running=no want need_lock plain=""
  bind_cut=no; daemon_rc=""; ts_state=none
  switched_on && on=yes
  # 1. the connected flag, from BackendState and Self.Online
  [ "$on" = no ] || ask_tailscale
  case "$ts_state" in online|offline|running) running=yes ;; esac
  if [ "$ts_state" = online ]; then
    [ -e "$connected" ] || : > "$connected" 2>/dev/null
  elif [ "$ts_state" = offline ]; then
    rm -f "$connected"
  elif [ -e "$connected" ]; then
    # Only a clear "not active" removes it; a doubt leaves it.
    daemon_active; [ $? -ne 1 ] || rm -f "$connected"
  fi
  # 2. the save
  if [ "$running" = yes ] && ! has_joined; then verb save; fi
  # 3. the filter, SSH's lock, SSH's table and drop-ins, before the bridge
  # moves: at most one lock-ssh. SSH's table is asked in every pass on a
  # joined card that has sshd while the switch is on, whatever Tailscale is
  # doing. With the switch off nothing of this runs (Task 22): no nft, no
  # lock-ssh.
  if [ "$on" = yes ] && has_joined; then
    need_lock=no
    ask_bind; plain=$?
    if [ "$plain" -eq 0 ]; then
      if { [ -d "$sshd_dir" ] && [ "$answer" != "$(locked_to)" ]; } || ! filter_holds "$answer"; then need_lock=yes; fi
    elif daemon_active; then
      filter_holds || need_lock=yes
    fi
    # A drop-in that is not today's counts only with an address in this
    # pass: lock-ssh refuses before it writes them without one.
    if [ -x "$sshd_bin" ] && { { [ "$plain" -eq 0 ] && { ! dropin_today "$ssh_unit_dropin" Service || ! dropin_today "$ssh_socket_dropin" Socket; }; } || ! ssh_holds; }; then
      need_lock=yes
    fi
    [ "$need_lock" = no ] || lock_ssh
  fi
  # 4. the bridge
  if is_active "$bridge"; then
    read_bind
    if [ -n "$bound" ]; then
      # Switched off, the bridge wants every address whatever tailscale-bind
      # says: this is tailscale off's single pass, and no other follows.
      # Switched on, a doubt (want empty) changes nothing in this pass.
      if [ "$on" = no ]; then want=all
      else
        ask_bind bridge
        case $? in 0) want=$answer ;; 1) want=all ;; *) want="" ;; esac
      fi
      # Never onto a Tailscale address the loaded filter does not cover:
      # the bridge stays where it is and the next pass tries again.
      if [ -n "$want" ] && [ "$bound" != "$want" ] && { [ "$want" = all ] || filter_holds "$want"; }; then
        if { [ "$on" = no ] && [ "$want" = all ]; } || ! held; then restart_bridge; fi
      fi
    fi
  fi
  # 5. the pages
  pages_step
  return 0
}

# pages_text <seconds>: the pages' table, whole, for nft -f.
pages_text() {
  printf '# Link-705: the pages, gpsd and the time server answer through Tailscale only while the card can be reached through it\ntable inet link705_web\ndelete table inet link705_web\ntable inet link705_web {\n\tset closed {\n\t\ttype inet_service\n\t\tflags timeout\n\t\telements = { %s timeout %ss, %s timeout %ss }\n\t}\n\tset closed_udp {\n\t\ttype inet_service\n\t\tflags timeout\n\t\telements = { %s timeout %ss }\n\t}\n\tchain input {\n\t\ttype filter hook input priority filter; policy accept;\n\t\tiifname != { "tailscale0", "lo" } tcp dport @closed drop\n\t\tiifname != { "tailscale0", "lo" } udp dport @closed_udp drop\n\t}\n}\n' "$web_port" "$1" "$gpsd_port" "$1" "$ntp_port" "$1"
}

# pages_read: the state (see above) in said and loaded.
said=wifi; loaded=gone
pages_read() {
  local l
  l=$(first_line "$pages_said")
  said=wifi; loaded=gone
  case "$l" in
    "wifi gone"|"wifi loaded"|"tailscale gone"|"tailscale loaded"|"failed gone"|"failed loaded")
      said=${l% *}; loaded=${l#* } ;;
  esac
}

# pages_write <said> <loaded> [line]: the line said when <said> differs from
# the state's; the state written when it changed.
pages_write() {
  [ "$1" = "$said" ] || [ -z "${3:-}" ] || printf '%s\n' "$3"
  [ "$1 $2" = "$said $loaded" ] || { printf '%s %s\n' "$1" "$2" > "$pages_said"; } 2>/dev/null
  said=$1; loaded=$2
}

# pages_step: step 5 (see above). Uses pass's on, ts_state and plain (this
# pass's tailscale-bind, asked here only when it can change the verdict).
pages_step() {
  local verdict="" t
  pages_read
  if [ "$on" = no ]; then verdict=not
  else
    case "$ts_state" in online|none) ;; *) verdict=not ;; esac
    # With the rule gone only "reached" would start anything.
    [ -n "$verdict" ] || [ "$loaded" = loaded ] || [ "$ts_state" = online ] || return 0
    if [ -z "$verdict" ]; then
      if [ -z "$plain" ]; then ask_bind; plain=$?; fi
      if [ "$plain" -eq 1 ]; then verdict=not
      elif [ "$ts_state" = online ] && [ "$plain" -eq 0 ]; then verdict=reached
      elif [ "$loaded" = loaded ]; then daemon_active; [ $? -ne 1 ] || verdict=not
      fi
    fi
  fi
  case "$verdict" in
    reached)
      if [ "$seconds" -le 10 ]; then t=30; else t=$((seconds * 3)); fi
      if { pages_text "$t" > "$rules"; } 2>/dev/null && limited 2 nft -f "$rules"; then
        pages_write tailscale loaded "tailscale-watch: the pages answer through Tailscale only"
      elif [ -n "$cut" ]; then
        pages_write failed loaded "tailscale-watch: the pages' rule could not be loaded; they answer on the Wi-Fi"
      else
        pages_write failed "$loaded" "tailscale-watch: the pages' rule could not be loaded; they answer on the Wi-Fi"
      fi ;;
    not)
      [ "$loaded" = loaded ] || return 0
      if limited 2 sh -c 'exec nft delete table inet link705_web 2>&1' ||
         { [ -z "$cut" ] && grep -q "No such file or directory" "$out"; }; then
        # Back from Tailscale only is said; from a rule that could not be
        # loaded the pages were said to be on the Wi-Fi already.
        if [ "$said" = tailscale ]; then
          pages_write wifi gone "tailscale-watch: the pages answer on the Wi-Fi again"
        else
          pages_write wifi gone
        fi
      fi ;;
  esac
  return 0
}

seconds=${LINK705_WATCH_SECONDS:-5}
case "$seconds" in
  ''|*[!0-9]*|?????*) seconds=5 ;;
  *) seconds=$((10#$seconds)); [ "$seconds" -ge 1 ] && [ "$seconds" -le 3600 ] || seconds=5 ;;
esac

# Without a file for the programs' answers nothing can be asked: the pass is
# skipped (and with it every restart).
# temp_files: $out, $status and $rules made, if they are not there yet.
temp_files() {
  mkdir -p "$LINK705_RUN" 2>/dev/null
  [ -n "$out" ] || out=$(mktemp "$LINK705_RUN/tailscale-watch.XXXXXX" 2>/dev/null) || out=""
  [ -n "$status" ] || status=$(mktemp "$LINK705_RUN/tailscale-watch.XXXXXX" 2>/dev/null) || status=""
  [ -n "$rules" ] || rules=$(mktemp "$LINK705_RUN/tailscale-watch.XXXXXX" 2>/dev/null) || rules=""
  [ -n "$out" ] && [ -n "$status" ] && [ -n "$rules" ]
}
if [ "$mode" = once ]; then
  ! temp_files || pass
  exit 0
fi
while :; do
  ! temp_files || pass
  sleep "$seconds" &
  sleeper=$!
  wait "$sleeper"
  sleeper=""
done
