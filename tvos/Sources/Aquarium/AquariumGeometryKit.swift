import Foundation
import SceneKit
import simd

/// Shared helpers for the procedural aquascape: 3D value noise, Catmull-Rom curves, a growable mesh
/// buffer that becomes one SCNGeometry (one draw call per material), and seeded helpers.
enum AQNoise3 {
    @inline(__always) static func hash(_ x: Int32, _ y: Int32, _ z: Int32, _ seed: UInt32) -> Float {
        var h = UInt32(bitPattern: x) &* 0x8DA6_B343 ^ UInt32(bitPattern: y) &* 0xD816_3841 ^ UInt32(bitPattern: z) &* 0xCB1A_B31F ^ seed &* 0x2C1B_3C6D
        h = (h ^ (h >> 13)) &* 0x5BD1_E995
        h ^= h >> 15
        return Float(h & 0x00FF_FFFF) / Float(0x0100_0000)
    }

    static func value(_ p: SIMD3<Float>, seed: UInt32) -> Float {
        let f = floor(p)
        let i = SIMD3<Int32>(Int32(f.x), Int32(f.y), Int32(f.z))
        var t = p - f
        t = t * t * (3 - 2 * t)
        func h(_ dx: Int32, _ dy: Int32, _ dz: Int32) -> Float { hash(i.x + dx, i.y + dy, i.z + dz, seed) }
        let x00 = h(0, 0, 0) + (h(1, 0, 0) - h(0, 0, 0)) * t.x
        let x10 = h(0, 1, 0) + (h(1, 1, 0) - h(0, 1, 0)) * t.x
        let x01 = h(0, 0, 1) + (h(1, 0, 1) - h(0, 0, 1)) * t.x
        let x11 = h(0, 1, 1) + (h(1, 1, 1) - h(0, 1, 1)) * t.x
        let y0 = x00 + (x10 - x00) * t.y, y1 = x01 + (x11 - x01) * t.y
        return y0 + (y1 - y0) * t.z
    }

    static func fbm(_ p: SIMD3<Float>, octaves: Int, seed: UInt32) -> Float {
        var s: Float = 0, a: Float = 0.5, f: Float = 1, n: Float = 0
        for o in 0..<octaves {
            s += a * value(p * f + SIMD3(Float(o) * 17.3, Float(o) * 9.1, Float(o) * 3.7), seed: seed &+ UInt32(o) &* 131)
            n += a; a *= 0.5; f *= 2.03
        }
        return s / n
    }
}

