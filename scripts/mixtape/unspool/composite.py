"""Composite overlay frames over the plate; build preview.mp4 and the contact sheet.

    python3 composite.py PLATE FRAMES_DIR OUT_DIR [--sheet-only] [--frames a,b,c] [--clean]

--clean first rewrites the overlay frames in place: alpha <= 3/255 (denoiser speckle on
the shadow catchers) becomes 0, and frames outside the gag (t < 0.12 s, t > 9.7 s) are
made fully transparent.
"""
import os, sys, subprocess
import numpy as np
from PIL import Image, ImageDraw

def comp(plate, fpath):
    fg = Image.open(fpath).convert("RGBA")
    if fg.size != plate.size:
        fg = fg.resize(plate.size, Image.LANCZOS)
    a = np.asarray(fg, np.float32) / 255.0
    b = np.asarray(plate, np.float32) / 255.0
    out = a[..., :3] * a[..., 3:4] + b * (1 - a[..., 3:4])
    return Image.fromarray((out * 255 + 0.5).astype(np.uint8))

def main():
    plate_p, fdir, odir = sys.argv[1:4]
    plate = Image.open(plate_p).convert("RGB").resize((1920, 1080), Image.LANCZOS)
    os.makedirs(odir, exist_ok=True)
    if "--clean" in sys.argv:
        for f in range(315):
            p = os.path.join(fdir, f"f_{f:04d}.png")
            a = np.array(Image.open(p).convert("RGBA"))
            if f / 30 < 0.12 or f / 30 > 9.7:
                a[:] = 0
            else:
                a[a[..., 3] <= 3] = 0
            Image.fromarray(a).save(p, optimize=True)
    sheet_ts = [0.4, 0.8, 2.5, 4.9, 6.0, 7.5, 8.6, 9.3]
    if "--frames" in sys.argv:
        fl = [int(x) for x in sys.argv[sys.argv.index("--frames") + 1].split(",")]
        sheet_ts = [f / 30 for f in fl]
    if "--sheet-only" not in sys.argv:
        cdir = os.path.join(odir, "_comp")
        os.makedirs(cdir, exist_ok=True)
        for f in range(315):
            comp(plate, os.path.join(fdir, f"f_{f:04d}.png")).save(os.path.join(cdir, f"c_{f:04d}.png"))
        subprocess.run(["/opt/homebrew/bin/ffmpeg", "-y", "-loglevel", "error", "-framerate", "30",
                        "-i", os.path.join(cdir, "c_%04d.png"), "-c:v", "libx264", "-pix_fmt", "yuv420p",
                        "-crf", "16", "-preset", "slow", os.path.join(odir, "preview.mp4")], check=True)
    tiles = []
    for t in sheet_ts:
        f = int(round(t * 30))
        im = comp(plate, os.path.join(fdir, f"f_{f:04d}.png")).resize((960, 540), Image.LANCZOS)
        d = ImageDraw.Draw(im)
        d.rectangle([0, 0, 150, 30], fill=(0, 0, 0))
        d.text((8, 8), f"t = {t:.1f} s  (f {f})", fill=(255, 255, 255))
        tiles.append(im)
    cols = 4
    rows = (len(tiles) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * 960, rows * 540))
    for k, im in enumerate(tiles):
        sheet.paste(im, ((k % cols) * 960, (k // cols) * 540))
    sheet.save(os.path.join(odir, "sheet.png" if "--frames" not in sys.argv else "sheet_test.png"))

main()
