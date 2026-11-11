"""Convert a Meshy GLB fish into SceneKit-ready USDZ and OBJ, plus a turnaround.

Run with headless Blender (5.2):
    /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
        --python scripts/aquarium/convert_fish_mesh.py -- <in.glb> <out_dir> [--nose auto|+x|-x|+y|-y]

Output (in out_dir):
    fish.usdz                    USDZ with textures embedded
    obj/fish.obj, fish.mtl, textures
    turnaround.png               2x2 Eevee render (left side, top, front, three-quarter)
    convert_report.json          axis decisions, triangle count, dimensions

Conventions (SceneKit space): nose along +X, up +Y, the bounding box centred on the
origin, full length (snout to caudal tip) = 1 unit. Inside Blender the fish is
oriented nose +X, up +Z, and the exporters convert Z-up to Y-up (X unchanged).

Nose direction ("auto"): the long horizontal axis is the body axis; the end whose
last 25 percent has the larger median sideways distance from the midplane is the
head (fins are thin vertical sheets, so the caudal end scores low). Check the
turnaround and override with --nose if it is wrong.
"""
import json
import math
import sys
from pathlib import Path

import bpy
import mathutils

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
if len(argv) < 2:
    sys.exit("usage: ... -- in.glb out_dir [--nose auto|+x|-x|+y|-y]")
GLB, OUT = Path(argv[0]), Path(argv[1])
NOSE = argv[argv.index("--nose") + 1] if "--nose" in argv else "auto"
OUT.mkdir(parents=True, exist_ok=True)
report = {"input": str(GLB)}

# --- clean scene and import ------------------------------------------------
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=str(GLB))
meshes = [o for o in bpy.context.scene.objects if o.type == "MESH"]
bpy.ops.object.select_all(action="DESELECT")
for o in meshes:
    o.select_set(True)
bpy.context.view_layer.objects.active = meshes[0]
if len(meshes) > 1:
    bpy.ops.object.join()
fish = bpy.context.view_layer.objects.active
# unparent (glTF may add an empty root) keeping the world transform, then apply
bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
for o in list(bpy.context.scene.objects):
    if o is not fish:
        bpy.data.objects.remove(o, do_unlink=True)
fish.name = "Fish"
me = fish.data
report["triangles"] = sum(len(p.vertices) - 2 for p in me.polygons)
report["vertices"] = len(me.vertices)


def verts():
    return [v.co.copy() for v in me.vertices]


def bbox(vs):
    mn = mathutils.Vector((min(v.x for v in vs), min(v.y for v in vs), min(v.z for v in vs)))
    mx = mathutils.Vector((max(v.x for v in vs), max(v.y for v in vs), max(v.z for v in vs)))
    return mn, mx


vs = verts()
mn, mx = bbox(vs)
ext = mx - mn
report["imported_extent_xyz"] = [round(e, 4) for e in ext]

