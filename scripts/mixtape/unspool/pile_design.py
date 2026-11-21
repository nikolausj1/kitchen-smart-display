"""The hand-designed resting mess (round 2b): one continuous ribbon from the left
exit to the right exit, as a smooth 3D centreline, at the door's full-open pose.

    python3 pile_design.py OUT_DIR      -> design.npz (P: (1, N, 3) at 2.5 mm spacing)
                                           + prints length, min radius, clearances

Art direction (the lead's notes): a loose, airy nest. Big open loops (15-60 mm
radius) flowing into each other in S-curves, no kinks, nothing under ~8 mm radius.
  - base of the nest in the pocket behind the door, in the middle 60% of the
    door width, a little heavier on the left;
  - four loops over the lip at irregular places, each with both legs over the lip,
    hanging as a narrow U with legs that converge or drift: one long (bottom of
    the key row), one about half that, two short ones that flop over and bulge
    forward. Kept left of the pencil, which comes in at the lower right;
  - one loop standing up out of the pocket, leaning back on the cassette, which
    breaks the door's horizontal line;
  - most of the lip stays visible.
The order along the tape decides the burst: the middle of the arc leaves first and
flies furthest, the tape next to the exits leaves last.
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402

DOOR_T = 1.0
TOTAL = C.TAPE_OUT_MM + 27.4     # plus the exit-to-exit span


def frame():
    H, up, out, (w, h) = C.door_frame(5.0)
    return H, up, out, w, h


def D(x, s, n):
    """Door coordinates: x across, s up the door from the hinge, n above its inner face."""
    H, up, out, w, h = frame()
    return H + np.array([x, 0.0, 0.0]) + up * s - out * (DOOR_T + n)


def lip(x, ahead=0.0, n=0.5):
    H, up, out, w, h = frame()
    return H + np.array([x, 0.0, 0.0]) + up * (h + ahead) - out * (DOOR_T * 0.5 + n)


def front(x, dz, fwd):
    """In front of the lip: dz below it, fwd toward the camera."""
    H, up, out, w, h = frame()
    p = H + np.array([x, 0.0, 0.0]) + up * (h + 1.2)
    return p + np.array([0.0, -fwd, -dz])


def pocket_loop(cx, cs, rx, rs, a0, a1, n0, namp, k=10, tilt=2.0, roll=0.0):
    """An arc of a lazy loop in the pocket, angle a0..a1 (deg). The loop's plane is
    tipped up off the door by `tilt` (deg, about the across axis) and rolled by
    `roll` (deg, about the up-the-door axis), so loops stand at all angles: a
    developable tape loop seen from the front is edge-on when its plane faces the
    camera and a foreshortened glossy band when it bends front to back. The
    plane is lifted so the loop stays above the plastic."""
    pts = []
    tl, rl = np.radians(tilt), np.radians(roll)
    for a in np.linspace(np.radians(a0), np.radians(a1), k):
        u, v = rx * np.cos(a), rs * np.sin(a)
        x = u * np.cos(rl)
        s_ = v * np.cos(tl)
        n = v * np.sin(tl) + u * np.sin(rl)
        n += rs * abs(np.sin(tl)) + rx * abs(np.sin(rl))     # keep above the door
        n = n0 + n + namp * (0.5 + 0.5 * np.sin(2.3 * a + 0.7)) * 0.4
        pts.append(D(cx + x, cs + s_, n))
    return pts


def hang(xa, xb, depth, xbot, rbot, fwd_top=2.0, fwd_bot=4.0, k=7):
    """A loop over the lip that hangs as a narrow U. Tape lying over the lip has its
    width across the lip (along x), so its face looks at the camera; for it to bend
    round the bottom of the U without bending in its own plane, the U's bottom turns
    front-to-back: the two legs hang one in front of the other (2 * rbot apart in
    depth), converging in x from their lip positions toward xbot, and the face stays
    toward the camera all the way down (the bottom shows as a glossy rounded band)."""
    pts = [D(xa, 70.0, 1.5), lip(xa, -1.0, 0.9), lip(xa, 1.0, 0.0)]
    pts.append(front(xa, 4.0, fwd_top))
    back_leg, front_leg = fwd_top, fwd_top + 2 * rbot
    for u in np.linspace(0.2, 1.0, k)[:-1]:
        pts.append(front(xa + (xbot - 2.0 - xa) * u ** 1.4, 4.0 + (depth - rbot - 4.0) * u, back_leg + (fwd_bot - fwd_top) * u))
    yc = (back_leg + front_leg) / 2 + (fwd_bot - fwd_top)
    for a in np.linspace(0.0, np.pi, 7):
        pts.append(front(xbot - 2.0 * np.cos(a), depth - rbot + rbot * np.sin(a), yc - rbot * np.cos(a)))
    for u in np.linspace(1.0, 0.2, k)[1:]:
        pts.append(front(xb + (xbot + 2.0 - xb) * u ** 1.4, 4.0 + (depth - rbot - 4.0) * u, front_leg * (0.4 + 0.6 * u) + (fwd_bot - fwd_top) * u))
    pts += [front(xb, 4.0, fwd_top + 1.0), lip(xb, 1.0, 0.0), lip(xb, -1.0, 0.9), D(xb, 70.0, 1.5)]
    return pts


def flop(xa, xb, bulge, drop, k=9):
    """A short loop that just flops over the lip and bulges forward."""
    pts = [D(xa, 70.0, 1.5), lip(xa, -1.0, 0.9), lip(xa, 1.0, 0.0)]
    for a in np.linspace(0.15, np.pi - 0.15, k):
        x = xa + (xb - xa) * (1 - np.cos(a)) / 2
        pts.append(front(x, 3.0 + drop * np.sin(a), 1.5 + bulge * np.sin(a)))
    pts += [lip(xb, 1.0, 0.0), lip(xb, -1.0, 0.9), D(xb, 70.0, 1.5)]
    return pts


def standing(x0, x1, height, lean):
    """A loop rising out of the pocket, leaning back against the cassette face."""
    pts = [D(x0, 22.0, 2.0)]
    base_l, base_r = D(x0 + 2, 26.0, 6.0), D(x1 - 2, 26.0, 6.0)
    top = (base_l + base_r) / 2 + np.array([0.0, lean, height])
    for a in np.linspace(0.25, np.pi - 0.25, 9):
        b = base_l + (base_r - base_l) * (1 - np.cos(a)) / 2
        pts.append(b + (top - (base_l + base_r) / 2) * np.sin(a) ** 0.9)
    pts.append(D(x1, 22.0, 2.0))
    return pts


def control_points():
    exl = C.unproject(*C.EXIT_L_UV, C.EXIT_Y)
    exr = C.unproject(*C.EXIT_R_UV, C.EXIT_Y)
    P = [exl, exl + np.array([-1.0, -3.0, -5.0])]
    # base loop 1, left of centre, lazy and big
    P += [D(-16, 6, 2.0)]
    P += pocket_loop(-22, 30, 34, 26, -90, 200, 1.5, 4.0, 12, tilt=17, roll=8)
    # climb to the far-left short flop
    P += flop(-49, -36, 17.0, 20.0)
    # down into the pocket, a wide S to the half-length hanging loop
    P += pocket_loop(-38, 40, 14, 18, 170, 300, 2.0, 4.0, 6, tilt=9, roll=-25)
    P += hang(-34, -23, 42.0, -29.0, 9.0, fwd_top=2.0, fwd_bot=6.0)
    # the big centre loop of the nest, heavier on the left
    P += pocket_loop(-4, 30, 40, 28, 170, 420, 1.5, 4.0, 16, tilt=13, roll=18)
    # the long loop, legs converging and drifting right
    P += hang(-6, 6, 58.0, 1.0, 10.0, fwd_top=2.5, fwd_bot=9.0)
    # a fifth loop over the lip (tape is limp: nothing stands up over the label)
    P += [D(-12, 40, 3.0)]
    P += hang(-16, -8, 36.0, -11.0, 8.0, fwd_top=2.0, fwd_bot=7.0)
    # a short flop right of centre, still left of the pencil's eraser
    P += pocket_loop(30, 36, 18, 20, 230, 380, 2.0, 4.0, 7, tilt=17, roll=-12)
    P += flop(18, 34, 16.0, 22.0)
    # last base loop, right of centre, then home
    P += pocket_loop(16, 24, 26, 20, 40, 300, 1.5, 4.0, 11, tilt=15, roll=-22)
    P += [D(12, 6, 2.0), exr + np.array([1.0, -3.0, -5.0]), exr]
    P = np.array(P)
    # keep the nest's base in the middle of the door (the hanging loops' lip
    # crossings stay where they are)
    H, up, out, w, h = frame()
    s_ = (P - H) @ up
    inpocket = s_ < h - 9.0
    P[inpocket, 0] = H[0] + (P[inpocket, 0] - H[0]) * 0.82
    return P


def catmull_centripetal(ctrl, per=40):
    P = np.vstack([2 * ctrl[0] - ctrl[1], ctrl, 2 * ctrl[-1] - ctrl[-2]])
    out = []
    for i in range(1, len(P) - 2):
        p0, p1, p2, p3 = P[i - 1], P[i], P[i + 1], P[i + 2]
        t0 = 0.0
        t1 = t0 + max(np.linalg.norm(p1 - p0), 1e-6) ** 0.5
        t2 = t1 + max(np.linalg.norm(p2 - p1), 1e-6) ** 0.5
        t3 = t2 + max(np.linalg.norm(p3 - p2), 1e-6) ** 0.5
        for t in np.linspace(t1, t2, per, endpoint=False):
            a1 = (t1 - t) / (t1 - t0) * p0 + (t - t0) / (t1 - t0) * p1
            a2 = (t2 - t) / (t2 - t1) * p1 + (t - t1) / (t2 - t1) * p2
            a3 = (t3 - t) / (t3 - t2) * p2 + (t - t2) / (t3 - t2) * p3
            b1 = (t2 - t) / (t2 - t0) * a1 + (t - t0) / (t2 - t0) * a2
            b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3
            out.append((t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2)
    out.append(ctrl[-1])
    return np.array(out)


def resample(P, step):
    L = np.concatenate([[0], np.cumsum(np.linalg.norm(np.diff(P, axis=0), axis=1))])
    ss = np.arange(0, L[-1], step)
    return np.stack([np.interp(ss, L, P[:, k]) for k in range(3)], 1), L[-1]


def radius(P):
    a, b, c = P[:-2], P[1:-1], P[2:]
    ab, bc, ca = np.linalg.norm(b - a, axis=1), np.linalg.norm(c - b, axis=1), np.linalg.norm(a - c, axis=1)
    cr = np.linalg.norm(np.cross(b - a, c - a), axis=1)
    return ab * bc * ca / np.maximum(2 * cr, 1e-9)


def near_lip(P, tol=3.5):
    H, up, out, w, h = frame()
    rel = P - H
    return np.abs(rel @ up - h) < tol


def smooth_min_radius(P, rmin=10.0, iters=120):
    """Ease every bend under rmin, except where the tape wraps the door's lip
    (there it really does bend over a 1 mm edge)."""
    P = P.copy()
    lipm = near_lip(P)
    for _ in range(iters):
        r = radius(P)
        bad = np.nonzero((r < rmin) & ~lipm[1:-1])[0] + 1
        if not len(bad):
            break
        for i in bad:
            for j in range(max(1, i - 3), min(len(P) - 2, i + 3) + 1):
                if not lipm[j]:
                    P[j] = 0.5 * P[j] + 0.25 * (P[j - 1] + P[j + 1])
    return P


def clear_right_hub(P, r_hub=24.0, r_path=13.0):
    """No resting tape within r_hub of the right hub centre or r_path of the
    pencil's working axis: points there are moved out radially (then smoothed)."""
    hub = C.unproject(C.HUB_R_UV[0], C.HUB_R_UV[1], C.CASSETTE_FACE_Y)
    ax = C.pencil_axis0()
    P = P.copy()
    for _ in range(3):
        rel = P - hub
        d = np.linalg.norm(rel[:, [0, 2]], axis=1)
        m = (d < r_hub) & (P[:, 1] < 2.0)
        if m.any():
            dirs = rel[m][:, [0, 2]] / np.maximum(d[m], 1e-6)[:, None]
            P[m, 0] = hub[0] + dirs[:, 0] * r_hub
            P[m, 2] = hub[2] + dirs[:, 1] * r_hub
        rel = P - hub
        sp = np.clip(rel @ ax, 0.0, 200.0)
        dd = rel - sp[:, None] * ax
        dl = np.linalg.norm(dd, axis=1)
        m = dl < r_path
        if m.any():
            P[m] += dd[m] / np.maximum(dl[m], 1e-6)[:, None] * (r_path - dl[m])[:, None]
        P = smooth_min_radius(P, 10.0, 20)
    return P


