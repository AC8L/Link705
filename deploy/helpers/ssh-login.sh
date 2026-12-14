#!/usr/bin/env bash
# ssh-login generate | on | off | reset: the SSH login of a card made from the
# image. Run through sudo by the SSH page (generate, on, off) and by the
# factory reset (reset).
#
#   generate  makes a password for the card's login, switches SSH on (now and
#             at every boot) and prints the password on standard output,
#             once: the card keeps only its hash, so it cannot be shown again.
#             It is done ONCE. The card's pages ask nobody who they are: if a
#             password could be made again, anyone on the card's network
#             could give themselves one and log in. So a login that already
#             has a password of its own is refused, and a forgotten password
#             is replaced only after a factory reset (which runs "reset").
#   on        switches SSH on again (now and at every boot), with the
#             password the login has. Refused while it has none.
#   off       switches SSH off (now and at every boot). The password is kept,
#             for "on". Sessions that are open stay open until they are
#             closed.
#   reset     the login as a freshly flashed card has it, for the factory
#             reset and the image's first boot (no page asks for it); every
#             part is tried, and the exit is 1 if any failed:
#               SSH off now and at every boot, first, so that a later failure
#               leaves nothing listening;
#               the login's processes ended (pkill -KILL -u, the processes
#               running as the login only; at most five seconds for them to
#               go), so that no file of its home is held open. Not loginctl
#               terminate-user: that ends the whole session, and a sudo
#               factory-reset started from it would end with it;
#               no password: its field in /etc/shadow exactly ! (usermod -p),
#               no hash kept behind a lock, so that "generate" can be run
#               once more;
#               /etc/shadow-, the copy shadow-utils keeps of the file before
#               the change (it holds the old hash): overwritten in place,
#               then a copy of /etc/shadow;
#               its home (a directory directly under /home, not a link, owned
#               by the login; anything else is left): every entry removed,
#               no link followed, on its own file system only; then, only
#               when nothing was left, /etc/skel's entries copied in and given
#               to the login (the home itself keeps its mode and owner). Keys
#               in authorized_keys go with it;
#               root's /root/.ssh and /root/.bash_history removed;
#               sudo rules added by hand: every plain file in /etc/sudoers.d
#               that is neither named in the image's record
#               (/etc/link705/sudoers-shipped, written by the first boot) nor
#               named link705-*; without the record nothing there is removed,
#               and that is said;
#               new SSH host keys: the old private keys overwritten in place
#               and removed with their .pub, then ssh-keygen -A.
#             One line per part on standard output, each failure on standard
#             error; never a file's content, a key or a hash.
#
# A card from the image has SSH off until "generate" is run. Which login this
# is about is written on the card by the image: /etc/link705/ssh-login, one
# line user=<name>. A card from an image before that one has
# /etc/link705/default-login (user=<name> and the public password's hash)
# instead, and counts too: while its login still has that public password,
# "generate" replaces it (once). A card with neither was set up by its owner
# with the installer: its login and its SSH are the owner's, and every word
# is refused.
#
# The password: 16 letters and digits in four groups, xxxx-xxxx-xxxx-xxxx,
# from /dev/urandom, without the characters that are easily mixed up (0 O, 1
# l I). It is given to chpasswd on its standard input: never on a command
# line, in a program's environment or in a message. sudo on such a card asks
# for the same password.
# Exit 0 done, 1 failed, 2 refused (nothing changed).
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
etc="$LINK705_ROOT/etc/link705"
# The units that let SSH in. ssh.socket is off on Raspberry Pi OS; it is
# switched off with the service so that nothing starts sshd again.
SSH_SERVICE=ssh.service
SSH_SOCKET=ssh.socket

refuse() { echo "ssh-login: $1" >&2; exit 2; }
usage() { refuse "usage: ssh-login generate | on | off | reset"; }

[ $# -eq 1 ] || usage
action=$1
case "$action" in generate|on|off|reset) ;; *) usage ;; esac

# login_user: the login named by the image's marker, in $user. Only a plain
# file's first user= line counts, and only a name a login can have.
login_user() {
  local f line
  user=''
  for f in "$etc/ssh-login" "$etc/default-login"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in user=*) user=${line#user=}; break ;; esac
    done < <(head -c 4096 "$f")
    [ -z "$user" ] || break
  done
  [ -n "$user" ] || return 1
  [ "${#user}" -le 32 ] || return 1
  case "$user" in [a-z_]*) ;; *) return 1 ;; esac
  case "$user" in *[!a-z0-9_-]*) return 1 ;; esac
  return 0
}

