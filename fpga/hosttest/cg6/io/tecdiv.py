# tecdiv.py: TEC divide probes -> tecdiv.txt, tecdiv.labels
#
# The divide is x'' = (A x') r + B with r ~ 1/w' good to about 24 bits; the reciprocal's algorithm
# and, with fewer than 4 columns, the divisor are unknown (tmv). Here:
#   recip  identity 4x4 at DATA16, VDC A=C=E=1, B=D=F=0 at DATA40, x = 1.0: DATA08 = r(w)
#   bd     the same with B, D nonzero: the + B step
#   cols   1..3 columns with the divide: what divides
#   auto   autoload with VDC on, the divide, the clip check: what reaches X0..Y3
# Each probe reads DATA04..10 raw (INTRNL0 and 1), CLIPCHECK and STATUS. One io run, state carries.
import os, random, struct
SP = os.path.dirname(os.path.abspath(__file__))
random.seed(6)

def f(x): return struct.unpack('>I', struct.pack('>f', x))[0]
def h(v): return format(v & 0xFFFFFFFF, 'x')
def W(off, v): return f'w {off:x} {h(v)}'
def R(off): return f'r {off:x}'
D = lambda i: 0x1100 + 4 * i
MV, CLIP, VDC, STATUS = 0x1000, 0x1004, 0x1008, 0x10
FLT, IN0, IN1 = 0x4000, 0x8000, 0xA000
VP = 40
def VX(kind, prim, rel, c): return 0x1800 + 0x200 * kind + 0x40 * prim + 0x10 * rel + 4 * c

P = []
def probe(label, ops): P.append((label, ' '.join(ops)))

def readback(regs=(4, 5, 6, 7, 8, 9, 10)):
    o = [W(VDC, IN0 | VP)] + [R(D(i)) for i in regs]
    o += [W(VDC, IN1 | VP)] + [R(D(i)) for i in regs]
    return o + [R(CLIP), R(STATUS)]

def setup(mp=16, a=(1.0, 0.0, 1.0, 0.0, 1.0, 0.0), m4=None):
    """identity (or m4, 16 floats column-major) at mp, VDC constants at VP, DATA00..15 zero"""
    o = [W(MV, 0), W(CLIP, 0), W(VDC, FLT)]
    o += [W(D(i), 0) for i in range(16)]
    m = m4 or [1.0 if r == c else 0.0 for c in range(4) for r in range(4)]
    o += [W(D(mp + k), f(v)) for k, v in enumerate(m)]
    o += [W(D(VP + k), f(v)) for k, v in enumerate(a)]
    return o

def point(mv, vdc, x, y, z=None, w=None, prim=0, kind=2, conv=f):
    o = [W(MV, mv), W(VDC, vdc), W(CLIP, 0), W(STATUS, 0)]
    if w is not None: o.append(W(VX(kind, prim, 0, 3), conv(w)))
    if z is not None: o.append(W(VX(kind, prim, 0, 2), conv(z)))
    o += [W(VX(kind, prim, 0, 1), conv(y)), W(VX(kind, prim, 0, 0), conv(x))]
    return o

# --- recip: r(w) over exact powers, a mantissa sweep, random mantissas, signs and extremes
DIV4 = 0x8000 | 0x400 | 0x300 | 16
ws = [2.0 ** k for k in range(-12, 13)]
ws += [1 + i / 64 for i in range(1, 64)]
ws += [1 + random.getrandbits(23) / 2 ** 23 for _ in range(48)]
ws += [-1.0, -2.0, -3.0, -0.75, -1.2345, 3.0, 5.0, 7.0, 9.0, 10.0, 100.0, 1000.0, 0.1, 0.3,
       1 - 2 ** -24, 1 + 2 ** -23, 2 - 2 ** -23, 2 ** 40, 2 ** -40, 2 ** 100, 2 ** -100, 0.0]
first = True
for wv in ws:
    yv = random.choice([1.0, 3.0, 0.7, -5.5, 1 + random.getrandbits(23) / 2 ** 23])
    o = setup() if first else []
    first = False
    probe(f'recip w={wv!r} y={yv!r}', o + point(DIV4, FLT | VP, 1.0, yv, w=wv) + readback())

# --- bd: the + B step, and A != 1
for wv, a in ((3.0, (1.0, 0.5, 1.0, -0.25, 1.0, 0.0)), (7.0, (2.0, 100.0, -3.0, 0.001, 1.0, 0.0)),
              (1.5, (576.0, 576.0, -450.0, 450.0, 1.0, 0.0)), (0.3, (1.0, 1.0, 1.0, 1.0, 1.0, 0.0))):
    probe(f'bd w={wv} vdc={a}', setup(a=a) + point(DIV4, FLT | VP, 1.0, 2.5, w=wv) + readback())

# --- z (k = 1) with the divide
probe('div z k=1 w=3', setup() + point(DIV4, FLT | 0x100 | VP, 1.0, 2.0, z=0.5, w=3.0) + readback())

