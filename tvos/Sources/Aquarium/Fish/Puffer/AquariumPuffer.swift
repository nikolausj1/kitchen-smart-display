import Foundation
import SceneKit
import simd

// The puffer as an AquariumAnimals component, with its brain (Phase 0: small but curious).
//
// Acts, chosen one after another from the seeded generator, each a few seconds:
// - cruise: slowly along the front glass at mid height, now and then stopping to look;
// - look: hold station (tiny corrections against the drift), the eyes roaming independently;
// - face the glass: turn on the spot to look out through the front glass (at the room);
// - inspect: go to a point of interest (the sand, the rock cave, the wood, the rocks, the bubble
//   column), stop a body length off, face it, tilt nose down if it is low, study it (both eyes on it),
//   sometimes a peck, then back off;
// - explore: a slow trip into the middle of the tank;
// - follow: track an interest target (anything an interest source offers: passing tetras now; the
//   sleeve and the snail later), keeping its distance, eyes locked on;
// - between acts it often turns on the spot or backs up a little, which is very puffer.
// Disturbances: a close one makes it back off (or burst away) and watch, and sometimes puff. It also
// puffs unprompted every several minutes, never on a fixed timer.
//
// Interest API (for the sleeve, the snail, other animals): `addInterest(_:salience:duration:)` for a
// point that matters for a while, `interestSources` for moving things polled each think.
// Deterministic: fixed 1/120 s steps from t = 0 (a backwards seek re-simulates).

public final class AquariumPuffer: AquariumAnimals {
    public let node = SCNNode()
    public let spec: PufferSpec
    /// Moving things worth looking at: each returns (position true cm, salience 0...1).
    public var interestSources: [() -> [(SIMD3<Float>, Float)]] = []
    /// Look development: puff at these scene times (s).
    public var forcedPuffs: [Double] = [] { didSet { reset() } }
    /// Look development: pin puffer i at lineup[i], facing `lineupYaw`, hovering in place.
    public var lineup: [SIMD3<Float>]? { didSet { reset() } }
    public var lineupYaw: Float = 0 { didSet { reset() } }
    /// Look development: force the act sequence to start with a slow approach to this point, ending
    /// facing `approachYaw` (default: straight out through the glass).
    public var approach: SIMD3<Float>? { didSet { reset() } }
    public var approachYaw: Float = -Float.pi / 2 { didSet { reset() } }

    /// The other species (set by AquariumCast): the puffer publishes itself here and watches the others.
    public var society: FishSociety?
    public private(set) var centroid = SIMD3<Float>(0, 35, -10)
    public var positions: [SIMD3<Float>] { fish.filter { !$0.visit.isAway }.map { $0.motor.pos } }
    public var inflation: [Float] { fish.map { $0.motor.inflate } }

    enum Act {
        case cruise(goal: SIMD3<Float>)
        case look(station: SIMD3<Float>, yaw: Float)
        case pivot(station: SIMD3<Float>, yaw: Float)
        case back(goal: SIMD3<Float>, yaw: Float)
        case faceGlass(station: SIMD3<Float>)
        case inspect(poi: Int, stage: Int)
        case follow(source: Int, index: Int)
        case startled(from: SIMD3<Float>, puffAfter: Bool)
        case puffing
        case approach(goal: SIMD3<Float>)
        /// Round 5 (tap the glass, AquariumHide.swift): bolted to a spot the couch cannot see, held by the fright clock.
        case hide(spot: SIMD3<Float>)
    }

    struct POI {
        var point: SIMD3<Float>       // what it looks at
        var stand: SIMD3<Float>       // where it stops
        var low: Bool
        var weight: Float
        var name: String
    }

    private struct Puffer {
        var motor: PufferMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let template: PufferTemplate
        var act: Act = .look(station: .zero, yaw: 0)
        var actLeft: Float = 3
        var actTime: Float = 0
        var cmd = PufferCommand()
        var station = SIMD3<Float>.zero
        var nudgeWait: Float = 1
        var focus: SIMD3<Float>?
        var nextPuff: Double = 300
        var pendingStartle: (time: Double, from: SIMD3<Float>, strength: Float)?
        /// Round 5: a knock on the glass that has not reached it yet (scene time), and whether it will puff in cover.
        var pendingTap: Double?
        var tapPuff = false
        var hideInMurk = false
        var hideMurk: Float = 0
        var bolt: FishBolt?
        var cruiseDir: Float = 1
        var peckLeft: Float = 0
        var lastPOI = -1
        var glassYaw: Float = -Float.pi / 2
        var stuck: Float = 0
        var stillT: Float = 0     // fish fix: how long it has barely moved
        // round 3: wedged (pinned between a sleeve and a stone): it slips out along the roomiest way
        var anchor = SIMD3<Float>.zero
        var pinT: Float = 0
        var ghost: Float = 0
        var ghostDir = SIMD3<Float>(0, 1, 0)
        var crowdT: Float = 0
        var escapes = 0
        var artT: Float = 0
        var commitT: Float = 0
        var patchT: Float = 0
        var plan: [SIMD3<Float>] = []
        var planGoal = SIMD3<Float>(repeating: 1e4)
        var planAge: Float = 99
        var patchAnchor = SIMD3<Float>.zero
        var commitGoal = SIMD3<Float>.zero
        var lastTour: Double = 0
        var crunch: Float = 0      // round 4: feeding time, the mouth working on a pellet
        /// Round 4: its visit (AquariumPopulation) and its shade in the murk.
        var visit = FishVisit()
        var shade: FishShade? = nil
        var yawnWait: Float = 90
        /// When the current inspection began (s): one look at a thing lasts at most `inspectCap`.
        var inspectStart: Double = -1
        /// The point it lost interest in, and until when it stays away from it.
        var boredOf: (p: SIMD3<Float>, until: Double)?
        /// Seconds an angelfish has sat on top of it on screen while it holds station.
        var crowded: Float = 0
        var stalled: Float = 0
        /// Motion 3 follow-up: how long it has faced a glass from within a body length of it (it turns away after 1.5 s).
        var wallT: Float = 0
    }

    /// The longest one inspection lasts, going there included (s): a new sleeve gets a good look, then the
    /// puffer loses interest and wanders off (it may come back to it later, as to any other point).
    public var inspectCap: Float = 13

    private let templates: [PufferTemplate]
    private let label: String
    private let tank: AquariumTankSpec
    private weak var scene: AquariumScene?
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private let count: Int
    private let start: SIMD3<Float>
    private var fish: [Puffer] = []
    /// Albumfish: each puffer's memory of the album (FishAlbumFear).
    private var albumFear: [FishAlbumFearState] = []
    private let albumTemper = FishTemperament.named("puffer")
    private var simTime: Double = 0
    private var stepIndex = 0
    private var pois: [POI] = []
    private var timedInterests: [(p: SIMD3<Float>, salience: Float, until: Double)] = []
    private var seenDisturbances: Set<String> = []
    private var external: [AquariumDisturbance] = []
    private var sandHeight: ((Float, Float) -> Float)?
    public static let step: Double = 1.0 / 120.0
    /// Wood, rock and the sleeves (resting or falling): steering and the hard limit (Fish/FishAvoidance.swift).
    private var field: FishObstacleField?
    private var netWatch = FishNetWatch()
    /// Round 4, second pass: the puffer in the net (it puffs up in the bag; dropped back, it bobs at the surface).
    private var netCatch: FishNetCatch?
    private var netAir: Float = 0
    private var netDone = false
    private var published = false
    /// Round 4: territories are a 1.8x need; at 1.3x the puffer tours the whole tank (give-way and the album rule stay).
    public static var territories = false
    private var pathGrid: FishPathGrid?
    /// Sleeves it has already gone to look at (resting centres), and the inspection it has queued.
    private var inspectedSleeves: [SIMD3<Float>] = []
    private var pendingSleeveInspect: (time: Double, poi: Int)?
    private var basePOICount = 0

    public init?(scene: AquariumScene, methods: [PufferBuild], count: Int = 1, spec: PufferSpec = PufferSpec(),
                 start: SIMD3<Float> = SIMD3(-20, 34, -9), label: String = "fish.puffer") {
        self.spec = spec
        self.tank = scene.tank
        self.scene = scene
        self.count = count
        self.start = start
        self.label = label
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        var t = [PufferTemplate]()
        for m in methods { guard let tp = PufferTemplate.make(spec, method: m, scene: scene) else { return nil }; t.append(tp) }
        templates = t
        node.name = label
        buildPOIs(scene)
        basePOICount = pois.count
        field = FishObstacleField(scene: scene)
        pathGrid = FishPathGrid(scene: scene, clearance: spec.lengthCM * 0.24)
        reset()
        // look development (motion 3 round 2): AQ_LINEUP_PUFFER="x,y,z[,yaw]" pins it there hovering, eyes roaming and fins
        // working, to judge the eyes and the fins at couch distance
        if let e = ProcessInfo.processInfo.environment["AQ_LINEUP_PUFFER"] {
            let v = e.split(separator: ",").compactMap { Float($0) }
            if v.count >= 3 { if v.count >= 4 { lineupYaw = v[3] }; lineup = [SIMD3(v[0], v[1], v[2])] }
        }
    }

    /// A point worth a look for a while (the sleeve landing, food, ...).
    public func addInterest(_ p: SIMD3<Float>, salience: Float, duration: Double) {
        timedInterests.append((p, salience, simTime + duration))
    }

    private func reset() {
        FishSociety.artFlip = 1
        for f in fish { f.node.removeFromParentNode() }
        fish.removeAll()
        rng = baseRandom
        simTime = 0; stepIndex = 0
        seenDisturbances.removeAll(); external.removeAll()
        inspectedSleeves.removeAll(); pendingSleeveInspect = nil
        if pois.count > basePOICount { pois.removeLast(pois.count - basePOICount) }
        for i in 0..<count {
            let tp = templates[i % templates.count]
            let L = spec.lengthCM * max(0.9, 1 + 0.03 * rng.gauss())
            var p = start + SIMD3(Float(i) * 25, 0, 0)
            var yaw0: Float = rng.unit() < 0.5 ? 0.15 : .pi - 0.15
            if let lu = lineup, i < lu.count { p = lu[i]; yaw0 = lineupYaw } else { p = keepOffGlass(p, L) }   // (motion 3 follow-up: it spawned 10 cm off the front glass)
            let (n, g) = tp.instance(lengthCM: L)
            node.addChildNode(n)
            let m = PufferMotor(spec: spec, length: L, position: p, yaw: yaw0, rng: rng.fork("puffer\(i)"))
            var f = Puffer(motor: m, node: n, geometry: g, template: tp)
            f.station = p
            f.act = .look(station: p, yaw: yaw0)
            f.actLeft = rng.range(1.5, 3)
            f.nextPuff = Double(rng.range(spec.puffInterval.lowerBound, spec.puffInterval.upperBound))
            f.cruiseDir = yaw0 < 1 ? 1 : -1
            f.yawnWait = rng.range(40, 160)
            if let a = approach, lineup == nil { f.act = .approach(goal: a); f.actLeft = 30 }
            f.shade = FishShade(node: n)
            fish.append(f)
        }
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
    }

    // MARK: points of interest

