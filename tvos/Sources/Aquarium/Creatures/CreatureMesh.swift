import Foundation
import SceneKit
import simd

// A small skinned-mesh kit for the articulated bottom crew (the crayfish): parts are lofted tubes built in the
// animal's bind pose (body space, cm), every ring bound to one or two bones. The result is ONE geometry with an
// SCNSkinner (one draw call for the whole animal, deformed on the GPU), driven by bone nodes whose transforms
// the component sets every frame in body space (a flat hierarchy: every bone is a direct child of the
// skeleton node, so the controller works out each bone's full body-space transform itself).

struct CreatureBone {
    var name: String
    /// Bind pose pivot (body space).
    var pivot: SIMD3<Float>
}

struct CreatureMesh {
    var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), col = [SIMD4<Float>]()
    var bi = [SIMD2<UInt16>](), bw = [SIMD2<Float>]()
    var idx = [UInt32]()
    /// Second element (e.g. translucent fins), filled while `toSecond` is set.
    var idx2 = [UInt32]()
    var toSecond = false
    var bones = [CreatureBone]()

    mutating func bone(_ name: String, _ pivot: SIMD3<Float>) -> Int {
        bones.append(CreatureBone(name: name, pivot: pivot)); return bones.count - 1
    }

    /// One ring of a tube: centre, its frame (side and up across the tube), the section's half sizes, colour and
    /// skin binding. `shape` bends the section (angle -> (side, up) multipliers), default an ellipse.
    struct Ring {
        var c: SIMD3<Float>
        var side: SIMD3<Float>
        var up: SIMD3<Float>
        var rs: Float
        var ru: Float
        var color: SIMD4<Float>
        var b0: Int
        var b1: Int
        var w1: Float = 0
        /// Lower half of the section squashed (0 = round, 1 = flat bottom).
        var flatBelow: Float = 0
        /// Small knobs on the surface (claws): displacement amplitude in cm.
        var bumps: Float = 0
    }

    /// Lofts rings into a closed tube with collapsed end caps. `sides` vertices per ring. `v0` is the uv's v start.
    mutating func tube(_ rings: [Ring], sides: Int, capStart: Bool = true, capEnd: Bool = true, seed: UInt32 = 1, uScale: Float = 1) {
        guard rings.count >= 2 else { return }
        let base = UInt32(pos.count)
        var along: Float = 0
        for (ri, r) in rings.enumerated() {
            if ri > 0 { along += simd_length(r.c - rings[ri - 1].c) }
            // tangent for the normal's along-tube tilt (radius change)
            let prev = rings[max(0, ri - 1)], next = rings[min(rings.count - 1, ri + 1)]
            let tng = simd_normalize(next.c - prev.c + SIMD3(1e-6, 0, 0))
            let dl = max(1e-3, simd_length(next.c - prev.c))
            let dr = (next.rs + next.ru - prev.rs - prev.ru) * 0.5
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * .pi
                var cs = cos(a), sn = sin(a)
                var ru = r.ru
                if sn < 0 { ru *= (1 - 0.45 * r.flatBelow) ; sn = sn * (1 - 0.25 * r.flatBelow * (1 - abs(cs))) }
                let bump = r.bumps > 0 ? r.bumps * (AQNoise3.value(r.c * 2.7 + SIMD3(cs, sn, 0) * 1.3, seed: seed) - 0.5) * 2 : 0
                cs *= (r.rs + bump); sn *= (ru + bump)
                let p = r.c + r.side * cs + r.up * sn
                var n = r.side * (cos(a) / max(r.rs, 1e-3)) + r.up * (sin(a) / max(ru, 1e-3))
                n = simd_normalize(n + SIMD3(1e-7, 0, 0))
                n = simd_normalize(n - tng * (dr / dl))
                pos.append(p); nrm.append(n)
                uv.append(SIMD2(along * uScale, Float(k) / Float(sides)))
                col.append(r.color)
                bi.append(SIMD2(UInt16(r.b0), UInt16(r.b1))); bw.append(SIMD2(1 - r.w1, r.w1))
            }
        }
        let rs = UInt32(sides + 1)
        var out = [UInt32]()
        // winding: outward faces are front faces when the section turns about -t (side x up = -t); a ring frame
        // of the other handedness (a tube running toward -x with side +z, up +y) flips it
        let t0 = rings[rings.count - 1].c - rings[0].c
        let flip = simd_dot(simd_cross(rings[0].side, rings[0].up), t0) > 0
        for ri in 0..<(rings.count - 1) {
            for k in 0..<UInt32(sides) {
                let a = base + UInt32(ri) * rs + k, b = a + 1, c = a + rs, d = c + 1
                out += flip ? [a, b, c, b, d, c] : [a, c, b, b, c, d]
            }
        }
        func cap(_ r: Ring, ring: Int, dir: Float) {
            let ci = UInt32(pos.count)
            let prev = rings[ring == 0 ? 1 : rings.count - 2]
            let n = simd_normalize((r.c - prev.c) + SIMD3(1e-6, 0, 0))
            pos.append(r.c + n * min(r.rs, r.ru) * 0.35); nrm.append(n); uv.append(SIMD2(along * uScale, 0.5)); col.append(r.color)
            bi.append(SIMD2(UInt16(r.b0), UInt16(r.b1))); bw.append(SIMD2(1 - r.w1, r.w1))
            let o = base + UInt32(ring) * rs
            for k in 0..<UInt32(sides) {
                if (dir > 0) != flip { out += [o + k, o + k + 1, ci] } else { out += [o + k + 1, o + k, ci] }
            }
        }
        if capStart { cap(rings[0], ring: 0, dir: 1) }
        if capEnd { cap(rings[rings.count - 1], ring: rings.count - 1, dir: -1) }
        if toSecond { idx2 += out } else { idx += out }
    }

    /// A tube along a straight or polyline path with radii, one bone (or a bone per point).
    mutating func limb(_ path: [SIMD3<Float>], radii: [SIMD2<Float>], up upHint: SIMD3<Float>, color: (Int) -> SIMD4<Float>,
                       bones: (Int) -> (Int, Int, Float), sides: Int, flatBelow: Float = 0, bumps: Float = 0, seed: UInt32 = 1) {
        var rings = [Ring]()
        for i in 0..<path.count {
            let t = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)])
            var up = upHint - t * simd_dot(upHint, t)
            if simd_length(up) < 1e-4 { up = SIMD3(0, 1, 0) - t * t.y }
            up = simd_normalize(up)
            let side = simd_normalize(simd_cross(t, up))
            let b = bones(i)
            rings.append(Ring(c: path[i], side: side, up: up, rs: radii[i].x, ru: radii[i].y, color: color(i), b0: b.0, b1: b.1, w1: b.2,
                              flatBelow: flatBelow, bumps: bumps))
        }
        tube(rings, sides: sides, seed: seed)
    }

    var triangleCount: Int { (idx.count + idx2.count) / 3 }

    /// A flat membrane (fin) from a fan of points: `base` along the body, `tip` the outer edge, both lists the same
    /// length; two-sided, into the current element.
    mutating func membrane(base: [SIMD3<Float>], tip: [SIMD3<Float>], normal: SIMD3<Float>, color: (Int, Float) -> SIMD4<Float>,
                           bones: (Int, Float) -> (Int, Int, Float), steps: Int = 3) {
        let b0 = UInt32(pos.count)
        let n = base.count
        for i in 0..<n {
            for j in 0...steps {
                let f = Float(j) / Float(steps)
                pos.append(base[i] + (tip[i] - base[i]) * f); nrm.append(normal)
                uv.append(SIMD2(Float(i) / Float(max(1, n - 1)), f)); col.append(color(i, f))
                let b = bones(i, f)
                bi.append(SIMD2(UInt16(b.0), UInt16(b.1))); bw.append(SIMD2(1 - b.2, b.2))
            }
        }
        let rs = UInt32(steps + 1)
        var out = [UInt32]()
        for i in 0..<UInt32(n - 1) {
            for j in 0..<UInt32(steps) {
                let a = b0 + i * rs + j, b = a + 1, c = a + rs, d = c + 1
                out += [a, c, b, b, c, d, a, b, c, b, d, c]
            }
        }
        if toSecond { idx2 += out } else { idx += out }
    }

    /// The geometry, the skeleton node (bones as its direct children, at their bind pivots) and the skinned node.
    func build(material: SCNMaterial, second: SCNMaterial? = nil, name: String) -> (node: SCNNode, skeleton: SCNNode, bones: [SCNNode]) {
        let vs = SCNGeometrySource(vertices: pos.map { SCNVector3($0) })
        let ns = SCNGeometrySource(normals: nrm.map { SCNVector3($0) })
        let ts = SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
        let cdata = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cdata, semantic: .color, vectorCount: col.count, usesFloatComponents: true,
                                   componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        var els = [SCNGeometryElement(indices: idx, primitiveType: .triangles)]
        if !idx2.isEmpty { els.append(SCNGeometryElement(indices: idx2, primitiveType: .triangles)) }
        let g = SCNGeometry(sources: [vs, ns, ts, cs], elements: els)
        g.materials = idx2.isEmpty ? [material] : [material, second ?? material]
        let skeleton = SCNNode()
        skeleton.name = name + ".skeleton"
        var boneNodes = [SCNNode]()
        var inv = [NSValue]()
        for b in bones {
            let n = SCNNode()
            n.name = name + "." + b.name
            n.simdPosition = b.pivot
            skeleton.addChildNode(n)
            boneNodes.append(n)
            inv.append(NSValue(scnMatrix4: SCNMatrix4(simd_inverse(n.simdTransform))))
        }
        let wdata = bw.withUnsafeBufferPointer { Data(buffer: $0) }
        let idata = bi.withUnsafeBufferPointer { Data(buffer: $0) }
        let wsrc = SCNGeometrySource(data: wdata, semantic: .boneWeights, vectorCount: bw.count, usesFloatComponents: true,
                                     componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
        let isrc = SCNGeometrySource(data: idata, semantic: .boneIndices, vectorCount: bi.count, usesFloatComponents: false,
                                     componentsPerVector: 2, bytesPerComponent: 2, dataOffset: 0, dataStride: 4)
        let node = SCNNode(geometry: g)
        node.name = name + ".mesh"
        let sk = SCNSkinner(baseGeometry: g, bones: boneNodes, boneInverseBindTransforms: inv, boneWeights: wsrc, boneIndices: isrc)
        sk.skeleton = skeleton
        node.skinner = sk
        return (node, skeleton, boneNodes)
    }
}

/// A rigid frame helper: the rotation taking a bind frame (direction d0, bend normal n0) to a current one.
@inline(__always) func creatureFrame(_ d: SIMD3<Float>, _ n: SIMD3<Float>) -> simd_float3x3 {
    let x = simd_normalize(d)
    var y = n - x * simd_dot(n, x)
    if simd_length(y) < 1e-5 { y = abs(x.y) < 0.9 ? SIMD3(0, 1, 0) - x * x.y : SIMD3(1, 0, 0) - x * x.x }
    y = simd_normalize(y)
    return simd_float3x3(columns: (x, y, simd_cross(x, y)))
}

/// Body-space transform for a bone: pivot now, rotated from its bind frame to the current frame.
@inline(__always) func creatureBoneTransform(pivot: SIMD3<Float>, bind: simd_float3x3, now: simd_float3x3) -> simd_float4x4 {
    let r = now * bind.transpose
    return simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(pivot, 1)))
}
