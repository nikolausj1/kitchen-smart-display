import Foundation
import SceneKit
import Metal
import simd

/// Shared GPU plumbing for the sleeve's two particle programs (sprites, silt volumes): the runtime library,
/// the uniform block and the materials.
final class AquariumSleeveFX {
    struct Uniforms {
        var sigma = SIMD4<Float>(0, 0, 0, 0)
        var haze = SIMD4<Float>(0, 0, 0, 77)
        var key = SIMD4<Float>(1.0, 0.97, 0.92, 0)
        var ambHigh = SIMD4<Float>(0.22, 0.34, 0.33, 0.75)
        var ambLow = SIMD4<Float>(0.36, 0.32, 0.25, 2.2)
        var causticRect = SIMD4<Float>(-85, -105, 170, 170)
        var silt = SIMD4<Float>(0.58, 0.53, 0.43, 1)
        var misc = SIMD4<Float>(1, 1, 7, 1)
    }
    var uniforms = Uniforms()
    let library: MTLLibrary?
    let causticProperty: SCNMaterialProperty?
    let noiseProperty: SCNMaterialProperty?

    init(scene: AquariumScene) {
        let dev = scene.caustics?.device ?? MTLCreateSystemDefaultDevice()
        var lib: MTLLibrary? = nil
        if let d = dev {
            do { lib = try d.makeLibrary(source: AQSleeveShaders.library, options: nil) } catch { print("Aquarium sleeve: shader library failed: \(error)") }
        }
        library = lib
        if let c = scene.caustics {
            causticProperty = SCNMaterialProperty(contents: c.causticTexture)
            uniforms.causticRect = SIMD4(c.causticOrigin.x, c.causticOrigin.y, c.causticExtent.x, c.causticExtent.y)
        } else { causticProperty = nil }
        noiseProperty = dev.flatMap { AquariumSleeveFX.noiseTexture(device: $0) }.map { SCNMaterialProperty(contents: $0) }
        let m = scene.medium
        uniforms.sigma = SIMD4(m.sigma, 0)
        uniforms.haze = SIMD4(m.haze, scene.tank.waterline)
        uniforms.ambHigh.w = scene.tank.apparentDepthScale
    }

    func material(vertex: String, fragment: String, blend: SCNBlendMode) -> SCNMaterial {
        let m = SCNMaterial()
        let prog = SCNProgram()
        prog.vertexFunctionName = vertex
        prog.fragmentFunctionName = fragment
        prog.library = library
        prog.isOpaque = false
        prog.handleBinding(ofBufferNamed: "sl_u", frequency: .perFrame) { [weak self] stream, _, _, _ in
            guard var u = self?.uniforms else { return }
            stream.writeBytes(&u, count: MemoryLayout<Uniforms>.stride)
        }
        m.program = prog
        m.blendMode = blend
        m.writesToDepthBuffer = false
        m.readsFromDepthBuffer = true
        m.isDoubleSided = true
        if let c = causticProperty { m.setValue(c, forKey: "sl_caustic_tex") }
        if let n = noiseProperty { m.setValue(n, forKey: "sl_noise") }
        return m
    }

