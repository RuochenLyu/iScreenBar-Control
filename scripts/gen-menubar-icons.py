import math, sys
out = sys.argv[1]
HEAD = '<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18" fill="none">\n'
CLAMP = '  <path d="M7 7V5a.5.5 0 0 1 .5-.5h3a.5.5 0 0 1 .5.5v2z" fill="#000"/>\n'
on = HEAD + CLAMP + '''  <rect x="1" y="6.5" width="16" height="4" rx="2" fill="#000"/>
  <path d="M5 12.75 3.3 15.25M9 12.75l-.6 2.9M13 12.75l.6 2.9" stroke="#000" stroke-width="1.5" stroke-linecap="round"/>
</svg>
'''
off = HEAD + CLAMP + '''  <rect x="1.75" y="7.25" width="14.5" height="2.5" rx="1.25" stroke="#000" stroke-width="1.5"/>
</svg>
'''
def rrect(x0,y0,x1,y1,r,rt=None,n=10):
    # clockwise polygon; rt = (tl,tr,br,bl) radii
    tl,tr,br,bl = rt or (r,r,r,r)
    pts=[]
    def arc(cx,cy,rad,a0):
        if rad==0: pts.append((cx,cy)); return
        for i in range(n+1):
            a=math.radians(a0+90*i/n); pts.append((cx+rad*math.cos(a), cy+rad*math.sin(a)))
    arc(x0+tl,y0+tl,tl,180); arc(x1-tr,y0+tr,tr,270); arc(x1-br,y1-br,br,0); arc(x0+bl,y1-bl,bl,90)
    return pts
def clip(poly,c,sign):
    # keep points where sign*(x-y-c) >= 0
    f=lambda p: sign*(p[0]-p[1]-c)
    res=[]
    for i,p in enumerate(poly):
        q=poly[(i+1)%len(poly)]
        fp,fq=f(p),f(q)
        if fp>=0: res.append(p)
        if (fp>=0)!=(fq>=0):
            t=fp/(fp-fq); res.append((p[0]+t*(q[0]-p[0]), p[1]+t*(q[1]-p[1])))
    return res
def d(poly):
    if len(poly)<3: return ''
    fmt=lambda v: ('%.2f'%v).rstrip('0').rstrip('.')
    return 'M'+' '.join(fmt(x)+' '+fmt(y) for x,y in poly)+'z'
C=0.5                      # slash centre line: x - y = 0.5, through bar centre (9, 8.5)
H=(0.75+1.0)*math.sqrt(2)  # half stroke + 1pt gap, measured along x
outer=rrect(1,6.5,17,10.5,2); inner=rrect(2.5,8,15.5,9,.5)
clamp=rrect(7,4.5,11,7,0,rt=(.5,.5,0,0))
parts=[]
for c,s in ((C-H,-1),(C+H,1)):
    parts.append(d(clip(outer,c,s))+d(clip(inner,c,s)))
    cl=d(clip(clamp,c,s))
    if cl: parts.append(cl)
dis = HEAD + '  <path fill-rule="evenodd" d="'+''.join(parts)+'" fill="#000"/>\n' + \
      '  <path d="M3.5 3l11 11" stroke="#000" stroke-width="1.5" stroke-linecap="round"/>\n</svg>\n'
for n,s in (('on',on),('off',off),('disconnected',dis)):
    open(f'{out}/menubar-icon-{n}.svg','w').write(s)
