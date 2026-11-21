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

        // Background film behind the back glass: matte black, or frosted light blue lit from behind. Overnight (shell): in
        // the water it stops a little over the waterline (above the water the back pane is seen through air, at its true
        // depth: `buildAboveWater` puts the rest of the film there). The image keeps its old mapping.
        let filmTop = Hw + 2, filmBottom: Float = -1
        let film = SCNPlane(width: CGFloat(W + 4), height: CGFloat(filmTop - filmBottom))
        let fm = SCNMaterial()
        switch background {
        case .black:
            fm.lightingModel = .physicallyBased
            fm.diffuse.contents = AQColor.aq(0.010, 0.012, 0.014)
            fm.roughness.contents = NSNumber(value: 0.55)
        case .frosted:
            fm.lightingModel = .constant
            fm.diffuse.contents = AquariumTank.frostedImage(random: random)
            fm.diffuse.contentsTransform = AquariumTank.filmTransform(top: filmTop, bottom: filmBottom, fullTop: tank.height + 1, fullBottom: -1)
        }
        medium.apply(to: fm)
        film.materials = [fm]
        let fn = SCNNode(geometry: film)
        fn.name = "tank.backFilm"
        fn.simdPosition = SIMD3(0, (filmTop + filmBottom) / 2, -D - tank.glass)
        waterNode.addChildNode(fn)
        self.background = background
        self.random = random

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
        sil.diffuse.contents = AQColor.aq(0.30, 0.33, 0.32)   // clear silicone (was black: it read as a border)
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

        // The waterline on the front glass, seen from a little below (overnight, shell): the meniscus is a narrow
        // silver line where the surface curls up the glass (it reflects the bright surface totally), a hair of dark
        // under it where the curl turns the light away, and the clear glass above.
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
        meniscusMaterial = mm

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

        // The room behind and above the tank (only seen over the back pane and past the top corners): a dim wall, out of
        // focus, a shelf's soft shadow line, a picture's edge, the fixture's pool of light (`addWallLight`).
        let wall = SCNPlane(width: 900, height: 400)
        let wm = SCNMaterial()
        wm.lightingModel = .constant
        wm.diffuse.contents = AquariumTank.wallImage(random: random)
        wall.materials = [wm]
        wallMaterial = wm
        let wn = SCNNode(geometry: wall)
        wn.name = "room.wall"
        wn.simdPosition = SIMD3(0, 120, -D - 25)
        airNode.addChildNode(wn)

        if ProcessInfo.processInfo.environment["AQ_SHELL_OFF"] == nil { buildShell() }
        buildAboveWater()
        buildFixture()
        airNode.enumerateHierarchy { n, _ in n.castsShadow = false }
    }

    private var background: AquariumBackground = .black
    private var random = AquariumRandom(seed: 1)
    private var meniscusMaterial: SCNMaterial?
    private var wallMaterial: SCNMaterial?

    /// The film's image mapping for a plane cut from `bottom` to `top` out of the full `fullBottom ... fullTop` one.
    static func filmTransform(top: Float, bottom: Float, fullTop: Float, fullBottom: Float) -> SCNMatrix4 {
        let full = fullTop - fullBottom
        let s = (top - bottom) / full, o = (fullTop - top) / full
        return SCNMatrix4(simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, s, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, o, 0, 1))))
    }

    // MARK: - Constant-lit things in the air that follow the tank light (overnight, shell)

    /// Materials above the water whose light is the fixture's (`aq_fixLight`: the bar's colour times its level relative
    /// to the build's, w how blue it is). Pushed by `setFixtureLight` when the mood or the level changes.
    private(set) var airLitMaterials: [SCNMaterial] = []
    private var lastFixLight = SIMD4<Float>(-1, -1, -1, -1)
    func registerAirLit(_ m: SCNMaterial) {
        airLitMaterials.append(m)
        if lastFixLight.x >= 0 { m.setValue(NSValue(scnVector4: SCNVector4(lastFixLight)), forKey: "aq_fixLight") }
        else { m.setValue(NSValue(scnVector4: SCNVector4(1, 0.98, 0.95, 0)), forKey: "aq_fixLight") }
    }

    /// The bar's colour (linear-ish, 0 ... 1) and its level (1 at the build's intensity).
    func setFixtureLight(color: SIMD3<Float>, level: Float) {
        let mx = Swift.max(color.x, Swift.max(color.y, color.z), 1e-3)
        let blue = Swift.max(0, Swift.min(1, (color.z - Swift.max(color.x, color.y)) / mx * 1.5))
        let v = SIMD4<Float>(color * level, blue)
        guard simd_reduce_max(simd_abs(v - lastFixLight)) > 0.004 else { return }
        lastFixLight = v
        let nv = NSValue(scnVector4: SCNVector4(v))
        for m in airLitMaterials { m.setValue(nv, forKey: "aq_fixLight") }
        // the room is lit mostly by the tank: darker and tinted with it under a dim or blue light
        let lv = Swift.max(v.x, Swift.max(v.y, v.z))
        let t = simd_mix(SIMD3<Float>(repeating: 1), color / mx, SIMD3(repeating: 0.5)) * (0.30 + 0.70 * Swift.min(1.2, lv))
        wallMaterial?.multiply.contents = AQColor.aq(Double(t.x), Double(t.y), Double(t.z))
    }

    /// A constant-lit material shaded as a real object hanging over a lit tank (`airLitFragment`): `metal` 0 or 1,
    /// `rough` 0 ... 1, `direct` how much the fixture's light falls on it (0 for the fixture itself), `base` its colour.
    func airLit(base: SIMD3<Float>, metal: Float, rough: Float, direct: Float, useVertexColor: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .lambert   // not .constant: a constant material gets no interpolated normal for the modifier (it came out flat)
        m.diffuse.contents = useVertexColor ? AQColor.white : AQColor.aq(Double(base.x), Double(base.y), Double(base.z))
        m.isDoubleSided = false
        m.shaderModifiers = [.fragment: AquariumTank.airLitFragment]
        m.setValue(NSValue(scnVector4: SCNVector4(metal, rough, direct, 0)), forKey: "aq_airMat")
        registerAirLit(m)
        return m
    }

    /// The light of things above the water. No SceneKit lights reach them (the key and the bar are the light under the
    /// water); they are lit as they would be in the room: the dim room, the tank glowing up at them from below (the
    /// strongest light on anything over a lit tank), the fixture's spill from above, and in the reflection the bright
    /// water below, the dark room level with the eye and the dim ceiling. Physically based in form (Schlick Fresnel,
    /// metal tinting its reflection, roughness widening the reflected horizon), crisp at any resolution.
    static let airLitFragment = ProcessInfo.processInfo.environment["AQ_AIRDEBUG"] != nil ? airLitDebug : airLitFragmentReal
    static let airLitDebug = """
    #pragma arguments
    float4 aq_fixLight;
    float4 aq_airMat;

    #pragma body
    _output.color = float4(abs(normalize(_surface.normal)) * 0.5 + float3(0.5, 0.0, 0.5) * aq_airMat.x, 1.0);
    """
    static let airLitFragmentReal = """
    #pragma arguments
    float4 aq_fixLight;
    float4 aq_airMat;

    #pragma body
    float3 aN = normalize(_surface.normal);
    float3 aV = normalize(-_surface.position);
    float3 aNw = normalize((scn_frame.inverseViewTransform * float4(aN, 0.0)).xyz);
    float3 aVw = normalize((scn_frame.inverseViewTransform * float4(aV, 0.0)).xyz);
    float3 aR = reflect(-aVw, aNw);
    float3 aBase = _surface.diffuse.rgb;
    float aMetal = aq_airMat.x, aRough = max(0.04, aq_airMat.y), aDirect = aq_airMat.z;
    float3 aL = aq_fixLight.rgb;
    float aLv = max(max(aL.r, aL.g), aL.b);
    float3 aTank = (float3(0.06, 0.11, 0.11) + aL * 0.07) * (0.25 + 0.75 * aLv);
    float3 aRoom = float3(0.018, 0.016, 0.014);
    float3 aCeil = float3(0.008, 0.008, 0.009) + aL * 0.012;
    float aDown = smoothstep(0.03, 0.22 + aRough * 0.35, -aR.y);
    float aUp = smoothstep(0.05, 0.55 + aRough * 0.3, aR.y);
    float3 aEnv = mix(mix(aRoom, aTank, aDown), aCeil, aUp);
    // the fixture overhead as a long bright source (only for things it lights; the fixture does not see itself)
    float aSpecPow = mix(90.0, 6.0, aRough);
    aEnv += aL * pow(max(0.0, aR.y), aSpecPow) * (2.0 - aRough * 1.6) * aDirect;
    float aNV = clamp(dot(aN, aV), 0.0, 1.0);
    float3 aF0 = mix(float3(0.04), aBase, aMetal);
    float aOneMinus = 1.0 - aNV;
    float aF5 = aOneMinus * aOneMinus * aOneMinus * aOneMinus * aOneMinus;
    float3 aF = aF0 + (float3(1.0) - aF0) * aF5 * (1.0 - aRough * 0.7);
    float3 aIrr = aRoom * 1.6 + aTank * (0.12 + 0.75 * max(0.0, -aNw.y)) + aL * 0.30 * max(0.0, aNw.y) * aDirect;
    float3 aCol = aBase * (1.0 - aMetal) * aIrr + aF * aEnv;
    _output.color = float4(aCol, 1.0);
    """

    // MARK: - Above the water (overnight, shell)

    /// What is seen through the front pane above the waterline, all at true depth in the air root: the rest of the back
    /// film and the back pane's top edge, the end panes standing above the water (glass at a grazing angle: mostly the
    /// reflection of the dim inside, their top arris catching the fixture), and their top edges.
    private func buildAboveWater() {
        let W = tank.width, H = tank.height, D = tank.depth, g = tank.glass, Hw = tank.waterline
        // the back film above the water, on the back pane's outer face
        let fp = SCNPlane(width: CGFloat(W + 2 * g), height: CGFloat(H - Hw + 1))
        let fm = SCNMaterial()
        fm.lightingModel = .constant
        switch background {
        case .black:
            fm.diffuse.contents = AQColor.aq(0.006, 0.007, 0.008)
        case .frosted:
            fm.diffuse.contents = AquariumTank.frostedImage(random: random)
            fm.diffuse.contentsTransform = AquariumTank.filmTransform(top: H, bottom: Hw - 1, fullTop: H + 1, fullBottom: -1)
            fm.diffuse.intensity = 1.08   // no water between: a touch brighter and whiter than through it
        }
        fp.materials = [fm]
        let fn = SCNNode(geometry: fp)
        fn.name = "tank.backFilm.air"
        fn.simdPosition = SIMD3(0, (H + Hw - 1) / 2, -D - g - 0.02)
        airNode.addChildNode(fn)

        // the back pane's top edge: a fine bright line (the top face seen by total reflection from inside the glass)
        let bt = SCNPlane(width: CGFloat(W), height: 0.32)
        let btm = AquariumTank.shellMaterial(kind: 2, size: SIMD2(W, 0.32), extra: SIMD4(g, 0, 0, 0))
        registerAirLit(btm)
        bt.materials = [btm]
        let btn = SCNNode(geometry: bt)
        btn.name = "tank.edge.backTop"
        btn.simdPosition = SIMD3(0, H - 0.12, -D + 0.01)
        btn.renderingOrder = 24
        airNode.addChildNode(btn)

        // the end panes above the water
        let filmCol: SIMD3<Float> = background == .frosted ? SIMD3(0.42, 0.58, 0.70) : SIMD3(0.010, 0.012, 0.014)
        for sgn in [Float(-1), 1] {
            let p = SCNPlane(width: CGFloat(D), height: CGFloat(H - Hw + 0.4))
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = AquariumWater.white1x1()
            m.shaderModifiers = [.fragment: AquariumTank.paneAboveFragment]
            m.setValue(NSValue(scnVector4: SCNVector4(D, H, Hw, 0)), forKey: "aq_paneA")
            m.setValue(NSValue(scnVector3: SCNVector3(filmCol)), forKey: "aq_paneFilm")
            registerAirLit(m)
            p.materials = [m]
            let n = SCNNode(geometry: p)
            n.name = sgn < 0 ? "tank.sideGlass.left.air" : "tank.sideGlass.right.air"
            n.simdEulerAngles = SIMD3(0, sgn < 0 ? Float.pi / 2 : -Float.pi / 2, 0)
            n.simdPosition = SIMD3(sgn * W / 2, (H + Hw - 0.4) / 2, -D / 2)
            airNode.addChildNode(n)
        }
    }

    /// An end pane above the water, seen from the front at a grazing angle (world position in true cm).
    static let paneAboveFragment = """
    #pragma arguments
    float4 aq_fixLight;
    float4 aq_paneA;
    float3 aq_paneFilm;

    #pragma body
    """ + "\n" + AQShaders.worldPos + "\n" + """
    float pD = aq_paneA.x, pH = aq_paneA.y, pW = aq_paneA.z;
    float back = clamp(-aq_wp.z / pD, 0.0, 1.0);
    float down = pH - aq_wp.y;                       // cm under the top edge
    float3 L = aq_fixLight.rgb;
    float lv = max(max(L.r, L.g), L.b);
    // the reflection of the back strip and of the dim air over the water, brighter toward the back (more grazing)
    float3 col = aq_paneFilm * (0.035 + 0.06 * back) + float3(0.006, 0.009, 0.009) * lv;
    // the fixture's glow reflected high on the pane, the water's glow low on it
    col += L * 0.035 * exp(-down / 1.2);
    col += float3(0.03, 0.06, 0.06) * lv * exp(-(aq_wp.y - pW) / 0.7);
    // the top arris and light piped along the pane, glowing at its front edge
    float te = (down - 0.10) / 0.06;
    float3 glass = float3(0.50, 0.86, 0.78) * mix(float3(1.0), L / max(1e-3, lv), 0.55);
    col += glass * lv * (0.55 * exp(-te * te) + 0.10 * exp(aq_wp.z / 0.7) + 0.05 * exp(-(pD + aq_wp.z) / 0.7));
    _output.color = float4(col, 1.0);
    """

    // MARK: - The light (overnight, shell)

    /// A rimless tank's LED light as it is really fitted: a slim anodised aluminium body across the tank toward the back of the rim,
    /// 1.2 cm above the rim on two brackets that clip over the end panes' top edges, a recessed panel of lensed
    /// emitters underneath, and the power lead leaving the back of the body and dropping behind the tank. The camera is
    /// below the rim, so only the lower edge of the body shows at the top of the picture (its front face, the bright
    /// lower chamfer reflecting the lit water, the emitters glowing in the recess), the brackets on the glass and the
    /// lead over the back pane. Under the reef moods the white channels go down and royal-blue and violet emitters
    /// carry the light. Constant-lit shaders; a few thousand triangles; a fraction of a percent of the frame.
    ///
    /// Album fixture (overnight): the bar is set back toward the rear of the rim, its back face 5 cm in front of the back
    /// pane (its brackets clear of the lily pipes, the heater cap and the airline behind it), the way people
    /// fit one to leave the front of the tank open for a hand or a net. Everything that leaves or enters the water
    /// (the album's pull, the net, the new album's drop) crosses the rim's height in the open strip in front of it.
    struct Fixture {
        /// Body front and back faces (true cm, z), the lowest point of the bar and its brackets, and the top of the bar.
        let zFront: Float, zBack: Float, yBottom: Float, yTop: Float
        /// Anything at or above `yBottom - margin` must be at z >= `laneBack(margin)`: in front of the bar, never under,
        /// in or over it.
        func laneBack(_ margin: Float) -> Float { zFront + margin }
        /// How far (cm) point `p` intrudes behind the open lane in front of the bar (0 when clear).
        func intrusion(_ p: SIMD3<Float>, margin: Float) -> Float {
            guard p.y >= yBottom - margin else { return 0 }
            return Swift.max(0, laneBack(margin) - p.z)
        }
    }
    /// A slim bar (4.4 cm front to back, as the slim planted-tank bars are), so the open strip in front of it is 44 cm
    /// deep: room for the 47 cm album to come down at a lean.
    static let fixtureDepth: Float = 4.4, fixtureThick: Float = 1.6, fixtureLift: Float = 1.2
    static func fixture(_ tank: AquariumTankSpec) -> Fixture {
        let zc = fixtureCentreZ(tank), yb = tank.height + fixtureLift
        return Fixture(zFront: zc + fixtureDepth / 2, zBack: zc - fixtureDepth / 2,
                       yBottom: yb - 0.36, yTop: yb + fixtureThick + 0.9)   // (the brackets' arms under it; the lead's boot over it)
    }
    /// The bar's centre line: its brackets clear the heater cap and the lily pipes' hooks behind it by 1 cm or more.
    static func fixtureCentreZ(_ tank: AquariumTankSpec) -> Float { -tank.depth + 7.2 }

    private func buildFixture() {
        let W = tank.width, H = tank.height, D = tank.depth, g = tank.glass
        let L: Float = W - 18, depth = AquariumTank.fixtureDepth, thick = AquariumTank.fixtureThick
        let zc = AquariumTank.fixtureCentreZ(tank), yb = H + AquariumTank.fixtureLift
        let root = SCNNode()
        root.name = "tank.fixture"
        root.simdPosition = SIMD3(0, yb, zc)

        let alu = airLit(base: SIMD3(0.20, 0.21, 0.23), metal: 1, rough: 0.42, direct: 0)   // dark grey anodised
        let aluLit = airLit(base: SIMD3(0.20, 0.21, 0.23), metal: 1, rough: 0.40, direct: 0.6)
        let plastic = airLit(base: SIMD3(0.025, 0.025, 0.027), metal: 0, rough: 0.35, direct: 0.8)
        let rubber = airLit(base: SIMD3(0.015, 0.015, 0.016), metal: 0, rough: 0.6, direct: 0.6)

        // the body: a rounded-rectangle extrusion along x, local origin at the middle of its underside
        let body = AquariumTank.extrusion(length: L, depth: depth, height: thick, rTop: 0.45, rBottom: 0.22)
        body.materials = [alu]
        let bn = SCNNode(geometry: body)
        bn.name = "tank.fixture.body"
        root.addChildNode(bn)

        // the emitter panel, recessed a hair into the underside
        let panel = SCNPlane(width: CGFloat(L - 2.4), height: CGFloat(depth - 1.4))
        let pm = SCNMaterial()
        pm.lightingModel = .constant
        pm.diffuse.contents = AquariumWater.white1x1()
        pm.shaderModifiers = [.fragment: AquariumTank.emitterFragment]
        pm.setValue(NSValue(scnVector4: SCNVector4(L - 2.4, depth - 1.4, 0, 0)), forKey: "aq_fixPanel")
        registerAirLit(pm)
        panel.materials = [pm]
        let pn = SCNNode(geometry: panel)
        pn.name = "tank.fixture.emitters"
        pn.simdEulerAngles = SIMD3(Float.pi / 2, 0, 0)   // facing down
        pn.simdPosition = SIMD3(0, -0.02, 0)
        root.addChildNode(pn)

        // brackets: an arm under each end of the body out to the end pane, a foot down to a clip over the glass
        var am = AQMesh(), cm = AQMesh()
        let white = SIMD3<Float>(1, 1, 1)
        for sgn in [Float(-1), 1] {
            let xg = sgn * (W / 2 + g / 2)            // over the end pane's top edge
            let xin = sgn * (L / 2 - 4)
            let armY: Float = -0.18                     // under the body
            let ax0 = Swift.min(xin, xg + sgn * 0.45), ax1 = Swift.max(xin, xg + sgn * 0.45)
            am.append(AquariumEquipment.box(centre: SIMD3((ax0 + ax1) / 2, armY, 0), size: SIMD3(ax1 - ax0, 0.34, 1.1), color: white))
            // the foot: from the arm down to the clip's top
            let clipTop = H + 0.42 - yb
            am.append(AquariumEquipment.box(centre: SIMD3(xg, (armY + clipTop) / 2, 0), size: SIMD3(0.9, armY - clipTop + 0.34, 1.1), color: white))
            // the clip: a black U over the glass, a rubber pad each side
            let span = g + 0.5
            cm.append(AquariumEquipment.box(centre: SIMD3(xg, clipTop - 0.21, 0), size: SIMD3(span + 0.5, 0.42, 2.2), color: white))
            for side in [Float(-1), 1] {
                cm.append(AquariumEquipment.box(centre: SIMD3(xg + side * (span / 2 + 0.12), clipTop - 0.42 - 0.8, 0), size: SIMD3(0.24, 1.6, 2.2), color: white))
            }
        }
        let ag = am.geometry(); ag.materials = [aluLit]
        let an = SCNNode(geometry: ag); an.name = "tank.fixture.brackets"; root.addChildNode(an)
        let cg = cm.geometry(); cg.materials = [plastic]
        let cn = SCNNode(geometry: cg); cn.name = "tank.fixture.clips"; root.addChildNode(cn)

        // the power lead: out of a strain-relief boot at the back of the right end, back over the back pane, down behind
        var lm = AQMesh()
        let x0 = L / 2 - 6
        let bo = -D - g - zc   // the back pane's outer face, local z
        let lead = [SIMD3<Float>(x0, 0.7, -depth / 2 - 0.4), SIMD3(x0 + 0.4, 0.9, -depth / 2 - 2.0), SIMD3(x0 + 1.0, 0.3, bo + g + 1.4),
                    SIMD3(x0 + 2.0, -1.0, bo - 1.2), SIMD3(x0 + 2.6, -5.0, bo - 2.4), SIMD3(x0 + 3.0, -20, bo - 2.8)]
        lm.append(AquariumEquipment.tube(AQCurve.sample(lead, step: 0.5), radius: { _ in 0.24 }, sides: 12, color: white))
        lm.append(AquariumEquipment.tube([SIMD3(x0, 0.7, -depth / 2 + 0.2), SIMD3(x0, 0.72, -depth / 2 - 1.6)], radius: { t in 0.42 - 0.14 * t }, sides: 14, color: white, capEnd: true))
        let lg = lm.geometry(); lg.materials = [rubber]
        let ln = SCNNode(geometry: lg); ln.name = "tank.fixture.lead"; root.addChildNode(ln)

        airNode.addChildNode(root)
    }

    /// The recessed emitter panel seen from below: rows of lensed emitters on a dark board, each a hot die in a clear
    /// lens with a soft halo, white and red-green-blue for the planted moods, royal blue, blue and violet (whites nearly
    /// off) when the light is blue. HDR: the dies are well over white, so the bloom gives them their glare.
    static let emitterFragment = """
    #pragma arguments
    float4 aq_fixLight;
    float4 aq_fixPanel;

    #pragma body
    float2 eUV = _surface.diffuseTexcoord;
    float ex = eUV.x * aq_fixPanel.x, ez = eUV.y * aq_fixPanel.y;
    float3 eL = aq_fixLight.rgb;
    float eBlue = aq_fixLight.w;
    float eLv = max(max(eL.r, eL.g), eL.b);
    float ePitch = 2.3;
    float eRow = ez < aq_fixPanel.y * 0.5 ? 0.0 : 1.0;
    float eOff = eRow * ePitch * 0.5;
    float eCi = floor((ex + eOff) / ePitch);
    float2 eD = float2(ex + eOff - (eCi + 0.5) * ePitch, ez - aq_fixPanel.y * (eRow < 0.5 ? 0.30 : 0.70));
    float eR = length(float2(eD.x, eD.y * 0.30));   // the lenses seen 6 degrees from edge on: their glow spreads along z
    float eK = fmod(eCi + eRow * 2.0, 4.0);
    float eC3 = fmod(eCi, 3.0);
    float3 eW = float3(1.0, 0.95, 0.88);
    float3 eRGB = eC3 < 1.0 ? float3(1.0, 0.12, 0.06) : (eC3 < 2.0 ? float3(0.18, 1.0, 0.22) : float3(0.12, 0.28, 1.0));
    float3 eDay = eK < 2.5 ? eW : eRGB * 0.7;
    float3 eReef = eK < 1.0 ? float3(0.10, 0.22, 1.0) : (eK < 2.0 ? float3(0.12, 0.42, 1.0) : (eK < 3.0 ? float3(0.42, 0.12, 1.0) : eW * 0.10));
    float3 eCol = mix(eDay, eReef, eBlue);
    float eLens = 1.0 - smoothstep(0.55, 0.65, eR);
    float eDie = exp(-eR * eR / (2.0 * 0.075 * 0.075));
    float eHalo = exp(-eR * eR / (2.0 * 0.30 * 0.30));
    float3 col = float3(0.016, 0.017, 0.019) + float3(0.035) * eLens;
    col += eCol * eLv * (eDie * 22.0 + eHalo * 3.0 * eLens);
    col += mix(eW, float3(0.15, 0.30, 1.0), eBlue) * eLv * 0.22;   // the light scattered in the lens plate
    _output.color = float4(col, 1.0);
    """

    /// A rounded-rectangle profile (in z and y; the underside at y 0, `depth` along z centred, `height` up) extruded along x
    /// over `length` (centred), with flat end caps. uv: x along the length, y round the profile.
    static func extrusion(length: Float, depth: Float, height: Float, rTop: Float, rBottom: Float) -> SCNGeometry {
        var prof: [(p: SIMD2<Float>, n: SIMD2<Float>)] = []   // (z, y)
        let hz = depth / 2
        func arc(_ c: SIMD2<Float>, _ r: Float, _ a0: Float, _ a1: Float) {
            let seg = 6
            for i in 0...seg {
                let a = a0 + (a1 - a0) * Float(i) / Float(seg)
                let n = SIMD2<Float>(cos(a), sin(a))
                prof.append((c + n * r, n))
            }
        }
        // counter-clockwise seen from +x (z to the right, y up): bottom-front, top-front, top-back, bottom-back
        arc(SIMD2(hz - rBottom, rBottom), rBottom, -Float.pi / 2, 0)
        arc(SIMD2(hz - rTop, height - rTop), rTop, 0, Float.pi / 2)
        arc(SIMD2(-hz + rTop, height - rTop), rTop, Float.pi / 2, Float.pi)
        arc(SIMD2(-hz + rBottom, rBottom), rBottom, Float.pi, 1.5 * Float.pi)
        var m = AQMesh()
        let n = prof.count
        for (i, q) in prof.enumerated() {
            let v = Float(i) / Float(n)
            m.add(SIMD3(-length / 2, q.p.y, q.p.x), SIMD3(0, q.n.y, q.n.x), SIMD2(0, v))
            m.add(SIMD3(length / 2, q.p.y, q.p.x), SIMD3(0, q.n.y, q.n.x), SIMD2(1, v))
        }
        for i in 0..<n {
            let a = UInt32(i * 2), b = UInt32(((i + 1) % n) * 2)
            // faces outward (counter-clockwise seen from outside)
            m.quad(a, a + 1, b, b + 1)
        }
        for sgn in [Float(-1), 1] {
            let c = m.add(SIMD3(sgn * length / 2, height / 2, 0), SIMD3(sgn, 0, 0), SIMD2(0.5, 0.5))
            let base = UInt32(m.vertexCount)
            for q in prof { m.add(SIMD3(sgn * length / 2, q.p.y, q.p.x), SIMD3(sgn, 0, 0), SIMD2(0.5, 0.5)) }
            for i in 0..<n {
                let a = base + UInt32(i), b = base + UInt32((i + 1) % n)
                if sgn > 0 { m.tri(c, b, a) } else { m.tri(c, a, b) }
            }
        }
        return m.geometry()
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
            registerAirLit(m)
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
        let bm = AquariumTank.shellMaterial(kind: 1, size: SIMD2(bw, bh), extra: SIMD4(g, mat, 0, 0))
        registerAirLit(bm)
        bp.materials = [bm]
        let bn = SCNNode(geometry: bp)
        bn.name = "tank.edge.bottom"
        bn.simdPosition = SIMD3(0, -bh / 2, zf)
        airNode.addChildNode(bn)
        let tp = SCNPlane(width: CGFloat(bw), height: 0.3)
        let tm = AquariumTank.shellMaterial(kind: 2, size: SIMD2(bw, 0.3), extra: SIMD4(g, 0, 0, 0))
        registerAirLit(tm)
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

    /// Overnight (shell): low-iron glass (the usual for a rimless tank) seen end on is a pale aqua, not bottle green: the
    /// edge face shows the light that ran the length of the pane, so it glows, brightest high up near the fixture and
    /// tinted by it (blue under the reef light); a polished arris each side is a bright hairline; the black silicone sits
    /// just behind the inner face. Everything scales with the tank light (`aq_fixLight`).
    static let shellFragment = """
    #pragma arguments
    float4 aq_shellA;
    float4 aq_shellB;
    float4 aq_fixLight;

    #pragma body
    float2 shUV = _surface.diffuseTexcoord;
    float shKind = aq_shellA.x;
    float3 shCol = float3(0.0);
    float shA = 1.0;
    float3 shL = aq_fixLight.rgb;
    float shLv = max(max(shL.r, shL.g), shL.b);
    float3 shGlass = float3(0.46, 0.84, 0.76) * mix(float3(1.0), shL / max(1e-3, shLv), 0.55);
    float shK = 0.30 + 0.70 * shLv;
    if (shKind < 0.5) {
        float g = aq_shellB.x, bead = aq_shellB.y, H = aq_shellA.z;
        float s = shUV.x * aq_shellA.y - bead;          // cm from the inner face of the glass (negative: the bead)
        float y = (1.0 - shUV.y) * H;                   // cm up from the floor
        float yi = floor(y * 3.0);
        float h0 = fract(sin(yi * 127.1) * 43758.5453), h1 = fract(sin((yi + 1.0) * 127.1) * 43758.5453);
        float wob = mix(h0, h1, fract(y * 3.0));
        float bw = 0.30 + 0.16 * wob + 0.12 * sin(y * 0.21);
        float lit = (0.32 + 0.68 * exp(-(H - y) / 16.0)) * shK;   // light piped down from the top of the glass
        if (s < 0.0) {
            // the squeezed-out bead inside the corner, black, a wet sheen along its edge
            float inBead = smoothstep(-bw - 0.04, -bw + 0.02, s);
            float sq = (s + bw * 0.55) / 0.05;
            float sheen = exp(-sq * sq) * 0.05;
            // clear silicone (overnight, shell: black read as a black border round the picture): a grey, slightly
            // milky seam with a wet sheen
            shCol = float3(0.075, 0.090, 0.088) * lit + float3(0.6, 0.75, 0.7) * sheen * 3.0 * lit;
            shA = inBead;
        } else {
            float f = s / g;
            float qi = (s - 0.035) / 0.03, qo = (g - s - 0.045) / 0.035, qs = (s - 0.13) / 0.05;
            float inner = exp(-qi * qi);
            float outer = exp(-qo * qo);
            float mid = 0.55 + 0.45 * sin(f * 3.14159);
            float grain = 0.88 + 0.24 * fract(sin(floor(y * 5.0) * 91.7) * 43758.5453);
            float under = (y < aq_shellB.z) ? 0.78 : 1.0;   // under the water the edge sees the tank, above it the light
            shCol = shGlass * (0.34 * mid * grain * under + 0.55 * inner + 0.40 * outer) * lit;
            shCol *= 1.0 - 0.30 * exp(-qs * qs);           // the silicone behind the inner face greys a band
        }
    } else if (shKind < 1.5) {
        float g = aq_shellB.x;
        float t = shUV.y * aq_shellA.z;                // cm below the floor
        float x = shUV.x * aq_shellA.y;
        if (t < g) {
            float f = t / g;
            float n = fract(sin(floor(x * 3.0) * 12.9898) * 43758.5453) * 0.6 + fract(sin(floor(x * 9.0) * 78.233) * 43758.5453) * 0.4;
            float3 gravel = float3(0.060, 0.050, 0.034) * n * (1.0 - 0.6 * f);
            float qt = t / 0.05, qa = (g - t - 0.045) / 0.035;
            float top = exp(-qt * qt);
            float arris = exp(-qa * qa);
            shCol = (shGlass * (0.07 + 0.30 * top + 0.22 * arris) + gravel * 1.1) * shK;
        } else {
            float edge = 0.04 * fract(sin(floor(x * 2.0) * 39.3468) * 43758.5453);
            shCol = (t < g + edge) ? shGlass * 0.04 * shK : float3(0.006, 0.006, 0.006);
        }
    } else {
        float v = shUV.y;                              // 0 at the top of the strip
        float q = (v - 0.55) / 0.12;
        float line = exp(-q * q);
        shCol = shGlass * (0.10 + 0.22 * line) * shK;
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

    /// The room behind the tank, out of focus (overnight, shell): a dim, warm grey wall, a little lighter just over the
    /// tank where the fixture's spill lands (the pool itself is `addWallLight`), darker away from it, the soft lower edge
    /// of a framed picture over the right half catching that light, and a broad, faint mottle. Everything soft (the
    /// camera is focused 3.5 m away on the glass, the wall is 80 cm further): no feature sharper than about 3 cm.
    static func wallImage(random: AquariumRandom) -> CGImage? {
        var r = random.fork("roomwall")
        let seed = UInt32(truncatingIfNeeded: r.next())
        let H = 256, Wd = 512
        var px = [UInt8](repeating: 255, count: Wd * H * 4)
        func soft(_ e0: Float, _ e1: Float, _ x: Float) -> Float { aqSmoothstep(e0, e1, x) }
        for y in 0..<H {
            let wy = 320 - Float(y) / Float(H - 1) * 400       // world y of this row (plane spans -80 ... 320)
            for x in 0..<Wd {
                let wx = (Float(x) / Float(Wd - 1) - 0.5) * 900  // plane spans -450 ... 450
                let near = exp(-(wx * wx) / (2 * 110 * 110)) * exp(-pow(max(0, wy - 84) / 60, 2))
                var k: Float = 0.030 + 0.050 * near   // sRGB bytes (the image is colour managed): a dark room, the tank its main light
                // a picture frame over the right half: its lower edge at about y 92, from x 8 to 78
                let inX = soft(4, 12, wx) * (1 - soft(74, 82, wx))
                let inY = soft(89.5, 94.5, wy)
                let frame = inX * inY
                let rim = inX * exp(-pow((wy - 91.5) / 1.6, 2))
                k = k * (1 - 0.45 * frame) + 0.035 * rim * (0.4 + 0.6 * near)
                let mott = AQNoise.fbm(wx / 60, wy / 60, octaves: 3, seed: seed) - 0.5
                k *= 1 + 0.10 * mott
                // the wall away from the tank falls off
                k *= 1 - 0.6 * soft(110, 260, abs(wx))
                let o = (y * Wd + x) * 4
                px[o] = AQBitmap.byte(k); px[o + 1] = AQBitmap.byte(k * 0.95); px[o + 2] = AQBitmap.byte(k * 0.88)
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