login_user || refuse "this card's login is its owner's (it was not made from the image): its SSH is not managed here"
# The login must exist and be a person's (1000 to 59999), never root or a
# service's.
entry=$(getent passwd "$user") || refuse "the card has no login named $user"
uid=${entry#*:*:}; uid=${uid%%:*}
case "$uid" in ''|*[!0-9]*) refuse "cannot read the number of the login $user" ;; esac
if [ "$uid" -lt 1000 ] || [ "$uid" -ge 60000 ]; then
  refuse "$user is not a login for a person (its number is $uid)"
fi

# new_password: 16 characters in four groups, in $pass. Fails if the card
# cannot give enough random characters.
new_password() {
  local raw
  raw=$(tr -dc 'A-HJ-NP-Za-km-z2-9' < /dev/urandom 2>/dev/null | head -c 16)
  [ "${#raw}" -eq 16 ] || return 1
  case "$raw" in *[!A-Za-z0-9]*) return 1 ;; esac
  pass="${raw:0:4}-${raw:4:4}-${raw:8:4}-${raw:12:4}"
}

# password_state: what the login has, in $pw:
#   none    no password: its field in shadow is empty or locked (! or *), as
#           the image ships it and as "reset" leaves it
#   public  still the public password of an older image: the hash that image
#           noted in default-login for this login
#   own     a password of its own: generated here, or set by hand
# Fails when the login's entry cannot be read. Hashes are only compared,
# never printed.
password_state() {
  local entry field f line muser='' mhash=''
  entry=$(getent shadow "$user") || return 1
  case "$entry" in "$user":*) ;; *) return 1 ;; esac
  field=${entry#*:}; field=${field%%:*}
  case "$field" in ''|'!'*|'*'*) pw=none; return 0 ;; esac
  pw=own
  f="$etc/default-login"
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      user=*) [ -n "$muser" ] || muser=${line#user=} ;;
      hash=*) [ -n "$mhash" ] || mhash=${line#hash=} ;;
    esac
  done < <(head -c 4096 "$f")
  if [ "$muser" = "$user" ] && [ -n "$mhash" ] && [ "$field" = "$mhash" ]; then pw=public; fi
  return 0
}

# One at a time: two "generate" at once must not both find the login without
# a password, or one of the two passwords shown would not be the login's.
mkdir -p "$LINK705_RUN" || { echo "ssh-login: cannot make $LINK705_RUN" >&2; exit 1; }
exec 6>>"$LINK705_RUN/ssh-login.lock" || { echo "ssh-login: cannot open its lock file" >&2; exit 1; }
flock -w 60 6 || { echo "ssh-login: another action is in progress; try again in a moment" >&2; exit 1; }

pw=''
case "$action" in
  generate|on)
    password_state || { echo "ssh-login: cannot read the password entry of $user; nothing was changed" >&2; exit 1; }
    if [ "$action" = generate ] && [ "$pw" = own ]; then
      refuse "a password was already generated for $user, and it is generated only once. If it is forgotten, do a factory reset: after it SSH is off and a new password can be generated"
    fi
    if [ "$action" = on ] && [ "$pw" = none ]; then
      refuse "no password was generated for $user yet: generate one first"
    fi ;;
esac

if [ "$action" = generate ]; then
  pass=''
  new_password || { echo "ssh-login: could not make a password" >&2; exit 1; }
fi

. "$LINK705_LIB/card-lib.sh"

# ssh_on: SSH on now and at every boot. What failed is said.
ssh_on() {
  systemctl enable "$SSH_SERVICE" >/dev/null 2>&1 || {
    echo "ssh-login: SSH could not be switched on for the next boot" >&2; return 1; }
  systemctl start "$SSH_SERVICE" >/dev/null 2>&1
  systemctl is-active --quiet "$SSH_SERVICE" || { echo "ssh-login: SSH did not start" >&2; return 1; }
}

# ssh_off: SSH off now and at every boot. What failed is said; every step is
# tried all the same.
ssh_off() {
  local r=0
  systemctl disable "$SSH_SERVICE" "$SSH_SOCKET" >/dev/null 2>&1 ||
    systemctl disable "$SSH_SERVICE" >/dev/null 2>&1 || {
      echo "ssh-login: SSH could not be switched off for the next boot" >&2; r=1; }
  systemctl stop "$SSH_SOCKET" >/dev/null 2>&1
  systemctl stop "$SSH_SERVICE" >/dev/null 2>&1
  if systemctl is-active --quiet "$SSH_SERVICE" || systemctl is-active --quiet "$SSH_SOCKET"; then
    echo "ssh-login: SSH is still running" >&2
    r=1
  fi
  return "$r"
}

