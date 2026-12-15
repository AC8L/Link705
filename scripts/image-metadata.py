#!/usr/bin/env python3
"""scripts/image-metadata.py FILE...

Finds what a picture must not carry into the repositories: where it was
taken (GPS), the camera or phone (make, model, lens, serial number), when it
was taken, and who took it. Photos straight from a phone carry all of it;
a copy made for the README must carry none.

Reads the EXIF block of a JPEG (APP1) or a PNG (eXIf chunk) and their XMP
packets. A HEIC, HEIF or DNG file is refused as it is: it is a camera's
original, never a copy for the web. Nothing outside the standard library.

Prints one line per finding, "FILE: what", and exits 1 if anything was
found, 0 if nothing, 2 if a file could not be read.
"""
import struct
import sys

# EXIF tags that tell where, with what, when or by whom.
IFD0_TAGS = {0x010F: "camera make", 0x0110: "camera model", 0x013B: "artist",
             0x8298: "copyright"}
EXIF_TAGS = {0x9003: "date taken", 0x9004: "date digitized",
             0xA430: "camera owner", 0xA431: "camera serial number",
             0xA433: "lens make", 0xA434: "lens model",
             0xA435: "lens serial number"}
GPS_IFD, EXIF_IFD = 0x8825, 0x8769
# The same, spelt in an XMP packet.
XMP_WORDS = {b"GPSLatitude": "GPS position (XMP)", b"GPSLongitude": "GPS position (XMP)",
             b"tiff:Make": "camera make (XMP)", b"tiff:Model": "camera model (XMP)",
             b"DateTimeOriginal": "date taken (XMP)", b"photoshop:DateCreated": "date taken (XMP)",
             b"exifEX:LensModel": "lens model (XMP)", b"aux:SerialNumber": "camera serial number (XMP)"}
ORIGINALS = (".heic", ".heif", ".dng")


def ifd_tags(tiff, off, end):
    """The tags of the IFD at off in a TIFF block, as {tag: value field}."""
    if off + 2 > len(tiff):
        return {}
    n = struct.unpack(end + "H", tiff[off:off + 2])[0]
    tags = {}
    for i in range(n):
        e = off + 2 + 12 * i
        if e + 12 > len(tiff):
            break
        tag, _typ, _count, value = struct.unpack(end + "HHII", tiff[e:e + 12])
        tags[tag] = value
    return tags


def exif_findings(tiff):
    if len(tiff) < 8 or tiff[:2] not in (b"II", b"MM"):
        return []
    end = "<" if tiff[:2] == b"II" else ">"
    ifd0 = ifd_tags(tiff, struct.unpack(end + "I", tiff[4:8])[0], end)
    found = [name for tag, name in IFD0_TAGS.items() if tag in ifd0]
    if GPS_IFD in ifd0:
        gps = ifd_tags(tiff, ifd0[GPS_IFD], end)
        # Tag 0 is only the GPS block's version: anything else is a position,
        # a time or a direction.
        if any(t != 0 for t in gps):
            found.append("GPS position")
    if EXIF_IFD in ifd0:
        sub = ifd_tags(tiff, ifd0[EXIF_IFD], end)
        found += [name for tag, name in EXIF_TAGS.items() if tag in sub]
    return found


def xmp_findings(data):
    return [name for word, name in XMP_WORDS.items() if word in data]


def jpeg_findings(data):
    found, i = [], 2
    while i + 4 <= len(data) and data[i] == 0xFF:
        marker = data[i + 1]
        if marker == 0xDA:  # the image data starts: no more metadata
            break
        size = struct.unpack(">H", data[i + 2:i + 4])[0]
        seg = data[i + 4:i + 2 + size]
        if marker == 0xE1 and seg.startswith(b"Exif\0\0"):
            found += exif_findings(seg[6:])
        elif marker == 0xE1:
            found += xmp_findings(seg)
        i += 2 + size
    return found


def png_findings(data):
    found, i = [], 8
    while i + 8 <= len(data):
        size, kind = struct.unpack(">I4s", data[i:i + 8])
        chunk = data[i + 8:i + 8 + size]
        if kind == b"eXIf":
            found += exif_findings(chunk)
        elif kind in (b"iTXt", b"tEXt", b"zTXt"):
            found += xmp_findings(chunk)
        elif kind == b"IEND":
            break
        i += 12 + size
    return found


def findings(path):
    if path.lower().endswith(ORIGINALS):
        return ["a camera's original file (HEIC, HEIF or DNG): publish a copy made for the web"]
    with open(path, "rb") as f:
        data = f.read()
    if data[:2] == b"\xff\xd8":
        found = jpeg_findings(data)
    elif data[:8] == b"\x89PNG\r\n\x1a\n":
        found = png_findings(data)
    else:
        found = xmp_findings(data)
    return list(dict.fromkeys(found))


def main(paths):
    status = 0
    for p in paths:
        try:
            found = findings(p)
        except OSError as e:
            print(f"{p}: cannot read: {e.strerror}", file=sys.stderr)
            return 2
        if found:
            print(f"{p}: {', '.join(found)}")
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
