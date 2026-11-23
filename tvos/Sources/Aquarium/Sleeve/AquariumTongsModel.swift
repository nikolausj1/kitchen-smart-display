import Foundation
import SceneKit
import simd

/// How the tongs look (`AquariumSleeveTongs` moves them). Built in code, round 2 (lead review: the first arms read as a
/// bright, striped, see-through green ribbon, one more leaf among the vallisneria): a manufactured tool. Two straight,
/// rigid arms of dark emerald moulded plastic (a cheap aquarium tool's green, not a plant's), 1.9 cm wide and 6 mm
/// thick, faceted: bevelled edges and a moulded ridge down the outer face that catches one hard highlight line; the
/// last 6 cm (the jaw section and the pads) pale grey, the pads ribbed, as on real plastic plant tongs. Fully opaque.
/// Under water lit like the album, by the key without its caustic gobo (no stripes) scaled to the tank's own key;
/// above it, like the tank's other things in the air. Drawn twice like the net and the sleeve crossing the surface: a
/// copy in the water (haze, apparent depth) clipped below the waterline and a copy in the air clipped above it, so the
/// arms break at the surface as a real stick does. Eight nodes (two arms of two materials, two pads, two copies). The
/// pivot and the handles stay above the frame (a 118 cm reach), so no rivet is ever drawn.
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
            // (round 4: the arms cross at the pivot as scissor blades do, side by side along the pivot's axis, so from the
            // front both read: the front arm on the cover and the rear one beside it; round 5: each jaw goes with its arm)
            var w = simd_cross(f.d, pz)
            w = simd_length(w) > 1e-3 ? simd_normalize(w) : px
            let wPad = px * (simd_dot(w, px) >= 0 ? 1 : -1)
            let c = f.j + pz * (s * off) - py * (pl / 2 - 0.4) + wPad * (s * 1.1)
            pads.append(Pad(c: c, x: px, y: py, z: pz, q: f.padQ))
            // (round 5: 1.1 cm each side of the middle, so a thin gap shows between the two 1.9 cm arms)
            let e = c + py * (pl / 2)
            let a = simd_normalize(P + w * (s * 1.1) - e)
            var z = pz * s - a * simd_dot(pz * s, a)
            z = simd_length(z) > 1e-3 ? simd_normalize(z) : simd_normalize(simd_cross(a, SIMD3(1, 0, 0)))
            let x = simd_cross(a, z)
            arms.append(Arm(e: e, a: a, q: simd_quatf(simd_float3x3(columns: (x, a, z)))))
        }
        return Layout(arms: arms, pads: pads)
    }

    private static func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
        let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
        return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / c, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: c * 4)
    }

    /// The arm along +y (x across its width, +z its outer face), flat-shaded facets so the bevels and the ridge read
    /// as hard edges. Two elements: the pale jaw section (y below 3 cm) and the emerald arm.
    static func armGeometry() -> ([SCNGeometrySource], [SCNGeometryElement]) {
        var pos: [Float] = [], nrm: [Float] = [], uv: [Float] = []
        var jaw: [UInt32] = [], arm: [UInt32] = []
        let ht = AquariumSleeveTongs.armThick / 2
        func section(_ hw: Float) -> [SIMD2<Float>] {
            let c: Float = 0.14, rw: Float = 0.24, rh: Float = 0.07
            return [SIMD2(hw, ht - c), SIMD2(hw - c, ht), SIMD2(rw, ht), SIMD2(0, ht + rh), SIMD2(-rw, ht), SIMD2(-hw + c, ht),
                    SIMD2(-hw, ht - c), SIMD2(-hw, -ht + c), SIMD2(-hw + c, -ht), SIMD2(hw - c, -ht), SIMD2(hw, -ht + c)]
        }
        func hw(_ y: Float) -> Float {
            let u = max(0, min(1, (y + 1) / 6))
            return AquariumSleeveTongs.armWidth / 2 * (0.78 + 0.22 * u * u * (3 - 2 * u))
        }
        let rings: [Float] = [-1.0, 1.0, 3.0, 3.0, 5.0, 9.0, 40, AquariumSleeveTongs.armLen - 1]
        for r in 0..<(rings.count - 1) {
            let y0 = rings[r], y1 = rings[r + 1]
            guard y1 > y0 else { continue }
            let s0 = section(hw(y0)), s1 = section(hw(y1))
            let n = s0.count
            for k in 0..<n {
                let a0 = s0[k], b0 = s0[(k + 1) % n], a1 = s1[k], b1 = s1[(k + 1) % n]
                let e = b0 - a0
                var nn = SIMD3<Float>(e.y, 0, -e.x)
                let mid = (a0 + b0) * 0.5
                if simd_dot(SIMD2(nn.x, nn.z), mid) < 0 { nn = -nn }
                nn = simd_normalize(nn)
                let base = UInt32(pos.count / 3)
                for (p, y) in [(a0, y0), (b0, y0), (a1, y1), (b1, y1)] {
                    pos += [p.x, y, p.y]; nrm += [nn.x, nn.y, nn.z]; uv += [p.x, y]
                }
                // winding so the face points along nn
                let pa = SIMD3<Float>(a0.x, y0, a0.y), pb = SIMD3<Float>(b0.x, y0, b0.y), pc = SIMD3<Float>(a1.x, y1, a1.y)
                let tri: [UInt32] = simd_dot(simd_cross(pb - pa, pc - pa), nn) > 0 ? [0, 1, 2, 1, 3, 2] : [0, 2, 1, 1, 2, 3]
                let idx = tri.map { $0 + base }
                if y1 <= 3.0 { jaw += idx } else { arm += idx }
            }
        }
        // the cap at the tip
        let s0 = section(hw(-1))
        let base = UInt32(pos.count / 3)
        pos += [0, -1, 0]; nrm += [0, -1, 0]; uv += [0, 0]
        for p in s0 { pos += [p.x, -1, p.y]; nrm += [0, -1, 0]; uv += [p.x, 0] }
        for k in 0..<s0.count {
            let a = base + 1 + UInt32(k), b = base + 1 + UInt32((k + 1) % s0.count)
            let pa = SIMD3<Float>(0, -1, 0), pb = SIMD3<Float>(s0[k].x, -1, s0[k].y), pc = SIMD3<Float>(s0[(k + 1) % s0.count].x, -1, s0[(k + 1) % s0.count].y)
            jaw += simd_cross(pb - pa, pc - pa).y < 0 ? [base, a, b] : [base, b, a]
        }
        return ([src(pos, .vertex, 3), src(nrm, .normal, 3), src(uv, .texcoord, 2)],
                [SCNGeometryElement(indices: jaw, primitiveType: .triangles), SCNGeometryElement(indices: arm, primitiveType: .triangles)])
    }

    /// The jaw pad: a long block (x along the edge, y along the arm, z across the board), ribbed across both faces.
    static func padGeometry() -> ([SCNGeometrySource], [SCNGeometryElement]) {
        var pos: [Float] = [], nrm: [Float] = [], uv: [Float] = [], idx: [UInt32] = []
        func box(_ c: SIMD3<Float>, _ h: SIMD3<Float>) {
            let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
                (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
                (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)), (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
                (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)), (SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(1, 0, 0))]
            for (nn, u, v) in faces {
                let b = UInt32(pos.count / 3)
                for (su, sv) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
                    let p = c + nn * h + u * su * h + v * sv * h
                    pos += [p.x, p.y, p.z]; nrm += [nn.x, nn.y, nn.z]; uv += [p.x, p.y]
                }
                idx += [b, b + 1, b + 2, b, b + 2, b + 3]
            }
        }
        let pw = AquariumSleeveTongs.padWidth, pl = AquariumSleeveTongs.padLen, pt = AquariumSleeveTongs.padThick
        box(.zero, SIMD3(pw / 2, pl / 2, pt / 2))
        // ribs across the jaw every 6 mm, both faces (the grip pattern of plastic plant tongs)
        let nr = Int((pl - 0.6) / 0.6)
        for i in 0...nr {
            box(SIMD3(0, -pl / 2 + 0.3 + Float(i) * 0.6, 0), SIMD3(pw * 0.44, 0.1, pt / 2 + 0.1))
        }
        return ([src(pos, .vertex, 3), src(nrm, .normal, 3), src(uv, .texcoord, 2)], [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    /// A rim from the tank light along the silhouette, faint: enough for the arm to read in the dark tanks.
    static let rim = """

    {
        float tg_r = pow(1.0 - abs(dot(normalize(_surface.normal), normalize(_surface.view))), 3.0);
        _surface.emission.rgb += tg_r * float3(0.05, 0.16, 0.10);
    }
    """

    static let emerald = SIMD3<Float>(0.02, 0.27, 0.11)
    static let paleGrey = SIMD3<Float>(0.50, 0.53, 0.51)

    let waterNode = SCNNode()
    let airNode = SCNNode()
    private var water: [SCNNode] = []     // arm, arm, pad, pad
    private var air: [SCNNode] = []
    private var shown = true
    private var waterMats: [SCNMaterial] = []
    private var lightShown = SIMD3<Float>(-1, -1, -1)
    private var armWaterMat: SCNMaterial?
    private var dimShown: Float = -1
    /// The arm's plastic as the tank's key dims (round 5, lead: in Night Reef the dark emerald arms vanished against the
    /// dark blue water and the pale jaws floated by themselves): a paler, brighter mid green that reflects more of the
    /// little light there is. Not emission: it is still lit only by the key and the environment.
    static let emeraldDim = SIMD3<Float>(0.10, 0.62, 0.30)

    init(scene: AquariumScene) {
        waterNode.name = "tongs.water"
        airNode.name = "tongs.air"
        // (raw sources: an SCNBox copy with chamfers drew nothing in this scene)
        let armGeo = AquariumTongsModel.armGeometry()
        let padGeo = AquariumTongsModel.padGeometry()

        func waterMaterial(_ base: SIMD3<Float>, rough: Float, coat: Float, coatRough: Float) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = AQColor.aq(Double(base.x), Double(base.y), Double(base.z))
            m.roughness.contents = NSNumber(value: rough)
            m.metalness.contents = NSNumber(value: 0)
            m.clearCoat.contents = NSNumber(value: coat)
            m.clearCoatRoughness.contents = NSNumber(value: coatRough)
            scene.medium.apply(to: m, extra: [.surface: AquariumNet.clipSurface + AquariumTongsModel.rim])
            m.setValue(NSNumber(value: 1), forKey: "nt_clip")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
            waterMats.append(m)
            return m
        }
        func airMaterial(_ base: SIMD3<Float>, rough: Float) -> SCNMaterial {
            // above the water no SceneKit light reaches it (the key and the bar light the water): lit as the tank's
            // other things in the air are, by the dim room, the tank glowing up from below and the bar's spill
            let m = scene.tankGlass.airLit(base: base, metal: 0, rough: rough, direct: 0.6)
            var mods = m.shaderModifiers ?? [:]
            mods[.surface] = AquariumNet.clipSurface
            m.shaderModifiers = mods
            m.setValue(NSNumber(value: -1), forKey: "nt_clip")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
            return m
        }
        for isWater in [true, false] {
            // moulded emerald with a wet, hard clear coat (the ridge's highlight line); the jaw section and the pads pale grey
            let armM = isWater ? waterMaterial(AquariumTongsModel.emerald, rough: 0.34, coat: 0.85, coatRough: 0.05) : airMaterial(AquariumTongsModel.emerald, rough: 0.3)
            if isWater { armWaterMat = armM }
            let jawM = isWater ? waterMaterial(AquariumTongsModel.paleGrey, rough: 0.5, coat: 0.3, coatRough: 0.2) : airMaterial(AquariumTongsModel.paleGrey, rough: 0.5)
            var nodes: [SCNNode] = []
            for k in 0..<4 {
                let src = k < 2 ? armGeo : padGeo
                let g = SCNGeometry(sources: src.0, elements: src.1)
                g.materials = k < 2 ? [jawM, armM] : [jawM]
                let n = SCNNode(geometry: g)
                n.name = (isWater ? "tongs." : "tongs.air.") + (k < 2 ? "arm" : "pad")
                n.castsShadow = isWater
                nodes.append(n)
                (isWater ? waterNode : airNode).addChildNode(n)
            }
            if isWater { water = nodes } else { air = nodes }
        }
        // out of the mirror passes above the water (as the net's and the sleeve's air copies); the water copy lit like
        // the album (the gobo-free key) and reflected
        airNode.enumerateHierarchy { n, _ in n.categoryBitMask = 1 }
        waterNode.enumerateHierarchy { n, _ in n.categoryBitMask = AquariumScene.sleeveCategory | AquariumScene.reflectedCategory }
        park()
    }

    /// Under water the tool is lit like the album: by the key without its caustic gobo (the sleeve category; the
    /// gobo laid straight stripes down the arms), scaled to the tank's own key (Night Reef's blue, a dim tank's level).
    func followLight(_ scene: AquariumScene) {
        let want = AquariumScene.sleeveCategory | AquariumScene.reflectedCategory
        if water.first?.categoryBitMask != want { waterNode.enumerateHierarchy { n, _ in n.categoryBitMask = want } }
        let lit = scene.lighting
        func rgb(_ c: Any?) -> SIMD3<Float> {
            var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
            #if os(macOS)
            (c as? AQColor)?.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            #else
            _ = (c as? AQColor)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            #endif
            return SIMD3(Float(r), Float(g), Float(b))
        }
        let k = rgb(lit.key.color) * Float(lit.key.intensity)
        let kc = rgb(lit.keyClean.color) * Float(max(1, lit.keyClean.intensity))
        var ratio = simd_clamp(k / simd_max(kc, SIMD3(repeating: 1e-3)), SIMD3(repeating: 0.02), SIMD3(repeating: 2.5))
        let lum = simd_dot(ratio, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        if lum < 0.6 { ratio *= 0.6 / max(1e-3, lum) }
        // (most of the tint out: under Night Reef's blue key the green plastic times the blue light came out black and
        // the arms read only by their rim; the tool keeps the key's level, a little of its hue)
        let l2 = simd_dot(ratio, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        ratio = simd_mix(SIMD3(repeating: l2), ratio, SIMD3(repeating: 0.35))
        // the plastic paler as the key dims (Bright Water and Cardinal Stream keep the dark emerald)
        let keyLevel = Float(lit.key.intensity) / 1500
        let dim = max(0, min(1, (1.0 - keyLevel) / 0.5))
        if abs(dim - dimShown) > 0.02, let am = armWaterMat {
            dimShown = dim
            let c = AquariumTongsModel.emerald + (AquariumTongsModel.emeraldDim - AquariumTongsModel.emerald) * dim
            am.diffuse.contents = AQColor.aq(Double(c.x), Double(c.y), Double(c.z))
            if ProcessInfo.processInfo.environment["AQ_TONGS_TRACE"] != nil {
                AquariumSleeveTongs.say(String(format: "  tongs look: key level %.2f, arm paleness %.2f", keyLevel, dim))
            }
        }
        guard simd_reduce_max(simd_abs(ratio - lightShown)) > 0.01 else { return }
        lightShown = ratio
        let c = AQColor.aq(Double(ratio.x), Double(ratio.y), Double(ratio.z))
        for m in waterMats { m.multiply.contents = c }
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
