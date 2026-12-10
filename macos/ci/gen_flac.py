#!/usr/bin/env python3
"""Test FLAC files made here (no tools needed), shaped like a real song whose loudness changes a lot: a quiet start
(little data per second), a loud middle (a lot of data per second), a quiet end. Real players that guess a song's length
or a seek spot from the file size go wrong on such files, the way they do on big real songs without a SEEKTABLE.

make(seek) -> bytes. seek: None (no SEEKTABLE), "dense" (a point every second) or "sparse" (3 points)."""
import os, random, struct

RATE, BS = 44100, 4096
PLAN = [(6, "quiet"), (14, "loud"), (4, "quiet")]  # seconds
TOTAL = sum(s for s, _ in PLAN) * RATE

def _t8():
    t = []
    for i in range(256):
        c = i
        for _ in range(8): c = ((c << 1) ^ 0x07) & 0xFF if c & 0x80 else (c << 1) & 0xFF
        t.append(c)
    return t
def _t16():
    t = []
    for i in range(256):
        c = i << 8
        for _ in range(8): c = ((c << 1) ^ 0x8005) & 0xFFFF if c & 0x8000 else (c << 1) & 0xFFFF
        t.append(c)
    return t
T8, T16 = _t8(), _t16()
def crc8(b):
    c = 0
    for x in b: c = T8[c ^ x]
    return c
def crc16(b):
    c = 0
    for x in b: c = ((c << 8) & 0xFFFF) ^ T16[((c >> 8) ^ x) & 0xFF]
    return c
def utf8num(n):
    if n < 0x80: return bytes([n])
    if n < 0x800: return bytes([0xC0 | (n >> 6), 0x80 | (n & 0x3F)])
    return bytes([0xE0 | (n >> 12), 0x80 | ((n >> 6) & 0x3F), 0x80 | (n & 0x3F)])

def frames():
    """the audio frames, each (first sample, bytes)"""
    rnd = random.Random(7)
    small = bytes(((i & 0x07) - 4) & 0xFF for i in range(256))  # high bytes of quiet noise
    out, n, fi = [], 0, 0
    kinds = []
    for sec, kind in PLAN: kinds += [kind] * (sec * RATE)
    while n < TOTAL:
        bs = min(BS, TOTAL - n)
        kind = kinds[n]
        loud = kind == "loud" or fi % 8 == 0
        hdr = bytearray([0xFF, 0xF8, (0x0C if bs == BS else 0x07) << 4 | 0x09, 0x00 << 4 | 0x04 << 1])
        hdr += utf8num(fi)
        if bs != BS: hdr += struct.pack(">H", bs - 1)
        hdr.append(crc8(hdr))
        if loud:
            data = bytearray(rnd.getrandbits(8) for _ in range(bs * 2))
            if kind != "loud": data[0::2] = bytes(data[0::2]).translate(small)
            sub = bytes([0x02]) + bytes(data)  # VERBATIM, 16 bit
        else:
            sub = bytes([0x00, 0x00, 0x00])  # CONSTANT 0
        fr = bytes(hdr) + sub
        fr += struct.pack(">H", crc16(fr))
        out.append((n, bs, fr))
        n += bs; fi += 1
    return out

def block(t, body, last=False): return bytes([(0x80 if last else 0) | t]) + len(body).to_bytes(3, "big") + body

def make(seek=None, title="Bai K", track=1):
    fr = frames()
    si = struct.pack(">HH", BS, BS) + (0).to_bytes(3, "big") + (0).to_bytes(3, "big")
    si += ((RATE << 44) | (0 << 41) | (15 << 36) | TOTAL).to_bytes(8, "big") + bytes(16)
    vc = b"mock"
    tags = [b"TITLE=" + title.encode(), "ARTIST=Ca Sĩ K".encode(), b"ALBUM=Album K", b"TRACKNUMBER=%d" % track]
    vcb = struct.pack("<I", len(vc)) + vc + struct.pack("<I", len(tags)) + b"".join(struct.pack("<I", len(x)) + x for x in tags)
    blocks = [(0, si)]
    if seek:
        offs, o = [], 0
        for s, bs, f in fr: offs.append((s, o, bs)); o += len(f)
        if seek == "dense": pts = [p for p in offs if p[0] % RATE < BS]  # about one a second
        else: pts = [offs[0], offs[len(offs) // 3], offs[2 * len(offs) // 3]]
        blocks.append((3, b"".join(struct.pack(">QQH", s, o, bs) for s, o, bs in pts)))
    blocks.append((4, vcb))
    head = b"fLaC" + b"".join(block(t, b, i == len(blocks) - 1) for i, (t, b) in enumerate(blocks))
    return head + b"".join(f for _, _, f in fr)

if __name__ == "__main__":
    import sys
    d = sys.argv[1] if len(sys.argv) > 1 else "."
    for name, seek in (("k1.flac", None), ("k2.flac", "dense"), ("k3.flac", "sparse")):
        b = make(seek); open(os.path.join(d, name), "wb").write(b); print(name, len(b))
