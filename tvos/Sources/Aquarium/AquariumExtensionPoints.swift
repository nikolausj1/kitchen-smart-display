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
    /// Round 4 (lead): 73, was 77. About 6 cm of air shows under the top frame, where the net's handle, the
    /// drips, the album leaving and a fish leaping out of the net happen (77 left about 2 cm in view).
    public var waterline: Float = 73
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

/// The old sleeve, once its song is over (round 3, Justin 2026-11-11: one album in view at a time). It lies
/// flat, face down and dusted with sand, until it is buried or an animal hauls it out of view.
public struct AquariumRetiredSleeve {
    public var id: Int
    /// Centre (true cm) and orientation of the square.
    public var position: SIMD3<Float>
    public var orientation: simd_quatf
    /// Edge length (cm).
    public var side: Float
    /// 0 lying in the open ... 1 fully under the sand (nothing left to take hold of).
    public var buried: Float
    public init(id: Int, position: SIMD3<Float>, orientation: simd_quatf, side: Float, buried: Float) {
        self.id = id; self.position = position; self.orientation = orientation; self.side = side; self.buried = buried
    }
}

/// The hauling face of the sleeve component: an animal (the crayfish) can take hold of the retired sleeve and
/// drag it out of view. The sleeve component stays the owner of the sleeve's pose, the furrow in the sand and
/// the silt; the hauler only says where its grip is. Reached through `AquariumScene.sleeveHauling`.
public protocol AquariumSleeveHauling: AnyObject {
    /// The retired sleeve, if there is one lying loose and nobody holds it.
    var retiredSleeve: AquariumRetiredSleeve? { get }
    /// Take hold. False if it has gone or is held. From now on call `haul` every update until `endHaul`.
    func beginHaul(id: Int) -> Bool
    /// Where the grip is now (true cm, a point on the sleeve's rim) and how fast it moves (cm/s). The sleeve
    /// follows: it scrapes along the sand behind the grip, lifts a little at the held edge, ploughs and silts.
    func haul(id: Int, grip: SIMD3<Float>, velocity: SIMD3<Float>)
    /// Let go. `outOfView`: the sleeve is hidden (behind hardscape or past the tank's end) and can be removed;
    /// otherwise it stays where it lies and goes back to burying.
    func endHaul(id: Int, outOfView: Bool)
}

/// A startle in the water: where, how strong (0...1, a splash is about 1), and when it happened.
public struct AquariumDisturbance {
    public var position: SIMD3<Float>
    public var strength: Float
    public var time: TimeInterval
    /// Round 4 (tap the glass, `AquariumScene.tapGlass`): set when this is a knock on the glass rather than a
    /// splash. `position` is then the knock point on the glass, so a reader that ignores this field still sees a
    /// sensible point startle there; a reader that wants the whole tank to flinch asks `felt(at:)` per animal.
    public var glassTap: AquariumGlassTap?
    public init(position: SIMD3<Float>, strength: Float, time: TimeInterval) {
        self.position = position; self.strength = strength; self.time = time
    }
}

/// A knock on the glass (see `AquariumTapGlass.swift`): which pane, where it was struck, which way is into the tank,
/// and how fast the flinch sweeps through the water (cm/s, nearest animals first).
public struct AquariumGlassTap {
    public var side: AquariumGlassSide
    public var knock: SIMD3<Float>
    public var inward: SIMD3<Float>
    public var sweepSpeed: Float
    public init(side: AquariumGlassSide, knock: SIMD3<Float>, inward: SIMD3<Float>, sweepSpeed: Float) {
        self.side = side; self.knock = knock; self.inward = inward; self.sweepSpeed = sweepSpeed
    }
}

public enum AquariumGlassSide: String, CaseIterable {
    case left, right, front, unknown
}

