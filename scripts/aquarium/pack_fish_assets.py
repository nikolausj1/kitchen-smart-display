#!/usr/bin/env python3
"""Pack the Aquarium fish sources (art-src/aquarium/fish/<species>/) into the shipped
resource folder tvos/Resources/Aquarium/fish/<species>/.

What it writes per species:

  fish.json      outline in TOTAL-length units (nose at s = 0, tail tip at s = 1),
                 smoothed and unimodal; body fraction; image mappings for side.png and
                 top.png (nose, tail-base axis, total length in pixels); mesh info.
  side.png       the side cut-out, cropped to the fish and scaled (longest side <= max px)
  top.png        the top cut-out, likewise
  mesh.bin       the Meshy mesh, normalised (nose +X, length 1, x in [-0.5, 0.5], body
                 axis on y = 0), split into triangle groups: body, median fins
                 (translucent), pectoral fins (foldable), and for the angelfish a fourth,
                 the ventral filaments. Binary layout below.
  mesh_albedo.png, mesh_normal.png, mesh_orm.png   mesh textures (<= 2048)

mesh.bin layout (little endian):
  char[4] "AQFM", uint32 version (1), uint32 vertexCount, uint32 groupCount (3, or 4),
  uint32 indexCount[groupCount], then vertexCount * 8 float32 (px py pz nx ny nz u v),
  then the uint32 indices of each group in order.

Usage:
  python3 scripts/aquarium/pack_fish_assets.py [species ...]     (default: all found)

Needs numpy, Pillow and OpenCV (cv2). Deterministic.
"""
import json
import os
import struct
import sys
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
# Sources: AQUARIUM_ART (as gen_fish_assets.py), else this checkout's art-src, else the main checkout's (art-src is
# gitignored, so a git worktree has none). The shipped files always go to THIS checkout's tvos/.
_ART = os.environ.get("AQUARIUM_ART")
if _ART:
    SRC = Path(_ART) / "fish"
elif (ROOT / "art-src" / "aquarium" / "fish").exists():
    SRC = ROOT / "art-src" / "aquarium" / "fish"
else:
    SRC = Path("/Users/justinnikolaus/_Developer/Smart Display/art-src/aquarium/fish")
DST = ROOT / "tvos" / "Resources" / "Aquarium" / "fish"

# Longest side of the shipped photo plates, per species (a 3.5 cm tetra is under 100 px
# long on the 4K frame; the 20 cm puffer is over 500 px).
PLATE_MAX = {"tetra": 1024, "puffer": 2048, "angelfish": 2048, "gourami": 1024}
MESH_TEX_MAX = {"tetra": 1024, "puffer": 2048, "angelfish": 2048, "gourami": 1024}
STATIONS_OUT = 48

# Per-species fixes to the measured outline (body-length units, t = 0 nose ... 1 tail base).
# The angelfish side cut-out keeps the bases of its tall dorsal and anal fins, so the measured
# outline is far too tall behind the head; its body disc is hand-read from the side plate (where
# the scales end and the fin rays begin).
OUTLINE_OVERRIDE = {
    "angelfish": {
        "t":     [0.0,   0.1,  0.2,  0.3,   0.4,  0.5,   0.6,   0.7,   0.8,   0.9,   1.0],
        "upper": [0.003, 0.09, 0.17, 0.235, 0.28, 0.305, 0.285, 0.22,  0.135, 0.072, 0.062],
        "lower": [0.003, 0.11, 0.20, 0.275, 0.33, 0.352, 0.315, 0.235, 0.148, 0.088, 0.072],
    },
}
# The top plate's half widths are divided by the top view's own body length. Where the top view
# was generated too long and thin (angelfish), rescale them to the side view's body length
# (both plates were generated at the same pixel scale).
TOP_HALF_TO_SIDE = {"angelfish": True, "gourami": True}
# Round 4: the community species. One generated side plate each and the mesh only: no top plate (the half widths come
# from the mesh), no plates shipped (only method C is built for them), the median fins split by the mesh's own
# thickness (the gourami's test), soft-edged fin alpha, JPEG albedo, and a cheaper TV level (fish_tv.obj ->
# mesh_tv.bin, a 512 atlas) for the .appleTV preset.
MESH_ONLY = {"rummynose", "harlequin", "tigerbarb", "zebradanio", "discus", "ram", "clownloach", "glowlight", "hatchet", "kuhli", "clownfish", "bluetang", "lionfish", "mandarin", "archerfish", "betta", "silverdollar"}
# species whose median fins are dense and drawn in the skin (the scull path) keep their fin alpha at 1024
FIN_TEX = {"discus": 1024, "silverdollar": 1024}
# ---- reefremake (2026-11-21): Night Reef's yellow tang, royal gramma and blue tang, generated models replacing the painted skins ----
MESH_ONLY |= {"yellowtang", "royalgramma"}
# pectoral box (s, y window, |z| beyond the flank) and pelvic box (s0, s1, below y, |z| above) per species
REEF_PEC = {
    "yellowtang": {"s": (0.235, 0.415), "y": (-0.11, 0.15), "az": 0.092, "pelvic": (0.30, 0.47, -0.165, 0.004)},
    "royalgramma": {"s": (0.245, 0.375), "y": (-0.075, 0.04), "az": 0.068, "pelvic": (0.22, 0.37, -0.078, 0.0)},
    "bluetang": {"s": (0.225, 0.35), "y": (-0.07, 0.10), "az": 0.088, "pelvic": (0.26, 0.40, -0.152, 0.0)},
}
# the pectoral's UVs point into the dorsal fin's membrane (as the silver dollar's): the dorsal's lowest height per species
REEF_PEC_UV = {"yellowtang", "royalgramma", "bluetang"}


def pec_uv_to_tail(pos, nrm, uv, groups, body_frac):
    """(reefremake) The pectoral's own UVs land on flank texels (a pale flake), and the silver dollar's dorsal fit
    collapsed to a line of empty texels on these meshes. Instead the pectoral samples the inside of the median fins'
    largest UV island: the fin triangles are rasterised in UV, and the pectoral's (length, reach) box is laid on a
    square inside the deepest part of that island (the distance transform's maximum), where every texel is membrane."""
    from PIL import ImageDraw
    from scipy.ndimage import distance_transform_edt
    if len(groups[2]) == 0 or len(groups[1]) == 0:
        return pos, nrm, uv, groups
    R = 512
    im = Image.new("L", (R, R), 0)
    dr = ImageDraw.Draw(im)
    for t in groups[1]:
        p = uv[t] % 1.0
        if np.ptp(p[:, 0]) > 0.5 or np.ptp(p[:, 1]) > 0.5:
            continue
        dr.polygon([(float(a * R), float(b * R)) for a, b in p], fill=255)
    m = np.asarray(im) > 0
    dist = distance_transform_edt(m)
    cy, cx = np.unravel_index(int(np.argmax(dist)), dist.shape)
    half = max(1.0, dist[cy, cx] * 0.6) / R
    pv = np.unique(groups[2])
    s = 0.5 - pos[pv, 0]
    az = np.abs(pos[pv, 2])
    a = (s - s.min()) / max(1e-6, s.max() - s.min())
    b = (az - az.min()) / max(1e-6, az.max() - az.min())
    new_uv = np.c_[(cx + 0.5) / R + (b * 2 - 1) * half, (cy + 0.5) / R + (a * 2 - 1) * half]
    base = len(pos)
    remap = {int(v): base + k for k, v in enumerate(pv)}
    pos = np.vstack([pos, pos[pv]]); nrm = np.vstack([nrm, nrm[pv]]); uv = np.vstack([uv, new_uv])
    g2 = np.vectorize(remap.get)(groups[2])
    return pos, nrm, uv, [groups[0], groups[1], g2] + list(groups[3:])


