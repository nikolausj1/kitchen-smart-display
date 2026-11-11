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
                let hs = p.x * 0.965   // section() gives (y, z)
                let cs = sample(sp1, info.side.uv(s: s, h: hs, bodyFrac: bf))
                let ct = sample(tp, info.top.uv(s: s, h: p.y * 0.97, bodyFrac: bf))
                var wTop = sstep(0.45, 0.9, ny) * min(1, ct.w * 1.2)
                if cs.w < 0.5 { wTop = max(wTop, 1 - cs.w * 2) }
                let cside = SIMD3<Float>(cs.x, cs.y, cs.z), ctop = SIMD3<Float>(ct.x, ct.y, ct.z)
                var c: SIMD3<Float> = cside * (1 - wTop) + ctop * wTop
                // the plates are lit flat; keep them, but darken the very top and bottom a touch (the bake
                // otherwise looks cut out)
                c *= 0.94 + 0.06 * (1 - abs(ny))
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
}
