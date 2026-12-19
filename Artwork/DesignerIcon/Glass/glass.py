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
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=80;s.cycles.use_denoising=True
s.render.resolution_x=s.render.resolution_y=1024
s.render.film_transparent=True;s.cycles.max_bounces=14;s.cycles.transmission_bounces=10
s.view_settings.view_transform='AgX';s.view_settings.look='AgX - Medium High Contrast'
s.world=b.data.worlds.new('Midnight');s.world.color=(.055,.06,.09)
def square(off):
 for i in range(512):
  a=tau*i/512;x,y=cos(a),sin(a);k=(2-off)/(abs(x)**4.85+abs(y)**4.85)**(1/4.85)
  yield x*k,y*k
def grad(mat,stops,energy):
 n=mat.node_tree.nodes;link=mat.node_tree.links.new
 bs=n.get('Principled BSDF')
 uv=n.new('ShaderNodeTexCoord');uv.location=(-880,0)
 xyz=n.new('ShaderNodeSeparateXYZ');xyz.location=(-670,0)
 link(uv.outputs['Generated'],xyz.inputs[0])
 ramp=n.new('ShaderNodeValToRGB');ramp.location=(-430,0);link(xyz.outputs['Y'],ramp.inputs[0])
 cr=ramp.color_ramp;cr.interpolation='EASE';cr.elements.remove(cr.elements[1])
 for i,(t,c) in enumerate(stops):
  e=cr.elements.new(t) if i else cr.elements[0];e.position=t;e.color=(*c,1)
 link(ramp.outputs[0],bs.inputs['Base Color']);link(ramp.outputs[0],bs.inputs['Emission Color']);bs.inputs['Emission Strength'].default_value=energy
base=resin('Velvet graphite',(.02,.02,.03),.64)
grad(base,[(0,(.002,.002,.004)),(1,(.012,.012,.018))],.19)
shell('Canvas',square,bevel(-.23,0,.076,.055),base)
def diamond(off):
 for i in range(4):
  a=i*pi/2
  for t in np.linspace(a-pi/4,a+pi/4,40):
   yield 1.27*cos(a)+(.304-off)*cos(t),.632*(1.27*sin(a)+(.304-off)*sin(t))
for i,(label,palette,trans) in enumerate([
 ('Ultramarine',[(.038,.013,.32),(.19,.16,1),(.36,.43,1)],.13),
 ('Periwinkle',[(.08,.097,.74),(.49,.61,1),(.75,.87,1)],.6),
 ('Opal',[(.23,.34,.81),(.68,.81,1),(1,1,1)],.8)]):
 face=resin(label+' • etched',palette[1],.415,trans,.06)
 grad(face,list(zip([0,.58,1],palette)),.24 if i<2 else .14)
 rim=resin(label+' • polished edges',palette[1],.082,.77,.42)
 grad(rim,[(0,palette[0]),(.5,palette[1]),(1,palette[2])],.24)
 z=.056+i*.247
 board=shell(label,diamond,bevel(z,z+.145,.039,.067),rim)
 for v in board.data.vertices:v.co.y+=(v.co.z-z-.0725)*.44
 board.location.y=(i-1)*.568
 board.data.materials.append(face)
 board.data.polygons[-1].material_index=1
 board.data.polygons[0].material_index=1
 edge,eb=material(label+' • cut line',palette[2],.19)
 eb.inputs['Emission Color'].default_value=(*palette[2],1)
 eb.inputs['Emission Strength'].default_value=.45 if i==2 else .24
 board.data.materials.append(edge)
 for f in board.data.polygons:
  if 20*160 < f.index <= 21*160:f.material_index=2
porcelain,bs=material('Porcelain',(.94,.98,1),.25)
bs.inputs['Emission Color'].default_value=(.94,.97,1,1)
bs.inputs['Emission Strength'].default_value=1.8
def outline(off):
 for i in range(4):
  a=i*pi/2
  for t in np.linspace(a-pi/4,a+pi/4,32):
   yield 1.133*cos(a)+(.067-off)*cos(t),.632*(1.133*sin(a)+(.067-off)*sin(t))
frame=shell('Selection',outline,[(0,.696),(0,.709),(.006,.717),(.027,.717),(.033,.709),(.033,.696)],porcelain)
import bmesh
bm=bmesh.new();bm.from_mesh(frame.data)
bmesh.ops.delete(bm,geom=[f for f in bm.faces if len(f.verts)>4],context='FACES')
bm.to_mesh(frame.data);bm.free();frame.location.y=.61
for i in range(4):
 a=i*pi/2
 handle=shell('Anchor',lambda off:square(2-.105+off),bevel(.699,.756,.011,.015),porcelain)
 handle.location.xy=(1.17*cos(a),.61+.74*sin(a))


 for v in handle.data.vertices:
  x,y=v.co.xy;v.co.xy=((x-y)*.707,(x+y)*.707*.632)
 handle.rotation_euler.z=0
light('Skylight',(-2,5,5),445,5,3,(.98,.98,1))
light('Reflection',(-3,4,1),90,2,.15,(1,1,1))
light('Blade',(-4,1,1.6),85,.42,5,(.9,.93,1))
light('Edge',(4,-1,2),110,.55,4,(1,.94,.89))
light('Strip',(0,-4,3),42,4,.3,(.59,.69,1))
b.ops.object.camera_add(location=(0,0,14));s.camera=b.context.object;s.camera.data.type='ORTHO';s.camera.data.ortho_scale=4.96
s.render.filepath='//Glass-render.png'
for area in b.context.screen.areas:
 if area.type=='VIEW_3D':
  area.spaces.active.region_3d.view_perspective='CAMERA'
  area.spaces.active.overlay.show_overlays=False
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=os.path.join(root,'Glass.blend'))
b.ops.render.render(write_still=True)
