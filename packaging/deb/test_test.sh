#!/usr/bin/env bash
# Tests for test.sh, with a pretend docker that logs what it is given, and for
# the parts of test/ that need no container: the check for serial ports and
# probe.py, which asks a small server of this test's own. The steps themselves
# are only read.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
server=""
clean_up() {
  [ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null
  rm -rf "${tmp:?}"
}
trap clean_up EXIT

# The workflow and the frame's test take these words for a kind without a test.
if grep -q 'not yet' "$here/test.sh"; then fail "test.sh says that there is no test"; fi

images="$here/test/images.conf"
[ -f "$images" ] || fail "test/images.conf is missing"
[ "$(sed 's/=.*//' "$images" | tr '\n' ' ')" = "BOOKWORM TRIXIE NOBLE " ] || fail "images.conf has other names: $(cat "$images")"
image_of() { bash "$repo/scripts/pinned-image.sh" "$1" "$images" || fail "images.conf: $1"; }
for n in BOOKWORM:debian:12@ TRIXIE:debian:trixie@ NOBLE:ubuntu:24.04@; do
  case "$(image_of "${n%%:*}")" in "${n#*:}"sha256:*) ;; *) fail "${n%%:*} is $(image_of "${n%%:*}")" ;; esac
done
[ "$(image_of TRIXIE)" = "$(bash "$repo/scripts/pinned-image.sh" DEBIAN)" ] || fail "TRIXIE is not build-images.conf's DEBIAN"
ok "images.conf has the three names, each with its digest, and TRIXIE is build-images.conf's DEBIAN"

# --- test.sh with a pretend docker ---

mkdir "$tmp/bin" "$tmp/dist"
export PRETEND="$tmp/pretend"
mkdir "$PRETEND"
# An image is named after its base, a container after its image; the one for
# lintian, which runs no systemd, is named so.
cat > "$tmp/bin/docker" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$PRETEND/log"
fails=$(cat "$PRETEND/fails")
last=${!#}
case "$last" in infinity) set -- "$@" "${@:$#-2:1}"; last=lintian-${!#} ;; esac
case "$1" in
  build)
    base=""
    for a; do case "$a" in BASE=*) base=${a#BASE=} ;; esac; done
    case "$fails" in "build $base") echo "no such mirror" >&2; exit 1 ;; esac
    echo "image-of-$base"
    ;;
  run)
    case "$last" in lintian-*) echo "$last"; exit ;; esac
    echo "container-of-${last#image-of-}"
    # Made, and not started: it is there all the same.
    case "$fails" in "run ${last#image-of-}") echo "docker: no" >&2; exit 125 ;; esac
    ;;
  exec)
    case "$*" in
      *is-system-running*) echo degraded; exit 1 ;;
      *lifecycle.sh*) case "$fails" in "steps ${2#container-of-}") echo "FAIL: a step" >&2; exit 1 ;; esac ;;
      *radio.sh*) case "$fails" in "radio ${2#container-of-}") echo "FAIL: a step" >&2; exit 1 ;; esac ;;
      *"install "*lintian*) case "$fails" in "install lintian") exit 100 ;; esac ;;
      *" lintian --version") echo "Lintian v0" ;;
      *" lintian "*) echo "W: link705: a-warning"; case "$fails" in lintian) echo "E: link705: an-error"; exit 2 ;; esac ;;
      *"systemctl status"*) echo "the status" ;;
      *journalctl*) echo "the journal" ;;
    esac
    ;;
esac
EOF
chmod +x "$tmp/bin/docker"
export PATH="$tmp/bin:$PATH"

case "$(uname -m)" in
  arm64|aarch64) mine=arm64 other=amd64 ;;
  x86_64) mine=amd64 other=arm64 ;;
  *) fail "setup: no deb is made for $(uname -m)" ;;
esac
name=link705-1.5-beta4-linux-$mine.deb
deb="$tmp/dist/$name"
echo "a pretend deb" > "$deb"
echo "a pretend deb" > "$tmp/dist/link705-1.5-beta4-linux-$other.deb"

