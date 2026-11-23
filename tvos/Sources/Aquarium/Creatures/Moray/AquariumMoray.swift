import Foundation
import SceneKit
import simd

// A snowflake moray (Echidna nebulosa), Night Reef (overnight package "reefheroes", Justin: "watching from the
// rockwork"). About 58 cm, thick and muscular, a continuous dorsal fin from behind the head to the tail tip that
// meets the anal fin, small yellow eyes, yellow tubular nostrils at the snout, the snowflake pattern (two rows of
// dark dendritic blotches with yellow centres on cream, dark speckles) that reads hard and clean under actinic blue.
//
// How it lives (each from how the real animal behaves):
//  - in a den: the head and about a third of the body out of a crevice, the rest in the rock; the mouth opening and
//    closing slowly as it pumps water over its gills (every 3 s or so, now and then a wide gape); the head swaying a
//    little and turning to follow a fish that passes in front of the den;
//  - something large comes close (the shark, the net, a falling album) or a knock on the glass: it pulls back into the
//    crevice fast, waits, and slides out again slowly;
//  - now and then it leaves: it slides out and swims a slow, low, anguilliform ribbon through the rockwork (a wave
//    running down the body faster than it moves, the tail swinging widest) to another den and goes in head first;
//    hidden in the rock it turns round, then the head comes out again.
//
// The dens come from data (`AquariumReefDen`): `AquariumMoray.denProvider` if set, else a scene property `reefDens`
// (found by reflection, so the reef can publish its caves without touching this file), plus the tank's cave
// (`scene.octopusDen`), plus a search of the rock's distance field for crevices a body fits into whose far end the
// couch cannot see. The body only ever lies along a tunnel that is clear of rock, the curve out of the mouth (tested
// against the rock, the sand, the glass and the album every brain step), or a path planned through free water; the
// part of the body deeper in the rock than the tunnel is clear is shrunk to nothing where the couch cannot see it.
//
// One skinned mesh (27 bones, one draw call) with a painted 2K skin and normal map, two eye balls.

public final class AquariumMoray: AquariumAnimals, FishSocial {
    public let node = SCNNode()
    public var society: FishSociety? { get { world.society } set { world.society = newValue } }
    public private(set) var triangleCount = 0
    public static weak var current: AquariumMoray?
    /// The dens, set before the build (the reef's caves). nil: found from the scene.
    public static var denProvider: ((AquariumScene) -> [AquariumReefDen])?
    public private(set) var dens: [AquariumReefDen] = []
    public var log = ProcessInfo.processInfo.environment["AQ_MORAY_LOG"] != nil
    /// The head (what the render tool follows).
    public var position: SIMD3<Float> { spine.first ?? .zero }

    weak var scene: AquariumScene?
    let world: CritterWorld
    let seed: UInt64
    var rng: AquariumRandom
    let top: Bool
    let h: Float = 1 / 60
    var simTime: Double = 0
    var started = false

    // body
    static let L: Float = 58
    static let mouthCorner: Float = 3.4
    let pivots: [Float]
    var boneNodes: [SCNNode] = []
    var jawIndex = 0
    let skeleton: SCNNode
    let material: SCNMaterial
    var eyes: [CritterEye] = []
    var eyeOffsets: [SIMD3<Float>] = []
    let pivot0Bind: SIMD3<Float>
    let jawBind: SIMD3<Float>

    // state
    enum Mode: String { case den, travel }
    var mode = Mode.den
    var den = 0
    var out: Float = 0           // length out of the mouth (negative: the head is that far in)
    var outTarget: Float = 18
    var yawB: Float = 0, pitchB: Float = 0.15          // the bend out of the mouth
    var yawT: Float = 0, pitchT: Float = 0.15
    var gapePhase: Float = 0, gape: Float = 0, wideGape: Float = 0
    var swayPhase: Float = 0
    var wavePhase: Float = 0
    var dwellUntil: Double = 60
    var withdrawUntil: Double = 0
    var knockRelease: Double?
    var lastDisturb: Double = -1
    var lookTarget: SIMD3<Float>?
    var outPts: [SIMD3<Float>] = []
    var cap: Float = 40              // how far out the rock lets it come (lowered when no curve fits)
    // travel
    var rail: [SIMD3<Float>] = []
    var railArc: [Float] = []
    var headArc: Float = 0
    var speed: Float = 0
    var shrinkBefore: Float = 0      // rail arcs below this are deep in the old den
    var destDen = 0
    var destMouthArc: Float = 0
    var travelGrid: MorayPathGrid?
    var spine: [SIMD3<Float>] = []
    var shrink: [Float] = []

    // MARK: - Build

