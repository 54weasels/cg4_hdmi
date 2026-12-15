"""tecfit.py - the TEC suites' tests, paired with a real GX's raw answers, replayed on tecmodel.

    python3 tecfit.py SUITE [N]        replay the suite on the model, report every read that differs
    python3 tecfit.py SUITE -t IDX     one test: its ops, the GX's value and the model's for each read

The GX's answers are in ../../../sim/cg6/golden/tec/gx_raw_SUITE.txt (cg6vec raw, fetched by
tecrun.sh). The tests themselves come from `cg6vec gen SUITE 1` on the Mac.
"""
import subprocess, sys
from collections import Counter, defaultdict
from paths import GOLDEN, CG6VEC
import tecmodel

def gen(suite, seed=1):
    """test index -> list of ops: ('W', off, val) ('R', off, mask) ('G', mask) ('I',) ..."""
    out = subprocess.run([CG6VEC, 'gen', suite, str(seed)], capture_output=True, text=True,
                         check=True).stdout
    tests, cur = {}, None
    for l in out.split('\n'):
        t = l.split()
        if not t or t[0] == '#': continue
        if t[0] == 'T': cur = tests.setdefault(int(t[1]), []); continue
        if t[0] == 'W': cur.append(('W', int(t[1], 16), int(t[2], 16)))
        elif t[0] == 'R': cur.append(('R', int(t[1], 16), int(t[2], 16)))
        elif t[0] in 'GL': cur.append((t[0], int(t[1], 16)))
        elif t[0] == 'I': cur.append(('I',))
        else: cur.append((t[0],) + tuple(t[1:]))
    return tests

def raw(suite, path=None):
    """test index -> list of (off, value) as the card read them, and the CRCs"""
    path = path or f'{GOLDEN}/tec/gx_raw_{suite}.txt'
    vals, crcs, cur = {}, {}, None
    for l in open(path):
        t = l.split()
        if not t or t[0] == '#': continue
        if t[0] == 'T': cur = int(t[1]); vals[cur] = []
        elif t[0] == 'V': vals[cur].append((int(t[1], 16), int(t[2], 16)))
        elif t[0] == 'Q': vals[cur].append((int(t[1], 16), None))
        elif t[0] == 'E': crcs[cur] = t[1] if len(t) > 1 else None
    return vals, crcs

def pair(ops, vals):
    """the ops with each R (and recorded G/L) given the card's value: ('R', off, mask, got)"""
    out, k = [], 0
    for o in ops:
        if o[0] == 'R' or (o[0] in 'GL' and o[1]):
            off, v = vals[k]; k += 1
            out.append(o + (v,))
        else: out.append(o)
    assert k == len(vals), (k, len(vals))
    return out

def replay(test, tec=None, trace=False):
    """run one paired test on the model; yield (op index, off, mask, gx, model) for each read"""
    tec = tec or tecmodel.TEC()
    for n, o in enumerate(test):
        if o[0] == 'W': tec.write(o[1], o[2])
        elif o[0] == 'R':
            t = tec.vdc >> 13
            m = tec.read(o[1])
            if o[1] == 0x4:                    # MISC: the model has the index only (the RTL the rest)
                yield n, o[1], 0x30, o[3] & 0x30, (m & 0x30) if m is not None else None, t
                continue
            yield n, o[1], o[2], o[3], (m & o[2]) if m is not None else None, t
        elif o[0] in 'GL':
            tec.draw(o[0])

def label(off, tec_vdc):
    if 0x1100 <= off < 0x1200:
        return f'DATA{(off - 0x1100) // 4:02d}/t{tec_vdc >> 13}'
    return {0x1000: 'MV', 0x1004: 'CLIP', 0x1008: 'VDC', 0x0010: 'STATUS', 0x0004: 'MISC',
            0x1010: 'CMD1', 0x1014: 'CMD2', 0x1018: 'CMD3', 0x101c: 'CMD4'}.get(off, f'{off:04x}')

def main():
    # --chain: one model through all the tests, as the GX ran them (one process, in order):
    # what a test leaves in registers it does not set is the next one's starting state
    chain = '--chain' in sys.argv
    if chain: sys.argv.remove('--chain')
    suite = sys.argv[1]
    ops = gen(suite)
    vals, _ = raw(suite)
    if len(sys.argv) > 3 and sys.argv[2] == '-t':
        i = int(sys.argv[3])
        t = pair(ops[i], vals[i])
        tec = tecmodel.TEC()
        res = {n: (gx, mo) for n, off, m, gx, mo, vt in replay(t, tec)}
        tec = tecmodel.TEC()
        for n, o in enumerate(t):
            if o[0] == 'W':
                print(f'  W {label(o[1], tec.vdc):14s} {o[2]:08x}'); tec.write(o[1], o[2])
            elif o[0] == 'R':
                gx, mo = res[n]
                print(f'  R {label(o[1], tec.vdc):14s} gx {gx:08x}  model {mo if mo is None else format(mo, "08x")}'
                      f'{"" if gx == mo else "   <<<"}')
                tec.read(o[1])
            else: print('  ', *o)
        return
    n = int(sys.argv[2]) if len(sys.argv) > 2 else len(vals)
    bad = Counter(); total = Counter(); ex = defaultdict(list); badtests = set()
    tec = tecmodel.TEC()
    for i in sorted(vals)[:n]:
        t = pair(ops[i], vals[i])
        if not chain: tec = tecmodel.TEC()
        for k, off, m, gx, mo, vt in replay(t, tec):
            key = label(off, 0) if not 0x1100 <= off < 0x1200 else f'DATA/t{vt}'
            total[key] += 1
            if gx != mo:
                bad[key] += 1; badtests.add(i)
                if len(ex[key]) < 6: ex[key].append(i)
    print(f'{suite}: {len(badtests)} of {min(n, len(vals))} tests differ')
    for k in sorted(total):
        print(f'  {k:8s} {total[k] - bad[k]:6d} of {total[k]:6d} reads agree   e.g. {ex[k]}')

if __name__ == '__main__':
    main()
