import Foundation
import simd

// Owner, round 4: the ocellaris clownfish (Amphiprion ocellaris), 8 cm, a hosting pair (AquariumClownfishPair).
// Orange with three white bands edged in black; it swims with its pectorals in a short, waddling, tail-wagging way,
// turning on the spot, rarely far from its anemone. Reef presets only (saltwater).
extension FishSpecies {
    public static var clownfish: FishSpecies {
        var s = FishSpecies.communityBase(id: "clownfish", lengthCM: 8)
        s.lengthSpread = 0.05
        s.tailAmp = 0.085; s.wavelength = 1.0; s.beatF0 = 3.2; s.beatF1 = 5.5
        s.thrustBL = 7; s.glideTau = 0.22                 // short glides: it waddles
        s.turnBeat = 6; s.turnCoast = 2.5; s.turnHover = 1.8
        s.coastLow = 0.6...0.8; s.coastHigh = 1.05...1.3
        s.cruiseBL = 0.6
        s.pecHz = 5
        s.depthBand = 4...40
        s.dartEvery = 1000...2000
        s.eyeLook = FishEyeLook(inner: SIMD3(1.0, 0.68, 0.25), outer: SIMD3(0.85, 0.42, 0.1), pupil: 0.13)
        s.meshFinOpacity = 0.92
        // overnight (reeffish): the waddle's tempo (the motor's tail beat is the stroke clock), turns on the spot, a level
        // body; and enough skin response that the orange and white stay orange and white under the actinic blue (the cast
        // worker saw them nearly black)
        s.beatF0 = 3.4; s.beatF1 = 3.0
        s.turnHover = 1.4
        s.pitchMax = 0.35
        s.meshSkinGlow = 0.62
        return s
    }
}
