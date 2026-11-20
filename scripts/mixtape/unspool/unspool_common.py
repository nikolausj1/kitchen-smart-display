"""Shared geometry and timing for the "unspool" gag overlay (Blender route, B).

Pure Python + numpy (no bpy), imported by sim_tape.py (system python) and by
render_unspool.py (inside headless Blender).

World frame, millimetres:
    X right, Y away from the camera (into the faceplate), Z up (screen up).
    The faceplate is the plane Y = 0. The camera sits at Y = -CAM_DIST looking +Y,
    and maps the faceplate plane exactly onto normalised frame coordinates
    (u, v), origin top-left, v down, 16:9.
"""

import math

import numpy as np

FPS = 30
N_FRAMES = 315                      # 0.0 .. 10.5 s
FRAME_W_MM = 1.0 / 0.00403          # 1 mm = 0.00403 of the frame width -> 248.1 mm
FRAME_H_MM = FRAME_W_MM * 9.0 / 16.0
LENS_MM = 200.0
SENSOR_W_MM = 36.0
CAM_DIST = LENS_MM * FRAME_W_MM / SENSOR_W_MM   # ~1378 mm: long lens, little parallax


def uv_to_xz(u, v):
    return ((u - 0.5) * FRAME_W_MM, (0.5 - v) * FRAME_H_MM)


def project(p):
    """World mm (..., 3) -> normalised (u, v) through the camera."""
    p = np.asarray(p, float)
    s = CAM_DIST / (CAM_DIST + p[..., 1])
    u = 0.5 + p[..., 0] * s / FRAME_W_MM
    v = 0.5 - p[..., 2] * s / FRAME_H_MM
    return np.stack([u, v], -1)


# --- Plate landmarks ---------------------------------------------------------
# Hub centre measured on seated.png (dark-hole centroid + visual check). The
# brief's (0.5861, 0.3746) comes from the sprite rect, which is padded; on the
# plate the hub sits at x 0.5772, so we trust the plate.
HUB_R_UV = (0.5772, 0.3712)
HUB_HOLE_R_MM = 0.021 * FRAME_W_MM          # ~5.2 mm
CASSETTE_UV = (0.3089, 0.1713, 0.6901, 0.6045)   # visible shell on the plate (l, t, r, b)
CASSETTE_FACE_Y = 1.5                        # shell face sits just behind the faceplate
EXIT_L_UV = (0.445, 0.603)
EXIT_R_UV = (0.555, 0.603)
EXIT_Y = 2.5                                 # just behind the shell face, inside the shell

# Door: hinged on its bottom edge, opened 72 deg toward the viewer.
DOOR_UV = (0.2668, 0.1276, 0.4641, 0.5614)   # x, y, w, h
DOOR_OPEN_DEG = 72.0
DOOR_THICK = 4.0
KEYS_UV = (0.19, 0.80, 0.81, 0.92)           # l, t, r, b
KEYS_PROTRUDE = 9.0


def door_geom():
    x, y, w, h = DOOR_UV
    xl, _ = uv_to_xz(x, 0)
    xr, _ = uv_to_xz(x + w, 0)
    _, zh = uv_to_xz(0, y + h)
    length = h * FRAME_H_MM
    a = math.radians(DOOR_OPEN_DEG)
    hinge = np.array([0.0, -1.0, zh])
    along = np.array([0.0, -math.sin(a), math.cos(a)])   # hinge -> free edge
    normal = np.array([0.0, math.cos(a), math.sin(a)])   # inner (top) face normal
    return dict(xl=xl, xr=xr, hinge=hinge, along=along, normal=normal, length=length)


# --- Tape timing ---------------------------------------------------------------
T_SPRING0, T_SPRING1 = 0.12, 1.0
T_WIND0, T_WIND_DONE, T_WIND1 = 4.9, 8.7, 8.9
TAPE_OUT_MM = 700.0
FEED_LEFT_FRAC = 0.42


def spring_feed(t):
    """0..1 fraction of the mess fed out: fast spring release, easing out."""
    u = np.clip((t - T_SPRING0) / (T_SPRING1 - T_SPRING0), 0.0, 1.0)
    return 1.0 - (1.0 - u) ** 2.6


