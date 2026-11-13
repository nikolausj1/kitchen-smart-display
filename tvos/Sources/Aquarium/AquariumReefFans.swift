import Foundation
import SceneKit
import simd

// Round 4e: the purple sea fan (a gorgonian) for the marine layouts: a flat fan of branching stems standing off the
// rock, facing the room, swaying as one in the surge (the whole node rocks about its foot; the stems are firm).
// Tiny polyps along the stems are bumps of a paler colour. One geometry and draw call per fan, water medium on.
extension AquariumReef {
    func addSeaFan(at p: SIMD3<Float>, height H: Float, medium: AquariumMedium) {
        var m = AQMesh()
        let purple = SIMD3<Float>(0.46, 0.10, 0.52) * rng.range(0.85, 1.15), polyp = SIMD3<Float>(0.82, 0.62, 0.90)
        let sides = density >= 0.9 ? 6 : 5
        // a branch: a tube from a to b (radius r0 to r1) in the fan's plane (x up y, z out of plane)
        func tube(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r0: Float, _ r1: Float) {
            let d = simd_normalize(b - a)
            let u = SIMD3<Float>(0, 0, 1), v = simd_normalize(simd_cross(d, u))
            let base = UInt32(m.vertexCount)
            for (k, (q, r)) in [(a, r0), (b, r1)].enumerated() {
                for i in 0...sides {
                    let ang = Float(i) / Float(sides) * 2 * .pi
                    let n = u * cos(ang) + v * sin(ang)
                    let c = k == 0 ? purple * 0.85 : purple
                    _ = m.add(q + n * r, n, SIMD2(Float(i) / Float(sides), Float(k)), SIMD4(c, 1))
                }
            }
            for i in 0..<sides { m.quad(base + UInt32(i), base + UInt32(i + 1), base + UInt32(sides + 1 + i), base + UInt32(sides + 2 + i)) }
            // polyps: a few pale bumps (small diamonds) on the front of the stem
            let len = simd_length(b - a)
            for _ in 0..<Int(len / 1.6) {
                let q = simd_mix(a, b, SIMD3(repeating: rng.unit())) + u * (r1 + 0.05)
                let s: Float = 0.22
                let i0 = m.add(q + v * s, u, .zero, SIMD4(polyp, 1)), i1 = m.add(q + d * s, u, .zero, SIMD4(polyp, 1))
                let i2 = m.add(q - v * s, u, .zero, SIMD4(polyp, 1)), i3 = m.add(q - d * s, u, .zero, SIMD4(polyp, 1))
                m.tri(i0, i1, i2); m.tri(i0, i2, i3)
            }
        }
        // the fan: a short trunk, then branches forking in the plane, gently curving and spreading wide
        func branch(_ a: SIMD3<Float>, dir: Float, len: Float, r: Float, depth: Int) {
            let b = a + SIMD3(sin(dir), cos(dir), 0) * len + SIMD3(0, 0, rng.range(-0.3, 0.3))
            tube(a, b, r, r * 0.78)
            guard depth > 0 else { return }
            let spread = rng.range(0.32, 0.55)
            branch(b, dir: dir - spread * rng.range(0.7, 1.1), len: len * rng.range(0.72, 0.86), r: r * 0.78, depth: depth - 1)
            branch(b, dir: dir + spread * rng.range(0.7, 1.1), len: len * rng.range(0.72, 0.86), r: r * 0.78, depth: depth - 1)
            if depth > 3 && rng.unit() < 0.35 { branch(b, dir: dir + rng.range(-0.15, 0.15), len: len * 0.8, r: r * 0.7, depth: depth - 2) }
        }
        let trunk = H * 0.12
        tube(.zero, SIMD3(0, trunk, 0), 0.75, 0.6)
        branch(SIMD3(0, trunk, 0), dir: 0, len: H * 0.2, r: 0.55, depth: density >= 0.9 ? 6 : 5)
        let g = m.geometry()
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = AQColor.aq(1, 1, 1)
        mat.roughness.contents = NSNumber(value: 0.7)
        mat.emission.contents = AQColor.aq(0.10, 0.02, 0.12)   // a faint glow under actinic light
        medium.apply(to: mat)
        g.materials = [mat]
        let n = SCNNode(geometry: g)
        n.name = "reef.seaFan"
        n.simdPosition = p - SIMD3(0, 0.8, 0)
        // facing the room, turned a little
        let yaw = rng.range(-0.35, 0.35)
        n.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        node.addChildNode(n)
        fans.append((n, n.simdOrientation, rng.range(0, 6.28)))
        triangleCount += m.triangleCount
        drawCalls += 1
    }

    /// Per frame: each fan rocks about its foot (forward and back with the surge, a little sideways).
    func swayFans(time: Double) {
        let t = Float(time)
        for f in fans {
            let a = 0.07 * sin(t * 0.8 + f.phase) + 0.025 * sin(t * 2.1 + f.phase * 1.7)
            let b = 0.03 * sin(t * 0.55 + f.phase * 0.6)
            f.node.simdOrientation = f.base * simd_quatf(angle: a, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: b, axis: SIMD3(0, 0, 1))
        }
    }
}
