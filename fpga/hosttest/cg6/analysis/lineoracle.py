# lineoracle.py RAW IDX...: which line rule's pixels reproduce the GX checksum of a linex test
import sys, math
from fractions import Fraction as F
from paths import *
import cg6cmp
from ck import load
G=load(GOLDEN + '/gx_v1_s1.txt')
raw=sys.argv[1]
tests={}
for hdr,t,_ in cg6cmp.parse_raw(raw): tests.update(t)
CX,CY=560,296
def rnd(v, mode):          # v Fraction; mode: 'up' half up, 'down' half down
    fl=math.floor(v); fr=v-fl
    if fr>F(1,2): return fl+1
    if fr<F(1,2): return fl
    return fl+1 if mode=='up' else fl
def line(a,b,ytie,xtie):
    (xa,ya),(xb,yb)=a,b
    dx=xb-xa; dy=yb-ya; out=set()
    if abs(dx)>=abs(dy):
        s=1 if dx>0 else -1
        for k in range(abs(dx)+1):
            out.add((xa+s*k, ya+rnd(F(dy*k,abs(dx)) if dx else F(0), 'up') if ytie=='up' else ya+rnd(F(dy*k,abs(dx)) if dx else F(0),'down')))
    else:
        s=1 if dy>0 else -1
        for k in range(abs(dy)+1):
            out.add((xa+rnd(F(dx*k,abs(dy)), xtie), ya+s*k))
    return out
def rules(a,b):
    r={}
    for xt in ('up','down'):
        r[f'nearest, ties x {xt}, from first']=line(a,b,'up',xt)
        r[f'nearest, ties x {xt}, from second']=line(b,a,'up',xt)
    # truncating variants (floor / ceil of the exact x)
    (xa,ya),(xb,yb)=a,b; dx=xb-xa; dy=yb-ya
    if abs(dy)>abs(dx):
        s=1 if dy>0 else -1
        r['floor x']={(xa+math.floor(F(dx*k,abs(dy))), ya+s*k) for k in range(abs(dy)+1)}
        r['ceil x']={(xa+math.ceil(F(dx*k,abs(dy))), ya+s*k) for k in range(abs(dy)+1)}
        r['toward first x']={(xa+(math.floor(F(dx*k,abs(dy))) if dx>0 else math.ceil(F(dx*k,abs(dy)))), ya+s*k) for k in range(abs(dy)+1)}
    return r
for idx in [int(a) for a in sys.argv[2:]]:
    k=idx%1089; dirn=(idx//1089)&1; dx=k%33-16; dy=k//33-16
    a,b=(CX,CY),(CX+dx,CY+dy)
    if dirn: a,b=b,a
    recs=tests[idx]; g=int(G[('linex',idx)],16)
    di=[i for i,r in enumerate(recs) if r[0]=='D'][0]
    x0,y0,w,h=recs[di][2]
    rows=[bytearray(r) for r in recs[di][1]]
    # background: the sim's dump with its own line pixels un-inverted: find the sim's drawn set
    # by comparing against the hashed fill isn't possible without the seed: use the rule A set
    import subprocess
    fl=[l.split() for l in subprocess.run([CG6VEC,'gen','linex','1','1',str(idx)],capture_output=True,text=True).stdout.split('\n') if l.startswith('F 512')][0]
    bg=cg6cmp.fill_rows(('F',int(fl[5],16)),x0,y0,w,h)
    simset={(x0+i,y0+j) for j in range(h) for i in range(w) if rows[j][i]!=bg[j][i]}
    base=[bytearray(r) for r in bg]
    rs=rules(a,b)
    same=[n for n,S in rs.items() if {p for p in S if x0<=p[0]<x0+w and y0<=p[1]<y0+h}==simset]
    print(f'   sim drew {sorted(simset)[:3]}... ({len(simset)}), same as: {same}')
    hits=[]
    for name,S in rules(a,b).items():
        rr=[bytearray(r) for r in base]
        for (x,y) in S:
            if x0<=x<x0+w and y0<=y<y0+h: rr[y-y0][x-x0]^=0xFF
        r2=list(recs); r2[di]=('D',[bytes(r) for r in rr],recs[di][2])
        if cg6cmp.checksum(r2)==g: hits.append(name)
    print(f'linex {idx}: {a}->{b} dx {dx} dy {dy}: ' + (', '.join(hits) if hits else 'none of the rules'))
