#!/usr/bin/env python3
"""Pack the reef creature meshes (art-src/aquarium/reef/<name>/mesh/lod/, written by decimate_reef_mesh.py)
into the shipped folder tvos/Resources/Aquarium/reef/.

Per creature it writes
  <name>.bin           the mesh, normalised (below), binary layout below
  <name>_albedo.jpg    baked albedo (<= 1024)
  <name>_normal.jpg    baked tangent-space normal map
  <name>_rough.jpg     baked roughness
Anemones are hybrids: only the column and disc rim of the mesh ship (its tentacles read as faceted shards
close up); the free UV strip at u > 0.925 is painted flat white for the procedural tentacles and disc.
and one reef.json with what the shader needs per creature (disc height, top, column radius).

Normalisation (SceneKit, y up): the foot sits on y = 0, centred in x and z on the column; one unit is the
crown diameter (anemones) or the arm span (starfish). Anemones: the product-shot column is far too tall
for an animal seated in a crevice, so everything below the oral disc is squashed toward the disc
(COLUMN_SQUASH); the texture goes with it.

<name>.bin (little endian): char[4] "AQRM", uint32 version (1), uint32 vertexCount, uint32 indexCount,
then vertexCount * 8 float32 (px py pz nx ny nz u v), then indexCount uint32.

    python3 scripts/aquarium/pack_reef_assets.py [name ...]
"""
import json
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "art-src" / "aquarium" / "reef"
if not SRC.exists():   # a worktree: the gitignored sources live in the main checkout
    SRC = Path("/Users/justinnikolaus/_Developer/Smart Display/art-src/aquarium/reef")
DST = ROOT / "tvos" / "Resources" / "Aquarium" / "reef"

KIND = {"bta_rose": "anemone", "bta_green": "anemone", "magnifica": "anemone", "starfish": "starfish"}
# what ships: the magnificent anemone's generated column read as a red plastic wedge, so the app builds it
# procedurally and its pack is not shipped (pack it by name to compare)
# round 3: the anemones are fully procedural (AquariumAnemone.swift); only the starfish ships
SHIP = ["starfish"]
COLUMN_SQUASH = {"bta_rose": 0.12, "bta_green": 0.1, "magnifica": 0.14}
TEX = 1024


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
            f = []
            for tok in line.split()[1:]:
                p = tok.split("/")
                f.append((int(p[0]) - 1, int(p[1]) - 1 if len(p) > 1 and p[1] else -1, int(p[2]) - 1 if len(p) > 2 and p[2] else -1))
            F.append(f)
    return np.array(V), np.array(VT), np.array(VN), F


def unify(V, VT, VN, F):
    remap, pos, nrm, uv, idx = {}, [], [], [], []
    for f in F:
        ids = []
        for key in f:
            if key not in remap:
                remap[key] = len(pos)
                pos.append(V[key[0]]); uv.append(VT[key[1]] if key[1] >= 0 else (0, 0)); nrm.append(VN[key[2]] if key[2] >= 0 else (0, 1, 0))
            ids.append(remap[key])
        for k in range(1, len(ids) - 1):
            idx += [ids[0], ids[k], ids[k + 1]]
    return np.array(pos, float), np.array(nrm, float), np.array(uv, float), np.array(idx, np.int64)


def smooth_normals(pos, idx):
    n = np.zeros_like(pos)
    t = idx.reshape(-1, 3)
    fn = np.cross(pos[t[:, 1]] - pos[t[:, 0]], pos[t[:, 2]] - pos[t[:, 0]])
    for k in range(3):
        np.add.at(n, t[:, k], fn)
    return n / np.maximum(1e-9, np.linalg.norm(n, axis=1, keepdims=True))


