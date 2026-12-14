# inv.py: inverted clip windows - per draw slots, status and unclipped row extents
import sys, subprocess
from paths import *
import gxmodel as g, cg6cmp, stmodel, fitall
stmodel.OOR_RULE = 'H2'
def tests(suite, idx):
    L = subprocess.run([CG6VEC, 'gen', suite, '1', '1', str(idx)], capture_output=True, text=True).stdout.split('\n')
    return [l for l in L if l and not l.startswith('#')]
class P(fitall.M):
    def draw(s):
        st = stmodel.status(s.X, s.Y, s.clip, s.qt, s.attr)
        p = [(g.s32(x), g.s32(y)) for x, y in zip(s.X, s.Y)]
        print(f'  draw: slots {p} shape {g.shape(p)} status {st:08x} clip {s.clip} nonovl {int(s.nonovl)}')
        rows = g.rows_overlap(p, (min(y for _, y in p), max(y for _, y in p))) if not s.nonovl else None
        if rows:
            ys = sorted(rows)
            print('   rows', ' '.join(f'{y}:{rows[y][0]}..{rows[y][1]}' for y in ys if 280 <= y <= 300))
        super().draw()
if __name__ == '__main__':
    suite, idx = sys.argv[1], int(sys.argv[2])
    m = P(fitall.CFG['quad'], stmodel.status)
    for l in tests(suite, idx): m.run([l])
