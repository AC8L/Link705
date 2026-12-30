#!/usr/bin/env bash
# update check|start|run|resume|on|off|betas-on|betas-off: the card's own Link705 software,
# updated from the Link705 release page (github.com/AC8L/Link705). The pages
# run check, start, on, off, betas-on and betas-off through sudo with a fixed
# verb; run and resume are run by their units.
#
#   on     the switch on the Main page: /etc/link705/updates says "on" (644,
#          root), written with the card open. Exit 0, or 1 when it could not
#          be saved.
#   off    removes that file, with the card open. Refused (exit 2, nothing
#          changed) while an update is in progress: its unit active, its
#          marker on the card (an install cut short, finished at the next
#          boot) or update.lock held. Off is the card's state without the
#          file, as on a fresh card and after a factory reset.
#          While updates are off, check and start are refused (exit 2,
#          "updates are switched off"), and run refuses to begin a new
#          update; an update cut short (the marker) is still finished, by
#          resume and run, whatever the switch says.
#   betas-on, betas-off  the Update page's Betas switch:
#          /etc/link705/update-betas says "on" or "off" (644, root), written
#          with the card open. Without it (a fresh card, a factory reset) a
#          card on a beta follows betas and any other card does not. The
#          answer check saved is emptied, as it was for the other choice:
#          look the latest release up again. Refused (exit 2, nothing
#          changed) while an update is in progress (its unit, update.lock).
#
#   check  looks up the newest release this card follows and remembers the
#          answer in $LINK705_RUN/update-latest: three lines,
#          the version, the release's tag, and "file" or "nofile" (whether
#          the release's files include both link705-<version>-update.tar.gz
#          and SHA256SUMS; a 1.2-style release has neither). The file is
#          empty when there is no answer; its modification time is when.
#          $LINK705_RUN/update-notes holds the release's text, at most 8192
#          bytes, with every control character but newline and tab removed.
#          Prints the version. A release version is 1 to 4 groups of 1 to 4
#          digits joined by dots, with or without -beta<k> after them (k from
#          1 to 99, no leading zero, lower case): 1.3, 1.3.1, 1.3-beta2. The
#          tag is v<version>-build.<n>. A card whose Betas switch is on (see
#          betas-on) follows betas and releases; any other card releases
#          only. A card that follows releases only asks the GitHub API for
#          releases/latest (never a pre-release, however many betas came
#          after it); a card that follows betas asks for the list releases?per_page=20
#          (the answer at most 1 MiB either way). Drafts, tags that break the
#          rule and pre-releases whose version is not a beta (an rc, an alpha)
#          are passed over; a beta version is a beta whether or not it is
#          marked a pre-release. Of what is left, the newest (is_newer's
#          order, then the higher build number) is the answer; none left, or
#          an answer that is not JSON, is no answer. A single release, not a
#          list, is read as a list of one.
#   start  asks systemd to do "run" (link705-update.service), so that the
#          work outlives the page's request. It first makes the refusals,
#          with exit 2 and the reason, changing nothing: a card set up with
#          the one-line installer (it is updated with the installer); nothing
#          looked up; a release without the update file; a release that is
#          not newer than the card; another action in progress (this update,
#          the qFT8 install or removal, or anything that holds the radio lock,
#          such as a mode change). Then it sets the status to downloading and
#          starts the unit, and returns at once.
#   run    installs the release check looked up. Refused with less than 200 MB
#          free on the card. With the card open, it downloads SHA256SUMS and
#          the update file into the staging directory, checks the file's
#          SHA-256 against SHA256SUMS, unpacks it to staging-update/tree (no
#          member may lie outside it), and checks its MANIFEST: the version
#          looked up, newer than the card's, and the same Raspberry Pi OS as
#          the card's base-os, or, on a card without base-os, the same kernels
#          as in /lib/modules ("this release needs a fresh flash" if not). Up
#          to here nothing on the card has changed. Then it writes the marker,
#          puts the card in standby (set-mode, which returns the radio to
#          receive), takes the radio lock, runs the file's own
#          scripts/install-card.sh, writes base-os from the MANIFEST, switches
#          the mode of before on again (when set-mode refuses it, as with the
#          radio off, its unit is enabled so that it starts with the card),
#          removes the marker and the staging
#          directory, closes the card and restarts it (power reboot).
#          With a marker on the card (an update cut short, at boot) nothing is
#          downloaded or checked again: the staged file must still have the
#          marker's SHA-256, and the run goes on from the standby; the mode
#          switched on at the end is the marker's.
#          Any failure after the marker removes the marker and the staging
#          directory and switches the mode of before on again; the status says
#          what failed, and the card is not restarted, so that it can never
#          restart over and over. A failure of install-card.sh is said with
#          the last line it wrote to standard error. A signal (a stop, a
#          shutdown) ends the run with the card closed and the status failed;
#          after the marker, the marker and the staged file are kept, and the
#          next start of the card finishes the update. Only one run at a time
#          (update.lock): a second one does nothing.
#   resume at boot (link705-update-resume.service): with a marker, starts
#          link705-update.service; without one, does nothing.
#
# Files: $LINK705_RUN/update-latest and update-notes (check); update.status,
# one line: downloading | checking | installing | restarting | done |
# failed: <reason>; update.size, the update file's size in bytes while it
# downloads (from its release page, for the progress bar only); update.lock.
# On the card's disk: /var/lib/link705/staging-update/ (the update file,
# SHA256SUMS and tree/), the marker /var/lib/link705/update-pending (the lines
# version=, sha256=, mode= and tag=) and /usr/local/share/link705/base-os (the
# lines raspios= and kernels=). The mode is bridge, emulator, tci, varanny
# or hamlib when qft8-bridge, link705d, link705-tci, link705-varanny or
# link705-hamlib is enabled, else standby.
#
# Two functions are for the verbs that follow:
#   is_newer <release> <card>  0 when the release is newer than the card's
#          version: its numbers are greater, compared group by group as
#          numbers (1.10 is newer than 1.9); or they are equal and the release
#          is the release of the card's beta (1.3 after 1.3-beta2) or a later
#          beta (1.3-beta2 after 1.3-beta1); or the two are the same and the
#          card's version has a +label (a card built from a commit between
#          releases).
#   card_kind  prints "image" when the card was made from the image (its
#          image-info file is there), "installer" when it was set up with the
#          one-line installer.
#
# The whole program is the function main, called on the last line, and every
# verb ends with exit: run runs the installer, which replaces this file while
# it runs, and bash reads a script as it goes.
# LINK705_UPDATE_API and LINK705_UPDATE_DOWNLOADS are other addresses for the
# API's answer and for the release's files (<address>/<tag>/<file>), for tests
# and for a by-hand run on the bench (file:// and http:// are then allowed).
# The pages' sudo keeps them out of their runs, and the units never set them.
# UPDATE_FREE_MB, for the tests, is another free space to ask for than 200 MB.
# Exit 0 done, 1 failed, 2 refused input.
set -u
# Bytes, not letters of some locale, so the version check means what it says.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_RUN:=/run/link705}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
api=https://api.github.com/repos/AC8L/Link705/releases/latest
api_list='https://api.github.com/repos/AC8L/Link705/releases?per_page=20'
downloads=https://github.com/AC8L/Link705/releases/download
installer_cmd='curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash'
unit=link705-update.service
share="$LINK705_ROOT/usr/local/share/link705"
info="$share/image-info"
version_file="$share/version"
base_os="$share/base-os"
modules="$LINK705_ROOT/lib/modules"
staging="$LINK705_ROOT/var/lib/link705/staging-update"
tree="$staging/tree"
marker="$LINK705_ROOT/var/lib/link705/update-pending"
latest_file="$LINK705_RUN/update-latest"
notes_file="$LINK705_RUN/update-notes"
status_file="$LINK705_RUN/update.status"
size_file="$LINK705_RUN/update.size"
lock_file="$LINK705_RUN/update.lock"
err_file="$LINK705_RUN/update-install.err"
busy="another action is in progress; try again in a moment"
cut_short="the update was cut short and its copy is damaged; press Update again"
free_mb=${UPDATE_FREE_MB:-200}
case "$free_mb" in ''|*[!0-9]*) free_mb=200 ;; esac

