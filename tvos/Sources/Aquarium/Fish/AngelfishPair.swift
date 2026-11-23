import Foundation
import SceneKit
import simd

// A pair of angelfish as one AquariumAnimals component, with a small brain around FishMotor's scull gait.
//
// The leader picks where to be: a spot among the tall plants (the plant bed's cover points above the
// mid-ground) or in open mid-water, glides there slowly, hovers with a slow tilt, sometimes pecks at a
// leaf, now and then faces its partner. The partner keeps loosely to its side, a body length or two
// away, does the same small things on its own clock, and turns to face the leader when they both hover.
// Now and then one makes a quick dart (real tail beats) and glides back.
//
// A disturbance in reach: each darts to the nearest cover among the tall plants away from it (after a
// short latency), hides there facing out, then comes back cautiously: slow, stopping to peek, sometimes
// retreating to cover again, before the normal life resumes (docs/designs/aquarium.md "Behaviour":
// the angelfish recover after the puffer and the tetras).
//
// Deterministic: fixed 1/120 s steps from t = 0, from forks of the scene's generator; a seek back re-simulates.

public final class AquariumAngelfishPair: AquariumAnimals {
    public let node = SCNNode()
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    /// Look development: pin fish i at lineup[i], heading `lineupYaw`, sculling in place.
    public var lineup: [SIMD3<Float>]? { didSet { reset() } }
    public var lineupYaw: Float = 0 { didSet { reset() } }
    /// (silverdollar round 3) the furthest back the pair may go, true cm (z); nil: the back glass. Bright Water sets it in
    /// front of its stem curtain (AquariumCast): an angel inside the stems at the back showed stems across its body and
    /// the milky water's haze on it, and read as a see-through ghost.
    public var backLimit: Float?
    /// Where the pair is (true cm), for framing.
    public private(set) var centroid = SIMD3<Float>(0, 40, -25)
    public var positions: [SIMD3<Float>] { fish.filter { !$0.visit.isAway }.map { $0.motor.pos } }

    enum Act: Int { case hover, glide, peck, face, flee, hide, peek, creep, chase, posture }

