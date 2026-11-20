import Foundation
import SceneKit
import simd

// Overnight (reef package): live rock for the Night Reef, built as one signed distance field and meshed with
// surface nets, so it can have what a pile of displaced spheres cannot: through holes, swim-throughs, caves, ledges
// and overhangs. Owner's notes: "The rocks look really bad"; "there's a lot of dead space in the center middle"
// (he chose a central rock spire).
//
// The field (true cm):
//   - chunks: flattened, lumpy ellipsoids (live rock is a stack of pieces), smooth-unioned with a small radius so
//     the seams between pieces stay crevices; flat plates jutting out are the ledges and overhangs;
//   - tunnels: capsules carved out (the caves and the swim-throughs);
//   - porosity: cellular holes near the surface (pits on thick rock, through holes on thin plates), a world-space
//     lumpy displacement and a ridged erosion term;
//   - the glass: the field is cut flat at the back and side panes (rock pressed against the glass, never through).
// The field is sampled once on a grid (0.9 cm; coarse 3.6 cm blocks far from the surface are skipped) and kept:
// `distance(to:)` is a trilinear lookup, which `AquariumScape.exactDistance` folds in, so collision, the fish's
// avoidance, the sleeves' contacts and the hide map all see the same rock the camera sees.
//
// Look: per-vertex ambient occlusion from the field (caves and crevices go dark, undersides under overhangs too),
// coralline crust patches (pink, mauve, purple, maroon plates) mostly on exposed, lit faces, bare cream and tan rock
// elsewhere with an olive film low down; the porous dragon-stone photo texture (triplanar) gives the pores and grain
// in the shader. One geometry, one material, one draw call.

struct AQLiveRockSpec {
    /// A rock piece: centre (y above the sand at x, z), radii, orientation.
    struct Chunk {
        var c: SIMD3<Float>
        var r: SIMD3<Float>
        var yaw: Float = 0
        var tiltX: Float = 0
        var tiltZ: Float = 0
    }
    /// A capsule carved out of the rock (y above the sand at each end).
    struct Tunnel { var a: SIMD3<Float>; var b: SIMD3<Float>; var r: Float }
    /// A named hiding place for the animals (y above the sand): mouth centre, a point deep inside, the mouth's width
    /// and height, how deep it goes and which way the mouth faces (unit, horizontal).
    struct Cave {
        var name: String
        var mouth: SIMD3<Float>
        var inside: SIMD3<Float>
        var width: Float
        var height: Float
        var depth: Float
        var facing: SIMD3<Float>
    }
    var chunks: [Chunk] = []
    var tunnels: [Tunnel] = []
    var caves: [Cave] = []
    /// The host anemone's seat: x, z and a height above the sand to search down from.
    var hostSeat: SIMD3<Float>?
    /// Show anemones placed by hand: x, z, search height above the sand, species, crown diameter.
    var showSeats: [(at: SIMD3<Float>, species: String, diameter: Float)] = []
    /// The long-spined urchin's starting seat (x, z, search height above the sand).
    var urchinSeat: SIMD3<Float>?
    var seed: UInt32 = 7
}

