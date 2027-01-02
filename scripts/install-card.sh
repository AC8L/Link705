#!/usr/bin/env bash
# install-card.sh [--root DIR] [--files-only | --no-live]
#
# Turns a stock Raspberry Pi OS Lite (64-bit) card into a Link-705 card, or
# brings one up to date. Run as root (sudo) from the directory that
# "make card-install" fills: bin/ (link705d, benchprobe, Varanny's xara and
# varanny, and TCIBridge's tci-bridge), deploy/, web/link705web/, scripts/,
# hamlib/ and hamlib-stream/. A stage without xara and varanny, without
# tci-bridge, without hamlib/ or without hamlib-stream/ is taken too, and the
# card keeps what it has of them; but one without tci-bridge is refused on a
# card whose TCI server is TCIBridge and that has no program of its own.
# Safe to run again: the settings, the saved networks,
# the card's own network as its owner saved it, the chosen mode, qFT8 and the
# bridge's password are all kept. A card that is on a saved
# Wi-Fi network during the run, and has no setting of the Wi-Fi page's switch
# yet, is set to Wi-Fi Client, so that it stays on that network (the live
# part's keep_wifi_client).
#
# Three parts, so that an image build can run the first two where nothing is
# running:
#   files   puts the files in place; needs nothing running
#   system  packages, users, ownership, units switched on and off
#   live    tells the running system: systemd, NetworkManager, the sound
#           card, the web pages and a running bridge
# --files-only runs the first, --no-live the first two. --root DIR puts the
# files under DIR instead of / (with --files-only only; the tests use it).
#
# On the running card (no --root) the installer holds the card as any helper
# does, with card_open and card_close from the card-lib.sh it brings along: a
# read-only card (a second run) is writable for the run, a page action during
# the run neither closes the card under the installer nor has it closed under
# itself, and the last one to close puts it back. The helpers it runs open
# and close the card under that hold as usual. With --files-only --root
# nothing may look at or remount the running system, so the helpers are told
# the card is held (LINK705_CARD_HELD=1). The read-only card itself takes
# effect at the next reboot.
#
# The live part runs every step even when one before it failed, says each
# failure, and the exit is non-zero if any failed.
#
# For the tests only: LINK705_ROOT puts every path of every part under a
# stand-in, and LINK705_RUN replaces /run/link705, as for the helpers.
# LINK705_ROOT without --root is refused unless LINK705_INSTALL_TEST=1 says
# a test is running.
# Exit 0 done, 1 failed, 2 refused arguments (nothing done).
set -euo pipefail

# Whether the qFT8 bridge needs a sound server (PipeWire) running as its
# user, qft8. It does not: the bench (2026-12-01) ran the 64-bit bridge with
# none, and the phone received and transmitted. So the sound server's
# packages are not installed, and linger for qft8 is switched off, so that a
# card set up earlier loses that user's manager and sound server. On a running
# card, switching linger off normally stops that user manager (and the sound
# server under it) at once, not only at the next boot. Nothing is uninstalled.
#
# No other user runs one either. The login user keeps its linger (Raspberry
# Pi Connect needs it), and on a card set up earlier its own PipeWire and
# WirePlumber manage the radio's sound card too: WirePlumber cannot save its
# state on the read-only card, and puts its own level on the transmit control
# at a later start (40 %, measured as 0 W, docs/bench-results.md 2026-11-29).
# So PipeWire and WirePlumber are masked for every user (SOUND_UNITS), and
# the ones running now are stopped in each running user manager
# (systemctl --user -M <user>@) and then ended by name (SOUND_PROGRAMS);
# ending the login user's session would end the installer's own.
SOUND_SERVER_NEEDED=no
SOUND_UNITS="pipewire.socket pipewire.service pipewire-pulse.socket pipewire-pulse.service wireplumber.service"
SOUND_PROGRAMS="wireplumber pipewire-pulse pipewire"
# The same units as each running user manager knows them, the sockets first:
# stopped there, a socket cannot start them again before the reboot.
SOUND_USER_UNITS="pipewire.socket pipewire-pulse.socket wireplumber.service pipewire-pulse.service pipewire.service"

# The card's own network's fixed UUID (deploy/helpers/wifi.sh writes it). A
# file with this line was written by wifi itself and is the owner's.
AP_UUID=1f70507a-0705-4a05-8705-a00000000705

# The units the files part installs, and the ones the system part enables.
# No mode (qft8-bridge, link705d, link705-tci, link705-varanny, link705-hamlib) is enabled or disabled here: a new card
# starts in standby, and a card with a mode chosen keeps it. The qFT8
# download (link705-qft8-fetch) and removal (link705-qft8-remove) are
# installed but not enabled: the buttons on the qFT8 page start them, and the
# installer never starts either. link705-sound-defaults (the card's default
# sound levels) is also started by its udev rule when a USB sound device
# appears; enabled, sound.target starts it at boot too.
# Tailscale's four units (the program, the watcher, the join and the
# download) are installed and none is enabled here: the switch on the Main
# page and the Tailscale page start them, and an update never disables,
# stops or restarts one that is running. SSH is not touched by the installer
# at all (its lock is written at the join only, by the watcher). Tailscale is
# not removed from the pages, so the removal unit of an earlier build
# (OLD_UNITS) is taken away; the live part's daemon-reload tells systemd.
# The GPS's three units (gpsd, one feeder per I2C bus, the hot-plug handler)
# are installed and none is enabled or started here: the GPS and Time server
# switches (the gps helper) do that. chrony is Debian's own unit and stays as
# Debian enables it; Debian's gpsd units are masked (the system part).
# The card's update (link705-update) is installed but not enabled: the Update
# page starts it. Its resume (link705-update-resume) is enabled: at boot it
# finishes an update that was cut short, and does nothing otherwise.
# link705-hat-boot is enabled: at boot it finds a Digirig Zero hat whose
# EEPROM is blank and puts Digirig's overlay line in config.txt (hat-boot).
# TCIBridge (beta), the second TCI server of the TCI tab: its program comes
# with the card (bin/tci-bridge), and the unit that keeps the settings made on
# its page (link705-tcibridge-save) is started by PATH_UNITS'
# link705-tcibridge-save.path, which the TCI unit's drop-in wants. None is
# enabled here, and the drop-in is put in place only by the tab's choice.
# link705-tci-page, which sends port 58080 to the Radio tab, is not enabled
# either: the TCI unit wants it. link705-tcibridge-page, whose packet filter
# rule (tcibridge-page.nft, in share) lets only the card itself reach
# TCIBridge's own page, is not enabled either: the TCI unit's drop-in
# requires it. The download of an earlier release goes: its
# unit (OLD_UNITS), its unpacker, its pins, its staging folder and, once the
# TCI unit has been restarted, its program under /opt/link705-tcibridge
# (remove_old_tcibridge; --files-only on the running card leaves that one).
UNITS="qft8-bridge link705d link705-tci link705-varanny link705-hamlib link705-web link705-net link705-qft8-fetch link705-qft8-remove link705-mdns-name link705-sound-defaults link705-tailscaled link705-tailscale-watch link705-tailscale-up link705-tailscale-fetch link705-update link705-update-resume link705-hat-boot link705-gpsd link705-gps-i2c@ link705-gps-hotplug@ link705-tcibridge-save link705-tci-page link705-tcibridge-page"
PATH_UNITS="link705-tcibridge-save"
OLD_UNITS="link705-tailscale-remove link705-tcibridge-fetch"
ENABLED_UNITS="link705-web link705-net link705-mdns-name link705-sound-defaults link705-update-resume link705-hat-boot"

# The radio's lines of tci.env before 1.5-beta4, when radio.json took their place.
OLD_RADIO_KEYS='^(TCI_RADIO|CAT_DRIVER|CAT_DEVICE|CAT_BAUD|HAMLIB_MODEL|HAMLIB_DIGU|HAMLIB_DIGL|TCI_AUDIO_DEVICE|TCI_AUDIO_CHANNEL|TCI_DEVICE_NAME|TCI_PIN|TCI_FOUND_HOW)='

