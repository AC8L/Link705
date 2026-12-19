#!/usr/bin/env bash
# Tests for the text of .github/workflows/build-image.yml, which is published:
# where each job runs, that no ${{ }} is spliced into a shell line, and that no
# repository is named but the public one.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wf="$here/../.github/workflows/build-image.yml"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# job_if NAME: the job's "if:" line(s) (a job's lines run from "  NAME:" to the next job).
job() { awk -v n="  $1:" '$0==n{on=1;next} on&&/^  [a-z]+:/{exit} on' "$wf"; }
job_if() { job "$1" | grep -E '^    if:'; }

job_if release | grep -q "github.repository == 'AC8L/Link705'" || fail "the release job's condition does not name AC8L/Link705"
job_if release | grep -q "github.event_name == 'push'" || fail "the release job's condition lost the push"
ok "the release job runs only in AC8L/Link705, on a push"

t=$(job_if test)
echo "$t" | grep -q "github.repository == 'AC8L/Link705'" || fail "the test job does not run in the public repository"
echo "$t" | grep -q "github.event.repository.private" || fail "the test job does not allow a private repository"
echo "$t" | grep -q "github.event_name != 'push'" || fail "the test job does not keep a push out of a private repository"
ok "the test job runs in the public repository and, except for a push, in a private one"

job image | grep -q '^    needs: test' || fail "the image job no longer needs the test job"
ok "the image job follows the test job"

# No ${{ inside a run: block (a "run:" line, and the lines indented deeper than it).
bad=$(awk '
  /^ *(- )?run:/ { match($0,/^ */); ind=RLENGTH; inrun=1; if ($0 ~ /\$\{\{/) print NR": "$0; next }
  inrun { match($0,/^ */); if ($0 ~ /^ *$/) next; if (RLENGTH>ind) { if ($0 ~ /\$\{\{/) print NR": "$0 } else inrun=0 }
' "$wf")
[ -z "$bad" ] || fail "a \${{ }} inside a run: block: $bad"
ok "no \${{ }} appears inside a run: block"

# Repository names: after github.repository == / != and in github.com/<owner>/<name>.
names=$(
  { grep -o -E "github\.repository *[=!]= *'[^']*'" "$wf" | sed -E "s/.*'([^']*)'/\1/"
    grep -o -E "github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+" "$wf" | sed 's#github.com/##'
    grep -o -E "\b[A-Za-z0-9_.-]+/Link705\b" "$wf"; } | sort -u)
[ "$names" = "AC8L/Link705" ] || fail "repository names found: $names"
grep -q -i -E 'IC705|TX500|Emulator' "$wf" && fail "the file names the private repository or the radio"
ok "the file names no repository but AC8L/Link705"

# The public build is unchanged: its artifact name and how long it is kept.
grep -q "|| 'link705-image' }}" "$wf" || fail "the public artifact name link705-image is gone"
grep -q "(github.event_name == 'push' && 1 || 7)" "$wf" || fail "the public keep times (1 day for a push, 7 otherwise) are gone"
grep -q "name: link705-image$" "$wf" || fail "the release job no longer downloads link705-image"
ok "the public artifact name (link705-image) and keep times (1 and 7 days) are as they were"

grep -q -e '--build-label' "$wf" || fail "the image step never passes --build-label"
ok "the image step passes --build-label in a private repository"

# The release carries the update file and SHA256SUMS next to the image.
grep -q 'gh release create "\$tag" "dist/\$image" "dist/\$update" dist/SHA256SUMS' "$wf" || fail "the release does not attach the image, the update file and SHA256SUMS"
grep -q 'update=\$(cd dist && ls \*-update\.tar\.gz)' "$wf" || fail "the release step does not find the update file"
grep -q 'SHA-256 of the update file' "$wf" || fail "the release notes lack the SHA-256 of the update file"
job image | grep -q 'update=\$(cd dist && ls \*-update\.tar\.gz)' || fail "the private run's summary does not name the update file"
ok "the release attaches the image, the update file and SHA256SUMS; the notes and the private summary name the update file"
