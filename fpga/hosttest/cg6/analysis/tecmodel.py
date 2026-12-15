"""tecmodel.py - the GX's TEC (transform engine), as measured on a real SBus GX.

This is the reference the RTL is checked against: every rule here is fitted to, and checked
with, the cg6vec TEC suites' raw GX output (tecfit.py). Rules not yet measured are marked TODO.

A data register is 36 bits: a 32-bit two's-complement mantissa M and a 4-bit exponent E,
the value M * 2**-24 * 256**(E - 8) (US5038309: "Modulo 256 with multiple tap points").
Software sees it through VDC's type:
    4 INTRNL0   M
    5 INTRNL1   M[31:4] and E in bits 3:0
"""

M32 = 0xFFFFFFFF

def s32(v):
    v &= M32
    return v - (1 << 32) if v & 0x80000000 else v

def ewrap(e):
    """an exponent out of 0..15 wraps as the GX's does: bits 2:0 kept, bit 3 = e[3] ^ e[4]"""
    return (e & 7) | (((e >> 3) ^ (e >> 4)) & 1) << 3

def fits(x): return -2**31 <= x < 2**31

def product(am, ae, bm, be):
    """the multiplier's output (M, E): the 64-bit product floored at bit 16, or a byte higher at
    a time until it fits in 32 bits; E = EA + EB - 9 (+1 a byte). Not normalised left. (0, None)
    for a zero product"""
    p = s32(am) * s32(bm)
    k, e = 16, ae + be - 9
    if p == 0: return 0, None
    while not fits(p >> k): k += 8; e += 1
    return p >> k, e

def dot(terms, low=False):
    """(M, E, exception) of the sum of products, terms = [(am, ae, bm, be, neg), ...].
    The products go into the accumulator last first. The smaller-exponent operand is shifted
    right to the larger exponent, floored (a product before its identity sign is applied), and
    dropped if 4 bytes or more down; a sum that overflows goes a byte right, floored; after each
    step the accumulator is normalised left a byte at a time. E is the true exponent, possibly
    out of 0..15: the caller wraps it.
    low: VDC held an internal type (4, 5) during the command: each product is then the low 32
    bits of the exact signed product (sign applied first, nothing floored), at EA + EB - 7"""
    acc, ae_, x = 0, None, False
    for am, ae, bm, be, neg in reversed(terms):
        fill = 0                               # the byte the first left shift brings in
        if low:
            p = s32(am) * s32(bm)
            m, e = (s32(-p if neg else p), ae + be - 7) if p else (0, None)
            fill = (p >> 24) & 0xFF            # P[31:24], unnegated (tmul 1399; one case only)
            neg = 0
        else:
            m, e = product(am, ae, bm, be)
        if m == 0:
            if e is None: continue             # an operand 0: the product takes no part
            if not 0 <= e <= 15: x = True; e = ewrap(e)        # floored to 0: still range checked
            if acc != 0 and e > ae_:           # and still aligns the accumulator to its exponent
                d = e - ae_
                acc = 0 if d >= 4 else acc >> 8 * d
                ae_ = e
                while acc != 0 and -2**23 <= acc < 2**23: acc <<= 8; ae_ -= 1
            continue
        if not 0 <= e <= 15: x = True; e = ewrap(e)      # the product's E wraps into 4 bits
        if acc == 0:
            acc, ae_ = (-m if neg else m), e
        else:
            if e > ae_:
                d = e - ae_
                acc = 0 if d >= 4 else acc >> 8 * d
                ae_ = e
            else:
                d = ae_ - e
                m = 0 if d >= 4 else m >> 8 * d
            acc += -m if neg else m
        if not fits(acc): acc >>= 8; ae_ += 1
        while acc != 0 and -2**23 <= acc < 2**23:
            acc = acc << 8 | fill; ae_ -= 1; fill = 0
        if acc != 0 and not 0 <= ae_ <= 15: x = True; ae_ = ewrap(ae_)
    if acc == 0: return 0, 0, x                # TODO: exceptions on a zero sum
    return acc & M32, ae_, x or not 0 <= ae_ <= 15

