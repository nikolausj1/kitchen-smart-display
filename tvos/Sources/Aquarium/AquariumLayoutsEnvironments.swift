import Foundation
import simd

// Round 4 environments (F, G, H): places, not rearrangements, for the tank presets (`App/AquariumTankPresets.swift`).
// Each keeps the open sand front and centre and the three proven lean stones of layout D (left foot, centre back,
// right foot: the same positions and sizes, so the sleeve spots resolve the same way); everything else differs.
// The water and light that make the place (tea-stained, strong flow, ...) come from the preset's water style and mood.
// Not in the random pool (`AquariumLayoutChoice.openSandPool`).
extension AquariumComposition {
    private static func P(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }

    /// The three lean stones and the four landing requests every environment shares (D's, proven at 47 cm).
    private mutating func leanStones(sink: Float = 0.22) {
        let P = Self.P
        rocks += [
            AQRockSpec(x: 1, z: -37, radii: P(12.5, 16, 9.5), yaw: 0.3, tiltZ: -0.05, sink: sink, detail: 6),
            AQRockSpec(x: -46, z: -25, radii: P(10, 12, 7.5), yaw: 0.5, tiltZ: 0.1, sink: sink),
            AQRockSpec(x: 46, z: -26, radii: P(9.5, 11.5, 7.5), yaw: -0.7, tiltZ: -0.12, sink: sink)
        ]
        openSand = SIMD4(-28, 28, -22, 0)
        landings = [
            AQLandingRequest(name: "lean on the left stone", kind: .leanOnRock, x: -47, z: -10, yaw: 0.10),
            AQLandingRequest(name: "lean on the centre stone", kind: .leanOnRock, x: 0, z: -22, yaw: 0),
            AQLandingRequest(name: "lean on the right stone", kind: .leanOnRock, x: 47, z: -10, yaw: -0.10),
            AQLandingRequest(name: "open sand", kind: .openSand, x: 0, z: -8, yaw: 0)
        ]
    }

