"""tdot tests as records: the command, A, B (as the model holds them), C as the GX left it."""
from tecfit import gen, raw, pair
import tecmodel
def records():
    ops = gen('tdot'); vals, _ = raw('tdot')
    out = []
    for i in sorted(vals):
        t = pair(ops[i], vals[i]); tec = tecmodel.TEC(); reads = []
        for o in t:
            if o[0] == 'W':
                if 0x1010 <= o[1] < 0x1020:
                    k = (o[1] - 0x1010) >> 2; st = k + 1; c = o[2]
                    m, n = (c >> 30) + 1, ((c >> 28) & 3) + 1
                    ap, bp, cp = (c >> 16) & 63, (c >> 8) & 63, c & 63
                    sg = [(c >> (27 - j)) & 1 for j in range(4)]
                    A = [(tec.m[ap + j * st], tec.e[ap + j * st]) for j in range(m)]
                    B = [[(tec.m[bp + j * m + r], tec.e[bp + j * m + r]) for r in range(m)] for j in range(n)]
                    rec = dict(i=i, k=k, m=m, n=n, sg=sg, A=A, B=B, vt=tec.vdc >> 13,
                               ap=ap, bp=bp, cp=cp, st=st)
                    continue
                tec.write(o[1], o[2])
            elif o[0] == 'R': reads.append(o[3])
        rec['C'] = [(reads[2 * j], reads[2 * j + 1] & 15) for j in range(rec['n'])]
        rec['exc'] = reads[2 * rec['n']] >> 31
        out.append(rec)
    return out
