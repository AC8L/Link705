#!/usr/bin/env bash
# The Python requirements of the install packages are pinned, and the pins of
# requirements.txt, requirements-build.txt and sources.conf agree.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

for f in requirements.txt requirements-build.txt; do [ -f "$here/$f" ] || fail "packaging/common/$f is missing"; done

# pins FILE: its lines as "name version sha256", or a FAIL line for one that
# is anything but one exact version with one hash.
pins() {
  local line re='^([a-z0-9]+)==([0-9]+(\.[0-9]+)*) --hash=sha256:([0-9a-f]{64})$'
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    [[ "$line" =~ $re ]] || { echo "FAIL ${1##*/}: $line"; continue; }
    echo "${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[4]}"
  done < "$1"
}
run=$(pins "$here/requirements.txt") build=$(pins "$here/requirements-build.txt")
all="$run
$build"
bad=$(grep '^FAIL' <<<"$all")
[ -z "$bad" ] || fail "not NAME==VERSION --hash=sha256:...: $bad"
names=$(cut -d' ' -f1 <<<"$run" | LC_ALL=C sort | tr '\n' ' ')
[ "$names" = "blinker click flask itsdangerous jinja2 markupsafe waitress werkzeug " ] || fail "requirements.txt has: $names"
[ "$(cut -d' ' -f1 <<<"$build")" = setuptools ] || fail "requirements-build.txt has: $build"
ok "every requirement is one exact version with a hash, and the eight names are the whole list; requirements-build.txt has setuptools alone"

for p in flask waitress; do
  tested=$(sed -n "s/^$p==//p" "$here/../../web/requirements-dev.txt")
  [ -n "$tested" ] && grep -q "^$p $tested " <<<"$run" || fail "the pages are tested with $p $tested, and requirements.txt has another"
done
ok "Flask and Waitress are the versions the pages are tested with"

while read -r name version sum; do
  line=$(grep "^py-$name " "$here/sources.conf") || fail "sources.conf has no py-$name"
  read -r _ v url s <<<"$line"
  [ "$v" = "$version" ] && [ "$s" = "$sum" ] || fail "$name $version $sum, and sources.conf has: $line"
  if [ "$name" = markupsafe ]; then file=$name-$version.tar.gz; else file=$name-$version-py3-none-any.whl; fi
  [[ "$url" == https://files.pythonhosted.org/packages/*/"$file" ]] || fail "py-$name is not $file of files.pythonhosted.org: $url"
done <<<"$all"
[ "$(grep -c '^py-' "$here/sources.conf")" -eq 9 ] || fail "sources.conf has a py- line that is no requirement"
ok "every requirement has its py- line in sources.conf with the same version and SHA-256, and there is no other py- line"

echo "all requirements tests passed"
