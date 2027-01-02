#!/usr/bin/env bash
# install.sh: turns a running Raspberry Pi OS Lite (64-bit) card into a
# Link705 card, or brings one up to date. Run it on the Pi:
#
#   curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash
#
# or from a clone of the repository:
#
#   git clone https://github.com/AC8L/Link705.git && cd Link705 && sudo ./install.sh
#
# Link705 itself comes from the git repository: run from a clone, that
# clone; otherwise a fresh clone of main (LINK705_REF=<branch or tag> picks
# another). The Go programs (link705d, benchprobe, capdump) are built here from
# that source. Unless the Pi has exactly the Go that go.mod's toolchain line
# names, that version is downloaded from go.dev and put in /usr/local/go first,
# checked against the SHA-256 in deploy/go.sha256. The first build takes a few
# minutes on a Pi Zero 2 W; Go's caches are kept in /var/cache/link705-build,
# so later runs are quicker.
#
# Hamlib, XARA, Varanny, TCIBridge and a second Hamlib, the one of Hamlib
# Streaming (Experimental), are built here from source too, each from the
# source its script in scripts/ pins (build-hamlib.sh, build-xara.sh,
# build-varanny.sh, build-tcibridge.sh, build-hamlib.sh --stream): no published
# program of them is downloaded. The compilers are installed from Debian first
# and stay installed; on a Pi with little memory a swap file is made for the
# builds, then overwritten and removed. The first time this is long on a Pi
# Zero 2 W. What was built is kept in /var/cache/link705-build too, and a later
# run builds only what has changed.
#
# Only one run at a time: a second one is refused and changes nothing.
#
# Then scripts/install-card.sh does the work: it is safe to run again, also on
# a card that is already read-only, and keeps settings, saved networks and
# qFT8. A read-only card is writable for the run and read-only again after.
# Reboot afterwards: a fresh card is read-only from the next boot.
#
# Everything is in main(), called on the last line: bash reads a piped script
# as it runs it, and a command that reads standard input would otherwise eat
# the rest of the script.
set -euo pipefail

