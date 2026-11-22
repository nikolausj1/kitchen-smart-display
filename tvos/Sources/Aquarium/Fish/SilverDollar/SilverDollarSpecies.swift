import Foundation
import simd

// Overnight (brightfish, Justin: "angelfish + german blue ram pair + silver dollars"): the silver dollar (Metynnis
// argenteus), young adults of 9.5 cm (about 12 cm at the cast's scale; round 2, from 11: five larger discs took over the
// tank), a loose shoal of five in Bright Water's middle water. A round, strongly flattened silver disc: the
// flanks a mirror that flashes as the fish turns toward the light and goes grey when it tilts away, an olive-grey back,
// a small head with a large dark eye, clear to faintly dusky fins, a red-orange front to the anal fin.
//
// Made through the generated-model pipeline (silverdollar package, after the hand-painted reshaped discus failed): one
// generated side plate, Meshy image-to-3D, decimated to 3.6 k triangles (TV level 1.36 k, picked up from fish.json
// `mesh.tv` on the .appleTV preset by FishTemplate.makeScull), packed by pack_fish_assets.py (MESH_ONLY, its own
// pectoral and pelvic split) and the eye measured on the mesh. Drawn by the scull skin (FishScullShader.silverSurface),
// so the flash comes from the lighting, not the texture; no glow. Swum by AquariumFishSchool on the scull gait like the
// discus, but a steadier cruiser on slow tail sweeps, a tighter shoal that turns together, and skittish (a splash sends
// the shoal off as one).
extension FishSpecies {
    public static var silverDollar: FishSpecies {
        var s = FishSpecies.discus
        s.id = "silverdollar"
        s.lengthCM = 9.5
        s.lengthSpread = 0.1   // (round 3: about 8 to 11 cm; all five looked the same size)
        // more body in the stroke than the rigid discus: a body-caudal cruiser with a deep body
        // (round 3: a shorter wave and a little more amplitude, so the rear third and the tail stalk carry some of the beat;
        // was 1.1 and 0.095, where only the tail plate moved)
        // (motion 3: the reviewers still saw "only the tail plate flicks": the stroke starts further forward, e0 0.07 from 0.045, and
        // swings a little wider, 0.13 from 0.11, so the rear half of the disc and the tail stalk bend with each sweep)
        s.waveE0 = 0.07; s.wavelength = 0.9; s.tailAmp = 0.13
        s.beatF0 = 1.4; s.beatF1 = 2.8; s.caudalLag = 0.55
        s.thrustBL = 2.8; s.glideTau = 1.4
        s.turnHover = 0.4; s.turnBeat = 4.4   // (round 2: from 0.85; it turned on the spot about its centre like a card, now in arcs)
        s.pitchMax = 0.2   // (round 2: from 0.3; the disc tilted steeply in the turn strip)
        s.breathHz = 1.1; s.pecHz = 2.2
        s.depthBand = 22...50
        s.cruiseBL = 0.7
        // a loose shoal that keeps together and turns together
        s.schoolRadiusBL = 5; s.separationBL = 2.4   // (round 2: from 4.5 and 1.9; two sat in each other's outline on screen)
        // (round 2) a hard floor too: two thin discs side by side 8.5 cm apart with 2 cm between them in depth could cut
        // into each other at the old 0.75
        s.hardSpacing = true; s.hardSpacingBL = 0.95
        s.alignW = 1.1; s.cohesionW = 0.6; s.wanderW = 0.22
        s.dartEvery = 14...34; s.dartSpeed = 1.8
        s.escapeSpeedBL = 3.4
        s.eyeScale = 1
        s.eyeBulge = 0.28
        var sc = s.scull ?? FishScullSpec()
        sc.dorsalFold = 0.3; sc.analFold = 0.26
        sc.finHeight = 0.13; sc.caudalReach = 0.15
        sc.rippleAmp = 0.008; sc.rippleHz = 1.1
        // generated mesh: the dorsal, anal, caudal and pelvics are real thin membranes with soft rims from the fin texture's
        // alpha. Round 2 (they read as white paper): no constant self-light and pigment mode (the membrane surface's
        // fs_bright), so they are lit, tinted see-through sheets; the anal's red stays saturated, the tail's dusky edge shows
        sc.meshFinSkin = false
        sc.meshFinOpacity = 0.55
        sc.meshFinBacklit = 0.1
        sc.meshFinPigment = 0.9
        // the relief is the bake's own scales with a random tilt per scale (pack_fish_assets.scale_tilt_normal)
        sc.meshNormalIntensity = 0.45   // (round 2: 0.8 with the mips off read as salt-and-pepper glitter)
        // the pectoral: the packer maps it onto the dorsal's rayed membrane (its generated UVs sat on the flank and it drew
        // as a pale flake): a clear fan
        sc.meshPecOpacity = 0.3
        sc.meshBuiltEyes = false            // (the eye measured on the mesh in fish.json places the built one)
        // a large eye: a bright silver iris round a big dark pupil (the plate's pupil is half the iris)
        sc.meshEyeLook = FishEyeLook(inner: SIMD3(0.8, 0.8, 0.76), outer: SIMD3(0.52, 0.52, 0.48),
                                     pupil: 0.25, iris: 0.5, rim: SIMD3(0.34, 0.34, 0.31))
        // round 2, the scale mirror (FishScullShader.silverScaleSurface, no emission): the pale bake held to a mid-grey base,
        // a broad band where the upper flank reflects the bright water above, a flash when the side turns square to the key,
        // each read through the per-scale tilts; the sky-lobe sheen of silverSurface is not used
        // (lead, after round 3: 0.64 / 0.26 / 0.4 left the steady flank a pewter grey, duller than round 2's silver; the
        // base is back up, the flash stays narrow and capped at 1.12 in the shader)
        // (fishlook round 3: a bright cool silver, not a metal mirror (that reflected the plants: olive-grey clay): the
        // silver texels neutral and cool at 1.4 (the platelets' sideways mirror), slightly brighter toward the sky (0.15), the flash
        // 0.25, cap 1.75, metal 0.2)
        sc.silverScales = SIMD3(1.4, 0.15, 0.25)
        sc.silverMirror = 0.9
        sc.silverMetal = 0.2
        sc.silverSheen = 0
        sc.pecAccelBL = 0.5
        sc.glideTau = 2.0
        sc.lateralTau = 0.22; sc.verticalTau = 0.55
        sc.yawAccel = 1.4   // (round 2: from 1.9; a turn swung head-on to broadside in 0.2 s, a rigid disc flipping like a card)
        sc.dartDrive = 2.8
        // (motion 3 round 2, sweep 8 "drift with almost no tail beat": a body-caudal cruiser, it sweeps the tail from a slow
        // drift, 0.04 BL/s, full at 0.29, where the angelfish rows on its pectorals up to 0.12 and 0.57)
        sc.cruiseStartBL = 0.04; sc.cruiseFullBL = 0.25
        s.scull = sc
        return s
    }
}
