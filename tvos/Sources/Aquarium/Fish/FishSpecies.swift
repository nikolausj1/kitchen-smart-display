import Foundation
import simd

// Species parameters for the shared fish rig. Everything a species needs to swim, look and
// behave is here; the rig (FishSwimShader, FishLocomotion, FishBrain, FishGeometry) is
// species-neutral. Lengths are in TOTAL-length units (nose s = 0 ... tail tip s = 1) unless
// the name says cm. Model space: nose +X, total length 1, x in [-0.5, 0.5], up +Y, the
// fish's right side +Z.
//
// Swim formulas adapted, with permission, from the KSK BAITS Bass Aquarium by kskbaits
// (docs/designs/aquarium-ksk-notes.md sections 3 and 5).

/// How a fish is built (Phase 0 bake-off, docs/designs/aquarium.md "Fish: how they are made").
public enum FishMethod: String, CaseIterable {
    /// A: procedural ring body, skin painted in code, procedural rayed fins, built eyes.
    case procedural = "A"
    /// B: the same ring body with the photo plates projected on it; fins cut from the photo.
    case photo = "B"
    /// C: the generated (Meshy) mesh with its PBR maps, swum by the same shader.
    case mesh = "C"
    /// D: the generated mesh with the photo plates re-projected onto it and baked into its own UV atlas
    /// (the puffer's recipe, FishPhotoSkin.photoOnMesh), the two flanks made to differ a little.
    case meshPhoto = "D"
}

/// Gaits. Tetras burst-and-coast; `steady` is continuous undulation. The two hooks are for
/// the next species: `hover` (pectoral and dorsal sculling, still body: puffer, angelfish,
/// gourami) and `bottomHop` (corydoras).
public enum FishGait: Equatable {
    case burstCoast
    case steady
    case hover
    case bottomHop
    /// Angelfish: pectoral rowing and median-fin rippling with a still, upright body, long glides,
    /// the tail as a rudder and only real tail beats in a dart (FishScull.swift).
    case scull
}

/// A fin as a thin grid between a base line and a tip line (KSK `gridGeometry` / `fillFin`), in
/// the side plane (s, h) of model space. Rays run from base(t) to tip(t).
public struct FishFinSpec {
    public enum Kind: Int { case dorsal, adipose, anal, caudal, pelvic, pectoral }
    public var kind: Kind
    /// Base line start and end (s, h). If `followBody`, h is an offset from the body's top (dorsal,
    /// adipose) or bottom (anal, pelvic) at that s.
    public var base0: SIMD2<Float>
    public var base1: SIMD2<Float>
    public var followBody: Bool
    /// Tip control points (s, h) for t = 0, 0.5, 1 (a quadratic through them).
    public var tip0: SIMD2<Float>
    public var tipMid: SIMD2<Float>
    public var tip1: SIMD2<Float>
    public var rays: Int
    /// Grid resolution along the base and along the rays.
    public var nt: Int = 14
    public var nr: Int = 8
    /// Opacity at the base and at the free edge (painted fins).
    public var baseAlpha: Float = 0.3
    public var tipAlpha: Float = 0.09
}

/// Pectoral fin: a fan from a hinge on the flank. Pose angle 0 = folded back along the flank,
/// pi/2 = straight out. The sheet is built at angle 0 and swung about the vertical axis through
/// the hinge by the swim shader.
public struct FishPectoralSpec {
    public var hinge: SIMD3<Float>          // right-side hinge (z > 0)
    public var length: Float
    public var spread: Float                // half angle of the fan (rad)
    public var droop: Float                 // outer edge tilted down (rad)
    public var rays: Int
}

public struct FishSpecies {
    public var id: String
    /// Mean total length (cm) and the spread (fraction, 1 sd) between individuals.
    public var lengthCM: Float
    public var lengthSpread: Float

    // Swim wave (KSK 5.1 / 5.2): amplitude envelope e0 + (1 - e0) s^2, wavelength in body lengths.
    public var waveE0: Float = 0.08
    public var wavelength: Float = 0.95
    /// Peak lateral tail amplitude (total-length units) at full drive.
    public var tailAmp: Float = 0.10
    /// Tail-beat frequency f = f0 + f1 * drive (Hz), capped.
    public var beatF0: Float = 3.0
    public var beatF1: Float = 6.0
    public var beatFMax: Float = 22
    /// Extra phase lag of the caudal fin behind the body wave (rad).
    public var caudalLag: Float = 0.9
    /// Pivot of turning bends (s), about the centre of mass.
    public var pivot: Float = 0.36

    // Locomotion (true cm, seconds).
    /// Thrust acceleration per unit drive (body lengths / s^2).
    public var thrustBL: Float = 9
    /// Forward glide time constant (s): how long a coast lasts.
    public var glideTau: Float = 0.32
    /// Sideways and vertical slip time constant (s).
    public var slipTau: Float = 0.07
    public var quadDrag: Float = 0.004
    /// Yaw rate caps (rad/s): beating, coasting, hovering, escaping.
    public var turnBeat: Float = 7
    public var turnCoast: Float = 1.6
    public var turnHover: Float = 0.9
    public var turnEscape: Float = 30
    public var pitchMax: Float = 0.55
    public var gait: FishGait = .burstCoast
    /// Burst and coast: speed band around the wanted speed (kick below lo, coast down from hi).
    public var coastLow: ClosedRange<Float> = 0.55...0.8
    public var coastHigh: ClosedRange<Float> = 1.2...1.55
    public var maxDrive: Float = 6