main() {
REPO_URL=https://github.com/AC8L/Link705.git
REF=${LINK705_REF:-main}
# On the card's disk, not in /var/tmp: on a read-only card that is 200 MB of
# memory, too small for Go and a build.
cache=/var/cache/link705-build

die() { echo "install: $1" >&2; exit 1; }
say() { echo "== $*"; }

[ "$(id -u)" -eq 0 ] || die "run as root: sudo ./install.sh (or curl ... | sudo bash)"
[ "$(uname -m)" = aarch64 ] || die "this is not a 64-bit Raspberry Pi OS ($(uname -m)); flash Raspberry Pi OS Lite (64-bit)"
. /etc/os-release 2>/dev/null || true
[ "${VERSION_CODENAME:-}" = trixie ] ||
  echo "install: note: tested on Raspberry Pi OS based on Debian 13 (trixie); this is ${PRETTY_NAME:-unknown}" >&2
for t in curl python3 tar sha256sum findmnt flock; do command -v "$t" >/dev/null || die "$t is missing"; done

work=$cache/work
swap=$cache/swap
swaps=/proc/swaps meminfo=/proc/meminfo
lock=/run/link705-install.lock
held=no

# >>> outside programs (scripts/install_test.sh runs the lines up to the <<<)
# Hamlib, XARA, Varanny, TCIBridge and the second Hamlib (hamlib-stream) are
# built here from their pinned sources by scripts/build-hamlib.sh,
# build-xara.sh, build-varanny.sh, build-tcibridge.sh and build-hamlib.sh
# --stream. What they made is kept in $cache/programs, with their stamps, so a
# later run builds only what has changed.

# take_lock: one run at a time, because every run uses, and at its end removes,
# the same work directory and swap file. What the run starts holds the lock
# too (descriptor 7): if the installer itself is killed, a build it started
# still keeps another run away until it ends.
take_lock() {
  exec 7>>"$lock" || die "cannot open $lock"
  flock -n 7 ||
    die "another run of this installer is still going, perhaps in another login. Wait until it ends: it can print nothing for a long time while it builds. This run changed nothing"
}

# drop_swap: takes the builds' swap file away, if there is one (also one that
# a power cut left). One that is still in use is not deleted: the card could
# then not be made read-only until the next boot. It is overwritten first:
# parts of running services, passwords among them, may have been put in it.
drop_swap() {
  [ -e "$swap" ] || return 0
  if grep -q "^$swap " "$swaps" && ! swapoff "$swap"; then
    echo "install: the swap file $swap is still in use; run the installer again after a reboot, or delete it then" >&2
    return 1
  fi
  echo "Overwriting and removing the swap file."
  local size
  size=$(wc -c < "$swap")
  { dd if=/dev/zero of="$swap" bs=1048576 count=$(((size + 1048575) / 1048576)) conv=notrunc 2>/dev/null && sync; } ||
    echo "install: the swap file could not be overwritten; it is removed as it is" >&2
  rm -f "$swap"
}

# plan_programs: which of the five are to be built (todo), with how many jobs,
# whether with a swap file, and whether there is room for it. go is empty when
# Go is still to be installed. Nothing is installed or built here.
#
# The numbers are measured, in an arm64 Debian 13 container with 4 processors.
# Memory: XARA's build takes about 430 MB with one job, 700 with two and 980
# with four, so in a Pi Zero 2 W's 416 MB it is killed even with one job when
# there is no swap; Varanny's takes about 350, TCIBridge's about 330 with one
# job and Hamlib's 240 at most. Disk: the builds' files take at most 850 MB and
# Link705's own build 150 (1100 is asked), the swap file 1024 (1100), the tools
# 1128 while they are installed (1200: 1060, and the 68 that apt in a Debian 13
# container gave for cmake and libavahi-client-dev on top of the others), and
# Go 300 with its archive (400). The second Hamlib is not measured: it is taken
# to need what the first does, since it is a newer state of the same source
# built the same way, and each build removes its files when it ends.
plan_programs() {
  local mem total need free p
  todo='' tools=''
  bash "$src/scripts/build-hamlib.sh" --check "$cache/programs/hamlib-arm64" >/dev/null 2>&1 || todo="$todo hamlib"
  for p in xara varanny tcibridge; do
    bash "$src/scripts/build-$p.sh" --check "$cache/programs/bin" >/dev/null 2>&1 || todo="$todo $p"
  done
  bash "$src/scripts/build-hamlib.sh" --stream --check "$cache/programs/hamlib-stream-arm64" >/dev/null 2>&1 || todo="$todo hamlib-stream"
  [ -n "$todo" ] || return 0

  for p in build-essential cmake git ca-certificates autoconf automake libtool pkg-config patch rustc cargo libasound2-dev libavahi-client-dev xz-utils; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || tools="$tools $p"
  done
  mem=$(awk '$1 == "MemTotal:" { print int($2 / 1024) }' "$meminfo")
  total=$(awk '$1 == "MemTotal:" || $1 == "SwapTotal:" { s += $2 } END { print int(s / 1024) }' "$meminfo")
  jobs=$((mem / 450))
  [ "$jobs" -le "$(nproc)" ] || jobs=$(nproc)
  [ "$jobs" -ge 1 ] || jobs=1
  need=1100 need_swap=no
  if [ "$total" -lt 2048 ]; then need_swap=yes; need=$((need + 1100)); fi
  [ -z "$tools" ] || need=$((need + 1200))
  [ -n "$go" ] || need=$((need + 400))
  free=$(df -Pm "$cache" | awk 'NR == 2 { print $4 }')
  [ "$free" -ge "$need" ] ||
    die "building both Hamlibs, XARA, Varanny and TCIBridge needs $need MB free on the card, and $free MB are free; this card's Link705 was not changed"
}

# build_programs: the tools, the swap file, the builds that plan_programs found
# to be needed, and the programs copied to where stage-card.sh looks for them.
build_programs() {
  local p out name quiet script word n=0 of unchanged="this card's Link705 was not changed"
  if [ -n "$todo" ]; then
    if [ -n "$tools" ]; then
      say "installing the tools that build both Hamlibs, XARA, Varanny and TCIBridge (they stay installed):$tools"
      # shellcheck disable=SC2086
      apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends $tools >/dev/null ||
        die "could not install the build tools; $unchanged"
      apt-get clean
    fi
    if [ "$need_swap" = yes ]; then
      echo "This Pi has little memory: a swap file of 1 GB is used for the builds, then overwritten and removed."
      (umask 077 && fallocate -l 1024M "$swap") && mkswap "$swap" >/dev/null && swapon "$swap" ||
        die "could not make the swap file $swap; $unchanged"
    fi
    say "building from source:$todo (long on a Pi Zero 2 W the first time; a later run builds only what has changed)"
    # On the card's disk: /tmp is in memory on a Link705 card.
    mkdir -p "$work/tmp"
    of=$(echo $todo | wc -w | tr -d ' ')
    for p in $todo; do
      out=$cache/programs/bin
      quiet=' Nothing more is printed until it is done.'
      script=build-$p.sh word=''
      case "$p" in
        hamlib) name=Hamlib out=$cache/programs/hamlib-arm64 ;;
        xara) name=XARA quiet='' ;;
        varanny) name=Varanny ;;
        tcibridge) name=TCIBridge ;;
        hamlib-stream)
          name='the Hamlib of Hamlib Streaming (Experimental)' out=$cache/programs/hamlib-stream-arm64
          script=build-hamlib.sh word=--stream ;;
      esac
      n=$((n + 1))
      echo "Building $name ($n of $of).$quiet"
      TMPDIR=$work/tmp BUILD_JOBS=$jobs GO=$go GOCACHE=$cache/go-build GOMODCACHE=$cache/mod GOPATH=$cache/gopath \
        bash "$src/scripts/$script" ${word:+"$word"} --native "$out" || die "the build of $name failed; $unchanged"
    done
    rm -rf "$work/tmp"
    drop_swap || die "$unchanged"
  fi
  cp -a "$cache/programs/hamlib-arm64" "$work/hamlib-arm64"
  cp -a "$cache/programs/hamlib-stream-arm64" "$work/hamlib-stream-arm64"
  cp -a "$cache/programs/bin/xara" "$cache/programs/bin/varanny" "$cache/programs/bin/tci-bridge" "$work/bin/"
}
# <<< outside programs