    private func buildPOIs(_ scene: AquariumScene) {
        pois.removeAll()
        let sh: (Float, Float) -> Float = { x, z in scene.sandHeight(x: x, z: z) }
        let sk = spec.lengthCM / 20      // stand-off distances were set for a 20 cm puffer
        func stand(_ p: SIMD3<Float>, from dir: SIMD3<Float>, dist: Float) -> SIMD3<Float> {
            var s = p + simd_normalize(dir) * dist * (0.5 + 0.5 * sk)
            s.z = min(-6, max(-tank.depth + 9, s.z))
            s.y = max(sh(s.x, s.z) + 7, s.y)
            return s
        }
        if let sc = scene.scape {
            let cv = sc.cave
            if cv.width > 0 {
                let p = cv.mouth + SIMD3(0, cv.height * 0.4, 0)
                pois.append(POI(point: p, stand: stand(p, from: SIMD3(0, 0.35, 1), dist: 17), low: true, weight: 1.4, name: "cave"))
            }
            for l in sc.landingSpots {
                guard l.kind.leans else { continue }   // (the sleeve's spot type: support is not optional)
                let s = l.support
                let n = l.supportNormal
                var dir = n; dir.z = max(dir.z, 0.5); dir.y = max(dir.y, 0.1)
                pois.append(POI(point: s, stand: stand(s, from: dir, dist: 18), low: s.y < 22, weight: 0.8,
                                name: l.surface))
            }
            for b in sc.comp.wood.prefix(4) {
                guard b.points.count > 2 else { continue }
                let p = b.points[b.points.count / 2]
                if p.y < 8 || p.y > 60 { continue }
                pois.append(POI(point: p, stand: stand(p, from: SIMD3(0.2, 0.15, 1), dist: 18), low: p.y < 22, weight: 0.7, name: "wood"))
            }
            let os = sc.comp.openSand
            if os.y > os.x {
                for k in 0..<3 {
                    let x = os.x + (os.y - os.x) * (0.2 + 0.3 * Float(k)), z = (os.z + os.w) / 2 + 3
                    let p = SIMD3<Float>(x, sh(x, z), z)
                    pois.append(POI(point: p, stand: p + SIMD3(0, 9, 4) * (0.4 + 0.6 * sk), low: true, weight: 1.0, name: "sand"))
                }
            }
            let a = sc.comp.airstone
            let col = SIMD3<Float>(a.x, 28, a.y)
            pois.append(POI(point: col, stand: stand(col, from: SIMD3(0, 0, 1), dist: 22), low: false, weight: 0.8, name: "bubbles"))
        }
        // the front glass itself (it noses the glass, watching the room)
        for x: Float in [-40, 0, 40] {
            let p = SIMD3<Float>(x, 36, -0.3)
            pois.append(POI(point: p, stand: SIMD3(x, 36, -7.5 * (0.5 + 0.5 * sk)), low: false, weight: 0.6, name: "glass"))
        }
        // round 3: stands in or just above its own water (the pair owns the upper water)
        for i in pois.indices { pois[i].stand.y = min(pois[i].stand.y, spec.heightBand.upperBound + 2) }
        // keep stands out of the hardscape
        if let hs = scene.hardscape {
            for i in pois.indices {
                var s = pois[i].stand
                for _ in 0..<12 where hs.distance(to: s) < 9 { s += SIMD3(0, 1.2, 1.5) }
                s.z = min(-6, s.z)
                pois[i].stand = s
            }
        }
    }

    // MARK: disturbances

    public func react(to d: AquariumDisturbance) {
        for i in fish.indices {
            if fish[i].visit.isAway { continue }
            let m = fish[i].motor
            // round 5: a knock is a full scare for everyone: it bolts for cover (and may puff there)
            if d.glassTap != nil { fish[i].pendingTap = d.felt(at: m.pos).time + Double(0.05 + 0.1 * rng.unit()); continue }
            let d = d.felt(at: m.pos)
            let r = simd_length(m.pos - d.position)
            let reach = 22 + 45 * d.strength
            if r > reach { continue }
            let k = 1 - r / reach
            let lat = Double(0.06 + 0.12 * rng.unit() + r / 300)
            fish[i].pendingStartle = (d.time + lat, d.position, d.strength * (0.5 + 0.5 * k))
        }
    }

    // MARK: update

    public func update(context: AquariumContext) {
        sandHeight = context.sandHeight
        if context.time + 1e-6 < simTime { reset() }
        for d in context.disturbances {
            let key = String(format: "%.4f:%.2f:%.2f:%.2f", d.time, d.position.x, d.position.y, d.position.z)
            if !seenDisturbances.contains(key) { seenDisturbances.insert(key); external.append(d) }
        }
        let h = Float(Self.step)
        while simTime + Self.step <= context.time + 1e-7 {
            if !external.isEmpty {
                external.sort { $0.time < $1.time }
                while let d = external.first, d.time <= simTime + Self.step { external.removeFirst(); react(to: d) }
            }
            let tb = FishProfiler.now()
            if stepIndex % 4 == 0, let d = netWatch.firstSight(scene, time: simTime) { react(to: d) }   // round 4: the net
            if stepIndex % 4 == 0 { think(Float(Self.step * 4)) }
            FishProfiler.add(.pufferBrain, since: tb)
            let tm = FishProfiler.now()
            defer { FishProfiler.add(.pufferMotor, since: tm) }
            for i in fish.indices {
                if fish[i].visit.isAway { continue }   // round 4: out at the back, not simulated
                let flow = context.flow.flow(at: fish[i].motor.pos, time: simTime)
                if Self.flowDebug && stepIndex % 120 == 0 {
                    let m = fish[i].motor
                    print(String(format: "pufferdbg t=%.0f pos %.0f %.0f %.0f flow %.1f %.1f %.1f vel %.1f %.1f %.1f tgt %@ speed %.1f yaw %.2f face %@ commit %.1f", simTime, m.pos.x, m.pos.y, m.pos.z, flow.x, flow.y, flow.z, m.vel.x, m.vel.y, m.vel.z, fish[i].cmd.target.map { String(format: "%.0f %.0f %.0f", $0.x, $0.y, $0.z) } ?? "-", fish[i].cmd.speed, m.yaw, fish[i].cmd.faceYaw.map { String(format: "%.2f", $0) } ?? "-", fish[i].commitT))
                }
                var cmdA = fish[i].cmd
                if lineup == nil && fish[i].bolt == nil && netCatch?.fish != i {
                    // albumfish (FishAlbumFear): a short scoot away and a berth from a moving board; then, the most
                    // curious fish in the tank, over to look at the new album
                    while albumFear.count <= i { albumFear.append(FishAlbumFearState(label: "albumfear.puffer\(albumFear.count)")) }
                    let mA = fish[i].motor
                    var tg = cmdA.target, spd = cmdA.speed, bu = cmdA.burst
                    if FishAlbumFear.applyTarget(scene, target: &tg, speed: &spd, burst: &bu, pos: mA.pos, vel: mA.vel, L: mA.L, cruise: 0.6 * mA.L,
                                                 &albumFear[i], albumTemper, kind: "puffer") {
                        cmdA.target = tg; cmdA.speed = spd; cmdA.burst = bu; cmdA.faceYaw = nil; cmdA.allowBack = false
                    }
                }
                fish[i].motor.step(h, cmd: cmdA, flow: lineup == nil ? flow : .zero,
                                   eyeSH: fish[i].template.eyeSH, eyeZ: fish[i].template.eyeZ)
                // round 5: bolting to cover, the position follows the scripted dash (the motor only animates the swim)
                if var b = fish[i].bolt { let r = b.advance(h); fish[i].motor.pos = r.pos; fish[i].motor.vel = r.vel; fish[i].bolt = b }
                if let c = netCatch, c.fish == i, c.stage != .marked { netStep(h); continue }
                if let lu = lineup, i < lu.count { fish[i].motor.pos = lu[i]; fish[i].motor.vel = .zero }
                if fish[i].ghost > 0 {
                    fish[i].ghost -= h
                    // fish fix 2: it turns into the way out and swims it, never slides off sideways or backwards (it had
                    // slid 23 cm tail first at 9 cm/s); the way on grows as the nose comes round
                    let gd = fish[i].ghostDir
                    var gs: Float = 0.35
                    if simd_length(SIMD2(gd.x, gd.z)) > 0.2 {
                        let err = aqWrap(atan2(-gd.z, gd.x) - fish[i].motor.yaw)
                        fish[i].motor.yaw = aqWrap(fish[i].motor.yaw + max(-2.2 * h, min(2.2 * h, err * 3 * h)))
                        gs = 0.35 * max(0.12, cos(min(Float.pi / 2, abs(err))))
                    }
                    fish[i].motor.pos += gd * (gs * fish[i].motor.L * h)
                    fish[i].motor.vel = gd * (gs * fish[i].motor.L)
                    let L = fish[i].motor.L
                    fish[i].motor.pos.x = max(-tank.width / 2 + 0.5 * L, min(tank.width / 2 - 0.5 * L, fish[i].motor.pos.x))
                    fish[i].motor.pos.z = max(-tank.depth + 0.5 * L, min(-0.3 * L, fish[i].motor.pos.z))
                    fish[i].motor.pos.y = max(6, min(tank.waterline - 0.3 * L, fish[i].motor.pos.y))
                } else {
                    constrain(&fish[i].motor, squeeze: fish[i].bolt != nil)
                    let L = fish[i].motor.L
                    let wantsToMove = fish[i].cmd.target.map { simd_length($0 - fish[i].motor.pos) > 0.3 * L } ?? false
                    if simd_length(fish[i].motor.pos - fish[i].anchor) > 0.6 || !wantsToMove || fish[i].motor.puffing {
                        fish[i].anchor = fish[i].motor.pos; fish[i].pinT = 0
                    } else {
                        fish[i].pinT += h
                        if Self.flowDebug && stepIndex % 120 == 0, let fl = field {
                            let pr = fl.probe(fish[i].motor.pos, obstacles: fl.moving(), normalWithin: 0, stemsToo: false)
                            print(String(format: "pufferpin t=%.0f pinT %.1f probe %.2f hs %.2f", simTime, fish[i].pinT, pr.d, scene?.hardscape?.distance(to: fish[i].motor.pos) ?? -1))
                        }
                        // only when truly wedged (deep in contact); a plain stall gets a new goal from the brain
                        // pinned in front of (or under) a sleeve's art: it slips out sideways along it
                        if fish[i].pinT > 2.5, let obs = scene?.sleeveObstacles,
                           !FishSociety.mayLinger(simTime, salt: 5 + i), let ex = FishSociety.artExit(fish[i].motor.pos, radius: 0.45 * L, obstacles: obs) {
                            fish[i].ghostDir = simd_normalize(ex.dir + SIMD3(0, 0, -0.15))
                            fish[i].ghost = min(3, (ex.depth + 4) / (0.35 * L) + 0.3)
                            fish[i].pinT = 0
                        } else if fish[i].pinT > 3, let fl = field,
                           fl.probe(fish[i].motor.pos, obstacles: fl.moving(), normalWithin: 0, stemsToo: false).d < 0.3 * L {
                            fish[i].ghostDir = fl.escapeDirection(from: fish[i].motor.pos, reach: 0.5 * L)
                            fish[i].ghost = 1.6
                            fish[i].pinT = 0
                        }
                    }
                }
            }
            if AQMotionLog.on && stepIndex % 60 == 0 {
                for f in fish {
                    let m = f.motor
                    AQMotionLog.write(simTime, "puffer", String(format: "big speed %.1f yaw %.2f act %@ top %.1f wl %.1f target (%.0f %.0f %.0f) cspeed %.1f pinT %.1f inflate %.2f album %.1f med %.2f %.1fHz pec %.2f %.2f yawrate %.2f glass xm %.1f xp %.1f back %.1f front %.1f wallT %.1f", simd_length(m.vel), m.yaw,
                                      String(describing: f.act).components(separatedBy: "(").first ?? "", m.pos.y + m.L * 0.3, tank.waterline,
                                      f.cmd.target?.x ?? -99, f.cmd.target?.y ?? -99, f.cmd.target?.z ?? -99, f.cmd.speed, f.pinT, m.inflate, FishAlbumKeepOut.distance(scene, m.pos), m.medAmp, m.medHz, m.pecAmpR, m.pecAmpL, m.yawRate,
                                      m.pos.x + tank.width / 2, tank.width / 2 - m.pos.x, m.pos.z + tank.depth, -m.pos.z, f.wallT), m.pos)
                }
            }
            simTime += Self.step
            stepIndex += 1
        }
        let ta = FishProfiler.now()
        defer { FishProfiler.add(.pufferApply, since: ta) }
        var c = SIMD3<Float>.zero
        var present = 0
        for f in fish {
            f.shade?.set(max(f.visit.murk, f.hideMurk))
            if f.node.isHidden != f.visit.isAway { f.node.isHidden = f.visit.isAway }
            if f.visit.isAway { continue }
            present += 1
            let m = f.motor
            c += m.pos
            f.node.simdPosition = m.pos
            f.node.simdOrientation = m.orientation
            let u = m.uniforms()
            var pu = PufferUniforms()
            pu.wave = u.wave; pu.bend = u.bend; pu.fins = u.fins; pu.fin = u.fin; pu.pec = u.pec
            pu.eyeR = SIMD2(m.eyeR.yaw, m.eyeR.pitch); pu.eyeL = SIMD2(m.eyeL.yaw, m.eyeL.pitch)
            pu.inflate = m.inflate; pu.spines = m.spines
            pu.apply(to: f.geometry)
            if lineup == nil { scene?.pushPlants(at: m.pos, radius: m.L * (0.45 + 0.25 * m.inflate), velocity: m.vel) }
        }
        society?.puffers = fish.filter { $0.visit.murk < 0.6 }.map { f in
            FishBody(position: f.motor.pos, velocity: f.motor.vel, forward: f.motor.forward, radius: f.motor.L * (0.45 + 0.2 * f.motor.inflate),
                     threat: f.motor.inflate,
                     // (albumfish r4: a cardinal swam through the puffer: the default solid is a flat fish's, a fifth of its
                     // radius wide; a puffer is about as wide as it is deep)
                     halfHeight: f.motor.L * (0.26 + 0.22 * f.motor.inflate), halfWidth: f.motor.L * (0.24 + 0.22 * f.motor.inflate))
        }
        if present > 0 { centroid = c / Float(present) }
        netPublish()
    }

