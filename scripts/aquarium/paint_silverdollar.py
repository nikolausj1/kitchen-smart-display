#!/usr/bin/env python3
"""The silver dollar (Metynnis argenteus) on the discus's generated mesh (no Blender, no network).

Bright Water (overnight, brightfish): Justin asked for silver dollars. The cheap species path (HANDBOOK), with what
made the photo-textured fish read as real rather than painted:

- the body: the discus's mesh squashed to a silver dollar's proportions (a round disc a little lower than the
  discus: y x 0.86, z x 0.9), its pelvic stubs cut, the dorsal's front and the anal's front lobe drawn out;
- the skin: painted from body coordinates (paint_reef_skins.uv_raster), never a flat fill: the low-frequency tones of
  a real silver dollar (mirror-silver flanks, an olive-grey back, a whiter belly, the darker snout and nape, the gill
  cover's edge), a lattice of fine cycloid scales, and the PHOTOGRAPHIC grain of a real silver flank: the high-passed
  luminance of the archerfish's banded-free belly (its generated photo skin), tiled in body space, so the skin has
  the irregular micro-structure of a photograph instead of a procedural pattern;
- the colour is kept desaturated and mid-bright so the scull skin's silver surface (FishScullShader.silverSurface)
  treats the flanks as mirror: the flash as it turns comes from the lighting (metalness and the reflection lobe),
  not from anything baked here. No emission, no outline.
- the fins: clear to faintly dusky membranes (alpha carved here: a short dorsal at mid back, a small adipose, a
  long anal with a falcate front lobe tinged red-orange, a forked caudal), the discus fin texture's rays kept.

  python3 scripts/aquarium/paint_silverdollar.py            # writes tvos/Resources/Aquarium/fish/silverdollar/
  AQ_PREVIEW_DIR=/some/dir python3 scripts/aquarium/paint_silverdollar.py   # also a side preview there

Nothing from any photograph of a real silver dollar is used (reference only).
"""
import json, os, shutil, struct, sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

sys.path.insert(0, str(Path(__file__).resolve().parent))
from paint_reef_skins import FISH, read_mesh, uv_raster, dilate, smooth, noise2, srgb  # noqa: E402

BASE, SID = "discus", "silverdollar"
KY, KZ = 0.86, 0.90          # the silver dollar is a lower, thinner disc than the discus
PREVIEW = os.environ.get("AQ_PREVIEW_DIR")


# ------------------------------------------------------------------------------------------------- mesh

def write_mesh(src, dst, pos, nrm, uv, groups):
    b = src.read_bytes()
    magic, ver = struct.unpack_from("<II", b, 0)
    n = len(pos)
    out = bytearray(struct.pack("<IIII", magic, ver, n, len(groups)))
    out += struct.pack("<%dI" % len(groups), *[g.size for g in groups])
    v = np.concatenate([pos, nrm, uv], axis=1).astype("<f4")
    out += v.tobytes()
    for g in groups:
        out += g.astype("<u4").tobytes()
    dst.write_bytes(bytes(out))


