#!/usr/bin/env python3
"""Pack the scanned CC0 rock textures for the Aquarium hardscape (overnight round, package "hardscape").

Inputs (Poly Haven 2K JPEGs, CC0): coral_ground_02 (dragon stone: a porous, pitted, ochre and brown scan) and
marble_rock_02 (seiryu: a fissured stone whose crack network becomes white calcite veins on blue-grey).
Each folder holds diff.jpg, nor_gl.jpg, arm.jpg (AO, roughness, metal), disp.jpg.

Outputs in tvos/Resources/Aquarium/textures/:
  <stone>_scan_albedo.jpg  recoloured albedo (sRGB)
  <stone>_scan_normal.jpg  OpenGL tangent normal (as scanned)
  <stone>_scan_mask.jpg    R = AO, G = roughness, B = height (displacement)

Usage: pack_hardscape_textures.py <download dir> <textures dir> [--preview <dir>]
"""
import sys, os
import numpy as np
from PIL import Image

def load(p, mode="RGB"):
    return np.asarray(Image.open(p).convert(mode)).astype(np.float32) / 255.0

def srgb_to_lin(c): return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)
def lin_to_srgb(c): c = np.clip(c, 0, 1); return np.where(c <= 0.0031308, c * 12.92, 1.055 * c ** (1 / 2.4) - 0.055)

def blur(a, r):
    # separable box blur x3 (approx gaussian), wraps (the scans tile)
    for _ in range(3):
        for ax in (0, 1):
            acc = np.zeros_like(a)
            for k in range(-r, r + 1): acc += np.roll(a, k, axis=ax)
            a = acc / (2 * r + 1)
    return a

def save(a, p, q=90):
    Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8)).save(p, quality=q, subsampling=0)

def dragon(src):
    d = srgb_to_lin(load(f"{src}/diff.jpg"))
    arm = load(f"{src}/arm.jpg"); disp = load(f"{src}/disp.jpg", "L")
    lum = d @ np.array([0.2126, 0.7152, 0.0722], np.float32)
    # Dragon stone (ohko): a warm clay matrix, ochre to rust, olive-brown in the hollows, near black in the deep holes.
    lo = blur(lum, 24)
    t = np.clip((lum / np.maximum(lo, 1e-3) - 0.55) / 0.9, 0, 1)[..., None]  # local light/dark
    hollow = np.clip((0.55 - disp) / 0.35, 0, 1)[..., None]
    ochre = np.array([0.42, 0.25, 0.10], np.float32)   # linear
    rust = np.array([0.36, 0.15, 0.06], np.float32)
    olive = np.array([0.13, 0.10, 0.05], np.float32)
    # patches of rust and paler ochre over the stone (low frequency, from the scan's own blotches)
    patch = np.clip((blur(lum, 60) - blur(lum, 60).mean()) * 6 + 0.5, 0, 1)[..., None]
    base = ochre * patch + rust * (1 - patch)
    t = 0.35 + 0.65 * t          # the scan's dark mossy blotches read as camouflage at aquarium scale: softened
    col = olive + (base - olive) * t
    col *= (1 - 0.6 * hollow)
    # keep a little of the scan's own grain colour
    col = col * 0.8 + d * (col.mean() / max(d.mean(), 1e-3)) * 0.2
    col *= 1.0 / max(col.mean(), 1e-3) * 0.16   # mean linear albedo ~0.16
    return lin_to_srgb(col), arm, disp

def seiryu(src):
    d = srgb_to_lin(load(f"{src}/diff.jpg"))
    arm = load(f"{src}/arm.jpg"); disp = load(f"{src}/disp.jpg", "L")
    lum = d @ np.array([0.2126, 0.7152, 0.0722], np.float32)
    lo = blur(lum, 16)
    crack = np.clip((lo - lum) / np.maximum(lo, 1e-3) * 3.2 - 0.25, 0, 1)   # the dark fissures of the scan
    # Seiryu: blue-grey limestone, darker in broad mottles, with white calcite veins along the fissures.
    mott = blur(lum, 50); mott = (mott - mott.mean()) / (mott.std() + 1e-4)
    fine = (lum - lo) / (lo + 1e-3)
    # surface texture from the scan's displacement (the fine relief, not the colour) and its own grain
    dh = disp - blur(disp, 6); dh /= (dh.std() + 1e-4)
    g = 0.075 * (1 + 0.32 * np.tanh(mott * 0.8)) * (1 + 0.9 * np.tanh(fine * 2.5)) * (1 + 0.22 * np.tanh(dh * 0.7))
    # paler weathered skin in broad patches (seiryu greys to almost white where it has been exposed)
    skin = np.clip(blur(disp, 40) * 2.2 - 0.9 + 0.3 * np.tanh(mott), 0, 1)
    g = g * (1 + 0.7 * skin)
    col = np.stack([g * 0.88, g * 0.94, g * 1.05], -1)
    # veins: the strongest fissures, thinned, become calcite (bright, slightly warm)
    big = blur(crack, 3)
    vein = np.clip((big - 0.30) / 0.25, 0, 1) * np.clip((crack - 0.3) / 0.4, 0, 1)
    vein = blur(vein, 1)
    calc = np.array([0.42, 0.42, 0.40], np.float32)
    col = col + (calc - col) * vein[..., None] * 0.7
    # the scan's broad fissures that do not turn to vein stay as dark grooves
    col *= (1 - 0.45 * np.clip((crack - 0.15) / 0.5, 0, 1) * (1 - vein))[..., None]
    return lin_to_srgb(col), arm, disp

def main():
    src, out = sys.argv[1], sys.argv[2]
    prev = sys.argv[sys.argv.index("--preview") + 1] if "--preview" in sys.argv else None
    for stone, folder, fn in [("dragon", "coral_ground_02", dragon), ("seiryu", "marble_rock_02", seiryu)]:
        alb, arm, disp = fn(os.path.join(src, folder))
        save(alb, f"{out}/{stone}_scan_albedo.jpg", 88)
        nrm = load(os.path.join(src, folder, "nor_gl.jpg"))
        save(nrm, f"{out}/{stone}_scan_normal.jpg", 90)
        mask = np.stack([arm[..., 0], arm[..., 1], disp], -1)
        save(mask, f"{out}/{stone}_scan_mask.jpg", 90)
        if prev:
            Image.fromarray((alb * 255).astype(np.uint8)).resize((768, 768)).save(f"{prev}/{stone}_scan_albedo_prev.jpg")
        print(stone, "albedo mean (sRGB)", alb.mean(axis=(0, 1)))

if __name__ == "__main__":
    main()
