import Foundation
import SceneKit
import simd

// The puffer's swim shader: its own geometry modifier (the shared FishSwimShader is built around a
// tail-driven wave; a puffer's body stays still while its fins work), in the shared model space and
// with the shared uniform names, so the same CPU code can drive either:
//
//   fs_wave  phase, amplitude, wave number, caudal lag   the tail-burst body wave (rear third only)
//   fs_bend  spine curvature, -, median-fin phase, caudal spread (0 folded ... 1 fanned)
//   fs_fins  right and left pectoral base angle (0 folded back, pi/2 straight out), breath, gape
//   fs_life  eye yaw (+ forward), eye pitch (+ up), INFLATE 0...1, (w left to the angelfish)
//   pf_fin   median-fin flap amplitude (rad), caudal rudder yaw (rad), caudal flutter, -
//   pf_pec   right and left pectoral beat phase, right and left beat amplitude (rad)
//
// Each eye is its own element and material, so each gets its own fs_life.xy: the eyes swivel
// independently.
//
// Per vertex: (1) the part's pose (pectoral fanning with a ripple running down the fan, dorsal and
// anal flapping together to one side, the caudal rudder and fold, the eye turning in its socket); (2)
// inflation: the body pushed out toward an ellipsoid (belly and flanks most, head and peduncle
// least), fins and eyes carried out with the skin they sit on; (3) the spine arc and the rear-only body
// wave (adapted, with permission, from the KSK BAITS Bass Aquarium by kskbaits, as in FishSwimShader).

enum PufferPart: Int { case body = 0, fins = 1, pectoral = 2, eye = 4 }

struct PufferShaderConstants {
    var bodyFrac: Float
    var pivot: Float
    var mouthS: Float
    var gillS: Float
    /// Eye centre (s, h, |z|) and radius.
    var eye: SIMD4<Float>
    /// Pectoral hinge (s, h, |z|).
    var pecHinge: SIMD3<Float>
    /// Dorsal and anal: base height (TL) and the s range of the base.
    var dorsal: SIMD3<Float>
    var anal: SIMD3<Float>
    /// Inflation ellipsoid: centre s, half length, radius, axis height.
    var inflate: SIMD4<Float>
    /// Method C fins are closed slabs: squeeze the caudal toward the midline.
    var tailFlatten: Float = 1
    /// Ring body: pull the tip of the snout back into a blunt beak (the outline ends in a point).
    var bluntNose: Float = 0
    /// Inflated radius bias (fraction): the flank patch over the mesh's fin opening swells a hair proud of
    /// the mesh, or the two coincide on the ball and the opening's edges show through as dark ticks.
    var inflateBias: Float = 0
}

enum PufferShader {
    private static func f(_ v: Float) -> String { String(format: "%.5f", v) }

    /// Functions at global scope (before #pragma arguments).
    static func functions(_ c: PufferShaderConstants) -> String {
        """
        float pf_smax(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return max(a, b) + h * h * k * 0.25; }
        // inflated position of a section point: d = (y - axis, z), returns the new d
        float2 pf_inflateYZ(float s0, float2 d, float infl) {
            float q = (s0 - \(f(c.inflate.x))) / \(f(c.inflate.y));
            float prof = sqrt(max(0.0, 1.0 - q * q));
            float r = length(d);
            float2 dir = r > 1e-5 ? d / r : float2(-1.0, 0.0);
            float R = \(f(c.inflate.z * (1 + c.inflateBias))) * prof * (1.0 - 0.10 * dir.x);
            float rt = pf_smax(r, R, 0.035);
            return dir * mix(r, rt, infl);
        }
        // the prickles of an inflated puffer: a jittered cell pattern over the swollen body in (s, angle round
        // the axis * a fixed radius), so the geometry's bumps and the surface's prickle normals line up.
        // Returns (distance from the cell's prickle in cells, the offset in cells (s, around)).
        float3 pf_prickle(float s0, float th) {
            // staggered rows, jittered, each prickle its own size; the bump stays inside its cell (no seams)
            float2 g = float2(s0 / 0.026, th * \(f(c.inflate.z)) / 0.026);
            g.y += 0.5 * fmod(abs(floor(g.x)), 2.0);
            float2 ci = floor(g);
            float2 jit = fract(sin(float2(dot(ci, float2(127.1, 311.7)), dot(ci, float2(269.5, 183.3)))) * 43758.5453) - 0.5;
            float sz = 0.75 + 0.5 * fract(jit.x * 17.3 + jit.y * 5.1);
            float2 dd = (fract(g) - 0.5 - jit * 0.3) / sz;
            return float3(length(dd), dd);
        }
        // displacement of the skin at a section point (y, z)
        float2 pf_inflateShift(float s0, float2 yz, float infl) {
            float2 d = float2(yz.x - \(f(c.inflate.w)), yz.y);
            return pf_inflateYZ(s0, d, infl) - d;
        }
        """
    }

