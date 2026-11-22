import Foundation
import SceneKit
import simd

// The swim deformation: one SceneKit geometry shader modifier, shared by every species and
// every way of building a fish (ring body, photo-skinned body, generated mesh). Works in model
// space: nose +X, total length 1, x in [-0.5, 0.5], up +Y, right side +Z; s = 0.5 - x runs from
// the nose (0) to the tail tip (1).
//
// Per vertex:
//  1. part-specific pose: pectoral fins swing about their hinge, built eyes turn about their
//     centre, median fins fold down when bursting and flutter, the gill cover lifts with each
//     breath, the jaw drops;
//  2. the spine: a circular arc of curvature `kappa` about the pivot (turning bend plus the
//     C-start), exact in arc length so the body never stretches;
//  3. the travelling wave (KSK 5.1): lateral w(s) = A (e0 + (1 - e0) s^2) sin(k s - phase), the
//     caudal fin lagging a little more; each cross-section is rotated by the local slope, so the
//     body keeps its thickness instead of shearing.
//
// Uniforms are set per fish on its own material copies (textures and programs stay shared). The phase is integrated on the CPU (FishLocomotion),
// never time * constant, so frequency changes never pop.
//
// Wave formulas adapted, with permission, from the KSK BAITS Bass Aquarium by kskbaits.

public struct FishSwimUniforms {
    /// x: phase (rad), y: lateral tail amplitude (TL units), z: wave number 2 pi / wavelength, w: caudal lag (rad).
    public var wave = SIMD4<Float>(0, 0, 2 * .pi, 0.9)
    /// x: spine curvature (rad per body length, + bends the ends to the right / +z), y: vertical head lift,
    /// z: pectoral flutter phase, w: fin erection 0 (folded) ... 1 (raised).
    public var bend = SIMD4<Float>(0, 0, 0, 1)
    /// x: right pectoral angle, y: left pectoral angle (0 folded back, pi/2 straight out), z: breath 0...1,
    /// w: mouth gape 0...1.
    public var fins = SIMD4<Float>(0.5, 0.5, 0, 0)
    /// x: eye yaw (+ looks to the fish's left), y: eye pitch, z, w: spare.
    public var life = SIMD4<Float>(0, 0, 0, 0)
    /// Extra glint of the iridescent stripe (the flash of a startled tetra rolling), 0...1.
    public var flash: Float = 0
    /// Round 4: each eye on its own (FishGaze.shader): right yaw, right pitch, left yaw, left pitch. Read only by the
    /// eye part's program (`fs_eye`).
    public var eye = SIMD4<Float>(0, 0, 0, 0)
    /// Third pass: this fish's colour shift (FishLook): hue, saturation, brightness, contrast deltas; 0 as painted.
    public var look = SIMD4<Float>(0, 0, 0, 0)

    public init() {}

    /// Set on the fish's own material copies. (Values set on an SCNGeometry only bind to modifiers
    /// installed on that geometry, not to its materials' modifiers, so each fish owns light material
    /// copies; textures and compiled programs stay shared.)
    func apply(to g: SCNGeometry) {
        let w = NSValue(scnVector4: SCNVector4(wave)), b = NSValue(scnVector4: SCNVector4(bend))
        let f = NSValue(scnVector4: SCNVector4(fins)), l = NSValue(scnVector4: SCNVector4(life))
        let fl = NSNumber(value: flash)
        for m in g.materials {
            m.setValue(w, forKey: "fs_wave")
            m.setValue(b, forKey: "fs_bend")
            m.setValue(f, forKey: "fs_fins")
            m.setValue(l, forKey: "fs_life")
            m.setValue(fl, forKey: "fs_flash")
            m.setValue(NSValue(scnVector4: SCNVector4(eye)), forKey: "fs_eye")
            m.setValue(NSValue(scnVector4: SCNVector4(look)), forKey: "fs_look")
        }
    }

