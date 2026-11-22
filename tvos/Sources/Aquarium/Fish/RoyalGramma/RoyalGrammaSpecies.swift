import Foundation
import simd

// The royal gramma (Gramma loreto), 7 cm: the front half violet to magenta, the rear half golden yellow, meeting in a
// band of mixed spots; a dark line through the eye, a dark spot at the front of the dorsal fin, violet pelvics.
// Reefremake (2026-11-21): a generated model of its own (gen_fish_assets.py royalgramma: a photoreal side plate, Meshy
// image-to-3D, decimated to 3.6 k and 1.4 k triangles), replacing the painted skin on the ram's body, and its own brain
// (AquariumRoyalGramma.swift): each fish keeps a home on the rock, hovers belly to the rock (upside down under a ledge),
// hops a short way along it and darts back in when a bigger fish comes. No skin glow (its violet went neon with it).
extension FishSpecies {
    public static var royalGramma: FishSpecies {
        var s = FishSpecies.communityBase(id: "royalgramma", lengthCM: 7)
        s.lengthSpread = 0.06
        // a basslet: short quick beats of a fairly stiff body, the pectorals fanning all the time it hovers
        s.tailAmp = 0.085; s.wavelength = 1.0; s.beatF0 = 2.6; s.beatF1 = 5.0
        s.waveE0 = 0.05
        s.thrustBL = 8; s.glideTau = 0.3
        s.coastLow = 0.3...0.55; s.coastHigh = 1.2...1.6
        s.turnHover = 1.5; s.turnBeat = 6
        s.pecHz = 5.5
        s.cruiseBL = 1.0
        s.pitchMax = 0.45
        s.depthBand = 4...30
        s.dartSpeed = 2.0
        s.escapeSpeedBL = 10
        s.eyeLook = FishEyeLook(inner: SIMD3(0.55, 0.45, 0.32), outer: SIMD3(0.2, 0.12, 0.2), pupil: 0.24)
        s.eyeScale = 1.0
        s.meshFinOpacity = 0.8
        s.meshSkinGlow = 0
        s.meshPecOpacity = 0.55   // (reefremake r2: the quivering pectorals visible)
        return s
    }
}
