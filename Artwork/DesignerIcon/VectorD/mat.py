from PIL import Image,ImageDraw,ImageFilter,ImageChops
from math import *
N=2048
im=Image.new('RGB',(N,N))
d=ImageDraw.Draw(im)
for i in range(N):
 t=i/N;d.line((0,i,N,i),tuple(round(a*(1-t)+b*t) for a,b in zip((7,196,250),(24,101,247))))
def pt(x,y):return (round((2+x)*N/4),round((2-y)*N/4))
def path(p,c,w):
 d.line([pt(*a) for a in p],c,width=round(w*N/4),joint='curve')
def node(p,r,c,dot=False):
 x,y=pt(*p);r=round(r*N/4)
 box=(x-r,y-r,x+r,y+r)
 if dot:d.ellipse(box,c)
 else:d.rounded_rectangle(box,r*.18,c)
d=ImageDraw.Draw(im,'RGBA')
for j in range(-7,8):
 a=j/4
 for b in [0,1]:
  path([((a,i) if b else (i,a)) for i in (-2,2)],(255,255,255,41 if j%4==0 else 12),.024 if j%4==0 else .009)
# Two circular cubic segments with their actual tangent points.
k=.552285
A=(-1.19,1.18);B=(-.35,1.18);C=(.83,0);D=(-.35,-1.18);E=(-1.19,-1.18)
u=1.18*k
def bez(a,b,c,d):
 return [tuple((1-t)**3*w+3*t*(1-t)**2*x+3*t*t*(1-t)*y+t**3*z for w,x,y,z in zip(a,b,c,d)) for t in (i/200 for i in range(201))]
up=bez(B,(-.35+u,1.18),(.83,u),C)
down=bez(C,(.83,-u),(-.35+u,-1.18),D)
outline=[A]+up+down+[E,A]

original=im.copy()
im=Image.new('RGBA',im.size)
d=ImageDraw.Draw(im)
d.polygon([pt(*p) for p in outline],(255,255,255,25))
navy='#0755ad';white='#fafdff'
path(outline+[B],white,.114)
for p,q in [(B,(-.35+u,1.18)),(C,(.83,u)),(C,(.83,-u)),(D,(-.35+u,-1.18))]:
 path([p,q],white,.024)
 node(q,.071,navy,True);node(q,.05,white,True)
for p in [A,B,C,D,E]:
 node(p,.107,navy);node(p,.083,white)

original.paste(im,(-round(N*.265/4),0),im)
original.save('Mat.png')
