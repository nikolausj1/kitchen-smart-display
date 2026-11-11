import Foundation
import SceneKit
import simd

// A group of fish of one species as one AquariumAnimals component, with a minimal brain:
//
// - school level: travel (toward a roaming goal), mill (loose, slow, individually busy) and pause
//   (hovering on the pectorals, occasional repositioning kicks), chosen from the seeded generator;
// - per fish: boids over the nearest few neighbours (topological, as real schools are), alignment
//   outweighing cohesion (KSK 6.7), separation, a little goal seeking and a smooth personal wander,
//   glass, floor and surface avoidance by look-ahead, and a depth preference;
// - disturbances (`react(to:)`, and any new entry in context.disturbances): each fish in reach
//   C-starts away after a short latency that grows with distance (the startle ripples through the
//   school), the school flashes, bolts, tightens and drifts back as the alarm decays.
//
// The full state machine (graze, rest, hide, peek, emerge per species) comes later; this is enough
// to judge motion. Deterministic: fixed 1/120 s steps from t = 0 (a seek backwards re-simulates).

public final class AquariumFishSchool: AquariumAnimals {
    public let node = SCNNode()
    public let species: FishSpecies
    /// Optional signed distance to the hardscape (cm, positive outside), for avoidance.
    public var obstacle: ((SIMD3<Float>) -> Float)?
    /// Where the school is (centroid of the fish, true cm). For look development framing.
    public private(set) var centroid = SIMD3<Float>(0, 35, -25)
    /// Look development: pin fish i at lineup[i], facing right (side on to the camera), swimming in
    /// place at cruising speed (a treadmill), so methods can be compared side by side.
    public var lineup: [SIMD3<Float>]? { didSet { reset() } }
    /// Look development: the gait the line-up swims with.
    public var lineupGait: FishGait = .steady
    /// Look development: the heading of the line-up (0 = facing right, side on).
    public var lineupYaw: Float = 0 { didSet { reset() } }

