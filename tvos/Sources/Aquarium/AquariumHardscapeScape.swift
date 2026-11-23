import Foundation
import SceneKit
import simd

/// The aquascape's hardscape: a branching spiderwood piece, a stacked rock group with a crayfish cave,
/// moss and anubias spots for the plants, a signed distance field for fish avoidance and sleeve
/// collision, and the named landing spots for sleeves.
///
/// Geometry: wood is tubes swept along seeded Catmull-Rom arms (KSK's driftwood generator, adapted with
/// permission: elliptical, fluted, knotted sections, flared base, tapered tips) plus generated twigs,
/// with a generated wood-grain texture and normal map; rocks are displaced icospheres (low broad shape,
/// ridged seams, broken flat faces, dragon-stone pits or seiryu strata), triplanar-textured with the
/// generated stone texture. One draw call for all wood, one for all rock.
public final class AquariumScape: AquariumHardscape, AquariumSleeveLandingSpots {
    public let node = SCNNode()
    public private(set) var landingSpots: [AquariumLandingSpot] = []
    /// Centre of the cave mouth (true cm, at the opening on the sand), its width and height.
    public private(set) var cave: (mouth: SIMD3<Float>, inside: SIMD3<Float>, width: Float, height: Float) = (.zero, .zero, 0, 0)
    /// (x, z, radius) footprints on the sand, for the bed's contact darkening.
    private(set) var contacts: [(x: Float, z: Float, r: Float)] = []
    /// Up-facing points on the wood (position, outward normal, branch radius) for moss.
    private(set) var mossSpots: [(p: SIMD3<Float>, n: SIMD3<Float>, r: Float)] = []
    /// Points on the chosen branches (and the capstone) where anubias rhizomes sit.
    private(set) var anubiasSpots: [(p: SIMD3<Float>, n: SIMD3<Float>)] = []
    public private(set) var triangleCount = 0
    /// Overnight (reef): the live rock built from `comp.liveRock` (nil elsewhere): its caves, seats and field.
    private(set) var liveRock: AQLiveRock?
    /// Surface points on the stones (position, outward normal, rock index) for the living decor.
    private(set) var rockAnchors: [(p: SIMD3<Float>, n: SIMD3<Float>, rock: Int)] = []

    let comp: AquariumComposition
    let tank: AquariumTankSpec
    private let sandHeight: (Float, Float) -> Float

    // SDF pieces
    private struct Seg { var a: SIMD3<Float>; var b: SIMD3<Float>; var ra: Float; var rb: Float; var branch: Int }
    private var segs: [Seg] = []
    private var branchBoxes: [(lo: SIMD3<Float>, hi: SIMD3<Float>)] = []
    private struct RockSDF { var c: SIMD3<Float>; var rot: simd_float3x3; var inv: simd_float3x3; var radii: SIMD3<Float>; var table: [Float]; var reach: Float }
    private var rockSDF: [RockSDF] = []
    /// Each stone's vertices in the combined rock mesh (for the occlusion bake).
    private var rockVertexRanges: [Range<Int>] = []
    private let tw = 64, th = 32
    // baked grid
    private var grid: [Float] = []
    private let gLo = SIMD3<Float>(-74, -2, -57)
    private let gStep: Float = 1.5
    private var gN = SIMD3<Int>(0, 0, 0)

    init(composition: AquariumComposition, tank: AquariumTankSpec, sandHeight: @escaping (Float, Float) -> Float) {
        comp = composition
        self.tank = tank
        self.sandHeight = sandHeight
        node.name = "hardscape"
    }

    // MARK: - Build

    /// Geometry level (overnight hardscape round): 2 the densest wood (more sides, closer rings, more twigs on
    /// spiderwood), 1 the Apple TV preset. Set by the scene before `build`.
    var detail = 2

    func build(medium: AquariumMedium) {
        let t0 = Date()
        var rockMesh = buildRocks()
        var woodMesh = buildWood()
        triangleCount = rockMesh.triangleCount + woodMesh.triangleCount

        // overnight (reef): the Night Reef's live rock, one distance field with caves and holes (AquariumReefRock.swift)
        if let spec = comp.liveRock {
            let lr = AQLiveRock(spec: spec, step: 0.9, sandHeight: sandHeight)
            lr.build()
            liveRock = lr
            let g = lr.mesh.geometry()
            g.materials = [lr.material(medium: medium)]
            let ln = SCNNode(geometry: g)
            // (not "hardscape.rocks": the mood controller must not darken it to 0.38 under actinic nor add its coralline)
            ln.name = "hardscape.liverock"
            node.addChildNode(ln)
            triangleCount += lr.mesh.triangleCount
            let off = comp.rocks.count
            rockAnchors += lr.anchors.map { ($0.p, $0.n, $0.rock + off) }
            contacts += lr.footprints
            if let c = lr.caves.first, c.depth > 0 { cave = (c.mouth, c.inside, c.width, c.height) }
            print(String(format: "Aquarium: live rock built in %.2f s (%d tris, %d anchors, %d caves)", lr.buildSeconds, lr.mesh.triangleCount, lr.anchors.count, lr.caves.count))
        }

        // the distance grid (with the live rock in it) first: the occlusion bake below reads it (wood in the rock's
        // crevices, stone under stone)
        bakeGrid()
        bakeRockOcclusion(&rockMesh)
        bakeOcclusion(&woodMesh, strength: 0.8)

        let wg = woodMesh.geometry()
        wg.materials = [AquariumScape.woodMaterial(medium: medium)]
        let wn = SCNNode(geometry: wg)
        wn.name = "hardscape.wood"
        node.addChildNode(wn)

        if rockMesh.triangleCount > 0 {
            let rg = rockMesh.geometry()
            rg.materials = [AquariumScape.rockMaterial(stone: comp.stone, medium: medium)]
            let rn = SCNNode(geometry: rg)
            rn.name = "hardscape.rocks"
            node.addChildNode(rn)
        }

        if cave.width > 0 && liveRock == nil { node.addChildNode(caveShade()) }
        resolveLandings()
        print(String(format: "Aquarium: hardscape %@ built in %.2f s (%d tris, %d wood segments, %d rocks, detail %d)",
                     comp.choice.rawValue, Date().timeIntervalSince(t0), triangleCount, segs.count, rockSDF.count, detail))
    }

    /// Ambient occlusion baked into the vertex colours from the hardscape's own distance field and the bed: each
    /// vertex looks out along its normal at 1.6 to 11 cm and darkens by how much nearer the nearest surface (another
    /// stone, the wood, the gravel) is than the step. Crevices between stones, the cave, the underside of the
    /// capstone, the wood where it rests on stone and every base at the gravel go dark the way they do in a photo,
    /// on every tier (the SSAO pass is off on the TV). Build time only.
    private static let aoSteps: [Float] = [1.6, 3.2, 6.0, 11.0]
    private static let aoWeights: [Float] = [0.34, 0.30, 0.22, 0.14]

    /// Distance from p to a stone along the ray from its centre (true cm): unlike the radial table's conservative
    /// `exactDistance` term (scaled by the smallest radius), it does not make a long slab's ends look buried.
    @inline(__always) private func rockRayDistance(_ r: RockSDF, _ p: SIMD3<Float>) -> Float {
        let lp = r.inv * (p - r.c)
        let q = lp / r.radii
        let l = simd_length(q)
        if l < 1e-4 { return -r.radii.min() }
        let u = q / l
        return (l - r.table[tableIndex(u)]) * simd_length(r.radii * u)
    }

    /// The stones' occlusion, stone by stone, from the exact pieces near each one (its own big hollows, the
    /// neighbouring stones, the wood) and the bed.
    private func bakeRockOcclusion(_ m: inout AQMesh) {
        for (k, range) in rockVertexRanges.enumerated() where k < rockSDF.count {
            let r = rockSDF[k]
            let lo = r.c - (r.reach + 12), hi = r.c + (r.reach + 12)
            let near = segs.filter { sg in
                let a = simd_min(sg.a, sg.b) - max(sg.ra, sg.rb), b = simd_max(sg.a, sg.b) + max(sg.ra, sg.rb)
                return a.x < hi.x && a.y < hi.y && a.z < hi.z && b.x > lo.x && b.y > lo.y && b.z > lo.z
            }
            let others = rockSDF.indices.filter { $0 != k && simd_length(rockSDF[$0].c - r.c) < rockSDF[$0].reach + r.reach + 12 }.map { rockSDF[$0] }
            for i in range {
                let p = m.pos[i], n = m.nrm[i]
                let sy = sandHeight(p.x, p.z)
                var occ: Float = 0
                for s in 0..<AquariumScape.aoSteps.count {
                    let st = AquariumScape.aoSteps[s]
                    let q = p + n * st
                    var d = min(q.y - sy, rockRayDistance(r, q))
                    for o in others { d = min(d, rockRayDistance(o, q)) }
                    for sg in near {
                        let pa = q - sg.a, ba = sg.b - sg.a
                        let h = max(0, min(1, simd_dot(pa, ba) / max(simd_dot(ba, ba), 1e-6)))
                        d = min(d, simd_length(pa - ba * h) - (sg.ra + (sg.rb - sg.ra) * h) / 1.05)
                    }
                    occ += AquariumScape.aoWeights[s] * max(0, min(1, (st - d) / st))
                }
                let ao = max(0.25, 1 - 1.1 * occ)
                let c = m.col[i]
                m.col[i] = SIMD4(c.x * ao, c.y * ao, c.z * ao, c.w)
            }
        }
    }

