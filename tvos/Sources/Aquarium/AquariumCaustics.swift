import Foundation
import Metal
import simd
import CoreGraphics

/// The water surface as a sum of travelling capillary-gravity waves, and the
/// caustics it focuses onto the bottom.
///
/// One wave set drives everything that should move together: the caustic
/// gobo on the key light, the light shafts (they sample the caustic texture),
/// and the normals of the surface seen from below (`surfaceTexture`). The
/// caustic intensity is physical in spirit: each point of the surface bends
/// the light by its slope, and the brightness on the bed is the inverse of
/// the area change of that mapping (1 / |det J|, J = I + D * Hessian(h)),
/// which gives the sharp folding lines of real caustics. Wavelengths and
/// directions are seeded and the frequencies follow the dispersion relation,
/// so the pattern never repeats within any practical time; the slow drift of
/// the filter current is added on top.
///
/// Cost: one compute dispatch per frame (1024 x 1024 caustic texels, 4
/// samples each, 32 waves) plus a mip generation and a 512 x 256 surface
/// texture. Under a millisecond on an M-series GPU; on the A15 drop the
/// caustic size to 512 if needed (`causticSize`).
public final class AquariumCaustics {
    public struct Wave { var dir: SIMD2<Float>; var k: Float; var amp: Float; var omega: Float; var phase: Float; var pad0: Float = 0; var pad1: Float = 0 }

    struct Params {
        var origin: SIMD2<Float>
        var size: SIMD2<Float>
        var time: Float
        var focus: Float
        var zScale: Float
        var gain: Float
        var drift: SIMD2<Float>
        var waveCount: UInt32
        var sharp: Float
        var blur: Float = 0
        var rippleCount: UInt32 = 0
        var agit = SIMD4<Float>(0, 0, 1, 0)
    }

    /// A ring of ripples on the surface (something broke it): centre (true x, z cm), start time (s),
    /// amplitude (cm), wavenumber (rad/cm), group speed (cm/s), decay (s) and packet width (cm). Drives
    /// the caustics and the surface normals together, like the wave set.
    public struct Ripple {
        public var center: SIMD2<Float>
        public var t0: Float
        public var amp: Float
        public var k: Float
        public var speed: Float
        public var decay: Float
        public var width: Float
        public init(center: SIMD2<Float>, t0: Float, amp: Float, k: Float = 2.6, speed: Float = 24, decay: Float = 1.3, width: Float = 1.6) {
            self.center = center; self.t0 = t0; self.amp = amp; self.k = k; self.speed = speed; self.decay = decay; self.width = width
        }
    }

    /// Active ripple rings (at most `maxRipples`; the sleeve's entry splash adds them). Old ones may stay;
    /// the kernel skips rings that have died away.
    public var ripples: [Ripple] = []
    public static let maxRipples = 8
    private var rippleBuffer: MTLBuffer?

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let causticPipeline: MTLComputePipelineState
    private let surfacePipeline: MTLComputePipelineState
    private let waveBuffer: MTLBuffer
    public private(set) var waves: [Wave]

    /// Caustic intensity on the bed (mean about 1), mipmapped. Used as the key light's gobo and by the shafts.
    public let causticTexture: MTLTexture
    /// Surface slope (x, z) in r, g and height (cm) in b, over the surface rectangle in true cm.
    public let surfaceTexture: MTLTexture

    /// World-space (apparent) rectangle the caustic texture covers: x, z of uv (0,0) and its extent.
    public let causticOrigin: SIMD2<Float>
    public let causticExtent: SIMD2<Float>
    public let zScale: Float
    /// Effective refraction distance (cm) used for focusing: water depth times (1 - 1/n).
    public var focus: Float
    public var gain: Float = 1
    /// Slow surface drift from the filter current, cm/s (true coordinates).
    public var drift = SIMD2<Float>(1.2, 0.3)
    /// Smear of the caustics along the bar (cm): the light bar is a long source, not a point.
    public var sourceBlur: Float = 0.6
    /// The filter outflow churning the surface: (x, z) true cm, radius cm, strength (0 = calm). Short,
    /// fast ripples there, in the caustics, the shafts and the surface mirror alike.
    public var agitation = SIMD4<Float>(0, 0, 1, 0)
    private let tank: AquariumTankSpec

