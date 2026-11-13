import Foundation
import simd

// Round 4: the tiger barb (Puntigrus tetrazona), 6 cm. Gold with black bands and red fins; nippy and restless: short
// hard bursts, quick turns, a fish flicking off every few seconds and back, the little school never quite settling.
// Generated mesh (3.7 k triangles; TV 1.4 k), AquariumFishSchool. Its black dorsal is dense.
extension FishSpecies {
    public static var tigerBarb: FishSpecies {
        var s = FishSpecies.communityBase(id: "tigerbarb", lengthCM: 6)
        s.tailAmp = 0.11; s.wavelength = 0.92; s.beatF0 = 3.2; s.beatF1 = 7.5
        s.thrustBL = 12; s.glideTau = 0.3
        s.turnBeat = 9; s.turnCoast = 2.2
        s.coastLow = 0.45...0.7; s.coastHigh = 1.3...1.8           // jerky: hard kicks, long-ish coasts
        s.cruiseBL = 1.7
        s.depthBand = 14...44
        s.schoolRadiusBL = 6; s.separationBL = 1.1
        s.alignW = 0.8; s.cohesionW = 0.55; s.wanderW = 0.6
        s.dartEvery = 1.5...5; s.dartSpeed = 3.0
        s.eyeLook = FishEyeLook(inner: SIMD3(0.95, 0.8, 0.45), outer: SIMD3(0.8, 0.45, 0.15), upper: SIMD3(0.7, 0.2, 0.08))
        s.meshFinOpacity = 0.75
        return s
    }
}
