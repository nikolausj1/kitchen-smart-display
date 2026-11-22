import Foundation
import simd

// Shader pieces for sculling species (the angelfish), plugged into FishSwimShader.geometry by
// `FishScullShader.pre(_:part:)` (the per-part pose, before the shared spine and body wave):
//
// - tall median fins as soft membranes: each point's height beyond the body edge (from the outline,
//   a small piecewise-linear table) weights the motion, growing toward the tips: a sweep back about
//   the fin base (speed, acceleration, the dart's fold) with the tips curling more than the base; the
//   dorsal and anal tips lagging opposite ways in a pitch; the tips trailing sideways in turns; and a
//   ripple travelling along the fin from the front to the trailing edge (phase fs_life.w), strongest
//   on the trailing half, as a real angelfish's rays undulate;
// - the caudal: the same sideways lag and a smaller ripple;
// - the ventral filaments: a two-link pendulum about their root (sideways and fore and aft), the
//   displacement growing with the square of the distance along the filament so the tip lags the
//   root; on the Meshy mesh their outward splay is pulled in toward the midline.
//
// fs_scull: x sideways flex at the fin tip (TL), y sweep back (rad), z ripple amplitude (TL), w pitch lag (rad).
// fs_vent: sideways angle at the root and the tip, sweep-back angle at the root and the tip (rad).

/// Baked per species and method: the body outline for the fin weights and the filament line.
struct FishScullConstants {
    var top: [Float]            // body edge above the axis at s = i * bodyFrac / (n - 1)
    var bottom: [Float]         // body edge below the axis (positive)
    var bodyFrac: Float
    var finHeight: Float
    var caudalReach: Float
    var dorsalFold: Float
    var analFold: Float
    var rippleK: Float
    var ventRoot: SIMD2<Float>  // (s, h)
    var ventTip: SIMD2<Float>
    /// Fraction of the filaments' outward splay kept (1 = as built), and the half spacing they converge to.
    var ventSqueeze: Float
    var ventZ0: Float

    init(outline o: FishOutline, spec sc: FishScullSpec, mesh: Bool, stations n: Int = 13) {
        bodyFrac = o.bodyFrac
        top = (0..<n).map { o.top(Float($0) / Float(n - 1) * o.bodyFrac) }
        bottom = (0..<n).map { o.bottom(Float($0) / Float(n - 1) * o.bodyFrac) }
        finHeight = sc.finHeight
        caudalReach = sc.caudalReach
        dorsalFold = sc.dorsalFold
        analFold = sc.analFold
        rippleK = 2 * .pi / sc.rippleWavelength
        ventRoot = mesh ? sc.meshVentralRoot : sc.ventralRoot
        ventTip = mesh ? sc.meshVentralTip : sc.ventralTip
        ventSqueeze = mesh ? sc.meshVentralSqueeze : 1
        ventZ0 = mesh ? 0.012 : 0
    }
}

enum FishScullShader {
    private static func f(_ v: Float) -> String { String(format: "%.5f", v) }
    private static func arr(_ a: [Float]) -> String { a.map { f($0) }.joined(separator: ", ") }

    /// The pose for one part of a sculling species, or nil to keep the shared one.
    static func pre(_ c: FishShaderConstants, part: FishShaderPart) -> String? {
        guard let k = c.scull else { return nil }
        switch part {
        case .medianFin: return medianFin(k)
        case .ventral: return ventral(k)
        default: return nil
        }
    }

