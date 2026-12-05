#!/usr/bin/env python3
"""Put the game's own icon on the Switch program (buckshot_roulette.nro), from the player's game files.

The release NRO carries no game art. make_switch_pck.py (and so build_pack.bat / build_pack.sh) calls set_icon()
with the game's icon (res://misc/icon1.png in the game data): it is scaled to 256x256 and stored as the baseline JPEG
the homebrew menu shows. Plain Python, no extra packages.

usage: nro_icon.py <icon.png> <buckshot_roulette.nro>
"""
import math, struct, sys, zlib

ICON_PATH = "res://misc/icon1.png"
SIZE = 256


# ---------------------------------------------------------------- PNG (8-bit grey/RGB/RGBA, also with a palette)

def png_decode(data):
    """-> (width, height, rows of RGB bytes)"""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, palette = 8, [], None
    w = h = depth = ctype = interlace = None
    while pos < len(data):
        n, t = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if t == b"IHDR":
            w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif t == b"PLTE":
            palette = body
        elif t == b"IDAT":
            idat.append(body)
        elif t == b"IEND":
            break
        pos += 12 + n
    if depth != 8 or interlace != 0 or ctype not in (0, 2, 3, 4, 6):
        raise ValueError("unsupported PNG (depth %s, colour type %s, interlace %s)" % (depth, ctype, interlace))
    bpp = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ctype]
    raw = zlib.decompress(b"".join(idat))
    stride = w * bpp
    prev = bytearray(stride)
    rows = []
    for y in range(h):
        f = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if f == 1:
                line[x] = (line[x] + a) & 255
            elif f == 2:
                line[x] = (line[x] + b) & 255
            elif f == 3:
                line[x] = (line[x] + ((a + b) >> 1)) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        prev = line
        rgb = bytearray(w * 3)
        for x in range(w):
            if ctype == 2:
                rgb[x * 3:x * 3 + 3] = line[x * 3:x * 3 + 3]
            elif ctype == 6:  # on black, like the game's window icon
                al = line[x * 4 + 3]
                for k in range(3):
                    rgb[x * 3 + k] = line[x * 4 + k] * al // 255
            elif ctype == 3:
                i = line[x] * 3
                rgb[x * 3:x * 3 + 3] = palette[i:i + 3]
            else:  # grey (+ alpha)
                v = line[x * bpp]
                if ctype == 4:
                    v = v * line[x * 2 + 1] // 255
                rgb[x * 3:x * 3 + 3] = bytes((v, v, v))
        rows.append(rgb)
    return w, h, rows


def scale(w, h, rows, size):
    """Area-average scale to size x size (the icon is square)."""
    out = []
    for oy in range(size):
        y0, y1 = oy * h // size, max(oy * h // size + 1, (oy + 1) * h // size)
        line = bytearray(size * 3)
        for ox in range(size):
            x0, x1 = ox * w // size, max(ox * w // size + 1, (ox + 1) * w // size)
            n = (y1 - y0) * (x1 - x0)
            for k in range(3):
                s = 0
                for y in range(y0, y1):
                    r = rows[y]
                    for x in range(x0, x1):
                        s += r[x * 3 + k]
                line[ox * 3 + k] = (s + n // 2) // n
        out.append(line)
    return out


# ---------------------------------------------------------------- baseline JPEG (4:4:4, standard Huffman tables)

ZIGZAG = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14,
          21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60,
          61, 54, 47, 55, 62, 63]
