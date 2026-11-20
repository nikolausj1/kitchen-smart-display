import Foundation
import simd

// Overnight (reeffish): the royal gramma (Gramma loreto), 7 cm. The front half vivid magenta-violet, the back half gold,
// the colours meeting in a speckled slant; a black line through the eye and a black spot at the front of the dorsal fin.
// Under the actinic light the violet glows. The cheap species path: the German blue ram's mesh (an elongate body with a
// long dorsal and anal fin, the closest shape shipped) with its own painted skin (`paint_reef_skins.py royalgramma`).
// A shy cave fish: it hangs near the rock low in the tank, each one alone, hovering and turning, darting back to the rock
// (an AquariumFishSchool of two that hardly school: low cohesion, wide separation, the grazers' pecking errand).
extension FishSpecies {
    public static var royalGramma: FishSpecies {
        var s = FishSpecies.communityBase(id: "royalgramma", lengthCM: 7)
        s.lengthSpread = 0.06
        s.tailAmp = 0.08; s.wavelength = 1.0; s.beatF0 = 2.4; s.beatF1 = 4.5
        s.thrustBL = 7; s.glideTau = 0.45
        s.coastLow = 0.3...0.55; s.coastHigh = 1.2...1.6
        s.turnHover = 1.4
        s.cruiseBL = 0.6
        s.pitchMax = 0.5
        s.depthBand = 8...30
        s.schoolRadiusBL = 14; s.separationBL = 5
        s.alignW = 0.05; s.cohesionW = 0.05; s.separationW = 1.6; s.wanderW = 0.8
        s.dartEvery = 6...16; s.dartSpeed = 1.8
        s.eyeLook = FishEyeLook(inner: SIMD3(0.75, 0.6, 0.25), outer: SIMD3(0.3, 0.15, 0.3), pupil: 0.16)
        s.meshFinOpacity = 0.85
        s.meshSkinGlow = 0.16
        return s
    }
}
