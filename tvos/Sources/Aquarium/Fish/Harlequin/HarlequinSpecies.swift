import Foundation
import simd

// Round 4: the harlequin rasbora (Trigonostigma heteromorpha), 4.5 cm. Copper-pink with the black wedge; a loose, slow
// shoal in the middle water near the plants, hanging in the current more than travelling, each fish a little apart and
// turning on its own clock. Generated mesh (3.7 k triangles; TV 1.4 k), AquariumFishSchool.
extension FishSpecies {
    public static var harlequin: FishSpecies {
        var s = FishSpecies.communityBase(id: "harlequin", lengthCM: 4.5)
        s.tailAmp = 0.09; s.wavelength = 1.0; s.beatF0 = 2.6; s.beatF1 = 5.0
        s.thrustBL = 8; s.glideTau = 0.4
        s.cruiseBL = 1.15
        s.depthBand = 22...46
        s.schoolRadiusBL = 8; s.separationBL = 1.7
        s.alignW = 0.65; s.cohesionW = 0.35; s.separationW = 1.4; s.wanderW = 0.55
        s.dartEvery = 6...20
        s.eyeLook = FishEyeLook(inner: SIMD3(0.95, 0.82, 0.55), outer: SIMD3(0.75, 0.45, 0.25))
        s.meshFinOpacity = 0.55
        return s
    }
}
