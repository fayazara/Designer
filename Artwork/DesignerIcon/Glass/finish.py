from pathlib import Path
from PIL import Image, ImageFilter
import random
root=Path(__file__).parent
im=Image.open(root/'Glass-render.png').convert('RGBA')
rgb=im.convert('RGB').filter(ImageFilter.UnsharpMask(radius=1.5,percent=42,threshold=3))
rng=random.Random(13)
def finish():
 for r,g,b in rgb.getdata():
  noise=rng.gauss(0,1.24 if b<95 else 2.55)
  yield tuple(round((v-32)*1.05+30+noise) for v in (r,g,b))
rgb.putdata(list(finish()))
rgb.putalpha(im.getchannel('A'))
rgb.save(root/'Glass.png')
