#!/usr/bin/env python3
"""Pack a bottom-crew animal's decimated generated mesh for the app (tvos/Resources/Aquarium/creatures/<name>/).

  python3 scripts/aquarium/pack_creature_assets.py crayfish [--flip] [--debug]

Input: art-src/aquarium/creatures/<name>/mesh/lod.obj and lod_albedo.png (decimate_creature_mesh.py).
Output: mesh.bin, albedo.jpg (1024) and rig.json.

The mesh is put into the animal's rig space (cm at 1.8x life; nose +X, up +Y, right +Z; see CrayfishModel.swift,
AquariumCorydoras.swift, AquariumSnail.swift), then labelled per vertex with the part it belongs to, so the app can
bind it to its own skeleton:

- crayfish: the generated legs and antennae are cut away (the app keeps its procedural ones); the carapace and
  head are part 0 (body), the abdomen is cut into six bands (parts 1..6, blended across each joint), the tail fan
  is the telson (7) and the uropods (8, 9); each claw is one rigid arm (10 left, 12 right) with its movable finger
  (11, 13). rig.json carries each claw's base, axis and finger pivot, the body widths and the shell's mean colour.
- cory: parts 0..3 along the spine (blended), the fins stay on the body.
- snail: one rigid part (0), the aperture facing +Z (the glass side is -Z in the app's snail frame).

mesh.bin (little endian): magic 'CRT1', uint32 vertex count, uint32 index count, then per vertex 3 f32 position,
3 f32 normal, 2 f32 uv, 2 u8 part labels, 2 u8 padding, f32 weight of the second label; then uint32 indices.
"""
import argparse
import json
import struct
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "art-src" / "aquarium" / "creatures"
DST = ROOT / "tvos" / "Resources" / "Aquarium" / "creatures"


def load_obj(path):
    v, vt, vn, faces = [], [], [], []
    for line in open(path):
        if line.startswith("v "):
            v.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("vt "):
            vt.append([float(x) for x in line.split()[1:3]])
        elif line.startswith("vn "):
            vn.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("f "):
            idx = []
            for t in line.split()[1:]:
                p = t.split("/")
                idx.append((int(p[0]) - 1, int(p[1]) - 1 if len(p) > 1 and p[1] else -1, int(p[2]) - 1 if len(p) > 2 and p[2] else -1))
            for k in range(1, len(idx) - 1):
                faces.append((idx[0], idx[k], idx[k + 1]))
    v, vt, vn = np.array(v, np.float32), np.array(vt or [[0, 0]], np.float32), np.array(vn or [[0, 1, 0]], np.float32)
    key = {}
    P, T, N, F = [], [], [], []
    global POSID
    POSID = []
    for f in faces:
        tri = []
        for c in f:
            if c not in key:
                key[c] = len(P)
                P.append(v[c[0]]); T.append(vt[max(0, c[1])]); N.append(vn[max(0, c[2])]); POSID.append(c[0])
            tri.append(key[c])
        F.append(tri)
    return np.array(P), np.array(T), np.array(N), np.array(F, np.int64)


def orient(P, N, flip, length_target, core_frac=0.12):
    """PCA in the horizontal (xz) plane: the long axis becomes +X (head +X by mass unless --flip), y stays up."""
    c = P.mean(0)
    Q = P - c
    cov = np.cov(Q[:, [0, 2]].T)
    w, vecs = np.linalg.eigh(cov)
    ax = vecs[:, np.argmax(w)]
    X = np.array([ax[0], 0, ax[1]]); Z = np.array([-ax[1], 0, ax[0]])
    x = Q @ X; z = Q @ Z
    # head: the half with more vertices (claws and carapace, or the fish's head)
    if (x > 0).sum() < (x < 0).sum():
        X, Z, x, z = -X, -Z, -x, -z
    if flip:
        X, Z, x, z = -X, -Z, -x, -z
    y = Q[:, 1]
    R = np.stack([X, [0, 1, 0], Z])            # rows: new axes
    Pn = np.stack([x, y, z], 1)
    Nn = N @ R.T
    # scale: the midline core (|z| small), robust extent along x
    width = np.percentile(np.abs(z), 95)
    core = np.abs(z) < core_frac * max(width, 1e-6) * 2
    lo, hi = np.percentile(x[core], 1), np.percentile(x[core], 99.5)
    s = length_target / (hi - lo)
    Pn *= s
    return Pn, Nn, lo * s, hi * s