# --- the parts of "reset", in the order they run. Each says in one line
# what it did, or on standard error what failed, and returns 0 done, 1 failed.
# Every path is a fixed one under LINK705_ROOT, or a name found in one of the
# named directories; nothing is followed through a symbolic link.
shadow_file="$LINK705_ROOT/etc/shadow"
skel="$LINK705_ROOT/etc/skel"
sudoers_dir="$LINK705_ROOT/etc/sudoers.d"
sudoers_record="$etc/sudoers-shipped"
ssh_dir="$LINK705_ROOT/etc/ssh"

# said <message>: one line on standard error. Returns 1, so that a part
# that ends with it fails.
said() { echo "ssh-login: $1" >&2; return 1; }

# gone <path>: 0 when nothing is there, not even a link.
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }

# remove_entry <path>: the path removed, a directory with all in it, a
# symbolic link as a link (rm never follows one, and is never given a path
# that ends in /), not crossing into another file system. Nothing there is
# no failure. What is left is said.
remove_entry() {
  local p=${1:?}
  gone "$p" && return 0
  rm -rf --one-file-system -- "${p:?}" 2>/dev/null
  gone "$p" || said "could not remove $p"
}

# reset_processes: every process running as the login ended (pkill -KILL
# -u: a root process started from its session, such as a sudo, is not one).
# pkill finding none (exit 1) is not a failure. A process still there after
# five seconds is said; the home is emptied all the same (and left empty).
reset_processes() {
  local waited=0 rc
  while :; do
    pkill -KILL -u "$uid" >/dev/null 2>&1
    pgrep -u "$uid" >/dev/null 2>&1; rc=$?
    case "$rc" in
      1) echo "ssh-login: no process of $user runs"; return 0 ;;
      0) ;;
      *) said "could not tell whether a process of $user still runs; its home is emptied all the same"; return 1 ;;
    esac
    [ "$waited" -lt 5 ] || { said "a process of $user still runs after it was killed; its home is emptied all the same"; return 1; }
    sleep 1
    waited=$((waited + 1))
  done
}

# reset_password: the login's field in shadow exactly !, checked afterwards.
reset_password() {
  local line field
  usermod -p '!' "$user" >/dev/null 2>&1 || { said "the password of $user could not be removed"; return 1; }
  line=$(getent shadow "$user") || { said "the password entry of $user could not be read afterwards"; return 1; }
  case "$line" in "$user":*) ;; *) said "the password entry of $user could not be read afterwards"; return 1 ;; esac
  field=${line#*:}; field=${field%%:*}
  [ "$field" = '!' ] || { said "the password of $user was not removed"; return 1; }
  echo "ssh-login: $user has no password, as the image ships it"
}

# reset_shadow_copy: /etc/shadow-, when it is a plain file, overwritten in
# place and then written in place as a copy of /etc/shadow, so that it keeps
# its inode, owner and mode and no longer holds the old hash.
reset_shadow_copy() {
  local b="$shadow_file-" r=0
  if [ -L "$b" ] || { [ -e "$b" ] && [ ! -f "$b" ]; }; then
    said "$b is a symbolic link or not a plain file; it was left as it is"; return 1
  fi
  [ -e "$b" ] || return 0
  if [ -L "$shadow_file" ] || [ ! -f "$shadow_file" ]; then
    said "$shadow_file is a symbolic link or not a plain file; $b was left as it is"; return 1
  fi
  wipe_file "$b" || { said "$b could not be overwritten"; r=1; }
  if cat -- "$shadow_file" > "$b" 2>/dev/null && sync && cmp -s -- "$shadow_file" "$b"; then
    [ "$r" -ne 0 ] || echo "ssh-login: $b is overwritten and a copy of $shadow_file"
  else
    said "$b could not be made a copy of $shadow_file"; r=1
  fi
  return "$r"
}

# owner_uid <path>: the number of the path's owner (GNU stat, or BSD stat on
# a Mac).
owner_uid() { stat -c '%u' -- "$1" 2>/dev/null || stat -f '%u' -- "$1"; }

