import bpy as b, numpy as np,os
from math import *
from mathutils import Vector
root=os.path.dirname(os.path.abspath(__file__))
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene;s.render.engine='CYCLES';s.cycles.samples=64;s.cycles.use_denoising=True
s.render.resolution_x=s.render.resolution_y=1024;s.render.film_transparent=True
s.view_settings.view_transform='Standard'
s.world=b.data.worlds.new('Studio');s.world.color=(.25,.26,.31)
def mat(label,c,metal,rough,coat=0):
 m=b.data.materials.new(label);m.use_nodes=True
 p=m.node_tree.nodes.get('Principled BSDF')
 for name,val in [('Base Color',(*c,1)),('Metallic',metal),('Roughness',rough),('Coat Weight',coat),('Coat Roughness',.22)]:p.inputs[name].default_value=val
 return m
steel=mat('Gunmetal',(.25,.275,.33),.94,.27)
chrome=mat('Bright cut',(.53,.56,.61),.96,.19)
rubber=mat('Soft touch',(.009,.01,.016),.18,.44,.12)
black=mat('Black lacquer',(.009,.009,.014),.37,.23,.34)
ink=mat('Ink',(.001,.001,.003),0,.65)
def mesh(name,verts,faces,m,parent=None):
 data=b.data.meshes.new(name);data.from_pydata(verts,[],faces);data.update()
 obj=b.data.objects.new(name,data);s.collection.objects.link(obj);obj.parent=parent;data.materials.append(m)
 for f in data.polygons:f.use_smooth=len(f.vertices)==4
 return obj
def rings(name,loops,m,parent):
 n=len(loops[0]);end=(len(loops)-1)*n
 faces=[tuple(reversed(range(n)))]
 for i in range(0,end,n):
  for j in range(n):
   a=i+j;c=i+(j+1)%n;faces.append((a,c,c+n,a+n))
 faces.append(tuple(range(end,end+n)))
 return mesh(name,sum(loops,[]),faces,m,parent)
canvas=mat('Cutting mat',(0,0,0),0,.6)
nodes=canvas.node_tree.nodes;link=canvas.node_tree.links.new
uv=nodes.new('ShaderNodeTexCoord');uv.location=(-750,0)
tex=nodes.new('ShaderNodeTexImage');tex.location=(-500,0);tex.image=b.data.images.load(root+'/Mat.png');tex.image.pack()
link(uv.outputs['Generated'],tex.inputs[0])
p=nodes['Principled BSDF'];link(tex.outputs[0],p.inputs['Emission Color']);p.inputs['Emission Strength'].default_value=.99;p.inputs['Specular IOR Level'].default_value=.003
def sq(r,z):
 return [(r*x,r*y,z) for a in np.arange(512)*tau/512 for k in [(abs(cos(a))**4.9+abs(sin(a))**4.9)**(-1/4.9)] for x,y in [(cos(a)*k,sin(a)*k)]]
base=rings('Blueprint',[sq(1.98,-.12),sq(2,-.09)]+[sq(1.94+.06*cos(a),-.06+.06*sin(a)) for a in np.linspace(0,pi/2,18)],canvas,None)
trim=mat('Glazed rim',(.009,.23,.78),.18,.33)
base.data.materials.append(trim)
for f in base.data.polygons:
 if f.index<512*11:f.material_index=1
b.ops.object.empty_add();pen=b.context.object;pen.name='Fountain pen';pen.location=(.565,0,.06);pen.scale=(1.06,.81,.96);pen.rotation_euler=(.17,0,radians(-38))
def turn(name,profile,m):
 return rings(name,[[(r*cos(a),y,-r*sin(a)) for a in np.arange(128)*tau/128] for y,r in profile],m,pen)
turn('Feed',[(.12,.018),(.55,.126),(.79,.121)],black)
turn('Ferrule',[(.675,.14),(.68,.162),(.69,.17),(.74,.17),(.752,.154)],steel)
turn('Bright rim',[(.683,.164),(.69,.172),(.7,.172)],chrome)
turn('Grip',[(.735,.153),(.746,.16),(.766,.167),(.83,.16),(.99,.151),(1.12,.157),(1.2,.174),(1.24,.18)],black)
turn('Collar',[(1.21,.174),(1.22,.185),(1.24,.189),(1.3,.189),(1.307,.18)],steel)
for y in [1.222,1.283]:
 turn('Turned line',[(y,.188),(y+.004,.191),(y+.011,.191),(y+.014,.188)],chrome)
