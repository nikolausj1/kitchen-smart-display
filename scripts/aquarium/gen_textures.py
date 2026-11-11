#!/usr/bin/env python3
"""Aquarium aquascape SURFACE textures from the OpenAI Images API, and the shipped copies.

Only surface textures (wood grain, stone, moss, single leaves for UV mapping), never scenes.
Keys come from the environment only (OPENAI_API_KEY), e.g.
    set -a; source ~/.secrets/api-keys.env; set +a
The key is never printed or written.

Usage
    gen_textures.py gen  <name> [--quality high]     raw image -> art-src/aquarium/textures/raw/
    gen_textures.py ship <name> [<raw-file>]         raw -> tvos/Resources/Aquarium/textures/ (albedo,
                                                     derived normal map, keyed alpha for cut-outs)
    gen_textures.py list

Sources: <repo>/art-src/aquarium/textures/ (gitignored). Shipped: tvos/Resources/Aquarium/textures/
(at most 2K, JPEG for opaque tiles, PNG for cut-outs).
"""
import argparse
import base64
import json
import os
import sys
import time
import urllib.request
import urllib.error
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

REPO = Path(__file__).resolve().parents[2]
ROOT = Path(os.environ.get("AQUARIUM_ART", "/Users/justinnikolaus/_Developer/Smart Display/art-src/aquarium")) / "textures"
SHIP = REPO / "tvos" / "Resources" / "Aquarium" / "textures"
MODEL = os.environ.get("AQUARIUM_IMAGE_MODEL", "gpt-image-2")

TILE = ("Seamless tileable square texture for a 3D material, the pattern continues across all four edges "
        "with no visible seam. Orthographic, straight-on macro photograph of the surface only, filling the "
        "whole frame edge to edge: no object outline, no background, no horizon. Even, flat, shadowless "
        "diffuse light like a cross-polarised texture scan: no specular hotspots, no vignette, no cast "
        "shadows. Physically real detail. No text, no watermark, no border.")

CUT = ("Photoreal botanical specimen scan of a single live aquarium plant leaf, laid flat, seen straight from "
       "above, tip pointing straight up to the top edge and the stalk at the bottom edge, centred, filling "
       "most of the frame height with a small margin. Even, flat, shadowless diffuse light (a flatbed scan): "
       "no specular hotspots, no cast shadow, no water droplets. Background is a perfectly flat uniform solid "
       "mid-grey (#808080) with no gradient and no texture. No text, no ruler, no border.")

ITEMS = {
    "wood": dict(size="1024x1024", kind="tile", prompt=TILE + " Subject: the bark-free weathered surface of "
                 "aquarium spiderwood / manzanita driftwood, soaked for months: tight fibrous wood grain with long "
                 "fine fissures running strictly vertically (top to bottom), small knots and checks, warm "
                 "medium brown with paler silvery-tan worn ridges and darker brown grooves, a faint film of "
                 "biofilm in the deepest cracks. The grain must run vertically."),
    "seiryu": dict(size="1024x1024", kind="tile", prompt=TILE + " Subject: the surface of seiryu stone "
                   "(Chinese mountain limestone used in Iwagumi aquascapes): blue-grey to charcoal rough "
                   "weathered limestone with sharp ridges, eroded pits and fine thin white calcite veins, "
                   "slight tan staining, a little very fine green algae in the pits."),
    "dragon": dict(size="1024x1024", kind="tile", prompt=TILE + " Subject: the surface of dragon stone "
                   "(ohko stone) used in aquascaping: compacted clay rock, warm khaki-tan to ochre-brown, "
                   "deeply pitted with many irregular holes, crevices and sponge-like cavities, darker "
                   "brown inside the holes, crusty mineral texture."),
    "moss": dict(size="1024x1024", kind="cut", prompt="Photoreal macro photograph, straight from above, of a "
                 "single loose clump of live christmas moss (Vesicularia montagnei) for aquariums: many fine "
                 "feathery fronds with tiny triangular leaflets, rich healthy green with lighter yellow-green "
                 "new tips and a few darker older fronds, irregular natural outline, fronds reaching outward. "
                 "Even, flat, shadowless diffuse light. Background is a perfectly flat uniform solid mid-grey "
                 "(#808080) with no gradient, no texture and no shadow. No text, no border."),
    "sword": dict(size="1024x1536", kind="cut", prompt=CUT + " Subject: one leaf of an Amazon sword plant "
                  "(Echinodorus grisebachii): long lance-shaped leaf, fresh bright-to-medium green, a pale "
                  "midrib and fine curved parallel side veins running toward the tip, smooth slightly wavy "
                  "margin, a short pale stalk."),
    "anubias": dict(size="1024x1536", kind="cut", prompt=CUT + " Subject: one leaf of Anubias barteri "
                    "var. nana: a thick, leathery, glossy dark green oval leaf with a blunt pointed tip, a "
                    "strong pale midrib, faint side veins, a slightly lighter underside edge, a short sturdy "
                    "stalk."),
    "crypt": dict(size="1024x1536", kind="cut", prompt=CUT + " Subject: one leaf of Cryptocoryne wendtii "
                  "'brown': lance-shaped leaf with a distinctly crinkled, wavy, ruffled margin, olive green "
                  "blending to bronze-brown with darker reddish-brown flecks and stripes across the blade, a "
                  "pale midrib, a short reddish stalk."),
}


