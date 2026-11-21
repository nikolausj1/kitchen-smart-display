import Foundation
import simd

// Overnight (brightfish, Justin: "angelfish + german blue ram pair + silver dollars"): the silver dollar (Metynnis
// argenteus), 11 cm (about 14 cm at the cast's scale), a loose shoal of five in Bright Water's middle water. A round, strongly flattened silver disc: the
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
        s.eyeScale = 1
        s.eyeBulge = 0.28
        var sc = s.scull ?? FishScullSpec()
        sc.dorsalFold = 0.3; sc.analFold = 0.26
        sc.finHeight = 0.13; sc.caudalReach = 0.15
        sc.rippleAmp = 0.008; sc.rippleHz = 1.1
        // generated mesh: the dorsal, anal, caudal and pelvics are real thin membranes, so clear fins with soft rims
        // from the fin texture's alpha (not the body's skin: they are translucent with fine rays, the anal's red front
        // shows through); the relief is the albedo's own high-passed scales, kept low (higher read as hammered foil)
        sc.meshFinSkin = false
        sc.meshFinOpacity = 0.58
        sc.meshNormalIntensity = 0.3
        // the pectoral: the packer maps it onto the dorsal's rayed membrane (its generated UVs sat on the flank and it drew
        // as a pale flake), a little denser than the others' near-clear 0.1 so the rays read
        sc.meshPecOpacity = 0.3
        sc.meshBuiltEyes = false            // (the eye measured on the mesh in fish.json places the built one)
        // a large eye: a bright silver iris round a big dark pupil (the plate's pupil is half the iris)
        sc.meshEyeLook = FishEyeLook(inner: SIMD3(0.8, 0.8, 0.76), outer: SIMD3(0.52, 0.52, 0.48),
                                     pupil: 0.25, iris: 0.5, rim: SIMD3(0.34, 0.34, 0.31))
        // the mirror: more reflection and a slightly stronger sky lobe than the discus (FishScullShader.silverSurface)
        // (silverdollar package: the sky lobe up from 0.3, where the generated flank read matte grey; still under the
        // angelfish's 0.9, and it is the reflection of the bright water above, the albedo is not lifted)
        sc.silverMirror = 0.9
        sc.silverMetal = 0.55
        sc.silverSheen = 0.55
        sc.pecAccelBL = 0.5
        sc.glideTau = 2.0
        sc.lateralTau = 0.22; sc.verticalTau = 0.55
        sc.yawAccel = 1.9
        sc.dartDrive = 2.8
        s.scull = sc
        return s
    }
}
