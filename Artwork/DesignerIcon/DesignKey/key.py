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
def line(name,points,r,mat):
 data=b.data.curves.new(name,'CURVE');data.dimensions='3D';data.bevel_depth=r;data.bevel_resolution=8;data.use_fill_caps=True
 sp=data.splines.new('POLY');sp.points.add(len(points)-1)
 for node,p in zip(sp.points,points):node.co=(*p,1)
 obj=b.data.objects.new(name,data);s.collection.objects.link(obj);data.materials.append(mat)
 return obj
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=48;s.cycles.use_denoising=True
s.render.resolution_x=s.render.resolution_y=1024
s.render.film_transparent=True
s.view_settings.view_transform='Standard'
s.world=b.data.worlds.new('Softbox room');s.world.color=(.41,.432,.453)
case=resin('Mist grey',(.66,.69,.715),.49)
white=resin('Porcelain white ABS',(.848,.861,.876),.48)
shadow=resin('Key well',(.019,.02,.024),.73)
ink=resin('Warm grey legends',(.3,.3,.295),.64)
def rounded(core):
 def outline(off):
  for i in range(4):
   for a in np.linspace(i*pi/2,(i+1)*pi/2,48):
    yield core*(1 if i in (0,3) else -1)+(2-core-off)*cos(a),core*(1 if i<2 else -1)+(2-core-off)*sin(a)
 return outline
# Wrap the housing around the switch well with an inner lip.
outer=bevel(-.55,0,.105,.038)
inner=[(.298+.055*sin(a),-.055+.055*cos(a)) for a in np.linspace(0,pi/2,13)]+[(.353,-.28)]
housing=shell('Enclosure',rounded(1.18),outer+inner,case)
housing.data.materials.append(shadow)
for f in housing.data.polygons:
 if f.index>=(len(outer)+10)*192:f.material_index=1
cap=shell('Design key',rounded(1.09),bevel(-.23,.496,.09,.102,.438),white)
cap.scale.y=.958;cap.location.y=-.042
b.ops.object.text_add(location=(-1.255,-1.15,.497))
txt=b.context.object;txt.name='DESIGNER';txt.data.body='DESIGNER'
txt.data.font=b.data.fonts.load('/System/Library/Fonts/HelveticaNeue.ttc')
txt.data.space_character=1.04
txt.data.materials.append(ink)
b.context.view_layer.update()
txt.data.size=.235/txt.dimensions.y
b.ops.object.convert(target='MESH')
# Outline pen tool, printed flush on the cap.
def mark(x,y):
 return (1.105+(x-y)*.084,-1.025+(x+y)*.084,.499)
def stroke(name,points):
 line(name,[mark(x,y) for x,y in points],.014,ink)
stroke('Nib outline',[(0,1.45),(-.95,-.08),(-.55,-.86),(.55,-.86),(.95,-.08),(0,1.45),(0,.41)])
stroke('Breather',[(.22*cos(a),.19+.22*sin(a)) for a in np.linspace(0,tau,60)])
stroke('Collar',[(-.72,-1.25),(.72,-1.25),(.72,-.86),(-.72,-.86),(-.72,-1.25)])
nodes=ink.node_tree.nodes
em=nodes.new('ShaderNodeEmission')
em.inputs[0].default_value=(.345,.355,.36,1)
ink.node_tree.links.new(em.outputs[0],nodes.get('Material Output').inputs[0])
for obj in s.objects:
 if obj.type=='CURVE':obj.visible_shadow=False
light('Overhead',(-1,1,9),690,7,7,(1,.99,.98))
light('Rim',(4,-1,3),70,1,6,(.94,.97,1))
light('Bounce',(-4,-3,3),66,3,5,(1,1,1))
light('Front fill',(0,-6,.3),108,6,3,(.87,.96,1))
b.ops.object.camera_add();s.camera=b.context.object;aim(s.camera,(0,-5.52,14));s.camera.data.type='ORTHO';s.camera.data.ortho_scale=4.94;s.camera.data.shift_y=-.019
s.render.filepath='//DesignKey.png'
for area in b.context.screen.areas:
 if area.type=='VIEW_3D':
  area.spaces.active.region_3d.view_perspective='CAMERA'
  area.spaces.active.overlay.show_overlays=False
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=os.path.join(root,'DesignKey.blend'))
b.ops.render.render(write_still=True)
