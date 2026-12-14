import subprocess, sys
from collections import Counter
def load(p):
    d={}; cur=None
    for l in open(p):
        t=l.split()
        if not t: continue
        if t[0]=='#': cur=t[3] if len(t)>3 else None; continue
        if cur and len(t)>=2:
            try: d[(cur,int(t[0]))]=t[1]
            except ValueError: pass
    return d
from paths import SIM
G=load(SIM+'/cg6/golden/gx_v1_s1.txt')
def bad(suite):
    S=load(f'{SIM}/vec/sim_{suite}.txt')
    return sorted(i for (s,i) in S if s==suite and S[(s,i)]!=G.get((s,i))), sorted(i for (s,i) in S if s==suite)
def gen(suite,i):
    return subprocess.run([SIM+'/vec/cg6vec','gen',suite,'1','1',str(i)],capture_output=True,text=True).stdout.split('\n')
if __name__=='__main__':
    suite=sys.argv[1]
    b,alls=bad(suite); b=set(b)
    c=Counter(); ex={}
    for i in alls:
        out=gen(suite,i)
        rop=[int(l.split()[2],16) for l in out if l.startswith('W 0108')][-1]
        k=((rop>>24)&3,(rop>>22)&3,(rop>>30)&3,i in b)
        c[k]+=1; ex.setdefault(k,[]).append(i)
    for k in sorted(c): print(f"polyg {k[0]} attr {k[1]} plane {k[2]} {'DIFF' if k[3] else 'ok  '}: {c[k]:3d}  e.g. {ex[k][:8]}")
