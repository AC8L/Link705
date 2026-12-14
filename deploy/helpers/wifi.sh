#!/usr/bin/env bash
# wifi save <name> | forget <uuid> | ap-save <name> | ap-default | scan |
# mode <ap|client>:
# the Wi-Fi networks the card knows. Run through sudo by the web page. "save"
# and "ap-save" read the password from standard input.
#
#   save        store a network to join (NetworkManager loads it at once),
#               and set the card to Wi-Fi Client (as "mode client" does)
#   forget      remove a saved Wi-Fi network, given its UUID (never the
#               card's own): its files are removed here and NetworkManager
#               reloads (on the read-only card NetworkManager cannot remove
#               a file itself). For the network the card is on now, there is
#               no reload: the card stays on it, and "reboot" is printed on
#               standard output, so that the page's answer still reaches the
#               phone before the card reboots
#   ap-save     the card's own network, Link-705 as shipped: its name and
#               password, in force from the next boot, and the card set to
#               Access Point (as "mode ap" does): the page saves it from that
#               side of its switch
#   ap-default  the card's own network back to Link-705 and abcdefgh
#   scan        look for networks now and save their names, strongest first,
#               one per line, in $LINK705_RUN/nearby (in memory: the card is
#               not opened)
#   mode        what the card is from the next boot: "ap", its own network
#               (Access Point), or "client", one of its saved networks (Wi-Fi
#               Client), in /etc/link705/wifi-mode. net-choose reads it at
#               boot; without the file the card is an Access Point. "client"
#               is refused while no network is saved
#
# A saved network's file, id and UUID come from the SHA-256 of its name, so
# saving the same name again replaces it, and no name can clash with another
# connection's id (the name is only in ssid=). The card's own network has a
# fixed UUID and is always addressed by it.
#
# The card keeps up to 15 saved networks (the one set in Raspberry Pi Imager
# counts). A sixteenth is refused: one is forgotten first. Saving a network
# that is saved already is always possible.
#
# A name is 1 to 32 bytes, with no control characters. A password is 8 to 63
# characters, each a printable ASCII character (space included). The password
# is never put on a command line, in a message or in a program's environment.
# Exit 0 done, 1 failed, 2 refused input (nothing opened or written).
set -u
# Bytes, not letters of some locale, so the rules below mean what they say.
export LC_ALL=C
: "${LINK705_ROOT:=}"
: "${LINK705_LIB:=/usr/local/lib/link705}"
: "${LINK705_RUN:=/run/link705}"
conns="$LINK705_ROOT/etc/NetworkManager/system-connections"
ap_file="$conns/link705-ap.nmconnection"
ap_uuid=1f70507a-0705-4a05-8705-a00000000705
mode_file="$LINK705_ROOT/etc/link705/wifi-mode"

refuse() { echo "wifi: $1" >&2; exit 2; }
usage() { refuse "usage: wifi save <name> | forget <uuid> | ap-save <name> | ap-default | scan | mode <ap|client> (passwords on standard input)"; }

# check_name <name>: 1 to 32 bytes, no byte below 0x20 and no 0x7f.
check_name() {
  [ -n "$1" ] || refuse "the network name is empty"
  [ "${#1}" -le 32 ] || refuse "the network name is longer than 32 bytes"
  case "$1" in *[[:cntrl:]]*) refuse "the network name may not hold control characters or line breaks" ;; esac
}

# read_password: the first line of standard input into $pass: 8 to 63
# characters from 0x20 to 0x7e. The messages never repeat it.
read_password() {
  pass=''
  IFS= read -r pass || [ -n "$pass" ] || refuse "no password on standard input"
  case "$pass" in *[![:print:]]*) refuse "the password may use only printable ASCII characters" ;; esac
  if [ "${#pass}" -lt 8 ] || [ "${#pass}" -gt 63 ]; then
    refuse "the password must be 8 to 63 characters"
  fi
}

