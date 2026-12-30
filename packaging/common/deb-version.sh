#!/usr/bin/env bash
# packaging/common/deb-version.sh VERSION
#
# Prints VERSION as a Debian package has it: 1.5-beta4 is 1.5~beta4, so that
# 1.5 is newer than its betas for apt. Without a beta it is unchanged.
#
# VERSION has the form of the repository's VERSION file (docs/development.md,
# "Releases and the Update tab"): one to four numbers with dots between, and
# perhaps -beta1 to -beta99.
#
# Exit codes: 0 done, 2 refused: wrong use, or another form.
set -euo pipefail
LC_ALL=C

[ "$#" -eq 1 ] || { echo "usage: deb-version.sh VERSION" >&2; exit 2; }
# As in deploy/helpers/update.sh.
[[ "$1" =~ ^[0-9]{1,4}(\.[0-9]{1,4}){0,3}(-beta[1-9][0-9]?)?$ ]] ||
  { echo "deb-version: '$1' is not a version like 1.5, 1.5.1 or 1.5-beta4" >&2; exit 2; }
case "$1" in
  *-beta*) printf '%s~beta%s\n' "${1%-beta*}" "${1##*-beta}" ;;
  *) printf '%s\n' "$1" ;;
esac
