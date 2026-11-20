import Foundation
import simd

/// Which aquascape composition to build. Both use the same generators with different seeded layouts.
public enum AquariumLayoutChoice: String, CaseIterable {
    /// Driftwood left, stacked rock group with the cave right, open sand in the centre.
    case a = "A"
    /// A central island (rocks with the cave, the wood rising out of it like a tree), open sand both sides.
    /// Selectable, but not in the random pool (no open sand front and centre, one lean spot).
    case b = "B"
    /// Iwagumi: three big seiryu stones (left, centre back, right) in a hairgrass carpet, a sand path
    /// running from the open front up between the stones to the back.
    case c = "C"
    /// Wood arch: two flared spiderwood trunks that meet high over the middle, a stone under the arch,
    /// stems framed by the arch, open sand in front.
    case d = "D"
    /// Slope and ledge: the bed banks steeply up to the back left where a slab ledge sits on two stones (the
    /// cave under it), a stone spire on the left, a leaning driftwood log on the right.
    case e = "E"
    /// Round 4 environments (`AquariumLayoutsEnvironments.swift`, for the tank presets; not in the pool):
    /// F blackwater creek (roots and branches, almost no plants), G river rock (cobbles, strong flow),
    /// H jungle (dense tall plants, a narrow clearing).
    case f = "F"
    case g = "G"
    case h = "H"
    /// Round 4c: I a saltwater reef (live rock arch and ledges, many anemones, a host anemone), J an open-water
    /// jellyfish tank (bare dark floor).
    case i = "I"
    case j = "J"
    /// Round 4d: K a real iwagumi (three bold stones and their family on a full carpet, nothing tall).
    case k = "K"

    /// Layouts with open sand front and centre and at least three lean spots: what the app picks from.
    public static let openSandPool: [AquariumLayoutChoice] = [.a, .c, .d, .e]

    /// A seeded pick from `openSandPool` (call per launch or per day, e.g. with the day number as the seed).
    public static func random(seed: UInt64) -> AquariumLayoutChoice {
        var r = AquariumRandom(seed: seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x5CA9E)
        _ = r.next()
        return openSandPool[Int(r.next() % UInt64(openSandPool.count))]
    }

    /// One line for logs and the settings UI.
    public var summary: String {
        switch self {
        case .a: return "wood left, rock cave right, open sand centre"
        case .b: return "central island of rock and wood"
        case .c: return "iwagumi: three stones, carpet, sand path"
        case .d: return "wood arch over a stone, stems behind"
        case .e: return "slope to a ledge with the cave, spire and log"
        case .f: return "blackwater creek: a tangle of roots, few plants"
        case .g: return "river rock: cobbles and pebbles, strong flow"
        case .h: return "jungle: dense tall plants, a clearing in the middle"
        case .i: return "reef: live rock arch and ledges, anemones and a host anemone"
        case .j: return "jellyfish: open water over a bare dark floor"
        case .k: return "iwagumi: bold stones on a full carpet, open water"
        }
    }
}

/// What is behind the back glass.
public enum AquariumBackground: String, CaseIterable {
    /// Matte black film: plants and fish pop, the water reads deep.
    case black
    /// Frosted light-blue film lit from behind: the classic nature-aquarium backdrop.
    case frosted
}

/// The stone used for the whole rock group (one kind per scape, as in a real layout).
public enum AquariumStone: String, CaseIterable { case dragon, seiryu }

/// Scene build options (layout, background). Pass to `AquariumScene(options:)`.
public struct AquariumOptions {
    public var layout: AquariumLayoutChoice = .a
    public var background: AquariumBackground = .black
    /// nil: the layout's default (dragon stone for A and E, seiryu for B, C and D).
    public var stone: AquariumStone?
    /// Build the default aquascape (hardscape, plants, flow field, equipment). Off: the bare tank.
    public var scape = true
    /// Sleeve size relative to a real 31.4 cm LP jacket. The scape resolves its landing spots and keeps the
    /// plants and the reef clear for this size; `AquariumSleeveDrop` (default physics) builds sleeves at it.
    public var sleeveScale: Float = AquariumSleevePhysics.defaultScale
    /// Round 4 (extras): how far the camera pulls back from the front glass, as the frame's height at the glass over
    /// the tank's height. 1 is the round 1 to 3 framing (the front glass edge to edge); the default shows the tank as
    /// an object: the cut edges of the glass, the silicone, the bottom pane and a sliver of the cabinet. Same lens
    /// position, a wider field of view, so the perspective (and the side panes' angle) is unchanged.
    /// `AQ_FRAMING` overrides it.
    public var framing: Float = AquariumOptions.defaultFraming
    /// Floating plant rafts, as a share of the default (12 rafts): 0 none, 2 a jungle surface (round 4d, plants).
    public var floatingPlants: Float = 1
    /// 0: fit the glass to the picture's edges (overnight, shell; `AquariumScene.fillFraming`). Positive: the old centred framing.
    public static let defaultFraming: Float = 0
    public init() {}
}

