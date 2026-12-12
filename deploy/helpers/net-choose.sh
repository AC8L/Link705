#!/usr/bin/env bash
# net-choose: run once at boot by link705-net.service. The Wi-Fi page's
# switch (/etc/link705/wifi-mode, written by wifi mode) decides:
#   Access Point (the file missing, or anything but "client"): the card is its
#     own network, Link-705, at once, whatever networks are saved.
#   Wi-Fi Client ("client"): the card joins one of its saved Wi-Fi networks,
#     or, if it has none or is on none of them after LINK705_NET_WAIT seconds,
#     becomes its own network, Link-705, until the next boot (the switch stays
#     on Wi-Fi Client, so the page can still be reached to change it).
# Writes "client" or "ap" to $LINK705_RUN/net for the pages.
#
# A file named link705-reset on the boot partition skips the saved networks:
# the card's own network goes back to Link-705 and abcdefgh, the switch to
# Access Point, Link-705 comes up at once, and the file is removed. The saved
# networks are kept.
#
# The worst outcome is a card nobody can reach, so every fault on the way
# (the reset file cannot be removed, the shipped file cannot be written) is
# reported and Link-705 is brought up all the same.
# Nothing is done before NetworkManager says it is running: a file it merely
# could not load yet must not be replaced.
# Exit 0 done, 1 Link-705 did not come up, or NetworkManager did not answer
# (the unit tries again).
set -u
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
: "${LINK705_BOOT:=/boot/firmware}"
: "${LINK705_NET_WAIT:=60}"
# The helpers it starts use the same root, helpers and run directory.
export LINK705_ROOT LINK705_LIB LINK705_RUN
ap_file="$LINK705_ROOT/etc/NetworkManager/system-connections/link705-ap.nmconnection"
reset_file="$LINK705_BOOT/link705-reset"
mode_file="$LINK705_ROOT/etc/link705/wifi-mode"
# The card's own network is always addressed by its fixed UUID (wifi.sh writes
# it): a saved network could have the same name.
ap_uuid=1f70507a-0705-4a05-8705-a00000000705

. "$LINK705_LIB/card-lib.sh"

case "$LINK705_NET_WAIT" in
  ''|*[!0-9]*)
    echo "net-choose: LINK705_NET_WAIT is not a number of seconds: $LINK705_NET_WAIT; waiting 60" >&2
    LINK705_NET_WAIT=60 ;;
esac

# say <ap|client>: tell the pages which network the card is on. $LINK705_RUN
# is in memory, so the card need not be opened.
say() {
  mkdir -p "$LINK705_RUN" && printf '%s\n' "$1" | write_atomic "$LINK705_RUN/net" 0644 ||
    echo "net-choose: could not write $LINK705_RUN/net" >&2
}

# has_saved_network: 0 if NetworkManager lists a Wi-Fi connection other than
# the card's own (by UUID, whatever its name), or cannot be asked (then the
# wait decides); 1 if it has none.
has_saved_network() {
  local list line
  list=$(nmcli -t -f TYPE,UUID connection show) || return 0
  while IFS= read -r line; do
    case "$line" in
      "802-11-wireless:$ap_uuid") ;;
      802-11-wireless:?*) return 0 ;;
    esac
  done <<< "$list"
  return 1
}

# joined: 0 if wlan0 is connected to a network other than the card's own (by
# its active connection's UUID). A network without the internet ("connected
# (site only)") counts: the phone can still reach the card.
joined() {
  local list line
  list=$(nmcli -t -f DEVICE,STATE,CON-UUID device) || return 1
  while IFS= read -r line; do
    case "$line" in
      "wlan0:"*":$ap_uuid") ;;
      wlan0:connected:?*|wlan0:connected\ \(*\):?*) return 0 ;;
    esac
  done <<< "$list"
  return 1
}

# keep_refused: keep the access point's file that NetworkManager refused beside
# it, under the same name with ~ added (NetworkManager ignores such names), so
# a changed name and password are not lost without trace.
keep_refused() {
  trap card_close EXIT
  trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
  if card_open; then
    write_atomic "$ap_file~" 0600 < "$ap_file" ||
      echo "net-choose: could not keep the refused file as $ap_file~" >&2
    card_close || echo "net-choose: the card could not be made read-only again" >&2
  else
    echo "net-choose: could not open the card to keep the refused file" >&2
  fi
}

# save_scan: the networks nearby, for the pages: once the card is its own
# network it may not be able to scan. wifi scan takes at most 20 seconds and
# keeps the earlier list when it fails; a failure is ignored here.
save_scan() {
  "$LINK705_LIB/wifi" scan </dev/null >/dev/null 2>&1 || true
}

# write_shipped <why>: replace the access point's file with the shipped one
# (Link-705, abcdefgh), saying why.
write_shipped() {
  echo "net-choose: $1; writing the shipped Link-705 network" >&2
  "$LINK705_LIB/wifi" ap-default </dev/null ||
    echo "net-choose: the shipped Link-705 network could not be written" >&2
}

