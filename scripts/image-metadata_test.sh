#!/usr/bin/env bash
# Tests for scripts/image-metadata.py, on made-up pictures: a JPEG and a PNG
# with or without GPS, camera and date in their EXIF, a JPEG whose XMP holds
# a position, a GPS block with only its version, a HEIC by its name; the same
# for TIFF, WebP and GIF; pictures cut short, and names that do not tell the
# format. Then every picture this repository tracks must pass it. Where there
# is no usable git that is not checked, and in CI that is a failure.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$here/image-metadata.py"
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

# The pictures. exif(ifd0, exif, gps, e): a TIFF block, little-endian unless e
# is ">", whose IFD0 holds the tags in ifd0 and, when given, pointers to an
# Exif and a GPS IFD.
python3 -I - "$tmp" <<'EOF'
import struct, sys, zlib
d = sys.argv[1]

def ifd(tags, at, links=(), e="<", after=0):
    entries = [(t, 3, 1, v) for t, v in tags] + list(links)
    out = struct.pack(e + "H", len(entries))
    for t, typ, n, v in sorted(entries):
        out += struct.pack(e + "HHII", t, typ, n, v)
    return out + struct.pack(e + "I", after)

def exif(ifd0=(), sub=None, gps=None, e="<"):
    size = lambda n: 2 + 12 * n + 4
    links, at = [], 8 + size(len(ifd0) + (sub is not None) + (gps is not None))
    blocks = b""
    if sub is not None:
        links.append((0x8769, 4, 1, at)); b = ifd(sub, at, e=e); blocks += b; at += len(b)
    if gps is not None:
        links.append((0x8825, 4, 1, at)); b = ifd(gps, at, e=e); blocks += b; at += len(b)
    head = b"II*\0" if e == "<" else b"MM\0*"
    return head + struct.pack(e + "I", 8) + ifd(ifd0, 8, links, e) + blocks

def write(name, data):
    open(f"{d}/{name}", "wb").write(data)
    return data

def jpeg(name, *app1):
    out = b"\xff\xd8"
    for seg in app1:
        out += b"\xff\xe1" + struct.pack(">H", len(seg) + 2) + seg
    out += b"\xff\xda\x00\x02" + b"GPSLatitude in the image data" + b"\xff\xd9"
    return write(name, out)

def png(name, exifblock=None, *chunks):
    chunk = lambda k, b: struct.pack(">I", len(b)) + k + b + struct.pack(">I", zlib.crc32(k + b))
    out = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
    if exifblock is not None:
        out += chunk(b"eXIf", exifblock)
    for k, b in chunks:
        out += chunk(k, b)
    out += chunk(b"IDAT", zlib.compress(b"\0\0\0\0")) + chunk(b"IEND", b"")
    return write(name, out)

def webp(name, *chunks):
    body = b"WEBP"
    for k, b in ((b"VP8L", b"GPSLatitude in the image data"),) + chunks:
        body += k + struct.pack("<I", len(b)) + b + b"\0" * (len(b) % 2)
    return write(name, b"RIFF" + struct.pack("<I", len(body)) + body)

def gif(name, comment=b""):
    out = b"GIF89a" + struct.pack("<HHBBB", 1, 1, 0, 0, 0)
    if comment:
        out += b"\x21\xfe" + bytes([len(comment)]) + comment + b"\0"
    return write(name, out + b"\x2c" + struct.pack("<HHHHB", 0, 0, 1, 1, 0) + b"\x02\x02\x4c\x01\0;")

phone = exif(ifd0=[(0x010F, 1), (0x0110, 1), (0x0112, 1)],
             sub=[(0x9003, 1), (0xA434, 1)], gps=[(0, 1), (1, 1), (2, 1)])
jpeg("phone.jpg", b"Exif\0\0" + phone)
# What ImageIO writes in a copy: orientation and colour space, no more.
jpeg("copy.jpg", b"Exif\0\0" + exif(ifd0=[(0x0112, 1)], sub=[(0xA001, 1)]))
jpeg("bare.jpg")
jpeg("version-only.jpg", b"Exif\0\0" + exif(ifd0=[(0x0112, 1)], gps=[(0, 1)]))
jpeg("xmp.jpg", b"http://ns.adobe.com/xap/1.0/\0<x:xmpmeta><exif:GPSLatitude>38,53N</exif:GPSLatitude></x:xmpmeta>")
png("screen.png", exif(ifd0=[(0x0112, 1)]))
png("camera.png", exif(ifd0=[(0x0110, 1)]))
png("plain.png")
open(f"{d}/IMG_0001.HEIC", "wb").write(b"\0\0\0\x18ftypheic")