// MARK: - Composition (authored, seeded)

struct AQBranchSpec {
    var points: [SIMD3<Float>]
    var r0: Float
    var r1: Float
    var flare: Bool = false
    var seed: UInt32 = 0
}

struct AQRockSpec {
    /// x, z on the sand; y is computed from the sand height and `sink` unless `y` is set.
    var x: Float, z: Float
    var radii: SIMD3<Float>
    var yaw: Float = 0
    /// Lean about x (front-back) and z (left-right), radians.
    var tiltX: Float = 0, tiltZ: Float = 0
    /// Fraction of the height buried in the sand.
    var sink: Float = 0.28
    var y: Float?
    var seed: UInt32 = 0
    var detail = 5
}

enum AQPlantKind: String { case vallisneria, rotala, ludwigia, sword, crypt, anubias, hairgrass, moss, floater }

struct AQPlantZone {
    var kind: AQPlantKind
    /// x0, x1, z0, z1 (true cm)
    var rect: SIMD4<Float>
    var count: Int
    /// Height scale range.
    var scale: ClosedRange<Float> = 0.8...1.2
}

/// Where the sleeve worker may land a sleeve (asked by name; resolved against the real geometry).
struct AQLandingRequest {
    var name: String
    var kind: AquariumLandingSpot.Kind
    var x: Float, z: Float
    var y: Float?            // nil: on the sand
    var yaw: Float = 0       // face normal about y, 0 = toward the front glass
}

struct AquariumComposition {
    var choice: AquariumLayoutChoice
    var stone: AquariumStone
    var wood: [AQBranchSpec] = []
    var rocks: [AQRockSpec] = []
    var mounds: [SIMD4<Float>] = []           // x, z, radius, height (cm) added to the sand
    var openSand: SIMD4<Float> = .zero        // x0, x1, z0, z1
    var landings: [AQLandingRequest] = []
    var plants: [AQPlantZone] = []
    var anubiasOnWood: [Int] = []             // branch indices to carry anubias
    var outflow = SIMD3<Float>(60, 70, -46)
    var outflowDir = SIMD3<Float>(-1, 0, 0.22)
    var intake = SIMD3<Float>(66, 22, -51)
    var heater = SIMD3<Float>(-66, 50, -50)
    var airstone = SIMD2<Float>(-6, -44)
    var thermometer = SIMD2<Float>(60, 62)    // x, y on the outside of the front glass
    var floaterSpan: ClosedRange<Float> = -70 ... -38
    /// Round 4c (reef and jelly layouts): how many anemones the reef places (nil: by density, 2 to 4), the host
    /// anemone's crown diameter (nil: none; the first and best seat gets a magnificent anemone that size), and a
    /// marine tank (zoanthid colonies on, no floaters).
    var reefAnemones: Int?
    var reefHost: Float?
    var reefHostAt: SIMD2<Float>?
    var marine = false
    /// Round 4e: the plant bed's own planting round the stones (crypts, ferns, anubias, moss); off for the river rock.
    var rockPlants = true
    /// Round 4f: an open-sand patch kept clear for burrowing and rooted animals (garden eels, seagrass): x, z, radius.
    var openSandPatch: SIMD3<Float>?
    /// Overnight (reef): live rock built as one distance field with caves and holes (`AquariumReefRock.swift`); the
    /// Night Reef's layout I. Built in addition to `rocks`.
    var liveRock: AQLiveRockSpec?

