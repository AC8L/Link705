#!/usr/bin/env bash
# varanny-precheck: refuse to start Varanny without what it needs. Run by
# link705-varanny.service before every start.
#
# Needed: the settings files /etc/link705/varanny.env and
# /etc/link705/tci.env, readable; the programs varanny and xara
# (/usr/local/bin); the card's rig control for the TX-500MP
# (link705tci/rigctld.py in the TCI server's directory); the card's own
# rigctld when the saved radio (/etc/link705/radio.json, as radio-config env
# prints it) is served through Hamlib (CAT_DRIVER=hamlib); VARANNY_PORT, VARA_PORT,
# VARANNY_RIG_PORT and XARA_UI_PORT (which a settings file from before it may
# lack: 8085 then) each a number 1 to 65535 and XARA_HF_BANDWIDTH 500, 2300 or
# 2750 (the last line of a key counting). No callsign and no radio are not
# problems: varanny-run then waits for them. Each problem is a line on
# stderr; exit 1 when there is any, else 0 and nothing said.
#
# VARANNY_ENV_FILE, TCI_ENV_FILE, LINK705_RADIO_FILE, TCI_RADIOS, VARANNY_BIN,
# XARA_BIN, TCI_RIGCTLD, TCI_PYDIR and LINK705_LIB (/usr/local/lib/link705,
# where tci-lib.sh, radio-config and hamlib/rigctld are) override the paths
# (tests).
set -u
env_file="${VARANNY_ENV_FILE:-/etc/link705/varanny.env}"
tci_env="${TCI_ENV_FILE:-/etc/link705/tci.env}"
varanny="${VARANNY_BIN:-/usr/local/bin/varanny}"
xara="${XARA_BIN:-/usr/local/bin/xara}"
radio_file="${LINK705_RADIO_FILE:-/etc/link705/radio.json}"
radios="${TCI_RADIOS:-/usr/local/share/link705/radios}"
lib="${LINK705_LIB:-/usr/local/lib/link705}"
rigctld="${TCI_RIGCTLD:-$lib/hamlib/rigctld}"
pydir="${TCI_PYDIR:-/usr/local/lib/link705/tci}"
. "$lib/tci-lib.sh" || { echo "varanny-precheck: cannot read $lib/tci-lib.sh" >&2; exit 1; }
problems=0
problem() { echo "varanny-precheck: $1" >&2; problems=$((problems + 1)); }
# setting <FILE> <KEY>: its value in FILE, the last line counting.
setting() { sed -n "s/^$2=//p" "$1" | tail -n 1; }

if [[ ! -r "$env_file" ]]; then
  problem "$env_file is missing: run the installer (make card-install)"
else
  for key in VARANNY_PORT VARA_PORT VARANNY_RIG_PORT XARA_UI_PORT; do
    [[ "$key" != XARA_UI_PORT ]] || grep -q '^XARA_UI_PORT=' "$env_file" || continue
    v=$(setting "$env_file" "$key")
    if ! [[ "$v" =~ ^[0-9]{1,5}$ ]] || (( 10#$v < 1 || 10#$v > 65535 )); then
      problem "$key in $env_file is '$v': it must be a port number, 1 to 65535"
    fi
  done
  v=$(setting "$env_file" XARA_HF_BANDWIDTH)
  case "$v" in
    500|2300|2750) ;;
    *) problem "XARA_HF_BANDWIDTH in $env_file is '$v': it must be 500, 2300 or 2750" ;;
  esac
fi
[[ -r "$tci_env" ]] || problem "$tci_env is missing: run the installer (make card-install)"
tci_radio "$lib" "$radio_file" "$radios"; found=$?
case "$found" in
  0) if grep -qx 'CAT_DRIVER=hamlib' <<<"$tci_kept" && [[ ! -x "$rigctld" ]]; then
       problem "$rigctld is not installed: run the installer (make card-install)"
     fi ;;
  3) ;; # no radio yet: varanny-run waits for one to be saved
  *) problem "the saved radio could not be looked up (exit $found): $tci_why" ;;
esac
[[ -x "$varanny" ]] || problem "$varanny is not installed: run the installer (make card-install)"
[[ -x "$xara" ]] || problem "$xara is not installed: run the installer (make card-install)"
[[ -r "$pydir/link705tci/rigctld.py" ]] || problem "$pydir/link705tci/rigctld.py is not installed: run the installer (make card-install)"

if [[ "$problems" -gt 0 ]]; then
  echo "varanny-precheck: not starting Varanny" >&2
  exit 1
fi