extension AQLiveRockSpec {
    /// The Night Reef (layout I): a left massif with the moray's den at its foot, a central spire whose top is a
    /// shelf for the giant host anemone, a right massif with a long low cave under a ledge, an arch from the spire to
    /// each massif (two swim-throughs either side of the album), rubble on the sand and a low rock front right for
    /// the pink bubble tip. The album leans on the spire's front face (x 0, z -22). Heights are above the sand.
    static func nightReef(_ r: inout AquariumRandom) -> AQLiveRockSpec {
        var s = AQLiveRockSpec()
        s.seed = UInt32(truncatingIfNeeded: r.next())
        func C(_ x: Float, _ y: Float, _ z: Float, _ rx: Float, _ ry: Float, _ rz: Float, yaw: Float? = nil, tx: Float = 0, tz: Float = 0) {
            let j = SIMD3<Float>(r.gauss(), r.gauss() * 0.5, r.gauss()) * 0.6
            s.chunks.append(Chunk(c: SIMD3(x, y, z) + j, r: SIMD3(rx, ry, rz) * r.range(0.94, 1.06),
                                  yaw: yaw ?? r.range(0, 6.28), tiltX: tx + r.gauss() * 0.06, tiltZ: tz + r.gauss() * 0.06))
        }
        /// A flat plate jutting out (a ledge or an overhang), pointing along `yaw`, tipped up a little.
        func plate(_ x: Float, _ y: Float, _ z: Float, _ rx: Float, _ ry: Float, _ rz: Float, yaw: Float) {
            C(x, y, z, rx, ry, rz, yaw: yaw, tx: r.gauss() * 0.08, tz: r.gauss() * 0.1)
        }
        // left massif: back left, climbing to a peak in the corner; the moray's den at its foot
        C(-61, 4, -45, 14, 9, 11); C(-46, 5, -47, 13, 10, 10); C(-33, 4, -49, 10, 8, 7.5); C(-67, 5, -30, 7, 7, 9)
        C(-53, 3, -34, 9, 6, 7); C(-38, 3, -38, 7, 5, 6)
        C(-58, 16, -46, 12, 9, 9); C(-44, 17, -48, 11, 8, 8); C(-66, 18, -50, 8, 9, 6); C(-36, 14, -50, 7, 7, 6)
        C(-54, 28, -49, 10, 8, 7); C(-61, 38, -51, 7, 8.5, 5); C(-43, 29, -51, 8, 6, 5.5); C(-67, 29, -47, 5, 7, 6)
        plate(-49, 22, -40, 10, 2.6, 6.5, yaw: 0.25); plate(-37, 11, -42, 7, 2.3, 5, yaw: -0.4); plate(-63, 31, -43, 7, 2.2, 5, yaw: 0.7)
        plate(-52, 9.5, -36, 9, 2.4, 6, yaw: 0.1)   // the den's lintel
        // the left arch: from the massif's inner shoulder to the spire, sagging a little (open water under it)
        C(-33, 37, -47, 8, 5.5, 6); C(-24, 36, -46, 7, 4.5, 5.5); C(-15, 33, -45.5, 6.5, 4.5, 5.5)
        // central spire: a broad foot, a column (the album leans on its front face), a table at the top
        C(0, 5, -43, 15, 10, 11); C(9, 4, -48, 10, 8, 7.5); C(-9, 4, -47, 9, 7, 7.5)
        C(1, 15, -43, 10.5, 9, 9); C(-1, 25, -44.5, 9, 8, 8)
        C(2.5, 33.5, -46.5, 12.5, 4.6, 8.5, yaw: 0.2)
        C(-8, 34.5, -45.5, 5.5, 4, 4.5); C(12, 34.5, -47.5, 5.5, 4, 4.5); C(3, 35.5, -52.5, 6.5, 4.5, 3); C(2, 33, -40, 5.5, 3.6, 3.5)
        plate(12, 29, -39, 7.5, 2.3, 5, yaw: -0.3); plate(-11, 23, -39, 6.5, 2.1, 5, yaw: 0.35)
        // the right arch: spire to the right massif (open water under it)
        C(15, 28, -45, 7, 5, 5.5); C(24, 25.5, -45.5, 7.5, 4.6, 5.5); C(34, 26.5, -46, 8, 6, 6)
        // right massif: a long low cave under a jutting ledge, a peak in the back corner
        C(47, 5, -46, 13, 10, 9); C(61, 5, -47, 12, 11, 8.5); C(68, 5, -32, 6, 6, 8); C(57, 3, -33, 8, 5.5, 6.5)
        C(38, 3, -39, 6, 5, 6)
        C(50, 16, -47, 11, 9, 8.5); C(63, 17, -49, 9, 9, 6.5); C(41, 15, -50, 8, 8, 5.5)
        C(56, 27, -50, 10, 8, 6.5); C(46, 27, -51, 8, 7, 5.5); C(63, 36, -51.5, 7, 8, 5); C(68, 25, -45, 5, 7, 6)
        plate(46, 20.5, -39, 10, 2.5, 6.5, yaw: -0.15)   // the cave's ledge
        plate(60, 24, -41, 7.5, 2.2, 5, yaw: -0.6); plate(52, 33, -45, 7, 2.1, 5, yaw: 0.3)
        // low back pieces between the massifs (no straight view to the back glass at the bottom)
        C(22, 4, -53, 7, 5, 3.2)
        // the pink bubble tip's low rock, front right, never behind an album; rubble on the sand
        C(34, 2.5, -17, 10, 5, 7.5, yaw: 0.3); C(41, 2, -21, 6, 4, 5)
        C(-24, 1, -29, 4, 3, 4); C(21, 1, -31, 5, 3.5, 4); C(-66, 1, -16, 4, 3, 3.5); C(64, 1, -12, 3.5, 2.5, 3)
        C(22, 0.5, -8, 2.2, 1.5, 1.8); C(-28, 0.5, -8, 2, 1.3, 1.6); C(-14, 0.8, -32, 3, 2, 2.6)
        // caves and swim-throughs
        s.tunnels = [
            // the moray's den (left massif): a wide mouth at the sand facing the room, going back 14 cm
            Tunnel(a: SIMD3(-48, 4.5, -31), b: SIMD3(-52, 5.5, -46), r: 5.2),
            Tunnel(a: SIMD3(-55, 4.5, -32), b: SIMD3(-58, 6, -45), r: 4.6),
            // a porthole high in the left massif (the blue shows through)
            Tunnel(a: SIMD3(-57, 30, -38), b: SIMD3(-58, 30, -56), r: 2.8),
            // the right cave: long and low under the ledge, two lobes
            Tunnel(a: SIMD3(41, 7.5, -33), b: SIMD3(50, 8.5, -45), r: 5.0),
            Tunnel(a: SIMD3(50, 7, -33), b: SIMD3(57, 9, -45), r: 4.4),
            // a hole through the spire under the table
            Tunnel(a: SIMD3(-10, 22, -38), b: SIMD3(12, 23, -47), r: 2.6)
        ]
        s.caves = [
            Cave(name: "moray den", mouth: SIMD3(-51.5, 4.5, -31), inside: SIMD3(-54, 5.5, -43), width: 15, height: 9.5, depth: 14,
                 facing: simd_normalize(SIMD3(0.25, 0, 1))),
            Cave(name: "ledge cave", mouth: SIMD3(46, 7.5, -33), inside: SIMD3(52, 8.5, -43), width: 16, height: 9, depth: 13,
                 facing: simd_normalize(SIMD3(-0.45, 0, 1))),
            Cave(name: "left arch", mouth: SIMD3(-23, 20, -40), inside: SIMD3(-23, 20, -48), width: 18, height: 26, depth: 0,
                 facing: SIMD3(0, 0, 1)),
            Cave(name: "right arch", mouth: SIMD3(25, 15, -40), inside: SIMD3(25, 15, -48), width: 16, height: 24, depth: 0,
                 facing: SIMD3(0, 0, 1))
        ]
        s.hostSeat = SIMD3(2.5, 46, -46)
        s.urchinSeat = SIMD3(-36, 16, -40)   // the ledge low on the left massif's inner side
        s.showSeats = [(SIMD3(34, 14, -17), "bta_rose", 30), (SIMD3(-49, 32, -40), "bta_rose", 22)]
        return s
    }
}