    static func medianFin(_ k: FishScullConstants) -> String {
        let n = k.top.count
        let ds = k.bodyFrac / Float(n - 1)
        return """
        {
            float s0 = 0.5 - p.x;
            float OT[\(n)] = { \(arr(k.top)) };
            float OB[\(n)] = { \(arr(k.bottom)) };
            float fi = clamp(s0 / \(f(ds)), 0.0, \(f(Float(n - 1) - 0.001)));
            int i0 = int(fi);
            float fr = fi - float(i0);
            float topY = mix(OT[i0], OT[i0 + 1], fr);
            float botY = -mix(OB[i0], OB[i0 + 1], fr);
            float rc = s0 - \(f(k.bodyFrac));
            float er = 1.0 - fs_bend.w;
            float rip = fs_scull.z;
            bool caudal = rc > -0.012 && p.y < 0.06 + 0.65 * rc && p.y > -0.06 - 0.8 * rc;
            if (caudal) {
                float w = clamp(rc / \(f(k.caudalReach)), 0.0, 1.0);
                p.z += fs_scull.x * w * w * 0.45;
                p.z += rip * 0.45 * w * w * sin(\(f(k.rippleK)) * (rc * 1.1 + abs(p.y) * 0.7) - fs_life.w * 1.2 + 0.8);
            } else if (p.y > topY) {
                // dorsal: sweep about the base, tips curling more; sideways trail; the ripple
                float r = p.y - topY;
                float w = clamp(r / \(f(k.finHeight)), 0.0, 1.0);
                float th = (fs_scull.y + fs_scull.w + er * \(f(k.dorsalFold))) * (0.3 + 0.7 * w);
                p.x -= r * sin(th);
                p.y = topY + r * cos(th) - r * er * 0.08;
                // behind the body the dorsal's tip overlaps the caudal: there it flexes with the caudal (so in a
                // hard turn it cannot swing through the tail's plane)
                float behind = smoothstep(\(f(k.bodyFrac - 0.05)), \(f(k.bodyFrac + 0.06)), s0 + r * 0.55);
                p.z += fs_scull.x * w * w * mix(1.0, 0.5, behind);
                float u = s0 + r * 0.85;
                float trail = 0.45 + 0.55 * smoothstep(0.42, 0.72, s0 + r * 0.3);
                float ar = rip * pow(w, 1.25) * trail;
                float ph = \(f(k.rippleK)) * u - fs_life.w;
                p.z += ar * sin(ph);
                // tilt the membrane's normal with the wave so the light runs along it
                float zx = -ar * \(f(k.rippleK)) * cos(ph);
                float zy = ar * \(f(k.rippleK)) * 0.85 * cos(ph) + fs_scull.x * 2.0 * w / \(f(k.finHeight));
                n = normalize(n + float3(-zx, -zy, 0.0) * n.z);
            } else if (p.y < botY) {
                // anal: the same, mirrored (the pitch lag sweeps it the other way)
                float r = botY - p.y;
                float w = clamp(r / \(f(k.finHeight * 1.25)), 0.0, 1.0);
                float th = (fs_scull.y - fs_scull.w + er * \(f(k.analFold))) * (0.3 + 0.7 * w);
                p.x -= r * sin(th);
                p.y = botY - r * cos(th) + r * er * 0.06;
                float behindA = smoothstep(\(f(k.bodyFrac - 0.05)), \(f(k.bodyFrac + 0.06)), s0 + r * 0.55);
                p.z += fs_scull.x * w * w * mix(1.1, 0.5, behindA);
                float u = s0 + r * 0.85;
                float trail = 0.45 + 0.55 * smoothstep(0.42, 0.72, s0 + r * 0.3);
                float ar = rip * pow(w, 1.25) * trail;
                float ph = \(f(k.rippleK)) * u - fs_life.w + 0.9;
                p.z += ar * sin(ph);
                float zx = -ar * \(f(k.rippleK)) * cos(ph);
                float zy = -ar * \(f(k.rippleK)) * 0.85 * cos(ph) - fs_scull.x * 2.2 * w / \(f(k.finHeight * 1.25));
                n = normalize(n + float3(-zx, -zy, 0.0) * n.z);
            }
        }
        """
    }

