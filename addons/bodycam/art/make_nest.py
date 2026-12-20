"""Draws bodycam/nest.png, the Nest Safety Systems logo and the words of the
cameras' names for bodycam.luau.

py -I art/make_nest.py [out.png]

Everything in it is drawn here from numbers, with the letters of
make_atlas.py. 512 x 512, straight (not premultiplied) alpha:

  logo     0,0     192 x 192   the Nest N: safety yellow, feather cuts, a lens
  NEST     200,0   168 x 64    the words of the default camera names, so a
  WREN     200,72  168 x 64    name costs one sprite a word, not one a letter
  KESTREL  200,144 288 x 64

A word's letters stand as far apart as bodycam.luau's text, as in
make_dash.py. bodycam.luau has the same numbers in its NEST_ART table: change
both together.

A game that is running keeps the picture it loaded: after a change here the
game must be started again, or the file given a new name.
Needs only Python's standard library.
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_dash as D  # noqa: E402

LOGO = (0, 0, 192, 192)
WORDS = {"NEST": (200, 0, 168, 64), "WREN": (200, 72, 168, 64), "KESTREL": (200, 144, 288, 64)}

# The logo in a 100 x 100 box, drawn 160 pixels across in the middle of its
# 192 pixel cell (the rest is room for its dark edge).
SCALE = 1.6
MARGIN = (LOGO[2] - 100 * SCALE) / 2
N_SHAPE = [(14, 92), (14, 8), (32, 8), (68, 64), (68, 8), (86, 8), (86, 92), (68, 92), (32, 36), (32, 92)]
CUTS = []
for _y in (52, 66, 80):
    _a = [(10, _y - 1.5), (25, _y + 6.5), (25, _y + 10), (10, _y + 2)]
    CUTS.append(_a)
    CUTS.append([(100 - x, 100 - y) for x, y in _a])  # the right stem is the left one turned half round
CUTS.append([(13, 7), (23, 7), (13, 17)])
CUTS.append([(87, 93), (77, 93), (87, 83)])
YELLOW = (255, 204, 0)
INK = (7, 18, 28)
RED = (255, 42, 42)
LENS = (50, 50)
SUB = 4  # samples a pixel, each way
HALO = 5.0  # pixels of dark edge around the logo
HALO_ALPHA = 0.85


def inside(px, py, poly):
    hit = False
    j = len(poly) - 1
    for i in range(len(poly)):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > py) != (yj > py) and px < (xj - xi) * (py - yi) / (yj - yi) + xi:
            hit = not hit
        j = i
    return hit


def colour_at(u, v):
    """The logo's colour at a point of its box, or None where it is clear."""
    d = math.hypot(u - LENS[0], v - LENS[1])
    if math.hypot(u - 48.6, v - 48.6) <= 1.2:
        return (255, 255, 255)  # the glint on the lens
    if d <= 3.9:
        return RED
    if d <= 6.8:
        return INK
    if d <= 10.5:
        return YELLOW
    if inside(u, v, N_SHAPE) and not any(inside(u, v, c) for c in CUTS):
        return YELLOW
    return None


def logo(img):
    x0, y0, w, h = LOGO
    cover = [[0.0] * w for _ in range(h)]
    rgb = [[(0.0, 0.0, 0.0)] * w for _ in range(h)]
    for y in range(h):
        for x in range(w):
            n = 0
            r = g = b = 0.0
            for sy in range(SUB):
                for sx in range(SUB):
                    u = (x + (sx + 0.5) / SUB - MARGIN) / SCALE
                    v = (y + (sy + 0.5) / SUB - MARGIN) / SCALE
                    c = colour_at(u, v)
                    if c is not None:
                        n += 1
                        r += c[0]
                        g += c[1]
                        b += c[2]
            if n:
                cover[y][x] = n / (SUB * SUB)
                rgb[y][x] = (r / n, g / n, b / n)
    # a dark edge, as the letters have, so the logo reads on a bright sky
    reach = int(math.ceil(HALO))
    offsets = [(dx, dy, 1.0 - D.A.smooth(HALO - 2.0, HALO, math.hypot(dx, dy)))
               for dy in range(-reach, reach + 1) for dx in range(-reach, reach + 1) if math.hypot(dx, dy) <= HALO]
    for y in range(h):
        for x in range(w):
            halo = 0.0
            for dx, dy, k in offsets:
                xx, yy = x + dx, y + dy
                if 0 <= xx < w and 0 <= yy < h and cover[yy][xx] > 0:
                    halo = max(halo, cover[yy][xx] * k)
                    if halo >= 1.0:
                        break
            c = cover[y][x]
            halo *= HALO_ALPHA
            a = c + halo * (1 - c)
            if a <= 0:
                continue
            r, g, b = rgb[y][x]
            D.put(img, x0 + x, y0 + y, r * c / a, g * c / a, b * c / a, a)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "bodycam/nest.png"
    img = bytearray(D.W * D.H * 4)
    logo(img)
    for text, rect in WORDS.items():
        D.word(img, rect, text)
    D.png(out, img)
    print("wrote", out, D.W, "x", D.H)


if __name__ == "__main__":
    main()
