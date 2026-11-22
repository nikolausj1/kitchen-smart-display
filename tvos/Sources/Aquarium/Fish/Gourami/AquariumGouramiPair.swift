import Foundation
import SceneKit
import simd

// A pair of pearl gouramis (round 3): slow, graceful fish of the upper water and the plants.
//
// - They drift between the tops of the plants and the open water under the surface in slow glides, hover sculling
//   with the pectorals, the long ventral feelers swinging and reaching ahead.
// - They touch things with the feelers: a leaf, the wood, each other (the fish slows in front of it, the feelers
//   swing forward onto it, it hovers there a moment, then turns away).
// - Labyrinth fish breathe air: now and then one rises to the surface, nose up, takes a gulp (the mouth opens at the
//   meniscus, a small ring on the water), and dives back down with a few tail beats.
// - A sleeve drop: they dart into the plants away from it, hide, and come back slowly, the last of the midwater fish.
// - They keep out of the angelfish's and the puffer's screen discs (FishSociety.screenPush): smaller fish give way.
//
// The body is the generated mesh through FishTemplate (the scull gait, FishScull.swift). Deterministic: fixed
// 1/120 s steps from t = 0, forks of the scene's generator.

public final class AquariumGouramiPair: AquariumAnimals {
    /// Look development (silverdollar): pin gourami i at lineup[i] (true cm), side on, facing right.
    public var lineup: [SIMD3<Float>]?
    public let node = SCNNode()
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    public var society: FishSociety?
    public var positions: [SIMD3<Float>] { fish.filter { !$0.visit.isAway }.map { $0.motor.pos } }
    public private(set) var centroid = SIMD3<Float>(0, 60, -30)

