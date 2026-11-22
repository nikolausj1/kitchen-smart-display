import Foundation
import SceneKit
import CoreGraphics
import Metal
import simd

// AquariumGrade (overnight render pass, 2026-11-20): the tank photographed, not rendered. One small set of numbers
// per tank that the scene, the lights and the mood controller read:
//
// - the light balance: the overhead key against the underwater surround (a real tank light is a strong, definite
//   key; the surround only fills), how dark the key's shadows go, the key's colour (actinic needs a little white);
// - the water: the medium's in-scatter (haze) and extinction relative to the build values, so the back of the tank
//   falls away with distance instead of the whole picture going milky;
// - the camera: exposure, white point, bloom, and a colour grade as a 3D lookup table on the camera
//   (`SCNCamera.colorGrading`, applied in SceneKit's own HDR post pass, so it costs one texture lookup per pixel):
//   white balance, a black point, a filmic S-curve, vibrance, split toning.
//
// The grade is chosen per tank from the preset's mood and water (`AquariumGrade.for`); every other preset gets
// `standard`. Switch the lookup table off with `AQ_GRADE_LUT=0`, the whole grade with `AQ_GRADE=0` (A/B looks).
public struct AquariumGrade: Equatable {
    public var name: String
    // light balance (multipliers on the build and mood values)
    public var key: Float = 1
    public var keyTint = SIMD3<Float>(1, 1, 1)
    public var bar: Float = 1
    public var ambient: Float = 1
    /// Per-channel tint on the surround (multiplies the mood's tint; the tinted surround is a cached image).
    public var ambientTint = SIMD3<Float>(1, 1, 1)
    /// How much of the key a shadow takes away (SceneKit `shadowColor` alpha; 1 a full shadow).
    public var shadowAlpha: Float = 0.72
    /// The live rock's brightness under actinic light (the mood controller darkens it so the glow carries).
    public var rockUnderActinic: Float = 0.38
    // water (multipliers on the medium's base values, before the preset's water style)
    public var haze = SIMD3<Float>(1, 1, 1)
    public var sigma = SIMD3<Float>(1, 1, 1)
    // camera
    public var exposure: Float = 0
    public var whitePoint: Float = 2.4
    public var saturation: Float = 1
    /// SceneKit's camera contrast (0 none): the filmic S on top of its HDR tone curve.
    public var contrast: Float = 0
    public var bloom: Float = 0.18
    public var bloomThreshold: Float = 0.95
    // lookup table (display-referred, sRGB-encoded working space)
    /// White balance gains in linear light.
    public var gain = SIMD3<Float>(1, 1, 1)
    /// Encoded black point: values below it go to black (negative lifts the blacks).
    public var blackPoint: Float = 0
    /// Filmic S-curve strength (0 none, 1 a full smoothstep): contrast in the mids, soft toe and shoulder.
    public var curve: Float = 0
    /// Saturation boost weighted toward the less saturated colours.
    public var vibrance: Float = 0
    /// Additive tints in the shadows and the highlights (encoded units, small).
    public var shadowTint = SIMD3<Float>(0, 0, 0)
    public var highlightTint = SIMD3<Float>(0, 0, 0)
    /// Brightfish-2: the pale fish (`paleFishIDs`) under this tank's light: their bright albedo is scaled toward this
    /// (and their unlit sheen and fin self-light mostly dropped) so a strong key and a steep curve do not burn them to
    /// white. 0: off (the build look).
    public var paleFish: Float = 0
    // (silverdollar: tried on the silver dollar too; its generated skin keeps its shading under this key without it and
    // went a dull olive-grey with it, shots/silverdollar/crop-lineup-pale vs -nopale, so it stays off the list)
    // (silverdollar round 3: the archerfish too: its white flanks, linear albedo 0.72 at the 90th percentile and the palest
    // in the tank, read as lit from inside under this key; its skin surface has the same fs_bright hook)
    public static let paleFishIDs = ["angelfish", "ram", "archerfish"]
    /// Fishlook: the share of each colour of the tank's light a fish's skin returns (FishSkinLight `fs_fishLight`; the
    /// fish only, never the corals or the sand). Night Reef's grade warms the key and the surround so the rock and the
    /// corals read; on the fish that warm white made them daylight-coloured toys. Below 1 in blue it dims and blue-shifts
    /// them into the actinic night; their skin glow (fluorescence) stays, shaded with the body.
    public var fishLight = SIMD3<Float>(1, 1, 1)

