import Foundation
import SceneKit
import simd

// FishFinEdge (fishlook, 2026-11-21): soft fin rims on the generated (Meshy) meshes.
//
// Why the fins looked dotted and hatched at the TV preset (900p, MSAA 2x, upscaled 2.4x):
// - the fin membranes are alpha-blended sheets (no alpha test, no dithered discard), but their alpha comes from a
//   texture whose fade is per UV island, not per geometric rim: the rim of the sheet is a hard polygon edge, which
//   MSAA 2x resolves into three coverage levels, magnified 2.4x into stair steps;
// - some generated fins (the angelfish's) are closed slabs: two membrane sheets joined by a band of rim faces about
//   0.02 to 0.035 of a body length wide, seen nearly edge on. That band is a sub-pixel strip at 900p (2 samples catch
//   it on some pixels and miss it on the next: a dotted line), and the membrane shader's grazing rim term and pale
//   self-light make it the brightest part of the fin: the "dotted, speckled white edge".
//
// What this does, once per template (CPU, at build):
// 1. on a slab median fin (few open edges), drops the rim band (faces whose model normal lies in the side plane), so
//    each sheet ends in a clean open edge;
// 2. measures, per fin vertex, the distance along the sheet to the nearest open edge that is not the fin's root (an
//    edge whose position the body shares), and writes a fade 0 at the rim ... 1 at `width` (body lengths) into a
//    second texture coordinate (v; u stays 0.5 because the school batch offsets every u by 4 per fish);
// 3. the fin materials read it through `transparent` (a 1 x 64 alpha ramp on mapping channel 1), which SceneKit folds
//    into the blended alpha: the rim fades out over about one to two drawn pixels instead of ending in a step.
// Cost: 8 bytes a vertex (the second texture coordinate) and one more texture tap per fin fragment. No new passes.
// `AQ_FIN_EDGE=0` (or `-debug.aqFinEdge 0`) builds the fins as before.
enum FishFinEdge {
    static var enabled: Bool {
        if ProcessInfo.processInfo.environment["AQ_FIN_EDGE"] == "0" { return false }
        let d = UserDefaults.standard
        if d.object(forKey: "debug.aqFinEdge") != nil { return d.integer(forKey: "debug.aqFinEdge") != 0 }
        return true
    }

