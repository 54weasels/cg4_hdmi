# Full DRAWSTATUS model: ring slots + clip/software/hardware/attr bits. Compares whole words.
import sys, subprocess
from paths import *
def s32(v): v&=0xffffffff; return v-(1<<32) if v>>31 else v
def s16(v): v&=0xffff; return v-(1<<16) if v>>15 else v
FILL={0:4,1:3,2:2,3:1,4:2}
def cb(pts,c):
    oc=[(x<c[0],x>c[2],y<c[1],y>c[3]) for x,y in pts]
    if any(all(o[k] for o in oc) for k in range(4)): return 4
    if not any(any(o) for o in oc): return 1
    return 2
def shape(p):
    e=[p[k]==p[(k+1)%4] for k in range(4)]
    if all(e): return 'point'
    if any(e[k] and e[(k+1)%4] for k in range(4)): return 'line'
    ex=[p[k][0]==p[(k+1)%4][0] for k in range(4)]; ey=[p[k][1]==p[(k+1)%4][1] for k in range(4)]
    if (ex[1] and ex[3] and ey[0] and ey[2]) or (ex[0] and ex[2] and ey[1] and ey[3]): return 'rect'
    return 'poly'
def nonmono(p):
    dn=[p[(k+1)%4][1]>p[k][1] for k in range(4)]; fl=[p[(k+1)%4][1]==p[k][1] for k in range(4)]
    return not any(fl) and dn[0]==dn[2] and dn[1]==dn[3] and dn[0]!=dn[1]
def status(X,Y,clip,qtype,attr,blit=False):
    pts=[(s32(x),s32(y)) for x,y in zip(X,Y)]
    d=cb(pts,clip); s=cb(pts[:2],clip); t=cb(pts[2:],clip)
    oor=any(not(-16384<=v<=16383) for p in pts for v in p)
    poly= shape(pts)=='poly'
    band= poly and any(x<clip[0]-1024 or x>clip[2]+1024 for x,_ in pts)
    OR = globals().get('OOR_RULE', 'A')
    def ehid(a, b):
        return any(f(a) and f(b) for f in (lambda q: q[0] < clip[0], lambda q: q[0] > clip[2],
                                            lambda q: q[1] < clip[1], lambda q: q[1] > clip[3]))
    alleh = all(ehid(pts[k], pts[(k + 1) % 4]) for k in range(4))
    def side(a, b):           # sides both ends are beyond: set of 'L','R','T','B'
        o = set()
        if a[0] < clip[0] and b[0] < clip[0]: o.add('L')
        if a[0] > clip[2] and b[0] > clip[2]: o.add('R')
        if a[1] < clip[1] and b[1] < clip[1]: o.add('T')
        if a[1] > clip[3] and b[1] > clip[3]: o.add('B')
        return o
    def opp(p0, p1):
        return ('L' in p0 and 'R' in p1) or ('R' in p0 and 'L' in p1) or ('T' in p0 and 'B' in p1) or ('B' in p0 and 'T' in p1)
    E_ = [side(pts[k], pts[(k + 1) % 4]) for k in range(4)]
    encl = opp(E_[0], E_[2]) and opp(E_[1], E_[3])
    if OR in ('F', 'Fall', 'G', 'Gall', 'H', 'H0', 'H2', 'Hall'):
        alleh = encl
    if OR in ('E', 'Eall', 'F', 'Fall', 'G', 'Gall', 'H', 'H0', 'H2', 'Hall'):
        ex = alleh and (qtype == 4 or OR in ('Eall', 'Fall', 'Gall') or (OR in ('H', 'H0', 'H2') and qtype == 3) or OR == 'Hall')
        oorx = oor and not ex
        bandx = band and not ex
        if OR in ('G', 'Gall', 'H', 'H0', 'H2', 'Hall'):
            ya = any(y < clip[1] - 1024 for _, y in pts); yb = any(y > clip[3] + 1024 for _, y in pts)
            outb = lambda q: q[0] < clip[0] - 1024 or q[0] > clip[2] + 1024 or q[1] < clip[1] - 1024 or q[1] > clip[3] + 1024
            sh = shape(pts)
            bx = any(q[0] < clip[0] - 1024 or q[0] > clip[2] + 1024 for q in pts)
            by = any(q[1] < clip[1] - 1024 or q[1] > clip[3] + 1024 for q in pts)
            lrule = {'H': bx and by, 'H2': all(outb(q) for q in pts) and bx and by, 'Hall': all(outb(q) for q in pts) and bx and by}.get(OR, all(outb(q) for q in pts))
            bandx = bandx or (not ex and ((sh == 'poly' and ya and yb) or (sh == 'line' and lrule)))
        dsw = (d == 2 and (oorx or bandx)) or (d != 4 and shape(pts) == 'poly' and nonmono(pts))
        bsw = oor and t != 4
        uns = attr == 1
        w = (1 << 16) | (s << 11) | (t << 8) | d
        w |= (0x4000 if bsw else 0x8000) | (0x08 if dsw else 0x10)
        if uns: w |= 0x02000000
        if uns or (bsw if blit else dsw): w |= 0x80000000
        return w
    oorx = oor and not (qtype==4 and (s==4 and t==4 if OR in ('A','A2') else s==4 if OR=='B' else False))
    bandx = band and not (OR=='A2' and qtype==4 and s==4 and t==4)
    dsw= (d==2 and (oorx or bandx)) or (d!=4 and poly and nonmono(pts))
    bsw= oor and t!=4
    uns= attr==1
    w=(1<<16)|(s<<11)|(t<<8)|d
    w|= (0x4000 if bsw else 0x8000) | (0x08 if dsw else 0x10)
    if uns: w|=0x02000000
    if uns or (bsw if blit else dsw): w|=0x80000000
    return w
