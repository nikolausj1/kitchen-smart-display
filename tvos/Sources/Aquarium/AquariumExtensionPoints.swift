import Foundation
import SceneKit
import simd

// Extension points for the parts of the tank that other workers build next,
// each in its own file. AquariumScene only knows these protocols; it owns the
// update order and hands every component the same context.
//
// Coordinates: everything here is in TRUE tank centimetres (see
// AquariumTankSpec). Attach nodes under `AquariumScene.waterRoot`; that node
// applies the apparent-depth scale for rendering, so simulation code never
// sees it.

/// The fixed dimensions of the tank and where the water stands.
public struct AquariumTankSpec {
    /// Interior width (x), height (y) and depth (z) in cm. The front glass is exactly the 65 inch Frame TV.
    public var width: Float = 144
    public var height: Float = 81
    public var depth: Float = 55
    /// Height of the water surface above the tank floor (cm).
    public var waterline: Float = 77
    /// Apparent depth from refraction at the front glass, for a paraxial viewer: things at true depth z look
    /// as if they were at z / n (n = 1.333). Applied as a z scale on `waterRoot`. 1 disables it.
    public var apparentDepthScale: Float = 0.75
    /// Glass thickness (cm), for edges and seams.
    public var glass: Float = 1.2

    public init() {}

    public var xRange: ClosedRange<Float> { -width / 2 ... width / 2 }
    public var zRange: ClosedRange<Float> { -depth ... 0 }
}

/// Per-frame context shared by every component.
public struct AquariumContext {
    /// Scene time in seconds (deterministic; the only clock).
    public var time: TimeInterval
    /// Time since the previous update (0 on the first one, and on a seek).
    public var dt: TimeInterval
    public var tank: AquariumTankSpec
    /// The water's motion. Always present (a gentle constant drift until a real field is installed).
    public var flow: AquariumFlowField
    /// Recent startles in the tank (sleeve splash, landing, ...).
    public var disturbances: [AquariumDisturbance]
    /// Height of the sand at (x, z), true cm. Use it to rest things on the bed.
    public var sandHeight: (Float, Float) -> Float
}

/// Anything that lives in the tank and moves with time.
public protocol AquariumComponent: AnyObject {
    /// Root node, added under `AquariumScene.waterRoot` (true cm).
    var node: SCNNode { get }
    /// Advance to `context.time`. Must be a pure function of (seed, time) or of state integrated from
    /// earlier calls with fixed steps, never of the wall clock or unseeded randomness.
    func update(context: AquariumContext)
}

/// Driftwood, the rock group, the cave. Static in the main. The default is `AquariumScape`
/// (AquariumHardscapeScape.swift), which also exposes landing spots and the cave.
public protocol AquariumHardscape: AquariumComponent {
    /// Signed distance (cm) from a point to the nearest hardscape surface, for animals to avoid and
    /// for sleeves to land on. Positive outside.
    func distance(to point: SIMD3<Float>) -> Float
}

/// Stems, swords, crypts, carpet, moss, floaters. Sway from the shared flow field.
public protocol AquariumPlants: AquariumComponent {
    /// Points where an animal can hide (tall stems, behind the sword), with a radius.
    var coverPoints: [(position: SIMD3<Float>, radius: Float)] { get }
}

/// A plant stem, or a tight clump of stems, that an animal should weave around rather than swim through.
/// True cm. `softness` 0 is a woody stem to steer round; 1 is leaves that simply part (see `AquariumPlantPusher`).
public struct AquariumStemObstacle {
    public var base: SIMD3<Float>
    public var height: Float
    public var radius: Float
    public var softness: Float
    public init(base: SIMD3<Float>, height: Float, radius: Float, softness: Float) {
        self.base = base; self.height = height; self.radius = radius; self.softness = softness
    }
}

/// A body moving through the water that leaves and stems should bend away from: a fish, a falling or
/// resting sleeve. Components append these to `AquariumScene.plantPushers` during their update; the plants
/// read them at their next update (one frame later), then the scene clears the list.
public struct AquariumPlantPusher {
    public var position: SIMD3<Float>
    /// Reach of the push (cm): roughly the body's half-size plus the water it drags.
    public var radius: Float
    /// Velocity of the body (cm/s). A still body (a resting sleeve) holds leaves aside; a fast one flicks them.
    public var velocity: SIMD3<Float>
    public init(position: SIMD3<Float>, radius: Float, velocity: SIMD3<Float>) {
        self.position = position; self.radius = radius; self.velocity = velocity
    }
}

/// Optional second face of the plants: what animals steer around, and what bends the plants.
/// `AquariumScene` hands the frame's pushers over just before the plants update.
public protocol AquariumPlantInteraction: AnyObject {
    var stemObstacles: [AquariumStemObstacle] { get }
    func setPushers(_ pushers: [AquariumPlantPusher])
}

/// The one water velocity field (cm/s) that bends the plants, carries the particles and the silt, and
/// pushes the fish. Must be cheap: it is sampled thousands of times per frame.
public protocol AquariumFlowField: AnyObject {
    func flow(at position: SIMD3<Float>, time: TimeInterval) -> SIMD3<Float>
}

/// Fish, the crayfish, shrimp, the snail. One component per species or group is fine.
public protocol AquariumAnimals: AquariumComponent {}

/// The falling album sleeve(s). Raises disturbances through `AquariumScene.disturb(_:)`.
public protocol AquariumSleeve: AquariumComponent {}

/// A startle in the water: where, how strong (0...1, a splash is about 1), and when it happened.
public struct AquariumDisturbance {
    public var position: SIMD3<Float>
    public var strength: Float
    public var time: TimeInterval
    public init(position: SIMD3<Float>, strength: Float, time: TimeInterval) {
        self.position = position; self.strength = strength; self.time = time
    }
}

/// Fallback flow (bare tank, `options.scape` off): a slow lengthwise drift near the top from the outflow at the left end, a slower
/// return lower down. Replace with the real field (`AquariumScene.flowField = ...`).
public final class AquariumConstantFlow: AquariumFlowField {
    public var waterline: Float
    public init(waterline: Float) { self.waterline = waterline }
    public func flow(at p: SIMD3<Float>, time: TimeInterval) -> SIMD3<Float> {
        let k = (p.y / waterline) * 2 - 1
        return SIMD3<Float>(1.2 * k, 0, 0)
    }
}
