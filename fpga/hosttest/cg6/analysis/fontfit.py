# fontfit.py: a FONT model; which variants reproduce the GX's checksums
import sys, subprocess, itertools
from collections import Counter
from paths import *
import gxmodel as g, cg6cmp
from ck import load
GOLD = load(GOLDEN + '/gx_v1_s1.txt')
L = subprocess.run([CG6VEC, 'gen', 'font', '1', '800', '0'], capture_output=True, text=True).stdout.split('\n')
byt = {}; cur = None
for l in L:
    if l.startswith('T '): cur = int(l.split()[1]); byt[cur] = []
    if cur is not None: byt[cur].append(l)
class Fm(g.Model):
    def __init__(s, v):
        super().__init__({}); s.v = v; s.data = 0; s.incx = 0; s.incy = 0; s.recs = []
    def fpix(s, x, y, sv):
        c = s.clip
        if not (c[0] <= x <= c[2] and c[1] <= y <= c[3]) or (x, y) not in s.fb: return
        if not (s.pixm() >> (31 - (x & 31))) & 1: return
        d = s.fb[(x, y)]; pm = s.pm(); o = 0
        for b in range(8):
            if (pm >> b) & 1:
                fi, bi, si, di = (s.f >> b) & 1, (s.b >> b) & 1, (sv >> b) & 1, (d >> b) & 1
                o |= ((s.rop >> (fi * 8 + bi * 4 + si * 2 + di)) & 1) << b
            else: o |= d & (1 << b)
        s.fb[(x, y)] = o
    def font(s, w):
        uns, wide = s.v[:2]; s.c8 = s.v[2] if len(s.v) > 2 else 'clamp'
        x0, x1, y0 = g.s32(s.X[0]), g.s32(s.X[1]), g.s32(s.Y[0])
        draw = not (s.attr == 1 and uns != 'draw')
        if draw and s.box:
            if s.data == 1:                       # colour8
                n = x1 - x0 if s.c8 != 'clamp' else min(x1 - x0, 3)
                for k in range(n + 1):
                    if k < 4 or s.c8 == 'wrap': s.fpix(x0 + k, y0, (w >> (24 - 8 * (k & 3))) & 0xFF)
                    elif s.c8 == 'zero': s.fpix(x0 + k, y0, 0)
            else:
                n = x1 - x0 if wide != 'clamp' else min(x1 - x0, 31)
                for k in range(n + 1):
                    if k < 32: b = (w >> (31 - k)) & 1
                    elif wide == 'zero': b = 0
                    elif wide == 'wrap': b = (w >> (31 - (k & 31))) & 1
                    s.fpix(x0 + k, y0, 0xFF if b else 0)
        if not (s.attr == 1 and uns == 'nodraw_noinc'):
            s.X[0] = (s.X[0] + s.incx) & 0xffffffff; s.X[1] = (s.X[1] + s.incx) & 0xffffffff
            s.Y[0] = (s.Y[0] + s.incy) & 0xffffffff
def play(idx, v):
    m = Fm(v)
    for l in byt[idx]:
        t = l.split()
        if not t: continue
        if t[0] == 'W':
            off = int(t[1], 16); val = int(t[2], 16)
            if off == 0x4 and (val >> 17) & 3: m.data = (val >> 17) & 3
            if off == 0xd0: m.incx = g.s16(val & 0xffff) if True else val
            if off == 0xd4: m.incy = g.s16(val & 0xffff)
            if off == 0x1c: m.font(val); continue
        if t[0] == 'R':
            off = int(t[1], 16)
            v_ = {0x80: m.X[0], 0x90: m.X[1], 0x84: m.Y[0], 0x94: m.Y[1]}[off]
            m.recs.append(('V', off, v_ & 0xffffffff)); continue
        m.run([l])
        if t[0] == 'D': m.recs.append(('D', g.frame_rows(m), m.box))
    return cg6cmp.checksum(m.recs) == int(GOLD[('font', idx)], 16)
V = [('nodraw_noinc', 'wrap', c) for c in ('clamp', 'zero', 'wrap')]
score = Counter(); fails = {}
for idx in byt:
    for v in V:
        if play(idx, v): score[v] += 1
        else: fails.setdefault(v, []).append(idx)
for v, n in score.most_common(): print(n, v, 'fail e.g.', fails.get(v, [])[:12])

if len(sys.argv) > 1:
    best = score.most_common(1)[0][0]
    for idx in fails[best]:
        LL = byt[idx]
        misc = [int(l.split()[2], 16) for l in LL if l.startswith('W 0004 ')][-1]
        incx = [g.s16(int(l.split()[2], 16) & 0xffff) for l in LL if l.startswith('W 00d0 ')][-1]
        incy = [g.s16(int(l.split()[2], 16) & 0xffff) for l in LL if l.startswith('W 00d4 ')][-1]
        x0 = [g.s32(int(l.split()[2], 16)) for l in LL if l.startswith('W 0080 ')][-1]
        x1 = [g.s32(int(l.split()[2], 16)) for l in LL if l.startswith('W 0090 ')][-1]
        y0 = [g.s32(int(l.split()[2], 16)) for l in LL if l.startswith('W 0084 ')][-1]
        rows = sum(1 for l in LL if l.startswith('W 001c '))
        m = g.Model({}); m.run(LL)
        print(f'font {idx}: c8 {(misc >> 17) & 3 == 1} x0 {x0} x1 {x1} (w {x1 - x0}) y0 {y0} rows {rows} inc {incx},{incy} clip {m.clip} attr {m.attr} rop {m.rop:04x} nonovl {int(m.nonovl)}')