# The packages the system part makes sure of.
# dnsmasq-base hands out addresses on the card's own network, avahi-daemon
# answers for <bridge name>.local (mdns-name tells it the name), curl
# fetches qFT8, nftables (nft) holds the card's packet filter once it
# has joined Tailscale (without nft no join is made). rigctld and rigctl are
# not Debian's: they come with the stage (hamlib/). A card that has
# libhamlib-utils keeps it.
# gpsd, chrony and pps-tools are the GPS and the time server; chrony replaces
# systemd-timesyncd (apt removes it with -y).
PACKAGES="alsa-utils usbutils picocom tcpdump rsync strace python3-flask python3-waitress dnsmasq-base curl avahi-daemon nftables gpsd chrony pps-tools"
SOUND_PACKAGES="pipewire-audio pulseaudio-utils"

usage() { echo "install-card: usage: install-card.sh [--root DIR] [--files-only | --no-live]" >&2; exit 2; }
refuse() { echo "install-card: $1" >&2; exit 2; }
die() { echo "install-card: $1" >&2; exit 1; }

R=''; root_given=no; parts=all
while [ $# -gt 0 ]; do
  case "$1" in
    --root)
      [ $# -ge 2 ] && [ -n "$2" ] || usage
      [ -d "$2" ] || refuse "--root: no such directory: $2"
      R=$(cd "$2" && pwd); root_given=yes
      [ "$R" != / ] || R=''
      shift 2 ;;
    --files-only|--no-live)
      [ "$parts" = all ] || refuse "give one of --files-only and --no-live, not both"
      parts=${1#--}; shift ;;
    *) usage ;;
  esac
done
# Packages, users and services belong to the running system, never to a
# directory, so --root goes with --files-only only.
[ "$root_given" = no ] || [ "$parts" = files-only ] || refuse "--root needs --files-only"
# LINK705_ROOT moves every path of a run on the running system somewhere
# else: only the tests do that.
if [ "$root_given" = no ] && [ -n "${LINK705_ROOT:-}" ] && [ "${LINK705_INSTALL_TEST:-}" != 1 ]; then
  refuse "LINK705_ROOT is set ($LINK705_ROOT); unset it, or give --files-only --root DIR"
fi
if [ "$root_given" = no ] && [ "$(id -u)" -ne 0 ]; then
  die "run as root (sudo bash scripts/install-card.sh)"
fi
if [ "$root_given" = no ]; then
  R=${LINK705_ROOT:-}
fi
run=${LINK705_RUN:-$R/run/link705}

src="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for f in VERSION deploy/tcibridge-bin/rigctld.py deploy/tcibridge-bin/audio.sh deploy/tcibridge-bin/nothing.sh deploy/tcibridge-asound.conf deploy/link705-tci-tcibridge.conf deploy/tcibridge-page.nft deploy/link705-tcibridge-save.path bin/link705d bin/benchprobe deploy/link705-web.sudoers deploy/helpers/card-lib.sh deploy/helpers/hat-lib.sh deploy/digirig-zero-mixer-off.conf deploy/helpers/tailscale.sh deploy/helpers/tailscale-bind.sh deploy/helpers/tailscale-watch.sh deploy/tailscale.version deploy/tailscale.sha256 deploy/bridge-name-default.sh deploy/mdns-name.sh web/link705web/app.py \
  tci/link705tci/__main__.py deploy/link705-tci.service deploy/link705-tci-page.service deploy/link705-tcibridge-page.service deploy/helpers/tci-page.py deploy/tci.env.example \
  deploy/link705-varanny.service deploy/varanny.env.example deploy/varanny-asound.conf deploy/licenses/xara-LICENSE deploy/licenses/varanny-LICENSE deploy/licenses/tcibridge-LICENSE deploy/licenses/THIRD-PARTY-LICENSES.txt \
  deploy/link705-hamlib.service deploy/hamlib.env.example \
  scripts/install-qft8.sh scripts/bridge-env-update.sh scripts/watch-cat.sh; do
  [ -f "$src/$f" ] || die "$src/$f is missing: run this from the directory make card-install fills"
done
# Varanny's two programs come together or not at all. make card-install,
# install.sh, the image and the update file bring both; a stage put together
# without them has neither (see files_part). One without the other is a broken
# stage.
if [ -f "$src/bin/xara" ] && [ ! -f "$src/bin/varanny" ]; then
  die "$src/bin/varanny is missing, but bin/xara is there: Varanny needs both; run this from the directory make card-install fills"
elif [ ! -f "$src/bin/xara" ] && [ -f "$src/bin/varanny" ]; then
  die "$src/bin/xara is missing, but bin/varanny is there: Varanny needs both; run this from the directory make card-install fills"
fi
# TCIBridge's program may be absent too (files_part says so), except on a card
# that has TCIBridge as its TCI server and no program of its own (one whose
# program an earlier release downloaded, which the launcher no longer reads):
# its TCI unit could not start.
if [ ! -f "$src/bin/tci-bridge" ]; then
  f="$R/etc/systemd/system/link705-tci.service.d/tcibridge.conf"
  if [ -f "$f" ] && [ ! -L "$f" ] && ! { [ -f "$R/usr/local/bin/tci-bridge" ] && [ -x "$R/usr/local/bin/tci-bridge" ]; }; then
    die "this card's TCI server is TCIBridge, and this install has no tci-bridge: run this from the directory make card-install fills"
  fi
fi
# Sardar's Hamlib the same way: all five files of hamlib/, or no hamlib/ at all.
if [ -e "$src/hamlib" ]; then
  for f in rigctl rigctld models.txt COPYING COPYING.LIB; do
    [ -f "$src/hamlib/$f" ] || die "$src/hamlib/$f is missing, but $src/hamlib is there: run this from the directory make card-install fills"
  done
fi
# And the second Hamlib, of Hamlib Streaming: its five files, or none.
if [ -e "$src/hamlib-stream" ]; then
  for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
    [ -f "$src/hamlib-stream/$f" ] || die "$src/hamlib-stream/$f is missing, but $src/hamlib-stream is there: run this from the directory make card-install fills"
  done
fi

lib="$R/usr/local/lib/link705"
share="$R/usr/local/share/link705"
web="$R/opt/link705/web"
settings="$R/etc/link705/qft8-bridge.env"
config="$R/etc/link705/config.json"
tci_env="$R/etc/link705/tci.env"
varanny_env="$R/etc/link705/varanny.env"
hamlib_env="$R/etc/link705/hamlib.env"
radio_json="$R/etc/link705/radio.json"
tcibridge_old="$R/etc/link705/tcibridge.json"
sudo_rule="$R/etc/sudoers.d/link705-web"
# The rule waits under a name sudo ignores (it holds a dot) until visudo has
# passed it: a file in /etc/sudoers.d that sudo cannot read breaks sudo for
# everyone.
sudo_pending="$sudo_rule.unchecked"
tmpfiles="$R/etc/tmpfiles.d/link705.conf"
udev_rule="$R/etc/udev/rules.d/90-link705-sound-defaults.rules"
gps_udev_rule="$R/etc/udev/rules.d/90-link705-gps.rules"
gpsd_udev_override="$R/etc/udev/rules.d/60-gpsd.rules"
chrony_conf="$R/etc/chrony/chrony.conf"
boot_dir="$R/boot/firmware"
boot_mount=''; [ -n "$R" ] || boot_mount=${LINK705_BOOT:-$boot_dir}
gps_env="$R/etc/link705/gps.env"
GPS_MASKED="gpsd.service gpsd.socket gpsdctl@.service"
# The sound devices whose levels the owner saved on the Sound page; the
# card's default levels (bridge-levels) leave them alone.
sound_saved="$R/etc/link705/sound-saved"
alsa_state="$R/var/lib/alsa/asound.state"
swap_conf="$R/etc/rpi/swap.conf"
swap_dropin="$R/etc/rpi/swap.conf.d/link705.conf"
swap_file="$R/var/swap"
ap_file="$R/etc/NetworkManager/system-connections/link705-ap.nmconnection"
fstab="$R/etc/fstab"
resolv="$R/etc/resolv.conf"
cloud_dir="$R/etc/cloud"
cloud_off="$cloud_dir/cloud-init.disabled"