    init?(scene: AquariumScene, label: String) {
        self.scene = scene
        world = CritterWorld(scene: scene)
        seed = label.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 } % 100_000
        rng = scene.random.fork("moray.\(seed)")
        top = RHKit.topTier(scene)
        var pv: [Float] = [0, 4.0]
        let nChain = 25
        for i in 1...nChain { pv.append(4.0 + (Self.L - 4.0) * Float(i) / Float(nChain)) }
        pivots = pv
        pivot0Bind = SIMD3(0, Self.profile(0).cy, 0)
        jawBind = SIMD3(-Self.mouthCorner, Self.profile(Self.mouthCorner).cy, 0)
        let m = SCNMaterial()
        material = m
        skeleton = SCNNode()
        node.name = "moray"
        RHKit.note("moray: init")
        // dens first: no den, no moray
        dens = Self.findDens(scene: scene, world: world, log: log)
        RHKit.note("moray: \(dens.count) dens " + dens.map { String(format: "(%.0f %.0f %.0f d%.0f h%.0f)", $0.mouth.x, $0.mouth.y, $0.mouth.z, $0.depth, $0.hiddenAt) }.joined(separator: " "))
        guard !dens.isEmpty else { print("Aquarium: moray: no den in this rockwork, not built"); return nil }
        let (mesh, tris) = buildMesh()
        triangleCount = tris
        m.lightingModel = .physicallyBased
        let skins = Self.skinCache[top] ?? Self.skin(top: top)
        Self.skinCache[top] = skins
        m.diffuse.contents = skins.albedo; RHKit.prep(m.diffuse)
        m.normal.contents = skins.normal; RHKit.prep(m.normal)
        m.normal.intensity = 0.8
        m.roughness.contents = NSNumber(value: 0.3)
        m.metalness.contents = NSNumber(value: 0)
        m.clearCoat.contents = NSNumber(value: 0.55)          // the mucus coat
        m.clearCoatRoughness.contents = NSNumber(value: 0.18)
        scene.medium.apply(to: m, extra: [.surface: Self.surfaceShader])
        let built = mesh.build(material: m, name: "moray")
        boneNodes = built.bones
        jawIndex = boneNodes.count - 1
        built.node.castsShadow = true
        skeleton.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        node.addChildNode(skeleton)
        // eyes: small, set into the head's sides, a little proud of the skin
        let em = RHKit.eyeMaterial(iris: SIMD3(0.95, 0.78, 0.18), ring: SIMD3(0.55, 0.42, 0.08), pupil: 0.42, slit: false)
        let se: Float = 2.3
        let pe = Self.profile(se)
        for sg: Float in [-1, 1] {
            let e = CritterEye(radius: 0.3, material: em, segments: top ? 24 : 16)
            let p = SIMD3<Float>(-se, pe.cy + pe.a * 0.55, sg * pe.w * 0.8)
            e.node.simdPosition = p - pivot0Bind
            boneNodes[0].addChildNode(e.node)
            eyes.append(e); eyeOffsets.append(p - pivot0Bind)
        }
        if ProcessInfo.processInfo.environment["AQ_MORAY_DEBUG"] != nil { node.addChildNode(debugDens()) }
        scene.registerWarmup(node)
        Self.current = self
        reset()
    }

    /// The section at s cm from the snout: half width, height above and below the axis, the axis height.
    static func profile(_ s: Float) -> (w: Float, a: Float, b: Float, cy: Float) {
        // (s, w, a, b): a thick, muscular, laterally flattened eel with a short rounded snout
        let k: [(Float, Float, Float, Float)] = [
            (0, 0, 0, 0), (0.25, 0.32, 0.28, 0.24), (0.7, 0.58, 0.55, 0.48), (1.5, 0.86, 0.84, 0.72), (3.0, 1.06, 1.14, 0.95),
            (5.0, 1.16, 1.42, 1.12), (7.5, 1.24, 1.6, 1.26), (12, 1.28, 1.66, 1.36), (20, 1.24, 1.63, 1.38), (30, 1.1, 1.56, 1.3),
            (40, 0.86, 1.36, 1.15), (48, 0.6, 1.1, 0.95), (54, 0.36, 0.76, 0.64), (56.8, 0.17, 0.4, 0.33), (58, 0.0, 0.0, 0.0)]
        let x = max(0, min(L, s))
        var i = 0
        while i < k.count - 2 && x > k[i + 1].0 { i += 1 }
        let p0 = k[max(0, i - 1)], p1 = k[i], p2 = k[i + 1], p3 = k[min(k.count - 1, i + 2)]
        let t = (x - p1.0) / max(1e-4, p2.0 - p1.0)
        func cr(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
            let t2 = t * t, t3 = t2 * t
            return 0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
        }
        var w = max(0, cr(p0.1, p1.1, p2.1, p3.1)), a = max(0, cr(p0.2, p1.2, p2.2, p3.2)), b = max(0, cr(p0.3, p1.3, p2.3, p3.3))
        // the snout and tail tips round off (no flat cap)
        if x < 0.25 { let f = sqrt(x / 0.25); w = 0.32 * f; a = 0.28 * f; b = 0.24 * f }
        if x > 56.8 { let f = sqrt(max(0, (L - x) / 1.2)); w = 0.17 * f; a = 0.4 * f; b = 0.33 * f }
        let cy: Float = -0.12 * (1 - aqSmoothstep(0, 4, x))       // the snout sits a little low
        return (w, a, b, cy)
    }

    /// Radius of the body at s (for clearances).
    static func radius(_ s: Float) -> Float { let p = profile(s); return max(p.w, (p.a + p.b) * 0.5) }

    static func sectionPoint(_ s: Float, _ ang: Float) -> SIMD3<Float> {
        let p = profile(s)
        let c = cos(ang), sn = sin(ang)
        let e: Float = 2.0 / 2.4      // superellipse: fuller than an ellipse
        let z = p.w * (c >= 0 ? 1 : -1) * pow(abs(c), e)
        let y = p.cy + (sn >= 0 ? p.a : p.b) * (sn >= 0 ? 1 : -1) * pow(abs(sn), e)
        return SIMD3(-s, y, z)
    }

    func buildMesh() -> (CreatureMesh, Int) {
        var m = CreatureMesh()
        for (i, s) in pivots.enumerated() { _ = m.bone("b\(i)", SIMD3(-s, Self.profile(s).cy, 0)) }
        let jaw = m.bone("jaw", jawBind)
        let S = top ? 28 : 18            // sides (even)
        let N1 = S / 2
        let nr = top ? 150 : 96          // rings along the body
        let L = Self.L, sc = Self.mouthCorner
        func ringS(_ i: Int, _ n: Int, _ s0: Float, _ s1: Float) -> Float {
            // denser at the snout
            let f = Float(i) / Float(n)
            return s0 + (s1 - s0) * f
        }
        func bones(_ s: Float) -> (Int, Int, Float) { RHKit.chain(s, pivots) }
        // head: upper head and lower jaw, each closed by the mouth's inside (palate, tongue)
        let nh = top ? 22 : 14
        let M = 6
        var upper = [[SIMD3<Float>]](), lower = [[SIMD3<Float>]](), hs = [Float]()
        for i in 0...nh {
            let s = ringS(i, nh, 0, sc)
            hs.append(s)
            var up = [SIMD3<Float>](), lo = [SIMD3<Float>]()
            for k in 0...N1 { up.append(Self.sectionPoint(s, Float(k) / Float(N1) * .pi)) }
            let pl = up[N1], pr = up[0]
            for j in 1..<M { let f = Float(j) / Float(M); up.append(pl + (pr - pl) * f + SIMD3(0, 0.04 * sin(f * .pi), 0)) }
            up.append(up[0])
            for k in 0...N1 { lo.append(Self.sectionPoint(s, .pi + Float(k) / Float(N1) * .pi)) }
            let ql = lo[N1], qr = lo[0]
            for j in 1..<M { let f = Float(j) / Float(M); lo.append(ql + (qr - ql) * f - SIMD3(0, 0.03 * sin(f * .pi), 0)) }
            lo.append(lo[0])
            upper.append(up); lower.append(lo)
        }
        let nUp = N1 + 1 + M
        RHKit.loft(&m, sections: upper, uv: { i, k in
            k <= N1 ? SIMD2(hs[i] / L, Float(k) / Float(S)) : SIMD2(hs[i] / L, 20 + Float(k - N1) / Float(M))
        }, bones: { i in bones(hs[i]) })
        _ = nUp
        RHKit.loft(&m, sections: lower, uv: { i, k in
            k <= N1 ? SIMD2(hs[i] / L, 0.5 + Float(k) / Float(S)) : SIMD2(hs[i] / L, 20 + Float(k - N1) / Float(M))
        }, bones: { i in
            let s = hs[i]
            let wj = aqSmoothstep(sc, sc - 1.4, s)
            let b = bones(s)
            let near = b.2 < 0.5 ? b.0 : b.1
            return (near, jaw, wj)
        })
        // the body from the mouth corner to the tail tip
        var secs = [[SIMD3<Float>]](), ss = [Float]()
        for i in 0...nr {
            let f = Float(i) / Float(nr)
            let s = sc + (L - sc) * f
            ss.append(s)
            secs.append((0...S).map { k in Self.sectionPoint(s, Float(k) / Float(S) * 2 * .pi) })
        }
        RHKit.loft(&m, sections: secs, uv: { i, k in SIMD2(ss[i] / L, Float(k) / Float(S)) }, bones: { i in bones(ss[i]) })
        // the continuous dorsal fin (behind the head to the tail tip) and the anal fin (vent to the tail tip): a thick
        // skin fold, thin at the edge
        func finStrip(from s0: Float, to s1: Float, dorsal: Bool) {
            let n = top ? 110 : 64
            var fs = [[SIMD3<Float>]](), fss = [Float]()
            for i in 0...n {
                let s = s0 + (s1 - s0) * Float(i) / Float(n)
                fss.append(s)
                let p = Self.profile(s)
                let rise = aqSmoothstep(s0, s0 + 6, s) * (1 - aqSmoothstep(L - 2.5, L, s) * 0.85)
                let hgt = (dorsal ? 0.42 + 0.14 * aqSmoothstep(10, 45, s) : 0.36 + 0.1 * aqSmoothstep(30, 50, s)) * rise + 0.02
                let sg: Float = dorsal ? 1 : -1
                let baseY = p.cy + sg * (dorsal ? p.a : p.b) * 0.9
                let th = (0.3 * (1 - aqSmoothstep(40, L, s) * 0.6)) * max(0.25, rise)
                let b = SIMD3<Float>(-s, baseY, 0)
                let up = SIMD3<Float>(0, sg, 0)
                let side = SIMD3<Float>(0, 0, 1)
                fs.append([b + side * th, b + up * hgt * 0.55 + side * th * 0.45, b + up * hgt, b + up * hgt * 0.55 - side * th * 0.45,
                           b - side * th, b - up * 0.3, b + side * th])
            }
            RHKit.loft(&m, sections: fs, uv: { i, k in SIMD2(fss[i] / L, dorsal ? 0.25 + 0.004 * Float(k) : 0.75 + 0.004 * Float(k)) },
                       bones: { i in bones(fss[i]) })
        }
        finStrip(from: 6.5, to: L - 0.05, dorsal: true)
        finStrip(from: 27, to: L - 0.05, dorsal: false)
        // the tubular front nostrils, flared at the rim
        for sg: Float in [-1, 1] {
            let s0: Float = 0.75
            let base = Self.sectionPoint(s0, sg > 0 ? 0.75 : .pi - 0.75) + SIMD3(0.06, -0.02, 0)
            let dir = simd_normalize(SIMD3<Float>(0.75, 0.45, sg * 0.35))
            var up = SIMD3<Float>(0, 1, 0) - dir * dir.y; up = simd_normalize(up)
            let side = simd_cross(dir, up)
            var ns = [[SIMD3<Float>]]()
            let rings = 5, sides = top ? 10 : 7
            for j in 0...rings {
                let f = Float(j) / Float(rings)
                let r: Float = 0.12 + 0.03 * aqSmoothstep(0.7, 1, f) - 0.02 * f
                let c = base + dir * (0.62 * f) - dir * 0.15
                ns.append((0...sides).map { k in
                    let a = Float(k) / Float(sides) * 2 * .pi
                    return c + (side * cos(a) + up * sin(a)) * r
                })
            }
            RHKit.loft(&m, sections: ns, uv: { _, _ in SIMD2(0.01, 30) }, bones: { _ in (0, 0, 0) })
        }
        RHKit.smoothNormals(&m)
        return (m, m.triangleCount)
    }

    // MARK: - Dens

    static func findDens(scene: AquariumScene, world: CritterWorld, log: Bool) -> [AquariumReefDen] {
        let r: Float = 1.55
        var out = [AquariumReefDen]()
        if let p = denProvider { out = p(scene) }
        if out.isEmpty {
            for c in Mirror(reflecting: scene).children where c.label == "reefDens" {
                if let v = c.value as? [AquariumReefDen] { out = v }
                if let v = c.value as? [(mouth: SIMD3<Float>, inside: SIMD3<Float>, width: Float, height: Float)] {
                    out = v.compactMap { tunnel(world: world, mouth: $0.mouth + SIMD3(0, r + 0.4, 0), inward: $0.inside - $0.mouth, r: r) }
                }
            }
        }
        // the live rock's caves (the reef publishes them: mouth, a point deep inside, size, depth)
        if out.isEmpty, let caves = scene.plantBed?.reef?.caves {
            for c in caves where c.depth > 0 {
                var inward = c.inside - c.mouth
                inward.y *= 0.5
                let m = c.mouth + SIMD3(0, max(0, r + 0.4 - c.height * 0.5) , 0)
                if let t = tunnel(world: world, mouth: m, inward: inward, r: r) { out.append(t) }
                else {
                    // trust the reef's numbers: clear for its depth, out of sight in its back half
                    let d = min(c.depth, simd_length(c.inside - c.mouth) + 2)
                    out.append(AquariumReefDen(mouth: m, inward: inward, depth: d, hiddenAt: max(3, d * 0.55), radius: r))
                }
            }
            RHKit.note("moray: reef caves \(caves.count), dens \(out.count)")
        }
        if !out.isEmpty { return Array(out.prefix(4)) }
        var cands = [(AquariumReefDen, Float)]()
        if let d = scene.octopusDen {
            var inward = d.inside - d.mouth; inward.y = 0
            if simd_length(inward) > 0.1, let t = tunnel(world: world, mouth: d.mouth + SIMD3(0, r + 0.6, 0), inward: inward, r: r) {
                cands.append((t, 100))
            }
        }
        for pass in 0..<2 {
            let snug: Float = pass == 0 ? 2.2 : 3.5
            var x: Float = -64
            while x <= 64 {
                var z: Float = -44
                while z <= -10 {
                    let sand = world.sand(x, z)
                    var y = sand + r + 0.6
                    while y < sand + 34 {
                        let p = SIMD3(x, y, z)
                        let d0 = world.sdf(p)
                        if d0 >= r + 0.2 && d0 <= r + snug {
                            // a nook: rock close round it in most directions
                            var hits = 0
                            for dx: Float in [-1, 0, 1] { for dy: Float in [-1, 0, 1] { for dz: Float in [-1, 0, 1] where dx != 0 || dy != 0 || dz != 0 {
                                let dir = simd_normalize(SIMD3(dx, dy, dz))
                                if world.sdf(p + dir * 5) < 1.0 { hits += 1 }
                            } } }
                            if hits >= 8, !world.occluded(p + SIMD3(0, 0, 1.5)) {
                                var best: (AquariumReefDen, Float)?
                                for az in stride(from: Float(-160), through: -20, by: 20) {
                                    for el: Float in [0, -0.3] {
                                        let a = az * .pi / 180
                                        let dir = simd_normalize(SIMD3(cos(a), el, sin(a)))
                                        guard let t = tunnel(world: world, mouth: p, inward: dir, r: r) else { continue }
                                        let score = Float(hits) - t.hiddenAt * 0.3 - abs(y - sand - 12) * 0.08 + (-t.inward.z) * 3
                                        if best == nil || score > best!.1 { best = (t, score) }
                                    }
                                }
                                if let b = best { cands.append(b) }
                            }
                        }
                        y += 2.5
                    }
                    z += 2.5
                }
                x += 2.5
            }
            if cands.count >= 2 { break }
        }
        cands.sort { $0.1 > $1.1 }
        for (c, _) in cands {
            if out.contains(where: { simd_distance($0.mouth, c.mouth) < 28 }) { continue }
            out.append(c)
            if out.count == 3 { break }
        }
        if log { for d in out { print(String(format: "moray den: mouth (%.1f %.1f %.1f) in (%.2f %.2f %.2f) depth %.1f hidden %.1f", d.mouth.x, d.mouth.y, d.mouth.z, d.inward.x, d.inward.y, d.inward.z, d.depth, d.hiddenAt)) } }
        return out
    }

    /// A straight tunnel from `mouth` along `inward`: clear of rock for the body, its far part hidden from the couch.
    static func tunnel(world: CritterWorld, mouth: SIMD3<Float>, inward: SIMD3<Float>, r: Float) -> AquariumReefDen? {
        let dir = simd_normalize(inward)
        guard -dir.z > 0.2 else { return nil }      // the mouth must face the room
        // how far the way in stays clear (cheap: the distance field only)
        var t: Float = 0
        var depth: Float = 0
        while t <= 30 {
            let q = mouth + dir * t
            if world.sdf(q) < r * 0.92 || q.z < -54 + r || abs(q.x) > 71 - r || q.y < world.sand(q.x, q.z) + r * 0.9 { break }
            depth = t
            t += 1.5
        }
        guard depth >= 6 else { return nil }
        // where along it the couch loses sight of the whole body (the occlusion rays: only for tunnels that are long enough)
        var hidden: Float?
        let up = SIMD3<Float>(0, 1, 0), side = simd_normalize(simd_cross(dir, up) + SIMD3(1e-4, 0, 0))
        t = 2
        while t <= min(18, depth - 3) {
            let q = mouth + dir * t
            if world.occluded(q) && world.occluded(q + up * r) && world.occluded(q - up * r) && world.occluded(q + side * r) && world.occluded(q - side * r) {
                hidden = t; break
            }
            t += 1.5
        }
        guard let hd = hidden, hd <= 18, depth >= hd + 3 else { return nil }
        // the mouth itself in view
        guard !world.occluded(mouth - dir * 1.5) else { return nil }
        return AquariumReefDen(mouth: mouth, inward: dir, depth: depth, hiddenAt: hd, radius: r)
    }

    func debugDens() -> SCNNode {
        let n = SCNNode()
        for d in dens {
            for (p, c) in [(d.mouth, AQColor.green), (d.mouth + d.inward * d.hiddenAt, AQColor.red), (d.mouth + d.inward * d.depth, AQColor.yellow)] {
                let s = SCNSphere(radius: 0.6)
                let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = c; s.materials = [m]
                let k = SCNNode(geometry: s); k.simdPosition = p; n.addChildNode(k)
            }
        }
        return n
    }

    // MARK: - Update

    func reset() {
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("moray.run.\(seed)")
        simTime = 0
        mode = .den
        den = 0
        outTarget = 17
        out = outTarget
        yawB = 0; pitchB = 0.15; yawT = 0; pitchT = 0.15
        gapePhase = rng.range(0, 6); swayPhase = rng.range(0, 6); wavePhase = 0
        let forced = ProcessInfo.processInfo.environment["AQ_MORAY_TRAVEL_AT"].flatMap { Double($0) }
        dwellUntil = forced ?? Double(rng.range(45, 90))
        withdrawUntil = 0; knockRelease = nil; lastDisturb = -1
        rail = []; railArc = []
        started = true
        buildOutCurve()
        computeSpine()
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-9 < simTime || !started { reset() }
        world.beginFrame()
        var n = 0
        while simTime + Double(h) <= context.time + 1e-9 && n < 60 * 600 {
            simTime += Double(h)
            step(context, brain: n % 3 == 0)
            n += 1
        }
        computeSpine()
        // fish fix 2 (audit): the eel's least clearance from an album, its girth included
        if AQMotionLog.on, spine.count > 2, !(scene?.sleeveObstacles.isEmpty ?? true) {
            var best = spine[0], bestC: Float = 1e4, bestR: Float = 0
            var arc: Float = 0
            for (k, p) in spine.enumerated() {
                if k > 0 { arc += simd_length(p - spine[k - 1]) }
                let r = Self.radius(arc)
                let c = FishAlbumKeepOut.distance(scene, p) - r
                if c < bestC { bestC = c; best = p; bestR = r }
            }
            FishAlbumKeepOut.track("moray", scene, pos: best, forward: SIMD3(1, 0, 0), halfLength: 0, reach: bestR, t: simTime)
        }
        pose()
        publish()
    }

    func say(_ s: String) { if log { print(String(format: "moray t=%6.2f %@", simTime, s)) } }

    /// The biggest thing nearby that a moray backs away from (0 nothing ... 1 on top of it).
    func threatLevel(at p: SIMD3<Float>) -> Float {
        var l: Float = 0
        if let sh = AquariumReefShark.current {
            let d = sh.distanceToBody(p)
            l = max(l, 1 - (d - 6) / 22)
        }
        if let nb = world.netBox { l = max(l, 1.2 * (1 - nb.distance(to: p) / 40)) }
        for o in scene?.sleeveObstacles ?? [] where o.falling || simd_length(o.velocity) > 2 { l = max(l, 1 - o.distance(to: p) / 35) }
        // (albumfish r4: the next album's planned landing near the den, from the moment it is planned)
        if FishAlbumFear.enabled, let pl = FishAlbumFear.of(scene)?.plan {
            let rb = AquariumMovingObstacle(center: pl.rest, orientation: pl.q, half: pl.half, velocity: .zero, falling: false)
            l = max(l, 0.8 * (1 - rb.distance(to: p) / 30))
        }
        return max(0, min(1, l))
    }

    func step(_ ctx: AquariumContext, brain: Bool) {
        // breathing: the mouth opens and closes about every 3 s, a wide gape now and then
        gapePhase += h * 2 * .pi / 2.3   // (reefremake r2: a visible pump, about every 2.3 s)
        let g = 0.5 + 0.5 * sin(gapePhase)
        if wideGape <= 0, rng.unit() < h / 25 { wideGape = 1 }
        wideGape = max(0, wideGape - h * 0.45)
        let wide = sin(min(1, wideGape) * .pi)
        let gWant: Float = 0.06 + 0.36 * pow(g, 1.4) + 0.28 * wide
        gape += (gWant - gape) * min(1, h * 6)
        swayPhase += h * 2 * .pi * 0.33
        // knocks: back into the den at once, out again when the fright clock says
        for d in ctx.disturbances where d.time > lastDisturb && d.time <= simTime {
            lastDisturb = d.time
            if d.glassTap != nil, let sc = scene {
                let id = Int(truncatingIfNeeded: seed)
                knockRelease = sc.frightRelease(id: id, boldness: 0.85) ?? (simTime + 7)
                withdrawUntil = max(withdrawUntil, knockRelease!)
                if mode == .travel { speed = max(speed, 16) }
            }
        }
        switch mode {
        case .den: stepDen(ctx, brain: brain)
        case .travel: stepTravel(ctx)
        }
    }

    func stepDen(_ ctx: AquariumContext, brain: Bool) {
        let d = dens[den]
        if brain {
            let head = spine.first ?? d.mouth
            let th = max(threatLevel(at: head), threatLevel(at: d.mouth))
            if th > 0.35 { withdrawUntil = max(withdrawUntil, simTime + Double(3 + 4 * th)) }
            let hiding = simTime < withdrawUntil
            if hiding {
                outTarget = th > 0.7 || knockRelease != nil ? -(d.hiddenAt + 1) : -1.5
            } else {
                knockRelease = nil
                outTarget = min(cap, 17 + 3 * sin(Float(simTime) * 0.05 + 1.3))
            }
            // what it watches: a fish passing in front of the den, else a slow look round
            lookTarget = nil
            if !hiding, let s = society {
                var best: Float = 46
                // (reefremake r2: the reef fish with their own brains publish as schools: the tangs, the grammas, the mandarins)
                for f in s.community + s.tetras + s.angelfish + s.puffers + s.gouramis + s.schools.values.flatMap({ $0 }) {
                    let v = f.position - d.mouth
                    let dist = simd_length(v)
                    if dist < best && simd_dot(v, -d.inward) > -4 { best = dist; lookTarget = f.position }
                }
            }
            let base = d.mouth - d.inward * 6
            if let t = lookTarget {
                let v = simd_normalize(t - base)
                let az0 = atan2(-d.inward.z, -d.inward.x)
                yawT = max(-1.0, min(1.0, critterAngle(atan2(v.z, v.x), az0)))
                pitchT = max(-0.45, min(0.65, asin(max(-1, min(1, v.y))) - asin(max(-1, min(1, -d.inward.y)))))
            } else {
                let t = Float(simTime)
                yawT = 0.42 * sin(t * 0.11 + Float(seed % 7)) + 0.15 * sin(t * 0.37)
                pitchT = 0.2 + 0.12 * sin(t * 0.19 + 2)
            }
            // leave for another den now and then
            if !hiding && simTime >= dwellUntil && dens.count > 1 && out > 8 { beginTravel() }
        }
        if mode != .den { return }
        // ease: slow out, fast in; the bend follows slowly (a moray's head moves deliberately)
        let rate: Float = outTarget < out ? 22 : 2.6
        out += max(-rate * h, min(rate * h, outTarget - out))
        let turn: Float = 1.3 * h
        yawB += max(-turn, min(turn, (yawT - yawB) * h * 2.2))
        pitchB += max(-turn, min(turn, (pitchT - pitchB) * h * 2.2))
        cap = min(40, cap + h * 1.5)
        buildOutCurve()
    }

    /// The curve from the mouth out to the head for the current out, bend and sway: bending most toward the head,
    /// the last 5 cm (the head) straight. Tried as wanted, then with less bend, then raised; the first that keeps clear
    /// of rock, sand, glass and the album wins (and if none, the moray pulls in).
    func buildOutCurve() {
        let d = dens[den]
        outPts = [d.mouth]
        guard out > 0.05 else { return }
        let D0 = -d.inward
        let az0 = atan2(D0.z, D0.x), e0 = asin(max(-1, min(1, D0.y)))
        let sway = 0.17 * sin(swayPhase) + 0.05 * sin(gapePhase)   // (reefremake r2: the head sways so it reads)
        let tries: [(Float, Float)] = [(1, 0), (0.7, 0), (0.4, 0.15), (0.15, 0.3), (0, 0.45)]
        var pts = [SIMD3<Float>]()
        var ok = false
        for (k, lift) in tries {
            pts = [d.mouth]
            var p = d.mouth
            let n = max(2, Int(out / 0.5))
            let ds = out / Float(n)
            let neck = max(1, out - 5)
            ok = true
            for j in 1...n {
                let q = Float(j) * ds
                let u = min(1, q / neck)
                let w = pow(u, 1.3)
                let az = az0 + (yawB * k + sway) * w
                let el = e0 + (pitchB * k + lift) * w
                let dir = SIMD3(cos(el) * cos(az), sin(el), cos(el) * sin(az))
                p += dir * ds
                pts.append(p)
                if q > 1.2 && !clear(p, r: Self.radius(out - q) * 0.9) { ok = false }
            }
            if ok { break }
        }
        if !ok { cap = max(0, out - 2); outTarget = min(outTarget, cap) }
        outPts = pts
    }

    func clear(_ p: SIMD3<Float>, r: Float) -> Bool {
        if world.sdf(p) < r { return false }
        if p.y < world.sand(p.x, p.z) + r || p.y > world.waterline - r - 2 { return false }
        if abs(p.x) > 71 - r || p.z > -1 - r || p.z < -54 + r { return false }
        for o in scene?.sleeveObstacles ?? [] where o.distance(to: p) < r + 0.5 { return false }
        return true
    }

    // MARK: travel

    func beginTravel() {
        guard let sc = scene else { return }
        let choices = dens.indices.filter { $0 != den }
        let next = choices[Int(rng.range(0, Float(choices.count) - 0.001))]
        if travelGrid == nil { travelGrid = MorayPathGrid(scene: sc, world: world, clearance: 2.0) }
        let head = spine[0]
        let dn = dens[next]
        let entry = dn.mouth - dn.inward * 3
        guard let path = travelGrid?.path(from: head + (spine[0] - spine[1]) * 1.5, to: entry, obstacles: sc.sleeveObstacles + (world.netBox.map { [$0] } ?? []), clearance: 2.0),
              path.count >= 2 else {
            dwellUntil = simTime + 20; say("no path to den \(next)"); return
        }
        // the rail: the body as it lies now (tail to head), then the way to the next den, then in head first
        var r = [SIMD3<Float>]()
        let ds: Float = 1
        var s = Self.L
        while s > 0.01 { r.append(bodyPointDen(s)); s -= ds }
        r.append(head)
        let shrinkS = dens[den].depth + out          // body deeper than this is in the old den's unclear part
        // a short smooth join from the head along its own direction into the path
        let hd = simd_normalize(spine[0] - spine[1])
        let p1 = path[min(1, path.count - 1)]
        for j in 1...4 { let f = Float(j) / 5; r.append(head + hd * (2.5 * f) + (p1 - head - hd * 2.5) * f * f) }
        r += path.dropFirst()
        r.append(dn.mouth)
        var t: Float = 1
        while t <= dn.depth + Self.L + 6 { r.append(dn.mouth + dn.inward * t); t += 1 }
        rail = r
        railArc = [0]
        for i in 1..<rail.count { railArc.append(railArc[i - 1] + simd_distance(rail[i], rail[i - 1])) }
        headArc = railArc[Int(Self.L / ds)]
        shrinkBefore = Self.L - shrinkS
        destDen = next
        var mi = rail.count - 1
        while mi > 0 && simd_distance(rail[mi], dn.mouth) > 0.01 { mi -= 1 }
        destMouthArc = railArc[mi]
        speed = 0
        mode = .travel
        say("leaves den \(den) for den \(next), path \(path.count) cells")
    }

    func stepTravel(_ ctx: AquariumContext) {
        let into = headArc - destMouthArc
        let want: Float = into > 0 ? 4.5 : (threatLevel(at: spine.first ?? .zero) > 0.4 ? 15 : 7)
        speed += (want - speed) * min(1, h * 0.8)
        // a stall in front of a moving obstacle (the net, a fish's box is ignored)
        if let nb = world.netBox, nb.distance(to: railPoint(headArc + 4)) < 3 { speed *= 0.9 }
        headArc += speed * h
        wavePhase += h * 2 * .pi * (0.25 + speed / 16)
        let dn = dens[destDen]
        if headArc - Self.L >= destMouthArc + dn.hiddenAt + 1 {
            // all of it is in the rock and out of sight: it turns round in there and is a den moray again
            den = destDen
            mode = .den
            out = -(dn.hiddenAt + 1)
            outTarget = out
            yawB = 0; pitchB = 0.1
            dwellUntil = simTime + Double(rng.range(55, 110))
            withdrawUntil = simTime + Double(rng.range(2, 5))
            buildOutCurve()
            say("in den \(den)")
        }
    }

    func railPoint(_ a: Float) -> SIMD3<Float> {
        guard rail.count > 1 else { return rail.first ?? .zero }
        if a <= 0 { return rail[0] + simd_normalize(rail[0] - rail[1]) * (-a) }
        var lo = 0, hi = railArc.count - 1
        if a >= railArc[hi] { return rail[hi] }
        while hi - lo > 1 { let m = (lo + hi) / 2; if railArc[m] <= a { lo = m } else { hi = m } }
        let f = (a - railArc[lo]) / max(1e-5, railArc[hi] - railArc[lo])
        return rail[lo] + (rail[hi] - rail[lo]) * f
    }

    /// In a den: the body point s cm behind the head.
    func bodyPointDen(_ s: Float) -> SIMD3<Float> {
        let d = dens[den]
        if s < out && outPts.count > 1 {
            let q = out - s
            let n = outPts.count - 1
            let f = q / out * Float(n)
            let i = min(n - 1, Int(f))
            let fr = f - Float(i)
            return outPts[i] + (outPts[i + 1] - outPts[i]) * fr
        }
        return d.mouth + d.inward * (s - out)
    }

    func computeSpine() {

        var pts = [SIMD3<Float>](), sh = [Float]()
        for s in pivots {
            switch mode {
            case .den:
                pts.append(bodyPointDen(s))
                let t = s - out
                let d = dens[den]
                var k: Float = t > d.depth ? max(0.02, 1 - (t - d.depth) / 2.5) : 1
                // (reefremake r2: the body behind the den's mouth showed through the cave behind it as a thin, foreshortened
                // banded tube that did not read as the same animal (a visibility test from inside the narrow tunnel always
                // hit its wall). It tapers away from 1 to 4 cm inside the mouth: the eel reads as going into the hole)
                if t > 1 { k = max(0.02, min(k, 1 - (t - 1) / 3)) }
                sh.append(k)
            case .travel:
                let a = headArc - s
                pts.append(railPoint(a))
                var k: Float = 1
                if a < shrinkBefore { k = max(0.02, 1 - (shrinkBefore - a) / 2.5) }
                let into = a - destMouthArc
                let dn = dens[destDen]
                if into > dn.depth { k = min(k, max(0.02, 1 - (into - dn.depth) / 2.5)) }
                sh.append(k)
            }
        }
        // the swimming wave (and a faint one in the den), never deeper into the rock than the clearance allows
        let travelK: Float = mode == .travel ? min(1, speed / 5) : 0
        if pts.count > 2 {
            var out2 = pts
            for i in 1..<pts.count {
                let s = pivots[i]
                let tng = simd_normalize(pts[max(0, i - 1)] - pts[min(pts.count - 1, i + 1)] + SIMD3(1e-5, 0, 0))
                var side = simd_cross(SIMD3<Float>(0, 1, 0), tng)
                if simd_length(side) < 1e-3 { side = SIMD3(0, 0, 1) }
                side = simd_normalize(side)
                var amp: Float
                if mode == .travel {
                    amp = travelK * (0.3 + 1.7 * pow(s / Self.L, 1.3))
                } else {
                    amp = s < out ? 0.25 * (s / max(1, out)) : 0
                }
                let wave = sin(2 * .pi * s / 24 - (mode == .travel ? wavePhase : swayPhase * 0.6))
                let room = max(0, world.sdf(pts[i]) - Self.radius(s) * 0.95)
                amp = min(amp, room)
                out2[i] = pts[i] + side * amp * wave
            }
            pts = out2
        }
        spine = pts
        shrink = sh
    }

    func pose() {
        guard spine.count == pivots.count else { return }
        let root = spine[0]
        skeleton.simdPosition = root
        var frames = [simd_float3x3]()
        for i in 0..<spine.count {
            let a = spine[max(0, i - 1)], b = spine[min(spine.count - 1, i + 1)]
            var fwd = a - b
            if i == 0 || i == 1 { fwd = spine[0] - spine[2] }          // the head is rigid
            frames.append(creatureFrame(fwd, SIMD3(0, 1, 0)))
        }
        for i in 0..<spine.count {
            var f = frames[i]
            let k = shrink[i]
            if k < 0.999 { f = simd_float3x3(columns: (f.columns.0 * k, f.columns.1 * k, f.columns.2 * k)) }
            boneNodes[i].simdTransform = creatureBoneTransform(pivot: spine[i] - root, bind: matrix_identity_float3x3, now: f)
        }
        // the lower jaw: the head's frame turned down about the mouth corner
        let R0 = frames[0]
        let c = cos(-gape), s = sin(-gape)
        let rz = simd_float3x3(columns: (SIMD3(c, s, 0), SIMD3(-s, c, 0), SIMD3(0, 0, 1)))
        let pj = spine[0] + R0 * (jawBind - pivot0Bind)
        var rj = R0 * rz
        if shrink[0] < 0.999 { rj = simd_float3x3(columns: (rj.columns.0 * shrink[0], rj.columns.1 * shrink[0], rj.columns.2 * shrink[0])) }
        boneNodes[jawIndex].simdTransform = creatureBoneTransform(pivot: pj - root, bind: matrix_identity_float3x3, now: rj)
        // the eyes: out to the sides, turned toward what it watches
        for (i, e) in eyes.enumerated() {
            let sg: Float = i == 0 ? -1 : 1
            var want = SIMD3<Float>(0.25, 0.1, sg)
            if let t = lookTarget {
                let ew = spine[0] + R0 * eyeOffsets[i]
                var l = R0.transpose * simd_normalize(t - ew)
                if l.z * sg < 0.15 { l.z = sg * 0.15 }
                want = simd_normalize(want * 0.4 + l)
            }
            e.look(want, h: 1 / 30, speed: 6)
        }
    }

    func publish() {
        guard spine.count > 3 else { return }
        // the visible body as boxes for the fish and the other animals
        var segs = [(Int, Int)]()
        if mode == .den {
            if out > 2 { segs.append((0, max(1, pivots.firstIndex { $0 > out } ?? 3))) }
        } else { segs = [(0, 6), (6, 14), (14, pivots.count - 1)] }
        for (a, b) in segs where shrink[a] > 0.5 {
            let p0 = spine[a], p1 = spine[b]
            let c = (p0 + p1) * 0.5
            let len = simd_distance(p0, p1)
            guard len > 0.5 else { continue }
            let q = simd_quatf(from: SIMD3(1, 0, 0), to: simd_normalize(p0 - p1))
            world.publish(center: c, half: SIMD3(len * 0.5 + 1, 2.2, 2.0), orientation: q, velocity: mode == .travel ? simd_normalize(p0 - p1) * speed : .zero)
        }
    }

    // MARK: - Look

    /// The snowflake skin: albedo (cream with two rows of dark dendritic blotches holding yellow spots, dark speckle, a
    /// dark-mottled snout, a pale belly) and a normal map (fine skin creases, the pores along the jaws).
    /// Painted once per process and quality level (a tank swap reuses them).
    static var skinCache: [Bool: (albedo: CGImage?, normal: CGImage?)] = [:]
    static func skin(top: Bool) -> (albedo: CGImage?, normal: CGImage?) {
        let W = top ? 2048 : 1024, H = top ? 512 : 256
        var rng = AquariumRandom(seed: 0x5A0F)
        struct Blotch { var s: Float; var v: Float; var r: Float; var arms: Float; var ph: Float; var dots: [(Float, Float, Float)] }
        var blotches = [Blotch]()
        let rows: [(Float, Float)] = [(0.25, 1.0), (0.07, 0.95), (0.43, 0.95), (0.6, 0.62), (0.9, 0.62)]
        for (ri, row) in rows.enumerated() {
            var s: Float = 6 + Float(ri % 2) * 1.7 + rng.range(0, 1)
            while s < L - 1 {
                let p = profile(s)
                let rr = (p.a + p.b) * 0.5 * row.1 * rng.range(0.75, 1.1)
                var dots = [(Float, Float, Float)]()
                if row.1 > 0.9 { for _ in 0..<Int(rng.range(1, 3.99)) { dots.append((rng.range(-0.4, 0.4), rng.range(-0.4, 0.4), rng.range(0.16, 0.27))) } }
                blotches.append(Blotch(s: s + rng.range(-0.5, 0.5), v: row.0 + rng.range(-0.025, 0.025), r: rr, arms: Float(Int(rng.range(5, 8))), ph: rng.range(0, 6.28), dots: dots))
                s += 3.6 * rng.range(0.8, 1.2) * (0.7 + 0.3 * p.a / 1.6)
            }
        }
        // head spots and speckle
        var specks = [(Float, Float, Float)]()
        for _ in 0..<(top ? 900 : 600) { specks.append((rng.range(0, L), rng.unit(), rng.range(0.06, 0.16))) }
        for _ in 0..<70 { specks.append((rng.range(0.4, 7.5), rng.unit(), rng.range(0.15, 0.32))) }
        func circ(_ s: Float) -> Float {
            let p = profile(s); let a = p.w, b = (p.a + p.b) * 0.5
            return max(0.2, .pi * (3 * (a + b) - sqrt(max(0, (3 * a + b) * (a + 3 * b)))))
        }
        var px = [SIMD3<Float>](repeating: .zero, count: W * H)
        var hgt = [Float](repeating: 0, count: W * H)
        let cream = SIMD3<Float>(0.93, 0.9, 0.8), dark = SIMD3<Float>(0.05, 0.04, 0.03), brown = SIMD3<Float>(0.28, 0.19, 0.1)
        let yellow = SIMD3<Float>(0.96, 0.76, 0.18)
        // bin the blotches along s
        var bins = [[Int]](repeating: [], count: 64)
        for (i, b) in blotches.enumerated() {
            let lo = max(0, Int((b.s - 3) / L * 64)), hi = min(63, Int((b.s + 3) / L * 64))
            for k in lo...hi { bins[k].append(i) }
        }
        var sbins = [[Int]](repeating: [], count: 128)
        for (i, sp) in specks.enumerated() {
            let lo = max(0, Int((sp.0 - 0.4) / L * 128)), hi = min(127, Int((sp.0 + 0.4) / L * 128))
            for k in lo...hi { sbins[k].append(i) }
        }
        for y in 0..<H {
            let v = (Float(y) + 0.5) / Float(H)
            for x in 0..<W {
                let u = (Float(x) + 0.5) / Float(W)
                let s = u * L
                let C = circ(s)
                var c = cream
                // the belly paler and yellower, the back a touch greyer
                let belly = aqSmoothstep(0.55, 0.75, v) * aqSmoothstep(0.95, 0.75, v)
                c = simd_mix(c, SIMD3(0.97, 0.94, 0.78), SIMD3(repeating: belly * 0.6))
                let n1 = AQNoise.fbm(s * 1.3, v * C * 1.3, octaves: 3, seed: 7)
                c *= 0.9 + 0.16 * n1
                var dk: Float = 0, ye: Float = 0
                for bi in bins[min(63, Int(u * 64))] {
                    let b = blotches[bi]
                    var dvs = v - b.v
                    if dvs > 0.5 { dvs -= 1 } else if dvs < -0.5 { dvs += 1 }
                    let dx = s - b.s, dy = dvs * C
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist > b.r * 2.0 { continue }
                    let th = atan2(dy, dx)
                    let lobe = pow(0.5 + 0.5 * sin(b.arms * th + b.ph + 0.6 * sin(3 * th)), 1.4)
                    let wob = AQNoise.value(s * 3.1 + Float(bi), v * C * 3.1, seed: 11) - 0.5
                    let rb = b.r * (0.62 + 0.55 * lobe + 0.35 * wob)
                    dk = max(dk, aqSmoothstep(rb + 0.07, rb - 0.07, dist))
                    for d in b.dots {
                        let ddx = dx - d.0 * b.r, ddy = dy - d.1 * b.r
                        let dd = sqrt(ddx * ddx + ddy * ddy)
                        ye = max(ye, aqSmoothstep(d.2 * b.r + 0.05, d.2 * b.r - 0.05, dd))
                    }
                }
                for si in sbins[min(127, Int(u * 128))] {
                    let sp = specks[si]
                    var dv = abs(v - sp.1); dv = min(dv, 1 - dv)
                    let dx = s - sp.0, dy = dv * C
                    let dd = sqrt(dx * dx + dy * dy)
                    if dd < sp.2 + 0.05 { dk = max(dk, aqSmoothstep(sp.2 + 0.04, sp.2 - 0.04, dd) * (s < 8 ? 1 : 0.9)) }
                }
                // a fine dark reticulation between the blotches, stronger toward the tail
                let ret = AQNoise.fbm(s * 2.4, v * C * 2.4, octaves: 2, seed: 23)
                dk = max(dk, aqSmoothstep(0.06, 0.0, abs(ret - 0.5)) * 0.45 * aqSmoothstep(8, 30, s))
                // the snout: dark mottled, the lips pale with dark bars
                if s < 1.6 { dk = max(dk, aqSmoothstep(0.45, 0.6, AQNoise.fbm(s * 4, v * C * 4, octaves: 2, seed: 31)) * (1 - s / 1.6)) }
                let edge = aqSmoothstep(0.0, 0.5, dk) * aqSmoothstep(1.0, 0.6, dk)
                c = simd_mix(c, brown, SIMD3(repeating: edge * 0.6))
                c = simd_mix(c, dark, SIMD3(repeating: dk))
                c = simd_mix(c, yellow, SIMD3(repeating: ye * dk))
                px[y * W + x] = c
                // creases round the body (folds when it bends), finer ones along it, pores along the jaws
                var hh = 0.35 * sin(s * 7.5 + 2.5 * AQNoise.value(s * 0.8, v * 9, seed: 41)) * aqSmoothstep(5, 12, s)
                hh += 0.25 * (AQNoise.fbm(s * 9, v * C * 9, octaves: 2, seed: 43) - 0.5)
                if s < 4.5 {
                    for vv: Float in [0.02, 0.48, 0.52, 0.98] {
                        let ph = s * 3.2
                        let dd = sqrt(pow((ph - ph.rounded()) / 3.2, 2) + pow((v - vv) * C, 2))
                        hh -= 1.2 * aqSmoothstep(0.12, 0.0, dd)
                    }
                }
                hgt[y * W + x] = hh
            }
        }
        return (RHKit.image(W, H, px), RHKit.normalMap(W, H, hgt, strength: top ? 1.6 : 1.0))
    }

    /// The mouth's inside (dark, pinkish grey) and the yellow nostrils; the rest is the painted skin.
    static let surfaceShader = """
    #pragma body
    float2 mrUV = _surface.diffuseTexcoord;
    if (mrUV.y > 25.0) {
        _surface.diffuse.rgb = float3(0.95, 0.74, 0.16);
        _surface.roughness = 0.35;
    } else if (mrUV.y > 15.0) {
        _surface.diffuse.rgb = float3(0.16, 0.09, 0.09) * (0.6 + 0.4 * fract(mrUV.y));
        _surface.roughness = 0.25;
    }
    """
}