    /// Look development: puffer i's state (speed cm/s, yaw rate, inflate, x, y, z, pec amp R, median amp).
    public func debugState(_ i: Int) -> [Float] {
        guard fish.indices.contains(i) else { return [] }
        let m = fish[i].motor
        return [simd_length(m.vel), m.yawRate, m.inflate, m.pos.x, m.pos.y, m.pos.z, m.pecAmpR, m.medAmp]
    }

    static let flowDebug = ProcessInfo.processInfo.environment["AQ_PUFFER_FLOW"] != nil

    public func debugAct(_ i: Int) -> String {
        guard fish.indices.contains(i) else { return "" }
        return String(describing: fish[i].act).components(separatedBy: "(").first ?? ""
    }

    private func constrain(_ m: inout PufferMotor, squeeze: Bool = false) {
        let rB = m.L * (0.2 + 0.2 * m.inflate)
        let half = m.L * 0.5
        let xMax = tank.width / 2 - half
        let floor = (sandHeight?(m.pos.x, m.pos.z) ?? 3) + m.L * 0.16 + rB * (squeeze ? 0.5 : 1)
        let top = tank.waterline - 1 - m.L * 0.15 - rB   // (fish fix: a centimetre under the surface)
        func clampAxis(_ v: inout Float, _ lo: Float, _ hi: Float, _ vel: inout Float) {
            if v < lo { v = lo; if vel < 0 { vel = 0 } }
            if v > hi { v = hi; if vel > 0 { vel = 0 } }
        }
        clampAxis(&m.pos.x, -xMax, xMax, &m.vel.x)
        clampAxis(&m.pos.z, -tank.depth + half, -max(m.L * 0.28, rB + 1), &m.vel.z)
        clampAxis(&m.pos.y, floor, top, &m.vel.y)
        // never inside a sleeve (resting or falling) either
        if let fl = field {
            var p = m.pos, v = m.vel
            fl.resolve(position: &p, velocity: &v, radius: (m.L * 0.22 + rB * 0.5) * (squeeze ? 0.45 : 1))
            m.pos = p; m.vel = v
        }
        // fish fix 2: the whole body (nose to tail, puffed or not) out of every album, not only its centre
        let reachP = m.L * 0.1 + rB
        FishAlbumKeepOut.resolve(scene, pos: &m.pos, vel: &m.vel, forward: m.forward, halfLength: 0.32 * m.L, reach: reachP,
                                 zMax: -max(m.L * 0.28, rB + 1), yMin: floor, xAbs: xMax)
        FishAlbumKeepOut.track("puffer", scene, pos: m.pos, forward: m.forward, halfLength: 0.32 * m.L, reach: reachP, t: simTime)
        // round 3: nor through the pleco
        if let so = society { var p = m.pos, v = m.vel; so.resolveSolids(&p, &v, radius: m.L * 0.2 + rB * 0.5); m.pos = p; m.vel = v }
        // never inside the hardscape: slide out along the gradient
        if let hs = scene?.hardscape {
            let d = hs.distance(to: m.pos)
            // (in cover after a knock it may squeeze up against the rock: that is where it hides)
            let need = (m.L * 0.22 + rB * 0.5) * (squeeze ? 0.45 : 1)
            if d < need {
                let e: Float = 0.6
                let g = SIMD3(hs.distance(to: m.pos + SIMD3(e, 0, 0)) - d, hs.distance(to: m.pos + SIMD3(0, e, 0)) - d,
                              hs.distance(to: m.pos + SIMD3(0, 0, e)) - d)
                if simd_length(g) > 1e-5 {
                    let n = simd_normalize(g)
                    m.pos += n * (need - d)
                    let vn = simd_dot(m.vel, n)
                    if vn < 0 { m.vel -= n * vn }
                }
            }
        }
    }

    // MARK: brain

    private func think(_ dt: Float) {
        let now = simTime
        // round 3: the album rule and the territories: if the resting album covers the puffer's half, swap halves
        if let obs = scene?.sleeveObstacles {
            let w = FishSociety.lowArtWidth(obs)
            let mySide = -FishSociety.angelSide(at: now)       // +1: the puffer's half is the right one
            let mine = mySide > 0 ? w.right : w.left, other = mySide > 0 ? w.left : w.right
            if mine > other + 20 {
                FishSociety.artFlip *= -1
                if Self.flowDebug { print(String(format: "puffer: halves swapped at t=%.1f (art left %.0f right %.0f)", now, w.left, w.right)) }
            }
        }
        netClaimCheck()
        timedInterests.removeAll { $0.until < now }
        watchSleeves(now)
        for i in fish.indices where !fish[i].visit.isAway {
            thinkOne(i, dt, now)
            let m = fish[i].motor
            if let c = netCatch, c.fish == i { netMarked(i); continue }
            // round 4: something swims right under its nose: a snap (mouth wide, a lunge); the small fish bolts
            if fish[i].crunch <= 0, !m.puffing, let soc = society, rng.unit() < dt * 0.5 {
                let nose = m.pos + m.forward * (0.5 * m.L)
                if let b = (soc.tetras + soc.schools.values.flatMap { $0 }).first(where: { simd_length($0.position - nose) < 0.3 * m.L }) {
                    soc.nip(at: b.position, time: now)
                    fish[i].crunch = 0.35
                    fish[i].cmd.burst = true
                }
            }
            // round 4: feeding time. It goes for a pellet (a flake is beneath it) and crunches it: mouth working, a pause
            if fish[i].crunch > 0 {
                fish[i].crunch -= dt
                fish[i].cmd.gape = 0.5 + 0.5 * abs(sin(fish[i].crunch * 14))
                fish[i].cmd.target = nil; fish[i].cmd.speed = 0.1 * m.L
            } else if !m.puffing, let food = society?.food, food.feedStart != nil,
                      let b = food.nearest(to: m.pos, within: 100, where: { $0.kind == .pellet || $0.state == .bottom }) {
                let nose = m.pos + m.forward * (0.45 * m.L)
                if simd_length(b.pos - nose) < 0.2 * m.L + 1 {
                    if food.eat(b.id) {
                        fish[i].crunch = rng.range(0.9, 1.6)
                        if ProcessInfo.processInfo.environment["AQ_FEED_LOG"] != nil { print(String(format: "food: the puffer crunches a %@ at t=%.1f", b.kind == .pellet ? "pellet" : "flake", now)) }
                    }
                } else {
                    fish[i].cmd.target = b.pos - m.forward * (0.4 * m.L)
                    fish[i].cmd.speed = spec.cruiseBL * m.L * 1.8   // (eager: it wants several)
                    fish[i].cmd.faceYaw = nil
                    fish[i].cmd.lookRight = b.pos; fish[i].cmd.lookLeft = b.pos
                }
            }
            // round 4: the net. A slow, heavy fish: it backs off early and sideways out of the net's way
            if let na = FishNetWatch.turnAway(scene, position: m.pos, length: m.L) {
                fish[i].cmd.target = m.pos + na.dir * (1.5 * m.L)
                fish[i].cmd.speed = max(fish[i].cmd.speed, (0.8 + 1.5 * na.urgency) * spec.cruiseBL * m.L)
                fish[i].cmd.faceYaw = nil
                fish[i].cmd.burst = na.urgency > 0.7
            }
            // round 4: night: slow and low, resting near the bottom unless frightened
            if let act = scene?.fishActivity, act < 0.6, fish[i].crunch <= 0 {
                fish[i].cmd.speed *= 0.3 + 0.7 * act
                if act < 0.5, let tg = fish[i].cmd.target { fish[i].cmd.target = SIMD3(tg.x, min(tg.y, spec.heightBand.lowerBound + 4), tg.z) }
            }
            // round 4: on its way out into the murk at the back, or in from it (AquariumPopulation)
            if let vs = fish[i].visit.steer(position: m.pos, dt: dt, backZ: -tank.depth, cruiseBL: spec.cruiseBL) {
                var dir = vs.dir
                if let fl = field {
                    let w = fl.steer(position: m.pos, velocity: m.vel, forward: m.forward, desire: vs.dir, length: m.L,
                                     radius: m.L * 0.3, range: 0.8 * m.L, side: 1)
                    dir = simd_normalize(vs.dir * 0.6 + simd_normalize(w + SIMD3(0, 1e-5, 0)) * 0.4)
                }
                fish[i].cmd.target = m.pos + dir * (1.2 * m.L)
                fish[i].cmd.speed = vs.speedBL * m.L
                fish[i].cmd.faceYaw = nil
                fish[i].cmd.allowBack = false
                fish[i].cmd.burst = false
            } else if lineup == nil, !m.puffing, let t = fish[i].cmd.target {
                // motion 3 follow-up: the overrides above (the net's way out, food) are kept off the glass too
                var hiding = false
                if case .hide = fish[i].act { hiding = true }
                if !hiding { fish[i].cmd.target = keepOffGlass(t, m.L) }
            }
        }
    }

