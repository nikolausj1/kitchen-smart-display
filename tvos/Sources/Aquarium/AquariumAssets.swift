import Foundation
import CoreGraphics
import ImageIO

/// Shipped Aquarium assets (`tvos/Resources/Aquarium/...`). The tvOS app carries the folder as a folder
/// reference (`Bundle.main.resourceURL/Aquarium/...`); the Mac render tool adds the source folder to
/// `searchPaths`. Every consumer has a procedural fallback, so a missing file never breaks the scene.
public enum AquariumAssets {
    /// Extra folders that contain the `Aquarium` resource folder's contents (set by the render tool).
    public static var searchPaths: [URL] = []
    private static var cache: [String: CGImage] = [:]
    private static let lock = NSLock()

    static func url(_ relative: String) -> URL? {
        var roots = searchPaths
        if let r = Bundle.main.resourceURL { roots.append(r.appendingPathComponent("Aquarium")) }
        for r in roots {
            let u = r.appendingPathComponent(relative)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// A texture by path relative to the Aquarium folder, e.g. "textures/wood_albedo.jpg". Cached.
    public static func image(_ relative: String) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[relative] { return c }
        guard let u = url(relative), let img = decode(u) else {
            print("Aquarium: asset missing: \(relative) (procedural fallback)")
            return nil
        }
        cache[relative] = img
        return img
    }

    /// Round 4 (memory): the longest side any shipped texture is decoded at (0: as authored). The TV preset sets
    /// 1024 (`Quality.maxTextureSize`, applied by `AquariumStage.assemble` before anything loads): at 1080p no
    /// animal or stone is big enough on screen to reach a 2048 map's top mip, and each 2048 RGBA map costs about
    /// 21 MB on the GPU plus the decoded copy SceneKit keeps of a CGImage. Set it before the first load (cached).
    public static var maxTextureSize = 0

    /// Decode an image file, downsampled (filtered) to `maxTextureSize` if it is larger. Every texture loader
    /// goes through here (this file's `image`, `AquariumFishAssets.image`).
    public static func decode(_ u: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        if maxTextureSize > 0, let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
           max(w, h) > maxTextureSize {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxTextureSize,
                                         kCGImageSourceCreateThumbnailWithTransform: false,
                                         kCGImageSourceShouldCacheImmediately: true]
            if let t = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { return t }
        }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// RGBA8 pixels of an image (for CPU sampling, e.g. leaf alpha).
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
        return (w, h, px)
    }
}