extension AquariumDisturbance {
    /// What an animal at `p` feels of this disturbance. A plain (point) disturbance is returned unchanged. A glass
    /// tap becomes a point startle just behind the animal on the knock's side, so every animal is in reach and turns
    /// away from the struck glass; it arrives when the sweep from the knock point reaches the animal (nearest
    /// first, a few hundred ms across the tank), and it is a little weaker far from the knock. A soft tap is placed
    /// a little further back, so reach-graded readers (crayfish freeze or flip, pleco clamp or dart) grade it softer.
    /// The one-line use in a reader's per-animal loop: `let d = d.felt(at: myPosition)`.
    public func felt(at p: SIMD3<Float>) -> AquariumDisturbance {
        guard let g = glassTap else { return self }
        var away = p - g.knock
        let dist = simd_length(away)
        away = dist > 1e-3 ? away / dist : g.inward
        var dir = away * 0.55 + g.inward * 0.45
        dir = simd_length(dir) > 1e-3 ? simd_normalize(dir) : g.inward
        let s = max(0, min(1, strength)) * (1 - 0.3 * min(1, dist / 160))
        let back = 6 + 24 * (1 - max(0, min(1, strength)))
        return AquariumDisturbance(position: p - dir * back, strength: s, time: time + Double(dist / max(50, g.sweepSpeed)))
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

// MARK: - Round 4 contracts (the net, fish caught in it, splashes)

/// The green aquarium net that lifts the old album out (round 4). The net's owner (the sleeve code) writes
/// `AquariumScene.net` every frame while a net is in the tank and sets it to nil when it is gone. Fish read it:
/// they treat the hoop and bag as a moving obstacle, flee its path, and (see `catchPlan`) one may be scooped.
public struct AquariumNetState {
    public enum Phase: Int { case entering, reaching, scooping, lifting, leaving }
    /// What should happen to a fish this time (decided by the net, seeded per song).
    public enum CatchPlan: Int {
        case none            // every fish gets out of the way
        case nearMiss        // one fish is brushed by the hoop and bolts
        case wriggleFree     // one fish is scooped, thrashes in the bag and escapes over the rim under water
        case leapFromNet     // one fish is lifted out with the album, flips out of the bag in the air and dives back in
    }
    public var phase: Phase
    public var phaseTime: Float                 // seconds since this phase began
    public var hoopCenter: SIMD3<Float>         // centre of the hoop (cm, tank space)
    public var hoopOrientation: simd_quatf      // the hoop lies in local x/y, the bag hangs along local -z
    public var hoopHalf: SIMD2<Float>           // half width, half height of the hoop opening
    public var bagDepth: Float                  // how far the bag hangs behind the hoop
    public var velocity: SIMD3<Float>
    public var catchPlan: CatchPlan
    /// Scene time at which a caught fish must be out of the bag (wriggleFree: still under water; leapFromNet:
    /// the hoop is above the waterline by then).
    public var releaseTime: Double
    public init(phase: Phase, phaseTime: Float, hoopCenter: SIMD3<Float>, hoopOrientation: simd_quatf, hoopHalf: SIMD2<Float>,
                bagDepth: Float, velocity: SIMD3<Float>, catchPlan: CatchPlan, releaseTime: Double) {
        self.phase = phase; self.phaseTime = phaseTime; self.hoopCenter = hoopCenter; self.hoopOrientation = hoopOrientation
        self.hoopHalf = hoopHalf; self.bagDepth = bagDepth; self.velocity = velocity; self.catchPlan = catchPlan; self.releaseTime = releaseTime
    }
}

/// Written by the fish code while one of its fish is in the bag or in the air after it, so the net can bulge
/// and shake the bag and the splash can be placed. nil when no fish is caught.
public struct AquariumNetCaughtFish {
    public var position: SIMD3<Float>
    public var length: Float        // body length, cm
    public var thrash: Float        // 0 calm ... 1 thrashing
    public var inBag: Bool          // false once it is out (in the water or in the air)
    public init(position: SIMD3<Float>, length: Float, thrash: Float, inBag: Bool) {
        self.position = position; self.length = length; self.thrash = thrash; self.inBag = inBag
    }
}

/// Something broke the surface at (x, z): the net's hoop, the album leaving, a fish leaping out or diving back.
/// Anyone appends to `AquariumScene.splashes`; the sleeve effects consume the list each frame (surface ripple,
/// bubbles below, drops above) and empty it.
public struct AquariumSplash {
    public var x: Float
    public var z: Float
    public var strength: Float      // 0.2 a small fish ... 1 the album
    public var entering: Bool       // true going into the water, false coming out
    public init(x: Float, z: Float, strength: Float, entering: Bool) { self.x = x; self.z = z; self.strength = strength; self.entering = entering }
}

/// The album's hype sticker once it has peeled off (round 4, Justin: "Stickers peel off over a long song and a fish
/// carries one away"). The sleeve code writes `AquariumScene.looseSticker` every frame while the sticker is loose
/// (drifting, lying on the gravel, or carried) and sets it to nil when it is gone. A fish may take it: it sets
/// `claimedBy` to its own id and writes `carriedTo` (its mouth, true cm) every frame; the sleeve code then draws the
/// sticker held there by `grip`, trailing behind like a flag. Writing `carriedTo = nil` (with `claimedBy` still set
/// or cleared) lets it go; the sticker is removed when its carrier takes it out through the back of the tank
/// (`carriedTo.z` within 4 cm of the back glass).
public struct AquariumLooseSticker {
    public var id: Int
    /// Centre (true cm) and orientation of the sheet: it lies in local x/y, its printed face toward local +z.
    public var position: SIMD3<Float>
    public var orientation: simd_quatf
    /// Width and height (cm).
    public var size: SIMD2<Float>
    /// Lying still on the gravel or caught on a plant (an easy target for a curious fish).
    public var resting: Bool
    /// The point of the edge a fish should bite (true cm).
    public var grip: SIMD3<Float>
    /// Set by a fish that takes it (its own id), nil when nobody holds it.
    public var claimedBy: Int?
    /// Written by the carrier every frame: its mouth (true cm). nil drops it.
    public var carriedTo: SIMD3<Float>?
    public init(id: Int, position: SIMD3<Float>, orientation: simd_quatf, size: SIMD2<Float>, resting: Bool, grip: SIMD3<Float>,
                claimedBy: Int? = nil, carriedTo: SIMD3<Float>? = nil) {
        self.id = id; self.position = position; self.orientation = orientation; self.size = size; self.resting = resting
        self.grip = grip; self.claimedBy = claimedBy; self.carriedTo = carriedTo
    }
}

/// Round 4: patches of the bed something lives on (the garden eel colony, the seahorses' seagrass): no album rests on
/// them and the net's path keeps off them. Any component (an animal, or `AquariumScene.sandClaimSources`) that
/// adopts this is read by the sleeve planner; the critters' `AquariumCritters.sandClaims` can adopt it with a one-line
/// extension at integration.
public protocol AquariumSandClaims: AnyObject {
    var sandClaimDiscs: [(center: SIMD3<Float>, radius: Float)] { get }
}
