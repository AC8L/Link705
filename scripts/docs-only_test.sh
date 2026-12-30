#!/usr/bin/env bash
# Tests for scripts/docs-only.sh: which lists of changed paths are
# documentation only (no tests, no image, no release) and which are not.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
s="$here/docs-only.sh"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
docs() { printf '%s\n' "$@" | bash "$s"; }

docs README.md || fail "README.md alone is not documentation"
docs LICENSE CLAUDE.md || fail "LICENSE and CLAUDE.md are not documentation"
docs docs/development.md docs/screenshots/Main-Provisioned.png docs/screenshots/enclosure/a.jpg || fail "files under docs/ are not documentation"
docs 3DPrints/README.md 3DPrints/link705-enclosure-cap.stl || fail "files under 3DPrints/ are not documentation"
docs "docs/screenshots/a picture.png" || fail "a name with a space under docs/ is not documentation"
docs README.md docs/pi-setup.md 3DPrints/x.stl LICENSE || fail "a mix of all kinds of documentation is not documentation"
ok "README.md, LICENSE, CLAUDE.md, docs/ and 3DPrints/ are documentation"

for p in VERSION Makefile install.sh go.mod .gitignore \
         .github/workflows/build-image.yml scripts/sync-public.sh scripts/docs-only.sh \
         web/link705web/app.py web/link705web/static/logo.svg tci/link705tci/server.py \
         cmd/x/main.go internal/x/x.go image/build-image.sh \
         deploy/digirig-zero/README.md deploy/link705-web.service bench/report.md \
         third_party/xara/README.md DigirigZeroDrivers/x station/x.py packaging/deb/build.sh \
         docs 3DPrints readme.md README.md.sh docs.md \
         "docs/../scripts/x.sh" '"docs/\303\244.md"'; do
  docs "$p" && fail "$p counts as documentation"
  docs README.md "$p" docs/pi-setup.md && fail "$p among documentation counts as documentation"
done
ok "everything else is a change to build, also among documentation"

printf '' | bash "$s" && fail "no path at all counts as documentation"
printf '\n' | bash "$s" && fail "an empty line counts as documentation"
printf 'README.md\n\n' | bash "$s" && fail "an empty line after README.md counts as documentation"
ok "no path, or an empty line, is a change to build"

printf 'README.md\ndocs/a.md' | bash "$s" || fail "a last line without its newline is not read"
printf 'README.md\nVERSION' | bash "$s" && fail "a last line without its newline is skipped"
ok "the last line counts without its newline"