    public init(name: String) { self.name = name }

    public static let neutral = AquariumGrade(name: "neutral")

    /// Clear planted tanks against a dark backdrop (Cardinal Stream and the rest): a stronger key with darker
    /// shadows, less surround, the back falling away a little more, a gentle filmic curve.
    public static var standard: AquariumGrade {
        var g = AquariumGrade(name: "standard")
        g.key = 1.15; g.bar = 1.0; g.ambient = 0.78
        g.shadowAlpha = 0.86
        g.sigma = SIMD3(1.35, 1.2, 1.15)
        g.haze = SIMD3(0.85, 0.85, 0.85)
        g.exposure = 0.05; g.whitePoint = 2.6; g.contrast = 0.12; g.saturation = 1.06
        g.bloom = 0.2; g.bloomThreshold = 1.0
        g.blackPoint = 0.018; g.curve = 0.28; g.vibrance = 0.12
        g.shadowTint = SIMD3(-0.004, 0.002, 0.006); g.highlightTint = SIMD3(0.006, 0.003, -0.004)
        return g
    }

    /// Bright Water (a frosted, backlit film and the "day after a water change" water): keep the bright water,
    /// lose the milk. Most of the milk was in-scatter laid over near and far alike; the backdrop is what makes the
    /// open water bright, so the haze comes down and the extinction carries the depth. A strong definite key with
    /// real shadows, less surround, a black point and an S-curve for the contrast of a photograph.
    public static var brightWater: AquariumGrade {
        var g = AquariumGrade(name: "brightWater")
        g.key = 1.35; g.bar = 0.9; g.ambient = 0.7
        g.shadowAlpha = 0.88
        g.haze = SIMD3(0.20, 0.21, 0.24)   // lead review: drop most of the fog, keep the depth tint (extinction)
        g.sigma = SIMD3(1.15, 1.05, 1.0)
        g.exposure = 0.0; g.whitePoint = 2.6; g.saturation = 1.1; g.contrast = 0.22
        g.bloom = 0.2; g.bloomThreshold = 1.0
        g.blackPoint = 0.04; g.curve = 0.38; g.vibrance = 0.16
        g.gain = SIMD3(1.02, 1.0, 0.97)
        g.shadowTint = SIMD3(-0.006, 0.0, 0.008); g.highlightTint = SIMD3(0.006, 0.004, -0.002)
        g.paleFish = 0.6   // brightfish-2: the angelfish and the rams washed out to grey-white under this key
        return g
    }

    /// Night Reef (actinic blue over white sand and live rock): stays a dark blue tank, but the rock reads (more
    /// surround, the rock less darkened), the key carries a little white as real reef LEDs do so the clownfish's
    /// orange survives, and the camera's white balance is warmed against the blue (a photographer's correction:
    /// the water stays blue, warm colours read).
    public static var nightReef: AquariumGrade {
        var g = AquariumGrade(name: "nightReef")
        // run 2: the clownfish were still navy under the rock overhangs (lit by the blue surround): more white in the
        // key and a violet, not blue, surround
        g.key = 1.3; g.keyTint = SIMD3(2.45, 1.6, 1.0)
        g.bar = 1.5; g.ambient = 1.8; g.ambientTint = SIMD3(1.75, 1.2, 0.85)
        g.shadowAlpha = 0.8
        g.rockUnderActinic = 0.78
        g.sigma = SIMD3(1.1, 1.1, 1.0)
        g.exposure = 0.3; g.whitePoint = 2.8; g.saturation = 1.08; g.contrast = 0.1
        g.bloom = 0.16; g.bloomThreshold = 1.15
        g.gain = SIMD3(1.22, 1.04, 0.88)
        g.blackPoint = 0.0; g.curve = 0.2; g.vibrance = 0.22
        g.shadowTint = SIMD3(0.0, 0.002, 0.01); g.highlightTint = SIMD3(0.008, 0.004, -0.006)
        g.fishLight = SIMD3(0.5, 0.62, 0.95)   // fishlook: the fish in the actinic night, not in the grade's warm key
        return g
    }

