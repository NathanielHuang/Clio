from pathlib import Path
from struct import pack
import sys

def block(kind, data):
    return kind.encode("ascii") + pack(">I", 8 + len(data)) + data

icons = []
for n, normal, retina in [(16,"icp4","ic11"),(32,"icp5","ic12"),(128,"ic07","ic13"),(256,"ic08","ic14"),(512,"ic09","ic10")]:
    for tag, suffix in ((normal,""), (retina,"@2x")):
        png = Path(sys.argv[1],f"icon_{n}x{n}{suffix}.png").read_bytes()
        icons.append(block(tag, png))
Path(sys.argv[2]).write_bytes(block("icns", b"".join(icons)))
