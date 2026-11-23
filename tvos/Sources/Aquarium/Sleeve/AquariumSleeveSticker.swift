import Foundation
import SceneKit
import CoreGraphics
import CoreText
import simd

/// The record-store hype sticker on the shrink wrap: the song title large, the artist under it, in one of
/// four period styles picked by a hash of the track. Real geometry, not a texture on the cover: a thin
/// die-cut shape lying on the wrap (following the sleeve's warp), with a slight gloss and an edge you can
/// see catch the light. Sized so the title reads from the couch when the sleeve rests (title cap height
/// about 1.4 to 2 cm on the 65 inch glass), tucked into a top corner so it covers little of the art.
final class AquariumSleeveSticker {
    enum Style: Int, CaseIterable {
        case starburst        // round yellow starburst, red title
        case blackRectangle   // black rectangle, white type
        case redOval          // red oval, white type
        case hitSingleStrip   // "featuring the hit single" strip

        static func choose(hash: UInt64) -> Style { Style(rawValue: Int(hash % 4))! }
    }

    let node = SCNNode()
    let style: Style
    let material = SCNMaterial()
    /// Sticker size (cm) and where its centre sits on the front face (local x, y).
    private(set) var size = SIMD2<Float>(10, 6)
    private(set) var center = SIMD2<Float>(0, 0)
    private(set) var angle: Float = 0

