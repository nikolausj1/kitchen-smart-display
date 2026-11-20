#!/usr/bin/env python3
"""Look development without the simulator: a small numpy rasterizer for the hero meshes (bind pose).

    python3 scripts/aquarium/preview_heroes.py arowana|stingray <out.png> [--view side|front3q|top|below|close]
                                               [--size 1600x900] [--bend rad]

Shading is an approximation of SceneKit's physically based model under the tank's light (a key from above and
the equirect surround's vertical gradient), with the normal map, roughness, metalness and the fins' alpha. It is
for judging shape, proportions and the read of the skin, not exact colour.
"""
import json
import math
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
FISH = ROOT / "tvos/Resources/Aquarium/fish"


def load_bin(path):
    d = path.read_bytes()
    magic, nparts = struct.unpack_from("<II", d, 0)
    assert magic == 0x314F_5248
    o = 8
    parts = []
    for _ in range(nparts):
        name = d[o:o + 16].rstrip(b"\0").decode(); o += 16
        nv, ns, nf = struct.unpack_from("<III", d, o); o += 12
        rec = np.frombuffer(d, dtype=np.dtype([("p", "<f4", 3), ("n", "<f4", 3), ("uv", "<f4", 2), ("b", "u1", 4), ("w", "<f4")]), count=nv, offset=o)
        o += nv * 40
        skin = np.frombuffer(d, "<u4", ns, o).reshape(-1, 3); o += ns * 4
        fin = np.frombuffer(d, "<u4", nf, o).reshape(-1, 3); o += nf * 4
        parts.append({"name": name, "v": rec, "skin": skin, "fin": fin})
    return parts


def img(path, mode=None):
    im = Image.open(path)
    if mode:
        im = im.convert(mode)
    a = np.asarray(im).astype(np.float32) / 255
    return a


def sample(tex, uv):
    h, w = tex.shape[:2]
    x = np.clip(uv[..., 0] * w - 0.5, 0, w - 1.001); y = np.clip(uv[..., 1] * h - 0.5, 0, h - 1.001)
    x0 = np.floor(x).astype(int); y0 = np.floor(y).astype(int)
    fx = x - x0; fy = y - y0
    if tex.ndim == 3:
        fx = fx[..., None]; fy = fy[..., None]
    a = tex[y0, x0]; b = tex[y0, x0 + 1]; c = tex[y0 + 1, x0]; d = tex[y0 + 1, x0 + 1]
    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy


def env(dirs):
    """The tank's surround (AquariumLighting.environmentImage, roughly): bright above, dark mid, sand below."""
    y = dirs[..., 1:2]
    top = np.array([0.55, 0.68, 0.68]); mid = np.array([0.10, 0.17, 0.18]); low = np.array([0.30, 0.27, 0.22])
    t = np.clip(y, 0, 1); b = np.clip(-y, 0, 1)
    return mid + (top - mid) * t ** 0.7 + (low - mid) * b ** 0.8


def look_at(eye, target, up=(0, 1, 0)):
    f = np.asarray(target, float) - eye; f /= np.linalg.norm(f)
    r = np.cross(f, up); r /= np.linalg.norm(r)
    u = np.cross(r, f)
    return np.stack([r, u, -f]), np.asarray(eye, float)