# --- orientation ------------------------------------------------------------
if NOSE == "auto":
    axis = 0 if ext.x >= ext.y else 1          # body axis (horizontal, longest)
    side = 1 - axis                            # across-body horizontal axis
    lo, hi = mn[axis], mx[axis]
    span = hi - lo

    mid_side = (mn[side] + mx[side]) / 2

    def end_thickness(at_hi):
        # median sideways distance from the midplane over the last 25 percent: fins
        # are thin vertical sheets (near zero), so the fleshy head end scores higher
        # even when a spread caudal fin is wider than the head
        cut = hi - 0.25 * span if at_hi else lo + 0.25 * span
        sel = sorted(abs(v[side] - mid_side) for v in vs
                     if (v[axis] >= cut if at_hi else v[axis] <= cut))
        return sel[len(sel) // 2] if sel else 0.0

    t_hi, t_lo = end_thickness(True), end_thickness(False)
    sign = 1 if t_hi > t_lo else -1
    NOSE = ("+" if sign > 0 else "-") + "xy"[axis]
    report["end_thickness"] = {"hi": round(t_hi, 4), "lo": round(t_lo, 4)}
report["nose_axis_in_import"] = NOSE
# rotate about Z so that the nose points to +X
yaw = {"+x": 0.0, "-x": math.pi, "+y": -math.pi / 2, "-y": math.pi / 2}[NOSE]
# glTF imports use quaternion rotation mode, so rotate the mesh data directly
me.transform(mathutils.Matrix.Rotation(yaw, 4, "Z"))
me.update()

# centre and normalise length
vs = verts()
mn, mx = bbox(vs)
centre = (mn + mx) / 2
length = mx.x - mn.x
s = 1.0 / length
for v in me.vertices:
    v.co = (v.co - centre) * s
me.update()
vs = verts()
mn, mx = bbox(vs)
report["final_extent_blender_xyz"] = [round(e, 4) for e in (mx - mn)]
report["final_extent_scenekit_xyz"] = [round((mx - mn).x, 4), round((mx - mn).z, 4),
                                       round((mx - mn).y, 4)]

# --- textures out of the GLB ------------------------------------------------
tex_dir = OUT / "obj"
tex_dir.mkdir(exist_ok=True)
for img in bpy.data.images:
    if img.source != "FILE" and not img.packed_file:
        continue
    name = bpy.path.clean_name(img.name)
    if not name.lower().endswith((".png", ".jpg", ".jpeg")):
        name += ".png"
    path = tex_dir / name
    img.filepath_raw = str(path)
    img.file_format = "PNG" if name.lower().endswith(".png") else "JPEG"
    img.save()
    if img.packed_file:
        img.unpack(method="REMOVE")
    img.filepath = str(path)
report["textures"] = sorted(p.name for p in tex_dir.glob("*.png"))

# --- export -----------------------------------------------------------------
bpy.ops.object.select_all(action="DESELECT")
fish.select_set(True)
bpy.ops.wm.obj_export(filepath=str(tex_dir / "fish.obj"), export_selected_objects=True,
                      forward_axis="NEGATIVE_Z", up_axis="Y", export_materials=True,
                      path_mode="RELATIVE", export_triangulated_mesh=True)
bpy.ops.wm.usd_export(filepath=str(OUT / "fish.usdz"), selected_objects_only=True,
                      export_materials=True, convert_orientation=True,
                      export_global_forward_selection="NEGATIVE_Z",
                      export_global_up_selection="Y", export_textures_mode="NEW")

# --- turnaround -------------------------------------------------------------
scene = bpy.context.scene
scene.render.engine = "BLENDER_EEVEE"
scene.render.resolution_x = scene.render.resolution_y = 1024
scene.render.film_transparent = False
scene.view_settings.view_transform = "Standard"
world = bpy.data.worlds.new("Grey")
world.use_nodes = True
bgn = world.node_tree.nodes["Background"]
bgn.inputs[0].default_value = (0.42, 0.42, 0.42, 1)
bgn.inputs[1].default_value = 1.0
scene.world = world
sun = bpy.data.objects.new("Key", bpy.data.lights.new("Key", "SUN"))
sun.data.energy = 2.5
sun.data.angle = math.radians(25)
sun.rotation_euler = (math.radians(40), math.radians(10), math.radians(30))
scene.collection.objects.link(sun)
cam = bpy.data.objects.new("Cam", bpy.data.cameras.new("Cam"))
cam.data.type = "ORTHO"
cam.data.ortho_scale = 1.15
scene.collection.objects.link(cam)
scene.camera = cam

views = {
    "left": ((0, 3, 0), (math.radians(90), 0, math.radians(180))),  # from +Y: nose left
    "top": ((0, 0, 3), (0, 0, 0)),
    "front": ((3, 0, 0), (math.radians(90), 0, math.radians(90))),
    "three_quarter": ((2.0, -2.0, 1.2), None),
}
tiles = []
for name, (loc, rot) in views.items():
    cam.location = loc
    if rot is None:
        d = mathutils.Vector((0, 0, 0)) - mathutils.Vector(loc)
        cam.rotation_euler = d.to_track_quat("-Z", "Y").to_euler()
    else:
        cam.rotation_euler = rot
    p = OUT / f"_view_{name}.png"
    scene.render.filepath = str(p)
    bpy.ops.render.render(write_still=True)
    tiles.append(p)

# compose 2x2 with Blender's image API (no PIL inside Blender)
W = 1024
sheet = bpy.data.images.new("turn", W * 2, W * 2, alpha=False)
px = [0.0] * (W * 2 * W * 2 * 4)
for i, p in enumerate(tiles):
    im = bpy.data.images.load(str(p))
    src = list(im.pixels)
    ox, oy = (i % 2) * W, (1 - i // 2) * W   # Blender images are bottom-up
    for row in range(W):
        a = row * W * 4
        b = ((oy + row) * W * 2 + ox) * 4
        px[b:b + W * 4] = src[a:a + W * 4]
sheet.pixels = px
sheet.filepath_raw = str(OUT / "turnaround.png")
sheet.file_format = "PNG"
sheet.save()
for p in tiles:
    p.unlink()
(OUT / "convert_report.json").write_text(json.dumps(report, indent=2))
print("REPORT", json.dumps(report))