    /// The sleeves: a falling one holds its eyes (it watches it come down); a new one at rest is the first
    /// thing it goes to inspect, a few seconds after it lands, before the other fish have dared come back.
    private func watchSleeves(_ now: Double) {
        guard let obs = scene?.sleeveObstacles else { return }
        for o in obs where !o.falling && o.velocity == .zero {
            if inspectedSleeves.contains(where: { simd_length($0 - o.center) < 6 }) { continue }
            inspectedSleeves.append(o.center)
            let face = o.orientation.act(SIMD3(0, 0, 1)), up = o.orientation.act(SIMD3(0, 1, 0))
            // the art and the sticker: look at the upper half of the cover, from in front and a little above
            let point = o.center + up * (o.half.y * 0.35) + face * o.half.z
            var dir = face; dir.y = max(dir.y, 0.15)
            // round 3: it looks from the edge, never from in front of the art: a stand beside the sleeve's top corner
            // on the side nearer the middle of the tank... (the album is the focus of the show)
            let side: Float = o.center.x > 0 ? -1 : 1
            var corner = o.center + up * (o.half.y * 0.75)
            var stand = corner
            if let rc = FishSociety.artRect(o) {
                // beside the art's edge on the side toward the middle, a little below its top, a fish's half
                // length plus a hand clear of it on the TV
                let kz = 350 / (350 - corner.z * 0.75)
                let ex = (side < 0 ? rc.lo.x : rc.hi.x) / kz
                corner.x = ex
                stand = SIMD3(ex + side * (0.5 * spec.lengthCM + 6), min(rc.hi.y / kz + 40.5 - 0.3 * spec.lengthCM, spec.heightBand.upperBound + 8),
                              o.center.z + 4)
            }
            _ = dir; _ = face
            stand.z = min(-6, max(-tank.depth + 9, stand.z))
            pois.append(POI(point: corner, stand: stand, low: point.y < 22, weight: 0, name: "sleeve"))
            pendingSleeveInspect = (now + Double(rng.range(2.5, 4.5)), pois.count - 1)
            if ProcessInfo.processInfo.environment["AQ_PUFFER_DEBUG"] != nil {
                print(String(format: "puffer: new sleeve at rest t=%.2f centre (%.1f %.1f %.1f) stand (%.1f %.1f %.1f)", now, o.center.x, o.center.y, o.center.z, stand.x, stand.y, stand.z))
            }
        }
    }

    private func dynamicInterests() -> [(SIMD3<Float>, Float, Int, Int)] {
        var out: [(SIMD3<Float>, Float, Int, Int)] = []
        if let obs = scene?.sleeveObstacles {
            for (k, o) in obs.enumerated() where o.falling { out.append((o.center, 1.5, -2, k)) }
        }
        for (si, src) in interestSources.enumerated() {
            for (k, it) in src().enumerated() { out.append((it.0, it.1, si, k)) }
        }
        // the other fish (FishSociety): every fifth tetra, both angelfish (sources 100 and 101)
        if let so = society {
            for (k, b) in so.tetras.enumerated() where k % 5 == 0 { out.append((b.position, 0.3, 100, k)) }
            for (k, b) in so.angelfish.enumerated() { out.append((b.position, 0.18, 101, k)) }   // a glance, not a shadow
        }
        for (k, it) in timedInterests.enumerated() { out.append((it.p, it.salience, -1, k)) }
        return out
    }

