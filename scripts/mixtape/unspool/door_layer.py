"""Bake the app's door (glass + frame) as it is drawn at each frame, 1920x1080 RGBA.

    python3 door_layer.py OUT_DIR [--frames a:b:step]

The app draws door_glass.png and door_frame.png (tvos/Resources/Mixtape/deck/) as
full-frame layers, darkened by brightness(-0.18 * open) and tilted with
rotation3DEffect about the hinge (MixtapeView.doorLayers). The same homography is
rebuilt here from unspool_common's door model. render_unspool.py uses these images
inside the tape shader: tape behind the door is shown as (1 - a) * tape + a * door,
so the overlay already carries the plastic over the tape where the app's door
would be drawn on top of it. (The specular sweep and the 0.6 mm edge strip are
left out.)
"""
import os
import sys

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unspool_common as C  # noqa: E402

DECK = os.path.abspath(os.path.join(HERE, "..", "..", "..", "tvos", "Resources", "Mixtape", "deck"))


def homography(src, dst):
    A = []
    for (x, y), (u, v) in zip(src, dst):
        A.append([x, y, 1, 0, 0, 0, -u * x, -u * y, -u])
        A.append([0, 0, 0, x, y, 1, -v * x, -v * y, -v])
    _, _, vt = np.linalg.svd(np.array(A, float))
    h = vt[-1].reshape(3, 3)
    return h / h[2, 2]


def door_layer(t, glass, frame, size=(1920, 1080)):
    W, H = size
    x, y, w, h = C.DOOR_UV
    src = np.array([[x, C.DOOR_HINGE_V], [x + w, C.DOOR_HINGE_V], [x + w, y], [x, y]]) * [W, H]
    dst = C.project(C.door_corners(t)) * [W, H]
    hm = homography(dst, src)              # output pixel -> source pixel (PIL wants this)
    coeffs = (hm / hm[2, 2]).ravel()[:8]
    op = C.door_open(t)
    out = Image.new("RGBA", size, (0, 0, 0, 0))
    for layer in (glass, frame):
        a = np.asarray(layer, np.float32) / 255.0
        a[..., :3] = np.clip(a[..., :3] - 0.18 * op, 0, 1)
        img = Image.fromarray((a * 255 + 0.5).astype(np.uint8), "RGBA")
        warped = img.transform(size, Image.PERSPECTIVE, coeffs, Image.BICUBIC)
        out = Image.alpha_composite(out, warped)
    return out


def main():
    out_dir = sys.argv[1]
    fr = [int(v) for v in sys.argv[sys.argv.index("--frames") + 1].split(":")] if "--frames" in sys.argv \
        else [0, C.N_FRAMES, 1]
    os.makedirs(out_dir, exist_ok=True)
    glass = Image.open(os.path.join(DECK, "door_glass.png")).convert("RGBA").resize((1920, 1080), Image.LANCZOS)
    frame = Image.open(os.path.join(DECK, "door_frame.png")).convert("RGBA").resize((1920, 1080), Image.LANCZOS)
    for f in range(*fr):
        door_layer(f / C.FPS, glass, frame).save(os.path.join(out_dir, f"g_{f:04d}.png"))
    print("door layers", fr, "->", out_dir)


if __name__ == "__main__":
    main()
