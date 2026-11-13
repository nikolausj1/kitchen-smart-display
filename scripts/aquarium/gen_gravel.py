#!/usr/bin/env python3
"""Fine natural river gravel: a seamless tile of packed, rounded pebbles (round 4, the `gravel` stream).

One tile is 10 x 10 cm at 1024 px (0.098 mm per pixel). Pebbles 2 to 5 mm, rounded, mixed natural colours
(tan, cream, grey, rust, brown, a few dark and a few white quartz). Each pebble is a lumpy rounded dome sunk
to a random depth; the bed is the max of them all (stones overlap and interlock), the voids between them are
deep. Everything wraps, so the tile is seamless by construction.

Writes to tvos/Resources/Aquarium/textures/:
  gravel_albedo.jpg  wet-stone colour (sRGB), the voids dark
  gravel_normal.jpg  tangent-space normal (x right, y down the image = +v), linear bytes, 4:4:4
  gravel_hao.jpg     R height (0 deepest void, 1 highest crown, over 3.6 mm), G ambient occlusion, B roughness

  python3 scripts/aquarium/gen_gravel.py [--size 1024] [--seed 4]
"""
import argparse, math, os
import numpy as np
from PIL import Image

ap = argparse.ArgumentParser()
ap.add_argument("--size", type=int, default=1024)
ap.add_argument("--seed", type=int, default=4)
ap.add_argument("--out", default=os.path.join(os.path.dirname(__file__), "../../tvos/Resources/Aquarium/textures"))
ap.add_argument("--preview", default=None)
a = ap.parse_args()

N = a.size
TILE_MM = 100.0
PX = TILE_MM / N                      # mm per pixel
rng = np.random.default_rng(a.seed)
H_LO, H_HI = -1.4, 2.2                # mm: the height range the texture's 0..1 spans

def periodic_noise(sigma_px, seed):
    """Smooth periodic noise, unit variance, by filtering white noise in Fourier space."""
    r = np.random.default_rng(seed)
    w = r.standard_normal((N, N))
    f = np.fft.fftfreq(N)
    fx, fy = np.meshgrid(f, f)
    g = np.exp(-2 * (math.pi * sigma_px) ** 2 * (fx * fx + fy * fy))
    n = np.real(np.fft.ifft2(np.fft.fft2(w) * g))
    return n / (n.std() + 1e-9)

def blur(img, sigma_px):
    f = np.fft.fftfreq(N)
    fx, fy = np.meshgrid(f, f)
    g = np.exp(-2 * (math.pi * sigma_px) ** 2 * (fx * fx + fy * fy))
    return np.real(np.fft.ifft2(np.fft.fft2(img) * g))

# palette of wet river stones (linear-ish display values before sRGB), weight
PALETTE = [
    ("tan",      (0.62, 0.50, 0.36), 0.22, "mottle"),
    ("cream",    (0.80, 0.73, 0.60), 0.13, "mottle"),
    ("grey",     (0.50, 0.49, 0.47), 0.16, "granite"),
    ("bluegrey", (0.42, 0.44, 0.46), 0.07, "vein"),
    ("rust",     (0.58, 0.36, 0.22), 0.09, "mottle"),
    ("brown",    (0.42, 0.31, 0.22), 0.11, "mottle"),
    ("dark",     (0.20, 0.19, 0.18), 0.07, "granite"),
    ("quartz",   (0.88, 0.86, 0.82), 0.06, "quartz"),
    ("pink",     (0.70, 0.54, 0.47), 0.05, "granite"),
    ("olive",    (0.45, 0.44, 0.34), 0.04, "vein"),
]
weights = np.array([p[2] for p in PALETTE]); weights /= weights.sum()

height = np.full((N, N), H_LO, dtype=np.float32)
pid = np.full((N, N), -1, dtype=np.int32)

# pebbles: sizes 2..5 mm (diameter), more small than large; enough to cover the tile about 2.3 times
area = TILE_MM * TILE_MM
pebbles = []
covered = 0.0
while covered < area * 2.3:
    d = float(np.clip(rng.lognormal(math.log(3.2), 0.28), 1.8, 5.6))
    asp = rng.uniform(0.62, 1.0)
    rx, ry = d / 2, d / 2 * asp
    pebbles.append(dict(x=rng.uniform(0, TILE_MM), y=rng.uniform(0, TILE_MM), rx=rx, ry=ry,
                        rot=rng.uniform(0, math.pi), z0=-rng.uniform(0.0, 0.75) * ry,
                        crown=ry * rng.uniform(0.55, 0.85), p=rng.uniform(2.0, 3.2),
                        lobe=(rng.uniform(0, 0.09), rng.uniform(0, 6.3), rng.uniform(0, 0.06), rng.uniform(0, 6.3)),
                        kind=int(rng.choice(len(PALETTE), p=weights)), shade=rng.uniform(0.82, 1.15),
                        a=rng.standard_normal(), b=rng.standard_normal(), vdir=rng.uniform(0, math.pi),
                        vfreq=rng.uniform(0.6, 1.6), vph=rng.uniform(0, 6.3)))
    covered += math.pi * rx * ry

