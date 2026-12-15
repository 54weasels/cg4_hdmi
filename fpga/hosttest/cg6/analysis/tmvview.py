"""tmv: per test the configuration and which reads differ"""
import sys
from collections import Counter
from tecfit import gen, raw, pair, replay
ops = gen('tmv'); vals, _ = raw('tmv')
def conf(t):
    mv = vdc = clip = 0; verts = []
    for o in t:
        if o[0] != 'W': continue
        if o[1] == 0x1000: mv = o[2]
        elif o[1] == 0x1004: clip = o[2]
        elif o[1] == 0x1008 and not verts: vdc = o[2]
        elif 0x1800 <= o[1] < 0x1e00:
            off = o[1] - 0x1800
            if (off >> 2) & 3 == 0: verts.append((off >> 9, (off >> 6) & 7, (off >> 4) & 1))
    return mv, vdc, clip, verts
def tests():
    for i in sorted(vals):
        t = pair(ops[i], vals[i])
        rp = list(replay(t))
        yield i, t, conf(t), rp
if __name__ == '__main__':
    c = Counter(); ex = {}
    for i, t, (mv, vdc, clip, verts), rp in tests():
        bad = sorted({off for n, off, m, gx, mo, v in rp if gx != mo})
        key = (('dv' if mv >> 15 & 1 else '') + ('vm' if vdc >> 12 & 1 else '') +
               ('rel' if any(v[2] for v in verts) else '') + f"t{vdc >> 13}", tuple(hex(b) for b in bad))
        c[key] += 1; ex.setdefault(key, []).append(i)
    for k in sorted(c, key=str): print(k, c[k], ex[k][:8])
