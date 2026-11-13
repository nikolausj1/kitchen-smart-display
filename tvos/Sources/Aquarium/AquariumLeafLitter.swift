import Foundation
import SceneKit
import simd

/// Round 4c: a bed of fallen leaves for the blackwater creek (layout F): a few hundred leaves lying on the bed,
/// overlapping, curled a little, in browns from tan to almost black (catappa and oak leaves as a tannin tank has).
/// Real polygons (a leaf outline fan with a midrib crease, no texture, so no image for SceneKit to keep), vertex
/// coloured, one draw call, water medium applied. Built once at assembly; static.
enum AquariumLeafLitter {
    static func build(in scene: AquariumScene, seed: UInt64, count: Int = 520) -> SCNNode {
        var r = AquariumRandom(seed: seed &+ 0x1EAF)
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        let tank = scene.tank
        let browns: [SIMD3<Float>] = [SIMD3(0.36, 0.22, 0.10), SIMD3(0.26, 0.15, 0.07), SIMD3(0.45, 0.30, 0.14),
                                      SIMD3(0.18, 0.11, 0.06), SIMD3(0.52, 0.36, 0.18), SIMD3(0.30, 0.20, 0.12)]
        var placed = 0, tries = 0
        while placed < count && tries < count * 6 {
            tries += 1
            let x = r.range(-tank.width / 2 + 3, tank.width / 2 - 3)
            // denser toward the back and the sides, thinner in the open front middle
            let z = -tank.depth * pow(r.unit(), 0.7) + 1
            if z > -4 { continue }
            if abs(x) < 26 && z > -22 && r.unit() < 0.55 { continue }
            let p0 = SIMD3<Float>(x, 0, z)
            if let sc = scene.scape, sc.distance(to: SIMD3(x, scene.sandHeight(x: x, z: z) + 0.5, z)) < 0.6 { continue }
            let len = r.range(8, 17), wid = len * r.range(0.4, 0.58)   // catappa and oak leaves, big
            let yaw = r.range(0, 2 * .pi)
            let curl = r.range(0.15, 0.6)        // cm the edges lift
            let tip = r.range(-0.3, 0.8)         // the tip lifts a little
            let base = SIMD3<Float>(cos(yaw), 0, sin(yaw)), side = SIMD3<Float>(-sin(yaw), 0, cos(yaw))
            let c = browns[Int(r.next() % UInt64(browns.count))] * r.range(0.45, 0.8)   // wet, tannin-dark
            let i0 = UInt32(pos.count)
            // midrib points along the leaf (u = 0 ... 1), two edge points either side
            let N = 6
            for k in 0...N {
                let u = Float(k) / Float(N)
                let along = (u - 0.5) * len
                let halfW = wid * 0.5 * sin(.pi * pow(u, 0.85))     // leaf outline: round base, pointed tip
                let lift = tip * u * u
                for s in [-1, 0, 1] as [Float] {
                    let q = p0 + base * along + side * (s * halfW)
                    let h = scene.sandHeight(x: q.x, z: q.z) + 0.12 + lift + abs(s) * curl * sin(.pi * u)
                    pos.append(SIMD3(q.x, h, q.z))
                    nrm.append(simd_normalize(SIMD3(0, 1, 0) - side * s * 0.25))
                    let shade: Float = s == 0 ? 0.8 : (1.0 + r.range(-0.08, 0.08))   // a darker midrib
                    col.append(SIMD4(c * shade, 1))
                }
            }
            for k in 0..<N {
                let a = i0 + UInt32(k * 3), b = a + 3
                idx += [a, a + 1, b, a + 1, b + 1, b, a + 1, a + 2, b + 1, a + 2, b + 2, b + 1]
            }
            placed += 1
        }
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.colors(col)],
                            elements: [AQGeometry.element(idx)])
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.aq(1, 1, 1)
        m.roughness.contents = NSNumber(value: 0.92)
        m.diffuse.intensity = 0.7   // wet dead leaves soak up the light (they read golden under warm caustics)
        m.isDoubleSided = true
        scene.applyWater(to: m)
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.name = "leafLitter"
        n.castsShadow = false
        return n
    }
}