    /// The per-frame set, but only the uniforms each material's shaders actually read (`masks[i]` for
    /// `g.materials[i]`, from `FishUniformMask.masks(for:)`). Setting a SceneKit uniform costs about a
    /// microsecond, and most parts read two or three of the five, so this is the cheap path every frame.
    func apply(to g: SCNGeometry, masks: [FishUniformMask], extra: [(FishUniformMask, String, NSValue)] = []) {
        let mats = g.materials
        var w: NSValue?, b: NSValue?, f: NSValue?, l: NSValue?, fl: NSNumber?
        for (i, m) in mats.enumerated() {
            let k = i < masks.count ? masks[i] : .all
            if k.contains(.wave) { if w == nil { w = NSValue(scnVector4: SCNVector4(wave)) }; m.setValue(w, forKey: "fs_wave") }
            if k.contains(.bend) { if b == nil { b = NSValue(scnVector4: SCNVector4(bend)) }; m.setValue(b, forKey: "fs_bend") }
            if k.contains(.fins) { if f == nil { f = NSValue(scnVector4: SCNVector4(fins)) }; m.setValue(f, forKey: "fs_fins") }
            if k.contains(.life) { if l == nil { l = NSValue(scnVector4: SCNVector4(life)) }; m.setValue(l, forKey: "fs_life") }
            if k.contains(.flash) { if fl == nil { fl = NSNumber(value: flash) }; m.setValue(fl, forKey: "fs_flash") }
            if k.contains(.eye) { m.setValue(NSValue(scnVector4: SCNVector4(eye)), forKey: "fs_eye") }
            if k.contains(.look) { m.setValue(NSValue(scnVector4: SCNVector4(look)), forKey: "fs_look") }
            for (bit, key, v) in extra where k.contains(bit) { m.setValue(v, forKey: key) }
        }
    }
}

/// Which per-frame uniforms a fish material's shader modifiers read (after `#pragma body`; the argument
/// declarations do not count).
public struct FishUniformMask: OptionSet {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    static let wave = FishUniformMask(rawValue: 1), bend = FishUniformMask(rawValue: 2), fins = FishUniformMask(rawValue: 4)
    static let life = FishUniformMask(rawValue: 8), flash = FishUniformMask(rawValue: 16)
    static let scull = FishUniformMask(rawValue: 32), vent = FishUniformMask(rawValue: 64)
    static let inflate = FishUniformMask(rawValue: 128), pfFin = FishUniformMask(rawValue: 256), pfPec = FishUniformMask(rawValue: 512)
    /// Round 4: the eyes' own turn (FishGaze).
    static let eye = FishUniformMask(rawValue: 1024)
    /// Third pass: the fish's own colouring and stress (FishLook).
    static let look = FishUniformMask(rawValue: 2048)
    static let all = FishUniformMask(rawValue: 0xFFFF)

    static let keys: [(FishUniformMask, String)] = [(.wave, "fs_wave"), (.bend, "fs_bend"), (.fins, "fs_fins"), (.life, "fs_life"),
                                                     (.flash, "fs_flash"), (.scull, "fs_scull"), (.vent, "fs_vent"),
                                                     (.inflate, "pf_inflate"), (.pfFin, "pf_fin"), (.pfPec, "pf_pec"),
                                                     (.eye, "fs_eye"), (.look, "fs_look")]

    static func masks(for g: SCNGeometry) -> [FishUniformMask] {
        g.materials.map { m in
            var k = FishUniformMask()
            for src in (m.shaderModifiers ?? [:]).values {
                // every name read after #pragma body, or in the global functions before #pragma arguments
                let body = src.components(separatedBy: "#pragma body").dropFirst().joined()
                let pre = src.components(separatedBy: "#pragma arguments").first ?? ""
                for (bit, key) in keys where body.contains(key) || pre.contains(key) { k.insert(bit) }
            }
            // the shared pose code reads the spine for every part: never skip it
            if !k.isEmpty { k.insert([.wave, .bend]) }
            return k
        }
    }
}

extension SCNVector4 {
    init(_ v: SIMD4<Float>) { self.init(CGFloat(v.x), CGFloat(v.y), CGFloat(v.z), CGFloat(v.w)) }
}

enum FishShaderPart: Int {
    case body = 0, medianFin = 1, pectoral = 2, eye = 4
    /// Trailing ventral filaments (angelfish), swung as a lagging two-link pendulum (FishScullShader.swift).
    case ventral = 5
}

/// Species constants baked into the shader source (one program per species, part and method).
struct FishShaderConstants {
    var bodyFrac: Float
    var e0: Float
    var pivot: Float
    var gillS: Float
    var mouthS: Float
    var eye: SIMD4<Float>
    var pecHinge: SIMD3<Float>
    /// The pose angle the pectoral sheet was built at (0 for procedural fans, the mesh's own for C).
    var pecRest: Float
    var pecScale: Float
    var tailFlatten: Float
    /// Dorsal and anal base heights (TL units) used for folding median fins.
    var dorsalBase: Float
    var analBase: Float
    /// Sculling species (angelfish): tall soft fins, ventral filaments (FishScullShader.swift).
    var scull: FishScullConstants? = nil
}

enum FishSwimShader {
    private static func f(_ v: Float) -> String { String(format: "%.5f", v) }