def keep_low(P, v_max=0.44):
    """Limp tape: nothing stands higher on screen than v_max (0.44 = 475 px at
    1080). Points above it are lowered toward the door, then if needed moved
    forward over the lip side."""
    H, up, out, w, h = frame()
    P = P.copy()
    for i in np.nonzero(C.project(P)[:, 1] < v_max)[0]:
        p0 = P[i]
        lo, hi = 0.0, 1.0
        for _ in range(30):
            mid = 0.5 * (lo + hi)
            if C.project(p0 + out * (60.0 * mid))[1] < v_max:
                lo = mid
            else:
                hi = mid
        q = p0 + out * (60.0 * hi)
        n = -((q - H) @ out) - DOOR_T
        if n < 1.0:
            q = q - out * (1.0 - n)
        k = 0
        while C.project(q)[1] < v_max and k < 40:
            q = q + np.array([0.0, -1.0, -0.6])
            k += 1
        P[i] = q
    return P


def build(step=2.5):
    ctrl = control_points()
    dense = catmull_centripetal(ctrl, 30)
    dense, L = resample(dense, 0.5)
    dense = keep_low(dense)
    dense = clear_right_hub(dense, r_hub=26.0)
    dense = keep_low(dense)
    dense = smooth_min_radius(dense, 8.0)
    P, L = resample(dense, 0.5)
    return P, L


