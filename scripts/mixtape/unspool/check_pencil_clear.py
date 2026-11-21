"""Smallest distance from the tape (relaxed rails) to the pencil (its capsule, at the
pose of each frame) and to the right hub centre, per frame from 3.5 s on.
    python3 check_pencil_clear.py SIM_DIR"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C
d = sys.argv[1]
z = np.load(os.path.join(d, "tape_rails.npz"))
L, R = z["L"].astype(float), z["R"].astype(float)
hub = C.unproject(C.HUB_R_UV[0], C.HUB_R_UV[1], C.CASSETTE_FACE_Y)
worst_p, worst_h = (1e9, -1), (1e9, -1)
for f in range(int(3.5 * C.FPS), L.shape[0]):
    pts = np.concatenate([L[f], R[f]])
    pts = pts[pts[:, 1] < 1.0]                     # outside the shell
    if not len(pts):
        continue
    dh = np.linalg.norm(pts - hub, axis=1).min()
    if dh < worst_h[0]:
        worst_h = (dh, f)
    vis, tip, a, _ = C.pencil_state(f / C.FPS)
    if vis:
        rel = pts - tip
        s = np.clip(rel @ a, 0, C.PEN_LEN)
        dp = np.linalg.norm(rel - s[:, None] * a, axis=1).min() - C.PEN_RADIUS
        if dp < worst_p[0]:
            worst_p = (dp, f)
print(f"tape to pencil surface, min over frames >= 3.5 s: {worst_p[0]:.1f} mm (frame {worst_p[1]})")
print(f"tape to right hub centre, min over frames >= 3.5 s: {worst_h[0]:.1f} mm (frame {worst_h[1]})")
