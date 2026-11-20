import Foundation
import SceneKit
import simd

// The hero fish's files (overnight build, worker "heroes"): `Resources/Aquarium/fish/<id>/mesh.bin` ("HRO1") and
// `rig.json`, written by `scripts/aquarium/gen_heroes.py` (meshes, rigs and textures built entirely in code, no
// Blender and no downloaded models). A part is a triangle mesh in the animal's bind space (cm, life size, +x
// forward, +y up), each vertex bound to two bones with the second bone's weight, and two index lists: the opaque
// skin and the translucent fins. Shared by `AquariumArowana` and `AquariumStingray`.

struct HeroAsset {
    struct Part {
        var name = ""
        var pos: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = []
        var bi: [SIMD2<UInt16>] = [], bw: [SIMD2<Float>] = []
        var skin: [UInt32] = [], fin: [UInt32] = []
    }
    let species: String
    var parts: [Part] = []
    var rig: [String: Any] = [:]

    static func load(_ species: String) -> HeroAsset? {
        guard let u = AquariumAssets.url("fish/\(species)/mesh.bin"), let d = try? Data(contentsOf: u), d.count > 8 else {
            print("Aquarium: hero asset missing: \(species)")
            return nil
        }
        var a = HeroAsset(species: species)
        let ok: Bool = d.withUnsafeBytes { raw -> Bool in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == 0x314F_5248 else { return false }   // "HRO1"
            let np = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            var o = 8
            for _ in 0..<np {
                guard raw.count >= o + 28 else { return false }
                var p = Part()
                let nameBytes = (0..<16).map { raw[o + $0] }.prefix { $0 != 0 }
                p.name = String(decoding: nameBytes, as: UTF8.self)
                o += 16
                let nv = Int(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))
                let ns = Int(raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self))
                let nf = Int(raw.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self))
                o += 12
                guard raw.count >= o + nv * 40 + (ns + nf) * 4 else { return false }
                p.pos.reserveCapacity(nv); p.nrm.reserveCapacity(nv); p.uv.reserveCapacity(nv)
                for i in 0..<nv {
                    let b = o + i * 40
                    func f(_ k: Int) -> Float { raw.loadUnaligned(fromByteOffset: b + k * 4, as: Float.self) }
                    p.pos.append(SIMD3(f(0), f(1), f(2))); p.nrm.append(SIMD3(f(3), f(4), f(5)))
                    p.uv.append(SIMD2(f(6), f(7)))
                    p.bi.append(SIMD2(UInt16(raw[b + 32]), UInt16(raw[b + 33])))
                    let w = f(9)
                    p.bw.append(SIMD2(1 - w, w))
                }
                o += nv * 40
                p.skin = (0..<ns).map { raw.loadUnaligned(fromByteOffset: o + $0 * 4, as: UInt32.self) }
                o += ns * 4
                p.fin = (0..<nf).map { raw.loadUnaligned(fromByteOffset: o + $0 * 4, as: UInt32.self) }
                o += nf * 4
                a.parts.append(p)
            }
            return true
        }
        guard ok, !a.parts.isEmpty else { print("Aquarium: hero asset unreadable: \(species)"); return nil }
        if let ju = AquariumAssets.url("fish/\(species)/rig.json"), let jd = try? Data(contentsOf: ju),
           let j = try? JSONSerialization.jsonObject(with: jd) as? [String: Any] { a.rig = j }
        return a
    }

    func part(_ name: String) -> Part? { parts.first { $0.name == name } }
    func image(_ file: String) -> CGImage? { AquariumAssets.image("fish/\(species)/\(file)") }
    func num(_ k: String) -> Float? { (rig[k] as? Double).map { Float($0) } }
    static func vec(_ v: Any?) -> SIMD3<Float>? {
        guard let a = v as? [Double], a.count >= 3 else { return nil }
        return SIMD3(Float(a[0]), Float(a[1]), Float(a[2]))
    }

    /// The rig's bones as (name, pivot, bind frame).
    var bones: [(name: String, pivot: SIMD3<Float>, frame: simd_float3x3)] {
        (rig["bones"] as? [[String: Any]] ?? []).map { b in
            let p = HeroAsset.vec(b["pivot"]) ?? .zero
            let d = HeroAsset.vec(b["dir"]) ?? SIMD3(1, 0, 0)
            let u = HeroAsset.vec(b["up"]) ?? SIMD3(0, 1, 0)
            return ((b["name"] as? String) ?? "", p, creatureFrame(d, u))
        }
    }

    /// A skinned node from a part, through the crayfish's kit (one geometry, two elements, an SCNSkinner).
    func skinned(_ p: Part, skin: SCNMaterial, fin: SCNMaterial?, name: String) -> (node: SCNNode, skeleton: SCNNode, bones: [SCNNode]) {
        var m = CreatureMesh()
        m.pos = p.pos; m.nrm = p.nrm; m.uv = p.uv
        m.col = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: p.pos.count)
        m.bi = p.bi; m.bw = p.bw
        m.idx = p.skin; m.idx2 = p.fin
        for b in bones { _ = m.bone(b.name, b.pivot) }
        return m.build(material: skin, second: fin, name: name)
    }

    /// A plain (unskinned) node from a part's skin list.
    func plain(_ p: Part, material: SCNMaterial, name: String) -> SCNNode {
        let vs = SCNGeometrySource(vertices: p.pos.map { SCNVector3($0) })
        let ns = SCNGeometrySource(normals: p.nrm.map { SCNVector3($0) })
        let ts = SCNGeometrySource(textureCoordinates: p.uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
        let g = SCNGeometry(sources: [vs, ns, ts], elements: [SCNGeometryElement(indices: p.skin, primitiveType: .triangles)])
        g.materials = [material]
        let n = SCNNode(geometry: g)
        n.name = name
        return n
    }
}