    init(choice: AquariumLayoutChoice, stone: AquariumStone?, random: AquariumRandom) {
        self.choice = choice
        var r = random.fork("layout." + choice.rawValue)
        switch choice {
        case .a: self.stone = stone ?? .dragon; buildA(&r)
        case .b: self.stone = stone ?? .seiryu; buildB(&r)
        case .c: self.stone = stone ?? .seiryu; buildC(&r)
        case .d: self.stone = stone ?? .seiryu; buildD(&r)
        case .e: self.stone = stone ?? .dragon; buildE(&r)
        case .f: self.stone = stone ?? .dragon; buildF(&r)
        case .g: self.stone = stone ?? .seiryu; buildG(&r)
        case .h: self.stone = stone ?? .seiryu; buildH(&r)
        case .i: self.stone = stone ?? .dragon; buildI(&r)
        case .j: self.stone = stone ?? .seiryu; buildJ(&r)
        case .k: self.stone = stone ?? .seiryu; buildK(&r)
        }
        for i in wood.indices { wood[i].seed = UInt32(truncatingIfNeeded: r.next()) }
        for i in rocks.indices { rocks[i].seed = UInt32(truncatingIfNeeded: r.next()) }
    }

    /// A twisting arm through key points: extra seeded wander between them (spiderwood is never straight).
    static func arm(_ key: [SIMD3<Float>], wander: Float, _ r: inout AquariumRandom) -> [SIMD3<Float>] {
        var out = [SIMD3<Float>]()
        for i in 0..<(key.count - 1) {
            let a = key[i], b = key[i + 1]
            out.append(a)
            let d = b - a
            let n = simd_normalize(simd_cross(d, SIMD3(0.3, 1, 0.2)))
            let m = simd_normalize(simd_cross(d, n))
            let w = wander * simd_length(d) / 18
            out.append(a + d * 0.5 + n * r.gauss() * w + m * r.gauss() * w * 0.7)
        }
        out.append(key.last!)
        return out
    }

