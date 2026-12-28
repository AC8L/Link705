#!/usr/bin/env bash
# Tests for deploy/tcibridge-bin/audio.sh (TCIBridge's arecord and aplay on
# the card) and nothing.sh (its amixer and avahi-publish-service).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

mkdir -p "$tmp/bin" "$tmp/real"
cp "$repo/deploy/tcibridge-bin/audio.sh" "$tmp/bin/arecord" 2>/dev/null
cp "$repo/deploy/tcibridge-bin/audio.sh" "$tmp/bin/aplay" 2>/dev/null
[ -f "$tmp/bin/arecord" ] || fail "deploy/tcibridge-bin/audio.sh is missing"
chmod 755 "$tmp/bin/arecord" "$tmp/bin/aplay"
for n in arecord aplay; do
  cat > "$tmp/real/$n" <<F
#!/bin/sh
{ printf '$n'; for a; do printf ' [%s]' "\$a"; done; printf '\n'; echo "ALSA_CONFIG_PATH=\${ALSA_CONFIG_PATH-unset}"; } > "$tmp/call"
F
  chmod 755 "$tmp/real/$n"
done
config() { printf '{\n  "rig_model": 2060,\n  "serial_port": "%s",\n  "baud_rate": 9600\n}\n' "$1" > "$tmp/config.json"; }
run() { local n=$1; shift; rm -f "$tmp/call"
  LINK705_TCIB_CONFIG="$tmp/config.json" LINK705_TCIB_REAL_DIR="$tmp/real" LINK705_TCIB_ASOUND="$tmp/tcib.conf" \
    LINK705_SHARE="$tmp/share" "$tmp/bin/$n" "$@" || fail "$n $*: exit $?"; }
called() { sed -n 1p "$tmp/call"; }
alsa() { sed -n 's/^ALSA_CONFIG_PATH=//p' "$tmp/call"; }
both="/usr/share/alsa/alsa.conf:$tmp/share/varanny-asound.conf:$tmp/tcib.conf"

config /run/link705-tci/ports/Digirig_Zero-Radio_B
run arecord -D plughw:DigirigZero,0 -f S16_LE -r 48000 -c 2 -t raw
[ "$(called)" = "arecord [-D] [link705_tcib_rx_b] [-f] [S16_LE] [-r] [48000] [-c] [2] [-t] [raw]" ] || fail "arecord, Radio B: $(called)"
[ "$(alsa)" = "$both" ] || fail "arecord, Radio B: ALSA_CONFIG_PATH $(alsa)"
run aplay -D plughw:DigirigZero,0 -f S16_LE -r 48000 -c 2
[ "$(called)" = "aplay [-D] [link705_radio_b] [-f] [S16_LE] [-r] [48000] [-c] [2]" ] || fail "aplay, Radio B: $(called)"
[ "$(alsa)" = "$both" ] || fail "aplay, Radio B: ALSA_CONFIG_PATH $(alsa)"
ok "with Radio B chosen on his page, receive and transmit use Radio B's side of the hat only"

config /run/link705-tci/ports/Digirig_Zero-Radio_A
run arecord -D plughw:CARD=DigirigZero,DEV=0 -c 2
[ "$(called)" = "arecord [-D] [link705_tcib_rx_a] [-c] [2]" ] || fail "arecord, Radio A: $(called)"
run aplay -D plughw:DigirigZero,0
[ "$(called)" = "aplay [-D] [link705_radio_a]" ] || fail "aplay, Radio A: $(called)"
config /dev/ttySC1
run aplay -D plughw:DigirigZero,0
[ "$(called)" = "aplay [-D] [link705_radio_b]" ] || fail "aplay, /dev/ttySC1: $(called)"
config /dev/ttySC0
run arecord -D plughw:DigirigZero,0
[ "$(called)" = "arecord [-D] [link705_tcib_rx_a]" ] || fail "arecord, /dev/ttySC0: $(called)"
ok "Radio A likewise; the hat's ports by their device names count too"

config /run/link705-tci/ports/usb-QRP_Labs_QMX-if00
run arecord -D plughw:DigirigZero,0 -c 2
[ "$(called)" = "arecord [-D] [plughw:DigirigZero,0] [-c] [2]" ] || fail "arecord, a USB port: $(called)"
[ "$(alsa)" = unset ] || fail "arecord, a USB port: ALSA_CONFIG_PATH $(alsa)"
config /run/link705-tci/ports/Digirig_Zero-Radio_B
run aplay -D plughw:Transceiver,0 -c 2
[ "$(called)" = "aplay [-D] [plughw:Transceiver,0] [-c] [2]" ] || fail "aplay, another sound card: $(called)"
run arecord -l
[ "$(called)" = "arecord [-l]" ] || fail "arecord -l: $(called)"
run arecord -D "plughw:DigirigZero,0" "a b" ""
[ "$(called)" = "arecord [-D] [link705_tcib_rx_b] [a b] []" ] || fail "arguments with spaces: $(called)"
rm -f "$tmp/config.json"
run arecord -D plughw:DigirigZero,0
[ "$(called)" = "arecord [-D] [plughw:DigirigZero,0]" ] || fail "no settings: $(called)"
ok "another port, another sound card, the listing and missing settings pass unchanged; arguments keep their spaces"

out=$(bash "$repo/deploy/tcibridge-bin/nothing.sh" sset PCM 100% 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] || fail "nothing.sh: exit $rc, said: $out"
ok "nothing.sh does nothing"
echo "all tcibridge-audio tests passed"
