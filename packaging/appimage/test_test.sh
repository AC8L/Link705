#!/usr/bin/env bash
# Tests for test.sh, with a pretend docker that logs what it is given, and for
# the parts of test/ that need no container: the check for serial ports, what
# inside.sh and radio.sh do when that refuses, that radio.sh does nothing on a
# computer itself, and probe.py, which asks a small server of this test's own.
# The AppImage is never started here.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
finished=no server=""
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
clean_up() {
  code=$?
  [ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null
  chmod -R u+rwX "$tmp"
  rm -rf "${tmp:?}" "/tmp/.mount_x.$$" "/tmp/appimage_extracted_x.$$"
  [ "$finished" = yes ] || { [ "$code" -ne 0 ] || code=1; exit "$code"; }
}
trap clean_up EXIT

# The workflow and the frame's test take two words for a kind without a test.
words="not"" yet"
for f in test.sh test/inside.sh test/radio.sh test/no-serial.sh test/probe.py; do
  [ -f "$here/$f" ] || fail "packaging/appimage/$f is missing"
  if grep -qF "$words" "$here/$f"; then fail "$f says that there is no test"; fi
done
image_of() { bash "$repo/scripts/pinned-image.sh" "$1" "$here/images.conf" || fail "images.conf: $1"; }

# --- test.sh with a pretend docker ------------------------------------------

mkdir "$tmp/bin" "$tmp/dist"
export PRETEND="$tmp/pretend"
mkdir "$PRETEND"
# A container is named by its image and by whether it has /dev/fuse.
cat > "$tmp/bin/docker" <<'EOF'
#!/bin/bash
printf '%s\n' "${*//$'\n'/ }" >> "$PRETEND/log"
fails=$(cat "$PRETEND/fails")
case "$1" in
  run)
    kind=plain image=""
    for a; do case "$a" in --device=/dev/fuse) kind=fuse ;; *@sha256:*) image=$a ;; esac; done
    # The second one of an image with /dev/fuse is the radio's.
    [ "$kind" != fuse ] || [ "$(grep -c -- "^run .*--device=/dev/fuse .*$image" "$PRETEND/log")" -eq 1 ] || kind=radio
    echo "$kind-$image"
    # Made, and not started: it is there all the same.
    case "$fails" in "run $kind-$image") echo "docker: no" >&2; exit 125 ;; esac
    ;;
  exec)
    [ -z "$fails" ] || case "$*" in *${fails}*) echo "FAIL: a step" >&2; exit 1 ;; esac
    ;;
esac
EOF
# This computer as test.sh sees it.
cat > "$tmp/bin/uname" <<'EOF'
#!/bin/bash
case "$1" in -s) cat "$PRETEND/system" ;; -m) cat "$PRETEND/machine" ;; esac
EOF
chmod +x "$tmp/bin/docker" "$tmp/bin/uname"
echo Darwin > "$PRETEND/system"
echo arm64 > "$PRETEND/machine"
old=$PATH
export PATH="$tmp/bin:$PATH"
name=link705-1.5-beta4-linux-aarch64.AppImage
other=link705-1.5-beta4-linux-x86_64.AppImage
file="$tmp/dist/$name"
for f in "$name" "$other"; do echo "a pretend AppImage" > "$tmp/dist/$f"; done