    /// Tileable 3D noise (64^3): r = billowy fbm (turbulent, cauliflower lobes), g = smoother fbm.
    static func noiseTexture(device: MTLDevice) -> MTLTexture? {
        let N = 64
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba8Unorm
        d.width = N; d.height = N; d.depth = N
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        var px = [UInt8](repeating: 255, count: N * N * N * 4)
        func h(_ x: Int, _ y: Int, _ z: Int, _ p: Int, _ s: UInt32) -> Float {
            AQNoise.hash(Int32((x % p + p) % p) &+ Int32((z % p + p) % p) &* 131, Int32((y % p + p) % p), s)
        }
        func vnoise(_ x: Float, _ y: Float, _ z: Float, period p: Int, seed s: UInt32) -> Float {
            let xi = Int(floor(x)), yi = Int(floor(y)), zi = Int(floor(z))
            let fx = x - floor(x), fy = y - floor(y), fz = z - floor(z)
            let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy), uz = fz * fz * (3 - 2 * fz)
            func l(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
            let c00 = l(h(xi, yi, zi, p, s), h(xi + 1, yi, zi, p, s), ux), c10 = l(h(xi, yi + 1, zi, p, s), h(xi + 1, yi + 1, zi, p, s), ux)
            let c01 = l(h(xi, yi, zi + 1, p, s), h(xi + 1, yi, zi + 1, p, s), ux), c11 = l(h(xi, yi + 1, zi + 1, p, s), h(xi + 1, yi + 1, zi + 1, p, s), ux)
            return l(l(c00, c10, uy), l(c01, c11, uy), uz)
        }
        for z in 0..<N { for y in 0..<N { for x in 0..<N {
            let fx = Float(x) / Float(N), fy = Float(y) / Float(N), fz = Float(z) / Float(N)
            var billow: Float = 0, smooth: Float = 0, amp: Float = 0.5, norm: Float = 0
            for o in 0..<4 {
                let per = 4 << o
                let n = vnoise(fx * Float(per), fy * Float(per), fz * Float(per), period: per, seed: 0x51F7 &+ UInt32(o) &* 977)
                billow += amp * (1 - abs(2 * n - 1))
                smooth += amp * n
                norm += amp; amp *= 0.5
            }
            billow /= norm; smooth /= norm
            let o = ((z * N + y) * N + x) * 4
            px[o] = AQBitmap.byte(pow(billow, 1.6)); px[o + 1] = AQBitmap.byte(smooth)
        } } }
        px.withUnsafeBytes { t.replace(region: MTLRegionMake3D(0, 0, 0, N, N, N), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!, bytesPerRow: N * 4, bytesPerImage: N * N * 4) }
        return t
    }