usage() { echo "usage: update check|start|run|resume|on|off|betas-on|betas-off" >&2; exit 2; }
betas_file="$LINK705_ROOT/etc/link705/update-betas"
switch_file="$LINK705_ROOT/etc/link705/updates"
off_said="updates are switched off: switch them on on the Main page"
# switched_on: the switch file's first line is "on" (a plain file only).
switched_on() {
  local l=""
  [ -f "$switch_file" ] && [ ! -L "$switch_file" ] || return 1
  { IFS= read -r l < "$switch_file"; } 2>/dev/null
  [ "$l" = on ]
}

is_version() { [[ "$1" =~ ^[0-9]{1,4}(\.[0-9]{1,4}){0,3}(-beta[1-9][0-9]?)?$ ]]; }

# version_gt <a> <b>: 0 if release version a is newer than b: the numbers
# compared group by group as numbers (3.100 is newer than 3.39), then, with
# equal numbers, a release after its betas and a beta after a lower one. A
# release counts as beta 100, after every beta (99 at most).
version_gt() {
  local IFS=. a b i x y ab=100 bb=100
  case "$1" in *-beta*) ab=${1##*-beta} ;; esac
  case "$2" in *-beta*) bb=${2##*-beta} ;; esac
  read -r -a a <<< "${1%%-beta*}"; read -r -a b <<< "${2%%-beta*}"
  for ((i = 0; i < 4; i++)); do
    x=${a[i]:-0}; y=${b[i]:-0}
    ((10#$x > 10#$y)) && return 0
    ((10#$x < 10#$y)) && return 1
  done
  ((10#$ab > 10#$bb))
}

# is_newer <release> <card>: see the header. The card's numbers are what is
# before the +; a card version that is not numbers is not older than anything.
is_newer() {
  local rel=$1 card=${2%%+*}
  is_version "$rel" && is_version "$card" || return 1
  if version_gt "$rel" "$card"; then return 0; fi
  if version_gt "$card" "$rel"; then return 1; fi
  case "$2" in *+*) return 0 ;; esac
  return 1
}

card_kind() {
  if [ -e "$info" ]; then echo image; else echo installer; fi
}

# put_line <file> <text>: the file holds the text, with a newline after it
# (nothing at all for an empty text), replaced through a temporary file and a
# rename, because the web page reads it while this program runs. $LINK705_RUN
# is in memory, so the card need not be open.
put_line() {
  local t
  mkdir -p "$LINK705_RUN" 2>/dev/null && t=$(mktemp "$1.XXXXXX" 2>/dev/null) || return 1
  if { if [ -n "$2" ]; then printf '%s\n' "$2"; fi; } > "$t" && chmod 0644 "$t" && mv "$t" "$1"; then return 0; fi
  rm -f "$t"; return 1
}

# parse <json file> <notes file> <beta|release>: from the API's answer, the
# newest release the card follows (beta: betas too): prints its version, its
# tag and file or nofile on three lines, and writes its notes. Fails without
# an answer (nothing is printed then).
parse() {
  python3 -I -c '
import json, re, sys
RULE = r"v([0-9]{1,4}(?:\.[0-9]{1,4}){0,3}(?:-beta[1-9][0-9]?)?)-build\.([0-9]{1,6})"
def key(v, build):
    nums, _, beta = v.partition("-beta")
    n = [int(g) for g in nums.split(".")]
    return n + [0] * (4 - len(n)) + [int(beta) if beta else 100, int(build)]
try:
    with open(sys.argv[1], "rb") as f:
        found = json.loads(f.read().decode("utf-8"))
    betas = sys.argv[3] == "beta"
    best = None
    for d in found if isinstance(found, list) else [found]:
        if not isinstance(d, dict) or not isinstance(d.get("tag_name"), str):
            continue
        m = re.fullmatch(RULE, d["tag_name"])
        if not m or d.get("draft") is True:
            continue
        v = m.group(1)
        if "-beta" in v and not betas:
            continue
        if "-beta" not in v and d.get("prerelease") is True:
            continue
        if best is None or key(v, m.group(2)) > best[0]:
            best = (key(v, m.group(2)), v, d)
    if best is None:
        sys.exit(1)
    _, v, d = best
    tag = d["tag_name"]
    assets = d.get("assets")
    names = [a.get("name") for a in assets if isinstance(a, dict)] if isinstance(assets, list) else []
    body = d.get("body") or ""
    if not isinstance(body, str):
        body = ""
    body = "".join(c for c in body if c in "\n\t" or (ord(c) >= 32 and ord(c) != 127 and not 128 <= ord(c) < 160))
    body = body.encode("utf-8")[:8192].decode("utf-8", "ignore")
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        f.write(body)
except Exception:
    sys.exit(1)
have = "link705-%s-update.tar.gz" % v in names and "SHA256SUMS" in names
print(v); print(tag); print("file" if have else "nofile")
' "$1" "$2" "$3"
}

# follows_betas: the Betas switch: its file's first line "on" or "off" (a
# plain file only); without one, on for a card on a beta (its version before
# any +label has -beta) and off for any other.
follows_betas() {
  local l="" mine
  if [ -f "$betas_file" ] && [ ! -L "$betas_file" ]; then
    { IFS= read -r l < "$betas_file"; } 2>/dev/null
    case "$l" in on) return 0 ;; off) return 1 ;; esac
  fi
  mine=$(card_version) || return 1
  mine=${mine%%+*}
  is_version "$mine" && [[ "$mine" == *-beta* ]]
}

# lookup: asks the release page for its releases and keeps the newest the
# card follows (betas only on a card on a beta). Sets answer (the three
# lines) and leaves the notes in $notes_file; fails without an answer.
answer=""
lookup() {
  local j="" n="" url=$api channel=release
  local proto=(--proto =https --proto-redir =https)
  answer=""
  if follows_betas; then channel=beta; url=$api_list; fi
  if mkdir -p "$LINK705_RUN" 2>/dev/null; then
    j=$(mktemp "$LINK705_RUN/update-api.XXXXXX" 2>/dev/null) && n=$(mktemp "$LINK705_RUN/update-notes.XXXXXX" 2>/dev/null) \
      || { rm -f "$j" "$n"; return 1; }
  else
    return 1
  fi
  if [ -n "${LINK705_UPDATE_API:-}" ]; then url=$LINK705_UPDATE_API; proto=(); fi
  if curl -fsSL --max-filesize 1048576 --max-time 20 ${proto[@]+"${proto[@]}"} -o "$j" "$url" 2>/dev/null \
      && answer=$(parse "$j" "$n" "$channel") && [ -n "$answer" ] && chmod 0644 "$n" && mv "$n" "$notes_file"; then
    rm -f "$j"; return 0
  fi
  rm -f "$j" "$n"; answer=""; return 1
}

check() {
  switched_on || { echo "update: $off_said" >&2; return 2; }
  if lookup; then
    put_line "$latest_file" "$answer" || { echo "update: could not save the answer in $latest_file" >&2; return 1; }
    printf '%s\n' "${answer%%$'\n'*}"
    return 0
  fi
  put_line "$latest_file" ""
  rm -f "$notes_file"
  echo "update: the latest release could not be looked up: is there internet?" >&2
  return 1
}

# ---- what start and run share ----

set_status() { put_line "$status_file" "$1"; }

# one_line <text> [<length>]: the text without control characters and the
# spaces around it, at most <length> (200) characters: for the status line.
one_line() {
  local s
  s=$(printf '%s' "$1" | tr -d '\000-\037\177')
  s=${s#"${s%%[![:space:]]*}"}; s=${s%"${s##*[![:space:]]}"}
  printf '%s' "${s:0:${2:-200}}"
}

# valid_release <version> <tag>: the version and the tag follow the rules
# check follows, and the tag is that version's.
valid_release() {
  is_version "$1" && [[ "$2" =~ ^v([0-9]{1,4}(\.[0-9]{1,4}){0,3}(-beta[1-9][0-9]?)?)-build\.[0-9]{1,6}$ ]] &&
    [ "${BASH_REMATCH[1]}" = "$1" ]
}

valid_mode() { case "$1" in bridge|emulator|tci|varanny|hamlib|standby) return 0 ;; esac; return 1; }

# read_latest: the answer check saved, checked again: sets rel_version,
# rel_tag and rel_file (file or nofile). Fails when there is none, or when it
# breaks the rules.
rel_version=""; rel_tag=""; rel_file=""
read_latest() {
  rel_version=""; rel_tag=""; rel_file=""
  [ -f "$latest_file" ] || return 1
  { IFS= read -r rel_version; IFS= read -r rel_tag; IFS= read -r rel_file; } < "$latest_file" 2>/dev/null
  if valid_release "$rel_version" "$rel_tag" && { [ "$rel_file" = file ] || [ "$rel_file" = nofile ]; }; then
    return 0
  fi
  rel_version=""; rel_tag=""; rel_file=""
  return 1
}

# card_version: the first line of the card's version file, when it follows
# the pages' rule (1 to 24 of A-Z a-z 0-9 . _ + -). Fails otherwise.
card_version() {
  local v=""
  [ -f "$version_file" ] && IFS= read -r v < "$version_file"
  [[ "$v" =~ ^[A-Za-z0-9._+-]{1,24}$ ]] || return 1
  printf '%s\n' "$v"
}

# mode_now: the mode the card is in, from which mode's unit is enabled.
mode_now() {
  local u
  for u in qft8-bridge:bridge link705d:emulator link705-tci:tci link705-varanny:varanny link705-hamlib:hamlib; do
    if [ "$(systemctl is-enabled "${u%%:*}" 2>/dev/null)" = enabled ]; then
      echo "${u#*:}"; return 0
    fi
  done
  echo standby
}

# ---- start ----

# refuse <reason>: said, exit 2, nothing changed.
refuse() { echo "update: $1" >&2; exit 2; }

start() {
  local card
  switched_on || refuse "$off_said"
  [ "$(card_kind)" = image ] || refuse "this card was set up with the installer: update it with the installer: $installer_cmd"
  read_latest || refuse "look the latest release up first"
  [ "$rel_file" = file ] || refuse "this release has no update file"
  card=$(card_version) || refuse "the card's version could not be read"
  is_newer "$rel_version" "$card" || refuse "the card is up to date"

  . "$LINK705_LIB/card-lib.sh"
  # An update already started as a unit counts as in progress even before
  # its run has taken update.lock, and so do the qFT8 install and removal.
  mkdir -p "$LINK705_RUN" 2>/dev/null || { echo "update: cannot make $LINK705_RUN" >&2; exit 1; }
  { exec 7>>"$lock_file"; } 2>/dev/null || { echo "update: cannot open the lock file" >&2; exit 1; }
  flock -n 7 || refuse "$busy"
  if mode_running "$unit" || mode_running link705-qft8-fetch.service || mode_running link705-qft8-remove.service; then
    refuse "$busy"
  fi
  # A mode change, a setting saved to the radio or a factory reset holds the
  # radio lock: only looked at here, and let go again.
  radio_lock; case $? in
    0) exec 8>&- ;;
    1) refuse "$busy" ;;
    *) echo "update: cannot use the lock in $LINK705_RUN" >&2; exit 1 ;;
  esac
  # The status first, while update.lock is still held; then the lock is let
  # go: the unit's run takes it.
  set_status downloading || { echo "update: could not write the status" >&2; exit 1; }
  exec 7>&-
  if ! systemctl start --no-block "$unit"; then
    set_status "failed: the update could not be started"
    echo "update: the update could not be started" >&2
    exit 1
  fi
  exit 0
}