place = dict(ifd0=[(0x0112, 1)], gps=[(0, 1), (2, 1)])
clean = exif(ifd0=[(0x0112, 1)], sub=[(0xA001, 1)])
xmp = b"<x:xmpmeta><exif:GPSLatitude>38,53N</exif:GPSLatitude></x:xmpmeta>"
jpg = jpeg("place.jpg", b"Exif\0\0" + exif(**place))
pic = png("place.png", exif(**place))
little = write("little.tif", exif(**place))
write("big.TIFF", exif(**place, e=">"))
write("clean.tif", clean)
write("clean-big.tiff", exif(ifd0=[(0x0112, 1)], sub=[(0xA001, 1)], e=">"))
# A second page, which is where the position is.
first = 8 + 2 + 12 + 4
write("second-page.tif", b"II*\0" + struct.pack("<I", 8) + ifd([(0x0112, 1)], 8, after=first)
      + ifd([], first, [(0x8825, 4, 1, first + 18)]) + ifd([(2, 1)], 0))
web = webp("place.webp", (b"EXIF", exif(**place)))
webp("place-prefix.webp", (b"EXIF", b"Exif\0\0" + exif(**place, e=">")))
webp("xmp.webp", (b"XMP ", xmp))
webp("clean.webp", (b"EXIF", clean))
gif("xmp.gif", xmp)
anim = gif("clean.gif")
png("zipped.png", None, (b"iTXt", b"XML:com.adobe.xmp\0\1\0\0\0" + zlib.compress(xmp)))
png("profile.png", None, (b"zTXt", b"Raw profile type exif\0\0" + zlib.compress(b"\nexif\n 4\n49492a00")))

# Cut short: a few bytes off the end, and in the middle of the metadata.
for name, data in (("jpg", jpg), ("png", pic), ("tif", little), ("webp", web), ("gif", anim)):
    write("cut-end." + name, data[:-3])
    write("cut-early." + name, data[:12])
    write("cut-empty." + name, b"")
# An EXIF block that points outside itself, and one that is none.
jpeg("astray.jpg", b"Exif\0\0II*\0" + struct.pack("<I", 4000))
jpeg("no-exif.jpg", b"Exif\0\0not a TIFF block")
# A second picture behind the first, as phones store one.
write("behind.jpg", jpeg("bare2.jpg") + jpg)
write("behind.png", png("plain2.png") + jpg)

# The other fields that name an author, a place or a date.
def app13(name, *segs):
    out = b"\xff\xd8"
    for seg in segs:
        seg = b"Photoshop 3.0\0" + seg
        out += b"\xff\xed" + struct.pack(">H", len(seg) + 2) + seg
    write(name, out + b"\xff\xda\0\x02data\xff\xd9")

def resource(number, data):
    return (b"8BIM" + struct.pack(">HHI", number, 0, len(data)) + data
            + b"\0" * (len(data) % 2))

digest = resource(0x0425, b"0123456789abcdef")
iptc = digest + resource(0x0404, b"\x1c\x02\x50\0\x04Anna\x1c\x02\x5a\0\x04Oslo")
app13("iptc.jpg", iptc)
app13("iptc-split.jpg", iptc[:33], iptc[33:])
app13("iptc-empty.jpg", resource(0x0404, b"") + digest)
app13("iptc-cut.jpg", iptc[:-4])
xap = b"http://ns.adobe.com/xap/1.0/\0"
jpeg("creator.jpg", xap + b"<dc:creator>Anna</dc:creator>")
jpeg("created.jpg", xap + b"<xmp:CreateDate>2026-01-01</xmp:CreateDate>")
jpeg("datetime.jpg", b"Exif\0\0" + exif(ifd0=[(0x0132, 1)]))
jpeg("xpauthor.jpg", b"Exif\0\0" + exif(ifd0=[(0x9C9D, 1)]))
png("author.png", None, (b"tEXt", b"Author\0Anna"))
png("creation-time.png", None, (b"tEXt", b"Creation Time\x002026-01-01"))
png("software.png", None, (b"tEXt", b"Software\0x"), (b"tEXt", b"Comment\0x"))
write("date-in-ifd0.tif", exif(ifd0=[(0x9003, 1)]))
write("iptc.tif", exif(ifd0=[(0x83BB, 1)]))
write("subifd.tif", exif(ifd0=[(0x014A, 1)]))