    // Life.
    public var breathHz: Float = 2.4
    public var pecHz: Float = 6.5
    public var gillS: Float = 0.165
    public var mouthS: Float = 0.03
    public var eye: SIMD4<Float> = SIMD4(0.066, 0.012, 0.029, 0.029)   // s, h, |z| of the centre, radius

    // Behaviour (cm, cm/s are derived from body lengths).
    public var depthBand: ClosedRange<Float> = 14...48
    public var cruiseBL: Float = 1.6
    public var schoolRadiusBL: Float = 7
    public var separationBL: Float = 1.25
    /// (silverdollar round 2) the hard spacing between two big fish of one school, centre to centre in body lengths
    /// (AquariumFishSchool.separateBig); used where `lengthCM > 12` or `hardSpacing` is set
    public var hardSpacingBL: Float = 0.75
    public var hardSpacing = false
    public var topologicalNeighbours = 7
    public var alignW: Float = 1.0
    public var cohesionW: Float = 0.45
    public var separationW: Float = 1.6
    public var wanderW: Float = 0.35
    public var escapeSpeedBL: Float = 14
    /// Round 4: seconds between one fish's darts off the school, and the dart's speed (cruise multiples). Tiger barbs
    /// dart every few seconds, rummy-noses hardly ever leave the school.
    public var dartEvery: ClosedRange<Float> = 4...16
    public var dartSpeed: Float = 2.4

    // Procedural fins (methods A and B) and the pectoral fan.
    public var fins: [FishFinSpec] = []
    public var pectoral: FishPectoralSpec
    /// Section exponents (back, belly, flank), KSK sectionPoint.
    public var sectionPow = SIMD3<Float>(0.82, 0.72, 0.85)

    // Method C fixes.
    /// Pectoral fold and scale for the mesh (its fins stick out stiffly).
    public var meshPecScale: Float = 0.62
    /// Squeeze of the mesh caudal fin toward the midline (its lobes splay sideways).
    public var meshTailFlatten: Float = 0.25
    /// Round 4: opacity of the mesh's median fins (the tetra's clear fins 0.42; a tiger barb's black dorsal is dense).
    public var meshFinOpacity: Float = 0.42
    /// Round 4: a tint multiplied over the mesh body's albedo (the rummy-nose's generated silver read as white plastic).
    public var meshBodyTint: SIMD3<Float>?
    /// Overnight (reeffish): a share of the skin's own albedo added as emission, so a warm-coloured reef fish keeps its
    /// colour under the blue actinic light (the white channels of a real reef light; orange pigment fluoresces a little).
    /// 0 off. The murk's `multiply` dims it with the rest of the fish.
    public var meshSkinGlow: Float = 0
    /// Fishlook: pectorals left inside a generated body group (the archerfish's TV level ships no pectoral group, so they
    /// drew as opaque white paddles of flank): body triangles with their centre between model x0 and x1 (nose +0.5) and
    /// more than zMin from the midline become a translucent fin part. nil: none.
    public var meshPecSplit: SIMD3<Float>?
    /// Fishlook: that split part's opacity.
    public var meshPecSplitOpacity: Float = 0.38
    /// Fishlook: how far the skin's silver texels go toward a mirror (the community skin's `fs_silver`; nil 0.35). The
    /// hatchetfish's flank is a mirror like the silver dollar's.
    public var meshSilver: Float?
    /// Fishlook follow-up: the community skin's neon-stripe test (cyan texels as a tetra's structural stripe: reflective,
    /// angle-shifting, bright in shade) scaled per species; 1 as before, 0 for a fish that is simply blue (the blue tang).
    public var meshNeon: Float = 1
    /// Reefremake r2: the merged pectorals' opacity (nil: 0.2 as before). A tang rows with its pectorals; at 0.2 the
    /// paddles vanished against the flank.
    public var meshPecOpacity: Float?

    /// Round 4: the built eye laid over the generated mesh's painted one (where `fish.json` has a measured `mesh.eye`),
    /// its look, and how freely the eyes roam (Eyes/FishGaze.swift).
    public var meshBuiltEyes = true
    public var eyeLook = FishEyeLook.silver
    /// Dome radius over the measured iris radius, and how far its pole stands out of the head (fraction of its depth).
    public var eyeScale: Float = 1.06
    public var eyeBulge: Float = 0.36   // (the TV pass: at 0.45 the domes read as googly eyes)
    public var gazeRoam: Float = 1

    /// Sculling species (angelfish): tall-fin, ventral-filament and scull-gait constants (FishScull.swift).
    public var scull: FishScullSpec?

