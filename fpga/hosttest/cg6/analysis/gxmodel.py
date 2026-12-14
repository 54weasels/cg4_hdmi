# gxmodel.py: a Python model of the GX's drawing (points, lines, quads, rects; no blits or font)
# for testing fill rules against GX checksums. Frame = dict over the dump box.
import sys, math
from fractions import Fraction as F
from paths import *
import cg6cmp
from stmodel import status, shape, s32, s16, FILL
W_, H_ = 1152, 900

def rnd_up(v):                      # nearest, an exact half up
    return math.floor(v + F(1, 2))

def line_pixels(a, b):
    """the GX line rule: nearest, an exact half to the larger coordinate"""
    (xa, ya), (xb, yb) = a, b
    dx, dy = xb - xa, yb - ya
    if dx == 0 and dy == 0: return [(xa, ya)]
    if abs(dx) >= abs(dy):
        s = 1 if dx > 0 else -1
        return [(xa + s * k, ya + rnd_up(F(dy * k, abs(dx)))) for k in range(abs(dx) + 1)]
    s = 1 if dy > 0 else -1
    return [(xa + rnd_up(F(dx * k, abs(dy))), ya + s * k) for k in range(abs(dy) + 1)]

def edge_run(a, b, y):
    """the pixels of GX line a-b on row y: (lo, hi) or None"""
    (xa, ya), (xb, yb) = a, b
    if not (min(ya, yb) <= y <= max(ya, yb)): return None
    dx, dy = xb - xa, yb - ya
    if dy == 0: return (min(xa, xb), max(xa, xb))
    if abs(dx) < abs(dy):                    # y-major: one pixel a row
        x = rnd_up(xa + F(dx * (y - ya), dy)); return (x, x)
    # x-major: the x's whose nearest y (half up) is y
    lo_v, hi_v = xa + F((2 * (y - ya) - 1) * dx, 2 * dy), xa + F((2 * (y - ya) + 1) * dx, 2 * dy)
    if (dx > 0) == (dy > 0): l, r = math.ceil(lo_v), math.ceil(hi_v) - 1
    else: l, r = math.floor(hi_v) + 1, math.floor(lo_v)
    l, r = max(l, min(xa, xb)), min(r, max(xa, xb))
    return (l, r) if l <= r else None

def rows_overlap(p, yr=None):
    ys = [y for _, y in p]
    y0, y1 = min(ys), max(ys)
    if yr: y0, y1 = max(y0, yr[0]), min(y1, yr[1])
    rows = {}
    for y in range(y0, y1 + 1):
        lo = hi = None
        for k in range(4):
            r = edge_run(p[k], p[(k + 1) % 4], y)
            if r: lo = r[0] if lo is None else min(lo, r[0]); hi = r[1] if hi is None else max(hi, r[1])
        if lo is not None: rows[y] = (lo, hi)
    return rows

def rows_halfopen(p, yr=None):
    """pixel centres inside: rows ymin..ymax-1, x from ceil(left) to ceil(right)-1 (even-odd
    over the edges crossing y)"""
    ys = [y for _, y in p]
    y0, y1 = min(ys), max(ys) - 1
    if yr: y0, y1 = max(y0, yr[0]), min(y1, yr[1])
    rows = {}
    for y in range(y0, y1 + 1):
        xs = []
        for k in range(4):
            (xa, ya), (xb, yb) = p[k], p[(k + 1) % 4]
            if ya == yb: continue
            if ya > yb: xa, ya, xb, yb = xb, yb, xa, ya
            if ya <= y < yb: xs.append(xa + F((xb - xa) * (y - ya), yb - ya))
        xs.sort()
        spans = []
        for i in range(0, len(xs) - 1, 2):
            l, r = math.ceil(xs[i]), math.ceil(xs[i + 1]) - 1
            if r >= l: spans.append((l, r))
        if spans: rows[y] = spans
    return rows

