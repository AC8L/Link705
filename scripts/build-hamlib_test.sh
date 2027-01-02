#!/usr/bin/env bash
# Tests for build-hamlib.sh: deploy/hamlib.source is checked before anything
# runs; the source must be at the pinned commit; only aarch64 programs that
# list model 2060 are put in OUT; the model list; an unchanged stamp means
# nothing runs again; without --native docker runs the Debian 13 arm64 image.
# The image is DEBIAN of deploy/build-images.conf (here a made-up one), and a
# changed one builds again. No test builds anything or uses the network: git, docker, make, strip, uname
# and nproc are fakes, and the source's bootstrap and configure are scripts
# the fake git makes. --stream, the second Hamlib, has cases of its own: its
# rigctld can announce itself, with Avahi's client library linked in, whose
# version and copyright notice go beside it (readelf and dpkg-query are fakes
# too, and the notice is a file of the test's).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/build-hamlib.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

[ -f "$script" ] || fail "scripts/build-hamlib.sh is missing"

[ "$(cat "$here/../deploy/hamlib.source")" = 'REPO=https://github.com/AC8L/Hamlib.git
COMMIT=7fb4b57917b9d50cec2aee4f5a040e2f369edbb8' ] || fail "deploy/hamlib.source is not the two pinned lines"
ok "deploy/hamlib.source names the repository and the commit"
grep -q "7fb4b57917b9d50cec2aee4f5a040e2f369edbb8" "$here/../deploy/licenses/THIRD-PARTY-LICENSES.txt" &&
  grep -q 'https://github.com/AC8L/Hamlib' "$here/../deploy/licenses/THIRD-PARTY-LICENSES.txt" &&
  [ "$(sed -n 's/^COMMIT=//p' "$here/../deploy/hamlib.source")" = 7fb4b57917b9d50cec2aee4f5a040e2f369edbb8 ] ||
  fail "THIRD-PARTY-LICENSES.txt does not name the commit and repository of deploy/hamlib.source"
ok "THIRD-PARTY-LICENSES.txt names the source Hamlib is built from"

commit=0123456789012345678901234567890123456789
src="$tmp/hamlib.source"
printf 'REPO=https://example.invalid/Hamlib.git\nCOMMIT=%s\n' "$commit" > "$src"

# The built rigctl: a script (it is run for its listing) whose bytes 18-19,
# in a comment, are the ELF machine field of aarch64 (b7 00) or not.
# program <machine byte> <listing file>
program() {
  printf '#!/bin/sh\n#1234567'
  printf "\\$1\\000\n"
  printf '[ "$1" = -l ] && cat "%s"\nexit 0\n' "$2"
}
cat > "$tmp/listing" <<'EOT'
 Rig #  Mfg                    Model                   Version         Status      Macro
  2060  Lab599                 TX-500MP                20261226.0      Stable      RIG_MODEL_TX500MP
     1  Hamlib                 Dummy                   20231018.0      Stable      RIG_MODEL_DUMMY
  2057  QRP Labs               QMX/QMX+                20250101.0      Stable      RIG_MODEL_QRPLABS_QMX
EOT
grep -v 2060 "$tmp/listing" > "$tmp/listing-old"
program 267 "$tmp/listing" > "$tmp/built"

mkdir -p "$tmp/bin"
fake() { cat > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
# git: init, fetch and checkout are recorded; checkout makes the source tree;
# rev-parse says what $tmp/head holds.
fake git <<EOT
#!/bin/sh
echo "git \$*" >> "$tmp/calls"
dir=.
if [ "\$1" = -C ]; then dir=\$2; shift 2; fi
case "\$1" in
  init) for d; do :; done; mkdir -p "\$d" ;;
  checkout)
    printf '#!/bin/sh\necho bootstrap >> "$tmp/calls"\n' > "\$dir/bootstrap"
    printf '#!/bin/sh\necho "configure \$*" >> "$tmp/calls"\nprintf "%%s\\\\n" "\$@" > "$tmp/args"\nfor a; do case "\$a" in --prefix=*) echo "\${a#--prefix=}" > "$tmp/prefix";; esac; done\n' > "\$dir/configure"
    chmod +x "\$dir/bootstrap" "\$dir/configure"
    echo "GPL text" > "\$dir/COPYING"; echo "LGPL text" > "\$dir/COPYING.LIB" ;;
  rev-parse) cat "$tmp/head" ;;
esac
EOT
fake make <<EOT
#!/bin/sh
echo "make \$*" >> "$tmp/calls"
case " \$* " in *" install "*)
  p=\$(cat "$tmp/prefix"); mkdir -p "\$p/bin"
  for n in rigctl rigctld; do cp "$tmp/built" "\$p/bin/\$n"; chmod 755 "\$p/bin/\$n"; done ;;
esac
EOT
fake strip <<EOT
#!/bin/sh
echo "strip \$*" >> "$tmp/calls"
EOT
fake sync <<EOT
#!/bin/sh
echo "sync stamp=\$([ -e "$tmp/out/.stamp" ] && echo there || echo none) programs=\$([ -s "$tmp/out/rigctl" ] && [ -s "$tmp/out/rigctld" ] && echo there || echo none)" >> "$tmp/calls"
EOT
fake uname <<EOT
#!/bin/sh
cat "$tmp/machine"
EOT
fake nproc <<'EOT'
#!/bin/sh
echo 4
EOT
fake docker <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a in "\$@"; do
  case "\$a" in *:/out)
    d=\${a%:/out}
    for n in rigctl rigctld; do cp "$tmp/built" "\$d/\$n"; chmod 755 "\$d/\$n"; done
    for n in models.txt COPYING COPYING.LIB .stamp; do echo x > "\$d/\$n"; done ;;
  esac
