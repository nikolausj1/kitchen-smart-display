import Foundation
import simd

// Round 2 layouts (C, D, E): each has open sand front and centre at least 60 cm wide and three lean spots
// spread across the tank (left, centre back, right) so three 47 cm sleeves can stand at once: the side
// spots stand forward, the centre one about 12 cm deeper, so where their edges overlap the planes are
// parallel and apart. Nothing tall grows in a spot's footprint or in front of it (the plant bed keeps the
// columns clear, the hardscape keeps twigs and anubias out of them).
extension AquariumComposition {
    private static func P(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) }

    /// C, iwagumi: three seiryu stones, hairgrass everywhere but the sand path, stems only in the back corners.
    mutating func buildC(_ r: inout AquariumRandom) {
        let P = Self.P
        wood = []
        anubiasOnWood = []
        rocks = [
            // oyaishi (main stone), left, leaning a little toward the centre
            AQRockSpec(x: -43, z: -28, radii: P(16, 20, 11), yaw: 0.25, tiltX: -0.06, tiltZ: -0.16, sink: 0.18, detail: 6),
            // soeishi, centre back, the path runs up to it
            AQRockSpec(x: 3, z: -40, radii: P(13, 13, 8.5), yaw: -0.4, tiltZ: 0.10, sink: 0.2, detail: 6),
            // fukuishi, right
            AQRockSpec(x: 44, z: -28, radii: P(14, 16, 10), yaw: -0.5, tiltZ: 0.2, sink: 0.18, detail: 6),
            // satellites, all behind or beside the lean spots
            AQRockSpec(x: -60, z: -42, radii: P(7, 11, 6), yaw: 1.1, tiltZ: -0.14),
            AQRockSpec(x: 62, z: -43, radii: P(6, 9, 5.5), yaw: 2.3, tiltZ: 0.15),
            AQRockSpec(x: -16, z: -45, radii: P(6, 8, 5), yaw: 0.6, tiltZ: -0.1),
            AQRockSpec(x: 22, z: -47, radii: P(5, 6.5, 4.5), yaw: 2.0),
            AQRockSpec(x: -28, z: -38, radii: P(4.5, 5, 4), yaw: 0.3, sink: 0.3),
            AQRockSpec(x: 28, z: -36, radii: P(4, 4.5, 3.6), yaw: 1.7, sink: 0.3),
            AQRockSpec(x: -66, z: -20, radii: P(3.4, 2.6, 3), yaw: 0.9, sink: 0.35),
            // companions tucked behind the big stones (a real iwagumi has a family, not three monoliths)
            AQRockSpec(x: -31, z: -38, radii: P(4.5, 5.5, 4), yaw: 0.4, tiltZ: 0.2, sink: 0.3),
            AQRockSpec(x: -55, z: -37, radii: P(4, 4.5, 3.5), yaw: 1.9, tiltZ: -0.15, sink: 0.3),
            AQRockSpec(x: 56, z: -38, radii: P(4.5, 5, 3.8), yaw: 2.6, tiltZ: 0.18, sink: 0.3),
            AQRockSpec(x: 15, z: -46, radii: P(3.5, 4, 3), yaw: 0.2, sink: 0.3),
            AQRockSpec(x: -8, z: -48, radii: P(3, 3.2, 2.6), yaw: 1.2, sink: 0.35)
        ]
        mounds = [SIMD4(-44, -36, 20, 2.6), SIMD4(44, -36, 18, 2.2), SIMD4(3, -48, 16, 2.4)]
        openSand = SIMD4(-28, 28, -24, 0)
        landings = [
            AQLandingRequest(name: "lean on the main stone", kind: .leanOnRock, x: -44, z: -9, yaw: 0.12),
            AQLandingRequest(name: "lean on the centre stone", kind: .leanOnRock, x: 2, z: -22, yaw: -0.04),
            AQLandingRequest(name: "lean on the right stone", kind: .leanOnRock, x: 44, z: -9, yaw: -0.14),
            AQLandingRequest(name: "open sand", kind: .openSand, x: 0, z: -8, yaw: 0)
        ]
        plants = [
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-71.5, -20, -54, -1.5), count: 3600),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(20, 71.5, -54, -1.5), count: 3600),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-20, 20, -54, -42), count: 500),
            AQPlantZone(kind: .rotala, rect: SIMD4(-71, -46, -54, -46), count: 26, scale: 0.75...1.0),
            // round 4b: the middle back stems fuller and taller, and an Amazon sword as the feature plant
            AQPlantZone(kind: .rotala, rect: SIMD4(-40, -14, -54.5, -49), count: 18, scale: 0.8...1.05),
            AQPlantZone(kind: .sword, rect: SIMD4(2, 8, -52, -49), count: 1, scale: 1.05...1.15),
            // round 4c: a midground to match A: low stem groups and crypts between and behind the stones
            AQPlantZone(kind: .rotala, rect: SIMD4(-34, -20, -44, -36), count: 7, scale: 0.55...0.75),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(16, 30, -44, -36), count: 6, scale: 0.55...0.75),
            AQPlantZone(kind: .crypt, rect: SIMD4(-14, -6, -42, -36), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(8, 14, -42, -36), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -66, -40, -28), count: 4, scale: 0.8...1.0),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(66, 71.5, -40, -28), count: 4, scale: 0.8...1.0),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(46, 71, -54, -46), count: 20, scale: 0.75...0.95),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(18, 42, -54.5, -49), count: 16, scale: 0.75...1.0),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -58, -54.5, -46), count: 12, scale: 0.9...1.2),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(58, 71.5, -54.5, -46), count: 12, scale: 0.9...1.2),
            AQPlantZone(kind: .crypt, rect: SIMD4(-34, -26, -50, -44), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(30, 38, -50, -44), count: 2, scale: 0.8...1.0)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(-12, -50); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -40
    }

    /// D, the wood arch: two trunks meet high in the middle; a stone under the arch; stems behind.
    mutating func buildD(_ r: inout AquariumRandom) {
        let P = Self.P
        // Hardscape round 2: two separate pieces of driftwood leaning in from each foot and crossing near the top
        // (the left one behind, the right one in front), not one hoop: thick buried butts tapering to broken tips,
        // a fork off each, two broken stubs, the low side arms and the root kept where the anubias and the side
        // sleeves expect them. Own random stream; `r` advances exactly as the old arch did (plants unchanged).
        for n in [6, 6, 3, 3, 3, 3, 3, 3] { for _ in 0..<((n - 1) * 2) { _ = r.gauss() } }
        var w = AquariumRandom(seed: 406_2)
        wood = [
            // 0: the big piece, butt buried at the left foot, leaning right and twisting up past the middle, tip snapped
            AQBranchSpec(points: Self.arm([P(-53, 1, -29), P(-49, 15, -30), P(-45, 31, -33), P(-36, 47, -37), P(-21, 59, -41), P(-1, 65, -44), P(17, 68, -46)], wander: 1.6, &w), r0: 5.2, r1: 0.9, flare: true),
            // 1: a slimmer piece from the right foot, leaning left, crossing in front of the big one near the top
            AQBranchSpec(points: Self.arm([P(50, 1, -37), P(47, 14, -36), P(42, 30, -35), P(32, 46, -34), P(17, 58, -33), P(-1, 65, -32), P(-19, 69, -33)], wander: 1.4, &w), r0: 3.9, r1: 0.7, flare: true),
            // 2: the fork off the big piece, up and back to the left
            AQBranchSpec(points: Self.arm([P(-41, 39, -35), P(-50, 52, -41), P(-57, 64, -46)], wander: 1.4, &w), r0: 2.3, r1: 0.5),
            // 3: the fork off the right piece, up and back to the right
            AQBranchSpec(points: Self.arm([P(38, 37, -35), P(49, 49, -42), P(58, 60, -47)], wander: 1.4, &w), r0: 1.9, r1: 0.45),
            // 4 to 6: the low side arms and the root along the gravel (anubias on these)
            AQBranchSpec(points: Self.arm([P(-46, 17, -31), P(-56, 26, -41), P(-64, 38, -47)], wander: 1.4, &w), r0: 2.1, r1: 0.6),
            AQBranchSpec(points: Self.arm([P(46, 18, -36), P(54, 30, -44), P(61, 45, -48)], wander: 1.4, &w), r0: 1.9, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(-50, 6, -32), P(-60, 7, -41), P(-68, 8, -49)], wander: 0.8, &w), r0: 1.9, r1: 0.7),
            // 7, 8: broken stubs pointing up and back (old side branches that snapped off)
            AQBranchSpec(points: Self.arm([P(-29, 53, -39), P(-26, 59, -45), P(-24, 63, -48)], wander: 0.6, &w), r0: 1.5, r1: 1.0),
            AQBranchSpec(points: Self.arm([P(24, 53, -34), P(27, 58, -40), P(29, 61, -43)], wander: 0.6, &w), r0: 1.3, r1: 0.85)
        ]
        anubiasOnWood = [4, 5, 6]
        rocks = [
            AQRockSpec(x: 1, z: -37, radii: P(12.5, 16, 9.5), yaw: 0.3, tiltZ: -0.05, sink: 0.22, detail: 6),
            // a stone at each foot of the arch (the side sleeves lean on these, low, under the trunks)
            AQRockSpec(x: -46, z: -25, radii: P(10, 12, 7.5), yaw: 0.5, tiltZ: 0.1, sink: 0.22),
            AQRockSpec(x: 46, z: -26, radii: P(9.5, 11.5, 7.5), yaw: -0.7, tiltZ: -0.12, sink: 0.22),
            AQRockSpec(x: -15, z: -46, radii: P(7, 10, 6), yaw: 1.2, tiltZ: 0.1),
            AQRockSpec(x: 19, z: -47, radii: P(6, 8, 5), yaw: 2.4, tiltZ: -0.12),
            AQRockSpec(x: 66, z: -46, radii: P(5, 6, 4.5), yaw: 0.4, sink: 0.3),
            AQRockSpec(x: -66, z: -24, radii: P(3.6, 3, 3.2), yaw: 1.9, sink: 0.35)
        ]
        mounds = [SIMD4(0, -44, 22, 2.6), SIMD4(-50, -36, 16, 1.8), SIMD4(46, -38, 16, 1.6)]
        openSand = SIMD4(-28, 28, -22, 0)
        landings = [
            AQLandingRequest(name: "lean on the stone at the left foot", kind: .leanOnRock, x: -47, z: -10, yaw: 0.10),
            AQLandingRequest(name: "lean on the stone under the arch", kind: .leanOnRock, x: 0, z: -22, yaw: 0),
            AQLandingRequest(name: "lean on the stone at the right foot", kind: .leanOnRock, x: 47, z: -10, yaw: -0.10),
            AQLandingRequest(name: "open sand", kind: .openSand, x: 0, z: -8, yaw: 0)
        ]
        plants = [
            // round 4: the back stems taller so they read above the stones, and a sword between them
            AQPlantZone(kind: .rotala, rect: SIMD4(-40, -6, -54, -47), count: 30, scale: 1.0...1.3),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(8, 40, -54, -48), count: 24, scale: 0.95...1.25),
            AQPlantZone(kind: .sword, rect: SIMD4(-3, 3, -53, -50), count: 1, scale: 1.0...1.1),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -54, -54.5, -46), count: 14, scale: 0.95...1.25),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(54, 71.5, -54.5, -46), count: 14, scale: 0.9...1.2),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -68, -44, -34), count: 3, scale: 0.8...1.0),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(68, 71.5, -44, -34), count: 3, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(-32, -24, -52, -47), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(28, 36, -52, -47), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-71.5, -28, -46, -1.5), count: 1700),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(28, 71.5, -46, -1.5), count: 1700),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-28, 28, -47, -34), count: 400)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(-4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -38
    }

    /// E, slope and ledge: the bed banks up to the back left; a slab ledge on two stones with the cave
    /// under it; a stone spire on the left, a leaning driftwood log on the right.
    mutating func buildE(_ r: inout AquariumRandom) {
        let P = Self.P
        wood = [
            AQBranchSpec(points: Self.arm([P(57, 5, -31), P(53, 22, -34), P(47, 40, -40), P(41, 56, -45), P(37, 69, -47)], wander: 1.2, &r), r0: 4.3, r1: 1.0, flare: true),
            AQBranchSpec(points: Self.arm([P(52, 25, -35), P(61, 40, -41), P(66, 57, -45)], wander: 1.6, &r), r0: 2.1, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(47, 38, -40), P(32, 51, -48), P(20, 63, -50)], wander: 1.6, &r), r0: 1.9, r1: 0.5),
            AQBranchSpec(points: Self.arm([P(57, 6, -32), P(65, 7, -42), P(69, 8, -50)], wander: 0.8, &r), r0: 1.8, r1: 0.8)
        ]
        anubiasOnWood = [1, 3]
        rocks = [
            // the ledge: two supports, then the slab on them (y marker), the cave beneath
            AQRockSpec(x: -32, z: -42, radii: P(6.5, 8, 7), yaw: 0.2, sink: 0.2),
            AQRockSpec(x: -9, z: -43, radii: P(6.5, 8.5, 7), yaw: -0.3, sink: 0.2),
            AQRockSpec(x: -20.5, z: -42, radii: P(17, 4.4, 11), yaw: 0.05, tiltX: 0.04, tiltZ: -0.05, y: 0, detail: 6),
            // the spire, left
            AQRockSpec(x: -48, z: -28, radii: P(12, 19, 9), yaw: 0.6, tiltX: -0.08, tiltZ: -0.22, sink: 0.18, detail: 6),
            // the centre stone
            AQRockSpec(x: 6, z: -36, radii: P(11, 15, 8), yaw: -0.3, tiltZ: 0.08, sink: 0.22, detail: 6),
            AQRockSpec(x: -62, z: -45, radii: P(6, 9, 5), yaw: 1.3, tiltZ: 0.1),
            AQRockSpec(x: 27, z: -46, radii: P(5, 6.5, 4.5), yaw: 2.1),
            AQRockSpec(x: -38, z: -52, radii: P(4, 5, 3.5), yaw: 0.8, sink: 0.3),
            AQRockSpec(x: -20, z: -27, radii: P(2.6, 2, 2.4), yaw: 0.4, sink: 0.35),
            AQRockSpec(x: 66, z: -50, radii: P(4.5, 5.5, 4), yaw: 2.6),
            // at the log's foot: the right sleeves lean here, below the log's arms
            AQRockSpec(x: 50, z: -27, radii: P(9, 11.5, 7.5), yaw: -0.5, tiltZ: -0.08, sink: 0.22)
        ]
        mounds = [SIMD4(-34, -52, 30, 9.0), SIMD4(-60, -34, 18, 3.5), SIMD4(-20, -40, 16, 2.5), SIMD4(56, -44, 14, 1.4)]
        openSand = SIMD4(-26, 30, -20, 0)
        landings = [
            AQLandingRequest(name: "lean on the spire", kind: .leanOnRock, x: -46, z: -9, yaw: 0.12),
            AQLandingRequest(name: "lean on the centre stone", kind: .leanOnRock, x: 2, z: -21, yaw: -0.02),
            AQLandingRequest(name: "lean on the stone at the log's foot", kind: .leanOnRock, x: 49.5, z: -11, yaw: -0.10),
            AQLandingRequest(name: "open sand", kind: .openSand, x: 2, z: -7, yaw: 0)
        ]
        plants = [
            AQPlantZone(kind: .rotala, rect: SIMD4(-71, -42, -55, -48), count: 28, scale: 0.8...1.05),
            AQPlantZone(kind: .ludwigia, rect: SIMD4(-2, 28, -54, -49), count: 20, scale: 0.85...1.05),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(56, 71.5, -54.5, -46), count: 14, scale: 0.9...1.2),
            AQPlantZone(kind: .vallisneria, rect: SIMD4(-71.5, -64, -44, -32), count: 5, scale: 0.8...1.0),
            AQPlantZone(kind: .sword, rect: SIMD4(-4, 0, -52, -49), count: 1, scale: 1.0...1.1),
            AQPlantZone(kind: .crypt, rect: SIMD4(-42, -36, -36, -32), count: 2, scale: 0.8...1.0),
            AQPlantZone(kind: .crypt, rect: SIMD4(30, 38, -50, -45), count: 2, scale: 0.9...1.1),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-40, 0, -54, -33), count: 600),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(-71.5, -26, -34, -1.5), count: 1400),
            AQPlantZone(kind: .hairgrass, rect: SIMD4(30, 71.5, -34, -1.5), count: 1400)
        ]
        outflow = P(60, 70.5, -46); outflowDir = P(-1, 0, 0.22); intake = P(66, 22, -51.5)
        heater = P(-66.5, 50, -51); airstone = SIMD2(4, -51); thermometer = SIMD2(61, 62)
        floaterSpan = -70 ... -36
    }
}
