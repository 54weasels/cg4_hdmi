import sys, subprocess, itertools
from collections import Counter
from paths import *
import gxmodel as g, cg6cmp
from ck import load
GOLD = load(GOLDEN + '/gx_v1_s1.txt')
tests = {}
for hdr, t, _ in cg6cmp.parse_raw(VEC + '/ck_blit.raw'): tests.update(t)
L = subprocess.run([CG6VEC, 'gen', 'blit', '1', '1000', '0'], capture_output=True, text=True).stdout.split('\n')
byt = {}; cur = None
for l in L:
    if l.startswith('T '): cur = int(l.split()[1]); byt[cur] = []
    if cur is not None: byt[cur].append(l)
def axis(a0, a1, b0, b1, v):
    """v = (ext, dirrule, dst anchor when backward, src anchor when backward) -> [(src, dst)]"""
    ext, dr, dan, san = v
    ws, wd = a1 - a0, b1 - b0
    n = {'src': ws, 'dst': wd, 'min': min(ws, wd), 'max': max(ws, wd)}[ext]
    if n < 0: return []
    back = {'dir': b0 > a0, 'dir2': b0 >= a0, 'dirE': b1 > a1, 'start': False}[dr]
    if back:
        bs = b1 if dan == 'end' else b0 + n
        as_ = a1 if san == 'end' else a0 + n
        return [(as_ - k, bs - k) for k in range(n + 1)]
    return [(a0 + k, b0 + k) for k in range(n + 1)]
class B(g.Model):
    def blit(s, vx, vy):
        X = [g.s32(v) for v in s.X]; Y = [g.s32(v) for v in s.Y]
        xs = axis(X[0], X[1], X[2], X[3], vx); ys = axis(Y[0], Y[1], Y[2], Y[3], vy)
        snap = dict(s.fb); s.unknown = False
        for sy, y in ys:
            for sx, x in xs:
                c = s.clip
                if (x, y) not in s.fb or not (c[0] <= x <= c[2] and c[1] <= y <= c[3]): continue
                if not (s.pixm() >> (31 - (x & 31))) & 1: continue
                if (sx, sy) not in snap: s.unknown = True; continue
                d = s.fb[(x, y)]; sv = snap[(sx, sy)]; pm = s.pm(); o = 0
                for b in range(8):
                    if (pm >> b) & 1:
                        fi, bi, si, di = (s.f >> b) & 1, (s.b >> b) & 1, (sv >> b) & 1, (d >> b) & 1
                        o |= ((s.rop >> (fi * 8 + bi * 4 + si * 2 + di)) & 1) << b
                    else: o |= d & (1 << b)
                s.fb[(x, y)] = o
def tryit(idx, v):
    m = B({}); m.unknown = False
    for l in byt[idx]:
        m.run([l])
        if l.startswith('L ') and m.box: m.blit(*v)
    recs = list(tests[idx]); di = [i for i, r in enumerate(recs) if r[0] == 'D'][0]
    blv = [r for r in recs if r[0] == 'V']
    if blv and (blv[0][2] >> 31): return None
    recs[di] = ('D', g.frame_rows(m), recs[di][2])
    return (cg6cmp.checksum(recs) == int(GOLD[('blit', idx)], 16)), m.unknown
AX = [(e, d, da, sa) for e in ('dst', 'min', 'src') for d in ('dir', 'dir2', 'dirE', 'start')
      for da in ('end', 'n') for sa in ('end', 'n') if d != 'start' or (da, sa) == ('end', 'end')]
V = [(vx, vy) for vx in AX for vy in AX]
unequal = []
for idx in byt:
    m = g.Model({}); m.run(byt[idx])
    X = [g.s32(v) for v in m.X]; Y = [g.s32(v) for v in m.Y]
    if (X[1] - X[0], Y[1] - Y[0]) != (X[3] - X[2], Y[3] - Y[2]): unequal.append(idx)
def work(idx):
    got = []
    for v in V:
        r = tryit(idx, v)
        if r is None: return idx, None
        if r[0]: got.append(v)
    return idx, got
if __name__ == '__main__':
    import multiprocessing as mp, pickle
    mp.set_start_method('fork')
    with mp.Pool(6) as p: res = dict(p.map(work, unequal))
    pickle.dump(res, open(VEC + '/blitper.pkl', 'wb'))
    score = Counter(v for idx, got in res.items() if got for v in got)
    print(len(unequal), 'unequal;', sum(1 for g_ in res.values() if g_ is None), 'exceptions;',
          sum(1 for g_ in res.values() if g_ == []), 'fit no variant')
    for v, n in score.most_common(12): print(n, v)