done
EOT
export PATH="$tmp/bin:$PATH"
export HAMLIB_SOURCE="$src"
images="$tmp/build-images.conf"
debian=debian:trixie@sha256:$(printf '1%.0s' $(seq 64))
echo "DEBIAN=$debian" > "$images"
export BUILD_IMAGES="$images"
echo aarch64 > "$tmp/machine"; echo "$commit" > "$tmp/head"; : > "$tmp/calls"
calls() { tr '\n' '|' < "$tmp/calls"; }
# run <args...>: exit status in $rc.
run() { bash "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?; }
# empty <dir>: nothing was put in OUT.
empty() { [ -z "$(ls -A "$1" 2>/dev/null)" ]; }

bad="$tmp/bad.source"
for text in "COMMIT=$commit" "REPO=https://example.invalid/x.git" "REPO=https://example.invalid/x.git
COMMIT=7fb4b57" "REPO=https://example.invalid/x.git
COMMIT=${commit%?}g" "REPO=https://example.invalid/x.git
COMMIT=${commit}0"; do
  printf '%s\n' "$text" > "$bad"
  HAMLIB_SOURCE="$bad" run --native "$tmp/out-bad"
  [ "$rc" -eq 2 ] || fail "source '$text': exit $rc, not 2"
done
for text in "DEBIAN=debian:trixie" "GOLANG=$debian" "DEBIAN=${debian%?}"; do
  printf '%s\n' "$text" > "$tmp/bad.images"
  BUILD_IMAGES="$tmp/bad.images" run "$tmp/out-bad"
  [ "$rc" -eq 2 ] || fail "images '$text': exit $rc, not 2"
done
run "$tmp/out-bad" extra
[ "$rc" -eq 2 ] || fail "a second argument gave exit $rc, not 2"
[ ! -s "$tmp/calls" ] || fail "something ran for a refused call: $(calls)"
[ ! -e "$tmp/out-bad" ] || fail "OUT was made for a refused call"
ok "a hamlib.source without REPO or a 40-digit COMMIT, an image without a digest, or an extra argument, is refused (exit 2), nothing run"

echo ffffffffffffffffffffffffffffffffffffffff > "$tmp/head"
run --native "$tmp/out"
[ "$rc" -eq 1 ] || fail "source at another commit: exit $rc, not 1"
grep -q "$commit" "$tmp/err" || fail "another commit: the pin is not named: $(cat "$tmp/err")"
grep -q -E '^(bootstrap|configure|make)' "$tmp/calls" && fail "another commit: the build ran: $(calls)"
empty "$tmp/out" || fail "another commit: files in OUT"
echo "$commit" > "$tmp/head"
ok "a fetched source that is not at COMMIT fails (exit 1), building nothing"

program 076 "$tmp/listing" > "$tmp/built"
run --native "$tmp/out"
[ "$rc" -eq 1 ] || fail "x86-64 programs: exit $rc, not 1: $(cat "$tmp/err")"
grep -q aarch64 "$tmp/err" || fail "x86-64 programs: not said: $(cat "$tmp/err")"
empty "$tmp/out" || fail "x86-64 programs: put in OUT: $(ls -A "$tmp/out")"
ok "a built rigctl that is not an aarch64 ELF file is never put in OUT (exit 1)"

program 267 "$tmp/listing-old" > "$tmp/built"
run --native "$tmp/out"
[ "$rc" -eq 1 ] || fail "no model 2060: exit $rc, not 1"
grep -q 2060 "$tmp/err" || fail "no model 2060: not said: $(cat "$tmp/err")"
empty "$tmp/out" || fail "no model 2060: files in OUT"
ok "a rigctl -l listing without model 2060 fails (exit 1)"

program 267 "$tmp/listing" > "$tmp/built"
: > "$tmp/calls"
run --native "$tmp/out"
[ "$rc" -eq 0 ] || fail "native build: exit $rc: $(cat "$tmp/err")"
[ -s "$tmp/err" ] && fail "native build: said on standard error: $(cat "$tmp/err")"
printf '1\tHamlib Dummy\n2057\tQRP Labs QMX/QMX+\n2060\tLab599 TX-500MP\n' > "$tmp/want"
cmp -s "$tmp/want" "$tmp/out/models.txt" || fail "models.txt: $(cat "$tmp/out/models.txt")"
ok "models.txt is one line a model, number, tab, maker and model, sorted by number"

[ "$(ls -A "$tmp/out" | LC_ALL=C sort | tr '\n' ' ')" = ".stamp COPYING COPYING.LIB models.txt rigctl rigctld " ] ||
  fail "OUT holds: $(ls -A "$tmp/out")"
[ -x "$tmp/out/rigctl" ] && [ -x "$tmp/out/rigctld" ] || fail "the programs are not executable"
grep -q -x "git -C .* fetch -q --depth 1 https://example.invalid/Hamlib.git $commit" "$tmp/calls" || fail "not a shallow fetch of the commit: $(calls)"
grep -q -E '^configure .*--enable-static --disable-shared --without-cxx-binding --without-libusb --without-readline' "$tmp/calls" || fail "configure's options: $(calls)"
grep -q '^strip .*rigctl ' "$tmp/calls" && grep -q '^strip .*rigctld' "$tmp/calls" || fail "not stripped: $(calls)"
grep -q -x 'make -j4' "$tmp/calls" || fail "without BUILD_JOBS make does not run one job a processor: $(calls)"
[ "$(tail -n 1 "$tmp/calls")" = 'sync stamp=none programs=there' ] || fail "the programs are not synced before the stamp is written: $(calls)"
grep -q AVAHI "$tmp/calls" && fail "the first Hamlib's configure gets Avahi: $(calls)"
ok "--native fetches the one commit, builds static, strips, and puts the two programs, the list and the licences in OUT"

: > "$tmp/calls"
run --native "$tmp/out"
[ "$rc" -eq 0 ] && grep -q 'up to date' "$tmp/stdout" || fail "second run: exit $rc: $(cat "$tmp/stdout" "$tmp/err")"
run "$tmp/out"
[ "$rc" -eq 0 ] && grep -q 'up to date' "$tmp/stdout" || fail "second run without --native: exit $rc"
[ ! -s "$tmp/calls" ] || fail "something ran with a current stamp: $(calls)"
ok "with the stamp of this hamlib.source and script in OUT, nothing runs"

run --check "$tmp/out"
[ "$rc" -eq 0 ] || fail "--check with a current stamp: exit $rc, not 0"
printf '# changed\n' >> "$src"
run --check "$tmp/out"
[ "$rc" -eq 3 ] || fail "--check with an old stamp: exit $rc, not 3"
[ -x "$tmp/out/rigctl" ] && [ ! -s "$tmp/calls" ] || fail "--check built or removed something: $(calls)"
run --native "$tmp/out"; [ "$rc" -eq 0 ] || fail "setup: exit $rc"
for f in rigctl rigctld; do
  for text in '' 'half a program that is no ELF file'; do
    mv "$tmp/out/$f" "$tmp/whole"; printf '%s' "$text" > "$tmp/out/$f"; chmod 755 "$tmp/out/$f"
    run --check "$tmp/out"; [ "$rc" -eq 3 ] || fail "a damaged $f ('$text') with a current stamp: exit $rc, not 3"
    mv "$tmp/whole" "$tmp/out/$f"
  done
done
run --check "$tmp/out"; [ "$rc" -eq 0 ] || fail "the whole programs again: exit $rc"
ok "an empty or damaged rigctl or rigctld is not up to date, whatever the stamp says"
printf '# changed\n' >> "$src"; : > "$tmp/calls"
ok "--check says whether OUT is up to date (exit 0 or 3), and builds and removes nothing"

: > "$tmp/calls"
printf '# changed\n' >> "$src"
run "$tmp/out"
[ "$rc" -eq 0 ] || fail "docker build: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^docker ' "$tmp/calls")" -eq 1 ] || fail "a changed hamlib.source did not build again: $(calls)"
grep -q -e '--platform linux/arm64' "$tmp/calls" || fail "no --platform linux/arm64: $(calls)"
grep -q " $debian " "$tmp/calls" || fail "the image is not the pinned one: $(calls)"
grep -q -e "$images:/build-images.conf:ro" "$tmp/calls" || fail "the pins of the images are not mounted read-only: $(calls)"
grep -q -e "$here:/scripts:ro" "$tmp/calls" || fail "the scripts are not mounted read-only: $(calls)"
grep -q -e "$tmp/out:/out" "$tmp/calls" || fail "OUT is not mounted at /out: $(calls)"
ok "without --native a changed hamlib.source builds again in a Debian 13 arm64 container"

: > "$tmp/calls"
echo "DEBIAN=${debian%?}2" > "$images"
run "$tmp/out"
[ "$rc" -eq 0 ] && grep -q " ${debian%?}2 " "$tmp/calls" || fail "a changed image did not build again: exit $rc: $(calls)"
ok "a changed image builds again"

