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
SENSOR_W_MM = 36.0

# Door (deck.door / door_hinge_y in tvos/Resources/Mixtape/mixtape-manifest.json)
DOOR_UV = (0.26675, 0.12759, 0.46411, 0.5614)   # x, y, w, h
DOOR_HINGE_V = 0.689
DOOR_MAX_TILT = 72.0                 # MixtapeAnimatedLayer.doorMaxTilt
DOOR_PERSPECTIVE = 0.55              # rotation3DEffect(perspective:)
DOOR_THICK_FRAC = 0.00417            # deck.door_edges.thicknessFraction (of frame height)

# Camera = the app's own projection. SwiftUI's rotation3DEffect projects about its
# anchor with a viewer at max(w, h) / perspective = 1920 / 0.55 frame px in front of
# the view plane. That is a pinhole camera standing in front of the anchor (door
# midX, hinge line), looking straight at the faceplate, with a lens shift so the
# faceplate plane still fills the frame exactly. Verified against the door corners
# in background-noribbon.mp4 (see check_door.py).
CAM_DIST = FRAME_W_MM / DOOR_PERSPECTIVE          # ~451 mm
LENS_MM = SENSOR_W_MM * CAM_DIST / FRAME_W_MM     # ~65.5 mm
ANCHOR_UV = (DOOR_UV[0] + DOOR_UV[2] / 2, DOOR_HINGE_V)
CAM_X = (ANCHOR_UV[0] - 0.5) * FRAME_W_MM
CAM_Z = (0.5 - ANCHOR_UV[1]) * FRAME_H_MM
SHIFT_X = 0.5 - ANCHOR_UV[0]                       # Blender shift, fraction of width
SHIFT_Y = (ANCHOR_UV[1] - 0.5) * 9.0 / 16.0


def uv_to_xz(u, v):
    return ((u - 0.5) * FRAME_W_MM, (0.5 - v) * FRAME_H_MM)


def project(p):
    """World mm (..., 3) -> normalised (u, v) through the camera."""
    p = np.asarray(p, float)
    s = CAM_DIST / (CAM_DIST + p[..., 1])
    x = CAM_X + (p[..., 0] - CAM_X) * s
    z = CAM_Z + (p[..., 2] - CAM_Z) * s
    return np.stack([0.5 + x / FRAME_W_MM, 0.5 - z / FRAME_H_MM], -1)


def unproject(u, v, y):
    """Point at depth y whose projection is (u, v)."""
    x, z = uv_to_xz(u, v)
    k = (CAM_DIST + y) / CAM_DIST
    return np.array([CAM_X + (x - CAM_X) * k, y, CAM_Z + (z - CAM_Z) * k])


# Door spring, UnspoolTimeline.doorOpen (MixtapeUnspool.swift)
DOOR_PEAK, DOOR_ZETA, DOOR_CLOSE, GAG_END = 0.30, 0.62, 9.6, 10.2


def door_open(t):
    if t <= 0 or t >= GAG_END:
        return 0.0
    wd = math.pi / DOOR_PEAK
    w = wd / math.sqrt(1 - DOOR_ZETA ** 2)
    s = DOOR_ZETA * w
    x = 1 - math.exp(-s * t) * (math.cos(wd * t) + s / wd * math.sin(wd * t))
    if t > DOOR_CLOSE:
        c = min(1.0, max(0.0, (t - DOOR_CLOSE) / (GAG_END - DOOR_CLOSE)))
        x *= 1 - c * c * (3 - 2 * c)
    return x


def door_tilt(t):
    return math.radians(DOOR_MAX_TILT * door_open(t))


def door_frame(t):
    """Hinge point (world), unit vectors along the door (hinge -> top edge, in the
    door's plane), its outward normal (the face the camera saw when shut), and its
    size (w, h) in mm."""
    x, y, w, h = DOOR_UV
    _, zh = uv_to_xz(0, DOOR_HINGE_V)
    xm, _ = uv_to_xz(x + w / 2, 0)
    a = door_tilt(t)
    up = np.array([0.0, -math.sin(a), math.cos(a)])
    out = np.array([0.0, -math.cos(a), -math.sin(a)])
    return np.array([xm, 0.0, zh]), up, out, (w * FRAME_W_MM, h * FRAME_H_MM)


def door_corners(t):
    """Four corners of the door's front face: bottom-left, bottom-right, top-right, top-left."""
    hinge, up, _, (w, h) = door_frame(t)
    xv = np.array([1.0, 0, 0])
    return np.array([hinge - xv * w / 2, hinge + xv * w / 2, hinge + xv * w / 2 + up * h, hinge - xv * w / 2 + up * h])


