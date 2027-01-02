#!/usr/bin/env bash
# Tests for scripts/install-card.sh, its files part only: run with
# --files-only --root on a stand-in root, from a stand-in directory laid out as
# "make card-install" lays it out on the Pi. Nothing outside $tmp is touched,
# and no program that changes a running system is called.
set -u
# A caller that ignores SIGPIPE (GitHub's runner does) hands that on to every
# child, and a shell cannot put back a signal that was ignored when it
# started. The cases below take a reader away and expect what a terminal
# gives, a writer ended by SIGPIPE, so the script starts again with SIGPIPE as
# it is by default.
[ -n "${LINK705_TEST_SIGPIPE-}" ] || LINK705_TEST_SIGPIPE=1 exec perl -e '$SIG{PIPE} = "DEFAULT"; exec @ARGV or die "exec: $!\n"' "$BASH" "$0" ${1+"$@"}
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
# A whole path without links: radio-config follows none.
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
# Everything below is removed with rm -rf "$tmp": never /.
case "$tmp" in ''|/) fail "mktemp -d gave '$tmp'; not running" ;; esac
trap 'rm -rf "$tmp"' EXIT

lib=usr/local/lib/link705
share=usr/local/share/link705
ap=etc/NetworkManager/system-connections/link705-ap.nmconnection
ap_uuid_line=uuid=1f70507a-0705-4a05-8705-a00000000705
# Link-705, as NetworkManager's ssid= line holds it.
ap_ssid='ssid=76;105;110;107;45;55;48;53;'

# The stand-in directory: bin/, deploy/, web/ and scripts/, as card-install
# copies them, plus the leftovers the installer must not take along.
src="$tmp/src"
mkdir -p "$src/bin" "$src/scripts" "$src/web"
printf 'link705d stand-in\n' > "$src/bin/link705d"
printf 'benchprobe stand-in\n' > "$src/bin/benchprobe"
printf 'xara stand-in\n' > "$src/bin/xara"
printf 'varanny stand-in\n' > "$src/bin/varanny"
printf 'tci-bridge stand-in\n' > "$src/bin/tci-bridge"
mkdir -p "$src/hamlib"
for f in rigctl rigctld models.txt COPYING COPYING.LIB; do printf '%s stand-in\n' "$f" > "$src/hamlib/$f"; done
mkdir -p "$src/hamlib-stream"
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do printf 'streaming %s stand-in\n' "$f" > "$src/hamlib-stream/$f"; done
cp -R "$repo/deploy" "$src/deploy"
cp -R "$repo/web/link705web" "$src/web/link705web"
mkdir -p "$src/tci" && cp -R "$repo/tci/link705tci" "$src/tci/link705tci" && rm -rf "$src/tci/link705tci/__pycache__"
mkdir -p "$src/web/link705web/__pycache__" "$src/web/link705web/.pytest_cache" "$src/web/tests"
echo stale > "$src/web/link705web/__pycache__/app.cpython-313.pyc"
echo stale > "$src/web/link705web/.pytest_cache/x"
echo 'print("dev")' > "$src/web/dev.py"
echo 'def test(): pass' > "$src/web/tests/test_x.py"
cp "$repo/VERSION" "$src/VERSION"
for s in install-card.sh install-qft8.sh bridge-env-update.sh watch-cat.sh; do
  [ -f "$repo/scripts/$s" ] && cp "$repo/scripts/$s" "$src/scripts/$s"
done