[ -x "$tmp/out/rigctl" ] || fail "setup: no built files in OUT"
printf '# changed again\n' >> "$src"
echo ffffffffffffffffffffffffffffffffffffffff > "$tmp/head"
run --native "$tmp/out"
[ "$rc" -eq 1 ] || fail "a rebuild that fails: exit $rc, not 1"
empty "$tmp/out" || fail "a rebuild that fails: left in OUT: $(ls -A "$tmp/out")"
echo "$commit" > "$tmp/head"
ok "a rebuild that fails leaves none of the files of the build before in OUT"

program 076 "$tmp/listing" > "$tmp/built"
run "$tmp/outx"
[ "$rc" -eq 1 ] || fail "x86-64 from docker: exit $rc, not 1"
empty "$tmp/outx" || fail "x86-64 from docker: left in OUT: $(ls -A "$tmp/outx")"
ok "a container that leaves a program that is not aarch64 is refused (exit 1), nothing kept"

# BUILD_JOBS: how many jobs make runs, and the container is told it too.
program 267 "$tmp/listing" > "$tmp/built"; : > "$tmp/calls"
BUILD_JOBS=1 run --native "$tmp/outj"
[ "$rc" -eq 0 ] && grep -q -x 'make -j1' "$tmp/calls" || fail "BUILD_JOBS=1: exit $rc: $(calls)"
: > "$tmp/calls"
BUILD_JOBS=2 run "$tmp/outk"
[ "$rc" -eq 0 ] && grep -q -e ' -e BUILD_JOBS ' "$tmp/calls" || fail "BUILD_JOBS is not given to the container: $(calls)"
: > "$tmp/calls"
for j in 0 -1 two '1 -k'; do
  BUILD_JOBS=$j run --native "$tmp/outl"
  [ "$rc" -eq 2 ] || fail "BUILD_JOBS='$j': exit $rc, not 2"
done
[ ! -s "$tmp/calls" ] || fail "something ran for a refused BUILD_JOBS: $(calls)"
ok "BUILD_JOBS sets make's jobs, here and in the container; one that is no number from 1 up is refused (exit 2)"

echo x86_64 > "$tmp/machine"; : > "$tmp/calls"
run --native "$tmp/outn"
[ "$rc" -eq 1 ] && grep -q x86_64 "$tmp/err" || fail "--native on x86_64: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/calls" ] || fail "--native on x86_64 ran: $(calls)"
ok "--native on another machine type exits 1 naming it, building nothing"

# --stream: the second Hamlib, for Hamlib Streaming (Experimental). Its pin is a
# real commit, not the placeholder of zeros.
pin="$here/../deploy/hamlib-stream.source"
[ -f "$pin" ] || fail "deploy/hamlib-stream.source is missing"
[ "$(wc -l < "$pin" | tr -d ' ')" -eq 2 ] && [ "$(sed -n 1p "$pin")" = 'REPO=https://github.com/AC8L/Hamlib.git' ] &&
  sed -n 2p "$pin" | grep -q -x -E 'COMMIT=[0-9a-f]{40}' || fail "deploy/hamlib-stream.source is not the two pinned lines"
! grep -q -E '^COMMIT=0+$' "$pin" || fail "deploy/hamlib-stream.source still holds the placeholder, a commit of zeros"
ok "deploy/hamlib-stream.source names the repository and a commit"

echo aarch64 > "$tmp/machine"; echo "$commit" > "$tmp/head"; echo "DEBIAN=$debian" > "$images"
ssrc="$tmp/hamlib-stream.source"
printf 'REPO=https://example.invalid/Hamlib-stream.git\nCOMMIT=%s\n' "$commit" > "$ssrc"
export HAMLIB_STREAM_SOURCE="$ssrc"
printf 'stream_sndcard_capture: "a"\nstream_sndcard_playback: "b"\n' > "$tmp/tokens"
printf 'Usage: rigctld [OPTION]...\n      --guard   x\n      --announce[=NAME]   x\n' > "$tmp/help"
# What readelf says the built program needs: needs <library>...
needs() { for l; do echo " 0x0000000000000001 (NEEDED)             Shared library: [$l]"; done > "$tmp/needed"; }
fake readelf <<EOT
#!/bin/sh
cat "$tmp/needed"
EOT
# dpkg-query: the version of libavahi-client-dev, as $tmp/avahi-version has it;
# without that file the package is not there.
fake dpkg-query <<EOT
#!/bin/sh
echo "dpkg-query \$*" >> "$tmp/calls"
[ "\$*" = '-W -f=\${Version}\n libavahi-client-dev' ] || exit 2
cat "$tmp/avahi-version" 2>/dev/null
EOT
echo 0.8-16 > "$tmp/avahi-version"
printf 'Files: *\nCopyright: the Avahi developers\n' > "$tmp/avahi-copyright"
export AVAHI_COPYRIGHT="$tmp/avahi-copyright"
stream_libs='libavahi-common.so.3 libdbus-1.so.3 libasound.so.2 libm.so.6 libc.so.6 ld-linux-aarch64.so.1'
needs $stream_libs
# stream_program <machine byte> <listing file>: the built rigctld, which also
# lists its tokens and its options.
stream_program() {
  printf '#!/bin/sh\n#1234567'
  printf "\\$1\\000\n"
  printf 'case "$*" in -l) cat "%s" ;; "-L -m 1") cat "%s" ;; --help) cat "%s" ;; *) exit 9 ;; esac\n' "$2" "$tmp/tokens" "$tmp/help"
}
stream_program 267 "$tmp/listing" > "$tmp/built"

: > "$tmp/calls"
printf 'REPO=https://example.invalid/x.git\nCOMMIT=%040d\n' 0 > "$bad"
for words in '--stream' '--stream --native' '--stream --check'; do
  # shellcheck disable=SC2086
  HAMLIB_STREAM_SOURCE="$bad" run $words "$tmp/out-bad"
  [ "$rc" -eq 2 ] && grep -q 'the streaming Hamlib is not pinned yet' "$tmp/err" || fail "$words, a commit of zeros: exit $rc: $(cat "$tmp/err")"
done
printf 'REPO=https://example.invalid/x.git\nCOMMIT=main\n' > "$bad"
HAMLIB_STREAM_SOURCE="$bad" run --stream "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "--stream, no commit: exit $rc, not 2"
HAMLIB_STREAM_SOURCE="$tmp/none" run --stream "$tmp/out-bad"; [ "$rc" -eq 2 ] || fail "--stream, no source file: exit $rc, not 2"
for words in '--stream --target linux-arm64' '--target linux-arm64 --stream' '--target linux-arm64 --native --stream' \
  '--stream --native --target linux-arm64' '--native --stream' '--check --stream' '--stream --stream'; do
  # shellcheck disable=SC2086
  run $words; [ "$rc" -eq 2 ] || fail "$words: exit $rc, not 2: $(cat "$tmp/err")"
done
[ ! -s "$tmp/calls" ] && [ ! -e "$tmp/out-bad" ] || fail "a refused --stream ran something or made OUT: $(calls)"
ok "--stream with a commit of zeros (not pinned yet), with no commit, with --target, or not as the first word, is refused (exit 2), nothing run"

