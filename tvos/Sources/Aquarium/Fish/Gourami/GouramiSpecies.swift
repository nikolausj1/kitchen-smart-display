import Foundation
import simd

// The pearl gourami (Trichopodus leerii), round 3: an 11 cm labyrinth fish, slow and graceful, near the top and in
// the plants. Built like the angelfish (the generated mesh through FishTemplate.makeScull, the scull gait), with its
// own numbers: an oval, compressed body that rows with the pectorals and steers with a soft tail, long rounded
// dorsal and anal fins, and the two thread-like ventral feelers as the fourth mesh group (pack_fish_assets.py
// splits them off below the throat), which reach out and touch leaves, wood and each other.

extension FishSpecies {
    public static var pearlGourami: FishSpecies {
        var s = FishSpecies.angelfish
        s.id = "gourami"
        s.lengthCM = 11
        s.lengthSpread = 0.05
        s.pectoral = FishPectoralSpec(hinge: SIMD3(0.2, -0.02, 0.04), length: 0.12, spread: 0.32, droop: 0.1, rays: 10)
        // (motion 3: "the body stays rigid": a little more of the body in the glide's slow sweeps, e0 0.06 from 0.03, tail 0.11
        // from 0.085)
        s.waveE0 = 0.06
        s.wavelength = 1.05
        s.tailAmp = 0.11
        s.beatF0 = 1.3
        s.beatF1 = 2.6
        s.caudalLag = 0.6
        s.pivot = 0.34
        s.thrustBL = 2.6
        s.glideTau = 1.4
        s.turnHover = 0.8
        s.pitchMax = 0.55          // it tips nose up for a gulp at the surface
        s.breathHz = 1.0
        s.pecHz = 2.1
        s.gillS = 0.2
        s.mouthS = 0.03
        s.eye = SIMD4(0.075, 0.02, 0.03, 0.026)
        s.depthBand = 50...72
        s.cruiseBL = 0.42
        s.escapeSpeedBL = 3
        var sc = FishScullSpec()
        sc.dorsalFold = 0.3
        sc.analFold = 0.25
        sc.finHeight = 0.2
        sc.caudalReach = 0.2
        sc.rippleAmp = 0.018
        sc.rippleHz = 1.1
        // the feelers on the mesh: root under the throat, tip down and forward below the chin
        // round 3: one long fine thread per side, grown from the throat (the mesh's own threads, four of them,
        // floated loose below the chin); they drop, then trail back, nearly a body length
        sc.meshProceduralVentrals = true
        sc.meshFinSkin = true
        sc.meshVentralRoot = SIMD2(0.2, -0.012)
        sc.ventralZ0 = 0.004
        sc.meshVentralTip = SIMD2(0.5, -0.46)
        sc.ventralBend = SIMD2(-0.02, -0.24)
        // motion 3 ("no ventral feeler threads"): the threads were built, but 0.009 TL wide with a 0.12 root flare they came out
        // 0.001 to 0.002 TL (0.02 cm, a fifth of a pixel at 1080p) and vanished. 0.16 with no flare draws a thread of about 0.011
        // TL near the root to 0.006 at the tip through the texture's soft core: 2 px to 1 px at couch distance, about a real
        // feeler's thickness at this cast scale
        sc.ventralWidth = 0.16
        sc.ventralTint = SIMD3(1.0, 0.72, 0.5)
        sc.meshVentralSqueeze = 1
        sc.meshEye = SIMD4(0.072, 0.03, 0.03, 0.022)
        sc.meshFinOpacity = 0.96     // its fins are dense with the pearl lace (and a near-opaque fin hides the stepped body/fin split)
        sc.meshNormalIntensity = 0.22   // the albedo relief read as hammered foil at 0.7
        sc.meshBuiltEyes = false   // its painted eye reads well (red-brown iris); the built one sat off the head
        // round 4: a built eye on the painted one measured on the mesh (fish.json mesh.eye), so it can look about
        sc.ventralRootFlare = 0.0    // round 4: a thread from the root, no pale membrane stub (motion 3: 0 with the wider thread)
        sc.meshEyeLook = FishEyeLook(inner: SIMD3(0.78, 0.5, 0.3), outer: SIMD3(0.45, 0.16, 0.08), upper: SIMD3(0.55, 0.12, 0.06), pupil: 0.12)
        sc.pecAccelBL = 0.45
        sc.glideTau = 2.0
        sc.lateralTau = 0.25
        sc.verticalTau = 0.5
        sc.yawAccel = 1.8
        s.scull = sc
        return s
    }
}
