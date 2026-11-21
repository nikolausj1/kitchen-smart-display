"""Round 3 wind-in checks on the relaxed rails: max one-frame displacement of any
visible tape point (4.9-8.3 s, i.e. excluding the final flick), the strand's slack
ratio per frame (chain length between exit and release point / actual polyline
length of that stretch), tape height and pencil clearance.
    python3 check_wind.py SIM_DIR"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C
d = sys.argv[1]
z = np.load(os.path.join(d, "tape_rails.npz")); L, R = z["L"].astype(float), z["R"].astype(float)
raw = np.load(os.path.join(d, "tape_sim_raw.npz")); SR, sig = raw["SR"], raw["sig"]; SQ = np.load(os.path.join(d, "tape_sq.npy"))
P = np.load(os.path.join(d, "tape_sim.npz"))["P"].astype(float)
f0, f1 = int(np.ceil(C.T_WIND0 * 30)), int(8.3 * 30)
worst = (0, -1)
for f in range(f0, f1):
    vis = (L[f, :, 1] < 0.5) & (L[f + 1, :, 1] < 0.5)
    if vis.any():
        dm = max(np.linalg.norm(L[f + 1] - L[f], axis=1)[vis].max(), np.linalg.norm(R[f + 1] - R[f], axis=1)[vis].max())
        if dm > worst[0]:
            worst = (dm, f)
print(f"max one-frame displacement of visible tape, 4.9-8.3 s: {worst[0]:.1f} mm (frame {worst[1]})")
ratios = []
for f in range(f0, f1, 3):
    m = (sig >= SQ[f]) & (sig < SR[f])
    if m.sum() > 2:
        idx = np.nonzero(m)[0]
        actual = np.linalg.norm(np.diff(P[f, idx], axis=0), axis=1).sum()
        chord = (SR[f] - SQ[f])
        ratios.append((f, chord / max(actual, 1e-6)))
r = np.array([x[1] for x in ratios])
print(f"strand chain-length / laid-length per frame (every 3rd): min {r.min():.3f} max {r.max():.3f} median {np.median(r):.3f}")
print("  " + " ".join(f"{f}:{v:.3f}" for f, v in ratios[::4]))
hi = min(C.project(np.concatenate([L[f], R[f]])[np.concatenate([L[f], R[f]])[:, 1] < 0.5])[:, 1].min()
         for f in range(f0, 300) if (np.concatenate([L[f], R[f]])[:, 1] < 0.5).any())
print(f"highest tape during the wind-in: {hi * 1080:.0f} px")
hub = C.unproject(C.HUB_R_UV[0], C.HUB_R_UV[1], C.CASSETTE_FACE_Y)
wp = 1e9
for f in range(f0, 300):
    vis_, tip, a, _ = C.pencil_state(f / 30)
    pts = np.concatenate([L[f], R[f]]); pts = pts[pts[:, 1] < 1.0]
    if vis_ and len(pts):
        rel = pts - tip; s = np.clip(rel @ a, 0, C.PEN_LEN)
        wp = min(wp, np.linalg.norm(rel - s[:, None] * a, axis=1).min() - C.PEN_RADIUS)
print(f"min tape-to-pencil-surface during the wind-in: {wp:.1f} mm")