run --stream --native "$tmp/s"
[ "$rc" -eq 0 ] || fail "--stream --native: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "--stream --native: said on standard error: $(cat "$tmp/err")"
[ "$(ls -A "$tmp/s" | LC_ALL=C sort | tr '\n' ' ')" = ".stamp AVAHI-COPYRIGHT AVAHI-VERSION COPYING COPYING.LIB rigctld " ] || fail "--stream: OUT holds: $(ls -A "$tmp/s")"
cmp -s "$tmp/avahi-copyright" "$tmp/s/AVAHI-COPYRIGHT" || fail "--stream: AVAHI-COPYRIGHT is not the package's: $(cat "$tmp/s/AVAHI-COPYRIGHT")"
[ "$(cat "$tmp/s/AVAHI-VERSION"; echo .)" = $'0.8-16\n.' ] || fail "--stream: AVAHI-VERSION: $(cat "$tmp/s/AVAHI-VERSION")"
[ -x "$tmp/s/rigctld" ] || fail "--stream: rigctld is not executable"
grep -q -x "git -C .* fetch -q --depth 1 https://example.invalid/Hamlib-stream.git $commit" "$tmp/calls" || fail "--stream: not a shallow fetch of its own commit: $(calls)"
grep -q -E '^configure .*--enable-static --disable-shared --without-cxx-binding --without-libusb --without-readline --without-samplerate --without-k4-network --without-indi AVAHI_CLIENT_LIBS=' "$tmp/calls" ||
  fail "--stream: configure's options: $(calls)"
avahi='AVAHI_CLIENT_LIBS=-l:libavahi-client.a -lavahi-common -ldbus-1'
[ "$(grep -c AVAHI "$tmp/args")" -eq 1 ] && grep -q -x -e "$avahi" "$tmp/args" ||
  fail "--stream: configure does not get '$avahi' once, as one argument: $(cat "$tmp/args")"
grep -q '^strip .*rigctld' "$tmp/calls" || fail "--stream: not stripped: $(calls)"
ok "--stream --native builds the commit of hamlib-stream.source without libsamplerate, the K4 network backend and INDI, and leaves rigctld, the two licences, and the version and copyright notice of the Avahi linked in"

: > "$tmp/calls"
run --stream --native "$tmp/s"; [ "$rc" -eq 0 ] && grep -q 'up to date' "$tmp/stdout" || fail "--stream, second run: exit $rc"
run --stream --check "$tmp/s"; [ "$rc" -eq 0 ] || fail "--stream --check with a current stamp: exit $rc, not 0"
printf '# changed\n' >> "$src"
run --stream --check "$tmp/s"; [ "$rc" -eq 0 ] || fail "a changed hamlib.source: --stream --check: exit $rc, not 0"
cp "$ssrc" "$tmp/ssrc"; printf '# changed\n' >> "$ssrc"
run --stream --check "$tmp/s"; [ "$rc" -eq 3 ] || fail "a changed hamlib-stream.source: --stream --check: exit $rc, not 3"
cp "$tmp/ssrc" "$ssrc"; echo "DEBIAN=${debian%?}2" > "$images"
run --stream --check "$tmp/s"; [ "$rc" -eq 3 ] || fail "a changed image: --stream --check: exit $rc, not 3"
echo "DEBIAN=$debian" > "$images"
run --check "$tmp/s"; [ "$rc" -eq 3 ] || fail "the second Hamlib passed for the first: exit $rc, not 3"
for f in rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION; do
  mv "$tmp/s/$f" "$tmp/whole"
  run --stream --check "$tmp/s"; [ "$rc" -eq 3 ] || fail "--stream --check without $f: exit $rc, not 3"
  mv "$tmp/whole" "$tmp/s/$f"
done
[ ! -s "$tmp/calls" ] || fail "--stream --check ran something: $(calls)"
ok "--stream has a stamp of its own inputs, and --check knows a missing file"

# Refused programs: the old build goes too, and nothing is left.
# refuse_stream <what> <words of the message>
refuse_stream() {
  rm -f "$tmp/s/.stamp"; run --stream --native "$tmp/s"
  [ "$rc" -eq 1 ] && grep -q -e "$2" "$tmp/err" || fail "--stream, $1: exit $rc: $(cat "$tmp/err")"
  empty "$tmp/s" || fail "--stream, $1: left in OUT: $(ls -A "$tmp/s")"
}
cp "$tmp/tokens" "$tmp/tokens-good"; cp "$tmp/help" "$tmp/help-good"
grep -v capture "$tmp/tokens-good" > "$tmp/tokens"; refuse_stream "no capture token" stream_sndcard_capture
grep -v playback "$tmp/tokens-good" > "$tmp/tokens"; refuse_stream "no playback token" stream_sndcard_playback
cp "$tmp/tokens-good" "$tmp/tokens"
grep -v guard "$tmp/help-good" > "$tmp/help"; refuse_stream "no --guard" '--guard'
grep -v announce "$tmp/help-good" > "$tmp/help"
refuse_stream "no --announce" 'was built without DNS-SD: libavahi-client-dev is missing, or its link test failed'
cp "$tmp/help-good" "$tmp/help"
needs $stream_libs libavahi-client.so.3
refuse_stream "Avahi's client library not linked in" "needs libavahi-client.so.3: Avahi's client library was not linked in"
for l in libsystemd.so.0 libsamplerate.so.0 ld-linux-x86-64.so.2; do
  needs $stream_libs $l; refuse_stream "a program that needs $l" "needs $l, which"
done
for l in '' libasound.so.2; do
  needs $l; refuse_stream "a program that needs only '$l'" 'names no libc\.so\.6'
done
needs $stream_libs
rm "$tmp/avahi-version"
refuse_stream "no version of Avahi" 'the version of libavahi-client-dev, which is linked in, could not be read'
for text in '' $'0.8-16\n0.8-17'; do
  printf '%s\n' "$text" > "$tmp/avahi-version"
  refuse_stream "Avahi's version '$text'" 'the version of libavahi-client-dev, which is linked in, could not be read'
done
echo 0.8-16 > "$tmp/avahi-version"
mv "$tmp/avahi-copyright" "$tmp/avahi-away"
refuse_stream "no copyright notice of Avahi" "Avahi's copyright notice, $tmp/avahi-copyright, is missing"
: > "$tmp/avahi-copyright"; refuse_stream "an empty copyright notice of Avahi" "Avahi's copyright notice, $tmp/avahi-copyright, is missing"
mv "$tmp/avahi-away" "$tmp/avahi-copyright"
stream_program 267 "$tmp/listing-old" > "$tmp/built"; refuse_stream "no model 2060" 2060
stream_program 076 "$tmp/listing" > "$tmp/built"; refuse_stream "x86-64" aarch64
stream_program 267 "$tmp/listing" > "$tmp/built"
ok "--stream refuses a rigctld without the sound card tokens, --guard, --announce or model 2060, one not for aarch64, one that needs Avahi's client library or a library a card does not have, or names no libc.so.6, and a build without Avahi's version or copyright notice (exit 1), nothing left in OUT"

# In a container: the whole command, in a tree of its own.
fake docker <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a in "\$@"; do
  case "\$a" in *:/out)
    d=\${a%:/out}
    cp "$tmp/built" "\$d/rigctld"; chmod 755 "\$d/rigctld"
    for n in COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION .stamp; do echo x > "\$d/\$n"; done
    [ ! -e "$tmp/docker-leaves-out" ] || rm "\$d/\$(cat "$tmp/docker-leaves-out")" ;;
  esac