/// The moray's way through the rockwork: free cells (3 cm) where the rock is at least `clearance` away, searched with
/// costs that keep it low and close along the rock (a moray hugs cover), away from the anemones and corals on the sand.
final class MorayPathGrid {
    let origin: SIMD3<Float>
    let cell: Float = 3
    let nx: Int, ny: Int, nz: Int
    var free: [Bool]
    var cost: [Float]
    let world: CritterWorld

    init(scene: AquariumScene, world: CritterWorld, clearance: Float) {
        self.world = world
        let t = scene.tank
        origin = SIMD3(-t.width / 2, 0, -t.depth)
        nx = Int((t.width / 3).rounded(.up)); ny = Int((t.waterline / 3).rounded(.up)); nz = Int((t.depth / 3).rounded(.up))
        free = [Bool](repeating: false, count: nx * ny * nz)
        cost = [Float](repeating: 1, count: nx * ny * nz)
        let keep = scene.plantBed?.reef?.keepOut ?? []
        for k in 0..<nz { for j in 0..<ny { for i in 0..<nx {
            let c = origin + (SIMD3(Float(i), Float(j), Float(k)) + 0.5) * cell
            let sand = world.sand(c.x, c.z)
            var ok = c.y > sand + clearance && c.y < t.waterline - 6
            ok = ok && abs(c.x) < t.width / 2 - clearance - 1 && c.z < -clearance - 1 && c.z > -t.depth + clearance + 1
            let d = ok ? world.sdf(c) : 0
            ok = ok && d >= clearance
            let id = (k * ny + j) * nx + i
            free[id] = ok
            if ok {
                var w: Float = 1 + 2.5 * min(1, max(0, (d - 3) / 8)) + 0.05 * max(0, c.y - sand - 10)
                if c.y < sand + 12 && keep.contains(where: { simd_length(SIMD2($0.centre.x - c.x, $0.centre.z - c.z)) < $0.radius + 2 }) { w += 4 }
                cost[id] = w
            }
        } } }
    }

