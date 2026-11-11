#!/usr/bin/env python3
"""Pack the puffer: the shared pack (pack_fish_assets.pack) plus what this body needs.

  python3 scripts/aquarium/pack_puffer.py

On top of the shared fish.json / side.png / top.png / mesh.bin it writes:

  skin_side.png, skin_top.png, skin_front.png
      the photo plates for method B's projection bake: the painted eyes filled in with
      the skin around them (the built eyes sit there), the side view's pectoral fin and
      the top view's edge-on dorsal fin replaced with flank and back from next to them.
  fish.json "puffer"
      front plate mapping (orthographic, centre and pixels per total length), the eye
      centre measured on each plate, the mesh's own eye (centre and radius), so the
      built eyes can cover it on method C.
  mesh.bin
      regrouped for the puffer: the lips and the eye domes stay body (the shared
      heuristic called the lower lip a fin), dorsal / anal / caudal are median fins,
      the pectorals keep the shared split (method C draws procedural pectorals instead
      but keeps the group for look development).

Needs numpy, Pillow and OpenCV. Deterministic.
"""
import json
import struct
import sys
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pack_fish_assets as pfa  # noqa: E402

SPECIES = "puffer"
SRC = pfa.SRC / SPECIES
DST = pfa.DST / SPECIES


def load_rgba(p):
    return np.asarray(Image.open(p).convert("RGBA")).copy()


def plate_px(pl, bf, s, h):
    k = pl["tipX"] - pl["noseX"]
    t = s / bf
    ay = pl["noseY"] + (pl["tailBaseY"] - pl["noseY"]) * t
    return np.array([pl["noseX"] + s * k, ay - h * k])


def find_pupil(rgba, centre, radius):
    """Centroid of the darkest blob within radius of centre (pixels)."""
    h, w = rgba.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w]
    lum = rgba[..., :3].astype(np.float32) @ np.array([0.3, 0.59, 0.11])
    near = (xx - centre[0]) ** 2 + (yy - centre[1]) ** 2 < radius ** 2
    dark = near & (lum < 40) & (rgba[..., 3] > 200)
    if dark.sum() < 20:
        return np.array(centre, float), 0.0
    ys, xs = np.nonzero(dark)
    r = np.sqrt(dark.sum() / np.pi)
    return np.array([xs.mean(), ys.mean()]), float(r)


def fill_disc(rgba, c, r, feather=4):
    """Inpaint a disc (Telea) from the surrounding skin, alpha untouched."""
    h, w = rgba.shape[:2]
    m = np.zeros((h, w), np.uint8)
    cv2.circle(m, (int(round(c[0])), int(round(c[1]))), int(round(r)), 255, -1)
    bgr = cv2.cvtColor(rgba[..., :3], cv2.COLOR_RGB2BGR)
    out = cv2.inpaint(bgr, m, max(3, int(r * 0.25)), cv2.INPAINT_TELEA)
    # break up the smooth fill with the grain of the skin around it
    rgba[..., :3] = cv2.cvtColor(out, cv2.COLOR_BGR2RGB)
    return rgba


def patch_from(rgba, mask, dx, dy, feather):
    """Replace the masked region with the image shifted by (dx, dy), feathered."""
    h, w = rgba.shape[:2]
    M = np.float32([[1, 0, dx], [0, 1, dy]])
    src = cv2.warpAffine(rgba[..., :3], M, (w, h), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)
    m = cv2.GaussianBlur(mask.astype(np.float32), (0, 0), feather)
    m = np.clip(m * 1.6, 0, 1)[..., None]
    rgba[..., :3] = (rgba[..., :3] * (1 - m) + src * m).astype(np.uint8)
    return rgba


def ellipse_mask(shape, c, ax, angle=0):
    m = np.zeros(shape[:2], np.uint8)
    cv2.ellipse(m, (int(c[0]), int(c[1])), (int(ax[0]), int(ax[1])), angle, 0, 360, 1, -1)
    return m