final class AQLiveRock {
    let spec: AQLiveRockSpec
    private let sandHeight: (Float, Float) -> Float
    /// Grid step (cm).
    let step: Float

    private struct C {
        var c: SIMD3<Float>; var inv: simd_float3x3; var r: SIMD3<Float>; var rmin: Float; var reach: Float; var seed: Float
        /// Broken faces: planes in the piece's unit space (normal, offset); a piece of rock is never a pebble.
        var planes: [SIMD4<Float>]
    }
    private var chunks: [C] = []
    private var tunnels: [(a: SIMD3<Float>, b: SIMD3<Float>, r: Float)] = []
    // chunks binned on the xz plane
    private let binSize: Float = 8
    private var binLo = SIMD2<Float>(0, 0)
    private var binN = SIMD2<Int>(1, 1)
    private var bins: [[Int32]] = []

    // the sampled field
    private(set) var lo = SIMD3<Float>(-73.5, 0, -56.5)
    private(set) var n = SIMD3<Int>(0, 0, 0)
    private var grid: [Float] = []

    /// Results: world-space caves (resolved to the sand), the host seat, the mesh, the anchors for the reef's decor.
    private(set) var caves: [AQLiveRockSpec.Cave] = []
    private(set) var mesh = AQMesh()
    private(set) var anchors: [(p: SIMD3<Float>, n: SIMD3<Float>, rock: Int)] = []
    /// Footprints on the sand (x, z, radius) for the bed's contact heap and darkening.
    private(set) var footprints: [(x: Float, z: Float, r: Float)] = []
    private(set) var buildSeconds: Double = 0

    init(spec: AQLiveRockSpec, step: Float, sandHeight: @escaping (Float, Float) -> Float) {
        self.spec = spec
        self.step = step
        self.sandHeight = sandHeight
        for (i, ch) in spec.chunks.enumerated() {
            let c = SIMD3(ch.c.x, sandHeight(ch.c.x, ch.c.z) + ch.c.y, ch.c.z)
            let rot = simd_float3x3(simd_quatf(angle: ch.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: ch.tiltZ, axis: SIMD3(0, 0, 1))
                                    * simd_quatf(angle: ch.tiltX, axis: SIMD3(1, 0, 0)))
            var pr = AquariumRandom(seed: UInt64(spec.seed) &+ UInt64(i) &* 7919)
            var planes: [SIMD4<Float>] = []
            for _ in 0..<3 {
                var nrm = simd_normalize(SIMD3(pr.gauss(), pr.gauss() * 0.8 + 0.2, pr.gauss()))
                if nrm.y < -0.4 { nrm.y = -nrm.y }
                planes.append(SIMD4(nrm, pr.range(0.62, 0.9)))
            }
            chunks.append(C(c: c, inv: rot.transpose, r: ch.r, rmin: ch.r.min(), reach: ch.r.max() * 1.3 + 3, seed: Float(i) * 13.7 + 3.1, planes: planes))
        }
        for t in spec.tunnels {
            tunnels.append((SIMD3(t.a.x, sandHeight(t.a.x, t.a.z) + t.a.y, t.a.z), SIMD3(t.b.x, sandHeight(t.b.x, t.b.z) + t.b.y, t.b.z), t.r))
        }
        for cv in spec.caves {
            var c = cv
            c.mouth.y += sandHeight(cv.mouth.x, cv.mouth.z)
            c.inside.y += sandHeight(cv.inside.x, cv.inside.z)
            caves.append(c)
        }
        // bins
        var bl = SIMD2<Float>(repeating: 1e9), bh = SIMD2<Float>(repeating: -1e9)
        for c in chunks { bl = simd_min(bl, SIMD2(c.c.x, c.c.z) - c.reach); bh = simd_max(bh, SIMD2(c.c.x, c.c.z) + c.reach) }
        if chunks.isEmpty { bl = .zero; bh = SIMD2(1, 1) }
        binLo = bl
        binN = SIMD2(Int(((bh.x - bl.x) / binSize).rounded(.up)) + 1, Int(((bh.y - bl.y) / binSize).rounded(.up)) + 1)
        bins = [[Int32]](repeating: [], count: binN.x * binN.y)
        for (k, c) in chunks.enumerated() {
            let a = (SIMD2(c.c.x, c.c.z) - c.reach - binLo) / binSize, b = (SIMD2(c.c.x, c.c.z) + c.reach - binLo) / binSize
            for j in max(0, Int(a.y))...min(binN.y - 1, Int(b.y)) {
                for i in max(0, Int(a.x))...min(binN.x - 1, Int(b.x)) { bins[j * binN.x + i].append(Int32(k)) }
            }
        }
    }

    // MARK: - The field

    @inline(__always) private func smin(_ a: Float, _ b: Float, _ k: Float) -> Float {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }
    @inline(__always) private func smax(_ a: Float, _ b: Float, _ k: Float) -> Float { -smin(-a, -b, k) }