    private func bakeOcclusion(_ m: inout AQMesh, strength: Float) {
        let steps: [Float] = [1.6, 3.2, 6.0, 11.0]
        let weights: [Float] = [0.34, 0.30, 0.22, 0.14]
        for i in m.pos.indices {
            let p = m.pos[i], n = m.nrm[i]
            let sy = sandHeight(p.x, p.z)
            var occ: Float = 0
            for k in 0..<steps.count {
                let s = steps[k]
                let q = p + n * s
                let d = min(distance(to: q), q.y - sy)
                occ += weights[k] * max(0, min(1, (s - d) / s))
            }
            let ao = max(0.22, 1 - strength * 1.25 * occ)
            let c = m.col[i]
            m.col[i] = SIMD4(c.x * ao, c.y * ao, c.z * ao, c.w)
        }
    }

    public func update(context: AquariumContext) {}

    // MARK: - Wood

    private func buildWood() -> AQMesh {
        var mesh = AQMesh()
        var r = AquariumRandom(seed: UInt64(comp.wood.first?.seed ?? 1))
        var branches = comp.wood
        // spiderwood (many thin arms) is busy with twigs; the top tier grows more of them, and twigs off twigs
        let thinArms = comp.wood.filter { $0.r0 < 3.2 }.count
        let busy = detail >= 2 && thinArms >= 5
        func grow(from c: [SIMD3<Float>], at i: Int, parentRadius: Float, length: ClosedRange<Float>, minRadius: Float) -> AQBranchSpec? {
            let fr = AQCurve.frames(c)[i]
            let ang = r.range(0, 2 * Float.pi)
            var dir = simd_normalize(fr.t * 0.6 + (fr.n * cos(ang) + fr.b * sin(ang)) * 0.8 + SIMD3(0, 0.12, 0))
            let len = r.range(length.lowerBound, length.upperBound)
            var pts = [c[i]]
            var p = c[i]
            for _ in 0..<4 {
                // twigs kink: a real twig changes direction at each old bud
                dir = simd_normalize(dir + SIMD3(r.gauss() * 0.42, r.gauss() * 0.22 + 0.03, r.gauss() * 0.42))
                p += dir * len / 4
                p.y = min(p.y, tank.waterline - 1.5)
                p.x = max(-tank.width / 2 + 2, min(tank.width / 2 - 2, p.x))
                p.z = max(-tank.depth + 2, min(-3, p.z))
                pts.append(p)
            }
            // a twig across a landing spot would end up across a cover: those are never grown
            if pts.contains(where: { inLandingColumn($0) }) { return nil }
            return AQBranchSpec(points: pts, r0: max(minRadius, min(0.6, parentRadius * 0.4)), r1: 0.12, seed: UInt32(truncatingIfNeeded: r.next()))
        }
        for (bi, b) in comp.wood.enumerated() where bi > 0 || comp.wood.count == 1 {
            let c = AQCurve.sample(b.points, step: 1)
            let n = Int(r.range(2, 4.99)) + (busy ? Int(r.range(2, 4.99)) : 0)
            for _ in 0..<n {
                let i = Int(r.range(0.25, 0.9) * Float(c.count - 1))
                let rad = AquariumScape.radiusAt(b, Float(i) / Float(c.count - 1))
                guard let tw = grow(from: c, at: i, parentRadius: rad, length: 8...20, minRadius: 0.2) else { continue }
                branches.append(tw)
                if busy && tw.r0 > 0.35 && r.unit() < 0.6 {
                    let tc = AQCurve.sample(tw.points, step: 1)
                    let j = Int(r.range(0.35, 0.7) * Float(tc.count - 1))
                    if let sub = grow(from: tc, at: j, parentRadius: tw.r0 * 0.7, length: 4...9, minRadius: 0.15) { branches.append(sub) }
                }
            }
        }
        // where one branch springs from another, the parent swells (the wood grew round the fork)
        let starts = branches.map { $0.points[0] }
        for (bi, b) in branches.enumerated() {
            let others = starts.enumerated().filter { $0.offset != bi }.map { $0.element }
            mesh.append(tube(b, index: bi, primary: bi < comp.wood.count, junctions: others, childRadius: branches.map { $0.r0 }))
        }
        return mesh
    }

    static func radiusAt(_ b: AQBranchSpec, _ t: Float) -> Float { b.r0 + (b.r1 - b.r0) * pow(t, 0.8) }

