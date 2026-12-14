#!/usr/bin/env python3
"""iocmp.py - run cg6vec io probe files in simulation too, and compare with the GX.

  iocmp.py vec IN.txt OUT.vec              one test per line of IN.txt
  iocmp.py cmp IN.txt GX.out SIM.raw [LABELS]
  iocmp.py wrap IN.txt OUT.txt             the same ops in lines of at most 120 characters, for
                                           sunterm.py upload (it refuses lines over 200)

MISC bit 19 (the vblank latch) depends on timing, so cmp ignores it.
"""
import sys


def lines_of(path):
    out = []
    for l in open(path):
        l = l.split('#')[0].split()
        if l: out.append(l)
    return out


def ops_of(tok):
    """[(op, args)]"""
    ops, i = [], 0
    while i < len(tok):
        o = tok[i]
        n = {'w': 2, 'r': 1, 'i': 0, 'g': 0, 'l': 0, 'f': 5, 'd': 5}[o]
        ops.append((o, tok[i + 1:i + 1 + n])); i += 1 + n
    return ops


def vec(src, out):
    with open(out, 'w') as f:
        f.write('# iocmp.py\n')
        for k, tok in enumerate(lines_of(src)):
            f.write(f'T {k}\n')
            for o, a in ops_of(tok):
                if o == 'w': f.write(f'W {int(a[0], 16):04x} {int(a[1], 16):08x}\n')
                elif o == 'r': f.write(f'R {int(a[0], 16):04x} ffffffff\n')
                elif o == 'i': f.write('I\n')
                elif o in 'gl': f.write(f'{o.upper()} ffffffff\n')
                elif o == 'f': f.write('C {} {} {} {} {:02x}\n'.format(*a[:4], int(a[4], 16)))
                elif o == 'd': f.write('D {} {} {} {} 00\n'.format(*a[:4]))
            f.write('E\n')


def runs(rows, x0, y0, bg):
    out = []
    for dy, row in enumerate(rows):
        px = [int(row[i:i + 2], 16) for i in range(0, len(row), 2)]
        x = 0
        while x < len(px):
            if px[x] == bg: x += 1; continue
            s = x
            while x + 1 < len(px) and px[x + 1] == px[s]: x += 1
            out.append((y0 + dy, x0 + s, x0 + x, px[s])); x += 1
    return out


def parse_gx(src, path):
    """per input line: [('r', off, val) | ('g', val) | ('d', runs)]"""
    L = [l.split() for l in open(path) if l.strip()]
    L = [l for l in L if l[0] in 'wrigldfp' and len(l[0]) == 1]
    j, res = 0, []
    for tok in lines_of(src):
        got = []
        for o, a in ops_of(tok):
            if o == 'd':
                rr = []
                while L[j][0] == 'p':
                    rr.append((int(L[j][1]), int(L[j][2]), int(L[j][3]), int(L[j][4], 16))); j += 1
                assert L[j][0] == 'd', L[j]
                got.append(('d', rr)); j += 1
                continue
            l = L[j]; j += 1
            assert l[0] == o, (o, l)
            if o == 'r': got.append(('r', int(l[1], 16), int(l[2], 16)))
            elif o in 'gl': got.append((o, int(l[1], 16)))
            elif o == 'i' and len(l) > 2: got.append(('i', 'timeout'))
        res.append(got)
    return res


def parse_sim(src, path):
    L = open(path).read().split('\n')
    srcl = lines_of(src)
    res, k, i = [], -1, 0
    cur = None
    while i < len(L):
        t = L[i].split()
        i += 1
        if not t: continue
        if t[0] == 'T': cur = []; res.append(cur); k = int(t[1]); opi = iter(ops_of(srcl[k])); continue
        if t[0] == 'V':
            off, val = int(t[1], 16), int(t[2], 16)
            # which op made it: the next r/g/l
            for o, a in opi:
                if o == 'r': cur.append(('r', off, val)); break
                if o in 'gl': cur.append((o, val)); break
        elif t[0] == 'D':
            x, y, w, h = map(int, t[1:5])
            rows = L[i:i + h]; i += h
            for o, a in opi:
                if o == 'd': cur.append(('d', runs(rows, x, y, int(a[4], 16)))); break
                if o in 'rgl': cur.append((o, None))
        elif t[0] == 'Q': cur.append(('timeout', t[1]))
    return res


def fmt(item):
    if item[0] == 'r': return f'r {item[1]:04x} {item[2]:08x}'
    if item[0] in 'gl': return f'{item[0]} {item[1]:08x}' if item[1] is not None else item[0] + ' ?'
    if item[0] == 'd': return f'd {len(item[1])} runs'
    return str(item)


def wrap(src, out):
    tok = [t for l in lines_of(src) for t in l]
    lines, cur = [], ''
    for t in tok:
        if cur and len(cur) + 1 + len(t) > 120: lines.append(cur); cur = t
        else: cur = cur + ' ' + t if cur else t
    if cur: lines.append(cur)
    open(out, 'w').write('\n'.join(lines) + '\n')


def unvblank(res):
    return [[('r', i[1], i[2] & ~0x80000) if i[0] == 'r' and i[1] == 4 else i for i in got] for got in res]


def cmp(src, gxp, simp, labels=None):
    gx, sim = unvblank(parse_gx(src, gxp)), unvblank(parse_sim(src, simp))
    lab = open(labels).read().split('\n') if labels else []
    nd = 0
    for k, (a, b) in enumerate(zip(gx, sim)):
        if a == b: continue
        nd += 1
        name = lab[k - 1] if 0 < k <= len(lab) else ''
        print(f'--- line {k} {name}')
        for x, y in zip(a, b):
            if x == y: continue
            if x[0] == 'd' and y[0] == 'd':
                sa, sb = set(x[1]), set(y[1])
                print(f'  d: GX {len(x[1])} runs, sim {len(y[1])}; GX only {sorted(sa - sb)[:12]}')
                print(f'     sim only {sorted(sb - sa)[:12]}')
            else:
                print(f'  GX {fmt(x)}   sim {fmt(y)}')
        if len(a) != len(b): print(f'  {len(a)} GX results, {len(b)} sim')
    print(f'{nd} of {len(gx)} lines differ')


if __name__ == '__main__':
    c = sys.argv[1]
    if c == 'vec': vec(sys.argv[2], sys.argv[3])
    elif c == 'cmp': cmp(*sys.argv[2:])
    elif c == 'wrap': wrap(sys.argv[2], sys.argv[3])
