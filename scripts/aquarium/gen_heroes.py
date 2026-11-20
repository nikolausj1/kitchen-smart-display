#!/usr/bin/env python3
"""The two hero fish, built entirely in code (no Blender, no downloaded models, no image APIs).

    python3 scripts/aquarium/gen_heroes.py [arowana|stingray|all]

Writes `tvos/Resources/Aquarium/fish/arowana/` and `.../stingray/`:

- `mesh.bin` ("HRO1"): parts of skinned triangle meshes in the animal's bind space (cm, life size, +x forward,
  +y up), each vertex with two bone indices and the second bone's weight, two index lists per part (opaque skin,
  translucent fin). Read by `HeroAsset.swift`.
- `rig.json`: bones (name, bind pivot, bind direction, bind up), landmarks (eyes, spiracles, jaw), sizes.
- textures: albedo (JPEG, sRGB), normal (PNG, OpenGL convention like gen_textures.py: x = -dh/du, y = +dh/dv
  with v down the image), roughness and metalness (greyscale PNG), the fin atlas (RGBA PNG).

UVs are written in SceneKit's convention (v = 0 at the top row of the image), so a texel is (u * W, v * H).
Everything is seeded and deterministic.
"""
import json
import math
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter
from scipy.interpolate import PchipInterpolator

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "tvos/Resources/Aquarium/fish"


# ----------------------------------------------------------------------------------------------- helpers