    private func tube(_ b: AQBranchSpec, index bi: Int, primary: Bool, junctions: [SIMD3<Float>], childRadius: [Float]) -> AQMesh {
        var m = AQMesh()
        let fine = detail >= 2
        let c = AQCurve.sample(b.points, step: fine ? 0.34 : 0.45)
        let fr = AQCurve.frames(c)
        let N = c.count
        var len: Float = 0
        var arc = [Float](repeating: 0, count: N)
        for i in 1..<N { len += simd_length(c[i] - c[i - 1]); arc[i] = len }
        let M0 = b.r0 > 3 ? 30 : (b.r0 > 1.5 ? 22 : (b.r0 > 0.7 ? 14 : (b.r0 > 0.3 ? 9 : 7)))
        let M = fine ? Int(Float(M0) * 1.4) : M0
        let s = Float(b.seed % 997) * 0.37
        let flat = 0.12 + 0.2 * AQNoise.hash(Int32(bi), 3, b.seed)
        let meanR = (b.r0 + b.r1) * 0.5
        let reps = max(1, (2 * Float.pi * meanR / 11).rounded())
        // a thick primary arm ends where it broke off: blunt, splintered, the pale end grain showing
        // an arm whose tip runs into another primary arm (the arch's two halves meeting) is one piece of wood there:
        // no taper, no break, the tip carried on a little into the other arm
        let tipP = b.points.last!
        let joined = primary && comp.wood.enumerated().contains { k, o in
            k != bi && o.points.contains { simd_length($0 - tipP) < b.r1 + o.r1 + 1.5 }
        }
        let broken = primary && b.r1 >= 0.6 && !joined
        // knots
        var knots = [(t: Float, a: Float, h: Float)]()
        let nk = 1 + Int(len / 11)
        for k in 0..<nk {
            knots.append((AQNoise.hash(Int32(k), 7, b.seed), AQNoise.hash(Int32(k), 8, b.seed) * 2 * Float.pi, 0.14 + 0.3 * AQNoise.hash(Int32(k), 9, b.seed)))
        }
        // forks on this branch (other branches' starts within reach of the curve)
        var forks = [(i: Int, r: Float)]()
        for (k, j) in junctions.enumerated() {
            var best: Float = 1e9, bestI = 0
            for i in stride(from: 0, to: N, by: 2) { let d = simd_length_squared(c[i] - j); if d < best { best = d; bestI = i } }
            let rad = AquariumScape.radiusAt(b, arc[bestI] / max(len, 1e-3))
            if sqrt(best) < rad + 1.0 && bestI > 2 { forks.append((bestI, childRadius[k + (k >= bi ? 1 : 0)])) }
        }
        var lo = SIMD3<Float>(repeating: 1e9), hi = SIMD3<Float>(repeating: -1e9)
        var ringStart = [UInt32]()
        var lastRad: Float = 0
        for i in 0..<N {
            let t = arc[i] / max(len, 1e-3)
            // thickness wanders: long swellings and pinches, not a steady cone
            var rad = AquariumScape.radiusAt(b, t) * (1 + 0.22 * (AQNoise.fbm(t * len * 0.22 + s, s, octaves: 3, seed: b.seed) - 0.45)
                                                       + 0.16 * (AQNoise.fbm(t * len * 0.06 + s * 0.3, s + 5, octaves: 2, seed: b.seed &+ 1) - 0.5))
            if joined {
            } else if broken {
                rad *= 1 - 0.12 * aqSmoothstep(0.9, 1.0, t)
            } else {
                rad *= 1 - (primary ? 0.45 : 0.7) * aqSmoothstep(0.8, 1.0, t)
            }
            if b.flare { rad *= 1 + 0.75 * (1 - aqSmoothstep(0, 0.14, t)) }
            for f in forks {
                let di = Float(i - f.i) * (len / Float(max(1, N - 1))) / max(1.2, f.r * 1.6)
                rad *= 1 + min(0.35, 0.5 * f.r / max(rad, 0.2)) * exp(-di * di)
            }
            rad = max(rad, 0.08)
            lastRad = rad
            let fa = t * len * 0.05 + s
            let twist = t * len * (0.07 + 0.05 * AQNoise.hash(Int32(bi), 4, b.seed))   // the grain spirals round the arm
            ringStart.append(UInt32(m.vertexCount))
            for j in 0...M {
                let a = Float(j) / Float(M) * 2 * Float.pi
                let ell = 1 + flat * cos(2 * (a - fa))
                // irregular fluting: ridges and deep grooves of uneven width and count, spiralling with the grain,
                // from noise round the section stretched along the arm (the old version was a regular five-lobed sine)
                let at = a + twist
                let rn = AQNoise3.fbm(SIMD3(cos(at) * 1.9, sin(at) * 1.9, t * len * 0.07) + s, octaves: 3, seed: b.seed &+ 3)
                let ridge = 1 - abs(rn * 2 - 1)
                let groove = aqSmoothstep(0.35, 0.0, ridge)
                let n3 = AQNoise3.fbm(SIMD3(cos(a) * 1.3, sin(a) * 1.3, t * len * 0.35) + s, octaves: 3, seed: b.seed &+ 5)
                var bump = ell * (1 + 0.15 * (n3 - 0.5) + 0.08 * (ridge - 0.6) - 0.16 * groove * min(1, rad / 0.8))
                for k in knots {
                    let dt = (t - k.t) * len / 1.6
                    bump *= 1 + k.h * exp(-dt * dt) * pow(max(0, cos(a - k.a)), 3)
                }
                let dirv = fr[i].n * cos(a) + fr[i].b * sin(a)
                let p = c[i] + dirv * rad * bump
                lo = simd_min(lo, p); hi = simd_max(hi, p)
                // colour: bleached, worn tops; dark undersides; dark grooves; green-brown biofilm; waterlogged near the sand
                let up = aqSmoothstep(0.2, 0.95, dirv.y)
                let under = aqSmoothstep(0.1, 0.9, -dirv.y)
                let sandY = sandHeight(p.x, p.z)
                let wet = 1 - aqSmoothstep(0, 6, p.y - sandY)
                var col = SIMD3<Float>(1, 1, 1) * (0.9 + 0.2 * up) * (1 - 0.35 * under) * (1 - 0.45 * groove)
                // each piece of wood its own shade (some greyer and bleached, some redder)
                let tone = AQNoise.hash(Int32(bi), 11, b.seed)
                col *= SIMD3(1.0 + 0.06 * tone, 1.0, 1.0 - 0.08 * tone)
                let film = aqSmoothstep(0.55, 0.8, AQNoise3.fbm(p * 0.18, octaves: 2, seed: b.seed &+ 9)) * (0.4 + 0.6 * under)
                col = simd_mix(col, SIMD3(0.5, 0.56, 0.36) * col, SIMD3(repeating: film * 0.55))
                // waterlogged: dark and a little green-brown where it lies near the gravel
                col = simd_mix(col, col * SIMD3(0.42, 0.40, 0.33), SIMD3(repeating: wet))
                m.add(p, dirv, SIMD2(Float(j) / Float(M) * reps, arc[i] / 13), SIMD4(col, 1))
                if primary && dirv.y > 0.5 && j % 3 == 0 && i % 4 == 0 && rad > 0.6 && p.y < tank.waterline - 6 {
                    mossSpots.append((p, dirv, rad))
                }
            }
            // SDF samples every few rings (the same rings and radii the surface uses: collision stays in step)
            let every = fine ? 4 : 3
            if i > 0 && (i % every == 0 || i == N - 1) {
                let ia = max(0, i - every)
                let ta = arc[ia] / max(len, 1e-3)
                var ra = AquariumScape.radiusAt(b, ta) * (b.flare ? 1 + 0.75 * (1 - aqSmoothstep(0, 0.14, ta)) : 1)
                var rb = rad
                ra *= 1.05; rb *= 1.05
                segs.append(Seg(a: c[ia], b: c[i], ra: ra, rb: rb, branch: bi))
            }
        }
        for i in 0..<(N - 1) {
            for j in 0..<M {
                let a = ringStart[i] + UInt32(j), bb = ringStart[i + 1] + UInt32(j)
                m.quad(a, a + 1, bb, bb + 1)
            }
        }
        if broken {
            // splintered break: an inner ring of end grain set unevenly along the arm (splinters standing proud,
            // bites torn out), then the heart, a little sunken and dark
            let tN = fr[N - 1].t
            var inner = [UInt32]()
            for j in 0...M {
                let a = Float(j) / Float(M) * 2 * Float.pi
                let dirv = fr[N - 1].n * cos(a) + fr[N - 1].b * sin(a)
                let jag = (AQNoise.fbm(Float(j % M) * 0.9 + s, s, octaves: 2, seed: b.seed &+ 13) - 0.45) * 1.6 * lastRad
                let p = c[N - 1] + dirv * lastRad * 0.72 + tN * jag
                let g = 0.85 + 0.15 * AQNoise.hash(Int32(j % M), 14, b.seed)
                inner.append(m.add(p, tN, SIMD2(Float(j) / Float(M) * 0.4, len / 13 + 0.02), SIMD4(0.96 * g, 0.86 * g, 0.70 * g, 1)))
            }
            let heart = m.add(c[N - 1] + tN * 0.12 * lastRad, tN, SIMD2(0.2, len / 13 + 0.04), SIMD4(0.78, 0.66, 0.52, 1))
            for j in 0..<M {
                m.quad(ringStart[N - 1] + UInt32(j), ringStart[N - 1] + UInt32(j + 1), inner[j], inner[j + 1])
                m.tri(inner[j], inner[j + 1], heart)
            }
        } else {
            // cap the tip with a point
            let tip = m.add(c[N - 1] + fr[N - 1].t * (joined ? lastRad * 0.9 : (primary ? 0.05 : 0.12)), fr[N - 1].t, SIMD2(0, len / 13), SIMD4(0.8, 0.78, 0.74, 1))
            for j in 0..<M { m.tri(ringStart[N - 1] + UInt32(j), ringStart[N - 1] + UInt32(j + 1), tip) }
        }
        // the start is buried in the sand or in the parent
        if !b.flare {
            let st = m.add(c[0] - fr[0].t * 0.1, -fr[0].t, SIMD2(0, 0), SIMD4(0.5, 0.48, 0.45, 1))
            for j in 0..<M { m.tri(ringStart[0] + UInt32(j + 1), ringStart[0] + UInt32(j), st) }
        }
        m.recomputeNormals()
        // anubias rhizomes ride on the chosen primary branches, low down where they are thick
        if primary, comp.anubiasOnWood.contains(bi) {
            for f in [Float(0.28), 0.5] {
                let i = Int(f * Float(N - 1))
                let p = c[i] + SIMD3(0, AquariumScape.radiusAt(b, f) * 0.8, 0)
                if inLandingColumn(p, margin: 8) { continue }
                anubiasSpots.append((p, SIMD3(0, 1, 0)))
            }
        }
        branchBoxes.append((lo - 1, hi + 1))
        if b.flare || c[0].y < sandHeight(c[0].x, c[0].z) + 3 {
            contacts.append((c[0].x, c[0].z, b.r0 * 2.2))
        }
        // lying parts that touch the sand darken it too
        for i in stride(from: 0, to: N, by: 8) where c[i].y - sandHeight(c[i].x, c[i].z) < AquariumScape.radiusAt(b, arc[i] / len) + 1.5 {
            contacts.append((c[i].x, c[i].z, AquariumScape.radiusAt(b, arc[i] / len) * 1.6))
        }
        return m
    }

    // MARK: - Rocks