    enum Act: Int { case hover, glide, touch, gulp, flee, hide, creep }

    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let masks: [FishUniformMask]
        var flow = SIMD3<Float>.zero
        var act: Act = .hover
        var actLeft: Float = 3
        var actTime: Float = 0
        var target = SIMD3<Float>(0, 60, -30)
        var touchPoint: SIMD3<Float>?
        var faceYaw: Float?
        var gulpWait: Float = 60
        var gulpStage = 0
        var fear: Float = 0
        var home = SIMD3<Float>.zero
        var cover = SIMD3<Float>.zero
        var pendingFlee: (time: Double, cover: SIMD3<Float>, strength: Float)?
        /// Round 5 (tap the glass, AquariumHide.swift): a knock on its way to it, and the hold in cover by the fright clock.
        var pendingTap: (time: Double, cover: FishCover)?
        var hideInMurk = false
        var hideMurk: Float = 0
        var tapHide = false
        var bolt: FishBolt?
        var feelerSeed: UInt32 = 0
        var intent = FishIntent()
        /// Round 4: its visit (AquariumPopulation) and its shade in the murk.
        var visit = FishVisit()
        var shade: FishShade? = nil
    }

    private let templates: [FishTemplate]
    /// Fish fix: half height in body lengths, kept under the waterline when not gulping.
    private var halfBL: Float = 0.4
    private let tank: AquariumTankSpec
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private let count: Int
    private let label: String
    private var fish: [Fish] = []
    private var netWatch = FishNetWatch()
    private var nipSeen: Double = -1
    /// Round 4: sparring (now and then the two square up, face to face, and make short rushes at each other).
    private var sparWait: Float = 90
    private var sparLeft: Float = 0
    /// Round 4 integration: a gourami in the net (claimed on the visits the puffer does not take).
    private var netCatch: FishNetCatch?
    private var netDone = false
    private var netAir: Float = 0
    private var published = false
    private var simTime: Double = 0
    private var stepIndex = 0
    private var seen = Set<String>()
    private var external: [AquariumDisturbance] = []
    private var sandHeight: ((Float, Float) -> Float)?
    private var flowField: AquariumFlowField?
    private let field: FishObstacleField
    private weak var scene: AquariumScene?
    private var cover: [(position: SIMD3<Float>, radius: Float)] = []
    private var leaves: [SIMD3<Float>] = []
    private var woodPoints: [SIMD3<Float>] = []
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, species: FishSpecies, methods: [FishMethod], count: Int = 2, label: String = "fish.gourami") {
        self.species = species
        tank = scene.tank
        self.scene = scene
        self.count = count
        self.label = label
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        var t = [FishTemplate]()
        for m in methods { guard let tp = FishTemplate.make(species, method: m, scene: scene) else { return nil }; t.append(tp) }
        templates = t
        halfBL = t.map { $0.halfHeightBL }.max() ?? 0.4
        field = FishObstacleField(scene: scene)
        let cps = scene.plants?.coverPoints ?? []
        cover = cps.filter { $0.position.y >= 15 }
        if cover.isEmpty { cover = cps }
        leaves = cps.filter { $0.position.y >= 20 }.map { $0.position }
        if let sc = scene.scape {
            for b in sc.comp.wood { for p in b.points where p.y > 30 && p.z < -12 { woodPoints.append(p) } }
        }
        node.name = label
        reset()
    }

    private func reset() {
        for f in fish { f.node.removeFromParentNode() }
        fish.removeAll()
        rng = baseRandom
        simTime = 0; stepIndex = 0
        seen.removeAll(); external.removeAll()
        let side: Float = -FishSociety.angelSide(at: 0)
        for i in 0..<count {
            let tp = templates[i % templates.count]
            let L = species.lengthCM * max(0.85, 1 + species.lengthSpread * rng.gauss())
            let p = SIMD3<Float>(side * (40 + Float(i) * 14), 62 + rng.gauss() * 2, -26 - Float(i) * 6)
            let (n, g) = tp.instance(lengthCM: L)
            node.addChildNode(n)
            let m = FishMotor(species: species, length: L, position: p, yaw: side > 0 ? Float.pi : 0, rng: rng.fork("gourami\(i)"))
            var f = Fish(motor: m, node: n, geometry: g, masks: tp.uniformMasks)
            f.target = p
            f.actLeft = rng.range(2, 6)
            f.gulpWait = rng.range(25, 70) + Float(i) * 30
            f.feelerSeed = UInt32(211 + i * 31)
            f.shade = FishShade(node: n)
            fish.append(f)
        }
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
    }

    // MARK: disturbances

    private func react(to d: AquariumDisturbance) {
        let reach = (45 + 60 * d.strength) * sqrt(species.sizeScale)
        for i in fish.indices {
            if fish[i].visit.isAway { continue }
            let m = fish[i].motor
            // round 5: a knock is a full scare for every fish: cover it can really hide in, whatever the distance
            if d.glassTap != nil {
                let df = d.felt(at: m.pos)
                fish[i].pendingTap = (df.time + Double(0.05 + 0.1 * rng.unit()), tapCover(i, knock: d.glassTap!.knock))
                continue
            }
            let d = d.felt(at: m.pos)
            let r = simd_length(m.pos - d.position)
            if r > reach { continue }
            let lat = Double(0.07 + 0.1 * rng.unit() + r / 300)
            fish[i].pendingFlee = (d.time + lat, coverAway(from: d.position, me: m.pos, salt: i), max(0.4, min(1, d.strength * (1.2 - r / reach))))
        }
    }

    private func fid(_ i: Int) -> Int { FishPanic.id(label) &+ i &* 7919 }

    /// Where fish i hides from a knock: its usual plant cover if the couch cannot see a fish there, else the nearest
    /// spot the hide map knows (behind plants, wood or rock).
    private func tapCover(_ i: Int, knock: SIMD3<Float>) -> FishCover {
        let m = fish[i].motor
        guard let sc = scene else { return FishCover(spot: m.pos, murk: false) }
        let lo = m.L + 5      // (its floor)
        return FishPanic.cover(sc, from: m.pos, band: lo...max(lo + 10, 61), reach: 120, claim: fid(i), length: m.L, tall: false,
                               inset: 0.6 * m.L, clearance: 0.3 * m.L)
    }

    private func coverAway(from danger: SIMD3<Float>, me: SIMD3<Float>, salt: Int) -> SIMD3<Float> {
        var best = me + SIMD3(me.x > danger.x ? 30 : -30, 4, -10), bestScore = -Float.infinity
        for (k, c) in cover.enumerated() {
            let p = SIMD3(c.position.x, max(species.depthBand.lowerBound - 6, min(c.position.y + 10, 64)), min(-12, c.position.z + 2))
            let toward = simd_dot(simd_normalize(p - me + SIMD3(0, 1e-3, 0)), simd_normalize(danger - me + SIMD3(0, 1e-3, 0)))
            let score = min(simd_length(p - danger), 70) - simd_length(p - me) * 0.5 - max(0, toward) * 30 + Float((k * 5 + salt * 11) % 5)
            if score > bestScore { bestScore = score; best = p }
        }
        best.x = max(-tank.width / 2 + 10, min(tank.width / 2 - 10, best.x))
        return best
    }

    // MARK: update

    public func update(context: AquariumContext) {
        sandHeight = context.sandHeight
        flowField = context.flow
        if context.time + 1e-6 < simTime { reset() }
        for d in context.disturbances {
            let key = String(format: "%.4f:%.2f:%.2f:%.2f", d.time, d.position.x, d.position.y, d.position.z)
            if !seen.contains(key) { seen.insert(key); external.append(d) }
        }
        let h = Float(Self.step)
        while simTime + Self.step <= context.time + 1e-7 {
            if !external.isEmpty {
                external.sort { $0.time < $1.time }
                while let d = external.first, d.time <= simTime + Self.step { external.removeFirst(); react(to: d) }
            }
            if stepIndex % 4 == 0, let d = netWatch.firstSight(scene, time: simTime) { react(to: d) }   // round 4: the net
            // round 4: nipped (a barb at its fins): it darts off to cover and hides a while
            if stepIndex % 4 == 0, let soc = society {
                for nb in soc.nips where nb.time > nipSeen && nb.time <= simTime {
                    if fish.contains(where: { simd_length($0.motor.pos - nb.position) < $0.motor.L * 1.2 }) {
                        react(to: AquariumDisturbance(position: nb.position, strength: 0.3, time: simTime))
                    }
                }
                if let last = soc.nips.last?.time { nipSeen = max(nipSeen, min(last, simTime)) }
            }
            if stepIndex % 4 == 0 { netClaimCheck() }
            if stepIndex % 4 == 0 { think(Float(Self.step * 4)) }
            for i in fish.indices {
                if let p = fish[i].pendingFlee, p.time <= simTime {
                    fish[i].pendingFlee = nil
                    if fish[i].act != .flee && fish[i].act != .hide { fish[i].home = fish[i].motor.pos }
                    fish[i].cover = p.cover
                    fish[i].act = .flee; fish[i].actLeft = 2.5; fish[i].actTime = 0
                    fish[i].fear = min(1, fish[i].fear + p.strength)
                    fish[i].faceYaw = nil; fish[i].touchPoint = nil
                    fish[i].motor.scull.dartRequest = p.strength
                    fish[i].motor.scull.gape = 0
                    var it = FishIntent()
                    it.direction = simd_normalize(p.cover - fish[i].motor.pos + SIMD3(0, 1e-3, 0))
                    it.speed = 2.6 * fish[i].motor.L; it.urgency = 1; it.gait = .scull
                    fish[i].intent = it
                }
                if let p = fish[i].pendingTap, p.time <= simTime {
                    fish[i].pendingTap = nil
                    if fish[i].act != .flee && fish[i].act != .hide { fish[i].home = fish[i].motor.pos }
                    fish[i].cover = p.cover.spot
                    fish[i].hideInMurk = p.cover.murk
                    fish[i].act = .flee; fish[i].actLeft = 6; fish[i].actTime = 0
                    fish[i].tapHide = true
                    fish[i].bolt = FishBolt(from: fish[i].motor.pos, to: p.cover.spot)
                    fish[i].fear = max(fish[i].fear, 0.6)
                    fish[i].faceYaw = nil; fish[i].touchPoint = nil
                    fish[i].motor.scull.dartRequest = 1
                    FishPanic.kick(&fish[i].motor, toward: p.cover.spot - fish[i].motor.pos)
                    fish[i].motor.scull.gape = 0
                    var it = FishIntent()
                    it.direction = simd_normalize(p.cover.spot - fish[i].motor.pos + SIMD3(0, 1e-3, 0))
                    it.speed = 3.4 * fish[i].motor.L; it.urgency = 1; it.gait = .scull
                    fish[i].intent = it
                }
                if let lu = lineup, i < lu.count {
                    // look development (silverdollar, AQ_LINEUP_GOURAMI): pinned side on, sculling in place
                    var it = FishIntent()
                    it.direction = SIMD3(1, 0, 0); it.speed = 0; it.gait = .scull
                    fish[i].motor.scull.faceYaw = 0
                    fish[i].motor.step(h, intent: it, flow: .zero)
                    fish[i].motor.pos = lu[i]
                    continue
                }
                if fish[i].visit.isAway { continue }   // round 4: out at the back, not simulated
                fish[i].motor.scull.faceYaw = fish[i].faceYaw
                var itG = fish[i].intent
                if fish[i].bolt == nil && netCatch?.fish != i { albumFear.apply(scene, &itG, &fish[i].motor, i) }   // albumfish (FishAlbumFear)
                fish[i].motor.step(h, intent: itG, flow: fish[i].flow)
                if var b = fish[i].bolt { b.drive(&fish[i].motor, h); fish[i].bolt = b }
                if let c = netCatch, c.fish == i { netStep(h); continue }
                constrain(&fish[i].motor, gulping: fish[i].act == .gulp)
                var mp = fish[i].motor.pos, mv = fish[i].motor.vel
                field.resolve(position: &mp, velocity: &mv, radius: fish[i].motor.L * 0.3)
                society?.resolveSolids(&mp, &mv, radius: fish[i].motor.L * 0.25)
                // fish fix 2: nose to tail and its tall fins (and the long feelers below) out of every album
                let Lg = fish[i].motor.L, reachG = max(0.35 * Lg, halfBL * Lg)
                FishAlbumKeepOut.resolve(scene, pos: &mp, vel: &mv, forward: fish[i].motor.forward, halfLength: 0.4 * Lg, reach: reachG)
                FishAlbumKeepOut.track("gourami\(i)", scene, pos: mp, forward: fish[i].motor.forward, halfLength: 0.4 * Lg, reach: reachG, t: simTime)
                fish[i].motor.pos = mp; fish[i].motor.vel = mv
                if AQMotionLog.on && i == 1 && stepIndex % (AquariumFishSchool.motionLogEvery(species.id) == 6 ? 6 : 30) == 0 && fish.count > 1 {
                    // motion 3: the pair's evidence (screen distance between the two, heading difference, speeds, acts)
                    let a = fish[0].motor, b = fish[1].motor
                    AQMotionLog.write(simTime, "gourami.pair", String(format: "screen %.1f dyaw %.2f speed %.1f %.1f yawrate %.2f %.2f acts %@ %@ vent %.2f %.2f amp %.3f %.3f",
                                                                     simd_length(FishSociety.screen(a.pos) - FishSociety.screen(b.pos)), aqWrap(a.yaw - b.yaw),
                                                                     simd_length(a.vel), simd_length(b.vel), a.yawRate, b.yawRate, "\(fish[0].act)", "\(fish[1].act)",
                                                                     a.scull.ventFore.y, b.scull.ventFore.y, a.amp, b.amp), a.pos)
                }
            }
            simTime += Self.step
            stepIndex += 1
        }
        var c = SIMD3<Float>.zero
        var bodies: [FishBody] = []
        var present = 0
        for f in fish {
            f.shade?.set(max(f.visit.murk, f.hideMurk))
            if f.node.isHidden != f.visit.isAway { f.node.isHidden = f.visit.isAway }
            if f.visit.isAway { continue }
            present += 1
            let m = f.motor
            c += m.pos
            f.node.simdPosition = m.pos
            f.node.simdOrientation = simd_quatf(angle: m.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: m.roll, axis: SIMD3(1, 0, 0))
            let fu = NSValue(scnVector4: SCNVector4(m.scull.finUniform)), vu = NSValue(scnVector4: SCNVector4(m.scull.ventUniform))
            m.scullUniforms.apply(to: f.geometry, masks: f.masks, extra: [(.scull, "fs_scull", fu), (.vent, "fs_vent", vu)])
            if f.visit.murk < 0.6 { bodies.append(FishBody(position: m.pos, velocity: m.vel, forward: m.forward, radius: m.L * 0.5, threat: 0,
                                                           halfHeight: halfBL * m.L, halfWidth: 0.12 * m.L)) }
            scene?.pushPlants(at: m.pos, radius: m.L * 0.42, velocity: m.vel)
        }
        society?.gouramis = bodies
        if present > 0 { centroid = c / Float(present) }
        netPublish()
    }

    private func constrain(_ m: inout FishMotor, gulping: Bool) {
        let half = m.L * 0.55
        let xMax = tank.width / 2 - half
        let floor = (sandHeight?(m.pos.x, m.pos.z) ?? 3) + m.L
        // the mouth may reach the meniscus for a gulp; otherwise a body's height under it
        // (nose up for a gulp, the mouth is half a length ahead of the centre: keep it at the meniscus, never through)
        let top = tank.waterline - (gulping ? max(0.32 * m.L * cos(m.pitch), 0.5 * m.L * sin(max(0, m.pitch))) + 0.3 : 1 + FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch))
        if m.pos.x < -xMax { m.pos.x = -xMax; m.vel.x = max(0, m.vel.x) }
        if m.pos.x > xMax { m.pos.x = xMax; m.vel.x = min(0, m.vel.x) }
        if m.pos.z < -tank.depth + half { m.pos.z = -tank.depth + half; m.vel.z = max(0, m.vel.z) }
        if m.pos.z > -m.L * 0.6 { m.pos.z = -m.L * 0.6; m.vel.z = min(0, m.vel.z) }
        if m.pos.y < floor { m.pos.y = floor; m.vel.y = max(0, m.vel.y) }
        if m.pos.y > top { m.pos.y = top; m.vel.y = min(0, m.vel.y) }
        if m.pitch > 0.75 { m.pitch = 0.75; m.pitchRate = min(0, m.pitchRate) }
    }

    // MARK: brain

    private func pickSpot(near: SIMD3<Float>) -> SIMD3<Float> {
        let band = species.depthBand
        for attempt in 0..<30 {
            var g: SIMD3<Float>
            if !leaves.isEmpty && rng.unit() < 0.55 {
                // over and among the plant tops
                let l = leaves[Int(rng.unit() * Float(leaves.count)) % leaves.count]
                g = SIMD3(l.x + rng.range(-8, 8), max(band.lowerBound, min(band.upperBound - 6, l.y + rng.range(10, 28))), l.z + rng.range(4, 14))
            } else {
                g = SIMD3(rng.range(-tank.width / 2 + 18, tank.width / 2 - 18), rng.range(band.lowerBound, band.upperBound - 6), rng.range(-46, -18))
            }
            g.z = min(-14, max(-tank.depth + 8, g.z))
            if attempt < 24, simd_length(g - near) > 60 { continue }
            if attempt < 26, field.probe(g, obstacles: field.moving(), stemsToo: false).d < 8 { continue }
            if attempt < 28, FishSociety.artRuleStrict, FishSociety.artExit(g, radius: 0.5 * species.lengthCM, obstacles: field.moving(), margin: 6) != nil { continue }
            // not over a big fish on the TV
            if attempt < 28, let so = society {
                if (so.angelfish + so.puffers).contains(where: { simd_length(FishSociety.screen($0.position) - FishSociety.screen(g)) < $0.radius + species.lengthCM * 0.5 + 10 }) { continue }
            }
            return g
        }
        return near
    }

    /// Something to touch with the feelers near p: a leaf, the wood, or the partner.
    private func touchable(near p: SIMD3<Float>, partner: SIMD3<Float>?) -> SIMD3<Float>? {
        var cands: [SIMD3<Float>] = []
        for l in leaves where simd_length(l + SIMD3(0, 14, 6) - p) < 40 { cands.append(l + SIMD3(0, 14, 6)) }
        for w in woodPoints where simd_length(w - p) < 40 { cands.append(w) }
        if let q = partner, rng.unit() < 0.35 { return q }
        guard !cands.isEmpty else { return partner }
        return cands[Int(rng.unit() * Float(cands.count)) % cands.count]
    }

    private func think(_ dt: Float) {
        field.refreshStems()
        let t = Float(simTime)
        for i in fish.indices {
            var f = fish[i]
            let me = f.motor
            let L = me.L
            if let ff = flowField { f.flow = ff.flow(at: me.pos, time: simTime) }
            let partner = fish.count > 1 ? fish[(i + 1) % fish.count].motor : nil
            f.actLeft -= dt
            f.actTime += dt
            f.fear *= exp(-dt / 16)
            FishPanic.murkStep(&f.hideMurk, hiding: f.tapHide, inMurk: f.hideInMurk, atBack: me.pos.z < -tank.depth + 0.8 * L + 10, dt: dt)
            f.gulpWait -= dt
            var it = FishIntent()
            it.gait = .scull
            // the feelers explore on their own: a slow wandering swing and spread
            let fn = AQNoise.fbm(t * 0.35, 2.3, octaves: 2, seed: f.feelerSeed) - 0.5
            let fs = AQNoise.fbm(t * 0.27, 7.1, octaves: 2, seed: f.feelerSeed &+ 5) - 0.5
            f.motor.scull.ventReach = -0.25 + fn * 0.9
            f.motor.scull.ventSide = fs * 0.5
            f.motor.scull.pitchBias = 0.08 * (AQNoise.fbm(t * 0.08, 4.4, octaves: 2, seed: f.feelerSeed &+ 9) - 0.5) * 2
            f.motor.scull.gape = 0
            switch f.act {
            case .flee:
                let to = f.cover - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = f.tapHide ? min(3.4 * L, simd_length(to) * 1.5 + 0.3 * L) : min(2.2 * L, simd_length(to) * 0.8 + 0.3 * L)
                it.urgency = f.tapHide ? 1 : 0.8
                f.motor.scull.ventReach = 0.5          // feelers swept back
                // a bolting fish darts again (a few real tail beats) until it is there, as it would
                if f.tapHide && simd_length(to) > 8 && stepIndex % 48 == 0 { f.motor.scull.dartRequest = 0.8 }
                if f.tapHide, let b = f.bolt, !b.done { it.speed = 4 * L }
                if simd_length(to) < 6 || f.actLeft <= 0 { f.act = .hide; f.actLeft = rng.range(12, 20) * (0.6 + 0.5 * f.fear) }
            case .hide:
                let to = f.cover - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = min(0.2 * L, simd_length(to) * 0.3)
                // (motion 3: each its own way out of the cover; both held exactly pi * 0.85 and hid as one pose twice)
                f.faceYaw = (me.pos.x > 0 ? Float.pi * 0.85 : Float.pi * 0.15) + (i == 0 ? 0.25 : -0.5) * (me.pos.x > 0 ? 1 : -1)
                // round 5: after a knock it stays until the shared fright clock lets it out (then the usual creep back)
                if f.tapHide {
                    if scene?.isFrightened(id: fid(i), boldness: AquariumScene.boldness(id: fid(i)), at: simTime) ?? false { f.actLeft = max(f.actLeft, 1) }
                    else { f.tapHide = false; f.bolt = nil; f.actLeft = 0 }
                }
                if f.actLeft <= 0 {
                    f.act = .creep; f.actLeft = rng.range(4, 7)
                    let step = f.home - me.pos
                    f.target = me.pos + step * min(1, 18 / max(1, simd_length(step)))
                    f.faceYaw = nil
                }
            case .creep:
                let to = f.target - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = min(0.35 * L, simd_length(to) * 0.3)
                f.motor.scull.ventReach = -0.45    // feeling the way
                if simd_length(to) < 3 || f.actLeft <= 0 {
                    if simd_length(f.home - me.pos) < 15 || f.fear < 0.2 { f.act = .hover; f.actLeft = rng.range(3, 6); f.target = me.pos }
                    else {
                        f.act = rng.unit() < 0.2 ? .hide : .creep
                        f.actLeft = f.act == .hide ? rng.range(3, 5) : rng.range(4, 7)
                        let step = f.home - me.pos
                        f.target = me.pos + step * min(1, 18 / max(1, simd_length(step)))
                    }
                }
            case .gulp:
                // up to the surface, nose up; a gulp at the meniscus; back down with a few tail beats
                let surfaceY = tank.waterline - max(0.32 * L * cos(me.pitch), 0.5 * L * sin(max(0, me.pitch))) - 0.3
                switch f.gulpStage {
                case 0:
                    if f.actTime < 0.05 { f.target = SIMD3(me.pos.x + me.forward.x * 4, surfaceY, min(-14, me.pos.z)) }
                    f.target.y = surfaceY
                    let to = f.target - me.pos
                    it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                    // the rise is quick and purposeful (a few tail beats, nose up), as in the reference clips
                    it.speed = min(1.6 * L, simd_length(to) * 0.9 + 0.4 * L)
                    it.urgency = 0.7
                    if f.actTime < 0.05 { f.motor.scull.dartRequest = 0.25 }
                    f.motor.scull.pitchBias += 0.35
                    if me.pos.y > surfaceY - 1.2 { f.gulpStage = 1; f.actTime = 0 }
                    else if f.actLeft <= 0 { f.act = .hover; f.actLeft = rng.range(3, 6); f.target = me.pos; f.gulpWait = rng.range(8, 20) }   // try again soon
                case 1:
                    f.motor.scull.pitchBias += 0.3
                    f.motor.scull.gape = f.actTime < 0.3 ? 1 : 0
                    it.direction = SIMD3(me.forward.x, 0.4, me.forward.z)
                    it.speed = 0.1 * L
                    if f.actTime > 0.45 {
                        f.gulpStage = 2; f.actTime = 0
                        f.motor.scull.dartRequest = 0.25
                        f.target = SIMD3(me.pos.x + me.forward.x * 12, species.depthBand.lowerBound + rng.range(4, 10), me.pos.z - 4)
                        if let c = scene?.caustics {
                            c.ripples.removeAll { Float(simTime) - $0.t0 > 8 }
                            c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(me.pos.x + me.forward.x * L * 0.45, me.pos.z), t0: Float(simTime),
                                                                     amp: 0.012, k: 3.2, speed: 16, decay: 1.4, width: 1.2))
                        }
                    }
                default:
                    // back down at once, nose first
                    let to = f.target - me.pos
                    it.direction = simd_normalize(simd_normalize(to + SIMD3(0, 1e-3, 0)) + SIMD3(0, f.actTime < 1.2 ? -0.8 : 0, 0))
                    it.speed = min(1.4 * L, simd_length(to) * 0.8 + 0.3 * L)
                    it.urgency = 0.8
                    f.motor.scull.pitchBias -= 0.4
                    if simd_length(to) < 5 || f.actTime > 3 { f.act = .hover; f.actLeft = rng.range(3, 6); f.target = me.pos; f.gulpWait = rng.range(70, 180) }
                }
            case .touch:
                guard let tp = f.touchPoint else { f.act = .hover; break }
                let tip = me.pos + me.forward * (0.3 * L) + SIMD3(0, -0.2 * L, 0)
                let to = tp - tip
                let d = simd_length(to)
                f.faceYaw = atan2(-to.z, to.x)
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                // ease in until the feelers can reach, then hold and reach out
                it.speed = d > 0.6 * L ? min(0.45 * L, d * 0.35) : 0
                if d < 0.9 * L {
                    let reach = 1 - max(0, (d - 0.3 * L) / (0.6 * L))
                    f.motor.scull.ventReach = -0.25 - 0.45 * reach + 0.12 * sin(t * 3.1)
                    f.motor.scull.ventSide = 0.15 * sin(t * 1.7 + Float(i))
                }
                if f.actLeft <= 0 { f.act = .hover; f.actLeft = rng.range(3, 6); f.target = me.pos; f.touchPoint = nil; f.faceYaw = nil }
            case .hover, .glide:
                if f.actLeft <= 0 {
                    let r = rng.unit()
                    if f.gulpWait <= 0 && f.fear < 0.1 {
                        f.act = .gulp; f.gulpStage = 0; f.actLeft = 3.5; f.actTime = 0
                    } else if r < 0.35, let tp = touchable(near: me.pos, partner: partner?.pos) {
                        f.act = .touch; f.touchPoint = tp; f.actLeft = rng.range(4, 7); f.actTime = 0
                    } else if r < 0.75 {
                        f.act = .glide; f.actLeft = rng.range(8, 14)
                        f.target = pickSpot(near: i == 0 ? me.pos : (partner?.pos ?? me.pos))
                        f.faceYaw = nil
                    } else {
                        f.act = .hover; f.actLeft = rng.range(3, 7); f.target = me.pos
                    }
                }
                let to = f.target - me.pos
                let dist = simd_length(to)
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                if f.act == .glide {
                    it.speed = min(species.cruiseBL * L * (0.8 + 0.4 * AQNoise.fbm(t * 0.2, 9.9, octaves: 1, seed: f.feelerSeed)), dist * 0.25)
                    if dist < 4 { f.actLeft = min(f.actLeft, 0.01) }
                } else {
                    it.speed = min(0.12 * L, dist * 0.2)
                    let drift = (AQNoise.fbm(t * 0.06, 3.7, octaves: 2, seed: f.feelerSeed &+ 3) - 0.5) * 2
                    f.faceYaw = aqWrap((f.faceYaw ?? me.yaw) + drift * 0.3 * dt)
                }
                // the partner: loosely in reach, not on top of it
                if let p = partner {
                    let off = p.pos - me.pos
                    let d = simd_length(off)
                    if d > 5 * L { it.direction = simd_normalize(it.direction + simd_normalize(off) * 0.6); it.speed = max(it.speed, 0.3 * L) }
                }
            }
            // keep clear of the bigger fish, on the TV and in the tank
            var push = avoidWalls(me)
            if let so = society {
                for b in so.angelfish + so.puffers {
                    let off = me.pos - b.position
                    let d = simd_length(off)
                    let R = b.radius + 0.8 * L
                    if d < R && d > 1e-3 { push += off / d * (1 - d / R) * 1.5 }
                    if f.act != .gulp { push += FishSociety.screenPush(me.pos, 0.5 * L, from: b.position, b.radius, margin: 6) * 1.5 }
                }
                for (k, b) in so.gouramis.enumerated() where k != i {
                    let off = me.pos - b.position
                    let d = simd_length(off)
                    if d < 0.9 * L && d > 1e-3 { push += off / d * (1 - d / (0.9 * L)) }
                    // motion 3 ("two of them sit stacked one behind the other in near identical pose ... reading as one fish
                    // with a doubled body"): the pair keeps its two bodies apart on the TV too (whatever the depth between
                    // them), mostly sideways and in height, the later fish giving way more
                    if f.act != .gulp && f.act != .touch {
                        var sp = FishSociety.screenPush(me.pos, 0.45 * L, from: b.position, b.radius * 0.9, margin: 3)
                        sp.z = 0
                        push += sp * (i == 0 ? 1.2 : 2.0)
                    }
                }
            }
            // round 3, the album rule
            if f.act != .flee && f.act != .gulp, !FishSociety.mayLinger(simTime, salt: 23 + i), let ex = FishSociety.artExit(me.pos, radius: 0.5 * L, obstacles: field.moving(), ceiling: tank.waterline - 0.5 * L, halfWidth: tank.width / 2 - 0.6 * L) {
                it.direction = simd_normalize(it.direction * 0.3 + ex.dir)
                it.speed = max(it.speed, 0.5 * L)
                f.faceYaw = nil
                if f.act == .touch { f.act = .hover; f.touchPoint = nil; f.actLeft = rng.range(2, 4) }
                f.target = me.pos + ex.dir * (ex.depth + 6)
            }
            // round 5: a fish bolting to cover, or holding there, ignores the territory pushes and the detours (the walls
            // still push; wood and rock stop it in `field.resolve`): they drove it out of its cover across the tank
            let bolting = f.tapHide && (f.act == .flee || f.act == .hide)
            if bolting { push = avoidWalls(me) }
            var want = it.direction * max(0.2, it.speed / max(L, 1e-3)) + push
            if !bolting {
                want = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: want, length: L,
                                   radius: L * 0.3, range: 0.6 * L, side: i % 2 == 0 ? 1 : -1, fallingRange: 30)
            }
            let bent = simd_length(want - it.direction * max(0.2, it.speed / max(L, 1e-3)))
            if bent > 1e-4 {
                it.direction = simd_normalize(want + SIMD3(0, 1e-5, 0))
                if it.speed < 0.25 * L { it.speed = max(it.speed, 0.25 * L * min(1, bent)) }
            }
            if f.act != .gulp && f.act != .flee && f.act != .hide {
                if me.pos.y < species.depthBand.lowerBound { it.direction.y += 0.3 }
                if me.pos.y > species.depthBand.upperBound { it.direction.y -= 0.3 }
            }
            if f.motor.scull.dart > 0 { it.urgency = max(it.urgency, 0.6) }
            // round 4: the net. Out of its way early, at a dart if it is close (its own cover comes from react(to:)); the
            // one marked to be caught swims, unaware, into the hoop's way
            if let c = netCatch, c.fish == i, c.stage == .marked, let net = scene?.net {
                it.direction = simd_normalize(net.hoopCenter + net.velocity * 0.5 - me.pos + SIMD3(0, 1e-4, 0))
                it.speed = max(it.speed, 0.8 * L)
            } else
            if let na = FishNetWatch.turnAway(scene, position: me.pos, length: L) {
                it.direction = simd_normalize(it.direction * (1 - na.urgency) + na.dir * (0.5 + na.urgency))
                it.speed = max(it.speed, (0.6 + 1.6 * na.urgency) * L)
                it.urgency = max(it.urgency, na.urgency)
                if na.urgency > 0.5 && f.motor.scull.dart <= 0 { f.motor.scull.dartRequest = max(f.motor.scull.dartRequest, 0.7) }
                f.faceYaw = nil
            }
            // round 4: on its way out into the murk at the back, or in from it (AquariumPopulation)
            if let vs = f.visit.steer(position: me.pos, dt: dt, backZ: -tank.depth, cruiseBL: 0.6) {
                let w = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: vs.dir, length: L,
                                    radius: L * 0.3, range: 0.8 * L, side: i % 2 == 0 ? 1 : -1)
                it.direction = simd_normalize(vs.dir * 0.6 + simd_normalize(w + SIMD3(0, 1e-5, 0)) * 0.4)
                it.speed = vs.speedBL * L
                f.faceYaw = nil; f.touchPoint = nil
                if f.act == .touch || f.act == .gulp { f.act = .glide; f.actLeft = 3; f.gulpStage = 0 }
                f.target = me.pos + it.direction * 10
            }
            // round 4: sparring. Every couple of minutes, when both are calm and near, they square up nose to nose and
            // make short rushes at each other for a few seconds (no contact, no harm)
            if i == 0 {
                sparWait -= dt; sparLeft = max(0, sparLeft - dt)
                if sparWait <= 0 && fish.count > 1 {
                    sparWait = rng.range(80, 200)
                    let a = fish[0].motor.pos, b = fish[1].motor.pos
                    if simd_length(a - b) < 4 * L && fish.allSatisfy({ $0.fear < 0.1 && $0.act != .flee && $0.act != .hide && !$0.visit.isVisiting }) {
                        sparLeft = rng.range(3, 5.5)
                    }
                }
            }
            if sparLeft > 0, fish.count > 1, f.fear < 0.2 {
                let other = fish[(i + 1) % fish.count].motor.pos
                let to = other - me.pos
                f.faceYaw = atan2(-to.z, to.x)
                let d = simd_length(to)
                it.direction = simd_normalize(to + SIMD3(0, 1e-4, 0)) * (d > 1.6 * L ? 1 : -1)
                it.speed = d > 1.6 * L ? 0.5 * L : 0.25 * L
                if rng.unit() < dt * 0.8 { f.motor.scull.dartRequest = max(f.motor.scull.dartRequest, 0.25) }
            }
            // round 4: night (fishActivity under 0.5): slow, low, nearly still unless frightened
            if let act = scene?.fishActivity, act < 0.6, f.fear < 0.3, f.act != .flee {
                let k = max(0, min(1, (0.6 - act) / 0.35))
                it.speed *= 0.3 + 0.7 * act
                if me.pos.y > tank.waterline * 0.4 { it.direction.y -= 0.35 * k }
            }
            // motion 3: a pair is two animals, not one pose twice. When both hold station heading the same way (within about 35
            // degrees) and near each other on the TV, the second turns off to its own heading, and its hover tilt and feeler
            // swing run on their own clocks (feelerSeed) already
            if i == 1, let p = partner, f.act == .hover, f.fear < 0.3 {
                let dyaw = aqWrap(p.yaw - me.yaw)
                let ds = simd_length(FishSociety.screen(p.pos) - FishSociety.screen(me.pos))
                if abs(dyaw) < 0.6 && ds < 2.2 * L {
                    let away: Float = dyaw >= 0 ? -1 : 1
                    f.faceYaw = aqWrap(p.yaw + away * 0.95)
                }
            }
            if simd_length(it.direction) < 1e-4 { it.direction = me.forward }
            it.direction = simd_normalize(it.direction)
            f.intent = it
            fish[i] = f
        }
    }

    private func avoidWalls(_ m: FishMotor) -> SIMD3<Float> {
        let ahead = m.pos + m.forward * (0.8 * m.L + max(0, simd_dot(m.vel, m.forward)) * 0.8)
        var push = SIMD3<Float>.zero
        let mx: Float = 10, mf: Float = max(6, 0.9 * m.L), mb: Float = 8
        let hx = tank.width / 2
        if ahead.x > hx - mx { push.x -= pow((ahead.x - (hx - mx)) / mx, 2) * 3 }
        if ahead.x < -hx + mx { push.x += pow(((-hx + mx) - ahead.x) / mx, 2) * 3 }
        if ahead.z > -mf { push.z -= pow((ahead.z + mf) / mf, 2) * 3 }
        if ahead.z < -tank.depth + mb { push.z += pow(((-tank.depth + mb) - ahead.z) / mb, 2) * 3 }
        return push
    }

    /// Look development: each fish's act.
    public var debugActs: String { fish.map { String(describing: $0.act) }.joined(separator: ",") }
}


