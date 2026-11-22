import Foundation
import simd

// Second pass: the marbled hatchetfish (Carnegiella strigata), 3.5 cm. A straight flat back and a deep keel of a
// belly, marbled brown and cream; a small school that hangs right under the surface (the water nobody else uses),
// backs level with the meniscus, hardly moving, then all darting a few lengths at once (they can leap). Generated mesh
// (3.7 k triangles; TV 1.4 k), AquariumFishSchool.
extension FishSpecies {
    public static var hatchetfish: FishSpecies {
        var s = FishSpecies.communityBase(id: "hatchet", lengthCM: 3.5)
        s.waveE0 = 0.05; s.tailAmp = 0.085; s.wavelength = 1.05; s.beatF0 = 2.8; s.beatF1 = 7
        s.thrustBL = 11; s.glideTau = 0.45
        s.turnHover = 1.2
        s.coastLow = 0.3...0.5; s.coastHigh = 1.4...1.9     // long still hangs, then a sudden burst
        s.cruiseBL = 0.7
        s.pitchMax = 0.15                                     // backs stay level with the surface
        s.depthBand = 74...78
        s.schoolRadiusBL = 6; s.separationBL = 1.3
        s.alignW = 1.3; s.cohesionW = 0.7; s.wanderW = 0.3
        s.dartEvery = 3...10; s.dartSpeed = 3.2
        s.eyeLook = FishEyeLook(inner: SIMD3(0.95, 0.93, 0.85), outer: SIMD3(0.62, 0.62, 0.58))
        s.meshSilver = 0.95   // fishlook: a mirror flank (was the community skin's 0.35: flat grey cut-outs)
        s.meshFinOpacity = 0.9                                 // the thin keel is partly in the fin group: keep it dense
        return s
    }
}