def smooth(e0, e1, x):
    t = np.clip((np.asarray(x, dtype=np.float64) - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)


def value_noise(shape, cells, seed, octaves=4, persistence=0.5):
    """Tileable-ish fractal value noise in [0, 1] of `shape` (h, w); `cells` is the coarsest grid (cy, cx)."""
    rng = np.random.default_rng(seed)
    h, w = shape
    out = np.zeros(shape, np.float64)
    amp, tot = 1.0, 0.0
    cy, cx = cells
    for _ in range(octaves):
        g = rng.random((cy + 1, cx + 1))
        img = Image.fromarray((g * 255).astype(np.uint8)).resize((w, h), Image.BICUBIC)
        out += amp * (np.asarray(img).astype(np.float64) / 255)
        tot += amp
        amp *= persistence
        cy, cx = cy * 2, cx * 2
    return out / tot


def blur(a, r):
    if r <= 0:
        return a
    from scipy.ndimage import gaussian_filter
    return gaussian_filter(a, r, mode="nearest")


def normal_map(h, strength, wrap_x=False):
    """Height (h, w) to an OpenGL tangent-space normal map (uint8 RGB), as gen_textures.normal_from."""
    if wrap_x:
        dx = (np.roll(h, -1, 1) - np.roll(h, 1, 1))
    else:
        dx = np.gradient(h, axis=1) * 2
    dy = np.gradient(h, axis=0) * 2
    n = np.stack([-dx * strength, dy * strength, np.ones_like(h)], -1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True)
    return ((n * 0.5 + 0.5) * 255 + 0.5).clip(0, 255).astype(np.uint8)


def to_srgb8(c):
    return (np.clip(c, 0, 1) ** (1 / 2.2) * 255 + 0.5).astype(np.uint8)


def lin(rgb):
    return np.array([(v / 255.0) ** 2.2 for v in rgb])


class Part:
    """One skinned mesh part: vertices with two bones and a weight, opaque and translucent index lists."""

    def __init__(self, name):
        self.name = name
        self.pos, self.nrm, self.uv, self.b0, self.b1, self.w = [], [], [], [], [], []
        self.skin, self.fin = [], []

    def add(self, p, n, uv, b0, b1, w):
        base = len(self.pos)
        self.pos += list(map(tuple, p)); self.nrm += list(map(tuple, n)); self.uv += list(map(tuple, uv))
        self.b0 += list(b0); self.b1 += list(b1); self.w += list(w)
        return base

    @property
    def count(self):
        return len(self.pos)

    def tris(self):
        return (len(self.skin) + len(self.fin)) // 3


def grid_indices(base, nu, nv, flip=False, wrap=False):
    """Quads of a (nu x nv) vertex grid laid out u-major (index = base + i * nv + j)."""
    idx = []
    jmax = nv if wrap else nv - 1
    for i in range(nu - 1):
        for j in range(jmax):
            j1 = (j + 1) % nv
            a = base + i * nv + j; b = base + i * nv + j1
            c = base + (i + 1) * nv + j; d = base + (i + 1) * nv + j1
            if flip:
                idx += [a, b, c, b, d, c]
            else:
                idx += [a, c, b, b, c, d]
    return idx


def grid_normals(P):
    """Smooth normals of a (nu, nv, 3) grid surface by central differences (sign fixed later by the caller)."""
    du = np.gradient(P, axis=0)
    dv = np.gradient(P, axis=1)
    n = np.cross(du, dv)
    l = np.linalg.norm(n, axis=-1, keepdims=True)
    return n / np.maximum(l, 1e-12)


def write_bin(path, parts):
    with open(path, "wb") as f:
        f.write(struct.pack("<II", 0x314F_5248, len(parts)))   # "HRO1"
        for p in parts:
            name = p.name.encode()[:15].ljust(16, b"\0")
            f.write(name)
            f.write(struct.pack("<III", p.count, len(p.skin), len(p.fin)))
            buf = bytearray()
            for i in range(p.count):
                buf += struct.pack("<3f3f2fBBBBf", *p.pos[i], *p.nrm[i], *p.uv[i], p.b0[i], p.b1[i], 0, 0, p.w[i])
            f.write(buf)
            f.write(np.asarray(p.skin, np.uint32).tobytes())
            f.write(np.asarray(p.fin, np.uint32).tobytes())


def two_sided_sheet(part, P, uv, bones, thickness, nrm_hint):
    """A fin membrane: grid P (nu, nv, 3) written twice (front and back faces, offset by +-thickness/2 along the
    normal) into the fin list. `bones(p) -> (b0, b1, w)` per vertex. `nrm_hint` orients the front side."""
    nu, nv, _ = P.shape
    N = grid_normals(P)
    if np.sum(N * nrm_hint) < 0:
        N = -N
    flat = P.reshape(-1, 3); Nf = N.reshape(-1, 3); UVf = uv.reshape(-1, 2)
    bb = [bones(p) for p in flat]
    for sgn in (1, -1):
        pts = flat + Nf * (thickness * 0.5 * sgn)
        base = part.add(pts, Nf * sgn, UVf, [b[0] for b in bb], [b[1] for b in bb], [b[2] for b in bb])
        # front faces for +N
        part.fin += grid_indices(base, nu, nv, flip=(sgn < 0))
    return part


def fix_winding(part, idx_list, start):
    """Flip triangles (from `start` in idx_list) whose geometric normal disagrees with their vertex normals."""
    P = np.asarray(part.pos); Nn = np.asarray(part.nrm)
    t = np.asarray(idx_list[start:], np.int64).reshape(-1, 3)
    if len(t) == 0:
        return
    g = np.cross(P[t[:, 1]] - P[t[:, 0]], P[t[:, 2]] - P[t[:, 0]])
    s = np.sum(g * (Nn[t[:, 0]] + Nn[t[:, 1]] + Nn[t[:, 2]]), axis=1)
    bad = s < 0
    t[bad] = t[bad][:, [0, 2, 1]]
    idx_list[start:] = t.reshape(-1).tolist()


# ================================================================================================= AROWANA

AL = 46.0          # body length, cm (life size of this build; the app scales it with the cast)
S_END = 0.885      # where the body tube ends (the caudal fin carries on to s = 1)
JOINTS = [0.0, 0.06, 0.14, 0.24, 0.34, 0.44, 0.54, 0.63, 0.71, 0.78, 0.845, 0.905, 1.0]
NB = len(JOINTS) - 1

_s = [0.000, 0.012, 0.035, 0.070, 0.110, 0.160, 0.220, 0.300, 0.400, 0.500, 0.600, 0.700, 0.780, 0.840, 0.885, 1.0]
_top = [0.030, 0.035, 0.042, 0.050, 0.057, 0.061, 0.066, 0.071, 0.073, 0.071, 0.065, 0.057, 0.050, 0.043, 0.039, 0.035]
_bot = [0.024, -0.002, -0.036, -0.064, -0.082, -0.094, -0.107, -0.120, -0.126, -0.119, -0.103, -0.083, -0.064, -0.050, -0.042, -0.038]
_hw = [0.002, 0.008, 0.017, 0.027, 0.035, 0.041, 0.046, 0.049, 0.047, 0.042, 0.035, 0.027, 0.020, 0.015, 0.012, 0.010]
TOP = PchipInterpolator(_s, _top); BOT = PchipInterpolator(_s, _bot); HW = PchipInterpolator(_s, _hw)


def aro_x(s):
    return (0.40 - np.asarray(s)) * AL


def aro_section(s, a):
    """Body surface point (x, y, z) in cm at length fraction s and angle a (0 dorsal, pi ventral, z = sin a side)."""
    s = np.asarray(s, np.float64); a = np.asarray(a, np.float64)
    top, bot, hw = TOP(s), BOT(s), HW(s)
    yc = (top + bot) / 2; ry = (top - bot) / 2
    c, sn = np.cos(a), np.sin(a)
    n = np.where(c > 0, 2.3, 1.85)          # boxier back, a keel below
    ey = np.sign(c) * np.abs(c) ** (2 / n)
    ez = np.sign(sn) * np.abs(sn) ** (2 / n)
    # widest a little above the middle
    y = yc + ry * ey + ry * 0.07 * (1 - ey * ey)
    z = hw * ez * (1 - 0.12 * np.clip(-ey, 0, 1) ** 2)
    x = aro_x(s) + np.zeros_like(a)
    return np.stack([x, y * AL, z * AL], -1)


def aro_mid(s):
    return float((TOP(s) + BOT(s)) / 2 * AL)


def aro_bind_joints():
    return [np.array([float(aro_x(s)), aro_mid(min(s, S_END)), 0.0]) for s in JOINTS]


def spine_bone(s):
    """(b0, b1, w) for a vertex at length fraction s: blend of the two bones round it."""
    s = float(np.clip(s, 0, 0.9999))
    for i in range(NB):
        if s < JOINTS[i + 1]:
            t = (s - JOINTS[i]) / (JOINTS[i + 1] - JOINTS[i])
            if i == NB - 1:
                return (i, i, 0.0)
            # each bone rigid around its middle, blended across the joints
            if t < 0.5:
                if i == 0:
                    return (0, 0, 0.0)
                w = 0.5 + t
                return (i - 1, i, float(smooth(0, 1, w)))
            w = t - 0.5
            return (i, i + 1, float(smooth(0, 1, w)))
    return (NB - 1, NB - 1, 0.0)


def s_of_x(x):
    return 0.40 - x / AL


MOUTH_TIP = (0.0, 0.027)       # (s, y/L) of the lower jaw's tip
MOUTH_CORNER = (0.110, -0.026)


def mouth_line_y(s):
    """y/L of the mouth cleft at s (from the tip down and back to the corner)."""
    f = np.clip(s / MOUTH_CORNER[0], 0, 1)
    return MOUTH_TIP[1] + (MOUTH_CORNER[1] - MOUTH_TIP[1]) * (f ** 0.85)


def head_relief(S, yL):
    """Sculpt of the head (cm along the outward normal): the trap-door jaw cleft, the raised gill cover with a step
    at its free edge, the preopercle ridge, the eye socket."""
    top, bot = TOP(S), BOT(S)
    yrel = (yL - bot) / np.maximum(top - bot, 1e-6)
    d = np.zeros_like(S)
    # mouth cleft: a groove along the jaw line, the maxilla's lip standing proud above it
    dm = yL - mouth_line_y(S)
    inm = smooth(MOUTH_CORNER[0] + 0.012, MOUTH_CORNER[0] - 0.004, S)
    d += inm * (-0.22 * np.exp(-(dm / 0.0035) ** 2) + 0.10 * np.exp(-((dm - 0.007) / 0.004) ** 2))
    # gill cover: a plate standing 0.16 cm proud, stepping down at its free edge
    oper_edge = 0.212 - 0.050 * (2 * yrel - 1) ** 2
    preop = 0.150 - 0.030 * (2 * yrel - 1) ** 2
    band = smooth(0.06, 0.16, yrel) * smooth(0.95, 0.85, yrel)
    d += 0.16 * band * smooth(preop - 0.01, preop + 0.006, S) * smooth(oper_edge + 0.0015, oper_edge - 0.0025, S)
    d += 0.07 * band * np.exp(-((S - preop) / 0.0035) ** 2)
    # eye socket: a rim round the eye, the orbit sunk behind it
    s_eye = 0.074; y_eye = float(TOP(s_eye) - 0.030)
    de = np.hypot(S - s_eye, yL - y_eye)
    d += 0.10 * np.exp(-((de - 0.026) / 0.004) ** 2) - 0.08 * np.exp(-((de - 0.034) / 0.005) ** 2)
    return d * AL / 46.0


def build_arowana():
    part = Part("body")
    bones = []
    J = aro_bind_joints()
    for i in range(NB):
        d = J[i + 1] - J[i]
        bones.append({"name": f"spine{i}", "pivot": J[i].tolist(), "dir": (d / np.linalg.norm(d)).tolist(), "up": [0, 1, 0]})
    JAW, PEC_R, PEC_L, BARB_R, BARB_L = range(NB, NB + 5)   # the order the bones are appended below
    jaw_pivot = np.array([float(aro_x(MOUTH_CORNER[0])), MOUTH_CORNER[1] * AL, 0.0])
    jaw_tip = np.array([float(aro_x(0.0)), MOUTH_TIP[1] * AL, 0.0])
    jd = jaw_tip - jaw_pivot
    bones.append({"name": "jaw", "pivot": jaw_pivot.tolist(), "dir": (jd / np.linalg.norm(jd)).tolist(), "up": [0, 1, 0]})

    # ---- body tube
    ns, na = 104, 72
    t = np.linspace(0, 1, ns)
    S = S_END * (0.42 * t + 0.58 * t ** 1.6)
    S[0] = 0.0015
    A = np.linspace(0, 2 * np.pi, na + 1)          # seam duplicated for the UVs
    SS, AA = np.meshgrid(S, A, indexing="ij")
    P = aro_section(SS, AA)
    N0 = grid_normals(P)
    axis0 = np.stack([P[..., 0], np.vectorize(aro_mid)(np.clip(SS, 0, S_END)), np.zeros_like(SS)], -1)
    sg0 = np.sign(np.sum(N0 * (P - axis0), axis=-1, keepdims=True)); sg0[sg0 == 0] = 1
    P = P + N0 * sg0 * head_relief(SS, P[..., 1] / AL)[..., None]
    N = grid_normals(P)
    # outward: compare with the direction from the axis
    axis = np.stack([P[..., 0], np.vectorize(aro_mid)(np.clip(SS, 0, S_END)), np.zeros_like(SS)], -1)
    out = P - axis
    sgn = np.sign(np.sum(N * out, axis=-1, keepdims=True)); sgn[sgn == 0] = 1
    N = N * sgn
    UV = np.stack([SS / S_END, AA / (2 * np.pi)], -1)
    flatP = P.reshape(-1, 3); flatN = N.reshape(-1, 3); flatUV = UV.reshape(-1, 2)
    b0, b1, w = [], [], []
    for p in flatP:
        s = s_of_x(p[0])
        yl = p[1] / AL
        if s < MOUTH_CORNER[0] + 0.02 and yl < mouth_line_y(s) + 0.002:
            # the lower jaw: on the jaw bone, fading to the head near the corner
            f = float(smooth(MOUTH_CORNER[0] + 0.02, MOUTH_CORNER[0] - 0.035, s)) * float(smooth(mouth_line_y(s) + 0.002, mouth_line_y(s) - 0.006, yl))
            b0.append(0); b1.append(JAW); w.append(f)
        else:
            bb = spine_bone(s); b0.append(bb[0]); b1.append(bb[1]); w.append(bb[2])
    base = part.add(flatP, flatN, flatUV, b0, b1, w)
    part.skin += grid_indices(base, ns, na + 1)
    # snout tip and tail cap
    tip = aro_section(0.0, 0.0)
    ti = part.add([tip], [[1, 0.2, 0]], [[0.0, 0.25]], [0], [JAW], [0.5])
    for j in range(na):
        part.skin += [ti, base + j + 1, base + j]
    cx = float(aro_x(S_END)); cy = aro_mid(S_END)
    ci = part.add([[cx - 0.15, cy, 0]], [[-1, 0, 0]], [[1.0, 0.5]], [NB - 1], [NB - 1], [0.0])
    last = base + (ns - 1) * (na + 1)
    for j in range(na):
        part.skin += [ci, last + j, last + j + 1]
    fix_winding(part, part.skin, 0)

    # ---- eyes (landmarks; the eyeballs are built in Swift)
    s_eye = 0.074
    y_eye = float(TOP(s_eye) * AL - 0.030 * AL)
    # the angle on the section where y = y_eye (right side), by search
    aa = np.linspace(0.05, np.pi - 0.05, 400)
    pts = aro_section(np.full_like(aa, s_eye), aa)
    k = int(np.argmin(np.abs(pts[:, 1] - y_eye)))
    eye_surf = pts[k]
    eye_r = 0.0215 * AL
    eye_c = eye_surf.copy(); eye_c[2] -= eye_r * 0.42   # 58 percent out of the head
    eyes = {"right": eye_c.tolist(), "left": [eye_c[0], eye_c[1], -eye_c[2]], "radius": eye_r, "bone": 0}

    # ---- fins (translucent element). UV rects in the fin atlas (u0, v0, u1, v1).
    rect = {"dorsal": (0.00, 0.00, 1.00, 0.20), "anal": (0.00, 0.20, 1.00, 0.42), "caudal": (0.00, 0.42, 0.60, 0.72),
            "pec": (0.60, 0.42, 1.00, 0.62), "pelvic": (0.60, 0.62, 1.00, 0.72)}

    def fin_uv(nu, nv, r):
        u = np.linspace(r[0], r[2], nu); v = np.linspace(r[1], r[3], nv)
        U, V = np.meshgrid(u, v, indexing="ij")
        return np.stack([U, V], -1)

    def spine_of_point(p):
        return spine_bone(s_of_x(p[0]))

    th = 0.0012 * AL
    # dorsal fin
    ds_ = np.linspace(0.600, 0.872, 30)
    dh = PchipInterpolator([0.60, 0.64, 0.69, 0.74, 0.79, 0.835, 0.872], [0.008, 0.026, 0.046, 0.064, 0.078, 0.076, 0.050])(ds_)
    nv = 9
    Pf = np.zeros((len(ds_), nv, 3))
    for i, s in enumerate(ds_):
        b = np.array([float(aro_x(s)), float(TOP(s) * AL) - 0.12, 0.0])
        h = dh[i] * AL
        for j in range(nv):
            f = j / (nv - 1)
            # rays raked back, the outer part curving back further
            Pf[i, j] = b + np.array([-0.42 * h * f ** 1.25, h * f, 0])
    two_sided_sheet(part, Pf, fin_uv(len(ds_), nv, rect["dorsal"]), spine_of_point, th, np.array([0, 0, 1]))
    # anal fin
    as_ = np.linspace(0.520, 0.876, 34)
    ah = PchipInterpolator([0.52, 0.57, 0.64, 0.71, 0.77, 0.83, 0.876], [0.008, 0.030, 0.058, 0.082, 0.098, 0.094, 0.052])(as_)
    Pf = np.zeros((len(as_), nv, 3))
    for i, s in enumerate(as_):
        b = np.array([float(aro_x(s)), float(BOT(s) * AL) + 0.12, 0.0])
        h = ah[i] * AL
        for j in range(nv):
            f = j / (nv - 1)
            Pf[i, j] = b + np.array([-0.40 * h * f ** 1.25, -h * f, 0])
    two_sided_sheet(part, Pf, fin_uv(len(as_), nv, rect["anal"]), spine_of_point, th, np.array([0, 0, 1]))
    # caudal fin: a rounded fan from the peduncle
    sc = 0.874
    xc = float(aro_x(sc))
    yt, yb = float(TOP(sc) * AL) - 0.25, float(BOT(sc) * AL) + 0.25
    nb = 17
    Pf = np.zeros((nb, 11, 3))
    for i in range(nb):
        e = i / (nb - 1) * 2 - 1                 # -1 bottom ... +1 top
        b = np.array([xc, (yt + yb) / 2 + e * (yt - yb) / 2, 0])
        phi = e * math.radians(58)
        ln = 0.122 * AL * (1 - 0.18 * e * e)     # rounded: middle rays longest
        d = np.array([-math.cos(phi), math.sin(phi) * 0.95, 0])
        for j in range(11):
            f = j / 10
            Pf[i, j] = b + d * ln * f
    two_sided_sheet(part, Pf, fin_uv(nb, 11, rect["caudal"]), spine_of_point, th, np.array([0, 0, 1]))
    # pelvic fins (on the spine)
    for side in (1, -1):
        sp = 0.43
        b0p = np.array([float(aro_x(sp)), float(BOT(sp) * AL) + 0.35, side * 0.25])
        Pf = np.zeros((5, 7, 3))
        for i in range(5):
            bi = b0p + np.array([-i * 0.32, 0.02 * i, side * 0.05 * i])
            ln = 0.062 * AL * (1 - 0.35 * i / 4)
            d = np.array([-0.80, -0.52, side * 0.30]); d /= np.linalg.norm(d)
            for j in range(7):
                Pf[i, j] = bi + d * ln * (j / 6)
        two_sided_sheet(part, Pf, fin_uv(5, 7, rect["pelvic"]), spine_of_point, th * 0.8, np.array([0, 0, side]))
    # pectoral fins: long, low, on their own bones
    pec_info = {}
    for side, bone in ((1, PEC_R), (-1, PEC_L)):
        sp = 0.168
        ins = np.array([float(aro_x(sp)), float(BOT(sp) * AL) + 0.012 * AL, side * float(HW(sp)) * AL * 0.55])
        d = np.array([-0.80, -0.42, side * 0.42]); d /= np.linalg.norm(d)
        nrm = np.cross(d, np.array([1.0, 0, 0]) * 0 + np.array([0, 0, side]))
        nrm = np.cross(np.array([1.0, 0.0, 0.0]), d) * side
        nrm = nrm / np.linalg.norm(nrm)
        bones.append({"name": "pecR" if side > 0 else "pecL", "pivot": ins.tolist(), "dir": d.tolist(), "up": nrm.tolist()})
        nbp = 6
        Pf = np.zeros((nbp, 9, 3))
        for i in range(nbp):
            # insertion runs back a little; leading ray longest
            bi = ins + np.array([-i * 0.28, -0.02 * i, 0])
            ln = 0.150 * AL * (1 - 0.55 * (i / (nbp - 1)) ** 1.3)
            di = d + np.array([0.0, -0.10 * i / nbp, -side * 0.12 * i / nbp]); di /= np.linalg.norm(di)
            for j in range(9):
                f = j / 8
                Pf[i, j] = bi + di * ln * f + nrm * (0.01 * AL * math.sin(math.pi * f) * 0.4)
        two_sided_sheet(part, Pf, fin_uv(nbp, 9, rect["pec"]), lambda p, b=bone: (b, b, 0.0), th * 0.8, nrm)
        pec_info["R" if side > 0 else "L"] = {"pivot": ins.tolist(), "dir": d.tolist()}
    # ---- barbels (skin element), on their own bones
    for side, bone in ((1, BARB_R), (-1, BARB_L)):
        b0p = np.array([float(aro_x(0.004)) - 0.05, (MOUTH_TIP[1] - 0.010) * AL, side * 0.0045 * AL])
        d = np.array([0.78, 0.52, side * 0.30]); d /= np.linalg.norm(d)
        bones.append({"name": "barbR" if side > 0 else "barbL", "pivot": b0p.tolist(), "dir": d.tolist(), "up": [0, 1, 0]})
        ln = 0.070 * AL
        nr, nside = 10, 10
        upv = np.array([0, 1.0, 0]) - d * d[1]; upv /= np.linalg.norm(upv)
        sv = np.cross(d, upv)
        Pb = np.zeros((nr, nside + 1, 3)); Nb = np.zeros_like(Pb)
        for i in range(nr):
            f = i / (nr - 1)
            c = b0p + d * ln * f + upv * (0.12 * ln * f * f)    # a gentle upward curl
            r = 0.0048 * AL * (1 - 0.72 * f)
            for j in range(nside + 1):
                a = j / nside * 2 * np.pi
                nn = sv * math.cos(a) + upv * math.sin(a)
                Pb[i, j] = c + nn * r; Nb[i, j] = nn
        uvb = np.zeros((nr, nside + 1, 2)); uvb[..., 0] = 0.06; uvb[..., 1] = 0.20
        bb = part.add(Pb.reshape(-1, 3), Nb.reshape(-1, 3), uvb.reshape(-1, 2), [bone] * (nr * (nside + 1)), [bone] * (nr * (nside + 1)), [0.0] * (nr * (nside + 1)))
        st = len(part.skin)
        part.skin += grid_indices(bb, nr, nside + 1)
        endc = Pb[-1].mean(0) + d * 0.05
        ei = part.add([endc], [d], [[0.06, 0.20]], [bone], [bone], [0.0])
        for j in range(nside):
            part.skin += [ei, bb + (nr - 1) * (nside + 1) + j, bb + (nr - 1) * (nside + 1) + j + 1]
        fix_winding(part, part.skin, st)

    rig = {
        "name": "arowana", "length": AL, "joints": [float(s) for s in JOINTS], "bones": bones,
        "jointPositions": [j.tolist() for j in J],
        "eyes": eyes, "pectorals": pec_info,
        "halfHeight": float((TOP(0.4) - BOT(0.4)) / 2 * AL), "halfWidth": float(HW(0.4) * AL),
        "topAboveAxis": float(TOP(0.8) * AL - aro_mid(0.8) + 0.078 * AL),
        "triangles": part.tris(),
    }
    return part, rig


def paint_arowana(W=2048, H=1024, seed=11):
    """Body atlas: u = s / S_END along the body, v = a / 2pi around (0 dorsal, 0.5 ventral)."""
    px = (np.arange(W) + 0.5) / W
    py = (np.arange(H) + 0.5) / H
    U, V = np.meshgrid(px, py)                      # (H, W)
    S = U * S_END
    Aang = V * 2 * np.pi
    q = np.where(V <= 0.5, V * 2, (1 - V) * 2)      # 0 dorsal midline ... 1 ventral midline, both sides
    right = V <= 0.5
    top, bot = TOP(S), BOT(S)
    c = np.cos(Aang)
    n = np.where(c > 0, 2.3, 1.85)
    ey = np.sign(c) * np.abs(c) ** (2 / n)
    yL = (top + bot) / 2 + (top - bot) / 2 * ey + (top - bot) / 2 * 0.07 * (1 - ey * ey)
    yrel = (yL - bot) / np.maximum(top - bot, 1e-6)        # 0 belly ... 1 back
    oper_edge = 0.212 - 0.050 * (2 * yrel - 1) ** 2         # s of the gill cover's free edge (convex backward)

    # ---- the scale lattice (from the gill cover's edge to the peduncle)
    s0, s1 = 0.165, 0.872
    ncol = 24
    ds = (s1 - s0) / ncol
    q0, q1 = 0.070, 0.965
    nrow = 8
    dq = (q1 - q0) / nrow
    Rs, Rq = ds * 0.95, dq * 0.68
    colf = (S - s0) / ds
    best_col = np.full(S.shape, 1e9)
    best = {k: np.zeros(S.shape) for k in ("ls", "lq", "rho", "id")}
    inside_any = np.zeros(S.shape, bool)
    for dc in (-1, 0, 1, 2):
        col = np.floor(colf) + dc
        par = np.mod(col, 2)
        rowf = (q - q0) / dq - 0.5 * par
        for dr in (-1, 0, 1):
            row = np.floor(rowf) + dr
            cs = s0 + (col + 0.5) * ds
            cq = q0 + (row + 0.5 + 0.5 * par) * dq
            ls = (S - cs) / Rs
            lq = (q - cq) / Rq
            # rounder at the free rear edge, squarer at the buried front
            rho = np.where(ls > 0, np.sqrt(ls ** 2 + lq ** 2), (np.abs(ls) ** 3 + np.abs(lq) ** 3) ** (1 / 3))
            valid = (col >= 0) & (col < ncol) & (row >= -1) & (row <= nrow) & (rho < 1)
            pri = col + 0.01 * row
            take = valid & (pri < best_col)
            best_col = np.where(take, pri, best_col)
            for kname, val in (("ls", ls), ("lq", lq), ("rho", rho), ("id", col * 131 + row * 7 + np.where(right, 0, 5000))):
                best[kname] = np.where(take, val, best[kname])
            inside_any |= valid
    scale_zone = inside_any & (S > oper_edge + 0.003) & (q > 0.05) & (q < 0.985)
    ls, lq, rho, sid = best["ls"], best["lq"], best["rho"], best["id"]
    h1 = np.mod(np.sin(sid * 12.9898 + 4.1) * 43758.5453, 1.0)
    h2 = np.mod(np.sin(sid * 78.233 + 1.7) * 24634.6345, 1.0)
    h3 = np.mod(np.sin(sid * 39.425 + 9.3) * 14523.1230, 1.0)

    # ---- heights: a shallow plate rising to its free rear edge, a rounded rim, a random tilt per scale
    rise = smooth(-1.0, 0.9, ls)
    dome = (1 - np.clip(rho, 0, 1) ** 2) * 0.30
    rim = smooth(0.78, 0.92, rho) * (1 - smooth(0.93, 1.0, rho))
    tilt = (h1 - 0.5) * 2.0 * lq + (h2 - 0.5) * 1.1 * ls   # each scale its own mirror angle
    hs = 0.55 * rise + dome + 0.16 * rim + 0.30 * tilt
    ang = np.arctan2(lq, ls + 0.9)
    hs += 0.025 * (0.5 + 0.5 * np.cos(ang * 20)) * smooth(0.3, 0.75, rho)
    height = np.where(scale_zone, hs, 0.0)

    # ---- colour: a cool silver field, a gold rim round it, a pink margin, a dark gap line
    silver = lin((178, 186, 180)); steel = lin((96, 108, 104)); gold = lin((214, 186, 122)); pink = lin((214, 112, 120))
    rose = lin((180, 74, 88)); bronze = lin((70, 76, 56)); belly = lin((236, 234, 226)); headc = lin((176, 172, 150))
    warm = np.clip(0.35 + 0.30 * (h3 - 0.5) + 0.30 * smooth(0.4, 0.85, S), 0, 1)[..., None]
    field = silver * (1 - warm * 0.5) + gold * warm * 0.5
    field = field * (1 - 0.35 * smooth(0.25, -0.9, ls)[..., None]) + steel * 0.35 * smooth(0.25, -0.9, ls)[..., None]
    rimc = (smooth(0.62, 0.86, rho) * 0.65)[..., None]
    colr = field * (1 - rimc) + gold * rimc
    edge = (smooth(0.80, 0.93, rho) * smooth(-0.5, 0.25, ls))
    pinkness = (0.45 + 0.55 * smooth(0.30, 0.80, S)) * (0.6 + 0.4 * smooth(0.2, 0.8, q))
    e = (edge * pinkness)[..., None]
    pk = pink * (1 - smooth(0.6, 0.9, S)[..., None]) + rose * smooth(0.6, 0.9, S)[..., None]
    colr = colr * (1 - e * 0.8) + pk * e * 0.8
    line = smooth(0.94, 0.99, rho) * smooth(-0.3, 0.3, ls)
    colr = colr * (1 - 0.55 * line[..., None])
    # the pocket where a scale goes under the one in front: a soft shadow
    pocket = smooth(-0.2, -0.95, ls)
    colr = colr * (1 - 0.25 * pocket[..., None])
    col = colr * (0.88 + 0.24 * h3[..., None])
    # back and belly
    backf = smooth(0.42, 0.06, q)[..., None] ** 1.3   # olive-grey back fading down the flank
    backn = value_noise((H, W), (6, 24), seed + 1, 4)[..., None]
    col = col * (1 - backf) + bronze * (0.75 + 0.5 * backn) * backf
    bellyf = smooth(0.86, 0.98, q)[..., None]
    col = col * (1 - bellyf * 0.6) + belly * bellyf * 0.6
    # lateral line: a small pore near the rear of each scale it crosses
    ql = 0.47 - 0.06 * smooth(0.5, 0.2, S)
    pore = scale_zone & (np.hypot((ls - 0.35) / 0.10, (q - ql) / 0.010) < 1)
    col = np.where(pore[..., None], col * 0.6, col)
    height = np.where(pore, height - 0.15, height)

    # ---- head: bony plates, the gill cover with its pink membrane, the mouth, the eye socket, nostrils
    head = ~scale_zone & (S < 0.24)
    hn = value_noise((H, W), (12, 48), seed + 2, 5)
    headcol = headc * (0.88 + 0.24 * hn[..., None])
    darktop = smooth(0.50, 0.05, q)[..., None]
    headcol = headcol * (1 - darktop * 0.8) + bronze * darktop * 0.8
    preop = 0.150 - 0.030 * (2 * yrel - 1) ** 2
    oper = head & (S < oper_edge) & (S > preop - 0.004) & (yrel > 0.10) & (yrel < 0.88)
    membf = smooth(oper_edge - 0.012, oper_edge - 0.006, S) * smooth(oper_edge + 0.004, oper_edge, S) * smooth(0.02, 0.12, yrel) * smooth(0.98, 0.86, yrel)
    memb = membf > 0.5
    headcol = headcol * (1 - 0.5 * membf[..., None]) + rose * 0.5 * membf[..., None]
    hh = 0.20 * hn
    hh = hh + np.where(oper, 0.28 * smooth(preop, oper_edge - 0.004, S), 0.0)
    hh = hh - 0.12 * membf
    hh = hh + 0.14 * smooth(0.005, 0.0, np.abs(S - preop)) * (yrel > 0.1) * (yrel < 0.85)
    # infraorbital plates: arcs under and behind the eye
    s_eye = 0.074
    y_eye = float(TOP(s_eye) - 0.030)
    de = np.hypot(S - s_eye, yL - y_eye)
    for rr_ in ():
        arc = smooth(0.0022, 0.0, np.abs(de - rr_)) * (yL < y_eye + 0.004)
        hh = hh + 0.10 * arc
        headcol = headcol * (1 - 0.12 * arc[..., None])
    # mouth: the cleft (thin, dark red-brown), a bright lip of the maxilla above, a pale chin below
    ml = mouth_line_y(S)
    dmouth = yL - ml
    inmouth = S < MOUTH_CORNER[0] + 0.004
    cleft = inmouth & (np.abs(dmouth) < 0.0022)
    maxilla = inmouth & (dmouth > 0.0015) & (dmouth < 0.010)
    chinf = smooth(-0.002, -0.010, dmouth) * smooth(MOUTH_CORNER[0] + 0.02, MOUTH_CORNER[0] - 0.02, S)
    chin = chinf > 0.5
    headcol = np.where(maxilla[..., None], headcol * 1.12, headcol)
    headcol = headcol * (1 - 0.25 * chinf[..., None]) + belly * 0.25 * chinf[..., None]
    headcol = np.where(cleft[..., None], lin((70, 36, 34)), headcol)
    hh = np.where(cleft, hh - 0.45, hh)
    hh = np.where(maxilla, hh + 0.20 * smooth(0.010, 0.003, dmouth), hh)
    hh = hh + 0.10 * chinf
    socket = (de < 0.0240) & (de > 0.0205)
    headcol = np.where(socket[..., None], headcol * 0.55, headcol)
    hh = np.where(socket, hh + 0.15 * smooth(0.0195, 0.0255, de), hh)
    for (sn_, yn_) in ((0.038, y_eye + 0.004), (0.050, y_eye + 0.010)):
        dn = np.hypot(S - sn_, yL - yn_)
        headcol = np.where((dn < 0.0020)[..., None], headcol * 0.5, headcol)
        hh = np.where(dn < 0.0020, hh - 0.2, hh)
    # the barbels' texels (u 0.06, v 0.20): gold-pink, no features
    col = np.where(head[..., None], headcol, col)
    height = np.where(head, hh, height)
    # the scales' front edge just behind the membrane: a soft blend so no seam shows
    band = (S > oper_edge) & (S < oper_edge + 0.012)
    bw = smooth(oper_edge, oper_edge + 0.012, S)[..., None]
    col = np.where(band[..., None], headcol * (1 - bw) + col * bw, col)
    tailf = smooth(0.80, 0.88, S)[..., None]
    col = col * (1 - tailf * 0.35) + rose * tailf * 0.35
    fine = value_noise((H, W), (32, 128), seed + 3, 3)
    col = col * (0.93 + 0.14 * fine[..., None])

    # ---- metalness and roughness
    metal = np.where(scale_zone, 0.90 - 0.40 * e[..., 0] - 0.45 * pocket, 0.55)
    metal = np.where(head, 0.60 - 0.45 * cleft, metal)
    metal = metal * (1 - 0.55 * backf[..., 0])
    metal = np.where(pore, 0.25, metal)
    rough = np.where(scale_zone, 0.30 + 0.10 * h2 + 0.12 * e[..., 0] + 0.16 * pocket + 0.10 * line, 0.36)   # the surround map is coarse: a mirror would show its texels
    rough = np.where(head, 0.28 + 0.12 * hn, rough)
    rough = rough + 0.18 * backf[..., 0]
    rough = np.where(cleft, 0.6, rough)
    height = blur(height, 0.6)
    nmap = normal_map(height, strength=11.0)
    return to_srgb8(col), nmap, np.clip(rough, 0, 1), np.clip(metal, 0, 1)


def paint_fins(W=1024, H=1024, seed=21, kind="arowana"):
    """Fin atlas (RGBA): rays along v of each rect, membrane between, pink-rose over gold at the base."""
    rng = np.random.default_rng(seed)
    img = np.zeros((H, W, 4), np.float64)
    rects = {"dorsal": ((0.00, 0.00, 1.00, 0.20), 22), "anal": ((0.00, 0.20, 1.00, 0.42), 26), "caudal": ((0.00, 0.42, 0.60, 0.72), 17),
             "pec": ((0.60, 0.42, 1.00, 0.62), 9), "pelvic": ((0.60, 0.62, 1.00, 0.72), 6)}
    yy, xx = np.mgrid[0:H, 0:W]
    U = (xx + 0.5) / W; V = (yy + 0.5) / H
    gold = lin((150, 124, 70)); pink = lin((168, 70, 80)); rose = lin((120, 40, 52)); dark = lin((70, 34, 38))
    for name, (r, nrays) in rects.items():
        inr = (U >= r[0]) & (U < r[2]) & (V >= r[1]) & (V < r[3])
        u = (U - r[0]) / (r[2] - r[0]); v = (V - r[1]) / (r[3] - r[1])   # u along the base, v base -> edge
        # rays: evenly spaced along u, they fork toward the edge
        fu = u * (nrays - 1)
        d = np.abs(fu - np.round(fu))
        forked = np.abs(np.mod(fu * 2, 1.0) - 0.5) * 2         # the branches beyond v ~ 0.55
        dr = np.where(v > 0.55, np.minimum(d, np.abs(forked - 1) * 0.5 + 0.0 * d), d)
        ray = smooth(0.16, 0.04, dr) * (1 - 0.35 * smooth(0.6, 1.0, v))
        # segment joints on the rays
        seg = 0.5 + 0.5 * np.cos(v * 2 * np.pi * 9)
        ray = ray * (1 - 0.25 * smooth(0.7, 1.0, seg))
        # colour: gold at the base, pink to rose toward the edge, a dark submarginal band on dorsal/anal/caudal
        f = smooth(0.0, 0.85, v)[..., None]
        c = gold * (1 - f) + pink * f
        if name in ("dorsal", "anal", "caudal"):
            c = c * (1 - smooth(0.70, 0.88, v)[..., None] * 0.5) + rose * smooth(0.70, 0.88, v)[..., None] * 0.5
        mott = value_noise((H, W), (8, 8), seed + hash(name) % 97, 3)[..., None]
        c = c * (0.88 + 0.24 * mott)
        c = c * (0.62 + 0.55 * ray[..., None])
        a = 0.42 + 0.50 * ray + 0.10 * np.clip(1 - v, 0, 1)
        # soft outer edge and the rounded corners of the outline
        a = a * smooth(1.0, 0.96, v) * smooth(0.0, 0.03, u) * smooth(1.0, 0.97, u)
        if name in ("dorsal", "anal"):
            a = a * smooth(0.0, 0.10, u + (1 - v) * 0.2)
        if name == "caudal":
            a = a * smooth(1.0, 0.92, v + 0.05 * (2 * u - 1) ** 2)
        a = a * (0.95 + 0.05 * mott[..., 0])
        img[inr, :3] = c[inr]; img[inr, 3] = a[inr]
    out = np.zeros((H, W, 4), np.uint8)
    out[..., :3] = to_srgb8(img[..., :3]); out[..., 3] = (np.clip(img[..., 3], 0, 1) * 255 + 0.5).astype(np.uint8)
    return out


# ================================================================================================ STINGRAY

RR = 15.0          # disc radius, cm (30 cm disc)
TAIL_L = 24.0      # tail length from the disc's rear edge


def disc_R(theta):
    """Disc outline radius at angle theta (0 forward, +-pi back): a little longer than wide, blunt in front."""
    return RR * (1 + 0.035 * np.cos(2 * theta) - 0.018 * np.cos(theta) - 0.012 * np.cos(3 * theta))


def disc_top(x, z):
    """Height of the dorsal surface over the mid plane (cm)."""
    r = np.sqrt(x ** 2 + z ** 2) / RR
    rb = np.sqrt(((x + 0.06 * RR) / (0.52 * RR)) ** 2 + (z / (0.40 * RR)) ** 2)
    dome = 2.6 * np.exp(-rb ** 2.2)
    flat = 0.42 * (1 - np.clip(r, 0, 1) ** 2) ** 1.5
    h = 0.16 + dome + flat
    # eye turrets
    for zs in (-1, 1):
        de = np.sqrt((x - EYE_X) ** 2 + (z - zs * EYE_Z) ** 2)
        h = h + 0.55 * np.exp(-(de / 1.05) ** 2.0)
        ds_ = np.sqrt(((x - SPIR_X) / 0.75) ** 2 + ((z - zs * (EYE_Z + 0.15)) / 0.45) ** 2)
        h = h - 0.18 * np.exp(-ds_ ** 2)
    return h


def disc_bot(x, z):
    r = np.sqrt(x ** 2 + z ** 2) / RR
    rb = np.sqrt(((x + 0.02 * RR) / (0.55 * RR)) ** 2 + (z / (0.42 * RR)) ** 2)
    return -(0.12 + 0.95 * np.exp(-rb ** 2.2) + 0.22 * (1 - np.clip(r, 0, 1) ** 2) ** 1.5)


EYE_X, EYE_Z = 0.28 * RR, 0.135 * RR
SPIR_X = EYE_X - 1.25
MOUTH_X = 0.30 * RR


def build_stingray():
    disc = Part("disc")
    nr, na = 36, 128
    t = np.linspace(0, 1, nr)
    rr = 1 - (1 - t) ** 1.6                       # denser toward the margin
    rr[0] = 0.0
    th = np.linspace(-np.pi, np.pi, na + 1)[:-1]
    R_t, TH = np.meshgrid(rr, th, indexing="ij")
    Rth = disc_R(TH)
    X = R_t * Rth * np.cos(TH); Z = -R_t * Rth * np.sin(TH)
    margin_scale = 0.985                          # the rim ring closes the edge
    X *= margin_scale; Z *= margin_scale

    def uv_top(x, z):
        return np.stack([0.25 + 0.25 * (z / (1.1 * RR)), 0.5 - 0.5 * (x / (1.1 * RR))], -1)

    def uv_bot(x, z):
        return np.stack([0.75 - 0.25 * (z / (1.1 * RR)), 0.5 - 0.5 * (x / (1.1 * RR))], -1)

    # top surface
    Yt = disc_top(X, Z)
    Pt = np.stack([X, Yt, Z], -1)
    Nt = grid_normals(np.concatenate([Pt, Pt[:, :1]], 1))[:, :-1]
    Nt = Nt * np.sign(Nt[..., 1:2] + 1e-9)
    Nt[0] = [0, 1, 0]
    bt = disc.add(Pt.reshape(-1, 3), Nt.reshape(-1, 3), uv_top(X, Z).reshape(-1, 2), [0] * Pt[..., 0].size, [0] * Pt[..., 0].size, [0.0] * Pt[..., 0].size)
    disc.skin += grid_indices(bt, nr, na, wrap=True)
    # bottom surface
    Yb = disc_bot(X, Z)
    Pb = np.stack([X, Yb, Z], -1)
    Nb = grid_normals(np.concatenate([Pb, Pb[:, :1]], 1))[:, :-1]
    Nb = Nb * -np.sign(Nb[..., 1:2] + 1e-9)
    Nb[0] = [0, -1, 0]
    bb = disc.add(Pb.reshape(-1, 3), Nb.reshape(-1, 3), uv_bot(X, Z).reshape(-1, 2), [0] * Pb[..., 0].size, [0] * Pb[..., 0].size, [0.0] * Pb[..., 0].size)
    disc.skin += grid_indices(bb, nr, na, wrap=True, flip=True)
    # rim: a half round joining the last rings
    nrim = 7
    xt, zt = X[-1], Z[-1]
    ytop, ybot = Yt[-1], Yb[-1]
    ym = (ytop + ybot) / 2; hr = (ytop - ybot) / 2
    outdir = np.stack([np.cos(th), np.zeros_like(th), -np.sin(th)], -1)
    rim_P = np.zeros((nrim, na, 3)); rim_N = np.zeros_like(rim_P); rim_UV = np.zeros((nrim, na, 2))
    for k in range(nrim):
        a = math.pi / 2 - k / (nrim - 1) * math.pi        # +90 top ... -90 bottom
        ext = (1 - margin_scale) * disc_R(th) + hr * 1.2
        rim_P[k] = np.stack([xt, ym, zt], -1) + outdir * (ext * math.cos(a))[:, None] + np.array([0, 1, 0]) * (hr * math.sin(a))[:, None]
        n_ = outdir * math.cos(a) + np.array([0, 1.0, 0]) * math.sin(a)
        rim_N[k] = n_ / np.linalg.norm(n_, axis=-1, keepdims=True)
        rim_UV[k] = uv_top(rim_P[k][:, 0], rim_P[k][:, 2]) if k < nrim // 2 + 1 else uv_bot(rim_P[k][:, 0], rim_P[k][:, 2])
    # connect: top last ring -> rim -> bottom last ring
    br = disc.add(rim_P.reshape(-1, 3), rim_N.reshape(-1, 3), rim_UV.reshape(-1, 2), [0] * nrim * na, [0] * nrim * na, [0.0] * nrim * na)
    st = len(disc.skin)
    disc.skin += grid_indices(br, nrim, na, wrap=True)
    lt = bt + (nr - 1) * na; lb = bb + (nr - 1) * na
    for j in range(na):
        j1 = (j + 1) % na
        disc.skin += [lt + j, br + j, lt + j1, lt + j1, br + j, br + j1]
        disc.skin += [lb + j, lb + j1, br + (nrim - 1) * na + j, lb + j1, br + (nrim - 1) * na + j1, br + (nrim - 1) * na + j]
    fix_winding(disc, disc.skin, 0)

    # ---- tail (skinned) with pelvic fins and the spine
    tail = Part("tail")
    NT = 8
    x0 = -0.90 * RR
    tj = [np.array([x0 - TAIL_L * (i / NT) ** 1.0, 0.25, 0.0]) for i in range(NT + 1)]
    bones = []
    for i in range(NT):
        d = tj[i + 1] - tj[i]
        bones.append({"name": f"tail{i}", "pivot": tj[i].tolist(), "dir": (d / np.linalg.norm(d)).tolist(), "up": [0, 1, 0]})
    nl, ns_ = 64, 20
    L = np.linspace(0, 1, nl)
    Pt = np.zeros((nl, ns_ + 1, 3)); Ntl = np.zeros_like(Pt); UVt = np.zeros((nl, ns_ + 1, 2))
    btl, b1l, wl = [], [], []
    for i, f in enumerate(L):
        cx = x0 + 1.2 - (TAIL_L + 1.2) * f
        hw = 1.75 * (1 - f) ** 1.15 + 0.10
        hh = 1.15 * (1 - f) ** 1.05 + 0.09
        # a lateral keel fold in the outer half
        for j in range(ns_ + 1):
            a = j / ns_ * 2 * np.pi
            c, s = math.cos(a), math.sin(a)
            keel = 1 + 0.25 * smooth(0.35, 0.6, f) * (1 - smooth(0.85, 1.0, f)) * math.exp(-(s / 0.25) ** 2)
            y = 0.25 + hh * (c if c > 0 else c * 0.75)
            z = hw * s * keel
            Pt[i, j] = [cx, y, z]
            UVt[i, j] = [f, j / ns_]
    Ntl = grid_normals(Pt)
    # outward
    axis = np.stack([Pt[..., 0], np.full(Pt[..., 0].shape, 0.25), np.zeros(Pt[..., 0].shape)], -1)
    sg = np.sign(np.sum(Ntl * (Pt - axis), -1, keepdims=True)); sg[sg == 0] = 1
    Ntl = Ntl * sg

    def tail_bone(x):
        f = np.clip((x0 - x) / TAIL_L, 0, 0.9999) * NT
        i = int(f); w = f - i
        if i >= NT - 1:
            return (NT - 1, NT - 1, 0.0)
        return (i, i + 1, float(w))
    flat = Pt.reshape(-1, 3)
    bl = [tail_bone(p[0]) for p in flat]
    base = tail.add(flat, Ntl.reshape(-1, 3), UVt.reshape(-1, 2), [b[0] for b in bl], [b[1] for b in bl], [b[2] for b in bl])
    tail.skin += grid_indices(base, nl, ns_ + 1)
    tip = Pt[-1].mean(0) + np.array([-0.15, 0, 0])
    ti = tail.add([tip], [[-1, 0, 0]], [[1.0, 0.5]], [NT - 1], [NT - 1], [0.0])
    for j in range(ns_):
        tail.skin += [ti, base + (nl - 1) * (ns_ + 1) + j, base + (nl - 1) * (ns_ + 1) + j + 1]
    fix_winding(tail, tail.skin, 0)
    # the spine (stinger): a flat serrated blade on top at 40 percent of the tail, pointing back
    f0 = 0.40
    xs0 = x0 - TAIL_L * f0
    hh0 = 1.15 * (1 - f0) ** 1.05 + 0.09
    blen = 4.2
    nbl = 16
    Pbl = np.zeros((nbl, 3, 3))
    for i in range(nbl):
        f = i / (nbl - 1)
        x = xs0 - blen * f
        w = 0.26 * (1 - f) ** 0.8 * (1 + 0.25 * (i % 2))          # serration
        y = 0.25 + hh0 * (1 - 0.35 * f) + 0.08 + 0.35 * f
        Pbl[i, 0] = [x, y, -w]; Pbl[i, 1] = [x, y + 0.07 * (1 - f), 0]; Pbl[i, 2] = [x, y, w]
    uvbl = np.zeros((nbl, 3, 2)); uvbl[..., 0] = 0.98; uvbl[..., 1] = 0.05
    for sgn in (1, -1):
        Nbl = np.tile(np.array([0, sgn, 0.0]), (nbl, 3, 1))
        flatb = Pbl.reshape(-1, 3) + np.array([0, -0.03 if sgn < 0 else 0, 0])
        bls = [tail_bone(p[0]) for p in flatb]
        bs = tail.add(flatb, Nbl.reshape(-1, 3), uvbl.reshape(-1, 2), [b[0] for b in bls], [b[1] for b in bls], [b[2] for b in bls])
        st = len(tail.skin)
        tail.skin += grid_indices(bs, nbl, 3, flip=sgn < 0)
        fix_winding(tail, tail.skin, st)
    # pelvic fins: rounded lobes beside the tail base, under the disc's rear edge
    for side in (1, -1):
        npf = 9
        Pp = np.zeros((npf, 6, 3))
        for i in range(npf):
            a = i / (npf - 1)
            bx = -0.80 * RR + 0.6 - 2.6 * a
            bz = side * (1.2 + 0.2 * a)
            for j in range(6):
                f = j / 5
                ln = 2.4 * math.sin(math.pi * (0.15 + 0.85 * a)) ** 0.6 + 0.3
                Pp[i, j] = [bx - 0.6 * f * ln, -0.15 - 0.10 * f, bz + side * ln * f]
        uvp = np.zeros((npf, 6, 2)); uvp[..., 0] = 0.02 + 0.10 * np.linspace(0, 1, npf)[:, None]; uvp[..., 1] = 0.5 + 0.4 * np.linspace(0, 1, 6)[None, :]
        for sgn in (1, -1):
            Npf = np.tile(np.array([0, sgn, 0.0]), (npf, 6, 1))
            fp = Pp.reshape(-1, 3) + np.array([0, 0.08 * sgn, 0])
            bs = tail.add(fp, Npf.reshape(-1, 3), uvp.reshape(-1, 2), [0] * fp.shape[0], [0] * fp.shape[0], [0.0] * fp.shape[0])
            st = len(tail.skin)
            tail.skin += grid_indices(bs, npf, 6, flip=sgn < 0)
            fix_winding(tail, tail.skin, st)

    rig = {
        "name": "stingray", "radius": RR, "tailLength": TAIL_L, "bones": bones,
        "tailJoints": [j.tolist() for j in tj],
        "eyes": {"x": EYE_X, "z": EYE_Z, "y": float(disc_top(EYE_X, EYE_Z)), "radius": 0.48},
        "spiracle": {"x": SPIR_X, "z": EYE_Z + 0.15, "y": float(disc_top(SPIR_X, EYE_Z + 0.15))},
        "underside": float(disc_bot(0.0, 0.0)), "marginTop": float(disc_top(RR * 0.98, 0)), "marginBottom": float(disc_bot(RR * 0.98, 0)),
        "outline": [0.035, -0.018, -0.012], "triangles": disc.tris() + tail.tris(),
    }
    return [disc, tail], rig


def poisson(rng, n_try, rmin_fn, region_fn, max_n):
    pts = []
    for _ in range(n_try):
        p = rng.uniform(-1.05, 1.05, 2)
        if not region_fn(p):
            continue
        r = rmin_fn(p)
        if all(np.hypot(*(p - q[:2])) > (r + q[2]) * 1.15 for q in pts):
            pts.append((p[0], p[1], r))
            if len(pts) >= max_n:
                break
    return pts


def paint_stingray(W=2048, H=1024, seed=31):
    rng = np.random.default_rng(seed)
    half = W // 2
    yy, xx = np.mgrid[0:H, 0:half]
    # disc coordinates of each texel of the top square (x forward, z across), in units of RR
    zt = ((xx + 0.5) / half - 0.5) * 2 * 1.1
    xt = (0.5 - (yy + 0.5) / H) * 2 * 1.1
    r = np.hypot(xt, zt)
    theta = np.arctan2(-zt, xt)
    rn = r / (disc_R(theta) / RR)
    # ---- top: chocolate brown, mottled, orange ocelli with black rings
    n1 = value_noise((H, half), (5, 5), seed + 1, 5)
    n2 = value_noise((H, half), (18, 18), seed + 2, 4)
    brown = lin((70, 46, 28)); dark = lin((34, 22, 14)); tan = lin((128, 92, 58))
    col = brown * (0.75 + 0.5 * n1[..., None])
    reticul = smooth(0.42, 0.62, np.abs(n2 - 0.5) * 2)
    col = col * (1 - 0.35 * reticul[..., None]) + dark * 0.35 * reticul[..., None]
    col = col * (1 - smooth(0.25, 0.0, r)[..., None] * 0.15)
    height = 0.15 * n2
    # ocelli
    orange = lin((222, 118, 30)); yellow = lin((240, 190, 92)); black = lin((14, 10, 8))

    def region(p):
        rr_ = math.hypot(*p)
        th_ = math.atan2(-p[1], p[0])
        lim = float(disc_R(th_) / RR) * 0.97
        if rr_ > lim:
            return False
        # not on the eyes
        for zs in (-1, 1):
            if math.hypot(p[0] - EYE_X / RR, p[1] - zs * EYE_Z / RR) < 0.09:
                return False
        return True
    spots = poisson(rng, 30000, lambda p: (0.028 + 0.050 * min(1, math.hypot(*p)) ** 1.3) * rng.uniform(0.7, 1.35), region, 170)
    oc = np.zeros((H, half)); ring = np.zeros((H, half)); twotone = np.zeros((H, half))
    for (sx, sz, sr) in spots:
        d = np.hypot((xt - sx), (zt - sz)) / sr
        # slightly irregular shape
        ang = np.arctan2(zt - sz, xt - sx)
        wob = 1 + 0.13 * np.sin(ang * 2 + sx * 10) + 0.08 * np.sin(ang * 3 + sz * 7) + 0.05 * np.sin(ang * 5 + sx * 3)
        d = d / wob
        oc = np.maximum(oc, smooth(0.70, 0.55, d))
        ring = np.maximum(ring, smooth(1.05, 0.93, d) * smooth(0.52, 0.66, d))
        twotone = np.maximum(twotone, smooth(0.62, 0.0, d) * rng.uniform(0.0, 1.0))
    spotc = orange * (1 - twotone[..., None]) + yellow * twotone[..., None]
    spotc = spotc * (0.85 + 0.3 * n2[..., None])
    col = col * (1 - oc[..., None]) + spotc * oc[..., None]
    col = col * (1 - ring[..., None] * 0.92) + black * ring[..., None] * 0.92
    # dermal denticles: fine grain everywhere; small thorns along the midline over the trunk
    grain = value_noise((H, half), (180, 180), seed + 3, 2)
    height = height + 0.12 * grain
    mid = smooth(0.03, 0.0, np.abs(zt)) * smooth(0.25, 0.1, xt) * smooth(-0.85, -0.6, xt)
    thorns = 0.4 * mid * (0.5 + 0.5 * np.cos(xt * 140)) ** 4
    height = height + 0.8 * thorns
    col = col * (1 - 0.25 * thorns[..., None]) + tan * 0.25 * thorns[..., None]
    # radial cartilage lines in the margin (the pectoral radials)
    radial = (0.5 + 0.5 * np.cos(theta * 120)) * smooth(0.55, 0.85, rn) * (1 - smooth(0.97, 1.0, rn))
    height = height + 0.07 * radial
    col = col * (1 - 0.06 * radial[..., None])
    # eyes: a darker turret, spiracles: dark oval openings with a pale rim
    for zs in (-1, 1):
        de = np.hypot(xt - EYE_X / RR, zt - zs * EYE_Z / RR)
        col = np.where((de < 0.075)[..., None], col * 0.75, col)
        dsp = np.hypot((xt - SPIR_X / RR) / 0.050, (zt - zs * (EYE_Z + 0.15) / RR) / 0.030)
        col = np.where((dsp < 1)[..., None], lin((22, 14, 12)), col)
        col = np.where(((dsp >= 1) & (dsp < 1.3))[..., None], col * 1.25, col)
        height = np.where(dsp < 1, height - 0.8, height)
    # margin: slightly darker edge
    col = col * (1 - smooth(0.90, 1.0, rn)[..., None] * 0.25)
    top_col = col; top_h = height
    top_rough = np.clip(0.55 + 0.12 * n2 - 0.06 * oc + 0.05 * grain, 0, 1)

    # ---- bottom: cream with a brownish margin, mouth, nostrils, gill slits, cloaca
    # (the bottom square is mirrored in z: u = 0.75 - 0.25 z / 1.1R)
    zb = -zt; xb = xt
    cream = lin((232, 222, 204)); greyb = lin((150, 122, 96)); pinkish = lin((226, 196, 186))
    nb = value_noise((H, half), (10, 10), seed + 5, 4)
    colb = cream * (0.93 + 0.1 * nb[..., None])
    colb = colb * (1 - smooth(0.72, 0.98, rn)[..., None] * 0.65) + greyb * smooth(0.72, 0.98, rn)[..., None] * 0.65
    hb = 0.1 * nb + 0.12 * grain
    # mouth: a transverse slit with lips
    dmx = (xb - MOUTH_X / RR);
    mouth = (np.abs(dmx + 0.012 * (zb / 0.06) ** 2) < 0.010) & (np.abs(zb) < 0.07)
    lips = (np.abs(dmx + 0.012 * (zb / 0.06) ** 2) < 0.022) & (np.abs(zb) < 0.085) & ~mouth
    colb = np.where(mouth[..., None], lin((60, 36, 34)), colb)
    colb = np.where(lips[..., None], colb * 0.95 + pinkish * 0.05, colb)
    hb = np.where(mouth, -0.8, np.where(lips, hb + 0.35, hb))
    # nostrils: two curtained openings ahead of the mouth, joined by a nasal curtain
    for zs in (-1, 1):
        dn = np.hypot((xb - (MOUTH_X / RR + 0.07)) / 0.030, (zb - zs * 0.065) / 0.018)
        colb = np.where((dn < 1)[..., None], colb * 0.45, colb)
        hb = np.where(dn < 1, hb - 0.5, hb)
    curtain = (np.abs(xb - (MOUTH_X / RR + 0.045)) < 0.012) & (np.abs(zb) < 0.05)
    hb = np.where(curtain, hb + 0.3, hb)
    # gill slits: five pairs on an arc behind the mouth
    for zs in (-1, 1):
        for k in range(5):
            gx = MOUTH_X / RR - 0.11 - k * 0.055
            gz = zs * (0.155 - 0.012 * k + 0.0 * k)
            ang = zs * (0.35 + 0.08 * k)
            ca, sa = math.cos(ang), math.sin(ang)
            lx = (xb - gx) * ca + (zb - gz) * sa
            lz = -(xb - gx) * sa + (zb - gz) * ca
            sl = (np.abs(lx) < 0.0075) & (np.abs(lz) < 0.040)
            colb = np.where(sl[..., None], colb * 0.55, colb)
            hb = np.where(sl, hb - 0.6, hb)
            rim_ = (np.abs(lx) < 0.016) & (np.abs(lz) < 0.046) & ~sl
            hb = np.where(rim_, hb + 0.15, hb)
    # cloaca
    dc = np.hypot((xb + 0.80) / 0.03, zb / 0.012)
    colb = np.where((dc < 1)[..., None], colb * 0.6, colb)
    # faint radials in the underside margin too
    hb = hb + 0.12 * radial
    bot_col = colb; bot_h = hb
    bot_rough = np.clip(0.5 + 0.1 * nb, 0, 1)

    col = np.concatenate([top_col, bot_col], 1)
    hgt = np.concatenate([top_h, bot_h], 1)
    rough = np.concatenate([top_rough, bot_rough], 1)
    hgt = blur(hgt, 0.7)
    nmap = normal_map(hgt, strength=5.0)
    return to_srgb8(col), nmap, rough, spots


def paint_ray_tail(W=1024, H=256, seed=41, spots=None):
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:H, 0:W]
    u = (xx + 0.5) / W; v = (yy + 0.5) / H
    q = np.where(v <= 0.5, v * 2, (1 - v) * 2)        # 0 top ... 1 bottom
    brown = lin((88, 58, 34)); orange = lin((236, 150, 40)); black = lin((14, 10, 8)); cream = lin((226, 214, 196))
    n1 = value_noise((H, W), (4, 16), seed, 4)
    col = brown * (0.8 + 0.4 * n1[..., None])
    # ocelli in two staggered rows on each side of the top, shrinking toward the tip
    oc = np.zeros((H, W)); ring = np.zeros((H, W))
    for side in (0, 1):
        for k in range(14):
            fu = 0.04 + k * 0.045 + 0.02 * side
            if fu > 0.62:
                break
            fq = 0.22 + 0.10 * (k % 2)
            fv = fq / 2 if side == 0 else 1 - fq / 2
            rad = 0.028 * (1 - fu * 0.8)
            d = np.hypot((u - fu) * 4.0, (v - fv) * 1.0) / rad
            oc = np.maximum(oc, smooth(0.8, 0.62, d)); ring = np.maximum(ring, smooth(1.04, 0.94, d) * smooth(0.6, 0.72, d))
    col = col * (1 - oc[..., None]) + orange * oc[..., None]
    col = col * (1 - ring[..., None] * 0.9) + black * ring[..., None] * 0.9
    # dark bands toward the tip
    bands = smooth(0.55, 0.7, u) * (0.5 + 0.5 * np.sin(u * 60)) ** 3
    col = col * (1 - 0.6 * bands[..., None])
    # pale underside
    belly = smooth(0.55, 0.85, q)[..., None]
    col = col * (1 - belly * 0.8) + cream * belly * 0.8
    # the spine's texel (u 0.98, v 0.05): bone white
    col[: int(H * 0.1), int(W * 0.96):] = lin((214, 204, 184))
    # pelvic fins texel strip (u 0.02 to 0.12, v 0.5 to 0.9): brown with a pale edge
    h = 0.2 * value_noise((H, W), (16, 64), seed + 1, 3)
    nmap = normal_map(blur(h, 0.6), 4.0)
    return to_srgb8(col), nmap