done
EOT
stree="$tmp/stree"; mkdir -p "$stree/scripts" "$stree/deploy"
cp "$here/build-hamlib.sh" "$here/pinned-image.sh" "$stree/scripts/"
cp "$ssrc" "$stree/deploy/hamlib-stream.source"; cp "$images" "$stree/deploy/build-images.conf"
: > "$tmp/calls"
(unset HAMLIB_SOURCE HAMLIB_STREAM_SOURCE BUILD_IMAGES BUILD_JOBS
  bash "$stree/scripts/build-hamlib.sh" --stream) >"$tmp/stdout" 2>"$tmp/err"; rc=$?
[ "$rc" -eq 0 ] || fail "--stream in a container: exit $rc: $(cat "$tmp/err")"
cat > "$tmp/want" <<EOT
docker run --rm --platform linux/arm64 -v $stree/scripts:/scripts:ro -v $stree/deploy/hamlib-stream.source:/hamlib.source:ro -v $stree/deploy/build-images.conf:/build-images.conf:ro -v $stree/bin/hamlib-stream-arm64:/out -e HAMLIB_STREAM_SOURCE=/hamlib.source -e BUILD_IMAGES=/build-images.conf -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) -e BUILD_JOBS $debian bash -c 
      set -euo pipefail
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential git ca-certificates autoconf automake libtool pkg-config libasound2-dev libavahi-client-dev >/dev/null
      bash /scripts/build-hamlib.sh --stream --native /out
      cd /out && chown "\$HOST_UID:\$HOST_GID" rigctld COPYING COPYING.LIB AVAHI-COPYRIGHT AVAHI-VERSION .stamp
EOT
grep -v '^sync' "$tmp/calls" | diff "$tmp/want" - >"$tmp/diff" || fail "--stream: the docker command: $(cat "$tmp/diff")"
[ "$(ls -A "$stree/bin/hamlib-stream-arm64" | LC_ALL=C sort | tr '\n' ' ')" = ".stamp AVAHI-COPYRIGHT AVAHI-VERSION COPYING COPYING.LIB rigctld " ] && [ ! -e "$stree/bin/hamlib-arm64" ] ||
  fail "--stream: bin/ holds: $(ls -A "$stree/bin")"
: > "$tmp/calls"
(unset HAMLIB_SOURCE HAMLIB_STREAM_SOURCE BUILD_IMAGES
  bash "$stree/scripts/build-hamlib.sh" --stream --check) >/dev/null 2>&1 || fail "--stream --check after the container: not up to date"
ok "--stream builds in the Debian 13 arm64 container, with libasound2-dev and libavahi-client-dev, into bin/hamlib-stream-arm64"
for f in AVAHI-COPYRIGHT AVAHI-VERSION; do
  echo "$f" > "$tmp/docker-leaves-out"; run --stream "$tmp/sd"
  [ "$rc" -eq 1 ] && grep -q "did not leave .*/$f" "$tmp/err" && empty "$tmp/sd" || fail "a container that leaves no $f: exit $rc, or something kept: $(cat "$tmp/err") $(ls -A "$tmp/sd")"
done
rm "$tmp/docker-leaves-out"
ok "a container that leaves no version or copyright notice of Avahi is refused (exit 1), nothing kept"

# As the cases below expect them.
unset HAMLIB_STREAM_SOURCE AVAHI_COPYRIGHT
fake docker <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
for a in "\$@"; do
  case "\$a" in *:/out)
    d=\${a%:/out}
    for n in rigctl rigctld; do cp "$tmp/built" "\$d/\$n"; chmod 755 "\$d/\$n"; done
    for n in models.txt COPYING COPYING.LIB .stamp; do echo x > "\$d/\$n"; done ;;
  esac
done
EOT

# --target, in a tree of its own.
echo aarch64 > "$tmp/machine"; program 267 "$tmp/listing" > "$tmp/built"; : > "$tmp/calls"
unset HAMLIB_SOURCE BUILD_IMAGES BUILD_JOBS
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
tree="$tmp/tree"; mkdir -p "$tree/scripts" "$tree/deploy" "$tree/packaging/common"
cp "$here/build-hamlib.sh" "$here/pinned-image.sh" "$tree/scripts/"
script="$tree/scripts/build-hamlib.sh"
ubuntu=ubuntu:22.04@sha256:$(printf '3%.0s' $(seq 64))
printf 'REPO=https://example.invalid/Hamlib.git\nCOMMIT=%s\n' "$commit" > "$tree/deploy/hamlib.source"
printf 'DEBIAN=%s\nUBUNTU=%s\n' "$debian" "$ubuntu" > "$tree/deploy/build-images.conf"
run
[ "$rc" -eq 0 ] || fail "without --target and OUT: exit $rc: $(cat "$tmp/err")"
cat > "$tmp/want" <<EOT
docker run --rm --platform linux/arm64 -v $tree/scripts:/scripts:ro -v $tree/deploy/hamlib.source:/hamlib.source:ro -v $tree/deploy/build-images.conf:/build-images.conf:ro -v $tree/bin/hamlib-arm64:/out -e HAMLIB_SOURCE=/hamlib.source -e BUILD_IMAGES=/build-images.conf -e HOST_UID=$(id -u) -e HOST_GID=$(id -g) -e BUILD_JOBS $debian bash -c 
      set -euo pipefail
      apt-get update -qq
      apt-get install -y -qq --no-install-recommends build-essential git ca-certificates autoconf automake libtool pkg-config >/dev/null
      bash /scripts/build-hamlib.sh --native /out
      cd /out && chown "\$HOST_UID:\$HOST_GID" rigctl rigctld models.txt COPYING COPYING.LIB .stamp
EOT
grep -v '^sync' "$tmp/calls" | diff "$tmp/want" - >"$tmp/diff" || fail "the docker command changed: $(cat "$tmp/diff")"
want=$(cd "$tree" && cat deploy/hamlib.source deploy/build-images.conf scripts/build-hamlib.sh | sha256 | cut -d' ' -f1)
[ "$(cat "$tree/bin/hamlib-arm64/.stamp")" = "$want" ] || fail "without --target: the output folder or the stamp changed"
grep -q avahi "$tmp/calls" && fail "the first Hamlib's container gets Avahi: $(calls)"
ok "without --target the docker command, the output folder and the stamp are as they were"
[ "$(ls -A "$tree/bin/hamlib-arm64" | LC_ALL=C sort | tr '\n' ' ')" = ".stamp COPYING COPYING.LIB models.txt rigctl rigctld " ] ||
  fail "without --target OUT holds: $(ls -A "$tree/bin/hamlib-arm64")"
run --check; [ "$rc" -eq 0 ] || fail "without --target, no tar: --check: exit $rc, not 0"
: > "$tmp/calls"; run --native "$tmp/card"
[ "$rc" -eq 0 ] && [ -z "$(ls "$tmp/card" | grep '\.tar$')" ] && ! grep -q archive "$tmp/calls" || fail "--native without --target made a tar: exit $rc: $(calls)"
ok "without --target no tar is made or asked for"

