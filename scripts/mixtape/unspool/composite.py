"""Composite overlay frames over the app's recording (background-noribbon.mp4).

    python3 composite.py stills VIDEO FRAMES_DIR OUT_DIR t1 t2 ...  -> look_tXX.png + sheet.jpg
    python3 composite.py crop   VIDEO FRAMES_DIR OUT.png t x0 y0 x1 y1 [zoom]
    python3 composite.py clean  FRAMES_DIR       (alpha <= 3/255 -> 0; frames outside
                                                  0.12..9.7 s fully clear)

The overlay's frame N is t = N / 30 s after the knock. In background-noribbon.mp4
the knock is at 1.41 s (measured from the door's motion; see the report), so the
matching video frame is round((KNOCK_S + t) * 60). Override with KNOCK_S.
For a motion check use ffmpeg directly (see the report for the command).
"""
import os
import subprocess
import sys

import numpy as np
from PIL import Image, ImageDraw

KNOCK = float(os.environ.get("KNOCK_S", "1.41"))
FFMPEG = "/opt/homebrew/bin/ffmpeg"


def bg_frame(video, t, cache):
    n = int(round((KNOCK + t) * 60))
    p = os.path.join(cache, f"bg_{n}.png")
    if not os.path.exists(p):
        os.makedirs(cache, exist_ok=True)
        subprocess.run([FFMPEG, "-v", "error", "-y", "-i", video, "-vf", f"select=eq(n\\,{n})",
                        "-vframes", "1", p], check=True)
    return Image.open(p).convert("RGB")


def comp(bg, fpath):
    fg = Image.open(fpath).convert("RGBA")
    if fg.size != bg.size:
        fg = fg.resize(bg.size, Image.LANCZOS)
    a = np.asarray(fg, np.float32) / 255.0
    b = np.asarray(bg, np.float32) / 255.0
    out = a[..., :3] * a[..., 3:4] + b * (1 - a[..., 3:4])
    return Image.fromarray((out * 255 + 0.5).astype(np.uint8))


def main():
    mode = sys.argv[1]
    if mode == "clean":
        fdir = sys.argv[2]
        for name in sorted(os.listdir(fdir)):
            if not name.startswith("f_"):
                continue
            f = int(name[2:6])
            p = os.path.join(fdir, name)
            a = np.array(Image.open(p).convert("RGBA"))
            if f / 30 < 0.12 or f / 30 > 9.7:
                a[:] = 0
            else:
                a[a[..., 3] <= 3] = 0
            Image.fromarray(a).save(p, optimize=True)
        return
    video, fdir = sys.argv[2], sys.argv[3]
    cache = os.path.join(os.path.dirname(os.path.abspath(fdir)), "bgcache")
    if mode == "stills":
        odir = sys.argv[4]
        ts = [float(v) for v in sys.argv[5:]]
        os.makedirs(odir, exist_ok=True)
        tiles = []
        for t in ts:
            f = int(round(t * 30))
            im = comp(bg_frame(video, t, cache), os.path.join(fdir, f"f_{f:04d}.png"))
            im.save(os.path.join(odir, f"look_t{t:.1f}.png"))
            th = im.resize((960, 540), Image.LANCZOS)
            d = ImageDraw.Draw(th)
            d.rectangle([0, 0, 130, 24], fill=(0, 0, 0))
            d.text((8, 6), f"t = {t:.1f} s (f {f})", fill=(255, 255, 255))
            tiles.append(th)
        cols = 3
        rows = (len(tiles) + cols - 1) // cols
        sheet = Image.new("RGB", (cols * 960, rows * 540))
        for k, im in enumerate(tiles):
            sheet.paste(im, ((k % cols) * 960, (k // cols) * 540))
        sheet.save(os.path.join(odir, "sheet.jpg"), quality=90)
    elif mode == "crop":
        out = sys.argv[4]
        t = float(sys.argv[5])
        x0, y0, x1, y1 = map(int, sys.argv[6:10])
        zoom = float(sys.argv[10]) if len(sys.argv) > 10 else 2.0
        f = int(round(t * 30))
        im = comp(bg_frame(video, t, cache), os.path.join(fdir, f"f_{f:04d}.png")).crop((x0, y0, x1, y1))
        im.resize((int((x1 - x0) * zoom), int((y1 - y0) * zoom)), Image.LANCZOS).save(out)


main()
