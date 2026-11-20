import Foundation

/// Shader sources for the tank. SceneKit shader modifiers (Metal dialect) plus
/// one compute kernel library compiled at runtime (no .metal file, so the
/// SwiftPM tool and the app share the exact same source).
///
/// Conventions used by every modifier:
/// - world position = scn_frame.inverseViewTransform * view position;
/// - the water root is scaled on z by `aq_zScale` (apparent depth, refraction
///   at the front glass), so true tank z = world z / aq_zScale;
/// - `aq_medium` applies the water between the front glass and the fragment.
enum AQShaders {

    // MARK: - Shared water medium

    /// Helper functions, prepended to every modifier that needs them.
    static let mediumFunctions = """
    float aq_hash11(float n) { return fract(sin(n * 12.9898) * 43758.5453); }

    // Light lost and scattered by the water between the front glass and the point.
    // sigma: extinction per true cm (rgb); haze: in-scattered radiance (HDR) at mid height.
    float3 aq_medium(float3 col, float3 wp, float3 cam, float zScale, float waterY, float3 sigma, float3 haze, float additive) {
        float3 d = wp - cam;
        float s = (d.z < -1e-4) ? clamp(cam.z / (-d.z), 0.0, 1.0) : 1.0;
        float3 e = cam + d * s;
        float3 seg = wp - e; seg.z /= zScale;
        float L = length(seg);
        float3 T = exp(-sigma * L);
        float hy = clamp((wp.y + e.y) * 0.5 / waterY, 0.0, 1.0);
        float3 hz = haze * mix(float3(0.50, 0.66, 0.78), float3(1.25, 1.18, 1.02), smoothstep(0.1, 1.0, hy));
        float scatter = 1.0 - (T.r + T.g + T.b) / 3.0;
        return additive > 0.5 ? col * T : col * T + hz * scatter;
    }
    """

    static let mediumArguments = """
    float aq_zScale;
    float aq_waterY;
    float3 aq_sigma;
    float3 aq_haze;
    """

    static let worldPos = """
    float3 aq_wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 aq_cam = scn_frame.inverseViewTransform[3].xyz;
    """

    /// Fragment modifier for every opaque thing under water.
    static let mediumFragment = mediumFunctions + "\n" + """

    #pragma arguments
    """
        + "\n" + mediumArguments + "\n" + """

    #pragma body
    """
        + "\n" + worldPos + "\n" + """
    _output.color.rgb = aq_medium(_output.color.rgb, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    """

    // MARK: - Surface seen from below

    /// The underside of the water surface, seen from below. Every ray from this camera meets it far past
    /// the critical angle (48.6 degrees from the normal), so it is a total-internal-reflection mirror of
    /// the tank: the mirror texture (AquariumSurfaceMirror) looked up through the wave slopes, so it
    /// ripples. Snell's window (the bright world above, only within 48.6 degrees of straight up) is kept
    /// for any camera that would look up steeply. Glints where the ripples are steepest.
    static let surfaceFragment = """
    #pragma arguments
    texture2d<float> aq_mirror;
    texture2d<float> aq_surf;
    float4x4 aq_mirrorVP;
    float aq_zScale;
    float aq_distort;
    float aq_glint;

    #pragma body
    """
        + "\n" + worldPos + "\n" + """
    constexpr sampler aq_s(filter::linear, address::clamp_to_edge);
    float2 suv = float2((aq_wp.x + 72.0) / 144.0, clamp(-aq_wp.z / aq_zScale / 55.0, 0.0, 1.0));
    float4 sf = aq_surf.sample(aq_s, suv);
    float3 q = aq_wp + float3(sf.x, 0.0, sf.y * aq_zScale) * aq_distort;
    float4 clip = aq_mirrorVP * float4(q, 1.0);
    float2 ndc = clip.xy / clip.w;
    float3 refl = aq_mirror.sample(aq_s, float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5)).rgb;
    float3 V = aq_cam - aq_wp; V.z /= aq_zScale; V = normalize(V);
    float3 N = normalize(float3(-sf.x, -1.0, -sf.y));
    float c = abs(dot(V, N));
    float win = smoothstep(0.64, 0.70, c);
    float3 col = mix(refl * 0.96, float3(1.3, 1.36, 1.3), win);
    float slope = length(sf.xy);
    col *= 0.94 + 1.6 * dot(sf.xy, float2(0.8, -0.6));
    col += float3(0.55, 0.68, 0.64) * aq_glint * smoothstep(0.015, 0.06, slope);
    _output.color = float4(max(col, 0.0), 1.0);
    """

