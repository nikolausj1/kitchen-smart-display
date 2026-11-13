import Foundation
import SceneKit
import Metal
import simd

// Draw calls, second step: a whole school in one geometry. N copies of the template fish (already two elements: body
// with its eyes, fins with the pectorals) are merged into one geometry with the same two elements, so the school is two
// draw calls however many fish it has. Copy i carries u + 4 i in its texture coordinate (every map repeats, so it samples
// the same texel); the shaders recover the fish index from it. Each fish's state (the swim uniforms it used to get per
// material, its pose and size, its murk at the doors at the back) is a row of nine RGBA float texels in a small
// MTLTexture filled once a frame and read in the vertex and surface stages. A fish that is away collapses to zero size.
// The school's own per-fish nodes stay (hidden) so its brain, its API and the bodies it publishes are unchanged.

final class FishBatch {
    static let texelsPerFish = 11
    let node: SCNNode
    private let count: Int
    private let texture: MTLTexture
    private var data: [Float]

    /// nil when the template cannot be batched (not the merged two-element mesh build) or there is no Metal device.
    init?(template: FishTemplate, count: Int) {
        let g = template.geometry
        guard count > 1, template.method == .mesh || template.species.scull != nil,
              let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.count = count
        let w = count * Self.texelsPerFish
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: 1, mipmapped: false)
        td.usage = [.shaderRead]
        #if os(macOS)
        td.storageMode = .managed
        #else
        td.storageMode = .shared
        #endif
        guard let tex = device.makeTexture(descriptor: td) else { return nil }
        texture = tex
        data = [Float](repeating: 0, count: w * 4)
        // ---- the merged geometry
        var sources: [SCNGeometrySource] = []
        guard let vsrc = g.sources(for: .vertex).first else { return nil }
        let vcount = vsrc.vectorCount
        for src in g.sources {
            guard src.usesFloatComponents, src.bytesPerComponent == 4 else { continue }
            let comps = src.componentsPerVector, stride = src.dataStride, off = src.dataOffset
            var out = [Float](); out.reserveCapacity(vcount * comps * count)
            let isUV = src.semantic == .texcoord
            src.data.withUnsafeBytes { raw in
                for i in 0..<count {
                    for v in 0..<src.vectorCount {
                        for c in 0..<comps {
                            var x = raw.loadUnaligned(fromByteOffset: off + v * stride + c * 4, as: Float.self)
                            if isUV && c == 0 { x += Float(4 * i) }
                            out.append(x)
                        }
                    }
                }
            }
            let d = out.withUnsafeBufferPointer { Data(buffer: $0) }
            sources.append(SCNGeometrySource(data: d, semantic: src.semantic, vectorCount: src.vectorCount * count, usesFloatComponents: true,
                                             componentsPerVector: comps, bytesPerComponent: 4, dataOffset: 0, dataStride: comps * 4))
        }
        var elements: [SCNGeometryElement] = []
        for el in g.elements {
            var idx = [UInt32](); idx.reserveCapacity(el.primitiveCount * 3 * count)
            let bpi = el.bytesPerIndex
            el.data.withUnsafeBytes { raw in
                let n = el.primitiveCount * 3
                var base = [UInt32](); base.reserveCapacity(n)
                for k in 0..<n {
                    switch bpi {
                    case 2: base.append(UInt32(raw.loadUnaligned(fromByteOffset: k * 2, as: UInt16.self)))
                    default: base.append(raw.loadUnaligned(fromByteOffset: k * 4, as: UInt32.self))
                    }
                }
                for i in 0..<count { let o = UInt32(i * vcount); for k in base { idx.append(k + o) } }
            }
            elements.append(SCNGeometryElement(indices: idx, primitiveType: .triangles))
        }
        let bg = SCNGeometry(sources: sources, elements: elements)
        bg.materials = g.materials.map { m0 in
            let m = m0.copy() as! SCNMaterial
            var mods = m.shaderModifiers ?? [:]
            if let geo = mods[.geometry] { mods[.geometry] = Self.batchGeometry(geo) }
            if let sur = mods[.surface] { mods[.surface] = Self.batchSurface(sur) }
            m.shaderModifiers = mods
            for p in [m.diffuse, m.normal, m.roughness, m.metalness] { p.wrapS = .repeat }
            m.setValue(SCNMaterialProperty(contents: tex), forKey: "fs_data")
            return m
        }
        // (the copies are in tank space: SceneKit must not cull the school by the template's unit box)
        bg.boundingBox = (min: SCNVector3(-100, -10, -80), max: SCNVector3(100, 100, 10))
        node = SCNNode(geometry: bg)
        node.name = "fish.\(template.species.id).batch"
    }

    /// One fish's state for this frame (`hidden`: away; collapses it).
    func set(_ i: Int, uniforms u: FishSwimUniforms, position: SIMD3<Float>, orientation q: simd_quatf, length: Float, murk: Float, hidden: Bool,
             scull: SIMD4<Float> = .zero, vent: SIMD4<Float> = .zero) {
        guard i < count else { return }
        var o = i * Self.texelsPerFish * 4
        func put(_ v: SIMD4<Float>) { data[o] = v.x; data[o + 1] = v.y; data[o + 2] = v.z; data[o + 3] = v.w; o += 4 }
        put(u.wave); put(u.bend); put(u.fins); put(u.life); put(u.eye); put(u.look)
        put(q.vector)
        // the depth cue at the doors, as FishShade: shrinks into the haze, then gone
        func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        let scale = hidden ? 0 : length * (1 - 0.42 * ss(0.1, 0.95, murk)) * (1 - ss(0.85, 1, murk))
        put(SIMD4(position.x, position.y, position.z, scale))
        put(SIMD4(murk, u.flash, 0, 0))
        put(scull); put(vent)   // (sculling species: the tall fins' springs and the ventral filaments)
    }

    func commit() {
        data.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, count * Self.texelsPerFish, 1), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: count * Self.texelsPerFish * 16)
        }
    }

    // MARK: shader rewrites

    private static let perFishUniforms = ["fs_wave", "fs_bend", "fs_fins", "fs_life", "fs_eye", "fs_look", "fs_scull", "fs_vent"]

    private static func stripArguments(_ src: String, _ names: [String]) -> String {
        var s = src
        for n in names {
            s = s.replacingOccurrences(of: "float4 \(n);\n", with: "")
            s = s.replacingOccurrences(of: "float \(n);\n", with: "")
        }
        return s.replacingOccurrences(of: "#pragma arguments\n", with: "#pragma arguments\ntexture2d<float> fs_data;\n")
    }

    static func batchGeometry(_ src: String) -> String {
        var s = stripArguments(src, perFishUniforms)
        let head = """
        #pragma body
        float fsb_u0 = _geometry.texcoords[0].x;
        uint fsb_i = uint(max(0.0, floor(fsb_u0 * 0.25)));
        uint fsb_b = fsb_i * 11u;
        float fsb_u = fsb_u0 - float(fsb_i) * 4.0;
        float4 fs_wave = fs_data.read(uint2(fsb_b + 0u, 0u));
        float4 fs_bend = fs_data.read(uint2(fsb_b + 1u, 0u));
        float4 fs_fins = fs_data.read(uint2(fsb_b + 2u, 0u));
        float4 fs_life = fs_data.read(uint2(fsb_b + 3u, 0u));
        float4 fs_eye = fs_data.read(uint2(fsb_b + 4u, 0u));
        float4 fsb_q = fs_data.read(uint2(fsb_b + 6u, 0u));
        float4 fsb_t = fs_data.read(uint2(fsb_b + 7u, 0u));
        float4 fs_scull = fs_data.read(uint2(fsb_b + 9u, 0u));
        float4 fs_vent = fs_data.read(uint2(fsb_b + 10u, 0u));

        """
        s = s.replacingOccurrences(of: "#pragma body\n", with: head)
        s = s.replacingOccurrences(of: "_geometry.texcoords[0].x > 1.5", with: "fsb_u > 1.5")
        s += """

        {
            // into the tank: the fish's size, orientation and place (its row of the per-fish texture)
            float3 fq = fsb_q.xyz;
            float3 P = _geometry.position.xyz * fsb_t.w;
            P = P + 2.0 * cross(fq, cross(fq, P) + fsb_q.w * P);
            _geometry.position.xyz = P + fsb_t.xyz;
            float3 N = _geometry.normal;
            _geometry.normal = N + 2.0 * cross(fq, cross(fq, N) + fsb_q.w * N);
        }
        """
        if s.contains("_geometry.tangent") {
            s += """

            {
                float3 fq2 = fsb_q.xyz; float3 T = _geometry.tangent.xyz;
                _geometry.tangent.xyz = T + 2.0 * cross(fq2, cross(fq2, T) + fsb_q.w * T);
            }
            """
        }
        return s
    }

    static func batchSurface(_ src: String) -> String {
        var s = stripArguments(src, ["fs_look", "fs_flash"])
        let head = """
        #pragma body
        float2 fsb_tc = _surface.diffuseTexcoord;
        uint fsb_i = uint(max(0.0, floor(fsb_tc.x * 0.25)));
        fsb_tc.x -= float(fsb_i) * 4.0;
        float4 fs_look = fs_data.read(uint2(fsb_i * 11u + 5u, 0u));
        float4 fsb_m = fs_data.read(uint2(fsb_i * 11u + 8u, 0u));
        float fs_flash = fsb_m.y;

        """
        s = s.replacingOccurrences(of: "#pragma body\n", with: head)
        s = s.replacingOccurrences(of: "_surface.diffuseTexcoord", with: "fsb_tc")
        // (the head's own read of it was renamed too; put it back)
        s = s.replacingOccurrences(of: "float2 fsb_tc = fsb_tc;", with: "float2 fsb_tc = _surface.diffuseTexcoord;")
        s += """

        {
            // the murk at the doors: dims to about a quarter, as FishShade
            float fk = 1.0 - 0.76 * smoothstep(0.0, 0.75, fsb_m.x);
            _surface.diffuse.rgb *= fk;
        }
        """
        return s
    }
}