# Before any run of the installer: refuse one with a command line that names a
# system path without its prefix (it would write to this machine).
# Allowed, each for its reason (a fixed piece of text taken out of the line
# before it is looked at again):
allowed=(
  # the line the installer writes into the tmpfiles file: systemd-tmpfiles
  # reads it on the card; the installer itself writes nothing there
  "'d /run/link705 0755 root root -'"
  # arguments to useradd, a fake here: the new users' shell and home on the card
  "--shell /usr/sbin/nologin"
  "--home-dir /var/lib/qft8"
  # where the link /etc/resolv.conf points (the link itself is made under the
  # prefix): NetworkManager's own copy, a text, not a file the installer touches
  "/run/NetworkManager/resolv.conf"
)
unprefixed=''
while IFS= read -r l; do
  line=${l#*:}
  case "${line#"${line%%[![:space:]]*}"}" in '#'*) continue ;; esac
  for a in "${allowed[@]}"; do line=${line//"$a"/}; done
  if printf '%s\n' "$line" | grep -q -E '(^|[^A-Za-z0-9_}])/(etc|usr|opt|var|run|boot)/'; then unprefixed="$unprefixed
  line ${l%%:*}: ${l#*:}"; fi
done < <(grep -n -E '(^|[^A-Za-z0-9_}])/(etc|usr|opt|var|run|boot)/' "$src/scripts/install-card.sh")
[ -z "$unprefixed" ] || fail "setup: install-card.sh names a system path without the prefix; not running it at all:$unprefixed"

# Every fake logs its name and arguments to $tmp/calls.
mkdir -p "$tmp/bin"
fake() { printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
for f in apt-get dpkg-query useradd usermod groupadd loginctl visudo systemctl systemd-tmpfiles \
  nmcli mount umount flock amixer alsactl chown pkill udevadm; do fake "$f"; done
fake findmnt 'echo rw,noatime'
fake sync
chmod 0755 "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
unset LINK705_ROOT LINK705_LIB LINK705_RUN

stock_fstab='proc            /proc           proc    defaults          0       0
PARTUUID=1234abcd-01  /boot/firmware  vfat    defaults          0       2
PARTUUID=1234abcd-02  /               ext4    defaults,noatime  0       1'

# fresh <root>: a stand-in for a stock card: an /etc/fstab, and the
# /etc/resolv.conf NetworkManager writes as a plain file.
fresh() { rm -rf "$1"; mkdir -p "$1/etc"; printf '%s\n' "$stock_fstab" > "$1/etc/fstab"; printf 'nameserver 192.168.1.1\n' > "$1/etc/resolv.conf"; : > "$tmp/calls"; }
# install <root>: one files-only run; exit status in $rc.
install() { bash "$src/scripts/install-card.sh" --files-only --root "$1" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
calls() { tr '\n' '|' < "$tmp/calls"; }
# listing <root>: every file and directory with its mode and checksum.
listing() { (cd "$1" && find . | LC_ALL=C sort | while IFS= read -r p; do
  if [ -f "$p" ]; then echo "$p $(mode "$p") $(shasum -a 256 < "$p" | cut -c1-64)"; else echo "$p $(mode "$p")"; fi
done); }

root="$tmp/root"
fresh "$root"
install "$root"
[ "$rc" -eq 0 ] || fail "first run: exit $rc: $(cat "$tmp/err")"

# --- every row of the table, with its mode ---
# want <path-in-root> <mode> [<source>]: there, with that mode, equal to the source.
want() {
  [ -e "$root/$1" ] || fail "table: $1 is missing"
  [ "$(mode "$root/$1")" = "$2" ] || fail "table: $1 has mode $(mode "$root/$1"), not $2"
  [ -z "${3:-}" ] || cmp -s "$3" "$root/$1" || fail "table: $1 differs from $3"
}
want usr/local/bin/link705d 755 "$src/bin/link705d"
want usr/local/bin/benchprobe 755 "$src/bin/benchprobe"
# Varanny and XARA, the programs of the Varanny mode.
want usr/local/bin/xara 755 "$src/bin/xara"
want usr/local/bin/varanny 755 "$src/bin/varanny"
# Sardar's Hamlib, the model list and its licences.
want "$lib/hamlib/rigctl" 755 "$src/hamlib/rigctl"
want "$lib/hamlib/rigctld" 755 "$src/hamlib/rigctld"
want "$lib/hamlib" 755
want "$share/hamlib-models.txt" 644 "$src/hamlib/models.txt"
want "$share/licenses/hamlib-COPYING" 644 "$src/hamlib/COPYING"
want "$share/licenses/hamlib-COPYING.LIB" 644 "$src/hamlib/COPYING.LIB"
# The second Hamlib, of Hamlib Streaming (Experimental).
want "$lib/hamlib-stream" 755
want "$lib/hamlib-stream/rigctld" 755 "$src/hamlib-stream/rigctld"
[ "$(ls -A "$root/$lib/hamlib-stream")" = rigctld ] || fail "table: hamlib-stream/ holds: $(ls -A "$root/$lib/hamlib-stream")"
want "$share/licenses/hamlib-stream-COPYING" 644 "$src/hamlib-stream/COPYING"
want "$share/licenses/hamlib-stream-COPYING.LIB" 644 "$src/hamlib-stream/COPYING.LIB"
want "$share/licenses/hamlib-stream-AVAHI-COPYRIGHT" 644 "$src/hamlib-stream/AVAHI-COPYRIGHT"
want "$share/licenses/hamlib-stream-AVAHI-VERSION" 644 "$src/hamlib-stream/AVAHI-VERSION"
for f in "$repo"/deploy/helpers/*; do
  b=$(basename "$f")
  case "$b" in
    card-lib.sh|hat-lib.sh|tci-lib.sh) want "$lib/$b" 644 "$f" ;;
    *.sh|*.py) want "$lib/${b%.*}" 755 "$f" ;;
    *) fail "table: deploy/helpers/$b is neither .sh nor .py" ;;
  esac
done
# The Sound page's helper (named here so a missing file is noticed).
want "$lib/sound" 755 "$repo/deploy/helpers/sound.sh"
want "$lib/qft8-bridge-run" 755 "$repo/deploy/qft8-bridge-run.sh"
# The card's own name for the bridge, for the launcher and bridge-once.
want "$lib/bridge-name-default" 755 "$repo/deploy/bridge-name-default.sh"
# The card's address follows the bridge's name: the program and its unit.
want "$lib/mdns-name" 755 "$repo/deploy/mdns-name.sh"
want "$lib/bridge-precheck" 755 "$repo/deploy/qft8-bridge-precheck.sh"
want "$lib/bridge-radio" 755 "$repo/deploy/qft8-bridge-radio.sh"
want "$lib/bridge-levels" 755 "$repo/deploy/qft8-bridge-levels.sh"
want "$lib/install-qft8" 755 "$repo/scripts/install-qft8.sh"
want "$lib/bridge-env-update" 755 "$repo/scripts/bridge-env-update.sh"
want "$lib/watch-cat" 755 "$repo/scripts/watch-cat.sh"
want usr/local/sbin/remount 755 "$repo/deploy/remount.sh"
for f in "$repo"/deploy/radios/*; do want "$share/radios/$(basename "$f")" 644 "$f"; done
want "$share/qft8.sha256" 644 "$repo/deploy/qft8.sha256"
want "$share/qft8.version" 644 "$repo/deploy/qft8.version"
# Tailscale's pins, and its three helpers (installed without .sh).
want "$share/tailscale.sha256" 644 "$repo/deploy/tailscale.sha256"
want "$share/tailscale.version" 644 "$repo/deploy/tailscale.version"
want "$lib/tailscale" 755 "$repo/deploy/helpers/tailscale.sh"
want "$lib/tailscale-bind" 755 "$repo/deploy/helpers/tailscale-bind.sh"
want "$lib/tailscale-watch" 755 "$repo/deploy/helpers/tailscale-watch.sh"
# Varanny's example and ALSA file, the factory copy of its settings, and the
# licences; the five helpers are in the loop above (without .sh).
want "$share/varanny.env.example" 644 "$repo/deploy/varanny.env.example"
want "$share/varanny-asound.conf" 644 "$repo/deploy/varanny-asound.conf"
want "$share/licenses/xara-LICENSE" 644 "$repo/deploy/licenses/xara-LICENSE"
want "$share/licenses/varanny-LICENSE" 644 "$repo/deploy/licenses/varanny-LICENSE"
want "$share/licenses/THIRD-PARTY-LICENSES.txt" 644 "$repo/deploy/licenses/THIRD-PARTY-LICENSES.txt"
for n in varanny-run varanny-modem varanny-cat varanny-precheck varanny-save; do want "$lib/$n" 755 "$repo/deploy/helpers/$n.sh"; done
want "$lib/tci/link705tci/rigctld.py" 644 "$repo/tci/link705tci/rigctld.py"
# Hamlib Streaming (Experimental): the factory copy of its settings, the
# settings themselves, and the source of its announcement.
want "$share/hamlib.env.example" 644 "$repo/deploy/hamlib.env.example"
[ ! -e "$repo/deploy/avahi-hamlib.service" ] || fail "deploy/avahi-hamlib.service is still there"
[ ! -e "$root/$share/avahi-hamlib.service" ] || fail "table: Hamlib Streaming's announcement template was installed"
want etc/link705/hamlib.env 644 "$repo/deploy/hamlib.env.example"
for n in hamlib-run hamlib-precheck hamlib-announce; do want "$lib/$n" 755 "$repo/deploy/helpers/$n.sh"; done
want etc/link705/varanny.env 644 "$repo/deploy/varanny.env.example"
want "$share/readonly-extras.conf" 644 "$repo/deploy/readonly-extras.conf"
want "$share/readonly-units.conf" 644 "$repo/deploy/readonly-units.conf"
# The factory copies of the two settings files, for the factory reset.
want "$share/qft8-bridge.env.example" 644 "$repo/deploy/qft8-bridge.env.example"
want "$share/config.example.json" 644 "$repo/deploy/config.example.json"
want "$lib/factory-reset" 755 "$repo/deploy/helpers/factory-reset.sh"
want "$lib/under-clean" 755 "$repo/deploy/helpers/under-clean.sh"
want "$lib/bridge-name" 755 "$repo/deploy/helpers/bridge-name.sh"
# The card's version, for the strip at the bottom of the pages.
want "$share/version" 644 "$repo/VERSION"
(cd "$repo/web/link705web" && find . -type f ! -path '*/__pycache__/*' ! -path '*/.pytest_cache/*') | while IFS= read -r f; do
  want "opt/link705/web/link705web/${f#./}" 644 "$repo/web/link705web/$f"
done || exit 1
(cd "$repo/web/link705web" && find . -type d ! -name __pycache__ ! -name .pytest_cache) | while IFS= read -r d; do
  want "opt/link705/web/link705web/${d#./}" 755
done || exit 1
for u in qft8-bridge link705d link705-tci link705-varanny link705-hamlib link705-web link705-net link705-qft8-fetch link705-qft8-remove link705-mdns-name link705-sound-defaults \
  link705-tailscaled link705-tailscale-watch link705-tailscale-up link705-tailscale-fetch link705-update link705-update-resume link705-hat-boot; do
  want "etc/systemd/system/$u.service" 644 "$repo/deploy/$u.service"
done
# Tailscale is not removed from the pages: its removal unit is not installed.
[ ! -e "$root/etc/systemd/system/link705-tailscale-remove.service" ] || fail "table: Tailscale's removal unit is installed"
# TCIBridge (beta): the program and its licence, the stand-ins under the five
# names his program looks for on PATH, the ALSA file, the drop-in's source, the
# four helpers (also in the loop above), its service and path unit. A card that
# has not chosen it gets no drop-in; nothing of the old download is installed.
want usr/local/bin/tci-bridge 755 "$src/bin/tci-bridge"
want "$share/licenses/tcibridge-LICENSE" 644 "$repo/deploy/licenses/tcibridge-LICENSE"
tbin="$lib/tcibridge-bin"
want "$tbin/rigctld" 755 "$repo/deploy/tcibridge-bin/rigctld.py"
# The name TCIBridge looks up first for the TX-500MP (model 2060): the filter too.
want "$tbin/rigctld-tx500mp" 755 "$repo/deploy/tcibridge-bin/rigctld.py"
want "$tbin/arecord" 755 "$repo/deploy/tcibridge-bin/audio.sh"
want "$tbin/aplay" 755 "$repo/deploy/tcibridge-bin/audio.sh"
want "$tbin/amixer" 755 "$repo/deploy/tcibridge-bin/nothing.sh"
want "$tbin/avahi-publish-service" 755 "$repo/deploy/tcibridge-bin/nothing.sh"
[ "$(ls "$root/$tbin" | LC_ALL=C sort | tr '\n' ' ')" = "amixer aplay arecord avahi-publish-service rigctld rigctld-tx500mp " ] ||
  fail "table: tcibridge-bin holds $(ls "$root/$tbin" | tr '\n' ' ')"
want "$share/tcibridge-asound.conf" 644 "$repo/deploy/tcibridge-asound.conf"
want "$share/link705-tci-tcibridge.conf" 644 "$repo/deploy/link705-tci-tcibridge.conf"
want "$share/tcibridge-page.nft" 644 "$repo/deploy/tcibridge-page.nft"
want "$lib/tcibridge" 755 "$repo/deploy/helpers/tcibridge.sh"
want "$lib/tcibridge-run" 755 "$repo/deploy/helpers/tcibridge-run.sh"
want "$lib/tcibridge-ports" 755 "$repo/deploy/helpers/tcibridge-ports.sh"
want "$lib/radio-config" 755 "$repo/deploy/helpers/radio-config.py"
want "$lib/tci-page" 755 "$repo/deploy/helpers/tci-page.py"
want etc/systemd/system/link705-tci-page.service 644 "$repo/deploy/link705-tci-page.service"
want etc/systemd/system/link705-tcibridge-page.service 644 "$repo/deploy/link705-tcibridge-page.service"
want etc/systemd/system/link705-tcibridge-save.service 644 "$repo/deploy/link705-tcibridge-save.service"
want etc/systemd/system/link705-tcibridge-save.path 644 "$repo/deploy/link705-tcibridge-save.path"
for f in "$share/tcibridge.version" "$share/tcibridge.sha256" "$lib/tcibridge-unpack" \
  etc/systemd/system/link705-tcibridge-fetch.service var/lib/link705/staging-tcibridge; do
  [ ! -e "$root/$f" ] || fail "table: a fresh install made $f, a part of the old download"
done
[ ! -e "$root/etc/systemd/system/link705-tci.service.d" ] || fail "table: a fresh install made the TCI unit a drop-in folder: $(ls "$root/etc/systemd/system/link705-tci.service.d")"
[ ! -e "$root/opt/link705-tcibridge" ] || fail "table: a fresh install made /opt/link705-tcibridge"
[ ! -e "$root/etc/link705/tcibridge.json" ] || fail "table: a fresh install made tcibridge.json"
# The card's default sound levels when a USB sound device appears: the udev
# rule that starts link705-sound-defaults.service.
want etc/udev/rules.d/90-link705-sound-defaults.rules 644 "$repo/deploy/link705-sound-defaults.rules"
# Digirig Zero's own mixer service is skipped however it is started (its
# udev rule starts it whenever the hat appears, which disable does not stop).
want etc/systemd/system/digirig-zero-mixer.service.d/link705-read-only.conf 644 "$repo/deploy/digirig-zero-mixer-off.conf"
grep -q -x 'ConditionPathExists=/nonexistent/link705-digirig-zero-mixer-off' "$repo/deploy/digirig-zero-mixer-off.conf" ||
  fail "table: the drop-in for Digirig's mixer service has no condition that never holds"
# The address's unit runs again whenever avahi starts (WantedBy: started with
# it). BindsTo: once the unit has finished it is stopped when avahi stops or
# dies, and started again with avahi's next start. It never retries by itself.
mu="$repo/deploy/link705-mdns-name.service"
for l in 'BindsTo=avahi-daemon.service' 'After=avahi-daemon.service' 'WantedBy=avahi-daemon.service' \
  'Type=oneshot' 'RemainAfterExit=yes' 'TimeoutStartSec=120' 'ExecStart=/usr/local/lib/link705/mdns-name'; do
  grep -q -x "$l" "$mu" || fail "mdns unit: no line $l"
done
grep -q -E '^(Restart|PartOf)=' "$mu" && fail "mdns unit: a Restart= or PartOf= line"
ok "the address's unit: bound to avahi (stopped when avahi stops or dies once it has finished, started with it), oneshot, 120 s, no Restart="
# The sudo rule waits under a name sudo ignores until visudo has passed it
# (the system part); a files-only run never makes the live name.
want etc/sudoers.d/link705-web.unchecked 440 "$repo/deploy/link705-web.sudoers"
[ -e "$root/etc/sudoers.d/link705-web" ] && fail "table: the unchecked sudo rule is live after a files-only run"
want etc/tmpfiles.d/link705.conf 644
[ "$(grep -v '^#' "$root/etc/tmpfiles.d/link705.conf")" = 'd /run/link705 0755 root root -' ] ||
  fail "table: tmpfiles line: $(cat "$root/etc/tmpfiles.d/link705.conf")"
want var/lib/link705/staging 755
want var/lib/link705/staging-update 755
ok "every row of the table is in place with its mode, equal to its source"

# --- what goes and what does not ---
[ -n "$(find "$root/opt/link705/web" \( -name dev.py -o -name tests -o -name __pycache__ -o -name .pytest_cache \))" ] &&
  fail "web: leftovers installed: $(find "$root/opt/link705/web" \( -name dev.py -o -name tests -o -name __pycache__ -o -name .pytest_cache \))"
[ "$(ls -A "$root/opt/link705/web")" = link705web ] || fail "web: /opt/link705/web holds $(ls -A "$root/opt/link705/web")"
ok "the web tree holds no dev.py, tests, __pycache__ or .pytest_cache"

grep -q -x 'ExecStart=/usr/bin/python3 -m waitress --listen=\*:80 --threads=4 --call link705web.app:create_app' \
  "$root/etc/systemd/system/link705-web.service" || fail "web unit: ExecStart is not python3 -m waitress"
ok "the web unit starts waitress through python3 -m waitress"

# --- the settings ---
want etc/link705/config.json 640 "$repo/deploy/config.example.json"
want etc/link705/qft8-bridge.env 644 "$repo/deploy/qft8-bridge.env.example"
for k in QFT8_CAT_DEVICE QFT8_CAT_BAUD QFT8_RX_COMMAND QFT8_SOUND_CARD QFT8_LEVEL_CONTROL QFT8_CAPTURE_CONTROL \
  QFT8_SPEAKER_LEVEL QFT8_CAPTURE_LEVEL; do
  grep -q -x "$k=" "$root/etc/link705/qft8-bridge.env" || fail "settings: $k is not there and empty"
done
grep -q -x 'QFT8_BRIDGE_NAME=' "$root/etc/link705/qft8-bridge.env" || fail "settings: the bridge's name is not empty (the card's own)"
grep -q -x 'QFT8_TX_VOLUME=100' "$root/etc/link705/qft8-bridge.env" || fail "settings: QFT8_TX_VOLUME is not 100"
grep -q -i 'warning' "$tmp/err" && fail "settings: a fresh card is warned about: $(cat "$tmp/err")"
ok "config.json and the settings file are created; the settings name no radio (the radio keys empty, the bridge's name empty: the card's own, qFT8's level 100), and nothing is warned about"

# A card set up earlier keeps its settings file, every radio key in it, byte for byte.
# filled_settings <file>: the settings as on the owner's cards.
filled_settings() {
  printf '%s\n' '# Settings for qft8-bridge.service.' 'QFT8_TX_VOLUME=10' 'QFT8_BRIDGE_NAME=TX-500MP' \
    'QFT8_CAT_DEVICE=/dev/serial/by-id/usb-Silicon_Labs_CP2102N-if00-port0' 'QFT8_SPEAKER_LEVEL=100%' \
    'QFT8_CAPTURE_LEVEL=100%' 'QFT8_CAT_BAUD=9600' 'QFT8_RX_COMMAND=RX;' 'QFT8_SOUND_CARD=Device' \
    'QFT8_LEVEL_CONTROL=Speaker' 'QFT8_CAPTURE_CONTROL=Mic' > "$1"
}
root10="$tmp/root10"
fresh "$root10"; mkdir -p "$root10/etc/link705"
filled_settings "$root10/etc/link705/qft8-bridge.env"; cp "$root10/etc/link705/qft8-bridge.env" "$tmp/settings.kept"
install "$root10"
[ "$rc" -eq 0 ] || fail "kept settings: exit $rc: $(cat "$tmp/err")"
cmp -s "$tmp/settings.kept" "$root10/etc/link705/qft8-bridge.env" || fail "kept settings: changed: $(diff "$tmp/settings.kept" "$root10/etc/link705/qft8-bridge.env")"
ok "a settings file from earlier, with the radio's keys filled, is kept byte for byte"

# An older settings file that names a port but predates the radio keys keeps its RX;.
root11="$tmp/root11"
fresh "$root11"; mkdir -p "$root11/etc/link705"
printf '%s\n' 'QFT8_TX_VOLUME=10' 'QFT8_BRIDGE_NAME=TX-500MP' \
  'QFT8_CAT_DEVICE=/dev/serial/by-id/usb-Silicon_Labs_CP2102N-if00-port0' 'QFT8_SPEAKER_LEVEL=85%' > "$root11/etc/link705/qft8-bridge.env"
install "$root11"
[ "$rc" -eq 0 ] || fail "older settings with a port: exit $rc: $(cat "$tmp/err")"
for kv in 'QFT8_RX_COMMAND=RX;' 'QFT8_CAT_BAUD=9600' 'QFT8_SOUND_CARD=Device' 'QFT8_LEVEL_CONTROL=Speaker' \
  'QFT8_CAPTURE_CONTROL=Mic' 'QFT8_CAPTURE_LEVEL=100%' 'QFT8_SPEAKER_LEVEL=85%' 'QFT8_TX_VOLUME=10'; do
  grep -q -x -F "$kv" "$root11/etc/link705/qft8-bridge.env" || fail "older settings with a port: no line $kv: $(cat "$root11/etc/link705/qft8-bridge.env")"
done
grep -q -F 'added QFT8_RX_COMMAND=RX;' "$tmp/out" || fail "older settings with a port: the added RX line is not said: $(cat "$tmp/out")"
ok "an older settings file with a port and no radio keys gains RX; and the TX-500MP's other former values, said on the output"

# --- the access point ---
want "$ap" 600
grep -q -x "$ap_ssid" "$root/$ap" || fail "ap: not Link-705: $(cat "$root/$ap")"
grep -q -x "$ap_uuid_line" "$root/$ap" || fail "ap: no fixed uuid line"
ok "the access point's file is created with Link-705"

# --- fstab ---
cmp -s "$root/etc/fstab.link705-orig" <(printf '%s\n' "$stock_fstab") || fail "fstab: the original is not kept: $(cat "$root/etc/fstab.link705-orig")"
grep -q -E '^PARTUUID=1234abcd-02 +/ +ext4 +defaults,noatime,ro ' "$root/etc/fstab" || fail "fstab: / not read-only: $(cat "$root/etc/fstab")"
grep -q -E '^PARTUUID=1234abcd-01 +/boot/firmware +vfat +defaults,ro ' "$root/etc/fstab" || fail "fstab: /boot/firmware not read-only"
grep -q '^tmpfs /var/log tmpfs' "$root/etc/fstab" || fail "fstab: no /var/log in memory"
cp "$root/etc/fstab" "$tmp/fstab.1"
ok "fstab is converted and the original kept as fstab.link705-orig"

# --- resolv.conf ---
[ -L "$root/etc/resolv.conf" ] || fail "resolv.conf: not a link"
[ "$(readlink "$root/etc/resolv.conf")" = /run/NetworkManager/resolv.conf ] || fail "resolv.conf: points to $(readlink "$root/etc/resolv.conf")"
[ "$(cat "$root/etc/resolv.conf.link705-orig")" = 'nameserver 192.168.1.1' ] || fail "resolv.conf: the original is not kept"
ok "resolv.conf: the plain file is kept as resolv.conf.link705-orig and becomes a link to NetworkManager's copy in /run"

# --- the sudo rule ---
rules=$(grep -v -E '^[[:space:]]*(#|$)' "$root/etc/sudoers.d/link705-web.unchecked")
ts_prefix='link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/tailscale'
# Tailscale's helper is the one with arguments fixed here, each verb the pages
# use and no other: "tailscale reset" alone frees SSH from its lock.
ts_rules=$(printf '%s\n' "$rules" | grep -E '/tailscale( |$)')
ts_want=$(for v in on off connect check start-install; do echo "$ts_prefix $v"; done)
[ "$ts_rules" = "$ts_want" ] || fail "sudo: the helper's lines are not exactly the five verbs: $ts_rules"
printf '%s\n' "$rules" | grep -q -x "$ts_prefix" && fail "sudo: a line names the tailscale helper with no argument"
for v in reset save lock-ssh ssh-filter filter up restore set-name install remove start-remove update; do
  printf '%s\n' "$rules" | grep -q -E "/tailscale $v( |\$)" && fail "sudo: a line names tailscale $v"
done
# The other helpers are bare paths (each checks its own arguments).
# The radio helper's two verbs: save with the tab's values, detect with nothing.
ra_prefix='link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/radio'
ra_rules=$(printf '%s\n' "$rules" | grep -E '/radio( |$)')
ra_want=$(printf '%s\n' "$ra_prefix save *" "$ra_prefix detect")
[ "$ra_rules" = "$ra_want" ] || fail "sudo: the radio helper's lines are not exactly its two: $ra_rules"
# The update helper's lines are fixed the same way: check, start, on, off,
# betas-on and betas-off, no other.
up_prefix='link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/update'
up_rules=$(printf '%s\n' "$rules" | grep -E '/update( |$)')
up_want=$(for v in check start on off betas-on betas-off; do echo "$up_prefix $v"; done)
[ "$up_rules" = "$up_want" ] || fail "sudo: the update helper's lines are not exactly its six verbs: $up_rules"
# TCIBridge's helper the same way: the two verbs of the TCI tab, no other
# (save is its path unit's, reset the factory reset's).
tb_prefix='link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/tcibridge'
tb_rules=$(printf '%s\n' "$rules" | grep -E '/tcibridge( |$)')
tb_want=$(for v in use-link705 use-tcibridge; do echo "$tb_prefix $v"; done)
[ "$tb_rules" = "$tb_want" ] || fail "sudo: the tcibridge helper's lines are not exactly its two verbs: $tb_rules"
printf '%s\n' "$rules" | grep -q -E '/tcibridge-(run|ports|config|unpack)' && fail "sudo: a line names one of TCIBridge's inner helpers"
others=$(printf '%s\n' "$rules" | grep -v -E '/(tailscale|gps|update|tcibridge|radio)( |$)')
[ "$(printf '%s\n' "$others" | wc -l | tr -d ' ')" = 11 ] || fail "sudo: not eleven other rules: $others"
printf '%s\n' "$others" | grep -v -q -E '^link705web ALL=\(root\) NOPASSWD: /usr/local/lib/link705/[a-z0-9-]+$' &&
  fail "sudo: a line of another form: $(printf '%s\n' "$others" | grep -v -E '^link705web ALL=\(root\) NOPASSWD: /usr/local/lib/link705/[a-z0-9-]+$')"
names=$(printf '%s\n' "$others" | sed 's|.*/||' | LC_ALL=C sort | tr '\n' ' ')
[ "$names" = "bridge-name bridge-password card-state factory-reset power qft8-fetch set-mode sound ssh-login varanny-save wifi " ] || fail "sudo: helpers named: $names"
for n in $names tailscale update tcibridge radio; do [ -x "$root/$lib/$n" ] || fail "sudo: $n is not in the tree"; done
# The real visudo, if the machine has one (the fake is first on PATH).
real_visudo=$(PATH=${PATH#"$tmp/bin:"} command -v visudo 2>/dev/null || true)
if [ -n "$real_visudo" ]; then
  "$real_visudo" -cf "$repo/deploy/link705-web.sudoers" >/dev/null 2>&1 || fail "sudo: visudo refuses the file: $("$real_visudo" -cf "$repo/deploy/link705-web.sudoers" 2>&1)"
  ok "visudo -cf passes the sudoers file"
else
  echo "skip - visudo is not on this machine: the sudoers file was not checked with it"
fi
ok "the sudo rule: eleven lines of the one form, the radio helper with exactly save * and detect, the tcibridge helper with exactly two verbs, the update helper with its six verbs, the gps helper with its five (four switch verbs and port *) and the tailscale helper with exactly five verbs (no bare helper, no reset, save, lock-ssh, ssh-filter, filter, up, restore, set-name, install, remove, start-remove), each helper in the tree; radio-save and find-ports (Initialize, hidden) not among them"

# --- GPS: the sudo lines (Task 6) ---
gps_prefix='link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/gps'
gps_rules=$(printf '%s\n' "$rules" | grep -E '/gps( |$)')
gps_want=$(printf '%s\n' "$gps_prefix on" "$gps_prefix off" "$gps_prefix timeserver-on" "$gps_prefix timeserver-off" "$gps_prefix port *")
[ "$gps_rules" = "$gps_want" ] || fail "sudoers_has_gps_verbs: the gps lines are not exactly the five: $gps_rules"
printf '%s\n' "$rules" | grep -q -E '/gps( *|\*)$' && fail "sudoers_has_gps_verbs: a line names gps with no verb or a bare wildcard"
printf '%s\n' "$rules" | grep -E '/gps ' | grep -v -E ' (on|off|timeserver-on|timeserver-off|port \*)$' && fail "sudoers_has_gps_verbs: another verb"
for n in gps gps-run gps-i2c gps-boot; do [ -x "$root/$lib/$n" ] || fail "sudoers_has_gps_verbs: $n is not in the tree"; done
ok "sudoers_has_gps_verbs: gps on, off, timeserver-on, timeserver-off and port *, and no other gps line"

# --- GPS: units, masks, udev, chrony, modules ---
for u in link705-gpsd link705-gps-i2c@ link705-gps-hotplug@; do
  want "etc/systemd/system/$u.service" 644 "$repo/deploy/$u.service"
done
want etc/udev/rules.d/60-gpsd.rules 644 "$repo/deploy/gpsd-no-hotplug.rules"
want etc/udev/rules.d/90-link705-gps.rules 644 "$repo/deploy/link705-gps.rules"
want etc/default/gpsd 644 "$repo/deploy/gpsd.default"
want "$share/avahi-gpsd.service" 644 "$repo/deploy/avahi-gpsd.service"
want "$share/avahi-ntp.service" 644 "$repo/deploy/avahi-ntp.service"
want "$share/avahi-tci.service" 644 "$repo/deploy/avahi-tci.service"
want "$share/nm-dnsmasq-ntp.conf" 644 "$repo/deploy/nm-dnsmasq-ntp.conf"
want etc/modules-load.d/link705-i2c.conf 644 "$repo/deploy/modules-i2c.conf"
grep -q -x 'i2c-dev' "$root/etc/modules-load.d/link705-i2c.conf" || fail "modules: i2c-dev is not named"
grep -q -x 'After=systemd-modules-load.service' "$repo/deploy/link705-gps-i2c@.service" || fail "gps-i2c@: no After=systemd-modules-load.service"
[ -s "$repo/deploy/gpsd-no-hotplug.rules" ] && grep -v -q -E '^[[:space:]]*(#|$)' "$repo/deploy/gpsd-no-hotplug.rules" && fail "udev_override_present: the override has a rule in it"
ok "udev_override_present: 60-gpsd.rules (the empty override), the card's own rule, /etc/default/gpsd, the share files and modules-load are in place"
want etc/chrony/chrony.conf 644 "$repo/deploy/chrony.conf"
want etc/systemd/system/chrony.service.d/link705.conf 644 "$repo/deploy/chrony-link705.conf"
ok "chrony_conf_installed: chrony.conf and its drop-in"
# chrony.service has User=_chrony and only its ExecStart runs as root (`!`): the
# drop-in's ExecStartPre must say `+`, or it runs as _chrony and cannot write
# /run/link705/chrony, and chrony does not start on any card.
grep -q -x 'ExecStartPre=+/usr/local/lib/link705/gps chrony-conf' "$root/etc/systemd/system/chrony.service.d/link705.conf" \
  || fail "chrony_dropin_runs_as_root: the installed drop-in's ExecStartPre has no '+': $(cat "$root/etc/systemd/system/chrony.service.d/link705.conf")"
ok "chrony_dropin_runs_as_root: ExecStartPre=+ (full privileges, not chrony.service's User=_chrony)"

# chrony.conf: a Debian one is kept once as .link705-orig, never twice
rootc="$tmp/rootc"; fresh "$rootc"
mkdir -p "$rootc/etc/chrony"; printf 'pool 2.debian.pool.ntp.org iburst\n' > "$rootc/etc/chrony/chrony.conf"
install "$rootc"
[ "$rc" -eq 0 ] || fail "chrony_conf_installed_orig_kept: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$rootc/etc/chrony/chrony.conf.link705-orig")" = 'pool 2.debian.pool.ntp.org iburst' ] || fail "chrony_conf_installed_orig_kept: the original is not kept"
cmp -s "$repo/deploy/chrony.conf" "$rootc/etc/chrony/chrony.conf" || fail "chrony_conf_installed_orig_kept: not replaced"
install "$rootc"
[ "$rc" -eq 0 ] || fail "chrony_conf_installed_orig_kept: second run exit $rc"
[ "$(cat "$rootc/etc/chrony/chrony.conf.link705-orig")" = 'pool 2.debian.pool.ntp.org iburst' ] || fail "chrony_conf_installed_orig_kept: the original was overwritten by the second run"
fresh "$rootc"; install "$rootc"
[ ! -e "$rootc/etc/chrony/chrony.conf.link705-orig" ] || fail "chrony_conf_installed_orig_kept: an original made out of nothing"
ok "chrony_conf_installed_orig_kept: Debian's chrony.conf is kept once as .link705-orig; none made when there was none"

# the boot files
bstock_config='dtparam=audio=on
[all]
arm_boost=1'
bstock_cmdline='console=serial0,115200 console=tty1 root=PARTUUID=1234abcd-02 rootfstype=ext4 rootwait'
rootb="$tmp/rootb"; fresh "$rootb"
mkdir -p "$rootb/boot/firmware"
printf '%s\n' "$bstock_config" > "$rootb/boot/firmware/config.txt"
printf '%s\n' "$bstock_cmdline" > "$rootb/boot/firmware/cmdline.txt"
install "$rootb"
[ "$rc" -eq 0 ] || fail "boot_files_rewritten_with_orig_kept: exit $rc: $(cat "$tmp/err")"
cmp -s "$rootb/boot/firmware/config.txt.link705-orig" <(printf '%s\n' "$bstock_config") || fail "boot_files: config.txt original not kept"
grep -q -x 'dtoverlay=pps-gpio,gpiopin=4,pull=down' "$rootb/boot/firmware/config.txt" || fail "boot_files: no PPS overlay: $(cat "$rootb/boot/firmware/config.txt")"
grep -q -x 'dtoverlay=i2c-gpio,bus=3,i2c_gpio_sda=5,i2c_gpio_scl=6' "$rootb/boot/firmware/config.txt" || fail "boot_files: no i2c-gpio overlay"
grep -q 'enable_uart' "$rootb/boot/firmware/config.txt" && fail "boot_files: the UART turned on"
# cmdline.txt is not the GPS's: left as it is, no original made
cmp -s "$rootb/boot/firmware/cmdline.txt" <(printf '%s\n' "$bstock_cmdline") || fail "boot_files: cmdline.txt changed: $(cat "$rootb/boot/firmware/cmdline.txt")"
[ ! -e "$rootb/boot/firmware/cmdline.txt.link705-orig" ] || fail "boot_files: a cmdline.txt original made"
cp "$rootb/boot/firmware/config.txt" "$tmp/b.config"; cp "$rootb/boot/firmware/cmdline.txt" "$tmp/b.cmdline"
install "$rootb"
cmp -s "$tmp/b.config" "$rootb/boot/firmware/config.txt" || fail "boot_files: a second run changed config.txt"
cmp -s "$tmp/b.cmdline" "$rootb/boot/firmware/cmdline.txt" || fail "boot_files: a second run changed cmdline.txt"
cmp -s "$rootb/boot/firmware/config.txt.link705-orig" <(printf '%s\n' "$bstock_config") || fail "boot_files: config.txt original lost on the second run"
ls "$rootb/boot/firmware" | grep -q 'link705-new' && fail "boot_files: a temp file is left"
ok "boot_files_rewritten_with_orig_kept: config.txt rewritten, its original kept once, cmdline.txt untouched, a second run changes nothing"

# an empty cmdline.txt is left alone, and nothing is said of it
rooty="$tmp/rooty"; fresh "$rooty"; mkdir -p "$rooty/boot/firmware"
printf '%s\n' "$bstock_config" > "$rooty/boot/firmware/config.txt"
: > "$rooty/boot/firmware/cmdline.txt"
install "$rooty"
[ "$rc" -eq 0 ] || fail "boot refused: exit $rc: $(cat "$tmp/err")"
[ ! -s "$rooty/boot/firmware/cmdline.txt" ] && [ ! -e "$rooty/boot/firmware/cmdline.txt.link705-orig" ] || fail "boot refused: empty cmdline.txt was touched"
grep -q 'cmdline.txt' "$tmp/err" && fail "boot: cmdline.txt spoken of: $(cat "$tmp/err")"
grep -q -x 'dtoverlay=pps-gpio,gpiopin=4,pull=down' "$rooty/boot/firmware/config.txt" || fail "boot: config.txt (a good file) was not done"
ok "an empty cmdline.txt is left alone, unmentioned; config.txt is still done"
rootn="$tmp/rootn"; fresh "$rootn"; install "$rootn"
[ "$rc" -eq 0 ] && [ ! -e "$rootn/boot/firmware/config.txt" ] || fail "no boot files: exit $rc or a file made"
ok "a card with no /boot/firmware files makes none"

# gps_device_migrated_once
rootm="$tmp/rootm"; fresh "$rootm"
mkdir -p "$rootm/etc/link705"
mkdir -p "$rootm/dev/serial/by-id"; : > "$rootm/dev/ttyACM3"; ln -s ../../ttyACM3 "$rootm/dev/serial/by-id/usb-u-blox_x-if00"
printf '{"cat_device": "", "gps_device": "/dev/serial/by-id/usb-u-blox_x-if00"}\n' > "$rootm/etc/link705/config.json"
install "$rootm"
[ "$rc" -eq 0 ] || fail "gps_device_migrated_once: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$rootm/etc/link705/gps.env")" = 'GPS_PORT=/dev/serial/by-id/usb-u-blox_x-if00' ] || fail "gps_device_migrated_once: gps.env: $(cat "$rootm/etc/link705/gps.env" 2>&1)"
[ "$(mode "$rootm/etc/link705/gps.env")" = 644 ] || fail "gps_device_migrated_once: mode"
printf 'GPS_PORT=/dev/ttyACM9\n' > "$rootm/etc/link705/gps.env"
install "$rootm"
[ "$(cat "$rootm/etc/link705/gps.env")" = 'GPS_PORT=/dev/ttyACM9' ] || fail "gps_device_migrated_once: an existing gps.env was overwritten"
for cj in '{"gps_device": ""}' '{"gps_device": 5}' '{}' 'not json {'; do
  rootm="$tmp/rootm2"; fresh "$rootm"; mkdir -p "$rootm/etc/link705"; printf '%s\n' "$cj" > "$rootm/etc/link705/config.json"
  install "$rootm"
  [ "$rc" -eq 0 ] || fail "gps_device_migrated_once: '$cj': exit $rc: $(cat "$tmp/err")"
  [ ! -e "$rootm/etc/link705/gps.env" ] || fail "gps_device_migrated_once: '$cj': a gps.env was made"
done
# a gps_device that is the radio's own CAT port (cat_device, radio.json, the bridge's) is not carried over
for radio_in in 'config.json|{"cat_device": "/dev/serial/by-id/usb-cp-if00", "gps_device": "/dev/serial/by-id/usb-cp-if00"}' \
  'radio.json|{"serial_port": "/dev/serial/by-id/usb-cp-if00"}' 'qft8-bridge.env|QFT8_CAT_DEVICE=/dev/serial/by-id/usb-cp-if00'; do
  rootm="$tmp/rootm4"; fresh "$rootm"; mkdir -p "$rootm/etc/link705" "$rootm/dev/serial/by-id"
  : > "$rootm/dev/ttyUSB0"; ln -s ../../ttyUSB0 "$rootm/dev/serial/by-id/usb-cp-if00"
  printf '{"gps_device": "/dev/serial/by-id/usb-cp-if00"}\n' > "$rootm/etc/link705/config.json"
  printf '%s\n' "${radio_in#*|}" > "$rootm/etc/link705/${radio_in%%|*}"
  install "$rootm"
  [ "$rc" -eq 0 ] || fail "gps_device_migrated_once: radio port ($radio_in): exit $rc: $(cat "$tmp/err")"
  [ ! -e "$rootm/etc/link705/gps.env" ] || fail "gps_device_migrated_once: a radio's port was carried over ($radio_in): $(cat "$rootm/etc/link705/gps.env")"
  grep -q 'was not carried over' "$tmp/out" || fail "gps_device_migrated_once: nothing said ($radio_in)"
done
rootm="$tmp/rootm3"; fresh "$rootm"; install "$rootm"
[ ! -e "$rootm/etc/link705/gps.env" ] || fail "gps_device_migrated_once: the example config made a gps.env"
ok "gps_device_migrated_once: a non-empty gps_device becomes GPS_PORT= once; an existing gps.env, an empty or odd value, or an unreadable config.json leaves none and does not fail"
[ ! -e "$root/etc/link705/gps" ] && [ ! -e "$root/etc/link705/timeserver" ] || fail "the installer wrote a switch"
ok "the installer leaves both switches alone"

# --- nothing that changes a running system ---
grep -q -E '^(apt-get|dpkg-query|useradd|usermod|groupadd|loginctl|visudo|systemctl|systemd-tmpfiles|nmcli|findmnt|mount|umount|amixer|alsactl|chown|pkill|udevadm) ' "$tmp/calls" &&
  fail "files-only: called $(calls)"
ok "--files-only --root calls none of apt-get, useradd, systemctl, nmcli, loginctl, visudo, findmnt, mount, pkill, udevadm"

# --- the sound devices the owner saved (sound-saved) ---
saved=etc/link705/sound-saved
want "$saved" 644
[ -s "$root/$saved" ] && fail "sound-saved: a fresh card's is not empty: $(cat "$root/$saved")"
grep -q 'stored before' "$tmp/out" && fail "sound-saved: a fresh card's empty file is said as an upgrade: $(grep sound-saved "$tmp/out")"
ok "a fresh card gets an empty sound-saved (0644): every USB sound device gets the card's defaults"

r2="$tmp/root-saved"
fresh "$r2"; mkdir -p "$r2/etc/link705" "$r2/var/lib/alsa"
printf 'Device\nnot an id!' > "$r2/$saved"; chmod 600 "$r2/$saved"
printf 'state.Other {\n}\n' > "$r2/var/lib/alsa/asound.state"
cp -p "$r2/$saved" "$tmp/saved.before"
install "$r2"
[ "$rc" -eq 0 ] || fail "sound-saved kept: exit $rc: $(cat "$tmp/err")"
cmp -s "$r2/$saved" "$tmp/saved.before" || fail "sound-saved kept: changed: $(cat "$r2/$saved")"
[ "$(mode "$r2/$saved")" = 644 ] || fail "sound-saved kept: mode $(mode "$r2/$saved"), not 644 (the bridge, as qft8, must read it)"
ok "an existing sound-saved is kept byte for byte, whatever asound.state holds, and made 0644 again"

# A sound-saved that is a link, or not a regular file: left alone (its
# target's mode unchanged), said in one line, and the install goes on.
mkdir -p "$tmp/elsewhere"
printf 'Device\n' > "$tmp/elsewhere/list"; chmod 600 "$tmp/elsewhere/list"
fresh "$r2"; mkdir -p "$r2/etc/link705"
ln -s "$tmp/elsewhere/list" "$r2/$saved"
install "$r2"
[ "$rc" -eq 0 ] || fail "sound-saved a link: exit $rc: $(cat "$tmp/err")"
[ "$(mode "$tmp/elsewhere/list")" = 600 ] || fail "sound-saved a link: its target's mode changed to $(mode "$tmp/elsewhere/list")"
[ -L "$r2/$saved" ] || fail "sound-saved a link: no longer a link"
[ "$(cat "$tmp/out" "$tmp/err" | grep -c 'sound-saved')" = 1 ] && grep -h 'sound-saved' "$tmp/out" "$tmp/err" | grep -q 'as it is: it is a link' ||
  fail "sound-saved a link: not said in one line: $(cat "$tmp/out" "$tmp/err")"
fresh "$r2"; mkdir -p "$r2/etc/link705"
ln -s "$tmp/elsewhere/nothing-here" "$r2/$saved"
install "$r2"
[ "$rc" -eq 0 ] || fail "sound-saved a dangling link: exit $rc: $(cat "$tmp/err")"
[ -L "$r2/$saved" ] && [ ! -e "$tmp/elsewhere/nothing-here" ] || fail "sound-saved a dangling link: changed"
fresh "$r2"; mkdir -p "$r2/$saved"
install "$r2"
[ "$rc" -eq 0 ] || fail "sound-saved a directory: exit $rc: $(cat "$tmp/err")"
[ -d "$r2/$saved" ] || fail "sound-saved a directory: changed"
ok "a sound-saved that is a link (to a file elsewhere, or dangling) or a directory is left as it is, its target's mode unchanged, said in one line; the install goes on, exit 0"

fresh "$r2"; mkdir -p "$r2/var/lib/alsa"
printf '%s\n' 'state.Device {' '\tcontrol.1 {' '\t\tiface MIXER' "\t\tname 'Speaker Playback Volume'" '\t}' '}' \
  'state.Headset_2 {' '}' ' state.Indented {' '# state.Comment {' 'state.bad-id {' 'state.Device {' 'xstate.Other {' > "$r2/var/lib/alsa/asound.state"
install "$r2"
[ "$rc" -eq 0 ] || fail "upgrade: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$r2/$saved")" = $'Device\nHeadset_2' ] || fail "upgrade: sound-saved holds $(cat "$r2/$saved")"
[ "$(mode "$r2/$saved")" = 644 ] || fail "upgrade: mode $(mode "$r2/$saved")"
[ "$(grep -c 'sound-saved' "$tmp/out")" = 1 ] && grep -q 'stored before' "$tmp/out" || fail "upgrade: not said in one line: $(cat "$tmp/out")"
ok "an upgrade (no sound-saved, an asound.state): every card id with a section at a line's start, once each, nothing else; said in one line"

# --- TCIBridge chosen: an update replaces its drop-in, removes the download ---
tbd_of() { echo "$1/etc/systemd/system/link705-tci.service.d"; }
# old_download <root>: what a card of 1.5-beta9 or earlier has, with TCIBridge
# downloaded and chosen, and a radio saved.
old_download() {
  local d="$1/opt/link705-tcibridge/1.0.6-link705.1"
  mkdir -p "$d/hamlib/bin" "$(tbd_of "$1")" "$1/$lib" "$1/$share" "$1/var/lib/link705/staging-tcibridge/half" "$1/etc/link705"
  echo 'his program' > "$d/tci-bridge"; chmod 755 "$d/tci-bridge"
  ln -s 1.0.6-link705.1 "$1/opt/link705-tcibridge/current"
  echo 'an earlier release wrote this' > "$(tbd_of "$1")/tcibridge.conf"; chmod 600 "$(tbd_of "$1")/tcibridge.conf"
  echo old > "$1/etc/systemd/system/link705-tcibridge-fetch.service"
  echo old > "$1/$lib/tcibridge-unpack"
  echo old > "$1/$share/tcibridge.version"; echo old > "$1/$share/tcibridge.sha256"
  echo part > "$1/var/lib/link705/staging-tcibridge/half/file"
  printf '{"rig_model": 2060,   "baud_rate": 9600}' > "$1/etc/link705/radio.json"; chmod 644 "$1/etc/link705/radio.json"
}
# download_gone <root> <case>: every part of the download is gone and said, the
# drop-in is this release's and the saved radio is as it was.
download_gone() {
  local f
  for f in etc/systemd/system/link705-tcibridge-fetch.service "$lib/tcibridge-unpack" "$share/tcibridge.version" \
    "$share/tcibridge.sha256" var/lib/link705/staging-tcibridge opt/link705-tcibridge; do
    [ ! -e "$1/$f" ] && [ ! -L "$1/$f" ] || fail "$2: $f is left"
    case "$f" in
      opt/*) grep -q -x -F "removed $1/$f (TCIBridge now comes with the card's software)" "$tmp/out" ;;
      *) grep -q -x -F "removed $1/$f" "$tmp/out" ;;
    esac || fail "$2: the removal of $f is not said: $(cat "$tmp/out")"
  done
  cmp -s "$repo/deploy/link705-tci-tcibridge.conf" "$(tbd_of "$1")/tcibridge.conf" || fail "$2: the drop-in is not this release's: $(cat "$(tbd_of "$1")/tcibridge.conf")"
  [ "$(mode "$(tbd_of "$1")/tcibridge.conf")" = 644 ] || fail "$2: the drop-in has mode $(mode "$(tbd_of "$1")/tcibridge.conf")"
  [ "$(cat "$1/etc/link705/radio.json")" = '{"rig_model": 2060,   "baud_rate": 9600}' ] || fail "$2: radio.json changed: $(cat "$1/etc/link705/radio.json")"
  cmp -s "$src/bin/tci-bridge" "$1/usr/local/bin/tci-bridge" || fail "$2: the card has not this release's tci-bridge"
}
tb="$tmp/tbroot"
fresh "$tb"; old_download "$tb"; install "$tb"
[ "$rc" -eq 0 ] || fail "tcibridge: exit $rc: $(cat "$tmp/err")"
download_gone "$tb" tcibridge
before=$(listing "$tb")
install "$tb"
[ "$rc" -eq 0 ] && [ "$(listing "$tb")" = "$before" ] || fail "tcibridge: a second run changed something"
grep -q 'tcibridge.*removed\|^removed .*tcibridge' "$tmp/out" && fail "tcibridge: a second run says it removed something: $(grep removed "$tmp/out")"
# A link there is not the choice (set-mode and the pages agree): left as it is.
tbd=$(tbd_of "$tb")
rm -f "$tbd/tcibridge.conf"; echo elsewhere > "$tmp/elsewhere.conf"; ln -s "$tmp/elsewhere.conf" "$tbd/tcibridge.conf"
install "$tb"
[ -L "$tbd/tcibridge.conf" ] && [ "$(cat "$tmp/elsewhere.conf")" = elsewhere ] || fail "tcibridge: a drop-in that is a link was replaced or written through"
ok "TCIBridge chosen: the downloaded copy, its unit, unpacker, pins and staging are removed and said, the drop-in becomes this release's (644), radio.json is untouched; a second run changes nothing; a drop-in that is a link is left alone"

# The old folder, or the old staging, as a link: the link goes, nothing behind it.
tl="$tmp/tlroot"; fresh "$tl"; mkdir -p "$tl/opt" "$tl/var/lib/link705" "$tmp/tb-outside/sub"; echo keep > "$tmp/tb-outside/sub/f"
ln -s "$tmp/tb-outside" "$tl/opt/link705-tcibridge"; ln -s "$tmp/tb-outside" "$tl/var/lib/link705/staging-tcibridge"
outside_before=$(listing "$tmp/tb-outside")
install "$tl"
[ "$rc" -eq 0 ] || fail "tcibridge, links: exit $rc: $(cat "$tmp/err")"
[ ! -e "$tl/opt/link705-tcibridge" ] && [ ! -L "$tl/opt/link705-tcibridge" ] || fail "tcibridge, links: /opt/link705-tcibridge is left"
[ ! -e "$tl/var/lib/link705/staging-tcibridge" ] && [ ! -L "$tl/var/lib/link705/staging-tcibridge" ] || fail "tcibridge, links: the staging link is left"
[ "$(listing "$tmp/tb-outside")" = "$outside_before" ] && [ "$(cat "$tmp/tb-outside/sub/f")" = keep ] || fail "tcibridge, links: something behind a link was removed"
ok "/opt/link705-tcibridge and the old staging as links to a folder elsewhere: the links are removed, nothing behind them"

# A stage without tci-bridge (put together by hand).
nsrc="$tmp/no-bridge-src"; cp -R "$src" "$nsrc"; rm -f "$nsrc/bin/tci-bridge"
no_bridge() { bash "$nsrc/scripts/install-card.sh" --files-only --root "$1" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
refusal="install-card: this card's TCI server is TCIBridge, and this install has no tci-bridge: run this from the directory make card-install fills"
no_line="TCIBridge's program (tci-bridge) is not in this install: TCIBridge cannot be chosen on a card that does not have it already."
# TCIBridge chosen and no program in /usr/local/bin (nor one that can run).
for prog in none not-executable; do
  nb="$tmp/nbroot"; fresh "$nb"; old_download "$nb"
  if [ "$prog" = not-executable ]; then mkdir -p "$nb/usr/local/bin"; echo x > "$nb/usr/local/bin/tci-bridge"; chmod 644 "$nb/usr/local/bin/tci-bridge"; fi
  before=$(listing "$nb")
  no_bridge "$nb"
  [ "$rc" -eq 1 ] || fail "no tci-bridge, $prog: exit $rc, not 1"
  grep -q -x -F "$refusal" "$tmp/err" || fail "no tci-bridge, $prog: the refusal: $(cat "$tmp/err")"
  [ "$(listing "$nb")" = "$before" ] || fail "no tci-bridge, $prog: the card was changed"
  [ ! -s "$tmp/calls" ] || fail "no tci-bridge, $prog: something was called: $(calls)"
done
ok "a stage without tci-bridge, on a card whose choice is TCIBridge and that has no program in /usr/local/bin: refused, naming it, before anything is changed"
# The card has the program already: installed, the program kept, the download removed.
nb="$tmp/nbroot"; fresh "$nb"; old_download "$nb"; mkdir -p "$nb/usr/local/bin"
echo 'of an earlier install' > "$nb/usr/local/bin/tci-bridge"; chmod 755 "$nb/usr/local/bin/tci-bridge"
no_bridge "$nb"
[ "$rc" -eq 0 ] || fail "no tci-bridge, card has it: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c -x -F "$no_line" "$tmp/out")" = 1 ] || fail "no tci-bridge, card has it: not said once: $(cat "$tmp/out")"
[ "$(cat "$nb/usr/local/bin/tci-bridge")" = 'of an earlier install' ] || fail "no tci-bridge, card has it: the program changed"
[ ! -e "$nb/opt/link705-tcibridge" ] || fail "no tci-bridge, card has it: the old folder is left"
ok "a stage without tci-bridge on a card that has the program: installed, said in one line, the program kept, the old folder removed"
# No choice (none, or a drop-in that is a link) and no program: installed, the
# line said, and the old folder stays, since nothing has taken its place.
for choice in none link; do
  nb="$tmp/nbroot"; fresh "$nb"; old_download "$nb"; rm -f "$(tbd_of "$nb")/tcibridge.conf"
  [ "$choice" = none ] || ln -s "$tmp/elsewhere.conf" "$(tbd_of "$nb")/tcibridge.conf"
  no_bridge "$nb"
  [ "$rc" -eq 0 ] || fail "no tci-bridge, choice $choice: exit $rc: $(cat "$tmp/err")"
  grep -q -x -F "$no_line" "$tmp/out" || fail "no tci-bridge, choice $choice: not said: $(cat "$tmp/out")"
  [ -f "$nb/opt/link705-tcibridge/current/tci-bridge" ] || fail "no tci-bridge, choice $choice: the old folder was removed with no program to take its place"
done
ok "a stage without tci-bridge on a card without the choice installs and says so; the old folder stays while there is no program in /usr/local/bin"

# --- a second run ---
listing "$root" > "$tmp/list.1"
: > "$tmp/calls"
install "$root"
[ "$rc" -eq 0 ] || fail "second run: exit $rc: $(cat "$tmp/err")"
listing "$root" > "$tmp/list.2"
diff "$tmp/list.1" "$tmp/list.2" > "$tmp/diff" || fail "second run changed: $(cat "$tmp/diff")"
cmp -s "$tmp/fstab.1" "$root/etc/fstab" || fail "second run: fstab changed"
cmp -s "$root/etc/fstab.link705-orig" <(printf '%s\n' "$stock_fstab") || fail "second run: fstab.link705-orig changed"
grep -q -E '^(apt-get|useradd|loginctl|visudo|systemctl|nmcli|mount) ' "$tmp/calls" && fail "second run: called $(calls)"
ok "a second run changes no file at all, fstab and fstab.link705-orig included"

# --- hand changes are kept ---
sed 's|"cat_device": ""|"cat_device": "/dev/serial/by-id/usb-test"|' "$root/etc/link705/config.json" > "$tmp/c" &&
  cat "$tmp/c" > "$root/etc/link705/config.json"
cp "$root/etc/link705/config.json" "$tmp/config.1"
install "$root"
[ "$rc" -eq 0 ] || fail "after a config change: exit $rc"
cmp -s "$tmp/config.1" "$root/etc/link705/config.json" || fail "config: the hand change was undone: $(cat "$root/etc/link705/config.json")"
ok "a second run after changing cat_device by hand leaves the change in place"

printf 'correct horse\n' | LINK705_ROOT="$root" LINK705_LIB="$root/$lib" LINK705_RUN="$tmp/run" \
  bash "$root/$lib/wifi" ap-save MyCard >/dev/null 2>"$tmp/err" || fail "ap-save: $(cat "$tmp/err")"
grep -q -x 'ssid=77;121;67;97;114;100;' "$root/$ap" || fail "ap-save did not write MyCard"
cp "$root/$ap" "$tmp/ap.saved"
install "$root"
[ "$rc" -eq 0 ] || fail "after ap-save: exit $rc"
cmp -s "$tmp/ap.saved" "$root/$ap" || fail "ap: the saved network was replaced: $(cat "$root/$ap")"
ok "a second run after wifi ap-save leaves the changed access point"

# An access point file from before pmf=1 (a changed name and password kept):
# the line goes in after key-mgmt=wpa-psk, and nothing else changes.
grep -q -x 'pmf=1' "$tmp/ap.saved" || fail "pmf: ap-save wrote no pmf=1 line"
grep -v -x 'pmf=1' "$tmp/ap.saved" > "$root/$ap"; chmod 600 "$root/$ap"
cmp -s "$tmp/ap.saved" "$root/$ap" && fail "pmf: the older file still has the line"
install "$root"
[ "$rc" -eq 0 ] || fail "pmf: exit $rc: $(cat "$tmp/err")"
cmp -s "$tmp/ap.saved" "$root/$ap" || fail "pmf: the file is not the older one with pmf=1 after key-mgmt: $(cat "$root/$ap")"
[ "$(mode "$root/$ap")" = 600 ] || fail "pmf: mode $(mode "$root/$ap")"
ls -A "$(dirname "$root/$ap")" | grep -q -v -x -F "$(basename "$ap")" && fail "pmf: a file is left beside it: $(ls -A "$(dirname "$root/$ap")")"
grep -q 'pmf=1' "$tmp/out" || fail "pmf: not said: $(cat "$tmp/out")"
install "$root"
[ "$rc" -eq 0 ] || fail "pmf, second run: exit $rc"
cmp -s "$tmp/ap.saved" "$root/$ap" || fail "pmf, second run: changed: $(cat "$root/$ap")"
grep -q 'pmf=1' "$tmp/out" && fail "pmf, second run: said it added the line again: $(cat "$tmp/out")"
grep -v -x -E 'pmf=1|key-mgmt=wpa-psk' "$tmp/ap.saved" > "$root/$ap"; chmod 600 "$root/$ap"; cp "$root/$ap" "$tmp/ap.nokm"
install "$root"
[ "$rc" -eq 0 ] || fail "pmf, no key-mgmt: exit $rc"
cmp -s "$tmp/ap.nokm" "$root/$ap" || fail "pmf, no key-mgmt: the file was changed: $(cat "$root/$ap")"
grep -q 'no key-mgmt=wpa-psk' "$tmp/out" || fail "pmf, no key-mgmt: not said: $(cat "$tmp/out")"
cp "$tmp/ap.saved" "$root/$ap"; chmod 600 "$root/$ap"
ok "a kept access point file without pmf=1 gains it after key-mgmt=wpa-psk, nothing else changes, mode 600; a second run changes nothing; one with no key-mgmt line is left alone and said so"

printf '[connection]\nid=link705-ap\ntype=wifi\n\n[wifi]\nmode=ap\nssid=77;121;\n' > "$root/$ap"
install "$root"
[ "$rc" -eq 0 ] || fail "ap without uuid: exit $rc"
grep -q -x "$ap_uuid_line" "$root/$ap" && grep -q -x "$ap_ssid" "$root/$ap" || fail "ap without uuid: not replaced: $(cat "$root/$ap")"
ok "an access point file without the fixed uuid line is replaced with the shipped one"

# A new extra path later: the table is converted again, the original kept.
printf '/var/lib/extra-test\n' >> "$src/deploy/readonly-extras.conf"
install "$root"
[ "$rc" -eq 0 ] || fail "new extra path: exit $rc"
grep -q '^tmpfs /var/lib/extra-test tmpfs' "$root/etc/fstab" || fail "new extra path: not in fstab: $(cat "$root/etc/fstab")"
cmp -s "$root/etc/fstab.link705-orig" <(printf '%s\n' "$stock_fstab") || fail "new extra path: fstab.link705-orig changed: $(cat "$root/etc/fstab.link705-orig")"
cp "$repo/deploy/readonly-extras.conf" "$src/deploy/readonly-extras.conf"
ok "fstab.link705-orig is kept once: a later conversion leaves it as it was"

# resolv.conf made a plain file again later: replaced again, the first original kept.
rm "$root/etc/resolv.conf"; printf 'nameserver 10.0.0.1\n' > "$root/etc/resolv.conf"
install "$root"
[ "$rc" -eq 0 ] || fail "resolv.conf again: exit $rc"
[ "$(readlink "$root/etc/resolv.conf")" = /run/NetworkManager/resolv.conf ] || fail "resolv.conf again: not a link"
[ "$(cat "$root/etc/resolv.conf.link705-orig")" = 'nameserver 192.168.1.1' ] || fail "resolv.conf again: the first original was replaced"
ok "resolv.conf.link705-orig is kept once"

root4="$tmp/root4"
fresh "$root4"; rm "$root4/etc/resolv.conf"; ln -s ../run/systemd/resolve/stub-resolv.conf "$root4/etc/resolv.conf"
install "$root4"
[ "$rc" -eq 0 ] || fail "resolv.conf link: exit $rc"
[ "$(readlink "$root4/etc/resolv.conf")" = ../run/systemd/resolve/stub-resolv.conf ] || fail "resolv.conf link: changed to $(readlink "$root4/etc/resolv.conf")"
[ -e "$root4/etc/resolv.conf.link705-orig" ] && fail "resolv.conf link: an original was kept"
ok "a resolv.conf that is a link already, whatever it points to, is left alone"

# --- swap: in memory only where the system has rpi-swap ---
root6="$tmp/root6"
fresh "$root6"; mkdir -p "$root6/etc/rpi" "$root6/var"
printf '[Main]\nMechanism=zram+file\n' > "$root6/etc/rpi/swap.conf"; cp "$root6/etc/rpi/swap.conf" "$tmp/swap.conf.1"
head -c 4096 /dev/zero > "$root6/var/swap"
install "$root6"
[ "$rc" -eq 0 ] || fail "rpi-swap: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$root6/etc/rpi/swap.conf.d/link705.conf" 2>/dev/null)" = '[Main]
Mechanism=zram' ] || fail "rpi-swap: the drop-in is: $(cat "$root6/etc/rpi/swap.conf.d/link705.conf" 2>/dev/null)"
[ "$(mode "$root6/etc/rpi/swap.conf.d/link705.conf")" = 644 ] || fail "rpi-swap: the drop-in is not mode 644"
[ "$(wc -l < "$root6/etc/rpi/swap.conf.d/link705.conf" | tr -d ' ')" = 2 ] || fail "rpi-swap: the drop-in is not two lines"
[ -e "$root6/var/swap" ] && fail "rpi-swap: var/swap is still there"
cmp -s "$tmp/swap.conf.1" "$root6/etc/rpi/swap.conf" || fail "rpi-swap: swap.conf itself was changed"
listing "$root6" > "$tmp/list6.1"
install "$root6"
[ "$rc" -eq 0 ] || fail "rpi-swap, second run: exit $rc"
listing "$root6" > "$tmp/list6.2"
diff "$tmp/list6.1" "$tmp/list6.2" > "$tmp/diff" || fail "rpi-swap, second run changed: $(cat "$tmp/diff")"
root7="$tmp/root7"
fresh "$root7"; mkdir -p "$root7/var"; head -c 4096 /dev/zero > "$root7/var/swap"
install "$root7"
[ "$rc" -eq 0 ] || fail "no rpi-swap: exit $rc"
[ -e "$root7/etc/rpi" ] && fail "no rpi-swap: something was written under etc/rpi: $(find "$root7/etc/rpi")"
[ -e "$root7/var/swap" ] || fail "no rpi-swap: var/swap was removed"
ok "rpi-swap: a drop-in sets Mechanism=zram and var/swap goes; without rpi-swap neither; a second run changes nothing"

root8="$tmp/root8"
fresh "$root8"; mkdir -p "$root8/etc/rpi" "$root8/var/swap"; printf '[Main]\n' > "$root8/etc/rpi/swap.conf"
install "$root8"
[ "$rc" -ne 0 ] || fail "swap file cannot be removed: exit 0"
grep -q -x -F "install-card: could not remove the swap file $root8/var/swap" "$tmp/err" || fail "swap file cannot be removed: not said: $(cat "$tmp/err")"
ok "a swap file that cannot be removed: said in one line, and the installer stops with a non-zero exit"

# --- cloud-init: switched off where the system has it ---
root9="$tmp/root9"
fresh "$root9"; mkdir -p "$root9/etc/cloud"
install "$root9"
[ "$rc" -eq 0 ] || fail "cloud-init: exit $rc: $(cat "$tmp/err")"
[ -f "$root9/etc/cloud/cloud-init.disabled" ] || fail "cloud-init: no etc/cloud/cloud-init.disabled"
[ ! -s "$root9/etc/cloud/cloud-init.disabled" ] || fail "cloud-init: cloud-init.disabled is not empty"
[ "$(mode "$root9/etc/cloud/cloud-init.disabled")" = 644 ] || fail "cloud-init: cloud-init.disabled has mode $(mode "$root9/etc/cloud/cloud-init.disabled")"
grep -q 'cloud-init' "$tmp/out" || fail "cloud-init: nothing said: $(cat "$tmp/out")"
listing "$root9" > "$tmp/list9.1"
install "$root9"
[ "$rc" -eq 0 ] || fail "cloud-init, second run: exit $rc"
listing "$root9" > "$tmp/list9.2"
diff "$tmp/list9.1" "$tmp/list9.2" > "$tmp/diff" || fail "cloud-init, second run changed: $(cat "$tmp/diff")"
[ -e "$root/etc/cloud" ] && fail "cloud-init: something was made under etc/cloud on a root without it: $(find "$root/etc/cloud")"
ok "cloud-init: an empty etc/cloud/cloud-init.disabled (0644) is made where etc/cloud exists, and said; a second run changes nothing; without etc/cloud nothing is made"

for u in logrotate.timer fstrim.timer e2scrub_all.timer apt-daily.timer apt-daily-upgrade.timer man-db.timer dpkg-db-backup.timer; do
  grep -q -x "$u" "$repo/deploy/readonly-units.conf" || fail "readonly-units.conf does not list $u"
done
ok "readonly-units.conf lists the seven timers that write to the card, logrotate, fstrim and e2scrub_all among them"
grep -q -x digirig-zero-mixer.service "$repo/deploy/readonly-units.conf" || fail "readonly-units.conf does not list digirig-zero-mixer.service"
ok "readonly-units.conf lists Digirig Zero's own mixer service, which writes to the card (bridge-levels does its work)"

# --- a refused fstab ---
root2="$tmp/root2"
fresh "$root2"
printf 'proc /proc proc defaults 0 0\n' > "$root2/etc/fstab"
cp "$root2/etc/fstab" "$tmp/fstab.odd"
install "$root2"
[ "$rc" -eq 0 ] || fail "refused fstab: exit $rc: $(cat "$tmp/err")"
cmp -s "$tmp/fstab.odd" "$root2/etc/fstab" || fail "refused fstab: changed: $(cat "$root2/etc/fstab")"
[ -e "$root2/etc/fstab.link705-orig" ] && fail "refused fstab: fstab.link705-orig made"
grep -q 'fstab' "$tmp/err" || fail "refused fstab: nothing said: $(cat "$tmp/err")"
[ -e "$root2/usr/local/bin/link705d" ] && [ -e "$root2/$ap" ] || fail "refused fstab: the run did not carry on"
ok "a refused fstab is left as it was, said loudly, and the run still succeeds"

# --- the clock the next boots start from ---
# mount prints a hint at every boot when fstab is newer than that clock, so
# after the fstab is written the clock file is brought up to date.
rootclk="$tmp/rootclk"
fresh "$rootclk"
mkdir -p "$rootclk/var/lib/systemd/timesync"
touch -t 202001010000 "$rootclk/var/lib/systemd/timesync/clock"
touch -t 202001010000 "$tmp/old-stamp"
install "$rootclk"
[ "$rc" -eq 0 ] || fail "clock: exit $rc: $(cat "$tmp/err")"
clockf="$rootclk/var/lib/systemd/timesync/clock"
[ "$clockf" -nt "$tmp/old-stamp" ] || fail "clock: not touched"
[ ! "$rootclk/etc/fstab" -nt "$clockf" ] || fail "clock: older than fstab"
ok "the fstab step brings the timesync clock file up to date, so it is not older than fstab"
# fstab already as wanted (a second run), clock old: it is brought up to date.
touch -t 202001010000 "$clockf"
install "$rootclk"
[ "$rc" -eq 0 ] || fail "clock, fstab kept: exit $rc: $(cat "$tmp/err")"
[ "$clockf" -nt "$tmp/old-stamp" ] || fail "clock, fstab kept: not touched"
[ ! "$rootclk/etc/fstab" -nt "$clockf" ] || fail "clock, fstab kept: older than fstab"
ok "a run that keeps fstab as it is brings an old timesync clock file up to date too"
rootnc="$tmp/rootnc"
fresh "$rootnc"
install "$rootnc"
[ "$rc" -eq 0 ] || fail "no clock: exit $rc: $(cat "$tmp/err")"
[ -e "$rootnc/etc/fstab.link705-orig" ] || fail "no clock: fstab was not changed in this run"
[ ! -e "$rootnc/var/lib/systemd/timesync" ] || fail "no clock: the directory was made"
ok "without a timesync clock file none is made, though fstab is changed"
fb="$here/../image/link705-firstboot.sh"
mv_line=$(grep -n -F 'mv -f "$fstab.link705-new" "$fstab"' "$fb" | cut -d: -f1)
touch_line=$(grep -n -F 'touch "$R/var/lib/systemd/timesync/clock"' "$fb" | cut -d: -f1)
[ -n "$mv_line" ] && [ -n "$touch_line" ] && [ "$touch_line" -gt "$mv_line" ] || fail "first boot: the clock is not touched after the fstab is written"
ok "the image's first boot touches the timesync clock file after it writes fstab"

# --- refused arguments ---
: > "$tmp/calls"
mkdir "$tmp/root3"
for args in "--root $tmp/root3" "--root $tmp/root3 --no-live" "--files-only --no-live --root $tmp/root3" "--root" "--bogus"; do
  # shellcheck disable=SC2086
  bash "$src/scripts/install-card.sh" $args >/dev/null 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "args '$args': exit $rc"
  [ -s "$tmp/err" ] || fail "args '$args': no message"
done
[ -n "$(ls -A "$tmp/root3")" ] && fail "refused args: something was written: $(ls -A "$tmp/root3")"
[ -s "$tmp/calls" ] && fail "refused args: called $(calls)"
ok "--root without --files-only, both part flags, and unknown arguments are refused"

# --- a missing VERSION stops the installer, as a missing shipped file does ---
mv "$src/VERSION" "$tmp/VERSION.away"
root12="$tmp/root12"; fresh "$root12"
install "$root12"
mv "$tmp/VERSION.away" "$src/VERSION"
[ "$rc" -eq 1 ] || fail "no VERSION: exit $rc"
grep -q 'VERSION is missing' "$tmp/err" || fail "no VERSION: not said: $(cat "$tmp/err")"
[ -e "$root12/usr/local/bin/link705d" ] && fail "no VERSION: files were installed all the same"
recipe_ci=$(awk '$1 == "card-install:" { on = 1; next } on && /^\t/ { print; next } on { exit }' "$repo/Makefile")
case "$recipe_ci" in *'scripts/stage-card.sh'*) ;; *) fail "card-install does not stage (VERSION included) with stage-card.sh";; esac
ok "a missing VERSION stops the installer before anything is installed; card-install stages it with stage-card.sh"

# --- Hamlib: its five files come together or not at all ---
for f in rigctl rigctld models.txt COPYING COPYING.LIB; do
  mv "$src/hamlib/$f" "$tmp/$f.away"
  rooth="$tmp/rooth-$f"; fresh "$rooth"
  install "$rooth"
  mv "$tmp/$f.away" "$src/hamlib/$f"
  [ "$rc" -eq 1 ] || fail "no hamlib/$f: exit $rc, not 1"
  grep -q "hamlib/$f is missing" "$tmp/err" || fail "no hamlib/$f: the file is not named: $(cat "$tmp/err")"
  [ -n "$(ls -A "$rooth/usr" 2>/dev/null)" ] && fail "no hamlib/$f: files were installed all the same: $(ls -R "$rooth/usr")"
done
ok "a stage with only some of Hamlib's five files is refused (exit 1), naming a missing one, before anything is written"

mv "$src/hamlib" "$tmp/hamlib.away"
rooth="$tmp/rooth"; fresh "$rooth"
mkdir -p "$rooth/$lib/hamlib"; printf 'rigctld of an earlier install\n' > "$rooth/$lib/hamlib/rigctld"
install "$rooth"
mv "$tmp/hamlib.away" "$src/hamlib"
[ "$rc" -eq 0 ] || fail "no hamlib/: exit $rc: $(cat "$tmp/err")"
grep -q -x "Hamlib's programs are not in this install: the TCI Server and Varanny serve only the TX-500MP on a card that does not have them already." "$tmp/out" ||
  fail "no hamlib/: not said: $(cat "$tmp/out")"
[ "$(cat "$rooth/$lib/hamlib/rigctld")" = 'rigctld of an earlier install' ] || fail "no hamlib/: the card's rigctld was changed"
[ ! -e "$rooth/$share/hamlib-models.txt" ] || fail "no hamlib/: a model list was made"
[ -e "$rooth/usr/local/bin/link705d" ] && [ -e "$rooth/$share/version" ] || fail "no hamlib/: the rest was not installed"
ok "a stage without hamlib/ installs everything else, says so in one line, and leaves the card's Hamlib as it was"

# --- the second Hamlib: its five files come together or not at all ---
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
  mv "$src/hamlib-stream/$f" "$tmp/$f.away"
  roots="$tmp/roots-$f"; fresh "$roots"
  install "$roots"
  mv "$tmp/$f.away" "$src/hamlib-stream/$f"
  [ "$rc" -eq 1 ] || fail "no hamlib-stream/$f: exit $rc, not 1"
  grep -q "hamlib-stream/$f is missing" "$tmp/err" || fail "no hamlib-stream/$f: the file is not named: $(cat "$tmp/err")"
  [ -n "$(ls -A "$roots/usr" 2>/dev/null)" ] && fail "no hamlib-stream/$f: files were installed all the same: $(ls -R "$roots/usr")"
done
ok "a stage with only some of the second Hamlib's five files is refused (exit 1), naming a missing one, before anything is written"

# Without the folder: on a card that has it, and on one that does not.
mv "$src/hamlib-stream" "$tmp/hamlib-stream.away"
for had in yes no; do
  roots="$tmp/roots-$had"; fresh "$roots"
  if [ "$had" = yes ]; then
    mkdir -p "$roots/$lib/hamlib-stream" "$roots/$share/licenses"
    printf 'streaming rigctld of an earlier install\n' > "$roots/$lib/hamlib-stream/rigctld"
    printf 'its licence\n' > "$roots/$share/licenses/hamlib-stream-COPYING"
  fi
  install "$roots"
  [ "$rc" -eq 0 ] || fail "no hamlib-stream/ (the card had it: $had): exit $rc: $(cat "$tmp/err")"
  [ "$(grep -c '^Hamlib Streaming (Experimental) is not in this install: ' "$tmp/out")" -eq 1 ] || fail "no hamlib-stream/: not said in one line: $(cat "$tmp/out")"
  if [ "$had" = yes ]; then
    [ "$(cat "$roots/$lib/hamlib-stream/rigctld")" = 'streaming rigctld of an earlier install' ] &&
      [ "$(cat "$roots/$share/licenses/hamlib-stream-COPYING")" = 'its licence' ] || fail "no hamlib-stream/: the card's own was changed"
  else
    [ ! -e "$roots/$lib/hamlib-stream" ] || fail "no hamlib-stream/: a folder was made on a card without it"
  fi
  [ -e "$roots/$lib/hamlib/rigctld" ] && [ -e "$roots/$share/version" ] || fail "no hamlib-stream/: the rest was not installed"
done
mv "$tmp/hamlib-stream.away" "$src/hamlib-stream"
ok "a stage without hamlib-stream/ installs everything else, says so in one line, and leaves the card's second Hamlib as it was"

# The new launcher (a helper) is never on the card with the old rigctld beside
# it: the second Hamlib goes in first. The program install notes each file it
# puts in place.
real_install=$(type -P install)
printf '#!/bin/sh\nfor t; do :; done\necho "install $t" >> "%s/calls"\nexec "%s" "$@"\n' "$tmp" "$real_install" > "$tmp/bin/install"; chmod 755 "$tmp/bin/install"
rooto="$tmp/rooto"; fresh "$rooto"
install "$rooto"
rm -f "$tmp/bin/install"
[ "$rc" -eq 0 ] || fail "the order: exit $rc: $(cat "$tmp/err")"
# at <file>: the number of the call that puts this file in place.
at() { grep -n -x -F "install $rooto/$1" "$tmp/calls" | head -1 | cut -d: -f1; }
first_helper=''
for f in "$src"/deploy/helpers/*; do
  b=$(basename "$f"); case "$b" in card-lib.sh|hat-lib.sh|tci-lib.sh) ;; *) b=${b%.*} ;; esac
  n=$(at "$lib/$b"); [ -n "$n" ] || fail "the order: setup: $b is not among the calls: $(calls)"
  [ -n "$first_helper" ] && [ "$first_helper" -lt "$n" ] || first_helper=$n
done
for f in "$lib/hamlib-stream/rigctld" "$share/licenses/hamlib-stream-COPYING" "$share/licenses/hamlib-stream-COPYING.LIB" \
  "$share/licenses/hamlib-stream-AVAHI-COPYRIGHT" "$share/licenses/hamlib-stream-AVAHI-VERSION"; do
  n=$(at "$f"); [ -n "$n" ] && [ "$n" -lt "$first_helper" ] || fail "the order: $f (call ${n:-none}) is not installed before the first helper (call $first_helper)"
done
ok "the second Hamlib's rigctld and its licences are installed before the first helper"

# --- Varanny: its two programs come together or not at all; the settings are made once and kept ---
# One of the two without the other is refused, naming the missing one.
for prog in xara varanny; do
  mv "$src/bin/$prog" "$tmp/$prog.away"
  rootv="$tmp/rootv-$prog"; fresh "$rootv"
  install "$rootv"
  mv "$tmp/$prog.away" "$src/bin/$prog"
  [ "$rc" -eq 1 ] || fail "only one of the two, no bin/$prog: exit $rc, not 1"
  grep -q "bin/$prog" "$tmp/err" || fail "no bin/$prog: the file is not named: $(cat "$tmp/err")"
  [ -n "$(ls -A "$rootv/usr" 2>/dev/null)" ] && fail "no bin/$prog: files were installed all the same: $(ls -R "$rootv/usr")"
done
ok "a stage with only one of bin/xara and bin/varanny is refused (exit 1), naming the missing one, before anything is written"

# A stage put together without Varanny's programs: the Go programs only, staged
# by stage-card.sh, no xara and no varanny. Everything else installs, one line
# says so, and the programs already on the card are left as they are.
mkdir -p "$tmp/gobin"
for p in link705d benchprobe capdump; do printf '%s stand-in\n' "$p" > "$tmp/gobin/$p"; done
bash "$repo/scripts/stage-card.sh" "$repo" "$tmp/stage-go" "$tmp/gobin" >/dev/null || fail "setup: stage-card.sh failed"
[ ! -e "$tmp/stage-go/bin/xara" ] && [ ! -e "$tmp/stage-go/bin/varanny" ] || fail "setup: the stage without them has xara or varanny"
rootn="$tmp/rootn"; fresh "$rootn"
mkdir -p "$rootn/usr/local/bin"
printf 'xara of an earlier install\n' > "$rootn/usr/local/bin/xara"; chmod 755 "$rootn/usr/local/bin/xara"
bash "$tmp/stage-go/scripts/install-card.sh" --files-only --root "$rootn" >"$tmp/out" 2>"$tmp/err"; rc=$?
[ "$rc" -eq 0 ] || fail "a stage without Varanny: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c "Varanny's programs" "$tmp/out" "$tmp/err" | awk -F: '{ n += $2 } END { print n }')" -eq 1 ] ||
  fail "a stage without Varanny: not said in one line: $(cat "$tmp/out" "$tmp/err")"
grep -q "Varanny's programs (varanny and xara) are not in this install: Varanny stays off on a card that does not have them already" "$tmp/out" ||
  fail "a stage without Varanny: the line: $(grep "Varanny" "$tmp/out")"
[ "$(cat "$rootn/usr/local/bin/xara")" = 'xara of an earlier install' ] || fail "a stage without Varanny: the xara on the card was changed"
[ ! -e "$rootn/usr/local/bin/varanny" ] || fail "a stage without Varanny: a varanny was made"
for f in usr/local/bin/link705d "$lib/varanny-run" "$lib/varanny-precheck" etc/systemd/system/link705-varanny.service etc/link705/varanny.env \
  "$share/varanny.env.example" "$share/varanny-asound.conf" "$share/licenses/xara-LICENSE" "$share/licenses/varanny-LICENSE" "$share/version"; do
  [ -e "$rootn/$f" ] || fail "a stage without Varanny: $f is missing"
done
ok "a stage without Varanny's programs (no xara, no varanny) installs the rest, says so in one line, and leaves the xara on the card as it was"
grep -q -x "TCIBridge's program (tci-bridge) is not in this install: TCIBridge cannot be chosen on a card that does not have it already." "$tmp/out" ||
  fail "a stage without tci-bridge: not said: $(cat "$tmp/out")"
[ ! -e "$rootn/usr/local/bin/tci-bridge" ] || fail "a stage without tci-bridge: a tci-bridge was made"
ok "a stage without tci-bridge installs on a card without the choice and says so"
rootb="$tmp/rootb"; fresh "$rootb"; install "$rootb"
[ "$rc" -eq 0 ] || fail "both programs: exit $rc"
grep -q "Varanny's programs" "$tmp/out" && fail "both programs: the line was said: $(cat "$tmp/out")"
grep -q "Hamlib's programs" "$tmp/out" && fail "both programs: Hamlib's line was said: $(cat "$tmp/out")"
grep -q "Hamlib Streaming" "$tmp/out" && fail "both programs: the second Hamlib's line was said: $(cat "$tmp/out")"
ok "with both programs in the stage nothing is said about them"

# A card that updates from 1.3.2 has no varanny.env: it is made from the
# example, the other settings and the enabled mode are kept.
rootu="$tmp/rootu"; fresh "$rootu"
install "$rootu"; [ "$rc" -eq 0 ] || fail "varanny update: first run: $rc: $(cat "$tmp/err")"
rm -f "$rootu/etc/link705/varanny.env" "$rootu/usr/local/bin/xara" "$rootu/usr/local/bin/varanny" "$rootu/etc/systemd/system/link705-varanny.service"
rm -rf "$rootu/$share/licenses" "$rootu/$share/varanny-asound.conf"
mkdir -p "$rootu/etc/systemd/system/multi-user.target.wants"
ln -s /etc/systemd/system/link705-tci.service "$rootu/etc/systemd/system/multi-user.target.wants/link705-tci.service"
printf 'TCI_MAX_TX_SECONDS=60\n' >> "$rootu/etc/link705/tci.env"
install "$rootu"; [ "$rc" -eq 0 ] || fail "varanny update: exit $rc: $(cat "$tmp/err")"
cmp -s "$rootu/etc/link705/varanny.env" "$repo/deploy/varanny.env.example" || fail "varanny update: varanny.env is not the example"
[ "$(mode "$rootu/etc/link705/varanny.env")" = 644 ] || fail "varanny update: varanny.env mode"
grep -q 'made .*varanny.env from the example' "$tmp/out" || fail "varanny update: not said: $(cat "$tmp/out")"
[ -L "$rootu/etc/systemd/system/multi-user.target.wants/link705-tci.service" ] || fail "varanny update: the mode link was lost"
grep -q '^TCI_MAX_TX_SECONDS=60$' "$rootu/etc/link705/tci.env" || fail "varanny update: tci.env was changed"
for f in usr/local/bin/xara usr/local/bin/varanny etc/systemd/system/link705-varanny.service "$share/licenses/xara-LICENSE" "$share/varanny-asound.conf"; do
  [ -e "$rootu/$f" ] || fail "varanny update: $f is missing"
done
[ ! -e "$rootu/etc/systemd/system/multi-user.target.wants/link705-varanny.service" ] || fail "varanny update: the unit is enabled"
printf 'VARANNY_CALL=AC8L\n' >> "$rootu/etc/link705/varanny.env"
before=$(cat "$rootu/etc/link705/varanny.env")
install "$rootu"; [ "$rc" -eq 0 ] || fail "varanny kept: exit $rc"
[ "$(cat "$rootu/etc/link705/varanny.env")" = "$before" ] || fail "varanny kept: an edited varanny.env was changed"
grep -q 'kept .*varanny.env' "$tmp/out" || fail "varanny kept: not said: $(cat "$tmp/out")"
[ ! -e "$rootu/etc/link705/xara" ] || fail "varanny: the installer made /etc/link705/xara"
ok "a card with every 1.3.2 file and no varanny.env gets it from the example, keeps its mode link and tci.env; an edited varanny.env is kept; the unit is installed and not enabled; /etc/link705/xara is never made"

# The TCI server's announcement on the network (1.4.1): a card that updates
# with TCI switched on gets it, with its own TCI_PORT; a card with TCI off has
# none, and one left behind is removed; a new card has none.
announce=etc/avahi/services/link705-tci.service
[ -e "$root/$announce" ] && fail "announcement: a new card (no mode) has one"
[ -f "$rootu/$announce" ] || fail "announcement: a card that updates with TCI on did not get it: $(cat "$tmp/err")"
cmp -s "$rootu/$announce" "$repo/deploy/avahi-tci.service" || fail "announcement: not the shipped file for port 40001"
[ "$(mode "$rootu/$announce")" = 644 ] || fail "announcement: mode"
printf 'TCI_PORT=50001\n' >> "$rootu/etc/link705/tci.env"
install "$rootu"; [ "$rc" -eq 0 ] || fail "announcement, own port: exit $rc: $(cat "$tmp/err")"
grep -q -x '    <port>50001</port>' "$rootu/$announce" || fail "announcement: the card's own TCI_PORT is not in it: $(cat "$rootu/$announce")"
rm "$rootu/etc/systemd/system/multi-user.target.wants/link705-tci.service"
install "$rootu"; [ "$rc" -eq 0 ] || fail "announcement, TCI off: exit $rc: $(cat "$tmp/err")"
[ ! -e "$rootu/$announce" ] || fail "announcement: left on a card with TCI off"
# A fault there never fails the install: said, and the rest is installed.
ln -s /etc/systemd/system/link705-tci.service "$rootu/etc/systemd/system/multi-user.target.wants/link705-tci.service"
printf 'TCI_PORT=70000\n' >> "$rootu/etc/link705/tci.env"
install "$rootu"; [ "$rc" -eq 0 ] || fail "announcement, bad port: exit $rc: $(cat "$tmp/err")"
grep -q "install-card: the TCI server's announcement on the network could not be switched on; switch TCI off and on to try again" "$tmp/err" || fail "announcement, bad port: not said: $(cat "$tmp/err")"
[ ! -e "$rootu/$announce" ] || fail "announcement, bad port: announced"
ok "a card that updates with TCI switched on gets the announcement with its own TCI_PORT; with TCI off it has none and one left behind is removed; a fault is said and the install goes on"

# --- Hamlib Streaming (Experimental): settings, and what an earlier release left ---
# A card that updates from 1.5-beta7 has no hamlib.env, no unit and no second
# Hamlib: it gets all three, with the mode off.
rooth="$tmp/rooth-stream"; fresh "$rooth"
hunit="$rooth/etc/systemd/system/multi-user.target.wants/link705-hamlib.service"
hann="$rooth/etc/avahi/services/link705-hamlib.service"
henv="$rooth/etc/link705/hamlib.env"
install "$rooth"; [ "$rc" -eq 0 ] || fail "hamlib update: first run: $rc: $(cat "$tmp/err")"
rm -rf "$henv" "$rooth/$lib/hamlib-stream" "$rooth/$lib"/hamlib-* "$rooth/$share/hamlib.env.example" "$rooth/etc/systemd/system/link705-hamlib.service"
install "$rooth"; [ "$rc" -eq 0 ] || fail "hamlib update: exit $rc: $(cat "$tmp/err")"
cmp -s "$henv" "$repo/deploy/hamlib.env.example" && [ "$(mode "$henv")" = 644 ] || fail "hamlib update: hamlib.env is not the example, 644"
grep -q -x "made $henv from the example" "$tmp/out" || fail "hamlib update: not said: $(cat "$tmp/out")"
[ -e "$rooth/etc/systemd/system/link705-hamlib.service" ] || fail "hamlib update: no unit"
[ ! -e "$hunit" ] && [ ! -L "$hunit" ] || fail "hamlib update: the unit is enabled"
[ ! -e "$hann" ] || fail "hamlib update: an announcement file was made"
printf 'HAMLIB_PORT=4599\n' >> "$henv"; before=$(cat "$henv")
install "$rooth"; [ "$rc" -eq 0 ] || fail "hamlib kept: exit $rc: $(cat "$tmp/err")"
[ "$(cat "$henv")" = "$before" ] || fail "hamlib kept: an edited hamlib.env was changed"
grep -q -x "kept $henv" "$tmp/out" || fail "hamlib kept: not said: $(cat "$tmp/out")"
ok "a card without hamlib.env gets it from the example, 644, with Hamlib Streaming installed and not enabled; an edited hamlib.env is kept"

# An earlier release left its announcement template and, with the mode on, the
# announcement: both go, with the mode on and off, so that the card does not
# announce twice beside rigctld. The stage has no template.
htemplate="$rooth/$share/avahi-hamlib.service"
printf '{"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "/dev/ttySC1", "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}\n' > "$rooth/etc/link705/radio.json"
for m in on off; do
  rm -f "$hunit"; [ "$m" = off ] || { mkdir -p "${hunit%/*}"; ln -s /etc/systemd/system/link705-hamlib.service "$hunit"; }
  echo 'an earlier template' > "$htemplate"
  mkdir -p "${hann%/*}"; echo 'an earlier announcement' > "$hann"
  install "$rooth"; [ "$rc" -eq 0 ] || fail "hamlib $m, old files: exit $rc: $(cat "$tmp/err")"
  for f in "$htemplate" "$hann"; do
    [ ! -e "$f" ] && [ ! -L "$f" ] || fail "hamlib $m: $f is left"
    grep -q -x -F "removed $f" "$tmp/out" || fail "hamlib $m: the removal of $f is not said: $(cat "$tmp/out")"
  done
  [ "$m" = off ] || [ -L "$hunit" ] || fail "hamlib on: the mode link was lost"
done
install "$rooth"; [ "$rc" -eq 0 ] || fail "hamlib, second run: exit $rc: $(cat "$tmp/err")"
grep -q -E '^removed .*(avahi-hamlib|link705-hamlib)\.service' "$tmp/out" && fail "hamlib: a second run says it removed something: $(grep removed "$tmp/out")"
# A link there goes, nothing behind it.
echo keep > "$tmp/hamlib-elsewhere"; ln -s "$tmp/hamlib-elsewhere" "$hann"
install "$rooth"; [ "$rc" -eq 0 ] || fail "hamlib, a link: exit $rc: $(cat "$tmp/err")"
[ ! -L "$hann" ] && [ "$(cat "$tmp/hamlib-elsewhere")" = keep ] || fail "hamlib, a link: followed or left"
ok "a card that holds an earlier release's announcement template and announcement comes out without both, with the mode on or off, each said; the mode stays chosen"

# --- provision-pi.sh is retired ---
[ -e "$repo/scripts/provision-pi.sh" ] && fail "scripts/provision-pi.sh still exists"
grep -q provision "$repo/Makefile" && fail "the Makefile still mentions provision: $(grep -n provision "$repo/Makefile")"
grep -q -E '^card-install:' "$repo/Makefile" || fail "the Makefile has no card-install target"
ok "provision-pi.sh is gone, the Makefile has card-install and no provision"
grep -q "command -v rsync >/dev/null || { sudo apt-get update && sudo apt-get install -y rsync; }" "$repo/Makefile" || fail "card-install does not make sure of rsync first, after apt-get update"
[ "$(grep -n 'command -v rsync' "$repo/Makefile" | cut -d: -f1)" -lt "$(grep -n '^	rsync ' "$repo/Makefile" | head -1 | cut -d: -f1)" ] ||
  fail "card-install: the rsync check is not before the first rsync"
ok "card-install makes sure the Pi has rsync (apt-get update first) before the first rsync"

# The other Makefile targets that write to the card.
recipe() { awk -v t="$1:" '$1 == t { on = 1; next } on && /^\t/ { print; next } on { exit }' "$repo/Makefile"; }
recipe deploy | grep -q -F '$(CARD_RUN) sudo $$r sh -c "install -m 0755 '"'"'"$$d"'"'"'/* /usr/local/bin/ && systemctl try-restart link705d"' || fail "deploy: copy and restart are not inside one opened card: $(recipe deploy)"
[ "$(recipe use-bridge)" = '	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode bridge' ] || fail "use-bridge: $(recipe use-bridge)"
[ "$(recipe use-link705d)" = '	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode emulator' ] || fail "use-link705d: $(recipe use-link705d)"
[ "$(recipe use-tci)" = '	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode tci' ] || fail "use-tci: $(recipe use-tci)"
grep -q -x 'QFT8_STAGING = /var/lib/link705/staging-manual' "$repo/Makefile" || fail "bridge-install: does not stage in staging-manual"
[ "$(recipe use-hamlib)" = '	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode hamlib' ] || fail "use-hamlib: $(recipe use-hamlib)"
[ "$(recipe hamlib-logs)" = '	ssh $(PI) journalctl -u link705-hamlib -f -n 50' ] || fail "hamlib-logs: $(recipe hamlib-logs)"
ok "make deploy copies and restarts in one opened card; use-bridge, use-link705d, use-tci and use-hamlib go through set-mode; bridge-install stages apart from qft8-fetch"

# ===== The system and live parts, and opening and closing the card =====
# No --root here: LINK705_ROOT puts every path under a stand-in (as for the
# helpers) and LINK705_RUN the card's shared state. Every program that would
# change the running system is a fake, checked below before any run; id says
# root.
real_python=$(PATH="${PATH#"$tmp/bin:"}" command -v python3)
fake id 'case "$*" in -u) echo 0 ;; "-nu 1000") echo pi ;; "-nu 1001") echo guest ;; *) exit 1 ;; esac'
fake findmnt "cat $tmp/opts"
# mount: a remount to read-only fails when $tmp/ro-fails exists.
fake mount 'case "$*" in *remount,rw*) echo rw,noatime > '"$tmp"'/opts ;; *remount,ro*) [ -e '"$tmp"'/ro-fails ] && exit 32; echo ro,noatime > '"$tmp"'/opts ;; esac'
# apt-get notes how many held the card while the run was under way.
fake apt-get 'echo "  card.users during the run: $(cat '"$tmp"'/run/card.users 2>/dev/null)" >> '"$tmp"'/calls'
# systemctl, systemd-tmpfiles and nmcli: the live part's steps fail when $tmp/live-fails exists.
fake systemctl '[ "$*" = "is-active --quiet link705-web" ] && [ -e '"$tmp"'/web-dead ] && exit 3
[ "$*" = "is-active --quiet user@1001.service" ] && exit 3
[ "$1 $2" = "--user -M" ] && [ -e '"$tmp"'/user-stop-fails ] && exit 1
[ "$1 $2" = "--global mask" ] && [ -e '"$tmp"'/mask-fails ] && exit 1
[ "$*" = "restart link705-mdns-name.service" ] && [ -e '"$tmp"'/mdns-fails ] && exit 1
[ -e '"$tmp"'/live-fails ] && case "$1" in daemon-reload|restart|try-restart) exit 1 ;; esac; exit 0'
# busctl: avahi's answer to GetHostNameFqdn; it fails when $tmp/avahi-down exists.
fake busctl '[ -e '"$tmp"'/avahi-down ] && { echo "Failed to connect to bus" >&2; exit 1; }
[ "$6" = GetHostNameFqdn ] && echo "s \"link705.local\""; exit 0'
# timeout <limit> <command...>: runs the command.
fake timeout 'shift; exec "$@"'
fake systemd-tmpfiles '[ -e '"$tmp"'/live-fails ] && exit 1; exit 0'
# nmcli also says what wlan0 is on, from $tmp/wlan0 (a DEVICE:STATE:CON-UUID
# line; without the file, nothing), and lists that connection as a saved
# Wi-Fi network (for wifi mode client).
fake nmcli '[ -e '"$tmp"'/live-fails ] && exit 1
case "$*" in
  "-t -f DEVICE,STATE,CON-UUID device") echo "eth0:unavailable:"; cat '"$tmp"'/wlan0 2>/dev/null ;;
  "-t -f TYPE,UUID connection show") sed -n "s/^wlan0:[^:]*:\\(..*\\)\$/802-11-wireless:\\1/p" '"$tmp"'/wlan0 2>/dev/null ;;
esac
exit 0'
fake visudo '[ -e '"$tmp"'/visudo-refuses ] && { echo "parse error" >&2; exit 1; }; exit 0'
# loginctl fails when $tmp/loginctl-fails exists (a card where no services run).
fake loginctl '[ -e '"$tmp"'/loginctl-fails ] && exit 1; exit 0'
# pkill exits with what $tmp/pkill-rc holds: 0 (one was running; the
# default), 1 (none was) or 3 (it failed).
fake pkill 'exit "$(cat '"$tmp"'/pkill-rc 2>/dev/null || echo 0)"'
fake sleep
printf '#!/bin/sh\ncase "$1 $2" in "-m compileall") printf "%%s\\n" "python3 $*" >> "%s/calls"; exit 0 ;; esac\nexec "%s" "$@"\n' \
  "$tmp" "$real_python" > "$tmp/bin/python3"
chmod 0755 "$tmp/bin/"*
for f in id findmnt mount umount apt-get dpkg-query useradd usermod groupadd chown loginctl visudo systemctl busctl timeout \
  systemd-tmpfiles nmcli amixer alsactl sleep python3 flock pkill udevadm; do
  [ "$(command -v "$f")" = "$tmp/bin/$f" ] || fail "setup: $f is not the fake"
done
# Without --root, an installer that ignored LINK705_ROOT would write to this
# machine's own /usr/local and /etc: never run one.
grep -q -x '  R=${LINK705_ROOT:-}' "$src/scripts/install-card.sh" || fail "setup: install-card.sh does not honour LINK705_ROOT; not running it without --root"
# under-clean (tested on its own in under-clean_test.sh) is a fake from here
# on: it notes its call and whether the card was writable then.
printf '#!/bin/sh\necho "under-clean $* card=$(cat %s/opts)" >> "%s/calls"\n' "$tmp" "$tmp" > "$src/deploy/helpers/under-clean.sh"

sys="$tmp/sys"
# full [args]: a run on a converted, read-only card whose card.was is still
# "ro" from an earlier page action; output in $tmp/out and $tmp/err. Only a
# test may give LINK705_ROOT without --root, and says so.
full() {
  LINK705_INSTALL_TEST=1 LINK705_ROOT="$sys" LINK705_RUN="$tmp/run" bash "$src/scripts/install-card.sh" "$@" >"$tmp/out" 2>"$tmp/err"; rc=$?
}
fresh_sys() {
  fresh "$sys"; rm -rf "$tmp/run" "$tmp/web-dead" "$tmp/visudo-refuses" "$tmp/ro-fails" "$tmp/live-fails" "$tmp/loginctl-fails" \
    "$tmp/mask-fails" "$tmp/pkill-rc" "$tmp/user-stop-fails" "$tmp/mdns-fails" "$tmp/avahi-down"; mkdir -p "$tmp/run"
  echo ro > "$tmp/run/card.was"; echo 0 > "$tmp/run/card.users"; echo ro,noatime > "$tmp/opts"
}
# line_of <regex>: the number of the first call that matches.
line_of() { grep -n -E "$1" "$tmp/calls" | head -1 | cut -d: -f1; }

fresh_sys
full
[ "$rc" -eq 0 ] || fail "full run: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^findmnt' "$tmp/calls")" = 1 ] || fail "full run: findmnt called other than once (a helper looked at the card itself): $(calls)"
[ "$(grep '^mount' "$tmp/calls" | tr '\n' '|')" = "mount -o remount,rw /|mount -o remount,ro /|" ] || fail "full run: mounts were: $(calls)"
grep -q '^  card.users during the run: 1$' "$tmp/calls" || fail "full run: the installer did not hold the card during the run: $(calls)"
[ "$(grep -c -x 'flock 9' "$tmp/calls")" = 4 ] || fail "full run: the card was not opened and closed by the installer and by the nested wifi: $(calls)"
[ "$(line_of '^mount -o remount,ro')" -gt "$(line_of '^systemctl try-restart link705d')" ] || fail "full run: read-only again before the end: $(calls)"
[ "$(cat "$tmp/run/card.users")" = 0 ] || fail "full run: card.users is $(cat "$tmp/run/card.users") after the close"
[ "$(cat "$tmp/run/card.was")" = ro ] || fail "full run: card.was is $(cat "$tmp/run/card.was") after the close"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "full run: the card was left writable"
grep -q -x "$ap_uuid_line" "$sys/$ap" || fail "full run: no access point file"
[ "$(grep -v '^[[:space:]]*#' "$src/scripts/install-card.sh" | grep -c 'LINK705_CARD_HELD=1')" = 1 ] || fail "full run: LINK705_CARD_HELD=1 is set other than once (only for --files-only --root)"
ok "a read-only card is held with card_open for the run (card.users 1), the nested wifi ap-default opens and closes under that hold, and the installer's close makes it read-only at the end"
[ "$(grep -c '^under-clean' "$tmp/calls")" = 1 ] || fail "full run: under-clean not called once: $(calls)"
grep -q -x 'under-clean  card=rw,noatime' "$tmp/calls" || fail "full run: under-clean not called with the card open: $(grep '^under-clean' "$tmp/calls")"
[ "$(line_of '^under-clean')" -lt "$(line_of '^mount -o remount,ro')" ] || fail "full run: under-clean after the close: $(calls)"
[ "$(line_of '^under-clean')" -lt "$(line_of '^visudo')" ] || fail "full run: under-clean not in the files part: $(calls)"
ok "the first boot's files under the in-memory mounts are cleaned once per run (under-clean), in the files part, with the card open"

live=$(grep -E '^(systemctl (daemon-reload|restart|is-active|try-restart)|systemd-tmpfiles|nmcli|amixer|alsactl|sleep)' "$tmp/calls" | tr '\n' '|')
want_live="systemctl daemon-reload|systemd-tmpfiles --create $sys/etc/tmpfiles.d/link705.conf|nmcli connection reload|nmcli -t -f DEVICE,STATE,CON-UUID device|systemctl restart link705-web|sleep 3|systemctl is-active --quiet link705-web|systemctl try-restart qft8-bridge|systemctl try-restart link705d|systemctl try-restart link705-tci|systemctl try-restart link705-varanny|systemctl try-restart link705-hamlib|systemctl restart link705-mdns-name.service|"
[ "$live" = "$want_live" ] || fail "live part: calls were $live"
grep -q -x "no sound card is named in $sys/etc/link705/qft8-bridge.env: sound levels left as they are" "$tmp/out" ||
  fail "live part, no sound card named: the skip is not said plainly: $(cat "$tmp/out")"
grep -q -i -E 'warning|empty|!!!' "$tmp/out" "$tmp/err" && fail "live part, no sound card named: an alarming line: $(cat "$tmp/out" "$tmp/err")"
grep -q -x 'The card answers at http://link705.local (the bridge'"'"'s name with .local).' "$tmp/out" || fail "live part: the address is not said: $(tail -n 8 "$tmp/out")"
ok "the live part on a fresh card: daemon-reload, tmpfiles, nmcli reload, levels left alone and said plainly, restart and check the pages, try-restart the bridge, then the emulator, then avahi told the bridge's name, in that order; the closing lines say the card's address"

[ "$(grep -c '^udevadm' "$tmp/calls")" = 1 ] && grep -q -x 'udevadm control --reload' "$tmp/calls" || fail "full run: the udev rules are not reloaded once: $(calls)"
[ "$(line_of '^udevadm control --reload$')" -gt "$(line_of '^systemctl daemon-reload$')" ] || fail "full run: udev reloaded before systemd: $(calls)"
[ "$(grep -c -x 'systemctl start link705-sound-defaults.service' "$tmp/calls")" = 1 ] || fail "full run: the defaults not put in force once: $(calls)"
[ "$(line_of '^systemctl start link705-sound-defaults.service$')" -gt "$(line_of '^udevadm control --reload$')" ] &&
  [ "$(line_of '^systemctl start link705-sound-defaults.service$')" -lt "$(line_of '^systemctl restart link705-web$')" ] || fail "full run: the defaults' start out of place: $(calls)"
grep -q -x 'systemctl enable link705-sound-defaults.service' "$tmp/calls" || fail "full run: link705-sound-defaults not enabled: $(calls)"
grep -q -E '^udevadm (trigger|settle)' "$tmp/calls" && fail "full run: udev events replayed: $(calls)"
ok "the live part reloads udev's rules (after systemd's), and puts the defaults in force now (link705-sound-defaults started once) before the pages' restart; no udev events are replayed; the unit is enabled"

fresh_sys; : > "$tmp/mdns-fails"; : > "$tmp/avahi-down"
full
[ "$rc" -eq 0 ] || fail "mdns fails: exit $rc: $(cat "$tmp/err")"
grep -q -x "install-card: could not tell avahi the bridge's name, so the card's address was not set; sudo systemctl restart link705-mdns-name tries again" "$tmp/err" || fail "mdns fails: not said: $(cat "$tmp/err")"
grep -q "after the next reboot" "$tmp/err" && fail "mdns fails: promises the address after a reboot: $(cat "$tmp/err")"
grep -q -x "The card's address could not be asked of avahi; open the pages at the card's IP address." "$tmp/out" || fail "mdns fails: the closing line: $(tail -n 8 "$tmp/out")"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "mdns fails: the card was left writable"
ok "avahi not told (the unit's start fails) and not answering: said, the install still succeeds, the closing line says the address could not be asked"

# A card whose settings name the sound card: the levels are set and stored, as before.
fresh_sys; mkdir -p "$sys/etc/link705"; filled_settings "$sys/etc/link705/qft8-bridge.env"
full
[ "$rc" -eq 0 ] || fail "filled settings: exit $rc: $(cat "$tmp/err")"
live=$(grep -E '^(systemctl (daemon-reload|restart|is-active|try-restart)|systemd-tmpfiles|nmcli|amixer|alsactl|sleep)' "$tmp/calls" | tr '\n' '|')
[ "$live" = "systemctl daemon-reload|systemd-tmpfiles --create $sys/etc/tmpfiles.d/link705.conf|nmcli connection reload|nmcli -t -f DEVICE,STATE,CON-UUID device|amixer -c Device sget Speaker|amixer -c Device -q sset Speaker 100%|amixer -c Device -q sset Mic capture 100%|alsactl store Device|systemctl restart link705-web|sleep 3|systemctl is-active --quiet link705-web|systemctl try-restart qft8-bridge|systemctl try-restart link705d|systemctl try-restart link705-tci|systemctl try-restart link705-varanny|systemctl try-restart link705-hamlib|systemctl restart link705-mdns-name.service|" ] ||
  fail "filled settings: live calls were $live"
ok "the live part on a card whose settings name the sound card: the transmit and receive levels set then stored, between nmcli reload and the pages' restart"

# A settings file with the capture keys empty: only the transmit level is set.
# (A file that lacks them and names a port gains Mic and 100%, as bridge-env-update's
# tests show; empty keys are someone's choice and are kept.)
fresh_sys; mkdir -p "$sys/etc/link705"; filled_settings "$sys/etc/link705/qft8-bridge.env"
sed 's/^\(QFT8_CAPTURE_[A-Z]*\)=.*/\1=/' "$sys/etc/link705/qft8-bridge.env" > "$tmp/nocap" && cat "$tmp/nocap" > "$sys/etc/link705/qft8-bridge.env"
full
[ "$rc" -eq 0 ] || fail "no capture keys: exit $rc: $(cat "$tmp/err")"
grep -q -E '^QFT8_CAPTURE_[A-Z]+=.' "$sys/etc/link705/qft8-bridge.env" && fail "no capture keys: the stand-in settings file has them filled"
[ "$(grep -E '^(amixer|alsactl)' "$tmp/calls" | tr '\n' '|')" = "amixer -c Device sget Speaker|amixer -c Device -q sset Speaker 100%|alsactl store Device|" ] ||
  fail "no capture keys: calls were $(grep -E '^(amixer|alsactl)' "$tmp/calls" | tr '\n' '|')"
grep -q 'receive level' "$tmp/out" || fail "no capture keys: the skip is not said: $(cat "$tmp/out")"
ok "without the capture keys only the transmit level is set and stored, and the skip is said"

fresh_sys; : > "$tmp/live-fails"
full
[ "$rc" -ne 0 ] || fail "live steps fail: exit 0"
live=$(grep -E '^(systemctl (daemon-reload|restart|is-active|try-restart)|systemd-tmpfiles|nmcli|amixer|alsactl|sleep)' "$tmp/calls" | tr '\n' '|')
[ "$live" = "$want_live" ] || fail "live steps fail: not every step ran: $live"
for step in 'systemctl daemon-reload' 'systemd-tmpfiles --create' 'nmcli connection reload' 'systemctl restart link705-web' 'systemctl try-restart qft8-bridge' 'systemctl try-restart link705d'; do
  grep -q "^install-card: failed: $step" "$tmp/err" || fail "live steps fail: '$step' not reported on its own line: $(cat "$tmp/err")"
done
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "live steps fail: the card was left writable"
ok "live steps that fail: every step still runs, each failure on its own line, non-zero exit, card closed"

for u in link705-web link705-net link705-mdns-name; do
  grep -q -x "systemctl enable $u.service" "$tmp/calls" || fail "system: $u not enabled: $(calls)"
done
grep -q -E '^systemctl enable( .*)? link705-qft8-(fetch|remove)' "$tmp/calls" && fail "system: the qFT8 download or removal is enabled: $(calls)"
grep -q -x 'systemctl enable link705-update-resume.service' "$tmp/calls" || fail "system: the update's resume at boot is not enabled: $(calls)"
grep -q -x 'systemctl enable link705-hat-boot.service' "$tmp/calls" || fail "system: the Digirig Zero's boot step is not enabled: $(calls)"
grep -q -E '^systemctl enable( .*)? link705-update\.service' "$tmp/calls" && fail "system: the update itself is enabled: $(calls)"
grep -q -E '^systemctl (enable|start|restart)( .*)? link705-tcibridge' "$tmp/calls" && fail "system: a TCIBridge unit is enabled or started: $(calls)"
[ -f "$sys/etc/systemd/system/link705-tcibridge-save.path" ] || fail "system: TCIBridge's path unit is not installed"
grep -q -E '^chown root:root .*link705-tcibridge-save\.path' "$tmp/calls" || fail "system: TCIBridge's path unit not given to root: $(grep '^chown' "$tmp/calls")"
grep -q -E '^systemctl enable( .*)? link705-tci-page' "$tmp/calls" && fail "system: the redirector is enabled: $(calls)"
grep -q -E '^chown root:root .*link705-tci-page\.service' "$tmp/calls" || fail "system: the redirector's unit not given to root: $(grep '^chown' "$tmp/calls")"
grep -q -E '^chown root:root .*link705-tcibridge-page\.service' "$tmp/calls" || fail "system: the unit of TCIBridge's page rule not given to root: $(grep '^chown' "$tmp/calls")"
grep -q -x 'systemctl disable link705-qft8-fetch.service' "$tmp/calls" || fail "system: the qFT8 download an earlier install enabled is not disabled: $(calls)"
grep -q -E '^systemctl start( .*)? link705-qft8-fetch|qft8-fetch (run|start)' "$tmp/calls" && fail "system: a download was started: $(calls)"
grep -q -E '^systemctl (enable|disable|mask|unmask)( .*)? (qft8-bridge|link705d)(\.service)?( |$)' "$tmp/calls" && fail "system: a mode was enabled or disabled: $(calls)"
grep -q -x 'useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin link705web' "$tmp/calls" || fail "system: link705web not made as a system user: $(calls)"
grep -q -x 'usermod -G  link705web' "$tmp/calls" || fail "system: link705web's supplementary groups not emptied: $(calls)"
grep -E '^usermod ' "$tmp/calls" | grep 'link705web' | grep -v -q -x 'usermod -G  link705web' && fail "system: link705web given a group: $(grep link705web "$tmp/calls")"
grep -q -x "python3 -m compileall -q $sys/opt/link705/web $sys/usr/local/lib/link705/tci" "$tmp/calls" || fail "system: the web program and the TCI server were not compiled: $(calls)"
for p in dnsmasq-base curl avahi-daemon nftables gpsd chrony pps-tools; do
  grep -q -x "dpkg-query -W -f=\${Status} $p" "$tmp/calls" || fail "system: $p is not in the package list: $(grep '^dpkg-query' "$tmp/calls")"
  grep '^apt-get install' "$tmp/calls" | grep -q " $p\( \|$\)" || fail "system: $p not installed: $(grep '^apt-get' "$tmp/calls")"
done
grep -E '^(dpkg-query|apt-get) ' "$tmp/calls" | grep -q libhamlib && fail "system: Debian's Hamlib is still in the package list: $(grep -E '^(dpkg-query|apt-get) ' "$tmp/calls")"
ok "the pages, the network choice and the update's resume at boot are enabled, the update itself and the qFT8 download are not (and is disabled if an earlier install enabled it), no download is started, no mode is touched, link705web has no supplementary groups, the pages are compiled; dnsmasq-base, curl, avahi-daemon, nftables, gpsd, chrony and pps-tools are installed, and libhamlib-utils is not"

# A card where the disable fails (an older systemd, a unit it does not know): never fatal.
fresh_sys
cp "$tmp/bin/systemctl" "$tmp/systemctl.saved"
fake systemctl '[ "$*" = "disable link705-qft8-fetch.service" ] && exit 1; exit 0'; chmod 0755 "$tmp/bin/systemctl"
full
cp "$tmp/systemctl.saved" "$tmp/bin/systemctl"
[ "$rc" -eq 0 ] || fail "disable fails: exit $rc: $(cat "$tmp/err")"
grep -q -x 'systemctl disable link705-qft8-fetch.service' "$tmp/calls" || fail "disable fails: not tried: $(calls)"
ok "a disable of the qFT8 download that fails does not stop the install"

# Tailscale: four units installed, none enabled, started or stopped; SSH
# untouched. A fresh card has neither of SSH's files.
fresh_sys
full
[ "$rc" -eq 0 ] || fail "tailscale fresh: exit $rc: $(cat "$tmp/err")"
for u in link705-tailscaled link705-tailscale-watch link705-tailscale-up link705-tailscale-fetch; do
  [ -f "$sys/etc/systemd/system/$u.service" ] || fail "tailscale fresh: $u.service is not installed"
done
[ ! -e "$sys/etc/systemd/system/link705-tailscale-remove.service" ] || fail "tailscale fresh: the removal unit is installed"
grep -E '^(systemctl|pkill|kill|ssh|sshd|sysctl) ' "$tmp/calls" | grep -q -i -E 'tailscale|ssh' && fail "tailscale fresh: a command names a Tailscale unit or SSH (enable, start, stop, restart, disable): $(grep -E '^(systemctl|pkill|kill|ssh|sshd|sysctl) ' "$tmp/calls" | tr '\n' '|')"
[ ! -e "$sys/etc/ssh" ] || fail "tailscale fresh: something of SSH was written: $(find "$sys/etc/ssh")"
[ ! -e "$sys/etc/sysctl.d" ] || fail "tailscale fresh: a sysctl file was written: $(find "$sys/etc/sysctl.d")"
[ ! -e "$sys/etc/link705/tailscale" ] && [ ! -e "$sys/etc/link705/tailscale.state" ] || fail "tailscale fresh: the switch or the sign-in was written"
ok "a fresh card: the four Tailscale units are installed (no removal unit), none enabled, started or stopped (no systemctl names Tailscale or SSH), no switch, nothing of SSH or sysctl written"

# A card of an earlier build has Tailscale's removal unit: the update takes
# it away, and the live part's daemon-reload tells systemd. A files-only run
# takes it away too.
fresh_sys
mkdir -p "$sys/etc/systemd/system"
printf '[Service]\nExecStart=/usr/local/lib/link705/tailscale remove\n' > "$sys/etc/systemd/system/link705-tailscale-remove.service"
full
[ "$rc" -eq 0 ] || fail "old removal unit: exit $rc: $(cat "$tmp/err")"
[ ! -e "$sys/etc/systemd/system/link705-tailscale-remove.service" ] || fail "old removal unit: still there"
grep -q -x 'systemctl daemon-reload' "$tmp/calls" || fail "old removal unit: no daemon-reload: $(calls)"
oldroot="$tmp/old-root"; fresh "$oldroot"; mkdir -p "$oldroot/etc/systemd/system"
printf '[Service]\n' > "$oldroot/etc/systemd/system/link705-tailscale-remove.service"
install "$oldroot"
[ "$rc" -eq 0 ] || fail "old removal unit, files only: exit $rc: $(cat "$tmp/err")"
[ ! -e "$oldroot/etc/systemd/system/link705-tailscale-remove.service" ] || fail "old removal unit, files only: still there"
rm -rf "$oldroot"
ok "an update of a card that has Tailscale's removal unit from an earlier build removes it, then daemon-reload; a files-only run removes it too"

# An update of a card that has joined and is switched on: the switch, the
# sign-in and both of SSH's files stay byte for byte (and the units' running
# state is not asked about at all: no command names Tailscale).
fresh_sys
mkdir -p "$sys/etc/link705" "$sys/etc/ssh/sshd_config.d" "$sys/etc/sysctl.d" "$sys/etc/systemd/system/multi-user.target.wants"
printf 'on\n' > "$sys/etc/link705/tailscale"; chmod 644 "$sys/etc/link705/tailscale"
printf 'sign-in\n' > "$sys/etc/link705/tailscale.state"; chmod 600 "$sys/etc/link705/tailscale.state"
printf 'example.ts.net\n' > "$sys/etc/link705/tailscale.network"
printf '# link705\nListenAddress 100.101.102.103\n' > "$sys/etc/ssh/sshd_config.d/10-link705-listen.conf"
printf 'net.ipv4.ip_nonlocal_bind = 1\n' > "$sys/etc/sysctl.d/90-link705-nonlocal-bind.conf"
ln -s /etc/systemd/system/link705-tailscaled.service "$sys/etc/systemd/system/multi-user.target.wants/link705-tailscaled.service"
ln -s /etc/systemd/system/link705-tailscale-watch.service "$sys/etc/systemd/system/multi-user.target.wants/link705-tailscale-watch.service"
chmod 644 "$sys/etc/ssh/sshd_config.d/10-link705-listen.conf" "$sys/etc/sysctl.d/90-link705-nonlocal-bind.conf"
# SSH's two drop-ins (Task 15) stay too.
for d in ssh.service.d ssh.socket.d; do
  mkdir -p "$sys/etc/systemd/system/$d"
  printf '# link705\nExecStartPre=/usr/local/lib/link705/tailscale ssh-filter\n' > "$sys/etc/systemd/system/$d/10-link705-tailscale.conf"
  chmod 644 "$sys/etc/systemd/system/$d/10-link705-tailscale.conf"
done
joined_before=$(listing "$sys/etc/ssh"; listing "$sys/etc/sysctl.d"; listing "$sys/etc/systemd/system/multi-user.target.wants"; ls -l "$sys/etc/systemd/system/multi-user.target.wants"; listing "$sys/etc/link705" | grep tailscale
  listing "$sys/etc/systemd/system/ssh.service.d"; listing "$sys/etc/systemd/system/ssh.socket.d")
full
[ "$rc" -eq 0 ] || fail "tailscale joined: exit $rc: $(cat "$tmp/err")"
joined_after=$(listing "$sys/etc/ssh"; listing "$sys/etc/sysctl.d"; listing "$sys/etc/systemd/system/multi-user.target.wants"; ls -l "$sys/etc/systemd/system/multi-user.target.wants"; listing "$sys/etc/link705" | grep tailscale
  listing "$sys/etc/systemd/system/ssh.service.d"; listing "$sys/etc/systemd/system/ssh.socket.d")
[ "$joined_before" = "$joined_after" ] || fail "tailscale joined: SSH's files, the enabled links, the switch or the sign-in changed: $(diff <(echo "$joined_before") <(echo "$joined_after"))"
grep -E '^(systemctl|pkill|kill|ssh|sshd|sysctl) ' "$tmp/calls" | grep -q -i -E 'tailscale|ssh' && fail "tailscale joined: a command names Tailscale or SSH (the update stopped, restarted or disabled it): $(grep -E '^(systemctl|pkill|kill|ssh|sshd|sysctl) ' "$tmp/calls" | tr '\n' '|')"
ok "an update of a joined card that is switched on: both of SSH's files, SSH's two drop-ins, the switch, the sign-in and the enabled links as they were, and no systemctl, pkill or kill names Tailscale or SSH"
fresh_sys
full

grep -q -x "visudo -cf $sys/etc/sudoers.d/link705-web.unchecked" "$tmp/calls" || fail "sudo: not checked under its waiting name: $(calls)"
[ "$(line_of '^visudo')" -lt "$(line_of '^apt-get')" ] || fail "sudo: checked after the packages"
[ -e "$sys/etc/sudoers.d/link705-web.unchecked" ] && fail "sudo: the waiting file is still there"
cmp -s "$repo/deploy/link705-web.sudoers" "$sys/etc/sudoers.d/link705-web" || fail "sudo: the checked rule is not live"
[ "$(mode "$sys/etc/sudoers.d/link705-web")" = 440 ] || fail "sudo: the live rule is not 0440"
grep -q -x "chown -R root:root $sys/usr/local/lib/link705 $sys/usr/local/share/link705 $sys/opt/link705 $sys/var/lib/link705" "$tmp/calls" ||
  fail "system: the share directory (with version) is not given to root:root: $(grep '^chown' "$tmp/calls")"
cmp -s "$repo/VERSION" "$sys/usr/local/share/link705/version" && [ "$(mode "$sys/usr/local/share/link705/version")" = 644 ] || fail "system: version not installed 0644"
ok "the sudo rule is checked by visudo under a name sudo ignores, then made live; the version file is root:root 0644"
grep -q -x 'systemctl mask --now gpsd.service gpsd.socket gpsdctl@.service' "$tmp/calls" || fail "gpsd_masked: Debian's gpsd units are not masked: $(grep '^systemctl' "$tmp/calls" | tr '\n' '|')"
grep '^apt-get install' "$tmp/calls" | grep -q -e '-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold' || fail "apt_conffile_options: the apt call has no --force-confdef/--force-confold: $(grep '^apt-get' "$tmp/calls")"
ok "gpsd_masked: gpsd.service, gpsd.socket and gpsdctl@.service are masked and stopped (--now); apt installs with --force-confdef and --force-confold"
grep -E '^systemctl (enable|start|restart|try-restart|disable) ' "$tmp/calls" | grep -q -E 'gps|chrony' && fail "installs_gps_units_not_enabled: a command enables or starts a GPS unit: $(grep -E '^systemctl' "$tmp/calls" | grep -E 'gps|chrony' | tr '\n' '|')"
[ -e "$sys/etc/systemd/system/link705-gpsd.service" ] && [ -e "$sys/etc/systemd/system/link705-gps-i2c@.service" ] && [ -e "$sys/etc/systemd/system/link705-gps-hotplug@.service" ] || fail "installs_gps_units_not_enabled: a unit is missing"
grep -q -E '^chown root:root .*link705-gpsd.service' "$tmp/calls" || fail "installs_gps_units_not_enabled: link705-gpsd.service not given to root: $(grep '^chown' "$tmp/calls")"
ok "installs_gps_units_not_enabled: the three units are installed, and nothing enables, starts or restarts a GPS unit or chrony"
grep -q -x "chown root:root $sys/etc/link705/sound-saved" "$tmp/calls" || fail "system: sound-saved not given to root:root: $(grep '^chown' "$tmp/calls")"
fresh_sys; mkdir -p "$sys/etc/link705"
ln -s "$tmp/elsewhere/nothing-here" "$sys/etc/link705/sound-saved"
full
[ "$rc" -eq 0 ] || fail "system, sound-saved a dangling link: exit $rc: $(cat "$tmp/err")"
grep '^chown' "$tmp/calls" | grep -q 'sound-saved' && fail "system, sound-saved a link: chowned: $(grep '^chown' "$tmp/calls")"
ok "the system part gives sound-saved to root:root, but not one that is a link"
fresh_sys
full

# The bridge needs no sound server (bench, 2026-12-01): none is installed, and
# qft8 no longer lingers, so a card set up earlier loses its user manager and
# sound server at the next boot. Nothing is uninstalled.
fresh_sys
full
[ "$rc" -eq 0 ] || fail "no sound server: exit $rc: $(cat "$tmp/err")"
for p in pipewire-audio pulseaudio-utils; do
  grep -q -E "^(dpkg-query|apt-get) .*[ }]$p( |$)" "$tmp/calls" && fail "no sound server: $p is still in the package list: $(grep -E '^(dpkg-query|apt-get)' "$tmp/calls")"
done
grep -q -x 'loginctl disable-linger qft8' "$tmp/calls" || fail "no sound server: linger for qft8 not switched off: $(calls)"
grep -q 'enable-linger' "$tmp/calls" && fail "no sound server: linger switched on: $(calls)"
grep -q -E '^apt-get (remove|purge|autoremove)' "$tmp/calls" && fail "no sound server: something was uninstalled: $(calls)"
fresh_sys; : > "$tmp/loginctl-fails"
mkdir -p "$sys/var/lib/systemd/linger"; : > "$sys/var/lib/systemd/linger/qft8"; : > "$sys/var/lib/systemd/linger/pi"
full
[ "$rc" -eq 0 ] || fail "no sound server, no loginctl: exit $rc: $(cat "$tmp/err")"
[ -e "$sys/var/lib/systemd/linger/qft8" ] && fail "no sound server, no loginctl: the linger file for qft8 is still there"
[ -e "$sys/var/lib/systemd/linger/pi" ] || fail "no sound server, no loginctl: another user's linger file was removed"
ok "no sound server: pipewire-audio and pulseaudio-utils are not installed, nothing is uninstalled, linger for qft8 is switched off (or its file removed)"

# No user runs a sound server either: the login user's own (it lingers, for
# Raspberry Pi Connect) would put its saved levels on the radio's sound card.
# Masked for every user, and the ones running now are ended; never fatal.
sound_units='pipewire.socket pipewire.service pipewire-pulse.socket pipewire-pulse.service wireplumber.service'
fresh_sys
full
[ "$rc" -eq 0 ] || fail "sound servers: exit $rc: $(cat "$tmp/err")"
grep -q -x "systemctl --global mask $sound_units" "$tmp/calls" || fail "sound servers: not masked for every user: $(calls)"
for p in pipewire pipewire-pulse wireplumber; do
  grep -q -x "pkill -x $p" "$tmp/calls" || fail "sound servers: $p not ended: $(calls)"
done
[ "$(grep -c '^pkill' "$tmp/calls")" = 3 ] || fail "sound servers: pkill calls: $(grep '^pkill' "$tmp/calls")"
grep -q -E 'disable-linger (pi|root)|terminate-user' "$tmp/calls" && fail "sound servers: the login user's linger or session was touched: $(calls)"
grep -q 'PipeWire' "$tmp/out" || fail "sound servers: nothing said: $(cat "$tmp/out")"
ok "no sound server for any user: PipeWire and WirePlumber masked for every user, the running ones ended by name; the login user keeps its linger"

fresh_sys; : > "$tmp/mask-fails"; echo 3 > "$tmp/pkill-rc"
full
[ "$rc" -eq 0 ] || fail "sound servers, failures: exit $rc: $(cat "$tmp/err")"
grep -q -x "systemctl --global mask $sound_units" "$tmp/calls" || fail "sound servers, failures: mask not tried: $(calls)"
[ "$(grep -c '^pkill' "$tmp/calls")" = 3 ] || fail "sound servers, failures: not every pkill tried: $(grep '^pkill' "$tmp/calls")"
grep -q 'mask' "$tmp/err" && grep -q 'pkill\|end' "$tmp/err" || fail "sound servers, failures: not said: $(cat "$tmp/err")"
grep -q '^systemctl try-restart qft8-bridge' "$tmp/calls" || fail "sound servers, failures: the rest of the live part did not run: $(calls)"
grep -q -x 'systemctl enable link705-web.service' "$tmp/calls" || fail "sound servers, failures: the system part stopped: $(calls)"
fresh_sys; echo 1 > "$tmp/pkill-rc"
full
[ "$rc" -eq 0 ] || fail "sound servers, none running: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "sound servers, none running: said something: $(cat "$tmp/err")"
ok "a mask or a pkill that fails is said and does not stop the install; none running is no failure"

# Each running user manager stops its own PipeWire and WirePlumber, sockets
# first, so that a socket cannot start them again before the reboot; then the
# ones left are ended, WirePlumber first.
user_units='pipewire.socket pipewire-pulse.socket wireplumber.service pipewire-pulse.service pipewire.service'
sound_calls() { grep -E '^(systemctl --user|systemctl is-active --quiet user@|pkill)' "$tmp/calls" | tr '\n' '|'; }
fresh_sys; mkdir -p "$sys/run/user/1000" "$sys/run/user/1001"
full
[ "$rc" -eq 0 ] || fail "user managers: exit $rc: $(cat "$tmp/err")"
[ "$(sound_calls)" = "systemctl is-active --quiet user@1000.service|systemctl --user -M pi@ stop $user_units|systemctl is-active --quiet user@1001.service|pkill -x wireplumber|pkill -x pipewire-pulse|pkill -x pipewire|" ] ||
  fail "user managers: calls were $(sound_calls)"
[ "$(line_of '^systemctl --global mask')" -lt "$(line_of '^systemctl --user -M')" ] || fail "user managers: stopped before the mask"
fresh_sys; mkdir -p "$sys/run/user/1000"; : > "$tmp/user-stop-fails"; echo 3 > "$tmp/pkill-rc"
full
[ "$rc" -eq 0 ] || fail "user managers, failures: exit $rc: $(cat "$tmp/err")"
grep -q 'pi' "$tmp/err" || fail "user managers, failures: the failed stop is not said: $(cat "$tmp/err")"
[ "$(grep -c '^pkill' "$tmp/calls")" = 3 ] && grep -q '^systemctl try-restart qft8-bridge' "$tmp/calls" || fail "user managers, failures: the rest did not run: $(calls)"
fresh_sys
full
[ "$(sound_calls)" = "pkill -x wireplumber|pkill -x pipewire-pulse|pkill -x pipewire|" ] || fail "no user manager: calls were $(sound_calls)"
ok "PipeWire and WirePlumber are stopped in each running user manager (sockets first), never fatally, then the ones left ended in the order wireplumber, pipewire-pulse, pipewire; with no user manager only the kills"

# A helper still at work when the run ends keeps its writable card: it
# opened the card (rw now, card.was ro) and its own close puts it back.
fresh_sys
echo 1 > "$tmp/run/card.users"; echo rw,noatime > "$tmp/opts"
full
[ "$rc" -eq 0 ] || fail "card in use: exit $rc: $(cat "$tmp/err")"
grep -q '^mount' "$tmp/calls" && fail "card in use: remounted under a helper: $(calls)"
grep -q -i 'helper' "$tmp/err" || fail "card in use: nothing said: $(cat "$tmp/err")"
[ "$(cat "$tmp/opts")" = rw,noatime ] || fail "card in use: the card is not writable"
[ "$(cat "$tmp/run/card.users")" = 1 ] || fail "card in use: card.users is $(cat "$tmp/run/card.users"), not the helper's 1"
[ "$(cat "$tmp/run/card.was")" = ro ] || fail "card in use: card.was is $(cat "$tmp/run/card.was"): the helper's close would not put the card back"
ok "with a helper holding the card, the installer's close leaves it to that helper's close, and says so"

# Under install.sh's own hold (it exports LINK705_OUTER_HOLD=1), the one hold
# left at the end is install.sh's: no false alarm. With another helper's
# hold beside it, the alarm stays.
fresh_sys
echo 1 > "$tmp/run/card.users"; echo rw,noatime > "$tmp/opts"
LINK705_OUTER_HOLD=1 full
[ "$rc" -eq 0 ] || fail "under install.sh's hold: exit $rc: $(cat "$tmp/err")"
grep -q '!!!' "$tmp/out" "$tmp/err" && fail "under install.sh's hold: a false alarm: $(grep -h '!!!' "$tmp/out" "$tmp/err")"
[ "$(cat "$tmp/run/card.users")" = 1 ] && [ "$(cat "$tmp/opts")" = rw,noatime ] || fail "under install.sh's hold: install.sh's hold was not left to it"
fresh_sys
echo 2 > "$tmp/run/card.users"; echo rw,noatime > "$tmp/opts"
LINK705_OUTER_HOLD=1 full
grep -q '!!! A helper is still using the card' "$tmp/err" || fail "install.sh's hold and a helper's: no alarm: $(cat "$tmp/err")"
ok "under install.sh's own hold the installer says no false alarm; with a helper's hold besides, it still does"

# install.sh itself (never run here): the trap is set before the card is
# opened, and the whole script is one function called on its last line, so a
# child reading standard input cannot eat the rest of a piped script.
ish="$repo/install.sh"
trap_line=$(grep -n -E '^[[:space:]]*trap finish EXIT' "$ish" | cut -d: -f1)
open_line=$(grep -n -E '^[[:space:]]*card_open' "$ish" | cut -d: -f1)
[ -n "$trap_line" ] && [ -n "$open_line" ] && [ "$trap_line" -lt "$open_line" ] || fail "install.sh: the trap is not set before card_open"
[ "$(grep -v -E '^[[:space:]]*$' "$ish" | tail -n 1)" = 'main "$@"' ] || fail "install.sh: the last line is not main \"\$@\""
main_line=$(grep -n -x 'main() {' "$ish" | cut -d: -f1)
first_cmd=$(grep -n -v -E '^[[:space:]]*(#|$)' "$ish" | grep -v -E '^[0-9]+:(set -euo pipefail|main\(\) \{)$' | head -1 | cut -d: -f1)
[ -n "$main_line" ] && [ "$first_cmd" -gt "$main_line" ] || fail "install.sh: something runs before main()"
grep -q -E '^[[:space:]]*export LINK705_OUTER_HOLD=1' "$ish" || fail "install.sh: its hold is not marked for install-card"
ok "install.sh: the trap before card_open, the body in main() called on the last line, its hold marked for install-card"

fresh_sys; : > "$tmp/ro-fails"
full
[ "$rc" -ne 0 ] || fail "close fails: exit 0"
grep -q 'could NOT be made read-only' "$tmp/err" || fail "close fails: not said loudly: $(cat "$tmp/err")"
ok "a final close that fails is said loudly and makes the exit non-zero"

# The end when nobody reads the output any more (an SSH session that dropped, a
# "| tee" that was stopped): stdout and stderr are one pipe, and its reader
# ends in the middle of the run. Whatever the end then cannot write, and
# whichever of its steps fails, the hold is given back, the card is closed and
# the scratch directory is gone.
mkdir "$tmp/plain"; cp "$tmp/bin/"* "$tmp/plain/"
# hook <program>: the fake, which first ends the reader and then does what
# $tmp/then says, when its arguments hold the text in $tmp/when.
hook() {
  { cat <<EOT
#!/bin/sh
case "\$*" in *"\$(cat "$tmp/when")"*)
  if [ ! -e "$tmp/reader-gone" ]; then
    : > "$tmp/reader-gone"; r=\$(cat "$tmp/reader"); kill -s KILL "\$r"
    while kill -0 "\$r" 2>/dev/null; do /bin/sleep 0.05; done
    . "$tmp/then"
  fi ;;
esac
EOT
  cat; tail -n +2 "$tmp/plain/$1"; } > "$tmp/bin/$1"
}
hook visudo < /dev/null
# The boot partition: read-only when the run begins; closing it fails when
# $tmp/boot-ro-fails exists.
hook mount <<EOT
case "\$*" in *"$tmp/bootfs")
  echo "mount \$*" >> "$tmp/calls"
  case "\$*" in *remount,ro*) [ ! -e "$tmp/boot-ro-fails" ] || { echo "mount: busy" >&2; exit 32; } ;; esac
  exit 0 ;;
esac
EOT
fake findmnt 'case "$*" in *bootfs) echo ro ;; *) cat '"$tmp"'/opts ;; esac'
# The installer's scratch directory in a place of the case's own; its removal
# says that it failed when $tmp/rm-fails exists.
printf '#!/bin/sh\n[ "$*" = -d ] && [ -n "${SCRATCH:-}" ] && set -- -d "$SCRATCH/XXXXXX"\nexec "%s" "$@"\n' "$(command -v mktemp)" > "$tmp/bin/mktemp"
printf '#!/bin/sh\n"%s" "$@" || exit\ncase "$*" in "-rf ${SCRATCH:-none}/"??????) [ ! -e "%s/rm-fails" ] || { echo "rm: failed" >&2; exit 1; } ;; esac\n' \
  "$(command -v rm)" "$tmp" > "$tmp/bin/rm"
chmod 755 "$tmp/bin/"*
# LINK705_ROOT leaves the boot partition alone: a copy of the installer that
# differs in the one line that says where it is mounted.
sed "s|^boot_mount=''; .*|boot_mount='$tmp/bootfs'|" "$src/scripts/install-card.sh" > "$src/scripts/with-boot.sh"
[ "$(diff "$src/scripts/install-card.sh" "$src/scripts/with-boot.sh" | grep -c '^>')" = 1 ] || fail "setup: the line that names the boot partition was not found"

# gone <when> <then> [ignored]: a run whose reader ends at the first visudo or
# mount that holds <when>; <then> is done next. "ignored": PIPE is ignored from
# the start, as systemd does for a unit; a write then fails, and kills nothing.
gone() {
  printf '%s\n' "$1" > "$tmp/when"; printf '%s\n' "$2" > "$tmp/then"; rm -f "$tmp/reader-gone"
  SCRATCH=$(mktemp -d "$tmp/scratch.XXXXXX")
  mkdir -p "$sys/boot/firmware"; printf '[all]\n' > "$sys/boot/firmware/config.txt"
  (
    exec 2> /dev/null # bash's own word that the reader was killed
    [ "${3-}" != ignored ] || trap '' PIPE
    export SCRATCH LINK705_INSTALL_TEST=1 LINK705_ROOT="$sys" LINK705_RUN="$tmp/run"
    bash "$src/scripts/with-boot.sh" 2>&1 | sh -c 'echo $$ > "$0/reader"; exec cat > "$0/out"' "$tmp"
    exit "${PIPESTATUS[0]}"
  ); rc=$?
  [ -e "$tmp/reader-gone" ] || fail "setup: the reader never went ($1): exit $rc: $(cat "$tmp/out")"
}
# ended <what> <exit> [tried]: that exit, the hold given back, the card closed
# (tried: its close tried), the scratch directory gone.
ended() {
  [ "$(cat "$tmp/run/card.users")" = 0 ] || fail "$1: the hold on the card was not given back (exit $rc)"
  [ "$(grep '^mount' "$tmp/calls" | tail -n 1)" = 'mount -o remount,ro /' ] || fail "$1: the card was not closed last: $(calls)"
  [ "${3-}" = tried ] || [ "$(cat "$tmp/opts")" = ro,noatime ] || fail "$1: the card was left writable"
  [ -z "$(ls -A "$SCRATCH")" ] || fail "$1: the scratch directory is left"
  [ "$rc" -eq "$2" ] || fail "$1: exit $rc, not $2"
}
term='kill -s TERM "$PPID"'
# At visudo the boot partition has been closed again. The signal of the boot
# partition's case comes while it is being opened.
for pipe in kills ignored; do
  fresh_sys; gone -cf "$term" "$pipe"
  ended "reader gone, PIPE $pipe, TERM during the install" 143
  fresh_sys; : > "$tmp/visudo-refuses"; gone -cf : "$pipe"
  [ "$pipe" = kills ] && want_rc=141 || want_rc=1
  ended "reader gone, PIPE $pipe, the installer's own failure" "$want_rc"
  fresh_sys; : > "$tmp/boot-ro-fails"; gone "remount,rw $tmp/bootfs" "$term" "$pipe"
  grep -q -x "mount -o remount,ro $tmp/bootfs" "$tmp/calls" || fail "setup: the boot partition was not closed: $(calls)"
  ended "reader gone, PIPE $pipe, the boot partition cannot be closed" 143
  rm -f "$tmp/boot-ro-fails"
  fresh_sys; : > "$tmp/ro-fails"; gone -cf "$term" "$pipe"
  ended "reader gone, PIPE $pipe, the card cannot be closed" 143 tried
  fresh_sys; : > "$tmp/rm-fails"; gone -cf "$term" "$pipe"
  ended "reader gone, PIPE $pipe, removing the scratch directory fails" 143
  rm -f "$tmp/rm-fails"
done
ok "with nobody reading the output, a run that is stopped or fails gives its hold back, closes the card and removes its scratch directory, also when a step of the end fails"
cp "$tmp/plain/mount" "$tmp/plain/visudo" "$tmp/plain/findmnt" "$tmp/bin/"
rm -f "$tmp/bin/mktemp" "$tmp/bin/rm" "$src/scripts/with-boot.sh"; hash -r

# LINK705_ROOT without --root is a test's; anywhere else it is refused.
: > "$tmp/calls"; mkdir -p "$tmp/root5"
LINK705_ROOT="$tmp/root5" LINK705_RUN="$tmp/run5" bash "$src/scripts/install-card.sh" >/dev/null 2>"$tmp/err"; rc=$?
[ "$rc" -eq 2 ] || fail "LINK705_ROOT without --root: exit $rc"
grep -q 'LINK705_ROOT' "$tmp/err" || fail "LINK705_ROOT without --root: no message: $(cat "$tmp/err")"
[ -s "$tmp/calls" ] && fail "LINK705_ROOT without --root: called $(calls)"
[ -n "$(ls -A "$tmp/root5")" ] && fail "LINK705_ROOT without --root: wrote $(ls -A "$tmp/root5")"
[ -e "$tmp/run5" ] && fail "LINK705_ROOT without --root: made the run directory"
ok "LINK705_ROOT without --root is refused (exit 2) unless LINK705_INSTALL_TEST=1"

fresh_sys
full --no-live
[ "$rc" -eq 0 ] || fail "--no-live: exit $rc: $(cat "$tmp/err")"
grep -q -E '^(systemctl (daemon-reload|restart|is-active|try-restart)|systemd-tmpfiles|nmcli|amixer|alsactl|pkill)' "$tmp/calls" && fail "--no-live: live calls: $(calls)"
grep -q -x 'systemctl enable link705-web.service' "$tmp/calls" || fail "--no-live: the system part did not run"
grep -q '^under-clean' "$tmp/calls" && fail "--no-live: under-clean was called: $(calls)"
grep -q '^udevadm' "$tmp/calls" && fail "--no-live: udevadm was called: $(calls)"
grep -q -E '^systemctl (start|restart|try-restart|reload)' "$tmp/calls" && fail "--no-live: a unit was started: $(calls)"
grep -q -x 'systemctl enable link705-sound-defaults.service' "$tmp/calls" || fail "--no-live: link705-sound-defaults not enabled: $(calls)"
grep -q -x 'systemctl enable link705-hat-boot.service' "$tmp/calls" || fail "--no-live: link705-hat-boot not enabled: $(calls)"
[ -f "$sys/etc/udev/rules.d/90-link705-sound-defaults.rules" ] && [ -f "$sys/etc/link705/sound-saved" ] || fail "--no-live: the rule or sound-saved not installed"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "--no-live: the card was left writable"
ok "--no-live makes none of the live part's calls: the udev rule and the sound defaults' unit are installed and enabled, udev is not told, and nothing is started"

# The card's version is written last, only when every part that ran has
# succeeded: a run that fails leaves the earlier version, so that the card
# does not claim the new one and an update can be tried again.
vfile="$sys/usr/local/share/link705/version"
# old_card: a card whose earlier install left version 0.9-old.
old_card() { fresh_sys; mkdir -p "$(dirname "$vfile")"; echo 0.9-old > "$vfile"; }
cp "$tmp/bin/python3" "$tmp/python3.saved"
printf '#!/bin/sh\ncase "$1 $2" in "-m compileall") printf "%%s\\n" "python3 $*" >> "%s/calls"; exit 1 ;; esac\nexec "%s" "$@"\n' \
  "$tmp" "$real_python" > "$tmp/bin/python3"
for args in "" "--no-live"; do
  old_card
  # shellcheck disable=SC2086
  full $args
  [ "$rc" -ne 0 ] || fail "version, system part fails ($args): exit 0"
  grep -q '^python3 -m compileall' "$tmp/calls" || fail "version, system part fails ($args): compileall not reached: $(calls)"
  [ "$(cat "$vfile")" = 0.9-old ] || fail "version, system part fails ($args): the version is now '$(cat "$vfile")'"
  [ "$(cat "$tmp/opts")" = ro,noatime ] || fail "version, system part fails ($args): the card was left writable"
done
cp "$tmp/python3.saved" "$tmp/bin/python3"
old_card; : > "$tmp/live-fails"
full
[ "$rc" -ne 0 ] || fail "version, live part fails: exit 0"
[ "$(cat "$vfile")" = 0.9-old ] || fail "version, live part fails: the version is now '$(cat "$vfile")'"
rm -f "$tmp/live-fails"
old_card; : > "$tmp/web-dead"
full
[ "$rc" -ne 0 ] || fail "version, pages down: exit 0"
[ "$(cat "$vfile")" = 0.9-old ] || fail "version, pages down: the version is now '$(cat "$vfile")'"
rm -f "$tmp/web-dead"
for args in "" "--no-live"; do
  old_card
  # shellcheck disable=SC2086
  full $args
  [ "$rc" -eq 0 ] || fail "version, success ($args): exit $rc: $(cat "$tmp/err")"
  cmp -s "$repo/VERSION" "$vfile" && [ "$(mode "$vfile")" = 644 ] || fail "version, success ($args): the new version is not written 0644: '$(cat "$vfile")'"
done
ok "a run whose system part fails (with or without --no-live), whose live part fails, or whose pages are down leaves the earlier version; a run that succeeds writes the new one 0644"

fresh_sys
: > "$tmp/visudo-refuses"
full
[ "$rc" -eq 1 ] || fail "visudo refuses: exit $rc"
{ [ -e "$sys/etc/sudoers.d/link705-web" ] || [ -e "$sys/etc/sudoers.d/link705-web.unchecked" ]; } && fail "visudo refuses: a sudo rule is left: $(ls -A "$sys/etc/sudoers.d")"
grep -q visudo "$tmp/err" || fail "visudo refuses: nothing said: $(cat "$tmp/err")"
grep -q '^apt-get' "$tmp/calls" && fail "visudo refuses: the run went on: $(calls)"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "visudo refuses: the card was left writable"
ok "a sudo rule visudo refuses is removed, never made live, and the run fails with the card closed"

fresh_sys
: > "$tmp/web-dead"
full
[ "$rc" -ne 0 ] || fail "pages down: exit 0"
grep -q 'journalctl -u link705-web' "$tmp/err" || fail "pages down: no word on how to read why: $(cat "$tmp/err")"
grep -q '^systemctl try-restart qft8-bridge' "$tmp/calls" || fail "pages down: the rest of the live part did not run"
[ "$(cat "$tmp/opts")" = ro,noatime ] || fail "pages down: the card was left writable"
ok "pages that are not running after the restart: said loudly, the rest runs, non-zero exit"

# The Wi-Fi page's switch: a card on a saved Wi-Fi network during the run,
# with no setting yet, becomes a Wi-Fi Client; every other card is left alone.
wifi_mode="$sys/etc/link705/wifi-mode"
home_uuid=52b23b03-49e9-19ae-c940-a5c90be40170
ap_uuid=1f70507a-0705-4a05-8705-a00000000705
rm -f "$tmp/web-dead"
fresh_sys
full
[ "$rc" -eq 0 ] || fail "wifi mode, wlan0 on nothing: exit $rc: $(cat "$tmp/err")"
[ ! -e "$wifi_mode" ] || fail "wifi mode, wlan0 on nothing: a setting was written: $(cat "$wifi_mode")"
for on in "wlan0:disconnected:" "wlan0:connecting (getting IP configuration):$home_uuid" "wlan0:connected:$ap_uuid"; do
  fresh_sys; echo "$on" > "$tmp/wlan0"
  full
  [ "$rc" -eq 0 ] || fail "wifi mode, $on: exit $rc: $(cat "$tmp/err")"
  [ ! -e "$wifi_mode" ] || fail "wifi mode, $on: a setting was written: $(cat "$wifi_mode")"
  grep -q 'Wi-Fi Client' "$tmp/out" "$tmp/err" && fail "wifi mode, $on: something was said about it"
done
ok "a card on no Wi-Fi network, still connecting, or on its own network gets no switch setting: an Access Point"
for on in "wlan0:connected:$home_uuid" "wlan0:connected (site only):$home_uuid"; do
  fresh_sys; echo "$on" > "$tmp/wlan0"
  full
  [ "$rc" -eq 0 ] || fail "wifi mode, $on: exit $rc: $(cat "$tmp/err")"
  [ "$(cat "$wifi_mode" 2>/dev/null)" = client ] || fail "wifi mode, $on: the setting is '$(cat "$wifi_mode" 2>/dev/null)'"
  grep -q "the Wi-Fi page's switch was set to Wi-Fi Client" "$tmp/out" || fail "wifi mode, $on: not said: $(cat "$tmp/out")"
  [ "$(cat "$tmp/opts")" = ro,noatime ] || fail "wifi mode, $on: the card was left writable"
done
ok "a card on a saved Wi-Fi network during the run, with no switch setting: set to Wi-Fi Client, said so, card read-only at the end"
echo ap > "$wifi_mode"
full
[ "$rc" -eq 0 ] || fail "wifi mode, set to ap: exit $rc"
[ "$(cat "$wifi_mode")" = ap ] || fail "wifi mode, set to ap: changed to '$(cat "$wifi_mode")'"
grep -q "switch was set" "$tmp/out" && fail "wifi mode, set to ap: said it was set"
ok "a card whose switch is set keeps its setting, also Access Point while it is on a saved network"
rm -f "$tmp/wlan0"

# ===== TCIBridge: the downloaded copy goes once nothing runs from it =====
# rm notes the old folder's removal among the calls, and fails for it when
# $tmp/rm-fails exists.
printf '#!/bin/sh\ncase "$*" in *opt/link705-tcibridge) echo "rm $*" >> "%s/calls"; [ -e "%s/rm-fails" ] && exit 1 ;; esac\nexec /bin/rm "$@"\n' \
  "$tmp" "$tmp" > "$tmp/bin/rm"; chmod 755 "$tmp/bin/rm"; hash -r
# old_card_tci: TCIBridge downloaded, chosen, and TCI on.
old_card_tci() {
  fresh_sys; old_download "$sys"; mkdir -p "$sys/etc/systemd/system/multi-user.target.wants"
  ln -s /etc/systemd/system/link705-tci.service "$sys/etc/systemd/system/multi-user.target.wants/link705-tci.service"
}
old_card_tci; full
[ "$rc" -eq 0 ] || fail "tcibridge, live: exit $rc: $(cat "$tmp/err")"
download_gone "$sys" "tcibridge, live"
[ "$(grep -c '^rm .*opt/link705-tcibridge$' "$tmp/calls")" = 1 ] || fail "tcibridge, live: the old folder not removed once: $(calls)"
[ "$(line_of '^rm .*opt/link705-tcibridge$')" -gt "$(line_of '^systemctl try-restart link705-tci$')" ] || fail "tcibridge, live: removed before the TCI unit's restart: $(calls)"
[ "$(line_of '^rm .*opt/link705-tcibridge$')" -lt "$(line_of '^mount -o remount,ro')" ] || fail "tcibridge, live: removed after the card was closed: $(calls)"
grep -q -x "chown root:root $sys/usr/local/bin/tci-bridge" "$tmp/calls" || fail "tcibridge, live: tci-bridge not given to root: $(grep '^chown' "$tmp/calls")"
ok "a card that updates with TCIBridge chosen and TCI on: the downloaded copy is removed after try-restart link705-tci, with the card still open; the program is root's"
old_card_tci; full --no-live
[ "$rc" -eq 0 ] || fail "tcibridge, --no-live: exit $rc: $(cat "$tmp/err")"
[ ! -e "$sys/opt/link705-tcibridge" ] || fail "tcibridge, --no-live: the old folder is left"
ok "without a live part (an image build) the old folder is removed directly"
old_card_tci; full --files-only
[ "$rc" -eq 0 ] || fail "tcibridge, --files-only: exit $rc: $(cat "$tmp/err")"
grep -q '^systemctl' "$tmp/calls" && fail "tcibridge, --files-only: systemd told: $(calls)"
[ -f "$sys/opt/link705-tcibridge/current/tci-bridge" ] || fail "tcibridge, --files-only: the old folder was removed from a running card, with the TCI server not restarted"
ok "--files-only on the running card (no --root) leaves the old folder: the TCI server may still run from it"
old_card_tci; : > "$tmp/rm-fails"; full
rm -f "$tmp/rm-fails"
[ "$rc" -eq 0 ] || fail "tcibridge, not removable: exit $rc: $(cat "$tmp/err")"
grep -q -F "$sys/opt/link705-tcibridge" "$tmp/err" || fail "tcibridge, not removable: not said on standard error: $(cat "$tmp/err")"
grep -q '^removed .*/opt/link705-tcibridge' "$tmp/out" && fail "tcibridge, not removable: said to be removed"
[ -d "$sys/opt/link705-tcibridge" ] || fail "tcibridge, not removable: setup: the folder went"
[ "$(cat "$sys/$share/version")" = "$(cat "$src/VERSION")" ] || fail "tcibridge, not removable: the install did not go on to its end"
ok "an old folder that cannot be removed: said on standard error, and the install goes on"
src_was=$src; src=$nsrc
old_card_tci; full
[ "$rc" -eq 1 ] && grep -q -x -F "$refusal" "$tmp/err" || fail "no tci-bridge, running card: exit $rc: $(cat "$tmp/err")"
grep -q -E '^(mount|systemctl)' "$tmp/calls" && fail "no tci-bridge, running card: the card was opened or systemd told: $(calls)"
[ -d "$sys/opt/link705-tcibridge" ] || fail "no tci-bridge, running card: the old folder went"
src=$src_was
ok "on the running card the refusal comes before the card is opened"
rm -f "$tmp/bin/rm"; hash -r

# ===== The saved radio: a card that updates keeps the radio it serves =====
# radio-config follows no link on the way to a file, so these roots are named
# by their physical path (macOS's temporary directory is behind a link).
ptmp=$(cd "$tmp" && pwd -P)
# A stage of its own, without the two helpers that have no source any more.
rsrc="$ptmp/radio-src"; cp -R "$src" "$rsrc"
rm -f "$rsrc/deploy/helpers/tci-save.sh" "$rsrc/deploy/helpers/tci-detect.sh"
qmx_port=/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00
tb_dropin=etc/systemd/system/link705-tci.service.d/tcibridge.conf
wants=etc/systemd/system/multi-user.target.wants
server_lines='# Settings for link705-tci.service, with a word of the owner.
#   TCI_RADIO         the profile'"'"'s name (qmx, tx500mp)

# The server'"'"'s own settings
TCI_PORT=50001
TCI_MAX_TX_SECONDS=60
TCI_TX_BUFFER_MS=200
RIGCTLD_PORT=4600'
# radio_keys tx500mp|qmx|none: the radio's lines as a release before 1.5-beta4 wrote them.
radio_keys() {
  case "$1" in
    tx500mp) printf '%s\n' TCI_RADIO=tx500mp CAT_DRIVER=lab599 CAT_DEVICE=/dev/ttySC1 CAT_BAUD=9600 HAMLIB_MODEL= HAMLIB_DIGU= HAMLIB_DIGL= \
      TCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0 TCI_AUDIO_CHANNEL=right 'TCI_DEVICE_NAME=Lab599 TX-500MP' TCI_PIN=tx500mp@/dev/ttySC1 'TCI_FOUND_HOW=answered the ID command' ;;
    qmx) printf '%s\n' TCI_RADIO=qmx CAT_DRIVER=hamlib "CAT_DEVICE=$qmx_port" CAT_BAUD=115200 HAMLIB_MODEL=2057 HAMLIB_DIGU=PKTLSB HAMLIB_DIGL=none \
      TCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0 TCI_AUDIO_CHANNEL=mono 'TCI_DEVICE_NAME=QRP Labs QMX+' TCI_PIN= 'TCI_FOUND_HOW=usb name' ;;
    none) printf '%s\n' TCI_RADIO= CAT_DRIVER= CAT_DEVICE= CAT_BAUD= HAMLIB_MODEL= HAMLIB_DIGU= HAMLIB_DIGL= TCI_AUDIO_DEVICE= TCI_AUDIO_CHANNEL= \
      TCI_DEVICE_NAME= TCI_PIN= TCI_FOUND_HOW= ;;
  esac
}
# radio_json <model> <name> <port> <baud> <ptt> <sound>: the file wanted.
radio_json() {
  printf '{\n  "rig_model": %s,\n  "rig_name": "%s",\n  "serial_port": "%s",\n  "baud_rate": %s,\n  "ptt_type": "%s",\n  "audio_device": "%s"\n}\n' "$@"
}
want_tx500mp=$(radio_json 2060 "Lab599 TX-500MP" /dev/ttySC1 9600 RIG DigirigZero)
want_qmx=$(radio_json 2057 "QRP Labs QMX+" "$qmx_port" 115200 RIG Transceiver)
want_bridge=$(radio_json 2028 "Kenwood TS-480" /dev/ttySC0 38400 RTS DigirigZero)
# old_radio <radio_keys word>: $sys is a card of an earlier release, with
# these keys, a found list and the three helpers that are gone in this one.
old_radio() {
  fresh_sys
  mkdir -p "$sys/etc/link705" "$sys/var/lib/link705" "$sys/$lib" "$sys/$wants"
  { printf '%s\n' "$server_lines" | sed -n 1,2p; radio_keys "$1"; printf '%s\n' "$server_lines" | sed 1,2d; } > "$sys/etc/link705/tci.env"
  echo '{"found": []}' > "$sys/var/lib/link705/tci-found.json"
  for n in tci-save tci-detect tcibridge-config; do echo old > "$sys/$lib/$n"; done
}
# old_tcibridge: TCIBridge's file, with his name for Radio A; and its choice.
old_tcibridge() {
  mkdir -p "$sys/${tb_dropin%/*}"; echo old > "$sys/$tb_dropin"
  printf '{"rig_model": 2028, "rig_name": "Kenwood TS-480", "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_A", "baud_rate": 38400, "ptt_type": "RTS", "audio_device": "Digirig Zero (plughw:DigirigZero,0)", "rigctld_port": 4532}\n' > "$sys/etc/link705/tcibridge.json"
}
mode_link() { ln -s "/etc/systemd/system/$1.service" "$sys/$wants/$1.service"; }
# migrated <case> <wanted radio.json, or empty for none>: what every case ends with.
migrated() {
  local rj="$sys/etc/link705/radio.json" n
  [ "$rc" -eq 0 ] || fail "radio, $1: exit $rc: $(cat "$tmp/err")"
  if [ -n "$2" ]; then
    [ "$(cat "$rj" 2>/dev/null)" = "$2" ] || fail "radio, $1: radio.json is: $(cat "$rj" 2>&1)"
    [ "$(mode "$rj")" = 644 ] || fail "radio, $1: radio.json has mode $(mode "$rj")"
  else
    [ ! -e "$rj" ] || fail "radio, $1: a radio.json was made: $(cat "$rj")"
  fi
  [ "$(cat "$sys/etc/link705/tci.env")" = "$server_lines" ] || fail "radio, $1: tci.env is: $(cat "$sys/etc/link705/tci.env")"
  [ "$(mode "$sys/etc/link705/tci.env")" = 644 ] || fail "radio, $1: tci.env has mode $(mode "$sys/etc/link705/tci.env")"
  for n in etc/link705/tcibridge.json var/lib/link705/tci-found.json "$lib/tci-save" "$lib/tci-detect" "$lib/tcibridge-config"; do
    [ ! -e "$sys/$n" ] && [ ! -L "$sys/$n" ] || fail "radio, $1: $n is left"
  done
  n=$(ls "$sys/etc/link705" | grep -E '\.(json|env)\.' || true)
  [ -z "$n" ] || fail "radio, $1: a temporary file is left: $n"
}
sys="$ptmp/radio-root"; src_was=$src; src=$rsrc