    private func thinkOne(_ i: Int, _ dt: Float, _ now: Double) {
        var f = fish[i]
        let m = f.motor
        let L = m.L
        f.actLeft -= dt
        f.actTime += dt
        var hidingNow = false
        if case .hide = f.act { hidingNow = true }
        FishPanic.murkStep(&f.hideMurk, hiding: hidingNow, inMurk: f.hideInMurk, atBack: m.pos.z < -tank.depth + 0.8 * L + 10, dt: dt)
        var cmd = PufferCommand()
        cmd.speed = spec.cruiseBL * L

        // look development line-up: hover in place, facing the given way, eyes roaming
        if let lu = lineup, i < lu.count {
            cmd.target = lu[i]; cmd.faceYaw = lineupYaw; cmd.speed = 0.2 * L
            if let t = forcedPuffs.first(where: { $0 <= now && $0 > now - Double(dt) * 1.01 }), t >= 0 { f.motor.startPuff() }
            let ahead = m.pos + SIMD3(0, 0, 60)
            cmd.lookRight = ahead + SIMD3(8 * sin(Float(now) * 0.3), 0, 0)
            cmd.lookLeft = ahead - SIMD3(8 * sin(Float(now) * 0.23), 0, 0)
            f.cmd = cmd
            fish[i] = f
            return
        }

        // round 5, tap the glass: it bolts to a spot the couch cannot see, puffs there (mostly), and stays by the fright
        // clock; a second knock while it hides restarts the clock and it stays put
        if let pt = f.pendingTap, pt <= now, let sc = scene {
            f.pendingTap = nil
            let id = FishPanic.id(label) &+ i &* 7919
            var tucked = false
            if case .hide(let s0) = f.act, simd_length(s0 - m.pos) < 0.7 * L { tucked = true }
            if !tucked {
                let cv = FishPanic.cover(sc, from: m.pos, band: 8...48, reach: 120, claim: id, length: L, tall: false, inset: 0.6 * L, clearance: 0.32 * L)
                let spot = cv.spot
                f.hideInMurk = cv.murk
                f.act = .hide(spot: spot)
                f.bolt = FishBolt(from: m.pos, to: spot)
                // the C-start: swung most of the way round to the way out at once
                f.motor.yaw = aqWrap(m.yaw + 0.7 * aqWrap(atan2(-(spot.z - m.pos.z), spot.x - m.pos.x) - m.yaw))
                f.actTime = 0
                f.motor.alert = 1
                f.tapPuff = rng.unit() < 0.25   // (motion 3: a quarter of the knocks, was 0.7)
                f.focus = sc.fright?.tap.knock
            }
            f.actLeft = 60
        }
        // puffs: forced (look development), unprompted (random spacing), or after a startle
        var hiding = false
        if case .hide = f.act { hiding = true }
        let forced = forcedPuffs.contains { $0 <= now && $0 > now - Double(dt) * 1.01 }
        // motion 3: never puffs up against something (an album, rock): a ball wedged at the card's edge with its face behind
        // it read as posed; it needs its inflated radius plus a few centimetres of open water all round
        let roomR = m.L * 0.42 + 4
        let room = FishAlbumKeepOut.distance(scene, m.pos) > roomR && (scene?.hardscape?.distance(to: m.pos) ?? 99) > roomR
        if (forced || (now >= f.nextPuff && !m.puffing && room)) && !hiding {
            if !m.puffing { f.motor.startPuff(); f.act = .puffing; f.actLeft = 60 }
            f.nextPuff = now + Double(rng.range(spec.puffInterval.lowerBound, spec.puffInterval.upperBound))
        }
        // a pending startle
        if let ps = f.pendingStartle, ps.time <= now {
            f.pendingStartle = nil
            if !m.puffing && !hiding {
                let near = simd_length(ps.from - m.pos) < 30
                let chance = spec.puffOnStartle * min(1, ps.strength) * (near ? 1 : 0.4)
                f.act = .startled(from: ps.from, puffAfter: rng.unit() < chance)
                f.actLeft = rng.range(2.5, 4)
                f.actTime = 0
                f.motor.alert = 1
                f.focus = ps.from
            }
        }

        // now and then a yawn, while it is just looking about
        f.yawnWait -= dt
        if f.yawnWait <= 0 {
            f.yawnWait = rng.range(60, 200)
            switch f.act { case .look, .faceGlass, .pivot: f.motor.yawn(); default: break }
        }
        // a new sleeve has come to rest: go and inspect it (unless puffed up or still startled)
        if let pi = pendingSleeveInspect, pi.time <= now, !m.puffing {
            var busy = false
            if case .startled = f.act { busy = true }
            if hiding { busy = true }
            if !busy {
                pendingSleeveInspect = nil
                f.act = .inspect(poi: pi.poi, stage: 0); f.actLeft = 8; f.actTime = 0; f.lastPOI = pi.poi; f.inspectStart = now
            }
        }

        switch f.act {
        case .puffing:
            // the motor runs the puff; the brain watches the world and waits
            cmd.target = nil
            if !f.motor.puffing { nextAct(&f, after: .puffing) }
            cmd.lookRight = f.focus; cmd.lookLeft = f.focus
        case .startled(let from, let puffAfter):
            // back off from it (or turn and burst away if it is behind), then hold and watch it
            let away = m.pos - from
            let dirAway = simd_length(away) > 1e-3 ? simd_normalize(SIMD3(away.x, away.y * 0.3, away.z)) : -m.forward
            let inFront = simd_dot(from - m.pos, m.forward) > 0
            if f.actTime < 0.05 {
                f.station = m.pos + dirAway * (inFront ? 9 : 18)
                f.station = clampStation(f.station, L)
            }
            cmd.target = f.station
            cmd.speed = (inFront ? 0.9 : 1.6) * L
            cmd.faceYaw = inFront ? m.yaw : nil
            cmd.allowBack = true
            if !inFront && f.actTime < 0.1 { cmd.burst = true }
            cmd.lookRight = from; cmd.lookLeft = from
            if puffAfter && f.actTime > 0.45 && !m.puffing && room { f.motor.startPuff(); f.act = .puffing; f.actLeft = 60 }
            if f.actLeft <= 0 { nextAct(&f, after: f.act) }
        case .hide(let spot):
            // dash to the spot in tail bursts, then hold there facing out; the clock says when to come out
            let to = spot - m.pos, d = simd_length(to)
            cmd.target = spot
            cmd.speed = d > 0.3 * L ? min(3 * L, 0.5 * L + d * 2) : 0.15 * L
            cmd.burst = (f.bolt.map { !$0.done } ?? false) && !m.puffing
            cmd.allowBack = false
            cmd.faceYaw = d < 0.5 * L ? -Float.pi / 2 : nil
            cmd.lookRight = f.focus; cmd.lookLeft = f.focus
            if f.tapPuff && d < 0.4 * L && !m.puffing { f.motor.startPuff(); f.tapPuff = false }
            if !(scene?.isFrightened(id: FishPanic.id(label) &+ i &* 7919, boldness: AquariumScene.boldness(id: FishPanic.id(label) &+ i &* 7919), at: now) ?? false) {
                // out again: if still puffed up, wait for the deflation, then its ordinary life
                f.bolt = nil
                if m.puffing { f.act = .puffing; f.actLeft = 60 } else { nextAct(&f, after: f.act) }
            }
        case .approach(let goal):
            cmd.target = goal
            cmd.speed = spec.cruiseBL * L * 0.9
            let d = simd_length(goal - m.pos)
            if d < 9 { cmd.faceYaw = approachYaw }
            cmd.lookRight = goal + SIMD3(0, 0, 40); cmd.lookLeft = cmd.lookRight
            if d < 1.5 || f.actLeft <= 0 { f.act = .faceGlass(station: goal); f.actLeft = 6; f.actTime = 0; f.glassYaw = approachYaw }
        case .cruise(let goal):
            cmd.target = goal
            cmd.speed = spec.cruiseBL * L * (0.85 + 0.3 * AQNoise.fbm(Float(now) * 0.2, 3, octaves: 2, seed: 41))
            lookAbout(&f, &cmd, now)
            // a goal it cannot reach (a sleeve or a stone in the way): give up rather than hang there
            if simd_length(m.vel) < 0.12 * L && f.actTime > 3 { f.stalled += dt } else { f.stalled = 0 }
            if simd_length(goal - m.pos) < 3 || f.actLeft <= 0 || f.stalled > 2.5 { f.stalled = 0; nextAct(&f, after: f.act) }
            else if f.actTime > 2.5 && rng.unit() < dt * 0.06 {
                // stop to look at something on the way
                f.act = .look(station: m.pos, yaw: m.yaw); f.actLeft = rng.range(1.5, 4); f.actTime = 0
            }
        case .look(let station, let yaw):
            cmd.target = nudged(&f, station, dt)
            cmd.faceYaw = yaw
            cmd.speed = 0.25 * L
            lookAbout(&f, &cmd, now)
            if f.actLeft <= 0 { nextAct(&f, after: f.act) }
        case .pivot(let station, let yaw):
            cmd.target = station
            cmd.faceYaw = yaw
            cmd.speed = 0.2 * L
            lookAbout(&f, &cmd, now)
            if abs(aqWrap(yaw - m.yaw)) < 0.08 || f.actLeft <= 0 {
                f.act = .look(station: m.pos, yaw: yaw); f.actLeft = rng.range(0.8, 2.5); f.actTime = 0
            }
        case .back(let goal, let yaw):
            cmd.target = goal
            cmd.faceYaw = yaw
            cmd.speed = 0.22 * L
            cmd.lookRight = f.focus; cmd.lookLeft = f.focus
            if simd_length(goal - m.pos) < 1.2 || f.actLeft <= 0 { nextAct(&f, after: f.act) }
        case .faceGlass(let station):
            cmd.target = nudged(&f, station, dt)
            cmd.faceYaw = f.glassYaw + 0.25 * sin(Float(now) * 0.21 + Float(i))
            cmd.speed = 0.25 * L
            // it looks out through the glass, now and then into the room, sometimes one eye elsewhere
            let out = SIMD3<Float>(m.pos.x + 30 * sin(Float(now) * 0.13), m.pos.y + 6, 80)
            let glass = SIMD3<Float>(m.pos.x + 4 * sin(Float(now) * 0.7), m.pos.y - 2, -0.2)
            let phase = AQNoise.value(Float(now) * 0.35, 2.2, seed: 51)
            cmd.lookRight = phase > 0.5 ? out : glass
            cmd.lookLeft = phase > 0.62 ? nil : (phase > 0.3 ? out : glass)
            if f.actLeft <= 0 { nextAct(&f, after: f.act) }
        case .inspect(let pi, let stage):
            let poi = pois[pi]
            let toP = poi.point - m.pos
            let yawTo = atan2(-toP.z, toP.x)
            let horiz = max(1e-3, simd_length(SIMD2(toP.x, toP.z)))
            let pitchTo = max(-spec.pitchDown, min(spec.pitchUp, atan2(toP.y, horiz)))
            cmd.lookRight = poi.point; cmd.lookLeft = poi.point
            switch stage {
            case 0:   // go to the stand
                cmd.target = poi.stand
                cmd.speed = spec.cruiseBL * L
                let d = simd_length(poi.stand - m.pos)
                if d < 6 { cmd.faceYaw = yawTo }
                if d < 1.6 || f.actLeft <= 0 {
                    let left = inspectCap - Float(now - f.inspectStart)
                    var study = max(2.5, min(rng.range(3.5, 7.5), left))
                    if pois[pi].name == "sleeve" { study = min(study, rng.range(2.5, 4)) }   // look, and move on
                    f.act = .inspect(poi: pi, stage: 1); f.actLeft = study; f.actTime = 0; f.station = m.pos
                }
            default:  // study it: face it, nose toward it, tiny repositioning, maybe a peck
                cmd.faceYaw = yawTo
                cmd.facePitch = poi.low ? pitchTo * 0.85 : pitchTo * 0.4
                var st = nudged(&f, f.station, dt)
                if f.peckLeft > 0 {
                    f.peckLeft -= dt
                    st += simd_normalize(toP) * 1.8
                    cmd.gape = f.peckLeft > 0.12 ? 1 : 0
                } else if f.actTime > 1.5 && rng.unit() < dt * 0.18 && simd_length(toP) < 22 {
                    f.peckLeft = 0.35
                }
                cmd.target = st
                cmd.speed = 0.5 * L
                if f.actLeft <= 0 {
                    f.focus = poi.point
                    f.act = .back(goal: clampStation(m.pos - m.forward * rng.range(3, 6), L), yaw: m.yaw)
                    f.actLeft = 2.5; f.actTime = 0
                    // it has seen enough: it goes elsewhere for a while (a sleeve becomes an ordinary, rarely
                    // chosen point it may come back to later)
                    f.boredOf = (poi.point, now + Double(rng.range(40, 90)))
                    if poi.name == "sleeve" { pois[pi].weight = 0.35 }
                }
            }
        case .follow(let si, let k):
            let its = dynamicInterests().filter { $0.2 == si && $0.3 == k }
            guard let it = its.first else { nextAct(&f, after: f.act); break }
            let p = it.0
            var off = m.pos - p
            off.y *= 0.3
            let dist = simd_length(off)
            let keep = 1.4 * L
            let goal = clampStation(p + (dist > 1e-3 ? off / dist : SIMD3(0, 0, 1)) * keep, L)
            cmd.target = goal
            cmd.speed = 0.65 * L
            let toP = p - m.pos
            cmd.faceYaw = atan2(-toP.z, toP.x)
            cmd.lookRight = p; cmd.lookLeft = p
            if f.actLeft <= 0 || simd_length(toP) > 50 { nextAct(&f, after: f.act) }
        }
        // (round 5: in cover it follows none of the territory rules below)
        if case .hide = f.act { f.cmd = cmd; fish[i] = f; return }
        // room from the angelfish on the TV (FishSociety.screen): a goal that would put it on top of one is
        // moved aside, and if one sits over it while it holds station for a few seconds it moves on
        if let so = society, !so.angelfish.isEmpty, !m.puffing {
            var push = SIMD3<Float>.zero
            for a in so.angelfish {
                push += FishSociety.screenPush(cmd.target ?? m.pos, 0.5 * L, from: a.position, a.radius, margin: 8)
                push += FishSociety.screenPush(m.pos, 0.5 * L, from: a.position, a.radius, margin: 4) * 0.6
            }
            if simd_length(push) > 1e-3 {
                if var tg = cmd.target {
                    tg += push * 1.6 * L
                    tg.y = min(spec.heightBand.upperBound, tg.y)
                    cmd.target = clampStation(tg, L)
                }
                switch f.act {
                case .look, .faceGlass, .pivot, .inspect: f.crowded += dt
                default: break
                }
                if f.crowded > 1.5 { f.crowded = 0; nextAct(&f, after: .look(station: m.pos, yaw: m.yaw)) }
            } else {
                f.crowded = max(0, f.crowded - dt)
            }
        }
        // round 3: its own water. Every goal stays in the low band (an inspection may rise a little above it), so
        // the big fish's screen discs stay apart vertically; stations it holds (look, pivot, back) drift back down.
        if var tg = cmd.target, !m.puffing {
            var hi = spec.heightBand.upperBound
            if case .inspect = f.act { hi += 8 }
            if case .startled = f.act { hi += 6 }
            var atGlass = false
            if case .faceGlass = f.act { atGlass = true }
            tg.y = min(tg.y, hi)
            tg.z = min(tg.z, spec.frontBand.upperBound + (atGlass ? 4 : 0))
            cmd.target = tg
        }
        // route the goal around wood, rock and sleeves (and out of a falling sleeve's way)
        if let fl = field, let tgt = cmd.target {
            let to = tgt - m.pos
            let d = simd_length(to)
            if d > 2 {
                let want = fl.steer(position: m.pos, velocity: m.vel, forward: m.forward, desire: to / d, length: L,
                                    radius: L * 0.3, range: 0.5 * L, side: i % 2 == 0 ? 1 : -1, fallingRange: 28)
                if simd_length(want - to / d) > 0.05 {
                    cmd.target = m.pos + simd_normalize(want + SIMD3(0, 1e-5, 0)) * min(d, 0.6 * L)
                }
            }
        }
        if var tg = cmd.target, !m.puffing {
            var free = false
            switch f.act { case .startled, .puffing: free = true; case .inspect(let pi, _): free = pois[pi].name == "sleeve"; default: break }
            if !free && FishSociety.intoAngelHalf(tg.x, at: simTime) > -0.55 * L {
                tg.x = ownHalf(tg.x, L); cmd.target = tg
                // fish fix: a cruise goal over in the angelfish's half was pulled back onto the edge of its own, where
                // the puffer already sat: it hung there facing one way for 10 s. A new goal well inside its own half.
                if case .cruise = f.act, simd_length(SIMD2(tg.x - m.pos.x, tg.z - m.pos.z)) < 0.6 * L {
                    let side = -FishSociety.angelSide(at: simTime)
                    let g = SIMD3<Float>(side * rng.range(22, 56), rng.range(spec.heightBand.lowerBound + 2, spec.heightBand.upperBound - 1), rng.range(-34, -12))
                    let ng = freeGoal(g, L)
                    f.act = .cruise(goal: ng); f.actLeft = 14; f.actTime = 0
                    cmd.target = ng
                }
            }
        }
        // round 3: a way out, once chosen, is held for a moment (re-deciding every think between the give-way, the
        // breaker and the escape left it dithering on the spot, turning to and fro for a minute)
        f.commitT -= dt
        if f.commitT > 0 && !m.puffing {
            cmd.target = f.commitGoal
            cmd.speed = max(cmd.speed, 0.5 * L)
            cmd.faceYaw = nil
        }
        if f.commitT <= 0 {
        // round 3, the deadlock breaker: 3 s on an angelfish's screen disc whatever the rules did: a cruise to the
        // far side of its own half
        if !m.puffing, let so = society {
            let hit = so.angelfish.contains { simd_length(FishSociety.screen(m.pos) - FishSociety.screen($0.position)) < 0.5 * L + $0.radius + 4 }
            if hit { f.crowdT += dt } else { f.crowdT = max(0, f.crowdT - dt) }
            if f.crowdT > 3 {
                f.crowdT = -6
                let side = -FishSociety.angelSide(at: simTime)
                let g = SIMD3<Float>(side * rng.range(36, 58), rng.range(spec.heightBand.lowerBound + 2, spec.heightBand.upperBound - 2), rng.range(-30, -16))
                f.act = .cruise(goal: freeGoal(g, L)); f.actLeft = 16; f.actTime = 0
                if case .cruise(let goal) = f.act { cmd.target = goal; f.commitGoal = goal; f.commitT = 3 }
                cmd.speed = max(cmd.speed, 0.6 * L)
            }
        }
        // round 3, give way: the puffer also moves out of an angelfish's screen disc (down or aside: its water is
        // below theirs), unless it is puffed, startled or inspecting a new sleeve
        if !m.puffing, let so = society {
            var busy = false
            if case .startled = f.act, f.actTime < 1 { busy = true }
            if !busy {
                for a in so.angelfish {
                    if let out = FishSociety.giveWay(m.pos, 0.5 * L, from: a.position, a.radius * 0.95, margin: 2, prefer: -0.6,
                                                     halfWidth: tank.width / 2) {
                        var o = out
                        // the way there must be open (a stone, a sleeve): else straight along the glass away from the
                        // angelfish, else the other way; if all are shut it leaves the giving way to the angelfish
                        // (a blocked give-way had pinned both fish for two minutes, the puffer on a stone, the pair in
                        // the corner above it)
                        func open(_ q: SIMD3<Float>) -> Bool {
                            guard let fl = field else { return true }
                            for k in 1...4 {
                                let p = m.pos + (q - m.pos) * (Float(k) / 4)
                                if fl.probe(p, obstacles: fl.moving(), normalWithin: 0, stemsToo: false).d < 0.25 * L { return false }
                            }
                            return true
                        }
                        let away: Float = m.pos.x >= a.position.x ? 1 : -1
                        let side1 = SIMD3(m.pos.x + away * 0.8 * L, m.pos.y, m.pos.z), side2 = SIMD3(m.pos.x - away * 0.8 * L, m.pos.y, m.pos.z)
                        // and a way out the floor or a clamp has flattened to nothing goes sideways instead (the pair
                        // overhead could not rise, the puffer under them could not sink: both sat for a minute)
                        if !open(o) || simd_length(o - m.pos) < 0.4 * L { if open(side1) { o = side1 } else if open(side2) { o = side2 } else { continue } }
                        // its way out is down or aside, never up into the pair's water
                        o.y = min(o.y, max(m.pos.y - 2, spec.heightBand.lowerBound))
                        o.y = max(o.y, (sandHeight?(o.x, o.z) ?? 3) + 0.4 * L)
                        cmd.target = freeGoal(o, L, keepX: true)
                        f.commitGoal = cmd.target!; f.commitT = 1.5
                        cmd.speed = max(cmd.speed, 0.5 * L)
                        cmd.faceYaw = nil
                        break
                    }
                }
            }
        }
        }
        // round 3: stuck (pressed on a stone or a sleeve, its goal on the far side): after 4 s without getting
        // anywhere, a fresh goal in open water toward the middle of the tank
        // fish fix: a calm puffer that has hardly moved for 5 s (parked at the end glass with its goal clipped onto
        // itself, or nosed into the equipment) swims off to open water in its own half: calm, never frozen
        if simd_length(m.vel) < 0.08 * L && !m.puffing { f.stillT += dt } else { f.stillT = max(0, f.stillT - 2 * dt) }
        var parked = true
        switch f.act { case .hide, .puffing, .faceGlass: parked = false; default: break }
        if parked && f.stillT > 5 {
            f.stillT = 0
            let side = -FishSociety.angelSide(at: simTime)
            let g = SIMD3<Float>(side * rng.range(12, 40), rng.range(spec.heightBand.lowerBound + 2, spec.heightBand.upperBound - 1), rng.range(-32, -14))
            let ng = freeGoal(g, L)
            f.act = .cruise(goal: ng); f.actLeft = 12; f.actTime = 0
            cmd.target = ng; f.commitGoal = ng; f.commitT = 2.5
            cmd.speed = max(cmd.speed, 0.6 * L); cmd.faceYaw = nil
        }
        var cruising = false
        if case .cruise = f.act { cruising = true }
        // round 3: dithering in one patch of water (perched on a stone, its goals below it) counts as stuck too:
        // less than a third of a body in 6 s while cruising
        f.patchT += dt
        if simd_length(m.pos - f.patchAnchor) > 0.33 * L { f.patchAnchor = m.pos; f.patchT = 0 }
        if cruising && f.patchT > 6 { f.patchT = 0; f.stuck = max(f.stuck, 3.01) }
        if !m.puffing, let tg = cmd.target, simd_length(tg - m.pos) > (cruising ? 0.08 : 0.3) * L, simd_length(m.vel) < 0.08 * L {
            f.stuck += dt
        } else { f.stuck = max(0, f.stuck - dt * 2); if simd_length(m.vel) > 0.2 * L { f.escapes = 0 } }
        if f.stuck > 3, f.escapes < 2, let fl = field {
            // first a short swim out the roomiest way (under the wood arch, against a stone): the local steering
            // cannot see round a concave piece of scape
            f.stuck = 0
            f.escapes += 1
            let e = fl.escapeDirection(from: m.pos, reach: 0.9 * L)
            var g = m.pos + e * 0.9 * L
            g.z = min(g.z, -0.42 * L)
            f.act = .cruise(goal: g); f.actLeft = 3.5; f.actTime = 0
            cmd.target = g
            f.commitGoal = g; f.commitT = 2.5
        } else if f.stuck > 4 {
            f.stuck = 0
            f.escapes = 0
            let x = ownHalf(m.pos.x * 0.35 + rng.range(-20, 20), L)
            let g = SIMD3<Float>(x, rng.range(spec.heightBand.lowerBound + 4, spec.heightBand.upperBound),
                                 rng.range(spec.frontBand.lowerBound - 6, spec.frontBand.upperBound - 4))
            f.act = .cruise(goal: freeGoal(g, L)); f.actLeft = 14; f.actTime = 0
            cmd.target = freeGoal(g, L)
        }
        // round 3, the album rule: never a goal across the cover art, and out of it at once if it finds itself there
        if !m.puffing, let obs = scene?.sleeveObstacles {
            var sleeveLook2 = false
            if case .inspect(let pi, _) = f.act { sleeveLook2 = pois[pi].name == "sleeve" }
            if !sleeveLook2, FishSociety.artRuleStrict, var tg = cmd.target, let ex = FishSociety.artExit(tg, radius: 0.45 * L, obstacles: obs, ceiling: spec.heightBand.upperBound + 10, halfWidth: tank.width / 2 - 0.6 * L, includeBehind: true) {
                tg += ex.dir * ex.depth * 1.05
                cmd.target = clampStation(tg, L)
            }
        }
        // round 3: the detour may slide along an obstacle but never aims through the front glass or up out of its
        // water (a detour 1.2 L long had put goals 30 cm outside the glass: it lived pressed against it)
        if var tg = cmd.target, !m.puffing {
            tg.z = min(tg.z, -0.42 * L)
            var sleeveLook = false
            if case .inspect(let pi, _) = f.act { sleeveLook = pois[pi].name == "sleeve" }
            tg.y = min(tg.y, spec.heightBand.upperBound + (sleeveLook ? 10 : 2))
            // not into a stone: out along the surface normal
            if let hs = scene?.hardscape {
                for _ in 0..<8 {
                    let d = hs.distance(to: tg)
                    if d >= 0.26 * L { break }
                    let e: Float = 0.8
                    var g = SIMD3(hs.distance(to: tg + SIMD3(e, 0, 0)) - d, hs.distance(to: tg + SIMD3(0, e, 0)) - d,
                                  hs.distance(to: tg + SIMD3(0, 0, e)) - d)
                    g = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
                    tg += g * (0.26 * L - d + 0.5)
                }
            }
            cmd.target = tg
        }
        // round 3: a way round when the straight way to the goal is shut (a stone it sits on, the arch of layout D):
        // a breadth-first path through a 5 cm free-water grid, then the farthest waypoint it can see
        f.planAge += dt
        if let grid = pathGrid, let tg = cmd.target, !m.puffing, simd_length(tg - m.pos) > 0.5 * L {
            let obs = scene?.sleeveObstacles.filter { !$0.falling } ?? []
            let clr = 0.22 * L
            if !grid.clear(m.pos, tg, obstacles: obs, clearance: clr) {
                if simd_length(tg - f.planGoal) > 6 || f.planAge > 2 || f.plan.isEmpty {
                    f.plan = grid.path(from: m.pos, to: tg, obstacles: obs, clearance: clr) ?? []
                    f.planGoal = tg; f.planAge = 0
                }
                // drop the waypoints already reached; aim at the farthest one in sight (up to six ahead)
                while f.plan.count > 1 && simd_length(f.plan[0] - m.pos) < 4 { f.plan.removeFirst() }
                var aim: SIMD3<Float>? = nil
                for w in f.plan.prefix(6) { if grid.clear(m.pos, w, obstacles: obs, clearance: clr * 0.8) { aim = w } }
                if let a = aim ?? f.plan.first { cmd.target = a; cmd.speed = max(cmd.speed, 0.4 * L); cmd.faceYaw = nil }
            } else { f.plan = [] }
        }
        // round 3, the album rule, last word: in front of the cover art for more than a second, it leaves past the
        // nearest edge, by a planned way if the straight one is shut (between the sleeve and a stone)
        if !m.puffing, !FishSociety.mayLinger(simTime, salt: 5), let obs = scene?.sleeveObstacles, let ex = FishSociety.artExit(m.pos, radius: 0.45 * L, obstacles: obs, ceiling: spec.heightBand.upperBound + 10, halfWidth: tank.width / 2 - 0.6 * L) {
            if Self.flowDebug && stepIndex % 240 == 0 { print(String(format: "pufferart t=%.0f pos %.0f %.0f %.0f exit %.0f %.0f depth %.1f artT %.1f tgt %@ act %@ vel %.1f", simTime, m.pos.x, m.pos.y, m.pos.z, ex.dir.x, ex.dir.y, ex.depth, f.artT, cmd.target.map { String(format: "%.0f %.0f %.0f", $0.x, $0.y, $0.z) } ?? "-", String(describing: f.act).components(separatedBy: "(").first ?? "", simd_length(m.vel))) }
            f.artT += dt
            if f.artT > 1.0 {
                var out = m.pos + ex.dir * (ex.depth + 6)
                out.z = min(out.z, -0.42 * L)
                out = freeGoal(out, L, keepX: ex.dir.x != 0)
                var aim = out
                if let grid = pathGrid {
                    let still = obs.filter { !$0.falling }
                    if !grid.clear(m.pos, out, obstacles: still, clearance: 0.2 * L),
                       let path = grid.path(from: m.pos, to: out, obstacles: still, clearance: 0.2 * L), let first = path.first(where: { simd_length($0 - m.pos) > 3 }) {
                        aim = first
                    }
                }
                cmd.target = aim
                cmd.speed = max(cmd.speed, 0.6 * L)
                cmd.faceYaw = nil
            }
            // still there after 3 s (caught in the gap between a fallen sleeve and the glass): it slips out along the
            // board past the nearest edge
            if f.artT > 3 && f.ghost <= 0 {
                f.ghostDir = ex.dir
                f.ghost = min(3, (ex.depth + 4) / (0.35 * L))
                f.artT = 0
            }
        } else { f.artT = 0 }
        // fish fix 2: a target that is not a number is caught here and named in the motion log (its source fixed)
        if let t = cmd.target, !(t.x.isFinite && t.y.isFinite && t.z.isFinite) {
            AQMotionLog.write(simTime, "puffer", "NaN target in act \(String(describing: f.act).components(separatedBy: "(").first ?? "")", m.pos)
            cmd.target = m.pos
        }
        // motion 3 follow-up (it hovered head-on at the right wall for 10 s, its cruise goal at x 91, beyond the end glass):
        // every target it is given, whatever the act, stays a body length off every glass and off the album; if it faces a
        // glass from within a body length for 1.5 s it turns away and leaves toward the middle
        if lineup == nil, !m.puffing, var t = cmd.target {
            t = keepOffGlass(t, L)
            cmd.target = t
        }
        if lineup == nil, !m.puffing {
            let fw = m.forward, hx = tank.width / 2
            var facing = false
            if fw.x > 0.7 && m.pos.x > hx - L { facing = true }
            if fw.x < -0.7 && m.pos.x < -hx + L { facing = true }
            if fw.z > 0.7 && m.pos.z > -L { facing = true }
            if fw.z < -0.7 && m.pos.z < -tank.depth + L { facing = true }
            f.wallT = facing ? f.wallT + dt : 0
            if f.wallT > 1.5 {
                f.wallT = 0
                let g = keepOffGlass(SIMD3(m.pos.x * 0.4 + rng.range(-12, 12), m.pos.y, -tank.depth * 0.45), L)
                // a turn on the fins toward the open water first (backing off while facing the glass read as a hold), then on
                let st = keepOffGlass(m.pos, L)
                let to = g - m.pos
                let yawOut = atan2(-to.z, to.x)
                f.act = .pivot(station: st, yaw: yawOut); f.actLeft = 4; f.actTime = 0
                f.commitT = 0
                cmd.target = st; cmd.faceYaw = yawOut
                AQMotionLog.write(simTime, "puffer", "turns away from the glass", m.pos)
            }
        }
        f.cmd = cmd
        fish[i] = f
    }

    /// Motion 3 follow-up: a point a body length off every glass (centre), under the surface, off the album.
    private func keepOffGlass(_ p: SIMD3<Float>, _ L: Float) -> SIMD3<Float> {
        var t = p
        t.x = min(tank.width / 2 - L, max(-tank.width / 2 + L, t.x))
        t.z = min(-L, max(-tank.depth + L, t.z))
        for o in scene?.sleeveObstacles ?? [] where !o.falling {
            for _ in 0..<12 where o.distance(to: t) < L { t += SIMD3(0, 0.8, -2.0) }
        }
        t.z = min(-L, max(-tank.depth + L, t.z))
        return t
    }

    /// The station with small corrections every second or two (the slow, precise station keeping).
    private func nudged(_ f: inout Puffer, _ st: SIMD3<Float>, _ dt: Float) -> SIMD3<Float> {
        f.nudgeWait -= dt
        if f.nudgeWait <= 0 {
            f.nudgeWait = rng.range(1.0, 2.8)
            f.station = st + SIMD3(rng.range(-0.7, 0.7), rng.range(-0.5, 0.5), rng.range(-0.5, 0.5))
        }
        return simd_length(f.station - st) < 1.5 ? f.station : st
    }

    /// Eyes when not on a task: one may fixate the nearest interesting thing, the other roams.
    private func lookAbout(_ f: inout Puffer, _ cmd: inout PufferCommand, _ now: Double) {
        let m = f.motor
        var best: (SIMD3<Float>, Float)?
        for it in dynamicInterests() {
            let d = simd_length(it.0 - m.pos)
            let score = it.1 / (1 + d / 25)
            if score > (best?.1 ?? 0.05) { best = (it.0, score) }
        }
        for p in pois where p.name == "bubbles" {
            let d = simd_length(p.point - m.pos)
            if d < 60 { let s = 0.25 / (1 + d / 25); if s > (best?.1 ?? 0.05) { best = (p.point + SIMD3(0, 8 * sin(Float(now)), 0), s) } }
        }
        guard let b = best else { return }
        let toB = b.0 - m.pos
        let onRight = simd_dot(toB, m.right) > 0
        if onRight { cmd.lookRight = b.0 } else { cmd.lookLeft = b.0 }
    }

    /// Round 3: an x in the puffer's half of the picture (FishSociety.angelSide), at least a third of a body
    /// length past the middle.
    private func ownHalf(_ x: Float, _ L: Float) -> Float {
        if !Self.territories { return max(-tank.width / 2 + 0.6 * L, min(tank.width / 2 - 0.6 * L, x)) }
        let side = -FishSociety.angelSide(at: simTime)
        let lim = tank.width / 2 - 0.6 * L
        var v = x * side
        if v < 0.6 * L { v = 0.6 * L + abs(v) * 0.4 }
        return min(lim, v) * side
    }

    /// Round 3: a goal in open water of its own band and half: the given point if it has room (a third of a body
    /// from wood, rock and sleeves), else the nearest variant that has (other depths, then other x in its half).
    /// Goals inside the front stones had left it parked on top of them, above its water, for minutes.
    private func freeGoal(_ g: SIMD3<Float>, _ L: Float, keepX: Bool = false) -> SIMD3<Float> {
        func room(_ q: SIMD3<Float>) -> Float {
            var r = scene?.hardscape?.distance(to: q) ?? 1e3
            for o in scene?.movingObstacles ?? [] { r = min(r, o.distance(to: q)) }
            return r
        }
        var c = clampStation(g, L)
        c.y = min(c.y, spec.heightBand.upperBound + 2)
        // not behind (or in front of) a standing sleeve's art: it would press against the board to get there
        if let obs = scene?.sleeveObstacles, let ex = FishSociety.artExit(c, radius: 0.45 * L, obstacles: obs, ceiling: spec.heightBand.upperBound + 2,
                                                                          halfWidth: tank.width / 2 - 0.6 * L, includeBehind: true) {
            c += ex.dir * (ex.depth + 2)
            c = clampStation(c, L)
        }
        if room(c) >= 0.35 * L { return c }
        let zs: [Float] = [spec.frontBand.upperBound, (spec.frontBand.lowerBound + spec.frontBand.upperBound) / 2, spec.frontBand.lowerBound, spec.frontBand.lowerBound - 8]
        let ys: [Float] = [c.y, (spec.heightBand.lowerBound + spec.heightBand.upperBound) / 2, spec.heightBand.upperBound]
        let xs: [Float] = keepX ? [0, 10, -10] : [0, 14, -14, 28, -28, 42, -42]
        for dx in xs { for z in zs { for y in ys {
            var q = SIMD3(keepX ? c.x + dx : ownHalf(c.x + dx, L), y, z)
            q = clampStation(q, L)
            q.y = min(q.y, spec.heightBand.upperBound + 2)
            if room(q) >= 0.35 * L { return q }
        } } }
        return c
    }

    private func clampStation(_ p: SIMD3<Float>, _ L: Float) -> SIMD3<Float> {
        var s = p
        s.x = min(tank.width / 2 - 0.6 * L, max(-tank.width / 2 + 0.6 * L, s.x))
        s.z = min(-0.32 * L, max(-tank.depth + 0.6 * L, s.z))
        let floor = (sandHeight?(s.x, s.z) ?? 3) + 0.35 * L
        s.y = min(tank.waterline - 0.4 * L, max(floor, s.y))
        if let hs = scene?.hardscape { for _ in 0..<10 where hs.distance(to: s) < 0.45 * L { s += SIMD3(0, 1.5, 1.5) } }
        // never a station inside or right against a sleeve: out in front of it
        for o in scene?.sleeveObstacles ?? [] where !o.falling {
            for _ in 0..<12 where o.distance(to: s) < 0.6 * L { s += SIMD3(0, 0.8, 2.0) }
        }
        s.z = min(-0.32 * L, s.z)
        return s
    }

    private func nextAct(_ f: inout Puffer, after prev: Act) {
        let m = f.motor
        let L = m.L
        f.actTime = 0
        f.peckLeft = 0
        f.glassYaw = -Float.pi / 2
        // between acts a puffer often turns on the spot or backs up a touch
        if case .pivot = prev {} else if case .back = prev {} else if rng.unit() < 0.35 {
            if rng.unit() < 0.5 {
                let yaw = aqWrap(m.yaw + (rng.unit() < 0.5 ? 1 : -1) * rng.range(0.6, 2.2))
                f.act = .pivot(station: m.pos, yaw: yaw); f.actLeft = 4
            } else {
                f.act = .back(goal: clampStation(m.pos - m.forward * rng.range(2.5, 5), L), yaw: m.yaw); f.actLeft = 4
            }
            return
        }
        // just lost interest in something: swim off to the other side of the tank first
        if let b = f.boredOf, case .back = prev, simTime < b.until {
            let away: Float = m.pos.x > 0 ? -1 : 1
            let L2 = tank.width / 2 - 1.2 * L
            let x = ownHalf(max(-L2, min(L2, m.pos.x + away * rng.range(35, 60))), L)
            let y = rng.range(spec.heightBand.lowerBound, spec.heightBand.upperBound)
            let z = rng.range(spec.frontBand.lowerBound, spec.frontBand.upperBound)
            f.act = .cruise(goal: freeGoal(SIMD3(x, y, z), L)); f.actLeft = 14
            return
        }
        // a strong interest nearby: follow it
        let ints = dynamicInterests().filter { $0.2 != 101 && FishSociety.intoAngelHalf($0.0.x, at: simTime) < 0 }   // a glance at the angelfish, never a shadow; its own half
        if let it = ints.max(by: { $0.1 / (1 + simd_length($0.0 - m.pos) / 25) < $1.1 / (1 + simd_length($1.0 - m.pos) / 25) }),
           it.1 / (1 + simd_length(it.0 - m.pos) / 25) > 0.25, rng.unit() < 0.5 {
            f.act = .follow(source: it.2, index: it.3); f.actLeft = rng.range(4, 10)
            return
        }
        // round 4: a tour. Every half minute or so it sets off for somewhere well across the tank (at 1.3x it had
        // kept to one patch for minutes: short cruise legs, each turned back by the wood in its way)
        if !Self.territories && simTime - f.lastTour > Double(rng.range(25, 45)) {
            f.lastTour = simTime
            let L2 = tank.width / 2 - 1.2 * L
            var g = m.pos
            for _ in 0..<8 {
                g = SIMD3(rng.range(-L2, L2), rng.range(spec.heightBand.lowerBound, spec.heightBand.upperBound + 8),
                          rng.range(spec.frontBand.lowerBound - 12, spec.frontBand.upperBound))
                if abs(g.x - m.pos.x) > 45 { break }
            }
            f.act = .cruise(goal: freeGoal(g, L)); f.actLeft = 30
            return
        }
        let r = rng.unit()
        if r < 0.34 {
            // cruise along the front glass, turning back near the ends
            let L2 = tank.width / 2 - 1.2 * L
            if m.pos.x > L2 - 15 { f.cruiseDir = -1 } else if m.pos.x < -L2 + 15 { f.cruiseDir = 1 } else if rng.unit() < 0.25 { f.cruiseDir *= -1 }
            var x = max(-L2, min(L2, m.pos.x + f.cruiseDir * rng.range(18, 55)))
            x = ownHalf(x, L)
            let y = max(spec.heightBand.lowerBound, min(spec.heightBand.upperBound, m.pos.y + rng.range(-10, 10)))
            let z = rng.range(spec.frontBand.lowerBound, spec.frontBand.upperBound)
            f.act = .cruise(goal: freeGoal(SIMD3(x, y, z), L)); f.actLeft = 20
        } else if r < 0.5 {
            f.act = .look(station: m.pos, yaw: m.yaw); f.actLeft = rng.range(2, 5.5)
        } else if r < 0.62 {
            f.act = .faceGlass(station: clampStation(SIMD3(m.pos.x, m.pos.y, min(m.pos.z, -7)), L)); f.actLeft = rng.range(3, 7)
        } else if r < 0.92, !pois.isEmpty {
            // inspect: nearer and heavier points more likely, not the same one twice running
            var wsum: Float = 0
            var ws = [Float]()
            for (k, p) in pois.enumerated() {
                let d = simd_length(p.stand - m.pos)
                var w = k == f.lastPOI ? 0 : p.weight / (1 + d / 35)
                if FishSociety.intoAngelHalf(p.stand.x, at: simTime) > -6 && p.name != "sleeve" { w *= 0.08 }   // round 3: its own half
                if let b = f.boredOf, simTime < b.until, simd_length(p.point - b.p) < 25 { w = 0 }
                ws.append(w); wsum += w
            }
            var pick = rng.unit() * wsum
            var k = 0
            for (j, w) in ws.enumerated() { if pick < w { k = j; break }; pick -= w; k = j }
            f.lastPOI = k
            f.act = .inspect(poi: k, stage: 0); f.actLeft = 8; f.inspectStart = simTime
        } else {
            let g = SIMD3<Float>(ownHalf(rng.range(-tank.width / 2 + 25, tank.width / 2 - 25), L), rng.range(spec.heightBand.lowerBound, spec.heightBand.upperBound), rng.range(-34, -18))
            f.act = .cruise(goal: freeGoal(g, L)); f.actLeft = 18
        }
    }
}


// MARK: - Round 4: visits (AquariumPopulation)

extension AquariumPuffer: AquariumVisitorGroup {
    public var visitorCount: Int { fish.count }
    public func visitState(_ i: Int) -> FishVisitState { fish[i].visit.state }
    public func beginLeaving(_ i: Int, door: SIMD3<Float>) { fish[i].visit.leave(door: door) }
    public func beginArriving(_ i: Int, door: SIMD3<Float>, toward: SIMD3<Float>) {
        fish[i].visit.arrive(door: door, toward: toward)
        fish[i].motor.pos = door
        let d = toward - door
        fish[i].motor.yaw = atan2(-d.z, d.x)
        fish[i].motor.vel = .zero
        fish[i].station = toward
        fish[i].act = .look(station: toward, yaw: fish[i].motor.yaw)
        fish[i].actLeft = 8
        fish[i].pendingStartle = nil
        fish[i].anchor = door; fish[i].pinT = 0; fish[i].ghost = 0
        fish[i].shade?.set(1)
    }
    public func setAway(_ i: Int) {
        fish[i].visit.goAway()
        fish[i].node.isHidden = true
        fish[i].shade?.set(1)
    }
}


// MARK: - Round 4, second pass: the puffer in the net

extension AquariumPuffer {
    /// The net's catch goes to the puffer on about half the visits that plan one (decided from the net's own release
    /// time, so deterministic), when it is in view and near enough to be scooped.
    fileprivate func netClaimCheck() {
        guard let net = scene?.net else { netDone = false; if netCatch != nil { netFinish() }; return }
        guard netCatch == nil, !netDone, society?.netClaim == nil, net.catchPlan == .wriggleFree || net.catchPlan == .leapFromNet,
              net.phase == .entering || net.phase == .reaching else { return }
        let nv = FishNetView(net)
        guard nv.inWater(waterline: tank.waterline) else { return }
        netDone = true
        let pick = Int((net.releaseTime * 7.31).truncatingRemainder(dividingBy: 2))
        guard pick == 0, let i = fish.indices.first(where: { !fish[$0].visit.isAway && !fish[$0].visit.isVisiting }),
              simd_length(fish[i].motor.pos - net.hoopCenter) < 75 else { return }
        society?.netClaim = "puffer"
        var c = FishNetCatch(fish: i, plan: net.catchPlan)
        c.bagUV = SIMD3(0, -0.4, 0.6)
        netCatch = c
    }

