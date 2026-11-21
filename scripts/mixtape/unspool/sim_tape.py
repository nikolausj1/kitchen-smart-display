"""Simulate the knocked-out cassette tape as a 3D ribbon (numpy position-based dynamics).

    python3 scripts/mixtape/unspool/sim_tape.py OUT_DIR [--seed N] [--frames N]

Writes OUT_DIR/tape_sim_raw.npz (per-frame node positions + width directors, mm)
and, through fix_span.write_outputs, tape_sim.npz and tape_strip.pc2 (the render
strip as a point cache for Blender's Mesh Cache modifier).

Round 2 model (limp Type I tape around a solid door):
  - a chain of particles 2.5 mm apart with a width director per segment;
    inextensible, almost no bending stiffness, a weak curl memory (wound tape),
    a ribbon rule (the width turns to lie across any bend), slow twist relaxation,
    and a lie-flat rule (tape resting on a surface turns its face onto it);
  - gravity, air drag, friction; collisions with the faceplate, the shell face and
    the pocket wall below it, the door (a moving slab with a rounded lip, opened
    with the app's own spring, colliding for the whole clip), the key row, the
    pencil and itself;
  - both ends live inside the shell: particles past an exit are pinned on a short
    path into it. Feeding moves the exits along the chain's arc coordinate: fed out
    0.12..0.7 s from both exits, reeled in through the right exit 4.9..8.7 s.
  - the knock: for the burst only (0.12..~1.2 s) each freed particle is pulled by
    an underdamped spring toward a designed resting place (some tape into the
    pocket behind the door, festoons over the door's lip), then the pull fades and
    plain physics takes over, so everything settles limp under gravity.
"""

import math
import os
import sys

import numpy as np
from scipy.spatial import cKDTree

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402

TAPE_W = 3.81
SEG = 2.5
SUB = 20                    # substeps per frame
ITERS = 10
GRAV = 9810.0
R_COL = 0.45                # contact offset from surfaces (tape is paper-thin)
R_SELF = 0.75               # self-collision radius
KAPPA0 = 1.0 / 14.0         # curl memory (1/mm): the radius it was wound at
CURL_STIFF = 0.0            # limp: the curl only shows where nothing pulls on it
BEND_STIFF = 0.05           # tiny smoothing toward the curl (no springy arcs)
K_ATT = (2 * math.pi * 5.5) ** 2   # strong enough that gravity cannot drag the burst around
K_HAUL = (2 * math.pi * 9.0) ** 2   # must beat gravity: tape is hauled up by tension
K_HOLD = (2 * math.pi * 2.6) ** 2  # the resting nest: holds its loops, sways a little
DOOR_T = 1.0                # collider thickness (the app draws ~0.6 mm)
MU = 0.55                   # tangential slip kept per substep on contact (0 = glue)
MU_LIP = 0.025              # tape over the metal lip barely slides once it has settled
S0 = 650.0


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


def door_points(s, n_off, x):
    """A point in door coordinates at full open: s along the door from the hinge,
    n_off off its inner face (+ = into the pocket side), x across."""
    H, up, out, _ = C.door_frame(5.0)
    return H + np.array([x, 0, 0]) + up * s - out * (DOOR_T + n_off)


def lip_point(x, ahead=1.5, below=0.0):
    """Just over the lip at full open: ahead of the lip edge, below = drop under it."""
    H, up, out, (w, h) = C.door_frame(5.0)
    return H + np.array([x, 0, 0]) + up * (h + ahead) - out * (DOOR_T * 0.5) + np.array([0, 0, -below])


