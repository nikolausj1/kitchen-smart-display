import Foundation
import SceneKit
import simd

/// The sand bed: a displaced height field banked up toward the back glass, with drifted mounds, fine
/// ripples, darker detritus settled in the hollows and baked contact darkening under whatever rests on it.
/// The grain is a procedural, tileable albedo + normal pair (Voronoi grains about 0.7 mm), broken up by
/// low-frequency colour variation in the vertex colours so the tiling does not read. The cross-section
/// of the bed pressed against the front glass is a separate strip.
public final class AquariumSand {
    public let node = SCNNode()
    let tank: AquariumTankSpec
    let seed: UInt32
    /// Things resting on the sand (x, z, radius) that should darken it underneath. Set before `build()`.
    var contacts: [(x: Float, z: Float, r: Float)] = []
    /// Drifted mounds from the layout (x, z, radius, height cm), e.g. banked up under the rock group.
    var mounds: [SIMD4<Float>] = []
    /// Where the sleeves land: the shallow scoop is centred here (x, z, half width, half depth).
    var scoop = SIMD4<Float>(6, -14, 34, 11)
    /// Extra height (cm) added to the bed at (x, z): dents and rims pressed in by things that land (the
    /// sleeve installs it). The rendered bed follows through a geometry modifier the same owner adds.
    public var heightOffset: ((Float, Float) -> Float)?
    private let step: Float = 0.5
    private let tileCm: Float = 8

    init(tank: AquariumTankSpec, random: AquariumRandom) {
        self.tank = tank
        var r = random.fork("sand")
        seed = UInt32(truncatingIfNeeded: r.next())
    }

    /// Height of the sand surface (true cm) at (x, z).
    public func height(x: Float, z: Float) -> Float {
        baseHeight(x: x, z: z) + (heightOffset?(x, z) ?? 0)
    }

    /// The bed as built, without dents.
    public func baseHeight(x: Float, z: Float) -> Float {
        let t = max(0, min(1, -z / tank.depth))
        var h: Float = 4.6 + 8.0 * pow(t, 1.35)
        // broad drifts
        h += (AQNoise.fbm(x / 38 + 3.1, z / 30 + 1.7, octaves: 3, seed: seed) - 0.5) * 3.2 * (0.35 + 0.65 * t)
        // a shallow scoop in the open foreground where the sleeves will land
        let dx = (x - scoop.x) / scoop.z, dz = (z - scoop.y) / scoop.w
        h -= 0.9 * exp(-(dx * dx + dz * dz))
        for m in mounds {
            let mx = (x - m.x) / m.z, mz = (z - m.y) / m.z
            h += m.w * exp(-(mx * mx + mz * mz))
        }
        // ripples: fine, wandering, strongest in the open sand
        let warp = AQNoise.fbm(x / 14, z / 14, octaves: 2, seed: seed &+ 7) * 7
        let rip = sin((x * 0.92 + z * 0.38) * (2 * Float.pi / 3.1) + warp)
        let mask = AQNoise.fbm(x / 22 + 9, z / 22, octaves: 2, seed: seed &+ 11)
        h += rip * 0.16 * aqSmoothstep(0.35, 0.7, mask)
        // fine lumpiness
        h += (AQNoise.fbm(x / 2.2, z / 2.2, octaves: 2, seed: seed &+ 13) - 0.5) * 0.18
        return h
    }

