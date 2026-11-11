import Foundation
import SceneKit
import simd

// Where a falling sleeve may come to rest. The hardscape authors these spots ("lean on rock", "lean on
// wood", "wedge in the wood fork", "open sand"); the sleeve's planner turns a spot into an exact resting
// pose by touching the plate against the hardscape's distance field, steers the fall toward it, and lets
// the contact physics do the last part. So the hardscape only says WHERE, never the final transform.
//
// The real driftwood and rock group (`AquariumScape`) adopt `AquariumSleeveLandingSpots` next to
// `AquariumHardscape`; a bare tank gets `AquariumOpenSandGround` (bottom of this file).

/// What kind of support a spot offers.
public enum AquariumLandingKind: String, CaseIterable {
    /// Bottom edge on the sand, back against a rock: the cover faces the glass at `lean` degrees.
    case leanOnRock = "lean on rock"
    /// The same against the driftwood.
    case leanOnWood = "lean on wood"
    /// Slides down the back of the wood and wedges in a fork (higher up, steeper).
    case woodFork = "wedge in the wood fork"
    /// Clear sand: a sleeve lands or ends up flat here (a knocked-over sleeve, a flat landing).
    case openSand = "open sand"

    /// Kinds where the sleeve ends leaning on a support.
    public var leans: Bool { self != .openSand }
}

/// One authored landing spot. The real hardscape (`AquariumScape`) resolves its spots against its own
/// geometry at build and hands them over in this type.
public struct AquariumLandingSpot {
    public typealias Kind = AquariumLandingKind
    /// For logs and tuning ("rock group, left face").
    public var name: String
    public var kind: AquariumLandingKind
    /// Where the middle of the sleeve's bottom edge should come to rest, true cm. For spots on the sand only
    /// x and z matter (the bed decides the height); a wood fork uses all three.
    public var base: SIMD3<Float>
    /// Compass direction the cover faces, radians about +y; 0 faces the front glass (+z).
    public var yaw: Float
    /// Unit direction the cover faces at rest (tilted up by the lean). Derived from yaw and leanAngle
    /// when not given.
    public var faceNormal: SIMD3<Float>
    /// Nominal lean from the horizontal, radians (about 60 to 80 degrees for a lean, 0 for open sand).
    public var leanAngle: Float
    /// The point on the hardscape the sleeve's back should touch, and the surface normal there (true cm).
    /// Hints only: the planner touches the plate against the distance field itself.
    public var support: SIMD3<Float>
    public var supportNormal: SIMD3<Float>
    /// What it rests on or against ("rock", "wood", "sand").
    public var surface: String
    /// How far (cm) the planner may move the base along the facing to make the plate touch the support,
    /// and how much (radians) it may vary the lean per drop. Not on the hardscape's spots; defaults apply.
    public var reach: Float = 14
    public var leanJitter: Float = 0.10

    public init(name: String, kind: AquariumLandingKind, base: SIMD3<Float>, yaw: Float = 0, leanAngle: Float = 70 * .pi / 180,
                faceNormal: SIMD3<Float>? = nil, support: SIMD3<Float> = .zero, supportNormal: SIMD3<Float> = SIMD3(0, 0, 1),
                surface: String = "rock") {
        self.name = name; self.kind = kind; self.base = base; self.yaw = yaw; self.leanAngle = leanAngle
        self.faceNormal = faceNormal ?? SIMD3(sin(yaw) * sin(leanAngle), cos(leanAngle), cos(yaw) * sin(leanAngle))
        self.support = support; self.supportNormal = supportNormal; self.surface = surface
    }

    /// The lean range the planner draws from.
    var leanRange: ClosedRange<Float> { (leanAngle - leanJitter)...(leanAngle + leanJitter) }
}

/// Adopted by a hardscape that has places for sleeves. The distance field the planner touches against is
/// the hardscape's own `distance(to:)`.
public protocol AquariumSleeveLandingSpots: AnyObject {
    var landingSpots: [AquariumLandingSpot] { get }
}

/// What the sleeve collides with and lands on: a hardscape with a distance field and landing spots.
public typealias AquariumSleeveGround = AquariumHardscape & AquariumSleeveLandingSpots

// MARK: - Bare tank ground

/// The ground for a bare tank (`AquariumOptions.scape` off, look development only): nothing to collide
/// with but the sand, and two open-sand spots, so a sleeve can still be dropped and land flat.
final class AquariumOpenSandGround: AquariumHardscape, AquariumSleeveLandingSpots {
    let node = SCNNode()
    func update(context: AquariumContext) {}
    func distance(to p: SIMD3<Float>) -> Float { 1e3 }
    let landingSpots: [AquariumLandingSpot] = [
        AquariumLandingSpot(name: "open sand, foreground", kind: .openSand, base: SIMD3(-8, 0, -10), leanAngle: 0, surface: "sand"),
        AquariumLandingSpot(name: "open sand, right of centre", kind: .openSand, base: SIMD3(22, 0, -12), leanAngle: 0, surface: "sand"),
    ]
}
