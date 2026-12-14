# invclip.py: inverted clip window probes -> invclip.txt, invprobes.labels
import os
SP = os.path.dirname(os.path.abspath(__file__))
PRO = 'i w 100 ff w 104 0 w 10c ff w 110 ffffffff w c0 0 w c4 0 w d0 0 w d4 0'
P = []
def h(v): return '%x' % (v & 0xffffffff)
def probe(label, clip, prim, verts, mode=1):
    base = {'pt': 0x800, 'ln': 0x840, 'tri': 0x880, 'quad': 0x8c0, 'rect': 0x900}[prim]
    rop = {1: 0xa980ff00, 2: 0xaa80ff00}[mode]
    w = ' '.join(f'w {base + 4:x} {h(y)} w {base:x} {h(x)}' for x, y in verts)
    c = clip
    P.append((label, f'f 512 256 96 80 0 w e0 {h(c[0])} w e4 {h(c[1])} w f0 {h(c[2])} w f4 {h(c[3])} '
                     f'w 108 {rop:x} w 4 14aac0 {w} g i d 512 256 96 80 0'))
CX = (581, 260, 570, 330)                         # x inverted
for xl, xr in ((560, 600), (575, 600), (578, 600), (580, 600), (581, 600), (582, 600), (560, 575),
               (560, 572), (560, 570), (560, 569), (572, 578), (571, 571), (585, 590), (550, 560)):
    probe(f'x-inv rect {xl}..{xr} rows 300..303', CX, 'rect', [(xl, 300), (xr, 303)])
probe('x-inv rect 560..600 nonovl', CX, 'rect', [(560, 300), (600, 304)], 2)
probe('x-inv rect 578..600 nonovl', CX, 'rect', [(578, 300), (600, 304)], 2)
for x in (565, 570, 575, 581, 585):
    probe(f'x-inv point {x}', CX, 'pt', [(x, 310)])
probe('x-inv line horiz 560..600', CX, 'ln', [(560, 312), (600, 312)])
probe('x-inv line horiz 575..600', CX, 'ln', [(575, 314), (600, 314)])
probe('x-inv line diag (560,280)-(600,320)', CX, 'ln', [(560, 280), (600, 320)])
probe('x-inv tri (516,276)(600,276)(600,303)', CX, 'tri', [(516, 276), (600, 276), (600, 303)])
CY = (520, 300, 600, 290)                         # y inverted
for yt, yb in ((280, 285), (280, 295), (280, 299), (280, 300), (280, 310), (295, 297), (295, 310),
               (299, 310), (300, 310), (301, 310), (291, 293), (289, 291), (305, 310)):
    probe(f'y-inv rect x 540..560 rows {yt}..{yb}', CY, 'rect', [(540, yt), (560, yb)])
probe('y-inv rect rows 280..310 nonovl', CY, 'rect', [(540, 280), (560, 310)], 2)
probe('y-inv rect rows 295..310 nonovl', CY, 'rect', [(540, 295), (560, 310)], 2)
probe('y-inv tri (530,270)(590,280)(550,320)', CY, 'tri', [(530, 270), (590, 280), (550, 320)])
probe('y-inv line (530,270)-(590,320)', CY, 'ln', [(530, 270), (590, 320)])
for y in (285, 295, 300, 305):
    probe(f'y-inv point y {y}', CY, 'pt', [(550, y)])
CB = (581, 300, 570, 290)
probe('xy-inv rect (560,280)-(600,310)', CB, 'rect', [(560, 280), (600, 310)])
probe('xy-inv rect (575,295)-(578,297)', CB, 'rect', [(575, 295), (578, 297)])
open(SP + '/invclip.txt', 'w').write(PRO + ' w e0 0 w e4 0 w f0 47f w f4 383\n' + '\n'.join(b for _, b in P) + '\nw e0 0 w e4 0 w f0 47f w f4 383\n')
open(SP + '/invclip.labels', 'w').write('\n'.join(l for l, _ in P) + '\n')
print(len(P), 'probes')