tmpd=$(mktemp -d)
held=no; finished=no; boot_reopen=no; boot_skip=no
# finish: runs once, on every way out but a kill -9: remove the scratch
# directory and release the hold on the card. A close that fails is said
# loudly and makes the exit non-zero.
# Every step is tried, whatever became of the ones before it. Another signal
# does not cut the end short, nor does PIPE: when nobody reads the output any
# more (an SSH session that dropped), a line that cannot be written only
# fails. So each step and each message needs its own "||": set -e would end
# the rest at the first one that fails. PIPE is ignored before any other
# command, "local" too: when PIPE is what ended the run, bash 5.3 (not the
# card's 5.2) is ended by it again at the next command of its own.
finish() {
  rc=$?
  trap '' INT TERM HUP PIPE
  local users
  [ "$finished" = no ] || return 0
  finished=yes
  rm -rf "$tmpd" || true
  # The boot partition opened for the GPS settings is closed again, also after
  # a failed write.
  if [ "$boot_reopen" = yes ]; then
    boot_reopen=no
    mount -o remount,ro "$boot_mount" ||
      echo "install-card: $boot_mount could not be made read-only again (the next boot puts that right)" >&2 || true
  fi
  if [ "$held" = yes ]; then
    held=no
    if card_close; then
      users=$(_card_users)
      if [ "$users" -eq 1 ] && [ "${LINK705_OUTER_HOLD:-}" = 1 ]; then
        : # The one hold left is install.sh's (it says so): it closes the card itself.
      elif [ "$users" -gt 0 ]; then
        {
          echo
          echo "!!! A helper is still using the card: it stays writable until that helper is"
          echo "!!! done (it then makes the card read-only) or the card reboots."
          echo
        } >&2 || true
      elif [ "$(cat "$run/card.was" 2>/dev/null)" = ro ]; then
        echo "The card is read-only again." || true
      fi
    else
      {
        echo
        echo "!!! install-card: the card could NOT be made read-only again; it stays writable until the next reboot."
        echo
      } >&2 || true
      [ "$rc" -ne 0 ] || rc=1
    fi
  fi
  [ "$rc" -eq 0 ] || echo "install-card: FAILED (exit $rc); see the messages above" >&2 || true
  exit "$rc"
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

if [ "$root_given" = yes ]; then
  # Files into a directory: nothing may call findmnt or mount.
  export LINK705_CARD_HELD=1
else
  # The running card: an ordinary hold, as any helper takes. The hold is
  # counted before the open, so that a signal during it still ends in the
  # close (card_open takes it back if the open fails).
  unset LINK705_CARD_HELD
  export LINK705_RUN="$run"
  . "$src/deploy/helpers/card-lib.sh"
  held=yes
  card_open || die "cannot make the card writable"
  [ "$(cat "$run/card.was" 2>/dev/null)" != ro ] || echo "The card was read-only: writable for this run."
fi

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

updated=0; kept=0
# put <source> <target> <mode>: install a file, unless the target already
# holds the same content with the same mode.
put() {
  local s=$1 t=$2 m=$3
  if [ -f "$t" ] && [ ! -L "$t" ] && cmp -s "$s" "$t" && [ "$(mode_of "$t")" = "$m" ]; then
    kept=$((kept + 1)); return 0
  fi
  [ -d "$(dirname "$t")" ] || install -d -m 755 "$(dirname "$t")"
  install -m "$m" "$s" "$t"
  updated=$((updated + 1))
}

# dir <path> <mode>: a directory with that mode.
dir() {
  [ -d "$1" ] || install -d -m "$2" "$1"
  [ "$(mode_of "$1")" = "$2" ] || chmod "$2" "$1"
}

# radio_from <where> <radio-config arguments...>: the radio that this answer
# of radio-config names (its input is this function's), kept as
# $tmpd/radio.json with where it came from in radio_was. 0 when it names one:
# a model and a baud rate, without which no service serves it. What
# radio-config refuses is said and passed over.
radio_from() {
  local from=$1 r=0; shift
  "$lib/radio-config" "$@" > "$tmpd/radio.json" 2> "$tmpd/radio.err" || r=$?
  case "$r" in
    0) grep -q '^  "rig_model": ' "$tmpd/radio.json" && grep -q '^  "baud_rate": ' "$tmpd/radio.json" || return 1
       radio_was=$from ;;
    1) echo "the radio in $from was passed over: $(tail -n 1 "$tmpd/radio.err")"; return 1 ;;
    3) return 1 ;;
    *) die "radio-config failed (exit $r) on $from: $(tail -n 1 "$tmpd/radio.err")" ;;
  esac
}
radio_from_tci_env() { [ -f "$tci_env" ] && radio_from tci.env from-env --radios "$share/radios" < "$tci_env"; }
radio_from_tcibridge() { radio_from tcibridge.json from-tcibridge "$tcibridge_old"; }
# The record of the radio being served just now (a QMX+ known by its USB name
# is served without being in tci.env). Written by the service's user: no link
# is followed.
radio_from_serving() {
  local f
  for f in "$R/run/link705-tci/serving" "$R/run/link705-varanny/serving"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    ! radio_from "the radio being served" from-env --radios "$share/radios" < "$f" || return 0
  done
  return 1
}
# remove_old_tcibridge: the program an earlier release downloaded, once the
# card has the one that came with it. A link there goes, nothing behind it.
# Never fatal: a failure is said and the install goes on.
remove_old_tcibridge() {
  local old="$R/opt/link705-tcibridge" program="$R/usr/local/bin/tci-bridge"
  [ -e "$old" ] || [ -L "$old" ] || return 0
  [ -f "$program" ] && [ -x "$program" ] || return 0
  if rm -rf -- "${old:?}"; then
    echo "removed $old (TCIBridge now comes with the card's software)"
  else
    echo "install-card: could not remove $old, which is no longer used" >&2
  fi
}
# tci_is_on: TCI is the mode switched on. An update from the Update tab has
# put the card in standby before it runs this; its marker names the mode.
tci_is_on() {
  local marker="$R/var/lib/link705/update-pending"
  [ ! -L "$R/etc/systemd/system/multi-user.target.wants/link705-tci.service" ] || return 0
  [ -f "$marker" ] && [ ! -L "$marker" ] && grep -q -x 'mode=tci' "$marker"
}

