"""Post-fix for sim_tape.py output: while only the exit-to-exit span is out (before the
spring at 0.12 s and after the wind completes at 8.7 s), the few free particles sag
forward out of the shell under gravity and show below its bottom edge. Pull them onto
the straight line between the exits (inside the shell, hidden), ramped in so the last
bit of tape visibly snaps in. Reads tape_sim_raw.npz (copy of the sim output), writes tape_sim.npz + tape_strip.pc2.

    python3 fix_span.py SIM_DIR
"""
import os, sys
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C
import sim_tape as S

sim = sys.argv[1]
z = np.load(os.path.join(sim, "tape_sim_raw.npz"))   # sim_tape.py output, kept untouched
P, D, sig = z["P"].astype(np.float64), z["D"].astype(np.float64), z["sig"]
exL = np.array([C.uv_to_xz(*C.EXIT_L_UV)[0], C.EXIT_Y, C.uv_to_xz(*C.EXIT_L_UV)[1]])
exR = np.array([C.uv_to_xz(*C.EXIT_R_UV)[0], C.EXIT_Y, C.uv_to_xz(*C.EXIT_R_UV)[1]])
span = np.linalg.norm(exR - exL)
S0 = 300.0
feedL = C.TAPE_OUT_MM * C.FEED_LEFT_FRAC
feedR = C.TAPE_OUT_MM - feedL
for f in range(C.N_FRAMES):
    t = f / C.FPS
    if t < C.T_SPRING0:
        wgt = 1.0
    elif t > C.T_WIND_DONE - 0.1:
        wgt = float(np.clip((t - (C.T_WIND_DONE - 0.1)) / 0.2, 0, 1)) ** 2
    else:
        continue
    fz = C.spring_feed(t)
    sl = S0 - feedL * fz
    sr = max(S0 + span + feedR * fz - C.TAPE_OUT_MM * C.wind_progress(t), sl + span)
    m = (sig > sl) & (sig < sr)
    fr = np.clip((sig[m] - sl) / (sr - sl), 0, 1)
    # tucked a little deeper/higher in the shell than the exits so no edge peeks out
    tuck = np.array([0.0, 3.5, 1.5]) * np.sin(np.pi * fr)[:, None] ** 0.3
    line = exL + (exR - exL) * fr[:, None] + tuck
    P[f, m] = P[f, m] * (1 - wgt) + line * wgt
    up = np.array([0.0, 1.0, 0.0])          # width across the shell depth, edge-on
    D[f, m] = S.normalize(D[f, m] * (1 - wgt) + up * wgt)
np.savez_compressed(os.path.join(sim, "tape_sim.npz"), P=P.astype(np.float32), D=D.astype(np.float32), sig=sig)
S.write_strip(sim, P.astype(np.float32), D.astype(np.float32))
