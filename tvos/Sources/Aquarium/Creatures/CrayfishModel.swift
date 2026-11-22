import Foundation
import SceneKit
import simd

// The electric blue crayfish's body (Procambarus alleni), built procedurally as one skinned mesh.
//
// Model space ("rig cm"): the animal at 1.8x life (18 cm from rostrum tip to telson), nose +X, up +Y, its right
// side +Z, origin at the middle of the thorax on the line of the walking legs' hips. The component scales the
// skeleton node by (scale / 1.8). Proportions read off Procambarus photographs: carapace a little under half
// the length, a long rostrum, the six abdominal segments with their side plates, the tail fan of telson and
// two pairs of uropods, chelipeds about as long as the carapace with flattened, knobbly claws, four pairs of
// slender walking legs, antennae about body length, short forked antennules, stalked eyes, the third
// maxillipeds in front of the mouth.

struct CrayfishRig {
    struct Leg { var upper: Int; var lower: Int; var dactyl: Int; var hip: SIMD3<Float>; var lens: SIMD3<Float> }
    struct Claw { var merus: Int; var carpus: Int; var propodus: Int; var dactyl: Int; var hip: SIMD3<Float>
                  var lens: SIMD4<Float>; var dactylPivot: SIMD3<Float>   // merus, carpus, palm (to finger pivot), finger
                  /// The generated claw: one rigid arm from `hip` along `axis` to `tip` (the movable finger on `dactyl`).
                  var rigid = false; var axis = SIMD3<Float>(1, 0, 0); var tip = SIMD3<Float>.zero }
    var body = 0
    var abdomen = [Int]()          // six segments, then the telson
    var abdomenPivots = [SIMD3<Float>]()
    var telson = 0
    var uropods = [Int]()          // left, right
    var uropodPivots = [SIMD3<Float>]()
    var legs = [[Leg]]()           // [side 0 = left (-z), 1 = right (+z)][pair 0 front ... 3 back]
    var claws = [Claw]()           // left, right
    var antennae = [[Int]]()       // per side, base to tip
    var antennaRest = [[SIMD3<Float>]]()   // bind points (count = bones + 1)
    var antennules = [[Int]]()
    var antennuleBase = [SIMD3<Float>]()
    var maxillipeds = [Int]()
    var mxpPivots = [SIMD3<Float>]()
    /// Bind frames per bone (direction, bend normal), and pivots.
    var bind = [simd_float3x3]()
    var pivots = [SIMD3<Float>]()
    var triangles = 0
    /// Built on the generated shell (CreatureAsset), not the procedural one.
    var hybrid = false
    /// Body height above the feet line (rig cm) the controller keeps.
    var rideHeight: Float = 1.45
}

enum CrayfishModel {
    static let length: Float = 18      // rig cm (1.8x a 10 cm animal)

    // colours (linear-ish, the water medium tints them): electric blue, darker on the back, paler underneath,
    // pale joints, near-white claw tips
    static let blue = SIMD4<Float>(0.07, 0.30, 0.95, 1)
    static let deep = SIMD4<Float>(0.03, 0.12, 0.55, 1)
    static let pale = SIMD4<Float>(0.32, 0.58, 0.98, 1)
    static let joint = SIMD4<Float>(0.78, 0.62, 0.55, 1)   // round 4: the membranes at the joints, pale with an orange tinge