files_part() {
  echo "== files"
  local f b name tci_announce radio_was=''

  for f in "$src"/bin/*; do put "$f" "$R/usr/local/bin/$(basename "$f")" 755; done
  # Without Varanny's programs (a stage put together without them) everything
  # else is installed, and the varanny and xara already on the card, if any,
  # are left as they are. A card without them has Varanny off: its precheck
  # refuses a start and the pages grey the switch.
  [ -f "$src/bin/xara" ] || echo "Varanny's programs (varanny and xara) are not in this install: Varanny stays off on a card that does not have them already."
  [ -f "$src/bin/tci-bridge" ] || echo "TCIBridge's program (tci-bridge) is not in this install: TCIBridge cannot be chosen on a card that does not have it already."

  dir "$lib" 755
  dir "$share" 755
  dir "$share/licenses" 755
  # The second Hamlib (build-hamlib.sh --stream), for Hamlib Streaming only.
  # Before the helpers: an install that is cut short must not leave their new
  # launcher with the rigctld of an earlier release. The other way round works.
  if [ -d "$src/hamlib-stream" ]; then
    dir "$lib/hamlib-stream" 755
    put "$src/hamlib-stream/rigctld" "$lib/hamlib-stream/rigctld" 755
    for name in COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do put "$src/hamlib-stream/$name" "$share/licenses/hamlib-stream-$name" 644; done
  else
    echo "Hamlib Streaming (Experimental) is not in this install: it stays off on a card that does not have it already."
  fi

  # Every helper, so one added later needs no change here.
  for f in "$src"/deploy/helpers/*; do
    b=$(basename "$f")
    case "$b" in
      card-lib.sh|hat-lib.sh|tci-lib.sh) put "$f" "$lib/$b" 644 ;;
      *.sh|*.py) put "$f" "$lib/${b%.*}" 755 ;;
      *) die "deploy/helpers/$b is neither .sh nor .py" ;;
    esac
  done
  # Helpers no longer shipped are removed.
  for name in tci-save tci-detect tcibridge-config tcibridge-unpack; do
    [ ! -e "$src/deploy/helpers/$name.sh" ] && [ ! -e "$src/deploy/helpers/$name.py" ] || continue
    if [ -e "$lib/$name" ] || [ -L "$lib/$name" ]; then rm -f "$lib/$name"; echo "removed $lib/$name"; fi
  done
  # TCIBridge's stand-ins, under the names his program looks for on PATH
  # (tcibridge-run puts this folder first): the filter in front of rigctld,
  # the hat's one side for arecord and aplay, and nothing for amixer (the
  # Sound page's levels stay) and avahi-publish-service (the card announces).
  dir "$lib/tcibridge-bin" 755
  # rigctld-tx500mp: the name TCIBridge looks up first for the TX-500MP
  # (model 2060); found anywhere else it would run without the filter.
  for name in rigctld rigctld-tx500mp; do put "$src/deploy/tcibridge-bin/rigctld.py" "$lib/tcibridge-bin/$name" 755; done
  for name in arecord aplay; do put "$src/deploy/tcibridge-bin/audio.sh" "$lib/tcibridge-bin/$name" 755; done
  for name in amixer avahi-publish-service; do put "$src/deploy/tcibridge-bin/nothing.sh" "$lib/tcibridge-bin/$name" 755; done
  put "$src/deploy/qft8-bridge-run.sh" "$lib/qft8-bridge-run" 755
  put "$src/deploy/bridge-name-default.sh" "$lib/bridge-name-default" 755
  put "$src/deploy/mdns-name.sh" "$lib/mdns-name" 755
  put "$src/deploy/qft8-bridge-precheck.sh" "$lib/bridge-precheck" 755
  put "$src/deploy/qft8-bridge-radio.sh" "$lib/bridge-radio" 755
  put "$src/deploy/qft8-bridge-levels.sh" "$lib/bridge-levels" 755
  put "$src/scripts/install-qft8.sh" "$lib/install-qft8" 755
  put "$src/scripts/bridge-env-update.sh" "$lib/bridge-env-update" 755
  put "$src/scripts/watch-cat.sh" "$lib/watch-cat" 755
  put "$src/deploy/remount.sh" "$R/usr/local/sbin/remount" 755

  dir "$share/radios" 755
  for f in "$src"/deploy/radios/*; do put "$f" "$share/radios/$(basename "$f")" 644; done
  # The settings examples (the bridge's, config.json's, TCI's, Varanny's
  # and Hamlib Streaming's)
  # stay on the card as the factory copies, which factory-reset puts back;
  # with them the pinned versions and checksums, the read-only lists and
  # Varanny's ALSA file.
  for name in qft8.sha256 qft8.version tailscale.sha256 tailscale.version readonly-extras.conf readonly-units.conf qft8-bridge.env.example config.example.json tci.env.example varanny.env.example hamlib.env.example varanny-asound.conf tcibridge-asound.conf link705-tci-tcibridge.conf tcibridge-page.nft; do
    put "$src/deploy/$name" "$share/$name" 644
  done
  # The pins of TCIBridge's download, which an earlier release installed.
  for name in tcibridge.version tcibridge.sha256; do
    f="$share/$name"
    if [ -e "$f" ] || [ -L "$f" ]; then rm -f "$f"; echo "removed $f"; fi
  done
  # The template of Hamlib Streaming's announcement, which an earlier release
  # installed.
  f="$share/avahi-hamlib.service"
  if [ -e "$f" ] || [ -L "$f" ]; then rm -f "$f"; echo "removed $f"; fi
  # The licences of XARA, Varanny and TCIBridge, and of the libraries built
  # into the card's programs, which travel with them.
  for name in xara-LICENSE varanny-LICENSE tcibridge-LICENSE THIRD-PARTY-LICENSES.txt; do put "$src/deploy/licenses/$name" "$share/licenses/$name" 644; done
  # Sardar's Hamlib (build-hamlib.sh), the one the card's services use, but for
  # Hamlib Streaming (above), its model list and its licences. Without hamlib/ in the stage, what the
  # card has already is left as it is.
  if [ -d "$src/hamlib" ]; then
    dir "$lib/hamlib" 755
    for name in rigctl rigctld; do put "$src/hamlib/$name" "$lib/hamlib/$name" 755; done
    put "$src/hamlib/models.txt" "$share/hamlib-models.txt" 644
    for name in COPYING COPYING.LIB; do put "$src/hamlib/$name" "$share/licenses/hamlib-$name" 644; done
  else
    echo "Hamlib's programs are not in this install: the TCI Server and Varanny serve only the TX-500MP on a card that does not have them already."
  fi
  # The card's version is not written here: it is the run's very last action
  # (see the end of this file).

  # The web program: web/link705web only, without what Python or pytest left
  # behind. Files no longer shipped are removed; the system part compiles it.
  dir "$R/opt/link705" 755
  dir "$web" 755
  dir "$web/link705web" 755
  (cd "$src/web/link705web" && find . \( -name __pycache__ -o -name .pytest_cache \) -prune -o -type d -print) |
    while IFS= read -r f; do dir "$web/link705web/${f#./}" 755; done
  while IFS= read -r f; do
    put "$src/web/link705web/$f" "$web/link705web/${f#./}" 644
  done < <(cd "$src/web/link705web" && find . \( -name __pycache__ -o -name .pytest_cache \) -prune -o -type f -print)
  while IFS= read -r f; do
    [ -e "$src/web/link705web/$f" ] || { rm -f "$web/link705web/$f"; echo "removed $web/link705web/${f#./}"; }
  done < <(cd "$web/link705web" && find . -name __pycache__ -prune -o -type f -print)

  # The TCI server (tci/link705tci, the standard library only), which
  # tci-run starts from $lib/tci. Files no longer shipped are removed.
  dir "$lib/tci" 755
  dir "$lib/tci/link705tci" 755
  for f in "$src"/tci/link705tci/*.py; do put "$f" "$lib/tci/link705tci/$(basename "$f")" 644; done
  for f in "$lib"/tci/link705tci/*.py; do
    [ -e "$f" ] || continue
    [ -e "$src/tci/link705tci/$(basename "$f")" ] || { rm -f "$f"; echo "removed $f"; }
  done

  for name in $UNITS; do put "$src/deploy/$name.service" "$R/etc/systemd/system/$name.service" 644; done
  for name in $PATH_UNITS; do put "$src/deploy/$name.path" "$R/etc/systemd/system/$name.path" 644; done
  # A card that chose TCIBridge runs the TCI unit through a drop-in, a copy
  # of the source in share: it becomes this release's, so a change to it
  # reaches that card. A card that did not choose it gets none; a link there
  # is not the choice and is left as it is.
  tcibridge_dropin="$R/etc/systemd/system/link705-tci.service.d/tcibridge.conf"
  if [ -f "$tcibridge_dropin" ] && [ ! -L "$tcibridge_dropin" ]; then
    put "$src/deploy/link705-tci-tcibridge.conf" "$tcibridge_dropin" 644
  fi
  for name in $OLD_UNITS; do
    f="$R/etc/systemd/system/$name.service"
    if [ -e "$f" ] || [ -L "$f" ]; then rm -f "$f"; echo "removed $f"; fi
  done
  put "$src/deploy/link705-sound-defaults.rules" "$udev_rule" 644
  # The GPS: the card's own udev rule, and an empty 60-gpsd.rules over Debian's
  # (it hands every USB serial port to gpsd); /etc/default/gpsd; the files
  # that gps on and gps timeserver-on copy from $share, and the one
  # tci-announce does (the TCI server's announcement); i2c-dev at boot.
  put "$src/deploy/link705-gps.rules" "$gps_udev_rule" 644
  put "$src/deploy/gpsd-no-hotplug.rules" "$gpsd_udev_override" 644
  put "$src/deploy/gpsd.default" "$R/etc/default/gpsd" 644
  for name in avahi-gpsd.service avahi-ntp.service avahi-tci.service nm-dnsmasq-ntp.conf; do
    put "$src/deploy/$name" "$share/$name" 644
  done
  put "$src/deploy/modules-i2c.conf" "$R/etc/modules-load.d/link705-i2c.conf" 644
  # chrony: ours replaces Debian's, which is kept once as .link705-orig.
  if [ -f "$chrony_conf" ] && ! cmp -s "$src/deploy/chrony.conf" "$chrony_conf" && [ ! -e "$chrony_conf.link705-orig" ]; then
    cp -p "$chrony_conf" "$chrony_conf.link705-orig"
    echo "kept $chrony_conf as $chrony_conf.link705-orig"
  fi
  put "$src/deploy/chrony.conf" "$chrony_conf" 644
  put "$src/deploy/chrony-link705.conf" "$R/etc/systemd/system/chrony.service.d/link705.conf" 644
  # Digirig Zero's own mixer service (on a card set up with Digirig's
  # software) would put Digirig's levels back at every boot: it is skipped.
  dir "$R/etc/systemd/system/digirig-zero-mixer.service.d" 755
  put "$src/deploy/digirig-zero-mixer-off.conf" "$R/etc/systemd/system/digirig-zero-mixer.service.d/link705-read-only.conf" 644

  [ -d "$R/etc/sudoers.d" ] || install -d -m 750 "$R/etc/sudoers.d"
  put "$src/deploy/link705-web.sudoers" "$sudo_pending" 440

  printf '%s\n' '# The run directory of the Link-705 helpers. Made by install-card.sh.' \
    'd /run/link705 0755 root root -' > "$tmpd/link705.conf"
  put "$tmpd/link705.conf" "$tmpfiles" 644

  dir "$R/var/lib/link705" 755
  dir "$R/var/lib/link705/staging" 755
  dir "$R/var/lib/link705/staging-update" 755
  # The staging folder of TCIBridge's download: a folder with its contents, a
  # link alone.
  f="$R/var/lib/link705/staging-tcibridge"
  if [ -e "$f" ] || [ -L "$f" ]; then rm -rf -- "${f:?}"; echo "removed $f"; fi
  echo "files: $updated installed or updated, $kept already up to date"

  # The settings: made once and then kept. bridge-env-update also adds the
  # keys a newer example has, before the live part restarts a running bridge
  # whose pre-start check needs them.
  dir "$R/etc/link705" 755
  if [ -e "$config" ]; then
    echo "kept $config"
  else
    install -m 640 "$src/deploy/config.example.json" "$config"
    echo "made $config from the example"
  fi
  bash "$lib/bridge-env-update" "$settings" "$src/deploy/qft8-bridge.env.example" "$config"
  [ "$(mode_of "$settings")" = 644 ] || chmod 644 "$settings"
  # The TCI server's settings: made once (no radio chosen), then kept.
  if [ -e "$tci_env" ]; then
    echo "kept $tci_env"
  else
    install -m 644 "$src/deploy/tci.env.example" "$tci_env"
    echo "made $tci_env from the example"
  fi
  # The TCI server's announcement on the network (tci-announce): set-mode
  # writes it when TCI is switched on. A card that updates with TCI switched
  # on (its unit enabled) from a version without the announcement gets it
  # here; with TCI off there is none. Never fatal: the server's address can
  # always be typed.
  if [ -L "$R/etc/systemd/system/multi-user.target.wants/link705-tci.service" ]; then tci_announce=on; else tci_announce=off; fi
  LINK705_ROOT="$R" LINK705_LIB="$lib" LINK705_SHARE="$share" bash "$lib/tci-announce" "$tci_announce" ||
    echo "install-card: the TCI server's announcement on the network could not be switched $tci_announce; switch TCI off and on to try again" >&2
  # Varanny's settings: made once (no callsign), then kept. A card that
  # updates from before Varanny gets the file here, with Varanny off.
  if [ -e "$varanny_env" ]; then
    echo "kept $varanny_env"
  else
    install -m 644 "$src/deploy/varanny.env.example" "$varanny_env"
    echo "made $varanny_env from the example"
  fi
  # Hamlib Streaming's settings the same way: the unit cannot start without
  # the file.
  if [ -e "$hamlib_env" ]; then
    echo "kept $hamlib_env"
  else
    install -m 644 "$src/deploy/hamlib.env.example" "$hamlib_env"
    echo "made $hamlib_env from the example"
  fi

  # The saved radio (radio.json, the Radio tab's). A card from before 1.5-beta4 has
  # none: made once from the radio it serves now, so that it goes on serving
  # it. TCIBridge's own settings first when TCI is on with TCIBridge chosen;
  # else tci.env, then the radio being served, and only then TCIBridge's. With
  # --files-only or --no-live nothing is asked of what is switched on or
  # running. A card where none names a radio gets no file. Before the GPS port
  # below, which must not be the radio's. The old settings go after it, once
  # radio.json is safely written: a run cut short in between finds it here.
  if [ -e "$radio_json" ] || [ -L "$radio_json" ]; then
    echo "kept $radio_json"
  else
    if [ "$parts" = all ]; then
      if [ -f "$tcibridge_dropin" ] && [ ! -L "$tcibridge_dropin" ] && tci_is_on; then
        radio_from_tcibridge || radio_from_tci_env || radio_from_serving || true
      else
        radio_from_tci_env || radio_from_serving || radio_from_tcibridge || true
      fi
    else
      radio_from_tci_env || radio_from_tcibridge || true
    fi
    if [ -n "$radio_was" ]; then
      (. "$src/deploy/helpers/card-lib.sh"; write_atomic "$radio_json" 0644) < "$tmpd/radio.json" ||
        die "$radio_json could not be written; the radio's earlier settings were left as they are"
      echo "made $radio_json, the card's saved radio, from $radio_was"
    fi
  fi

  # Hamlib Streaming's announcement file, which an earlier release wrote:
  # rigctld announces itself now, and a card that updates would announce twice.
  f="$R/etc/avahi/services/link705-hamlib.service"
  if [ -e "$f" ] || [ -L "$f" ]; then rm -f "$f"; echo "removed $f"; fi

  # The GPS port of an earlier version (config.json's gps_device, the old
  # Initialize GPS field): carried over once, into gps.env, which the gps
  # helper reads, and only when the gps helper says it may be the GPS port
  # (port-ok: a listed by-id port that is none of the radios' CAT ports). The
  # old field only compared names, so it may hold a radio's port. Nothing is
  # done if gps.env exists, the value is empty or not a string, or config.json
  # cannot be read.
  if [ ! -e "$gps_env" ] && [ ! -L "$gps_env" ] && [ -f "$config" ]; then
    gps_old=$(python3 -c 'import json, sys
v = json.load(open(sys.argv[1])).get("gps_device", "")
print(v if isinstance(v, str) and "\n" not in v and "\r" not in v else "")' "$config" 2>/dev/null || true)
    if [ -n "$gps_old" ]; then
      gps_why=''; gps_env_cmd=(env LINK705_ROOT="$R" LINK705_LIB="$lib" LINK705_RUN="$run" bash "$lib/gps")
      if "${gps_env_cmd[@]}" known "$gps_old" </dev/null >/dev/null 2>&1; then
        gps_why="the card finds that GPS by itself"
      elif "${gps_env_cmd[@]}" port-ok "$gps_old" </dev/null >/dev/null 2>&1; then
        printf 'GPS_PORT=%s\n' "$gps_old" | (. "$src/deploy/helpers/card-lib.sh"; write_atomic "$gps_env" 0644) ||
          gps_why="$gps_env could not be written"
      else
        gps_why="it is a radio's port, or not a serial port the card lists"
      fi
      if [ -z "$gps_why" ]; then
        echo "made $gps_env from config.json's gps_device: $gps_old"
      else
        echo "the old GPS port ($gps_old) was not carried over: $gps_why; choose the GPS port again on the GPS tab if it is needed"
      fi
    fi
  fi

  # The radio's old settings, now that radio.json is the one place: its keys
  # in tci.env (every other line stays; a file as shipped is left alone),
  # TCIBridge's own file and the list of radios found.
  if [ -f "$tci_env" ] && ! cmp -s "$src/deploy/tci.env.example" "$tci_env" && grep -q -E "$OLD_RADIO_KEYS" "$tci_env"; then
    sed -E "/$OLD_RADIO_KEYS/d" "$tci_env" > "$tmpd/tci.env"
    (. "$src/deploy/helpers/card-lib.sh"; write_atomic "$tci_env" 0644) < "$tmpd/tci.env" || die "could not take the radio's old keys out of $tci_env"
    echo "took the radio's old keys out of $tci_env"
  fi
  for f in "$tcibridge_old" "$R/var/lib/link705/tci-found.json"; do
    if [ -f "$f" ] || [ -L "$f" ]; then rm -f "$f"; echo "removed $f"; fi
  done

  # The sound devices the owner saved: made once and then kept. Fresh (and in
  # the image), empty: every USB sound device gets the card's default levels.
  # On an upgrade from before this list (none, but levels stored by ALSA),
  # every card with stored levels counts as saved: the owner may have saved
  # them on the Sound page, and putting 100 % over a saved transmit level
  # could overdrive a radio on the air.
  if [ -L "$sound_saved" ] || { [ -e "$sound_saved" ] && [ ! -f "$sound_saved" ]; }; then
    # A link, or not a plain file (only root could have made it so): left as
    # it is, as the factory reset leaves it, and nothing done through it.
    echo "left $sound_saved as it is: it is a link or not a plain file"
  elif [ -e "$sound_saved" ]; then
    # Readable by the bridge (the user qft8): a list it cannot read would
    # stop the card's defaults altogether.
    [ "$(mode_of "$sound_saved")" = 644 ] || chmod 644 "$sound_saved"
    echo "kept $sound_saved"
  elif [ -f "$alsa_state" ]; then
    sed -n 's/^state\.\([A-Za-z0-9_]\{1,15\}\) {[[:space:]]*$/\1/p' "$alsa_state" | awk '!seen[$0]++' > "$tmpd/sound-saved"
    install -m 644 "$tmpd/sound-saved" "$sound_saved"
    echo "made $sound_saved from $alsa_state: the levels stored before this version stay as they are on $(wc -l < "$sound_saved" | tr -d ' ') sound device(s); the card's defaults are not put over them"
  else
    install -m 644 /dev/null "$sound_saved"
    echo "made $sound_saved with no device in it: every USB sound device gets the card's default levels until its own are saved on the Sound page"
  fi

  # The card's own network. A file with the fixed UUID line is the owner's
  # (wifi ap-save) and is kept; anything else is replaced by the shipped one.
  # A kept file from before pmf=1 gains that line after key-mgmt=wpa-psk (with
  # protected management frames on, an iPhone cannot join); nothing else in it
  # changes.
  if [ -f "$ap_file" ] && grep -q -x "uuid=$AP_UUID" "$ap_file"; then
    if grep -q -x 'pmf=1' "$ap_file"; then
      echo "kept the card's own network ($ap_file)"
    elif grep -q -x 'key-mgmt=wpa-psk' "$ap_file"; then
      ap_tmp=$(mktemp "$ap_file.XXXXXX") || die "could not write next to $ap_file"
      if awk '{ print } !added && $0 == "key-mgmt=wpa-psk" { print "pmf=1"; added = 1 }' "$ap_file" > "$ap_tmp" &&
        chmod 600 "$ap_tmp" && mv -f "$ap_tmp" "$ap_file"; then
        echo "kept the card's own network ($ap_file), with pmf=1 added so that phones can join it"
      else
        rm -f "$ap_tmp"
        die "could not add pmf=1 to $ap_file"
      fi
    else
      echo "kept the card's own network ($ap_file); it has no key-mgmt=wpa-psk line, so pmf=1 was not added"
    fi
  else
    LINK705_ROOT="$R" LINK705_LIB="$lib" LINK705_RUN="$run" bash "$lib/wifi" ap-default </dev/null ||
      die "could not write the card's own network"
    echo "wrote the card's own network as shipped: Link-705"
  fi

  # The name servers. NetworkManager writes /etc/resolv.conf as a plain file,
  # which it cannot do on a read-only card, and it always writes its own copy
  # in /run as well: a link to that copy follows the network the card is on.
  # A link that is there already, wherever it points, is someone's choice.
  if [ -L "$resolv" ]; then
    echo "kept $resolv: a link already"
  else
    [ ! -e "$resolv" ] || [ -e "$resolv.link705-orig" ] || cp -p "$resolv" "$resolv.link705-orig"
    rm -f "$resolv.link705-new"
    ln -s /run/NetworkManager/resolv.conf "$resolv.link705-new"
    mv -f "$resolv.link705-new" "$resolv"
    echo "made $resolv a link to NetworkManager's copy in /run (the original is $resolv.link705-orig)"
  fi

  # The read-only card, from the next boot on.
  fstab_result=refused
  if bash "$lib/readonly-fstab" "$fstab" "$share/readonly-extras.conf" > "$tmpd/fstab" 2> "$tmpd/fstab.err"; then
    if cmp -s "$tmpd/fstab" "$fstab"; then
      fstab_result=kept
      echo "kept $fstab: already set up for a read-only card"
    else
      [ -e "$fstab.link705-orig" ] || cp -p "$fstab" "$fstab.link705-orig"
      install -m "$(mode_of "$fstab")" "$tmpd/fstab" "$fstab.link705-new"
      sync
      mv "$fstab.link705-new" "$fstab"
      fstab_result=changed
      echo "set up $fstab for a read-only card (the original is $fstab.link705-orig)"
    fi
  else
    {
      echo
      echo "!!! WARNING: $fstab was NOT changed: readonly-fstab refused it:"
      sed 's/^/!!!   /' "$tmpd/fstab.err"
      echo "!!! The card will stay writable after a reboot. Everything else is installed."
      echo
    } >&2
  fi
  # The GPS's boot settings (config.txt: PPS and I2C bus 3; cmdline.txt is not
  # the GPS's and is left alone), written as fstab is: the
  # text comes from gps-boot, the original is kept once, the new file is
  # written beside the old and moved over it only when it differs. A file that
  # gps-boot refuses or prints nothing for is left alone, said loudly. The boot
  # partition is read-only on a card set up earlier: it is opened for the
  # step and closed again.
  boot_file() {
    local verb=$1 f="$boot_dir/$2" t="$tmpd/boot.$2"
    [ "$boot_skip" = no ] || return 0
    [ -f "$f" ] || { echo "no $f: its GPS settings were not made"; return 0; }
    if bash "$lib/gps-boot" "$verb" "$f" > "$t" 2> "$t.err" && [ -s "$t" ]; then
      if cmp -s "$t" "$f"; then
        echo "kept $f: already set up for the GPS"
      else
        [ -e "$f.link705-orig" ] || cp -p "$f" "$f.link705-orig"
        install -m "$(mode_of "$f")" "$t" "$f.link705-new"
        sync
        mv "$f.link705-new" "$f"
        echo "set up $f for the GPS (the original is $f.link705-orig)"
      fi
    else
      {
        echo
        echo "!!! WARNING: $f was NOT changed: gps-boot refused it or gave nothing:"
        sed 's/^/!!!   /' "$t.err"
        echo "!!! The GPS's PPS and I2C bus 3 need that file; the rest is installed."
        echo
      } >&2
    fi
  }
  if [ -n "$boot_mount" ] && [ -d "$boot_dir" ] && opts=$(findmnt -no OPTIONS "$boot_mount" 2>/dev/null) && [ -n "$opts" ]; then
    case ",$opts," in
      # Raised before the open: a signal during it still ends in the close.
      *,ro,*) boot_reopen=yes
              if ! mount -o remount,rw "$boot_mount"; then
                boot_reopen=no; boot_skip=yes
                echo "install-card: $boot_mount could not be made writable; its GPS settings were not made" >&2
              fi ;;
    esac
  fi
  boot_file config config.txt
  if [ "$boot_reopen" = yes ]; then
    boot_reopen=no
    mount -o remount,ro "$boot_mount" || echo "install-card: $boot_mount could not be made read-only again (the next boot puts that right)" >&2
  fi

  # mount prints a hint at every boot when fstab is newer than the moment
  # systemd started, and on a card with no clock chip that moment is the time
  # in this file. Bring it up to date on every run, so a card that shows the
  # hint is healed by its next install; a missing file is not made.
  [ ! -e "$R/var/lib/systemd/timesync/clock" ] || touch "$R/var/lib/systemd/timesync/clock" || true

  # Swap. rpi-swap (where the system has it: /etc/rpi/swap.conf) backs its
  # compressed swap in memory with a file on the card, /var/swap, and writes
  # to it: Mechanism=zram keeps it in memory only. The file is in use until
  # the next boot; removing it now frees the space then.
  if [ -e "$swap_conf" ]; then
    dir "$(dirname "$swap_dropin")" 755
    printf '%s\n' '[Main]' 'Mechanism=zram' > "$tmpd/swap.conf"
    if [ -f "$swap_dropin" ] && cmp -s "$tmpd/swap.conf" "$swap_dropin" && [ "$(mode_of "$swap_dropin")" = 644 ]; then
      echo "kept $swap_dropin: swap in memory only"
    else
      put "$tmpd/swap.conf" "$swap_dropin" 644
      echo "wrote $swap_dropin: swap in memory only from the next boot"
    fi
    if [ -e "$swap_file" ]; then
      rm -f "$swap_file" || die "could not remove the swap file $swap_file"
      echo "removed the swap file $swap_file (its space is free after the next boot)"
    fi
  fi

  # cloud-init. Raspberry Pi Imager uses it for the first boot; afterwards it
  # has nothing to do, and on a read-only card it fails at every boot, unable
  # to write its state. Its own switch is an empty file.
  if [ -d "$cloud_dir" ]; then
    if [ -e "$cloud_off" ]; then
      echo "kept $cloud_off: cloud-init stays off"
    else
      : > "$cloud_off"
      chmod 644 "$cloud_off"
      echo "made $cloud_off: cloud-init is off from the next boot"
    fi
  fi

  # What the first boot left on the SD card under the in-memory mounts:
  # cloud-init's logs (cloud-init.log holds the network set in Imager, with
  # its password), the journal, NetworkManager's state. Once per run, on the
  # running card only, with the card open (under-clean). On a first install
  # over a writable card the cloud-init logs go at once, and the other two
  # are left (in use) until the next install or reset finds them under the
  # mounts. Not with --no-live (the image build's chroot, where nothing can
  # be mounted; the image's first boot removes the logs itself) nor with
  # --files-only. Never fatal: a failure is said loudly.
  if [ "$parts" = all ]; then
    if ! "$lib/under-clean" </dev/null; then
      {
        echo
        echo "!!! install-card: under-clean failed: the first boot's logs (they may hold the Wi-Fi password set in"
        echo "!!! Imager) or NetworkManager's state may still be on the SD card. Run the installer again, or a factory reset."
        echo
      } >&2
    fi
  fi
}

# unit_exists <unit>: 0 if systemd knows the unit's file.
unit_exists() { [ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]; }

system_part() {
  echo "== system"
  local p u missing='' login_user="${SUDO_USER:-pi}"

  # The sudo rule first, and live only once visudo has passed it. A refused
  # one is removed; a rule checked by an earlier run stays as it was.
  if ! visudo -cf "$sudo_pending" >/dev/null; then
    rm -f "$sudo_pending"
    die "visudo refused the new sudo rule; it has been removed and was never in force"
  fi
  mv -f "$sudo_pending" "$sudo_rule"
  echo "checked the sudo rule with visudo; in force as $sudo_rule"

  local packages="$PACKAGES"
  [ "$SOUND_SERVER_NEEDED" = no ] || packages="$packages $SOUND_PACKAGES"
  for p in $packages; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || missing="$missing $p"
  done
  if [ -n "$missing" ]; then
    apt-get update
    # shellcheck disable=SC2086
    # A conffile question (chrony.conf is ours before chrony is installed)
    # would stop an unattended install: the file as it is on the card stays.
    DEBIAN_FRONTEND=noninteractive UCF_FORCE_CONFFOLD=1 apt-get install -y \
      -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold $missing
  else
    echo "packages: all installed"
  fi

  if ! id link705 >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin link705
    echo "created system user link705"
  fi
  usermod -aG dialout,audio link705
  if [ "$login_user" != root ] && id "$login_user" >/dev/null 2>&1; then
    usermod -aG dialout,audio "$login_user"
  fi

  # The qFT8 bridge runs as its own user. qFT8 unpacks itself into that user's
  # home and keeps its password there. A sound server, were one needed, would
  # run as that user with nobody logged in, hence a linger; none is, so the
  # linger is switched off. Where no services run, the linger file is
  # changed directly.
  if ! id qft8 >/dev/null 2>&1; then
    useradd --system --home-dir /var/lib/qft8 --create-home --shell /usr/sbin/nologin qft8
    echo "created system user qft8"
  fi
  usermod -aG dialout,audio qft8
  if [ "$SOUND_SERVER_NEEDED" = no ]; then
    loginctl disable-linger qft8 2>/dev/null || rm -f "$R/var/lib/systemd/linger/qft8"
    # shellcheck disable=SC2086
    if systemctl --global mask $SOUND_UNITS; then
      echo "PipeWire and WirePlumber masked for every user: no sound server starts on this card"
    else
      echo "install-card: could not mask PipeWire and WirePlumber for every user; a user's own sound server may still start" >&2
    fi
  else
    loginctl enable-linger qft8 2>/dev/null || { install -d -m 755 "$R/var/lib/systemd/linger" && touch "$R/var/lib/systemd/linger/qft8"; }
  fi

  # The web pages' user: no login, no home, and no group that reaches the
  # serial ports, the sound card or sudo. Root only through the sudo rule.
  if ! id link705web >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin link705web
    echo "created system user link705web"
  fi
  usermod -G '' link705web

  for p in "$src"/bin/*; do chown root:root "$R/usr/local/bin/$(basename "$p")"; done
  chown -R root:root "$lib" "$share" "$R/opt/link705" "$R/var/lib/link705"
  chown root:root "$R/usr/local/sbin/remount" "$sudo_rule" "$tmpfiles"
  for u in $UNITS; do chown root:root "$R/etc/systemd/system/$u.service"; done
  for u in $PATH_UNITS; do chown root:root "$R/etc/systemd/system/$u.path"; done
  chown root:root "$udev_rule" "$gps_udev_rule" "$gpsd_udev_override"
  chown root:root "$R/etc/link705" "$settings" "$tci_env" "$varanny_env" "$hamlib_env"
  chmod 644 "$tci_env" "$varanny_env" "$hamlib_env"
  [ -L "$sound_saved" ] || [ ! -f "$sound_saved" ] || chown root:root "$sound_saved"
  chmod 644 "$settings"
  chown root:link705 "$config"
  chmod 640 "$config"

  # The card will be read-only: compile the web program now.
  python3 -m compileall -q "$web" "$lib/tci"

  # Debian's gpsd units would start gpsd by themselves and hand it every USB
  # serial port: masked, and stopped now (apt starts gpsd.socket at its first
  # install, which would hold port 2947 and /run/gpsd.sock until a reboot). The card's own link705-gpsd.service runs it, and only
  # while the GPS switch is on.
  # shellcheck disable=SC2086
  systemctl mask --now $GPS_MASKED || echo "install-card: could not mask $GPS_MASKED; Debian's gpsd may start and open ports the card does not know" >&2

  for u in $ENABLED_UNITS; do systemctl enable "$u.service"; done
  # An earlier install enabled the qFT8 download at every boot; it no longer
  # runs by itself. Nothing to do on a card where it is not enabled.
  if ! systemctl disable link705-qft8-fetch.service; then
    echo "could not disable link705-qft8-fetch.service; it may still download qFT8 at boot" >&2
  fi

  # Periodic jobs that would write to a read-only card.
  while IFS= read -r u || [ -n "$u" ]; do
    u=${u#"${u%%[![:space:]]*}"}; u=${u%"${u##*[![:space:]]}"}
    case "$u" in ''|'#'*) continue ;; esac
    if unit_exists "$u"; then
      systemctl disable "$u"
      echo "switched off $u"
    else
      echo "no $u on this card: skipped"
    fi
  done < "$share/readonly-units.conf"

  # A swap file on the card would be written all the time.
  if unit_exists dphys-swapfile.service; then
    systemctl disable dphys-swapfile.service
    echo "switched off the swap file (dphys-swapfile)"
  fi
}

# level_step: the transmit audio level and the receive (capture) level, set
# and stored so that the sound card comes up with them after a reboot. The
# bridge also sets both at every start, with the same commands. Only on a
# card whose settings name the sound card (a radio the card looks after); a
# fresh card names none, and its levels are left as they are.
level_step() {
  local card control level capture capture_level
  get() { sed -n "s/^$1=//p" "$settings" | tail -n 1; }
  card=$(get QFT8_SOUND_CARD); control=$(get QFT8_LEVEL_CONTROL); level=$(get QFT8_SPEAKER_LEVEL)
  capture=$(get QFT8_CAPTURE_CONTROL); capture_level=$(get QFT8_CAPTURE_LEVEL)
  if [ -z "$card" ]; then
    echo "no sound card is named in $settings: sound levels left as they are"
  elif [ -z "$control" ] || [ -z "$level" ]; then
    echo "QFT8_LEVEL_CONTROL or QFT8_SPEAKER_LEVEL is empty in $settings: transmit and receive levels left as they are"
  elif ! amixer -c "$card" sget "$control" >/dev/null 2>&1; then
    echo "sound card $card not attached: transmit and receive levels not set now; the bridge sets them when it starts"
  elif ! amixer -c "$card" -q sset "$control" "$level"; then
    echo "install-card: could not set the $control level on $card" >&2
  else
    echo "sound card $card: $control set to $level"
    if [ -z "$capture" ] || [ -z "$capture_level" ]; then
      echo "QFT8_CAPTURE_CONTROL or QFT8_CAPTURE_LEVEL is missing or empty in $settings: receive level left as it is"
    elif amixer -c "$card" -q sset "$capture" capture "$capture_level"; then
      echo "sound card $card: $capture capture set to $capture_level"
    else
      echo "install-card: could not set the $capture capture level on $card" >&2
    fi
    if alsactl store "$card"; then
      echo "sound card $card: levels stored"
    else
      echo "install-card: could not store the levels on $card" >&2
    fi
  fi
}

# end_sound_servers: the PipeWire and WirePlumber processes running now, of
# every user, ended by name (see SOUND_SERVER_NEEDED). pkill exits 1 when
# none was running. Never fatal: a failure is said and the install goes on.
end_sound_servers() {
  local p r d uid name
  # Each user manager that runs (one per /run/user/<uid>, its user@<uid>
  # service active) stops them itself.
  for d in "$R/run/user"/*; do
    [ -d "$d" ] || continue
    uid=${d##*/}
    case "$uid" in ''|*[!0-9]*) continue ;; esac
    systemctl is-active --quiet "user@$uid.service" || continue
    name=$(id -nu "$uid" 2>/dev/null) || { echo "install-card: no user has the number $uid; its sound server was not stopped" >&2; continue; }
    # shellcheck disable=SC2086
    if systemctl --user -M "$name@" stop $SOUND_USER_UNITS; then
      echo "stopped PipeWire and WirePlumber in the user manager of $name"
    else
      echo "install-card: could not stop PipeWire and WirePlumber in the user manager of $name; they are ended by name below" >&2
    fi
  done
  for p in $SOUND_PROGRAMS; do
    r=0; pkill -x "$p" || r=$?
    case "$r" in
      0) echo "ended the running $p (PipeWire is masked for every user)" ;;
      1) ;;
      *) echo "install-card: pkill -x $p failed (exit $r): a running $p may go on until the next boot" >&2 ;;
    esac
  done
}

