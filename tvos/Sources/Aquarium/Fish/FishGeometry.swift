import Foundation
import SceneKit
import simd

// Geometry for one fish template (shared by every individual of a species and method; each
// fish gets a cheap `copy()` that shares the vertex data and the materials and carries its own
// swim uniforms). Model space: nose +X, total length 1, x in [-0.5, 0.5], up +Y, right +Z.
//
// The ring body follows KSK (docs/designs/aquarium-ksk-notes.md 2.2, 2.3): rings swept along the
// spine with heights and widths from the measured side and top outlines, a super-ellipse-like
// section (fuller belly than back), cosine ring spacing that crowds the head and the tail, and a
// tail that flattens into a thin plate under the caudal fin. Fins are thin grids between a base
// line and a tip line (KSK 3.1). Adapted with permission from the KSK BAITS Bass Aquarium by kskbaits.

/// Vertex buffers for a template, grouped into parts (each part becomes one geometry element).
struct FishMeshBuilder {
    var pos = [SIMD3<Float>]()
    var nrm = [SIMD3<Float>]()
    var uv = [SIMD2<Float>]()
    var parts: [(FishShaderPart, String, [UInt32])] = []   // part, name, triangles

    mutating func add(_ part: FishShaderPart, _ name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>]? = nil,
                      uvs: [SIMD2<Float>], indices: [UInt32], recomputeNormals: Bool = true) {
        let base = UInt32(pos.count)
        pos += positions
        uv += uvs
        let n = normals ?? AQGeometry.normals(positions, indices)
        nrm += n
        let idx = indices.map { $0 + base }
        if let i = parts.firstIndex(where: { $0.1 == name }) { parts[i].2 += idx } else { parts.append((part, name, idx)) }
    }

    /// Per-vertex tangents (along +u), for normal maps.
    func tangents() -> [SIMD4<Float>] {
        var t = [SIMD3<Float>](repeating: .zero, count: pos.count)
        var b = [SIMD3<Float>](repeating: .zero, count: pos.count)
        for (_, _, idx) in parts {
            var i = 0
            while i + 2 < idx.count {
                let a = Int(idx[i]), c1 = Int(idx[i + 1]), c2 = Int(idx[i + 2])
                let e1 = pos[c1] - pos[a], e2 = pos[c2] - pos[a]
                let d1 = uv[c1] - uv[a], d2 = uv[c2] - uv[a]
                let r = d1.x * d2.y - d2.x * d1.y
                if abs(r) > 1e-12 {
                    let f = 1 / r
                    let tt = (e1 * d2.y - e2 * d1.y) * f, bb = (e2 * d1.x - e1 * d2.x) * f
                    for v in [a, c1, c2] { t[v] += tt; b[v] += bb }
                }
                i += 3
            }
        }
        return (0..<pos.count).map { i in
            let n = nrm[i]
            var tt = t[i] - n * simd_dot(n, t[i])
            if simd_length(tt) < 1e-9 { tt = simd_cross(n, SIMD3(0, 1, 0)); if simd_length(tt) < 1e-9 { tt = SIMD3(1, 0, 0) } }
            tt = simd_normalize(tt)
            let w: Float = simd_dot(simd_cross(n, tt), b[i]) < 0 ? -1 : 1
            return SIMD4(tt.x, tt.y, tt.z, w)
        }
    }

    func geometry(materials: [String: SCNMaterial]) -> SCNGeometry {
        var sources = [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)]
        let tg = tangents()
        var flat = [Float](); flat.reserveCapacity(tg.count * 4)
        for v in tg { flat += [v.x, v.y, v.z, v.w] }
        let data = flat.withUnsafeBufferPointer { Data(buffer: $0) }
        sources.append(SCNGeometrySource(data: data, semantic: .tangent, vectorCount: tg.count, usesFloatComponents: true,
                                         componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16))
        let elements = parts.map { AQGeometry.element($0.2) }
        let g = SCNGeometry(sources: sources, elements: elements)
        g.materials = parts.map { materials[$0.1] ?? SCNMaterial() }
        return g
    }
}

enum FishGeometry {
    static let ringsU = 64
    static let ringsV = 40

    // MARK: body

