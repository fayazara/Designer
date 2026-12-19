from PIL import Image,ImageFilter
import numpy as np
import sys
N=int(sys.argv[1]) if len(sys.argv)>1 else 2048
S=N/1240
A=(np.arange(N,dtype='f')+.5-N/2)/S
x,y=A[None,:],A[:,None]+500
u=np.abs(x)
rng=np.random.default_rng(32)
def gauss(t):return np.exp(-t*t)
def ramp(t):return np.clip(t,0,1)
def smooth(t):
 a=ramp(t);return a*a*(3-2*a)
def rgb(c):return np.array(c,dtype='f')
def mix(a,b,t):
 return a+(rgb(b)-a)*ramp(t)[...,None]
def grad(t,stops):
 return np.stack([np.interp(t,[p for p,c in stops],[c[j] for p,c in stops]) for j in range(3)],axis=-1).astype('f')
def gray(t):return t[...,None]
def line(t,w):return ramp(.5+(w/2-np.abs(t))*S)
def blur(a,s):return np.asarray(Image.fromarray(np.uint8(a*255)).filter(ImageFilter.GaussianBlur(s*S)),dtype='f')/255
def grain(s):return gray(rng.normal(0,s,(N,N)).astype('f'))
def save(name,c,a):
 out=Image.fromarray(np.uint8(np.dstack((np.clip(c,0,255),ramp(a)*255))))
 out.save(name+'.png')
def inside(d):return ramp(.5-d*S)
def sdf(a,b,r):
 return np.hypot(np.maximum(a+r,0),np.maximum(b+r,0))+np.minimum(np.maximum(a,b)+r,0)-r
def shift(a,dx,dy):return np.roll(a,(round(dy*S),round(dx*S)),(0,1))
# Superelliptic corners with straight runs.
q=np.maximum(u-182,0)/318;w=np.maximum(np.abs(y-500)-182,0)/318
edge=318*((q**2.55+w**2.55)**(1/2.55)-1)
mask=inside(edge)
base=grad(y,[(0,(8,195,250)),(370,(10,159,251)),(780,(21,119,250)),(1000,(26,92,237))])
base=base+gray(gauss((x+220)/485)*gauss((y-90)/475))*rgb([8,11,6])
for step,thick,strength in [(62.5,1.4,.052),(250,4.4,.156)]:
 grid=np.minimum(abs((x+step/2)%step-step/2),abs((y+step/2)%step-step/2))
 base=mix(base,(204,249,255),line(grid,thick)*strength)
base=mix(base,(0,55,180),.31*gauss((edge+2)/7)*ramp(y/900))
base=mix(base,(213,252,255),(.64*gauss((edge+4)/3.1)+.19*gauss((edge+7)/12))*ramp(.89-y/1080-x/2500))
base+=grain(1.3)
# Nib blank and the silver ferrule.
tip=365
side=(u-(y-tip)*.494)/1.115
lower=(u+(y-845)*.93-242)/1.365
blade=sdf(side,lower,23)
blade=sdf(blade,tip+15-y,7)
bar=sdf(u-186,916-y,13)
sil=inside(np.minimum(blade,bar)) * (y<1020)
clean=base.copy()
for spread,dx,dy,opacity in [(53,18,27,.39),(21,9,17,.49),(7,2,7,.48)]:
 shadow=shift(blur(sil,spread),dx,dy)
 base=mix(base,(2,29,107),shadow*opacity)
