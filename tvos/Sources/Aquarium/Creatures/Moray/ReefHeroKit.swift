import Foundation
import SceneKit
import simd

// The reef heroes' kit (overnight package "reefheroes": the moray and the reef shark; the cuttlefish has its own
// file). Everything is built in code: lofted sections with smooth, welded normals, thin foils for fins, skins
// painted into textures in Swift (albedo and a normal map from a height field) and eyes. No files, no Blender.
//
// Meshes go into `CreatureMesh` (the crayfish's skinned-mesh kit: one geometry, one SCNSkinner, one draw call),
// filled directly rather than through its ellipse rings, so a section can be any closed curve.

enum RHKit {
    /// Build diagnostics for look development: appended to `reefheroes.log` in the app's temporary folder (app stdout
    /// is not captured in the simulator harness).
    static func note(_ s: String) {
        print("reefheroes: " + s)
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("reefheroes.log")
        let line = (s + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }

    /// Apple TV quality (the 0.5 render scale preset) builds the cheaper level: fewer rings and sides, half-size
    /// textures. The top level (the Mac preset, and any 4K-drawable preset) gets the full meshes and 2K skins.
    static func topTier(_ scene: AquariumScene) -> Bool { scene.baseQuality.renderScale >= 0.99 }

    // MARK: Mesh

    /// Lofts closed sections (each the same count; the last point repeats the first so the uv seam has its own
    /// vertex) into a tube. `uv(i, k)` and `bones(i)` per section. Faces are wound outward (tested against the
    /// section's centre), so any convex-ish section works.
    static func loft(_ m: inout CreatureMesh, sections: [[SIMD3<Float>]], uv: (Int, Int) -> SIMD2<Float>,
                     bones: (Int) -> (Int, Int, Float)) {
        guard sections.count >= 2, let n = sections.first?.count, n >= 3 else { return }
        let base = UInt32(m.pos.count)
        for (i, s) in sections.enumerated() {
            let b = bones(i)
            for (k, p) in s.enumerated() {
                m.pos.append(p); m.nrm.append(SIMD3(0, 1, 0)); m.uv.append(uv(i, k)); m.col.append(SIMD4(1, 1, 1, 1))
                m.bi.append(SIMD2(UInt16(b.0), UInt16(b.1))); m.bw.append(SIMD2(1 - b.2, b.2))
            }
        }
        let centres = sections.map { s in s.reduce(SIMD3<Float>.zero, +) / Float(s.count) }
        var out = [UInt32]()
        for i in 0..<(sections.count - 1) {
            let c = (centres[i] + centres[i + 1]) * 0.5
            for k in 0..<(n - 1) {
                let a = base + UInt32(i * n + k), b = a + 1, cc = a + UInt32(n), d = cc + 1
                out += oriented(m, [a, cc, b], away: c)
                out += oriented(m, [b, cc, d], away: c)
            }
        }
        if m.toSecond { m.idx2 += out } else { m.idx += out }
    }

    /// The triangle wound so its face normal points away from `away` (degenerate ones are kept as they are).
    static func oriented(_ m: CreatureMesh, _ t: [UInt32], away: SIMD3<Float>) -> [UInt32] {
        let p0 = m.pos[Int(t[0])], p1 = m.pos[Int(t[1])], p2 = m.pos[Int(t[2])]
        let n = simd_cross(p1 - p0, p2 - p0)
        let c = (p0 + p1 + p2) / 3
        return simd_dot(n, c - away) >= 0 ? t : [t[0], t[2], t[1]]
    }

    /// A thin foil (a fin) between a root chord (on the body) and a tip: leading edge `rootLE -> tip`, trailing edge
    /// `rootTE -> tip`, `bulge` pushes the leading edge out (convex), `hollow` pulls the trailing edge in (falcate), both
    /// as a fraction of the root chord. Two surfaces offset along `normal` by a NACA-like thickness that thins toward the
    /// tip. uv = (u chord 0 LE ... 1 TE + 10 * id, v span 0 root ... 1 tip; +2 on the underside). `bones(point)`.
    static func foil(_ m: inout CreatureMesh, rootLE: SIMD3<Float>, rootTE: SIMD3<Float>, tip: SIMD3<Float>, normal: SIMD3<Float>,
                     bulge: Float, hollow: Float, thick: Float, id: Int, nu: Int, nv: Int, tipCurl: Float = 0,
                     bones: (SIMD3<Float>) -> (Int, Int, Float)) {
        let nn = simd_normalize(normal)
        let chord0 = simd_length(rootTE - rootLE)
        func le(_ v: Float) -> SIMD3<Float> {
            let p = rootLE + (tip - rootLE) * v
            // out of the fin, in its plane, away from the trailing edge
            let span = simd_normalize(tip - rootLE)
            var out = simd_cross(nn, span); if simd_dot(out, rootLE - rootTE) < 0 { out = -out }
            return p + out * (bulge * chord0 * sin(.pi * v) * (1 - 0.3 * v))
        }
        func te(_ v: Float) -> SIMD3<Float> {
            let w = pow(v, 0.85)
            let p = rootTE + (tip - rootTE) * w
            let span = simd_normalize(tip - rootTE)
            var inn = simd_cross(nn, span); if simd_dot(inn, rootLE - rootTE) < 0 { inn = -inn }
            return p + inn * (hollow * chord0 * sin(.pi * min(1, v * 1.05)))
        }
        func half(_ u: Float) -> Float {   // NACA 00xx half thickness, closed trailing edge (u 0...1, peak 0.5 at 0.3)
            let s = sqrt(max(0, u))
            return 5 * (0.2969 * s - 0.126 * u - 0.3516 * u * u + 0.2843 * u * u * u - 0.1036 * u * u * u * u)
        }
        let base = UInt32(m.pos.count)
        for side in 0..<2 {
            let sg: Float = side == 0 ? 1 : -1
            for j in 0...nv {
                let v = Float(j) / Float(nv)
                let a = le(v), b = te(v)
                let t = thick * (1 - 0.88 * v) * (1 + 0.15 * (1 - v))
                for i in 0...nu {
                    let u = 0.5 - 0.5 * cos(Float(i) / Float(nu) * .pi)    // cosine spacing: fine at both edges
                    var p = a + (b - a) * u + nn * (sg * half(u) * t)
                    // the tip curls a little out of the plane (fins are never flat cards)
                    p += nn * (tipCurl * chord0 * v * v * (0.4 + u))
                    let bb = bones(p)
                    m.pos.append(p); m.nrm.append(nn * sg); m.uv.append(SIMD2(u + Float(10 * id), v + (side == 0 ? 0 : 2)))
                    m.col.append(SIMD4(1, 1, 1, 1)); m.bi.append(SIMD2(UInt16(bb.0), UInt16(bb.1))); m.bw.append(SIMD2(1 - bb.2, bb.2))
                }
            }
        }
        let rs = UInt32(nu + 1), plane = UInt32((nu + 1) * (nv + 1))
        var out = [UInt32]()
        for side in 0..<2 {
            let o = base + UInt32(side) * plane
            let sg: Float = side == 0 ? 1 : -1
            for j in 0..<UInt32(nv) { for i in 0..<UInt32(nu) {
                let a = o + j * rs + i, b = a + 1, c = a + rs, d = c + 1
                for t in [[a, b, c], [b, d, c]] {
                    let p0 = m.pos[Int(t[0])], p1 = m.pos[Int(t[1])], p2 = m.pos[Int(t[2])]
                    let f = simd_cross(p1 - p0, p2 - p0)
                    out += simd_dot(f, nn * sg) >= 0 ? t : [t[0], t[2], t[1]]
                }
            } }
        }
        if m.toSecond { m.idx2 += out } else { m.idx += out }
    }

    /// Smooth normals from the faces, welded by position (seams, foil edges and section joins shade as one surface).
    static func smoothNormals(_ m: inout CreatureMesh, from: Int = 0) {
        var acc = [SIMD3<Float>](repeating: .zero, count: m.pos.count)
        for idx in [m.idx, m.idx2] {
            var t = 0
            while t + 2 < idx.count {
                let a = Int(idx[t]), b = Int(idx[t + 1]), c = Int(idx[t + 2])
                t += 3
                if a < from && b < from && c < from { continue }
                let f = simd_cross(m.pos[b] - m.pos[a], m.pos[c] - m.pos[a])   // area weighted
                acc[a] += f; acc[b] += f; acc[c] += f
            }
        }
        var weld = [SIMD3<Int32>: SIMD3<Float>]()
        @inline(__always) func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x * 2000).rounded()), Int32((p.y * 2000).rounded()), Int32((p.z * 2000).rounded())) }
        for i in from..<m.pos.count { weld[key(m.pos[i]), default: .zero] += acc[i] }
        for i in from..<m.pos.count {
            let s = weld[key(m.pos[i])] ?? acc[i]
            let l = simd_length(s)
            m.nrm[i] = l > 1e-12 ? s / l : SIMD3(0, 1, 0)
        }
    }

    /// The (bone, next bone, weight) for a point `s` along a chain of bones at `pivots` (sorted ascending).
    static func chain(_ s: Float, _ pivots: [Float]) -> (Int, Int, Float) {
        if s <= pivots[0] { return (0, 0, 0) }
        for i in 0..<(pivots.count - 1) where s <= pivots[i + 1] {
            let f = (s - pivots[i]) / max(1e-4, pivots[i + 1] - pivots[i])
            return (i, i + 1, f)
        }
        return (pivots.count - 1, pivots.count - 1, 0)
    }

    // MARK: Textures

    /// An sRGB image from linear-ish colour floats (rows top to bottom).
    static func image(_ w: Int, _ h: Int, _ px: [SIMD3<Float>]) -> CGImage? {
        var b = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let c = px[i]
            b[i * 4] = UInt8(max(0, min(255, c.x * 255 + 0.5)))
            b[i * 4 + 1] = UInt8(max(0, min(255, c.y * 255 + 0.5)))
            b[i * 4 + 2] = UInt8(max(0, min(255, c.z * 255 + 0.5)))
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return b.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    /// A tangent-space normal map from a height field (wraps in x and y). `strength`: height units per texel.
    static func normalMap(_ w: Int, _ h: Int, _ height: [Float], strength: Float) -> CGImage? {
        var px = [SIMD3<Float>](repeating: SIMD3(0.5, 0.5, 1), count: w * h)
        for y in 0..<h { for x in 0..<w {
            let xl = height[y * w + (x + w - 1) % w], xr = height[y * w + (x + 1) % w]
            let yu = height[((y + h - 1) % h) * w + x], yd = height[((y + 1) % h) * w + x]
            let n = simd_normalize(SIMD3<Float>((xl - xr) * strength, (yd - yu) * strength, 1))
            px[y * w + x] = n * 0.5 + 0.5
        } }
        return linearImage(w, h, px)
    }

    /// Normal maps must not be gamma encoded: a linear (generic RGB) image.
    static func linearImage(_ w: Int, _ h: Int, _ px: [SIMD3<Float>]) -> CGImage? {
        var b = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            b[i * 4] = UInt8(max(0, min(255, px[i].x * 255 + 0.5)))
            b[i * 4 + 1] = UInt8(max(0, min(255, px[i].y * 255 + 0.5)))
            b[i * 4 + 2] = UInt8(max(0, min(255, px[i].z * 255 + 0.5)))
        }
        let cs = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        return b.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    /// Wrap, mipmap and filter a material property for a painted skin.
    static func prep(_ p: SCNMaterialProperty) {
        p.wrapS = .repeat; p.wrapT = .repeat
        p.mipFilter = .linear; p.minificationFilter = .linear; p.magnificationFilter = .linear
        p.maxAnisotropy = 8
    }

    // MARK: Eyes

    /// A small eye ball (iris, pupil toward local +X) with a glossy cornea. `slit`: a vertical slit pupil (shark).
    static func eyeMaterial(iris: SIMD3<Float>, ring: SIMD3<Float>, pupil: Float, slit: Bool) -> SCNMaterial {
        let n = 128
        var px = [SIMD3<Float>](repeating: .zero, count: n * n)
        for y in 0..<n { for x in 0..<n {
            let v = Float(y) / Float(n - 1)             // 0 the front pole (pupil) ... 1 the back
            let phi = Float(x) / Float(n) * 2 * .pi     // round the pole
            var pr = pupil * 0.5
            if slit { pr *= 0.35 + 0.65 * abs(sin(phi)) }   // narrow across one axis: a vertical slit once mounted
            var c: SIMD3<Float>
            if v < pr { c = SIMD3(0.008, 0.008, 0.01) }
            else if v < pupil {
                let f = (v - pr) / max(1e-3, pupil - pr)
                let fib = 0.85 + 0.15 * sin(phi * 37) * sin(phi * 11 + v * 40)   // iris fibres
                c = iris * (0.45 + 0.75 * f) * fib
                c = simd_mix(c, ring, SIMD3(repeating: aqSmoothstep(0.75, 1, f) * 0.7))
            } else { c = ring * (v < pupil * 1.25 ? 0.9 : 0.55) }
            px[y * n + x] = c
        } }
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = image(n, n, px)
        m.roughness.contents = NSNumber(value: 0.12)
        m.metalness.contents = NSNumber(value: 0)
        m.clearCoat.contents = NSNumber(value: 1)
        m.clearCoatRoughness.contents = NSNumber(value: 0.04)
        return m
    }
}

/// A den in the rockwork a moray can live in: the mouth (the opening, in the water), the way in (unit, pointing into
/// the rock), how far the way in stays clear for the body, and where along it the couch can no longer see.
public struct AquariumReefDen {
    public var mouth: SIMD3<Float>
    public var inward: SIMD3<Float>
    /// Clear length of the tunnel (cm) from the mouth.
    public var depth: Float
    /// Distance in from the mouth beyond which the body is hidden from the couch (cm).
    public var hiddenAt: Float
    /// Clearance radius (cm) the tunnel keeps.
    public var radius: Float
    public init(mouth: SIMD3<Float>, inward: SIMD3<Float>, depth: Float, hiddenAt: Float, radius: Float) {
        self.mouth = mouth; self.inward = simd_normalize(inward); self.depth = depth; self.hiddenAt = hiddenAt; self.radius = radius
    }
}