    private func rockShape(_ q0: SIMD3<Float>, spec: AQRockSpec, planes: [(SIMD3<Float>, Float)]) -> (SIMD3<Float>, Float) {
        // q0 is a unit direction; returns the displaced point in unit local space and a cavity measure
        let s = spec.seed
        let so = SIMD3<Float>(Float(s % 101), Float(s % 37), Float(s % 53))
        let low = 1 + (comp.stone == .seiryu ? 0.38 : 0.5) * (AQNoise3.fbm(q0 * 1.1 + so, octaves: 4, seed: s) - 0.5)
        let rid = 1 - abs(AQNoise3.fbm(q0 * 3.6 + so, octaves: 3, seed: s &+ 1) * 2 - 1)
        var rr = low + 0.075 * (rid - 0.6) + 0.035 * (AQNoise3.fbm(q0 * 11, octaves: 3, seed: s &+ 2) - 0.5) + 0.012 * (AQNoise3.fbm(q0 * 34, octaves: 2, seed: s &+ 3) - 0.5)
        var cav: Float = 0
        switch comp.stone {
        case .dragon:
            // Dragon stone (ohko): a clay-like crust eaten through by holes. Real round pits with crisp rims from a
            // cellular field at two scales (about 2 cm and 0.9 cm on a 20 cm stone), only in some cells, deepest
            // where the crust is folded; the old soft sponge field stays underneath as shallow hollows.
            let h1 = AQNoise3.fbm(q0 * 4.0 + so, octaves: 3, seed: s &+ 4)
            let soft = aqSmoothstep(0.58, 0.74, h1)
            rr -= 0.03 * soft
            var pit: Float = 0
            for (freq, depth, gate, sd) in [(Float(4.6), Float(0.12), Float(0.5), UInt32(21)), (9.0, 0.05, 0.45, 23)] {
                let c = AquariumScape.cellular(q0 * freq + so, seed: s &+ sd)
                guard c.h < gate else { continue }
                let rad = 0.26 + 0.24 * c.h / gate           // hole radius in cells
                let hole = aqSmoothstep(rad, rad * 0.35, c.f1)
                let rim = aqSmoothstep(rad * 1.6, rad, c.f1) * (1 - hole)
                rr += depth * (0.18 * rim - hole)
                pit = max(pit, hole * (depth > 0.05 ? 1 : 0.7))
            }
            // folded, layered crust: sharp creases between the lumps
            let fold = 1 - abs(AQNoise3.fbm(q0 * 2.6 + so * 0.7, octaves: 3, seed: s &+ 27) * 2 - 1)
            rr -= 0.03 * aqSmoothstep(0.8, 1.0, fold)
            cav = max(pit, 0.5 * soft) + 0.4 * aqSmoothstep(0.85, 1.0, fold)
        case .seiryu:
            // sharp ridges and roughly horizontal weathered strata; a second, finer ridge set makes the crags
            rr += 0.06 * (rid - 0.5)
            let rid2 = 1 - abs(AQNoise3.fbm(q0 * 8.0 + so * 1.3, octaves: 2, seed: s &+ 33) * 2 - 1)
            rr += 0.035 * (rid2 - 0.6)
            cav -= 0.5 * (rid - 0.55) + 0.3 * (rid2 - 0.6)   // ridges catch the light, paler (negative cavity)
            let strata = sin(q0.y * 21 + AQNoise3.fbm(q0 * 2.2, octaves: 2, seed: s &+ 7) * 7)
            rr -= 0.03 * aqSmoothstep(0.55, 1, strata)
            cav = 0.7 * aqSmoothstep(0.55, 1, strata)
            // karst runnels: rain-cut channels running down the flanks (stretched along y), the seiryu signature,
            // with knife-edge ridges between them
            let flank = 1 - aqSmoothstep(0.55, 0.95, abs(q0.y))
            let ch = AQNoise3.fbm(SIMD3(q0.x * 5.0, q0.y * 1.3, q0.z * 5.0) + so, octaves: 3, seed: s &+ 29)
            let runnel = 1 - abs(ch * 2 - 1)
            rr -= 0.085 * aqSmoothstep(0.62, 0.97, runnel) * flank
            rr += 0.02 * aqSmoothstep(0.3, 0.0, runnel) * flank
            cav += 0.7 * aqSmoothstep(0.75, 0.97, runnel) * flank
            // chips: small broken scallops off the edges
            let chip = AQNoise3.value(q0 * 9 + so, seed: s &+ 8)
            rr -= 0.03 * aqSmoothstep(0.7, 0.9, chip)
            cav += 0.3 * aqSmoothstep(0.7, 0.9, chip)
            // fine pitting and grain
            rr -= 0.008 * aqSmoothstep(0.6, 0.85, AQNoise3.value(q0 * 40 + so, seed: s &+ 31))
        }
        var q = q0 * rr
        for (n, d) in planes {
            let h = simd_dot(q, n)
            if h > d {
                // a broken face is never a plane: keep a little of the bulge and roughen it, with a step or two
                let rough = (AQNoise3.fbm(q0 * 6 + so, octaves: 3, seed: s &+ 9) - 0.5) * 0.05
                let step = comp.stone == .seiryu ? 0.018 * floor(AQNoise3.value(q0 * 2.5 + so, seed: s &+ 10) * 3) : 0
                q -= n * ((h - d) * 0.78 - rough - step)
                cav -= 0.2
            }
        }
        q.y = max(q.y, -0.55)
        return (q, cav)
    }

    private func buildRocks() -> AQMesh {
        var mesh = AQMesh()
        var built: [(spec: AQRockSpec, local: [SIMD3<Float>], cav: [Float], idx: [UInt32], rot: simd_float3x3)] = []
        for spec in comp.rocks {
            let ico = AquariumScape.icosphere(spec.detail)
            var r = AquariumRandom(seed: UInt64(spec.seed))
            var planes = [(SIMD3<Float>, Float)]()
            let np = comp.stone == .seiryu ? 8 : 5
            for _ in 0..<np {
                var n = simd_normalize(SIMD3(r.gauss(), r.gauss() * 0.7 + 0.25, r.gauss()))
                if n.y < -0.3 { n.y = -n.y }
                planes.append((n, comp.stone == .seiryu ? r.range(0.58, 0.85) : r.range(0.70, 0.95)))
            }
            var loc = [SIMD3<Float>](), cav = [Float]()
            for v in ico.v { let (q, c) = rockShape(v, spec: spec, planes: planes); loc.append(q); cav.append(c) }
            let rot = simd_float3x3(simd_quatf(angle: spec.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: spec.tiltZ, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: spec.tiltX, axis: SIMD3(1, 0, 0)))
            built.append((spec, loc, cav, ico.f, rot))
        }
        // place: on the sand, sunk by `sink`; the capstone (y == 0 marker) on its two supports (the two before it)
        var centres = [SIMD3<Float>]()
        var tops = [Float]()
        for (k, b) in built.enumerated() {
            let ws = b.local.map { b.rot * ($0 * b.spec.radii) }
            let minY = ws.map { $0.y }.min() ?? 0, maxY = ws.map { $0.y }.max() ?? 0
            var cy: Float
            if b.spec.y != nil && k >= 2 {
                let supTop = min(tops[k - 1], tops[k - 2])
                cy = supTop - minY - 1.1
            } else {
                let sy = sandHeight(b.spec.x, b.spec.z)
                cy = sy - minY - (maxY - minY) * b.spec.sink
            }
            centres.append(SIMD3(b.spec.x, cy, b.spec.z))
            tops.append(cy + maxY)
        }
        for (k, b) in built.enumerated() {
            let c = centres[k]
            var m = AQMesh()
            // cavity relative to neighbours for crevice darkening
            for (i, q) in b.local.enumerated() {
                let wp = c + b.rot * (q * b.spec.radii)
                let sy = sandHeight(wp.x, wp.z)
                let buried = 1 - aqSmoothstep(-0.5, 3, wp.y - sy)
                let nrmGuess = simd_normalize(b.rot * (q / b.spec.radii))
                let up = aqSmoothstep(0.35, 0.95, nrmGuess.y)
                let crev = max(-0.4, min(1, b.cav[i]))
                // holes and creases on the tops are silted up (pale), on the flanks and undersides they are dark
                var col = SIMD3<Float>(1, 1, 1) * (1 - (comp.stone == .seiryu ? 0.6 : 0.5) * crev * (1 - 0.65 * up)) * (1 - 0.35 * buried)
                // moss and green algae in the creases and strata lines, thicker low down
                let creaseAlg = max(0, crev) * aqSmoothstep(0.3, 0.7, AQNoise3.fbm(wp * 0.4, octaves: 2, seed: b.spec.seed &+ 12)) * (0.6 + 0.4 * buried)
                col = simd_mix(col, SIMD3(0.42, 0.55, 0.26), SIMD3(repeating: creaseAlg * 0.6))
                // algae film and fine sediment on the tops
                let alg = up * aqSmoothstep(0.4, 0.75, AQNoise3.fbm(wp * 0.25, octaves: 3, seed: b.spec.seed &+ 11))
                col = simd_mix(col, col * SIMD3(0.72, 0.86, 0.52), SIMD3(repeating: alg * 0.7))
                col *= 1 + 0.12 * up
                m.add(wp, nrmGuess, .zero, SIMD4(col, 1))
            }
            m.idx = b.idx
            m.recomputeNormals()
            // anchors for the living decor (anemones, worms, urchins): visible, not buried, not under the slab
            for i in stride(from: k % 7, to: m.pos.count, by: 7) {
                let q = m.pos[i], n = m.nrm[i]
                if q.y - sandHeight(q.x, q.z) > 1.0 { rockAnchors.append((q, n, k)) }
            }
            rockVertexRanges.append(mesh.vertexCount ..< mesh.vertexCount + m.vertexCount)
            mesh.append(m)
            // SDF radial table (unit local space, directions of the displaced vertices)
            var table = [Float](repeating: -1, count: tw * th)
            for q in b.local {
                let d = simd_normalize(q)
                let ti = tableIndex(d)
                table[ti] = max(table[ti], simd_length(q))
            }
            for i in table.indices where table[i] < 0 {
                // fill holes from neighbours
                let y = i / tw, x = i % tw
                var best: Float = 0.9
                outer: for rad in 1...4 {
                    for dy in -rad...rad { for dx in -rad...rad {
                        let yy = max(0, min(th - 1, y + dy)), xx = (x + dx + tw) % tw
                        if table[yy * tw + xx] > 0 { best = table[yy * tw + xx]; break outer }
                    } }
                }
                table[i] = best
            }
            let reach = b.spec.radii.max() * 1.25
            rockSDF.append(RockSDF(c: c, rot: b.rot, inv: b.rot.transpose, radii: b.spec.radii, table: table, reach: reach))
            if c.y - b.spec.radii.y < sandHeight(c.x, c.z) + 2 {
                contacts.append((c.x, c.z, max(b.spec.radii.x, b.spec.radii.z) * 1.05))
                // the real waterline of the stone in the bed, every 3 cm: the gravel heaps and darkens along the
                // stone's own outline, not just a circle round its centre (a long stone's ends sat on a clean line)
                var ring: [SIMD2<Float>] = []
                for q in m.pos where abs(q.y - sandHeight(q.x, q.z)) < 0.45 {
                    let pq = SIMD2(q.x, q.z)
                    if !ring.contains(where: { simd_length_squared($0 - pq) < 9 }) { ring.append(pq) }
                }
                for pq in ring { contacts.append((pq.x, pq.y, 2.4)) }
            }
        }
        // the cave: between the two supports, under the capstone
        if let capIdx = comp.rocks.firstIndex(where: { $0.y != nil }), capIdx >= 2 {
            let l = centres[capIdx - 2], rr = centres[capIdx - 1], cap = centres[capIdx]
            let mx = (l.x + rr.x) / 2
            let mz = max(l.z, rr.z) + comp.rocks[capIdx].radii.z * 0.6
            let sy = sandHeight(mx, mz)
            let gapW = (rr.x - comp.rocks[capIdx - 1].radii.x * 0.9) - (l.x + comp.rocks[capIdx - 2].radii.x * 0.9)
            let height = (cap.y - comp.rocks[capIdx].radii.y * 0.7) - sy
            cave = (SIMD3(mx, sy, mz), SIMD3(mx, sy + 3, (l.z + rr.z) / 2 - 3), gapW, height)
            // the cave floor is in deep shade
            contacts.append((mx, (l.z + rr.z) / 2 - 2, gapW * 0.55))
            contacts.append((mx, (l.z + rr.z) / 2 - 7, gapW * 0.5))
            let ap = SIMD3(cap.x - comp.rocks[capIdx].radii.x * 0.45, tops[capIdx] - 0.8, cap.z - 2)
            if !inLandingColumn(ap, margin: 8) { anubiasSpots.append((ap, SIMD3(0, 1, 0))) }
        }
        return mesh
    }