old_radio tx500mp; full
migrated "TX-500MP in tci.env" "$want_tx500mp"
grep -q -x "made $sys/etc/link705/radio.json, the card's saved radio, from tci.env" "$tmp/out" || fail "radio: not said: $(cat "$tmp/out")"
before=$(listing "$sys/etc/link705"); full
[ "$rc" -eq 0 ] && [ "$(listing "$sys/etc/link705")" = "$before" ] || fail "radio: a second run changed the settings"
ok "radio: tci.env's TX-500MP on Radio B becomes radio.json, the radio's keys, the found list and the three old helpers go; a second run changes nothing"

old_radio qmx; full
migrated "QMX+ in tci.env" "$want_qmx"
ok "radio: tci.env's QMX+ becomes radio.json"

for m in link705-tci link705-varanny; do
  old_radio none; mode_link "$m"; mkdir -p "$sys/run/$m"; radio_keys qmx > "$sys/run/$m/serving"; full
  migrated "record of $m" "$want_qmx"
done
old_radio none; mkdir -p "$sys/run/link705-tci"; radio_keys qmx > "$tmp/elsewhere.serving"; ln -s "$tmp/elsewhere.serving" "$sys/run/link705-tci/serving"; full
migrated "record that is a link" ""
ok "radio: with tci.env's keys empty, the radio of the serving record (TCI's, Varanny's) is taken; a record that is a link is not read"

