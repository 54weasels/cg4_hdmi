#!/usr/bin/env python3
"""probes.py - rasterisation probes: the same shapes on a real GX (cg6vec io) and in simulation.

  probes.py ops OUT.txt            io operations, one probe per line: on the Sun,
                                   cg6vec io @OUT.txt > OUT.gx
  probes.py vec OUT.vec            the same probes as a vector file for tb_cg6vec.v
  probes.py cmp GX.out SIM.raw     per probe: the draw status and the pixels, side by side

Every probe clears the 96x80 box at (512, 256) to 0, draws one primitive in solid 0xFF
(RASTEROP plane/pixel masks ignored, pattern ones, rop 0xFF00, FCOLOR 0xFF, BCOLOR 0) with the
clip window the whole screen, and dumps the box. Vertices are written y then x, from index 0.
"""
import sys

BOX = (512, 256, 96, 80)
BASE = {'pt': 0x800, 'ln': 0x840, 'tri': 0x880, 'quad': 0x8C0, 'rect': 0x900}
ROP = {1: 0xA980FF00, 2: 0xAA80FF00}         # polygon field 1 overlapping, 2 non-overlapping
PROLOGUE = ('i w 100 ff w 104 0 w 10c ff w 110 ffffffff w e0 0 w e4 0 w f0 47f w f4 383 '
            'w c0 0 w c4 0 w d0 0 w d4 0')


def probes():
    p = []

    def add(name, prim, verts, modes=(1, 2)):
        for m in modes:
            p.append((f'{name}/{"ov" if m == 1 else "no"}', m, prim, verts))

    def line(name, a, b, modes=(1,)):
        add(name, 'ln', [a, b], modes)
        add(name + '-r', 'ln', [b, a], modes)

    # lines: exact ties on x-major and y-major lines, both directions, both vertex orders
    line('ln x-down 2:1', (520, 260), (540, 270), (1, 2))
    line('ln x-up 2:1', (520, 280), (540, 270))
    line('ln y-down 1:2', (560, 260), (570, 280))
    line('ln y-up 1:2', (560, 300), (570, 280))
    line('ln diag', (580, 260), (600, 280))
    line('ln antidiag', (580, 300), (600, 280))
    line('ln horiz', (520, 300), (540, 300))
    line('ln vert', (550, 290), (550, 310))
    line('ln 27:11', (520, 320), (547, 331))
    line('ln 3:7', (575, 305), (578, 312))
    add('ln dot', 'ln', [(530, 315), (530, 315)])
    add('pt', 'pt', [(535, 315)])
    # polygons
    add('tri', 'tri', [(520, 260), (560, 266), (531, 300)])
    add('tri other order', 'tri', [(520, 260), (531, 300), (560, 266)])
    add('tri right', 'tri', [(520, 260), (560, 260), (520, 300)])
    add('tri 1:2 sides', 'tri', [(540, 260), (560, 300), (520, 300)])
    add('tri thin', 'tri', [(520, 262), (600, 265), (521, 266)])
    add('tri small', 'tri', [(530, 270), (533, 271), (531, 274)])
    add('quad square', 'quad', [(520, 260), (560, 260), (560, 300), (520, 300)])
    add('rect square', 'rect', [(520, 260), (560, 300)])
    add('quad bowtie', 'quad', [(520, 260), (560, 300), (560, 260), (520, 300)])
    add('quad concave', 'quad', [(520, 260), (560, 280), (520, 300), (540, 280)])
    return p


def writes(prim, verts):
    b = BASE[prim]
    return ''.join(f'w {b + 4:x} {y:x} w {b:x} {x:x} ' for x, y in verts)


def ops(out):
    with open(out, 'w') as f:
        f.write(f'# probes.py: {len(probes())} probes\n{PROLOGUE}\n')
        box = ' '.join(str(v) for v in BOX)
        for name, m, prim, verts in probes():
            line = f'f {box} 0 w 108 {ROP[m]:x} w 4 14aac0 {writes(prim, verts)}g i d {box} 0'
            assert len(line) < 240, name
            f.write(f'# {name}\n{line}\n')