def pile_path():
    """Designed resting mess, left exit -> right exit (x, y, z mm, coil radius)."""
    H, up, out, (w, h) = C.door_frame(5.0)
    exl = C.unproject(*C.EXIT_L_UV, C.EXIT_Y)
    exr = C.unproject(*C.EXIT_R_UV, C.EXIT_Y)

    def pocket(x, s, r=6.0, lift=1.0):
        # resting places in the pocket stay low on the door (no standing loops)
        return (*door_points(min(s, 50.0) * 0.85, lift, x), min(r, 5.0))

    def lip(x, r=0.0):
        return (*lip_point(x), r)

    def hang(x, depth, fwd=4.0, r=2.0):
        depth *= 0.75
        p = lip_point(x)
        return (p[0], p[1] - fwd, p[2] - depth, r)
    pts = [
        (*exl, 0.0),
        (exl[0] - 3, exl[1] - 4, exl[2] - 6, 1.0),
        pocket(-22, 10, 5), pocket(-38, 24, 6), pocket(-48, 48, 4),
        lip(-49), hang(-49, 14, 3), hang(-47, 26, 5, 3), hang(-42, 22, 4), lip(-41),
        pocket(-36, 40, 6), pocket(-20, 20, 7), pocket(-30, 58, 4),
        lip(-28), hang(-27, 22, 4), hang(-24, 42, 7, 4), hang(-19, 36, 6), lip(-17),
        pocket(-12, 44, 6), pocket(-4, 18, 7), pocket(-14, 8, 5), pocket(-6, 60, 4),
        lip(-5), hang(-4, 26, 4), hang(-1, 52, 8, 4), hang(4, 46, 7), lip(6),
        pocket(10, 40, 6), pocket(2, 10, 6), pocket(18, 24, 7), pocket(16, 58, 4),
        lip(17), hang(18, 20, 4), hang(22, 36, 6, 4), hang(27, 30, 5), lip(28),
        pocket(30, 44, 6), pocket(40, 18, 7), pocket(42, 56, 4),
        lip(41), hang(42, 16, 3), hang(45, 28, 5, 3), hang(49, 20, 4), lip(50),
        pocket(44, 36, 6), pocket(28, 16, 6), pocket(16, 8, 5),
        (exr[0] + 3, exr[1] - 4, exr[2] - 6, 1.0),
        (*exr, 0.0),
    ]
    return np.array(pts)


def design_pile(total_len, rng, n_out):
    ctrl = pile_path()
    n = 6000
    B = catmull_path(ctrl[:, :3], n)
    r = np.interp(np.linspace(0, 1, n), np.linspace(0, 1, len(ctrl)), ctrl[:, 3])
    r = r * np.clip(1.0 + 0.25 * smooth_noise(rng, n, 500.0), 0.5, 1.6)
    TB = normalize(np.gradient(B, axis=0))
    N1 = np.zeros_like(B)
    ref = np.array([0.0, 0.0, 1.0])
    N1[0] = normalize(ref - TB[0] * (TB[0] @ ref))
    for k in range(1, n):
        v = transport(N1[k - 1][None], TB[k - 1][None], TB[k][None])[0]
        N1[k] = normalize(v - TB[k] * (TB[k] @ v))
    N2 = np.cross(TB, N1)
    dl = np.linalg.norm(np.diff(B, axis=0), axis=1)
    dl = np.append(dl, dl[-1])
    jit = 1.0 + 0.4 * smooth_noise(rng, n, 700.0)

    def build(c):
        th = np.cumsum(c * jit * dl)
        Pc = B + r[:, None] * (np.cos(th)[:, None] * N1 + np.sin(th)[:, None] * N2)
        L = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(Pc, axis=0), axis=1))])
        return Pc, L
    _, L0 = build(0.0)
    if L0[-1] > total_len:
        print(f"warning: base path {L0[-1]:.0f} mm longer than the tape {total_len:.0f} mm")
    lo, hi = 0.0, 4.0
    for _ in range(50):
        c = 0.5 * (lo + hi)
        _, L = build(c)
        lo, hi = (c, hi) if L[-1] < total_len else (lo, c)
    Pc, L = build(0.5 * (lo + hi))
    ss = np.linspace(0, L[-1], n_out)
    tgt = np.stack([np.interp(ss, L, Pc[:, k]) for k in range(3)], 1)
    return tgt


