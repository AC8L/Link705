#!/usr/bin/env bash
# Every build is pinned, and the pins agree: go.mod's toolchain line,
# deploy/go.sha256 and the golang image of deploy/build-images.conf name one
# Go; every image a build runs in has a digest; every action in the workflows
# is a commit. Also pinned-image.sh, the reader of deploy/build-images.conf.
# What to do when this fails: docs/development.md, "What is pinned".
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"
script="$here/pinned-image.sh"
tmp="$(mktemp -d)" && [ -d "$tmp" ] || exit 1
trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/pinned-image.sh is missing"

hex=$(printf '0%.0s' $(seq 64))
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
printf 'A=debian:trixie@sha256:%s\nB=owner/name@sha256:%s\n' "$hex" "$hex" > "$tmp/conf"
run A "$tmp/conf"; [ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "debian:trixie@sha256:$hex" ] || fail "A: exit $rc: $(cat "$tmp/err")"
run B "$tmp/conf"; [ "$rc" -eq 0 ] && [ "$(cat "$tmp/stdout")" = "owner/name@sha256:$hex" ] || fail "B: exit $rc: $(cat "$tmp/err")"
ok "pinned-image.sh prints the image of a name"

for value in debian:trixie "debian:trixie@sha256:${hex%?}" "debian:trixie@sha256:${hex}0" "debian:trixie@sha256:${hex%?}G" \
  "\$(touch $tmp/ran)@sha256:$hex" "debian:trixie @sha256:$hex" "--privileged@sha256:$hex x" "Debian@sha256:$hex" ''; do
  printf 'A=%s\n' "$value" > "$tmp/conf"; run A "$tmp/conf"
  [ "$rc" -eq 2 ] && [ ! -s "$tmp/stdout" ] || fail "'$value' was taken: exit $rc: $(cat "$tmp/stdout")"
done
printf 'A=x@sha256:%s\nA=y@sha256:%s\n' "$hex" "$hex" > "$tmp/conf"; run A "$tmp/conf"
[ "$rc" -eq 2 ] || fail "a name that is there twice: exit $rc"
run C "$tmp/conf"; [ "$rc" -eq 2 ] || fail "a name that is not there: exit $rc"
run A "$tmp/none"; [ "$rc" -eq 2 ] || fail "no file: exit $rc"
run; [ "$rc" -eq 2 ] || fail "no name: exit $rc"
[ ! -e "$tmp/ran" ] || fail "a value was run"
ok "a value without a full digest, a name missing or twice, or no file is refused (exit 2), and nothing in the file is run"

go=$(bash "$here/pinned-go.sh") || fail "go.mod does not pin its Go"
for name in DEBIAN GOLANG BINFMT UBUNTU; do
  bash "$script" $name >"$tmp/$name" || fail "deploy/build-images.conf: $name"
done
[ "$(grep -c -v -E '^[A-Z]+=[^ ]+$' "$repo/deploy/build-images.conf")" -eq 0 ] || fail "deploy/build-images.conf has a line that is not NAME=image"
ok "deploy/build-images.conf is well formed"

golang=$(cat "$tmp/GOLANG")
case "$golang" in
  "golang:${go#go}-"*@*) ;;
  *) fail "the golang image is $golang and go.mod's toolchain is $go" ;;
esac
archive=$(bash "$here/pinned-go.sh" --archive) || fail "deploy/go.sha256 is not the archive of $go"
[ "${archive%% *}" = "$go.linux-arm64.tar.gz" ] || fail "deploy/go.sha256 names ${archive%% *}, not that of $go"
ok "go.mod, deploy/go.sha256 and the golang image name one Go: $go"

sources="$repo/packaging/common/sources.conf"
[ -f "$sources" ] || fail "packaging/common/sources.conf is missing"
for t in linux-arm64 linux-amd64 darwin-arm64; do
  read -r _ version url sum <<<"$(grep "^go-$t " "$sources")"
  [ "$version" = "${go#go}" ] && [ "$url" = "https://go.dev/dl/$go.$t.tar.gz" ] || fail "sources.conf has go-$t $version $url, and go.mod's toolchain is $go"
  [ $t != linux-arm64 ] || [ "$sum" = "${archive#* }" ] || fail "go-linux-arm64 of sources.conf and deploy/go.sha256 have two checksums"
done
ok "the Go archives of packaging/common/sources.conf are $go too"