    enum Mode { case travel, mill, pause }

    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let id: Int
        let personal: Float          // speed personality
        var pendingStartle: (time: Double, away: Float, strength: Float)?
        var intent = FishIntent()
        /// An individual dart: a quick turn and burst to a new spot, then back to the school.
        var dartLeft: Float = 0
        var dartWait: Float = 4
        var dartDir = SIMD3<Float>(1, 0, 0)
        /// Personal fright (0...1) and how fast it fades (s): bold fish rejoin first, shy ones last,
        /// so the school comes back strung out rather than all at once.
        var fear: Float = 0
        var fearTau: Float = 10
        /// Which way it turns when it meets a surface head-on.
        var side: Float = 1
    }

    private let templates: [FishTemplate]
    private let tank: AquariumTankSpec
    private let baseRandom: AquariumRandom
    private let count: Int
    private let start: SIMD3<Float>
    private var fish: [Fish] = []
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private var mode: Mode = .mill
    private var modeLeft: Float = 8
    private var goal = SIMD3<Float>(0, 35, -25)
    private var goalAge: Float = 0
    private var alarm: Float = 0
    private var alarmPoint = SIMD3<Float>.zero
    private var seenDisturbances: Set<String> = []
    private var external: [AquariumDisturbance] = []
    private var sandHeight: ((Float, Float) -> Float)?
    private let field: FishObstacleField
    /// Where the school shelters while frightened (away from the disturbance, low and back).
    private var refuge = SIMD3<Float>(0, 25, -40)
    /// Where the last scare was: once calm, the school drifts back to look.
    private var curiosity: SIMD3<Float>?

    public static let step: Double = 1.0 / 120.0

    /// - Parameters:
    ///   - methods: the build method per fish, cycled (one entry for a uniform school; several for a line-up).
    ///   - center: where the school starts (true cm).
    public init?(scene: AquariumScene, species: FishSpecies = .cardinalTetra, methods: [FishMethod], count: Int = 25,
                 center: SIMD3<Float> = SIMD3(0, 34, -24), label: String = "fish.tetra") {
        self.species = species
        self.tank = scene.tank
        self.count = count
        self.start = center
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        var t = [FishTemplate]()
        for m in methods { guard let tp = FishTemplate.make(species, method: m, scene: scene) else { return nil }; t.append(tp) }
        templates = t
        field = FishObstacleField(scene: scene)
        if let hs = scene.hardscape { obstacle = { hs.distance(to: $0) } }
        node.name = label
        reset()
    }

    private func reset() {
        for f in fish { f.node.removeFromParentNode() }
        fish.removeAll()
        rng = baseRandom
        simTime = 0; stepIndex = 0
        mode = .mill; modeLeft = rng.range(6, 12)
        // look development: AQ_FISH_MODE=travel|mill|pause holds the school in one mode
        switch ProcessInfo.processInfo.environment["AQ_FISH_MODE"] {
        case "travel": mode = .travel; modeLeft = 1e9
        case "mill": mode = .mill; modeLeft = 1e9
        case "pause": mode = .pause; modeLeft = 1e9
        default: break
        }
        goal = start; goalAge = 0; alarm = 0; curiosity = nil
        seenDisturbances.removeAll()
        let heading = rng.range(-Float.pi, Float.pi)
        for i in 0..<count {
            let tp = templates[i % templates.count]
            let L = species.lengthCM * max(0.8, 1 + species.lengthSpread * rng.gauss())
            var p = start + SIMD3(rng.gauss() * 7, rng.gauss() * 3, rng.gauss() * 5)
            p.z = min(-3, max(-tank.depth + 3, p.z))
            var yaw0 = heading + rng.gauss() * 0.35
            if let lu = lineup, i < lu.count { p = lu[i]; yaw0 = lineupYaw }
            let (n, g) = tp.instance(lengthCM: L)
            node.addChildNode(n)
            let m = FishMotor(species: species, length: L, position: p, yaw: yaw0, rng: rng.fork("fish\(i)"))
            var f = Fish(motor: m, node: n, geometry: g, id: i, personal: 0.85 + 0.3 * rng.unit())
            f.dartWait = rng.range(2, 14)
            f.fearTau = rng.range(4.5, 13)
            f.side = rng.unit() < 0.5 ? 1 : -1
            fish.append(f)
        }
        // categories: the parent was marked reflected when attached; keep new children in step
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
    }

    // MARK: disturbances

    /// Startle the school: each fish in reach C-starts away after a latency that grows with its
    /// distance, the school's alarm rises and decays over tens of seconds.
    public func react(to d: AquariumDisturbance) {
        let reach = 25 + 60 * d.strength
        var any = false
        for i in fish.indices {
            let m = fish[i].motor
            let r = simd_length(m.pos - d.position)
            if r > reach { continue }
            any = true
            let k = 1 - r / reach
            // latency: a Mauthner reflex is fast; neighbours copy the movement a beat later
            let lat = Double(0.012 + 0.03 * rng.unit() + r / 320)
            var away = d.position - m.pos
            away = SIMD3(-away.x, 0, -away.z)
            if simd_length(away) < 1e-3 { away = SIMD3(cos(m.yaw), 0, -sin(m.yaw)) }
            var yawAway = atan2(-away.z, away.x) + rng.gauss() * 0.45
            // keep off the glass: if fleeing would hit a wall, curve along it
            let probe = m.pos + SIMD3(cos(yawAway), 0, -sin(yawAway)) * 15
            if abs(probe.x) > tank.width / 2 - 4 || probe.z > -3 || probe.z < -tank.depth + 3 { yawAway += (rng.unit() < 0.5 ? 1 : -1) * 1.2 }
            fish[i].pendingStartle = (d.time + lat, yawAway, max(0.35, min(1, d.strength * (0.5 + k))))
            fish[i].fear = max(fish[i].fear, min(1, d.strength * (0.6 + 0.6 * k)))
        }
        if any && d.strength >= alarm * 0.5 {
            alarm = max(alarm, min(1, d.strength * 1.1))
            alarmPoint = d.position
            // shelter on the far side of the tank from the scare, low, toward the back plants
            let farX: Float = d.position.x > 0 ? -1 : 1
            var r = SIMD3<Float>(farX * rng.range(28, 48), max(species.depthBand.lowerBound + 2, 18), rng.range(-40, -30))
            if let ob = obstacle { for _ in 0..<8 where ob(r) < 10 { r.z += 3; r.y += 2 } }
            refuge = r
            curiosity = SIMD3(d.position.x, min(d.position.y, 30), max(-30, min(-12, d.position.z + 6)))
            goal = refuge; goalAge = 0
        }
    }

    // MARK: update

    public func update(context: AquariumContext) {
        sandHeight = context.sandHeight
        if context.time + 1e-6 < simTime { reset() }
        // pick up new disturbances from the scene (the sleeve raises them)
        for d in context.disturbances {
            let key = String(format: "%.4f:%.2f:%.2f:%.2f", d.time, d.position.x, d.position.y, d.position.z)
            if !seenDisturbances.contains(key) { seenDisturbances.insert(key); external.append(d) }
        }
        let h = Float(Self.step)
        while simTime + Self.step <= context.time + 1e-7 {
            // deliver disturbances at their own time (deterministic regardless of frame rate)
            if !external.isEmpty {
                external.sort { $0.time < $1.time }
                while let d = external.first, d.time <= simTime + Self.step { external.removeFirst(); react(to: d) }
            }
            if stepIndex % 4 == 0 { think(Float(Self.step * 4)) }
            for i in fish.indices {
                if let p = fish[i].pendingStartle, p.time <= simTime {
                    fish[i].motor.startle(awayYaw: p.away, strength: p.strength)
                    fish[i].pendingStartle = nil
                }
                let flow = context.flow.flow(at: fish[i].motor.pos, time: simTime)
                if let lu = lineup, i < lu.count {
                    var it = FishIntent()
                    it.direction = SIMD3(cos(lineupYaw), 0.04 * sin(Float(simTime) * 0.5 + Float(i)), -sin(lineupYaw))
                    it.speed = species.cruiseBL * fish[i].motor.L
                    it.gait = lineupGait
                    fish[i].motor.step(h, intent: it, flow: .zero)
                    fish[i].motor.pos = lu[i]
                    continue
                }
                fish[i].motor.step(h, intent: fish[i].intent, flow: flow)
                constrain(&fish[i].motor)
                var mp = fish[i].motor.pos, mv = fish[i].motor.vel
                field.resolve(position: &mp, velocity: &mv, radius: fish[i].motor.L * 0.28)
                fish[i].motor.pos = mp; fish[i].motor.vel = mv
            }
            simTime += Self.step
            stepIndex += 1
        }
        var c = SIMD3<Float>.zero
        for f in fish {
            let m = f.motor
            c += m.pos
            f.node.simdPosition = m.pos
            let q = simd_quatf(angle: m.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: m.roll, axis: SIMD3(1, 0, 0))
            f.node.simdOrientation = q
            m.uniforms.apply(to: f.geometry)
        }
        centroid = c / Float(max(1, fish.count))
    }

    /// Look development: one fish's motion state (speed cm/s, drive, tail amplitude, beat Hz, yaw rate, bend).
    public func debugState(_ i: Int) -> [Float] {
        guard fish.indices.contains(i) else { return [] }
        let m = fish[i].motor
        return [simd_dot(m.vel, m.forward), m.drive, m.amp, m.freq, m.yawRate, m.bend, m.pos.x, m.pos.y, m.pos.z]
    }

    /// Positions of the fish (true cm), for look development framing.
    public var positions: [SIMD3<Float>] { fish.map { $0.motor.pos } }

    private func constrain(_ m: inout FishMotor) {
        let half = m.L * 0.55
        let xMax = tank.width / 2 - half
        let floor = (sandHeight?(m.pos.x, m.pos.z) ?? 3) + m.L * 0.35
        let top = tank.waterline - m.L * 0.4
        func clampAxis(_ v: inout Float, _ lo: Float, _ hi: Float, _ vel: inout Float) {
            if v < lo { v = lo; if vel < 0 { vel = 0 } }
            if v > hi { v = hi; if vel > 0 { vel = 0 } }
        }
        clampAxis(&m.pos.x, -xMax, xMax, &m.vel.x)
        clampAxis(&m.pos.z, -tank.depth + half, -half * 0.6, &m.vel.z)
        clampAxis(&m.pos.y, floor, top, &m.vel.y)
    }

    // MARK: brain

    private func think(_ dt: Float) {
        let sp = species
        let n = fish.count
        // school level
        alarm *= exp(-dt / 9)
        modeLeft -= dt
        goalAge += dt
        var cen = SIMD3<Float>.zero
        for f in fish { cen += f.motor.pos }
        cen /= Float(max(1, n))
        if modeLeft <= 0 {
            let r = rng.unit()
            mode = r < 0.4 ? .travel : (r < 0.78 ? .mill : .pause)
            modeLeft = mode == .pause ? rng.range(4, 9) : rng.range(7, 16)
            if mode == .travel { pickGoal(far: true, from: cen) }
        }
        for i in 0..<n { fish[i].fear *= exp(-dt / fish[i].fearTau) }
        if alarm > 0.3 {
            goal = refuge
        } else if let c = curiosity, alarm < 0.22 {
            // calm again: drift back over to look at what fell in, then life goes on
            goal = c; goalAge = 0; curiosity = nil
            if mode == .pause { mode = .mill; modeLeft = rng.range(8, 14) }
        } else if simd_length(goal - cen) < 12 || goalAge > 22 { pickGoal(far: mode == .travel, from: cen) }
        let calm = 1 - alarm
        let modeSpeed: Float, alignK: Float, goalK: Float, wanderK: Float
        switch mode {
        case .travel: modeSpeed = sp.cruiseBL * 1.15; alignK = 1.25; goalK = 0.55; wanderK = 0.7
        case .mill: modeSpeed = sp.cruiseBL * 0.62; alignK = 0.5; goalK = 0.18; wanderK = 1.5
        case .pause: modeSpeed = sp.cruiseBL * 0.16; alignK = 0.35; goalK = 0.05; wanderK = 0.6
        }
        let t = Float(simTime)
        for i in 0..<n {
            let me = fish[i].motor
            let L = me.L
            let R = sp.schoolRadiusBL * L * (1 + 0.4 * alarm)
            // nearest k neighbours within R
            var near: [(Float, Int)] = []
            near.reserveCapacity(n)
            for j in 0..<n where j != i {
                let d = simd_length(fish[j].motor.pos - me.pos)
                if d < R { near.append((d, j)) }
            }
            near.sort { $0.0 < $1.0 }
            if near.count > sp.topologicalNeighbours { near.removeLast(near.count - sp.topologicalNeighbours) }
            var align = SIMD3<Float>.zero, coh = SIMD3<Float>.zero, sep = SIMD3<Float>.zero
            let sepD = sp.separationBL * L * (1 - 0.3 * alarm)
            for (d, j) in near {
                let o = fish[j].motor
                align += o.forward
                coh += o.pos
                if d < sepD && d > 1e-4 { sep += (me.pos - o.pos) / d * (1 - d / sepD) * 2 }
            }
            var desire = SIMD3<Float>.zero
            if !near.isEmpty {
                align /= Float(near.count)
                coh = coh / Float(near.count) - me.pos
                desire += align * sp.alignW * alignK * (1 + 0.8 * alarm)
                desire += coh / R * sp.cohesionW * (1 + 2.5 * alarm) * 2
                desire += sep * sp.separationW
            } else {
                // a straggler heads back to the school
                desire += simd_normalize(cen - me.pos + SIMD3(0, 0.001, 0)) * 0.9
            }
            desire += simd_normalize(goal - me.pos + SIMD3(0, 0.001, 0)) * goalK * calm
            // a frightened fish holds back toward the refuge; bold ones let go of it first
            let fear = fish[i].fear
            if fear > 0.12 {
                desire += simd_normalize(refuge - me.pos + SIMD3(0, 0.001, 0)) * min(1.4, fear * 1.8)
            }
            // personal wander: smooth, mostly horizontal
            let seed = UInt32(fish[i].id * 37 + 11)
            let wx = AQNoise.fbm(t * 0.21, 1.3, octaves: 2, seed: seed) - 0.5
            let wz = AQNoise.fbm(t * 0.21, 7.9, octaves: 2, seed: seed) - 0.5
            let wy = AQNoise.fbm(t * 0.13, 4.1, octaves: 2, seed: seed) - 0.5
            desire += SIMD3(wx, wy * 0.35, wz) * 2 * sp.wanderW * wanderK
            // flee the alarm point while frightened
            let scare = max(fear, alarm * 0.6)
            if scare > 0.15 {
                var away = me.pos - alarmPoint; away.y *= 0.3
                let dd = simd_length(away)
                if dd < 70 { desire += simd_normalize(away + SIMD3(0, -0.001, 0)) * scare * 1.8 * (1 - dd / 70) }
                desire.y -= scare * 0.25   // tetras dive a little when alarmed
            }
            desire += avoid(me)
            desire = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: desire, length: L,
                                 radius: L * 0.3, range: 7, side: fish[i].side)
            // depth preference
            let band = sp.depthBand
            if me.pos.y < band.lowerBound { desire.y += (band.lowerBound - me.pos.y) / 8 }
            if me.pos.y > band.upperBound { desire.y -= (me.pos.y - band.upperBound) / 8 }
            desire.y *= 0.8
            if simd_length(desire) < 1e-4 { desire = me.forward }
            var intent = FishIntent()
            intent.direction = simd_normalize(desire)
            let personal = fish[i].personal * (0.85 + 0.3 * (AQNoise.fbm(t * 0.3, 2.2, octaves: 2, seed: seed &+ 5)))
            intent.speed = modeSpeed * L * personal * (1 + 1.6 * max(alarm, fear))
            intent.urgency = max(alarm, fear)
            intent.gait = sp.gait
            if mode == .pause && alarm < 0.2 {
                // most hover; a few stay restless and kick about
                let restless = AQNoise.fbm(t * 0.15, 9.7, octaves: 1, seed: seed &+ 9) > 0.62
                intent.gait = restless ? sp.gait : .hover
                if !restless {
                    intent.speed = 0.25 * L
                    // a hovering fish keeps facing with its neighbours; it sculls sideways to make room
                    // rather than turning to face where it drifts
                    if simd_length(align) > 0.2 { intent.direction = simd_normalize(align * 2 + intent.direction * 0.4) }
                }
            }
            // individual darts: now and then a fish flicks off sideways and rejoins (very tetra)
            fish[i].dartWait -= dt
            if fish[i].dartWait <= 0 && alarm < 0.3 {
                fish[i].dartWait = rng.range(4, 16)
                fish[i].dartLeft = rng.range(0.25, 0.5)
                let turn = (rng.unit() < 0.5 ? 1 : -1) * rng.range(0.6, 1.6)
                let f = me.forward
                let c = cos(turn), sn = sin(turn)
                fish[i].dartDir = simd_normalize(field.steer(position: me.pos, velocity: me.vel, forward: me.forward,
                                                             desire: SIMD3(f.x * c + f.z * sn, rng.range(-0.25, 0.25), -f.x * sn + f.z * c) + avoid(me) * 0.5,
                                                             length: L, radius: L * 0.3, range: 9, side: fish[i].side))
            }
            if fish[i].dartLeft > 0 {
                fish[i].dartLeft -= dt
                intent.direction = fish[i].dartDir
                intent.speed = max(intent.speed, sp.cruiseBL * 2.4 * L)
                intent.urgency = max(intent.urgency, 0.5)
                intent.gait = sp.gait
            }
            fish[i].intent = intent
        }
    }

    private func pickGoal(far: Bool, from cen: SIMD3<Float>) {
        for _ in 0..<20 {
            let g = SIMD3<Float>(rng.range(-tank.width / 2 + 18, tank.width / 2 - 18),
                                 rng.range(species.depthBand.lowerBound + 2, species.depthBand.upperBound - 2),
                                 rng.range(-tank.depth + 10, -7))
            if let ob = obstacle, ob(g) < 8 { continue }
            if far && simd_length(g - cen) < 40 { continue }
            goal = g; goalAge = 0
            return
        }
    }

    /// Look-ahead push off the glass, floor and surface (wood, rock and sleeves: `field`).
    private func avoid(_ m: FishMotor) -> SIMD3<Float> {
        let ahead = m.pos + m.forward * (1.6 * m.L + max(0, simd_dot(m.vel, m.forward)) * 0.6)
        var push = SIMD3<Float>.zero
        let mx: Float = 9, mf: Float = 4, mb: Float = 7
        let hx = tank.width / 2
        if ahead.x > hx - mx { push.x -= pow((ahead.x - (hx - mx)) / mx, 2) * 4 }
        if ahead.x < -hx + mx { push.x += pow(((-hx + mx) - ahead.x) / mx, 2) * 4 }
        if ahead.z > -mf { push.z -= pow((ahead.z + mf) / mf, 2) * 4 }
        if ahead.z < -tank.depth + mb { push.z += pow(((-tank.depth + mb) - ahead.z) / mb, 2) * 4 }
        let floor = (sandHeight?(ahead.x, ahead.z) ?? 3) + 4
        if ahead.y < floor + 4 { push.y += pow((floor + 4 - ahead.y) / 4, 2) * 3 }
        let top = tank.waterline - 5
        if ahead.y > top { push.y -= pow((ahead.y - top) / 5, 2) * 3 }
        return push
    }
}