# kf_string <value>: a value as NetworkManager's keyfile reads it back: a
# backslash written \\, a leading space \s. Nothing in it is interpreted here.
kf_string() {
  local bs='\' v=$1
  v=${v//"$bs"/"$bs$bs"}
  case "$v" in ' '*) v="${bs}s${v# }" ;; esac
  printf '%s' "$v"
}

# ssid_bytes <name>: the name's bytes in decimal, each followed by ;. Fails,
# printing nothing, if od fails or gives nothing.
ssid_bytes() {
  local bytes b out=''
  bytes=$(printf '%s' "$1" | od -An -v -tu1) || return 1
  # od prints only digits and spaces, so the word split is safe.
  for b in $bytes; do
    case "$b" in *[!0-9]*) return 1 ;; esac
    out="$out$b;"
  done
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

# client_file <hash> <ssid-bytes> <password>: a saved network's keyfile. The
# id and UUID come from the name's SHA-256 (64 hex digits).
client_file() {
  local h=$1
  printf '%s\n' '[connection]' "id=link705-wifi-${h:0:12}" \
    "uuid=${h:0:8}-${h:8:4}-${h:12:4}-${h:16:4}-${h:20:12}" \
    'type=wifi' 'autoconnect=true' '' '[wifi]' 'mode=infrastructure'
  printf 'ssid=%s\n' "$2"
  printf '%s\n' '' '[wifi-security]' 'key-mgmt=wpa-psk'
  printf 'psk=%s\n' "$(kf_string "$3")"
  printf '%s\n' '' '[ipv4]' 'method=auto' '' '[ipv6]' 'method=auto'
}

# ap_file_content <ssid-bytes> <password>: the card's own network's keyfile.
ap_file_content() {
  printf '%s\n' '[connection]' 'id=link705-ap' "uuid=$ap_uuid" 'type=wifi' 'interface-name=wlan0' 'autoconnect=false' '' '[wifi]' 'mode=ap'
  printf 'ssid=%s\n' "$1"
  # WPA2 only (rsn, with ccmp), not WPA and WPA2 mixed. pmf=1 switches
  # protected management frames off: with NetworkManager's default the network
  # also offers SAE and WPA-PSK-SHA256, and an iPhone could not join it.
  printf '%s\n' 'band=bg' 'channel=6' '' '[wifi-security]' 'key-mgmt=wpa-psk' 'pmf=1' 'proto=rsn' 'pairwise=ccmp' 'group=ccmp'
  printf 'psk=%s\n' "$(kf_string "$2")"
  printf '%s\n' '' '[ipv4]' 'method=shared' 'address1=10.42.0.1/24' '' '[ipv6]' 'method=ignore'
}

# nm_unescape <text>: the text with nmcli's terse escapes undone (\x is x).
nm_unescape() {
  local s=$1 out='' c
  while [ -n "$s" ]; do
    c=${s:0:1}; s=${s:1}
    if [ "$c" = '\' ] && [ -n "$s" ]; then c=${s:0:1}; s=${s:1}; fi
    out="$out$c"
  done
  printf '%s' "$out"
}

# is_saved_wifi <uuid>: 0 if NetworkManager has a Wi-Fi connection with that
# UUID, 1 if not, 2 if nmcli could not tell. On 0, $nm_file is the file
# NetworkManager read it from (its FILENAME; may be empty). The type and a
# UUID hold no : or \, so only the FILENAME needs unescaping.
is_saved_wifi() {
  local list line
  nm_file=''
  list=$(nmcli -t -f TYPE,UUID,FILENAME connection show) || return 2
  while IFS= read -r line; do
    case "$line" in
      "802-11-wireless:$1") return 0 ;;
      "802-11-wireless:$1:"*) nm_file=$(nm_unescape "${line#"802-11-wireless:$1:"}"); return 0 ;;
    esac
  done <<< "$list"
  return 1
}

