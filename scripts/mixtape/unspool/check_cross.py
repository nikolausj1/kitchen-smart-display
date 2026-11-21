"""Report every place the tape passes from behind the door to in front of it other
than over the lip (the round-1 bug).    python3 check_cross.py SIM_DIR"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C
z = np.load(os.path.join(sys.argv[1], "tape_sim.npz"))
P = z["P"]
bad_frames = []
for f in range(P.shape[0]):
    t = f / C.FPS
    if C.door_open(t) < 0.3:
        continue
    H, up, out, (w, h) = C.door_frame(t)
    rel = P[f] - H
    sa, nn, xx = rel @ up, rel @ out, np.abs(rel[:, 0])
    cross = (np.sign(nn[1:] + 0.5) != np.sign(nn[:-1] + 0.5))
    mid = 0.5 * (sa[1:] + sa[:-1])
    inside = (mid > 0) & (mid < h - 2.0) & (0.5 * (xx[1:] + xx[:-1]) < w / 2 - 1)
    n = int((cross & inside).sum())
    if n:
        bad_frames.append((f, n))
print("frames with a crossing through the door (not over the lip):", len(bad_frames), bad_frames[:20])
