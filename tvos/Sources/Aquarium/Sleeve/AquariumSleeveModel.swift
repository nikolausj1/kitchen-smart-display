import Foundation
import SceneKit
import CoreGraphics
import CoreText
import Metal
import simd

/// Drawing helpers shared by the sleeve art and the hype sticker (CoreGraphics and CoreText only, so the
/// same code runs on tvOS and macOS).
enum AQDraw {
    static func context(_ w: Int, _ h: Int) -> CGContext? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGColor(colorSpace: cs, components: [r, g, b, a]) ?? CGColor(gray: 0, alpha: 1)
    }

    /// The first installed font of `names` (tvOS and macOS share most of these), else the system font.
    static func font(_ names: [String], _ size: CGFloat) -> CTFont {
        for n in names {
            let f = CTFontCreateWithName(n as CFString, size, nil)
            if (CTFontCopyPostScriptName(f) as String) == n { return f }
        }
        return CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    static func line(_ s: String, _ font: CTFont, _ color: CGColor, kern: CGFloat = 0) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTKernAttributeName as String): kern
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

    /// Draw a line centred on x with its baseline at y (CoreGraphics coordinates, y up).
    static func draw(_ l: CTLine, in ctx: CGContext, centerX x: CGFloat, baseline y: CGFloat) {
        ctx.textPosition = CGPoint(x: x - width(l) / 2, y: y)
        CTLineDraw(l, ctx)
    }

    /// Average colour of an image (sRGB, 0...1).
    static func average(_ img: CGImage?) -> SIMD3<Float> {
        guard let img, let ctx = context(8, 8) else { return SIMD3(0.5, 0.45, 0.4) }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let d = ctx.data else { return SIMD3(0.5, 0.45, 0.4) }
        let p = d.bindMemory(to: UInt8.self, capacity: 256)
        var s = SIMD3<Float>(repeating: 0)
        for i in 0..<64 { s += SIMD3(Float(p[i * 4]), Float(p[i * 4 + 1]), Float(p[i * 4 + 2])) / 255 }
        return s / 64
    }

    /// RGBA pixels of an image scaled to w x h (row 0 at the top).
    static func pixels(_ img: CGImage?, _ w: Int, _ h: Int) -> [UInt8] {
        guard let img, let ctx = context(w, h) else { return [UInt8](repeating: 128, count: w * h * 4) }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let d = ctx.data else { return [] }
        let bpr = ctx.bytesPerRow
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let p = d.bindMemory(to: UInt8.self, capacity: bpr * h)
        // CGBitmapContext memory is top row first
        for y in 0..<h { for x in 0..<(w * 4) { out[y * w * 4 + x] = p[y * bpr + x] } }
        return out
    }
}

/// One sleeve's look: the procedural art, the mesh and the materials. Deterministic from `seed`.
final class AquariumSleeveModel {
    static var ambientScale: Float = 1.0
    /// Round 3b: the print seen through the wet laminate (albedo gain), and how strongly the soft caustic
    /// dapple plays over it (it was a third, now about as strong as on the stones). AQ_SLEEVE_PRINT / AQ_SLEEVE_CAUS.
    static var printGain: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_PRINT"] ?? "") ?? 0.70
    static var causticGain: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_CAUS"] ?? "") ?? 0.55
    /// Albumlook (2026-11-22) launch switches, the `FishSkinLight` pattern: `-debug.aqSleeveLook 0` (env
    /// `AQ_SLEEVE_LOOK=0`) goes back to the old look (the album in its own near-white key, no soak creep, no bedded
    /// foot, the air copy lit by the water's lights); `-debug.aqSleeveCaustics 0` (env `AQ_SLEEVE_CAUSTICS=0`)
    /// drops the added caustic net (two texture taps per album fragment).
    static func flag(_ name: String, env: String) -> Bool {
        if ProcessInfo.processInfo.environment[env] == "0" { return false }
        let d = UserDefaults.standard
        if d.object(forKey: "debug.aq" + name) != nil { return d.integer(forKey: "debug.aq" + name) != 0 }
        return true
    }
    static let lookOn = flag("SleeveLook", env: "AQ_SLEEVE_LOOK")
    /// Round 5: the board is drawn 8 mm thick (the physics' 5.5 mm read as a sheet with no thickness from the couch); the
    /// extra lies inside the contacts' 1.1 cm pad off the hardscape (`AquariumSleeveDrop.rockPad`).
    static func drawnHalfThick(_ p: AquariumSleevePhysics) -> Float { lookOn ? max(p.thickness / 2, 0.4) : p.thickness / 2 }
    static let causticsOn = lookOn && flag("SleeveCaustics", env: "AQ_SLEEVE_CAUSTICS")
    /// The album's share of the tank's key (tuned in pictures: white art no brighter than the lit bed beside it).
    /// `AQ_SLEEVE_LIGHT`. The caustic net's gain, `AQ_SLEEVE_CAUSADD`. The room's light on the part in the air,
    /// `AQ_SLEEVE_AIRROOM` (1: the level the tank's other things in the air are lit by).
    static let lightGain: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_LIGHT"] ?? "") ?? 0.75
    static let causticAdd: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_CAUSADD"] ?? "") ?? 0.20
    static let airRoom: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_AIRROOM"] ?? "") ?? 1.0
    /// Round 2: the shoulder's ceiling as a share of the lit bed (`AQ_SLEEVE_CEIL`), and the tank's light thrown up
    /// at the part in the air (`AQ_SLEEVE_AIRUP`).
    static let ceilShare: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_CEIL"] ?? "") ?? 0.21
    static let airUpGain: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_AIRUP"] ?? "") ?? 0.6
    let node = SCNNode()
    let physics: AquariumSleevePhysics
    let seed: UInt32
    /// Gentle bend (cm out of plane) at local (x, y): a bow, a slight twist and one softened corner.
    let warp: (Float, Float) -> Float
    /// The warp the physics uses (albumlook: the build's, without the soaked bow that `warp` draws).
    let physicsWarp: (Float, Float) -> Float
    let frontMaterial = SCNMaterial()
    let backMaterial = SCNMaterial()
    let rimMaterial = SCNMaterial()
    let sticker: AquariumSleeveSticker?
    private(set) var cornerRadii: [Float] = []

