# tecrcp.py: the divide's reciprocal at full precision -> tecrcp.txt, tecrcp.labels
#
# w = 2d (d in [1, 2)) as a float puts w' at 0x02xxxxxx..0x03xxxxxx/8, so r = 1/w lands at E = 7
# with 31 significant bits (tecdiv: 1/3 = 0x55555555/7, 1/7 = 0x24924900/7): the reciprocal's
# own error shows far below 24 bits. A 4x4 identity at DATA16, VDC A = 1, B = 0 at DATA40,
# x = 1.0: DATA08 = r. d over [1, 2) a step 1/256, and finely near 1, 1.5 and 1.75.
import os, struct
SP = os.path.dirname(os.path.abspath(__file__))
def f(x): return struct.unpack('>I', struct.pack('>f', x))[0]
D = lambda i: 0x1100 + 4 * i
VP = 40
setup = ['w 1000 0', 'w 1004 0', 'w 1008 4000'] + [f'w {D(i):x} 0' for i in range(16)]
setup += [f'w {D(16 + 5 * k):x} {f(1.0):x}' for k in range(4)]
setup += [f'w {D(VP + k):x} {f(v):x}' for k, v in enumerate((1.0, 0.0, 1.0, 0.0, 1.0, 0.0))]
setup += ['w 1000 8710', f'w 1008 {0x4000 | VP:x}']
ds = sorted(set([1 + k / 256 for k in range(256)] + [1 + k / 4096 for k in range(1, 33)] +
                [1.5 + k / 4096 for k in range(-16, 17)] + [1.75 + k / 4096 for k in range(-16, 17)]))
P = []
for n, d in enumerate(ds):
    o = (setup if n == 0 else []) + [f'w 1c0c {f(2 * d):x}', f'w 1c00 {f(1.0):x}', f'w 1008 {0x8000 | VP:x}',
                                     'r 1120', f'w 1008 {0xA000 | VP:x}', 'r 1120', f'w 1008 {0x4000 | VP:x}']
    P.append((f'd={d!r}', ' '.join(o)))
open(SP + '/tecrcp.txt', 'w').write('\n'.join(b for _, b in P) + '\n')
open(SP + '/tecrcp.labels', 'w').write('\n'.join(l for l, _ in P) + '\n')
print(len(P), 'probes', sum(len(b.split()) for _, b in P), 'tokens')