cp "$here/../packaging/common/targets.sh" "$tree/packaging/common/"
# Apple's tools: xcrun names a pretend compiler and SDK. clang answers what
# $tmp/clang-says has; a build's record of commands is $tmp/trace.
mkdir -p "$tmp/xcode/MacOSX.sdk"
cat > "$tmp/bin/xcrun" <<EOT
#!/bin/sh
[ "\$1" = -f ] && echo "$tmp/xcode/\$2" || echo "$tmp/xcode/MacOSX.sdk"
EOT
printf '#!/bin/sh\ncat "%s"\n' "$tmp/clang-says" > "$tmp/xcode/clang"
chmod +x "$tmp/bin/xcrun" "$tmp/xcode/clang"
printf '%s\n' 'search starts here:' "$tmp/xcode/MacOSX.sdk/usr/local/include" 'Library search paths:' > "$tmp/clang-says"
echo '"clang" "-I/sdk/MacOSX.sdk/usr/local/include"' > "$tmp/trace"
# The targets: Hamlib is a small repository made here, read by the real git.
rm "$tmp/bin/git"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$tmp/gitconfig"
printf '[tar]\n\tumask = 0077\n[url "%s"]\n\tinsteadOf = https://example.invalid/Hamlib.git\n' "$tmp/hamlib" > "$GIT_CONFIG_GLOBAL"
mkdir -p "$tmp/hamlib/src"
cat > "$tmp/hamlib/bootstrap" <<EOT
#!/bin/sh
echo bootstrap >> "$tmp/calls"; env > "$tmp/env"
[ -z "\$CC_PRINT_OPTIONS_FILE" ] || cat "$tmp/trace" > "\$CC_PRINT_OPTIONS_FILE"
echo "changed by bootstrap" >> README; echo new > made-by-bootstrap
cat > configure <<'EOC'
#!/bin/sh
echo "configure \$*" >> "$tmp/calls"; : > config.log
for a; do case "\$a" in --prefix=*) echo "\${a#--prefix=}" > "$tmp/prefix" ;; esac; done
EOC
chmod +x configure
EOT
chmod +x "$tmp/hamlib/bootstrap"
for f in README COPYING COPYING.LIB src/rig.c; do echo "$f text" > "$tmp/hamlib/$f"; done
g() { git -C "$tmp/hamlib" -c user.name=x -c user.email=x@example.invalid "$@"; }
new_commit() {
  g add -A && g commit -q -m x || fail "setup: git commit"
  commit=$(g rev-parse HEAD)
  printf 'REPO=https://example.invalid/Hamlib.git\nCOMMIT=%s\n' "$commit" > "$tree/deploy/hamlib.source"
}
g init -q; new_commit
fake docker <<EOT
#!/bin/sh
echo "docker \$*" >> "$tmp/calls"
c=\$(sed -n 's/^COMMIT=//p' "$tree/deploy/hamlib.source")
for a in "\$@"; do
  case "\$a" in *:/out)
    d=\${a%:/out}
    ls -A "\$d" > "$tmp/out-before"
    for n in rigctl rigctld; do cp "$tmp/built" "\$d/\$n"; chmod 755 "\$d/\$n"; done
    for n in models.txt COPYING COPYING.LIB .stamp; do echo x > "\$d/\$n"; done
    [ -e "$tmp/no-tar" ] || echo x > "\$d/hamlib-\$c.tar" ;;
  esac
done
EOT
fake uname <<EOT
#!/bin/sh
case "\$1" in -m) cat "$tmp/machine" ;; *) cat "$tmp/system" ;; esac
EOT
fake lipo <<EOT
#!/bin/sh
grep -q MACHO "\$2" && echo arm64
EOT
fake otool <<EOT
#!/bin/sh
echo "\$2:"; cat "$tmp/otool"
EOT
fake sysctl <<'EOT'
#!/bin/sh
echo 4
EOT
# The Mac's build tools: this test's fakes in their folder, which is the only
# one beside the system's that the script has on PATH then.
cat > "$tree/packaging/common/build-autotools.sh" <<EOT
#!/usr/bin/env bash
echo "autotools \$*" >> "$tmp/calls"
[ ! -e "$tmp/tools-fail" ] || exit 1
mkdir -p "$tree/bin/packages/darwin-arm64-autotools/bin"
cp "$tmp/bin/make" "$tmp/bin/strip" "$tmp/bin/lipo" "$tmp/bin/otool" "$tmp/bin/sysctl" "$tree/bin/packages/darwin-arm64-autotools/bin/"
EOT
for t in m4 pkgconf autoconf automake libtool; do echo "$t 1.0 https://example.invalid/$t-1.0.tar.gz $(printf '0%.0s' $(seq 64))"; done > "$tree/packaging/common/sources.conf"
echo Linux > "$tmp/system"; pk="$tree/bin/packages"

: > "$tmp/calls"
for t in linux-riscv64 '' linux darwin-amd64 ../x; do
  for m in '' --native --check; do
    run --target "$t" $m "$tmp/out-t"; [ "$rc" -eq 2 ] || fail "--target '$t' $m: exit $rc, not 2"
  done
done
run --target; [ "$rc" -eq 2 ] || fail "--target alone: exit $rc, not 2"
run --target linux-arm64 "$tmp/out-t" more; [ "$rc" -eq 2 ] || fail "--target with an extra argument: exit $rc, not 2"
[ ! -s "$tmp/calls" ] && [ ! -e "$tmp/out-t" ] && [ ! -e "$pk" ] || fail "something ran for an unknown target: $(calls)"
ok "an unknown target is exit 2, nothing run"

program 076 "$tmp/listing" > "$tmp/built"; run --target linux-amd64
[ "$rc" -eq 0 ] || fail "--target linux-amd64: exit $rc: $(cat "$tmp/err")"
[ "$(grep -c '^docker ' "$tmp/calls")" -eq 1 ] || fail "docker did not run once: $(calls)"
for a in '--platform linux/amd64' "$ubuntu" "$tree/packaging/common:/packaging/common:ro" "$pk/linux-amd64/hamlib:/out"; do
  grep -q -F -e " $a " "$tmp/calls" || fail "docker is not given '$a': $(calls)"
done
grep -q 'build-hamlib.sh --target linux-amd64 --native /out' "$tmp/calls" || fail "the container's own call: $(calls)"
grep -q 'chown .* hamlib-\*.tar' "$tmp/calls" || fail "the tar is not handed to the caller: $(calls)"
[ -x "$pk/linux-amd64/hamlib/rigctl" ] && [ -s "$pk/linux-amd64/hamlib/.stamp" ] || fail "no programs or no stamp in bin/packages"
run --target linux-amd64 --check; [ "$rc" -eq 0 ] || fail "--check of it: exit $rc, not 0"
: > "$tmp/calls"; program 267 "$tmp/listing" > "$tmp/built"; run --target linux-arm64
[ "$rc" -eq 0 ] && grep -q -e " --platform linux/arm64 .* $ubuntu " "$tmp/calls" && [ -x "$pk/linux-arm64/hamlib/rigctl" ] || fail "--target linux-arm64: exit $rc: $(calls)"
ok "--target linux-amd64 builds in the UBUNTU image for linux/amd64"