# ---- resume ----

# ---- on, off ----

switch_on() {
  . "$LINK705_LIB/card-lib.sh"
  card_open || { echo "update: the card could not be made writable; updates were not switched on" >&2; exit 1; }
  if ! { mkdir -p "${switch_file%/*}" && printf 'on\n' | write_atomic "$switch_file" 0644 root:root; }; then
    card_close
    echo "update: the switch could not be saved" >&2; exit 1
  fi
  card_close || { echo "update: the card could not be made read-only again (a reboot puts that right)" >&2; exit 1; }
  exit 0
}

switch_off() {
  . "$LINK705_LIB/card-lib.sh"
  mkdir -p "$LINK705_RUN" 2>/dev/null || { echo "update: cannot make $LINK705_RUN" >&2; exit 1; }
  { exec 7>>"$lock_file"; } 2>/dev/null || { echo "update: cannot open the lock file" >&2; exit 1; }
  flock -n 7 || refuse "an update is in progress; switch updates off when it is done"
  if mode_running "$unit" || [ -e "$marker" ] || [ -L "$marker" ]; then
    refuse "an update is in progress; switch updates off when it is done"
  fi
  [ -e "$switch_file" ] || [ -L "$switch_file" ] || exit 0
  card_open || { echo "update: the card could not be made writable; updates were not switched off" >&2; exit 1; }
  rm -f "$switch_file"
  if [ -e "$switch_file" ] || [ -L "$switch_file" ]; then
    card_close
    echo "update: the switch could not be removed" >&2; exit 1
  fi
  card_close || { echo "update: the card could not be made read-only again (a reboot puts that right)" >&2; exit 1; }
  exit 0
}