    /// The den's darkness: light barely reaches inside, but the image-based fill would light it evenly. A soft
    /// multiply-blended card just inside the mouth darkens whatever is behind it (the cave floor, the back
    /// stone, an animal inside); the supports and the capstone in front clip it to the opening.
    private func caveShade() -> SCNNode {
        let N = 128
        var px = [UInt8](repeating: 255, count: N * N * 4)
        for y in 0..<N { for x in 0..<N {
            let u = Float(x) / Float(N - 1) * 2 - 1, v = Float(y) / Float(N - 1) * 2 - 1   // v: -1 top
            let d = sqrt(u * u * 0.9 + pow(max(0, v + 0.1), 2) * 0.6 + pow(min(0, v + 0.1), 2) * 1.6)
            let k = 0.22 + 0.78 * aqSmoothstep(0.45, 1.0, d)
            let o = (y * N + x) * 4
            px[o] = AQBitmap.byte(k * 0.96); px[o + 1] = AQBitmap.byte(k); px[o + 2] = AQBitmap.byte(k)
        } }
        let plane = SCNPlane(width: CGFloat(cave.width + 8), height: CGFloat(cave.height + 6))
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AQBitmap.image(width: N, height: N, rgba: px)
        m.blendMode = .multiply
        m.writesToDepthBuffer = false
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.name = "hardscape.caveShade"
        n.simdPosition = SIMD3(cave.mouth.x, cave.mouth.y + cave.height * 0.5 - 0.5, cave.mouth.z - 5)
        n.castsShadow = false
        n.renderingOrder = 3
        return n
    }