    /// Before it is scooped it swims, unaware, into the hoop's way; then it is the net's.
    fileprivate func netStep(_ h: Float) {
        guard var c = netCatch else { return }
        let i = c.fish
        var m = fish[i].motor
        let L = m.L
        let wl = tank.waterline
        c.t += h
        let nv = scene?.net.map(FishNetView.init)
        if nv == nil && (c.stage == .drawn || c.stage == .inBag) { c.stage = c.pos.y > wl ? .air : .dive; c.t = 0; c.vel = .zero }
        let wasAbove = c.pos.y > wl
        switch c.stage {
        case .marked, .done, .squirt: break
        case .drawn:
            let k = min(1, c.t / 0.7)
            let target = nv!.bagPoint(u: c.bagUV.x, v: c.bagUV.y, w: c.bagUV.z)
            c.pos = c.from + (target - c.from) * (k * k * (3 - 2 * k))
            if k >= 1 { c.stage = .inBag; c.t = 0; m.startPuff() }
        case .inBag:
            var low = c.bagUV, ly: Float = 1e9
            for u in [-0.4, 0, 0.4] as [Float] { for v in [-0.5, 0, 0.5] as [Float] { for w in [0.5, 0.75] as [Float] {
                let y = nv!.bagPoint(u: u, v: v, w: w).y
                if y < ly { ly = y; low = SIMD3(u, v, w) }
            } } }
            c.bagUV += (low - c.bagUV) * min(1, h * 2)
            c.thrash = 0.3 + 0.5 * max(0, sin(c.t * 1.7))
            c.pos = nv!.bagPoint(u: c.bagUV.x + 0.1 * sin(c.t * 3) * c.thrash, v: c.bagUV.y, w: c.bagUV.z)
            if !m.puffing && m.inflate < 0.3 && c.t < 1.5 { m.startPuff() }
            netAir = c.pos.y > wl ? netAir + h : 0
            let net = nv!.net
            if c.plan == .wriggleFree && simTime >= net.releaseTime - 0.8 {
                // it bumbles out over the rim (no squirt for a ball): a slow roll out and down
                c.stage = .dive; c.t = 0; c.vel = nv!.fwd * 18 + SIMD3(0, -6, 0)
            } else if c.plan == .leapFromNet && c.pos.y <= wl && simTime >= net.releaseTime {
                // QA (round 4): released with the bag still under water: it rolls out over the rim (no fall through the bed)
                c.stage = .dive; c.t = 0; c.vel = nv!.fwd * 18 + SIMD3(0, -6, 0)
            } else if c.plan == .leapFromNet && ((c.pos.y > wl + 1 && netAir > 0.4) || simTime >= net.releaseTime) {
                // dropped back: it tips out of the bag and falls in, a ball
                c.stage = .air; c.t = 0
                c.vel = SIMD3(net.hoopCenter.x > 0 ? -25 : 25, 30, 8)
            }
        case .air:
            c.vel.y -= 981 * h
            c.pos += c.vel * h
            if c.pos.y < wl && !wasAbove && c.vel.y < 0 {
                c.stage = .bob; c.t = 0; c.vel *= 0.3   // QA: sinking under water without ever clearing it
            } else if c.pos.y < wl && wasAbove {
                scene?.splashes.append(AquariumSplash(x: c.pos.x, z: c.pos.z, strength: 0.55, entering: true))
                c.stage = .bob; c.t = 0; c.vel *= 0.3
            }
        case .bob:
            // puffed, it bobs back up and floats at the surface, rolling helplessly, until the puff lets go
            let r = L * (0.3 + 0.25 * m.inflate)
            let target = wl - r * 0.3 + 0.5 * sin(c.t * 2.6)   // a puffed ball floats with its back at the surface
            c.vel.y += (target - c.pos.y) * 30 * h - c.vel.y * 4 * h
            c.vel.x *= exp(-h / 0.8); c.vel.z *= exp(-h / 0.8)
            c.pos += c.vel * h
            m.roll = 0.35 * sin(c.t * 1.9); m.pitch = 0.2 * sin(c.t * 1.3 + 1)
            if c.t > 5.5 || (!m.puffing && c.t > 2) { c.stage = .done }
        case .dive:
            c.vel *= exp(-h / 0.6)
            c.pos += c.vel * h
            if c.t > 0.8 { c.stage = .done }
        }
        // QA (round 4): inside the glass and above the bed in every stage
        do {
            let mx = tank.width / 2 - L * 0.4, zf = -L * 0.4, zb = -tank.depth + L * 0.4
            c.pos.x = max(-mx, min(mx, c.pos.x)); c.pos.z = max(zb, min(zf, c.pos.z))
            if let sh = sandHeight { c.pos.y = max(c.pos.y, sh(c.pos.x, c.pos.z) + L * 0.3) }
        }
        m.pos = c.pos
        m.vel = c.vel
        if c.stage == .inBag || c.stage == .drawn { m.roll = 0.5 * sin(c.t * 2.2) * c.thrash; m.pitch = 0.3 * sin(c.t * 1.5) }
        fish[i].motor = m
        if c.stage == .done { netFinish() } else { netCatch = c }
    }

