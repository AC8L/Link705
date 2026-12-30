#!/usr/bin/env bash
# Tests for the package's maintainer scripts. Nothing of the system is touched:
# DPKG_ROOT is a folder of this test, and PATH has nothing but the pretend
# programs made here and cut, find and rm. Each script is run with sh, and with
# dash where it is there.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL${shell:+ ($shell)}: $1" >&2; exit 1; }
ok() { echo "ok - $1${shell:+ ($shell)}"; }
shell=
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'rm -rf "${tmp:?}"' EXIT

scripts='preinst postinst prerm postrm'
for s in $scripts; do
  [ -f "$here/$s" ] || fail "packaging/deb/$s is missing"
  [ "$(head -n 1 "$here/$s")" = '#!/bin/sh' ] || fail "$s does not start with #!/bin/sh"
  grep -qx 'set -e' "$here/$s" || fail "$s has no set -e"
done

# The pretend programs log their arguments in one file. Each fails when there is
# a file $state/fails-<name>, or $state/fails-<name>-<verb>. The users and groups
# are the files passwd and group in $state.
fakes="$tmp/fakes" state="$tmp/state" root="$tmp/root" log="$tmp/log"
export state log
mkdir "$fakes"
for p in cut find rm; do
  at=$(command -v "$p") && ln -s "$at" "$fakes/$p" || fail "there is no $p"
done
# fake NAME VERB: what NAME does comes on standard input; VERB says which
# word or words of its command line are its verb.
fake() {
  {
    echo '#!/bin/sh'
    echo 'all="$*"'
    echo "echo \"$1 \$*\" >> \"\$log\""
    cat
    echo "[ ! -e \"\$state/fails-$1\" ] && [ ! -e \"\$state/fails-$1-$2\" ]"
  } > "$fakes/$1"
  chmod 755 "$fakes/$1"
}
fake adduser '' <<'EOT'
case "$*" in *--system*)
  echo 'link705:x:990:990::/var/lib/link705-station:/usr/sbin/nologin' > "$state/passwd"
  echo 'link705:x:990:' > "$state/group" ;;
esac
EOT
fake userdel '' <<'EOT'
[ -e "$state/fails-userdel" ] || rm "$state/passwd"
[ ! -e "$state/userdel-takes-group" ] || rm "$state/group"
EOT
fake groupdel '' <<'EOT'
[ -e "$state/fails-groupdel" ] || rm "$state/group"
EOT
fake getent '' <<'EOT'
[ -e "$state/$1" ] && [ "$2" = link705 ] || exit 2
while IFS= read -r line; do echo "$line"; done < "$state/$1"
EOT
fake deb-systemd-helper '${all% link705.service}' < /dev/null
fake deb-systemd-invoke '$1' < /dev/null
# At a stop it is noted whether the caches are still there. A property of the
# unit is the file of its name in $state; with $state/fails-show-<name> it is
# printed and the question fails.
fake systemctl '$1' <<'EOT'
if [ "$1" = show ]; then
  while IFS= read -r line; do echo "$line"; done < "$state/$3"
  [ ! -e "$state/fails-show-$3" ] || exit 1
fi
[ "$1" != stop ] || [ ! -d "$DPKG_ROOT/usr/lib/link705/lib/__pycache__" ] || echo '(caches there)' >> "$log"
EOT

marker=usr/local/share/link705/version
ours='link705:x:990:990::/var/lib/link705-station:/usr/sbin/nologin'
person='link705:x:1000:1000:Someone,,,:/home/link705:/bin/bash'
stop_line='link705: the service could not be stopped; the radio may not be in receive: check it. See: journalctl -u link705'
failed_line='link705: the service did not stop cleanly; the radio may not be in receive: check it. See: journalctl -u link705'