# try FAILS ARG...: test.sh with a docker of which FAILS fails.
try() {
  echo "$1" > "$PRETEND/fails"; shift
  : > "$PRETEND/log"
  rc=0
  "$BASH" "$here/test.sh" "$@" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
}
# runs NAME...: the containers of those systems and no others were started, each
# once, tested and removed.
runs() {
  local n b
  : > "$tmp/wanted"
  for n; do
    b=$(image_of "$n")
    grep -qF -- "build -q --build-arg BASE=$b $here/test" "$PRETEND/log" || fail "$n: no image was built from $b: $(cat "$PRETEND/log")"
    echo "run -d --privileged --cgroupns=private --tmpfs=/run --tmpfs=/run/lock -v $tmp/dist:/deb:ro -v $here/test:/test:ro image-of-$b" >> "$tmp/wanted"
    [ "$n" != TRIXIE ] || echo "run -d -v $tmp/dist:/deb:ro image-of-$b sleep infinity" >> "$tmp/wanted"
    grep -qx -- "exec container-of-$b bash /test/lifecycle.sh /deb/$name" "$PRETEND/log" || fail "$n: the steps were not run: $(cat "$PRETEND/log")"
    # Next, in the same container, unless the first steps failed.
    [ "$(cat "$PRETEND/fails")" = "steps $b" ] ||
      grep -A1 -x -- "exec container-of-$b bash /test/lifecycle.sh /deb/$name" "$PRETEND/log" |
      grep -qx -- "exec container-of-$b bash /test/radio.sh /deb/$name" || fail "$n: radio.sh was not run next: $(cat "$PRETEND/log")"
    grep -qx -- "rm -f -v container-of-$b" "$PRETEND/log" || fail "$n: the container was not removed: $(cat "$PRETEND/log")"
  done
  grep '^run ' "$PRETEND/log" | diff "$tmp/wanted" - >&2 || fail "docker was not run so (< wanted, > is)"
}

try none "$deb"
[ "$rc" -eq 0 ] || fail "exit $rc: $(cat "$tmp/err")"
runs BOOKWORM TRIXIE NOBLE
try none "$deb" NOBLE
[ "$rc" -eq 0 ] || fail "NOBLE alone: exit $rc: $(cat "$tmp/err")"
runs NOBLE
(cd "$tmp/dist" && try none "$name" TRIXIE && [ "$rc" -eq 0 ] && runs TRIXIE) || fail "a file named from its folder"
try "steps $(image_of TRIXIE)" "$deb" TRIXIE
[ "$rc" -eq 1 ] || fail "a failed step: exit $rc"
runs TRIXIE
grep -q 'the status' "$tmp/stdout" && grep -q 'the journal' "$tmp/stdout" || fail "a failed step: no status or journal: $(cat "$tmp/stdout")"
ok "each container runs the image it built from its own base, and is removed at the end, also after a failure"

try none "$deb"
grep '^rm ' "$PRETEND/log" | sort > "$tmp/removed"
{ for n in BOOKWORM TRIXIE NOBLE; do echo "rm -f -v container-of-$(image_of $n)"; done
  echo "rm -f -v lintian-image-of-$(image_of TRIXIE)"; } | sort | diff - "$tmp/removed" >&2 || fail "other containers were removed"
if grep -qE '^(ps|container|system|stop|kill|rmi|image)( |$)' "$PRETEND/log"; then fail "docker was asked for more: $(cat "$PRETEND/log")"; fi
ok "only containers of this run are removed"

for what in build run steps radio; do
  try "$what $(image_of BOOKWORM)" "$deb"
  [ "$rc" -eq 1 ] || fail "$what fails: exit $rc"
  for n in TRIXIE NOBLE; do
    grep -q "^exec container-of-$(image_of $n) bash /test/lifecycle.sh" "$PRETEND/log" || fail "$what fails: $n was not run"
  done
  [ "$what" = build ] || grep -qx -- "rm -f -v container-of-$(image_of BOOKWORM)" "$PRETEND/log" || fail "$what fails: its container is left"
  case "$(tail -n 1 "$tmp/err")" in *BOOKWORM*) ;; *) fail "$what fails: the last line is: $(tail -n 1 "$tmp/err")" ;; esac
  case "$(tail -n 1 "$tmp/err")" in *TRIXIE*|*NOBLE*) fail "$what fails: a system that passed is named" ;; esac
done
ok "one failed system: the others still run, exit 1, its name said, its container removed though it did not start"

# --- lintian ---

accepted="$here/test/lintian-accepted"
[ -f "$accepted" ] || fail "test/lintian-accepted is missing"
grep -vE '^(#.*)?$' "$accepted" > "$tmp/tags"
[ -s "$tmp/tags" ] || fail "no tag is accepted"
bad=$(grep -vE '^[a-z0-9-]+ +[^ ]+ +[^ ]' "$tmp/tags") && fail "accepted without a reason: $bad"
bad=$(grep -E '^(maintainer-script-|systemd-|non-standard-|elevated-privileges|file-in-|dir-in-|wrong-file-owner)' "$tmp/tags") &&
  fail "to be corrected in the package, and not accepted: $bad"