    /// Soften the rims of the named fin parts. Returns the second texture coordinate for every vertex (nil: nothing done).
    static func soften(_ b: inout FishMeshBuilder, fins: Set<String>, width: Float = 0.02) -> [SIMD2<Float>]? {
        guard enabled, b.parts.contains(where: { fins.contains($0.1) }) else { return nil }
        // weld by position (the generated meshes split vertices at UV seams; the fins were cut from the body)
        var weld = [SIMD3<Int32>: Int32](), wid = [Int32](repeating: 0, count: b.pos.count)
        for (i, p) in b.pos.enumerated() {
            let k = SIMD3<Int32>(Int32((p.x * 2e4).rounded()), Int32((p.y * 2e4).rounded()), Int32((p.z * 2e4).rounded()))
            if let w = weld[k] { wid[i] = w } else { let w = Int32(weld.count); weld[k] = w; wid[i] = w }
        }
        let nw = weld.count
        var rootish = [Bool](repeating: false, count: nw)
        for (_, name, idx) in b.parts where !fins.contains(name) { for v in idx { rootish[Int(wid[Int(v)])] = true } }
        var uv2 = [SIMD2<Float>](repeating: SIMD2(0.5, 1), count: b.pos.count)
        for pi in b.parts.indices where fins.contains(b.parts[pi].1) {
            var idx = b.parts[pi].2
            func edges(_ idx: [UInt32]) -> [SIMD2<Int32>: Int] {
                var ec = [SIMD2<Int32>: Int]()
                var k = 0
                while k + 2 < idx.count {
                    let t = [wid[Int(idx[k])], wid[Int(idx[k + 1])], wid[Int(idx[k + 2])]]
                    for (a, c) in [(t[0], t[1]), (t[1], t[2]), (t[2], t[0])] where a != c { ec[SIMD2(min(a, c), max(a, c)), default: 0] += 1 }
                    k += 3
                }
                return ec
            }
            var ec = edges(idx)
            let open = ec.values.filter { $0 == 1 }.count
            // 1. a closed slab (the angelfish's median fins): drop the rim band
            if b.parts[pi].0 == .medianFin && ec.count > 0 && Double(open) / Double(ec.count) < 0.05 {
                var keep = [UInt32](); keep.reserveCapacity(idx.count)
                var k = 0
                while k + 2 < idx.count {
                    let p0 = b.pos[Int(idx[k])], p1 = b.pos[Int(idx[k + 1])], p2 = b.pos[Int(idx[k + 2])]
                    let n = simd_cross(p1 - p0, p2 - p0), l = simd_length(n)
                    if l > 1e-12 && abs(n.z) / l < 0.3 && !(rootish[Int(wid[Int(idx[k])])] && rootish[Int(wid[Int(idx[k + 1])])] && rootish[Int(wid[Int(idx[k + 2])])]) {
                        k += 3; continue
                    }
                    keep += [idx[k], idx[k + 1], idx[k + 2]]
                    k += 3
                }
                idx = keep
                b.parts[pi].2 = keep
                ec = edges(idx)
            }
            // 2. distance to the open rim along the sheet (Dijkstra over the welded edges)
            var adj = [Int32: [(Int32, Float)]]()
            var pw = [Int32: SIMD3<Float>]()
            for v in idx { pw[wid[Int(v)]] = b.pos[Int(v)] }
            var dist = [Int32: Float]()
            var rimVerts = 0
            for (e, c) in ec {
                let a = e.x, d = e.y
                guard let pa = pw[a], let pd = pw[d] else { continue }
                let l = simd_distance(pa, pd)
                adj[a, default: []].append((d, l)); adj[d, default: []].append((a, l))
                if c == 1 {
                    // an open edge is the free rim unless both ends sit on the body (the root)
                    if !(rootish[Int(a)] && rootish[Int(d)]) {
                        if dist[a] == nil { rimVerts += 1 }; if dist[d] == nil { rimVerts += 1 }
                        dist[a] = 0; dist[d] = 0
                    }
                }
            }
            guard !dist.isEmpty else { continue }
            // a fin that is nearly all rim (a few coarse triangles) keeps half its alpha at the edge instead of vanishing
            let floorA: Float = Double(rimVerts) / Double(max(1, pw.count)) > 0.5 ? 0.5 : 0
            var frontier = dist.map { ($0.key, $0.value) }
            var head = 0
            // small graphs: a plain label-correcting sweep (a few thousand vertices at most)
            while head < frontier.count {
                let (v, dv) = frontier[head]; head += 1
                if dv > (dist[v] ?? .infinity) || dv > width * 1.5 { continue }
                for (u, l) in adj[v] ?? [] where dv + l < (dist[u] ?? .infinity) {
                    dist[u] = dv + l
                    frontier.append((u, dv + l))
                }
            }
            for v in Set(idx) {
                let d = dist[wid[Int(v)]] ?? .infinity
                let t = min(1, d / width)
                uv2[Int(v)] = SIMD2(0.5, floorA + (1 - floorA) * t * t * (3 - 2 * t))
            }
        }
        return uv2
    }

    /// The template geometry with the rim fade as its second texture coordinate.
    static func geometry(_ b: FishMeshBuilder, materials: [String: SCNMaterial], uv2: [SIMD2<Float>]?) -> SCNGeometry {
        let g = b.geometry(materials: materials)
        guard let uv2, uv2.count == b.pos.count else { return g }
        let g2 = SCNGeometry(sources: g.sources + [AQGeometry.source(uv2)], elements: g.elements)
        g2.materials = g.materials
        return g2
    }

    /// A fin material reads the fade (mapping channel 1) as its transparency.
    static func apply(to m: SCNMaterial) {
        m.transparent.contents = ramp
        m.transparent.mappingChannel = 1
        m.transparent.wrapS = .repeat
        m.transparent.wrapT = .clamp
        m.transparent.mipFilter = .none
        m.transparencyMode = .aOne
    }