    init(cover: CGImage?, title: String, artist: String, physics: AquariumSleevePhysics, seed: UInt32, scene: AquariumScene) {
        tankTop = scene.tank.height + 0.3
        airGeom = SIMD3(scene.tank.waterline, scene.tank.height + AquariumTank.fixtureLift + AquariumTank.fixtureThick / 2,
                        AquariumTank.fixtureCentreZ(scene.tank))
        self.physics = physics
        self.seed = seed
        var r = AquariumRandom(seed: UInt64(seed) &* 0x9E37_79B9 &+ 17)
        let a = physics.half
        // albumlook: a soaked board bows: its paper back takes up water and swells against the laminated front, so the
        // edges come forward a few millimetres (was +-0.16 cm either way, invisible at the TV preset)
        // (drawn only: the physics keeps the build's warp, `physicsWarp`, so the fall, the plan and the landing are
        // exactly what they were; the bow is a couple of millimetres against the support at most)
        let ub = r.unit(), vb = r.unit()
        let bowX0: Float = -0.16 + 0.32 * ub, bowY0: Float = -0.10 + 0.20 * vb
        let bowX = AquariumSleeveModel.lookOn ? 0.30 + 0.25 * ub : bowX0
        let bowY = AquariumSleeveModel.lookOn ? 0.10 + 0.15 * vb : bowY0
        let twist = r.range(-0.10, 0.10)
        let dog = Int(r.unit() * 4) % 4
        let dogAmt = r.range(0.10, 0.28), dogSize = r.range(2.5, 5.0)
        physicsWarp = { x, y in
            let u = x / a, v = y / a
            var w = bowX0 * (u * u - 0.33) + bowY0 * (v * v - 0.33) + twist * u * v
            let cx: Float = (dog == 1 || dog == 2) ? a : -a, cy: Float = dog >= 2 ? a : -a
            let d = max(0, dogSize - (abs(x - cx) + abs(y - cy)) * 0.7)
            w += dogAmt * pow(d / dogSize, 2)
            return w
        }
        warp = { x, y in
            let u = x / a, v = y / a
            var w = bowX * (u * u - 0.33) + bowY * (v * v - 0.33) + twist * u * v
            let cx: Float = (dog == 1 || dog == 2) ? a : -a, cy: Float = dog >= 2 ? a : -a
            let d = max(0, dogSize - (abs(x - cx) + abs(y - cy)) * 0.7)
            w += dogAmt * pow(d / dogSize, 2)
            return w
        }
        cornerRadii = (0..<4).map { _ in r.range(0.25, 0.75) }
        node.name = "sleeve"

        let accent = AQDraw.average(cover)
        if cover != nil { scene.coverColour = SIMD3(pow(accent.x, 2.2), pow(accent.y, 2.2), pow(accent.z, 2.2)) }   // softbody: read-only publish for the octopus's camouflage
        let style = AquariumSleeveSticker.Style.choose(hash: AquariumSleeveSticker.hash(title + "|" + artist))
        sticker = AquariumSleeveSticker(style: style, title: title, artist: artist, seed: seed, half: a, halfThick: AquariumSleeveModel.drawnHalfThick(physics), warp: warp, scene: scene)

        let front = AquariumSleeveArt.front(cover: cover, seed: seed)
        let back = AquariumSleeveArt.back(title: title, artist: artist, accent: accent, seed: seed)
        let (rim, ranges) = (AquariumSleeveArt.rim(cover: cover, accent: accent, seed: seed), ())
        _ = ranges
        let coatF = AquariumSleeveArt.coat(seed: seed, front: true)
        let coatB = AquariumSleeveArt.coat(seed: seed &+ 99, front: false)
        let wrinklesF = AquariumSleeveArt.wrapNormal(seed: seed, record: true)
        let wrinklesB = AquariumSleeveArt.wrapNormal(seed: seed &+ 7, record: true)
        let card = AquariumSleeveArt.cardNormal(seed: seed)

        // (Metal textures, not images: see AQSleeveTexture; each image is uploaded once and shared by the
        // properties that read it)
        let cardT = AQSleeveTexture.contents(card, .normal)
        func setup(_ m: SCNMaterial, diffuse diffuseImage: CGImage?, coat coatImage: CGImage?, wrinkles wrinklesImage: CGImage?, paperRoughness: Float) {
            let diffuse = AQSleeveTexture.contents(diffuseImage)
            let coat = AQSleeveTexture.contents(coatImage, .mask)
            let wrinkles = AQSleeveTexture.contents(wrinklesImage, .normal)
            let card = cardT
            m.lightingModel = .physicallyBased
            m.diffuse.contents = diffuse
            m.diffuse.mipFilter = .linear
            m.diffuse.maxAnisotropy = 8
            m.roughness.contents = NSNumber(value: paperRoughness)
            m.metalness.contents = NSNumber(value: 0)
            m.normal.contents = card
            m.normal.intensity = 0.5
            m.normal.wrapS = .repeat; m.normal.wrapT = .repeat
            // the shrink wrap: a clear, glossy film with its own crinkled normal
            m.clearCoat.contents = coat
            m.clearCoat.textureComponents = .red
            m.clearCoatRoughness.contents = coat
            m.clearCoatRoughness.textureComponents = .green
            m.clearCoatNormal.contents = wrinkles
            m.clearCoatNormal.intensity = 0.3   // (round 3b: 0.55 drew the record's ring as a bright hoop at grazing angles)
            scene.medium.apply(to: m, extra: [.surface: AQSleeveShaders.sleeveSurface])
            m.setValue(SCNMaterialProperty(contents: (coat ?? AquariumSleeveArt.black1x1()) as Any), forKey: "sl_coat")
            m.setValue(NSNumber(value: 0), forKey: "sl_silt")
            m.setValue(NSNumber(value: 0.07), forKey: "sl_pocketGain")   // round 3b: the record ring under the wrap read as a big silver hoop
            m.setValue(NSNumber(value: 0), forKey: "sl_clip")
            m.setValue(NSNumber(value: 1e4), forKey: "sl_ceiling")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "sl_waterline")
            m.setValue(NSNumber(value: 0), forKey: "sl_siltBottom")
            m.setValue(NSNumber(value: 0), forKey: "sl_wet")
            m.setValue(NSNumber(value: 0.07), forKey: "sl_wetGain")
            m.setValue(NSNumber(value: 0), forKey: "sl_dull")
            m.setValue(NSNumber(value: -100), forKey: "sl_bedY")
            m.setValue(NSNumber(value: AquariumSleeveModel.printGain), forKey: "sl_printGain")
            m.setValue(NSNumber(value: AquariumSleeveModel.causticGain), forKey: "sl_causGain")
            AquariumSleeveModel.setCaustic(on: m, scene: scene)
            AquariumSleeveModel.setLookDefaults(on: m, soak: 1, side: physics.side)
        }
        // The board is fully rough: with the key straight overhead and the face turned to the camera, a
        // glossier base laid a broad grey sheen over the whole print (a dark cover read as grey). The
        // film's gloss is the clear coat's job.
        setup(frontMaterial, diffuse: front, coat: coatF, wrinkles: wrinklesF, paperRoughness: 1.0)
        setup(backMaterial, diffuse: back, coat: coatB, wrinkles: wrinklesB, paperRoughness: 1.0)
        setup(rimMaterial, diffuse: rim, coat: nil, wrinkles: nil, paperRoughness: 0.7)
        rimMaterial.clearCoat.contents = NSNumber(value: 0.25)
        rimMaterial.clearCoatRoughness.contents = NSNumber(value: 0.25)
        rimMaterial.setValue(NSNumber(value: 0), forKey: "sl_pocketGain")
        rimMaterial.setValue(NSNumber(value: 0.30), forKey: "sl_wetGain")
        backMaterial.setValue(NSNumber(value: 0.16), forKey: "sl_wetGain")
        rimMaterial.setValue(SCNMaterialProperty(contents: AquariumSleeveArt.black1x1() as Any), forKey: "sl_coat")
        rimMaterial.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, physics.side)), forKey: "sl_look")

        // Round 3b: the environment light (the underwater env map at 2.4) lit the steep printed face as much as
        // the key lights the sand, so the cover glowed against the dark rocks beside it. A board standing in the
        // water sees the bright surface over a small solid angle only: its indirect light is scaled down (the
        // occlusion of the ambient), as a rock face's is by its own crevices.
        let ao = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_AO"] ?? "") ?? AquariumSleeveModel.ambientScale
        for m in [frontMaterial, backMaterial, rimMaterial] { m.ambientOcclusion.contents = NSNumber(value: ao) }
        let exp = ProcessInfo.processInfo.environment["AQ_SLEEVE_EXP"] ?? ""
        if exp.contains("nocoat") { for m in [frontMaterial, backMaterial, rimMaterial] { m.clearCoat.contents = NSNumber(value: 0) } }
        if exp.contains("nopocket") { for m in [frontMaterial, backMaterial] { m.setValue(NSNumber(value: 0), forKey: "sl_pocketGain") } }
        if exp.contains("rough1") { for m in [frontMaterial, backMaterial, rimMaterial] { m.roughness.contents = NSNumber(value: 1.0) } }
        if exp.contains("noshadow") { node.castsShadow = false }
        if exp.contains("blinn") { for m in [frontMaterial, backMaterial] { m.lightingModel = .blinn; m.specular.contents = AQColor.aq(0.03, 0.03, 0.03); m.shininess = 40 } }
        if exp.contains("lambert") { for m in [frontMaterial, backMaterial] { m.lightingModel = .lambert } }
        let geo = buildMesh()
        geo.materials = [frontMaterial, backMaterial, rimMaterial]
        let body = SCNNode(geometry: geo)
        body.name = "sleeve.body"
        node.addChildNode(body)
        if let s = sticker { node.addChildNode(s.node) }
    }

    /// The part of the sleeve still above the water is seen through air: no depth squash, no haze, no
    /// caustic. While it crosses the surface the sleeve is drawn twice: this node in `waterRoot` clipped
    /// to below the waterline, and a copy in `airRoot` (true depth) clipped to above it.
    private(set) var airCopy: SCNNode?
    /// The tank's top rim (true cm). (QA D12 hid the air copy above it; since the album fixture work it is drawn whole.)
    private let tankTop: Float

    func makeAirCopy() -> SCNNode {
        if let a = airCopy { return a }
        let c = node.clone()
        c.name = "sleeve.air"
        var airMats: [SCNMaterial] = []
        c.enumerateHierarchy { n, _ in
            guard let g = n.geometry?.copy() as? SCNGeometry else { return }
            g.materials = g.materials.map { m0 in
                let m = m0.copy() as! SCNMaterial
                var mods = m.shaderModifiers ?? [:]
                // no water medium; albumlook: lit as a thing in the air (AQSleeveShaders.sleeveAirFragment)
                mods[.fragment] = AquariumSleeveModel.lookOn ? AQSleeveShaders.sleeveAirFragment : nil
                m.shaderModifiers = mods
                if mods[.surface] != nil {
                    m.setValue(NSNumber(value: -1), forKey: "sl_clip")
                    // album fixture (overnight): no ceiling at the rim any more. The album crosses the rim's height
                    // in the open strip in front of the set-back light (`AquariumTank.Fixture`), so it is drawn whole,
                    // at its true depth, in front of the bar; the old cut at the rim read as the album going into it
                    m.setValue(NSNumber(value: 1e4), forKey: "sl_ceiling")
                    m.setValue(NSNumber(value: 0), forKey: "sl_causMode")
                    // (albumlook: no tank light, no fall toward the bed, no grains: it is in the air)
                    var look = (m.value(forKey: "sl_look") as? NSValue)?.scnVector4Value ?? SCNVector4(0, 0, 0, physics.side)
                    look.y = 0; look.z = 1
                    m.setValue(NSValue(scnVector4: look), forKey: "sl_look")
                    m.setValue(NSNumber(value: -100), forKey: "sl_bedY")
                }
                if AquariumSleeveModel.lookOn {
                    m.setValue(NSNumber(value: AquariumSleeveModel.airRoom), forKey: "sl_airRoom")
                    airMats.append(m)
                }
                return m
            }
            n.geometry = g
        }
        airMaterials = airMats
        airCopy = c
        pushAir()
        return c
    }

    // MARK: albumlook: the tank's light on the album

    private(set) var airMaterials: [SCNMaterial] = []
    private var wetNow: Float = 0
    private var fixLight = SIMD4<Float>(1, 0.98, 0.95, 0)
    private var airGeom = SIMD3<Float>(0, 0, 0)   // waterline, the bar's height, the bar's z
    private var lightShown = SIMD3<Float>(-1, -1, -1), causShown: Float = -1, fixShown = SIMD4<Float>(-1, -1, -1, -1), wetAirShown: Float = -1
    private var bedTint = SIMD3<Float>(0.46, 0.42, 0.36), bedShownTint = SIMD3<Float>(-1, -1, -1)
    private var ceilShown: Float = -1, airUp = SIMD3<Float>(0, 0, 0), airUpShown = SIMD3<Float>(-1, -1, -1)

    /// The new uniforms' starting values on one of the album's materials (also the sticker's).
    static func setLookDefaults(on m: SCNMaterial, soak: Float, side: Float) {
        m.setValue(NSValue(scnVector3: SCNVector3(1, 1, 1)), forKey: "sl_light")
        m.setValue(NSValue(scnVector4: SCNVector4(lookOn ? soak : 0, 0, 0, side)), forKey: "sl_look")
        m.setValue(NSValue(scnVector4: SCNVector4(0.46, 0.42, 0.36, lookOn ? 1 : 0)), forKey: "sl_bed")
        m.setValue(NSNumber(value: 0), forKey: "sl_ceil")
    }

    private var lookMaterials: [SCNMaterial] { [frontMaterial, backMaterial, rimMaterial] + (sticker.map { [$0.material] } ?? []) }

    /// Each update (cheap: a few colour reads; materials only when a value moves): the tank's key on the album
    /// relative to the album's own gobo-free key (`AquariumLighting.keyClean`, near white and floored so the cover
    /// read at night: it lit the board brighter and whiter than anything round it, warm white in Night Reef's blue),
    /// the key's level for the caustic net, the fixture's light for the part in the air, the bed's colour.
    func followLight(_ scene: AquariumScene, bed: SIMD3<Float>) {
        guard AquariumSleeveModel.lookOn else { return }
        let lit = scene.lighting
        func rgb(_ c: Any?) -> SIMD3<Float> {
            var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
            #if os(macOS)
            (c as? AQColor)?.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            #else
            _ = (c as? AQColor)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            #endif
            return SIMD3(Float(r), Float(g), Float(b))
        }
        let k = rgb(lit.key.color) * Float(lit.key.intensity)
        let kc = rgb(lit.keyClean.color) * Float(max(1, lit.keyClean.intensity))
        var ratio = simd_clamp(k / simd_max(kc, SIMD3(repeating: 1e-3)), SIMD3(repeating: 0.02), SIMD3(repeating: 2.5)) * AquariumSleeveModel.lightGain
        // (the cover must stay recognisable from the couch: never below a fifth of its own key in brightness)
        let lum = simd_dot(ratio, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        if lum < 0.2 { ratio *= 0.2 / max(1e-3, lum) }
        // round 2: the shoulder's ceiling, from the tank's lit bed (its colour's brightness times the light on it): a
        // steep board gets a fraction of what flat sand gets, so white card must sit below the lit bed
        let bedLum = simd_dot(bed, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        let rl = simd_dot(ratio, SIMD3<Float>(0.2126, 0.7152, 0.0722))
        let ceil = AquariumSleeveModel.ceilShare * bedLum * rl
        let board = [frontMaterial, backMaterial, rimMaterial]
        if simd_reduce_max(simd_abs(ratio - lightShown)) > 0.004 || abs(ceil - ceilShown) > 0.002 {
            lightShown = ratio; ceilShown = ceil
            let v = NSValue(scnVector3: SCNVector3(ratio))
            for m in board { m.setValue(v, forKey: "sl_light"); m.setValue(NSNumber(value: ceil), forKey: "sl_ceil") }
            // round 3 (lead review: the sticker went a dark purple blot with unreadable text): through the shoulder its
            // white type and its red ground both came out at the ceiling, the same brightness. The sticker takes no
            // shoulder, only a plain gain that puts its white type at 2.4 times the board's ceiling: its own contrast
            // (white type about five times its red) is kept, its brightness follows the board's
            // (round 5: a plain gain dimmed it in the shade too, where the board passes unchanged: black mid-drop with the
            // face turned from the light. It takes the board's light and a shoulder of its own, 2.4 times higher: in the
            // shade it is as the board is, in full light its white type rolls off well above the board's whites)
            if let st = sticker {
                st.material.setValue(v, forKey: "sl_light")
                st.material.setValue(NSNumber(value: 2.4 * ceil), forKey: "sl_ceil")
            }
        }
        let caus = AquariumSleeveModel.causticsOn ? AquariumSleeveModel.causticAdd * min(1.5, Float(lit.key.intensity) / 1500) : 0
        if abs(caus - causShown) > 0.004 {
            causShown = caus
            for (i, m) in lookMaterials.enumerated() {
                let soak: Float = i < 2 ? 1 : 0
                m.setValue(NSValue(scnVector4: SCNVector4(soak, caus, 0, physics.side)), forKey: "sl_look")
            }
        }
        // round 2: the tank's light thrown up off the surface and the bed at the part in the air: the key's colour and
        // level (so it follows the tank), and less in a dim tank than in proportion: the light thrown up is the bed's and
        // the surface's, lit by the key (Night Reef's air part about half Bright Water's share of the part under water)
        let keyLevel = Float(lit.key.intensity) / 1500
        let dimTank = min(1, max(0.12, keyLevel / 1.2))
        airUp = rgb(lit.key.color) * keyLevel * AquariumSleeveModel.lightGain * AquariumSleeveModel.airUpGain * dimTank * dimTank * dimTank
        if simd_reduce_max(simd_abs(bed - bedShownTint)) > 0.004 {
            bedShownTint = bed
            let v = NSValue(scnVector4: SCNVector4(bed.x, bed.y, bed.z, 1))
            for m in lookMaterials { m.setValue(v, forKey: "sl_bed") }
        }
        // the fixture's light, as AquariumScene.pushFixtureLight hands it to the tank's things in the air
        let bc = rgb(lit.bar.color), lv = Float(lit.bar.intensity / 900)
        let mx = max(bc.x, max(bc.y, bc.z), 1e-3)
        let blue = max(0, min(1, (bc.z - max(bc.x, bc.y)) / mx * 1.5))
        fixLight = SIMD4(bc * lv, blue)
        pushAir()
    }

    private func pushAir() {
        guard !airMaterials.isEmpty else { return }
        let w: Float = wetNow > 0.001 ? 1 : 0
        if simd_reduce_max(simd_abs(fixLight - fixShown)) > 0.004 || w != wetAirShown || simd_reduce_max(simd_abs(airUp - airUpShown)) > 0.004 {
            fixShown = fixLight; wetAirShown = w; airUpShown = airUp
            let uv = NSValue(scnVector3: SCNVector3(airUp))
            for m in airMaterials { m.setValue(uv, forKey: "sl_airUp") }
            let fv = NSValue(scnVector4: SCNVector4(fixLight))
            let pv = NSValue(scnVector4: SCNVector4(airGeom.x, airGeom.y, airGeom.z, w))
            for m in airMaterials {
                m.setValue(fv, forKey: "aq_fixLight")
                m.setValue(pv, forKey: "sl_airP")
                m.setValue(NSNumber(value: wetNow), forKey: "sl_wet")
            }
        }
    }

    /// Clip the in-water node at the waterline (while it crosses) or not.
    func setWaterClip(_ on: Bool) {
        let v = NSNumber(value: on ? 1 : 0)
        node.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where m.shaderModifiers?[.surface] != nil { m.setValue(v, forKey: "sl_clip") }
        }
    }

    /// Hook the caustic refocusing in the sleeve surface modifier (see AQSleeveShaders.sleeveSurface).
    static func setCaustic(on m: SCNMaterial, scene: AquariumScene) {
        let exp = ProcessInfo.processInfo.environment["AQ_SLEEVE_EXP"] ?? ""
        if let c = scene.caustics, scene.lighting.key.gobo?.contents != nil {
            m.setValue(SCNMaterialProperty(contents: c.causticTexture), forKey: "sl_caus")
            m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(c.causticOrigin.x, c.causticOrigin.y, c.causticExtent.x, c.causticExtent.y))), forKey: "sl_causRect")
            // 3: the sleeves are lit by the gobo-free key and get a soft dapple from the shader (see AquariumLighting)
            m.setValue(NSNumber(value: exp.contains("divideonly") ? 2 : (exp.contains("hardcaustic") ? 0 : 3)), forKey: "sl_causMode")
        } else {
            m.setValue(SCNMaterialProperty(contents: AquariumSleeveArt.black1x1() as Any), forKey: "sl_caus")
            m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 1, 1)), forKey: "sl_causRect")
            m.setValue(NSNumber(value: 0), forKey: "sl_causMode")
        }
    }

    /// How soaked the board is (0 dry ... 1 after a minute or two under): darkens the edge most.
    func setWet(_ amount: Float) {
        for m in [frontMaterial, backMaterial, rimMaterial] { m.setValue(NSNumber(value: amount), forKey: "sl_wet") }
        sticker?.setWet(amount)
        // (albumlook: the copy in the air follows: dry going in, soaked and running with water coming out)
        wetNow = amount
        wetAirShown = -1
        pushAir()
    }

    /// The bed height under the sleeve (true cm): its foot darkens toward it (contact shade, less skylight).
    private var bedShown: Float = -1000
    func setBed(_ y: Float) {
        guard abs(y - bedShown) > 0.2 else { return }
        bedShown = y
        for m in [frontMaterial, backMaterial, rimMaterial] { m.setValue(NSNumber(value: y), forKey: "sl_bedY") }
        sticker?.material.setValue(NSNumber(value: y), forKey: "sl_bedY")
    }

    /// Retired (round 3): the print dulled to soaked card, sand creeping in from the edges with the silt.
    func setDull(_ amount: Float) {
        for m in [frontMaterial, backMaterial, rimMaterial] { m.setValue(NSNumber(value: amount), forKey: "sl_dull") }
        sticker?.setDull(amount)
    }

    /// Silt film over the faces (0 clean ... 1 buried); `bottomWeighted` concentrates it on the lower edge
    /// (a leaning sleeve collects dust only there).
    func setSilt(_ amount: Float, bottomWeighted: Bool) {
        for m in [frontMaterial, backMaterial] {
            m.setValue(NSNumber(value: amount), forKey: "sl_silt")
            m.setValue(NSNumber(value: bottomWeighted ? 1 : 0), forKey: "sl_siltBottom")
        }
        sticker?.setSilt(amount, bottomWeighted: bottomWeighted)
    }

    // MARK: mesh

    /// Front and back as warped grids inside a rounded square, joined by a fully rounded rim (radius = half
    /// the thickness). Corners are rounded by slightly different, worn radii.
    private func buildMesh() -> SCNGeometry {
        let p = physics
        let hh = AquariumSleeveModel.drawnHalfThick(p)
        let half = p.half
        let a = half - hh            // where the flat face ends and the rounded rim begins
        let N = 56
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), nrm = [SIMD3<Float>]()
        var elements: [[UInt32]] = []
        let rc = cornerRadii.map { max(0.05, $0 - hh) }
        func cornerIndex(_ x: Float, _ y: Float) -> Int { y < 0 ? (x < 0 ? 0 : 1) : (x > 0 ? 2 : 3) }
        func clampCorner(_ x: Float, _ y: Float) -> SIMD2<Float> {
            let ci = cornerIndex(x, y)
            let r = rc[ci]
            let cx = (x < 0 ? -1 : 1) * (a - r), cy = (y < 0 ? -1 : 1) * (a - r)
            if abs(x) > a - r && abs(y) > a - r {
                let d = SIMD2<Float>(x - cx, y - cy)
                let l = simd_length(d)
                if l > r { return SIMD2(cx, cy) + d / l * r }
            }
            return SIMD2(x, y)
        }
        for face in 0..<2 {
            let base = UInt32(pos.count)
            let sz: Float = face == 0 ? 1 : -1
            var fpos = [SIMD3<Float>]()
            for j in 0...N { for i in 0...N {
                let x0 = -a + 2 * a * Float(i) / Float(N), y0 = -a + 2 * a * Float(j) / Float(N)
                let c = clampCorner(x0, y0)
                fpos.append(SIMD3(c.x, c.y, warp(c.x, c.y) + sz * hh))
                let u = (c.x + half) / p.side, v = 1 - (c.y + half) / p.side
                uv.append(face == 0 ? SIMD2(u, v) : SIMD2(1 - u, v))
            } }
            var idx = [UInt32]()
            for j in 0..<N { for i in 0..<N {
                let a0 = UInt32(j * (N + 1) + i), b0 = a0 + 1, c0 = a0 + UInt32(N + 1), d0 = c0 + 1
                if face == 0 { idx += [a0, b0, c0, b0, d0, c0] } else { idx += [a0, c0, b0, b0, c0, d0] }
            } }
            let fn = AQGeometry.normals(fpos, idx)
            pos += fpos; nrm += fn
            elements.append(idx.map { $0 + base })
        }
        // rim: outline of the rounded square at inset a, counter-clockwise seen from the front
        var outline: [(SIMD2<Float>, SIMD2<Float>)] = []   // point, outward normal
        let M = 44, K = 7
        let corners: [(SIMD2<Float>, Float)] = [(SIMD2(1, -1), -Float.pi / 2), (SIMD2(1, 1), 0), (SIMD2(-1, 1), Float.pi / 2), (SIMD2(-1, -1), Float.pi)]
        let cIdx = [1, 2, 3, 0]   // corner radius index for BR, TR, TL, BL
        let edgeDirs: [SIMD2<Float>] = [SIMD2(1, 0), SIMD2(0, 1), SIMD2(-1, 0), SIMD2(0, -1)]
        let edgeNormals: [SIMD2<Float>] = [SIMD2(0, -1), SIMD2(1, 0), SIMD2(0, 1), SIMD2(-1, 0)]
        // start at the BL corner end of the bottom edge
        for e in 0..<4 {
            let prevCorner = (e + 3) % 4
            let r0 = rc[cIdx[prevCorner]], r1 = rc[cIdx[e]]
            let start = corners[prevCorner].0 * (a - r0) + edgeNormals[e] * r0
            let end = corners[e].0 * (a - r1) + edgeNormals[e] * r1
            for k in 0..<M {
                let t = Float(k) / Float(M)
                outline.append((start + (end - start) * t, edgeNormals[e]))
            }
            // corner arc
            let cc = corners[e].0 * (a - r1)
            let a0 = corners[e].1
            for k in 0..<K {
                let ang = a0 + Float.pi / 2 * Float(k) / Float(K)
                let n = SIMD2<Float>(cos(ang), sin(ang))
                outline.append((cc + n * r1, n))
            }
            _ = edgeDirs
        }
        var cum: [Float] = [0]
        for i in 1...outline.count { cum.append(cum[i - 1] + simd_length(outline[i % outline.count].0 - outline[i - 1].0)) }
        let total = cum.last!
        let P = 8
        let rimBase = UInt32(pos.count)
        for i in 0...outline.count {
            let (pt, o) = outline[i % outline.count]
            let w = warp(pt.x, pt.y)
            for k in 0...P {
                let phi = Float.pi * Float(k) / Float(P)
                let off = o * hh * sin(phi)
                pos.append(SIMD3(pt.x + off.x, pt.y + off.y, w + hh * cos(phi)))
                nrm.append(simd_normalize(SIMD3(o.x * sin(phi), o.y * sin(phi), cos(phi))))
                uv.append(SIMD2(cum[i] / total, Float(k) / Float(P)))
            }
        }
        var ridx = [UInt32]()
        for i in 0..<outline.count { for k in 0..<P {
            let a0 = rimBase + UInt32(i * (P + 1) + k), b0 = a0 + 1, c0 = a0 + UInt32(P + 1), d0 = c0 + 1
            ridx += [a0, c0, b0, b0, c0, d0]
        } }
        elements.append(ridx)
        let geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)],
                              elements: elements.map { AQGeometry.element($0) })
        return geo
    }
}

