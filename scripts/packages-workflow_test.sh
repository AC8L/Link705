#!/usr/bin/env bash
# Tests for .github/workflows/packages.yml, which builds the install packages:
# its text, and its shell steps, run with pretend build scripts. No test
# builds anything or uses the network.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wf="$here/../.github/workflows/packages.yml"
image_wf="$here/../.github/workflows/build-image.yml"
# bash 3.2 ends a script for an unset name with $? 0 in the trap.
finished=no tmp=
clean_up() {
  [ -z "$tmp" ] || rm -rf "${tmp:?}"
  [ "$finished" = yes ] || exit 1
}
trap clean_up EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no folder to work in"

[ -f "$wf" ] || fail ".github/workflows/packages.yml is missing"

jobs='linux-arm64 linux-amd64 mac'
target_of() { case "$1" in mac) echo darwin-arm64 ;; *) echo "$1" ;; esac; }
kinds_of() { case "$1" in mac) echo mac ;; *) echo deb appimage ;; esac; }
runner_of() {
  case "$1" in
    linux-arm64) echo ubuntu-24.04-arm ;;
    linux-amd64) echo ubuntu-24.04 ;;
    mac) echo macos-15 ;;
  esac
}
# code FILE: the file without its comment lines.
code() { grep -v -E '^ *#' "$1"; }
# job NAME: a job's lines.
job() { awk -v n="  $1:" '$0==n{on=1;next} on&&/^  [^ #]/{exit} on' "$wf"; }
# step JOB NAME: a step's lines.
step() { job "$1" | awk -v n="      - name: $2" '$0==n{on=1;print;next} on&&/^      - /{exit} on'; }
# shell_of JOB NAME: the shell lines of a step's "run: |".
shell_of() {
  step "$1" "$2" | awk '/^        run: \|$/{on=1;next} on&&/^          /{print substr($0,11);next} on&&/^ *$/{print "";next} on{exit}'
}
# value JOB NAME: a name of the job's env.
value() { job "$1" | awk '/^    env:$/{on=1;next} on&&!/^      /{exit} on' | sed -n "s/^      $2: //p"; }

programs='Build the programs' packages='Build and test the packages'
attach='Attach the packages to this run' sources='Keep the sources'
attach_sources='Attach the sources to this run'

