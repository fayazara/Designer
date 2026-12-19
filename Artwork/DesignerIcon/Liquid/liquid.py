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
s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=96;s.cycles.use_denoising=True
s.render.resolution_x=s.render.resolution_y=1024
s.render.film_transparent=True;s.cycles.max_bounces=14;s.cycles.transmission_bounces=10
s.view_settings.view_transform='AgX';s.view_settings.look='AgX - Medium High Contrast'
s.world=b.data.worlds.new('Midnight');s.world.color=(.046,.046,.046)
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
grad(base,[(0,(.0003,.0003,.0003)),(1,(.013,.013,.013))],.19)
shell('Canvas',square,bevel(-.23,0,.076,.068),base)
def diamond(off):
 rad=max(.07,.304-off);core=1.27+(.304-off-rad)*sqrt(2)
 for i in range(4):
  a=i*pi/2
  for t in np.linspace(a-pi/4,a+pi/4,40):
   yield core*cos(a)+rad*cos(t),.632*(core*sin(a)+rad*sin(t))
for i,(label,col,trans) in enumerate([('Smoke',.19,.35),('Pearl',.98,.12),('Clear',.98,1)]):
 m=resin(label,(col,)*3,.19 if i==2 else .24,trans,.18)
 bs=m.node_tree.nodes.get('Principled BSDF')
 bs.inputs['IOR'].default_value=1.47
 bs.inputs['Coat Roughness'].default_value=.09
 if i==2:
  n=m.node_tree.nodes;link=m.node_tree.links.new
  geo=n.new('ShaderNodeNewGeometry');geo.location=(-960,0)
  dot=n.new('ShaderNodeVectorMath');dot.operation='DOT_PRODUCT';dot.inputs[1].default_value=(-.75,.64,.14);dot.location=(-740,0)
  link(geo.outputs['Normal'],dot.inputs[0])
  ab=n.new('ShaderNodeMath');ab.operation='ABSOLUTE';ab.location=(-520,0);link(dot.outputs['Value'],ab.inputs[0])
  ramp=n.new('ShaderNodeValToRGB');ramp.location=(-320,0);link(ab.outputs[0],ramp.inputs[0])
  cr=ramp.color_ramp;cr.interpolation='EASE'
  cr.elements[0].position=.16;cr.elements[0].color=(.007,.007,.007,1)
  cr.elements[1].position=.94;cr.elements[1].color=(1.75,1.74,1.72,1)
  cr.elements.new(.52).color=(.08,.074,.07,1)
  side=n.new('ShaderNodeVectorMath');side.operation='DOT_PRODUCT';side.inputs[1].default_value=(1,.12,0);side.location=(-720,-290)
  link(geo.outputs['Normal'],side.inputs[0])
  honey=n.new('ShaderNodeValToRGB');honey.location=(-460,-300);link(side.outputs['Value'],honey.inputs[0])
  honey.color_ramp.elements[0].position=.76
  honey.color_ramp.elements[1].color=(.85,.455,.192,1)
  add=n.new('ShaderNodeMixRGB');add.blend_type='ADD';add.inputs[0].default_value=1
  link(ramp.outputs[0],add.inputs[1]);link(honey.outputs[0],add.inputs[2])
  link(add.outputs[0],bs.inputs['Emission Color']);bs.inputs['Emission Strength'].default_value=1.02
 if i<2:grad(m,[(0,(col*.36,)*3),(1,(col,)*3)],.36)
 z=.07+i*.365
 profile=bevel(0,.236,.076,.116)
 profile.extend([(.116+t*.88,.236+.094*(2*t-t*t)) for t in np.linspace(.015,1,36)])
 board=shell(label,diamond,profile,m)
 board.scale=(.60+i*.082,.60+i*.082,.88)
 board.location=(0,(i-1)*.47-.065,z)
light('Window',(-3,4,4),340,4,3,(1,1,1))
light('Soft strip',(-4,2,1),100,.8,4,(1,1,1))
light('Honey',(4,1,1),38,.48,2,(1,.57,.28))
light('Silver',(3,-4,2),210,4,1,(1,1,1))
b.ops.object.camera_add(location=(0,0,14));s.camera=b.context.object;s.camera.data.type='ORTHO';s.camera.data.ortho_scale=4.96
s.render.filepath='//Liquid.png'
for area in b.context.screen.areas:
 if area.type=='VIEW_3D':
  area.spaces.active.region_3d.view_perspective='CAMERA'
  area.spaces.active.overlay.show_overlays=False
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=os.path.join(root,'Liquid.blend'))
b.ops.render.render(write_still=True)