/// A sleeve's images go to SceneKit as Metal textures this library owns, never as `CGImage`s.
///
/// SceneKit keeps a `CGImage` it was given as material contents alive after the material and its node are
/// gone (seen in `leaks`: every dead sleeve's front, back, rim, coat, normal and sticker images stayed, with
/// nothing pointing at them, 11 to 18 MB for a sticker alone; about 30 MB a song, 450 MB an hour). A Metal
/// texture set as contents is only retained by the material, so it goes when the buried sleeve lets go of its
/// model. It also means one copy of each image, not a CPU copy beside the GPU one.
/// `AQ_SLEEVE_CGIMAGE=1` goes back to images (to compare: the two render the same picture to within 6/255).
enum AQSleeveTexture {
    /// How SceneKit read the image this texture replaces.
    enum Kind {
        /// Printed colour (sRGB bytes).
        case color
        /// Masks read by channel (the coat's strength, roughness and pocket): the bytes as they are.
        case mask
        /// A normal map from `AQBitmap.dataImage`. SceneKit colour-matches that linear-tagged image into sRGB
        /// bytes even in a normal slot, and the sleeve's look (the film's broad sheen, the faint paper tooth)
        /// was tuned on the result, so the same curve is applied here to keep the picture identical.
        case normal
    }

    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    static let queue: MTLCommandQueue? = device?.makeCommandQueue()
    static let enabled = ProcessInfo.processInfo.environment["AQ_SLEEVE_CGIMAGE"] == nil
    private static let srgbEncode: [UInt8] = (0..<256).map { i in
        let v = Float(i) / 255
        return UInt8((v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255 + 0.5)
    }

    /// `image` (RGBA8 from `AQBitmap`) as material contents: a mipmapped texture holding what SceneKit would
    /// have uploaded. Falls back to the image itself when there is no device or the layout is unexpected.
    static func contents(_ image: CGImage?, _ kind: Kind = .color) -> Any? {
        guard let image else { return nil }
        guard enabled, let device, let queue, image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              let bytes = image.dataProvider?.data, CFDataGetLength(bytes) >= image.bytesPerRow * image.height,
              let base = CFDataGetBytePtr(bytes) else { return image }
        let w = image.width, h = image.height, row = image.bytesPerRow
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: kind == .color ? .rgba8Unorm_srgb : .rgba8Unorm,
                                                         width: w, height: h, mipmapped: w > 1 || h > 1)
        d.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: d) else { return image }
        let region = MTLRegionMake2D(0, 0, w, h)
        if kind == .normal {
            var px = [UInt8](repeating: 0, count: row * h)
            let lut = srgbEncode
            for i in 0..<px.count { px[i] = (i & 3) == 3 ? base[i] : lut[Int(base[i])] }
            tex.replace(region: region, mipmapLevel: 0, withBytes: px, bytesPerRow: row)
        } else {
            tex.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: row)
        }
        if tex.mipmapLevelCount > 1, let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
        return tex
    }

    /// One black pixel, shared by every sleeve (it used to be a new image per material).
    static let black: Any? = contents(AQBitmap.image(width: 1, height: 1, rgba: [0, 0, 0, 255]), .mask)
}

