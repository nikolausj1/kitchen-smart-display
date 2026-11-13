import Foundation
import SceneKit
import simd

/// The glass box and what is around it: the side panes as mirrors (seen from the front, every ray meets
/// them past the critical angle, so they reflect the tank almost totally, tinted by the glass), the back
/// pane with a dark background film behind it, silicone seams in the corners, the meniscus and a faint
/// mineral line at the waterline, the room wall behind the tank and the LED light bar on top.
///
/// Cost: each side mirror re-renders the reflected scene into a band-cropped texture (about 7% of the
/// frame each, AquariumSurfaceMirror). Drop them first on the A15 if needed.
final class AquariumTank {
    let waterNode = SCNNode()   // goes under waterRoot (true cm, apparent-depth scaled)
    let airNode = SCNNode()     // goes under the scene root (true cm, unscaled: seen through air)
    let tank: AquariumTankSpec
    private var sideMaterials: [(SCNMaterial, AquariumSurfaceMirror)] = []

    init(tank: AquariumTankSpec) { self.tank = tank }

    func build(medium: AquariumMedium, random: AquariumRandom, mirrors: [AquariumSurfaceMirror], background: AquariumBackground = .frosted) {
        waterNode.name = "tank.water"
        airNode.name = "tank.air"
        let W = tank.width, D = tank.depth, Hw = tank.waterline

        // Background film behind the back glass: matte black, or frosted light blue lit from behind.
        let film = SCNPlane(width: CGFloat(W + 4), height: CGFloat(tank.height + 2))
        let fm = SCNMaterial()
        switch background {
        case .black:
            fm.lightingModel = .physicallyBased
            fm.diffuse.contents = AQColor.aq(0.010, 0.012, 0.014)
            fm.roughness.contents = NSNumber(value: 0.55)
        case .frosted:
            fm.lightingModel = .constant
            fm.diffuse.contents = AquariumTank.frostedImage(random: random)
        }
        medium.apply(to: fm)
        film.materials = [fm]
        let fn = SCNNode(geometry: film)
        fn.name = "tank.backFilm"
        fn.simdPosition = SIMD3(0, tank.height / 2, -D - tank.glass)
        waterNode.addChildNode(fn)

        // Side panes: mirrors (AquariumSurfaceMirror per pane, sampled through its matrix).
        for (i, sgn) in [Float(-1), 1].enumerated() where i < mirrors.count {
            let mr = mirrors[i]
            let plane = SCNPlane(width: CGFloat(D), height: CGFloat(Hw))
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.shaderModifiers = [.fragment: AquariumTank.sidePaneFragment(depth: D * tank.apparentDepthScale, side: sgn)]
            m.setValue(mr.materialProperty, forKey: "aq_mirror")   // round 4: shared, follows the mirror's finished texture
            m.setValue(NSValue(scnVector3: SCNVector3(SIMD3<Float>(0.80, 0.90, 0.86))), forKey: "aq_tint")
            plane.materials = [m]
            let n = SCNNode(geometry: plane)
            n.name = sgn < 0 ? "tank.sideGlass.left" : "tank.sideGlass.right"
            // plane normal (+z) turned to face into the tank
            n.simdEulerAngles = SIMD3(0, sgn < 0 ? Float.pi / 2 : -Float.pi / 2, 0)
            n.simdPosition = SIMD3(sgn * W / 2, Hw / 2, -D / 2)
            n.categoryBitMask = 1 << 3
            waterNode.addChildNode(n)
            sideMaterials.append((m, mr))
        }

        // Silicone seams: a fillet in each vertical corner. Round 4 (extras): black silicone, as many rimless tanks of
        // this size are built: with the wider framing the front corners are in view, and black reads as a real seam.
        let sil = SCNMaterial()
        sil.lightingModel = .physicallyBased
        sil.diffuse.contents = AQColor.aq(0.018, 0.019, 0.020)
        sil.roughness.contents = NSNumber(value: 0.3)
        sil.isDoubleSided = true
        medium.apply(to: sil)
        for (x, z) in [(-W / 2, Float(0)), (W / 2, Float(0)), (-W / 2, -D), (W / 2, -D)] {
            let g = AquariumTank.fillet(length: Hw + 0.6, leg: 0.55)
            g.materials = [sil]
            let n = SCNNode(geometry: g)
            n.name = "tank.seam"
            n.simdPosition = SIMD3(x, 0, z)
            // orient the fillet into the corner: legs along +-x and +-z
            let sx: Float = x < 0 ? 1 : -1, sz: Float = z < 0 ? 1 : -1
            n.simdScale = SIMD3(sx, 1, sz)
            waterNode.addChildNode(n)
        }
        // bottom back seam line peeking above the sand at the back corners is hidden; top edges are out of frame.

        // Meniscus on the inside of the front glass: the surface curls up the glass in a thin bright
        // line with a darker rim under it.
        let men = SCNPlane(width: CGFloat(W), height: 0.9)
        let mm = SCNMaterial()
        mm.lightingModel = .constant
        mm.diffuse.contents = AquariumTank.meniscusImage()
        mm.diffuse.intensity = 1.6
        mm.blendMode = .alpha
        mm.writesToDepthBuffer = false
        mm.isDoubleSided = true
        men.materials = [mm]
        let mn = SCNNode(geometry: men)
        mn.name = "tank.meniscus"
        mn.simdPosition = SIMD3(0, Hw + 0.05, -0.08)
        mn.renderingOrder = 20
        waterNode.addChildNode(mn)

        // Round 4 (extras): the meniscus on the end panes too, so the waterline reads all round the glass.
        for sgn in [Float(-1), 1] {
            let sp = SCNPlane(width: CGFloat(D), height: 0.9)
            sp.materials = [mm]
            let sn = SCNNode(geometry: sp)
            sn.name = "tank.meniscus.side"
            sn.simdEulerAngles = SIMD3(0, sgn < 0 ? Float.pi / 2 : -Float.pi / 2, 0)
            sn.simdPosition = SIMD3(sgn * (W / 2 - 0.08), Hw + 0.05, -D / 2)
            sn.renderingOrder = 20
            waterNode.addChildNode(sn)
        }

        // Mineral line: a faint, uneven whitish deposit just above the waterline on the front glass.
        let min = SCNPlane(width: CGFloat(W), height: 0.9)
        let mi = SCNMaterial()
        mi.lightingModel = .constant
        mi.diffuse.contents = AquariumTank.mineralImage(random: random)
        mi.blendMode = .alpha
        mi.writesToDepthBuffer = false
        min.materials = [mi]
        let mineral = SCNNode(geometry: min)
        mineral.name = "tank.mineralLine"
        mineral.simdPosition = SIMD3(0, Hw + 0.42, -0.04)
        mineral.renderingOrder = 21
        airNode.addChildNode(mineral)

        // The room wall behind the tank (only seen in the strip above the water) and the light bar.
        let wall = SCNPlane(width: 900, height: 400)
        let wm = SCNMaterial()
        wm.lightingModel = .constant
        wm.diffuse.contents = AquariumTank.wallImage()
        wall.materials = [wm]
        let wn = SCNNode(geometry: wall)
        wn.name = "room.wall"
        wn.simdPosition = SIMD3(0, 120, -D - 25)
        airNode.addChildNode(wn)

        if ProcessInfo.processInfo.environment["AQ_SHELL_OFF"] == nil { buildShell() }

        // LED bar: slim aluminium housing on two feet on the side panes, diffuser glowing underneath.
        let bar = SCNNode()
        bar.name = "tank.lightBar"
        let housing = SCNBox(width: CGFloat(W * 0.94), height: 1.4, length: 9, chamferRadius: 0.4)
        let alu = SCNMaterial()
        alu.lightingModel = .physicallyBased
        alu.diffuse.contents = AQColor.aq(0.16, 0.17, 0.18)
        alu.metalness.contents = NSNumber(value: 0.85)
        alu.roughness.contents = NSNumber(value: 0.35)
        housing.materials = [alu]
        let hn = SCNNode(geometry: housing)
        hn.simdPosition = SIMD3(0, tank.height + 2.6, -D * 0.45)
        bar.addChildNode(hn)
        let diff = SCNPlane(width: CGFloat(W * 0.92), height: 7)
        let dm = SCNMaterial()
        dm.lightingModel = .constant
        dm.diffuse.contents = AQColor.aq(1, 0.985, 0.95)
        dm.diffuse.intensity = 6
        diff.materials = [dm]
        let dn = SCNNode(geometry: diff)
        dn.simdEulerAngles = SIMD3(Float.pi / 2, 0, 0)
        dn.simdPosition = SIMD3(0, tank.height + 1.85, -D * 0.45)
        bar.addChildNode(dn)
        airNode.addChildNode(bar)
    }

