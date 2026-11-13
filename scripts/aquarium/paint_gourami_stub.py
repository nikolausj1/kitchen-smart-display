#!/usr/bin/env python3
"""Round 4: paint the gourami's pale stub at the feeler root (the generated pelvic spine) to the throat's colour.

    python3 scripts/aquarium/paint_gourami_stub.py

The stub is part of the body and fin groups of the mesh (geometry cuts kept missing it or opened the belly), thin and
pale under the throat. Every body or fin triangle in the box s 0.15 to 0.32, y -0.04 to 0.01, |z| < 0.03 has its texels
in mesh_albedo.png and mesh_fin_albedo.png replaced by the median colour of the throat just above it (y 0.01 to 0.05),
with a little of the original texture's detail kept. Run once after pack_fish_assets.py gourami.
"""
import struct
from pathlib import Path
import numpy as np
import cv2
from PIL import Image

D = Path(__file__).resolve().parents[2] / "tvos" / "Resources" / "Aquarium" / "fish" / "gourami"
d = (D / "mesh.bin").read_bytes()
_, n, g = struct.unpack("<III", d[4:16])
counts = struct.unpack("<%dI" % g, d[16:16 + 4 * g])
o = 16 + 4 * g
v = np.frombuffer(d, "<f4", n * 8, o).reshape(n, 8)
o += n * 32
groups = []
for c in counts:
    groups.append(np.frombuffer(d, "<u4", c, o).reshape(-1, 3)); o += 4 * c
pos, uv = v[:, :3], v[:, 6:8]
tris = np.vstack(groups[:2])
cen = pos[tris].mean(1)
s = 0.5 - cen[:, 0]
stub = (s > 0.15) & (s < 0.32) & (cen[:, 1] > -0.04) & (cen[:, 1] < 0.01) & (np.abs(cen[:, 2]) < 0.03)
ref = (s > 0.15) & (s < 0.32) & (cen[:, 1] > 0.01) & (cen[:, 1] < 0.05) & (np.abs(cen[:, 2]) > 0.02)
print("stub triangles", int(stub.sum()), "reference", int(ref.sum()))
for name in ("mesh_albedo.png", "mesh_fin_albedo.png"):
    p = D / name
    im = np.asarray(Image.open(p)).copy()
    H, W = im.shape[:2]
    def mask_of(sel):
        m = np.zeros((H, W), np.uint8)
        for t in tris[sel]:
            cv2.fillConvexPoly(m, np.round(uv[t] * [W - 1, H - 1]).astype(np.int32), 1)
        return m
    ms, mr = mask_of(stub), mask_of(ref)
    ms = cv2.dilate(ms, np.ones((3, 3), np.uint8))
    col = np.median(im[mr > 0][:, :3].astype(np.float32), axis=0)
    rgb = im[..., :3].astype(np.float32)
    lum = rgb.mean(2, keepdims=True)
    detail = lum - cv2.GaussianBlur(lum, (0, 0), 2)[..., None]
    new = np.clip(col + detail * 0.5, 0, 255)
    rgb[ms > 0] = new[ms > 0]
    im[..., :3] = rgb.astype(np.uint8)
    Image.fromarray(im).save(p, optimize=True)
    print(name, "painted", int((ms > 0).sum()), "texels to", col.round())