# live_step <command...>: run one step of the live part; a failure is said on
# its own line and remembered, and the next step runs all the same.
live_step() {
  "$@" || { echo "install-card: failed: $*" >&2; live_failed=yes; }
}

# keep_wifi_client: without /etc/link705/wifi-mode a card is an Access Point
# from its next boot (net-choose). A card that has no such file and is on a
# saved Wi-Fi network at this moment (one brought up to date from a version
# without the Wi-Fi page's switch, or a stock card set up over its Wi-Fi) is a
# Wi-Fi Client in fact: the switch is set to say so (wifi mode client), and
# the card stays on its network. A card that has the file keeps it. A card on
# its own network, on a wired one only, or on none stays an Access Point, and
# so does a card made from the image (no live part runs there). Never fatal:
# a failure is said, and the card is then an Access Point from its next boot.
keep_wifi_client() {
  local mode_file="$R/etc/link705/wifi-mode" list line
  if [ -e "$mode_file" ] || [ -L "$mode_file" ]; then return 0; fi
  list=$(nmcli -t -f DEVICE,STATE,CON-UUID device 2>/dev/null) || return 0
  while IFS= read -r line; do
    case "$line" in
      "wlan0:"*":$AP_UUID") return 0 ;;
      wlan0:connected:?*|wlan0:connected\ \(*\):?*)
        if LINK705_ROOT="$R" LINK705_LIB="$lib" LINK705_RUN="$run" bash "$lib/wifi" mode client </dev/null; then
          echo "the card is on a saved Wi-Fi network: the Wi-Fi page's switch was set to Wi-Fi Client, so it stays on that network"
        else
          echo "install-card: the card is on a saved Wi-Fi network, but the Wi-Fi page's switch could not be set to Wi-Fi Client: from its next boot the card is an Access Point (its own network) until the switch is moved" >&2
        fi
        return 0 ;;
    esac
  done <<< "$list"
  return 0
}