if __name__=='__main__':
    suite, raw = sys.argv[1], sys.argv[2]
    gx={}; cur=None
    for l in open(raw):
        t=l.split()
        if t and t[0]=='T': cur=int(t[1]); gx[cur]=[]
        elif t and t[0]=='V' and t[1]=='0014': gx[cur].append(int(t[2],16))
    ok=bad=0
    for idx in sorted(gx):
        out=subprocess.run([CG6VEC,'gen',suite,'1','1',str(idx)],capture_output=True,text=True).stdout.split('\n')
        X=[0]*4; Y=[0]*4; i=0; clip=[0]*4; rox=roy=0; k=0; qtype=0; attr=0
        for l in out:
            t=l.split()
            if not t: continue
            if t[0]=='W':
                off=int(t[1],16); v=int(t[2],16)
                if off in (0xe0,0xe4,0xf0,0xf4): clip[{0xe0:0,0xe4:1,0xf0:2,0xf4:3}[off]]=s16(v)
                elif off==0xc0: rox=s16(v)
                elif off==0xc4: roy=s16(v)
                elif off==0x4 and (v>>6)&1: i=(v>>4)&3
                elif off==0x108 and (v>>22)&3: attr=(v>>22)&3
                elif 0x80<=off<=0xbc and (off&8)==0: (Y if off&4 else X)[(off-0x80)>>4]=v
                elif 0x800<=off<0x940 and (off&0xf) in (0,4,0x10,0x14):
                    typ=(off-0x800)>>6; isy=(off>>2)&1; rel=(off>>4)&1; qtype=typ
                    arr=Y if isy else X
                    val=(arr[(i-1)%4]+s32(v))&0xffffffff if rel else (s32(v)+(roy if isy else rox))&0xffffffff
                    for j in range(FILL[typ]): arr[(i+j)%4]=val
                    if typ==4 or not isy: i=(i+1)%4
            elif (t[0]=='G' and t[1]!='00000000') or t[0]=='L':
                if k>=len(gx[idx]): break
                st=gx[idx][k]; k+=1
                m=status(X,Y,clip,qtype,attr,t[0]=='L')
                good=(m==st); ok+=good; bad+=not good
                if not good: print(f'{idx:3d} gx {st:08x} model {m:08x} qtype {qtype} slots {[(s32(a),s32(b)) for a,b in zip(X,Y)]} clip {clip}')
    print(f'{suite}: {ok} whole status words match, {bad} differ')