Q_LUMA = [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22,
          29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103,
          121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
Q_CHROMA = [17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99,
            99, 99, 99, 99, 99] + [99] * 32
DC_L = ([0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0], list(range(12)))
DC_C = ([0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0], list(range(12)))
AC_L = ([0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d], bytes.fromhex(
    "01020300041105122131410613516107227114328191a1082342b1c11552d1f02433627282090a161718191a25262728292a3435363738"
    "393a434445464748494a535455565758595a636465666768696a737475767778797a838485868788898a92939495969798999aa2a3a4a5"
    "a6a7a8a9aab2b3b4b5b6b7b8b9bac2c3c4c5c6c7c8c9cad2d3d4d5d6d7d8d9dae1e2e3e4e5e6e7e8e9eaf1f2f3f4f5f6f7f8f9fa"))
AC_C = ([0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77], bytes.fromhex(
    "000102031104052131061241510761711322328108144291a1b1c109233352f0156272d10a162434e125f11718191a262728292a3536"
    "3738393a434445464748494a535455565758595a636465666768696a737475767778797a82838485868788898a92939495969798999aa2"
    "a3a4a5a6a7a8a9aab2b3b4b5b6b7b8b9bac2c3c4c5c6c7c8c9cad2d3d4d5d6d7d8d9dae2e3e4e5e6e7e8e9eaf2f3f4f5f6f7f8f9fa"))


def _codes(table):
    counts, symbols = table
    codes, code, k = {}, 0, 0
    for length in range(1, 17):
        for _ in range(counts[length - 1]):
            codes[symbols[k]] = (code, length)
            code += 1
            k += 1
        code <<= 1
    return codes


def _quant(base, quality):
    s = 5000 // quality if quality < 50 else 200 - quality * 2
    return [min(255, max(1, (q * s + 50) // 100)) for q in base]


COS = [[(math.sqrt(0.5) if u == 0 else 1.0) * math.cos((2 * x + 1) * u * math.pi / 16) / 2 for x in range(8)]
       for u in range(8)]


def jpeg_encode(rows, size, quality=92):
    ql, qc = _quant(Q_LUMA, quality), _quant(Q_CHROMA, quality)
    hdc = [_codes(DC_L), _codes(DC_C), _codes(DC_C)]
    hac = [_codes(AC_L), _codes(AC_C), _codes(AC_C)]
    out = bytearray()
    acc = [0, 0]  # bit buffer, bit count

    def bits(code, n):
        acc[0] = (acc[0] << n) | code
        acc[1] += n
        while acc[1] >= 8:
            byte = (acc[0] >> (acc[1] - 8)) & 255
            out.append(byte)
            if byte == 0xFF:
                out.append(0)
            acc[1] -= 8
        acc[0] &= (1 << acc[1]) - 1

    def magnitude(v):
        n = abs(v).bit_length()
        return n, (v if v >= 0 else v + (1 << n) - 1)

    # colour planes
    planes = [[[0.0] * size for _ in range(size)] for _ in range(3)]
    for y in range(size):
        r_ = rows[y]
        for x in range(size):
            r, g, b = r_[x * 3], r_[x * 3 + 1], r_[x * 3 + 2]
            planes[0][y][x] = 0.299 * r + 0.587 * g + 0.114 * b - 128
            planes[1][y][x] = -0.168736 * r - 0.331264 * g + 0.5 * b
            planes[2][y][x] = 0.5 * r - 0.418688 * g - 0.081312 * b
    prev_dc = [0, 0, 0]
    for by in range(0, size, 8):
        for bx in range(0, size, 8):
            for c in range(3):
                p, q = planes[c], (ql if c == 0 else qc)
                blk = [p[by + y][bx:bx + 8] for y in range(8)]
                tmp = [[sum(COS[u][x] * blk[y][x] for x in range(8)) for u in range(8)] for y in range(8)]
                coef = [0] * 64
                for v in range(8):
                    for u in range(8):
                        coef[v * 8 + u] = sum(COS[v][y] * tmp[y][u] for y in range(8))
                zz = [int(round(coef[ZIGZAG[i]] / q[ZIGZAG[i]])) for i in range(64)]
                d = zz[0] - prev_dc[c]
                prev_dc[c] = zz[0]
                n, m = magnitude(d)
                bits(*hdc[c][n])
                if n:
                    bits(m, n)
                run = 0
                for i in range(1, 64):
                    if zz[i] == 0:
                        run += 1
                        continue
                    while run > 15:
                        bits(*hac[c][0xF0])
                        run -= 16
                    n, m = magnitude(zz[i])
                    bits(*hac[c][(run << 4) | n])
                    bits(m, n)
                    run = 0
                if run:
                    bits(*hac[c][0x00])
    if acc[1]:
        bits((1 << (8 - acc[1])) - 1, 8 - acc[1])

    def seg(marker, body):
        return struct.pack(">BBH", 0xFF, marker, len(body) + 2) + body

    head = b"\xff\xd8" + seg(0xE0, b"JFIF\0\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    head += seg(0xDB, b"\x00" + bytes(ql[i] for i in ZIGZAG) + b"\x01" + bytes(qc[i] for i in ZIGZAG))
    head += seg(0xC0, struct.pack(">BHHB", 8, size, size, 3) + b"\x01\x11\x00\x02\x11\x01\x03\x11\x01")
    for cls_id, (counts, symbols) in ((0x00, DC_L), (0x10, AC_L), (0x01, DC_C), (0x11, AC_C)):
        head += seg(0xC4, bytes([cls_id]) + bytes(counts) + bytes(symbols))
    head += seg(0xDA, b"\x03\x01\x00\x02\x11\x03\x11\x00\x3f\x00")
    return bytes(head + out + b"\xff\xd9")


def icon_jpeg(png):
    w, h, rows = png_decode(png)
    return jpeg_encode(scale(w, h, rows, SIZE), SIZE)


# ---------------------------------------------------------------- the NRO's asset section ("ASET": icon, NACP, romfs)

def set_icon(nro_path, jpeg):
    with open(nro_path, "rb") as f:
        nro = f.read()
    if nro[0x10:0x14] != b"NRO0":
        raise ValueError("not an NRO")
    end = struct.unpack("<I", nro[0x18:0x1C])[0]
    nacp = romfs = b""
    if nro[end:end + 4] == b"ASET":
        _, io, isz, no, nsz, ro, rsz = struct.unpack("<I6Q", nro[end + 4:end + 56])
        nacp = nro[end + no:end + no + nsz]
        romfs = nro[end + ro:end + ro + rsz]
    hdr = 0x38
    icon_off, nacp_off = hdr, hdr + len(jpeg)
    romfs_off = nacp_off + len(nacp)
    aset = b"ASET" + struct.pack("<I6Q", 0, icon_off, len(jpeg), nacp_off, len(nacp), romfs_off if romfs else 0, len(romfs))
    with open(nro_path, "wb") as f:
        f.write(nro[:end] + aset + jpeg + nacp + romfs)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    with open(sys.argv[1], "rb") as f:
        set_icon(sys.argv[2], icon_jpeg(f.read()))
    print("icon set on", sys.argv[2])


if __name__ == "__main__":
    main()
