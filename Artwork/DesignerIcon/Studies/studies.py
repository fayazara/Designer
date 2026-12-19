import bpy as b, numpy as np, os
from math import *
from mathutils import Vector
root=os.path.dirname(os.path.abspath(__file__))
def material(name,col,rough,metal=0,coat=0):
 m=b.data.materials.new(name);m.use_nodes=True
 bs=m.node_tree.nodes.get('Principled BSDF')
 for k,v in [('Base Color',(*col,1)),('Metallic',metal),('Roughness',rough),('Coat Weight',coat),('Coat Roughness',.18)]:bs.inputs[k].default_value=v
 return m,bs
def shell(name,outline,profile,mat):
 rings=[[(x,y,z) for x,y in outline(offset)] for offset,z in profile]
 n=len(rings[0]);end=(len(rings)-1)*n
 faces=[tuple(reversed(range(n)))]
 for i in range(0,end,n):
  for j in range(n):
   a=i+j;c=i+(j+1)%n;faces.append((a,c,c+n,a+n))
 faces.append(tuple(range(end,end+n)))
 mesh=b.data.meshes.new(name);mesh.from_pydata(sum(rings,[]),[],faces);mesh.update()
 obj=b.data.objects.new(name,mesh);s.collection.objects.link(obj);mesh.materials.append(mat)
 for f in mesh.polygons:f.use_smooth=f.loop_total==4
 return obj
def square(off):
 for i in range(384):
  a=i*tau/384;x,y=cos(a),sin(a);k=(2-off)/(abs(x)**4.6+abs(y)**4.6)**(1/4.6)
  yield x*k,y*k
def bevel(bottom,top,lo,hi,off=0):
 return [(off+rad*(1-cos(a)),z+rad*sin(a)) for z,rad,sign in [(bottom+lo,lo,-1),(top-hi,hi,1)] for a in np.linspace(min(0,sign*pi/2),max(0,sign*pi/2),13)]
def aim(obj,loc):
 obj.location=loc;obj.rotation_euler=(-Vector(loc)).to_track_quat('-Z','Y').to_euler()
def light(name,loc,power,w,h,color):
 d=b.data.lights.new(name,'AREA');d.shape='RECTANGLE';d.size=w;d.size_y=h;d.energy=power;d.color=color
 obj=b.data.objects.new(name,d);s.collection.objects.link(obj);aim(obj,loc)
def resin(name,color,rough=.46,trans=0,coat=0):
 m,bs=material(name,color,rough,0,coat)
 bs.inputs['Transmission Weight'].default_value=trans
 bs.inputs['Specular IOR Level'].default_value=.32 if not trans else .55
 return m
def tile(name,w,bottom,top,r,mat,x=0,y=0,angle=0,ratio=1):
 obj=shell(name,lambda off:square(2-w+off),bevel(bottom,top,r,r),mat)
 obj.location=(x,y,0);obj.rotation_euler.z=radians(angle);obj.scale.y=ratio
 return obj
def dot(name,x,y,z,r,mat,height=.09):
 def circle(off):
  for a in np.arange(96)*tau/96:yield (r-off)*cos(a),(r-off)*sin(a)
 obj=shell(name,circle,bevel(z,z+height,height*.38,height*.47),mat);obj.location.xy=(x,y)
 return obj
def line(name,points,r,mat):
 data=b.data.curves.new(name,'CURVE');data.dimensions='3D';data.bevel_depth=r;data.bevel_resolution=8;data.use_fill_caps=True
 sp=data.splines.new('POLY');sp.points.add(len(points)-1)
 for node,p in zip(sp.points,points):node.co=(*p,1)
 obj=b.data.objects.new(name,data);s.collection.objects.link(obj);data.materials.append(mat)
 return obj
def key():
 base=resin('Case',(.012,.16,.73) if vivid else (.017,.017,.02),.38,.08,.12)
 tile('Housing',2,-.61,-.07,.235,base)
 tile('Switch recess',1.84,-.25,-.024,.096,ink)
 edge=resin('Translucent skirt',(.04,.48,1) if vivid else (.09,.093,.101),.23,.45,.25)
 shell('Keycap skirt',square,[(.22,-.06),(.21,.02),(.22,.09),(.33,.29),(.37,.33),(.42,.35)],edge)
 face=resin('Soft keycap',(.82,.93,1) if vivid else (.039,.039,.043),.49,.06)
 cap=tile('Key surface',1.615,.13,.398,.132,face)
 mark=resin('Legend',(.009,.069,.3) if vivid else (.68,.7,.72),.46)
 before=set(s.objects)
 # Inset a continuous arc into the key surface.
 arc=[(cos(t)*1.04,sin(t)*1.04-.48,.39) for t in np.linspace(0,pi,129)]
 line('Path',arc,.073,mark)
 line('Tangent',[(-.98,.56,.39),(.98,.56,.39)],.034,mark)
 for x in [-1,1]:
  dot('Control point',x,.56,.38,.114,mark,.063)
  tile('End point',.184,.375,.455,.039,mark,1.04*x,-.48)
 tile('Node',.207,.375,.46,.042,mark,0,.56)
 for obj in set(s.objects)-before:
  if obj.type=='CURVE':
   b.context.view_layer.objects.active=obj
   obj.select_set(True);b.ops.object.convert(target='MESH');obj=b.context.object;obj.select_set(False)
  cutter=obj.copy();s.collection.objects.link(cutter)
  for poly in obj.data.polygons:poly.use_smooth=True
  mod=cap.modifiers.new('Engraving','BOOLEAN');mod.operation='DIFFERENCE';mod.object=cutter
  cutter.hide_render=True;cutter.hide_set(True)
  obj.location.z-=.083 if obj.name.startswith(('Path','Tangent')) else .07
  if obj.name.startswith('Control point'):obj.location.z+=.028
  if obj.name.startswith('Tangent'):obj.location.z+=.054
  if obj.name.startswith(('Node','End point')):obj.location.z-=.001