    /// A side pane seen from inside at a grazing angle: total internal reflection at its outer face, so a
    /// near-perfect mirror of the tank, tinted by the green of thick float glass.
    static let sideGlassFragment = """
    #pragma arguments
    texture2d<float> aq_mirror;
    float4x4 aq_mirrorVP;
    float3 aq_tint;

    #pragma body
    """
        + "\n" + worldPos + "\n" + """
    constexpr sampler aq_s(filter::linear, address::clamp_to_edge);
    float4 clip = aq_mirrorVP * float4(aq_wp, 1.0);
    float2 ndc = clip.xy / clip.w;
    float3 refl = aq_mirror.sample(aq_s, float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5)).rgb;
    _output.color = float4(refl * aq_tint, 1.0);
    """

    // MARK: - Light shafts

    /// Additive vertical sheets. Each pixel looks up the (blurred) caustic texture where its light came
    /// through the surface, so the shafts brighten and shift with the same waves as the caustics.
    static let shaftFragment = mediumFunctions + "\n" + """

    #pragma arguments
    """
        + "\n" + mediumArguments + "\n" + """
    texture2d<float> aq_caustic;
    float4 aq_causticRect;
    float aq_shaftGain;

    #pragma transparent
    #pragma body
    """
        + "\n" + worldPos + "\n" + """
    constexpr sampler aq_s(filter::linear, mip_filter::linear, address::repeat);
    float below = aq_waterY - aq_wp.y;
    float2 q = float2(aq_wp.x, aq_wp.z) + float2(0.16, 0.04) * below;
    float2 uv = (q - aq_causticRect.xy) / aq_causticRect.zw;
    // fine streaks: a sharp mip of the caustic, stretched front to back, gated by a broad slow mask so
    // they come and go in soft groups instead of standing as spotlights
    float c = aq_caustic.sample(aq_s, uv * float2(1.0, 0.22), level(2.5)).r;
    float c2 = aq_caustic.sample(aq_s, uv * float2(0.35, 0.12) + 0.31, level(6.0)).r;
    float streak = max(0.0, c - 1.15) * smoothstep(0.7, 1.3, c2);
    float fall = exp(-below / 30.0) * smoothstep(0.0, 6.0, below) * smoothstep(4.0, 30.0, aq_wp.y);
    float edge = smoothstep(72.0, 60.0, abs(aq_wp.x));
    float I = streak * fall * edge * aq_shaftGain;
    float3 col = float3(0.80, 0.97, 0.90) * I;
    col = aq_medium(col, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(col, 0.0);
    """

    // MARK: - Suspended particles

    /// Geometry modifier: each quad carries its id in texcoord0.x (id * 4 + corner), its base position in
    /// object space (true cm). Drift is analytic in time (placeholder flow until the flow field lands) and
    /// wraps inside the water; near the front glass the specks grow into soft out-of-focus discs.
    static let particleGeometry = """
    #pragma arguments
    float aq_time;
    float3 aq_flow;
    float aq_waterY;

    #pragma body
    float2 uv = _geometry.texcoords[0];
    float id = floor(uv.x / 4.0);
    float2 corner = float2(uv.x - id * 4.0, uv.y) * 2.0 - 1.0;
    float h1 = fract(sin(id * 12.9898) * 43758.5453);
    float h2 = fract(sin(id * 78.233 + 1.7) * 24634.6345);
    float h3 = fract(sin(id * 39.425 + 3.1) * 11345.123);
    float3 lo = float3(-72.0, 0.5, -55.0);
    float3 ext = float3(144.0, aq_waterY - 1.0, 55.0);
    float3 p = _geometry.position.xyz;
    float r = 0.018 + pow(h2, 6.0) * 0.06;
    float nearBlur = 1.0 - smoothstep(0.0, 6.0, -p.z);
    r *= 1.0 + nearBlur * 4.0;
    p.xy += corner * r;
    _geometry.position.xyz = p;
    """

