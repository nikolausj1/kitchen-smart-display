import Foundation
import simd

// The puffer: a young Mbu-style freshwater puffer, 20 cm. Numbers read off the side, top and front
// plates (art-src/aquarium/fish/puffer, see scripts/aquarium/pack_puffer.py) in total-length units:
// model space nose +X, length 1, s = 0.5 - x from the nose (0) to the tail tip (1), up +Y, the fish's
// right side +Z (Fish/README.md "Model space").
//
// A puffer does not swim like other fish: the body is nearly rigid; it hovers and manoeuvres by
// fanning the pectorals and flapping the dorsal and anal fins side to side in unison, steers with the
// tail fin as a rudder and uses the tail only for bursts. So it has its own motor (PufferMotor), its
// own swim shader (PufferShader) and its own brain (AquariumPuffer), and shares the ring body, the
// outline, the asset loader and the materials' water medium with the rest of the fish rig.

extension FishSpecies {
    /// The species entry for the shared rig (assets, outline, ring body). The puffer's own numbers are
    /// in `PufferSpec`.
    public static var puffer: FishSpecies {
        var s = FishSpecies(id: "puffer", lengthCM: 20, lengthSpread: 0.03,
                            pectoral: FishPectoralSpec(hinge: SIMD3(0.285, 0.008, 0.1), length: 0.095, spread: 0.45, droop: 0, rays: 12))
        s.gait = .hover
        s.waveE0 = 0
        s.wavelength = 1.1
        s.tailAmp = 0.07
        s.beatF0 = 2.5
        s.beatF1 = 2.0
        s.pivot = 0.36
        s.glideTau = 0.6
        s.turnHover = 1.1
        s.depthBand = 12...60
        s.cruiseBL = 0.4
        s.breathHz = 1.1
        s.gillS = 0.24
        s.mouthS = 0.035
        s.eye = SIMD4(0.092, 0.022, 0.07, 0.027)
        // round in section, a slightly fuller belly
        s.sectionPow = SIMD3<Float>(0.78, 0.66, 0.8)
        return s
    }
}

/// A rounded paddle fin (dorsal, anal, caudal) in the side plane: a base line on the body and a tip
/// curve (quadratic through three points), both (s, h). `followBody`: the base heights are offsets
/// from the body's top (dorsal) or bottom (anal).
public struct PufferFinSpec {
    public enum Kind { case dorsal, anal, caudal }
    public var kind: Kind
    public var base0: SIMD2<Float>
    public var base1: SIMD2<Float>
    public var followBody: Bool
    public var tip0: SIMD2<Float>
    public var tipMid: SIMD2<Float>
    public var tip1: SIMD2<Float>
    public var rays: Int
}

/// Everything about the puffer that the shared FishSpecies has no slot for.
public struct PufferSpec {
    public var lengthCM: Float = 20

    // Fins (the side plate, total-length units).
    // (motion 3 round 2, sweep 8 "no working fins": a young Mbu's soft dorsal and anal are its propellers, broad and rounded;
    // a quarter taller and a little longer at the base than the plate's half-folded ones, so their sculling reads)
    public var dorsal = PufferFinSpec(kind: .dorsal, base0: SIMD2(0.635, -0.008), base1: SIMD2(0.728, -0.008), followBody: true,
                                      tip0: SIMD2(0.68, 0.2), tipMid: SIMD2(0.75, 0.19), tip1: SIMD2(0.772, 0.115), rays: 13)
    public var anal = PufferFinSpec(kind: .anal, base0: SIMD2(0.66, 0.008), base1: SIMD2(0.735, 0.008), followBody: true,
                                    tip0: SIMD2(0.7, -0.175), tipMid: SIMD2(0.768, -0.165), tip1: SIMD2(0.782, -0.095), rays: 11)
    public var caudal = PufferFinSpec(kind: .caudal, base0: SIMD2(0.79, -0.04), base1: SIMD2(0.79, 0.044), followBody: false,
                                      tip0: SIMD2(0.975, -0.085), tipMid: SIMD2(1.0, 0.0), tip1: SIMD2(0.975, 0.086), rays: 16)
    /// Pectoral fan: hinge (s, h; |z| comes from the body surface), length of its base (vertical),
    /// ray length, fan spread (rad).
    public var pecHinge = SIMD2<Float>(0.288, 0.01)
    public var pecBase: Float = 0.05
    public var pecLength: Float = 0.12   // (motion 3 round 2: 0.088; the fan read as a smudge)
    public var pecSpread: Float = 1.75