def stack():
 colors=[(.99,.15,.042),(.67,.049,.52),(.039,.29,1)] if vivid else [(.075,.082,.11),(.27,.3,.36),(.82,.87,.96)]
 for i,c in enumerate(colors):
  z=(i-1)*.34;x=(i-1)*.403;y=(1-i)*.19;angle=(1-i)*13
  mat=resin('Tinted glass '+str(i),c,.22,.47,.36)
  tile('Artboard '+str(i+1),1.33,z-.133,z+.133,.122,mat,x,y,angle,1.17)
  frost=resin('Etched face '+str(i),c,.39,.29,.12)
  tile('Frosted centre',1.243,z+.087,z+.139,.025,frost,x,y,angle,1.18)
  for m in (mat,frost):
   nodes=m.node_tree.nodes;link=m.node_tree.links.new
   shader=nodes.get('Principled BSDF');out=nodes.get('Material Output')
   clear=nodes.new('ShaderNodeBsdfTransparent')
   mix=nodes.new('ShaderNodeMixShader');mix.inputs[0].default_value=.13 if m==mat else .45
   link(shader.outputs[0],mix.inputs[1]);link(clear.outputs[0],mix.inputs[2]);link(mix.outputs[0],out.inputs[0])
   shader.inputs['Transmission Weight'].default_value=.76 if m==mat else .48
   shader.inputs['Coat Weight'].default_value=.54
def curve():
 face=resin('Soft touch case',(.89,.88,.82) if vivid else (.022,.022,.026),.56)
 tile('Drawing surface',2,-.42,.02,.212,face)
 rubber=resin('Moulded spline',(.013,.015,.023) if vivid else (.49,.5,.54),.61)
 accents=[resin('Apricot',(1,.15,.022)),resin('Azure',(.022,.27,1))]
 pts=np.array([[-1.17,-.81,.2],[.69,-.81,.2],[-.69,.81,.2],[1.17,.81,.2]])
 line('Rubber spline',[(1-t)**3*pts[0]+3*t*(1-t)**2*pts[1]+3*t*t*(1-t)*pts[2]+t**3*pts[3] for t in np.linspace(0,1,160)],.157,rubber)
 for i,(x,y,z) in enumerate(pts[::3]):
  line('Handle',[(x,y,.09),(-x*.52,y,.09)],.034,rubber)
  dot('Handle end',-x*.52,y,.048,.107,rubber,.095)
  dot('Pivot',x,y,.022,.326,ink,.24)
  dot('Anchor',x,y,.19,.301,accents[i],.235)
for concept,model in [('Keycap',key),('Artboards',stack),('Bezier',curve)]:
 for vivid in (False,True):
  name=concept+('-Colour' if vivid else '-Dark')
  b.ops.wm.read_factory_settings(use_empty=True)
  s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=32;s.cycles.use_denoising=True
  s.render.resolution_x=s.render.resolution_y=1024;s.render.film_transparent=True
  s.view_settings.view_transform='AgX';s.view_settings.look='AgX - Medium High Contrast'
  s.world=b.data.worlds.new('Studio');s.world.color=(.41,.43,.49)
  ink=resin('Midnight',(.006,.007,.013),.53)
  model()
  light('Softbox',(-4,3,6),520,4,5,(1,.97,.94))
  light('Edge',(4,4,2),330,4,.85,(.79,.87,1))
  light('Bounce',(-2,-4,3),140,4,4,(.84,.92,1))
  b.ops.object.camera_add();s.camera=b.context.object;aim(s.camera,(0,-4,14));s.camera.data.type='ORTHO';s.camera.data.ortho_scale=4.78
  s.render.filepath='//'+name+'.png'
  for area in b.context.screen.areas:
   if area.type=='VIEW_3D':
    area.spaces.active.region_3d.view_perspective='CAMERA'
    area.spaces.active.overlay.show_overlays=False
  b.context.preferences.filepaths.save_version=0
  b.ops.wm.save_as_mainfile(filepath=os.path.join(root,name+'.blend'))
  b.ops.render.render(write_still=True)