    static let particleFragment = mediumFunctions + "\n" + """

    #pragma arguments
    """
        + "\n" + mediumArguments + "\n" + """
    float aq_particleGain;
    texture2d<float> aq_caustic;
    float4 aq_causticRect;

    #pragma transparent
    #pragma body
    """
        + "\n" + worldPos + "\n" + """
    float2 uv = _surface.diffuseTexcoord;
    float id = floor(uv.x / 4.0);
    float2 c = float2(uv.x - id * 4.0, uv.y) * 2.0 - 1.0;
    float d = length(c);
    float h1 = fract(sin(id * 12.9898) * 43758.5453);
    float tz = -aq_wp.z / aq_zScale;
    float nearBlur = 1.0 - smoothstep(0.0, 6.0, tz);
    float a = mix(pow(max(0.0, 1.0 - d), 1.5), (1.0 - smoothstep(0.55, 1.0, d)) * 0.25, nearBlur);
    // motes light up where a shaft passes through them (same lookup as the shafts)
    constexpr sampler aq_cs(filter::linear, mip_filter::linear, address::repeat);
    float below = aq_waterY - aq_wp.y;
    float2 cq = (float2(aq_wp.x, aq_wp.z) + float2(0.16, 0.04) * below - aq_causticRect.xy) / aq_causticRect.zw;
    float beam = aq_caustic.sample(aq_cs, cq * float2(1.0, 0.35), level(5.0)).r * aq_caustic.sample(aq_cs, cq * float2(0.5, 0.2) + 0.31, level(5.5)).r;
    float lit = (0.06 + 2.4 * max(0.0, beam - 0.75)) * (0.5 + 0.7 * smoothstep(5.0, aq_waterY, aq_wp.y));
    float fade = smoothstep(0.5, 2.5, aq_wp.y) * smoothstep(0.0, 2.0, aq_waterY - 0.5 - aq_wp.y) * smoothstep(72.0, 69.0, abs(aq_wp.x)) * smoothstep(0.0, 1.5, tz) * smoothstep(55.0, 53.0, tz);
    float3 col = float3(0.92, 0.95, 0.85) * a * lit * fade * (0.35 + 0.65 * h1) * aq_particleGain;
    col = aq_medium(col, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(col, 0.0);
    """

    // MARK: - Compute: waves, caustics, surface

