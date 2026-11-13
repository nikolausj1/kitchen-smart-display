import Foundation
import CoreGraphics
import simd

/// Round 4: how a species' built eye looks (the dome laid over a generated mesh's painted eye).
public struct FishEyeLook {
    /// Iris colour at the pupil's edge (the bright ring) and at the rim.
    public var inner: SIMD3<Float>
    public var outer: SIMD3<Float>
    /// An upper-iris tint (rummy-nose and glowlight red, angelfish red-brown); nil: none.
    public var upper: SIMD3<Float>?
    /// Pupil radius and the iris's outer edge in the dome's UV disc (0.5 is the dome's equator; a dome sunk into the
    /// head shows less: FishTemplate.meshEyeLook rescales these to the part that stands out).
    public var pupil: Float = 0.19
    public var iris: Float = 0.5
    /// Skin round the eye (the dome's outer band blends into it).
    public var rim: SIMD3<Float> = SIMD3(0.14, 0.14, 0.13)   // (dark: a pale rim read as a googly white ring at the TV level)
    public init(inner: SIMD3<Float>, outer: SIMD3<Float>, upper: SIMD3<Float>? = nil, pupil: Float = 0.19, iris: Float = 0.5,
                rim: SIMD3<Float> = SIMD3(0.14, 0.14, 0.13)) {
        self.inner = inner; self.outer = outer; self.upper = upper; self.pupil = pupil; self.iris = iris; self.rim = rim
    }
    /// A silvery tetra eye: a bright gold-silver ring round a big black pupil.
    public static let silver = FishEyeLook(inner: SIMD3(0.78, 0.74, 0.6), outer: SIMD3(0.42, 0.42, 0.4))
}

enum FishEyePainter {
    @inline(__always) private static func ss(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }
    @inline(__always) private static func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

    private static var cache: [String: CGImage] = [:]

    /// The dome's texture (UV a disc, the outward pole at the centre): a crisp black pupil with a faint blue-black
    /// sheen, the bright inner iris ring, radial streaks, the iris darkening toward its rim, then a dark limbal ring
    /// fading into the skin. The pupil is slightly oval (wider front to back), as in most fish.
    static func eye(_ look: FishEyeLook, size S: Int = 256, seed: UInt32 = 11) -> CGImage? {
        let key = "\(look.inner)\(look.outer)\(String(describing: look.upper))\(look.pupil)\(look.iris)\(look.rim)\(S)"
        if let c = cache[key] { return c }
        var px = [UInt8](repeating: 255, count: S * S * 4)
        for y in 0..<S {
            for x in 0..<S {
                let dx = (Float(x) + 0.5) / Float(S) * 2 - 1, dy = (Float(y) + 0.5) / Float(S) * 2 - 1
                let r = sqrt(dx * dx + dy * dy), az = atan2(dy, dx)
                let rp = sqrt(dx * dx * 0.82 + dy * dy)   // the pupil a little wider than tall
                var c: SIMD3<Float>
                let pe = look.pupil
                if rp < pe {
                    c = SIMD3(0.0, 0.0, 0.002) + SIMD3(0.0, 0.003, 0.008) * (1 - rp / pe)
                } else if r < look.iris {
                    let t = (rp - pe) / max(0.05, look.iris - pe)
                    var iris = mix3(look.inner, look.outer, ss(0.0, 0.75, t))
                    if let u = look.upper { iris = mix3(iris, u, ss(0.1, -0.75, dy) * 0.85) }   // v down: negative dy is up
                    let streak = pow(abs(sin(az * 23 + AQNoise.hash(Int32((az * 60).rounded()), 3, seed) * 3)), 14) * 0.12
                    c = iris * (0.86 + 0.24 * AQNoise.value(az * 6 + 10, t * 4, seed: seed)) * (1 - streak)
                    // a thin dark edge at the pupil, the iris darkening into its rim
                    c *= 1 - (1 - ss(0, 0.1, t)) * 0.55 - ss(0.78, 1, t) * 0.5
                } else {
                    let t = ss(look.iris, look.iris + 0.3, r)
                    c = mix3(SIMD3(0.07, 0.07, 0.065), look.rim, t)
                }
                let o = (y * S + x) * 4
                px[o] = AQBitmap.byte(c.x); px[o + 1] = AQBitmap.byte(c.y); px[o + 2] = AQBitmap.byte(c.z)
            }
        }
        let img = AQBitmap.image(width: S, height: S, rgba: px)
        if let i = img { cache[key] = i }
        return img
    }
}