# try FAILS ARG...: test.sh with a docker of which what has FAILS in it fails.
script="$here/test.sh"
try() {
  echo "$1" > "$PRETEND/fails"; shift
  : > "$PRETEND/log"
  rc=0
  "$BASH" "$script" "$@" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
}
# said LINE: docker was given that, once.
said() { [ "$(grep -cxF -- "$1" "$PRETEND/log")" -eq 1 ] || fail "docker was not given once: $1; but: $(cat "$PRETEND/log")"; }
# runs NAME...: the three containers of those systems and no others were
# started, tested and removed.
runs() {
  local n i a files
  files="-v $file:/file/$name:ro -v $here/test:/test:ro"
  for n; do
    i=$(image_of "$n")
    [ "$(grep -cxF -- "run -d --init --platform=linux/arm64 --device=/dev/fuse --cap-add=SYS_ADMIN --security-opt=apparmor=unconfined $files $i sleep infinity" "$PRETEND/log")" -eq 2 ] ||
      fail "$n: not two containers with /dev/fuse: $(cat "$PRETEND/log")"
    said "run -d --init --platform=linux/arm64 --tmpfs=/small:exec,size=30m,mode=1777 $files $i sleep infinity"
    a="--user=tester --workdir=/home/tester"
    said "exec $a fuse-$i bash /test/inside.sh /file/$name all mounted unpacked"
    said "exec fuse-$i bash /test/inside.sh /file/$name root mounted unpacked"
    said "exec $a fuse-$i bash /test/inside.sh /file/$name card mounted unpacked"
    said "exec $a plain-$i bash /test/inside.sh /file/$name all unpacked"
    said "exec $a plain-$i bash /test/inside.sh /file/$name full unpacked"
    said "exec radio-$i bash /test/radio.sh /file/$name mounted unpacked"
    [ "$(grep -c -- "^exec radio-" "$PRETEND/log")" -eq $((2 * $#)) ] || fail "$n: more is done in the radio's container: $(cat "$PRETEND/log")"
    for a in fuse plain radio; do said "rm -f -v $a-$i"; done
  done
  [ "$(grep -c '^run ' "$PRETEND/log")" -eq $((3 * $#)) ] || fail "other containers were started: $(cat "$PRETEND/log")"
}

try "" "$file"
[ "$rc" -eq 0 ] || fail "exit $rc: $(cat "$tmp/err")"
runs JAMMY BOOKWORM TRIXIE NOBLE
for n in JAMMY:libasound2 BOOKWORM:libasound2 TRIXIE:libasound2t64 NOBLE:libasound2t64; do
  i=$(image_of "${n%%:*}")
  grep -qE "^exec fuse-$i bash -c .* ${n#*:} fuse3 procps\$" "$PRETEND/log" && grep -qE "^exec plain-$i bash -c .* ${n#*:} procps\$" "$PRETEND/log" &&
    grep -qE "^exec radio-$i bash -c .* ${n#*:} fuse3 procps squashfs-tools\$" "$PRETEND/log" ||
    fail "${n%%:*}: its packages are others: $(cat "$PRETEND/log")"
done
# The card's marker comes after every other step.
grep -B1 "inside.sh /file/$name card" "$PRETEND/log" | grep -q '/usr/local/share/link705/version' || fail "no card's marker before its step"
grep -A1 "inside.sh /file/$name card" "$PRETEND/log" | grep -q '^exec fuse' && fail "steps run with a card's marker there"
try "" "$file" NOBLE
[ "$rc" -eq 0 ] || fail "NOBLE alone: exit $rc: $(cat "$tmp/err")"
runs NOBLE
(cd "$tmp/dist" && try "" "$name" TRIXIE && [ "$rc" -eq 0 ] && runs TRIXIE) || fail "a file named from its folder"
i=$(image_of JAMMY)
for what in "run fuse-$i" "run plain-$i" "fuse-$i bash -c" "plain-$i bash -c" "fuse-$i bash /test/inside.sh /file/$name all" \
  "fuse-$i bash /test/inside.sh /file/$name root" "fuse-$i bash /test/inside.sh /file/$name card" \
  "plain-$i bash /test/inside.sh /file/$name all" "plain-$i bash /test/inside.sh /file/$name full" \
  "run radio-$i" "radio-$i bash -c" "radio-$i bash /test/radio.sh"; do
  try "$what" "$file" JAMMY
  [ "$rc" -eq 1 ] || fail "'$what' fails: exit $rc"
  # In the order they are started: with /dev/fuse, without, the radio's.
  n=0
  grep '^run ' "$PRETEND/log" | while IFS= read -r line; do
    n=$((n + 1))
    case "$n" in 1) echo "rm -f -v fuse-$i" ;; 2) echo "rm -f -v plain-$i" ;; *) echo "rm -f -v radio-$i" ;; esac
  done > "$tmp/wanted"
  grep '^rm ' "$PRETEND/log" | diff "$tmp/wanted" - >&2 || fail "'$what' fails: not all containers and only those were removed"
done
if grep -qE '^(ps|container|system|stop|kill|rmi|image)( |$)' "$PRETEND/log"; then fail "docker was asked for more: $(cat "$PRETEND/log")"; fi
ok "each container runs its own image by digest and is removed, also after a failure"

for n in JAMMY TRIXIE NOBLE; do
  try "fuse-$(image_of $n) bash /test/inside.sh" "$file"
  [ "$rc" -eq 1 ] || fail "$n fails: exit $rc"
  for a in JAMMY BOOKWORM TRIXIE NOBLE; do
    grep -qF -- "fuse-$(image_of $a) bash /test/inside.sh /file/$name all" "$PRETEND/log" || fail "$n fails: $a was not run"
  done
  case "$(tail -n 1 "$tmp/err")" in *" $n") ;; *) fail "$n fails: the last line is: $(tail -n 1 "$tmp/err")" ;; esac
  for a in JAMMY BOOKWORM TRIXIE NOBLE; do
    [ "$a" = "$n" ] || case "$(tail -n 1 "$tmp/err")" in *"$a"*) fail "$n fails: $a, which passed, is named" ;; esac
  done
