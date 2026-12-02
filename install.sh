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
# The Go programs (link705d, benchprobe, capdump) come from the newest release
# on GitHub, checked against their SHA-256; in a clone where Go is installed
# they are built instead. Without a clone, the source is that release's.
# Then scripts/install-card.sh does the work: it is safe to run again, also
# on a card that is already read-only, and keeps settings, saved networks and
# qFT8. Reboot afterwards: the card is read-only from the next boot.
#
# LINK705_RELEASE=<tag> picks a release instead of the newest.
set -euo pipefail
REPO=AC8L/Link705
API="https://api.github.com/repos/$REPO"

die() { echo "install: $1" >&2; exit 1; }
say() { echo "== $*"; }

[ "$(id -u)" -eq 0 ] || die "run as root: sudo ./install.sh (or curl ... | sudo bash)"
[ "$(uname -m)" = aarch64 ] || die "this is not a 64-bit Raspberry Pi OS ($(uname -m)); flash Raspberry Pi OS Lite (64-bit)"
. /etc/os-release 2>/dev/null || true
[ "${VERSION_CODENAME:-}" = trixie ] ||
  echo "install: note: tested on Raspberry Pi OS based on Debian 13 (trixie); this is ${PRETTY_NAME:-unknown}" >&2
for t in curl python3 tar sha256sum; do command -v "$t" >/dev/null || die "$t is missing"; done

# In memory on a read-only card, on the card's disk otherwise; either way gone
# at the next boot or the next run.
work=/var/tmp/link705-bootstrap
rm -rf "$work"; mkdir -p "$work"

# release_json: the chosen release, as GitHub describes it.
release_json() {
  if [ -n "${LINK705_RELEASE:-}" ]; then
    curl -fsSL "$API/releases/tags/$LINK705_RELEASE"
  else
    # The newest, pre-releases included (the API's "latest" leaves them out).
    curl -fsSL "$API/releases?per_page=1" | python3 -c 'import json,sys; r=json.load(sys.stdin); print(json.dumps(r[0]) if r else "")'
  fi
}

# Where the source comes from: this clone, or the release.
here=''
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  [ -f "$here/scripts/install-card.sh" ] || here=''
fi

need_release=yes
if [ -n "$here" ] && command -v go >/dev/null 2>&1; then need_release=no; fi
if [ -n "$here" ] && [ -x "$here/bin/linux-arm64/link705d" ] && [ -x "$here/bin/linux-arm64/benchprobe" ]; then need_release=no; fi

if [ "$need_release" = yes ]; then
  say "looking up the release on github.com/$REPO"
  release_json > "$work/release.json" || die "could not reach GitHub's API"
  [ -s "$work/release.json" ] || die "no release of $REPO has been published yet"
  tag=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag_name"])' "$work/release.json")
  bin_url=$(python3 -c '
import json,sys
for a in json.load(open(sys.argv[1]))["assets"]:
    if a["name"].endswith(("-programs-linux-arm64.tar.gz", "-bin-linux-arm64.tar.gz")): print(a["browser_download_url"]); break' "$work/release.json")
  [ -n "$bin_url" ] || die "release $tag has no programs (…-programs-linux-arm64.tar.gz)"
  sums_url=$(python3 -c '
import json,sys
for a in json.load(open(sys.argv[1]))["assets"]:
    if a["name"] == "SHA256SUMS": print(a["browser_download_url"]); break' "$work/release.json")
  echo "release $tag"
fi

if [ -n "$here" ]; then
  src=$here
  echo "source: this clone ($src)"
else
  say "downloading the source of $tag"
  mkdir -p "$work/src"
  curl -fsSL "https://github.com/$REPO/archive/refs/tags/$tag.tar.gz" | tar -xz -C "$work/src" --strip-components=1
  src=$work/src
fi

# The layout install-card.sh expects, as make card-install makes it.
stage=$work/stage
mkdir -p "$stage/bin" "$stage/web" "$stage/scripts"
if [ "$need_release" = no ] && [ -x "$src/bin/linux-arm64/link705d" ]; then
  say "programs: from $src/bin/linux-arm64"
  cp -a "$src"/bin/linux-arm64/. "$stage/bin/"
elif [ "$need_release" = no ]; then
  say "programs: building with $(go version | cut -d' ' -f3) (a few minutes on a Pi Zero 2 W)"
  (cd "$src" && CGO_ENABLED=0 go build -o "$stage/bin/" ./cmd/...)
else
  say "programs: downloading from release $tag"
  curl -fsSL -o "$work/bin.tar.gz" "$bin_url"
  # The checksum: from the release's SHA256SUMS, or, in releases before it,
  # from the .sha256 file beside the programs.
  if [ -n "$sums_url" ]; then
    curl -fsSL "$sums_url" | awk -v f="${bin_url##*/}" '$2 == f || $2 == "*" f { print $1 }' > "$work/bin.sha"
  else
    curl -fsSL "$bin_url.sha256" | cut -d' ' -f1 > "$work/bin.sha"
  fi
  [ -s "$work/bin.sha" ] || die "release $tag has no checksum for its programs; refused"
  [ "$(cat "$work/bin.sha")" = "$(sha256sum "$work/bin.tar.gz" | cut -d' ' -f1)" ] ||
    die "the programs do not match their SHA-256; refused"
  tar -xzf "$work/bin.tar.gz" -C "$stage/bin"
fi
cp -a "$src/deploy" "$stage/deploy"
cp -a "$src/web/link705web" "$stage/web/link705web"
cp -a "$src/VERSION" "$stage/VERSION"
for f in install-card.sh install-qft8.sh bridge-env-update.sh watch-cat.sh; do cp -a "$src/scripts/$f" "$stage/scripts/$f"; done

say "installing Link705 $(tr -d '[:space:]' < "$stage/VERSION")"
bash "$stage/scripts/install-card.sh"
rm -rf "$work"
echo
echo "Done. Reboot to make the card read-only: sudo reboot"
echo "Then open the card's pages: on its own Wi-Fi network Link-705 at http://10.42.0.1;"
echo "on this network at this card's address (its Main page shows the name to use)."