[ -z "$(cut -d' ' -f1 "$tmp/tags" | sort | uniq -d)" ] || fail "a tag is accepted twice"
cat > "$tmp/wanted" <<'EOF'
no-changelog
statically-linked-binary
unstripped-binary-or-object
EOF
cut -d' ' -f1 "$tmp/tags" | diff "$tmp/wanted" - >&2 || fail "other tags are accepted (< wanted, > lintian-accepted)"
ok "every accepted tag has a reason, and none is about scripts, systemd, permissions or paths"

tags=$(cut -d' ' -f1 "$tmp/tags" | tr '\n' ',')
wanted="exec lintian-image-of-$(image_of TRIXIE) lintian --allow-root --fail-on error --suppress-tags ${tags%,} /deb/$name"
try none "$deb"
[ "$rc" -eq 0 ] || fail "lintian: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c ' lintian --allow-root ' "$PRETEND/log")" -eq 1 ] && grep -qxF -- "$wanted" "$PRETEND/log" || fail "lintian was not run once, so: $wanted: $(cat "$PRETEND/log")"
grep -A1 'Lintian v0' "$tmp/stdout" | grep -q 'a-warning' || fail "lintian's version, and then its warnings, are not shown: $(cat "$tmp/stdout")"
grep -A4 "^exec lintian-image-of-.* bash -c " "$PRETEND/log" | tr -d '\n' |
  grep -qF 'for try in 1 2 3 4 5 6; do      apt-get update -qq && break' || fail "lintian's container updates apt's lists only once"
# Without the list, or with one that names nothing.
mkdir -p "$tmp/copy/packaging/deb" "$tmp/copy/scripts"
cp "$here/test.sh" "$tmp/copy/packaging/deb/" && cp -R "$here/test" "$tmp/copy/packaging/deb/" &&
  cp "$repo/scripts/pinned-image.sh" "$tmp/copy/scripts/" || fail "setup: a copy of test.sh"
for what in empty missing; do
  if [ "$what" = empty ]; then echo '# nothing' > "$tmp/copy/packaging/deb/test/lintian-accepted"
  else rm "$tmp/copy/packaging/deb/test/lintian-accepted"; fi
  (here="$tmp/copy/packaging/deb"; try none "$deb" TRIXIE
    [ "$rc" -eq 1 ] && grep -qx 'test/lintian-accepted names no tag' "$tmp/err") || fail "the list $what: it says $(cat "$tmp/err")"
done
try none "$deb" BOOKWORM NOBLE
[ "$rc" -eq 0 ] || fail "without TRIXIE: exit $rc"
if grep -q lintian "$PRETEND/log"; then fail "lintian was run without TRIXIE"; fi
for what in lintian "install lintian"; do
  try "$what" "$deb"
  [ "$rc" -eq 1 ] || fail "$what fails: exit $rc"
  case "$(tail -n 1 "$tmp/err")" in *TRIXIE*) ;; *) fail "$what fails: the last line is: $(tail -n 1 "$tmp/err")" ;; esac
  grep -qx -- "rm -f -v lintian-image-of-$(image_of TRIXIE)" "$PRETEND/log" || fail "$what fails: its container is left"
  grep -q "exec container-of-$(image_of NOBLE) bash /test/radio.sh" "$PRETEND/log" || fail "$what fails: NOBLE was not run"
done
ok "lintian runs on TRIXIE only, and its failure fails the test"

# refused WHY ARG...: exit 2, a line, docker not run.
refused() {
  local why=$1; shift
  try none "$@"
  [ "$rc" -eq 2 ] && [ "$(wc -l < "$tmp/err")" -eq 1 ] || fail "$why: exit $rc: $(cat "$tmp/err")"
  [ ! -s "$PRETEND/log" ] || fail "$why: docker was run: $(cat "$PRETEND/log")"
}
refused "no arguments"
refused "no file" "$tmp/dist/none-linux-$mine.deb"
refused "a folder" "$tmp/dist"
refused "an unknown name" "$deb" JAMMY
refused "an unknown name after a known one" "$deb" TRIXIE JAMMY
refused "another machine" "$tmp/dist/link705-1.5-beta4-linux-$other.deb"
echo x > "$tmp/dist/other.deb"
refused "a name without a machine" "$tmp/dist/other.deb"
mkdir "$tmp/few"
for p in dirname basename uname; do ln -s "$(command -v $p)" "$tmp/few/$p"; done
rc=0
PATH="$tmp/few" "$BASH" "$here/test.sh" "$deb" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
[ "$rc" -eq 2 ] && grep -qi docker "$tmp/err" || fail "no docker: exit $rc: $(cat "$tmp/err")"
ok "no file, an unknown name, a deb for another machine: exit 2, docker not run"

# --- the steps ---