    /// Geometry modifier source for one part. `tangent`: also rotate the tangent (normal-mapped materials).
    /// Draw-call pass: one program for two parts merged into one element and material (body + built eyes, median fins +
    /// pectorals). The second part's vertices carry u + 2 in their texture coordinate (a repeating texture samples the
    /// same texel), and the shader picks the pose block per vertex.
    static func geometry(_ c: FishShaderConstants, part: FishShaderPart, alt: FishShaderPart?, tangent: Bool) -> String {
        guard let alt else { return geometry(c, part: part, tangent: tangent) }
        let a = preBlock(c, part: part), b = preBlock(c, part: alt)
        let merged = "if (_geometry.texcoords[0].x > 1.5) {\n" + b + "\n} else {\n" + a + "\n}"
        return geometry(c, part: part, tangent: tangent, preOverride: merged, needsEye: part == .eye || alt == .eye)
    }

    static func preBlock(_ c: FishShaderConstants, part: FishShaderPart) -> String {
        let src = geometry(c, part: part, tangent: false, preOnly: true)
        return src
    }

    static func geometry(_ c: FishShaderConstants, part: FishShaderPart, tangent: Bool, preOverride: String? = nil, needsEye: Bool = false,
                         preOnly: Bool = false) -> String {
        var pre = ""
        switch part {
        case .pectoral:
            pre = """
            {
                float side = p.z >= 0.0 ? 1.0 : -1.0;
                float3 H = float3(\(f(0.5 - c.pecHinge.x)), \(f(c.pecHinge.y)), side * \(f(c.pecHinge.z)));
                float ang = side * ((side > 0.0 ? fs_fins.x : fs_fins.y) - \(f(c.pecRest)));
                float3 q = (p - H) * \(f(c.pecScale));
                float ca = cos(ang), sa = sin(ang);
                float3 r = float3(q.x * ca + q.z * sa, q.y, -q.x * sa + q.z * ca);
                // a soft flutter of the outer edge (the fin is a membrane, not a plate)
                float reach = length(q.xz);
                r.y += sin(fs_bend.z * 1.7 - reach * 40.0) * reach * reach * 1.2;
                p = H + r;
                n = float3(n.x * ca + n.z * sa, n.y, -n.x * sa + n.z * ca);
            }
            """
        case .eye:
            pre = """
            {
                float side = p.z >= 0.0 ? 1.0 : -1.0;
                float3 E = float3(\(f(0.5 - c.eye.x)), \(f(c.eye.y)), side * \(f(c.eye.z)));
                // round 4: each eye turns on its own (FishGaze): fs_eye = right yaw, right pitch, left yaw, left pitch
                float yaw = side > 0.0 ? fs_eye.x : fs_eye.z;
                float pit = (side > 0.0 ? fs_eye.y : fs_eye.w) * side;
                float3 q = p - E;
                float cp = cos(pit), sp = sin(pit);
                q = float3(q.x, q.y * cp + q.z * sp, -q.y * sp + q.z * cp);
                n = float3(n.x, n.y * cp + n.z * sp, -n.y * sp + n.z * cp);
                float cy = cos(yaw), sy = sin(yaw);
                q = float3(q.x * cy + q.z * sy, q.y, -q.x * sy + q.z * cy);
                n = float3(n.x * cy + n.z * sy, n.y, -n.x * sy + n.z * cy);
                p = E + q;
            }
            """
        case .medianFin:
            pre = """
            {
                float s0 = 0.5 - p.x;
                float er = 1.0 - fs_bend.w;
                // dorsal and anal fins fold back and down when bursting (KSK fold * (1 - erect))
                if (p.y > \(f(c.dorsalBase)) && s0 < \(f(c.bodyFrac))) {
                    float r = p.y - \(f(c.dorsalBase));
                    p.y = \(f(c.dorsalBase)) + r * (1.0 - 0.55 * er);
                    p.x -= r * 0.75 * er;
                }
                if (p.y < \(f(c.analBase)) && s0 > 0.5 && s0 < \(f(c.bodyFrac))) {
                    float r = \(f(c.analBase)) - p.y;
                    p.y = \(f(c.analBase)) - r * (1.0 - 0.45 * er);
                    p.x -= r * 0.6 * er;
                }
                // membrane flutter, larger toward the free edge
                float edge = max(max(p.y - \(f(c.dorsalBase)), \(f(c.analBase)) - p.y), (s0 - \(f(c.bodyFrac))) * 0.6);
                edge = clamp(edge * 9.0, 0.0, 1.0);
                p.z += sin(fs_bend.z - s0 * 14.0 + edge * 2.0) * edge * edge * 0.006 * (0.4 + 0.6 * fs_bend.w);
                p.z *= mix(1.0, \(f(c.tailFlatten)), smoothstep(\(f(c.bodyFrac + 0.005)), \(f(c.bodyFrac + 0.06)), s0));
            }
            """
        case .body:
            pre = """
            {
                float s0 = 0.5 - p.x;
                // gill cover: the rear rim lifts off the flank with each breath
                float g = smoothstep(\(f(c.gillS - 0.05)), \(f(c.gillS)), s0) * (1.0 - smoothstep(\(f(c.gillS)), \(f(c.gillS + 0.012)), s0));
                float flank = smoothstep(0.2, 0.7, abs(n.z));
                p.z += sign(p.z) * g * flank * fs_fins.z * 0.0065;   // (a little more: the gill covers read from the couch)
                // the jaw drops (mouth breathing, a gape)
                float m = 1.0 - smoothstep(0.0, \(f(c.mouthS)), s0);
                if (p.y < -0.002) { p.y -= m * fs_fins.w * 0.012; }
                p.z *= mix(1.0, \(f(c.tailFlatten)), smoothstep(\(f(c.bodyFrac + 0.005)), \(f(c.bodyFrac + 0.06)), s0));
            }
            """
        case .ventral:
            break
        }
        if let own = FishScullShader.pre(c, part: part) { pre = own }   // sculling species (angelfish)
        if preOnly { return pre }
        if let po = preOverride { pre = po }

        let tangentLine = tangent ? """
            {
                float3 tg = _geometry.tangent.xyz;
                _geometry.tangent.xyz = float3(tg.x * cs + tg.z * sn, tg.y, -tg.x * sn + tg.z * cs);
            }
            """ : ""

        return """
        #pragma arguments
        float4 fs_wave;
        float4 fs_bend;
        float4 fs_fins;
        float4 fs_life;
        """ + (c.scull != nil ? "\nfloat4 fs_scull;\nfloat4 fs_vent;\n" : "\n") + (part == .eye || needsEye ? "float4 fs_eye;\n" : "") + """

        #pragma body
        float3 p = _geometry.position.xyz;
        float3 n = _geometry.normal;
        """ + "\n" + pre + "\n" + """
        float s = 0.5 - p.x;
        // travelling wave (KSK lateral), caudal lagging behind the body
        float A = fs_wave.y, k = fs_wave.z;
        float e0 = \(f(c.e0));
        float env = e0 + (1.0 - e0) * s * s;
        float denv = 2.0 * (1.0 - e0) * s;
        float lag = fs_wave.w * smoothstep(\(f(c.bodyFrac - 0.08)), 1.0, s);
        float arg = k * s - fs_wave.x - lag;
        float w = A * env * sin(arg);
        float dw = A * (denv * sin(arg) + env * k * cos(arg));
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
        // the head lifts or dips a little (pitching into a manoeuvre)
        float hl = max(0.0, 0.3 - s);
        float yo = p.y + fs_bend.y * hl * hl;
        _geometry.position.xyz = float3(xo, yo, zo);
        _geometry.normal = float3(n.x * cs + n.z * sn, n.y, -n.x * sn + n.z * cs);
        """ + "\n" + tangentLine
    }