old_radio tx500mp; old_tcibridge; mode_link link705-tci; full
migrated "TCIBridge serves" "$want_bridge"
ok "radio: TCI on with TCIBridge chosen: taken from tcibridge.json, its port name become the device"

# The Update tab: update has put the card in standby before the installer
# runs; its marker names the mode it switches on again afterwards.
old_radio tx500mp; old_tcibridge; printf 'version=1.6\nsha256=ab\nmode=tci\ntag=v1.6\n' > "$sys/var/lib/link705/update-pending"; full
migrated "TCIBridge, update under way" "$want_bridge"
old_radio tx500mp; old_tcibridge; printf 'version=1.6\nsha256=ab\nmode=varanny\ntag=v1.6\n' > "$sys/var/lib/link705/update-pending"; full
migrated "Varanny, update under way" "$want_tx500mp"
ok "radio: during an update, in standby, the mode is the one the update's marker names"

old_radio tx500mp; old_tcibridge; mode_link link705-varanny; full
migrated "Varanny serves" "$want_tx500mp"
ok "radio: Varanny on, TCIBridge chosen: taken from tci.env"

old_radio none; old_tcibridge; full
migrated "tcibridge.json only" "$want_bridge"
ok "radio: no mode on, none in tci.env: taken from tcibridge.json"

