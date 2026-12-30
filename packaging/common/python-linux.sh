# packaging/common/python-linux.sh: the Python of the AppImage. It is read by
# build-python.sh, which says what these functions are given and must do. It
# only defines functions.

# build_python_linux TARGET ARCHIVE OUT: makes OUT/python, CPython from the
# source ARCHIVE, in the UBUNTU image of deploy/build-images.conf for the
# target's platform. The container gets the archive and elf-check.sh read-only.
# It downloads Ubuntu's packages only, which are not pinned.
#
# OUT/python is the standard library with pip, the header files and byte code,
# and in bin/ only python3 and python3.<minor>. It finds its own folder wherever
# it is moved to. Its programs and modules need nothing of the system but the C
# library, 2.35 or later: zlib is linked in, and the modules that need another
# library are left out by name, so that nothing the container has can bring one
# back. The two modules that use zlib are part of the program itself: Ubuntu's
# libz.a for x86-64 can be linked into a program, but not into a module. hashlib
# has Python's own SHA, MD5 and BLAKE2, without pbkdf2_hmac and scrypt, and there
# is no TLS.
#
# OUT/.python-linux.versions names Ubuntu's packages with a part in it, NAME
# VERSION: zlib1g-dev, whose libz.a is in the program, and the compiler.
#
# OUT/.python-linux.stamp holds the SHA-256 of the target, the image, the line
# of sources.conf, elf-check.sh, targets.sh and this file together. With the
# stamp it would get now, the versions there and the Python whole, nothing runs.
# Else the stamp is removed first, then the rest, and it is written last.
build_python_linux() {
  local target=$1 archive=$2 out=$3 common root ubuntu line version stamp stamp_file versions inside new
  common=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  root=$(cd "$common/../.." && pwd)
  use_target "$target"
  ubuntu=$(bash "$root/scripts/pinned-image.sh" UBUNTU) || die "deploy/build-images.conf has no UBUNTU"
  line=$(LC_ALL=C grep '^cpython ' "$common/sources.conf") || die "sources.conf has no cpython"
  version=$(printf '%s\n' "$line" | cut -d' ' -f2)
  version=${version%.*}
  stamp_file=$out/.python-linux.stamp versions=$out/.python-linux.versions new=$out/.python-new
  stamp=$({ echo "$target $ubuntu"; echo "$line"
    cat "$root/packaging/appimage/elf-check.sh" "$common/targets.sh" "$common/python-linux.sh"; } |
    sha256_of_python) || die "a script cannot be read"
  if [ -f "$stamp_file" ] && [ "$(cat "$stamp_file")" = "$stamp" ] && [ -s "$versions" ] &&
    whole_python "$out/python" "$version"; then
    echo "build-python: $out/python is up to date"
    return 0
  fi
  # By itself: a removal that is cut short leaves no stamp beside half a tree.
  rm -f "$stamp_file"
  rm -rf "${out:?}/python" "${new:?}" "$versions"
  command -v docker >/dev/null || die "Docker is needed to build Python: https://docs.docker.com/get-docker/"

  # What the container runs. The source is always in /b and Python is made for
  # /python, so no path in it differs from one build to the next. Then it is
  # moved, looked at and tried. No .pyc is written by a trial (-B).
  inside='
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive SOURCE_DATE_EPOCH=0
apt-get update -qq
apt-get install -y -qq --no-install-recommends build-essential xz-utils zlib1g-dev
dpkg-query -W -f "\${Package} \${Version}\n" zlib1g-dev "gcc-$(gcc -dumpversion)" > /out/versions
mkdir /b
tar -xf /src/Python.tar.xz -C /b --strip-components=1
cd /b
export py_cv_module__ssl=n/a py_cv_module__hashlib=n/a py_cv_module__ctypes=n/a \
  py_cv_module__sqlite3=n/a py_cv_module__curses=n/a py_cv_module__curses_panel=n/a \
  py_cv_module_readline=n/a py_cv_module__bz2=n/a py_cv_module__lzma=n/a \
  py_cv_module__tkinter=n/a py_cv_module__dbm=n/a py_cv_module__gdbm=n/a \
  py_cv_module__uuid=n/a py_cv_module_nis=n/a
printf "%s\n" "*static*" "zlib zlibmodule.c" "binascii binascii.c" > Modules/Setup.local
ZLIB_CFLAGS=" " ZLIB_LIBS="-l:libz.a" ./configure --prefix=/python \
  --disable-test-modules --with-ensurepip=install --without-doc-strings --without-readline \
  --without-static-libpython
make -j"$(nproc)"
make install
# The other commands name the folder Python was made for.
find /python/bin -mindepth 1 ! -name python3 ! -name "python$VERSION" -exec rm -f {} +

LC_ALL=C grep -rlaF "$(printf "\177ELF")" /python > /tmp/may-be
while IFS= read -r f; do
  [ "$(od -An -tx1 -N4 "$f" | tr -d " \n")" = 7f454c46 ] || continue
  strip "$f"
  bash /src/elf-check.sh "$f" 2.35 libc.so.6 libm.so.6 "$LOADER"
  echo "$f" >> /tmp/elf
done < /tmp/may-be
grep -q "^/python/bin/python$VERSION\$" /tmp/elf && grep -q "/lib-dynload/math\." /tmp/elf
echo "looked at $(wc -l < /tmp/elf) programs and modules"

mkdir /elsewhere
mv /python "/elsewhere/another name"
cd "/elsewhere/another name"
bin/python3 -I -B -c "
import importlib, importlib.util, os, sys
here = os.getcwd()
assert sys.prefix == sys.exec_prefix == here, sys.prefix
assert all(p.startswith(here + os.sep) for p in sys.path), sys.path
for name in (\"asyncio array base64 contextlib dataclasses decimal fcntl hashlib http.client ipaddress json \"
             \"logging math multiprocessing pip secrets select shlex shutil signal socket struct \"
             \"subprocess tempfile termios threading typing unicodedata urllib.parse uuid zlib zoneinfo\").split():
    importlib.import_module(name)
import hashlib, zlib
assert {\"zlib\", \"binascii\"} <= set(sys.builtin_module_names)
assert zlib.decompress(zlib.compress(b\"x\" * 999)) == b\"x\" * 999
assert hashlib.sha256(b\"\").hexdigest().startswith(\"e3b0c442\")
for name in os.environ:
    if name.startswith(\"py_cv_module_\"):
        name = name[len(\"py_cv_module_\"):]
        assert importlib.util.find_spec(name) is None, name
"
tar -cf /out/python.tar .
chown "$HOST_UID:$HOST_GID" /out/python.tar /out/versions
'
  echo "build-python: building Python for $target in a $ubuntu container"
  mkdir "$work/python-out"
  docker run --rm --platform="$platform" \
    --volume="$archive":/src/Python.tar.xz:ro \
    --volume="$root/packaging/appimage/elf-check.sh":/src/elf-check.sh:ro \
    --volume="$work/python-out":/out --env=LOADER="$loader" --env=VERSION="$version" \
    --env=HOST_UID="$(id -u)" --env=HOST_GID="$(id -g)" \
    "$ubuntu" bash -c "$inside" > "$work/python.log" 2>&1 ||
    { tail -n 40 "$work/python.log" >&2; die "Python did not build"; }

  grep -q '^zlib1g-dev [0-9]' "$work/python-out/versions" || die "the container did not say which zlib it linked"
  mkdir "$new"
  if ! tar -xf "$work/python-out/python.tar" -C "$new" || ! whole_python "$new" "$version"; then
    rm -rf "${new:?}"
    die "the container left no whole Python for $arch"
  fi
  rm -f "$work/python-out/python.tar"
  mv "$new" "$out/python"
  install -m 0644 "$work/python-out/versions" "$versions"
  sync # before the stamp: with it there, Python is taken as whole
  echo "$stamp" > "$stamp_file"
  echo "build-python: $out/python built"
}

# sha256_of_python: the SHA-256 of its input.
sha256_of_python() {
  if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi | cut -d' ' -f1
}

# whole_python FOLDER VERSION: it holds a Python for the target with its library,
# its modules and pip, no other command, and no library to link programs with.
whole_python() {
  [ "$(ls -A "$1/bin" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')" = "python3 python$2 " ] || return 1
  [ -x "$1/bin/python3" ] && is_right "$1/bin/python3" || return 1
  [ -f "$1/lib/python$2/encodings/__init__.py" ] || return 1
  [ -n "$(find "$1/lib/python$2/lib-dynload" -name 'math.*.so' 2>/dev/null)" ] || return 1
  [ -f "$1/lib/python$2/os.py" ] && [ -d "$1/lib/python$2/site-packages/pip" ] || return 1
  [ -z "$(find "$1/lib" -name 'libpython*')" ]
}

# run_new_python TARGET OUT ARG...: runs OUT/python/bin/python3 ARG... in the
# same image, as the caller's user and without a network, and returns its exit
# code. OUT, the repository and the folder of the downloads are there under
# their own paths; only OUT can be written to.
run_new_python() {
  local out=$2 root downloads ubuntu
  use_target "$1"
  shift 2
  root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
  downloads=${PACKAGE_DOWNLOADS:-$root/downloads/packages}
  mkdir -p "$downloads"
  downloads=$(cd "$downloads" && pwd)
  ubuntu=$(bash "$root/scripts/pinned-image.sh" UBUNTU) || die "deploy/build-images.conf has no UBUNTU"
  docker run --rm --platform="$platform" --network=none --user="$(id -u):$(id -g)" \
    --volume="$root":"$root":ro --volume="$downloads":"$downloads":ro --volume="$out":"$out" \
    "$ubuntu" "$out/python/bin/python3" "$@"
}