for i, pb in enumerate(pebbles):
    R = max(pb["rx"], pb["ry"]) * 1.12
    x0 = int(math.floor((pb["x"] - R) / PX)); x1 = int(math.ceil((pb["x"] + R) / PX))
    y0 = int(math.floor((pb["y"] - R) / PX)); y1 = int(math.ceil((pb["y"] + R) / PX))
    xs = np.arange(x0, x1 + 1); ys = np.arange(y0, y1 + 1)
    gx, gy = np.meshgrid((xs + 0.5) * PX - pb["x"], (ys + 0.5) * PX - pb["y"])
    c, s = math.cos(pb["rot"]), math.sin(pb["rot"])
    lx = c * gx + s * gy; ly = -s * gx + c * gy
    th = np.arctan2(ly, lx)
    l1, p1, l2, p2 = pb["lobe"]
    rad = 1 + l1 * np.sin(2 * th + p1) + l2 * np.sin(3 * th + p2)
    dn = np.sqrt((lx / pb["rx"]) ** 2 + (ly / pb["ry"]) ** 2) / rad
    inside = dn < 1
    h = pb["z0"] + pb["crown"] * np.power(np.clip(1 - np.power(np.clip(dn, 0, 1), pb["p"]), 0, 1), 0.55)
    h = np.where(inside, h, -99)
    ix = xs % N; iy = ys % N
    sub = height[np.ix_(iy, ix)]
    win = h > sub
    sub = np.where(win, h, sub)
    height[np.ix_(iy, ix)] = sub
    sp = pid[np.ix_(iy, ix)]
    pid[np.ix_(iy, ix)] = np.where(win, i, sp)

# a little fine surface tooth on the stones (pitting, 0.05 mm)
tooth = periodic_noise(1.2, a.seed + 11)
height = height + 0.025 * tooth * (pid >= 0)

# --- albedo
n1 = periodic_noise(9, a.seed + 1)       # mottling, about 1 mm blobs
n2 = periodic_noise(4, a.seed + 2)
n3 = periodic_noise(22, a.seed + 3)
speck = np.random.default_rng(a.seed + 5).random((N, N))
speck = blur(speck - 0.5, 0.7); speck /= speck.std()
yy, xx = np.meshgrid(np.arange(N) * PX, np.arange(N) * PX, indexing="ij")

alb = np.zeros((N, N, 3), dtype=np.float32)
rough = np.full((N, N), 0.8, dtype=np.float32)
P = len(pebbles)
base = np.array([PALETTE[p["kind"]][1] for p in pebbles], dtype=np.float32) * np.array([p["shade"] for p in pebbles], dtype=np.float32)[:, None]
pa = np.array([p["a"] for p in pebbles], dtype=np.float32); pbv = np.array([p["b"] for p in pebbles], dtype=np.float32)
kind = np.array([p["kind"] for p in pebbles]); style = np.array([PALETTE[k][3] for k in kind])
vdir = np.array([p["vdir"] for p in pebbles]); vfreq = np.array([p["vfreq"] for p in pebbles]); vph = np.array([p["vph"] for p in pebbles])

