#!/usr/bin/env python3
"""Makes the Strata Go hoverboard: an original model, built from simple shapes.

Writes hoverboard.bmesh (upstream .bmesh format version 3, uncompressed, which every
Substrata client reads) and prints the resource URL the server will know it by:
"hoverboard_bmesh_<xxHash64 seed 1 of the bytes>.bmesh", as desktop names an upload.

Model space matches upstream's snowboard so the snowboard script's turns and stance apply:
the board is long along x, up is +y and it is wide along z. The origin is the middle of the
deck. Materials (by index):
  0 deck grip (dark), 1 shell (white), 2 glow (cyan, emissive), 3 hover pods (metal).

The deck's top carries the Strata Go logo, landscape along the board: the white visor (from
visor_mask.png beside this script) on the left, then the words STRATA GO (white, Inter Bold)
across the rest, rasterised and turned into flat quads, reading for the rider looking down.

Usage: make_hoverboard.py OUT.bmesh [preview.png]
"""
import os
import math
import struct
import sys

import numpy as np

LENGTH = 0.56      # half length, metres
WIDTH = 0.165      # half width
ROUND = 3.2        # superellipse power for the outline: higher is squarer
TOP = 0.022        # deck top above the origin (before the kick)
BOTTOM = -0.022    # deck underside
BAND = 0.010       # glow band height on the rim, at the bottom of the side
KICK = 0.055       # how far the nose and tail turn up
POD_X = 0.33       # hover pods, along the board
POD_R = 0.085
POD_DEPTH = 0.032
SLICES = 48
POD_SEGMENTS = 32


def kick(x):
    t = min(max((abs(x) - LENGTH * 0.62) / (LENGTH * 0.38), 0.0), 1.0)
    return KICK * t * t


def half_width(x):
    u = min(abs(x) / LENGTH, 1.0)
    w = WIDTH * (1 - u ** ROUND) ** (1 / ROUND)
    # A slightly narrower tail than nose, so it reads as having a front.
    return w * (1.0 - 0.06 * max(-x / LENGTH, 0.0))


class Part:
    def __init__(self):
        self.pos, self.uv, self.tris = [], [], []

    def vert(self, p, uv=(0, 0)):
        self.pos.append(np.array(p, dtype=np.float64))
        self.uv.append(uv)
        return len(self.pos) - 1

    def tri(self, a, b, c):
        self.tris.append((a, b, c))

    def quad(self, a, b, c, d):  # a b c d counter-clockwise seen from the front
        self.tri(a, b, c)
        self.tri(a, c, d)

    def normals(self):
        n = [np.zeros(3) for _ in self.pos]
        for a, b, c in self.tris:
            f = np.cross(self.pos[b] - self.pos[a], self.pos[c] - self.pos[a])
            for i in (a, b, c):
                n[i] += f
        return [v / (np.linalg.norm(v) or 1) for v in n]


def slices():
    # Denser at the ends, where the outline curves.
    return [LENGTH * math.sin(-math.pi / 2 + math.pi * i / SLICES) for i in range(SLICES + 1)]


def deck():
    top, bottom, shell_side, glow_side = Part(), Part(), Part(), Part()
    xs = slices()
    # Top and underside: three vertices across each slice (z = +w, 0, -w).
    for part, y0, up in ((top, TOP, True), (bottom, BOTTOM, False)):
        rows = []
        for x in xs:
            w = half_width(x)
            y = y0 + kick(x)
            rows.append([part.vert((x, y, z), (x / (2 * LENGTH) + 0.5, z / (2 * WIDTH) + 0.5)) for z in (w, 0.0, -w)])
        for i in range(len(rows) - 1):
            r0, r1 = rows[i], rows[i + 1]
            for j in range(2):
                a, b, c, d = r0[j], r1[j], r1[j + 1], r0[j + 1]
                # Seen from above, +x then -z is counter-clockwise about +y.
                if up:
                    part.quad(a, d, c, b)
                else:
                    part.quad(a, b, c, d)
    # The rim, all the way round: the +z side nose-wards, then the -z side back.
    ring = [(x, half_width(x)) for x in xs] + [(x, -half_width(x)) for x in reversed(xs[1:-1])]
    n = len(ring)
    for part, lo, hi in ((glow_side, BOTTOM, BOTTOM + BAND), (shell_side, BOTTOM + BAND, TOP)):
        for i in range(n):
            (x0, z0), (x1, z1) = ring[i], ring[(i + 1) % n]
            a = part.vert((x0, lo + kick(x0), z0))
            b = part.vert((x1, lo + kick(x1), z1))
            c = part.vert((x1, hi + kick(x1), z1))
            d = part.vert((x0, hi + kick(x0), z0))
            # Going +x along +z, outward is +z: a b c d is counter-clockwise from outside.
            part.quad(a, d, c, b)
    return top, bottom, shell_side, glow_side