betas() {
  local want=$1
  . "$LINK705_LIB/card-lib.sh"
  mkdir -p "$LINK705_RUN" 2>/dev/null || { echo "update: cannot make $LINK705_RUN" >&2; exit 1; }
  { exec 7>>"$lock_file"; } 2>/dev/null || { echo "update: cannot open the lock file" >&2; exit 1; }
  flock -n 7 || refuse "an update is in progress; change this when it is done"
  mode_running "$unit" && refuse "an update is in progress; change this when it is done"
  card_open || { echo "update: the card could not be made writable; the Betas switch was not changed" >&2; exit 1; }
  if ! { mkdir -p "${betas_file%/*}" && printf '%s\n' "$want" | write_atomic "$betas_file" 0644 root:root; }; then
    card_close
    echo "update: the Betas switch could not be saved" >&2; exit 1
  fi
  card_close || { echo "update: the card could not be made read-only again (a reboot puts that right)" >&2; exit 1; }
  # The answer looked up was for the other choice.
  put_line "$latest_file" ""
  rm -f "$notes_file"
  exit 0
}

resume() {
  if [ -e "$marker" ] || [ -L "$marker" ]; then
    systemctl start --no-block "$unit" || { echo "update: $unit could not be started" >&2; exit 1; }
  fi
  exit 0
}