    /// FNV-1a, the same flavour of hash the tape keys use: stable across launches.
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
        return h
    }

    init(style: Style, title: String, artist: String, seed: UInt32, half: Float, halfThick: Float, warp: @escaping (Float, Float) -> Float, scene: AquariumScene) {
        self.style = style
        var r = AquariumRandom(seed: UInt64(seed) &+ 301)
        switch style {
        // sized for the couch: the title's cap height is about 1.6 to 2.2 cm and the artist about 0.8 cm,
        // readable at 1080p shown at half size (checked); larger than a real sticker, on purpose
        case .starburst: size = SIMD2(15.0, 15.0)
        case .blackRectangle: size = SIMD2(16.5, 8.6)
        case .redOval: size = SIMD2(17.0, 10.4)
        case .hitSingleStrip: size = SIMD2(19.0, 7.2)
        }
        // the sticker grows with the sleeve (AquariumSleevePhysics.scale)
        size *= half / (AquariumSleevePhysics.lpSide / 2)
        // a top corner, chosen by the hash (stores sticker the right more often)
        let right = r.unit() < 0.7
        let inset: Float = 1.0
        center = SIMD2((right ? 1 : -1) * (half - inset - size.x / 2), half - inset - size.y / 2)
        angle = style == .starburst ? r.range(-0.4, 0.4) : r.range(-0.07, 0.07) + (style == .hitSingleStrip ? (right ? -0.10 : 0.10) : 0)
        node.name = "sleeve.sticker"

        let img = AquariumSleeveSticker.render(style: style, title: title, artist: artist, size: size)
        material.lightingModel = .physicallyBased
        material.diffuse.contents = AQSleeveTexture.contents(img)   // a texture, not an image: see AQSleeveTexture
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.roughness.contents = NSNumber(value: 0.9)
        material.metalness.contents = NSNumber(value: 0)
        material.clearCoat.contents = NSNumber(value: 0.12)
        material.clearCoatRoughness.contents = NSNumber(value: 0.2)
        // (albumlook round 4: drawn opaque when the look is on: the geometry is already die-cut, and as a transparent
        // material it went into SceneKit's blended pass with the clinging bubbles over it, a dark disc for the first
        // second under water while the sheet of air still covered the face)
        if !AquariumSleeveModel.lookOn { material.transparencyMode = .aOne }
        scene.medium.apply(to: material, extra: [.surface: AQSleeveShaders.sleeveSurface])
        material.setValue(SCNMaterialProperty(contents: AquariumSleeveArt.black1x1() as Any), forKey: "sl_coat")
        material.setValue(NSNumber(value: 0), forKey: "sl_silt")
        material.setValue(NSNumber(value: 0), forKey: "sl_pocketGain")
        material.setValue(NSNumber(value: 0), forKey: "sl_siltBottom")
        material.setValue(NSNumber(value: 0), forKey: "sl_clip")
        material.setValue(NSNumber(value: 1e4), forKey: "sl_ceiling")
        material.setValue(NSNumber(value: 0), forKey: "sl_wet")
        material.setValue(NSNumber(value: 0.05), forKey: "sl_wetGain")
        material.setValue(NSNumber(value: 0), forKey: "sl_dull")
        material.setValue(NSNumber(value: -100), forKey: "sl_bedY")
        material.setValue(NSNumber(value: AquariumSleeveModel.printGain), forKey: "sl_printGain")
        material.setValue(NSNumber(value: AquariumSleeveModel.causticGain), forKey: "sl_causGain")
        material.setValue(NSNumber(value: scene.tank.waterline), forKey: "sl_waterline")
        AquariumSleeveModel.setCaustic(on: material, scene: scene)
        AquariumSleeveModel.setLookDefaults(on: material, soak: 0, side: half * 2)   // (albumlook: vinyl does not soak)
        let edge = SCNMaterial()
        edge.lightingModel = .physicallyBased
        edge.diffuse.contents = AQColor.aq(0.93, 0.92, 0.88)
        edge.roughness.contents = NSNumber(value: 0.45)
        scene.medium.apply(to: edge)

        let geo = buildGeometry(halfThick: halfThick, warp: warp)
        geo.materials = [material, edge]
        let n = SCNNode(geometry: geo)
        n.castsShadow = false
        node.addChildNode(n)
    }

    func setWet(_ amount: Float) { material.setValue(NSNumber(value: amount), forKey: "sl_wet") }
    func setDull(_ amount: Float) { material.setValue(NSNumber(value: amount), forKey: "sl_dull") }

    func setSilt(_ amount: Float, bottomWeighted: Bool) {
        material.setValue(NSNumber(value: amount), forKey: "sl_silt")
        material.setValue(NSNumber(value: bottomWeighted ? 1 : 0), forKey: "sl_siltBottom")
    }

    /// Outline of the die-cut shape in sticker-local cm (centred), counter-clockwise, star-shaped about the
    /// centre so a fan of rings fills it.
    func outline() -> [SIMD2<Float>] {
        let hx = size.x / 2, hy = size.y / 2
        var pts: [SIMD2<Float>] = []
        switch style {
        case .starburst:
            let spikes = 22
            for i in 0..<(spikes * 2) {
                let a = Float(i) / Float(spikes * 2) * 2 * Float.pi
                let rr: Float = i % 2 == 0 ? 1 : 0.84
                pts.append(SIMD2(cos(a) * hx * rr, sin(a) * hy * rr))
            }
        case .redOval:
            for i in 0..<72 { let a = Float(i) / 72 * 2 * Float.pi; pts.append(SIMD2(cos(a) * hx, sin(a) * hy)) }
        case .blackRectangle, .hitSingleStrip:
            let rc: Float = style == .blackRectangle ? 0.35 : 0.25
            let corners: [(SIMD2<Float>, Float)] = [(SIMD2(hx - rc, -hy + rc), -Float.pi / 2), (SIMD2(hx - rc, hy - rc), 0),
                                                     (SIMD2(-hx + rc, hy - rc), Float.pi / 2), (SIMD2(-hx + rc, -hy + rc), Float.pi)]
            for (c, a0) in corners {
                for k in 0...6 { let a = a0 + Float.pi / 2 * Float(k) / 6; pts.append(c + SIMD2(cos(a), sin(a)) * rc) }
            }
        }
        return pts
    }

    private func buildGeometry(halfThick: Float, warp: (Float, Float) -> Float) -> SCNGeometry {
        let ol = outline()
        let rings = 8
        let lift: Float = halfThick + 0.03     // on the wrap
        let thick: Float = 0.025
        let ca = cos(angle), sa = sin(angle)
        func toFace(_ q: SIMD2<Float>) -> SIMD2<Float> { center + SIMD2(ca * q.x - sa * q.y, sa * q.x + ca * q.y) }
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), nrm = [SIMD3<Float>]()
        var top = [UInt32](), side = [UInt32]()
        // centre vertex + rings toward the outline
        let f0 = toFace(.zero)
        pos.append(SIMD3(f0.x, f0.y, warp(f0.x, f0.y) + lift + thick)); uv.append(SIMD2(0.5, 0.5)); nrm.append(SIMD3(0, 0, 1))
        for k in 1...rings {
            let t = Float(k) / Float(rings)
            for q in ol {
                let lq = q * t
                let f = toFace(lq)
                pos.append(SIMD3(f.x, f.y, warp(f.x, f.y) + lift + thick))
                uv.append(SIMD2(lq.x / size.x + 0.5, 0.5 - lq.y / size.y))
                nrm.append(SIMD3(0, 0, 1))
            }
        }
        let n = ol.count
        for i in 0..<n { top += [0, UInt32(1 + i), UInt32(1 + (i + 1) % n)] }
        for k in 1..<rings {
            let a = UInt32(1 + (k - 1) * n), b = UInt32(1 + k * n)
            for i in 0..<n {
                let i1 = UInt32((i + 1) % n), i0 = UInt32(i)
                top += [a + i0, b + i0, b + i1, a + i0, b + i1, a + i1]
            }
        }
        // the edge: a thin wall down to the wrap
        let sideBase = UInt32(pos.count)
        for i in 0..<n {
            let q = ol[i], qn = ol[(i + 1) % n], qp = ol[(i + n - 1) % n]
            let tdir = simd_normalize(qn - qp)
            let out2 = SIMD2<Float>(tdir.y, -tdir.x)
            let o = SIMD2<Float>(ca * out2.x - sa * out2.y, sa * out2.x + ca * out2.y)
            let f = toFace(q)
            let w = warp(f.x, f.y)
            pos.append(SIMD3(f.x, f.y, w + lift + thick)); nrm.append(SIMD3(o.x, o.y, 0.3)); uv.append(.zero)
            pos.append(SIMD3(f.x, f.y, w + lift - 0.005)); nrm.append(SIMD3(o.x, o.y, 0)); uv.append(.zero)
        }
        for i in 0..<n {
            let a = sideBase + UInt32(i * 2), b = sideBase + UInt32(((i + 1) % n) * 2)
            side += [a, a + 1, b, b, a + 1, b + 1]
        }
        return SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm.map { simd_normalize($0) }, .normal), AQGeometry.source(uv)],
                           elements: [AQGeometry.element(top), AQGeometry.element(side)])
    }

    // MARK: artwork

    /// Lay the title out to fit `box` (px): as large as `maxSize`, shrinking to `minSize`, then wrapping
    /// onto two or three lines at word breaks, shrinking again if needed.
    static func fitTitle(_ text: String, fonts: [String], box: CGSize, maxSize: CGFloat, minSize: CGFloat, color: CGColor, kern: CGFloat) -> (lines: [CTLine], size: CGFloat) {
        let words = text.split(separator: " ").map(String.init)
        func lines(_ n: Int) -> [String] {
            if n <= 1 || words.count < 2 { return [text] }
            // balanced split into n lines by character count
            var best: [String] = [text]; var bestCost = CGFloat.infinity
            func rec(_ start: Int, _ left: Int, _ acc: [String]) {
                if left == 1 {
                    let all = acc + [words[start...].joined(separator: " ")]
                    let lens = all.map { CGFloat($0.count) }
                    let cost = lens.max()! - lens.min()!
                    if cost < bestCost { bestCost = cost; best = all }
                    return
                }
                if start >= words.count - (left - 1) { return }
                for e in (start + 1)...(words.count - left + 1) { rec(e, left - 1, acc + [words[start..<e].joined(separator: " ")]) }
            }
            rec(0, min(n, words.count), [])
            return best
        }
        for n in 1...3 {
            let ls = lines(n)
            var size = maxSize / (n == 1 ? 1 : 1.12)
            while size >= minSize * (n == 3 ? 0.8 : 1) {
                let f = AQDraw.font(fonts, size)
                let built = ls.map { AQDraw.line($0, f, color, kern: kern) }
                let w = built.map { AQDraw.width($0) }.max() ?? 0
                let h = CGFloat(ls.count) * size * 0.92
                if w <= box.width && h <= box.height { return (built, size) }
                size *= 0.94
            }
            if n == 3 || words.count <= n {
                let f = AQDraw.font(fonts, minSize * 0.8)
                return (ls.map { AQDraw.line($0, f, color, kern: kern) }, minSize * 0.8)
            }
        }
        return ([AQDraw.line(text, AQDraw.font(fonts, minSize), color, kern: kern)], minSize)
    }

    static func render(style: Style, title: String, artist: String, size: SIMD2<Float>) -> CGImage? {
        let ppc: CGFloat = 96   // px per cm
        let W = Int(CGFloat(size.x) * ppc), H = Int(CGFloat(size.y) * ppc)
        guard let ctx = AQDraw.context(W, H) else { return nil }
        let w = CGFloat(W), h = CGFloat(H)
        let condensed = ["Futura-CondensedExtraBold", "AvenirNextCondensed-Heavy", "HelveticaNeue-CondensedBlack", "Impact"]
        let bold = ["Futura-Bold", "AvenirNext-Bold", "HelveticaNeue-Bold"]
        let titleText = title.uppercased()
        var bg: CGColor, titleInk: CGColor, artistInk: CGColor
        var box: CGSize, maxS: CGFloat, minS: CGFloat
        var centerY = h / 2
        switch style {
        case .starburst:
            bg = AQDraw.color(1.0, 0.84, 0.06); titleInk = AQDraw.color(0.82, 0.08, 0.06); artistInk = AQDraw.color(0.08, 0.06, 0.05)
            box = CGSize(width: w * 0.74, height: h * 0.42); maxS = 3.4 * ppc; minS = 1.9 * ppc
        case .blackRectangle:
            bg = AQDraw.color(0.04, 0.04, 0.04); titleInk = AQDraw.color(0.98, 0.97, 0.94); artistInk = AQDraw.color(0.98, 0.84, 0.10)
            box = CGSize(width: w * 0.90, height: h * 0.58); maxS = 3.2 * ppc; minS = 1.8 * ppc
        case .redOval:
            bg = AQDraw.color(0.83, 0.07, 0.06); titleInk = AQDraw.color(1, 1, 0.97); artistInk = AQDraw.color(1, 0.93, 0.70)
            box = CGSize(width: w * 0.78, height: h * 0.52); maxS = 3.2 * ppc; minS = 1.8 * ppc
        case .hitSingleStrip:
            bg = AQDraw.color(0.97, 0.95, 0.88); titleInk = AQDraw.color(0.06, 0.05, 0.05); artistInk = AQDraw.color(0.75, 0.07, 0.05)
            box = CGSize(width: w * 0.92, height: h * 0.44); maxS = 2.8 * ppc; minS = 1.6 * ppc
            centerY = h * 0.50
        }
        // the shape fills the whole image; the geometry cuts it out
        ctx.setFillColor(bg)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        switch style {
        case .starburst:
            // a printed inner ring, as on the real ones
            ctx.setStrokeColor(AQDraw.color(0.82, 0.08, 0.06)); ctx.setLineWidth(0.08 * ppc)
            ctx.strokeEllipse(in: CGRect(x: w * 0.12, y: h * 0.12, width: w * 0.76, height: h * 0.76))
        case .redOval:
            ctx.setStrokeColor(AQDraw.color(1, 0.95, 0.85)); ctx.setLineWidth(0.07 * ppc)
            ctx.strokeEllipse(in: CGRect(x: 0.35 * ppc, y: 0.35 * ppc, width: w - 0.7 * ppc, height: h - 0.7 * ppc))
        case .hitSingleStrip:
            ctx.setStrokeColor(AQDraw.color(0.78, 0.07, 0.05)); ctx.setLineWidth(0.14 * ppc)
            ctx.stroke(CGRect(x: 0.22 * ppc, y: 0.22 * ppc, width: w - 0.44 * ppc, height: h - 0.44 * ppc))
            let hf = AQDraw.font(bold, 0.62 * ppc)
            AQDraw.draw(AQDraw.line("THE HIT SINGLE", hf, artistInk, kern: 0.08 * ppc), in: ctx, centerX: w / 2, baseline: h - 1.15 * ppc)
        case .blackRectangle:
            break
        }
        let (tl, titleSize) = fitTitle(titleText, fonts: condensed, box: box, maxSize: maxS, minSize: minS, color: titleInk, kern: 0.01 * ppc)
        let lineH = titleSize * 0.92
        let artistSize = max(1.05 * ppc, min(1.3 * ppc, titleSize * 0.46))
        let af = AQDraw.font(bold, artistSize)
        var artistLine = AQDraw.line(artist.uppercased(), af, artistInk, kern: 0.03 * ppc)
        if AQDraw.width(artistLine) > box.width {
            artistLine = AQDraw.line(artist.uppercased(), AQDraw.font(bold, artistSize * box.width / AQDraw.width(artistLine)), artistInk, kern: 0.02 * ppc)
        }
        let quoted = style == .hitSingleStrip
        let blockH = CGFloat(tl.count) * lineH + (quoted ? 0 : artistSize * 1.25)
        var y = centerY + blockH / 2 - titleSize * 0.74
        for (i, l) in tl.enumerated() {
            var line = l
            if quoted, tl.count == 1 {
                let f = AQDraw.font(condensed, titleSize)
                line = AQDraw.line("\u{201C}" + titleText + "\u{201D}", f, titleInk, kern: 0.01 * ppc)
                if AQDraw.width(line) > w * 0.94 { line = l }
            }
            AQDraw.draw(line, in: ctx, centerX: w / 2, baseline: y)
            if i < tl.count - 1 { y -= lineH }
        }
        if !quoted {
            AQDraw.draw(artistLine, in: ctx, centerX: w / 2, baseline: y - artistSize * 1.3)
        } else {
            // the strip names the artist small along the bottom edge
            var sl = AQDraw.line(artist.uppercased(), AQDraw.font(bold, 0.9 * ppc), artistInk, kern: 0.05 * ppc)
            if AQDraw.width(sl) > w * 0.9 { sl = AQDraw.line(artist.uppercased(), AQDraw.font(bold, 0.9 * ppc * w * 0.9 / AQDraw.width(sl)), artistInk, kern: 0.04 * ppc) }
            AQDraw.draw(sl, in: ctx, centerX: w / 2, baseline: 0.6 * ppc)
        }
        // printed on paper: a faint tooth and a little ink unevenness
        guard let img = ctx.makeImage() else { return nil }
        var px = AQDraw.pixels(img, W, H)
        for yy in 0..<H { for x in 0..<W {
            let o = (yy * W + x) * 4
            let n = 1 + (AQNoise.value(Float(x) * 0.7, Float(yy) * 0.7, seed: 77) - 0.5) * 0.05
            for c in 0..<3 { px[o + c] = AQBitmap.byte(Float(px[o + c]) / 255 * n) }
        } }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }
}