class Model:
    def __init__(s, cfg):
        s.cfg = cfg
        s.X = [0] * 4; s.Y = [0] * 4; s.ix = 0
        s.clip = [0, 0, W_ - 1, H_ - 1]; s.ox = s.oy = 0
        s.rop = 0; s.pm_mode = s.px_mode = s.patt = 2; s.nonovl = False; s.attr = 2
        s.f = s.b = 0; s.pm_r = 0xFF; s.pix_r = 0xFFFFFFFF; s.pat = [0] * 8; s.ax = s.ay = 0
        s.fb = {}; s.qt = 0; s.box = None; s.notes = []
    def setrop(s, v):
        s.rop = v & 0xFFFF
        if v >> 30: s.pm_mode = v >> 30
        if (v >> 28) & 3: s.px_mode = (v >> 28) & 3
        if (v >> 26) & 3: s.patt = (v >> 26) & 3
        if (v >> 24) & 3: s.nonovl = ((v >> 24) & 3) == 2
        if (v >> 22) & 3: s.attr = (v >> 22) & 3
    def pm(s): return 0 if s.pm_mode == 1 else s.pm_r if s.pm_mode == 3 else 0xFF
    def pixm(s): return 0 if s.px_mode == 1 else s.pix_r if s.px_mode == 3 else 0xFFFFFFFF
    def patbit(s, x, y):
        row = (y + s.ay) & 15; wv = s.pat[row >> 1]
        hv = wv & 0xFFFF if row & 1 else wv >> 16
        return (hv >> (15 - ((x + s.ax) & 15))) & 1
    def src(s, x, y):
        return 0 if s.patt == 1 else (0xFF if s.patbit(x, y) else 0) if s.patt == 3 else 0xFF
    def pix(s, x, y):
        c = s.clip
        if not (c[0] <= x <= c[2] and c[1] <= y <= c[3] and 0 <= x < W_ and 0 <= y < H_): return
        if not (s.pixm() >> (31 - (x & 31))) & 1: return
        if (x, y) not in s.fb: return            # outside the dump box: not tracked
        d = s.fb[(x, y)]; sv = s.src(x, y); pm = s.pm(); o = 0
        for i in range(8):
            if (pm >> i) & 1:
                fi, bi, si, di = (s.f >> i) & 1, (s.b >> i) & 1, (sv >> i) & 1, (d >> i) & 1
                o |= ((s.rop >> (fi * 8 + bi * 4 + si * 2 + di)) & 1) << i
            else: o |= d & (1 << i)
        s.fb[(x, y)] = o
    def span(s, y, xl, xr):
        for x in range(max(xl, s.clip[0], s.box[0]), min(xr, s.clip[2], s.box[0] + s.box[2] - 1) + 1):
            s.pix(x, y)
    def fill(s, op, x0, y0, w, h, v):
        s.box = (x0, y0, w, h)
        rows = cg6cmp.fill_rows((op, v), x0, y0, w, h)
        s.fb = {(x0 + i, y0 + j): rows[j][i] for j in range(h) for i in range(w)}
    def draw(s):
        p = [(s32(x), s32(y)) for x, y in zip(s.X, s.Y)]
        st = status(s.X, s.Y, s.clip, s.qt, s.attr)
        if st >> 31 or (st & 7) == 4: s.notes.append('none'); return
        sh = shape(p)
        kind = s.cfg.get('kind', lambda m, sh, qt: 'quad')(s, sh, s.qt)
        s.notes.append(f'{sh}/{kind}')
        if kind == 'rect':
            xl, xr = sorted((p[0][0], p[2][0])); yt, yb = sorted((p[0][1], p[2][1]))
            for y in range(max(yt, s.box[1]), min(yb, s.box[1] + s.box[3] - 1) + 1): s.span(y, xl, xr)
        elif kind == 'none': pass
        else:
            s.fillq(p)
    def fillq(s, p):
        yr = (max(s.box[1], s.clip[1]), min(s.box[1] + s.box[3] - 1, s.clip[3]))
        if s.nonovl:
            for y, sp in s.cfg['nonovl'](p, yr).items():
                for xl, xr in sp: s.span(y, xl, xr)
        else:
            for y, (xl, xr) in s.cfg['overlap'](p, yr).items(): s.span(y, xl, xr)
    def run(s, lines):
        for l in lines:
            t = l.split()
            if not t or t[0] in ('#', 'T'): continue
            op = t[0]
            if op == 'W':
                off = int(t[1], 16); v = int(t[2], 16)
                if off == 0x4:
                    if (v >> 6) & 1: s.ix = (v >> 4) & 3
                elif off == 0xe0: s.clip[0] = s16(v)
                elif off == 0xe4: s.clip[1] = s16(v)
                elif off == 0xf0: s.clip[2] = s16(v)
                elif off == 0xf4: s.clip[3] = s16(v)
                elif off == 0xc0: s.ox = s16(v)
                elif off == 0xc4: s.oy = s16(v)
                elif off == 0x108: s.setrop(v)
                elif off == 0x100: s.f = v & 0xFF
                elif off == 0x104: s.b = v & 0xFF
                elif off == 0x10c: s.pm_r = v & 0xFF
                elif off == 0x110: s.pix_r = v
                elif off == 0x11c: s.ax = (v >> 16) & 15; s.ay = v & 15
                elif 0x120 <= off < 0x140: s.pat[(off - 0x120) >> 2] = v
                elif 0x80 <= off <= 0xbc and (off & 8) == 0: (s.Y if off & 4 else s.X)[(off - 0x80) >> 4] = v
                elif 0x800 <= off < 0x940 and (off & 0xf) in (0, 4, 0x10, 0x14):
                    typ = (off - 0x800) >> 6; isy = (off >> 2) & 1; rel = (off >> 4) & 1; s.qt = typ
                    arr = s.Y if isy else s.X
                    val = (arr[(s.ix - 1) % 4] + s32(v)) & 0xffffffff if rel else (s32(v) + (s.oy if isy else s.ox)) & 0xffffffff
                    for j in range(FILL[typ]): arr[(s.ix + j) % 4] = val
                    if typ == 4 or not isy: s.ix = (s.ix + 1) % 4
            elif op in ('F', 'C'):
                s.fill(op, int(t[1]), int(t[2]), int(t[3]), int(t[4]), int(t[5], 16))
            elif op == 'G':
                if s.box: s.draw()
            elif op in ('L',): s.notes.append('blit!')
        return s

def frame_rows(m):
    x0, y0, w, h = m.box
    return [bytes(m.fb[(x0 + i, y0 + j)] for i in range(w)) for j in range(h)]