// MARK: - Round 4: visits (AquariumPopulation). The pair comes and goes together.

extension AquariumGouramiPair: AquariumVisitorGroup {
    public var visitorCount: Int { fish.count }
    public func visitState(_ i: Int) -> FishVisitState { fish[i].visit.state }
    public func beginLeaving(_ i: Int, door: SIMD3<Float>) { fish[i].visit.leave(door: door + SIMD3(Float(i) * 7 - 3, 0, 0)) }
    public func beginArriving(_ i: Int, door: SIMD3<Float>, toward: SIMD3<Float>) {
        let dd = door + SIMD3(Float(i) * 8 - 4, Float(i) * 2, Float(i) * 2)
        fish[i].visit.arrive(door: dd, toward: toward + SIMD3(Float(i) * 10 - 5, 0, 0))
        var m = fish[i].motor
        m.pos = dd
        let d = toward - dd
        m.yaw = atan2(-d.z, d.x)
        m.vel = m.forward * 0.4 * m.L
        m.pitch = 0; m.roll = 0
        fish[i].motor = m
        fish[i].act = .glide; fish[i].actLeft = 6; fish[i].target = toward; fish[i].home = toward
        fish[i].fear = 0; fish[i].pendingFlee = nil; fish[i].faceYaw = nil; fish[i].gulpStage = 0
        fish[i].shade?.set(1)
    }
    public func setAway(_ i: Int) {
        fish[i].visit.goAway()
        fish[i].node.isHidden = true
        fish[i].shade?.set(1)
    }
}


