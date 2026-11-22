#!/usr/bin/env python3
"""Aquarium fish asset generation for the Phase 0 bake-off (routes B and C).

Route B: photoreal orthographic views from the OpenAI Images API, cut out to
RGBA, body-only cut-out, and measured outlines that drive the procedural rings.
Route C: Meshy multi-image-to-3D from the keeper views, GLB/USDZ/OBJ download.

Keys come from the environment only (OPENAI_API_KEY, MESHY_API_KEY), e.g.
    set -a; source ~/.secrets/api-keys.env; set +a
They are never printed or written.

Usage
    gen_fish_assets.py gen    <species> <view> [--n 2] [--size 2560x1440] [--quality high] [--tag a]
    gen_fish_assets.py keep   <species> <view> <raw-file-name>
    gen_fish_assets.py cut    <species>
    gen_fish_assets.py mesh   <species> [--views side,top,front] [--polycount 30000]
    gen_fish_assets.py fetch  <species>            (poll and download an existing Meshy task)
    gen_fish_assets.py balance
    gen_fish_assets.py sheet

Output root: <repo-root>/art-src/aquarium/fish/<species>/ (gitignored).
"""
import argparse
import base64
import json
import os
import sys
import time
import urllib.request
from pathlib import Path

import numpy as np
import cv2
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(os.environ.get(
    "AQUARIUM_ART",
    "/Users/justinnikolaus/_Developer/Smart Display/art-src/aquarium"))
FISH = ROOT / "fish"
IMAGE_MODEL = os.environ.get("AQUARIUM_IMAGE_MODEL", "gpt-image-2")
BG_RGB = (128, 128, 128)  # requested flat mid-grey background
STATIONS = 32

# ----------------------------------------------------------------------------
# Prompts
# ----------------------------------------------------------------------------

COMMON = (
    "Photoreal scientific specimen plate of a single live fish, real animal detail: "
    "individual scales, skin texture, true natural colouring. "
    "Even, flat, shadowless diffuse studio lighting from all directions, like a "
    "texture reference photograph or a cross-polarised scan: no specular hotspots, "
    "no rim light, no reflections, no cast shadow, no vignette. "
    "Not underwater: no water, no bubbles, no particles, no plants, no props. "
    "Background is a perfectly flat uniform solid mid-grey (#808080) with no gradient "
    "and no texture. The whole fish is in frame with a generous margin on every side, "
    "nothing cropped. No text, no labels, no scale bar, no border."
)

VIEWS = {
    "side": (
        "Strict orthographic LEFT side view (the fish's head points to the LEFT of the "
        "image), zero perspective, camera exactly perpendicular to the body, the body "
        "perfectly straight and horizontal from snout to tail, mouth closed. Fins held "
        "naturally and spread, but not overlapping the body where avoidable."
    ),
    "top": (
        "Strict orthographic TOP-DOWN dorsal view looking straight down on the back, "
        "zero perspective, the fish perfectly straight with the head pointing to the "
        "LEFT of the image and the tail to the right, body axis exactly horizontal in "
        "the frame, left-right symmetric. Pectoral fins spread out flat to each side."
    ),
    "bottom": (
        "Strict orthographic BOTTOM view looking straight UP at the belly (ventral view), "
        "zero perspective, the fish perfectly straight with the head pointing to the LEFT of "
        "the image and the tail to the right, body axis exactly horizontal, left-right "
        "symmetric. Pectoral and pelvic fins spread out flat to each side."
    ),
    "front": (
        "Strict orthographic FRONT view, head-on, looking straight into the face, zero "
        "perspective, the fish perfectly symmetric left to right, both eyes visible, "
        "mouth closed, pectoral fins slightly spread."
    ),
}

