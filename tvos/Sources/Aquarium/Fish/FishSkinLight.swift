import Foundation
import SceneKit
import simd

// FishSkinLight (fishlook, 2026-11-21): the tank's light on a fish's skin, shared by every skin surface (the
// community skin, the silver sheen, the silver dollar's scale mirror).
//
// What made the skins read as plastic under the tank light (found from close crops at the TV preset):
// - the key is a directional light straight down: it lights the back and almost nothing of a vertical flank, so the
//   flank is lit by the image-based surround alone, and that surround is nearly as bright below (warm sand, 0.5) as
//   above (0.55): a fish came out evenly lit, back to belly, like a toy under a diffuser;
// - the moving caustics reach the fish only through the key's gobo, so only on the narrow top of the back: no light
//   rippled over a flank, which is the strongest "filmed under water" cue;
// - the TV level of almost every species ships no normal map, so nothing breaks up the smooth shading.
//
// This snippet (CPU: nothing; GPU: two taps of the caustic texture and a dozen ALU per skin fragment):
// 1. top light against the fill: the surround's share (ambient occlusion, which SceneKit's physically based model
//    applies to the image-based light only) falls from 1 on the back to `fs_topShade` on the belly, so the back is
//    bright and the belly shaded, as under a real tank light; the key's own shading is untouched;
// 2. caustics on the upper body: the live caustic texture, projected down the light's slant (so a vertical flank
//    gets a moving dapple, not streaks), the bright filaments only (fine detail above its own blur; never subtracted,
//    follow-up), weighted toward surfaces that face up, added as the light it is: albedo times the ripple.
// `-debug.aqFishCaustics 0` (or `AQ_FISH_CAUSTICS=0`) leaves part 2 out of the shader; `AQ_FISH_SKINLIGHT=0` both.
enum FishSkinLight {
    static var shadeOn: Bool { ProcessInfo.processInfo.environment["AQ_FISH_SKINLIGHT"] != "0" }
    static func causticsOn(_ scene: AquariumScene) -> Bool {
        guard shadeOn, scene.caustics != nil, scene.baseQuality.fishCaustics else { return false }
        return ProcessInfo.processInfo.environment["AQ_FISH_CAUSTICS"] != "0"
    }

    /// The skin surface with the tank's light added (or unchanged when off).
    static func inject(_ src: String, caustics: Bool) -> String {
        guard shadeOn else { return src }
        let args = "float fs_topShade;\nfloat3 fs_fishLight;\nfloat fs_glowShade;\n" + (caustics ? "texture2d<float> fs_caustic;\nfloat4 fs_causticRect;\nfloat fs_causticGain;\n" : "")
        var s = src.replacingOccurrences(of: "#pragma arguments\n", with: "#pragma arguments\n" + args)
        s += "\n" + body(caustics: caustics)
        return s
    }

    static func body(caustics: Bool) -> String {
        """
        {
            float3 slN = normalize(_surface.normal);
            float3 slNw = normalize((scn_frame.inverseViewTransform * float4(slN, 0.0)).xyz);
            float slUp = slNw.y;
            // top light against the fill from below (the surround's share only; a mirror, metal, keeps its reflection).
            // Round 3, countershading: pale, unsaturated skin (a silver flank, a white belly) keeps the full fill. Real fish
            // are dark above and pale below precisely so that a body lit from above reads flat and even; taking the fill off
            // a silver belly turned the silver dollars into grey balls. Pigment (the olive back, the bars, an orange loach)
            // is still shaded toward the belly.
            float3 slD = _surface.diffuse.rgb;
            float slMx = max(slD.r, max(slD.g, slD.b)), slMn = min(slD.r, min(slD.g, slD.b));
            float slPale = clamp((0.34 - (slMx - slMn) / max(slMx, 1e-3)) * 4.0, 0.0, 1.0) * smoothstep(0.22, 0.5, slMx);
            _surface.ambientOcclusion *= mix(fs_topShade, 1.0, max(max(smoothstep(-0.85, 0.6, slUp), _surface.metalness), slPale));
            // the tank's light on fish (AquariumGrade.fishLight: Night Reef's actinic night blue-shifts and dims what they
            // reflect; 1 elsewhere), and a skin glow (meshSkinGlow, the reef fishes' fluorescence) shaded with the body:
            // full on the back, `fs_glowShade` on the belly and in the fish's own shade
            _surface.diffuse.rgb *= fs_fishLight;
            _surface.emission.rgb *= mix(fs_glowShade, 1.0, smoothstep(-0.6, 0.7, slUp));
        """ + (caustics ? """

            float3 slWp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
            constexpr sampler slS(filter::linear, mip_filter::linear, address::repeat);
            // down the light's slant: a flank's height moves the lookup, so the dapple runs over it, not down it
            float2 slQ = (float2(slWp.x + 0.22 * slWp.y, slWp.z - 0.4 * slWp.y) - fs_causticRect.xy) / fs_causticRect.zw;
            float slC = fs_caustic.sample(slS, slQ, level(1.5)).r;
            float slM = fs_caustic.sample(slS, slQ, level(5.0)).r;
            // (round 3: the upper body only, and fainter (gain 0.45 to 0.3): the dapple knows no shadow, and on flanks and in
            // the cave it washed a clown loach out to plastic)
            float slTop = smoothstep(-0.1, 0.8, slUp);
            // (follow-up: light only ever added. The negative half of the ripple was subtracted as albedo-scaled emission,
            // independent of how lit the skin is: under Night Reef's dim light it took more than the light gave and left
            // dark olive blotches on the yellow tang; a caustic's dark cells are just the unconcentrated light)
            float slR = clamp(slC - slM, 0.0, 1.2);
            _surface.emission.rgb += _surface.diffuse.rgb * slR * slTop * fs_causticGain;
        """ : "") + "\n}\n"
    }

    /// Template skin materials per scene (the grade sets `fs_fishLight` on them, so school batches copied from them later
    /// carry it). Templates are cached for the scene's life, so this holds nothing they do not.
    private static var registry: [ObjectIdentifier: [SCNMaterial]] = [:]
    private static let lock = NSLock()
    static func templateMaterials(_ scene: AquariumScene) -> [SCNMaterial] { lock.lock(); defer { lock.unlock() }; return registry[ObjectIdentifier(scene)] ?? [] }

    /// Bind the values on a skin material built with `inject`.
    static func bind(_ m: SCNMaterial, scene: AquariumScene, caustics: Bool, topShade: Float = 0.45, gain: Float = 0.3) {
        guard shadeOn else { return }
        m.setValue(NSNumber(value: topShade), forKey: "fs_topShade")
        m.setValue(NSValue(scnVector3: SCNVector3(1, 1, 1)), forKey: "fs_fishLight")
        m.setValue(NSNumber(value: 1), forKey: "fs_glowShade")
        lock.lock(); registry[ObjectIdentifier(scene), default: []].append(m); lock.unlock()
        guard caustics, let c = scene.caustics else { return }
        m.setValue(SCNMaterialProperty(contents: c.causticTexture), forKey: "fs_caustic")
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(c.causticOrigin.x, c.causticOrigin.y, c.causticExtent.x, c.causticExtent.y))),
                   forKey: "fs_causticRect")
        m.setValue(NSNumber(value: gain), forKey: "fs_causticGain")
    }
}