live_part() {
  echo "== live"
  live_step systemctl daemon-reload
  # udev reads the rule for the card's default sound levels; the events of
  # the devices plugged in now are not replayed (that would run ALSA's
  # restore again): the unit is started below instead.
  live_step udevadm control --reload
  live_step systemd-tmpfiles --create "$tmpfiles"
  live_step nmcli connection reload
  keep_wifi_client
  [ "$SOUND_SERVER_NEEDED" = yes ] || end_sound_servers
  level_step
  # The card's default levels on every USB sound device not saved by the
  # owner, now rather than at the next boot or plug.
  live_step systemctl start link705-sound-defaults.service
  live_step systemctl restart link705-web
  # A restart succeeds as soon as the program has started, even one that
  # dies at once: look again a little later.
  sleep 3
  if ! systemctl is-active --quiet link705-web; then
    web_down=yes
    {
      echo
      echo "!!! The web pages (link705-web) are NOT running. To see why:"
      echo "!!!   journalctl -u link705-web -n 30"
      echo
    } >&2
  fi
  # A running bridge or emulator takes up its changed unit, settings or
  # program; a stopped one stays stopped.
  live_step systemctl try-restart qft8-bridge
  live_step systemctl try-restart link705d
  live_step systemctl try-restart link705-tci
  # Only now: a program running from the old folder would hold its files, and
  # the card could not be made read-only again.
  remove_old_tcibridge
  live_step systemctl try-restart link705-varanny
  live_step systemctl try-restart link705-hamlib
  # The card answers at <bridge name>.local now, without a reboot: the unit
  # runs mdns-name, which tells avahi the name. Never fatal.
  systemctl restart link705-mdns-name.service ||
    echo "install-card: could not tell avahi the bridge's name, so the card's address was not set; sudo systemctl restart link705-mdns-name tries again" >&2
}

