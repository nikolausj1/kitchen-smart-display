import Foundation
import simd

// Owner, round 4 ("maybe add a blue tang"): the palette surgeonfish (Paracanthurus hepatus), 15 cm (an aquarium-sized
// young adult). Royal blue, the black palette mark, a yellow tail; a fast, constant cruiser that sweeps the whole tank
// in long arcs, rowing with its pectorals and beating the tail in bursts, never still for long. AquariumFishSchool of
// one (travel most of the time), its long darts sweeping end to end. Reef presets only (saltwater).
extension FishSpecies {
    public static var blueTang: FishSpecies {
        var s = FishSpecies.communityBase(id: "bluetang", lengthCM: 15)
        s.lengthSpread = 0.04
        s.tailAmp = 0.075; s.wavelength = 1.1; s.beatF0 = 2.2; s.beatF1 = 4.0
        s.thrustBL = 6; s.glideTau = 0.6
        s.coastLow = 0.75...0.9; s.coastHigh = 1.05...1.2   // nearly steady: it always moves
        s.turnBeat = 3; s.turnCoast = 1.2
        s.cruiseBL = 1.3
        s.depthBand = 18...62
        s.wanderW = 1.2
        s.dartEvery = 6...14; s.dartSpeed = 1.8
        s.escapeSpeedBL = 6
        s.eyeLook = FishEyeLook(inner: SIMD3(0.75, 0.78, 0.85), outer: SIMD3(0.3, 0.33, 0.42), pupil: 0.14)
        s.meshFinOpacity = 0.92
        return s
    }
}