/// Procedural textures for the sleeve.
enum AquariumSleeveArt {
    static let size = 1024

    static func black1x1() -> Any? { AQSleeveTexture.black }

    /// The cover as printed on board: the art, a faint paper tooth, and wear (whitened card where the
    /// print has rubbed through along the edges and at the corners). No art (radio): a plain kraft sleeve.
    static func front(cover: CGImage?, seed: UInt32) -> CGImage? {
        let N = size
        var px: [UInt8]
        if cover != nil {
            px = AQDraw.pixels(cover, N, N)
        } else {
            px = [UInt8](repeating: 255, count: N * N * 4)
            for y in 0..<N { for x in 0..<N {
                let f = AQNoise.fbm(Float(x) / 3, Float(y) / 40, octaves: 3, seed: seed &+ 3)
                let k = 0.88 + (f - 0.5) * 0.25
                let o = (y * N + x) * 4
                px[o] = AQBitmap.byte(0.60 * k); px[o + 1] = AQBitmap.byte(0.46 * k); px[o + 2] = AQBitmap.byte(0.31 * k)
            } }
        }
        let cm: Float = 31.4 / Float(N)   // cm per pixel
        for y in 0..<N { for x in 0..<N {
            let o = (y * N + x) * 4
            let ex = min(Float(x), Float(N - 1 - x)) * cm, ey = min(Float(y), Float(N - 1 - y)) * cm
            let e = min(ex, ey)
            let corner = max(0, 1.2 - (ex + ey)) / 1.2
            let n = AQNoise.fbm(Float(x) * 0.35, Float(y) * 0.35, octaves: 3, seed: seed &+ 11)
            var wear = aqSmoothstep(0.12, 0.0, e) * aqSmoothstep(0.42, 0.75, n) + corner * aqSmoothstep(0.3, 0.6, n)
            // a scuff or two
            let s = AQNoise.fbm(Float(x) / 60 + 7, Float(y) / 60, octaves: 2, seed: seed &+ 13)
            wear += aqSmoothstep(0.78, 0.86, s) * aqSmoothstep(0.55, 0.8, n) * 0.25
            let tooth = 1 + (AQNoise.value(Float(x) * 0.9, Float(y) * 0.9, seed: seed &+ 17) - 0.5) * 0.035
            wear = min(1, wear)
            for c in 0..<3 {
                let v = Float(px[o + c]) / 255 * tooth
                px[o + c] = AQBitmap.byte(v + (0.90 - v) * wear)
            }
            px[o + 3] = 255
        } }
        return AQBitmap.image(width: N, height: N, rgba: px)
    }

