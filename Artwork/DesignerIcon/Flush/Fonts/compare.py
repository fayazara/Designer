from pathlib import Path
import subprocess,sys,tempfile
out=Path(__file__).resolve().parent
src=out.parent
for font in ('Geist-Bold.otf','BerkeleyMono-Bold.ttf','Allo-Bold.otf'):
 name=font.split('-')[0]
 with tempfile.TemporaryDirectory() as d:
  tmp=Path(d)
  code=(src/'print.py').read_text().replace('/System/Library/Fonts/Avenir Next.ttc',str(Path.home()/'Library/Fonts'/font)).replace('235*K','round(txt.width*36*K/txt.height)')
  subprocess.run([sys.executable,'-c',code],cwd=d,check=True)
  (tmp/'blue.py').write_text((src/'blue.py').read_text())
  subprocess.run(['/Applications/Blender.app/Contents/MacOS/Blender','-b','--factory-startup','-t','8','--python-exit-code','1','--python','blue.py'],cwd=d,check=True)
  subprocess.run([sys.executable,src/'finish.py'],cwd=d,check=True)
  for ext in ('.blend','.png'):
   (out/(name+ext)).write_bytes((tmp/('BlueKey'+ext)).read_bytes())