# reset_home: the login's home emptied and made the skeleton. Its path comes
# from getent passwd and must be /home/<one name>; the home must be a
# directory, not a symbolic link (nor /home one), and owned by the login.
# Otherwise nothing in it is removed. When the login's processes could not
# all be ended (procs_ended is not yes), the home is emptied and left empty.
procs_ended=no
reset_home() {
  local line home name gid h p r=0 rest
  line=$(getent passwd "$user") || { said "the home of $user could not be read; nothing was removed"; return 1; }
  IFS=: read -r _ _ _ gid _ home rest <<< "$line"
  case "$gid" in ''|*[!0-9]*) said "the group of $user could not be read; nothing in its home was removed"; return 1 ;; esac
  name=''
  case "$home" in /home/*) name=${home#/home/} ;; esac
  case "$name" in ''|.|..|*/*)
    said "the home of $user ($home) is not a directory directly under /home; nothing in it was removed"; return 1 ;;
  esac
  h="$LINK705_ROOT/home/$name"
  if [ -L "$LINK705_ROOT/home" ] || [ -L "$h" ]; then
    said "the home of $user ($home) is a symbolic link; nothing in it was removed"; return 1
  fi
  [ -d "$h" ] || { said "the home of $user ($home) is not a directory; nothing was removed"; return 1; }
  [ "$(owner_uid "$h")" = "$uid" ] || { said "the home of $user ($home) is not owned by $user; nothing in it was removed"; return 1; }
  # find: no link is followed (-P, its default), and -xdev keeps it out of
  # anything mounted inside the home (rm --one-file-system would still empty
  # an entry that is itself a mount point). -delete removes depth first.
  find "${h:?}" -xdev -mindepth 1 -delete 2>/dev/null
  # Anything left (immutable, held, another file system): nothing is copied
  # in and nothing given to the login, for a copy writes through a link that
  # is left and a chown goes on into what is mounted there.
  for p in "$h"/* "$h"/.[!.]* "$h"/..?*; do
    gone "$p" || { said "the home of $user could not be emptied; nothing was copied into it"; return 1; }
  done
  if [ -L "$skel" ] || [ ! -d "$skel" ]; then
    said "/etc/skel is missing, a symbolic link or not a directory; the home of $user was left empty"; return 1
  fi
  # A process of the login that could not be ended could put a link in the
  # home between the check below and the copy: then nothing is copied in and
  # nothing given to the login.
  if [ "$procs_ended" != yes ]; then
    said "a process of $user may still run, so nothing was copied into the home of $user; it was left empty"; return 1
  fi
  # The skeleton's entries one by one, never skel/. itself: cp -p of a
  # directory onto the home would give the home the skeleton's mode. Each
  # destination is checked to be free first, so none is written through, and
  # cp -n (GNU cp then opens a free destination exclusively, and leaves one
  # that is taken alone) keeps a link put there after the check from being
  # written through.
  for p in "$skel"/* "$skel"/.[!.]* "$skel"/..?*; do
    gone "$p" && continue
    gone "$h/${p##*/}" || { said "$h/${p##*/} is there already; it was not written"; r=1; continue; }
    cp -R -P -p -n -- "$p" "$h/${p##*/}" 2>/dev/null || { said "${p##*/} of /etc/skel could not be copied into the home of $user"; r=1; }
  done
  # The entries given to the login; the home itself keeps its owner and
  # mode. On the home's own file system only (-xdev), no link followed
  # (find -P, chown -h).
  find "${h:?}" -xdev -mindepth 1 -exec chown -h "$uid:$gid" {} + 2>/dev/null ||
    { said "the files of the home of $user could not be given to $user"; r=1; }
  [ "$r" -ne 0 ] || echo "ssh-login: the home of $user is as the image ships it (/etc/skel)"
  return "$r"
}

# reset_root: root's SSH keys and shell history removed (root may log in with
# a key by sshd's default).
reset_root() {
  local d="$LINK705_ROOT/root" r=0
  [ ! -L "$d" ] || { said "$d is a symbolic link; nothing in it was removed"; return 1; }
  [ -d "$d" ] || return 0
  remove_entry "$d/.ssh" || r=1
  remove_entry "$d/.bash_history" || r=1
  [ "$r" -ne 0 ] || echo "ssh-login: root's .ssh and shell history removed"
  return "$r"
}

# shipped <name>: 0 when the name is a whole line of the image's record
# (in $shipped_names).
shipped() {
  local line
  while IFS= read -r line; do [ "$line" = "$1" ] && return 0; done <<< "$shipped_names"
  return 1
}