def pack(name):
    lod = SRC / name / "mesh" / "lod"
    V, VT, VN, F = read_obj(lod / "reef_lod.obj")
    pos, nrm, uv, idx = unify(V, VT, VN, F)
    uv[:, 1] = 1.0 - uv[:, 1]
    kind = KIND[name]
    info = {"kind": kind}
    y = pos[:, 1]
    pos[:, 1] -= y.min()
    y = pos[:, 1]
    H = y.max()
    if kind == "anemone":
        # column axis from the lowest tenth; radius profile by height slices
        foot = pos[y < 0.1 * H]
        cx, cz = foot[:, 0].mean(), foot[:, 2].mean()
        pos[:, 0] -= cx; pos[:, 2] -= cz
        # the decimated column has few vertices: measure on area-weighted surface samples
        t = idx.reshape(-1, 3)
        a, b_, c = pos[t[:, 0]], pos[t[:, 1]], pos[t[:, 2]]
        area = np.linalg.norm(np.cross(b_ - a, c - a), axis=1)
        rng = np.random.default_rng(1)
        pick = rng.choice(len(t), 200000, p=area / area.sum())
        u, v = rng.random(200000), rng.random(200000)
        flip = u + v > 1
        u[flip], v[flip] = 1 - u[flip], 1 - v[flip]
        sp = a[pick] + (b_[pick] - a[pick]) * u[:, None] + (c[pick] - a[pick]) * v[:, None]
        srad, sy = np.hypot(sp[:, 0], sp[:, 2]), sp[:, 1]
        bins = 40
        prof = []
        for b in range(bins):
            m = (sy >= H * b / bins) & (sy < H * (b + 1) / bins)
            prof.append(np.percentile(srad[m], 95) if m.sum() > 20 else 0)
        prof = np.array(prof)
        col_r = np.median(prof[2:bins // 3])
        disc_bin = next(b for b in range(bins // 4, bins) if prof[b] > col_r * 1.25)
        disc = H * disc_bin / bins
        k = COLUMN_SQUASH[name]
        below = y < disc
        pos[below, 1] = disc - (disc - y[below]) * k
        pos[:, 1] -= pos[:, 1].min()
        disc = disc * k   # the foot moved up by disc * (1 - k)
        D = 2 * np.percentile(np.hypot(pos[:, 0], pos[:, 2]), 99.5)
        pos /= D
        info.update(disc=round(float(disc / D), 4), top=round(float(pos[:, 1].max()), 4), column=round(float(col_r / D), 4))
        nrm = smooth_normals(pos, idx)
        # hybrid: ship only the column and the disc rim (the generated skin); the tentacles are procedural
        # (the mesh's own read as faceted shards close up) and grow from the disc in AquariumReef
        dn = disc / D
        rim = 2 * np.percentile(np.hypot(pos[pos[:, 1] < dn, 0], pos[pos[:, 1] < dn, 2]), 97)
        info["rim"] = round(float(rim / 2), 4)
        t = idx.reshape(-1, 3)
        keep = (pos[t, 1] <= dn - 0.004).all(1)   # below the tentacle roots (no stubs at the rim)
        t = t[keep]
        used = np.unique(t)
        remap = -np.ones(len(pos), np.int64)
        remap[used] = np.arange(len(used))
        pos, nrm, uv = pos[used], nrm[used], uv[used]
        idx = remap[t].reshape(-1)
    else:
        cx, cz = (pos[:, 0].max() + pos[:, 0].min()) / 2, (pos[:, 2].max() + pos[:, 2].min()) / 2
        pos[:, 0] -= cx; pos[:, 2] -= cz
        D = max(np.ptp(pos[:, 0]), np.ptp(pos[:, 2]))
        pos /= D
        info.update(top=round(float(pos[:, 1].max()), 4))
        nrm = nrm / np.maximum(1e-9, np.linalg.norm(nrm, axis=1, keepdims=True))
    info["triangles"] = int(len(idx) // 3)
    DST.mkdir(parents=True, exist_ok=True)
    with open(DST / f"{name}.bin", "wb") as f:
        f.write(b"AQRM")
        f.write(struct.pack("<III", 1, len(pos), len(idx)))
        f.write(np.hstack([pos, nrm, uv]).astype("<f4").tobytes())
        f.write(idx.astype("<u4").tobytes())
    for src, dst, mode in (("albedo.png", "albedo", "RGB"), ("normal.png", "normal", "RGB"), ("roughness.png", "rough", "L")):
        im = Image.open(lod / src).convert(mode)
        if max(im.size) > TEX:
            im = im.resize((TEX, TEX), Image.LANCZOS)
        if kind == "anemone":
            # the free strip (u > 0.92, decimate_reef_mesh.py --strip): white albedo, flat normal, wet roughness,
            # for the procedural tentacles and disc that share this material (their colour is per vertex)
            a = np.array(im)
            x0 = int(im.size[0] * 0.925)
            a[:, x0:] = {"albedo": (255, 255, 255), "normal": (128, 128, 255), "rough": 90}[dst]
            im = Image.fromarray(a)
        im.save(DST / f"{name}_{dst}.jpg", quality=90)
    return info


def main():
    names = sys.argv[1:] or [n for n in SHIP if (SRC / n / "mesh" / "lod" / "reef_lod.obj").exists()]
    meta_path = DST / "reef.json"
    meta = json.loads(meta_path.read_text()) if meta_path.exists() else {}
    for n in names:
        meta[n] = pack(n)
        print(n, meta[n])
    meta_path.write_text(json.dumps(meta, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