    /// Speed of the waves relative to the physical dispersion relation.
    public let timeScale: Float = 0.4

    public init?(device: MTLDevice, tank: AquariumTankSpec, random: AquariumRandom, causticSize: Int = 1024,
                 causticOrigin: SIMD2<Float>, causticExtent: SIMD2<Float>) {
        self.device = device
        self.tank = tank
        self.zScale = tank.apparentDepthScale
        self.causticOrigin = causticOrigin
        self.causticExtent = causticExtent
        guard let q = device.makeCommandQueue() else { return nil }
        queue = q
        let lib: MTLLibrary
        do { lib = try device.makeLibrary(source: AQShaders.causticKernel, options: nil) } catch {
            print("Aquarium: caustic kernel failed to compile: \(error)"); return nil
        }
        guard let fc = lib.makeFunction(name: "aq_caustics"), let fs = lib.makeFunction(name: "aq_surface"),
              let pc = try? device.makeComputePipelineState(function: fc),
              let ps = try? device.makeComputePipelineState(function: fs) else { return nil }
        causticPipeline = pc; surfacePipeline = ps

        // Wave set. Mostly along the tank (the outflow at one end pushes the water lengthwise), with spread.
        var r = random.fork("surface.waves")
        var w = [Wave]()
        let n = 32
        for i in 0..<n {
            let t = (Float(i) + r.unit()) / Float(n)
            let lambda = exp(log(Float(2.4)) + t * (log(Float(18)) - log(Float(2.4))))
            let k = 2 * Float.pi / lambda
            let main: Float = r.unit() < 0.7 ? 0 : Float.pi * 0.5
            let ang = main + r.gauss() * 0.75 + (r.unit() < 0.5 ? 0 : Float.pi)
            // capillary-gravity dispersion, slowed (timeScale): the true rate decorrelates the pattern in
            // a tenth of a second, which reads as flicker on a screen; calm tanks look slower.
            let omega = sqrt(981 * k + 72.8 * k * k * k) * timeScale
            w.append(Wave(dir: SIMD2(cos(ang), sin(ang)), k: k, amp: pow(lambda, 2.1) * (0.6 + 0.8 * r.unit()),
                          omega: omega, phase: r.range(0, 2 * Float.pi)))
        }
        // Normalise amplitude so the curvature (what focuses light) has a chosen rms.
        let depth = tank.waterline - 9
        focus = depth * (1 - 1 / 1.333)
        var varH: Float = 0
        for v in w { let c = v.amp * v.k * v.k; varH += c * c * 0.5 * 0.375 }
        let targetRMS: Float = 0.33 / focus
        let s = targetRMS / sqrt(varH)
        for i in w.indices { w[i].amp *= s }
        waves = w
        guard let wb = device.makeBuffer(length: MemoryLayout<Wave>.stride * n, options: .storageModeShared) else { return nil }
        waveBuffer = wb
        _ = w.withUnsafeBytes { memcpy(wb.contents(), $0.baseAddress!, $0.count) }

        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: causticSize, height: causticSize, mipmapped: true)
        cd.usage = [.shaderRead, .shaderWrite]
        cd.storageMode = .private
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 512, height: 256, mipmapped: false)
        sd.usage = [.shaderRead, .shaderWrite]
        sd.storageMode = .private
        guard let ct = device.makeTexture(descriptor: cd), let st = device.makeTexture(descriptor: sd) else { return nil }
        causticTexture = ct; surfaceTexture = st
        gain = 1 / meanIntensity()
    }

    /// The mean of the caustic intensity over the bed, estimated on the CPU from the same formula.
    private func meanIntensity() -> Float {
        var sum: Float = 0; var count: Float = 0
        for j in 0..<48 { for i in 0..<48 {
            let p = SIMD2<Float>(Float(i) * 2.9 - 70, -Float(j) * 1.15)
            for t in [Float(0), 7.3, 19.1] {
                var H = SIMD3<Float>(repeating: 0)
                for v in waves {
                    let th = v.k * simd_dot(v.dir, p - drift * t) - v.omega * t + v.phase
                    let a2 = -v.amp * v.k * v.k * sin(th)
                    H += a2 * SIMD3(v.dir.x * v.dir.x, v.dir.x * v.dir.y, v.dir.y * v.dir.y)
                }
                let D = focus
                let det = (1 + D * H.x) * (1 + D * H.z) - D * D * H.y * H.y
                sum += 1 / max(abs(det), 0.06); count += 1
            }
        } }
        return sum / count
    }

    /// Recompute both textures for `time` (seconds). Deterministic. Blocks until the GPU is done so a
    /// render that follows sees the new textures (about a millisecond).
    /// `on`: live rendering passes the view's own command queue: the work is queued ahead of the frame that
    /// samples it (same queue, in order) and nothing waits. Offline (nil) it blocks until done (deterministic).
    public func update(time: TimeInterval, on liveQueue: MTLCommandQueue? = nil) {
        let t = Float(time.truncatingRemainder(dividingBy: 100_000))
        guard let cb = (liveQueue ?? queue).makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return }
        if rippleBuffer == nil { rippleBuffer = device.makeBuffer(length: MemoryLayout<Ripple>.stride * AquariumCaustics.maxRipples, options: .storageModeShared) }
        let live = Array(ripples.suffix(AquariumCaustics.maxRipples))
        if let rb = rippleBuffer, !live.isEmpty { _ = live.withUnsafeBytes { memcpy(rb.contents(), $0.baseAddress!, $0.count) } }
        let nr = UInt32(live.count)
        var p = Params(origin: causticOrigin, size: causticExtent, time: t, focus: focus, zScale: zScale, gain: gain,
                       drift: drift, waveCount: UInt32(waves.count), sharp: 0.06, blur: sourceBlur, rippleCount: nr, agit: agitation)
        enc.setComputePipelineState(causticPipeline)
        enc.setTexture(causticTexture, index: 0)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
        enc.setBuffer(waveBuffer, offset: 0, index: 1)
        enc.setBuffer(rippleBuffer, offset: 0, index: 2)
        dispatch(enc, causticPipeline, causticTexture)
        var ps = Params(origin: SIMD2(-tank.width / 2, -tank.depth), size: SIMD2(tank.width, tank.depth), time: t,
                        focus: focus, zScale: 1, gain: 1, drift: drift, waveCount: UInt32(waves.count), sharp: 0, rippleCount: nr, agit: agitation)
        enc.setComputePipelineState(surfacePipeline)
        enc.setTexture(surfaceTexture, index: 0)
        enc.setBytes(&ps, length: MemoryLayout<Params>.stride, index: 0)
        dispatch(enc, surfacePipeline, surfaceTexture)
        enc.endEncoding()
        if let blit = cb.makeBlitCommandEncoder() { blit.generateMipmaps(for: causticTexture); blit.endEncoding() }
        cb.commit()
        if liveQueue == nil { cb.waitUntilCompleted() }
    }

    /// The current caustic texture as an 8-bit grey image (intensity / 3), for look development.
    public func debugImage() -> CGImage? {
        let w = causticTexture.width, h = causticTexture.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.storageMode = .shared
        guard let tmp = device.makeTexture(descriptor: d), let cb = queue.makeCommandBuffer(), let bl = cb.makeBlitCommandEncoder() else { return nil }
        bl.copy(from: causticTexture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: w, height: h, depth: 1), to: tmp, destinationSlice: 0, destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        bl.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        var half = [UInt16](repeating: 0, count: w * h * 4)
        half.withUnsafeMutableBytes { tmp.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let v = Float(Float16(bitPattern: half[i * 4])) / 3
            let b = AQBitmap.byte(v)
            px[i * 4] = b; px[i * 4 + 1] = b; px[i * 4 + 2] = b
        }
        return AQBitmap.dataImage(width: w, height: h, rgba: px)
    }

    private func dispatch(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, _ tex: MTLTexture) {
        let tw = pso.threadExecutionWidth, th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        let groups = MTLSize(width: (tex.width + tw - 1) / tw, height: (tex.height + th - 1) / th, depth: 1)
        enc.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }
}