enum AQCurve {
    /// Centripetal Catmull-Rom through the points, resampled at roughly `step` cm by arc length.
    static func sample(_ pts: [SIMD3<Float>], step: Float) -> [SIMD3<Float>] {
        guard pts.count >= 2 else { return pts }
        var p = pts
        p.insert(pts[0] * 2 - pts[1], at: 0)
        p.append(pts[pts.count - 1] * 2 - pts[pts.count - 2])
        var dense = [SIMD3<Float>]()
        for i in 1..<(p.count - 2) {
            let p0 = p[i - 1], p1 = p[i], p2 = p[i + 1], p3 = p[i + 2]
            func tj(_ ti: Float, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { ti + max(1e-3, pow(simd_length(b - a), 0.5)) }
            let t0: Float = 0, t1 = tj(t0, p0, p1), t2 = tj(t1, p1, p2), t3 = tj(t2, p2, p3)
            let n = 24
            for k in 0..<n {
                let t = t1 + (t2 - t1) * Float(k) / Float(n)
                let a1 = p0 * ((t1 - t) / (t1 - t0)) + p1 * ((t - t0) / (t1 - t0))
                let a2 = p1 * ((t2 - t) / (t2 - t1)) + p2 * ((t - t1) / (t2 - t1))
                let a3 = p2 * ((t3 - t) / (t3 - t2)) + p3 * ((t - t2) / (t3 - t2))
                let b1 = a1 * ((t2 - t) / (t2 - t0)) + a2 * ((t - t0) / (t2 - t0))
                let b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
                dense.append(b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1)))
            }
        }
        dense.append(pts.last!)
        // arc-length resample
        var out = [dense[0]]
        var acc: Float = 0
        for i in 1..<dense.count {
            let a = dense[i - 1], b = dense[i]
            var segLen = simd_length(b - a)
            var start = a
            while acc + segLen >= step {
                let f = (step - acc) / segLen
                let q = start + (b - start) * f
                out.append(q)
                segLen -= step - acc
                start = q
                acc = 0
            }
            acc += segLen
        }
        if simd_length(out.last! - dense.last!) > step * 0.3 { out.append(dense.last!) } else { out[out.count - 1] = dense.last! }
        return out
    }

    /// Parallel-transport frames (tangent, normal, binormal) along a polyline.
    static func frames(_ c: [SIMD3<Float>]) -> [(t: SIMD3<Float>, n: SIMD3<Float>, b: SIMD3<Float>)] {
        var out = [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]()
        var prevN: SIMD3<Float>?
        for i in 0..<c.count {
            let a = c[max(0, i - 1)], b = c[min(c.count - 1, i + 1)]
            let t = simd_normalize(b - a)
            var n: SIMD3<Float>
            if let pn = prevN {
                n = simd_normalize(pn - t * simd_dot(pn, t))
            } else {
                let ref: SIMD3<Float> = abs(t.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)
                n = simd_normalize(simd_cross(simd_cross(t, ref), t))
            }
            prevN = n
            out.append((t, n, simd_cross(t, n)))
        }
        return out
    }
}

/// A growable triangle mesh with the attribute set the aquascape shaders use.
/// texcoord0: surface uv. texcoord1: (h along the plant 0..1, phase). texcoord2: root (x, z).
/// texcoord3: (amplitude, root y). colour: vertex colour (rgb) with a = translucency weight.
struct AQMesh {
    var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>]()
    var col = [SIMD4<Float>]()
    var sway = [SIMD2<Float>](), root = [SIMD2<Float>](), amp = [SIMD2<Float>]()
    var idx = [UInt32]()
    var withSway = false

    var vertexCount: Int { pos.count }
    var triangleCount: Int { idx.count / 3 }

    @discardableResult
    mutating func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ t: SIMD2<Float>, _ c: SIMD4<Float> = SIMD4(1, 1, 1, 1),
                      h: Float = 0, phase: Float = 0, root r: SIMD3<Float> = .zero, amp a: Float = 0) -> UInt32 {
        pos.append(p); nrm.append(n); uv.append(t); col.append(c)
        if withSway { sway.append(SIMD2(h, phase)); root.append(SIMD2(r.x, r.z)); amp.append(SIMD2(a, r.y)) }
        return UInt32(pos.count - 1)
    }

    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) { idx += [a, b, c] }
    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { idx += [a, b, c, b, d, c] }

    mutating func append(_ o: AQMesh) {
        let base = UInt32(pos.count)
        pos += o.pos; nrm += o.nrm; uv += o.uv; col += o.col
        if withSway { sway += o.sway; root += o.root; amp += o.amp }
        idx += o.idx.map { $0 + base }
    }

    mutating func recomputeNormals() { nrm = AQGeometry.normals(pos, idx) }

    func geometry() -> SCNGeometry {
        var src = [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv), AQGeometry.colors(col)]
        if withSway {
            src.append(AQGeometry.source(sway)); src.append(AQGeometry.source(root)); src.append(AQGeometry.source(amp))
        }
        return SCNGeometry(sources: src, elements: [AQGeometry.element(idx)])
    }
}

extension AquariumRandom {
    mutating func pick<T>(_ a: [T]) -> T { a[Int(unit() * Float(a.count)) % a.count] }
}
