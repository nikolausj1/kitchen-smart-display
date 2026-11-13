#!/usr/bin/env python3
"""Find the painted eye on a packed fish mesh and record it in fish.json (round 4: eyes that move).

    python3 scripts/aquarium/measure_mesh_eye.py tetra gourami rummynose ...   [--tv] [--debug]

Reads tvos/Resources/Aquarium/fish/<species>/mesh.bin (body group) and its albedo, rasterises the right side of the
head into a side view (s, h) keeping the outermost surface, and looks for the pupil: the dark disc with the
brightest ring round it (a black pupil inside a pale or coloured iris). Writes `mesh.eye` = [s, h, |z| of the skin at
the pupil, iris radius] in total-length units (and `mesh.tv.eye` for the TV mesh with --tv). The app lays a built
eye dome over it (FishTemplate.meshEyeCentre) that turns in its socket.
`--debug` writes <species>_eye.png into the scratch dir given by AQ_SCRATCH (or /tmp) to check the find.
"""
import json
import os
import struct
import sys
from pathlib import Path

import numpy as np
import cv2
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
DST = ROOT / "tvos" / "Resources" / "Aquarium" / "fish"
RES = 0.0012          # side-view raster step (total-length units)


def read_mesh(path):
    d = path.read_bytes()
    assert d[:4] == b"AQFM"
    _, n, g = struct.unpack("<III", d[4:16])
    counts = struct.unpack("<%dI" % g, d[16:16 + 4 * g])
    o = 16 + 4 * g
    v = np.frombuffer(d, "<f4", n * 8, o).reshape(n, 8)
    o += n * 32
    groups = []
    for c in counts:
        groups.append(np.frombuffer(d, "<u4", c, o).reshape(-1, 3))
        o += 4 * c
    return v[:, :3].astype(float), v[:, 6:8].astype(float), groups


def raster(pos, uv, tris, alb):
    s = 0.5 - pos[:, 0]
    keep = (pos[tris, 2].min(1) > 0) & (s[tris].max(1) < 0.4)
    tris = tris[keep]
    H, W = alb.shape[:2]
    s0, s1, h0, h1 = 0.0, 0.4, pos[:, 1].min(), pos[:, 1].max()
    nx, ny = int((s1 - s0) / RES) + 1, int((h1 - h0) / RES) + 1
    zbuf = np.full((ny, nx), -1.0)
    lum = np.full((ny, nx), np.nan)
    gray = cv2.cvtColor(alb, cv2.COLOR_RGB2GRAY).astype(float) / 255
    for t in tris:
        P = np.stack([(s[t] - s0) / RES, (h1 - pos[t, 1]) / RES], 1)
        Z = pos[t, 2]
        x0, x1 = int(np.floor(P[:, 0].min())), int(np.ceil(P[:, 0].max()))
        y0, y1 = int(np.floor(P[:, 1].min())), int(np.ceil(P[:, 1].max()))
        x0, y0 = max(0, x0), max(0, y0)
        x1, y1 = min(nx - 1, x1), min(ny - 1, y1)
        if x1 < x0 or y1 < y0:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        a, b, c = P
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-9:
            continue
        w0 = ((b[1] - c[1]) * (xs - c[0]) + (c[0] - b[0]) * (ys - c[1])) / den
        w1 = ((c[1] - a[1]) * (xs - c[0]) + (a[0] - c[0]) * (ys - c[1])) / den
        w2 = 1 - w0 - w1
        inside = (w0 >= -1e-4) & (w1 >= -1e-4) & (w2 >= -1e-4)
        if not inside.any():
            continue
        z = w0 * Z[0] + w1 * Z[1] + w2 * Z[2]
        U = w0 * uv[t[0], 0] + w1 * uv[t[1], 0] + w2 * uv[t[2], 0]
        V = w0 * uv[t[0], 1] + w1 * uv[t[1], 1] + w2 * uv[t[2], 1]
        sub = zbuf[y0:y1 + 1, x0:x1 + 1]
        lsub = lum[y0:y1 + 1, x0:x1 + 1]
        m = inside & (z > sub)
        px = np.clip((U[m] % 1) * W, 0, W - 1).astype(int)
        py = np.clip((V[m] % 1) * H, 0, H - 1).astype(int)
        sub[m] = z[m]
        lsub[m] = gray[py, px]
    return zbuf, lum, (s0, h1)