    /// The back: off-white board printed in the cover's accent colour: the title, two columns of track
    /// listing, credits, a label logo, a catalogue number and a barcode.
    static func back(title: String, artist: String, accent a: SIMD3<Float>, seed: UInt32) -> CGImage? {
        let N = size
        guard let ctx = AQDraw.context(N, N) else { return nil }
        var r = AquariumRandom(seed: UInt64(seed) &+ 5)
        let paper = AQDraw.color(0.88, 0.86, 0.80)
        ctx.setFillColor(paper)
        ctx.fill(CGRect(x: 0, y: 0, width: N, height: N))
        // ink: the accent, darkened enough to print legibly
        let lum = 0.3 * a.x + 0.59 * a.y + 0.11 * a.z
        let k = lum > 0.35 ? 0.35 / max(0.05, lum) : 1
        let ink = AQDraw.color(CGFloat(a.x * k), CGFloat(a.y * k), CGFloat(a.z * k))
        let dark = AQDraw.color(0.12, 0.11, 0.10)
        let s = CGFloat(N) / 31.4   // px per cm
        let big = AQDraw.font(["Futura-CondensedExtraBold", "AvenirNextCondensed-Heavy", "HelveticaNeue-CondensedBlack"], 1.7 * s)
        let med = AQDraw.font(["Futura-Medium", "AvenirNext-Medium", "HelveticaNeue-Medium"], 0.62 * s)
        AQDraw.draw(AQDraw.line(artist.uppercased(), med, dark, kern: 3), in: ctx, centerX: CGFloat(N) / 2, baseline: CGFloat(N) - 2.6 * s)
        var tl = AQDraw.line(title.uppercased(), big, ink)
        if AQDraw.width(tl) > 26 * s {
            let f2 = AQDraw.font(["Futura-CondensedExtraBold", "AvenirNextCondensed-Heavy", "HelveticaNeue-CondensedBlack"], 1.7 * s * 26 * s / AQDraw.width(tl))
            tl = AQDraw.line(title.uppercased(), f2, ink)
        }
        AQDraw.draw(tl, in: ctx, centerX: CGFloat(N) / 2, baseline: CGFloat(N) - 4.9 * s)
        ctx.setFillColor(ink)
        ctx.fill(CGRect(x: 2.5 * s, y: CGFloat(N) - 5.8 * s, width: 26.4 * s, height: 0.08 * s))
        // greeked track listing: two columns of rows of words
        func greek(x0: CGFloat, top: CGFloat, rows: Int, width w: CGFloat, height h: CGFloat, color: CGColor) {
            ctx.setFillColor(color)
            for row in 0..<rows {
                var x = x0
                let y = top - CGFloat(row) * h * 2.1
                let len = w * CGFloat(r.range(0.45, 1.0))
                while x < x0 + len {
                    let word = CGFloat(r.range(0.6, 2.4)) * h * 2
                    ctx.fill(CGRect(x: x, y: y, width: min(word, x0 + len - x), height: h))
                    x += word + h * 0.9
                }
            }
        }
        let head = AQDraw.font(["Futura-Bold", "AvenirNext-Bold", "HelveticaNeue-Bold"], 0.55 * s)
        AQDraw.draw(AQDraw.line("SIDE ONE", head, ink, kern: 2), in: ctx, centerX: 8.3 * s, baseline: CGFloat(N) - 8.0 * s)
        AQDraw.draw(AQDraw.line("SIDE TWO", head, ink, kern: 2), in: ctx, centerX: 23.1 * s, baseline: CGFloat(N) - 8.0 * s)
        greek(x0: 3.0 * s, top: CGFloat(N) - 9.4 * s, rows: 6, width: 10.5 * s, height: 0.24 * s, color: dark)
        greek(x0: 17.8 * s, top: CGFloat(N) - 9.4 * s, rows: 6, width: 10.5 * s, height: 0.24 * s, color: dark)
        greek(x0: 3.0 * s, top: 11.8 * s, rows: 9, width: 25 * s, height: 0.14 * s, color: AQDraw.color(0.3, 0.29, 0.27))
        // label logo, catalogue number, barcode
        ctx.setStrokeColor(ink); ctx.setLineWidth(0.12 * s)
        ctx.strokeEllipse(in: CGRect(x: 2.6 * s, y: 1.6 * s, width: 2.2 * s, height: 2.2 * s))
        ctx.setFillColor(ink)
        ctx.fillEllipse(in: CGRect(x: 3.35 * s, y: 2.35 * s, width: 0.7 * s, height: 0.7 * s))
        let small = AQDraw.font(["Futura-Medium", "AvenirNext-Medium", "HelveticaNeue-Medium"], 0.42 * s)
        let cat = String(format: "SDX-%04d", Int(seed % 9000) + 1000)
        AQDraw.draw(AQDraw.line(cat, small, dark, kern: 1), in: ctx, centerX: 7.6 * s, baseline: 2.3 * s)
        ctx.setFillColor(AQDraw.color(1, 1, 1))
        ctx.fill(CGRect(x: 23.0 * s, y: 1.4 * s, width: 5.6 * s, height: 3.0 * s))
        ctx.setFillColor(dark)
        var x = 23.4 * s
        while x < 28.2 * s {
            let w = CGFloat([1, 1, 2, 3].randomElement(using: &r)!) * 0.045 * s
            ctx.fill(CGRect(x: x, y: 2.0 * s, width: w, height: 2.1 * s))
            x += w + CGFloat([1, 2, 3].randomElement(using: &r)!) * 0.045 * s
        }
        guard let img = ctx.makeImage() else { return nil }
        // the same rub-through wear as the front
        var px = AQDraw.pixels(img, N, N)
        let cm: Float = 31.4 / Float(N)
        for y in 0..<N { for xx in 0..<N {
            let o = (y * N + xx) * 4
            let e = min(min(Float(xx), Float(N - 1 - xx)), min(Float(y), Float(N - 1 - y))) * cm
            let n = AQNoise.fbm(Float(xx) * 0.35, Float(y) * 0.35, octaves: 3, seed: seed &+ 21)
            let wear = aqSmoothstep(0.12, 0.0, e) * aqSmoothstep(0.42, 0.75, n)
            let stain = AQNoise.fbm(Float(xx) / 90, Float(y) / 90, octaves: 3, seed: seed &+ 23)
            let yel = 1 - 0.06 * aqSmoothstep(0.5, 0.8, stain)
            for c in 0..<3 {
                let v = Float(px[o + c]) / 255 * (c == 2 ? yel * yel : yel)
                px[o + c] = AQBitmap.byte(v + (0.93 - v) * wear)
            }
        } }
        return AQBitmap.image(width: N, height: N, rgba: px)
    }

