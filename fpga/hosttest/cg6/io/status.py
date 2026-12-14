# status.py: status probes for the GX (cg6vec io @status.txt). Writes status.txt, .labels
import os
SP = os.path.dirname(os.path.abspath(__file__))
def h(v): return '%x' % (v & 0xffffffff)
PRO = 'i w 100 ff w 104 0 w 10c ff w 110 ffffffff w c0 0 w c4 0 w d0 0 w d4 0 w e0 200 w e4 100 w f0 25f w f4 14f'
probes = []
def vtx(base, pts, yfirst=True):
    out = []
    for x, y in pts:
        out += ([f'w {base+4:x} {h(y)}', f'w {base:x} {h(x)}'] if yfirst else [f'w {base:x} {h(x)}', f'w {base+4:x} {h(y)}'])
    return ' '.join(out)
def P(label, body, rop='a980ff00'):
    probes.append((label, f'f 512 256 96 80 0 w 108 {rop} w 4 14aac0 {body} g i r 4 d 512 256 96 80 0'))
ENC = [(-20000, 100), (2000, 100), (2000, 500), (-20000, 500)]
P('rect regs, enclosing, out of range (expect HW, window filled)', vtx(0x900, [ENC[0], ENC[2]]))
P('quad regs, enclosing rect slots, out of range', vtx(0x8c0, ENC))
P('quad regs, enclosing poly slots, x beyond band only', vtx(0x8c0, [(-1000, 100), (2000, 90), (2000, 500), (-1000, 510)]))
P('quad regs, enclosing poly slots, out of range', vtx(0x8c0, [(-20000, 100), (2000, 90), (2000, 500), (-20000, 510)]))
P('line, both ends beyond band in x, crossing the window', vtx(0x840, [(-1000, 296), (2200, 296)]))
P('line, both ends beyond band in y, crossing the window', vtx(0x840, [(560, -1000), (560, 1500)]))
P('line, one end beyond in x, other beyond in y, crossing', vtx(0x840, [(-1000, 290), (600, 1500)]))
P('triangle beyond band above and below, crossing', vtx(0x800, [(550, -1000)]) + ' ' + vtx(0x880, [(570, -1000), (560, 1500)]))
P('triangle beyond band below only (expect HW)', vtx(0x800, [(550, 270)]) + ' ' + vtx(0x880, [(570, 270), (560, 1500)]))
P('quad beyond band above and below, x inside', vtx(0x8c0, [(540, -1200), (580, -1200), (580, 1500), (540, 1500)]))
# z writes and the index: write MISC index 0, then a z write, read MISC
for name, off in (('point z', 0x808), ('line z', 0x848), ('tri z', 0x888), ('quad z', 0x8c8), ('rect z', 0x908), ('point rel z', 0x818)):
    probes.append((f'index after {name} write', f'f 512 256 4 1 0 w 4 14aac0 r 4 w {off:x} 7 r 4 w {off:x} 9 r 4'))
open(SP + '/status.txt', 'w').write(PRO + '\n' + '\n'.join(b for _, b in probes) + '\n')
open(SP + '/status.labels', 'w').write('\n'.join(l for l, _ in probes) + '\n')
print(len(probes), 'probes,', sum(len(b.split()) for _, b in probes), 'tokens')
