import Foundation
import SceneKit
import simd

/// The one water velocity field (cm/s, true tank cm) that bends the plants, carries the particles and the
/// micro-bubbles, and later the silt and the fish.
///
/// Driven by the canister filter, as in a real tank:
/// - the **outflow jet** from the glass lily pipe at the top of one end: a flat fan just under the surface
///   that spreads (width grows linearly with distance, speed falls as 1 / sqrt(width), momentum kept);
/// - the **circulation** it drives: one slow cell along the length of the tank (away from the outflow along
///   the top, down the far glass, back along the bottom, up to the intake), a stream function so it is
///   divergence free;
/// - the **intake** below the outflow, a gentle 1 / r^2 sink;
/// - slow **gusting** (the whole field breathes, never a fixed loop) and large, slow, divergence-free
///   **turbulence** that drifts through the tank.
///
/// The same maths runs in Swift (`flow(at:time:)`, for particles, bubbles, fish) and in Metal
/// (`AquariumFilterFlow.metalSource`, for the plant sway in the vertex shader). Keep the two in step.
/// The GPU gets four float4s per frame (`shaderUniforms(time:)`), named `aq_flowA ... aq_flowD`.
public final class AquariumFilterFlow: AquariumFlowField {
    /// Centre of the lily pipe's mouth and the unit direction the jet leaves it.
    public var outflow: SIMD3<Float>
    public var outflowDirection: SIMD3<Float>
    /// Jet speed at the mouth (cm/s) and the jet's half width there (cm).
    public var outflowSpeed: Float = 16
    public var jetWidth: Float = 2.2
    /// The intake strainer (centre) and its strength (cm^3/s over 4 pi).
    public var intake: SIMD3<Float>
    public var intakeStrength: Float = 40
    /// Peak speed of the tank-length circulation cell (cm/s).
    public var circulation: Float = 2.6
    /// Speed scale of the drifting turbulence (cm/s).
    public var turbulence: Float = 0.9
    /// Overall strength (volume could drive this later). 0 stops the filter.
    public var strength: Float = 1
    public let tank: AquariumTankSpec

    /// +1 when the outflow is at the right end (+x), -1 at the left.
    public var side: Float { outflow.x >= 0 ? 1 : -1 }

    public init(tank: AquariumTankSpec, outflow: SIMD3<Float>, direction: SIMD3<Float>, intake: SIMD3<Float>) {
        self.tank = tank
        self.outflow = outflow
        self.outflowDirection = simd_normalize(direction)
        self.intake = intake
    }

    /// Slow breathing of the filter flow: never periodic in practice (incommensurate rates).
    public func gust(_ t: Float) -> Float {
        0.80 + 0.11 * sin(0.083 * t + 1.3) + 0.07 * sin(0.211 * t + 0.4) + 0.05 * sin(0.467 * t + 2.1)
    }

    public func flow(at p: SIMD3<Float>, time: TimeInterval) -> SIMD3<Float> {
        let u = shaderUniforms(time: time)
        return AquariumFilterFlow.evaluate(p, u.0, u.1, u.2, u.3, waterline: tank.waterline, halfWidth: tank.width / 2, depth: tank.depth)
            + AquariumFilterFlow.plumeVelocity(p, plume, waterline: tank.waterline)
    }

    /// Round 4 (extras): the bubbler's plume, (x and z of the stone, y of its top, upwelling speed on the axis in cm/s),
    /// set by `AquariumEquipment` each update (speed 0: none; it follows the play state). Added to `flow(at:time:)`
    /// (motes, micro-bubbles, fish). The GPU copy (plants, pearls) cannot follow it per frame: `bakedPlume`, set by
    /// the scene while it builds, bakes the stone's position into `metalSource` at a fixed share of full speed.
    public var plume = SIMD4<Float>(0, 0, 0, 0)
    public static var bakedPlume: SIMD4<Float>?

    /// The plume: a rising core that widens with height (about 1 cm per 10 cm), water drawn in toward it low down
    /// and spreading out under the surface. Mirrors `aq_plume` in `metalSource`.
    public static func plumeVelocity(_ p: SIMD3<Float>, _ P: SIMD4<Float>, waterline: Float) -> SIMD3<Float> {
        guard P.w > 0.01 else { return .zero }
        let h = p.y - P.z
        if h < -2 { return .zero }
        let R = 1.6 + 0.10 * max(0, h)
        let dx = p.x - P.x, dz = p.z - P.y
        let r2 = dx * dx + dz * dz
        if r2 > 25 * R * R { return .zero }
        let rise = P.w * (1.6 / R).squareRoot() * exp(-r2 / (R * R)) * aqSmoothstep(-2, 1.5, h) * aqSmoothstep(0, 4, waterline - p.y)
        let r = max(0.3, r2.squareRoot())
        let entrain = -P.w * 0.18 * exp(-r2 / (9 * R * R)) * (1 - aqSmoothstep(0, 25, max(0, h)))
        let wl = (waterline - p.y) / 3.5
        let spread = P.w * 0.55 * exp(-wl * wl) * (r / (2.5 * R)) * exp(-r2 / (16 * R * R))
        let radial = (entrain + spread) / r
        return SIMD3(dx * radial, rise, dz * radial)
    }