    mutating func buildA(_ r: inout AquariumRandom) {
        func P(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }
        // Spiderwood: a crown low at the back left, arms twisting up and across, one low across the front.
        wood = [
            AQBranchSpec(points: Self.arm([P(-64, 6, -46), P(-54, 8.5, -39), P(-44, 12, -31), P(-36, 16, -26)], wander: 1.2, &r), r0: 5.2, r1: 3.4, flare: true),
            AQBranchSpec(points: Self.arm([P(-39, 14, -28), P(-31, 29, -31), P(-22, 46, -34), P(-12, 61, -36), P(-3, 73, -38)], wander: 2.2, &r), r0: 2.9, r1: 0.7),
            AQBranchSpec(points: Self.arm([P(-45, 12, -32), P(-50, 29, -36), P(-55, 47, -39), P(-61, 63, -41), P(-64, 72, -42)], wander: 2.0, &r), r0: 2.6, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(-37, 15, -26), P(-29, 19, -20), P(-20, 22, -16), P(-15, 24, -14.5)], wander: 1.4, &r), r0: 2.4, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(-37, 16, -28), P(-39, 32, -31), P(-36, 48, -35), P(-30, 61, -37)], wander: 2.0, &r), r0: 2.1, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(-41, 15, -30), P(-35, 28, -40), P(-27, 41, -46), P(-21, 56, -48)], wander: 1.8, &r), r0: 1.9, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(-52, 9, -37), P(-60, 12, -28), P(-66, 13, -20)], wander: 1.0, &r), r0: 2.0, r1: 0.7)
        ]
        anubiasOnWood = [0, 3, 6]
        // Dragon stone group on the right: a tall main stone leaning in, a second, and the cave (two
        // supports and a capstone), with a flank stone to lean sleeves on and scattered pieces.
        rocks = [
            AQRockSpec(x: 42, z: -37, radii: P(12.5, 21, 10), yaw: 0.35, tiltX: -0.05, tiltZ: 0.14, sink: 0.22, detail: 6),
            AQRockSpec(x: 57.5, z: -27, radii: P(9, 13, 8), yaw: -0.6, tiltZ: -0.16, detail: 5),
            AQRockSpec(x: 21, z: -21, radii: P(6.8, 7.2, 8), yaw: 0.2, tiltZ: 0.06, sink: 0.2),
            AQRockSpec(x: 47, z: -18, radii: P(6.6, 7.8, 8.4), yaw: -0.3, tiltZ: -0.05, sink: 0.2),
            AQRockSpec(x: 34, z: -21, radii: P(17.5, 4.3, 11.5), yaw: 0.06, tiltX: 0.03, tiltZ: -0.04, y: 0, detail: 6),
            AQRockSpec(x: 13, z: -25, radii: P(8, 13, 7), yaw: 0.9, tiltZ: 0.1, sink: 0.25),
            AQRockSpec(x: 64, z: -45, radii: P(6.5, 9, 6), yaw: 1.4, tiltZ: -0.1),
            AQRockSpec(x: 34, z: -31, radii: P(9, 8, 5.5), yaw: 0.1, sink: 0.25),
            AQRockSpec(x: 63, z: -12, radii: P(4.6, 3.6, 4.2), yaw: 2.1, sink: 0.3),
            AQRockSpec(x: 15, z: -40, radii: P(4.8, 6.5, 4.5), yaw: 2.6, tiltZ: 0.12),
            AQRockSpec(x: 26, z: -33, radii: P(4.2, 5.5, 4), yaw: 1.1),
            AQRockSpec(x: -24, z: -28, radii: P(1.8, 1.3, 1.6), yaw: 0.2, sink: 0.35)
        ]
        // capstone rests on the two supports (index 2, 3)
        mounds = [SIMD4(45, -36, 22, 3.0), SIMD4(-50, -40, 16, 1.6), SIMD4(-60, -10, 14, 0.8), SIMD4(60, -10, 12, 0.6)]
        openSand = SIMD4(-16, 30, -22, 0)
        landings = [
            // round 2: spread for 47 cm sleeves (they used to overlap by a few cm at 31.4)
            // (the wood fork is gone: a 47 cm sleeve wedged up there hid the whole wood)
            AQLandingRequest(name: "lean on rock", kind: .leanOnRock, x: 5, z: -9, yaw: -0.03),
            AQLandingRequest(name: "lean on wood", kind: .leanOnWood, x: -44, z: -8, yaw: 0.12),
            AQLandingRequest(name: "lean on the flank stone", kind: .leanOnRock, x: 48.5, z: -10, yaw: 0),
            AQLandingRequest(name: "open sand", kind: .openSand, x: -1, z: -9, yaw: 0)
        ]
        plants = [
            AQPlantZone(kind: .vallisneria, rect: SIMD4(30, 71, -54.5, -47), count: 18, scale: 0.85...1.2),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -54, -54.5, -44), count: 14, scale: 0.95...1.25),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(66, 71.5, -42, -24), count: 5, scale: 0.8...1.1),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -67, -40, -26), count: 4, scale: 0.8...1.1),
            AQPlantZone(kind: .rotala, rect: SIMD4(0, 30, -54, -44), count: 50, scale: 0.8...1.1),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(-50, -22, -54, -45), count: 26, scale: 0.85...1.1),
            AQPlantZone(kind: .rotala, rect: SIMD4(-22, -12, -54, -48), count: 6, scale: 0.6...0.8),
            AQPlantZone(kind: .sword, rect: SIMD4(-58, -54, -27, -23), count: 1, scale: 1.25...1.3),
            AQPlantZone(kind: .sword, rect: SIMD4(56, 60, -44, -42), count: 1, scale: 1.0...1.05),
            AQPlantZone(kind: .crypt, rect: SIMD4(-32, -24, -17, -11), count: 3, scale: 0.85...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(-50, -42, -15, -9), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(50, 58, -10, -5), count: 3, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(14, 22, -36, -30), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(64, 70, -24, -16), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(-16, -8, -44, -38), count: 2, scale: 1.0...1.2),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-70, -20, -24, -1.5), count: 1500),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(38, 71, -12, -1.5), count: 600)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(-5, -45); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -36
    }

    mutating func buildB(_ r: inout AquariumRandom) {
        func P(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }
        // Central island: the wood rises out of the rocks like a tree, arms reaching to both ends.
        wood = [
            AQBranchSpec(points: Self.arm([P(4, 9, -48), P(3, 20, -46), P(1, 31, -44), P(0, 36, -43)], wander: 1.0, &r), r0: 4.6, r1: 3.0, flare: true),
            AQBranchSpec(points: Self.arm([P(0, 33, -43.5), P(-16, 46, -42), P(-32, 57, -40), P(-48, 67, -38), P(-60, 74, -36)], wander: 2.2, &r), r0: 2.6, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(1, 34, -44), P(15, 46, -45), P(30, 57, -46), P(45, 67, -47), P(57, 74, -47)], wander: 2.2, &r), r0: 2.5, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(0, 35, -43), P(3, 51, -41), P(-2, 64, -39), P(4, 75, -38)], wander: 1.6, &r), r0: 2.0, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(4, 13, -44), P(16, 16, -33), P(27, 20, -24), P(36, 23, -18.5), P(43, 24.5, -16)], wander: 1.3, &r), r0: 2.3, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(2, 11, -45), P(-12, 10, -40), P(-26, 9, -36), P(-34, 10, -33)], wander: 1.0, &r), r0: 2.4, r1: 0.8),
            AQBranchSpec(points: Self.arm([P(1, 22, -45.5), P(-8, 32, -50), P(-16, 44, -52)], wander: 1.5, &r), r0: 1.6, r1: 0.5)
        ]
        anubiasOnWood = [4, 5]
        rocks = [
            AQRockSpec(x: -10, z: -35, radii: P(12, 18.5, 9.5), yaw: -0.3, tiltZ: -0.1, sink: 0.22, detail: 6),
            AQRockSpec(x: 13, z: -36, radii: P(9, 14, 8), yaw: 0.5, tiltZ: 0.15, detail: 5),
            AQRockSpec(x: -13, z: -21, radii: P(6.6, 7.0, 7.5), yaw: 0.25, sink: 0.2),
            AQRockSpec(x: 12, z: -20, radii: P(6.6, 7.4, 8), yaw: -0.4, sink: 0.2),
            AQRockSpec(x: -0.5, z: -22, radii: P(17, 4.2, 10.5), yaw: -0.05, tiltZ: 0.03, y: 0, detail: 6),
            AQRockSpec(x: -27, z: -29, radii: P(6.5, 10.5, 6), yaw: 1.1, tiltZ: -0.12),
            AQRockSpec(x: 27, z: -31, radii: P(5.5, 7, 5), yaw: 2.2, tiltZ: 0.14),
            AQRockSpec(x: -24, z: -44, radii: P(6, 9, 5.5), yaw: 0.6),
            AQRockSpec(x: -0.5, z: -31, radii: P(9, 8, 5.5), yaw: -0.1, sink: 0.25),
            AQRockSpec(x: 24, z: -46, radii: P(5, 7, 4.5), yaw: 2.9),
            AQRockSpec(x: -33, z: -18, radii: P(2.8, 2.2, 2.5), yaw: 0.4, sink: 0.3),
            AQRockSpec(x: 31, z: -15, radii: P(2.2, 1.6, 2), yaw: 1.4, sink: 0.3),
            AQRockSpec(x: 4, z: -9, radii: P(1.6, 1.2, 1.5), yaw: 0.2, sink: 0.35)
        ]
        mounds = [SIMD4(0, -38, 26, 3.4), SIMD4(-62, -44, 12, 1.0), SIMD4(62, -44, 12, 1.0)]
        openSand = SIMD4(-64, 64, -16, 0)
        landings = [
            AQLandingRequest(name: "lean on rock", kind: .leanOnRock, x: -24, z: -12, yaw: -0.15),
            // (no "lean on wood" in B: every face of the low right branch carries an anubias or a twig that
            // ends up across the cover; the rock takes the leans and later sleeves stack in front)
            AQLandingRequest(name: "wedge in the wood fork", kind: .woodFork, x: 0.5, z: -41, y: 34, yaw: 0),
            AQLandingRequest(name: "open sand", kind: .openSand, x: -50, z: -9, yaw: 0.05),
            AQLandingRequest(name: "open sand right", kind: .openSand, x: 52, z: -26, yaw: -0.1)
        ]
        plants = [
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -42, -54.5, -46), count: 18, scale: 0.85...1.2),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(46, 71.5, -54.5, -47), count: 16, scale: 0.85...1.2),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -67, -42, -22), count: 6, scale: 0.8...1.1),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(67, 71.5, -42, -24), count: 5, scale: 0.8...1.1),
            AQPlantZone(kind: .rotala, rect: SIMD4(-42, -16, -54, -45), count: 46, scale: 0.8...1.1),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(16, 42, -54, -46), count: 26, scale: 0.85...1.1),
            AQPlantZone(kind: .sword, rect: SIMD4(-63, -59, -31, -27), count: 1, scale: 1.2...1.25),
            AQPlantZone(kind: .sword, rect: SIMD4(58, 62, -34, -30), count: 1, scale: 1.1...1.15),
            AQPlantZone(kind: .crypt, rect: SIMD4(-24, -18, -18, -13), count: 2, scale: 0.85...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(20, 26, -17, -12), count: 2, scale: 0.85...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(-38, -32, -40, -34), count: 2, scale: 1.0...1.15),
            AQPlantZone(kind: .crypt, rect: SIMD4(32, 38, -40, -34), count: 3, scale: 1.0...1.15),
            AQPlantZone(kind: .crypt, rect: SIMD4(-70, -64, -16, -10), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-26, 28, -16, -1.5), count: 900),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-70, -56, -24, -2), count: 180),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(60, 70.5, -20, -2), count: 140)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(41, -42); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -34
    }
}