# Directional reflections across the crown of the nib.
s=x/(206+.12*(y-775))+.00028*(y-760)
metal=grad(s,[(-1.4,(14,20,39)),(-1.04,(36,44,65)),(-.86,(90,103,130)),(-.71,(69,79,102)),(-.3,(38,44,62)),(.04,(30,35,51)),(.45,(22,26,39)),(.82,(14,18,29)),(.99,(52,63,86)),(1.2,(14,20,33))])
metal+=gray(gauss((y-490+x*.7)/235))*rgb([18,21,25])
metal+=gray(gauss((y-572+x*.79)/115)*gauss((x+70)/240))*rgb([26,29,36])
metal+=gray(gauss((y-856-x*.56)/56))*rgb([7,7,10])
metal+=grain(1.75)
def bevel(c,d):
 dy,dx=np.gradient(d)
 facing=ramp(.49-.44*dx*S-.39*dy*S)
 c=mix(c,(6,11,24),.92*gauss((d+2)/5))
 c=mix(c,(189,214,248),gauss((d+7)/3.9)*(.11+.73*facing**3))
 c=mix(c,(174,208,240),gauss((d+1.4)/1.8)*(.12+.6*facing**4))
 return c
metal=bevel(metal,blade)
# Inlaid lines and a polished breather.
deco=sdf(side+24,lower+34,15)
fade=smooth((y-561)/106)*smooth((919-y)/20)
for i in [0,8]:
 metal=mix(metal,(4,8,19),line(deco+i,3.4)*fade*.86)
 metal=mix(metal,(165,186,216),line(deco+i+2.3,1.8)*fade*.68)
cy=701
r=np.hypot(x,y-cy);angle=np.arctan2(y-cy,x)
slit=u-5.3
hole=r-49
cut=np.minimum(hole,np.maximum(slit,y-cy))
metal=mix(metal,(6,10,21),gauss((cut-4)/6)*.83)
metal=mix(metal,(194,221,255),gauss((cut-2.7)/2)*ramp(.34+.45*np.gradient(cut,axis=1)*S+.38*np.gradient(cut,axis=0)*S))
metal=mix(metal,(3,6,12),inside(cut))
metal=mix(metal,(92,118,153),inside(hole)*gauss((hole+4)/3.5)*ramp(.3-.46*np.sin(angle+.74)))
metal=mix(metal,(23,129,238),inside(r-39)*smooth((y-cy+30)/65))
metal=mix(metal,(76,169,255),inside(r-39)*gauss((r-38)/2)*ramp(np.sin(angle)))
metal=mix(metal,(2,5,10),.8*smooth((y-893)/23))
mat=base.copy()
base=mix(base,metal,inside(blade))
# Lathe-turned nickel. A narrow dark gasket runs below the rim.
sleeve=grad(x/186,[(-1,(41,54,83)),(-.965,(155,174,202)),(-.88,(233,240,255)),(-.73,(161,180,206)),(-.41,(93,108,134)),(-.19,(133,147,166)),(.26,(228,236,249)),(.53,(174,183,201)),(.74,(113,125,149)),(.91,(70,79,101)),(.98,(185,211,246)),(1,(35,41,62))])
sleeve=sleeve+grain(2)+gray(2*np.sin(2.3*y))
sleeve=mix(sleeve,(255,255,255),gauss((bar+5)/3)*.85)
sleeve=mix(sleeve,(31,42,63),gauss(bar/2)*.86)
sleeve=mix(sleeve,(24,30,45),line(y-950,6)*.96)
sleeve=mix(sleeve,(255,255,255),line(y-955,2)*.58)
base=mix(base,sleeve,inside(bar))
base=mix(base,(3,35,110),gauss((edge+1.7)/2.6)*.43*ramp(y/800))
if N==2048:
 save('Master',base,mask)
 Image.open('Master.png').resize((1024,1024),Image.Resampling.LANCZOS).save('Nib.png')
else:save('Nib',base,mask)
if N>1024:
 save('Blueprint',clean,mask)
 shade=1-(mat[:,:,0]-2)/np.maximum(clean[:,:,0]-2,.01)
 save('Shadow',np.broadcast_to(rgb([2,29,107]),base.shape),mask*shade)
 save('Steel',metal,inside(blade)*mask)
 sleeve=mix(sleeve,(3,35,110),gauss((edge+1.7)/2.6)*.43*ramp(y/800))
 save('Collar',sleeve,inside(bar)*mask)
