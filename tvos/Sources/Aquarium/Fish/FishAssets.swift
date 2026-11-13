import Foundation
import SceneKit
import CoreGraphics
import ImageIO
import simd

// Shipped fish assets (tvos/Resources/Aquarium/fish/<species>/), produced from art-src by
// scripts/aquarium/pack_fish_assets.py. Works on both platforms: the Mac render tool sets
// `AquariumFishAssets.baseURL` to the resource folder on disk; the app sets it to
// `Bundle.main.resourceURL/.../Aquarium/fish` (or leaves it nil to search the main bundle).

/// One station of the body outline, in total-length units (nose s = 0, tail tip s = 1).
public struct FishOutlineStation: Codable {
    public var s: Float
    public var upper: Float
    public var lower: Float
    public var half: Float
}

/// Where the fish sits in a photo plate (pixels of the shipped image).
public struct FishPlate: Codable {
    public var image: String
    public var width: Float
    public var height: Float
    public var noseX: Float
    public var noseY: Float
    public var tailBaseX: Float
    public var tailBaseY: Float
    public var tipX: Float

    /// Pixels per unit of total length.
    public var pxPerTL: Float { tipX - noseX }
    /// Image position (pixels) of model point (s along the body, h up from the nose to tail-base axis).
    public func pixel(s: Float, h: Float, bodyFrac: Float) -> SIMD2<Float> {
        let t = s / bodyFrac
        let axisY = noseY + (tailBaseY - noseY) * t
        return SIMD2(noseX + s * pxPerTL, axisY - h * pxPerTL)
    }
    /// Normalised texture coordinate (0...1, v down) of a model point.
    public func uv(s: Float, h: Float, bodyFrac: Float) -> SIMD2<Float> {
        let p = pixel(s: s, h: h, bodyFrac: bodyFrac)
        return SIMD2(p.x / width, p.y / height)
    }
}

public struct FishMeshInfo: Codable {
    public var file: String
    public var albedo: String
    public var normal: String
    public var orm: String
    public var hinge: [Float]?
    public var pecRestAngle: Float
    public var groups: [Int]
    /// Round 3: an RGBA fin texture with soft edges (the gourami), drawn by the median fins instead of `albedo`.
    public var finAlbedo: String?
    /// Round 4: the painted eye measured on the mesh (scripts/aquarium/measure_mesh_eye.py): s, h, |z| of the surface
    /// at the pupil, iris radius (total-length units). A built eye that moves is laid over it.
    public var eye: [Float]?
    /// Round 4: the cheaper level of detail for the `.appleTV` preset (its own decimation and atlas).
    public var tv: FishMeshTV?
}

/// fish.json
/// Round 4: a cheaper mesh and atlas of the same fish (`Quality.fishLOD` 1).
public struct FishMeshTV: Codable {
    public var file: String
    public var albedo: String
    public var normal: String?
    public var groups: [Int]
    public var hinge: [Float]?
    public var pecRestAngle: Float?
    public var eye: [Float]?
    /// Second pass: the TV level's soft-rimmed fin texture.
    public var finAlbedo: String?
}

public struct FishAssetInfo: Codable {
    public var species: String
    public var bodyFrac: Float
    public var outline: [FishOutlineStation]
    public var side: FishPlate
    public var top: FishPlate
    public var mesh: FishMeshInfo?
}

/// A normalised mesh (nose +X, length 1) split into body, median fins, pectoral fins.
public struct FishMeshData {
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    public var uvs: [SIMD2<Float>]
    /// Triangle index lists: [body, median fins, pectorals].
    public var groups: [[UInt32]]
}

public enum AquariumFishAssets {
    /// Folder that holds one subfolder per species. Nil: look in the main bundle.
    public static var baseURL: URL?

    private static var infoCache: [String: FishAssetInfo] = [:]
    private static var imageCache: [String: CGImage] = [:]
    private static let lock = NSLock()

