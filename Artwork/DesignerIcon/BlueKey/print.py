from PIL import Image,ImageDraw,ImageFont,ImageFilter,ImageChops,ImageOps
import random,math
random.seed(15)
K=2
def layer(w,h,c):
 return Image.new('RGB',(w*K,h*K),c)
def box(a):return tuple(int(x*K) for x in a)
def bloom(im,mask,settings):
 for r,c in settings:
  im=ImageChops.add(im,ImageOps.colorize(mask.filter(ImageFilter.GaussianBlur(r*K)),'black',c))
 return im
def grain(im,s,speck):
 data=[]
 for r,g,b in im.get_flattened_data():
  n=round(random.gauss(0,s)+(random.random()**85)*speck)
  data.append((r+n,g+n,b+n))
 im.putdata(data)
def grad(w,h,top,bot):
 im=layer(w,h,0);d=ImageDraw.Draw(im)
 for j in range(h*K):
  v=round(bot+(top-bot)*(1-j/(h*K))**1.6)
  d.line((0,j,w*K,j),(v,v,v+1))
 return im
key=grad(430,412,42,21)
mask=Image.new('L',key.size);d=ImageDraw.Draw(mask)
def stroke(points,w=10):
 d.line([box(p) for p in points],255,width=w*K,joint='curve')
 for x,y in points:
  d.ellipse(box((x-w/2,y-w/2,x+w/2,y+w/2)),fill=255)
stroke([(109,39),(47,128),(76,176),(142,176),(171,128),(109,39),(109,104)])
d.ellipse(box((93,103,125,135)),outline=255,width=10*K)
d.rounded_rectangle(box((69,171,149,203)),radius=7*K,outline=255,width=10*K)
font=ImageFont.truetype('/System/Library/Fonts/Avenir Next.ttc',K*100,index=7)
txt=Image.new('L',(1500,300));ImageDraw.Draw(txt).text((0,0),'DESIGNER',font=font,anchor='lt',fill=255)
txt=txt.crop(txt.getbbox());txt=txt.resize((336*K,50*K),Image.Resampling.LANCZOS)
mask.paste(txt,box((47,319)))
key=bloom(key,mask,[(32,(0,60,156)),(12,(0,70,183)),(4,(0,76,188)),(1.5,(6,70,142))])
key.paste((172,230,255),mask=mask);grain(key,2.3,9);key.save('Legend.png')
case=grad(512,512,89,23)
outline=Image.new('L',case.size);d=ImageDraw.Draw(outline)
d.rounded_rectangle(box((36,30,476,460)),radius=78*K,outline=255,width=6*K)
fade=Image.linear_gradient('L').resize(case.size)
outline=ImageChops.multiply(outline,fade)
pool=Image.new('L',case.size)
ImageDraw.Draw(pool).ellipse(box((182,422,330,485)),fill=255)
case=bloom(case,pool,[(32,(0,39,83)),(14,(0,49,92))])
case=bloom(case,outline,[(24,(0,108,255)),(9,(0,98,246)),(2,(0,145,255))])
grain(case,5.8,76)
strip=layer(512,512,'black');d=ImageDraw.Draw(strip)
for i,c in enumerate(['#88ff47','#ffeb42','#ff8726','#ff355a','#df45ff','#369cff']):
 d.rectangle(box((488,128+i*15,512,143+i*15)),fill=c)
for r,scale in [(19,.85),(6,.44)]:
 case=ImageChops.add(case,strip.filter(ImageFilter.GaussianBlur(r*K)).point(lambda a:a*scale))
case.paste(strip,box((0,0)),strip.convert('L').point(lambda a:255 if a else 0))
case.save('Band.png')
