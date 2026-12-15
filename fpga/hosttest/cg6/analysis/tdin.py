import sys
from collections import Counter
from tdview import records
import tecmodel
kinds = Counter(); bad = Counter(); ex = {}
for i, w, r in records():
    # the raw value as the GX holds it after the writes: first t4/t5 pair read
    rr = [v for k, v in r if k in ('t4', 't5')][:2]
    m = tecmodel.TEC()
    for t, off, v in w: 
        if off >= 0x1800: continue
        m.write(0x1008, t << 13); m.write(off, v)
    if any(off >= 0x1800 for t, off, v in w): kind = 'vtx'
    elif len(w) == 1: kind = f't{w[0][0]}'
    else: kind = 'raw' + ''.join(str(t) for t, o, v in w)
    reg = (w[-1][1] - 0x1100) // 4 if w[-1][1] < 0x1800 else None
    kinds[kind] += 1
    if reg is None: continue
    got = [m.raw0(reg), m.raw1(reg)]
    if got != rr:
        bad[kind] += 1
        ex.setdefault(kind, []).append((i, w[-1][2], rr, got))
for k in sorted(kinds): print(k, kinds[k], 'bad', bad[k])
want = sys.argv[1] if len(sys.argv) > 1 else 't2'
for i, v, rr, got in ex.get(want, [])[:40]:
    print(f'{i:5d} wrote {v:08x}  gx {rr[0]:08x} {rr[1]:08x}   model {got[0]:08x} {got[1]:08x}')