    static func url(_ species: String, _ file: String) -> URL? {
        if let b = baseURL { return b.appendingPathComponent(species).appendingPathComponent(file) }
        let name = (file as NSString).deletingPathExtension, ext = (file as NSString).pathExtension
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Aquarium/fish/\(species)")
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "fish/\(species)")
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }

    public static func info(_ species: String) -> FishAssetInfo? {
        lock.lock(); defer { lock.unlock() }
        if let i = infoCache[species] { return i }
        guard let u = url(species, "fish.json"), let d = try? Data(contentsOf: u),
              let i = try? JSONDecoder().decode(FishAssetInfo.self, from: d) else { return nil }
        infoCache[species] = i
        return i
    }

    public static func image(_ species: String, _ file: String) -> CGImage? {
        let key = species + "/" + file
        lock.lock(); defer { lock.unlock() }
        if let i = imageCache[key] { return i }
        // round 4 (edges, memory): decoded through the shared loader, capped at the preset's texture size
        guard let u = url(species, file), let img = AquariumAssets.decode(u) else { return nil }
        imageCache[key] = img
        return img
    }

    /// RGBA8 pixels of an image (straight alpha), for CPU sampling.
    static func pixels(_ img: CGImage) -> (w: Int, h: Int, px: [UInt8]) {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        px.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        // un-premultiply
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Int(px[i + 3])
            if a > 0 && a < 255 {
                px[i] = UInt8(min(255, Int(px[i]) * 255 / a))
                px[i + 1] = UInt8(min(255, Int(px[i + 1]) * 255 / a))
                px[i + 2] = UInt8(min(255, Int(px[i + 2]) * 255 / a))
            }
        }
        return (w, h, px)
    }

    public static func mesh(_ species: String, file: String? = nil) -> FishMeshData? {
        guard let inf = info(species)?.mesh, let u = url(species, file ?? inf.file), let d = try? Data(contentsOf: u), d.count > 16 else { return nil }
        return d.withUnsafeBytes { raw -> FishMeshData? in
            func u32(_ o: Int) -> Int { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))) }
            guard raw.count > 16, raw[0] == 65, raw[1] == 81, raw[2] == 70, raw[3] == 77 else { return nil }
            let n = u32(8), g = u32(12)
            var counts = [Int](); for i in 0..<g { counts.append(u32(16 + 4 * i)) }
            var o = 16 + 4 * g
            guard raw.count >= o + n * 32 + counts.reduce(0, +) * 4 else { return nil }
            var p = [SIMD3<Float>](), nm = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            p.reserveCapacity(n); nm.reserveCapacity(n); uv.reserveCapacity(n)
            for _ in 0..<n {
                var f = [Float](repeating: 0, count: 8)
                for k in 0..<8 { f[k] = raw.loadUnaligned(fromByteOffset: o + 4 * k, as: Float.self) }
                p.append(SIMD3(f[0], f[1], f[2])); nm.append(SIMD3(f[3], f[4], f[5])); uv.append(SIMD2(f[6], f[7]))
                o += 32
            }
            var groups = [[UInt32]]()
            for c in counts {
                var idx = [UInt32](repeating: 0, count: c)
                for k in 0..<c { idx[k] = raw.loadUnaligned(fromByteOffset: o + 4 * k, as: UInt32.self) }
                o += 4 * c
                groups.append(idx)
            }
            return FishMeshData(positions: p, normals: nm, uvs: uv, groups: groups)
        }
    }
}

/// Monotone cubic interpolation of the outline (never overshoots), as in KSK's monotoneCurve.
public struct FishOutline {
    public let s: [Float]
    public let upper: [Float]
    public let lower: [Float]
    public let half: [Float]
    public let bodyFrac: Float

    public init(_ info: FishAssetInfo) {
        s = info.outline.map { $0.s }
        upper = info.outline.map { $0.upper }
        lower = info.outline.map { $0.lower }
        half = info.outline.map { $0.half }
        bodyFrac = info.bodyFrac
    }

    private func eval(_ ys: [Float], _ x: Float) -> Float {
        let n = s.count
        if x <= s[0] { return ys[0] }
        if x >= s[n - 1] { return ys[n - 1] }
        var i = 0
        while i < n - 2 && s[i + 1] < x { i += 1 }
        let h = s[i + 1] - s[i]
        func slope(_ k: Int) -> Float {
            if k == 0 { return (ys[1] - ys[0]) / (s[1] - s[0]) }
            if k == n - 1 { return (ys[n - 1] - ys[n - 2]) / (s[n - 1] - s[n - 2]) }
            let a = (ys[k] - ys[k - 1]) / (s[k] - s[k - 1]), b = (ys[k + 1] - ys[k]) / (s[k + 1] - s[k])
            return a * b <= 0 ? 0 : (a + b) / 2
        }
        let m0 = slope(i), m1 = slope(i + 1)
        let t = (x - s[i]) / h, t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * m0 + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * m1
    }

    public func top(_ x: Float) -> Float { eval(upper, x) }
    public func bottom(_ x: Float) -> Float { eval(lower, x) }
    public func width(_ x: Float) -> Float { eval(half, x) }
}