    static func geometry(_ c: PufferShaderConstants, part: PufferPart, tangent: Bool) -> String {
        let bf = c.bodyFrac
        var pre = ""
        switch part {
        case .pectoral:
            // The fan is built folded back along the flank (pose angle 0) in a vertical plane, with
            // texcoord (t along the base from the lower ray, r out along the rays).
            pre = """
            {
                float side = p.z >= 0.0 ? 1.0 : -1.0;
                float3 H = float3(\(f(0.5 - c.pecHinge.x)), \(f(c.pecHinge.y)), side * \(f(c.pecHinge.z)));
                float2 tr = _geometry.texcoords[0];
                float base = side > 0.0 ? fs_fins.x : fs_fins.y;
                float ph = side > 0.0 ? pf_pec.x : pf_pec.y;
                float amp = side > 0.0 ? pf_pec.z : pf_pec.w;
                // a ripple runs down the fan from the upper rays to the lower, and the membrane lags the
                // stroke toward its edge (the fin cups)
                float wv = ph - (1.0 - tr.x) * 1.8;
                float ang = base + amp * sin(wv) * (0.45 + 0.55 * tr.y) + amp * 0.3 * cos(wv) * tr.y * tr.y;
                float3 q = p - H;
                float a = side * ang;
                float ca = cos(a), sa = sin(a);
                q = float3(q.x * ca + q.z * sa, q.y, -q.x * sa + q.z * ca);
                n = float3(n.x * ca + n.z * sa, n.y, -n.x * sa + n.z * ca);
                p = H + q;
                // carried out with the swelling flank, and splayed wider
                float2 sh = pf_inflateShift(\(f(c.pecHinge.x)), float2(H.y, H.z), fs_life.z);
                p.y += sh.x; p.z += sh.y;
            }
            """
        case .eye:
            pre = """
            {
                float side = p.z >= 0.0 ? 1.0 : -1.0;
                float3 E = float3(\(f(0.5 - c.eye.x)), \(f(c.eye.y)), side * \(f(c.eye.z)));
                float be = side * fs_life.y;   // pitch, + up
                float al = side * fs_life.x;   // yaw, + forward
                float3 q = p - E;
                float cp = cos(be), sp = sin(be);
                q = float3(q.x, q.y * cp + q.z * sp, -q.y * sp + q.z * cp);
                n = float3(n.x, n.y * cp + n.z * sp, -n.y * sp + n.z * cp);
                float cy = cos(al), sy = sin(al);
                q = float3(q.x * cy + q.z * sy, q.y, -q.x * sy + q.z * cy);
                n = float3(n.x * cy + n.z * sy, n.y, -n.x * sy + n.z * cy);
                p = E + q;
                float2 sh = pf_inflateShift(\(f(c.eye.x)), float2(E.y, E.z), fs_life.z);
                p.y += sh.x; p.z += sh.y;
            }
            """
        case .fins:
            pre = """
            {
                float s0 = 0.5 - p.x;
                if (s0 > \(f(bf - 0.035))) {
                    // caudal: folded (rays closed toward the midline) when idle, fanned in a burst; a
                    // rudder about the tail base; the free edge flutters a little
                    float dd = max(0.0, s0 - \(f(bf - 0.035)));
                    float k = clamp(dd / 0.16, 0.0, 1.0);
                    p.y *= mix(1.0, 0.5 + 0.5 * fs_bend.w, k);
                    p.z *= mix(1.0, \(f(c.tailFlatten)), smoothstep(0.0, 0.03, dd));
                    float ry = pf_fin.y * smoothstep(0.0, 0.05, dd);
                    float cr = cos(ry), sr = sin(ry);
                    float3 q = float3(p.x - \(f(0.5 - bf + 0.035)), p.y, p.z);
                    q = float3(q.x * cr + q.z * sr, q.y, -q.x * sr + q.z * cr);
                    n = float3(n.x * cr + n.z * sr, n.y, -n.x * sr + n.z * cr);
                    p = float3(q.x + \(f(0.5 - bf + 0.035)), q.y, q.z);
                    p.z += sin(fs_bend.z * 0.6 - dd * 30.0) * dd * dd * pf_fin.z;
                } else {
                    // dorsal and anal: flap side to side together (both to the same side), the wave
                    // running back along the fin, the free edge lagging
                    float up = p.y > 0.0 ? 1.0 : -1.0;
                    float3 B = up > 0.0 ? float3(\(f(c.dorsal.x)), \(f(c.dorsal.y)), \(f(c.dorsal.z)))
                                        : float3(\(f(c.anal.x)), \(f(c.anal.y)), \(f(c.anal.z)));
                    float t = clamp((s0 - B.y) / max(1e-3, B.z - B.y), 0.0, 1.2);
                    float rr = max(0.0, (p.y - B.x) * up);
                    float r = clamp(rr / 0.07, 0.0, 1.0);
                    float phi = pf_fin.x * (sin(fs_bend.z - t * 1.7) * (0.55 + 0.45 * r) + 0.35 * cos(fs_bend.z - t * 1.7) * r * r);
                    float th = up * phi * smoothstep(0.0, 0.008, rr);
                    float ct = cos(th), st = sin(th);
                    float2 q = float2(p.y - B.x, p.z);
                    q = float2(q.x * ct - q.y * st, q.x * st + q.y * ct);
                    p.y = B.x + q.x; p.z = q.y;
                    n = float3(n.x, n.y * ct - n.z * st, n.y * st + n.z * ct);
                    // carried out by the swelling back or belly
                    float2 sh = pf_inflateShift(clamp(s0, B.y, B.z), float2(B.x, 0.0), fs_life.z);
                    p.y += sh.x;
                }
            }
            """
        case .body:
            pre = """
            {
                float s0 = 0.5 - p.x;
                // a blunt beak: the rings of the snout tip crowd back
                float bn = \(f(c.bluntNose));
                if (bn > 0.0 && s0 < 0.035) { float u = 1.0 - s0 / 0.035; s0 += bn * u * u; p.x = 0.5 - s0; }
                // the gill opening (a small slit in front of the pectoral) pulses with each breath
                float g = smoothstep(\(f(c.gillS - 0.03)), \(f(c.gillS)), s0) * (1.0 - smoothstep(\(f(c.gillS)), \(f(c.gillS + 0.01)), s0));
                float flank = smoothstep(0.3, 0.8, abs(n.z));
                p.z += sign(p.z) * g * flank * fs_fins.z * 0.002;
                // the beak opens a little (breathing, a peck)
                float m = 1.0 - smoothstep(0.0, \(f(c.mouthS)), s0);
                if (p.y < -0.002) { p.y -= m * fs_fins.w * 0.010; }
                p.z *= mix(1.0, \(f(c.tailFlatten)), smoothstep(\(f(bf + 0.005)), \(f(bf + 0.05)), s0));
                // inflation: out toward the ellipsoid, the normal following the new surface
                float infl = fs_life.z;
                if (infl > 0.0005) {
                    float2 d = float2(p.y - \(f(c.inflate.w)), p.z);
                    float2 dn = pf_inflateYZ(s0, d, infl);
                    float grow = length(dn) - length(d);
                    p.y = \(f(c.inflate.w)) + dn.x; p.z = dn.y;
                    float qs = s0 - \(f(c.inflate.x));
                    float3 ne = normalize(float3(-qs / \(f(c.inflate.y * c.inflate.y)), dn.x / \(f(c.inflate.z * c.inflate.z)), dn.y / \(f(c.inflate.z * c.inflate.z))));
                    n = normalize(mix(n, ne, clamp(grow / 0.025, 0.0, 1.0) * 0.85));
                    // the stretched skin rises in little bumps, each carrying a prickle (more on the belly and
                    // the lower flanks), so the outline of the ball goes faintly bristly
                    float zq = (s0 - \(f(c.inflate.x))) / \(f(c.inflate.y));
                    float zone = clamp(1.0 - zq * zq, 0.0, 1.0);
                    float th = atan2(dn.y, dn.x);
                    float3 pk = pf_prickle(s0, th);
                    float bump = pow(clamp(1.0 - pk.x / 0.34, 0.0, 1.0), 2.0);
                    float belly = smoothstep(0.4, -0.7, cos(th));
                    float wB = smoothstep(0.4, 0.95, infl) * smoothstep(0.1, 0.6, zone) * (0.45 + 0.55 * belly);
                    float2 rd = normalize(dn + float2(1e-5, 0.0));
                    p.y += rd.x * bump * 0.0042 * wB; p.z += rd.y * bump * 0.0042 * wB;
                    // owner, round 4: real spines. Spine vertices carry uv.y 3 (base) to 4 (tip) and their length in
                    // uv.x; they lie collapsed under the skin until the ball is nearly full, then stand out along the
                    // swollen surface's normal, raked back while they rise and fold back as it deflates
                    float2 suv = _geometry.texcoords[0];
                    if (suv.y > 2.5) {
                        float tip = clamp(suv.y - 3.0, 0.0, 1.0);
                        float rise = smoothstep(0.45, 0.92, infl);
                        float stand = smoothstep(0.8, 1.0, infl);
                        float3 dir = normalize(float3(ne.x, ne.y, ne.z) + float3(1.4 * (1.0 - stand), 0.0, 0.0));
                        p += dir * tip * suv.x * rise * (0.55 + 0.45 * smoothstep(0.1, 0.5, zone));
                    }
                }
            }
            """
        }

        let tangentLine = tangent ? """
            {
                float3 tg = _geometry.tangent.xyz;
                _geometry.tangent.xyz = float3(tg.x * cs + tg.z * sn, tg.y, -tg.x * sn + tg.z * cs);
            }
            """ : ""

        return functions(c) + "\n" + """
        #pragma arguments
        float4 fs_wave;
        float4 fs_bend;
        float4 fs_fins;
        float4 fs_life;
        float4 pf_fin;
        float4 pf_pec;

        #pragma body
        float3 p = _geometry.position.xyz;
        float3 n = _geometry.normal;
        """ + "\n" + pre + "\n" + """
        float s = 0.5 - p.x;
        // the tail-burst wave: only the rear third bends, the caudal lags behind
        float A = fs_wave.y, k = fs_wave.z;
        float env = smoothstep(0.42, 1.0, s); env = env * env;
        float s2 = s + 0.01;
        float env2 = smoothstep(0.42, 1.0, s2); env2 = env2 * env2;
        float lag = fs_wave.w * smoothstep(\(f(bf - 0.05)), 1.0, s);
        float lag2 = fs_wave.w * smoothstep(\(f(bf - 0.05)), 1.0, s2);
        float w = A * env * sin(k * s - fs_wave.x - lag);
        float w2 = A * env2 * sin(k * s2 - fs_wave.x - lag2);
        float dw = (w2 - w) / 0.01;
        // spine: circular arc about the pivot, exact in length
        float kap = fs_bend.x;
        float d = s - \(f(c.pivot));
        float ph = kap * d;
        float2 P;
        if (abs(kap) > 1e-3) { P = float2(-sin(ph) / kap, (1.0 - cos(ph)) / kap); }
        else { P = float2(-d + kap * kap * d * d * d / 6.0, 0.5 * kap * d * d); }
        float psi = ph + atan(dw);
        float cs = cos(psi), sn = sin(psi);
        float2 Ln = float2(sin(ph), cos(ph));
        float xo = \(f(0.5 - c.pivot)) + P.x + w * Ln.x + p.z * sn;
        float zo = P.y + w * Ln.y + p.z * cs;
        _geometry.position.xyz = float3(xo, p.y, zo);
        _geometry.normal = float3(n.x * cs + n.z * sn, n.y, -n.x * sn + n.z * cs);
        """ + "\n" + tangentLine
    }

