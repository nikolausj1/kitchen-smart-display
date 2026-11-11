import Foundation
import SceneKit
import simd

/// PLACEHOLDERS, lighting references only: three plain rounded river stones and one 18% grey test
/// sphere resting on the sand. Delete this file's use in AquariumScene once the hardscape exists.
final class AquariumPlaceholders {
    let node = SCNNode()
    /// (x, z, footprint radius) for the sand's contact darkening.
    private(set) var contacts: [(x: Float, z: Float, r: Float)] = []
    /// centre (x, z only), radii, yaw. Read by the sleeve's collision proxy (Sleeve/AquariumSleeveLanding.swift).
    private(set) var stones: [(SIMD3<Float>, SIMD3<Float>, Float)] = []
    let seed: UInt32
    /// The test sphere, once built: centre (true cm) and radius.
    private(set) var sphere: (center: SIMD3<Float>, radius: Float) = (.zero, 0)

    init(random: AquariumRandom) {
        var r = random.fork("placeholders")
        seed = UInt32(truncatingIfNeeded: r.next())
        node.name = "PLACEHOLDER_lightingReferences"
        stones = [
            (SIMD3(-34, 0, -20), SIMD3(8.5, 4.6, 6.2), 0.4),
            (SIMD3(-21, 0, -27), SIMD3(5.0, 3.2, 4.0), -0.7),
            (SIMD3(38, 0, -33), SIMD3(10.5, 6.0, 7.5), 1.1)
        ]
        for s in stones { contacts.append((s.0.x, s.0.z, max(s.1.x, s.1.z) * 0.95)) }
        contacts.append((12, -13, 5.2))
    }

    func build(sandHeight: (Float, Float) -> Float, medium: AquariumMedium) {
        let stoneTex = AquariumPlaceholders.stoneTexture(seed: seed)
        for (i, s) in stones.enumerated() {
            let geo = pebble(radii: s.1, seed: seed &+ UInt32(i) &* 17)
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = stoneTex
            m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
            m.diffuse.mipFilter = .linear
            let tints: [AQColor] = [.aq(0.62, 0.58, 0.53), .aq(0.50, 0.50, 0.49), .aq(0.66, 0.60, 0.52)]
            m.multiply.contents = tints[i % tints.count]
            m.roughness.contents = NSNumber(value: 0.62)
            m.metalness.contents = NSNumber(value: 0)
            medium.apply(to: m)
            geo.materials = [m]
            let n = SCNNode(geometry: geo)
            n.name = "PLACEHOLDER_stone\(i)"
            let y = sandHeight(s.0.x, s.0.z) + s.1.y * 0.5
            n.simdPosition = SIMD3(s.0.x, y, s.0.z)
            n.simdEulerAngles = SIMD3(0, s.2, 0.05 * Float(i))
            node.addChildNode(n)
        }
        let sphere = SCNSphere(radius: 5)
        sphere.segmentCount = 96
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.aq(0.46, 0.46, 0.46)   // about 18% linear reflectance
        m.roughness.contents = NSNumber(value: 0.42)
        m.metalness.contents = NSNumber(value: 0)
        medium.apply(to: m)
        sphere.materials = [m]
        let sn = SCNNode(geometry: sphere)
        sn.name = "PLACEHOLDER_testSphere"
        sn.simdPosition = SIMD3(12, sandHeight(12, -13) + 4.6, -13)
        self.sphere = (sn.simdPosition, 5)
        node.addChildNode(sn)
    }

    /// A smooth river stone: an ellipsoid, flattened underneath, gently lumpy.
    /// The pebble's lump factor for a unit-sphere direction (shared with the sleeve's distance field).
    static func lump(_ d: SIMD3<Float>, seed: UInt32) -> Float {
        1 + 0.07 * (AQNoise.fbm(d.x * 1.3 + 5, d.y * 1.3 + d.z * 1.1, octaves: 3, seed: seed) - 0.5)
    }

    private func pebble(radii: SIMD3<Float>, seed: UInt32) -> SCNGeometry {
        let seg = 64, rings = 40
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        for j in 0...rings {
            let v = Float(j) / Float(rings)
            let th = v * Float.pi
            for i in 0...seg {
                let u = Float(i) / Float(seg)
                let ph = u * 2 * Float.pi
                var d = SIMD3<Float>(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
                d *= AquariumPlaceholders.lump(d, seed: seed)
                var p = d * radii
                if p.y < 0 { let u = min(1, -p.y / radii.y); p.y *= 1 - 0.42 * u * u * (3 - 2 * u) }   // flatter underneath
                pos.append(p)
                uv.append(SIMD2(u * 3, v * 1.5))
            }
        }
        for j in 0..<rings {
            for i in 0..<seg {
                let a = UInt32(j * (seg + 1) + i), b = a + 1, c = a + UInt32(seg + 1), d = c + 1
                idx += [a, b, c, b, d, c]
            }
        }
        // weld the seam for normals by averaging the duplicated column
        var nrm = AQGeometry.normals(pos, idx)
        for j in 0...rings {
            let a = j * (seg + 1), b = a + seg
            let n = simd_normalize(nrm[a] + nrm[b]); nrm[a] = n; nrm[b] = n
        }
        return SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)],
                           elements: [AQGeometry.element(idx)])
    }

    /// Fine-grained stone: mottled grey-brown with darker and lighter specks. Tileable.
    static func stoneTexture(seed: UInt32) -> CGImage? {
        let N = 512
        var px = [UInt8](repeating: 255, count: N * N * 4)
        for y in 0..<N {
            for x in 0..<N {
                let u = Float(x) / Float(N) * 8, v = Float(y) / Float(N) * 8
                let m = AQNoise.fbm(u, v, octaves: 4, seed: seed, period: 8)
                let sp = AQNoise.value(Float(x) * 0.5, Float(y) * 0.5, seed: seed &+ 5, period: Int32(N / 2))
                var k = 0.78 + (m - 0.5) * 0.35
                if sp > 0.88 { k *= 0.6 } else if sp < 0.08 { k *= 1.18 }
                let o = (y * N + x) * 4
                px[o] = AQBitmap.byte(k); px[o + 1] = AQBitmap.byte(k * 0.97); px[o + 2] = AQBitmap.byte(k * 0.93)
            }
        }
        return AQBitmap.image(width: N, height: N, rgba: px)
    }
}
