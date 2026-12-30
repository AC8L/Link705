#!/usr/bin/env python3
"""scripts/image-metadata.py FILE...
scripts/image-metadata.py --extensions

Finds what a picture must not carry into the repositories: where it was
taken (GPS), the camera or phone (make, model, lens, serial number), when it
was taken, and who took it. Photos straight from a phone carry all of it;
a copy made for the README must carry none.

Read, for the tags and words in the tables below and no others: the EXIF
block of a JPEG (APP1), a PNG (eXIf chunk) and a WebP (EXIF chunk), and a
TIFF's own tags, which are the same; the XMP packets of a JPEG, a PNG and a
WebP; the names of a PNG's text fields, for Author and Creation Time.
Only searched for the words of an XMP packet: a GIF, which has no EXIF, and a
TIFF beside its tags.
Refused as it is: a HEIC, HEIF or DNG file, a camera's original and never a
copy for the web; an AVIF, a JPEG XL and the other formats in UNREADABLE,
which this check cannot read; a JPEG or TIFF with an IPTC block that is not
empty; tags in a SubIFD; a PNG with a raw metadata profile in its text;
a file whose first bytes are not those of the format its name says; anything
behind the end of a JPEG, PNG or WebP, where phones put a second picture or a
film.
Not looked at: a camera's MakerNote; a JPEG's comments and the other parts of
its Photoshop block, and that block in a TIFF; XMP in UTF-16, or with a word
split between two segments; a PNG's other text fields and its tIME chunk; a
GIF's comments; what is written in the picture itself.
Nothing outside the standard library.

Prints one line per finding, "FILE: what", and exits 1 if anything was
found, 0 if nothing, 2 if a file could not be read, was cut short or could
not be followed to its end, or if no file was named. A file that cannot be
read does not keep the others from being looked at. With exit 1, one line on
standard error says what to do.

--extensions prints the extensions of all pictures the check reads or
refuses, one a line in small letters: what asks the check selects by them.
"""
import re
import struct
import sys
import zlib

# EXIF tags that tell where, with what, when or by whom.
IFD0_TAGS = {0x010F: "camera make", 0x0110: "camera model", 0x013B: "artist",
             0x8298: "copyright", 0x0132: "date and time", 0x9C9D: "author",
             0x83BB: "IPTC block", 0x014A: "more tags in a SubIFD"}
EXIF_TAGS = {0x9003: "date taken", 0x9004: "date digitized",
             0xA430: "camera owner", 0xA431: "camera serial number",
             0xA433: "lens make", 0xA434: "lens model",
             0xA435: "lens serial number"}
GPS_IFD, EXIF_IFD = 0x8825, 0x8769
# The same, spelt in an XMP packet.
XMP_WORDS = {b"GPSLatitude": "GPS position (XMP)", b"GPSLongitude": "GPS position (XMP)",
             b"tiff:Make": "camera make (XMP)", b"tiff:Model": "camera model (XMP)",
             b"DateTimeOriginal": "date taken (XMP)", b"photoshop:DateCreated": "date taken (XMP)",
             b"dc:creator": "author (XMP)", b"xmp:CreateDate": "date created (XMP)",
             b"exifEX:LensModel": "lens model (XMP)", b"aux:SerialNumber": "camera serial number (XMP)"}
PNG_KEYS = {b"author": "author", b"creation time": "creation time"}
FORMATS = {".jpg": "JPEG", ".jpeg": "JPEG", ".jpe": "JPEG", ".jfif": "JPEG",
           ".png": "PNG", ".webp": "WebP", ".tif": "TIFF", ".tiff": "TIFF",
           ".gif": "GIF"}
ORIGINALS = (".heic", ".heif", ".dng")
UNREADABLE = (".avif", ".jxl", ".jp2", ".hif", ".bmp", ".psd", ".cr2", ".cr3",
              ".nef", ".arw", ".raf", ".orf", ".rw2")
PHOTOSHOP = b"Photoshop 3.0\0"
BEHIND = "data after the end of the picture"
# A marker in a JPEG's image data, where FF 00 is a plain FF and FF D0 to
# FF D7 only divide it.
NEXT_MARKER = re.compile(rb"\xff+[^\x00\xd0-\xd7\xff]")
MAX_TEXT = 16 * 1024 * 1024