    /// Surface modifier for skins: the cardinal's neon stripe is structural colour, so its hue swings
    /// from green-cyan face on to violet-blue at grazing angles; silver areas get a metallic sheen.
    /// Detects the stripe and the silver from the albedo, so it works for all three methods.
    static let skinSurface = FishLookShader.inject("""
    #pragma arguments
    float fs_iridGlow;
    float fs_neon;
    float fs_silver;
    float fs_flash;
    float fs_bright;

    #pragma body
    float3 c = _surface.diffuse.rgb;
    // (fishlook follow-up: `fs_neon` scales the stripe test per material, FishSpecies.meshNeon; 1 the tetras' as before,
    // 0 for fish that are simply blue: any saturated blue texel passed it, and the blue tang was lit like daylight)
    float cy = clamp((min(c.g, c.b) - c.r) * 3.2 - 0.12, 0.0, 1.0) * fs_neon;
    float mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
    float sat = (mx - mn) / max(mx, 1e-3);
    float silver = clamp((0.3 - sat) * 4.0, 0.0, 1.0) * smoothstep(0.28, 0.55, mx);
    float ndv = clamp(dot(normalize(_surface.normal), normalize(_surface.view)), 0.0, 1.0);
    float3 hueFace = float3(0.05, 0.62, 0.78);
    float3 hueGraze = float3(0.10, 0.12, 0.85);
    float3 irid = mix(hueGraze, hueFace, smoothstep(0.05, 0.85, ndv));
    _surface.diffuse.rgb = mix(c, irid * 0.35, cy * 0.75);
    // (fishlook: the stripe is a stack of reflecting platelets: what it returns is the bright water above it, mirrored, so
    // it is strongest where its reflection points up and changes as the fish rolls and turns, and it stays bright on a
    // fish in shade; fs_iridGlow from 0.55 to 1.1, the brightest thing on the fish as on a real neon)
    float3 iR = reflect(-normalize(_surface.view), normalize(_surface.normal));
    float iUp = dot(iR, normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz));
    _surface.emission.rgb += irid * cy * (fs_iridGlow * (0.3 + 0.45 * ndv + 0.6 * smoothstep(-0.4, 0.7, iUp)) + 2.5 * fs_flash);
    // (fishlook round 3: a silver flank, fs_silver above 0.5 (the hatchetfish), reads as bright cool silver, not as a metal
    // mirror of the green surround: its texels held neutral and cool and lifted, little metal, a smooth coat)
    float silverK = silver * smoothstep(0.5, 1.0, fs_silver);
    _surface.metalness = mix(_surface.metalness, mix(0.55, 0.2, smoothstep(0.5, 1.0, fs_silver)), max(cy * 0.6, silver * min(1.0, fs_silver)));
    _surface.roughness = mix(_surface.roughness, 0.3, silverK);
    float sLum = dot(_surface.diffuse.rgb, float3(0.3, 0.59, 0.11));
    _surface.diffuse.rgb = mix(_surface.diffuse.rgb, min(sLum * 1.5, 1.1) * float3(0.94, 1.0, 1.07), silverK * 0.8);
    _surface.roughness = mix(_surface.roughness, 0.22, cy * 0.7);
    // brightfish-2: in a bright tank (fs_bright > 0) the pale albedo is scaled down (linear luminance over about 0.06
    // to 0.35), so a strong key and a steep curve keep it under the shoulder; 0 leaves the build look exactly
    // (and its colour held: the strong key and the shoulder of the curve bleach a pale-yellow and lilac flank toward
    // white, so the hues are pushed back out by the same share; a grey or silver flank is unchanged by this)
    if (fs_bright > 0.0) {
        float3 dd = _surface.diffuse.rgb;
        float dl = dot(dd, float3(0.3, 0.59, 0.11));
        dd = max(float3(0.0), dl + (dd - dl) * (1.0 + 1.2 * (1.0 - fs_bright)));
        _surface.diffuse.rgb = dd * mix(1.0, fs_bright, smoothstep(0.06, 0.35, dot(c, float3(0.3, 0.59, 0.11))));
    }
    """)

