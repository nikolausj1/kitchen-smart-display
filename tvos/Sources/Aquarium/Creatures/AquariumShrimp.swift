import Foundation
import SceneKit
import simd

// Amano shrimp (Caridina multidentata), a handful, about 7 cm at 1.8x. Hybrid like the crayfish: the generated body
// (`creatures/shrimp`, Meshy) bound to a carapace bone and three abdominal bones, nearly transparent; procedural
// legs, antennae and antennules. Fixed 30 Hz steps from t = 0, seeded.
//
// They live on the wood and the stone (perches: upward-facing hardscape surfaces in view, found at build), picking
// constantly with the two front pairs of legs (alternately down to the surface and up to the mouth), shuffling a
// few millimetres now and then, and every so often hover-swimming to another perch (an arc, swimmerets beating, legs
// trailing). A startle: a backward flick (the abdomen snaps under, a fast dart tail first), then a slow sink and a
// swim back to the nearest perch.

public final class AquariumShrimp: AquariumAnimals {
    public let node = SCNNode()
    weak var scene: AquariumScene?
    let k: Float
    let seed: UInt64
    var rng: AquariumRandom
    var perches: [(p: SIMD3<Float>, n: SIMD3<Float>)] = []
    public private(set) var triangleCount = 0
    public var log = ProcessInfo.processInfo.environment["AQ_SHRIMP_LOG"] != nil

    enum Mode { case pick, shuffle, swim, flick, sink, scurry, hold }
    struct S {
        let root: SCNNode
        let bones: [SCNNode]
        var pos = SIMD3<Float>.zero, vel = SIMD3<Float>.zero
        var yaw: Float = 0, pitch: Float = 0, roll: Float = 0
        var up = SIMD3<Float>(0, 1, 0)
        var mode = Mode.pick
        var t: Float = 0
        var perch = 0
        var from = SIMD3<Float>.zero, to = SIMD3<Float>.zero, dur: Float = 1, u: Float = 0
        var curl: Float = 0
        var phase: Float = 0
        var pickPhase: Float = 0
        var swimmeret: Float = 0
        var antPhase: Float = 0
        var lastDisturb: Double = -1
        /// Round 5: after a knock, when the fright clock lets it leave cover, and the cover it runs to.
        var knockRelease: Double?
        var hideTo = SIMD3<Float>.zero
    }
    var shrimp: [S] = []
    /// Albumfish: each shrimp's memory of the album (FishAlbumFear; read for the trace).
    private var albumFear: [FishAlbumFearState] = []
    private let albumTemper = FishTemperament.named("shrimp")
    var simTime: Double = 0
    // rig: bones 0 body, 1-3 abdomen, then legs (2 per leg, 10 legs), antennae (3 per side), antennules (1 per side)
    let abdPivots: [SIMD3<Float>] = [SIMD3(0, 0.75, 0), SIMD3(-1.25, 0.6, 0), SIMD3(-2.5, 0.4, 0)]
    var legHips: [SIMD3<Float>] = []
    var legBones: [(Int, Int)] = []
    var antBones: [[Int]] = []
    var anlBones: [Int] = []
    var bindFrames: [simd_float3x3] = []
    var pivots: [SIMD3<Float>] = []
    public var positions: [SIMD3<Float>] { shrimp.map { $0.pos } }
    public var centroid: SIMD3<Float> { shrimp.first?.pos ?? .zero }

    public init?(scene: AquariumScene, scale: Float, count: Int = 5, seed: UInt64) {
        self.scene = scene
        self.k = scale / 1.8
        self.seed = seed
        rng = scene.random.fork("shrimp.\(seed)")
        node.name = "shrimp"
        findPerches()
        guard !perches.isEmpty else { print("Aquarium: shrimp: no perches"); return nil }
        let asset = ProcessInfo.processInfo.environment["AQ_SHRIMP_PROCEDURAL"] != nil ? nil : CreatureAsset.load("shrimp")
        let mats = AquariumShrimp.materials(scene: scene, asset: asset)
        for _ in 0..<count {
            let b = build(asset: asset, shell: mats.0, limbs: mats.1)
            b.root.childNodes.first?.simdScale = SIMD3(repeating: k)
            node.addChildNode(b.root)
            shrimp.append(S(root: b.root, bones: b.bones))
            triangleCount += b.tris
        }
        reset()
    }