def fit_to_length(total=TOTAL, step=2.5):
    """Return the design at `step` spacing, exactly `total` long (stretched by
    scaling the pocket loops' airiness is not attempted: we report and pad)."""
    P, L = build()
    Pn, _ = resample(P, step)
    return Pn, L


def write_static(out, frames=100):
    """A static 'sim' of the design, for look-development renders of the pose."""
    import fix_span as FS
    P, L = build()
    Pn, _ = resample(P, 2.5)
    PP = np.repeat(Pn[None], frames, 0)
    D = FS.ribbon_frame(PP[:1])
    DD = np.repeat(D, frames, 0)
    np.savez(os.path.join(out, "tape_sim.npz"), P=PP.astype(np.float32), D=DD.astype(np.float32),
             sig=np.arange(len(Pn)) * 2.5)
    FS.write_strip(out, PP.astype(np.float32), DD.astype(np.float32))


if __name__ == "__main__":
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    P, L = build()
    r = radius(P)[~near_lip(P)[1:-1]]
    Pn, _ = resample(P, 2.5)
    print(f"length {L:.0f} mm (target {TOTAL:.0f}), min radius off the lip {r.min():.1f} mm, "
          f"5th pct radius {np.percentile(r, 5):.1f} mm, samples {len(Pn)}")
    from scipy.spatial import cKDTree
    tr = cKDTree(Pn)
    pairs = tr.query_pairs(2.0, output_type="ndarray")
    pairs = pairs[np.abs(pairs[:, 0] - pairs[:, 1]) > 6]
    print("self-approaches under 2 mm:", len(pairs))
    H, up, out_n, w, h = frame()
    nn = (Pn - H) @ out_n
    print("in front of the door:", int((nn > 0).sum() * 2.5), "mm; behind:", int((nn <= 0).sum() * 2.5), "mm")
    np.savez(os.path.join(out, "design.npz"), P=Pn[None].astype(np.float32), sig=np.arange(len(Pn)) * 2.5)
    if "--static" in sys.argv:
        write_static(out)
