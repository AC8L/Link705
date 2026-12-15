#!/usr/bin/env bash
# Tests for scripts/image-metadata.py, on made-up pictures: a JPEG and a PNG
# with or without GPS, camera and date in their EXIF, a JPEG whose XMP holds
# a position, a GPS block with only its version, and a HEIC by its name. Then
# every picture this repository tracks must pass it (when git is at hand).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="$here/image-metadata.py"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# The pictures. exif(ifd0, exif, gps): a little-endian TIFF block whose IFD0
# holds the tags in ifd0 and, when given, pointers to an Exif and a GPS IFD.
python3 -I - "$tmp" <<'EOF'
import struct, sys, zlib
d = sys.argv[1]

def ifd(tags, at, links=()):
    entries = [(t, 3, 1, v) for t, v in tags] + list(links)
    out = struct.pack("<H", len(entries))
    for t, typ, n, v in sorted(entries):
        out += struct.pack("<HHII", t, typ, n, v)
    return out + struct.pack("<I", 0)

def exif(ifd0=(), sub=None, gps=None):
    size = lambda n: 2 + 12 * n + 4
    links, at = [], 8 + size(len(ifd0) + (sub is not None) + (gps is not None))
    blocks = b""
    if sub is not None:
        links.append((0x8769, 4, 1, at)); b = ifd(sub, at); blocks += b; at += len(b)
    if gps is not None:
        links.append((0x8825, 4, 1, at)); b = ifd(gps, at); blocks += b; at += len(b)
    return b"II*\0" + struct.pack("<I", 8) + ifd(ifd0, 8, links) + blocks

def jpeg(name, *app1):
    out = b"\xff\xd8"
    for seg in app1:
        out += b"\xff\xe1" + struct.pack(">H", len(seg) + 2) + seg
    out += b"\xff\xda\x00\x02" + b"GPSLatitude in the image data" + b"\xff\xd9"
    open(f"{d}/{name}", "wb").write(out)

def png(name, exifblock=None):
    chunk = lambda k, b: struct.pack(">I", len(b)) + k + b + struct.pack(">I", zlib.crc32(k + b))
    out = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
    if exifblock is not None:
        out += chunk(b"eXIf", exifblock)
    out += chunk(b"IDAT", zlib.compress(b"\0\0\0\0")) + chunk(b"IEND", b"")
    open(f"{d}/{name}", "wb").write(out)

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
EOF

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

python3 -I "$check" "$tmp/missing.jpg" 2>/dev/null; rc=$?
[ $rc = 2 ] || fail "a missing file: exit $rc"
ok "a missing file: exit 2"

# Every picture this repository tracks.
repo="$here/.."
if command -v git >/dev/null && git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
  out=$(cd "$repo" && git ls-files -z | grep -z -i -E '\.(jpe?g|png|gif|webp|tiff?|heic|heif|dng)$' |
    xargs -0 python3 -I "$check"); rc=$?
  [ $rc = 0 ] || fail "pictures in this repository carry what must not be published:
$out"
  ok "no picture this repository tracks carries a GPS position, a camera, a date or an author"
else
  ok "no git here: the repository's own pictures are not checked (the Mac's make test does)"
fi