SPECIES = {
    "puffer": {
        "name": "young Mbu puffer (Tetraodon mbu), freshwater pufferfish",
        "desc": (
            "A young Mbu puffer, Tetraodon mbu, NOT inflated: rounded torpedo body that "
            "is widest behind the head and tapers to a short tail stalk, golden-green "
            "skin covered in a dark brown-olive reticulated maze pattern on the back "
            "and flanks, the maze breaking into a fine network toward the sides, pale "
            "yellow-cream unpatterned belly, big expressive eyes with a gold iris, small "
            "beak-like closed mouth, small rounded translucent fins (pectorals, one "
            "dorsal and one anal fin set far back, rounded caudal fin). Fine skin "
            "texture with tiny prickles, no large scales."
        ),
        "views": ["side", "top", "front"],
        "size": "2560x1440",
        "size_front": "2048x2048",
    },
    "tetra": {
        "name": "cardinal tetra (Paracheirodon axelrodi)",
        "desc": (
            "A cardinal tetra, Paracheirodon axelrodi: small slim spindle-shaped fish, "
            "an iridescent electric neon blue-green stripe running from the eye to the "
            "adipose fin along the upper flank, the whole lower body below the stripe "
            "from the throat to the tail a rich saturated red, olive-brown back, silvery "
            "white belly edge, large eye, clear translucent fins, small adipose fin, "
            "forked caudal fin. Fine visible scales."
        ),
        "views": ["side", "top"],
        "size": "2560x1440",
    },
    "angelfish": {
        "name": "freshwater angelfish (Pterophyllum scalare)",
        "desc": (
            "A wild-type freshwater angelfish, Pterophyllum scalare: laterally "
            "compressed disc-shaped silver body with four bold black vertical bars "
            "(one through the eye, one through the middle of the body, one through the "
            "rear body into the fins, one at the tail base), very tall triangular "
            "dorsal and anal fins swept back with black and silver streaks and fine "
            "trailing filaments, long thin ventral fin feelers trailing down and back "
            "below the body, translucent caudal fin with extended lobes, red-brown "
            "upper iris. Fine silver scales."
        ),
        "views": ["side", "top"],
        "size": "2048x2048",  # tall fins: square frame
    },
    "pleco": {
        "name": "common bristlenose pleco (Ancistrus sp.), suckermouth armoured catfish",
        "desc": (
            "An adult male common bristlenose pleco, Ancistrus sp.: a flattened armoured "
            "catfish with a broad rounded flat head, a flat belly and a body that tapers to "
            "a slender tail stalk, dark olive-brown to charcoal armour plates with many small "
            "pale cream spots, short fleshy branched bristles (tentacles) on the snout, small "
            "eyes high on the head with a pale iris lobe, a large round pale sucker mouth "
            "(oral disc) on the underside of the head with fleshy lips and fine tooth combs, "
            "big fan-like pectoral fins with a thick leading spine held flat and wide, "
            "pelvic fins flat, a tall spotted dorsal fin folded, a dark spotted caudal fin "
            "with a slightly concave edge. The belly is pale greyish-cream with fine dark "
            "speckling. Matte skin, fine rough texture of bony plates."
        ),
        "views": ["side", "top", "bottom"],
        "size": "1536x1024",
    },
    "gourami": {
        "name": "pearl gourami (Trichopodus leerii), male",
        "desc": (
            "An adult male pearl gourami, Trichopodus leerii: an oval laterally compressed "
            "body, silvery lilac-brown covered all over in a fine lace of pearly white spots, "
            "a dark zig-zag line from the snout through the eye to the tail base ending in a "
            "dark spot, a deep orange-red throat and breast, long rounded dorsal and very "
            "long anal fin with the same pearl lace and orange-red edges and short trailing "
            "filaments, a rounded caudal fin with pearl spots, and the two long thin "
            "thread-like ventral feelers (pelvic fin filaments) as long as the body, hanging "
            "down and forward from under the throat. Small upturned mouth, red-brown eye."
        ),
        "views": ["side", "top"],
        "size": "1536x1024",
    },
    # ---- round 4: community species (side plate only, Meshy image-to-3D) ----
    "rummynose": {
        "name": "rummy-nose tetra (Hemigrammus bleheri)",
        "desc": (
            "An adult rummy-nose tetra, Hemigrammus bleheri: a small slim torpedo-shaped "
            "tetra, the whole snout and head a vivid blood red that fades out just behind the "
            "gill cover, a silvery translucent greenish-silver body, a black and white "
            "horizontally striped forked caudal fin (one black bar in the middle of each lobe, "
            "one black wedge in the centre, white between), clear fins, small adipose fin, "
            "red iris. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "harlequin": {
        "name": "harlequin rasbora (Trigonostigma heteromorpha)",
        "desc": (
            "An adult harlequin rasbora, Trigonostigma heteromorpha: a small deep-bodied, "
            "laterally compressed rasbora, glowing copper-orange to salmon pink body with a "
            "silvery violet sheen, a bold black triangular wedge patch on the rear half of the "
            "body pointing forward toward the belly, orange-tinted dorsal and forked caudal "
            "fins with reddish leading edges, clear pectorals. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "tigerbarb": {
        "name": "tiger barb (Puntigrus tetrazona)",
        "desc": (
            "An adult tiger barb, Puntigrus tetrazona: a deep, high-backed, laterally "
            "compressed barb, golden-yellow to pale orange body with exactly four bold "
            "vertical black bands (one through the eye, one in front of the dorsal fin, one "
            "behind the dorsal fin, one at the base of the tail), the dorsal fin black with a "
            "bright red edge, red snout tip, red-edged pelvic fins and red tinge on the forked "
            "caudal fin. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "zebradanio": {
        "name": "zebra danio (Danio rerio)",
        "desc": (
            "An adult zebra danio, Danio rerio: a small slender elongated fish, "
            "five even horizontal dark blue stripes running from the gill cover all the way "
            "into the forked caudal fin, separated by pale silver-gold stripes, a pale "
            "silvery-gold belly, the anal fin also striped blue and gold, clear pectorals, "
            "two tiny barbels at the mouth. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "discus": {
        "name": "discus (Symphysodon aequifasciatus), wild-type brown-blue",
        "desc": (
            "An adult discus, Symphysodon aequifasciatus: an almost perfectly round, very "
            "laterally compressed disc-shaped body, warm orange-brown to red-brown with wavy "
            "horizontal turquoise-blue lines across the head, flanks and into the fins, nine "
            "faint darker vertical bars (the one through the eye clearer), the low continuous "
            "dorsal and anal fins wrap round the disc edge with blue wavy lines and a red-orange "
            "rim, small fan-shaped translucent caudal fin, small clear pectorals, bright red "
            "eye, small mouth. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1536",
    },
    # Bright Water (silverdollar package): replaces the hand-painted reshaped discus
    "silverdollar": {
        "name": "silver dollar (Metynnis argenteus), adult",
        "desc": (
            "An adult silver dollar, Metynnis argenteus: a round, very strongly laterally "
            "compressed disc-shaped body, a little longer than it is tall, with a smoothly "
            "arched back and an equally rounded deep belly that ends in a sharp keel. Bright "
            "plain silver flanks covered in very small, fine, tightly packed scales with a faint "
            "green-blue tint, shading to olive-grey along the top of the back; a few faint small "
            "dusky spots on the upper flank. A small blunt head with a short rounded snout, a "
            "small closed mouth, a large eye with a silver iris and a big dark pupil, a clear "
            "gill cover edge. A short but fairly tall dorsal fin standing on top of the disc, a "
            "tiny fleshy adipose fin behind it, a long low anal fin running along the rear half "
            "of the belly whose front lobe is red-orange, a forked translucent caudal fin with a "
            "thin dusky rear edge, small clear pectoral fins, small clear pelvic fins. The fins are "
            "thin translucent membranes with fine rays, attached to the body, spread naturally."
        ),
        "views": ["side"], "size": "1536x1536",
    },
    "ram": {
        "name": "German blue ram (Mikrogeophagus ramirezi), male",
        "desc": (
            "An adult male German blue ram, Mikrogeophagus ramirezi: a small oval dwarf "
            "cichlid, golden-yellow head and breast, the body pale with many iridescent "
            "electric blue spangles all over the flanks and fins, a black vertical bar through "
            "a red eye, a black spot in the middle of the flank, a tall dorsal fin with the "
            "first spines black, red-orange edges and blue dots on the dorsal, anal and "
            "rounded caudal fins, a pinkish-orange belly. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "clownloach": {
        "name": "clown loach (Chromobotia macracanthus), young adult",
        "desc": (
            "A young adult clown loach, Chromobotia macracanthus: an elongated "
            "torpedo-shaped bottom-dwelling loach with an arched back and a flat belly, a "
            "pointed downward snout with four short barbels, bright orange-yellow body with "
            "three thick black vertical bands (one through the eye, one in front of the "
            "dorsal fin running down to the belly, one from the dorsal fin to the anal fin), "
            "red-orange pelvic and pectoral fins, a deeply forked red caudal fin, black dorsal "
            "fin with a red tip. Smooth skin with tiny scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "hatchet": {
        "name": "marbled hatchetfish (Carnegiella strigata)",
        "desc": (
            "An adult marbled hatchetfish, Carnegiella strigata: a small fish with a perfectly straight flat back and "
            "a very deep, rounded, keel-shaped belly like a hatchet blade, extremely laterally compressed, silvery "
            "body with a bold dark brown and cream marbled pattern of diagonal bands across the deep belly, a thin "
            "dark line along the flank, long wing-like pectoral fins held out, a small dorsal fin set far back, a "
            "small forked clear caudal fin, upturned mouth, large silvery eye. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "kuhli": {
        "name": "kuhli loach (Pangio kuhlii)",
        "desc": (
            "An adult kuhli loach, Pangio kuhlii: a very long, thin, eel-like worm-shaped loach about ten times as "
            "long as it is deep, perfectly straight in this view, salmon-pink to orange-yellow body with fifteen "
            "broad dark brown to black saddle bands that wrap around the back and part way down the flanks, a "
            "pale pink belly, a small pointed head with tiny barbels and small eyes covered by skin, tiny rounded "
            "fins: a small dorsal set far back, small pectorals, a small rounded caudal fin. Smooth skin."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "clownfish": {
        "name": "ocellaris clownfish (Amphiprion ocellaris)",
        "desc": (
            "An adult ocellaris clownfish, Amphiprion ocellaris: a small oval stocky fish, bright orange body with "
            "three white vertical bands thinly edged in black (one behind the eye, one through the middle of the "
            "body bulging forward, one at the base of the tail), orange fins with thin black edges, rounded caudal "
            "fin, a notched dorsal fin, orange eye. Fine scales. Saltwater reef fish."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "bluetang": {
        "name": "blue tang (Paracanthurus hepatus)",
        # (reefremake, 2026-11-21: regenerated as a real specimen; the first plate, kept in the art folder's _v1/, was a
        # smooth stylised fish with a cartoon cheek crease, and the shipped skin had been painted over it)
        "desc": (
            "An adult palette surgeonfish, Paracanthurus hepatus, photographed as a real live specimen, not a cartoon: "
            "an oval, strongly laterally compressed body about twice as long as deep, a small head with a short blunt "
            "snout and a tiny closed mouth. Deep royal blue skin with fine natural variation, a slightly lighter blue "
            "belly, tiny scales and a velvety leathery texture. A broad black marking runs from just behind the eye "
            "along the upper body to the tail base and loops back along the middle of the flank, enclosing a blue "
            "oval patch above the pectoral fin. The tail base and caudal fin are a bright yellow wedge, the upper and "
            "lower edges of the caudal fin black. Long low dorsal and anal fins blue with a thin black margin and fine "
            "rays; small blue pectoral fins with a yellow outer half; small pelvic fins. A large dark eye with a thin "
            "blue-black ring. No exaggerated features, no smile line. Saltwater reef fish."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    # ---- Night Reef (reefremake package, 2026-11-21): generated models replace the painted yellow tang and gramma ----
    "yellowtang": {
        "name": "yellow tang (Zebrasoma flavescens), adult",
        "desc": (
            "An adult yellow tang, Zebrasoma flavescens: a tall, strongly laterally compressed oval disc-shaped "
            "surgeonfish, almost as tall as it is long without the fins, bright lemon yellow all over with soft natural "
            "shading, a little deeper golden yellow along the back and paler toward the belly, and a faint pale "
            "horizontal band along the middle of the flank. A small head with a short protruding pointed snout and a "
            "tiny closed mouth at its tip, a large dark round eye with a thin yellow-brown iris ring, set high on the "
            "head. Very tall sail-like dorsal fin running along the whole back and a tall anal fin along the belly, "
            "both yellow thin membranes with many fine rays, attached to the body; a small white scalpel spine in a "
            "groove on the side of the tail base; a crescent-shaped yellow caudal fin; small clear yellowish pectoral "
            "fins. Fine leathery skin with tiny scales, a visible gill cover edge. Saltwater reef fish."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "royalgramma": {
        "name": "royal gramma (Gramma loreto), adult",
        "desc": (
            "An adult royal gramma, Gramma loreto: a small slender elongated basslet, about three and a half times as "
            "long as it is deep. The front half of the body, head and breast vivid violet to magenta purple, the rear "
            "half and the tail golden yellow; the two colours meet in the middle of the body in a short zone of mixed "
            "small violet and yellow spots. A thin dark line runs from the snout through the eye; a large eye with a "
            "dark pupil; a small upturned mouth. A long low dorsal fin along the back, purple in front with a small "
            "dark spot at its front and yellow behind; a long anal fin; long violet pelvic fins under the breast; a "
            "yellow rounded slightly notched caudal fin; small clear pectoral fins. The fins are thin translucent "
            "membranes with fine rays, attached to the body. Fine visible scales. Saltwater reef fish."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    # ---- end reefremake block ----
    "lionfish": {
        "name": "red lionfish (Pterois volitans), body only",
        "desc": (
            "An adult red lionfish, Pterois volitans, shown with ALL FINS FOLDED FLAT AGAINST THE BODY (the long "
            "pectoral fins and dorsal spines are laid back tight along the body, not spread): a robust body with a "
            "large head, bold vertical maroon-red and cream-white zebra stripes over the head and body, small fleshy "
            "tentacles above the eyes, a large mouth, a rounded translucent caudal fin with dark spots, red eye. "
            "Saltwater reef fish."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "mandarin": {
        "name": "mandarin dragonet (Synchiropus splendidus)",
        "desc": (
            "An adult male mandarin dragonet, Synchiropus splendidus: a small scaleless goby-like fish with a broad "
            "flat head, large bulging eyes on top, a small mouth, and the most ornate pattern in the sea: a vivid "
            "royal blue and turquoise body covered in wavy orange-red scrolls and lines outlined in electric blue, "
            "green and yellow-green patches, the large rounded pectoral fins translucent orange, a tall first dorsal "
            "fin with blue and orange lines, rounded caudal fin with the same pattern. Smooth glossy skin. "
            "Saltwater reef fish. Extremely detailed, sharp, high resolution pattern."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    "archerfish": {
        "name": "banded archerfish (Toxotes jaculatrix)",
        "desc": (
            "An adult banded archerfish, Toxotes jaculatrix: a laterally compressed deep-bodied fish with a perfectly "
            "straight flat back from the snout to the dorsal fin, a pointed head with a large upturned mouth, big "
            "eyes set close to the mouth and high on the head, silvery white body with five or six bold black "
            "wedge-shaped bars down from the back, the dorsal and anal fins set far back and dark edged, yellowish "
            "fins. Fine silver scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    # ---- betta (aqm/betta remake, 2026-11-21): the whole fish with its long fins spread, for a generated mesh whose
    # fins are split from the body by the packer (the angelfish route). The first betta (2026-11-13, fins trimmed to
    # stubs for procedural fin sheets) is archived in art-src/aquarium/fish/betta/v1-stub/.
    "betta": {
        "name": "male Siamese fighting fish (Betta splendens), veiltail, fins spread",
        "desc": (
            "An adult male veiltail betta, Betta splendens, displaying with every fin fully spread flat in the "
            "plane of the picture. Slender elongated body; bright metallic royal blue to turquoise iridescent "
            "flanks where every scale is clearly outlined in a regular diagonal lattice, each scale with a paler "
            "turquoise-green iridescent rim and a darker blue centre; a soft red-maroon wash over the head, throat and belly; a "
            "large round dark eye with a thin gold-bronze ring, clearly visible; a distinct curved gill cover "
            "edge; a small upturned mouth at the tip of the snout. Long flowing fins: a tall dorsal fin rising "
            "from the middle of the back and streaming back over the tail, a long deep anal fin hanging along the "
            "whole rear half of the belly, a large drooping veil caudal fin; each fin is a thin translucent "
            "membrane, deep blue with red rays and a red wash near the body, clearly visible fine rays running "
            "from the root to the edge, the outer edges slightly ragged and frayed and paler, attached to the body "
            "along their whole base. Small blue-red pectoral fins and two narrow red pelvic fins hanging below the "
            "throat. The three long fins do not overlap the body and only just touch each other."
        ),
        "views": ["side"], "size": "1536x1024",
    },
    # ---- end betta
    "glowlight": {
        "name": "glowlight tetra (Hemigrammus erythrozonus)",
        "desc": (
            "An adult glowlight tetra, Hemigrammus erythrozonus: a small slim translucent "
            "silvery-peach tetra with a single glowing neon orange-red stripe running from "
            "the snout through the eye to the base of the tail, white tips on the dorsal, "
            "anal and pelvic fins, an orange-red patch at the front of the dorsal fin, clear "
            "forked caudal fin, red upper iris. Fine visible scales."
        ),
        "views": ["side"], "size": "1536x1024",
    },
}


TOP_EXTRA = {
    # first pass for the angelfish top came back as two more side views
    "angelfish": (
        "IMPORTANT: this is the view from directly ABOVE the fish, NOT a side view. "
        "Because the angelfish body is extremely laterally compressed, from above it "
        "appears as a very narrow, thin, elongated sliver only about one sixth as wide "
        "as it is long: a pointed snout, two eyes bulging slightly on each side of the "
        "narrow head, the knife-edge back seen end-on as a thin line, the tall dorsal "
        "fin seen edge-on as a thin streak along the midline, small pectoral fins "
        "sticking out to each side, and the thin tail at the right. The black vertical "
        "bars appear only as short dark bands crossing the narrow back. Do not show the "
        "flank, the disc shape or the triangular fin silhouette."
    ),
}


def prompt_for(species, view):
    s = SPECIES[species]
    extra = TOP_EXTRA.get(species, "") if view == "top" else ""
    return f"{VIEWS[view]} {extra} Subject: {s['desc']} {COMMON}".replace("  ", " ")


def size_for(species, view):
    s = SPECIES[species]
    if view == "front":
        return s.get("size_front", "2048x2048")
    if view == "top" and species == "angelfish":
        return "2560x1440"
    return s["size"]


# ----------------------------------------------------------------------------
# HTTP helpers (keys from env, never printed)
# ----------------------------------------------------------------------------

def _key(name):
    v = os.environ.get(name)
    if not v:
        sys.exit(f"missing environment variable {name}")
    return v


def _req(url, key_name, body=None, method=None, timeout=600):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(url, data=data, method=method or ("POST" if data else "GET"))
    r.add_header("Authorization", "Bearer " + _key(key_name))
    if data:
        r.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(r, timeout=timeout) as resp:
            return json.loads(resp.read())
    except urllib.error.HTTPError as e:
        msg = e.read().decode(errors="replace")[:600]
        sys.exit(f"HTTP {e.code} from {url}: {msg}")


def _download(url, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url, timeout=600) as resp, open(dest, "wb") as f:
        f.write(resp.read())
    return dest


def _log_json(path, entry):
    data = json.loads(path.read_text()) if path.exists() else []
    data.append(entry)
    path.write_text(json.dumps(data, indent=2))


# ----------------------------------------------------------------------------
# Route B: image generation
# ----------------------------------------------------------------------------

def cmd_gen(a):
    d = FISH / a.species / "raw"
    d.mkdir(parents=True, exist_ok=True)
    prompt = prompt_for(a.species, a.view)
    size = a.size or size_for(a.species, a.view)
    body = {"model": IMAGE_MODEL, "prompt": prompt, "size": size,
            "quality": a.quality, "n": a.n}
    t0 = time.time()
    res = _req("https://api.openai.com/v1/images/generations", "OPENAI_API_KEY", body)
    files = []
    for i, item in enumerate(res["data"]):
        p = d / f"{a.view}_{a.tag}{i + 1}.png"
        p.write_bytes(base64.b64decode(item["b64_json"]))
        files.append(p.name)
    entry = {"species": a.species, "view": a.view, "model": IMAGE_MODEL, "size": size,
             "quality": a.quality, "n": a.n, "files": files, "usage": res.get("usage"),
             "seconds": round(time.time() - t0, 1), "prompt": prompt,
             "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    _log_json(FISH / a.species / "prompts.json", entry)
    print(json.dumps({k: entry[k] for k in ("files", "usage", "seconds")}))


def cmd_keep(a):
    src = FISH / a.species / "raw" / a.raw
    im = Image.open(src).convert("RGB")
    im.save(FISH / a.species / f"{a.view}_src.png")
    print("kept", src.name, "as", a.view)


# ----------------------------------------------------------------------------
# Route B: cut-out and outline measurement
# ----------------------------------------------------------------------------

def estimate_bg(rgb):
    """Median colour of a border band: the generated background is near-flat."""
    h, w, _ = rgb.shape
    b = max(8, min(h, w) // 40)
    band = np.concatenate([rgb[:b].reshape(-1, 3), rgb[-b:].reshape(-1, 3),
                           rgb[:, :b].reshape(-1, 3), rgb[:, -b:].reshape(-1, 3)])
    return np.median(band, axis=0)


def _largest(mask):
    n, lbl, stats, _ = cv2.connectedComponentsWithStats(mask.astype(np.uint8), 8)
    if n <= 1:
        return mask.astype(np.uint8)
    keep = 1 + int(np.argmax(stats[1:, cv2.CC_STAT_AREA]))
    return (lbl == keep).astype(np.uint8)


def _fill_holes(mask):
    h, w = mask.shape
    ff = mask.copy().astype(np.uint8)
    pad = np.zeros((h + 2, w + 2), np.uint8)
    cv2.floodFill(ff, pad, (0, 0), 2)
    return np.where(ff == 2, 0, 1).astype(np.uint8)


def soft_distance_alpha(rgb, lo=4.0, hi=16.0):
    """Per-pixel soft alpha from Lab distance to the (very flat) generated background."""
    bg = estimate_bg(rgb).astype(np.float32)
    lab = cv2.cvtColor(rgb, cv2.COLOR_RGB2LAB).astype(np.float32)
    bg_lab = cv2.cvtColor(bg.reshape(1, 1, 3).astype(np.uint8), cv2.COLOR_RGB2LAB).astype(np.float32)[0, 0]
    dist = cv2.GaussianBlur(np.linalg.norm(lab - bg_lab, axis=2), (0, 0), 1.0)
    return np.clip((dist - lo) / (hi - lo), 0, 1).astype(np.float32), bg


def body_mask(rgb, soft, view):
    """Approximate body-only mask (fins removed), nose to tail base.

    1. core: pixels whose locally averaged colour-distance alpha is about 1. Fins are
       translucent (grey shows between the rays), so most fin area drops out here.
    2. opened: a morphological opening at a fifth of body depth removes remaining fin
       lobes and severs the caudal peduncle; the largest blob is the trunk.
    3. Opening also rounds off the snout and the peduncle, so the final mask is built
       column by column: the core column is used at the snout (first 18 percent side, 10 percent top), past
       the trunk up to the tail base, and wherever core and trunk edges agree within a
       tolerance; where the core edge sticks out further (a fin lobe) the trunk edge
       is used. Behind the trunk the column may only narrow (fins cannot widen it).
    The tail base is the narrowest core column behind the trunk, before the caudal
    fin flares (or the end of the core if the caudal fin is too translucent to show).
    """
    hard = _fill_holes(_largest(soft > 0.5))
    cols = hard.sum(axis=0)
    typical = float(np.percentile(cols[cols > 0], 60))
    sig = max(1.5, typical * 0.03)
    dens = cv2.GaussianBlur(soft, (0, 0), sig)
    core = _fill_holes(_largest(((dens > 0.95) & (hard > 0)).astype(np.uint8)))
    if core.sum() < 0.5 * hard.sum():
        # low-contrast subject (silver angelfish on grey): fall back to the silhouette
        core = hard.copy()
    ccols = core.sum(axis=0)
    depth = float(np.percentile(ccols[ccols > 0], 90))
    r = int(max(2, depth * 0.2))
    k = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2 * r + 1, 2 * r + 1))
    opened = _fill_holes(_largest(cv2.morphologyEx(core, cv2.MORPH_OPEN, k)))
    if view == "front" or opened.sum() == 0:
        return (opened if opened.sum() else core) & hard
    cx = np.nonzero(ccols)[0]
    sx0, sx1 = int(cx.min()), int(cx.max())
    ox = np.nonzero(opened.sum(axis=0))[0]
    ox0, ox1 = int(ox.min()), int(ox.max())
    # tail base
    xt, run_min, run_x = sx1, 1e9, ox1
    for x in range(ox1, sx1 + 1):
        d = ccols[x]
        if d < run_min:
            run_min, run_x = d, x
        elif d > 1.25 * run_min and d - run_min > 0.04 * depth:
            xt = run_x
            break
    L = max(1, xt - sx0)
    tol = 0.3 * r
    body = np.zeros_like(core)
    prev = None
    edges = {}
    for x in range(sx0, xt + 1):
        cc = np.nonzero(core[:, x])[0]
        if len(cc) == 0:
            continue
        ct, cb = cc.min(), cc.max()
        t = (x - sx0) / L
        # the opened trunk's last r columns are rounded off by the disc, so the trunk
        # rule stops r columns before its end and the narrowing rule takes over
        oc = np.nonzero(opened[:, x])[0] if ox0 <= x <= ox1 - r else []
        if t < (0.18 if view == "side" else 0.10) or len(oc) == 0:
            top, bot = ct, cb
        else:
            ot, ob = oc.min(), oc.max()
            top = ct if (ot - ct) < tol else ot
            bot = cb if (cb - ob) < tol else ob
        if x > ox1 - r and prev is not None:
            # behind the trunk the body only narrows toward the peduncle
            top, bot = max(top, prev[0]), min(bot, prev[1])
        if bot < top:
            continue
        prev = (top, bot)
        edges[x] = (top, bot)
    if view == "top" and edges:
        # pectoral fins stick straight out sideways in a top view: a running median of
        # each edge over 12 percent of the length removes those narrow-based lobes
        xs_ = sorted(edges)
        tops = np.array([edges[x][0] for x in xs_], float)
        bots = np.array([edges[x][1] for x in xs_], float)
        w = max(3, int(0.06 * L))
        mt = np.array([np.median(tops[max(0, i - w):i + w + 1]) for i in range(len(xs_))])
        mb = np.array([np.median(bots[max(0, i - w):i + w + 1]) for i in range(len(xs_))])
        edges = {x: (int(max(tops[i], mt[i])), int(min(bots[i], mb[i])))
                 if i > w else (int(tops[i]), int(bots[i])) for i, x in enumerate(xs_)}
    for x, (top, bot) in edges.items():
        if bot >= top:
            body[top:bot + 1, x] = 1
    # smooth the column seams a little
    body = cv2.morphologyEx(body, cv2.MORPH_CLOSE, np.ones((5, 5), np.uint8))
    return body & core


def alpha_matte(rgb, view="side"):
    """Full cut-out alpha: opaque body, colour-distance alpha on translucent fins,
    feathered 1 to 2 px edge, largest connected silhouette only."""
    soft, bg = soft_distance_alpha(rgb)
    hard = _fill_holes(_largest(soft > 0.5))
    body = body_mask(rgb, soft, view)
    body_soft = cv2.GaussianBlur(cv2.erode(body, np.ones((3, 3), np.uint8)).astype(np.float32), (0, 0), 1.0)
    keep = cv2.dilate(hard, np.ones((5, 5), np.uint8)).astype(np.float32)
    alpha = np.maximum(soft, body_soft) * keep
    return alpha.astype(np.float32), bg, soft, body


def decontaminate(rgb, alpha, bg):
    """Remove the grey background spill from semi-transparent pixels."""
    a = np.clip(alpha[..., None], 0.08, 1)
    fg = (rgb.astype(np.float32) - (1 - a) * bg[None, None, :]) / a
    return np.clip(np.where(alpha[..., None] > 0.02, fg, rgb), 0, 255).astype(np.uint8)


def measure_outline(mask, view):
    """32 stations from nose to tail base, normalised by body length.

    The body mask (see body_mask) runs from the nose to the tail base.
    """
    cols = mask.sum(axis=0)
    xs = np.nonzero(cols)[0]
    x0, x1 = int(xs.min()), int(xs.max())
    xt = x1  # body_mask already ends at the tail base
    L = float(xt - x0)
    stations = []
    for i in range(STATIONS):
        t = i / (STATIONS - 1)
        x = int(round(x0 + t * L))
        x = min(max(x, x0), mask.shape[1] - 1)
        col = np.nonzero(mask[:, x])[0]
        if len(col) == 0:
            stations.append(None)
            continue
        top, bot = float(col.min()), float(col.max())
        stations.append((t, top, bot))
    # reference line: the nose-to-tail-base axis (mean of midlines at both ends)
    valid = [s for s in stations if s]
    mid0 = (valid[0][1] + valid[0][2]) / 2
    mid1 = (valid[-1][1] + valid[-1][2]) / 2
    out = []
    for s in stations:
        if not s:
            out.append(None)
            continue
        t, top, bot = s
        axis_y = mid0 + (mid1 - mid0) * t
        if view == "side":
            out.append({"t": round(t, 4),
                        "upper": round((axis_y - top) / L, 5),
                        "lower": round((bot - axis_y) / L, 5)})
        else:
            out.append({"t": round(t, 4), "half_width": round((bot - top) / 2 / L, 5),
                        "center_offset": round(((top + bot) / 2 - axis_y) / L, 5)})
    return {"body_length_px": L, "nose_x_px": x0, "tail_base_x_px": xt,
            "full_length_px": float(x1 - x0), "stations": out}


def _save_rgba(rgb, alpha, path):
    rgba = np.dstack([rgb, (np.clip(alpha, 0, 1) * 255).astype(np.uint8)])
    Image.fromarray(rgba, "RGBA").save(path)


def _crop_to_alpha(path, pad=24):
    im = Image.open(path)
    bb = im.getchannel("A").point(lambda v: 255 if v > 8 else 0).getbbox()
    if bb:
        bb = (max(0, bb[0] - pad), max(0, bb[1] - pad),
              min(im.width, bb[2] + pad), min(im.height, bb[3] + pad))
        im.crop(bb).save(path)
    return bb


def cmd_cut(a):
    d = FISH / a.species
    outline = {"species": a.species, "stations": STATIONS,
               "convention": ("side: upper/lower = edge height above/below the nose-to-"
                              "tail-base axis, top: half_width = half the body width, all "
                              "divided by body length (nose to tail base); t = 0 at nose, "
                              "1 at tail base. Measured on the body-only mask (fins removed)."),
               "views": {}}
    for view in ("side", "top", "front"):
        src = d / f"{view}_src.png"
        if not src.exists():
            continue
        rgb = np.array(Image.open(src).convert("RGB"))
        alpha, bg, soft, body = alpha_matte(rgb, view)
        clean = decontaminate(rgb, alpha, bg)
        _save_rgba(clean, alpha, d / f"{view}.png")
        if view in ("side", "top"):
            soft_body = cv2.GaussianBlur(body.astype(np.float32), (0, 0), 1.0)
            _save_rgba(clean, soft_body, d / f"{view}_body.png")
            outline["views"][view] = measure_outline(body, view)
            outline["views"][view]["image_size"] = list(rgb.shape[1::-1])
            outline["views"][view]["background_rgb"] = [round(float(v), 1) for v in bg]
        # uncropped copies keep pixel coords matching outline.json; crop display copies
        print(view, "bg", [int(v) for v in bg], "alpha>0.5 px", int((alpha > 0.5).sum()),
              "body px", int(body.sum()))
    (d / "outline.json").write_text(json.dumps(outline, indent=2))
    print("wrote", d / "outline.json")


# ----------------------------------------------------------------------------
# Route C: Meshy
# ----------------------------------------------------------------------------

MESHY = "https://api.meshy.ai/openapi/v1"


def _data_uri(path, max_side=2048):
    im = Image.open(path).convert("RGB")
    im.thumbnail((max_side, max_side))
    import io
    buf = io.BytesIO()
    im.save(buf, "PNG")
    return "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode()


def cmd_balance(a):
    print(json.dumps(_req(f"{MESHY}/balance", "MESHY_API_KEY")))


def cmd_mesh(a):
    d = FISH / a.species / "mesh"
    d.mkdir(parents=True, exist_ok=True)
    views = a.views.split(",")
    imgs = [_data_uri(FISH / a.species / f"{v}_src.png") for v in views]
    body = {"image_urls": imgs, "ai_model": "meshy-7.1", "should_texture": True,
            "enable_pbr": True, "should_remesh": True, "topology": "triangle",
            "target_polycount": a.polycount, "texture_resolution": "2k",
            "remove_lighting": True, "image_enhancement": False,
            "texture_prompt": a.texture_prompt or None,
            "target_formats": ["glb", "obj", "fbx", "usdz"], "multi_view_thumbnails": True}
    if not body["texture_prompt"]:
        body.pop("texture_prompt")
    endpoint = "multi-image-to-3d" if len(imgs) > 1 else "image-to-3d"
    if endpoint == "image-to-3d":
        body["image_url"] = body.pop("image_urls")[0]
    res = _req(f"{MESHY}/{endpoint}", "MESHY_API_KEY", body)
    task = {"endpoint": endpoint, "id": res["result"], "views": views,
            "params": {k: v for k, v in body.items() if not k.startswith("image_url")},
            "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    _log_json(d / "meshy_tasks.json", task)
    print("task", task["id"])
    _poll_and_fetch(a.species, task)


def _poll_and_fetch(species, task):
    d = FISH / species / "mesh"
    url = f"{MESHY}/{task['endpoint']}/{task['id']}"
    while True:
        t = _req(url, "MESHY_API_KEY")
        if t["status"] in ("SUCCEEDED", "FAILED", "CANCELED"):
            break
        print("  ", t["status"], t.get("progress"), flush=True)
        time.sleep(15)
    (d / "meshy_result.json").write_text(json.dumps(t, indent=2))
    if t["status"] != "SUCCEEDED":
        sys.exit(f"meshy task {t['status']}: {t.get('task_error')}")
    for fmt, u in (t.get("model_urls") or {}).items():
        ext = {"pre_remeshed_glb": "pre.glb"}.get(fmt, fmt)
        _download(u, d / "meshy" / f"model.{ext}")
    for i, tex in enumerate(t.get("texture_urls") or []):
        for k, u in tex.items():
            _download(u, d / "meshy" / f"tex{i}_{k}.png")
    for k, u in (t.get("thumbnail_urls") or {}).items():
        _download(u, d / "meshy" / f"thumb_{k}.png")
    print("consumed_credits", t.get("consumed_credits"))


def cmd_fetch(a):
    tasks = json.loads((FISH / a.species / "mesh" / "meshy_tasks.json").read_text())
    _poll_and_fetch(a.species, tasks[-1])


# ----------------------------------------------------------------------------
# Contact sheet
# ----------------------------------------------------------------------------

def _font(sz):
    for f in ("/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/SFNS.ttf"):
        if os.path.exists(f):
            return ImageFont.truetype(f, sz)
    return ImageFont.load_default()


def _tile(path, w, h, checker=True, crop=True):
    t = Image.new("RGB", (w, h), (60, 60, 60))
    if checker:
        dr = ImageDraw.Draw(t)
        for y in range(0, h, 16):
            for x in range(0, w, 16):
                if (x // 16 + y // 16) % 2:
                    dr.rectangle([x, y, x + 15, y + 15], fill=(80, 80, 80))
    if path and path.exists():
        im = Image.open(path).convert("RGBA")
        bb = im.getchannel("A").point(lambda v: 255 if v > 8 else 0).getbbox()
        if bb and crop:
            im = im.crop(bb)
        im.thumbnail((w - 8, h - 8))
        t.paste(im, ((w - im.width) // 2, (h - im.height) // 2), im)
    return t


def cmd_sheet(a):
    cols = [("side", "side.png"), ("top", "top.png"), ("front", "front.png"),
            ("side body", "side_body.png"), ("top body", "top_body.png"),
            ("mesh turnaround", "mesh/turnaround.png")]
    species = [s for s in SPECIES if (FISH / s).exists()]
    W, H, LH, LW, MW = 420, 420, 34, 150, 420
    widths = [MW if fn.startswith("mesh") else W for _, fn in cols]
    xs = [LW + sum(widths[:j]) for j in range(len(cols))]
    sheet = Image.new("RGB", (LW + sum(widths), LH + H * len(species)), (30, 30, 30))
    dr = ImageDraw.Draw(sheet)
    f = _font(22)
    for j, (label, _) in enumerate(cols):
        dr.text((xs[j] + 10, 6), label, fill=(230, 230, 230), font=f)
    for i, s in enumerate(species):
        dr.text((10, LH + i * H + H // 2 - 12), s, fill=(230, 230, 230), font=f)
        for j, (_, fn) in enumerate(cols):
            p = FISH / s / fn
            sheet.paste(_tile(p if p.exists() else None, widths[j], H,
                              checker=not fn.startswith("mesh"), crop=not fn.startswith("mesh")),
                        (xs[j], LH + i * H))
            if not p.exists():
                dr.text((xs[j] + widths[j] // 2 - 20, LH + i * H + H // 2), "n/a",
                        fill=(140, 140, 140), font=f)
    out = FISH / "contact-sheet.png"
    sheet.save(out)
    print("wrote", out)


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest="cmd", required=True)
    g = sp.add_parser("gen"); g.add_argument("species"); g.add_argument("view")
    g.add_argument("--n", type=int, default=2); g.add_argument("--size")
    g.add_argument("--quality", default="high"); g.add_argument("--tag", default="a")
    g.set_defaults(fn=cmd_gen)
    k = sp.add_parser("keep"); k.add_argument("species"); k.add_argument("view")
    k.add_argument("raw"); k.set_defaults(fn=cmd_keep)
    c = sp.add_parser("cut"); c.add_argument("species"); c.set_defaults(fn=cmd_cut)
    m = sp.add_parser("mesh"); m.add_argument("species")
    m.add_argument("--views", default="side,top"); m.add_argument("--polycount", type=int, default=30000)
    m.add_argument("--texture-prompt", dest="texture_prompt", default="")
    m.set_defaults(fn=cmd_mesh)
    fe = sp.add_parser("fetch"); fe.add_argument("species"); fe.set_defaults(fn=cmd_fetch)
    b = sp.add_parser("balance"); b.set_defaults(fn=cmd_balance)
    s = sp.add_parser("sheet"); s.set_defaults(fn=cmd_sheet)
    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
