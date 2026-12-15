"""tdot: model vs GX per C element, with the products, for the tests that differ"""
import sys
from tecfit import gen, raw, pair, replay
from tdview2 import records
from tecmodel import product, dot, s32, ewrap
import tecmodel
R = {r['i']: r for r in records()}
ops = gen('tdot'); vals, _ = raw('tdot')
only = [int(a) for a in sys.argv[1:]]
for i in sorted(vals):
    if only and i not in only: continue
    t = pair(ops[i], vals[i])
    bad = [x for x in replay(t) if x[3] != x[4]]
    if not bad: continue
    r = R[i]
    print(f"t{i} COMMAND{r['k']+1} m{r['m']} n{r['n']} sg{r['sg'][:r['m']]} a{r['ap']} b{r['bp']} c{r['cp']} vt{r['vt']} gx exc {r['exc']}")
    for j in range(r['n']):
        terms = [(*r['A'][q], *r['B'][j][q], r['sg'][q]) for q in range(r['m'])]
        mm, me, x = dot(terms)
        gm, ge = r['C'][j]
        flag = '' if (mm, ewrap(me)) == (gm, ge) else '   <<'
        print(f"   C{j} gx {gm:08x}/{ge:2d}  model {mm:08x}/{me:3d}{' x' if x else '  '}{flag}")
        if flag or len(only):
            for q in range(r['m'] - 1, -1, -1):
                am, ae, bm, be, ng = terms[q]
                pm, pe = product(am, ae, bm, be)
                print(f"        {'-' if ng else '+'} {am:08x}/{ae:2d} x {bm:08x}/{be:2d} -> {pm & 0xffffffff:08x}/{pe}")
