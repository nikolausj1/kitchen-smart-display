#!/usr/bin/env python3
"""Paint the electric blue crayfish's details into its generated albedo (round 4, the owner: "the blue lobster needs
to look more realistic").

The generated mesh (creatures/crayfish/mesh.bin, part labels per vertex) is rasterised in UV space so every texel
knows its 3D position and part; the texture is then tinted by rules:
  claws (labels 10..13): blue-black toward the fingertips, pale blue-white membranes with an orange tinge at the
      claw's base and the finger's hinge, fine pale speckle
  carapace (label 0): fine pale speckle
  abdomen plates (labels 1..7): a dark band at each plate's front edge where the plate before overlaps it, a pale rim
      on each plate's rear edge
The original stays in art-src (crayfish_albedo_r3.jpg).

  python3 scripts/aquarium/bake_crayfish_albedo.py [--src art-src/aquarium/creatures/crayfish_albedo_r3.jpg]
"""
import argparse, json, os, struct
import numpy as np
from PIL import Image

here = os.path.dirname(os.path.abspath(__file__))
root = os.path.normpath(os.path.join(here, "../.."))
cdir = os.path.join(root, "tvos/Resources/Aquarium/creatures/crayfish")
ap = argparse.ArgumentParser()
ap.add_argument("--src", default=os.path.join(root, "art-src/aquarium/creatures/crayfish_albedo_r3.jpg"))
a = ap.parse_args()

d = open(os.path.join(cdir, "mesh.bin"), "rb").read()
assert d[:4] == b"CRT1"
n, ni = struct.unpack_from("<II", d, 4)
vb = np.frombuffer(d, dtype=np.uint8, count=n * 40, offset=12).reshape(n, 40)
f = vb.view(np.float32).reshape(n, 10)
pos = f[:, 0:3].astype(np.float64)
uv = f[:, 6:8].astype(np.float64)
lab = vb[:, 32].astype(np.int32)
idx = np.frombuffer(d, dtype=np.uint32, count=ni, offset=12 + n * 40).reshape(-1, 3)
rig = json.load(open(os.path.join(cdir, "rig.json")))

src = a.src if os.path.exists(a.src) else os.path.join(cdir, "albedo.jpg")
img = np.asarray(Image.open(src).convert("RGB")).astype(np.float64) / 255.0
H, W = img.shape[:2]
P = np.full((H, W, 3), np.nan)
L = np.full((H, W), -1, dtype=np.int32)

# rasterise: texel centre -> barycentric -> 3D position, part label
px = uv[:, 0] * W
py = (1 - uv[:, 1]) * H       # the app reads v as 1 - stored v; image rows run down
for t in idx:
    x0, y0 = px[t], py[t]
    xa, xb = int(np.floor(x0.min())), int(np.ceil(x0.max()))
    ya, yb = int(np.floor(y0.min())), int(np.ceil(y0.max()))
    xa, ya = max(xa, 0), max(ya, 0); xb, yb = min(xb, W - 1), min(yb, H - 1)
    if xb < xa or yb < ya: continue
    gx, gy = np.meshgrid(np.arange(xa, xb + 1) + 0.5, np.arange(ya, yb + 1) + 0.5)
    (x1, x2, x3), (y1, y2, y3) = x0, y0
    den = (y2 - y3) * (x1 - x3) + (x3 - x2) * (y1 - y3)
    if abs(den) < 1e-12: continue
    w1 = ((y2 - y3) * (gx - x3) + (x3 - x2) * (gy - y3)) / den
    w2 = ((y3 - y1) * (gx - x3) + (x1 - x3) * (gy - y3)) / den
    w3 = 1 - w1 - w2
    m = (w1 >= -0.01) & (w2 >= -0.01) & (w3 >= -0.01)
    if not m.any(): continue
    p = w1[..., None] * pos[t[0]] + w2[..., None] * pos[t[1]] + w3[..., None] * pos[t[2]]
    sub = P[ya:yb + 1, xa:xb + 1]; sl = L[ya:yb + 1, xa:xb + 1]
    sub[m] = p[m]; sl[m] = lab[t[0]]

def sstep(a0, a1, x):
    t = np.clip((x - a0) / (a1 - a0), 0, 1); return t * t * (3 - 2 * t)

out = img.copy()
rng = np.random.default_rng(7)
speck = rng.random((H, W))
# small blobs rather than single texels
from numpy.fft import fft2, ifft2, fftfreq
fx, fy = np.meshgrid(fftfreq(W), fftfreq(H))
blob = np.real(ifft2(fft2(speck - 0.5) * np.exp(-2 * (np.pi * 0.9) ** 2 * (fx * fx + fy * fy))))
blob /= blob.std()

def mix(c, t, k):
    return c * (1 - k[..., None]) + np.asarray(t)[None, None, :] * k[..., None] if np.ndim(t) == 1 else c * (1 - k[..., None]) + t * k[..., None]

# claws
for ci, cj in enumerate(rig["claws"]):
    base, axis, tip, fp = (np.array(cj[k]) for k in ("base", "axis", "tip", "fingerPivot"))
    length = float(np.linalg.norm(tip - base))
    m = (L == 10 + 2 * ci) | (L == 11 + 2 * ci)
    if not m.any(): continue
    p = P[m]
    t = ((p - base) @ (tip - base)) / (length * length)
    c = out[m]
    # blue-black toward the fingertips
    dark = sstep(0.62, 1.0, t)
    c = c * (1 - 0.7 * dark[:, None]) + np.array([0.02, 0.03, 0.07]) * (0.7 * dark[:, None])
    # membranes: the claw's base and the finger's hinge, pale blue-white with an orange tinge
    jb = 1 - sstep(0.0, 0.07, t)
    jf = 1 - sstep(0.25, 0.75, np.linalg.norm(p - fp, axis=1))
    j = np.maximum(jb, jf)[:, None]
    c = c * (1 - 0.55 * j) + np.array([0.80, 0.86, 0.98]) * (0.40 * j) + np.array([0.95, 0.55, 0.28]) * (0.15 * j)
    # fine pale speckle (fewer toward the dark tips)
    s = (blob[m] > 2.1) * (1 - dark)
    c = c * (1 - 0.5 * s[:, None]) + np.array([0.75, 0.85, 1.0]) * (0.5 * s[:, None])
    out[m] = c

# carapace: fine pale speckle and a few dark pits
m = L == 0
s = blob[m] > 2.3
pit = blob[m] < -2.4
c = out[m]
c[s] = c[s] * 0.55 + np.array([0.7, 0.82, 1.0]) * 0.45
c[pit] *= 0.6
out[m] = c

# abdomen plates: the overlap shadow at each plate's front edge, a pale rim at its rear edge
for l in range(1, 8):
    m = L == l
    if not m.any(): continue
    vx = pos[lab == l][:, 0]
    x0, x1 = vx.min(), vx.max()          # rear (tailward, -x) and front edges
    p = P[m]
    c = out[m]
    front = sstep(x1 - 0.28, x1 - 0.02, p[:, 0])
    rear = 1 - sstep(x0 + 0.02, x0 + 0.16, p[:, 0])
    c = c * (1 - 0.45 * front[:, None])
    c = c * (1 - 0.3 * rear[:, None]) + np.array([0.55, 0.70, 0.95]) * (0.3 * rear[:, None])
    out[m] = c

Image.fromarray((np.clip(out, 0, 1) * 255 + 0.5).astype(np.uint8)).save(os.path.join(cdir, "albedo.jpg"), quality=90)
print("texels painted:", int((L >= 0).sum()), "of", H * W)