# ---- run ----

child=""
# run_child <command...>: in the background and waited for, so that a signal
# is acted on at once. Without this program's lock descriptors.
run_child() {
  "$@" 7>&- 8>&- &
  child=$!
  wait "$child"; local r=$?
  child=""
  return $r
}

# run_install: the update file's own installer, as the one-line installer
# runs it, while this program holds the card open and the radio lock
# (LINK705_OUTER_HOLD: the installer leaves the closing to this program).
# Scripts in the update file are not executable: it is run with bash. What it
# writes to standard error is kept for the status, then passed on.
run_install() {
  local r
  rm -f "$err_file"
  env LINK705_OUTER_HOLD=1 bash "$tree/scripts/install-card.sh" 7>&- 8>&- 2>"$err_file" </dev/null &
  child=$!
  wait "$child"; r=$?
  child=""
  cat "$err_file" >&2 2>/dev/null
  return $r
}

# install_error: the last line the installer wrote to standard error that
# says something: not an empty line, not its "!!!" lines and not its
# closing "FAILED (exit n); see the messages above".
install_error() {
  [ -f "$err_file" ] || return 0
  tr -d '\r' < "$err_file" |
    grep -v -E '^[[:space:]]*$|^!!!|^install-card: FAILED \(exit [0-9]+\); see the messages above$' | tail -n 1
}