# --- cols < 4 with the divide: what divides?
for j in (2, 1, 0):
    mv = 0x8000 | 0x400 | j << 8 | 16
    # a 4-column divide first (w' = 2), then the narrow one, with and without w, and with DATA07 set
    probe(f'cols{j+1}: after 4-col w=2; narrow w=4', setup() + point(DIV4, FLT | VP, 1.0, 1.0, w=2.0) +
          point(mv, FLT | VP, 1.0, 3.0, w=4.0) + readback())
    probe(f'cols{j+1}: again, narrow w=8 (does the divisor follow w?)',
          point(mv, FLT | VP, 1.0, 3.0, w=8.0) + readback())
    probe(f'cols{j+1}: no w written', point(mv, FLT | VP, 1.0, 3.0) + readback())
    probe(f'cols{j+1}: DATA07 = 5 written first', [W(VDC, FLT), W(D(7), f(5.0))] +
          point(mv, FLT | VP, 1.0, 3.0, w=4.0) + readback())
    probe(f'cols{j+1}: after 4-col w=0.25', point(DIV4, FLT | VP, 1.0, 1.0, w=0.25) +
          point(mv, FLT | VP, 1.0, 3.0, w=4.0) + readback())
    probe(f'cols{j+1}: x=2 (x itself?)', point(mv, FLT | VP, 2.0, 3.0, w=4.0) + readback())
    probe(f'cols{j+1}: 4th column of the matrix = 6 (M[28..31])', setup(m4=[1.0 if r == c else 0.0
          for c in range(3) for r in range(4)] + [0.0, 0.0, 0.0, 6.0]) +
          point(mv, FLT | VP, 1.0, 3.0, w=4.0) + readback())
# 3 rows (no z) with the divide, 3 and 4 columns: rows (x, y, w)
for j in (3, 2):
    m3 = [1.0 if r == c else 0.0 for c in range(4) for r in range(3)]
    m3[3 * 3 + 2] = 1.0                    # 4th column picks w
    probe(f'rows3 cols{j+1} divide w=4', setup(m4=m3 + [0.0] * 4) +
          point(0x8000 | j << 8 | 16, FLT | VP, 1.0, 3.0, w=4.0) + readback())

# --- autoload: with VDC on, the divide, the clip check (integer vertex writes)
FX = 0x22                                   # a 3x2 matrix there (x' = x + 560, y' = y + 300)
def auto_setup():
    m = [1.0, 0.0, 560.0, 0.0, 1.0, 300.0]   # column-major, 3 rows: (x, y, 1)
    return setup() + [W(VDC, FLT)] + [W(D(FX + k), f(v)) for k, v in enumerate(m)] + \
        [W(0x4, 0x14aac0), W(0xc0, 0), W(0xc4, 0)]
def fbcread(): return [R(0x80 + 16 * i + 4 * c) for i in range(4) for c in range(2)] + [R(0x4)]
probe('auto plain (as tauto)', auto_setup() + point(0x4000 | 0x100 | FX, FLT | VP, 7, -3, kind=0,
      conv=lambda v: v) + fbcread() + readback())
probe('auto VDC on: A=1 B=0 -> x\'\' = x\'', point(0x4000 | 0x100 | FX, FLT | 0x1000 | VP, 7, -3,
      kind=0, conv=lambda v: v) + fbcread() + readback())
probe('auto VDC on: A=2 B=10 C=-1 D=5', [W(VDC, FLT)] + [W(D(VP + k), f(v)) for k, v in
      enumerate((2.0, 10.0, -1.0, 5.0, 1.0, 0.0))] + point(0x4000 | 0x100 | FX, FLT | 0x1000 | VP,
      7, -3, kind=0, conv=lambda v: v) + fbcread() + readback())
probe('auto with the divide, 4 cols identity, w=2', setup(a=(2.0, 10.0, -1.0, 5.0, 1.0, 0.0)) +
      [W(0x4, 0x14aac0)] + point(0x4000 | DIV4, FLT | VP, 100.0, 60.0, w=2.0) + fbcread() + readback())
probe('auto 3 cols identity (z?)', point(0x4000 | 0x400 | 0x200 | 16, FLT | VP, 11.0, 22.0, z=33.0) +
      fbcread() + readback())
probe('auto 4 cols identity no divide', point(0x4000 | 0x400 | 0x300 | 16, FLT | VP, 12.0, 23.0, z=34.0,
      w=2.0) + fbcread() + readback())
# clip check on: a point inside, then outside (hidden): is it still loaded?
for x, lab in ((0.5, 'inside'), (3.0, 'outside x>w')):
    probe(f'auto + clip, {lab}', [W(MV, 0x4000 | 0x400 | 0x300 | 16), W(VDC, FLT | VP),
          W(CLIP, 0x01030303), W(STATUS, 0), W(VX(2, 0, 0, 3), f(1.0)), W(VX(2, 0, 0, 2), f(0.5)),
          W(VX(2, 0, 0, 1), f(0.25)), W(VX(2, 0, 0, 0), f(x))] + fbcread() + readback())
probe('auto + clip, a line (2 points) one outside', [W(0x4, 0x14aac0), W(MV, 0x4000 | 0x400 | 0x300 | 16),
      W(VDC, FLT | VP), W(CLIP, 0x01030303)] +
      [W(VX(2, 1, 0, c), f(v)) for c, v in ((3, 1.0), (1, 0.2), (0, 0.3))] +
      [W(VX(2, 1, 0, c), f(v)) for c, v in ((3, 1.0), (1, 0.2), (0, 5.0))] + fbcread() + readback())

open(SP + '/tecdiv.txt', 'w').write('\n'.join(b for _, b in P) + '\n')
open(SP + '/tecdiv.labels', 'w').write('\n'.join(l for l, _ in P) + '\n')
print(len(P), 'probes', max(len(b) for _, b in P), 'chars max', sum(len(b) for _, b in P), 'total')
