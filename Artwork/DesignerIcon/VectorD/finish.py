from PIL import Image,ImageFilter,ImageChops
im=Image.open('Raw.png').convert('RGBA')
pen=Image.open('Pen.png').convert('RGBA')
matte=pen.getchannel('A')
n=im.width
shade=Image.new('L',im.size)
for dx,dy,blur,k in [(3,5,5,.27),(8,17,15,.38)]:
 a=Image.new('L',im.size)
 # Project the shadow away from the point as the barrel rises.
 t=n/1024
 projection=matte.transform(im.size,Image.Transform.AFFINE,(1,dx/320,-dx*t*1.6,0,1+dy/320,-dy*t*1.6),Image.Resampling.BICUBIC)
 a.paste(projection)
 shade=ImageChops.add(shade,a.filter(ImageFilter.GaussianBlur(blur*n/1024)).point(lambda v:v*k))
shade=ImageChops.multiply(shade,ImageChops.invert(matte))
shade=ImageChops.multiply(shade,im.getchannel('A'))
black=Image.new('RGBA',im.size,(0,15,63,0));black.putalpha(shade)
Image.alpha_composite(im,black).save('VectorD.png')