class Unreadable(Exception):
    """The file cannot be followed to its end, so nothing is known of it."""


def unpack(fmt, data, off):
    """struct.unpack at off, or Unreadable where the data ends before."""
    if off + struct.calcsize(fmt) > len(data):
        raise Unreadable("it is cut short")
    return struct.unpack_from(fmt, data, off)


def part(data, off, size):
    if off + size > len(data):
        raise Unreadable("it is cut short")
    return data[off:off + size]


def ifd_tags(tiff, off, end):
    """The IFD at off in a TIFF block: {tag: value field}, the next's offset."""
    n = unpack(end + "H", tiff, off)[0]
    tags = {}
    for i in range(n):
        tag, _typ, _count, value = unpack(end + "HHII", tiff, off + 2 + 12 * i)
        tags[tag] = value
    return tags, unpack(end + "I", tiff, off + 2 + 12 * n)[0]


def exif_findings(tiff):
    if tiff[:4] not in (b"II*\0", b"MM\0*"):
        raise Unreadable("its EXIF block is not one")
    end = "<" if tiff[:2] == b"II" else ">"
    found, seen = [], set()
    off = unpack(end + "I", tiff, 4)[0]
    # One IFD for each page of a TIFF; in a photo the second is its thumbnail.
    while off and off not in seen:
        seen.add(off)
        ifd, off = ifd_tags(tiff, off, end)
        # A TIFF can hold the EXIF tags here too.
        found += [name for tag, name in (IFD0_TAGS | EXIF_TAGS).items() if tag in ifd]
        if GPS_IFD in ifd:
            gps, _ = ifd_tags(tiff, ifd[GPS_IFD], end)
            # Tag 0 is only the GPS block's version: anything else is a
            # position, a time or a direction.
            if any(t != 0 for t in gps):
                found.append("GPS position")
        if EXIF_IFD in ifd:
            sub, _ = ifd_tags(tiff, ifd[EXIF_IFD], end)
            found += [name for tag, name in EXIF_TAGS.items() if tag in sub]
    if not seen:
        raise Unreadable("its EXIF block has no tags")
    return found


def xmp_findings(data):
    return [name for word, name in XMP_WORDS.items() if word in data]


def photoshop_findings(block):
    """The findings in a JPEG's Photoshop block: an IPTC part with content."""
    i = 0
    while i < len(block):
        if part(block, i, 4) != b"8BIM":
            raise Unreadable("its Photoshop block cannot be followed")
        number, name = unpack(">HB", block, i + 4)
        i += 6 + (name + 2) // 2 * 2  # the name and its length, an even number
        size = unpack(">I", block, i)[0]
        if number == 0x0404 and part(block, i + 4, size).strip(b"\0"):
            return ["IPTC block"]
        part(block, i + 4, size)
        i += 4 + size + size % 2
    return []


def jpeg_findings(data):
    found, i, photoshop = [], 2, b""
    while True:
        if part(data, i, 2)[0] != 0xFF:
            raise Unreadable("it has no marker where one must be")
        marker = data[i + 1]
        if marker == 0xFF:  # a fill byte
            i += 1
            continue
        if marker == 0xD9:
            break
        size = unpack(">H", data, i + 2)[0]
        if size < 2:
            raise Unreadable("it has a segment without a length")
        seg = part(data, i + 4, size - 2)
        if marker == 0xE1 and seg.startswith(b"Exif\0"):
            found += exif_findings(seg[6:])
        elif marker == 0xE1:
            found += xmp_findings(seg)
        elif marker == 0xED and seg.startswith(PHOTOSHOP):
            photoshop += seg[len(PHOTOSHOP):]  # it can go on in the next
        elif marker == 0xED and b"8BIM" in seg:
            raise Unreadable("its Photoshop block cannot be followed")
        i += 2 + size
        if marker == 0xDA:  # the image data, up to the next marker
            m = NEXT_MARKER.search(data, i)
            if not m:
                raise Unreadable("it is cut short")
            i = m.start()
    found += photoshop_findings(photoshop)
    return found + ([BEHIND] if data[i + 2:].strip(b"\0") else [])


def inflate(data):
    z = zlib.decompressobj()
    try:
        out = z.decompress(data, MAX_TEXT)
    except zlib.error:
        raise Unreadable("it has a compressed text that is none") from None
    if not z.eof:
        raise Unreadable("it has a compressed text that is cut short or too long")
    return out


