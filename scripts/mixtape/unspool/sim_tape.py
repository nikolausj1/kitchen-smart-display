"""Simulate the springing-out / winding-in cassette tape as a 3D ribbon (numpy PBD).

    python3 scripts/mixtape/unspool/sim_tape.py OUT_DIR [--seed N]

Writes OUT_DIR/tape_sim.npz (per-frame node positions + width directors, mm) and
OUT_DIR/tape_strip.pc2 (the render strip as a point cache for Blender's Mesh Cache
modifier, two vertices per sample across the tape width).

Model: a chain of particles (2.5 mm segments) with a width director per segment.
  - distance constraints (inextensible), bending toward a rest curl along the
    tape's surface normal (tape remembers the reel it was wound on), a ribbon rule
    (the width axis turns to lie across the bend; tape cannot bend in-plane),
    twist relaxation toward a small random rest twist,
  - gravity, air drag, collisions with the faceplate, the open door shelf, the key
    row, the pencil, and itself,
  - both ends live inside the cassette: particles past an exit point are pinned on
    a short path into the shell. Feeding moves the exit along the chain's arc
    coordinate, so tape is fed out (0.12..1.0 s, both exits) and reeled in through
    the right exit (4.9..8.7 s, driven by the pencil's spin).
"""

import math
import os
import struct
import sys

import numpy as np
from scipy.spatial import cKDTree

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402

TAPE_W = 3.81
SEG = 2.5
SUB = 24                    # substeps per frame
ITERS = 10
GRAV = 9810.0 * 0.2        # a little floaty: it is a gag, and tape is light
R_COL = 0.7                 # contact offset from surfaces
R_SELF = 1.1                # self-collision radius
KAPPA0 = 1.0 / 11.0
K_ATT = (2 * math.pi * 2.3) ** 2         # rest curl (1/mm)
CURL_SIGN = -1.0
BEND_SCHED = [(1, p, 0.8) for p in range(3)]


def smooth_noise(rng, n, scale, octaves=3):
    out = np.zeros(n)
    for o in range(octaves):
        k = max(2, int(n / (scale / 2 ** o)) + 2)
        pts = rng.standard_normal(k)
        xs = np.linspace(0, k - 1, n)
        out += np.interp(xs, np.arange(k), pts) / (2 ** o)
    return out / np.std(out)


def normalize(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)


def rotate_about(v, axis, ang):
    c, s = np.cos(ang)[..., None], np.sin(ang)[..., None]
    return v * c + np.cross(axis, v) * s + axis * np.sum(axis * v, -1, keepdims=True) * (1 - c)


def transport(d, t0, t1):
    a = np.cross(t0, t1)
    c = np.sum(t0 * t1, -1, keepdims=True)
    return d * c + np.cross(a, d) + a * np.sum(a * d, -1, keepdims=True) / np.maximum(1 + c, 1e-6)


def catmull_path(ctrl, n):
    ctrl = np.asarray(ctrl, float)
    Pp = np.vstack([2 * ctrl[0] - ctrl[1], ctrl, 2 * ctrl[-1] - ctrl[-2]])
    out = []
    segs = len(ctrl) - 1
    for k in range(n):
        g = k / (n - 1) * segs
        i = min(int(g), segs - 1)
        u = g - i
        p0, p1, p2, p3 = Pp[i], Pp[i + 1], Pp[i + 2], Pp[i + 3]
        out.append(0.5 * ((2 * p1) + (-p0 + p2) * u + (2 * p0 - 5 * p1 + 4 * p2 - p3) * u * u
                          + (-p0 + 3 * p1 - 3 * p2 + p3) * u ** 3))
    return np.array(out)


# Designed resting mess: a base path (x, y, z mm; loop radius) that leaves the left
# exit, crosses the open door, spills over its edge, loops down toward the key row
# and comes back up into the right exit. A coil of loops is wound around it. The
# middle of the arc (the tape that was spanning the exits, so the first tape out)
# is the lowest loop.
PILE_PATH = [
    (-13.6, 2.5, -14.4, 0.0),
    (-15.0, -10.0, -19.0, 2.0),
    (-27.0, -30.0, -13.0, 7.5),
    (-36.0, -60.0, -3.0, 9.5),
    (-31.0, -80.0, -22.0, 11.0),
    (-17.0, -76.0, -40.0, 12.5),
    (-3.0, -84.0, -49.0, 10.0),
    (11.0, -74.0, -38.0, 12.0),
    (25.0, -86.0, -21.0, 10.0),
    (35.0, -62.0, -3.0, 9.5),
    (24.0, -36.0, -11.0, 7.5),
    (15.0, -12.0, -19.0, 2.5),
    (13.6, 2.5, -14.4, 0.0),
]


