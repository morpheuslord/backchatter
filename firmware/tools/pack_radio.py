#!/usr/bin/env python3
"""Wraps the radio chip's image so the main chip can check and install it.

  pack_radio.py IMAGE OUT VERSION

The version in front is the one the image itself reports once it runs. The main
chip compares the two to see whether an update is needed, so they must agree.
"""
import struct
import sys
import zlib

src, dst, expected = sys.argv[1:]
image = open(src, "rb").read()
if image[0] != 0xE9 or struct.unpack_from("<H", image, 12)[0] != 13:
    sys.exit(f"{src} is not an ESP32-C6 image")
if len(image) + 32 > 0x1C0000:
    sys.exit("The radio image is too big for the C6's update slot")
# The app description follows the image header and the first segment's header.
if struct.unpack_from("<I", image, 32)[0] != 0xABCD5432:
    sys.exit(f"{src} has no app description")
version = image[48:80].split(b"\0")[0].decode()
if version != f"bc-{expected}":
    sys.exit(f"The radio image calls itself {version}, not bc-{expected}. Delete radio/build and build again")
with open(dst, "wb") as out:
    out.write(struct.pack("<4sII20s", b"BCRF", len(image), zlib.crc32(image), expected.encode()) + image)
