import Foundation
import simd

// Round 4: the clown loach (Chromobotia macracanthus), 10 cm young adults, a trio. Orange with three black bands and
// red fins; a bottom fish that moves as a little gang along the sand and the foot of the wood, nose down, with a longer,
// more eel-like body wave than the midwater fish, now and then lying over on a flank (the school's scratch errand).
// Generated mesh (3.7 k triangles; TV 1.4 k), AquariumFishSchool.
extension FishSpecies {
    public static var clownLoach: FishSpecies {
        var s = FishSpecies.communityBase(id: "clownloach", lengthCM: 10)
        // overnight motion pass (Justin: "the body mechanics and the swimming mechanics ... look very fake"): a loach swims
        // with a quick wriggle of the whole body, the head swinging too, not a tetra's tail beat: more amplitude from the
        // head back, a shorter wave, a faster beat
        s.waveE0 = 0.26; s.tailAmp = 0.16; s.wavelength = 0.72; s.beatF0 = 3.0; s.beatF1 = 5.0
        s.thrustBL = 7; s.glideTau = 0.35
        s.turnBeat = 5; s.turnHover = 0.7
        s.cruiseBL = 0.95
        s.depthBand = 3...12
        s.schoolRadiusBL = 4; s.separationBL = 0.9
        s.alignW = 0.9; s.cohesionW = 0.9; s.wanderW = 0.45
        s.dartEvery = 10...28; s.dartSpeed = 2.0
        s.gillS = 0.2; s.mouthS = 0.02
        s.eyeLook = FishEyeLook(inner: SIMD3(0.85, 0.7, 0.45), outer: SIMD3(0.45, 0.32, 0.18))
        s.meshFinOpacity = 0.92
        return s
    }
}
