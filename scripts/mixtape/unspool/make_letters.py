"""Bake the pencil lettering mask for render_unspool.py (system python, Pillow).

    python3 make_letters.py SIM_DIR      -> SIM_DIR/letters_mask.npy (rows bottom-up)
u (columns) runs along the pencil 0..PEN_LEN mm from the tip; v (rows) is the angle
around it, the +X facet centred at v = 0.5, the facet at +120 deg at v = 0.833.
"""
import os, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C

W, H = 4096, 768
img = Image.new("L", (W, H), 0)
def put(text, z0, z1, v, height_mm, font_path="/System/Library/Fonts/Supplemental/Arial Bold.ttf"):
    px_per_mm = W / 170.0   # render_unspool maps 0..170 mm along the pencil onto the mask
    r_in = C.PEN_RADIUS * np.cos(np.pi / 6)
    ang = height_mm / r_in                      # facet-approx angle span
    th = int(ang / (2 * np.pi) * H)
    tw = int((z1 - z0) * px_per_mm)
    font = ImageFont.truetype(font_path, 200)
    bbox = font.getbbox(text)
    tmp = Image.new("L", (bbox[2] - bbox[0] + 20, bbox[3] - bbox[1] + 20), 0)
    ImageDraw.Draw(tmp).text((10 - bbox[0], 10 - bbox[1]), text, fill=255, font=font)
    scale = th / tmp.height
    w2 = min(tw, int(tmp.width * scale))
    tmp = tmp.resize((w2, th), Image.LANCZOS)
    x = int(z0 * px_per_mm)
    y = int((1 - v) * H) - th // 2              # image rows top-down
    img.paste(tmp, (x, y), tmp)
put("NIKOLAUS  •  No. 2  •  HB", 28, 84, 0.5, 2.4)
put("2 HB", 70, 86, 0.8333, 2.3)
m = np.asarray(img, np.float32) / 255.0   # rows read bottom-up in Blender; this un-mirrors the facet text
np.save(os.path.join(sys.argv[1], "letters_mask.npy"), m.astype(np.float16))
img.save(os.path.join(sys.argv[1], "letters_preview.png"))
