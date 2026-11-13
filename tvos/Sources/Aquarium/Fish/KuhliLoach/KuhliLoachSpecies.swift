import Foundation
import simd

// Second pass of round 4: the kuhli loach (Pangio kuhlii), 9 cm, a few together. A banded, worm-thin eel of a loach
// that wriggles along the sand with the whole body: an anguilliform wave (the amplitude nearly as large at the head as
// at the tail, several wavelengths' worth of bends along the body), slow, low, in a loose little group. Generated mesh
// (TV level too), AquariumFishSchool.
extension FishSpecies {
    public static var kuhliLoach: FishSpecies {
        var s = FishSpecies.communityBase(id: "kuhli", lengthCM: 9)
        s.waveE0 = 0.55; s.wavelength = 0.55; s.tailAmp = 0.075; s.caudalLag = 0.3
        s.beatF0 = 2.2; s.beatF1 = 3.5
        s.thrustBL = 5; s.glideTau = 0.2                     // eels hardly glide: they wriggle the whole way
        s.coastLow = 0.8...0.92; s.coastHigh = 1.05...1.15
        s.turnBeat = 4; s.turnHover = 0.6
        s.pitchMax = 0.25
        s.cruiseBL = 0.45
        s.depthBand = 2...7
        s.schoolRadiusBL = 3; s.separationBL = 0.6
        s.alignW = 0.4; s.cohesionW = 0.5; s.wanderW = 0.8
        s.dartEvery = 12...35; s.dartSpeed = 1.8
        s.pivot = 0.5
        s.meshPecScale = 1
        s.eyeLook = FishEyeLook(inner: SIMD3(0.55, 0.45, 0.3), outer: SIMD3(0.3, 0.25, 0.18), pupil: 0.2)
        s.eyeScale = 0.9
        s.meshFinOpacity = 0.8
        return s
    }
}