def find_eye(zbuf, lum, hint_s=(0.03, 0.22), h1=0.0):
    filled = ~np.isnan(lum)
    L = np.where(filled, lum, np.nanmean(lum)).astype(np.float32)
    # a grey opening drops the painted highlight inside the pupil (a small bright dot)
    L = cv2.morphologyEx(L, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7)))
    L = np.where(filled, L, 0).astype(np.float32)
    F = filled.astype(np.float32)
    best = None
    for rp_cells in range(3, 30):
        r = rp_cells
        k = 2 * int(r * 2.4) + 1
        yy, xx = np.mgrid[:k, :k] - k // 2
        d = np.sqrt(xx ** 2 + yy ** 2)
        disc = (d <= r * 0.8).astype(np.float32)
        ring = ((d >= r * 1.35) & (d <= r * 2.2)).astype(np.float32)
        sd = cv2.filter2D(L, -1, disc, borderType=cv2.BORDER_CONSTANT)
        nd = cv2.filter2D(F, -1, disc, borderType=cv2.BORDER_CONSTANT)
        sr = cv2.filter2D(L, -1, ring, borderType=cv2.BORDER_CONSTANT)
        nr = cv2.filter2D(F, -1, ring, borderType=cv2.BORDER_CONSTANT)
        md = sd / np.maximum(nd, 1)
        mr = sr / np.maximum(nr, 1)
        # the iris goes all the way round: the ring's darkest quadrant counts (a dark stripe through the disc fails)
        for q in range(4):
            ang = np.arctan2(yy, xx)
            qk = (ring * ((ang >= -np.pi + q * np.pi / 2) & (ang < -np.pi + (q + 1) * np.pi / 2))).astype(np.float32)
            mq = cv2.filter2D(L, -1, qk, borderType=cv2.BORDER_CONSTANT) / np.maximum(cv2.filter2D(F, -1, qk, borderType=cv2.BORDER_CONSTANT), 1)
            mr = np.minimum(mr, mq * 1.15)
        ok = (nd > disc.sum() * 0.95) & (nr > ring.sum() * 0.8) & (md < 0.3)
        score = np.where(ok, (mr - md) * (1 + 0.02 * r), -1)
        # only the head
        ny, nx = L.shape
        sx = np.arange(nx) * RES
        score[:, (sx < hint_s[0]) | (sx > hint_s[1])] = -1
        if len(hint_s) > 2:   # and a band of heights
            hy = h1 - (np.arange(ny) + 0.5) * RES
            score[(hy < hint_s[2]) | (hy > hint_s[3]), :] = -1
        iy, ix = np.unravel_index(np.argmax(score), score.shape)
        if best is None or score[iy, ix] > best[0]:
            best = (float(score[iy, ix]), iy, ix, r)
    return best


def measure(species, tv=False, debug=False, hint=(0.03, 0.22)):
    d = DST / species
    info = json.loads((d / "fish.json").read_text())
    mi = info["mesh"]
    tgt = mi["tv"] if tv else mi
    pos, uv, groups = read_mesh(d / tgt["file"])
    alb = np.asarray(Image.open(d / tgt["albedo"]).convert("RGB"))
    zbuf, lum, (s0, h1) = raster(pos, uv, groups[0], alb)
    sc, iy, ix, r = find_eye(zbuf, lum, hint, h1)
    s = s0 + (ix + 0.5) * RES
    h = h1 - (iy + 0.5) * RES
    rr = max(1, int(r * 0.5))
    z = float(np.max(zbuf[max(0, iy - rr):iy + rr + 1, max(0, ix - rr):ix + rr + 1]))
    rp = r * RES
    iris = rp * 2.0
    tgt["eye"] = [round(s, 5), round(h, 5), round(z, 5), round(iris, 5)]
    (d / "fish.json").write_text(json.dumps(info, indent=1))
    print(species, "tv" if tv else "", "eye s %.4f h %.4f z %.4f pupil r %.4f iris r %.4f (score %.2f)" % (s, h, z, rp, iris, sc))
    if debug:
        img = np.nan_to_num(lum, nan=0.5)
        img = cv2.cvtColor((img * 255).astype(np.uint8), cv2.COLOR_GRAY2BGR)
        img = cv2.resize(img, None, fx=3, fy=3, interpolation=cv2.INTER_NEAREST)
        cv2.circle(img, (int(ix * 3), int(iy * 3)), int(r * 3), (0, 0, 255), 1)
        cv2.circle(img, (int(ix * 3), int(iy * 3)), int(r * 6), (0, 255, 0), 1)
        out = Path(os.environ.get("AQ_SCRATCH", "/tmp")) / f"{species}{'_tv' if tv else ''}_eye.png"
        cv2.imwrite(str(out), img)


if __name__ == "__main__":
    # species[:s0,s1] limits the search to that stretch of the head (s from the nose)
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    for a in args:
        sp, _, rng = a.partition(":")
        hint = tuple(float(x) for x in rng.split(",")) if rng else (0.03, 0.22)
        measure(sp, tv="--tv" in sys.argv, debug="--debug" in sys.argv, hint=hint)