    static func build(medium: AquariumMedium, seed: UInt32) -> (node: SCNNode, skeleton: SCNNode, bones: [SCNNode], rig: CrayfishRig) {
        var m = CreatureMesh()
        var rig = CrayfishRig()
        let asset = ProcessInfo.processInfo.environment["AQ_CRAY_PROCEDURAL"] != nil ? nil : CreatureAsset.load("crayfish")
        var blue = Self.blue, deep = Self.deep, pale = Self.pale, joint = Self.joint
        var wf: Float = 1      // body width relative to the procedural one (legs move out with it)
        if let a = asset, let c = a.color("meanColor"), let dk = a.color("darkColor") {
            // the shell's own colour, held saturated (the mean pulls in the pale underside)
            blue = c * 0.4 + Self.blue * 0.6; blue.w = 1
            deep = dk * 0.5 + Self.deep * 0.5; deep.w = 1
            pale = blue + (SIMD4(1, 1, 1, 1) - blue) * 0.25; pale.w = 1
            joint = blue + (SIMD4(1, 1, 1, 1) - blue) * 0.5; joint.w = 1
            wf = min(1.6, max(1, (a.num("carapaceHalfWidth") ?? 1.78) / 1.78))
        }
        func addBone(_ name: String, _ pivot: SIMD3<Float>, _ d: SIMD3<Float>, _ n: SIMD3<Float> = SIMD3(0, 1, 0)) -> Int {
            let i = m.bone(name, pivot)
            rig.bind.append(creatureFrame(d, n)); rig.pivots.append(pivot)
            return i
        }
        func shade(from start: Int, _ f: (SIMD3<Float>, SIMD3<Float>, SIMD4<Float>) -> SIMD4<Float>) {
            for i in start..<m.pos.count { m.col[i] = f(m.pos[i], m.nrm[i], m.col[i]) }
        }
        // back darker, belly paler, a fine mottle
        func chitin(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ c: SIMD4<Float>) -> SIMD4<Float> {
            let up = n.y
            var k = c
            if up > 0 { k = k + (deep - k) * min(1, up * 0.75) } else { k = k + (pale - k) * min(1, -up * 0.8) }
            let mott = AQNoise3.fbm(p * 1.6, octaves: 3, seed: seed) - 0.5
            k = k * (1 + mott * 0.5)
            let speck = AQNoise3.value(p * 13, seed: seed &+ 9)
            if speck > 0.86 { k = k * 0.62 }
            return SIMD4(k.x, k.y, k.z, 1)
        }

        rig.body = addBone("body", .zero, SIMD3(1, 0, 0))
        var start = 0
        if let a = asset {
            // ---- the generated shell: carapace and head, the abdomen in six bands, the tail fan, the claws
            rig.hybrid = true
            let fronts: [Float] = { var f: [Float] = [-0.25]; for L in [Float(1.3), 1.38, 1.38, 1.32, 1.22, 1.15] { f.append(f.last! - L) }; return f }()
            // each band's hinge at its own top front, from the mesh
            var tops = [Float](repeating: -9, count: 8)
            for i in a.pos.indices { let l = Int(a.lab[i].x); if l >= 1 && l <= 7 { tops[l] = max(tops[l], a.pos[i].y) } }
            for k in 0..<7 {
                let px = k < 6 ? fronts[k] : fronts[6] + 0.1
                let py = (tops[k + 1] > -9 ? tops[k + 1] : 0.5) - 0.15
                let b = addBone(k < 6 ? "abd\(k)" : "telson", SIMD3(px, py, 0), SIMD3(-1, 0, 0))
                rig.abdomen.append(b); rig.abdomenPivots.append(SIMD3(px, py, 0))
                if k == 6 { rig.telson = b }
            }
            let tp = rig.abdomenPivots[6]
            for (si, sg) in [Float(-1), 1].enumerated() {
                let up = tp + SIMD3(0, -0.2, 0.5 * sg)
                rig.uropods.append(addBone(si == 0 ? "uroL" : "uroR", up, simd_normalize(SIMD3(-1, 0, 0.35 * sg))))
                rig.uropodPivots.append(up)
            }
            let claws = a.rig["claws"] as? [Any] ?? []
            for (si, sg) in [Float(-1), 1].enumerated() {
                let cj = si < claws.count ? claws[si] as? [String: Any] : nil
                let base = a.vec(cj?["base"]) ?? SIMD3(4.4, -0.45, 1.05 * sg)
                let axis = simd_normalize(a.vec(cj?["axis"]) ?? SIMD3(1, 0, 0))
                let fp = a.vec(cj?["fingerPivot"]) ?? base + axis * 6
                let tip = a.vec(cj?["tip"]) ?? base + axis * 9
                let L = Float((cj?["length"] as? Double) ?? 9)
                let bm = addBone(si == 0 ? "merusL" : "merusR", base, axis)
                let bd = addBone(si == 0 ? "dactL" : "dactR", fp, axis)
                rig.claws.append(.init(merus: bm, carpus: bm, propodus: bm, dactyl: bd, hip: base, lens: SIMD4(L * 0.35, L * 0.15, L * 0.2, L * 0.3),
                                       dactylPivot: fp, rigid: true, axis: axis, tip: tip))
            }
            let map: [Int] = [rig.body] + Array(rig.abdomen.prefix(7)) + rig.uropods + [rig.claws[0].merus, rig.claws[0].dactyl, rig.claws[1].merus, rig.claws[1].dactyl]
            m.addImported(a) { $0 < map.count ? map[$0] : rig.body }
            // the generated body sits lower than the procedural one: ride a little higher on the legs
            rig.rideHeight = max(1.45, -(a.num("bodyBottom") ?? -0.9) + 0.55)
            m.toSecond = true
            // round 4: stalked black eyes either side of the rostrum's base (the generated head has none that read):
            // a short pale stalk and a glossy black eye with the wet film's highlight
            do {
                var frontX: Float = -99
                for i in a.pos.indices where a.lab[i].x == 0 { frontX = max(frontX, a.pos[i].x) }
                var topY: Float = -99
                for i in a.pos.indices where a.lab[i].x == 0 && a.pos[i].x > frontX - 1.6 && abs(a.pos[i].z) < 1.0 { topY = max(topY, a.pos[i].y) }
                if frontX > -90 && topY > -90 {
                    for s: Float in [-1, 1] {
                        let b0 = SIMD3<Float>(frontX - 1.35, topY - 0.65, 0.3 * s)
                        let b1 = SIMD3<Float>(frontX - 1.0, topY - 0.5, 0.58 * s)
                        let b2 = SIMD3<Float>(frontX - 0.8, topY - 0.46, 0.72 * s)
                        m.limb([b0, b1, b2], radii: [SIMD2(0.13, 0.13), SIMD2(0.16, 0.16), SIMD2(0.18, 0.18)], up: SIMD3(0, 1, 0),
                               color: { _ in pale }, bones: { _ in (rig.body, rig.body, 0) }, sides: 8)
                        m.limb([b2 - SIMD3(0.05, 0, 0.02 * s), b2 + SIMD3(0.12, 0.02, 0.1 * s), b2 + SIMD3(0.3, 0.02, 0.17 * s), b2 + SIMD3(0.4, 0.02, 0.19 * s)],
                               radii: [SIMD2(0.17, 0.17), SIMD2(0.23, 0.23), SIMD2(0.19, 0.19), SIMD2(0.05, 0.05)], up: SIMD3(0, 1, 0),
                               color: { _ in SIMD4(0.012, 0.015, 0.02, 1) }, bones: { _ in (rig.body, rig.body, 0) }, sides: 10)
                    }
                }
            }
        } else {
        // ---- body (carapace with rostrum)
        let cara: [(x: Float, w: Float, h: Float, cy: Float)] = [
            (-0.45, 1.28, 0.98, 0.15), (-0.25, 1.5, 1.2, 0.22), (0.1, 1.62, 1.33, 0.27), (0.6, 1.72, 1.42, 0.32), (1.6, 1.78, 1.48, 0.36), (2.6, 1.70, 1.42, 0.35),
            (3.15, 1.56, 1.32, 0.33), (3.4, 1.60, 1.36, 0.34), (4.3, 1.42, 1.22, 0.30), (5.2, 1.18, 1.02, 0.28),
            (6.0, 0.86, 0.78, 0.32), (6.7, 0.48, 0.42, 0.42), (7.4, 0.24, 0.22, 0.52), (8.0, 0.12, 0.11, 0.58), (8.5, 0.03, 0.03, 0.62)]
        start = m.pos.count
        m.tube(cara.map { s in CreatureMesh.Ring(c: SIMD3(s.x, s.cy, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: s.w, ru: s.h,
                                                  color: blue, b0: rig.body, b1: rig.body, flatBelow: 0.55) }, sides: 22, capStart: false, seed: seed)
        shade(from: start, chitin)
        // eyes on short stalks, either side of the rostrum's base
        for s: Float in [-1, 1] {
            start = m.pos.count
            m.limb([SIMD3(6.3, 0.55, 0.32 * s), SIMD3(6.75, 0.62, 0.62 * s), SIMD3(7.05, 0.64, 0.74 * s)],
                   radii: [SIMD2(0.16, 0.16), SIMD2(0.22, 0.22), SIMD2(0.26, 0.26)], up: SIMD3(0, 1, 0),
                   color: { _ in pale }, bones: { _ in (rig.body, rig.body, 0) }, sides: 8)
            let e0 = m.pos.count
            m.limb([SIMD3(6.95, 0.64, 0.70 * s), SIMD3(7.15, 0.66, 0.80 * s), SIMD3(7.38, 0.66, 0.86 * s), SIMD3(7.5, 0.66, 0.88 * s)],
                   radii: [SIMD2(0.24, 0.24), SIMD2(0.32, 0.32), SIMD2(0.26, 0.26), SIMD2(0.08, 0.08)], up: SIMD3(0, 1, 0),
                   color: { _ in SIMD4(0.015, 0.02, 0.03, 1) }, bones: { _ in (rig.body, rig.body, 0) }, sides: 10)
            _ = e0
        }

        // ---- abdomen: six segments hinged at the top front, each overlapping under the one before
        let segL: [Float] = [1.3, 1.38, 1.38, 1.32, 1.22, 1.15]
        var x0: Float = -0.25
        var w: Float = 1.42, h: Float = 1.08, cy: Float = 0.12
        var prevBone = rig.body
        for (k, L) in segL.enumerated() {
            let pivot = SIMD3<Float>(x0, cy + h * 0.55, 0)
            let b = addBone("abd\(k)", pivot, SIMD3(-1, 0, 0))
            rig.abdomen.append(b); rig.abdomenPivots.append(pivot)
            let w1 = w * 0.93, h1 = h * 0.9, cy1 = cy - 0.07
            start = m.pos.count
            // the first segment reaches up under the carapace's rim and fills it, so its end never shows
            let front: Float = k == 0 ? 1.12 : 0.9, frontUp: Float = k == 0 ? 0.1 : 0, reach: Float = k == 0 ? 0.75 : 0.38
            let rings: [CreatureMesh.Ring] = [
                .init(c: SIMD3(x0 + reach, cy - 0.02 + frontUp, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: w * front * 0.97, ru: h * front, color: blue, b0: b, b1: b, flatBelow: 0.75),
                .init(c: SIMD3(x0 + 0.38, cy - 0.02 + frontUp * 0.6, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: w * max(0.9, front * 0.95), ru: h * max(0.86, front * 0.95), color: blue, b0: b, b1: b, flatBelow: 0.75),
                .init(c: SIMD3(x0 + 0.05, cy, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: w * 1.0, ru: h * 1.0, color: blue, b0: b, b1: b, flatBelow: 0.7),
                .init(c: SIMD3(x0 - L * 0.45, cy - 0.02, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: (w + w1) * 0.52, ru: (h + h1) * 0.53, color: blue, b0: b, b1: b, flatBelow: 0.7),
                .init(c: SIMD3(x0 - L, cy1, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: w1, ru: h1, color: deep, b0: b, b1: b, flatBelow: 0.7),
                .init(c: SIMD3(x0 - L - 0.02, cy1 - 0.02, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: w1 * 0.9, ru: h1 * 0.86, color: deep, b0: b, b1: b, flatBelow: 0.7)]
            m.tube(rings, sides: 18, capStart: false, seed: seed &+ UInt32(k))
            shade(from: start, chitin)
            // side plates (pleura), hanging down at each side
            for s: Float in [-1, 1] {
                start = m.pos.count
                let px = x0 - L * 0.45
                m.limb([SIMD3(px, cy - h * 0.2, (w * 0.86) * s), SIMD3(px - 0.05, cy - h * 0.6, (w * 0.92) * s), SIMD3(px - 0.1, cy - h * 0.86, (w * 0.88) * s), SIMD3(px - 0.12, cy - h * 0.96, (w * 0.8) * s)],
                       radii: [SIMD2(L * 0.62, 0.12), SIMD2(L * 0.6, 0.1), SIMD2(L * 0.48, 0.07), SIMD2(L * 0.2, 0.04)], up: SIMD3(0, 0, s),
                       color: { _ in blue }, bones: { _ in (b, b, 0) }, sides: 8)
                shade(from: start, chitin)
            }
            prevBone = b
            x0 -= L; w = w1; h = h1; cy = cy1
        }
        _ = prevBone
        // tail fan: telson in the middle, a pair of uropods (each two blades) at each side
        let tp = SIMD3<Float>(x0 + 0.1, cy + 0.1, 0)
        rig.telson = addBone("telson", tp, SIMD3(-1, 0, 0))
        rig.abdomen.append(rig.telson); rig.abdomenPivots.append(tp)
        start = m.pos.count
        m.limb([SIMD3(x0 + 0.2, cy, 0), SIMD3(x0 - 0.5, cy - 0.04, 0), SIMD3(x0 - 1.3, cy - 0.1, 0), SIMD3(x0 - 2.05, cy - 0.14, 0), SIMD3(x0 - 2.2, cy - 0.14, 0)],
               radii: [SIMD2(0.9, 0.62), SIMD2(0.75, 0.3), SIMD2(0.72, 0.1), SIMD2(0.62, 0.06), SIMD2(0.2, 0.03)], up: SIMD3(0, 1, 0),
               color: { i in i >= 3 ? joint : blue }, bones: { _ in (rig.telson, rig.telson, 0) }, sides: 12)
        shade(from: start, chitin)
        for (si, s) in [Float(-1), 1].enumerated() {
            let up = SIMD3<Float>(x0 + 0.05, cy - 0.05, 0.45 * s)
            let b = addBone(si == 0 ? "uroL" : "uroR", up, simd_normalize(SIMD3(-1, 0, 0.35 * s)))
            rig.uropods.append(b); rig.uropodPivots.append(up)
            for (j, spread) in [Float(0.22), 0.6].enumerated() {
                start = m.pos.count
                let d = simd_normalize(SIMD3<Float>(-1, -0.02, spread * s))
                let base = up + SIMD3(0, 0, 0.2 * s * Float(j))
                m.limb([base, base + d * 0.6, base + d * 1.4, base + d * 2.0, base + d * 2.15],
                       radii: [SIMD2(0.3, 0.12), SIMD2(0.55, 0.08), SIMD2(0.68, 0.06), SIMD2(0.52, 0.04), SIMD2(0.16, 0.02)], up: SIMD3(0, 1, 0),
                       color: { i in i >= 3 ? joint : blue }, bones: { _ in (b, b, 0) }, sides: 10)
                shade(from: start, chitin)
            }
        }

        // ---- chelipeds
        for (si, s) in [Float(-1), 1].enumerated() {
            let hip = SIMD3<Float>(4.4, -0.45, 1.05 * s)
            let lens = SIMD4<Float>(3.3, 1.5, 2.3, 2.6)
            let elbow = hip + SIMD3(lens.x, 0, 0), wrist = elbow + SIMD3(lens.y, 0, 0), knuckle = wrist + SIMD3(lens.z, 0, 0)
            let fingerPivot = knuckle + SIMD3(0, 0, 0.42 * s)
            let bm = addBone(si == 0 ? "merusL" : "merusR", hip, SIMD3(1, 0, 0))
            let bc = addBone(si == 0 ? "carpusL" : "carpusR", elbow, SIMD3(1, 0, 0))
            let bp = addBone(si == 0 ? "propL" : "propR", wrist, SIMD3(1, 0, 0))
            let bd = addBone(si == 0 ? "dactL" : "dactR", fingerPivot, SIMD3(1, 0, 0))
            rig.claws.append(.init(merus: bm, carpus: bc, propodus: bp, dactyl: bd, hip: hip, lens: lens, dactylPivot: fingerPivot))
            start = m.pos.count
            // ischium + merus: thin at the hip, swelling, a pale joint at the elbow
            m.limb([hip, hip + SIMD3(0.8, 0, 0), hip + SIMD3(2.0, 0, 0), elbow - SIMD3(0.25, 0, 0), elbow + SIMD3(0.1, 0, 0)],
                   radii: [SIMD2(0.3, 0.3), SIMD2(0.36, 0.38), SIMD2(0.44, 0.48), SIMD2(0.42, 0.44), SIMD2(0.3, 0.3)], up: SIMD3(0, 1, 0),
                   color: { i in i == 4 ? joint : blue }, bones: { _ in (bm, bm, 0) }, sides: 10, bumps: 0.03, seed: seed &+ 21)
            m.limb([elbow - SIMD3(0.05, 0, 0), elbow + SIMD3(0.5, 0, 0), wrist - SIMD3(0.2, 0, 0), wrist + SIMD3(0.12, 0, 0)],
                   radii: [SIMD2(0.32, 0.32), SIMD2(0.5, 0.46), SIMD2(0.5, 0.44), SIMD2(0.34, 0.3)], up: SIMD3(0, 1, 0),
                   color: { i in i == 3 ? joint : blue }, bones: { _ in (bc, bc, 0) }, sides: 10, bumps: 0.05, seed: seed &+ 22)
            // the palm (flattened, knobbly) running into the fixed finger on the inner side
            let inner = -s
            m.limb([wrist - SIMD3(0.05, 0, 0), wrist + SIMD3(0.5, 0, 0), wrist + SIMD3(1.4, 0, 0.05 * s), knuckle + SIMD3(0, 0, 0.1 * s),
                    knuckle + SIMD3(0.7, 0, 0.12 * inner), knuckle + SIMD3(1.6, -0.02, 0.18 * inner), knuckle + SIMD3(2.3, -0.04, 0.12 * inner), knuckle + SIMD3(2.55, -0.04, 0.06 * inner)],
                   radii: [SIMD2(0.36, 0.32), SIMD2(0.72, 0.42), SIMD2(0.86, 0.46), SIMD2(0.78, 0.40), SIMD2(0.36, 0.26), SIMD2(0.24, 0.18), SIMD2(0.12, 0.1), SIMD2(0.03, 0.03)],
                   up: SIMD3(0, 1, 0), color: { i in i >= 6 ? SIMD4(0.85, 0.9, 1.0, 1) : (i >= 5 ? joint : blue) }, bones: { _ in (bp, bp, 0) },
                   sides: 12, bumps: 0.07, seed: seed &+ 23)
            // the movable finger (outer side)
            m.limb([fingerPivot - SIMD3(0.1, 0, 0), fingerPivot + SIMD3(0.6, 0, 0.12 * s), fingerPivot + SIMD3(1.5, 0, 0.12 * s),
                    fingerPivot + SIMD3(2.3, -0.02, -0.08 * s), fingerPivot + SIMD3(2.6, -0.03, -0.2 * s)],
                   radii: [SIMD2(0.3, 0.28), SIMD2(0.3, 0.26), SIMD2(0.22, 0.18), SIMD2(0.11, 0.09), SIMD2(0.03, 0.03)], up: SIMD3(0, 1, 0),
                   color: { i in i >= 3 ? SIMD4(0.85, 0.9, 1.0, 1) : blue }, bones: { _ in (bd, bd, 0) }, sides: 10, bumps: 0.05, seed: seed &+ 24)
            shade(from: start, chitin)
        }
        }   // procedural body

        // ---- walking legs: four pairs, front to back
        let hipX: [Float] = [3.45, 2.35, 1.25, 0.2]
        let legLens: [SIMD3<Float>] = [SIMD3(2.5, 2.4, 0.75), SIMD3(2.8, 2.6, 0.8), SIMD3(3.0, 2.7, 0.85), SIMD3(2.9, 2.6, 0.85)]
        rig.legs = [[], []]
        for (si, s) in [Float(-1), 1].enumerated() {
            for i in 0..<4 {
                let hip = SIMD3<Float>(hipX[i], rig.hybrid ? -0.55 : -0.72, 0.92 * s * wf)
                // critters2 (2026-11-21): the hybrid's legs were 1.15x long, splayed far out with the knees arched high:
                // head-on it read as a spider. Shorter (0.9x), so they fold under and beside the carapace like a crayfish's
                let L = legLens[i] * (rig.hybrid ? 0.9 : 1)
                let lt: Float = rig.hybrid ? 1.25 : 1
                let out = SIMD3<Float>(0, 0, s)
                let knee = hip + out * L.x, ankle = knee + out * L.y, tip = ankle + out * L.z
                let tag = (si == 0 ? "L" : "R") + "\(i)"
                let bu = addBone("legU" + tag, hip, out), bl = addBone("legL" + tag, knee, out), bd = addBone("legD" + tag, ankle, out)
                rig.legs[si].append(.init(upper: bu, lower: bl, dactyl: bd, hip: hip, lens: L))
                start = m.pos.count
                m.limb([hip, hip + out * 0.5, hip + out * (L.x * 0.55), knee - out * 0.12, knee + out * 0.06],
                       radii: [SIMD2(0.26, 0.3), SIMD2(0.24, 0.28), SIMD2(0.21, 0.26), SIMD2(0.18, 0.2), SIMD2(0.14, 0.15)].map { $0 * lt }, up: SIMD3(0, 1, 0),
                       color: { k in k >= 3 ? joint : blue }, bones: { _ in (bu, bu, 0) }, sides: 7)
                m.limb([knee - out * 0.04, knee + out * 0.4, knee + out * (L.y * 0.5), ankle - out * 0.1, ankle + out * 0.05],
                       radii: [SIMD2(0.15, 0.16), SIMD2(0.17, 0.18), SIMD2(0.15, 0.15), SIMD2(0.12, 0.12), SIMD2(0.1, 0.1)].map { $0 * lt }, up: SIMD3(0, 1, 0),
                       color: { k in k >= 4 ? joint : blue }, bones: { _ in (bl, bl, 0) }, sides: 6)
                m.limb([ankle - out * 0.04, ankle + out * (L.z * 0.5), tip],
                       radii: [SIMD2(0.1, 0.1), SIMD2(0.07, 0.07), SIMD2(0.02, 0.02)].map { $0 * lt }, up: SIMD3(0, 1, 0),
                       color: { _ in joint }, bones: { _ in (bd, bd, 0) }, sides: 5)
                shade(from: start, chitin)
            }
        }

        // ---- antennae: a stout three-part peduncle, then the long whip
        let nA = 16
        for (si, s) in [Float(-1), 1].enumerated() {
            let base = SIMD3<Float>(6.2, 0.15, 0.62 * s)
            let dir = simd_normalize(SIMD3<Float>(1, 0.06, 0.16 * s))
            var pts = [base]
            var segLen = [Float]()
            for k in 0..<nA { let l: Float = k < 3 ? 0.65 : 1.05; segLen.append(l); pts.append(pts.last! + dir * l) }
            var bones = [Int]()
            for k in 0..<nA { bones.append(addBone("ant\(si)_\(k)", pts[k], dir)) }
            rig.antennae.append(bones); rig.antennaRest.append(pts)
            start = m.pos.count
            // rings: three per segment, weights blended across each joint
            var path = [SIMD3<Float>](), radii = [SIMD2<Float>](), binds = [(Int, Int, Float)]()
            let total = segLen.reduce(0, +)
            var acc: Float = 0
            for k in 0..<nA {
                for j in 0..<3 {
                    let f = Float(j) / 3
                    let p = pts[k] + (pts[k + 1] - pts[k]) * f
                    let along = acc + segLen[k] * f
                    let r = k < 3 ? 0.24 - Float(k) * 0.035 : max(0.025, 0.12 * pow(1 - along / total, 1.1) + 0.02)
                    path.append(p); radii.append(SIMD2(r, r))
                    // blend into the previous bone at the first ring of each segment
                    binds.append(j == 0 && k > 0 ? (bones[k - 1], bones[k], 0.5) : (bones[k], bones[k], 0))
                }
                acc += segLen[k]
            }
            path.append(pts[nA]); radii.append(SIMD2(0.02, 0.02)); binds.append((bones[nA - 1], bones[nA - 1], 0))
            m.limb(path, radii: radii, up: SIMD3(0, 1, 0),
                   color: { i in i < 9 ? (i % 3 == 0 ? joint : blue) : (i % 2 == 0 ? pale : blue) }, bones: { binds[$0] }, sides: 6)
            shade(from: start, chitin)
        }
        // ---- antennules: short peduncle and two short whips
        for (si, s) in [Float(-1), 1].enumerated() {
            let base = SIMD3<Float>(6.8, 0.42, 0.24 * s)
            let b0 = addBone("anl\(si)_0", base, SIMD3(1, 0.2, 0.1 * s))
            let mid = base + simd_normalize(SIMD3<Float>(1, 0.2, 0.1 * s)) * 1.3
            let b1 = addBone("anl\(si)_1", mid, SIMD3(1, 0.35, 0.12 * s))
            rig.antennules.append([b0, b1]); rig.antennuleBase.append(base)
            start = m.pos.count
            m.limb([base, mid], radii: [SIMD2(0.13, 0.13), SIMD2(0.09, 0.09)], up: SIMD3(0, 1, 0), color: { _ in blue },
                   bones: { _ in (b0, b0, 0) }, sides: 6)
            for fork: Float in [-1, 1] {
                let d = simd_normalize(SIMD3<Float>(1, 0.35 + 0.18 * fork, 0.12 * s + 0.1 * fork * s))
                m.limb([mid, mid + d * 0.9, mid + d * 1.8], radii: [SIMD2(0.07, 0.07), SIMD2(0.05, 0.05), SIMD2(0.015, 0.015)], up: SIMD3(0, 1, 0),
                       color: { _ in pale }, bones: { _ in (b1, b1, 0) }, sides: 5)
            }
            shade(from: start, chitin)
        }
        // ---- third maxillipeds: the pair of hairy mouth limbs in front of the mouth, always busy
        for (si, s) in [Float(-1), 1].enumerated() {
            let p = SIMD3<Float>(5.6, -0.55, 0.22 * s)
            let d = simd_normalize(SIMD3<Float>(1, -0.35, 0.08 * s))
            let b = addBone("mxp\(si)", p, d)
            rig.maxillipeds.append(b); rig.mxpPivots.append(p)
            start = m.pos.count
            m.limb([p, p + d * 0.7, p + d * 1.4, p + d * 1.7], radii: [SIMD2(0.12, 0.1), SIMD2(0.11, 0.09), SIMD2(0.08, 0.07), SIMD2(0.03, 0.03)],
                   up: SIMD3(0, 1, 0), color: { _ in pale }, bones: { _ in (b, b, 0) }, sides: 6)
            shade(from: start, chitin)
        }

        rig.triangles = m.triangleCount
        let mat = material(medium: medium, seed: seed)
        let built: (node: SCNNode, skeleton: SCNNode, bones: [SCNNode])
        if let a = asset {
            built = m.build(material: shellMaterial(a, medium: medium, seed: seed), second: mat, name: "crayfish")
        } else {
            built = m.build(material: mat, name: "crayfish")
        }
        return (built.node, built.skeleton, built.bones, rig)
    }

    /// The generated shell: its baked albedo, a fine pitted relief, hard and wet.
    static func shellMaterial(_ a: CreatureAsset, medium: AquariumMedium, seed: UInt32) -> SCNMaterial {
        let m = material(medium: medium, seed: seed)
        m.diffuse.contents = a.albedo
        m.diffuse.contentsTransform = SCNMatrix4Identity
        m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
        m.normal.contentsTransform = SCNMatrix4MakeScale(6, 6, 1)
        // round 4: wet chitin, not plastic: a rougher base with the fine pitting showing, a thin sharp wet film
        m.normal.intensity = 0.55
        // (critters2 round 2: reviewer, "a uniform plastic blue with no shell gloss": a stronger, sharper wet film so the
        // carapace and the claws catch the light bar in highlights)
        m.roughness.contents = NSNumber(value: 0.46)
        m.clearCoat.contents = NSNumber(value: 0.65)
        m.clearCoatRoughness.contents = NSNumber(value: 0.08)
        return m
    }

    /// Wet chitin: vertex colour times a fine grain, glossy with a clear coat; a little light comes through the
    /// thin parts (the legs, the antennae) from behind.
    static func material(medium: AquariumMedium, seed: UInt32) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        let n = 256
        var albedo = [UInt8](repeating: 255, count: n * n * 4)
        var normal = [UInt8](repeating: 255, count: n * n * 4)
        var hgt = [Float](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n {
            let u = Float(x) / Float(n), v = Float(y) / Float(n)
            let a = AQNoise.fbm(u * 16, v * 16, octaves: 4, seed: seed &+ 3, period: 16)
            let pits = AQNoise.value(u * 64, v * 64, seed: seed &+ 5, period: 64)
            hgt[y * n + x] = a * 0.7 + (pits > 0.78 ? -0.5 : 0)
            let g = UInt8(max(0, min(255, (0.86 + (a - 0.5) * 0.3 - (pits > 0.82 ? 0.25 : 0)) * 255)))
            let o = (y * n + x) * 4
            albedo[o] = g; albedo[o + 1] = g; albedo[o + 2] = g
        } }
        for y in 0..<n { for x in 0..<n {
            let hx = hgt[y * n + (x + 1) % n] - hgt[y * n + (x + n - 1) % n]
            let hy = hgt[((y + 1) % n) * n + x] - hgt[((y + n - 1) % n) * n + x]
            let v = simd_normalize(SIMD3<Float>(-hx * 1.2, -hy * 1.2, 1))
            let o = (y * n + x) * 4
            normal[o] = UInt8((v.x * 0.5 + 0.5) * 255); normal[o + 1] = UInt8((v.y * 0.5 + 0.5) * 255); normal[o + 2] = UInt8((v.z * 0.5 + 0.5) * 255)
        } }
        m.diffuse.contents = AQBitmap.image(width: n, height: n, rgba: albedo)
        m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat; m.diffuse.mipFilter = .linear
        m.diffuse.contentsTransform = SCNMatrix4MakeScale(0.35, 1, 1)
        m.normal.contents = AQBitmap.image(width: n, height: n, rgba: normal)
        m.normal.wrapS = .repeat; m.normal.wrapT = .repeat; m.normal.intensity = 0.6
        m.normal.contentsTransform = SCNMatrix4MakeScale(0.35, 1, 1)
        m.roughness.contents = NSNumber(value: 0.46)
        m.metalness.contents = NSNumber(value: 0.0)
        m.clearCoat.contents = NSNumber(value: 0.32)
        m.clearCoatRoughness.contents = NSNumber(value: 0.3)
        medium.apply(to: m)
        return m
    }
}
