import Foundation
import SceneKit
import simd

/// The generated reef creatures (round 3): Meshy meshes made from generated product photographs, decimated
/// and re-baked (`scripts/aquarium/decimate_reef_mesh.py`, `pack_reef_assets.py`), shipped in
/// `Resources/Aquarium/reef/`. Each is one geometry and one material (one draw call), deformed in a geometry
/// shader modifier (`AQReefMeshShaders`): sway that lags from the foot to the tips, a slow breathing pulse, the
/// pull-in to a closed knob; for the starfish, arm tips that lift in turn.
struct AQReefMeshAsset {
    let name: String
    let kind: String
    let disc: Float, top: Float, column: Float, rim: Float
    let triangles: Int
    let geometry: SCNGeometry
    let positions: [SIMD3<Float>], normals: [SIMD3<Float>], uvs: [SIMD2<Float>], indices: [UInt32]
    let albedo: CGImage?, normal: CGImage?, rough: CGImage?
}

enum AQReefMeshLibrary {
    private static var cache: [String: AQReefMeshAsset] = [:]
    private static var missing: Set<String> = []
    private static let lock = NSLock()

    private struct Info: Decodable { let kind: String; let disc: Float?; let top: Float; let column: Float?; let rim: Float?; let triangles: Int }

    /// Loads (once) a packed creature, nil when its files are missing (the reef then falls back to procedural).
    static func asset(_ name: String) -> AQReefMeshAsset? {
        lock.lock(); defer { lock.unlock() }
        if let a = cache[name] { return a }
        if missing.contains(name) { return nil }
        guard let ju = AquariumAssets.url("reef/reef.json"), let jd = try? Data(contentsOf: ju),
              let all = try? JSONDecoder().decode([String: Info].self, from: jd), let info = all[name],
              let bu = AquariumAssets.url("reef/\(name).bin"), let d = try? Data(contentsOf: bu), d.count > 16 else {
            print("Aquarium: reef mesh missing: \(name) (procedural fallback)")
            missing.insert(name)
            return nil
        }
        typealias Arrays = ([SIMD3<Float>], [SIMD3<Float>], [SIMD2<Float>], [UInt32])
        let arrays: Arrays? = d.withUnsafeBytes { raw -> Arrays? in
            guard raw[0] == 65, raw[1] == 81, raw[2] == 82, raw[3] == 77 else { return nil }
            let n = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
            let ni = Int(raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
            guard raw.count >= 16 + n * 32 + ni * 4 else { return nil }
            var p = [SIMD3<Float>](), nm = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            p.reserveCapacity(n); nm.reserveCapacity(n); uv.reserveCapacity(n)
            var o = 16
            for _ in 0..<n {
                func f(_ k: Int) -> Float { raw.loadUnaligned(fromByteOffset: o + 4 * k, as: Float.self) }
                p.append(SIMD3(f(0), f(1), f(2))); nm.append(SIMD3(f(3), f(4), f(5))); uv.append(SIMD2(f(6), f(7)))
                o += 32
            }
            var idx = [UInt32](repeating: 0, count: ni)
            for k in 0..<ni { idx[k] = raw.loadUnaligned(fromByteOffset: o + 4 * k, as: UInt32.self) }
            return (p, nm, uv, idx)
        }
        guard let (p, nm, uv, idx) = arrays else { missing.insert(name); return nil }
        let g = SCNGeometry(sources: [AQGeometry.source(p, .vertex), AQGeometry.source(nm, .normal), AQGeometry.source(uv)],
                            elements: [AQGeometry.element(idx)])
        let a = AQReefMeshAsset(name: name, kind: info.kind, disc: info.disc ?? 0, top: info.top, column: info.column ?? 0,
                                rim: info.rim ?? 0.3, triangles: info.triangles, geometry: g,
                                positions: p, normals: nm, uvs: uv, indices: idx,
                                albedo: AquariumAssets.image("reef/\(name)_albedo.jpg"),
                                normal: AquariumAssets.image("reef/\(name)_normal.jpg"),
                                rough: AquariumAssets.image("reef/\(name)_rough.jpg"))
        cache[name] = a
        return a
    }
}

enum AQReefMeshShaders {
    /// aq_state: (retract 0..1, time, phase, breathing rate); aq_flowL: local flow (cm/s, local frame, node scale
    /// removed); aq_shape: (-, top, -, size in cm), unit mesh space; aq_kind: 5 starfish (the anemones are hybrids
    /// built in `AquariumReef.addAnemone` and use `AQReefShaders`).
    static let geometry = """
    #pragma arguments
    float4 aq_state;
    float4 aq_flowL;
    float4 aq_shape;
    float aq_kind;

    #pragma body
    float3 P = _geometry.position.xyz;
    float r = aq_state.x;
    float t = aq_state.y;
    float ph = aq_state.z * 6.2832;
    float S = aq_shape.w;
    {
        // starfish: each arm tip lifts a few millimetres in turn, slowly; the body breathes faintly
        float rad = length(P.xz);
        float ang = atan2(P.z, P.x);
        float tip = smoothstep(0.22, 0.5, rad);
        float lift = tip * tip * (0.5 + 0.5 * sin(t * 0.23 + 5.0 * ang + ph)) * (0.35 + 0.65 * max(0.0, sin(t * 0.07 + ph)));
        P.y += lift * 0.9 / S;
        P.xz *= 1.0 - 0.006 * tip * sin(t * 0.4 + ph);
    }
    _geometry.position.xyz = P;
    """

