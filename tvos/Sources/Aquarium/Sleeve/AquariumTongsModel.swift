import Foundation
import SceneKit
import simd

/// How the tongs look (`AquariumSleeveTongs` moves them). Built in code: two slim flat arms of mid-green plastic
/// (1.4 cm wide so they hold up at the TV's 900p, 4.5 mm thick, rounded edges) and two small ribbed jaw pads. The
/// pads swivel on the arm tips so they lie flat on the board. Semi-matte plastic with a soft wet highlight and a rim
/// from the tank light along the silhouette (the net's look, so it reads against the dark water of Night Reef and
/// Cardinal Stream). Drawn twice like the net and the sleeve crossing the surface: a copy in the water (the water's
/// haze, apparent depth) clipped below the waterline and a copy in the air clipped above it, so the arms break at
/// the surface as a real stick does. Eight draw calls in all (two arms and two pads, two copies).
final class AquariumTongsModel {
    struct Arm { var e: SIMD3<Float>; var a: SIMD3<Float>; var q: simd_quatf }
    struct Pad { var c: SIMD3<Float>; var x: SIMD3<Float>; var y: SIMD3<Float>; var z: SIMD3<Float>; var q: simd_quatf }
    struct Layout { var arms: [Arm]; var pads: [Pad] }

    /// Where the parts are for one recorded step: the pads either side of the jaw point (their inner faces `open`
    /// apart), each arm from the top of its pad straight up to the shared pivot `reach` along the arms' direction.
    static func layout(_ f: AquariumSleeveTongs.Frame, reach: Float) -> Layout {
        let px = f.padQ.act(SIMD3(1, 0, 0)), py = f.padQ.act(SIMD3(0, 1, 0)), pz = f.padQ.act(SIMD3(0, 0, 1))
        let P = f.j + f.d * reach
        let pl = AquariumSleeveTongs.padLen, pt = AquariumSleeveTongs.padThick
        var arms: [Arm] = [], pads: [Pad] = []
        for s: Float in [1, -1] {
            let off = f.open / 2 + pt / 2
            let c = f.j + pz * (s * off) - py * (pl / 2 - 0.4)
            pads.append(Pad(c: c, x: px, y: py, z: pz, q: f.padQ))
            let e = c + py * (pl / 2)
            let a = simd_normalize(P - e)
            var z = pz * s - a * simd_dot(pz * s, a)
            z = simd_length(z) > 1e-3 ? simd_normalize(z) : simd_normalize(simd_cross(a, SIMD3(1, 0, 0)))
            let x = simd_cross(a, z)
            arms.append(Arm(e: e, a: a, q: simd_quatf(simd_float3x3(columns: (x, a, z)))))
        }
        return Layout(arms: arms, pads: pads)
    }

