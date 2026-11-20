import Foundation
import SceneKit
import simd

// A cuttlefish (round 4, `softbody`, key `cuttlefish`): mantle about 10 cm. It hovers in midwater on its fin skirt
// (a wave travelling along both sides of the mantle), eight short arms held together in a cone, two feeding
// tentacles hidden inside that shoot out in a strike, W-shaped pupils kept level, and the skin: a "passing cloud"
// of dark bands scrolling forward over the body, mottle, pale, zebra bands, switching fast. It faces what interests
// it (the album, a fish, a shrimp), raises and flattens the first arms when curious, backs away from the net, and
// hunts a shrimp with the cloud display (stalks to about 8 cm, strikes; the shrimp flicks away).
//
// One rigid mesh (one draw call) whose soft parts move in the vertex shader (`AQCuttleShaders.geometry`), two eye
// nodes. Glide on the CPU in fixed 60 Hz steps.
//
// Overnight (reefheroes, Night Reef): a hero pass. The mesh is about four times denser on the top tier (no facets on
// the mantle's silhouette or the fin at 4K), the fin is a thin skirt with several rows that ripples in two travelling
// waves a side, the skin gains chromatophore stipple, the white mantle spots and the pale fin-base line, papillae in a
// painted normal map, a slow colour drift running along the body, and the startle flash. When the reef shark comes
// close it jets backwards (mantle first, arms toward the shark): the mantle squeezes, the arms bunch into a point and
// the fins wrap, a short burst then a glide, picking the way out with the most open water.

public final class AquariumCuttlefish: AquariumAnimals {
    public let node = SCNNode()
    public private(set) var triangleCount = 0
    public var position: SIMD3<Float> { s.p }
    public var log = ProcessInfo.processInfo.environment["AQ_CUTTLE_LOG"] != nil

    weak var scene: AquariumScene?
    let seed: UInt64
    let h: Float = 1 / 60
    var simTime: Double = 0
    var started = false
    var rng: AquariumRandom
    let body: SCNNode
    let eyes: [SCNNode]
    let material: SCNMaterial
    let eyeMaterial: SCNMaterial
    /// Size relative to the built mesh (a 10.7 cm mantle at 1): about 14 cm, in scale with the 1.3x fish.
    static let size: Float = 1.35
    static let eyeLocal: [SIMD3<Float>] = [SIMD3(0.55, 0.1, -1.92), SIMD3(0.55, 0.1, 1.92)]

    enum Mode: String { case hover, cruise, inspect, hunt, strike, retreat, hide, jet }
    let top: Bool
    struct State {
        var mode: Mode = .hover
        var modeT: Float = 0
        var modeDur: Float = 8
        var p = SIMD3<Float>(0, 25, -20)
        var v = SIMD3<Float>.zero
        var yaw: Float = 0
        var pitch: Float = 0
        var target = SIMD3<Float>(0, 25, -20)
        var face: SIMD3<Float>? = nil
        var finPhase: Float = 0
        var finRate: Float = 1.2
        var breath: Float = 0
        // skin: weights (pale, mottle, zebra, cloud), eased fast
        var skin = SIMD4<Float>(0.2, 0.6, 0, 0)
        var skinT = SIMD4<Float>(0.2, 0.6, 0, 0)
        var cloudPhase: Float = 0
        var raise: Float = 0, raiseT: Float = 0
        var strike: Float = 0
        var patternT: Float = 0
        var lastDisturb: Double = -1
        var prey: Int = -1
        /// Round 5: the scene time the fright clock lets it leave cover after a knock.
        var knockRelease: Double?
        /// Overnight: the jet away from the shark (1 at the push, decaying) and the time of the last one.
        var jet: Float = 0
        var lastJet: Double = -100
    }
    var s = State()

