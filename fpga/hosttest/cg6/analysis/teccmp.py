"""teccmp.py - the RTL's TEC against the GX and against tecmodel, read by read.

    cd fpga/sim && make vec SUITE=tmv N=1500         the RTL's answers: vec/raw_tmv.txt
    python3 teccmp.py tmv [RAW]                      compare (RAW: another raw file)
    python3 teccmp.py tmv -v                         also list every differing read
    ../iocheck.sh tecdiv; python3 teccmp.py --io tecdiv     an io probe set

The GX's answers are golden/tec/gx_raw_SUITE.txt; tecmodel is replayed through the suite in one
chain, as the GX ran it. A read where the RTL and the model agree but the GX differs is one of the
model's known gaps; a read where the RTL and the model differ is an RTL bug.
"""
import sys
from collections import Counter
from paths import VEC
import tecfit, tecmodel

def io(name, path, verbose):
    """an io probe set (../iocheck.sh NAME writes the RTL's vec/io_NAME.raw): the same three ways"""
    import ioreplay
    rtl, cur = [], None
    for l in open(path):
        t = l.split()
        if t and t[0] == 'T': cur = []; rtl.append(cur)
        elif t and t[0] in 'VQ': cur.append(int(t[2], 16) if t[0] == 'V' else None)
    tec = tecmodel.TEC()
    n_gx, n_mo, bad_gx, bad_mo = 0, 0, [], []
    for n, (lab, ops) in enumerate(ioreplay.probes(name)):
        vals = iter(rtl[n])
        g_bad = m_bad = False
        for o in ops:
            if o[0] == 'W': tec.write(o[1], o[2]); continue
            v = tec.vdc
            mo = tec.read(o[1])
            r = next(vals)
            mask = {0x4: 0x30, 0x10: 0x40000000}.get(o[1], 0xFFFFFFFF)
            if r is None or (r & mask) != (o[3] & mask): g_bad = True
            if mo is not None and (r is None or (r & mask) != (mo & mask)):
                m_bad = True
                if verbose:
                    print(f'  {n} {lab}: {tecfit.label(o[1], v)} rtl {r:08x} model {mo:08x} gx {o[3]:08x}')
        if g_bad: bad_gx.append(n)
        if m_bad: bad_mo.append(n)
    print(f'{name}: {len(rtl)} probes; against the GX {len(bad_gx)} differ; against the model {len(bad_mo)}')
    if bad_mo: print('  RTL != model in probes', bad_mo[:20])
    only = sorted(set(bad_gx) - set(bad_mo))
    print(f'  GX differs where the RTL matches the model: {len(only)} probes', only[:12])

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('-')]
    verbose = '-v' in sys.argv
    if '--io' in sys.argv:
        return io(args[0], args[1] if len(args) > 1 else f'{VEC}/io_{args[0]}.raw', verbose)
    suite = args[0]
    path = args[1] if len(args) > 1 else f'{VEC}/raw_{suite}.txt'
    ops = tecfit.gen(suite)
    gx, _ = tecfit.raw(suite)
    rtl, _ = tecfit.raw(suite, path)
    tec = tecmodel.TEC()
    n_gx = n_mo = 0
    vs_gx, vs_mo, kinds = set(), set(), Counter()
    for i in sorted(rtl):
        if i not in gx: continue
        t = tecfit.pair(ops[i], gx[i])
        mine = [v for off, v in rtl[i]]
        model = {}
        for k, off, m, g, mo, vt in tecfit.replay(t, tec):
            model[k] = (off, m, g, mo, vt)
        reads = [k for k, o in enumerate(t) if o[0] == 'R' or (o[0] in 'GL' and o[1])]
        assert len(reads) == len(mine), (i, len(reads), len(mine))
        for k, r in zip(reads, mine):
            off = t[k][1]
            g = t[k][-1]
            m = t[k][2] if t[k][0] == 'R' else t[k][1]
            # MISC: the index only; STATUS: the TEC's exception only (the rest is draw history)
            mask = {0x4: 0x30, 0x10: 0x40000000}.get(off, 0xFFFFFFFF)
            a, b = (r & mask) if r is not None else None, (g & mask) if g is not None else None
            mo = model[k][3] if k in model else None
            mo = mo & mask if mo is not None else None
            lab = tecfit.label(off, (model[k][4] << 13) if k in model else 0)
            if a != b:
                n_gx += 1; vs_gx.add(i)
            if mo is not None and a != mo:
                n_mo += 1; vs_mo.add(i); kinds[lab.split('/')[0][:4]] += 1
                if verbose:
                    print(f'  test {i} op {k} {lab}: rtl {a:08x} model {mo:08x} gx {b:08x}')
    print(f'{suite}: {len(rtl)} tests; against the GX {len(vs_gx)} tests differ ({n_gx} reads);'
          f' against the model {len(vs_mo)} ({n_mo} reads)')
    if vs_mo:
        print('  RTL != model in tests', sorted(vs_mo)[:20], dict(kinds))
    only = sorted(vs_gx - vs_mo)
    print(f'  GX differs where the RTL matches the model: {len(only)} tests', only[:12])

if __name__ == '__main__':
    main()
