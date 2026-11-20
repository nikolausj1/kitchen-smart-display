#!/usr/bin/env python3
"""Paint new reef fish skins onto existing shipped meshes (no Blender, no network).

The cheap species path (HANDBOOK, "Cheapest new species without Blender"): a new species folder is a copy of a
body-shape-alike species (fish.json, mesh.bin, mesh_tv.bin, normal, ORM) with new albedo and fin textures painted
here from the body coordinates of every texel. Each texel of the UV atlas is rasterised back onto the mesh, so the
painter knows where on the fish it is: s (0 nose ... 1 tail tip), h (height in total-length units, + up), z (+ the
fish's right side) and which part (body, median fins, pectorals). Markings are functions of (s, h, z, part).

  python3 scripts/aquarium/paint_reef_skins.py yellowtang royalgramma chromis   # paint and write the folders
  python3 scripts/aquarium/paint_reef_skins.py --preview clownfish              # side preview of a shipped skin

Outputs (per species): tvos/Resources/Aquarium/fish/<id>/ with mesh_albedo.jpg, mesh_tv_albedo.jpg,
mesh_fin_albedo.png, mesh_tv_fin.png painted, the rest copied from the base species, and fish.json with
"species" changed. A side preview goes to $AQ_PREVIEW_DIR (default /tmp) as <id>-side.png.
"""
import json, os, shutil, struct, sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parents[2]
FISH = ROOT / "tvos" / "Resources" / "Aquarium" / "fish"
PREVIEW = Path(os.environ.get("AQ_PREVIEW_DIR", "/tmp"))


def read_mesh(path):
    b = Path(path).read_bytes()
    assert b[:4] == b"AQFM"
    _, n, g = struct.unpack_from("<III", b, 4)
    counts = struct.unpack_from("<%dI" % g, b, 16)
    o = 16 + 4 * g
    v = np.frombuffer(b, dtype="<f4", count=n * 8, offset=o).reshape(n, 8)
    o += n * 32
    groups = []
    for c in counts:
        groups.append(np.frombuffer(b, dtype="<u4", count=c, offset=o).reshape(-1, 3))
        o += 4 * c
    return v[:, 0:3].copy(), v[:, 3:6].copy(), v[:, 6:8].copy(), groups


def uv_raster(pos, uv, groups, W, H):
    """Per texel: model-space position (x, y, z), part id (0 body, 1 median fins, 2 pectorals, -1 empty)."""
    P = np.zeros((H, W, 3), np.float32)
    part = -np.ones((H, W), np.int8)
    for gi, tris in enumerate(groups):
        for t in tris:
            u = uv[t, 0] * W - 0.5
            v = uv[t, 1] * H - 0.5
            x0, x1 = int(np.floor(u.min())), int(np.ceil(u.max()))
            y0, y1 = int(np.floor(v.min())), int(np.ceil(v.max()))
            x0, y0 = max(x0, 0), max(y0, 0)
            x1, y1 = min(x1, W - 1), min(y1, H - 1)
            if x1 < x0 or y1 < y0:
                continue
            den = (v[1] - v[2]) * (u[0] - u[2]) + (u[2] - u[1]) * (v[0] - v[2])
            if abs(den) < 1e-12:
                continue
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
            l0 = ((v[1] - v[2]) * (xs - u[2]) + (u[2] - u[1]) * (ys - v[2])) / den
            l1 = ((v[2] - v[0]) * (xs - u[2]) + (u[0] - u[2]) * (ys - v[2])) / den
            l2 = 1 - l0 - l1
            m = (l0 >= -0.02) & (l1 >= -0.02) & (l2 >= -0.02)
            if not m.any():
                continue
            q = l0[..., None] * pos[t[0]] + l1[..., None] * pos[t[1]] + l2[..., None] * pos[t[2]]
            yy, xx = ys[m], xs[m]
            P[yy, xx] = q[m]
            part[yy, xx] = gi
    return P, part


