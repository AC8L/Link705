#!/usr/bin/env bash
# packaging/deb/test.sh FILE [NAME...]
#
# Tests the finished deb FILE in containers that run systemd: installed with
# apt, run as a service, removed, purged and refused, by the steps of
# test/lifecycle.sh; then, by those of test/radio.sh, killed and upgraded while
# TCI serves a radio that is only a program. NAME is a system of
# test/images.conf: BOOKWORM (Debian 12), TRIXIE (Debian 13) or NOBLE (Ubuntu
# 24.04). Without one all three are tested, one after the other, also when one
# fails.
#
# With TRIXIE among them, Debian 13's lintian reads the file too, in a container
# of its own where nothing of the package is installed or run. An error whose
# tag is not in test/lintian-accepted fails TRIXIE; warnings are only shown.
#
# It needs Docker and the network, for the distributions' own packages. The
# containers of the steps are privileged, for systemd; the steps begin by
# looking for a serial port and stop if there is one. Only the containers
# started here are removed; the images stay, for the next time.
#
# Exit codes: 0 all passed; 1 one failed, its name said last; 2 refused, with
# nothing done: wrong use, no such file, an unknown name, a deb for another
# machine than this one, no Docker.
set -euo pipefail
unset CDPATH
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 containers=''
die() { echo "deb test: $1" >&2; code=${2:-1}; exit "$code"; }
clean_up() {
  local c
  for c in $containers; do docker rm -f -v "$c" >/dev/null || true; done
  [ "$finished" = yes ] || exit "$code"
}
trap clean_up EXIT
trap 'code=130; exit 130' INT
trap 'code=143; exit 143' TERM
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)

[ "$#" -ge 1 ] || die "usage: test.sh FILE [BOOKWORM|TRIXIE|NOBLE]..." 2
[ -f "$1" ] || die "there is no file $1" 2
folder=$(cd "$(dirname "$1")" && pwd)
file=$(basename "$1")
shift
case "$file" in
  link705-*-linux-arm64.deb) arch=arm64 ;;
  link705-*-linux-amd64.deb) arch=amd64 ;;
  *) die "$file does not have the name of a Link705 deb" 2 ;;
esac
case "$(uname -m)" in
  arm64|aarch64) machine=arm64 ;;
  x86_64) machine=amd64 ;;
  *) machine=$(uname -m) ;;
esac
[ "$arch" = "$machine" ] || die "$file is for $arch, and this machine is $machine" 2
for name; do
  case "$name" in
    BOOKWORM|TRIXIE|NOBLE) ;;
    *) die "there is no system '$name': there are BOOKWORM, TRIXIE and NOBLE" 2 ;;
  esac
done
[ "$#" -gt 0 ] || set -- BOOKWORM TRIXIE NOBLE
command -v docker >/dev/null || die "it needs Docker" 2
docker info >/dev/null 2>&1 || die "Docker does not answer" 2

# started CONTAINER: whether its systemd has come up, within 60 seconds.
# "degraded" is up too: some unit cannot run in a container.
started() {
  local state='' until=$((SECONDS + 60))
  while [ "$SECONDS" -lt "$until" ]; do
    state=$(docker exec "$1" systemctl is-system-running 2>/dev/null) || true
    case "$state" in running|degraded) return 0 ;; esac
    sleep 1
  done
  echo "systemd did not start: it says '$state'" >&2
  return 1
}

# image NAME: builds one system's image and prints its id.
image() {
  local base
  base=$(bash "$root/scripts/pinned-image.sh" "$1" "$here/test/images.conf") || return 1
  docker build -q --build-arg BASE="$base" "$here/test"
}

# system NAME: the steps on one system.
system() {
  local image container made=yes
  image=$(image "$1") || return 1
  container=$(docker run -d --privileged --cgroupns=private --tmpfs=/run --tmpfs=/run/lock \
    -v "$folder":/deb:ro -v "$here/test":/test:ro "$image") || made=no
  # Docker names a container that it made and could not start, too.
  containers="$containers $container"
  [ "$made" = yes ] || return 1
  if started "$container" && docker exec "$container" bash /test/lifecycle.sh "/deb/$file" &&
    docker exec "$container" bash /test/radio.sh "/deb/$file"; then return 0; fi
  docker exec "$container" systemctl status --no-pager link705 || true
  docker exec "$container" journalctl --no-pager -n 100 || true
  return 1
}

# lintian NAME: that system's lintian on the file.
lintian() {
  local image container made=yes tags
  tags=$(sed -e '/^#/d' -e '/^$/d' -e 's/ .*//' "$here/test/lintian-accepted" | tr '\n' ',') && [ -n "$tags" ] ||
    { echo "test/lintian-accepted names no tag" >&2; return 1; }
  image=$(image "$1") || return 1
  container=$(docker run -d -v "$folder":/deb:ro "$image" sleep infinity) || made=no
  containers="$containers $container"
  [ "$made" = yes ] || return 1
  # The update is tried again as in test/Dockerfile.
  docker exec "$container" bash -c 'export DEBIAN_FRONTEND=noninteractive
    for try in 1 2 3 4 5 6; do
      apt-get update -qq && break
      [ "$try" -lt 6 ] || exit 1
      echo "apt-get update failed (try $try); again in 60 s"; sleep 60
    done
    apt-get install -y --no-install-recommends lintian > /tmp/apt.log 2>&1 || { cat /tmp/apt.log; exit 1; }' || return 1
  docker exec "$container" lintian --version || return 1
  docker exec "$container" lintian --allow-root --fail-on error --suppress-tags "${tags%,}" "/deb/$file" || return 1
  echo "ok - lintian has no error but the accepted ones"
}

failed=''
for name; do
  echo "== $name: $file"
  began=$SECONDS
  passed=yes
  system "$name" || passed=no
  [ "$name" != TRIXIE ] || lintian "$name" || passed=no
  if [ "$passed" = yes ]; then
    echo "== $name passed in $((SECONDS - began)) s"
  else
    echo "== $name failed after $((SECONDS - began)) s"
    failed="$failed $name"
  fi
done
[ -z "$failed" ] || die "failed on:$failed"
finished=yes