    /// 1 x 64, white, alpha 0 ... 1 along v (premultiplied).
    static let ramp: CGImage? = {
        var px = [UInt8](repeating: 0, count: 64 * 4)
        for y in 0..<64 {
            let a = Float(y) / 63
            let b = AQBitmap.byte(a)
            px[y * 4] = b; px[y * 4 + 1] = b; px[y * 4 + 2] = b; px[y * 4 + 3] = b
        }
        return AQBitmap.image(width: 1, height: 64, rgba: px)
    }()
}

/// Fishlook: which level of detail a species draws at on the TV preset, and the body normals of a generated mesh.
enum FishDetail {
    /// Species kept to one to three fish a tank whose TV level (about 1.4 k triangles, a 512 atlas, no normal or
    /// roughness map) read faceted and flat up close (fresh-eyes sweep 7): on the TV they draw their full level instead
    /// (about 3.6 k triangles, the 1024-decoded atlas with its normal and roughness maps). Fish triangles were never
    /// the TV's cost; estimate: +2.2 k triangles a fish (+27 k in all if every listed fish were in one tank, about
    /// 12 fish, and the same again in the shadow pass) and +2 maps a species (about 11 MB of GPU memory each with mips).
    /// `-debug.aqFishFull 0` (or `AQ_FISH_FULL=0`) keeps the TV levels.
    static let fullOnTV: Set<String> = ["lionfish", "discus", "mandarin", "archerfish", "ram", "clownfish", "betta",   // (aqm/betta: a single fish)
                                        "yellowtang", "royalgramma", "bluetang"]   // (reefremake: Night Reef's generated three)
    static func useTVLevel(_ id: String, scene: AquariumScene) -> Bool {
        guard scene.baseQuality.fishLOD >= 1 else { return false }
        guard fullOnTV.contains(id) else { return true }
        if ProcessInfo.processInfo.environment["AQ_FISH_FULL"] == "0" { return true }
        let d = UserDefaults.standard
        if d.object(forKey: "debug.aqFishFull") != nil { return d.integer(forKey: "debug.aqFishFull") == 0 }
        return false
    }

    /// Smooth the normals of a body part whose generated mesh splits them at its UV seams with hard creases (the
    /// angelfish's full mesh: a median of 43 degrees between the normals at one position, which drew the flank as
    /// facets and creases, "printed cardboard"). Area-weighted average over the welded position. Only when the median
    /// crease is over 15 degrees; smooth meshes (every TV level) are left alone.
    static func smoothBody(_ b: inout FishMeshBuilder, part name: String = "body") {
        guard ProcessInfo.processInfo.environment["AQ_FISH_SMOOTH"] != "0",
              let pi = b.parts.firstIndex(where: { $0.1 == name }) else { return }
        let idx = b.parts[pi].2
        var weld = [SIMD3<Int32>: Int](), wid = [Int: Int]()
        for v in Set(idx) {
            let p = b.pos[Int(v)]
            let k = SIMD3<Int32>(Int32((p.x * 2e4).rounded()), Int32((p.y * 2e4).rounded()), Int32((p.z * 2e4).rounded()))
            if let w = weld[k] { wid[Int(v)] = w } else { let w = weld.count; weld[k] = w; wid[Int(v)] = w }
        }
        // the creases now
        var first = [Int: SIMD3<Float>](), dev = [Float]()
        for (v, w) in wid {
            if let n0 = first[w] { dev.append(acos(max(-1, min(1, simd_dot(simd_normalize(n0), simd_normalize(b.nrm[v])))))) } else { first[w] = b.nrm[v] }
        }
        guard !dev.isEmpty else { return }
        dev.sort()
        guard dev[dev.count / 2] > 15 * .pi / 180 else { return }
        var acc = [SIMD3<Float>](repeating: .zero, count: weld.count)
        var k = 0
        while k + 2 < idx.count {
            let a = Int(idx[k]), c1 = Int(idx[k + 1]), c2 = Int(idx[k + 2])
            let n = simd_cross(b.pos[c1] - b.pos[a], b.pos[c2] - b.pos[a])   // area-weighted
            for v in [a, c1, c2] { if let w = wid[v] { acc[w] += n } }
            k += 3
        }
        for (v, w) in wid where simd_length(acc[w]) > 1e-12 {
            let n = simd_normalize(acc[w])
            // keep the original winding's side
            b.nrm[v] = simd_dot(n, b.nrm[v]) < 0 ? -n : n
        }
    }
}