    /// Fluorescent tips and bubbles (bright, saturated texels) glow a little; a wet clear coat comes from the material.
    static let surface = """
    #pragma arguments
    float aq_glow;

    #pragma body
    // (names prefixed: SceneKit pastes the surface and fragment bodies into one function)
    float3 rmC = _surface.diffuse.rgb;
    float rmMx = max(rmC.r, max(rmC.g, rmC.b)), rmMn = min(rmC.r, min(rmC.g, rmC.b));
    float rmSat = (rmMx - rmMn) / max(rmMx, 0.001);
    _surface.emission.rgb += rmC * aq_glow * smoothstep(0.45, 0.85, rmMx) * (0.4 + 0.6 * rmSat);
    """
}

extension AquariumReef {
    /// Material for a generated creature: baked albedo, normal and roughness, a wet clear coat, backlit
    /// translucency and the water medium (`AQPlantShaders.fragment` does both, like the plants).
    func meshMaterial(_ a: AQReefMeshAsset, kind: Float, trans: SIMD3<Float>, glow: Float, coat: Float, tint: SIMD3<Float>,
                      medium: AquariumMedium) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = a.albedo ?? AQColor.white
        mat.multiply.contents = AQColor(red: CGFloat(tint.x), green: CGFloat(tint.y), blue: CGFloat(tint.z), alpha: 1)
        if let n = a.normal { mat.normal.contents = n; mat.normal.intensity = 0.8 }
        if let r = a.rough { mat.roughness.contents = r } else { mat.roughness.contents = NSNumber(value: 0.5) }
        mat.metalness.contents = NSNumber(value: 0)
        mat.clearCoat.contents = NSNumber(value: coat)
        mat.clearCoatRoughness.contents = NSNumber(value: 0.22)
        let dbg = ProcessInfo.processInfo.environment["AQ_REEF_DBG"] ?? ""
        if dbg.contains("nocoat") { mat.clearCoat.contents = NSNumber(value: 0) }
        if dbg.contains("nomul") { mat.multiply.contents = AQColor.white }
        if dbg.contains("nonorm") { mat.normal.contents = nil }
        var extra: [SCNShaderModifierEntryPoint: String] = [:]
        if !dbg.contains("nogeo") { extra[.geometry] = AQReefMeshShaders.geometry }
        if !dbg.contains("nosurf") { extra[.surface] = AQReefMeshShaders.surface }
        medium.apply(to: mat, fragment: dbg.contains("nofrag") ? AQShaders.mediumFragment : AQPlantShaders.fragment, extra: extra)
        mat.setValue(NSValue(scnVector3: SCNVector3(trans)), forKey: "aq_trans")
        mat.setValue(NSNumber(value: glow), forKey: "aq_glow")
        mat.setValue(NSNumber(value: kind), forKey: "aq_kind")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_state")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_flowL")
        return mat
    }
}
