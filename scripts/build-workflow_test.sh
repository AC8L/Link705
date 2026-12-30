#!/usr/bin/env bash
# Tests for the text of .github/workflows/build-image.yml, which is published:
# where each job runs, that no ${{ }} is spliced into a shell line, and that no
# repository is named but the public one.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wf="$here/../.github/workflows/build-image.yml"
# bash 3.2 ends a script for an unset name with $? 0 in the trap.
finished=no tmp=
clean_up() {
  [ -z "$tmp" ] || rm -rf "${tmp:?}"
  [ "$finished" = yes ] || exit 1
}
trap clean_up EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] || fail "there is no folder to work in"

# job_if NAME: the job's "if:" line(s) (a job's lines run from "  NAME:" to the next job).
job() { awk -v n="  $1:" '$0==n{on=1;next} on&&/^  [^ #]/{exit} on' "$wf"; }
job_if() { job "$1" | grep -E '^    if:'; }
# step_run JOB STEP: the shell lines of a step's "run: |".
step_run() {
  job "$1" | awk -v n="      - name: $2" '$0==n{at=1;next} at&&/^      - /{exit} at&&/^        run: \|$/{on=1;next}
    on&&/^          /{print substr($0,11);next} on&&/^ *$/{print "";next} on{exit}'
}

job_if release | grep -q "github.repository == 'AC8L/Link705'" || fail "the release job's condition does not name AC8L/Link705"
job_if release | grep -q "github.event_name == 'push'" || fail "the release job's condition lost the push"
ok "the release job runs only in AC8L/Link705, on a push"

t=$(job_if test)
echo "$t" | grep -q "github.repository == 'AC8L/Link705'" || fail "the test job does not run in the public repository"
echo "$t" | grep -q "github.event.repository.private" || fail "the test job does not allow a private repository"
echo "$t" | grep -q "github.event_name != 'push'" || fail "the test job does not keep a push out of a private repository"
ok "the test job runs in the public repository and, except for a push, in a private one"

# The shell tests are a job of their own, beside the test job.
sh=$(job test-sh)
grep -q -x '    name: Shell tests (${{ matrix.part }})' <<<"$sh" || fail "there is no job for the shell tests' parts"
grep -q -x '    runs-on: ubuntu-24.04' <<<"$sh" && grep -q -x '    timeout-minutes: 40' <<<"$sh" || fail "the shell tests' job lost its runner or its limit of 40 minutes"
# Its condition is the test job's, with one case more: documentation only.
nothing="needs.changes.outputs.build != 'false'"
more="($nothing || needs.changes.outputs.docs == 'true')"
case "$t" in *"$nothing"*) ;; *) fail "the test job does not ask whether there is something to build" ;; esac
[ "$(job_if test-sh)" = "${t%%"$nothing"*}$more${t#*"$nothing"}" ] || fail "the shell tests' condition is not the test job's and documentation only: $(job_if test-sh)"
[ "$(grep '^    needs:' <<<"$sh")" = "$(job test | grep '^    needs:')" ] || fail "the shell tests do not wait for what the test job waits for"
grep -q -E '^    (permissions|continue-on-error):' <<<"$sh" && fail "the shell tests' job has permissions of its own, or its failure is passed over"
[ "$(awk '/^    steps:$/{on=1;next} on' <<<"$sh" | grep -v '^ *#' | sed 's/@.*//')" = '      - uses: actions/checkout
      - name: Shell tests
        env:
          PART: ${{ matrix.part }}
        run: |
          if [ "$PART" = docs ]; then make test-docs; else make "test-sh-$PART"; fi' ] || fail "the shell tests' job does more or less than check out and make its part"
ok "the shell tests are a job of their own, run when the test job runs and for documentation only, also when the changes job said nothing"

# The parts: documentation only makes test-docs alone; all else the three parts
# of the card, and the install packages' own tests only when the packages job
# runs. A part that fails does not stop the others.
packages_on="(vars.BUILD_PACKAGES == 'true' || (github.event_name == 'workflow_dispatch' && inputs.packages))"
[ "$(grep '^        part:' <<<"$sh")" = "        part: \${{ fromJSON(needs.changes.outputs.docs == 'true' && '[\"docs\"]' || ($packages_on && '[\"network\", \"card\", \"services\", \"packages\"]' || '[\"network\", \"card\", \"services\"]')) }}" ] ||
  fail "the shell tests' parts are: $(grep '^        part:' <<<"$sh")"
case "$(job_if packages)" in *" && $packages_on }}") ;; *) fail "the packages' own tests and the packages job do not ask the same" ;; esac
grep -q -x '      fail-fast: false' <<<"$sh" || fail "one failed part of the shell tests stops the others"
ok "the shell tests run in parts side by side: test-docs alone for documentation only; else network, card and services, and packages only when the packages are built"

