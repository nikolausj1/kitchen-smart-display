"""Bake a soft 2D tape shadow under the overlay frames (straight-alpha RGBA PNGs).
Tape = opaque dark pixels; the pencil (bright) and the rendered catcher shadows (low alpha) are left out.
Two layers: near surfaces (pocket, cassette, door) tight; faceplate and keys below the door wider and softer."""
import sys, os, numpy as np
from PIL import Image, ImageFilter
src, dst = sys.argv[1], sys.argv[2]
first = int(sys.argv[3]) if len(sys.argv) > 3 else 0
GRADE = float(os.environ.get('TAPE_GRADE', '0.72'))
os.makedirs(dst, exist_ok=True)
H, W = 1080, 1920
yy = np.arange(H, dtype=np.float32)[:, None]
far_w = np.clip((yy - 735.0) / 40.0, 0, 1)          # 0 above the door hinge line, 1 on the faceplate below it
far_w = np.repeat(far_w, W, axis=1)
def shifted_blur(m, dx, dy, sigma):
    im = Image.fromarray((m * 255).astype(np.uint8))
    im = im.filter(ImageFilter.GaussianBlur(sigma))
    a = np.asarray(im, dtype=np.float32) / 255.0
    out = np.zeros_like(a)
    out[dy:, dx:] = a[:H - dy, :W - dx]
    return out
for name in sorted(os.listdir(src)):
    if not name.endswith('.png'): continue
    idx = int(name.split('_')[1].split('.')[0])
    im = np.asarray(Image.open(os.path.join(src, name)).convert('RGBA'), dtype=np.float32) / 255.0
    rgb, a = im[..., :3], im[..., 3]
    if idx < first or a.max() < 0.02:
        Image.open(os.path.join(src, name)).save(os.path.join(dst, name)); continue
    tape = ((a > 0.6) & (rgb.max(axis=2) < 0.42)).astype(np.float32)
    # grade: take the tape's dark tones down, leave its glints and the pencil alone
    v = rgb.max(axis=2)
    t = np.clip((v - 0.30) / 0.25, 0, 1); t = t * t * (3 - 2 * t)
    rgb = rgb * (GRADE + (1 - GRADE) * t)[..., None]
    near = shifted_blur(tape, 7, 16, 7) * 0.34
    far = shifted_blur(tape, 16, 46, 17) * 0.36
    sh = near * (1 - far_w) + far * far_w
    sh = np.clip(sh, 0, 0.42)
    # shadow goes under the overlay: out = overlay over (black with alpha sh)
    oa = a + (1 - a) * sh
    orgb = np.where(oa[..., None] > 1e-6, rgb * a[..., None] / np.maximum(oa[..., None], 1e-6), 0)
    out = np.dstack([orgb, oa])
    Image.fromarray((np.clip(out, 0, 1) * 255 + 0.5).astype(np.uint8), 'RGBA').save(os.path.join(dst, name))
print('done', dst)