    /// (aq_flowA, aq_flowB, aq_flowC, aq_flowD) for the shaders.
    public func shaderUniforms(time: TimeInterval) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let t = Float(time.truncatingRemainder(dividingBy: 100_000))
        let g = gust(t) * strength
        return (SIMD4(outflow, outflowSpeed * g),
                SIMD4(outflowDirection, jetWidth),
                SIMD4(intake, intakeStrength * g),
                SIMD4(circulation * g, turbulence * (0.6 + 0.4 * strength), side, t))
    }

    /// Install the per-frame uniforms on a material whose shader includes `metalSource`.
    public func setUniforms(on m: SCNMaterial, time: TimeInterval) {
        let u = shaderUniforms(time: time)
        m.setValue(NSValue(scnVector4: SCNVector4(u.0)), forKey: "aq_flowA")
        m.setValue(NSValue(scnVector4: SCNVector4(u.1)), forKey: "aq_flowB")
        m.setValue(NSValue(scnVector4: SCNVector4(u.2)), forKey: "aq_flowC")
        m.setValue(NSValue(scnVector4: SCNVector4(u.3)), forKey: "aq_flowD")
    }

    @inline(__always) static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { aqSmoothstep(a, b, x) }

    /// The field itself. Mirrors `metalSource` line for line.
    static func evaluate(_ p: SIMD3<Float>, _ A: SIMD4<Float>, _ B: SIMD4<Float>, _ C: SIMD4<Float>, _ D: SIMD4<Float>,
                         waterline: Float, halfWidth: Float, depth: Float) -> SIMD3<Float> {
        var v = SIMD3<Float>(repeating: 0)
        let t = D.w
        // outflow jet: a flat fan under the surface
        let O = SIMD3<Float>(A.x, A.y, A.z), dir = SIMD3<Float>(B.x, B.y, B.z)
        let d = p - O
        let s = simd_dot(d, dir)
        let perp = d - dir * s
        let sp = max(s, 0)
        let w = B.w + 0.22 * sp
        let wv = B.w * 0.8 + 0.07 * sp
        let pv = perp.y
        let ph2 = max(0, simd_dot(perp, perp) - pv * pv)
        let prof = exp(-ph2 / (w * w) - pv * pv / (wv * wv))
        let jet = A.w * sqrt(B.w / w) * prof * smooth(-3, 1, s)
        v += dir * jet
        // circulation cell along the tank (stream function, divergence free)
        let X = (p.x + halfWidth) / (2 * halfWidth), Y = max(0, min(1, p.y / waterline))
        let side = D.z
        v.x += side * D.x * sin(Float.pi * X) * cos(Float.pi * Y)
        v.y += -side * D.x * (waterline / (2 * halfWidth)) * cos(Float.pi * X) * sin(Float.pi * Y)
        // intake sink
        let I = SIMD3<Float>(C.x, C.y, C.z)
        let di = I - p
        let r2 = simd_dot(di, di) + 16
        v += di * (C.w / (r2 * sqrt(r2)))
        // slow drifting turbulence: each component depends only on the other two coordinates (divergence free)
        let T = D.y
        v.x += T * (0.6 * sin(0.13 * p.y + 0.31 * t + 1.7 * sin(0.05 * p.z + 0.11 * t)) + 0.4 * sin(0.29 * p.z - 0.47 * t + 0.9))
        v.y += T * 0.55 * (0.6 * sin(0.11 * p.x - 0.23 * t + 0.5) + 0.4 * sin(0.27 * p.z + 0.41 * t + 2.3))
        v.z += T * 0.75 * (0.6 * sin(0.12 * p.x + 0.19 * t + 2.0) + 0.4 * sin(0.21 * p.y - 0.37 * t + 4.1))
        // the glass, the floor and the surface: no flow through them
        v.x *= smooth(0, 5, halfWidth - abs(p.x))
        v.z *= smooth(0, 4, min(-p.z, depth + p.z))
        v.y *= smooth(0, 3, waterline - p.y) * smooth(2, 7, p.y)
        return v
    }

    /// Metal version of `evaluate`, for shader modifiers. Prepend it (before `#pragma arguments`) and
    /// declare `float4 aq_flowA; float4 aq_flowB; float4 aq_flowC; float4 aq_flowD;` as arguments.
    /// The tank constants are baked in by `metalSource(tank:)`.
    public static func metalSource(tank: AquariumTankSpec) -> String {
        let H = String(format: "%.3f", tank.waterline), W = String(format: "%.3f", tank.width / 2), Dp = String(format: "%.3f", tank.depth)
        var plumeFn = "float3 aq_plume(float3 p) { return float3(0.0); }"
        if let P = bakedPlume {
            let f = { (v: Float) in String(format: "%.3f", v) }
            plumeFn = """
            float3 aq_plume(float3 p) {
                float h = p.y - \(f(P.z));
                if (h < -2.0) return float3(0.0);
                float R = 1.6 + 0.10 * max(0.0, h);
                float dx = p.x - \(f(P.x)), dz = p.z - \(f(P.y));
                float r2 = dx * dx + dz * dz;
                if (r2 > 25.0 * R * R) return float3(0.0);
                float w = \(f(P.w));
                float rise = w * sqrt(1.6 / R) * exp(-r2 / (R * R)) * smoothstep(-2.0, 1.5, h) * smoothstep(0.0, 4.0, \(H) - p.y);
                float r = max(0.3, sqrt(r2));
                float entrain = -w * 0.18 * exp(-r2 / (9.0 * R * R)) * (1.0 - smoothstep(0.0, 25.0, max(0.0, h)));
                float wl = (\(H) - p.y) / 3.5;
                float spread = w * 0.55 * exp(-wl * wl) * (r / (2.5 * R)) * exp(-r2 / (16.0 * R * R));
                float radial = (entrain + spread) / r;
                return float3(dx * radial, rise, dz * radial);
            }
            """
        }
        return plumeFn + "\n" + """
        float3 aq_flow(float3 p, float4 A, float4 B, float4 C, float4 D) {
            float3 v = float3(0.0);
            float t = D.w;
            float3 O = A.xyz, dir = B.xyz;
            float3 d = p - O;
            float s = dot(d, dir);
            float3 perp = d - dir * s;
            float sp = max(s, 0.0);
            float w = B.w + 0.22 * sp;
            float wv = B.w * 0.8 + 0.07 * sp;
            float pv = perp.y;
            float ph2 = max(0.0, dot(perp, perp) - pv * pv);
            float prof = exp(-ph2 / (w * w) - pv * pv / (wv * wv));
            float jet = A.w * sqrt(B.w / w) * prof * smoothstep(-3.0, 1.0, s);
            v += dir * jet;
            float X = (p.x + \(W)) / (2.0 * \(W));
            float Y = clamp(p.y / \(H), 0.0, 1.0);
            float side = D.z;
            v.x += side * D.x * sin(3.14159265 * X) * cos(3.14159265 * Y);
            v.y += -side * D.x * (\(H) / (2.0 * \(W))) * cos(3.14159265 * X) * sin(3.14159265 * Y);
            float3 di = C.xyz - p;
            float r2 = dot(di, di) + 16.0;
            v += di * (C.w / (r2 * sqrt(r2)));
            float T = D.y;
            v.x += T * (0.6 * sin(0.13 * p.y + 0.31 * t + 1.7 * sin(0.05 * p.z + 0.11 * t)) + 0.4 * sin(0.29 * p.z - 0.47 * t + 0.9));
            v.y += T * 0.55 * (0.6 * sin(0.11 * p.x - 0.23 * t + 0.5) + 0.4 * sin(0.27 * p.z + 0.41 * t + 2.3));
            v.z += T * 0.75 * (0.6 * sin(0.12 * p.x + 0.19 * t + 2.0) + 0.4 * sin(0.21 * p.y - 0.37 * t + 4.1));
            v.x *= smoothstep(0.0, 5.0, \(W) - abs(p.x));
            v.z *= smoothstep(0.0, 4.0, min(-p.z, \(Dp) + p.z));
            v.y *= smoothstep(0.0, 3.0, \(H) - p.y) * smoothstep(2.0, 7.0, p.y);
            v += aq_plume(p);
            return v;
        }
        """
    }

    public static let metalArguments = """
    float4 aq_flowA;
    float4 aq_flowB;
    float4 aq_flowC;
    float4 aq_flowD;
    """
}