class Colliders:
    def __init__(self):
        x, y, w, h = C.DOOR_UV
        self.dxl, _ = C.uv_to_xz(x, 0)
        self.dxr, _ = C.uv_to_xz(x + w, 0)
        _, self.zh = C.uv_to_xz(0, C.DOOR_HINGE_V)
        self.cl, self.ct = C.uv_to_xz(C.CASSETTE_UV[0], C.CASSETTE_UV[1])
        self.cr, self.cb = C.uv_to_xz(C.CASSETTE_UV[2], C.CASSETTE_UV[3])
        self.kl, self.kt = C.uv_to_xz(C.KEYS_UV[0], C.KEYS_UV[1])
        self.kr, self.kb = C.uv_to_xz(C.KEYS_UV[2], C.KEYS_UV[3])

    def apply(self, xn, fm, skip, t, normal, hit, side=None, grip=None):
        r = R_COL
        # back wall: the shell face, and below it down to the hinge the pocket wall
        inwell = (xn[:, 0] > self.dxl) & (xn[:, 0] < self.dxr) & (xn[:, 2] > self.zh) & (xn[:, 2] < self.ct)
        wall = np.where(inwell, C.CASSETTE_FACE_Y - r, -r)
        m = fm & ~skip & (xn[:, 1] > wall)
        xn[m, 1] = wall[m]
        normal[m] = (0, -1, 0)
        hit |= m
        # pocket floor and sides: behind the door the well is closed at the hinge
        # line and between the well's side walls
        H, up, out, (w, h) = C.door_frame(t)
        nn0 = (xn - H) @ out
        behind = fm & ~skip & (nn0 < -DOOR_T * 0.5) & (xn[:, 1] > -h)
        flo = behind & (xn[:, 2] < self.zh + r) & (np.abs(xn[:, 0] - H[0]) < w / 2)
        xn[flo, 2] = self.zh + r
        normal[flo] = (0, 0, 1)
        hit |= flo
        sidel = behind & (xn[:, 0] < self.dxl + r) & (xn[:, 0] > self.dxl - 3)
        sider = behind & (xn[:, 0] > self.dxr - r) & (xn[:, 0] < self.dxr + 3)
        xn[sidel, 0] = self.dxl + r
        xn[sider, 0] = self.dxr - r
        # door slab with a rounded lip
        rel = xn - H
        sx = rel[:, 0]
        sa = rel @ up
        nn = rel @ out                      # 0 = outer face, -DOOR_T = inner face
        inx = fm & (np.abs(sx) < w / 2 + r)
        # The door is a solid: every particle remembers which side of it it is on
        # (pside: -1 behind = pocket side, +1 in front). Over the door's face it is
        # always put back on its own side; it may only change sides beyond the lip
        # or past the door's side edges. (A plain nearest-face push let tape be
        # shoved through the 1 mm slab, the round-1 bug.)
        if side is not None:
            inrect = inx & (sa > -6.0) & (sa < h)
            back = inrect & (side < 0) & (nn > -DOOR_T - r)
            fwd = inrect & (side > 0) & (nn < r)
            xn[back] -= out * (nn[back] + DOOR_T + r)[:, None]
            xn[fwd] += out * (r - nn[fwd])[:, None]
            normal[back] = -out
            normal[fwd] = out
            hit |= back | fwd
            rel = xn - H
            sa = rel @ up
            nn = rel @ out
            free_side = fm & ((sa >= h) | (np.abs(rel[:, 0]) > w / 2 + r))   # sealed at the hinge
            side[free_side] = np.where(nn[free_side] + DOOR_T / 2 > 0, 1.0, -1.0)
            # a segment whose ends are on opposite sides is wrapped over the lip:
            # its higher end may not slide below the lip edge
            st = (side[:-1] != side[1:]) & (np.abs(rel[:-1, 0]) < w / 2) & (np.abs(rel[1:, 0]) < w / 2)
            top = np.maximum(sa[:-1], sa[1:])
            st &= top < h + 0.3
            if st.any():
                j = np.nonzero(st)[0]
                lift = (h + 0.3 - top[j])[:, None] * up[None]
                for k in (j, j + 1):
                    xn[k] += lift * fm[k][:, None]
                hit[j] = True
                hit[j + 1] = True
                if grip is not None:
                    grip[j] = True
                    grip[j + 1] = True
                rel = xn - H
                sa = rel @ up
                nn = rel @ out
        # lip: a cylinder along the top edge, radius DOOR_T/2 + r
        rel = xn - H
        sa = rel @ up
        nn = rel @ out
        lr = DOOR_T / 2 + r
        ds = sa - h
        dn = nn + DOOR_T / 2
        dist = np.hypot(ds, dn)
        lipm = inx & (sa >= h - 0.01) & (dist < lr)
        if lipm.any():
            k = (lr / np.maximum(dist[lipm], 1e-6) - 1.0)
            push = (up[None] * ds[lipm][:, None] + out[None] * dn[lipm][:, None]) * k[:, None]
            xn[lipm] += push
            normal[lipm] = normalize(up[None] * ds[lipm][:, None] + out[None] * dn[lipm][:, None])
            hit |= lipm
            if grip is not None:
                grip |= lipm
        # key row: a box standing proud of the faceplate
        ink = (fm & (xn[:, 0] > self.kl) & (xn[:, 0] < self.kr) & (xn[:, 2] < self.kt + r)
               & (xn[:, 2] > self.kb - r) & (xn[:, 1] > -C.KEYS_PROTRUDE - r))
        if ink.any():
            pf = xn[:, 1] + C.KEYS_PROTRUDE + r
            pt = self.kt + r - xn[:, 2]
            pb = xn[:, 2] - (self.kb - r)
            best = np.argmin(np.stack([pf, pt, pb]), 0)
            mk = ink & (best == 0)
            xn[mk, 1] = -C.KEYS_PROTRUDE - r
            normal[mk] = (0, -1, 0)
            mk = ink & (best == 1)
            xn[mk, 2] = self.kt + r
            normal[mk] = (0, 0, 1)
            mk = ink & (best == 2)
            xn[mk, 2] = self.kb - r
            normal[mk] = (0, 0, -1)
            hit |= ink


