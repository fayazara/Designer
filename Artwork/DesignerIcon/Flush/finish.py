from PIL import Image,ImageFilter,ImageChops,ImageDraw,ImageOps
im=Image.open('BlueKey-render.png').convert('RGBA')
def solid():return Image.new('RGBA',im.size)
def glow(layer,amount,r):
 a=layer.getchannel('A')
 rgb=ImageChops.multiply(layer.convert('RGB'),Image.merge('RGB',(a,a,a)))
 rgb=rgb.filter(ImageFilter.GaussianBlur(r))
 a=a.filter(ImageFilter.GaussianBlur(r))
 return Image.merge('RGBa',(*rgb.split(),a)).convert('RGBA').point([*range(256)]*3+[round(i*amount) for i in range(256)])
result=solid()
for offset,blur,alpha in [(26,28,.53),(10,8,.68)]:
 sh=solid()
 sh.putalpha(im.getchannel('A').filter(ImageFilter.GaussianBlur(blur)).point(lambda x:x*alpha))
 result.alpha_composite(sh,(0,offset))
result.alpha_composite(im)
band=solid()
band.paste(im.crop((892,308,920,449)),(892,308))
for r,k in [(28,.56),(10,.53)]:
 light=glow(band,k,r)
 result.alpha_composite(light)
result.save('BlueKey.png')
