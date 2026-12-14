# raster.py: candidate GX polygon rule (overlapping mode): each row from the leftmost to the
# rightmost pixel of the edges drawn as GX lines on that row
from fractions import Fraction as F
import math
def line_pixels(a, b, xtie='left'):
    (xa,ya),(xb,yb)=a,b
    if xa>xb: xa,ya,xb,yb=xb,yb,xa,ya
    dx=xb-xa; dy=yb-ya
    out=[]
    if dx>=abs(dy):
        for x in range(xa,xb+1):
            if dx==0: out.append((x,ya)); continue
            ex=F(dy*(x-xa),dx)        # offset from ya
            fl=math.floor(ex); fr=ex-fl
            if fr>F(1,2): y=fl+1
            elif fr<F(1,2): y=fl
            else: y=fl if (xtie=='left') == (dy>0) else fl+1   # toward the left end's y
            out.append((x,ya+y))
    else:
        sy=1 if dy>0 else -1
        for k in range(abs(dy)+1):
            ex=F(dx*k,abs(dy))
            out.append((xa+math.floor(ex+F(1,2)), ya+sy*k))
    return out
def fill(pts, clip=None):
    rows={}
    n=len(pts)
    for k in range(n):
        for x,y in line_pixels(pts[k],pts[(k+1)%n]):
            lo,hi=rows.get(y,(x,x)); rows[y]=(min(lo,x),max(hi,x))
    s=set()
    for y,(lo,hi) in rows.items():
        for x in range(lo,hi+1):
            if clip is None or (clip[0]<=x<=clip[2] and clip[1]<=y<=clip[3]): s.add((x,y))
    return s