/// Look development only: `AQ_HERO_CAM=<key>[:zoom],...` (e.g. `stingray:3,arowana:2.5`) narrows the fixed camera onto that hero
/// and follows it, so a harness screenshot is a close-up. Off (and free) without the variable.
enum HeroCam {
    /// key -> (zoom, elevation in degrees: 0 the fixed camera's own place, more swings it up over the tank).
    static let specs: [String: (zoom: Float, elevation: Float)] = {
        var out = [String: (zoom: Float, elevation: Float)]()
        for item in (ProcessInfo.processInfo.environment["AQ_HERO_CAM"] ?? "").split(separator: ",") {
            let kv = item.split(separator: ":")
            if let k = kv.first { out[String(k)] = (kv.count > 1 ? Float(kv[1]) ?? 3 : 3, kv.count > 2 ? Float(kv[2]) ?? 0 : 0) }
        }
        return out
    }()
    private static var baseFov: CGFloat?
    private static var basePos: SIMD3<Float>?
    private static var aim: SIMD3<Float>?

    /// Aim the scene camera at `p` (true cm, water space) with the zoom of the spec, if `key` is the one asked for.
    static func follow(_ key: String, scene: AquariumScene, point p: SIMD3<Float>, h: Float) {
        guard let sp = specs[key], let cam = scene.cameraNode.camera else { return }
        let zoom = sp.zoom
        if baseFov == nil { baseFov = cam.fieldOfView; basePos = scene.cameraNode.simdWorldPosition }
        let w = scene.waterRoot.simdConvertPosition(p, to: nil)
        aim = aim.map { $0 + (w - $0) * min(1, h * 2.5) } ?? w
        if sp.elevation > 0, let b = basePos {
            let dist = simd_distance(b, aim!), e = sp.elevation * .pi / 180
            scene.cameraNode.simdPosition = aim! + SIMD3(0, sin(e), cos(e)) * dist
        }
        let eye = scene.cameraNode.simdWorldPosition
        let f = simd_normalize(aim! - eye)
        scene.cameraNode.simdOrientation = simd_quatf(from: SIMD3(0, 0, -1), to: f)
        cam.fieldOfView = baseFov! / CGFloat(max(1, zoom))
    }
}