    /// One quad per particle for the programs: centre in `position`, corner in uv0, per-particle data in
    /// normal, color and uv1.
    static func quads(count n: Int, fill: (Int) -> (p: SIMD3<Float>, n: SIMD3<Float>, c: SIMD4<Float>, uv1: SIMD2<Float>)) -> SCNGeometry? {
        if n == 0 { return nil }
        var pos = [Float](), nrm = [Float](), col = [Float](), uv0 = [Float](), uv1 = [Float]()
        pos.reserveCapacity(n * 12); nrm.reserveCapacity(n * 12); col.reserveCapacity(n * 16); uv0.reserveCapacity(n * 8); uv1.reserveCapacity(n * 8)
        var idx = [UInt32](); idx.reserveCapacity(n * 6)
        let corners: [(Float, Float)] = [(0, 0), (1, 0), (0, 1), (1, 1)]
        for i in 0..<n {
            let d = fill(i)
            for (cx, cy) in corners {
                pos += [d.p.x, d.p.y, d.p.z]; nrm += [d.n.x, d.n.y, d.n.z]; col += [d.c.x, d.c.y, d.c.z, d.c.w]
                uv0 += [cx, cy]; uv1 += [d.uv1.x, d.uv1.y]
            }
            let b = UInt32(i * 4)
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        func src(_ a: [Float], _ sem: SCNGeometrySource.Semantic, _ comps: Int) -> SCNGeometrySource {
            let data = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: data, semantic: sem, vectorCount: a.count / comps, usesFloatComponents: true,
                                     componentsPerVector: comps, bytesPerComponent: 4, dataOffset: 0, dataStride: comps * 4)
        }
        let g = SCNGeometry(sources: [src(pos, .vertex, 3), src(nrm, .normal, 3), src(col, .color, 4), src(uv0, .texcoord, 2), src(uv1, .texcoord, 2)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        return g
    }
}

/// Bubbles (the entry plume and the micro-bubble sheet on the sleeve's faces), sand grains and detritus.
/// CPU simulated at a fixed step, drawn as one batch of sprites.
final class AquariumSleeveParticles {
    struct Bubble {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        var r: Float
        var age: Float = 0
        var phase: Float
        /// Attached to a sleeve's face (index into the owner's sleeves) at a local point, or free (-1).
        var host: Int = -1
        var local = SIMD3<Float>(repeating: 0)
        var stick: Float = 1
    }
    struct Grain {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        var r: Float
        var kind: Float   // 1 grain, 2 detritus
        var age: Float = 0
        var spin: Float
        var spinRate: Float
        var tone: Float
        var settle: Float
    }
    private(set) var bubbles: [Bubble] = []
    private(set) var grains: [Grain] = []
    let node = SCNNode()
    private let material: SCNMaterial
    private var rng: AquariumRandom
    private let tank: AquariumTankSpec
    let maxBubbles = 3600

    init(fx: AquariumSleeveFX, tank: AquariumTankSpec, random: AquariumRandom) {
        self.tank = tank
        rng = random.fork("sleeve.particles")
        material = fx.material(vertex: "sl_sprite_vertex", fragment: "sl_sprite_fragment", blend: .alpha)
        node.name = "sleeve.particles"
        node.renderingOrder = 13
        node.castsShadow = false
    }

    /// Terminal rise speed (cm/s) of an air bubble of radius r (cm) in clean water (Clift, Grace and Weber).
    static func riseSpeed(_ r: Float) -> Float {
        let d = 20 * r   // diameter, mm
        let tbl: [(Float, Float)] = [(0.02, 0.03), (0.05, 0.15), (0.1, 0.6), (0.2, 2.2), (0.5, 7), (1, 14), (2, 23), (5, 22), (10, 24), (20, 30)]
        if d <= tbl[0].0 { return tbl[0].1 }
        for i in 1..<tbl.count where d <= tbl[i].0 {
            let (d0, v0) = tbl[i - 1], (d1, v1) = tbl[i]
            let t = (log(d) - log(d0)) / (log(d1) - log(d0))
            return v0 + (v1 - v0) * t
        }
        return 30
    }

    func addBubble(p: SIMD3<Float>, v: SIMD3<Float>, r: Float) {
        guard bubbles.count < maxBubbles else { return }
        bubbles.append(Bubble(p: p, v: v, r: r, phase: rng.range(0, 6.283)))
    }

    /// Air dragged under as the plate breaks the surface: a burst at the entry line and a trail behind it.
    /// Bubble sizes follow a broad, roughly log-normal spread (mostly sub-millimetre, a few large).
    func emitPlume(at p: SIMD3<Float>, along e: SIMD3<Float>, length: Float, velocity v: SIMD3<Float>, count: Int) {
        for _ in 0..<count {
            let s = rng.range(-0.5, 0.5) * length
            let jitter = SIMD3<Float>(rng.gauss(), rng.gauss() * 0.6, rng.gauss()) * 0.9
            let u = rng.unit()
            let r: Float = u < 0.55 ? rng.range(0.012, 0.05) : (u < 0.88 ? rng.range(0.05, 0.16) : (u < 0.985 ? rng.range(0.16, 0.45) : rng.range(0.45, 0.8)))
            let carry = v * rng.range(0.25, 0.75) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 6
            addBubble(p: p + e * s + jitter, v: carry, r: r)
        }
    }

    /// The silvery sheet of micro-bubbles a dry surface carries under: attached to sleeve `host` at local
    /// points on both faces, denser toward the edges.
    func emitSheet(host: Int, half: Float, halfThick: Float, count: Int) {
        for _ in 0..<count {
            var x = rng.range(-1, 1), y = rng.range(-1, 1)
            if rng.unit() < 0.5 { if rng.unit() < 0.5 { x = (x < 0 ? -1 : 1) * rng.range(0.82, 0.99) } else { y = (y < 0 ? -1 : 1) * rng.range(0.82, 0.99) } }
            let face: Float = rng.unit() < 0.5 ? 1 : -1
            let r = rng.unit() < 0.85 ? rng.range(0.012, 0.035) : rng.range(0.035, 0.09)
            guard bubbles.count < maxBubbles else { return }
            var b = Bubble(p: .zero, v: .zero, r: r, phase: rng.range(0, 6.283))
            b.host = host
            b.local = SIMD3(x * (half - 0.3), y * (half - 0.3), face * (halfThick + r))
            b.stick = rng.unit() < 0.05 ? 40 : rng.range(0.5, 2.5)   // a few cling for a long time
            bubbles.append(b)
        }
    }

    /// Sand grains and bits of detritus thrown up where an edge or face hits the bed.
    func emitGrains(at p: SIMD3<Float>, out dir: SIMD3<Float>, speed: Float, count: Int) {
        for _ in 0..<count {
            let det = rng.unit() < 0.35
            let up = rng.range(0.4, 1.0)
            var d = dir * rng.range(0.2, 1.0) + SIMD3(rng.gauss() * 0.4, up, rng.gauss() * 0.4)
            d = simd_normalize(d)
            let sp = speed * rng.range(0.3, 1.0) * (det ? 0.8 : 1.0)
            grains.append(Grain(p: p + SIMD3(rng.gauss(), 0.1, rng.gauss()) * 0.8, v: d * sp,
                                r: det ? rng.range(0.05, 0.16) : rng.range(0.025, 0.06), kind: det ? 2 : 1,
                                spin: rng.range(0, 6.28), spinRate: rng.range(-9, 9), tone: rng.range(0.7, 1.15),
                                settle: det ? rng.range(0.7, 2.2) : rng.range(5, 11)))
        }
    }

    /// Advance by `dt`. `hosts` gives each sleeve's body (for attached bubbles and the wake).
    func step(dt: Float, flow: (SIMD3<Float>) -> SIMD3<Float>, sand: (Float, Float) -> Float, hosts: [AquariumSleeveBody?], half: Float, halfThick: Float) {
        let W = tank.width / 2 - 0.3
        var out: [Bubble] = []
        out.reserveCapacity(bubbles.count)
        var spawned: [Bubble] = []
        for var b in bubbles {
            b.age += dt
            if b.host >= 0 {
                guard b.host < hosts.count, let h = hosts[b.host] else { b.host = -1; out.append(b); continue }
                let wp = h.world(b.local)
                let rel = simd_length(h.v - flow(h.x))
                // shed by the shear of the water running past the face, edges first
                let edge = max(abs(b.local.x), abs(b.local.y)) / half
                let rate = (0.05 + 0.10 * rel * (0.5 + edge)) / b.stick
                if rng.unit() < rate * dt {
                    b.host = -1
                    b.p = wp
                    b.v = h.velocity(at: wp) * 0.7
                } else {
                    b.p = wp
                    b.v = h.velocity(at: wp)
                    out.append(b)
                    continue
                }
            }
            let vt = AquariumSleeveParticles.riseSpeed(b.r)
            var target = flow(b.p) + SIMD3(0, vt, 0)
            // zigzag and spiral of millimetre bubbles
            if b.r > 0.04 {
                let f: Float = 5 + 3 * sin(b.phase)
                target += SIMD3(cos(b.age * f + b.phase), 0, sin(b.age * f * 0.8 + b.phase)) * vt * 0.28
            }
            // the wake of a falling plate drags young bubbles along for a moment
            for h in hosts.compactMap({ $0 }) where !h.asleep {
                let d = h.distance(to: b.p, half: half, halfThick: halfThick)
                if d < 14 {
                    target += h.v * exp(-d * d / 40) * exp(-b.age / 0.5) * 0.9
                }
            }
            let tau: Float = 0.04 + 0.6 * min(1, b.r * 3)
            b.v += (target - b.v) * min(1, dt / tau)
            b.p += b.v * dt
            b.p.x = max(-W, min(W, b.p.x))
            b.p.z = max(-tank.depth + 0.3, min(-0.3, b.p.z))
            if b.p.y >= tank.waterline - b.r * 0.5 { continue }   // pops at the surface
            // large bubbles break up
            if b.r > 0.3 && rng.unit() < 2.5 * dt {
                let r2 = b.r * 0.7937
                var c = b; c.r = r2; c.v += SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 3; c.phase = rng.range(0, 6.28)
                b.r = r2
                spawned.append(c)
            }
            out.append(b)
        }
        bubbles = out + spawned.prefix(max(0, maxBubbles - out.count))

        var gOut: [Grain] = []
        gOut.reserveCapacity(grains.count)
        for var g in grains {
            g.age += dt
            let target = flow(g.p) * 0.8 + SIMD3(0, -g.settle, 0)
            let tau: Float = g.kind < 1.5 ? 0.12 : 0.35
            g.v += (target - g.v) * min(1, dt / tau)
            g.p += g.v * dt
            g.spin += g.spinRate * dt
            if g.p.y <= sand(g.p.x, g.p.z) + g.r || g.age > 25 { continue }
            gOut.append(g)
        }
        grains = gOut
    }

    func updateGeometry() {
        let nb = bubbles.count, ng = grains.count
        let geo = AquariumSleeveFX.quads(count: nb + ng) { i in
            if i < nb {
                let b = self.bubbles[i]
                let wob: Float = b.r > 0.12 ? 1.25 + 0.15 * sin(b.age * 14 + b.phase) : 1
                let fade = min(1, b.age * 8 + (b.host >= 0 ? 1 : 0))
                let bright: Float = b.host >= 0 ? 0.8 : 1
                return (b.p, SIMD3(wob, 0, 0), SIMD4(b.r, 0, bright, fade), .zero)
            }
            let g = self.grains[i - nb]
            let fade = min(1, g.age * 10)
            return (g.p, SIMD3(g.kind > 1.5 ? 1.6 : 1, g.spin, 0), SIMD4(g.r, g.kind, g.tone, fade), .zero)
        }
        geo?.materials = [material]
        node.geometry = geo
        node.boundingBox = (min: SCNVector3(SIMD3<Float>(-80, -5, -60)), max: SCNVector3(SIMD3<Float>(80, 90, 5)))
    }
}

/// The silt cloud: soft, raymarched volume puffs (turbulent density from a 3D noise texture rolling with
/// each puff, self-shadowed from above, lit by the caustics) that billow out along the bed from an impact,
/// rise, thin, drift on the flow field and settle out over about half a minute.
final class AquariumSilt {
    struct Puff {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        var R: Float
        var mass: Float
        var seed: Float
        var rollAxis = SIMD2<Float>(1, 0)
        var roll: Float = 0
        var age: Float = 0
        var settle: Float
        var turb: SIMD3<Float>
        var shadow: Float = 0
        /// Settled mass not yet laid on the bed (deposited ten times a second: the grid write is the cost).
        var owed: Float = 0
    }
    private(set) var puffs: [Puff] = []
    let node = SCNNode()
    private let material: SCNMaterial
    private var rng: AquariumRandom
    /// Fewer, larger puffs than at first (cost: each is a raymarched quad); merging keeps the mass.
    let maxPuffs = 56
    var enabled = true
    /// Peak count seen, for the cost report.
    private(set) var peak = 0

    init(fx: AquariumSleeveFX, random: AquariumRandom) {
        rng = random.fork("sleeve.silt")
        material = fx.material(vertex: "sl_puff_vertex", fragment: "sl_puff_fragment", blend: .alpha)
        node.name = "sleeve.silt"
        node.renderingOrder = 12
        node.castsShadow = false
    }

    private var delayed: [(t: Float, p: SIMD3<Float>, v: SIMD3<Float>, r: Float, m: Float)] = []
    private var clock: Float = 0
    private var steps = 0

    /// One puff of fine sediment thrown up at `p` with velocity `v`, now or `delay` seconds later.
    func emit(at p: SIMD3<Float>, velocity v: SIMD3<Float>, radius: Float, mass: Float, delay: Float = 0) {
        guard enabled else { return }
        if delay > 0 { delayed.append((clock + delay, p, v, radius, mass)); return }
        if puffs.count >= maxPuffs {
            // merge into the nearest puff instead of dropping the mass
            if let j = puffs.indices.min(by: { simd_length(puffs[$0].p - p) < simd_length(puffs[$1].p - p) }) {
                puffs[j].mass += mass * 0.8
                puffs[j].v = (puffs[j].v + v * 0.4) / 1.4
            }
            return
        }
        puffs.append(Puff(p: p, v: v, R: radius, mass: mass, seed: rng.range(0, 97), settle: rng.range(10, 18),
                          turb: SIMD3(rng.range(0, 50), rng.range(0, 50), rng.range(0, 50))))
        peak = max(peak, puffs.count)
    }

    /// Advance by `dt`. Settling puffs deposit on the bed through `deposit(x, z, amount, radius)`.
    func step(dt: Float, time: Float, flow: (SIMD3<Float>) -> SIMD3<Float>, sand: (Float, Float) -> Float,
              deposit: (Float, Float, Float, Float) -> Void) {
        clock += dt
        steps += 1
        let depositNow = steps % 12 == 0
        if !delayed.isEmpty {
            let due = delayed.filter { $0.t <= clock }
            delayed.removeAll { $0.t <= clock }
            for d in due { emit(at: d.p, velocity: d.v, radius: d.r, mass: d.m) }
        }
        var out: [Puff] = []
        out.reserveCapacity(puffs.count)
        for var q in puffs {
            q.age += dt
            let u = flow(q.p)
            // slowly wandering turbulent eddies, weaker as the cloud calms
            let tA = 2.2 * exp(-q.age / 12) + 0.5
            let tt = time * 0.35
            let turb = SIMD3<Float>(sin(tt + q.turb.x) + 0.5 * sin(2.3 * tt + q.turb.y),
                                    0.6 * sin(1.7 * tt + q.turb.z),
                                    sin(1.3 * tt + q.turb.y) + 0.5 * sin(2.9 * tt + q.turb.x)) * tA
            let rel = q.v - u
            // drag on the jet: momentum shared with the water it entrains (bigger puffs coast longer)
            let tau: Float = 0.45 + 0.08 * q.R
            q.v += ((u + turb) - q.v) * min(1, dt / tau)
            // laden water is a little denser: it sinks back and hugs the bed; it also settles out
            q.v.y -= (0.9 * exp(-q.age / 6) + 0.12) * dt
            q.p += q.v * dt
            // the glass: a puff spreads along it instead of being cut flat by it
            if q.p.z > -q.R * 0.75 { q.p.z = -q.R * 0.75; if q.v.z > 0 { q.v.z *= -0.2 } }
            let floor = sand(q.p.x, q.p.z) + q.R * 0.25
            if q.p.y < floor { q.p.y = floor; if q.v.y < 0 { q.v.y *= -0.2 } }
            // entrainment and turbulent diffusion: R grows with the shear, then slowly
            let speed = simd_length(SIMD2(rel.x, rel.z))
            q.R += (0.12 * speed + 2.0 / q.R) * dt
            q.R = min(q.R, 10)   // (15 made the late, faint cloud cover most of a 4K frame: 75 ms)
            // rolling: the head of a bottom current turns over like a wheel
            let vh = SIMD2<Float>(q.v.x - u.x, q.v.z - u.z)
            let lh = simd_length(vh)
            if lh > 0.05 {
                q.rollAxis = simd_normalize(SIMD2(vh.y, -vh.x))
                q.roll += lh / q.R * 0.9 * dt
            }
            let dm = q.mass * dt / q.settle
            q.mass -= dm
            q.owed += dm
            if depositNow { deposit(q.p.x, q.p.z, q.owed, q.R * 0.8); q.owed = 0 }
            // gone when it can no longer be seen (optical depth across it about 0.05): a big faint puff
            // costs as much to march as a dense one
            if q.mass < 0.03 || q.mass < 0.0015 * q.R * q.R || q.age > 60 {
                deposit(q.p.x, q.p.z, q.mass + q.owed, q.R * 0.8)
                continue
            }
            out.append(q)
        }
        // optical depth of the cloud above each puff (self-shadowing at the cloud scale)
        for i in out.indices {
            var tau: Float = 0
            for j in out.indices where j != i && out[j].p.y > out[i].p.y {
                let dx = out[j].p.x - out[i].p.x, dz = out[j].p.z - out[i].p.z
                let w = exp(-(dx * dx + dz * dz) / (out[j].R * out[j].R))
                tau += w * AquariumSilt.density(out[j]) * out[j].R * 0.9
            }
            out[i].shadow = tau
        }
        puffs = out
    }

    /// Density scale of a puff (mass spread over its volume).
    static func density(_ q: Puff) -> Float { q.mass * 8 / (q.R * q.R * q.R) }

    func updateGeometry(sand: (Float, Float) -> Float) {
        guard enabled else { node.geometry = nil; return }
        let geo = AquariumSleeveFX.quads(count: puffs.count) { i in
            let q = self.puffs[i]
            return (q.p, SIMD3(q.rollAxis.x, q.rollAxis.y, q.roll),
                    SIMD4(q.R, AquariumSilt.density(q), q.shadow, q.seed),
                    SIMD2(sand(q.p.x, q.p.z), q.age))
        }
        geo?.materials = [material]
        node.geometry = geo
        node.boundingBox = (min: SCNVector3(SIMD3<Float>(-80, -5, -60)), max: SCNVector3(SIMD3<Float>(80, 90, 5)))
    }
}
