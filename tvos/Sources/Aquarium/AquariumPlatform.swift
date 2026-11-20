import Foundation
import SceneKit
import CoreGraphics

// Platform glue for the Aquarium scene code. Everything in Sources/Aquarium
// compiles for tvOS (inside the app target) and for macOS (the
// aquarium-render look-development tool, see tvos/Package.swift). All AppKit
// and UIKit use stays behind these typealiases.

#if os(macOS)
import AppKit
public typealias AQColor = NSColor
public typealias AQImage = NSImage
#else
import UIKit
public typealias AQColor = UIColor
public typealias AQImage = UIImage
#endif

extension AQColor {
    /// Linear-ish convenience: components 0...1 in the sRGB space SceneKit expects for material colours.
    static func aq(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> AQColor {
        AQColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }
}

/// Small helpers for building SceneKit geometry from Float arrays without
/// touching SCNVector3 (whose component type differs between macOS and tvOS).
enum AQGeometry {
    static func source(_ v: [SIMD3<Float>], _ semantic: SCNGeometrySource.Semantic) -> SCNGeometrySource {
        var flat = [Float](); flat.reserveCapacity(v.count * 3)
        for p in v { flat.append(p.x); flat.append(p.y); flat.append(p.z) }
        let data = flat.withUnsafeBufferPointer { Data(buffer: $0) }
        return SCNGeometrySource(data: data, semantic: semantic, vectorCount: v.count, usesFloatComponents: true,
                                 componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
    }

    static func source(_ v: [SIMD2<Float>], _ semantic: SCNGeometrySource.Semantic = .texcoord) -> SCNGeometrySource {
        var flat = [Float](); flat.reserveCapacity(v.count * 2)
        for p in v { flat.append(p.x); flat.append(p.y) }
        let data = flat.withUnsafeBufferPointer { Data(buffer: $0) }
        return SCNGeometrySource(data: data, semantic: semantic, vectorCount: v.count, usesFloatComponents: true,
                                 componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
    }

    static func colors(_ v: [SIMD4<Float>]) -> SCNGeometrySource {
        var flat = [Float](); flat.reserveCapacity(v.count * 4)
        for p in v { flat.append(p.x); flat.append(p.y); flat.append(p.z); flat.append(p.w) }
        let data = flat.withUnsafeBufferPointer { Data(buffer: $0) }
        return SCNGeometrySource(data: data, semantic: .color, vectorCount: v.count, usesFloatComponents: true,
                                 componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    }

    static func element(_ idx: [UInt32]) -> SCNGeometryElement {
        SCNGeometryElement(indices: idx, primitiveType: .triangles)
    }

    /// Smooth per-vertex normals for an indexed triangle mesh.
    static func normals(_ p: [SIMD3<Float>], _ idx: [UInt32]) -> [SIMD3<Float>] {
        var n = [SIMD3<Float>](repeating: .zero, count: p.count)
        var i = 0
        while i + 2 < idx.count {
            let a = Int(idx[i]), b = Int(idx[i + 1]), c = Int(idx[i + 2])
            let f = simd_cross(p[b] - p[a], p[c] - p[a])
            n[a] += f; n[b] += f; n[c] += f
            i += 3
        }
        return n.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3<Float>(0, 1, 0) }
    }
}

/// RGBA8 pixel buffer to CGImage, used for every procedural texture.
enum AQBitmap {
    static func image(width: Int, height: Int, rgba: [UInt8]) -> CGImage? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Non-colour data (normal maps): no colour management.
    static func dataImage(width: Int, height: Int, rgba: [UInt8]) -> CGImage? {
        let cs = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    @inline(__always) static func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
}

/// Which box this is (overnight render pass): the Apple TV 4K (4th generation) and later get the costlier preset
/// choices that cannot change at runtime (the caustic texture size, the mote count). Same test as the app's
/// `AquariumHost.firstLaunchTier`: `AppleTV14,x` (A15) and older are the old box; anything that is not an Apple TV
/// (the simulator, the Mac tool) counts as newer.
enum AQDevice {
    static let isNewerAppleTV: Bool = {
        if ProcessInfo.processInfo.environment["AQ_OLD_BOX"] == "1" { return false }
        var u = utsname(); uname(&u)
        let id = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard id.hasPrefix("AppleTV"), let major = Int(id.dropFirst(7).split(separator: ",").first ?? "") else { return true }
        return major > 14
    }()
}
