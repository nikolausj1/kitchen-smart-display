import Foundation
import SceneKit
import simd

// A little silt for the bottom crew: the sand a crayfish's tail flip throws up, the puffs a cory's barbels
// raise. A few dozen soft sprites (quads facing the glass; the camera is far and straight in front), CPU
// simulated at fixed 60 Hz steps from their emission time, drawn as one batch. Grains fall back within a
// second or two; the finer part hangs and drifts a few seconds.

final class CrayfishSilt {
    struct P { var p: SIMD3<Float>; var v: SIMD3<Float>; var age: Float; var life: Float; var r: Float; var fall: Float; var a: Float }
    let node = SCNNode()
    private var ps: [P] = []
    private var rng: AquariumRandom
    private let material: SCNMaterial
    private var clock: Double = 0
    let maxParticles = 320

    init(random: AquariumRandom, medium: AquariumMedium) {
        rng = random
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        // a soft round sprite
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let dx = (Float(x) + 0.5) / Float(n) * 2 - 1, dy = (Float(y) + 0.5) / Float(n) * 2 - 1
            let a = max(0, 1 - (dx * dx + dy * dy))
            let o = (y * n + x) * 4
            let av = UInt8(min(255, a * a * 255)); px[o] = av; px[o + 1] = av; px[o + 2] = av; px[o + 3] = av   // premultiplied
        } }
        m.diffuse.contents = AQBitmap.image(width: n, height: n, rgba: px)
        m.roughness.contents = NSNumber(value: 1)
        m.metalness.contents = NSNumber(value: 0)
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        medium.apply(to: m)
        material = m
        node.name = "crew.silt"
        node.castsShadow = false
        node.renderingOrder = 5
    }

    var count: Int { ps.count }
    func reset() { ps.removeAll(); clock = 0; node.geometry = nil }

    /// Throw up sand at `p` with the water's push `push` (cm/s).
    func puff(at p: SIMD3<Float>, push: SIMD3<Float>, strength: Float, time: Double, count: Int = 14) {
        for _ in 0..<Int(Float(count) * strength) where ps.count < maxParticles {
            let fine = rng.unit() < 0.4
            let dir = push * rng.range(0.4, 1.1) + SIMD3(rng.gauss() * 6, rng.range(2, 9), rng.gauss() * 6)
            ps.append(P(p: p + SIMD3(rng.gauss() * 1.2, rng.range(0, 0.6), rng.gauss() * 1.2), v: dir * (fine ? 0.7 : 1),
                        age: 0, life: fine ? rng.range(3, 6) : rng.range(0.8, 1.8),
                        r: fine ? rng.range(0.8, 1.8) : rng.range(0.15, 0.35), fall: fine ? rng.range(0.4, 1.2) : rng.range(3, 6),
                        a: fine ? rng.range(0.18, 0.35) : rng.range(0.5, 0.9)))
        }
    }

    func step(dt: Float, flow: (SIMD3<Float>) -> SIMD3<Float>, sand: (Float, Float) -> Float) {
        var i = 0
        while i < ps.count {
            var q = ps[i]
            q.age += dt
            q.v *= exp(-dt / 0.35)
            q.p += (q.v + flow(q.p) * 0.6 + SIMD3(0, -q.fall, 0)) * dt
            let g = sand(q.p.x, q.p.z) + 0.1
            if q.p.y < g { q.p.y = g; q.v = .zero; q.age += dt * 2 }
            if q.age > q.life { ps.swapAt(i, ps.count - 1); ps.removeLast(); continue }
            ps[i] = q; i += 1
        }
    }

    func rebuild() {
        guard !ps.isEmpty else { if node.geometry != nil { node.geometry = nil }; return }
        var v = [SIMD3<Float>](), c = [SIMD4<Float>](), t = [CGPoint](), idx = [UInt32]()
        v.reserveCapacity(ps.count * 4)
        for q in ps {
            let f = q.age / q.life
            let a = q.a * min(1, q.age * 8) * (1 - f) * (1 - f)
            let r = q.r * (1 + f * 1.5)
            let b = UInt32(v.count)
            v += [q.p + SIMD3(-r, -r, 0), q.p + SIMD3(r, -r, 0), q.p + SIMD3(r, r, 0), q.p + SIMD3(-r, r, 0)]
            let col = SIMD4<Float>(0.54, 0.51, 0.45, a)   // round 4: grey-brown mulm off the gravel
            c += [col, col, col, col]
            t += [CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 0)]
            idx += [b, b + 1, b + 2, b, b + 2, b + 3]
        }
        let cs = c.withUnsafeBufferPointer { Data(buffer: $0) }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v.map { SCNVector3($0) }),
                                      SCNGeometrySource(normals: [SCNVector3](repeating: SCNVector3(0, 0, 1), count: v.count)),
                                      SCNGeometrySource(textureCoordinates: t),
                                      SCNGeometrySource(data: cs, semantic: .color, vectorCount: c.count, usesFloatComponents: true,
                                                        componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [material]
        node.geometry = g
    }
}