[ "$(code "$wf" | awk '/^on:/{on=1} on&&/^[a-z]/&&!/^on:/{exit} on&&NF')" = 'on:
  workflow_call:' ] || fail "something else than a call starts it, or the call takes something"
[ "$(code "$wf" | awk '/^permissions:/{on=1} on&&/^[a-z]/&&!/^permissions:/{exit} on&&NF')" = 'permissions:
  contents: read' ] || fail "its permissions are not contents: read alone"
[ "$(code "$wf" | grep -c 'permissions:')" = 1 ] || fail "a job has permissions of its own"
code "$wf" | grep -q -E 'write|secrets|github\.token' && fail "it names a write permission, a secret or the token"
ok "it is only called, never started by itself, and has no write permission"

[ "$(code "$wf" | awk '/^jobs:/{on=1;next} on' | sed -n 's/^  \([^ ].*\):$/\1/p' | tr '\n' ' ')" = "$jobs " ] || fail "the jobs are not $jobs"
for j in $jobs; do
  job "$j" | grep -q -x "    runs-on: $(runner_of "$j")" || fail "$j does not run on $(runner_of "$j")"
  job "$j" | grep -q -x '    timeout-minutes: 45' || fail "$j has no limit of 45 minutes"
  job "$j" | grep -q -E '^    (if|needs|continue-on-error):' && fail "$j waits for something, or its failure is passed over"
done
code "$wf" | grep -q -E 'continue-on-error|always\(\)|failure\(\)' && fail "a failure is passed over"
ok "the three jobs have their runners and a limit of 45 minutes"

# Without "shell: bash" GitHub runs a step without pipefail.
code "$wf" | awk '/^defaults:/{on=1} on&&NF{print} on&&/shell:/{exit}' > "$tmp/defaults"
[ "$(cat "$tmp/defaults")" = 'defaults:
  run:
    shell: bash' ] || fail "the steps are not run by bash with pipefail"
[ "$(code "$wf" | grep -c 'shell:')" = 1 ] || fail "a step has a shell of its own"
for j in $jobs; do
  [ "$(value "$j" TARGET)" = "$(target_of "$j")" ] || fail "$j: TARGET is $(value "$j" TARGET)"
  [ "$(value "$j" PROGRAMS)" = "bin/packages/$(target_of "$j")" ] || fail "$j: PROGRAMS is $(value "$j" PROGRAMS)"
  [ "$(value "$j" KINDS)" = "$(kinds_of "$j")" ] || fail "$j: KINDS is $(value "$j" KINDS)"
  [ "$(job "$j" | sed -n 's/^      - name: //p')" = "$programs
$packages
$attach
$sources
$attach_sources" ] || fail "$j does not have the five steps in their order"
  [ "$(job "$j" | grep -c '^      - ')" = 6 ] || fail "$j has a step beside the checkout and those five"
  job "$j" | grep '^      - ' | sed -n 1p | grep -q 'uses: actions/checkout@' || fail "$j does not check out first"
  step "$j" "$programs" | grep -q -x '        id: programs' || fail "$j: the programs' step has no id"
  shell_of "$j" "$programs" | grep -q -F 'packaging/common/build-programs.sh "$TARGET" "$PROGRAMS"' || fail "$j does not build its programs"
  for s in "$packages" "$attach" "$sources" "$attach_sources"; do
    step "$j" "$s" | grep -q -x "        if: steps.programs.outputs.ready == 'true'" || fail "$j: '$s' also runs after a \"not yet\""
  done
  for s in "$programs" "$packages" "$sources"; do
    [ -n "$(shell_of "$j" "$s")" ] || fail "$j: '$s' has no shell lines"
    [ "$(shell_of "$j" "$s")" = "$(shell_of linux-arm64 "$s")" ] || fail "'$s' is not the same in $j and linux-arm64"
  done
done
ok "each job builds the programs, then builds and tests its kinds, for its own target"

keep=$(sed -n 's/^          retention-days: //p' "$image_wf")
[ -n "$keep" ] || fail "the image's keep time could not be read"
# uploads JOB STEP NAME FOLDER: the step uploads FOLDER as the artifact NAME.
uploads() {
  local s
  s=$(step "$1" "$2")
  grep -q 'uses: actions/upload-artifact@' <<<"$s" || fail "$1: '$2' uploads nothing"
  grep -q -x "          name: $3" <<<"$s" || fail "$1: '$2' does not name its artifact $3"
  grep -q -x "          path: $4" <<<"$s" || fail "$1: '$2' does not upload $4"
  grep -q -x '          if-no-files-found: ignore' <<<"$s" || fail "$1: '$2' fails when there is no file"
  grep -q -x -F "          retention-days: $keep" <<<"$s" || fail "$1: '$2' is not kept as long as the image"
}
for j in $jobs; do uploads "$j" "$attach" "link705-packages-$(target_of "$j")" dist/packages; done
ok "each job uploads its packages as link705-packages-<TARGET>, kept as long as the image"
for j in $jobs; do
  shell_of "$j" "$sources" | grep -q -F 'packaging/release/keep-sources.sh "$TARGET" "$PROGRAMS" dist/packages dist/package-sources' ||
    fail "$j does not keep its sources"
  uploads "$j" "$attach_sources" "link705-package-sources-$(target_of "$j")" dist/package-sources
done
ok "each job keeps its sources after its tests, with its own target, and uploads them as link705-package-sources-<TARGET>"

bad=$(awk '
  /^ *(- )?run:/ { match($0,/^ */); ind=RLENGTH; inrun=1; if ($0 ~ /\$\{\{/) print NR": "$0; next }
  inrun { match($0,/^ */); if ($0 ~ /^ *$/) next; if (RLENGTH>ind) { if ($0 ~ /\$\{\{/) print NR": "$0 } else inrun=0 }
' "$wf")
[ -z "$bad" ] || fail "a \${{ }} inside a run: block: $bad"
ok "no \${{ }} appears inside a run: block"

names=$(
  { grep -o -E "github\.repository *[=!]= *'[^']*'" "$wf" | sed -E "s/.*'([^']*)'/\1/"
    grep -o -E "github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+" "$wf" | sed 's#github.com/##'
    grep -o -E "[A-Za-z0-9_.-]+/Link705" "$wf"; } | sort -u)
[ -z "$names" ] || [ "$names" = "AC8L/Link705" ] || fail "repository names found: $names"
grep -q -i -E 'IC705|TX500|Emulator' "$wf" && fail "the file names the private repository or the radio"
ok "the file names no repository but AC8L/Link705"

code "$wf" | grep -n -i -E 'brew|pip3? install|npm|apt|curl|wget|go install|cargo|setup-' && fail "a step installs a tool"
used=$(code "$wf" | sed -n 's/^.*uses: //p' | sort -u)
[ "$(wc -l <<<"$used" | tr -d ' ')" = 2 ] || fail "it uses other actions than checkout and upload-artifact: $used"
while IFS= read -r u; do
  grep -q -F "uses: $u" "$image_wf" || fail "$u is not the commit build-image.yml uses"
done <<<"$used"
ok "no step installs an unpinned tool"

# The shell steps, run as GitHub runs them, in a tree of pretend scripts. Each
# script logs its arguments.
tree="$tmp/tree" log="$tmp/log"
export LOG="$log"
script() { mkdir -p "$tree/$(dirname "$1")"; { echo 'echo "${0#packaging/} $*" >> "$LOG"'; cat; } > "$tree/$1"; }
fresh() { rm -rf "${tree:?}"; mkdir -p "$tree"; : > "$log"; : > "$tmp/summary"; }
# run_step JOB NAME: sets rc.
run_step() {
  shell_of "$1" "$2" > "$tmp/step.sh"
  : > "$tmp/output"
  rc=0
  (cd "$tree" && TARGET=$(value "$1" TARGET) PROGRAMS=$(value "$1" PROGRAMS) KINDS=$(value "$1" KINDS) \
    GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" \
    "$BASH" --noprofile --norc -e -o pipefail "$tmp/step.sh") > "$tmp/said" 2>&1 || rc=$?
}
# run_job JOB: its shell steps in their order, as far as GitHub would go.
run_job() {
  run_step "$1" "$programs"
  [ "$rc" -eq 0 ] && grep -q -x 'ready=true' "$tmp/output" || return 0
  run_step "$1" "$packages"
  [ "$rc" -eq 0 ] || return 0
  run_step "$1" "$sources"
}
made() { (cd "$tree" && find dist -type f 2>/dev/null | LC_ALL=C sort); }

for j in $jobs; do
  t=$(target_of "$j")
  fresh
  script packaging/common/build-programs.sh <<<'exit 3'
  for k in $(kinds_of "$j"); do script "packaging/$k/build.sh" <<<'exit 1'; done
  script packaging/release/keep-sources.sh <<<'exit 1'
  run_job "$j"
  [ "$rc" -eq 0 ] || fail "$j: programs that are not yet there fail the job: $(cat "$tmp/said")"
  [ "$(cat "$log")" = "common/build-programs.sh $t bin/packages/$t" ] || fail "$j went on after a \"not yet\": $(cat "$log")"
  grep -q "$t.*not yet" "$tmp/summary" || fail "$j: the summary does not say not yet"
  [ -z "$(made)" ] || fail "$j: there is something to upload: $(made)"

  # The real frames, or any that says so, and a kind with no build.sh.
  for with in yes no; do
    fresh
    script packaging/common/build-programs.sh <<<'exit 0'
    for k in $(kinds_of "$j"); do
      [ "$with" = no ] || script "packaging/$k/build.sh" <<<"echo 'packaging/$k: not yet'"
    done
    run_job "$j"
    [ "$rc" -eq 0 ] || fail "$j: a package that is not yet there fails the job: $(cat "$tmp/said")"
    for k in $(kinds_of "$j"); do
      grep -q "$k.*not yet" "$tmp/summary" || fail "$j: the summary does not say that $k is not yet there"
    done
    [ -z "$(made)" ] || fail "$j: there is something to upload: $(made)"
  done
done
ok "a build that says not yet leaves nothing to upload and the job is green"

for end in 1 2 4; do
  fresh
  script packaging/common/build-programs.sh <<<"exit $end"
  run_job mac
  [ "$rc" -ne 0 ] || fail "build-programs.sh ended with $end and the job is green"
  grep -q ready "$tmp/output" && fail "build-programs.sh ended with $end and its programs are used"
done
ok "programs that do not build fail the job"

# packages_tree: a deb of one file, an AppImage of two, one with a space.
packages_tree() {
  fresh
  script packaging/common/build-programs.sh <<<'exit 0'
  script packaging/deb/build.sh <<<'echo deb > "$3/a.deb"'
  script packaging/appimage/build.sh <<<'echo one > "$3/0 a.AppImage"; echo two > "$3/b.AppImage"'
  script packaging/deb/test.sh <<<'[ -s "$1" ]'
  script packaging/appimage/test.sh <<<'[ -s "$1" ]'
}
packages_tree
run_job linux-amd64
[ "$rc" -eq 0 ] || fail "packages that are built and pass fail the job: $(cat "$tmp/said")"
[ "$(cat "$log")" = 'common/build-programs.sh linux-amd64 bin/packages/linux-amd64
deb/build.sh linux-amd64 bin/packages/linux-amd64 dist/packages
deb/test.sh dist/packages/a.deb
appimage/build.sh linux-amd64 bin/packages/linux-amd64 dist/packages
appimage/test.sh dist/packages/0 a.AppImage
appimage/test.sh dist/packages/b.AppImage' ] || fail "the packages were built and tested so: $(cat "$log")"
[ "$(made | wc -l | tr -d ' ')" = 3 ] || fail "not all files are there to upload: $(made)"
ok "each kind is built, and each file it made is tested by its own test.sh, once"

packages_tree
script packaging/deb/test.sh <<<'exit 1'
run_job linux-amd64
[ "$rc" -ne 0 ] || fail "a package that fails its test passes"
packages_tree
script packaging/appimage/test.sh <<<'case "$1" in *0*) exit 1 ;; esac'
run_job linux-amd64
[ "$rc" -ne 0 ] || fail "the first of two files fails its test and the job is green"
packages_tree
script packaging/deb/build.sh <<<'echo deb > "$3/a.deb"; exit 1'
run_job linux-amd64
[ "$rc" -ne 0 ] || fail "a package that does not build passes"
packages_tree
rm "$tree/packaging/deb/test.sh"
run_job linux-amd64
[ "$rc" -ne 0 ] || fail "a package without a test passes"
packages_tree
script packaging/deb/build.sh <<<'exit 0'
run_job linux-amd64
[ "$rc" -ne 0 ] || fail "a build that made no file and does not say not yet passes"
ok "a package that does not build, makes no file, or fails or lacks its test fails the job"

packages_tree
: > "$log"
mkdir -p "$tree/dist/packages"
run_step linux-arm64 "$sources"
[ "$rc" -eq 0 ] && [ ! -s "$log" ] || fail "without keep-sources.sh the step is not green, or runs something"
[ ! -e "$tree/dist/package-sources" ] || fail "without keep-sources.sh there are sources to upload"
for j in $jobs; do
  t=$(target_of "$j")
  : > "$log"
  # It refuses a folder that is there already.
  script packaging/release/keep-sources.sh <<<'[ $# -eq 4 ] && [ ! -e "$4" ]'
  run_step "$j" "$sources"
  [ "$rc" -eq 0 ] || fail "$j: keep-sources.sh did not get what it needs: $(cat "$tmp/said")"
  [ "$(cat "$log")" = "release/keep-sources.sh $t bin/packages/$t dist/packages dist/package-sources" ] || fail "$j: keep-sources.sh got: $(cat "$log")"
done
script packaging/release/keep-sources.sh <<<'exit 1'
run_step mac "$sources"
[ "$rc" -ne 0 ] || fail "keep-sources.sh failed and the job is green"
ok "without keep-sources.sh that step does nothing and is green; with it, it gets the four arguments in order, and its failure is the job's"

echo "all packages workflow tests passed"
finished=yes