def vec(out):
    box = ' '.join(str(v) for v in BOX)
    with open(out, 'w') as f:
        f.write('# probes.py\n')
        for k, (name, m, prim, verts) in enumerate(probes()):
            f.write(f'T {k}\nI\n')
            t = PROLOGUE.split()[1:]
            for i in range(0, len(t), 3):
                f.write(f'W {int(t[i + 1], 16):04x} {int(t[i + 2], 16):08x}\n')
            f.write(f'C {box} 00000000\nW 0108 {ROP[m]:08x}\nW 0004 0014aac0\n')
            for x, y in verts:
                f.write(f'W {BASE[prim] + 4:04x} {y:08x}\nW {BASE[prim]:04x} {x:08x}\n')
            f.write(f'G ffffffff\nI\nD {box} 00000000\nE\n')


def runs_of(rows, x0, y0, bg=0):
    out = set()
    for j, row in enumerate(rows):
        for i, v in enumerate(row):
            if v != bg:
                out.add((x0 + i, y0 + j, v))
    return out


def parse_gx(path):
    """-> [(status, {(x, y, v)})] in probe order"""
    res, pix, st = [], set(), None
    for line in open(path):
        t = line.split()
        if not t:
            continue
        if t[0] == 'g':
            st = int(t[1], 16)
        elif t[0] == 'p':
            y, a, b, v = int(t[1]), int(t[2]), int(t[3]), int(t[4], 16)
            pix |= {(x, y, v) for x in range(a, b + 1)}
        elif t[0] == 'd':
            res.append((st, pix))
            pix, st = set(), None
    return res


def parse_sim(path):
    res, st, rows, hdr, left = [], None, [], None, 0
    for line in open(path):
        line = line.strip()
        if left:
            rows.append(bytes.fromhex(line))
            left -= 1
            if not left:
                res.append((st, runs_of(rows, hdr[0], hdr[1])))
            continue
        t = line.split()
        if not t:
            continue
        if t[0] == 'V' and t[1] == '0014':
            st = int(t[2], 16)
        elif t[0] == 'D':
            hdr = [int(v) for v in t[1:5]]
            rows, left = [], hdr[3]
        elif t[0] == 'T':
            st = None
    return res


def show(a, b):
    """a map of the union's bounding box: # both, G GX only, S sim only"""
    pa = {(x, y) for x, y, _ in a}
    pb = {(x, y) for x, y, _ in b}
    u = pa | pb
    if not u:
        return
    xa, xb = min(x for x, _ in u), max(x for x, _ in u)
    ya, yb = min(y for _, y in u), max(y for _, y in u)
    print(f'      x {xa}..{xb}   (# both, G GX only, S sim only)')
    for y in range(ya, yb + 1):
        print(f'  {y:4d} ' + ''.join('#' if (x, y) in pa and (x, y) in pb else 'G' if (x, y) in pa
                                     else 'S' if (x, y) in pb else '.' for x in range(xa, xb + 1)))


def cmp(gx_path, sim_path, verbose=True):
    g, s = parse_gx(gx_path), parse_sim(sim_path)
    names = probes()
    same = 0
    for k, (name, m, prim, verts) in enumerate(names):
        if k >= len(g) or k >= len(s):
            print(f'{k:2d} {name}: missing')
            continue
        (gs, gp), (ss, sp) = g[k], s[k]
        ok = gs == ss and gp == sp
        same += ok
        print(f'{k:2d} {name:24s} {"same" if ok else "DIFF"}  status gx {gs:08x} sim {ss:08x}  '
              f'pixels gx {len(gp)} sim {len(sp)}')
        if not ok and verbose and gp != sp:
            show(gp, sp)
    print(f'{same} of {len(names)} probes the same')


if __name__ == '__main__':
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == 'ops':
        ops(a[1])
    elif len(a) == 2 and a[0] == 'vec':
        vec(a[1])
    elif len(a) >= 3 and a[0] == 'cmp':
        cmp(a[1], a[2], '-q' not in a)
    else:
        sys.exit(__doc__)