# --- Plate landmarks ---------------------------------------------------------
# Hub centre measured on seated.png (dark-hole centroid + visual check). The
# brief's (0.5861, 0.3746) comes from the sprite rect, which is padded; on the
# plate the hub sits at x 0.5772, so we trust the plate.
HUB_R_UV = (0.5772, 0.3712)
HUB_HOLE_R_MM = 0.021 * FRAME_W_MM          # ~5.2 mm
CASSETTE_UV = (0.3089, 0.1713, 0.6901, 0.6045)   # visible shell on the plate (l, t, r, b)
CASSETTE_FACE_Y = 1.5                        # shell face sits just behind the faceplate
# Tape leaves from just under the shell's bottom edge (v 0.6045), between the
# faceplate plane and the shell face, so it shows the moment it is out.
EXIT_L_UV = (0.445, 0.6085)
EXIT_R_UV = (0.555, 0.6085)
EXIT_Y = 1.0
EXIT_IN = (0.0, 0.6, 0.8)                    # the path back into the shell (up, inward)

# Key caps (deck.key_caps): one box standing proud of the faceplate
KEYS_UV = (0.19557, 0.81127, 0.8050, 0.91228)  # l, t, r, b
KEYS_PROTRUDE = 9.0
# The door's opaque frame (deck.door_opaque_parts), door-rect relative later
DOOR_OPAQUE_UV = [(0.26675, 0.12759, 0.46411, 0.01808), (0.26675, 0.12759, 0.02392, 0.10845),
                  (0.26675, 0.52951, 0.02392, 0.08506), (0.70694, 0.12759, 0.02392, 0.10845),
                  (0.70694, 0.52951, 0.02392, 0.08506), (0.26675, 0.61457, 0.46411, 0.07443)]
VU_UV = [(0.04366, 0.20202, 0.19557, 0.19351), (0.76077, 0.20202, 0.19498, 0.19351)]
PLAY_GLOW_UV = (0.2987, 0.79769, 0.12057, 0.02963)


# --- Tape timing ---------------------------------------------------------------
T_SPRING0, T_SPRING1 = 0.2, 0.75     # first tape out at overlay frame 6 (the door has moved)
T_WIND0, T_WIND_DONE, T_WIND1 = 4.9, 8.35, 8.9  # pile in by 8.35 s, then the last run flicks in
TAPE_OUT_MM = 1278.0           # = pile_design length - the exit span
FEED_LEFT_FRAC = 0.45


def spring_feed(t):
    """0..1 fraction of the mess fed out: fast spring release, easing out."""
    u = np.clip((t - T_SPRING0) / (T_SPRING1 - T_SPRING0), 0.0, 1.0)
    return 1.0 - (1.0 - u) ** 2.2


# --- Pencil -----------------------------------------------------------------------
# Round 2b: pushed in the way a hand does it, about 33 deg off the hub's axis,
# leaning to the right and a little down (any steeper down and it would hit the
# open door's top corner). The hex body, not the graphite, drives the hub: the
# whole sharpened cone and 3 mm of the yellow body go into the hub hole. The
# pencil pivots about the point where its axis crosses the shell face at the hub
# centre, so the visible body is always centred in the hole.
PENCIL_TURNS = 8.0
T_PEN_IN0, T_PEN_LINE, T_PEN_IN1 = 4.0, 4.5, 4.9
T_PEN_OUT0, T_PEN_CLEAR, T_PEN_OUT1 = 8.9, 9.3, 9.55   # gone before the door (9.6) swings up
PEN_TILT_DEG = 14.0          # from the hub axis (screen normal)
PEN_DIR_DEG = -34.0          # screen direction of the body (0 = right, -90 = down)
PEN_INSERT = 24.0            # tip to the shell face along the axis: cone 21 mm + 3 mm of hex
PEN_LEN = 110.0              # a used pencil: 110 mm with ferrule and eraser
PEN_RADIUS = 4.04            # hex circumradius: 7 mm across the flats
WOBBLE_DEG = 0.6
TWIRL_RAMP = 0.55            # UnspoolTimeline.twirlRamp (the app's hub uses the same curve)
CLUNK_TIME, CLUNK_DEPTH = 0.14, 1.2


def pencil_spin_turns(t):
    """UnspoolTimeline.spin in turns: trapezoidal speed, ramp twirlRamp in and out."""
    T = T_WIND1 - T_WIND0
    r = TWIRL_RAMP
    vmax = PENCIL_TURNS / (T - r)
    tau = t - T_WIND0
    if tau <= 0:
        return 0.0
    if tau >= T:
        return PENCIL_TURNS
    if tau < r:
        return 0.5 * vmax * tau * tau / r
    if tau < T - r:
        return 0.5 * vmax * r + vmax * (tau - r)
    rem = T - tau
    return PENCIL_TURNS - 0.5 * vmax * rem * rem / r