    static let causticKernel = """
    #include <metal_stdlib>
    using namespace metal;

    struct AQWave { float2 dir; float k; float amp; float omega; float phase; float pad0; float pad1; };
    struct AQParams {
        float2 origin; float2 size;
        float time; float focus; float zScale; float gain;
        float2 drift; uint waveCount; float sharp;
        float blur; uint rippleCount;
        float4 agit;
    };

    // Outflow churn: a few short, fast waves under a gaussian mask (mask derivatives ignored).
    static void aq_agit(float2 p, float t, float4 A, thread float& h, thread float2& g, thread float3& H) {
        if (A.w <= 0.0) return;
        float2 dq = p - A.xy;
        float m = exp(-dot(dq, dq) / (A.z * A.z)) * A.w;
        if (m < 1e-3) return;
        const float2 K[4] = { float2(2.1, 0.6), float2(-0.9, 2.4), float2(3.3, -1.7), float2(-2.6, -2.9) };
        const float W[4] = { 9.0, 10.5, 13.0, 15.5 };
        for (int i = 0; i < 4; i++) {
            float th = dot(K[i], dq) - W[i] * t + float(i) * 1.7 + 0.8 * sin(t * 1.3 + float(i));
            float a = 0.018 / (1.0 + float(i));
            h += m * a * sin(th);
            g += m * a * cos(th) * K[i];
            H += -m * a * sin(th) * float3(K[i].x * K[i].x, K[i].x * K[i].y, K[i].y * K[i].y);
        }
    }

    // A ring of ripples from something breaking the surface (AquariumCaustics.Ripple).
    struct AQRipple { float2 center; float t0; float amp; float k; float speed; float decay; float width; };

    // Radial profile of a ripple ring at radius r, age a: a wave packet expanding at the group speed,
    // the crests running through it faster (capillary-gravity dispersion), spreading as 1/sqrt(r).
    static float aq_ringProfile(float r, float a, AQRipple R) {
        float front = R.speed * a;
        float w = R.width + 0.35 * front;
        float x = r - front;
        float env = x > 0.0 ? exp(-x * x / (w * w)) : exp(-x * x / (6.0 * w * w));
        float amp = R.amp * exp(-a / R.decay) / sqrt(1.0 + r / 2.0) * smoothstep(0.0, 0.08, a);
        return amp * env * cos(R.k * (r - 1.7 * front));
    }

    static void aq_waves(float2 p, float t, constant AQWave* W, uint n, float2 drift,
                         thread float& h, thread float2& g, thread float3& H,
                         constant AQRipple* RP, uint nr) {
        h = 0.0; g = float2(0.0); H = float3(0.0);
        float2 q = p - drift * t;
        for (uint i = 0; i < n; i++) {
            AQWave w = W[i];
            float th = w.k * dot(w.dir, q) - w.omega * t + w.phase;
            float s = sin(th), c = cos(th);
            h += w.amp * s;
            g += w.amp * w.k * c * w.dir;
            float a2 = -w.amp * w.k * w.k * s;
            H += a2 * float3(w.dir.x * w.dir.x, w.dir.x * w.dir.y, w.dir.y * w.dir.y);
        }
        for (uint i = 0; i < nr; i++) {
            AQRipple R = RP[i];
            float a = t - R.t0;
            if (a <= 0.0 || a > 6.0 * R.decay) continue;
            float2 d = p - (R.center + drift * a);
            float r = length(d);
            if (r > R.speed * a + 6.0 * (R.width + 0.35 * R.speed * a)) continue;
            const float e = 0.06;
            float f0 = aq_ringProfile(r, a, R);
            float fp = aq_ringProfile(r + e, a, R), fm = aq_ringProfile(max(r - e, 0.0), a, R);
            float d1 = (fp - fm) / (r + e - max(r - e, 0.0));
            float d2 = (fp - 2.0 * f0 + fm) / (e * e);
            float2 u = r > 1e-4 ? d / r : float2(1.0, 0.0);
            float ir = 1.0 / max(r, 0.4);
            h += f0;
            g += d1 * u;
            // Hessian of a radial function: f'' along r, f'/r across
            H += d2 * float3(u.x * u.x, u.x * u.y, u.y * u.y) + d1 * ir * float3(1.0 - u.x * u.x, -u.x * u.y, 1.0 - u.y * u.y);
        }
    }

    kernel void aq_caustics(texture2d<float, access::write> outT [[texture(0)]],
                            constant AQParams& P [[buffer(0)]],
                            constant AQWave* W [[buffer(1)]],
                            constant AQRipple* RP [[buffer(2)]],
                            uint2 gid [[thread_position_in_grid]]) {
        uint w = outT.get_width(), hh = outT.get_height();
        if (gid.x >= w || gid.y >= hh) return;
        // The light bar is a long source: each point of it throws its own caustic pattern, shifted by its
        // angle, so the sum is smeared along the bar (x) by `blur` cm and stays sharper front to back.
        // (overnight render pass) a 1024 texture's texels are half the size: three taps along the bar still cover
        // the smear, so the sharper caustics cost twice the 512 texture, not four times
        float acc = 0.0;
        const int NX = w >= 1024 ? 3 : 6;
        for (int sy = 0; sy < 2; sy++) for (int sx = 0; sx < NX; sx++) {
            float2 uv = (float2(gid) + float2((float(sx) + 0.5) / float(NX), 0.25 + 0.5 * sy)) / float2(w, hh);
            float2 p = P.origin + uv * P.size;
            p.y /= P.zScale;
            p.x += (float(sx) / float(NX - 1) - 0.5) * P.blur;
            float h; float2 g; float3 H;
            aq_waves(p, P.time, W, P.waveCount, P.drift, h, g, H, RP, P.rippleCount);
            aq_agit(p, P.time, P.agit, h, g, H);
            float D = P.focus;
            float det = (1.0 + D * H.x) * (1.0 + D * H.z) - D * D * H.y * H.y;
            acc += 1.0 / max(abs(det), P.sharp);
        }
        float I = acc / float(NX * 2) * P.gain;
        outT.write(float4(I, I, I, 1.0), gid);
    }

    kernel void aq_surface(texture2d<float, access::write> outT [[texture(0)]],
                           constant AQParams& P [[buffer(0)]],
                           constant AQWave* W [[buffer(1)]],
                           constant AQRipple* RP [[buffer(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
        uint w = outT.get_width(), hh = outT.get_height();
        if (gid.x >= w || gid.y >= hh) return;
        float2 uv = (float2(gid) + 0.5) / float2(w, hh);
        // u runs along x, v runs from the front glass (z = 0) to the back (z = -depth)
        float2 p = float2(P.origin.x + uv.x * P.size.x, -uv.y * P.size.y);
        float h; float2 g; float3 H;
        aq_waves(p, P.time, W, P.waveCount, P.drift, h, g, H, RP, P.rippleCount);
        aq_agit(p, P.time, P.agit, h, g, H);
        outT.write(float4(g.x, g.y, h, 1.0), gid);
    }
    """
}