valid = pid >= 0
ids = np.where(valid, pid, 0)
col = base[ids]
mot = (pa[ids] * n1 + pbv[ids] * n2 * 0.6 + 0.5 * n3)
st = style[ids]
amp = np.select([st == "mottle", st == "granite", st == "vein", st == "quartz"], [0.10, 0.06, 0.07, 0.035], 0.08)
col = col * (1 + amp[..., None] * mot[..., None])
# hue drift inside a stone (iron staining toward rust on tan and cream stones)
stain = np.clip(n3 * pa[ids] * 0.5, 0, 1) * np.isin(st, ["mottle"])
col = col * (1 - 0.18 * stain[..., None]) + np.array([0.55, 0.32, 0.18]) * 0.18 * stain[..., None]
# granite speckle: dark and light dots
g = (st == "granite")
dots_dark = (speck > 1.9) & g; dots_light = (speck < -2.0) & g
col = np.where(dots_dark[..., None], col * 0.45, col)
col = np.where(dots_light[..., None], col * 0.6 + 0.4 * np.array([0.9, 0.88, 0.84]), col)
# veins: thin pale lines across some grey stones
v = (st == "vein")
proj = xx * np.cos(vdir[ids]) + yy * np.sin(vdir[ids])
vein = np.abs(np.sin(proj * vfreq[ids] * 2.2 + vph[ids] + n2 * 0.9))
vmask = (vein < 0.07) & v
col = np.where(vmask[..., None], col * 0.4 + 0.6 * np.array([0.86, 0.85, 0.82]), col)
# quartz: milky, a hint of translucency (lighter toward the crown), smoother
q = (st == "quartz")
hn = np.clip((height - H_LO) / (H_HI - H_LO), 0, 1)
col = np.where(q[..., None], col * (0.88 + 0.16 * hn[..., None]), col)
rough = np.where(valid, 0.72 + 0.12 * np.clip(n2 * 0.5, -1, 1), 1.0)
rough = np.where(q, 0.42, rough)
rough = np.where(st == "dark", 0.62, rough)

# --- ambient occlusion from the height field (several scales), voids dark
ao = np.ones((N, N), dtype=np.float32)
for sig_mm, k in [(0.25, 1.1), (0.7, 0.75), (1.6, 0.45)]:
    b = blur(height, sig_mm / PX)
    ao *= np.clip(1 - k * np.maximum(0, b - height), 0, 1)
ao = np.clip(ao, 0.05, 1)

# voids: mostly shadow, a little fine mulm and sand deep down
void = ~valid
col = np.where(void[..., None], np.array([0.16, 0.13, 0.10]) * (0.8 + 0.2 * n2[..., None]), col)
# the stone darkens toward its edge where it turns down into the gap (a wet stone's rim)
alb_out = np.clip(col * (0.35 + 0.65 * ao[..., None]), 0, 1)

def srgb(x):
    x = np.clip(x, 0, 1)
    return np.where(x <= 0.0031308, x * 12.92, 1.055 * np.power(x, 1 / 2.4) - 0.055)

# natural aquarium gravel is muted: pull every stone a little toward its own grey
lum = (alb_out * np.array([0.3, 0.55, 0.15])).sum(-1, keepdims=True)
alb_out = lum + (alb_out - lum) * 0.8
# palette values are display (sRGB-ish) values already: write them as they are
alb8 = (np.clip(alb_out, 0, 1) * 255 + 0.5).astype(np.uint8)

# --- normal (x right, y toward +v = down the image rows)
hm = height
dx = (np.roll(hm, -1, 1) - np.roll(hm, 1, 1)) / (2 * PX)
dy = (np.roll(hm, -1, 0) - np.roll(hm, 1, 0)) / (2 * PX)
dx = blur(dx, 0.6); dy = blur(dy, 0.6)
nx, ny, nz = -dx, -dy, np.ones_like(dx)
ln = np.sqrt(nx * nx + ny * ny + nz * nz)
nrm8 = (np.stack([nx / ln, ny / ln, nz / ln], -1) * 0.5 + 0.5)
nrm8 = (nrm8 * 255 + 0.5).astype(np.uint8)

hao = np.stack([hn, ao, rough], -1)
hao8 = (np.clip(hao, 0, 1) * 255 + 0.5).astype(np.uint8)

os.makedirs(a.out, exist_ok=True)
Image.fromarray(alb8).save(os.path.join(a.out, "gravel_albedo.jpg"), quality=90)
Image.fromarray(nrm8).save(os.path.join(a.out, "gravel_normal.jpg"), quality=92, subsampling=0)
Image.fromarray(hao8).save(os.path.join(a.out, "gravel_hao.jpg"), quality=92, subsampling=0)
print("pebbles", P, "void fraction %.3f" % void.mean())
if a.preview:
    # a lit preview: light from the upper left at 35 degrees, to judge the tile by eye
    L = np.array([-0.5, -0.5, 0.7]); L /= np.linalg.norm(L)
    nn = np.stack([nx / ln, ny / ln, nz / ln], -1)
    lam = np.clip((nn * L).sum(-1), 0, 1)
    lit = alb_out * (0.25 + 0.9 * lam[..., None])
    tile2 = np.tile(lit, (2, 2, 1))
    Image.fromarray((np.clip(tile2, 0, 1) * 255).astype(np.uint8)).save(a.preview, quality=90)
