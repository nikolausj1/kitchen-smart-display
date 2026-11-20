import sys, numpy as np, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import unspool_common as C
z = np.load(sys.argv[1] + '/tape_sim.npz'); P = z['P']
for t in [0.3, 0.6, 1.0, 1.5, 2.5, 4.0, 6.0, 8.0]:
    f = int(t * 30); p = P[f]; m = p[:, 1] < 0
    uv = C.project(p[m])
    print(f"t={t}: n_vis={m.sum()} u {uv[:,0].min():.2f}-{uv[:,0].max():.2f} (q10-90 {np.quantile(uv[:,0],.1):.2f}-{np.quantile(uv[:,0],.9):.2f}) v {uv[:,1].min():.2f}-{uv[:,1].max():.2f} (q {np.quantile(uv[:,1],.1):.2f}-{np.quantile(uv[:,1],.9):.2f}) y {p[m,1].min():.0f}..{p[m,1].max():.0f}")