    fileprivate func netFinish() {
        if let c = netCatch {
            let i = c.fish
            fish[i].motor.pos.y = min(fish[i].motor.pos.y, tank.waterline - fish[i].motor.L * 0.3)
            if fish[i].node.parent !== node { node.addChildNode(fish[i].node) }
            // it hides a while: a startle away from where it was caught
            fish[i].pendingStartle = (simTime + 0.05, c.pos + SIMD3(0, 0, 5), 0.8)
        }
        netCatch = nil
    }

    /// Marked: steer into the hoop's way; scooped when the mouth is on it. (Called from think, per fish.)
    fileprivate func netMarked(_ i: Int) {
        guard var c = netCatch, c.fish == i, c.stage == .marked, let net = scene?.net else { return }
        let nv = FishNetView(net)
        let m = fish[i].motor
        let d = nv.distance(m.pos)
        fish[i].cmd.target = net.hoopCenter + net.velocity * 0.5
        fish[i].cmd.speed = max(fish[i].cmd.speed, spec.cruiseBL * m.L)
        fish[i].cmd.faceYaw = nil
        if d < 0.4 * m.L || (net.phase == .scooping && net.phaseTime > 1.0) || net.phase == .lifting {
            c.stage = .drawn; c.t = 0; c.from = m.pos; c.pos = m.pos
        }
        netCatch = c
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