cat > "$tmp/wanted" <<'EOF'
no serial port
the file is for this machine
install
as an ordinary user
only on this computer
everything off
the machine is as it was
the programs are for the package's machine
the programs run
dpkg --verify link705
TCI on without a radio
Varanny on without a radio
disabled stays disabled
port taken
remove
install again
purge
a card's marker
another user link705
purge beside a card's marker
EOF
steps="$here/test/lifecycle.sh"
sed -n 's/^ok "\(.*\)"$/\1/p' "$steps" | diff "$tmp/wanted" - >&2 || fail "the steps differ (< wanted, > lifecycle.sh)"
ok "lifecycle.sh has every step of the list"

# TCI and Varanny are switched on in one place, after the check.
[ "$(grep -c 'probe post' "$steps")" -eq 2 ] || fail "lifecycle.sh sends a form in another place than turn_on and turn_off"
grep -A3 '^turn_on()' "$steps" | grep -q 'no-serial\.sh' || fail "turn_on does not look for a serial port first"
grep -A3 '^turn_off()' "$steps" | grep -q 'mode=standby' || fail "turn_off does not send standby"
# The steps are run for real as far as the check, with programs that only log
# and fail: whatever goes on after a refusal ends there.
mkdir "$tmp/steps" "$tmp/loggers"
for p in bash cat dirname mktemp rm; do ln -s "$(command -v $p)" "$tmp/loggers/$p" || fail "setup: $p"; done
for p in apt-get dpkg dpkg-deb dpkg-query systemctl python3 adduser useradd ln mkdir mv find; do
  printf '#!/bin/bash\necho "%s $*" >> "%s/log"\nexit 1\n' "$p" "$tmp/steps" > "$tmp/loggers/$p"
  chmod +x "$tmp/loggers/$p"