def body_edges(pos, groups, N=600):
    """The body's silhouette seen from the side, per s: its upper and lower edge (the fish.json outline runs through
    the fin bases, and a decimated mesh's vertices are too sparse to bin)."""
    mask = np.zeros((N, N), bool)
    for t in groups[0]:
        X = (0.5 - pos[t, 0]) * (N - 1)
        Y = (0.5 - pos[t, 1]) * (N - 1)
        x0, x1 = int(max(0, np.floor(X.min()))), int(min(N - 1, np.ceil(X.max())))
        y0, y1 = int(max(0, np.floor(Y.min()))), int(min(N - 1, np.ceil(Y.max())))
        den = (Y[1] - Y[2]) * (X[0] - X[2]) + (X[2] - X[1]) * (Y[0] - Y[2])
        if x1 < x0 or y1 < y0 or abs(den) < 1e-9:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
        l0 = ((Y[1] - Y[2]) * (xs - X[2]) + (X[2] - X[1]) * (ys - Y[2])) / den
        l1 = ((Y[2] - Y[0]) * (xs - X[2]) + (X[0] - X[2]) * (ys - Y[2])) / den
        m = (l0 >= -1e-3) & (l1 >= -1e-3) & (1 - l0 - l1 >= -1e-3)
        mask[ys[m], xs[m]] = True
    c = (np.arange(N) / (N - 1)).astype(np.float32)
    top = np.full(N, np.nan, np.float32); bot = np.full(N, np.nan, np.float32)
    for x in range(N):
        col = np.nonzero(mask[:, x])[0]
        if col.size:
            top[x] = 0.5 - col.min() / (N - 1); bot[x] = 0.5 - col.max() / (N - 1)
    ok = ~np.isnan(top)
    top = np.interp(c, c[ok], top[ok]); bot = np.interp(c, c[ok], bot[ok])
    k = np.hanning(15).astype(np.float32); k /= k.sum()
    top = np.convolve(np.pad(top, 7, mode="edge"), k, "valid"); bot = np.convolve(np.pad(bot, 7, mode="edge"), k, "valid")
    return c, top, bot


def reshape(pos, nrm, groups, outline):
    """Squash; cut the pelvic stubs; hold the body inside the smooth outline (the discus's body group has ragged spikes
    of skin out into its fin bases, which its fin-coloured skin hid); draw out the dorsal and anal fronts.
    Returns new pos, nrm, groups and the body edges (s, top, bottom) the painter uses."""
    pos = pos.copy(); nrm = nrm.copy()
    pos[:, 1] *= KY; pos[:, 2] *= KZ
    nrm[:, 1] /= KY; nrm[:, 2] /= KZ
    nrm /= np.maximum(np.linalg.norm(nrm, axis=1, keepdims=True), 1e-6)
    os_, ou, ol = outline
    es = np.linspace(0, 1, 401).astype(np.float32)
    et = np.interp(es, os_, ou).astype(np.float32); eb = -np.interp(es, os_, ol).astype(np.float32)
    # pelvic stubs: body triangles hanging below the belly in the front half
    g0 = groups[0]
    cen = pos[g0].mean(axis=1)
    sc = 0.5 - cen[:, 0]
    vs_ = 0.5 - pos[g0][..., 0]
    below = (pos[g0][..., 1] < np.interp(vs_, es, eb) - 0.004).all(axis=1)
    cut = (sc > 0.12) & (sc < 0.45) & below
    groups = [g0[~cut]] + list(groups[1:])
    vb = np.unique(groups[0])
    sb = 0.5 - pos[vb, 0]
    pos[vb, 1] = np.clip(pos[vb, 1], np.interp(sb, es, eb), np.interp(sb, es, et))
    # fins drawn out to a silver dollar's: fin vertices beyond the edge are spread so the fin's reach follows a profile
    # (UVs kept: the rays lengthen). Where the profile is lower than the discus fin, nothing moves (alpha trims it).
    vf = np.setdiff1d(np.unique(groups[1]), vb)
    s = 0.5 - pos[vf, 0]
    y = pos[vf, 1]
    top = np.interp(s, es, et); bot = np.interp(s, es, eb)
    dt = np.maximum(0, y - top); db = np.maximum(0, bot - y)
    bins = np.linspace(0, 1, 51)
    def reach_max(d):
        r = np.array([d[(s >= a) & (s < b2)].max() if ((s >= a) & (s < b2)).any() else 0 for a, b2 in zip(bins[:-1], bins[1:])])
        return np.interp(s, (bins[:-1] + bins[1:]) / 2, np.maximum.accumulate(r) * 0 + r)
    mt, mb = np.maximum(reach_max(dt), 0.004), np.maximum(reach_max(db), 0.004)
    want_t = np.interp(s, DORSAL_S, DORSAL_R)
    want_b = np.interp(s, ANAL_S, ANAL_R)
    kt = np.where(want_t > mt, want_t / mt, 1); kb = np.where(want_b > mb, want_b / mb, 1)
    y2 = np.where(dt > 0, top + np.minimum(dt * kt, np.maximum(dt, want_t)), y)
    y2 = np.where(db > 0, bot - np.minimum(db * kb, np.maximum(db, want_b)), y2)
    pos[vf, 1] = y2
    return pos, nrm, groups, (es, et, eb)