    public init(scene: AquariumScene, seed: UInt64) {
        self.scene = scene
        self.seed = seed
        rng = scene.random.fork("cuttlefish.\(seed)")
        top = RHKit.topTier(scene)
        let g = AquariumCuttlefish.geometry(top: top)
        triangleCount = g.1
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        m.roughness.contents = NSNumber(value: 0.5)
        m.metalness.contents = NSNumber(value: 0)
        m.clearCoat.contents = NSNumber(value: 0.2)
        m.clearCoatRoughness.contents = NSNumber(value: 0.3)
        m.isDoubleSided = true
        let pap: CGImage? = AquariumCuttlefish.papillaeCache[top] ?? AquariumCuttlefish.papillae(top: top)
        AquariumCuttlefish.papillaeCache[top] = pap
        m.normal.contents = pap; RHKit.prep(m.normal)
        m.normal.intensity = 0.7
        scene.medium.apply(to: m, extra: [.geometry: AQCuttleShaders.geometry, .surface: AQCuttleShaders.surface])
        m.setValue(NSValue(scnVector4: SCNVector4(0, 1.2, 0, 0)), forKey: "aq_cfin")
        m.setValue(NSValue(scnVector4: SCNVector4(0.2, 0.6, 0, 0)), forKey: "aq_cskin")
        m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_cmisc")
        g.0.materials = [m]
        material = m
        body = SCNNode(geometry: g.0)
        body.name = "cuttlefish.body"
        let em = SCNMaterial()
        em.lightingModel = .physicallyBased
        em.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        em.roughness.contents = NSNumber(value: 0.2)
        em.metalness.contents = NSNumber(value: 0)
        em.clearCoat.contents = NSNumber(value: 0.8)
        em.clearCoatRoughness.contents = NSNumber(value: 0.08)
        scene.medium.apply(to: em, extra: [.surface: AQCuttleShaders.eyeSurface])
        eyeMaterial = em
        let eg = OctopusModel.eyeGeometry(r: 0.36)
        triangleCount += 2 * eg.1
        var es = [SCNNode]()
        for i in 0..<2 {
            let gg = eg.0.copy() as! SCNGeometry
            gg.materials = [em]
            let n = SCNNode(geometry: gg)
            n.name = "cuttlefish.eye\(i)"
            es.append(n)
        }
        eyes = es
        node.name = "cuttlefish"
        node.addChildNode(body)
        for e in eyes { node.addChildNode(e) }
        scene.registerWarmup(node)
        reset()
        if ProcessInfo.processInfo.environment["AQ_MORAY_DEBUG"] != nil {
            // look development: green = built, red = not (moray left, shark right), at the top of the tank
            let sb = AquariumCast.speciesBuilders
            RHKit.note("cuttlefish: builders moray \(sb["moray"] != nil) shark \(sb["reefshark"] != nil); moray \(AquariumMoray.current != nil) shark \(AquariumReefShark.current != nil)")
            for (i, ok) in [sb["moray"] != nil, AquariumMoray.current != nil, sb["reefshark"] != nil, AquariumReefShark.current != nil].enumerated() {
                let g = SCNSphere(radius: 2)
                let mm = SCNMaterial(); mm.lightingModel = .constant; mm.diffuse.contents = ok ? AQColor.green : AQColor.red; g.materials = [mm]
                let k = SCNNode(geometry: g); k.simdPosition = SIMD3(-30 + Float(i) * 20, 62, -5)
                node.addChildNode(k)
            }
        }
    }

    func reset() {
        s = State()
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("cuttlefish.run.\(seed)")
        s.p = SIMD3(rng.range(-30, 30), rng.range(20, 32), rng.range(-30, -16))
        s.target = s.p
        s.yaw = rng.range(-1, 1)
        simTime = 0
        started = true
    }

    func sdf(_ p: SIMD3<Float>) -> Float { scene?.hardscape?.distance(to: p) ?? 99 }

    public func update(context: AquariumContext) {
        if context.time + 1e-9 < simTime || !started { reset() }
        var steps = 0
        while simTime + Double(h) <= context.time + 1e-9 {
            simTime += Double(h)
            step(context, brain: steps % 3 == 0)
            steps += 1
            if steps > 60 * 600 { break }
        }
        apply()
        publish()
    }

    func say(_ m: String) { if log { print(String(format: "cuttlefish t=%6.2f %@", simTime, m)) } }
    func setMode(_ m: Mode, _ d: Float) { if m != s.mode { say("\(s.mode.rawValue) -> \(m.rawValue)") }; s.mode = m; s.modeT = 0; s.modeDur = d }

    var forward: SIMD3<Float> { SIMD3(cos(s.yaw) * cos(s.pitch), sin(s.pitch), -sin(s.yaw) * cos(s.pitch)) }

    func shrimpPositions() -> [SIMD3<Float>] {
        for a in scene?.animals ?? [] { if let sh = a as? AquariumShrimp { return sh.positions } }
        return []
    }

