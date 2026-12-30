#!/usr/bin/env bash
# docs-only.sh: says whether a change touches nothing but documentation.
#
# Reads the changed paths on standard input, one a line (git diff --name-only
# --no-renames). Exit 0 when there is at least one path and every one of them
# is documentation; exit 1 otherwise. .github/workflows/build-image.yml asks
# it: a change that is documentation only builds no image, makes no release
# and runs only the tests that read documentation (make test-docs).
#
# Documentation is what no card gets and no other of the workflow's tests
# reads:
#   README.md, LICENSE, CLAUDE.md   at the top of the repository
#   docs/        the guides and the pictures
#   3DPrints/    the enclosure's files
# Everything else counts as a change to build, a README.md further down
# included (deploy/ goes on the card whole). When in doubt, build: no path at
# all, an empty line, or a name git had to quote, is not documentation.
set -u
seen=0
while IFS= read -r path || [ -n "$path" ]; do
  seen=1
  case "$path" in
    README.md|LICENSE|CLAUDE.md) ;;
    docs/?*|3DPrints/?*) case "$path" in *..*) exit 1 ;; esac ;;
    *) exit 1 ;;
  esac
done
[ "$seen" = 1 ]
