import Foundation
import SceneKit
import simd

/// Zoanthids (round 3, experimental, off by default: `AquariumReef.zoanthidsEnabled`): a colony of 25 to 55 button
/// polyps packed on a rock face, each a short column with a concave oral disc in two colours and a fringe of short
/// flat tentacles. A disturbance close by shuts them into nubs within a second; they reopen slowly (about half a
/// minute), each polyp at its own pace. One node, one draw call per colony; the deformation is in
/// `AQReefShaders.geometry` (kind 4).
///
/// Attributes: uv0 = (glow, role) with role 0 column, 1 disc, 2 tentacle; texcoord1 = (h up the polyp, polyp
/// phase); texcoord2 = polyp base x, z; texcoord3 = (polyp height, base y). `aq_toward` carries the colony axis
/// (local) for the kind 4 branch.
extension AquariumReef {
    struct ZoaPalette { var column: SIMD3<Float>, face: SIMD3<Float>, ring: SIMD3<Float>, mouth: SIMD3<Float>, tent: SIMD3<Float> }
    static let zoaPalettes: [ZoaPalette] = [
        // "rasta": olive skirt, green face, orange mouth, yellow tentacles
        ZoaPalette(column: SIMD3(0.10, 0.09, 0.05), face: SIMD3(0.14, 0.24, 0.07), ring: SIMD3(0.36, 0.17, 0.05),
                   mouth: SIMD3(0.50, 0.22, 0.05), tent: SIMD3(0.30, 0.30, 0.08)),
        // brown skirt, teal face, pink mouth, green tentacles
        ZoaPalette(column: SIMD3(0.09, 0.06, 0.045), face: SIMD3(0.07, 0.17, 0.15), ring: SIMD3(0.26, 0.09, 0.14),
                   mouth: SIMD3(0.45, 0.16, 0.22), tent: SIMD3(0.14, 0.24, 0.08))
    ]

    func addZoanthids(at p: SIMD3<Float>, normal n: SIMD3<Float>, medium: AquariumMedium) {
        guard let sc = scape else { return }
        var m = AQMesh(); m.withSway = true
        let pal = AquariumReef.zoaPalettes[Int(rng.next() % UInt64(AquariumReef.zoaPalettes.count))]
        let axis = simd_normalize(n * 0.7 + SIMD3(0, 0.3, 0.1))
        let t1 = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0))), t2 = simd_cross(n, t1)
        let count = Int(rng.range(25, 55) * max(0.6, min(1, density)))
        let patch = rng.range(3.5, 5.0)
        var bases: [SIMD3<Float>] = []
        var tries = 0
        while bases.count < count && tries < count * 20 {
            tries += 1
            let r = patch * sqrt(rng.unit()), a = rng.range(0, 6.28)
            var q = p + (t1 * cos(a) + t2 * sin(a)) * r + n * 1.0
            // drop onto the stone along -n
            var ok = false
            for _ in 0..<16 {
                let d = sc.exactDistance(to: q)
                if d < 0.08 { ok = true; break }
                q -= n * max(0.05, d)
            }
            guard ok, !bases.contains(where: { simd_distance($0, q) < 0.95 }) else { continue }
            bases.append(q)
        }
        guard bases.count >= 8 else { return }
        let rich = density >= 0.9
        let sides = rich ? 9 : 7, nTent = rich ? 22 : 16
        for b in bases {
            let lb = b - p
            let ph = rng.unit()
            let H = rng.range(0.25, 0.65), R = rng.range(0.28, 0.48)
            let ax = simd_normalize(sc.normal(at: b) * 0.75 + SIMD3(0, 0.25, 0.05) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 0.12)
            let s1 = simd_normalize(simd_cross(ax, SIMD3(0.3, 0.2, 0.9))), s2 = simd_cross(ax, s1)
            let tint = rng.range(0.75, 1.15)
            func add(_ q: SIMD3<Float>, _ nn: SIMD3<Float>, _ col: SIMD3<Float>, glow: Float, role: Float, h: Float) {
                m.add(q, nn, SIMD2(glow, role), SIMD4(col * tint, 1), h: max(0.001, h), phase: ph, root: lb, amp: H)
            }
            // column: from just inside the stone, slightly flared at the top
            var rows = [UInt32]()
            for (j, f) in [Float(-0.3), 0.5, 1.0].enumerated() {
                rows.append(UInt32(m.vertexCount))
                let rr = R * (j == 2 ? 1.08 : 0.92)
                for k in 0...sides {
                    let a = Float(k) / Float(sides) * 2 * .pi
                    let nn = s1 * cos(a) + s2 * sin(a)
                    add(lb + ax * (H * f) + nn * rr, nn, pal.column * (0.6 + 0.4 * max(0, f)), glow: 0, role: 0, h: max(0, f))
                }
            }
            for j in 0..<2 { for k in 0..<sides { let a = rows[j] + UInt32(k), c = rows[j + 1] + UInt32(k); m.quad(a, a + 1, c, c + 1) } }
            // disc: concave, rim ring colour, face, mouth
            let top = lb + ax * H
            var drows = [UInt32]()
            for (rf, col, dip) in [(Float(1.08), pal.ring, Float(0)), (0.75, pal.face, -0.08), (0.3, pal.face * 0.9, -0.14), (0.0, pal.mouth, -0.08)] {
                drows.append(UInt32(m.vertexCount))
                for k in 0...sides {
                    let a = Float(k) / Float(sides) * 2 * .pi
                    let nn = s1 * cos(a) + s2 * sin(a)
                    add(top + nn * (R * rf) + ax * dip, simd_normalize(ax + nn * 0.2 * rf), col, glow: rf > 1 ? 0.6 : (rf < 0.1 ? 1 : 0.8), role: 1, h: 1)
                }
            }
            for j in 0..<3 { for k in 0..<sides { let a = drows[j] + UInt32(k), c = drows[j + 1] + UInt32(k); m.quad(a, a + 1, c, c + 1) } }
            // tentacles: short flat petals round the rim, pointing out and a little up
            for i in 0..<nTent {
                let a = Float(i) / Float(nTent) * 2 * .pi + rng.gauss() * 0.05
                let out = s1 * cos(a) + s2 * sin(a), side = s1 * -sin(a) + s2 * cos(a)
                let tl = R * rng.range(0.4, 0.8)
                let root = top + out * (R * 1.02)
                let dir = simd_normalize(out + ax * rng.range(0.0, 0.35))
                let w = R * 0.2
                let i0 = UInt32(m.vertexCount)
                add(root - side * w, ax, pal.tent * 0.8, glow: 0.6, role: 2, h: 1)
                add(root + side * w, ax, pal.tent * 0.8, glow: 0.6, role: 2, h: 1)
                add(root + dir * tl, ax, pal.tent * 1.1, glow: 1, role: 2, h: 1)
                m.tri(i0, i0 + 1, i0 + 2)
            }
        }
        let c = attach(m, kind: .zoanthid, at: p, up: SIMD3(0, 1, 0), size: 0.5, trans: SIMD3(0.4, 0.3, 0.12), rough: 0.45,
                       feather: 0, glow: 0.12, medium: medium, orientation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
        c.material.setValue(NSValue(scnVector4: SCNVector4(axis.x, axis.y, axis.z, 0)), forKey: "aq_toward")
        c.openK = rng.range(0.06, 0.09)
        c.node.boundingBox = (min: SCNVector3(-8, -8, -8), max: SCNVector3(8, 8, 8))
    }
}