done
# refusing_after N: a no-serial.sh that finds a port at each time after the Nth.
refusing_after() {
  : > "$tmp/steps/log"; : > "$tmp/steps/asked"
  cat > "$tmp/steps/no-serial.sh" <<EOF
echo x >> "$tmp/steps/asked"
n=0; while read -r _; do n=\$((n + 1)); done < "$tmp/steps/asked"
[ "\$n" -le $1 ] || { echo "FAIL: a port" >&2; exit 1; }
EOF
}
# checks_first SCRIPT: with a port there it ends, exit 1, with nothing run.
checks_first() {
  local name=${1##*/}
  cp "$1" "$tmp/steps/$name"
  refusing_after 0
  rc=0; PATH="$tmp/loggers" "$BASH" "$tmp/steps/$name" "/deb/link705-1.5-linux-$mine.deb" > "$tmp/stdout" 2>&1 || rc=$?
  [ ! -s "$tmp/steps/log" ] || fail "$name goes on, or begins, with a serial port there: $(head -n 3 "$tmp/steps/log")"
  [ "$rc" -eq 1 ] && [ "$(cat "$tmp/stdout")" = "FAIL: a port" ] || fail "$name with a serial port there: exit $rc: $(cat "$tmp/stdout")"
}
# function_of SCRIPT NAME: the text of one of its functions.
function_of() { sed -n -e "/^$2() {.*}\$/{p;q;}" -e "/^$2() {/,/^}/p" "$1"; }
# asks_each_time SCRIPT: turn_on asks before it sends the form, each time.
asks_each_time() {
  refusing_after 1
  {
    echo "here=$tmp/steps tmp=$tmp/steps settings=$tmp/steps"
    echo 'fail() { echo "FAIL: $1"; exit 1; }'
    echo 'only_the_dummy() { :; }'
    echo 'probe() { echo "$*" >> "$here/log"; echo 200; }'
    function_of "$1" turn_on
    echo 'turn_on tci || echo "not switched on"; turn_on tci; echo "went on"'
  } > "$tmp/steps/twice"
  rc=0; "$BASH" "$tmp/steps/twice" > "$tmp/stdout" 2>&1 || rc=$?
  [ "$(cat "$tmp/steps/log")" = "post /mode mode=tci" ] || fail "${1##*/}: turn_on with a port the second time sent: $(cat "$tmp/steps/log")"
  [ "$rc" -eq 1 ] && [ "$(cat "$tmp/stdout")" = "FAIL: a port" ] || fail "${1##*/}: turn_on with a port the second time: exit $rc: $(cat "$tmp/stdout")"
}
# Each line that runs the check ends the steps when it refuses.
always_ends() {
  grep -v '^ *#' "$1" | grep 'no-serial' | sed 's/^ *//' | grep -vxF 'bash "$here/no-serial.sh" || exit 1' > "$tmp/found"
  [ ! -s "$tmp/found" ] || fail "${1##*/}: the check does not end the steps: $(cat "$tmp/found")"
}
checks_first "$steps"
asks_each_time "$steps"
always_ends "$steps"
# Comments are left out: one that names the check does not make it.
grep -v '^ *#' "$steps" | grep -B1 'fail "installed again: the station does not answer"' | head -n 1 |
  grep -qxF 'bash "$here/no-serial.sh" || exit 1' ||
  fail "lifecycle.sh: no check before the installation that starts with TCI on"

bare="$tmp/dev"
mkdir "$bare"
: > "$bare/ttyS0"
bash "$here/test/no-serial.sh" "$bare" > "$tmp/stdout" 2>&1 || fail "a computer without a radio's port: $(cat "$tmp/stdout")"
for p in serial/by-id ttySC0 ttySC1 ttyUSB0 ttyACM3; do
  mkdir -p "$bare/$p"
  rc=0; bash "$here/test/no-serial.sh" "$bare" > "$tmp/stdout" 2>&1 || rc=$?
  [ "$rc" -eq 1 ] && [ "$(wc -l < "$tmp/stdout")" -eq 1 ] && grep -qF "$bare/$p" "$tmp/stdout" || fail "$p: exit $rc: $(cat "$tmp/stdout")"
  rm -rf "${bare:?}/${p%%/*}"
done
: > "$tmp/no-folder"
for p in "$tmp/none" "$tmp/no-folder"; do
  if bash "$here/test/no-serial.sh" "$p" > "$tmp/stdout" 2>&1; then fail "$p cannot be looked through and counts as no port"; fi
  grep -qF "$p" "$tmp/stdout" || fail "$p: it says $(cat "$tmp/stdout")"
done
mkdir "$tmp/closed"; chmod 000 "$tmp/closed"
# Root reads it all the same.
if [ ! -r "$tmp/closed" ] && bash "$here/test/no-serial.sh" "$tmp/closed" > /dev/null 2>&1; then fail "an unreadable folder counts as no port"; fi
chmod 700 "$tmp/closed"
ln -s nowhere "$bare/ttySC0"
if bash "$here/test/no-serial.sh" "$bare" > /dev/null 2>&1; then fail "a link that leads nowhere counts as no port"; fi
ok "a serial port of a radio stops the steps before anything is switched on"

# sees_closed SCRIPT: closed says no when something listens, and ends the steps
# when it cannot be seen.
sees_closed() {
  local how wanted
  for how in 'true:closed' 'echo 0.0.0.0:open' 'return 1:FAIL'; do
    wanted=${how##*:}
    { echo 'fail() { echo FAIL; exit 1; }'; echo "probe() { ${how%:*}; }"; function_of "$1" closed
      echo 'if closed 1; then echo closed; else echo open; fi'; } > "$tmp/steps/port"
    [ "$("$BASH" "$tmp/steps/port" 2>&1)" = "$wanted" ] || fail "${1##*/}: closed, with a probe that does '${how%:*}', is not $wanted: $("$BASH" "$tmp/steps/port" 2>&1)"
  done
  if grep -n -- '-z "$(probe' "$1"; then fail "${1##*/}: a probe that fails counts as a closed port"; fi
}
sees_closed "$steps"
ok "a port counts as closed only when the question was answered"

# elf BYTES FILE: the beginning of a program, bytes 18 and 19 being BYTES.
elf() { printf '\177ELF\2\1\1\0\0\0\0\0\0\0\0\0\2\0'"$1"'\1\0\0\0' > "$tmp/$2"; }
machine() { rc=0; said=$(bash "$here/test/machine-of.sh" "$tmp/$1" 2> "$tmp/err") || rc=$?; }
elf '\267\0' arm; machine arm; [ "$rc $said" = "0 arm64" ] || fail "arm64: exit $rc: $said $(cat "$tmp/err")"
elf '\076\0' amd; machine amd; [ "$rc $said" = "0 amd64" ] || fail "amd64: exit $rc: $said $(cat "$tmp/err")"
elf '\363\0' riscv; machine riscv; [ "$rc $said" = "0 machine 0x00f3" ] || fail "another: exit $rc: $said $(cat "$tmp/err")"
echo '#!/bin/sh' > "$tmp/script"
printf '\177ELF\2' > "$tmp/short"
for f in script short none; do machine $f; [ "$rc" -eq 1 ] && [ -z "$said" ] && [ -s "$tmp/err" ] || fail "$f: exit $rc: $said"; done
ok "machine-of.sh reads a program's machine from its header"

# --- the steps with a pretend radio ---

radio="$here/test/radio.sh"
[ -f "$radio" ] || fail "test/radio.sh is missing"
cat > "$tmp/wanted" <<'EOF'
no serial port
older installed
radio saved through the page
TCI answers
off
the station killed
everything killed
everything killed: returned by the unit, at the stop or at the next start
everything killed and no answer after the stop: returned by the unit before the start
not returned before a stop: returned at the next start
not returned by the next stop either: said at the removal
upgrade with TCI on
refused upgrade
stop at shutdown
purge
EOF
# The functions killed and returned_by say the ok of their two steps each.
sed -n -e 's/^ok "\(.*\)"$/\1/p' -e 's/^killed "\([^"]*\)" .*/\1/p' -e 's/^returned_by "\([^"]*\)" .*/\1/p' "$radio" |
  diff "$tmp/wanted" - >&2 || fail "the steps differ (< wanted, > radio.sh)"
first=$(grep -E '^(echo|ok) ' "$radio" | head -n 1)
for f in /usr/lib/link705/lib/radio-config /usr/lib/link705/lib/hamlib/rigctl; do
  case "$first" in *"$f "*) ;; *) fail "what radio.sh says first does not name $f: $first" ;; esac
