#!/usr/bin/env python3
"""Aquarium reef creature assets: reference images (OpenAI Images) and meshes (Meshy image-to-3D).

Keys come from the environment only (OPENAI_API_KEY, MESHY_API_KEY):
    set -a; source ~/.secrets/api-keys.env; set +a

Usage
    gen_reef_assets.py gen   <subject> [--n 2] [--size 1024x1024] [--quality high] [--tag a]
    gen_reef_assets.py keep  <subject> <raw-file-name>
    gen_reef_assets.py mesh  <subject> [--polycount 30000]
    gen_reef_assets.py fetch <subject>
    gen_reef_assets.py spend               (OpenAI image tokens and Meshy credits used so far)

Output root: <repo-root>/art-src/aquarium/reef/<subject>/ (gitignored). The HTTP helpers are shared
with gen_fish_assets.py.
"""
import argparse
import base64
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from gen_fish_assets import ROOT, IMAGE_MODEL, MESHY, _req, _download, _log_json, _data_uri  # noqa: E402

REEF = ROOT / "reef"

COMMON = (
    "Photoreal macro product photograph of a single live animal, true natural colours and real "
    "skin detail. Soft, even, diffuse studio light from all sides, like a texture reference: no "
    "harsh specular hotspots, no rim light, no cast shadow, no vignette. Not underwater: no water, "
    "no bubbles, no particles, no rocks, no plants, no props. The background is a perfectly flat "
    "uniform solid mid-grey (#808080) with no gradient and no texture. The whole animal is in frame "
    "with a generous margin on every side, nothing cropped. No text, no labels, no border."
)

VIEW_34 = ("Seen from a 35 degree elevated three-quarter view, perspective almost orthographic, the "
           "animal centred and upright, its foot or base at the bottom.")

SUBJECTS = {
    "bta_rose": (
        VIEW_34 + " Subject: a rose bubble-tip anemone, Entacmaea quadricolor, fully open, about 20 cm "
        "across: a short smooth column with a sticky foot, a dense crown of about 150 plump separate "
        "tentacles, each a soft tube that swells into a round bubble just below a small pointed pale tip, "
        "tentacles clearly separated from one another and spreading outward in all directions in a dome, "
        "a small round mouth visible in the centre of the oral disc. Rose-pink to deep salmon flesh, "
        "slightly translucent, paler pinkish-white bubble tips, a faint fluorescent sheen."
    ),
    "bta_green": (
        VIEW_34 + " Subject: a green bubble-tip anemone, Entacmaea quadricolor, fully open, about 20 cm "
        "across: a short tan column with a foot, a dense crown of about 150 plump separate tentacles, "
        "each a soft tube swelling into a round bubble below a small tip, tentacles clearly separated "
        "and spreading outward in a dome, a small mouth in the centre. Olive-green to fluorescent green "
        "translucent tentacles, each bubble and tip a vivid pink-magenta."
    ),
    "magnifica": (
        VIEW_34 + " Subject: a magnificent sea anemone, Heteractis magnifica, fully open, about 25 cm "
        "across: a tall smooth column in a bright magenta-red, the oral disc flared wide and wavy at "
        "its edge, covered in hundreds of finger-length blunt tentacles, sandy yellow-green with paler "
        "rounded tips, separate and clearly visible, a small mouth in the centre."
    ),
    "starfish": (
        "Seen from a 40 degree elevated three-quarter view, perspective almost orthographic, the animal "
        "lying flat with its arms spread. Subject: a chocolate chip sea star, Protoreaster nodosus, about "
        "12 cm across, five thick tapering arms with rounded tips, a raised central disc, the upper "
        "surface pale tan to cream covered in a fine granular skin texture with a raised network of "
        "ridges and many conical dark chocolate-brown knobs along the arms and on the disc, the arm "
        "tips curling up very slightly."
    ),
    "starfish_top": (
        "Strict orthographic top-down view looking straight down on the animal, zero perspective, the "
        "animal flat and symmetric. Subject: a chocolate chip sea star, Protoreaster nodosus, five thick "
        "tapering arms with rounded tips, a raised central disc, pale tan to cream upper surface covered "
        "in fine granules with a raised network of ridges and many conical dark chocolate-brown knobs "
        "along the arms and on the disc."
    ),
}