# Before the traps: a run that is refused must not clean up after the other.
take_lock

finish() {
  # Every step is tried, whatever became of the ones before it. A second
  # signal does not cut the end short (what it runs ignores them too), nor
  # does PIPE: when nobody reads the output any more (a "| tee" stopped with
  # Ctrl-C), a line that cannot be written only fails. So each step needs its
  # own "||": set -e would end the rest at the first one that fails.
  trap '' INT TERM HUP PIPE
  drop_swap || true
  rm -rf "$work" || true
  if [ "$held" = yes ]; then
    card_close || echo "install: the card could NOT be made read-only again; it stays writable until the next reboot" >&2 || true
  fi
}
# The traps come first: a signal during the open must still end in card_close.
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# A card that is already Link705's and read-only: hold it writable for the
# run with its own card_open, as its helpers do; card_close at the end puts
# it back as it was found. install-card.sh's own hold nests inside this one;
# LINK705_OUTER_HOLD=1 tells it that the hold left at its end is this one,
# so it does not warn about a helper still using the card.
case ",$(findmnt -no OPTIONS / 2>/dev/null)," in
  *,ro,*)
    lib=/usr/local/lib/link705/card-lib.sh
    [ -r "$lib" ] || die "/ is read-only and this is not a Link705 card; make it writable first"
    . "$lib"
    # Raised before the open: card_open counts its hold first and takes it
    # back if the open fails, so card_close is then right either way.
    held=yes
    card_open || die "cannot make the card writable"
    export LINK705_OUTER_HOLD=1
    echo "The card was read-only: writable for this run."
    ;;
esac
drop_swap || die "a swap file of an earlier run is in the way"
rm -rf "$work"; mkdir -p "$work"

# The source: this clone, or a fresh one.
# Inside main(), the script's own file is BASH_SOURCE[1] (the line that
# called main); piped into bash there is none ([0] is then the word "main").
src=''
self=${BASH_SOURCE[1]:-}
if [ -n "$self" ] && [ -f "$self" ]; then
  src=$(cd "$(dirname "$self")" && pwd)
  [ -f "$src/scripts/install-card.sh" ] && [ -f "$src/go.mod" ] || src=''
fi
if [ -n "$src" ]; then
  echo "source: this clone ($src)"
else
  if ! command -v git >/dev/null; then
    say "installing git"
    apt-get update -qq && apt-get install -y -qq git >/dev/null || die "could not install git"
  fi
  say "cloning $REPO_URL ($REF)"
  git clone -q --depth 1 --branch "$REF" "$REPO_URL" "$work/src" || die "could not clone $REPO_URL at $REF"
  src=$work/src
  echo "source: $REF at $(git -C "$src" rev-parse --short=12 HEAD)"