    /// The other species (set by AquariumCast). The pair publishes itself here.
    public var society: FishSociety?

    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let masks: [FishUniformMask]
        let id: Int
        var flow = SIMD3<Float>.zero
        var yawnWait: Float = 120
        var loiter: Float = 0           // how long a tetra has hung about in front of it
        var chaseTarget = SIMD3<Float>.zero
        var act: Act = .hover
        var endOnT: Float = 0     // fish fix 2: how long it has hung end-on to the room, barely moving
        var actLeft: Float = 3
        var target = SIMD3<Float>(0, 40, -25)
        var faceYaw: Float?
        var leaf: SIMD3<Float>?
        var pecks = 0
        var peckClock: Float = 0
        var tiltSeed: UInt32 = 0
        var dartWait: Float = 25
        var pendingFlee: (time: Double, cover: SIMD3<Float>, strength: Float, from: SIMD3<Float>)?
        /// Round 5 (tap the glass, AquariumHide.swift): a knock on its way to it, and the hold in cover by the fright clock.
        var pendingTap: (time: Double, cover: FishCover, from: SIMD3<Float>)?
        var hideInMurk = false
        var hideMurk: Float = 0
        var tapHide = false
        var bolt: FishBolt?
        // round 3: wedged between a sleeve and a stone or a stem thicket: slip out along the roomiest way
        var anchor = SIMD3<Float>.zero
        var pinT: Float = 0
        var ghost: Float = 0
        var ghostDir = SIMD3<Float>(0, 1, 0)
        /// Round 4: its visit (AquariumPopulation) and its shade in the murk.
        var visit = FishVisit()
        var shade: FishShade? = nil
        var crowd: Float = 0      // round 3: seconds its screen disc has sat on the puffer's
        var fear: Float = 0
        var home = SIMD3<Float>.zero        // where it was before the fright
        var cover = SIMD3<Float>.zero
        var intent = FishIntent()
    }

    private let templates: [FishTemplate]
    /// Fish fix: half height in body lengths (the tall fins included), kept under the waterline.
    private var halfBL: Float = 0.6
    private var pushAcc: [Float] = [0, 0, 0, 0]
    private var dbg: [String] = ["", "", "", ""]
    private let tank: AquariumTankSpec
    private let baseRandom: AquariumRandom
    private let count: Int
    private let label: String
    private let start: SIMD3<Float>
    private var fish: [Fish] = []
    private var netWatch = FishNetWatch()
    private var nipSeen: Double = -1
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private var seen: Set<String> = []
    private var external: [AquariumDisturbance] = []
    private var sandHeight: ((Float, Float) -> Float)?
    private let obstacle: ((SIMD3<Float>) -> Float)?
    private let field: FishObstacleField
    private weak var scene: AquariumScene?
    private var flowField: AquariumFlowField?
    private var postureWait: Float = 40
    /// Body size relative to life size, on top of the species' own (`FishSpecies.scaled(by:)`).
    public let scale: Float
    /// The absolute margins scale with the fish.
    private var K: Float { species.sizeScale * scale }
    /// Tall-plant cover (above the mid-ground) and leaves to peck at.
    private var tallCover: [(position: SIMD3<Float>, radius: Float)] = []
    private var leaves: [SIMD3<Float>] = []

    public static let step: Double = 1.0 / 120.0
    private let lineupTurn = ProcessInfo.processInfo.environment["AQ_LINEUP_TURN"] == "1"

    public init?(scene: AquariumScene, species: FishSpecies = .angelfish, methods: [FishMethod], count: Int = 2,
                 center: SIMD3<Float> = SIMD3(-8, 42, -26), label: String = "fish.angelfish", scale: Float = 1) {
        self.species = species
        self.scale = scale
        tank = scene.tank
        self.scene = scene
        self.count = count
        self.label = label
        start = center
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        var t = [FishTemplate]()
        for m in methods { guard let tp = FishTemplate.make(species, method: m, scene: scene) else { return nil }; t.append(tp) }
        templates = t
        halfBL = t.map { $0.halfHeightBL }.max() ?? 0.6
        if let hs = scene.hardscape { obstacle = { hs.distance(to: $0) } } else { obstacle = nil }
        field = FishObstacleField(scene: scene)
        let cps = scene.plants?.coverPoints ?? []
        tallCover = cps.filter { $0.position.y >= 15 && $0.radius <= 9 }
        if tallCover.isEmpty { tallCover = cps.filter { $0.position.y >= 8 } }
        leaves = cps.filter { $0.position.y >= 8 }.map { $0.position }
        if ProcessInfo.processInfo.environment["AQ_ANGEL_DEBUG"] != nil {
            print("angelfish: \(tallCover.count) tall cover points:", tallCover.map { String(format: "(%.0f %.0f %.0f r%.0f)", $0.position.x, $0.position.y, $0.position.z, $0.radius) }.joined(separator: " "))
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
        let heading: Float = rng.unit() < 0.5 ? 0.2 : Float.pi - 0.2
        for i in 0..<count {
            let tp = templates[i % templates.count]
            let L = species.lengthCM * scale * max(0.85, 1 + species.lengthSpread * rng.gauss())
            var p = start + SIMD3(Float(i) * 15 - 7, rng.gauss() * 3, rng.gauss() * 3)
            var yaw0 = heading + rng.gauss() * 0.3
            if let lu = lineup, i < lu.count { p = lu[i]; yaw0 = lineupYaw }
            let (n, g) = tp.instance(lengthCM: L)
            node.addChildNode(n)
            let m = FishMotor(species: species, length: L, position: p, yaw: yaw0, rng: rng.fork("angel\(i)"))
            var f = Fish(motor: m, node: n, geometry: g, masks: tp.uniformMasks, id: i)
            f.yawnWait = rng.range(50, 200)
            f.target = p
            f.actLeft = rng.range(2, 5)
            f.tiltSeed = UInt32(101 + i * 17)
            f.dartWait = rng.range(14, 34)
            f.shade = FishShade(node: n)
            fish.append(f)
        }
        postureWait = rng.range(25, 70)
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
    }

    // MARK: disturbances

    /// A startle: each fish in reach darts for the nearest tall-plant cover away from it, after a latency.
    public func react(to d: AquariumDisturbance) {
        let reach = (45 + 60 * d.strength) * sqrt(K)
        for i in fish.indices {
            if fish[i].visit.isAway { continue }
            let m = fish[i].motor
            // round 5: a knock is a full scare for every fish: cover it can really hide in, whatever the distance
            if d.glassTap != nil {
                let df = d.felt(at: m.pos)
                fish[i].pendingTap = (df.time + Double(0.06 + 0.1 * rng.unit()), tapCover(i, knock: d.glassTap!.knock), df.position)
                continue
            }
            let d = d.felt(at: m.pos)
            let r = simd_length(m.pos - d.position)
            if r > reach { continue }
            let lat = Double(0.08 + 0.12 * rng.unit() + r / 300)
            let cover = coverAway(from: d.position, me: m.pos, salt: i)
            fish[i].pendingFlee = (d.time + lat, cover, max(0.4, min(1, d.strength * (1.2 - r / reach))), d.position)
        }
    }

    private func fid(_ i: Int) -> Int { FishPanic.id(label) &+ i &* 7919 }

    /// Where fish i hides from a knock: its usual tall-plant cover if the couch cannot see a fish there, else the
    /// nearest spot the hide map knows (behind plants, wood or rock).
    private func tapCover(_ i: Int, knock: SIMD3<Float>) -> FishCover {
        let m = fish[i].motor
        guard let sc = scene else { return FishCover(spot: m.pos, murk: false) }
        let lo = m.L + 6      // (its floor, with the margin its steering keeps off the sand)
        var cv = FishPanic.cover(sc, from: m.pos, band: lo...max(lo + 10, 60), reach: 120, claim: fid(i) &+ 1, length: m.L, tall: true,
                                 inset: 0.85 * m.L, clearance: 0.4 * m.L)
        if let bl = backLimit, !cv.murk { cv.spot.z = max(cv.spot.z, bl + 2) }   // (motion 3: as coverAway)
        return cv
    }

    private func coverAway(from danger: SIMD3<Float>, me: SIMD3<Float>, salt: Int) -> SIMD3<Float> {
        var best = me, bestScore = -Float.infinity
        for (k, c) in tallCover.enumerated() {
            let p = SIMD3(c.position.x, max(species.depthBand.lowerBound - 2, min(c.position.y + 6, 42)), min(-8, c.position.z + 2))
            let dDanger = simd_length(p - danger), dMe = simd_length(p - me)
            // far from the danger, not too far to swim, and not straight past the danger
            let toward = simd_dot(simd_normalize(p - me + SIMD3(0, 1e-3, 0)), simd_normalize(danger - me + SIMD3(0, 1e-3, 0)))
            var score = min(dDanger, 70) - dMe * 0.55 - max(0, toward) * 30 + Float((k * 7 + salt * 13) % 5)
            if FishSociety.intoAngelHalf(p.x, at: simTime) < 0 { score -= 45 }   // round 3: hide in its own half
            // and not behind the puffer on the TV
            if let pf = society?.puffers.first, simd_length(FishSociety.screen(p) - FishSociety.screen(pf.position)) < pf.radius + 0.6 * species.lengthCM + 10 { score -= 40 }
            if score > bestScore { bestScore = score; best = p }
        }
        if tallCover.isEmpty {
            var a = me - danger; a.y = 0
            best = me + (simd_length(a) > 1e-3 ? simd_normalize(a) : SIMD3(1, 0, 0)) * 35
        }
        // motion 3 ("both angels hang almost motionless"): the cover was in the stem curtain behind the back limit, so a
        // fleeing angel swam into the limit and hung there, rowing on the spot at 1 cm/s with the clamp pushing it back
        // 30 cm a second (motion log: act flee, z -38.0, push 30). Cover in front of the limit it can reach
        if let bl = backLimit { best.z = max(best.z, bl + 2) }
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
            let tb = FishProfiler.now()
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
            if stepIndex % 4 == 0 { think(Float(Self.step * 4)) }
            FishProfiler.add(.angelBrain, since: tb)
            let tm = FishProfiler.now()
            defer { FishProfiler.add(.angelMotor, since: tm) }
            for i in fish.indices {
                if let p = fish[i].pendingFlee, p.time <= simTime {
                    fish[i].pendingFlee = nil
                    if fish[i].act != .flee && fish[i].act != .hide { fish[i].home = fish[i].motor.pos }
                    fish[i].cover = p.cover
                    fish[i].act = .flee
                    fish[i].actLeft = 2.5
                    fish[i].fear = min(1, fish[i].fear + p.strength)
                    fish[i].faceYaw = nil
                    fish[i].leaf = nil
                    fish[i].motor.rollBias = 0
                    fish[i].motor.scull.dartRequest = p.strength
                    var it = FishIntent()
                    it.direction = simd_normalize(p.cover - fish[i].motor.pos + SIMD3(0, 1e-3, 0))
                    it.speed = 2.5 * fish[i].motor.L
                    it.urgency = 1
                    it.gait = .scull
                    fish[i].intent = it
                }
                if let p = fish[i].pendingTap, p.time <= simTime {
                    fish[i].pendingTap = nil
                    if fish[i].act != .flee && fish[i].act != .hide { fish[i].home = fish[i].motor.pos }
                    fish[i].cover = p.cover.spot
                    fish[i].hideInMurk = p.cover.murk
                    fish[i].act = .flee
                    fish[i].actLeft = 6
                    fish[i].tapHide = true
                    fish[i].bolt = FishBolt(from: fish[i].motor.pos, to: p.cover.spot)
                    fish[i].fear = max(fish[i].fear, 0.6)
                    fish[i].faceYaw = nil
                    fish[i].leaf = nil
                    fish[i].motor.rollBias = 0
                    fish[i].motor.scull.dartRequest = 1
                    FishPanic.kick(&fish[i].motor, toward: p.cover.spot - fish[i].motor.pos)
                    var it = FishIntent()
                    it.direction = simd_normalize(p.cover.spot - fish[i].motor.pos + SIMD3(0, 1e-3, 0))
                    it.speed = 3.4 * fish[i].motor.L
                    it.urgency = 1
                    it.gait = .scull
                    fish[i].intent = it
                }
                if let lu = lineup, i < lu.count {
                    var it = FishIntent()
                    it.direction = SIMD3(cos(lineupYaw), 0, -sin(lineupYaw))
                    it.speed = 0
                    it.gait = .scull
                    // AQ_LINEUP_TURN=1: the line-up turns to and fro (to judge the body bend and the fins trailing)
                    fish[i].motor.scull.faceYaw = lineupTurn ? lineupYaw + 1.1 * sin(Float(simTime) * 0.9) : lineupYaw
                    fish[i].motor.scull.pitchBias = 0.06 * sin(Float(simTime) * 0.4 + Float(i))
                    fish[i].motor.step(h, intent: it, flow: .zero)
                    fish[i].motor.pos = lu[i]
                    continue
                }
                if fish[i].visit.isAway { continue }   // round 4: out at the back, not simulated
                fish[i].motor.scull.faceYaw = fish[i].faceYaw
                var itA = fish[i].intent
                if fish[i].bolt == nil { albumFear.apply(scene, &itA, &fish[i].motor, i) }   // albumfish (FishAlbumFear)
                fish[i].motor.step(h, intent: itA, flow: fish[i].flow)
                if var b = fish[i].bolt { b.drive(&fish[i].motor, h); fish[i].bolt = b }
                constrain(&fish[i].motor)
                let L = fish[i].motor.L
                if fish[i].ghost > 0 {
                    fish[i].ghost -= h
                    fish[i].motor.pos += fish[i].ghostDir * (0.4 * L * h)
                    constrain(&fish[i].motor)
                    continue
                }
                // a tall, thin disc: keep a body's half height off wood, rock and sleeves
                var mp = fish[i].motor.pos, mv = fish[i].motor.vel
                let preResolve = mp
                field.resolve(position: &mp, velocity: &mv, radius: L * 0.42)
                society?.resolveSolids(&mp, &mv, radius: L * 0.3)
                // round 4: nor through a discus (two tall discs crossing read as one fish swimming through the other)
                for b in society?.bigSchools() ?? [] {   // (brightfish: the silver dollars too)
                    let d = mp - b.position
                    let l = simd_length(d), need = 0.45 * L + b.radius * 0.6
                    if l < need { mp += (l > 1e-3 ? d / l : SIMD3(0, 1, 0)) * (need - l) }
                }
                // round 4: the two discs never pass through each other
                if fish.count > 1 {
                    let j = (i + 1) % fish.count
                    let d = mp - fish[j].motor.pos
                    let l = simd_length(d), need = 0.7 * L
                    if l < need { mp += (l > 1e-3 ? d / l : SIMD3(1, 0, 0)) * (need - l) * 0.5 }
                }
                // and the tall disc's top, bottom, nose and tail stay out of the glass
                let f = fish[i].motor.forward
                for q in [mp + f * 0.55 * L, mp - f * 0.55 * L] {
                    if q.z > -0.4 { mp.z -= q.z + 0.4 }
                    if q.z < -tank.depth + 0.4 { mp.z += -tank.depth + 0.4 - q.z }
                    if abs(q.x) > tank.width / 2 - 0.4 { mp.x -= (abs(q.x) - (tank.width / 2 - 0.4)) * (q.x > 0 ? 1 : -1) }
                }
                // fish fix 2: the tall disc and its trailing fins out of every album (centre only, 0.42 L, before)
                FishAlbumKeepOut.resolve(scene, pos: &mp, vel: &mv, forward: f, halfLength: 0.4 * L, reach: halfBL * L)
                // (silverdollar round 3) the back limit holds in every act, flee and hide included (the first album splash
                // sent one to hide at z -44, inside Bright Water's stem curtain: the "ghost"); after the album keep-out,
                // which had pushed a fleeing angel behind the album and into the stems
                if let bl = backLimit, mp.z < bl { mp.z = bl; if mv.z < 0 { mv.z = 0 } }
                FishAlbumKeepOut.track("angelfish\(i)", scene, pos: mp, forward: f, halfLength: 0.4 * L, reach: halfBL * L, t: simTime)
                FishAlbumKeepOut.trackBed("angelfish\(i)", gap: mp.y - FishTemplate.topAbove(L: L, halfBL: halfBL, pitch: fish[i].motor.pitch) - (sandHeight?(mp.x, mp.z) ?? 3), pos: mp, t: simTime)
                if i < pushAcc.count { pushAcc[i] += simd_length(mp - preResolve) }
                fish[i].motor.pos = mp; fish[i].motor.vel = mv
                let capY = tank.waterline - 1 - FishTemplate.topAbove(L: L, halfBL: halfBL, pitch: fish[i].motor.pitch)
                if fish[i].motor.pos.y > capY { fish[i].motor.pos.y = capY; fish[i].motor.vel.y = min(0, fish[i].motor.vel.y) }
                // (brightfish: and the gravel wins over the collision passes too: in Bright Water a push off the wood at the
                // back sloped bed left a fin 1.2 cm in the gravel)
                let floorY = (sandHeight?(fish[i].motor.pos.x, fish[i].motor.pos.z) ?? 3) + 1 + FishTemplate.topAbove(L: L, halfBL: halfBL, pitch: fish[i].motor.pitch)
                if fish[i].motor.pos.y < floorY { fish[i].motor.pos.y = floorY; fish[i].motor.vel.y = max(0, fish[i].motor.vel.y) }
                let wants = fish[i].intent.speed > 0.2 * L && fish[i].act != .hide
                if simd_length(mp - fish[i].anchor) > 0.6 || !wants {
                    fish[i].anchor = mp; fish[i].pinT = 0
                } else {
                    fish[i].pinT += h
                    // (fish fix: held fast in the stems or against wood too, not only by a sleeve: one sat against the end
                    // of the tank rowing in place for 10 s while the plants pushed it back as fast as it swam)
                    if fish[i].pinT > 3 {
                        fish[i].ghostDir = field.escapeDirection(from: mp, reach: 0.5 * L)
                        fish[i].ghost = 1.4
                        fish[i].pinT = 0
                    }
                }
            }
            if AQMotionLog.on && stepIndex % AquariumFishSchool.motionLogEvery(species.id) == 0 {
                for (k, f) in fish.enumerated() where !f.visit.isAway {
                    let m = f.motor
                    AQMotionLog.write(simTime, "\(species.id)\(k)", String(format: "big speed %.1f yaw %.2f act %@ ispeed %.1f top %.1f wl %.1f fear %.2f push %.1f flow (%.1f %.1f %.1f) target (%.0f %.0f %.0f) dir (%.2f %.2f %.2f) face %.2f amp %.3f pecamp %.2f rip %.3f yawrate %.2f %@", simd_length(m.vel), m.yaw,
                                      "\(f.act)", f.intent.speed, m.pos.y + FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch), tank.waterline, f.fear, k < pushAcc.count ? pushAcc[k] * 2 : -1, f.flow.x, f.flow.y, f.flow.z, f.target.x, f.target.y, f.target.z, f.intent.direction.x, f.intent.direction.y, f.intent.direction.z, f.faceYaw ?? -9, m.amp, m.scull.pecAmp, m.scull.ripple, m.yawRate, k < dbg.count ? dbg[k] : ""), m.pos)
                    if k < pushAcc.count { pushAcc[k] = 0 }
                }
            }
            simTime += Self.step
            stepIndex += 1
        }
        let ta = FishProfiler.now()
        defer { FishProfiler.add(.angelApply, since: ta) }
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
            if f.visit.murk < 0.6 {
                bodies.append(FishBody(position: m.pos, velocity: m.vel, forward: m.forward, radius: m.L * 0.55,
                                       threat: f.act == .chase ? 1 : 0, halfHeight: halfBL * m.L, halfWidth: 0.1 * m.L))
            }
            // tall fins part the leaves on both sides
            if lineup == nil { scene?.pushPlants(at: m.pos, radius: m.L * 0.7, velocity: m.vel) }
        }
        society?.angelfish = bodies
        if present > 0 { centroid = c / Float(present) }
    }

    static let trace = ProcessInfo.processInfo.environment["AQ_ANGEL_TRACE"] != nil

    /// Look development: each fish's act.
    public var debugActs: String { fish.map { String(describing: $0.act) }.joined(separator: ",") }

    /// Look development: one fish's motion state (speed cm/s, drive, tail amplitude, beat Hz, yaw rate, bend, x, y, z).
    public func debugState(_ i: Int) -> [Float] {
        guard fish.indices.contains(i) else { return [] }
        let m = fish[i].motor
        let fu = m.scull.finUniform, vu = m.scull.ventUniform
        return [simd_dot(m.vel, m.forward), m.drive, m.amp, m.freq, m.yawRate, m.bend, m.pos.x, m.pos.y, m.pos.z,
                fu.x, fu.y, fu.z, fu.w, vu.x, vu.y, vu.z, vu.w, m.pecR, m.pecL, m.pitch, Float(fish[i].act.rawValue)]
    }

    private func b2(_ c: Bool) -> Float { c ? 2 : 0 }

    private func constrain(_ m: inout FishMotor) {
        let half = m.L * 0.55
        let xMax = tank.width / 2 - half
        // (fish fix 2: and its own lower half height, fins included, plus a centimetre: nothing of it in the gravel)
        let floor = (sandHeight?(m.pos.x, m.pos.z) ?? 3) + max(m.L * 0.7, 1 + FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch))
        // round 3: the top few centimetres of its band and the front glass are out of bounds (at 1.8x the pair kept
        // ending pinned against the surface or the glass, filling the top of the picture)
        // (fish fix: and never a fin tip through the surface; a rising fish eases off before it)
        let top = min(tank.waterline - 1 - FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch), species.depthBand.upperBound - 3)
        if m.vel.y > 0 && top - m.pos.y < 1.5 * m.L { m.vel.y = min(m.vel.y, max(0, top - m.pos.y) * 1.2) }
        func clampAxis(_ v: inout Float, _ lo: Float, _ hi: Float, _ vel: inout Float) {
            if v < lo { v = lo; if vel < 0 { vel = 0 } }
            if v > hi { v = hi; if vel > 0 { vel = 0 } }
        }
        clampAxis(&m.pos.x, -xMax, xMax, &m.vel.x)
        clampAxis(&m.pos.z, max(-tank.depth + half * 0.5, backLimit ?? -1000), -m.L * 0.85, &m.vel.z)
        clampAxis(&m.pos.y, floor, top, &m.vel.y)
    }

    // MARK: brain

    private func pickSpot(near: SIMD3<Float>?, avoid: SIMD3<Float>?) -> SIMD3<Float> {
        let band = species.depthBand
        for attempt in 0..<30 {
            var g: SIMD3<Float>
            if !tallCover.isEmpty && rng.unit() < 0.3 {
                // in front of / among the tall stems, a little out from them
                // the central stem groups (the side thickets are for hiding)
                let central = tallCover.filter { abs($0.position.x) < 45 }
                let pool = central.isEmpty ? tallCover : central
                let c = pool[Int(rng.unit() * Float(pool.count)) % pool.count]
                g = SIMD3(c.position.x + rng.range(-6, 6), rng.range(max(band.lowerBound + 4, c.position.y + 8), min(band.upperBound - 4, c.position.y + 30)),
                          c.position.z + rng.range(14, 22))
            } else {
                // open mid-water, mostly the middle of the tank and the front half
                // round 3: the back two thirds of the 55 cm (at 1.8x a front-glass angelfish fills the picture)
                g = SIMD3(rng.range(-tank.width / 2 + 24, tank.width / 2 - 24) * 0.8, rng.range(band.lowerBound + 4, band.upperBound - 6),
                          rng.range(-46, -20))
            }
            g.z = min(-16, max(-tank.depth + 10, g.z))
            if let bl = backLimit { g.z = max(g.z, bl + 3) }
            if let ob = obstacle, ob(g) < 9 + species.lengthCM / species.sizeScale * (K - 1) { continue }
            if let s = sleeveNear(g, within: 14) { _ = s; continue }
            if FishSociety.artRuleStrict, FishSociety.artExit(g, radius: 0.5 * species.lengthCM, obstacles: field.moving(), margin: 6) != nil && attempt < 28 { continue }
            // round 3: its own half of the picture
            if attempt < 26 && FishSociety.intoAngelHalf(g.x, at: simTime) < 20 { continue }
            if let n = near, simd_length(g - n) > 55 && attempt < 20 { continue }
            if let a = avoid, simd_length(g - a) < 25 && attempt < 25 { continue }
            // not where the puffer is on the TV (they would overlap for the whole glide there)
            if attempt < 25, let pf = society?.puffers.first,
               simd_length(FishSociety.screen(g) - FishSociety.screen(pf.position)) < pf.radius + species.lengthCM * 0.6 + 14 { continue }
            return g
        }
        return start
    }

    private func think(_ dt: Float) {
        let t = Float(simTime)
        field.refreshStems()
        socialLife(dt)
        for i in fish.indices {
            var f = fish[i]
            let me = f.motor
            let L = me.L
            if let ff = flowField { f.flow = ff.flow(at: me.pos, time: simTime) }
            let partner = fish.count > 1 ? fish[(i + 1) % fish.count].motor : nil
            let leader = i == 0
            f.actLeft -= dt
            // (fish fix: a splash or a landing album is a short scare; only a knock keeps it in cover for long)
            f.fear *= exp(-dt / (f.tapHide ? 14 : 7))
            FishPanic.murkStep(&f.hideMurk, hiding: f.tapHide, inMurk: f.hideInMurk, atBack: me.pos.z < -tank.depth + 0.8 * L + 10, dt: dt)
            f.yawnWait -= dt
            if f.yawnWait <= 0 {
                f.yawnWait = rng.range(70, 240)
                if f.act == .hover || f.act == .face { f.motor.yawn() }
            }
            var it = FishIntent()
            it.gait = .scull
            // the slow tilt of a hovering angelfish
            f.motor.scull.pitchBias = 0.16 * (AQNoise.fbm(t * 0.07, 3.1, octaves: 2, seed: f.tiltSeed) - 0.5) * 2
            switch f.act {
            case .flee:
                let to = f.cover - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = f.tapHide ? min(3.4 * L, simd_length(to) * 1.5 + 0.3 * L) : min(2.2 * L, simd_length(to) * 0.8 + 0.3 * L)
                it.urgency = f.tapHide ? 1 : 0.8
                // a bolting fish darts again (a few real tail beats) until it is there, as it would
                if f.tapHide && simd_length(to) > 8 && stepIndex % 48 == 0 { f.motor.scull.dartRequest = 0.8 }
                if f.tapHide, let b = f.bolt, !b.done { it.speed = 4 * L }
                if simd_length(to) < 6 || f.actLeft <= 0 {
                    f.act = .hide
                    // angelfish are shy: they stay in the stems after the tetras are back out (but not for ever)
                    // (fish fix: after a splash it was 8 to 13 s and then a long peek-and-creep; the four big fish all
                    // sat out the first half of every song after the album landed)
                    f.actLeft = f.tapHide ? rng.range(8, 13) * (0.6 + 0.5 * f.fear) : rng.range(2.5, 5) * (0.6 + 0.5 * f.fear)
                }
            case .hide:
                // tucked into the stems, facing out (toward the front glass), barely moving
                let to = f.cover - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = min(0.25 * L, simd_length(to) * 0.3)
                f.faceYaw = (me.pos.x > 0 ? Float.pi * 0.85 : Float.pi * 0.15) + (i == 0 ? 0.2 : -0.45) * (me.pos.x > 0 ? 1 : -1)   // three-quarter toward the open water (motion 3: each its own)
                f.motor.scull.pitchBias -= 0.06
                // round 5: after a knock it stays until the shared fright clock lets it out (then the usual peek and creep)
                if f.tapHide {
                    if scene?.isFrightened(id: fid(i), boldness: AquariumScene.boldness(id: fid(i)), at: simTime) ?? false { f.actLeft = max(f.actLeft, 1) }
                    else { f.tapHide = false; f.bolt = nil; f.actLeft = 0 }
                }
                if f.actLeft <= 0 {
                    f.act = .peek
                    f.actLeft = rng.range(1.5, 3.5)
                    f.target = f.cover + simd_normalize(f.home - f.cover + SIMD3(0, 1e-3, 0)) * min(12, simd_length(f.home - f.cover))
                }
            case .peek:
                // a few centimetres out of the cover, hovering, looking
                let to = f.target - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = min(0.3 * L, simd_length(to) * 0.4)
                f.faceYaw = atan2(-(f.home - me.pos).z, (f.home - me.pos).x)
                if f.actLeft <= 0 {
                    if rng.unit() < 0.22 * (0.4 + f.fear) {
                        f.act = .hide; f.actLeft = rng.range(2.5, 4.5)    // not yet: back into the plants
                        f.faceYaw = nil
                    } else {
                        f.act = .creep; f.actLeft = rng.range(3, 6)
                        let step = f.home - me.pos
                        f.target = me.pos + step * min(1, 20 * K / max(1, simd_length(step)))
                    }
                }
            case .creep:
                // the cautious return: short, slow legs with pauses
                let to = f.target - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = min(0.4 * L, simd_length(to) * 0.35)
                f.faceYaw = nil
                if simd_length(to) < 3 * K || f.actLeft <= 0 {
                    if simd_length(f.home - me.pos) < 12 * K || f.fear < 0.4 {
                        f.act = .hover; f.actLeft = rng.range(3, 6); f.target = me.pos
                    } else {
                        f.act = .peek; f.actLeft = rng.range(0.8, 2)
                        f.target = me.pos
                    }
                }
            case .chase:
                // off its patch with that tetra: a short rush with a few real tail beats, then back
                let to = f.chaseTarget - me.pos
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                it.speed = 1.6 * L
                it.urgency = 0.6
                f.faceYaw = nil
                if f.actLeft <= 0 || simd_length(to) < 0.4 * L {
                    f.act = .glide; f.actLeft = rng.range(5, 9); f.target = f.home
                }
            case .posture:
                // the pair square up: side by side, a body length apart, facing each other at an angle, fins
                // spread, nodding head down and shimmying (the roll twitches); then they part
                if let p = partner {
                    let d = p.pos - me.pos
                    f.faceYaw = atan2(-d.z, d.x) + (i == 0 ? 0.5 : -0.5)
                    let dist = simd_length(d)
                    it.direction = simd_normalize(d + SIMD3(0, 1e-3, 0)) * (dist > 1.4 * L ? 1 : -1)
                    it.speed = min(0.3 * L, abs(dist - 1.2 * L) * 0.4)
                    f.motor.scull.pitchBias += -0.12 - 0.1 * max(0, sin(t * 2.4 + Float(i) * 1.7))
                    f.motor.rollBias = 0.1 * sin(t * 11 + Float(i) * 2) * max(0, sin(t * 1.3 + Float(i)))
                }
                if f.actLeft <= 0 { f.act = .hover; f.actLeft = rng.range(3, 6); f.motor.rollBias = 0; f.target = me.pos }
            case .hover, .face, .glide, .peck:
                // ---- normal life
                if f.actLeft <= 0 {
                    let r = rng.unit()
                    if leader {
                        if f.act == .glide || f.act == .peck {
                            f.act = r < 0.45 && partner != nil ? .face : .hover
                            f.actLeft = rng.range(4, 9)
                            f.target = me.pos
                        } else if r < 0.4, let leaf = nearestLeaf(me.pos, maxDist: 70) {
                            f.act = .peck; f.leaf = leaf; f.pecks = 1 + Int(rng.unit() * 3); f.peckClock = 0; f.actLeft = 12
                        } else {
                            f.act = .glide; f.actLeft = rng.range(7, 13)
                            f.target = pickSpot(near: me.pos, avoid: nil)
                        }
                    } else {
                        if r < 0.25, let leaf = nearestLeaf(me.pos, maxDist: 45) {
                            f.act = .peck; f.leaf = leaf; f.pecks = 1 + Int(rng.unit() * 2); f.peckClock = 0; f.actLeft = 10
                        } else {
                            f.act = r < 0.55 ? .face : .hover
                            f.actLeft = rng.range(3, 7)
                        }
                    }
                }
                if !leader, let p = partner, f.act != .peck {
                    // keep loosely beside and a little behind the leader
                    let pf = p.forward
                    let sideV = simd_normalize(SIMD3(-pf.z, 0, pf.x) + SIMD3(0, 0, 1e-4))
                    var spot = p.pos + sideV * (1.3 * L) * (i % 2 == 1 ? 1 : -1) - pf * 0.5 * L + SIMD3(0, 2.5 * sin(t * 0.13 + 1), 0)
                    // round 3: at 1.8x "beside" is 30 cm; when the leader faces along the glass that side can be out
                    // through the front glass (the partner then lived pressed against it): take the other side
                    if spot.z > -0.9 * L || spot.z < -tank.depth + 0.7 * L {
                        spot = p.pos - sideV * (1.3 * L) * (i % 2 == 1 ? 1 : -1) - pf * 0.5 * L + SIMD3(0, 2.5 * sin(t * 0.13 + 1), 0)
                    }
                    spot.z = min(-0.9 * L, max(max(-tank.depth + 0.7 * L, backLimit ?? -1000), spot.z))
                    spot.y = min(species.depthBand.upperBound - 4, max(species.depthBand.lowerBound, spot.y))
                    spot.x = min(tank.width / 2 - 0.7 * L, max(-tank.width / 2 + 0.7 * L, spot.x))
                    f.target = spot
                }
                // round 3: normal life is in its own water (a glide "home" to where a fright found it could be low)
                f.target.y = max(f.target.y, species.depthBand.lowerBound + 3)
                let to = f.target - me.pos
                let dist = simd_length(to)
                it.direction = simd_normalize(to + SIMD3(0, 1e-3, 0))
                switch f.act {
                case .glide:
                    // slow start, steady glide, ease in
                    it.speed = min(species.cruiseBL * L * (0.8 + 0.4 * AQNoise.fbm(t * 0.2, 7.7, octaves: 1, seed: f.tiltSeed)), dist * 0.25)
                    f.faceYaw = nil
                    if dist < 4 { f.actLeft = min(f.actLeft, 0.01) }
                case .peck:
                    guard let leaf = f.leaf else { f.act = .hover; break }
                    let nose = me.pos + me.forward * (0.4 * L)
                    let toLeaf = leaf - nose
                    let dl = simd_length(toLeaf)
                    f.faceYaw = atan2(-toLeaf.z, toLeaf.x)
                    it.direction = simd_normalize(toLeaf + SIMD3(0, 1e-3, 0))
                    if dl > 3 {
                        it.speed = min(0.4 * L, dl * 0.3)
                        f.motor.scull.pitchBias += max(-0.3, min(0.3, toLeaf.y / max(dl, 1) * 0.5))
                    } else {
                        // the peck: a quick nudge in and back, mouth open
                        f.peckClock += dt
                        let ph = f.peckClock.truncatingRemainder(dividingBy: 1.4)
                        if ph < 0.25 { it.speed = 0.9 * L; f.motor.scull.gape = 1 }
                        else { it.direction = -it.direction; it.speed = ph < 0.6 ? 0.25 * L : 0 }
                        if f.peckClock > 1.4 * Float(f.pecks) { f.act = .hover; f.actLeft = rng.range(3, 6); f.leaf = nil; f.target = me.pos }
                    }
                case .face:
                    it.speed = leader ? min(0.15 * L, dist * 0.2) : min(0.5 * L, dist * 0.22)
                    if let p = partner { let d = p.pos - me.pos; f.faceYaw = atan2(-d.z, d.x) }
                default:   // hover: hold station, heading drifting slowly
                    it.speed = leader ? min(0.12 * L, dist * 0.2) : min(0.5 * L, dist * 0.22)
                    if dist < 1.5 * L {
                        // the heading wanders slowly while it holds station
                        let drift = (AQNoise.fbm(t * 0.06, 1.7, octaves: 2, seed: f.tiltSeed &+ 3) - 0.5) * 2
                        f.faceYaw = aqWrap((f.faceYaw ?? me.yaw) + drift * 0.3 * dt)
                    } else {
                        f.faceYaw = nil
                    }
                }
                // an occasional quick dart, then a glide back
                f.dartWait -= dt
                if f.dartWait <= 0 && f.act != .peck {
                    f.dartWait = rng.range(18, 40)
                    f.motor.scull.dartRequest = rng.range(0.35, 0.7)
                    let turn = (rng.unit() < 0.5 ? 1 : -1) * rng.range(0.4, 1.2)
                    let fw = me.forward
                    let cs = cos(turn), sn = sin(turn)
                    let dir = simd_normalize(SIMD3(fw.x * cs + fw.z * sn, rng.range(-0.15, 0.15), -fw.x * sn + fw.z * cs) + avoid(me) * 0.6)
                    it.direction = dir
                    it.speed = 1.8 * L
                    f.faceYaw = nil
                    if leader { f.act = .glide; f.actLeft = rng.range(5, 9); f.target = pickSpot(near: me.pos + dir * 25, avoid: nil) }
                }
            }
            // glass, floor, surface; then wood, rock and sleeves (slide along them, never through); the depth band
            var push = avoid(me)
            var social = SIMD3<Float>.zero
            // the puffer gets room (a lot of it when it has puffed up); round 4 integration: the discus too
            for b in (society?.puffers ?? []) + (society?.bigSchools().map { var d = $0; d.radius *= 1.25; return d } ?? []) {
                let off = me.pos - b.position
                let d = simd_length(off)
                let R = b.radius * 1.3 + 0.9 * L + b.threat * b.radius
                if d < R && d > 1e-3 { social += off / d * pow(1 - d / R, 1.5) * (1.5 + 2 * b.threat) }
                // and on the TV: drift up or aside out of its screen disc (whatever the depth between them)
                // round 3: mostly sideways (an upward push pinned the pair against the surface above a high puffer)
                var sp = FishSociety.screenPush(me.pos, 0.5 * L, from: b.position, b.radius, margin: 8) * 3
                if me.pos.y > species.depthBand.upperBound - 8 { sp.y = min(sp.y, 0) }
                if abs(sp.x) < 0.3 * abs(sp.y) && simd_length(sp) > 1e-3 { sp.x += (me.pos.x > b.position.x ? 1 : -1) * 0.5 * abs(sp.y) }
                // and never into a side wall: turn the push toward the middle when near one
                if abs(me.pos.x) > tank.width / 2 - 1.3 * L && sp.x * me.pos.x > 0 { sp.x = -sp.x }
                social += sp
            }
            // fish fix: room for the puffer and the discus shapes the way, it no longer cancels it. Uncapped, these
            // pushes (up to 3x the screen overlap) outweighed a creep or a glide at 0.4 body lengths a second, and
            // the angelfish rowed against them on the spot for 10 to 20 s, the discus pair held still beside it.
            let wantMag = max(0.2, it.speed / max(L, 1e-3))
            let sl = simd_length(social), cap = max(0.3, 0.7 * wantMag) + b2(f.act == .flee || f.act == .hide)
            if sl > cap { social *= cap / sl }
            push += social
            // round 3: drift back into its own half of the picture (the halves swap every few minutes)
            let into = FishSociety.intoAngelHalf(me.pos.x, at: simTime)
            if into < 18 && f.act != .flee && f.act != .hide { push.x += FishSociety.angelSide(at: simTime) * min(1, (18 - into) / 20) * 1.6 }
            // round 3, the deadlock breaker: on the puffer's screen disc for 3 s whatever the rules above did (both
            // pinned, a hiding place behind it): it leaves for a spot in its own half, away from the puffer
            if let pf = society?.puffers.first {
                let d = simd_length(FishSociety.screen(me.pos) - FishSociety.screen(pf.position))
                if d < 0.5 * L + pf.radius + 4 { f.crowd += dt } else { f.crowd = max(0, f.crowd - dt) }
                if f.crowd > 3 && f.act != .flee {
                    f.crowd = -6
                    let far = SIMD3<Float>(FishSociety.angelSide(at: simTime) * rng.range(30, 50), rng.range(46, 58), rng.range(-42, -24))
                    f.target = pickSpot(near: far, avoid: pf.position)
                    f.act = .glide; f.actLeft = rng.range(6, 10); f.faceYaw = nil; f.leaf = nil
                    f.home = f.target
                    f.motor.scull.dartRequest = 0.35
                    it.direction = simd_normalize(f.target - me.pos + SIMD3(0, 1e-3, 0)); it.speed = 0.9 * L
                }
            }
            // round 3, give way: an angelfish whose screen disc meets the puffer's swims out of it at once (up or
            // aside), whatever it was doing short of a flight; the hard rule, the pushes above only shape it
            if f.act != .flee, let pf = society?.puffers.first,
               let out = FishSociety.giveWay(me.pos, 0.5 * L, from: pf.position, pf.radius * 0.95, margin: 4,
                                             prefer: me.pos.y > species.depthBand.upperBound - 10 ? -0.2 : 0.3,
                                             halfWidth: tank.width / 2) {
                var o = out
                o.y = min(o.y, species.depthBand.upperBound - 6)
                // flattened by the ceiling: sideways, away from the puffer, toward the middle of its half
                if simd_length(o - me.pos) < 0.4 * L {
                    let away: Float = me.pos.x >= pf.position.x ? 1 : -1
                    o.x = me.pos.x + away * 0.9 * L
                    if abs(o.x) > tank.width / 2 - 0.8 * L { o.x = me.pos.x - away * 0.9 * L }
                }
                it.direction = simd_normalize(o - me.pos + SIMD3(0, 1e-3, 0))
                it.speed = max(it.speed, 0.7 * L)
                f.faceYaw = nil
                if f.act == .peck || f.act == .face || f.act == .posture { f.act = .hover; f.actLeft = rng.range(2, 4); f.leaf = nil }
                if f.act == .hover || f.act == .glide { f.target = o }
                if f.act == .hide || f.act == .peek { f.cover = o }
            }
            // round 3, the album rule: out of the cover art's way (up, or past an edge), whatever it was doing
            var artOn = false
            if f.act != .flee, !FishSociety.mayLinger(simTime, salt: 11 + i), let ex = FishSociety.artExit(me.pos, radius: 0.5 * L, obstacles: field.moving(), ceiling: species.depthBand.upperBound - 3, halfWidth: tank.width / 2 - 0.6 * L) {
                artOn = true
                it.direction = simd_normalize(it.direction * 0.3 + ex.dir)
                it.speed = max(it.speed, 0.6 * L)
                f.faceYaw = nil
                if f.act == .hover || f.act == .glide { f.target = me.pos + ex.dir * (ex.depth + 6) }
                if f.act == .hide || f.act == .peek { f.cover = me.pos + ex.dir * (ex.depth + 6) }
                if f.act == .peck || f.act == .face || f.act == .posture { f.act = .hover; f.actLeft = rng.range(2, 4); f.leaf = nil; f.target = me.pos + ex.dir * (ex.depth + 6) }
            }
            // round 5: a fish bolting to cover, or holding there, ignores the territory pushes and the detours (the walls
            // still push; wood and rock stop it in `field.resolve`): they drove it out of its cover across the tank
            let bolting = f.tapHide && (f.act == .flee || f.act == .hide)
            if bolting { push = avoid(me) }
            var want = it.direction * max(0.2, it.speed / max(L, 1e-3)) + push
            if !bolting {
                want = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: want, length: L,
                                   radius: L * 0.42, range: 0.8 * L, side: i % 2 == 0 ? 1 : -1, fallingRange: 30)
                // fish fix: by the glass the stem steering may turn it back into the pane (against its goal and the wall
                // push alike): an angelfish sat against the end glass for 10 to 20 s rowing into it. Nothing of the
                // steered wish points into a pane within a body and a half of it; with nothing left, the way to its goal.
                let hw = tank.width / 2
                if abs(me.pos.x) > hw - 0.8 * L && want.x * me.pos.x > 0 { want.x = 0 }
                if me.pos.z < -tank.depth + 0.8 * L && want.z < 0 { want.z = 0 }
                if me.pos.z > -0.8 * L && want.z > 0 { want.z = 0 }
                // and it keeps at least a little way on toward where it is going (the steering may turn it aside, never
                // straight back against its own wish: the stems ahead had sent it back into the end glass)
                let dd = simd_length(it.direction) > 1e-4 ? simd_normalize(it.direction) : me.forward
                let along = simd_dot(want, dd), need = 0.2 * max(0.2, it.speed / max(L, 1e-3))
                if along < need && f.act != .flee { want += dd * (need - along) }
            }
            let bent = simd_length(want - it.direction * max(0.2, it.speed / max(L, 1e-3)))
            if AQMotionLog.on && i < dbg.count {
                dbg[i] = String(format: "art %d pre (%.2f %.2f %.2f) push (%.2f %.2f %.2f) want (%.2f %.2f %.2f)", artOn ? 1 : 0, it.direction.x, it.direction.y, it.direction.z, push.x, push.y, push.z, want.x, want.y, want.z)
            }
            // fish fix 2: never held end-on to the room (nose or tail to the glass, a sliver with fins) for more than a few
            // seconds while it hardly moves: it turns side-on and moves off along the glass toward where it was going
            if abs(sin(me.yaw)) > 0.8 && simd_length(me.vel) < 0.1 * L && f.act != .flee { f.endOnT += dt } else { f.endOnT = max(0, f.endOnT - 2 * dt) }
            if f.endOnT > 2 {
                let sx: Float = abs(it.direction.x) > 0.05 ? (it.direction.x > 0 ? 1 : -1) : (me.pos.x > 0 ? -1 : 1)
                want = SIMD3(sx, 0, -0.15) * max(0.6, it.speed / max(L, 1e-3))
                it.speed = max(it.speed, 0.6 * L)
                f.faceYaw = nil
                if f.endOnT > 5 { f.endOnT = 0 }
            }
            if bent > 1e-4 || f.endOnT > 2 {
                it.direction = simd_normalize(want + SIMD3(0, 1e-5, 0))
                if it.speed < 0.25 * L { it.speed = max(it.speed, 0.25 * L * min(1, bent)) }
            }
            if Self.trace && i == 0 && stepIndex % 240 == 0 {
                let d0 = it.direction
                print(String(format: "angeltrace t=%.0f %@ pos %.0f %.0f %.0f tgt %.0f %.0f %.0f push %.2f %.2f %.2f want %.2f %.2f %.2f dir0 %.2f %.2f %.2f sp %.1f", simTime, String(describing: f.act), me.pos.x, me.pos.y, me.pos.z, f.target.x, f.target.y, f.target.z, push.x, push.y, push.z, want.x, want.y, want.z, d0.x, d0.y, d0.z, it.speed))
            }
            if me.pos.y < species.depthBand.lowerBound { it.direction.y += 0.3 }
            if me.pos.y > species.depthBand.upperBound { it.direction.y -= 0.3 }
            // round 3: the filter's circulation runs up the front glass; a hovering 1.8x angelfish crept with it to
            // the top front corner of its water. Out of the top six centimetres of its band and off the front glass.
            if f.act != .flee {
                let L = me.L
                if me.pos.y > species.depthBand.upperBound - 6 { it.direction.y -= 0.35 * min(1, (me.pos.y - species.depthBand.upperBound + 6) / 4); it.speed = max(it.speed, 0.2 * L) }
                if me.pos.z > -1.0 * L { it.direction.z -= 0.5 * min(1, (me.pos.z + 1.0 * L) / (0.4 * L)); it.speed = max(it.speed, 0.2 * L) }
            }
            if f.motor.scull.dart > 0 { it.urgency = max(it.urgency, 0.6) }
            // round 4: the net. Out of its way early, at a dart if it is close (its own cover comes from react(to:))
            if let na = FishNetWatch.turnAway(scene, position: me.pos, length: L) {
                it.direction = simd_normalize(it.direction * (1 - na.urgency) + na.dir * (0.5 + na.urgency))
                it.speed = max(it.speed, (0.6 + 1.6 * na.urgency) * L)
                it.urgency = max(it.urgency, na.urgency)
                if na.urgency > 0.5 && f.motor.scull.dart <= 0 { f.motor.scull.dartRequest = max(f.motor.scull.dartRequest, 0.7) }
                f.faceYaw = nil
            }
            // round 4: on its way out into the murk at the back, or in from it (AquariumPopulation)
            if let vs = f.visit.steer(position: me.pos, dt: dt, backZ: -tank.depth, cruiseBL: 0.55) {
                let w = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: vs.dir, length: L,
                                    radius: L * 0.42, range: 0.8 * L, side: i % 2 == 0 ? 1 : -1, fallingRange: 30)
                it.direction = simd_normalize(vs.dir * 0.6 + simd_normalize(w + SIMD3(0, 1e-5, 0)) * 0.4)
                it.speed = vs.speedBL * L
                f.faceYaw = nil; f.leaf = nil
                if f.act == .peck || f.act == .face || f.act == .posture || f.act == .chase { f.act = .glide; f.actLeft = 3 }
                f.target = me.pos + it.direction * 10
            }
            // round 4: night (fishActivity under 0.5): slow, low, nearly still unless frightened
            if let act = scene?.fishActivity, act < 0.6, f.fear < 0.3, f.act != .flee {
                let k = max(0, min(1, (0.6 - act) / 0.35))
                it.speed *= 0.3 + 0.7 * act
                if me.pos.y > tank.waterline * 0.4 { it.direction.y -= 0.35 * k }
            }
            // motion 3: at the back limit a wish into it is turned along it (the motion log had a fleeing angel at z -38.0 for
            // seconds, rowing into the limit at 0.3 to 1 cm/s with the clamp holding it: "hangs almost motionless")
            if let bl = backLimit, me.pos.z < bl + 0.6 * L, it.direction.z < 0 {
                let k = min(1, (bl + 0.6 * L - me.pos.z) / (0.6 * L))
                it.direction.z *= 1 - k
                if simd_length(SIMD2(it.direction.x, it.direction.z)) < 0.3 { it.direction.x += me.pos.x > 0 ? -0.5 : 0.5 }
            }
            if simd_length(it.direction) < 1e-4 { it.direction = me.forward }
            it.direction = simd_normalize(it.direction)
            f.intent = it
            fish[i] = f
        }
    }

    /// Between the two of them and the tetras: now and then the pair posture to each other; a fish with a
    /// tetra hanging about in front of it for a while chases it off.
    private func socialLife(_ dt: Float) {
        let calmActs: Set<Act> = [.hover, .face, .glide]
        postureWait -= dt
        if fish.count >= 2 && postureWait <= 0 {
            postureWait = rng.range(45, 120)
            let a = fish[0], b = fish[1]
            if calmActs.contains(a.act) && calmActs.contains(b.act) && a.fear < 0.1 && b.fear < 0.1
                && simd_length(a.motor.pos - b.motor.pos) < 3.5 * a.motor.L {
                let dur = rng.range(3, 5.5)
                for i in 0..<2 { fish[i].act = .posture; fish[i].actLeft = dur; fish[i].faceYaw = nil }
            }
        }
        // (round 4: any small fish loitering in front of it, the community species too)
        let tetras = (society?.tetras ?? []) + (society?.schools.filter { !FishSociety.bigSchoolIDs.contains($0.key) }.sorted { $0.key < $1.key }.flatMap { $0.value } ?? [])
        guard !tetras.isEmpty else { return }
        for i in fish.indices {
            let m = fish[i].motor
            guard calmActs.contains(fish[i].act), fish[i].fear < 0.1 else { fish[i].loiter = min(0, fish[i].loiter); continue }
            var near: FishBody?, nd = 1.8 * m.L
            for b in tetras {
                let off = b.position - m.pos
                let d = simd_length(off)
                if d < nd && simd_dot(off, m.forward) > 0.3 * d { nd = d; near = b }
            }
            if let b = near {
                fish[i].loiter += dt
                if fish[i].loiter > 2.2 && rng.unit() < dt * 0.6 {
                    fish[i].act = .chase
                    fish[i].actLeft = 1.4 * species.timeScale
                    fish[i].home = m.pos
                    fish[i].chaseTarget = b.position + b.velocity * 0.4 + simd_normalize(b.position - m.pos + SIMD3(0, 1e-3, 0)) * m.L * 0.6
                    fish[i].motor.scull.dartRequest = 0.45
                    fish[i].faceYaw = nil
                    fish[i].loiter = -10     // not again straight away
                    society?.nip(at: b.position, time: simTime)   // round 4: the one it charges bolts
                }
            } else {
                fish[i].loiter = fish[i].loiter > 0 ? max(0, fish[i].loiter - dt) : fish[i].loiter + dt
            }
        }
    }

    private func nearestLeaf(_ p: SIMD3<Float>, maxDist: Float) -> SIMD3<Float>? {
        var best: SIMD3<Float>?, bd = maxDist
        for (k, l) in leaves.enumerated() where abs(l.x) < 56 && FishSociety.intoAngelHalf(l.x, at: simTime) > 18 {
            // a leaf a little above the cover point's base, offset by its index so the pair do not share one
            // a leaf on the front of the clump, in its upper half
            var q = l + SIMD3(Float(k % 3) - 1, 10 + Float((k * 7) % 17), 11)
            q.z = min(q.z, -0.9 * species.lengthCM)   // round 3: not a leaf against the front glass
            q.y = min(q.y, species.depthBand.upperBound - 4)
            let d = simd_length(q - p)
            if d < bd { bd = d; best = q }
        }
        return best
    }

    /// A sleeve (resting or falling) within `within` cm of p, if any.
    private func sleeveNear(_ p: SIMD3<Float>, within: Float) -> AquariumMovingObstacle? {
        field.moving().first { $0.distance(to: p) < within + ($0.falling ? 20 : 0) }
    }

    /// Look-ahead push off the glass, floor and surface (wood, rock and sleeves: `field`).
    private func avoid(_ m: FishMotor) -> SIMD3<Float> {
        let ahead = m.pos + m.forward * (0.8 * m.L + max(0, simd_dot(m.vel, m.forward)) * 0.8)
        var push = SIMD3<Float>.zero
        // round 3: the front margin grows with the fish (a 23 cm angelfish at the glass fills the picture)
        let mx: Float = 12, mf: Float = max(6, 0.75 * m.L), mb: Float = 9
        let hx = tank.width / 2
        if ahead.x > hx - mx { push.x -= pow((ahead.x - (hx - mx)) / mx, 2) * 3 }
        if ahead.x < -hx + mx { push.x += pow(((-hx + mx) - ahead.x) / mx, 2) * 3 }
        if ahead.z > -mf { push.z -= pow((ahead.z + mf) / mf, 2) * 3 }
        if ahead.z < -tank.depth + mb { push.z += pow(((-tank.depth + mb) - ahead.z) / mb, 2) * 3 }
        let floor = (sandHeight?(ahead.x, ahead.z) ?? 3) + m.L
        if ahead.y < floor + 4 { push.y += pow((floor + 4 - ahead.y) / 6, 2) * 2 }
        let top = tank.waterline - m.L * 0.8
        if ahead.y > top { push.y -= pow((ahead.y - top) / 6, 2) * 2 }
        return push
    }
}


