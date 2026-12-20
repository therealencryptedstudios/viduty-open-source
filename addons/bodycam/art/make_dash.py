"""Draws bodycam/dash.png, the dash camera's own picture for bodycam.luau.

py -I art/make_dash.py [out.png]

Everything in it is drawn here from numbers, with the letters of
make_atlas.py. 512 x 512, straight (not premultiplied) alpha:

  edges    0,0     512 x 288   dark edges for the whole picture
  rec_on   0,296   192 x 64    a red dot and REC
  rec_off  200,296 192 x 64    the same with the dot dim (it blinks)
  mph      0,368   128 x 64    MPH
  kmh      136,368 168 x 64    KM/H
  NE SE SW NW      88 x 64 each, from 0,440, 96 apart

A word's letters stand as far apart as bodycam.luau's text (STEP below), so a
word and text on one line look the same. bodycam.luau has the same numbers in
its DASH_ART table: change both together.

A game that is running keeps the picture it loaded: after a change here the
game must be started again, or the file given a new name.
Needs only Python's standard library.
"""
import math
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_atlas as A  # noqa: E402

W = H = 512
STEP = 39  # pixels from one letter to the next (text: 0.612 of the 64 pixel cell)
EDGES = (0, 0, 512, 288)
REC_ON = (0, 296, 192, 64)
REC_OFF = (200, 296, 192, 64)
MPH = (0, 368, 128, 64)
KMH = (136, 368, 168, 64)
POINTS = {"NE": (0, 440, 88, 64), "SE": (96, 440, 88, 64), "SW": (192, 440, 88, 64), "NW": (288, 440, 88, 64)}


def put(img, x, y, r, g, b, a):
    i = (y * W + x) * 4
    img[i] = int(min(255, max(0, round(r))))
    img[i + 1] = int(min(255, max(0, round(g))))
    img[i + 2] = int(min(255, max(0, round(b))))
    img[i + 3] = int(min(255, max(0, round(a * 255))))


def letter(img, ox, oy, ch):
    """One letter in its 48 x 64 cell, as make_atlas.py draws it."""
    boxes = A.blocks(A.FONT[ch])
    for y in range(A.CELL_H):
        for x in range(A.CELL_W):
            d = min(A.box_dist(x + 0.5, y + 0.5, b) for b in boxes)
            fill = 1.0 - A.smooth(-0.75, 0.75, d)
            edge = 0.9 * (1.0 - A.smooth(A.EDGE - 1.8, A.EDGE + 0.6, d))
            a = max(fill, edge)
            if a <= 0:
                continue
            v = 255 * fill / a
            # letters overlap by a few pixels of dark edge: keep the stronger
            i = ((oy + y) * W + ox + x) * 4
            if a * 255 > img[i + 3]:
                put(img, ox + x, oy + y, v, v, v, a)


def word(img, rect, text, first=0):
    x0, y0, w, _ = rect
    for n, ch in enumerate(text):
        assert first + n * STEP + A.CELL_W <= w, (text, w)
        letter(img, x0 + first + n * STEP, y0, ch)


def dot(img, rect, colour):
    """A round light in the first letter cell."""
    x0, y0, _, _ = rect
    cx, cy, rad = A.CELL_W / 2, A.CELL_H / 2, 16.0
    for y in range(A.CELL_H):
        for x in range(A.CELL_W):
            d = math.hypot(x + 0.5 - cx, y + 0.5 - cy) - rad
            fill = 1.0 - A.smooth(-0.75, 0.75, d)
            edge = 0.9 * (1.0 - A.smooth(A.EDGE - 1.8, A.EDGE + 0.6, d))
            a = max(fill, edge)
            if a <= 0:
                continue
            # a little lighter towards the top left, as a lit lamp is
            lit = 1.0 + 0.25 * max(0.0, 1.0 - math.hypot(x + 0.5 - cx + 4, y + 0.5 - cy + 4) / rad)
            k = fill / a
            put(img, x0 + x, y0 + y, colour[0] * lit * k, colour[1] * lit * k, colour[2] * lit * k, a)


def edges(img):
    """Black, clear in the middle and darker towards the edges, most in the corners."""
    x0, y0, w, h = EDGES
    for y in range(h):
        ny = abs((y + 0.5) / h * 2 - 1)
        for x in range(w):
            nx = abs((x + 0.5) / w * 2 - 1)
            d = (nx ** 2.6 + ny ** 2.6) ** (1 / 2.6)
            a = 0.62 * A.smooth(0.70, 1.28, d)
            if a > 0:
                put(img, x0 + x, y0 + y, 0, 0, 0, a)


def png(path, img):
    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    raw = bytearray()
    for y in range(H):
        raw.append(0)
        raw += img[y * W * 4:(y + 1) * W * 4]
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 6, 0, 0, 0)))
        f.write(chunk(b"IDAT", zlib.compress(bytes(raw), 9)))
        f.write(chunk(b"IEND", b""))


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "bodycam/dash.png"
    img = bytearray(W * H * 4)
    edges(img)
    for rect, colour in ((REC_ON, (226, 38, 38)), (REC_OFF, (92, 26, 26))):
        dot(img, rect, colour)
        word(img, rect, "REC", 56)
    word(img, MPH, "MPH")
    word(img, KMH, "KM/H")
    for name, rect in POINTS.items():
        word(img, rect, name)
    png(out, img)
    print("wrote", out, W, "x", H)


if __name__ == "__main__":
    main()
