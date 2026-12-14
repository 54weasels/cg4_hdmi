import sys
def parse(p):
    out={};cur=None
    for l in open(p):
        t=l.split()
        if not t: continue
        if t[0]=='T': cur=int(t[1]); out[cur]=[]
        elif t[0]=='V': out[cur].append((t[1],t[2]))
    return out
def vecw(p):
    out={};cur=None;fill=False
    for l in open(p):
        t=l.split()
        if not t or t[0]=='#': continue
        if t[0]=='T': cur=int(t[1]); out[cur]=[]; started=False; continue
        out[cur].append(t)
    return out
gx=parse(sys.argv[1]); sim=parse(sys.argv[2]); vec=vecw(sys.argv[3])
for i in sorted(gx):
    g=gx[i]; s=sim.get(i,[])
    ops=vec[i]
    # writes to the tested register after the first R
    firstR=next(k for k,o in enumerate(ops) if o[0]=='R')
    off=ops[firstR][1]
    ws=[o[2] for o in ops[firstR:] if o[0]=='W' and o[1]==off]
    same = [a==b for a,b in zip(g,s)]
    if all(same) and len(g)==len(s): continue
    print(f'{i:3d} {off}: wrote   ', ' '.join(ws))
    print(f'          gx      ', ' '.join(v for _,v in g))
    print(f'          ours    ', ' '.join(v if v!=gv else '   =    ' for (_,v),(_,gv) in zip(s,g)))