    func cellOf(_ p: SIMD3<Float>) -> SIMD3<Int> {
        let q = (p - origin) / cell
        return SIMD3(max(0, min(nx - 1, Int(q.x))), max(0, min(ny - 1, Int(q.y))), max(0, min(nz - 1, Int(q.z))))
    }
    func centre(_ c: SIMD3<Int>) -> SIMD3<Float> { origin + (SIMD3<Float>(Float(c.x), Float(c.y), Float(c.z)) + 0.5) * cell }
    func id(_ c: SIMD3<Int>) -> Int { (c.z * ny + c.y) * nx + c.x }

    func nearestFree(_ p: SIMD3<Float>, blocked: Set<Int>) -> SIMD3<Int>? {
        let c0 = cellOf(p)
        var best: SIMD3<Int>?, bd = Float.infinity
        for r in 0...3 {
            for dz in -r...r { for dy in -r...r { for dx in -r...r where max(abs(dx), abs(dy), abs(dz)) == r {
                let c = c0 &+ SIMD3(dx, dy, dz)
                guard c.x >= 0, c.y >= 0, c.z >= 0, c.x < nx, c.y < ny, c.z < nz, free[id(c)], !blocked.contains(id(c)) else { continue }
                let d = simd_distance(centre(c), p)
                if d < bd { bd = d; best = c }
            } } }
            if best != nil { return best }
        }
        return nil
    }

