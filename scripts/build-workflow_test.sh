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

# What builds nothing: "What changed" says build=false for a pull request that
# is documentation only and for a push that leaves VERSION as it was, and the
# tests, the image and the release are then skipped. Anything else, a doubt,
# or a failure of that job, runs them.
c=$(job changes)
echo "$c" | grep -q '^    name: What changed$' || fail "the job that looks at what changed is gone"
[ "$(job_if changes | sed 's/^ *if: //')" = "github.repository == 'AC8L/Link705' || (github.event.repository.private && github.event_name != 'push')" ] || fail "the changes job does not run where the tests run"
echo "$c" | grep -q 'build: \${{ steps.decide.outputs.build }}' || fail "the changes job has no build output"
echo "$c" | grep -q 'fetch-depth: 0' || fail "the changes job does not fetch the history it compares with"
echo "$c" | grep -q 'EVENT: \${{ github.event_name }}' || fail "the changes job does not get the event's name"
echo "$c" | grep -q 'BEFORE: \${{ github.event.before }}' || fail "the changes job does not get the commit main was at"
ok "the changes job runs where the tests run and gives a build output"

job test | grep -q '^    needs: changes$' || fail "the test job does not wait for the changes job"
echo "$t" | grep -q -F "!cancelled() && needs.changes.outputs.build != 'false' && (" || fail "the test job is not skipped when there is nothing to build, or does not run when the changes job failed"
job_if image | grep -q -F "if: \${{ !cancelled() && needs.test.result == 'success' }}" || fail "the image job does not ask that the tests passed"
job release | grep -q '^    needs: image$' || fail "the release job no longer needs the image job"
job_if release | grep -q -F "!cancelled() && needs.image.result == 'success' && " || fail "the release job does not ask that the image was built"
ok "tests, image and release each ask for the job before them, so all three are skipped together"

# The deciding step itself, run as GitHub runs it (bash -e -o pipefail) in a
# made-up repository: main, a pull request's merge commit, a push.
if command -v git >/dev/null 2>&1; then
  tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
  echo "$c" | awk '/^        run: \|$/{on=1;next} on&&/^          /{print substr($0,11);next} on&&/^ *$/{print "";next} on{exit}' > "$tmp/step.sh"
  grep -q 'build=true' "$tmp/step.sh" || fail "the deciding step could not be read out of the workflow"
  r="$tmp/repo"; mkdir -p "$r/scripts" "$r/docs" "$r/web"
  g() { git -C "$r" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
  g init -q -b main
  cp "$here/docs-only.sh" "$r/scripts/docs-only.sh"
  echo 1.3.2 > "$r/VERSION"; echo a > "$r/README.md"; echo a > "$r/docs/a.md"; echo a > "$r/web/app.py"; echo a > "$r/scripts/x.sh"
  g add -A; g commit -q -m base; base=$(g rev-parse HEAD)
  # decide EVENT BEFORE: prints the step's build output for the commit checked out.
  decide() {
    : > "$tmp/out"; : > "$tmp/summary"
    ( cd "$r" && EVENT=$1 BEFORE=$2 GITHUB_OUTPUT="$tmp/out" GITHUB_STEP_SUMMARY="$tmp/summary" \
        bash --noprofile --norc -e -o pipefail "$tmp/step.sh" >/dev/null 2>&1 ) || { echo "step failed"; return; }
    cat "$tmp/out"
  }
  # merge_of NAME: a branch off main, changed by the commands on stdin, then
  # its merge with main checked out (detached), as a pull request is.
  merge_of() {
    g checkout -q -B "$1" "$base"; ( cd "$r" && bash -e ); g add -A; g commit -q -m "$1"
    g checkout -q --detach "$base"; g merge -q --no-ff -m "merge $1" "$1"
  }
  merge_of docs <<'S'
echo b > README.md; echo b > docs/a.md; mkdir -p 3DPrints docs/pics; echo s > 3DPrints/x.stl; echo p > "docs/pics/a b.png"
S
  [ "$(decide pull_request '')" = build=false ] || fail "a pull request that is documentation only: $(decide pull_request '')"
  grep -q "documentation only" "$tmp/summary" || fail "the run's summary does not say documentation only"
  [ "$(decide push "$base")" = build=false ] || fail "a push that leaves VERSION as it was: $(decide push "$base")"
  grep -q "VERSION is as it was" "$tmp/summary" || fail "the run's summary does not say that VERSION is as it was"
  [ "$(decide workflow_dispatch '')" = build=true ] || fail "a run by hand does not build"
  [ "$(decide push 0000000000000000000000000000000000000000)" = build=true ] || fail "a push with no commit before it does not build"
  [ "$(decide push '')" = build=true ] || fail "a push with an unknown commit before it does not build"
  rm "$r/scripts/docs-only.sh"
  [ "$(decide pull_request '')" = build=true ] || fail "without scripts/docs-only.sh a pull request does not build"
  g checkout -q -- scripts/docs-only.sh
  ok "documentation only: a pull request builds nothing, its merge releases nothing; a run by hand and a doubt build"

  merge_of code <<'S'
echo b > README.md; echo b > web/app.py
S
  [ "$(decide pull_request '')" = build=true ] || fail "a pull request that changes a page does not build"
  [ "$(decide push "$base")" = build=false ] || fail "a push that changes a page but not VERSION: $(decide push "$base")"
  merge_of moved <<'S'
git mv scripts/x.sh docs/x.sh
S
  [ "$(decide pull_request '')" = build=true ] || fail "a pull request that moves a script into docs/ does not build"
  merge_of release <<'S'
echo b > web/app.py; echo 1.3.3 > VERSION
S
  [ "$(decide pull_request '')" = build=true ] || fail "a pull request with a new VERSION does not build"
  [ "$(decide push "$base")" = build=true ] || fail "a push with a new VERSION does not build"
  merge_of bump <<'S'
echo b > docs/a.md; echo 1.3.3 > VERSION
S
  [ "$(decide pull_request '')" = build=true ] || fail "a pull request with documentation and a new VERSION does not build"
  [ "$(decide push "$base")" = build=true ] || fail "a push with documentation and a new VERSION does not build"
  ok "a change to a page builds on its pull request; only a new VERSION builds and releases on the push"
else
  echo "skip - git is not here: the deciding step is not run"
fi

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