def main():
    out_dir = sys.argv[1]
    seed = int(sys.argv[sys.argv.index("--seed") + 1]) if "--seed" in sys.argv else 11
    F = int(sys.argv[sys.argv.index("--frames") + 1]) if "--frames" in sys.argv else C.N_FRAMES
    rng = np.random.default_rng(seed)
    os.makedirs(out_dir, exist_ok=True)

    exL = C.unproject(*C.EXIT_L_UV, C.EXIT_Y)
    exR = C.unproject(*C.EXIT_R_UV, C.EXIT_Y)
    span = np.linalg.norm(exR - exL)
    din = normalize(np.array(C.EXIT_IN))

    feedL = C.TAPE_OUT_MM * C.FEED_LEFT_FRAC
    feedR = C.TAPE_OUT_MM - feedL
    total = S0 + span + feedR + 30.0
    N = int(total / SEG) + 1
    sig = np.arange(N) * SEG

    reel = {"sr": None}               # the right exit's actual arc position (may stall)

    def exits(t):
        f = C.spring_feed(t)
        w = C.wind_progress(t)
        sl = S0 - feedL * f
        sr = S0 + span + feedR * f - C.TAPE_OUT_MM * w
        sr = max(sr, sl + span)
        if reel["sr"] is not None and t >= C.T_WIND0:
            sr = max(sr, reel["sr"])
        return sl, sr

    def reel_limit(t):
        # The reel cannot pull tape through the door: it takes in tape only up to
        # the last bit still out in front (plus a lead over the lip). If a loop has
        # not climbed over yet, the take-up waits for it (tape slips on the hub)
        # and catches up afterwards, at most 1.6x the nominal rate.
        sl, sr_nom = exits_nominal(t)
        prev = reel["sr"] if reel["sr"] is not None else sr_nom
        Ht, upt, outt, (wt, ht) = C.door_frame(t)
        below_lip = ((x - Ht) @ upt) < ht - 1.0
        # only tape clearly out in front holds the reel up (tape lying on top of
        # the lip is already on its way in)
        fr = (side > 0) & (((x - Ht) @ outt) > 0.3) & (sig < prev) & (sig > sl)
        lim = sig[fr].max() + 45.0 if fr.any() else -1e9
        rate = (exits_nominal(t)[1] - exits_nominal(t - 1.0 / C.FPS)[1])
        target = max(sr_nom, lim)
        reel["sr"] = min(prev, max(target, prev + 1.6 * min(rate, 0.0))) if t >= C.T_WIND0 else None

    def exits_nominal(t):
        f = C.spring_feed(t)
        w = C.wind_progress(t)
        sl = S0 - feedL * f
        sr = S0 + span + feedR * f - C.TAPE_OUT_MM * w
        return sl, max(sr, sl + span)

    def pinned_pos(t):
        sl, sr = exits(t)
        pos = np.zeros((N, 3))
        mL = sig <= sl
        mR = sig >= sr
        pos[mL] = exL + din * np.minimum(sl - sig[mL], 8.0)[:, None]
        pos[mR] = exR + din * np.minimum(sig[mR] - sr, 8.0)[:, None]
        return mL, mR, pos

    sLf, sRf = S0 - feedL, S0 + span + feedR
    pile = (sig >= sLf - 1e-6) & (sig <= sRf + 1e-6)
    tgt = np.zeros((N, 3))
    import pile_design
    Pd, Ld = pile_design.build()
    if abs(Ld - (sRf - sLf)) > 8.0:
        print(f"warning: design {Ld:.0f} mm vs tape out {sRf - sLf:.0f} mm")
    n_p = int(pile.sum())
    Lc = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(Pd, axis=0), axis=1))])
    ss = np.linspace(0, Lc[-1], n_p)
    tgt[pile] = np.stack([np.interp(ss, Lc, Pd[:, k]) for k in range(3)], 1)
    t_rel = np.full(N, 1e9)          # time each particle left the shell
    # tape whose resting place is out in front of the door is first sent over the
    # lip (an apex just beyond it), and only then on to its place
    Hf, upf, outf, (wf, hf) = C.door_frame(5.0)
    over = pile & (((tgt - Hf) @ outf) > 0)
    passed = np.zeros(N, bool)

    kap = KAPPA0 * np.clip(1.0 + 0.5 * smooth_noise(rng, N, 50.0), 0.3, 2.0)
    kap *= np.where(smooth_noise(rng, N, 160.0) > 0.9, -1.0, 1.0)   # the odd reversed curl
    tau = 0.006 * smooth_noise(rng, N - 1, 200.0)
    kick = smooth_noise(rng, N, 25.0)
    kick2 = smooth_noise(rng, N, 18.0)

    mL, mR, pp = pinned_pos(0.0)
    x = pp.copy()
    free = ~(mL | mR)
    sl, sr = exits(0.0)
    x[free] = exL + (exR - exL) * ((sig[free] - sl) / span)[:, None] + din * 3.0
    xp = x.copy()
    tseg = normalize(x[1:] - x[:-1])
    yax = np.array([0.0, 1.0, 0.0])
    d = normalize(yax - tseg * np.sum(tseg * yax, -1, keepdims=True))

    col = Colliders()
    dt = 1.0 / (C.FPS * SUB)
    P = np.zeros((F, N, 3), np.float32)
    D = np.zeros((F, N, 3), np.float32)
    was_pinned = (mL | mR).copy()
    normal = np.zeros((N, 3))
    side = -np.ones(N)               # every bit of tape starts behind the door
    hit_prev = np.zeros(N, bool)

    def node_dirs(d):
        nd = np.zeros((N, 3))
        nd[1:-1] = d[:-1] + d[1:]
        nd[0] = d[0]
        nd[-1] = d[-1]
        return normalize(nd)

    SR = np.zeros(F)
    SQ = np.zeros(F)
    # ---- ordered pull (round 3) -----------------------------------------
    # From 4.9 s the reel takes tape in at the right exit at the hub's rate.
    # A taut lead strand runs from the right exit (over the lip when the next
    # tape is in front of the door) to the release point sq on the chain; tape
    # beyond sq has not been reached and stays exactly where it rests. sq walks
    # along the chain so the free length is 1.02 x the strand's path.
    wind = {"sq": None, "rest": None}
    exR_ = exR.copy()

    def strand_path(i, Hw, upw, outw, ww, hw):
        q = wind["rest"][i]
        if ((q - Hw) @ outw) > -DOOR_T / 2:          # in front of the door: over the lip
            lx = np.clip(q[0], Hw[0] - ww / 2 + 2, Hw[0] + ww / 2 - 2)
            lp = Hw + np.array([lx - Hw[0], 0, 0]) + upw * (hw + 0.6) - outw * 0.5
            return np.linalg.norm(lp - exR_) + np.linalg.norm(q - lp)
        return np.linalg.norm(q - exR_)

    def update_release(t):
        sl_, sr_ = exits(t)
        if wind["sq"] is None:
            wind["sq"] = sr_
        Hw, upw, outw, (ww, hw) = C.door_frame(t)
        i = int(np.searchsorted(sig, wind["sq"], side="right")) - 1
        i = min(i, N - 1)
        while i > 0 and sig[i] > sl_:
            if sr_ - sig[i] >= 1.02 * strand_path(i, Hw, upw, outw, ww, hw):
                break
            i -= 1
        wind["sq"] = min(wind["sq"], float(sig[i]))
        return wind["sq"]

    was_exit = (mL | mR).copy()
    for f in range(F):
        # the state at t = f / FPS (frame f shows this instant)
        P[f] = x
        D[f] = node_dirs(d)
        SR[f] = exits(f / C.FPS)[1]
        SQ[f] = wind["sq"] if wind["sq"] is not None else SR[f]
        for s in range(SUB):
            t = (f + s / SUB) / C.FPS
            t1 = t + dt
            mL, mR, pp = pinned_pos(t1)
            _, _, pp0 = pinned_pos(t)
            exitpin = mL | mR
            newly = was_exit & ~exitpin
            was_exit = exitpin
            t_rel[newly] = t
            held = np.zeros(N, bool)
            if t1 >= C.T_WIND0:
                if wind["rest"] is None:
                    wind["rest"] = x.copy()
                sq = update_release(t1)
                held = (sig < sq) & ~exitpin & pile
                pp[held] = wind["rest"][held]
                pp0[held] = wind["rest"][held]
            pin = exitpin | held
            # drag: tape is light, air matters; a little more once settled
            damp = 3.0 if t < 1.0 else (3.0 + 9.0 * min(1.0, (t - 1.0) / 0.8))
            v = (x - xp) * math.exp(-damp * dt)
            acc = np.zeros((N, 3))
            acc[:, 2] -= GRAV
            # The designed nest: during the burst a strong spring pulls each freed
            # particle to its place (over the lip via an apex first); afterwards a
            # soft spring holds the nest's loops (tape is light enough that a pile
            # of loops keeps its volume), with gravity cancelled where it holds, so
            # the loops keep their shape and only sway. In the wind-in the tape near
            # the reeling exit is let go and dragged in limp, loop after loop.
            age = t - t_rel
            on = np.clip((age - 0.06) / 0.22, 0, 1) ** 2      # each strand flies free out of its exit first
            kb = np.clip((1.3 - t) / 0.4, 0, 1)
            K = K_ATT * kb + K_HOLD * (1 - kb)
            sl_t, sr_t = exits(t)
            rel_w = np.ones(N) if t < C.T_WIND0 else np.zeros(N)
            watt = on * rel_w * pile
            if t < 1.6:
                Ht, upt, outt, (wt, ht) = C.door_frame(t)
                rel = x - Ht
                passed |= over & (rel @ upt > ht - 0.5) & (rel @ outt > -DOOR_T)
                apex = Ht + np.outer(tgt[:, 0] - Ht[0], [1.0, 0, 0]) + upt * (ht + 7.0) \
                    - outt * 2.0 + np.array([0, 0, 3.0])
                goal = np.where((over & ~passed)[:, None], apex, tgt)
            else:
                goal = tgt
            acc += (K * watt)[:, None] * (goal - x)
            # cancel gravity where the nest is held (after the burst's fall)
            # (from the start: otherwise the burst sags the hanging loops far below
            # their rest and they visibly climb back up while settling)
            acc[:, 2] += GRAV * watt * np.clip(age / 0.25, 0, 1)
            # reached tape is under tension: gravity barely bends it (no drop-away)
            if t >= C.T_WIND0 and wind["sq"] is not None:
                acc[(sig >= wind["sq"]) & pile, 2] += GRAV * 0.85
            # hold: the hanging loops sway a little after landing (period ~1 s,
            # a few mm at the bottoms, dying out by ~4 s)
            if 1.2 < t < C.T_WIND0:
                Hs, ups, outs, (ws_, hs_) = C.door_frame(t)
                lipz = (Hs + ups * hs_)[2]
                dep = np.clip((lipz - x[:, 2]) / 40.0, 0, 1) * (side > 0)
                env = min(1.0, (t - 1.2) / 0.4) * math.exp(-max(0.0, t - 1.6) / 0.8)
                ph = 2 * math.pi * (t - 1.2) + sig * 0.004
                acc[:, 0] += 1100.0 * env * dep * np.sin(ph)
                acc[:, 1] += 500.0 * env * dep * np.cos(ph * 0.9 + 0.7)
            xn = x + v + acc * dt * dt
            if newly.any():
                idx = np.nonzero(newly)[0]
                for i in idx:
                    goal_i = tgt[i]
                    if over[i]:
                        Ht, upt, outt, (wt, ht) = C.door_frame(t)
                        goal_i = Ht + np.array([tgt[i, 0] - Ht[0], 0, 0]) + upt * (ht + 7.0) + np.array([0, 0, 3.0])
                    lat = np.array([1.0, 0, 0])
                    # the knock's kick is forward speed (toward the camera, out over
                    # the lip), not height
                    aim = normalize(np.array([0.0, -1.0, 0.22]) + 0.3 * lat * (1.0 if sig[i] > S0 else -1.0))
                    speed = 1250.0 + 250.0 * kick[i]
                    lat = np.array([1.0, 0, 0])
                    vel = aim * speed + lat * 120.0 * kick2[i]
                    xn[i] = pp[i] + vel * dt
                    x[i] = pp[i]
            xn[pin] = pp[pin]
            x[pin] = pp0[pin]
            w = np.where(pin, 0.0, 1.0)
            pi = np.nonzero(pin)[0]
            near = np.abs(np.arange(N)[:, None] - pi[None, :]).min(1) if len(pi) else np.full(N, 99)
            skip = near <= 3
            vis, ptip, pax, _ = C.pencil_state(t1)
            normal[:] = 0
            hit = np.zeros(N, bool)
            grip = np.zeros(N, bool)

            for it in range(ITERS):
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
                # curl memory + a whisper of bending (limp tape); stiffer right at
                # the exits so the tape leaves the shell in a smooth curve, no kink
                tseg = normalize(xn[1:] - xn[:-1])
                nseg = np.cross(tseg, d)
                nnode = node_dirs(nseg)
                stiff = CURL_STIFF + 0.5 * np.clip((8 - near) / 6.0, 0, 1)
                for par in (0, 1, 2):
                    i = np.arange(1 + par, N - 1, 3)
                    T = (SEG * SEG) * kap[i][:, None] * nnode[i] * (1 - np.clip((8 - near[i]) / 6.0, 0, 1))[:, None]
                    Cv = xn[i - 1] + xn[i + 1] - 2 * xn[i] - T
                    wsum = w[i - 1] + 4 * w[i] + w[i + 1]
                    lam = (-Cv / np.maximum(wsum, 1e-9)[:, None]) * (stiff[i] + BEND_STIFF)[:, None]
                    xn[i - 1] += lam * w[i - 1][:, None]
                    xn[i] -= 2 * lam * w[i][:, None]
                    xn[i + 1] += lam * w[i + 1][:, None]
                if it in (3, 7, 9):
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
                        hit[a] = True
                        hit[b] = True
                fm = w > 0
                # wind-in: long-range tethers. Each reached bit of tape can be no
                # further from the right exit, measured along the strand's path
                # (over the lip if it is in front of the door), than the length of
                # tape between it and the exit: the strand is never stretched and
                # follows the reel at once instead of lagging.
                if t1 >= C.T_WIND0 and wind["sq"] is not None:
                    _, srw = exits(t1)
                    fr_ = fm & (sig >= wind["sq"]) & (sig < srw)
                    if fr_.any():
                        Hw, upw, outw, (ww, hw) = C.door_frame(t1)
                        idx_ = np.nonzero(fr_)[0]
                        p_ = xn[idx_]
                        allow = srw - sig[idx_]
                        frt = (side[idx_] > 0) & (((p_ - Hw) @ upw) < hw)
                        lx = np.clip(p_[:, 0], Hw[0] - ww / 2 + 2, Hw[0] + ww / 2 - 2)
                        lp = Hw[None] + np.outer(lx - Hw[0], [1.0, 0, 0]) + upw[None] * (hw + 0.6) - outw[None] * 0.5
                        d0 = np.linalg.norm(lp - exR[None], axis=1)
                        dl = np.linalg.norm(p_ - lp, axis=1)
                        de = np.linalg.norm(p_ - exR[None], axis=1)
                        # in front: via the lip point
                        m1 = frt & (d0 + dl > allow)
                        rem = np.maximum(allow - d0, 0.0)
                        p_[m1] = lp[m1] + (p_[m1] - lp[m1]) * (rem[m1] / np.maximum(dl[m1], 1e-6))[:, None]
                        # behind (or above the lip): straight to the exit
                        m2 = ~frt & (de > allow)
                        p_[m2] = exR[None] + (p_[m2] - exR[None]) * (allow[m2] / np.maximum(de[m2], 1e-6))[:, None]
                        xn[idx_] = p_
                col.apply(xn, fm, skip, t1, normal, hit, side, grip)
                # screen-height ceilings: the spill never rises above y 430 px, the
                # wind-in never above 470 px (tape is limp; the kick is forward)
                if t1 < 1.8 or t1 >= C.T_WIND0:
                    vmin = 430.0 / 1080.0 if t1 < 1.8 else 470.0 / 1080.0
                    zc = C.CAM_Z + ((0.5 - vmin) * C.FRAME_H_MM - C.CAM_Z) * (C.CAM_DIST + xn[:, 1]) / C.CAM_DIST
                    over_c = fm & (xn[:, 2] > zc)
                    xn[over_c, 2] = zc[over_c]
                if vis:
                    a0 = ptip + pax * 6.0
                    rel = xn - a0
                    sp = np.clip(rel @ pax, 0.0, C.PEN_LEN - 6.0)
                    cp = a0 + sp[:, None] * pax
                    dd = xn - cp
                    dl = np.linalg.norm(dd, axis=1)
                    rr = C.PEN_RADIUS + 0.5 + R_COL
                    mp = fm & (dl < rr)
                    if mp.any():
                        nrm = dd[mp] / np.maximum(dl[mp], 1e-6)[:, None]
                        xn[mp] = cp[mp] + nrm * rr
                        normal[mp] = nrm
                        hit |= mp
            # friction: contacts keep only part of their slide this substep
            if hit.any():
                vv = xn[hit] - x[hit]
                nrm = normal[hit]
                vn = np.sum(vv * nrm, -1, keepdims=True) * nrm
                # the lip grips resting tape; tape being reeled in slides over it
                pulled = (sig[hit] >= (wind["sq"] or 1e9)) if t >= C.T_WIND0 else np.zeros(int(hit.sum()), bool)
                keep = np.where(grip[hit] & ~pulled, MU_LIP, np.where(pulled, 0.97, MU)) if t >= 0.9 \
                    else np.full(int(hit.sum()), 0.92)
                xn[hit] = x[hit] + vn + (vv - vn) * keep[:, None]
                # friction must not undo a collision: enforce the solids once more
                col.apply(xn, w > 0, skip, t1, np.zeros((N, 3)), np.zeros(N, bool), side, None)
            # --- directors
            t_old = normalize(x[1:] - x[:-1])
            t_new = normalize(xn[1:] - xn[:-1])
            d = transport(d, t_old, t_new)
            d = normalize(d - t_new * np.sum(d * t_new, -1, keepdims=True))
            segpin = pin[:-1] | pin[1:]
            if segpin.any():
                # inside the shell the tape runs with its width across the shell's depth
                j = np.nonzero(segpin)[0]
                dref = normalize(yax - t_new[j] * np.sum(yax * t_new[j], -1, keepdims=True))
                flip = np.sum(dref * d[j], -1) < 0
                dref[flip] *= -1
                d[j] = dref
            # ribbon rule: the width lies across the bend (sign-free)
            kv = np.zeros((N - 1, 3))
            kn = t_new[1:] - t_new[:-1]
            kv[:-1] += kn
            kv[1:] += kn
            kv -= t_new * np.sum(kv * t_new, -1, keepdims=True)
            km = np.linalg.norm(kv, axis=1)
            n = np.cross(t_new, d)
            phi = np.arctan2(np.sum(np.cross(n, kv) * t_new, -1), np.sum(n * kv, -1))
            phi = (phi + math.pi / 2) % math.pi - math.pi / 2
            wgt = km / (km + 0.6 * KAPPA0 * SEG)
            ang = np.where(segpin, 0.0, 0.3 * phi * wgt)
            # lie flat: on a surface, the face turns onto it
            hseg = hit[:-1] | hit[1:]
            if hseg.any():
                nrm = normalize(normal[:-1] + normal[1:])
                nrm -= t_new * np.sum(nrm * t_new, -1, keepdims=True)
                okn = np.linalg.norm(nrm, axis=1) > 0.3
                nrm = normalize(nrm)
                phi2 = np.arctan2(np.sum(np.cross(n, nrm) * t_new, -1), np.sum(n * nrm, -1))
                phi2 = (phi2 + math.pi / 2) % math.pi - math.pi / 2
                m2 = hseg & okn & ~segpin
                ang = np.where(m2, 0.5 * ang + 0.25 * phi2, ang)
            d = rotate_about(d, t_new, ang)
            # twist relaxation toward a slow rest twist
            dt_tr = transport(d[:-1], t_new[:-1], t_new[1:])
            tw = np.arctan2(np.sum(np.cross(dt_tr, d[1:]) * t_new[1:], -1), np.sum(dt_tr * d[1:], -1))
            e = (tw - tau[1:] * SEG) * 0.18
            corr = np.zeros(N - 1)
            corr[:-1] += e
            corr[1:] -= e
            corr[segpin] = 0.0
            d = rotate_about(d, t_new, corr)
            d = normalize(d - t_new * np.sum(d * t_new, -1, keepdims=True))
            xp = x
            x = xn.copy()
            was_pinned = pin
            hit_prev = hit
        if f % 15 == 0:
            sl, sr = exits(f / C.FPS)
            print(f"frame {f}  out {sr - sl:7.1f} mm  free {int((~was_pinned).sum())}", flush=True)

    np.savez_compressed(os.path.join(out_dir, "tape_sim_raw.npz"), P=P, D=D, sig=sig, SR=SR, SQ=SQ)
    late = [f for f in range(F) if f / C.FPS > C.T_WIND_DONE and SR[f] > S0 + span + 1.0]
    print("reel finished late at frames:", late[:5], "..." if len(late) > 5 else "")
    import fix_span
    fix_span.write_outputs(out_dir)


if __name__ == "__main__":
    main()
