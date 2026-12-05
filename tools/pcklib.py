"""Godot 4 PCK (pack) reading and writing, shared by the port's tools.

A pack is standalone (.pck) or appended to an exported executable (the game's .exe / .x86_64): then its size and the
magic "GDPC" are the executable's last 12 bytes. Layout (version 2, Godot 4.x):
  "GDPC", u32 pack version, u32 engine major/minor/patch, u32 flags, u64 file base, 16 reserved u32,
  u32 file count, then per file: u32 path length (padded to 4), path, u64 offset, u64 size, md5[16], u32 flags,
  then the file data (offsets relative to the file base; 16-byte aligned here).
"""
import hashlib, struct, sys
from collections import namedtuple

MAGIC = b"GDPC"
PACK_DIR_ENCRYPTED = 1  # pack flag: the directory is encrypted
PACK_REL_FILEBASE = 2  # pack flag: the file base is relative to the pack start (embedded packs)
FILE_ENCRYPTED = 1  # file flag
HEADER_SIZE = 4 + 16 + 12 + 64
ALIGN = 16
CHUNK = 1 << 24

Entry = namedtuple("Entry", "path offset size md5 flags")  # offset: absolute, in the file the pack was read from


def find_pck(f):
    """(start, size) of the pack in f: a standalone pack, or one embedded at the end of an executable."""
    f.seek(0, 2)
    end = f.tell()
    f.seek(0)
    if f.read(4) == MAGIC:
        return 0, end
    f.seek(end - 12)
    size, magic = struct.unpack("<Q4s", f.read(12))
    if magic != MAGIC:
        sys.exit("no PCK found")
    start = end - 12 - size
    f.seek(start)
    if f.read(4) != MAGIC:
        sys.exit("bad PCK header at %d" % start)
    return start, size


def read_pck(f):
    """((pack version, major, minor, patch), [Entry]) of the pack in f."""
    start, _ = find_pck(f)
    f.seek(start + 4)
    version = struct.unpack("<4I", f.read(16))
    flags, file_base = 0, 0
    if version[0] >= 2:
        flags, file_base = struct.unpack("<IQ", f.read(12))
    f.read(64)
    if flags & PACK_DIR_ENCRYPTED:
        sys.exit("encrypted PCK not supported")
    if flags & PACK_REL_FILEBASE:
        file_base += start
    (count,) = struct.unpack("<I", f.read(4))
    entries = []
    for _ in range(count):
        (plen,) = struct.unpack("<I", f.read(4))
        path = f.read(plen).rstrip(b"\0").decode("utf-8")
        off, size = struct.unpack("<QQ", f.read(16))
        md5 = f.read(16)
        eflags = struct.unpack("<I", f.read(4))[0] if version[0] >= 2 else 0
        entries.append(Entry(path, file_base + off, size, md5, eflags))
    return version, entries


def copy_range(src, offset, size, out):
    """Copies size bytes at offset of src to out, in chunks."""
    src.seek(offset)
    left = size
    while left:
        b = src.read(min(left, CHUNK))
        if not b:
            sys.exit("unexpected end of file")
        out.write(b)
        left -= len(b)


def _pad(n, align):
    return (align - n % align) % align


def write_pck(dst, engine_version, items):
    """Writes a version 2 pack. items: [(path, data)] where data is bytes, or (file, offset, size) to copy from."""
    names, sizes, md5s = [], [], []
    for path, data in items:
        b = path.encode()
        names.append(b + b"\0" * _pad(len(b), 4))
        if isinstance(data, bytes):
            sizes.append(len(data))
            md5s.append(hashlib.md5(data).digest())
        else:
            sizes.append(data[2])
            md5s.append(data[3] if len(data) > 3 else b"\0" * 16)
    dir_size = 4 + sum(4 + len(n) + 16 + 16 + 4 for n in names)
    file_base = HEADER_SIZE + dir_size
    file_base += _pad(file_base, ALIGN)
    offsets, cur = [], 0
    for s in sizes:
        offsets.append(cur)
        cur += s + _pad(s, ALIGN)
    with open(dst, "wb") as o:
        o.write(MAGIC + struct.pack("<4I", 2, *engine_version) + struct.pack("<IQ", 0, file_base) + b"\0" * 64)
        o.write(struct.pack("<I", len(names)))
        for i, n in enumerate(names):
            o.write(struct.pack("<I", len(n)) + n + struct.pack("<QQ", offsets[i], sizes[i]) + md5s[i] + struct.pack("<I", 0))
        o.write(b"\0" * (file_base - o.tell()))
        for (path, data), size in zip(items, sizes):
            if isinstance(data, bytes):
                o.write(data)
            else:
                copy_range(data[0], data[1], size, o)
            o.write(b"\0" * _pad(size, ALIGN))
    return len(names)