    /// The pieces and the tunnels, no surface detail (the coarse pass).
    private func baseField(_ p: SIMD3<Float>, detail: Bool) -> Float {
        var d: Float = 40
        let bi = SIMD2<Int>(Int((p.x - binLo.x) / binSize), Int((p.z - binLo.y) / binSize))
        if bi.x >= 0, bi.y >= 0, bi.x < binN.x, bi.y < binN.y {
            for k in bins[bi.y * binN.x + bi.x] {
                let c = chunks[Int(k)]
                let w = p - c.c
                if simd_length_squared(w) > c.reach * c.reach { d = smin(d, simd_length(w) - c.reach + 3 + c.rmin * 0.3, 1.6); continue }
                let q = c.inv * w
                let k0 = simd_length(q / c.r), k1 = simd_length(q / (c.r * c.r))
                var e = k1 > 1e-5 ? k0 * (k0 - 1) / k1 : -c.rmin
                // each piece lumpy and broken in its own way (two octaves in the piece's frame, scaled to its size)
                if detail && e < c.rmin * 0.5 + 3 {
                    let s = 1.7 / c.rmin
                    let n1 = AQNoise3.value(q * s + c.seed, seed: spec.seed)
                    let n2 = AQNoise3.value(q * (s * 2.3) + c.seed * 1.7, seed: spec.seed &+ 1)
                    let n3 = 1 - abs(AQNoise3.value(q * (s * 4.1) + c.seed * 0.7, seed: spec.seed &+ 2) * 2 - 1)
                    e -= c.rmin * (0.30 * (n1 - 0.5) + 0.13 * (n2 - 0.5) + 0.07 * (n3 - 0.6))
                    // broken faces: cut by the piece's planes (a rough, slightly stepped fracture, not a flat one)
                    let qn = q / c.r
                    for pl in c.planes {
                        let h = (simd_dot(qn, SIMD3(pl.x, pl.y, pl.z)) - pl.w) * c.rmin
                        e = max(e, h - 0.25 * c.rmin * (n2 - 0.5))
                    }
                }
                d = smin(d, e, 1.0)
            }
        }
        // caves and swim-throughs
        for t in tunnels {
            let pa = p - t.a, ba = t.b - t.a
            let h = max(0, min(1, simd_dot(pa, ba) / max(simd_dot(ba, ba), 1e-6)))
            let e = simd_length(pa - ba * h) - t.r
            d = smax(d, -e, 1.8)
        }
        // never through the glass: flat against the back and side panes
        d = max(d, -(p.z + 54.6))
        d = max(d, abs(p.x) - 71.6)
        return d
    }

