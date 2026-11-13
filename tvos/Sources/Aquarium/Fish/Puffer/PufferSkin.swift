import Foundation
import CoreGraphics
import simd

// Puffer skins and small textures, made once per scene build on the CPU.
//
// - Method A: the skin painted in code on the ring body's UVs (u = s / bodyFrac, v around from the
//   dorsal midline): a golden-olive back with a dark maze, gold flanks with dark vermiculation that
//   breaks into spots on the peduncle, a pale yellow belly, the pale lids round the eyes and a pale beak.
//   The maze is 3D noise on the surface point, so it has no seam and does not stretch.
// - Method B: the photo plates (side, top, front; eyes filled in by pack_puffer.py) projected onto the
//   ring body by its 3D normal and blended (side where the surface faces sideways, top where it faces
//   up, front only on the face), so the round body never smears one view across another.
// - Fins: translucent grey-olive membranes with rays and a soft round edge; the eye: a big black pupil,
//   a gold iris ring and a dark rim.

/// Puffer-only fields of fish.json (written by scripts/aquarium/pack_puffer.py).
struct PufferAssetExtras: Codable {
    struct Skin: Codable { var side: String; var top: String; var front: String }
    struct Front: Codable { var width: Float; var height: Float; var cx: Float; var cyAxis: Float; var pxPerTL: Float }
    var skin: Skin
    var front: Front
    var eyeSide: [Float]
    var meshEye: [AnyCodableFloatOrArray]?

    /// The mesh's own eye: surface point of the pupil (s, h, z) and radius.
    var meshEyeValue: SIMD4<Float>? {
        guard let m = meshEye, m.count >= 4, let s = m[0].f, let h = m[1].f, let z = m[2].f, let r = m[3].f else { return nil }
        return SIMD4(s, h, z, r)
    }
    var meshEyeNormal: SIMD3<Float>? {
        guard let m = meshEye, m.count >= 5, let a = m[4].a, a.count == 3 else { return nil }
        return SIMD3(a[0], a[1], a[2])
    }

    static func load() -> PufferAssetExtras? {
        struct Wrap: Codable { var puffer: PufferAssetExtras? }
        guard let u = AquariumFishAssets.url("puffer", "fish.json"), let d = try? Data(contentsOf: u) else { return nil }
        return (try? JSONDecoder().decode(Wrap.self, from: d))?.puffer
    }
}

/// fish.json's meshEye mixes numbers and a normal vector.
enum AnyCodableFloatOrArray: Codable {
    case num(Float), arr([Float])
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Float.self) { self = .num(v) } else { self = .arr(try c.decode([Float].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .num(let v): try c.encode(v); case .arr(let a): try c.encode(a) }
    }
    var f: Float? { if case .num(let v) = self { return v }; return nil }
    var a: [Float]? { if case .arr(let v) = self { return v }; return nil }
}

