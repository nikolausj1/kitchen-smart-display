"""Decimate a bottom-crew animal's Meshy GLB and re-bake its albedo (run inside Blender, background).

  /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
      --python scripts/aquarium/decimate_creature_mesh.py -- art-src/aquarium/creatures/crayfish/mesh 16000 1024

Reads <dir>/meshy/model.glb, joins it, welds it (Meshy splits at every atlas seam), decimates a copy by collapse to
about the target triangle count, unwraps the copy afresh and bakes the full mesh's base colour onto it with Cycles
(selected to active), as decimate_fish_mesh.py does for the fish. Writes <dir>/lod.obj (glTF axes: y up) and
<dir>/lod_albedo.png. pack_creature_assets.py takes it from there (orientation, cutting, bone labels).
"""
import sys
from pathlib import Path

import bpy

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
src = Path(args[0]).resolve()
target = int(args[1]) if len(args) > 1 else 16000
size = int(args[2]) if len(args) > 2 else 1024

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=str(src / "meshy" / "model.glb"))
meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
for o in bpy.context.scene.objects:
    o.select_set(False)
for o in meshes:
    o.select_set(True)
bpy.context.view_layer.objects.active = meshes[0]
if len(meshes) > 1:
    bpy.ops.object.join()
high = bpy.context.view_layer.objects.active
bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
high.name = "high"
before = len(high.data.polygons)

low = high.copy()
low.data = high.data.copy()
low.name = "low"
bpy.context.scene.collection.objects.link(low)
for o in bpy.context.scene.objects:
    o.select_set(False)
bpy.context.view_layer.objects.active = low
low.select_set(True)
bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
bpy.ops.mesh.remove_doubles(threshold=0.0002)
bpy.ops.object.mode_set(mode="OBJECT")
m = low.modifiers.new("dec", "DECIMATE")
m.decimate_type = "COLLAPSE"
m.ratio = min(1.0, target / max(1, len(low.data.polygons)))
m.use_collapse_triangulate = True
bpy.ops.object.modifier_apply(modifier=m.name)
tri = low.modifiers.new("tri", "TRIANGULATE")
bpy.ops.object.modifier_apply(modifier=tri.name)
after = len(low.data.polygons)

while low.data.uv_layers:
    low.data.uv_layers.remove(low.data.uv_layers[0])
low.data.uv_layers.new(name="UVMap")
bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
bpy.ops.uv.smart_project(angle_limit=1.15, island_margin=0.006, area_weight=0.0, scale_to_bounds=True)
bpy.ops.object.mode_set(mode="OBJECT")
if low.data.has_custom_normals:
    bpy.ops.mesh.customdata_custom_splitnormals_clear()
bpy.ops.object.shade_smooth()

lowmat = bpy.data.materials.new("lowmat")
lowmat.use_nodes = True
low.data.materials.clear()
low.data.materials.append(lowmat)
tex = lowmat.node_tree.nodes.new("ShaderNodeTexImage")
lowmat.node_tree.nodes.active = tex

scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.samples = 4
scene.cycles.device = "CPU"
bk = scene.render.bake
bk.use_selected_to_active = True
bk.use_cage = False
dims = max(high.dimensions)
bk.cage_extrusion = dims * 0.006
bk.max_ray_distance = dims * 0.03
bk.margin = 8
for o in bpy.context.scene.objects:
    o.select_set(False)
high.select_set(True)
low.select_set(True)
bpy.context.view_layer.objects.active = low

img = bpy.data.images.new("lod_albedo", size, size, alpha=False)
tex.image = img
bk.use_pass_direct = False
bk.use_pass_indirect = False
bk.use_pass_color = True
bpy.ops.object.bake(type="DIFFUSE")
img.filepath_raw = str(src / "lod_albedo.png")
img.file_format = "PNG"
img.save()

for o in bpy.context.scene.objects:
    o.select_set(False)
low.select_set(True)
bpy.context.view_layer.objects.active = low
bpy.ops.wm.obj_export(filepath=str(src / "lod.obj"), export_selected_objects=True, export_materials=False,
                      export_normals=True, export_uv=True, forward_axis="NEGATIVE_Z", up_axis="Y")
print(f"decimate: {before} -> {after} triangles, baked {size} px -> {src / 'lod.obj'} (dims {tuple(round(d, 3) for d in high.dimensions)})")