    /// Skin surface: scaleless, slightly velvety skin with a soft sheen; while inflated the stretched skin
    /// pales (the maze thins over the belly and flanks) and goes glossier, and tiny spines rise on the
    /// belly. Works from the deformed model-space position, so it is the same for every method.
    static func skinSurface(_ c: PufferShaderConstants) -> String {
        """
        float3 pf_prickleS(float s0, float th) {
            // staggered rows, jittered, each prickle its own size; the bump stays inside its cell (no seams)
            float2 g = float2(s0 / 0.026, th * \(f(c.inflate.z)) / 0.026);
            g.y += 0.5 * fmod(abs(floor(g.x)), 2.0);
            float2 ci = floor(g);
            float2 jit = fract(sin(float2(dot(ci, float2(127.1, 311.7)), dot(ci, float2(269.5, 183.3)))) * 43758.5453) - 0.5;
            float sz = 0.75 + 0.5 * fract(jit.x * 17.3 + jit.y * 5.1);
            float2 dd = (fract(g) - 0.5 - jit * 0.3) / sz;
            return float3(length(dd), dd);
        }

        #pragma arguments
        float pf_inflate;
        float pf_spines;
        float pf_velvet;

        #pragma body
        float3 mp = (scn_node.inverseModelViewTransform * float4(_surface.position, 1.0)).xyz;
        float s0 = 0.5 - mp.x;
        float qz = (s0 - \(f(c.inflate.x))) / \(f(c.inflate.y));
        float zone = clamp(1.0 - qz * qz, 0.0, 1.0);
        float yb = mp.y - \(f(c.inflate.w));
        float belly = smoothstep(0.03, -0.09, yb);
        float st = pf_inflate * zone;
        float3 c = _surface.diffuse.rgb;
        float3 pale = float3(0.70, 0.64, 0.36);
        // stretched skin: the dark maze thins and spreads, the pale ground shows, the belly goes taut
        float lum = dot(c, float3(0.3, 0.59, 0.11));
        float3 lifted = mix(c, pale * (0.55 + 0.6 * lum / 0.3), 0.45);
        c = mix(c, max(c, lifted), st * (0.55 + 0.45 * belly));
        // the belly goes tight and white, the pattern thinning to a pale cream
        c = mix(c, float3(0.86, 0.84, 0.74) * (0.75 + 0.25 * lum / 0.3), st * st * belly * 0.7);
        // velvet: a soft rise of the diffuse toward grazing angles (a fine nap, no scales)
        float3 N = normalize(_surface.normal);
        float3 V = normalize(_surface.view);
        float ndv = clamp(dot(N, V), 0.0, 1.0);
        c *= 1.0 + pf_velvet * pow(1.0 - ndv, 2.2);
        // the fleshy root of the caudal fin where the body ends
        c = mix(c, float3(0.30, 0.27, 0.12), smoothstep(\(f(c.bodyFrac - 0.008)), \(f(c.bodyFrac + 0.006)), s0) * 0.8);
        _surface.diffuse.rgb = c;
        _surface.roughness = mix(_surface.roughness, _surface.roughness * 0.75, st);
        if (pf_spines > 0.01) {
            // the bumps (geometry) shaded through their slopes, and a sharp pale prickle at each one's top
            float th = atan2(mp.z, yb);
            float3 pk = pf_prickleS(s0, th);
            float w = pf_spines * smoothstep(0.1, 0.6, zone) * (0.45 + 0.55 * smoothstep(0.4, -0.7, cos(th)));
            float bumpR = clamp(1.0 - pk.x / 0.34, 0.0, 1.0);
            float cone = clamp(1.0 - pk.x / 0.13, 0.0, 1.0);
            float3 es = float3(-1.0, 0.0, 0.0);
            float3 ea = float3(0.0, -sin(th), cos(th));
            float2 dir = pk.x > 1e-4 ? pk.yz / pk.x : float2(0.0);
            float3 tm = es * dir.x + ea * dir.y;
            float3 tv = (scn_node.modelViewTransform * float4(tm, 0.0)).xyz;
            float lt = length(tv);
            if (lt > 1e-6) {
                // round 3: gentler (at 1.8x full slopes and bright tips read as a perforated ball, a colander)
                float slope = bumpR * (1.0 - bumpR) * 0.9 + cone * 0.55;
                _surface.normal = normalize(N - tv / lt * slope * w);
            }
            _surface.diffuse.rgb = mix(_surface.diffuse.rgb, pale * 1.1, cone * cone * w * 0.3);
            _surface.roughness = mix(_surface.roughness, 0.45, cone * w);
        }
        """
    }

    /// The cornea: drawn additively over the eyeball, only reflection. A crisp glint from the light bar
    /// overhead (the eye's highlight) plus the environment's Fresnel reflection.
    static let corneaSurface = """
    #pragma arguments
    float pf_glint;

    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 Lup = normalize((scn_frame.viewTransform * float4(-0.3, 0.55, 0.9, 0.0)).xyz);
    float3 R = reflect(-V, N);
    float g = pow(clamp(dot(R, Lup), 0.0, 1.0), 160.0) * 5.0 + pow(clamp(dot(R, Lup), 0.0, 1.0), 16.0) * 0.12;
    float fr = pow(1.0 - clamp(dot(N, V), 0.0, 1.0), 4.0);
    _surface.diffuse.rgb = float3(1.0, 0.98, 0.94) * g * pf_glint + float3(0.05, 0.07, 0.07) * fr;
    """
}
