import Foundation
import simd

/// The one seeded random source everyone in the tank shares (SplitMix64).
/// Never use `Double.random` or the system generator in scene code: offline
/// renders must be reproducible from (seed, time) alone. Derive a stream per
/// subsystem with `fork(_:)` so adding a consumer does not shift the others.
public struct AquariumRandom: RandomNumberGenerator {
    private var state: UInt64

    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// An independent stream for a named subsystem ("sand", "particles", "fish.tetra").
    public func fork(_ label: String) -> AquariumRandom {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in label.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
        return AquariumRandom(seed: state ^ h)
    }

    /// Uniform in [0, 1).
    public mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
    /// Roughly normal (sum of uniforms), mean 0, sd 1.
    public mutating func gauss() -> Float { (unit() + unit() + unit() + unit() - 2) * 1.732 }
}

/// Stateless hash noise for procedural textures and placement (CPU side).
/// Deterministic for a given seed; matches nothing on the GPU on purpose.
public enum AQNoise {
    @inline(__always) public static func hash(_ x: Int32, _ y: Int32, _ seed: UInt32) -> Float {
        var h = UInt32(bitPattern: x) &* 0x8DA6_B343 ^ UInt32(bitPattern: y) &* 0xD816_3841 ^ seed &* 0xCB1A_B31F
        h = (h ^ (h >> 13)) &* 0x5BD1_E995
        h ^= h >> 15
        return Float(h & 0x00FF_FFFF) / Float(0x0100_0000)
    }

    /// Value noise in [0, 1], optionally periodic (period in cells, 0 = none).
    public static func value(_ x: Float, _ y: Float, seed: UInt32, period: Int32 = 0) -> Float {
        let xi = Int32(floor(x)), yi = Int32(floor(y))
        let fx = x - floor(x), fy = y - floor(y)
        let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
        func w(_ v: Int32) -> Int32 { period > 0 ? ((v % period) + period) % period : v }
        let a = hash(w(xi), w(yi), seed), b = hash(w(xi + 1), w(yi), seed)
        let c = hash(w(xi), w(yi + 1), seed), d = hash(w(xi + 1), w(yi + 1), seed)
        return (a + (b - a) * ux) * (1 - uy) + (c + (d - c) * ux) * uy
    }

    public static func fbm(_ x: Float, _ y: Float, octaves: Int, seed: UInt32, period: Int32 = 0) -> Float {
        var sum: Float = 0, amp: Float = 0.5, f: Float = 1, norm: Float = 0
        for o in 0..<octaves {
            let p = period > 0 ? period * Int32(f) : 0
            sum += amp * value(x * f, y * f, seed: seed &+ UInt32(o) &* 101, period: p)
            norm += amp; amp *= 0.5; f *= 2
        }
        return sum / norm
    }
}