def components(F, mask_faces, nverts):
    """Connected components (shared vertices) of the masked faces: list of face index arrays."""
    # connectivity by position (the unwrap splits vertices at uv seams)
    pid = np.array(POSID)
    parent = np.arange(pid.max() + 1)
    Fp = pid[F]

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a
    for f in Fp[mask_faces]:
        ra, rb, rc = find(f[0]), find(f[1]), find(f[2])
        parent[rb] = ra; parent[rc] = ra
    roots = np.array([find(f[0]) for f in Fp[mask_faces]])
    ids = np.nonzero(mask_faces)[0]
    out = {}
    for r, fi in zip(roots, ids):
        out.setdefault(r, []).append(fi)
    return [np.array(v) for v in out.values()]


def pack_crayfish(P, T, N, F, a, rig):
    P, N, lo, hi = orient(P, N, a.flip, 18.5)
    # rostrum tip at x = 8.5, telson end at -10
    P[:, 0] += 8.5 - hi
    x, y, z = P[:, 0], P[:, 1], P[:, 2]
    # body width and height from the carapace's upper half
    car = (x > 0.3) & (x < 4.5)
    top = np.percentile(y[car], 97)
    mid = np.median(y[car])
    upper = car & (y > mid)
    hw = float(np.percentile(np.abs(z[upper]), 92))
    print(f"crayfish: carapace half width {hw:.2f}, top {top:.2f}, median y {mid:.2f}, x range {x.min():.1f}..{x.max():.1f}")
    # the rig's body profile (half widths along x), scaled to the measured carapace
    prof_x = np.array([-10.5, -8, -6, -4, -2, -0.4, 0.6, 1.6, 2.6, 3.4, 4.3, 5.2, 6.0, 6.7, 7.4, 8.6, 9.5])
    prof_w = np.array([0.9, 1.0, 1.15, 1.3, 1.4, 1.45, 1.72, 1.78, 1.70, 1.60, 1.42, 1.18, 0.86, 0.48, 0.3, 0.15, 0.1])
    halfw = np.interp(x, prof_x, prof_w * hw / 1.78)
    # the tail fan spreads wider than the abdomen
    halfw = np.where(x < -7.6, halfw + 1.4, halfw)
    cent = P[F].mean(1)
    chw = np.interp(cent[:, 0], prof_x, prof_w * hw / 1.78)
    chw = np.where(cent[:, 0] < -7.6, chw + 1.4, chw)
    outside = np.abs(cent[:, 2]) > chw + 0.25
    # far ahead of the rostrum (claws, antennae) also counts as outside
    outside |= cent[:, 0] > 8.7
    comps = components(F, outside, len(P))
    keep = ~outside
    claws = {}
    for side, sg in ((0, -1), (1, 1)):
        cand = [c for c in comps if np.sign(cent[c, 2].mean()) == sg and cent[c, 0].mean() > 3.0]
        if not cand:
            print("crayfish: no claw found on side", side); continue
        best = max(cand, key=lambda c: len(c))
        keep[best] = True
        claws[side] = best
    # claws that cross the midline ahead of the head belong to both sides' components already; antennae (thin, long)
    # fall out as small components
    print(f"crayfish: {len(comps)} outside components, claw faces L {len(claws.get(0, []))} R {len(claws.get(1, []))}, "
          f"cut {int((~keep).sum())} of {len(F)} faces")
    F2 = F[keep]
    used = np.unique(F2)
    remap = -np.ones(len(P), np.int64); remap[used] = np.arange(len(used))
    claw_faces = {s: set(np.nonzero(np.isin(np.nonzero(keep)[0], c))[0]) for s, c in claws.items()}
    Fk = remap[F2]
    P, T, N = P[used], T[used], N[used]
    x, y, z = P[:, 0], P[:, 1], P[:, 2]
    lab = np.zeros((len(P), 2), np.uint8); wt = np.zeros(len(P), np.float32)
    # abdomen bands: the rig's segment fronts (CrayfishModel: x0 = -0.25, lengths 1.3 1.38 1.38 1.32 1.22 1.15)
    fronts = [-0.25]
    for L in [1.3, 1.38, 1.38, 1.32, 1.22, 1.15]:
        fronts.append(fronts[-1] - L)
    tel = fronts[-1]
    for i in range(len(P)):
        xi = x[i]
        if xi > fronts[0] + 0.25:
            continue
        k = 0
        while k < 6 and xi < fronts[k + 1]:
            k += 1
        part = 1 + k if k < 6 else 7
        # blend into the band in front across each joint
        d = xi - fronts[k]          # <= 0 inside band k
        prev = 0 if k == 0 else k   # part number of the band in front (0 = body)
        if d > -0.25:
            wa = 0.5 + d / 0.5      # 0.5 at the joint, 1 at +0.25 in front
            lab[i] = (part, prev); wt[i] = min(1, max(0, wa))
        else:
            lab[i] = (part, part)
        if part == 7 and abs(z[i]) > 0.75:
            lab[i] = (8 if z[i] < 0 else 9,) * 2; wt[i] = 0
    # claws: whole arm rigid, the outer prong of the tip on the finger bone
    rigclaws = []
    for side, sg in ((0, -1), (1, 1)):
        if side not in claws:
            rigclaws.append(None); continue
        fset = np.array(sorted(claw_faces[side]))
        vs = np.unique(Fk[fset])
        cp = P[vs]
        # base: the claw vertex nearest the body's side; axis: PCA, pointing away from the base
        c0 = cp.mean(0)
        u, s_, vt = np.linalg.svd(cp - c0, full_matrices=False)
        ax = vt[0]
        base_guess = np.array([4.4, -0.45, 1.05 * sg])
        if np.dot(ax, c0 - base_guess) < 0:
            ax = -ax
        t = (cp - c0) @ ax
        base = c0 + ax * t.min()
        tip = c0 + ax * t.max()
        Lc = float(t.max() - t.min())
        # the outer prong: past 72% along, offset outward (away from the midline) from the axis in the horizontal plane
        side_dir = np.cross(ax, [0, 1, 0]); side_dir /= max(np.linalg.norm(side_dir), 1e-6)
        if np.dot(side_dir, [0, 0, sg]) < 0:
            side_dir = -side_dir
        tt = (cp - base) @ ax / Lc
        off = (cp - (base + np.outer(tt * Lc, ax))) @ side_dir
        tipz = np.percentile(off[tt > 0.85], 50) if (tt > 0.85).any() else 0
        finger = (tt > 0.66) & (off > tipz)
        for j, vi in enumerate(vs):
            lab[vi] = (10 + 2 * side + (1 if finger[j] else 0),) * 2; wt[vi] = 0
        pivot = base + ax * (0.66 * Lc) + side_dir * float(np.percentile(off[(tt > 0.6) & (tt < 0.72)], 80) if ((tt > 0.6) & (tt < 0.72)).any() else 0.3)
        rigclaws.append({"base": base.tolist(), "axis": ax.tolist(), "length": Lc, "fingerPivot": pivot.tolist(), "tip": tip.tolist(),
                         "fingerVerts": int(finger.sum()), "verts": int(len(vs))})
        print(f"crayfish: claw {side} base {np.round(base, 2)} axis {np.round(ax, 2)} length {Lc:.2f}, finger verts {int(finger.sum())}/{len(vs)}")
    rig.update({"carapaceHalfWidth": hw, "carapaceTop": float(top), "claws": rigclaws,
                "bodyBottom": float(np.percentile(y[(x > 0.3) & (x < 4.5) & (lab[:, 0] == 0)], 3))})
    return P, T, N, Fk, lab, wt


