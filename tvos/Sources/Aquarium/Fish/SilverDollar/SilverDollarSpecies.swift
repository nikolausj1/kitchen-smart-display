import Foundation
import simd

// Overnight (brightfish, Justin: "angelfish + german blue ram pair + silver dollars"): the silver dollar (Metynnis
// argenteus), 11 cm (about 14 cm at the cast's scale), a loose shoal of five in Bright Water's middle water. A round, strongly flattened silver disc: the
// flanks a mirror that flashes as the fish turns toward the light and goes grey when it tilts away, an olive-grey back,
// a small head with a large dark eye, clear to faintly dusky fins, a red-orange front to the anal fin.
//
// The cheap species path: the discus's generated mesh reshaped and repainted by `scripts/aquarium/paint_silverdollar.py`
// (lower and thinner, pelvic stubs cut, a short tall dorsal, a small adipose, a long falcate anal, a forked tail; the
// skin from body coordinates with the photographic grain of the archerfish's silver belly; no glow). Drawn by the scull
// skin (FishScullShader.silverSurface) with more mirror than the discus, so the flash comes from the lighting. Swum by
// AquariumFishSchool on the scull gait like the discus, but a steadier cruiser on slow tail sweeps, a tighter shoal
// that turns together, and skittish (a splash sends the shoal off as one).
extension FishSpecies {
    public static var silverDollar: FishSpecies {
        var s = FishSpecies.discus
        s.id = "silverdollar"
        s.lengthCM = 11
        s.lengthSpread = 0.06
        // more body in the stroke than the rigid discus: a body-caudal cruiser with a deep body
        s.waveE0 = 0.045; s.wavelength = 1.1; s.tailAmp = 0.095
        s.beatF0 = 1.4; s.beatF1 = 2.8; s.caudalLag = 0.55
        s.thrustBL = 2.8; s.glideTau = 1.4
        s.turnHover = 0.85; s.turnBeat = 4.4
        s.pitchMax = 0.3
        s.breathHz = 1.1; s.pecHz = 2.2
        s.depthBand = 22...50
        s.cruiseBL = 0.7
        // a loose shoal that keeps together and turns together
        s.schoolRadiusBL = 4.5; s.separationBL = 1.9
        s.alignW = 1.1; s.cohesionW = 0.6; s.wanderW = 0.22
        s.dartEvery = 14...34; s.dartSpeed = 1.8
        s.escapeSpeedBL = 3.4
        s.eyeScale = 0.98
        s.eyeBulge = 0.28
        var sc = s.scull ?? FishScullSpec()
        sc.dorsalFold = 0.3; sc.analFold = 0.26
        sc.finHeight = 0.13; sc.caudalReach = 0.15
        sc.rippleAmp = 0.008; sc.rippleHz = 1.1
        // the fins in the body's own silver skin where they cover the disc, clear membrane beyond its edge (the texture's
        // alpha); no stub cut needed (the painter removed the pelvic stubs from the mesh)
        sc.meshFinSkin = true
        sc.meshFinOpacity = 1
        sc.meshNormalIntensity = 0.9
        sc.meshBuiltEyes = false            // (the measured eye in fish.json gives the built one)
        // a large dark eye: a dusky silver ring round a big pupil, darker above
        sc.meshEyeLook = FishEyeLook(inner: SIMD3(0.55, 0.53, 0.46), outer: SIMD3(0.3, 0.29, 0.25),
                                     upper: SIMD3(0.2, 0.18, 0.14), pupil: 0.2, iris: 0.5, rim: SIMD3(0.2, 0.2, 0.19))
        // the mirror: more reflection and a slightly stronger sky lobe than the discus (FishScullShader.silverSurface)
        sc.silverMirror = 0.9
        sc.silverMetal = 0.5
        sc.silverSheen = 0.3
        sc.pecAccelBL = 0.5
        sc.glideTau = 2.0
        sc.lateralTau = 0.22; sc.verticalTau = 0.55
        sc.yawAccel = 1.9
        sc.dartDrive = 2.8
        s.scull = sc
        return s
    }
}
