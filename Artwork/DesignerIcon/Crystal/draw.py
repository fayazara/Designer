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
 out.paste((0,0,0,0),mask=out.getchannel('A').point(lambda v:0 if v else 255))
 out.save(name+'.png')
def inside(d):return ramp(.5-d*S)
def sdf(a,b,r):
 return np.hypot(np.maximum(a+r,0),np.maximum(b+r,0))+np.minimum(np.maximum(a,b)+r,0)-r
def shift(a,dx,dy):return np.roll(a,(round(dy*S),round(dx*S)),(0,1))
# Superelliptic corners with straight runs.
q=np.maximum(u-182,0)/318;w=np.maximum(np.abs(y-500)-182,0)/318
edge=318*((q**2.55+w**2.55)**(1/2.55)-1)
mask=inside(edge)
def blue(X,Y):
 c=grad(Y,[(0,(12,192,251)),(98,(12,192,251)),(450,(17,155,250)),(712,(22,129,250)),(940,(25,109,250)),(1000,(25,109,250))])
 dist=np.minimum(abs((X+125)%250-125),abs((Y+125)%250-125))
 return mix(c,(174,245,255),.206*line(dist,8))
base=blue(x,y)
base=mix(base,(3,78,203),.23*gauss((edge+2)/6)*ramp(y/900))
base=mix(base,(213,252,255),(.68*gauss((edge+4)/3.1)+.2*gauss((edge+7)/12))*ramp(1-y/1100-x/2400))
base+=grain(.62)
clean=base.copy()
t=np.maximum(0,(y-339)/415)
width=8+242*t**1.15
side=(u-width)/1.16
lower=(u-150-106*smooth((922-y)/182))*.91
blade=sdf(side,lower,47)
blade=sdf(blade,339-y,11)
bar=sdf(u-185,908-y,26)
cy=676
hole=np.hypot(x,y-cy)-46
slit=u-(.8+10*t)
cut=np.minimum(hole,np.maximum(slit,y-cy))
shape=sdf(blade,-cut,3)
sil=inside(np.minimum(shape,bar))
shade=0
for spread,dx,dy,opacity in [(42,13,19,.32),(14,6,10,.37),(4,2,5,.27)]:
 shade=1-(1-shade)*(1-shift(blur(sil,spread),dx,dy)*opacity)
base=mix(base,(2,38,144),shade)
mat=base.copy()
def glass(c,d,h=30):
 dy,dx=np.gradient(d)
 dx*=S;dy*=S
 key=ramp(.48-.33*dx-.46*dy)
 opposite=ramp(.43+.42*dx+.43*dy)
 c=mix(c,(0,58,179),.57*gauss((d+h*.55)/(h*.4)))
 c=mix(c,(181,246,255),gauss((d+h*.82)/(h*.6))*(.08+.52*key))
 c=mix(c,(248,255,255),gauss((d+h*.28)/(h*.29))*(.23+key**2+.82*opposite**4))
 c=mix(c,(214,250,255),gauss((d+2.5)/2.8)*(.5+.52*opposite))
 return c
bend=gauss(shape/22)
dy,dx=np.gradient(shape)
X=x*.79-32*dx*S*bend
Y=cy+(y-cy)*.82-32*dy*S*bend+38*(x/240)**2
c=blue(X,Y)
c=mix(c,(213,248,255),.095+.35*gauss((x+78)/126)*gauss((y-598)/287))
c=mix(c,(250,255,255),.42*gauss((x+99+.24*(y-676))/36)*gauss((y-675)/234))
c=mix(c,(0,62,193),.42*gauss((x-97)/95)*gauss((y-801)/204))
c=mix(c,(137,251,255),.56*gauss((y-850+.38*x)/64))
c=mix(c,(0,43,172),.36*gauss((blade+36)/27)*gauss((y-779)/104))
c=mix(c,(231,255,255),.46*gauss((blade+27)/16)*gauss((y-579+x*.33)/110))
c=mix(c,(221,255,255),.58*gauss((y-875+.23*x)/37)*gauss((x-99)/88))
c=glass(c,blade,29)
c=glass(c,-cut,16)
c=mix(c,(251,254,255),.47*gauss((blade+11)/5)*gauss((y-803)/55))
c=mix(c,(235,249,255),.22*gauss((x-117)/18)*gauss((y-633)/68))
c=mix(c,(255,255,255),.63*gauss((blade+5)/3.5)*gauss((y-652)/135))
c=mix(c,(0,60,156),.52*smooth((y-887)/21))
metal=c
base=mix(base,c,inside(shape))
sleeve=grad(x/187,[(-1,(20,86,209)),(-.96,(97,194,255)),(-.8,(220,249,255)),(-.56,(121,200,255)),(-.19,(54,138,246)),(.35,(123,210,255)),(.7,(60,147,249)),(.89,(9,83,206)),(1,(177,220,255))])
sleeve=glass(sleeve+gray(gauss((y-966)/32))*rgb([35,21,0]),bar,25)
sleeve=mix(sleeve,(6,74,191),.77*gauss((y-962)/5))
sleeve=mix(sleeve,(226,254,255),.82*gauss((y-968)/3))
base=mix(base,sleeve,inside(bar))
if N==2048:
 save('Master',base,mask)
 Image.open('Master.png').resize((1024,1024),Image.Resampling.LANCZOS).save('Nib.png')
 save('Blueprint',clean,mask)
 save('Shadow',np.broadcast_to(rgb([2,38,144]),base.shape),mask*shade)
 save('Crystal',metal,inside(shape)*mask)
 save('Collar',sleeve,inside(bar)*mask)
else:save('Nib',base,mask)