# the fins' reach beyond the body edge (TL) along s: the dorsal short-based and tall at its front, the anal long with a
# falcate front lobe (0 = leave the discus fin as it is; the alpha carving does the rest)
DORSAL_S = [0.33, 0.37, 0.41, 0.47, 0.55, 0.6]
DORSAL_R = [0.0, 0.075, 0.13, 0.085, 0.035, 0.0]
ANAL_S = [0.38, 0.42, 0.46, 0.52, 0.6, 0.66]
ANAL_R = [0.0, 0.07, 0.105, 0.06, 0.03, 0.0]


# ------------------------------------------------------------------------------------------------- photo grain

def archer_grain():
    """The archerfish's belly (generated photo skin, banded-free there) in body space: (s, hn) grid of luminance
    high-pass, used as the photographic grain of a silver flank."""
    fj = json.loads((FISH / "archerfish" / "fish.json").read_text())
    pos, nrm, uv, groups = read_mesh(FISH / "archerfish" / fj["mesh"]["file"])
    alb = np.asarray(Image.open(FISH / "archerfish" / fj["mesh"]["albedo"]).convert("RGB"), np.float32) / 255
    H, W = alb.shape[:2]
    P, part = uv_raster(pos, uv, groups[:1], W, H)
    es, et, eb = body_edges(pos, groups)
    s = 0.5 - P[..., 0]; h = P[..., 1]
    top = np.interp(s, es, et); bot = np.interp(s, es, eb)
    hn = (h - bot) / np.maximum(top - bot, 1e-3)
    lum = alb.mean(axis=2)
    blur = np.asarray(Image.fromarray((lum * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(5)), np.float32) / 255
    hp = lum / np.maximum(blur, 0.05)
    s0, s1, h0, h1 = 0.45, 0.63, 0.1, 0.3
    m = (part == 0) & (P[..., 2] > 0) & (s > s0) & (s < s1) & (hn > h0) & (hn < h1) & (blur > 0.55)
    NS, NH = 360, 128
    G = np.zeros((NH, NS), np.float32); C = np.zeros((NH, NS), np.float32)
    si = np.clip(((s[m] - s0) / (s1 - s0) * NS).astype(int), 0, NS - 1)
    hi = np.clip(((hn[m] - h0) / (h1 - h0) * NH).astype(int), 0, NH - 1)
    np.add.at(G, (hi, si), hp[m]); np.add.at(C, (hi, si), 1)
    ok = C > 0
    G[ok] /= C[ok]
    G = dilate(np.repeat(G[..., None], 3, 2), ok, 12)[..., 0]
    G[G == 0] = 1
    # the swatch's size in total-length units (archerfish body height at mid length times the hn span)
    hspan = float(np.interp(0.45, es, et - eb)) * (h1 - h0)
    return G, (s1 - s0), hspan


def mirror(x, period):
    t = np.mod(x, 2 * period)
    return np.where(t > period, 2 * period - t, t) / period


# ------------------------------------------------------------------------------------------------- the painter

def paint(P, part, edges, eye, grain):
    es, et, eb = edges
    s = (0.5 - P[..., 0]).astype(np.float32)
    h, z = P[..., 1], P[..., 2]
    top = np.interp(s, es, et); bot = np.interp(s, es, eb)
    hn = (h - bot) / np.maximum(top - bot, 1e-3)
    body = part == 0
    fin = part >= 1
    # ---- low-frequency tones
    silver = srgb((178, 182, 184))
    belly = srgb((206, 205, 200))
    back = srgb((92, 98, 84))       # olive-grey
    c = np.broadcast_to(silver, s.shape + (3,)).copy()
    c = c * (1 - smooth(0.3, 0.05, hn)[..., None]) + belly * smooth(0.3, 0.05, hn)[..., None]
    bk = smooth(0.6, 0.95, hn) ** 1.2
    c = c * (1 - bk[..., None] * 0.85) + back * (bk[..., None] * 0.85)
    # the snout and the nape darker, the face a little duller than the flank
    head = (1 - smooth(0.06, 0.2, s))
    c *= (1 - 0.18 * head * smooth(0.45, 0.85, hn))[..., None]
    # broad, soft variation in tone and a faint cool/warm drift (a real flank is never one colour)
    n1 = noise2(s * 9 + 3, h * 9 + 1, 11)
    n2 = noise2(s * 23 + 7, h * 23 + 5, 12)
    c *= (0.95 + 0.07 * n1 + 0.04 * n2)[..., None]
    tint = (noise2(s * 5 + 11, h * 5 + 2, 13) - 0.5)
    c[..., 2] *= 1 + 0.035 * tint
    c[..., 0] *= 1 - 0.025 * tint
    # the gill cover's rear edge: a thin shade with a lit margin behind it (a curve from the nape to the throat)
    ax = 0.2 + 0.04 * (1 - ((hn - 0.5) / 0.5) ** 2)
    d = s - ax
    gill = np.exp(-(d / 0.006) ** 2) * smooth(0.12, 0.25, hn) * (1 - smooth(0.8, 0.92, hn))
    lit = np.exp(-((d - 0.012) / 0.008) ** 2) * smooth(0.12, 0.25, hn) * (1 - smooth(0.8, 0.92, hn))
    c *= (1 - 0.1 * gill + 0.04 * lit)[..., None]
    # the mouth: a small dark slit at the tip of the snout
    mouth = np.exp(-(((s - 0.012) / 0.012) ** 2 + ((hn - 0.40) / 0.05) ** 2))
    c *= (1 - 0.55 * mouth)[..., None]
    # under the built eye: a dark socket (only its rim can ever show)
    if eye is not None:
        de = np.sqrt((s - eye[0]) ** 2 + (h - eye[1]) ** 2)
        sock = 1 - smooth(eye[3] * 0.95, eye[3] * 1.12, de)
        c *= (1 - 0.6 * sock)[..., None]
    # the lateral line: a faint row of darker pores along the upper flank, arching with the back
    ll = 0.66 - 0.1 * np.sin(np.clip((s - 0.2) / 0.6, 0, 1) * np.pi) * 0.5 - 0.12 * smooth(0.55, 0.82, s)
    pores = 0.5 + 0.5 * np.cos(s * 2 * np.pi / 0.011)
    lline = np.exp(-((hn - ll) / 0.008) ** 2) * smooth(0.2, 0.26, s) * (1 - smooth(0.8, 0.86, s))
    c *= (1 - 0.07 * lline * (0.4 + 0.6 * pores))[..., None]
    # ---- fine cycloid scales: overlapping arcs, rows offset, the free (rear) edge a touch darker, centres lighter
    pu, pv = 0.015, 0.012
    # (rows slanting a little up toward the tail and jittered, as real scale rows wander; a perfect lattice reads as made)
    js = (noise2(s * 38 + 2, h * 38 + 9, 21) - 0.5) * 0.006
    jh = (noise2(s * 38 + 5, h * 38 + 1, 22) - 0.5) * 0.005
    v = (h + 0.12 * (s - 0.5) + jh) / pv
    row = np.floor(v)
    u = (s + js) / pu + 0.5 * np.mod(row, 2)
    fu, fv = u - np.floor(u), v - row
    r = np.sqrt(((fu - 0.15) / 0.95) ** 2 + ((fv - 0.5) / 0.75) ** 2)
    edge = smooth(0.62, 0.78, r) * (1 - smooth(0.82, 0.95, r))
    centre = 1 - smooth(0.0, 0.55, r)
    scl = 1 - 0.09 * edge + 0.04 * centre
    scl_k = smooth(0.12, 0.32, s) * (1 - smooth(0.82, 0.9, s)) * smooth(0.02, 0.1, hn) * (1 - smooth(0.92, 1.0, hn))
    c *= (1 + (scl - 1) * scl_k)[..., None]
    # ---- the photographic grain (archerfish belly, high-passed), tiled in body space at a finer scale
    G, sspan, hspan = grain
    k = 0.72                                            # silver dollar scales are finer than the archerfish's
    gs = mirror(s + 0.37 * np.floor(h / (hspan * k) / 2), sspan * k)
    gh = mirror(h, hspan * k)
    GH, GW = G.shape
    gv = G[np.clip((gh * (GH - 1)).astype(int), 0, GH - 1), np.clip((gs * (GW - 1)).astype(int), 0, GW - 1)]
    gv = np.clip(gv, 0.75, 1.25)
    gk = 1.1 * smooth(0.14, 0.24, s) * (1 - smooth(0.86, 0.92, s)) + 0.4
    c *= (1 + (gv - 1) * gk)[..., None]
    # ---- the pectorals (part of the body group in this mesh): pale, a little translucent-looking, no scales
    pec = body & (np.abs(z) > 0.085) & (s > 0.22) & (s < 0.5) & (hn < 0.6)
    c[pec] = c[pec] * 0.82   # (a little darker than the flank: a pale fan read as drawn on)   # (low contrast: a bright pale fan read as drawn on)
    # ---- fins: clear to faintly dusky membranes; alpha carved to the silver dollar's fins
    reach_t = h - top
    reach_b = bot - h
    fc = np.broadcast_to(srgb((128, 122, 100)), s.shape + (3,)).copy()   # (a faint yellowish membrane: not read as silver)
    a = np.zeros(s.shape, np.float32)
    # dorsal: from s 0.37, tall at its front, short at the rear (s 0.58); the leading rays dusky
    dors = smooth(0.35, 0.375, s) * (1 - smooth(0.56, 0.6, s))
    a = np.maximum(a, dors * (reach_t > -0.02) * 0.42)
    duskyD = smooth(0.45, 0.8, reach_t / np.maximum(0.02, np.interp(s, DORSAL_S, DORSAL_R)))
    fc = fc * (1 - (duskyD * dors * 0.55)[..., None]) + srgb((70, 72, 66)) * (duskyD * dors * 0.55)[..., None]
    # adipose: a small low fin behind it
    adi = smooth(0.66, 0.69, s) * (1 - smooth(0.76, 0.79, s)) * (1 - smooth(0.02, 0.035, reach_t))
    a = np.maximum(a, adi * (reach_t > -0.02) * 0.7)
    # anal: long based, s 0.42 to the peduncle, the front lobe tall and tinged red-orange with a dark front margin
    anal = smooth(0.41, 0.44, s) * (1 - smooth(0.8, 0.84, s))
    lobeH = np.maximum(np.interp(s, ANAL_S, ANAL_R), np.where(s > 0.5, 0.028, 0.0))
    a = np.maximum(a, anal * (reach_b > -0.02) * (1 - smooth(lobeH * 0.85, lobeH * 1.05, reach_b)) * 0.6)
    red = anal * (1 - smooth(0.47, 0.56, s)) * smooth(0.2, 0.6, reach_b / 0.1)
    fc = fc * (1 - (red * 0.75)[..., None]) + srgb((214, 98, 52)) * (red * 0.75)[..., None]
    a = np.where(red > 0.2, np.maximum(a, 0.62 + 0.15 * red), a)
    margin = anal * (1 - smooth(0.44, 0.48, s)) * smooth(0.5, 0.9, reach_b / np.maximum(lobeH, 0.01))
    fc *= (1 - 0.5 * margin)[..., None]
    # caudal: s beyond the peduncle; forked (a V notch from s 0.925), a faintly dusky trailing margin
    mid = (np.interp(0.86, es, et) + np.interp(0.86, es, eb)) / 2
    cau = smooth(0.84, 0.87, s)
    wN = np.clip((s - 0.925) / 0.075, 0, 1) * 0.085
    notch = smooth(wN * 0.9, wN * 1.1 + 1e-4, np.abs(h - mid))
    a = np.where(cau > 0, np.maximum(a * (1 - cau), cau * notch * 0.36), a)
    trail = cau * smooth(0.95, 0.995, s + 0.4 * np.maximum(0, wN - np.abs(h - mid)))
    fc = fc * (1 - (trail * 0.35)[..., None]) + srgb((80, 82, 76)) * (trail * 0.35)[..., None]
    a = np.maximum(a, trail * notch * 0.58)
    # (fin texels near the body take the body's colour: no seam where the membrane meets the flank)
    near = 1 - smooth(0.0, 0.025, np.maximum(reach_t, reach_b))
    fc = fc * (1 - near[..., None]) + c * near[..., None]
    c = np.where(fin[..., None], fc, c)
    # fin texels inside the body outline cover gaps in the body group: opaque, the body's own skin
    inside = (1 - smooth(-0.006, 0.0, np.maximum(reach_t, reach_b))) * (1 - smooth(0.8, 0.84, s))   # (not the caudal: the outline runs round it)
    a = np.maximum(a, inside)
    outw = fin * np.maximum(smooth(0.0, 0.02, np.maximum(reach_t, reach_b)), smooth(0.82, 0.86, s))
    # the relief: each scale a low dome whose free edge steps down onto the next (a height field for the normal map)
    hgt = (0.6 * (1 - smooth(0.0, 0.8, r)) + 0.4 * (1 - smooth(0.7, 0.85, r))) * scl_k * body
    return np.clip(c, 0, 1), np.clip(a, 0, 1), outw, hgt


def paint_atlas(mesh_file, alb_name, fin_name, pos, uv, groups, edges, eye, grain):
    W, H = Image.open(FISH / BASE / alb_name).size
    P, part = uv_raster(pos, uv, groups, W, H)
    col, alpha, outw, hgt = paint(P, part, edges, eye, grain)
    mask = part >= 0
    col = dilate(col, mask, 8)
    # the base fin texture's rays (its luminance detail) on the fins only
    btex = np.asarray(Image.open(FISH / BASE / alb_name).convert("RGB"), np.float32) / 255
    lum = btex.mean(axis=2)
    blur = np.asarray(Image.fromarray((lum * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(max(2, W / 256))), np.float32) / 255
    detail = np.clip(lum / np.maximum(blur, 0.05), 0.85, 1.15)
    wd = (0.45 * outw)[..., None]   # (only on membrane beyond the body edge: the discus's stripes are in this texture)
    col = np.clip(col * (1 - wd + wd * detail[..., None]), 0, 1)
    alb = Image.fromarray((col * 255).astype(np.uint8))
    # the fin texture: our alpha times the base's soft rims
    fin = Image.open(FISH / BASE / fin_name).convert("RGBA")
    fa = np.asarray(fin.resize((W, H), Image.LANCZOS), np.float32)[..., 3] / 255
    al = dilate(np.repeat(alpha[..., None], 3, 2), mask, 3)[..., 0] * np.clip(fa * 1.3, 0, 1)
    al = np.where(part == 0, 1.0, al)
    fc = np.concatenate([col * 255, al[..., None] * 255], axis=2).astype(np.uint8)
    finimg = Image.fromarray(fc, "RGBA").resize(fin.size, Image.LANCZOS)
    return alb, finimg, hgt


def side_preview(folder, fj, out, size=1000):
    """Side view (+z), the fins composited by their alpha over a blue-grey water tone (look development only)."""
    m = fj["mesh"]
    pos, nrm, uv, groups = read_mesh(folder / m["file"])
    alb = np.asarray(Image.open(folder / m["albedo"]).convert("RGB"), np.float32) / 255
    fin = np.asarray(Image.open(folder / m["finAlbedo"]).convert("RGBA").resize(alb.shape[1::-1]), np.float32) / 255
    AH, AW = alb.shape[:2]
    S = size
    img = np.zeros((S, S, 3), np.float32) + np.array([0.18, 0.24, 0.26], np.float32)
    zb = np.full((S, S), -1e9, np.float32)
    order = [0, 2, 1]
    for gi in order:
        if gi >= len(groups):
            continue
        for t in groups[gi]:
            X = (pos[t, 0] + 0.5) * (S - 40) + 20
            Y = S / 2 - pos[t, 1] * (S - 40)
            Z = pos[t, 2]
            x0, x1 = int(max(0, np.floor(X.min()))), int(min(S - 1, np.ceil(X.max())))
            y0, y1 = int(max(0, np.floor(Y.min()))), int(min(S - 1, np.ceil(Y.max())))
            if x1 < x0 or y1 < y0:
                continue
            den = (Y[1] - Y[2]) * (X[0] - X[2]) + (X[2] - X[1]) * (Y[0] - Y[2])
            if abs(den) < 1e-9:
                continue
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
            l0 = ((Y[1] - Y[2]) * (xs - X[2]) + (X[2] - X[1]) * (ys - Y[2])) / den
            l1 = ((Y[2] - Y[0]) * (xs - X[2]) + (X[0] - X[2]) * (ys - Y[2])) / den
            l2 = 1 - l0 - l1
            mm = (l0 >= 0) & (l1 >= 0) & (l2 >= 0)
            zz = l0 * Z[0] + l1 * Z[1] + l2 * Z[2]
            if gi == 0:
                mm &= zz > zb[ys, xs]
            if not mm.any():
                continue
            U = (l0 * uv[t[0], 0] + l1 * uv[t[1], 0] + l2 * uv[t[2], 0]) % 1.0
            V = (l0 * uv[t[0], 1] + l1 * uv[t[1], 1] + l2 * uv[t[2], 1]) % 1.0
            iy = np.clip((V * AH).astype(int), 0, AH - 1); ix = np.clip((U * AW).astype(int), 0, AW - 1)
            yy, xx = ys[mm], xs[mm]
            if gi == 0:
                zb[yy, xx] = zz[mm]
                img[yy, xx] = alb[iy, ix][mm]
            elif gi == 1:
                fp = fin[iy, ix][mm]
                behind = zb[yy, xx] > -1e8
                a = np.where(behind[:, None], 0, fp[:, 3:4])
                img[yy, xx] = img[yy, xx] * (1 - a) + fp[:, :3] * a
    Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8)).save(out)


