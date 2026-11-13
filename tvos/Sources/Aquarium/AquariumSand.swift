import Foundation
import SceneKit
import Metal
import MetalKit
import simd

/// The substrate (round 4): FINE NATURAL RIVER GRAVEL, grains 2 to 5 mm, rounded, mixed natural colours.
/// (The class keeps its old name: "sand" in identifiers means the substrate.)
///
/// - The bed is a displaced height field banked up toward the back glass, with drifted mounds from the layout,
///   gravel heaped a little against the base of every stone and root (`contacts`), and low, uneven lumps.
/// - The grain is a baked, seamless pebble tile (`scripts/aquarium/gen_gravel.py`: albedo, normal, and height +
///   ambient occlusion + roughness; 10 cm per tile) drawn by a surface modifier with parallax occlusion mapping
///   (the stones have depth and hide the voids behind them at grazing angles), two differently scaled and rotated
///   layers of the tile height-blended stone by stone so the tiling never repeats, and a macro texture for what
///   collects on an old bed: mulm in the hollows and corners, a faint algae tint, colour drift, contact shade.
/// - The cross-section of the bed pressed against the front glass is a separate strip: the same stones seen
///   side-on through the glass, darker lower down, its top edge broken by the grains.
public final class AquariumSand {
    public let node = SCNNode()
    let tank: AquariumTankSpec
    let seed: UInt32
    /// Things resting on the sand (x, z, radius) that should darken it underneath. Set before `build()`.
    var contacts: [(x: Float, z: Float, r: Float)] = []
    /// Drifted mounds from the layout (x, z, radius, height cm), e.g. banked up under the rock group.
    var mounds: [SIMD4<Float>] = []
    /// Where the sleeves land: the shallow scoop is centred here (x, z, half width, half depth).
    var scoop = SIMD4<Float>(6, -14, 34, 11)
    /// Extra height (cm) added to the bed at (x, z): dents and rims pressed in by things that land (the
    /// sleeve installs it). The rendered bed follows through a geometry modifier the same owner adds.
    public var heightOffset: ((Float, Float) -> Float)?
    /// Parallax occlusion steps for the gravel (0: plain normal-mapped). Set before `build()`.
    var parallaxSteps = 14
    /// Beyond this distance from the front glass (cm) the parallax fades out (the `.appleTV` preset keeps it to
    /// the front 15 cm, where the stones are big on screen).
    var parallaxReach: Float = 80
    private let step: Float = 0.5
    private let tileCm: Float = 8          // the bed's texcoords are (x, z) / 8 cm (the sleeve's dents shader reads them)
    static let gravelTileCm: Float = 10    // one pebble tile
    /// The heap of gravel against the stones and roots, on the bed grid (filled in `build()`, once `contacts` is set).
    private var bank: [Float] = []
    private var bankW = 0, bankH = 0

    init(tank: AquariumTankSpec, random: AquariumRandom) {
        self.tank = tank
        var r = random.fork("sand")
        seed = UInt32(truncatingIfNeeded: r.next())
        if let s = ProcessInfo.processInfo.environment["AQ_GRAVEL_POM"], let n = Int(s) { parallaxSteps = n; envSteps = true }
    }
    private var envSteps = false

    /// The quality preset's parallax (the `AQ_GRAVEL_POM=N` environment override wins, for A/B timing).
    /// Round 4: the bed's material by tank. Gravel (freshwater), fine coral sand (the reef), a plain black floor (the
    /// jellyfish tank), dark fine sand (the blackwater creek, under its leaf litter).
    public enum BedStyle: Int { case gravel = 0, coralSand = 1, blackFloor = 2, darkSand = 3 }
    var style: BedStyle = .gravel
    static func style(for layout: AquariumLayoutChoice) -> BedStyle {
        switch layout { case .i: return .coralSand; case .j: return .blackFloor; case .f: return .darkSand; default: return .gravel }
    }
    /// The tile size (cm) the grain is drawn at: the gravel tile shrunk to 0.5 to 1.5 mm grains for the sands.
    var grainTileCm: Float { style == .gravel ? AquariumSand.gravelTileCm : AquariumSand.gravelTileCm / 3.4 }

    func configure(parallaxSteps steps: Int, reach: Float) {
        if !envSteps { parallaxSteps = steps }
        parallaxReach = reach
    }

    /// Give every substrate material the medium's fragment, plus the gravel's surface modifiers.
    func applyMedium(_ medium: AquariumMedium) {
        node.enumerateHierarchy { n, _ in
            guard let g = n.geometry else { return }
            for m in g.materials { medium.apply(to: m, extra: extraModifiers(for: m)) }
        }
    }

    /// A 2 x 2 white image as diffuse contents: SceneKit then hands the surface modifier the texcoords.
    static let white: CGImage? = AQBitmap.image(width: 2, height: 2, rgba: [UInt8](repeating: 255, count: 16))

    /// Height of the sand surface (true cm) at (x, z).
    public func height(x: Float, z: Float) -> Float {
        baseHeight(x: x, z: z) + (heightOffset?(x, z) ?? 0)
    }

    /// The bed as built, without dents. The crowns of the top stones are at this height (the parallax pushes the
    /// voids between them down, never the stones up), so whatever stands on it stands on the stones.
    public func baseHeight(x: Float, z: Float) -> Float { baseHeight(x: x, z: z, undulation: true) }

    /// `undulation: false` is the bed as drawn: the 1.6 mm round 3 undulation stays in the physics height (the
    /// sleeve's poses depend on it) but drawn it lit up as sand ripples through the gravel.
    func baseHeight(x: Float, z: Float, undulation: Bool) -> Float {
        let t = max(0, min(1, -z / tank.depth))
        var h: Float = 4.6 + 8.0 * pow(t, 1.35)
        // broad drifts
        h += (AQNoise.fbm(x / 38 + 3.1, z / 30 + 1.7, octaves: 3, seed: seed) - 0.5) * 3.2 * (0.35 + 0.65 * t)
        // a shallow scoop in the open foreground where the sleeves will land
        let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
        h -= 0.9 * exp(-(dx * dx + dz * dz))
        for m in mounds {
            let mx = (x - m.x) / m.z, mz = (z - m.y) / m.z
            h += m.w * exp(-(mx * mx + mz * mz))
        }
        // a faint settling undulation (1.6 mm, under one grain: it does not read as sand ripples through the stones).
        // Kept exactly as the round 3 bed's ripples: the sleeve planner's lean poses are sensitive to the height at
        // the stones' feet, and with these the four layouts land as they did (checked with --sleeve-check).
        let warp = AQNoise.fbm(x / 14, z / 14, octaves: 2, seed: seed &+ 7) * 7
        let rip = sin((x * 0.92 + z * 0.38) * (2 * Float.pi / 3.1) + warp)
        let mask = AQNoise.fbm(x / 22 + 9, z / 22, octaves: 2, seed: seed &+ 11)
        if undulation { h += rip * 0.16 * aqSmoothstep(0.35, 0.7, mask) }
        h += (AQNoise.fbm(x / 2.2, z / 2.2, octaves: 2, seed: seed &+ 13) - 0.5) * 0.18
        if !bank.isEmpty { h += bankAt(x, z) }
        return h
    }