    static func ventral(_ k: FishScullConstants) -> String {
        let R = SIMD2<Float>(0.5 - k.ventRoot.x, k.ventRoot.y)
        let D = SIMD2<Float>(-(k.ventTip.x - k.ventRoot.x), k.ventTip.y - k.ventRoot.y)
        let len = simd_length(D)
        let d0 = D / len
        return """
        {
            float2 R = float2(\(f(R.x)), \(f(R.y)));
            float2 d0 = float2(\(f(d0.x)), \(f(d0.y)));
            float2 nb = float2(\(f(d0.y)), \(f(-d0.x)));      // in the side plane, pointing back and up
            float len = \(f(len));
            float l = clamp(dot(p.xy - R, d0) / len, 0.0, 1.15);
            float g = smoothstep(0.0, 0.55, l);
            float sz = p.z >= 0.0 ? 1.0 : -1.0;
            p.z = sz * (abs(p.z) * mix(1.0, \(f(k.ventSqueeze)), g) + \(f(k.ventZ0)) * g * (1.0 - \(f(k.ventSqueeze))));
            float lat = len * (fs_vent.x * l + (fs_vent.y - fs_vent.x) * l * l);
            float fore = len * (fs_vent.z * l + (fs_vent.w - fs_vent.z) * l * l);
            p.z += lat;
            p.xy += nb * fore;
            // keep the length: pull back along the filament by the arc's sag
            p.xy -= d0 * (lat * lat + fore * fore) / max(2.0 * len * max(l, 0.05), 1e-3) * l;
        }
        """
    }

    /// (silverdollar round 2) Skin surface for a silver flank made of small mirror scales, without any emission: the
    /// silver texels' colour is held to a mid-grey base (`fs_base`) and lifted where the flank reflects the bright water
    /// above (`fs_band`, a broad band on the upper flank that moves with the body's curve, roll and bend) and where it faces
    /// the key from above the glass (`fs_flash`: the whole side flashes when turned square to it and goes grey turned
    /// away). Every term reads the normal-mapped normal, whose scale tilts (sampled without mips) make single scales
    /// brighter or darker than their neighbours as the angle changes. Pigment (the back, the spots, the eye) is left alone.
    static let silverScaleSurface = FishLookShader.inject("""
    #pragma arguments
    float fs_base;
    float fs_band;
    float fs_flash;
    float fs_sheen;
    float fs_mirror;
    float fs_metal;

    #pragma body
    float3 c = _surface.diffuse.rgb;
    float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
    float sat = (mx - mn) / max(mx, 1e-3);
    float silver = clamp((0.34 - sat) * 4.0, 0.0, 1.0) * smoothstep(0.16, 0.45, mx);
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 up = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float3 R = reflect(-V, N);
    float3 key = normalize(up * 0.45 + float3(0.0, 0.0, 0.89));
    // (round 3: a narrow lobe, was a power of 4 that held a steady glow on any fish side on: only the part of the flank
    // whose normal lines up flashes, a band that slides across the disc as it yaws past the light; and a cap below white)
    float flash = pow(clamp(dot(R, key), 0.0, 1.0), 20.0);
    // fishlook round 3: a bright, cool silver disc. (Round 2 made the silver texels a metal mirror of the surround; the
    // surround is green plants and dark water, so the flank came out olive-grey clay.) The silver texels are held neutral
    // and cool (the plate's olive taken out), lifted to `fs_base`, a little brighter where the reflection points up
    // (`fs_band` the contrast) and in the narrow flash toward the key, capped below white; only a trace of metal
    // (`fs_metal`) with a smooth coat for the sheen. The pigment (the olive back, the spots, the eye) is untouched.
    float col = mix(1.0 - fs_band, 1.0, smoothstep(-0.7, 0.35, dot(R, up)));
    // (a vertical flank gets almost none of the overhead key and only the dim, level surround, so a plain diffuse silver
    // came out mid grey: the gain goes past 1, which a real silver flank's mirror platelets do by sending the downwelling
    // light sideways; it scales the light the fish actually gets, so a silver dollar in shade is still dark)
    float k = min(fs_base * col + fs_flash * flash, 1.75);
    float lum = dot(c, float3(0.3, 0.59, 0.11));
    float3 cool = mix(c, lum * float3(0.94, 1.0, 1.07), 0.8);
    _surface.diffuse.rgb = mix(c, cool * k, silver);
    _surface.metalness = mix(_surface.metalness, fs_metal, silver);
    _surface.roughness = mix(_surface.roughness, 0.3, silver);
    """)