def build():
    src, dst = FISH / BASE, FISH / SID
    fj = json.loads((src / "fish.json").read_text())
    dst.mkdir(exist_ok=True)
    m = fj["mesh"]
    grain = archer_grain()
    outline = (np.array([q['s'] for q in fj['outline']]), np.array([q['upper'] for q in fj['outline']]) * KY,
               np.array([q['lower'] for q in fj['outline']]) * KY)
    eye_full = None
    for key, (mesh_file, alb_name, fin_name) in {"full": (m["file"], m["albedo"], m["finAlbedo"]),
                                                  "tv": (m["tv"]["file"], m["tv"]["albedo"], m["tv"]["finAlbedo"])}.items():
        pos, nrm, uv, groups = read_mesh(src / mesh_file)
        pos, nrm, groups, edges = reshape(pos, nrm, groups, outline)
        write_mesh(src / mesh_file, dst / mesh_file, pos, nrm, uv, groups)
        e = (m["tv"].get("eye") if key == "tv" else m.get("eye"))
        e = [e[0], e[1] * KY, e[2] * KZ, e[3]] if e else None
        alb, fin, hgt = paint_atlas(mesh_file, alb_name, fin_name, pos, uv, groups, edges, e, grain)
        if key == "full":
            hgt_full = hgt
        alb.save(dst / alb_name, quality=92)
        fin.save(dst / fin_name, optimize=True)
        if key == "tv":
            m["tv"]["eye"] = e
            m["tv"]["groups"] = [int(g.size // 3) for g in groups]
            m["tv"]["triangles"] = int(sum(g.size for g in groups) // 3)
            if m["tv"].get("hinge"):
                m["tv"]["hinge"] = [m["tv"]["hinge"][0], m["tv"]["hinge"][1] * KY, m["tv"]["hinge"][2] * KZ]
        else:
            eye_full = e
            m["groups"] = [int(g.size // 3) for g in groups]
            m["triangles"] = int(sum(g.size for g in groups) // 3)
    m["eye"] = eye_full
    if m.get("hinge"):
        m["hinge"] = [m["hinge"][0], m["hinge"][1] * KY, m["hinge"][2] * KZ]
    # the relief: the discus's normal map carries its wavy stripes; keep only its broad forms
    # plus the scales' relief at the albedo's resolution (tangent space from the height field's texture gradient), so each
    # scale catches the light on its own: the lit relief, not paint, carries the fine structure
    nimg = Image.open(src / m["normal"]).convert("RGB")
    HN, WN = hgt_full.shape
    base = np.asarray(nimg.filter(ImageFilter.GaussianBlur(nimg.size[0] / 48)).resize((WN, HN), Image.LANCZOS), np.float32) / 127.5 - 1
    hb = np.asarray(Image.fromarray((np.clip(hgt_full, 0, 1) * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(0.7)), np.float32) / 255
    gx = np.roll(hb, -1, 1) - np.roll(hb, 1, 1); gy = np.roll(hb, -1, 0) - np.roll(hb, 1, 0)
    k = 1.1
    nn = base + np.stack([-gx * k, gy * k, np.zeros_like(gx)], axis=2)
    nn /= np.maximum(np.linalg.norm(nn, axis=2, keepdims=True), 1e-6)
    Image.fromarray(((nn + 1) * 127.5).clip(0, 255).astype(np.uint8)).save(dst / m["normal"], quality=93)
    # roughness (ORM green): even, with a little variation; AO and metal channels neutral
    W, H = Image.open(src / m["orm"]).size
    g = 0.36 + 0.06 * noise2(*np.meshgrid(np.linspace(0, 40, W), np.linspace(0, 40, H)), seed=5)
    orm = np.stack([np.ones_like(g), g, np.zeros_like(g)], axis=2)
    Image.fromarray((orm * 255).astype(np.uint8)).save(dst / m["orm"], quality=92)
    # no TV level of detail: the discus's 1.36 k TV mesh left a faceted rim once the fins turned to clear membrane, so
    # the silver dollar ships only its 3.2 k mesh (five fish: about 9 k triangles more than the TV level would cost)
    for f in (m["tv"]["file"], m["tv"]["albedo"], m["tv"]["finAlbedo"]):
        (dst / f).unlink(missing_ok=True)
    tvm = m.pop("tv")
    for st in fj["outline"]:
        st["upper"] *= KY; st["lower"] *= KY; st["half"] *= KZ
    fj["species"] = SID
    fj["paintedFrom"] = BASE
    fj["reshaped"] = {"y": KY, "z": KZ, "pelvicCut": True, "dorsalAnalDrawnOut": True}
    for k in ("side", "top"):
        fj[k] = dict(fj[k])
    (dst / "fish.json").write_text(json.dumps(fj, indent=1))
    if PREVIEW:
        side_preview(dst, fj, Path(PREVIEW) / f"{SID}-side.png")
    print("wrote", dst)


if __name__ == "__main__":
    build()