# unit STATE RESULT STATUS: the service's ActiveState before the stop, and its
# Result and ExecMainStatus after it.
unit() { echo "$1" > "$state/ActiveState"; echo "$2" > "$state/Result"; echo "$3" > "$state/ExecMainStatus"; }
# fresh: a system with systemd running, where the service runs and stops well,
# and without user, settings or marker.
fresh() {
  rm -rf "${root:?}" "${state:?}"
  mkdir -p "$state" "$root/run/systemd/system" "$root/usr/lib/link705/lib"
  touch "$state/fails-systemctl-is-failed"
  unit active success 0
}
installed() { fresh; echo "$ours" > "$state/passwd"; echo 'link705:x:990:' > "$state/group"; }
settings() { mkdir -p "$root/var/lib/link705-station" "$root/run/link705-station"; echo x > "$root/var/lib/link705-station/radio.json"; }
card() { mkdir -p "$root/${marker%/*}"; echo 1.4 > "$root/$marker"; }
# run SCRIPT ARG...: rc, $tmp/out, $tmp/err, and the log of this run alone.
run() {
  local s=$1; shift
  : > "$log"
  PATH="$fakes" DPKG_ROOT="$root" "$shell_path" "$here/$s" "$@" > "$tmp/out" 2> "$tmp/err"; rc=$?
  [ ! -s "$tmp/out" ] || fail "$s $*: on standard output: $(cat "$tmp/out")"
}
# good SCRIPT ARG...: exit 0 and nothing said.
good() { run "$@"; [ "$rc" -eq 0 ] && [ ! -s "$tmp/err" ] || fail "$*: exit $rc: $(cat "$tmp/err")"; }
# says CODE LINE SCRIPT ARG...: this exit code, and this one line on standard error.
says() {
  local code=$1 line=$2; shift 2
  run "$@"
  [ "$rc" -eq "$code" ] && [ "$(cat "$tmp/err")" = "$line" ] || fail "$*: exit $rc, not $code: $(cat "$tmp/err")"
}
# called WHY: the log without the questions to getent is standard input.
called() {
  cat > "$tmp/wanted"
  grep -v '^getent ' "$log" > "$tmp/is"
  diff "$tmp/wanted" "$tmp/is" >&2 || fail "$1: other calls (< wanted, > is)"
}
# files: everything in the root and the state, with the files' contents.
files() { (cd "$tmp" && find root state | LC_ALL=C sort && find root state -type f -exec cksum {} + | LC_ALL=C sort); }

enable='deb-systemd-helper --quiet was-enabled link705.service
deb-systemd-helper enable link705.service
systemctl --system daemon-reload
deb-systemd-invoke start link705.service'
ask_state='systemctl show -p ActiveState --value link705.service'
make_user='adduser --quiet --system --group --no-create-home --home /var/lib/link705-station --shell /usr/sbin/nologin link705'
groups='adduser --quiet link705 dialout
adduser --quiet link705 audio'

