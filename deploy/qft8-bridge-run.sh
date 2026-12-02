#!/usr/bin/env bash
# Start qFT8 as a bridge. Run by qft8-bridge.service as user qft8.
#
# Environment:
#   QFT8_TX_VOLUME     required by qFT8, 1 to 100: the sound level it tries
#                      to set for transmitting. On the TX-500MP's sound card
#                      it has no effect; there the real level is
#                      QFT8_SPEAKER_LEVEL, applied by the service unit when
#                      the settings name it (see docs/pi-setup.md)
#   QFT8_BRIDGE_NAME   name shown to qFT8 on the phone; empty or missing: the
#                      card's own, qFT8-bridge-NNNN (bridge-name-default)
#   QFT8_DIR           directory holding the qFT8 program (default /opt/qft8/current)
#
# qFT8 uses the sound card directly and needs no sound server (bench,
# 2026-12-01). The rest of the environment is passed on to qFT8 unchanged.
# The bridge accepts connections from the local network only.
set -eu

volume="${QFT8_TX_VOLUME:-}"
name="${QFT8_BRIDGE_NAME:-}"
dir="${QFT8_DIR:-/opt/qft8/current}"
lib="${LINK705_LIB:-/usr/local/lib/link705}"

case "$volume" in
  ''|*[!0-9]*) volume_ok=no ;;
  *) if [ "$volume" -ge 1 ] && [ "$volume" -le 100 ]; then volume_ok=yes; else volume_ok=no; fi ;;
esac
if [ "$volume_ok" = no ]; then
  echo "qft8-bridge-run: QFT8_TX_VOLUME must be a whole number from 1 to 100 (got '${volume}')" >&2
  exit 1
fi

if [ -z "$name" ]; then
  name=$("$lib/bridge-name-default") || { echo "qft8-bridge-run: $lib/bridge-name-default did not run" >&2; exit 1; }
fi

cd "$dir"
exec ./qFT8 --bridge --tx-volume "$volume" --name "$name" --local-only
