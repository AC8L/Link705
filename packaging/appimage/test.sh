#!/usr/bin/env bash
# packaging/appimage/test.sh FILE [NAME...]
#
# Tests the finished AppImage FILE by the steps of test/inside.sh, then, while
# TCI serves a radio that is only a program, by those of test/radio.sh, in
# containers. NAME is a system of images.conf: JAMMY (Ubuntu 22.04), BOOKWORM
# (Debian 12), TRIXIE (Debian 13) or NOBLE (Ubuntu 24.04). Without one all four
# are tested, one after the other, also when one fails. Each has three
# containers: one in which the file is mounted, and unpacked with
# --appimage-extract-and-run, one without /dev/fuse, in which it can only be
# unpacked, and one for radio.sh, with /dev/fuse, which it changes.
#
# Without a NAME the steps of inside.sh are then run on this computer itself,
# when it is a Linux that has what they need, the ports among it; else a line
# says what is missing.
#
# It needs Docker and the network, for the distributions' own packages. The
# steps begin by looking for a serial port and stop if there is one. Only the
# containers started here are removed; the images stay, for the next time.
#
# Exit codes: 0 all passed; 1 one failed, its name said last; 2 refused, with
# nothing done: wrong use, no such file, an unknown name, a file for another
# machine than this one, no Docker.
set -euo pipefail
unset CDPATH
# finished is set just before the successful end, and nowhere else: when bash
# 3.2, macOS's own, ends a script for an unset name, $? is 0 in the trap.
finished=no code=1 containers=''
die() { echo "appimage test: $1" >&2; code=${2:-1}; exit "$code"; }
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

[ "$#" -ge 1 ] || die "usage: test.sh FILE [JAMMY|BOOKWORM|TRIXIE|NOBLE]..." 2
[ -f "$1" ] || die "there is no file $1" 2
folder=$(cd "$(dirname "$1")" && pwd)
file=$(basename "$1")
shift
case "$file" in
  link705-*-linux-aarch64.AppImage) arch=arm64 ;;
  link705-*-linux-x86_64.AppImage) arch=amd64 ;;
  *) die "$file does not have the name of a Link705 AppImage" 2 ;;
esac
case "$(uname -m)" in
  arm64|aarch64) machine=arm64 ;;
  x86_64) machine=amd64 ;;
  *) machine=$(uname -m) ;;
esac
[ "$arch" = "$machine" ] || die "$file is for $arch, and this machine is $machine" 2
for name; do
  case "$name" in
    JAMMY|BOOKWORM|TRIXIE|NOBLE) ;;
    *) die "there is no system '$name': there are JAMMY, BOOKWORM, TRIXIE and NOBLE" 2 ;;
  esac
done
itself=no
[ "$#" -gt 0 ] || { itself=yes; set -- JAMMY BOOKWORM TRIXIE NOBLE; }
command -v docker >/dev/null || die "it needs Docker" 2
docker info >/dev/null 2>&1 || die "Docker does not answer" 2

# As root in each container: the packages named, and the user the steps run as.
prepare='
set -u
export LC_ALL=C DEBIAN_FRONTEND=noninteractive
quiet() { "$@" > /tmp/prepare.log 2>&1 || { tail -n 40 /tmp/prepare.log >&2; return 1; }; }
# The lists of the image may be older than what the mirror still has.
for try in 1 2 3 4 5 6; do
  quiet apt-get update && quiet apt-get install -y --no-install-recommends "$@" && break
  [ "$try" -lt 6 ] || exit 1
  sleep 20
done
quiet useradd -m -s /bin/bash -G dialout tester && rm /tmp/prepare.log'

# container OPTION...: a container of $image, its id in $container.
container() {
  local made=yes more=("$@")
  container=$(docker run -d --init --platform="linux/$arch" "${more[@]}" \
    -v "$folder/$file":"/file/$file":ro -v "$here/test":/test:ro "$image" sleep infinity) || made=no
  # Docker names a container that it made and could not start, too.
  containers="$containers $container"
  [ "$made" = yes ]
}
# steps WHAT HOW...: as the ordinary user.
steps() {
  docker exec --user=tester --workdir=/home/tester "$container" bash /test/inside.sh "/file/$file" "$@"
}