done
ok "radio.sh has every step of the list and says first which two files it replaces"

checks_first "$radio"
asks_each_time "$radio"
always_ends "$radio"
sees_closed "$radio"
[ "$(grep -c 'probe post /mode' "$radio")" -eq 2 ] || fail "radio.sh switches a mode in another place than turn_on and turn_off"
grep -A5 '^turn_on()' "$radio" | grep -B9 'mode=tci' | grep -q 'only_the_dummy' || fail "turn_on does not look first what radio there is"
grep -A3 '^turn_off()' "$radio" | grep -q 'mode=standby' || fail "turn_off does not send standby"
if grep -oE 'model=[^ ]*' "$radio" | grep -vx 'model=1'; then fail "radio.sh saves another model than 1"; fi
ok "a serial port stops radio.sh too, and it saves no radio but Hamlib's model 1"

# received on a log of the replaced rigctl: a radio that did not answer, or was
# asked for something else, was not returned.
cat > "$tmp/steps/rigctl.log" <<'EOF'
11 running -m 1 -r /dev/x T 0 = 0
12 stop-post -m 1 -r /dev/x T 0 = 5
13 start-pre -m 1 -r /dev/x T 0
14 start-pre -m 1 -r /dev/x T 1 = 0
15 start-pre -m 1 -r /dev/x T 0 = 0
16 - -m 1 -r /dev/x T 0 = 10
EOF
{ echo "log=$tmp/steps/rigctl.log"; function_of "$radio" received
  echo 'received 0; echo; received 1; echo; received 5; log=$log.none; received 0'; } > "$tmp/steps/received"
[ "$("$BASH" "$tmp/steps/received" 2>&1 | tr '\n' ' ')" = "11 15  15  " ] ||
  fail "received says: $("$BASH" "$tmp/steps/received" 2>&1)"
{ echo "log=$tmp/steps/rigctl.log"; function_of "$radio" asked
  echo 'asked 0; echo; asked 4; echo; asked 6; echo; log=$log.none; asked 0'; } > "$tmp/steps/asked_by"
[ "$("$BASH" "$tmp/steps/asked_by" 2>&1 | tr '\n' '|')" = "running=0 stop-post=5 start-pre=0 -=10 |start-pre=0 -=10 ||" ] ||
  fail "asked says: $("$BASH" "$tmp/steps/asked_by" 2>&1)"
ok "the radio counts as returned to receive only when rigctl's T 0 was answered, and it is seen what the unit was doing"

# first_asked WANTED ASKED: whether the first who were asked are WANTED.
{ function_of "$radio" first_asked; echo 'if first_asked "$1" "$2"; then echo yes; else echo no; fi'; } > "$tmp/steps/first"
while IFS=: read -r wanted first asked; do
  [ "$("$BASH" "$tmp/steps/first" "$first" "$asked" 2>&1)" = "$wanted" ] || fail "first_asked '$first' '$asked' is not $wanted"
