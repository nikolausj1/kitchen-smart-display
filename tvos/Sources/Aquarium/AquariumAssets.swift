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
        guard let u = url(relative), let src = CGImageSourceCreateWithURL(u as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            print("Aquarium: asset missing: \(relative) (procedural fallback)")
            return nil
        }
        cache[relative] = img
        return img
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