done
ok "one failed system: the others still run, exit 1, its name said"

# refused WHY ARG...: exit 2, a line, docker not run.
refused() {
  local why=$1; shift
  try "" "$@"
  [ "$rc" -eq 2 ] && [ "$(wc -l < "$tmp/err")" -eq 1 ] || fail "$why: exit $rc: $(cat "$tmp/err")"
  [ ! -s "$PRETEND/log" ] || fail "$why: docker was run: $(cat "$PRETEND/log")"
}
refused "no arguments"
refused "no file" "$tmp/dist/none-linux-aarch64.AppImage"
refused "a folder" "$tmp/dist"
refused "an unknown name" "$file" ALPINE
refused "an unknown name after a known one" "$file" TRIXIE SID
refused "another machine" "$tmp/dist/$other"
echo x > "$tmp/dist/other.AppImage"
refused "a name without a machine" "$tmp/dist/other.AppImage"
mkdir "$tmp/few"
for p in dirname basename cat; do ln -s "$(command -v $p)" "$tmp/few/$p"; done
ln -s "$BASH" "$tmp/few/bash"
cp "$tmp/bin/uname" "$tmp/few/uname"
rc=0
PATH="$tmp/few" "$BASH" "$script" "$file" > "$tmp/stdout" 2> "$tmp/err" || rc=$?
[ "$rc" -eq 2 ] && grep -qi docker "$tmp/err" || fail "no docker: exit $rc: $(cat "$tmp/err")"
ok "no file, an unknown name, a file for another machine: exit 2, docker not run"

# --- on this computer itself ------------------------------------------------

# A copy of test.sh beside an inside.sh that only logs, with a list of the
# listening ports of this test's own.
copy="$tmp/copy/packaging/appimage"
mkdir -p "$copy/test" "$tmp/copy/scripts" "$PRETEND/net"
cp "$repo/scripts/pinned-image.sh" "$tmp/copy/scripts/"
cp "$here/images.conf" "$copy/"
echo 'echo "$*" >> "$PRETEND/here"; exit "$(cat "$PRETEND/here-exit")"' > "$copy/test/inside.sh"
script="$copy/test.sh"
# listener FILE ADDRESS PORT [STATE]: a line of /proc/net/tcp or tcp6. 0A is a
# listener, 01 a connection.
listener() { printf '   0: %s:%04X 00000000:1F90 %s 00000000:00000000 00:00000000 00000000  1000 0 1 1\n' "$2" "$3" "${4:-0A}" >> "$PRETEND/net/$1"; }
for p in ldconfig fusermount3 pgrep flock timeout; do
  printf '#!/bin/bash\n[ %s != ldconfig ] || cat "$PRETEND/libraries"\n' "$p" > "$tmp/bin/$p"
  chmod +x "$tmp/bin/$p"
