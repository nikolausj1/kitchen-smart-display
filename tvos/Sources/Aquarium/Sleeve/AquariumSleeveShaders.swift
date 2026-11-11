import Foundation

/// Metal sources for the sleeve's effects, compiled at runtime into one library (no .metal file, so the
/// SwiftPM tool and the app share the source), and SceneKit shader modifiers for the sleeve, the sticker
/// and the dented sand.
///
/// Both programs work in the node's object space, which is TRUE tank centimetres (the nodes hang under
/// `waterRoot`; its apparent-depth z scale is undone by `scn_node.inverseModelViewTransform`).
enum AQSleeveShaders {

    static let library = """
    #include <metal_stdlib>
    using namespace metal;

    struct SLFrame {
        float4x4 viewTransform;
        float4x4 inverseViewTransform;
        float4x4 projectionTransform;
        float4x4 viewProjectionTransform;
        float4x4 viewToCubeTransform;
        float4x4 lastFrameViewProjectionTransform;
        float4 ambientLightingColor;
        float4 fogColor;
        float3 fogParameters;
        float2 inverseResolution;
        float time;
        float sinTime;
        float cosTime;
        float random01;
        float motionBlurIntensity;
        float environmentIntensity;
        float4x4 inverseProjectionTransform;
        float4x4 inverseViewProjectionTransform;
        float2 nearFar;
        float4 viewportSize;
    };

    struct SLNode {
        float4x4 modelViewTransform;
        float4x4 inverseModelViewTransform;
    };

    struct SLUniforms {
        float4 sigma;        // water extinction per true cm (rgb)
        float4 haze;         // in-scattered haze (rgb), w: waterline
        float4 key;          // key light radiance on things in the water (rgb), w: time
        float4 ambHigh;      // ambient from above (rgb), w: apparent depth scale
        float4 ambLow;       // ambient from below, the sand's bounce (rgb), w: silt density scale
        float4 causticRect;  // world (apparent) x, z of the caustic texture's origin, and its extent
        float4 silt;         // rgb: silt albedo, w: phase forward bias
        float4 misc;         // x: bubble gain, y: grain gain, z: march steps, w: noise scale
    };

    struct SLIn {
        float3 position [[attribute(0)]];
        float3 normal   [[attribute(1)]];
        float4 color    [[attribute(3)]];
        float2 uv0      [[attribute(6)]];
        float2 uv1      [[attribute(7)]];
    };

    static float3 sl_medium(float3 col, float alpha, float3 p, float3 cam, constant SLUniforms& u) {
        float3 d = p - cam;
        float s = (d.z < -1e-4) ? clamp(cam.z / (-d.z), 0.0, 1.0) : 1.0;
        float3 e = cam + d * s;
        float L = length(p - e);
        float3 T = exp(-u.sigma.xyz * L);
        float hy = clamp((p.y + e.y) * 0.5 / u.haze.w, 0.0, 1.0);
        float3 hz = u.haze.xyz * mix(float3(0.50, 0.66, 0.78), float3(1.25, 1.18, 1.02), smoothstep(0.1, 1.0, hy));
        float sc = 1.0 - (T.r + T.g + T.b) / 3.0;
        return col * T + hz * sc * alpha;
    }

    // Caustic light arriving at a point from the surface, blurred by `lod` (the light shafts use 5).
    static float sl_caustic(texture2d<float> tex, float3 p, constant SLUniforms& u, float lod) {
        constexpr sampler cs(filter::linear, mip_filter::linear, address::repeat);
        float2 w = float2(p.x, p.z * u.ambHigh.w);
        float2 uv = (w - u.causticRect.xy) / u.causticRect.zw;
        return tex.sample(cs, uv, level(lod)).r;
    }

    static float sl_hash12(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    // MARK: sprites: bubbles, sand grains, detritus

    struct SLSpriteOut {
        float4 pos [[position]];
        float2 corner;
        float3 world;      // object space (true cm)
        float4 prm;        // radius, type, brightness, alpha
        float3 extra;      // aspect, spin, pixel radius
    };

    vertex SLSpriteOut sl_sprite_vertex(SLIn in [[stage_in]],
                                        constant SLFrame& scn_frame [[buffer(0)]],
                                        constant SLNode& scn_node [[buffer(1)]]) {
        SLSpriteOut o;
        float R = in.color.x;
        float4 cv = scn_node.modelViewTransform * float4(in.position, 1.0);
        float2 c = in.uv0 * 2.0 - 1.0;
        // never smaller than ~0.8 px, so tiny bubbles shimmer instead of vanishing
        float pxPerCm = scn_frame.projectionTransform[1][1] * scn_frame.viewportSize.y * 0.5 / max(1.0, -cv.z);
        float rpx = R * pxPerCm;
        float Rs = max(R, 0.8 / pxPerCm);
        float aspect = in.normal.x, spin = in.normal.y;
        float2 e = float2(c.x * Rs * (1.0 + 0.5 * (aspect - 1.0)), c.y * Rs / max(0.4, aspect));
        float cs = cos(spin), sn = sin(spin);
        e = float2(cs * e.x - sn * e.y, sn * e.x + cs * e.y);
        cv.xy += e;
        o.pos = scn_frame.projectionTransform * cv;
        o.corner = c;
        o.world = in.position;
        o.prm = in.color;
        o.extra = float3(aspect, spin, rpx);
        return o;
    }

    fragment float4 sl_sprite_fragment(SLSpriteOut in [[stage_in]],
                                       constant SLNode& scn_node [[buffer(1)]],
                                       constant SLUniforms& sl_u [[buffer(2)]],
                                       texture2d<float> sl_caustic_tex [[texture(0)]]) {
        float d = length(in.corner);
        if (d > 1.0) discard_fragment();
        float3 cam = (scn_node.inverseModelViewTransform * float4(0.0, 0.0, 0.0, 1.0)).xyz;
        float type = in.prm.y;
        float caus = sl_caustic(sl_caustic_tex, in.world, sl_u, 2.0);
        float3 col; float a;
        // sub-pixel sprites: spread their light over the minimum disc
        float cover = clamp(in.extra.z / 0.8, 0.05, 1.0);
        if (type < 0.5) {
            // A bubble in water: a silvery rim (total internal reflection at the grazing edge), a nearly
            // clear middle, a hot highlight up-left from the bar overhead and a faint caustic glow.
            float rim = smoothstep(0.55, 0.93, d) * (1.0 - smoothstep(0.93, 1.0, d));
            float2 hp = in.corner - float2(-0.32, 0.38);
            float hl = exp(-dot(hp, hp) * 26.0);
            float under = exp(-pow((d - 0.6) / 0.12, 2.0)) * smoothstep(0.0, -0.6, in.corner.y) * 0.35;
            float3 env = mix(sl_u.ambLow.xyz, sl_u.ambHigh.xyz, 0.5 + 0.5 * in.corner.y);
            float lit = 0.55 + 0.6 * caus;
            col = env * rim * 2.4 * lit + sl_u.key.xyz * hl * 1.4 * lit + sl_u.ambLow.xyz * under;
            a = clamp(rim * 0.85 + hl * 0.6 + 0.10, 0.0, 1.0);
            if (in.extra.z < 1.6) { col = (env * 1.1 + sl_u.key.xyz * 0.35) * lit; a = 0.55 * smoothstep(1.0, 0.2, d); }
            col *= in.prm.z * sl_u.misc.x;
            a *= in.prm.w * cover;
            col *= cover;
        } else if (type < 1.5) {
            // A sand grain: an opaque, lit speck.
            float edge = 1.0 - smoothstep(0.7, 1.0, d);
            float3 alb = float3(0.78, 0.70, 0.56) * in.prm.z;
            float sh = 0.75 + 0.25 * in.corner.y;
            col = alb * (sl_u.key.xyz * (0.25 + 0.75 * caus) * sh + sl_u.ambHigh.xyz * 0.6) * sl_u.misc.y;
            a = edge * in.prm.w * cover;
            col *= a;
        } else {
            // Detritus: a dark, ragged flake that tumbles (the spin flickers its brightness).
            float rag = 0.75 + 0.25 * sin(atan2(in.corner.y, in.corner.x) * 5.0 + in.extra.y * 3.0);
            float edge = 1.0 - smoothstep(0.55 * rag, 0.9 * rag, d);
            float flick = 0.6 + 0.4 * abs(sin(in.extra.y * 2.0));
            float3 alb = float3(0.30, 0.25, 0.18) * in.prm.z;
            col = alb * (sl_u.key.xyz * (0.3 + 0.7 * caus) * flick + sl_u.ambHigh.xyz * 0.6) * sl_u.misc.y;
            a = edge * in.prm.w * cover;
            col *= a;
        }
        col = sl_medium(col, a, in.world, cam, sl_u);
        return float4(col, a);
    }

    // MARK: silt: raymarched volume puffs

    struct SLPuffOut {
        float4 pos [[position]];
        float3 viewPos;
        float3 center;
        float4 prm;     // radius, density, optical depth of the cloud above, seed
        float3 roll;    // roll axis (x, z) and roll angle
        float2 sand;    // bed height under the puff, age
    };

    vertex SLPuffOut sl_puff_vertex(SLIn in [[stage_in]],
                                    constant SLFrame& scn_frame [[buffer(0)]],
                                    constant SLNode& scn_node [[buffer(1)]]) {
        SLPuffOut o;
        float R = in.color.x;
        float4 cv = scn_node.modelViewTransform * float4(in.position, 1.0);
        // the quad sits in front of the sphere (toward the camera) so the bed never clips it; the march
        // stops at the bed instead
        float3 toCam = normalize(-cv.xyz);
        float3 c = cv.xyz + toCam * R * 0.85;
        float2 k = in.uv0 * 2.0 - 1.0;
        // young puffs are flat (a front hugging the bed): a lower quad, less fill
        float flatV = mix(0.45, 1.0, smoothstep(0.0, 1.8, in.uv1.y));
        float3 vp = c + float3(k.x * R * 1.18, k.y * R * 1.18 * mix(flatV, 1.0, 0.25), 0.0);
        o.pos = scn_frame.projectionTransform * float4(vp, 1.0);
        o.viewPos = vp;
        o.center = in.position;
        o.prm = in.color;
        o.roll = in.normal;
        o.sand = in.uv1;
        return o;
    }

    static float3 sl_rotate(float3 v, float3 axis, float ang) {
        float c = cos(ang), s = sin(ang);
        return v * c + cross(axis, v) * s + axis * dot(axis, v) * (1.0 - c);
    }

    fragment float4 sl_puff_fragment(SLPuffOut in [[stage_in]],
                                     constant SLNode& scn_node [[buffer(1)]],
                                     constant SLUniforms& sl_u [[buffer(2)]],
                                     texture2d<float> sl_caustic_tex [[texture(0)]],
                                     texture3d<float> sl_noise [[texture(1)]]) {
        constexpr sampler ns(filter::linear, address::repeat);
        float3 cam = (scn_node.inverseModelViewTransform * float4(0.0, 0.0, 0.0, 1.0)).xyz;
        float3 pq = (scn_node.inverseModelViewTransform * float4(in.viewPos, 1.0)).xyz;
        float3 rd = normalize(pq - cam);
        float3 c = in.center;
        float R = in.prm.x;
        float age = in.sand.y;
        // a young puff is an ellipsoid flattened against the bed (the rolling front), rounding out into a
        // billow over the first two seconds: intersect the ray in the squashed space (t is unchanged)
        float flat = mix(0.42, 1.0, smoothstep(0.0, 1.8, age));
        float3 sv = float3(1.0, 1.0 / flat, 1.0);
        float3 oc = (cam - c) * sv;
        float3 rs = rd * sv;
        float qa = dot(rs, rs);
        float b = dot(oc, rs);
        float disc = b * b - qa * (dot(oc, oc) - R * R);
        if (disc <= 0.0) discard_fragment();
        float sq = sqrt(disc);
        float t0 = (-b - sq) / qa, t1 = (-b + sq) / qa;
        if (rd.z < 0.0) { t0 = max(t0, -cam.z / rd.z); t1 = min(t1, (-55.0 - cam.z) / rd.z); }
        float sandY = in.sand.x;
        if (rd.y < 0.0) t1 = min(t1, (sandY - cam.y) / rd.y);
        if (t1 <= t0) discard_fragment();

        int N = int(sl_u.misc.z);
        float dt = (t1 - t0) / float(N);
        float jit = sl_hash12(in.pos.xy + float2(in.prm.w * 17.0, in.prm.w * 3.0));
        float dens = in.prm.y * sl_u.ambLow.w;
        float3 axis = normalize(float3(in.roll.x, 0.0, in.roll.y) + float3(1e-4, 0.0, 0.0));
        float ang = in.roll.z;
        float3 seed = float3(in.prm.w * 7.13, in.prm.w * 3.71, in.prm.w * 5.37);
        // no cauliflower lobes at first: smooth, streaky noise in the front, billows as it slows
        float lobes = smoothstep(0.4, 2.5, age);
        dens *= mix(0.6, 1.0, smoothstep(0.0, 1.2, age));
        float sc = sl_u.misc.w;
        float T = 1.0;
        float3 col = float3(0.0);
        float3 alb = sl_u.silt.xyz;
        float3 firstHit = c;
        bool hit = false;
        for (int i = 0; i < N; i++) {
            float t = t0 + (float(i) + jit) * dt;
            float3 p = cam + rd * t;
            float3 q = (p - c) / R * sv;
            float r2 = dot(q, q);
            float env = saturate(1.0 - r2);
            env = env * env * (3.0 - 2.0 * env);
            if (env <= 0.0) continue;
            // turbulent detail that rolls with the puff (a vortex at the head of the current) and
            // boils slowly; the envelope erodes from outside in
            float3 qr = sl_rotate(q, axis, ang);
            float3 np = (qr * R * sc + seed) * 0.11 + float3(0.0, -age * 0.004, 0.0);
            float4 n1 = sl_noise.sample(ns, np);
            float billow;
            if (env > 0.85 && lobes > 0.5) {
                billow = n1.r;                                  // deep inside: one fetch is enough
            } else {
                float4 n2 = sl_noise.sample(ns, np * 2.7 + float3(0.31, 0.17, 0.53) + float3(age * 0.006, 0.0, 0.0));
                billow = mix(n1.g * 0.7 + n2.g * 0.3, n1.r * 0.62 + n2.g * 0.38, lobes);
            }
            // soft edges: silt is a haze with lumps in it, not cotton wool
            float d = saturate((billow - (1.0 - env) * mix(0.75, 0.9, lobes) - 0.06) * mix(1.0, 1.25, lobes)) * sqrt(env);
            float sigma = d * dens;
            if (sigma < 1e-4) continue;
            if (!hit) { firstHit = p; hit = true; }
            // light from above: through the rest of this puff and the cloud over it
            float chord = max(0.0, sqrt(max(0.0, 1.0 - q.x * q.x - q.z * q.z)) - q.y) * R;
            float tauL = (in.prm.z + chord * dens * 0.38) * 0.55;
            float caus = sl_caustic(sl_caustic_tex, p, sl_u, 3.0);
            float3 sun = sl_u.key.xyz * (0.30 + 0.70 * caus) * exp(-tauL);
            // multiple scattering keeps the inside from going black: ambient decays slower than direct
            float3 amb = mix(sl_u.ambLow.xyz, sl_u.ambHigh.xyz, saturate(0.55 + 0.45 * q.y)) * (0.45 + 0.55 * exp(-tauL * 0.3));
            float3 S = alb * (sun * sl_u.silt.w + amb);
            float a = 1.0 - exp(-sigma * dt);
            col += T * a * S;
            T *= 1.0 - a;
            if (T < 0.015) break;
        }
        float alpha = 1.0 - T;
        if (alpha < 0.002) discard_fragment();
        col = sl_medium(col, alpha, firstHit, cam, sl_u);
        return float4(col, alpha);
    }
    """

