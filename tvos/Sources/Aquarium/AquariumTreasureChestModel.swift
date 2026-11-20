import Foundation
import SceneKit
import simd

// The treasure chest's model (overnight round): a real sunken wooden chest that has sat in a tank for months.
//
// - Waterlogged oak planks (CC0 `rough_wood` grain, re-coloured dark brown in the shader) with real gaps between
//   them, rounded and chipped edges, a slight unevenness; each plank its own cut of the grain and its own tone.
// - Wrought iron: a band round the rim, corner brackets, two straps over the front and over the barrel lid, ring
//   handles on the ends, domed rivets. CC0 `rust_coarse_01` (pitted rust) with the rust bleeding into the wood below
//   every band and rivet (baked per vertex).
// - Brass lock plate with a keyhole, hasp and back hinges: dark tarnish, worn bright on the raised edges, verdigris.
// - A soft biofilm on everything that faces up (baked mask, fuzzy edge from the grain texture).
// - Inside: a heap of gold coins (bevelled, rimmed) over a bed of coins, cut gems (ruby, emerald, sapphire, amethyst)
//   and a loop of pearls, catching glints when the lid is up.
//
// All geometry is bevelled (rounded boxes whose edges are swept in 45 degree steps, swept profiles for the iron), so
// nothing shows a hard CG edge or faceting at 4K. Every material is physically based: albedo, normal and roughness
// maps, metalness from the shader. One surface modifier (`chestSurface`) serves wood, iron and brass (`aq_cKind`),
// reading per-vertex masks: r tone (wear, interior shade), g biofilm, b rust stain.
//
// Cost: about 60 k triangles (body, lid, iron, brass, the treasure), 10 draw calls (the treasure's three are hidden
// while the lid is shut), three 2048 maps and three 1024 maps (decoded at 1024 on the TV preset).

extension AquariumTreasureChest {

    // MARK: - Masks baked per vertex

    struct Bake {
        let W: Float, Hb: Float, D: Float
        let seed: UInt32
        /// Iron features the rust bleeds from (body-local): vertical straps (x, half width), the rim band (y, half
        /// height) and rivets.
        var straps: [Float] = []
        var strapHalf: Float = 0.55
        var bandY: Float = 0
        var bandHalf: Float = 0.55
        var rivets: [SIMD3<Float>] = []

        func noise(_ p: SIMD3<Float>, _ s: UInt32) -> Float { AQNoise3.value(p, seed: seed &+ s) }

        /// Wood masks at body-local point p with normal n (both body-local).
        func wood(_ p: SIMD3<Float>, _ n: SIMD3<Float>, tone: Float, edge: Float, interior: Bool) -> SIMD4<Float> {
            var r = tone
            // worn, paler edges where the surface has gone soft
            r += edge * 0.18 * (0.4 + 0.6 * noise(p * 1.9, 3))
            // interior faces out of the light
            if interior { r *= 0.42 }
            // darker and wetter toward the gravel line
            r *= 0.72 + 0.28 * aqSmoothstep(1.5, 4.5, p.y)
            // biofilm on what faces up, creeping a little down the outer faces from the top
            let blot = AQNoise3.fbm(p * 0.6, octaves: 3, seed: seed &+ 7)
            var g = aqSmoothstep(0.35, 0.92, n.y) * (0.45 + 0.75 * blot)
            if !interior { g = max(g, (1 - abs(n.y)) * aqSmoothstep(Hb - 2.6, Hb + 0.2, p.y) * aqSmoothstep(0.45, 0.8, blot) * 0.6) }
            if interior { g *= 0.15 }
            // rust stain below and beside the iron
            var b: Float = 0
            let streak = aqSmoothstep(0.35, 0.8, noise(SIMD3(p.x * 3.1, p.y * 0.35, p.z * 3.1), 11))
            if !interior && abs(n.y) < 0.7 {
                for sx in straps {
                    let dx = abs(p.x - sx) - strapHalf
                    if dx > -0.05 && dx < 1.1 { b = max(b, pow(1 - max(0, dx) / 1.1, 2) * (0.35 + 0.65 * streak)) }
                }
                let dy = (bandY - bandHalf) - p.y
                if dy > -0.05 && dy < 2.6 { b = max(b, pow(1 - max(0, dy) / 2.6, 1.4) * (0.3 + 0.7 * streak)) }
                for rv in rivets where abs(p.x - rv.x) < 0.5 && abs(p.z - rv.z) < 0.6 && p.y < rv.y && p.y > rv.y - 1.6 {
                    let k = (1 - abs(p.x - rv.x) / 0.5) * (1 - (rv.y - p.y) / 1.6)
                    b = max(b, k * 0.9)
                }
            }
            return SIMD4(min(1, r), min(1, g), min(1, b), 1)
        }

        func metal(_ p: SIMD3<Float>, _ n: SIMD3<Float>, edge: Float, tone: Float) -> SIMD4<Float> {
            let r = min(1, tone + edge * 0.35 * (0.5 + 0.5 * noise(p * 2.5, 21)))
            let blot = AQNoise3.fbm(p * 0.7 + 3, octaves: 3, seed: seed &+ 23)
            let g = aqSmoothstep(0.4, 0.95, n.y) * (0.35 + 0.7 * blot)
            return SIMD4(r * (0.72 + 0.28 * aqSmoothstep(1.5, 4.5, p.y)), g, 0, 1)
        }
    }

    // MARK: - Geometry helpers

    /// Sample coordinates across one face of a rounded box along one axis: the 45 degree half of each rounded edge in
    /// `seg` even angle steps, the flat middle every `step` cm.
    static func roundSamples(half h: Float, radius r: Float, step: Float, seg: Int) -> [Float] {
        let flat = max(0, h - r)
        var s = [Float]()
        for k in 0...seg { s.append(-flat - r * tan(Float.pi / 4 * Float(seg - k) / Float(seg))) }
        let n = max(1, Int((2 * flat / step).rounded()))
        for k in 1..<n { s.append(-flat + 2 * flat * Float(k) / Float(n)) }
        for k in 0...seg { s.append(flat + r * tan(Float.pi / 4 * Float(k) / Float(seg))) }
        return s
    }

