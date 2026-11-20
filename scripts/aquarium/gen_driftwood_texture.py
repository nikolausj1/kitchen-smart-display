#!/usr/bin/env python3
"""Generate the Aquarium's driftwood / spiderwood surface (overnight round, package "hardscape").

There is no CC0 scan of bark-stripped, water-worn driftwood that tiles, so this builds one from a height field:
long fibres (anisotropic band-limited noise, periodic so it tiles), the grain swirling round knots, deep dry
checks along the grain, knots with their rings, and a soft polish on the ridges. The grain runs along v (image
vertical), which is along the branch in AquariumScape's tube UVs.

Outputs in tvos/Resources/Aquarium/textures/:
  driftwood_albedo.jpg  pale tan to silver-brown wood, dark in the checks (sRGB)
  driftwood_normal.jpg  OpenGL tangent normal from the height
  driftwood_mask.jpg    R = AO (cavity), G = roughness, B = height

Usage: gen_driftwood_texture.py <textures dir> [--size 2048] [--preview <path>]
"""
import sys
import numpy as np
from PIL import Image

N = int(sys.argv[sys.argv.index("--size") + 1]) if "--size" in sys.argv else 2048
rng = np.random.default_rng(2611)
fy = np.fft.fftfreq(N)[:, None]
fx = np.fft.fftfreq(N)[None, :]

def band(sx, sy, seed):
    """Periodic gaussian-filtered noise: sx, sy are feature sizes (px) across and along the grain."""
    r = np.random.default_rng(seed)
    w = r.standard_normal((N, N))
    F = np.fft.fft2(w) * np.exp(-((fx * sx) ** 2 + (fy * sy) ** 2) * 2 * np.pi ** 2 / 4)
    a = np.real(np.fft.ifft2(F))
    return (a - a.mean()) / (a.std() + 1e-9)

def sample(a, x, y):
    """Bilinear, wrapping."""
    x0 = np.floor(x).astype(int); y0 = np.floor(y).astype(int)
    tx = x - x0; ty = y - y0
    x0 %= N; y0 %= N; x1 = (x0 + 1) % N; y1 = (y0 + 1) % N
    return (a[y0, x0] * (1 - tx) + a[y0, x1] * tx) * (1 - ty) + (a[y1, x0] * (1 - tx) + a[y1, x1] * tx) * ty

yy, xx = np.mgrid[0:N, 0:N].astype(np.float32)
s = N / 2048

# Grain warp: the fibres wander slowly, and swirl round a few knots.
warp = band(220 * s, 600 * s, 1) * 26 * s + band(60 * s, 180 * s, 2) * 5 * s
knots = []
for k in range(5):
    kx, ky = rng.uniform(0, N), rng.uniform(0, N)
    kr = rng.uniform(26, 60) * s
    knots.append((kx, ky, kr))
kmask = np.zeros((N, N), np.float32)
kring = np.zeros((N, N), np.float32)
for kx, ky, kr in knots:
    dx = (xx - kx + N / 2) % N - N / 2
    dy = (yy - ky + N / 2) % N - N / 2
    ell = np.sqrt(dx ** 2 + (dy / 2.4) ** 2)          # knots are long along the grain
    # fibres bend round the knot: push x away from its centre, fading with distance
    warp += dx * 1.1 * np.exp(-(ell / (kr * 1.5)) ** 2)
    m = np.clip(1.2 - ell / kr, 0, 1)
    kmask = np.maximum(kmask, m)
    kring += np.exp(-(ell / (kr * 1.6)) ** 2) * (0.5 + 0.5 * np.sin(ell / kr * 9.0))
xw = xx + warp

fib_fine = sample(band(3.0 * s, 70 * s, 3), xw, yy)
fib_mid = sample(band(9 * s, 160 * s, 4), xw, yy)
fib_big = sample(band(34 * s, 420 * s, 5), xw, yy)
# Checks: narrow deep grooves along the grain, broken into runs (dry cracks that stayed open in the water).
crk_field = sample(band(14 * s, 900 * s, 6), xw, yy)
crk_gate = sample(band(50 * s, 500 * s, 7), xw, yy)
crack = np.clip(1 - np.abs(crk_field) / 0.10, 0, 1) ** 1.5 * np.clip(crk_gate * 1.2 + 0.1, 0, 1)
fine_crk = np.clip(1 - np.abs(sample(band(7 * s, 400 * s, 8), xw, yy)) / 0.07, 0, 1) ** 1.5 * np.clip(sample(band(40 * s, 260 * s, 9), xw, yy) * 1.3, 0, 1)
# pores and small pits, stretched along the grain
pore = np.clip((sample(band(2.2 * s, 9 * s, 11), xw, yy) - 2.1) / 0.8, 0, 1)
# fibre ridges: a ridged profile across the grain (rounded tops, sharp valleys), as water wears soft wood away
ridge = 1 - np.abs(sample(band(6 * s, 260 * s, 12), xw, yy))
ridge = np.clip(ridge, 0, 1) ** 2