# unpinned <file...>: every "docker run", "create" or "pull" whose image is
# neither written with a digest nor a variable of a file that reads
# deploy/build-images.conf. An option this does not know and that has its value
# after a space is reported too: add it to the list.
unpinned() {
  local f
  for f in "$@"; do
    awk -v file="$f" '
      /^[ \t]*#/ { next }
      { line = line $0; if (sub(/\\$/, " ", line)) next; all[++n] = line; line = "" }
      END {
        for (i = 1; i <= n; i++) if (all[i] ~ /pinned-image\.sh|build-images\.conf/) reads = 1
        for (i = 1; i <= n; i++) {
          s = all[i]
          while (match(s, /docker +(run|create|pull) /)) {
            s = substr(s, RSTART + RLENGTH); t = s
            while (gsub(/\$+\([^()]*\)/, "X", t)) ;
            k = split(t, w, /[ \t]+/); image = ""
            for (j = 1; j <= k; j++) {
              if (w[j] == "") continue
              if (w[j] ~ /^(-v|-e|-w|-u|--volume|--env|--workdir|--user|--platform|--name|--network|--mount|--entrypoint)$/) { j++; continue }
              if (w[j] ~ /^-/) continue
              # An array of more options; one that is the last word is found.
              if (w[j] ~ /^"?\$\{[A-Za-z_]+\[@\]/) continue
              image = w[j]; break
            }
            gsub(/["\047]/, "", image)
            if (image ~ /@sha256:[0-9a-f]+$/ && length(image) - index(image, "@sha256:") == 71) continue
            good = 0
            if (image ~ /^\$+[({]?[A-Za-z_]+[)}]?$/ && reads) {
              good = 1; v = image; gsub(/[^A-Za-z_]/, "", v)
              for (j = 1; j <= n; j++)
                if (all[j] ~ ("(^|[ \t;])" v "=[\"\047]?[a-z]") && all[j] !~ /@sha256:/) good = 0
            }
            if (!good) print file ": " image
          }
        }
      }' "$f"
  done
}
# The check itself, on files that must be found and files that must not.
d="debian:trixie@sha256:$hex"
bad() { printf '%s\n' "$1" > "$tmp/case"; [ -n "$(unpinned "$tmp/case")" ] || fail "not found: $1"; }
good() { printf '%s\n' "$1" > "$tmp/case"; [ -z "$(unpinned "$tmp/case")" ] || fail "found: $(unpinned "$tmp/case") in: $1"; }
bad 'docker run --rm debian:trixie true'
bad 'docker run --rm -v "$a":/b \
  -e U="$(id -u)" \
  "golang:$v-trixie" bash -c true'
bad 'docker run --privileged --rm tonistiigi/binfmt --install arm64'
bad 'docker run "debian@sha256:0123" true'
bad 'docker run "$image" true'
bad '# pinned-image.sh
docker run "$image" true'
bad 'x=$(bash pinned-image.sh DEBIAN)
image=debian:trixie
docker run "$image" true'
bad 'docker pull debian'
bad '# pinned-image.sh
docker run --rm "${more[@]}"'
bad '# pinned-image.sh
docker run ${more[@]+"${more[@]}"} debian:trixie true'
good "docker run --rm -e U=\"\$(id -u)\" $d true"
good 'image=$(bash scripts/pinned-image.sh DEBIAN) || exit 2
docker run --rm --platform linux/arm64 -v "$(cd x && pwd)":/x \
  "$image" bash -c true'
good '# docker run debian:trixie'
good 'image=$(bash scripts/pinned-image.sh DEBIAN) || exit 2
docker run --rm -e A ${more[@]+"${more[@]}"} \
  "$image" bash -c "$inside"'
files=("$repo/Makefile")
while IFS= read -r f; do files+=("$f"); done < <(find "$repo/scripts" "$repo/image" "$repo/packaging" -type f ! -name '*_test.sh' ! -name '*.png')
grep -l 'docker run' "${files[@]}" | grep -q 'docker-build.sh' || fail "setup: image/docker-build.sh is not looked at"
found=$(unpinned "${files[@]}")
[ -z "$found" ] || fail "an image without a digest: $found"
ok "no docker run in scripts/, image/, packaging/ or the Makefile names an image without a digest"

# loose <file...>: every "uses:" that is neither a 40-digit commit with its
# release beside it nor a workflow of this repository.
loose() {
  grep -H -n -E '^[ -]*uses:' "$@" |
    grep -v -E 'uses: [A-Za-z0-9._-]+/[A-Za-z0-9._/-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$' |
    grep -v -E 'uses: \./\.github/workflows/[A-Za-z0-9_-]+\.yml$'
}
c=$(printf '0%.0s' $(seq 40))
for u in "a/b@$c # v1.2.3" ./.github/workflows/packages.yml; do
  echo "    uses: $u" > "$tmp/case"; [ -z "$(loose "$tmp/case")" ] || fail "uses: $u was refused"
done
for u in "a/b@v1" "a/b@$c" "a/b@${c%?} # v1.2.3" ./.github/actions/x ./.github/workflows/../x.yml \
  "a/b/.github/workflows/x.yml@main" "./.github/workflows/x.yml@main" "docker://alpine:3"; do
  echo "  - uses: $u" > "$tmp/case"; [ -n "$(loose "$tmp/case")" ] || fail "uses: $u was taken"
done
grep -q -E '^[ -]*uses:' "$repo"/.github/workflows/* || fail "no uses: line in the workflows"
found=$(loose "$repo"/.github/workflows/*)
[ -z "$found" ] || fail "an action that is not a commit with its release beside it: $found"
ok "every action in the workflows is a 40-digit commit, with its release as a comment, or a workflow of this repository"

echo "all pins tests passed"