    func step(_ ctx: AquariumContext, brain: Bool) {
        let t = ctx.tank
        s.modeT += h
        s.breath += h * 2.2
        s.patternT -= h
        // startles and the net: back away, blanch, then a burst of zebra
        for d in ctx.disturbances where d.time > s.lastDisturb && d.time <= simTime {
            s.lastDisturb = d.time
            if d.glassTap != nil, let sc = scene {
                // round 5: a knock sends it to real cover at once: skin flash, jet to a hidden spot, hold, then back out
                let id = Int(truncatingIfNeeded: seed)
                s.knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (simTime + 7)
                if let sp = sc.hideSpot(from: s.p, aboveSand: 8...30, reach: 150, claim: id) { s.target = sp.position }
                else { s.target = SIMD3(s.p.x > 0 ? -t.width / 2 + 14 : t.width / 2 - 14, 12, -t.depth + 12) }   // no cover: the far back corner, low
                s.face = nil
                setMode(.hide, 100)
                s.skinT = SIMD4(0.95, 0, 0.7, 0)       // the blanch and zebra flash
                s.patternT = 1.2
                continue
            }
            let d = d.felt(at: s.p)   // tap the glass (AquariumTapGlass.swift)
            let f = d.strength * max(0, 1 - simd_length(d.position - s.p) / 80)
            if f > 0.25 { s.face = d.position; s.target = s.p + simd_normalize(s.p - d.position + SIMD3(0, 0.01, 0)) * 25; setMode(.retreat, 5); s.skinT = SIMD4(0.9, 0, 0, 0) }
        }
        // the shark: a jet backwards, away from it, when it comes close (once every few seconds at most)
        if let sh = AquariumReefShark.current, s.mode != .hide, s.mode != .jet, simTime - s.lastJet > 4 {
            let d = sh.distanceToBody(s.p)
            let toMe = s.p - sh.position
            let closing = simd_dot(sh.velocity, simd_normalize(toMe + SIMD3(0, 1e-3, 0)))
            if d < 18 || (d < 30 && closing > 6) { jetAway(from: sh.position, sharkVelocity: sh.velocity, tank: t) }
        }
        s.jet = max(0, s.jet - h * 0.9)
        if let n = scene?.net, simd_length(n.hoopCenter - s.p) < 45, s.mode != .retreat, s.mode != .hide, s.mode != .jet {
            s.face = n.hoopCenter
            var away = s.p - n.hoopCenter; away.y *= 0.3
            s.target = s.p + simd_normalize(away + SIMD3(0, 0, 0.01)) * 30
            setMode(.retreat, 4); s.skinT = SIMD4(0.3, 0, 1, 0)
        }
        if brain { think(ctx) }
        // steering: toward the target point, facing `face` if set (it can swim backwards on its fins)
        var to = s.target - s.p
        to.x = max(-40, min(40, to.x))
        let dist = simd_length(to)
        let maxV: Float = s.mode == .jet ? 6 + 34 * s.jet : (s.mode == .hide ? 26 : s.mode == .retreat ? 9 : (s.mode == .hunt ? 2 : 4))
        let want = dist > 0.5 ? to / dist * min(maxV, dist * (s.mode == .jet ? 3 : 0.6)) : .zero
        s.v += (want - s.v) * min(1, h * (s.mode == .hide ? 3.5 : (s.mode == .jet ? 2 + 6 * s.jet : 0.9)))
        // keep off stone and the glass
        if sdf(s.p) < 8 { let e: Float = 0.5
            let g = SIMD3<Float>(sdf(s.p + SIMD3(e, 0, 0)) - sdf(s.p - SIMD3(e, 0, 0)), sdf(s.p + SIMD3(0, e, 0)) - sdf(s.p - SIMD3(0, e, 0)), sdf(s.p + SIMD3(0, 0, e)) - sdf(s.p - SIMD3(0, 0, e)))
            if simd_length(g) > 1e-4 { s.v += simd_normalize(g) * (8 - sdf(s.p)) * h * 3 } }
        s.p += s.v * h
        s.p.x = max(-t.width / 2 + 10, min(t.width / 2 - 10, s.p.x))
        s.p.z = max(-t.depth + 9, min(-7, s.p.z))
        let floorY = (scene?.sandHeight(x: s.p.x, z: s.p.z) ?? 2) + 8
        s.p.y = max(floorY, min(t.waterline - 8, s.p.y))
        // facing: the thing it looks at, else the way it goes, else as it was
        var look: SIMD3<Float>? = s.face.map { $0 - s.p }
        if look == nil, simd_length(s.v) > 1 { look = s.v }
        if let l = look {
            let wy = atan2(-l.z, l.x)
            var d = wy - s.yaw
            while d > .pi { d -= 2 * .pi }
            while d < -.pi { d += 2 * .pi }
            s.yaw += max(-0.8 * h, min(0.8 * h, d * h * 1.5))
            let wp = max(-0.35, min(0.35, atan2(l.y, simd_length(SIMD2(l.x, l.z)))))
            s.pitch += (wp - s.pitch) * min(1, h)
        }
        // fins: faster when moving, faster still going backwards
        let speed = simd_length(s.v)
        let back = simd_dot(s.v, forward) < -0.3 ? 1.4 : 1
        s.finRate += ((1.3 + speed * 0.5) * Float(back) - s.finRate) * min(1, h * 2)
        s.finPhase += s.finRate * h
        // skin: occasional quick changes of pattern
        if s.patternT <= 0 {
            var r = rng
            s.patternT = r.range(4, 11)
            switch s.mode {
            case .hunt, .strike: s.skinT = SIMD4(0.1, 0.2, 0, 1)
            case .retreat, .jet: break
            case .hide: s.skinT = SIMD4(0.1, 0.9, 0, 0)    // dark mottle once it is in cover
            case .inspect: s.skinT = r.unit() < 0.5 ? SIMD4(0.5, 0.3, 0, 0.3) : SIMD4(0.1, 0.4, 0.8, 0)
            default:
                let k = r.unit()
                s.skinT = k < 0.45 ? SIMD4(0.15, 0.85, 0, 0) : (k < 0.7 ? SIMD4(0.75, 0.2, 0, 0) : (k < 0.88 ? SIMD4(0.1, 0.3, 0.9, 0) : SIMD4(0.2, 0.4, 0, 0.7)))
            }
            rng = r
        }
        s.skin += (s.skinT - s.skin) * min(1, h * 4)       // chromatophores: fast
        s.cloudPhase += h * (0.9 + 0.6 * s.skin.w)
        s.raise += (s.raiseT - s.raise) * min(1, h * 2)
        if s.mode == .strike {
            // the tentacles shoot out in a tenth of a second and come back in half a second
            let k = s.modeT
            s.strike = k < 0.12 ? k / 0.12 : max(0, 1 - (k - 0.12) / 0.5)
        } else { s.strike = 0 }
    }