run --target linux-amd64 "$tmp/wrong"
[ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "arm64 from the container for amd64: exit $rc, left: $(ls -A "$tmp/wrong")"
program 076 "$tmp/listing" > "$tmp/built"; run --target linux-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "amd64 from the container for arm64: exit $rc, left: $(ls -A "$tmp/wrong")"
echo x86_64 > "$tmp/machine"; needs libm.so.6 libc.so.6 ld-linux-x86-64.so.2; run --target linux-amd64 --native "$tmp/natv"
[ "$rc" -eq 0 ] && [ -x "$tmp/natv/rigctld" ] || fail "--target linux-amd64 --native: exit $rc: $(cat "$tmp/err")"
for l in ld-linux-aarch64.so.1 libusb-1.0.so.0; do
  needs libc.so.6 $l; run --target linux-amd64 --native "$tmp/wrong"
  [ "$rc" -eq 1 ] && grep -q $l "$tmp/err" && empty "$tmp/wrong" || fail "amd64 that needs $l: exit $rc: $(cat "$tmp/err")"
done
needs libc.so.6; program 267 "$tmp/listing" > "$tmp/built"; run --target linux-amd64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "--native made arm64 for amd64: exit $rc, left: $(ls -A "$tmp/wrong")"
run --target linux-arm64 --native "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q x86_64 "$tmp/err" && empty "$tmp/wrong" || fail "--target linux-arm64 --native on x86_64: exit $rc: $(cat "$tmp/err")"
ok "a program for the wrong machine never reaches OUT"

cp -R "$pk/linux-arm64/hamlib" "$tmp/mixed"
run --target linux-arm64 --check "$tmp/mixed"; [ "$rc" -eq 0 ] || fail "setup: exit $rc"
for t in linux-amd64 ''; do
  run ${t:+--target "$t"} --check "$tmp/mixed"; [ "$rc" -eq 3 ] || fail "linux-arm64's output for '$t': exit $rc, not 3"
done
cat "$tree/deploy/hamlib.source" "$tree/deploy/build-images.conf" "$tree/scripts/build-hamlib.sh" | sha256 | cut -d' ' -f1 > "$tmp/mixed/.stamp"
run --check "$tmp/mixed"; [ "$rc" -eq 0 ] || fail "setup, the card's stamp: exit $rc"
run --target linux-arm64 --check "$tmp/mixed"; [ "$rc" -eq 3 ] || fail "the card's output for linux-arm64: exit $rc, not 3"
ok "an output of another target is not up to date"

echo aarch64 > "$tmp/machine"; : > "$tmp/calls"
run --target linux-arm64 --native "$tmp/tar"
[ "$rc" -eq 0 ] || fail "--target linux-arm64 --native: exit $rc: $(cat "$tmp/err")"
grep -q bootstrap "$tmp/calls" || fail "setup: bootstrap did not run: $(calls)"
grep -q '^configure ' "$tmp/calls" && ! grep -q -i avahi "$tmp/calls" || fail "a --target build's configure gets Avahi: $(calls)"
made="$tmp/tar/hamlib-$commit.tar"
[ -s "$made" ] || fail "no hamlib-<COMMIT>.tar: $(ls -A "$tmp/tar")"
tar -tf "$made" | grep -v '/$' | LC_ALL=C sort > "$tmp/in-tar"
g ls-files | sed "s,^,hamlib-$commit/," | LC_ALL=C sort > "$tmp/tracked"
diff "$tmp/tracked" "$tmp/in-tar" >"$tmp/diff" || fail "the tar has other files: $(cat "$tmp/diff")"
[ "$(tar -xOf "$made" "hamlib-$commit/README")" = "README text" ] || fail "the tar was made after bootstrap"
g -c tar.umask=0002 archive --format=tar --prefix="hamlib-$commit/" "$commit" | cmp -s - "$made" || fail "somebody's git settings changed the tar"
ok "with --target OUT has hamlib-<COMMIT>.tar, made before bootstrap, with every tracked file of the commit under hamlib-<COMMIT>/ and no other"

run --target linux-arm64 --check "$tmp/tar"; [ "$rc" -eq 0 ] || fail "--check with the tar: exit $rc, not 0"
rm "$made"; run --target linux-arm64 --check "$tmp/tar"; [ "$rc" -eq 3 ] || fail "--check without the tar: exit $rc, not 3"
: > "$tmp/no-tar"; run --target linux-arm64 "$tmp/tar"
[ "$rc" -eq 1 ] && empty "$tmp/tar" || fail "a container that leaves no tar: exit $rc, left: $(ls -A "$tmp/tar")"
rm "$tmp/no-tar"; run --target linux-arm64 "$tmp/tar"; [ "$rc" -eq 0 ] && [ -s "$made" ] || fail "setup: exit $rc"
echo more >> "$tmp/hamlib/src/rig.c"; new_commit
run --target linux-arm64 "$tmp/tar"
[ "$rc" -eq 0 ] && [ "$(cd "$tmp/tar" && ls hamlib-*)" = "hamlib-$commit.tar" ] || fail "another commit: exit $rc: $(ls "$tmp/tar")"
grep -q hamlib- "$tmp/out-before" && fail "the old tar was still there during the build"
echo "exit 1" >> "$tmp/hamlib/bootstrap"; new_commit; run --target linux-arm64 --native "$tmp/tar"
[ "$rc" -eq 1 ] && empty "$tmp/tar" || fail "a failed build: exit $rc, left: $(ls -A "$tmp/tar")"
sed '$d' "$tmp/hamlib/bootstrap" > "$tmp/bootstrap"; cat "$tmp/bootstrap" > "$tmp/hamlib/bootstrap"; new_commit
ok "without that tar the output is not up to date, and one of another commit is removed"

: > "$tmp/calls"
run "$tmp/card2"; [ "$rc" -eq 0 ] || fail "setup: exit $rc: $(cat "$tmp/err")"
run --native "$tmp/card3"; [ "$rc" -eq 0 ] || fail "setup: exit $rc: $(cat "$tmp/err")"
for t in linux-arm64 linux-amd64; do
  [ $t = linux-arm64 ] && program 267 "$tmp/listing" > "$tmp/built" || program 076 "$tmp/listing" > "$tmp/built"
  run --target $t "$tmp/linux-$t"; [ "$rc" -eq 0 ] || fail "setup: $t: exit $rc: $(cat "$tmp/err")"
done
program 267 "$tmp/listing" > "$tmp/built"
run --target linux-arm64 --native "$tmp/linux2"; [ "$rc" -eq 0 ] || fail "setup: exit $rc: $(cat "$tmp/err")"
grep -q autotools "$tmp/calls" && fail "build-autotools.sh was called: $(calls)"
ok "the Linux targets and the card's build never call build-autotools.sh"

# bash 3.2, macOS's own, ends a script that has a trap on EXIT and stops for an
# unset name with exit 0, if the trap does not see to it. BASH_ENV puts a
# function in the script in place of a program it runs; it reads such a name.
shells=(bash)
case "$(/bin/bash -c 'echo "$BASH_VERSION"' 2>/dev/null)" in
  3.2.*) shells+=(/bin/bash) ;;
  *) echo "skipped: bash 3.2, which is not /bin/bash on this system" ;;
