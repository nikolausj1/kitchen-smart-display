import Foundation
import simd

// Round 4: the zebra danio (Danio rerio), 4.5 cm. Blue and gold stripes; the fastest fish in the tank, racing in a loose
// group just under the surface, end to end of the glass, darting and chasing. Generated mesh (3.7 k triangles; TV 1.4 k),
// AquariumFishSchool.
extension FishSpecies {
    public static var zebraDanio: FishSpecies {
        var s = FishSpecies.communityBase(id: "zebradanio", lengthCM: 4.5)
        s.tailAmp = 0.1; s.wavelength = 0.9; s.beatF0 = 4.0; s.beatF1 = 7.5; s.beatFMax = 24
        s.thrustBL = 13; s.glideTau = 0.24
        s.turnBeat = 8
        s.coastLow = 0.7...0.85; s.coastHigh = 1.1...1.3
        s.cruiseBL = 2.7
        s.depthBand = 58...73
        s.schoolRadiusBL = 8; s.separationBL = 1.4
        s.alignW = 1.1; s.cohesionW = 0.4; s.wanderW = 0.65
        s.dartEvery = 2.5...9; s.dartSpeed = 2.6
        s.eyeLook = FishEyeLook(inner: SIMD3(0.92, 0.88, 0.7), outer: SIMD3(0.55, 0.55, 0.5))
        s.meshFinOpacity = 0.5
        return s
    }
}
