import bpy as b, os
from math import *
from mathutils import Vector
root=os.path.dirname(os.path.abspath(__file__))
def color(label,c,finish=.48):
 m=b.data.materials.new(label);m.use_nodes=True
 n=m.node_tree.nodes;link=m.node_tree.links.new
 bs=n.get('Principled BSDF')
 bs.inputs['Roughness'].default_value=finish
 if type(c)==str:
  t=n.new('ShaderNodeTexImage');t.location=(-450,0)
  t.image=b.data.images.load(os.path.join(root,c+'.png'));t.image.pack()
  uv=n.new('ShaderNodeTexCoord');uv.location=(-690,0)
  link(uv.outputs['Generated'],t.inputs[0])
  link(t.outputs[0],bs.inputs['Emission Color']);bs.inputs['Emission Strength'].default_value=1
  bs.inputs['Base Color'].default_value=(0,0,0,1)
  bs.inputs['Specular IOR Level'].default_value=.005
 else:
  bs.inputs['Base Color'].default_value=(*c,1)
 return m
def edge(label,low,high):
 m=color(label,(0,0,0));n=m.node_tree.nodes;link=m.node_tree.links.new
 uv=n.new('ShaderNodeTexCoord');uv.location=(-900,0)
 split=n.new('ShaderNodeSeparateXYZ');split.location=(-660,0)
 link(uv.outputs['Generated'],split.inputs[0])
 ramp=n.new('ShaderNodeValToRGB');ramp.location=(-450,0)
 link(split.outputs['Y'],ramp.inputs[0])
 for e,c in zip(ramp.color_ramp.elements,[low,high]):e.color=(*[(x/255)**2.2 for x in c],1)
 em=n.new('ShaderNodeEmission');link(ramp.outputs[0],em.inputs[0]);link(em.outputs[0],n.get('Material Output').inputs[0])
 return m
def rounded(w,h,r,y,z):
 return [(sx*(w/2-r)+r*cos(a),y+sy*(h/2-r)+r*sin(a),z)
 for i,(sx,sy) in enumerate([(1,1),(-1,1),(-1,-1),(1,-1)]) for a in [pi/2*(i+j/47) for j in range(48)]]
def loft(name,rows,face):
 verts=[];faces=[];mats=[];N=192
 for i,(w,h,r,y,z,m) in enumerate(rows):
  verts.extend(rounded(w,h,r,y,z))
  if i:
   for j in range(N):
    a=(i-1)*N+j;c=(i-1)*N+(j+1)%N
    faces.append((a,c,c+N,a+N));mats.append(m)
 faces.append(tuple(range(len(verts)-N,len(verts))));mats.append(face)
 mesh=b.data.meshes.new(name);mesh.from_pydata(verts,[],faces);mesh.update()
 obj=b.data.objects.new(name,mesh);s.collection.objects.link(obj)
 unique=list(dict.fromkeys(mats))
 for m in unique:mesh.materials.append(m)
 for f,m in zip(mesh.polygons,mats):f.material_index=unique.index(m);f.use_smooth=f.loop_total==4
 return obj
def lamp(pos,power,w,h):
 d=b.data.lights.new('Silk','AREA');d.shape='RECTANGLE';d.size=w;d.size_y=h;d.energy=power
 obj=b.data.objects.new('Silk',d);s.collection.objects.link(obj);obj.location=pos;obj.rotation_euler=(-Vector(pos)).to_track_quat('-Z','Y').to_euler()
name='BlueKey'
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=36;s.cycles.use_denoising=True
s.render.resolution_x=s.render.resolution_y=1024
s.render.film_transparent=True;s.view_settings.view_transform='Standard'
s.world=b.data.worlds.new('Studio');s.world.color=(.32,.32,.32)
dark=color('Recess',(.003,.003,.003))
base=edge('Bottom lip',(69,69,71),(14,14,15))
rim=edge('Chamfer',(25,25,26),(119,119,121))
glint=edge('Key highlight',(48,48,51),(101,101,106))
ice=edge('Backlight',(56,164,255),(7,13,24))
shade=edge('Falloff',(14,65,129),(6,6,7))
side=edge('Switch wall',(9,12,18),(7,7,8))
band=color('Textured housing','Band')
loft('Housing',[(504,506,110,-3,-29,base),(512,512,114,0,-23,base),(512,492,114,10,-8,base),(511,490,113,11,-6,dark),(511,489,113,11.5,-2,rim),(508,486,112,11.5,0,rim),(442,430,79,9,0,band),(439,427,77,9,-2,ice),(436,424,76,9,-6,shade)],shade)
loft('Switch',[(434,421,75,10,-5,side),(432,418,74,12,2,side),(430,412,73,21,16,side),(428,410,72,21,18,glint)],color('Blue phosphor','Legend'))
lamp((-350,520,540),630000,550,320);lamp((240,-440,310),112000,380,170)
b.ops.object.camera_add(location=(0,0,900));s.camera=b.context.object;s.camera.data.type='ORTHO';s.camera.data.ortho_scale=636;s.camera.data.clip_end=1600
s.render.filepath='//'+name+'-render.png'
for area in b.context.screen.areas:
 if area.type=='VIEW_3D':
  area.spaces.active.region_3d.view_perspective='CAMERA'
  area.spaces.active.overlay.show_overlays=False
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=os.path.join(root,name+'.blend'))
b.ops.render.render(write_still=True)