extension AQShaders {
    /// Triplanar stone: the generated stone texture and its normal map projected along the three world
    /// axes (true cm), blended by the normal (UDN blend), multiplied into the vertex colour (crevices, algae).
    static let triplanarSurface = """
    #pragma arguments
    texture2d<float> aq_triAlbedo;
    texture2d<float> aq_triNormal;
    float aq_triScale;
    float aq_triZ;
    float aq_triBump;

    #pragma body
    float3 tp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    tp.z /= aq_triZ;
    float3 tn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    float3 tw = pow(abs(tn), float3(4.0));
    tw /= (tw.x + tw.y + tw.z);
    constexpr sampler ts(filter::linear, mip_filter::linear, address::repeat);
    float2 ux = tp.zy * aq_triScale, uy = tp.xz * aq_triScale + 0.37, uz = tp.xy * aq_triScale + 0.71;
    float3 alb = aq_triAlbedo.sample(ts, ux).rgb * tw.x + aq_triAlbedo.sample(ts, uy).rgb * tw.y + aq_triAlbedo.sample(ts, uz).rgb * tw.z;
    float3 nx = aq_triNormal.sample(ts, ux).xyz * 2.0 - 1.0;
    float3 ny = aq_triNormal.sample(ts, uy).xyz * 2.0 - 1.0;
    float3 nz = aq_triNormal.sample(ts, uz).xyz * 2.0 - 1.0;
    nx.xy *= aq_triBump; ny.xy *= aq_triBump; nz.xy *= aq_triBump;
    float3 bx = float3(nx.xy + tn.zy, tn.x);
    float3 by = float3(ny.xy + tn.xz, tn.y);
    float3 bz = float3(nz.xy + tn.xy, tn.z);
    float3 wn = normalize(bx.zyx * tw.x + by.xzy * tw.y + bz.xyz * tw.z);
    _surface.normal = normalize((scn_frame.viewTransform * float4(wn, 0.0)).xyz);
    alb = mix(float3(dot(alb, float3(0.3333))), alb, 0.8);
    _surface.diffuse.rgb *= mix(float3(0.5), alb, 0.8) * 1.05;
    """
}

// MARK: - Plants

