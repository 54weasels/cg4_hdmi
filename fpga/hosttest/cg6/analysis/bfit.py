# bfit.py IDX...: for a failing blit, the source offsets that explain every pixel the GX wrote
import sys, subprocess
from paths import *
import cg6cmp, gxmodel as g
GX = {}
for hdr, t, _ in cg6cmp.parse_raw(GOLDEN + '/gx_v1_s1_raw_blit.txt'): GX.update(t)
def info(idx):
    L = subprocess.run([CG6VEC, 'gen', 'blit', '1', '1', str(idx)], capture_output=True, text=True).stdout.split('\n')
    m = g.Model({}); fills = []
    for l in L:
        if l.startswith(('F ', 'C ')): t = l.split(); fills.append((t[0], int(t[1]), int(t[2]), int(t[3]), int(t[4]), int(t[5], 16)))
        if l.startswith('L'): break
        m.run([l])
    return m, fills[-1]
for idx in map(int, sys.argv[1:]):
    m, f = info(idx)
    X = [g.s32(v) for v in m.X]; Y = [g.s32(v) for v in m.Y]
    before = cg6cmp.fill_rows((f[0], f[5]), f[1], f[2], f[3], f[4])
    d = [r for r in GX[idx] if r[0] == 'D'][0]; after = d[1]; bx, by = d[2][0], d[2][1]
    pm = m.pm(); changed = {}
    for j in range(len(after)):
        for i in range(len(after[j])):
            if after[j][i] != before[j][i]: changed[(bx + i, by + j)] = after[j][i]
    xs = [x for x, _ in changed]; ys = [y for _, y in changed]
    print(f'blit {idx}: src ({X[0]},{Y[0]})-({X[1]},{Y[1]}) {X[1]-X[0]+1}x{Y[1]-Y[0]+1}, dst ({X[2]},{Y[2]})-({X[3]},{Y[3]}) {X[3]-X[2]+1}x{Y[3]-Y[2]+1}, rop {m.rop:04x} pm {pm:02x}, '
          f'{len(changed)} changed in x {min(xs, default=0)}..{max(xs, default=0)} y {min(ys, default=0)}..{max(ys, default=0)}')
    # copy rops only: which offsets explain the changed pixels' enabled planes
    if m.rop & 0xffff == 0xcccc and changed:
        fits = []
        for oy in range(-80, 81):
            for ox in range(-96, 97):
                ok = True
                for (x, y), v in changed.items():
                    sx, sy = x + ox - bx, y + oy - by
                    if not (0 <= sy < len(before) and 0 <= sx < len(before[0])): ok = False; break
                    if (before[sy][sx] ^ v) & pm: ok = False; break
                if ok: fits.append((ox, oy))
        print('   offsets (src - dst) that fit:', fits[:8], ' ours:', (X[1] - X[3] if X[2] >= X[0] else X[0] - X[2], Y[1] - Y[3] if Y[2] > Y[0] else Y[0] - Y[2]))
