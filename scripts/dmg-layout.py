#!/usr/bin/env python3
"""Writes the .DS_Store that tells Finder how to show the disk image: the app on the left,
Applications on the right, no toolbar or sidebar. Finder reads this file when the disk opens.
Usage: dmg-layout.py <folder> <name>=<x>,<y> ..."""
import plistlib
import struct
import sys


def record(name, code, kind, value):
    raw = name.encode("utf-16-be")
    return struct.pack(">I", len(raw) // 2) + raw + code + kind + value


def blob(data):
    return struct.pack(">I", len(data)) + data


def store(records):
    """One leaf of Finder's B-tree, inside its block allocator. Block addresses hold their size in the low bits."""
    leaf = struct.pack(">II", 0, len(records)) + b"".join(records)
    assert len(leaf) <= 4096
    header, info, tree, node = (0, 5), (2048, 11), (32, 5), (4096, 12)
    blocks = [offset | bits for offset, bits in (info, tree, node)]
    table = struct.pack(">II", len(blocks), 0) + struct.pack(">256I", *blocks, *[0] * (256 - len(blocks)))
    table += struct.pack(">I", 1) + b"\x04DSDB" + struct.pack(">I", 1)
    # Every other piece of the 2 GB address space is listed as free, by size.
    used, free = sorted([header, info, tree, node]), [[] for _ in range(32)]
    at = 0
    for offset, bits in used + [(1 << 31, 0)]:
        while at < offset:
            size = min((at & -at).bit_length() - 1 if at else 31, (offset - at).bit_length() - 1)
            free[size].append(at)
            at += 1 << size
        at = offset + (1 << bits)
    table += b"".join(struct.pack(f">I{len(f)}I", len(f), *f) for f in free)
    assert len(table) <= 2048
    data = bytearray(4 + 8192)
    data[0:4] = struct.pack(">I", 1)
    data[4:36] = b"Bud1" + struct.pack(">III", 2048, 2048, 2048) + bytes.fromhex("0000100c000000870000200b00000000")
    data[4 + 32 : 4 + 52] = struct.pack(">5I", 2, 0, len(records), 1, 4096)
    data[4 + 2048 : 4 + 2048 + len(table)] = table
    data[4 + 4096 : 4 + 4096 + len(leaf)] = leaf
    return bytes(data)


window = dict(
    WindowBounds="{{240, 240}, {600, 490}}", ContainerShowSidebar=False, ShowSidebar=False, ShowToolbar=False,
    ShowStatusBar=False, ShowPathbar=False, ShowTabView=False,
)
icons = dict(
    viewOptionsVersion=1, arrangeBy="none", iconSize=104.0, textSize=13.0, labelOnBottom=True, gridSpacing=100.0,
    gridOffsetX=0.0, gridOffsetY=0.0, scrollPositionX=0.0, scrollPositionY=0.0, showIconPreview=True, showItemInfo=False,
    backgroundType=0, backgroundColorRed=1.0, backgroundColorGreen=1.0, backgroundColorBlue=1.0,
)
plist = lambda value: blob(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))
records = [
    (".", b"bwsp", b"blob", plist(window)), (".", b"icvl", b"type", b"icnv"), (".", b"icvp", b"blob", plist(icons)),
    (".", b"vSrn", b"long", struct.pack(">I", 1)),
]
for place in sys.argv[2:]:
    name, _, at = place.rpartition("=")
    x, y = map(int, at.split(","))
    records.append((name, b"Iloc", b"blob", blob(struct.pack(">II", x, y) + b"\xff" * 6 + b"\0\0")))
records.sort(key=lambda r: (r[0].lower(), r[1]))
with open(sys.argv[1] + "/.DS_Store", "wb") as file:
    file.write(store([record(*r) for r in records]))