old_radio none; full
migrated "none" ""
for text in 'not json {' '{"rig_model": 2060}' '{"rigctld_port": 4532}'; do
  old_radio none; old_tcibridge; mode_link link705-tci; printf '%s\n' "$text" > "$sys/etc/link705/tcibridge.json"; full
  migrated "tcibridge.json is $text" ""
  old_radio tx500mp; old_tcibridge; mode_link link705-tci; printf '%s\n' "$text" > "$sys/etc/link705/tcibridge.json"; full
  migrated "tci.env, tcibridge.json is $text" "$want_tx500mp"
done
ok "radio: nothing names a radio: no radio.json; a tcibridge.json that is not acceptable or names no whole radio is passed over for tci.env"

# An earlier run cut short after radio.json was written: the file is kept, the
# old settings still go.
old_radio qmx; old_tcibridge; mode_link link705-tci
printf '{"rig_model": 2060,   "baud_rate": 9600}' > "$sys/etc/link705/radio.json"; chmod 644 "$sys/etc/link705/radio.json"
full
migrated "radio.json there" '{"rig_model": 2060,   "baud_rate": 9600}'
ok "radio: a radio.json that is there is kept byte for byte, whatever the old settings say"

# radio.json cannot be written (an mv that fails for it): the run fails and
# every old setting is still there; the next run finds the radio.
old_radio tx500mp; old_tcibridge
before=$(cat "$sys/etc/link705/tci.env")
printf '#!/bin/sh\ncase "$*" in *etc/link705/radio.json) exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$tmp/bin/mv"; chmod 755 "$tmp/bin/mv"
full
rm -f "$tmp/bin/mv"; hash -r
[ "$rc" -ne 0 ] || fail "radio, not written: exit 0"
[ ! -e "$sys/etc/link705/radio.json" ] && [ "$(cat "$sys/etc/link705/tci.env")" = "$before" ] && [ -f "$sys/etc/link705/tcibridge.json" ] ||
  fail "radio, not written: the old settings did not stay"