    private static func sources(_ pos: [Float], _ nrm: [Float], _ idx: [UInt32]) -> ([SCNGeometrySource], SCNGeometryElement) {
        func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
            let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / c, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: c * 4)
        }
        var uv: [Float] = []
        for k in 0..<(pos.count / 3) { uv += [pos[k * 3], pos[k * 3 + 1]] }
        return ([src(pos, .vertex, 3), src(nrm, .normal, 3), src(uv, .texcoord, 2)], SCNGeometryElement(indices: idx, primitiveType: .triangles))
    }

    /// The arm along +y: a rounded-rectangle section (width across x, thickness across z), narrower at the tip.
    static func armGeometry() -> ([SCNGeometrySource], SCNGeometryElement) {
        var pos: [Float] = [], nrm: [Float] = [], idx: [UInt32] = []
        let ys: [Float] = [-1.0, 0, 2, 4.5, 8, 30, 80, AquariumSleeveTongs.armLen - 1]
        let ht = AquariumSleeveTongs.armThick / 2
        let per = 4
        var ring = 0
        for y in ys {
            let u = max(0, min(1, (y + 1) / 9))
            let hw = AquariumSleeveTongs.armWidth / 2 * (0.68 + 0.32 * u * u * (3 - 2 * u))
            let rc = min(ht * 0.9, hw * 0.5)
            let cx = hw - rc, cz = ht - rc
            let centres: [(Float, Float)] = [(cx, cz), (-cx, cz), (-cx, -cz), (cx, -cz)]
            for q in 0..<4 {
                for k in 0...per {
                    let a = (Float(q) + Float(k) / Float(per)) * Float.pi / 2
                    let nx = cos(a), nz = sin(a)
                    pos += [centres[q].0 + rc * nx, y, centres[q].1 + rc * nz]
                    nrm += [nx, 0, nz]
                }
            }
            ring += 1
        }
        let n = 4 * (per + 1)
        for r in 0..<(ring - 1) {
            for k in 0..<n {
                let a = UInt32(r * n + k), b = UInt32(r * n + (k + 1) % n), c = UInt32((r + 1) * n + k), d = UInt32((r + 1) * n + (k + 1) % n)
                idx += [a, c, b, b, c, d]
            }
        }
        // the cap at the tip end
        let base = UInt32(pos.count / 3)
        pos += [0, ys[0], 0]; nrm += [0, -1, 0]
        let cap0 = UInt32(pos.count / 3)
        for k in 0..<n { pos += [pos[k * 3], pos[k * 3 + 1], pos[k * 3 + 2]]; nrm += [0, -1, 0] }
        for k in 0..<n { idx += [base, cap0 + UInt32(k), cap0 + UInt32((k + 1) % n)] }
        return sources(pos, nrm, idx)
    }

    /// The pad: a block (x along the edge, y along the arm, z across the board) with six ribs across both faces.
    static func padGeometry() -> ([SCNGeometrySource], SCNGeometryElement) {
        var pos: [Float] = [], nrm: [Float] = [], idx: [UInt32] = []
        func box(_ c: SIMD3<Float>, _ h: SIMD3<Float>) {
            let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
                (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
                (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)), (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
                (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)), (SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(1, 0, 0))]
            for (nn, u, v) in faces {
                let b = UInt32(pos.count / 3)
                for (su, sv) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
                    let p = c + nn * h + u * (su) * h + v * (sv) * h
                    pos += [p.x, p.y, p.z]; nrm += [nn.x, nn.y, nn.z]
                }
                idx += [b, b + 1, b + 2, b, b + 2, b + 3]
            }
        }
        let pw = AquariumSleeveTongs.padWidth, pl = AquariumSleeveTongs.padLen, pt = AquariumSleeveTongs.padThick
        box(.zero, SIMD3(pw / 2, pl / 2, pt / 2))
        for i in 0..<6 {
            box(SIMD3(0, -pl / 2 + 0.38 + Float(i) * 0.42, 0), SIMD3(pw * 0.45, 0.065, pt / 2 + 0.06))
        }
        return sources(pos, nrm, idx)
    }

    /// The net's rim from the tank light, stronger: the arms are thinner than the hoop and must read in the dark tanks.
    static let rim = """

    {
        float tg_r = pow(1.0 - abs(dot(normalize(_surface.normal), normalize(_surface.view))), 2.0);
        _surface.emission.rgb += tg_r * float3(0.06, 0.2, 0.08) + float3(0.003, 0.016, 0.005);
    }
    """

    let waterNode = SCNNode()
    let airNode = SCNNode()
    private var water: [SCNNode] = []     // arm, arm, pad, pad
    private var air: [SCNNode] = []
    private var shown = true

    init(scene: AquariumScene) {
        waterNode.name = "tongs.water"
        airNode.name = "tongs.air"
        // the arm: a flat strip with rounded edges, narrowing to the tip; its origin 1 cm up from its lower end (it
        // overlaps the pad's back). The pad: a small rounded block with ribs across both faces. Raw sources (an
        // SCNBox copy with chamfers drew nothing in this scene).
        let armGeo = AquariumTongsModel.armGeometry()
        let padGeo = AquariumTongsModel.padGeometry()

        func material(water: Bool, pad: Bool) -> SCNMaterial {
            if !water {
                // above the water no SceneKit light reaches it (the key and the bar light the water): lit as the
                // tank's other things in the air are, by the dim room, the tank glowing up from below and the bar's spill
                let m = scene.tankGlass.airLit(base: pad ? SIMD3(0.035, 0.2, 0.065) : SIMD3(0.1, 0.5, 0.16), metal: 0, rough: pad ? 0.6 : 0.4, direct: 0.6)
                var mods = m.shaderModifiers ?? [:]
                mods[.surface] = AquariumNet.clipSurface
                m.shaderModifiers = mods
                m.setValue(NSNumber(value: -1), forKey: "nt_clip")
                m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
                return m
            }
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            // mid-green moulded plastic (it must read against dark water), semi-matte, wet: a soft clear-coat highlight
            m.diffuse.contents = pad ? AQColor.aq(0.035, 0.2, 0.065) : AQColor.aq(0.1, 0.5, 0.16)
            m.roughness.contents = NSNumber(value: pad ? 0.62 : 0.46)
            m.metalness.contents = NSNumber(value: 0)
            m.clearCoat.contents = NSNumber(value: pad ? 0.08 : (water ? 0.55 : 0.7))
            m.clearCoatRoughness.contents = NSNumber(value: 0.16)
            let mods: [SCNShaderModifierEntryPoint: String] = [.surface: AquariumNet.clipSurface + AquariumTongsModel.rim]
            if water { scene.medium.apply(to: m, extra: mods) } else { m.shaderModifiers = mods }
            m.setValue(NSNumber(value: water ? 1 : -1), forKey: "nt_clip")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
            return m
        }
        for isWater in [true, false] {
            let armM = material(water: isWater, pad: false), padM = material(water: isWater, pad: true)
            var nodes: [SCNNode] = []
            for k in 0..<4 {
                let g = SCNGeometry(sources: (k < 2 ? armGeo : padGeo).0, elements: [(k < 2 ? armGeo : padGeo).1])
                g.materials = [k < 2 ? armM : padM]
                let n = SCNNode(geometry: g)
                n.name = (isWater ? "tongs." : "tongs.air.") + (k < 2 ? "arm" : "pad")
                n.castsShadow = isWater
                nodes.append(n)
                (isWater ? waterNode : airNode).addChildNode(n)
            }
            if isWater { water = nodes } else { air = nodes }
        }
        // out of the mirror passes above the water (as the net's and the sleeve's air copies)
        airNode.enumerateHierarchy { n, _ in n.categoryBitMask = 1 }
        park()
    }

    /// Between visits: shrunk to a speck inside the sand, so the pipelines stay compiled and nothing is seen.
    func park() {
        guard shown else { return }
        shown = false
        for n in water + air { n.simdPosition = SIMD3(0, 1.0, -30); n.simdScale = SIMD3(repeating: 0.01); n.simdOrientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)) }
    }

    func show(_ l: Layout) {
        shown = true
        for set in [water, air] {
            for k in 0..<2 {
                set[k].simdPosition = l.arms[k].e; set[k].simdOrientation = l.arms[k].q; set[k].simdScale = SIMD3(repeating: 1)
                set[k + 2].simdPosition = l.pads[k].c; set[k + 2].simdOrientation = l.pads[k].q; set[k + 2].simdScale = SIMD3(repeating: 1)
            }
        }
    }

    /// For `AquariumScene.registerWarmup`: both copies at full size.
    func warmupNodes() -> [SCNNode] {
        [waterNode, airNode].map { root in
            let c = root.clone()
            c.enumerateHierarchy { n, _ in n.simdScale = SIMD3(repeating: 1); n.simdPosition = .zero }
            return c
        }
    }
}