    /// Cellular holes: distance to the nearest of one jittered sphere per 5.5 cm cell (radii mostly small, a few big).
    @inline(__always) private func holes(_ p: SIMD3<Float>) -> Float {
        let cs: Float = 5.5
        let g = p / cs
        let f = floor(g)
        let i0 = SIMD3<Int32>(Int32(f.x), Int32(f.y), Int32(f.z))
        var best: Float = 1e9
        for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 {
            let c = SIMD3<Int32>(i0.x + dx, i0.y + dy, i0.z + dz)
            let hx = AQNoise3.hash(c.x, c.y, c.z, spec.seed &+ 11)
            let hy = AQNoise3.hash(c.x, c.y, c.z, spec.seed &+ 12)
            let hz = AQNoise3.hash(c.x, c.y, c.z, spec.seed &+ 13)
            let hr = AQNoise3.hash(c.x, c.y, c.z, spec.seed &+ 14)
            let fp = (SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z)) + SIMD3(hx, hy, hz) * 0.8 + 0.1) * cs
            let r: Float = hr < 0.35 ? 0 : 0.8 + 2.1 * hr * hr * hr
            if r <= 0 { continue }
            best = min(best, simd_length(p - fp) - r)
        } } }
        return best
    }

    /// The full field: pieces, tunnels, lumpy world displacement, ridged erosion and the holes near the surface.
    func field(_ p: SIMD3<Float>) -> Float {
        var d = baseField(p, detail: true)
        if d > 6 || d < -6 { return d }
        let lump = AQNoise3.fbm(p * 0.085, octaves: 2, seed: spec.seed &+ 3) - 0.5
        let rid = 1 - abs(AQNoise3.value(p * 0.31, seed: spec.seed &+ 4) * 2 - 1)
        let fine = 1 - abs(AQNoise3.value(p * 0.62 + 3.3, seed: spec.seed &+ 5) * 2 - 1)
        d -= 2.4 * lump + 1.0 * (rid - 0.55) + 0.45 * (fine - 0.6)
        // holes cut only near the surface (no sealed voids inside the rock); low by the sand, fewer (silt fills them)
        let hd = holes(p) + max(0, -d - 2.8) * 2
        d = smax(d, -hd, 0.7)
        return d
    }

    // MARK: - Lookup

    @inline(__always) private func at(_ i: Int, _ j: Int, _ k: Int) -> Float { grid[(k * n.y + j) * n.x + i] }

    /// Trilinear lookup of the sampled field (cm, positive outside). Outside the sampled box: the box distance (the
    /// rock never leaves it).
    func distance(to p: SIMD3<Float>) -> Float {
        guard !grid.isEmpty else { return 1e9 }
        let g = (p - lo) / step
        let mx = SIMD3<Float>(Float(n.x - 1) - 0.001, Float(n.y - 1) - 0.001, Float(n.z - 1) - 0.001)
        let gi = simd_clamp(g, .zero, mx)
        let i0 = SIMD3<Int>(Int(gi.x), Int(gi.y), Int(gi.z))
        let f = gi - SIMD3(Float(i0.x), Float(i0.y), Float(i0.z))
        let c00 = at(i0.x, i0.y, i0.z) + (at(i0.x + 1, i0.y, i0.z) - at(i0.x, i0.y, i0.z)) * f.x
        let c10 = at(i0.x, i0.y + 1, i0.z) + (at(i0.x + 1, i0.y + 1, i0.z) - at(i0.x, i0.y + 1, i0.z)) * f.x
        let c01 = at(i0.x, i0.y, i0.z + 1) + (at(i0.x + 1, i0.y, i0.z + 1) - at(i0.x, i0.y, i0.z + 1)) * f.x
        let c11 = at(i0.x, i0.y + 1, i0.z + 1) + (at(i0.x + 1, i0.y + 1, i0.z + 1) - at(i0.x, i0.y + 1, i0.z + 1)) * f.x
        let c0 = c00 + (c10 - c00) * f.y, c1 = c01 + (c11 - c01) * f.y
        let inside = c0 + (c1 - c0) * f.z
        let out = simd_length(g - gi) * step
        return out > 0 ? max(inside, 0) + out : inside
    }

    func gradient(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let e = step * 0.5
        let g = SIMD3<Float>(distance(to: p + SIMD3(e, 0, 0)) - distance(to: p - SIMD3(e, 0, 0)),
                             distance(to: p + SIMD3(0, e, 0)) - distance(to: p - SIMD3(0, e, 0)),
                             distance(to: p + SIMD3(0, 0, e)) - distance(to: p - SIMD3(0, 0, e)))
        let l = simd_length(g)
        return l > 1e-6 ? g / l : SIMD3(0, 1, 0)
    }

    // MARK: - Build

    func build() {
        let t0 = Date()
        // the box: the whole tank floor to above the highest piece
        var top: Float = 10
        for c in chunks { top = max(top, c.c.y + c.r.max() + 4) }
        lo = SIMD3(-73.5, 0, -56.5)
        let hi = SIMD3<Float>(73.5, min(72, top), -1)
        n = SIMD3(Int(((hi.x - lo.x) / step).rounded(.up)) + 1, Int(((hi.y - lo.y) / step).rounded(.up)) + 1, Int(((hi.z - lo.z) / step).rounded(.up)) + 1)
        // coarse pass: every 4th point, pieces only
        let B = 4
        let cn = SIMD3<Int>((n.x - 1) / B + 2, (n.y - 1) / B + 2, (n.z - 1) / B + 2)
        var coarse = [Float](repeating: 40, count: cn.x * cn.y * cn.z)
        let lo0 = lo, st = step
        coarse.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: cn.z) { k in
                for j in 0..<cn.y { for i in 0..<cn.x {
                    let p = lo0 + SIMD3(Float(i * B), Float(j * B), Float(k * B)) * st
                    buf[(k * cn.y + j) * cn.x + i] = self.baseField(p, detail: false)
                } }
            }
        }
        // fine pass: blocks near the surface get the full field; the rest the coarse value interpolated
        grid = [Float](repeating: 40, count: n.x * n.y * n.z)
        let nn = n
        let near = Float(B) * st * 1.9 + 7
        grid.withUnsafeMutableBufferPointer { gbuf in
            DispatchQueue.concurrentPerform(iterations: cn.z - 1) { bk in
                for bj in 0..<(cn.y - 1) { for bi in 0..<(cn.x - 1) {
                    var mn: Float = 1e9, mxv: Float = -1e9
                    for dk in 0...1 { for dj in 0...1 { for di in 0...1 {
                        let v = coarse[((bk + dk) * cn.y + bj + dj) * cn.x + bi + di]
                        mn = min(mn, v); mxv = max(mxv, v)
                    } } }
                    let full = mn < near && mxv > -near
                    for k in (bk * B)..<min(nn.z, bk * B + B) { for j in (bj * B)..<min(nn.y, bj * B + B) { for i in (bi * B)..<min(nn.x, bi * B + B) {
                        let v: Float
                        if full {
                            v = self.field(lo0 + SIMD3(Float(i), Float(j), Float(k)) * st)
                        } else {
                            let fx = Float(i - bi * B) / Float(B), fy = Float(j - bj * B) / Float(B), fz = Float(k - bk * B) / Float(B)
                            func cv(_ a: Int, _ b: Int, _ c: Int) -> Float { coarse[((bk + c) * cn.y + bj + b) * cn.x + bi + a] }
                            let x00 = cv(0, 0, 0) + (cv(1, 0, 0) - cv(0, 0, 0)) * fx, x10 = cv(0, 1, 0) + (cv(1, 1, 0) - cv(0, 1, 0)) * fx
                            let x01 = cv(0, 0, 1) + (cv(1, 0, 1) - cv(0, 0, 1)) * fx, x11 = cv(0, 1, 1) + (cv(1, 1, 1) - cv(0, 1, 1)) * fx
                            let y0 = x00 + (x10 - x00) * fy, y1 = x01 + (x11 - x01) * fy
                            v = y0 + (y1 - y0) * fz
                        }
                        gbuf[(k * nn.y + j) * nn.x + i] = v
                    } } }
                } }
            }
        }
        polygonize()
        shade()
        findFootprints()
        buildSeconds = Date().timeIntervalSince(t0)
    }

    /// Surface nets: one vertex per cell the surface crosses (the mean of its edge crossings, then pulled onto the
    /// surface), one quad per grid edge the surface crosses.
    private func polygonize() {
        let nx = n.x, ny = n.y, nz = n.z
        let cx = nx - 1, cy = ny - 1, cz = nz - 1
        var cellVert = [Int32](repeating: -1, count: cx * cy * cz)
        var pos: [SIMD3<Float>] = []
        pos.reserveCapacity(60_000)
        let corners: [SIMD3<Int>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(0, 1, 1), SIMD3(1, 1, 1)]
        let edges: [(Int, Int)] = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
        // the floor of the box is under the sand: no faces there (the open bottom is never seen)
        var v = [Float](repeating: 0, count: 8)
        for k in 0..<cz { for j in 0..<cy { for i in 0..<cx {
            // quick reject on the two diagonal corners' magnitudes (no surface can cross a cell both far from it)
            let a0 = at(i, j, k)
            if abs(a0) > step * 3.2 { continue }
            var neg = 0
            for ci in 0..<8 {
                let o = corners[ci]
                let x = at(i + o.x, j + o.y, k + o.z)
                v[ci] = x
                if x < 0 { neg += 1 }
            }
            if neg == 0 || neg == 8 { continue }
            var acc = SIMD3<Float>.zero
            var cnt: Float = 0
            for (a, b) in edges where (v[a] < 0) != (v[b] < 0) {
                let t = v[a] / (v[a] - v[b])
                let pa = SIMD3<Float>(Float(corners[a].x), Float(corners[a].y), Float(corners[a].z))
                let pb = SIMD3<Float>(Float(corners[b].x), Float(corners[b].y), Float(corners[b].z))
                acc += pa + (pb - pa) * t
                cnt += 1
            }
            let local = acc / cnt
            cellVert[(k * cy + j) * cx + i] = Int32(pos.count)
            pos.append(lo + (SIMD3(Float(i), Float(j), Float(k)) + local) * step)
        } } }
        // pull each vertex onto the surface (two Newton steps on the sampled field)
        for vi in pos.indices {
            var p = pos[vi]
            for _ in 0..<2 {
                let d = distance(to: p)
                if abs(d) < 0.01 { break }
                p -= gradient(p) * d
            }
            pos[vi] = p
        }
        var idx: [UInt32] = []
        idx.reserveCapacity(pos.count * 6)
        func cell(_ i: Int, _ j: Int, _ k: Int) -> Int32 {
            guard i >= 0, j >= 0, k >= 0, i < cx, j < cy, k < cz else { return -1 }
            return cellVert[(k * cy + j) * cx + i]
        }
        func quad(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, outward: SIMD3<Float>) {
            guard a >= 0, b >= 0, c >= 0, d >= 0 else { return }
            let pa = pos[Int(a)], pb = pos[Int(b)], pc = pos[Int(c)], pd = pos[Int(d)]
            let nrm = simd_cross(pc - pa, pd - pb)
            // split along the shorter diagonal
            let flip = simd_dot(nrm, outward) < 0
            let (A, B, Cc, D) = flip ? (a, d, c, b) : (a, b, c, d)
            if simd_distance_squared(pa, pc) < simd_distance_squared(pb, pd) {
                idx.append(UInt32(A)); idx.append(UInt32(B)); idx.append(UInt32(Cc))
                idx.append(UInt32(A)); idx.append(UInt32(Cc)); idx.append(UInt32(D))
            } else {
                idx.append(UInt32(A)); idx.append(UInt32(B)); idx.append(UInt32(D))
                idx.append(UInt32(B)); idx.append(UInt32(Cc)); idx.append(UInt32(D))
            }
        }
        for k in 0..<nz { for j in 0..<ny { for i in 0..<nx {
            let v0 = at(i, j, k)
            // x edge
            if i + 1 < nx {
                let v1 = at(i + 1, j, k)
                if (v0 < 0) != (v1 < 0) {
                    quad(cell(i, j - 1, k - 1), cell(i, j, k - 1), cell(i, j, k), cell(i, j - 1, k), outward: SIMD3(v0 < 0 ? 1 : -1, 0, 0))
                }
            }
            if j + 1 < ny {
                let v1 = at(i, j + 1, k)
                if (v0 < 0) != (v1 < 0) {
                    quad(cell(i - 1, j, k - 1), cell(i, j, k - 1), cell(i, j, k), cell(i - 1, j, k), outward: SIMD3(0, v0 < 0 ? 1 : -1, 0))
                }
            }
            if k + 1 < nz {
                let v1 = at(i, j, k + 1)
                if (v0 < 0) != (v1 < 0) {
                    quad(cell(i - 1, j - 1, k), cell(i, j - 1, k), cell(i, j, k), cell(i - 1, j, k), outward: SIMD3(0, 0, v0 < 0 ? 1 : -1))
                }
            }
        } } }
        mesh = AQMesh()
        mesh.pos = pos
        mesh.idx = idx
        mesh.nrm = pos.map { gradient($0) }
    }

    /// Colour and occlusion per vertex; anchors for the decor.
    private func shade() {
        let count = mesh.pos.count
        var col = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: count)
        var uv = [SIMD2<Float>](repeating: SIMD2(1, 0), count: count)
        let seed = spec.seed
        let pos = mesh.pos, nrm = mesh.nrm
        col.withUnsafeMutableBufferPointer { cbuf in
            uv.withUnsafeMutableBufferPointer { ubuf in
                DispatchQueue.concurrentPerform(iterations: 16) { part in
                    var vi = part
                    while vi < count {
                        let p = pos[vi], nv = nrm[vi]
                        // ambient occlusion: how much rock is close in front of the face
                        var occ: Float = 0
                        for (s, w) in [(Float(1.2), Float(0.30)), (2.6, 0.25), (5.0, 0.25), (9.0, 0.2)] {
                            let d = self.distance(to: p + nv * s)
                            occ += w * max(0, (s - d) / s)
                        }
                        // sky: rock overhead (under a ledge, in a cave) keeps the light off
                        var sky: Float = 1
                        for s in [Float(4), 10, 20] {
                            let q = p + nv * 1.2 + SIMD3(0, s, 0)
                            if q.y < 72 && self.distance(to: q) < 0.5 { sky -= 0.24 }
                        }
                        let ao = max(0.05, min(1, (1 - occ * 1.25) * max(0.2, sky)))
                        let sy = self.sandHeight(p.x, p.z)
                        let lowK = 1 - aqSmoothstep(1, 9, p.y - sy)
                        // coralline crust: big ragged patches, mostly on exposed and lit faces
                        let lo = AQNoise3.fbm(p * 0.06, octaves: 3, seed: seed &+ 21)
                        let mid = AQNoise3.value(p * 0.21, seed: seed &+ 22)
                        let up = aqSmoothstep(-0.3, 0.8, nv.y)
                        let field = lo * 1.1 + mid * 0.35 + up * 0.35 + ao * 0.3 - lowK * 0.4
                        let crust = aqSmoothstep(0.98, 1.12, field)
                        let hue = AQNoise3.fbm(p * 0.035 + 7.3, octaves: 2, seed: seed &+ 23)
                        var coral = simd_mix(SIMD3<Float>(0.86, 0.36, 0.56), SIMD3<Float>(0.50, 0.22, 0.62), SIMD3(repeating: aqSmoothstep(0.35, 0.65, hue)))
                        coral = simd_mix(coral, SIMD3(0.40, 0.11, 0.24), SIMD3(repeating: aqSmoothstep(0.62, 0.8, mid) * 0.8))   // maroon plates
                        coral = simd_mix(coral, SIMD3(0.92, 0.62, 0.78), SIMD3(repeating: aqSmoothstep(0.75, 0.9, AQNoise3.value(p * 0.9, seed: seed &+ 24)) * 0.5)) // pale growing edges
                        // bare rock: cream and tan, an olive film low down and in the shade, a little rust
                        let tone = AQNoise3.value(p * 0.12, seed: seed &+ 25)
                        var bare = simd_mix(SIMD3<Float>(0.80, 0.72, 0.58), SIMD3<Float>(0.62, 0.55, 0.44), SIMD3(repeating: tone))
                        let film = max(lowK * 0.8, (1 - ao) * 0.5) * aqSmoothstep(0.3, 0.6, AQNoise3.value(p * 0.17, seed: seed &+ 26))
                        bare = simd_mix(bare, SIMD3(0.30, 0.31, 0.18), SIMD3(repeating: film))
                        // sponges and encrusting colour in the shadows: a few small orange, yellow and blue spots
                        let sp = AQNoise3.value(p * 0.5, seed: seed &+ 27)
                        let spot = aqSmoothstep(0.86, 0.92, sp) * (1 - up * 0.6)
                        let spotCol = simd_mix(SIMD3<Float>(0.90, 0.42, 0.10), SIMD3<Float>(0.85, 0.75, 0.20), SIMD3(repeating: AQNoise3.value(p * 0.11, seed: seed &+ 28)))
                        var c = simd_mix(bare, coral, SIMD3(repeating: crust))
                        c = simd_mix(c, spotCol, SIMD3(repeating: spot * 0.85))
                        cbuf[vi] = SIMD4(c, 1)
                        ubuf[vi] = SIMD2(ao, crust)
                        vi += 16
                    }
                }
            }
        }
        mesh.col = col
        mesh.uv = uv
        // anchors for the living decor: every few vertices, up off the sand, out of the deep shade
        anchors = []
        var i = 0
        while i < count {
            let p = mesh.pos[i]
            if p.y - sandHeight(p.x, p.z) > 1.0 && uv[i].x > 0.35 {
                var best = 0
                var bd: Float = 1e9
                for (k, c) in chunks.enumerated() { let d = simd_distance(c.c, p); if d < bd { bd = d; best = k } }
                anchors.append((p, mesh.nrm[i], best))
            }
            i += 5
        }
    }

    private func findFootprints() {
        footprints = []
        var x: Float = -70
        while x <= 70 {
            var z: Float = -54
            while z <= -3 {
                let y = sandHeight(x, z) + 0.6
                if distance(to: SIMD3(x, y, z)) < -0.5, distance(to: SIMD3(x, y + 3, z)) > -6 { footprints.append((x, z, 3.6)) }
                z += 5
            }
            x += 5
        }
    }

    // MARK: - Material

    func material(medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        m.roughness.contents = NSNumber(value: 0.86)
        m.metalness.contents = NSNumber(value: 0)
        medium.apply(to: m, extra: [.surface: AQLiveRock.surface])
        if let a = AquariumAssets.image("textures/dragon_albedo.jpg"), let nm = AquariumAssets.image("textures/dragon_normal.png") {
            let pa = SCNMaterialProperty(contents: a); pa.wrapS = .repeat; pa.wrapT = .repeat; pa.mipFilter = .linear
            let pn = SCNMaterialProperty(contents: nm); pn.wrapS = .repeat; pn.wrapT = .repeat; pn.mipFilter = .linear
            m.setValue(pa, forKey: "aq_lrAlb")
            m.setValue(pn, forKey: "aq_lrNrm")
            m.setValue(NSNumber(value: 1), forKey: "aq_lrTex")
        } else {
            m.setValue(NSNumber(value: 0), forKey: "aq_lrTex")
        }
        m.setValue(NSNumber(value: 1.0 / 17.0), forKey: "aq_lrScale")
        m.setValue(NSNumber(value: medium.zScale), forKey: "aq_lrZ")
        return m
    }

    /// The surface: the porous photo texture (triplanar, two scales) for pores and grain, the per-vertex crust and
    /// occlusion, pores dark and soft-edged, the crust smoother and a little glossier. (The token aq_coralline marks
    /// it as already carrying the coralline, so the mood controller does not append its own patch shader.)
    static let surface = """
    #pragma arguments
    texture2d<float> aq_lrAlb;
    texture2d<float> aq_lrNrm;
    float aq_lrTex;
    float aq_lrScale;
    float aq_lrZ;

    #pragma body
    {   // aq_coralline (live rock, AquariumReefRock.swift)
        float2 lrV = _surface.diffuseTexcoord;     // x: occlusion, y: crust
        float lrAO = lrV.x, lrCrust = lrV.y;
        float3 lrP = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        lrP.z /= aq_lrZ;
        float3 lrN = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 lrW = pow(abs(lrN), float3(4.0));
        lrW /= (lrW.x + lrW.y + lrW.z);
        float3 lrC = _surface.diffuse.rgb;
        float lrPore = 0.0, lrGrain = 0.5;
        if (aq_lrTex > 0.5) {
            constexpr sampler s(filter::linear, mip_filter::linear, address::repeat);
            float2 ux = lrP.zy * aq_lrScale, uy = lrP.xz * aq_lrScale + 0.37, uz = lrP.xy * aq_lrScale + 0.71;
            float3 a1 = aq_lrAlb.sample(s, ux).rgb * lrW.x + aq_lrAlb.sample(s, uy).rgb * lrW.y + aq_lrAlb.sample(s, uz).rgb * lrW.z;
            float2 vx = ux * 2.7 + 0.13, vy = uy * 2.7 + 0.41, vz = uz * 2.7 + 0.29;
            float3 a2 = aq_lrAlb.sample(s, vx).rgb * lrW.x + aq_lrAlb.sample(s, vy).rgb * lrW.y + aq_lrAlb.sample(s, vz).rgb * lrW.z;
            float l1 = dot(a1, float3(0.3, 0.5, 0.2)), l2 = dot(a2, float3(0.3, 0.5, 0.2));
            lrGrain = l1 * 0.6 + l2 * 0.4;
            // the texture's dark pits are the pores; the crust fills the small ones
            lrPore = (1.0 - smoothstep(0.12, 0.34, l1)) * 0.85 + (1.0 - smoothstep(0.10, 0.30, l2)) * 0.5 * (1.0 - lrCrust * 0.7);
            lrPore = saturate(lrPore);
            float3 nx = aq_lrNrm.sample(s, ux).xyz * 2.0 - 1.0;
            float3 ny = aq_lrNrm.sample(s, uy).xyz * 2.0 - 1.0;
            float3 nz = aq_lrNrm.sample(s, uz).xyz * 2.0 - 1.0;
            float bump = 1.5 - 0.6 * lrCrust;
            nx.xy *= bump; ny.xy *= bump; nz.xy *= bump;
            float3 bx = float3(nx.xy + lrN.zy, lrN.x);
            float3 by = float3(ny.xy + lrN.xz, lrN.y);
            float3 bz = float3(nz.xy + lrN.xy, lrN.z);
            float3 wn = normalize(bx.zyx * lrW.x + by.xzy * lrW.y + bz.xyz * lrW.z);
            _surface.normal = normalize((scn_frame.viewTransform * float4(wn, 0.0)).xyz);
        }
        // grain: brighter knobs, darker hollows; pores dark (their walls catch a little light at the rim)
        lrC *= 0.72 + 0.62 * lrGrain;
        lrC *= 1.0 - 0.65 * lrPore;
        // fine speckle in the crust (tiny pale and dark flecks)
        float lrSp = sin(dot(lrP, float3(4.7, 3.9, -4.3))) * sin(dot(lrP, float3(-3.7, 5.1, 4.1)));
        lrC *= 1.0 + lrSp * 0.07 * lrCrust;
        // occlusion: the caves and crevices dark, the direct light too (the shadow map is too soft to close a cave)
        lrC *= mix(0.2, 1.0, lrAO);
        _surface.diffuse.rgb = lrC;
        _surface.ambientOcclusion = lrAO * (1.0 - 0.6 * lrPore);
        // coralline algae fluoresce a little under blue light (a dusky pink-violet, never a glow)
        _surface.emission.rgb += _surface.diffuse.rgb * float3(0.9, 0.35, 1.0) * lrCrust * lrAO * 0.10;
        _surface.roughness = mix(0.9, 0.62, lrCrust) + lrPore * 0.08;
    }
    """
}
