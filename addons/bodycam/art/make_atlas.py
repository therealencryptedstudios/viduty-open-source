"""Draws bodycam/atlas.png, the one picture bodycam.luau draws from.

py -I art/make_atlas.py [out.png]

Everything in it is drawn here from numbers: no font file and no artwork from
anywhere else. 1024 x 1024, straight (not premultiplied) alpha:

  lens    0,0     1024 x 576   the lens edge: black rounded corners with a pale
                               blue band of light along them
  glyphs  0,592   48 x 64 each, 21 a row: the stamp's letters, white with a
                               dark edge (CHARS below, in order)
  badge   0,736   160 x 160    the yellow recording badge
  white   176,736 16 x 16      plain white (tinted for the haze)

bodycam.luau has the same numbers in its ATLAS table: change both together.
Needs only Python's standard library.
"""
import math
import struct
import sys
import zlib

W = H = 1024
LENS = (0, 0, 1024, 576)
GLYPH_Y, CELL_W, CELL_H, PER_ROW = 592, 48, 64, 21
BADGE = (0, 736, 160, 160)
WHITE = (176, 736, 16, 16)
CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-:+./#"

# 5 x 7 dot patterns, drawn as blocks: the bitmap letters a camera stamps on
# its video, with slashed zeros.
FONT = {
    "0": [".###.", "#...#", "#..##", "#.#.#", "##..#", "#...#", ".###."],
    "1": ["..#..", ".##..", "..#..", "..#..", "..#..", "..#..", ".###."],
    "2": [".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####"],
    "3": [".###.", "#...#", "....#", "..##.", "....#", "#...#", ".###."],
    "4": ["...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#."],
    "5": ["#####", "#....", "####.", "....#", "....#", "#...#", ".###."],
    "6": ["..##.", ".#...", "#....", "####.", "#...#", "#...#", ".###."],
    "7": ["#####", "....#", "...#.", "..#..", ".#...", ".#...", ".#..."],
    "8": [".###.", "#...#", "#...#", ".###.", "#...#", "#...#", ".###."],
    "9": [".###.", "#...#", "#...#", ".####", "....#", "...#.", ".##.."],
    "A": [".###.", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
    "B": ["####.", "#...#", "#...#", "####.", "#...#", "#...#", "####."],
    "C": [".###.", "#...#", "#....", "#....", "#....", "#...#", ".###."],
    "D": ["####.", "#...#", "#...#", "#...#", "#...#", "#...#", "####."],
    "E": ["#####", "#....", "#....", "####.", "#....", "#....", "#####"],
    "F": ["#####", "#....", "#....", "####.", "#....", "#....", "#...."],
    "G": [".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".###."],
    "H": ["#...#", "#...#", "#...#", "#####", "#...#", "#...#", "#...#"],
    "I": [".###.", "..#..", "..#..", "..#..", "..#..", "..#..", ".###."],
    "J": ["..###", "...#.", "...#.", "...#.", "...#.", "#..#.", ".##.."],
    "K": ["#...#", "#..#.", "#.#..", "##...", "#.#..", "#..#.", "#...#"],
    "L": ["#....", "#....", "#....", "#....", "#....", "#....", "#####"],
    "M": ["#...#", "##.##", "#.#.#", "#.#.#", "#...#", "#...#", "#...#"],
    "N": ["#...#", "##..#", "#.#.#", "#..##", "#...#", "#...#", "#...#"],
    "O": [".###.", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
    "P": ["####.", "#...#", "#...#", "####.", "#....", "#....", "#...."],
    "Q": [".###.", "#...#", "#...#", "#...#", "#.#.#", "#..#.", ".##.#"],
    "R": ["####.", "#...#", "#...#", "####.", "#.#..", "#..#.", "#...#"],
    "S": [".####", "#....", "#....", ".###.", "....#", "....#", "####."],
    "T": ["#####", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.."],
    "U": ["#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###."],
    "V": ["#...#", "#...#", "#...#", "#...#", "#...#", ".#.#.", "..#.."],
    "W": ["#...#", "#...#", "#...#", "#.#.#", "#.#.#", "##.##", "#...#"],
    "X": ["#...#", "#...#", ".#.#.", "..#..", ".#.#.", "#...#", "#...#"],
    "Y": ["#...#", "#...#", ".#.#.", "..#..", "..#..", "..#..", "..#.."],
    "Z": ["#####", "....#", "...#.", "..#..", ".#...", "#....", "#####"],
    "-": [".....", ".....", ".....", "#####", ".....", ".....", "....."],
    ":": [".....", ".....", "..#..", ".....", "..#..", ".....", "....."],
    "+": [".....", "..#..", "..#..", "#####", "..#..", "..#..", "....."],
    ".": [".....", ".....", ".....", ".....", ".....", "..#..", "..#.."],
    "/": ["....#", "....#", "...#.", "..#..", ".#...", "#....", "#...."],
    "#": [".#.#.", ".#.#.", "#####", ".#.#.", "#####", ".#.#.", ".#.#."],
}

DOT_W, DOT_H = 6.0, 7.0  # one dot of a letter, in pixels
EDGE = 3.4  # the dark edge around a letter


def smooth(a, b, x):
    if a == b:
        return 1.0 if x >= b else 0.0
    t = min(1.0, max(0.0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)


def blocks(rows):
    """The dots of one letter as rectangles (x0, y0, x1, y1) in its cell."""
    x0 = (CELL_W - 5 * DOT_W) / 2
    y0 = (CELL_H - 7 * DOT_H) / 2
    return [(x0 + c * DOT_W, y0 + r * DOT_H, x0 + (c + 1) * DOT_W, y0 + (r + 1) * DOT_H)
            for r, row in enumerate(rows) for c, ch in enumerate(row) if ch == "#"]


def box_dist(px, py, box):
    """Signed distance to a rectangle: below zero inside it."""
    x0, y0, x1, y1 = box
    dx = max(x0 - px, px - x1)
    dy = max(y0 - py, py - y1)
    if dx <= 0 and dy <= 0:
        return max(dx, dy)
    return math.hypot(max(dx, 0.0), max(dy, 0.0))


def seg_dist(px, py, seg):
    ax, ay, bx, by = seg
    dx, dy = bx - ax, by - ay
    ll = dx * dx + dy * dy
    t = 0.0 if ll == 0 else min(1.0, max(0.0, ((px - ax) * dx + (py - ay) * dy) / ll))
    return math.hypot(px - ax - t * dx, py - ay - t * dy)


def put(img, x, y, r, g, b, a):
    i = (y * W + x) * 4
    img[i] = int(min(255, max(0, round(r))))
    img[i + 1] = int(min(255, max(0, round(g))))
    img[i + 2] = int(min(255, max(0, round(b))))
    img[i + 3] = int(min(255, max(0, round(a * 255))))


def draw_glyphs(img):
    for n, ch in enumerate(CHARS):
        boxes = blocks(FONT[ch])
        ox = (n % PER_ROW) * CELL_W
        oy = GLYPH_Y + (n // PER_ROW) * CELL_H
        for y in range(CELL_H):
            for x in range(CELL_W):
                d = min(box_dist(x + 0.5, y + 0.5, b) for b in boxes)
                fill = 1.0 - smooth(-0.75, 0.75, d)  # a little soft, as video is
                edge = 0.9 * (1.0 - smooth(EDGE - 1.8, EDGE + 0.6, d))
                a = max(fill, edge)
                if a <= 0:
                    continue
                v = 255 * fill / a  # white over the dark edge, as straight alpha
                put(img, ox + x, oy + y, v, v, v, a)


def draw_lens(img):
    x0, y0, w, h = LENS
    # Measured on the trailer frame: the picture ends in an ellipse, wider than
    # tall, a little right of and above the middle, so every corner is cut and
    # the bottom ones most. Numbers are fractions of the frame.
    cx, cy = 0.508, 0.475
    rx, ry = 0.557, 0.780
    for y in range(h):
        ny = ((y + 0.5) / h - cy) / ry
        for x in range(w):
            nx = ((x + 0.5) / w - cx) / rx
            e = math.hypot(nx, ny)  # 1 on the ellipse
            black = smooth(0.972, 1.036, e)
            shade = 0.22 * smooth(0.62, 0.98, e) ** 1.5  # darker towards the edge
            dark = 1 - (1 - black) * (1 - shade)
            # the pale blue band of light just inside the edge
            glow = 0.30 * math.exp(-(((e - 0.945) / 0.020) ** 2)) * (1 - black)
            a = 1 - (1 - dark) * (1 - glow)
            if a <= 0.002:
                continue
            k = glow * (1 - dark) / a
            put(img, x0 + x, y0 + y, 165 * k, 200 * k, 245 * k, a)
    # The rows under the lens repeat its last row, so a stretched draw of the
    # lens never picks up the letters below it.
    for y in range(y0 + h, y0 + h + 8):
        src = ((y0 + h - 1) * W) * 4
        dst = (y * W) * 4
        img[dst:dst + w * 4] = img[src:src + w * 4]


def draw_badge(img):
    x0, y0, w, h = BADGE
    cx, cy = w / 2, h / 2
    rim = w / 2 - 8
    # A camera shutter: a six-sided opening, and from each of its corners a
    # line on to the rim, along the side before it.
    hole = rim * 0.36
    turn = math.radians(12)
    corners = [(cx + hole * math.cos(turn + i * math.pi / 3), cy + hole * math.sin(turn + i * math.pi / 3))
               for i in range(6)]
    lines = []
    for i in range(6):
        ax, ay = corners[i - 1]
        bx, by = corners[i]
        dx, dy = bx - ax, by - ay
        n = math.hypot(dx, dy)
        dx, dy = dx / n, dy / n
        # from corner b on along a->b until the rim
        fx, fy = bx - cx, by - cy
        t = -(fx * dx + fy * dy) + math.sqrt((fx * dx + fy * dy) ** 2 - (fx * fx + fy * fy - rim * rim))
        lines.append((bx, by, bx + dx * t, by + dy * t))
    for y in range(h):
        for x in range(w):
            px, py = x + 0.5, y + 0.5
            d = math.hypot(px - cx, py - cy)
            disc = 1 - smooth(rim - 0.8, rim + 0.8, d)
            halo = 0.6 * (1 - smooth(rim, rim + 6, d))  # a dark edge, as on the letters
            a = max(disc, halo)
            if a <= 0:
                continue
            ink = 1 - smooth(2.6, 4.2, min(seg_dist(px, py, s) for s in lines))
            # inside the six-sided opening: on the inner side of every side
            inside = min((corners[i][0] - corners[i - 1][0]) * (py - corners[i - 1][1])
                         - (corners[i][1] - corners[i - 1][1]) * (px - corners[i - 1][0]) for i in range(6))
            ink = max(ink, smooth(-1.0, 1.0, inside / (hole * 0.9)) if inside > -2 else 0.0)
            ink = max(ink, 1 - smooth(1.5, 3.0, rim - d))  # a thin dark rim
            # yellow, a little lighter at the top; the lines and the opening dark
            lift = 1 + 0.10 * (0.5 - py / h)
            r = (247 * lift) * (1 - ink) + 46 * ink
            g = (214 * lift) * (1 - ink) + 50 * ink
            b = (28 * lift) * (1 - ink) + 44 * ink
            k = disc / a
            put(img, x0 + x, y0 + y, r * k, g * k, b * k, a)


def draw_white(img):
    x0, y0, w, h = WHITE
    for y in range(h):
        for x in range(w):
            put(img, x0 + x, y0 + y, 255, 255, 255, 1)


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
    out = sys.argv[1] if len(sys.argv) > 1 else "bodycam/atlas.png"
    img = bytearray(W * H * 4)
    draw_lens(img)
    draw_glyphs(img)
    draw_badge(img)
    draw_white(img)
    png(out, img)
    print("wrote", out, W, "x", H)


if __name__ == "__main__":
    main()
