"""A QR encoder just big enough for join codes (PLAN.md section 6): version 3, level M,
byte mode, at most 42 bytes. Standard library only, so the laptop needs no package.

    python tools/qr.py "OD1|192.168.1.20|7777|42" out.png
"""

import struct
import sys
import zlib

SIZE = 29           # version 3
DATA_CODEWORDS = 44
EC_CODEWORDS = 26
MAX_BYTES = DATA_CODEWORDS - 2
FORMAT_BITS = 0b101010000010010     # level M, mask 0


def _reed_solomon(data):
    exp, log, x = [0] * 512, [0] * 256, 1
    for i in range(255):
        exp[i], log[x] = x, i
        x = x << 1 ^ (0x11D if x & 0x80 else 0)
    for i in range(255, 512):
        exp[i] = exp[i - 255]
    generator = [1]
    for i in range(EC_CODEWORDS):
        product = generator + [0]
        for j, c in enumerate(generator):
            if c:
                product[j + 1] ^= exp[log[c] + i]
        generator = product
    rest = list(data) + [0] * EC_CODEWORDS
    for i in range(len(data)):
        lead = rest[i]
        if lead:
            for j, g in enumerate(generator):
                if g:
                    rest[i + j] ^= exp[log[g] + log[lead]]
    return rest[len(data):]


def matrix(text):
    """Rows of booleans, True = dark, without the quiet zone."""
    raw = text.encode("utf-8")
    if len(raw) > MAX_BYTES:
        raise ValueError(f"at most {MAX_BYTES} bytes")
    bits = "0100" + f"{len(raw):08b}" + "".join(f"{b:08b}" for b in raw)
    bits += "0" * min(4, DATA_CODEWORDS * 8 - len(bits))
    bits += "0" * (-len(bits) % 8)
    data = [int(bits[i:i + 8], 2) for i in range(0, len(bits), 8)]
    data += [0xEC, 0x11] * DATA_CODEWORDS
    data = data[:DATA_CODEWORDS]
    stream = "".join(f"{b:08b}" for b in data + _reed_solomon(data)) + "0" * 7

    dark = [[False] * SIZE for _ in range(SIZE)]
    fixed = [[False] * SIZE for _ in range(SIZE)]

    def put(x, y, value):
        if 0 <= x < SIZE and 0 <= y < SIZE:
            dark[y][x] = bool(value)
            fixed[y][x] = True

    for i in range(SIZE):                                   # timing
        put(6, i, i % 2 == 0)
        put(i, 6, i % 2 == 0)
    for cx, cy in ((3, 3), (SIZE - 4, 3), (3, SIZE - 4)):   # finders with their separators
        for dy in range(-4, 5):
            for dx in range(-4, 5):
                put(cx + dx, cy + dy, max(abs(dx), abs(dy)) not in (2, 4))
    for dy in range(-2, 3):                                 # alignment
        for dx in range(-2, 3):
            put(22 + dx, 22 + dy, max(abs(dx), abs(dy)) != 1)

    def bit(i):
        return FORMAT_BITS >> i & 1

    for i in range(6):
        put(8, i, bit(i))
    put(8, 7, bit(6))
    put(8, 8, bit(7))
    put(7, 8, bit(8))
    for i in range(9, 15):
        put(14 - i, 8, bit(i))
    for i in range(8):
        put(SIZE - 1 - i, 8, bit(i))
    for i in range(8, 15):
        put(8, SIZE - 15 + i, bit(i))
    put(8, SIZE - 8, True)

    position = 0
    for right in range(SIZE - 1, 0, -2):
        if right <= 6:
            right -= 1
        for step in range(SIZE):
            for x in (right, right - 1):
                upward = (right + 1) & 2 == 0
                y = SIZE - 1 - step if upward else step
                if not fixed[y][x]:
                    dark[y][x] = (stream[position] == "1") != ((x + y) % 2 == 0)
                    position += 1
    assert position == len(stream)
    return dark


def write_png(path, text, scale=16, border=4):
    rows = matrix(text)
    width = (SIZE + 2 * border) * scale
    blank = b"\x00" + b"\xff" * width
    body = blank * (border * scale)
    for row in rows:
        line = b"\xff" * (border * scale)
        line += b"".join((b"\x00" if d else b"\xff") * scale for d in row)
        line += b"\xff" * (border * scale)
        body += (b"\x00" + line) * scale
    body += blank * (border * scale)

    def chunk(kind, payload):
        return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))

    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, width, 8, 0, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(body, 9)) + chunk(b"IEND", b""))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    write_png(sys.argv[2], sys.argv[1])