# Each part is a target of the Makefile, make test-sh runs them all, and every
# shell test is in exactly one part.
parts="packages network card services"
[ "$(grep -E '^test-sh[[:space:]]*:' "$here/../Makefile")" = "test-sh: test-sh-packages test-sh-network test-sh-card test-sh-services" ] || fail "make test-sh does not run the four parts"
(cd "$here/.." && for p in $parts; do
  awk -v t="test-sh-$p:" '$1==t{on=1;next} on&&/^\t/{print substr($0,2);next} on{exit}' Makefile | while IFS= read -r line; do
    case "$line" in
      'for t in '*'; do bash $$t || exit 1; done') line=${line#for t in }; for f in ${line%%;*}; do echo "$f"; done ;;
      'bash '*_test.sh) echo "${line#bash }" ;;
      *) echo "?? $line" ;;
    esac
  done
done) | sort > "$tmp/in-parts"
(cd "$here/.." && ls scripts/*_test.sh packaging/*/*_test.sh) | sort > "$tmp/there"
cmp -s "$tmp/in-parts" "$tmp/there" || fail "the parts of make test-sh and the shell tests that are there differ: $(diff "$tmp/in-parts" "$tmp/there" | grep '^[<>]' | tr '\n' ' ')"
[ "$(cd "$here/.." && awk -v t="test-sh-packages:" '$1==t{on=1;next} on&&/^\t/{print substr($0,2);next} on{exit}' Makefile)" = 'for t in packaging/appimage/*_test.sh packaging/deb/*_test.sh; do bash $$t || exit 1; done' ] ||
  fail "the packages' part is not the tests of packaging/appimage and packaging/deb alone"