fi

# Go, exactly the one the source names (scripts/pinned-go.sh: the toolchain
# line of go.mod, and the archive's SHA-256 in deploy/go.sha256). Another
# version in /usr/local/go is replaced; one elsewhere is left and not used.
[ -f "$src/scripts/pinned-go.sh" ] || die "this source does not pin its Go: it has no scripts/pinned-go.sh; use a newer one"
want=$(bash "$src/scripts/pinned-go.sh" "$src") || die "cannot tell which Go builds this source (see above)"
archive=$(bash "$src/scripts/pinned-go.sh" --archive "$src") || die "cannot tell which Go builds this source (see above)"
gofile=${archive%% *} gosha=${archive#* }
go=$(bash "$src/scripts/pinned-go.sh" --pick "$src" "$(command -v go || true)" /usr/local/go/bin/go) || go=''
# What is to be built of both Hamlibs, XARA, Varanny and TCIBridge, and whether
# there is room, before anything is installed.
plan_programs
if [ -z "$go" ]; then
  say "installing Go ($want, the version this source names) from go.dev"
  curl -fsSL --proto =https --proto-redir =https -o "$work/$gofile" "https://go.dev/dl/$gofile" || die "could not download $gofile"
  [ "$(sha256sum "$work/$gofile" | cut -d' ' -f1)" = "$gosha" ] || die "$gofile does not match its SHA-256 in deploy/go.sha256; refused"
  rm -rf /usr/local/go.new && mkdir -p /usr/local/go.new
  tar -xzf "$work/$gofile" -C /usr/local/go.new --strip-components=1
  rm -f "${work:?}/${gofile:?}"
  rm -rf /usr/local/go && mv /usr/local/go.new /usr/local/go
  go=$(bash "$src/scripts/pinned-go.sh" --pick "$src" /usr/local/go/bin/go) || die "the Go just installed is not $want"
fi

# The programs are built into a directory of their own, then
# scripts/stage-card.sh makes the layout install-card.sh expects, as make
# card-install does (it refuses a directory that exists, so the build does not
# go into the stage itself).
stage=$work/stage
mkdir -p "$work/bin"
say "building the programs with $("$go" env GOVERSION) (a few minutes on a Pi Zero 2 W the first time)"
(cd "$src" && CGO_ENABLED=0 GOTOOLCHAIN=local GOCACHE="$cache/go-build" GOMODCACHE="$cache/mod" GOPATH="$cache/gopath" \
  "$go" build -trimpath -o "$work/bin/" ./cmd/...) || die "the build failed"

# Both Hamlibs, XARA, Varanny and TCIBridge, into the places where
# stage-card.sh looks for them.
build_programs

bash "$src/scripts/stage-card.sh" "$src" "$stage" "$work/bin" || die "could not stage the files"

say "installing Link705 $(tr -d '[:space:]' < "$stage/VERSION")"
bash "$stage/scripts/install-card.sh"
echo
if [ "$held" = yes ]; then
  echo "Done. The card goes back to read-only as this installer ends."
else
  echo "Done. Reboot to make the card read-only: sudo reboot"
fi
# Where the card is after its next boot: the Wi-Fi page's switch decides
# (net-choose reads it). Only the word "client" as the first line joins a
# saved network; anything else, or no file, is the card's own network.
# install-card.sh has just set a card with no setting that is on a saved
# Wi-Fi network to "client", so the file is read here, after it.
wifi_mode=''
IFS= read -r wifi_mode 2>/dev/null < /etc/link705/wifi-mode || true
if [ "$wifi_mode" = client ]; then
  echo "The card is a Wi-Fi Client: after a boot it joins its saved network, and its pages are at"
  echo "http://link705.local, or <bridge name>.local once the bridge is given a name"
  echo "(the Main page shows the address that works)."
else
  echo "The card is an Access Point: after a boot it puts up its own Wi-Fi network, Link-705 with the"
  echo "password abcdefgh (unless you changed them on the Wi-Fi page). Join it and open http://10.42.0.1."
  echo "To have the card join your network instead: on its Wi-Fi page move the switch to Wi-Fi Client"
  echo "and press \"Save and reboot\" (for a network not saved yet, choose it and type its password first)."
fi
}

main "$@"