def pods():
    side, cap, ring = Part(), Part(), Part()
    for cx in (-POD_X, POD_X):
        y_top = BOTTOM + kick(cx) + 0.002
        y_bot = y_top - POD_DEPTH
        k = POD_SEGMENTS
        pts = [(cx + POD_R * math.cos(2 * math.pi * i / k), POD_R * math.sin(2 * math.pi * i / k)) for i in range(k)]
        # Tapered sides, metal.
        inner = 0.86
        for i in range(k):
            (x0, z0), (x1, z1) = pts[i], pts[(i + 1) % k]
            a = side.vert((x0, y_top, z0))
            b = side.vert((x1, y_top, z1))
            c = side.vert((cx + (x1 - cx) * inner, y_bot, z1 * inner))
            d = side.vert((cx + (x0 - cx) * inner, y_bot, z0 * inner))
            side.quad(a, b, c, d)
        # Glowing underside, facing down, with a darker metal lip.
        lip = 0.80
        centre = cap.vert((cx, y_bot - 0.004, 0))
        for i in range(k):
            (x0, z0), (x1, z1) = pts[i], pts[(i + 1) % k]
            a = cap.vert((cx + (x0 - cx) * lip, y_bot, z0 * lip))
            b = cap.vert((cx + (x1 - cx) * lip, y_bot, z1 * lip))
            cap.tri(centre, a, b)
            o0 = ring.vert((cx + (x0 - cx) * inner, y_bot, z0 * inner))
            o1 = ring.vert((cx + (x1 - cx) * inner, y_bot, z1 * inner))
            i0 = ring.vert((cx + (x0 - cx) * lip, y_bot, z0 * lip))
            i1 = ring.vert((cx + (x1 - cx) * lip, y_bot, z1 * lip))
            ring.quad(o0, i0, i1, o1)
    return side, cap, ring


LOGO_PX = 0.0015   # metres per pixel of the deck graphic
LOGO_LIFT = 0.0015  # above the deck's top, so it never fights it for depth
HERE = os.path.dirname(os.path.abspath(__file__))
FONT = '/usr/share/fonts/opentype/inter/Inter-Bold.otf'
# The deck graphic, landscape along the flat middle of the deck (the kicks start at
# 0.62 * LENGTH from the middle).
LOGO_LENGTH = 0.68
LOGO_HEIGHT = 0.12
VISOR_HEIGHT = 0.1
LOGO_GAP = 0.03


