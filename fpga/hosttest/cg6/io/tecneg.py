# tecneg.py: the reciprocal of a negative w at full precision -> tecneg.txt, tecneg.labels
#
# As tecrcp.py, with w = 2d for d in (-2, -1]: tecdiv found the sign handled neither as -w nor as
# ~w through the positive steps. Also negative powers of two and of 1.5.
import os, struct
SP = os.path.dirname(os.path.abspath(__file__))
def f(x): return struct.unpack('>I', struct.pack('>f', x))[0]
D = lambda i: 0x1100 + 4 * i
VP = 40
setup = ['w 1000 0', 'w 1004 0', 'w 1008 4000'] + [f'w {D(i):x} 0' for i in range(16)]
setup += [f'w {D(16 + 5 * k):x} {f(1.0):x}' for k in range(4)]
setup += [f'w {D(VP + k):x} {f(v):x}' for k, v in enumerate((1.0, 0.0, 1.0, 0.0, 1.0, 0.0))]
setup += ['w 1000 8710', f'w 1008 {0x4000 | VP:x}']
ds = sorted(set([-(1 + k / 256) for k in range(256)] + [-(2.0 ** k) / 2 for k in range(-6, 7)] +
                [-(1.5 * 2.0 ** k) / 2 for k in range(-4, 5)] + [-(1 + k / 4096) for k in range(1, 9)]))
P = []
for n, d in enumerate(ds):
    o = (setup if n == 0 else []) + [f'w 1c0c {f(2 * d):x}', f'w 1c00 {f(1.0):x}', f'w 1008 {0x8000 | VP:x}',
                                     'r 1120', f'w 1008 {0xA000 | VP:x}', 'r 1120', f'w 1008 {0x4000 | VP:x}']
    P.append((f'd={d!r}', ' '.join(o)))
open(SP + '/tecneg.txt', 'w').write('\n'.join(b for _, b in P) + '\n')
open(SP + '/tecneg.labels', 'w').write('\n'.join(l for l, _ in P) + '\n')
print(len(P), 'probes', sum(len(b.split()) for _, b in P), 'tokens')