for name in ("photo.avif", "photo.JXL"):
    write(name, b"\0\0\0\x18ftypavif")
for ext in ("jpg", "jpeg", "png", "webp", "tif", "tiff", "gif"):
    write("text." + ext, b"this is not a picture at all")
write("really-a.jpg", pic)
write("notes.txt", b"this is not a picture at all")
EOF
[ $? = 0 ] || fail "the made-up pictures could not be made"

out=$(python3 -I "$check" "$tmp/phone.jpg"); rc=$?
[ $rc = 1 ] || fail "a phone's photo: exit $rc"
for w in "camera make" "camera model" "GPS position" "date taken" "lens model"; do
  case "$out" in *"$w"*) ;; *) fail "a phone's photo: no \"$w\" in: $out" ;; esac
done
ok "a phone's photo: its GPS position, camera, lens and date are found, exit 1"

for f in copy.jpg bare.jpg version-only.jpg screen.png plain.png; do
  out=$(python3 -I "$check" "$tmp/$f"); rc=$?
  [ $rc = 0 ] && [ -z "$out" ] || fail "$f: exit $rc, said: $out"
done
ok "a copy with only orientation and colour space, no EXIF, a GPS block with only its version, PNGs without them: nothing found, exit 0"

out=$(python3 -I "$check" "$tmp/xmp.jpg"); rc=$?
[ $rc = 1 ] && [[ "$out" == *"GPS position (XMP)"* ]] || fail "XMP: exit $rc, said: $out"
ok "a position in a JPEG's XMP is found"

out=$(python3 -I "$check" "$tmp/camera.png"); rc=$?
[ $rc = 1 ] && [[ "$out" == *"camera model"* ]] || fail "PNG eXIf: exit $rc, said: $out"
ok "a camera model in a PNG's eXIf is found"

out=$(python3 -I "$check" "$tmp/IMG_0001.HEIC"); rc=$?
[ $rc = 1 ] && [[ "$out" == *"camera's original"* ]] || fail "HEIC: exit $rc, said: $out"
ok "a HEIC is refused as a camera's original"

out=$(python3 -I "$check" "$tmp/bare.jpg" "$tmp/phone.jpg" "$tmp/plain.png"); rc=$?
[ $rc = 1 ] && [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] && [[ "$out" == "$tmp/phone.jpg: "* ]] ||
  fail "several files: exit $rc, said: $out"
ok "several files: only the one with metadata is named"

# What to do about it, once, and apart from the list, which sync-public.sh reads.
remedy="Remove the picture's metadata (for example with exiftool -all= FILE) and try again."
said=$(python3 -I "$check" "$tmp/phone.jpg" "$tmp/bare.jpg" "$tmp/xmp.jpg" 2>&1 >"$tmp/list"); rc=$?
[ $rc = 1 ] && [ "$said" = "$remedy" ] || fail "two pictures with metadata: exit $rc, on standard error: $said"
[ "$(wc -l < "$tmp/list" | tr -d ' ')" = 2 ] && ! grep -q -v -e "^$tmp/phone.jpg: " -e "^$tmp/xmp.jpg: " "$tmp/list" ||
  fail "two pictures with metadata: the list is not theirs alone: $(cat "$tmp/list")"
for f in bare.jpg missing.jpg; do
  python3 -I "$check" "$tmp/$f" 2>&1 | grep -q -F "$remedy" && fail "$f: a remedy without a finding"
done
ok "what to do about a finding is said once, on standard error, and only with a finding"

python3 -I "$check" "$tmp/missing.jpg" 2>/dev/null; rc=$?
[ $rc = 2 ] || fail "a missing file: exit $rc"
ok "a missing file: exit 2"

# expect RC WORDS NAME...: the checker's exit code for each file, and what it
# says, on either output.
expect() {
  local want=$1 words=$2 f; shift 2
  for f in "$@"; do
    out=$(python3 -I "$check" "$tmp/$f" 2>&1); rc=$?
    [ $rc = "$want" ] || fail "$f: exit $rc, not $want, said: $out"
    if [ -z "$words" ]; then [ -z "$out" ] || fail "$f: said: $out"
    else [[ "$out" == "$tmp/$f: "*"$words"* ]] || fail "$f: no \"$words\" in: $out"; fi
  done
}