def reef_grade(species, alb):
    """(reefremake) Per-species albedo grade. bluetang: the shared skin shader reads a blue whose green is well above its
    red as a neon-tetra stripe (diffuse pulled to a flat cyan, plus iridescent emission); the green is eased toward the
    red (a royal, slightly violet blue) so the test hardly fires and the bake's own scale and shading detail stays."""
    if species != "bluetang":
        return alb
    a = alb.astype(np.float32) / 255
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    blue = np.clip((b - np.maximum(r, g)) * 4, 0, 1)   # only the blue skin, not the black mark or the yellow tail
    g2 = np.where(g > r, r + (g - r) * 0.4, g)
    a[..., 1] = g * (1 - blue) + g2 * blue
    # and a little deeper: under the actinic light the bake's bright blue clipped into a flat plastic blue
    a *= (1 - 0.2 * blue)[..., None]
    # (round 2) and less saturated: the reviewer read the full electric blue as a plastic toy
    lum = (a @ np.array([0.3, 0.59, 0.11], np.float32))[..., None]
    a = a * (1 - 0.28 * blue[..., None]) + lum * (0.28 * blue[..., None])
    return (a * 255).clip(0, 255).astype(np.uint8)


def reef_tail_rays(species, alb, pos, uv, groups, body_frac):
    """(reefremake round 2) The blue tang's caudal fin came out of the bake as a flat ochre wedge: fine dark rays fanning from
    the tail base, drawn into the fin texels behind the body (rasterised from the mesh, so they follow the fin's own UVs)."""
    if species != "bluetang":
        return alb
    H, W = alb.shape[:2]
    out = alb.astype(np.float32)
    s, y = 0.5 - pos[:, 0], pos[:, 1]
    for t in groups[1]:
        if s[t].min() < body_frac + 0.01:
            continue
        u = uv[t, 0] % 1.0 * W - 0.5; v = uv[t, 1] % 1.0 * H - 0.5
        if np.ptp(u) > W / 2 or np.ptp(v) > H / 2:
            continue
        x0, x1 = max(0, int(np.floor(u.min()))), min(W - 1, int(np.ceil(u.max())))
        y0, y1 = max(0, int(np.floor(v.min()))), min(H - 1, int(np.ceil(v.max())))
        if x1 < x0 or y1 < y0:
            continue
        den = (v[1] - v[2]) * (u[0] - u[2]) + (u[2] - u[1]) * (v[0] - v[2])
        if abs(den) < 1e-9:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        l0 = ((v[1] - v[2]) * (xs - u[2]) + (u[2] - u[1]) * (ys - v[2])) / den
        l1 = ((v[2] - v[0]) * (xs - u[2]) + (u[0] - u[2]) * (ys - v[2])) / den
        l2 = 1 - l0 - l1
        m = (l0 >= -0.02) & (l1 >= -0.02) & (l2 >= -0.02)
        if not m.any():
            continue
        ps = l0 * s[t[0]] + l1 * s[t[1]] + l2 * s[t[2]]
        py = l0 * y[t[0]] + l1 * y[t[1]] + l2 * y[t[2]]
        th = np.arctan2(py, ps - body_frac + 0.03)
        ray = np.abs(np.sin(th * 22)) ** 6                     # thin dark lines, about 14 rays across the fan
        far = np.clip((ps - body_frac - 0.02) / 0.04, 0, 1)   # from just behind the base
        k = (0.55 * ray * far)[m]
        px = out[ys[m], xs[m]]
        out[ys[m], xs[m]] = px * (1 - k[:, None]) + np.array([40, 30, 10], np.float32) * k[:, None]
    return out.clip(0, 255).astype(np.uint8)
# ---- end reefremake block ----

# ---- betta (aqm/betta remake, 2026-11-21) -------------------------------------------------------------------------
# The plate (raw/side_b1.png) shows the whole fish with its long fins spread. Its fins are as opaque as the body, so the
# cut-out's fin test keeps them in the body (side_body.png came back as the whole silhouette). The body is hand-read
# from the plate instead, where the scale lattice ends and the fin rays begin (pixels of the 1536 x 1024 plate): it
# becomes side_body.png (so plate_mapping finds the tail base) and the outline override. The fins are split from the
# mesh by that outline, not by the mesh's thickness (Meshy's fin slabs are thick near the root).
BETTA_BODY_TOP = [(100, 445), (120, 425), (150, 412), (200, 393), (250, 376), (300, 362), (350, 351), (400, 343),
                  (450, 337), (500, 333), (550, 330), (600, 329), (650, 330), (700, 334), (800, 342), (900, 352),
                  (1000, 365)]
BETTA_BODY_BOTTOM = [(100, 452), (120, 462), (150, 480), (200, 520), (250, 540), (300, 549), (350, 555), (400, 558),
                     (430, 556), (500, 546), (600, 541), (700, 536), (800, 530), (900, 520), (1000, 505)]
BETTA_FIN_MARGIN = 0.004     # a vertex this far (TL units) outside the body outline is fin
FIN_TEX["betta"] = 1024      # the long fins are most of the fish: their soft-edged alpha at 1024 on both levels


def betta_body(src):
    """Writes side_body.png from the hand-read body and returns the outline override (t, upper, lower)."""
    rgba = np.asarray(Image.open(src / "side.png").convert("RGBA")).copy()
    H, W = rgba.shape[:2]
    sx = W / 1536.0
    poly = np.array([(x * sx, y * sx) for x, y in BETTA_BODY_TOP + BETTA_BODY_BOTTOM[::-1]], np.int32)
    m = np.zeros((H, W), np.uint8)
    cv2.fillPoly(m, [poly], 255)
    rgba[..., 3] = np.minimum(rgba[..., 3], m)
    Image.fromarray(rgba, "RGBA").save(src / "side_body.png")
    tx, ty = np.array(BETTA_BODY_TOP, float).T
    bx, by = np.array(BETTA_BODY_BOTTOM, float).T
    x0, x1 = tx[0], tx[-1]
    L = x1 - x0
    axis0, axis1 = (ty[0] + by[0]) / 2, (ty[-1] + by[-1]) / 2
    t = np.linspace(0, 1, 21)
    xs = x0 + t * L
    ax = axis0 + (axis1 - axis0) * t
    upper = (ax - np.interp(xs, tx, ty)) / L
    lower = (np.interp(xs, bx, by) - ax) / L
    upper[0] = lower[0] = 0.003
    return {"t": t.tolist(), "upper": upper.tolist(), "lower": lower.tolist()}