// MARK: - Round 4 integration: a gourami in the net

extension AquariumGouramiPair {
    fileprivate func netClaimCheck() {
        guard let net = scene?.net else { netDone = false; if let c = netCatch { netRelease(c) }; return }
        if var c = netCatch, c.stage == .marked {
            let nv = FishNetView(net)
            let m = fish[c.fish].motor
            if nv.distance(m.pos) < 0.4 * m.L || (net.phase == .scooping && net.phaseTime > 1.0) || net.phase == .lifting {
                c.stage = .drawn; c.t = 0; c.from = m.pos; c.pos = m.pos; c.yaw = m.yaw
            }
            netCatch = c
            return
        }
        guard netCatch == nil, !netDone, society?.netClaim == nil, net.catchPlan == .wriggleFree || net.catchPlan == .leapFromNet,
              net.phase == .entering || net.phase == .reaching else { return }
        let nv = FishNetView(net)
        guard nv.inWater(waterline: tank.waterline) else { return }
        netDone = true
        // about a third of the visits the puffer does not take (a pure function of the net's release time)
        let pick = Int((net.releaseTime * 5.17).truncatingRemainder(dividingBy: 3))
        guard pick == 0, let i = fish.indices.min(by: { simd_length(fish[$0].motor.pos - net.hoopCenter) < simd_length(fish[$1].motor.pos - net.hoopCenter) }),
              !fish[i].visit.isAway, simd_length(fish[i].motor.pos - net.hoopCenter) < 60 else { return }
        society?.netClaim = "gourami"
        var c = FishNetCatch(fish: i, plan: net.catchPlan)
        c.bagUV = SIMD3(0, -0.4, 0.6)
        netCatch = c
    }