# say_address: the address avahi answers to, as the card's pages show it.
say_address() {
  local out
  if out=$(timeout 10 busctl --system call org.freedesktop.Avahi / org.freedesktop.Avahi.Server GetHostNameFqdn 2>/dev/null) &&
     [[ "$out" =~ ^s\ \"([A-Za-z0-9.-]+)\"$ ]]; then
    echo "The card answers at http://$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]') (the bridge's name with .local)."
  else
    echo "The card's address could not be asked of avahi; open the pages at the card's IP address."
  fi
}

web_down=no; live_failed=no
files_part
[ "$parts" = files-only ] || system_part
# In an image being built (--no-live) or a directory (--root) nothing runs from
# the old folder. On the running card with --files-only the TCI server may: the
# folder stays until a run with the live part.
if [ "$parts" = all ]; then
  live_part
elif [ "$parts" = no-live ] || [ "$root_given" = yes ]; then
  remove_old_tcibridge
fi

echo
echo "== done"
echo "Installed the programs, the helpers, the web pages, the units and the sudo rule."
echo "Settings, saved networks and the card's own network as saved on it were kept."
case "$parts" in
  files-only) echo "Files only: no packages, users or services were touched." ;;
  no-live) echo "Packages, users and units set up; the running system was not told (no live part)." ;;
  all) echo "The web pages were restarted, and a running bridge with it."
       echo "Users: link705, qft8 and link705web. ${SUDO_USER:-pi} may need to log in again to pick up its groups."
       say_address ;;
esac
case "$fstab_result" in
  refused) echo "The card stays WRITABLE: $fstab was not changed (see the warning above)." ;;
  *) echo "A reboot makes the card read-only (sudo remount makes it writable until the next one)." ;;
esac
if [ "$web_down" = yes ]; then
  echo "install-card: everything is installed, but the web pages are not running (see above)" >&2
  exit 1
fi
if [ "$live_failed" = yes ]; then
  echo "install-card: everything is installed, but a step of the live part failed (see above)" >&2
  exit 1
fi
# The card's version (the repository's VERSION), shown at the bottom of the
# pages: written last, only once every part that ran has succeeded. A run that
# fails leaves the earlier version, so that the card does not claim to be up
# to date and an update can be tried again. The image build (--no-live) gets
# it here too.
put "$src/VERSION" "$share/version" 644
