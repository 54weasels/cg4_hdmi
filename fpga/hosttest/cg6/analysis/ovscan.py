# ovscan.py: tests whose vertex writes overflow 32 bits signed (REL add, or ABS + RASTEROFF)
import sys, subprocess
from paths import *
import gxmodel as g
from ck import load
G = load(GOLDEN + '/gx_v1_s1.txt')
def ovf(a, b): s = a + b; return not (-2**31 <= s < 2**31)
for suite, n in (('point', 300), ('line', 2000), ('poly', 2000), ('rect', 1000), ('clip', 1000), ('queue', 2000)):
    S = load(f'{VEC}/ck_{suite}.txt')
    L = subprocess.run([CG6VEC, 'gen', suite, '1', str(n), '0'], capture_output=True, text=True).stdout.split('\n')
    byt = {}; cur = None
    for l in L:
        if l.startswith('T '): cur = int(l.split()[1]); byt[cur] = []
        if cur is not None: byt[cur].append(l)
    hits = []
    for idx, LL in byt.items():
        m = g.Model({}); m.draw = lambda: None; hit = []
        for l in LL:
            t = l.split()
            if t and t[0] == 'W':
                off, v = int(t[1], 16), int(t[2], 16)
                if 0x800 <= off < 0x940 and (off & 0xf) in (0, 4, 0x10, 0x14):
                    isy = (off >> 2) & 1; rel = (off >> 4) & 1
                    arr = m.Y if isy else m.X
                    a = g.s32(arr[(m.ix - 1) % 4]) if rel else (m.oy if isy else m.ox)
                    if ovf(a, g.s32(v)): hit.append(('rel' if rel else 'abs', 'y' if isy else 'x'))
            m.run([l])
        if hit:
            ok = S.get((suite, idx)) == G.get((suite, idx))
            hits.append((idx, ok, hit[:3]))
    print(suite, len(hits), 'tests overflow;', sum(1 for h in hits if h[1]), 'of them pass:', [h[0] for h in hits if h[1]][:15], 'fail:', [h[0] for h in hits if not h[1]][:15])