# reset_sudoers: the sudo rules added by hand removed. Only with the image's
# record, a plain file; without it nothing is removed (said, no failure).
# Only their number is said, never a file's content.
reset_sudoers() {
  local p name n=0 r=0
  if gone "$sudoers_record"; then
    echo "ssh-login: this card's image kept no record of its sudo rules: /etc/sudoers.d was left as it is" >&2
    return 0
  fi
  if [ -L "$sudoers_record" ] || [ ! -f "$sudoers_record" ]; then
    said "$sudoers_record is a symbolic link or not a plain file: /etc/sudoers.d was left as it is"; return 1
  fi
  if [ -L "$sudoers_dir" ] || { [ -e "$sudoers_dir" ] && [ ! -d "$sudoers_dir" ]; }; then
    said "$sudoers_dir is a symbolic link or not a directory; nothing in it was removed"; return 1
  fi
  shipped_names=$(head -c 65536 -- "$sudoers_record" 2>/dev/null) || { said "$sudoers_record could not be read: /etc/sudoers.d was left as it is"; return 1; }
  for p in "$sudoers_dir"/* "$sudoers_dir"/.[!.]* "$sudoers_dir"/..?*; do
    gone "$p" && continue
    name=${p##*/}
    case "$name" in link705-*) continue ;; esac
    shipped "$name" && continue
    if [ -L "$p" ] || [ ! -f "$p" ]; then
      said "$p is a symbolic link or not a plain file; it was left as it is"; r=1; continue
    fi
    rm -f -- "${p:?}" 2>/dev/null
    if gone "$p"; then n=$((n + 1)); else said "could not remove $p"; r=1; fi
  done
  echo "ssh-login: $n sudo rule file$([ "$n" -eq 1 ] || echo s) added by hand removed"
  return "$r"
}

# reset_host_keys: every private host key overwritten in place and removed
# with its .pub, then new ones (ssh-keygen -A makes every kind that is
# missing); at least one must be there afterwards.
reset_host_keys() {
  local k n=0 r=0
  if [ -L "$ssh_dir" ] || [ ! -d "$ssh_dir" ]; then
    said "$ssh_dir is a symbolic link or not a directory; the host keys were left as they are"; return 1
  fi
  for k in "$ssh_dir"/ssh_host_*_key; do
    gone "$k" && continue
    if [ -L "$k" ] || [ ! -f "$k" ]; then
      said "$k is a symbolic link or not a plain file; it was left as it is"; r=1; continue
    fi
    wipe_file "$k" || { said "$k could not be overwritten before it was removed: its bytes may still be on the card"; r=1; }
    rm -f -- "${k:?}" "${k:?}.pub" 2>/dev/null
    gone "$k" && gone "$k.pub" || { said "could not remove $k or its .pub"; r=1; }
  done
  if [ -n "$LINK705_ROOT" ]; then
    ssh-keygen -A -f "$LINK705_ROOT" >/dev/null 2>&1
  else
    ssh-keygen -A >/dev/null 2>&1
  fi || { said "ssh-keygen could not make new SSH host keys"; r=1; }
  for k in "$ssh_dir"/ssh_host_*_key; do
    [ -f "$k" ] && [ ! -L "$k" ] && n=$((n + 1))
  done
  [ "$n" -gt 0 ] || { said "the card has no SSH host key: SSH cannot start until one is made (ssh-keygen -A)"; return 1; }
  [ "$r" -ne 0 ] || echo "ssh-login: the card has new SSH host keys"
  return "$r"
}

# The traps come first: a signal during the open must still end in card_close.
# A card that cannot be put back is a failure, whatever came before.
cleanup() { trap '' INT TERM HUP; card_close || exit 1; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
card_open || exit 1

case "$action" in
  generate)
    printf '%s:%s\n' "$user" "$pass" | chpasswd || {
      echo "ssh-login: could not set the password of $user; nothing was changed" >&2
      exit 1
    }
    if ! ssh_on; then
      # Taken back: a password nobody was shown must not stand, or every
      # later "generate" would be refused.
      if passwd -l "$user" >/dev/null 2>&1; then
        echo "ssh-login: no password was generated: press Generate again" >&2
      else
        echo "ssh-login: a password nobody was shown is set for $user and could not be taken back: do a factory reset" >&2
      fi
      exit 1
    fi
    # Only now, and only here: the one time the password is shown.
    printf '%s\n' "$pass" ;;
  on)
    ssh_on || exit 1 ;;
  off)
    ssh_off || exit 1 ;;
  reset)
    r=0
    # Off first, so that a part that fails still leaves nothing listening.
    if ssh_off; then echo "ssh-login: SSH is off, now and at every boot"; else r=1; fi
    if reset_processes; then procs_ended=yes; else procs_ended=no; r=1; fi
    reset_password || r=1
    reset_shadow_copy || r=1
    reset_home || r=1
    reset_root || r=1
    reset_sudoers || r=1
    reset_host_keys || r=1
    exit "$r" ;;
esac
