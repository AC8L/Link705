#!/usr/bin/env bash
# Tests for the part of install.sh that builds Hamlib, XARA, Varanny,
# TCIBridge and the second Hamlib (of Hamlib Streaming) on the Pi: only one run
# at a time; nothing installed and no swap file when all five are up to date;
# the free space asked for before anything is installed; the jobs and the swap file for a machine's memory, and that the
# swap file is always overwritten and taken away, also when nobody reads the
# output any more; a build that fails stops the installer.
# install.sh itself is never run (it needs a Pi and root): the lines between
# its two "outside programs" marks, which only define functions, are taken out
# and run here with fakes for the package tools, the swap tools and df, and
# stand-ins for the build scripts. Every case has a directory of its own
# ($CASE).
set -u
# A caller that ignores SIGPIPE (GitHub's runner does) hands that on to every
# child, and a shell cannot put back a signal that was ignored when it
# started. The cases below take a reader away and expect what a terminal
# gives, a writer ended by SIGPIPE, so the script starts again with SIGPIPE as
# it is by default.
[ -n "${LINK705_TEST_SIGPIPE-}" ] || LINK705_TEST_SIGPIPE=1 exec perl -e '$SIG{PIPE} = "DEFAULT"; exec @ARGV or die "exec: $!\n"' "$BASH" "$0" ${1+"$@"}
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
installer="$here/../install.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

bash -n "$installer" || fail "install.sh has a syntax error"
sed -n '/^# >>> outside programs/,/^# <<< outside programs/p' "$installer" > "$tmp/part.sh"
grep -q '^build_programs()' "$tmp/part.sh" || fail "install.sh has no part that builds the outside programs"
! grep -n -i -E 'releases/download|fetch-release|SHA256SUMS|not downloaded' "$installer" || fail "install.sh still speaks of a published program"
ok "install.sh downloads no published Hamlib, XARA, Varanny or TCIBridge"
finish=$(sed -n '/^finish() {/,/^}/p' "$installer")
order=$(printf '%s\n' "$finish" | grep -o -E 'drop_swap|card_close' | tr '\n' ' ')
[ "$order" = 'drop_swap card_close ' ] || fail "finish does not drop the swap file before the card is closed: $order"
ok "the installer's end, after a failure or a signal too, takes the swap file away before the card is made read-only"