def design_pile(total_len, rng, n_out):
    ctrl = np.array(PILE_PATH)
    ctrl[1:-1, 0] *= 0.85
    ctrl[:, 3] *= 0.75
    B = catmull_path(ctrl[:, :3], 4000)
    r = np.interp(np.linspace(0, 1, 4000), np.linspace(0, 1, len(ctrl)), ctrl[:, 3])
    r = r * np.clip(1.0 + 0.22 * smooth_noise(rng, 4000, 400.0), 0.6, 1.5)
    TB = normalize(np.gradient(B, axis=0))
    # parallel-transport frame along the base path
    N1 = np.zeros_like(B)
    ref = np.array([0.0, 0.0, 1.0])
    N1[0] = normalize(ref - TB[0] * (TB[0] @ ref))
    for k in range(1, len(B)):
        v = transport(N1[k - 1][None], TB[k - 1][None], TB[k][None])[0]
        N1[k] = normalize(v - TB[k] * (TB[k] @ v))
    N2 = np.cross(TB, N1)
    dl = np.linalg.norm(np.diff(B, axis=0), axis=1)
    dl = np.append(dl, dl[-1])
    jit = 1.0 + 0.35 * smooth_noise(rng, 4000, 600.0)

    def build(c):
        th = np.cumsum(c * jit * dl)
        Pc = B + r[:, None] * (np.cos(th)[:, None] * N1 + np.sin(th)[:, None] * N2)
        L = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(Pc, axis=0), axis=1))])
        return Pc, L
    lo, hi = 0.0, 3.0
    for _ in range(50):
        c = 0.5 * (lo + hi)
        _, L = build(c)
        lo, hi = (c, hi) if L[-1] < total_len else (lo, c)
    Pc, L = build(0.5 * (lo + hi))
    ss = np.linspace(0, L[-1], n_out)
    tgt = np.stack([np.interp(ss, L, Pc[:, k]) for k in range(3)], 1)
    axis = np.stack([np.interp(ss, L, TB[:, k]) for k in range(3)], 1)
    return tgt, normalize(axis)


