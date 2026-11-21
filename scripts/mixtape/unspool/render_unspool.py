"""Render the unspool gag overlay (tape + pencil + their shadows) as transparent PNGs.

    Blender -b --factory-startup --python scripts/mixtape/unspool/render_unspool.py -- \
        --sim SIM_DIR --door DOOR_G_DIR --out FRAMES_DIR [--frames 0:315:1 | 9,18,30] [--scale 100]
        [--samples 32] [--no-mblur] [--save-blend PATH] [--skip-existing]

Inputs: SIM_DIR from sim_tape.py (tape_strip.pc2, tape_strip_rest.npy, tape_strip_u.npy,
letters_mask.npy from make_letters.py) and DOOR_G_DIR from door_layer.py (the app's
door as drawn at each frame).

Scene (round 2):
  - camera = the app's projection (unspool_common: pinhole 451 mm in front of the
    hinge anchor, lens shift so the faceplate fills the frame);
  - the door: a 0.6 mm slab at the app's pose, keyframed from the app's spring.
    It is invisible to the camera (the app draws it) but it is in the scene for
    everything else: its plastic tints and dims the light through it (soft, partly
    transmitted shadows), its metal frame casts full shadows, the tape reflects it;
  - layering: the tape shader knows whether its point is behind the door as seen
    from the camera (a ray / door-quad test in the node tree, door tilt keyed per
    frame) and there shows (1 - a) * tape + a * door, with the app's door image
    for this frame (door_layer.py) sampled at the pixel. So the overlay already has
    the plastic, its reflections and the frame over tape in the pocket, and tape in
    front of the door is rendered plainly. Where nothing is behind the door the
    overlay stays clear and the app's own door shows;
  - shadow catchers: faceplate, the shell face and the pocket wall below it (with a
    hole at the right hub), the key row box (front and top faces);
  - lights measured from seated.png: a warm key up and a little left of the lens,
    a broad strip above (the brushed metal's highlight bands), dim warm fill, the
    two VU meters and the lit PLAY key as small orange area lights.
Output: f_0000.png ... RGBA, straight alpha, Standard view transform.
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

PEN_PAINT = tuple(float(v) for v in os.environ.get("PEN_PAINT", "0.85,0.47,0.0").split(","))
PEN_SPEC = float(os.environ.get("PEN_SPEC", "0.15"))
PEN_IOR = float(os.environ.get("PEN_IOR", "1.02"))
TAPE_SHADOW_E = float(os.environ.get("TAPE_SHADOW_E", "11.0"))
DOOR_T_VIS = C.DOOR_THICK_FRAC * C.FRAME_H_MM      # 0.58 mm, as the app draws it
DECK = os.path.abspath(os.path.join(HERE, "..", "..", "..", "tvos", "Resources", "Mixtape", "deck"))


def args():
    a = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []

    def get(k, d=None):
        return a[a.index(k) + 1] if k in a else d
    spec = get("--frames", "0:315:1")
    fr = range(*[int(v) for v in spec.split(":")]) if ":" in spec else [int(v) for v in spec.split(",")]
    return dict(sim=get("--sim"), door=get("--door"), out=get("--out"), frames=fr,
                scale=int(get("--scale", "100")), samples=int(get("--samples", "32")),
                mblur="--no-mblur" not in a, blend=get("--save-blend"), skip="--skip-existing" in a)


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
        b.inputs["Coat Roughness"].default_value = 0.06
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
    sc.cycles.max_bounces = 6
    sc.cycles.sample_clamp_direct = 3.0
    sc.cycles.sample_clamp_indirect = 1.0
    sc.cycles.glossy_bounces = 3
    sc.cycles.transparent_max_bounces = 16
    sc.cycles.transmission_bounces = 2
    sc.cycles.caustics_reflective = False
    sc.cycles.caustics_refractive = False
    sc.cycles.seed = 3
    sc.render.film_transparent = True
    sc.render.resolution_x = 1920
    sc.render.resolution_y = 1080
    sc.render.resolution_percentage = o["scale"]
    sc.render.fps = C.FPS
    sc.render.use_motion_blur = o["mblur"]
    sc.render.motion_blur_shutter = 0.17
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
    cam_d.shift_x = C.SHIFT_X
    cam_d.shift_y = C.SHIFT_Y
    cam_d.clip_start = 50.0
    cam_d.clip_end = 3000.0
    cam = bpy.data.objects.new("Cam", cam_d)
    bpy.context.scene.collection.objects.link(cam)
    cam.location = (C.CAM_X, -C.CAM_DIST, C.CAM_Z)
    cam.rotation_euler = (math.radians(90), 0.0, 0.0)
    bpy.context.scene.camera = cam
    return cam


def area(name, pos, target, size, size_y, color, irradiance, shape="RECTANGLE", shadow_soft=None):
    d = bpy.data.lights.new(name, "AREA")
    d.shape = shape
    d.size, d.size_y = size, size_y
    d.color = color
    pos = Vector(pos)
    # Blender units are mm here but lights think metres: power ~ irradiance * dist^2
    d.energy = irradiance * (pos - Vector(target)).length ** 2
    ob = bpy.data.objects.new(name, d)
    bpy.context.scene.collection.objects.link(ob)
    ob.location = pos
    ob.rotation_euler = (Vector(target) - pos).to_track_quat("-Z", "Y").to_euler()
    return ob


def setup_world_and_lights():
    w = bpy.data.worlds.new("W")
    bpy.context.scene.world = w
    w.use_nodes = True
    nt = w.node_tree
    bg = nt.nodes["Background"]
    tc = nt.nodes.new("ShaderNodeTexCoord")
    sep = nt.nodes.new("ShaderNodeSeparateXYZ")
    mr = nt.nodes.new("ShaderNodeMapRange")
    mr.inputs["From Min"].default_value = -1.0
    mr.inputs["From Max"].default_value = 1.0
    ramp = nt.nodes.new("ShaderNodeValToRGB")
    nt.links.new(tc.outputs["Generated"], sep.inputs[0])
    nt.links.new(sep.outputs["Z"], mr.inputs["Value"])
    nt.links.new(mr.outputs["Result"], ramp.inputs["Fac"])
    cr = ramp.color_ramp
    # a warm room: walnut and brass below, a warm ceiling above (no grey)
    cr.elements[0].position = 0.3
    cr.elements[0].color = (0.035, 0.022, 0.012, 1)
    cr.elements[1].position = 0.9
    cr.elements[1].color = (0.62, 0.45, 0.27, 1)
    e = cr.elements.new(0.55)
    e.color = (0.22, 0.155, 0.095, 1)
    # what the tape's gloss sees is the dim room in front of the deck, not the
    # bright ceiling: glossy rays get a quarter of the world
    lp = nt.nodes.new("ShaderNodeLightPath")
    gm = nt.nodes.new("ShaderNodeMix")
    gm.data_type = "RGBA"
    gm.inputs["B"].default_value = (0.0, 0.0, 0.0, 1)
    gm.inputs["Factor"].default_value = 0.0
    fl = nt.nodes.new("ShaderNodeMath")
    fl.operation = "MULTIPLY"
    fl.inputs[1].default_value = 0.75
    nt.links.new(lp.outputs["Is Glossy Ray"], fl.inputs[0])
    nt.links.new(fl.outputs[0], gm.inputs["Factor"])
    nt.links.new(ramp.outputs["Color"], gm.inputs["A"])
    nt.links.new(gm.outputs["Result"], bg.inputs["Color"])
    bg.inputs["Strength"].default_value = 0.32

    # key: measured from seated.png. Knob and key shadows fall short and soft just
    # below (and a hair right of) their objects; the knob bezel's highlight sits at
    # 10-11 o'clock: a large warm source ~9 deg above and ~5 deg left of the lens.
    kd = Vector((-0.10, -1.0, 0.25)).normalized()
    area("Key", kd * 1300.0, (0, 0, -15), 110.0, 90.0, (1.0, 0.82, 0.60), 7.0)
    # the broad strip above that lays the horizontal highlight bands on the metal
    strip = area("Strip", (-60.0, -420.0, 520.0), (0, 0, -20), 1400.0, 220.0, (1.0, 0.84, 0.62), 1.6)
    strip.visible_glossy = False     # its job is fill; a mirror image of it greys the tape
    # VU meters: warm amber glow just in front of each meter face
    for k, (x, y, ww, hh) in enumerate(C.VU_UV):
        cx, cz = C.uv_to_xz(x + ww / 2, y + hh / 2)
        area(f"VU{k}", (cx, -2.0, cz), (cx, -60.0, cz - 10.0), ww * C.FRAME_W_MM * 0.9,
             hh * C.FRAME_H_MM * 0.9, (1.0, 0.56, 0.16), 0.9)
    # the lit PLAY key's lamp strip
    x, y, ww, hh = C.PLAY_GLOW_UV
    cx, cz = C.uv_to_xz(x + ww / 2, y + hh / 2)
    area("PlayGlow", (cx, -8.0, cz), (cx, -40.0, cz + 30.0), ww * C.FRAME_W_MM, hh * C.FRAME_H_MM,
         (1.0, 0.58, 0.18), 0.8)


def add_mesh(name, verts, faces, mats=(), mat_idx=None, smooth=None, uvs=None):
    me = bpy.data.meshes.new(name)
    me.from_pydata([tuple(v) for v in verts], [], [tuple(f) for f in faces])
    me.update()
    for m in mats:
        me.materials.append(m)
    if mat_idx is not None:
        me.polygons.foreach_set("material_index", list(map(int, mat_idx)))
    if smooth is not None:
        me.polygons.foreach_set("use_smooth", list(map(bool, smooth)))
    if uvs is not None:
        uvl = me.uv_layers.new(name="UV")
        uvl.data.foreach_set("uv", np.asarray(uvs, np.float32).ravel())
    ob = bpy.data.objects.new(name, me)
    bpy.context.scene.collection.objects.link(ob)
    return ob


def rect_grid(xs, zs, y, skip):
    verts, faces = [], []
    for j in range(len(zs) - 1):
        for i in range(len(xs) - 1):
            if (i, j) in skip:
                continue
            k = len(verts)
            verts += [(xs[i], y, zs[j]), (xs[i + 1], y, zs[j]), (xs[i + 1], y, zs[j + 1]), (xs[i], y, zs[j + 1])]
            faces.append((k, k + 1, k + 2, k + 3))
    return verts, faces


def setup_catchers():
    W, H = C.FRAME_W_MM, C.FRAME_H_MM
    dx0, _ = C.uv_to_xz(C.DOOR_UV[0], 0)
    dx1, _ = C.uv_to_xz(C.DOOR_UV[0] + C.DOOR_UV[2], 0)
    _, zh = C.uv_to_xz(0, C.DOOR_HINGE_V)
    cl, ct = C.uv_to_xz(C.CASSETTE_UV[0], C.CASSETTE_UV[1])
    cr, cb = C.uv_to_xz(C.CASSETTE_UV[2], C.CASSETTE_UV[3])
    # faceplate: everything but the well opening (door rect from the hinge up)
    xs = [-W, dx0, dx1, W]
    zs = [-H, zh, ct + 2, H]
    v, f = rect_grid(xs, zs, 0.0, {(1, 1)})
    face = add_mesh("Catch_Faceplate", v, f)
    face.is_shadow_catcher = True
    # well back: shell face + pocket wall below it, with a hole at the right hub
    yv = C.CASSETTE_FACE_Y
    hub = C.unproject(*C.HUB_R_UV, yv)
    hx, hz = hub[0], hub[2]
    rh = C.HUB_HOLE_R_MM
    L, R, T, B = dx0 - 2, dx1 + 2, ct + 4, zh - 2
    n = 48
    ring = [(hx + rh * math.cos(2 * math.pi * k / n), yv, hz + rh * math.sin(2 * math.pi * k / n)) for k in range(n)]
    outer = []
    for k in range(n):
        a = 2 * math.pi * k / n
        ddx, ddz = math.cos(a), math.sin(a)
        ts = [val / e for e, val in ((ddx, R - hx), (ddx, L - hx), (ddz, T - hz), (ddz, B - hz))
              if abs(e) > 1e-9 and val / e > 0]
        tt = min(ts)
        outer.append((hx + ddx * tt, yv, hz + ddz * tt))
    verts = ring + outer
    faces = [(k, (k + 1) % n, n + (k + 1) % n, n + k) for k in range(n)]
    for (x0, z0) in [(R, T), (L, T), (L, B), (R, B)]:
        a = math.atan2(z0 - hz, x0 - hx) % (2 * math.pi)
        k = int(a / (2 * math.pi / n))
        vi = len(verts)
        verts.append((x0, yv, z0))
        faces.append((n + k, n + (k + 1) % n, vi))
    back = add_mesh("Catch_WellBack", verts, faces)
    back.is_shadow_catcher = True
    # the hub's bore: a short tube behind the hole with a floor, so the buried
    # cone is hidden and the body is shaded where it enters (plate shows through)
    depth = 9.0
    tv, tf = [], []
    for k in range(n):
        a = 2 * math.pi * k / n
        cx, cz = hx + rh * math.cos(a), hz + rh * math.sin(a)
        tv += [(cx, yv, cz), (cx, yv + depth, cz)]
    for k in range(n):
        k2 = (k + 1) % n
        tf.append((2 * k, 2 * k2, 2 * k2 + 1, 2 * k + 1))
    c0 = len(tv)
    tv.append((hx, yv + depth, hz))
    for k in range(n):
        tf.append((2 * k + 1, 2 * ((k + 1) % n) + 1, c0))
    bore = add_mesh("Catch_HubBore", tv, tf)
    bore.is_shadow_catcher = True
    # key row box (front + top + bottom faces)
    kl, kt = C.uv_to_xz(C.KEYS_UV[0], C.KEYS_UV[1])
    kr, kb = C.uv_to_xz(C.KEYS_UV[2], C.KEYS_UV[3])
    p = -C.KEYS_PROTRUDE
    v = [(kl, p, kb), (kr, p, kb), (kr, p, kt), (kl, p, kt),       # front
         (kl, p, kt), (kr, p, kt), (kr, 0, kt), (kl, 0, kt),       # top
         (kl, 0, kb), (kr, 0, kb), (kr, p, kb), (kl, p, kb)]       # bottom
    keys = add_mesh("Catch_Keys", v, [(0, 1, 2, 3), (4, 5, 6, 7), (8, 9, 10, 11)])
    keys.is_shadow_catcher = True


# ---------------------------------------------------------------------------
def door_object():
    """The door slab, hinge at its origin, keyframed to the app's spring. Camera
    never sees it; it shadows, tints and reflects for the tape."""
    x, y, w, h = C.DOOR_UV
    Wd, Hd = w * C.FRAME_W_MM, h * C.FRAME_H_MM
    t = DOOR_T_VIS
    v = [(-Wd / 2, 0, 0), (Wd / 2, 0, 0), (Wd / 2, 0, Hd), (-Wd / 2, 0, Hd),
         (-Wd / 2, t, 0), (Wd / 2, t, 0), (Wd / 2, t, Hd), (-Wd / 2, t, Hd)]
    f = [(0, 1, 2, 3), (5, 4, 7, 6), (3, 2, 6, 7), (0, 4, 5, 1), (0, 3, 7, 4), (1, 5, 6, 2)]

    def uv_of(p):
        # door-local (x, height) -> image UV of the full-frame door layers (v up)
        u = x + (p[0] + Wd / 2) / C.FRAME_W_MM
        vv = C.DOOR_HINGE_V - p[2] / C.FRAME_H_MM
        return (u, 1.0 - vv)
    uvs = [uv_of(v[i]) for face in f for i in face]
    m = bpy.data.materials.new("Door")
    m.use_nodes = True
    nt = m.node_tree
    nt.nodes.clear()
    out = nt.nodes.new("ShaderNodeOutputMaterial")
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = bpy.data.images.load(os.path.join(DECK, "door_frame.png"))
    tex.image.colorspace_settings.name = "sRGB"
    tex.extension = "CLIP"
    gtex = nt.nodes.new("ShaderNodeTexImage")
    gtex.image = bpy.data.images.load(os.path.join(DECK, "door_glass.png"))
    gtex.extension = "CLIP"
    # clear smoked plastic: lets ~70% through, a little warm; reflects a little
    clear = nt.nodes.new("ShaderNodeBsdfTransparent")
    clear.inputs["Color"].default_value = (0.72, 0.68, 0.62, 1)
    gloss = nt.nodes.new("ShaderNodeBsdfGlossy")
    gloss.inputs["Roughness"].default_value = 0.05
    gloss.inputs["Color"].default_value = (0.08, 0.075, 0.07, 1)
    plastic = nt.nodes.new("ShaderNodeAddShader")
    nt.links.new(clear.outputs[0], plastic.inputs[0])
    nt.links.new(gloss.outputs[0], plastic.inputs[1])
    metal = nt.nodes.new("ShaderNodeBsdfPrincipled")
    metal.inputs["Metallic"].default_value = 1.0
    metal.inputs["Roughness"].default_value = 0.3
    nt.links.new(tex.outputs["Color"], metal.inputs["Base Color"])
    mix = nt.nodes.new("ShaderNodeMixShader")
    nt.links.new(tex.outputs["Alpha"], mix.inputs["Fac"])
    nt.links.new(plastic.outputs[0], mix.inputs[1])
    nt.links.new(metal.outputs[0], mix.inputs[2])
    nt.links.new(mix.outputs[0], out.inputs["Surface"])
    ob = add_mesh("Door", v, f, mats=(m,), uvs=uvs)
    ob.visible_camera = False
    # The app's picture already holds the open door's own shade on the well; if
    # the door shadowed the catchers here it would darken it a second time. So
    # the door casts no shadows; tape behind it is dimmed in the tape shader
    # instead (the key light sits almost on the lens axis, so 'behind the door
    # from the camera' is also 'behind it from the light').
    ob.visible_shadow = False
    ob.visible_diffuse = False
    ob.visible_transmission = False
    ob.cycles.use_motion_blur = False
    _, zh = C.uv_to_xz(0, C.DOOR_HINGE_V)
    xm, _ = C.uv_to_xz(x + w / 2, 0)
    ob.location = (xm, 0.0, zh)
    ob.rotation_mode = "XYZ"
    for fr in range(C.N_FRAMES):
        ob.rotation_euler = (C.door_tilt(fr / C.FPS), 0, 0)
        ob.keyframe_insert("rotation_euler", frame=fr)
    linear_keys(ob)
    return ob


def linear_keys(ob, constant=("hide_render",)):
    ad = ob.animation_data
    if not (ad and ad.action):
        return
    try:
        fcs = ad.action.fcurves
    except AttributeError:   # layered actions (Blender 4.4+)
        fcs = [fc for layer in ad.action.layers for strip in layer.strips
               for cb in strip.channelbags for fc in cb.fcurves]
    for fc in fcs:
        for kp in fc.keyframe_points:
            kp.interpolation = "CONSTANT" if fc.data_path in constant else "LINEAR"


# ---------------------------------------------------------------------------
def behind_door_group():
    """Node group: Position (world) -> Behind (1 if the camera sees this point
    through the door quad, 0 otherwise). Door tilt comes in as an input."""
    g = bpy.data.node_groups.new("BehindDoor", "ShaderNodeTree")
    g.interface.new_socket("Position", in_out="INPUT", socket_type="NodeSocketVector")
    g.interface.new_socket("Tilt", in_out="INPUT", socket_type="NodeSocketFloat")
    g.interface.new_socket("Behind", in_out="OUTPUT", socket_type="NodeSocketFloat")
    nodes, links = g.nodes, g.links
    gi = nodes.new("NodeGroupInput")
    go = nodes.new("NodeGroupOutput")
    x, y, w, h = C.DOOR_UV
    Wd, Hd = w * C.FRAME_W_MM, h * C.FRAME_H_MM
    _, zh = C.uv_to_xz(0, C.DOOR_HINGE_V)
    xm, _ = C.uv_to_xz(x + w / 2, 0)

    def math_node(op, a, b=None):
        n = nodes.new("ShaderNodeMath")
        n.operation = op
        for k, val in enumerate((a, b)):
            if val is None:
                continue
            if isinstance(val, (int, float)):
                n.inputs[k].default_value = val
            else:
                links.new(val, n.inputs[k])
        return n.outputs[0]

    def vmath(op, a, b=None):
        n = nodes.new("ShaderNodeVectorMath")
        n.operation = op
        for k, val in enumerate((a, b)):
            if val is None:
                continue
            if isinstance(val, (tuple, list)):
                n.inputs[k].default_value = val
            else:
                links.new(val, n.inputs[k])
        return n.outputs["Value"] if op in ("DOT_PRODUCT", "LENGTH") else n.outputs["Vector"]

    def combine(xv, yv, zv):
        n = nodes.new("ShaderNodeCombineXYZ")
        for k, val in enumerate((xv, yv, zv)):
            if isinstance(val, (int, float)):
                n.inputs[k].default_value = val
            else:
                links.new(val, n.inputs[k])
        return n.outputs[0]
    tilt = gi.outputs["Tilt"]
    st, ct = math_node("SINE", tilt), math_node("COSINE", tilt)
    up = combine(0.0, math_node("MULTIPLY", st, -1.0), ct)
    outv = combine(0.0, math_node("MULTIPLY", ct, -1.0), math_node("MULTIPLY", st, -1.0))
    hinge = (xm, 0.0, zh)
    camp = (C.CAM_X, -C.CAM_DIST, C.CAM_Z)
    dP = vmath("SUBTRACT", gi.outputs["Position"], hinge)
    dC = vmath("SUBTRACT", camp, hinge)
    nP = vmath("DOT_PRODUCT", dP, outv)
    nC = vmath("DOT_PRODUCT", dC, outv)
    # behind the plastic's inner face (with a hair of tolerance)
    is_in = math_node("LESS_THAN", nP, -DOOR_T_VIS - 0.05)
    s = math_node("DIVIDE", nC, math_node("SUBTRACT", nC, nP))
    X = vmath("ADD", dC, vmath("SCALE", vmath("SUBTRACT", dP, dC), None))
    # SCALE uses the 'Scale' input: wire s
    sc_node = X.node.inputs[1].links[0].from_node
    links.new(s, sc_node.inputs["Scale"])
    xl = vmath("DOT_PRODUCT", X, (1.0, 0.0, 0.0))
    yl = vmath("DOT_PRODUCT", X, up)
    in_x = math_node("LESS_THAN", math_node("ABSOLUTE", xl), Wd / 2)
    in_y0 = math_node("GREATER_THAN", yl, 0.0)
    in_y1 = math_node("LESS_THAN", yl, Hd)
    r = math_node("MULTIPLY", math_node("MULTIPLY", is_in, in_x), math_node("MULTIPLY", in_y0, in_y1))
    links.new(r, go.inputs["Behind"])
    return g


def tape_object(sim_dir, door_img, tilt_value_holder):
    rest = np.load(os.path.join(sim_dir, "tape_strip_rest.npy"))
    useg = np.load(os.path.join(sim_dir, "tape_strip_u.npy"))
    M = len(rest) // 2
    faces = [(2 * i, 2 * i + 2, 2 * i + 3, 2 * i + 1) for i in range(M - 1)]
    uvs = []
    for i in range(M - 1):
        u0, u1 = useg[i] / 10.0, useg[i + 1] / 10.0      # 1 UV unit = 10 mm along the tape
        uvs += [(u0, 0.0), (u1, 0.0), (u1, 1.0), (u0, 1.0)]

    group = behind_door_group()

    def film_material():
        """One zero-thickness film, two faces: the backing (near-black brown,
        glossy, its highlight stretched along the tape) and the oxide (matte warm
        brown, a touch lighter). Behind the door it is shown through the app's
        door image (see the module docstring)."""
        m = bpy.data.materials.new("Tape_Film")
        m.use_nodes = True
        nt = m.node_tree
        nt.nodes.clear()
        out = nt.nodes.new("ShaderNodeOutputMaterial")
        tan = nt.nodes.new("ShaderNodeTangent")
        tan.direction_type = "UV_MAP"
        tan.uv_map = "UV"
        # a very faint long-wave unevenness (tape is never perfectly flat)
        uvn = nt.nodes.new("ShaderNodeUVMap")
        uvn.uv_map = "UV"
        noise = nt.nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = 0.6
        noise.inputs["Detail"].default_value = 1.0
        nt.links.new(uvn.outputs[0], noise.inputs["Vector"])
        bump = nt.nodes.new("ShaderNodeBump")
        bump.inputs["Strength"].default_value = 0.05
        bump.inputs["Distance"].default_value = 0.05
        nt.links.new(noise.outputs["Fac"], bump.inputs["Height"])

        def face(color, rough, spec, aniso, coat, translucent):
            b = nt.nodes.new("ShaderNodeBsdfPrincipled")
            b.inputs["Base Color"].default_value = (*color, 1.0)
            b.inputs["Roughness"].default_value = rough
            b.inputs["Specular IOR Level"].default_value = spec
            b.inputs["Anisotropic"].default_value = aniso
            b.inputs["Coat Weight"].default_value = coat
            b.inputs["Coat Roughness"].default_value = 0.18
            b.inputs["Transmission Weight"].default_value = 0.0
            b.inputs["IOR"].default_value = 1.5
            b.inputs["Metallic"].default_value = 0.0
            nt.links.new(tan.outputs[0], b.inputs["Tangent"])
            nt.links.new(bump.outputs["Normal"], b.inputs["Normal"])
            if translucent:
                tr = nt.nodes.new("ShaderNodeBsdfTranslucent")
                tr.inputs["Color"].default_value = (0.09, 0.04, 0.015, 1)
                mx = nt.nodes.new("ShaderNodeMixShader")
                mx.inputs["Fac"].default_value = translucent
                nt.links.new(b.outputs[0], mx.inputs[1])
                nt.links.new(tr.outputs[0], mx.inputs[2])
                return mx.outputs[0]
            return b.outputs[0]
        backing = face((0.0112, 0.0068, 0.004), 0.18, 0.33, 0.6, 0.0, 0.0)
        oxide = face((0.044, 0.0224, 0.0104), 0.5, 0.3, 0.2, 0.0, 0.0)
        geo = nt.nodes.new("ShaderNodeNewGeometry")
        side = nt.nodes.new("ShaderNodeMixShader")
        nt.links.new(geo.outputs["Backfacing"], side.inputs["Fac"])
        nt.links.new(backing, side.inputs[1])
        nt.links.new(oxide, side.inputs[2])
        # behind the door from the camera: the app's door over the tape
        grp = nt.nodes.new("ShaderNodeGroup")
        grp.node_tree = group
        nt.links.new(geo.outputs["Position"], grp.inputs["Position"])
        tv = nt.nodes.new("ShaderNodeValue")
        tv.name = "DoorTilt"
        tilt_value_holder.append(tv)
        nt.links.new(tv.outputs[0], grp.inputs["Tilt"])
        tc = nt.nodes.new("ShaderNodeTexCoord")
        gimg = nt.nodes.new("ShaderNodeTexImage")
        gimg.image = door_img
        gimg.extension = "CLIP"
        nt.links.new(tc.outputs["Window"], gimg.inputs["Vector"])
        lp = nt.nodes.new("ShaderNodeLightPath")
        fac = nt.nodes.new("ShaderNodeMath")
        fac.operation = "MULTIPLY"
        nt.links.new(grp.outputs["Behind"], fac.inputs[0])
        ga = nt.nodes.new("ShaderNodeMath")
        ga.operation = "MULTIPLY"
        ga.inputs[1].default_value = 0.75
        nt.links.new(gimg.outputs["Alpha"], ga.inputs[0])
        nt.links.new(ga.outputs[0], fac.inputs[1])
        fac2 = nt.nodes.new("ShaderNodeMath")
        fac2.operation = "MULTIPLY"
        nt.links.new(fac.outputs[0], fac2.inputs[0])
        nt.links.new(lp.outputs["Is Camera Ray"], fac2.inputs[1])
        em = nt.nodes.new("ShaderNodeEmission")
        nt.links.new(gimg.outputs["Color"], em.inputs["Color"])
        mix = nt.nodes.new("ShaderNodeMixShader")
        nt.links.new(fac2.outputs[0], mix.inputs["Fac"])
        dark = nt.nodes.new("ShaderNodeBsdfDiffuse")
        dark.inputs["Color"].default_value = (0, 0, 0, 1)
        dimf = nt.nodes.new("ShaderNodeMath")
        dimf.operation = "MULTIPLY"
        dimf.inputs[1].default_value = 0.15          # light through the plastic: only slightly dimmer
        nt.links.new(grp.outputs["Behind"], dimf.inputs[0])
        dim = nt.nodes.new("ShaderNodeMixShader")
        nt.links.new(dimf.outputs[0], dim.inputs["Fac"])
        nt.links.new(side.outputs[0], dim.inputs[1])
        nt.links.new(dark.outputs[0], dim.inputs[2])
        nt.links.new(dim.outputs[0], mix.inputs[1])
        nt.links.new(em.outputs[0], mix.inputs[2])
        nt.links.new(mix.outputs[0], out.inputs["Surface"])
        if os.environ.get("DEBUG_BEHIND"):
            dbg = nt.nodes.new("ShaderNodeEmission")
            cmb = nt.nodes.new("ShaderNodeCombineColor")
            nt.links.new(grp.outputs["Behind"], cmb.inputs[0])
            cmb.inputs[1].default_value = 0.3
            nt.links.new(cmb.outputs[0], dbg.inputs["Color"])
            nt.links.new(dbg.outputs[0], out.inputs["Surface"])
        return m
    film = film_material()
    ob = add_mesh("Tape", rest, faces, mats=(film,), smooth=[True] * len(faces), uvs=uvs)
    mc = ob.modifiers.new("Cache", "MESH_CACHE")
    mc.cache_format = "PC2"
    mc.filepath = os.path.join(sim_dir, "tape_strip.pc2")
    mc.frame_start = 0.0
    mc.interpolation = "LINEAR"
    mc.forward_axis = "POS_Y"
    mc.up_axis = "POS_Z"
    return ob


# ---------------------------------------------------------------------------
def make_lettering_img(sim_dir):
    w, h = 4096, 768
    img = bpy.data.images.new("Letters", w, h, alpha=True)
    px = np.zeros((h, w, 4), np.float32)
    mask_path = os.path.join(sim_dir, "letters_mask.npy")
    if os.path.exists(mask_path):
        m = np.load(mask_path).astype(np.float32)
        px[..., 0] = px[..., 1] = px[..., 2] = m
        px[..., 3] = 1.0
    img.pixels.foreach_set(px.ravel())
    img.pack()
    return img


def _rgba(node, name):
    """The colour-typed input called `name` of a Mix node (it also has Float and
    Vector inputs with the same name)."""
    for s in node.inputs:
        if s.name == name and s.type == "RGBA":
            return s
    raise KeyError(name)


def pencil_object(sim_dir):
    paint, pb = principled("Pencil_Paint", PEN_PAINT, 0.27, spec=PEN_SPEC, coat=0.0)
    # The pencil points almost at the camera, so its side facets are seen at a
    # grazing angle, where Fresnel turns any dielectric into a mirror of the warm
    # room and the yellow washes out to peach. A low IOR keeps the grazing
    # reflection to a sheen.
    pb.inputs["IOR"].default_value = PEN_IOR   # sRGB ~(245,188,40) hue, scaled so the near-on-axis key does not clip it
    pb.inputs["Coat Roughness"].default_value = 0.05
    wood, wb = principled("Pencil_Wood", (0.80, 0.58, 0.38), 0.75, spec=0.3)
    graph, _ = principled("Pencil_Graphite", (0.05, 0.05, 0.055), 0.32, metallic=0.75)
    ferr, _ = principled("Pencil_Ferrule", (0.80, 0.80, 0.78), 0.32, metallic=1.0)   # aluminium
    eras, _ = principled("Pencil_Eraser", (0.60, 0.20, 0.20), 0.85, spec=0.1)
    worn, _ = principled("Pencil_EraserRim", (0.22, 0.10, 0.10), 0.9, spec=0.2)
    face, _ = principled("Pencil_EraserFace", (0.42, 0.15, 0.15), 0.9, spec=0.05)
    nt = paint.node_tree
    tex = nt.nodes.new("ShaderNodeTexImage")
    tex.image = make_lettering_img(sim_dir)
    tex.extension = "CLIP"
    tex.interpolation = "Cubic"
    mix = nt.nodes.new("ShaderNodeMix")
    mix.data_type = "RGBA"
    # (a Mix node has Float, Vector and Color sockets all named "A"/"B": address
    # the colour ones by identifier, or the paint silently becomes default grey)
    _rgba(mix, "A").default_value = (*PEN_PAINT, 1)     # sRGB ~(245, 188, 40)
    _rgba(mix, "B").default_value = (0.015, 0.03, 0.015, 1)
    nt.links.new(tex.outputs["Color"], mix.inputs["Factor"])
    nt.links.new(mix.outputs["Result"], pb.inputs["Base Color"])
    wn = wood.node_tree
    noise = wn.nodes.new("ShaderNodeTexWave")
    noise.wave_type = "RINGS"
    noise.inputs["Scale"].default_value = 0.4
    noise.inputs["Distortion"].default_value = 4.0
    wmix = wn.nodes.new("ShaderNodeMix")
    wmix.data_type = "RGBA"
    _rgba(wmix, "A").default_value = (0.50, 0.33, 0.19, 1)
    _rgba(wmix, "B").default_value = (0.38, 0.23, 0.12, 1)
    wn.links.new(noise.outputs["Fac"], wmix.inputs["Factor"])
    wn.links.new(wmix.outputs["Result"], wb.inputs["Base Color"])

    R = C.PEN_RADIUS
    r_in = R * math.cos(math.pi / 6)
    na = 6 * 16

    def hex_r(a):
        aa = (a % (math.pi / 3)) - math.pi / 6
        return r_in / math.cos(aa)

    def cone_r(z):
        if z < 2.5:
            return 0.95 * z / 2.5
        return 0.95 + (z - 2.5) * 0.165

    eras_end = C.PEN_LEN
    ferr_end = eras_end - 8.0
    body_end = ferr_end - 12.0
    zs = list(np.arange(0.0, 24.0, 0.2)) + list(np.linspace(26.0, body_end, 8))
    verts, faces, mi, sm, uvs = [], [], [], [], []
    angles = [2 * math.pi * k / na for k in range(na)]
    for z in zs:
        for a in angles:
            r = min(hex_r(a), cone_r(z)) if z > 0 else 0.0
            verts.append((r * math.cos(a), r * math.sin(a), z))
    for j in range(len(zs) - 1):
        for k in range(na):
            k2 = (k + 1) % na
            faces.append((j * na + k, j * na + k2, (j + 1) * na + k2, (j + 1) * na + k))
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
    prof = []
    for z in np.linspace(body_end, ferr_end, 25):
        rel = (z - body_end) / (ferr_end - body_end)
        groove = 0.4 if (3 <= int(rel * 24) <= 4 or 19 <= int(rel * 24) <= 20) else 0.0   # two pressed ridges
        prof.append((z, R * 1.02 - groove, 3))
    # a used eraser: a flat-faced cylinder with a small, darker, worn round rim,
    # so the camera sees its round end face nearly head-on
    for z in np.linspace(ferr_end, eras_end - 0.7, 6):
        prof.append((z, R * 0.95, 4))
    for k in range(1, 6):
        th = k / 5 * math.pi / 2
        prof.append((eras_end - 0.7 + 0.7 * math.sin(th), R * 0.95 - 0.7 * (1 - math.cos(th)), 5))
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
            mi.append(max(prof[j][2], prof[j + 1][2]))
            sm.append(True)
            uvs.append([(0, 0)] * 4)
    cvi = len(verts)
    verts.append((0, 0, eras_end))
    lj = len(prof) - 1
    for k in range(nr):
        faces.append((base + lj * nr + k, base + lj * nr + (k + 1) % nr, cvi))
        mi.append(6)
        sm.append(True)
        uvs.append([(0, 0)] * 3)
    flat = []
    for poly_uv in uvs:
        for (z, a) in poly_uv:
            aa = ((a + math.pi) % (2 * math.pi))
            flat.append((z / 170.0, aa / (2 * math.pi)))   # letters_mask spans 0..170 mm (make_letters.py)
    return add_mesh("Pencil", verts, faces, mats=(paint, wood, graph, ferr, eras, worn, face), mat_idx=mi, smooth=sm, uvs=flat)


def animate_pencil(ob):
    ob.rotation_mode = "QUATERNION"
    for f in range(C.N_FRAMES):
        t = f / C.FPS
        vis, m = C.pencil_matrix(t)
        mw = Matrix([list(r) for r in m])
        loc, rot, _ = mw.decompose()
        if f > 0 and ob.rotation_quaternion.dot(rot) < 0:
            rot.negate()
        ob.location = loc
        ob.rotation_quaternion = rot
        ob.keyframe_insert("location", frame=f)
        ob.keyframe_insert("rotation_quaternion", frame=f)
        ob.hide_render = not vis
        ob.keyframe_insert("hide_render", frame=f)
    linear_keys(ob)


def pencil_soft_shadow(pen):
    """The tight key gives the tape crisp shadows but turns the pencil's into a
    hard black streak. Shadow linking: the key and the strip do not let the pencil
    block them; a broad light along the key's direction, received only by the
    shadow catchers and blocked only by the pencil, gives the pencil a soft shadow
    of about 35 percent at its core."""
    sc = bpy.context.scene
    others = bpy.data.collections.new("Blockers_NoPencil")
    sc.collection.children.link(others)
    for ob in list(sc.collection.objects):
        if ob.type == "MESH" and ob.name not in ("Pencil",):
            others.objects.link(ob)
    pcol = bpy.data.collections.new("Blockers_Pencil")
    sc.collection.children.link(pcol)
    pcol.objects.link(pen)
    catchers = bpy.data.collections.new("Receivers_Catchers")
    sc.collection.children.link(catchers)
    for ob in list(sc.collection.objects):
        if ob.name.startswith("Catch_"):
            catchers.objects.link(ob)
    for name in ("Key", "Strip"):
        lt = bpy.data.objects.get(name)
        if lt is not None:
            lt.light_linking.blocker_collection = others
    kd = Vector((-0.10, -1.0, 0.25)).normalized()
    soft = area("PencilShadow", kd * 900.0, (0, 0, -15), 300.0, 240.0, (1.0, 0.85, 0.66), 9.0)
    soft.light_linking.receiver_collection = catchers
    soft.light_linking.blocker_collection = pcol
    # round 3: the tape's shadows on the faceplate and keys were too faint (the
    # catchers also get the pencil-shadow light). A light only the tape blocks and
    # only the catchers receive, from the key's side but a little higher, gives
    # the hanging loops a visible soft shadow offset down and right.
    tcol = bpy.data.collections.new("Blockers_Tape")
    sc.collection.children.link(tcol)
    tcol.objects.link(bpy.data.objects["Tape"])
    td = Vector((-0.22, -1.0, 0.38)).normalized()
    ts = area("TapeShadow", td * 900.0, (0, 0, -30), 160.0, 130.0, (1.0, 0.85, 0.66), TAPE_SHADOW_E)
    ts.light_linking.receiver_collection = catchers
    ts.light_linking.blocker_collection = tcol


def main():
    o = args()
    bpy.ops.wm.read_factory_settings(use_empty=True)
    setup_render(o)
    setup_camera()
    setup_world_and_lights()
    setup_catchers()
    door_object()
    door_img = bpy.data.images.load(os.path.join(o["door"], "g_0000.png"))
    door_img.colorspace_settings.name = "sRGB"
    door_img.alpha_mode = "STRAIGHT"
    tilts = []
    tape_object(o["sim"], door_img, tilts)
    pen = pencil_object(o["sim"])
    animate_pencil(pen)
    pencil_soft_shadow(pen)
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
        for tv in tilts:
            tv.outputs[0].default_value = C.door_tilt(f / C.FPS)
        door_img.filepath = os.path.join(o["door"], f"g_{f:04d}.png")
        door_img.reload()
        sc.render.motion_blur_shutter = 0.1 if 4 <= f <= 45 else 0.17
        sc.render.filepath = path
        t1 = time.time()
        bpy.ops.render.render(write_still=True)
        print(f"frame {f} {time.time() - t1:.1f}s", flush=True)
    print(f"TOTAL {time.time() - t0:.1f}s for {len(o['frames'])} frames", flush=True)


main()
