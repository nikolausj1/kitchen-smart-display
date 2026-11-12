"""Decimate a reef creature's Meshy GLB and re-bake its textures (run inside Blender, background).

  /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
      --python scripts/aquarium/decimate_reef_mesh.py -- art-src/aquarium/reef/bta_rose/mesh 12000 1024 [--strip]

Reads <dir>/meshy/model.glb, welds it (Meshy splits every atlas seam), decimates by collapse to the
target triangle count, unwraps the low copy afresh (Meshy's atlas is hundreds of islands that tear when
decimated through) and bakes the high mesh onto it with Cycles, selected to active: albedo (colour
pass only), roughness and a tangent-space normal map (the high shape plus its own normal map). Writes
<dir>/lod/reef_lod.obj (up +Y), albedo.png, roughness.png, normal.png and preview.png (Eevee,
three-quarter view). `--strip` leaves u > 0.92 empty for procedural parts. Same idea as the fish worker's decimate_fish_mesh.py, for a creature that has no
midplane and comes as a GLB.
"""
import math
import sys
from pathlib import Path

import bpy
import mathutils

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
src = Path(args[0]).resolve()
target = int(args[1]) if len(args) > 1 else 12000
size = int(args[2]) if len(args) > 2 else 1024
strip = "--strip" in args
out = src / "lod"
out.mkdir(parents=True, exist_ok=True)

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
for o in list(bpy.context.scene.objects):
    if o is not high:
        bpy.data.objects.remove(o, do_unlink=True)
high.name = "high"
before = sum(len(p.vertices) - 2 for p in high.data.polygons)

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
bpy.ops.mesh.remove_doubles(threshold=0.0005)
bpy.ops.object.mode_set(mode="OBJECT")
cur = sum(len(p.vertices) - 2 for p in low.data.polygons)
if cur > target:
    m = low.modifiers.new("dec", "DECIMATE")
    m.decimate_type = "COLLAPSE"
    m.ratio = target / cur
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
bpy.ops.uv.smart_project(angle_limit=1.15, island_margin=0.004, area_weight=0.0, scale_to_bounds=True)
bpy.ops.object.mode_set(mode="OBJECT")
# keep a free strip at the right edge (u > 0.92): pack_reef_assets.py paints it flat white there, for the
# procedural parts that share the creature's one material (hybrid anemones)
if strip:
    for lp in low.data.uv_layers.active.data:
        lp.uv.x *= 0.92
if low.data.has_custom_normals:
    bpy.ops.mesh.customdata_custom_splitnormals_clear()
bpy.ops.object.shade_smooth()

lowmat = bpy.data.materials.new("lowmat")
lowmat.use_nodes = True
low.data.materials.clear()
low.data.materials.append(lowmat)
tex = lowmat.node_tree.nodes.new("ShaderNodeTexImage")
lowmat.node_tree.nodes.active = tex

dims = high.dimensions
scale = max(dims)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.samples = 4
scene.cycles.device = "CPU"
bk = scene.render.bake
bk.use_selected_to_active = True
bk.use_cage = False
bk.cage_extrusion = 0.004 * scale
bk.max_ray_distance = 0.02 * scale
bk.margin = 8
for o in bpy.context.scene.objects:
    o.select_set(False)
high.select_set(True)
low.select_set(True)
bpy.context.view_layer.objects.active = low


def bake(kind, name, colorspace="sRGB"):
    img = bpy.data.images.new(name, size, size, alpha=False)
    img.colorspace_settings.name = colorspace
    tex.image = img
    if kind == "DIFFUSE":
        bk.use_pass_direct = False
        bk.use_pass_indirect = False
        bk.use_pass_color = True
    bpy.ops.object.bake(type=kind)
    img.filepath_raw = str(out / (name + ".png"))
    img.file_format = "PNG"
    img.save()
    return img


albedo = bake("DIFFUSE", "albedo")
bake("ROUGHNESS", "roughness", "Non-Color")
bake("NORMAL", "normal", "Non-Color")

for o in bpy.context.scene.objects:
    o.select_set(False)
low.select_set(True)
bpy.context.view_layer.objects.active = low
bpy.ops.wm.obj_export(filepath=str(out / "reef_lod.obj"), export_selected_objects=True, export_materials=False,
                      export_normals=True, export_uv=True, forward_axis="NEGATIVE_Z", up_axis="Y")

# preview: the low mesh with its baked albedo, three-quarter view, Eevee
high.hide_render = True
nt = lowmat.node_tree
bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
tex.image = albedo
nt.links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
bsdf.inputs["Roughness"].default_value = 0.45
scene.render.engine = "BLENDER_EEVEE"
scene.render.resolution_x = scene.render.resolution_y = 768
scene.world = bpy.data.worlds.new("w")
scene.world.color = (0.25, 0.25, 0.25)
c = low.matrix_world @ (sum((mathutils.Vector(b) for b in low.bound_box), mathutils.Vector()) / 8)
cam = bpy.data.objects.new("cam", bpy.data.cameras.new("cam"))
scene.collection.objects.link(cam)
d = scale * 2.2
cam.location = c + mathutils.Vector((0, -d * math.cos(0.6), d * math.sin(0.6)))
cam.rotation_euler = (c - cam.location).to_track_quat("-Z", "Y").to_euler()
scene.camera = cam
sun = bpy.data.objects.new("sun", bpy.data.lights.new("sun", "SUN"))
sun.data.energy = 3
sun.rotation_euler = (0.6, 0.2, 0.4)
scene.collection.objects.link(sun)
scene.render.filepath = str(out / "preview.png")
bpy.ops.render.render(write_still=True)
print(f"decimate_reef: {before} -> {after} triangles, dims {tuple(round(v, 3) for v in dims)}, baked {size} px -> {out}")