def main():
    out_dir = sys.argv[1]
    seed = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 7
    rng = np.random.default_rng(seed)
    os.makedirs(out_dir, exist_ok=True)

    exL = np.array([C.uv_to_xz(*C.EXIT_L_UV)[0], C.EXIT_Y, C.uv_to_xz(*C.EXIT_L_UV)[1]])
    exR = np.array([C.uv_to_xz(*C.EXIT_R_UV)[0], C.EXIT_Y, C.uv_to_xz(*C.EXIT_R_UV)[1]])
    span = np.linalg.norm(exR - exL)
    outL = normalize(np.array([-0.05, -1.0, 0.15]))
    outR = normalize(np.array([0.05, -1.0, 0.15]))
    inL, inR = -outL, -outR

    S0 = 300.0
    feedL = C.TAPE_OUT_MM * C.FEED_LEFT_FRAC
    feedR = C.TAPE_OUT_MM - feedL
    total = S0 + span + feedR + 20.0
    N = int(total / SEG) + 1
    sig = np.arange(N) * SEG

    def exits(t):
        f = C.spring_feed(t)
        w = C.wind_progress(t)
        sl = S0 - feedL * f
        sr = S0 + span + feedR * f - C.TAPE_OUT_MM * w
        sr = max(sr, sl + span)
        return sl, sr

    def pinned_pos(t):
        sl, sr = exits(t)
        pos = np.zeros((N, 3))
        mL = sig <= sl
        mR = sig >= sr
        pos[mL] = exL + inL * np.minimum(sl - sig[mL], 6.0)[:, None]
        pos[mR] = exR + inR * np.minimum(sig[mR] - sr, 6.0)[:, None]
        return mL, mR, pos

    sLf, sRf = S0 - feedL, S0 + span + feedR
    pile = (sig >= sLf - 1e-6) & (sig <= sRf + 1e-6)
    tgt = np.zeros((N, 3))
    tax = np.tile([1.0, 0, 0], (N, 1))
    tp, ta = design_pile(sRf - sLf, rng, int(pile.sum()))
    tgt[pile], tax[pile] = tp, ta
    # the pile is designed with gravity in mind; pre-compensate the spring sag
    tgt[:, 2] += GRAV / K_ATT

    # rest curl and twist (per node / per segment)
    kap = CURL_SIGN * KAPPA0 * np.clip(1.0 + 0.45 * smooth_noise(rng, N, 60.0), 0.25, 1.9)
    tau = 0.022 * smooth_noise(rng, N - 1, 120.0)
    # release orientation: width mostly across X (the face shows to the camera),
    # with a random roll so some stretches come out twisted
    roll = 0.4 * smooth_noise(rng, N - 1, 40.0)
    kick = smooth_noise(rng, N, 25.0)
    kick2 = smooth_noise(rng, N, 18.0)

    # initial state: taut span between the exits
    mL, mR, pp = pinned_pos(0.0)
    x = pp.copy()
    free = ~(mL | mR)
    sl, sr = exits(0.0)
    fr = (sig[free] - sl) / span
    x[free] = exL + (exR - exL) * fr[:, None]
    xp = x.copy()
    tseg = normalize(x[1:] - x[:-1])
    yax = np.array([0.0, 1.0, 0.0])
    d = normalize(yax - tseg * np.sum(tseg * yax, -1, keepdims=True))

    door = C.door_geom()
    kl, kt = C.uv_to_xz(C.KEYS_UV[0], C.KEYS_UV[1])
    kr, kb = C.uv_to_xz(C.KEYS_UV[2], C.KEYS_UV[3])
    cl, ct = C.uv_to_xz(C.CASSETTE_UV[0], C.CASSETTE_UV[1])
    cr, cb = C.uv_to_xz(C.CASSETTE_UV[2], C.CASSETTE_UV[3])

    dt = 1.0 / (C.FPS * SUB)
    F = C.N_FRAMES
    P = np.zeros((F, N, 3), np.float32)
    D = np.zeros((F, N, 3), np.float32)
    was_pinned = (mL | mR).copy()
    inv = np.ones(N)

    def node_dirs(d):
        nd = np.zeros((N, 3))
        nd[1:-1] = d[:-1] + d[1:]
        nd[0] = d[0]
        nd[-1] = d[-1]
        return normalize(nd)

    for f in range(F):
        for s in range(SUB):
            t = (f + s / SUB) / C.FPS
            t1 = t + dt
            mL, mR, pp = pinned_pos(t1)
            _, _, pp0 = pinned_pos(t)
            pin = mL | mR
            newly = was_pinned & ~pin
            # verlet integrate
            damp = 2.6 if t < 1.3 else (2.6 + 8.0 * min(1.0, (t - 1.5) / 0.6) if t < 4.9 else 5.0)
            v = (x - xp) * math.exp(-damp * dt)
            acc = np.zeros((N, 3))
            acc[:, 2] -= GRAV
            # springy pull toward the designed mess (underdamped: overshoot + jiggle)
            sl_t, sr_t = exits(t)
            if t < C.T_WIND0:
                watt = np.ones(N)
            else:
                # tape near the reeling exit is free to be dragged; the rest of the
                # pile keeps its shape (friction) until the pull reaches it
                q = np.clip((sr_t - sig - 30.0) / 210.0, 0.0, 1.0)
                watt = 0.5 * q * q * (3 - 2 * q)
            acc += (K_ATT * watt)[:, None] * (tgt - x) * pile[:, None]
            # faint draught so the resting mess is alive
            if 1.8 < t < 4.9:
                ph = sig * 0.02
                acc[:, 0] += 350.0 * math.sin(2.1 * t) * np.sin(ph + 1.3 * t)
                acc[:, 1] += 450.0 * math.sin(1.7 * t + 0.5) * np.cos(ph * 0.7 - t)
            xn = x + v + acc * dt * dt
            # released particles: shot out along the exit direction with a springy kick
            if newly.any():
                idx = np.nonzero(newly)[0]
                for i in idx:
                    out = outL if sig[i] < S0 else outR
                    side = np.cross(out, [0, 0, 1.0])
                    side /= np.linalg.norm(side)
                    up = np.cross(side, out)
                    speed = 1100.0 + 300.0 * kick[i]
                    aim = normalize(tgt[i] - pp[i]) if pile[i] else out
                    vel = (aim * 0.75 + out * 0.25) * speed + side * 160.0 * kick2[i] + up * 200.0 * kick[(i * 7) % N]
                    xn[i] = pp[i] + vel * dt
                    x[i] = pp[i]
            xn[pin] = pp[pin]
            x[pin] = pp0[pin]
            w = np.where(pin, 0.0, 1.0)
            near_pin = np.zeros(N, bool)
            pi = np.nonzero(pin)[0]
            if len(pi):
                near = np.abs(np.arange(N)[:, None] - pi[None, :]).min(1)
                near_pin = near <= 5
            vis, ptip, pax, _ = C.pencil_state(t1)
            for it in range(ITERS):
                # --- distance, two colour sets (Gauss-Seidel-ish, vectorised)
                for par in (0, 1):
                    i = np.arange(par, N - 1, 2)
                    a, b = xn[i], xn[i + 1]
                    dv = b - a
                    ln = np.linalg.norm(dv, axis=1, keepdims=True)
                    wa, wb = w[i][:, None], w[i + 1][:, None]
                    ws = np.maximum(wa + wb, 1e-9)
                    corr = (ln - SEG) / np.maximum(ln, 1e-9) * dv / ws
                    xn[i] += wa * corr
                    xn[i + 1] -= wb * corr
                # --- bending toward rest curl (three colour sets)
                tseg = normalize(xn[1:] - xn[:-1])
                nseg = np.cross(tseg, d)
                nn = node_dirs(nseg)
                for sk, par, stiff in BEND_SCHED:
                    i = np.arange(sk + par, N - sk, 3 * sk)
                    a_arc = sk * SEG
                    R = 1.0 / np.abs(kap[i])
                    mag = 2 * R * (1 - np.cos(a_arc / R)) * np.sign(kap[i])
                    T = mag[:, None] * nn[i]
                    Cv = xn[i - sk] + xn[i + sk] - 2 * xn[i] - T
                    wsum = w[i - sk] + 4 * w[i] + w[i + sk]
                    lam = (-Cv / np.maximum(wsum, 1e-9)[:, None]) * stiff
                    xn[i - sk] += lam * w[i - sk][:, None]
                    xn[i] -= 2 * lam * w[i][:, None]
                    xn[i + sk] += lam * w[i + sk][:, None]
                # --- collisions
                fm = w > 0
                hit = np.zeros(N, bool)
                # faceplate / shell face
                incas = (xn[:, 0] > cl) & (xn[:, 0] < cr) & (xn[:, 2] > cb) & (xn[:, 2] < ct)
                wall = np.where(incas, C.CASSETTE_FACE_Y - R_COL, -R_COL)
                m = fm & ~near_pin & (xn[:, 1] > wall)
                xn[m, 1] = wall[m]
                hit |= m
                # door shelf
                rel = xn - door["hinge"]
                sa = rel @ door["along"]
                hn = rel @ door["normal"]
                ind = (fm & (xn[:, 0] > door["xl"]) & (xn[:, 0] < door["xr"]) & (sa > 0)
                       & (sa < door["length"] + R_COL) & (hn < R_COL) & (hn > -C.DOOR_THICK - R_COL))
                if ind.any():
                    pen_top = R_COL - hn
                    pen_bot = hn + C.DOOR_THICK + R_COL
                    pen_edge = door["length"] + R_COL - sa
                    best = np.argmin(np.stack([pen_top, pen_bot, pen_edge]), 0)
                    for k, (vec, pen) in enumerate(((door["normal"], pen_top), (-door["normal"], pen_bot),
                                                    (door["along"], pen_edge))):
                        mk = ind & (best == k)
                        xn[mk] += vec * pen[mk][:, None]
                    hit |= ind
                # key row (a box standing proud of the faceplate)
                ink = (fm & (xn[:, 0] > kl) & (xn[:, 0] < kr) & (xn[:, 2] < kt + R_COL) & (xn[:, 2] > kb - R_COL)
                       & (xn[:, 1] > -C.KEYS_PROTRUDE - R_COL))
                if ink.any():
                    pf = xn[:, 1] + C.KEYS_PROTRUDE + R_COL
                    pt = kt + R_COL - xn[:, 2]
                    pb = xn[:, 2] - (kb - R_COL)
                    best = np.argmin(np.stack([pf, pt, pb]), 0)
                    mk = ink & (best == 0)
                    xn[mk, 1] = -C.KEYS_PROTRUDE - R_COL
                    mk = ink & (best == 1)
                    xn[mk, 2] = kt + R_COL
                    mk = ink & (best == 2)
                    xn[mk, 2] = kb - R_COL
                    hit |= ink
                # pencil body (capsule)
                if vis:
                    a0 = ptip + pax * 8.0
                    rel = xn - a0
                    sp = np.clip(rel @ pax, 0.0, C.PEN_LEN - 8.0)
                    cp = a0 + sp[:, None] * pax
                    dd = xn - cp
                    dl = np.linalg.norm(dd, axis=1)
                    rr = C.PEN_RADIUS + 0.6 + R_COL
                    mp = fm & (dl < rr)
                    if mp.any():
                        xn[mp] = cp[mp] + dd[mp] / np.maximum(dl[mp], 1e-6)[:, None] * rr
                # self collision
                if it in (2, 6, 9):
                    tree = cKDTree(xn)
                    pairs = tree.query_pairs(2 * R_SELF, output_type="ndarray")
                    if len(pairs):
                        pairs = pairs[np.abs(pairs[:, 0] - pairs[:, 1]) > 3]
                    if len(pairs):
                        a, b = pairs[:, 0], pairs[:, 1]
                        dv = xn[b] - xn[a]
                        ln = np.linalg.norm(dv, axis=1)
                        pen = (2 * R_SELF - ln) / np.maximum(ln, 1e-6)
                        wa, wb = w[a], w[b]
                        ws = np.maximum(wa + wb, 1e-9)
                        corr = dv * (pen / ws)[:, None] * 0.5
                        np.add.at(xn, a, -corr * wa[:, None])
                        np.add.at(xn, b, corr * wb[:, None])
                # friction for contacts
                if it == ITERS - 1 and hit.any():
                    vv = xn[hit] - x[hit]
                    xn[hit] = x[hit] + vv * 0.93
            # --- directors: transport along the motion, then ribbon + twist rules
            t_old = normalize(x[1:] - x[:-1])
            t_new = normalize(xn[1:] - xn[:-1])
            d = transport(d, t_old, t_new)
            d = normalize(d - t_new * np.sum(d * t_new, -1, keepdims=True))
            # pinned / just-released segments take the release orientation
            segpin = pin[:-1] | pin[1:] | newly[:-1] | newly[1:]
            if segpin.any():
                j = np.nonzero(segpin)[0]
                ref = tax[j]
                dref = normalize(ref - t_new[j] * np.sum(ref * t_new[j], -1, keepdims=True))
                d[j] = rotate_about(dref, t_new[j], roll[j])
            # ribbon rule: width axis lies across the bend (sign-free, mod pi)
            kv = np.zeros((N - 1, 3))
            kn = t_new[1:] - t_new[:-1]
            kv[:-1] += kn
            kv[1:] += kn
            kv -= t_new * np.sum(kv * t_new, -1, keepdims=True)
            km = np.linalg.norm(kv, axis=1)
            n = np.cross(t_new, d)
            phi = np.arctan2(np.sum(np.cross(n, kv) * t_new, -1), np.sum(n * kv, -1))
            phi = (phi + math.pi / 2) % math.pi - math.pi / 2
            wgt = km / (km + 0.5 * KAPPA0 * SEG)
            ang = np.where(segpin, 0.0, 0.35 * phi * wgt)
            d = rotate_about(d, t_new, ang)
            # twist relaxation toward the rest twist
            dt_tr = transport(d[:-1], t_new[:-1], t_new[1:])
            tw = np.arctan2(np.sum(np.cross(dt_tr, d[1:]) * t_new[1:], -1), np.sum(dt_tr * d[1:], -1))
            e = (tw - tau[1:] * SEG) * 0.25
            corr = np.zeros(N - 1)
            corr[:-1] += e
            corr[1:] -= e
            corr[segpin] = 0.0
            d = rotate_about(d, t_new, corr)
            d = normalize(d - t_new * np.sum(d * t_new, -1, keepdims=True))

            xp = x
            x = xn.copy()
            was_pinned = pin
        P[f] = x
        D[f] = node_dirs(d)
        if f % 30 == 0:
            sl, sr = exits(f / C.FPS)
            print(f"frame {f}  out {sr - sl:6.1f} mm  free {int((~was_pinned).sum())}", flush=True)

    np.savez_compressed(os.path.join(out_dir, "tape_sim.npz"), P=P, D=D, sig=sig)
    write_strip(out_dir, P, D)


def catmull(P, k):
    """Upsample (F, N, 3) along axis 1 by factor k (Catmull-Rom)."""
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


def write_strip(out_dir, P, D, k=3):
    Pu = catmull(P.astype(np.float64), k)
    Du = catmull(D.astype(np.float64), k)
    T = np.gradient(Pu, axis=1)
    T = normalize(T)
    Du = normalize(Du - T * np.sum(Du * T, -1, keepdims=True))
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
    print("strip verts", M * 2, "frames", F, "->", path)


if __name__ == "__main__":
    main()
