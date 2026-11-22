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
        s.meshNeon = 0   // (fishlook follow-up: simply blue, not a neon stripe; replaces the fs_iridGlow workaround in AquariumBlueTang)
        s.tailAmp = 0.075; s.wavelength = 1.1; s.beatF0 = 2.2; s.beatF1 = 4.0
        s.thrustBL = 6; s.glideTau = 0.6
        s.coastLow = 0.75...0.9; s.coastHigh = 1.05...1.2   // nearly steady: it always moves
        s.turnBeat = 3; s.turnCoast = 1.2
        s.cruiseBL = 1.3
        s.depthBand = 18...62
        s.wanderW = 1.2
        s.dartEvery = 6...14; s.dartSpeed = 1.8
        s.escapeSpeedBL = 6
        s.meshFinOpacity = 0.92
        // overnight (reeffish): a level swimmer (it climbed and dived at 30 degrees to reach a goal), a stiff body that
        // turns on the pectorals (AquariumBlueTang rows them and cuts the tail wave), a little skin response under the blue
        s.pitchMax = 0.3
        s.waveE0 = 0.03; s.pivot = 0.4
        s.turnHover = 0.8
        // reefremake (2026-11-21): a regenerated model (a real specimen plate, Meshy, the pectorals and pelvics split
        // for the rowing gait) in place of the painted skin; no skin glow (it lit the blue like daylight in the night tank)
        s.meshSkinGlow = 0
        s.meshPecOpacity = 0.7   // (reefremake r2: the rowing paddles visible against the flank)
        s.eyeScale = 0.98
        s.eyeLook = FishEyeLook(inner: SIMD3(0.14, 0.16, 0.22), outer: SIMD3(0.06, 0.07, 0.1), pupil: 0.34)
        return s
    }
}