done <<'EOF'
yes:stop-post=0:stop-post=0 running=0 
no:stop-post=0:
no:stop-post=0:running=0 
no:stop-post=0:start-pre=0 stop-post=0 
no:stop-post=0:stop-post=01 
yes:stop-post=5 start-pre=0:stop-post=5 start-pre=0 running=0 
no:stop-post=5 start-pre=0:stop-post=5 running=0 
no:stop-post=5 start-pre=0:start-pre=0 
yes:stop-post=0|start-pre=0:stop-post=0 start-pre=0 
yes:stop-post=0|start-pre=0:start-pre=0 running=0 
no:stop-post=0|start-pre=0:running=0 start-pre=0 
no:stop-post=0|start-pre=0:stop-post=5 start-pre=0 
no:stop-post=0|start-pre=0:start-pre=5 running=0 
no:stop-post=0|start-pre=0:
EOF
# returned_by goes by it, and by the time: with everything around it pretended,
# the kill at 100, and ASKED and the time of the return found.
while IFS=: read -r wanted asked at; do
  { echo "tmp=$tmp/steps refuses=$tmp/steps/refuses"
    echo 'fail() { echo FAIL; exit 1; }; ok() { echo "ok"; }; echo_asked=$1 at=$2'
    echo 'turn_on() { :; }; greeted() { :; }; lines() { echo 0; }; unit() { echo 1; }; within() { :; }'
    echo 'date() { echo 100; }; kills() { :; }; received() { echo "$at"; }'
    echo 'asked() { printf %s "$echo_asked"; }'
    function_of "$radio" first_asked; function_of "$radio" returned_by
    echo 'returned_by name kills "stop-post=0|start-pre=0"'; } > "$tmp/steps/returned"
  is=$("$BASH" "$tmp/steps/returned" "$asked" "$at" 2>&1 | tail -n 1)
  [ "$is" = "$wanted" ] || fail "returned_by with '$asked' asked, returned at $at, says '$is', not $wanted"
done <<'EOF'
ok:stop-post=0 :100
ok:start-pre=0 :110
FAIL:start-pre=0 :111
FAIL:running=0 :100
FAIL::
EOF
ok "a radio that nobody asked, that another asked first, or that waited too long, was not returned by the unit's own rx"

# With no process of the unit found, the kill one by one says so. Nothing is
# killed here: kill is a pretended one too.
for group in '' /none-such; do
  { echo "tmp=$tmp/steps refuses=$tmp/steps/refuses group_is=$group"
    echo 'fail() { echo "FAIL: $1" >&2; exit 1; }; ok() { echo "ok"; }; kill() { echo "killed $*"; }'
    echo 'turn_on() { :; }; greeted() { :; }; lines() { echo 0; }; within() { :; }; asked() { :; }; received() { :; }'
    echo 'unit() { case "$1" in ControlGroup) echo "$group_is" ;; *) echo 1 ;; esac; }'
    function_of "$radio" first_asked; function_of "$radio" one_by_one; function_of "$radio" returned_by
    echo 'returned_by name one_by_one stop-post=0'; } > "$tmp/steps/not_found"
  if is=$("$BASH" "$tmp/steps/not_found" 2>&1); then fail "with no process in '$group' returned_by goes on: $is"; fi
  [ "$(printf '%s\n' "$is" | tail -n 1)" = "FAIL: the unit's processes are not found" ] ||
    fail "with no process in '$group' returned_by says '$is'"
done
ok "a kill that finds no process of the unit ends with a FAIL line"

# This file has the words to look for.
grep -rliE 'test-root|pretend.?radio' "$here" | grep -vF -e "$here/test_test.sh" -e "$here/test/" > "$tmp/found"
[ ! -s "$tmp/found" ] || fail "these speak of it too: $(cat "$tmp/found")"
grep -q '/test-root' "$radio" || fail "the search would find nothing in radio.sh either"
ok "nothing in packaging/deb outside test/ speaks of /test-root or a pretend radio"

# --- probe.py ---

cat > "$tmp/server.py" <<'EOF'
# The station's addresses and a TCI greeting, on two free ports.
import base64, hashlib, http.server, socket, struct, sys, threading

class Pages(http.server.BaseHTTPRequestHandler):
    tries = 0
    def log_message(self, *a): pass
    def say(self, code, text, **headers):
        self.send_response(code)
        for k, v in headers.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text.encode())
    def do_GET(self):
        if self.path == "/station":
            Pages.tries += 1
            if Pages.tries < 3: self.say(503, "starting")
            else: self.say(200, '{"name": "link705"}')
        elif self.path == "/shown/1": self.say(200, "after the form at " + self.headers["Host"])
        elif self.path == "/": self.say(200, "Main")
        else: self.say(404, "none")
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        if self.path == "/again": self.say(303, "", Location="/shown/1")
        else: self.say(400, "%s|%s|%s" % (self.headers["Host"], self.headers["Origin"], body))

pages = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
threading.Thread(target=pages.serve_forever, daemon=True).start()

def frame(data, kind=1, fin=True):
    head = bytes([(0x80 if fin else 0) | kind])
    if len(data) < 126: return head + bytes([len(data)]) + data
    return head + bytes([126]) + struct.pack(">H", len(data)) + data