enum PufferSkin {
    @inline(__always) static func sstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }
    @inline(__always) static func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

    /// The ring body's section point (y, z) at s and angle th (0 dorsal, pi/2 right flank, pi belly).
    @inline(__always) static func section(_ o: FishOutline, _ pw: SIMD3<Float>, _ s: Float, _ th: Float) -> SIMD2<Float> {
        let c = cos(th), sn = sin(th)
        let y = c >= 0 ? o.top(s) * pow(c, pw.x) : -o.bottom(s) * pow(-c, pw.y)
        let z = o.width(s) * (sn >= 0 ? 1 : -1) * pow(abs(sn), pw.z)
        return SIMD2(y, z)
    }

    /// Surface point and outward normal of the ring body at (u, v).
    static func surface(_ o: FishOutline, _ pw: SIMD3<Float>, u: Float, v: Float) -> (p: SIMD3<Float>, n: SIMD3<Float>, s: Float) {
        let bf = o.bodyFrac
        let s = max(0.003, u * bf), th = v * 2 * .pi
        let a = section(o, pw, s, th)
        let p = SIMD3<Float>(0.5 - s, a.x, a.y)
        let e: Float = 0.004
        let a1 = section(o, pw, s, th + 0.015), a0 = section(o, pw, s, th - 0.015)
        let b1 = section(o, pw, min(bf, s + e), th), b0 = section(o, pw, max(0.001, s - e), th)
        let tTh = SIMD3<Float>(0, a1.x - a0.x, a1.y - a0.y)
        let tS = SIMD3<Float>(-(min(bf, s + e) - max(0.001, s - e)), b1.x - b0.x, b1.y - b0.y)
        var n = simd_cross(tS, tTh)
        // outward: same side as the section point from the axis
        if simd_dot(n, SIMD3(0, a.x, a.y)) < 0 { n = -n }
        let l = simd_length(n)
        return (p, l > 1e-9 ? n / l : SIMD3(0, a.x >= 0 ? 1 : -1, 0), s)
    }

    static func eyeCentre(_ o: FishOutline, _ pw: SIMD3<Float>, _ ps: PufferSpec) -> SIMD3<Float> {
        // the flank point at the eye's height, then in by (1 - protrude) R
        let s = ps.eyeSH.x, h = ps.eyeSH.y
        var best = SIMD2<Float>(0, 0), bd: Float = 1
        for i in 0...400 {
            let th = Float(i) / 400 * .pi
            let a = section(o, pw, s, th)
            if abs(a.x - h) < bd { bd = abs(a.x - h); best = a }
        }
        return SIMD3(s, h, best.y - (1 - ps.eyeProtrude) * ps.eyeRadius)
    }

    // MARK: method A

    static func paintedBody(_ o: FishOutline, sp: FishSpecies, ps: PufferSpec, width W: Int = 2048, height H: Int = 1024,
                            seed: UInt32 = 21) -> (albedo: CGImage?, normal: CGImage?) {
        var col = [UInt8](repeating: 255, count: W * H * 4)
        var hgt = [Float](repeating: 0, count: W * H)
        let pw = sp.sectionPow
        let gold = SIMD3<Float>(0.78, 0.70, 0.34), goldPale = SIMD3<Float>(0.86, 0.80, 0.48)
        let olive = SIMD3<Float>(0.40, 0.36, 0.16), maze = SIMD3<Float>(0.22, 0.17, 0.075)
        let belly = SIMD3<Float>(0.90, 0.86, 0.62), bellyEdge = SIMD3<Float>(0.80, 0.76, 0.50)
        let lid = SIMD3<Float>(0.74, 0.71, 0.52), beak = SIMD3<Float>(0.84, 0.78, 0.58)
        let ec = eyeCentre(o, pw, ps)
        let eyeL = SIMD3<Float>(0.5 - ec.x, ec.y, ec.z), eyeLm = SIMD3<Float>(0.5 - ec.x, ec.y, -ec.z)
        let R = ps.eyeRadius
        let env = ProcessInfo.processInfo.environment
        let freq0 = Float(env["AQ_PUFFER_FREQ"] ?? "80") ?? 80
        let lineW0 = Float(env["AQ_PUFFER_LINEW"] ?? "0.17") ?? 0.17
        col.withUnsafeMutableBufferPointer { colB in
            hgt.withUnsafeMutableBufferPointer { hB in
                DispatchQueue.concurrentPerform(iterations: H) { py in
                    let v = (Float(py) + 0.5) / Float(H)
                    for px in 0..<W {
                        let u = (Float(px) + 0.5) / Float(W)
                        let sf = surface(o, pw, u: u, v: v)
                        let p = sf.p, s = sf.s
                        let top = o.top(s), bot = o.bottom(s)
                        let hy = p.y >= 0 ? p.y / max(top, 1e-4) : p.y / max(bot, 1e-4)
                        // the maze: contour lines of warped 3D noise on the surface, finer on the head and
                        // breaking into spots toward the tail
                        // the maze: the zero set of warped 3D noise on the surface (a connected network of
                        // closed loops), its width measured in space through the noise gradient so the lines
                        // stay even; finer on the head, breaking into spots toward the tail
                        let fine: Float = 1 + 0.45 * sstep(0.5, 0.8, s) + 0.3 * sstep(0.2, 0.05, s)
                        let pq = SIMD3<Float>(p.x, p.y * 1.05, abs(p.z) + 0.3)
                        let flankLine = mazeLine(pq * freq0 * fine, lineW0, seed: seed)
                        let backLine = mazeLine(pq * freq0 * 0.6 * fine, lineW0 * 0.9, seed: seed &+ 40)
                        let spots = sstep(0.57, 0.63, AQNoise3.fbm(pq * freq0 * 1.8, octaves: 2, seed: seed &+ 9))
                        let tailK = sstep(0.55, 0.78, s)
                        let back = sstep(0.35, 0.8, hy)
                        let line = flankLine * (1 - back) + backLine * back
                        let mk = line * (1 - tailK) + max(line * 0.5, spots) * tailK
                        // back: dark ground with gold lines; flank: gold ground with dark lines
                        let flankCol = mix3(gold, maze, mk * 0.92)
                        let backCol = mix3(mix3(olive, maze, 0.35), goldPale * 0.92, mk * 0.85)
                        var c = mix3(flankCol, backCol, back * (1 - tailK * 0.6))
                        // belly: pale yellow, a soft edge where the pattern fades out
                        let wb = sstep(-0.18, -0.62, hy)
                        c = mix3(c, mix3(bellyEdge, belly, sstep(-0.5, -0.9, hy)), wb)
                        // darker along the dorsal midline
                        c *= 1 - 0.18 * sstep(0.8, 1.0, hy)
                        // lids round the eyes, the beak
                        let de = min(simd_length(p - eyeL), simd_length(p - eyeLm))
                        let lidK = sstep(R * 1.55, R * 1.05, de)
                        c = mix3(c, lid, lidK * 0.85)
                        c = mix3(c, beak, sstep(0.035, 0.012, s))
                        let grain = 0.96 + AQNoise3.value(p * 900, seed: seed &+ 5) * 0.08
                        c *= grain
                        let o4 = (py * W + px) * 4
                        colB[o4] = AQBitmap.byte(c.x); colB[o4 + 1] = AQBitmap.byte(c.y); colB[o4 + 2] = AQBitmap.byte(c.z)
                        hB[py * W + px] = skinRelief(p, seed: seed) + mk * 0.05
                    }
                }
            }
        }
        return (AQBitmap.image(width: W, height: H, rgba: col), FishSkinPainter.normalMap(hgt, W, H, strength: 2.4, wrapV: true))
    }

    /// A line along the zero set of warped noise, `w` wide in noise space (gradient-normalised).
    static func mazeLine(_ q: SIMD3<Float>, _ w: Float, seed: UInt32) -> Float {
        let warp = SIMD3<Float>(AQNoise3.fbm(q * 0.45 + 3.1, octaves: 2, seed: seed &+ 1),
                                AQNoise3.fbm(q * 0.45 + 7.7, octaves: 2, seed: seed &+ 2),
                                AQNoise3.fbm(q * 0.45 + 1.3, octaves: 2, seed: seed &+ 3)) - 0.5
        let qq = q + warp * 1.4
        let n = AQNoise3.fbm(qq, octaves: 3, seed: seed) - 0.5
        let e: Float = 0.05
        let g = SIMD3<Float>(AQNoise3.fbm(qq + SIMD3(e, 0, 0), octaves: 3, seed: seed) - 0.5 - n,
                             AQNoise3.fbm(qq + SIMD3(0, e, 0), octaves: 3, seed: seed) - 0.5 - n,
                             AQNoise3.fbm(qq + SIMD3(0, 0, e), octaves: 3, seed: seed) - 0.5 - n) / e
        let d = abs(n) / max(simd_length(g), 0.25)
        return 1 - sstep(w * 0.55, w, d)
    }

    /// The fine relief of scaleless puffer skin: tiny pebbles and pores, no scales.
    @inline(__always) static func skinRelief(_ p: SIMD3<Float>, seed: UInt32) -> Float {
        AQNoise3.fbm(p * 420, octaves: 2, seed: seed &+ 11) * 0.5 + AQNoise3.value(p * 1500, seed: seed &+ 12) * 0.22
    }

    /// Normal map with only the skin relief (method B).
    static func reliefNormal(_ o: FishOutline, sp: FishSpecies, width W: Int = 2048, height H: Int = 1024, seed: UInt32 = 21) -> CGImage? {
        var hgt = [Float](repeating: 0, count: W * H)
        let pw = sp.sectionPow
        hgt.withUnsafeMutableBufferPointer { hB in
            DispatchQueue.concurrentPerform(iterations: H) { py in
                let v = (Float(py) + 0.5) / Float(H)
                for px in 0..<W {
                    let sf = surface(o, pw, u: (Float(px) + 0.5) / Float(W), v: v)
                    hB[py * W + px] = skinRelief(sf.p, seed: seed)
                }
            }
        }
        return FishSkinPainter.normalMap(hgt, W, H, strength: 2.4, wrapV: true)
    }

    // MARK: method B

    static func photoBody(_ info: FishAssetInfo, _ ex: PufferAssetExtras, _ o: FishOutline, sp: FishSpecies,
                          width W: Int = 2048, height H: Int = 1024) -> CGImage? {
        guard let sImg = AquariumFishAssets.image("puffer", ex.skin.side), let tImg = AquariumFishAssets.image("puffer", ex.skin.top),
              let fImg = AquariumFishAssets.image("puffer", ex.skin.front) else { return nil }
        let side = AquariumFishAssets.pixels(sImg), top = AquariumFishAssets.pixels(tImg), front = AquariumFishAssets.pixels(fImg)
        let bf = o.bodyFrac, pw = sp.sectionPow
        let fr = ex.front
        var px = [UInt8](repeating: 255, count: W * H * 4)
        px.withUnsafeMutableBufferPointer { pB in
            DispatchQueue.concurrentPerform(iterations: H) { py in
                let v = (Float(py) + 0.5) / Float(H)
                for pxx in 0..<W {
                    let u = (Float(pxx) + 0.5) / Float(W)
                    let sf = surface(o, pw, u: u, v: v)
                    let p = sf.p, n = sf.n, s = sf.s
                    // side plate (h = y), pulled a touch inside the silhouette at grazing angles
                    let inset: Float = 0.985 - 0.02 * (1 - abs(n.z))
                    var hs = p.y * inset
                    if p.y < 0 { hs = max(hs, -o.bottom(s) * 0.8) }    // the belly: stay off the photo's soft lower edge
                    let cs = FishPhotoSkin.sample(side, info.side.uv(s: s, h: hs, bodyFrac: bf))
                    // top plate (h = z: image up is the fish's right)
                    let ct = FishPhotoSkin.sample(top, info.top.uv(s: s, h: p.z * 0.985, bodyFrac: bf))
                    // front plate: fish's right on the image's left
                    let fu = (fr.cx - p.z * fr.pxPerTL) / fr.width, fv = (fr.cyAxis - p.y * fr.pxPerTL) / fr.height
                    let cf = FishPhotoSkin.sample(front, SIMD2(fu, fv))
                    var wS = pow(abs(n.z), 3) + pow(max(0, -n.y), 3) * 0.8
                    var wT = pow(max(0, n.y), 3) * min(1, ct.w * 1.3)
                    var wF = pow(max(0, n.x), 2) * sstep(0.11, 0.04, s) * min(1, cf.w * 1.3) * (n.y < 0 ? 1.5 : 1)
                    wS *= max(0.15, min(1, cs.w * 1.4))
                    if cs.w < 0.4 { wT += 0.3 }
                    let sum = max(1e-4, wS + wT + wF)
                    wS /= sum; wT /= sum; wF /= sum
                    var c = SIMD3<Float>(cs.x, cs.y, cs.z) * wS + SIMD3<Float>(ct.x, ct.y, ct.z) * wT + SIMD3<Float>(cf.x, cf.y, cf.z) * wF
                    // the plates are lit flat: a touch darker toward the very top and bottom edges
                    c *= 0.95 + 0.05 * (1 - abs(n.y))
                    let o4 = (py * W + pxx) * 4
                    pB[o4] = AQBitmap.byte(c.x); pB[o4 + 1] = AQBitmap.byte(c.y); pB[o4 + 2] = AQBitmap.byte(c.z)
                }
            }
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }

    // MARK: method D

    /// The photo plates projected (as in B) onto the Meshy mesh, baked into the mesh's own UV atlas: each
    /// body triangle is rasterised in UV space with its interpolated position and normal. The mesh's
    /// own texture stays on the lips and round the eye (the photo's filled-in eyes sit nearby) and in
    /// the atlas padding, which is then grown from the baked texels so island edges do not seam.
    static func photoOnMesh(_ info: FishAssetInfo, _ ex: PufferAssetExtras, _ md: FishMeshData, meshAlbedo: CGImage,
                            eye: SIMD4<Float>) -> CGImage? {
        guard let sImg = AquariumFishAssets.image("puffer", ex.skin.side), let tImg = AquariumFishAssets.image("puffer", ex.skin.top),
              let fImg = AquariumFishAssets.image("puffer", ex.skin.front), !md.groups.isEmpty else { return nil }
        let side = AquariumFishAssets.pixels(sImg), top = AquariumFishAssets.pixels(tImg), front = AquariumFishAssets.pixels(fImg)
        let base = AquariumFishAssets.pixels(meshAlbedo)
        let W = base.w, H = base.h
        let bf = info.bodyFrac, fr = ex.front
        let o = FishOutline(info)
        var out = base.px
        var done = [UInt8](repeating: 0, count: W * H)
        let eyeC = SIMD3<Float>(eye.x, eye.y, eye.z)
        func shade(_ p: SIMD3<Float>, _ nIn: SIMD3<Float>, _ meshC: SIMD3<Float>) -> SIMD3<Float> {
            // p in (s, h, z); n in model (x forward)
            let n = simd_normalize(nIn)
            // the left flank through its own warp and mottle (one photo, mirrored, would show the same maze)
            let fw = FishPhotoSkin.flankWarp(s: p.x, h: p.y, z: p.z, seed: 23)
            let s = max(0.002, p.x + fw.ds * 1.4)
            let inset: Float = 0.985 - 0.02 * (1 - abs(n.z))
            var hs = (p.y + fw.dh * 1.4) * inset
            if p.y < 0 { hs = max(hs, -o.bottom(min(s, bf)) * 0.8) }
            let cs = FishPhotoSkin.sample(side, info.side.uv(s: s, h: hs, bodyFrac: bf))
            let ct = FishPhotoSkin.sample(top, info.top.uv(s: s, h: p.z * 0.985, bodyFrac: bf))
            let cf = FishPhotoSkin.sample(front, SIMD2((fr.cx - p.z * fr.pxPerTL) / fr.width, (fr.cyAxis - p.y * fr.pxPerTL) / fr.height))
            var wS = pow(abs(n.z), 3) + pow(max(0, -n.y), 3) * 0.8
            var wT = pow(max(0, n.y), 3) * min(1, ct.w * 1.3)
            let wF = pow(max(0, n.x), 2) * sstep(0.11, 0.04, s) * min(1, cf.w * 1.3) * (n.y < 0 ? 1.5 : 1)
            wS *= max(0.15, min(1, cs.w * 1.4))
            if cs.w < 0.4 { wT += 0.3 }
            let sum = max(1e-4, wS + wT + wF)
            var c = (SIMD3<Float>(cs.x, cs.y, cs.z) * wS + SIMD3<Float>(ct.x, ct.y, ct.z) * wT + SIMD3<Float>(cf.x, cf.y, cf.z) * wF) / sum
            c *= (0.95 + 0.05 * (1 - abs(n.y))) * fw.gain
            // keep the mesh's own lips and the skin round its eye
            let pe = SIMD3<Float>(s, p.y, abs(p.z))
            let keep = max(sstep(0.05, 0.025, s), sstep(eye.w * 1.9, eye.w * 1.3, simd_length(pe - eyeC)))
            return c + (meshC - c) * keep
        }
        let pos = md.positions, nrm = md.normals, uv = md.uvs
        let tris = md.groups[0]
        var k = 0
        while k + 2 < tris.count {
            let i0 = Int(tris[k]), i1 = Int(tris[k + 1]), i2 = Int(tris[k + 2])
            k += 3
            let a = uv[i0] * SIMD2(Float(W), Float(H)), b = uv[i1] * SIMD2(Float(W), Float(H)), c = uv[i2] * SIMD2(Float(W), Float(H))
            let den = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
            if abs(den) < 1e-9 { continue }
            let x0 = max(0, Int(floor(min(a.x, b.x, c.x))) - 1), x1 = min(W - 1, Int(ceil(max(a.x, b.x, c.x))) + 1)
            let y0 = max(0, Int(floor(min(a.y, b.y, c.y))) - 1), y1 = min(H - 1, Int(ceil(max(a.y, b.y, c.y))) + 1)
            if x1 - x0 > 400 || y1 - y0 > 400 { continue }
            func toSH(_ q: SIMD3<Float>) -> SIMD3<Float> { SIMD3(0.5 - q.x, q.y, q.z) }
            let P0 = toSH(pos[i0]), P1 = toSH(pos[i1]), P2 = toSH(pos[i2])
            for py in y0...y1 {
                for px in x0...x1 {
                    let q = SIMD2<Float>(Float(px) + 0.5, Float(py) + 0.5)
                    let l0 = ((b.y - c.y) * (q.x - c.x) + (c.x - b.x) * (q.y - c.y)) / den
                    let l1 = ((c.y - a.y) * (q.x - c.x) + (a.x - c.x) * (q.y - c.y)) / den
                    let l2 = 1 - l0 - l1
                    let e: Float = -0.02
                    if l0 < e || l1 < e || l2 < e { continue }
                    let o4 = (py * W + px) * 4
                    let meshC = SIMD3<Float>(Float(base.px[o4]), Float(base.px[o4 + 1]), Float(base.px[o4 + 2])) / 255
                    let p = P0 * l0 + P1 * l1 + P2 * l2
                    let n = nrm[i0] * l0 + nrm[i1] * l1 + nrm[i2] * l2
                    let col = shade(p, n, meshC)
                    out[o4] = AQBitmap.byte(col.x); out[o4 + 1] = AQBitmap.byte(col.y); out[o4 + 2] = AQBitmap.byte(col.z); out[o4 + 3] = 255
                    done[py * W + px] = 1
                }
            }
        }
        // grow the baked texels into the atlas padding
        for _ in 0..<6 {
            var next = done
            for py in 1..<(H - 1) {
                for px in 1..<(W - 1) where done[py * W + px] == 0 {
                    var acc = SIMD3<Float>.zero, nAcc: Float = 0
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where done[(py + dy) * W + px + dx] != 0 {
                        let o4 = ((py + dy) * W + px + dx) * 4
                        acc += SIMD3(Float(out[o4]), Float(out[o4 + 1]), Float(out[o4 + 2])); nAcc += 1
                    }
                    if nAcc > 0 {
                        let o4 = (py * W + px) * 4
                        out[o4] = UInt8(acc.x / nAcc); out[o4 + 1] = UInt8(acc.y / nAcc); out[o4 + 2] = UInt8(acc.z / nAcc)
                        next[py * W + px] = 1
                    }
                }
            }
            done = next
        }
        return AQBitmap.image(width: W, height: H, rgba: out)
    }

    /// A patch of the ring body's right flank round the pectoral root, slightly proud of it, with the
    /// photo skin projected on it and an alpha that fades to its edge (C and D: the mesh is open there).
    static func flankPatch(_ info: FishAssetInfo, _ ex: PufferAssetExtras, _ o: FishOutline, sp: FishSpecies, hinge: SIMD2<Float>)
        -> (positions: [SIMD3<Float>], normals: [SIMD3<Float>], uvs: [SIMD2<Float>], indices: [UInt32], texture: CGImage?)? {
        guard let sImg = AquariumFishAssets.image("puffer", ex.skin.side), let tImg = AquariumFishAssets.image("puffer", ex.skin.top) else { return nil }
        let side = AquariumFishAssets.pixels(sImg), top = AquariumFishAssets.pixels(tImg)
        let bf = o.bodyFrac, pw = sp.sectionPow
        let s0 = hinge.x - 0.075, s1 = hinge.x + 0.06
        let th0: Float = 0.25 * .pi, th1: Float = 0.78 * .pi
        let NU = 28, NV = 22
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        for j in 0...NV {
            for i in 0...NU {
                let u = Float(i) / Float(NU), v = Float(j) / Float(NV)
                let sf = surface(o, pw, u: (s0 + (s1 - s0) * u) / bf, v: (th0 + (th1 - th0) * v) / (2 * .pi))
                pos.append(sf.p - sf.n * 0.004)   // tucked just under the mesh's skin: it shows only through the opening
                nrm.append(sf.n)
                uv.append(SIMD2(u, v))
            }
        }
        for j in 0..<NV { for i in 0..<NU {
            let a = UInt32(j * (NU + 1) + i), b = a + 1, c = a + UInt32(NU + 1), d = c + 1
            idx += [a, c, b, b, c, d]
        } }
        let S = 256
        var px = [UInt8](repeating: 0, count: S * S * 4)
        for y in 0..<S {
            for x in 0..<S {
                let u = (Float(x) + 0.5) / Float(S), v = (Float(y) + 0.5) / Float(S)
                let sf = surface(o, pw, u: (s0 + (s1 - s0) * u) / bf, v: (th0 + (th1 - th0) * v) / (2 * .pi))
                let p = sf.p, n = sf.n, s = sf.s
                let cs = FishPhotoSkin.sample(side, info.side.uv(s: s, h: p.y * 0.985, bodyFrac: bf))
                let ct = FishPhotoSkin.sample(top, info.top.uv(s: s, h: p.z * 0.985, bodyFrac: bf))
                let wT = pow(max(0, n.y), 3), wS = pow(abs(n.z), 3) + 1e-3
                let c = (SIMD3<Float>(cs.x, cs.y, cs.z) * wS + SIMD3<Float>(ct.x, ct.y, ct.z) * wT) / (wS + wT)
                // fade to the edge (an ellipse in the patch)
                let e = sqrt(pow((u - 0.5) * 2, 2) + pow((v - 0.5) * 2, 2))
                let a: Float = 1; _ = e
                let o4 = (y * S + x) * 4
                px[o4] = AQBitmap.byte(c.x * a); px[o4 + 1] = AQBitmap.byte(c.y * a); px[o4 + 2] = AQBitmap.byte(c.z * a); px[o4 + 3] = AQBitmap.byte(a)
            }
        }
        return (pos, nrm, uv, idx, AQBitmap.image(width: S, height: S, rgba: px))
    }

    // MARK: fins and eyes

    /// A translucent rayed membrane: u = t along the base, v = r out to the free edge. Straight alpha
    /// premultiplied for the CGImage. `tint` shifts the membrane toward a skin colour (the fin bases).
    static func fin(rays: Int, size S: Int = 256, baseAlpha: Float = 0.62, tipAlpha: Float = 0.34, roundEdge: Bool = true,
                    membrane: SIMD3<Float> = SIMD3(0.80, 0.80, 0.73), seed: UInt32 = 31) -> CGImage? {
        var px = [UInt8](repeating: 0, count: S * S * 4)
        let rayCol = membrane * 1.12
        let baseCol = SIMD3<Float>(0.50, 0.46, 0.27)
        let nr = Float(max(1, rays))
        for y in 0..<S {
            let r = (Float(y) + 0.5) / Float(S)
            for x in 0..<S {
                let t = (Float(x) + 0.5) / Float(S)
                let ph = (t * nr).truncatingRemainder(dividingBy: 1)
                let dd = abs(ph - 0.5) * 2
                // the edge: soft, a faint scallop between rays, rounder toward the fin's ends
                let m = (roundEdge ? 1 - 0.1 * pow(abs(t * 2 - 1), 3) : 1) - 0.035 * pow(dd, 1.5)
                let edge = 1 - sstep(m - 0.1, m, r)
                let nz = 0.88 + AQNoise.fbm(t * 30, r * 12, octaves: 3, seed: seed) * 0.24
                var a = (baseAlpha + (tipAlpha - baseAlpha) * pow(r, 0.8)) * edge * nz
                var c = membrane * nz
                let fork = sstep(0.5, 0.7, r)
                let dist = min(abs(ph - 0.5 + fork * 0.14), abs(ph - 0.5 - fork * 0.14))
                let w = (0.11 - 0.04 * fork) * (1 - 0.3 * r)
                let ray = (1 - sstep(w * 0.45, w, dist)) * edge
                a += (min(1, a * 1.5 + 0.12) - a) * ray
                c += (rayCol - c) * ray * 0.8
                let base = 1 - sstep(0.02, 0.2, r)
                c = mix3(c, baseCol, base * 0.7)
                a += (0.6 - a) * base * edge
                let o = (y * S + x) * 4
                let aa = max(0, min(1, a))
                px[o] = AQBitmap.byte(c.x * aa); px[o + 1] = AQBitmap.byte(c.y * aa); px[o + 2] = AQBitmap.byte(c.z * aa)
                px[o + 3] = AQBitmap.byte(aa)
            }
        }
        return AQBitmap.image(width: S, height: S, rgba: px)
    }

    /// Roughness for the eyeball (same disc layout): wet and glossy over the iris, skin beyond.
    static func eyeRoughness(size S: Int = 128) -> CGImage? {
        var px = [UInt8](repeating: 255, count: S * S * 4)
        for y in 0..<S {
            for x in 0..<S {
                let dx = (Float(x) + 0.5) / Float(S) * 2 - 1, dy = (Float(y) + 0.5) / Float(S) * 2 - 1
                let r = 0.18 + 0.5 * sstep(0.33, 0.42, sqrt(dx * dx + dy * dy))
                let o = (y * S + x) * 4
                px[o] = AQBitmap.byte(r); px[o + 1] = AQBitmap.byte(r); px[o + 2] = AQBitmap.byte(r)
            }
        }
        return AQBitmap.dataImage(width: S, height: S, rgba: px)
    }

    /// The eyeball: a disc, the outward pole at the centre, the radius going to the far pole (rr = theta / pi).
    static func eye(size S: Int = 256, seed: UInt32 = 41) -> CGImage? {
        var px = [UInt8](repeating: 255, count: S * S * 4)
        let gold = SIMD3<Float>(0.97, 0.72, 0.24), goldHi = SIMD3<Float>(1.0, 0.9, 0.52)
        let rim = SIMD3<Float>(0.14, 0.10, 0.05), ball = SIMD3<Float>(0.62, 0.58, 0.38)
        for y in 0..<S {
            for x in 0..<S {
                let dx = (Float(x) + 0.5) / Float(S) * 2 - 1, dy = (Float(y) + 0.5) / Float(S) * 2 - 1
                let rr = sqrt(dx * dx + dy * dy), az = atan2(dy, dx)
                var c: SIMD3<Float>
                // (owner, round 4: a bigger pupil and a wider, brighter iris ring, so where it looks reads from the couch)
                let pupilR: Float = 0.2, irisR: Float = 0.355, rimR: Float = 0.39
                if rr < pupilR {
                    c = SIMD3(0.008, 0.009, 0.012)
                } else if rr < irisR {
                    let t = (rr - pupilR) / (irisR - pupilR)
                    let streak = pow(abs(sin(az * 23 + AQNoise.value(az * 8 + 4, t * 3, seed: seed) * 5)), 6)
                    var g = mix3(gold, goldHi, sstep(0.25, 0.6, t) * (1 - sstep(0.7, 1, t)))
                    g *= 0.82 + 0.3 * AQNoise.value(az * 14 + 10, t * 6, seed: seed &+ 1)
                    g *= 1 - 0.35 * streak
                    // a dark inner edge round the pupil, darker toward the outer rim, flecks
                    g *= 1 - 0.55 * (1 - sstep(0, 0.16, t)) - 0.45 * sstep(0.72, 1, t)
                    if AQNoise.hash(Int32(az * 30), Int32(t * 9), seed &+ 2) > 0.93 { g *= 0.55 }
                    c = g
                } else if rr < rimR + 0.05 {
                    c = mix3(rim, ball * 0.7, sstep(rimR - 0.01, rimR + 0.05, rr))
                } else {
                    c = ball * (0.7 + 0.4 * AQNoise.fbm(az * 7, rr * 22, octaves: 3, seed: seed &+ 3)) * (0.7 + 0.3 * sstep(0.38, 0.5, rr))
                }
                let o = (y * S + x) * 4
                px[o] = AQBitmap.byte(c.x); px[o + 1] = AQBitmap.byte(c.y); px[o + 2] = AQBitmap.byte(c.z)
            }
        }
        return AQBitmap.image(width: S, height: S, rgba: px)
    }
}
