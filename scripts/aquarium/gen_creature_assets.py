#!/usr/bin/env python3
"""Reference images (OpenAI Images) and generated meshes (Meshy image-to-3D) for the Aquarium bottom crew.

Keys from the environment only (OPENAI_API_KEY, MESHY_API_KEY), never printed. Outputs go to
art-src/aquarium/creatures/<name>/ (gitignored). Reuses the HTTP helpers of gen_fish_assets.py.

  python3 scripts/aquarium/gen_creature_assets.py gen crayfish [--quality medium]
  python3 scripts/aquarium/gen_creature_assets.py mesh crayfish [--image raw/ref1.png] [--polycount 30000]
  python3 scripts/aquarium/gen_creature_assets.py fetch crayfish
"""
import argparse
import base64
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_fish_assets as g  # noqa: E402

OUT = g.ROOT / "creatures"

COMMON = (
    "Photoreal specimen photograph of a single live animal, real anatomical detail and true natural colouring. "
    "Even, flat, shadowless diffuse studio lighting from all directions: no specular hotspots, no rim light, no cast "
    "shadow. Not underwater: no water, no plants, no props. Background is a perfectly flat uniform solid mid-grey "
    "(#808080). The whole animal is in frame with a generous margin, nothing cropped. No text, no labels."
)

SUBJECTS = {
    "crayfish": (
        "Three-quarter view from above and in front (about 35 degrees down, 30 degrees to the side) of an electric "
        "blue crayfish, Procambarus alleni, a small freshwater lobster: deep vivid cobalt blue hard glossy armoured "
        "shell with small darker blue spots, paler blue joints, a broad high carapace with a visible cervical "
        "groove and a pointed rostrum, a segmented tail as long as the carapace held straight out behind with the "
        "tail fan spread, two heavy knobbly claws each about as long as the carapace held forward and apart, the "
        "walking legs splayed out to the sides, antennae swept back. Symmetric neutral pose, standing on its legs.",
        "1536x1024"),
    "cory": (
        "Strict orthographic LEFT side view (head pointing left) of a panda corydoras catfish, Corydoras panda: "
        "short deep armoured body covered in two rows of bony plates, pale cream-pink body, a black mask band over "
        "the eye, a black patch on the dorsal fin and a round black spot at the base of the tail, sloping snout "
        "with short barbels, translucent fins, the body straight and horizontal, fins spread.",
        "1536x1024"),
    "shrimp": (
        "Strict orthographic LEFT side view (head pointing left) of an Amano shrimp, Caridina multidentata: a slender "
        "freshwater shrimp with a nearly transparent glassy grey-green body, a broken line of small reddish-brown dots "
        "and dashes along each flank and a few dotted bands on the tail, a curved abdomen, a short pointed rostrum, "
        "black eyes, the tail fan closed, the body seen straight from the side and horizontal. Legs folded close "
        "under the body, antennae folded back along the body.",
        "1536x1024"),
    "snail": (
        "Three-quarter view from below and in front of the empty shell of a zebra nerite snail, Neritina natalensis, "
        "showing the round aperture and its smooth pale cream inner lip and shelf, the low rounded dome of the "
        "shell with bold black and golden-olive zebra zigzag stripes radiating from the apex, smooth glossy shell.",
        "1024x1024"),
    # round 4 (critters)
    "seahorse": (
        "Strict orthographic LEFT side view (snout pointing left) of a yellow seahorse, Hippocampus kuda, standing "
        "upright: a horse-like head bent forward at a right angle to the body with a long tubular snout, a small "
        "knobbly coronet on top of the head, a round eye, a deep armoured trunk made of clear bony rings with small "
        "rounded knobs at the ring corners, a pot belly, a small fan-shaped dorsal fin on the back, warm golden "
        "yellow to orange-ochre colouring with faint darker speckles. The ringed tail hangs straight down below the "
        "trunk, tapering, only the very tip curled. Body seen exactly side-on.",
        "1024x1536"),
    "mantis": (
        "Three-quarter view from above and in front (about 40 degrees down, 30 degrees to the side) of a peacock "
        "mantis shrimp, Odontodactylus scyllarus: a long flattened armoured body of overlapping segments, vivid green "
        "shell with orange and turquoise-blue trim on the segment edges, a broad flat tail fan with orange and blue "
        "spines, red-orange walking legs, two folded club-shaped raptorial appendages tucked under the head, two big "
        "stalked eyes on top of the head, short antennae with flat orange-blue antennal scales. Body straight, "
        "symmetric neutral pose, standing on its legs.",
        "1536x1024"),
    "axolotl": (
        "Three-quarter view from above and in front (about 35 degrees down, 30 degrees to the side) of a pink leucistic "
        "axolotl, Ambystoma mexicanum: a soft smooth pale pink body, a broad flat head with a wide gently smiling "
        "mouth, small black eyes, three feathery deep pink-red external gill stalks on each side of the head spread "
        "out, four short stubby legs with small fingers splayed out to the sides, a long flattened tail with a soft "
        "translucent fin along its top and bottom, held straight. Symmetric neutral pose, standing on the ground.",
        "1536x1024"),
}