# file_size <address>: the update file's size, asked for just before the
# download, for the progress bar only: the last content-length header of the
# answer (after any redirects), 1 to 10 digits, goes to the size file. No
# answer, or no such number: no size file, and the download goes on.
file_size() {
  local h line len=""
  h=$(mktemp "$LINK705_RUN/update-headers.XXXXXX" 2>/dev/null) || return 0
  if run_child curl -fsSIL ${proto[@]+"${proto[@]}"} --max-time 15 "$1" > "$h" 2>/dev/null; then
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

sha_of() { sha256sum < "$1" 2>/dev/null | cut -c1-64; }

# members_inside <file>: every member of the archive is a plain file or a
# directory, with a name that is neither absolute nor goes up with "..".
members_inside() {
  local list m types
  list=$(tar -tzf "$1" 2>/dev/null) && [ -n "$list" ] || return 1
  while IFS= read -r m; do
    case "$m" in ''|/*|..|../*|*/..|*/../*) return 1 ;; esac
  done <<< "$list"
  types=$(tar -tvzf "$1" 2>/dev/null | cut -c1 | LC_ALL=C sort -u | tr -d '\n') && [ -n "$types" ] || return 1
  case "$types" in *[!d-]*) return 1 ;; esac
  return 0
}

# unpack <file>: into a fresh tree (the caller has checked members_inside).
unpack() {
  rm -rf -- "$tree" && mkdir -p "$tree" || return 1
  run_child tar -xzf "$1" -C "$tree" || return 1
  [ -f "$tree/MANIFEST" ] && [ -f "$tree/scripts/install-card.sh" ]
}

# manifest <key>: its value in the unpacked file's MANIFEST.
manifest() { sed -n "s/^$1=//p" "$tree/MANIFEST" 2>/dev/null | head -n 1; }

# card_kernels: the names in /lib/modules, sorted, one space between.
card_kernels() {
  local k
  k=$(ls -1 "$modules" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
  printf '%s' "${k% }"
}

clear_staging() { find "$staging" -mindepth 1 -delete 2>/dev/null; }

# restore_mode: the mode of before ($mode, not standby) switched on again by
# set-mode, without the radio lock (set-mode takes it). set-mode refuses the
# bridge or TCI when its pre-start check fails, as with the radio off or
# unplugged: the mode's unit is then enabled instead, so that the choice
# survives the restart as a plain restart keeps it. The enable is made under
# the radio lock, as set-mode makes it, so that two modes are never enabled
# at once: while another action holds the lock (a mode being chosen), nothing
# is enabled; and once the lock is had, the unit is enabled only while the
# card is still in standby: a mode the owner chose in the meantime is kept.
# Says which happened; fails only when neither worked.
restore_mode() {
  local u r=1 now
  "$LINK705_LIB/set-mode" "$mode" 7>&- 8>&- </dev/null && return 0
  case "$mode" in bridge) u=qft8-bridge ;; emulator) u=link705d ;; tci) u=link705-tci ;; varanny) u=link705-varanny ;; hamlib) u=link705-hamlib ;; *) u="" ;; esac
  if [ -n "$u" ] && radio_lock 10; then
    now=$(mode_now)
    if [ "$now" != standby ] && [ "$now" != "$mode" ]; then
      exec 8>&-
      echo "update: set-mode $mode failed, and the mode $now was chosen in the meantime; it is kept" >&2
      return 0
    fi
    systemctl enable "$u" 7>&- 8>&- </dev/null && r=0
    exec 8>&-
  fi
  if [ "$r" -eq 0 ]; then
    echo "update: set-mode $mode failed, so $mode was not switched on now; $u is enabled, so it starts with the card" >&2
    return 0
  fi
  echo "update: the mode $mode could not be switched on again" >&2
  return 1
}

run_update() {
  local card name file sums want got have line rc v

  . "$LINK705_LIB/card-lib.sh"
  # One run at a time: a second one (the unit started twice) does nothing.
  # The lock goes with this shell, on descriptor 7.
  mkdir -p "$LINK705_RUN" || { echo "update: cannot make $LINK705_RUN" >&2; exit 1; }
  { exec 7>>"$lock_file"; } 2>/dev/null || { echo "update: cannot open the lock file" >&2; exit 1; }
  flock -n 7 || exit 0

  reason="stopped unexpectedly"; settled=no; cleaned=no; opened=no; marked=no; restore=no
  interrupted=no; installed=no; mode=""
  # cleanup: runs once, on every way out (also when killed). It ends the
  # program that is running. Unless the run went through: after a signal
  # with the marker written, the marker and the staged file are kept for the
  # next start of the card; after any other failure the marker and the
  # staging directory are removed and, once the card has been put in standby
  # (or on a run that found a marker), the mode of before is switched on
  # again, after the radio lock is let go. Then the card is closed and the
  # status says what failed. It never restarts the card.
  cleanup() {
    local extra=""
    trap '' INT TERM HUP
    [ "$cleaned" = no ] || return 0
    cleaned=yes
    if [ -n "$child" ] && kill -0 "$child" 2>/dev/null; then
      kill -TERM "$child" 2>/dev/null
      wait "$child" 2>/dev/null
    fi
    rm -f "$size_file" "$err_file"
    if [ "$settled" = no ]; then
      # marked is set just before the marker is written: a signal in between
      # finds none on the card, and nothing is kept for the next start.
      if [ "$interrupted" = yes ] && [ "$marked" = yes ] && [ -e "$marker" ]; then
        reason="the update was stopped before it was finished; it is finished at the next start of the card"
      elif [ "$interrupted" = yes ] && [ "$installed" = yes ]; then
        reason="$rel_version is installed, but the update was stopped before the card restarted: restart it from the Main page"
      else
        if [ "$marked" = yes ]; then
          rm -f "$marker"
          [ ! -e "$marker" ] || extra="$extra; and its marker could not be removed"
        fi
        [ "$opened" = no ] || clear_staging
        if [ "$restore" = yes ] && [ "$mode" != standby ] && valid_mode "$mode"; then
          exec 8>&-
          restore_mode || extra="$extra; and the mode $mode could not be switched on again"
        fi
      fi
    fi
    exec 8>&-
    card_close || extra="$extra; and the card could not be made read-only again (a reboot puts that right)"
    [ "$settled" = yes ] || set_status "failed: $(one_line "$reason$extra" 500)"
  }
  die() { reason=$1; exit 1; }
  trap cleanup EXIT
  trap 'interrupted=yes; reason="the update was stopped; nothing was installed"; exit 130' INT
  trap 'interrupted=yes; reason="the update was stopped; nothing was installed"; exit 143' TERM
  trap 'interrupted=yes; reason="the update was stopped; nothing was installed"; exit 129' HUP

  if [ -e "$marker" ] || [ -L "$marker" ]; then
    # An update cut short: the marker says what was being installed, and the
    # mode to switch on at the end, whatever mode the card is in now.
    marked=yes
    local mk_version="" mk_sha="" mk_mode="" mk_tag="" k v
    if [ -f "$marker" ] && [ ! -L "$marker" ]; then
      while IFS='=' read -r k v || [ -n "$k" ]; do
        case "$k" in version) mk_version=$v ;; sha256) mk_sha=$v ;; mode) mk_mode=$v ;; tag) mk_tag=$v ;; esac
      done < "$marker"
    fi
    if valid_mode "$mk_mode"; then mode=$mk_mode; restore=yes; fi
    card_open || die "the card could not be made writable"
    opened=yes
    set_status checking
    valid_release "$mk_version" "$mk_tag" && [[ "$mk_sha" =~ ^[0-9a-f]{64}$ ]] && valid_mode "$mk_mode" || die "$cut_short"
    rel_version=$mk_version; rel_tag=$mk_tag
    file="$staging/link705-$rel_version-update.tar.gz"
    [ -f "$file" ] && [ ! -L "$file" ] && [ "$(sha_of "$file")" = "$mk_sha" ] || die "$cut_short"
    members_inside "$file" && unpack "$file" || die "$cut_short"
    [ "$(manifest version)" = "$rel_version" ] || die "$cut_short"
  else
    switched_on || die "updates are switched off; nothing was installed"
    [ "$(card_kind)" = image ] || die "this card was set up with the installer: update it with the installer: $installer_cmd"
    read_latest || die "look the latest release up first"
    [ "$rel_file" = file ] || die "this release has no update file"
    card=$(card_version) || die "the card's version could not be read"
    is_newer "$rel_version" "$card" || die "the card is up to date"

    # 1. Space, then the download, with the card open.
    set_status downloading
    have=$(df -Pk "$LINK705_ROOT/" 2>/dev/null | awk 'NR==2 {print $4}')
    case "$have" in ''|*[!0-9]*) die "could not tell how much space is free on the card" ;; esac
    [ "$have" -ge $((free_mb * 1024)) ] || die "less than $free_mb MB free on the card"
    card_open || die "the card could not be made writable"
    opened=yes
    clear_staging
    mkdir -p "$staging" || die "cannot make the staging directory"
    base=$downloads; proto=(--proto =https --proto-redir =https)
    if [ -n "${LINK705_UPDATE_DOWNLOADS:-}" ]; then base=$LINK705_UPDATE_DOWNLOADS; proto=(); fi
    name="link705-$rel_version-update.tar.gz"
    file="$staging/$name"
    sums="$staging/SHA256SUMS"
    # --retry-all-errors: a name lookup that fails once must not end the run.
    run_child curl -fsSL ${proto[@]+"${proto[@]}"} --retry 3 --retry-all-errors --retry-delay 2 --max-filesize 65536 --max-time 60 \
      -o "$sums" "$base/$rel_tag/SHA256SUMS" || die "the checksum list of $rel_version could not be downloaded: is there internet?"
    file_size "$base/$rel_tag/$name"
    run_child curl -fsSL ${proto[@]+"${proto[@]}"} --retry 3 --retry-all-errors --max-filesize 104857600 --max-time 1800 --retry-max-time 1800 \
      -o "$file" "$base/$rel_tag/$name" || die "the download of $name failed"
    rm -f "$size_file"

    # 2. The checksum, the unpacked file and its version.
    set_status checking
    want=$(awk -v n="$name" '($2 == n || $2 == "*" n) && length($1) == 64 && $1 !~ /[^0-9a-f]/ {print $1; exit}' "$sums" 2>/dev/null)
    [ -n "$want" ] || die "SHA256SUMS has no line for $name"
    got=$(sha_of "$file")
    [ "$got" = "$want" ] || die "the SHA-256 of $name does not match SHA256SUMS"
    members_inside "$file" || die "$name has a file outside its folder, or one that is not a plain file or a folder"
    unpack "$file" || die "$name is not an update file of Link705"
    v=$(manifest version)
    is_version "$v" || die "the update file names no version"
    [ "$v" = "$rel_version" ] || die "the update file is for $v, not $rel_version"
    is_newer "$v" "$card" || die "the card is up to date"

    # 3. The same Raspberry Pi OS as the card. The reason names the release,
    # so that the page offers no Update for it while it is the latest.
    if [ -f "$base_os" ]; then
      have=$(sed -n 's/^raspios=//p' "$base_os" | head -n 1)
      want=$(manifest raspios)
      [ -n "$want" ] && [ "$want" = "$have" ] ||
        die "this release needs a fresh flash: $rel_version is made for Raspberry Pi OS ${want:-unknown}, and this card has ${have:-an unknown one}"
    else
      have=$(card_kernels)
      want=$(manifest kernels)
      [ -n "$have" ] && [ "$want" = "$have" ] ||
        die "this release needs a fresh flash: $rel_version is made for the kernels ${want:-unknown}, and this card has ${have:-none}"
    fi

    # 4. The marker: from here a power cut is finished at the next start.
    mode=$(mode_now)
    marked=yes
    printf 'version=%s\nsha256=%s\nmode=%s\ntag=%s\n' "$rel_version" "$got" "$mode" "$rel_tag" |
      write_atomic "$marker" 644 || die "the marker could not be written; nothing was installed"
  fi

  # 5. Standby: the radio back to receive and no mode running, by the one
  # helper that chooses the mode. It takes the radio lock itself, so this
  # program takes it only afterwards; with it, no mode can be switched on
  # until the update is done.
  set_status installing
  "$LINK705_LIB/set-mode" standby 7>&- </dev/null || die "the radio could not be put in standby; nothing was installed"
  # Only a mode that was switched off is switched on again by a failure.
  restore=yes
  radio_lock; case $? in
    0) ;;
    1) die "another action is in progress; nothing was installed" ;;
    *) die "the radio lock could not be set up; nothing was installed" ;;
  esac
  if mode_running qft8-bridge || mode_running link705d || mode_running link705-tci || mode_running link705-varanny || mode_running link705-hamlib; then
    die "the radio could not be put in standby; nothing was installed"
  fi

  # 6. The update file's own installer.
  run_install; rc=$?
  if [ "$rc" -ne 0 ]; then
    line=$(one_line "$(install_error)")
    # A line that points above, or none: the journal holds the messages.
    case "$line" in
      ''|*"see above"*|*"see the messages above"*)
        line="${line:-the installer stopped with exit $rc} (see journalctl -u link705-update)" ;;
    esac
    die "installing: $line"
  fi
  installed=yes

  # 7. The base OS the card now has, from the MANIFEST: a card that had no
  # base-os (one made before 1.3) is compared by it from now on.
  have=$(manifest raspios); want=$(manifest kernels)
  local names_re='^[A-Za-z0-9._+ -]*$'
  if [[ "$have" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [[ "$want" =~ $names_re ]]; then
    printf 'raspios=%s\nkernels=%s\n' "$have" "$want" | write_atomic "$base_os" 644 ||
      echo "update: $base_os could not be written" >&2
  else
    echo "update: the MANIFEST names no base OS: $base_os is left as it is" >&2
  fi

  # 8. The mode of before, without the radio lock (set-mode takes it), or its
  # unit enabled when set-mode fails (restore_mode). A mode that does not come
  # up is said; the card restarts all the same.
  exec 8>&-
  if [ "$mode" != standby ]; then
    restore_mode
  fi
  restore=no

  # 9. The marker goes before the restart, or the card would install again at
  # every start. One that cannot be removed: no restart.
  rm -f "$marker"
  [ ! -e "$marker" ] || die "$rel_version is installed, but the marker $marker could not be removed, so the card was not restarted"
  marked=no
  clear_staging
  card_close || echo "update: the card could not be made read-only again; the restart puts that right" >&2
  set_status restarting
  settled=yes
  if ! "$LINK705_LIB/power" reboot 7>&- </dev/null; then
    set_status "failed: $rel_version is installed, but the card could not be restarted: restart it from the Main page"
    exit 1
  fi
  exit 0
}

# Every verb ends with exit, never by returning to the last line: by then
# run's installer has replaced this file.
main() {
  [ $# -eq 1 ] || usage
  case "$1" in
    check) check; exit $? ;;
    start) start ;;
    run) run_update ;;
    resume) resume ;;
    on) switch_on ;;
    off) switch_off ;;
    betas-on) betas on ;;
    betas-off) betas off ;;
    *) usage ;;
  esac
  exit 1
}

main "$@"