    /// A smoothed path (1 cm steps) from a to b, or nil.
    func path(from a: SIMD3<Float>, to b: SIMD3<Float>, obstacles: [AquariumMovingObstacle], clearance: Float) -> [SIMD3<Float>]? {
        var blocked = Set<Int>()
        for o in obstacles {
            let r = max(o.half.x, o.half.y, o.half.z) + clearance + cell
            let lo = cellOf(o.center - SIMD3(repeating: r)), hi = cellOf(o.center + SIMD3(repeating: r))
            for k in lo.z...hi.z { for j in lo.y...hi.y { for i in lo.x...hi.x {
                let c = SIMD3(i, j, k)
                if o.distance(to: centre(c)) < clearance + 1 { blocked.insert(id(c)) }
            } } }
        }
        guard let s = nearestFree(a, blocked: blocked), let g = nearestFree(b, blocked: blocked) else { return nil }
        let n = free.count
        var dist = [Float](repeating: .infinity, count: n)
        var prev = [Int32](repeating: -1, count: n)
        var heap = [(Float, Int)]()
        func push(_ e: (Float, Int)) {
            heap.append(e); var i = heap.count - 1
            while i > 0 { let p = (i - 1) / 2; if heap[p].0 <= heap[i].0 { break }; heap.swapAt(p, i); i = p }
        }
        func pop() -> (Float, Int) {
            let top = heap[0]; let last = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = last; var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1; var m = i
                    if l < heap.count && heap[l].0 < heap[m].0 { m = l }
                    if r < heap.count && heap[r].0 < heap[m].0 { m = r }
                    if m == i { break }; heap.swapAt(m, i); i = m
                }
            }
            return top
        }
        let si = id(s), gi = id(g)
        dist[si] = 0; push((0, si))
        var found = false
        while !heap.isEmpty {
            let (d, ci) = pop()
            if d > dist[ci] { continue }
            if ci == gi { found = true; break }
            let cz = ci / (nx * ny), cy = (ci / nx) % ny, cx = ci % nx
            for dz in -1...1 { for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 || dz != 0 {
                let x = cx + dx, y = cy + dy, z = cz + dz
                guard x >= 0, y >= 0, z >= 0, x < nx, y < ny, z < nz else { continue }
                let ni = (z * ny + y) * nx + x
                guard free[ni], !blocked.contains(ni) else { continue }
                let step = sqrt(Float(dx * dx + dy * dy + dz * dz)) * cell * (cost[ni] + cost[ci]) * 0.5
                let nd = d + step
                if nd < dist[ni] { dist[ni] = nd; prev[ni] = Int32(ci); push((nd, ni)) }
            } } }
        }
        guard found else { return nil }
        var cells = [SIMD3<Float>]()
        var ci = gi
        while ci != si {
            let cz = ci / (nx * ny), cy = (ci / nx) % ny, cx = ci % nx
            cells.append(centre(SIMD3(cx, cy, cz)))
            ci = Int(prev[ci])
        }
        cells.append(a)
        cells.reverse()
        cells.append(b)
        // smooth (Chaikin, keeping clear), then resample at 1 cm
        var pts = cells
        for _ in 0..<3 {
            guard pts.count > 2 else { break }
            var q = [pts[0]]
            for i in 0..<(pts.count - 1) {
                let p0 = pts[i], p1 = pts[i + 1]
                let a1 = p0 * 0.75 + p1 * 0.25, b1 = p0 * 0.25 + p1 * 0.75
                q.append(world.sdf(a1) >= clearance * 0.85 ? a1 : p0)
                q.append(world.sdf(b1) >= clearance * 0.85 ? b1 : p1)
            }
            q.append(pts[pts.count - 1])
            pts = q
        }
        var outp = [pts[0]]
        var acc: Float = 0
        for i in 1..<pts.count {
            var p0 = pts[i - 1]
            let p1 = pts[i]
            var seg = simd_distance(p0, p1)
            while acc + seg >= 1 {
                let f = (1 - acc) / seg
                p0 = p0 + (p1 - p0) * f
                outp.append(p0)
                seg = simd_distance(p0, p1)
                acc = 0
            }
            acc += seg
        }
        outp.append(pts[pts.count - 1])
        return outp
    }
}
