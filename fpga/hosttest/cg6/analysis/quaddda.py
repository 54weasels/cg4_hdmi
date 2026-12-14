# quaddda.py: the GX quad fill as the RTL will do it: per edge a DDA at half rows
# (N = 2*dy*x, stepping dx per half row; q = floor(N/D), r = N mod D, D = 2*dy), per row the
# span from the four edges. Checked against gxmodel's exact rules.
import sys, random
from paths import *
import gxmodel as g

def fdiv(a, b): return a // b             # floor (Python)

class Edge:
    def __init__(s, a, b, y0):
        (xa, ya), (xb, yb) = a, b
        if ya > yb: xa, ya, xb, yb = xb, yb, xa, ya
        s.xt, s.yt, s.yb = xa, ya, yb
        s.xmn, s.xmx = min(xa, xb), max(xa, xb)
        s.dx, s.dy = xb - xa, yb - ya
        s.hz = s.dy == 0
        s.xmaj = abs(s.dx) >= s.dy
        if s.hz: return
        s.D = 2 * s.dy
        s.dq, s.dr = fdiv(s.dx, s.D), s.dx % s.D     # dx = dq*D + dr, 0 <= dr < D
        # start at t = 2*(y0 - yt) - 1 (row y0, half a row up): N = D*xt + dx*t
        t = 2 * (y0 - s.yt) - 1
        p = s.dx * t                                   # the multiply
        s.q, s.r = s.xt + fdiv(p, s.D), p % s.D         # the divide
    def step(s):
        s.r += s.dr; s.q += s.dq
        if s.r >= s.D: s.r -= s.D; s.q += 1
    def row(s, y):
        """-> (overlap lo, hi) or None, nonovl crossing or None; leaves the state at y+1/2"""
        if s.hz:
            return ((s.xmn, s.xmx) if y == s.yt else None), None
        q0, r0 = s.q, s.r; s.step(); q1, r1 = s.q, s.r; s.step(); q2, r2 = s.q, s.r
        act = s.yt <= y <= s.yb
        ov = None
        if act:
            if not s.xmaj:
                x = q1 + (r1 >= s.dy); ov = (x, x)
            elif s.dx >= 0:
                lo, hi = q0 + (r0 != 0), q2 + (r2 != 0) - 1
                lo, hi = max(lo, s.xmn), min(hi, s.xmx); ov = (lo, hi) if lo <= hi else None
            else:
                lo, hi = q2 + 1, q0
                lo, hi = max(lo, s.xmn), min(hi, s.xmx); ov = (lo, hi) if lo <= hi else None
        cr = q1 + (r1 != 0) if s.yt <= y < s.yb else None
        return ov, cr

def quad_rows(p, nonovl, yr):
    ys = [y for _, y in p]
    y0 = max(min(ys), yr[0]); y1 = min(max(ys) - (1 if nonovl else 0), yr[1])
    E = [Edge(p[k], p[(k + 1) % 4], y0) for k in range(4)]
    rows = {}
    for y in range(y0, y1 + 1):
        r = [e.row(y) for e in E]
        if nonovl:
            c = [cr for _, cr in r if cr is not None]
            if len(c) >= 2 and max(c) - 1 >= min(c): rows[y] = (min(c), max(c) - 1)
        else:
            o = [ov for ov, _ in r if ov is not None]
            if o: rows[y] = (min(a for a, _ in o), max(b for _, b in o))
    return rows

if __name__ == '__main__':
    random.seed(7)
    n = 0
    for it in range(20000):
        R = random.choice((6, 20, 60))
        p = [(random.randint(-R, R), random.randint(-R, R)) for _ in range(4)]
        if random.random() < 0.3: p[3] = p[2]
        if random.random() < 0.1: p[1] = p[2] = p[3]
        if g.shape(p) == 'poly' and __import__('stmodel').nonmono(p): continue
        yr = (random.randint(-R - 2, 0), random.randint(0, R + 2))
        for nonovl in (False, True):
            a = quad_rows(p, nonovl, yr)
            if nonovl:
                b = {y: sp[0] for y, sp in g.rows_halfopen(p, yr).items()}
                assert all(len(sp) == 1 for sp in g.rows_halfopen(p, yr).values()), p
            else:
                b = g.rows_overlap(p, yr)
            assert a == b, (p, nonovl, yr, a, b)
            n += 1
    print(n, 'quads agree')
