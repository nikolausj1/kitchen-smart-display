import Foundation
import simd

// The yellow tang (Zebrasoma flavescens), 13 cm, swum by the tang's brain (BlueTang/AquariumBlueTang.swift: rowing
// pectorals and a stiff body, the tail only for bursts, banking into tight turns, grazing along the rock). A little
// smaller than the blue tang and it keeps to the middle and lower water.
// Reefremake (2026-11-21): a generated model of its own (gen_fish_assets.py yellowtang: a photoreal side plate, Meshy
// image-to-3D, decimated to 3.6 k and 1.4 k triangles), replacing the painted skin on the blue tang's reshaped body.
// No skin glow: its yellow is lit by the tank's light like every other fish (the glow made it a flat glowing card).
extension FishSpecies {
    public static var yellowTang: FishSpecies {
        var s = FishSpecies.blueTang
        s.id = "yellowtang"
        s.lengthCM = 13
        s.lengthSpread = 0.04
        s.cruiseBL = 1.1
        s.depthBand = 12...50
        // the dark eye with a thin yellow-brown ring (measured on the mesh; the built eye sits on the painted one)
        s.eyeLook = FishEyeLook(inner: SIMD3(0.42, 0.32, 0.16), outer: SIMD3(0.16, 0.12, 0.07), pupil: 0.3)
        s.eyeScale = 0.98
        // its sails are dense yellow membranes, translucent only at the rims (the fin texture's soft alpha)
        s.meshFinOpacity = 0.9
        s.meshSkinGlow = 0
        // under the night light the lemon skin went beige and mustard: the lit colour is lifted in red and green and the
        // blue veil taken out of it (a grade of the reflected light, not light of its own: in the dark it is as dark as
        // any other fish)
        // (r2: the brass came from the clear coat and metal on the skin, now off in the brain; at 1.06 the night light left
        // it khaki, so the lift stays strong on a matte skin)
        s.meshBodyTint = SIMD3(1.4, 1.3, 0.72)
        s.meshPecOpacity = 0.75   // (r2: the rowing paddles visible against the flank)
        // the tall disc turns on the pectorals in a tight arc, hardly bending
        s.turnHover = 1.0
        s.waveE0 = 0.025
        return s
    }
}