# has_saved_wifi: 0 if NetworkManager has a Wi-Fi connection other than the
# card's own (by UUID), 1 if not, 2 if nmcli could not tell.
has_saved_wifi() {
  local list line
  list=$(nmcli -t -f TYPE,UUID connection show) || return 2
  while IFS= read -r line; do
    case "$line" in
      "802-11-wireless:$ap_uuid") ;;
      802-11-wireless:?*) return 0 ;;
    esac
  done <<< "$list"
  return 1
}

# room_for <uuid>: 0 if a network with that UUID may be saved: it is saved
# already, or fewer than MAX_SAVED Wi-Fi networks other than the card's own
# are. 1 if the card is full, 2 if nmcli could not tell.
MAX_SAVED=15
room_for() {
  local list line n=0
  list=$(nmcli -t -f TYPE,UUID connection show) || return 2
  while IFS= read -r line; do
    case "$line" in
      "802-11-wireless:$ap_uuid") ;;
      "802-11-wireless:$1") return 0 ;;
      802-11-wireless:?*) n=$((n + 1)) ;;
    esac
  done <<< "$list"
  [ "$n" -lt "$MAX_SAVED" ]
}

# on_wlan0 <uuid>: 0 if wlan0 is on that connection now, 1 if not, 2 if nmcli
# could not tell. A device name and a UUID hold no : or \.
on_wlan0() {
  local list line
  list=$(nmcli -t -f DEVICE,CON-UUID device) || return 2
  while IFS= read -r line; do
    [ "$line" = "wlan0:$1" ] && return 0
  done <<< "$list"
  return 1
}

# scan_nearby: the networks nearby, from one scan of at most 20 seconds, into
# $LINK705_RUN/nearby: each name once, at its strongest signal, strongest
# first, at most 40. A name is only data: never run, expanded or used as a
# path. A blank name, or one with a control byte, is dropped. Returns 1 (and
# says so) if the scan failed or found no name while the earlier list has
# some; the earlier list is then left as it was (a card that is its own
# network may scan nothing, and must not lose the list made at boot).
scan_nearby() {
  local list line sig name tab=$'\t' rows='' t
  local looked="wifi: could not look for networks now; the list is from the last time the card looked"
  if ! list=$(timeout 20 nmcli -t -f SIGNAL,SSID device wifi list --rescan yes 2>/dev/null); then
    echo "$looked" >&2
    return 1
  fi
  while IFS= read -r line; do
    case "$line" in *:*) ;; *) continue ;; esac
    sig=${line%%:*}
    case "$sig" in ''|*[!0-9]*) sig=0 ;; esac
    name=$(nm_unescape "${line#*:}")
    case "$name" in *[![:space:]]*) ;; *) continue ;; esac
    case "$name" in *[[:cntrl:]]*) continue ;; esac
    rows="$rows$sig$tab$name"$'\n'
  done <<< "$list"
  mkdir -p "$LINK705_RUN" && t=$(mktemp "$LINK705_RUN/nearby.XXXXXX") || {
    echo "wifi: could not save the list of networks" >&2; return 1; }
  # Strongest first (a stable sort keeps nmcli's order among equals), then
  # each name the first time it comes: at its strongest. No name holds a tab.
  # awk keeps the first 40 itself and reads to the end, so no stage is cut
  # short; with pipefail, any stage that fails fails the scan.
  if ! ( set -o pipefail
         printf '%s' "$rows" | sort -s -t "$tab" -k1,1nr |
           awk '{ n = substr($0, index($0, "\t") + 1) } k < 40 && !seen[n]++ { print n; k++ }' > "$t" ); then
    rm -f "$t"
    echo "$looked" >&2
    return 1
  fi
  if [ ! -s "$t" ] && grep -q '[^[:space:]]' "$LINK705_RUN/nearby" 2>/dev/null; then
    rm -f "$t"
    echo "$looked" >&2
    return 1
  fi
  if chmod 0644 "$t" && mv -f "$t" "$LINK705_RUN/nearby"; then
    return 0
  fi
  rm -f "$t"
  echo "wifi: could not save the list of networks" >&2
  return 1
}

