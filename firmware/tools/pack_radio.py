#!/usr/bin/env python3
"""Wraps the radio chip's image so the main chip can check and install it."""
import struct
import sys
import zlib

src, dst, version = sys.argv[1:]
image = open(src, "rb").read()
if image[0] != 0xE9 or struct.unpack_from("<H", image, 12)[0] != 13:
    sys.exit(f"{src} is not an ESP32-C6 image")
if len(image) + 32 > 0x1C0000:
    sys.exit("The radio image is too big for the C6's update slot")
with open(dst, "wb") as out:
    out.write(struct.pack("<4sII20s", b"BCRF", len(image), zlib.crc32(image), version.encode()) + image)