def betta_scale_contrast(alb, sigma=1.6, amount=0.7):
    """The scale lattice is fine and soft in the bake (about 6 texels a scale at 1024): an unsharp mask on the luminance
    alone, so the rows of scales and the fin rays survive the mip chain at tank distance; the hue is untouched."""
    a = alb.astype(np.float32)
    lum = a @ np.array([0.3, 0.59, 0.11], np.float32)
    hp = lum - cv2.GaussianBlur(lum, (0, 0), sigma)
    return np.clip(a + (hp * amount)[..., None], 0, 255).astype(np.uint8)
# ---- end betta


# ----------------------------------------------------------------------------
# Outline
# ----------------------------------------------------------------------------

def unimodal(y):
    """Least-squares unimodal fit (rises to one peak, then falls): isotonic up, isotonic down."""
    y = np.asarray(y, float)
    best, best_err = None, None
    for peak in range(len(y)):
        up = _isotonic(y[: peak + 1])
        down = _isotonic(y[peak:][::-1])[::-1]
        fit = np.concatenate([up[:-1], [max(up[-1], down[0])], down[1:]])
        err = float(((fit - y) ** 2).sum())
        if best_err is None or err < best_err:
            best, best_err = fit, err
    return best


def _isotonic(y):
    """Pool-adjacent-violators, non-decreasing."""
    blocks = [[v, 1] for v in y]
    out = []
    for b in blocks:
        out.append(b)
        while len(out) > 1 and out[-2][0] > out[-1][0]:
            v2, n2 = out.pop()
            v1, n1 = out.pop()
            out.append([(v1 * n1 + v2 * n2) / (n1 + n2), n1 + n2])
    res = []
    for v, n in out:
        res += [v] * n
    return np.array(res)


def smooth_outline(t, v, keep_ends=True):
    v = np.asarray(v, float)
    med = np.array([np.median(v[max(0, i - 2): i + 3]) for i in range(len(v))])
    if keep_ends:
        med[0], med[-1] = v[0], v[-1]
    uni = unimodal(med)
    # light 1-2-1 smoothing, ends pinned
    sm = uni.copy()
    for _ in range(2):
        sm[1:-1] = 0.25 * sm[:-2] + 0.5 * sm[1:-1] + 0.25 * sm[2:]
    return sm


# ----------------------------------------------------------------------------
# Photo plates
# ----------------------------------------------------------------------------

def plate_mapping(rgba_path, body_path, view):
    """Measure nose, tail base, axis line and caudal tip on the uncropped cut-outs."""
    a = np.asarray(Image.open(rgba_path))[..., 3] / 255.0
    b = np.asarray(Image.open(body_path))[..., 3] / 255.0
    cols = np.nonzero((b > 0.5).sum(0))[0]
    x0, x1 = int(cols.min()), int(cols.max())

    def mid(x):
        r = np.nonzero(b[:, x] > 0.5)[0]
        return (r.min() + r.max()) / 2.0

    y0, y1 = mid(min(x0 + 2, x1)), mid(max(x1 - 2, x0))
    tip = int(np.nonzero((a > 0.5).sum(0))[0].max())
    return {"noseX": x0, "noseY": y0, "tailBaseX": x1, "tailBaseY": y1, "tipX": tip}


def pack_plate(src_path, out_path, m, max_side):
    im = Image.open(src_path).convert("RGBA")
    al = np.asarray(im)[..., 3]
    ys, xs = np.nonzero(al > 6)
    pad = 16
    bx0, by0 = max(0, xs.min() - pad), max(0, ys.min() - pad)
    bx1, by1 = min(im.width, xs.max() + pad + 1), min(im.height, ys.max() + pad + 1)
    crop = im.crop((bx0, by0, bx1, by1))
    k = min(1.0, max_side / max(crop.width, crop.height))
    w, h = max(1, round(crop.width * k)), max(1, round(crop.height * k))
    crop = crop.resize((w, h), Image.LANCZOS)
    # Bleed colour into fully transparent pixels so bilinear filtering at the alpha edge
    # does not pull in black.
    arr = np.asarray(crop).copy()
    rgb, alpha = arr[..., :3].astype(np.float32), arr[..., 3]
    known = (alpha > 8).astype(np.uint8)
    if known.any():
        filled = rgb.copy()
        for _ in range(12):
            blur = cv2.blur(filled * known[..., None], (5, 5))
            wsum = cv2.blur(known.astype(np.float32), (5, 5))
            grow = (known == 0) & (wsum > 0)
            filled[grow] = blur[grow] / wsum[grow][..., None]
            known = np.maximum(known, grow.astype(np.uint8))
        arr[..., :3] = np.clip(filled, 0, 255).astype(np.uint8)
    Image.fromarray(arr, "RGBA").save(out_path, optimize=True)
    t = lambda x, o: (x - o) * k
    return {
        "image": out_path.name, "width": w, "height": h,
        "noseX": t(m["noseX"], bx0), "noseY": t(m["noseY"], by0),
        "tailBaseX": t(m["tailBaseX"], bx0), "tailBaseY": t(m["tailBaseY"], by0),
        "tipX": t(m["tipX"], bx0),
    }


# ----------------------------------------------------------------------------
# Mesh
# ----------------------------------------------------------------------------

def read_obj(path):
    V, VT, VN, F = [], [], [], []
    for line in open(path):
        if line.startswith("v "):
            V.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("vt "):
            VT.append([float(x) for x in line.split()[1:3]])
        elif line.startswith("vn "):
            VN.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("f "):
            F.append([tuple(int(i) - 1 if i else -1 for i in (p.split("/") + ["", ""])[:3]) for p in line.split()[1:]])
    return np.array(V), np.array(VT), np.array(VN), F