class FBC:
    """just enough of the FBC for autoload: the vertex registers, X0..Y3, MISC's index and the
    raster offset (gxmodel.py's rules; the RTL's FBC is the full one)"""
    FILL = {0: 4, 1: 3, 2: 2, 3: 1, 4: 2}

    def __init__(self):
        self.X, self.Y = [0] * 4, [0] * 4
        self.ix, self.ox, self.oy = 0, 0, 0

    def write(self, off, v):
        if off == 0x4:
            if (v >> 6) & 1: self.ix = (v >> 4) & 3
        elif off == 0xc0: self.ox = s16(v)
        elif off == 0xc4: self.oy = s16(v)
        elif 0x80 <= off <= 0xbc and (off & 8) == 0:
            (self.Y if off & 4 else self.X)[(off - 0x80) >> 4] = v & M32
        elif 0x800 <= off < 0x940 and (off & 0xf) in (0, 4, 0x10, 0x14):
            typ, isy, rel = (off - 0x800) >> 6, (off >> 2) & 1, (off >> 4) & 1
            arr = self.Y if isy else self.X
            val = (arr[(self.ix - 1) % 4] + s32(v)) if rel else (s32(v) + (self.oy if isy else self.ox))
            for j in range(self.FILL[typ]): arr[(self.ix + j) % 4] = val & M32
            if typ == 4 or not isy: self.ix = (self.ix + 1) % 4

    def read(self, off):
        if 0x80 <= off <= 0xbc and (off & 8) == 0:
            return (self.Y if off & 4 else self.X)[(off - 0x80) >> 4]
        if off == 0x4: return self.ix << 4          # the index only (the RTL has the rest)
        return None

def s16(v):
    v &= 0xFFFF
    return v - (1 << 16) if v & 0x8000 else v