h = 0.5 + 0.10 * fib_big + 0.07 * fib_mid + 0.05 * fib_fine + 0.09 * ridge
h -= 0.40 * crack + 0.16 * fine_crk + 0.12 * pore
h += 0.06 * kring * 0.3
h += 0.10 * kmask - 0.25 * np.clip(kmask - 0.55, 0, 1) * 2   # raised knot rim, sunken heart
h = (h - h.min()) / (h.max() - h.min())

# Normal from height (OpenGL: +y up in the image means -row).
strength = 60.0 * s
gx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * 0.5 * strength
gy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * 0.5 * strength
nrm = np.stack([-gx, gy, np.ones_like(h)], -1)
nrm /= np.linalg.norm(nrm, axis=-1, keepdims=True)

def blur(a, r):
    F = np.fft.fft2(a) * np.exp(-((fx * r) ** 2 + (fy * r) ** 2) * 2 * np.pi ** 2)
    return np.real(np.fft.ifft2(F))
cav = np.clip(0.5 + (h - blur(h, 10 * s)) * 5.0, 0, 1)
ao = np.clip(0.35 + 0.65 * cav, 0, 1) * (1 - 0.5 * crack)

# Colour (linear): bleached tan on the ridges, warmer brown in the fibre valleys, near black-brown in the checks,
# a reddish cast in long streaks (spiderwood) and grey where it has bleached.
pale = np.array([0.40, 0.31, 0.21])
warm = np.array([0.24, 0.15, 0.08])
dark = np.array([0.05, 0.03, 0.018])
grey = np.array([0.33, 0.30, 0.26])
t = np.clip(0.5 + 0.9 * (fib_mid * 0.6 + fib_fine * 0.4) * 0.5 + 0.25 * fib_big, 0, 1)[..., None]
col = warm + (pale - warm) * t
streak = np.clip(sample(band(80 * s, 700 * s, 10), xw, yy) * 0.8, -1, 1)[..., None]
col = col * (1 + 0.18 * np.clip(streak, 0, 1) * np.array([0.6, -0.1, -0.5])) 
col = col + (grey - col) * np.clip(-streak, 0, 1) * 0.45
col = col + (dark - col) * np.clip(crack * 1.2 + fine_crk * 0.8 + pore, 0, 1)[..., None]
col *= (0.8 + 0.35 * ridge)[..., None]
col = col + (dark * 2.2 - col) * (np.clip(kmask - 0.55, 0, 1) * 2)[..., None] * 0.8
col *= (0.75 + 0.25 * cav)[..., None]
rough = np.clip(0.72 + 0.18 * (1 - cav) + 0.1 * crack - 0.08 * np.clip(fib_big, 0, 1), 0, 1)

def srgb(c): c = np.clip(c, 0, 1); return np.where(c <= 0.0031308, c * 12.92, 1.055 * c ** (1 / 2.4) - 0.055)
def save(a, p, q=90): Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8)).save(p, quality=q, subsampling=0)

out = sys.argv[1]
alb = srgb(col)
save(alb, f"{out}/driftwood_albedo.jpg", 88)
save(nrm * 0.5 + 0.5, f"{out}/driftwood_normal.jpg", 90)
save(np.stack([ao, rough, h], -1), f"{out}/driftwood_mask.jpg", 90)
print("albedo mean sRGB", alb.mean(axis=(0, 1)))
if "--preview" in sys.argv:
    p = sys.argv[sys.argv.index("--preview") + 1]
    # quick lit preview: albedo x (N.L) from the upper left, left half; albedo right half
    L = np.array([-0.5, 0.5, 0.7]); L /= np.linalg.norm(L)
    lit = alb * np.clip(nrm @ L, 0, 1)[..., None] ** (1 / 2.2) * 1.2
    im = np.concatenate([lit[:N // 2, :N // 2], alb[:N // 2, :N // 2]], 1)
    Image.fromarray((np.clip(im, 0, 1) * 255).astype(np.uint8)).resize((1536, 768)).save(p)
