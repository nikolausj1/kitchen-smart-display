"""Quick software preview of the tape sim (no Blender): ribbon quads + pencil over the plate.

    python3 preview2d.py SIM_DIR PLATE OUT.png t1 t2 ...
"""
import os, sys
import numpy as np
from PIL import Image, ImageDraw
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
import unspool_common as C
import sim_tape as S

def main():
    sim, plate, out = sys.argv[1:4]
    ts = [float(a) for a in sys.argv[4:]]
    z = np.load(os.path.join(sim, 'tape_sim.npz'))
    P, D = z['P'], z['D']
    W, H = 1920, 1080
    base = Image.open(plate).convert('RGB').resize((W, H))
    L = S.normalize(np.array([-0.35, -0.8, 0.5]))
    tiles = []
    for t in ts:
        f = min(int(round(t * C.FPS)), C.N_FRAMES - 1)
        Pu = S.catmull(P[f:f+1].astype(float), 2)[0]; Du = S.catmull(D[f:f+1].astype(float), 2)[0]
        T = S.normalize(np.gradient(Pu, axis=0)); Du = S.normalize(Du - T*np.sum(Du*T,-1,keepdims=True))
        A = Pu - Du*1.9; B = Pu + Du*1.9
        Nrm = np.cross(T, Du)
        im = base.copy(); dr = ImageDraw.Draw(im, 'RGBA')
        # shadows: project along the light onto y=0
        ld = -L
        def shadow(p):
            k = np.maximum(-p[...,1], 0) / ld[1]
            return p + ld * k[..., None]
        sa, sb = shadow(A), shadow(B)
        for arr in ((sa, sb),):
            ua, ub = C.project(arr[0]), C.project(arr[1])
            for i in range(len(Pu)-1):
                if Pu[i,1] > 0 and Pu[i+1,1] > 0: continue
                poly = [tuple(ua[i]*[W,H]), tuple(ub[i]*[W,H]), tuple(ub[i+1]*[W,H]), tuple(ua[i+1]*[W,H])]
                dr.polygon(poly, fill=(0,0,0,70))
        ua, ub = C.project(A), C.project(B)
        order = np.argsort(-Pu[:-1,1])
        for i in order:
            if Pu[i,1] > 1.0 and Pu[i+1,1] > 1.0: continue
            n = Nrm[i]; front = n[1] < 0
            nn = n if front else -n
            lam = max(0.0, float(nn @ L))
            spec = max(0.0, float(nn @ S.normalize(L + np.array([0,-1.0,0]))))**30
            col = np.array([60,32,18]) if front else np.array([105,62,36])
            c = np.clip(col*(0.35+0.9*lam) + 255*spec*(0.8 if front else 0.3), 0, 255).astype(int)
            poly = [tuple(ua[i]*[W,H]), tuple(ub[i]*[W,H]), tuple(ub[i+1]*[W,H]), tuple(ua[i+1]*[W,H])]
            dr.polygon(poly, fill=tuple(c)+(255,))
        vis, m = C.pencil_matrix(f / C.FPS)
        if vis:
            tip = m[:3,3]; ax = m[:3,2]
            pts = C.project(np.array([tip + ax*s for s in (0, 20, C.PEN_LEN)]))*[W,H]
            dr.line([tuple(pts[0]), tuple(pts[1])], fill=(200,160,110,255), width=3)
            dr.line([tuple(pts[1]), tuple(pts[2])], fill=(240,190,20,255), width=int(7*7.73/2))
            # spin marker
            mk = C.project(np.array([tip + ax*80 + m[:3,0]*4.2]))[0]*[W,H]
            dr.ellipse([mk[0]-3,mk[1]-3,mk[0]+3,mk[1]+3], fill=(0,90,0,255))
        dr.text((490,390), f't={t:.2f}s f={f}', fill=(255,0,0,255))
        tiles.append(im.crop((380, 380, 1560, 1080)))
    cols = 3; rows = (len(tiles)+cols-1)//cols; TW, TH = tiles[0].size
    sheet = Image.new('RGB', (cols*TW, rows*TH))
    for k, im in enumerate(tiles): sheet.paste(im, ((k%cols)*TW, (k//cols)*TH))
    sheet = sheet.resize((sheet.width//2, sheet.height//2))
    sheet.save(out)
main()