    // MARK: - The shell seen from the room (round 4, extras)

    /// What the wider framing (`AquariumOptions.framing`) shows round the water, all in the air root (true cm,
    /// unscaled), just in front of the front pane's outer face (z = glass):
    /// - each end: the side pane seen end on through the front pane's edge (deep green, black silicone behind it),
    ///   the polished arris catching the bar's light, light piped down the glass so the edges glow brightest at the
    ///   top, the squeezed-out silicone bead inside the corner;
    /// - the bottom: the bottom pane's cut edge (green, the gravel above it seen by total reflection as a dim brown
    ///   mottle), its arrises, the black levelling mat under it;
    /// - the front pane's top edge: a thin bright line;
    /// - the cabinet the tank stands on: a sliver of its top and front, near black.
    /// Constant-lit shaders (crisp at any resolution); a fraction of a percent of the frame, opaque.
    private func buildShell() {
        let W = tank.width, H = tank.height, g = tank.glass
        let bead: Float = 0.75     // the strip reaches this far inside the inner face (the silicone bead)
        let zf = g + 0.02
        for sgn in [Float(-1), 1] {
            let w = g + bead
            let p = SCNPlane(width: CGFloat(w), height: CGFloat(H))
            let m = AquariumTank.shellMaterial(kind: 0, size: SIMD2(w, H), extra: SIMD4(g, bead, tank.waterline, sgn))
            p.materials = [m]
            let n = SCNNode(geometry: p)
            n.name = "tank.edge." + (sgn < 0 ? "left" : "right")
            // uv.x 0 at the inner end of the strip on both sides: the left strip is mirrored
            n.simdScale = SIMD3(sgn, 1, 1)
            n.simdPosition = SIMD3(sgn * (W / 2 - bead + w / 2), H / 2, zf)
            n.renderingOrder = 24
            airNode.addChildNode(n)
        }
        let mat: Float = 0.45
        let bw = W + 2 * g, bh = g + mat
        let bp = SCNPlane(width: CGFloat(bw), height: CGFloat(bh))
        bp.materials = [AquariumTank.shellMaterial(kind: 1, size: SIMD2(bw, bh), extra: SIMD4(g, mat, 0, 0))]
        let bn = SCNNode(geometry: bp)
        bn.name = "tank.edge.bottom"
        bn.simdPosition = SIMD3(0, -bh / 2, zf)
        airNode.addChildNode(bn)
        let tp = SCNPlane(width: CGFloat(bw), height: 0.3)
        let tm = AquariumTank.shellMaterial(kind: 2, size: SIMD2(bw, 0.3), extra: SIMD4(g, 0, 0, 0))
        tp.materials = [tm]
        let tn = SCNNode(geometry: tp)
        tn.name = "tank.edge.top"
        tn.simdPosition = SIMD3(0, H - 0.08, zf)
        tn.renderingOrder = 24
        airNode.addChildNode(tn)
        // the cabinet: top just under the mat, front 5 cm proud of the glass
        let cab = SCNBox(width: CGFloat(W + 2 * g + 14), height: 40, length: CGFloat(tank.depth + 2 * g + 9), chamferRadius: 0.3)
        let cm = SCNMaterial()
        cm.lightingModel = .constant
        cm.diffuse.contents = AQColor.aq(0.013, 0.012, 0.011)
        let ctop = SCNMaterial()
        ctop.lightingModel = .constant
        ctop.diffuse.contents = AQColor.aq(0.030, 0.034, 0.030)   // the tank's spill on the top, a touch green
        cab.materials = [cm, cm, cm, cm, ctop, cm]   // front, right, back, left, top, bottom
        let cn = SCNNode(geometry: cab)
        cn.name = "room.cabinet"
        cn.simdPosition = SIMD3(0, -bh - 20, -tank.depth / 2 + 3.4)
        airNode.addChildNode(cn)
    }