def wind_progress(t):
    """0..1 fraction of the mess reeled back in (all in by T_WIND_DONE)."""
    return float(np.clip(pencil_spin_turns(t) / pencil_spin_turns(T_WIND_DONE), 0.0, 1.0))


def _ease_out(u):
    return 1.0 - (1.0 - u) ** 3


def _ease_in(u):
    return u ** 3


def _smooth(u):
    u = min(1.0, max(0.0, u))
    return u * u * (3 - 2 * u)


def _basis(a):
    a = a / np.linalg.norm(a)
    ref = np.array([0.0, 0.0, 1.0])
    x = np.cross(ref, a)
    x /= np.linalg.norm(x)
    y = np.cross(a, x)
    return x, y, a


def pencil_axis0():
    th, ph = math.radians(PEN_TILT_DEG), math.radians(PEN_DIR_DEG)
    return np.array([math.sin(th) * math.cos(ph), -math.cos(th), math.sin(th) * math.sin(ph)])


def pencil_state(t):
    """(visible, tip, axis tip->eraser, spin). Spin negative = clockwise on screen
    (the axis points toward the camera), equal to the app's hub angle."""
    pivot = unproject(HUB_R_UV[0], HUB_R_UV[1], CASSETTE_FACE_Y)   # centred: a dark gap all round
    a0 = pencil_axis0()
    e1, e2, _ = _basis(a0)
    seated = pivot - a0 * PEN_INSERT
    lined0 = pivot + a0 * 20.0
    away0 = lined0 + np.array([70.0, -150.0, -75.0])
    if t < T_PEN_IN0 or t > T_PEN_OUT1:
        # off screen: parked where it enters/leaves (never in the hub, or motion
        # blur and the frame either side would show it there)
        return False, away0, a0, -2.0 * math.pi * pencil_spin_turns(t)
    turns = pencil_spin_turns(t)
    spin = -2.0 * math.pi * turns
    # out in front, lined up on the hub axis line (tip 30 mm clear of the face).
    # The pencil keeps its final orientation throughout: it comes in from the
    # lower right close to the camera, swings in a smooth hand-like arc onto its
    # axis by 4.5 s, then pushes straight in.
    lined = pivot + a0 * 20.0
    away = lined + np.array([70.0, -150.0, -75.0])
    ctrl = lined + np.array([55.0, -40.0, -10.0])

    def arc(u):
        return (1 - u) ** 2 * away + 2 * (1 - u) * u * ctrl + u ** 2 * lined
    if t < T_PEN_LINE:
        u = _smooth((t - T_PEN_IN0) / (T_PEN_LINE - T_PEN_IN0))
        return True, arc(u), a0, 0.0
    if t < T_PEN_IN1:
        u = (t - T_PEN_LINE) / (T_PEN_IN1 - T_PEN_LINE)
        d = 20.0 + PEN_INSERT
        tip = lined - a0 * (d * _smooth(u))
        return True, tip, a0, 0.0
    if t < T_PEN_IN1 + CLUNK_TIME and t < T_WIND0 + 0.3:
        # the clunk: a push a hair past the seat, settling back
        u = (t - T_PEN_IN1) / CLUNK_TIME
        tip = seated - a0 * CLUNK_DEPTH * math.sin(math.pi * u) * (1 - u)
    else:
        tip = seated
    if t <= T_PEN_OUT0:
        speed = (pencil_spin_turns(t + 0.01) - pencil_spin_turns(t - 0.01)) / 0.02
        w = math.tan(math.radians(WOBBLE_DEG)) * min(1.0, speed / 2.0)
        psi = spin + 0.6
        a = a0 + w * (math.cos(psi) * e1 + math.sin(psi) * e2)
        a /= np.linalg.norm(a)
        # wobble pivots at the hole: keep the face crossing on the hub centre
        tip = pivot - a * (PEN_INSERT + (np.linalg.norm(seated - tip) if t < T_PEN_IN1 + CLUNK_TIME else 0.0))
        return True, tip, a, spin
    if t < T_PEN_CLEAR:
        u = _smooth((t - T_PEN_OUT0) / (T_PEN_CLEAR - T_PEN_OUT0))
        tip = seated + a0 * (PEN_INSERT + 20.0) * u
        return True, tip, a0, spin
    u = _smooth((t - T_PEN_CLEAR) / (T_PEN_OUT1 - T_PEN_CLEAR))
    return True, arc(1.0 - u), a0, spin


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