turn('Barrel',[(1.30,.177),(1.31,.19),(1.35,.196),(1.62,.20),(1.96,.192),(2.15,.176),(2.18,.166)],rubber)
turn('End cap',[(2.16,.17),(2.17,.177),(2.19,.174),(2.21,.16),(2.226,.12),(2.23,.01)],steel)
def stroke(name,points,r,m):
 data=b.data.curves.new(name,'CURVE');data.dimensions='3D';data.bevel_depth=r;data.bevel_resolution=5;data.use_fill_caps=True
 sp=data.splines.new('POLY');sp.points.add(len(points)-1)
 for node,pt in zip(sp.points,points):node.co=(*pt,1)
 obj=b.data.objects.new(name,data);s.collection.objects.link(obj);obj.parent=pen;data.materials.append(m)
stroke('Clip',[(.045,2.18,.158),(.047,2.13,.209),(.05,2.05,.222),(.05,1.56,.222),(.05,1.53,.195)],.021,steel)
def surface(x,y):return .012+.182*y-.86*x*x+.035*sin(y*4)
def width(y):return np.interp(y,[0,.4,.43,.46,.63,.7],[.018,.242,.251,.232,.153,.145])
ys=np.linspace(0,.70,141)
blade=mesh('Curved nib',[(x,y,surface(x,y)) for y in ys for x in np.linspace(-width(y),width(y),65)],[(i,i+1,i+66,i+65) for j in range(140) for i in range(j*65,j*65+64)],steel,pen)
mod=blade.modifiers.new('Gauge','SOLIDIFY');mod.thickness=.026
mod=blade.modifiers.new('Polished edges','BEVEL');mod.width=.009;mod.segments=4;mod.limit_method='ANGLE'
for sign in (-1,1):
 for offset,r,m in [(.008,.006,chrome),(.043,.005,chrome),(.061,.003,ink)]:
  stroke('Engraving',[(x,y,surface(x,y)+.002) for y in ys if width(y)>offset+.009 for x in [sign*(width(y)-offset)]],r,m)
stroke('Slit',[(0,y,surface(0,y)+.003) for y in ys if y<.395],.016,ink)
def ball(name,loc,scale,m):
 b.ops.mesh.primitive_uv_sphere_add(segments=48,ring_count=24);obj=b.context.object;obj.name=name;obj.parent=pen;obj.location=loc;obj.scale=scale;obj.data.materials.append(m)
 for f in obj.data.polygons:f.use_smooth=True
ball('Breather rim',(0,.393,surface(0,.393)),(.062,.062,.015),chrome)
ball('Breather',(0,.393,surface(0,.393)+.009),(.05,.05,.012),ink)
ball('Point',(0,0,.009),(.024,.034,.021),chrome)
def lamp(loc,power,w,h):
 d=b.data.lights.new('Softbox','AREA');d.shape='RECTANGLE';d.size=w;d.size_y=h;d.energy=power
 obj=b.data.objects.new('Softbox',d);s.collection.objects.link(obj);obj.location=loc;obj.rotation_euler=(Vector((1,.45,0))-Vector(loc)).to_track_quat('-Z','Y').to_euler()
lamp((.4,.9,5),72,1.7,2.8);lamp((-3,3,4),330,2,5);lamp((4,-1,3),160,.45,5);lamp((1,5,2),140,4,1)
b.ops.object.camera_add(location=(0,0,14));s.camera=b.context.object;s.camera.data.type='ORTHO';s.camera.data.ortho_scale=4.94
s.render.filepath='//Raw.png'
for area in b.context.screen.areas:
 if area.type=='VIEW_3D':
  area.spaces.active.region_3d.view_perspective='CAMERA'
  area.spaces.active.overlay.show_overlays=False
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=root+'/VectorD.blend')
b.ops.render.render(write_still=True)

base.hide_render=True
s.render.filepath='//Pen.png'
b.ops.render.render(write_still=True)