def build_mesh(obj_path, outline, body_frac, species=""):
    V, VT, VN, F = read_obj(obj_path)
    remap, pos, nrm, uv, tris = {}, [], [], [], []
    for f in F:
        ids = []
        for key in f:
            if key not in remap:
                remap[key] = len(pos)
                vi, ti, ni = key
                pos.append(V[vi])
                uv.append(VT[ti] if ti >= 0 else (0, 0))
                nrm.append(VN[ni] if ni >= 0 else (0, 1, 0))
            ids.append(remap[key])
        for k in range(1, len(ids) - 1):
            tris.append((ids[0], ids[k], ids[k + 1]))
    pos, nrm, uv = np.array(pos, float), np.array(nrm, float), np.array(uv, float)
    tris = np.array(tris, np.int64)
    # normalise: x in [-0.5, 0.5] (nose +X), z centred
    lo, hi = pos.min(0), pos.max(0)
    L = hi[0] - lo[0]
    pos = pos / L
    lo, hi = pos.min(0), pos.max(0)
    pos[:, 0] -= (lo[0] + hi[0]) / 2
    pos[:, 2] -= (lo[2] + hi[2]) / 2
    s = 0.5 - pos[:, 0]
    # body axis: midline at the nose tip and at the tail base
    nose_y = pos[s < 0.01, 1].mean()
    ped = np.abs(s - (body_frac - 0.01)) < 0.012
    ped_y = (pos[ped, 1].max() + pos[ped, 1].min()) / 2 if ped.any() else nose_y
    pos[:, 1] -= (nose_y + ped_y) / 2
    uv[:, 1] = 1.0 - uv[:, 1]   # OBJ v up -> SceneKit v down

    # classify triangles: pectoral fins (wide, low, behind the gills), median fins (beyond the
    # body outline or behind the tail base), body
    st = np.array([o["s"] for o in outline])
    up = np.interp(s, st, [o["upper"] for o in outline])
    lw = np.interp(s, st, [o["lower"] for o in outline])
    hw = np.interp(s, st, [o["half"] for o in outline])
    az = np.abs(pos[:, 2])
    y = pos[:, 1]
    pec_v = (s > 0.14) & (s < 0.42) & (az > hw * 1.18 + 0.004) & (y < up * 0.4)
    fin_v = (y > up + 0.012) | (y < -lw - 0.012) | (s > body_frac + 0.012)
    vent_v = np.zeros_like(fin_v)
    if species == "angelfish":
        # tall thin disc: the pectoral is a small fan low behind the gill cover; the ventral fins
        # are two long filaments from the pelvic base, splayed outward (a fourth group, so they can
        # sway on their own and be pulled in toward the midline)
        pec_v = (s > 0.18) & (s < 0.37) & (y > -0.095) & (y < 0.085) & (az > np.maximum(0.05, hw * 1.12 + 0.004))
        vent_v = (s > 0.15) & (s < 0.70) & (y < -0.06) & (az > 0.011) & ~pec_v & (y < -lw * 0.92)
        # no median fin ahead of the dorsal and anal origins (the head ridge stays opaque)
        fin_v = fin_v & ~vent_v & (s > 0.27)
    if species == "gourami":
        # round 3: the pearl gourami's ventral feelers: two long threads from under the throat, hanging down and
        # forward below the head (a fourth group, like the angelfish's filaments, so they can reach and sway)
        # the body's underside per station from the mesh itself (the generated plate's outline does not match the
        # mesh's lower edge here): the lowest flank vertex (|z| > 0.03) in each s bin; the threads hang below it
        bins = np.clip((s / 0.02).astype(int), 0, 60)
        under = np.full(61, -1.0)
        for b in range(61):
            m = (bins == b) & (az > 0.03)
            if m.any():
                under[b] = np.percentile(y[m], 2)
        vent_v = None   # below, once the thickness map exists
        over = np.full(61, 1.0)
        for b in range(61):
            m = (bins == b) & (az > 0.03)
            if m.any():
                over[b] = np.percentile(y[m], 98)
        # median fins from the mesh's own thickness: a vertex is membrane where the body, in its little cell of
        # s and height, is nowhere thicker than a fin (the outline-based split put patches of flank in the
        # translucent group)
        sb = np.clip((s / 0.015).astype(int), 0, 80)
        yb = np.clip(((y + 0.5) / 0.012).astype(int), 0, 90)
        thick = np.zeros((81, 91))
        np.maximum.at(thick, (sb, yb), az)
        from scipy.ndimage import maximum_filter
        thick = maximum_filter(thick, size=3)
        fin_v = (thick[sb, yb] < 0.010) & ((y > over[bins] - 0.02) | (y < under[bins] + 0.01) | (s > body_frac - 0.05))
        # the threads: everything thin below the throat, from the root at the body down to the tips (one group, so
        # no thread is cut between two shader parts)
        # (measured on this mesh: the chin and the belly sit at y >= -0.02 ahead of s = 0.22; the threads splay
        # sideways, so no width test)
        vent_v = (s < 0.22) & (y < -0.025)
        print("  gourami: lower outline at s 0.1/0.2/0.3:", np.interp([0.1, 0.2, 0.3], s[np.argsort(s)], lw[np.argsort(s)]).round(3),
              "feeler vertices", int(vent_v.sum()), "y range", y.min().round(3), y.max().round(3))
        pec_v = pec_v & ~vent_v
        fin_v = fin_v & ~vent_v
    if species in MESH_ONLY:
        bins = np.clip((s / 0.02).astype(int), 0, 60)
        under = np.full(61, -1.0); over = np.full(61, 1.0)
        for b in range(61):
            m = (bins == b) & (az > 0.02)
            if m.any():
                under[b] = np.percentile(y[m], 2); over[b] = np.percentile(y[m], 98)
        sb = np.clip((s / 0.015).astype(int), 0, 80)
        yb = np.clip(((y + 0.6) / 0.012).astype(int), 0, 110)
        thick = np.zeros((81, 111))
        np.maximum.at(thick, (sb, yb), az)
        from scipy.ndimage import maximum_filter
        thick = maximum_filter(thick, size=3)
        fin_v = (thick[sb, yb] < 0.011) & ((y > over[bins] - 0.02) | (y < under[bins] + 0.01) | (s > body_frac - 0.05))
        fin_v |= (s > body_frac + 0.015)
        if species == "silverdollar":
            # (silverdollar package) the pectoral stands off the flank as its own sheet; the generic test compares with
            # the mesh's own 90th-percentile half width, which the pectoral itself raises, so only its tips passed. Here:
            # wider than the flank just above it at the same station (y 0.02 to 0.08 is clear of the fin), measured on
            # this mesh (flank 0.04 to 0.045, the pectoral out to 0.08)
            flank = np.zeros(61)
            for b in range(61):
                m = (bins == b) & (y > 0.02) & (y < 0.08)
                if m.any():
                    flank[b] = az[m].max()
            # (the TV level has few vertices per bin: take the neighbours too and a floor, or the gill cover passes)
            flank = np.maximum(maximum_filter(flank, size=3), 0.044)
            pec_v = (s > 0.165) & (s < 0.345) & (y > -0.125) & (y < 0.0) & (az > flank[bins] + 0.007)
            # (the fin's root stays in the body: the mesh has no flank under it, so moving it out left a hole. The
            # never-seen flank under the right fin is a pale flat patch in the bake; the app draws this pectoral denser,
            # FishScullSpec.meshPecOpacity, so the sheet covers it)
            # the pelvics hang below the belly keel (belly line about -0.26 there): membrane, so the fin group
            fin_v |= (s > 0.285) & (s < 0.385) & (y < -0.272)
        # ---- reefremake: per-species pectoral and pelvic splits, read off these two meshes (flank half width 0.083
        # tang, 0.065 gramma, at the pectoral's station; the generic test caught only the pectoral tips, and the pelvics
        # hung in the body group) ----
        if species in REEF_PEC:
            q = REEF_PEC[species]
            pec_v = (s > q["s"][0]) & (s < q["s"][1]) & (y > q["y"][0]) & (y < q["y"][1]) & (az > q["az"])
            ps = q["pelvic"]
            fin_v |= (s > ps[0]) & (s < ps[1]) & (y < ps[2]) & (az > ps[3])
        pec_v = pec_v & ~fin_v
    if species == "betta" and os.environ.get("BETTA_DEBUG"):
        for s0 in np.arange(0.0, 0.70, 0.03):
            m = (s > s0) & (s < s0 + 0.03) & (az > 0.025)
            k = np.abs(st - (s0 + 0.015)).argmin()
            if m.any():
                print("  s %.2f mesh y %.3f..%.3f  outline -%.3f..%.3f  max az %.3f" % (s0, y[m].min(), y[m].max(), lw[np.abs(s - s0 - 0.015).argmin()], up[np.abs(s - s0 - 0.015).argmin()], az[(s > s0) & (s < s0 + 0.03)].max()))
    if species == "betta":
        # (betta remake) the generic thickness split finds the long fins; the head needs two fixes, measured on this mesh
        # (BETTA_DEBUG=1 prints it): the narrow pelvic fins hang below the belly line under the throat and splay out
        # sideways, so they pass the thickness test's width and stayed body; the small pectoral fans stand out past the
        # head's half width (0.045) behind the gill cover
        fin_v |= (s > 0.14) & (s < 0.27) & (y < -lw - 0.005)
        # Meshy left the dorsal's thick leading edge as body (an opaque spike standing out of the back in the app):
        # anything well clear of the hand-read outline behind the head is fin
        fin_v |= (s > 0.3) & ((y > up + 0.025) | (y < -lw - 0.025))
        pec_v = (s > 0.165) & (s < 0.27) & (az > 0.052) & (y > -lw) & ~fin_v
    if species == "betta" and os.environ.get("BETTA_SPLIT") == "outline":
        # (betta remake) the fins by the hand-read body outline (see BETTA_BODY_TOP); the pectoral by the generic test
        fin_v = (y > up + BETTA_FIN_MARGIN) | (y < -lw - BETTA_FIN_MARGIN) | (s > body_frac + BETTA_FIN_MARGIN)
        pec_v = pec_v & ~fin_v
    tri_pec = pec_v[tris].sum(1) >= 2
    tri_vent = (vent_v[tris].sum(1) >= 2) & ~tri_pec
    tri_fin = (fin_v[tris].sum(1) >= 2) & ~tri_pec & ~tri_vent
    groups = [tris[~tri_pec & ~tri_fin & ~tri_vent], tris[tri_fin], tris[tri_pec]]
    if species in ("angelfish", "gourami"):
        groups.append(tris[tri_vent])
    hinge = None
    pv_all = np.unique(tris[tri_pec]) if tri_pec.any() else np.array([], int)
    if tri_pec.any() and (pos[pv_all, 2] > 0).any():
        pv = pv_all
        right = pv[pos[pv, 2] > 0]
        inner = right[np.argsort(pos[right, 2])[: max(8, len(right) // 20)]]
        hinge = pos[inner].mean(0).tolist()
        tipv = right[np.argmax(pos[right, 2])]
        reach = pos[tipv] - np.array(hinge)
        rest_angle = float(np.arctan2(reach[2], -reach[0]))   # 0 = pointing back, pi/2 = straight out
    else:
        rest_angle = 0.0
    return pos, nrm, uv, groups, {"hinge": hinge, "pecRestAngle": rest_angle,
                                  "groups": [int(len(g)) for g in groups]}


def pec_uv_to_dorsal(pos, nrm, uv, groups):
    """(silverdollar) The generated pectoral's UVs land on the flank's texels, so the fin drew as a pale piece of flank.
    Give the pectoral triangles their own vertices whose UVs sample the dorsal fin's rayed membrane instead: the pectoral's
    (length, reach) box mapped onto the dorsal's (length, height) box through an affine fit of the dorsal's UVs."""
    s, y = 0.5 - pos[:, 0], pos[:, 1]
    fins = np.unique(groups[1])
    top = fins[(y[fins] > 0.2) & (pos[fins, 2] >= 0)]
    if len(top) < 6 or len(groups[2]) == 0:
        return pos, nrm, uv, groups
    A = np.c_[s[top], y[top], np.ones(len(top))]
    coef, *_ = np.linalg.lstsq(A, uv[top], rcond=None)
    ds0, ds1 = np.percentile(s[top], [10, 90]); dy0, dy1 = np.percentile(y[top], [10, 90])
    pv = np.unique(groups[2])
    az = np.abs(pos[pv, 2])
    ps0, ps1 = s[pv].min(), s[pv].max(); pz0, pz1 = az.min(), az.max()
    a = (s[pv] - ps0) / max(1e-6, ps1 - ps0)
    b = (az - pz0) / max(1e-6, pz1 - pz0)
    q = np.c_[ds0 + a * (ds1 - ds0), dy0 + b * (dy1 - dy0), np.ones(len(pv))]
    new_uv = q @ coef
    base = len(pos)
    remap = {int(v): base + k for k, v in enumerate(pv)}
    pos = np.vstack([pos, pos[pv]]); nrm = np.vstack([nrm, nrm[pv]]); uv = np.vstack([uv, new_uv])
    g2 = np.vectorize(remap.get)(groups[2])
    return pos, nrm, uv, [groups[0], groups[1], g2] + list(groups[3:])


def scale_tilt_normal(alb, seed=7, tilt=0.07, relief=1.8):
    """(silverdollar) A normal map from the bake's own scales: every scale centre found in the albedo (a local maximum
    of the high-passed luminance, about 5 texels apart at 1024) owns the texels nearest it, and each such cell gets its
    own small random tilt on top of the fine relief, so single scales catch the light a little brighter or darker than
    their neighbours (the plate's irregular pattern, not a procedural grid). Round 2 measured: a 0.3 tilt sampled without
    mips aliased into glitter at the TV's 1080p drawable, and with mips it averaged into blotches, so the tilt is a trace
    (0.07) and the relief carries the scales."""
    from scipy.ndimage import maximum_filter, distance_transform_edt, label
    lum = cv2.cvtColor(alb, cv2.COLOR_RGB2GRAY).astype(np.float32) / 255
    hp = lum - cv2.GaussianBlur(lum, (0, 0), 3)
    hs = cv2.GaussianBlur(hp, (0, 0), 0.8)
    peaks = (hs == maximum_filter(hs, size=5)) & (hs > 0.004)
    lab, n = label(peaks)
    _, (iy, ix) = distance_transform_edt(lab == 0, return_indices=True)
    cell = lab[iy, ix]
    rng = np.random.default_rng(seed)
    tx = rng.normal(0, tilt, n + 1).astype(np.float32); ty = rng.normal(0, tilt, n + 1).astype(np.float32)
    gx = cv2.Sobel(hp, cv2.CV_32F, 1, 0, ksize=3) * relief
    gy = cv2.Sobel(hp, cv2.CV_32F, 0, 1, ksize=3) * relief
    nm = np.dstack([-gx + tx[cell], gy + ty[cell], np.ones_like(gx)])
    nm /= np.linalg.norm(nm, axis=2, keepdims=True)
    return ((nm * 0.5 + 0.5) * 255).clip(0, 255).astype(np.uint8), int(n)


def write_mesh(path, pos, nrm, uv, groups):
    with open(path, "wb") as f:
        f.write(b"AQFM")
        f.write(struct.pack("<III", 1, len(pos), len(groups)))
        f.write(struct.pack("<%dI" % len(groups), *[len(g) * 3 for g in groups]))
        data = np.hstack([pos, nrm, uv]).astype("<f4")
        f.write(data.tobytes())
        for g in groups:
            f.write(np.asarray(g, "<u4").reshape(-1).tobytes())


def fix_dorsal_streak(albedo, pos, uv, groups, outline):
    """The Meshy bake leaves a pale streak along the dorsal ridge. Find the ridge triangles in
    UV space and pull their pale texels back to the colour of the back around them."""
    s = 0.5 - pos[:, 0]
    st = np.array([o["s"] for o in outline])
    up = np.interp(s, st, [o["upper"] for o in outline])
    ridge_v = (np.abs(pos[:, 2]) < 0.016) & (pos[:, 1] > up * 0.72) & (s > 0.06) & (s < 0.74)
    back_v = (np.abs(pos[:, 2]) < 0.04) & (pos[:, 1] > up * 0.45) & (s > 0.06) & (s < 0.74)
    H, W = albedo.shape[:2]
    body = groups[0]

    def raster(mask_v):
        m = np.zeros((H, W), np.uint8)
        sel = body[mask_v[body].sum(1) >= 2]
        for t in sel:
            pts = np.round(uv[t] * [W - 1, H - 1]).astype(np.int32)
            cv2.fillConvexPoly(m, pts, 1)
        return m

    ridge = cv2.dilate(raster(ridge_v), np.ones((3, 3), np.uint8))
    back = raster(back_v) & (1 - ridge)
    lum = albedo[..., :3].astype(np.float32) @ np.array([0.3, 0.59, 0.11])
    if ridge.sum() == 0 or back.sum() == 0:
        return albedo, 0
    ref = np.median(albedo[back > 0][:, :3].astype(np.float32), axis=0)
    ref_l = float(ref @ np.array([0.3, 0.59, 0.11]))
    pale = (ridge > 0) & (lum > ref_l + 28)
    out = albedo.copy().astype(np.float32)
    blur = cv2.GaussianBlur(out, (0, 0), 3)
    detail = out - blur
    out[pale, :3] = ref + detail[pale, :3] * 0.6
    return np.clip(out, 0, 255).astype(np.uint8), int(pale.sum())


def fin_alpha_texture(dst, alb, pos, uv, tris, size, fade=0.018, res=1024, body=None, out="mesh_fin_albedo.png", smooth=0.008, thresh=0.62):
    """RGBA copy of the albedo whose alpha fades to 0 at the fins' side-view outline (round 3, the gourami)."""
    # the fins' silhouette in the side view (x, y), and the distance inside it
    lo = pos[:, :2].min(0) - 0.02
    sc = (res - 1) / (pos[:, :2].max(0) + 0.02 - lo).max()
    def px(p):
        return ((p[:, :2] - lo) * sc).astype(np.float32)
    sil = np.zeros((res, res), np.uint8)
    allp = px(pos)
    for t in tris:
        cv2.fillConvexPoly(sil, np.round(allp[t]).astype(np.int32), 255)
    # the body's silhouette too: where a fin meets the body there is no edge
    if body is not None:
        for t in body:
            cv2.fillConvexPoly(sil, np.round(allp[t]).astype(np.int32), 255)
    # a smoothed outline: the saw teeth of the generated rims fall outside it (alpha 0), the membrane edge is round
    sg = smooth * sc
    sm = cv2.GaussianBlur(sil.astype(np.float32) / 255, (0, 0), sg) > thresh
    dist = cv2.distanceTransform(sm.astype(np.uint8), cv2.DIST_L2, 5) / sc
    a_img = np.full((size, size), 2.0, np.float32)    # 2: no fin texel here (filled from the nearest below)
    rgba = np.dstack([resize_tex(alb, size), np.full((size, size), 255, np.uint8)])
    u = uv * size
    for t in tris:
        a, b, c = u[t]
        P = pos[t]
        x0, x1 = int(max(0, np.floor(min(a[0], b[0], c[0])) - 1)), int(min(size - 1, np.ceil(max(a[0], b[0], c[0])) + 1))
        y0, y1 = int(max(0, np.floor(min(a[1], b[1], c[1])) - 1)), int(min(size - 1, np.ceil(max(a[1], b[1], c[1])) + 1))
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-9 or x1 - x0 > 300 or y1 - y0 > 300:
            continue
        gx, gy = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        l0 = ((b[1] - c[1]) * (gx - c[0]) + (c[0] - b[0]) * (gy - c[1])) / den
        l1 = ((c[1] - a[1]) * (gx - c[0]) + (a[0] - c[0]) * (gy - c[1])) / den
        l2 = 1 - l0 - l1
        m = (l0 > -0.05) & (l1 > -0.05) & (l2 > -0.05)
        if not m.any():
            continue
        q = l0[..., None] * P[0] + l1[..., None] * P[1] + l2[..., None] * P[2]
        qp = np.clip(np.round((q[..., :2] - lo) * sc).astype(int), 0, res - 1)
        d = dist[qp[..., 1], qp[..., 0]]
        al = np.clip(d / fade, 0, 1) ** 0.8
        ys, xs = np.nonzero(m)
        a_img[ys + y0, xs + x0] = np.minimum(a_img[ys + y0, xs + x0], al[ys, xs])
    # the atlas padding takes the nearest fin texel's alpha (left at 1 it bled into the rims as hard thin lines)
    from scipy.ndimage import distance_transform_edt
    unset = a_img > 1.5
    if unset.any() and (~unset).any():
        _, (iy, ix) = distance_transform_edt(unset, return_indices=True)
        a_img = a_img[iy, ix]
    rgba[..., 3] = (np.clip(a_img, 0, 1) * 255).astype(np.uint8)
    Image.fromarray(rgba, "RGBA").save(dst / out, optimize=True)


def mesh_half_widths(src, t, body_frac):
    """Half widths along the body from the mesh itself (no top plate): the 95th percentile of |z| per station."""
    obj = src / "mesh" / "obj" / "fish_lod.obj"
    V = np.array([list(map(float, l.split()[1:4])) for l in open(obj) if l.startswith("v ")])
    L = V[:, 0].max() - V[:, 0].min()
    s = (V[:, 0].max() - V[:, 0]) / L
    z = np.abs(V[:, 2] - (V[:, 2].max() + V[:, 2].min()) / 2) / L
    out = []
    for x in t:
        m = np.abs(s - x * body_frac) < 0.015
        out.append(np.percentile(z[m], 90) / body_frac if m.sum() > 3 else 0.0)
    return smooth_outline(t, out)


def resize_tex(arr, size):
    if arr.shape[0] == size:
        return arr
    return np.asarray(Image.fromarray(arr).resize((size, size), Image.LANCZOS))


# ----------------------------------------------------------------------------

def pack(species):
    src, dst = SRC / species, DST / species
    dst.mkdir(parents=True, exist_ok=True)
    if species == "betta":
        OUTLINE_OVERRIDE["betta"] = betta_body(src)   # (betta remake) writes side_body.png
    ol = json.loads((src / "outline.json").read_text())
    side_m = plate_mapping(src / "side.png", src / "side_body.png", "side")
    mesh_only = species in MESH_ONLY
    top_m = side_m if mesh_only else plate_mapping(src / "top.png", src / "top_body.png", "top")
    body_px = side_m["tailBaseX"] - side_m["noseX"]
    total_px = side_m["tipX"] - side_m["noseX"]
    body_frac = body_px / total_px
    if TOP_HALF_TO_SIDE.get(species):
        # register the too-long top plate to the side plate's body: its tail base lands at bodyFrac
        top_m["tipX"] = top_m["noseX"] + (top_m["tailBaseX"] - top_m["noseX"]) / body_frac

    sv = ol["views"]["side"]["stations"]
    t = np.array([q["t"] for q in sv])
    upper = smooth_outline(t, [q["upper"] for q in sv])
    lower = smooth_outline(t, [q["lower"] for q in sv])
    if mesh_only:
        half = mesh_half_widths(src, t, body_frac)
    else:
        half = smooth_outline(t, [q["half_width"] for q in ol["views"]["top"]["stations"]])
    if species in OUTLINE_OVERRIDE:
        ov = OUTLINE_OVERRIDE[species]
        upper = np.interp(t, ov["t"], ov["upper"])
        lower = np.interp(t, ov["t"], ov["lower"])
    if TOP_HALF_TO_SIDE.get(species):
        half = half * ol["views"]["top"]["body_length_px"] / ol["views"]["side"]["body_length_px"]
    ts = np.linspace(0, 1, STATIONS_OUT)
    outline = [{"s": round(float(x * body_frac), 5),
                "upper": round(float(np.interp(x, t, upper) * body_frac), 5),
                "lower": round(float(np.interp(x, t, lower) * body_frac), 5),
                "half": round(float(np.interp(x, t, half) * body_frac), 5)} for x in ts]

    mx = PLATE_MAX.get(species, 2048)
    if mesh_only:
        # the mapping only (method C never reads the plates): keep the bundle small
        side = pack_plate(src / "side.png", Path("/tmp") / f"aq_{species}_side.png", side_m, mx)
        side["image"] = "side.png"
        top = dict(side)
    else:
        side = pack_plate(src / "side.png", dst / "side.png", side_m, mx)
        top = pack_plate(src / "top.png", dst / "top.png", top_m, mx)

    info = {"species": species, "version": 1, "bodyFrac": round(body_frac, 5),
            "convention": "model space: nose +X, total length 1, x in [-0.5, 0.5]; s = 0.5 - x "
                          "(0 nose, 1 tail tip); outline heights in total-length units above/below "
                          "the nose to tail-base axis; plate pixels in the shipped images",
            "outline": outline, "side": side, "top": top}

    obj = src / "mesh" / "obj" / "fish.obj"
    # the school's fish ship a decimated mesh (scripts/aquarium/decimate_fish_mesh.py) when one exists
    lod = src / "mesh" / "obj" / "fish_lod.obj"
    if lod.exists():
        obj = lod
    if obj.exists():
        pos, nrm, uv, groups, minfo = build_mesh(obj, outline, body_frac, species)
        if species == "silverdollar":
            pos, nrm, uv, groups = pec_uv_to_dorsal(pos, nrm, uv, groups)
        if species in REEF_PEC_UV:   # (reefremake)
            pos, nrm, uv, groups = pec_uv_to_tail(pos, nrm, uv, groups, body_frac)
        write_mesh(dst / "mesh.bin", pos, nrm, uv, groups)
        tsz = MESH_TEX_MAX.get(species, 2048)
        if mesh_only:   # (the decimated atlas is baked at 1024, the mandarin's at 2048: never upsample it)
            tsz = {"mandarin": 2048}.get(species, 1024)
        od = src / "mesh" / "obj"
        # the decimated mesh has its own atlas, re-baked from the full one (decimate_fish_mesh.py)
        lodtex = obj == lod and (od / "fish_lod_albedo.png").exists()
        names = ("fish_lod_albedo.png", "fish_lod_normal.png", "fish_lod_orm.png") if lodtex else ("Image_0.png", "normal.png", "Image_1.png")
        alb = np.asarray(Image.open(od / names[0]).convert("RGB"))
        alb = reef_grade(species, alb)   # (reefremake)
        alb = reef_tail_rays(species, alb, pos, uv, groups, body_frac)   # (reefremake round 2)
        fixed = 0
        if not lodtex:
            alb, fixed = fix_dorsal_streak(alb, pos, uv, groups, outline)
        if species == "betta":
            alb = betta_scale_contrast(alb)   # (betta remake)
        if mesh_only:
            Image.fromarray(resize_tex(alb, tsz)).save(dst / "mesh_albedo.jpg", quality=85)
        else:
            Image.fromarray(resize_tex(alb, tsz)).save(dst / "mesh_albedo.png", optimize=True)
        if lodtex:
            # a baked tangent-space normal map does not match the app's tangents (it shades in blotches), so
            # the decimated mesh gets fine relief from its own albedo instead: the scales and the lateral
            # line as a high-passed height
            lum = cv2.cvtColor(alb, cv2.COLOR_RGB2GRAY).astype(np.float32) / 255
            hp = lum - cv2.GaussianBlur(lum, (0, 0), 3)
            gx = cv2.Sobel(hp, cv2.CV_32F, 1, 0, ksize=3) * 1.8
            gy = cv2.Sobel(hp, cv2.CV_32F, 0, 1, ksize=3) * 1.8
            n = np.dstack([-gx, gy, np.ones_like(gx)])
            n /= np.linalg.norm(n, axis=2, keepdims=True)
            nm = ((n * 0.5 + 0.5) * 255).clip(0, 255).astype(np.uint8)
        else:
            nm = np.asarray(Image.open(od / names[1]).convert("RGB"))
        orm = np.asarray(Image.open(od / names[2]).convert("RGB"))
        if species in ("silverdollar", "betta"):   # (betta remake: its scales tilt too)
            nm, ncells = scale_tilt_normal(alb)
            print("  scale cells (LOD):", ncells)
        if species in ("silverdollar", "betta"):
            Image.fromarray(nm).save(dst / "mesh_normal.jpg", quality=92)
        elif mesh_only:
            Image.fromarray(resize_tex(nm, 512)).save(dst / "mesh_normal.jpg", quality=90)
            Image.fromarray(resize_tex(orm, 256)).save(dst / "mesh_orm.jpg", quality=85)
        else:
            Image.fromarray(resize_tex(nm, tsz)).save(dst / "mesh_normal.png", optimize=True)
            Image.fromarray(resize_tex(orm, min(tsz, 1024))).save(dst / "mesh_orm.png", optimize=True)
        if species in ("gourami", "angelfish") or mesh_only:
            # round 3: a fin texture with soft edges. Meshy's fins are closed slabs with spiky, saw-toothed rims; the
            # fin texels fade out over the outer ~2 percent of a length from the fins' side-view silhouette, so the
            # rim is a soft membrane edge from the texture alpha, not a cut
            # (second pass: the angelfish's thin trailing streamers vanished under the outline smoothing; it gets a lighter one)
            sm_kw = {"smooth": 0.003, "thresh": 0.45, "fade": 0.01} if species == "angelfish" else {}
            fin_alpha_texture(dst, alb, pos, uv, groups[1], FIN_TEX.get(species, 512) if mesh_only else min(tsz, 1024), body=groups[0], **sm_kw)
            minfo["finAlbedo"] = "mesh_fin_albedo.png"
        minfo.update({"file": "mesh.bin", "albedo": "mesh_albedo.jpg" if mesh_only else "mesh_albedo.png",
                      "normal": "mesh_normal.jpg" if mesh_only else "mesh_normal.png",
                      "orm": "mesh_orm.jpg" if mesh_only else "mesh_orm.png",
                      "vertices": int(len(pos)), "dorsalStreakTexelsFixed": fixed,
                      "triangles": int(sum(len(g) for g in groups)), "source": obj.name})
        tvobj = od / "fish_tv.obj"
        if mesh_only and tvobj.exists():
            # the TV level: its own decimation (about 1.4 k triangles) and a 512 atlas, no normal or ORM map
            p2, n2, u2, g2, i2 = build_mesh(tvobj, outline, body_frac, species)
            if species == "silverdollar":
                p2, n2, u2, g2 = pec_uv_to_dorsal(p2, n2, u2, g2)
            if species in REEF_PEC_UV:   # (reefremake)
                p2, n2, u2, g2 = pec_uv_to_tail(p2, n2, u2, g2, body_frac)
            write_mesh(dst / "mesh_tv.bin", p2, n2, u2, g2)
            a2 = np.asarray(Image.open(od / "fish_tv_albedo.png").convert("RGB"))
            a2 = reef_grade(species, a2)   # (reefremake)
            a2 = reef_tail_rays(species, a2, p2, u2, g2, body_frac)   # (reefremake round 2)
            if species == "betta":
                a2 = betta_scale_contrast(a2)   # (betta remake)
            tvs = 1024 if species in ("mandarin", "silverdollar", "betta") else 512   # the mandarin's pattern is the whole point
            Image.fromarray(resize_tex(a2, tvs)).save(dst / "mesh_tv_albedo.jpg", quality=88)
            # (second pass: the TV level gets its own soft-rimmed fin texture; the hard slab rims showed on the TV)
            fin_alpha_texture(dst, a2, p2, u2, g2[1], FIN_TEX["betta"] if species == "betta" else 512, body=g2[0], out="mesh_tv_fin.png")
            minfo["tv"] = {"file": "mesh_tv.bin", "albedo": "mesh_tv_albedo.jpg", "finAlbedo": "mesh_tv_fin.png", "groups": i2["groups"],
                           "hinge": i2["hinge"], "pecRestAngle": i2["pecRestAngle"],
                           "triangles": int(sum(len(g) for g in g2))}
            if species in ("silverdollar", "betta"):   # (betta remake: the TV level keeps its scale tilts too)
                # (silverdollar round 2) the TV level keeps a normal map: the scale tilts (sampled without mips in the app, so
                # single scales glint) and the relief; 1024 like its atlas
                n2m, nc2 = scale_tilt_normal(resize_tex(a2, 1024))
                if species == "betta":
                    n2m = resize_tex(n2m, 512)   # (betta remake) the TV's scale tilts at 512: 1.3 MB on the GPU, not 5.3
                Image.fromarray(n2m).save(dst / "mesh_tv_normal.jpg", quality=92)
                minfo["tv"]["normal"] = "mesh_tv_normal.jpg"
                print("  scale cells (TV):", nc2)
        info["mesh"] = minfo
    # round 4: keep the eye measured on the mesh (measure_mesh_eye.py) across a re-pack
    old = dst / "fish.json"
    if old.exists() and "mesh" in info:
        om = json.loads(old.read_text()).get("mesh", {})
        for k in ("eye", "eyeSource"):
            if k in om:
                info["mesh"][k] = om[k]
        if "tv" in info["mesh"] and "eye" in om.get("tv", {}):
            info["mesh"]["tv"]["eye"] = om["tv"]["eye"]
    (dst / "fish.json").write_text(json.dumps(info, indent=1))
    print(species, "bodyFrac %.4f" % body_frac, "->", dst)
    if "mesh" in info:
        print("  mesh groups (body, fins, pectorals):", info["mesh"]["groups"],
              "hinge", info["mesh"]["hinge"], "pecRestAngle %.2f" % info["mesh"]["pecRestAngle"],
              "streak texels fixed", info["mesh"]["dorsalStreakTexelsFixed"])


def main():
    names = sys.argv[1:] or sorted(p.name for p in SRC.iterdir() if (p / "outline.json").exists())
    for n in names:
        pack(n)


if __name__ == "__main__":
    main()