expect 1 "GPS position" little.tif big.TIFF second-page.tif
expect 0 "" clean.tif clean-big.tiff
ok "a TIFF's own tags are read, of either byte order and on every page: a position is found, a clean one passes"

for f in place.webp place-prefix.webp; do
  expect 1 "GPS position" $f
  [ "$(python3 -I "$check" "$tmp/$f" 2>/dev/null)" = "$tmp/$f: GPS position" ] || fail "$f: more than its EXIF was found: $out"
done
expect 1 "GPS position (XMP)" xmp.webp
expect 0 "" clean.webp
ok "a WebP's EXIF chunk, with or without the Exif prefix, and its XMP are read; a clean one passes"

expect 1 "GPS position (XMP)" xmp.gif
expect 0 "" clean.gif
ok "a GIF is searched for XMP; a clean one passes"

expect 1 "GPS position (XMP)" zipped.png
expect 1 "raw metadata profile" profile.png
ok "a PNG's compressed XMP is read, and a raw profile in its text is refused"

expect 1 "IPTC block" iptc.jpg iptc-split.jpg iptc.tif
expect 1 "author (XMP)" creator.jpg
expect 1 "date created (XMP)" created.jpg
expect 1 "date and time" datetime.jpg
expect 1 "author" xpauthor.jpg author.png
expect 1 "creation time" creation-time.png
expect 1 "date taken" date-in-ifd0.tif
expect 1 "more tags in a SubIFD" subifd.tif
expect 0 "" iptc-empty.jpg software.png
expect 2 "cannot read" iptc-cut.jpg
ok "an author, a place or a date in IPTC, XMP, a photo's own tags or a PNG's text is found; an empty IPTC block and other PNG texts pass"

expect 1 "cannot read" photo.avif photo.JXL
ok "an AVIF and a JPEG XL are refused: the check cannot read them"

expect 2 "cannot read" cut-{end,early,empty}.{jpg,png,tif,webp,gif}
expect 2 "cannot read" astray.jpg no-exif.jpg
ok "a picture cut short, or with an EXIF block that cannot be followed: exit 2"

expect 1 "after the end of the picture" behind.jpg behind.png
ok "something behind the end of a picture is a finding"

expect 1 "is not a" text.{jpg,jpeg,png,webp,tif,tiff,gif}
expect 1 "is not a JPEG" really-a.jpg
expect 1 "GPS position" really-a.jpg
expect 2 "cannot read" notes.txt
ok "a name that does not tell the format is a finding, and the picture is read all the same; a file that is no picture: exit 2"

out=$(python3 -I "$check" "$tmp/cut-end.jpg" "$tmp/phone.jpg" 2>&1); rc=$?
[ $rc = 2 ] && [[ "$out" == *"cut-end.jpg: cannot read"* && "$out" == *"phone.jpg: camera make"* ]] ||
  fail "a file that cannot be read before one with metadata: exit $rc, said: $out"
out=$(python3 -I "$check" 2>&1); rc=$?
[ $rc = 2 ] && [[ "$out" == *"no files"* ]] || fail "no files at all: exit $rc, said: $out"
ok "a file that cannot be read does not hide the others; no files at all: exit 2"

exts=$(python3 -I "$check" --extensions); rc=$?
[ $rc = 0 ] || fail "--extensions: exit $rc"
for e in .jpg .jpeg .png .gif .webp .tif .tiff .heic .heif .dng .avif .jxl; do
  grep -q -x -F -e "$e" <<<"$exts" || fail "--extensions does not name $e"
done
ok "--extensions names every extension the check reads or refuses"