    /// F, blackwater creek: a tangle of roots and fallen branches reaching in from both sides and from behind, dark
    /// stones half buried under them, almost no plants (crypts and anubias in the shade, a little moss).
    mutating func buildF(_ r: inout AquariumRandom) {
        let P = Self.P
        rocks = []
        leanStones(sink: 0.3)
        wood = [
            // roots from the back left, sweeping down to the sand and out over the left stone
            AQBranchSpec(points: Self.arm([P(-72, 60, -52), P(-60, 44, -46), P(-52, 26, -40), P(-50, 12, -36), P(-44, 4, -32)], wander: 1.4, &r), r0: 3.8, r1: 1.6, flare: true),
            AQBranchSpec(points: Self.arm([P(-60, 44, -46), P(-44, 52, -50), P(-26, 62, -53), P(-8, 70, -54)], wander: 1.8, &r), r0: 2.2, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(-52, 26, -40), P(-66, 18, -34), P(-71, 9, -28)], wander: 1.2, &r), r0: 1.8, r1: 0.7),
            AQBranchSpec(points: Self.arm([P(-50, 12, -36), P(-34, 10, -46), P(-20, 7, -52)], wander: 1.0, &r), r0: 1.7, r1: 0.6),
            // the fallen branch across the back, from the right
            AQBranchSpec(points: Self.arm([P(72, 30, -50), P(50, 22, -48), P(28, 16, -50), P(8, 9, -52), P(-12, 5, -54)], wander: 1.3, &r), r0: 3.2, r1: 1.2, flare: true),
            AQBranchSpec(points: Self.arm([P(50, 22, -48), P(58, 40, -50), P(62, 58, -52), P(60, 72, -53)], wander: 1.6, &r), r0: 2.0, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(28, 16, -50), P(22, 34, -53), P(30, 52, -54)], wander: 1.6, &r), r0: 1.5, r1: 0.4),
            // a root over the right stone, coming down from the surface
            AQBranchSpec(points: Self.arm([P(66, 76, -44), P(60, 58, -40), P(57, 38, -36), P(56, 18, -33), P(60, 5, -30)], wander: 1.3, &r), r0: 3.0, r1: 1.4, flare: true),
            AQBranchSpec(points: Self.arm([P(57, 38, -36), P(70, 30, -30), P(72, 20, -24)], wander: 1.2, &r), r0: 1.5, r1: 0.5),
            // two big limbs crossing the back at mid height, behind the centre stone, the tangle a visitor sees first
            AQBranchSpec(points: Self.arm([P(-70, 20, -50), P(-44, 30, -52), P(-18, 40, -53), P(8, 48, -53), P(36, 58, -52), P(62, 66, -50)], wander: 1.6, &r), r0: 3.0, r1: 1.4, flare: true),
            AQBranchSpec(points: Self.arm([P(70, 14, -48), P(46, 26, -51), P(20, 34, -54), P(-6, 46, -54), P(-30, 60, -53)], wander: 1.6, &r), r0: 2.6, r1: 1.0, flare: true),
            AQBranchSpec(points: Self.arm([P(-18, 40, -53), P(-28, 52, -48), P(-40, 64, -44), P(-46, 74, -42)], wander: 1.4, &r), r0: 1.6, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(20, 34, -54), P(12, 22, -52), P(16, 10, -50), P(10, 3, -49)], wander: 1.2, &r), r0: 1.8, r1: 0.8),
            // round 4b (owner: "don't be afraid to allow fish or layout to be in front of the album"): a root lying on
            // the sand along the front right, and a branch tip reaching down in front of the left corner
            AQBranchSpec(points: Self.arm([P(72, 4, -14), P(58, 3.5, -7), P(44, 3, -4), P(30, 2.5, -3)], wander: 0.8, &r), r0: 2.4, r1: 0.9, flare: true),
            AQBranchSpec(points: Self.arm([P(-72, 52, -20), P(-66, 36, -12), P(-62, 20, -6), P(-60, 8, -4)], wander: 1.2, &r), r0: 1.8, r1: 0.6),
            // thin twigs lying on the bed behind the centre stone
            AQBranchSpec(points: Self.arm([P(-22, 3, -46), P(-6, 4, -49), P(12, 3, -45)], wander: 0.9, &r), r0: 1.1, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(18, 3, -44), P(30, 4, -40), P(38, 3, -44)], wander: 0.9, &r), r0: 0.9, r1: 0.5)
        ]
        anubiasOnWood = [2, 8]
        rocks += [
            AQRockSpec(x: -18, z: -47, radii: P(5, 4, 4.5), yaw: 1.0, sink: 0.4),
            AQRockSpec(x: 22, z: -48, radii: P(4.5, 3.5, 4), yaw: 2.2, sink: 0.4),
            AQRockSpec(x: -64, z: -44, radii: P(5, 4, 4.5), yaw: 0.4, sink: 0.4)
        ]
        mounds = [SIMD4(0, -46, 26, 2.0), SIMD4(-56, -42, 16, 2.4), SIMD4(56, -42, 16, 2.0)]
        plants = [
            AQPlantZone(kind: .crypt, rect: SIMD4(-40, -28, -52, -44), count: 4, scale: 0.9...1.2),
            AQPlantZone(kind: .crypt, rect: SIMD4(26, 38, -52, -44), count: 3, scale: 0.9...1.2),
            AQPlantZone(kind: .crypt, rect: SIMD4(-70, -62, -40, -30), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .sword, rect: SIMD4(-6, 6, -54, -50), count: 1, scale: 0.9...1.0),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(64, 71.5, -54.5, -48), count: 5, scale: 1.0...1.25),
            AQPlantZone(kind: .moss, rect: SIMD4(-30, 30, -54, -46), count: 6, scale: 0.8...1.0)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(-4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... 70
    }

    /// G, river rock: a bed of rounded cobbles and pebbles banked to the back, almost no plants (the current keeps
    /// them short), the flow strong (the preset's water style turns the filter up).
    mutating func buildG(_ r: inout AquariumRandom) {
        let P = Self.P
        wood = []
        anubiasOnWood = []
        rocks = []
        leanStones(sink: 0.25)
        // cobbles: rounded (low detail reads as water-worn), flattened, in drifts behind and beside the open sand,
        // never in the sleeve columns (x near -47, 0, 47 in front of the stones) or the open front
        var cobbles: [AQRockSpec] = []
        func drift(_ x0: Float, _ x1: Float, _ z0: Float, _ z1: Float, _ n: Int, _ size: ClosedRange<Float>) {
            for _ in 0..<n {
                let x = r.range(x0, x1), z = r.range(z0, z1)
                let s = r.range(size.lowerBound, size.upperBound)
                cobbles.append(AQRockSpec(x: x, z: z, radii: P(s * r.range(1.0, 1.4), s * r.range(0.5, 0.7), s * r.range(0.8, 1.1)),
                                          yaw: r.range(0, 6.28), tiltX: r.range(-0.12, 0.12), tiltZ: r.range(-0.15, 0.15),
                                          sink: r.range(0.25, 0.4), detail: 4))
            }
        }
        drift(-70, -20, -54, -44, 9, 4.5...8)       // the back left bank
        drift(18, 70, -54, -44, 9, 4.5...8)         // the back right bank
        drift(-14, 14, -54, -48, 3, 4...6)          // behind the centre stone
        drift(-71, -58, -54, -38, 5, 3...6)         // the left back corner (the side spots' sleeves need the front clear)
        drift(58, 71, -54, -38, 5, 3...6)           // the right back corner
        drift(-36, -24, -40, -26, 3, 2.5...4)       // pebbles between the stones
        drift(24, 36, -40, -26, 3, 2.5...4)
        rocks += cobbles
        mounds = [SIMD4(-46, -52, 30, 4.0), SIMD4(46, -52, 30, 4.0), SIMD4(0, -54, 22, 2.5)]
        plants = [
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -60, -54.5, -50), count: 6, scale: 0.7...0.95),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(62, 71.5, -54.5, -50), count: 6, scale: 0.7...0.95),
            AQPlantZone(kind: .moss, rect: SIMD4(-60, 60, -54, -40), count: 8, scale: 0.7...0.9),
            AQPlantZone(kind: .anubias, rect: SIMD4(-30, -20, -48, -42), count: 1, scale: 0.8...0.9),
            AQPlantZone(kind: .anubias, rect: SIMD4(20, 30, -48, -42), count: 1, scale: 0.8...0.9)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.16); intake = P(-66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(-4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -60
    }

    /// H, jungle: tall plants packed down both sides and across the back, a narrow clearing in the middle where the
    /// album stands; the side stones are half hidden in the growth.
    mutating func buildH(_ r: inout AquariumRandom) {
        let P = Self.P
        wood = [
            AQBranchSpec(points: Self.arm([P(-30, 4, -40), P(-22, 20, -44), P(-16, 38, -48), P(-10, 56, -51)], wander: 1.2, &r), r0: 2.4, r1: 0.8, flare: true)
        ]
        anubiasOnWood = [0]
        rocks = []
        leanStones()
        rocks += [
            AQRockSpec(x: 20, z: -46, radii: P(6, 8, 5), yaw: 2.4, tiltZ: -0.12),
            AQRockSpec(x: -66, z: -44, radii: P(5, 6, 4.5), yaw: 0.9, sink: 0.3)
        ]
        mounds = [SIMD4(-50, -44, 26, 3.0), SIMD4(50, -44, 26, 3.0), SIMD4(0, -50, 20, 2.0)]
        plants = [
            // the back wall: stems and ribbons to the surface
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -40, -54.5, -46), count: 34, scale: 1.05...1.35),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(40, 71.5, -54.5, -46), count: 34, scale: 1.05...1.35),
            AQPlantZone(kind: .rotala, rect: SIMD4(-40, -14, -54, -46), count: 34, scale: 0.95...1.2),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(14, 40, -54, -46), count: 30, scale: 0.95...1.15),
            AQPlantZone(kind: .rotala, rect: SIMD4(-14, 14, -54.5, -50), count: 14, scale: 0.8...1.0),
            // the sides, forward to the glass (the clearing in the middle stays open)
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -60, -44, -4), count: 22, scale: 0.95...1.25),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(60, 71.5, -44, -4), count: 22, scale: 0.95...1.25),
            AQPlantZone(kind: .sword, rect: SIMD4(-62, -54, -40, -32), count: 2, scale: 1.0...1.2),
            AQPlantZone(kind: .sword, rect: SIMD4(54, 62, -40, -32), count: 2, scale: 1.0...1.2),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(-60, -36, -44, -36), count: 14, scale: 0.8...1.0),
            AQPlantZone(kind: .rotala, rect: SIMD4(36, 60, -44, -36), count: 14, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(-34, -26, -34, -28), count: 3, scale: 0.9...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(26, 34, -34, -28), count: 3, scale: 0.9...1.1),
            // round 4b: forward growth on both sides, partly in front of the side albums (the plant bed still keeps a
            // spot's own footprint clear, so the album stands; the leaves overlap its edges)
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -56, -12, -2), count: 10, scale: 0.7...1.0),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(56, 71.5, -12, -2), count: 10, scale: 0.7...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(-28, -22, -8, -3), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(22, 28, -8, -3), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-60, -24, -30, -1.5), count: 900),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(24, 60, -30, -1.5), count: 900)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(-4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... 70
    }
}