    /// Size relative to life size (1 = the numbers above; `scaled(by:)` sets it). Brains scale their
    /// absolute margins (glass, floor, reaction reach) with it.
    public var sizeScale: Float = 1
    /// Time stretch of the motor's fixed-duration events (C-start stages, flicks, saccade waits): sqrt of
    /// the size scale, as everything else (`scaled(by:)`).
    public var timeScale: Float = 1

    public init(id: String, lengthCM: Float, lengthSpread: Float, pectoral: FishPectoralSpec) {
        self.id = id; self.lengthCM = lengthCM; self.lengthSpread = lengthSpread; self.pectoral = pectoral
    }

    /// The species at `k` times life size, dynamically similar (Froude scaling): a fish k times longer
    /// moves sqrt(k) times faster in cm/s but sqrt(k) times slower in body lengths per second, beats its
    /// tail and fins sqrt(k) times slower, glides sqrt(k) times longer and turns sqrt(k) times slower, so
    /// a big fish reads as a big fish, not a sped-up small one. Lengths in body lengths (school spacing,
    /// separation, avoidance look-ahead) follow the body automatically.
    public func scaled(by k: Float) -> FishSpecies {
        guard k > 0, abs(k - 1) > 1e-4 else { return self }
        var s = self
        let ts = sqrt(k)
        s.lengthCM *= k
        s.sizeScale *= k
        s.timeScale *= ts
        s.beatF0 /= ts; s.beatF1 /= ts; s.beatFMax /= ts
        s.pecHz /= ts; s.breathHz /= ts
        s.thrustBL /= k                      // BL / s^2
        s.glideTau *= ts; s.slipTau *= ts
        s.quadDrag /= k                      // (cm/s)^2 term: cm/s grow by sqrt(k)
        s.turnBeat /= ts; s.turnCoast /= ts; s.turnHover /= ts; s.turnEscape /= ts
        s.cruiseBL /= ts; s.escapeSpeedBL /= ts
        if var sc = s.scull {
            sc.pecAccelBL /= k
            sc.glideTau *= ts; sc.lateralTau *= ts; sc.verticalTau *= ts
            sc.yawAccel /= k
            sc.rippleHz /= ts
            sc.dartTime = (sc.dartTime.lowerBound * ts)...(sc.dartTime.upperBound * ts)
            s.scull = sc
        }
        return s
    }

    /// Cardinal tetra, Paracheirodon axelrodi. Measurements read off the side and top plates
    /// (art-src/aquarium/fish/tetra), in total-length units on the nose to tail-base axis.
    public static var cardinalTetra: FishSpecies {
        var s = FishSpecies(id: "tetra", lengthCM: 3.5, lengthSpread: 0.07,
                            pectoral: FishPectoralSpec(hinge: SIMD3(0.178, -0.046, 0.036), length: 0.13, spread: 0.32, droop: 0.35, rays: 10))
        // round 4: the built eye over the mesh's painted one: silver round a big pupil, blue-green over the top
        s.eyeLook = FishEyeLook(inner: SIMD3(0.9, 0.86, 0.7), outer: SIMD3(0.42, 0.44, 0.43), upper: SIMD3(0.25, 0.55, 0.62))
        s.fins = [
            FishFinSpec(kind: .dorsal, base0: SIMD2(0.405, -0.006), base1: SIMD2(0.49, -0.006), followBody: true,
                        tip0: SIMD2(0.545, 0.188), tipMid: SIMD2(0.535, 0.150), tip1: SIMD2(0.505, 0.102), rays: 10, nt: 12, nr: 8),
            FishFinSpec(kind: .adipose, base0: SIMD2(0.708, -0.004), base1: SIMD2(0.752, -0.004), followBody: true,
                        tip0: SIMD2(0.728, 0.062), tipMid: SIMD2(0.748, 0.064), tip1: SIMD2(0.762, 0.050), rays: 1, nt: 6, nr: 4,
                        baseAlpha: 0.5, tipAlpha: 0.32),
            FishFinSpec(kind: .anal, base0: SIMD2(0.57, 0.006), base1: SIMD2(0.735, 0.004), followBody: true,
                        tip0: SIMD2(0.635, -0.168), tipMid: SIMD2(0.69, -0.105), tip1: SIMD2(0.745, -0.06), rays: 18, nt: 16, nr: 8),
            FishFinSpec(kind: .pelvic, base0: SIMD2(0.43, 0.006), base1: SIMD2(0.468, 0.006), followBody: true,
                        tip0: SIMD2(0.505, -0.158), tipMid: SIMD2(0.505, -0.13), tip1: SIMD2(0.49, -0.104), rays: 7, nt: 6, nr: 6),
            FishFinSpec(kind: .caudal, base0: SIMD2(0.758, -0.030), base1: SIMD2(0.758, 0.032), followBody: false,
                        tip0: SIMD2(0.985, -0.118), tipMid: SIMD2(0.872, -0.016), tip1: SIMD2(0.998, 0.086), rays: 19, nt: 22, nr: 10,
                        baseAlpha: 0.42, tipAlpha: 0.12)
        ]
        return s
    }
}