    fileprivate func netStep(_ h: Float) {
        guard var c = netCatch, c.stage != .marked else { return }
        let i = c.fish
        var m = fish[i].motor
        let wl = tank.waterline
        c.t += h
        let nv = scene?.net.map(FishNetView.init)
        if nv == nil && (c.stage == .drawn || c.stage == .inBag) { c.stage = c.pos.y > wl ? .air : .done; c.t = 0 }
        let wasAbove = c.pos.y > wl
        switch c.stage {
        case .drawn:
            let k = min(1, c.t / 0.55)
            let target = nv!.bagPoint(u: c.bagUV.x, v: c.bagUV.y, w: c.bagUV.z)
            c.pos = c.from + (target - c.from) * (k * k * (3 - 2 * k))
            c.thrash = 1
            if k >= 1 { c.stage = .inBag; c.t = 0 }
        case .inBag:
            var low = c.bagUV, ly: Float = 1e9
            for u in [-0.4, 0, 0.4] as [Float] { for v in [-0.5, 0, 0.5] as [Float] { for w in [0.5, 0.75] as [Float] {
                let y = nv!.bagPoint(u: u, v: v, w: w).y
                if y < ly { ly = y; low = SIMD3(u, v, w) }
            } } }
            c.bagUV += (low - c.bagUV) * min(1, h * 2.5)
            c.thrash = 0.4 + 0.6 * max(0, sin(c.t * 2.3))
            c.pos = nv!.bagPoint(u: c.bagUV.x + 0.2 * sin(c.t * 5) * c.thrash, v: c.bagUV.y, w: c.bagUV.z)
            c.yaw += h * 10 * sin(c.t * 13) * c.thrash
            netAir = c.pos.y > wl ? netAir + h : 0
            let net = nv!.net
            if c.plan == .wriggleFree && simTime >= net.releaseTime - 0.8 {
                c.stage = .dive; c.t = 0; c.vel = nv!.fwd * 30 + SIMD3(0, 8, 0)
            } else if c.plan == .leapFromNet && c.pos.y <= wl && simTime >= net.releaseTime {
                // QA (round 4): released with the bag still under water. A leap from there never reached the surface
                // and the gourami fell through the bed (y -200 to -2400). Out over the rim under water instead.
                c.stage = .dive; c.t = 0; c.vel = nv!.fwd * 30 + SIMD3(0, 8, 0)
            } else if c.plan == .leapFromNet && ((c.pos.y > wl + 0.5 && netAir > 0.15) || simTime >= net.releaseTime) {
                c.stage = .air; c.t = 0
                let vd = scene?.viewDistance ?? 350
                let camTop = tank.height / 2 + (tank.height / 2) * (vd - c.pos.z) / vd
                let apex = max(2, min(16, (min(camTop, tank.height - 1.5) - wl) * 0.7))
                c.vel = SIMD3(net.hoopCenter.x > 0 ? -35 : 35, (2 * 981 * apex).squareRoot(), 10)
            }
        case .air:
            c.vel.y -= 981 * h
            c.pos += c.vel * h
            if c.pos.y < wl && !wasAbove && c.vel.y < 0 {
                c.stage = .dive; c.t = 0; c.vel *= 0.45   // QA: sinking under water without ever clearing it
            } else if c.pos.y < wl && wasAbove {
                scene?.splashes.append(AquariumSplash(x: c.pos.x, z: c.pos.z, strength: 0.4, entering: true))
                c.stage = .dive; c.t = 0; c.vel *= 0.45
            }
        case .dive:
            c.vel *= exp(-h / 0.3)
            c.pos += c.vel * h
            if c.t > 0.5 { c.stage = .done }
        default: break
        }
        // QA (round 4): inside the glass in every stage (in the bag it showed 0.6 to 2.4 cm in front of the front pane)
        do {
            let mx = tank.width / 2 - m.L * 0.4, zf = -m.L * 0.4, zb = -tank.depth + m.L * 0.4
            c.pos.x = max(-mx, min(mx, c.pos.x)); c.pos.z = max(zb, min(zf, c.pos.z))
            if let sh = sandHeight { c.pos.y = max(c.pos.y, sh(c.pos.x, c.pos.z) + m.L * 0.3) }
        }
        m.pos = c.pos
        switch c.stage {
        case .air, .dive:
            let vh = simd_length(SIMD2(c.vel.x, c.vel.z))
            if vh > 1 { m.yaw = atan2(-c.vel.z, c.vel.x) }
            m.pitch = atan2(c.vel.y, max(vh, 1))
            m.roll = c.stage == .air ? 2 * .pi * min(1, c.t / 0.4) : 0
        default:
            m.yaw = c.yaw; m.pitch = 0.3 * sin(c.t * 7); m.roll = 0.5 * sin(c.t * 6) * c.thrash
        }
        m.vel = c.vel
        fish[i].motor = m
        if c.stage == .done { netRelease(c) } else { netCatch = c }
    }