def cmd_gen(a):
    d = OUT / a.name / "raw"
    d.mkdir(parents=True, exist_ok=True)
    text, size = SUBJECTS[a.name]
    prompt = f"{text} {COMMON}"
    body = {"model": g.IMAGE_MODEL, "prompt": prompt, "size": size, "quality": a.quality, "n": a.n}
    t0 = time.time()
    res = g._req("https://api.openai.com/v1/images/generations", "OPENAI_API_KEY", body)
    files = []
    for i, item in enumerate(res["data"]):
        p = d / f"ref_{a.tag}{i + 1}.png"
        p.write_bytes(base64.b64decode(item["b64_json"]))
        files.append(str(p.relative_to(OUT / a.name)))
    entry = {"name": a.name, "model": g.IMAGE_MODEL, "size": size, "quality": a.quality, "files": files,
             "usage": res.get("usage"), "seconds": round(time.time() - t0, 1), "prompt": prompt,
             "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    g._log_json(OUT / a.name / "prompts.json", entry)
    print(json.dumps({k: entry[k] for k in ("files", "usage", "seconds")}))


def cmd_mesh(a):
    d = OUT / a.name / "mesh"
    d.mkdir(parents=True, exist_ok=True)
    img = OUT / a.name / (a.image or "raw/ref_a1.png")
    body = {"image_url": g._data_uri(img), "ai_model": "meshy-7.1", "should_texture": True, "enable_pbr": True,
            "should_remesh": True, "topology": "triangle", "target_polycount": a.polycount,
            "texture_resolution": "2k", "remove_lighting": True, "target_formats": ["glb", "obj"]}
    res = g._req(f"{g.MESHY}/image-to-3d", "MESHY_API_KEY", body)
    task = {"endpoint": "image-to-3d", "id": res["result"], "image": str(img.name), "time": time.strftime("%Y-%m-%dT%H:%M:%S")}
    g._log_json(d / "meshy_tasks.json", task)
    print("task", task["id"], flush=True)
    poll(a.name, task)


def poll(name, task):
    d = OUT / name / "mesh"
    url = f"{g.MESHY}/{task['endpoint']}/{task['id']}"
    while True:
        t = g._req(url, "MESHY_API_KEY")
        if t["status"] in ("SUCCEEDED", "FAILED", "CANCELED"):
            break
        print("  ", t["status"], t.get("progress"), flush=True)
        time.sleep(15)
    (d / "meshy_result.json").write_text(json.dumps(t, indent=2))
    if t["status"] != "SUCCEEDED":
        sys.exit(f"meshy task {t['status']}: {t.get('task_error')}")
    for fmt, u in (t.get("model_urls") or {}).items():
        if fmt in ("glb", "obj", "mtl"):
            g._download(u, d / "meshy" / f"model.{fmt}")
    for i, tex in enumerate(t.get("texture_urls") or []):
        for k, u in tex.items():
            g._download(u, d / "meshy" / f"tex{i}_{k}.png")
    for k, u in (t.get("thumbnail_urls") or {}).items():
        g._download(u, d / "meshy" / f"thumb_{k}.png")
    print("consumed_credits", t.get("consumed_credits"))


def cmd_fetch(a):
    tasks = json.loads((OUT / a.name / "mesh" / "meshy_tasks.json").read_text())
    poll(a.name, tasks[-1])


def main():
    p = argparse.ArgumentParser()
    sp = p.add_subparsers(dest="cmd", required=True)
    s = sp.add_parser("gen"); s.add_argument("name"); s.add_argument("--quality", default="medium")
    s.add_argument("--n", type=int, default=1); s.add_argument("--tag", default="a"); s.set_defaults(f=cmd_gen)
    s = sp.add_parser("mesh"); s.add_argument("name"); s.add_argument("--image"); s.add_argument("--polycount", type=int, default=30000)
    s.set_defaults(f=cmd_mesh)
    s = sp.add_parser("fetch"); s.add_argument("name"); s.set_defaults(f=cmd_fetch)
    a = p.parse_args()
    a.f(a)


if __name__ == "__main__":
    main()
