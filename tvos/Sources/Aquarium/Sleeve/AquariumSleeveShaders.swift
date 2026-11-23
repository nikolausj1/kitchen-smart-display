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
        // (a clinging bubble may go below the floor: it shrinks with distance; its light is spread by `cover`)
        float Rs = max(R, (abs(in.color.y - 0.25) < 0.1 ? 0.55 : 0.8) / pxPerCm);
        float aspect = in.normal.x, spin = in.normal.y;
        float2 e = float2(c.x * Rs * (1.0 + 0.5 * (aspect - 1.0)), c.y * Rs / max(0.4, aspect));
        float cs = cos(spin), sn = sin(spin);
        e = float2(cs * e.x - sn * e.y, sn * e.x + cs * e.y);
        // albumlook: a bubble clinging to the album (type 0.25, normal = the face's normal): a low dome on the face,
        // so it foreshortens with the board, squashed along the face's tilt as seen from the camera
        if (abs(in.color.y - 0.25) < 0.1) {
            float3 nv = normalize((scn_node.modelViewTransform * float4(in.normal, 0.0)).xyz);
            float2 nd = length(nv.xy) > 1e-3 ? normalize(nv.xy) : float2(0.0, 1.0);
            float2 td = float2(-nd.y, nd.x);
            float sq = clamp(abs(nv.z), 0.3, 1.0);
            e = td * (c.x * Rs) + nd * (c.y * Rs * sq);
        }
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
            // (a big cap's rim is thicker and brighter along its upper edge)
            float cap = smoothstep(0.15, 0.4, in.prm.x);
            float rim = smoothstep(0.55 - 0.15 * cap, 0.93, d) * (1.0 - smoothstep(0.93, 1.0, d)) * (1.0 + 0.6 * cap * smoothstep(-0.2, 0.8, in.corner.y));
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

    // MARK: silt: soft sprites stretched along their motion

    struct SLSiltOut {
        float4 pos [[position]];
        float2 corner;
        float3 world;      // object space (true cm)
        float4 prm;        // radius, opacity, kind (0 coarse, 1 fine), seed
        float2 extra;      // age, bed height
        float stretch;
    };

    vertex SLSiltOut sl_silt_vertex(SLIn in [[stage_in]],
                                    constant SLFrame& scn_frame [[buffer(0)]],
                                    constant SLNode& scn_node [[buffer(1)]]) {
        SLSiltOut o;
        float R = in.color.x;
        float4 cv = scn_node.modelViewTransform * float4(in.position, 1.0);
        // stretched along the motion on screen (a streak, then a wisp), never thinner than about a pixel
        float3 vv = (scn_node.modelViewTransform * float4(in.normal, 0.0)).xyz;
        float vl = length(vv.xy);
        float2 ax = vl > 1e-3 ? vv.xy / vl : float2(1.0, 0.0);
        float2 ay = float2(-ax.y, ax.x);
        float kind = in.color.z;
        float st = 1.0 + min(kind > 0.5 ? 1.6 : 2.2, vl * (kind > 0.5 ? 0.05 : 0.035));
        float pxPerCm = scn_frame.projectionTransform[1][1] * scn_frame.viewportSize.y * 0.5 / max(1.0, -cv.z);
        float Rs = max(R, 0.9 / pxPerCm);
        float2 c = in.uv0 * 2.0 - 1.0;
        cv.xy += ax * c.x * Rs * st + ay * c.y * Rs / sqrt(st);
        o.pos = scn_frame.projectionTransform * cv;
        o.corner = c;
        o.world = in.position;
        o.prm = float4(R, in.color.y * clamp(R * pxPerCm / 0.9, 0.05, 1.0), kind, in.color.w);
        o.extra = in.uv1;
        o.stretch = st;
        return o;
    }

    fragment float4 sl_silt_fragment(SLSiltOut in [[stage_in]],
                                     constant SLNode& scn_node [[buffer(1)]],
                                     constant SLUniforms& sl_u [[buffer(2)]],
                                     texture2d<float> sl_caustic_tex [[texture(0)]],
                                     texture3d<float> sl_noise [[texture(1)]]) {
        float d2 = dot(in.corner, in.corner);
        if (d2 > 1.0) discard_fragment();
        constexpr sampler ns(filter::linear, address::repeat);
        float kind = in.prm.z;
        float age = in.extra.x;
        // a soft core with a ragged, slowly boiling edge (noise in the sprite's own space): many of these
        // overlapping read as a turbid cloud with structure, not as balls
        float fall = max(0.0, exp(-d2 * 3.0) - 0.05) / 0.95;
        float3 np = float3(in.corner * (kind > 0.5 ? 0.42 : 0.6) + in.prm.w * 0.37, in.prm.w * 0.11 + age * 0.035);
        float n = sl_noise.sample(ns, np).g;
        // coarse sand: a grainier, more broken sprite (many of them make a turbid, speckled skirt)
        float n2 = kind > 0.5 ? n : sl_noise.sample(ns, np * 3.1 + 0.37).r;
        float shape = kind > 0.5 ? fall * saturate(0.25 + 1.5 * (n - 0.5) + fall * 0.55)
                                 : fall * saturate(0.1 + 1.8 * (n - 0.5) + 1.2 * (n2 - 0.45));
        float a = shape * in.prm.y;
        if (a < 0.002) discard_fragment();
        float3 cam = (scn_node.inverseModelViewTransform * float4(0.0, 0.0, 0.0, 1.0)).xyz;
        float caus = sl_caustic(sl_caustic_tex, in.world, sl_u, 2.5);
        float hgt = in.world.y - in.extra.y;
        // sand, not smoke: the densest part hugs the bed and thins with height; grains show as a fine speckle
        // (fixed to the sprite, so it drifts with the cloud) and a little colour variation per grain
        a *= mix(1.3, 0.55, smoothstep(0.5, 9.0, hgt));
        float2 gc = floor(in.corner * (kind > 0.5 ? 9.0 : 16.0) + in.prm.w * 61.0);
        float speck = sl_hash12(gc), speck2 = sl_hash12(gc + 17.3);
        a *= kind > 0.5 ? (0.80 + 0.40 * speck) : (0.75 + 0.50 * speck);
        // (album landing: at most 0.7: overlapping sprites at 0.95 built a solid bright band)
        a = min(a, 0.7);
        if (a < 0.002) discard_fragment();
        // lit from above by the tank light (with its caustics); the underside of the low cloud is in its own
        // shade and lit by the sand's warm bounce. The cool ambient from above is taken as its brightness
        // only (water-coloured light on a tan cloud read as grey smoke)
        float top = smoothstep(-0.6, 0.8, -in.corner.y * 0.6 + 0.3);
        // (round 3b: the cloud's underside is only a little darker than its top; much darker read as dirt)
        // (album landing: the caustic's share cut from 0.85 to 0.4: a sand-coloured cloud is dull, the focused
        // caustic on its top read as a row of glowing white blobs in Bright Water's midday light)
        float3 sun = sl_u.key.xyz * (0.30 + 0.40 * caus) * mix(0.82, 1.0, top) * mix(0.93, 1.0, smoothstep(0.0, 6.0, hgt));
        float3 ambC = mix(sl_u.ambLow.xyz, sl_u.ambHigh.xyz, 0.30 + 0.35 * top);
        float3 amb = dot(ambC, float3(0.2126, 0.7152, 0.0722)) * float3(1.06, 0.98, 0.86);
        // the bed's colours: coarse sand a warm tan, the fine silt a little paler; each grain varies a touch
        // round 4 (gravel): the fine part is grey-brown mulm off the gravel, the coarse part a few hopping stones
        // of the bed's mixed colours (darker, more varied)
        // (QA D8: tinted by the tank's bed, sl_u.silt.xyz: coral sand, the jelly tank's dark floor, gravel)
        float3 alb = (kind > 0.5 ? float3(0.60, 0.56, 0.49) : float3(0.56, 0.48, 0.39)) * (sl_u.silt.xyz / float3(0.46, 0.42, 0.36));
        alb *= kind > 0.5 ? (0.86 + 0.28 * speck2) : (0.55 + 0.9 * speck2);
        float3 col = alb * (sun * sl_u.silt.w * 1.1 + amb * 1.0) * a;
        col = sl_medium(col, a, in.world, cam, sl_u);
        return float4(col, a);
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
    float sl_ceiling;
    float sl_waterline;
    float sl_wet;
    float sl_wetGain;
    float sl_dull;
    float sl_bedY;
    float sl_printGain;
    float sl_causGain;
    float3 sl_light;
    float4 sl_look;
    float4 sl_bed;
    float sl_ceil;

    #pragma body
    constexpr sampler sl_s(filter::linear, address::clamp_to_edge);
    // albumlook (2026-11-22): sl_light is the tank's key on the album relative to its own gobo-free key
    // (colour and level: Night Reef's blue, a dim tank's dim light); sl_look x: soak creep (1 on the board's
    // faces, 0 on the sticker and the rim), y: additive caustic gain (0: off), z: 1 on the copy in the air,
    // w: the board's side (cm); sl_bed rgb: the bed's colour, w: 1 to bed the foot in grains
    float sl_isAir = sl_look.z;
    // A sleeve crossing the surface is drawn twice: the copy in the water discards what is above the
    // waterline (sl_clip 1), the copy in the air what is below (sl_clip -1).
    if (sl_clip != 0.0) {
        float sl_wy = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
        if (sl_clip * (sl_wy - sl_waterline) > 0.0) discard_fragment();
        // round 4 (QA D12): above the tank's top rim the copy in the air is not drawn (it comes down from behind
        // the rim and the light bar, never seen hanging in the room above the tank)
        if (sl_clip < 0.0 && sl_wy > sl_ceiling) discard_fragment();
    }
    // Printed card: ink on board never reflects more than about 70 percent, and wet card behind film
    // looks a touch richer. A soft shoulder on the albedo keeps a pale cover from burning out to white
    // under the bar (its art stays visible) while dark covers keep their blacks.
    {
        float3 sl_a = _surface.diffuse.rgb;
        float sl_l = dot(sl_a, float3(0.2126, 0.7152, 0.0722));
        // round 3b: no saturation boost, and the print as seen through its wet laminate is dimmer and a touch
        // flatter than the dry art (the film scatters a little white back, the soaked card absorbs): the cover
        // read as self-lit, brighter and more saturated than anything else at its depth
        sl_a = max(float3(0.0), mix(float3(sl_l), sl_a, 0.96));
        _surface.diffuse.rgb = sl_printGain * sl_a / (1.0 + 0.62 * sl_a) + 0.012;
        // board soaking up water through the open edge over the first minute: darker and a touch richer
        // (most on the raw edge, least behind the shrink wrap)
        float sl_wl = dot(_surface.diffuse.rgb, float3(0.2126, 0.7152, 0.0722));
        _surface.diffuse.rgb = _surface.diffuse.rgb * (1.0 - sl_wet * sl_wetGain); (void)sl_wl;
        // albumlook: the soak creeps in from the edges (a diffusion front, about 9 cm x sqrt(wet): a couple of
        // centimetres in the first seconds), ragged, the soaked card darker and a touch richer, a faint tide line
        // at the front
        // (round 2, lead review: a hard front read as a printed frame. Now a soft, blotchy front, wide (about 9 cm
        // from dry to soaked), broken by large and small noise so it never runs parallel to the edges, at most 8
        // percent across it; it reaches the middle within about 80 s (26 cm x sqrt(wet), wet over 60 s), after which
        // the board is evenly darker. The even darkening grows with wet: soaked card ends about 15 percent darker.)
        if (sl_look.x > 0.0 && sl_wet > 0.001) {
            float2 sl_tu = _surface.diffuseTexcoord;
            float sl_e = min(min(sl_tu.x, 1.0 - sl_tu.x), min(sl_tu.y, 1.0 - sl_tu.y)) * sl_look.w;
            float sl_rag = (sl_vnoise(sl_tu * 2.6 + 3.1) - 0.5) * 12.0 + (sl_vnoise(sl_tu * 7.0) - 0.5) * 5.0 + (sl_vnoise(sl_tu * 23.0) - 0.5) * 1.6;
            float sl_front = 26.0 * sqrt(sl_wet) * sl_look.x;
            float sl_d = sl_e + sl_rag - sl_front;
            float sl_soaked = 1.0 - smoothstep(-4.5, 4.5, sl_d);
            _surface.diffuse.rgb *= mix(1.0, 0.925, sl_soaked) * (1.0 - 0.08 * sl_wet);
        }
    }
    // albumlook: the album in the tank's own light (not in its gobo-free key's near white): only under water
    if (sl_isAir < 0.5) { _surface.diffuse.rgb *= sl_light; }
    // round 6: a face turned down from the overhead key (a board coming in back-first or tipped forward) is lit by the
    // bright bed and the water round it, never black: a fill that grows as the face turns away from the light
    if (sl_isAir < 0.5 && sl_bed.w > 0.0) {
        float sl_fy = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz).y;
        _surface.emission.rgb += _surface.diffuse.rgb * 0.32 * (1.0 - smoothstep(-0.3, 0.35, sl_fy));
    }
    // (round 2, lead review: a soft shoulder instead of a lower flat gain: tones up to half the ceiling pass almost
    // unchanged, brighter ones roll off toward it; the ceiling, sl_ceil, comes from the tank's own lit bed
    // (AquariumSleeveModel.followLight), so white card sits clearly below lit sand while dark covers keep their tones)
    if (sl_isAir < 0.5 && sl_ceil > 0.0) {
        float sl_L = dot(_surface.diffuse.rgb, float3(0.2126, 0.7152, 0.0722));
        float sl_k = sl_ceil * 0.5;
        if (sl_L > sl_k) {
            float sl_L2 = sl_k + sl_k * (1.0 - exp(-(sl_L - sl_k) / sl_k));
            _surface.diffuse.rgb *= sl_L2 / sl_L;
        }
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
        // (a retired board lying in the bed takes the caustics as the sand round it does)
        float sl_cf = (sl_causMode > 1.5 && sl_causMode < 2.5) ? 1.0 : mix(1.0, sl_c1, sl_causGain + 0.45 * sl_dull);
        // (round 2: with the look on, the old height-decorrelated dapple is gone: on a pale cover it laid horizontal
        // bars like a venetian blind)
        if (sl_bed.w > 0.0 && sl_dull <= 0.0) { sl_cf = 1.0; }
        // only where the key light reaches (faces turned down get no caustic to undo)
        float3 sl_wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float sl_lit = smoothstep(0.02, 0.25, sl_wn.y);
        float sl_ratio = mix(1.0, clamp(sl_cf / sl_c0, 0.0, 3.0), sl_lit);
        _surface.diffuse.rgb *= sl_ratio;
        // the film's highlights follow the same soft light (no straight caustic streaks in the gloss)
        _surface.clearCoat *= sl_ratio;
        // albumlook: the tank's moving caustic net on the face, as on the fish (FishSkinLight): the live texture
        // looked up down the light's slant (so it runs over a steep face, not down it in streaks), its bright
        // filaments only (above their own blur), sharper near the surface and softer with depth, added as the
        // light it is. sl_look.y carries the key's level, so a dim tank gets a dim dapple.
        // (round 2, lead review: projected exactly as the key's gobo lays it on the sand and the rock: the same
        // texture at the same (x, z), straight down, so it is continuous with the bed at the foot, drifts with it,
        // and on a steep face stretches down the board. Its bright filaments only, scaled by how much the face is
        // turned up to the light, and never more than 10 percent added light on a face steeper than 60 degrees.)
        if (sl_look.y > 0.0) {
            float sl_cl = sl_caus.sample(sl_cs, sl_cuv, level(0.0)).r;
            float sl_cm2 = sl_caus.sample(sl_cs, sl_cuv, level(3.5)).r;
            float sl_rip = clamp(sl_cl - sl_cm2, 0.0, 1.0);
            float sl_ny = max(0.0, sl_wn.y);
            float sl_add = min(sl_rip * sl_look.y * sl_ny, 0.10 + 0.6 * max(0.0, sl_ny - 0.5));
            _surface.diffuse.rgb *= 1.0 + sl_add;
        }
    }
    // Light in the water comes from above: a steep face sees less of the bright surface the lower it is, the
    // bed beside it shades its foot, and where it meets the sand it is in the crease's shadow (round 3: the
    // cover read as an evenly lit sticker). Weighted by how upright the face is (a board lying flat sees the sky).
    {
        float3 sl_wpo = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 sl_wno = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float sl_h = max(0.0, sl_wpo.y - sl_bedY);
        float sl_up = 1.0 - abs(sl_wno.y);
        // (albumlook: a stronger fall from the top edge to the foot: 0.62 at the bed, was 0.80; the crease a
        // little wider; sl_bedY is now the sand under the foot, not under the centre)
        float sl_sky = mix(0.62, 1.0, smoothstep(0.0, 42.0, sl_h));
        float sl_crease = mix(0.42, 1.0, smoothstep(0.0, 7.0, sl_h));
        _surface.diffuse.rgb *= mix(1.0, sl_sky * sl_crease, sl_up);
        _surface.clearCoat *= mix(1.0, sl_crease, sl_up);
        // albumlook: the foot sits in the bed: grains heaped against it over the last few millimetres (ragged, the
        // bed's own colour, damp and matte), and nothing of the board's edge shows below the sand line
        if (sl_bed.w > 0.0 && sl_isAir < 0.5) {
            float sl_hb = sl_wpo.y - sl_bedY;
            float2 sl_gq = float2(sl_wpo.x + sl_wpo.z, sl_wpo.y) * 3.1;
            float sl_gn = sl_vnoise(sl_gq) * 0.6 + sl_vnoise(sl_gq * 3.7) * 0.4;
            float sl_g = 1.0 - smoothstep(0.15, 0.85, sl_hb + (sl_gn - 0.5) * 0.7);
            float sl_gr = 0.7 + 0.6 * sl_vhash(floor(sl_gq * 6.0));
            _surface.diffuse.rgb = mix(_surface.diffuse.rgb, sl_bed.rgb * 0.45 * sl_gr * sl_light, sl_g * sl_bed.w * 0.8);
            _surface.roughness = mix(_surface.roughness, 1.0, sl_g);
            _surface.clearCoat *= 1.0 - sl_g;
        }
    }
    // the laminate's sheen: broad and soft, and only toward grazing (Fresnel); face-on it barely veils the print
    {
        float3 sl_vv = normalize(-_surface.position);
        float sl_ndv = saturate(dot(normalize(_surface.normal), sl_vv));
        _surface.clearCoat *= mix(0.25, 1.0, pow(1.0 - sl_ndv, 3.0));
        // albumlook: the film's gloss no wetter than a soaked laminate: at the build's 0.14 to 0.3 the record's ring in
        // the wrap caught the bright surround as a pale disc that popped in and out for a frame or two as the board
        // rocked (gone with the coat off, AQ_SLEEVE_EXP=nocoat); blurred, it is a broad soft sheen
        if (sl_bed.w > 0.0) { _surface.clearCoatRoughness = max(_surface.clearCoatRoughness, 0.45); }
    }
    float2 sl_uv = _surface.diffuseTexcoord;
    float4 sl_cm = sl_coat.sample(sl_s, sl_uv);
    float sl_pocket = sl_cm.b * sl_pocketGain;
    _surface.metalness = mix(_surface.metalness, 1.0, sl_pocket * 0.9);
    _surface.roughness = mix(_surface.roughness, 0.16, sl_pocket);
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.80, 0.84, 0.84), sl_pocket * 0.75);
    // silt: a fine, matte film; thicker in the low spots of the warp and toward the lower edge
    float sl_n = sl_vnoise(sl_uv * 23.0) * 0.55 + sl_vnoise(sl_uv * 71.0) * 0.30 + sl_vnoise(sl_uv * 6.0) * 0.15;
    // (round 5: on a standing board the film only over the last few centimetres, not the lower half: from the couch the
    // pale film read as a white haze band dissolving the foot)
    float sl_lower = mix(1.0, smoothstep(0.88, 1.0, sl_uv.y) * 0.7, sl_siltBottom);
    float sl_cov = saturate((sl_silt * sl_lower * 1.35 - (1.0 - sl_n) * 0.75) * 2.2);
    // a retired sleeve (round 3): the board soaked through and dull, its print sunk into wet grey-brown card
    // (it must never read as a second album), and sand creeping in over it from the edges as it goes under
    if (sl_dull > 0.0) {
        float sl_dl = dot(_surface.diffuse.rgb, float3(0.2126, 0.7152, 0.0722));
        // soaked board is dark (wet card is a fraction as bright as dry); the print barely shows through
        _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.105, 0.088, 0.07) * (0.9 + 0.2 * sl_dl), sl_dull);
        _surface.roughness = mix(_surface.roughness, 0.6, sl_dull);
        _surface.clearCoat *= 1.0 - sl_dull * 0.8;
        float sl_edge = min(min(sl_uv.x, 1.0 - sl_uv.x), min(sl_uv.y, 1.0 - sl_uv.y));
        float sl_creep = saturate((sl_silt * 0.62 - sl_edge + (sl_n - 0.5) * 0.10) * 16.0);
        sl_cov = max(sl_cov, sl_creep * sl_dull);
    }
    // (on a retired board: darker, damp and grainy, as the bed's own top layer is)
    float sl_grain = mix(1.0, 0.7 + 0.6 * sl_vnoise(sl_uv * 260.0), sl_dull);
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, mix(float3(0.52, 0.47, 0.39), float3(0.29, 0.26, 0.21), sl_dull) * (0.85 + 0.3 * sl_n) * sl_grain, sl_cov);
    _surface.roughness = mix(_surface.roughness, 0.95, sl_cov);
    _surface.metalness *= 1.0 - sl_cov;
    _surface.clearCoat *= 1.0 - sl_cov;
    // albumlook: while it crosses the surface, the meniscus where the water climbs the board, seen from below: a
    // thin silvery line (the underside of the surface mirrors the lit water) right across the join with the part
    // in the air, wavering a little
    if (sl_clip > 0.0 && sl_bed.w > 0.0) {
        float3 sl_mp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float sl_md = sl_waterline - sl_mp.y - 0.08 * sin(sl_mp.x * 0.9 + scn_frame.time * 5.0);
        float sl_mb = exp(-sl_md * sl_md / 0.10) * step(-0.2, sl_md);
        _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.62, 0.66, 0.66) * sl_light, sl_mb * 0.8);
        _surface.clearCoat = mix(_surface.clearCoat, 1.0, sl_mb);
    }
    """

    /// albumlook: the copy of the album in the AIR (above the waterline, while it crosses the surface, going in or
    /// coming out). No SceneKit light reaches it: the key and the bar are the light under the water, and the bar
    /// hangs behind it, shining down past its back. It is lit as the tank's other things in the air are
    /// (`AquariumTank.airLitFragment`): the dim room, the lit water glowing up at it from just below (strongest
    /// near the surface), the fixture only where the board's top edge and back face it. So its room-side face is
    /// much darker than the part under water (in a blue night tank close to a silhouette), crisp (no haze, no
    /// caustics, no water tint), and when it has been under water (sl_airP.w) it is wet: a glossier film with water
    /// running off it in thin moving streaks that catch the water's glow. Discards below the waterline, so every
    /// part of the copy (the sticker's edge too) clips.
    static let sleeveAirFragment = """
    float sl_ahash(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }
    float sl_anoise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(sl_ahash(i), sl_ahash(i + float2(1, 0)), u.x), mix(sl_ahash(i + float2(0, 1)), sl_ahash(i + float2(1, 1)), u.x), u.y);
    }

    #pragma arguments
    float4 aq_fixLight;
    float4 sl_airP;
    float sl_airRoom;
    float3 sl_airUp;

    #pragma body
    float3 aWp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    if (aWp.y < sl_airP.x) discard_fragment();
    float3 aN = normalize(_surface.normal);
    float3 aV = normalize(-_surface.position);
    float3 aNw = normalize((scn_frame.inverseViewTransform * float4(aN, 0.0)).xyz);
    float3 aVw = normalize((scn_frame.inverseViewTransform * float4(aV, 0.0)).xyz);
    float aWet = sl_airP.w;
    float aUp = aWp.y - sl_airP.x;                       // cm above the water
    float3 aL = aq_fixLight.rgb;
    float aLv = max(max(aL.r, aL.g), aL.b);
    float3 aTank = (float3(0.06, 0.11, 0.11) + aL * 0.07) * (0.25 + 0.75 * aLv);
    float3 aRoom = float3(0.018, 0.016, 0.014) * sl_airRoom;
    float3 aCeil = float3(0.008, 0.008, 0.009) + aL * 0.012;
    // the fixture: a long bar at (any x, sl_airP.y, sl_airP.z)
    float3 aToBar = float3(0.0, sl_airP.y - aWp.y, sl_airP.z - aWp.z);
    float aBarD = length(aToBar);
    float3 aLb = aToBar / max(1e-3, aBarD);
    // running water: thin streaks down the face, wavering, sliding down at a few cm/s and thinning out above
    // (world space, cm: the copy's materials include the sticker's edge, which has no texture coordinates)
    // (round 2: water sheeting off is a faint vertical darkening with the odd glint, not bright lines; columns in x
    // only, so they stay vertical on a leaning board, softly wavering)
    float aCol = aWp.x * 0.9 + 0.35 * sin(aWp.y * 0.21 + aWp.x * 0.13);
    float aSheet = smoothstep(0.55, 0.85, sl_anoise(float2(aCol, aWp.y * 0.04 + scn_frame.time * 0.12)));
    aSheet *= smoothstep(0.3, 0.6, sl_anoise(float2(aCol * 0.11, 3.1))) * aWet;
    float3 aNs = normalize(aNw + float3(0.10, -0.06, 0.0) * aSheet * (sl_anoise(float2(aCol * 3.0, aWp.y * 0.9)) - 0.5));
    // light: the room, the water's glow from below (a horizontal bright plane just under it), the fixture's spill,
    // and (round 2) the tank's own light thrown up off the surface and the bed (sl_airUp: the key's colour and level,
    // so a bright tank keeps the print and its hue in the air, a dim blue one gives a near silhouette)
    float aNear = exp(-aUp / 3.5);
    float3 aIrr = aRoom * 2.2 + aTank * (0.08 + 0.60 * max(0.0, -aNw.y) + 0.30 * aNear) + aL * 0.40 * max(0.0, dot(aNw, aLb)) / (1.0 + aBarD * 0.04)
                + sl_airUp * (0.55 + 0.45 * aNear) * (0.75 + 0.25 * max(0.0, -aNw.y));
    float3 aBase = _surface.diffuse.rgb * (1.0 - 0.18 * aWet) * (1.0 - 0.10 * aSheet);
    // the film: a dry shrink wrap is a little glossy; a wet board is a wet mirror
    float3 aR = reflect(-aVw, aNs);
    float aRough = mix(0.35, 0.10, aWet);
    float aDown = smoothstep(0.03, 0.22 + aRough * 0.35, -aR.y);
    float aUpR = smoothstep(0.05, 0.55 + aRough * 0.3, aR.y);
    float3 aEnv = mix(mix(aRoom, aTank * 1.4, aDown), aCeil, aUpR);
    aEnv += aL * pow(max(0.0, dot(aR, aLb)), mix(30.0, 160.0, aWet)) * 1.6;
    float aNV = clamp(dot(aNs, aVw), 0.0, 1.0);
    float aF5 = pow(1.0 - aNV, 5.0);
    float aF = (0.04 + 0.96 * aF5) * mix(0.5, 1.0, aWet);
    float3 aOut = aBase * aIrr + aF * aEnv;
    // the odd glint where the sheet of water bulges
    aOut += aSheet * smoothstep(0.93, 0.99, sl_anoise(float2(aCol * 5.0, aWp.y * 1.3 + scn_frame.time * 0.5))) * (aTank * 0.5 + sl_airUp * 0.15);
    // the meniscus climbing the board just above the waterline: a fine bright wet line
    float aMen = exp(-aUp * aUp / 0.04);
    aOut = mix(aOut, aOut * 1.25 + aTank * 0.8 + sl_airUp * 0.08, aMen * 0.75);
    _output.color = float4(aOut, 1.0);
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
    // contact shade under a resting sleeve's foot (negative values, round 3b)
    _surface.diffuse.rgb *= 1.0 - 0.74 * saturate(-sl_d.g);   // (round 6: was 0.68; round 5: 0.55)
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(0.47, 0.44, 0.38), sl_dep * 0.45);   // round 4: grey mulm film on gravel
    """
}