    /// The grade for a preset's mood and water (nil: the standard grade).
    public static func `for`(mood: AquariumMood?, water: AquariumWaterStyle?, background: AquariumBackground) -> AquariumGrade {
        if ProcessInfo.processInfo.environment["AQ_GRADE"] == "0" { return .neutral }
        if water?.name == AquariumWaterStyle.milky.name || background == .frosted { return .brightWater }
        if mood?.name == AquariumMood.actinic.name { return .nightReef }
        return .standard
    }

    // MARK: Lookup table

    @inline(__always) static func encode(_ x: Float) -> Float {
        let c = max(0, min(1, x))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
    @inline(__always) static func decode(_ s: Float) -> Float {
        let c = max(0, min(1, s))
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// The grade of one linear colour (0...1): white balance in linear, the rest in the encoded space.
    func grade(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let x = c * gain
        var s = SIMD3(Self.encode(x.x), Self.encode(x.y), Self.encode(x.z))
        s = simd_max(SIMD3(repeating: 0), (s - blackPoint) / (1 - blackPoint))
        s = simd_min(s, SIMD3(repeating: 1))
        let sm = s * s * (3 - 2 * s)
        s = simd_mix(s, sm, SIMD3(repeating: curve))
        let l = simd_dot(s, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        let sat = simd_reduce_max(s) - simd_reduce_min(s)
        s = l + (s - l) * (saturation * (1 + vibrance * (1 - sat)))
        s += shadowTint * (1 - l) * (1 - l) + highlightTint * l * l
        return SIMD3(Self.decode(s.x), Self.decode(s.y), Self.decode(s.z))
    }

    private static var lutCache: [String: CGImage] = [:]
    private static let lutLock = NSLock()

    /// The grade as SceneKit's colour-grading strip: `n` slices of n x n (red across, green down, one slice per
    /// blue step) in a horizontal row, n*n x n pixels, raw values (no colour management: input and output are in the
    /// same space). Cached per grade.
    public func lookupTable(n: Int = 48) -> CGImage? {
        let key = "\(name) \(n)"
        Self.lutLock.lock(); defer { Self.lutLock.unlock() }
        if let c = Self.lutCache[key] { return c }
        let W = n * n
        var px = [UInt8](repeating: 255, count: W * n * 4)
        let inv = 1 / Float(n - 1)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let o = grade(SIMD3(Float(r), Float(g), Float(b)) * inv)
            let i = (g * W + b * n + r) * 4
            px[i] = AQBitmap.byte(o.x); px[i + 1] = AQBitmap.byte(o.y); px[i + 2] = AQBitmap.byte(o.z)
        } } }
        // sRGB-tagged so nothing converts the bytes (a linear-tagged image was converted to sRGB on upload: run 1
        // came out lifted and banded); the values are linear
        let img = AQBitmap.image(width: W, height: n, rgba: px)
        if let img { Self.lutCache[key] = img }
        return img
    }
}