def logo_masks():
    """The visor and the words as two masks on one landscape canvas (True = filled): the
    visor on the left, STRATA GO across the rest, along the board's length."""
    from PIL import Image, ImageDraw, ImageFont
    w, h = int(LOGO_LENGTH / LOGO_PX), int(LOGO_HEIGHT / LOGO_PX)
    src = Image.open(os.path.join(HERE, 'visor_mask.png')).convert('L')
    visor_h = int(VISOR_HEIGHT / LOGO_PX)
    visor_w = round(src.width * visor_h / src.height)
    visor = Image.new('L', (w, h), 0)
    visor.paste(src.resize((visor_w, visor_h), Image.LANCZOS), (0, (h - visor_h) // 2))
    text = Image.new('L', (w, h), 0)
    d = ImageDraw.Draw(text)
    word = 'STRATA GO'
    left = visor_w + int(LOGO_GAP / LOGO_PX)
    room = w - left
    # The largest size whose letters, spaced, fill the room after the visor.
    size = 10
    while True:
        font = ImageFont.truetype(FONT, size + 1)
        spacing = (size + 1) * 0.08
        total = sum(d.textlength(c, font=font) for c in word) + spacing * (len(word) - 1)
        if total > room:
            break
        size += 1
    font = ImageFont.truetype(FONT, size)
    spacing = size * 0.08
    widths = [d.textlength(c, font=font) for c in word]
    total = sum(widths) + spacing * (len(word) - 1)
    x = left + (room - total) / 2
    # Capitals centred on the visor's middle.
    top, bottom = font.getbbox('STRATAGO')[1], font.getbbox('STRATAGO')[3]
    y = h / 2 - (top + bottom) / 2
    for c, cw in zip(word, widths):
        d.text((x, y), c, font=font, fill=255)
        x += cw + spacing
    to_mask = lambda im: (np.array(im) >= 128)
    return to_mask(visor), to_mask(text)


def mask_quads(part, mask):
    """Flat quads on the deck's top covering `mask`: runs along each row, merged with the same
    run on the rows below. Centred on the deck's middle, it reads for the rider looking down:
    the rider stands facing the board's +z edge with the nose (-x) on their right, so image
    u (left to right) runs towards the nose (-x) and the image's top is the toe side (+z)."""
    h, w = mask.shape
    open_runs = {}
    rects = []
    for v in range(h + 1):
        runs = set()
        if v < h:
            row = mask[v]
            u = 0
            while u < w:
                if row[u]:
                    start = u
                    while u < w and row[u]:
                        u += 1
                    runs.add((start, u))
                else:
                    u += 1
        for run in list(open_runs):
            if run not in runs:
                rects.append((run[0], run[1], open_runs.pop(run), v))
        for run in runs:
            open_runs.setdefault(run, v)
    y = TOP + LOGO_LIFT
    for u0, u1, v0, v1 in rects:
        def p(u, v):
            return (-(u - w / 2) * LOGO_PX, y, -(v - h / 2) * LOGO_PX)
        a = part.vert(p(u0, v0)); b = part.vert(p(u1, v0)); c = part.vert(p(u1, v1)); d = part.vert(p(u0, v1))
        part.quad(a, b, c, d)
    return len(rects)


def fix_winding(part, outward):
    """Make every triangle face `outward(centroid)`: belt and braces for the hand winding."""
    for t, (a, b, c) in enumerate(part.tris):
        f = np.cross(part.pos[b] - part.pos[a], part.pos[c] - part.pos[a])
        centroid = (part.pos[a] + part.pos[b] + part.pos[c]) / 3
        if np.dot(f, outward(centroid)) < 0:
            part.tris[t] = (a, c, b)


def build():
    top, bottom, shell_side, glow_side = deck()
    pod_side, pod_cap, pod_ring = pods()
    fix_winding(top, lambda p: np.array([0, 1, 0]))
    fix_winding(bottom, lambda p: np.array([0, -1, 0]))
    for p in (shell_side, glow_side):
        fix_winding(p, lambda c: np.array([c[0] * (WIDTH / LENGTH) ** 2, 0, c[2]]))
    fix_winding(pod_side, lambda c: np.array([c[0] - math.copysign(POD_X, c[0]), 0, c[2]]))
    fix_winding(pod_cap, lambda p: np.array([0, -1, 0]))
    fix_winding(pod_ring, lambda p: np.array([0, -1, 0]))
    visor_mask, text_mask = logo_masks()
    visor, words = Part(), Part()
    mask_quads(visor, visor_mask)
    mask_quads(words, text_mask)
    visor.overlay = words.overlay = True
    fix_winding(visor, lambda p: np.array([0, 1, 0]))
    fix_winding(words, lambda p: np.array([0, 1, 0]))
    # (material, parts), in batch order.
    return [(0, [top]), (1, [bottom, shell_side, visor, words]), (2, [glow_side, pod_cap]), (3, [pod_side, pod_ring])]


def encode(batches):
    vertex = bytearray()
    index = []
    batch_records = []
    lo = np.full(3, np.inf)
    hi = np.full(3, -np.inf)
    base = 0
    for material, parts in batches:
        start = len(index)
        for part in parts:
            ns = part.normals()
            for p, n, uv in zip(part.pos, ns, part.uv):
                vertex += struct.pack('<8f', *p, *n, *uv)
                lo = np.minimum(lo, p)
                hi = np.maximum(hi, p)
            for t in part.tris:
                index.extend(base + i for i in t)
            base += len(part.pos)
        batch_records.append((start, len(index) - start, material))
    assert base < 65536
    index_bytes = struct.pack('<%dH' % len(index), *index)
    out = bytearray()
    # magic, version 3, header size 60, flags (compress attributes together: meaningless
    # without compression, as upstream always sets it), 3 attributes, batches, uint16 indices.
    out += struct.pack('<9I', 12456751, 3, 60, 4, 3, len(batch_records), 3, len(index_bytes), len(vertex))
    out += struct.pack('<6f', *lo, *hi)
    out += struct.pack('<2f', 1.0, 1.0)
    # position, normal, uv0: all float.
    out += struct.pack('<6I', 0, 0, 1, 0, 3, 0)
    for b in batch_records:
        out += struct.pack('<3I', *b)
    out += index_bytes
    out += vertex
    return bytes(out), lo, hi, len(index) // 3


def xxh64(data, seed=1):
    M = (1 << 64) - 1
    P1, P2, P3, P4, P5 = 0x9E3779B185EBCA87, 0xC2B2AE3D27D4EB4F, 0x165667B19E3779F9, 0x85EBCA77C2B2AE63, 0x27D4EB2F165667C5
    rotl = lambda x, r: ((x << r) | (x >> (64 - r))) & M
    rnd = lambda acc, v: (rotl((acc + v * P2) & M, 31) * P1) & M
    merge = lambda acc, v: (((acc ^ rnd(0, v)) * P1) + P4) & M
    n, i = len(data), 0
    u64 = lambda i: struct.unpack_from('<Q', data, i)[0]
    if n >= 32:
        v = [(seed + P1 + P2) & M, (seed + P2) & M, seed, (seed - P1) & M]
        while i + 32 <= n:
            v = [rnd(v[k], u64(i + 8 * k)) for k in range(4)]
            i += 32
        h = (rotl(v[0], 1) + rotl(v[1], 7) + rotl(v[2], 12) + rotl(v[3], 18)) & M
        for k in range(4):
            h = merge(h, v[k])
    else:
        h = (seed + P5) & M
    h = (h + n) & M
    while i + 8 <= n:
        h ^= rnd(0, u64(i))
        h = (rotl(h, 27) * P1 + P4) & M
        i += 8
    if i + 4 <= n:
        h ^= (struct.unpack_from('<I', data, i)[0] * P1) & M
        h = (rotl(h, 23) * P2 + P3) & M
        i += 4
    while i < n:
        h ^= (data[i] * P5) & M
        h = (rotl(h, 11) * P1) & M
        i += 1
    h ^= h >> 33
    h = (h * P2) & M
    h ^= h >> 29
    h = (h * P3) & M
    h ^= h >> 32
    return h


def preview(batches, path):
    """A quick flat-shaded look from above and below, painter's algorithm."""
    from PIL import Image, ImageDraw
    colours = {0: (30, 32, 36), 1: (232, 235, 240), 2: (80, 235, 255), 3: (120, 125, 135)}
    img = Image.new('RGB', (1400, 900), (150, 160, 170))
    d = ImageDraw.Draw(img)
    light = np.array([0.3, 0.8, 0.5]); light /= np.linalg.norm(light)
    for view, (cx, cy), flip in ((0, (700, 260), 1), (1, (700, 660), -1)):
        yaw, pitch = 0.6, 0.45 * flip
        cy_, sy = math.cos(yaw), math.sin(yaw)
        cp, sp = math.cos(pitch), math.sin(pitch)

        def project(p):
            x, y, z = p
            x, z = cy_ * x + sy * z, -sy * x + cy_ * z
            y, z = cp * y - sp * z, sp * y + cp * z
            return x, y, z
        faces = []
        for material, parts in batches:
            for part in parts:
                for a, b, c in part.tris:
                    pa, pb, pc = (np.array(project(part.pos[i])) for i in (a, b, c))
                    nrm = np.cross(pb - pa, pc - pa)
                    if nrm[2] <= 0:  # facing away (camera looks down -z)
                        continue
                    nw = np.cross(part.pos[b] - part.pos[a], part.pos[c] - part.pos[a])
                    nw /= np.linalg.norm(nw) or 1
                    shade = 0.45 + 0.55 * max(np.dot(nw, light), 0) if material != 2 else 1.0
                    col = tuple(int(min(255, v * shade)) for v in colours[material])
                    faces.append(((pa[2] + pb[2] + pc[2]) / 3, getattr(part, 'overlay', False), [(cx + 1100 * q[0], cy - 1100 * q[1]) for q in (pa, pb, pc)], col))
        # The deck graphic lies on the top: drawn after the deck, whatever the sort says.
        for _, _, pts, col in sorted(faces, key=lambda f: (f[1], f[0])):
            d.polygon(pts, fill=col)
    img.save(path)


if __name__ == '__main__':
    batches = build()
    data, lo, hi, tris = encode(batches)
    with open(sys.argv[1], 'wb') as f:
        f.write(data)
    print('bytes', len(data), 'triangles', tris)
    print('bounds', [round(v, 6) for v in lo], [round(v, 6) for v in hi])
    print('url hoverboard_bmesh_%d.bmesh' % xxh64(data))
    if len(sys.argv) > 2:
        preview(batches, sys.argv[2])
