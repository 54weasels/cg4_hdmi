#!/usr/bin/env python3
"""ioreplay.py NAME: replay an io probe set's GX output (golden/io/gx_NAME.txt) on tecmodel, probe
by probe, one model throughout (one io run). Prints the reads that differ.
Also a module: probes(NAME) -> [(label, [ops])], ops as tecfit's ('W', off, v) / ('R', off, mask, gx)."""
import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tecmodel
from tecfit import label
H = os.path.dirname(os.path.abspath(__file__))
IO = H + '/../io/'
GOLD = H + '/../../../sim/cg6/golden/io/'

def probes(name):
    lines = [l.split() for l in open(IO + name + '.txt') if l.split()]
    labs = [l.rstrip('\n') for l in open(IO + name + '.labels')] if os.path.exists(IO + name + '.labels') else []
    out = [l.split() for l in open(GOLD + 'gx_' + name + '.txt') if l[:2] in ('w ', 'r ')]
    k, res = 0, []
    for n, tok in enumerate(lines):
        ops, i = [], 0
        while i < len(tok):
            o = tok[i]
            if o == 'w':
                g = out[k]; k += 1
                assert g[0] == 'w' and int(g[1], 16) == int(tok[i + 1], 16), (n, g, tok[i:i + 3])
                ops.append(('W', int(tok[i + 1], 16), int(tok[i + 2], 16))); i += 3
            elif o == 'r':
                g = out[k]; k += 1
                assert g[0] == 'r' and int(g[1], 16) == int(tok[i + 1], 16), (n, g, tok[i:i + 2])
                ops.append(('R', int(tok[i + 1], 16), 0xFFFFFFFF, int(g[2], 16))); i += 2
            else: raise ValueError(o)
        res.append((labs[n] if n < len(labs) else str(n), ops))
    return res

def run(name, tec=None, quiet=False):
    tec = tec or tecmodel.TEC(); nbad = 0
    for n, (lab, ops) in enumerate(probes(name)):
        bad = []
        for o in ops:
            if o[0] == 'W': tec.write(o[1], o[2]); continue
            v = tec.vdc
            m = tec.read(o[1])
            if o[1] == 0x4: mask = 0x30
            elif o[1] == 0x10: mask = 0x40000000
            else: mask = o[2]
            if m is None or (m & mask) != (o[3] & mask):
                bad.append(f'{label(o[1], v)} gx {o[3]:08x} model {m if m is None else format(m, "08x")}')
        if bad:
            nbad += 1
            if not quiet: print(f'{n:3d} {lab}\n     ' + '\n     '.join(bad))
    print(f'{name}: {nbad} probes differ')

if __name__ == '__main__':
    run(sys.argv[1])