full
migrated "after a run that failed" "$want_tx500mp"
ok "radio: when radio.json cannot be written the run fails, the old settings stay, and the next run finds the radio"

# Files only: no mode and no record is asked, tci.env before tcibridge.json.
old_radio tx500mp; old_tcibridge; mode_link link705-tci; install "$sys"
migrated "files only, both" "$want_tx500mp"
old_radio none; old_tcibridge; mkdir -p "$sys/run/link705-tci"; radio_keys qmx > "$sys/run/link705-tci/serving"; install "$sys"
migrated "files only, tcibridge.json" "$want_bridge"
fresh_sys; full --no-live
[ "$rc" -eq 0 ] || fail "radio, --no-live: exit $rc: $(cat "$tmp/err")"
[ ! -e "$sys/etc/link705/radio.json" ] || fail "radio, --no-live: the image has a radio.json"
cmp -s "$sys/etc/link705/tci.env" "$rsrc/deploy/tci.env.example" || fail "radio, --no-live: tci.env is not the example"
ok "radio: with --files-only tci.env comes before tcibridge.json whatever is switched on; --no-live on an empty root makes no radio.json"

# The radio is saved before the old GPS port is looked at: the radio's own
# port is not carried over as the GPS's.
old_radio tx500mp
mkdir -p "$sys/dev/serial/by-id"; : > "$sys/dev/ttyUSB0"; ln -s ../../ttyUSB0 "$sys/dev/serial/by-id/usb-cp-if00"
sed 's|^CAT_DEVICE=.*|CAT_DEVICE=/dev/serial/by-id/usb-cp-if00|' "$sys/etc/link705/tci.env" > "$tmp/tci.env.cp"; cp "$tmp/tci.env.cp" "$sys/etc/link705/tci.env"
printf '{"gps_device": "/dev/serial/by-id/usb-cp-if00"}\n' > "$sys/etc/link705/config.json"
install "$sys"
migrated "GPS on the radio's port" "$(radio_json 2060 "Lab599 TX-500MP" /dev/serial/by-id/usb-cp-if00 9600 RIG DigirigZero)"
[ ! -e "$sys/etc/link705/gps.env" ] || fail "radio, GPS: the radio's port was carried over: $(cat "$sys/etc/link705/gps.env")"
grep -q 'was not carried over' "$tmp/out" || fail "radio, GPS: nothing said: $(cat "$tmp/out")"
ok "radio: an old GPS setting that names the radio's port: the radio is saved, the port is not made the GPS's"
src=$src_was