def png_text(kind, chunk):
    """The findings in a text chunk, whose text can be compressed."""
    key, _, rest = chunk.partition(b"\0")
    if key.lower().startswith(b"raw profile type"):
        return ["raw metadata profile"]
    if key.lower() in PNG_KEYS:
        return [PNG_KEYS[key.lower()]]
    if kind == b"zTXt":
        rest = inflate(rest[1:])
    elif kind == b"iTXt" and rest[:1] == b"\1":
        rest = inflate(rest[2:].split(b"\0", 2)[-1])
    return xmp_findings(key + b"\0" + rest)


def png_findings(data):
    found, i, kind = [], 8, b""
    while kind != b"IEND":
        size, kind = unpack(">I4s", data, i)
        chunk = part(data, i + 8, size + 4)[:size]  # and its checksum
        if kind == b"eXIf":
            found += exif_findings(chunk)
        elif kind in (b"iTXt", b"tEXt", b"zTXt"):
            found += png_text(kind, chunk)
        i += 12 + size
    return found + ([BEHIND] if data[i:].strip(b"\0") else [])


def webp_findings(data):
    stop = 8 + unpack("<I", data, 4)[0]
    riff, found, i = part(data, 0, stop), [], 12
    while i < stop:
        kind, size = unpack("<4sI", riff, i)
        chunk = part(riff, i + 8, size)
        if kind == b"EXIF":
            found += exif_findings(chunk[6:] if chunk.startswith(b"Exif\0") else chunk)
        elif kind == b"XMP ":
            found += xmp_findings(chunk)
        i += 8 + size + size % 2
    return found + ([BEHIND] if data[stop:].strip(b"\0") else [])


def gif_findings(data):
    if len(data) < 14 or data.rstrip(b"\0")[-1:] != b";":
        raise Unreadable("it is cut short")
    return xmp_findings(data)


def tiff_findings(data):
    return exif_findings(data) + xmp_findings(data)


READERS = {"JPEG": jpeg_findings, "PNG": png_findings, "WebP": webp_findings,
           "TIFF": tiff_findings, "GIF": gif_findings}


def format_of(data):
    """The format the first bytes tell, None for one that is not read."""
    if data[:2] == b"\xff\xd8":
        return "JPEG"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "PNG"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "WebP"
    if data[:4] in (b"II*\0", b"MM\0*"):
        return "TIFF"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "GIF"
    return None


def findings(path):
    name = path.lower()
    if name.endswith(ORIGINALS):
        return ["a camera's original file (HEIC, HEIF or DNG): publish a copy made for the web"]
    if name.endswith(UNREADABLE):
        return ["a picture format this check cannot read: publish a JPEG or PNG copy"]
    with open(path, "rb") as f:
        data = f.read()
    if not data:
        raise Unreadable("it is empty")
    said = next((fmt for ext, fmt in FORMATS.items() if name.endswith(ext)), None)
    is_a = format_of(data)
    if not said and not is_a:
        raise Unreadable("it is no picture this check knows")
    # Read as what it is, whatever its name says.
    found = READERS.get(is_a, xmp_findings)(data)
    if said and said != is_a:
        found.insert(0, f"is not a {said} by its first bytes")
    return list(dict.fromkeys(found))


REMEDY = "Remove the picture's metadata (for example with exiftool -all= FILE) and try again."


def main(args):
    if args == ["--extensions"]:
        print("\n".join([*FORMATS, *ORIGINALS, *UNREADABLE]))
        return 0
    if not args:
        print("image-metadata: no files to look at", file=sys.stderr)
        return 2
    # A file name that is not UTF-8 is printed too.
    sys.stdout.reconfigure(errors="backslashreplace")
    status = 0
    for p in args:
        try:
            found = findings(p)
        # Python's own exit code for an error is 1, which means a finding here.
        except Exception as e:
            why = getattr(e, "strerror", None) or str(e) or type(e).__name__
            print(f"{p}: cannot read: {why}", file=sys.stderr)
            status = 2
            continue
        if found:
            print(f"{p}: {', '.join(found)}")
            status = max(status, 1)
    if status == 1:
        # Behind the findings, not among them: sync-public.sh reads those.
        sys.stdout.flush()
        print(REMEDY, file=sys.stderr)
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
