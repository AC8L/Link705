#!/usr/bin/env bash
# tci-precheck: refuse to start the TCI server without what it needs. Run by
# link705-tci.service before every start, and by set-mode tci (the Main
# page's switch, "make use-tci") before anything is changed.
#
# Needed: the settings file /etc/link705/tci.env, the server itself (the
# link705tci package) and, when the saved radio (/etc/link705/radio.json, as
# radio-config env prints it) is served through Hamlib (CAT_DRIVER=hamlib), the
# card's own rigctld. No radio saved, or one that cannot be served, is not a
# problem: the server waits for one. Each problem is a line on stderr; exit 1
# when there is any, else 0 and nothing said.
#
# TCI_ENV_FILE, LINK705_RADIO_FILE, TCI_RADIOS, TCI_RIGCTLD, TCI_PYDIR and
# LINK705_LIB (/usr/local/lib/link705, where tci-lib.sh, radio-config and
# hamlib/rigctld are) override the paths (tests).
set -u
env_file="${TCI_ENV_FILE:-/etc/link705/tci.env}"
radio_file="${LINK705_RADIO_FILE:-/etc/link705/radio.json}"
radios="${TCI_RADIOS:-/usr/local/share/link705/radios}"
lib="${LINK705_LIB:-/usr/local/lib/link705}"
rigctld="${TCI_RIGCTLD:-$lib/hamlib/rigctld}"
pydir="${TCI_PYDIR:-/usr/local/lib/link705/tci}"
. "$lib/tci-lib.sh" || { echo "tci-precheck: cannot read $lib/tci-lib.sh" >&2; exit 1; }
problems=0
problem() { echo "tci-precheck: $1" >&2; problems=$((problems + 1)); }

[[ -r "$env_file" ]] || problem "$env_file is missing: run the installer (make card-install)"
tci_radio "$lib" "$radio_file" "$radios"; found=$?
case "$found" in
  0) if grep -qx 'CAT_DRIVER=hamlib' <<<"$tci_kept" && [[ ! -x "$rigctld" ]]; then
       problem "$rigctld is not installed: run the installer (make card-install)"
     fi ;;
  3) ;; # no radio yet is a state: the server waits for one to be saved
  *) problem "the saved radio could not be looked up (exit $found): $tci_why" ;;
esac
if [[ ! -r "$pydir/link705tci/__main__.py" ]]; then
  problem "$pydir/link705tci is not installed: run the installer (make card-install)"
fi

if [[ "$problems" -gt 0 ]]; then
  echo "tci-precheck: not starting the TCI server" >&2
  exit 1
fi
