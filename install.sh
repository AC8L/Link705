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
# Everything comes from the git repository: run from a clone, that clone;
# otherwise a fresh clone of main (LINK705_REF=<branch or tag> picks another).
# The Go programs (link705d, benchprobe, capdump) are built here from that
# source; Varanny and XARA are not (the image and the update file bring
# them), so Varanny stays off on a card set up only with this script. If Go is missing or older than go.mod asks for, the newest Go from
# go.dev is put in /usr/local/go first, checked against the SHA-256 go.dev
# gives for it. The first build takes a few minutes on a Pi Zero 2 W; Go's
# caches are kept in /var/cache/link705-build, so later runs are quicker.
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
for t in curl python3 tar sha256sum findmnt; do command -v "$t" >/dev/null || die "$t is missing"; done

work=$cache/work
held=no
finish() {
  rm -rf "$work"
  if [ "$held" = yes ]; then card_close || echo "install: the card could NOT be made read-only again; it stays writable until the next reboot" >&2; fi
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

# Go, as new as go.mod asks for.
want=$(awk '$1 == "go" { print $2; exit }' "$src/go.mod")
[ -n "$want" ] || die "no go version in $src/go.mod"
go_ok() { # go_ok <go binary>: it exists and is at least $want
  local have
  have=$("$1" env GOVERSION 2>/dev/null) || return 1
  have=${have#go}
  [ "$(printf '%s\n%s\n' "$want" "$have" | sort -V | head -n1)" = "$want" ]
}
go=''
for g in "$(command -v go || true)" /usr/local/go/bin/go; do
  if [ -n "$g" ] && go_ok "$g"; then go=$g; break; fi
done
if [ -z "$go" ]; then
  say "installing Go (go.mod asks for $want or newer) from go.dev"
  curl -fsSL 'https://go.dev/dl/?mode=json' > "$work/go.json" || die "could not reach go.dev"
  read -r gofile gosha < <(python3 -c '
import json,sys
for r in json.load(open(sys.argv[1])):
    if not r.get("stable"): continue
    for f in r["files"]:
        if f["os"] == "linux" and f["arch"] == "arm64" and f["kind"] == "archive":
            print(f["filename"], f["sha256"]); sys.exit()' "$work/go.json") || true
  [ -n "${gofile:-}" ] && [ -n "${gosha:-}" ] || die "go.dev lists no stable Go for linux/arm64"
  curl -fsSL -o "$work/$gofile" "https://go.dev/dl/$gofile" || die "could not download $gofile"
  [ "$(sha256sum "$work/$gofile" | cut -d' ' -f1)" = "$gosha" ] || die "$gofile does not match its SHA-256 on go.dev; refused"
  rm -rf /usr/local/go.new && mkdir -p /usr/local/go.new
  tar -xzf "$work/$gofile" -C /usr/local/go.new --strip-components=1
  rm -f "$work/$gofile"
  rm -rf /usr/local/go && mv /usr/local/go.new /usr/local/go
  go=/usr/local/go/bin/go
  go_ok "$go" || die "the Go just installed ($("$go" env GOVERSION)) is older than $want"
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
bash "$src/scripts/stage-card.sh" "$src" "$stage" "$work/bin" || die "could not stage the files"

say "installing Link705 $(tr -d '[:space:]' < "$stage/VERSION")"
bash "$stage/scripts/install-card.sh"
echo
# Varanny's programs, xara and varanny, are not built here (XARA is a Rust
# build too heavy for a Pi Zero 2 W): install-card.sh installs the rest and
# keeps those already on the card.
if [ -x /usr/local/bin/varanny ] && [ -x /usr/local/bin/xara ]; then
  echo "Varanny and XARA are not built by this script: the ones already on this card were kept (the image brings newer ones, and so does the Update tab at the next release)."
else
  echo "Varanny and XARA are not built by this script, so Varanny stays off on this card: the image brings them, and so does the Update tab at the next release."
fi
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