// MARK: - Round 4: visits (AquariumPopulation). The pair comes and goes as a pair (the community's group size).

extension AquariumAngelfishPair: AquariumVisitorGroup {
    public var visitorCount: Int { fish.count }
    public func visitState(_ i: Int) -> FishVisitState { fish[i].visit.state }
    public func beginLeaving(_ i: Int, door: SIMD3<Float>) {
        // the partner follows the leader in behind the same cover, a little deeper (the door hides a whole disc)
        fish[i].visit.bodyL = fish[i].motor.L
        fish[i].visit.leave(door: door + SIMD3(0, 0, -Float(i) * 3))
    }
    public func visitorPosition(_ i: Int) -> SIMD3<Float>? { fish[i].visit.isAway ? nil : fish[i].motor.pos }
    public var visitorLength: Float { fish.first?.motor.L ?? 19 }
    public func beginArriving(_ i: Int, door: SIMD3<Float>, toward: SIMD3<Float>) {
        // (out of sight behind the cover: placed there unseen, the partner a little deeper)
        let dd = door + SIMD3(0, 0, -Float(i) * 3)
        fish[i].visit.arrive(door: dd, toward: toward + SIMD3(Float(i) * 12 - 6, 0, 0))
        var m = fish[i].motor
        m.pos = dd
        let d = toward - dd
        m.yaw = atan2(-d.z, d.x)
        m.vel = m.forward * 0.4 * m.L
        m.pitch = 0; m.roll = 0
        fish[i].motor = m
        fish[i].act = .glide; fish[i].actLeft = 6; fish[i].target = toward; fish[i].home = toward
        fish[i].fear = 0; fish[i].pendingFlee = nil; fish[i].pendingTap = nil; fish[i].tapHide = false; fish[i].bolt = nil; fish[i].faceYaw = nil
        fish[i].shade?.set(0)
    }
    public func setAway(_ i: Int) {
        fish[i].visit.goAway()
        fish[i].node.isHidden = true
        fish[i].shade?.set(1)
    }
}