    func think(_ ctx: AquariumContext) {
        let t = ctx.tank
        switch s.mode {
        case .hover, .cruise:
            s.raiseT = 0; s.face = nil
            if s.modeT > s.modeDur {
                var r = rng
                let roll = r.unit()
                let shrimp = shrimpPositions()
                if roll < 0.25, !shrimp.isEmpty {
                    s.prey = Int(r.range(0, Float(shrimp.count) - 0.01)); setMode(.hunt, 25); s.skinT = SIMD4(0.1, 0.2, 0, 1); s.patternT = 25
                } else if roll < 0.55, let o = scene?.sleeveObstacles.first(where: { !$0.falling }) {
                    s.face = o.center
                    s.target = o.center + simd_normalize(SIMD3(-o.center.x * 0.2, 2, 18)) * 20
                    setMode(.inspect, r.range(8, 14))
                } else if roll < 0.85 {
                    s.target = SIMD3(r.range(-t.width / 2 + 18, t.width / 2 - 18), r.range(16, t.waterline - 18), r.range(-t.depth + 14, -12))
                    setMode(.cruise, r.range(8, 14))
                } else { setMode(.hover, r.range(5, 10)) }
                rng = r
            }
        case .inspect:
            // curious: the first arms rise and flatten, it holds station facing the thing
            s.raiseT = 0.5 + 0.5 * sin(Float(simTime) * 0.7)
            if s.modeT > s.modeDur { setMode(.hover, rng.range(4, 8)) }
        case .hunt:
            let sh = shrimpPositions()
            guard s.prey >= 0, s.prey < sh.count else { setMode(.hover, 5); return }
            let q = sh[s.prey]
            s.face = q
            let d = q - s.p
            let dist = simd_length(d)
            s.target = q - simd_normalize(d) * 8 + SIMD3(0, 2, 0)
            s.raiseT = 0.3
            if dist < 10.5 && s.modeT > 6 { setMode(.strike, 0.9); scene?.disturb(AquariumDisturbance(position: q, strength: 0.35, time: simTime + 0.1)) }
            if s.modeT > s.modeDur { setMode(.hover, 6) }
        case .strike:
            if s.modeT > s.modeDur { setMode(.hover, rng.range(6, 10)); s.patternT = 0 }
        case .hide:
            // hold in cover until the fright clock lets it out, then the usual hover
            if simTime >= (s.knockRelease ?? 0) { s.knockRelease = nil; s.face = nil; setMode(.hover, rng.range(4, 8)); s.patternT = 0 }
        case .retreat:
            if s.modeT > s.modeDur { s.face = nil; setMode(.hover, rng.range(4, 8)); s.patternT = 0 }
        case .jet:
            if let sh = AquariumReefShark.current { s.face = sh.position }
            if s.modeT > s.modeDur { s.face = nil; setMode(.hover, rng.range(5, 9)); s.patternT = 0 }
        }
    }

    /// A jet backwards away from the shark: the way out with the most open water of a few (straight away, away and up,
    /// away to either side), facing the shark (so it moves mantle first), a flash of pale and zebra.
    func jetAway(from q: SIMD3<Float>, sharkVelocity: SIMD3<Float>, tank t: AquariumTankSpec) {
        var away = s.p - q
        away += simd_normalize(simd_cross(sharkVelocity + SIMD3(0, 0, 1e-3), SIMD3(0, 1, 0))) * (simd_dot(away, simd_cross(sharkVelocity, SIMD3(0, 1, 0))) >= 0 ? 6 : -6)
        if simd_length(away) < 1e-3 { away = SIMD3(0, 0, 1) }
        let a0 = simd_normalize(away)
        var best = s.p, bestRun: Float = -1
        let side = simd_normalize(simd_cross(a0, SIMD3(0, 1, 0)) + SIMD3(1e-4, 0, 0))
        for dir in [a0, simd_normalize(a0 + SIMD3(0, 0.6, 0)), simd_normalize(a0 + side * 0.8), simd_normalize(a0 - side * 0.8), simd_normalize(a0 - SIMD3(0, 0.4, 0))] {
            var run: Float = 0
            while run < 30 {
                let p = s.p + dir * (run + 2)
                let floorY = (scene?.sandHeight(x: p.x, z: p.z) ?? 2) + 8
                if sdf(p) < 7 || p.y < floorY || p.y > t.waterline - 8 || abs(p.x) > t.width / 2 - 10 || p.z > -7 || p.z < -t.depth + 9 { break }
                run += 2
            }
            if run > bestRun { bestRun = run; best = s.p + dir * max(4, run) }
        }
        s.target = best
        s.face = q
        s.jet = 1
        s.lastJet = simTime
        setMode(.jet, 2.6)
        s.skinT = SIMD4(0.95, 0, 0.75, 0)     // the startle: blanch with a zebra flash
        s.patternT = 1.6
        s.raiseT = 0
    }

