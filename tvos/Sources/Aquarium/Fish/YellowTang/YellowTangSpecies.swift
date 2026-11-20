import Foundation
import simd

// Overnight (reeffish, "more fish that are cool and exotic"): the yellow tang (Zebrasoma flavescens), 13 cm. Lemon yellow
// all over with the white scalpel at the tail base, a tall dorsal and anal fin. The cheap species path: the blue tang's
// mesh (the same surgeonfish body) with its own painted skin (`scripts/aquarium/paint_reef_skins.py yellowtang`), swum by
// the tang's brain (AquariumBlueTang: rowing pectorals, a stiff body, grazing along the rock). A little smaller, a more
// diligent grazer than the blue tang, and it keeps to the middle and lower water.
extension FishSpecies {
    public static var yellowTang: FishSpecies {
        var s = FishSpecies.blueTang
        s.id = "yellowtang"
        s.lengthCM = 13
        s.lengthSpread = 0.04
        s.cruiseBL = 1.15
        s.depthBand = 14...52
        s.eyeLook = FishEyeLook(inner: SIMD3(0.35, 0.32, 0.26), outer: SIMD3(0.12, 0.1, 0.09), pupil: 0.22)
        // yellow under the actinic blue goes olive without some response of its own
        s.meshSkinGlow = 0.45
        s.eyeScale = 0.82   // (pass 3: the built eye a little smaller: the big round one read as a cartoon)
        return s
    }
}