# Everything is checked before anything is opened or written.
[ $# -ge 1 ] || usage
cmd=$1; shift
case "$cmd" in
  save|ap-save)
    [ $# -eq 1 ] || usage
    name=$1
    check_name "$name"
    read_password ;;
  ap-default)
    [ $# -eq 0 ] || usage ;;
  scan)
    [ $# -eq 0 ] || usage
    scan_nearby || exit 1
    exit 0 ;;
  mode)
    [ $# -eq 1 ] || usage
    want=$1
    case "$want" in
      ap) ;;
      client)
        has_saved_wifi; case $? in
          0) ;;
          1) refuse "no network is saved to join: save one first" ;;
          *) echo "wifi: cannot list the saved networks (nmcli failed)" >&2; exit 1 ;;
        esac ;;
      *) refuse "the mode is ap or client, not: $want" ;;
    esac ;;
  forget)
    [ $# -eq 1 ] || usage
    uuid=$1
    h='[0-9a-f]'; h4="$h$h$h$h"
    # shellcheck disable=SC2254
    case "$uuid" in
      $h4$h4-$h4-$h4-$h4-$h4$h4$h4) ;;
      *) refuse "not a connection UUID (8-4-4-4-12 lower-case hex digits): $uuid" ;;
    esac
    [ "$uuid" != "$ap_uuid" ] || refuse "the card's own network cannot be forgotten"
    is_saved_wifi "$uuid"; case $? in
      0) ;;
      1) refuse "no saved Wi-Fi network has that UUID" ;;
      *) echo "wifi: cannot list the saved networks (nmcli failed)" >&2; exit 1 ;;
    esac ;;
  *) usage ;;
esac

# The file's whole content is made before the card is opened; any step that
# fails stops here, so a half-made file is never installed.
case "$cmd" in
  save)
    hash=$(printf '%s' "$name" | sha256sum) && hash=${hash:0:64}
    case "$hash" in *[!0-9a-f]*|'') hash='' ;; esac
    [ "${#hash}" -eq 64 ] || { echo "wifi: sha256sum failed" >&2; exit 1; }
    file="$conns/link705-${hash:0:12}.nmconnection"
    file_uuid="${hash:0:8}-${hash:8:4}-${hash:12:4}-${hash:16:4}-${hash:20:12}"
    room_for "$file_uuid"; case $? in
      0) ;;
      1) refuse "the card has $MAX_SAVED Wi-Fi networks saved, the most it keeps: forget one first" ;;
      *) echo "wifi: cannot list the saved networks (nmcli failed); nothing was saved" >&2; exit 1 ;;
    esac
    ssid=$(ssid_bytes "$name") || { echo "wifi: od failed" >&2; exit 1; }
    content=$(client_file "$hash" "$ssid" "$pass") || { echo "wifi: could not make the file" >&2; exit 1; } ;;
  ap-save|ap-default)
    file=$ap_file
    [ "$cmd" = ap-save ] || { name=Link-705; pass=abcdefgh; }
    ssid=$(ssid_bytes "$name") || { echo "wifi: od failed" >&2; exit 1; }
    content=$(ap_file_content "$ssid" "$pass") || { echo "wifi: could not make the file" >&2; exit 1; } ;;
  forget)
    # Which files hold the network. FILENAME comes from NetworkManager's
    # listing of files, so it is trusted only this far: a plain file directly
    # in one of NetworkManager's two directories, no /../, not the card's own
    # network. A network from netplan (the one set in Imager) lives in
    # /etc/netplan/90-NM-<uuid>.yaml; NetworkManager reads a copy of it that
    # netplan makes in /run at every boot.
    nm_etc=/etc/NetworkManager/system-connections/
    nm_run=/run/NetworkManager/system-connections/
    held_in='' rest=''
    case "$nm_file" in
      */../*) ;;
      "$nm_etc"*) held_in=etc; rest=${nm_file#"$nm_etc"} ;;
      "$nm_run"*) held_in=run; rest=${nm_file#"$nm_run"} ;;
    esac
    case "$rest" in ''|*/*|.|..) held_in='' ;; esac
    target="$LINK705_ROOT$nm_file"
    [ "$target" != "$ap_file" ] || held_in=''
    netplan="$LINK705_ROOT/etc/netplan/90-NM-$uuid.yaml"
    [ -n "$held_in" ] || { echo "wifi: cannot find the file that holds this network; it was not forgotten" >&2; exit 1; }
    # The network the card is on is not reloaded away: that would take the
    # card off it at once, before the page's answer reaches the phone, and
    # nothing would bring the card back until a reboot. Not knowing counts as
    # a failure, before anything is removed.
    on_wlan0 "$uuid"; case $? in
      0) active=yes ;;
      1) active=no ;;
      *) echo "wifi: cannot tell which network the card is on (nmcli failed); it was not forgotten" >&2; exit 1 ;;
    esac
    # For it, a netplan network without its /etc/netplan file would come back
    # at the next boot: nothing is removed.
    if [ "$active" = yes ] && [ "$held_in" = run ] && [ ! -e "$netplan" ] && [ ! -L "$netplan" ]; then
      echo "wifi: cannot find the file that brings this network back at boot; it was not forgotten" >&2
      exit 1
    fi ;;