// Round 4c: a saltwater reef (I) and an open-water jellyfish tank (J).
extension AquariumComposition {
    private static func Q(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }

    /// I, reef: live rock built into an arch with a cave (the octopus den) on the left, a stacked ledge on the
    /// right, a scatter of rubble; no plants. Many anemones on the rock, one big host anemone (`reefHost`).
    mutating func buildI(_ r: inout AquariumRandom) {
        let P = Self.Q
        wood = []
        anubiasOnWood = []
        rocks = [
            // the arch and its cave, back left: two pillars and a capstone across them (the first capped pair makes
            // the cave, AquariumScape)
            AQRockSpec(x: -37, z: -43, radii: P(8.5, 15, 8), yaw: 0.3, sink: 0.12),
            AQRockSpec(x: -11, z: -44, radii: P(8.5, 16, 8), yaw: -0.4, sink: 0.12),
            AQRockSpec(x: -24, z: -43, radii: P(22, 6, 12), yaw: 0.08, tiltX: 0.05, tiltZ: -0.06, y: 0, detail: 6)
        ]
        // the three proven lean stones (D's), here live rock
        rocks += [
            AQRockSpec(x: 1, z: -37, radii: P(12.5, 16, 9.5), yaw: 0.3, tiltZ: -0.05, sink: 0.22, detail: 6),
            AQRockSpec(x: -46, z: -25, radii: P(10, 12, 7.5), yaw: 0.5, tiltZ: 0.1, sink: 0.22),
            AQRockSpec(x: 46, z: -26, radii: P(9.5, 11.5, 7.5), yaw: -0.7, tiltZ: -0.12, sink: 0.22)
        ]
        rocks += [
            // the right ledge: two stones and a flat shelf on them, back right
            AQRockSpec(x: 29, z: -46, radii: P(9, 14, 7), yaw: 1.1, sink: 0.12),
            AQRockSpec(x: 55, z: -45, radii: P(9, 16, 7), yaw: -0.6, sink: 0.12),
            AQRockSpec(x: 42, z: -45, radii: P(20, 5.5, 10.5), yaw: -0.1, tiltZ: 0.07, y: 0, detail: 6),
            // the back wall of rock rising toward the surface
            AQRockSpec(x: -62, z: -50, radii: P(10, 24, 7), yaw: 0.4, tiltZ: 0.08, sink: 0.1),
            AQRockSpec(x: 64, z: -50, radii: P(9, 26, 7), yaw: 2.2, tiltZ: -0.1, sink: 0.1),
            AQRockSpec(x: 12, z: -53, radii: P(10, 20, 5.5), yaw: 1.4, tiltZ: -0.06, sink: 0.1),
            AQRockSpec(x: -40, z: -53, radii: P(9, 17, 5.5), yaw: 0.9, sink: 0.1),
            // shoulders and rubble round the base: seats for the anemones, crevices for the worms
            AQRockSpec(x: -60, z: -40, radii: P(8, 9, 6), yaw: 1.7, tiltZ: -0.12),
            AQRockSpec(x: 64, z: -34, radii: P(6, 7, 5), yaw: 2.6, sink: 0.25),
            AQRockSpec(x: -22, z: -30, radii: P(5, 4.5, 4.5), yaw: 0.6, sink: 0.3),
            AQRockSpec(x: 22, z: -31, radii: P(5.5, 5, 4.5), yaw: 2.1, sink: 0.3),
            AQRockSpec(x: -66, z: -22, radii: P(4, 3.5, 3.5), yaw: 0.9, sink: 0.35),
            AQRockSpec(x: 14, z: -50, radii: P(5, 7, 4), yaw: 1.3),
            AQRockSpec(x: -48, z: -50, radii: P(6, 9, 4.5), yaw: 0.2)
        ]
        mounds = [SIMD4(-24, -46, 26, 2.0), SIMD4(42, -48, 24, 2.0)]
        openSand = SIMD4(-28, 28, -22, 0)
        landings = [
            AQLandingRequest(name: "lean on the left rock", kind: .leanOnRock, x: -47, z: -10, yaw: 0.10),
            AQLandingRequest(name: "lean on the centre rock", kind: .leanOnRock, x: 0, z: -22, yaw: 0),
            AQLandingRequest(name: "lean on the right rock", kind: .leanOnRock, x: 47, z: -10, yaw: -0.10),
            AQLandingRequest(name: "open sand", kind: .openSand, x: 0, z: -8, yaw: 0)
        ]
        plants = []
        reefAnemones = 7
        reefHost = 27
        marine = true
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -69
    }

    /// J, jellyfish: an open-water tank. A bare dark floor, nothing but one low smooth stone left of centre for
    /// the album to lean on (and the open floor), slow circular flow (the preset's water style). No plants, no reef.
    mutating func buildJ(_ r: inout AquariumRandom) {
        let P = Self.Q
        wood = []
        anubiasOnWood = []
        rocks = [
            AQRockSpec(x: 1, z: -37, radii: P(12.5, 14, 9.5), yaw: 0.3, tiltZ: -0.05, sink: 0.3, detail: 5)
        ]
        mounds = []
        openSand = SIMD4(-40, 40, -30, 0)
        landings = [
            AQLandingRequest(name: "lean on the stone", kind: .leanOnRock, x: 0, z: -22, yaw: 0),
            AQLandingRequest(name: "open floor", kind: .openSand, x: 0, z: -8, yaw: 0)
        ]
        plants = []
        reefAnemones = 0
        marine = true
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -69
    }
}