class TEC:
    def __init__(self):
        self.fbc = FBC()
        self.m = [0] * 64          # mantissas, as unsigned 32-bit
        self.e = [0] * 64          # exponents 0..15
        self.mv = 0
        self.vdc = 0
        self.clip = 0
        self.cmd = 0
        self.status = None         # FBC STATUS: not modelled here

    # ---- the register file's two raw views
    def raw0(self, r): return self.m[r]
    def raw1(self, r): return (self.m[r] & ~0xF & M32) | self.e[r]

    def wraw0(self, r, v):         # INTRNL0 writes M[17:0] only (tdata: halves written apart)
        self.m[r] = (self.m[r] & 0xFFFC0000) | (v & 0x3FFFF)

    def wraw1(self, r, v):         # INTRNL1 writes M[31:18] and E: the two 18-bit halves
        self.m[r] = (self.m[r] & 0x3FFFF) | (v & 0xFFFC0000)
        self.e[r] = v & 0xF

    # ---- conversions in: normalised by whole bytes
    @staticmethod
    def norm(m, e):
        """shift M left a byte at a time, E down by one each, while M[31:23] are all equal"""
        m &= M32
        while e > 0 and ((m >> 23) == 0 or (m >> 23) == 0x1FF):
            m = (m << 8) & M32; e -= 1
        return m, e

    def from_type(self, r, t, v):
        if t == 0: self.m[r], self.e[r] = self.norm(v, 11)     # integer: the value at E = 11
        elif t == 1: self.m[r], self.e[r] = self.norm(v, 9)    # 16.16: at E = 9
        elif t == 2:                                          # float: the 24-bit significand
            s, x, f = v >> 31, (v >> 23) & 0xFF, v & 0x7FFFFF # (hidden 1 always: no zero, no
            k = x - 62                                        # denormal, inf or NaN) shifted
            e, sh = k >> 3, k & 7                             # up 0..7 bits; E wraps, bit 3
            e4 = ewrap(e)                                     # being e[3] ^ e[4]; no renorm
            m = ((1 << 23) | f) << sh
            self.m[r], self.e[r] = (-m if s else m) & M32, e4
            if v & 0x7FFFFFFF == 0: self.m[r], self.e[r] = 0, 0   # +0 and -0: the only special
            elif not 0 <= e <= 15: self.exc()                 # out of E's range: an exception
        else: self.m[r], self.e[r] = v & M32, 0             # types 3, 6, 7: M = v, E = 0

    # ---- conversions out
    def exc(self):
        self.clip |= 0x80000000

    def shout(self, r, target):
        """integer (target 11) or 16.16 (target 9): M shifted right 8 x (target - E) bytes,
        arithmetically; nothing left below; above, the shift wraps mod 4 and it is an exception"""
        e, m = self.e[r], s32(self.m[r])
        d = target - e
        if d >= 4: return 0
        if d < 0: self.exc()
        return (m >> (8 * (d & 3))) & M32

    def to_int(self, r): return self.shout(r, 11)
    def to_fix(self, r): return self.shout(r, 9)

    def to_flt(self, r):
        """the magnitude's leading bit looked for in bits 31..23 only (bit 23 if none there: an
        unnormalised M reads wrong, as on the GX); the bits below it truncated"""
        e, m = self.e[r], s32(self.m[r])
        if m == 0: return (8 * e + 128 * (e >> 3)) << 23 & 0x7F800000   # M = 0: no fraction
        s = 0x80000000 if m < 0 else 0
        a = -m if m < 0 else m
        p = 23
        for b in range(31, 22, -1):
            if a >> b & 1: p = b; break
        x = p + 8 * e + 39
        f = (a >> (p - 23)) & 0x7FFFFF
        return s | x << 23 | f

    # ---- the bus
    def write(self, off, v):
        if off == 0x1000: self.mv = v & 0xF73F
        elif off == 0x1004: self.clip = v          # TODO: what is kept, computed bits
        elif off == 0x1008: self.vdc = v & 0xF13F
        elif 0x1010 <= off < 0x1020:
            self.cmd = v
            self.command((off - 0x1010) >> 2, v)
        elif 0x1100 <= off < 0x1200:
            r = (off - 0x1100) >> 2
            t = self.vdc >> 13
            if t == 4: self.wraw0(r, v)
            elif t == 5: self.wraw1(r, v)
            else: self.from_type(r, t, v)
        elif 0x1800 <= off < 0x1E00:              # vertex registers: kind 0 int, 1 fixed, 2 float
            kind, c = (off - 0x1800) >> 9, (off >> 2) & 3
            self.from_type(c, kind, v)            # coordinate c into DATA0c, by the register's kind
            if c == 2: self.mv |= 0x1000          # the point has a z
            if c == 3: self.mv |= 0x2000          # the point has a w
            if c == 0: self.vertex(off)
        elif off == 0x0010: self.status = None
        elif off < 0x1000: self.fbc.write(off, v)

    def read(self, off):
        if off == 0x1000: return self.mv
        if off == 0x1004: return (self.clip & 0x81FFFFFF) | self.clipres() << 28
        if off == 0x0010: return 0x00018911 | (0x40000000 if self.clip >> 31 else 0)
        if off < 0x1000: return self.fbc.read(off)
        if off == 0x1008: return self.vdc
        if 0x1010 <= off < 0x1020: return self.cmd
        if 0x1100 <= off < 0x1200:
            r = (off - 0x1100) >> 2
            t = self.vdc >> 13
            if t == 4: return self.raw0(r)
            if t == 5: return self.raw1(r)
            if t == 0: return self.to_int(r)
            if t == 1: return self.to_fix(r)
            if t == 2: return self.to_flt(r)
            return self.raw0(r)                   # types 3, 6, 7 read M, as INTRNL0
        return None

    def command(self, k, c):
        """COMMANDk+1: C (1 x n) = A (1 x m) . I . B (m x n); A's and C's elements k+1 apart"""
        m, n = (c >> 30) + 1, ((c >> 28) & 3) + 1
        ap, bp, cp = (c >> 16) & 63, (c >> 8) & 63, c & 63
        st = k + 1
        res = []
        for j in range(n):
            terms = []
            for i in range(m):
                a, b = (ap + i * st) & 63, (bp + j * m + i) & 63
                terms.append((self.m[a], self.e[a], self.m[b], self.e[b], (c >> (27 - i)) & 1))
            rm, re, x = dot(terms, (self.vdc >> 13) in (4, 5))
            if x: self.exc()
            res.append(((cp + j * st) & 63, rm, ewrap(re)))
        # TODO: C written over A or B: the GX's columns are not simply read all, then written
        # (7 of tdot's 1500 differ: 541 634 929 1071 1164 1377 1485, a later column's C seen
        # by an earlier column's last products); snapshot semantics are right for the rest
        for r, rm, re in res:
            self.m[r], self.e[r] = rm, re

    ONE = (0x01000000, 8)          # 1.0

    def vertex(self, off):
        """X written: the point (DATA00..03) through MV into DATA04..07"""
        mv = self.mv
        rel = (off >> 4) & 1
        rows = 4 if mv & 0x400 else 3
        cols = ((mv >> 8) & 3) + 1
        mp = mv & 63
        x, y = (self.m[0], self.e[0]), (self.m[1], self.e[1])
        z = (self.m[2], self.e[2]) if mv & 0x1000 else (0, 0)
        w = (self.m[3], self.e[3]) if mv & 0x2000 else self.ONE
        vin = [x, y, z, w] if rows == 4 else [x, y, w]
        low = (self.vdc >> 13) in (4, 5)
        res = []
        for c in range(cols):
            terms = []
            for r in range(rows):
                k = (mp + c * rows + r) & 63
                mm = (self.m[k], self.e[k])
                if rel and r == rows - 1: mm = (self.m[4 + c], self.e[4 + c])
                terms.append((mm[0], mm[1], vin[r][0], vin[r][1], 0))
            rm, re, xx = dot(terms, low)
            if xx: self.exc()
            res.append((4 + c, rm, ewrap(re)))
        for r, rm, re in res:
            self.m[r], self.e[r] = rm, re
        if self.clip & 0x01000000:
            wv = (self.m[7], self.e[7]) if cols == 4 else w
            self.clipcheck(cols, wv)
        dv = self.mv & 0x8000
        if self.vdc & 0x1000 or dv:               # VDC: x A + B, y C + D, z E + F (k = 1)
            vp = self.vdc & 63
            if dv: r = self.recip(self.m[7], self.e[7])
            res = []
            k = self.vdc & 0x100
            for c in range(3 if k or dv else 2):
                a, b = (vp + 2 * c) & 63, (vp + 2 * c + 1) & 63
                if dv:                            # (x A) / w + B: the scale, then the divide
                    qm, qe, xx = dot([(self.m[a], self.e[a], self.m[4 + c], self.e[4 + c], 0)], low)
                    if c == 2 and not k:          # 2D: z's scale E z' is still made and left in
                        res.append((10, qm, ewrap(qe)))     # DATA10, unflagged (tmv: 8 tests)
                        continue
                    if xx: self.exc()
                    terms = [(qm, ewrap(qe), r[0], r[1], 0), (self.m[b], self.e[b]) + self.ONE + (0,)]
                else:
                    terms = [(self.m[a], self.e[a], self.m[4 + c], self.e[4 + c], 0),
                             (self.m[b], self.e[b]) + self.ONE + (0,)]
                rm, re, xx = dot(terms, low)
                if xx: self.exc()
                res.append((8 + c, rm, ewrap(re)))
            for r, rm, re in res:
                self.m[r], self.e[r] = rm, re
        if self.mv & 0x4000:                      # autoload: z (j >= 2), y (j >= 1), then x
            self.autoload(off, cols)
        self.mv &= ~0x3000                        # the size is cleared by X

    def autoload(self, off, cols):
        """the outputs as integers (floored) into the FBC's ABS register of the same primitive:
        MV's DATA04/05, or with VDC or the divide on VDC's DATA08/09 (tecdiv). z (j >= 2, or
        k = 1) has no FBC register to show in: not modelled"""
        prim = ((off - 0x1800) >> 6) & 7
        base = 0x800 + 0x40 * prim                 # always ABS: a REL point is already resolved
        src = 8 if self.vdc & 0x1000 or self.mv & 0x8000 else 4
        for c in ((1, 0) if cols >= 2 or src == 8 else (0,)):
            self.fbc.write(base + 4 * c, self.shout(src + c, 11))

    @staticmethod
    def val(m, e):
        from fractions import Fraction as F
        return F(s32(m)) * F(2) ** (8 * (e - 8) - 24)

    def clipcheck(self, cols, w):
        """the point (DATA04..06) against the pyramid: the manual's comparisons, TODO: fit"""
        wv = self.val(*w)
        cl = self.clip
        for c, sh in ((0, 0), (1, 8), (2, 16)):
            if c >= cols: continue
            v = self.val(self.m[4 + c], self.e[4 + c])
            lo = 0 if c == 2 else -wv
            en_lo, en_hi = (cl >> (sh + 1)) & 1, cl >> sh & 1
            if wv >= 0:
                lt = v < lo and en_lo
                gt = v > wv and en_hi
            else:
                lt = v <= lo or not en_lo
                gt = v >= wv or not en_hi
            cl &= ~(0xC << sh)
            cl |= (lt << 3 | gt << 2) << sh
            acc = (8 if lt and gt else 4 if lt else 1 if gt else 2) << (sh + 4)
            cl |= acc
        self.clip = cl

    def recip(self, m, e):
        """1/w for the divide (tecdiv, tecrcp: 498 positive w bit-exact). Goldschmidt division,
        three steps, in the TEC's own arithmetic: with w = d 2^x, d in [1, 2) and i its two bits
        after the leading one, the seed is n = (7 - i)/8 2^-x; then D = w n, and three times
        F = 2 - D, N = N F, D = D F. The result is N: about 24 bits good (1.0 gives 0x00FFFFFF/8,
        1/3 0x55555555/7). TODO: w < 0 (tecdiv: neither -w nor ~w through the same steps fits all
        five samples), w = 0, and exceptions from the steps"""
        v = s32(m)
        if v == 0: self.exc(); return 0, 0          # TODO: measured r = 0, the flags not yet
        if v < 0:                                   # TODO: the sign: ~m through the steps, negated,
            m = ~m & M32; v = s32(m)                # fits 2 of the 5 samples
            n = self._goldschmidt(m, e)
            return (-s32(n[0])) & M32, n[1]
        return self._goldschmidt(m, e)

    def _goldschmidt(self, m, e):
        if m == 0: return 0, 0                      # TODO: measured as r = 0 (w = 0)
        L = m.bit_length() - 1                      # the leading one: 23..30 for a normalised w
        i = ((m << 2) >> L) & 3
        p, adj = 45 - L, 0                          # (7 - i) at bit p, normalised (bits 23..30)
        while p > 28: p -= 8; adj += 1              # TODO: an unnormalised w (L < 23) unmeasured
        while p < 21: p += 8; adj -= 1
        n = ((7 - i) << p, ewrap(16 - e + adj))
        TWO, ONE = (0x02000000, 8), self.ONE
        def D(terms):
            rm, re, xx = dot(terms)
            if xx: self.exc()
            return rm & M32, ewrap(re)
        d = D([(m, e, n[0], n[1], 0)])
        for _ in range(3):
            f = D([(TWO[0], TWO[1], ONE[0], ONE[1], 0), (d[0], d[1], ONE[0], ONE[1], 1)])
            n = D([(n[0], n[1], f[0], f[1], 0)])
            d = D([(d[0], d[1], f[0], f[1], 0)])
        return n

    def clipres(self):
        """CLIPCHECK 30:28 from the accumulated bits (backside, lt, inside, gt per axis at 23:20,
        15:12, 7:4): HIDDEN (4) if an axis saw only LT or only GT; else VISIBLE (1) if at most
        one of the four was seen over all three axes together; else INTERSECT (2). (tclip: 600
        of 600 written values)"""
        a = [(self.clip >> sh) & 15 for sh in (20, 12, 4)]
        if any(x in (4, 1) for x in a): return 4
        o = a[0] | a[1] | a[2]
        return 1 if o & (o - 1) == 0 else 2

    def draw(self, kind):
        pass
