#!/usr/bin/env bash
# hamlib-precheck: refuse to start Hamlib Streaming without what it needs. Run
# by link705-hamlib.service before every start, and by hand or by set-mode.
#
# Needed: the second Hamlib's rigctld (hamlib-stream/rigctld), executable;
# HAMLIB_PORT a number 1 to 65535; HAMLIB_MAX_TX_SECONDS 1 to 600;
# HAMLIB_BIND empty or an IPv4 address. A key that is missing or empty has its
# default. Each value is the environment's (the unit's EnvironmentFile), else,
# when the environment does not name it, the last line of the settings file,
# read as systemd reads it.
# No radio is not a problem: hamlib-run waits for one. Each problem is a line
# on stderr; exit 1 when there is any, else 0 and nothing said.
#
# LINK705_LIB (/usr/local/lib/link705) and HAMLIB_ENV_FILE
# (/etc/link705/hamlib.env) override the paths (tests).
set -u
lib=${LINK705_LIB:-/usr/local/lib/link705}
env_file=${HAMLIB_ENV_FILE:-/etc/link705/hamlib.env}
rigctld=$lib/hamlib-stream/rigctld
problems=0
problem() { echo "hamlib-precheck: $1" >&2; problems=$((problems + 1)); }
# setting <KEY>: the value of its last line in the settings file, as systemd
# reads it: the spaces around it and one pair of quotes dropped. Empty when the
# file or the line is missing.
setting() {
  local v
  v=$(sed -n "s/^[[:space:]]*$1=//p" "$env_file" 2>/dev/null | tail -n 1)
  v=${v#"${v%%[![:space:]]*}"}; v=${v%"${v##*[![:space:]]}"}
  case "$v" in
    \"*\") v=${v#\"}; v=${v%\"} ;;
    \'*\') v=${v#\'}; v=${v%\'} ;;
  esac
  printf '%s' "$v"
}

[[ -x "$rigctld" ]] || problem "$rigctld is not installed: run the installer (make card-install)"
port=${HAMLIB_PORT-$(setting HAMLIB_PORT)}
max_tx=${HAMLIB_MAX_TX_SECONDS-$(setting HAMLIB_MAX_TX_SECONDS)}
bind=${HAMLIB_BIND-$(setting HAMLIB_BIND)}
port=${port:-4532} max_tx=${max_tx:-180}
if ! [[ "$port" =~ ^[0-9]{1,5}$ ]] || (( 10#$port < 1 || 10#$port > 65535 )); then
  problem "HAMLIB_PORT is '$port': it must be a port number, 1 to 65535"
fi
if ! [[ "$max_tx" =~ ^[0-9]{1,3}$ ]] || (( 10#$max_tx < 1 || 10#$max_tx > 600 )); then
  problem "HAMLIB_MAX_TX_SECONDS is '$max_tx': it must be 1 to 600"
fi
octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
if [[ -n "$bind" ]] && ! [[ "$bind" =~ ^$octet\.$octet\.$octet\.$octet$ ]]; then
  problem "HAMLIB_BIND is '$bind': it must be empty or an IPv4 address"
fi

if [[ "$problems" -gt 0 ]]; then
  echo "hamlib-precheck: not starting Hamlib Streaming" >&2
  exit 1
fi
