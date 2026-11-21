"""Quick software preview of the tape sim (no Blender): ribbon quads + door outline +
pencil over the matching frame of the app's recording.

    python3 preview2d.py SIM_DIR VIDEO OUT.png t1 t2 ...   [KNOCK_S env, default 1.41]
"""
import os
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402
import fix_span as FS  # noqa: E402

KNOCK = float(os.environ.get("KNOCK_S", "1.41"))


def bg_frame(video, t, cache):
    n = int(round((KNOCK + t) * 60))
    p = os.path.join(cache, f"bg_{n}.png")
    if not os.path.exists(p):
        os.makedirs(cache, exist_ok=True)
        subprocess.run(["/opt/homebrew/bin/ffmpeg", "-v", "error", "-y", "-i", video, "-vf",
                        f"select=eq(n\\,{n})", "-vframes", "1", p], check=True)
    return Image.open(p).convert("RGB")


def main():
    sim, video, out = sys.argv[1:4]
    ts = [float(a) for a in sys.argv[4:]]
    z = np.load(os.path.join(sim, "tape_sim.npz"))
    P, D = z["P"], z["D"]
    W, H = 1920, 1080
    L = FS.normalize(np.array([-0.15, -0.9, 0.4]))
    tiles = []
    cache = os.path.join(os.path.dirname(out), "bgcache")
    for t in ts:
        f = min(int(round(t * C.FPS)), P.shape[0] - 1)
        Pu = FS.catmull(P[f:f + 1].astype(float), 2)[0]
        Du = FS.catmull(D[f:f + 1].astype(float), 2)[0]
        T = FS.normalize(np.gradient(Pu, axis=0))
        Du = FS.normalize(Du - T * np.sum(Du * T, -1, keepdims=True))
        A, B = Pu - Du * 1.9, Pu + Du * 1.9
        Nrm = np.cross(T, Du)
        im = bg_frame(video, t, cache)
        dr = ImageDraw.Draw(im, "RGBA")
        q = C.project(C.door_corners(t)) * [W, H]
        dr.polygon([tuple(p) for p in q], outline=(0, 255, 255, 255))
        Hh, up, out_n, _ = C.door_frame(t)
        ua, ub = C.project(A) * [W, H], C.project(B) * [W, H]
        # behind the door from the camera: inner side of the door plane, inside its quad
        cam = np.array([C.CAM_X, -C.CAM_DIST, C.CAM_Z])
        nP = (Pu - Hh) @ out_n
        order = np.argsort(-Pu[:-1, 1])
        for i in order:
            if Pu[i, 1] > 1.2 and Pu[i + 1, 1] > 1.2:
                continue
            n = Nrm[i]
            front = (n @ (Pu[i] - cam)) < 0
            nn = n if front else -n
            lam = max(0.0, float(nn @ L))
            col = np.array([35, 20, 12]) if front else np.array([80, 46, 26])
            c = np.clip(col * (0.4 + 1.0 * lam), 0, 255)
            behind = nP[i] < -0.2
            if behind:
                c = c * 0.75 + np.array([20, 20, 20])
            poly = [tuple(ua[i]), tuple(ub[i]), tuple(ub[i + 1]), tuple(ua[i + 1])]
            dr.polygon(poly, fill=tuple(c.astype(int)) + ((170,) if behind else (255,)))
        vis, m = C.pencil_matrix(t)
        if vis:
            tip, ax = m[:3, 3], m[:3, 2]
            pts = C.project(np.array([tip + ax * s for s in (0, 20, C.PEN_LEN)])) * [W, H]
            dr.line([tuple(pts[0]), tuple(pts[1])], fill=(200, 160, 110, 255), width=4)
            dr.line([tuple(pts[1]), tuple(pts[2])], fill=(240, 190, 20, 255), width=40)
        dr.text((490, 390), f"t={t:.2f}s f={f}", fill=(255, 0, 0, 255))
        tiles.append(im.crop((380, 300, 1620, 1080)))
    cols = 3
    rows = (len(tiles) + cols - 1) // cols
    TW, TH = tiles[0].size
    sheet = Image.new("RGB", (cols * TW, rows * TH))
    for k, im in enumerate(tiles):
        sheet.paste(im, ((k % cols) * TW, (k // cols) * TH))
    sheet.resize((sheet.width // 2, sheet.height // 2)).save(out)


main()