extension AquariumScene {
    /// Apply a grade: the camera's exposure, curve, bloom and lookup table, the medium's water, the key's shadow and
    /// the lights' balance. Call once after the build and BEFORE the mood controller is made (it reads the camera's
    /// exposure and the medium as its base and keeps multiplying the lights by `grade`).
    public func applyGrade(_ g: AquariumGrade) {
        grade = g
        medium.sigma *= g.sigma
        medium.haze *= g.haze
        // the materials built so far carry the old medium values; the mood controller (if any) pushes them again
        scene.rootNode.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where m.value(forKey: "aq_sigma") != nil {
                m.setValue(NSValue(scnVector3: SCNVector3(medium.sigma)), forKey: "aq_sigma")
                m.setValue(NSValue(scnVector3: SCNVector3(medium.haze)), forKey: "aq_haze")
            }
        }
        let shadow = AQColor.aq(0, 0, 0, Double(g.shadowAlpha))
        lighting.key.shadowColor = shadow
        lighting.keyClean.shadowColor = shadow
        let pale = ProcessInfo.processInfo.environment["AQ_PALE_FISH"].flatMap({ Float($0) }) ?? g.paleFish   // (AQ_PALE_FISH: look development)
        if pale > 0 {
            // (the cast is built by now: every pale fish's own material copies, and its school's batch)
            let ids = AquariumGrade.paleFishIDs.map { "fish.\($0)." }
            var paleSet: [String] = []
            scene.rootNode.enumerateHierarchy { n, _ in
                guard let name = n.name, ids.contains(where: { name.hasPrefix($0) }) else { return }
                for m in n.geometry?.materials ?? [] { m.setValue(NSNumber(value: pale), forKey: "fs_bright"); paleSet.append(name) }
            }
            // (a school drawn as one batch adds its batch node at its first update: set those copies now)
            for a in animals { if let s = a as? AquariumFishSchool, AquariumGrade.paleFishIDs.contains(s.species.id) { paleSet += s.setBatchMaterialValue(NSNumber(value: pale), forKey: "fs_bright").map { _ in "fish.\(s.species.id).batch" } } }
            if AQMotionLog.on { AQMotionLog.write(0, "grade", "pale fish materials \(paleSet.count): \(Set(paleSet).sorted())", .zero) }
        }
        if g.fishLight != SIMD3(1, 1, 1), ProcessInfo.processInfo.environment["AQ_FISH_LIGHT"] != "0" {
            // fishlook: every fish skin built so far (templates, each fish's own copies, the school batches)
            let v = NSValue(scnVector3: SCNVector3(g.fishLight))
            for m in FishSkinLight.templateMaterials(self) { m.setValue(v, forKey: "fs_fishLight") }
            scene.rootNode.enumerateHierarchy { n, _ in
                for m in n.geometry?.materials ?? [] where m.value(forKey: "fs_fishLight") != nil { m.setValue(v, forKey: "fs_fishLight") }
            }
            for a in animals { if let s = a as? AquariumFishSchool { for m in s.setBatchMaterialValue(v, forKey: "fs_fishLight") { _ = m } } }
        }
        lighting.key.intensity *= CGFloat(g.key)
        lighting.bar.intensity *= CGFloat(g.bar)
        scene.lightingEnvironment.intensity *= CGFloat(g.ambient)
        guard let cam = cameraNode.camera else { return }
        cam.exposureOffset += CGFloat(g.exposure)
        cam.whitePoint = CGFloat(g.whitePoint)
        cam.contrast = CGFloat(g.contrast)
        cam.saturation = 1   // with the lookup table the saturation lives there (vibrance, per tank)
        cam.bloomIntensity = baseQuality.bloom ? CGFloat(g.bloom) : 0
        cam.bloomThreshold = CGFloat(g.bloomThreshold)
        let env = ProcessInfo.processInfo.environment["AQ_GRADE_LUT"]
        let lutOn = (env == "1" || (baseQuality.colorGrade && env != "0")) && g != .neutral
        cam.colorGrading.contents = lutOn ? g.lookupTable() : nil
        if !lutOn { cam.saturation = CGFloat(g.saturation) }
    }

    /// Anisotropic filtering on every image texture in the tank (gravel, sand, wood, fish skins at grazing angles).
    /// Call after the whole stage is built (the fish and the crew are added after the scene).
    public func applyTextureFiltering(maxAnisotropy: Int) {
        guard maxAnisotropy > 1 else { return }
        var seen = Set<ObjectIdentifier>()
        scene.rootNode.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(m)).inserted {
                for p in [m.diffuse, m.normal, m.roughness, m.metalness, m.ambientOcclusion, m.specular, m.multiply, m.emission] {
                    guard let c = p.contents else { continue }
                    // images only: not the mirrors' and the caustics' Metal textures, not plain colours
                    if c is MTLTexture || c is AQColor || c is NSNumber { continue }
                    p.maxAnisotropy = CGFloat(maxAnisotropy)
                }
            }
        }
    }
}