    /// A box with rounded (bevelled) edges and corners, in the frame (`centre`, `axes`), with per-vertex uv and
    /// colour from closures that get the box-local point and normal, the edge amount (0 flat ... 1 on the edge) and
    /// a displacement inward along the normal (wear, chips). Normals are recomputed from the displaced surface.
    static func roundedBox(_ m: inout AQMesh, centre: SIMD3<Float>, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), half: SIMD3<Float>,
                           radius: Float, step: Float = 0.8, seg: Int = 3,
                           uv: (SIMD3<Float>, SIMD3<Float>) -> SIMD2<Float>,
                           colour: (SIMD3<Float>, SIMD3<Float>, Float) -> SIMD4<Float>,
                           displace: ((SIMD3<Float>, SIMD3<Float>, Float) -> Float)? = nil) {
        let r = min(radius, half.x * 0.95, half.y * 0.95, half.z * 0.95)
        let A = [axes.0, axes.1, axes.2]
        let inner = half - SIMD3(repeating: r)
        var piece = AQMesh()
        var locals: [SIMD3<Float>] = [], lnorm: [SIMD3<Float>] = [], edges: [Float] = []
        for (ai, s) in [(0, Float(1)), (0, -1), (1, 1), (1, -1), (2, 1), (2, -1)] {
            let u = (ai + 1) % 3, v = (ai + 2) % 3
            let su = roundSamples(half: half[u], radius: r, step: step, seg: seg)
            let sv = roundSamples(half: half[v], radius: r, step: step, seg: seg)
            let base = UInt32(piece.vertexCount)
            for j in 0..<sv.count { for i in 0..<su.count {
                var q = SIMD3<Float>(repeating: 0)
                q[ai] = s * half[ai]; q[u] = su[i]; q[v] = sv[j] * s
                let c = simd_clamp(q, -inner, inner)
                let dq = q - c
                let len = simd_length(dq)
                let nl = len > 1e-6 ? dq / len : SIMD3<Float>(repeating: 0)
                var p = c + nl * r
                // edge amount: how far round the bevel (0 on the flat, 1 at 45 degrees)
                var offAxes: Float = 0
                for k in 0..<3 where k != ai { offAxes = max(offAxes, abs(dq[k]) / r) }
                let e = min(1, offAxes * 1.4)
                if let dsp = displace { p -= nl * dsp(p, nl, e) }
                locals.append(p); lnorm.append(nl); edges.append(e)
                piece.add(centre + A[0] * p.x + A[1] * p.y + A[2] * p.z, .zero, uv(p, nl), SIMD4(1, 1, 1, 1))
            } }
            let nu = su.count
            for j in 0..<(sv.count - 1) { for i in 0..<(nu - 1) {
                let a = base + UInt32(j * nu + i)
                piece.quad(a, a + 1, a + UInt32(nu), a + UInt32(nu + 1))
            } }
        }
        piece.recomputeNormals()
        // colour from the local frame (masks need the local normal)
        for k in 0..<piece.vertexCount {
            let wn = piece.nrm[k]
            let ln = SIMD3(simd_dot(wn, A[0]), simd_dot(wn, A[1]), simd_dot(wn, A[2]))
            piece.col[k] = colour(locals[k], simd_length(ln) > 0.1 ? simd_normalize(ln) : lnorm[k], edges[k])
        }
        m.append(piece)
    }

    /// Sweep a rounded-rectangle profile (width along the surface, thickness off it) along a path with a given
    /// "up" (off the surface) per point. Smooth normals round the profile, flat end caps unless closed.
    static func sweep(_ m: inout AQMesh, path: [SIMD3<Float>], up: [SIMD3<Float>], width: Float, thick: Float, corner: Float,
                      closed: Bool = false, uvScale: Float, colour: (SIMD3<Float>, SIMD3<Float>, Float) -> SIMD4<Float>) {
        guard path.count >= 2 else { return }
        // the profile, centred on the surface side: (across, off) points with normals
        var prof: [(SIMD2<Float>, SIMD2<Float>, Float)] = []   // point, normal, edge amount
        let hw = width / 2, rc = min(corner, hw * 0.9, thick * 0.45)
        let corners: [(SIMD2<Float>, Float)] = [(SIMD2(hw - rc, thick - rc), 0), (SIMD2(-hw + rc, thick - rc), Float.pi / 2),
                                                 (SIMD2(-hw + rc, rc), Float.pi), (SIMD2(hw - rc, rc), 1.5 * Float.pi)]
        for (c, a0) in corners {
            for k in 0...3 {
                let a = a0 + Float.pi / 2 * Float(k) / 3
                let nn = SIMD2(cos(a), sin(a))
                prof.append((c + nn * rc, nn, (k == 0 || k == 3) ? 0.4 : 1))
            }
        }
        let np = prof.count
        let base = UInt32(m.vertexCount)
        var along: Float = 0
        let n = path.count
        for i in 0..<n {
            if i > 0 { along += simd_length(path[i] - path[i - 1]) }
            let a = path[closed ? (i - 1 + n) % n : max(0, i - 1)], b = path[closed ? (i + 1) % n : min(n - 1, i + 1)]
            let T = simd_normalize(b - a)
            var U = up[i] - T * simd_dot(up[i], T); U = simd_normalize(U)
            let B = simd_cross(T, U)
            for (k, pr) in prof.enumerated() {
                let p = path[i] + B * pr.0.x + U * pr.0.y
                let nn = simd_normalize(B * pr.1.x + U * pr.1.y)
                m.add(p, nn, SIMD2(along / uvScale, Float(k) / Float(np) * width / uvScale), colour(p, nn, pr.2))
            }
        }
        let rows = closed ? n : n - 1
        for i in 0..<rows {
            let i1 = (i + 1) % n
            for k in 0..<np {
                let k1 = (k + 1) % np
                let a = base + UInt32(i * np + k), b = base + UInt32(i * np + k1)
                let c = base + UInt32(i1 * np + k), d = base + UInt32(i1 * np + k1)
                m.quad(a, c, b, d)   // outward: (along the path) x (round the profile)
            }
        }
        if !closed {
            for (i, sgn) in [(0, Float(-1)), (n - 1, 1)] {
                let a = path[max(0, i - 1)], b = path[min(n - 1, i + 1)]
                let T = simd_normalize(b - a) * sgn
                let cb = UInt32(m.vertexCount)
                var ctr = SIMD3<Float>(repeating: 0)
                for k in 0..<np { ctr += m.pos[Int(base) + i * np + k] }
                ctr /= Float(np)
                m.add(ctr, T, SIMD2(0, 0), colour(ctr, T, 0.6))
                for k in 0..<np { let p = m.pos[Int(base) + i * np + k]; m.add(p, T, SIMD2(0, 0), colour(p, T, 1)) }
                for k in 0..<np {
                    let k1 = (k + 1) % np
                    if sgn > 0 { m.tri(cb, cb + 1 + UInt32(k1), cb + 1 + UInt32(k)) } else { m.tri(cb, cb + 1 + UInt32(k), cb + 1 + UInt32(k1)) }
                }
            }
        }
    }

    /// A domed rivet head on a surface.
    static func dome(_ m: inout AQMesh, centre: SIMD3<Float>, normal: SIMD3<Float>, radius: Float, height: Float, colour: SIMD4<Float>) {
        let t1 = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let t2 = simd_cross(normal, t1)
        let segs = 10, rings = 4
        let base = UInt32(m.vertexCount)
        for j in 0...rings {
            let th = Float(j) / Float(rings) * Float.pi / 2
            for i in 0...segs {
                let ph = Float(i) / Float(segs) * 2 * Float.pi
                let dir = t1 * cos(ph) + t2 * sin(ph)
                let p = centre + dir * (radius * cos(th)) + normal * (height * sin(th)) - normal * 0.03
                let nn = simd_normalize(dir * cos(th) * height + normal * sin(th) * radius)
                m.add(p, nn, SIMD2(Float(i) / Float(segs), Float(j) / Float(rings)), colour)
            }
        }
        for j in 0..<rings { for i in 0..<segs {
            let a = base + UInt32(j * (segs + 1) + i)
            m.quad(a, a + 1, a + UInt32(segs + 1), a + UInt32(segs + 2))
        } }
    }

    /// A flat plate with a chamfered rim, extruded from a convex outline in the (x, y) of a frame.
    static func chamferedPlate(_ m: inout AQMesh, outline: [SIMD2<Float>], frame: (o: SIMD3<Float>, x: SIMD3<Float>, y: SIMD3<Float>, z: SIMD3<Float>),
                               thick: Float, chamfer: Float, uvScale: Float, colour: (SIMD3<Float>, SIMD3<Float>, Float) -> SIMD4<Float>) {
        let n = outline.count
        var ctr = SIMD2<Float>(0, 0); for p in outline { ctr += p }; ctr /= Float(n)
        func W(_ p: SIMD2<Float>, _ z: Float) -> SIMD3<Float> { frame.o + frame.x * p.x + frame.y * p.y + frame.z * z }
        // outward 2D normal at each outline vertex (average of its edges)
        var vn = [SIMD2<Float>]()
        for i in 0..<n {
            let a = outline[(i - 1 + n) % n], b = outline[i], c = outline[(i + 1) % n]
            let e1 = simd_normalize(b - a), e2 = simd_normalize(c - b)
            vn.append(simd_normalize(SIMD2(e1.y, -e1.x) + SIMD2(e2.y, -e2.x)))
        }
        let inset = outline.enumerated().map { $0.element - vn[$0.offset] * chamfer }
        let hz = thick / 2
        for sgn: Float in [1, -1] {
            let nz = frame.z * sgn
            let c0 = UInt32(m.vertexCount)
            let cw = W(ctr, sgn * hz)
            m.add(cw, nz, (ctr) / uvScale, colour(cw, nz, 0))
            for p in inset { let w = W(p, sgn * hz); m.add(w, nz, p / uvScale, colour(w, nz, 0)) }
            for i in 0..<n {
                let a = c0 + 1 + UInt32(i), b = c0 + 1 + UInt32((i + 1) % n)
                if sgn > 0 { m.tri(c0, a, b) } else { m.tri(c0, b, a) }
            }
        }
        // chamfers and the side band: rings inset(+), outer(+), outer(-), inset(-)
        let ringsZ: [(Bool, Float)] = [(true, hz), (false, hz - chamfer), (false, -hz + chamfer), (true, -hz)]
        let ringNormal: [Float] = [0.7, 0.0, 0.0, -0.7]
        let rb = UInt32(m.vertexCount)
        for (ri, rz) in ringsZ.enumerated() {
            for i in 0..<n {
                let p = rz.0 ? inset[i] : outline[i]
                let w = W(p, rz.1)
                let side = frame.x * vn[i].x + frame.y * vn[i].y
                let nn = simd_normalize(side * (1 - abs(ringNormal[ri]) * 0.6) + frame.z * ringNormal[ri])
                m.add(w, nn, SIMD2(Float(i) * 0.3, rz.1) / uvScale, colour(w, nn, rz.0 ? 0.6 : 1))
            }
        }
        for ri in 0..<3 { for i in 0..<n {
            let i1 = (i + 1) % n
            let a = rb + UInt32(ri * n + i), b = rb + UInt32(ri * n + i1)
            let c = rb + UInt32((ri + 1) * n + i), d = rb + UInt32((ri + 1) * n + i1)
            m.quad(a, c, b, d)
        } }
    }

    /// A gold coin: a bevelled disc with a raised rim and a sunken field, smooth round, crisp along the profile.
    static func coin(_ m: inout AQMesh, centre: SIMD3<Float>, normal: SIMD3<Float>, radius R: Float, thick: Float, colour: SIMD4<Float>, spin: Float) {
        let t1r = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let t2r = simd_cross(normal, t1r)
        let t1 = t1r * cos(spin) + t2r * sin(spin), t2 = simd_cross(normal, t1)
        let h = thick / 2
        // profile (radius, height) from the centre of the top over the edge to the centre of the bottom
        let prof: [SIMD2<Float>] = [SIMD2(0, h - 0.012), SIMD2(R * 0.74, h - 0.012), SIMD2(R * 0.80, h + 0.008), SIMD2(R * 0.92, h + 0.008),
                                    SIMD2(R, h - 0.025), SIMD2(R, -h + 0.025), SIMD2(R * 0.92, -h - 0.008), SIMD2(R * 0.80, -h - 0.008),
                                    SIMD2(R * 0.74, -h + 0.012), SIMD2(0, -h + 0.012)]
        let sides = 18
        for s in 0..<(prof.count - 1) {
            let a = prof[s], b = prof[s + 1]
            let d = b - a
            let n2 = simd_normalize(SIMD2(d.y, -d.x))   // outward (right of the direction of travel)
            let base = UInt32(m.vertexCount)
            for k in 0...sides {
                let ang = Float(k) / Float(sides) * 2 * Float.pi
                let rd = t1 * cos(ang) + t2 * sin(ang)
                let nn = simd_normalize(rd * n2.x + normal * n2.y)
                m.add(centre + rd * a.x + normal * a.y, nn, SIMD2(0.5, 0.5), colour)
                m.add(centre + rd * b.x + normal * b.y, nn, SIMD2(0.5, 0.5), colour)
            }
            for k in 0..<sides {
                let q = base + UInt32(k * 2)
                m.quad(q, q + 2, q + 1, q + 3)
            }
        }
    }

    /// A round brilliant-cut gem, flat-shaded facets.
    static func gem(_ m: inout AQMesh, centre: SIMD3<Float>, up: SIMD3<Float>, radius g: Float, colour: SIMD4<Float>, spin: Float) {
        let t1r = simd_normalize(simd_cross(up, abs(up.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let t2r = simd_cross(up, t1r)
        let t1 = t1r * cos(spin) + t2r * sin(spin), t2 = simd_cross(up, t1)
        func ring(_ r: Float, _ y: Float, _ k: Int, _ n: Int, _ off: Float) -> SIMD3<Float> {
            let a = (Float(k) + off) / Float(n) * 2 * Float.pi
            return centre + (t1 * cos(a) + t2 * sin(a)) * r + up * y
        }
        func tri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
            var n = simd_normalize(simd_cross(b - a, c - a))
            let flip = simd_dot(n, (a + b + c) / 3 - centre) < 0
            if flip { n = -n }
            let i = m.add(a, n, SIMD2(0, 0), colour); m.add(b, n, SIMD2(0, 0), colour); m.add(c, n, SIMD2(0, 0), colour)
            if flip { m.tri(i, i + 2, i + 1) } else { m.tri(i, i + 1, i + 2) }
        }
        let tableR = g * 0.56, tableY = g * 0.36, culet = centre - up * g * 0.86
        let tc = centre + up * tableY
        for k in 0..<8 {
            let a = ring(tableR, tableY, k, 8, 0), b = ring(tableR, tableY, k + 1, 8, 0)
            tri(tc, a, b)
            let g0 = ring(g, 0, 2 * k, 16, -0.5), g1 = ring(g, 0, 2 * k + 1, 16, -0.5), g2 = ring(g, 0, 2 * k + 2, 16, -0.5)
            tri(a, g0, g1); tri(a, g1, b); tri(b, g1, g2)
        }
        for k in 0..<16 {
            let a = ring(g, 0, k, 16, -0.5), b = ring(g, 0, k + 1, 16, -0.5)
            let mid = ring(g * 0.5, -g * 0.45, k, 16, 0)
            tri(a, b, mid); tri(a, mid, culet); tri(mid, b, culet)
        }
    }

    // MARK: - Materials

    /// Wood (0), wrought iron (1), brass (2).
    static func chestMaterial(kind: Int, medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AquariumWater.white1x1()   // texcoords for the modifier; the vertex masks multiply in
        let name = kind == 0 ? "wood" : "iron"
        let alb = AquariumAssets.image("textures/chest_\(name)_albedo.jpg")
        let fallback: Any = AQBitmap.image(width: 1, height: 1, rgba: [128, 110, 90, 255]) as Any
        let pa = SCNMaterialProperty(contents: alb.map { $0 as Any } ?? fallback)
        pa.wrapS = .repeat; pa.wrapT = .repeat; pa.mipFilter = .linear; pa.maxAnisotropy = 8
        m.setValue(pa, forKey: "aq_cAlb")
        if let n = AquariumAssets.image("textures/chest_\(name)_normal.jpg") {
            m.normal.contents = n
            m.normal.intensity = kind == 0 ? 1.1 : (kind == 1 ? 1.0 : 0.55)
        }
        if let r = AquariumAssets.image("textures/chest_\(name)_rough.jpg") { m.roughness.contents = r } else { m.roughness.contents = NSNumber(value: 0.8) }
        m.metalness.contents = NSNumber(value: 0)
        for p in [m.diffuse, m.normal, m.roughness] { p.wrapS = .repeat; p.wrapT = .repeat; p.mipFilter = .linear; p.maxAnisotropy = 8 }
        m.isDoubleSided = false
        medium.apply(to: m, extra: [.surface: chestSurface])
        m.setValue(NSNumber(value: kind), forKey: "aq_cKind")
        return m
    }

    static let chestSurface = """
    #pragma arguments
    texture2d<float> aq_cAlb;
    float aq_cKind;

    #pragma body
    constexpr sampler cs(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float4 vm = _surface.diffuse;
    float tone = 0.25 + 1.5 * vm.r;
    float alg = vm.g, stain = vm.b;
    float2 uv = _surface.diffuseTexcoord;
    float3 tx = aq_cAlb.sample(cs, uv).rgb;
    float lum = dot(tx, float3(0.299, 0.587, 0.114));
    float3 c;
    float rough = _surface.roughness;
    float metal = 0.0;
    if (aq_cKind < 0.5) {
        // months under water: the weathered grey grain gone dark oak brown, the grain's own variation kept
        c = mix(float3(0.030, 0.020, 0.012), float3(0.30, 0.205, 0.12), saturate(pow(lum, 1.2) * 1.55));
        c *= mix(float3(1.0), tx / max(lum, 0.03), 0.22);
        c *= tone;
        c = mix(c, c * float3(0.70, 0.36, 0.20) + float3(0.025, 0.008, 0.0), stain);
        rough = mix(rough, 0.92, 0.35);
    } else if (aq_cKind < 1.5) {
        // wrought iron: the pitted rust darker and browner under water, bare dark metal in the pits
        c = tx * float3(0.62, 0.48, 0.40) * tone;
        float bare = 1.0 - smoothstep(0.10, 0.28, lum);
        c = mix(c, float3(0.05, 0.045, 0.04), bare * 0.6);
        metal = bare * 0.55;
        rough = mix(rough, 0.55, bare * 0.5);
    } else {
        // brass: dark tarnish, rubbed bright on the raised edges, verdigris where the water sits
        float n1 = aq_cAlb.sample(cs, uv * 0.61 + 0.17).r;
        float n2 = aq_cAlb.sample(cs, uv * 1.7 + 0.53).g;
        float wear = saturate((tone - 0.95) * 2.2);
        c = mix(float3(0.10, 0.07, 0.035), float3(0.62, 0.47, 0.22), saturate(wear * 0.7 + 0.12 * n2));
        float verd = smoothstep(0.38, 0.58, n1 * 0.85 + alg * 0.4 + (1.0 - wear) * 0.2);
        c = mix(c, float3(0.16, 0.30, 0.25) * (0.6 + 0.6 * n2), verd);
        metal = mix(0.85, 0.0, verd);
        rough = mix(mix(0.5, 0.3, wear), 0.88, verd);
    }
    // the biofilm on what faces up: soft, olive to brown-green, fuzzy at its edge
    float fz = aq_cAlb.sample(cs, uv * 2.3 + 0.41).r;
    float a = smoothstep(0.30, 0.85, alg * (0.45 + 1.0 * fz));
    float3 film = mix(float3(0.055, 0.065, 0.028), float3(0.12, 0.11, 0.06), fz);
    c = mix(c, film, a * 0.75);
    rough = mix(rough, 0.95, a);
    metal *= 1.0 - a;
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = rough;
    _surface.metalness = metal;
    """

    /// The treasure's fragment: glints that come and go as the light moves (coins), fire in the facets (gems), both
    /// only while the lid is up (`aq_glint`), then the water.
    static let treasureFragment: String = [AQShaders.mediumFunctions, "#pragma arguments", AQShaders.mediumArguments, "float aq_glint;", "float aq_gem;",
                                           "#pragma body", AQShaders.worldPos, """
    float gT = scn_frame.time;
    float gl = dot(_output.color.rgb, float3(0.3333));
    if (aq_gem > 0.5) {
        // light caught inside the stone: a facet flares now and then, the body glows its colour
        float3 nn = normalize(_surface.normal);
        float hsh = fract(sin(dot(floor(nn * 9.0), float3(12.9898, 78.233, 37.719))) * 43758.5453);
        float fl = pow(saturate(sin(gT * (0.7 + hsh * 1.3) + hsh * 40.0)), 18.0);
        _output.color.rgb += _surface.diffuse.rgb * (0.22 + 0.5 * saturate(gl * 4.0)) * aq_glint + float3(1.0) * fl * 1.6 * aq_glint;
    } else {
        float3 cell = floor(aq_wp * float3(2.6, 3.4, 2.6));
        float hsh = fract(sin(dot(cell, float3(12.9898, 78.233, 37.719))) * 43758.5453);
        float sp = pow(saturate(sin(gT * (0.9 + hsh * 1.6) + hsh * 60.0)), 28.0);
        _output.color.rgb += float3(1.0, 0.86, 0.55) * sp * saturate(gl * 2.5) * 3.0 * aq_glint;
        // the light bouncing round inside the pile (a metal lit only by the dark tank reads grey)
        _output.color.rgb += _surface.diffuse.rgb * float3(0.09, 0.065, 0.03) * aq_glint;
    }
    _output.color.rgb = aq_medium(_output.color.rgb, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    """].joined(separator: "\n")

    // MARK: - Build

    struct Parts {
        var wood = AQMesh(), iron = AQMesh(), brass = AQMesh()
        var lidWood = AQMesh(), lidIron = AQMesh(), lidBrass = AQMesh()
        var gold = AQMesh(), gems = AQMesh(), pearls = AQMesh()
        var hinge = SIMD3<Float>(0, 0, 0)
    }

    /// Build every mesh, body-local cm (the chest's node scales them).
    func buildParts(seed rnd: AquariumRandom) -> Parts {
        let W = size.x, Hb = size.y, D = size.z
        var P = Parts()
        var cr = rnd.fork("colour")
        var bake = Bake(W: W, Hb: Hb, D: D, seed: UInt32(truncatingIfNeeded: cr.next()))
        let t: Float = 0.8, gap: Float = 0.13
        let strapX: [Float] = [-W * 0.3, W * 0.3]
        bake.straps = strapX
        bake.strapHalf = 0.55
        bake.bandY = Hb - 0.75
        bake.bandHalf = 0.55
        // rivet positions first (the rust under them is baked into the wood)
        var rivets: [(SIMD3<Float>, SIMD3<Float>)] = []
        for sx in strapX { for sy in stride(from: Float(2.6), through: Hb - 2.0, by: 1.75) {
            rivets.append((SIMD3(sx, sy, D / 2 + 0.17), SIMD3(0, 0, 1)))
            rivets.append((SIMD3(sx, sy, -D / 2 - 0.17), SIMD3(0, 0, -1)))
        } }
        for xs in [Float(-1), 1] { for zs in [Float(-1), 1] { for sy in stride(from: Float(3.0), through: Hb - 1.6, by: 2.0) {
            rivets.append((SIMD3(xs * (W / 2 - 0.6), sy, zs * (D / 2 + 0.17)), SIMD3(0, 0, zs)))
            rivets.append((SIMD3(xs * (W / 2 + 0.17), sy, zs * (D / 2 - 0.6)), SIMD3(xs, 0, 0)))
        } } }
        for k in 0..<9 {
            let x = -W / 2 + 1.2 + (W - 2.4) * Float(k) / 8
            rivets.append((SIMD3(x, Hb - 0.75, D / 2 + 0.26), SIMD3(0, 0, 1)))
            rivets.append((SIMD3(x, Hb - 0.75, -D / 2 - 0.26), SIMD3(0, 0, -1)))
        }
        bake.rivets = rivets.map { $0.0 }
        let B = bake
        let wear: (SIMD3<Float>, SIMD3<Float>, Float) -> Float = { p, _, e in
            let n = AQNoise3.value(p * 1.7, seed: B.seed &+ 31)
            let fine = AQNoise3.value(p * 5.3, seed: B.seed &+ 37)
            return e * (0.03 + 0.11 * aqSmoothstep(0.5, 0.82, n) + 0.025 * fine) + (AQNoise3.value(p * 0.9, seed: B.seed &+ 41) - 0.5) * 0.05
        }
        let X = SIMD3<Float>(1, 0, 0), Y = SIMD3<Float>(0, 1, 0), Z = SIMD3<Float>(0, 0, 1)
        let uvS: Float = 1.0 / 38

        // body planks: three to a wall, gaps between them, each its own cut of the grain and tone
        for k in 0..<3 {
            let y0 = Float(k) * Hb / 3 + gap / 2, h = Hb / 3 - gap
            for zs in [Float(1), -1] {
                let tone = cr.range(0.42, 0.58)
                let off = SIMD2(cr.unit(), cr.unit())
                let ctr = SIMD3(0, y0 + h / 2, zs * (D / 2 - t / 2))
                AquariumTreasureChest.roundedBox(&P.wood, centre: ctr, axes: (X, Y, Z), half: SIMD3(W / 2, h / 2, t / 2), radius: 0.16,
                    uv: { p, n in abs(n.x) > 0.7 ? SIMD2(p.y, p.z) * uvS * 2 + off : SIMD2(p.y + p.z, p.x) * uvS + off },
                    colour: { p, n, e in B.wood(p + ctr, n, tone: tone, edge: e, interior: n.z * zs < -0.6) },
                    displace: wear)
            }
            for xs in [Float(1), -1] {
                let tone = cr.range(0.42, 0.58)
                let off = SIMD2(cr.unit(), cr.unit())
                let ctr = SIMD3(xs * (W / 2 - t / 2), y0 + h / 2, 0)
                AquariumTreasureChest.roundedBox(&P.wood, centre: ctr, axes: (X, Y, Z), half: SIMD3(t / 2, h / 2, D / 2 - t - 0.03), radius: 0.16,
                    uv: { p, n in abs(n.z) > 0.7 ? SIMD2(p.x, p.y) * uvS * 2 + off : SIMD2(p.y + p.x, p.z) * uvS + off },
                    colour: { p, n, e in B.wood(p + ctr, n, tone: tone, edge: e, interior: n.x * xs < -0.6) },
                    displace: wear)
            }
        }
        // the floor (seen when open)
        do {
            let ctr = SIMD3<Float>(0, t / 2, 0)
            AquariumTreasureChest.roundedBox(&P.wood, centre: ctr, axes: (X, Y, Z), half: SIMD3(W / 2 - t, t / 2, D / 2 - t), radius: 0.1, step: 2,
                uv: { p, _ in SIMD2(p.z, p.x) * uvS }, colour: { p, n, e in B.wood(p + ctr, n, tone: 0.4, edge: e, interior: true) })
        }

        // wrought iron: the rim band, corner brackets, front and back straps
        let ironCol: (SIMD3<Float>, SIMD3<Float>, Float) -> SIMD4<Float> = { p, n, e in B.metal(p, n, edge: e, tone: 0.5) }
        do {
            var path: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = []
            let ex = W / 2 + 0.02, ez = D / 2 + 0.02, rc: Float = 0.3
            let cs: [(SIMD2<Float>, Float)] = [(SIMD2(ex - rc, ez - rc), 0), (SIMD2(-ex + rc, ez - rc), Float.pi / 2),
                                               (SIMD2(-ex + rc, -ez + rc), Float.pi), (SIMD2(ex - rc, -ez + rc), 1.5 * Float.pi)]
            // round the corners in turn (front-right from +x to +z, front-left, back-left, back-right); "up" is outward,
            // so the band's width stands vertical on the planks
            for (c, a0) in cs {
                for k in 0...4 {
                    let a = a0 + Float.pi / 2 * Float(k) / 4
                    let d2 = SIMD2<Float>(cos(a), sin(a))
                    path.append(SIMD3(c.x + d2.x * rc, Hb - 0.75, c.y + d2.y * rc))
                    ups.append(SIMD3(d2.x, 0, d2.y))
                }
            }
            AquariumTreasureChest.sweep(&P.iron, path: path, up: ups, width: 1.1, thick: 0.2, corner: 0.07, closed: true, uvScale: 12, colour: ironCol)
        }
        for xs in [Float(-1), 1] { for zs in [Float(-1), 1] {
            // an L of two plates up each corner
            let c1 = SIMD3(xs * (W / 2 - 0.62), Hb / 2 + 0.6, zs * (D / 2 + 0.07))
            AquariumTreasureChest.roundedBox(&P.iron, centre: c1, axes: (X, Y, Z), half: SIMD3(0.72, Hb / 2 - 0.6, 0.1), radius: 0.07, step: 1.2, seg: 2,
                uv: { p, _ in SIMD2(p.x, p.y) / 12 + 0.3 }, colour: { p, n, e in B.metal(p + c1, n, edge: e, tone: 0.48) })
            let c2 = SIMD3(xs * (W / 2 + 0.07), Hb / 2 + 0.6, zs * (D / 2 - 0.62))
            AquariumTreasureChest.roundedBox(&P.iron, centre: c2, axes: (X, Y, Z), half: SIMD3(0.1, Hb / 2 - 0.6, 0.72), radius: 0.07, step: 1.2, seg: 2,
                uv: { p, _ in SIMD2(p.z, p.y) / 12 + 0.6 }, colour: { p, n, e in B.metal(p + c2, n, edge: e, tone: 0.48) })
        } }
        for sx in strapX { for zs in [Float(1), -1] {
            let c = SIMD3(sx, (Hb - 1.3) / 2 + 0.3, zs * (D / 2 + 0.07))
            AquariumTreasureChest.roundedBox(&P.iron, centre: c, axes: (X, Y, Z), half: SIMD3(0.55, (Hb - 1.3) / 2, 0.1), radius: 0.07, step: 1.2, seg: 2,
                uv: { p, _ in SIMD2(p.x, p.y) / 12 + SIMD2(sx, zs) * 0.1 }, colour: { p, n, e in B.metal(p + c, n, edge: e, tone: 0.5) })
        } }
        for (p, n) in rivets {
            AquariumTreasureChest.dome(&P.iron, centre: p, normal: n, radius: 0.17, height: 0.12, colour: B.metal(p, n, edge: 0.8, tone: 0.55))
        }
        // ring handles on the ends: a staple plate and an iron ring hanging from it, tilted out a little
        for xs in [Float(-1), 1] {
            let pc = SIMD3(xs * (W / 2 + 0.06), Hb * 0.6, 0)
            AquariumTreasureChest.roundedBox(&P.iron, centre: pc, axes: (X, Y, Z), half: SIMD3(0.09, 0.55, 1.1), radius: 0.06, step: 1, seg: 2,
                uv: { p, _ in SIMD2(p.z, p.y) / 12 }, colour: { p, n, e in B.metal(p + pc, n, edge: e, tone: 0.5) })
            for zs in [Float(-0.75), 0.75] {
                AquariumTreasureChest.dome(&P.iron, centre: pc + SIMD3(xs * 0.09, 0, zs), normal: SIMD3(xs, 0, 0), radius: 0.15, height: 0.1,
                                           colour: B.metal(pc, X * xs, edge: 0.8, tone: 0.55))
            }
            var ring: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = []
            let tilt: Float = 0.32, rr: Float = 1.05
            let hang = pc + SIMD3(xs * 0.28, -0.25, 0)
            for k in 0..<28 {
                let a = Float(k) / 28 * 2 * Float.pi
                // a circle in the (y, z) plane, its bottom swung out from the end
                let local = SIMD3<Float>(0, -rr + rr * cos(a), rr * sin(a))
                let swung = SIMD3(xs * (-local.y) * sin(tilt), local.y * cos(tilt), local.z)
                ring.append(hang + swung)
                ups.append(simd_normalize(SIMD3(xs * (-cos(a)) * sin(tilt), cos(a) * cos(tilt), sin(a))))
            }
            AquariumTreasureChest.sweep(&P.iron, path: ring, up: ups, width: 0.26, thick: 0.26, corner: 0.12, closed: true, uvScale: 12, colour: ironCol)
        }

        // brass: the lock plate with its keyhole, the back hinge leaves and knuckles
        let brassCol: (SIMD3<Float>, SIMD3<Float>, Float) -> SIMD4<Float> = { p, n, e in B.metal(p, n, edge: e, tone: 0.5) }
        do {
            // a shield: flat top, the sides curving in to a point at the bottom (counter-clockwise)
            let outline: [SIMD2<Float>] = [SIMD2(1.25, 0.9), SIMD2(-1.25, 0.9), SIMD2(-1.3, -0.2), SIMD2(-1.05, -1.05), SIMD2(-0.55, -1.55),
                                           SIMD2(0, -1.8), SIMD2(0.55, -1.55), SIMD2(1.05, -1.05), SIMD2(1.3, -0.2)]
            let o = SIMD3<Float>(0, Hb - 2.6, D / 2 + 0.11)   // under the rim band
            AquariumTreasureChest.chamferedPlate(&P.brass, outline: outline, frame: (o, X, Y, Z), thick: 0.16, chamfer: 0.07, uvScale: 10,
                                                 colour: { p, n, e in B.metal(p, n, edge: e, tone: 0.5) })
            // the keyhole: a dark round and its slot, sunk into the plate
            let dark = SIMD4<Float>(0.0, 0, 0, 1)
            var kh = [SIMD2<Float>]()
            for k in 0..<14 { let a = Float(k) / 14 * 2 * Float.pi; kh.append(SIMD2(cos(a), sin(a)) * 0.24) }
            AquariumTreasureChest.chamferedPlate(&P.brass, outline: kh, frame: (o + SIMD3(0, -0.35, 0.075), X, Y, Z), thick: 0.02, chamfer: 0.005, uvScale: 10,
                                                 colour: { _, _, _ in dark })
            AquariumTreasureChest.chamferedPlate(&P.brass, outline: [SIMD2(0.1, 0), SIMD2(-0.1, 0), SIMD2(-0.16, -0.62), SIMD2(0.16, -0.62)],
                                                 frame: (o + SIMD3(0, -0.4, 0.075), X, Y, Z), thick: 0.02, chamfer: 0.005, uvScale: 10, colour: { _, _, _ in dark })
            for (dx, dy) in [(Float(-0.85), Float(0.55)), (0.85, 0.55), (0, -1.3)] {
                AquariumTreasureChest.dome(&P.brass, centre: o + SIMD3(dx, dy, 0.08), normal: Z, radius: 0.13, height: 0.09, colour: B.metal(o, Z, edge: 1, tone: 0.62))
            }
        }
        for hx in [-W * 0.27, W * 0.27] {
            let c = SIMD3(hx, Hb - 1.2, -D / 2 - 0.08)
            AquariumTreasureChest.roundedBox(&P.brass, centre: c, axes: (X, Y, Z), half: SIMD3(0.55, 1.15, 0.08), radius: 0.06, step: 1, seg: 2,
                uv: { p, _ in SIMD2(p.x, p.y) / 10 + hx * 0.05 }, colour: { p, n, e in brassCol(p + c, n, e) })
            // the knuckle on the hinge line
            AquariumTreasureChest.sweep(&P.brass, path: [SIMD3(hx - 0.75, Hb, -D / 2 - 0.12), SIMD3(hx, Hb, -D / 2 - 0.12), SIMD3(hx + 0.75, Hb, -D / 2 - 0.12)],
                                        up: Array(repeating: SIMD3<Float>(0, 0, -1), count: 3), width: 0.5, thick: 0.5, corner: 0.24, uvScale: 10, colour: brassCol)
        }

        // MARK: the lid: a barrel arc of flat slats, hinged at the back top edge, built in the lid's frame (origin on
        // the hinge, closed pose)
        let rise: Float = 3.2, slats = 7
        let Rr = (D * D / 4 + rise * rise) / (2 * rise)
        let phi = asin(D / 2 / Rr)
        func arcPoint(_ a: Float, _ rr: Float) -> SIMD3<Float> { SIMD3(0, Hb - (Rr - rise) + rr * cos(a), rr * sin(a)) }
        let hinge = SIMD3<Float>(0, Hb, -D / 2)
        P.hinge = hinge
        for s in 0..<slats {
            let a0 = -phi + 2 * phi * Float(s) / Float(slats), a1 = -phi + 2 * phi * Float(s + 1) / Float(slats)
            let am = (a0 + a1) / 2
            let ctr = arcPoint(am, Rr - t / 2) - hinge
            let nrm = SIMD3<Float>(0, cos(am), sin(am))
            let tang = SIMD3<Float>(0, -sin(am), cos(am))
            let len = 2 * Rr * sin((a1 - a0) / 2) - gap
            let tone = cr.range(0.44, 0.6)
            let off = SIMD2(cr.unit(), cr.unit())
            AquariumTreasureChest.roundedBox(&P.lidWood, centre: ctr, axes: (X, nrm, tang), half: SIMD3(W / 2 - 0.02, t / 2, len / 2), radius: 0.16,
                uv: { p, n in abs(n.x) > 0.7 ? SIMD2(p.y, p.z) * uvS * 2 + off : SIMD2(p.z + p.y, p.x) * uvS + off },
                colour: { p, n, e in
                    // back to the body frame for the masks: the slat's local point and normal turned by its axes
                    let bp = ctr + hinge + X * p.x + nrm * p.y + tang * p.z
                    let bn = simd_normalize(X * n.x + nrm * n.y + tang * n.z)
                    return B.wood(bp, bn, tone: tone, edge: e, interior: n.y < -0.6)
                },
                displace: wear)
        }
        // the lid's end boards: circular segments with a chamfered rim
        for xs in [Float(-1), 1] {
            // a right-handed frame whose z points out of the end: x = -xs * z of the lid
            var outline: [SIMD2<Float>] = []
            let n = 14
            for k in 0...n {
                let a = -phi + 2 * phi * Float(k) / Float(n)
                let p = arcPoint(a, Rr - 0.05) - hinge
                outline.append(SIMD2(-xs * p.z, p.y))
            }
            if xs < 0 { outline.reverse() }   // counter-clockwise in the frame
            let frame = (o: SIMD3<Float>(xs * (W / 2 - t / 2), 0, 0), x: SIMD3<Float>(0, 0, -xs), y: SIMD3<Float>(0, 1, 0), z: SIMD3<Float>(xs, 0, 0))
            let tone = cr.range(0.44, 0.58)
            var board = AQMesh()
            AquariumTreasureChest.chamferedPlate(&board, outline: outline, frame: frame, thick: t, chamfer: 0.14, uvScale: 38,
                                                 colour: { p, n, e in B.wood(p + hinge, n, tone: tone, edge: e * 0.7, interior: n.x * xs < -0.6) })
            P.lidWood.append(board)
        }
        // iron straps over the lid, matching the front straps; rivets at each slat
        for sx in strapX {
            var path: [SIMD3<Float>] = [], ups: [SIMD3<Float>] = []
            for k in 0...28 {
                let a = -phi - 0.02 + (2 * phi + 0.04) * Float(k) / 28
                path.append(arcPoint(a, Rr + 0.01) - hinge + SIMD3(sx, 0, 0))
                ups.append(SIMD3(0, cos(a), sin(a)))
            }
            AquariumTreasureChest.sweep(&P.lidIron, path: path, up: ups, width: 1.1, thick: 0.2, corner: 0.07, uvScale: 12,
                                        colour: { p, n, e in B.metal(p + hinge, n, edge: e, tone: 0.5) })
            for s in 0..<slats {
                let am = -phi + 2 * phi * (Float(s) + 0.5) / Float(slats)
                let nn = SIMD3<Float>(0, cos(am), sin(am))
                let p = arcPoint(am, Rr + 0.2) - hinge + SIMD3(sx, 0, 0)
                AquariumTreasureChest.dome(&P.lidIron, centre: p, normal: nn, radius: 0.17, height: 0.12, colour: B.metal(p + hinge, nn, edge: 0.8, tone: 0.55))
            }
        }
        // the hasp hanging from the lid's front edge over the lock plate, and the hinge leaves on the back slat
        do {
            let front = arcPoint(phi, Rr) - hinge
            let c = front + SIMD3(0, -1.2, 0.31)   // down over the rim band onto the lock plate
            AquariumTreasureChest.roundedBox(&P.lidBrass, centre: c, axes: (X, Y, Z), half: SIMD3(0.45, 1.3, 0.07), radius: 0.06, step: 1, seg: 2,
                uv: { p, _ in SIMD2(p.x, p.y) / 10 + 0.4 }, colour: { p, n, e in brassCol(p + c + hinge, n, e) })
            AquariumTreasureChest.dome(&P.lidBrass, centre: c + SIMD3(0, 0.85, 0.07), normal: Z, radius: 0.13, height: 0.09, colour: B.metal(c, Z, edge: 1, tone: 0.62))
            let back = -phi + 2 * phi * 0.5 / Float(slats)
            let nn = SIMD3<Float>(0, cos(back), sin(back)), tg = SIMD3<Float>(0, -sin(back), cos(back))
            for hx in [-W * 0.27, W * 0.27] {
                let cc = arcPoint(back, Rr + 0.06) - hinge + SIMD3(hx, 0, 0)
                AquariumTreasureChest.roundedBox(&P.lidBrass, centre: cc, axes: (X, nn, tg), half: SIMD3(0.55, 0.07, 1.0), radius: 0.05, step: 1, seg: 2,
                    uv: { p, _ in SIMD2(p.x, p.z) / 10 + 0.2 }, colour: { p, n, e in brassCol(cc + hinge + X * p.x + nn * p.y + tg * p.z, simd_normalize(X * n.x + nn * n.y + tg * n.z), e) })
            }
        }

        // MARK: the treasure: a bed of coins heaped above the rim in the middle, coins on it at every angle, cut gems,
        // a loop of pearls
        var gr = rnd.fork("coins")
        let ix = W / 2 - t - 0.05, iz = D / 2 - t - 0.05
        let gseed = UInt32(truncatingIfNeeded: gr.next())
        func heap(_ x: Float, _ z: Float) -> Float {
            let u = x / ix, v = z / iz
            let lumps = (AQNoise3.value(SIMD3(x * 1.3, 0, z * 1.3), seed: gseed) - 0.5) * 0.35
            return Hb - 1.4 + 3.0 * (1 - 0.6 * (u * u + v * v)) + lumps   // mounded above the rim: it shows from the couch
        }
        do {
            let nx = 26, nz = 17
            let base = UInt32(P.gold.vertexCount)
            for j in 0...nz { for i in 0...nx {
                let x = -ix + 2 * ix * Float(i) / Float(nx), z = -iz + 2 * iz * Float(j) / Float(nz)
                let y = heap(x, z)
                let dx = (heap(x + 0.1, z) - heap(x - 0.1, z)) / 0.2, dz = (heap(x, z + 0.1) - heap(x, z - 0.1)) / 0.2
                let shade = 0.62 + 0.3 * AQNoise3.value(SIMD3(x * 2.1, 3, z * 2.1), seed: gseed &+ 3)
                P.gold.add(SIMD3(x, y, z), simd_normalize(SIMD3(-dx, 1, -dz)), SIMD2(0, 0), SIMD4(shade, shade * 0.74, shade * 0.30, 1))
            } }
            for j in 0..<nz { for i in 0..<nx {
                let a = base + UInt32(j * (nx + 1) + i)
                P.gold.quad(a + UInt32(nx + 1), a + UInt32(nx + 2), a, a + 1)
            } }
        }
        for _ in 0..<120 {
            let x = gr.range(-ix + 0.6, ix - 0.6), z = gr.range(-iz + 0.6, iz - 0.6)
            let y = heap(x, z)
            let dx = (heap(x + 0.1, z) - heap(x - 0.1, z)) / 0.2, dz = (heap(x, z + 0.1) - heap(x, z - 0.1)) / 0.2
            var n = simd_normalize(SIMD3(-dx, 1, -dz) + SIMD3(gr.gauss(), 0, gr.gauss()) * 0.35)
            let onEdge = gr.unit() < 0.12
            if onEdge { n = simd_normalize(SIMD3(gr.gauss(), 0.35, gr.gauss())) }
            let R = gr.range(0.55, 0.72)
            let silver = gr.unit() < 0.12
            let tint: SIMD3<Float> = silver ? SIMD3(0.62, 0.62, 0.6) * gr.range(0.6, 0.9) : SIMD3(1.0, 0.76, 0.32) * gr.range(0.85, 1.0)
            AquariumTreasureChest.coin(&P.gold, centre: SIMD3(x, y + (onEdge ? R * 0.5 : 0.06), z), normal: n, radius: R, thick: 0.14,
                                       colour: SIMD4(tint, 1), spin: gr.range(0, 6.28))
        }
        let gemColours: [SIMD3<Float>] = [SIMD3(0.55, 0.02, 0.05), SIMD3(0.02, 0.38, 0.12), SIMD3(0.04, 0.10, 0.55), SIMD3(0.35, 0.05, 0.45),
                                          SIMD3(0.6, 0.03, 0.06), SIMD3(0.03, 0.42, 0.15), SIMD3(0.55, 0.32, 0.02)]
        for (k, c) in gemColours.enumerated() {
            let a = Float(k) / Float(gemColours.count) * 6.28 + gr.range(-0.3, 0.3)
            let rr = gr.range(0.25, 0.75)
            let x = cos(a) * ix * rr, z = sin(a) * iz * rr
            let y = heap(x, z)
            let up = simd_normalize(SIMD3(gr.gauss() * 0.4, 1, gr.gauss() * 0.4))
            AquariumTreasureChest.gem(&P.gems, centre: SIMD3(x, y + 0.12, z), up: up, radius: gr.range(0.42, 0.62), colour: SIMD4(c, 1), spin: gr.range(0, 6.28))
        }
        // a loop of pearls lying over the coins
        let cx = gr.range(-2, 2), cz = gr.range(-1, 1)
        for k in 0..<30 {
            let a = Float(k) / 30 * 2 * Float.pi
            let x = cx + cos(a) * 2.6 + sin(a * 2) * 0.4, z = cz + sin(a) * 1.5
            let c = SIMD3(x, heap(x, z) + 0.3, z)
            AquariumTreasureChest.sphere(&P.pearls, centre: c, radius: 0.27, colour: SIMD3(0.86, 0.83, 0.78) * gr.range(0.9, 1.05))
        }
        return P
    }
}
