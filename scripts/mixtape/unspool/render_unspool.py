"""Render the unspool gag overlay (tape + pencil + their shadows) as transparent PNGs.

    Blender -b --factory-startup --python scripts/mixtape/unspool/render_unspool.py -- \
        --sim SIM_DIR --out FRAMES_DIR [--frames 0:315:1] [--scale 100] [--samples 32]
        [--no-mblur] [--save-blend PATH] [--skip-existing]

SIM_DIR holds tape_strip.pc2 + tape_strip_rest.npy from sim_tape.py. The tape is a
ribbon mesh driven by a Mesh Cache modifier (so Cycles gets deformation motion blur
for free), the pencil is keyframed from unspool_common.pencil_matrix(). Shadows land
on Cycles shadow catchers at the faceplate (Y = 0) and the cassette face, which also
hide whatever passes behind them (tape inside the shell, the pencil tip outside the
hub hole). Output: f_0000.png ... RGBA, straight alpha, Standard view transform.
"""

import math
import os
import sys
import time

import bpy
import numpy as np
from mathutils import Matrix, Vector

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402

FONT = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"


def args():
    a = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []

    def get(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    fr = [int(v) for v in get("--frames", "0:315:1").split(":")]
    return dict(sim=get("--sim"), out=get("--out"), frames=range(*fr), scale=int(get("--scale", "100")),
                samples=int(get("--samples", "32")), mblur="--no-mblur" not in a, blend=get("--save-blend"), skip="--skip-existing" in a)


# ---------------------------------------------------------------------------
def principled(name, color, rough, metallic=0.0, spec=0.5, coat=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1.0)
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metallic
    b.inputs["Specular IOR Level"].default_value = spec
    if coat:
        b.inputs["Coat Weight"].default_value = coat
        b.inputs["Coat Roughness"].default_value = 0.08
    return m, b


def setup_render(o):
    sc = bpy.context.scene
    sc.render.engine = "CYCLES"
    prefs = bpy.context.preferences.addons["cycles"].preferences
    try:
        prefs.compute_device_type = "METAL"
        try:
            prefs.kernel_optimization_level = "OFF"   # background Metal specialisation crashed Blender
        except Exception:  # noqa: BLE001
            pass
        prefs.get_devices()
        for d in prefs.devices:
            d.use = True
        sc.cycles.device = "GPU"
    except Exception as e:  # noqa: BLE001
        print("GPU unavailable, CPU render:", e)
    sc.cycles.samples = o["samples"]
    sc.cycles.use_adaptive_sampling = True
    sc.cycles.use_denoising = True
    sc.cycles.denoiser = "OPENIMAGEDENOISE"
    sc.cycles.denoising_use_gpu = True
    sc.cycles.denoising_quality = "BALANCED"
    sc.cycles.max_bounces = 4
    sc.cycles.glossy_bounces = 2
    sc.cycles.transmission_bounces = 0
    sc.cycles.caustics_reflective = False
    sc.cycles.caustics_refractive = False
    sc.render.film_transparent = True
    sc.render.resolution_x = 1920
    sc.render.resolution_y = 1080
    sc.render.resolution_percentage = o["scale"]
    sc.render.fps = C.FPS
    sc.render.use_motion_blur = o["mblur"]
    sc.render.motion_blur_shutter = 0.5
    sc.render.image_settings.file_format = "PNG"
    sc.render.image_settings.color_mode = "RGBA"
    sc.render.image_settings.color_depth = "8"
    sc.view_settings.view_transform = "Standard"
    sc.view_settings.look = "None"
    sc.frame_start, sc.frame_end = 0, C.N_FRAMES - 1


def setup_camera():
    cam_d = bpy.data.cameras.new("Cam")
    cam_d.lens = C.LENS_MM
    cam_d.sensor_fit = "HORIZONTAL"
    cam_d.sensor_width = C.SENSOR_W_MM
    cam_d.clip_start = 100.0
    cam_d.clip_end = 5000.0
    cam = bpy.data.objects.new("Cam", cam_d)
    bpy.context.scene.collection.objects.link(cam)
    cam.location = (0.0, -C.CAM_DIST, 0.0)
    cam.rotation_euler = (math.radians(90), 0.0, 0.0)
    bpy.context.scene.camera = cam


def setup_world_and_lights():
    w = bpy.data.worlds.new("W")
    bpy.context.scene.world = w
    w.use_nodes = True
    nt = w.node_tree
    bg = nt.nodes["Background"]
    tc = nt.nodes.new("ShaderNodeTexCoord")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    ramp = nt.nodes.new("ShaderNodeValToRGB")
    nt.links.new(tc.outputs["Generated"], sep.inputs[0])
    # direction z (-1..1) -> warm sky above, dim floor below; a bright band up-left
    mr = nt.nodes.new("ShaderNodeMapRange")
    mr.inputs["From Min"].default_value = -1.0
    mr.inputs["From Max"].default_value = 1.0
    nt.links.new(sep.outputs["Z"], mr.inputs["Value"])
    nt.links.new(mr.outputs["Result"], ramp.inputs["Fac"])
    cr = ramp.color_ramp
    cr.elements[0].position = 0.25
    cr.elements[0].color = (0.05, 0.045, 0.04, 1)
    cr.elements[1].position = 0.9
    cr.elements[1].color = (0.80, 0.64, 0.46, 1)
    e = cr.elements.new(0.55)
    e.color = (0.30, 0.24, 0.18, 1)
    nt.links.new(ramp.outputs["Color"], bg.inputs["Color"])
    bg.inputs["Strength"].default_value = 0.7

    # key: warm sun from the upper left, a little in front
    ld = Vector((0.22, 1.0, -0.33)).normalized()       # direction light travels
    sun_d = bpy.data.lights.new("Sun", "SUN")
    sun_d.energy = 3.6
    sun_d.angle = math.radians(4.0)
    sun_d.color = (1.0, 0.87, 0.70)
    sun = bpy.data.objects.new("Sun", sun_d)
    bpy.context.scene.collection.objects.link(sun)
    sun.rotation_euler = ld.to_track_quat("-Z", "Y").to_euler()

    # soft box up-left-front for long specular streaks on the tape and pencil
    ar_d = bpy.data.lights.new("Soft", "AREA")
    ar_d.shape = "RECTANGLE"
    ar_d.size, ar_d.size_y = 900.0, 260.0
    ar_d.color = (1.0, 0.93, 0.84)
    pos = Vector((-420.0, -900.0, 520.0))
    ar_d.energy = 1.4 * pos.length ** 2    # BU are mm but lights think metres
    ar = bpy.data.objects.new("Soft", ar_d)
    bpy.context.scene.collection.objects.link(ar)
    ar.location = pos
    ar.rotation_euler = (-pos).to_track_quat("-Z", "Y").to_euler()


def add_mesh(name, verts, faces, mats=(), mat_idx=None, smooth=None):
    me = bpy.data.meshes.new(name)
    me.from_pydata([tuple(v) for v in verts], [], [tuple(f) for f in faces])
    me.update()
    for m in mats:
        me.materials.append(m)
    if mat_idx is not None:
        me.polygons.foreach_set("material_index", list(map(int, mat_idx)))
    if smooth is not None:
        me.polygons.foreach_set("use_smooth", list(map(bool, smooth)))
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def setup_catchers():
    """Faceplate (Y=0) with the shell window cut out, and the shell face behind it
    with a hole at the right hub so the pencil tip shows inside the hub."""
    W, H = C.FRAME_W_MM * 0.75, C.FRAME_H_MM * 0.75
    OV = 2.0   # shell catcher reaches under the faceplate so no seam shows
    cl, ct = C.uv_to_xz(C.CASSETTE_UV[0], C.CASSETTE_UV[1])
    cr, cb = C.uv_to_xz(C.CASSETTE_UV[2], C.CASSETTE_UV[3])
    xs = [-W, cl, cr, W]
    zs = [-H, cb, ct, H]
    verts, faces = [], []
    for j in range(3):
        for i in range(3):
            if i == 1 and j == 1:
                continue
            k = len(verts)
            verts += [(xs[i], 0, zs[j]), (xs[i + 1], 0, zs[j]), (xs[i + 1], 0, zs[j + 1]), (xs[i], 0, zs[j + 1])]
            faces.append((k, k + 1, k + 2, k + 3))
    face = add_mesh("Catch_Faceplate", verts, faces)
    face.is_shadow_catcher = True

    # shell face: annulus grid around the hub hole
    hx, hz = C.uv_to_xz(*C.HUB_R_UV)
    rh = C.HUB_HOLE_R_MM
    yv = C.CASSETTE_FACE_Y
    n = 48
    verts, faces = [], []
    ring = [(hx + rh * math.cos(2 * math.pi * k / n), yv, hz + rh * math.sin(2 * math.pi * k / n)) for k in range(n)]
    # outer boundary: points on the shell rectangle at the same angles
    outer = []
    cl, cr, ct, cb = cl - OV, cr + OV, ct + OV, cb - OV
    for k in range(n):
        a = 2 * math.pi * k / n
        dx, dz = math.cos(a), math.sin(a)
        ts = []
        for edge, val in ((dx, cr - hx), (dx, cl - hx), (dz, ct - hz), (dz, cb - hz)):
            if abs(edge) > 1e-9 and val / edge > 0:
                ts.append(val / edge)
        tt = min(ts)
        outer.append((hx + dx * tt, yv, hz + dz * tt))
    verts = ring + outer
    for k in range(n):
        k2 = (k + 1) % n
        faces.append((k, k2, n + k2, n + k))
    # the corners of the shell rect are missed by the angular fan; add them as wedges
    corners = [(cr, ct), (cl, ct), (cl, cb), (cr, cb)]
    for (x0, z0) in corners:
        a = math.atan2(z0 - hz, x0 - hx) % (2 * math.pi)
        k = int(a / (2 * math.pi / n))
        vi = len(verts)
        verts.append((x0, yv, z0))
        faces.append((n + k, n + (k + 1) % n, vi))
    shell = add_mesh("Catch_Shell", verts, faces)
    shell.is_shadow_catcher = True
    return face, shell


def tape_object(sim_dir):
    rest = np.load(os.path.join(sim_dir, "tape_strip_rest.npy"))
    M = len(rest) // 2
    faces = [(2 * i, 2 * i + 2, 2 * i + 3, 2 * i + 1) for i in range(M - 1)]
    shiny, b = principled("Tape_Oxide", (0.022, 0.010, 0.0045), 0.13, spec=0.6, coat=0.0)
    matte, b2 = principled("Tape_Back", (0.065, 0.030, 0.013), 0.42, spec=0.4)
    edge, _ = principled("Tape_Edge", (0.04, 0.025, 0.015), 0.5)
    ob = add_mesh("Tape", rest, faces, mats=(shiny, matte, edge), smooth=[True] * len(faces))
    mc = ob.modifiers.new("Cache", "MESH_CACHE")
    mc.cache_format = "PC2"
    mc.filepath = os.path.join(sim_dir, "tape_strip.pc2")
    mc.frame_start = 0.0
    mc.interpolation = "LINEAR"
    mc.forward_axis = "POS_Y"
    mc.up_axis = "POS_Z"
    so = ob.modifiers.new("Thick", "SOLIDIFY")
    so.thickness = 0.12
    so.offset = 0.0
    so.material_offset = 1
    so.material_offset_rim = 2
    so.use_rim = True
    ob.visible_shadow = True
    return ob


# ---------------------------------------------------------------------------
def make_lettering_png(path):
    # written with Blender's own image API (Blender's python has no PIL)
    w, h = 4096, 768
    img = bpy.data.images.new("Letters", w, h, alpha=True)
    px = np.zeros((h, w, 4), np.float32)
    # rasterise text with a temporary text object rendered? Too heavy: use a
    # pre-baked glyph mask produced by system python (letters.npy) if present.
    mask_path = os.path.join(os.path.dirname(path), "letters_mask.npy")
    if os.path.exists(mask_path):
        m = np.load(mask_path).astype(np.float32)
        px[..., 0] = px[..., 1] = px[..., 2] = m
        px[..., 3] = 1.0
    img.pixels.foreach_set(px.ravel())
    img.pack()
    return img


def pencil_object(sim_dir):
    # materials
    paint, pb = principled("Pencil_Paint", (0.95, 0.52, 0.02), 0.3, spec=0.5, coat=0.6)
    wood, wb = principled("Pencil_Wood", (0.80, 0.58, 0.38), 0.75, spec=0.3)
    graph, _ = principled("Pencil_Graphite", (0.05, 0.05, 0.055), 0.32, metallic=0.75)
    ferr, fb = principled("Pencil_Ferrule", (0.86, 0.74, 0.50), 0.22, metallic=1.0)
    eras, _ = principled("Pencil_Eraser", (0.86, 0.40, 0.40), 0.85, spec=0.3)

    # lettering: paint base color mixed with a mask texture via UVs
    nt = paint.node_tree
    img = make_lettering_png(os.path.join(sim_dir, "letters.png"))
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = img
    tex.extension = "CLIP"
    tex.interpolation = "Cubic"
    mix = nt.nodes.new("ShaderNodeMix")
    mix.data_type = "RGBA"
    mix.inputs["A"].default_value = (0.95, 0.52, 0.02, 1)
    mix.inputs["B"].default_value = (0.015, 0.03, 0.015, 1)
    nt.links.new(tex.outputs["Color"], mix.inputs["Factor"])
    nt.links.new(mix.outputs["Result"], pb.inputs["Base Color"])
    # wood grain hint
    wn = wood.node_tree
    noise = wn.nodes.new("ShaderNodeTexWave")
    noise.wave_type = "RINGS"
    noise.inputs["Scale"].default_value = 0.4
    noise.inputs["Distortion"].default_value = 4.0
    wmix = wn.nodes.new("ShaderNodeMix")
    wmix.data_type = "RGBA"
    wmix.inputs["A"].default_value = (0.82, 0.60, 0.40, 1)
    wmix.inputs["B"].default_value = (0.66, 0.45, 0.28, 1)
    wn.links.new(noise.outputs["Fac"], wmix.inputs["Factor"])
    wn.links.new(wmix.outputs["Result"], wb.inputs["Base Color"])

    R = C.PEN_RADIUS
    r_in = R * math.cos(math.pi / 6)
    na = 6 * 16

    def hex_r(a):
        # vertices at 30 + 60k deg -> a flat facet faces +X
        aa = (a % (math.pi / 3)) - math.pi / 6
        return r_in / math.cos(aa)

    def cone_r(z):
        if z < 2.5:
            return 0.95 * z / 2.5
        return 0.95 + (z - 2.5) * 0.165

    body_end, ferr_end, eras_end = 150.0, 162.0, C.PEN_LEN
    zs = list(np.arange(0.0, 24.0, 0.2)) + [26.0, 40.0, 60.0, 80.0, 100.0, 120.0, 140.0, body_end]
    verts, faces, mi, sm, uvs = [], [], [], [], []
    angles = [2 * math.pi * k / na for k in range(na)]
    for z in zs:
        for a in angles:
            r = min(hex_r(a), cone_r(z)) if z > 0 else 0.0
            verts.append((r * math.cos(a), r * math.sin(a), z))
    for j in range(len(zs) - 1):
        for k in range(na):
            k2 = (k + 1) % na
            v0, v1 = j * na + k, j * na + k2
            v2, v3 = (j + 1) * na + k2, (j + 1) * na + k
            faces.append((v0, v1, v2, v3))
            zc = 0.5 * (zs[j] + zs[j + 1])
            ac = angles[k] + math.pi / na
            if zc < 2.5:
                mi.append(2)
                sm.append(True)
            elif cone_r(zc) < hex_r(ac) - 0.01:
                mi.append(1)
                sm.append(True)
            else:
                mi.append(0)
                sm.append(False)
            uvs.append([(zs[j], angles[k]), (zs[j], angles[k] + 2 * math.pi / na),
                        (zs[j + 1], angles[k] + 2 * math.pi / na), (zs[j + 1], angles[k])])
    # ferrule (ridged) and eraser, as round lathes
    prof = []
    for z in np.linspace(body_end, ferr_end, 25):
        rel = (z - body_end) / (ferr_end - body_end)
        groove = 0.12 if (2 < int(rel * 24) < 6 or 17 < int(rel * 24) < 21) and int(rel * 48) % 2 == 0 else 0.0
        prof.append((z, R * 1.02 - groove, 3))
    for z in np.linspace(ferr_end, eras_end - 1.6, 6):
        prof.append((z, R * 0.95, 4))
    for k in range(1, 7):
        th = k / 6 * math.pi / 2
        prof.append((eras_end - 1.6 + 1.6 * math.sin(th), R * 0.95 - (R * 0.95 - 0.8) * (1 - math.cos(th)) ** 1.0 * 0.9, 4))
    nr = 48
    base = len(verts)
    for (z, r, _) in prof:
        for k in range(nr):
            a = 2 * math.pi * k / nr
            verts.append((r * math.cos(a), r * math.sin(a), z))
    for j in range(len(prof) - 1):
        for k in range(nr):
            k2 = (k + 1) % nr
            faces.append((base + j * nr + k, base + j * nr + k2, base + (j + 1) * nr + k2, base + (j + 1) * nr + k))
            mi.append(prof[j + 1][2] if prof[j][2] != prof[j + 1][2] else prof[j][2])
            sm.append(True)
            uvs.append([(0, 0)] * 4)
    # cap
    cvi = len(verts)
    verts.append((0, 0, eras_end))
    lj = len(prof) - 1
    for k in range(nr):
        faces.append((base + lj * nr + k, base + lj * nr + (k + 1) % nr, cvi))
        mi.append(4)
        sm.append(True)
        uvs.append([(0, 0)] * 3)
    ob = add_mesh("Pencil", verts, faces, mats=(paint, wood, graph, ferr, eras), mat_idx=mi, smooth=sm)
    me = ob.data
    uvl = me.uv_layers.new(name="UV")
    flat = []
    for poly_uv in uvs:
        for (z, a) in poly_uv:
            # u: along the pencil; v: angle with the +X facet centred at 0.5
            aa = ((a + math.pi) % (2 * math.pi))
            flat += [z / C.PEN_LEN, aa / (2 * math.pi)]
    uvl.data.foreach_set("uv", flat)
    return ob


def animate_pencil(ob):
    ob.rotation_mode = "QUATERNION"
    for f in range(C.N_FRAMES):
        t = f / C.FPS
        vis, m = C.pencil_matrix(t)
        mw = Matrix([list(r) for r in m])
        loc, rot, _ = mw.decompose()
        if f > 0:
            prev = ob.rotation_quaternion.copy()
            if prev.dot(rot) < 0:
                rot.negate()
        ob.location = loc
        ob.rotation_quaternion = rot
        ob.keyframe_insert("location", frame=f)
        ob.keyframe_insert("rotation_quaternion", frame=f)
        # visible a frame early / late so motion blur has both ends
        ob.hide_render = not (vis or C.pencil_state((f + 1) / C.FPS)[0] or C.pencil_state((f - 1) / C.FPS)[0])
        ob.keyframe_insert("hide_render", frame=f)
    ad = ob.animation_data
    if ad and ad.action:
        try:
            fcs = ad.action.fcurves
        except AttributeError:   # layered actions (Blender 4.4+)
            fcs = [fc for layer in ad.action.layers for strip in layer.strips
                   for cb in strip.channelbags for fc in cb.fcurves]
        for fc in fcs:
            for kp in fc.keyframe_points:
                kp.interpolation = "CONSTANT" if fc.data_path == "hide_render" else "LINEAR"


def main():
    o = args()
    bpy.ops.wm.read_factory_settings(use_empty=True)
    setup_render(o)
    setup_camera()
    setup_world_and_lights()
    setup_catchers()
    tape_object(o["sim"])
    pen = pencil_object(o["sim"])
    animate_pencil(pen)
    if o["blend"]:
        bpy.ops.wm.save_as_mainfile(filepath=o["blend"])
    os.makedirs(o["out"], exist_ok=True)
    sc = bpy.context.scene
    t0 = time.time()
    for f in o["frames"]:
        path = os.path.join(o["out"], f"f_{f:04d}.png")
        if o["skip"] and os.path.exists(path):
            continue
        sc.frame_set(f)
        sc.render.filepath = path
        t1 = time.time()
        bpy.ops.render.render(write_still=True)
        print(f"frame {f} {time.time() - t1:.1f}s", flush=True)
    print(f"TOTAL {time.time() - t0:.1f}s for {len(o['frames'])} frames", flush=True)


main()
