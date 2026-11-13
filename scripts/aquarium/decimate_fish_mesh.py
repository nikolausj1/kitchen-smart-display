"""Decimate a fish's Meshy OBJ for the school and re-bake its textures (run inside Blender, background).

  /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
      --python scripts/aquarium/decimate_fish_mesh.py -- art-src/aquarium/fish/tetra/mesh/obj 0.14 1024

Reads <dir>/fish.obj (with Image_0.png albedo, Image_1.png ORM, normal.png), makes a copy decimated by
collapse to the given ratio (symmetric about the fish's midplane, so both flanks keep the same density),
unwraps the copy afresh (Meshy's atlas is hundreds of tiny islands: decimating through it tears them, the
flank shows cracks of the atlas padding) and bakes the high mesh onto it with Cycles, selected to active:
the albedo, the ORM map (baked through the same colour path) and a tangent-space normal map (the high
mesh's shape and its own normal map). Writes <dir>/fish_lod.obj, fish_lod_albedo.png, fish_lod_orm.png,
fish_lod_normal.png. pack_fish_assets.py uses them instead of fish.obj when they exist.
"""
import sys
from pathlib import Path

import bpy

args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
src = Path(args[0]).resolve()
ratio = float(args[1]) if len(args) > 1 else 0.15
size = int(args[2]) if len(args) > 2 else 1024
# round 4: an optional output prefix (fish_tv for the cheaper .appleTV level of detail)
prefix = args[3] if len(args) > 3 else "fish_lod"

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.wm.obj_import(filepath=str(src / "fish.obj"))
high = [o for o in bpy.context.scene.objects if o.type == "MESH"][0]
high.name = "high"
before = len(high.data.polygons)

# the low copy, decimated
low = high.copy()
low.data = high.data.copy()
low.name = "low"
bpy.context.scene.collection.objects.link(low)
for o in bpy.context.scene.objects:
    o.select_set(False)
bpy.context.view_layer.objects.active = low
low.select_set(True)
# the Meshy export is split at every atlas seam: weld it first, or each triangle is its own island
bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
bpy.ops.mesh.remove_doubles(threshold=0.0002)
bpy.ops.object.mode_set(mode="OBJECT")
welded = len(low.data.vertices)
m = low.modifiers.new("dec", "DECIMATE")
m.decimate_type = "COLLAPSE"
m.ratio = ratio * before / max(1, len(low.data.polygons))
m.use_collapse_triangulate = True
m.use_symmetry = True
m.symmetry_axis = "Y"   # the OBJ midplane (OBJ z, the fish side axis, imports as Blender y)
bpy.ops.object.modifier_apply(modifier=m.name)
tri = low.modifiers.new("tri", "TRIANGULATE")
bpy.ops.object.modifier_apply(modifier=tri.name)
after = len(low.data.polygons)

# a fresh unwrap for the low mesh
while low.data.uv_layers:
    low.data.uv_layers.remove(low.data.uv_layers[0])
low.data.uv_layers.new(name="UVMap")
bpy.ops.object.mode_set(mode="EDIT")
bpy.ops.mesh.select_all(action="SELECT")
bpy.ops.uv.smart_project(angle_limit=1.15, island_margin=0.006, area_weight=0.0, scale_to_bounds=True)
bpy.ops.object.mode_set(mode="OBJECT")
# the imported custom normals do not survive the decimation (they bake as blotches): plain smooth normals
if low.data.has_custom_normals:
    bpy.ops.mesh.customdata_custom_splitnormals_clear()
bpy.ops.object.shade_smooth()

# the low mesh's own material: an image texture node the bake writes into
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
bk.cage_extrusion = 0.006
bk.max_ray_distance = 0.03
bk.margin = 8

for o in bpy.context.scene.objects:
    o.select_set(False)
high.select_set(True)
low.select_set(True)
bpy.context.view_layer.objects.active = low

# the high mesh's material: find its base colour image node
hmat = high.data.materials[0]
nodes = hmat.node_tree.nodes
bsdf = next(n for n in nodes if n.type == "BSDF_PRINCIPLED")
base_link = next((l for l in hmat.node_tree.links if l.to_socket == bsdf.inputs["Base Color"]), None)
base_img = base_link.from_node if base_link else None


def bake(kind, name, colorspace="sRGB", image_path=None):
    img = bpy.data.images.new(name, size, size, alpha=False)
    img.colorspace_settings.name = colorspace
    tex.image = img
    if image_path is not None and base_img is not None:
        base_img.image = bpy.data.images.load(str(image_path))
        base_img.image.colorspace_settings.name = "sRGB"
    if kind == "DIFFUSE":
        bk.use_pass_direct = False
        bk.use_pass_indirect = False
        bk.use_pass_color = True
    bpy.ops.object.bake(type=kind)
    img.filepath_raw = str(src / (name + ".png"))
    img.file_format = "PNG"
    img.save()


bake("DIFFUSE", prefix + "_albedo", image_path=src / "Image_0.png")
bake("DIFFUSE", prefix + "_orm", image_path=src / "Image_1.png")
bake("NORMAL", prefix + "_normal", colorspace="Non-Color")

# export the low mesh alone
for o in bpy.context.scene.objects:
    o.select_set(False)
low.select_set(True)
bpy.context.view_layer.objects.active = low
bpy.ops.wm.obj_export(filepath=str(src / (prefix + ".obj")), export_selected_objects=True, export_materials=False,
                      export_normals=True, export_uv=True, forward_axis="NEGATIVE_Z", up_axis="Y")
print(f"decimate: {before} -> {after} triangles (welded to {welded} vertices) (ratio {ratio}), re-baked at {size} px -> {src / (prefix + '.obj')}")
