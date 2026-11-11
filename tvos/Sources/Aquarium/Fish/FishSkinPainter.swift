import Foundation
import CoreGraphics
import simd

// Method A skins, painted in code at build time (a port of KSK's canvas recipe, section 4, adapted
// to the cardinal tetra): zonal colour from the angle around the body, the iridescent neon stripe,
// the red lower body, olive back, silver belly edge and head, then individual overlapping scales
// (shingled tail to head, rims on the free posterior edge) that also drive the normal map. Fins get
// translucent membranes with forked rays and a scalloped edge; the eye a pupil, a silver and blue
// iris and a dark rim. UV conventions follow FishGeometry. Adapted, with permission, from the KSK
// BAITS Bass Aquarium by kskbaits.

struct FishSkinTextures {
    var albedo: CGImage?
    var normal: CGImage?
}

enum FishSkinPainter {
    @inline(__always) static func sstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }
    @inline(__always) static func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

    /// The scale field at (u, v): distance to the visible scale's centre (0 ... 1 at its rim) and its id.
    /// Shingled: at any point the visible scale is the most anterior one that reaches it.
    static func scale(u: Float, v: Float, nu: Float, nv: Float) -> (d: Float, id: Int32, rowV: Float) {
        let U = u * nu, V = v * nv
        let rx: Float = 1.25, ry: Float = 0.72
        var i = Int32(floor(U - rx))
        while Float(i) <= U + 0.3 {
            let o: Float = (i & 1) == 0 ? 0 : 0.5
            let jc = Int32((V - o).rounded())
            for j in (jc - 1)...(jc + 1) {
                let dx = (U - Float(i)) / rx, dy = (V - (Float(j) + o)) / ry
                if dx > -0.3 {
                    let d = sqrt(dx * dx + dy * dy)
                    if d < 1 { return (d, i &* 131 &+ j, Float(j) + o) }
                }
            }
            i += 1
        }
        return (1, 0, 0)
    }

    /// Cardinal tetra body. W x H, u = s / bodyFrac along, v around (0 dorsal, 0.5 belly).
    static func tetraBody(width W: Int = 1024, height H: Int = 512, seed: UInt32 = 7) -> FishSkinTextures {
        var col = [UInt8](repeating: 255, count: W * H * 4)
        var hgt = [Float](repeating: 0, count: W * H)
        let backTop = SIMD3<Float>(0.24, 0.21, 0.13), back = SIMD3<Float>(0.45, 0.40, 0.25)
        let stripe = SIMD3<Float>(0.14, 0.78, 0.88)
        let red = SIMD3<Float>(0.74, 0.05, 0.07), redDeep = SIMD3<Float>(0.50, 0.025, 0.045)
        let silver = SIMD3<Float>(0.74, 0.73, 0.70), head = SIMD3<Float>(0.46, 0.45, 0.40)
        let opercle = SIMD3<Float>(0.86, 0.48, 0.47)
        let nu: Float = 46, nv: Float = 34
        for py in 0..<H {
            let v = (Float(py) + 0.5) / Float(H)
            let c = cos(2 * Float.pi * v)
            for px in 0..<W {
                let u = (Float(px) + 0.5) / Float(W)
                let n1 = AQNoise.fbm(u * 14, v * 9 + 3, octaves: 3, seed: seed, period: 0)
                let d = c + (n1 - 0.5) * 0.06
                // stripe band: centre and half width in c, tapering at both ends
                let sc = 0.24 + 0.02 * sin(u * 5) + 0.03 * sstep(0.7, 1.0, u)
                let hw = 0.2 * (0.6 + 0.4 * sstep(0.13, 0.3, u)) * (1 - 0.45 * sstep(0.78, 1.0, u))
                let inStripe = (1 - sstep(hw * 0.75, hw, abs(d - sc))) * sstep(0.12, 0.17, u) * (1 - sstep(0.97, 1.02, u))
                // zonal base: red below the stripe, olive above
                let above = sstep(sc + hw * 0.6, sc + hw * 1.1, d)
                var rgb = mix3(redDeep, red, sstep(-0.95, -0.3, d))
                rgb = mix3(rgb, mix3(back, backTop, sstep(0.75, 0.97, d)), above)
                // red begins behind the gill cover, lower at the front (the throat stays silver)
                let redStart = 0.15 + 0.05 * sstep(-0.2, -0.95, d)
                let redK = sstep(redStart, redStart + 0.06, u) * (1 - above)
                var headCol = mix3(head, back, sstep(0.35, 0.8, d))
                // gill cover: pink-red showing through around the rear rim
                let gill = sstep(0.10, 0.145, u) * (1 - sstep(0.15, 0.19, u)) * sstep(-0.75, -0.1, d) * (1 - sstep(0.3, 0.55, d))
                headCol = mix3(headCol, opercle, gill * 0.8)
                rgb = mix3(headCol, rgb, max(redK, above * sstep(0.08, 0.16, u)))
                // thin silver keel along the belly in the front half
                let keel = sstep(-0.86, -0.97, d) * sstep(0.12, 0.2, u) * (1 - sstep(0.5, 0.62, u))
                rgb = mix3(rgb, silver, keel * 0.75)
                // the stripe over everything
                // the stripe: greener toward the head, bluer toward the tail, each scale a separate mirror
                let stripeHue = mix3(SIMD3<Float>(0.16, 0.86, 0.80), SIMD3<Float>(0.12, 0.66, 0.92), sstep(0.2, 0.9, u))
                let sjit = AQNoise.hash(scale(u: u, v: v, nu: nu, nv: nv).id, 29, seed &+ 4)
                rgb = mix3(rgb, stripeHue * (0.72 + 0.5 * sjit), inStripe)
                _ = stripe
                // dorsal mottling and the dark mid-dorsal line
                let mot = sstep(0.55, 0.75, AQNoise.fbm(u * 30 + 11, v * 22, octaves: 3, seed: seed &+ 3)) * above * 0.18
                rgb *= 1 - mot - 0.25 * sstep(0.965, 1.0, d)
                // scales (none on the head)
                let sk = sstep(0.11, 0.16, u)
                let s = scale(u: u, v: v, nu: nu, nv: nv)
                let jit = AQNoise.hash(s.id, 17, seed) - 0.5
                let rim = sstep(0.72, 0.98, s.d)
                let dome = 1 - s.d * s.d
                let k = 1 + sk * ((dome - 0.6) * 0.05 - rim * (0.05 + 0.14 * inStripe) + jit * 0.04 + inStripe * 0.12 * dome)
                rgb *= k
                hgt[py * W + px] = sk * (dome * 0.8 - rim * 0.5) + (1 - sk) * (AQNoise.fbm(u * 120, v * 80, octaves: 2, seed: seed &+ 9) - 0.5) * 0.15
                let grain = 0.97 + AQNoise.hash(Int32(px), Int32(py), seed &+ 1) * 0.06
                rgb *= grain
                let o = (py * W + px) * 4
                col[o] = AQBitmap.byte(rgb.x); col[o + 1] = AQBitmap.byte(rgb.y); col[o + 2] = AQBitmap.byte(rgb.z)
            }
        }
        return FishSkinTextures(albedo: AQBitmap.image(width: W, height: H, rgba: col),
                                normal: normalMap(hgt, W, H, strength: 1.4, wrapV: true))
    }

    /// Species-neutral scale relief (normal map only), for photo skins: rows of shingled scales,
    /// none on the head (u < headU).
    static func scaleNormal(width W: Int = 1024, height H: Int = 512, nu: Float = 38, nv: Float = 28, headU: Float = 0.14,
                            seed: UInt32 = 7) -> CGImage? {
        var hgt = [Float](repeating: 0, count: W * H)
        for py in 0..<H {
            let v = (Float(py) + 0.5) / Float(H)
            for px in 0..<W {
                let u = (Float(px) + 0.5) / Float(W)
                let sk = sstep(headU - 0.03, headU + 0.02, u)
                let s = scale(u: u, v: v, nu: nu, nv: nv)
                let rim = sstep(0.72, 0.98, s.d)
                hgt[py * W + px] = sk * ((1 - s.d * s.d) * 0.8 - rim * 0.5)
                    + (1 - sk) * (AQNoise.fbm(u * 120, v * 80, octaves: 2, seed: seed &+ 9) - 0.5) * 0.15
            }
        }
        return normalMap(hgt, W, H, strength: 2.2, wrapV: true)
    }

    /// Tangent-space normal map from a height field (u along x, v along y).
    static func normalMap(_ h: [Float], _ W: Int, _ H: Int, strength: Float, wrapV: Bool) -> CGImage? {
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H {
            for x in 0..<W {
                let xl = max(0, x - 1), xr = min(W - 1, x + 1)
                let yu = wrapV ? (y - 1 + H) % H : max(0, y - 1), yd = wrapV ? (y + 1) % H : min(H - 1, y + 1)
                let dx = (h[y * W + xr] - h[y * W + xl]) * strength
                let dy = (h[yd * W + x] - h[yu * W + x]) * strength
                let n = simd_normalize(SIMD3<Float>(-dx, -dy, 1))
                let o = (y * W + x) * 4
                px[o] = AQBitmap.byte(n.x * 0.5 + 0.5); px[o + 1] = AQBitmap.byte(n.y * 0.5 + 0.5); px[o + 2] = AQBitmap.byte(n.z * 0.5 + 0.5)
            }
        }
        return AQBitmap.dataImage(width: W, height: H, rgba: px)
    }

    /// A translucent rayed fin (KSK finTexture): u = t along the base, v = r from the base (0) to the
    /// free edge (1). Straight (non-premultiplied) alpha is premultiplied for the CGImage.
    static func fin(_ f: FishFinSpec, size S: Int = 256, seed: UInt32 = 11) -> CGImage? {
        var px = [UInt8](repeating: 0, count: S * S * 4)
        let rays = Float(max(1, f.rays))
        let notch: Float = f.kind == .caudal ? 0.05 : (f.kind == .dorsal || f.kind == .anal ? 0.12 : 0.06)
        let membrane = SIMD3<Float>(0.86, 0.86, 0.83)
        let rayCol = SIMD3<Float>(0.95, 0.95, 0.92)
        for y in 0..<S {
            let r = (Float(y) + 0.5) / Float(S)
            for x in 0..<S {
                let t = (Float(x) + 0.5) / Float(S)
                let ph = (t * rays).truncatingRemainder(dividingBy: 1)
                let dd = abs(ph - 0.5) * 2
                let m = 1 - notch * pow(dd, 1.4)
                let edge = 1 - sstep(m - 0.06, m, r)
                let nz = 0.85 + AQNoise.fbm(t * 24, r * 10, octaves: 3, seed: seed) * 0.3
                var a = (f.baseAlpha + (f.tipAlpha - f.baseAlpha) * pow(r, 0.7)) * edge * nz
                var c = membrane * nz
                // rays: fork past the middle into two thinner branches
                if f.rays > 1 {
                    let fork = sstep(0.4, 0.6, r)
                    let spread = fork * 0.18
                    let dist = min(abs(ph - 0.5 + spread), abs(ph - 0.5 - spread))
                    let w = (0.12 - 0.05 * fork) * (1 - 0.4 * r)
                    let ray = (1 - sstep(w * 0.5, w, dist)) * edge
                    let rayA: Float = f.kind == .pectoral ? 0.1 : 0.62
                    a = a + (rayA * (1 - 0.45 * r) - a) * ray
                    c = c + (rayCol - c) * ray
                    // faint ray joints
                    if ray > 0.3 && Int(r * 40) % 3 == 0 { c *= 0.93 }
                }
                switch f.kind {
                case .caudal:
                    let base = 1 - sstep(0.05, 0.24, r)
                    let red = SIMD3<Float>(0.80, 0.06, 0.07)
                    c = c + (red - c) * base
                    a = a + (0.92 - a) * base * edge
                case .anal:
                    // the white leading ray
                    let lead = (1 - sstep(0.03, 0.09, t)) * edge
                    c = c + (SIMD3<Float>(0.97, 0.97, 0.95) - c) * lead
                    a = a + (0.75 - a) * lead
                case .pectoral:
                    c = c * SIMD3<Float>(1.0, 0.86, 0.84)
                default: break
                }
                let o = (y * S + x) * 4
                let aa = max(0, min(1, a))
                px[o] = AQBitmap.byte(c.x * aa); px[o + 1] = AQBitmap.byte(c.y * aa); px[o + 2] = AQBitmap.byte(c.z * aa)
                px[o + 3] = AQBitmap.byte(aa)
            }
        }
        return AQBitmap.image(width: S, height: S, rgba: px)
    }

    /// The eye: a disc, the outward pole at the centre.
    static func eye(size S: Int = 128, seed: UInt32 = 5) -> CGImage? {
        var px = [UInt8](repeating: 255, count: S * S * 4)
        for y in 0..<S {
            for x in 0..<S {
                let dx = (Float(x) + 0.5) / Float(S) * 2 - 1, dy = (Float(y) + 0.5) / Float(S) * 2 - 1
                let r = sqrt(dx * dx + dy * dy), az = atan2(dy, dx)
                var c: SIMD3<Float>
                if r < 0.18 {
                    c = SIMD3(0.012, 0.012, 0.014)
                } else if r < 0.5 {
                    let t = (r - 0.18) / 0.32
                    let streak = pow(abs(sin(az * 9 + AQNoise.hash(Int32((az * 40).rounded()), 3, seed) * 2)), 10) * 0.35
                    let gold = SIMD3<Float>(0.92, 0.86, 0.62), blue = SIMD3<Float>(0.35, 0.78, 0.92)
                    let up = sstep(0.1, -0.7, dy)   // v down: negative dy is up
                    c = mix3(gold, blue, up * 0.8) * (0.85 + 0.25 * AQNoise.value(az * 6 + 10, t * 4, seed: seed)) * (1 - streak)
                    c *= 1 - (1 - sstep(0, 0.15, t)) * 0.45 - sstep(0.8, 1, t) * 0.5
                } else {
                    let t = sstep(0.5, 0.75, r)
                    c = mix3(SIMD3(0.10, 0.10, 0.09), SIMD3(0.40, 0.40, 0.36), t)
                }
                let o = (y * S + x) * 4
                px[o] = AQBitmap.byte(c.x); px[o + 1] = AQBitmap.byte(c.y); px[o + 2] = AQBitmap.byte(c.z)
            }
        }
        return AQBitmap.image(width: S, height: S, rgba: px)
    }
}