    /// The rim, unrolled: u runs around the outline (bottom edge, right, top, left), v from the front face
    /// over the rounded edge to the back. The left edge is the spine (printed, folded); the right edge is the
    /// opening (two cut sheets with a dark gap between); the top and bottom are folded flaps, the cover's
    /// colour rubbed through to raw board along the fold.
    static func rim(cover: CGImage?, accent: SIMD3<Float>, seed: UInt32) -> CGImage? {
        let W = 2048, H = 32
        let edge = AQDraw.pixels(cover, 256, 256)
        func coverAt(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let o = (min(255, max(0, y)) * 256 + min(255, max(0, x))) * 4
            return SIMD3(Float(edge[o]), Float(edge[o + 1]), Float(edge[o + 2])) / 255
        }
        var px = [UInt8](repeating: 255, count: W * H * 4)
        let paper = SIMD3<Float>(0.86, 0.84, 0.78)
        let board = SIMD3<Float>(0.80, 0.77, 0.70)
        for x in 0..<W {
            let u = Float(x) / Float(W)
            let seg = min(3, Int(u * 4))   // 0 bottom, 1 right, 2 top, 3 left (approximately)
            let t = u * 4 - Float(seg)
            for y in 0..<H {
                let v = Float(y) / Float(H - 1)
                let n = AQNoise.fbm(Float(x) * 0.6, Float(y) * 0.6, octaves: 2, seed: seed &+ 31)
                var c: SIMD3<Float>
                switch seg {
                case 1:   // the opening: front sheet, a dark gap, back sheet; raw board on the cut
                    // (albumlook: the gap between the sheets is a hairline of shadow, not a black band: at the TV
                    // preset it drew a dark line down the whole right edge, read as a seam beside the album)
                    if abs(v - 0.5) < 0.035 { c = board * 0.35 }
                    else { c = board * (0.9 + 0.2 * n) }
                case 3:   // the spine: printed band in the accent with tiny type marks
                    c = accent * 0.8
                    if abs(v - 0.5) < 0.18 && sin(t * 900) > 0.6 && t > 0.2 && t < 0.75 { c = SIMD3(0.92, 0.9, 0.85) }
                    c = simd_mix(c, board, SIMD3(repeating: aqSmoothstep(0.62, 0.8, n) * 0.6))
                default:  // folded flaps: the cover's edge colour, rubbed through along the fold
                    let px0 = Int(t * 255)
                    let cc = seg == 0 ? coverAt(seg == 0 ? px0 : 255 - px0, 254) : coverAt(255 - px0, 1)
                    c = v < 0.5 ? cc : paper
                    let fold = exp(-pow((v - 0.5) / 0.22, 2))
                    c = simd_mix(c, board, SIMD3(repeating: min(1, fold * aqSmoothstep(0.35, 0.7, n) * 1.2)))
                }
                let o = (y * W + x) * 4
                px[o] = AQBitmap.byte(c.x); px[o + 1] = AQBitmap.byte(c.y); px[o + 2] = AQBitmap.byte(c.z)
            }
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }

    /// Shrink-wrap maps: r = clear-coat amount, g = clear-coat roughness (crinkled film is rougher),
    /// b = trapped-air pockets (silvery under water). v = 0 is the top of the cover.
    static func coat(seed: UInt32, front: Bool) -> CGImage? {
        let N = 512
        var px = [UInt8](repeating: 255, count: N * N * 4)
        let wr = wrinkleField(seed: seed, N: N)
        var r = AquariumRandom(seed: UInt64(seed) &+ 41)
        var pockets: [(SIMD2<Float>, SIMD2<Float>, Float)] = []
        for _ in 0..<(front ? 2 : 1) {
            // near the edges and corners, where the film is loose
            var c = SIMD2<Float>(r.range(0.05, 0.95), r.range(0.05, 0.95))
            if r.unit() < 0.7 { if r.unit() < 0.5 { c.x = c.x < 0.5 ? r.range(0.02, 0.12) : r.range(0.88, 0.98) } else { c.y = c.y < 0.5 ? r.range(0.02, 0.12) : r.range(0.88, 0.98) } }
            pockets.append((c, SIMD2(r.range(0.012, 0.035), r.range(0.006, 0.016)), r.range(0, 3.14)))
        }
        for y in 0..<N { for x in 0..<N {
            let u = Float(x) / Float(N), v = Float(y) / Float(N)
            let w = wr[y * N + x]
            let scuff = AQNoise.fbm(u * 9 + 3, v * 9, octaves: 3, seed: seed &+ 43)
            let rough = 0.14 + 0.16 * min(1, abs(w) * 1.6) + 0.12 * aqSmoothstep(0.7, 0.85, scuff)
            var pocket: Float = 0
            for (c, s, ang) in pockets {
                let d = SIMD2<Float>(u, v) - c
                let rd = SIMD2<Float>(d.x * cos(ang) + d.y * sin(ang), -d.x * sin(ang) + d.y * cos(ang)) / s
                let e = AQNoise.fbm(u * 40, v * 40, octaves: 2, seed: seed &+ 47) * 0.6
                pocket = max(pocket, aqSmoothstep(1.0 + e, 0.6 + e, simd_length(rd)))
            }
            // thin clear film: a low, even gloss, a little more where it is wrinkled (no glinting chips)
            let o = (y * N + x) * 4
            px[o] = AQBitmap.byte(0.10 + 0.16 * aqSmoothstep(0.25, 0.9, abs(w))); px[o + 1] = AQBitmap.byte(rough); px[o + 2] = AQBitmap.byte(pocket * 0.6)
        } }
        return AQBitmap.dataImage(width: N, height: N, rgba: px)
    }

    /// Height of the wrap's crinkles (signed, about -1 ... 1) on an N x N grid over the face.
    static func wrinkleField(seed: UInt32, N: Int) -> [Float] {
        var r = AquariumRandom(seed: UInt64(seed) &+ 51)
        var creases: [(SIMD2<Float>, SIMD2<Float>, Float, Float, Float)] = []   // origin, dir, length, width, height
        let corners: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
        for c in corners {
            let inward = simd_normalize(SIMD2<Float>(0.5, 0.5) - c)
            for _ in 0..<Int(r.range(0, 2.6)) {
                let ang = r.range(-0.7, 0.7)
                let d = SIMD2<Float>(inward.x * cos(ang) - inward.y * sin(ang), inward.x * sin(ang) + inward.y * cos(ang))
                let o = c + SIMD2(r.range(-0.08, 0.08), r.range(-0.08, 0.08)) * SIMD2(c.x < 0.5 ? -1 : 1, c.y < 0.5 ? -1 : 1) * -1
                creases.append((o, d, r.range(0.08, 0.26), r.range(0.010, 0.022), r.range(0.4, 0.9) * (r.unit() < 0.5 ? 1 : -1)))
            }
        }
        // a few long soft folds along the edges
        for _ in 0..<3 {
            let side = Int(r.unit() * 4) % 4
            let t = r.range(0.1, 0.9)
            let o: SIMD2<Float> = side == 0 ? SIMD2(t, 0.02) : side == 1 ? SIMD2(0.98, t) : side == 2 ? SIMD2(t, 0.98) : SIMD2(0.02, t)
            let inward: SIMD2<Float> = side == 0 ? SIMD2(0, 1) : side == 1 ? SIMD2(-1, 0) : side == 2 ? SIMD2(0, -1) : SIMD2(1, 0)
            let ang = r.range(-0.5, 0.5)
            let d = SIMD2<Float>(inward.x * cos(ang) - inward.y * sin(ang), inward.x * sin(ang) + inward.y * cos(ang))
            creases.append((o, d, r.range(0.04, 0.10), r.range(0.012, 0.025), r.range(0.3, 0.6)))
        }
        var f = [Float](repeating: 0, count: N * N)
        for y in 0..<N { for x in 0..<N {
            let p = SIMD2<Float>(Float(x) / Float(N), Float(y) / Float(N))
            var h: Float = 0
            for (o, d, len, w, amp) in creases {
                let q = p - o
                let along = simd_dot(q, d)
                if along < -0.01 || along > len + 0.02 { continue }
                let across = q.x * d.y - q.y * d.x
                let taper = aqSmoothstep(len + 0.02, len * 0.3, along) * aqSmoothstep(-0.01, 0.01, along)
                h += amp * exp(-across * across / (w * w)) * taper
            }
            // broad waviness of the film
            // broad, gentle undulation of the film: the soft highlights that slide as the sleeve turns
            h += (AQNoise.fbm(p.x * 2.6, p.y * 2.6, octaves: 2, seed: seed &+ 53) - 0.5) * 0.45
            f[y * N + x] = h
        } }
        return f
    }

    /// Normal map of the shrink wrap: crinkles, waviness, and the ridge where the record's edge presses
    /// the board (30 cm disc in a 31.4 cm jacket).
    static func wrapNormal(seed: UInt32, record: Bool) -> CGImage? {
        let N = 512
        var h = wrinkleField(seed: seed, N: N)
        if record {
            for y in 0..<N { for x in 0..<N {
                let p = SIMD2<Float>(Float(x) / Float(N) - 0.5, Float(y) / Float(N) - 0.5) * 31.4
                let rr = simd_length(p)
                h[y * N + x] += 0.25 * exp(-pow((rr - 15.0) / 0.35, 2))
            } }
        }
        return normalMap(h, N: N, strength: 3.0)
    }

    /// The board's own surface: a fine paper tooth and the record's ridge. Tiles.
    static func cardNormal(seed: UInt32) -> CGImage? {
        let N = 512
        var h = [Float](repeating: 0, count: N * N)
        for y in 0..<N { for x in 0..<N {
            h[y * N + x] = AQNoise.fbm(Float(x) / 4, Float(y) / 4, octaves: 3, seed: seed &+ 61, period: Int32(N / 4)) * 0.4
            let p = SIMD2<Float>(Float(x) / Float(N) - 0.5, Float(y) / Float(N) - 0.5) * 31.4
            h[y * N + x] += 0.35 * exp(-pow((simd_length(p) - 15.0) / 0.4, 2))
        } }
        return normalMap(h, N: N, strength: 2.0)
    }

    static func normalMap(_ h: [Float], N: Int, strength s: Float) -> CGImage? {
        var px = [UInt8](repeating: 255, count: N * N * 4)
        for y in 0..<N { for x in 0..<N {
            let l = h[y * N + max(0, x - 1)], r = h[y * N + min(N - 1, x + 1)]
            let d = h[max(0, y - 1) * N + x], u = h[min(N - 1, y + 1) * N + x]
            // texture v runs down the image; the tangent frame's y runs up the face
            let n = simd_normalize(SIMD3<Float>((l - r) * s, (u - d) * s, 1))
            let o = (y * N + x) * 4
            px[o] = AQBitmap.byte(n.x * 0.5 + 0.5); px[o + 1] = AQBitmap.byte(n.y * 0.5 + 0.5); px[o + 2] = AQBitmap.byte(n.z * 0.5 + 0.5)
        } }
        return AQBitmap.dataImage(width: N, height: N, rgba: px)
    }
}