extension AQShaders {
    /// Plant sway, the key plant technique (after KSK's sway shader, adapted with permission): every vertex
    /// carries its height along the plant (0 root .. 1 tip), a phase, its root and an amplitude. The bend is
    /// the shared flow field sampled at the vertex (`aq_flow`, the same maths as AquariumFilterFlow on the
    /// CPU): a lean along the current, growing with the square of the height (a cantilever), plus a
    /// flutter that runs up the blade, scaled by the local speed, and per-plant stiffness. The vertex drops
    /// as it swings so blades bend instead of stretching; nothing leaves the water or the glass.
    static func plantGeometry(tank: AquariumTankSpec) -> String {
        AquariumFilterFlow.metalSource(tank: tank) + "\n" + """

        #pragma arguments
        """ + "\n" + AquariumFilterFlow.metalArguments + "\n" + """
        float aq_swayGain;
        float3 aq_offset;

        #pragma body
        float2 sw = _geometry.texcoords[1];
        float2 rt = _geometry.texcoords[2];
        float2 am = _geometry.texcoords[3];
        float h = sw.x;
        float amp = am.x;
        if (amp > 0.0) {
            float3 P = _geometry.position.xyz;
            float3 root = float3(rt.x, am.y, rt.y);
            float3 Pw = P + aq_offset;
            float3 F = aq_flow(mix(root + aq_offset, Pw, 0.75), aq_flowA, aq_flowB, aq_flowC, aq_flowD);
            float t = aq_flowD.w;
            float fb = fract(sin(sw.y * 12.9898 + rt.x * 78.233) * 43758.5453);
            float stiff = 0.75 + 0.5 * fb;
            float sp = length(F);
            float L = max(length(P - root), 0.5);
            float fl = 0.32 * sin(t * (1.1 + 0.7 * fb) + sw.y * 6.2832 - h * 3.2 - rt.x * 0.15)
                     + 0.14 * sin(t * (2.6 + 1.1 * fb) + sw.y * 3.1 - h * 6.0);
            float fz = 0.24 * sin(t * (0.83 + 0.5 * fb) + sw.y * 4.7 - h * 2.4 + rt.y * 0.2);
            float3 off = (F * 0.85 * stiff + float3(fl, 0.0, fz) * (0.35 + 0.45 * sp)) * amp * h * h * aq_swayGain;
            off.y *= 0.35;
            P += off;
            P.y -= dot(off.xz, off.xz) / (2.0 * L) * h;
            float3 lim = P + aq_offset;
            lim.y = min(lim.y, \(String(format: "%.3f", tank.waterline - 0.4)));
            lim.x = clamp(lim.x, -71.6, 71.6);
            lim.z = clamp(lim.z, -54.6, -0.4);
            _geometry.position.xyz = lim - aq_offset;
        }
        """
    }

    /// Cut-out leaves (texture alpha) are discarded below the cut.
    static let plantSurface = """
    #pragma arguments
    float aq_alphaCut;

    #pragma body
    if (_surface.diffuse.a < aq_alphaCut) { discard_fragment(); }
    """

    /// Lit plant fragment: thin leaves glow when lit from behind (the bar from above through a downward
    /// facing leaf, the frosted film behind through a leaf facing the viewer), transmitted light more
    /// saturated than reflected; then the water medium.
    static let plantFragment = mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + mediumArguments + "\n" + """
    float3 aq_trans;

    #pragma body
    """ + "\n" + worldPos + "\n" + """
    float3 vn = _surface.normal;
    float3 vv = normalize(-_surface.position);
    if (dot(vn, vv) < 0.0) { vn = -vn; }
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(vn, 0.0)).xyz);
    float3 alb = _surface.diffuse.rgb;
    float tr = aq_trans.x * max(0.0, -wn.y) + aq_trans.y * max(0.0, wn.z) + aq_trans.z;
    float depthK = 0.55 + 0.45 * smoothstep(5.0, aq_waterY, aq_wp.y);
    _output.color.rgb += alb * normalize(alb + 0.001) * 1.6 * tr * depthK;
    _output.color.rgb = aq_medium(_output.color.rgb, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    """
}