done
printf '#!/bin/bash\n[ "$1" = -u ] && cat "$PRETEND/user"\n' > "$tmp/bin/id"
chmod +x "$tmp/bin/id"
: > "$PRETEND/fuse"
# computer SYSTEM USER LIBRARY EXIT: nothing of Link705's ports is taken there.
computer() {
  echo "$1" > "$PRETEND/system"; echo "$2" > "$PRETEND/user"; echo "	$3 (libc6) => /lib/$3" > "$PRETEND/libraries"
  echo "$4" > "$PRETEND/here-exit"
  sed -e "s#\[ -c /dev/fuse \]#[ -e $PRETEND/fuse ]#" -e "s#/proc/net/#$PRETEND/net/#g" "$here/test.sh" > "$script"
  for p in tcp tcp6; do echo "  sl  local_address rem_address   st" > "$PRETEND/net/$p"; done
  # Another program's, a connection of one of the ports, and one to it.
  listener tcp 0100007F 631; listener tcp 0100007F 4532 01; listener tcp 0100007F 50000 01
  rm -f "$PRETEND/here"
}
computer Linux 1000 libasound.so.2 0
try "" "$file"
[ "$rc" -eq 0 ] && [ "$(cat "$PRETEND/here")" = "$file here mounted unpacked" ] || fail "on this computer: exit $rc: $(cat "$PRETEND/here" "$tmp/stdout" "$tmp/err")"
computer Linux 1000 libasound.so.2 1
try "" "$file"
[ "$rc" -eq 1 ] && [ "$(tail -n 1 "$tmp/err" | sed 's/.*: *//')" = "this computer" ] || fail "it fails on this computer: exit $rc: $(cat "$tmp/err")"
computer Linux 1000 libasound.so.2 0
try "" "$file" NOBLE
[ "$rc" -eq 0 ] && [ ! -e "$PRETEND/here" ] || fail "a name given, and it runs on this computer too"
# skipped WHAT: it says what is missing, and passes by the containers.
skipped() {
  try "" "$file"
  [ "$rc" -eq 0 ] && [ ! -e "$PRETEND/here" ] && grep '^== this computer' "$tmp/stdout" | grep -qF "$1" || fail "$1: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
}
computer Darwin 1000 libasound.so.2 0; skipped Linux
computer Linux 0 libasound.so.2 0; skipped root
computer Linux 1000 libother.so.2 0; skipped libasound.so.2
for n in 8705 40001 4532 8273 8300 8085; do
  computer Linux 1000 libasound.so.2 0; listener tcp 0100007F $n; skipped "port $n is taken"
done
computer Linux 1000 libasound.so.2 0; listener tcp 0500000A 4532; skipped "port 4532 is taken"
computer Linux 1000 libasound.so.2 0; listener tcp6 00000000000000000000000001000000 8300; skipped "port 8300 is taken"
computer Linux 1000 libasound.so.2 0; rm "$PRETEND/net/tcp"; skipped "which ports are taken cannot be seen"
computer Linux 1000 libasound.so.2 0; rm "$PRETEND/net/tcp6"
try "" "$file"; [ "$rc" -eq 0 ] && [ -e "$PRETEND/here" ] || fail "a computer without IPv6: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
if grep -v '^ *#' "$here/test.sh" | grep -q /dev/tcp; then fail "test.sh connects to a port of this computer"; fi
computer Linux 1000 libasound.so.2 0
rm "$PRETEND/fuse"; skipped /dev/fuse
: > "$PRETEND/fuse"
export PATH="$old"
ok "on this computer itself: only on Linux, as a user, with what it needs and its ports free, without a connection to any; else it says what is missing"

