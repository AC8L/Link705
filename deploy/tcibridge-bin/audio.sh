#!/bin/sh
# TCIBridge's arecord and aplay on the card (one file, installed under both
# names in tcibridge-bin, which tcibridge-run puts first in TCIBridge's PATH).
#
# TCIBridge opens the whole stereo sound card it is set to. On the Digirig
# Zero hat that is both radios at once: Radio A is the left channel and Radio
# B the right. When the port chosen on TCIBridge's page is Radio A or Radio B
# and the sound card is the hat's, the radio's side only is opened instead:
# for transmit Varanny's link705_radio_a/b (varanny-asound.conf), for receive
# link705_tcib_rx_a/b (tcibridge-asound.conf), which gives the radio on both
# of the channels TCIBridge reads. Everything else, the listing (-l) too,
# goes to the real program unchanged.
#
# Environment: LINK705_TCIB_CONFIG (TCIBridge's running config.json),
# LINK705_TCIB_REAL_DIR (/usr/bin: where the real programs are),
# LINK705_SHARE (/usr/local/share/link705), LINK705_TCIB_ASOUND
# ($LINK705_SHARE/tcibridge-asound.conf).
name=${0##*/}
real=${LINK705_TCIB_REAL_DIR:-/usr/bin}/$name
share=${LINK705_SHARE:-/usr/local/share/link705}
radio=
case " $* " in
  *" -D plughw:DigirigZero,"*|*" -D plughw:CARD=DigirigZero,"*)
    port=$(sed -n 's/.*"serial_port": *"\([^"]*\)".*/\1/p' "${LINK705_TCIB_CONFIG:-/nonexistent}" 2>/dev/null | head -n 1)
    case $port in
      /dev/ttySC0|*/Digirig_Zero-Radio_A) radio=a ;;
      /dev/ttySC1|*/Digirig_Zero-Radio_B) radio=b ;;
    esac ;;
esac
if [ -n "$radio" ]; then
  case $name in arecord) dev=link705_tcib_rx_$radio ;; *) dev=link705_radio_$radio ;; esac
  ALSA_CONFIG_PATH=/usr/share/alsa/alsa.conf:$share/varanny-asound.conf:${LINK705_TCIB_ASOUND:-$share/tcibridge-asound.conf}
  export ALSA_CONFIG_PATH
  # The device after -D replaced, every other argument kept as it is.
  n=$#; prev=
  while [ "$n" -gt 0 ]; do
    a=$1; shift
    if [ "$prev" = -D ]; then set -- "$@" "$dev"; else set -- "$@" "$a"; fi
    prev=$a; n=$((n - 1))
  done
fi
exec "$real" "$@"
