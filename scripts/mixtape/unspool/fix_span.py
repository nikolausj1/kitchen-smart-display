"""Post-pass on sim_tape.py output, and the render strip writer.

    python3 fix_span.py SIM_DIR       (sim_tape.py calls write_outputs itself)

1. While only the exit-to-exit span is out (before the burst at 0.12 s and after
   the wind completes at 8.7 s) the few free particles would sag out of the shell;
   they are pulled onto a line tucked inside it (hidden), ramped in so the last
   bit of tape visibly snaps home.
2. Width directors are low-passed along the tape (no single-segment flips).
3. Writes tape_sim.npz (nodes) and tape_strip.pc2 (Catmull-Rom upsampled ribbon,
   two vertices across the width) + tape_strip_rest.npy + tape_strip_u.npy (arc
   length per strip sample, for UVs).
"""
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C  # noqa: E402

TAPE_W = 3.81


def normalize(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)


def catmull(P, k):
    F, N, _ = P.shape
    Pp = np.concatenate([P[:, :1] * 2 - P[:, 1:2], P, P[:, -1:] * 2 - P[:, -2:-1]], 1)
    out = []
    for i in range(N - 1):
        p0, p1, p2, p3 = Pp[:, i], Pp[:, i + 1], Pp[:, i + 2], Pp[:, i + 3]
        for j in range(k):
            u = j / k
            out.append(0.5 * ((2 * p1) + (-p0 + p2) * u + (2 * p0 - 5 * p1 + 4 * p2 - p3) * u * u
                              + (-p0 + 3 * p1 - 3 * p2 + p3) * u ** 3))
    out.append(P[:, -1])
    return np.stack(out, 1)


def lead_strand(P, sig, SR, SQ, slack=1.02):
    """Wind-in (round 3): the reached tape is a taut lead strand, laid along its
    path from the right exit (over the door's lip when the release point is in
    front of the door) to the release point SQ, with the 2 % slack as a gentle sag.
    Tape not yet reached keeps its rest position (the sim already holds it)."""
    import sim_tape as S
    exR = C.unproject(*C.EXIT_R_UV, C.EXIT_Y)
    f0 = int(np.ceil(C.T_WIND0 * C.FPS))
    rest = P[f0].copy()
    feedL = C.TAPE_OUT_MM * C.FEED_LEFT_FRAC
    sl0 = S.S0 - feedL
    pile = sig >= sl0 - 1e-6

    def path_len(i, t):
        H, up, out, (w, h) = C.door_frame(t)
        Q = rest[i]
        if ((Q - H) @ out) > -S.DOOR_T / 2:
            lx = np.clip(Q[0], H[0] - w / 2 + 2, H[0] + w / 2 - 2)
            lp = H + np.array([lx - H[0], 0, 0]) + up * (h + 0.6) - out * 0.5
            return np.linalg.norm(lp - exR) + np.linalg.norm(Q - lp)
        return np.linalg.norm(Q - exR)
    # release point: walks along the chain so the strand is taut, but never faster
    # than VMAX of chain per second, so a strand meeting a hanging loop draws it
    # out over several frames instead of jumping
    VMAX = 450.0
    SQ = np.array(SR, float).copy()
    sq = float(SR[f0])
    for f in range(f0, P.shape[0]):
        t = f / C.FPS
        sr = float(SR[f])
        i = int(np.clip(np.searchsorted(sig, sq, side="right") - 1, 0, len(sig) - 1))
        while i > 0 and sig[i] > sl0 and sr - sig[i] < slack * path_len(i, t):
            i -= 1
        sq = min(sq, max(float(sig[i]), sq - VMAX / C.FPS))
        sq = min(sq, sr)
        SQ[f] = sq
        held = pile & (sig < sq) & (P[f, :, 1] < 2.0)
        P[f, held] = rest[held]
    for f in range(f0, P.shape[0]):
        t = f / C.FPS
        sr, sq = float(SR[f]), float(SQ[f])
        if sr - sq < 1.0:
            continue
        H, up, out, (w, h) = C.door_frame(t)
        iq = int(np.clip(np.searchsorted(sig, sq), 0, len(sig) - 1))
        Q = rest[iq]
        pts = [exR]
        if ((Q - H) @ out) > -S.DOOR_T / 2:
            lx = np.clip(Q[0], H[0] - w / 2 + 2, H[0] + w / 2 - 2)
            pts.append(H + np.array([lx - H[0], 0, 0]) + up * (h + 0.6) - out * 0.5)
        pts.append(Q)
        pts = np.array(pts)
        segl = np.linalg.norm(np.diff(pts, axis=0), axis=1)
        L = segl.sum()
        cum = np.concatenate([[0], np.cumsum(segl)])
        m = (sig >= sq) & (sig < sr)
        u = (sr - sig[m]) / max(sr - sq, 1e-6) * L
        k = np.clip(np.searchsorted(cum, u, side="right") - 1, 0, len(segl) - 1)
        a = (u - cum[k]) / np.maximum(segl[k], 1e-6)
        pos = pts[k] + (pts[k + 1] - pts[k]) * a[:, None]
        sag = np.sqrt(3.0 * (slack - 1.0) / 8.0) * segl[k] * np.sin(np.pi * a)
        pos[:, 2] -= sag
        # the sag never pushes the strand into the door plastic
        rel = pos - H
        nn = rel @ out
        sa = rel @ up
        behind = (k == 0) & (len(pts) == 3) | ((len(pts) == 2) & (nn < 0))
        inside = behind & (sa > 0) & (sa < h) & (nn > -S.DOOR_T - 0.8)
        pos[inside] -= out * (nn[inside] + S.DOOR_T + 0.8)[:, None]
        P[f, m] = pos
    lead_strand.SQ = SQ
    return P


