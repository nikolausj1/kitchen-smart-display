"""Overlay the predicted door corners (unspool_common camera + door spring) on frames
of the app's recording, and save zoomed corner crops for measuring.

    python3 check_door.py BG_DIR OUT.png frame [frame ...]   (60 fps frames; knock frame from $KNOCK_FRAME, default 84.6 = measured)
"""
import os, sys
import numpy as np
from PIL import Image, ImageDraw
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C

bg, out = sys.argv[1], sys.argv[2]
KNOCK = float(os.environ.get("KNOCK_FRAME", "84.6"))   # measured: see the report
rows = []
for n in map(int, sys.argv[3:]):
    t = (n - KNOCK) / 60.0
    im = Image.open(os.path.join(bg, f"bg_{n}.png")).convert("RGB")
    uv = C.project(C.door_corners(t)) * [1920, 1080]
    crops = []
    for (x, y) in uv:
        c = im.crop((int(x) - 40, int(y) - 40, int(x) + 40, int(y) + 40)).resize((240, 240), Image.NEAREST)
        d = ImageDraw.Draw(c)
        fx, fy = (x - int(x) + 40) * 3, (y - int(y) + 40) * 3
        d.line([fx - 30, fy, fx + 30, fy], fill=(255, 0, 255)); d.line([fx, fy - 30, fx, fy + 30], fill=(255, 0, 255))
        d.text((4, 4), f"{n} open={C.door_open(t):.3f}", fill=(255, 0, 255))
        crops.append(c)
    row = Image.new("RGB", (960, 240))
    for k, c in enumerate(crops):
        row.paste(c, (k * 240, 0))
    rows.append(row)
    print(n, f"t={t:.3f} open={C.door_open(t):.3f}", np.round(uv, 1).tolist())
sheet = Image.new("RGB", (960, 240 * len(rows)))
for k, r in enumerate(rows):
    sheet.paste(r, (0, 240 * k))
sheet.save(out)