    func build() {
        node.name = "sand"
        let nx = Int(tank.width / step) + 1, nz = Int(tank.depth / step) + 1
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), hgt = [Float]()
        pos.reserveCapacity(nx * nz)
        for j in 0..<nz {
            for i in 0..<nx {
                let x = -tank.width / 2 + Float(i) * step
                let z = -Float(j) * step
                let y = baseHeight(x: x, z: z)
                hgt.append(y)
                pos.append(SIMD3(x, y, z))
                uv.append(SIMD2(x / tileCm, z / tileCm))
            }
        }
        var idx = [UInt32]()
        idx.reserveCapacity((nx - 1) * (nz - 1) * 6)
        for j in 0..<(nz - 1) {
            for i in 0..<(nx - 1) {
                let a = UInt32(j * nx + i), b = a + 1, c = a + UInt32(nx), d = c + 1
                idx += [a, b, c, b, d, c]
            }
        }
        let nrm = AQGeometry.normals(pos, idx)
        // vertex colour: macro variation, detritus in hollows, contact darkening
        var col = [SIMD4<Float>]()
        col.reserveCapacity(pos.count)
        for j in 0..<nz {
            for i in 0..<nx {
                let p = pos[j * nx + i]
                var avg: Float = 0, n: Float = 0
                for dj in stride(from: -6, through: 6, by: 3) {
                    for di in stride(from: -6, through: 6, by: 3) {
                        let ii = max(0, min(nx - 1, i + di)), jj = max(0, min(nz - 1, j + dj))
                        avg += hgt[jj * nx + ii]; n += 1
                    }
                }
                let hollow = max(0, avg / n - p.y)
                let macro = AQNoise.fbm(p.x / 18, p.z / 18, octaves: 3, seed: seed &+ 21)
                let blotch = AQNoise.fbm(p.x / 4.5 + 2, p.z / 4.5, octaves: 2, seed: seed &+ 23)
                var k: Float = 0.92 + (macro - 0.5) * 0.22 + (blotch - 0.5) * 0.08
                // detritus: brown-grey settling in hollows and along the back
                let det = min(1, hollow * 1.6) * 0.55 + aqSmoothstep(0.62, 0.8, blotch) * 0.12 + aqSmoothstep(-40, -54, p.z) * 0.15
                var c = SIMD3<Float>(k, k * 0.985, k * 0.955)
                c = simd_mix(c, SIMD3(0.42, 0.37, 0.30), SIMD3(repeating: det))
                // contact darkening under resting objects (soft, a few cm wide)
                var ao: Float = 1
                for o in contacts {
                    let dx = p.x - o.x, dz = (p.z - o.z)
                    let d = sqrt(dx * dx + dz * dz) / o.r
                    ao *= 1 - 0.72 * exp(-max(0, d - 0.5) * max(0, d - 0.5) * 3.5)
                }
                k = ao
                c *= k
                col.append(SIMD4(c.x, c.y, c.z, 1))
            }
        }
        let geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal),
                                        AQGeometry.source(uv), AQGeometry.colors(col)],
                              elements: [AQGeometry.element(idx)])
        geo.materials = [AquariumSand.material(albedo: grainAlbedo, normal: grainNormal)]
        let bed = SCNNode(geometry: geo)
        bed.name = "sand.bed"
        node.addChildNode(bed)
        node.addChildNode(frontSection())
    }

    /// The bed pressed against the front glass: grains seen side-on, darker and a touch more layered lower down.
    private func frontSection() -> SCNNode {
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        let z: Float = -0.05
        let n = Int(tank.width / step) + 1
        let rows = 8
        for i in 0..<n {
            let x = -tank.width / 2 + Float(i) * step
            let top = baseHeight(x: x, z: 0)
            for r in 0...rows {
                let f = Float(r) / Float(rows)
                let y = top * f
                pos.append(SIMD3(x, y, z))
                uv.append(SIMD2(x / tileCm + 0.37, y / tileCm + 0.11))
                let band = 0.9 + 0.06 * sin(y * 5.3 + AQNoise.fbm(x / 6, y, octaves: 2, seed: seed &+ 31) * 4)
                let k = (0.80 + 0.22 * f) * band
                col.append(SIMD4(k, k * 0.98, k * 0.95, 1))
            }
        }
        for i in 0..<(n - 1) {
            for r in 0..<rows {
                let a = UInt32(i * (rows + 1) + r), b = a + 1, c = a + UInt32(rows + 1), d = c + 1
                idx += [a, c, b, b, c, d]
            }
        }
        let nrm = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: pos.count)
        let geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal),
                                        AQGeometry.source(uv), AQGeometry.colors(col)],
                              elements: [AQGeometry.element(idx)])
        let m = AquariumSand.material(albedo: grainAlbedo, normal: grainNormal)
        m.normal.intensity = 0.6
        // light diffusing down through the bed and in from the room keeps the cross-section from going black
        m.emission.contents = grainAlbedo
        m.emission.wrapS = .repeat; m.emission.wrapT = .repeat
        m.emission.intensity = 0.10
        geo.materials = [m]
        let nd = SCNNode(geometry: geo)
        nd.name = "sand.frontSection"
        return nd
    }

    static func material(albedo: CGImage?, normal: CGImage?) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
        m.diffuse.mipFilter = .linear
        m.diffuse.maxAnisotropy = 16
        m.normal.contents = normal
        m.normal.wrapS = .repeat; m.normal.wrapT = .repeat
        m.normal.mipFilter = .linear
        m.normal.maxAnisotropy = 16
        m.normal.intensity = 0.9
        m.roughness.contents = NSNumber(value: 0.92)
        m.metalness.contents = NSNumber(value: 0.0)
        return m
    }

    // MARK: - Procedural grain texture (tileable)

    private lazy var grain: (CGImage?, CGImage?) = AquariumSand.makeGrain(size: 1024, cells: 112, seed: seed)
    var grainAlbedo: CGImage? { grain.0 }
    var grainNormal: CGImage? { grain.1 }

    static func makeGrain(size N: Int, cells C: Int, seed: UInt32) -> (CGImage?, CGImage?) {
        // feature point per cell
        var fp = [SIMD2<Float>](repeating: .zero, count: C * C)
        var tint = [SIMD3<Float>](repeating: .zero, count: C * C)
        let palette: [(SIMD3<Float>, Float)] = [
            (SIMD3(0.80, 0.72, 0.58), 0.30), (SIMD3(0.88, 0.83, 0.73), 0.20), (SIMD3(0.68, 0.58, 0.44), 0.18),
            (SIMD3(0.58, 0.55, 0.50), 0.14), (SIMD3(0.74, 0.60, 0.42), 0.10), (SIMD3(0.30, 0.27, 0.24), 0.05),
            (SIMD3(0.95, 0.93, 0.88), 0.03)]
        for j in 0..<C {
            for i in 0..<C {
                let k = j * C + i
                fp[k] = SIMD2(AQNoise.hash(Int32(i), Int32(j), seed), AQNoise.hash(Int32(i), Int32(j), seed &+ 1)) * 0.8 + 0.1
                var u = AQNoise.hash(Int32(i), Int32(j), seed &+ 2)
                var c = palette[0].0
                for (pc, w) in palette { if u < w { c = pc; break }; u -= w }
                let jitter = 0.86 + 0.28 * AQNoise.hash(Int32(i), Int32(j), seed &+ 3)
                tint[k] = c * jitter
            }
        }
        var height = [Float](repeating: 0, count: N * N)
        var alb = [UInt8](repeating: 255, count: N * N * 4)
        let cell = Float(N) / Float(C)
        for y in 0..<N {
            for x in 0..<N {
                let px = (Float(x) + 0.5) / cell, py = (Float(y) + 0.5) / cell
                let cx = Int(px), cy = Int(py)
                var f1: Float = 9, f2: Float = 9, best = 0
                for dj in -1...1 {
                    for di in -1...1 {
                        let ix = cx + di, iy = cy + dj
                        let wx = (ix % C + C) % C, wy = (iy % C + C) % C
                        let k = wy * C + wx
                        let p = SIMD2<Float>(Float(ix), Float(iy)) + fp[k]
                        let d = simd_length(p - SIMD2(px, py))
                        if d < f1 { f2 = f1; f1 = d; best = k } else if d < f2 { f2 = d }
                    }
                }
                let edge = f2 - f1
                let h = sqrt(max(0, min(1, edge / 0.45)))
                height[y * N + x] = h
                let ao: Float = 0.5 + 0.5 * h
                let c = tint[best] * ao
                let o = (y * N + x) * 4
                alb[o] = AQBitmap.byte(c.x); alb[o + 1] = AQBitmap.byte(c.y); alb[o + 2] = AQBitmap.byte(c.z)
            }
        }
        var nrm = [UInt8](repeating: 255, count: N * N * 4)
        let s: Float = 2.2
        for y in 0..<N {
            for x in 0..<N {
                let l = height[y * N + (x + N - 1) % N], r = height[y * N + (x + 1) % N]
                let d = height[((y + N - 1) % N) * N + x], u = height[((y + 1) % N) * N + x]
                let n = simd_normalize(SIMD3<Float>((l - r) * s, (d - u) * s, 1))
                let o = (y * N + x) * 4
                nrm[o] = AQBitmap.byte(n.x * 0.5 + 0.5); nrm[o + 1] = AQBitmap.byte(n.y * 0.5 + 0.5); nrm[o + 2] = AQBitmap.byte(n.z * 0.5 + 0.5)
            }
        }
        return (AQBitmap.image(width: N, height: N, rgba: alb), AQBitmap.dataImage(width: N, height: N, rgba: nrm))
    }
}

@inline(__always) func aqSmoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}
