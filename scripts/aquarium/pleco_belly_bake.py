#!/usr/bin/env python3
"""Bake the pleco's belly photo onto its decimated mesh (round 3).

  python3 scripts/aquarium/pleco_belly_bake.py

The bristlenose pleco is mostly seen from below, clinging to the front glass, but Meshy textures the
underside as more of the dark spotted back. This projects the generated ventral plate
(`art-src/aquarium/fish/pleco/bottom_src.png`: an orthographic view straight up at the belly, head to the
left) onto the decimated mesh (`mesh/obj/fish_lod.obj`, model space: nose +X, up +Y, right side +Z, total
length 1) along +Y, and blends it into the re-baked albedo (`fish_lod_albedo.png`) wherever the surface
faces down: the pale speckled belly, the oral disc, the undersides of the fins. Writes
`fish_lod_albedo_belly.png` next to it; pack_fish_assets.py prefers it for the pleco.

Needs numpy and Pillow. Deterministic.
"""
import os
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(os.environ.get("AQUARIUM_ART", "/Users/justinnikolaus/_Developer/Smart Display/art-src/aquarium"))
SRC = ROOT / "fish" / "pleco"
OBJ = SRC / "mesh" / "obj"


def load_obj(p):
    V, N, T, F = [], [], [], []
    for line in open(p):
        if line.startswith("v "):
            V.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("vn "):
            N.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("vt "):
            T.append([float(x) for x in line.split()[1:3]])
        elif line.startswith("f "):
            F.append([[int(i) - 1 if i else -1 for i in c.split("/")] for c in line.split()[1:4]])
    return np.array(V), np.array(N), np.array(T), F


def fish_box(img):
    a = np.asarray(img.convert("RGB")).astype(np.float32)
    bg = np.median(np.concatenate([a[:8].reshape(-1, 3), a[-8:].reshape(-1, 3)]), axis=0)
    mask = np.abs(a - bg).max(axis=2) > 14
    ys, xs = np.nonzero(mask)
    # the body axis: the median row of the fish pixels in the middle third of its length
    x0, x1 = xs.min(), xs.max()
    mid = (xs > x0 + (x1 - x0) * 0.33) & (xs < x0 + (x1 - x0) * 0.66)
    cy = float(np.median(ys[mid]))
    return a, mask, x0, x1, cy


def main():
    V, N, T, F = load_obj(OBJ / "fish_lod.obj")
    # the OBJ is normalised like the app's model space; check the length axis
    ext = V.max(0) - V.min(0)
    print("mesh extent", ext.round(3))
    alb = np.asarray(Image.open(OBJ / "fish_lod_albedo.png").convert("RGB")).astype(np.float32)
    H, W = alb.shape[:2]
    bot, mask, x0, x1, cy = fish_box(Image.open(SRC / "bottom_src.png"))
    Lpx = x1 - x0
    xmax = V[:, 0].max()
    out = alb.copy()

    def sample(x, z):
        u = x0 + (xmax - x) / ext[0] * Lpx
        v = cy + z / ext[0] * Lpx
        ui = np.clip(u.astype(int), 0, bot.shape[1] - 1)
        vi = np.clip(v.astype(int), 0, bot.shape[0] - 1)
        return bot[vi, ui], mask[vi, ui]

    for f in F:
        vi = [c[0] for c in f]
        ti = [c[1] for c in f]
        ni = [c[2] for c in f]
        uv = T[ti] * np.array([W, H])
        uv[:, 1] = H - uv[:, 1]
        a, b, c = uv
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-9:
            continue
        px0, px1 = int(max(0, np.floor(uv[:, 0].min()) - 1)), int(min(W - 1, np.ceil(uv[:, 0].max()) + 1))
        py0, py1 = int(max(0, np.floor(uv[:, 1].min()) - 1)), int(min(H - 1, np.ceil(uv[:, 1].max()) + 1))
        if px1 - px0 > 400 or py1 - py0 > 400:
            continue
        gx, gy = np.meshgrid(np.arange(px0, px1 + 1) + 0.5, np.arange(py0, py1 + 1) + 0.5)
        l0 = ((b[1] - c[1]) * (gx - c[0]) + (c[0] - b[0]) * (gy - c[1])) / den
        l1 = ((c[1] - a[1]) * (gx - c[0]) + (a[0] - c[0]) * (gy - c[1])) / den
        l2 = 1 - l0 - l1
        inside = (l0 > -0.03) & (l1 > -0.03) & (l2 > -0.03)
        if not inside.any():
            continue
        P = l0[..., None] * V[vi[0]] + l1[..., None] * V[vi[1]] + l2[..., None] * V[vi[2]]
        Nn = l0[..., None] * N[ni[0]] + l1[..., None] * N[ni[1]] + l2[..., None] * N[ni[2]]
        Nn /= np.linalg.norm(Nn, axis=-1, keepdims=True) + 1e-9
        col, ok = sample(P[..., 0], P[..., 2])
        down = np.clip((-Nn[..., 1] - 0.08) / 0.45, 0, 1)
        # only the lower half of the body takes the belly (a fin's top surface facing down after the curl does not)
        low = np.clip((0.02 - P[..., 1]) / 0.05 + 0.5, 0, 1)
        w = (down * low * ok)[..., None]
        ys, xs = np.nonzero(inside)
        Y, X = ys + py0, xs + px0
        out[Y, X] = out[Y, X] * (1 - w[ys, xs]) + col[ys, xs] * w[ys, xs]
    Image.fromarray(np.clip(out, 0, 255).astype(np.uint8)).save(OBJ / "fish_lod_albedo_belly.png")
    print("wrote", OBJ / "fish_lod_albedo_belly.png")


if __name__ == "__main__":
    sys.exit(main())