    func apply() {
        let q = simd_quatf(angle: s.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: s.pitch, axis: SIMD3(0, 0, 1))
        body.simdPosition = s.p
        body.simdOrientation = q
        body.simdScale = SIMD3(repeating: AquariumCuttlefish.size)
        material.setValue(NSValue(scnVector4: SCNVector4(s.finPhase, s.finRate, s.strike, s.raise)), forKey: "aq_cfin")
        material.setValue(NSValue(scnVector4: SCNVector4(s.skin.x, s.skin.y, s.skin.z, s.skin.w)), forKey: "aq_cskin")
        let squeeze = s.jet > 0.75 ? (1 - s.jet) / 0.25 : s.jet / 0.75
        material.setValue(NSValue(scnVector4: SCNVector4(s.cloudPhase, sin(s.breath), squeeze, Float(simTime.truncatingRemainder(dividingBy: 1000)))), forKey: "aq_cmisc")
        eyeMaterial.setValue(NSValue(scnVector4: SCNVector4(s.skin.x, s.skin.y, s.skin.z, s.skin.w)), forKey: "aq_cskin")
        // eyes: on the head's sides, looking out; the W pupil kept level
        for (i, e) in eyes.enumerated() {
            let p = s.p + q.act(AquariumCuttlefish.eyeLocal[i] * AquariumCuttlefish.size)
            var out = q.act(SIMD3(0.2, 0, i == 0 ? -1 : 1))
            out = simd_normalize(out)
            var y = SIMD3<Float>(0, 1, 0) - out * out.y
            y = simd_length(y) < 1e-3 ? SIMD3(1, 0, 0) : simd_normalize(y)
            let x = simd_cross(y, out)
            let k = AquariumCuttlefish.size
            e.simdTransform = simd_float4x4(columns: (SIMD4(x * k, 0), SIMD4(y * k, 0), SIMD4(out * k, 0), SIMD4(p, 1)))
        }
    }

    func publish() {
        guard let sc = scene else { return }
        sc.animalObstacles.append(AquariumMovingObstacle(center: s.p - forward * 2, orientation: simd_quatf(angle: s.yaw, axis: SIMD3(0, 1, 0)),
                                                         half: SIMD3(8, 3, 5), velocity: s.v, falling: false, animal: true))
        sc.plantPushers.append(AquariumPlantPusher(position: s.p, radius: 8, velocity: s.v))
    }

    // MARK: - Geometry

    /// Local frame: forward +x (the arms), up +y. texcoord0 = (along, part * 10 + around): part 0 mantle and head
    /// (along 0 tail ... 1 the head's front), 1 fin (around 0 at the body, 1 at the edge; z gives the side),
    /// 3 arms (around + arm index), 4 feeding tentacles.
    static func geometry(top: Bool = true) -> (SCNGeometry, Int) {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ u: SIMD2<Float>) { pos.append(p); nrm.append(simd_normalize(n + SIMD3(0, 1e-6, 0))); uv.append(u) }
        let x0: Float = -8.5, x1: Float = 2.2
        // mantle and head: a flattened egg, the head a little narrower with a neck crease
        // a broad, flattened oval mantle (widest a little behind the middle), a short neck, the head nearly as wide
        func half(_ x: Float) -> SIMD2<Float> {
            let f = (x - x0) / (x1 - x0)
            var w: Float
            if f < 0.78 { let g = (f - 0.42) / 0.42; w = 3.2 * sqrt(max(0, 1 - g * g)) }
            else { w = 2.25 * (1 - 0.35 * aqSmoothstep(0.88, 1, f)) * (1 - 0.12 * exp(-pow((f - 0.8) / 0.03, 2))) }
            w = max(0.15, w)
            let hgt = f < 0.78 ? w * 0.5 : w * 0.62          // a flattened mantle (about half as tall as wide), rounder head
            return SIMD2(w, max(0.12, hgt))
        }
        let nr = top ? 84 : 44, ns = top ? 44 : 28
        for i in 0...nr {
            let f = Float(i) / Float(nr)
            let x = x0 + (x1 - x0) * f
            let hw = half(x)
            for k in 0...ns {
                let a = Float(k) / Float(ns) * 2 * .pi
                let flat: Float = sin(a) < 0 ? 0.75 : 1
                add(SIMD3(x, sin(a) * hw.y * flat, cos(a) * hw.x), SIMD3(0, sin(a) / hw.y, cos(a) / hw.x), SIMD2(f, Float(k) / Float(ns) * 0.999))
            }
        }
        let rs = UInt32(ns + 1)
        for i in 0..<UInt32(nr) { for k in 0..<UInt32(ns) { let a = i * rs + k, b = a + 1, c = a + rs, d = c + 1; idx += [a, b, c, b, d, c] } }
        // fin skirt along both sides of the mantle (tail to just behind the head)
        for sg: Float in [-1, 1] {
            let base = UInt32(pos.count)
            let nf = top ? 110 : 60
            let nj = top ? 5 : 3
            for i in 0...nf {
                let f = Float(i) / Float(nf)
                let x = x0 + 0.02 + (x1 - x0) * 0.76 * f
                let hw = half(x)
                let fw: Float = 0.95 * pow(sin(min(1, f * 0.98 + 0.02) * .pi), 0.4) + 0.12
                for j in 0...nj {
                    let u = Float(j) / Float(nj)
                    // round the tail the skirt turns back along the body axis, so the two sides meet
                    let tailK = 1 - aqSmoothstep(0, 0.08, f)
                    add(SIMD3(x - fw * u * tailK, -0.05, sg * (hw.x * 0.97 + fw * u * (1 - tailK * 0.7))), SIMD3(0, 1, 0), SIMD2(f, 10 + u * 0.999))
                }
            }
            let rr = UInt32(nj + 1)
            for i in 0..<UInt32(nf) { for j in 0..<UInt32(nj) { let a = base + i * rr + j, b = a + 1, c = a + rr, d = c + 1; idx += [a, c, b, b, c, d] } }
        }
        // arms: eight short tapering tubes in a cone ahead of the head
        func tube(_ p0: SIMD3<Float>, _ dir: SIMD3<Float>, len: Float, r0: Float, r1: Float, part: Float, tag: Float) {
            let base = UInt32(pos.count)
            let n = top ? 16 : 10, sides = top ? 12 : 8
            let d = simd_normalize(dir)
            var sd = simd_cross(d, SIMD3(0, 1, 0)); if simd_length(sd) < 1e-3 { sd = SIMD3(0, 0, 1) }; sd = simd_normalize(sd)
            let up = simd_cross(sd, d)
            for j in 0...n {
                let f = Float(j) / Float(n)
                let r = r0 + (r1 - r0) * f
                for k in 0...sides {
                    let a = Float(k) / Float(sides) * 2 * .pi
                    let nn = sd * cos(a) + up * sin(a)
                    add(p0 + d * len * f + nn * r, nn, SIMD2(f, part * 10 + tag + Float(k) / Float(sides) * 0.9))
                }
            }
            let r2 = UInt32(sides + 1)
            for j in 0..<UInt32(n) { for k in 0..<UInt32(sides) { let a = base + j * r2 + k, b = a + 1, c = a + r2, dd = c + 1; idx += [a, b, c, b, dd, c] } }
        }
        for k in 0..<8 {
            let th = (Float(k) + 0.5) / 8 * 2 * .pi
            let ring = SIMD3<Float>(0, sin(th) * 0.55 - 0.15, cos(th) * 0.7)
            let base = SIMD3<Float>(x1 - 0.35, 0, 0) + ring
            // all eight taper into a point ahead of the head, drooping a little
            let tip = SIMD3<Float>(x1 + 3.0 - 0.3 * abs(cos(th)), -0.85 + sin(th) * 0.08, cos(th) * 0.06)
            tube(base, tip - base, len: simd_length(tip - base), r0: 0.46, r1: 0.03, part: 3, tag: Float(k))
        }
        for sg: Float in [-1, 1] { tube(SIMD3(x1 - 0.4, -0.3, sg * 0.2), SIMD3(1, -0.2, 0), len: 2.6, r0: 0.09, r1: 0.06, part: 4, tag: 0) }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos.map { SCNVector3($0) }), SCNGeometrySource(normals: nrm.map { SCNVector3($0) }),
                                      SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        return (g, idx.count / 3)
    }
}

