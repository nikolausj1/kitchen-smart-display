"""Turn the simulated centreline into a real tape strip: two rails relaxed under
strip constraints, per frame, warm-started from the previous frame.

    python3 strip_relax.py SIM_DIR [--iters 60]

Reads SIM_DIR/tape_sim.npz (P: centreline per frame, from fix_span.write_outputs)
and tape_sim_raw.npz (SR: the right exit's arc position per frame). Writes
tape_strip.pc2 / tape_strip_rest.npy / tape_strip_u.npy for render_unspool.py, and
strip_metrics.txt.

Constraints (position-based, Gauss-Seidel in colour sets):
  1. each rail segment keeps its rest length (both rails equally long: no edgewise
     bending is possible),
  2. rung length 3.81 mm,
  3. both diagonals of every cell keep their rest length (no shear),
  4. bending stiffness: rail points i, i+2 pulled toward straight (and i, i+4,
     weaker), so the strip will not hold bends much under ~8 mm and short 3D
     wobble in the centreline is ironed out,
  5. a soft pull of each rung's midpoint to the simulated centreline (soft: the
     strip may leave it by a few mm where the centreline asks for something a
     ribbon cannot do),
  6. the centreline's colliders (door slab and lip, pocket, shell face,
     faceplate, keys), on both rails, with each sample's side of the door taken
     from the centreline.
Tape still inside the shell (past an exit) is pinned with its width along the
view axis, as it runs in the cassette's tape path.
"""
import os
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402
import sim_tape as S  # noqa: E402
import fix_span as FS  # noqa: E402

W = 3.81
SEG = 2.5
DIAG = float(np.hypot(SEG, W))
K_B2, K_B4 = 0.5, 0.25
K_ATT = 0.06


def normalize(v):
    return v / np.maximum(np.linalg.norm(v, axis=-1, keepdims=True), 1e-9)


def dist_constraint(A, B, rest, wa, wb, stiff=1.0):
    d = B - A
    ln = np.linalg.norm(d, axis=-1, keepdims=True)
    ws = np.maximum(wa + wb, 1e-9)[:, None]
    corr = stiff * (ln - rest[:, None] if np.ndim(rest) else ln - rest) / np.maximum(ln, 1e-9) * d / ws
    return wa[:, None] * corr, -wb[:, None] * corr


def apply_pairs(X, i, j, rest, w, stiff=1.0):
    """X (N,3) rail; constrain X[i]-X[j] to rest; colour-split so no index repeats."""
    ca, cb = dist_constraint(X[i], X[j], rest, w[i], w[j], stiff)
    X[i] += ca
    X[j] += cb


def relax(P, SR, iters=60):
    F, N, _ = P.shape
    span = np.linalg.norm(C.unproject(*C.EXIT_R_UV, C.EXIT_Y) - C.unproject(*C.EXIT_L_UV, C.EXIT_Y))
    feedL = C.TAPE_OUT_MM * C.FEED_LEFT_FRAC
    sig = np.arange(N) * SEG
    yax = np.array([0.0, 1.0, 0.0])
    col = S.Colliders()
    L = np.zeros((F, N, 3))
    R = np.zeros((F, N, 3))
    FREE = np.zeros((F, N), bool)
    Lc = P[0] - yax * W / 2
    Rc = P[0] + yax * W / 2
    idx = np.arange(N)
    piv = C.unproject(C.HUB_R_UV[0], C.HUB_R_UV[1], C.CASSETTE_FACE_Y)
    ax0 = C.pencil_axis0()
    hub = C.unproject(C.HUB_R_UV[0], C.HUB_R_UV[1], C.CASSETTE_FACE_Y)
    for f in range(F):
        t = f / C.FPS
        c = P[f]
        sl = S.S0 - feedL * C.spring_feed(t)
        sr = float(SR[f])
        pin = (sig <= sl + 2.0) | (sig >= sr - 2.0)
        w = np.where(pin, 0.0, 1.0)
        # where the centreline moved, carry the rails along (warm start)
        if f > 0:
            dc = c - P[f - 1]
            Lc = Lc + dc
            Rc = Rc + dc
        Lc[pin] = c[pin] - yax * W / 2
        Rc[pin] = c[pin] + yax * W / 2
        H, up, out, (wd, hd) = C.door_frame(t)
        side = np.where(((c - H) @ out) > -S.DOOR_T / 2, 1.0, -1.0)
        for it in range(iters):
            for X in (Lc, Rc):
                for par in (0, 1):
                    i = idx[par:N - 1:2]
                    apply_pairs(X, i, i + 1, SEG, w)
            for par in (0, 1):
                i = idx[par:N - 1:2]
                apply_pairs_cross(Lc, Rc, i, i + 1, DIAG, w)
                apply_pairs_cross(Rc, Lc, i, i + 1, DIAG, w)
            # rungs
            d = Rc - Lc
            ln = np.linalg.norm(d, axis=-1, keepdims=True)
            corr = (ln - W) / np.maximum(ln, 1e-9) * d * 0.5 * w[:, None]
            Lc += corr
            Rc -= corr
            # bending: i, i+2 toward straight (2 * SEG), i, i+4 weaker
            for X in (Lc, Rc):
                for par in range(4):
                    i = idx[par:N - 2:4]
                    apply_pairs(X, i, i + 2, 2 * SEG, w, K_B2)
                for par in range(8):
                    i = idx[par:N - 4:8]
                    apply_pairs(X, i, i + 4, 4 * SEG, w, K_B4)
            # soft pull to the centreline
            m = 0.5 * (Lc + Rc)
            pull = (c - m) * K_ATT * w[:, None]
            Lc += pull
            Rc += pull
            # colliders on both rails
            if it % 3 == 2 or it == iters - 1:
                for X in (Lc, Rc):
                    nrm = np.zeros((N, 3))
                    hit = np.zeros(N, bool)
                    col.apply(X, w > 0, np.zeros(N, bool), t, nrm, hit, side.copy(), None)
        if t > 8.3:
            # follow fix_span's tuck: the last tape goes straight into the shell
            g = min(1.0, (t - 8.3) / 0.25)
            g = g * g * (3 - 2 * g)
            # (offset into the shell so neither edge shows in front of its face)
            Lc = Lc * (1 - g) + (c + yax * 0.6) * g
            Rc = Rc * (1 - g) + (c + yax * (0.6 + W)) * g
        L[f] = Lc
        R[f] = Rc
        FREE[f] = ~pin
        if f % 30 == 0:
            print(f"relaxed frame {f}", flush=True)
    return L, R, FREE