def fix(P, D, sig, SR=None, SQ=None):
    import sim_tape as S
    if SQ is not None and os.environ.get("LEAD_STRAND") == "1":
        P = lead_strand(P, sig, SR, SQ)
    exL = C.unproject(*C.EXIT_L_UV, C.EXIT_Y)
    exR = C.unproject(*C.EXIT_R_UV, C.EXIT_Y)
    din = normalize(np.array(C.EXIT_IN))
    span = np.linalg.norm(exR - exL)
    feedL = C.TAPE_OUT_MM * C.FEED_LEFT_FRAC
    feedR = C.TAPE_OUT_MM - feedL
    for f in range(P.shape[0]):
        t = f / C.FPS
        if t < C.T_SPRING0:
            wgt = 1.0
        elif t > 8.3:
            # the last tape runs straight between the exits and is gone by 8.4 s
            wgt = float(np.clip((t - 8.3) / 0.25, 0, 1))
            wgt = wgt * wgt * (3 - 2 * wgt)
        else:
            continue
        fz = C.spring_feed(t)
        sl = S.S0 - feedL * fz
        sr = max(S.S0 + span + feedR * fz - C.TAPE_OUT_MM * C.wind_progress(t), sl + span)
        if SR is not None:
            sr = max(sr, float(SR[f]))
        m = (sig > sl) & (sig < sr)
        fr = np.clip((sig[m] - sl) / (sr - sl), 0, 1)
        tuck = din[None] * 5.0 * np.sin(np.pi * fr)[:, None] ** 0.3
        line = exL + (exR - exL) * fr[:, None] + tuck
        P[f, m] = P[f, m] * (1 - wgt) + line * wgt
        D[f, m] = normalize(D[f, m] * (1 - wgt) + np.array([0.0, 1.0, 0.0]) * wgt)
    # twist-free directors (the sim's own directors are not used for rendering)
    return P, D


def parallel_transport(P, d0=(0.0, 1.0, 0.0)):
    """Twist-free width directors along each frame's centreline (F, N, 3): start
    across the shell's depth at the left exit, then carry the direction along the
    curve with the minimal rotation at each step. Real tape barely twists; what you
    see change along a loop is how its face turns with the curve."""
    T = normalize(np.gradient(P, axis=1))
    D = np.zeros_like(P)
    d = np.tile(np.asarray(d0, float), (P.shape[0], 1))
    d = normalize(d - T[:, 0] * np.sum(d * T[:, 0], -1, keepdims=True))
    D[:, 0] = d
    for i in range(1, P.shape[1]):
        t0, t1 = T[:, i - 1], T[:, i]
        a = np.cross(t0, t1)
        c = np.sum(t0 * t1, -1, keepdims=True)
        d = d * c + np.cross(a, d) + a * np.sum(a * d, -1, keepdims=True) / np.maximum(1 + c, 1e-6)
        d = normalize(d - t1 * np.sum(d * t1, -1, keepdims=True))
        D[:, i] = d
    return D


def _smooth_curve(P, n=3):
    Q = P.copy()
    for _ in range(n):
        Q[:, 1:-1] = 0.25 * Q[:, :-2] + 0.5 * Q[:, 1:-1] + 0.25 * Q[:, 2:]
    return Q