    private func bankAt(_ x: Float, _ z: Float) -> Float {
        let fx = (x + tank.width / 2) / step, fz = -z / step
        if fx < 0 || fz < 0 || fx >= Float(bankW - 1) || fz >= Float(bankH - 1) { return 0 }
        let i = Int(fx), j = Int(fz), tx = fx - Float(i), tz = fz - Float(j)
        let a = bank[j * bankW + i], b = bank[j * bankW + i + 1], c = bank[(j + 1) * bankW + i], d = bank[(j + 1) * bankW + i + 1]
        return (a + (b - a) * tx) * (1 - tz) + (c + (d - c) * tx) * tz
    }

    /// Gravel heaped against the base of the stones and roots: a plateau under the object (hidden) falling off a
    /// few cm outside it, so the stone sits IN the bed, not on a clean line.
    private func buildBank() {
        let nx = Int(tank.width / step) + 1, nz = Int(tank.depth / step) + 1
        var b = [Float](repeating: 0, count: nx * nz)
        for o in contacts {
            let reach = o.r * 1.0 + 4
            let i0 = max(0, Int((o.x - reach + tank.width / 2) / step)), i1 = min(nx - 1, Int((o.x + reach + tank.width / 2) / step) + 1)
            let j0 = max(0, Int((-o.z - reach) / step)), j1 = min(nz - 1, Int((-o.z + reach) / step) + 1)
            guard i0 <= i1, j0 <= j1 else { continue }
            // kept low (0.15 to 0.4 cm, about two grains deep) so the sleeve's lean spots at the stones keep their poses
            let amp = min(0.4, 0.12 + 0.03 * o.r)
            let w = max(1.0, 0.25 * o.r)
            for j in j0...j1 { for i in i0...i1 {
                let x = -tank.width / 2 + Float(i) * step, z = -Float(j) * step
                let d = sqrt((x - o.x) * (x - o.x) + (z - o.z) * (z - o.z))
                let e = max(0, d - 0.8 * o.r) / w
                let wobble = 0.75 + 0.5 * AQNoise.value(x * 0.6, z * 0.6, seed: seed &+ 41)
                b[j * nx + i] = max(b[j * nx + i], amp * wobble * exp(-e * e))
            } }
        }
        bankW = nx; bankH = nz
        bank = b
    }