for d in "$here"/../packaging/*/; do
  d=$(basename "$d")
  case "$d" in appimage|deb|common|release) ;; *) ls "$here/../packaging/$d"/*_test.sh >/dev/null 2>&1 && fail "packaging/$d has tests that no part of make test-sh runs by its pattern" ;; esac
done
ok "make test-sh is its four parts; every shell test is in exactly one; the packages' part is packaging/appimage and packaging/deb, and the card's parts keep packaging/common and packaging/release"

# "Shell tests" says in one name whether every part passed.
d=$(job test-sh-done)
grep -q -x '    name: Shell tests' <<<"$d" && grep -q -x '    needs: test-sh' <<<"$d" || fail "there is no job Shell tests after the parts"
[ "$(job_if test-sh-done)" = "    if: \${{ !cancelled() && needs.test-sh.result != 'skipped' }}" ] || fail "the condition of Shell tests is: $(job_if test-sh-done)"
step_run test-sh-done "Every part passed" > "$tmp/done.sh"
[ -s "$tmp/done.sh" ] || fail "the step Every part passed could not be read out of the workflow"
grep -q -x '          PARTS: ${{ needs.test-sh.result }}' <<<"$d" || fail "Shell tests is not told how the parts ended"
for ended in success failure cancelled skipped ''; do
  if PARTS=$ended bash "$tmp/done.sh" 2> "$tmp/said"; then got=0; else got=1; fi
  want=1; [ "$ended" != success ] || want=0
  [ "$got" = "$want" ] || fail "Shell tests after parts that ended '$ended': exit $got"
done
ok "Shell tests passes only when every part passed, and is skipped when the parts were"

# recipe TARGET: a target's lines in the Makefile.
recipe() { awk -v t="$1:" '$1==t{on=1;next} on&&/^\t/{print substr($0,2);next} on{exit}' "$here/../Makefile"; }
[ "$(recipe test-docs)" = 'bash scripts/bridge-name_test.sh
bash scripts/image-metadata_test.sh
bash packaging/common/stage_test.sh' ] || fail "make test-docs does not run the three tests that read documentation, and them alone: $(recipe test-docs)"
# A prerequisite would run more than the recipe says.
[ "$(grep -E '^test-docs[[:space:]]*:' "$here/../Makefile")" = 'test-docs:' ] || fail "make test-docs has a prerequisite, or is there twice"
while IFS= read -r line; do
  [ -f "$here/../${line#bash }" ] || fail "make test-docs runs what is not there: $line"
  grep -q -x -F "${line#bash }" "$tmp/in-parts" || fail "make test-sh does not run: $line"
done < <(recipe test-docs)
ok "make test-docs runs exactly the three tests that read documentation, and make test-sh runs them too"

[ "$(job image | grep '^    needs:')" = '    needs: [test, test-sh]' ] || fail "the image job does not need both test jobs"
ok "the image job follows both test jobs"

# What builds nothing: "What changed" says build=false for a pull request that
# is documentation only and for a push that leaves VERSION as it was, and the
# tests, the image and the release are then skipped. Only for the first it also
# says docs=true, and the tests that read documentation run. Anything else,
# a doubt, or a failure of that job, runs everything.
c=$(job changes)
echo "$c" | grep -q '^    name: What changed$' || fail "the job that looks at what changed is gone"
[ "$(job_if changes | sed 's/^ *if: //')" = "github.repository == 'AC8L/Link705' || (github.event.repository.private && github.event_name != 'push')" ] || fail "the changes job does not run where the tests run"
echo "$c" | grep -q 'build: \${{ steps.decide.outputs.build }}' || fail "the changes job has no build output"
echo "$c" | grep -q -x '      docs: \${{ steps.decide.outputs.docs }}' || fail "the changes job has no docs output"
echo "$c" | grep -q 'fetch-depth: 0' || fail "the changes job does not fetch the history it compares with"
echo "$c" | grep -q 'EVENT: \${{ github.event_name }}' || fail "the changes job does not get the event's name"
echo "$c" | grep -q 'BEFORE: \${{ github.event.before }}' || fail "the changes job does not get the commit main was at"
ok "the changes job runs where the tests run and gives a build and a docs output"

job test | grep -q '^    needs: changes$' || fail "the test job does not wait for the changes job"
echo "$t" | grep -q -F "!cancelled() && needs.changes.outputs.build != 'false' && (" || fail "the test job is not skipped when there is nothing to build, or does not run when the changes job failed"
[ "$(job_if image)" = "    if: \${{ !cancelled() && needs.test.result == 'success' && needs.test-sh.result == 'success' }}" ] || fail "the image job does not ask that both test jobs passed"
ok "tests and image each ask for the job before them, so both are skipped together, documentation only included"

# The install packages: the jobs of packages.yml, called beside the image's.
p=$(job packages)
grep -q -x '    needs: \[test, test-sh\]' <<<"$p" || fail "the packages job does not wait for both test jobs"
grep -q -x '    uses: ./.github/workflows/packages.yml' <<<"$p" || fail "the packages job does not call packages.yml"
grep -q -E '^    (permissions|secrets|with):' <<<"$p" && fail "the packages job passes something on"
ok "the packages job follows both test jobs and calls packages.yml"
[ "$(job_if packages)" = "    if: \${{ !cancelled() && needs.test.result == 'success' && needs.test-sh.result == 'success' && (vars.BUILD_PACKAGES == 'true' || (github.event_name == 'workflow_dispatch' && inputs.packages)) }}" ] ||
  fail "the packages job's condition is: $(job_if packages)"
[ "$(grep -v '^ *#' "$wf" | grep -c BUILD_PACKAGES)" = 2 ] || fail "BUILD_PACKAGES is read elsewhere than in the condition of the packages job and the shell tests' parts"
ok "the packages job asks that the tests passed, so documentation only skips it; in every repository it asks for BUILD_PACKAGES or a run by hand with the input"
[ "$(awk '/^      packages:$/{on=1;next} on&&!/^        /{exit} on' "$wf" | grep -v 'description:')" = '        type: boolean
        default: false' ] || fail "the input packages is not a boolean that is off by default"
ok "the input packages is off unless it is asked for"

# "Release files" puts the release together, on pull requests too. "Release"
# only publishes what it left.
f=$(job files)
grep -q -x '    name: Release files' <<<"$f" || fail "there is no job Release files"
grep -q -x '    needs: \[image, packages\]' <<<"$f" || fail "Release files does not wait for the image and the packages"
[ "$(job_if files)" = "    if: \${{ !cancelled() && needs.image.result == 'success' && (needs.packages.result == 'success' || needs.packages.result == 'skipped' || vars.RELEASE_WITHOUT_PACKAGES == 'true') }}" ] ||
  fail "the condition of Release files is: $(job_if files)"
grep -q -x '    runs-on: ubuntu-24.04' <<<"$f" && grep -q -x '    timeout-minutes: 15' <<<"$f" || fail "Release files lost its runner or its limit of 15 minutes"
ok "Release files waits for the image and the packages; it runs when the packages passed or were not built, and after a failed one only with RELEASE_WITHOUT_PACKAGES"

[ "$(job release | grep '^    needs:')" = '    needs: files' ] || fail "the release job does not need Release files"
[ "$(job_if release)" = "    if: \${{ !cancelled() && needs.files.result == 'success' && github.repository == 'AC8L/Link705' && github.event_name == 'push' && github.ref == 'refs/heads/main' }}" ] ||
  fail "the release job's condition is: $(job_if release)"
ok "Release needs Release files, and still runs only in AC8L/Link705, on a push to main"

# writes: the lines on stdin that give a permission to write, in any form:
# write-all, "contents: write", {contents: write}, with quotes or without.
writes() { grep -v '^ *#' | grep -E "write-all|: *[\"']?write[\"']?[[:space:]]*([,}#]|\$)"; }
outside=$(awk '$0=="  release:"{on=1;next} on&&/^  [^ #]/{on=0} !on' "$wf" | writes)
[ -z "$outside" ] || fail "another job than the release may write: $outside"
[ "$(job release | writes)" = '      contents: write' ] || fail "the release job may write other than contents: $(job release | writes)"
ok "only the release job may write"

[ "$(grep -v '^ *#' "$wf" | grep -c RELEASE_WITHOUT_PACKAGES)" = 2 ] && grep -q -x '          ALLOW_MISSING: \${{ vars.RELEASE_WITHOUT_PACKAGES }}' <<<"$f" ||
  fail "RELEASE_WITHOUT_PACKAGES is read elsewhere than in the condition and the environment of Release files"
grep -q -x '          PACKAGES: \${{ needs.packages.result }}' <<<"$f" || fail "Release files is not told how the packages job ended"
ok "the variable reaches a script through the environment only, and so does the packages job's end"

# release-files.sh names the commit and reads VERSION and the build scripts.
[ "$(awk '/^    steps:$/{on=1;next} on&&/^      - /{print;exit}' <<<"$f" | sed 's/@.*//')" = "      - uses: actions/checkout" ] ||
  fail "Release files does not begin with a checkout"
