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
            m.shaderModifiers = [.fragment: AQShaders.sideGlassFragment]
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

        // Silicone seams: a small fillet in each vertical corner (clear silicone: milky grey, a little gloss).
        let sil = SCNMaterial()
        sil.lightingModel = .physicallyBased
        sil.diffuse.contents = AQColor.aq(0.40, 0.46, 0.44)
        sil.transparency = 0.6
        sil.roughness.contents = NSNumber(value: 0.35)
        sil.writesToDepthBuffer = false
        sil.isDoubleSided = true
        medium.apply(to: sil)
        for (x, z) in [(-W / 2, Float(0)), (W / 2, Float(0)), (-W / 2, -D), (W / 2, -D)] {
            let g = AquariumTank.fillet(length: Hw, leg: 0.45)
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

        // Algae film: a soft green-brown diatom haze and spot algae in the lower corners of the front
        // glass (inside), where the cleaning magnet misses.
        for sgn in [Float(-1), 1] {
            let aw: Float = 30, ah: Float = 26
            let ap = SCNPlane(width: CGFloat(aw), height: CGFloat(ah))
            let am = SCNMaterial()
            am.lightingModel = .constant
            am.diffuse.contents = AquariumTank.algaeImage(random: random.fork(sgn < 0 ? "algae.l" : "algae.r"), flip: sgn > 0)
            am.blendMode = .alpha
            am.writesToDepthBuffer = false
            ap.materials = [am]
            let an = SCNNode(geometry: ap)
            an.name = "tank.algae"
            an.simdPosition = SIMD3(sgn * (W / 2 - aw / 2), ah / 2 + 0.5, -0.03)
            an.renderingOrder = 22
            waterNode.addChildNode(an)
        }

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

    /// The room wall: dim, warm grey, brighter just behind the light bar where its spill lands.
    static func wallImage() -> CGImage? {
        let H = 256
        var px = [UInt8](repeating: 255, count: H * 4)
        for y in 0..<H {
            let wy = 320 - Float(y) / Float(H - 1) * 400       // world y of this row (plane spans -80 ... 320)
            let glow = exp(-pow((wy - 84) / 14, 2)) * 0.22
            let k = 0.20 + glow
            let o = y * 4
            px[o] = AQBitmap.byte(k); px[o + 1] = AQBitmap.byte(k * 0.96); px[o + 2] = AQBitmap.byte(k * 0.90)
        }
        return AQBitmap.image(width: 1, height: H, rgba: px)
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

    /// Corner algae: densest in the corner, fading inward, made of a faint film and scattered dots.
    static func algaeImage(random: AquariumRandom, flip: Bool) -> CGImage? {
        var r = random
        let seed = UInt32(truncatingIfNeeded: r.next())
        let N = 256
        var px = [UInt8](repeating: 0, count: N * N * 4)
        var dots = [(Float, Float, Float)]()
        for _ in 0..<160 {
            let u = pow(r.unit(), 1.6), v = pow(r.unit(), 1.4)
            dots.append((u, v, r.range(0.004, 0.012)))
        }
        for y in 0..<N {
            for x in 0..<N {
                var u = Float(x) / Float(N - 1), v = 1 - Float(y) / Float(N - 1)   // v: 0 bottom
                if flip { u = 1 - u }
                let corner = exp(-(u * u) / 0.10 - (v * v) / 0.16)
                let film = corner * (0.35 + 0.65 * AQNoise.fbm(u * 9, v * 9, octaves: 4, seed: seed))
                var spot: Float = 0
                for d in dots where abs(d.0 - u) < 0.02 && abs(d.1 - v) < 0.02 {
                    let dd = hypot(d.0 - u, d.1 - v)
                    spot = max(spot, 1 - aqSmoothstep(d.2 * 0.6, d.2, dd))
                }
                spot *= exp(-(u * u) / 0.25 - (v * v) / 0.35)
                let a = min(0.7, film * 0.5 + spot * 0.7)
                let c = simd_mix(SIMD3<Float>(0.36, 0.40, 0.20), SIMD3<Float>(0.22, 0.36, 0.14), SIMD3(repeating: spot))
                let o = (y * N + x) * 4
                px[o] = AQBitmap.byte(c.x * a); px[o + 1] = AQBitmap.byte(c.y * a); px[o + 2] = AQBitmap.byte(c.z * a); px[o + 3] = AQBitmap.byte(a)
            }
        }
        return AQBitmap.image(width: N, height: N, rgba: px)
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