extension AquariumLeafLitter {
    /// Round 4c: the jellyfish tank's backlight: a panel just inside the back glass glowing blue, brightest at the
    /// centre and falling to black at the edges and the bottom (computed in the shader from the texture coordinate:
    /// no image).
    static let whiteImage: CGImage? = AQBitmap.image(width: 1, height: 1, rgba: [255, 255, 255, 255])
    static func jellyGlow(in scene: AquariumScene) -> SCNNode {
        let t = scene.tank
        let plane = SCNPlane(width: CGFloat(t.width), height: CGFloat(t.waterline))
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = whiteImage
        m.writesToDepthBuffer = true
        m.shaderModifiers = [.fragment: """
        float2 q = (_surface.diffuseTexcoord - float2(0.5, 0.42)) * float2(1.25, 1.55);
        float g = saturate(1.0 - length(q));
        g = g * g * g;
        float floorFade = smoothstep(0.98, 0.72, _surface.diffuseTexcoord.y);
        // the backlight's colour drifts slowly, blue to violet to teal and back (about two minutes a cycle)
        float ph = scn_frame.time * 0.052;
        float3 blue = float3(0.02, 0.16, 0.55), violet = float3(0.16, 0.06, 0.50), teal = float3(0.0, 0.28, 0.42);
        float3 col = mix(mix(blue, violet, 0.5 + 0.5 * sin(ph)), teal, 0.5 + 0.5 * sin(ph * 0.61 + 2.0));
        _output.color = float4(col * (g * 0.55) * floorFade, 1.0);
        """]
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.name = "jelly.backlight"
        n.simdPosition = SIMD3(0, t.waterline / 2, -t.depth + 0.6)
        n.castsShadow = false
        return n
    }
}