# system NAME: the steps on one system.
system() {
  local image container sound=libasound2 marker=/usr/local/share/link705/version
  case "$1" in TRIXIE|NOBLE) sound=libasound2t64 ;; esac
  image=$(bash "$root/scripts/pinned-image.sh" "$1" "$here/images.conf") || return 1

  echo "-- $1: with /dev/fuse"
  container --device=/dev/fuse --cap-add=SYS_ADMIN --security-opt=apparmor=unconfined || return 1
  docker exec "$container" bash -c "$prepare" prepare "$sound" fuse3 procps || return 1
  steps all mounted unpacked || return 1
  docker exec "$container" bash /test/inside.sh "/file/$file" root mounted unpacked || return 1
  docker exec "$container" sh -c "mkdir -p ${marker%/*} && echo 1.4 > $marker" || return 1
  steps card mounted unpacked || return 1

  echo "-- $1: without /dev/fuse"
  # In /small the file does not have the room to be unpacked.
  container --tmpfs=/small:exec,size=30m,mode=1777 || return 1
  docker exec "$container" bash -c "$prepare" prepare "$sound" procps || return 1
  steps all unpacked || return 1
  steps full unpacked || return 1

  echo "-- $1: with a radio"
  container --device=/dev/fuse --cap-add=SYS_ADMIN --security-opt=apparmor=unconfined || return 1
  docker exec "$container" bash -c "$prepare" prepare "$sound" fuse3 procps squashfs-tools || return 1
  docker exec "$container" bash /test/radio.sh "/file/$file" mounted unpacked || return 1
}

# lacks: why the steps cannot be run on this computer itself; "" when they can.
lacks() {
  local p libraries listen
  [ "$(uname -s)" = Linux ] || { echo "it is no Linux"; return; }
  [ "$(id -u)" != 0 ] || { echo "the user is root"; return; }
  libraries=$(PATH=$PATH:/usr/sbin:/sbin ldconfig -p 2>/dev/null) || true
  case "$libraries" in *libasound.so.2*) ;; *) echo "there is no libasound.so.2"; return ;; esac
  for p in fusermount3 pgrep flock timeout; do
    command -v "$p" >/dev/null || { echo "there is no $p"; return; }
  done
  [ -c /dev/fuse ] || { echo "there is no /dev/fuse"; return; }
  # The pages, and what the steps want to find closed while all is off. Nothing
  # connects to them: it may be the owner's own radio that is served there. The
  # second file is not there without IPv6; state 0A is a listener.
  listen=$(cat /proc/net/tcp && { [ ! -e /proc/net/tcp6 ] || cat /proc/net/tcp6; }) 2>/dev/null ||
    { echo "which ports are taken cannot be seen"; return; }
  listen=$(awk '$4 == "0A" { sub(/.*:/, "", $2); print $2 }' <<<"$listen")
  for p in 8705 40001 4532 8273 8300 8085; do
    if grep -qx "$(printf %04X "$p")" <<<"$listen"; then echo "port $p is taken"; return; fi
  done
}

failed=''
# tested NAME COMMAND...: what the command says of the system.
tested() {
  local name=$1 began=$SECONDS; shift
  echo "== $name: $file"
  if "$@"; then
    echo "== $name passed in $((SECONDS - began)) s"
  else
    echo "== $name failed after $((SECONDS - began)) s"
    failed="$failed${failed:+, }$name"
  fi
}
for name; do tested "$name" system "$name"; done
if [ "$itself" = yes ]; then
  why=$(lacks)
  if [ -z "$why" ]; then
    tested "this computer" bash "$here/test/inside.sh" "$folder/$file" here mounted unpacked
  else
    echo "== this computer itself is not tested: $why"
  fi
fi
[ -z "$failed" ] || die "failed on: $failed"
finished=yes
