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
        var ambLow = SIMD4<Float>(0.30, 0.27, 0.22, 2.2)   // round 4: gravel bounces less light than pale sand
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
        // (round 4, the stutter: written into preallocated buffers by index, was appended a few floats at a time;
        // the frames after a splash, with a thousand or more bubbles, built this in up to 6 ms)
        var pos = [Float](repeating: 0, count: n * 12), nrm = [Float](repeating: 0, count: n * 12)
        var col = [Float](repeating: 0, count: n * 16), uv0 = [Float](repeating: 0, count: n * 8), uv1 = [Float](repeating: 0, count: n * 8)
        var idx = [UInt32](repeating: 0, count: n * 6)
        let cx: [Float] = [0, 1, 0, 1], cy: [Float] = [0, 0, 1, 1]
        pos.withUnsafeMutableBufferPointer { P in nrm.withUnsafeMutableBufferPointer { N in col.withUnsafeMutableBufferPointer { C in
        uv0.withUnsafeMutableBufferPointer { U0 in uv1.withUnsafeMutableBufferPointer { U1 in idx.withUnsafeMutableBufferPointer { I in
            for i in 0..<n {
                let d = fill(i)
                for k in 0..<4 {
                    let v = i * 4 + k
                    P[v * 3] = d.p.x; P[v * 3 + 1] = d.p.y; P[v * 3 + 2] = d.p.z
                    N[v * 3] = d.n.x; N[v * 3 + 1] = d.n.y; N[v * 3 + 2] = d.n.z
                    C[v * 4] = d.c.x; C[v * 4 + 1] = d.c.y; C[v * 4 + 2] = d.c.z; C[v * 4 + 3] = d.c.w
                    U0[v * 2] = cx[k]; U0[v * 2 + 1] = cy[k]
                    U1[v * 2] = d.uv1.x; U1[v * 2 + 1] = d.uv1.y
                }
                let b = UInt32(i * 4), o = i * 6
                I[o] = b; I[o + 1] = b + 1; I[o + 2] = b + 2; I[o + 3] = b + 1; I[o + 4] = b + 3; I[o + 5] = b + 2
            }
        } } } } } }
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
        /// The face's normal while attached (world), so the sprite lies on the face (albumlook).
        var n = SIMD3<Float>(0, 0, 1)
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

    /// The air a dry surface carries under, clinging to sleeve `host` at local points on both faces, denser
    /// toward the edges and in loose clusters (albumlook: fewer, millimetre-sized bubbles that sit on the face and
    /// let go over 10 to 15 s, a few lingering for up to about a minute; they used to be 900 specks, 5 percent of
    /// them stuck for good).
    func emitSheet(host: Int, half: Float, halfThick: Float, count: Int) {
        var cluster = SIMD2<Float>(0, 0)
        for i in 0..<count {
            var x = rng.range(-1, 1), y = rng.range(-1, 1)
            if rng.unit() < 0.5 { if rng.unit() < 0.5 { x = (x < 0 ? -1 : 1) * rng.range(0.82, 0.99) } else { y = (y < 0 ? -1 : 1) * rng.range(0.82, 0.99) } }
            // every few bubbles a new cluster centre; most bubbles sit near the current one (air gathers in the wrap's crinkles)
            if i % 6 == 0 { cluster = SIMD2(x, y) }
            if rng.unit() < 0.6 { x = max(-0.99, min(0.99, cluster.x + rng.gauss() * 0.05)); y = max(-0.99, min(0.99, cluster.y + rng.gauss() * 0.05)) }
            let face: Float = rng.unit() < 0.5 ? 1 : -1
            let u = rng.unit()
            let r = u < 0.70 ? rng.range(0.025, 0.06) : (u < 0.95 ? rng.range(0.06, 0.11) : rng.range(0.11, 0.17))
            guard bubbles.count < maxBubbles else { return }
            var b = Bubble(p: .zero, v: .zero, r: r, phase: rng.range(0, 6.283))
            b.host = host
            b.local = SIMD3(x * (half - 0.3), y * (half - 0.3), face * (halfThick + r * 0.6))
            // how firmly it clings: log-uniform, so release times spread from a second to a minute
            b.stick = rng.unit() < 0.04 ? rng.range(5, 9) : exp(rng.range(log(Float(0.5)), log(Float(2.6))))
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
        // (round 3: per host, not per bubble: the water speed past each plate, and the falling plates whose
        // wake drags bubbles; the per-bubble array and flow lookups were most of the entry's cost)
        let hostRel: [Float] = hosts.map { h in h.map { simd_length($0.v - flow($0.x)) } ?? 0 }
        let wakes = hosts.compactMap { $0 }.filter { !$0.asleep }
        for var b in bubbles {
            b.age += dt
            if b.host >= 0 {
                guard b.host < hosts.count, let h = hosts[b.host] else { b.host = -1; out.append(b); continue }
                let wp = h.world(b.local)
                let rel = hostRel[b.host]
                // shed by the shear of the water running past the face, edges first; still, they let go on their own
                // in ones and twos (albumlook: 0.09 / stick a second at rest, so few are left after 10 to 15 s)
                let edge = max(abs(b.local.x), abs(b.local.y)) / half
                let rate = (0.09 + 0.012 * rel * (0.5 + edge)) / b.stick
                b.n = h.normal * (b.local.z < 0 ? -1 : 1)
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
            for h in wakes where b.age < 2.5 {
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

    /// One invisible sprite (zero opacity, inside the bed, in view) while there is nothing to draw: the program is compiled when the
    /// scene is prepared, not at the first splash (a 0.5 s stall live), and an idle frame allocates nothing.
    private lazy var primer: SCNGeometry? = {
        let g = AquariumSleeveFX.quads(count: 1) { _ in (SIMD3(0, 1, -40), SIMD3(1, 0, 0), SIMD4(0.01, 0, 0, 0), .zero) }
        g?.materials = [material]
        return g
    }()

    func updateGeometry() {
        let nb = bubbles.count, ng = grains.count
        if nb + ng == 0 {
            if node.geometry !== primer { node.geometry = primer; node.boundingBox = (min: SCNVector3(SIMD3<Float>(-80, -5, -60)), max: SCNVector3(SIMD3<Float>(80, 90, 5))) }
            return
        }
        let geo = AquariumSleeveFX.quads(count: nb + ng) { i in
            if i < nb {
                let b = self.bubbles[i]
                // round 3c: never clean identical circles. Big ones are wobbling caps (flattened, rocking), the
                // middle sizes squash a little as they zigzag, every bubble its own brightness
                let wob: Float
                if b.r > 0.25 { wob = 1.55 + 0.25 * sin(b.age * 11 + b.phase) }
                else if b.r > 0.10 { wob = 1.18 + 0.14 * sin(b.age * 15 + b.phase) }
                else { wob = 1.0 + 0.08 * sin(b.phase * 3) }
                let tilt: Float = b.r > 0.10 ? 0.35 * sin(b.age * 7 + b.phase * 2) : b.phase
                let fade = min(1, b.age * 8 + (b.host >= 0 ? 1 : 0))
                let tone = 0.7 + 0.45 * (0.5 + 0.5 * sin(b.phase * 9.17))
                let bright: Float = (b.host >= 0 ? 0.8 : 1) * tone
                // (albumlook: one clinging to a face lies on it: type 0.25 and the face's normal, see sl_sprite_vertex)
                if b.host >= 0 { return (b.p, b.n, SIMD4(b.r, 0.25, bright, fade), .zero) }
                return (b.p, SIMD3(wob, tilt, 0), SIMD4(b.r, 0, bright, fade), .zero)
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

/// The silt kicked up when a sleeve lands: many small, soft sprites, not a few big volumes. Two kinds:
///
/// - coarse: fine sand and grit. Thrown out low and fast along the bed with the jet of water the plate
///   squeezes out, they fall out of it at a few cm/s and are back on the sand within a second or two.
/// - fine: silt and mulm. Carried a little further and a little higher by the same jet, then it hangs: it
///   drifts with the filter current, is stirred by slow eddies (curl noise, so it breaks into wisps and
///   sheets rather than blobs), spreads (each sprite grows and thins) and is gone in about 10 to 15 s.
///
/// Every particle rides a "parcel" velocity (the water jet that carries it, decaying over about half a
/// second) plus the flow field plus the eddies, and falls through the water at its own settling speed.
/// CPU simulated at 60 Hz, drawn as one batch of camera-facing quads stretched along their motion.
final class AquariumSilt {
    struct Particle {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        /// The water carrying it: the impact jet, decaying with `parcelTau`.
        var parcel: SIMD3<Float>
        var parcelTau: Float
        var r0: Float
        var r: Float
        var a0: Float
        var age: Float = 0
        var life: Float
        var settle: Float
        var coarse: Bool
        var seed: Float
        var flowU = SIMD3<Float>(repeating: 0)
        /// How much sediment it stands for (bed deposit, film on sleeves).
        var mass: Float
        /// Album landing: a card's landing puff (soft, short: settles in two to four seconds, never spreads past the
        /// card's edge); the pull's and the net's silt keep the long haze.
        var short = false
    }
    private(set) var particles: [Particle] = []
    let node = SCNNode()
    private let material: SCNMaterial
    private var rng: AquariumRandom
    let maxParticles = 2400
    var enabled = true
    /// Peak count seen, for the cost report.
    private(set) var peak = 0
    private var delayed: [(t: Float, p: Particle)] = []
    private var clock: Float = 0
    private var acc: Float = 0
    private var steps = 0
    private var owed: [Int: (x: Float, z: Float, m: Float)] = [:]
    private let h: Float = 1.0 / 60

    init(fx: AquariumSleeveFX, random: AquariumRandom) {
        rng = random.fork("sleeve.silt")
        material = fx.material(vertex: "sl_silt_vertex", fragment: "sl_silt_fragment", blend: .alpha)
        node.name = "sleeve.silt"
        node.renderingOrder = 12
        node.castsShadow = false
    }

    private func add(_ q: Particle, delay: Float = 0) {
        guard enabled else { return }
        if delay > 0 { delayed.append((clock + delay, q)); return }
        guard particles.count < maxParticles else { return }
        particles.append(q)
        peak = max(peak, particles.count)
    }

    private func coarse(at p: SIMD3<Float>, jet: SIMD3<Float>, k: Float) -> Particle {
        // round 3b: coarse sand is a few fine grains on short ballistic hops, gone in about a second (the many
        // big grainy sprites read as dark noise on the bottom of the cover)
        // round 4 (gravel): stones 2 to 4 mm, short heavy hops (they drop out fast)
        Particle(p: p, v: jet, parcel: jet, parcelTau: rng.range(0.12, 0.25), r0: rng.range(0.16, 0.32), r: 0, a0: rng.range(0.55, 0.85),
                 life: rng.range(0.5, 1.1), settle: rng.range(10, 16), coarse: true, seed: rng.range(0, 64), mass: 0.6)
    }

    /// Album landing: the fine part of a card's landing puff. The old one (`fine`, 15 to 25 s, a jet of up to 100 cm/s
    /// for a second) rolled out a metre and a half along the bed and hung as a fog band for 8 s or more: a 47 cm card
    /// coming down at 25 cm/s throws a soft cloud a hand's width out that drops back within a few seconds.
    private func landingFine(at p: SIMD3<Float>, jet: SIMD3<Float>) -> Particle {
        Particle(p: p, v: jet, parcel: jet, parcelTau: rng.range(0.35, 0.7), r0: rng.range(1.0, 2.0), r: 0, a0: rng.range(0.05, 0.10),
                 life: rng.range(2.4, 4.0), settle: rng.range(0.7, 1.6), coarse: false, seed: rng.range(0, 64), mass: 1, short: true)
    }

    private func fine(at p: SIMD3<Float>, jet: SIMD3<Float>, k: Float) -> Particle {
        // round 3b: the fine cloud rolls further (a turbidity current 30 to 60 cm across), billows bigger and
        // hangs for 15 to 25 s, thinning
        Particle(p: p, v: jet, parcel: jet, parcelTau: rng.range(0.8, 1.6), r0: rng.range(1.2, 2.4), r: 0, a0: rng.range(0.028, 0.065) * min(1.2, 0.6 + 0.4 * k),
                 life: rng.range(15, 25), settle: rng.range(0.03, 0.16), coarse: false, seed: rng.range(0, 64), mass: 1)
    }

    /// Albumlook round 5: a puff of silt the size of a fist where a corner strikes the bed: denser than the roll along
    /// the edge, it billows up a few cm, drifts on the current and settles in 4 to 5 s (round 5: at first it hung as white blobs at the foot).
    func puff(at p: SIMD3<Float>, out: SIMD3<Float>, strength k0: Float) {
        guard enabled else { return }
        let k = min(1.4, max(0.5, k0))
        for _ in 0..<Int(40 * k) {
            let j = SIMD3<Float>(rng.gauss(), abs(rng.gauss()) * 0.5, rng.gauss()) * 1.6
            let jet = out * rng.range(2, 7) * k + SIMD3(rng.gauss() * 2.5, rng.range(3, 9) * k, rng.gauss() * 2.5)
            add(Particle(p: p + j + SIMD3(0, 0.3, 0), v: jet, parcel: jet, parcelTau: rng.range(0.5, 1.0), r0: rng.range(1.2, 2.4), r: 0,
                         a0: rng.range(0.08, 0.14), life: rng.range(3.5, 5.5), settle: rng.range(0.6, 1.2), coarse: false,
                         seed: rng.range(0, 64), mass: 1, short: true), delay: rng.unit() < 0.3 ? rng.range(0.02, 0.15) : 0)
        }
    }

    /// The landing: the edge from `p0` to `p1` meets the bed; the water under and beside the plate is driven
    /// out along the bed on one side (`out`) or both (`twoSided`), `k` the impact strength (about 0.5 to 1.6).
    func impact(from p0: SIMD3<Float>, to p1: SIMD3<Float>, out: SIMD3<Float>, twoSided: Bool, strength k0: Float, sand: (Float, Float) -> Float) {
        let along = simd_length(p1 - p0) > 1e-3 ? simd_normalize(p1 - p0) : SIMD3<Float>(1, 0, 0)
        // album landing: the water squeezed out under a card's edge is slow (the card meets the bed at 15 to 30 cm/s):
        // a soft sand-coloured roll a hand's width out from the edge, never wider than the edge, settling in two to
        // four seconds. The strength is capped (it grew with the card's size to 2.4, and the jet to 100 cm/s)
        let k = min(k0, 1.2)
        let nC = Int(30 * k), nF = Int(170 * k)
        for i in 0..<(nC + nF) {
            let isC = i < nC
            // along the edge, kept inside its ends (the roll fans out a little toward them)
            let t = 0.06 + 0.88 * rng.unit()
            let side: Float = twoSided ? (rng.unit() < 0.5 ? 1 : -1) : (rng.unit() < 0.8 ? 1 : -1)
            let endFan = (t - 0.5) * 2
            var dir = out * side + along * (endFan * 0.22 + rng.gauss() * 0.10)
            dir.y = 0; dir = simd_normalize(dir)
            let mid = 1 - 0.45 * endFan * endFan
            var p = p0 + (p1 - p0) * t + dir * rng.range(0, 1.0)
            p.y = sand(p.x, p.z) + rng.range(0.15, isC ? 0.8 : 1.4)
            let speed = rng.range(8, 18) * k * mid
            if isC {
                let jet = dir * speed + SIMD3(0, rng.range(0.5, 3) * k, 0)
                add(coarse(at: p, jet: jet, k: k))
            } else {
                // a few lift a little clear of the bed (a ragged top, not a level band)
                let lift = rng.unit() < 0.15 ? rng.range(2, 5) : rng.range(0.3, 2.0)
                let jet = dir * speed * rng.range(0.6, 1.0) + SIMD3(0, lift * k, 0)
                add(landingFine(at: p, jet: jet), delay: rng.unit() < 0.4 ? rng.range(0.05, 0.3) : 0)
            }
        }
    }

    /// A small puff (an edge scraping the bed, the squeeze under a plate settling flat): `mass` about 0.3 to 1.5.
    func emit(at p: SIMD3<Float>, velocity v: SIMD3<Float>, radius: Float, mass: Float, delay: Float = 0, short: Bool = false) {
        guard enabled else { return }
        if short {
            // album landing: a card's edge scraping the bed: the same soft, short puff as its landing
            let n = Int((mass * 3).rounded())
            for i in 0..<n {
                let jitter = SIMD3<Float>(rng.gauss(), abs(rng.gauss()) * 0.4, rng.gauss()) * radius * 0.35
                let jet = v * rng.range(0.4, 0.7) + SIMD3(rng.gauss(), rng.gauss() * 0.3, rng.gauss()) * 1.5
                add(i == 0 ? coarse(at: p + jitter, jet: jet, k: 1) : landingFine(at: p + jitter, jet: jet), delay: delay)
            }
            return
        }
        let nC = Int((mass * 2).rounded()), nF = Int((mass * 4).rounded())
        for i in 0..<(nC + nF) {
            let jitter = SIMD3<Float>(rng.gauss(), abs(rng.gauss()) * 0.4, rng.gauss()) * radius * 0.35
            let jet = v * rng.range(0.6, 1.1) + SIMD3(rng.gauss(), rng.gauss() * 0.4, rng.gauss()) * 3
            let k = min(1.2, mass)
            add(i < nC ? coarse(at: p + jitter, jet: jet, k: k) : fine(at: p + jitter, jet: jet, k: k), delay: delay)
        }
    }

    /// Slow eddies: the curl of a drifting sum of sines (divergence free, so the haze folds into wisps and
    /// sheets instead of spreading evenly).
    @inline(__always) private static func curl(_ p: SIMD3<Float>, _ t: Float, k: Float, phase: Float) -> SIMD3<Float> {
        let a = k * p.y + 1.3 + phase + 0.21 * t, b = k * p.z + 0.7 - 0.17 * t
        let c = k * p.z + 2.9 + phase + 0.19 * t, d = k * p.x + 0.3 + 0.13 * t
        let e = k * p.x + 4.1 - phase - 0.23 * t, f = k * p.y + 1.9 + 0.11 * t
        let dzdy = -sin(e) * sin(f) * k, dydz = cos(c) * cos(d) * k
        let dxdz = -sin(a) * sin(b) * k, dzdx = cos(e) * cos(f) * k
        let dydx = -sin(c) * sin(d) * k, dxdy = cos(a) * cos(b) * k
        return SIMD3(dzdy - dydz, dxdz - dzdx, dydx - dxdy) / k
    }

    /// Advance by `dt` (called at 120 Hz; integrates at 60). Settled sediment goes to the bed through
    /// `deposit(x, z, amount, radius)`, batched ten times a second.
    func step(dt: Float, time: Float, flow: (SIMD3<Float>) -> SIMD3<Float>, sand: (Float, Float) -> Float,
              deposit: (Float, Float, Float, Float) -> Void) {
        clock += dt
        acc += dt
        guard acc >= h - 1e-6 else { return }
        acc -= h
        steps += 1
        if !delayed.isEmpty {
            let due = delayed.filter { $0.t <= clock }
            delayed.removeAll { $0.t <= clock }
            for d in due { add(d.p) }
        }
        if particles.isEmpty { flushDeposits(deposit); return }
        let t = clock
        var out: [Particle] = []
        out.reserveCapacity(particles.count)
        for (i, var q) in particles.enumerated() {
            q.age += h
            // the flow field is smooth: each particle samples it every sixth step (staggered)
            if (i + steps) % 6 == 0 || q.age <= h { q.flowU = flow(q.p) }
            q.parcel *= exp(-h / q.parcelTau)
            let bed = sand(q.p.x, q.p.z)
            let height = q.p.y - bed
            // eddies: strong while the impact's energy lasts, a gentle stir after; vertical motion damped
            // near the bed (the cloud rolls along it)
            let energy = q.short ? 1.4 * exp(-q.age / 1.2) + 0.3 : 3.4 * exp(-q.age / 2.5) + 0.8
            var turb = AquariumSilt.curl(q.p, t, k: 0.16, phase: 0) * energy + AquariumSilt.curl(q.p, t * 1.7, k: 0.45, phase: 2.1) * energy * 0.5
                + AquariumSilt.curl(q.p, t * 2.6, k: 1.1, phase: 4.3) * energy * 0.3
            turb.y *= aqSmoothstep(0, 5, height)
            // laden water is a touch denser: young fine haze sinks back and hugs the bed
            let sink = q.coarse ? q.settle : q.settle + 0.9 * exp(-q.age / 1.5)
            let target = q.parcel + q.flowU + turb * (q.coarse ? 0.4 : 1) - SIMD3(0, sink, 0)
            let tau: Float = q.coarse ? 0.12 : 0.05
            q.v += (target - q.v) * min(1, h / tau)
            q.p += q.v * h
            // the glass
            // the glass: the jet that reaches it turns and spreads along it (it is not simply stopped)
            if q.p.z > -0.4 {
                q.p.z = -0.4
                if q.parcel.z > 0 {
                    let side: Float = abs(q.parcel.x) > 2 ? (q.parcel.x > 0 ? 1 : -1) : (Int(q.seed * 7) % 2 == 0 ? 1 : -1)
                    // (a landing puff mostly stops there: a card standing near the glass threw a straight row of silt
                    // along it, much wider than the card)
                    q.parcel.x += side * q.parcel.z * (q.short ? 0.15 : 0.75)
                    q.parcel.y += q.parcel.z * (q.short ? 0.05 : 0.15)
                    q.parcel.z = 0
                }
                if q.v.z > 0 { q.v.z = 0 }
            }
            // fine haze diffuses: each sprite grows and thins; the end of its life fades it out
            if q.coarse {
                q.r = q.r0 * (1 + 0.3 * min(1, q.age))
            } else if q.short {
                q.r = q.r0 + (1.2 * q.age).squareRoot()
            } else {
                q.r = q.r0 + (2.0 * q.age).squareRoot() + 0.16 * q.age
            }
            // the bed: coarse grains stop on it (deposit), fine haze slides along it
            if q.p.y < bed + 0.1 {
                if q.coarse && q.age > 0.08 {
                    owe(q.p.x, q.p.z, q.mass)
                    continue
                }
                q.p.y = bed + 0.1
                if q.v.y < 0 { q.v.y = 0 }
                if q.parcel.y < 0 { q.parcel.y = 0 }
            }
            if q.age > q.life {
                owe(q.p.x, q.p.z, q.mass * 0.5)
                continue
            }
            out.append(q)
        }
        particles = out
        if steps % 6 == 0 { flushDeposits(deposit) }
    }

    private func owe(_ x: Float, _ z: Float, _ m: Float) {
        let key = Int((x + 100) / 3) * 1000 + Int((z + 100) / 3)
        if var o = owed[key] { o.x += x * m; o.z += z * m; o.m += m; owed[key] = o } else { owed[key] = (x * m, z * m, m) }
    }

    private func flushDeposits(_ deposit: (Float, Float, Float, Float) -> Void) {
        for k in owed.keys.sorted() { let o = owed[k]!; if o.m > 0 { deposit(o.x / o.m, o.z / o.m, o.m * 0.02, 2.0) } }   // sorted: determinism
        owed.removeAll(keepingCapacity: true)
    }

    /// Opacity of the fine haze around (x, z) within `radius` (for the film settling on a sleeve).
    func haze(x: Float, z: Float, radius: Float) -> Float {
        var s: Float = 0
        for q in particles where !q.coarse {
            let dx = q.p.x - x, dz = q.p.z - z
            if dx * dx + dz * dz < radius * radius { s += opacity(q) * q.mass }
        }
        return s
    }

    @inline(__always) private func opacity(_ q: Particle) -> Float {
        let fadeIn = min(1, q.age * 12)
        let fadeOut = 1 - aqSmoothstep(q.life * (q.coarse ? 0.6 : (q.short ? 0.4 : 0.55)), q.life, q.age)
        let thin = q.coarse ? 1 : (q.r0 / max(q.r, q.r0)) * (q.r0 / max(q.r, q.r0)) * 2.2
        return q.a0 * fadeIn * fadeOut * min(1, thin)
    }

    // geometry buffers, reused
    private var pos: [Float] = [], nrm: [Float] = [], col: [Float] = [], uv0: [Float] = [], uv1: [Float] = []
    private var indexData = Data()

    /// See `AquariumSleeveParticles.primer`.
    private lazy var primer: SCNGeometry? = {
        let g = AquariumSleeveFX.quads(count: 1) { _ in (SIMD3(0, 1, -40), SIMD3(1, 0, 0), SIMD4(0.01, 0, 0, 0), SIMD2(0, 0)) }
        g?.materials = [material]
        return g
    }()

    func updateGeometry(sand: (Float, Float) -> Float) {
        guard enabled, !particles.isEmpty else {
            let want = enabled ? primer : nil
            if node.geometry !== want { node.geometry = want; node.boundingBox = (min: SCNVector3(SIMD3<Float>(-80, -5, -60)), max: SCNVector3(SIMD3<Float>(80, 90, 5))) }
            return
        }
        let n = particles.count
        if pos.count < n * 12 {
            let cap = max(n, 256) * 2
            pos = [Float](repeating: 0, count: cap * 12); nrm = pos
            col = [Float](repeating: 0, count: cap * 16); uv0 = [Float](repeating: 0, count: cap * 8); uv1 = uv0
            var idx = [UInt32](); idx.reserveCapacity(cap * 6)
            for i in 0..<cap { let b = UInt32(i * 4); idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2] }
            indexData = idx.withUnsafeBufferPointer { Data(buffer: $0) }
            for i in 0..<cap { for (k, c) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)].enumerated() { uv0[(i * 4 + k) * 2] = c.0; uv0[(i * 4 + k) * 2 + 1] = c.1 } }
        }
        for i in 0..<n {
            let q = particles[i]
            let a = opacity(q)
            let bed = sand(q.p.x, q.p.z)
            for k in 0..<4 {
                let v = i * 4 + k
                pos[v * 3] = q.p.x; pos[v * 3 + 1] = q.p.y; pos[v * 3 + 2] = q.p.z
                nrm[v * 3] = q.v.x; nrm[v * 3 + 1] = q.v.y; nrm[v * 3 + 2] = q.v.z
                col[v * 4] = q.r; col[v * 4 + 1] = a; col[v * 4 + 2] = q.coarse ? 0 : 1; col[v * 4 + 3] = q.seed
                uv1[v * 2] = q.age; uv1[v * 2 + 1] = bed
            }
        }
        func src(_ a: [Float], _ sem: SCNGeometrySource.Semantic, _ comps: Int) -> SCNGeometrySource {
            let data = a.withUnsafeBufferPointer { Data(buffer: UnsafeBufferPointer(rebasing: $0[0..<(n * 4 * comps)])) }
            return SCNGeometrySource(data: data, semantic: sem, vectorCount: n * 4, usesFloatComponents: true,
                                     componentsPerVector: comps, bytesPerComponent: 4, dataOffset: 0, dataStride: comps * 4)
        }
        let el = SCNGeometryElement(data: indexData.prefix(n * 6 * 4), primitiveType: .triangles, primitiveCount: n * 2, bytesPerIndex: 4)
        let geo = SCNGeometry(sources: [src(pos, .vertex, 3), src(nrm, .normal, 3), src(col, .color, 4), src(uv0, .texcoord, 2), src(uv1, .texcoord, 2)], elements: [el])
        geo.materials = [material]
        node.geometry = geo
        node.boundingBox = (min: SCNVector3(SIMD3<Float>(-80, -5, -60)), max: SCNVector3(SIMD3<Float>(80, 90, 5)))
    }
}