    func sand(_ x: Float, _ z: Float) -> Float { scene?.sandHeight(x: x, z: z) ?? 2 }

    /// Upward-facing wood and stone the camera can see, at least 4 cm above the sand.
    func findPerches() {
        guard let hs = scene?.hardscape as? AquariumScape else { return }
        var out: [(SIMD3<Float>, SIMD3<Float>)] = []
        var x: Float = -62
        while x <= 62 {
            var z: Float = -44
            while z <= -8 {
                var y: Float = 60
                var hit: SIMD3<Float>?
                while y > sand(x, z) + 3 {
                    let d = hs.distance(to: SIMD3(x, y, z))
                    if d < 0.3 { hit = SIMD3(x, y, z); break }
                    y -= max(0.4, d * 0.8)
                }
                if let p = hit {
                    let n = hs.normal(at: p)
                    let nearStem = (scene?.stemObstacles ?? []).contains { st in simd_length(SIMD2(st.base.x - p.x, st.base.z - p.z)) < st.radius + 7 && p.y < st.base.y + st.height + 2 }
                    if n.y > 0.55 && p.y > sand(x, z) + 4 && !nearStem && !occluded(p + n * 1.5, hs) { out.append((p, n)) }
                }
                z += 4
            }
            x += 4
        }
        // not on an anemone, an urchin or a feather duster (integration, round 3)
        let keep = scene?.plantBed?.reef?.keepOut ?? []
        perches = out.filter { o in !keep.contains { simd_length(SIMD2(o.0.x - $0.centre.x, o.0.z - $0.centre.z)) < $0.radius + 1.5 && abs(o.0.y - $0.centre.y) < $0.radius + 4 } }
            .map { (p: $0.0, n: $0.1) }
        if log { print("shrimp: \(perches.count) perches") }
    }

    func occluded(_ p: SIMD3<Float>, _ hs: AquariumScape) -> Bool {
        let cam = SIMD3<Float>(0, 40.5, 350 / 0.75)
        let dir = simd_normalize(cam - p)
        var t: Float = 1
        while t < 70 {
            let q = p + dir * t
            if q.z > 0 { return false }
            let d = hs.distance(to: q)
            if d < 0.3 { return true }
            t += max(0.5, d * 0.9)
        }
        return false
    }

    func reset() {
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("shrimp.\(seed)")
        simTime = 0
        // spread over the perches, a couple sometimes near each other
        for i in shrimp.indices {
            let pi = Int(rng.unit() * Float(perches.count)) % perches.count
            shrimp[i].perch = pi
            shrimp[i].pos = perches[pi].p + perches[pi].n * 0.05
            shrimp[i].up = perches[pi].n
            // critters2 round 3: side-on to the glass (heading near +x or -x). Seen nose-on over the slab's edge a
            // shrimp foreshortens to an upright sliver with its legs hanging below it: "standing on its tail like a
            // chess piece" (outside review, 2/10)
            shrimp[i].yaw = (rng.unit() < 0.5 ? 0 : Float.pi) + rng.range(-0.45, 0.45)
            shrimp[i].mode = .pick
            shrimp[i].t = rng.range(1, 4)
            shrimp[i].phase = rng.range(0, 6)
            shrimp[i].lastDisturb = -1
        }
    }