def greet(conn, how):
    ask = b""
    while b"\r\n\r\n" not in ask: ask += conn.recv(4096)
    key = [l.split(b":")[1].strip() for l in ask.split(b"\r\n") if l.lower().startswith(b"sec-websocket-key")][0]
    accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
    if how == 2: accept = b"wrong"
    long = b"modulations_list:" + b"USB," * 50 + b"LSB;"
    out = (b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
           b"Sec-WebSocket-Accept: " + accept + b"\r\n\r\n" + frame(b"protocol:esdr,2.1;"))
    out += frame(b"x", 9) + frame(long) + frame(b"dev", 1, False) + frame(b"ice:a;", 0)
    out += frame(b"\0" * 300, 2)
    if how == 0: out += frame(b"ready;") + frame(b"start;")
    for i in range(0, len(out), 7): conn.sendall(out[i:i + 7])
    conn.close()

tci = socket.create_server(("127.0.0.1", 0))
print(pages.server_port, tci.getsockname()[1], flush=True)
how = 0
while True:
    conn, _ = tci.accept()
    # A client may hang up early.
    try:
        greet(conn, how)
    except OSError:
        conn.close()
    how += 1
EOF
python3 -I "$tmp/server.py" > "$tmp/ports" 2> "$tmp/server.err" &
server=$!
for _ in $(seq 100); do [ ! -s "$tmp/ports" ] || break; sleep 0.1; done
read -r port tci < "$tmp/ports" || fail "setup: the test's server: $(cat "$tmp/server.err")"
export PROBE_PORT="$port"
probe() { rc=0; said=$(python3 -I "$here/test/probe.py" "$@" 2> "$tmp/err") || rc=$?; }
is() { [ "$rc" -eq 0 ] && [ "$said" = "$1" ] || fail "$2: exit $rc: $said $(cat "$tmp/err")"; }
nl='
'
probe station; is '{"name": "link705"}' station
probe page /; is "200${nl}Main" "page /"
probe page /wifi; is "404${nl}none" "page /wifi"
probe post /mode mode=tci 'call=A B&c'
is "400${nl}localhost:$port|http://localhost:$port|mode=tci&call=A+B%26c" "post"
probe post /again a=b; is "200${nl}after the form at localhost:$port" "a form whose answer is on another page"
# 8705 is 2201. An address is in the order of the machine's bytes.
mkdir "$tmp/net"
python3 -I - "$tmp/net" <<'EOF'
import socket, struct, sys
def word(b): return "".join("%08X" % struct.unpack("=I", b[i:i+4]) for i in range(0, len(b), 4))
row = "   %d: %s:%04X %s:0000 %s 00000000:00000000 00:00000000 00000000   101 0 1 1\n"
v4, v6 = (lambda a: word(socket.inet_pton(socket.AF_INET, a))), (lambda a: word(socket.inet_pton(socket.AF_INET6, a)))
with open(sys.argv[1] + "/tcp", "w") as f:
    f.write("  sl  local_address rem_address st\n")
    f.write(row % (0, v4("127.0.0.1"), 8705, v4("0.0.0.0"), "0A"))
    f.write(row % (1, v4("10.0.0.5"), 8705, v4("10.0.0.6"), "01"))
    f.write(row % (2, v4("0.0.0.0"), 4532, v4("0.0.0.0"), "0A"))
with open(sys.argv[1] + "/tcp6", "w") as f:
    f.write("  sl  local_address rem_address st\n")
    f.write(row % (0, v6("::1"), 4532, v6("::"), "0A"))
EOF
probe listens 8705 "$tmp/net"; is "127.0.0.1" "listens 8705"
probe listens 4532 "$tmp/net"; is "0.0.0.0${nl}::1" "listens 4532"
probe listens 40001 "$tmp/net"; is "" "listens 40001"
long="modulations_list:$(printf 'USB,%.0s' $(seq 50))LSB;"
probe greeting "$tci"; is "protocol:esdr,2.1;${nl}$long${nl}device:a;${nl}ready;" "greeting"
bad() { [ "$rc" -eq 1 ] && [ -s "$tmp/err" ] && ! grep -q Traceback "$tmp/err" || fail "$1: exit $rc: $said $(cat "$tmp/err")"; }
probe greeting "$tci"; bad "a greeting without ready;"
probe greeting "$tci"; bad "a server that is no WebSocket"
probe listens 1 "$tmp/none"; bad "no list of ports"
probe nonsense; bad "an unknown command"
probe page; bad "no path"
{ kill "$server"; wait "$server"; } 2>/dev/null; server=""
probe page /; bad "nobody answers"
ok "probe.py: station, page, post, listens and greeting against a small server of the test's own"
echo "all test tests passed"