    // MARK: - Shader modifiers

    /// The sleeve's printed faces under the shrink wrap: air trapped under the wrap is a silvery mirror
    /// (total internal reflection at the water to air boundary), and silt settles over a flat sleeve.
    static let sleeveSurface = """
    float sl_vhash(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }
    float sl_vnoise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(sl_vhash(i), sl_vhash(i + float2(1, 0)), u.x), mix(sl_vhash(i + float2(0, 1)), sl_vhash(i + float2(1, 1)), u.x), u.y);
    }

    #pragma arguments
    texture2d<float> sl_coat;
    float sl_silt;
    float sl_pocketGain;
    float sl_siltBottom;
    texture2d<float> sl_caus;
    float4 sl_causRect;
    float sl_causMode;
    float sl_clip;
    float sl_waterline;

    #pragma body
    constexpr sampler sl_s(filter::linear, address::clamp_to_edge);
    // A sleeve crossing the surface is drawn twice: the copy in the water discards what is above the
    // waterline (sl_clip 1), the copy in the air what is below (sl_clip -1).
    if (sl_clip != 0.0) {
        float sl_wy = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
        if (sl_clip * (sl_wy - sl_waterline) > 0.0) discard_fragment();
    }
    // Printed card: ink on board never reflects more than about 70 percent, and wet card behind film
    // looks a touch richer. A soft shoulder on the albedo keeps a pale cover from burning out to white
    // under the bar (its art stays visible) while dark covers keep their blacks.
    {
        float3 sl_a = _surface.diffuse.rgb;
        float sl_l = dot(sl_a, float3(0.2126, 0.7152, 0.0722));
        sl_a = max(float3(0.0), mix(float3(sl_l), sl_a, 1.10));
        _surface.diffuse.rgb = sl_a / (1.0 + 0.62 * sl_a);
    }
    // The key light's caustic gobo does not change with depth, so on a steep face it lays down perfectly
    // straight, even streaks (a real caustic refocuses with depth and breaks up down a vertical face),
    // which read as brushed metal. Divide the gobo's pattern out of the albedo and put back a version
    // blurred by the height above the bed and partly decorrelated, so the face keeps a soft, moving dapple.
    if (sl_causMode > 0.5) {
        constexpr sampler sl_cs(filter::linear, mip_filter::linear, address::repeat);
        float3 sl_wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float2 sl_cuv = (sl_wp.xz - sl_causRect.xy) / sl_causRect.zw;
        // mode 3: lit by the gobo-free key (AquariumLighting.keyClean): nothing to divide out
        float sl_c0 = sl_causMode > 2.5 ? 1.0 : max(0.15, sl_caus.sample(sl_cs, sl_cuv, level(0.0)).r);
        // decorrelated with height (a slanted walk across the texture as y rises), so the dapple on a
        // steep face is blotchy and round, never a column of streaks
        float sl_c1 = sl_caus.sample(sl_cs, sl_cuv + float2(sl_wp.y * 0.011, sl_wp.y * 0.017), level(3.0 + sl_wp.y * 0.02)).r;
        // soft: the caustic plays over the print at a third of its strength on the sand
        float sl_cf = (sl_causMode > 1.5 && sl_causMode < 2.5) ? 1.0 : mix(1.0, sl_c1, 0.30);
        // only where the key light reaches (faces turned down get no caustic to undo)
        float3 sl_wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float sl_lit = smoothstep(0.02, 0.25, sl_wn.y);
        float sl_ratio = mix(1.0, clamp(sl_cf / sl_c0, 0.0, 3.0), sl_lit);
        _surface.diffuse.rgb *= sl_ratio;
        // the film's highlights follow the same soft light (no straight caustic streaks in the gloss)
        _surface.clearCoat *= sl_ratio;
    }
    float2 sl_uv = _surface.diffuseTexcoord;
    float4 sl_cm = sl_coat.sample(sl_s, sl_uv);
    float sl_pocket = sl_cm.b * sl_pocketGain;
    _surface.metalness = mix(_surface.metalness, 1.0, sl_pocket * 0.9);
    _surface.roughness = mix(_surface.roughness, 0.16, sl_pocket);
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.80, 0.84, 0.84), sl_pocket * 0.75);
    // silt: a fine, matte film; thicker in the low spots of the warp and toward the lower edge
    float sl_n = sl_vnoise(sl_uv * 23.0) * 0.55 + sl_vnoise(sl_uv * 71.0) * 0.30 + sl_vnoise(sl_uv * 6.0) * 0.15;
    float sl_lower = mix(1.0, smoothstep(0.55, 1.0, sl_uv.y), sl_siltBottom);
    float sl_cov = saturate((sl_silt * sl_lower * 1.35 - (1.0 - sl_n) * 0.75) * 2.2);
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.52, 0.47, 0.39) * (0.85 + 0.3 * sl_n), sl_cov);
    _surface.roughness = mix(_surface.roughness, 0.95, sl_cov);
    _surface.metalness *= 1.0 - sl_cov;
    _surface.clearCoat *= 1.0 - sl_cov;
    """

