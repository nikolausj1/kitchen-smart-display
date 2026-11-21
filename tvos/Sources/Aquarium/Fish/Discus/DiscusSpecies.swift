import Foundation
import simd

// Round 4: the discus (Symphysodon aequifasciatus), 15 cm, a small group. Round, flat, brown with turquoise lines and a
// red eye: the slow, regal fish of the tank. Built like the angelfish (the generated mesh through FishTemplate.makeScull,
// the scull gait: pectoral rowing, a still body, long glides, turning on the spot), its low wraparound fins drawn in the
// body's own skin (as the gourami's), swum as a loose group by AquariumFishSchool. 3.6 k triangles; TV 1.36 k.
extension FishSpecies {
    public static var discus: FishSpecies {
        var s = FishSpecies.angelfish
        s.id = "discus"
        s.lengthCM = 15
        s.lengthSpread = 0.05
        s.waveE0 = 0.03; s.wavelength = 1.2; s.tailAmp = 0.07
        s.beatF0 = 1.1; s.beatF1 = 2.2; s.caudalLag = 0.6
        s.thrustBL = 2.2; s.glideTau = 1.6
        s.turnHover = 0.6
        s.breathHz = 0.9; s.pecHz = 1.8
        s.gillS = 0.24; s.mouthS = 0.03
        s.depthBand = 26...52
        s.cruiseBL = 0.35
        s.schoolRadiusBL = 4; s.separationBL = 1.3
        s.alignW = 0.6; s.cohesionW = 0.5; s.wanderW = 0.3
        s.dartEvery = 12...30; s.dartSpeed = 1.6   // (fish fix: an occasional short move; was 25 to 60 s)
        s.escapeSpeedBL = 2.6
        var sc = FishScullSpec()
        sc.dorsalFold = 0.2; sc.analFold = 0.18
        sc.finHeight = 0.14; sc.caudalReach = 0.16
        sc.rippleAmp = 0.012; sc.rippleHz = 0.9
        sc.meshFinSkin = true
        sc.meshFinOpacity = 0.97
        sc.meshNormalIntensity = 0.25
        sc.meshBuiltEyes = false            // the measured eye in fish.json gives the built one
        sc.meshEyeLook = FishEyeLook(inner: SIMD3(0.95, 0.4, 0.22), outer: SIMD3(0.75, 0.08, 0.05))
        sc.pecAccelBL = 0.35
        sc.glideTau = 2.6
        sc.lateralTau = 0.25; sc.verticalTau = 0.6
        sc.yawAccel = 1.2
        s.scull = sc
        return s
    }
}