mkdir -p "$tmp/bin"
fake() { cat > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
fake nproc <<'EOT'
#!/bin/sh
echo 4
EOT
fake df <<'EOT'
#!/bin/sh
printf 'Filesystem 1048576-blocks Used Available Capacity Mounted on\n/dev/root 7000 1 %s 1%% /\n' "$(cat "$CASE/free")"
EOT
fake dpkg-query <<'EOT'
#!/bin/sh
for p; do :; done
grep -q -x -- "$p" "$CASE/installed" && printf 'install ok installed'
EOT
fake apt-get <<'EOT'
#!/bin/sh
echo "apt-get $*" >> "$CASE/calls"
[ ! -e "$CASE/apt-fails" ]
EOT
fake fallocate <<'EOT'
#!/bin/sh
echo "fallocate $*" >> "$CASE/calls"
for f; do :; done; yes secret | head -c 2097152 > "$f"
EOT
fake mkswap <<'EOT'
#!/bin/sh
echo "mkswap $*" >> "$CASE/calls"
EOT
fake swapon <<'EOT'
#!/bin/sh
echo "swapon $*" >> "$CASE/calls"
[ ! -e "$CASE/swapon-fails" ] || exit 1
echo "$1 file 1 0 -2" >> "$CASE/swaps"
EOT
fake swapoff <<'EOT'
#!/bin/sh
echo "swapoff $*" >> "$CASE/calls"
[ ! -e "$CASE/swapoff-fails" ] || exit 1
echo header > "$CASE/swaps"
EOT
# dd overwrites for real; sync tells what is left in the swap file by then.
fake dd <<'EOT'
#!/bin/sh
echo "dd $*" >> "$CASE/calls"
[ ! -e "$CASE/signal-dd" ] || kill -s "$(cat "$CASE/signal-dd")" "$PPID"
[ ! -e "$CASE/dd-fails" ] || exit 1
exec /bin/dd "$@"
EOT
fake sync <<'EOT'
#!/bin/sh
[ -e "$CASE/cache/swap" ] || { echo sync >> "$CASE/calls"; exit 0; }
echo "sync size=$(($(wc -c < "$CASE/cache/swap"))) left=$(($(tr -d '\000' < "$CASE/cache/swap" | wc -c)))" >> "$CASE/calls"
EOT
fake flock <<'EOT'
#!/bin/sh
echo "flock $*" >> "$CASE/calls"
[ ! -e "$CASE/locked" ]
EOT
fake findmnt <<'EOT'
#!/bin/sh
echo rw
EOT
fake mount <<'EOT'
#!/bin/sh
echo "mount $*" >> "$CASE/calls"
[ ! -e "$CASE/mount-fails" ] || { echo "mount: / is busy"; exit 1; }
EOT
fake rm <<'EOT'
#!/bin/sh
[ ! -e "$CASE/rm-fails" ] || [ "$*" != "-rf $CASE/cache/work" ] || { echo "rm: cannot remove" >&2; exit 1; }
exec /bin/rm "$@"
EOT
export PATH="$tmp/bin:$PATH"

# script <name> <file...>: a stand-in for a build script. --check answers by
# $CASE/current-<name>; --native records its surroundings and leaves the files.
script() {
  local n=$1; shift
  cat > "$CASE/src/scripts/build-$n.sh" <<EOT
if [ "\$1" = --check ]; then [ -e "\$CASE/current-$n" ] && exit 0; exit 3; fi
echo "build-$n \$* jobs=\$BUILD_JOBS tmpdir=\$TMPDIR go=\$GO gocache=\$GOCACHE there=\$([ -d "\$TMPDIR" ] && echo yes) swap=\$(grep -c "\$CASE/cache/swap" "\$CASE/swaps")" >> "\$CASE/calls"
if [ -e "\$CASE/reader-goes-$n" ]; then
  # At most 10 seconds: a reader that does not go fails the case, and no run
  # waits for it for ever.
  kill -s PIPE "\$(cat "\$CASE/reader")"; n=0
  while kill -0 "\$(cat "\$CASE/reader")" 2>/dev/null && [ "\$n" -lt 200 ]; do sleep 0.05; n=\$((n+1)); done
fi
[ ! -e "\$CASE/signal-$n" ] || kill -s "\$(cat "\$CASE/signal-$n")" "\$PPID"
[ ! -e "\$CASE/fails-$n" ] || exit 1
echo left > "\$TMPDIR/left-$n"
mkdir -p "\$2"; for f in $*; do echo "$n" > "\$2/\$f"; done
EOT
}
memory() { printf 'MemTotal: %s kB\nMemFree: 1 kB\nSwapTotal: %s kB\n' $(($1 * 1024)) $(($2 * 1024)) > "$CASE/meminfo"; }
# new: a new case, a first run on a Pi Zero 2 W with the pinned Go.
new() {
  CASE=$(mktemp -d "$tmp/case.XXXXXX"); export CASE
  mkdir -p "$CASE/src/scripts" "$CASE/cache/work/bin"
  script hamlib rigctl rigctld models.txt COPYING COPYING.LIB
  script xara xara; script varanny varanny; script tcibridge tci-bridge
  # The second Hamlib is build-hamlib.sh --stream: a stand-in of its own.
  script hamlib-stream rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION
  { echo '[ "$1" != --stream ] || { shift; exec bash "$CASE/src/scripts/build-hamlib-stream.sh" "$@"; }'
    cat "$CASE/src/scripts/build-hamlib.sh"; } > "$CASE/both" && mv "$CASE/both" "$CASE/src/scripts/build-hamlib.sh"
  gone="swapoff $CASE/cache/swap
dd if=/dev/zero of=$CASE/cache/swap bs=1048576 count=2 conv=notrunc
sync size=2097152 left=0"
  the_go=/some/go
  echo header > "$CASE/swaps"; : > "$CASE/installed"; : > "$CASE/calls"; echo 9000 > "$CASE/free"
  memory 416 0
}
# go_on [real]: plan_programs, then build_programs, as install.sh calls them,
# with its end (drop_swap in finish), or with its real lock, finish and traps.
# go_on card: the real end too, on a card this run holds writable (with the
# card's own card-lib.sh), and stdout and stderr are one pipe, whose reader a
# build can end ($CASE/reader-goes-<name>).
go_on() {
  cat > "$CASE/drive.sh" <<EOT
set -euo pipefail
die() { echo "install: \$1" >&2; exit 1; }
say() { echo "== \$*"; }
src="$CASE/src" cache="$CASE/cache" work="$CASE/cache/work" go="$the_go" held=no lock="$CASE/lock"
meminfo="$CASE/meminfo" swaps="$CASE/swaps" swap="$CASE/cache/swap"
. "$tmp/part.sh"
$(if [ "${1-}" = card ]; then
  echo "LINK705_RUN='$CASE/run'; . '$here/../deploy/helpers/card-lib.sh'; held=yes _card_held=1"
fi
if [ -n "${1-}" ]; then echo take_lock; printf '%s\n' "$finish"; grep '^trap ' "$installer"; else echo "trap 'drop_swap || true' EXIT"; fi)
plan_programs
go=/some/go
echo "planned" >> "$CASE/calls"
build_programs
EOT
  if [ "${1-}" = card ]; then
    mkdir "$CASE/run"; echo 1 > "$CASE/run/card.users"; echo ro > "$CASE/run/card.was"
    bash "$CASE/drive.sh" 2>&1 | sh -c 'echo $$ > "$CASE/reader"; exec cat > "$CASE/stdout"' 2>/dev/null
    rc=${PIPESTATUS[0]}
    return
  fi
  bash "$CASE/drive.sh" > "$CASE/stdout" 2> "$CASE/err"; rc=$?
}
calls() { tr '\n' '|' < "$CASE/calls"; }
no_swap() { [ ! -e "$CASE/cache/swap" ] && ! grep -q "$CASE/cache/swap" "$CASE/swaps"; }

new; go_on
[ "$rc" -eq 0 ] || fail "first run: exit $rc: $(cat "$CASE/err")"
tools='build-essential cmake git ca-certificates autoconf automake libtool pkg-config patch rustc cargo libasound2-dev libavahi-client-dev xz-utils'
e="jobs=1 tmpdir=$CASE/cache/work/tmp go=/some/go gocache=$CASE/cache/go-build there=yes swap=1"
want="planned
apt-get update -qq
apt-get install -y -qq --no-install-recommends $tools
apt-get clean
fallocate -l 1024M $CASE/cache/swap
mkswap $CASE/cache/swap
swapon $CASE/cache/swap
build-hamlib --native $CASE/cache/programs/hamlib-arm64 $e
build-xara --native $CASE/cache/programs/bin $e
build-varanny --native $CASE/cache/programs/bin $e
build-tcibridge --native $CASE/cache/programs/bin $e
build-hamlib-stream --native $CASE/cache/programs/hamlib-stream-arm64 $e
$gone"
[ "$(cat "$CASE/calls")" = "$want" ] || fail "first run on 416 MB: $(cat "$CASE/calls")"
no_swap || fail "the swap file was left"
for f in hamlib-arm64/rigctl hamlib-arm64/rigctld hamlib-arm64/models.txt hamlib-arm64/COPYING hamlib-arm64/COPYING.LIB bin/xara bin/varanny bin/tci-bridge \
  hamlib-stream-arm64/rigctld hamlib-stream-arm64/COPYING hamlib-stream-arm64/COPYING.LIB hamlib-stream-arm64/AVAHI-COPYRIGHT hamlib-stream-arm64/AVAHI-VERSION; do
  [ -f "$CASE/cache/work/$f" ] && [ -f "$CASE/cache/programs/$f" ] || fail "$f is not kept, or not where stage-card.sh looks"
done
[ -z "$(ls -A "$CASE/cache/work/tmp" 2>/dev/null)" ] || fail "the builds' temporary directory was not emptied"
grep -q 'stay installed' "$CASE/stdout" && grep -q 'long on a Pi Zero 2 W' "$CASE/stdout" || fail "first run says: $(cat "$CASE/stdout")"
[ "$(grep -E '^(==|Building|Over)' "$CASE/stdout" | tail -n 6)" = "Building Hamlib (1 of 5). Nothing more is printed until it is done.
Building XARA (2 of 5).
Building Varanny (3 of 5). Nothing more is printed until it is done.
Building TCIBridge (4 of 5). Nothing more is printed until it is done.
Building the Hamlib of Hamlib Streaming (Experimental) (5 of 5). Nothing more is printed until it is done.
Overwriting and removing the swap file." ] || fail "the steps are not said: $(cat "$CASE/stdout")"
ok "416 MB: the tools, a 1 GB swap file, the five builds with one job on the card's disk, the swap file overwritten, synced and removed, each step said"

new; for n in hamlib xara varanny tcibridge hamlib-stream; do : > "$CASE/current-$n"; done; echo 5 > "$CASE/free"
mkdir -p "$CASE/cache/programs/hamlib-arm64" "$CASE/cache/programs/hamlib-stream-arm64" "$CASE/cache/programs/bin"
for f in rigctl rigctld models.txt COPYING COPYING.LIB; do echo kept > "$CASE/cache/programs/hamlib-arm64/$f"; done
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do echo kept > "$CASE/cache/programs/hamlib-stream-arm64/$f"; done
for f in xara varanny tci-bridge; do echo kept > "$CASE/cache/programs/bin/$f"; done
go_on
[ "$rc" -eq 0 ] && [ "$(cat "$CASE/calls")" = planned ] || fail "all up to date: exit $rc: $(calls) $(cat "$CASE/err")"
[ "$(cat "$CASE/cache/work/bin/varanny" "$CASE/cache/work/bin/xara" "$CASE/cache/work/bin/tci-bridge" "$CASE/cache/work/hamlib-arm64/rigctld" "$CASE/cache/work/hamlib-stream-arm64/rigctld" | tr '\n' ' ')" = 'kept kept kept kept kept ' ] || fail "the kept programs are not staged"
ok "a run with all five up to date installs, builds and asks for nothing, and takes the kept programs"
rm "$CASE/current-hamlib-stream"; echo 9000 > "$CASE/free"; : > "$CASE/calls"; go_on
[ "$rc" -eq 0 ] && [ "$(grep -o '^build-[a-z-]*' "$CASE/calls")" = build-hamlib-stream ] || fail "only the second Hamlib to be built: exit $rc: $(calls)"
ok "a card that has the other four from an earlier run builds only the second Hamlib"
# A card from before TCIBridge was built here: it has the other four and their
# tools, and not CMake.
rm "$CASE/current-tcibridge" "$CASE/cache/programs/bin/tci-bridge"; : > "$CASE/current-hamlib-stream"; : > "$CASE/calls"
printf '%s\n' $tools | grep -v -x cmake > "$CASE/installed"
go_on
[ "$rc" -eq 0 ] && [ "$(grep -o '^build-[a-z-]*' "$CASE/calls")" = build-tcibridge ] || fail "only TCIBridge to be built: exit $rc: $(calls)"
[ "$(grep '^apt-get install' "$CASE/calls")" = 'apt-get install -y -qq --no-install-recommends cmake' ] || fail "only CMake to be installed: $(calls)"
[ -f "$CASE/cache/work/bin/tci-bridge" ] && grep -q '^Building TCIBridge (1 of 1)\.' "$CASE/stdout" || fail "TCIBridge built alone is not staged or said: $(cat "$CASE/stdout")"
ok "a card that lacks only TCIBridge installs CMake and builds only that"

# Memory: jobs and swap.
for c in '416 416 1 1' '905 0 2 1' '905 1200 2 0' '1850 0 4 1' '3800 0 4 0' '7900 200 4 0'; do
  read -r m s jobs swapped <<< "$c"
  new; memory "$m" "$s"; go_on
  [ "$rc" -eq 0 ] || fail "$m MB: exit $rc: $(cat "$CASE/err")"
  [ "$(grep -c "^build-.* jobs=$jobs .* swap=$swapped\$" "$CASE/calls")" -eq 5 ] || fail "$m MB and $s MB swap: $(calls)"
  no_swap || fail "$m MB: the swap file was left"
done
ok "one job for each 450 MB of memory, at most one a processor; a swap file only when memory and swap are under 2 GB"

# Space: 1100 MB, 1100 more with the swap file, 1200 for the tools, 400 for Go.
for c in '416 no no 3800' '416 no yes 3400' '3800 no no 2700' '416 yes yes 2200' '416 yes no 2600' '3800 yes yes 1100' '3800 yes no 1500'; do
  read -r m t g need <<< "$c"
  for free in $((need - 1)) "$need"; do
    new; memory "$m" 0; [ "$g" = yes ] || the_go=''
    [ "$t" = no ] || printf '%s\n' $tools > "$CASE/installed"
    echo "$free" > "$CASE/free"; go_on
    if [ "$free" -lt "$need" ]; then
      [ "$rc" -eq 1 ] && [ ! -s "$CASE/calls" ] || fail "$c, 1 MB short: exit $rc: $(calls)"
      grep -q "$need MB" "$CASE/err" && grep -q "$free MB" "$CASE/err" && grep -q 'was not changed' "$CASE/err" && grep -q 'both Hamlibs, XARA, Varanny and TCIBridge' "$CASE/err" || fail "$c: $(cat "$CASE/err")"
    else
      [ "$rc" -eq 0 ] || fail "$c, enough: exit $rc: $(cat "$CASE/err")"
      [ "$t" = no ] || ! grep -q '^apt-get' "$CASE/calls" || fail "apt-get ran with every tool installed: $(calls)"
    fi
  done
done
ok "too little free space is refused with both numbers before anything is installed; tools that are there are not installed again"

for n in hamlib xara varanny tcibridge hamlib-stream; do
  new; : > "$CASE/fails-$n"; go_on
  [ "$rc" -eq 1 ] && grep -q "was not changed" "$CASE/err" || fail "$n fails: exit $rc: $(cat "$CASE/err")"
  no_swap || fail "$n fails: the swap file was left"
done
new; : > "$CASE/apt-fails"; go_on
[ "$rc" -eq 1 ] && ! grep -q '^build-' "$CASE/calls" && grep -q 'was not changed' "$CASE/err" || fail "apt-get fails: exit $rc: $(calls)"
new; : > "$CASE/swapon-fails"; go_on
[ "$rc" -eq 1 ] && ! grep -q '^build-' "$CASE/calls" && no_swap || fail "swapon fails: exit $rc: $(calls)"
ok "a build, apt-get or swapon that fails stops the installer, the swap file taken away"

new; echo x > "$CASE/cache/swap"; echo "$CASE/cache/swap file 1 0 -2" >> "$CASE/swaps"; : > "$CASE/swapoff-fails"
printf 'set -euo pipefail\nswap="%s" swaps="%s"\n. "%s"\ndrop_swap\n' "$CASE/cache/swap" "$CASE/swaps" "$tmp/part.sh" > "$CASE/d.sh"
bash "$CASE/d.sh" 2>"$CASE/err"; rc=$?
[ "$rc" -ne 0 ] && [ -e "$CASE/cache/swap" ] && grep -q "$CASE/cache/swap" "$CASE/err" || fail "a swap file that cannot be switched off: exit $rc: $(cat "$CASE/err")"
mv "$CASE/swapoff-fails" "$CASE/swapoff-works"
bash "$CASE/d.sh" >/dev/null && no_swap || fail "a swap file left by an earlier run is not taken away"
grep -q '^sync .*left=0$' "$CASE/calls" || fail "a swap file left by an earlier run is not overwritten: $(calls)"
new; echo x > "$CASE/cache/swap"; : > "$CASE/dd-fails"
printf 'set -euo pipefail\nswap="%s" swaps="%s"\n. "%s"\ndrop_swap\n' "$CASE/cache/swap" "$CASE/swaps" "$tmp/part.sh" > "$CASE/d.sh"
bash "$CASE/d.sh" >/dev/null 2>"$CASE/err" && no_swap || fail "an overwrite that fails: the swap file was left"
[ "$(wc -l < "$CASE/err" | tr -d ' ')" -eq 1 ] && grep -q 'could not be overwritten' "$CASE/err" || fail "an overwrite that fails says: $(cat "$CASE/err")"
ok "a swap file still in use is named and never deleted under the system; one left by an earlier run is overwritten and goes; one that cannot be overwritten goes too, and that is said"

# The real end of the installer (finish and its traps, as install.sh has
# them), after a signal in the middle of a build and another one while the
# swap file is overwritten.
new; echo TERM > "$CASE/signal-xara"; echo HUP > "$CASE/signal-dd"
go_on real
[ "$rc" -eq 143 ] || fail "TERM during a build: exit $rc: $(cat "$CASE/err")"
grep -q '^build-varanny' "$CASE/calls" && fail "TERM during a build: the next build ran: $(calls)"
[ "$(tail -n 3 "$CASE/calls")" = "$gone" ] && no_swap && [ ! -e "$CASE/cache/work" ] || fail "TERM, then HUP: the end was not finished: $(calls)"
ok "after a signal, and another during the end, the swap file is still overwritten and removed and the work directory gone"

# The same end when the reader of the output is gone (a "| tee" that was
# stopped with Ctrl-C): every line the end prints then fails to be written.
closed="flock 9
sync
mount -o remount,ro /"
new; : > "$CASE/reader-goes-xara"; echo TERM > "$CASE/signal-xara"
go_on card
[ "$rc" -eq 143 ] || fail "reader gone, TERM: exit $rc: $(calls)"
[ "$(tail -n 6 "$CASE/calls")" = "$gone
$closed" ] || fail "reader gone, TERM: the end was not finished: $(calls)"
no_swap && [ ! -e "$CASE/cache/work" ] && [ "$(cat "$CASE/run/card.users")" = 0 ] || fail "reader gone, TERM: the swap file, the work directory or the hold is left"
ok "with nobody reading its output, the end still overwrites and removes the swap file, removes the work directory and closes the card"

# No signal: the installer's own message (a build failed) is what ends it.
new; : > "$CASE/reader-goes-xara"; : > "$CASE/fails-xara"
go_on card
[ "$rc" -eq 141 ] || fail "reader gone, a build failed: exit $rc: $(calls)"
[ "$(tail -n 6 "$CASE/calls")" = "$gone
$closed" ] && no_swap && [ ! -e "$CASE/cache/work" ] || fail "reader gone, a build failed: the end was not finished: $(calls)"
ok "an installer that ends because nobody reads its output cleans up too"

# A step of the end that fails, and whose message cannot be written either,
# keeps no later step from being done.
for step in swapoff dd rm mount; do
  new; : > "$CASE/reader-goes-xara"; echo TERM > "$CASE/signal-xara"; : > "$CASE/$step-fails"
  go_on card
  [ "$rc" -eq 143 ] || fail "reader gone, $step fails: exit $rc: $(calls)"
  [ "$(tail -n 1 "$CASE/calls")" = 'mount -o remount,ro /' ] || fail "reader gone, $step fails: the card is not closed: $(calls)"
  [ "$step" = swapoff ] || no_swap || fail "reader gone, $step fails: the swap file is left"
  [ "$step" = rm ] || [ ! -e "$CASE/cache/work" ] || fail "reader gone, $step fails: the work directory is left"
done
ok "nor does a step of the end that fails keep the later ones from being done"

# One run at a time.
new; : > "$CASE/locked"; echo theirs > "$CASE/cache/work/theirs"; echo x > "$CASE/cache/swap"
go_on real
[ "$rc" -eq 1 ] && [ "$(calls)" = 'flock -n 7|' ] || fail "a second run: exit $rc: $(calls)"
[ -e "$CASE/cache/work/theirs" ] && [ -e "$CASE/cache/swap" ] || fail "a second run took the first one's files"
grep -q 'another run' "$CASE/err" && grep -q -i 'wait' "$CASE/err" && grep -q 'nothing' "$CASE/err" || fail "a second run says: $(cat "$CASE/err")"
line() { grep -n -m1 -E "$1" "$installer" | cut -d: -f1; }
[ "$(line '^take_lock$')" -lt "$(line '^trap ')" ] && [ "$(line 'id -u')" -lt "$(line '^take_lock$')" ] || fail "the lock is not taken after the root check and before the traps"
ok "a second run at the same time is refused, told to wait, and touches nothing of the first one's"

echo "all install tests passed"