esac
# stopped <program> <args...>: the script by $shell, stopped at that program.
stopped() {
  echo "$1() { echo \"\$never_set\"; }" > "$tmp/stop"; shift
  BASH_ENV="$tmp/stop" "$shell" "$script" "$@" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  grep -q 'never_set: unbound variable' "$tmp/err" || fail "setup: $shell did not stop for the unset name: exit $rc: $(cat "$tmp/err")"
}
needs libc.so.6 ld-linux-aarch64.so.1
for shell in "${shells[@]}"; do
  for t in '' linux-arm64; do
    rm -rf "$tmp/stop-dir"*; d="$tmp/stop-dir"
    stopped install ${t:+--target $t} --native "$d"
    [ "$rc" -eq 1 ] && empty "$d" || fail "an unset name, '$t' by $shell: exit $rc, not 1, or something kept: $(ls -A "$d")"
    stopped sync ${t:+--target $t} "$d"
    # The container's own run leaves a stamp; here docker is a fake and it is x.
    [ "$rc" -eq 1 ] && [ "$(cat "$d/.stamp")" = x ] || fail "an unset name after the container, '$t' by $shell: exit $rc, not 1, or a stamp"
    for m in --native ''; do
      rm -rf "$d" "$d/.stamp"
      "$shell" "$script" ${t:+--target $t} --check "$d" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
      [ "$rc" -eq 3 ] || fail "--check of nothing, '$t' by $shell: exit $rc, not 3"
      "$shell" "$script" ${t:+--target $t} $m "$d" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
      [ "$rc" -eq 0 ] && grep -q ' built$' "$tmp/stdout" || fail "a build, '$t' $m by $shell: exit $rc: $(cat "$tmp/err")"
      for c in --check "$m"; do
        "$shell" "$script" ${t:+--target $t} $c "$d" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
        [ "$rc" -eq 0 ] && grep -q 'up to date$' "$tmp/stdout" || fail "a second run, '$t' $c by $shell: exit $rc: $(cat "$tmp/err")"
      done
    done
  done
  "$shell" "$script" --target nothere "$tmp/none" >"$tmp/stdout" 2>"$tmp/err"; rc=$?
  [ "$rc" -eq 2 ] || fail "an unknown target by $shell: exit $rc, not 2"
done
ok "a script that stops for an unset name is exit 1 with no stamp, by ${shells[*]}; the other exit codes are as they are"

# The Mac. The program is a script that says MACHO, which is lipo's answer here.
echo Darwin > "$tmp/system"; echo arm64 > "$tmp/machine"; : > "$tmp/calls"
{ program 267 "$tmp/listing"; echo '# MACHO'; } > "$tmp/built"
printf '\t/usr/lib/libSystem.B.dylib (x)\n' > "$tmp/otool"
BUILD_JOBS=3 PKG_CONFIG_PATH=/opt/homebrew/lib/pkgconfig CPPFLAGS=-I/usr/local/include run --target darwin-arm64
[ "$rc" -eq 0 ] || fail "darwin-arm64: exit $rc: $(cat "$tmp/err")"
[ "$(sed -n 1p "$tmp/calls")" = 'autotools ' ] && [ "$(sed -n 2p "$tmp/calls")" = bootstrap ] || fail "the tools are not built first: $(calls)"
grep -q '^docker' "$tmp/calls" && fail "docker ran for the Mac: $(calls)"
grep -q -x 'make -j3' "$tmp/calls" || fail "make's jobs: $(calls)"
tools="$pk/darwin-arm64-autotools/bin"
grep -q -x "PATH=$tools:$tmp/xcode:$tmp/xcode:/usr/bin:/bin:/usr/sbin:/sbin" "$tmp/env" || fail "PATH: $(grep ^PATH= "$tmp/env")"
grep -E "homebrew|/usr/local|$tmp/bin" "$tmp/env" >"$tmp/leak" && fail "the build was given: $(cat "$tmp/leak")"
d=$(sed -n 's/^PKG_CONFIG_LIBDIR=//p' "$tmp/env"); [ -n "$d" ] || fail "no PKG_CONFIG_LIBDIR: $(cat "$tmp/env")"
for v in MACOSX_DEPLOYMENT_TARGET=13.0 LIBTOOLIZE=glibtoolize; do grep -q -x "$v" "$tmp/env" || fail "no $v: $(cat "$tmp/env")"; done
for v in "SDKROOT=$tmp/xcode/MacOSX.sdk" "CC=$tmp/xcode/clang" "CXX=$tmp/xcode/clang++"; do
  grep -q -x "$v" "$tmp/env" || fail "no $v: $(cat "$tmp/env")"
done
m="$pk/darwin-arm64/hamlib"
[ "$(ls -A "$m" | LC_ALL=C sort | tr '\n' ' ')" = ".stamp COPYING COPYING.LIB hamlib-$commit.tar models.txt rigctl rigctld " ] || fail "OUT holds: $(ls -A "$m")"
: > "$tmp/calls"; run --target darwin-arm64 --check; [ "$rc" -eq 0 ] || fail "--check of the Mac's: exit $rc, not 0"
run --target darwin-arm64; [ "$rc" -eq 0 ] && [ ! -s "$tmp/calls" ] || fail "a second run: exit $rc: $(calls)"
ok "darwin-arm64 builds its tools first and finds nothing of Homebrew"

cp "$tmp/trace" "$tmp/good-trace"; echo '"ld" "-L/usr/local/lib"' >> "$tmp/trace"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q /usr/local/lib "$tmp/err" && empty "$tmp/wrong" || fail "a build that looked in /usr/local: exit $rc: $(cat "$tmp/err")"
mv "$tmp/good-trace" "$tmp/trace"
# broken <tool> <words>: one in the compiler's folder, before the system's, that
# exits 2 when its arguments have those words and is the system's else.
broken() {
  printf '#!/bin/sh\ncase "$*" in *"%s"*) echo "%s is broken" >&2; exit 2 ;; esac\nexec "%s" "$@"\n' "$2" "$1" "$(command -v "$1")" > "$tmp/xcode/$1"
  chmod +x "$tmp/xcode/$1"
}
for t in 'sed cc-options' 'grep opt/homebrew'; do
  broken $t; run --target darwin-arm64 "$tmp/wrong"; rm "$tmp/xcode/${t%% *}"
  [ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "a check whose ${t%% *} fails: exit $rc, not 1, or something kept: $(cat "$tmp/err")"
  grep -q "build-hamlib: .*${t%% *} " "$tmp/err" || fail "a check whose ${t%% *} fails does not say so: $(cat "$tmp/err")"
done
printf '\t/opt/homebrew/lib/libx.dylib (x)\n' >> "$tmp/otool"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && grep -q /opt/homebrew/lib/libx.dylib "$tmp/err" && empty "$tmp/wrong" || fail "a library of Homebrew: exit $rc: $(cat "$tmp/err")"
printf '\t/usr/lib/libSystem.B.dylib (x)\n' > "$tmp/otool"
program 267 "$tmp/listing" > "$tmp/built"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "a program that is not Mach-O arm64: exit $rc, or something kept"
: > "$tmp/tools-fail"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "the tools did not build: exit $rc, not 1"
rm "$tmp/tools-fail"; echo Linux > "$tmp/system"; run --target darwin-arm64 "$tmp/wrong"
[ "$rc" -eq 1 ] && empty "$tmp/wrong" || fail "darwin-arm64 on Linux: exit $rc, not 1"
ok "darwin-arm64: only a Mach-O arm64 program that needs the system's libraries reaches OUT, and only on a Mac"

sed 's/^automake 1.0/automake 1.1/' "$tree/packaging/common/sources.conf" > "$tmp/conf"; cp "$tmp/conf" "$tree/packaging/common/sources.conf"
run --target darwin-arm64 --check; [ "$rc" -eq 3 ] || fail "another automake: exit $rc, not 3"
run --target linux-arm64 --check "$tmp/linux2"; [ "$rc" -eq 0 ] || fail "another automake, linux-arm64: exit $rc, not 0"
ok "another build tool in sources.conf builds the Mac's Hamlib again, and no other"

echo "all build-hamlib tests passed"