    /// Cellular (Worley) noise: distance to the nearest jittered feature point (in cells) and that cell's hash.
    static func cellular(_ p: SIMD3<Float>, seed: UInt32) -> (f1: Float, h: Float) {
        let ip = floor(p)
        let ix = Int32(ip.x), iy = Int32(ip.y), iz = Int32(ip.z)
        var f1: Float = 9, h: Float = 1
        for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 {
            let cx = ix &+ dx, cy = iy &+ dy, cz = iz &+ dz
            let o = SIMD3<Float>(AQNoise3.hash(cx, cy, cz, seed), AQNoise3.hash(cx, cy, cz, seed &+ 1), AQNoise3.hash(cx, cy, cz, seed &+ 2))
            let d = simd_length(SIMD3<Float>(Float(cx), Float(cy), Float(cz)) + o * 0.8 + 0.1 - p)
            if d < f1 { f1 = d; h = AQNoise3.hash(cx, cy, cz, seed &+ 3) }
        } } }
        return (f1, h)
    }

    private func tableIndex(_ d: SIMD3<Float>) -> Int {
        let u = (atan2(d.z, d.x) / (2 * Float.pi) + 0.5) * Float(tw)
        let v = acos(max(-1, min(1, d.y))) / Float.pi * Float(th)
        return min(th - 1, max(0, Int(v))) * tw + (Int(u) % tw + tw) % tw
    }

    static func icosphere(_ level: Int) -> (v: [SIMD3<Float>], f: [UInt32]) {
        let t: Float = (1 + sqrt(5)) / 2
        var v: [SIMD3<Float>] = [SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0), SIMD3(0, -1, t), SIMD3(0, 1, t),
                                 SIMD3(0, -1, -t), SIMD3(0, 1, -t), SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1)].map { simd_normalize($0) }
        var f: [UInt32] = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11, 1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                           3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9, 4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        for _ in 0..<level {
            var cache = [UInt64: UInt32]()
            func mid(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let key = a < b ? (UInt64(a) << 32 | UInt64(b)) : (UInt64(b) << 32 | UInt64(a))
                if let i = cache[key] { return i }
                v.append(simd_normalize((v[Int(a)] + v[Int(b)]) * 0.5))
                let i = UInt32(v.count - 1); cache[key] = i; return i
            }
            var nf = [UInt32](); nf.reserveCapacity(f.count * 4)
            var i = 0
            while i < f.count {
                let a = f[i], b = f[i + 1], c = f[i + 2]
                let ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
                nf += [a, ab, ca, b, bc, ab, c, ca, bc, ab, bc, ca]
                i += 3
            }
            f = nf
        }
        return (v, f)
    }

    // MARK: - Signed distance

    /// Exact-ish signed distance (cm, positive outside) from the live pieces (capsules, rock radial tables).
    public func exactDistance(to p: SIMD3<Float>) -> Float {
        var best: Float = 1e9
        for s in segs {
            let pa = p - s.a, ba = s.b - s.a
            let h = max(0, min(1, simd_dot(pa, ba) / max(simd_dot(ba, ba), 1e-6)))
            let d = simd_length(pa - ba * h) - (s.ra + (s.rb - s.ra) * h)
            if d < best { best = d }
        }
        for r in rockSDF {
            let lp = r.inv * (p - r.c)
            if simd_length(lp) - r.reach > best { continue }
            let q = lp / r.radii
            let l = simd_length(q)
            if l < 1e-4 { best = min(best, -r.radii.min()); continue }
            let f = r.table[tableIndex(q / l)]
            let d = (l - f) * r.radii.min()
            if d < best { best = d }
        }
        if let lr = liveRock { best = min(best, lr.distance(to: p)) }
        return min(best, propDistance(p))
    }

    // MARK: - Solid props (round 4, extras)

    /// Solid props standing in the tank (the treasure chest) as oriented boxes. Added after the build, they are part
    /// of `distance`, `exactDistance` and `contactDistance` from then on: fish steer round them, sleeves land on and
    /// lean against them.
    public private(set) var propBoxes: [(center: SIMD3<Float>, inv: simd_quatf, half: SIMD3<Float>)] = []
    public func addPropBox(center: SIMD3<Float>, orientation: simd_quatf, half: SIMD3<Float>) {
        propBoxes.append((center, orientation.inverse, half))
    }
    /// A prop claims the ground of a landing spot: no sleeve is planned there any more.
    public func removeLandingSpot(named name: String) { landingSpots.removeAll { $0.name == name } }
    @inline(__always) func propDistance(_ p: SIMD3<Float>) -> Float {
        var d: Float = 1e9
        for b in propBoxes {
            let q = abs(b.inv.act(p - b.center)) - b.half
            d = min(d, simd_length(simd_max(q, .zero)) + min(max(q.x, max(q.y, q.z)), 0))
        }
        return d
    }

    private func bakeGrid() {
        let hi = SIMD3<Float>(74, tank.waterline + 2, 2)
        gN = SIMD3(Int(((hi.x - gLo.x) / gStep).rounded(.up)) + 1, Int(((hi.y - gLo.y) / gStep).rounded(.up)) + 1, Int(((hi.z - gLo.z) / gStep).rounded(.up)) + 1)
        grid = [Float](repeating: 0, count: gN.x * gN.y * gN.z)
        let nx = gN.x, ny = gN.y, nz = gN.z
        grid.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: nz) { k in
                for j in 0..<ny {
                    for i in 0..<nx {
                        let p = gLo + SIMD3(Float(i), Float(j), Float(k)) * gStep
                        buf[(k * ny + j) * nx + i] = min(self.exactDistance(to: p), 40)
                    }
                }
            }
        }
    }

    /// Signed distance (cm, positive outside) to the nearest hardscape surface: trilinear lookup of a 1.5 cm
    /// grid baked at build, so it is cheap enough for every fish every frame. Use `exactDistance(to:)` for
    /// contact tests (sleeves).
    public func distance(to p: SIMD3<Float>) -> Float {
        let g = (p - gLo) / gStep
        let gi = simd_clamp(g, .zero, SIMD3(Float(gN.x - 1) - 0.001, Float(gN.y - 1) - 0.001, Float(gN.z - 1) - 0.001))
        let i0 = SIMD3<Int>(Int(gi.x), Int(gi.y), Int(gi.z))
        let f = gi - SIMD3(Float(i0.x), Float(i0.y), Float(i0.z))
        func at(_ i: Int, _ j: Int, _ k: Int) -> Float { grid[((i0.z + k) * gN.y + (i0.y + j)) * gN.x + (i0.x + i)] }
        let c00 = at(0, 0, 0) + (at(1, 0, 0) - at(0, 0, 0)) * f.x
        let c10 = at(0, 1, 0) + (at(1, 1, 0) - at(0, 1, 0)) * f.x
        let c01 = at(0, 0, 1) + (at(1, 0, 1) - at(0, 0, 1)) * f.x
        let c11 = at(0, 1, 1) + (at(1, 1, 1) - at(0, 1, 1)) * f.x
        let c0 = c00 + (c10 - c00) * f.y, c1 = c01 + (c11 - c01) * f.y
        let outside = simd_length(g - gi) * gStep
        let gridD = c0 + (c1 - c0) * f.z + outside
        return propBoxes.isEmpty ? gridD : min(gridD, propDistance(p))
    }

    /// Outward normal of the hardscape near `p` (normalised SDF gradient).
    /// The thin wood (twigs and branch tips under 1.2 cm radius) that the 1.5 cm grid smooths away.
    private lazy var thinSegs: [Seg] = segs.filter { max($0.ra, $0.rb) < 1.2 }

    /// For contacts (the sleeves): the baked grid, sharpened near the wood by the exact distance to the
    /// thin segments, so a sleeve cannot settle through a twig.
    /// The thin segments binned in 4 cm cells (each in every cell within its radius plus 2.5 cm), so a contact
    /// query near the hardscape tests a handful of twigs instead of all of them (round 3: this loop was most
    /// of the landing's physics cost). Same result as testing every one.
    private lazy var thinBins: (lo: SIMD3<Float>, n: SIMD3<Int>, cells: [[Int32]]) = {
        let cell: Float = 4
        guard !thinSegs.isEmpty else { return (.zero, SIMD3(1, 1, 1), [[]]) }
        var lo = SIMD3<Float>(repeating: 1e9), hi = SIMD3<Float>(repeating: -1e9)
        for s in thinSegs { let r = max(s.ra, s.rb) + 2.6; lo = simd_min(lo, simd_min(s.a, s.b) - r); hi = simd_max(hi, simd_max(s.a, s.b) + r) }
        let n = SIMD3<Int>(Int(((hi.x - lo.x) / cell).rounded(.up)) + 1, Int(((hi.y - lo.y) / cell).rounded(.up)) + 1, Int(((hi.z - lo.z) / cell).rounded(.up)) + 1)
        var cells = [[Int32]](repeating: [], count: n.x * n.y * n.z)
        for (k, s) in thinSegs.enumerated() {
            let r = max(s.ra, s.rb) + 2.6
            let a = simd_min(s.a, s.b) - r - lo, b = simd_max(s.a, s.b) + r - lo
            for z in max(0, Int(a.z / cell))...min(n.z - 1, Int(b.z / cell)) {
                for y in max(0, Int(a.y / cell))...min(n.y - 1, Int(b.y / cell)) {
                    for x in max(0, Int(a.x / cell))...min(n.x - 1, Int(b.x / cell)) { cells[(z * n.y + y) * n.x + x].append(Int32(k)) }
                }
            }
        }
        return (lo, n, cells)
    }()

    public func contactDistance(to p: SIMD3<Float>) -> Float {
        var d = distance(to: p)
        if d > 2.5 { return d }
        let bins = thinBins
        let c = (p - bins.lo) / 4
        let ci = Int(floor(c.x)), cj = Int(floor(c.y)), ck = Int(floor(c.z))
        guard ci >= 0, cj >= 0, ck >= 0, ci < bins.n.x, cj < bins.n.y, ck < bins.n.z else { return d }
        let segsHere = thinSegs
        for k in bins.cells[(ck * bins.n.y + cj) * bins.n.x + ci] {
            let s = segsHere[Int(k)]
            let pa = p - s.a, ba = s.b - s.a
            let h = max(0, min(1, simd_dot(pa, ba) / max(simd_dot(ba, ba), 1e-6)))
            let e = simd_length(pa - ba * h) - (s.ra + (s.rb - s.ra) * h)
            if e < d { d = e }
        }
        return d
    }

    public func normal(at p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 0.4
        let g = SIMD3<Float>(exactDistance(to: p + SIMD3(e, 0, 0)) - exactDistance(to: p - SIMD3(e, 0, 0)),
                             exactDistance(to: p + SIMD3(0, e, 0)) - exactDistance(to: p - SIMD3(0, e, 0)),
                             exactDistance(to: p + SIMD3(0, 0, e)) - exactDistance(to: p - SIMD3(0, 0, e)))
        return simd_length(g) > 1e-6 ? simd_normalize(g) : SIMD3(0, 1, 0)
    }

    /// Which piece is nearest p: "wood n" or "rock n".
    func nearestPiece(_ p: SIMD3<Float>) -> String {
        var best: Float = 1e9, name = "sand"
        for s in segs {
            let pa = p - s.a, ba = s.b - s.a
            let h = max(0, min(1, simd_dot(pa, ba) / max(simd_dot(ba, ba), 1e-6)))
            let d = simd_length(pa - ba * h) - (s.ra + (s.rb - s.ra) * h)
            if d < best { best = d; name = "wood \(s.branch)" }
        }
        for (i, r) in rockSDF.enumerated() {
            let q = (r.inv * (p - r.c)) / r.radii
            let l = simd_length(q)
            let d = (l - r.table[tableIndex(q / max(l, 1e-4))]) * r.radii.min()
            if d < best { best = d; name = "rock \(i)" }
        }
        if let lr = liveRock, lr.distance(to: p) < best { name = "live rock" }
        return name
    }

    // MARK: - Landing spots

    /// The sleeve the spots are resolved and kept clear for: `AquariumOptions.sleeveScale` times the real
    /// 31.4 cm jacket (41 cm at the default 1.3; 47 cm at 1.5). Set by the scene before `build`.
    var sleeveSide: Float = AquariumSleevePhysics.lpSide * AquariumSleevePhysics.defaultScale

    /// Inside the volume a requested lean spot's sleeve (and a stack of three in front of it) will take, or in
    /// front of it to the glass, below the top of a 47 cm sleeve. Used before the spots are resolved (twigs,
    /// anubias); the resolved spots give `inSleeveVolume`.
    func inLandingColumn(_ p: SIMD3<Float>, margin: Float = 3) -> Bool {
        for l in comp.landings where l.kind == .leanOnRock || l.kind == .leanOnWood {
            let half = sleeveSide / 2 + margin
            let dx = (p.x - l.x) * cos(l.yaw) - (p.z - l.z) * sin(l.yaw)
            let dz = (p.x - l.x) * sin(l.yaw) + (p.z - l.z) * cos(l.yaw)
            if abs(dx) < half && dz > -12 - margin && p.y < 56 { return true }
        }
        return false
    }

    /// Inside a resolved lean spot's sleeve (footprint plus `margin`), a stack of three in front of it, or the
    /// column in front of its cover to the glass, below `top` cm above the sand. Plants, decor and anything
    /// that should never sit across a cover asks this.
    func inSleeveVolume(_ p: SIMD3<Float>, margin: Float = 2, frontOnly: Bool = false) -> Bool {
        for s in landingSpots where s.kind == .leanOnRock || s.kind == .leanOnWood {
            // (albumlook round 3: the rests lean 55 to 65 degrees and are turned off the spot's yaw: the zone is 3 cm
            // wider and reaches back as far as a 55 degree lean; it was sized for a board standing at the spot's 70 to
            // 77 degrees. The full turned footprint emptied the back of Bright Water of its plants)
            let half = sleeveSide / 2 + 3 + margin
            let lx = (p.x - s.base.x) * cos(s.yaw) - (p.z - s.base.z) * sin(s.yaw)
            let lz = (p.x - s.base.x) * sin(s.yaw) + (p.z - s.base.z) * cos(s.yaw)
            guard abs(lx) < half else { continue }
            let back = sleeveSide * cos(min(s.leanAngle, 55 * Float.pi / 180)) + 4 + margin
            if lz > (frontOnly ? -2 : -back) && p.y < s.base.y + sleeveSide + 4 { return true }
        }
        return false
    }

    /// Lowest lean angle (degrees) at which a sleeve standing on `base` with face normal `n` first touches the
    /// hardscape when tipped back from upright, or nil if it falls past 40 degrees.
    private func contactAngle(base: SIMD3<Float>, n: SIMD3<Float>, skipBottom: Float) -> (Float, SIMD3<Float>, Float)? {
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), n))
        let S = sleeveSide
        var th: Float = 89
        while th >= 40 {
            let a = th * Float.pi / 180
            let up = -n * cos(a) + SIMD3(0, 1, 0) * sin(a)
            var hit: (Float, SIMD3<Float>, Float)?
            for si in 0...14 {
                let s = skipBottom + (S - skipBottom) * Float(si) / 14
                for ui in 0...8 {
                    let u = (Float(ui) / 8 - 0.5) * S * 0.96
                    let p = base + right * u + up * s - n * 0.2
                    let d = exactDistance(to: p)
                    if d < 0.35 && (hit == nil || d < hit!.0) { hit = (d, p, s) }
                }
            }
            if let h = hit { return (th, h.1, h.2) }
            th -= 0.5
        }
        return nil
    }

    private func resolveLandings() {
        landingSpots = []
        for req in comp.landings {
            let n = SIMD3<Float>(sin(req.yaw), 0, cos(req.yaw))
            var base = SIMD3<Float>(req.x, req.y ?? sandHeight(req.x, req.z), req.z)
            if req.kind == .openSand {
                var spot = AquariumLandingSpot(name: req.name, kind: req.kind, base: base, yaw: req.yaw, leanAngle: 0,
                                               faceNormal: SIMD3(0, 1, 0), support: base, supportNormal: SIMD3(0, 1, 0), surface: "sand")
                spot.reach = 6
                landingSpots.append(spot)
                continue
            }
            let skip: Float = req.kind == .woodFork ? 2.5 : 0.8
            // Aim for a steep lean (70 to 77 degrees: the steeper, the less the bed's friction has to hold),
            // touching the support low enough (within 26 cm of the bottom edge) that a 31.4 or 41 cm sleeve on
            // the same base touches the same point at the same angle, not a lower one further up.
            var result: (Float, SIMD3<Float>, Float)?
            for _ in 0..<40 {
                if req.y == nil { base.y = sandHeight(base.x, base.z) }
                guard let c = contactAngle(base: base, n: n, skipBottom: skip) else { base -= n * 1.0; continue }
                result = c
                if c.0 > 77 { base += n * 0.7; continue }
                if c.0 < 70 || c.2 > 26 { base -= n * 0.7; continue }
                break
            }
            if let c = result, c.2 > 26 { print(String(format: "Aquarium: landing \"%@\" touches %.0f cm up the sleeve (a small sleeve will lean flatter)", req.name, c.2)) }
            guard let (ang, sp, _) = result else {
                print("Aquarium: landing \"\(req.name)\" found no support")
                continue
            }
            let a = ang * Float.pi / 180
            let face = simd_normalize(n * sin(a) + SIMD3(0, 1, 0) * cos(a))
            // the sleeve's spot type works in radians (the search above runs in degrees)
            landingSpots.append(AquariumLandingSpot(name: req.name, kind: req.kind, base: base, yaw: req.yaw, leanAngle: a,
                                                    faceNormal: face, support: sp, supportNormal: normal(at: sp), surface: nearestPiece(sp)))
        }
        // spots whose 47 cm sleeves would cut through each other when both are taken
        let leans = landingSpots.filter { $0.kind.leans }
        for i in leans.indices { for j in leans.indices where j > i {
            if sleevesIntersect(leans[i], leans[j]) { print("Aquarium: WARNING landing \"\(leans[i].name)\" and \"\(leans[j].name)\" overlap for a \(sleeveSide) cm sleeve") }
        } }
        for s in landingSpots {
            print(String(format: "Aquarium: landing \"%@\" base (%.1f, %.1f, %.1f) lean %.1f deg on %@", s.name, s.base.x, s.base.y, s.base.z, s.leanAngle * 180 / .pi, s.surface))
        }
    }

    /// The resting quad of a spot's sleeve: origin (bottom middle), right, up (unit), side.
    private func sleeveQuad(_ s: AquariumLandingSpot) -> (o: SIMD3<Float>, r: SIMD3<Float>, u: SIMD3<Float>) {
        let n = SIMD3<Float>(sin(s.yaw), 0, cos(s.yaw))
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), n))
        let up = -n * cos(s.leanAngle) + SIMD3(0, 1, 0) * sin(s.leanAngle)
        return (s.base, right, up)
    }

    private func sleevesIntersect(_ a: AquariumLandingSpot, _ b: AquariumLandingSpot) -> Bool {
        let S = sleeveSide
        let qa = sleeveQuad(a), qb = sleeveQuad(b)
        let nb = simd_normalize(simd_cross(qb.r, qb.u))
        var sideSign: Float = 0
        for j in 0...12 { for i in 0...12 {
            let p = qa.o + qa.r * ((Float(i) / 12 - 0.5) * S) + qa.u * (Float(j) / 12 * S)
            let d = p - qb.o
            let x = simd_dot(d, qb.r), y = simd_dot(d, qb.u)
            guard abs(x) < S / 2, y > 0, y < S else { continue }
            let h = simd_dot(d, nb)
            if abs(h) < 0.8 { return true }
            if sideSign != 0 && (h > 0) != (sideSign > 0) { return true }
            sideSign = h
        } }
        return false
    }

    /// In front of (or inside, or on the footprint of) a resolved lean spot's resting 47 cm sleeve, with
    /// `margin`: what the living decor asks. Behind the sleeve's plane (the top of the support stone behind
    /// it) is allowed: hidden while a sleeve stands there, in view when the spot is empty.
    func inFrontOfSleeve(_ p: SIMD3<Float>, margin: Float) -> Bool {
        for s in landingSpots where s.kind.leans {
            let q = sleeveQuad(s)
            let d = p - q.o
            let x = simd_dot(d, q.r), y = simd_dot(d, q.u)
            let n = simd_normalize(simd_cross(q.r, q.u))
            let side = simd_dot(d, n) * (simd_dot(n, s.faceNormal) >= 0 ? 1 : -1)
            if abs(x) < sleeveSide / 2 + margin && y < sleeveSide + margin && side > -margin { return true }
        }
        return false
    }

    /// Would a sleeve resting at any resolved lean spot hide `p` from `camera` (true cm)? The segment from p to
    /// the camera is tested against each spot's resting sleeve (the scene's sleeve size, `margin` cm larger).
    func hiddenBySleeve(_ p: SIMD3<Float>, camera: SIMD3<Float>, margin: Float = 2) -> Bool {
        for s in landingSpots where s.kind.leans {
            let q = sleeveQuad(s)
            let n = simd_normalize(simd_cross(q.r, q.u))
            let d = camera - p
            let den = simd_dot(d, n)
            guard abs(den) > 1e-5 else { continue }
            let t = simd_dot(q.o - p, n) / den
            guard t > 0, t < 1 else { continue }
            let hit = p + d * t - q.o
            let x = simd_dot(hit, q.r), y = simd_dot(hit, q.u)
            if abs(x) < sleeveSide / 2 + margin && y > -margin && y < sleeveSide + margin { return true }
        }
        return false
    }

    /// Ground footprints the plants must keep clear of: every landing spot's sleeve plus margin, and the cave mouth.
    func clearZones(includeLeans: Bool = true) -> [SIMD4<Float>] {
        var z = [SIMD4<Float>]()
        for s in landingSpots where includeLeans || s.leanAngle == 0 {
            let half = sleeveSide / 2 + 2 + (s.leanAngle > 0 ? 3 : 0)
            if s.kind == .woodFork { continue }
            if s.leanAngle > 0 {
                // the footprint of a 47 cm sleeve at its lean, and the column in front of it to the glass
                // (albumlook round 3: as far back as the leaning rests' boards reach, 55 degrees; the full turned
                // footprint of inSleeveVolume emptied the whole back of Bright Water of its vallisneria)
                let back = sleeveSide * cos(min(s.leanAngle, 55 * Float.pi / 180)) + 6
                z.append(SIMD4(s.base.x - half, s.base.x + half, s.base.z - back, 0))
            } else {
                z.append(SIMD4(s.base.x - half * 0.7, s.base.x + half * 0.7, s.base.z - sleeveSide * 0.6, min(0, s.base.z + 2)))
            }
        }
        // albumlook round 5: the carpet (gravel grass) is also cleared under a leaning board's real footprint (it showed
        // through the base): the spot's width plus the turn and shift, from behind the board's foot to just in front of it
        if !includeLeans {
            for s in landingSpots where s.leanAngle > 0 && s.kind != .woodFork {
                let half = sleeveSide / 2 + 6
                z.append(SIMD4(s.base.x - half, s.base.x + half, s.base.z - sleeveSide * cos(min(s.leanAngle, 55 * Float.pi / 180)) - 12, min(0, s.base.z + 7)))
            }
        }
        if cave.width > 0 {
            z.append(SIMD4(cave.mouth.x - cave.width / 2 - 2, cave.mouth.x + cave.width / 2 + 2, cave.mouth.z - 14, min(0, cave.mouth.z + 9)))
        }
        return z
    }

    // MARK: - Materials

    static func woodMaterial(medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        // Overnight hardscape round: the generated driftwood set (scripts/aquarium/gen_driftwood_texture.py): pale,
        // fibrous, checked wood with a real height-derived normal, and roughness and cavity in a mask. The older
        // painted bark texture stays as the fallback.
        if let a = AquariumAssets.image("textures/driftwood_albedo.jpg") {
            m.diffuse.contents = a
            m.multiply.contents = AQColor.aq(0.92, 0.86, 0.80)
            if let n = AquariumAssets.image("textures/driftwood_normal.jpg") { m.normal.contents = n; m.normal.intensity = 1.0 }
            if let k = AquariumAssets.image("textures/driftwood_mask.jpg") {
                m.ambientOcclusion.contents = k; m.ambientOcclusion.textureComponents = .red
                m.roughness.contents = k; m.roughness.textureComponents = .green
            } else {
                m.roughness.contents = NSNumber(value: 0.82)
            }
        } else if let a = AquariumAssets.image("textures/wood_albedo.jpg") {
            m.diffuse.contents = a
            m.multiply.contents = AQColor.aq(0.86, 0.80, 0.74)
            if let n = AquariumAssets.image("textures/wood_normal.png") { m.normal.contents = n; m.normal.intensity = 1.0 }
            m.roughness.contents = NSNumber(value: 0.82)
        } else {
            m.diffuse.contents = AQColor.aq(0.42, 0.31, 0.22)
            m.roughness.contents = NSNumber(value: 0.82)
        }
        for p in [m.diffuse, m.normal, m.ambientOcclusion, m.roughness] { p.wrapS = .repeat; p.wrapT = .repeat; p.mipFilter = .linear; p.maxAnisotropy = 8 }
        m.metalness.contents = NSNumber(value: 0)
        medium.apply(to: m, extra: [.surface: woodSurface])
        m.setValue(NSNumber(value: 1.0), forKey: "aq_woodAlgae")
        return m
    }

    /// Wood under water for months: a soft green-brown biofilm and a fuzz of algae on the upper faces, in patches,
    /// thickest in the hollows of the grain (the mask's cavity), which also takes the sheen off.
    static let woodSurface = """
    #pragma arguments
    float aq_woodAlgae;

    #pragma body
    {
        float3 hwp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 hwn = normalize((scn_frame.inverseViewTransform * float4(_surface.geometryNormal, 0.0)).xyz);
        float hup = smoothstep(0.25, 0.9, hwn.y);
        float hn1 = sin(dot(hwp, float3(0.23, 0.17, 0.29)) + 1.1) * sin(dot(hwp, float3(-0.19, 0.27, 0.21)) + 0.4);
        float hn2 = sin(dot(hwp, float3(0.93, -0.71, 0.87)) + 0.7) * sin(dot(hwp, float3(-0.77, 0.89, 0.63)));
        float hcav = 1.0 - _surface.ambientOcclusion;
        float halg = hup * smoothstep(-0.25, 0.45, hn1 + 0.35 * hn2 + hcav * 0.8) * aq_woodAlgae;
        float3 hd = _surface.diffuse.rgb;
        float3 hgreen = hd * float3(0.50, 0.70, 0.30) + float3(0.012, 0.022, 0.004);
        _surface.diffuse.rgb = mix(hd, hgreen, halg * 0.75);
        _surface.roughness = mix(_surface.roughness, 1.0, halg * 0.6);
    }
    """

    static func rockMaterial(stone: AquariumStone, medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.white
        m.roughness.contents = NSNumber(value: stone == .dragon ? 0.92 : 0.9)
        m.metalness.contents = NSNumber(value: 0)
        // Overnight hardscape round: CC0 scans (Poly Haven coral_ground_02 for dragon stone, marble_rock_02 recoloured
        // to seiryu; scripts/aquarium/pack_hardscape_textures.py) with their own normal, AO, roughness and height.
        let scanA = AquariumAssets.image("textures/\(stone.rawValue)_scan_albedo.jpg")
        let scanN = AquariumAssets.image("textures/\(stone.rawValue)_scan_normal.jpg")
        let scanM = AquariumAssets.image("textures/\(stone.rawValue)_scan_mask.jpg")
        if let a = scanA, let n = scanN, let k = scanM {
            medium.apply(to: m, extra: [.surface: rockSurface])
            for (key, img) in [("aq_triAlbedo", a), ("aq_triNormal", n), ("aq_triMask", k)] as [(String, Any)] {
                let pr = SCNMaterialProperty(contents: img); pr.wrapS = .repeat; pr.wrapT = .repeat; pr.mipFilter = .linear
                m.setValue(pr, forKey: key)
            }
            m.setValue(NSNumber(value: stone == .dragon ? 1.0 / 42.0 : 1.0 / 48.0), forKey: "aq_triScale")
            m.setValue(NSNumber(value: medium.zScale), forKey: "aq_triZ")
            m.setValue(NSNumber(value: stone == .dragon ? 1.3 : 1.1), forKey: "aq_triBump")
            m.setValue(NSNumber(value: stone == .dragon ? 2.6 : 2.4), forKey: "aq_triGain")
            m.setValue(NSNumber(value: stone == .dragon ? 0.55 : 0.7), forKey: "aq_rockAlgae")
            return m
        }
        let albedo = AquariumAssets.image("textures/\(stone.rawValue)_albedo.jpg")
        let normal = AquariumAssets.image("textures/\(stone.rawValue)_normal.png")
        if let a = albedo, let n = normal {
            medium.apply(to: m, extra: [.surface: AQShaders.triplanarSurface])
            let pa = SCNMaterialProperty(contents: a); pa.wrapS = .repeat; pa.wrapT = .repeat; pa.mipFilter = .linear
            let pn = SCNMaterialProperty(contents: n); pn.wrapS = .repeat; pn.wrapT = .repeat; pn.mipFilter = .linear
            m.setValue(pa, forKey: "aq_triAlbedo")
            m.setValue(pn, forKey: "aq_triNormal")
            m.setValue(NSNumber(value: stone == .dragon ? 1.0 / 30.0 : 1.0 / 26.0), forKey: "aq_triScale")
            m.setValue(NSNumber(value: medium.zScale), forKey: "aq_triZ")
            m.setValue(NSNumber(value: stone == .dragon ? 1.2 : 0.8), forKey: "aq_triBump")
            if stone == .seiryu { m.multiply.contents = AQColor.aq(0.9, 0.9, 0.92) }
        } else {
            m.diffuse.contents = stone == .dragon ? AQColor.aq(0.55, 0.45, 0.30) : AQColor.aq(0.40, 0.42, 0.44)
            medium.apply(to: m)
        }
        return m
    }

    /// Triplanar scanned stone (true cm, UDN blend): albedo times the vertex colour (baked occlusion, crevices,
    /// burial), the scan's normal, its AO into the ambient term and the crevices, its roughness, and algae: a film
    /// and green tufts on the upward faces, settling first in the low spots of the scan's height.
    static let rockSurface = """
    #pragma arguments
    texture2d<float> aq_triAlbedo;
    texture2d<float> aq_triNormal;
    texture2d<float> aq_triMask;
    float aq_triScale;
    float aq_triZ;
    float aq_triBump;
    float aq_triGain;
    float aq_rockAlgae;

    #pragma body
    float3 tp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    tp.z /= aq_triZ;
    float3 tn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    float3 tw = pow(abs(tn), float3(4.0));
    tw /= (tw.x + tw.y + tw.z);
    constexpr sampler ts(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float2 ux = tp.zy * aq_triScale, uy = tp.xz * aq_triScale + 0.37, uz = tp.xy * aq_triScale + 0.71;
    float3 alb = aq_triAlbedo.sample(ts, ux).rgb * tw.x + aq_triAlbedo.sample(ts, uy).rgb * tw.y + aq_triAlbedo.sample(ts, uz).rgb * tw.z;
    float3 mk = aq_triMask.sample(ts, ux).rgb * tw.x + aq_triMask.sample(ts, uy).rgb * tw.y + aq_triMask.sample(ts, uz).rgb * tw.z;
    float3 nx = aq_triNormal.sample(ts, ux).xyz * 2.0 - 1.0;
    float3 ny = aq_triNormal.sample(ts, uy).xyz * 2.0 - 1.0;
    float3 nz = aq_triNormal.sample(ts, uz).xyz * 2.0 - 1.0;
    nx.xy *= aq_triBump; ny.xy *= aq_triBump; nz.xy *= aq_triBump;
    float3 bx = float3(nx.xy + tn.zy, tn.x);
    float3 by = float3(ny.xy + tn.xz, tn.y);
    float3 bz = float3(nz.xy + tn.xy, tn.z);
    float3 wn = normalize(bx.zyx * tw.x + by.xzy * tw.y + bz.xyz * tw.z);
    _surface.normal = normalize((scn_frame.viewTransform * float4(wn, 0.0)).xyz);
    // crevices of the scan: darker albedo and occluded ambient
    float cavity = smoothstep(0.15, 0.6, mk.b);
    float topSilt = smoothstep(0.5, 0.95, tn.y);
    // tops seen at a grazing angle: the scan's dark blotches foreshorten into stripes, so their darks are lifted there
    alb = pow(max(alb, float3(1e-4)), float3(mix(1.0, 0.82, topSilt)));
    float3 d = _surface.diffuse.rgb * alb * aq_triGain * mix(mix(0.72, 0.9, topSilt), 1.0, cavity) * mix(0.85, 1.0, mk.r);
    _surface.ambientOcclusion *= mix(0.35, 1.0, mk.r);
    _surface.roughness = mix(0.72, 0.98, mk.g);
    // algae: a film on what faces up, patchy, in the low spots first; and a dusting of fine sediment
    float up = smoothstep(0.35, 0.92, tn.y);
    float an = sin(dot(tp, float3(0.21, 0.13, 0.27)) + 0.6) * sin(dot(tp, float3(-0.17, 0.25, 0.19)) + 2.1)
             + 0.4 * sin(dot(tp, float3(0.83, -0.61, 0.77))) * sin(dot(tp, float3(-0.69, 0.91, 0.57)) + 1.3);
    float alg = up * smoothstep(-0.4, 0.5, an + (0.5 - mk.b) * 0.5) * aq_rockAlgae;
    // a living film: an olive-green cast at the stone's own brightness (a tint, not dark blotches)
    float dl = dot(d, float3(0.30, 0.55, 0.15));
    float3 green = dl * float3(0.85, 1.15, 0.45);
    d = mix(d, green, alg * 0.55);
    float silt = up * smoothstep(0.3, 0.8, an * 0.5 + 0.6) * 0.25;
    d = mix(d, float3(0.20, 0.18, 0.14) * dot(d, float3(0.33)) * 4.0, silt * 0.4);
    _surface.diffuse.rgb = d;
    _surface.roughness = mix(_surface.roughness, 1.0, alg * 0.5);
    """
}
