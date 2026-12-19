from PIL import Image,ImageDraw,ImageFont,ImageFilter,ImageChops
import math,random
K=3
random.seed(4)
def field(w,h,fn,noise=0):
 im=Image.new('RGB',(w*K,h*K));d=im.load()
 for j in range(h*K):
  y=j/K
  for i in range(w*K):
   c=fn(i/K,y)
   v=random.gauss(0,noise) if noise else 0
   d[i,j]=tuple(int(a+v) for a in c)
 return im
def gray(x):return (x,)*3
def coords(points):return [(int(x*K),int(y*K)) for x,y in points]
def font(name,size,index=0):return ImageFont.truetype('/System/Library/Fonts/'+name,int(size*K),index=index)
def lettering(im,xy,word,f,color,width):
 mask=Image.new('L',(1800,480));ImageDraw.Draw(mask).text((0,0),word,font=f,fill=255,anchor='lt')
 mask=mask.crop(mask.getbbox());mask=mask.resize((int(width*K),round(mask.height*width*K/mask.width)),Image.Resampling.LANCZOS)
 im.paste(color,coords([xy])[0],mask)
colors=['#66a33d','#f0c837','#f5842a','#e04048','#ac4388','#3187d8']
key=field(434,434,lambda x,y:gray(18+23*math.exp(-((x-110)/293)**2-(y/295)**2)+4*x/434),.75)
pen=ImageDraw.Draw(key);ink='#535353'
def stroke(pts,w=10):
 pen.line(coords(pts),ink,width=w*K,joint='curve')
 for x,y in pts:
  pen.ellipse(coords([(x-w/2,y-w/2),(x+w/2,y+w/2)]),fill=ink)
stroke([(44,44),(150,69),(172,122),(122,172),(69,150),(44,44)])
stroke([(44,44),(90,90)])
pen.ellipse(coords([(84,84),(115,115)]),outline=ink,width=10*K)
stroke([(122,172),(139,189),(189,139),(172,122)])
lettering(key,(47,347),'DESIGNER',font('Avenir Next.ttc',70,7),'#505050',340)
key.save('Legend.png')
def frame(x,y):
 if x>=489 and 128<=y<218:return tuple(bytes.fromhex(colors[int((y-128)/15)][1:]))
 return gray(16+45*math.exp(-((x-94)/151)**2-((y-37)/185)**2)+9*math.exp(-((x-430)/153)**2-((y-387)/150)**2))
frame=field(512,512,frame,.7);frame.save('Band.png')
def crt(x,y):
 t=(x-200)/200
 v=6+14*math.exp(-t*t*3-((y-324)/82)**2)
 if y<181-36*t*t:v+=55-38*y/181
 v*=min(1,.52+.04*min(x,400-x,y,316-y))
 return (v,v,v+1)
screen=field(400,316,crt,.7)
alpha=Image.new('L',screen.size)
lettering(alpha,(32,54),'>',font('Menlo.ttc',60,1),255,31)
lettering(alpha,(78,51),'DESIGNER',font('Menlo.ttc',53,0),255,250)
ImageDraw.Draw(alpha).rectangle(coords([(335,87),(365,93)]),255)
for blur,level in [(13,.19),(4,.34),(1.3,.34),(.45,1)]:
 mask=alpha.filter(ImageFilter.GaussianBlur(blur*K)).point(lambda a:int(a*level))
 screen=ImageChops.add(screen,Image.composite(Image.new('RGB',screen.size,(83,225,45)),Image.new('RGB',screen.size),mask))
for j in range(0,316*K,8):
 ImageDraw.Draw(screen,'RGBA').line([(0,j),(400*K,j)],(0,0,0,20),width=2)
screen.save('Terminal.png')
case=field(512,512,lambda x,y:(199-18*y/512+5*(1-x/512),188-16*y/512+5*(1-x/512),165-17*y/512+5*(1-x/512)),5)
case.save('Sand.png')
badge=Image.new('RGB',(192,192));d=ImageDraw.Draw(badge)
for i,c in enumerate(colors):d.rectangle((0,i*32,192,i*32+31),c)
badge.save('Badge.png')