ok "Release files begins with a checkout: release-files.sh needs the commit"

# downloads JOB: the inputs of its download steps, a line for each step.
downloads() {
  job "$1" | awk '/^      - /{if(l!="")print l; l=""; on=/actions\/download-artifact@/; next}
    on&&/^          [a-z-]+: /{sub(/^ +/,"");l=l (l==""?"":", ") $0} END{if(l!="")print l}'
}
[ "$(downloads files)" = "pattern: link705-image*, path: from-jobs/image, merge-multiple: true
pattern: link705-packages-*, path: from-jobs/packages, merge-multiple: true
pattern: link705-package-sources-*, path: from-jobs/sources" ] || fail "Release files downloads: $(downloads files)"
[ "$(downloads release)" = "name: link705-image, path: dist
name: link705-release-files, path: release-files" ] || fail "the release job downloads: $(downloads release)"
kept() { job "$1" | grep '^          retention-days:'; }
grep -q -x '          name: link705-release-files' <<<"$f" && grep -q -x '          path: release-files/\*' <<<"$f" &&
  [ -n "$(kept image)" ] && [ "$(kept files)" = "$(kept image)" ] || fail "Release files does not keep release-files/* as long as the image"
ok "Release files takes the image, the packages and each job's sources; Release takes the image and what Release files left"

# as_github DIR SCRIPT: a step's lines in DIR. GitHub leaves pipefail out where
# a step names no shell, so flags has it or not.
flags='-e -o pipefail'
as_github() { (cd "$1" && PATH="$tmp/bin:$PATH" bash --noprofile --norc $flags "$2") > "$tmp/said" 2>&1; }
mkdir "$tmp/bin"
command -v sha256sum >/dev/null || { printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$tmp/bin/sha256sum"; chmod +x "$tmp/bin/sha256sum"; }
sums_of() { (cd "$1" && shift && PATH="$tmp/bin:$PATH" sha256sum "$@"); }

# The step that puts the release together, with a stand-in for the script.
step_run files "Put the release together" > "$tmp/together.sh"
[ -s "$tmp/together.sh" ] || fail "the step Put the release together could not be read out of the workflow"
mkdir -p "$tmp/files/packaging/release"
echo 1.4-beta1 > "$tmp/files/VERSION"
cat > "$tmp/files/packaging/release/release-files.sh" <<'S'
printf '%s\n' "$@" > asked
[ ! -e refuse ] || { echo "release-files: refused" >&2; exit 1; }
mkdir release-files
echo "the sums" > release-files/SHA256SUMS
echo "the packages' section" > release-files/notes-packages.md
echo "a.deb 12 bytes"
S
together() {
  rm -rf "${tmp:?}/files/release-files"; : > "$tmp/summary"
  GITHUB_STEP_SUMMARY="$tmp/summary" ALLOW_MISSING=$1 PACKAGES=${2-success} as_github "$tmp/files" "$tmp/together.sh"
}
plain="--version 1.4-beta1 --image from-jobs/image --packages from-jobs/packages --sources from-jobs/sources --out release-files"
for flags in '-e -o pipefail' '-e'; do
  for value in '' false 1 TRUE true; do
    together "$value" || fail "putting the release together with ALLOW_MISSING='$value': $(cat "$tmp/said")"
    want=$plain; [ "$value" != true ] || want="$plain --allow-missing"
    [ "$(tr '\n' ' ' < "$tmp/files/asked")" = "$want " ] || fail "ALLOW_MISSING='$value' gives: $(cat "$tmp/files/asked")"
  done
  # Packages that were not built are not asked for; a failed job's are.
  for ended in skipped failure cancelled Skipped ''; do
    together '' "$ended" || fail "putting the release together after packages '$ended': $(cat "$tmp/said")"
    want=$plain; [ "$ended" != skipped ] || want="$plain --allow-missing"
    [ "$(tr '\n' ' ' < "$tmp/files/asked")" = "$want " ] || fail "packages '$ended' gives: $(cat "$tmp/files/asked")"
  done
  for line in "a.deb 12 bytes" "the sums" "the packages' section"; do
    grep -q -x -F "$line" "$tmp/summary" || fail "the run's summary lacks: $line"
  done
  : > "$tmp/files/refuse"
  together true && fail "a refusal of release-files.sh is passed over"
  rm "$tmp/files/refuse"
done
ok "Put the release together: a package may be missing only for exactly true, or when the packages job was skipped; the summary has the files, the sums and the notes; a refusal fails the job"

# The publishing step, with a gh that writes down what it is given.
step_run release "Publish the release" > "$tmp/publish.sh"
grep -q 'gh release create' "$tmp/publish.sh" || fail "the publishing step could not be read out of the workflow"
cat > "$tmp/bin/gh" <<'S'
#!/bin/sh
printf '%s\n' "$@" > "$GH_LOG"
while [ "$#" -gt 0 ]; do
  case "$1" in
    dist/*) [ -f "$1" ] || exit 1 ;;
    --notes-file) cp "$2" "$GH_LOG.notes" ;;
  esac
  shift
done
S
chmod +x "$tmp/bin/gh"
v=1.4-beta1 img=link705-1.4-beta1.img.xz upd=link705-1.4-beta1-update.tar.gz
new=("link705-$v-linux-arm64.deb" "link705-$v-linux-x86_64.AppImage" "link705-$v-package-sources.tar.gz")
p="$tmp/publish" sent="$tmp/gh"
# to_publish [NAME...]: what the two downloads leave, with these package files.
to_publish() {
  local n
  rm -rf "${p:?}" "$sent" "$sent.notes"
  mkdir -p "$p/image" "$p/dist" "$p/release-files"
  echo "$v" > "$p/VERSION"
  echo RPIOS_RELEASE=2026-01-02 > "$p/image/base-image.conf"
  echo "the image" > "$p/dist/$img"; echo "the update file" > "$p/dist/$upd"
  sums_of "$p/dist" "$img" "$upd" > "$p/dist/SHA256SUMS"
  cp "$p/dist/SHA256SUMS" "$p/release-files/SHA256SUMS"
  : > "$p/release-files/notes-packages.md"
  for n in "$@"; do
    echo "file $n" > "$p/release-files/$n"
    sums_of "$p/release-files" "$n" >> "$p/release-files/SHA256SUMS"
  done
  [ "$#" -eq 0 ] || printf '### The packages\n\nTheir last line.\n' > "$p/release-files/notes-packages.md"
}
publish() {
  GH_LOG="$sent" GH_TOKEN=x GITHUB_RUN_NUMBER=57 GITHUB_REPOSITORY=AC8L/Link705 \
    GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 as_github "$p" "$tmp/publish.sh"
}
# given FILE...: the arguments of gh, for these files.
given() {
  printf '%s\n' release create "v$v-build.57" "$@" --target 0123456789abcdef0123456789abcdef01234567 \
    --title "Link705 $v (build 57)" --notes-file notes.md --prerelease
}
to_publish
cat > "$tmp/todays" <<'EOF'
Link705 **1.4-beta1**, built from 0123456789ab. Raspberry Pi OS Lite (64-bit) 2026-01-02 is inside the image: there is nothing else to download.

### Install
1. Download `link705-1.4-beta1.img.xz` below.
2. Flash it with Raspberry Pi Imager: *Choose OS → Use custom*. Imager 2 offers no OS customisation for a custom image, and none is needed.
3. Boot the Pi. It restarts once by itself at the end of its first boot.
4. Join the Wi-Fi network `Link-705` (password `abcdefgh`, change it on the Wi-Fi page) and open http://10.42.0.1.
5. Install qFT8 from the card's qFT8 page.

SSH is off and the card has no password: everything is done from its pages. To log in, press **Generate** on the card's SSH page: it makes a password for user `pi`, shows it **once**, and switches SSH on.

Already running Raspberry Pi OS Lite (64-bit)? Install or update over SSH instead:
`curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash`
(it builds from the git repository and needs nothing from this release).

Full instructions: [README](https://github.com/AC8L/Link705#quick-start).

EOF
{
  sum=$(sums_of "$p/dist" "$img") usum=$(sums_of "$p/dist" "$upd")
  printf 'SHA-256 of the image: `%s`\n\n' "${sum%% *}"
  printf 'Cards on 1.3 or later update from their Update page, with `%s` (the Link705 software only; the card'\''s settings are kept). SHA-256 of the update file: `%s`\n\n' "$upd" "${usum%% *}"
  echo "qFT8 is not included in the image: it is © Luis Quesada Torres (https://qft8.com), and the card downloads it when you press Install."
} >> "$tmp/todays"
{ cat "$tmp/todays"; printf '\n### The packages\n\nTheir last line.\n'; } > "$tmp/longer"

for flags in '-e -o pipefail' '-e'; do
  to_publish "${new[@]}"
  echo "not in the list" > "$p/release-files/stray.deb"
  publish || fail "publishing failed: $(cat "$tmp/said")"
  given "dist/$img" "dist/$upd" dist/SHA256SUMS "${new[@]/#/dist/}" | cmp -s - "$sent" || fail "gh was given: $(cat "$sent")"
  cmp -s "$p/release-files/SHA256SUMS" "$p/dist/SHA256SUMS" || fail "the published SHA256SUMS is not that of Release files"
  cmp -s "$tmp/longer" "$sent.notes" || fail "the notes with packages: $(diff "$tmp/longer" "$sent.notes")"
done
ok "publish: SHA256SUMS and every file it names are attached, each once, the card's three first"
ok "publish: tag v1.4-beta1-build.<n>, a pre-release; the notes are today's, then the packages' section"

for flags in '-e -o pipefail' '-e'; do
  to_publish
  publish || fail "publishing without packages failed: $(cat "$tmp/said")"
  given "dist/$img" "dist/$upd" dist/SHA256SUMS | cmp -s - "$sent" || fail "without packages gh was given: $(cat "$sent")"
  cmp -s "$tmp/todays" "$sent.notes" || fail "the notes without packages: $(diff "$tmp/todays" "$sent.notes")"
done
ok "publish: no packages: the three files and today's notes, nothing more"

# spoil WHAT: one thing wrong with what the downloads left.
spoil() {
  local list="$p/release-files/SHA256SUMS"
  case "$1" in
    "a damaged package") echo x >> "$p/release-files/${new[1]}" ;;
    "a missing package") rm "$p/release-files/${new[2]}" ;;
    "a damaged image") echo x >> "$p/dist/$img" ;;
    "a damaged update file") echo x >> "$p/dist/$upd" ;;
    "a missing update file") rm "$p/dist/$upd" ;;
    "a list without the image") grep -v "$img" "$list" > "$tmp/list"; cp "$tmp/list" "$list" ;;
    "a package without its sum") sed "s/^[0-9a-f]*  ${new[0]}\$/none  ${new[0]}/" "$list" > "$tmp/list"; cp "$tmp/list" "$list" ;;
    "no list") rm "$list" ;;
    "no notes") rm "$p/release-files/notes-packages.md" ;;
    *) fail "nothing is known of $1" ;;
  esac
}
for flags in '-e -o pipefail' '-e'; do
  for what in "a damaged package" "a missing package" "a damaged image" "a damaged update file" "a missing update file" \
    "a list without the image" "a package without its sum" "no list" "no notes"; do
    to_publish "${new[@]}"
    spoil "$what"
    publish && fail "$what is published"
    [ ! -e "$sent" ] || fail "$what: gh was called"
  done
done
ok "publish: a damaged or missing file: gh is never called"

# The test job runs every folder of Python tests. The packages' shell tests are
# part of make test-sh and run there.
for d in web/tests tci/tests station/tests; do
  job test | grep -q -x -E "        (  |run: )python -m pytest -q $d" || fail "the test job does not run $d"
done
job test | grep -q 'packaging/' && fail "the test job runs the packages' shell tests a second time"
make -C "$here/.." -n test-sh | grep -q -F 'for t in packaging/appimage/*_test.sh packaging/deb/*_test.sh; do bash $t || exit 1; done' || fail "make test-sh does not run the packages' shell tests"
ok "the test job runs the web, TCI server and station tests; the packages' shell tests run with make test-sh"

# The deciding step itself, run as GitHub runs it (bash -e -o pipefail) in a
# made-up repository: main, a pull request's merge commit, a push.
if command -v git >/dev/null 2>&1; then
  echo "$c" | awk '/^        run: \|$/{on=1;next} on&&/^          /{print substr($0,11);next} on&&/^ *$/{print "";next} on{exit}' > "$tmp/step.sh"
  grep -q 'build=true' "$tmp/step.sh" || fail "the deciding step could not be read out of the workflow"
  r="$tmp/repo"; mkdir -p "$r/scripts" "$r/docs" "$r/web"
  g() { git -C "$r" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
  g init -q -b main
  cp "$here/docs-only.sh" "$r/scripts/docs-only.sh"
  echo 1.3.2 > "$r/VERSION"; echo a > "$r/README.md"; echo a > "$r/docs/a.md"; echo a > "$r/web/app.py"; echo a > "$r/scripts/x.sh"
  g add -A; g commit -q -m base; base=$(g rev-parse HEAD)
  # decide EVENT BEFORE: prints the step's outputs, on one line, for the
  # commit checked out.
  decide() {
    : > "$tmp/out"; : > "$tmp/summary"
    ( cd "$r" && EVENT=$1 BEFORE=$2 GITHUB_OUTPUT="$tmp/out" GITHUB_STEP_SUMMARY="$tmp/summary" \
        bash --noprofile --norc -e -o pipefail "$tmp/step.sh" >/dev/null 2>&1 ) || { echo "step failed"; return; }
    tr '\n' ' ' < "$tmp/out" | sed 's/ $//'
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
  [ "$(decide pull_request '')" = "build=false docs=true" ] || fail "a pull request that is documentation only: $(decide pull_request '')"
  grep -q "documentation only" "$tmp/summary" || fail "the run's summary does not say documentation only"
  [ "$(decide push "$base")" = "build=false docs=false" ] || fail "a push that leaves VERSION as it was: $(decide push "$base")"
  grep -q "VERSION is as it was" "$tmp/summary" || fail "the run's summary does not say that VERSION is as it was"
  [ "$(decide workflow_dispatch '')" = "build=true docs=false" ] || fail "a run by hand does not build"
  [ "$(decide push 0000000000000000000000000000000000000000)" = "build=true docs=false" ] || fail "a push with no commit before it does not build"
  [ "$(decide push '')" = "build=true docs=false" ] || fail "a push with an unknown commit before it does not build"
  rm "$r/scripts/docs-only.sh"
  [ "$(decide pull_request '')" = "build=true docs=false" ] || fail "without scripts/docs-only.sh a pull request does not build"
  g checkout -q -- scripts/docs-only.sh
  g checkout -q --detach "$base"
  [ "$(decide pull_request '')" = "build=true docs=false" ] || fail "a pull request that git cannot compare does not build: $(decide pull_request '')"
  ok "documentation only: a pull request builds nothing and is alone to say docs=true, its merge releases nothing; a run by hand and a doubt build"

  merge_of code <<'S'
echo b > README.md; echo b > web/app.py
S
  [ "$(decide pull_request '')" = "build=true docs=false" ] || fail "a pull request that changes a page does not build"
  [ "$(decide push "$base")" = "build=false docs=false" ] || fail "a push that changes a page but not VERSION: $(decide push "$base")"
  merge_of moved <<'S'
git mv scripts/x.sh docs/x.sh
S
  [ "$(decide pull_request '')" = "build=true docs=false" ] || fail "a pull request that moves a script into docs/ does not build"
  merge_of release <<'S'
echo b > web/app.py; echo 1.3.3 > VERSION
S
  [ "$(decide pull_request '')" = "build=true docs=false" ] || fail "a pull request with a new VERSION does not build"
  [ "$(decide push "$base")" = "build=true docs=false" ] || fail "a push with a new VERSION does not build"
  merge_of bump <<'S'
echo b > docs/a.md; echo 1.3.3 > VERSION
S
  [ "$(decide pull_request '')" = "build=true docs=false" ] || fail "a pull request with documentation and a new VERSION does not build"
  [ "$(decide push "$base")" = "build=true docs=false" ] || fail "a push with documentation and a new VERSION does not build"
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

# Go in CI: setup-go reads only the "go" line of go.mod, the oldest Go the
# source builds with, so it is told the toolchain line's version.
grep -q 'go-version-file' "$wf" && fail "a job gives setup-go go.mod, whose go line is not the pinned Go"
for j in test image; do
  job "$j" | grep -q "go-version: \${{ steps.go.outputs.version }}" || fail "the $j job does not give setup-go the pinned version"
  step=$(job "$j" | grep -A1 'id: go$' | sed -n 's/^ *run: //p')
  got=$(cd "$here/.." && GITHUB_OUTPUT=/dev/stdout bash -e -c "$step") || fail "the $j job's step that reads the pinned Go fails"
  [ "$got" = "version=$(sed -n 's/^toolchain go//p' "$here/../go.mod")" ] || fail "the $j job would install Go '$got'"
  # Without the pin the step fails: setup-go given nothing takes any Go there is.
  (cd / && GITHUB_OUTPUT=/dev/null bash -e -c "$step") >/dev/null 2>&1 && fail "the $j job goes on without a pinned Go"
done
ok "the tests and the image are built with the Go of go.mod's toolchain line"
finished=yes