esac

. "$LINK705_LIB/card-lib.sh"

# The traps come first: a signal during the open must still end in card_close.
# A card that cannot be put back is a failure, whatever came before.
cleanup() { trap '' INT TERM HUP; card_close || exit 1; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
card_open || exit 1

# write_mode <ap|client>: the mode in force from the next boot. Returns 1 if
# it could not be written.
write_mode() {
  mkdir -p "${mode_file%/*}" || { echo "wifi: cannot make ${mode_file%/*}" >&2; return 1; }
  printf '%s\n' "$1" | write_atomic "$mode_file" 0644
}

# write_keyfile: $content to $file, mode 0600, by write_secret: the file it
# replaces (it holds a password) is overwritten before it is removed.
# Returns 1 if it could not.
write_keyfile() {
  mkdir -p -m 0700 "$conns" || { echo "wifi: cannot make $conns" >&2; return 1; }
  printf '%s\n' "$content" | write_secret "$file" 0600
}

# drop_copy: the ~ copy of the earlier file (it holds a password) removed by
# card-lib's remove_secret (set aside, overwritten, removed; a link removed
# as a link, nothing written through it); a copy that is another name of the
# file itself is only removed.
drop_copy() {
  if [ "$file~" -ef "$file" ]; then
    rm -f -- "$file~"
  else
    remove_secret "$file~" "a network's earlier file"
  fi
}

case "$cmd" in
  save)
    # An earlier file for this network is kept beside itself with ~ added
    # (NetworkManager ignores such names), to be put back if NetworkManager
    # does not accept the new one; overwritten before it is removed.
    earlier=no
    if [ -e "$file" ]; then
      drop_copy
      cp -p -- "$file" "$file~" || {
        drop_copy
        echo "wifi: could not keep the earlier file of this network; nothing was saved" >&2
        exit 1
      }
      earlier=yes
    fi
    if ! write_keyfile; then
      [ "$earlier" = no ] || drop_copy
      exit 1
    fi
    # nm_load (card-lib.sh): 0 accepted, 1 refused, 2 cannot tell. Anything
    # but accepted puts the card back as it was, while it is still open, so a
    # file NetworkManager did not take is not tried again at every boot.
    nm_load "$file" "$file_uuid"
    if [ $? -eq 0 ]; then
      drop_copy
      # Saving a network means joining it: Wi-Fi Client from the next boot.
      write_mode client || {
        echo "wifi: the network was saved, but the card could not be set to Wi-Fi Client; it stays an Access Point" >&2
        exit 1
      }
    else
      back=no
      # The refused file holds the password just typed: it is overwritten
      # before its blocks are freed. The earlier file is put back from its ~
      # copy by write_secret (the refused file replaced is overwritten), and
      # the copy is then overwritten and removed.
      if [ "$earlier" = yes ]; then
        if write_secret "$file" 0600 < "$file~"; then
          back=yes
          drop_copy
          # Its result does not matter: this file was in force before.
          nmcli connection load "$file" >/dev/null 2>&1
        fi
      else
        remove_secret "$file" "this network's file"
        [ -e "$file" ] || [ -L "$file" ] || back=yes
      fi
      if [ "$back" = yes ]; then
        echo "wifi: NetworkManager did not accept this network; nothing was saved" >&2
      else
        echo "wifi: NetworkManager did not accept this network, and the file could not be put back: $file" >&2
      fi
      exit 1
    fi ;;
  ap-save)
    write_keyfile || exit 1
    write_mode ap || {
      echo "wifi: the card's own network was saved, but the card could not be set to Access Point; it stays a Wi-Fi Client" >&2
      exit 1
    } ;;
  ap-default)
    write_keyfile || exit 1 ;;
  mode)
    write_mode "$want" || exit 1 ;;
  forget)
    # remove_file <path>: 0 removed, 1 nothing there, 2 could not.
    # By card-lib's remove_secret: a plain file (it holds the network's
    # password) set aside, overwritten and removed; a link removed as a
    # link, nothing written through it; a directory left.
    remove_file() {
      [ -e "$1" ] || [ -L "$1" ] || return 1
      remove_secret "$1" "a saved network's file"
      if [ -e "$1" ] || [ -L "$1" ]; then return 2; fi
      return 0
    }
    removed=no netplan_gone=yes
    if [ "$held_in" = run ]; then
      remove_file "$netplan"; case $? in
        0) removed=yes ;;
        1) netplan_gone=no ;;
        *) echo "wifi: could not remove $netplan" >&2; exit 1 ;;
      esac
      remove_file "$target"; case $? in
        0) removed=yes ;;
        1) ;;
        *)
          if [ "$removed" = yes ]; then
            echo "wifi: could not remove $target; the network is gone from the next boot" >&2
          else
            echo "wifi: could not remove $target" >&2
          fi
          exit 1 ;;
      esac
    else
      remove_file "$target"; case $? in
        0) removed=yes ;;
        1) ;;
        *) echo "wifi: could not remove $target" >&2; exit 1 ;;
      esac
    fi
    [ "$removed" = yes ] || { echo "wifi: cannot find the file that holds this network; it was not forgotten" >&2; exit 1; }
    if [ "$active" = yes ]; then
      # The card stays on it until the reboot the caller now makes.
      echo reboot
      exit 0
    fi
    # NetworkManager drops a connection whose file is gone. It only reads, so
    # this works on the read-only card; the card is still open meanwhile.
    nmcli connection reload || echo "wifi: nmcli connection reload failed" >&2
    list=$(nmcli -t -f UUID connection show) && [ -n "$list" ] || {
      echo "wifi: the network's file was removed; could not confirm that NetworkManager dropped it" >&2
      exit 1
    }
    while IFS= read -r line; do
      [ "$line" != "$uuid" ] || { echo "wifi: the network's file was removed, but NetworkManager still lists it; reboot the card" >&2; exit 1; }
    done <<< "$list"
    [ "$netplan_gone" = yes ] || {
      echo "wifi: this network is gone for now, but the file that brings it back at the next boot was not found in /etc/netplan" >&2
      exit 1
    } ;;
esac