def ribbon_frame(P, d0=(0.0, 1.0, 0.0), r_straight=300.0, r_full=80.0, spread=12.0, smooth=0):
    """Ribbon directors (F, N, 3) for a tape: the width axis follows the bend axis
    (binormal) wherever the centreline bends, fully where the bend radius is under
    r_full, not at all where it is over r_straight; in between and across straight
    runs the twist that this needs is spread out along the tape over about
    `spread` mm (a weighted least-squares fit of the twist angle against a
    parallel-transported, i.e. twist-free, reference frame). Sign choices follow
    the previous frame, so a face stays the same face over time."""
    from scipy.linalg import solve_banded
    F, N, _ = P.shape
    Q = _smooth_curve(P, smooth) if smooth else P
    ds = np.maximum(np.linalg.norm(np.gradient(Q, axis=1), axis=-1), 1e-6)
    G = np.gradient(Q, axis=1)
    # samples parked on top of each other inside the shell: borrow the neighbour's tangent
    for f_ in range(F):
        bad = np.linalg.norm(G[f_], axis=-1) < 1e-4
        if bad.any():
            good = np.nonzero(~bad)[0]
            if len(good):
                idx = good[np.clip(np.searchsorted(good, np.nonzero(bad)[0]), 0, len(good) - 1)]
                G[f_, bad] = G[f_, idx]
            else:
                G[f_, bad] = (1.0, 0, 0)
    T = normalize(G)
    K = np.gradient(T, axis=1) / ds[..., None]
    K = K - T * np.sum(K * T, -1, keepdims=True)
    K = np.nan_to_num(K)
    kap = np.where(ds > 0.05, np.linalg.norm(K, axis=-1), 0.0)
    B = normalize(np.cross(T, K) + 1e-12)
    W = np.clip((kap - 1.0 / r_straight) / (1.0 / r_full - 1.0 / r_straight), 0.0, 1.0)
    D = np.zeros_like(P)
    prev_theta = None
    prev_U0 = None
    for f in range(F):
        t = T[f]
        # twist-free reference frame U along the curve
        U = np.zeros((N, 3))
        u = np.asarray(d0, float) if prev_U0 is None else prev_U0
        u = normalize(u - t[0] * (u @ t[0]))
        U[0] = u
        for i in range(1, N):
            t0, t1 = t[i - 1], t[i]
            ax = np.cross(t0, t1)
            c = t0 @ t1
            u = u * c + np.cross(ax, u) + ax * (ax @ u) / max(1 + c, 1e-6)
            u = normalize(u - t1 * (u @ t1))
            U[i] = u
        V = np.cross(t, U)
        phi = np.arctan2(np.sum(B[f] * V, -1), np.sum(B[f] * U, -1))
        # sign-free (mod pi), unwrapped toward the previous frame's angle if any
        ref = np.zeros(N) if prev_theta is None else prev_theta
        th = np.zeros(N)
        last = ref[0]
        for i in range(N):
            r_ = ref[i] if prev_theta is not None else last
            k = np.round((r_ - phi[i]) / np.pi)
            th[i] = phi[i] + k * np.pi
            last = th[i]
        w = W[f] + 1e-4
        lam = (spread / max(float(np.median(ds[f])), 1e-3)) ** 2 * 0.012
        # (w + lam L) theta = w * th   with L the 1D Laplacian (free ends)
        ab = np.zeros((3, N))
        ab[0, 1:] = -lam
        ab[2, :-1] = -lam
        diag = w.copy()
        diag[:-1] += lam
        diag[1:] += lam
        ab[1] = diag
        if prev_theta is not None:
            # a light pull toward last frame's angles: no popping between frames
            ab[1] += 0.02
            rhs = w * th + 0.02 * prev_theta
        else:
            rhs = w * th
        theta = solve_banded((1, 1), ab, rhs)
        c, s = np.cos(theta)[:, None], np.sin(theta)[:, None]
        D[f] = normalize(U * c + V * s)
        prev_theta = theta
        prev_U0 = U[0]
    return D


def straighten(P, iters=400, r_full=25.0):
    """Smooth the centreline where it is nearly straight (a hanging leg's small
    wobble from the simulation), leave real bends alone. Without this the bend
    axis of a wobbly straight run flips back and forth and the strip twists in
    little facets; tape hanging under its own weight is straight."""
    Q = P.copy()
    for _ in range(iters):
        T = normalize(np.gradient(Q, axis=1))
        ds = np.maximum(np.linalg.norm(np.gradient(Q, axis=1), axis=-1), 1e-6)
        kap = np.linalg.norm(np.gradient(T, axis=1), axis=-1) / ds
        w = np.clip(1.0 - kap * r_full, 0.0, 1.0)[..., None] * 0.5
        lap = np.zeros_like(Q)
        lap[:, 1:-1] = 0.5 * (Q[:, :-2] + Q[:, 2:]) - Q[:, 1:-1]
        Q = Q + w * lap
    return Q