def dilate(img, mask, n=6):
    """Bleed painted texels into the empty ones (mip and filter seams)."""
    img = img.copy()
    m = mask.copy()
    for _ in range(n):
        acc = np.zeros_like(img)
        cnt = np.zeros(m.shape, np.float32)
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            sm = np.roll(np.roll(m, dy, 0), dx, 1)
            si = np.roll(np.roll(img, dy, 0), dx, 1)
            acc += si * sm[..., None]
            cnt += sm
        new = (~m) & (cnt > 0)
        img[new] = acc[new] / cnt[new][:, None]
        m = m | new
    return img


def smooth(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def noise2(x, y, seed=0, octaves=3):
    """Cheap value noise on arrays (for mottling)."""
    out = np.zeros_like(x)
    amp, f = 1.0, 1.0
    rng = np.random.default_rng(seed)
    for _ in range(octaves):
        g = rng.random((257, 257)).astype(np.float32)
        xi, yi = x * f, y * f
        x0, y0 = np.floor(xi).astype(int), np.floor(yi).astype(int)
        fx, fy = xi - x0, yi - y0
        fx, fy = fx * fx * (3 - 2 * fx), fy * fy * (3 - 2 * fy)
        x0 %= 256; y0 %= 256
        a, b = g[y0, x0], g[y0, x0 + 1]
        c, d = g[y0 + 1, x0], g[y0 + 1, x0 + 1]
        out += amp * ((a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy)
        amp *= 0.5; f *= 2.1
    return out / 1.75


def srgb(c):
    return np.array(c, np.float32) / 255.0


# ----------------------------------------------------------------------------------------------- the species

def paint_yellowtang(s, h, z, part, info):
    """Zebrasoma flavescens: the whole fish lemon yellow, a little deeper on the fins, the white scalpel at the
    tail base, a faint pale lateral line, fine darker vertical scale lines; dark eye."""
    yellow = srgb((250, 214, 18))
    deep = srgb((238, 182, 8))
    c = np.broadcast_to(yellow, s.shape + (3,)).copy()
    n = noise2(s * 160, h * 160, 3)
    c *= (0.96 + 0.06 * n)[..., None]
    # a shade darker along the back and over the fins' bases, paler toward the belly (as in photographs)
    c *= (0.93 + 0.1 * smooth(0.1, -0.06, h))[..., None]
    # fins a touch deeper and more orange toward the rim
    fin = (part >= 1)
    c[fin] = c[fin] * 0.55 + deep * 0.45
    # the white spine (scalpel) at the caudal peduncle: a small oval on each flank at about s 0.74
    top = np.interp(s, info["s"], info["upper"]); bot = -np.interp(s, info["s"], info["lower"])
    mid = (top + bot) / 2
    sp = np.exp(-(((s - 0.745) / 0.018) ** 2 + ((h - mid) / 0.012) ** 2))
    sp = sp * 0.8
    c = c * (1 - sp[..., None] * (part == 0)[..., None]) + srgb((236, 232, 214)) * (sp * (part == 0))[..., None]
    # a faint pale band along the lateral line (follows the back)
    ll = np.exp(-((h - (top - 0.045)) / 0.006) ** 2) * smooth(0.12, 0.2, s) * (1 - smooth(0.62, 0.72, s))
    c += (ll * 0.08 * (part == 0))[..., None]
    # snout a touch paler, darker at the throat
    c *= (1 - 0.1 * smooth(0.02, -0.04, h - bot - 0.02) * (part == 0))[..., None]
    # (pass 3) broad shading so the yellow is not one fill: a duskier back and tail base, a warmer cheek
    c *= (0.93 + 0.1 * noise2(s * 12, h * 12, 31))[..., None]
    c *= (1 - 0.08 * smooth(0.5, 0.78, s) * (part == 0))[..., None]
    # a small real mouth at the snout tip (a dark slit)
    hn = (h - bot) / np.maximum(top - bot, 1e-3)
    mouth = np.exp(-(((s - 0.008) / 0.009) ** 2 + ((hn - 0.45) / 0.05) ** 2))
    c *= (1 - 0.75 * mouth * (part == 0))[..., None]
    # fins: slightly darker, ochre margins
    fin = part == 1
    margin = smooth(0.03, 0.055, np.maximum(h - top, bot - h))
    c[fin] = (c * (1 - 0.35 * margin[..., None]))[fin]
    return np.clip(c, 0, 1)


def paint_royalgramma(s, h, z, part, info):
    """Gramma loreto: the front half vivid magenta-violet, fading through a ragged mix into the rear half golden
    yellow (the boundary slants forward from the dorsal fin to the belly); a black line from the mouth through the
    eye; a black spot at the front of the dorsal fin; violet pelvic fins."""
    violet = srgb((166, 30, 196))
    gold = srgb((252, 190, 20))
    top = np.interp(s, info["s"], info["upper"]); bot = -np.interp(s, info["s"], info["lower"])
    hn = np.clip((h - bot) / np.maximum(top - bot, 1e-3), -0.5, 1.5)   # 0 belly ... 1 back
    edge = 0.47 - 0.08 * (hn - 0.5) + 0.03 * (noise2(s * 30, h * 30, 11) - 0.5)
    k = smooth(edge - 0.035, edge + 0.035, s)
    # the boundary is a speckle of violet and gold scales
    speck = noise2(s * 140, h * 140, 5)
    k = np.clip(k + (speck - 0.5) * 0.9 * np.exp(-((s - edge) / 0.04) ** 2), 0, 1)
    c = violet[None, None] * (1 - k[..., None]) + gold[None, None] * k[..., None]
    c *= (0.9 + 0.15 * noise2(s * 50, h * 50, 2))[..., None]
    # the eye line: mouth through the eye to the top of the gill cover, rising
    e_s, e_h = (info["eye"][0], info["eye"][1]) if info.get("eye") else (0.08, 0.035)
    line_h = e_h + (s - e_s) * 0.55
    eline = np.exp(-((h - line_h) / 0.0045) ** 2) * smooth(e_s + 0.07, e_s + 0.04, s) * (part == 0)
    c *= (1 - 0.85 * eline)[..., None]
    # dorsal fin: black ocellus at its front, the rest violet in front fading gold behind; fins a little paler
    fin = part == 1
    above = h > top - 0.005
    dspot = np.exp(-(((s - 0.34) / 0.045) ** 2 + ((h - (top + 0.05)) / 0.04) ** 2) ** 2) * fin * above
    c *= (1 - 0.92 * dspot)[..., None]
    c[fin] = c[fin] * 0.85 + 0.08
    return np.clip(c, 0, 1)


def paint_chromis(s, h, z, part, info):
    """Chromis viridis (blue-green chromis): pale apple green over the back shading to a light blue-green flank and a
    silvery belly; under blue light it reads iridescent. Each scale edged a little darker; translucent fins tinted
    green, the forked tail clear-green."""
    # (the red channel kept up: the shared skin shader reads strongly cyan pixels as a neon stripe and lights them up)
    back = srgb((62, 118, 98))
    flank = srgb((112, 176, 150))
    belly = srgb((206, 222, 214))
    top = np.interp(s, info["s"], info["upper"]); bot = -np.interp(s, info["s"], info["lower"])
    hn = np.clip((h - bot) / np.maximum(top - bot, 1e-3), 0, 1)
    c = belly[None, None] * (1 - smooth(0.15, 0.5, hn))[..., None] + flank[None, None] * smooth(0.15, 0.5, hn)[..., None]
    c = c * (1 - smooth(0.6, 0.95, hn))[..., None] + back[None, None] * smooth(0.6, 0.95, hn)[..., None]
    # scale net: a diagonal lattice, darker rims
    a = np.sin((s * 260 + h * 180)) * np.sin((s * 260 - h * 180))
    c *= (0.97 + 0.03 * a)[..., None]
    c *= (0.95 + 0.08 * noise2(s * 120, h * 120, 9))[..., None]
    fin = part >= 1
    c[fin] = srgb((140, 200, 170)) * 0.8 + c[fin] * 0.2
    return np.clip(c, 0, 1)


def paint_bluetang(s, h, z, part, info):
    """Paracanthurus hepatus: royal blue with fine scale and sheen variation; the black palette mark (a thick band from
    the eye along the back that hooks down at the tail base and runs forward along the mid flank, enclosing a blue oval);
    the yellow tail wedge edged in black; dorsal and anal fins blue with a black margin; pectorals blue with yellow tips; a
    small dark mouth. No painted smile line."""
    top = np.interp(s, info["s"], info["upper"]); bot = -np.interp(s, info["s"], info["lower"])
    hn = np.clip((h - bot) / np.maximum(top - bot, 1e-3), -0.4, 1.4)
    blue = srgb((22, 82, 212)); deep = srgb((14, 52, 160)); black = srgb((12, 14, 26)); yellow = srgb((250, 206, 20))
    n = noise2(s * 180, h * 180, 21); n2 = noise2(s * 30, h * 30, 22)
    c = blue[None, None] * (0.9 + 0.12 * n + 0.08 * n2)[..., None]
    c = c * (1 - 0.35 * smooth(0.55, 1.0, hn))[..., None] + deep[None, None] * (0.35 * smooth(0.55, 1.0, hn))[..., None]
    # the palette mark: distance to a hooked path in (s, height) space
    pts = np.array([(0.11, 0.66), (0.22, 0.80), (0.40, 0.84), (0.56, 0.80), (0.68, 0.66), (0.72, 0.50), (0.64, 0.40), (0.50, 0.40), (0.42, 0.43)])
    wid = np.array([0.016, 0.034, 0.040, 0.040, 0.036, 0.030, 0.026, 0.020, 0.008])
    hs = (top - bot)   # scale the height coordinate to body units
    P = np.stack([s, hn * 0.0 + hn], -1)
    best = np.full(s.shape, 9.0); bw = np.zeros(s.shape)
    for k in range(len(pts) - 1):
        a, b = pts[k], pts[k + 1]
        ab = b - a
        t = np.clip(((s - a[0]) * ab[0] + (hn - a[1]) * ab[1] * 0.09) / (ab[0] ** 2 + ab[1] ** 2 * 0.09), 0, 1)
        dx = s - (a[0] + ab[0] * t); dy = (hn - (a[1] + ab[1] * t)) * 0.3
        d = np.sqrt(dx * dx + dy * dy)
        m = d < best
        best[m] = d[m]; bw[m] = (wid[k] + (wid[k + 1] - wid[k]) * t)[m]
    mark = 1 - smooth(bw - 0.006, bw + 0.004, best)
    body = (part == 0) & (hn > -0.02) & (hn < 1.02)
    c = c * (1 - (mark * body)[..., None]) + black[None, None] * (mark * body)[..., None]
    # the tail: a yellow wedge from the peduncle, black lobes edging it
    tail = s > 0.775
    half = np.abs(hn - 0.5)
    habs = np.abs(h - np.interp(0.775, info["s"], (info["upper"] - info["lower"]) / 2) - 0.018)
    wedge = 1 - smooth(0.008 + 0.36 * (s - 0.775), 0.014 + 0.36 * (s - 0.775), habs)
    tc = black[None, None] * (1 - wedge[..., None]) + yellow[None, None] * wedge[..., None]
    c[tail] = tc[tail]
    # dorsal and anal fins: blue, a black margin; pectorals blue with yellow tips
    fin = ((part == 1) | ((part == 0) & ((hn <= -0.02) | (hn >= 1.02)))) & ~tail
    margin = smooth(0.035, 0.05, np.maximum(h - top, bot - h))
    fc = blue[None, None] * 0.85 * (1 - margin[..., None]) + black[None, None] * margin[..., None]
    c[fin] = fc[fin]
    pec = part == 2
    c[pec] = (blue * 0.7 + yellow * 0.3)
    # a small dark mouth
    mouth = np.exp(-(((s - 0.012) / 0.01) ** 2 + ((hn - 0.42) / 0.06) ** 2))
    c *= (1 - 0.7 * mouth * body)[..., None]
    return np.clip(c, 0, 1)


SPECIES = {
    # id: (base folder, painter, fin alpha scale)
    "yellowtang": ("bluetang", paint_yellowtang, 1.0),
    # (repainted in place from a copy of its generated skin kept in art-src: no smile line)
    "bluetang": ("bluetang", paint_bluetang, 1.0),
    "royalgramma": ("ram", paint_royalgramma, 1.0),
    "chromis": ("harlequin", paint_chromis, 0.8),
}


def outline_info(fj):
    o = fj["outline"]
    return {"s": np.array([q["s"] for q in o]), "upper": np.array([q["upper"] for q in o]),
            "lower": np.array([q["lower"] for q in o])}


def paint_atlas(base, mesh_file, W, H, painter, info, base_alb, base_fin):
    pos, nrm, uv, groups = read_mesh(FISH / base / mesh_file)
    P, part = uv_raster(pos, uv, groups, W, H)
    s = (0.5 - P[..., 0]).astype(np.float32)
    h, z = P[..., 1], P[..., 2]
    col = painter(s, h, z, part, info)
    mask = part >= 0
    col = dilate(col, mask, 8)
    # keep the base texture's shading (its baked light and scale relief) as luminance detail on the body
    btex = np.asarray(Image.open(FISH / base / base_alb).convert("RGB").resize((W, H), Image.LANCZOS), np.float32) / 255
    lum = btex.mean(axis=2)
    blur = np.asarray(Image.fromarray((lum * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(max(2, W / 256))), np.float32) / 255
    detail = np.clip(lum / np.maximum(blur, 0.05), 0.85, 1.15)
    # (only the finest relief: the base's own markings must not show through; the normal map carries the rest)
    wd = np.where(part >= 1, 0.4, 0.1)[..., None]   # the fins keep their rays
    col = np.clip(col * (1 - wd + wd * detail[..., None]), 0, 1)
    alb = Image.fromarray((col * 255).astype(np.uint8))
    # the fin texture: the base's alpha (soft rims) with the new colour
    fin = Image.open(FISH / base / base_fin).convert("RGBA")
    fa = np.asarray(fin.resize((W, H), Image.LANCZOS), np.float32)
    fc = np.concatenate([col * 255, fa[..., 3:4]], axis=2).astype(np.uint8)
    finimg = Image.fromarray(fc, "RGBA").resize(fin.size, Image.LANCZOS)
    return alb, finimg


def side_preview(folder, albedo, mesh_file, out, size=900):
    pos, nrm, uv, groups = read_mesh(folder / mesh_file)
    alb = np.asarray(Image.open(folder / albedo).convert("RGB"), np.float32) / 255
    AH, AW = alb.shape[:2]
    S = size
    img = np.full((S // 2, S, 3), 0.15, np.float32)
    zb = np.full((S // 2, S), -1e9, np.float32)
    for gi, tris in enumerate(groups):
        for t in tris:
            X = (pos[t, 0] + 0.5) * (S - 20) + 10
            Y = (S // 4) - pos[t, 1] * (S - 20)
            Z = pos[t, 2]
            x0, x1 = int(max(0, np.floor(X.min()))), int(min(S - 1, np.ceil(X.max())))
            y0, y1 = int(max(0, np.floor(Y.min()))), int(min(S // 2 - 1, np.ceil(Y.max())))
            if x1 < x0 or y1 < y0:
                continue
            den = (Y[1] - Y[2]) * (X[0] - X[2]) + (X[2] - X[1]) * (Y[0] - Y[2])
            if abs(den) < 1e-9:
                continue
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1), np.arange(y0, y1 + 1))
            l0 = ((Y[1] - Y[2]) * (xs - X[2]) + (X[2] - X[1]) * (ys - Y[2])) / den
            l1 = ((Y[2] - Y[0]) * (xs - X[2]) + (X[0] - X[2]) * (ys - Y[2])) / den
            l2 = 1 - l0 - l1
            m = (l0 >= 0) & (l1 >= 0) & (l2 >= 0)
            zz = l0 * Z[0] + l1 * Z[1] + l2 * Z[2]
            m &= zz > zb[ys, xs]
            if not m.any():
                continue
            U = (l0 * uv[t[0], 0] + l1 * uv[t[1], 0] + l2 * uv[t[2], 0]) % 1.0
            V = (l0 * uv[t[0], 1] + l1 * uv[t[1], 1] + l2 * uv[t[2], 1]) % 1.0
            px = alb[np.clip((V * AH).astype(int), 0, AH - 1), np.clip((U * AW).astype(int), 0, AW - 1)]
            yy, xx = ys[m], xs[m]
            zb[yy, xx] = zz[m]
            img[yy, xx] = px[m]
    Image.fromarray((np.clip(img, 0, 1) * 255).astype(np.uint8)).save(out)


def flatten_head_normals(folder, mesh_file, normal_name):
    """The generated tang mesh baked a cartoon smile (a curved crease under the eye) into its normal map: blur it away
    over the head, so only the gentle forms stay."""
    img = Image.open(folder / normal_name).convert("RGB")
    W, H = img.size
    pos, nrm, uv, groups = read_mesh(folder / mesh_file)
    P, part = uv_raster(pos, uv, groups, W, H)
    s = 0.5 - P[..., 0]
    w = (1 - smooth(0.26, 0.36, s)) * (part == 0)
    w = np.asarray(Image.fromarray((w * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(4)), np.float32) / 255
    a = np.asarray(img, np.float32)
    flat = np.asarray(img.filter(ImageFilter.GaussianBlur(W / 40)), np.float32)
    out = a * (1 - w[..., None]) + flat * w[..., None]
    Image.fromarray(out.clip(0, 255).astype(np.uint8)).save(folder / normal_name, quality=92)


def build(sid):
    base, painter, _ = SPECIES[sid]
    src, dst = FISH / base, FISH / sid
    fj = json.loads((src / "fish.json").read_text())
    dst.mkdir(exist_ok=True)
    for f in [fj["mesh"]["file"], fj["mesh"]["normal"], fj["mesh"]["orm"], fj["mesh"]["tv"]["file"]] + \
             ([fj["mesh"]["tv"]["normal"]] if fj["mesh"]["tv"].get("normal") else []):
        if src != dst:
            shutil.copyfile(src / f, dst / f)
    info = outline_info(fj)
    info["eye"] = fj["mesh"].get("eye")
    m = fj["mesh"]
    for mesh_file, alb_name, fin_name in [(m["file"], m["albedo"], m.get("finAlbedo")),
                                          (m["tv"]["file"], m["tv"]["albedo"], m["tv"].get("finAlbedo"))]:
        W, H = Image.open(src / alb_name).size
        alb, fin = paint_atlas(base, mesh_file, W, H, painter, info, alb_name, fin_name)
        alb.save(dst / alb_name, quality=90)
        fin.save(dst / fin_name, optimize=True)
    if sid == "yellowtang":
        flatten_head_normals(dst, m["file"], m["normal"])
    fj["species"] = sid
    if base != sid:
        fj["paintedFrom"] = base
    (dst / "fish.json").write_text(json.dumps(fj, indent=1))
    side_preview(dst, m["albedo"], m["file"], PREVIEW / f"{sid}-side.png")
    print("wrote", dst)


if __name__ == "__main__":
    args = sys.argv[1:]
    if args and args[0] == "--preview":
        for sid in args[1:]:
            fj = json.loads((FISH / sid / "fish.json").read_text())
            side_preview(FISH / sid, fj["mesh"]["albedo"], fj["mesh"]["file"], PREVIEW / f"{sid}-side.png")
            print(PREVIEW / f"{sid}-side.png")
    else:
        for sid in args or SPECIES:
            build(sid)