all() {
  local args w s a_line b_line
  a_line='link705: this computer is a Link705 card or was set up by install.sh, and has all of this already. Nothing was installed.'
  b_line="link705: this computer already has a user named link705 that is not this package's. Nothing was installed."

  for args in install 'install 1.4' 'upgrade 1.4'; do
    fresh; card; echo "$person" > "$state/passwd"
    # shellcheck disable=SC2086
    says 1 "$a_line" preinst $args
    called "preinst $args on a card" < /dev/null
  done
  ok "preinst refuses a card's marker, at install and at upgrade: one sentence, exit 1, nothing run"

  for args in install 'install 1.4' 'upgrade 1.4'; do
    # The second has no home at all.
    for w in "$person" 'link705:x:1000:1000:::/bin/bash' 'link705:x:990:990::/var/lib/link705-station/x:/bin/sh'; do
      fresh; echo "$w" > "$state/passwd"
      # shellcheck disable=SC2086
      says 1 "$b_line" preinst $args
      called "preinst $args with another user" < /dev/null
    done
    # shellcheck disable=SC2086
    { fresh; good preinst $args; installed; good preinst $args; }
    called "preinst $args" < /dev/null
  done
  ok "preinst refuses another user link705, and takes its own from before"

  fresh; good postinst configure ''
  called "configure" <<< "$make_user
$groups
$enable"
  ok "postinst configure: user, groups, enable, daemon-reload, start, in this order"

  installed; good postinst configure 1.4
  called "configure with the user" <<< "$groups
$enable"
  ok "postinst configure with the user there: not made again, still put in both groups"

  installed; touch "$state/fails-deb-systemd-helper---quiet was-enabled"
  for w in 'configure 1.4' 'abort-upgrade 1.5' abort-remove; do
    # shellcheck disable=SC2086
    good postinst $w
    grep -q '^deb-systemd-helper enable' "$log" && fail "postinst $w enables a service that was disabled"
    grep -v '^adduser' "$log" > "$tmp/kept"; cp "$tmp/kept" "$log"
    called "postinst $w of a disabled service" <<< "${enable/helper enable/helper update-state}"
  done
  ok "a service the owner disabled: update-state, never enable"

  for w in 'abort-upgrade 1.5' 'abort-remove in-favour x 1' 'abort-deconfigure in-favour x 1'; do
    installed
    # shellcheck disable=SC2086
    good postinst $w
    called "postinst $w" <<< "$enable"
  done
  ok "abort-upgrade, abort-remove and abort-deconfigure start the service again and touch no user"

  for w in deb-systemd-helper 'deb-systemd-helper-enable' systemctl deb-systemd-invoke; do
    installed; touch "$state/fails-$w"
    good postinst abort-upgrade 1.5
    grep -q '^deb-systemd-invoke start' "$log" || fail "$w failed, and the start was not tried"
  done
  installed; touch "$state/fails-adduser"
  run postinst configure ''
  [ "$rc" -ne 0 ] || fail "the user could not be put in a group, and configure went on"
  ok "postinst: a failure to enable or start does not fail it, one of the user does"

  for w in remove 'remove in-favour x 1' 'upgrade 1.5' 'deconfigure in-favour x 1' 'failed-upgrade 1.4'; do
    installed; mkdir "$root/usr/lib/link705/lib/__pycache__"
    # shellcheck disable=SC2086
    good prerm $w
    called "prerm $w" <<'EOT'
systemctl show -p ActiveState --value link705.service
systemctl stop link705.service
(caches there)
systemctl is-failed --quiet link705.service
systemctl show -p Result --value link705.service
systemctl show -p ExecMainStatus --value link705.service
EOT
  done
  ok "prerm stops the service for remove, upgrade, deconfigure and failed-upgrade, before anything else"

  # One line, whether the service then counts as failed or not.
  installed; touch "$state/fails-systemctl-stop"; mkdir "$root/usr/lib/link705/lib/__pycache__"
  says 0 "$stop_line" prerm remove
  [ ! -e "$root/usr/lib/link705/lib/__pycache__" ] || fail "after a stop that failed the caches stay"
  rm "$state/fails-systemctl-is-failed"
  says 0 "$stop_line" prerm upgrade 1.5
  ok "prerm: a stop that fails is said, exit 0"

  installed; good prerm remove
  rm "$state/fails-systemctl-is-failed"
  for w in remove 'upgrade 1.5'; do
    # shellcheck disable=SC2086
    says 0 "$failed_line" prerm $w
  done
  rm -r "$root/run/systemd"
  good prerm remove
  called "prerm without systemd" < /dev/null
  ok "prerm: a service that failed when it stopped is said, exit 0; not when it stopped well or systemd does not run"

  # None of these counts as failed for systemd: killed, and stopped before the
  # automatic restart; the same with reset-failed since; ended by HUP; stopped
  # while the restart returns the radio to receive.
  installed
  while read -r w args; do
    # shellcheck disable=SC2086
    unit $args
    says 0 "$failed_line" prerm remove
    says 0 "$failed_line" prerm upgrade 1.5
  done <<'EOT'
killed activating signal 9
killed active signal 9
killed active signal 0
timeout active timeout 0
reset inactive success 9
hup inactive success 1
restarting activating success 0
stopping deactivating success 0
failed failed success 0
reloading reloading success 0
EOT
  ok "prerm: a service that was not running well before the stop, or ended with a signal or an error, is said too, exit 0"

  for w in active inactive; do
    unit "$w" success 0
    good prerm remove
    good prerm upgrade 1.5
  done
  ok "prerm: one that ran, never ran or was stopped before, and ended well: nothing is said"

  for w in ActiveState Result ExecMainStatus; do
    installed; : > "$state/$w"
    says 0 "$failed_line" prerm remove
    installed; touch "$state/fails-show-$w"
    says 0 "$failed_line" prerm upgrade 1.5
  done
  installed; touch "$state/fails-systemctl-show"
  says 0 "$failed_line" prerm remove
  ok "prerm: no answer of systemctl counts as not stopped well"

  installed
  mkdir -p "$root/usr/lib/link705/lib/tci/__pycache__" "$root/usr/lib/link705/lib/web/a b/__pycache__" \
    "$root/usr/lib/other/__pycache__" "$root/usr/lib/link705/lib/__pycache__x"
  for w in lib/tci lib/tci/__pycache__ 'lib/web/a b/__pycache__' lib/__pycache__x ../other/__pycache__; do
    echo x > "$root/usr/lib/link705/$w/x.pyc"
  done
  ln -s ../other "$root/usr/lib/link705/link"
  good prerm upgrade 1.5
  (cd "$root/usr/lib" && find . -name '*.pyc' -o -name __pycache__ -o -name link) | LC_ALL=C sort > "$tmp/is"
  printf '%s\n' ./link705/lib/__pycache__x/x.pyc ./link705/lib/tci/x.pyc ./link705/link ./other/__pycache__ ./other/__pycache__/x.pyc > "$tmp/wanted"
  diff "$tmp/wanted" "$tmp/is" >&2 || fail "prerm removed other things (< wanted, > is)"
  rm -r "$root/usr/lib/link705"; good prerm remove
  ok "prerm removes __pycache__ under /usr/lib/link705 and nothing else"

  for w in inactive failed; do
    installed; settings; unit "$w" success 0
    files | grep -v 'root/run/link705-station$' > "$tmp/before"
    good postrm remove
    files | diff "$tmp/before" - >&2 || fail "postrm remove changed something else than the running files"
    called "postrm remove" <<EOT
$ask_state
systemctl --system daemon-reload
EOT
  done
  ok "postrm remove removes the running files, and keeps the settings and the user"

  # The record of the radio in them is what a station that still runs returns it by.
  for w in active activating deactivating reloading ''; do
    for s in remove purge; do
      installed; settings; unit "$w" success 0
      good postrm "$s"
      [ -d "$root/run/link705-station" ] || fail "postrm $s of a service that is '$w' removed its running files"
    done
  done
  installed; settings; unit inactive success 0; touch "$state/fails-systemctl-show"
  good postrm remove
  [ -d "$root/run/link705-station" ] || fail "postrm remove without an answer of systemctl removed the running files"
  ok "postrm leaves the running files of a service that runs, or that nothing is known of"

  installed; settings; rm -r "$root/run/systemd"
  good postrm remove
  [ ! -e "$root/run/link705-station" ] || fail "postrm remove without systemd left the running files"
  installed; settings; unit inactive success 0
  real_rm=$(command -v rm)
  rm "$fakes/rm"; printf '#!/bin/sh\nexit 1\n' > "$fakes/rm"; chmod 755 "$fakes/rm"
  run postrm remove
  ln -sf "$real_rm" "$fakes/rm"
  [ "$rc" -eq 0 ] && grep -qx 'systemctl --system daemon-reload' "$log" || fail "postrm remove with an rm that fails: exit $rc: $(cat "$log")"
  ok "postrm remove: the running files go also without systemd, and one that cannot be deleted does not stop it"

  for w in '' userdel-takes-group; do
    installed; settings; unit inactive success 0; mkdir -p "$root/var/lib/other"; [ -z "$w" ] || touch "$state/$w"
    good postrm purge
    { echo "$ask_state"; echo 'deb-systemd-helper purge link705.service'; echo 'userdel link705'
      [ -n "$w" ] || echo 'groupdel link705'
      echo 'systemctl --system daemon-reload'; } > "$tmp/calls"
    called "postrm purge $w" < "$tmp/calls"
    [ ! -e "$state/passwd" ] && [ ! -e "$state/group" ] || fail "purge $w left the user or the group"
    [ "$(cd "$root" && find var run | LC_ALL=C sort | tr '\n' ' ')" = 'run run/systemd run/systemd/system var var/lib var/lib/other ' ] ||
      fail "purge left something, or removed too much"
  done
  ok "postrm purge removes settings, running files, the helper's record and the user"

  for w in card "$person"; do
    installed; settings
    [ "$w" != card ] || card
    [ "$w" = card ] || echo "$w" > "$state/passwd"
    good postrm purge
    called "postrm purge that keeps the user" <<EOT
$ask_state
deb-systemd-helper purge link705.service
systemctl --system daemon-reload
EOT
    [ -e "$state/passwd" ] && [ -e "$state/group" ] || fail "the user is gone"
    [ ! -e "$root/var/lib/link705-station" ] || fail "the settings stay"
  done
  ok "postrm purge beside a card's marker keeps the user; so does another home"

  installed; unit inactive success 0; mkdir -p "$root/var/lib" "$root/home/mine"; echo mine > "$root/home/mine/file"
  ln -s ../../home/mine "$root/var/lib/link705-station"
  ln -s ../home/mine "$root/run/link705-station"
  good postrm purge
  [ ! -L "$root/var/lib/link705-station" ] && [ ! -L "$root/run/link705-station" ] || fail "purge left a link"
  [ "$(cat "$root/home/mine/file")" = mine ] || fail "purge removed what a link points to"
  ok "postrm purge where the settings folder is a link removes the link and not what it points to"

  for w in user group; do
    installed; settings; touch "$state/fails-${w}del"
    says 0 "link705: the $w link705 could not be deleted." postrm purge
    grep -qx 'systemctl --system daemon-reload' "$log" || fail "purge did not go on"
    [ "$w" = group ] || ! grep -q '^groupdel' "$log" || fail "the group of a user that is still there is deleted"
  done
  installed; touch "$state/fails-deb-systemd-helper" "$state/fails-systemctl"
  good postrm purge
  [ ! -e "$state/passwd" ] || fail "a failed helper kept the user"
  ok "postrm purge with userdel failing goes on, exit 0, and says so"

  for w in 'preinst install' 'preinst upgrade 1.4' 'postinst configure' 'postinst abort-upgrade 1.5' 'prerm remove' \
    'prerm upgrade 1.5' 'postrm remove' 'postrm purge'; do
    installed; rm -r "$root/run/systemd"
    # shellcheck disable=SC2086
    good $w
    ! grep -qE '^(systemctl|deb-systemd-invoke) ' "$log" || fail "$w without systemd: $(cat "$log")"
  done
  ok "without systemd running no systemctl and no deb-systemd-invoke, all four exit 0"

  for w in 'preinst install' 'postinst configure' 'prerm remove' 'postrm remove' 'postrm purge'; do
    fresh; [ "$w" = 'postinst configure' ] || installed
    settings; mkdir "$root/usr/lib/link705/lib/__pycache__"
    # shellcheck disable=SC2086
    good $w
    files > "$tmp/before"
    # shellcheck disable=SC2086
    good $w
    files | diff "$tmp/before" - >&2 || fail "$w: a second run changed something (< first, > second)"
    ! grep -qE '^adduser .*--system|^userdel|^groupdel' "$log" || fail "$w: a second run: $(cat "$log")"
  done
  ok "a second run of each script changes nothing and exits 0"

  while read -r s args; do
    installed; settings
    # shellcheck disable=SC2086
    good "$s" $args
  done <<'EOT'
preinst install
preinst install 1.4 1.5
preinst upgrade 1.4 1.5
preinst abort-upgrade 1.5
postinst configure
postinst configure 1.4
postinst abort-upgrade 1.5
postinst abort-remove
postinst abort-remove in-favour x 1
postinst abort-deconfigure in-favour x 1 removing y 1
prerm remove
prerm remove in-favour x 1
prerm upgrade 1.5
prerm deconfigure in-favour x 1 removing y 1
prerm failed-upgrade 1.4 1.5
postrm remove
postrm purge
postrm upgrade 1.5
postrm failed-upgrade 1.4 1.5
postrm abort-install
postrm abort-install 1.4 1.5
postrm abort-upgrade 1.4 1.5
postrm disappear x 1
EOT
  for w in 'preinst abort-upgrade 1.5' 'postrm upgrade 1.5' 'postrm failed-upgrade 1.4' 'postrm abort-install' \
    'postrm abort-upgrade 1.4' 'postrm disappear x 1'; do
    installed; settings; card; files > "$tmp/before"
    # shellcheck disable=SC2086
    good $w
    [ ! -s "$log" ] || fail "$w ran $(cat "$log")"
    files | diff "$tmp/before" - >&2 || fail "$w changed something"
  done
  for s in $scripts; do
    for w in '' configured 'purge '; do
      installed; settings; files > "$tmp/before"
      says 1 "link705: $s does not know '$w'." "$s" "$w"
      [ ! -s "$log" ] || fail "$s '$w' ran $(cat "$log")"
      files | diff "$tmp/before" - >&2 || fail "$s '$w' changed something"
    done
    says 1 "link705: $s does not know ''." "$s"
  done
  ok "every case that dpkg knows is exit 0, an unknown word exit 1"
}

for shell in sh dash; do
  shell_path=$(command -v "$shell") || { echo "skipped: there is no $shell here"; continue; }
  for s in $scripts; do "$shell_path" -n "$here/$s" || fail "$s cannot be read"; done
  all
done
shell=

for s in $scripts; do
  # The marker's path alone may name that folder.
  sed "s|/$marker||g" "$here/$s" > "$tmp/words"
  bad=$(grep -nE 'mask|fstab|mount|sudo|amixer|alsactl|nmcli|ssh|rfkill|chmod|/etc|/usr/local' "$tmp/words") && fail "$s has $bad"
done
[ -s "$tmp/words" ] || fail "the scripts could not be searched"
ok "no script has the words mask, fstab, mount, sudo, amixer, alsactl, nmcli, ssh, rfkill, chmod u+s, /etc or /usr/local, but for the marker's path"
echo "all maintainer script tests passed"
