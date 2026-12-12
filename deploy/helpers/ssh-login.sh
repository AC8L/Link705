#!/usr/bin/env bash
# ssh-login generate | on | off | reset: the SSH login of a card made from the
# image. Run through sudo by the Main page (generate, on, off) and by the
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
#   reset     the card as the image ships it: SSH off and the login's
#             password locked, so that "generate" can be run once more. For
#             the factory reset; no page asks for it.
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
    # Off first, so that a failed lock still leaves nothing listening.
    ssh_off || r=1
    passwd -l "$user" >/dev/null 2>&1 || {
      echo "ssh-login: the password of $user could not be locked" >&2; r=1; }
    exit "$r" ;;
esac
