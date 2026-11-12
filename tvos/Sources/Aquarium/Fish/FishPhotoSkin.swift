import Foundation
import CoreGraphics
import simd

// Method B: the photoreal plates (side and top, generated and cut out by
// scripts/aquarium/gen_fish_assets.py) baked onto the ring body's UV layout. Every texel of the
// body texture is a point on the body surface; it takes its colour from the side plate (flanks
// and belly, both sides mirror the one photo) blended into the top plate where the surface faces
// up (the back). Done once per species at build time, on the CPU.

enum FishPhotoSkin {
    /// Bilinear sample of straight-alpha RGBA8 pixels at a normalised coordinate (v down).
    @inline(__always) static func sample(_ img: (w: Int, h: Int, px: [UInt8]), _ uv: SIMD2<Float>) -> SIMD4<Float> {
        let x = uv.x * Float(img.w) - 0.5, y = uv.y * Float(img.h) - 0.5
        let x0 = Int(floor(x)), y0 = Int(floor(y))
        let fx = x - Float(x0), fy = y - Float(y0)
        func at(_ xi: Int, _ yi: Int) -> SIMD4<Float> {
            let cx = max(0, min(img.w - 1, xi)), cy = max(0, min(img.h - 1, yi))
            let o = (cy * img.w + cx) * 4
            return SIMD4(Float(img.px[o]), Float(img.px[o + 1]), Float(img.px[o + 2]), Float(img.px[o + 3])) / 255
        }
        let a = at(x0, y0), b = at(x0 + 1, y0), c = at(x0, y0 + 1), d = at(x0 + 1, y0 + 1)
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    static func bakeBody(_ info: FishAssetInfo, _ o: FishOutline, sp: FishSpecies, side: CGImage, top: CGImage,
                         width W: Int = 1024, height H: Int = 512) -> CGImage? {
        let sp1 = AquariumFishAssets.pixels(side), tp = AquariumFishAssets.pixels(top)
        let bf = o.bodyFrac, pw = sp.sectionPow
        var px = [UInt8](repeating: 255, count: W * H * 4)
        func section(_ s: Float, _ th: Float) -> SIMD2<Float> {
            let c = cos(th), sn = sin(th)
            let y = c >= 0 ? o.top(s) * pow(c, pw.x) : -o.bottom(s) * pow(-c, pw.y)
            let z = o.width(s) * (sn >= 0 ? 1 : -1) * pow(abs(sn), pw.z)
            return SIMD2(y, z)
        }
        for py in 0..<H {
            let v = (Float(py) + 0.5) / Float(H)
            let th = v * 2 * .pi
            for pxx in 0..<W {
                let u = (Float(pxx) + 0.5) / Float(W)
                let s = max(0.002, u * bf)
                let p = section(s, th)
                let p1 = section(s, th + 0.02), p0 = section(s, th - 0.02)
                let tg = p1 - p0
                var ny = tg.y      // outward normal of the (y, z) loop: the tangent turned a quarter
                let nz = -tg.x
                let l = max(1e-6, sqrt(ny * ny + nz * nz)); ny /= l
                // side plate: pull slightly inside the silhouette near the top and bottom edges
                let fw = flankWarp(s: s, h: p.x, z: p.y, seed: 7)   // the left flank differs (one photo, mirrored)
                let hs = (p.x + fw.dh) * 0.965   // section() gives (y, z)
                let cs = sample(sp1, info.side.uv(s: min(bf, max(0.002, s + fw.ds)), h: hs, bodyFrac: bf))
                let ct = sample(tp, info.top.uv(s: s, h: p.y * 0.97, bodyFrac: bf))
                var wTop = sstep(0.45, 0.9, ny) * min(1, ct.w * 1.2)
                if cs.w < 0.5 { wTop = max(wTop, 1 - cs.w * 2) }
                let cside = SIMD3<Float>(cs.x, cs.y, cs.z), ctop = SIMD3<Float>(ct.x, ct.y, ct.z)
                var c: SIMD3<Float> = cside * (1 - wTop) + ctop * wTop
                // the plates are lit flat; keep them, but darken the very top and bottom a touch (the bake
                // otherwise looks cut out)
                c *= (0.94 + 0.06 * (1 - abs(ny))) * fw.gain
                let oo = (py * W + pxx) * 4
                px[oo] = AQBitmap.byte(c.x); px[oo + 1] = AQBitmap.byte(c.y); px[oo + 2] = AQBitmap.byte(c.z)
            }
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }

    @inline(__always) static func sstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }

    /// The plate as a texture for fins: straight alpha premultiplied as CGImage expects (SceneKit then
    /// uses the photo's own matte as the fin's translucency).
    static func finPlate(_ img: CGImage, alphaGain: Float = 1.0) -> CGImage? {
        let p = AquariumFishAssets.pixels(img)
        var out = [UInt8](repeating: 0, count: p.px.count)
        for i in stride(from: 0, to: p.px.count, by: 4) {
            let a = min(1, Float(p.px[i + 3]) / 255 * alphaGain)
            out[i] = AQBitmap.byte(Float(p.px[i]) / 255 * a)
            out[i + 1] = AQBitmap.byte(Float(p.px[i + 1]) / 255 * a)
            out[i + 2] = AQBitmap.byte(Float(p.px[i + 2]) / 255 * a)
            out[i + 3] = AQBitmap.byte(a)
        }
        return AQBitmap.image(width: p.w, height: p.h, rgba: out)
    }

    // MARK: the two flanks

    /// Both flanks of a photo skin come from one photo, mirrored. The fish's left flank (z < 0) samples
    /// it through a gentle warp (a few millimetres on the real fish, so the pattern's shapes differ while
    /// the stripe, bars and zones stay where they belong) with its own fine mottle, so the two sides differ
    /// the way a real fish's do. Returns the offsets (TL) to add to (s, h) and a brightness gain.
    @inline(__always) static func flankWarp(s: Float, h: Float, z: Float, seed: UInt32) -> (ds: Float, dh: Float, gain: Float) {
        let w = sstep(0.0015, -0.008, z)                     // 0 on the right flank and the back, 1 on the left
        let n1 = AQNoise.fbm(s * 11 + 3.1, h * 11 + 0.7, octaves: 2, seed: seed) - 0.5
        let n2 = AQNoise.fbm(s * 11 + 9.4, h * 11 + 5.2, octaves: 2, seed: seed &+ 1) - 0.5
        let n3 = AQNoise.fbm(s * 26 + 1.3, h * 26 + 7.9, octaves: 2, seed: seed &+ (w > 0.5 ? 2 : 3)) - 0.5
        // the right flank gets its own (weaker) mottle too, so neither side reads as the flat photo
        return (0.016 * n1 * w, 0.010 * n2 * w, 1 + (0.05 + 0.05 * w) * n3)
    }

    // MARK: method D (the generated mesh with the photo skin)

    /// The side and top plates projected onto the mesh (as method B projects them onto the ring body) and
    /// baked into the mesh's own UV atlas: every body triangle is rasterised in UV space with its
    /// interpolated position and normal. The mesh's own texture stays on the snout (s < `keepNose`) and
    /// round the eye (`keepEye`: s, h, |z|, radius) and in the atlas padding, which is grown from the baked
    /// texels so island edges do not seam. The left flank is varied (`flankWarp`). The puffer's
    /// three-plate version is PufferSkin.photoOnMesh.
    static func photoOnMesh(_ info: FishAssetInfo, _ md: FishMeshData, meshAlbedo: CGImage, side sImg: CGImage, top tImg: CGImage,
                            keepNose: Float, keepEye: SIMD4<Float>, seed: UInt32) -> CGImage? {
        guard !md.groups.isEmpty else { return nil }
        let side = AquariumFishAssets.pixels(sImg), top = AquariumFishAssets.pixels(tImg)
        let base = AquariumFishAssets.pixels(meshAlbedo)
        let W = base.w, H = base.h
        let bf = info.bodyFrac
        let o = FishOutline(info)
        var out = base.px
        var done = [UInt8](repeating: 0, count: W * H)
        let eyeC = SIMD3<Float>(keepEye.x, keepEye.y, keepEye.z)
        func shade(_ p: SIMD3<Float>, _ nIn: SIMD3<Float>, _ meshC: SIMD3<Float>) -> SIMD3<Float> {
            let n = simd_normalize(nIn)
            let fw = flankWarp(s: p.x, h: p.y, z: p.z, seed: seed)
            let s = min(bf, max(0.002, p.x + fw.ds))
            let inset: Float = 0.975 - 0.02 * (1 - abs(n.z))
            var hs = (p.y + fw.dh) * inset
            if p.y < 0 { hs = max(hs, -o.bottom(s) * 0.85) }
            let cs = sample(side, info.side.uv(s: s, h: hs, bodyFrac: bf))
            let ct = sample(top, info.top.uv(s: s, h: p.z * 0.97, bodyFrac: bf))
            var wS = pow(abs(n.z), 2) + pow(max(0, -n.y), 3) * 0.8
            var wT = pow(max(0, n.y), 2.5) * min(1, ct.w * 1.3)
            wS *= max(0.15, min(1, cs.w * 1.4))
            if cs.w < 0.4 { wT += 0.3 }
            let sum = max(1e-4, wS + wT)
            var c = (SIMD3<Float>(cs.x, cs.y, cs.z) * wS + SIMD3<Float>(ct.x, ct.y, ct.z) * wT) / sum
            c *= (0.95 + 0.05 * (1 - abs(n.y))) * fw.gain
            let pe = SIMD3<Float>(p.x, p.y, abs(p.z))
            let keep = max(sstep(keepNose, keepNose * 0.6, p.x), sstep(keepEye.w * 1.9, keepEye.w * 1.3, simd_length(pe - eyeC)))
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
            if x1 - x0 > 600 || y1 - y0 > 600 { continue }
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
                    let col = shade(P0 * l0 + P1 * l1 + P2 * l2, nrm[i0] * l0 + nrm[i1] * l1 + nrm[i2] * l2, meshC)
                    out[o4] = AQBitmap.byte(col.x); out[o4 + 1] = AQBitmap.byte(col.y); out[o4 + 2] = AQBitmap.byte(col.z); out[o4 + 3] = 255
                    done[py * W + px] = 1
                }
            }
        }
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
}