# ============================================================================================== main

def save_arowana():
    d = OUT / "arowana"; d.mkdir(parents=True, exist_ok=True)
    part, rig = build_arowana()
    write_bin(d / "mesh.bin", [part])
    (d / "rig.json").write_text(json.dumps(rig, indent=1))
    alb, nmap, rough, metal = paint_arowana()
    Image.fromarray(alb).save(d / "albedo.jpg", quality=95, subsampling=0)
    Image.fromarray(nmap).save(d / "normal.png", optimize=True)
    Image.fromarray((rough * 255).astype(np.uint8)).resize((1024, 512), Image.BILINEAR).save(d / "rough.png", optimize=True)
    Image.fromarray((metal * 255).astype(np.uint8)).resize((1024, 512), Image.BILINEAR).save(d / "metal.png", optimize=True)
    Image.fromarray(paint_fins()).save(d / "fins.png", optimize=True)
    print(f"arowana: {part.count} vertices, {part.tris()} triangles ({len(part.skin)//3} skin, {len(part.fin)//3} fin), {len(rig['bones'])} bones")


def save_stingray():
    d = OUT / "stingray"; d.mkdir(parents=True, exist_ok=True)
    parts, rig = build_stingray()
    write_bin(d / "mesh.bin", parts)
    (d / "rig.json").write_text(json.dumps(rig, indent=1))
    alb, nmap, rough, _ = paint_stingray()
    Image.fromarray(alb).save(d / "albedo.jpg", quality=95, subsampling=0)
    Image.fromarray(nmap).save(d / "normal.png", optimize=True)
    Image.fromarray((rough * 255).astype(np.uint8)).resize((1024, 512), Image.BILINEAR).save(d / "rough.png", optimize=True)
    talb, tn = paint_ray_tail()
    Image.fromarray(talb).save(d / "tail_albedo.jpg", quality=95, subsampling=0)
    Image.fromarray(tn).save(d / "tail_normal.png", optimize=True)
    print(f"stingray: " + ", ".join(f"{p.name} {p.count} v {p.tris()} tris" for p in parts))


if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else "all"
    if what in ("arowana", "all"):
        save_arowana()
    if what in ("stingray", "all"):
        save_stingray()