    /// Surface modifier for fins: a warm glow when the light comes through the membrane toward the
    /// eye (KSK backlit). Translucency, not emission of its own.
    static let finSurface = FishLookShader.inject("""
    #pragma arguments
    float fs_backlit;
    float fs_bright;

    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 Lup = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    // light gets through to the viewer only when the light and the eye are on opposite sides of the sheet
    float nl = dot(N, Lup), nv = dot(N, V);
    // (brightfish-2: in a bright tank no constant share: lit only where light really comes through, and a little
    // denser pigment, so a pale fin reads as tissue against the bright water, not as glass)
    float through = clamp(-nl * sign(nv), 0.0, 1.0) * smoothstep(0.05, 0.4, abs(nv)) * 0.8 + (fs_bright > 0.0 ? 0.0 : 0.12);
    if (fs_bright > 0.0) { _surface.diffuse.rgb *= fs_bright; }
    _surface.emission.rgb += _surface.diffuse.rgb * float3(1.12, 1.05, 0.85) * through * fs_backlit;
    _surface.roughness = mix(1.0, _surface.roughness, smoothstep(0.03, 0.35, abs(nv)));
    """)

    /// Fragment modifier for translucent parts: the water medium, applied so the haze is weighted
    /// by the coverage (premultiplied output).
    static let translucentFragment = AQShaders.mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + AQShaders.mediumArguments + "\n" + """

    #pragma transparent
    #pragma body
    """ + "\n" + AQShaders.worldPos + "\n" + """
    // a membrane seen edge on is nearly invisible: fade everything, the grazing specular included
    float aq_edge = smoothstep(0.03, 0.35, abs(dot(normalize(_surface.normal), normalize(_surface.view))));
    _output.color *= aq_edge;
    float3 hzs = aq_medium(float3(0.0), aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    _output.color.rgb = aq_medium(_output.color.rgb, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0) + hzs * _output.color.a;
    """
}