    /// The ring body. UV: u = s / bodyFrac (0 nose ... 1 tail base), v = j / NV around from the
    /// dorsal midline (0) through the right flank (0.25), the belly (0.5) and the left flank (0.75).
    static func body(_ o: FishOutline, sp: FishSpecies, into b: inout FishMeshBuilder, name: String = "body") {
        let NU = ringsU, NV = ringsV, bf = o.bodyFrac
        var stations: [(s: Float, hk: Float, wk: Float, yc: Float?)] = [(-0.0035, 0, 0, nil)]
        for i in 0...NU {
            let t = Float(i) / Float(NU)
            stations.append((bf * (0.5 - 0.5 * cos(Float.pi * pow(t, 0.92))), 1, 1, nil))
        }
        let ycEnd = (o.top(bf) - o.bottom(bf)) / 2
        for (k, d) in [Float(0.006), 0.012, 0.018].enumerated() {
            stations.append((bf + d, [0.97, 0.92, 0.84][k], [0.6, 0.3, 0.1][k], ycEnd))
        }
        stations.append((bf + 0.021, 0, 0, ycEnd))
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        let pw = sp.sectionPow
        for st in stations {
            let sc = min(max(st.s, 0), bf)
            let top = o.top(sc), bot = o.bottom(sc), wid = o.width(sc)
            let yc = st.yc ?? 0
            for j in 0...NV {
                let th = Float(j) / Float(NV) * 2 * .pi
                let c = cos(th), sn = sin(th)
                var y = c >= 0 ? top * pow(c, pw.x) : -bot * pow(-c, pw.y)
                var z = wid * (sn >= 0 ? 1 : -1) * pow(abs(sn), pw.z)
                y = yc + (y - yc) * st.hk
                z *= st.wk
                if st.hk == 0 { y = st.yc ?? (o.top(0) - o.bottom(0)) / 2; z = 0 }
                pos.append(SIMD3(0.5 - st.s, y, z))
                uv.append(SIMD2(min(1, max(0, st.s) / bf), Float(j) / Float(NV)))
            }
        }
        let R = NV + 1
        for i in 0..<(stations.count - 1) {
            for j in 0..<NV {
                let a = UInt32(i * R + j), bb = a + UInt32(R), c = bb + 1, d = a + 1
                idx += [a, bb, d, bb, c, d]
            }
        }
        var n = AQGeometry.normals(pos, idx)
        for i in 0..<stations.count {   // weld the seam
            let a = i * R, e = a + NV
            let m = simd_normalize(n[a] + n[e] + SIMD3(0, 1e-6, 0)); n[a] = m; n[e] = m
        }
        // the collapsed end rings: point the normals along the axis
        for j in 0...NV { n[j] = SIMD3(1, 0, 0); n[(stations.count - 1) * R + j] = SIMD3(-1, 0, 0) }
        b.add(.body, name, positions: pos, normals: n, uvs: uv, indices: idx)
    }

    // MARK: fins

    enum FinUV { case grid, sidePlate(FishPlate, Float), topPlate(FishPlate, Float, Float) }

    /// A median or pelvic fin as a double-sided grid (two single-sided sheets, so each face has its
    /// own normal and both are lit correctly).
    static func fin(_ f: FishFinSpec, _ o: FishOutline, uvMode: FinUV, grow: Float = 1, into b: inout FishMeshBuilder, name: String) {
        let nt = f.nt, nr = f.nr
        func base(_ t: Float) -> SIMD2<Float> {
            var p = simd_mix(f.base0, f.base1, SIMD2(repeating: t))
            if f.followBody {
                let up = f.kind == .dorsal || f.kind == .adipose
                p.y = up ? o.top(p.x) + p.y : -o.bottom(p.x) + p.y
            }
            return p
        }
        func tip(_ t: Float) -> SIMD2<Float> {
            // quadratic through tip0, tipMid, tip1
            let a = f.tip0, m = f.tipMid, c = f.tip1
            let l0 = 2 * (t - 0.5) * (t - 1), l1 = -4 * t * (t - 1), l2 = 2 * t * (t - 0.5)
            return a * l0 + m * l1 + c * l2
        }
        let sides: [Float] = f.kind == .pelvic ? [1, -1] : [0]
        for side in sides {
            var p2 = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            for i in 0...nt {
                let t = Float(i) / Float(nt)
                let b0 = base(t), t0 = tip(t)
                let t1 = b0 + (t0 - b0) * grow
                for j in 0...nr {
                    let r = Float(j) / Float(nr)
                    let q = simd_mix(b0, t1, SIMD2(repeating: r))
                    var z: Float = 0
                    if side != 0 { z = side * (0.010 + 0.035 * r) }
                    p2.append(SIMD3(0.5 - q.x, q.y, z))
                    switch uvMode {
                    case .grid: uv.append(SIMD2(t, r))
                    case .sidePlate(let plate, let bf): uv.append(plate.uv(s: q.x, h: q.y, bodyFrac: bf))
                    case .topPlate: uv.append(SIMD2(t, r))
                    }
                }
            }
            var front = [UInt32](), back = [UInt32]()
            let R = nr + 1
            for i in 0..<nt {
                for j in 0..<nr {
                    let a = UInt32(i * R + j), bb = a + UInt32(R), c = bb + 1, d = a + 1
                    front += [a, bb, d, d, bb, c]
                    back += [a, d, bb, d, c, bb]
                }
            }
            let nf = AQGeometry.normals(p2, front)
            b.add(.medianFin, name, positions: p2, normals: nf, uvs: uv, indices: front)
            b.add(.medianFin, name, positions: p2, normals: nf.map { -$0 }, uvs: uv, indices: back)
        }
    }