def render(species, out, view="side", size=(1600, 900), bend=0.0):
    W, H = size
    d = FISH / species
    parts = load_bin(d / "mesh.bin")
    rig = json.loads((d / "rig.json").read_text())
    if species == "arowana":
        texs = {"body": dict(alb=img(d / "albedo.jpg", "RGB") ** 2.2, nrm=img(d / "normal.png", "RGB"),
                             rough=img(d / "rough.png", "L"), metal=img(d / "metal.png", "L")),
                "fin": dict(alb=img(d / "fins.png", "RGBA"))}
        L = rig["length"]
        tgt = np.array([0.0, -1.0, 0.0])
        dist = L * 1.25
    else:
        texs = {"disc": dict(alb=img(d / "albedo.jpg", "RGB") ** 2.2, nrm=img(d / "normal.png", "RGB"), rough=img(d / "rough.png", "L"), metal=None),
                "tail": dict(alb=img(d / "tail_albedo.jpg", "RGB") ** 2.2, nrm=img(d / "tail_normal.png", "RGB"), rough=None, metal=None)}
        L = rig["radius"] * 2 + rig["tailLength"]
        tgt = np.array([-6.0, 0.0, 0.0])
        dist = L * 1.0
    views = {"side": (0.0, 0.05), "front3q": (0.75, 0.25), "top": (0.0, 1.45), "below": (0.3, -0.9), "close": (0.35, 0.15), "back3q": (2.4, 0.3)}
    yaw, pitch = views[view]
    if view == "close":
        dist *= 0.45
        tgt = tgt + (np.array([L * 0.28, 0.5, 0]) if species == "arowana" else np.array([3.0, 1.0, 0]))
    eye = tgt + dist * np.array([math.sin(yaw) * math.cos(pitch), math.sin(pitch), math.cos(yaw) * math.cos(pitch)])
    R, E = look_at(eye, tgt, up=(0, 1, 0) if abs(pitch) < 1.4 else (-1, 0, 0))
    fov = math.radians(32)
    fpx = (H / 2) / math.tan(fov / 2)
    img_c = np.zeros((H, W, 3)); img_c[:] = np.array([0.03, 0.06, 0.065])
    zbuf = np.full((H, W), np.inf)
    keylight = np.array([0.15, 1.0, 0.25]); keylight /= np.linalg.norm(keylight)
    layers = []    # (zbuf for translucent: painter's order, accumulate after opaque)

    def project(P):
        q = (P - E) @ R.T
        z = -q[:, 2]
        x = W / 2 + q[:, 0] / z * fpx
        y = H / 2 - q[:, 1] / z * fpx
        return np.stack([x, y], -1), z

    def bend_pos(P):
        if bend == 0:
            return P
        # bend the bind pose about +y, a whole-body C (the rear rotates), to see the skinning shape
        x = P[:, 0]
        a = np.clip((5 - x) / L, 0, None) * bend
        c, s = np.cos(a), np.sin(a)
        X = 5 - (5 - x) * c
        Z = P[:, 2] + (5 - x) * s
        return np.stack([X, P[:, 1], Z], -1)

    trans_frags = []
    for part in parts:
        v = part["v"]
        P = bend_pos(v["p"].astype(np.float64)); N = v["n"].astype(np.float64); UV = v["uv"].astype(np.float64)
        scr, z = project(P)
        for kind, tris in (("skin", part["skin"]), ("fin", part["fin"])):
            if len(tris) == 0:
                continue
            key = ("body" if kind == "skin" else "fin") if species == "arowana" else part["name"]
            tx = texs[key]
            for t in tris:
                a, b, c = t
                za, zb, zc = z[a], z[b], z[c]
                if min(za, zb, zc) <= 0.1:
                    continue
                pa, pb, pc = scr[a], scr[b], scr[c]
                area = (pb[0] - pa[0]) * (pc[1] - pa[1]) - (pb[1] - pa[1]) * (pc[0] - pa[0])
                if kind == "skin" and area >= 0:   # back face (screen y down: front faces have negative area)
                    continue
                if abs(area) < 1e-9:
                    continue
                x0 = max(int(math.floor(min(pa[0], pb[0], pc[0]))), 0); x1 = min(int(math.ceil(max(pa[0], pb[0], pc[0]))), W - 1)
                y0 = max(int(math.floor(min(pa[1], pb[1], pc[1]))), 0); y1 = min(int(math.ceil(max(pa[1], pb[1], pc[1]))), H - 1)
                if x1 < x0 or y1 < y0:
                    continue
                ys, xs = np.mgrid[y0:y1 + 1, x0:x1 + 1]
                px_ = xs + 0.5; py_ = ys + 0.5
                w0 = ((pb[0] - px_) * (pc[1] - py_) - (pb[1] - py_) * (pc[0] - px_)) / area
                w1 = ((pc[0] - px_) * (pa[1] - py_) - (pc[1] - py_) * (pa[0] - px_)) / area
                w2 = 1 - w0 - w1
                m = (w0 >= -1e-6) & (w1 >= -1e-6) & (w2 >= -1e-6)
                if not m.any():
                    continue
                # perspective-correct
                iz = w0 / za + w1 / zb + w2 / zc
                zz = 1 / iz
                yy_, xx_ = ys[m], xs[m]
                zpix = zz[m]
                if kind == "skin":
                    vis = zpix < zbuf[yy_, xx_]
                else:
                    vis = zpix < zbuf[yy_, xx_]
                if not vis.any():
                    continue
                W0 = (w0 / za * zz)[m][vis]; W1 = (w1 / zb * zz)[m][vis]; W2 = (w2 / zc * zz)[m][vis]
                yy_, xx_, zpix = yy_[vis], xx_[vis], zpix[vis]
                uv = UV[a] * W0[:, None] + UV[b] * W1[:, None] + UV[c] * W2[:, None]
                n = N[a] * W0[:, None] + N[b] * W1[:, None] + N[c] * W2[:, None]
                n /= np.linalg.norm(n, axis=1, keepdims=True)
                pw = P[a] * W0[:, None] + P[b] * W1[:, None] + P[c] * W2[:, None]
                V = E - pw; V /= np.linalg.norm(V, axis=1, keepdims=True)
                if kind == "fin" and True:
                    flip = np.sum(n * V, 1) < 0
                    n[flip] *= -1
                alb = sample(tx["alb"], uv)
                alpha = None
                if alb.shape[-1] == 4:
                    alpha = alb[:, 3]; alb = alb[:, :3] ** 2.2
                if tx.get("nrm") is not None:
                    # tangent frame from the triangle's uv derivatives
                    e1 = P[b] - P[a]; e2 = P[c] - P[a]
                    du1, dv1 = UV[b] - UV[a]; du2, dv2 = UV[c] - UV[a]
                    r_ = du1 * dv2 - du2 * dv1
                    if abs(r_) > 1e-12:
                        T = (e1 * dv2 - e2 * dv1) / r_
                        B = (e2 * du1 - e1 * du2) / r_
                        tn = sample(tx["nrm"], uv) * 2 - 1
                        Tn = T - n * np.sum(n * T, 1, keepdims=True); Tn /= np.linalg.norm(Tn, axis=1, keepdims=True) + 1e-12
                        # SceneKit/MikkTSpace: bitangent = sign * cross(n, t); OpenGL map: +y along -v (up the image)
                        sgn = np.sign(np.sum(np.cross(n, Tn) * B, 1, keepdims=True)); sgn[sgn == 0] = 1
                        Bn = np.cross(n, Tn) * sgn
                        n = Tn * tn[:, :1] - Bn * tn[:, 1:2] + n * tn[:, 2:3]
                        n /= np.linalg.norm(n, axis=1, keepdims=True)
                rough = sample(tx["rough"], uv) if tx.get("rough") is not None else np.full(len(uv), 0.45)
                metal = sample(tx["metal"], uv) if tx.get("metal") is not None else np.zeros(len(uv))
                ndl = np.clip(n @ keylight, 0, 1)
                Rv = 2 * np.sum(n * V, 1, keepdims=True) * n - V
                ndv = np.clip(np.sum(n * V, 1), 0, 1)
                F0 = 0.04 * (1 - metal[:, None]) + alb * metal[:, None]
                Fr = F0 + (1 - F0) * ((1 - ndv) ** 5)[:, None]
                spec_env = env(Rv) * (1 - 0.6 * rough[:, None]) + env(n) * 0.6 * rough[:, None]
                Hh = keylight + V; Hh /= np.linalg.norm(Hh, axis=1, keepdims=True)
                ndh = np.clip(n @ np.zeros(3) + np.sum(n * Hh, 1), 0, 1)
                a2 = np.maximum(rough, 0.05) ** 4
                D = a2 / (math.pi * (ndh ** 2 * (a2 - 1) + 1) ** 2)
                spec_key = (D * ndl * 0.25)[:, None] * Fr * 1.6
                diff = alb * (1 - metal[:, None]) * (ndl[:, None] * 1.1 + env(n) * 1.2)
                col = diff + Fr * spec_env * 1.5 + spec_key
                if kind == "fin":
                    # light through the membrane
                    col = col + alb * 0.25
                    trans_frags.append((yy_, xx_, zpix, col, alpha if alpha is not None else np.full(len(col), 0.6)))
                else:
                    zbuf[yy_, xx_] = zpix
                    img_c[yy_, xx_] = col
    # translucent fins over the opaque image, far to near
    if trans_frags:
        ys = np.concatenate([f[0] for f in trans_frags]); xs = np.concatenate([f[1] for f in trans_frags])
        zs = np.concatenate([f[2] for f in trans_frags]); cs = np.concatenate([f[3] for f in trans_frags])
        al = np.concatenate([f[4] for f in trans_frags])
        keep = zs < zbuf[ys, xs]
        o = np.argsort(-zs[keep])
        ys, xs, cs, al = ys[keep][o], xs[keep][o], cs[keep][o], al[keep][o]
        for i0 in range(0, len(ys), 200000):
            sl = slice(i0, i0 + 200000)
            # not exact for overlapping fragments in one chunk, fine for a preview
            img_c[ys[sl], xs[sl]] = img_c[ys[sl], xs[sl]] * (1 - al[sl, None]) + cs[sl] * al[sl, None]
    out_img = (np.clip(img_c / (1 + img_c * 0.35), 0, 1) ** (1 / 2.2) * 255).astype(np.uint8)
    Image.fromarray(out_img).save(out)
    print("wrote", out)


if __name__ == "__main__":
    sp, out = sys.argv[1], sys.argv[2]
    view = "side"; size = (1600, 900); bend = 0.0
    a = sys.argv[3:]
    for i, x in enumerate(a):
        if x == "--view": view = a[i + 1]
        if x == "--size": size = tuple(int(v) for v in a[i + 1].split("x"))
        if x == "--bend": bend = float(a[i + 1])
    render(sp, out, view, size, bend)