def edgewise_curvature(P, D, smooth=3):
    """Largest |curvature component along the width axis| (1/mm), per frame,
    measured on the lightly smoothed centreline (the one the frame was built on)."""
    Q = _smooth_curve(P, smooth)
    ds = np.maximum(np.linalg.norm(np.gradient(Q, axis=1), axis=-1), 1e-6)
    T = normalize(np.gradient(Q, axis=1))
    K = np.gradient(T, axis=1) / ds[..., None]
    e = np.abs(np.sum(K * D, -1))
    # ignore the tape parked inside the shell (pinned samples sit on top of each other)
    ok = np.ones_like(ds, bool)
    for sh in (-2, -1, 0, 1, 2):
        ok &= np.roll(ds, sh, axis=1) > 0.3
    e = np.where(ok, e, 0.0)
    return e[:, 2:-2].max(axis=1)


def write_strip(out_dir, P, D, k=3):
    Pu = catmull(P.astype(np.float64), k)
    Pu = _smooth_curve(Pu, 10 * k)       # the render curve is the curve the frame is built on
    Pu = straighten(Pu, iters=120, r_full=60.0)
    Du = ribbon_frame(Pu, smooth=0)
    ek = edgewise_curvature(Pu, Du, 0)
    ek_raw = ek
    np.save(os.path.join(out_dir, "edgewise_curvature.npy"), ek)
    # percentiles over every visible sample of every frame
    Q = Pu
    dsq = np.maximum(np.linalg.norm(np.gradient(Q, axis=1), axis=-1), 1e-6)
    Tq = normalize(np.gradient(Q, axis=1))
    Kq = np.gradient(Tq, axis=1) / dsq[..., None]
    e = np.abs(np.sum(Kq * Du, -1))[dsq > 0.3]
    pr = [np.percentile(e, p) for p in (50, 90, 95, 99)]
    print("edgewise radius percentiles over all samples (p50/p90/p95/p99): "
          + " / ".join(f"{1.0 / max(v, 1e-9):.0f} mm" for v in pr))
    print(f"edgewise curvature: worst frame radius {1.0 / max(ek.max(), 1e-9):.0f} mm, "
          f"median frame radius {1.0 / max(np.median(ek), 1e-9):.0f} mm; on the unsmoothed render curve "
          f"worst {1.0 / max(ek_raw.max(), 1e-9):.0f} mm")
    half = TAPE_W / 2
    F, M, _ = Pu.shape
    V = np.zeros((F, M * 2, 3), np.float32)
    V[:, 0::2] = Pu - Du * half
    V[:, 1::2] = Pu + Du * half
    path = os.path.join(out_dir, "tape_strip.pc2")
    with open(path, "wb") as fh:
        fh.write(struct.pack("<12siiffi", b"POINTCACHE2\0", 1, M * 2, 0.0, 1.0, F))
        fh.write(V.astype("<f4").tobytes())
    np.save(os.path.join(out_dir, "tape_strip_rest.npy"), V[0])
    np.save(os.path.join(out_dir, "tape_strip_u.npy"), np.arange(M) * (2.5 / k))
    print("strip verts", M * 2, "frames", F, "->", path)


def write_outputs(sim_dir):
    z = np.load(os.path.join(sim_dir, "tape_sim_raw.npz"))
    P, D, sig = z["P"].astype(np.float64), z["D"].astype(np.float64), z["sig"]
    P, D = fix(P, D, sig, z["SR"] if "SR" in z.files else None, z["SQ"] if "SQ" in z.files else None)
    np.save(os.path.join(sim_dir, "tape_sq.npy"), lead_strand.SQ if hasattr(lead_strand, "SQ")
            else (z["SQ"] if "SQ" in z.files else z["SR"]))
    np.savez_compressed(os.path.join(sim_dir, "tape_sim.npz"), P=P.astype(np.float32),
                        D=D.astype(np.float32), sig=sig)
    write_strip(sim_dir, P.astype(np.float32), D.astype(np.float32))


if __name__ == "__main__":
    write_outputs(sys.argv[1])