    /// The pectoral fans, built folded back (pose angle 0), both sides. `photoPose` and a top plate
    /// give photo UVs: the sheet is swung to the pose the fin has in the photo and projected.
    static func pectorals(_ pc: FishPectoralSpec, uvMode: FinUV, grow: Float = 1, into b: inout FishMeshBuilder, name: String) {
        let nr = 7, NA = pc.rays * 2
        for side: Float in [1, -1] {
            var p = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            let H = SIMD3<Float>(0.5 - pc.hinge.x, pc.hinge.y, side * pc.hinge.z)
            for i in 0...NA {
                let t = Float(i) / Float(NA)
                let a = (t * 2 - 1) * pc.spread
                let len = pc.length * grow * (0.62 + 0.38 * cos((t * 2 - 1) * Float.pi / 2)) * (1 + 0.12 * (t - 0.5))
                for j in 0...nr {
                    let r = Float(j) / Float(nr)
                    let lat = sin(a) * len * r
                    var q = SIMD3<Float>(-cos(a) * len * r, 0, side * lat)
                    q.y = -abs(lat) * tan(pc.droop) - 0.004 * r
                    p.append(H + q)
                    switch uvMode {
                    case .topPlate(let plate, let bf, let pose):
                        // swing to the photo's pose about the hinge, then project on the top plate
                        let ca = cos(side * pose), sa = sin(side * pose)
                        let rq = SIMD3<Float>(q.x * ca + q.z * sa, q.y, -q.x * sa + q.z * ca)
                        let w = H + rq
                        uv.append(plate.uv(s: 0.5 - w.x, h: w.z, bodyFrac: bf))
                    default: uv.append(SIMD2(t, r))
                    }
                }
            }
            var front = [UInt32](), back = [UInt32]()
            let R = nr + 1
            for i in 0..<NA {
                for j in 0..<nr {
                    let a = UInt32(i * R + j), bb = a + UInt32(R), c = bb + 1, d = a + 1
                    front += [a, bb, d, d, bb, c]
                    back += [a, d, bb, d, c, bb]
                }
            }
            let n = AQGeometry.normals(p, front)
            b.add(.pectoral, name, positions: p, normals: n, uvs: uv, indices: front)
            b.add(.pectoral, name, positions: p, normals: n.map { -$0 }, uvs: uv, indices: back)
        }
    }

    // MARK: eyes

    /// Two eyeballs, flattened into the head (KSK 2.9), with the pole facing out. UV: a disc, the
    /// outward pole at the centre (0.5, 0.5).
    /// (round 4: `maxTheta` < pi builds only the outer cap, for a dome sunk into a generated head: the rest is never seen)
    static func eyes(_ e: SIMD4<Float>, into b: inout FishMeshBuilder, name: String, maxTheta: Float = .pi, seg: Int = 20, rings: Int = 12) {
        for side: Float in [1, -1] {
            var p = [SIMD3<Float>](), n = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
            let C = SIMD3<Float>(0.5 - e.x, e.y, side * e.z)
            for j in 0...rings {
                let th = Float(j) / Float(rings) * maxTheta     // 0 at the outward pole
                for i in 0...seg {
                    let ph = Float(i) / Float(seg) * 2 * .pi
                    let d = SIMD3<Float>(sin(th) * cos(ph), sin(th) * sin(ph), cos(th) * side)
                    let q = SIMD3<Float>(d.x, d.y, d.z * 0.62) * e.w
                    p.append(C + q)
                    n.append(simd_normalize(SIMD3(d.x, d.y, d.z / 0.62)))
                    let rr = th / Float.pi                      // (UV keeps the full-sphere mapping)
                    uv.append(SIMD2(0.5 + 0.5 * rr * cos(ph), 0.5 + 0.5 * rr * sin(ph) * side))
                }
            }
            for j in 0..<rings {
                for i in 0..<seg {
                    let a = UInt32(j * (seg + 1) + i), bb = a + UInt32(seg + 1), c = bb + 1, d = a + 1
                    idx += side > 0 ? [a, bb, d, d, bb, c] : [a, d, bb, d, c, bb]
                }
            }
            b.add(.eye, name, positions: p, normals: n, uvs: uv, indices: idx)
        }
    }
}