def pack_cory(P, T, N, F, a, rig):
    P, N, lo, hi = orient(P, N, a.flip, 10.0, core_frac=0.3)
    P[:, 0] += 5.0 - hi            # snout at x = 5, tail tip near -5 (AquariumCorydoras rig)
    P[:, 1] -= np.median(P[:, 1])
    x = P[:, 0]
    piv = [0.8, -0.6, -1.9, -2.85]
    lab = np.zeros((len(P), 2), np.uint8); wt = np.zeros(len(P), np.float32)
    for i in range(len(P)):
        k = 0
        for j in range(1, 4):
            if x[i] < piv[j] + 0.5:
                k = j
        lab[i] = (k, k)
        if k > 0 and x[i] > piv[k] - 0.5:
            lab[i] = (k - 1, k); wt[i] = (piv[k] + 0.5 - x[i])
    rig.update({"yRange": [float(P[:, 1].min()), float(P[:, 1].max())], "xRange": [float(x.min()), float(x.max())]})
    return P, T, N, F, lab, wt


def pack_shrimp(P, T, N, F, a, rig):
    P, N, lo, hi = orient(P, N, a.flip, 7.3, core_frac=0.3)
    P[:, 0] += 3.3 - hi
    x, y, z = P[:, 0], P[:, 1], P[:, 2]
    # body line: the median height per x slice; cut what hangs well below it (the generated legs) or sticks out sideways
    cent = P[F].mean(1)
    bins = np.linspace(x.min(), x.max(), 30)
    idx = np.clip(np.digitize(cent[:, 0], bins), 1, len(bins) - 1)
    top = np.array([np.percentile(cent[idx == b, 1], 95) if (idx == b).any() else 0 for b in range(len(bins) + 1)])
    mid = np.array([np.percentile(cent[idx == b, 1], 60) if (idx == b).any() else 0 for b in range(len(bins) + 1)])
    depth = top - mid
    keep = cent[:, 1] > mid[idx] - 1.6 * depth[idx]
    keep &= np.abs(cent[:, 2]) < 0.9
    print(f"shrimp: kept {int(keep.sum())} of {len(F)} faces")
    F2 = F[keep]
    used = np.unique(F2)
    remap = -np.ones(len(P), np.int64); remap[used] = np.arange(len(used))
    F2 = remap[F2]; P, T, N = P[used], T[used], N[used]
    # the body's own bottom to the rig's: the hip line (y 0.25) just under the carapace
    car = (P[:, 0] > 0.3) & (P[:, 0] < 2.2)
    P[:, 1] += 0.25 - np.percentile(P[car, 1], 5)
    x = P[:, 0]
    lab = np.zeros((len(P), 2), np.uint8); wt = np.zeros(len(P), np.float32)
    cuts = [0.0, -1.25, -2.5]
    for i in range(len(P)):
        k = 0
        for j, c in enumerate(cuts):
            if x[i] < c:
                k = j + 1
        lab[i] = (k, k)
        if k > 0 and x[i] > cuts[k - 1] - 0.25:
            lab[i] = (k, k - 1); wt[i] = (x[i] - (cuts[k - 1] - 0.25)) / 0.5
    return P, T, N, F2, lab, wt