# bring_up_ap: Link-705, from the access point's file as it is now. A file
# that cannot be used (missing, without the fixed UUID, or refused by
# NetworkManager, as nm_load tells it) is replaced by the shipped one. A failed "up" is not: that
# may be a passing fault, the unit tries again, and a changed password must
# not silently go back to the public one.
bring_up_ap() {
  save_scan
  if [ ! -f "$ap_file" ]; then
    write_shipped "the card's own network has no file"
  elif ! grep -q -x "uuid=$ap_uuid" "$ap_file"; then
    write_shipped "$ap_file does not have the fixed uuid"
  fi
  # nm_load (card-lib.sh): 0 accepted, 1 refused, 2 cannot tell. Only a
  # refused file is replaced: a listing NetworkManager could not give (busy at
  # boot) says nothing about the file, and the owner's name and password must
  # not go back to the public ones for it.
  nm_load "$ap_file" "$ap_uuid"
  case $? in
    0) ;;
    1)
      keep_refused
      write_shipped "NetworkManager did not accept $ap_file"
      nm_load "$ap_file" "$ap_uuid"
      case $? in
        0) ;;
        1) echo "net-choose: NetworkManager did not accept the shipped file either; trying to bring the network up all the same" >&2 ;;
        *) echo "net-choose: cannot tell whether NetworkManager accepted the shipped file (its list of connections could not be read); trying to bring the network up all the same" >&2 ;;
      esac ;;
    *)
      echo "net-choose: cannot tell whether NetworkManager accepted $ap_file (its list of connections could not be read); nothing replaced, bringing the network up" >&2 ;;
  esac
  if ! nmcli connection up uuid "$ap_uuid"; then
    echo "net-choose: the card's own network Link-705 did not come up" >&2
    exit 1
  fi
  say ap
  exit 0
}

# remove_reset: remove the reset file. The boot partition is read-only on a
# finished card, so it is made writable for this and read-only again. A
# findmnt that cannot tell counts as read-only. The removal is tried even if
# the remount fails (the partition may be writable after all); only a file
# still there afterwards is a failure. No signal cuts this short.
remove_reset() {
  local opts remounted=no mount_err=''
  trap '' INT TERM HUP
  opts=$(findmnt -no OPTIONS "$LINK705_BOOT") || opts=ro
  case ",$opts," in
    *,rw,*) ;;
    *)
      # mount's own message is shown only if the file then stays.
      if mount_err=$(mount -o remount,rw "$LINK705_BOOT" 2>&1); then remounted=yes; fi ;;
  esac
  rm -f "$reset_file" 2>/dev/null
  [ ! -e "$reset_file" ] || [ -z "$mount_err" ] || printf '%s\n' "$mount_err" >&2
  if [ "$remounted" = yes ]; then
    sync
    mount -o remount,ro "$LINK705_BOOT" ||
      echo "net-choose: could not make $LINK705_BOOT read-only again" >&2
  fi
  trap - INT TERM HUP
  [ ! -e "$reset_file" ]
}

# NetworkManager first: until it runs, nothing it says about a file means
# anything. Asked once a second for up to 30 seconds.
waited=0
until [ "$(nmcli -t -f RUNNING general 2>/dev/null)" = running ]; do
  if [ "$waited" -ge 30 ]; then
    echo "net-choose: NetworkManager is not running after 30 seconds; nothing was changed" >&2
    exit 1
  fi
  sleep 1
  waited=$((waited + 1))
done

if [ -e "$reset_file" ]; then
  echo "net-choose: $reset_file found: the card's own network goes back to Link-705 as shipped" >&2
  # The file is kept until the shipped network is written, so a failed reset
  # is tried again at the next boot.
  if "$LINK705_LIB/wifi" ap-default </dev/null; then
    "$LINK705_LIB/wifi" mode ap </dev/null ||
      echo "net-choose: could not set the card to Access Point; it stays on what the Wi-Fi page chose" >&2
    remove_reset || echo "net-choose: could not remove $reset_file; the next boot resets again" >&2
  else
    echo "net-choose: could not write the shipped network; $reset_file is kept" >&2
  fi
  bring_up_ap
fi

# The switch on the Wi-Fi page: only "client" joins a saved network.
mode=''
IFS= read -r mode 2>/dev/null < "$mode_file" || true
if [ "$mode" != client ]; then
  bring_up_ap
fi

if has_saved_network; then
  # Polls at 0, 2, 4 ... seconds, the last at LINK705_NET_WAIT or just after.
  waited=0
  while :; do
    if joined; then say client; exit 0; fi
    [ "$waited" -lt "$LINK705_NET_WAIT" ] || break
    sleep 2
    waited=$((waited + 2))
  done
fi
bring_up_ap