    /// Fin surface for tall membranes: besides the light that comes straight through the sheet (as the
    /// shared fin surface), a vertical membrane lit from above carries light along itself (scattering in
    /// the tissue), so it glows softly even edge-lit; pale rays glow more than the dark pigment.
    static let membraneSurface = FishLookShader.inject("""
    #pragma arguments
    float fs_backlit;
    float fs_bright;

    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 Lup = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float nl = dot(N, Lup), nv = dot(N, V);
    float through = clamp(-nl * sign(nv), 0.0, 1.0) * smoothstep(0.05, 0.4, abs(nv)) * 0.8;
    // brightfish-2: in a bright tank (fs_bright > 0) the pale membrane loses its constant self-light (against bright
    // water it read as glass) and takes a little more pigment; light coming through it still glows
    if (fs_bright > 0.0) { _surface.diffuse.rgb *= fs_bright; }
    float3 d = _surface.diffuse.rgb;
    float pale = smoothstep(0.08, 0.5, max(d.r, max(d.g, d.b)));
    float paleK = fs_bright > 0.0 ? 0.15 : 1.0;
    _surface.emission.rgb += d * float3(1.06, 1.04, 0.96) * ((0.14 + 0.8 * pale) * paleK + through) * fs_backlit;
    // dark pigment is still a wet, thin membrane: a smoky grey where light comes through it, a sheen where
    // its rays catch the light from above, and a faint rim at grazing angles, so black fins read against
    // the dark water as a real angelfish's do
    float dark = 1.0 - pale;
    float3 R = reflect(-V, N);
    float glint = pow(clamp(dot(R, Lup), 0.0, 1.0), 5.0);
    float rim = pow(1.0 - abs(nv), 2.0) * smoothstep(0.03, 0.2, abs(nv));
    _surface.emission.rgb += float3(0.075, 0.08, 0.085) * dark * (0.45 + 1.6 * glint + 0.9 * rim + 1.4 * through) * fs_backlit * 2.4;
    _surface.roughness = mix(1.0, _surface.roughness * mix(1.0, 0.6, dark), smoothstep(0.03, 0.35, abs(nv)));
    """)

    /// Skin surface for silver fish: guanine platelets act as broad, soft mirrors of the bright water
    /// above, so the flank brightens where its reflection points up and the highlight slides over the
    /// body as the fish turns; a faint thin-film tint at grazing angles; dark pigment (the bars) stays matte.
    static let silverSurface = FishLookShader.inject("""
    #pragma arguments
    float fs_sheen;
    float fs_mirror;
    float fs_metal;
    float fs_bright;

    #pragma body
    float3 c = _surface.diffuse.rgb;
    // brightfish-2: a bright tank's pale albedo held below the tone curve's shoulder, and most of the unlit sheen
    // fill gone, so the key's shading and the scale relief show (0: off, the build look)
    float shK = 1.0;
    if (fs_bright > 0.0) { shK = 0.35; }
    float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
    float sat = (mx - mn) / max(mx, 1e-3);
    float silver = clamp((0.34 - sat) * 4.0, 0.0, 1.0) * smoothstep(0.16, 0.45, mx);
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 up = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float3 R = reflect(-V, N);
    float ndv = clamp(dot(N, V), 0.0, 1.0);
    float sky = clamp(dot(R, up) * 0.5 + 0.5, 0.0, 1.0);
    float lobe = pow(sky, 2.5) + 0.25 * pow(sky, 12.0);
    _surface.emission.rgb += c * silver * fs_sheen * shK * (0.12 * shK + lobe) * (0.75 + 0.25 * (1.0 - ndv));
    float3 film = 0.5 + 0.5 * cos(6.2831 * (float3(0.0, 0.33, 0.67) + ndv * 1.4 + 0.15));
    _surface.emission.rgb += film * silver * pow(1.0 - ndv, 3.0) * 0.06 * fs_sheen * shK;
    _surface.metalness = mix(_surface.metalness, fs_metal, silver * fs_mirror);
    _surface.roughness = mix(_surface.roughness, 0.28, silver * fs_mirror);
    _surface.roughness = mix(_surface.roughness, 0.6, (1.0 - silver) * smoothstep(0.25, 0.08, mx));
    if (fs_bright > 0.0) { _surface.diffuse.rgb *= mix(1.0, fs_bright, smoothstep(0.06, 0.35, dot(c, float3(0.3, 0.59, 0.11)))); }
    """)
}
