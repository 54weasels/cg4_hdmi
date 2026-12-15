from tmview import records
from tecmodel import s32
R=[r for r in records() if r['vt'] not in (4,5)]
def normed(m):
    t=(m>>23)&0x1ff
    return not (t==0 or t==0x1ff)
def fit(model):
    ok=0; bad=[]
    for r in R:
        (am,ae),(bm,be),(cm,ce)=r['a'],r['b'],r['c']
        got=model(s32(am),ae,s32(bm),be,r['neg'])
        if got==(cm,ce): ok+=1
        else: bad.append(r['i'])
    return ok,bad
def mk(kbits, rnd):
    def model(a,ea,b,eb,neg):
        ta=(a>>(32-kbits))<<(32-kbits); tb=(b>>(32-kbits))<<(32-kbits)
        P=ta*tb*(-1 if neg else 1)
        if P==0: return (0,0)
        e=ea+eb-8; sh=24
        # normalise: largest precision, M fits in 32 bits and is byte-normalised
        def q(sh):
            if sh<=0: return P<<(-sh)
            if rnd=='floor': return P>>sh
            if rnd=='half': return (P+(1<<(sh-1)))>>sh
            if rnd=='trunc': return -((-P)>>sh) if P<0 else P>>sh
        # move sh by bytes until q fits and is normalised
        while True:
            v=q(sh)
            if v>=2**31 or v<-2**31: sh+=8; e+=1; continue
            if not normed(v & 0xffffffff) and sh>=8: sh-=8; e-=1; continue
            break
        return (v & 0xffffffff, e & 15)
    return model
for k in (32,31,30,28,26,24,23,22,20,18,16):
    for rnd in ('floor','half','trunc'):
        ok,bad=fit(mk(k,rnd))
        print(k,rnd,ok,'of',len(R), bad[:8])

def mul2(normon):
    def model(a,ea,b,eb,neg):
        P=a*b
        if P==0: return (0,0)
        e0=ea+eb-8
        for d in range(-4,5):
            sh=24+8*d
            k=max(sh,16)
            m=(P>>k)<<(k-sh)
            if neg: m=-m
            if normon=='neg': chk=m
            else: chk=(P>>k)<<(k-sh)
            if -2**31<=chk<2**31:
                return (m & 0xffffffff, (e0+d) & 15)
        return None
    return model
print()
for nm in ('neg','pos'):
    ok,bad=fit(mul2(nm)); print('mul2',nm,ok,'of',len(R),bad[:12])