    /// The sand bed follows the dent map: height in r (cm), fresh silt deposit in g.
    static let sandGeometry = """
    #pragma arguments
    texture2d<float> sl_dents;
    float4 sl_dentRect;
    float sl_dentStep;

    #pragma body
    constexpr sampler sl_ds(filter::linear, address::clamp_to_edge);
    float2 sl_p = float2(_geometry.position.x, _geometry.position.z);
    float2 sl_uv = (sl_p - sl_dentRect.xy) * sl_dentRect.zw;
    float sl_h = sl_dents.sample(sl_ds, sl_uv, level(0.0)).r;
    float sl_e = sl_dentStep;
    float sl_hx = sl_dents.sample(sl_ds, sl_uv + float2(sl_e * sl_dentRect.z, 0.0), level(0.0)).r - sl_dents.sample(sl_ds, sl_uv - float2(sl_e * sl_dentRect.z, 0.0), level(0.0)).r;
    float sl_hz = sl_dents.sample(sl_ds, sl_uv + float2(0.0, sl_e * sl_dentRect.w), level(0.0)).r - sl_dents.sample(sl_ds, sl_uv - float2(0.0, sl_e * sl_dentRect.w), level(0.0)).r;
    _geometry.position.y += sl_h;
    _geometry.normal = normalize(_geometry.normal - float3(sl_hx, 0.0, sl_hz) / (2.0 * sl_e));
    """

    /// Sand surface: freshly turned sand is darker (damp grains and mulm from below); settled silt is a
    /// paler, smoother film. The bed's tile uv is (x, z) / 8 cm.
    static let sandSurface = """
    #pragma arguments
    texture2d<float> sl_dents2;
    float4 sl_dentRect2;

    #pragma body
    constexpr sampler sl_ds2(filter::linear, address::clamp_to_edge);
    float2 sl_xz = _surface.diffuseTexcoord * 8.0;
    float2 sl_uv2 = (sl_xz - sl_dentRect2.xy) * sl_dentRect2.zw;
    float2 sl_d = sl_dents2.sample(sl_ds2, sl_uv2).rg;
    float sl_turned = smoothstep(0.02, 0.35, abs(sl_d.r));
    _surface.diffuse.rgb *= 1.0 - 0.22 * sl_turned;
    float sl_dep = smoothstep(0.0, 1.0, sl_d.g);
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.60, 0.55, 0.46), sl_dep * 0.55);
    """
}
