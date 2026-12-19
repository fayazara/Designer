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
def solid(name,pts,z,m,r):
 n=len(pts);verts=[(x,y,k) for k in (z-5,z) for x,y in pts]
 faces=[tuple(reversed(range(n))),tuple(range(n,2*n))]+[(i,(i+1)%n,(i+1)%n+n,i+n) for i in range(n)]
 mesh=b.data.meshes.new(name);mesh.from_pydata(verts,[],faces);mesh.update()
 obj=b.data.objects.new(name,mesh);s.collection.objects.link(obj);mesh.materials.append(m)
 mod=obj.modifiers.new('Soft corners','BEVEL');mod.width=r;mod.segments=5
 return obj
def lamp(pos,power,w,h):
 d=b.data.lights.new('Silk','AREA');d.shape='RECTANGLE';d.size=w;d.size_y=h;d.energy=power
 obj=b.data.objects.new('Silk',d);s.collection.objects.link(obj);obj.location=pos;obj.rotation_euler=(-Vector(pos)).to_track_quat('-Z','Y').to_euler()
for name in ['PenKey','Mac']:
 b.ops.wm.read_factory_settings(use_empty=True)
 s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=32;s.cycles.use_denoising=True
 s.render.resolution_x=s.render.resolution_y=1024
 s.render.film_transparent=True;s.view_settings.view_transform='Standard'
 s.world=b.data.worlds.new('Studio');s.world.color=(.32,.32,.32)
 dark=color('Recess',(.003,.003,.003))
 if name=='PenKey':
  trim=color('Black polymer',(.013,.013,.013),.33)
  glint=edge('Top bevel',(10,10,10),(97,97,97))
  reverse=edge('Lower bevel',(54,54,54),(6,6,6))
  band=color('Heritage stripe','Band')
  loft('Enclosure',[(506,506,110,0,-13,trim),(512,512,114,0,-5,trim),(512,512,114,0,-1,trim),(510,510,113,0,0,glint),(464,464,97,0,0,band),(461,461,96,0,-2,reverse),(458,458,95,0,-9,dark)],dark)
  loft('Pen key',[(434,434,87,0,-8,trim),(434,434,87,0,8,trim),(433,433,86,0,10,glint),(430,430,85,0,11,glint)],color('Pad print','Legend'))
 else:
  sand=edge('Warm ivory',(143,133,111),(230,220,198))
  inner=edge('Bezel',(220,209,187),(139,125,101))
  lip=color('Moulded edge',(.39,.32,.22))
  loft('Macintosh',[(504,504,86,0,-24,lip),(512,512,90,0,-13,lip),(512,512,90,0,-6,sand),(503,503,86,0,0,sand),(434,350,77,39,0,color('Speckled ivory','Sand')),(417,334,70,39,-9,inner),(411,328,68,39,-16,dark)],dark)
  loft('CRT',[(404,320,67,39,-14,dark),(400,316,65,39,-9,dark)],color('Green phosphor','Terminal'))
  slot=[(-45,-188),(89,-188),(94,-194),(174,-194),(182,-165),(95,-165),(90,-173),(-55,-173)]
  solid('Slot lip',[(64+(x-64)*1.045,-180+(y+180)*1.28) for x,y in slot],1.7,lip,1.5)
  solid('Floppy drive',slot,3.1,dark,1.2)
  solid('Eject',[(186+2.6*cos(i*pi/24),-191+2.6*sin(i*pi/24)) for i in range(48)],2,dark,.45)
  pts=[(-21,28),(-21,-21),(-8,-9),(2,-29),(12,-24),(2,-5),(20,-5)]
  solid('Badge recess',[(x*1.1-151,y*1.1-177) for x,y in pts],2,lip,1)
  solid('Rainbow pointer',[(x-151,y-177) for x,y in pts],4,color('Six colours','Badge'),1.45)
 lamp((-350,520,540),630000,550,320);lamp((240,-440,310),112000,380,170)
 b.ops.object.camera_add(location=(0,0,900));s.camera=b.context.object;s.camera.data.type='ORTHO';s.camera.data.ortho_scale=636;s.camera.data.clip_end=1600
 s.render.filepath='//'+name+'.png'
 for area in b.context.screen.areas:
  if area.type=='VIEW_3D':
   area.spaces.active.region_3d.view_perspective='CAMERA'
   area.spaces.active.overlay.show_overlays=False
 b.context.preferences.filepaths.save_version=0
 b.ops.wm.save_as_mainfile(filepath=os.path.join(root,name+'.blend'))
 b.ops.render.render(write_still=True)
