#!/usr/bin/env bash
# tci-precheck: refuse to start the TCI server without what it needs. Run by
# link705-tci.service before every start, and by set-mode tci (the Main
# page's switch, "make use-tci") before anything is changed.
#
# Needed: the settings file /etc/link705/tci.env, which may name no radio yet
# (the server then waits for one); a radio it names (written by
# detection and the TCI page: CAT_DRIVER lab599 or hamlib, CAT_DEVICE, CAT_BAUD,
# TCI_AUDIO_DEVICE; for hamlib also HAMLIB_MODEL and the program rigctld)
# and the server itself (the link705tci package). Each problem is a line on
# stderr; exit 1 when there is any, else 0 and nothing said.
#
# TCI_ENV_FILE, TCI_RIGCTLD and TCI_PYDIR override the paths (tests).
set -u
env_file="${TCI_ENV_FILE:-/etc/link705/tci.env}"
rigctld="${TCI_RIGCTLD:-/usr/bin/rigctld}"
pydir="${TCI_PYDIR:-/usr/local/lib/link705/tci}"
problems=0
problem() { echo "tci-precheck: $1" >&2; problems=$((problems + 1)); }
# setting <KEY>: its value in the settings file, the last line counting.
setting() { sed -n "s/^$1=//p" "$env_file" | tail -n 1; }
digits() { [[ "$1" =~ ^[0-9]{1,7}$ ]]; }

if [[ ! -r "$env_file" ]]; then
  problem "$env_file is missing: run the installer (make card-install)"
else
  driver=$(setting CAT_DRIVER)
  case "$driver" in
    lab599|hamlib)
      [[ -n "$(setting CAT_DEVICE)" ]] || problem "no CAT port in $env_file: press Detect again on the TCI tab"
      digits "$(setting CAT_BAUD)" || problem "no baud rate in $env_file: press Detect again on the TCI tab"
      [[ -n "$(setting TCI_AUDIO_DEVICE)" ]] || problem "no sound device in $env_file: press Detect again on the TCI tab"
      if [[ "$driver" = hamlib ]]; then
        digits "$(setting HAMLIB_MODEL)" || problem "no Hamlib model in $env_file: press Detect again on the TCI tab"
        [[ -x "$rigctld" ]] || problem "$rigctld is not installed (the package libhamlib-utils): run the installer (make card-install)"
      fi ;;
    "") ;; # no radio yet is a state: the server waits for one to be found
    *) problem "CAT_DRIVER in $env_file is $driver: it must be lab599 or hamlib" ;;
  esac
fi
if [[ ! -r "$pydir/link705tci/__main__.py" ]]; then
  problem "$pydir/link705tci is not installed: run the installer (make card-install)"
fi

if [[ "$problems" -gt 0 ]]; then
  echo "tci-precheck: not starting the TCI server" >&2
  exit 1
fi