enum AQCuttleShaders {
    /// aq_cfin = (fin phase, fin rate, strike 0..1, raise 0..1); aq_cmisc.y = breath.
    static let geometry = """
    #pragma arguments
    float4 aq_cfin;
    float4 aq_cmisc;

    #pragma body
    float2 cuUV = _geometry.texcoords[0];
    float cuPart = floor(cuUV.y / 10.0 + 0.001);
    float cuA = cuUV.y - cuPart * 10.0;
    float cuF = cuUV.x;
    float3 cuP = _geometry.position.xyz;
    float cuSq = aq_cmisc.z;
    if (cuPart < 0.5) {
        // breathing: the mantle swells a little
        cuP.yz *= 1.0 + 0.02 * aq_cmisc.y * smoothstep(0.75, 0.3, cuF);
        // the jet: the mantle squeezes (most round the middle)
        cuP.yz *= 1.0 - 0.14 * cuSq * smoothstep(0.0, 0.35, cuF) * smoothstep(0.95, 0.6, cuF);
    } else if (cuPart < 1.5) {
        // the fin: two travelling waves a side from head to tail (a faster ripple on top), the outer edge moving most
        // and the skirt curving (amplitude grows with the square of the distance from the body)
        float cuSide = cuP.z > 0.0 ? 1.0 : -1.0;
        float cuPh = 6.2832 * (cuF * 2.4 + aq_cfin.x * 1.0) + (cuSide > 0.0 ? 0.0 : 1.3);
        float cuW = sin(cuPh) + 0.22 * sin(2.0 * cuPh + 0.7);
        float cuEnv = 0.45 + 0.55 * sin(min(1.0, cuF) * 3.1416);
        cuP.y += 0.36 * (1.0 - cuSq) * cuW * cuA * (0.35 + 0.65 * cuA) * cuEnv;
        cuP.z -= cuSide * 0.07 * abs(cuW) * cuA;
        // in the jet the fins wrap down round the mantle
        cuP.y -= cuSq * 0.5 * cuA;
        cuP.z -= cuSide * cuSq * 0.3 * cuA;
    } else if (cuPart < 3.5) {
        float cuK = floor(cuA);
        float cuTh = (cuK + 0.5) / 8.0 * 6.2832;
        // a slow sway; the first pairs (dorsal) rise and flatten when curious
        cuP.y += 0.12 * sin(aq_cfin.x * 0.8 + cuK * 1.7) * cuF * cuF;
        cuP.z += 0.10 * cos(aq_cfin.x * 0.6 + cuK * 2.3) * cuF * cuF;
        float cuDors = smoothstep(0.2, 0.9, sin(cuTh));
        cuP.y += aq_cfin.w * cuDors * cuF * cuF * 2.2;
        cuP.x -= aq_cfin.w * cuDors * cuF * cuF * 0.6;
        cuP.z *= 1.0 + aq_cfin.w * cuDors * cuF * 0.6;
        // in the jet the arms bunch into a tight point
        cuP.yz *= 1.0 - 0.4 * cuSq * cuF;
    } else {
        // feeding tentacles: hidden inside the arms, shot out in a strike
        cuP.x += aq_cfin.z * cuF * 9.0 + aq_cfin.z * 2.0;
        cuP.z *= 1.0 - aq_cfin.z * 0.5;
    }
    _geometry.position.xyz = cuP;
    """

