#!/usr/bin/env python3
"""Pack the bristlenose pleco (round 3) into tvos/Resources/Aquarium/fish/pleco/.

  python3 scripts/aquarium/pack_pleco.py

Inputs (art-src/aquarium/fish/pleco/mesh/obj/): the decimated mesh `fish_lod.obj`
(decimate_fish_mesh.py, ratio 0.2) and its albedo with the belly photo baked in
(`fish_lod_albedo_belly.png`, pleco_belly_bake.py).

Outputs:
  mesh.bin     the AQFM layout of pack_fish_assets.py, one group (one draw call), normalised:
               nose +X, total length 1, x in [-0.5, 0.5], z centred, the flat belly at y = belly
  albedo.jpg   1024 px
  pleco.json   measured landmarks the shader and the brain use (model units): the belly plane, the oral
               disc centre and radius, the gill slits, the body's half width behind the head

Needs numpy and Pillow. Deterministic.
"""
import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
SRC = REPO / "art-src" / "aquarium" / "fish" / "pleco" / "mesh" / "obj"
DST = REPO / "tvos" / "Resources" / "Aquarium" / "fish" / "pleco"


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


def main():
    V, VT, VN, F = read_obj(SRC / "fish_lod.obj")
    remap, pos, nrm, uv, tris = {}, [], [], [], []
    for f in F:
        ids = []
        for key in f:
            if key not in remap:
                remap[key] = len(pos)
                vi, ti, ni = key
                pos.append(V[vi]); uv.append(VT[ti] if ti >= 0 else (0, 0)); nrm.append(VN[ni] if ni >= 0 else (0, 1, 0))
            ids.append(remap[key])
        for k in range(1, len(ids) - 1):
            tris.append((ids[0], ids[k], ids[k + 1]))
    pos, nrm, uv = np.array(pos, float), np.array(nrm, float), np.array(uv, float)
    tris = np.array(tris, np.int64)
    L = pos[:, 0].max() - pos[:, 0].min()
    pos /= L
    pos[:, 0] -= (pos[:, 0].min() + pos[:, 0].max()) / 2
    pos[:, 2] -= (pos[:, 2].min() + pos[:, 2].max()) / 2
    # the head is the wide end
    def width(x0, x1):
        m = (pos[:, 0] > x0) & (pos[:, 0] < x1)
        return np.ptp(pos[m, 2]) if m.any() else 0
    if width(-0.45, -0.25) > width(0.25, 0.45):
        pos[:, 0] *= -1; pos[:, 2] *= -1; nrm[:, 0] *= -1; nrm[:, 2] *= -1
        print("flipped to nose +X")
    uv[:, 1] = 1.0 - uv[:, 1]
    # landmarks
    core = (np.abs(pos[:, 2]) < 0.05) & (pos[:, 0] > -0.15) & (pos[:, 0] < 0.3)
    belly = float(np.percentile(pos[core, 1], 3))
    head = pos[:, 0] > 0.28
    low_head = head & (pos[:, 1] < belly + 0.05) & (np.abs(pos[:, 2]) < 0.09)
    disc = pos[low_head].mean(0) if low_head.any() else np.array([0.38, belly, 0])
    disc_r = float(np.percentile(np.abs(pos[low_head, 2]), 90)) if low_head.any() else 0.06
    trunk = (pos[:, 0] > 0.1) & (pos[:, 0] < 0.2) & (pos[:, 1] > belly) & (pos[:, 1] < belly + 0.12)
    half = float(np.percentile(np.abs(pos[trunk, 2]), 60)) if trunk.any() else 0.1
    top = float(pos[core, 1].max())
    info = {"belly": belly, "top": top, "disc": [float(disc[0]), float(disc[2])], "discR": disc_r,
            "gillX": float(disc[0] - 0.12), "halfWidth": half,
            "extent": [float(np.ptp(pos[:, 0])), float(np.ptp(pos[:, 1])), float(np.ptp(pos[:, 2]))],
            "yMin": float(pos[:, 1].min()), "yMax": float(pos[:, 1].max()), "triangles": int(len(tris))}
    print(json.dumps(info, indent=1))
    DST.mkdir(parents=True, exist_ok=True)
    with open(DST / "mesh.bin", "wb") as f:
        f.write(b"AQFM")
        f.write(struct.pack("<III", 1, len(pos), 1))
        f.write(struct.pack("<I", len(tris) * 3))
        f.write(np.hstack([pos, nrm, uv]).astype("<f4").tobytes())
        f.write(tris.astype("<u4").tobytes())
    alb = SRC / "fish_lod_albedo_belly.png"
    if not alb.exists():
        alb = SRC / "fish_lod_albedo.png"
    Image.open(alb).convert("RGB").resize((1024, 1024), Image.LANCZOS).save(DST / "albedo.jpg", quality=90)
    (DST / "pleco.json").write_text(json.dumps(info, indent=1) + "\n")
    print("packed", DST)


if __name__ == "__main__":
    main()