def _req(url, body):
    key = os.environ.get("OPENAI_API_KEY")
    if not key:
        sys.exit("OPENAI_API_KEY is not set (source ~/.secrets/api-keys.env)")
    data = json.dumps(body).encode()
    rq = urllib.request.Request(url, data=data, headers={"Authorization": "Bearer " + key,
                                                        "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(rq, timeout=600) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        sys.exit(f"HTTP {e.code}: {e.read().decode(errors='replace')[:600]}")


def cmd_gen(a):
    it = ITEMS[a.name]
    d = ROOT / "raw"
    d.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    res = _req("https://api.openai.com/v1/images/generations",
               {"model": MODEL, "prompt": it["prompt"], "size": it["size"], "quality": a.quality, "n": 1})
    n = len(list(d.glob(f"{a.name}_*.png"))) + 1
    p = d / f"{a.name}_{n}.png"
    p.write_bytes(base64.b64decode(res["data"][0]["b64_json"]))
    entry = {"name": a.name, "file": p.name, "model": MODEL, "size": it["size"], "quality": a.quality,
             "usage": res.get("usage"), "seconds": round(time.time() - t0, 1), "prompt": it["prompt"],
             "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    log = ROOT / "prompts.json"
    data = json.loads(log.read_text()) if log.exists() else []
    data.append(entry)
    log.write_text(json.dumps(data, indent=2))
    print(json.dumps({"file": str(p), "usage": entry["usage"], "seconds": entry["seconds"]}))


def make_seamless(img):
    """Cross-fade the image with a half-offset copy of itself so the edges tile."""
    a = np.asarray(img).astype(np.float32)
    h, w = a.shape[:2]
    b = np.roll(np.roll(a, h // 2, 0), w // 2, 1)
    yy, xx = np.mgrid[0:h, 0:w]
    # weight 1 in the centre of the original, 0 at its edges (where the rolled copy is seamless)
    wx = 1 - np.abs(xx / (w - 1) * 2 - 1)
    wy = 1 - np.abs(yy / (h - 1) * 2 - 1)
    m = np.clip(np.minimum(wx, wy) * 3.0, 0, 1)[..., None]
    m = m * m * (3 - 2 * m)
    return Image.fromarray(np.clip(a * m + b * (1 - m), 0, 255).astype(np.uint8))


def normal_from(img, strength=3.0, blur=1.2):
    g = np.asarray(img.convert("L").filter(ImageFilter.GaussianBlur(blur))).astype(np.float32) / 255
    # large-scale shading removed: height is the high-passed luminance
    low = np.asarray(img.convert("L").filter(ImageFilter.GaussianBlur(24))).astype(np.float32) / 255
    h = g - low
    dx = (np.roll(h, -1, 1) - np.roll(h, 1, 1)) * strength
    dy = (np.roll(h, -1, 0) - np.roll(h, 1, 0)) * strength
    n = np.stack([-dx, dy, np.ones_like(h)], -1)
    n /= np.linalg.norm(n, axis=-1, keepdims=True)
    return Image.fromarray(((n * 0.5 + 0.5) * 255).astype(np.uint8)), h


def key_grey(img):
    """Alpha from the distance to the flat grey background, spill removed."""
    a = np.asarray(img.convert("RGB")).astype(np.float32)
    border = np.concatenate([a[:8].reshape(-1, 3), a[-8:].reshape(-1, 3), a[:, :8].reshape(-1, 3), a[:, -8:].reshape(-1, 3)])
    bg = np.median(border, 0)
    d = np.linalg.norm(a - bg, axis=-1)
    sat = a.max(-1) - a.min(-1)
    score = np.maximum(d, sat * 1.4)
    alpha = np.clip((score - 14) / 26, 0, 1)
    # un-mix the grey from the soft edge
    al = np.maximum(alpha, 1e-3)[..., None]
    rgb = np.clip((a - bg * (1 - al)) / al, 0, 255)
    out = np.dstack([rgb, alpha * 255]).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def cmd_ship(a):
    it = ITEMS[a.name]
    raw = ROOT / "raw" / (a.raw or sorted((ROOT / "raw").glob(f"{a.name}_*.png"))[-1].name)
    img = Image.open(raw).convert("RGB")
    SHIP.mkdir(parents=True, exist_ok=True)
    if it["kind"] == "tile":
        img = make_seamless(img)
        img.save(SHIP / f"{a.name}_albedo.jpg", quality=90)
        nrm, _ = normal_from(img, strength=4.0 if a.name != "wood" else 3.0)
        nrm.save(SHIP / f"{a.name}_normal.png")
        print("shipped", a.name, "tile from", raw.name)
    else:
        rgba = key_grey(img)
        # trim to content, keep a small margin, cap at 1024 on the long side
        bbox = rgba.getchannel("A").point(lambda v: 255 if v > 20 else 0).getbbox()
        if bbox:
            x0, y0, x1, y1 = bbox
            m = 8
            rgba = rgba.crop((max(0, x0 - m), max(0, y0 - m), min(rgba.width, x1 + m), min(rgba.height, y1 + m)))
        s = 1024 / max(rgba.size)
        if s < 1:
            rgba = rgba.resize((round(rgba.width * s), round(rgba.height * s)), Image.LANCZOS)
        rgba.save(SHIP / f"{a.name}_rgba.png")
        print("shipped", a.name, "cut-out from", raw.name, rgba.size)


def main():
    p = argparse.ArgumentParser()
    s = p.add_subparsers(dest="cmd", required=True)
    g = s.add_parser("gen"); g.add_argument("name", choices=ITEMS); g.add_argument("--quality", default="high")
    h = s.add_parser("ship"); h.add_argument("name", choices=ITEMS); h.add_argument("raw", nargs="?")
    s.add_parser("list")
    a = p.parse_args()
    if a.cmd == "gen":
        cmd_gen(a)
    elif a.cmd == "ship":
        cmd_ship(a)
    else:
        print("\n".join(ITEMS))


if __name__ == "__main__":
    main()