def pack_snail(P, T, N, F, a, rig):
    # the shell as generated: centre it, longest extent 5.0 cm (1.8x a 2.8 cm nerite); the app orients it
    c = (P.max(0) + P.min(0)) / 2
    P = P - c
    s = 5.0 / float((P.max(0) - P.min(0)).max())
    P = P * s
    lab = np.zeros((len(P), 2), np.uint8); wt = np.zeros(len(P), np.float32)
    rig.update({"extent": (P.max(0) - P.min(0)).tolist()})
    return P, T, N, F, lab, wt


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("name")
    ap.add_argument("--flip", action="store_true")
    a = ap.parse_args()
    src = SRC / a.name / "mesh"
    P, T, N, F = load_obj(src / "lod.obj")
    print(f"{a.name}: {len(P)} vertices, {len(F)} triangles in")
    rig = {"name": a.name}
    fn = {"crayfish": pack_crayfish, "cory": pack_cory, "snail": pack_snail, "shrimp": pack_shrimp}[a.name]
    P, T, N, F, lab, wt = fn(P, T, N, F, a, rig)
    N = N / np.maximum(np.linalg.norm(N, axis=1, keepdims=True), 1e-6)
    img = Image.open(src / "lod_albedo.png").convert("RGB")
    arr = np.asarray(img, np.float32) / 255
    # mean colour of the textured surface (sampled at the vertices), for the procedural parts to match
    uvp = np.clip((T * [img.width - 1, (img.height - 1)]).astype(int), 0, [img.width - 1, img.height - 1])
    cols = arr[img.height - 1 - uvp[:, 1], uvp[:, 0]]
    body = lab[:, 0] == 0
    rig["meanColor"] = cols[body].mean(0).tolist() if body.any() else cols.mean(0).tolist()
    rig["darkColor"] = np.percentile(cols[body] if body.any() else cols, 15, axis=0).tolist()
    rig["triangles"] = int(len(F))
    if a.name == "snail":
        # the aperture: the pale, unstriped cream surface (the lip and shelf), as a direction from the centre
        lum = cols.mean(1); sat = cols.max(1) - cols.min(1)
        cream = (lum > np.percentile(lum, 80)) & (sat < 0.35)
        d = P[cream].mean(0) - P.mean(0)
        rig["apertureDir"] = (d / max(np.linalg.norm(d), 1e-6)).tolist()
        rig["apertureCentre"] = P[cream].mean(0).tolist()
        print("snail: aperture direction", np.round(rig["apertureDir"], 2), "cream verts", int(cream.sum()))
    out = DST / a.name
    out.mkdir(parents=True, exist_ok=True)
    with open(out / "mesh.bin", "wb") as f:
        f.write(b"CRT1"); f.write(struct.pack("<II", len(P), F.size))
        for i in range(len(P)):
            f.write(struct.pack("<8f2B2xf", *P[i], *N[i], *T[i], int(lab[i, 0]), int(lab[i, 1]), float(wt[i])))
        f.write(F.astype("<u4").tobytes())
    img.resize((1024, 1024), Image.LANCZOS).save(out / "albedo.jpg", quality=88)
    (out / "rig.json").write_text(json.dumps(rig, indent=1))
    print(f"{a.name}: packed {len(P)} vertices, {len(F)} triangles -> {out}")


if __name__ == "__main__":
    main()
