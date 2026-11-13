import Foundation
import simd

// Round 4: the German blue ram (Mikrogeophagus ramirezi), 5 cm, a pair. Gold head, electric blue spangles, the black
// bar through a red eye. A dwarf cichlid of the bottom water: it hovers, glides a few lengths, stops dead and picks at the
// sand (the school's peck errand, often), the two staying close. Generated mesh (3.6 k triangles; TV 1.35 k).
extension FishSpecies {
    public static var germanBlueRam: FishSpecies {
        var s = FishSpecies.communityBase(id: "ram", lengthCM: 5)
        s.tailAmp = 0.085; s.wavelength = 1.05; s.beatF0 = 2.2; s.beatF1 = 4.5
        s.thrustBL = 7; s.glideTau = 0.5
        s.coastLow = 0.35...0.6; s.coastHigh = 1.2...1.6
        s.cruiseBL = 0.8
        s.depthBand = 7...18
        s.schoolRadiusBL = 7; s.separationBL = 1.6
        s.alignW = 0.5; s.cohesionW = 0.6; s.wanderW = 0.5
        s.dartEvery = 8...24
        s.eyeLook = FishEyeLook(inner: SIMD3(0.95, 0.35, 0.2), outer: SIMD3(0.7, 0.08, 0.05))
        s.meshFinOpacity = 0.92
        return s
    }
}