# --- the steps --------------------------------------------------------------

steps="$here/test/inside.sh"
cat > "$tmp/wanted" <<'EOF'
no serial port
it is an AppImage
the programs run
serve
everything off
a second start
TCI on without a radio
stop
a hostile shell
the mode is kept
killed
killed with its station
the runtime killed
ended while it unpacks
a hung station
a taken port
nothing else written
refused as root
refused on a card
no room to unpack
EOF
sed -n 's/^ *passed "\(.*\)"$/\1/p' "$steps" | diff "$tmp/wanted" - >&2 || fail "the steps differ (< wanted, > inside.sh)"
commit=$(sed -n 's#^appimage-runtime .*/\([0-9a-f]\{40\}\)\.tar\.gz .*#\1#p' "$here/sources.conf")
[ ${#commit} -eq 40 ] && grep -qF "$commit" "$steps" || fail "inside.sh looks for another runtime than sources.conf has: $commit"
ok "inside.sh has every step of the list"

radio="$here/test/radio.sh"
cat > "$tmp/wanted" <<'EOF'
no serial port
radio saved through the page
TCI answers
off
stop while TCI is on
the window killed
the terminal closed
started again at once after the kill
everything signalled at once: TERM
everything signalled at once: HUP
everything signalled at once: INT
EOF
sed -n 's/^ *passed "\(.*\)"$/\1/p' "$radio" > "$tmp/found"
head -n 11 "$tmp/found" | diff "$tmp/wanted" - >&2 || fail "the steps differ (< wanted, > radio.sh)"
[ "$(wc -l < "$tmp/found")" -eq 12 ] && tail -n 1 "$tmp/found" | grep -q '^Varanny' || fail "radio.sh does not end with Varanny's step"

(cd "$here" && find . -path ./test -prune -o -type f ! -name '*_test.sh' -exec grep -liE '/test-root|pretend[ _-]radio' {} +) > "$tmp/found"
[ ! -s "$tmp/found" ] || fail "outside test/ a pretend radio is spoken of in: $(cat "$tmp/found")"
ok "nothing in packaging/appimage outside test/ speaks of /test-root or a pretend radio"

# The AppImage is started in two functions, the services are switched on in
# one, and each looks for a port first.
[ "$(grep -v '^ *#' "$steps" | grep -c '"\$app" \$opt')" -eq 2 ] || fail "the file is not started in start and run alone"
grep -v '^ *#' "$steps" | grep '"\$app"' | grep -v '"\$app" \$opt' | grep -vE '^cp "\$file" "\$app" |od -An .* "\$app" \|' > "$tmp/found"
[ ! -s "$tmp/found" ] || fail "the file is used elsewhere too: $(cat "$tmp/found")"
[ "$(grep -c 'probe post' "$steps")" -eq 2 ] || fail "inside.sh sends a form in another place than turn_on and turn_off"
grep -A2 '^turn_off()' "$steps" | grep -q 'mode=standby' || fail "turn_off does not send standby"

# inside.sh is run for real as far as the check, beside a no-serial.sh of this
# test's own, with programs that only log, and a file that logs its start.
mkdir "$tmp/steps" "$tmp/loggers"
log="$tmp/steps/log"
for p in cat dirname mktemp rm; do ln -s "$(command -v $p)" "$tmp/loggers/$p" || fail "setup: $p"; done
ln -s "$BASH" "$tmp/loggers/bash"
for p in cp mv ln mkdir chmod touch find ps pgrep id od tr sed grep ls sleep timeout flock python3 tail; do
  printf '#!%s\necho "%s $*" >> "%s"\nexit 1\n' "$BASH" "$p" "$log" > "$tmp/loggers/$p"
  chmod +x "$tmp/loggers/$p"
done
printf '#!%s\necho "started $*" >> "%s"\n' "$BASH" "$log" > "$tmp/steps/$name"
chmod +x "$tmp/steps/$name"
cp "$steps" "$tmp/steps/inside.sh"
# refusing_after N: a no-serial.sh that finds a port at each time after the Nth.
refusing_after() {
  : > "$log"; : > "$tmp/steps/asked"
  cat > "$tmp/steps/no-serial.sh" <<EOF
echo x >> "$tmp/steps/asked"
n=0; while read -r _; do n=\$((n + 1)); done < "$tmp/steps/asked"
[ "\$n" -le $1 ] || { echo "FAIL: a port" >&2; exit 1; }
EOF
}
for what in all here root card full; do
  refusing_after 0
  rc=0; PATH="$tmp/loggers" "$BASH" "$tmp/steps/inside.sh" "$tmp/steps/$name" $what mounted unpacked > "$tmp/stdout" 2>&1 || rc=$?
  [ ! -s "$log" ] || fail "$what goes on, or begins, with a serial port there: $(head -n 3 "$log")"
  [ "$rc" -eq 1 ] && [ "$(cat "$tmp/stdout")" = "FAIL: a port" ] || fail "$what with a serial port there: exit $rc: $(cat "$tmp/stdout")"
done
# The same with a check that passes: the pretend programs would have been seen.
refusing_after 99
PATH="$tmp/loggers" "$BASH" "$tmp/steps/inside.sh" "$tmp/steps/$name" all unpacked > "$tmp/stdout" 2>&1
[ -s "$log" ] || fail "setup: without a port nothing is run either: $(cat "$tmp/stdout")"

# radio.sh on this computer itself, which is no container of test.sh: nothing.
cp "$radio" "$tmp/steps/radio.sh"
refusing_after 99
rc=0; PATH="$tmp/loggers" "$BASH" "$tmp/steps/radio.sh" "$tmp/steps/$name" mounted unpacked > "$tmp/stdout" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && [ "$(wc -l < "$tmp/stdout")" -eq 1 ] && grep -q '^FAIL: .*never on a computer itself$' "$tmp/stdout" || fail "radio.sh on a computer itself: exit $rc: $(cat "$tmp/stdout")"
[ ! -s "$log" ] && [ ! -s "$tmp/steps/asked" ] || fail "radio.sh on a computer itself does something: $(cat "$log")"
ok "radio.sh refuses to run on a computer itself, says so, and does nothing"

# As in its container, first with a port there, then without. Without one it
# ends at the first of the pretend programs that fails.
sed 's/^in_test_container() .*/in_test_container() { true; }/' "$radio" > "$tmp/steps/radio.sh"
grep -qx 'in_test_container() { true; }' "$tmp/steps/radio.sh" || fail "setup: radio.sh does not ask for its container"
refusing_after 0
rc=0; PATH="$tmp/loggers" "$BASH" "$tmp/steps/radio.sh" "$tmp/steps/$name" mounted unpacked > "$tmp/stdout" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && [ "$(cat "$tmp/stdout")" = "FAIL: a port" ] || fail "radio.sh with a serial port there: exit $rc: $(cat "$tmp/stdout")"
[ ! -s "$log" ] || fail "radio.sh goes on, or begins, with a serial port there: $(head -n 3 "$log")"
refusing_after 99
rc=0; PATH="$tmp/loggers" "$BASH" "$tmp/steps/radio.sh" "$tmp/steps/$name" mounted unpacked > "$tmp/stdout" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && [ -s "$log" ] || fail "setup: without a port radio.sh does nothing either: exit $rc: $(cat "$tmp/stdout")"
[ "$(head -n 1 "$tmp/stdout")" = "A changed test copy of the AppImage is tested, not the file itself: lib/radio-config and lib/hamlib/rigctl are replaced" ] ||
  fail "radio.sh says first: $(head -n 1 "$tmp/stdout")"
ok "radio.sh has every step of the list and says first that it tests a changed copy"
# The file is started in three places, a service switched on in one, and each
# looks at the ports first.
[ "$(grep -v '^ *#' "$radio" | grep -c '"$app" $opt')" -eq 3 ] && [ "$(grep -B3 '"$app" $opt' "$radio" | grep -c '^  safe$')" -eq 3 ] ||
  fail "radio.sh starts the file without a look at the ports"
[ "$(grep -c 'mode=' "$radio")" -eq 2 ] && grep -q '^turn_on() { safe; form ' "$radio" || fail "radio.sh switches a service on without a look at the ports"
ok "beside a serial port radio.sh does nothing, and it looks for one before each start"

# With the real programs, up to the first look at the file, which is no AppImage.
refusing_after 99
rc=0; "$BASH" "$tmp/steps/inside.sh" "$tmp/steps/$name" here unpacked > "$tmp/stdout" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && grep -q '^FAIL: it has not the mark' "$tmp/stdout" && [ ! -s "$log" ] || fail "a step that fails: exit $rc: $(cat "$tmp/stdout" "$log")"

# The folders of another AppImage, which is opened while the steps run on a
# computer that others use too. First in a run that then fails: the file has
# the mark of an AppImage and is one line for a shell. The pretend timeout
# gives it to bash by name: no system starts a file without a "#!" line, and
# not every sh reads one with the mark's control character as a script instead.
foreign="/tmp/.mount_x.$$ /tmp/appimage_extracted_x.$$"
planted() {
  local f
  for f in $foreign; do [ "$(cat "$f/file" 2>/dev/null)" = theirs ] || return 1; done
}
{ printf ': 123456AI\002\n'
  echo "for f in $foreign; do mkdir -p \$f; echo theirs > \$f/file; done; echo x >> $tmp/steps/planted"; } > "$tmp/steps/$name.sh"
printf '#!/bin/sh\nshift\nexec "%s" "$@"\n' "$BASH" > "$tmp/steps/timeout"
chmod +x "$tmp/steps/$name.sh" "$tmp/steps/timeout"
rc=0; PATH="$tmp/steps:$PATH" "$BASH" "$tmp/steps/inside.sh" "$tmp/steps/$name.sh" here unpacked > "$tmp/stdout" 2>&1 || rc=$?
[ "$rc" -eq 1 ] && [ -s "$tmp/steps/planted" ] && grep -q '^FAIL: --appimage-version' "$tmp/stdout" || fail "setup: exit $rc: $(cat "$tmp/stdout")"
planted || fail "steps that fail on this computer take another AppImage's folders away"
# Then in one that goes on: they are not counted, and the test's own are.
rm -rf $foreign
{
  sed '/^# --- the steps ---/,$d' "$tmp/steps/inside.sh"
  echo 'closed() { true; }'
  echo "for f in $foreign; do mkdir \$f; echo theirs > \$f/file; done"
  echo 'how=setup; mine=${TMPDIR:-/tmp}/appimage_extracted_mine; cleared 1; echo cleared'
  echo 'mkdir "$mine"; tree=$mine'
  sed -n 's/^ *\(only_ours() .*\)/\1/p' "$tmp/steps/inside.sh"
  echo 'within 1 only_ours || fail "others are counted: $(trees)"; echo ours'
  echo 'if (cleared 1) 2>/dev/null; then fail "its own folder is not counted"; fi; finished=yes'
} > "$tmp/steps/goes-on.sh"
rc=0; "$BASH" "$tmp/steps/goes-on.sh" "$tmp/steps/$name.sh" here unpacked > "$tmp/stdout" 2>&1 || rc=$?
[ "$rc" -eq 0 ] && grep -qx cleared "$tmp/stdout" && grep -qx ours "$tmp/stdout" || fail "another AppImage's folders fail a step: exit $rc: $(cat "$tmp/stdout")"
planted || fail "steps that go on take another AppImage's folders away"
rm -rf $foreign
ok "on a computer that others use too, another AppImage's folders stay and fail no step"

# function_of NAME: the text of one of its functions.
function_of() { sed -n -e "/^$1() {.*}\$/{p;q;}" -e "/^$1() {/,/^}/p" "$steps"; }
# asks_each_time FUNCTION ARG... : with a port the second time it ends the
# steps, and has done its work once.
asks_each_time() {
  local f=$1
  refusing_after 1
  {
    echo "here=$tmp/steps work=$tmp/steps app=$tmp/steps/$name opt="
    echo 'fail() { echo "FAIL: $1"; exit 1; }'
    echo 'timeout() { shift; "$@"; }'
    echo 'probe() { echo "$*" >> "$here/log"; echo 200; }'
    for g in no_serial start run turn_on; do function_of $g; done
    echo "$*; wait; $*; wait; echo 'went on'"
  } > "$tmp/steps/twice"
  rc=0; "$BASH" "$tmp/steps/twice" > "$tmp/stdout" 2>&1 || rc=$?
  [ "$(wc -l < "$log")" -eq 1 ] || fail "$f with a port the second time did: $(cat "$log")"
  [ "$rc" -eq 1 ] && [ "$(cat "$tmp/stdout")" = "FAIL: a port" ] || fail "$f with a port the second time: exit $rc: $(cat "$tmp/stdout")"
}
asks_each_time turn_on tci
[ "$(cat "$log")" = "post /mode mode=tci" ] || fail "turn_on sent: $(cat "$log")"
asks_each_time start serve
[ "$(cat "$log")" = "started serve" ] || fail "start did: $(cat "$log")"
asks_each_time run stop
[ "$(cat "$log")" = "started stop" ] || fail "run did: $(cat "$log")"

bare="$tmp/dev"
mkdir "$bare"
: > "$bare/ttyS0"
serial() { rc=0; bash "$here/test/no-serial.sh" "$bare" > "$tmp/stdout" 2>&1 || rc=$?; }
serial; [ "$rc" -eq 0 ] || fail "a computer without a radio's port: $(cat "$tmp/stdout")"
for p in serial serial/by-id/x serial/by-path/x ttySC0 ttySC1 ttyUSB0 ttyACM3; do
  mkdir -p "$bare/$p"
  serial
  [ "$rc" -eq 1 ] && [ "$(wc -l < "$tmp/stdout")" -eq 1 ] && grep -qF "$bare/${p%%/*}" "$tmp/stdout" || fail "$p: exit $rc: $(cat "$tmp/stdout")"
  rm -rf "${bare:?}/${p%%/*}"
done
ln -s nowhere "$bare/ttyUSB1"
serial; [ "$rc" -eq 1 ] || fail "a link that leads nowhere counts as no port"
: > "$tmp/no-folder"
for bare in "$tmp/none" "$tmp/no-folder"; do
  serial; [ "$rc" -eq 1 ] && grep -qF "$bare" "$tmp/stdout" || fail "$bare cannot be looked through: exit $rc: $(cat "$tmp/stdout")"
done
bare="$tmp/closed"
mkdir "$bare"; chmod 000 "$bare"
# Root reads it all the same.
if [ ! -r "$bare" ]; then serial; [ "$rc" -eq 1 ] || fail "an unreadable folder counts as no port"; fi
chmod 700 "$bare"
ok "a serial port of a radio stops the steps before the file is started, and before each later start"

# A question that was not answered is not a closed port.
for how in 'true:closed' 'echo 0.0.0.0:open' 'return 1:FAIL'; do
  { echo 'fail() { echo FAIL; exit 1; }'; echo "probe() { ${how%:*}; }"; function_of closed
    echo 'if closed 1; then echo closed; else echo open; fi'; } > "$tmp/steps/port"
  said=$("$BASH" "$tmp/steps/port" 2>&1)
  [ "$said" = "${how##*:}" ] || fail "closed, with a probe that does '${how%:*}', says $said"
done
ok "a port counts as closed only when the question was answered"

# --- probe.py ---------------------------------------------------------------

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
    greet(conn, how)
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
kill "$server"; wait "$server" 2>/dev/null; server=""
probe page /; bad "nobody answers"
ok "probe.py against a small server of the test's own"
finished=yes
echo "all test tests passed"