# tracked_pictures REPO: checks every picture git tracks in REPO. The list of
# tracked files is made first, then filtered, then checked, each with its own
# status.
tracked_pictures() {
  local repo=$1 exts e name out rc list="$tmp/tracked" pictures=() n=0
  if ! command -v git >/dev/null || ! git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
    [ -z "${CI:-}${GITHUB_ACTIONS:-}" ] || fail "no usable git here: the repository's own pictures cannot be checked"
    echo "skip - NOT CHECKED: the repository's own pictures (no usable git here)"
    return 0
  fi
  exts=$(python3 -I "$check" --extensions) && [ -n "$exts" ] || fail "the checker does not say which extensions are pictures"
  git -C "$repo" ls-files -z > "$list" || fail "git could not list the files this repository tracks"
  grep -q -v -x -E '[.][A-Za-z0-9]+' <<<"$exts" && fail "the checker's extensions are none: $exts"
  shopt -s nocasematch
  while IFS= read -r -d '' name; do
    for e in $exts; do
      case "$name" in *"$e") pictures+=("./$name"); n=$((n + 1)); break ;; esac
    done
  done < "$list"
  shopt -u nocasematch
  [ "$n" -gt 0 ] || fail "git lists no picture, and this repository tracks some"
  out=$(cd "$repo" && python3 -I "$check" "${pictures[@]}" 2>&1); rc=$?
  case $rc in
    0) ok "none of the $n pictures this repository tracks carries a position, camera, date or author in the fields image-metadata.py reads" ;;
    1) fail "pictures in this repository carry what must not be published:
$out" ;;
    *) fail "the repository's pictures could not all be checked (exit $rc):
$out" ;;
  esac
}

# The same with a pretend git, in the folder of made-up pictures. It lists the
# names in $listed and ends ls-files with $ends.
mkdir "$tmp/bin" "$tmp/broken" "$tmp/empty" || fail "no folders for the pretend git"
cat > "$tmp/bin/git" <<'EOF'
#!/bin/sh
case " $* " in
  *" rev-parse "*) echo .git ;;
  *" ls-files "*) for f in $listed; do printf '%s\0' "$f"; done; exit "$ends" ;;
  *) exit 9 ;;
esac
EOF
printf '#!/bin/sh\nexit 128\n' > "$tmp/broken/git"
chmod +x "$tmp/bin/git" "$tmp/broken/git"
# pretend FOLDER CI LISTED ENDS: sets out and rc.
pretend() {
  out=$(
    unset CI GITHUB_ACTIONS
    [ -z "$2" ] || export "$2"
    export listed="$3" ends="$4"
    if [ "$1" = empty ]; then PATH="$tmp/empty"; else PATH="$tmp/$1:$PATH"; fi
    tracked_pictures "$tmp" 2>&1
  ); rc=$?
}
for folder in empty broken; do
  pretend $folder "" "" 0
  [ $rc = 0 ] && [[ "$out" == "skip - NOT CHECKED"* ]] || fail "git $folder: exit $rc, said: $out"
  for ci in CI=true GITHUB_ACTIONS=true; do
    pretend $folder $ci "" 0
    [ $rc = 1 ] && [[ "$out" == "FAIL: no usable git"* ]] || fail "git $folder, $ci: exit $rc, said: $out"
  done
done
ok "no usable git: said to be not checked, and a failure in CI"
pretend bin "" "copy.jpg" 128
[ $rc = 1 ] && [[ "$out" == "FAIL: git could not list"* ]] || fail "git ls-files fails: exit $rc, said: $out"
pretend bin "" "notes.txt" 0
[ $rc = 1 ] && [[ "$out" == "FAIL: git lists no picture"* ]] || fail "no picture listed: exit $rc, said: $out"
ok "a list of files that cannot be made, or that holds no picture, is a failure"
pretend bin "" "copy.jpg place.webp" 0
[ $rc = 1 ] && [[ "$out" == *"must not be published"*"./place.webp: GPS position"* ]] || fail "a position: exit $rc, said: $out"
pretend bin "" "copy.jpg photo.JXL" 0
[ $rc = 1 ] && [[ "$out" == *"./photo.JXL: "* ]] || fail "a JPEG XL, in capitals: exit $rc, said: $out"
pretend bin "" "copy.jpg missing.jpg" 0
[ $rc = 1 ] && [[ "$out" == *"could not all be checked (exit 2)"*"missing.jpg"* ]] || fail "exit 2: exit $rc, said: $out"
ok "a tracked picture with a position, of a format that cannot be read, or that is not there is a failure"
pretend bin CI=true "copy.jpg notes.txt screen.png" 0
[ $rc = 0 ] && [[ "$out" == "ok - none of the 2 pictures"* ]] || fail "clean pictures: exit $rc, said: $out"
ok "clean pictures pass, and are counted"

# Every picture this repository tracks.
tracked_pictures "$here/.."
finished=yes
