"""tmview.py - tmul tests as (A, B, sign, type, C, exception): A and B as the model holds them."""
from tecfit import gen, raw, pair
import tecmodel
from tecmodel import s32
def records():
    ops = gen('tmul'); vals, _ = raw('tmul')
    out = []
    for i in sorted(vals):
        t = pair(ops[i], vals[i]); tec = tecmodel.TEC()
        rec = {}
        reads = []
        for o in t:
            if o[0] == 'W':
                if o[1] == 0x1010:
                    c = o[2]; a, b, cc = (c >> 16) & 63, (c >> 8) & 63, c & 63
                    rec = dict(i=i, a=(tec.m[a], tec.e[a]), b=(tec.m[b], tec.e[b]), neg=(c >> 27) & 1,
                               vt=tec.vdc >> 13, regs=(a, b, cc))
                tec.write(o[1], o[2])
            elif o[0] == 'R': reads.append(o[3])
        rec['c'] = (reads[0], reads[1] & 15)
        rec['cm'] = reads[0]
        rec['exc'] = reads[2] >> 31
        out.append(rec)
    return out
def val(m, e): return s32(m) * 2.0 ** (8 * e - 88)
if __name__ == '__main__':
    import sys
    for r in records()[:int(sys.argv[1]) if len(sys.argv) > 1 else 30]:
        (am, ae), (bm, be), (cm, ce) = r['a'], r['b'], r['c']
        exact = val(am, ae) * val(bm, be) * (-1 if r['neg'] else 1)
        print(f"{r['i']:4d} A {am:08x} {ae:2d}  B {bm:08x} {be:2d}  {'-' if r['neg'] else '+'} t{r['vt']}  "
              f"C {cm:08x} {ce:2d}  exc {r['exc']}  C/exact {val(cm, ce) / exact if exact else float('nan'):.9f}")