# --- Pencil -----------------------------------------------------------------------
PENCIL_TURNS = 8.0
T_PEN_IN0, T_PEN_IN1 = 4.0, 4.9
T_PEN_OUT0, T_PEN_OUT1 = 8.9, 9.7
PEN_TILT_DEG = 48.0          # from the faceplate normal
PEN_DIR_DEG = -40.0          # screen direction of the body (0 = right, -90 = down)
PEN_TIP_Y = 4.0              # tip depth into the hub
PEN_LEN = 170.0
PEN_RADIUS = 4.0             # hex circumradius
WOBBLE_DEG = 3.2


def pencil_spin_turns(t):
    """Trapezoidal velocity: 0.5 s ease in, steady, 0.5 s ease out over 4.9..8.9 s."""
    T = T_WIND1 - T_WIND0
    ta = 0.5
    vmax = PENCIL_TURNS / (T - ta)
    tt = np.clip(t - T_WIND0, 0.0, T)
    if tt < ta:
        return 0.5 * vmax * tt * tt / ta
    if tt < T - ta:
        return 0.5 * vmax * ta + vmax * (tt - ta)
    r = T - tt
    return PENCIL_TURNS - 0.5 * vmax * r * r / ta


def wind_progress(t):
    """0..1 fraction of the mess reeled back in (all in by T_WIND_DONE)."""
    return float(np.clip(pencil_spin_turns(t) / pencil_spin_turns(T_WIND_DONE), 0.0, 1.0))


def _ease_out(u):
    return 1.0 - (1.0 - u) ** 3


def _ease_in(u):
    return u ** 3


def _basis(a):
    a = a / np.linalg.norm(a)
    ref = np.array([0.0, 0.0, 1.0])
    x = np.cross(ref, a)
    x /= np.linalg.norm(x)
    y = np.cross(a, x)
    return x, y, a


def pencil_state(t):
    """Returns (visible, tip(3), axis(3) tip->eraser, spin_rad, roll basis x,y).

    Spin is applied about the axis; negative = clockwise as seen by the viewer
    (the axis points mostly toward the camera)."""
    hx, hz = uv_to_xz(*HUB_R_UV)
    tip0 = np.array([hx, PEN_TIP_Y, hz])
    th, ph = math.radians(PEN_TILT_DEG), math.radians(PEN_DIR_DEG)
    a0 = np.array([math.sin(th) * math.cos(ph), -math.cos(th), math.sin(th) * math.sin(ph)])
    e1, e2, _ = _basis(a0)
    if t < T_PEN_IN0 or t > T_PEN_OUT1:
        return False, tip0, a0, 0.0
    turns = pencil_spin_turns(t)
    spin = -2.0 * math.pi * turns
    # wobble: the far end circles, synced to the spin, scaled by spin speed
    speed = (pencil_spin_turns(t + 0.01) - pencil_spin_turns(t - 0.01)) / 0.02
    w = math.tan(math.radians(WOBBLE_DEG)) * min(1.0, speed / 2.0)
    psi = -2.0 * math.pi * turns + 0.6
    a = a0 + w * (math.cos(psi) * e1 + math.sin(psi) * e2)
    a /= np.linalg.norm(a)
    lateral = np.array([1.0, 0.0, -0.75])
    lateral /= np.linalg.norm(lateral)
    if t < T_PEN_IN1:
        u = (t - T_PEN_IN0) / (T_PEN_IN1 - T_PEN_IN0)
        k = 1.0 - _ease_out(u)
        tip = tip0 + a0 * (175.0 * k) + lateral * (40.0 * k * k)
        # arrives a touch steeper, settles to the working tilt; small pre-spin
        a = a0 + 0.25 * k * e2
        a /= np.linalg.norm(a)
        spin = 0.9 * k
        return True, tip, a, spin
    if t > T_PEN_OUT0:
        u = (t - T_PEN_OUT0) / (T_PEN_OUT1 - T_PEN_OUT0)
        k = _ease_in(u)
        tip = tip0 + a0 * (190.0 * k) + lateral * (35.0 * k * k)
        a = a0 + 0.2 * k * e2
        a /= np.linalg.norm(a)
        return True, tip, a, spin - 1.2 * k
    return True, tip0, a, spin


def pencil_matrix(t):
    """4x4 world matrix: pencil modelled along local +Z, tip at the origin."""
    vis, tip, a, spin = pencil_state(t)
    x, y, z = _basis(a)
    c, s = math.cos(spin), math.sin(spin)
    xr = c * x + s * y
    yr = -s * x + c * y
    m = np.eye(4)
    m[:3, 0], m[:3, 1], m[:3, 2], m[:3, 3] = xr, yr, z, tip
    return vis, m
