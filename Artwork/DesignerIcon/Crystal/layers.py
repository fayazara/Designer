import bpy as b,os
root=os.path.dirname(os.path.abspath(__file__))
b.ops.wm.read_factory_settings(use_empty=True)
s=b.context.scene
s.render.engine='CYCLES'
s.cycles.samples=32
s.cycles.use_denoising=False
s.render.resolution_x=s.render.resolution_y=1024
s.render.film_transparent=True
s.view_settings.view_transform='Raw'
s.render.filepath='//Preview.png'
b.ops.object.camera_add(location=(0,0,10))
s.camera=b.context.object;s.camera.data.type='ORTHO';s.camera.data.ortho_scale=12.4
for i,name in enumerate(['Blueprint','Shadow','Crystal','Collar']):
 b.ops.mesh.primitive_plane_add(size=12.4,location=(0,0,i*.05))
 o=b.context.object;o.name=name
 m=b.data.materials.new(name);o.data.materials.append(m);m.use_nodes=True
 n=m.node_tree.nodes;n.clear();link=m.node_tree.links.new
 tex=n.new('ShaderNodeTexImage');tex.location=(-640,0)
 tex.image=b.data.images.load(os.path.join(root,name+'.png'));tex.image.colorspace_settings.name='Non-Color';tex.image.pack()
 tr=n.new('ShaderNodeBsdfTransparent');tr.location=(-220,20)
 em=n.new('ShaderNodeEmission');em.location=(-220,-130)
 link(tex.outputs['Color'],em.inputs['Color'])
 mix=n.new('ShaderNodeMixShader');mix.location=(40,80)
 link(tex.outputs['Alpha'],mix.inputs[0]);link(tr.outputs[0],mix.inputs[1]);link(em.outputs[0],mix.inputs[2])
 out=n.new('ShaderNodeOutputMaterial');out.location=(260,80);link(mix.outputs[0],out.inputs[0])
for a in b.context.screen.areas:
 if a.type=='VIEW_3D':
  a.spaces.active.region_3d.view_perspective='CAMERA'
  a.spaces.active.overlay.show_overlays=False
  a.spaces.active.shading.type='MATERIAL'
b.context.preferences.filepaths.save_version=0
b.ops.wm.save_as_mainfile(filepath=os.path.join(root,'Crystal.blend'))
b.ops.render.render(write_still=True)