def apply_pairs_cross(A, B, i, j, rest, w):
    """Diagonal A[i] - B[j]."""
    d = B[j] - A[i]
    ln = np.linalg.norm(d, axis=-1, keepdims=True)
    ws = np.maximum(w[i] + w[j], 1e-9)[:, None]
    corr = (ln - rest) / np.maximum(ln, 1e-9) * d / ws
    A[i] += w[i][:, None] * corr
    B[j] -= w[j][:, None] * corr


def metrics(L, R, FREE, frames):
    """Over free (outside-the-shell) tape only."""
    fr = np.array(frames)
    Lf, Rf, Mf = L[fr], R[fr], FREE[fr]
    seg_ok = Mf[:, :-1] & Mf[:, 1:]
    rail = max(np.abs(np.linalg.norm(np.diff(X, axis=1), axis=-1) - SEG)[seg_ok].max() for X in (Lf, Rf))
    rung = np.abs(np.linalg.norm(Rf - Lf, axis=-1) - W)[Mf].max()
    a, b, c_, d = Lf[:, :-1], Rf[:, :-1], Lf[:, 1:], Rf[:, 1:]
    n = normalize(np.cross(b - a, c_ - a))
    warp = np.abs(np.sum((d - a) * n, -1))[seg_ok].max()
    return {"rail_len_err_mm": float(rail), "rung_err_mm": float(rung), "cell_warp_mm": float(warp)}


def write_strip(out_dir, L, R, k=3):
    Lu = FS.catmull(L, k)
    Ru = FS.catmull(R, k)
    F, M, _ = Lu.shape
    V = np.zeros((F, M * 2, 3), np.float32)
    V[:, 0::2] = Lu
    V[:, 1::2] = Ru
    with open(os.path.join(out_dir, "tape_strip.pc2"), "wb") as fh:
        fh.write(struct.pack("<12siiffi", b"POINTCACHE2\0", 1, M * 2, 0.0, 1.0, F))
        fh.write(V.astype("<f4").tobytes())
    np.save(os.path.join(out_dir, "tape_strip_rest.npy"), V[0])
    np.save(os.path.join(out_dir, "tape_strip_u.npy"), np.arange(M) * (SEG / k))


def main():
    d = sys.argv[1]
    iters = int(sys.argv[sys.argv.index("--iters") + 1]) if "--iters" in sys.argv else 60
    z = np.load(os.path.join(d, "tape_sim.npz"))
    P = z["P"].astype(np.float64)
    SR = np.load(os.path.join(d, "tape_sim_raw.npz"))["SR"]
    L, R, FREE = relax(P, SR, iters)
    np.savez_compressed(os.path.join(d, "tape_rails.npz"), L=L.astype(np.float32), R=R.astype(np.float32))
    hold = [f for f in range(60, min(147, P.shape[0]))] or list(range(P.shape[0]))
    m = metrics(L, R, FREE, hold)
    ma = metrics(L, R, FREE, list(range(P.shape[0])))
    txt = ("hold frames 60-146: " + ", ".join(f"{k} {v:.3f}" for k, v in m.items()) + "\n"
           + "all frames: " + ", ".join(f"{k} {v:.3f}" for k, v in ma.items()) + "\n")
    open(os.path.join(d, "strip_metrics.txt"), "w").write(txt)
    print(txt)
    write_strip(d, L, R)


if __name__ == "__main__":
    main()