def cmd_gen(a):
    d = REEF / a.subject / "raw"
    d.mkdir(parents=True, exist_ok=True)
    prompt = SUBJECTS[a.subject] + " " + COMMON
    body = {"model": IMAGE_MODEL, "prompt": prompt, "size": a.size, "quality": a.quality, "n": a.n}
    t0 = time.time()
    res = _req("https://api.openai.com/v1/images/generations", "OPENAI_API_KEY", body)
    files = []
    for i, item in enumerate(res["data"]):
        p = d / f"{a.tag}{i + 1}.png"
        p.write_bytes(base64.b64decode(item["b64_json"]))
        files.append(p.name)
    entry = {"subject": a.subject, "model": IMAGE_MODEL, "size": a.size, "quality": a.quality, "n": a.n,
             "files": files, "usage": res.get("usage"), "seconds": round(time.time() - t0, 1),
             "prompt": prompt, "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    _log_json(REEF / a.subject / "prompts.json", entry)
    print(json.dumps({k: entry[k] for k in ("files", "usage", "seconds")}))


def cmd_keep(a):
    from PIL import Image
    Image.open(REEF / a.subject / "raw" / a.raw).convert("RGB").save(REEF / a.subject / "src.png")
    print("kept", a.raw)


def cmd_mesh(a):
    d = REEF / a.subject / "mesh"
    d.mkdir(parents=True, exist_ok=True)
    body = {"image_url": _data_uri(REEF / a.subject / "src.png"), "ai_model": "meshy-7.1",
            "should_texture": True, "enable_pbr": True, "should_remesh": True, "topology": "triangle",
            "target_polycount": a.polycount, "texture_resolution": "2k", "remove_lighting": True,
            "image_enhancement": False, "target_formats": ["glb", "obj"]}
    res = _req(f"{MESHY}/image-to-3d", "MESHY_API_KEY", body)
    task = {"endpoint": "image-to-3d", "id": res["result"],
            "params": {k: v for k, v in body.items() if k != "image_url"}, "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    _log_json(d / "meshy_tasks.json", task)
    print("task", task["id"], flush=True)
    _poll(a.subject, task)


def _poll(subject, task):
    d = REEF / subject / "mesh"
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
        _download(u, d / "meshy" / f"model.{ {'pre_remeshed_glb': 'pre.glb'}.get(fmt, fmt) }")
    for i, tex in enumerate(t.get("texture_urls") or []):
        for k, u in tex.items():
            _download(u, d / "meshy" / f"tex{i}_{k}.png")
    if t.get("thumbnail_url"):
        _download(t["thumbnail_url"], d / "meshy" / "thumb.png")
    print("consumed_credits", t.get("consumed_credits"))


def cmd_fetch(a):
    tasks = json.loads((REEF / a.subject / "mesh" / "meshy_tasks.json").read_text())
    _poll(a.subject, tasks[-1])


def cmd_spend(a):
    tok, cred = 0, 0
    for p in REEF.glob("*/prompts.json"):
        tok += sum((e.get("usage") or {}).get("output_tokens", 0) for e in json.loads(p.read_text()))
    for p in REEF.glob("*/mesh/meshy_result.json"):
        cred += json.loads(p.read_text()).get("consumed_credits") or 0
    # gpt-image output tokens at $40 per million (upper bound of the published image-output rates)
    print(json.dumps({"image_output_tokens": tok, "approx_usd": round(tok * 40e-6, 2), "meshy_credits_last_tasks": cred}))


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest="cmd", required=True)
    g = sp.add_parser("gen"); g.add_argument("subject"); g.add_argument("--n", type=int, default=2)
    g.add_argument("--size", default="1024x1024"); g.add_argument("--quality", default="high")
    g.add_argument("--tag", default="a"); g.set_defaults(fn=cmd_gen)
    k = sp.add_parser("keep"); k.add_argument("subject"); k.add_argument("raw"); k.set_defaults(fn=cmd_keep)
    m = sp.add_parser("mesh"); m.add_argument("subject"); m.add_argument("--polycount", type=int, default=30000)
    m.set_defaults(fn=cmd_mesh)
    f = sp.add_parser("fetch"); f.add_argument("subject"); f.set_defaults(fn=cmd_fetch)
    s = sp.add_parser("spend"); s.set_defaults(fn=cmd_spend)
    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
