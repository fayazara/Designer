from PIL import Image,ImageDraw,ImageFont,ImageFilter,ImageChops,ImageOps
import random,math,os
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
def spot(im,x,y,w,h,c):
 mask=Image.radial_gradient('L').point(lambda a:round(255*(1-max(0,1-(a/180)**2)**2))).resize((2*w*K,2*h*K))
 tile=ImageOps.colorize(ImageOps.invert(mask),'black',c)
 overlay=layer(512,512,0).crop((0,0,*im.size))
 overlay.paste(tile,box((x-w,y-h)))
 return ImageChops.add(im,overlay)
key=grad(430,430,31,17)
key=spot(key,125,12,339,300,(20,20,21))
key=spot(key,375,270,213,184,(8,8,9))
mask=Image.new('L',key.size);d=ImageDraw.Draw(mask)
def stroke(points,w=12):
 d.line([box(p) for p in points],255,width=w*K,joint='curve')
 for x,y in points:
  d.ellipse(box((x-w/2,y-w/2,x+w/2,y+w/2)),fill=255)
stroke([(109,39),(47,128),(76,176),(142,176),(171,128),(109,39),(109,104)])
d.ellipse(box((91,101,127,137)),outline=255,width=12*K)
d.rounded_rectangle(box((68,170,150,205)),radius=7*K,outline=255,width=12*K)
font=ImageFont.truetype(os.path.expanduser('~/Library/Fonts/Allo-Bold.otf'),K*100,index=0)
txt=Image.new('L',(1500,300));ImageDraw.Draw(txt).text((0,0),'DESIGNER',font=font,anchor='lt',fill=255)
txt=txt.crop(txt.getbbox());txt=txt.resize((round(txt.width*36*K/txt.height),36*K),Image.Resampling.LANCZOS)
nib=mask.crop(mask.getbbox()).resize((96*K,128*K),Image.Resampling.LANCZOS)
mask.paste(0,(0,0,*mask.size))
mask.paste(nib,box((42,40)))
mask.paste(txt,box((42,350)))
key=bloom(key,mask,[(32,(0,76,145)),(12,(0,85,154)),(4,(0,92,162)),(1.5,(14,73,120))])
key.paste((208,247,255),mask=mask);grain(key,2.3,9);key.save('Legend.png')
case=grad(512,512,46,14)
case=spot(case,114,26,259,244,(63,62,61))
case=spot(case,500,316,102,137,(24,24,24))
case=spot(case,243,482,164,39,(0,84,128))
case=spot(case,39,315,42,162,(0,38,69))
case=spot(case,468,299,40,131,(0,25,44))
grain(case,4.3,73)
well=layer(512,512,(6,6,9))
well=spot(well,256,478,205,21,(12,166,226))
well=spot(well,35,295,17,201,(1,98,147))
well=spot(well,477,294,17,201,(1,85,132))
stroke=Image.new('L',well.size)
ImageDraw.Draw(stroke).rounded_rectangle(box((30,30,482,482)),radius=93*K,outline=255,width=2*K)
fade=Image.linear_gradient('L').resize(well.size).point(lambda x:min(255,max(0,(x-36)*1.65)))
well=bloom(well,ImageChops.multiply(stroke,fade),[(5,(0,73,110)),(.5,(27,140,197))])
well.save('Well.png')
strip=layer(512,512,'black');d=ImageDraw.Draw(strip)
for i,c in enumerate(['#88ff47','#ffeb42','#ff8726','#ff355a','#df45ff','#369cff']):
 d.rectangle(box((488,128+i*15,512,143+i*15)),fill=c)
for r,scale in [(19,.85),(6,.44)]:
 case=ImageChops.add(case,strip.filter(ImageFilter.GaussianBlur(r*K)).point(lambda a:a*scale))
case.paste(strip,box((0,0)),strip.convert('L').point(lambda a:255 if a else 0))
case.save('Band.png')
