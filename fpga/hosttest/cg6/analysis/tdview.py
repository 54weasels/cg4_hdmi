"""tdview.py - the tdata tests as records: what was written, how, and every value read back."""
import sys
from tecfit import gen, raw, pair
def records():
    ops = gen('tdata'); vals, _ = raw('tdata')
    out = []
    for i in sorted(vals):
        t = pair(ops[i], vals[i])
        vdc = 0; writes = []; reads = []
        for o in t:
            if o[0] == 'W':
                if o[1] == 0x1008: vdc = o[2]
                elif 0x1100 <= o[1] < 0x1200 or 0x1800 <= o[1] < 0x1e00: writes.append((vdc >> 13, o[1], o[2]))
                elif o[1] == 0x1004: reads.append(('wclip', o[2]))
            elif o[0] == 'R':
                if 0x1100 <= o[1] < 0x1200: reads.append((f't{vdc >> 13}', o[3]))
                elif o[1] == 0x1004: reads.append(('clip', o[3]))
                elif o[1] == 0x0010: reads.append(('st', o[3]))
        out.append((i, writes, reads))
    return out
if __name__ == '__main__':
    for i, w, r in records()[:int(sys.argv[1]) if len(sys.argv) > 1 else 20]:
        print(i, ' '.join(f't{t}:{off:04x}={v:08x}' for t, off, v in w))
        print('     ', ' '.join(f'{k}={v:08x}' for k, v in r if k != 'wclip'))