extension AquariumLeafLitter {
    /// Round 4f: the mangrove's silhouette: arching roots that rise out of the water through the surface into the air
    /// strip, and a canopy of leathery leaves overhanging the water from the left and right (what the archerfish
    /// shoot at). Static polygons, vertex coloured, two draw calls; the roots under water get the water medium.
    static func mangroveCanopy(in scene: AquariumScene, seed: UInt64) -> SCNNode {
        var r = AquariumRandom(seed: seed &+ 0x3A9)
        let root = SCNNode(); root.name = "mangrove"
        let t = scene.tank
        // roots: tubes from the bed up past the surface, bending over at the top
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        func tube(_ pts: [SIMD3<Float>], _ r0: Float, _ r1: Float) {
            let sides = 7
            for (k, p) in pts.enumerated() {
                let f = Float(k) / Float(pts.count - 1)
                let rad = r0 + (r1 - r0) * f
                let d = simd_normalize(pts[min(k + 1, pts.count - 1)] - pts[max(k - 1, 0)])
                let u = simd_normalize(simd_cross(d, SIMD3(0, 0, 1))), v = simd_cross(d, u)
                for i in 0...sides {
                    let a = Float(i) / Float(sides) * 2 * .pi
                    let n = u * cos(a) + v * sin(a)
                    pos.append(p + n * rad); nrm.append(n)
                    let wet: Float = p.y < t.waterline ? 0.75 : 1.0
                    col.append(SIMD4(SIMD3<Float>(0.30, 0.22, 0.15) * wet * r.range(0.9, 1.1), 1))
                }
                if k > 0 {
                    let b0 = UInt32(pos.count - 2 * (sides + 1)), b1 = UInt32(pos.count - (sides + 1))
                    for i in 0..<sides { idx += [b0 + UInt32(i), b0 + UInt32(i + 1), b1 + UInt32(i), b0 + UInt32(i + 1), b1 + UInt32(i + 1), b1 + UInt32(i)] }
                }
            }
        }
        for side: Float in [-1, 1] {
            for k in 0..<3 {
                let x0 = side * r.range(48, 68), z0 = r.range(-40, -22)
                let top = t.waterline + r.range(3.0, 7.0)
                let lean = -side * r.range(6, 14)
                var pts: [SIMD3<Float>] = []
                for j in 0...10 {
                    let f = Float(j) / 10
                    let y = scene.sandHeight(x: x0, z: z0) - 1 + (top - scene.sandHeight(x: x0, z: z0) + 1) * sin(f * .pi / 2)
                    pts.append(SIMD3(x0 + lean * f * f, y, z0 + Float(k) * 0.5))
                }
                tube(pts, r.range(1.4, 2.0), r.range(0.7, 1.0))
            }
        }
        let rg = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.colors(col)],
                             elements: [AQGeometry.element(idx)])
        let rm = SCNMaterial(); rm.lightingModel = .physicallyBased; rm.diffuse.contents = AQColor.aq(1, 1, 1)
        rm.roughness.contents = NSNumber(value: 0.85)
        rg.materials = [rm]
        let rn = SCNNode(geometry: rg); rn.name = "mangrove.roots"
        root.addChildNode(rn)
        // leaves: overlapping leathery ovals overhanging from both sides, just above the water, drooping toward it
        pos.removeAll(); nrm.removeAll(); col.removeAll(); idx.removeAll()
        for side: Float in [-1, 1] {
            for _ in 0..<110 {
                let x = side * r.range(26, 72) , z = r.range(-46, -6)
                let y = t.waterline + r.range(1.0, 7.0)
                let len = r.range(7, 13), wid = len * r.range(0.4, 0.5)
                let yaw = r.range(0, 2 * .pi)
                let droop = r.range(0.2, 0.6)
                let ax = SIMD3<Float>(cos(yaw), -droop, sin(yaw)), sd = SIMD3<Float>(-sin(yaw), 0, cos(yaw))
                let c = SIMD3<Float>(0.18, 0.32, 0.10) * r.range(0.75, 1.3)
                let c0 = UInt32(pos.count)
                let p0 = SIMD3<Float>(x, y, z)
                for k in 0...5 {
                    let u = Float(k) / 5
                    let w = wid * 0.5 * sin(.pi * pow(u, 0.8))
                    for s in [-1, 1] as [Float] {
                        pos.append(p0 + ax * (u * len) + sd * (s * w)); nrm.append(SIMD3(0, 1, 0))
                        col.append(SIMD4(c * (s < 0 ? 0.9 : 1.0), 1))
                    }
                }
                for k in 0..<5 { let a = c0 + UInt32(k * 2); idx += [a, a + 1, a + 2, a + 1, a + 3, a + 2] }
            }
        }
        let lg = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.colors(col)],
                             elements: [AQGeometry.element(idx)])
        let lm = SCNMaterial(); lm.lightingModel = .physicallyBased; lm.diffuse.contents = AQColor.aq(1, 1, 1)
        lm.roughness.contents = NSNumber(value: 0.5); lm.isDoubleSided = true
        lg.materials = [lm]
        let ln = SCNNode(geometry: lg); ln.name = "mangrove.leaves"
        root.addChildNode(ln)
        return root
    }
}

extension AquariumLeafLitter {
    /// Round 4g: Moon Pool's moon: a soft cool disc with a wide halo seen through the top left of the tank, behind the
    /// water line (a shader gradient on a plane, no image), where the slanting moonlight comes from.
    static func moonGlow(in scene: AquariumScene) -> SCNNode {
        let t = scene.tank
        let plane = SCNPlane(width: 46, height: 46)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = whiteImage
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.fragment: """
        float2 q = _surface.diffuseTexcoord - float2(0.5, 0.5);
        float d = length(q) * 2.0;
        float disc = smoothstep(0.20, 0.17, d);
        float halo = pow(saturate(1.0 - d), 3.0) * 0.35;
        float3 c = float3(0.75, 0.85, 1.0) * disc * 0.9 + float3(0.35, 0.5, 0.9) * halo;
        _output.color = float4(c, 1.0);
        """]
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.name = "moon.glow"
        n.renderingOrder = 30
        // just inside the back glass near the surface (behind the back film it was hidden), additive like a glow
        n.simdPosition = SIMD3(-46, t.waterline - 12, -t.depth * t.apparentDepthScale + 1.5)
        return n
    }
}