def read_mesh(path):
    d = path.read_bytes()
    n, g = struct.unpack("<II", d[8:16])
    cnt = struct.unpack("<%dI" % g, d[16:16 + 4 * g])
    o = 16 + 4 * g
    V = np.frombuffer(d[o:o + n * 32], "<f4").reshape(n, 8).astype(np.float64)
    o += n * 32
    G = []
    for c in cnt:
        G.append(np.frombuffer(d[o:o + 4 * c], "<u4").reshape(-1, 3).astype(np.int64))
        o += 4 * c
    return V, G


def main():
    pfa.pack(SPECIES)
    info = json.loads((DST / "fish.json").read_text())
    bf = info["bodyFrac"]
    side_pl, top_pl = info["side"], info["top"]
    k_side = side_pl["tipX"] - side_pl["noseX"]
    k_top = top_pl["tipX"] - top_pl["noseX"]

    # ---- side: the eye and the pectoral fin
    side = load_rgba(DST / "side.png")
    guess = plate_px(side_pl, bf, 0.093, 0.022)
    pc, pr = find_pupil(side, guess, 0.03 * k_side)
    eye_s = (pc[0] - side_pl["noseX"]) / k_side
    ay = side_pl["noseY"] + (side_pl["tailBaseY"] - side_pl["noseY"]) * eye_s / bf
    eye_h = (ay - pc[1]) / k_side
    side = fill_disc(side, pc, 0.0285 * k_side)
    # the pectoral fin lies over the flank: replace it with flank from behind it (same height)
    fc = plate_px(side_pl, bf, 0.333, 0.012)
    m = ellipse_mask(side.shape, fc, (0.066 * k_side, 0.062 * k_side))
    side = patch_from(side, m, -0.17 * k_side, 0, 0.006 * k_side)
    Image.fromarray(side).save(DST / "skin_side.png", optimize=True)

    # ---- top: both eyes and the dorsal fin seen edge on along the back
    top = load_rgba(DST / "top.png")
    eyes_top = []
    for sgn in (1, -1):
        g = plate_px(top_pl, bf, 0.08, sgn * 0.08)
        c, r = find_pupil(top, g, 0.03 * k_top)
        eyes_top.append(((c[0] - top_pl["noseX"]) / k_top,
                         abs((top_pl["noseY"] - c[1]) / k_top)))
        top = fill_disc(top, c, 0.03 * k_top)
    dc = plate_px(top_pl, bf, 0.61, 0.0)
    m = ellipse_mask(top.shape, dc, (0.05 * k_top, 0.011 * k_top))
    top = patch_from(top, m, 0, 0.03 * k_top, 0.004 * k_top)
    Image.fromarray(top).save(DST / "skin_top.png", optimize=True)

    # ---- front: crop, scale to 1024, measure, fill the eyes
    fr = load_rgba(SRC / "front.png")
    al = fr[..., 3]
    ys, xs = np.nonzero(al > 6)
    x0, y0, x1, y1 = xs.min() - 8, ys.min() - 8, xs.max() + 9, ys.max() + 9
    fr = fr[y0:y1, x0:x1]
    kk = 1024.0 / max(fr.shape[:2])
    fr = np.asarray(Image.fromarray(fr).resize((round(fr.shape[1] * kk), round(fr.shape[0] * kk)), Image.LANCZOS)).copy()
    pupils = []
    lum = fr[..., :3].astype(np.float32) @ np.array([0.3, 0.59, 0.11])
    n, lab, st, cen = cv2.connectedComponentsWithStats(((lum < 35) & (fr[..., 3] > 200)).astype(np.uint8))
    for i in range(1, n):
        if st[i, 4] > 300 * kk * kk:
            pupils.append(cen[i])
    pupils = sorted(pupils, key=lambda p: p[0])[:2]
    # body circle: the widest body section is 0.218 TL wide, about 1000 px of the 2048 source
    body_w_px = 1000 * kk
    widest = max(o["half"] for o in info["outline"]) * 2
    k_front = body_w_px / widest
    cx = (pupils[0][0] + pupils[1][0]) / 2
    # the section centre (axis + (upper - lower) / 2) sits 158 source px below the pupils
    cy_axis = (pupils[0][1] + pupils[1][1]) / 2 + 158 * kk + 0.005 * k_front
    eye_front = [abs(pupils[1][0] - pupils[0][0]) / 2 / k_front, (cy_axis - (pupils[0][1] + pupils[1][1]) / 2) / k_front]
    for p in pupils:
        fr = fill_disc(fr, p, 0.019 * k_front)
    # bleed into transparent pixels (bilinear edges)
    Image.fromarray(fr).save(DST / "skin_front.png", optimize=True)

    # ---- the mesh: regroup and find its eyes
    V, G = read_mesh(DST / "mesh.bin")
    pos, nrm, uv = V[:, :3], V[:, 3:6], V[:, 6:8]
    tris = np.concatenate(G)
    s = 0.5 - pos[:, 0]
    st_ = np.array([o["s"] for o in info["outline"]])
    up = np.interp(s, st_, [o["upper"] for o in info["outline"]])
    lw = np.interp(s, st_, [o["lower"] for o in info["outline"]])
    hw = np.interp(s, st_, [o["half"] for o in info["outline"]])
    y, az = pos[:, 1], np.abs(pos[:, 2])
    pec_v = (s > 0.14) & (s < 0.42) & (az > hw * 1.18 + 0.004) & (y < up * 0.4)
    fin_v = (((y > up + 0.010) | (y < -lw - 0.010)) & (s > 0.5)) | (s > bf + 0.010)
    tri_pec = pec_v[tris].sum(1) >= 2
    tri_fin = (fin_v[tris].sum(1) >= 2) & ~tri_pec
    groups = [tris[~tri_pec & ~tri_fin], tris[tri_fin], tris[tri_pec]]
    pv = np.unique(groups[2])
    right = pv[pos[pv, 2] > 0]
    inner = right[np.argsort(pos[right, 2])[: max(8, len(right) // 20)]]
    hinge = pos[inner].mean(0).tolist()
    pfa.write_mesh(DST / "mesh.bin", pos, nrm, uv, groups)

    alb = np.asarray(Image.open(DST / "mesh_albedo.png").convert("RGB")).astype(np.float32)
    H, W = alb.shape[:2]
    px = np.clip((uv * [W - 1, H - 1]).round().astype(int), 0, [W - 1, H - 1])
    col = alb[px[:, 1], px[:, 0]]
    lumv = col @ np.array([0.3, 0.59, 0.11])
    mesh_eye = None
    head = (s > 0.03) & (s < 0.2) & (pos[:, 2] > 0.02) & (y > -0.03)
    dark = head & (lumv < 45)
    if dark.sum() > 3:
        pupil = pos[dark].mean(0)
        nn = nrm[dark].mean(0)
        nn /= np.linalg.norm(nn)
        # the dome: head vertices standing out of the outline's section near the pupil
        d = np.linalg.norm(pos - pupil, axis=1)
        # the dome: vertices near the pupil that stand out of the head's smooth section
        d = np.linalg.norm(pos - pupil, axis=1)
        near = head & (d < 0.045)
        bulge = near & (az > hw * 1.0 + 0.002)
        rr = float(np.clip(np.percentile(d[bulge], 92), 0.018, 0.034)) if bulge.sum() > 8 else 0.024
        print("mesh eye: dark verts", int(dark.sum()), "bulge verts", int(bulge.sum()), "radius", rr)
        mesh_eye = [float(0.5 - pupil[0]), float(pupil[1]), float(pupil[2]), rr, nn.tolist()]

    info["mesh"]["groups"] = [int(len(g)) for g in groups]
    info["mesh"]["hinge"] = hinge
    info["puffer"] = {
        "skin": {"side": "skin_side.png", "top": "skin_top.png", "front": "skin_front.png"},
        "front": {"width": fr.shape[1], "height": fr.shape[0], "cx": float(cx), "cyAxis": float(cy_axis),
                  "pxPerTL": float(k_front)},
        "eyeSide": [float(eye_s), float(eye_h), float(pr / k_side)],
        "eyeTop": [[float(a), float(b)] for a, b in eyes_top],
        "eyeFront": [float(v) for v in eye_front],
        "meshEye": mesh_eye,
    }
    (DST / "fish.json").write_text(json.dumps(info, indent=1))
    print("puffer extras:", json.dumps(info["puffer"], indent=1))
    print("mesh groups", info["mesh"]["groups"], "hinge", hinge)


if __name__ == "__main__":
    main()
