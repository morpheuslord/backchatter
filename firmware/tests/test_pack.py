"""The radio image's name must match the image, or the board asks for an update
it already has, over and over."""
import pathlib
import struct
import subprocess
import sys
import tempfile

TOOL = pathlib.Path(__file__).parent.parent / "tools" / "pack_radio.py"


def image(version):
    head = bytearray(32)
    head[0] = 0xE9
    struct.pack_into("<H", head, 12, 13)
    return bytes(head) + struct.pack("<I12x32s", 0xABCD5432, version) + bytes(64)


with tempfile.TemporaryDirectory() as d:
    src, dst = pathlib.Path(d, "in.bin"), pathlib.Path(d, "out.bin")

    def pack(inside, name):
        src.write_bytes(image(inside))
        return subprocess.run([sys.executable, "-I", str(TOOL), str(src), str(dst), name], capture_output=True, text=True)

    assert pack(b"bc-1.0.1-test4", "1.0.1-test4").returncode == 0
    out = dst.read_bytes()
    assert out[:4] == b"BCRF" and out[12:32].rstrip(b"\0") == b"1.0.1-test4" and out[32:] == src.read_bytes()
    old = pack(b"bc-1.0.1", "1.0.1-test4")
    assert old.returncode and "calls itself bc-1.0.1" in old.stderr
print("test_pack: passed")
