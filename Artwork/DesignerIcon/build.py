import bpy as b, numpy as np, os
from math import *
from mathutils import Vector
root=os.path.dirname(os.path.abspath(__file__))
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene
s.render.engine='CYCLES'
s.cycles.device='CPU'
s.cycles.samples=48
s.cycles.use_denoising=True
s.render.resolution_x=s.render.resolution_y=1024
s.render.film_transparent=True
s.view_settings.view_transform='Standard'
s.view_settings.look='None'
s.world=b.data.worlds.new('Soft studio')
s.world.color=(.26,.30,.39)
s.render.filepath=os.path.join(root,'Designer.png')
def material(name,col,rough,metal=0,coat=0):
 m=b.data.materials.new(name);m.use_nodes=True
 bs=m.node_tree.nodes.get('Principled BSDF')
 for k,v in [('Base Color',(*col,1)),('Metallic',metal),('Roughness',rough),('Coat Weight',coat),('Coat Roughness',.18)]:bs.inputs[k].default_value=v
 return m,bs
black,bs=material('Satin graphite',(.024,.031,.041),.34,.54,.13)
ice,surface=material('Opal diffuser',(.55,.75,.91),.34,.08,.3)
rim,r=material('Polished ice',(.32,.57,.8),.14,.22,.55)
r.inputs['Transmission Weight'].default_value=.37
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
shell('Crystal surround',square,bevel(-.34,-.015,.19,.085),rim)
shell('Frosted light panel',square,bevel(-.18,.015,.05,.082,.043),ice)
pts=np.array([[-1.31,1.34],[-.34,-1.49],[.24,-.20],[1.53,.45]])+[0,-.07]
def arrow(off):
 for i,P in enumerate(pts):
  u=pts[i-1]-P;v=pts[(i+1)%4]-P;u/=np.linalg.norm(u);v/=np.linalg.norm(v)
  angle=acos(u@v);rad=[.18,.147,.145,.147][i];sign=-1 if i==2 else 1
  center=P+(u+v)/np.linalg.norm(u+v)*rad/sin(angle/2)
  start=P+u*rad/tan(angle/2)-center
  a=atan2(start[1],start[0])
  for t in np.linspace(a,a+sign*(pi-angle),33):
   yield center+(rad-sign*off)*np.array([cos(t),sin(t)])
shell('Selection key',arrow,bevel(.16,.55,.061,.087),black)
# Bake a spectral light field into a packed texture, mapped in panel coordinates.
N=1024
y,x=np.mgrid[-2:2:complex(N),-2:2:complex(N)]
dist=10
boundary=np.array(list(arrow(0)))
for a,c in zip(boundary,np.roll(boundary,-1,axis=0)):
 u,v=c-a;t=np.clip(((x-a[0])*u+(y-a[1])*v)/(u*u+v*v),0,1)
 dist=np.minimum(dist,np.hypot(x-a[0]-u*t,y-a[1]-v*t))
h=np.arctan2(y-.18,x+.33)
stops=[(-pi,(.25,.003,1)),(-2.5,(.97,0,1)),(-1.75,(1,0,.21)),(-1.43,(1,.18,.005)),(-1.19,(1,.78,0)),(-.98,(.15,1,.01)),(-.68,(0,1,.44)),(.1,(0,.67,1)),(1.5,(.01,.16,1)),(pi,(.25,.003,1))]
rgb=np.stack([np.interp(h,[t for t,c in stops],[c[i] for t,c in stops]) for i in range(3)],-1)
energy=np.exp(-(dist/.44)**2)*(.88-.34*np.sin(h+.45))
pixels=np.ones((N,N,4),dtype='f');pixels[:,:,:3]=rgb*energy[:,:,None]
im=b.data.images.new('Spectrum',width=N,height=N,float_buffer=True)
im.colorspace_settings.name='Non-Color';im.pixels.foreach_set(pixels.ravel());im.pack()
nodes=ice.node_tree.nodes;link=ice.node_tree.links.new
tex=nodes.new('ShaderNodeTexImage');tex.image=im;tex.location=(-500,0)
coord=nodes.new('ShaderNodeTexCoord');coord.location=(-750,0)
link(coord.outputs['Generated'],tex.inputs[0]);link(tex.outputs[0],surface.inputs['Emission Color']);surface.inputs['Emission Strength'].default_value=1.08
mask=nodes.new('ShaderNodeMath');mask.operation='MAXIMUM';mask.location=(-220,440)
split=nodes.new('ShaderNodeSeparateColor');split.location=(-420,460)
link(tex.outputs[0],split.inputs[0])
link(split.outputs[0],mask.inputs[0]);link(split.outputs[1],mask.inputs[1])
mx=nodes.new('ShaderNodeMath');mx.operation='MAXIMUM';mx.location=(-20,440)
link(mask.outputs[0],mx.inputs[0]);link(split.outputs[2],mx.inputs[1])
mix=nodes.new('ShaderNodeMixRGB');mix.location=(160,460)
mix.inputs[1].default_value=(.47,.75,.98,1);mix.inputs[2].default_value=(.003,.005,.01,1)
link(mx.outputs[0],mix.inputs[0]);link(mix.outputs[0],surface.inputs['Base Color'])
def aim(obj,loc):
 obj.location=loc;obj.rotation_euler=(-Vector(loc)).to_track_quat('-Z','Y').to_euler()
def light(name,loc,power,w,h,color):
 d=b.data.lights.new(name,'AREA');d.shape='RECTANGLE';d.size=w;d.size_y=h;d.energy=power;d.color=color
 obj=b.data.objects.new(name,d);s.collection.objects.link(obj);aim(obj,loc)
light('Silk',(-4,2,6),410,4,5,(.9,.95,1))
light('Edge strip',(3,4,3),230,4,.65,(.76,.87,1))
light('Fill',(-3,-4,2),115,1,4,(.93,.9,1))
b.ops.object.camera_add();s.camera=b.context.object;aim(s.camera,(0,-4.8,14));s.camera.data.type='ORTHO';s.camera.data.ortho_scale=4.72
s.render.filepath='//Designer.png'
for area in b.context.screen.areas:
 if area.type=='VIEW_3D':
  area.spaces.active.region_3d.view_perspective='CAMERA'
  area.spaces.active.overlay.show_overlays=False
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=os.path.join(root,'Designer.blend'))
b.ops.render.render(write_still=True)