    /// Penetration probes for the render tool's `--solid-check` (round 4): each shrimp's body centre.
    public var limbPoints: [SIMD3<Float>] { shrimp.map { $0.pos + $0.up * 0.3 } }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            simTime += 1.0 / 30
            step(context, h: 1.0 / 30)
            n += 1
        }
        for i in shrimp.indices { pose(i) }
    }

    func groundBelow(_ p: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        if let hs = scene?.hardscape as? AquariumScape {
            var y = p.y + 1
            while y > sand(p.x, p.z) {
                let d = hs.distance(to: SIMD3(p.x, y, p.z))
                if d < 0.3 { let q = SIMD3(p.x, y, p.z); return (q, hs.normal(at: q)) }
                y -= max(0.3, d * 0.8)
            }
        }
        return (SIMD3(p.x, sand(p.x, p.z), p.z), SIMD3(0, 1, 0))
    }

    func step(_ ctx: AquariumContext, h: Float) {
        while albumFear.count < shrimp.count { albumFear.append(FishAlbumFearState(label: "albumfear.shrimp\(albumFear.count)")) }
        if FishAlbumFear.trace || FishAlbumFear.needs(scene, albumFear[0]) || albumFear.contains(where: { !$0.calm }) {
            for i in shrimp.indices {
                FishAlbumFear.read(scene, &albumFear[i], pos: shrimp[i].pos, L: 3 * k, speed: simd_length(shrimp[i].vel), albumTemper, kind: "shrimp")
                // albumfish r4: a shrimp under the next album's way down or on its landing spot walks off along the sand
                if FishAlbumFear.enabled && albumFear[i].avoid > 0.15 && (shrimp[i].mode == .hold || shrimp[i].mode == .pick || shrimp[i].mode == .shuffle) {
                    var to = shrimp[i].pos + albumFear[i].avoidDir * 20 * k.squareRoot()
                    to.y = sand(to.x, to.z) + 0.3
                    shrimp[i].mode = .scurry; shrimp[i].from = shrimp[i].pos; shrimp[i].to = to; shrimp[i].u = 0
                    shrimp[i].dur = simd_length(to - shrimp[i].pos) / (8 * k.squareRoot()) + 0.4
                }
            }
        }
        for i in shrimp.indices {
            var s = shrimp[i]
            s.t -= h
            s.phase += h
            // a startle in reach: the backward flick
            for d in ctx.disturbances where d.time > s.lastDisturb && d.time <= simTime {
                s.lastDisturb = d.time
                let knock = d.glassTap != nil
                let d = d.felt(at: s.pos)   // tap the glass (AquariumTapGlass.swift)
                let dist = simd_length(d.position - s.pos)
                if knock, let sc = scene {
                    // round 5: flick, then scurry to a low hidden spot and stay until the fright clock lets go
                    let id = Int(truncatingIfNeeded: seed) &* 16 &+ i
                    s.knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (simTime + 7)
                    if let sp = sc.hideSpot(from: s.pos, aboveSand: 0...3, reach: 80, claim: id) {
                        s.hideTo = SIMD3(sp.position.x, sand(sp.position.x, sp.position.z) + 0.3, sp.position.z)
                    } else {
                        s.hideTo = SIMD3(s.pos.x, sand(s.pos.x, s.pos.z) + 0.3, s.pos.z)    // nothing in reach: sinks where it is
                    }
                    if s.mode == .hold || s.mode == .scurry { s.mode = .scurry; s.from = s.pos; s.to = s.hideTo; s.dur = simd_length(s.to - s.from) / (16 * k.squareRoot()) + 0.3; s.u = 0; continue }
                }
                // (albumfish: an album event startles less when the tank was scared under a minute ago, FishAlbumFear)
                let hab: Float = !knock && d.strength >= 0.5 ? FishAlbumFear.habituation(scene) : 1
                if (knock || d.strength * hab * max(0, 1 - dist / 70) > 0.15) && s.mode != .flick {
                    let back = SIMD3<Float>(-cos(s.yaw), 0, sin(s.yaw))
                    s.vel = back * rng.range(38, 55) * k.squareRoot() + SIMD3(0, rng.range(6, 14), 0)
                    s.mode = .flick; s.t = 0.35; s.curl = 1
                }
            }
            switch s.mode {
            case .pick:
                // round 4 (fishlife, feeding time): a bit that reached the sand nearby is worth a short swim; one in
                // reach of the claws is picked up and eaten
                if let food = AquariumFood.current, let b = food.nearest(to: s.pos, within: 30 * k, where: { $0.state == .bottom }) {
                    if simd_length(b.pos - s.pos) < 1.6 * k { food.eat(b.id); s.t = max(s.t, rng.range(2, 5)) }
                    else if s.t > 0.5 {
                        s.mode = .swim; s.from = s.pos; s.to = b.pos
                        s.dur = simd_length(s.to - s.from) / (5.5 * k.squareRoot()) + 0.6; s.u = 0
                        break
                    }
                }
                s.pickPhase += h * 2.6
                s.swimmeret = max(0, s.swimmeret - h * 2)
                // (critters2 round 3: it steps round to side-on or three-quarter while it picks)
                let sn = sin(s.yaw)
                if abs(sn) > 0.45 {
                    let c = max(-0.4, min(0.4, sn))
                    let target = cos(s.yaw) >= 0 ? asin(c) : Float.pi - asin(c)
                    s.yaw += angleDiff(target, s.yaw) * min(1, h * 1.2)
                }
                if s.t <= 0 {
                    let r = rng.unit()
                    if r < 0.8 {
                        // a short walk along the surface (critters2 round 3: 1.5 to 4 cm, mostly across the view, every
                        // few seconds; the old 1 cm shuffle every 4 to 18 s read as frozen from the couch)
                        s.mode = .shuffle; s.t = 1.5
                        let dir = SIMD3<Float>(rng.unit() < 0.5 ? 1 : -1, 0, rng.range(-0.35, 0.35))
                        var to = s.pos + simd_normalize(dir) * rng.range(1.5, 4) * k
                        // stay on this perch's surface: the ground under the goal no more than 1 cm off
                        let g = groundBelow(to + SIMD3(0, 1.5, 0))
                        if abs(g.0.y - s.pos.y) > 1 { to = s.pos - simd_normalize(dir) * 1.5 * k }
                        s.from = s.pos; s.to = to
                    } else {
                        // off to another perch, not far
                        let cands = perches.indices.filter { j in let d = simd_length(perches[j].p - s.pos); return d > 6 && d < 40 }
                        if let j = cands.isEmpty ? nil : cands[Int(rng.unit() * Float(cands.count)) % cands.count] {
                            s.mode = .swim; s.perch = j; s.from = s.pos; s.to = perches[j].p + perches[j].n * 0.05
                            s.dur = simd_length(s.to - s.from) / (5.5 * k.squareRoot()) + 0.8; s.u = 0
                        } else { s.t = rng.range(4, 10) }
                    }
                }
            case .shuffle:
                let f = max(0, min(1, 1 - s.t / 1.5))
                var p = s.from + (s.to - s.from) * f
                let g = groundBelow(p + SIMD3(0, 1.5, 0))
                p.y = g.0.y; s.up = simd_normalize(s.up * 0.9 + g.1 * 0.1)
                let d = s.to - s.from
                if simd_length(SIMD2(d.x, d.z)) > 0.1 { s.yaw += angleDiff(atan2(-d.z, d.x), s.yaw) * min(1, h * 6) }
                s.pos = p
                s.pickPhase += h * 1.5
                if s.t <= 0 { s.mode = .pick; s.t = rng.range(1.5, 5) }
            case .swim:
                s.u += h / s.dur
                let u = min(1, s.u)
                let e = u * u * (3 - 2 * u)
                let lift = sin(u * .pi) * max(3, simd_length(s.to - s.from) * 0.3)
                let np = s.from + (s.to - s.from) * e + SIMD3(0, lift, 0)
                let d = np - s.pos
                if simd_length(SIMD2(d.x, d.z)) > 0.01 { s.yaw += angleDiff(atan2(-d.z, d.x), s.yaw) * min(1, h * 5) }
                s.pitch = max(-0.5, min(0.5, atan2(d.y, max(0.01, simd_length(SIMD2(d.x, d.z)))) * 0.6))
                s.pos = np
                s.swimmeret = 1
                s.up = simd_normalize(s.up * 0.9 + SIMD3(0, 0.1, 0))
                if u >= 1 { s.mode = .pick; s.t = rng.range(2, 6); s.pitch = 0; s.up = perches[s.perch].n }
            case .flick:
                s.vel *= exp(-h / 0.12)
                s.pos += s.vel * h
                s.curl = max(0, s.curl - h * 2.5)
                s.pitch = 0.3
                if s.t <= 0 {
                    if s.knockRelease != nil {
                        s.mode = .scurry; s.from = s.pos; s.to = s.hideTo; s.u = 0
                        s.dur = simd_length(s.to - s.from) / (16 * k.squareRoot()) + 0.3
                    } else { s.mode = .sink; s.t = rng.range(1.5, 3) }
                }
            case .scurry:
                // a low dash along the sand to cover (legs and swimmerets going)
                s.u += h / s.dur
                let u = min(1, s.u)
                var np = s.from + (s.to - s.from) * (u * u * (3 - 2 * u))
                np.y = max(np.y, sand(np.x, np.z) + 0.3)
                let d = np - s.pos
                if simd_length(SIMD2(d.x, d.z)) > 0.01 { s.yaw += angleDiff(atan2(-d.z, d.x), s.yaw) * min(1, h * 8) }
                s.pitch *= 0.9
                s.pos = np
                s.swimmeret = 1
                s.pickPhase += h * 6
                s.up = simd_normalize(s.up * 0.9 + SIMD3(0, 0.1, 0))
                if u >= 1 { s.mode = .hold }
            case .hold:
                // tucked in cover (still, antennae twitching) until released, then back to the nearest perch
                s.swimmeret = max(0, s.swimmeret - h * 2)
                s.pickPhase += h * 0.4
                if simTime >= (s.knockRelease ?? 0) { s.knockRelease = nil; s.mode = .sink; s.t = 0 }
            case .sink:
                s.pos.y -= 2.2 * h
                s.swimmeret = 0.6
                s.pitch *= 0.95
                let floor = sand(s.pos.x, s.pos.z) + 0.6
                if s.pos.y < floor { s.pos.y = floor }
                if s.t <= 0 {
                    // back to the nearest perch
                    let j = perches.indices.min { simd_length(perches[$0].p - s.pos) < simd_length(perches[$1].p - s.pos) } ?? 0
                    s.mode = .swim; s.perch = j; s.from = s.pos; s.to = perches[j].p + perches[j].n * 0.05
                    s.dur = simd_length(s.to - s.from) / (5 * k.squareRoot()) + 0.8; s.u = 0
                }
            }
            // never inside the glass or the hardscape
            s.pos.x = min(70, max(-70, s.pos.x)); s.pos.z = min(-1.5, max(-53, s.pos.z))
            if let hs = scene?.hardscape as? AquariumScape, s.mode == .flick || s.mode == .sink || s.mode == .scurry || s.mode == .hold {
                let d = hs.distance(to: s.pos)
                if d < 0.6 { s.pos += hs.normal(at: s.pos) * (0.6 - d) }
            }
            if s.mode == .swim || s.mode == .flick || s.mode == .scurry, let sc = scene { sc.plantPushers.append(AquariumPlantPusher(position: s.pos, radius: 3 * k, velocity: s.vel)) }
            shrimp[i] = s
        }
    }

    func angleDiff(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }

    // MARK: - Pose

    /// Round 4: nothing of a shrimp inside stone, wood, an album or the glass (it perches ON surfaces).
    func solidD(_ p: SIMD3<Float>) -> Float {
        var d = scene?.hardscape?.distance(to: p) ?? 99
        for o in scene?.movingObstacles ?? [] { d = min(d, o.distance(to: p)) }   // the albums and the crayfish
        if let n = scene?.net { d = min(d, AquariumBottomCrew.netDistance(n, p), AquariumBottomCrew.netDistance(n, p, ahead: 0.05)) }
        let tk = scene?.tank
        return min(d, (tk?.width ?? 144) / 2 - abs(p.x), -p.z, (tk?.depth ?? 55) + p.z)
    }
    func holdOut(_ i: Int) {
        for _ in 0..<3 {
            let c = shrimp[i].pos + shrimp[i].up * 0.3
            let d = solidD(c)
            if d >= 0.2 { break }
            let e: Float = 0.25
            var g = SIMD3<Float>(solidD(c + SIMD3(e, 0, 0)) - solidD(c - SIMD3(e, 0, 0)), solidD(c + SIMD3(0, e, 0)) - solidD(c - SIMD3(0, e, 0)),
                                 solidD(c + SIMD3(0, 0, e)) - solidD(c - SIMD3(0, 0, e)))
            if simd_length(g) < 1e-5 { g = shrimp[i].up }
            shrimp[i].pos += simd_normalize(g) * (0.22 - d)
        }
    }

    func pose(_ i: Int) {
        holdOut(i)
        let s = shrimp[i]
        // stand on the surface: up along its normal, heading yaw
        let qYaw = simd_quatf(angle: s.yaw, axis: SIMD3(0, 1, 0))
        let tilt = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(s.up * 0.6 + SIMD3(0, 0.4, 0)))
        s.root.simdPosition = s.pos + s.up * 0.45 * k
        s.root.simdOrientation = tilt * qYaw * simd_quatf(angle: s.pitch, axis: SIMD3(0, 0, 1))
        func mat(_ r: simd_float3x3, _ p: SIMD3<Float>) -> simd_float4x4 {
            simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(p, 1)))
        }
        func rz(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 0, 1))) }
        let t = Float(simTime) + s.phase
        let b = s.bones
        b[0].simdTransform = mat(matrix_identity_float3x3, .zero)
        // abdomen: a slight resting curve, breathing, the flick curls it under
        var R = matrix_identity_float3x3
        var piv = abdPivots[0]
        for j in 0..<3 {
            if j > 0 { piv = piv + R * (abdPivots[j] - abdPivots[j - 1]) }
            R = R * rz(0.06 + 0.02 * sin(t * 1.3 + Float(j)) + s.curl * [0.5, 0.6, 0.7][j])
            b[1 + j].simdTransform = mat(R, piv)
        }
        // legs: front two pairs pick (down to the surface, up to the mouth, alternating), the rest stand or trail
        let swimming = s.mode == .swim || s.mode == .flick || s.mode == .sink || s.mode == .scurry
        for (li, hip) in legHips.enumerated() {
            let pair = li / 2, sg: Float = li % 2 == 0 ? -1 : 1
            let (bu, bl) = legBones[li]
            var down: Float, fwd: Float, bend: Float
            if swimming {
                down = 0.4; fwd = -0.9; bend = 0.3
            } else if pair < 2 {
                let ph = s.pickPhase * (pair == 0 ? 1 : 1.13) + (sg > 0 ? .pi : 0) + Float(pair) * 1.7
                let c = 0.5 + 0.5 * sin(ph)
                down = 0.9 - 0.75 * c; fwd = 0.6 + 0.3 * c; bend = 0.6 + 1.0 * c
            } else {
                let shuffle: Float = s.mode == .shuffle ? 0.25 * sin(t * 9 + Float(li)) : 0.03 * sin(t * 1.7 + Float(li))
                down = 1.0; fwd = [0.2, -0.15, -0.5][pair - 2] + shuffle; bend = 0.9
            }
            // held under the body: out a little and up to a high knee, then down to the surface
            let d1 = simd_normalize(SIMD3<Float>(sin(fwd) * 0.7, 0.35 - 0.25 * down, sg * 0.55))
            let knee = hip + d1 * 0.9
            let d2 = simd_normalize(SIMD3<Float>(sin(fwd) * 0.35, -1 - bend * 0.25, sg * (0.25 - bend * 0.1)))
            b[bu].simdTransform = creatureBoneTransform(pivot: hip, bind: bindFrames[bu], now: creatureFrame(d1, SIMD3(0, 1, 0)))
            b[bl].simdTransform = creatureBoneTransform(pivot: knee, bind: bindFrames[bl], now: creatureFrame(d2, SIMD3(1, 0, 0)))
        }
        // antennae: long feelers sweeping on slow rhythms, streaming back in a swim
        for (si, chain) in antBones.enumerated() {
            let sg: Float = si == 0 ? -1 : 1
            var p = pivots[chain[0]]
            var yaw = sg * (0.5 + 0.35 * sin(t * 0.8 + Float(si) * 2)), pitch: Float = 0.25 + 0.15 * sin(t * 0.6 + Float(si))
            if swimming { yaw = sg * 2.6; pitch = 0.1 }
            for (j, bi) in chain.enumerated() {
                let d = SIMD3<Float>(cos(pitch) * cos(yaw), sin(pitch), cos(pitch) * sin(yaw))
                b[bi].simdTransform = creatureBoneTransform(pivot: p, bind: bindFrames[bi], now: creatureFrame(d, SIMD3(0, 1, 0)))
                p += d * 1.3
                yaw += sg * (swimming ? 0.05 : 0.25) + 0.12 * sin(t * 1.9 + Float(j))
                pitch -= 0.12
            }
        }
        for (si, bi) in anlBones.enumerated() {
            let sg: Float = si == 0 ? -1 : 1
            let fl = max(0, sin(t * 3.1 + Float(si) * 2)) * 0.4
            let d = simd_normalize(SIMD3<Float>(1, 0.5 - fl, sg * 0.25))
            b[bi].simdTransform = creatureBoneTransform(pivot: pivots[bi], bind: bindFrames[bi], now: creatureFrame(d, SIMD3(0, 1, 0)))
        }
    }

    // MARK: - Model

    static func materials(scene: AquariumScene, asset: CreatureAsset?) -> (SCNMaterial, SCNMaterial) {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = asset?.albedo ?? AQColor(red: 0.62, green: 0.66, blue: 0.6, alpha: 1)
        m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
        m.roughness.contents = NSNumber(value: 0.35)
        m.clearCoat.contents = NSNumber(value: 0.35)
        m.metalness.contents = NSNumber(value: 0)
        m.transparency = 0.5
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        m.isDoubleSided = false
        let l = SCNMaterial()
        l.lightingModel = .physicallyBased
        l.diffuse.contents = AQColor(red: 0.7, green: 0.72, blue: 0.66, alpha: 1)
        l.roughness.contents = NSNumber(value: 0.35)
        l.transparency = 0.5
        l.blendMode = .alpha
        l.writesToDepthBuffer = false
        return (m, l)
    }

    func build(asset: CreatureAsset?, shell: SCNMaterial, limbs: SCNMaterial) -> (root: SCNNode, bones: [SCNNode], tris: Int) {
        var m = CreatureMesh()
        bindFrames = []; pivots = []; legHips = []; legBones = []; antBones = []; anlBones = []
        func bone(_ n: String, _ p: SIMD3<Float>, _ d: SIMD3<Float>, _ up: SIMD3<Float> = SIMD3(0, 1, 0)) -> Int {
            let i = m.bone(n, p); bindFrames.append(creatureFrame(d, up)); pivots.append(p); return i
        }
        let body = bone("body", .zero, SIMD3(1, 0, 0))
        let abd = (0..<3).map { bone("abd\($0)", abdPivots[$0], SIMD3(-1, 0, 0)) }
        if let a = asset {
            let map = [body] + abd
            m.addImported(a) { map[min(3, $0)] }
        } else {
            // procedural fallback: a slim glassy body
            var rings = [CreatureMesh.Ring]()
            let prof: [(Float, Float, Float, Float)] = [(3.3, 0.04, 0.04, 0.9), (2.4, 0.35, 0.45, 0.8), (1.2, 0.55, 0.7, 0.75), (0, 0.55, 0.7, 0.7),
                                                        (-1.2, 0.45, 0.6, 0.6), (-2.4, 0.32, 0.42, 0.45), (-3.3, 0.2, 0.25, 0.35), (-4.0, 0.3, 0.06, 0.3)]
            for (x, w, hh, cy) in prof {
                let bi = x > 0 ? body : abd[min(2, Int(-x / 1.25))]
                rings.append(.init(c: SIMD3(x, cy, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: w, ru: hh, color: SIMD4(1, 1, 1, 1), b0: bi, b1: bi))
            }
            m.tube(rings, sides: 12)
        }
        m.toSecond = true
        // legs: five pairs under the carapace, thin, two segments
        for pair in 0..<5 {
            for sg: Float in [-1, 1] {
                let hip = SIMD3<Float>(1.9 - Float(pair) * 0.45, 0.25, sg * 0.3)
                let out = SIMD3<Float>(0, 0, sg)
                let bu = bone("legU\(pair)\(sg)", hip, out), bl = bone("legL\(pair)\(sg)", hip + out * 0.9, SIMD3(0, -1, 0), SIMD3(1, 0, 0))
                legHips.append(hip); legBones.append((bu, bl))
                let r: Float = pair < 2 ? 0.05 : 0.045
                m.limb([hip, hip + out * 0.45, hip + out * 0.9], radii: [SIMD2(r, r), SIMD2(r, r), SIMD2(r * 0.8, r * 0.8)], up: SIMD3(0, 1, 0),
                       color: { _ in SIMD4(1, 1, 1, 1) }, bones: { _ in (bu, bu, 0) }, sides: 4)
                let kn = hip + out * 0.9
                m.limb([kn, kn + SIMD3(0, -0.6, 0), kn + SIMD3(0, -1.2, 0)], radii: [SIMD2(r * 0.8, r * 0.8), SIMD2(r * 0.7, r * 0.7), SIMD2(0.012, 0.012)], up: SIMD3(1, 0, 0),
                       color: { _ in SIMD4(1, 1, 1, 1) }, bones: { _ in (bl, bl, 0) }, sides: 4)
            }
        }
        // antennae: long feelers (3 bones each) and short antennules
        for sg: Float in [-1, 1] {
            var chain = [Int]()
            var p = SIMD3<Float>(2.6, 0.75, sg * 0.18)
            let d = simd_normalize(SIMD3<Float>(1, 0.2, sg * 0.4))
            var path = [SIMD3<Float>](), binds = [(Int, Int, Float)]()
            for j in 0..<3 {
                let bi = bone("ant\(sg)\(j)", p, d)
                chain.append(bi)
                for q in 0..<3 { path.append(p + d * (1.3 * Float(q) / 3)); binds.append((bi, bi, 0)) }
                p += d * 1.3
            }
            path.append(p); binds.append((chain[2], chain[2], 0))
            m.limb(path, radii: path.indices.map { SIMD2(repeating: 0.035 * (1 - Float($0) / Float(path.count)) + 0.008) }, up: SIMD3(0, 1, 0),
                   color: { _ in SIMD4(1, 1, 1, 1) }, bones: { binds[$0] }, sides: 4)
            antBones.append(chain)
            let ap = SIMD3<Float>(2.9, 0.85, sg * 0.1)
            let ad = simd_normalize(SIMD3<Float>(1, 0.5, sg * 0.25))
            let ai = bone("anl\(sg)", ap, ad)
            anlBones.append(ai)
            m.limb([ap, ap + ad * 0.6, ap + ad * 1.1], radii: [SIMD2(0.03, 0.03), SIMD2(0.022, 0.022), SIMD2(0.008, 0.008)], up: SIMD3(0, 1, 0),
                   color: { _ in SIMD4(1, 1, 1, 1) }, bones: { _ in (ai, ai, 0) }, sides: 4)
        }
        let built = m.build(material: shell, second: limbs, name: "shrimp")
        built.node.castsShadow = false
        let root = SCNNode()
        root.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        return (root, built.bones, m.triangleCount)
    }
}