    fileprivate func netRelease(_ c: FishNetCatch) {
        let i = c.fish
        fish[i].motor.roll = 0
        fish[i].motor.pitch = max(-0.5, min(0.5, fish[i].motor.pitch))
        fish[i].motor.pos.y = min(fish[i].motor.pos.y, tank.waterline - fish[i].motor.L * 0.4)
        if fish[i].node.parent !== node { node.addChildNode(fish[i].node) }
        // it hides a long while (its own startle to cover), breathing hard
        react(to: AquariumDisturbance(position: c.pos + SIMD3(0, 0, 4), strength: 1, time: simTime))
        netCatch = nil
    }

    fileprivate func netPublish() {
        guard let scene else { return }
        if let c = netCatch, c.stage != .marked {
            let f = fish[c.fish]
            scene.netCatchedFishPublish(AquariumNetCaughtFish(position: c.pos, length: f.motor.L, thrash: min(1, c.thrash),
                                                              inBag: c.stage == .drawn || c.stage == .inBag))
            published = true
            let above = c.pos.y > tank.waterline + f.motor.L * 0.1
            let parent = above ? scene.airRoot : node
            if f.node.parent !== parent {
                parent.addChildNode(f.node)
                f.node.categoryBitMask = above ? (AquariumScene.sleeveCategory | 1) : node.categoryBitMask
            }
        } else if published {
            published = false
            scene.netCatchedFishPublish(nil)
        }
    }
}
