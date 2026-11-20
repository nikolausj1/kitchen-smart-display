import Foundation
import simd

// Overnight (reeffish): the blue-green chromis (Chromis viridis), 7 cm, a small school. Pale apple green over the back,
// blue-green flanks, a silvery belly, a forked tail; iridescent under the actinic light. The cheap species path: the
// harlequin rasbora's mesh (a compressed body and a forked tail) with its own painted skin (`paint_reef_skins.py
// chromis`). A tight, busy school in the open water above the reef, picking plankton from the current, the whole group
// diving to the rock together when something frightens it (AquariumFishSchool).
extension FishSpecies {
    public static var chromis: FishSpecies {
        var s = FishSpecies.communityBase(id: "chromis", lengthCM: 7)
        s.lengthSpread = 0.08
        s.tailAmp = 0.09; s.wavelength = 1.0; s.beatF0 = 2.8; s.beatF1 = 5.0
        s.thrustBL = 8; s.glideTau = 0.38
        s.cruiseBL = 1.0
        s.depthBand = 30...58
        s.schoolRadiusBL = 4; s.separationBL = 1.4
        s.alignW = 1.1; s.cohesionW = 1.0; s.separationW = 1.4; s.wanderW = 0.25
        s.dartEvery = 10...24; s.dartSpeed = 1.8
        s.eyeLook = FishEyeLook(inner: SIMD3(0.75, 0.82, 0.72), outer: SIMD3(0.3, 0.38, 0.35), pupil: 0.2)
        s.meshFinOpacity = 0.5
        s.meshSkinGlow = 0.03
        return s
    }
}