    /// aq_cskin = weights (pale, mottle, zebra, passing cloud); aq_cmisc.x = cloud phase.
    static let surface = """
    float cu_h21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    float cu_vn(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(cu_h21(i), cu_h21(i + float2(1.0, 0.0)), f.x), mix(cu_h21(i + float2(0.0, 1.0)), cu_h21(i + float2(1.0, 1.0)), f.x), f.y);
    }

    #pragma arguments
    float4 aq_cskin;
    float4 aq_cmisc;

    #pragma body
    float2 cuUV = _surface.diffuseTexcoord;
    float cuPart = floor(cuUV.y / 10.0 + 0.001);
    float cuA = cuUV.y - cuPart * 10.0;
    float cuF = cuUV.x;
    float cuTop = cuPart < 0.5 ? smoothstep(0.0, 0.25, sin(cuA * 6.2832)) : 0.5;   // 1 on the back
    float3 cuBase = mix(float3(0.58, 0.47, 0.36), float3(0.13, 0.075, 0.04), cuTop);
    float3 cuPaleC = float3(0.82, 0.76, 0.66);
    float2 cuP = float2(cuF * 18.0, cuA * 14.0);
    float cuMot = smoothstep(0.45, 0.75, cu_vn(cuP * 1.3)) * 0.7 + smoothstep(0.75, 0.9, cu_vn(cuP * 3.7 + 9.0)) * 0.5;
    float3 cuC = cuBase;
    // mottle: dark blotches and pale spots
    cuC = mix(cuC, cuC * 0.22, cuMot * aq_cskin.y * cuTop);
    cuC = mix(cuC, cuPaleC, smoothstep(0.72, 0.9, cu_vn(cuP * 2.1 + 3.0)) * aq_cskin.y * 0.85);
    // zebra: dark bands across the back
    // fine zebra: many thin dark bands across the back, wavy, breaking up toward the fin
    float cuZ = smoothstep(0.3, 0.7, sin(cuF * 150.0 + sin(cuA * 25.0) * 1.2 + cu_vn(cuP * 0.6) * 4.0));
    cuC = mix(cuC, float3(0.04, 0.03, 0.03), cuZ * aq_cskin.z * (0.3 + 0.7 * cuTop));
    cuC = mix(cuC, cuPaleC * 1.05, (1.0 - cuZ) * aq_cskin.z * 0.6 * cuTop);
    // the passing cloud: dark bands scrolling forward over the mantle, tail to head
    float cuCl = smoothstep(0.35, 0.9, sin(cuF * 22.0 - aq_cmisc.x * 9.0 + sin(cuA * 12.0) * 0.6));
    cuC = mix(cuC, cuC * 0.12, cuCl * aq_cskin.w * (cuPart < 0.5 ? 1.0 : 0.6));
    // chromatophores: a fine stipple of dark dots, opened in the mottle, closed when pale
    float cuDot = smoothstep(0.62, 0.86, cu_vn(cuP * 9.0 + 41.0)) * (0.35 + 0.65 * aq_cskin.y) * (1.0 - aq_cskin.x);
    cuC *= 1.0 - 0.38 * cuDot * (0.4 + 0.6 * cuTop);
    // the colour drifts in slow waves along the body (brown to a redder brown and back)
    float cuDrift = 0.5 + 0.5 * sin(cuF * 5.0 - aq_cmisc.w * 0.35 + cuA * 2.0);
    cuC = mix(cuC, cuC * float3(1.25, 0.82, 0.7), cuDrift * 0.35 * (1.0 - aq_cskin.x));
    // the white spots on the mantle (leucophores), clear in the mottle, gone in the zebra
    if (cuPart < 0.5) {
        float cuWs = smoothstep(0.74, 0.86, cu_vn(cuP * 1.6 + 17.0)) * cuTop * (1.0 - aq_cskin.z) * smoothstep(0.1, 0.25, cuF);
        cuC = mix(cuC, float3(0.92, 0.9, 0.84), cuWs * (0.55 + 0.4 * aq_cskin.y));
    }
    // pale
    cuC = mix(cuC, cuPaleC, aq_cskin.x * 0.65);
    // the fin's edge is pale and fine, iridescent toward the base
    if (cuPart > 0.5 && cuPart < 1.5) {
        // the fin: thin and pale toward the edge, a row of dark spots along the base, a fine bright line near the margin
        cuC = mix(cuBase * 0.9, float3(0.72, 0.69, 0.62), smoothstep(0.35, 1.0, cuA) * 0.6);
        cuC *= 1.0 - 0.5 * smoothstep(0.6, 0.8, cu_vn(float2(cuF * 38.0, 3.0))) * smoothstep(0.45, 0.1, cuA);
        cuC = mix(cuC, float3(0.9, 0.88, 0.82), smoothstep(0.06, 0.0, abs(cuA - 0.86)) * 0.45);
        cuC = mix(cuC, cuPaleC, aq_cskin.x * 0.5);
    }
    // the pale line along the base of the fin (the mantle's margin)
    if (cuPart < 0.5) {
        float cuM = smoothstep(0.08, 0.0, abs(sin(cuA * 6.2832)));
        cuC = mix(cuC, float3(0.9, 0.88, 0.82), cuM * 0.6);
        // a faint iridescent sheen on the back
        float3 cuV = normalize(_surface.view);
        float cuNV = abs(dot(normalize(_surface.normal), cuV));
        cuC += float3(0.05, 0.10, 0.14) * pow(max(0.0, 1.0 - cuNV), 3.0) * cuTop;
    }
    if (cuPart > 2.5) { cuC = mix(cuC, cuPaleC * 0.8, 0.2); }
    _surface.diffuse.rgb = cuC;
    """