    func build() {
        node.name = "sand"
        if !contacts.isEmpty { buildBank() }
        let nx = Int(tank.width / step) + 1, nz = Int(tank.depth / step) + 1
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), hgt = [Float]()
        pos.reserveCapacity(nx * nz)
        for j in 0..<nz {
            for i in 0..<nx {
                let x = -tank.width / 2 + Float(i) * step
                let z = -Float(j) * step
                var y = baseHeight(x: x, z: z, undulation: false)
                if style == .coralSand || style == .darkSand {
                    // soft ripple marks a few cm apart in the fine sand (drawn only: 2 mm, the physics bed is unchanged)
                    let warp = AQNoise.fbm(x / 16, z / 16, octaves: 2, seed: seed &+ 71) * 5
                    y += (style == .coralSand ? 0.07 : 0.05) * sin((x * 0.83 + z * 0.55) * (2 * Float.pi / 4.2) + warp) * (0.5 + 0.5 * AQNoise.fbm(x / 20 + 3, z / 20, octaves: 2, seed: seed &+ 73))
                }
                hgt.append(y)
                pos.append(SIMD3(x, y, z))
                uv.append(SIMD2(x / tileCm, z / tileCm))
            }
        }
        var idx = [UInt32]()
        idx.reserveCapacity((nx - 1) * (nz - 1) * 6)
        for j in 0..<(nz - 1) {
            for i in 0..<(nx - 1) {
                let a = UInt32(j * nx + i), b = a + 1, c = a + UInt32(nx), d = c + 1
                idx += [a, b, c, b, d, c]
            }
        }
        let nrm = AQGeometry.normals(pos, idx)
        let tex = AquariumSand.gravelTextures()
        let geo: SCNGeometry
        if let tex {
            geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)],
                              elements: [AQGeometry.element(idx)])
            let m = gravelMaterial(tex)
            bindMacro(m, macro: macroTexture(hgt: hgt, nx: nx, nz: nz))
            geo.materials = [m]
        } else {
            // procedural fallback (no shipped textures): the round 3 sand
            geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal),
                                        AQGeometry.source(uv), AQGeometry.colors(legacyColors(pos: pos, hgt: hgt, nx: nx, nz: nz))],
                              elements: [AQGeometry.element(idx)])
            geo.materials = [AquariumSand.material(albedo: grainAlbedo, normal: grainNormal)]
        }
        let bed = SCNNode(geometry: geo)
        bed.name = "sand.bed"
        node.addChildNode(bed)
        node.addChildNode(frontSection(tex))
        node.addChildNode(scatter())
    }

    // MARK: - Gravel material

    struct GravelTextures { let albedo: Any; let normal: Any; let hao: Any }

    private static var cachedTextures: GravelTextures?
    private static let texLock = NSLock()

    /// The pebble tile as Metal textures (albedo sRGB, the rest linear, mipmapped), loaded once per process.
    static func gravelTextures() -> GravelTextures? {
        texLock.lock(); defer { texLock.unlock() }
        if let t = cachedTextures { return t }
        if ProcessInfo.processInfo.environment["AQ_GRAVEL_OFF"] != nil { return nil }
        guard let ua = AquariumAssets.url("textures/gravel_albedo.jpg"), let un = AquariumAssets.url("textures/gravel_normal.jpg"),
              let uh = AquariumAssets.url("textures/gravel_hao.jpg") else {
            print("Aquarium: gravel textures missing (procedural sand fallback)")
            return nil
        }
        if let dev = MTLCreateSystemDefaultDevice() {
            let loader = MTKTextureLoader(device: dev)
            func load(_ u: URL, srgb: Bool) -> MTLTexture? {
                try? loader.newTexture(URL: u, options: [.SRGB: NSNumber(value: srgb), .generateMipmaps: NSNumber(value: true),
                                                         .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
                                                         .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue)])
            }
            if let a = load(ua, srgb: true), let n = load(un, srgb: false), let h = load(uh, srgb: false) {
                let t = GravelTextures(albedo: a, normal: n, hao: h)
                cachedTextures = t
                return t
            }
        }
        return nil
    }

    private func prop(_ c: Any) -> SCNMaterialProperty {
        let p = SCNMaterialProperty(contents: c)
        p.wrapS = .repeat; p.wrapT = .repeat
        p.minificationFilter = .linear; p.magnificationFilter = .linear; p.mipFilter = .linear
        p.maxAnisotropy = 4
        return p
    }

    private func gravelMaterial(_ t: GravelTextures) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AquariumSand.white
        m.roughness.contents = NSNumber(value: 0.75)
        m.metalness.contents = NSNumber(value: 0.0)
        m.emission.contents = AQColor.black   // compiled in so the shader's emission (the sand's bounce) is honoured
        m.setValue(prop(t.albedo), forKey: "gv_alb")
        m.setValue(prop(t.normal), forKey: "gv_nrm")
        m.setValue(prop(t.hao), forKey: "gv_hao")
        let steps = Float(parallaxSteps)
        let fine = style != .gravel
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(fine ? 0 : steps, AquariumSand.depthUV, parallaxReach, grainTileCm))), forKey: "gv_param")
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(Float(style.rawValue), 0, 0, 0))), forKey: "gv_style")
        // the modifier is kept in `gravelSurface` so the sleeve's dents can be merged after it (`mergeSurface`)
        m.setValue(NSNumber(value: 1), forKey: "gv_on")
        return m
    }

    /// The relief of the tile (3.6 mm, the texture's height range) in tile uv.
    static let depthUV: Float = 0.36 / gravelTileCm

    /// Shader modifier for the bed (surface entry point). The bed's texcoords are (x, z) / 8 cm.
    static let gravelSurface = """
    #pragma arguments
    texture2d<float> gv_alb;
    texture2d<float> gv_nrm;
    texture2d<float> gv_hao;
    texture2d<float> gv_macro;
    float4 gv_param;
    float4 gv_macroRect;
    float4 gv_style;

    #pragma body
    constexpr sampler gvS(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    constexpr sampler gvHs(filter::linear, mip_filter::linear, address::repeat);
    constexpr sampler gvC(filter::linear, address::clamp_to_edge);
    float2 gvXZ = _surface.diffuseTexcoord * 8.0;
    float4 gvMac = gv_macro.sample(gvC, (gvXZ - gv_macroRect.xy) * gv_macroRect.zw);
    if (gv_style.x > 0.5) { gvMac.rg *= 0.25; }
    // two layers of the tile: A as it is, B larger, turned 37 degrees and shifted; the macro mask decides which
    // layer's stones lie on top, stone by stone (the higher crown wins), so neither repeat can be followed
    float2 gvA = gvXZ / gv_param.w;
    const float gvCo = 0.7986, gvSi = 0.6018;
    float2x2 gvR = float2x2(float2(gvCo, gvSi), float2(-gvSi, gvCo));
    float2 gvBo = float2(0.37, 0.71);
    float gvBs = 0.81;
    float gvBias = (gvMac.a - 0.5) * 1.3;
    float gvLa = max(gvBias, 0.0), gvLb = max(-gvBias, 0.0);
    float2 gvDxA = dfdx(gvA), gvDyA = dfdy(gvA);
    float2 gvDxB = (gvR * gvDxA) * gvBs, gvDyB = (gvR * gvDyA) * gvBs;
    // tangent frame (view space): u along +x, v along +z
    float3 gvN = normalize(_surface.normal);
    float3 gvT = (scn_node.modelViewTransform * float4(1.0, 0.0, 0.0, 0.0)).xyz;
    float3 gvBt = (scn_node.modelViewTransform * float4(0.0, 0.0, 1.0, 0.0)).xyz;
    gvT = normalize(gvT - gvN * dot(gvN, gvT));
    gvBt = normalize(gvBt - gvN * dot(gvN, gvBt) - gvT * dot(gvT, gvBt));
    float3 gvV = normalize(_surface.view);
    float3 gvVt = float3(dot(gvV, gvT), dot(gvV, gvBt), dot(gvV, gvN));
    // parallax occlusion: march down the view ray until it passes under the combined height
    float gvSteps = gv_param.x * (1.0 - smoothstep(gv_param.z * 0.7, gv_param.z, -gvXZ.y));
    // only where the relief moves the picture by more than about a pixel: the largest shift (uv) over the pixel's
    // footprint (uv); steep views need fewer steps than grazing ones
    float gvFoot = max(length(gvDxA), length(gvDyA)) + 1e-6;
    float gvShiftPx = gv_param.y / max(gvVt.z, 0.18) / gvFoot;
    gvSteps *= smoothstep(0.8, 2.5, gvShiftPx) * mix(0.45, 1.0, saturate(1.0 - gvVt.z));
    // the march samples one mip level (no anisotropy): the level the pixel footprint asks for
    float gvLod = max(0.0, log2(gvFoot * 1024.0));
    float2 gvUv = gvA;
    if (gvSteps >= 1.0) {
        float gvN_ = ceil(gvSteps);
        float2 gvD = -gvVt.xy / max(gvVt.z, 0.18) * gv_param.y / gvN_;
        float gvLayer = 1.0 / gvN_;
        float gvDepth = 0.0;
        float gvPrevH = 0.0, gvPrevDepth = 0.0;
        float2 gvPrevUv = gvUv;
        float gvH = 1.0;
        for (int gvI = 0; gvI < 24; gvI++) {
            float gvHa = gv_hao.sample(gvHs, gvUv, level(gvLod)).r - gvLa;
            float gvHb = gv_hao.sample(gvHs, gvR * gvUv * gvBs + gvBo, level(max(0.0, gvLod + 0.3))).r - gvLb;
            gvH = max(gvHa, gvHb);
            if (gvDepth >= 1.0 - gvH || float(gvI) >= gvN_) { break; }
            gvPrevUv = gvUv; gvPrevH = gvH; gvPrevDepth = gvDepth;
            gvUv += gvD; gvDepth += gvLayer;
        }
        // refine between the last two samples
        float gvAfter = (1.0 - gvH) - gvDepth;
        float gvBefore = (1.0 - gvPrevH) - gvPrevDepth;
        float gvW = clamp(gvAfter / (gvAfter - gvBefore + 1e-5), 0.0, 1.0);
        gvUv = mix(gvUv, gvPrevUv, gvW);
    }
    float2 gvUb = gvR * gvUv * gvBs + gvBo;
    float4 gvHaoA = gv_hao.sample(gvS, gvUv, gradient2d(gvDxA, gvDyA));
    float4 gvHaoB = gv_hao.sample(gvS, gvUb, gradient2d(gvDxB, gvDyB));
    float gvSel = smoothstep(-0.015, 0.015, (gvHaoB.r - gvLb) - (gvHaoA.r - gvLa));   // 1: layer B on top
    float3 gvAlb = mix(gv_alb.sample(gvS, gvUv, gradient2d(gvDxA, gvDyA)).rgb, gv_alb.sample(gvS, gvUb, gradient2d(gvDxB, gvDyB)).rgb, gvSel);
    float3 gvNa = gv_nrm.sample(gvS, gvUv, gradient2d(gvDxA, gvDyA)).xyz * 2.0 - 1.0;
    float3 gvNb = gv_nrm.sample(gvS, gvUb, gradient2d(gvDxB, gvDyB)).xyz * 2.0 - 1.0;
    gvNb.xy = transpose(gvR) * gvNb.xy;
    float3 gvTn = normalize(mix(gvNa, gvNb, gvSel));
    float4 gvHao = mix(gvHaoA, gvHaoB, gvSel);
    float gvHt = max(gvHaoA.r - gvLa, gvHaoB.r - gvLb);
    // what an old bed collects: mulm settles in the voids of the hollows and corners, a faint algae film on the
    // crowns of the stones that face the light, the colour drifting over tens of cm, shade under resting things
    // mulm: fills the voids first, then (where there is a lot) films over the stones; fluffy dark brown
    float gvMulm = gvMac.r * (0.45 + 0.75 * (1.0 - smoothstep(0.3, 0.85, gvHt)));
    gvAlb = mix(gvAlb, float3(0.15, 0.115, 0.075), clamp(gvMulm, 0.0, 0.9));
    float gvAlg = gvMac.g * smoothstep(0.45, 0.85, gvHt) * saturate(gvTn.z);
    gvAlb *= mix(float3(1.0), float3(0.78, 0.86, 0.55), gvAlg);
    // colour drift between patches (grey-blue river stones here, rust and tan there), and the bed overall a touch
    // darker and warmer than the dry tile (wet stone, the tank light's warmth)
    gvAlb *= mix(float3(0.86, 0.92, 1.02), float3(1.12, 0.98, 0.80), gvMac.a) * float3(0.90, 0.85, 0.77);
    // the strip along the front glass sits in the shadow of the tank's bottom rim and is seen almost edge-on
    gvAlb *= mix(0.72, 1.0, smoothstep(-0.4, -2.6, gvXZ.y));
    gvAlb *= gvMac.b;
    float gvRough = mix(1.0, mix(gvHao.b, 0.95, gvMulm), smoothstep(0.08, 0.45, gvVt.z));
    if (gv_style.x > 0.5) {
        // the sands (round 4): the same stones drawn tiny, nearly flat, their colour pulled to the sand's
        // grain-to-grain variation from the tile's own height (not from the gravel's mulm or algae: no blotches)
        float gvG = clamp(0.8 + 0.32 * gvHt + 0.1 * (gvHao.g - 0.7), 0.7, 1.12);
        float gvShade = mix(1.0, gvMac.b, 0.45);   // soft contact shade under the rocks
        gvMac.b = gvShade;
        if (gv_style.x < 1.5) {
            // fine coral sand: bright white-cream, a few pink and grey grains, slightly blue where it is in shade
            gvAlb = float3(0.86, 0.84, 0.78) * gvG * mix(float3(0.82, 0.9, 1.04), float3(1.0), gvHao.g) * gvMac.b;
            gvAlb *= mix(float3(0.97, 0.97, 0.98), float3(1.02, 1.0, 0.96), gvMac.a);   // a faint warm-grey drift only
        } else if (gv_style.x < 2.5) {
            gvAlb = float3(0.012, 0.012, 0.014);   // the jellyfish tank: a plain black floor
            gvTn = float3(0.0, 0.0, 1.0);
        } else {
            // dark fine sand of a blackwater creek: brown-black, silty
            gvAlb = float3(0.11, 0.08, 0.055) * gvG * gvMac.b;
        }
        gvTn = normalize(mix(float3(0.0, 0.0, 1.0), gvTn, 0.35));
        gvRough = gv_style.x > 1.5 && gv_style.x < 2.5 ? 1.0 : 0.92;
    }
    // white sand bounces the reef light back into its own shade: lift the darks (no black gaps between the caustics)
    // (the reef preset's substrate tint scales emission by a quarter after this: about 0.35 of the albedo remains)
    _surface.emission = (gv_style.x > 0.5 && gv_style.x < 1.5) ? float4(gvAlb * 1.4, 1.0) : float4(0.0, 0.0, 0.0, 1.0);
    _surface.diffuse = float4(gvAlb * _surface.diffuse.rgb, 1.0);
    _surface.normal = normalize(gvT * gvTn.x + gvBt * gvTn.y + gvN * gvTn.z);
    _surface.ambientOcclusion = gv_style.x > 1.5 && gv_style.x < 2.5 ? 1.0 : gvHao.g;
    // stone under water has almost no sheen (the stone to water step in index is small): at grazing views the
    // bed would otherwise pick up a pale specular band along the front glass
    _surface.roughness = gvRough;
    """

    /// Merge two surface modifiers (each optionally with a function prefix, `#pragma arguments` and `#pragma body`)
    /// into one, `a`'s body first. The sleeve's dents shader is merged after the gravel this way.
    public static func mergeSurface(_ a: String?, _ b: String) -> String {
        guard let a, !a.isEmpty else { return b }
        func split(_ s: String) -> (pre: String, args: String, body: String) {
            guard let rb = s.range(of: "#pragma body") else { return ("", "", s) }
            let head = String(s[..<rb.lowerBound]), body = String(s[rb.upperBound...])
            if let ra = head.range(of: "#pragma arguments") {
                return (String(head[..<ra.lowerBound]), String(head[ra.upperBound...]), body)
            }
            return (head, "", body)
        }
        let x = split(a), y = split(b)
        let merged = x.pre + "\n" + y.pre + "\n#pragma arguments\n" + x.args + "\n" + y.args + "\n#pragma body\n" + x.body + "\n" + y.body + "\n"
        return merged
    }

    // MARK: - Macro texture: mulm, algae, contact shade, colour drift

    private func macroTexture(hgt: [Float], nx: Int, nz: Int) -> [UInt8] {
        var px = [UInt8](repeating: 255, count: nx * nz * 4)
        for j in 0..<nz {
            for i in 0..<nx {
                let x = -tank.width / 2 + Float(i) * step, z = -Float(j) * step
                let y = hgt[j * nx + i]
                var avg: Float = 0, n: Float = 0
                for dj in stride(from: -8, through: 8, by: 4) {
                    for di in stride(from: -8, through: 8, by: 4) {
                        let ii = max(0, min(nx - 1, i + di)), jj = max(0, min(nz - 1, j + dj))
                        avg += hgt[jj * nx + ii]; n += 1
                    }
                }
                let hollow = max(0, avg / n - y)
                let blotch = AQNoise.fbm(x / 6 + 2, z / 6, octaves: 3, seed: seed &+ 23)
                // mulm: hollows, along the back and in the corners, patchy
                let wall = max(aqSmoothstep(tank.width / 2 - 10, tank.width / 2 - 1, abs(x)), aqSmoothstep(-tank.depth + 12, -tank.depth + 1, z))
                var mulm = min(1, hollow * 2.4) * 0.85 + wall * 0.5 + aqSmoothstep(0.58, 0.85, blotch) * 0.3
                // the mulm and algae fade where things have stirred the bed recently: the open foreground
                let open = exp(-pow((x - scoop.x) / (scoop.z * 1.1), 2) - pow((z - scoop.y) / (scoop.w * 1.4), 2))
                mulm *= 1 - 0.6 * open
                let algaeN = AQNoise.fbm(x / 11 + 7, z / 11, octaves: 3, seed: seed &+ 29)
                var algae = aqSmoothstep(0.45, 0.75, algaeN) * (0.25 + 0.75 * aqSmoothstep(-12, -45, z)) + wall * 0.3
                algae *= 1 - 0.7 * open
                let drift = AQNoise.fbm(x / 26 + 1, z / 22 + 5, octaves: 3, seed: seed &+ 31)
                var ao: Float = 1
                for o in contacts {
                    let dx = x - o.x, dz = z - o.z
                    let d = sqrt(dx * dx + dz * dz) / o.r
                    ao *= 1 - 0.62 * exp(-max(0, d - 0.55) * max(0, d - 0.55) * 4.0)
                }
                let o = (j * nx + i) * 4
                px[o] = AQBitmap.byte(min(1, mulm)); px[o + 1] = AQBitmap.byte(min(1, algae)); px[o + 2] = AQBitmap.byte(ao)
                let patch = AQNoise.fbm(x / 5 + 11, z / 5 - 3, octaves: 2, seed: seed &+ 33)
                px[o + 3] = AQBitmap.byte(max(0, min(1, (drift - 0.5) * 2.8 + (patch - 0.5) * 1.6 + 0.5)))
            }
        }
        macroSize = (nx, nz)
        return px
    }
    private var macroSize = (0, 0)

    private func bindMacro(_ m: SCNMaterial, macro px: [UInt8]) {
        let (w, h) = macroSize
        var contents: Any? = nil
        if let dev = MTLCreateSystemDefaultDevice() {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            td.usage = .shaderRead
            #if os(macOS)
            td.storageMode = .managed
            #else
            td.storageMode = .shared
            #endif
            if let t = dev.makeTexture(descriptor: td) {
                px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
                contents = t
            }
        }
        if contents == nil { contents = AQBitmap.dataImage(width: w, height: h, rgba: px) }
        m.setValue(SCNMaterialProperty(contents: contents as Any), forKey: "gv_macro")
        // texel centres on the grid points: x0 = -W/2, z0 = 0 (rows run toward the back, z decreasing)
        let rect = SIMD4<Float>(-tank.width / 2 - step / 2, step / 2, 1 / (Float(w) * step), -1 / (Float(h) * step))
        m.setValue(NSValue(scnVector4: SCNVector4(rect)), forKey: "gv_macroRect")
        gravelMacro = contents
    }
    private var gravelMacro: Any?

    /// The surface modifier the bed should carry (the medium adds its fragment; the sleeve merges its dents after).
    var bedSurfaceModifier: String? {
        guard let m = node.childNode(withName: "sand.bed", recursively: false)?.geometry?.firstMaterial,
              m.value(forKey: "gv_on") != nil else { return nil }
        return AquariumSand.gravelSurface
    }

    // MARK: - Front cross-section

    /// The bed pressed against the front glass: the stones seen side-on through the glass, the voids between them
    /// deep, darker lower down where less light filters through, the top edge broken by the stones.
    private func frontSection(_ tex: GravelTextures?) -> SCNNode {
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        let z: Float = -0.05
        let n = Int(tank.width / step) + 1
        let rows = 8
        for i in 0..<n {
            let x = -tank.width / 2 + Float(i) * step
            // the strip stands a few mm proud of the bed's edge: its top stones, outlined by the discard, are what
            // the eye sees along the glass (the bed's first few mm behind them are seen nearly edge-on)
            let top = baseHeight(x: x, z: 0, undulation: false) + 0.45
            for r in 0...rows {
                let f = Float(r) / Float(rows)
                let y = top * f
                pos.append(SIMD3(x, y, z))
                if tex != nil {
                    // u: x, v: depth below the bed's top (cm / 8); the shader reads both
                    uv.append(SIMD2(x / tileCm, (top - y) / tileCm))
                    col.append(SIMD4(1, 1, 1, 1))
                } else {
                    uv.append(SIMD2(x / tileCm + 0.37, y / tileCm + 0.11))
                    let band = 0.9 + 0.06 * sin(y * 5.3 + AQNoise.fbm(x / 6, y, octaves: 2, seed: seed &+ 31) * 4)
                    let k = (0.80 + 0.22 * f) * band
                    col.append(SIMD4(k, k * 0.98, k * 0.95, 1))
                }
            }
        }
        for i in 0..<(n - 1) {
            for r in 0..<rows {
                let a = UInt32(i * (rows + 1) + r), b = a + 1, c = a + UInt32(rows + 1), d = c + 1
                idx += [a, c, b, b, c, d]
            }
        }
        let nrm = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: pos.count)
        let geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal),
                                        AQGeometry.source(uv), AQGeometry.colors(col)],
                              elements: [AQGeometry.element(idx)])
        let m: SCNMaterial
        if let tex {
            m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = AquariumSand.white
            m.metalness.contents = NSNumber(value: 0.0)
            m.setValue(prop(tex.albedo), forKey: "gf_alb")
            m.setValue(prop(tex.normal), forKey: "gf_nrm")
            m.setValue(prop(tex.hao), forKey: "gf_hao")
            m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(Float(style.rawValue), grainTileCm, 0, 0))), forKey: "gf_style")
            m.setValue(NSNumber(value: 1), forKey: "gv_front")
            // opaque: without this SceneKit blends the strip (the discard in its modifier marks it transparent) and
            // the bed behind shows through its top as a pale haze band
            m.blendMode = .replace
        } else {
            m = AquariumSand.material(albedo: grainAlbedo, normal: grainNormal)
            m.normal.intensity = 0.6
            // light diffusing down through the bed and in from the room keeps the cross-section from going black
            m.emission.contents = grainAlbedo
            m.emission.wrapS = .repeat; m.emission.wrapT = .repeat
            m.emission.intensity = 0.10
        }
        geo.materials = [m]
        let nd = SCNNode(geometry: geo)
        nd.name = "sand.frontSection"
        return nd
    }

    /// Surface modifier for the front cross-section (texcoords: x / 8, depth below the top / 8).
    static let frontSurface = """
    #pragma arguments
    texture2d<float> gf_alb;
    texture2d<float> gf_nrm;
    texture2d<float> gf_hao;
    float4 gf_style;

    #pragma body
    constexpr sampler gfS(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float2 gfP = _surface.diffuseTexcoord * 8.0;          // x, depth below the top (cm)
    // a different patch of the tile from the bed's (another stone face), turned a quarter
    float2 gfUv = float2(gfP.y + 3.7, gfP.x + 1.3) / max(gf_style.y, 0.5);
    float4 gfH = gf_hao.sample(gfS, gfUv);
    // the top edge: the topmost stones' outlines, the voids between them open onto the bed behind
    if (gfP.y < (1.0 - gfH.r) * 0.6 * (gf_style.x > 0.5 ? 0.2 : 1.0)) { discard_fragment(); }
    float3 gfA = gf_alb.sample(gfS, gfUv).rgb;
    float3 gfN = gf_nrm.sample(gfS, gfUv).xyz * 2.0 - 1.0;
    gfN = float3(gfN.y, gfN.x, gfN.z);
    // pressed to the glass: the stones touching it are lit by the room, the voids behind them are deep; lower
    // down less light filters through the bed and fine mulm has worked into the gaps
    float gfDeep = smoothstep(0.4, 4.5, gfP.y);
    float gfVoid = 1.0 - smoothstep(0.25, 0.65, gfH.r);
    gfA *= mix(1.0, 0.42, gfDeep) * mix(1.0, 0.35, gfVoid);
    gfA = mix(gfA, float3(0.12, 0.10, 0.08), 0.35 * gfDeep * gfVoid);
    _surface.diffuse = float4(gfA * _surface.diffuse.rgb, 1.0);
    float3 gfNv = normalize(_surface.normal);
    float3 gfT = normalize((scn_node.modelViewTransform * float4(1.0, 0.0, 0.0, 0.0)).xyz);
    float3 gfB = normalize((scn_node.modelViewTransform * float4(0.0, -1.0, 0.0, 0.0)).xyz);
    _surface.normal = normalize(gfT * gfN.x + gfB * gfN.y + gfNv * gfN.z * 1.4);
    _surface.ambientOcclusion = gfH.g;
    _surface.roughness = gfH.b;
    _surface.emission = float4(gfA * 0.10 * (1.0 - gfDeep * 0.6), 1.0);
    if (gf_style.x > 0.5) {
        float gfL = dot(gfA, float3(0.3, 0.55, 0.15));
        float gfG = clamp(0.85 + gfL * 1.2, 0.6, 1.15) * mix(1.0, gf_style.x < 1.5 ? 0.82 : 0.6, gfDeep);
        float3 gfC = gf_style.x < 1.5 ? float3(0.82, 0.80, 0.75) * mix(float3(0.85, 0.9, 1.03), float3(1.0), gfH.g)
                   : (gf_style.x < 2.5 ? float3(0.012, 0.012, 0.014) : float3(0.10, 0.075, 0.05));
        gfA = gf_style.x > 1.5 && gf_style.x < 2.5 ? gfC : gfC * gfG;
        _surface.diffuse = float4(gfA * _surface.diffuse.rgb, 1.0);
        _surface.normal = normalize(mix(gfNv, _surface.normal, 0.35));
        _surface.emission = float4(gfA * (gf_style.x < 1.5 ? 0.9 : 0.06), 1.0);   // the white sand against the glass glows with the room
        _surface.roughness = 0.92;
    }
    """

    /// The extra surface modifiers per substrate material, for `AquariumMedium.apply(to:extra:)`.
    func extraModifiers(for m: SCNMaterial) -> [SCNShaderModifierEntryPoint: String] {
        if m.value(forKey: "gv_on") != nil { return [.surface: AquariumSand.gravelSurface] }
        if m.value(forKey: "gv_front") != nil { return [.surface: AquariumSand.frontSurface] }
        return [:]
    }

    // MARK: - Loose stones and debris

    /// A few larger pebbles (1 to 2 cm) and bits of debris on the bed: an empty snail shell, leaf fragments.
    private func scatter() -> SCNNode {
        let root = SCNNode()
        root.name = "sand.scatter"
        guard AquariumSand.gravelTextures() != nil, style != .blackFloor else { return root }
        if style == .coralSand { return coralRubble(root) }
        var rng = AquariumRandom(seed: UInt64(seed) &+ 977).fork("gravel.scatter")
        // pebbles: settled against the feet of the stones and roots (where the gravel was pushed when the scape was
        // set), half sunk; none in the open foreground the sleeves and the corydoras use
        let colours: [SIMD3<Float>] = [SIMD3(0.55, 0.47, 0.37), SIMD3(0.46, 0.45, 0.43), SIMD3(0.66, 0.60, 0.50),
                                       SIMD3(0.30, 0.28, 0.27), SIMD3(0.56, 0.38, 0.27), SIMD3(0.78, 0.76, 0.72)]
        let mats = colours.enumerated().map { (i, c) in AquariumSand.pebbleMaterial(c, seed: seed &+ UInt32(i)) }
        // real pebble shapes: four lumpy, flattened variants shared by all (unit size, scaled per pebble)
        let shapes = (0..<4).map { AquariumSand.pebbleGeometry(seed: seed &+ 100 &+ UInt32($0)) }
        func put(_ x: Float, _ z: Float, _ r: Float, sink: Float) {
            let g = shapes[Int(rng.range(0, 3.999))].copy() as! SCNGeometry
            g.materials = [mats[Int(rng.range(0, Float(mats.count) - 0.001))]]
            let n = SCNNode(geometry: g)
            let sx = r * rng.range(0.9, 1.3), sz = r * rng.range(0.7, 1.0), sy = r * rng.range(0.5, 0.75)
            n.simdScale = SIMD3(sx, sy, sz)
            n.simdEulerAngles = SIMD3(rng.range(-0.2, 0.2), rng.range(0, 6.28), rng.range(-0.2, 0.2))
            n.simdPosition = SIMD3(x, baseHeight(x: x, z: z, undulation: false) - sy * sink, z)
            n.name = "sand.pebble"
            root.addChildNode(n)
        }
        var placed = 0
        let cs = contacts.filter { $0.r > 2.5 && $0.z > -40 }
        var tries = 0
        while placed < 22 && tries < 400 && !cs.isEmpty {
            tries += 1
            let o = cs[Int(rng.range(0, Float(cs.count) - 0.001))]
            let a = rng.range(0, 2 * .pi)
            let d = o.r * rng.range(0.8, 1.15)
            let x = o.x + cos(a) * d, z = o.z + sin(a) * d
            if z > -2.5 || z < -tank.depth + 2 || abs(x) > tank.width / 2 - 2 { continue }
            let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
            if dx * dx + dz * dz < 1.2 { continue }
            put(x, z, rng.range(0.45, 1.0), sink: 0.35)
            placed += 1
        }
        // a few 1 to 2 cm pebbles scattered over the open bed (not in the middle of the landing scoop)
        placed = 0; tries = 0
        while placed < 14 && tries < 300 {
            tries += 1
            let x = rng.range(-tank.width / 2 + 4, tank.width / 2 - 4), z = rng.range(-tank.depth + 6, -3)
            let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
            if dx * dx + dz * dz < 0.5 { continue }
            if contacts.contains(where: { ($0.x - x) * ($0.x - x) + ($0.z - z) * ($0.z - z) < $0.r * $0.r }) { continue }
            put(x, z, rng.range(0.5, 0.95), sink: 0.4)
            placed += 1
        }
        // two or three small river stones (3 to 5 cm) bedded in at the feet of the big ones
        placed = 0; tries = 0
        while placed < 3 && tries < 200 && !cs.isEmpty {
            tries += 1
            let o = cs[Int(rng.range(0, Float(cs.count) - 0.001))]
            let a = rng.range(0, 2 * .pi)
            let x = o.x + cos(a) * o.r * 1.05, z = o.z + sin(a) * o.r * 1.05
            if z > -4 || z < -tank.depth + 4 || abs(x) > tank.width / 2 - 4 { continue }
            let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
            if dx * dx + dz * dz < 1.4 { continue }
            put(x, z, rng.range(1.6, 2.5), sink: 0.45)
            placed += 1
        }
        // debris: leaf fragments (curled, brown, half translucent at the edges) and an empty snail shell
        let leafImg = AquariumSand.leafImage(seed: seed)
        for i in 0..<4 {
            var x: Float = 0, z: Float = 0, ok = false
            for _ in 0..<40 {
                x = rng.range(-tank.width / 2 + 8, tank.width / 2 - 8); z = rng.range(-tank.depth + 8, -4)
                let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
                if dx * dx + dz * dz > 1.5 { ok = true; break }
            }
            guard ok else { continue }
            let w = rng.range(1.4, 2.6)
            let pl = SCNPlane(width: CGFloat(w), height: CGFloat(w * 0.6))
            pl.widthSegmentCount = 4
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = leafImg
            m.roughness.contents = NSNumber(value: 0.8)
            m.isDoubleSided = true
            m.transparencyMode = .aOne
            m.blendMode = .alpha
            m.writesToDepthBuffer = true
            pl.materials = [m]
            let n = SCNNode(geometry: pl)
            n.simdEulerAngles = SIMD3(-.pi / 2 + rng.range(-0.12, 0.12), rng.range(0, 6.28), rng.range(-0.1, 0.1))
            n.simdPosition = SIMD3(x, baseHeight(x: x, z: z) + 0.05, z)
            n.name = "sand.leaf\(i)"
            root.addChildNode(n)
        }
        if let a = CreatureAsset.load("snail") {
            // an empty shell, bleached and dull, lying on its side half in the gravel near the back
            let vs = SCNGeometrySource(vertices: a.pos.map { SCNVector3($0 * 0.42) })
            let ns = SCNGeometrySource(normals: a.nrm.map { SCNVector3($0) })
            let ts = SCNGeometrySource(textureCoordinates: a.uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            let g = SCNGeometry(sources: [vs, ns, ts], elements: [SCNGeometryElement(indices: a.idx, primitiveType: .triangles)])
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = a.albedo
            m.multiply.contents = AQColor(red: 0.85, green: 0.82, blue: 0.74, alpha: 1)
            m.roughness.contents = NSNumber(value: 0.75)
            g.materials = [m]
            let n = SCNNode(geometry: g)
            let x = scoop.x + scoop.z * 1.3 * (rng.range(0, 1) < 0.5 ? -1 : 1), z: Float = -22
            n.simdEulerAngles = SIMD3(1.2, rng.range(0, 6.28), 0.3)
            n.simdPosition = SIMD3(max(-60, min(60, x)), baseHeight(x: x, z: z) + 0.25, z)
            n.name = "sand.shell"
            root.addChildNode(n)
        }
        // integration (draw calls): the scattered pebbles, leaves and shells never move: one node per material
        // instead of about forty (SceneKit's encode time on the render thread grows with every draw)
        let flat = root.flattenedClone()
        flat.name = root.name
        return flat
    }

    /// A unit pebble: a sphere pushed out and in by smooth low-frequency noise (flats, a dent, one end fuller),
    /// the underside flattened.
    static func pebbleGeometry(seed: UInt32) -> SCNGeometry {
        let seg = 22, rings = 14
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        for r in 0...rings {
            let v = Float(r) / Float(rings), th = v * .pi
            for sI in 0...seg {
                let u = Float(sI) / Float(seg), ph = u * 2 * .pi
                var d = SIMD3<Float>(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
                let n1 = AQNoise.fbm(d.x * 1.3 + 5, d.y * 1.3 + d.z * 0.7, octaves: 3, seed: seed)
                let n2 = AQNoise.value(d.x * 2.6 + d.z * 1.9, d.y * 2.6, seed: seed &+ 1)
                var rad: Float = 1 + (n1 - 0.5) * 0.45 + (n2 - 0.5) * 0.12
                if d.y < -0.3 { rad *= 1 - 0.35 * (-0.3 - d.y) }
                d *= rad
                pos.append(d); uv.append(SIMD2(u, v))
            }
        }
        for r in 0..<rings { for sI in 0..<seg {
            let a = UInt32(r * (seg + 1) + sI), b = a + 1, c = a + UInt32(seg + 1), d = c + 1
            idx += [a, c, b, b, c, d]
        } }
        let nrm = AQGeometry.normals(pos, idx)
        return SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)],
                           elements: [AQGeometry.element(idx)])
    }

    /// The reef's sand: shell fragments and bits of coral rubble lying on it (small, pale, flattened).
    private func coralRubble(_ root: SCNNode) -> SCNNode {
        var rng = AquariumRandom(seed: UInt64(seed) &+ 991).fork("coral.rubble")
        let colours: [SIMD3<Float>] = [SIMD3(0.92, 0.90, 0.85), SIMD3(0.88, 0.80, 0.78), SIMD3(0.80, 0.78, 0.72), SIMD3(0.95, 0.93, 0.90)]
        let mats = colours.enumerated().map { (i, c) in AquariumSand.pebbleMaterial(c, seed: seed &+ 200 &+ UInt32(i)) }
        let shapes = (0..<4).map { AquariumSand.pebbleGeometry(seed: seed &+ 300 &+ UInt32($0)) }
        var placed = 0, tries = 0
        while placed < 26 && tries < 400 {
            tries += 1
            let x = rng.range(-tank.width / 2 + 4, tank.width / 2 - 4), z = rng.range(-tank.depth + 5, -2.5)
            let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
            if dx * dx + dz * dz < 0.5 { continue }
            if contacts.contains(where: { ($0.x - x) * ($0.x - x) + ($0.z - z) * ($0.z - z) < $0.r * $0.r }) { continue }
            let rubble = rng.unit() < 0.45
            let r = rubble ? rng.range(0.35, 0.8) : rng.range(0.25, 0.55)
            let g = shapes[Int(rng.range(0, 3.999))].copy() as! SCNGeometry
            g.materials = [mats[Int(rng.range(0, Float(mats.count) - 0.001))]]
            let n = SCNNode(geometry: g)
            // shell fragments are thin curved flakes, rubble is a stubby branch piece
            n.simdScale = rubble ? SIMD3(r * 2.2, r * 0.6, r * 0.7) : SIMD3(r * 1.3, r * 0.22, r * 1.0)
            n.simdEulerAngles = SIMD3(rng.range(-0.25, 0.25), rng.range(0, 6.28), rng.range(-0.25, 0.25))
            n.simdPosition = SIMD3(x, baseHeight(x: x, z: z, undulation: false) - r * 0.1, z)
            n.name = "sand.rubble"
            root.addChildNode(n)
            placed += 1
        }
        return root
    }

    static func pebbleMaterial(_ c: SIMD3<Float>, seed: UInt32) -> SCNMaterial {
        let n = 64
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let u = Float(x) / Float(n), v = Float(y) / Float(n)
            let g = AQNoise.fbm(u * 6, v * 6, octaves: 4, seed: seed &+ 5, period: 6)
            let sp = AQNoise.value(u * 32, v * 32, seed: seed &+ 6, period: 32)
            var k = c * (0.82 + 0.36 * g)
            if sp > 0.82 { k *= 0.7 }
            let o = (y * n + x) * 4
            px[o] = AQBitmap.byte(k.x); px[o + 1] = AQBitmap.byte(k.y); px[o + 2] = AQBitmap.byte(k.z)
        } }
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQBitmap.image(width: n, height: n, rgba: px)
        m.roughness.contents = NSNumber(value: 0.7)
        m.metalness.contents = NSNumber(value: 0.0)
        return m
    }

    /// A broken bit of an old leaf: brown, veined, ragged edge (alpha), darker and more see-through toward the tears.
    static func leafImage(seed: UInt32) -> CGImage? {
        let w = 128, h = 80
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let u = Float(x) / Float(w) * 2 - 1, v = Float(y) / Float(h) * 2 - 1
            let edge = AQNoise.fbm(Float(x) / 9, Float(y) / 9, octaves: 3, seed: seed &+ 61)
            let shape = u * u * 0.9 + v * v * 1.1 + (edge - 0.5) * 0.9
            guard shape < 0.85 else { continue }
            let side: Float = abs(sin((u * 3 + abs(v) * 2.2) * 3.2)) < 0.12 ? 0.85 : 1
            let mid: Float = abs(v) < 0.04 ? 0.7 : 1
            let vein: Float = mid * side
            let mott = AQNoise.fbm(Float(x) / 14, Float(y) / 14, octaves: 3, seed: seed &+ 62)
            let c = SIMD3<Float>(0.36, 0.24, 0.13) * (0.7 + 0.6 * mott) * vein
            let a = min(1, (0.85 - shape) * 8) * 0.95
            let o = (y * w + x) * 4
            px[o] = AQBitmap.byte(c.x * a); px[o + 1] = AQBitmap.byte(c.y * a); px[o + 2] = AQBitmap.byte(c.z * a); px[o + 3] = AQBitmap.byte(a)
        } }
        return AQBitmap.image(width: w, height: h, rgba: px)
    }

    // MARK: - Legacy (procedural fallback)

    private func legacyColors(pos: [SIMD3<Float>], hgt: [Float], nx: Int, nz: Int) -> [SIMD4<Float>] {
        var col = [SIMD4<Float>]()
        col.reserveCapacity(pos.count)
        for j in 0..<nz {
            for i in 0..<nx {
                let p = pos[j * nx + i]
                var avg: Float = 0, n: Float = 0
                for dj in stride(from: -6, through: 6, by: 3) {
                    for di in stride(from: -6, through: 6, by: 3) {
                        let ii = max(0, min(nx - 1, i + di)), jj = max(0, min(nz - 1, j + dj))
                        avg += hgt[jj * nx + ii]; n += 1
                    }
                }
                let hollow = max(0, avg / n - p.y)
                let macro = AQNoise.fbm(p.x / 18, p.z / 18, octaves: 3, seed: seed &+ 21)
                let blotch = AQNoise.fbm(p.x / 4.5 + 2, p.z / 4.5, octaves: 2, seed: seed &+ 23)
                let k: Float = 0.92 + (macro - 0.5) * 0.22 + (blotch - 0.5) * 0.08
                let det = min(1, hollow * 1.6) * 0.55 + aqSmoothstep(0.62, 0.8, blotch) * 0.12 + aqSmoothstep(-40, -54, p.z) * 0.15
                var c = SIMD3<Float>(k, k * 0.985, k * 0.955)
                c = simd_mix(c, SIMD3(0.42, 0.37, 0.30), SIMD3(repeating: det))
                var ao: Float = 1
                for o in contacts {
                    let dx = p.x - o.x, dz = (p.z - o.z)
                    let d = sqrt(dx * dx + dz * dz) / o.r
                    ao *= 1 - 0.72 * exp(-max(0, d - 0.5) * max(0, d - 0.5) * 3.5)
                }
                c *= ao
                col.append(SIMD4(c.x, c.y, c.z, 1))
            }
        }
        return col
    }

    static func material(albedo: CGImage?, normal: CGImage?) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
        m.diffuse.mipFilter = .linear
        m.diffuse.maxAnisotropy = 16
        m.normal.contents = normal
        m.normal.wrapS = .repeat; m.normal.wrapT = .repeat
        m.normal.mipFilter = .linear
        m.normal.maxAnisotropy = 16
        m.normal.intensity = 0.9
        m.roughness.contents = NSNumber(value: 0.92)
        m.metalness.contents = NSNumber(value: 0.0)
        return m
    }

    private lazy var grain: (CGImage?, CGImage?) = AquariumSand.makeGrain(size: 1024, cells: 112, seed: seed)
    var grainAlbedo: CGImage? { grain.0 }
    var grainNormal: CGImage? { grain.1 }

    static func makeGrain(size N: Int, cells C: Int, seed: UInt32) -> (CGImage?, CGImage?) {
        var fp = [SIMD2<Float>](repeating: .zero, count: C * C)
        var tint = [SIMD3<Float>](repeating: .zero, count: C * C)
        let palette: [(SIMD3<Float>, Float)] = [
            (SIMD3(0.80, 0.72, 0.58), 0.30), (SIMD3(0.88, 0.83, 0.73), 0.20), (SIMD3(0.68, 0.58, 0.44), 0.18),
            (SIMD3(0.58, 0.55, 0.50), 0.14), (SIMD3(0.74, 0.60, 0.42), 0.10), (SIMD3(0.30, 0.27, 0.24), 0.05),
            (SIMD3(0.95, 0.93, 0.88), 0.03)]
        for j in 0..<C {
            for i in 0..<C {
                let k = j * C + i
                fp[k] = SIMD2(AQNoise.hash(Int32(i), Int32(j), seed), AQNoise.hash(Int32(i), Int32(j), seed &+ 1)) * 0.8 + 0.1
                var u = AQNoise.hash(Int32(i), Int32(j), seed &+ 2)
                var c = palette[0].0
                for (pc, w) in palette { if u < w { c = pc; break }; u -= w }
                let jitter = 0.86 + 0.28 * AQNoise.hash(Int32(i), Int32(j), seed &+ 3)
                tint[k] = c * jitter
            }
        }
        var height = [Float](repeating: 0, count: N * N)
        var alb = [UInt8](repeating: 255, count: N * N * 4)
        let cell = Float(N) / Float(C)
        for y in 0..<N {
            for x in 0..<N {
                let px = (Float(x) + 0.5) / cell, py = (Float(y) + 0.5) / cell
                let cx = Int(px), cy = Int(py)
                var f1: Float = 9, f2: Float = 9, best = 0
                for dj in -1...1 {
                    for di in -1...1 {
                        let ix = cx + di, iy = cy + dj
                        let wx = (ix % C + C) % C, wy = (iy % C + C) % C
                        let k = wy * C + wx
                        let p = SIMD2<Float>(Float(ix), Float(iy)) + fp[k]
                        let d = simd_length(p - SIMD2(px, py))
                        if d < f1 { f2 = f1; f1 = d; best = k } else if d < f2 { f2 = d }
                    }
                }
                let edge = f2 - f1
                let h = sqrt(max(0, min(1, edge / 0.45)))
                height[y * N + x] = h
                let ao: Float = 0.5 + 0.5 * h
                let c = tint[best] * ao
                let o = (y * N + x) * 4
                alb[o] = AQBitmap.byte(c.x); alb[o + 1] = AQBitmap.byte(c.y); alb[o + 2] = AQBitmap.byte(c.z)
            }
        }
        var nrm = [UInt8](repeating: 255, count: N * N * 4)
        let s: Float = 2.2
        for y in 0..<N {
            for x in 0..<N {
                let l = height[y * N + (x + N - 1) % N], r = height[y * N + (x + 1) % N]
                let d = height[((y + N - 1) % N) * N + x], u = height[((y + 1) % N) * N + x]
                let n = simd_normalize(SIMD3<Float>((l - r) * s, (d - u) * s, 1))
                let o = (y * N + x) * 4
                nrm[o] = AQBitmap.byte(n.x * 0.5 + 0.5); nrm[o + 1] = AQBitmap.byte(n.y * 0.5 + 0.5); nrm[o + 2] = AQBitmap.byte(n.z * 0.5 + 0.5)
            }
        }
        return (AQBitmap.image(width: N, height: N, rgba: alb), AQBitmap.dataImage(width: N, height: N, rgba: nrm))
    }
}

@inline(__always) func aqSmoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}
