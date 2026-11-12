import Foundation
import SceneKit
import simd

/// A packed generated mesh for a bottom-crew animal (`Resources/Aquarium/creatures/<name>/`, made by
/// `scripts/aquarium/pack_creature_assets.py`): vertices in the animal's rig space with two part labels and a
/// blend weight each, the 1024 albedo, and `rig.json` (fitted claw axes, widths, the shell's mean colour).
struct CreatureAsset {
    var pos: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = []
    var lab: [SIMD2<UInt8>] = [], w: [Float] = []
    var idx: [UInt32] = []
    var rig: [String: Any] = [:]
    var albedo: CGImage?

    static func load(_ name: String) -> CreatureAsset? {
        guard let u = AquariumAssets.url("creatures/\(name)/mesh.bin"), let d = try? Data(contentsOf: u), d.count > 12 else {
            print("Aquarium: creature asset missing: \(name) (procedural build)")
            return nil
        }
        var a = CreatureAsset()
        let ok: Bool = d.withUnsafeBytes { raw -> Bool in
            guard raw.count > 12, raw.load(fromByteOffset: 0, as: UInt32.self) == 0x3154_5243 else { return false }   // "CRT1"
            let n = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)), ni = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            guard raw.count >= 12 + n * 40 + ni * 4 else { return false }
            a.pos.reserveCapacity(n)
            for i in 0..<n {
                let o = 12 + i * 40
                func f(_ k: Int) -> Float { raw.loadUnaligned(fromByteOffset: o + k * 4, as: Float.self) }
                a.pos.append(SIMD3(f(0), f(1), f(2))); a.nrm.append(SIMD3(f(3), f(4), f(5)))
                a.uv.append(SIMD2(f(6), 1 - f(7)))
                a.lab.append(SIMD2(raw[o + 32], raw[o + 33])); a.w.append(f(9))
            }
            let io = 12 + n * 40
            a.idx = (0..<ni).map { raw.loadUnaligned(fromByteOffset: io + $0 * 4, as: UInt32.self) }
            return true
        }
        guard ok else { print("Aquarium: creature asset unreadable: \(name)"); return nil }
        if let ju = AquariumAssets.url("creatures/\(name)/rig.json"), let jd = try? Data(contentsOf: ju),
           let j = try? JSONSerialization.jsonObject(with: jd) as? [String: Any] { a.rig = j }
        a.albedo = AquariumAssets.image("creatures/\(name)/albedo.jpg")
        return a
    }

    func vec(_ v: Any?) -> SIMD3<Float>? {
        guard let a = v as? [Double], a.count >= 3 else { return nil }
        return SIMD3(Float(a[0]), Float(a[1]), Float(a[2]))
    }
    func num(_ k: String) -> Float? { (rig[k] as? Double).map { Float($0) } }
    /// sRGB colour from rig.json, linearised for vertex colours.
    func color(_ k: String) -> SIMD4<Float>? {
        guard let c = vec(rig[k]) else { return nil }
        return SIMD4(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2), 1)
    }
}

extension CreatureMesh {
    /// Appends a packed generated mesh into the first element (white vertex colour: the texture carries it), binding
    /// each part label through `bones` (label -> bone index).
    mutating func addImported(_ a: CreatureAsset, bones: (Int) -> Int) {
        let base = UInt32(pos.count)
        for i in a.pos.indices {
            pos.append(a.pos[i]); nrm.append(a.nrm[i]); uv.append(a.uv[i]); col.append(SIMD4(1, 1, 1, 1))
            let l = a.lab[i]
            bi.append(SIMD2(UInt16(bones(Int(l.x))), UInt16(bones(Int(l.y))))); bw.append(SIMD2(1 - a.w[i], a.w[i]))
        }
        idx += a.idx.map { $0 + base }
    }
}