    /// The eye: a silvery-green iris, the W-shaped pupil.
    static let eyeSurface = """
    #pragma arguments
    float4 aq_cskin;

    #pragma body
    float2 cuE = _surface.diffuseTexcoord;
    float cuFront = _surface.diffuse.r;
    float cuR = length(cuE);
    float3 cuSkin = mix(float3(0.20, 0.13, 0.08), float3(0.62, 0.56, 0.48), aq_cskin.x);
    float cuIris = smoothstep(0.95, 0.86, cuR) * cuFront;
    float3 cuC = mix(cuSkin, float3(0.40, 0.33, 0.16) * (0.6 + 0.5 * cuE.y), cuIris);
    // the W: a band following |sin| across the eye, highest at the ends and the middle
    float cuWy = -0.08 + 0.22 * abs(sin(cuE.x * 4.4));
    float cuPup = smoothstep(0.15, 0.09, abs(cuE.y - cuWy + 0.12)) * step(abs(cuE.x), 0.72) * cuFront;
    cuPup = max(cuPup, smoothstep(0.12, 0.05, abs(cuE.y + 0.12)) * step(abs(cuE.x), 0.5) * cuFront);
    cuC = mix(cuC, float3(0.01), cuPup);
    // the heavy upper lid (skin over the top third of the eye) and a lower lid
    float cuLid = smoothstep(0.30, 0.38, cuE.y + 0.04 * cuE.x * cuE.x) + smoothstep(-0.62, -0.7, cuE.y);
    cuC = mix(cuC, cuSkin * 0.85, clamp(cuLid, 0.0, 1.0) * cuFront);
    cuIris *= 1.0 - clamp(cuLid, 0.0, 1.0);
    _surface.diffuse.rgb = cuC;
    _surface.roughness = mix(0.6, 0.15, cuIris);
    """
}

extension AquariumCuttlefish {
    /// The skin's relief: papillae (small raised points, a few larger) and fine creases, as a normal map in the mesh's uv
    /// (along, around). 1024 x 512 on the top tier, 512 x 256 below.
    static var papillaeCache: [Bool: CGImage?] = [:]
    static func papillae(top: Bool) -> CGImage? {
        let W = top ? 1024 : 512, H = top ? 512 : 256
        var hgt = [Float](repeating: 0, count: W * H)
        var rng = AquariumRandom(seed: 0xC0771E)
        var bumps = [(Float, Float, Float, Float)]()
        for _ in 0..<(top ? 2600 : 1300) { bumps.append((rng.unit(), rng.unit(), rng.range(1.2, 2.6) / Float(W) * 512, rng.range(0.4, 1))) }
        for _ in 0..<60 { bumps.append((rng.unit(), rng.unit(), rng.range(4, 6) / Float(W) * 512, rng.range(1.2, 1.8))) }
        for b in bumps {
            let cx = b.0 * Float(W), cy = b.1 * Float(H)
            let r = b.2 * Float(W) / 512
            let x0 = Int(cx - r * 2), x1 = Int(cx + r * 2), y0 = Int(cy - r * 2), y1 = Int(cy + r * 2)
            for y in y0...y1 { for x in x0...x1 {
                let dx = Float(x) - cx, dy = Float(y) - cy
                let d2 = (dx * dx + dy * dy) / (r * r)
                if d2 > 4 { continue }
                let xi = (x % W + W) % W, yi = (y % H + H) % H
                hgt[yi * W + xi] += b.3 * exp(-d2 * 1.4)
            } }
        }
        for y in 0..<H { for x in 0..<W {
            hgt[y * W + x] += 0.25 * (AQNoise.fbm(Float(x) * 0.05, Float(y) * 0.05, octaves: 3, seed: 5) - 0.5)
        } }
        return RHKit.normalMap(W, H, hgt, strength: 1.2)
    }
}
