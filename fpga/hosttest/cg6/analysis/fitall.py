# fitall.py SUITE N CFG [STATUSRULE]: model every test (records = one status per draw + the dump)
# and count GX checksum matches. Tests with blits, fonts or reads are skipped.
import sys, subprocess, importlib
from paths import *
import gxmodel as g, cg6cmp, stmodel
from ck import load
GOLD = load(GOLDEN + '/gx_v1_s1.txt')
def k_quad(m, sh, qt): return 'quad'
CFG = {'quad': dict(kind=k_quad, overlap=g.rows_overlap, nonovl=g.rows_halfopen)}
class M(g.Model):
    def __init__(s, cfg, stf):
        super().__init__(cfg); s.recs = []; s.stf = stf; s.odd = False
    def draw(s):
        st = s.stf(s.X, s.Y, s.clip, s.qt, s.attr)
        s.recs.append(('V', 0, st & 0xCFFFFFFF))
        if st >> 31 or (st & 7) == 4: s.notes.append('none'); return
        p = [(g.s32(x), g.s32(y)) for x, y in zip(s.X, s.Y)]
        s.notes.append(g.shape(p))
        s.fillq(p)
def run(suite, n, cfg='quad', stf=None, start=0, verbose=True):
    stf = stf or stmodel.status
    gen = subprocess.run([CG6VEC, 'gen', suite, '1', str(n), str(start)],
                         capture_output=True, text=True).stdout.split('\n')
    byt = {}; cur = None
    for l in gen:
        if l.startswith('T '): cur = int(l.split()[1]); byt[cur] = []
        if cur is not None: byt[cur].append(l)
    ok = []; bad = []; skip = []
    for idx in sorted(byt):
        L = byt[idx]
        if (suite, idx) not in GOLD or any(l[:1] in ('R', 'L') or l.startswith('W 001c') for l in L):
            skip.append(idx); continue
        m = M(CFG[cfg], stf)
        for l in L:
            t = l.split()
            m.run([l])
            if t and t[0] == 'D': m.recs.append(('D', g.frame_rows(m), m.box))
        c = cg6cmp.checksum(m.recs)
        (ok if c == int(GOLD[(suite, idx)], 16) else bad).append((idx, m.notes))
    if verbose:
        print(f'{suite} {cfg}: {len(ok)} match, {len(bad)} differ, {len(skip)} skipped')
    return ok, bad, skip
if __name__ == '__main__':
    ok, bad, skip = run(sys.argv[1], int(sys.argv[2]), sys.argv[3] if len(sys.argv) > 3 else 'quad')
    for idx, n in bad[:50]: print('  ', idx, ' '.join(n))