    /// kind 0: an end strip (x across from inside the corner bead to the outer arris), 1: the bottom edge and the
    /// mat, 2: the front pane's top edge. `extra`: kind 0 (glass, bead width, waterline, side), 1 (glass, mat).
    static func shellMaterial(kind: Int, size: SIMD2<Float>, extra: SIMD4<Float>) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumWater.white1x1()
        m.isDoubleSided = true
        m.setValue(NSValue(scnVector4: SCNVector4(Float(kind), size.x, size.y, 0)), forKey: "aq_shellA")
        m.setValue(NSValue(scnVector4: SCNVector4(extra)), forKey: "aq_shellB")
        m.shaderModifiers = [.fragment: shellFragment]
        return m
    }

    static let shellFragment = """
    #pragma arguments
    float4 aq_shellA;
    float4 aq_shellB;

    #pragma body
    float2 shUV = _surface.diffuseTexcoord;
    float shKind = aq_shellA.x;
    float3 shCol = float3(0.0);
    float shA = 1.0;
    if (shKind < 0.5) {
        float g = aq_shellB.x, bead = aq_shellB.y, H = aq_shellA.z;
        float s = shUV.x * aq_shellA.y - bead;          // cm from the inner face of the glass (negative: the bead)
        float y = (1.0 - shUV.y) * H;                   // cm up from the floor
        float yi = floor(y * 3.0);
        float h0 = fract(sin(yi * 127.1) * 43758.5453), h1 = fract(sin((yi + 1.0) * 127.1) * 43758.5453);
        float wob = mix(h0, h1, fract(y * 3.0));
        float bw = 0.30 + 0.16 * wob + 0.12 * sin(y * 0.21);
        float lit = 0.25 + 0.75 * exp(-(H - y) / 22.0);  // light piped down from the top of the glass
        if (s < 0.0) {
            // the squeezed-out bead inside the corner, black, a wet sheen along its edge
            float inBead = smoothstep(-bw - 0.04, -bw + 0.02, s);
            float sheen = exp(-((s + bw * 0.55) / 0.05) * ((s + bw * 0.55) / 0.05)) * 0.05;
            shCol = float3(0.010, 0.011, 0.012) + float3(0.6, 0.75, 0.7) * sheen * lit;
            shA = inBead;
        } else {
            float f = s / g;
            float3 deep = float3(0.006, 0.020, 0.016);
            float inner = exp(-((s - 0.03) / 0.03) * ((s - 0.03) / 0.03));
            float ghost = exp(-((f - 0.55) / 0.08) * ((f - 0.55) / 0.08));
            float arris = smoothstep(g - 0.16, g - 0.04, s) * (1.0 - smoothstep(g - 0.02, g, s) * 0.5);
            float grain = 0.85 + 0.3 * fract(sin(floor(y * 6.0) * 91.7) * 43758.5453);
            shCol = deep * (0.7 + 0.6 * lit)
                  + float3(0.016, 0.050, 0.038) * inner * lit
                  + float3(0.008, 0.024, 0.018) * ghost * lit * grain
                  + float3(0.030, 0.085, 0.062) * arris * lit;
            shCol *= (y > aq_shellB.z) ? 1.15 : 1.0;      // the waterline, a faint step in the edge's tone
        }
    } else if (shKind < 1.5) {
        float g = aq_shellB.x;
        float t = shUV.y * aq_shellA.z;                // cm below the floor
        float x = shUV.x * aq_shellA.y;
        if (t < g) {
            float f = t / g;
            float n = fract(sin(floor(x * 3.0) * 12.9898) * 43758.5453) * 0.6 + fract(sin(floor(x * 9.0) * 78.233) * 43758.5453) * 0.4;
            float3 gravel = float3(0.055, 0.045, 0.030) * n * (1.0 - 0.6 * f);
            float top = exp(-(t / 0.06) * (t / 0.06));
            float arris = smoothstep(g - 0.14, g - 0.04, t);
            shCol = float3(0.005, 0.016, 0.012) + gravel * 0.6 + float3(0.025, 0.07, 0.05) * top + float3(0.016, 0.042, 0.032) * arris;
        } else {
            float edge = 0.04 * fract(sin(floor(x * 2.0) * 39.3468) * 43758.5453);
            shCol = (t < g + edge) ? float3(0.02, 0.05, 0.04) : float3(0.006, 0.006, 0.006);
        }
    } else {
        float v = shUV.y;                              // 0 at the top of the 0.3 cm strip
        float line = exp(-((v - 0.55) / 0.12) * ((v - 0.55) / 0.12));
        shCol = float3(0.035, 0.08, 0.065) * (0.6 + 0.4 * line);
        shA = line;
    }
    // opaque: the bead's ragged edge and the top line are cut out (alpha below 1 came out white here)
    if (shA < 0.5) discard_fragment();
    _output.color = float4(shCol, 1.0);
    """

    /// The side panes (round 4, extras): the band-cropped mirror as before, plus what makes them read as thick
    /// glass seen at an angle: a deeper green toward the back, a faint second reflection from the outer face, and
    /// light piped along the pane glowing green at its front and back edges.
    static func sidePaneFragment(depth: Float, side: Float) -> String {
        let Dz = String(format: "%.3f", depth), sg = String(format: "%.1f", side)
        return """
        #pragma arguments
        texture2d<float> aq_mirror;
        float4x4 aq_mirrorVP;
        float3 aq_tint;

        #pragma body
        """ + "\n" + AQShaders.worldPos + "\n" + """
        constexpr sampler aq_s(filter::linear, address::clamp_to_edge);
        float4 clip = aq_mirrorVP * float4(aq_wp, 1.0);
        float2 ndc = clip.xy / clip.w;
        float2 muv = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
        float3 refl = aq_mirror.sample(aq_s, muv).rgb;
        float3 refl2 = aq_mirror.sample(aq_s, muv + float2(\(sg) * 0.006, 0.0015)).rgb;
        float back = clamp(-aq_wp.z / \(Dz), 0.0, 1.0);
        float3 col = refl * aq_tint * (1.0 - 0.22 * back) + refl2 * aq_tint * 0.14;
        float edgeF = exp(aq_wp.z / 0.45);
        float edgeB = exp(-(\(Dz) + aq_wp.z) / 0.45);
        float top = 0.35 + 0.65 * smoothstep(20.0, 70.0, aq_wp.y);
        col += float3(0.05, 0.15, 0.11) * (edgeF + 0.6 * edgeB) * top;
        _output.color = float4(col, 1.0);
        """
    }

    // MARK: - The room (round 4, extras)

    private var wallLightMaterial: SCNMaterial?
    private var wallLightLevel: Float = -1

    /// A soft pool of the bar's light on the wall above and behind the tank, with a faint shimmer of the surface's
    /// caustics thrown up onto it (the caustic texture, blurred). Additive, in the air root; only the sliver of wall
    /// above and beside the tank shows it.
    func addWallLight(caustics: AquariumCaustics?) {
        let p = SCNPlane(width: 240, height: 110)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumWater.white1x1()
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.fragment: AquariumTank.wallLightFragment]
        if let c = caustics { m.setValue(SCNMaterialProperty(contents: c.causticTexture), forKey: "aq_caustic") }
        m.setValue(NSNumber(value: 1.0), forKey: "aq_wallLevel")
        p.materials = [m]
        let n = SCNNode(geometry: p)
        n.name = "room.wallLight"
        n.simdPosition = SIMD3(0, 120, -tank.depth - 24.6)
        n.castsShadow = false
        airNode.addChildNode(n)
        wallLightMaterial = m
    }

    func setWallLight(_ k: Float) {
        guard let m = wallLightMaterial, abs(k - wallLightLevel) > 0.005 else { return }
        wallLightLevel = k
        m.setValue(NSNumber(value: k), forKey: "aq_wallLevel")
    }

    static let wallLightFragment = """
    #pragma arguments
    texture2d<float> aq_caustic;
    float aq_wallLevel;

    #pragma transparent
    #pragma body
    float2 wuv = _surface.diffuseTexcoord;
    float wx = (wuv.x - 0.5) * 240.0;
    float wy = 175.0 - wuv.y * 110.0;
    float pool = exp(-(wx * wx) / (2.0 * 75.0 * 75.0)) * exp(-((wy - 90.0) * (wy - 90.0)) / (2.0 * 16.0 * 16.0));
    pool *= 1.0 - smoothstep(64.0, 80.0, abs(wx)) * (1.0 - smoothstep(88.0, 100.0, wy));   // dark beside the tank
    constexpr sampler ws(filter::linear, mip_filter::linear, address::repeat);
    float c = aq_caustic.sample(ws, float2(wx * 0.008 + 0.37, wy * 0.014), level(3.0)).r;
    float3 col = float3(1.0, 0.96, 0.88) * pool * 0.014 + float3(0.75, 0.92, 1.0) * pool * c * 0.018;
    _output.color = float4(col * aq_wallLevel, 0.0);
    """

    /// Per frame, after the mirrors rendered: their matrices for the lookups.
    func updateMirrors() {
        for (m, mr) in sideMaterials { m.setValue(NSValue(scnMatrix4: SCNMatrix4(mr.viewProjection)), forKey: "aq_mirrorVP") }
    }

    /// A concave quarter-round fillet along +y, legs along +x and +z from the corner.
    static func fillet(length: Float, leg: Float) -> SCNGeometry {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), idx = [UInt32]()
        let seg = 8
        for i in 0...seg {
            let a = Float(i) / Float(seg) * Float.pi / 2
            // concave: arc centred at (leg, leg)
            let x = leg - leg * cos(a), z = leg - leg * sin(a)
            let n = simd_normalize(SIMD3<Float>(leg - x, 0, leg - z))
            pos.append(SIMD3(x, 0, z)); nrm.append(n)
            pos.append(SIMD3(x, length, z)); nrm.append(n)
        }
        for i in 0..<seg {
            let a = UInt32(i * 2)
            idx += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
        }
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal)], elements: [AQGeometry.element(idx)])
        return g
    }

    /// The room wall: dim, warm grey, brighter just behind the light bar where its spill lands. Round 4 (extras):
    /// darker away from behind the tank (the wider framing shows a hint of it beside and below the tank: kept dark).
    static func wallImage() -> CGImage? {
        let H = 256, Wd = 128
        var px = [UInt8](repeating: 255, count: Wd * H * 4)
        for y in 0..<H {
            let wy = 320 - Float(y) / Float(H - 1) * 400       // world y of this row (plane spans -80 ... 320)
            let glow = exp(-pow((wy - 84) / 14, 2)) * 0.22
            for x in 0..<Wd {
                let wx = (Float(x) / Float(Wd - 1) - 0.5) * 900  // plane spans -450 ... 450
                let beside = aqSmoothstep(66, 92, abs(wx))
                let below = aqSmoothstep(70, 10, wy)
                let k = (0.20 + glow * (1 - 0.6 * beside)) * (1 - 0.72 * max(beside, below * 0.8))
                let o = (y * Wd + x) * 4
                px[o] = AQBitmap.byte(k); px[o + 1] = AQBitmap.byte(k * 0.96); px[o + 2] = AQBitmap.byte(k * 0.90)
            }
        }
        return AQBitmap.image(width: Wd, height: H, rgba: px)
    }

    /// A frosted film lit from behind by a strip light: pale sky blue, brightest in a broad band just above
    /// the middle, falling off toward the sand and the ends, with the faint mottling of the frosting.
    static func frostedImage(random: AquariumRandom) -> CGImage? {
        var r = random.fork("frosted")
        let seed = UInt32(truncatingIfNeeded: r.next())
        let Wd = 512, H = 288
        var px = [UInt8](repeating: 255, count: Wd * H * 4)
        for y in 0..<H {
            let v = Float(y) / Float(H - 1)              // 0 top .. 1 bottom (plane spans the full tank height)
            for x in 0..<Wd {
                let u = Float(x) / Float(Wd - 1) * 2 - 1
                let band = exp(-pow((v - 0.42) / 0.42, 2))
                let ends = 1 - 0.28 * pow(abs(u), 2.2)
                let mott = 1 + 0.035 * (AQNoise.fbm(Float(x) / 40, Float(y) / 40, octaves: 3, seed: seed) - 0.5)
                let k = (0.36 + 0.64 * band) * ends * mott
                let c = simd_mix(SIMD3<Float>(0.40, 0.62, 0.80), SIMD3<Float>(0.80, 0.92, 0.98), SIMD3(repeating: band * 0.85))
                let o = (y * Wd + x) * 4
                px[o] = AQBitmap.byte(c.x * k); px[o + 1] = AQBitmap.byte(c.y * k); px[o + 2] = AQBitmap.byte(c.z * k)
            }
        }
        return AQBitmap.image(width: Wd, height: H, rgba: px)
    }

    static func meniscusImage() -> CGImage? {
        let H = 64, Wd = 4
        var px = [UInt8](repeating: 0, count: Wd * H * 4)
        for y in 0..<H {
            // row 0 is the top of the plane
            let v = Float(y) / Float(H - 1)          // 0 top .. 1 bottom
            let bright = exp(-pow((v - 0.42) / 0.07, 2))
            let dark = exp(-pow((v - 0.56) / 0.06, 2))
            let a = min(1, bright * 0.85 + dark * 0.55)
            let k = bright / max(0.001, bright + dark)
            let c = SIMD3<Float>(0.92, 0.97, 0.95) * k + SIMD3<Float>(0.03, 0.06, 0.06) * (1 - k)
            for x in 0..<Wd {
                let o = (y * Wd + x) * 4
                px[o] = AQBitmap.byte(c.x * a); px[o + 1] = AQBitmap.byte(c.y * a); px[o + 2] = AQBitmap.byte(c.z * a); px[o + 3] = AQBitmap.byte(a)
            }
        }
        return AQBitmap.image(width: Wd, height: H, rgba: px)
    }

    static func mineralImage(random: AquariumRandom) -> CGImage? {
        var r = random.fork("mineral")
        let seed = UInt32(truncatingIfNeeded: r.next())
        let Wd = 2048, H = 32
        var px = [UInt8](repeating: 0, count: Wd * H * 4)
        for y in 0..<H {
            for x in 0..<Wd {
                let u = Float(x) / Float(Wd) * 144, v = Float(y) / Float(H - 1)
                let edge = 0.15 + 0.6 * AQNoise.fbm(u / 2.5, 0.5, octaves: 4, seed: seed)
                let band = aqSmoothstep(0.0, 0.15, v) * (1 - aqSmoothstep(edge, edge + 0.2, 1 - v))
                let speck = AQNoise.fbm(u * 1.7, v * 3, octaves: 3, seed: seed &+ 1)
                let crust = aqSmoothstep(0.55, 0.8, AQNoise.fbm(u * 4, v * 6, octaves: 2, seed: seed &+ 3))
                let a = band * (0.10 + 0.30 * speck + 0.25 * crust)
                let o = (y * Wd + x) * 4
                let c: Float = 0.85
                px[o] = AQBitmap.byte(c * a); px[o + 1] = AQBitmap.byte(c * a); px[o + 2] = AQBitmap.byte(c * 0.96 * a); px[o + 3] = AQBitmap.byte(a)
            }
        }
        return AQBitmap.image(width: Wd, height: H, rgba: px)
    }
}