    // Eyes: centre (s, h) and radius; |z| is set from the body surface so that `eyeProtrude` of the
    // radius stands out of the skin.
    public var eyeSH = SIMD2<Float>(0.092, 0.024)
    public var eyeRadius: Float = 0.036   // owner, round 4: a little bigger (was 0.0275), the eyes are its feature (motion 3 round 2: 0.036, was 0.03)
    public var eyeProtrude: Float = 0.48

    // Inflation: the body swells toward an ellipsoid of half length `inflateA` along the body about
    // s = `inflateS`, radius `inflateB`, its axis `inflateY` below the body axis (the belly swells
    // most, the head and the tail peduncle least).
    public var inflateS: Float = 0.36
    public var inflateA: Float = 0.275
    public var inflateB: Float = 0.215
    public var inflateY: Float = -0.022

    // Hover locomotion (true cm, s; BL = body lengths).
    /// Fin-driven acceleration available forward, backward, sideways, vertically (BL / s^2).
    public var accelForward: Float = 1.1
    public var accelBack: Float = 0.45
    public var accelSide: Float = 0.25
    public var accelVertical: Float = 0.45
    /// Yaw acceleration available on the spot (rad / s^2) and the yaw rate cap (rad / s).
    public var yawAccel: Float = 3.2
    public var yawRateMax: Float = 1.1
    /// Linear drag time constants: forward, sideways, vertical (s). A puffer is a blunt body: short.
    public var dragForward: Float = 0.9
    public var dragSide: Float = 0.35
    public var dragVertical: Float = 0.45
    /// Cruise speed (BL / s) and the top speed of a tail burst.
    public var cruiseBL: Float = 0.42
    public var burstBL: Float = 2.2
    /// Nose-down limit for inspecting the bottom (rad).
    public var pitchDown: Float = 0.62
    public var pitchUp: Float = 0.35

    // Fins: beat rates (Hz) at rest and at full demand.
    // (motion 3 round 2: 3.2 to 7.5 Hz, was 1.6 to 6.5: the dorsal and anal scull fast even when it hovers)
    public var medianHz: ClosedRange<Float> = 3.2...7.5
    public var pecHz: ClosedRange<Float> = 2.6...8.5

    // Behaviour.
    /// Unprompted puffs: random spacing between these (s). Never a fixed timer.
    /// (motion 3: inflating is a stress reaction a display tank almost never shows; 900 to 2400 s, was 150 to 480)
    public var puffInterval: ClosedRange<Float> = 900...2400
    /// Chance that a close, strong disturbance makes it puff.
    /// (motion 3: 0.06, was 0.45; every album change startled it and it ballooned in about one song in three)
    public var puffOnStartle: Float = 0.06
    /// Where it likes to be: the front glass band (true z) and the height band (true y).
    public var frontBand: ClosedRange<Float> = -24 ... -8   // round 3: off the glass (at 1.8x, -32 to -14 cm)
    /// (Low in the tank, round 2: the angelfish own the upper water, so the big fish do not share a patch.)
    public var heightBand: ClosedRange<Float> = 12...31   // round 3: lower, so its screen disc stays under the angelfish (round 4 at 1.3x: 31, was 27)
    /// sqrt of the size scale (`scaled(by:)`): stretches the motor's fixed timings (gulps, flurries).
    public var timeScale: Float = 1

    public init() {}

    /// The puffer at `k` times life size, dynamically similar like `FishSpecies.scaled(by:)`: speeds in
    /// body lengths per second and fin beat rates sqrt(k) times lower, accelerations in body lengths per
    /// second squared k times lower, drag times sqrt(k) longer; the front band moves back with the body.
    public func scaled(by k: Float) -> PufferSpec {
        guard k > 0, abs(k - 1) > 1e-4 else { return self }
        var s = self
        let ts = sqrt(k)
        s.lengthCM *= k
        s.timeScale *= ts
        s.accelForward /= k; s.accelBack /= k; s.accelSide /= k; s.accelVertical /= k
        s.yawAccel /= k; s.yawRateMax /= ts
        s.dragForward *= ts; s.dragSide *= ts; s.dragVertical *= ts
        s.cruiseBL /= ts; s.burstBL /= ts
        s.medianHz = (medianHz.lowerBound / ts)...(medianHz.upperBound / ts)
        s.pecHz = (pecHz.lowerBound / ts)...(pecHz.upperBound / ts)
        s.frontBand = (frontBand.lowerBound * ts)...(frontBand.upperBound * k)
        return s
    }
}
