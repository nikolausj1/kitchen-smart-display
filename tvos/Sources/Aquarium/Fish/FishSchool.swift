import Foundation
import SceneKit
import simd

// A group of fish of one species as one AquariumAnimals component, with its brain:
//
// - school level: travel (toward a roaming goal), mill (loose, slow, individually busy) and pause
//   (hovering on the pectorals, facing into the current, holding station and shuffling), chosen from the
//   seeded generator;
// - per fish: boids over the nearest few neighbours (topological, as real schools are), alignment
//   outweighing cohesion (KSK 6.7), separation, a little goal seeking and a smooth personal wander,
//   glass, floor and surface avoidance by look-ahead, wood, rock, sleeves and the plants' firm stems
//   (FishObstacleField: they weave round stems), and a depth preference;
// - the other species (FishSociety): the school parts round the angelfish and the puffer, more in front
//   of a moving one and round a puffed one, and bolts from a fish coming at it fast (a chase);
// - small life: individual darts, pecks at the sand and at stems, now and then a yawn, a rare scratch
//   (a dive to the sand, a roll onto one flank and a flick along it);
// - disturbances (`react(to:)`, and any new entry in context.disturbances): each fish in reach
//   C-starts away after a short latency that grows with distance (the startle ripples through the
//   school), the school flashes, bolts, tightens and shelters. Each fish's fear fades on its own clock
//   (boldness), and it schools mostly with fish about as frightened as itself, so the return is
//   staggered: a few bold scouts go to look first, then small groups, then the stragglers.
//
// Deterministic: fixed 1/120 s steps from t = 0 (a seek backwards re-simulates).

public final class AquariumFishSchool: AquariumAnimals {
    /// Integration: the one-line switch for the batched schools (`FishBatch`: two draws per school). false: a node per
    /// fish, the old way (`AQ_FISH_BATCH=0` does the same for one run).
    public static var batchByDefault = true
    /// Brightfish-2: set a shader value on the batch's own material copies (the grade's pale-fish level); returns the
    /// materials set (none when the school is not batched).
    @discardableResult
    public func setBatchMaterialValue(_ v: Any, forKey k: String) -> [SCNMaterial] {
        let ms = batch?.node.geometry?.materials ?? []
        for m in ms { m.setValue(v, forKey: k) }
        return ms
    }
    public let node = SCNNode()
    public let species: FishSpecies
    /// Optional signed distance to the hardscape (cm, positive outside), for avoidance.
    public var obstacle: ((SIMD3<Float>) -> Float)?
    /// The other species (set by AquariumCast, or by hand). The school publishes itself here too.
    public var society: FishSociety?
    /// Where the school is (centroid of the fish, true cm). For look development framing.
    public private(set) var centroid = SIMD3<Float>(0, 35, -25)
    /// Look development: pin fish i at lineup[i], facing right (side on to the camera), swimming in
    /// place at cruising speed (a treadmill), so methods can be compared side by side.
    public var lineup: [SIMD3<Float>]? { didSet { reset() } }
    /// Look development: the gait the line-up swims with.
    public var lineupGait: FishGait = .steady
    /// Look development: the heading of the line-up (0 = facing right, side on).
    public var lineupYaw: Float = 0 { didSet { reset() } }
    /// Look development (silverdollar): odd line-up fish face the other way, so one still shows both flanks.
    public var lineupFlipOdd = false { didSet { reset() } }
    /// Round 4: drawn in the mirror passes (the surface underside, the side panes). Off on the lean preset so a big
    /// school fits the GPU budget (each tetra was drawn four more times: shadow and three mirrors).
    public var mirrored = true { didSet { mirrorDirty = true } }
    private var mirrorDirty = true
    /// Triangles in one fish of each template.
    public var triangleCounts: [Int] { templates.map { $0.triangleCount } }

    enum Mode { case travel, mill, pause }

    /// A small errand of one fish: pecking at the sand or a stem, or scratching a flank on the sand.
    private enum Errand {
        case none
        case peck(target: SIMD3<Float>, pecks: Int, clock: Float, left: Float)
        case scratch(target: SIMD3<Float>, phase: Int, clock: Float, side: Float)
        /// Overnight motion pass (the clown loach): settle on the sand and lie there at an odd angle, often right over on
        /// a flank, then right itself and go.
        case rest(target: SIMD3<Float>, roll: Float, clock: Float, dur: Float)
    }

    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let masks: [FishUniformMask]
        let id: Int
        let personal: Float          // speed personality
        var pendingStartle: (time: Double, away: Float, strength: Float)?
        var intent = FishIntent()
        var flow = SIMD3<Float>.zero
        /// An individual dart: a quick turn and burst to a new spot, then back to the school.
        var dartLeft: Float = 0
        var dartWait: Float = 4
        var dartDir = SIMD3<Float>(1, 0, 0)
        /// Personal fright (0...1) and how fast it fades (s): bold fish rejoin first, shy ones last.
        var fear: Float = 0
        var fearTau: Float = 10
        /// Albumfish: its own memory of the album (FishAlbumFear: the startle, the berth from a moving board, the visit).
        var albumFear = FishAlbumFearState(salt: 0)
        /// Which way it turns when it meets a surface head-on.
        var side: Float = 1
        var errand = Errand.none
        var peckWait: Float = 20
        var yawnWait: Float = 120
        var scratchWait: Float = 120
        /// Seconds a big fish has been pressing it (a chase): a C-start when it gets too close.
        var pressed: Float = 0
        /// Round 4: its visit (leaving into the murk at the back, away, coming back out of it) and its shade.
        var visit = FishVisit()
        var shade: FishShade? = nil
        /// Round 4 liveliness: a slow personal tempo (some fish drift, some are busy) and a hang in the flow.
        var tempo: Float = 1
        /// Round 4, second pass: its sub-group (the shoal splits into two or three and rejoins) and its own height in
        /// the school (the school has volume, not a sheet).
        var group = 0
        var depthBias: Float = 0
        /// Round 4: feeding (its rush speed in cruise multiples while it goes for a bit, 0 otherwise) and the open mouth.
        var feedSpeed: Float = 0
        var gapeLeft: Float = 0
        var feedCooldown: Float = 0
        /// Round 4: aggression (tiger barbs nip, rams hold a patch and lip-lock): the next one, a chase under way, home.
        var aggroWait: Float = 30
        var chaseLeft: Float = 0
        var chaseTarget = SIMD3<Float>.zero
        var home: SIMD3<Float>?
        var lock: Float = 0
        var ride = 0              // round 4: play in the bubble column (0 none, 1 in, 2 lifted, 3 peel off)
        var rideT: Float = 0
        var aggroStage = 0
        var aggroT: Float = 0
        var victim = -1
        var bigVictim: SIMD3<Float>?
        /// Round 4: wedged-fish rescue (where it was, how long it has not moved, a slip out in progress).
        var anchor = SIMD3<Float>.zero
        var pinT: Float = 0
        var ghost: Float = 0
        var ghostDir = SIMD3<Float>(0, 1, 0)
        var hang: Float = 0
        var hangWait: Float = 20
        /// Tap the glass, round 5: boldness 0...1 (from fearTau), its cover after the last knock, and whether it is
        /// still holding there (the scene's fright clock lets it out; the spot stays as the home of its wary return).
        var boldness: Float = 0.5
        var hideSpot: SIMD3<Float>?
        /// A big fish with no spot that hides its whole body retreats into the murk at the back and fades there.
        var hideInMurk = false
        var hideMurk: Float = 0
        var hideHold = false
        /// A big fish's scripted dash to cover (FishPanic.swift): position follows the curve, the motor animates the swim.
        var bolt: FishBolt?
        /// Overnight motion pass: how low its centre may sit over the sand (body lengths; a loach lying on its side
        /// sits lower than an upright fish), and the loach's glass dance (legs left, going up or down, its start delay).
        var keel: Float = 0.3
        var keelT: Float = 0.3
        var danceLegs = 0
        var danceUp = true
        var danceDelay: Float = 0
        var danceFromX: Float = 0     // fish fix: where the current leg of the glass dance began
        var danceLegT: Float = 0      // fish fix: time on the current leg
        var dirSmooth = SIMD3<Float>(1, 0, 0)   // fish fix: the big disc's smoothed wish
        /// Motion 3: how long it has been beating hard while getting nowhere (pressed into a glass corner, a stone)
        var stallT: Float = 0
        var stallHold: Float = 0
        /// Motion 3 follow-up: the smoothed velocity the stems' collision push gave it (cm/s), which its brain steers along
        var pushV = SIMD3<Float>.zero
    }

    private let templates: [FishTemplate]
    /// Draw calls (species stream): the whole school in one geometry, two draws (FishBatch.swift). nil: a node per fish.
    private var batch: FishBatch?
    private let tank: AquariumTankSpec
    private weak var scene: AquariumScene?
    private let baseRandom: AquariumRandom
    private let count: Int
    private let start: SIMD3<Float>
    /// Unique to this school instance (its label and species, hashed), so hide claims and fright clocks of different
    /// schools never collide; the fish index is added to it. Deterministic across runs.
    private let hideSalt: Int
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
    /// Albumfish: how this species takes the album coming and going (FishAlbumFear).
    private lazy var temper = FishTemperament.named(species.id)
    private var sandHeight: ((Float, Float) -> Float)?
    private var flowField: AquariumFlowField?
    private let field: FishObstacleField
    /// Where the school shelters while frightened (away from the disturbance, low and back).
    private var refuge = SIMD3<Float>(0, 25, -40)
    /// Where the last scare was: once calm, the fish drift back to look (the bold ones first).
    private var curiosity: SIMD3<Float>?
    /// Absolute margins (glass, floor, reach) grow with the fish.
    private let K: Float
    /// Round 4, the net (FishNet.swift): the fish it catches, whether it is in the water, one catch per visit.
    private var netCatch: FishNetCatch?
    private var netWasIn = false
    private var netPlanDone = false
    private var publishedCatch = false
    private var netBrush: Float = 0
    private var netNow: FishNetView?
    private var looking = false
    private var feedSeen: Double = -1
    private var nipSeen: Double = -1
    private var lockWait: Float = 90
    private var meetSpot: SIMD3<Float>?
    private var meetLeft: Float = 0
    /// Round 4: one staged nip at a time per school, spaced so each is noticed.
    private var aggroSchoolWait: Float = 15
    private var rideWait: Float = 20
    private var burstSeen: Double = -1
    /// Round 4: the sticker (owner: "Stickers peel off over a long song and a fish carries one away").
    private var stickerCarrier: Int?
    private var stickerHeld = false
    private var stickerChasers: [Int] = []
    private var stickerT: Float = 0
    private var feedBites = 0
    /// Overnight motion pass: the clown loaches' dash up and down the glass together (where, how high, the next one).
    private var danceX: Float = 0
    private var danceTop: Float = 30
    private var danceWait: Float = 40
    private var isLoach: Bool { species.id == "clownloach" }
    private var netBrushFish = 0
    private var netAirTime: Float = 0
    /// Fish fix: the body's half height in body lengths (from the mesh), kept under the waterline with a centimetre spare.
    private var halfBL: Float = 0.3
    /// Look development (AQ_MOTION_LOG): how far the collision passes moved each big fish since the last log line (cm).
    private var pushAcc: [Float] = []
    /// Motion 3 look development: how often (and how far) the bodies of bigger fish pushed this school's fish out, and the
    /// least bent-body album clearance, since the last summary line.
    private var bodyPushN = 0
    private var bodyPushSum: Float = 0
    private var albumLow: Float = 1e4

    public static let step: Double = 1.0 / 120.0

    /// - Parameters:
    ///   - species: already scaled (`FishSpecies.scaled(by:)`) for a bigger than life cast.
    ///   - methods: the build method per fish, cycled (one entry for a uniform school; several for a line-up).
    ///   - center: where the school starts (true cm).
    public init?(scene: AquariumScene, species: FishSpecies = .cardinalTetra, methods: [FishMethod], count: Int = 25,
                 center: SIMD3<Float> = SIMD3(0, 34, -24), label: String = "fish.tetra") {
        self.species = species
        self.tank = scene.tank
        self.scene = scene
        self.count = count
        self.start = center
        K = species.sizeScale
        var hsh: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in (label + "/" + species.id).utf8 { hsh = (hsh ^ UInt64(b)) &* 0x100_0000_01b3 }
        hideSalt = Int(truncatingIfNeeded: hsh >> 40) &* 1024
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        var t = [FishTemplate]()
        for m in methods { guard let tp = FishTemplate.make(species, method: m, scene: scene) else { return nil }; t.append(tp) }
        templates = t
        halfBL = t.map { $0.halfHeightBL }.max() ?? 0.3
        // (AQ_FISH_BATCH=0: a node per fish, the old way; a line-up keeps its nodes)
        if t.count == 1, AquariumFishSchool.batchByDefault, ProcessInfo.processInfo.environment["AQ_FISH_BATCH"] != "0", let b = FishBatch(template: t[0], count: count) {
            batch = b
        }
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
        goal = start; goalAge = 0; alarm = 0; curiosity = nil; looking = false
        // (look development: AQ_LOACH_DANCE=t starts the loaches' first glass dance at scene time t)
        if isLoach { danceWait = Float(ProcessInfo.processInfo.environment["AQ_LOACH_DANCE"] ?? "") ?? rng.range(30, 90) }
        netCatch = nil; netWasIn = false; netPlanDone = false; netBrush = 0
        seenDisturbances.removeAll(); external.removeAll()
        let heading = rng.range(-Float.pi, Float.pi)
        for i in 0..<count {
            let tp = templates[i % templates.count]
            let L = species.lengthCM * max(0.8, 1 + species.lengthSpread * rng.gauss())
            var p = start + SIMD3(rng.gauss() * 7, rng.gauss() * 3, rng.gauss() * 5) * K
            p.z = min(-3 * K, max(-tank.depth + 3 * K, p.z))
            var yaw0 = heading + rng.gauss() * 0.35
            if let lu = lineup, i < lu.count { p = lu[i]; yaw0 = lineupYaw + (lineupFlipOdd && i % 2 == 1 ? .pi : 0) }
            // round 4: never born inside a stone or under a ledge (a rummy-nose spawned under layout C's left ledge stayed
            // wedged there): up and out until the field says it is clear
            if lineup == nil, let ob = obstacle {
                var k = 0
                while ob(p) < 0.8 * species.lengthCM && k < 30 { p.y += 1.5; p.z = min(-3, p.z + 0.5); k += 1 }
                // fish fix: never born through the surface (a discus spawned in the wood rose to 64.6 cm, its back out of
                // the water, and the pair started the song pinned in the top corner): under the waterline, then in
                // toward the middle of the tank until clear
                let capY = tank.waterline - 1 - halfBL * L - 1.5 * L
                if p.y > capY {
                    p.y = min(p.y, max(species.depthBand.lowerBound, capY))
                    var j = 0
                    while ob(p) < 0.8 * species.lengthCM && j < 40 { p.x -= (p.x > 0 ? 1 : -1) * 2; j += 1 }
                }
            }
            let (n, g) = tp.instance(lengthCM: L)
            if batch == nil || lineup != nil { node.addChildNode(n) }   // (batched: the node stays out of the scene)
            let m = FishMotor(species: species, length: L, position: p, yaw: yaw0, rng: rng.fork("fish\(i)"))
            var f = Fish(motor: m, node: n, geometry: g, masks: tp.uniformMasks, id: i, personal: 0.85 + 0.3 * rng.unit())
            f.dartWait = rng.range(2, 14)
            f.albumFear = FishAlbumFearState(salt: hideSalt &+ i)
            // boldness: a few bold fish get over a fright in seconds, the shy ones take most of a minute
            // (round 3: a wider spread, so two or three bold scouts peek out within 10 to 15 s, most are back by a minute)
            let bu = rng.unit()
            f.fearTau = 2.2 + 16 * pow(bu, 2.0)
            // tap the glass: the same boldness as a 0...1 number for the scene's fright clock (a tenth are the scouts)
            f.boldness = 1 - bu
            f.side = rng.unit() < 0.5 ? 1 : -1
            f.peckWait = rng.range(6, 40)
            f.yawnWait = rng.range(40, 220)
            f.scratchWait = species.id == "clownloach" ? rng.range(12, 40) : rng.range(50, 240)
            f.shade = FishShade(node: n)
            f.aggroWait = rng.range(8, 40)
            f.tempo = 0.8 + 0.4 * rng.unit()
            f.group = i % 3
            f.depthBias = rng.gauss() * 7 * K
            f.hangWait = rng.range(8, 40)
            fish.append(f)
        }
        // categories: the parent was marked reflected when attached; keep new children in step
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
        batch?.node.categoryBitMask = mask
        mirrorDirty = true
    }

    // MARK: disturbances

    /// Startle the school: each fish in reach C-starts away after a latency that grows with its
    /// distance, the school's alarm rises and decays over tens of seconds.
    public func react(to d: AquariumDisturbance) {
        let reach = (25 + 60 * d.strength) * sqrt(K)
        var any = false
        let tap = d.glassTap
        let glass = tap != nil && scene?.fright != nil
        for i in fish.indices {
            if fish[i].visit.isAway { continue }
            let m = fish[i].motor
            let d = d.felt(at: m.pos)   // tap the glass (AquariumTapGlass.swift): the whole tank flinches
            let r = simd_length(m.pos - d.position)
            if r > reach && !glass { continue }
            any = true
            // albumfish: the album's events reach each fish through FishAlbumFear (scaled by its distance, the event's
            // violence, how recently the tank was last scared, the species); the school keeps its alarm and refuge below
            if tap == nil && d.strength >= 0.5 && FishAlbumFear.enabled { continue }
            let k = max(0, 1 - r / reach)
            // latency: a Mauthner reflex is fast; neighbours copy the movement a beat later
            let lat = Double(0.012 + 0.03 * rng.unit() + r / 320)
            var away = d.position - m.pos
            away = SIMD3(-away.x, 0, -away.z)
            if simd_length(away) < 1e-3 { away = SIMD3(cos(m.yaw), 0, -sin(m.yaw)) }
            var yawAway = atan2(-away.z, away.x) + rng.gauss() * 0.45
            // keep off the glass: if fleeing would hit a wall, curve along it
            let probe = m.pos + SIMD3(cos(yawAway), 0, -sin(yawAway)) * 15 * K
            if abs(probe.x) > tank.width / 2 - 4 * K || probe.z > -3 * K || probe.z < -tank.depth + 3 * K { yawAway += (rng.unit() < 0.5 ? 1 : -1) * 1.2 }
            fish[i].pendingStartle = (d.time + lat, yawAway, max(0.35, min(1, d.strength * (0.5 + k))))
            fish[i].fear = max(fish[i].fear, min(1, d.strength * (0.6 + 0.6 * k)))
            fish[i].errand = .none
            fish[i].motor.gapeBias = 0; fish[i].motor.rollBias = 0
            if glass { chooseCover(i, tap: tap!) }
        }
        if glass && any {
            // a knock: no school-wide refuge in open water; every fish heads for its own cover (thinkFish). The scouts
            // look at the glass once their fright is over.
            curiosity = SIMD3(d.position.x, min(d.position.y, 30), max(-30, min(-12, d.position.z + 6)))
        } else if any && d.strength >= alarm * 0.5 {
            // (albumfish: less of a whole-school alarm when the tank was scared under a minute ago)
            let hab: Float = tap == nil && d.strength >= 0.5 && FishAlbumFear.enabled ? FishAlbumFear.habituation(scene) : 1
            let albumEvent = tap == nil && d.strength >= 0.5 && FishAlbumFear.enabled
            // (albumfish r2: an album event is a shorter school alarm, so the school does not mass on the far side for
            // seconds; each fish's own fear, from FishAlbumFear and staggered by boldness, carries the rest)
            alarm = max(alarm, min(1, d.strength * (albumEvent ? 0.62 : 1.1) * hab))
            alarmPoint = d.position
            // shelter on the far side of the tank from the scare, low, toward the back plants
            let farX: Float = d.position.x > 0 ? -1 : 1
            // (round 4: 22 to 40 cm, was 28 to 48: the smaller, slower 1.3x fish took longer to come back from the far side)
            var r = SIMD3<Float>(farX * rng.range(22, 40), max(species.depthBand.lowerBound + 2, 18), rng.range(-40, -30))
            if albumEvent {
                // albumfish r2: not the far end, low and back: a spot 30 to 55 cm from the splash on the side the school is
                // already on, anywhere in its depth band and at any depth into the tank (spread along the tank and in depth)
                var away = centroid - d.position; away.y = 0
                if simd_length(away) < 5 { away = SIMD3(farX, 0, 0) }
                away = simd_normalize(away)
                let band = species.depthBand
                r = d.position + away * rng.range(30, 55)
                r.x = max(-tank.width / 2 + 15, min(tank.width / 2 - 15, r.x))
                r.y = rng.range(band.lowerBound + 2, max(band.lowerBound + 3, band.upperBound - 2))
                r.z = rng.range(-tank.depth + 10, -12)
            }
            if let ob = obstacle { for _ in 0..<8 where ob(r) < 10 * K { r.z += 3; r.y += 2 } }
            refuge = r
            // (albumfish r2: no whole-school drift back to the splash after an album event; the curious kinds visit the
            // new board on their own through FishAlbumFear, the rest drift back fish by fish as their fear fades)
            curiosity = albumEvent ? nil : SIMD3(d.position.x, min(d.position.y, 30), max(-30, min(-12, d.position.z + 6)))
            goal = refuge; goalAge = 0
        }
    }

    /// Tap the glass, round 5: pick this fish's own cover (a spot hidden from the couch, near it, deep, away from the
    /// knock; the claim spreads the school over several spots) and start holding. With nothing hidden in reach it
    /// bolts for the far back corner, low (the old behaviour).
    private func chooseCover(_ i: Int, tap: AquariumGlassTap) {
        let m = fish[i].motor
        let band = species.depthBand
        let bottom = band.lowerBound < 10
        let lo: Float = bottom ? 1.5 : max(1.5, band.lowerBound * 0.4)
        let hi: Float = min(62, max(band.upperBound, band.lowerBound + 14) + 4)
        if species.lengthCM > 12, let sc = scene {
            // a big fish (the discus): the shared reachable-spot scorer (the body fits, a clear way, nose and tail hidden
            // too) and a scripted dash, since the gaits of a sculling disc are too slow to get under cover in a second
            let L = m.L
            let cv = FishPanic.cover(sc, from: m.pos, band: 1.5...55, reach: 120, claim: hideSalt &+ i, length: L, tall: true,
                                     inset: 0.5 * L, minY: 0, clearance: 0.25 * L)
            fish[i].hideSpot = cv.spot
            fish[i].hideInMurk = cv.murk
            fish[i].pendingStartle = nil
            FishPanic.kick(&fish[i].motor, toward: fish[i].hideSpot! - m.pos)
            fish[i].bolt = FishBolt(from: m.pos, to: fish[i].hideSpot!)
            fish[i].hideHold = true
            fish[i].dartLeft = 0; fish[i].hang = 0; fish[i].feedSpeed = 0; fish[i].chaseLeft = 0
            return
        }
        if let spot = scene?.hideSpot(from: m.pos, aboveSand: lo...hi, reach: Self.hideReach, claim: hideSalt &+ i) {
            fish[i].hideSpot = spot.position
        } else {
            let farX: Float = tap.knock.x > 1 ? -1 : (tap.knock.x < -1 ? 1 : (m.pos.x < 0 ? -1 : 1))
            let ground = sandHeight?(farX * (tank.width / 2 - 12), -tank.depth + 8) ?? 3
            fish[i].hideSpot = SIMD3(farX * (tank.width / 2 - 12 * K) + rng.range(-8, 8), max(ground + 3, band.lowerBound * 0.5), -tank.depth + 8 * K + rng.range(0, 6))
        }
        fish[i].hideHold = true
        fish[i].dartLeft = 0; fish[i].hang = 0; fish[i].feedSpeed = 0; fish[i].chaseLeft = 0
    }

    /// Tap the glass, round 5: one fish's hiding. Returns true while it owns this fish's intent (the dash to cover, the
    /// hold there). The scene's fright clock says when it may leave; then its fear drops to 0.5 and decays on its own
    /// clock, the usual wary return (the bold, released first, are the scouts).
    private static let hideDash: Float = 0.9      // dash speed, in escape speeds
    private static let hideBrakeK: Float = 2       // hover braking: speed per cm to go
    private static let hideReach: Float = 80       // cm a fish will swim to cover
    private func hideIntent(_ i: Int, _ me: FishMotor, dt: Float, into intent: inout FishIntent) -> Bool {
        FishPanic.murkStep(&fish[i].hideMurk, hiding: fish[i].hideHold, inMurk: fish[i].hideInMurk, atBack: me.pos.z < -tank.depth + 0.8 * me.L + 10, dt: dt)
        if !fish[i].hideHold && fish[i].fear < 0.2 { fish[i].hideSpot = nil }   // calm again: the cover is forgotten
        guard fish[i].hideHold, let spot = fish[i].hideSpot, let sc = scene else { return false }
        // (the knock reaches the brain up to one step before its own time: isFrightened is false for that instant,
        // which is not a release)
        if let r = sc.frightRelease(id: hideSalt &+ i, boldness: fish[i].boldness), simTime >= r {
            fish[i].hideHold = false; fish[i].bolt = nil
            fish[i].fear = max(fish[i].fear, 0.5)
            return false
        }
        // the C-start first (a sculling species never runs the escape clock down, so it does not wait for it)
        if (fish[i].bolt == nil && fish[i].pendingStartle != nil) || (fish[i].bolt == nil && species.gait != .scull && (fish[i].motor.escape?.t ?? 1) < 0.15) { return false }
        let sp = species, L = me.L
        fish[i].fear = 1
        fish[i].errand = .none; fish[i].dartLeft = 0; fish[i].hang = 0; fish[i].feedSpeed = 0
        let to = spot - me.pos
        let d = simd_length(to)
        var want = d > 1e-3 ? to / d : me.forward
        // (a burst-and-coast fish cannot stop on a point: it overshot the cover and circled it, so the last stretch is a
        // hover that brakes onto the spot)
        if let b = fish[i].bolt, !b.done {
            intent.direction = want
            intent.speed = 4 * L
            intent.urgency = 1
            intent.gait = sp.gait == .scull ? .scull : .burstCoast
            if sp.gait == .scull && stepIndex % 24 == 0 { fish[i].motor.scull.dartRequest = 0.8 }
            return true
        }
        let brake = min(4 * L + 6, 36)
        if d > brake {
            // the dash: wood and rock and firm stems are steered round, but leaves part, so near the spot (often inside a
            // plant clump) the straight line wins
            var desire = want
            desire += avoid(me) * 0.8
            desire = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: desire, length: L,
                                 radius: L * 0.3, range: 7 * K, side: fish[i].side)
            if let nv = netNow { netAvoid(nv, i, &desire) }
            want = simd_length(desire) > 1e-4 ? simd_normalize(desire) : want
            intent.direction = want
            // about 14 body lengths a second: a 4.5 cm tetra 60 cm/s, the cover 40 to 80 cm away in a second or so
            intent.speed = sp.escapeSpeedBL * Self.hideDash * L
            intent.urgency = 1
            intent.gait = sp.gait == .scull ? .scull : .burstCoast
            // a sculling disc (the discus) rows slowly: a real tail dart every second or so gets it under way
            if sp.gait == .scull && stepIndex % 24 == 0 && simd_dot(me.vel, want) < 0.5 * sp.escapeSpeedBL * L { fish[i].motor.scull.dartRequest = 0.8 }
        } else {
            // in cover: hovering nearly still, tight to it
            if L > 12 && d > 0.5 * L {   // a big fish still weaves round wood and rock on the last stretch
                let st = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: want, length: L,
                                     radius: L * 0.3, range: 7 * K, side: fish[i].side)
                if simd_length(st) > 1e-4 { want = simd_normalize(st) }
            }
            intent.direction = want
            intent.speed = min(Self.hideBrakeK * d, 6 * L) + 0.05 * L
            intent.urgency = 1
            intent.gait = sp.gait == .scull ? .scull : .hover
        }
        return true
    }

    // MARK: update

    public func update(context: AquariumContext) {
        sandHeight = context.sandHeight
        flowField = context.flow
        if context.time + 1e-6 < simTime { reset() }
        // pick up new disturbances from the scene (the sleeve raises them)
        for d in context.disturbances {
            let key = String(format: "%.4f:%.2f:%.2f:%.2f", d.time, d.position.x, d.position.y, d.position.z)
            if !seenDisturbances.contains(key) { seenDisturbances.insert(key); external.append(d) }
        }
        let h = Float(Self.step)
        // motion 3: the bodies of the fish at least 1.45 times as long as this species, as solids (once a frame: they move
        // between frames, not between the steps of one frame)
        let bigSolids: [FishBodySolid] = lineup == nil ? (society?.bodySolids(longerThan: 1.45 * species.lengthCM, excluding: species.id) ?? []) : []
        while simTime + Self.step <= context.time + 1e-7 {
            // deliver disturbances at their own time (deterministic regardless of frame rate)
            if !external.isEmpty {
                external.sort { $0.time < $1.time }
                while let d = external.first, d.time <= simTime + Self.step { external.removeFirst(); react(to: d) }
            }
            let tb = FishProfiler.now()
            netNow = scene?.net.map(FishNetView.init)
            if stepIndex % 4 == 0 { netThink(Float(Self.step * 4)); think(Float(Self.step * 4)) }
            FishProfiler.add(.tetraBrain, since: tb)
            let tm = FishProfiler.now()
            for i in fish.indices {
                if let p = fish[i].pendingStartle, p.time <= simTime {
                    fish[i].motor.startle(awayYaw: p.away, strength: p.strength)
                    fish[i].pendingStartle = nil
                }
                if let lu = lineup, i < lu.count {
                    var it = FishIntent()
                    let ly = lineupYaw + (lineupFlipOdd && i % 2 == 1 ? .pi : 0)
                    it.direction = SIMD3(cos(ly), 0.04 * sin(Float(simTime) * 0.5 + Float(i)), -sin(ly))
                    it.speed = species.cruiseBL * fish[i].motor.L
                    it.gait = lineupGait
                    if lineupGait == .scull { it.speed = 0; fish[i].motor.scull.faceYaw = ly }
                    fish[i].motor.step(h, intent: it, flow: .zero)
                    fish[i].motor.pos = lu[i]
                    continue
                }
                if fish[i].visit.isAway { continue }   // round 4: out at the back, not simulated
                if let c = netCatch, c.fish == i, c.stage != .marked {
                    // round 4: in the net's hands (drawn into the bag, thrashing, squirting out, in the air)
                    fish[i].motor.step(h, intent: fish[i].intent, flow: .zero)
                    netStep(h)
                    continue
                }
                // (the flow is sampled when the fish thinks, 30 times a second: it changes slowly)
                var itS = fish[i].intent
                if !fish[i].hideHold && fish[i].bolt == nil && FishAlbumFear.needs(scene, fish[i].albumFear) {
                    // albumfish: the album's startle, flee, berth and the curious visit (FishAlbumFear); the school's own
                    // fear follows it, so the school tightens and the shy fish come back last
                    var mS = fish[i].motor, stS = fish[i].albumFear
                    FishAlbumFear.apply(scene, &itS, &mS, &stS, temper, kind: species.id)
                    fish[i].motor = mS; fish[i].albumFear = stS
                    if FishAlbumFear.enabled { fish[i].fear = max(fish[i].fear, fish[i].albumFear.fear) }
                }
                fish[i].motor.step(h, intent: itS, flow: fish[i].flow)
                fish[i].keel += (fish[i].keelT - fish[i].keel) * min(1, h * 1.5)
                constrain(&fish[i].motor, keel: fish[i].keel)
                var mp = fish[i].motor.pos, mv = fish[i].motor.vel
                let preResolve = mp
                field.resolve(position: &mp, velocity: &mv, radius: fish[i].motor.L * 0.28)
                do {
                    // motion 3 follow-up (a discus slid 5 cm in half a second along the back glass, pushed by the stems, no fin
                    // work): the stems' push may move a fish no faster than about half a body length a second (they bend;
                    // rock and the album stay hard, so a push out of those is never limited), and its brain steers along it
                    let dp = mp - preResolve, Lp = fish[i].motor.L
                    // (beyond cancelling its own way into them: a fish swimming at the stems is still stopped by them)
                    let maxStep = (simd_length(fish[i].motor.vel) + 0.5 * Lp) * h
                    let dl = simd_length(dp)
                    if dl > maxStep {
                        let lim = preResolve + dp * (maxStep / dl)
                        if (obstacle?(lim) ?? 1e3) > 0.2 * Lp && FishAlbumKeepOut.distance(scene, lim) > 0.2 * Lp { mp = lim }
                    }
                    fish[i].pushV += ((mp - preResolve) / h - fish[i].pushV) * min(1, h * 4)
                }
                society?.resolveSolids(&mp, &mv, radius: fish[i].motor.L * 0.25)
                if !bigSolids.isEmpty {
                    // motion 3: never inside a bigger fish's body (a small fish swam into a loach and out behind it)
                    let mvd = FishSociety.resolveBody(&mp, &mv, r: max(0.12, 0.8 * halfBL) * fish[i].motor.L, solids: bigSolids)
                    if mvd > 0 { bodyPushN += 1; bodyPushSum += mvd }
                }
                if let nv = netNow { netResolve(nv, i, &mp, &mv) }
                bodyResolve(&mp, &mv, forward: fish[i].motor.forward, L: fish[i].motor.L, keel: fish[i].keel)
                if species.lengthCM >= 5 || stepIndex % 2 == 0 {
                    // fish fix 2: the whole body and its fins out of every album (a discus is as tall as it is long)
                    // motion 3: every school fish (the small ones every other step), tested along its bent spine to the tail
                    // tip, the tail beat's swing included (a loach's tail had shown on the front of the album)
                    let Lb = fish[i].motor.L, mo = fish[i].motor
                    FishAlbumKeepOut.resolveBody(scene, pos: &mp, vel: &mv, forward: mo.forward, L: Lb, bend: mo.bend + mo.cstart, amp: mo.amp, pivot: species.pivot,
                                                 reach: max(0.2 * Lb, halfBL * Lb), zMax: -0.55 * Lb * 0.6, yMin: floorY(fish[i].motor, keel: fish[i].keel), xAbs: tank.width / 2 - 0.55 * Lb)
                    if AQMotionLog.on && stepIndex % 12 == 0 {
                        albumLow = min(albumLow, FishAlbumKeepOut.clearanceBody(scene, pos: mp, forward: mo.forward, L: Lb, bend: mo.bend + mo.cstart, amp: mo.amp,
                                                                                pivot: species.pivot, reach: max(0.2 * Lb, halfBL * Lb)))
                    }
                }
                if species.lengthCM >= 5 {
                    let Lb = fish[i].motor.L
                    if species.lengthCM >= 8 || species.id == "ram" {
                        let low = mp.y - FishTemplate.topAbove(L: Lb, halfBL: halfBL, pitch: fish[i].motor.pitch)
                        FishAlbumKeepOut.trackBed("\(species.id)\(i)", gap: low - (sandHeight?(mp.x, mp.z) ?? 3), pos: mp, t: simTime)
                        FishAlbumKeepOut.track("\(species.id)\(i)", scene, pos: mp, forward: fish[i].motor.forward, halfLength: 0.4 * Lb, reach: max(0.2 * Lb, halfBL * Lb), t: simTime)
                    } else if i < 2 {
                        FishAlbumKeepOut.track("\(species.id)\(i)", scene, pos: mp, forward: fish[i].motor.forward, halfLength: 0.4 * Lb, reach: max(0.2 * Lb, halfBL * Lb), t: simTime)
                    }
                }
                if AQMotionLog.on && (species.lengthCM >= 8 || species.id == "ram") {
                    if pushAcc.count != fish.count { pushAcc = Array(repeating: 0, count: fish.count) }
                    pushAcc[i] += simd_length(mp - preResolve)
                }
                // round 4: wedged (under a ledge, pressed between a stone and the sand, still trying to swim): after 2.5 s
                // it slips out along the roomiest way for a second without collisions, as the angelfish and the puffer do
                let Lf = fish[i].motor.L
                if fish[i].ghost > 0 {
                    fish[i].ghost -= h
                    // (motion 3 follow-up: the slip out of a wedge is half as fast, 0.3 L/s, and the brain swims it out along the
                    // same way, so the fins and tail work instead of the body sliding on its own at 0.6 L/s)
                    mp = fish[i].motor.pos + fish[i].ghostDir * (0.3 * Lf * h)
                    mp.y = max(mp.y, (sandHeight?(mp.x, mp.z) ?? 3) + 0.3 * Lf)
                } else if simd_length(mp - fish[i].anchor) > 0.5 || fish[i].intent.speed < (Lf > 10 ? 0.15 : 0.3) * Lf {   // (fish fix: a slow disc held fast counts as wedged too)
                    fish[i].anchor = mp; fish[i].pinT = 0
                } else {
                    fish[i].pinT += h
                    if fish[i].pinT > 2.5 {
                        var dir = field.escapeDirection(from: mp, reach: Lf)
                        if dir.y < 0.2 && Lf <= 10 { dir.y += 0.5 }   // (fish fix: not up for a big fish: it was lifted to the surface)
                        fish[i].ghostDir = simd_normalize(dir)
                        fish[i].ghost = 1.8; fish[i].pinT = 0   // (motion 3 follow-up: 1.8 s at the slower slip, was 1.2)
                    }
                }
                fish[i].motor.pos = mp; fish[i].motor.vel = mv
                // motion 3 (Cardinal Stream: a loach in the glass corner beat its tail at full rate for seconds at 0.1 cm/s): a
                // fish asking for way it does not get counts the time, and its brain stops the thrashing (thinkFish, below)
                let wantV = fish[i].intent.speed
                if wantV > 0.5 * Lf && simd_length(mv) < 0.25 * wantV { fish[i].stallT += h } else { fish[i].stallT = max(0, fish[i].stallT - 2 * h) }
                // (fish fix: the collision passes after constrain may lift it; the surface still wins)
                let capY = tank.waterline - 1 - FishTemplate.topAbove(L: Lf, halfBL: halfBL, pitch: fish[i].motor.pitch)
                if fish[i].motor.pos.y > capY { fish[i].motor.pos.y = capY; fish[i].motor.vel.y = min(0, fish[i].motor.vel.y) }
                if var b = fish[i].bolt { b.drive(&fish[i].motor, h); fish[i].bolt = b.done ? nil : b }
            }
            if species.lengthCM > 12 || species.hardSpacing { separateBig() }
            if AQMotionLog.on && (species.lengthCM >= 8 || species.id == "ram") && stepIndex % Self.motionLogEvery(species.id) == 0 {   // (brightfish: the rams too)
                for (k, f) in fish.enumerated() where !f.visit.isAway {
                    let m = f.motor
                    AQMotionLog.write(simTime, "\(species.id)\(k)", String(format: "big speed %.1f yaw %.2f mode %@ errand %@ ispeed %.1f gait %@ top %.1f wl %.1f alarm %.2f fear %.2f goal (%.0f %.0f %.0f) hide %d push %.1f flow (%.1f %.1f %.1f) dir (%.2f %.2f %.2f) bendpk %.2f amp %.3f yawrate %.2f roll %.2f pec %.2f", simd_length(m.vel), m.yaw,
                                      "\(mode)", String(describing: f.errand).components(separatedBy: "(").first ?? "", f.intent.speed, "\(f.intent.gait)",
                                      m.pos.y + FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch), tank.waterline, alarm, f.fear, goal.x, goal.y, goal.z, f.hideHold ? 1 : 0, k < pushAcc.count ? pushAcc[k] * 2 : -1, f.flow.x, f.flow.y, f.flow.z, f.intent.direction.x, f.intent.direction.y, f.intent.direction.z,
                                      m.bendPeak, m.amp, m.yawRate, m.roll, abs(m.pecR - m.pecL)), m.pos)
                    fish[k].motor.bendPeak = 0
                    if k < pushAcc.count { pushAcc[k] = 0 }
                }
            }
            if AQMotionLog.on && stepIndex % 240 == 0 && stepIndex > 0 {
                // motion 3: one summary line per school every 2 s (the small fish are not logged one by one)
                var bp: Float = 0
                for k in fish.indices where !fish[k].visit.isAway { bp = max(bp, fish[k].motor.bendPeak); if species.lengthCM < 8 && species.id != "ram" { fish[k].motor.bendPeak = 0 } }
                AQMotionLog.write(simTime, "school.\(species.id)", String(format: "bodies pushed %d moved %.1f solids %d album body low %.1f bendpk %.2f", bodyPushN, bodyPushSum, bigSolids.count, albumLow, bp), centroid)
                bodyPushN = 0; bodyPushSum = 0; albumLow = 1e4
            }
            FishProfiler.add(.tetraMotor, since: tm)
            simTime += Self.step
            stepIndex += 1
        }
        let ta = FishProfiler.now()
        defer { FishProfiler.add(.tetraApply, since: ta) }
        if mirrorDirty && !mirrored {
            mirrorDirty = false
            for n in fish.map({ $0.node }) + (batch.map { [$0.node] } ?? []) {
                if mirrored { n.categoryBitMask |= AquariumScene.reflectedCategory }
                else { n.categoryBitMask &= ~AquariumScene.reflectedCategory }
            }
        }
        var c = SIMD3<Float>.zero
        var bodies: [FishBody] = []
        bodies.reserveCapacity(fish.count)
        var present = 0
        let batched = batch != nil && lineup == nil
        if let b = batch, b.node.parent == nil, lineup == nil { node.addChildNode(b.node) }
        for (fi, f) in fish.enumerated() {
            if batched {
                // draw calls: the fish's state goes to the school's batch, not to a node of its own
                let m = f.motor
                let q = simd_quatf(angle: m.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                    * simd_quatf(angle: m.roll, axis: SIMD3(1, 0, 0))
                // (a fish in the net is drawn by its own node: netPublish puts it in the scene)
                let caught = netCatch.map { $0.fish == fi && $0.stage != .marked } ?? false
                if species.scull != nil {
                    batch?.set(fi, uniforms: m.scullUniforms, position: m.pos, orientation: q, length: m.L, murk: max(f.visit.murk, f.hideMurk), hidden: f.visit.isAway || caught,
                               scull: m.scull.finUniform, vent: m.scull.ventUniform)
                } else {
                    batch?.set(fi, uniforms: m.uniforms, position: m.pos, orientation: q, length: m.L, murk: max(f.visit.murk, f.hideMurk), hidden: f.visit.isAway || caught)
                }
            }
            if !batched { f.shade?.set(max(f.visit.murk, f.hideMurk)) }
            if f.node.isHidden != f.visit.isAway { f.node.isHidden = f.visit.isAway }
            if f.visit.isAway { continue }
            let m = f.motor
            c += m.pos
            present += 1
            f.node.simdPosition = m.pos
            f.node.simdOrientation = simd_quatf(angle: m.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: m.roll, axis: SIMD3(1, 0, 0))
            if batched && f.node.parent == nil {
                // (the batch already has its state)
            } else if species.scull != nil {
                // round 4 (species): a sculling species swum as a school (the discus): its fins' springs and ripple too
                let fu = NSValue(scnVector4: SCNVector4(m.scull.finUniform)), vu = NSValue(scnVector4: SCNVector4(m.scull.ventUniform))
                m.scullUniforms.apply(to: f.geometry, masks: f.masks, extra: [(.scull, "fs_scull", fu), (.vent, "fs_vent", vu)])
            } else {
                m.uniforms.apply(to: f.geometry, masks: f.masks)
            }
            if f.visit.murk < 0.6 { bodies.append(FishBody(position: m.pos, velocity: m.vel, forward: m.forward, radius: m.L * 0.5, threat: 0,
                                                           halfHeight: halfBL * m.L, halfWidth: 0.11 * m.L)) }
            // leaves part as it passes
            if lineup == nil { scene?.pushPlants(at: m.pos, radius: m.L * 0.55, velocity: m.vel) }
        }
        if batched {
            batch?.commit()
            // a fish the net has let go of goes back to the batch: its node leaves the scene again
            let held = netCatch.flatMap { $0.stage != .marked ? $0.fish : nil }
            for (fi, f) in fish.enumerated() where f.node.parent != nil && fi != held { f.node.removeFromParentNode() }
        }
        // round 4 (species): a community species publishes under its own id (FishSociety.schools), the tetras as before
        if species.id == "tetra" { society?.tetras = bodies } else { society?.schools[species.id] = bodies }
        if present > 0 { centroid = c / Float(present) }
        netPublish()
        stickerPublish()
    }

    /// Look development: one fish's motion state (speed cm/s, drive, tail amplitude, beat Hz, yaw rate, bend, x, y, z, fear).
    public func debugState(_ i: Int) -> [Float] {
        guard fish.indices.contains(i) else { return [] }
        let m = fish[i].motor
        return [simd_dot(m.vel, m.forward), m.drive, m.amp, m.freq, m.yawRate, m.bend, m.pos.x, m.pos.y, m.pos.z, fish[i].fear]
    }

    /// Positions of the fish (true cm), for look development framing.
    public var positions: [SIMD3<Float>] { fish.filter { !$0.visit.isAway }.map { $0.motor.pos } }
    /// Each fish's fear (0...1), for look development of the return.
    public var fears: [Float] { fish.map { $0.fear } }

    /// The lowest a fish's centre may go (cm). Fish fix 2: a mid-water fish keeps its lower half height (fins included)
    /// and a centimetre off the gravel, as it does under the surface (the discus's low fin was in the gravel at 0.3 L);
    /// the loaches, kuhlis and mandarins still rest on the bed.
    private func floorY(_ m: FishMotor, keel: Float) -> Float {
        let sand = sandHeight?(m.pos.x, m.pos.z) ?? 3
        var floor = sand + m.L * keel
        if species.depthBand.lowerBound >= 6 { floor = max(floor, sand + 1 + FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch)) }
        return floor
    }

    private func constrain(_ m: inout FishMotor, keel: Float = 0.3) {
        let half = m.L * 0.55
        let xMax = tank.width / 2 - half
        let floor = floorY(m, keel: keel)
        // fish fix: no part of the body through the surface (the discus's back broke it at waterline - 0.4 L); a fish
        // rising eases off over the last body length or so instead of being stopped by the surface
        let top = tank.waterline - 1 - FishTemplate.topAbove(L: m.L, halfBL: halfBL, pitch: m.pitch)
        let room = top - m.pos.y
        if m.vel.y > 0 && room < 1.5 * m.L { m.vel.y = min(m.vel.y, max(0, room) * 1.2) }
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
        field.refreshStems()
        // school level
        alarm *= exp(-dt / 6)    // (round 3: 9 s kept the whole school away for 20 s and more at 1.8x)
        modeLeft -= dt
        goalAge += dt
        var cen = SIMD3<Float>.zero
        var nIn = 0
        for f in fish where !f.visit.isAway { cen += f.motor.pos; nIn += 1 }
        cen /= Float(max(1, nIn))
        if modeLeft <= 0 {
            let r = rng.unit()
            mode = r < 0.38 ? .travel : (r < 0.74 ? .mill : .pause)
            modeLeft = mode == .pause ? rng.range(5, 11) : rng.range(7, 16)
            if mode == .travel { pickGoal(far: true, from: cen) }
        }
        var maxFear: Float = 0
        for i in 0..<n { fish[i].fear *= exp(-dt / fish[i].fearTau); maxFear = max(maxFear, fish[i].fear) }
        if isLoach { loachDanceThink(dt, maxFear: maxFear) }
        if alarm > 0.45 {
            goal = refuge
        } else if let c = curiosity, alarm < 0.12 && maxFear < 0.15 {
            // everyone calm again: the school as a whole drifts over to look, then life goes on
            goal = c; goalAge = 0; curiosity = nil; looking = true
            if mode == .pause || mode == .travel { mode = .mill; modeLeft = rng.range(10, 16) }
        } else if looking && goalAge < 12 {
            // round 4: at 1.3x the school reached the spot (12 body-scaled cm) and left at once; it stays to look
        } else if simd_length(goal - cen) < 12 * K || goalAge > 22 { looking = false; pickGoal(far: mode == .travel, from: cen) }
        let calm = 1 - alarm
        let modeSpeed: Float, alignK: Float, goalK: Float, wanderK: Float
        switch mode {
        case .travel: modeSpeed = sp.cruiseBL * 1.15; alignK = 1.25; goalK = 0.55; wanderK = 0.7
        case .mill: modeSpeed = sp.cruiseBL * 0.62; alignK = 0.5; goalK = 0.18; wanderK = 1.5
        case .pause: modeSpeed = sp.cruiseBL * 0.16; alignK = 0.35; goalK = 0.05; wanderK = 0.6
        }
        let t = Float(simTime)
        // round 4: night (AquariumScene.fishActivity below 0.5): slower, no darting, the school loosens, every fish
        // settles low near cover and hangs nearly still; a startle still wakes it (alarm and fear override)
        let activity = max(0.05, min(1, scene?.fishActivity ?? 1))
        let nightK = max(0, min(1, (0.6 - activity) / 0.35))
        let big = society?.big(excluding: species.id) ?? []
        // round 4 integration: the other schools (tetras and the community species), with their centroids, so a fish
        // can skip a whole school that is far away
        var others: [(bodies: [FishBody], c: SIMD3<Float>, r: Float)] = []
        if let soc = society {
            var lists: [[FishBody]] = []
            if species.id != "tetra" { lists.append(soc.tetras) }
            for k in soc.schools.keys.sorted() where k != species.id && !FishSociety.bigSchoolIDs.contains(k) { lists.append(soc.schools[k]!) }   // sorted: determinism
            for l in lists where !l.isEmpty {
                var c = SIMD3<Float>.zero, r: Float = 0
                for b in l { c += b.position }
                c /= Float(l.count)
                for b in l { r = max(r, simd_length(b.position - c)) }
                others.append((l, c, r))
            }
        }
        let kMax = sp.topologicalNeighbours
        // round 4 (debug stack): the per-fish brain is its own small, non-inlined function with the school's frame
        // values on the heap (ThinkFrame); unoptimized Swift gave the one long think() a frame big enough, with the
        // aggression and play calls on top, to overflow a 512 KB secondary thread's stack in the Debug build
        let tf = ThinkFrame(sp: sp, n: n, dt: dt, t: t, big: big, others: others, activity: activity, nightK: nightK, kMax: kMax,
                            cen: cen, calm: calm, modeSpeed: modeSpeed, alignK: alignK, goalK: goalK, wanderK: wanderK)
        for i in 0..<n { thinkFish(i, tf) }
        if let last = society?.nips.last?.time { nipSeen = max(nipSeen, min(last, simTime)) }
    }


    /// The school's frame values for one think, shared by every fish's brain (a class: on the heap, not on the stack).
    fileprivate final class ThinkFrame {
        let sp: FishSpecies; let n: Int; let dt: Float; let t: Float
        let big: [FishBody]; let others: [(bodies: [FishBody], c: SIMD3<Float>, r: Float)]
        let activity: Float; let nightK: Float; let kMax: Int; let cen: SIMD3<Float>; let calm: Float
        let modeSpeed: Float; let alignK: Float; let goalK: Float; let wanderK: Float
        var nd: [Float]; var nj: [Int]
        init(sp: FishSpecies, n: Int, dt: Float, t: Float, big: [FishBody], others: [(bodies: [FishBody], c: SIMD3<Float>, r: Float)],
             activity: Float, nightK: Float, kMax: Int, cen: SIMD3<Float>, calm: Float, modeSpeed: Float, alignK: Float,
             goalK: Float, wanderK: Float) {
            self.sp = sp; self.n = n; self.dt = dt; self.t = t; self.big = big; self.others = others; self.activity = activity
            self.nightK = nightK; self.kMax = kMax; self.cen = cen; self.calm = calm; self.modeSpeed = modeSpeed
            self.alignK = alignK; self.goalK = goalK; self.wanderK = wanderK
            nd = [Float](repeating: 0, count: kMax + 1); nj = [Int](repeating: 0, count: kMax + 1)
        }
    }

    /// One fish's brain for this think (see think()).
    @inline(never)
    fileprivate func thinkFish(_ i: Int, _ f: ThinkFrame) {
        let sp = f.sp, n = f.n, dt = f.dt, t = f.t, big = f.big, others = f.others, activity = f.activity, nightK = f.nightK
        let kMax = f.kMax, cen = f.cen, calm = f.calm, modeSpeed = f.modeSpeed, alignK = f.alignK, goalK = f.goalK, wanderK = f.wanderK
        var nd = f.nd, nj = f.nj
        defer { f.nd = nd; f.nj = nj }
        _ = (n, activity, nightK, cen, calm, modeSpeed, alignK, goalK, wanderK, big, others, kMax, t)
        if fish[i].visit.isAway { return }
        let me = fish[i].motor
        let L = me.L
        let vs0 = fish[i].visit.state
        let nearDoor = fish[i].visit.state == .leaving && simd_length(fish[i].visit.door - me.pos) < max(5, L) + 1
        let visitSteer = fish[i].visit.steer(position: me.pos, dt: dt, backZ: -tank.depth, cruiseBL: sp.cruiseBL * 1.1,
                                             hidden: nearDoor ? (scene?.hiddenFromCouch(me.pos) ?? true) : false)
        if AQMotionLog.on && vs0 != fish[i].visit.state {
            AQMotionLog.write(simTime, "\(sp.id)\(i)", "visit \(vs0) -> \(fish[i].visit.state) hidden \(scene?.hiddenFromCouch(me.pos) ?? false)", me.pos)
        }
        if let ff = flowField { fish[i].flow = ff.flow(at: me.pos, time: simTime) }
        // tap the glass: a hiding fish ignores the school, the feeding and the darting
        if visitSteer == nil {
            var hi = FishIntent()
            if hideIntent(i, me, dt: dt, into: &hi) { fish[i].intent = hi; return }
        }
        let R = sp.schoolRadiusBL * L * (1 + 0.4 * alarm)
        let R2 = R * R
        // nearest k neighbours within R (no allocation: insertion into a short sorted list)
        var cnt = 0
        for j in 0..<n where j != i && !fish[j].visit.isAway {
            let dv = fish[j].motor.pos - me.pos
            let d2 = simd_dot(dv, dv)
            if d2 >= R2 || (cnt == kMax && d2 >= nd[cnt - 1]) { continue }
            var k = min(cnt, kMax - 1)
            while k > 0 && nd[k - 1] > d2 { nd[k] = nd[k - 1]; nj[k] = nj[k - 1]; k -= 1 }
            nd[k] = d2; nj[k] = j
            if cnt < kMax { cnt += 1 }
        }
        var align = SIMD3<Float>.zero, coh = SIMD3<Float>.zero, sep = SIMD3<Float>.zero
        var wSum: Float = 0
        // round 4: a loose shoal when calm, a tight school when alarmed
        let sepD = sp.separationBL * L * (1.25 - 0.55 * alarm) * (1 + 0.6 * nightK)
        let fear = fish[i].fear
        for q in 0..<cnt {
            let j = nj[q], d = sqrt(nd[q])
            let o = fish[j].motor
            // a fish schools mostly with fish about as frightened as itself: the calm ones break away first
            var w = max(0.15, 1 - 1.6 * abs(fear - fish[j].fear))
            // round 4: fish on their way in or out school with each other, hardly with the residents
            if fish[j].visit.state != fish[i].visit.state { w *= 0.2 }
            if fish[j].group != fish[i].group { w *= 0.45 + 0.55 * alarm }   // calm: sub-groups; alarmed: one school
            align += o.forward * w
            coh += o.pos * w
            wSum += w
            if d < sepD && d > 1e-4 { sep += (me.pos - o.pos) / d * (1 - d / sepD) * 2 }
        }
        var desire = SIMD3<Float>.zero
        if cnt > 0 {
            align /= wSum
            coh = coh / wSum - me.pos
            let wk = wSum / Float(cnt)
            desire += align * sp.alignW * alignK * (1 + 0.8 * alarm) * wk
            desire += coh / R * sp.cohesionW * (1 + 2.5 * alarm) * 2 * wk
            desire += sep * sp.separationW
        } else {
            // a straggler heads back to the school
            desire += simd_normalize(cen - me.pos + SIMD3(0, 0.001, 0)) * 0.9
        }
        // round 4: each sub-group heads for its own side of the goal; the offsets swell and shrink over minutes
        // (the shoal splits into two or three and rejoins), and each fish keeps its own height in the school
        let gGoal = goal + groupOffset(fish[i].group, t) * calm
        // (round 4: a big, slow school fish (the discus) follows the goal more, or the group sits in one corner)
        desire += simd_normalize(gGoal - me.pos + SIMD3(0, 0.001, 0)) * goalK * calm * (sp.lengthCM > 12 ? 2.5 : 1)
        desire.y += max(-0.6, min(0.6, (gGoal.y + fish[i].depthBias - me.pos.y) / 18)) * calm * 0.5
        // a frightened fish holds back toward the refuge; once over it, it goes to look (scouts first)
        var scoutBoost: Float = 1
        if fear > 0.2 {
            desire += simd_normalize((fish[i].hideSpot ?? refuge) - me.pos + SIMD3(0, 0.001, 0)) * min(1.4, fear * 1.8)
        } else if let c = curiosity, alarm < 0.7 {
            // round 3: a fish over its fright goes to look on its own, even while the others still hide (a
            // scout); it creeps, stops short of the thing, and its fear can flare up again (a start)
            let toC = c - me.pos
            let dC = simd_length(toC)
            let pull: Float = dC > max(14 * K, 16) ? 1.0 : 0.25
            desire += simd_normalize(toC + SIMD3(0, 0.001, 0)) * pull * (1 - fear / 0.2)
            if pull > 0.5 { scoutBoost = 1.35 }   // round 4: a scout on its way swims with purpose
        }
        // personal wander: smooth, mostly horizontal
        let seed = UInt32(fish[i].id * 37 + 11)
        let wx = AQNoise.fbm(t * 0.21, 1.3, octaves: 2, seed: seed) - 0.5
        let wz = AQNoise.fbm(t * 0.21, 7.9, octaves: 2, seed: seed) - 0.5
        let wy = AQNoise.fbm(t * 0.13, 4.1, octaves: 2, seed: seed) - 0.5
        desire += SIMD3(wx, wy * 0.35, wz) * 2 * sp.wanderW * wanderK
        // flee the alarm point while frightened
        let scare = max(fear, alarm * 0.45)
        if scare > 0.15 {
            var away = me.pos - alarmPoint; away.y *= 0.3
            let dd = simd_length(away)
            // (round 3: 70 cm, not scaled with the fish; 70 * 1.8 is the whole tank)
            if dd < 70 { desire += simd_normalize(away + SIMD3(0, -0.001, 0)) * scare * 1.8 * (1 - dd / 70) }
            desire.y -= scare * 0.25   // tetras dive a little when alarmed
        }
        // the big fish: part round them; bolt from one that comes at the school fast
        var bigPush = SIMD3<Float>.zero
        var pressedNow = false
        for b in big {
            let off = me.pos - b.position
            let d = simd_length(off)
            if d < 1e-3 { continue }
            let u = off / d
            let inFront = max(0, simd_dot(-u, b.forward))       // 1 straight ahead of it
            let speedB = simd_length(b.velocity)
            let Rb = b.radius * 1.2 + 2.2 * L + inFront * speedB * 0.7 + b.threat * b.radius
            guard d < Rb else { continue }
            let k = 1 - d / Rb
            bigPush += u * k * sqrt(k) * (2.4 + 3 * b.threat)
            let closing = simd_dot(b.velocity, u)                // > 0: it is coming my way
            if closing > 2.5 * L || b.threat > 0.5 {
                fish[i].fear = max(fish[i].fear, min(0.7, 0.25 + 0.4 * b.threat + closing / (30 * L)))
                if d < b.radius + 1.6 * L { pressedNow = true }
            }
        }
        desire += bigPush
        // round 4 integration: a big school fish (the discus) keeps its screen disc off the other big fish's, like
        // the angelfish and the puffer do (they read as one blob on the TV however far apart in depth)
        if sp.lengthCM > 12, let soc = society {
            for b in soc.angelfish + soc.puffers + soc.gouramis {
                desire += FishSociety.screenPush(me.pos, 0.5 * L, from: b.position, b.radius, margin: 10) * 4
            }
            // and the group's own discs do not stack on the TV either (a little overlap, as a real group shows)
            // (motion 3: a pair of discus "hang stacked one exactly above the other ... almost touching": a pair or trio keeps a
            // loose distance, its discs apart on the TV; a shoal of five keeps the old, tighter rule)
            let loose = count <= 3
            for j in fish.indices where j != i && !fish[j].visit.isAway {
                desire += FishSociety.screenPush(me.pos, (loose ? 0.48 : 0.38) * L, from: fish[j].motor.pos, (loose ? 0.48 : 0.38) * fish[j].motor.L, margin: loose ? 4 : 0) * (loose ? 2.2 : 1.6)
            }
        }
        // round 4 integration: other schools are soft obstacles (no passing through each other) and, when calm and
        // for species that shoal loosely, some company (a little alignment with a near fish of another kind);
        // alarmed, each keeps to its own kind. The smaller fish gives way more.
        if !others.isEmpty {
            var push = SIMD3<Float>.zero, comp = SIMD3<Float>.zero
            var nComp: Float = 0
            let reach = 2.2 * L
            for o in others where simd_length(o.c - me.pos) < o.r + reach + 4 {
                for b in o.bodies {
                    let off = me.pos - b.position
                    let d = simd_length(off)
                    guard d < reach + b.radius, d > 1e-3 else { continue }
                    let give = min(2, max(0.5, b.radius / max(0.5 * L, 0.1)))   // the smaller gives way
                    let k = 1 - d / (reach + b.radius)
                    push += off / d * k * k * give
                    if d < 4 * L { comp += b.forward; nComp += 1 }
                }
            }
            desire += push * (1.6 + 1.2 * alarm)
            if nComp > 0 && alarm < 0.2 { desire += comp / nComp * 0.25 * sp.alignW * (1 - fish[i].fear) }
        }
        fish[i].pressed = pressedNow ? fish[i].pressed + dt : min(0, fish[i].pressed + dt)
        if fish[i].pressed > 0.05 && fish[i].pendingStartle == nil && fish[i].motor.escape == nil {
            // too close: a C-start away from it
            var away = bigPush; away.y = 0
            if simd_length(away) > 1e-3 {
                away = simd_normalize(away)
                fish[i].pendingStartle = (simTime + Double(rng.range(0.01, 0.05)), atan2(-away.z, away.x) + rng.gauss() * 0.3, 0.6)
            }
            fish[i].pressed = -2
        }
        if let vs = visitSteer {
            // round 4: on the way out to the back (or in from it): the door wins over the school
            desire = desire * 0.35 + vs.dir * 2.6
        }
        if let nv = netNow { netAvoid(nv, i, &desire) }
        // round 4: a nip or a snap next to it: it bolts (a C-start away), pales with fright and keeps away a while
        if let soc = society {
            for nb in soc.nips where nb.time > nipSeen && nb.time <= simTime + 1e-6 {
                let off = me.pos - nb.position
                if simd_length(off) < 1.6 * L + 2, fish[i].pendingStartle == nil, fish[i].chaseLeft <= 0 {
                    let a = SIMD3(off.x, 0, off.z)
                    let away = simd_length(a) > 1e-3 ? a : SIMD3(cos(me.yaw + 2), 0, -sin(me.yaw + 2))
                    fish[i].pendingStartle = (simTime + Double(rng.range(0.01, 0.06)), atan2(-away.z, away.x), 1.0)
                    fish[i].fear = max(fish[i].fear, 0.7)
                }
            }
        }
        if let d = aggression(i, me, dt: dt) { desire = desire * 0.2 + d * 3 }
        if stickerSteerFree(i), let d = play(i, me, dt: dt) { desire = desire * 0.25 + d * 2.6 }
        let stickerD = stickerSteer(i, me, dt: dt)
        if let d = stickerD { desire = desire * 0.15 + d * 3.2 }
        // round 4: feeding time. Surface and midwater fish go for the floating and sinking bits, bottom fish for what
        // reaches the sand; the bold go at once, the shy hang back a few seconds and then dart in
        var feeding = false
        if fish[i].feedCooldown > 0 { fish[i].feedCooldown -= dt }
        if let fs = society?.food?.feedStart, fs != feedSeen { feedSeen = fs; feedBites = 0 }
        // (a school eats its share and is full: about one bite in five fish, so much of a pinch reaches the sand)
        if visitSteer == nil, alarm < 0.35, fish[i].fear < 0.35, fish[i].feedCooldown <= 0, feedBites < max(4, n / 5),
           let food = society?.food, let fs = food.feedStart {
            let bottomFish = sp.depthBand.lowerBound < 10
            let delay = 0.5 + Double(fish[i].fearTau) * (bottomFish ? 0.9 : 0.3)
            if simTime - fs > delay, let b = food.nearest(to: me.pos, within: bottomFish ? 55 : 75, where: { bottomFish ? $0.state == .bottom : ($0.state != .bottom && $0.pos.y > sp.depthBand.lowerBound - 3 && ($0.kind == .flake || L >= 6)) }) {
                feeding = true
                let nose = me.pos + me.forward * (0.5 * L)
                let to = b.pos - nose
                let d = simd_length(to)
                desire = desire * 0.2 + simd_normalize(to + SIMD3(0, 1e-4, 0)) * 3.2
                fish[i].feedSpeed = d < 3 * L ? 1.2 : (fish[i].fearTau < 8 ? 2.6 : 1.8)
                if d < 0.3 * L + 0.4 {
                    // the snatch: mouth open, the bit gone; now and then it is spat out and taken again
                    if food.eat(b.id) {
                        feedBites += 1
                        fish[i].motor.gapeBias = 1; fish[i].gapeLeft = 0.25
                        fish[i].feedCooldown = rng.range(1.5, 4)   // it swallows and chews before the next
                        if b.kind == .flake && rng.unit() < 0.15 {
                            food.spit(kind: b.kind, at: nose + me.forward * 0.3 * L, velocity: me.forward * 2 + SIMD3(0, 0.5, 0))
                        }
                    }
                }
            }
        }
        if !feeding { fish[i].feedSpeed = 0 }
        if fish[i].gapeLeft > 0 { fish[i].gapeLeft -= dt; if fish[i].gapeLeft <= 0 { fish[i].motor.gapeBias = 0 } }
        desire += avoid(me) * (visitSteer != nil && fish[i].visit.state == .leaving ? 0.4 : 1)
        // motion 3 follow-up: pressed by the stems it swims out along the push itself, before it is pinned
        let pv = fish[i].pushV, pl = simd_length(pv)
        if pl > 0.05 * L { desire += pv / pl * min(1.5, pl / (0.3 * L)) }
        desire = field.steer(position: me.pos, velocity: me.vel, forward: me.forward, desire: desire, length: L,
                             radius: L * 0.3, range: 7 * K, side: fish[i].side)
        // night: down to the lower third of the water, near cover, unless frightened
        if nightK > 0 && fish[i].fear < 0.3 && alarm < 0.3 {
            let low = (sp.depthBand.lowerBound < 10 ? sp.depthBand.lowerBound + 2
                       : max(min(sp.depthBand.lowerBound, tank.waterline * 0.3), tank.waterline * 0.22)) + fish[i].depthBias * 0.3
            desire.y += max(-1, min(1, (low - me.pos.y) / 12)) * nightK
            desire.x *= 1 - 0.6 * nightK; desire.z *= 1 - 0.6 * nightK
        }
        // depth preference
        let band = sp.depthBand
        if stickerD == nil {   // (going for the sticker it leaves its own water: the sticker may lie on the gravel)
            if me.pos.y < band.lowerBound { desire.y += (band.lowerBound - me.pos.y) / 8 * (1 - 0.8 * nightK) }   // (night: lower)
            if me.pos.y > band.upperBound { desire.y -= (me.pos.y - band.upperBound) / 8 }
            // motion 3: a bottom fish (the clown loach) that is calm goes back down to the bottom firmly (it cruised in open
            // mid-water over the album); a frightened one may still bolt up
            if band.lowerBound < 10 && me.pos.y > band.upperBound && fish[i].fear < 0.3 { desire.y -= (me.pos.y - band.upperBound) / 6 * (1 - fish[i].fear / 0.3) }
        }
        desire.y *= 0.8
        // fish fix: heading up near the surface it levels off a body length and a half below its ceiling
        let ceil = tank.waterline - 1 - FishTemplate.topAbove(L: L, halfBL: halfBL, pitch: 0)
        let nearTop = me.pos.y - (ceil - 1.5 * L)
        if nearTop > 0 && desire.y > 0 { desire.y *= max(0, 1 - nearTop / (1.5 * L)) }
        if simd_length(desire) < 1e-4 { desire = me.forward }
        var intent = FishIntent()
        intent.direction = simd_normalize(desire)
        let personal = fish[i].personal * (0.85 + 0.3 * (AQNoise.fbm(t * 0.3, 2.2, octaves: 2, seed: seed &+ 5)))
        intent.speed = modeSpeed * L * personal * (1 + 1.6 * max(alarm, fish[i].fear)) * scoutBoost
        intent.urgency = max(alarm, fish[i].fear)
        intent.gait = sp.gait
        let relaxed = alarm < 0.15 && fish[i].fear < 0.1
        if mode == .pause && alarm < 0.2 {
            // most hover, facing into the current and holding station; a few stay restless and shuffle about
            let restless = AQNoise.fbm(t * 0.15, 9.7, octaves: 1, seed: seed &+ 9) > 0.62
            intent.gait = restless ? sp.gait : .hover
            if !restless {
                let fl = fish[i].flow
                let fs = simd_length(SIMD2(fl.x, fl.z))
                intent.speed = 0.25 * L + fs * 0.55
                // a hovering fish keeps facing with its neighbours, nose into the current; it sculls sideways
                // to make room rather than turning to face where it drifts
                var face = intent.direction * 0.4
                if simd_length(align) > 0.2 { face += align * 2 }
                if fs > 0.3 { face += -SIMD3(fl.x, 0, fl.z) / fs * 1.6 }
                // fish fix 2: the filter's current runs toward the front glass, so a hovering shoal nose into it was
                // held tail-on to the room: a row of thin upright silver slivers standing in front of the album. It
                // hovers quartering across the current instead (never within about 40 degrees of end-on)
                let hz = SIMD2<Float>(face.x, face.z)
                if simd_length(hz) > 1e-3 && abs(face.z) > 0.75 * simd_length(hz) {
                    let sx: Float = abs(face.x) > 0.02 ? (face.x > 0 ? 1 : -1) : (fish[i].side >= 0 ? 1 : -1)
                    face.x = sx * abs(face.z) * 0.95
                }
                if simd_length(face) > 1e-3 { intent.direction = simd_normalize(face) }
                if sp.lengthCM > 12 {
                    // fish fix: a big disc at rest still looks about: its heading wanders (a new one every few seconds),
                    // it rises and sinks a little and keeps a little way on, so it never freezes in place
                    let id = Float(fish[i].id)
                    let wander = 1.1 * sin(t * 0.17 + id * 2.1) + 0.5 * sin(t * 0.41 + id * 0.7)
                    let base = atan2(-intent.direction.z, intent.direction.x) + wander
                    intent.direction = SIMD3(cos(base), 0.45 * sin(t * 0.23 + id * 1.3), -sin(base))
                    intent.speed = max(intent.speed, 0.3 * L)
                    intent.gait = sp.gait
                }
            }
        } else if fish[i].hang > 0 && relaxed {
            // round 4 liveliness: one fish now and then drops out of the milling and hangs in the flow for a few
            // seconds, nose into the current, fins working, before it rejoins (they were all busy all the time)
            fish[i].hang -= dt
            let fl = fish[i].flow
            let fs = simd_length(SIMD2(fl.x, fl.z))
            intent.gait = .hover
            intent.speed = 0.15 * L + fs * 0.6
            if fs > 0.3 { intent.direction = simd_normalize(-SIMD3(fl.x, 0, fl.z) / fs * 1.5 + intent.direction * 0.4) }
            // (fish fix 2: and never held end-on to the room while it hangs there)
            let dz = intent.direction
            if abs(dz.z) > 0.75 * simd_length(SIMD2(dz.x, dz.z)) {
                let sx: Float = abs(dz.x) > 0.02 ? (dz.x > 0 ? 1 : -1) : (fish[i].side >= 0 ? 1 : -1)
                intent.direction = simd_normalize(SIMD3(sx * abs(dz.z) * 0.95, dz.y, dz.z))
            }
        } else if mode == .mill && relaxed && simd_length(SIMD2(fish[i].flow.x, fish[i].flow.z)) > 0.5 {
            // milling fish drift into the current more than across it
            let fl = fish[i].flow
            intent.direction = simd_normalize(intent.direction - SIMD3(fl.x, 0, fl.z) * 0.15)
        }
        // round 4 liveliness: each fish has its own tempo (some drift, some bustle), and the hang above
        intent.speed *= fish[i].tempo
        fish[i].hangWait -= dt
        if fish[i].hangWait <= 0 {
            fish[i].hangWait = rng.range(18, 60)
            if relaxed && mode != .travel && visitSteer == nil { fish[i].hang = rng.range(2, 6) }
        }
        if !relaxed { fish[i].hang = 0 }
        // individual darts: now and then a fish flicks off sideways and rejoins (very tetra); none at night
        if nightK > 0.5 { fish[i].dartWait = max(fish[i].dartWait, 3) }
        fish[i].dartWait -= dt
        if fish[i].dartWait <= 0 && alarm < 0.3 {
            fish[i].dartWait = rng.range(sp.dartEvery.lowerBound, sp.dartEvery.upperBound)   // round 4: per species
            fish[i].dartLeft = rng.range(0.25, 0.5) * sp.timeScale
            let turn = (rng.unit() < 0.5 ? 1 : -1) * rng.range(0.6, 1.6)
            let f = me.forward
            let c = cos(turn), sn = sin(turn)
            fish[i].dartDir = simd_normalize(field.steer(position: me.pos, velocity: me.vel, forward: me.forward,
                                                         desire: SIMD3(f.x * c + f.z * sn, rng.range(-0.25, 0.25), -f.x * sn + f.z * c) + avoid(me) * 0.5,
                                                         length: L, radius: L * 0.3, range: 9 * K, side: fish[i].side))
        }
        if fish[i].dartLeft > 0 {
            fish[i].dartLeft -= dt
            intent.direction = fish[i].dartDir
            intent.speed = max(intent.speed, sp.cruiseBL * sp.dartSpeed * L)
            intent.urgency = max(intent.urgency, 0.5)
            intent.gait = sp.gait
        }
        if stickerD != nil {
            // going for the sticker: straight there, whatever the school is doing (pausing, milling)
            intent.direction = simd_normalize(desire + SIMD3(0, 1e-5, 0))
            intent.speed = sp.cruiseBL * 1.5 * L
            intent.gait = sp.gait == .scull ? .scull : .burstCoast
            fish[i].errand = .none; fish[i].dartLeft = 0; fish[i].hang = 0
        }
        if fish[i].feedSpeed > 0 {
            intent.speed = max(intent.speed * 0.5, sp.cruiseBL * fish[i].feedSpeed * L * fish[i].personal)
            intent.gait = sp.gait == .scull ? .scull : .burstCoast
            intent.urgency = max(intent.urgency, 0.3)
            fish[i].errand = .none; fish[i].dartLeft = 0; fish[i].hang = 0
        }
        if let vs = visitSteer {
            // (overnight motion pass: the visit's own speed, which eases off as it slips in behind the cover)
            intent.speed = vs.speedBL * L * fish[i].personal
            intent.gait = sp.gait
            intent.urgency = 0
            fish[i].errand = .none; fish[i].dartLeft = 0
        } else {
            errands(i, &intent, relaxed: relaxed && mode != .travel, dt: dt)
        }
        if isLoach { loachDance(i, me, &intent, dt: dt, visiting: visitSteer != nil) }
        if sp.gait == .scull { intent.gait = .scull }   // round 4 (species): a sculling species never switches to the tail gaits
        if nightK > 0 && fish[i].fear < 0.3 && alarm < 0.3 && fish[i].feedSpeed <= 0 {
            // night: nearly still, fins barely moving
            intent.speed *= 0.25 + 0.75 * activity
            if nightK > 0.6 && sp.gait != .scull { intent.gait = .hover; intent.speed = min(intent.speed, 0.2 * L) }
            fish[i].chaseLeft = 0
        }
        if fish[i].aggroStage == 1 { intent.speed = 0.15 * L; intent.gait = .hover }   // the flare: holding still
        if fish[i].aggroStage >= 1 {
            // staged: straight at the victim whatever the school is doing (pausing, milling)
            intent.direction = simd_normalize(desire + SIMD3(0, 1e-5, 0))
            fish[i].errand = .none; fish[i].dartLeft = 0; fish[i].hang = 0
            if fish[i].aggroStage >= 2 { intent.gait = .burstCoast; intent.urgency = 0.8 }
        }
        if fish[i].chaseLeft > 0 {
            intent.speed = max(intent.speed, sp.cruiseBL * (sp.id == "ram" ? 2.2 : (fish[i].aggroStage == 2 ? 4.2 : 2.8)) * L)
            intent.urgency = max(intent.urgency, 0.6)
            intent.gait = sp.gait == .scull ? .scull : .burstCoast
        }
        // fish fix: a big sculling disc (the discus) follows a smoothed wish. Its brain's direction flipped between the
        // front and the back glass from one think to the next (cohesion against the glass push), the slow disc turned
        // to and fro and never got way on: 0.3 to 2 cm/s for tens of seconds. Smoothed over a second or so it commits,
        // and at least a little way on keeps the fins and the tail working (calm, never frozen).
        // fish fix 2: out of the path of a board on the move (falling, rising in the net, knocked): across it, quickly
        if sp.lengthCM >= 5, let dd = FishAlbumKeepOut.dodge(scene, pos: me.pos, reach: max(0.2 * L, halfBL * L), L: L) {
            intent.direction = dd; intent.speed = max(intent.speed, 2.5 * L); intent.urgency = max(intent.urgency, 0.8)
            if sp.gait == .scull { intent.gait = .scull; fish[i].dirSmooth = dd; if fish[i].motor.scull.dart <= 0 { fish[i].motor.scull.dartRequest = 0.8 } }
            else { intent.gait = .burstCoast }
        }
        if sp.gait == .scull && sp.lengthCM > 12 {
            let calmNow = intent.urgency < 0.3
            let k = calmNow ? min(1, dt / 1.4) : 1
            var ds = fish[i].dirSmooth + (intent.direction - fish[i].dirSmooth) * k
            if simd_length(ds) < 0.2 { ds = intent.direction }
            fish[i].dirSmooth = simd_normalize(ds)
            intent.direction = fish[i].dirSmooth
            if calmNow && nightK < 0.5 { intent.speed = max(intent.speed, 0.28 * L) }
            // fish fix 2: never held rigidly end-on to the room (head-on it is a sliver with fins, for 12 s): a calm
            // disc wanting to face the glass or the back turns most of the way side-on and drifts along it
            if calmNow && abs(intent.direction.z) > 0.6 {
                // (toward the middle when it is near an end of the tank: it had turned side-on into the end glass, its wish
                // flipping each second, and hung there end-on for 7 s)
                let nearEnd = abs(me.pos.x) > tank.width / 2 - 1.6 * L
                let sx: Float = nearEnd ? (me.pos.x > 0 ? -1 : 1) : (abs(intent.direction.x) > 0.05 ? (intent.direction.x > 0 ? 1 : -1) : (me.pos.x > 0 ? -1 : 1))
                intent.direction = simd_normalize(SIMD3(intent.direction.x + sx * 0.9, intent.direction.y, intent.direction.z * 0.5))
                fish[i].dirSmooth = simd_normalize(fish[i].dirSmooth + (intent.direction - fish[i].dirSmooth) * min(1, dt / 1.4))
            }
        }
        if fish[i].ghost > 0 {
            intent.direction = simd_normalize(fish[i].ghostDir * 1.5 + intent.direction * 0.2 + SIMD3(0, 1e-4, 0))
            intent.speed = max(intent.speed, 0.6 * L)
        }
        if fish[i].stallT > 0.6 { fish[i].stallHold = 1.6; fish[i].stallT = 0 }
        if fish[i].stallHold > 0 { fish[i].stallHold -= dt }
        if fish[i].stallHold > 0 && sp.gait != .scull {
            // motion 3: held fast (a glass corner, a stone, the album) and still beating: it stops pushing, hovers on its fins
            // and turns out toward open water instead of thrashing on the spot
            var out = SIMD3<Float>(-me.pos.x, 0, -tank.depth * 0.5 - me.pos.z)
            out = simd_length(out) > 1e-3 ? simd_normalize(out) : -me.forward
            out += field.escapeDirection(from: me.pos, reach: L) * 0.5
            intent.direction = simd_normalize(intent.direction * 0.3 + out + SIMD3(0, 1e-4, 0))
            // (held for 1.6 s: without the hold it flipped back to full bursts a quarter second later and kept thrashing)
            intent.speed = min(intent.speed, 0.45 * L)
            intent.gait = .hover
            intent.urgency = min(intent.urgency, 0.3)
        }
        fish[i].intent = intent
    }

    /// Small life: pecks at the sand or a stem, a yawn, a rare scratch on the sand.
    private func errands(_ i: Int, _ intent: inout FishIntent, relaxed: Bool, dt: Float) {
        let me = fish[i].motor
        let L = me.L
        let ground = sandHeight?(me.pos.x, me.pos.z) ?? 3
        fish[i].yawnWait -= dt
        if fish[i].yawnWait <= 0 {
            fish[i].yawnWait = rng.range(90, 300)
            if relaxed && fish[i].dartLeft <= 0 { fish[i].motor.yawn() }
        }
        switch fish[i].errand {
        case .none:
            guard relaxed else { return }
            fish[i].peckWait -= dt
            fish[i].scratchWait -= dt
            if isLoach && fish[i].scratchWait <= 0 {
                // a loach lies down: a patch of sand a body length or two ahead, at its own odd angle
                fish[i].scratchWait = rng.range(25, 70)
                let f = me.forward
                let x = me.pos.x + f.x * 1.5 * L, z = min(-0.5 * L, max(-tank.depth + 0.5 * L, me.pos.z + f.z * 1.5 * L))
                let side: Float = rng.unit() < 0.5 ? 1 : -1
                let roll = side * (rng.unit() < 0.6 ? rng.range(1.0, 1.45) : rng.range(0.3, 0.8))
                fish[i].errand = .rest(target: SIMD3(x, (sandHeight?(x, z) ?? 3), z), roll: roll, clock: 0, dur: rng.range(5, 14))
                AQMotionLog.write(simTime, "loach\(i)", String(format: "rest roll %.2f", roll), me.pos)
                return
            }
            if fish[i].scratchWait <= 0 {
                fish[i].scratchWait = rng.range(80, 260)
                if me.pos.y - ground < 22 * K {
                    let f = me.forward
                    let x = me.pos.x + f.x * 3 * L, z = me.pos.z + f.z * 3 * L
                    fish[i].errand = .scratch(target: SIMD3(x, (sandHeight?(x, z) ?? 3) + 0.25 * L, z), phase: 0, clock: 0,
                                              side: rng.unit() < 0.5 ? 1 : -1)
                }
            } else if fish[i].peckWait <= 0 {
                fish[i].peckWait = isLoach ? rng.range(2, 9) : rng.range(10, 45)   // (a loach noses the sand all the time)
                // round 4: a grazer (the blue tang, the mandarin) picks at the rock: the nearest stone or wood surface
                // within reach, found by stepping down the hardscape's distance field
                if Self.grazers.contains(species.id), let ob = obstacle {
                    var p = me.pos + me.forward * (2 * L)
                    var found = false
                    for _ in 0..<6 {
                        let d = ob(p)
                        if d < 0.3 { found = true; break }
                        if d > 25 { break }
                        let e: Float = 0.5
                        var g = SIMD3(ob(p + SIMD3(e, 0, 0)) - d, ob(p + SIMD3(0, e, 0)) - d, ob(p + SIMD3(0, 0, e)) - d)
                        if simd_length(g) < 1e-5 { break }
                        g = simd_normalize(g)
                        p -= g * d
                    }
                    if found {
                        fish[i].peckWait = rng.range(6, 20)
                        fish[i].errand = .peck(target: p, pecks: 2 + Int(rng.unit() * 4), clock: 0, left: 9)
                        return
                    }
                }
                // a stem close by, or the sand if it is low enough
                if let st = field.stems.nearest(me.pos, reach: 9 * K), st.d > 0 {
                    let tg = me.pos - st.n * st.d
                    fish[i].errand = .peck(target: tg, pecks: 1 + Int(rng.unit() * 3), clock: 0, left: 7)
                } else if me.pos.y - ground < 16 * K {
                    let f = me.forward
                    let x = me.pos.x + f.x * 1.5 * L, z = me.pos.z + f.z * 1.5 * L
                    fish[i].errand = .peck(target: SIMD3(x, (sandHeight?(x, z) ?? 3) + 0.4, z), pecks: 1 + Int(rng.unit() * 3), clock: 0, left: 7)
                }
            }
        case .peck(let target, let pecks, var clock, var left):
            left -= dt
            let nose = me.pos + me.forward * (0.5 * L)
            let to = target - nose
            let d = simd_length(to)
            intent.direction = simd_normalize(to + SIMD3(0, 1e-4, 0))
            intent.urgency = 0
            // overnight motion pass: the head goes down to the food, the body follows at an angle (no level sinking)
            intent.pitchLimit = 0.68   // (fish fix: 0.85 tipped it near the vertical; at most about 40 degrees)
            if d > 0.9 * L && clock == 0 {
                // the approach: slow, nose toward the spot; the last few body lengths on the fins, head tipped down
                if d < 3.5 * L {
                    intent.speed = (0.5 + 0.25 * d / L) * L
                    intent.gait = .hover
                } else {
                    intent.speed = 0.7 * species.cruiseBL * L
                    intent.gait = .burstCoast
                }
            } else {
                // the pecks: a little lunge, mouth open, and a back-off on the pectorals, facing the spot all the time;
                // each peck its own length (never a metronome)
                clock += dt
                func h01(_ k: Int) -> Float { let x = sin(Float(fish[i].id) * 12.9898 + Float(k) * 78.233) * 43758.547; return x - floor(x) }
                var tAcc: Float = 0, k = 0, per: Float = 0.55 * species.timeScale
                while k < 8 {
                    per = 0.55 * species.timeScale * (0.75 + 0.55 * h01(k))
                    if clock < tAcc + per { break }
                    tAcc += per; k += 1
                }
                let ph = min(1, (clock - tAcc) / per)
                intent.gait = .hover
                // a grazer tilts its body to the rock as it picks (the tang turns its flank and head down to the stone)
                if Self.grazers.contains(species.id) { fish[i].motor.rollBias = 0.55 * (to.x >= 0 ? 1 : -1) }
                if ph < 0.3 { intent.speed = 1.6 * L; fish[i].motor.gapeBias = 1 }
                else { intent.speed = 0; intent.back = ph < 0.65 ? 0.6 * L : 0; fish[i].motor.gapeBias = 0 }
                if k >= pecks { left = 0 }
            }
            if left <= 0 || !relaxed {
                fish[i].errand = .none; fish[i].motor.gapeBias = 0
                if Self.grazers.contains(species.id) { fish[i].motor.rollBias = 0 }
                fish[i].dartLeft = 0.3 * species.timeScale     // and back to the others
                fish[i].dartDir = simd_normalize(centroid - me.pos + SIMD3(0, 2 * L, 0))
            } else {
                fish[i].errand = .peck(target: target, pecks: pecks, clock: clock, left: left)
            }
        case .scratch(let target, var phase, var clock, let side):
            clock += dt
            if phase == 0 {
                // the dive
                let to = target - me.pos
                intent.direction = simd_normalize(to + SIMD3(0, 1e-4, 0))
                intent.speed = 2.2 * species.cruiseBL * L
                intent.gait = .burstCoast
                intent.urgency = 0.4
                if simd_length(to) < 0.8 * L || clock > 3 { phase = 1; clock = 0 }
                if !relaxed { fish[i].errand = .none; return }
            } else {
                // over on one flank and a flick along the sand, then up and away
                let flick = 0.32 * species.timeScale
                fish[i].motor.rollBias = side * 1.25 * sin(Float.pi * min(1, clock / flick))
                let f = me.forward
                intent.direction = simd_normalize(SIMD3(f.x, clock < flick ? -0.05 : 0.5, f.z))
                intent.speed = 3.2 * species.cruiseBL * L
                intent.urgency = 0.8
                if clock > flick * 2 { fish[i].errand = .none; fish[i].motor.rollBias = 0; return }
            }
            fish[i].errand = .scratch(target: target, phase: phase, clock: clock, side: side)
        case .rest(let target, let roll, var clock, let dur):
            var tg = target; tg.y = (sandHeight?(target.x, target.z) ?? 3) + 0.16 * L
            let to = tg - me.pos
            let d = simd_length(SIMD2(to.x, to.z))
            if clock == 0 && d > 0.5 * L {
                // down to the spot, nose first, on the fins
                intent.direction = simd_normalize(to + SIMD3(0, 1e-4, 0))
                intent.speed = (0.4 + 0.3 * min(1, d / (2 * L))) * L
                intent.gait = .hover
                intent.pitchLimit = 0.6
                if !relaxed { fish[i].errand = .none; return }
                fish[i].errand = .rest(target: target, roll: roll, clock: 0, dur: dur)
                return
            }
            clock += dt
            let settle = min(1, clock / 1.2), rise = max(0, (clock - dur) / 0.8)
            let k = settle * (1 - min(1, rise))
            // it lets itself down and tips over (slowly: the fins lower it), lies still but for the gills and a stir of
            // the fins, then rights itself with a wriggle and goes
            fish[i].keelT = 0.3 - 0.17 * k
            fish[i].motor.rollBias = roll * k * k * (3 - 2 * k)
            intent.direction = simd_normalize(SIMD3(me.forward.x, -0.3 * (1 - k) - 0.02, me.forward.z) + SIMD3(0, 0, 1e-5))
            intent.speed = 0.05 * L
            intent.gait = .hover
            intent.stir = 1   // motion 3: resting, but the tail and fins stir now and then
            if !relaxed || rise >= 1 {
                fish[i].errand = .none; fish[i].motor.rollBias = 0; fish[i].keelT = 0.3
                fish[i].dartLeft = 0.25 * species.timeScale
                fish[i].dartDir = simd_normalize(me.forward + SIMD3(0, 0.25, 0))
                return
            }
            fish[i].errand = .rest(target: target, roll: roll, clock: clock, dur: dur)
        }
    }

    // MARK: Overnight motion pass: the clown loaches' glass dance

    /// Every minute or two, when the tank is calm, the loaches go to the front glass together and swim up it and back
    /// down a few times each, a loose gang, each on its own legs (they turn at the top and the bottom when they get
    /// there, not on a clock).
    private func loachDanceThink(_ dt: Float, maxFear: Float) {
        danceWait -= dt
        guard danceWait <= 0 else { return }
        danceWait = rng.range(50, 140)
        guard alarm < 0.15, maxFear < 0.15 else { return }
        // a stretch of front glass with no album standing in front of it (they would be climbing between the album and
        // the glass, out of sight); none free: no dance this time
        var found = false
        for _ in 0..<12 {
            let side: Float = rng.unit() < 0.5 ? -1 : 1
            let x = side * rng.range(22, tank.width / 2 - 12)
            let clear = (scene?.sleeveObstacles ?? []).allSatisfy { o in
                [Float(8), 22, 36].allSatisfy { y in o.distance(to: SIMD3(x, y, -4)) > 14 }
            }
            if clear { danceX = x; found = true; break }
        }
        guard found else { return }
        danceTop = min(tank.waterline - 8, rng.range(26, 44))
        AQMotionLog.write(simTime, "loaches", "glass dance", SIMD3(danceX, danceTop, -3))
        for i in fish.indices where fish[i].visit.state == .present {
            fish[i].danceLegs = 3 + Int(rng.unit() * 4)
            fish[i].danceUp = false          // (first down to the foot of the glass; the legs start there)
            fish[i].danceFromX = danceX + Float(fish[i].id % 3) * 4 - 4
            fish[i].danceLegT = -6   // (the first leg includes the swim over to the glass)
            fish[i].danceDelay = rng.range(0, 2.5)
            if case .rest = fish[i].errand { fish[i].motor.rollBias = 0; fish[i].keelT = 0.3; fish[i].errand = .none }
        }
    }

    private func loachDance(_ i: Int, _ me: FishMotor, _ intent: inout FishIntent, dt: Float, visiting: Bool) {
        guard fish[i].danceLegs > 0 else { return }
        if visiting || fish[i].fear > 0.3 || alarm > 0.3 {
            AQMotionLog.write(simTime, "loach\(i)", String(format: "dance ends: visiting %d fear %.2f alarm %.2f", visiting ? 1 : 0, fish[i].fear, alarm), me.pos)
            fish[i].danceLegs = 0; return
        }
        if fish[i].danceDelay > 0 { fish[i].danceDelay -= dt; return }
        let L = me.L
        if case .rest = fish[i].errand { fish[i].motor.rollBias = 0; fish[i].keelT = 0.3 }
        fish[i].errand = .none; fish[i].hang = 0; fish[i].dartLeft = 0
        let jx = Float(fish[i].id % 3) * 4 - 4
        let z: Float = -0.45 * L
        let sand = sandHeight?(danceX + jx, z - 1) ?? 4
        // each leg ends a little to one side of where it began, so the fish turns at the top and the bottom
        // fish fix: up the glass steep, but down again in a slanted glide (body at most about 40 degrees, never a
        // vertical drop): the foot of each down leg is 1.3 drops along the glass, alternately out and back
        let home = danceX + jx
        let topY = danceTop + Float(fish[i].id % 4) * 2.5
        // (up: steep, a quarter of the rise along the glass so it has way on to pitch up; down: 1.2 rises along it,
        // out toward the middle and back home on alternate legs)
        let span = max(6, topY - sand - 0.6 * L)
        let sgn: Float = danceX > 0 ? 1 : -1
        let run = 1.45 * span
        let atHome = abs(fish[i].danceFromX - home) < 0.5 * run
        var bx = atHome ? home - sgn * run : home
        bx = min(tank.width / 2 - L, max(-tank.width / 2 + L, bx))
        // the slanted leg needs clear glass too (an album standing there held a loach under it, rowing in place):
        // none clear, or a leg that goes nowhere for 7 s, and the dance ends
        fish[i].danceLegT += dt
        func clearAt(_ x: Float) -> Bool {
            (scene?.sleeveObstacles ?? []).allSatisfy { o in [Float(8), 22, 36].allSatisfy { y in o.distance(to: SIMD3(x, y, -4)) > 12 } }
        }
        if !clearAt(bx) || !clearAt((bx + fish[i].danceFromX) / 2) || fish[i].danceLegT > 7 {
            AQMotionLog.write(simTime, "loach\(i)", String(format: "dance ends: leg blocked (clear %d, leg %.1f s)", clearAt(bx) ? 1 : 0, fish[i].danceLegT), me.pos)
            fish[i].danceLegs = 0; fish[i].danceLegT = 0; return
        }
        let bottom = SIMD3<Float>(bx, sand + 0.6 * L, z)
        let tx = min(tank.width / 2 - L, max(-tank.width / 2 + L, fish[i].danceFromX + 0.25 * span * (atHome ? -sgn : sgn)))
        let top = SIMD3<Float>(tx, topY, z)
        let goal = fish[i].danceUp ? top : bottom
        let to = goal - me.pos
        if AQMotionLog.on && stepIndex % 40 == 0 {
            AQMotionLog.write(simTime, "loach\(i)", String(format: "dance %@ legs %d pitch %.2f", fish[i].danceUp ? "up" : "down", fish[i].danceLegs, me.pitch), me.pos)
        }
        // a leg ends when it gets to its end on the glass (not on the way over to it)
        if simd_length(to) < 0.45 * L + 1 && me.pos.z > -1.5 * L {
            fish[i].danceUp.toggle(); fish[i].danceLegs -= 1
            fish[i].danceFromX = me.pos.x
            fish[i].danceLegT = 0
            if fish[i].danceLegs <= 0 { fish[i].dartLeft = 0.3 * species.timeScale; fish[i].dartDir = simd_normalize(SIMD3(-danceX, -0.5, -20)) }
            return
        }
        // getting to the glass: an easy swim; on the glass: a hard wriggling dash, the body steep against it
        let onGlass = me.pos.z > -2.5 * L && (!fish[i].danceUp || abs(me.pos.x - goal.x) < 3 * L)
        intent.direction = simd_normalize(to + SIMD3(0, 1e-4, 0))
        intent.speed = (onGlass ? 2.6 : 1.4) * species.cruiseBL * L
        intent.gait = .burstCoast
        intent.urgency = onGlass ? 0.45 : 0.15
        intent.pitchLimit = onGlass && fish[i].danceUp ? 1.25 : 0.68
    }

    /// Round 4: where sub-group g sits relative to the school's goal at time t (cm): mostly zero, now and then
    /// 15 to 30 cm off to its own side and height, so the shoal splits and rejoins.
    private func groupOffset(_ g: Int, _ t: Float) -> SIMD3<Float> {
        if g == 0 { return .zero }
        let gf = Float(g)
        let swell = max(0, sin(t * (0.021 + 0.007 * gf) + gf * 2.3))
        let a = t * 0.017 + gf * 2.1
        return SIMD3(cos(a) * 26, sin(t * 0.05 + gf) * 7, sin(a) * 9) * swell * swell
    }

    /// Round 4: species that graze algae off the rock (tilting to it while they pick).
    static let grazers: Set<String> = ["bluetang", "mandarin"]

    private func pickGoal(far: Bool, from cen: SIMD3<Float>) {
        for _ in 0..<20 {
            let g = SIMD3<Float>(rng.range(-tank.width / 2 + 18 * K, tank.width / 2 - 18 * K),
                                 rng.range(species.depthBand.lowerBound + 2, species.depthBand.upperBound - 2),
                                 rng.range(-tank.depth + 10 * K, -7 * K))
            if let ob = obstacle, ob(g) < 8 * K { continue }
            if far && simd_length(g - cen) < 40 { continue }
            goal = g; goalAge = 0
            return
        }
    }

    /// Look-ahead push off the glass, floor and surface (wood, rock, sleeves and stems: `field`).
    private func avoid(_ m: FishMotor) -> SIMD3<Float> {
        let ahead = m.pos + m.forward * (1.6 * m.L + max(0, simd_dot(m.vel, m.forward)) * 0.6)
        var push = SIMD3<Float>.zero
        let mx: Float = 9 * K, mf: Float = 4 * K, mb: Float = 7 * K
        let hx = tank.width / 2
        if ahead.x > hx - mx { push.x -= pow((ahead.x - (hx - mx)) / mx, 2) * 4 }
        if ahead.x < -hx + mx { push.x += pow(((-hx + mx) - ahead.x) / mx, 2) * 4 }
        if ahead.z > -mf { push.z -= pow((ahead.z + mf) / mf, 2) * 4 }
        if ahead.z < -tank.depth + mb { push.z += pow(((-tank.depth + mb) - ahead.z) / mb, 2) * 4 }
        let floor = (sandHeight?(ahead.x, ahead.z) ?? 3) + 4 * K
        if ahead.y < floor + 4 * K { push.y += pow((floor + 4 * K - ahead.y) / (4 * K), 2) * 3 }
        let top = tank.waterline - 5 * K
        if ahead.y > top { push.y -= pow((ahead.y - top) / (5 * K), 2) * 3 }
        return push
    }
}


// MARK: - Round 4: visits (AquariumPopulation)

extension AquariumFishSchool: AquariumVisitorGroup {
    public var visitorCount: Int { fish.count }
    public func visitState(_ i: Int) -> FishVisitState { fish[i].visit.state }
    public func beginLeaving(_ i: Int, door: SIMD3<Float>) { fish[i].visit.bodyL = fish[i].motor.L; fish[i].visit.leave(door: door) }
    public func visitorPosition(_ i: Int) -> SIMD3<Float>? { fish[i].visit.isAway ? nil : fish[i].motor.pos }
    public var visitorLength: Float { species.lengthCM }
    public func beginArriving(_ i: Int, door: SIMD3<Float>, toward: SIMD3<Float>) {
        // (it was away, out of sight; the door is a spot hidden behind cover, so it is placed there unseen)
        fish[i].visit.arrive(door: door, toward: toward)
        var m = fish[i].motor
        m.pos = door
        let d = toward - door
        m.yaw = atan2(-d.z, d.x)
        m.vel = m.forward * species.cruiseBL * m.L
        m.pitch = 0; m.roll = 0
        fish[i].motor = m
        fish[i].fear = 0; fish[i].errand = .none; fish[i].pendingStartle = nil
        fish[i].shade?.set(0)
    }
    public func setAway(_ i: Int) {
        fish[i].visit.goAway()
        fish[i].node.isHidden = true
        fish[i].shade?.set(1)
    }
}

// MARK: - Round 4: the net (FishNet.swift; the contract is AquariumNetState)
//
// The tetras notice the net coming into the water (the whole school startles, as for a splash), keep out of
// its path (a C-start when it closes on one, a steady push off its line otherwise) and never swim through the
// hoop or the bag. One fish may be part of the net's catch plan:
// - nearMiss: it does not see the hoop coming; brushed, it bolts.
// - wriggleFree: drawn into the bag, it thrashes, then squirts out over the rim before `releaseTime`.
// - leapFromNet: it stays in the bag as it is lifted out; with the hoop above the water it flips out, flies on a
//   ballistic arc (drawn in the air, not through the water), dives back in nose first with a splash.
// Afterwards it hides at the refuge, breathing fast (the C-start's exertion), and comes back on its own clock.

extension AquariumFishSchool {
    fileprivate var waterline: Float { tank.waterline }

    private func netThink(_ dt: Float) {
        guard let nv = netNow else {
            if netWasIn || netCatch != nil { netEnd() }
            netWasIn = false; netPlanDone = false
            society?.netClaim = nil
            return
        }
        let net = nv.net
        let inWater = nv.inWater(waterline: waterline)
        if inWater && !netWasIn {
            netWasIn = true
            // the net coming in: the school startles as for a splash and shelters away from it
            react(to: AquariumDisturbance(position: net.hoopCenter, strength: 0.55, time: simTime))
        }
        if netCatch == nil && !netPlanDone && net.catchPlan != .none && inWater && (net.phase == .reaching || net.phase == .scooping)
            && society?.netClaim == nil && species.lengthCM < 9 {   // round 4: one catch per visit; small school fish only
            netPlanDone = true
            society?.netClaim = species.id
            // the fish nearest the hoop's way (its mouth, a little ahead): the one that did not get out in time
            let ahead = net.hoopCenter + nv.fwd * net.hoopHalf.y + net.velocity * 0.4
            var best = -1, bd: Float = 1e9
            for i in fish.indices where fish[i].visit.state == .present {
                let d = simd_length(fish[i].motor.pos - ahead)
                if d < bd { bd = d; best = i }
            }
            if best >= 0 {
                var c = FishNetCatch(fish: best, plan: net.catchPlan)
                c.bagUV = SIMD3(rng.range(-0.3, 0.3), rng.range(-0.55, -0.2), rng.range(0.45, 0.7))
                c.flipDir = rng.unit() < 0.5 ? 1 : -1
                netCatch = c
                fish[best].errand = .none; fish[best].pendingStartle = nil
            }
        }
        // the plan's marked fish: a near miss is brushed when the hoop reaches it; the others are scooped
        if var c = netCatch, c.stage == .marked {
            let me = fish[c.fish].motor
            let d = nv.distance(me.pos)
            switch c.plan {
            case .nearMiss:
                if d < 1.2 * me.L + 2 {
                    let e = nv.escape(me.pos, side: fish[c.fish].side)
                    fish[c.fish].pendingStartle = (simTime + 0.01, atan2(-e.z, e.x), 1)
                    fish[c.fish].fear = 1; fish[c.fish].fearTau = 22
                    netBrush = 0.7; netBrushFish = c.fish
                    netCatch = nil
                    return
                }
                if net.phase == .lifting || net.phase == .leaving { netCatch = nil; return }
            default:
                // scooped when the hoop's mouth is on it (or, late in the sweep, wherever it is: the plan holds)
                let q = nv.local(me.pos)
                let mouth = d < 0.6 * me.L || (q.z < 1.5 * me.L && q.z > -0.5 * net.bagDepth && d < 2 * me.L)
                if mouth || (net.phase == .scooping && net.phaseTime > 1.1) || net.phase == .lifting {
                    c.stage = .drawn; c.t = 0; c.from = me.pos; c.pos = me.pos; c.yaw = me.yaw
                }
                if net.phase == .leaving { netCatch = nil; return }
            }
            netCatch = c
        }
    }

    /// Off the net's path: a push away from it and a C-start when it closes in (the marked fish does not see it).
    private func netAvoid(_ nv: FishNetView, _ i: Int, _ desire: inout SIMD3<Float>) {
        if let c = netCatch, c.fish == i {
            if c.stage == .marked {
                // unaware (or cornered), it ends up across the hoop's way
                let p = nv.net.hoopCenter + nv.net.velocity * 0.5
                desire = desire * 0.3 + simd_normalize(p - fish[i].motor.pos + SIMD3(0, 1e-4, 0)) * 1.6
                fish[i].fear = 0
            }
            return
        }
        guard nv.inWater(waterline: waterline) else { return }
        let me = fish[i].motor
        let L = me.L
        let d = nv.distance(me.pos)
        let ap = nv.approach(me.pos)
        let alert = 4 * L + 16
        let inPath = ap.miss < 2.5 * L + 6 && ap.time < 1.6
        guard d < alert || inPath else { return }
        let e = nv.escape(me.pos, side: fish[i].side)
        let k = 1 - min(d, alert) / alert
        desire += e * (1.2 + 3.5 * k + (inPath ? 1.5 : 0))
        fish[i].fear = max(fish[i].fear, 0.45 + 0.4 * k)
        fish[i].errand = .none
        // fast start: a small fish closes on a C-bend and is gone
        if d < 2.2 * L + 5 && fish[i].pendingStartle == nil && me.escape == nil && rng.unit() < 0.6 {
            fish[i].pendingStartle = (simTime + Double(rng.range(0.01, 0.04)), atan2(-e.z, e.x) + rng.gauss() * 0.25, 0.85)
        }
    }

    /// Hard limit: no fish inside the hoop or the bag (but the caught one).
    private func netResolve(_ nv: FishNetView, _ i: Int, _ p: inout SIMD3<Float>, _ v: inout SIMD3<Float>) {
        if let c = netCatch, c.fish == i, c.stage != .marked { return }
        let r = fish[i].motor.L * 0.3
        let d = nv.distance(p)
        guard d < r else { return }
        let e = nv.escape(p, side: fish[i].side)
        p += e * (r - d)
        let vn = simd_dot(v - nv.net.velocity, e)
        if vn < 0 { v -= e * vn }
    }

    /// The caught fish, one fixed step: its position, heading and thrash come from the net and the plan.
    private func netStep(_ h: Float) {
        guard var c = netCatch else { return }
        let i = c.fish
        var m = fish[i].motor
        let L = m.L
        c.t += h
        let nv = netNow
        // the bag gone with the fish still in it (the net was taken away early): it drops out where it is
        if nv == nil && (c.stage == .drawn || c.stage == .inBag || c.stage == .squirt) {
            if c.pos.y > waterline { c.stage = .air; c.vel = SIMD3(0, 20, 0) } else { c.stage = .done }
            c.t = 0
        }
        let wasAbove = c.pos.y > waterline
        switch c.stage {
        case .marked, .done, .bob: break
        case .drawn:
            let k = min(1, c.t / 0.45)
            let target = nv!.bagPoint(u: c.bagUV.x, v: c.bagUV.y, w: c.bagUV.z)
            c.pos = c.from + (target - c.from) * (k * k * (3 - 2 * k))
            c.thrash = 1
            if k >= 1 { c.stage = .inBag; c.t = 0 }
        case .inBag:
            let tt = c.t
            // its weight: it slides to the lowest part of the bag (wherever that is as the net turns and lifts)
            var low = c.bagUV, ly: Float = 1e9
            for u in [-0.45, 0, 0.45] as [Float] { for v in [-0.6, 0, 0.6] as [Float] { for w in [0.45, 0.7, 0.88] as [Float] {
                let y = nv!.bagPoint(u: u, v: v, w: w).y
                if y < ly { ly = y; low = SIMD3(u, v, w) }
            } } }
            c.bagUV += (low - c.bagUV) * min(1, h * 3)
            let u = c.bagUV.x + 0.28 * sin(tt * 6.1) * c.thrash
            let v = c.bagUV.y + 0.12 * sin(tt * 4.3 + 1) * c.thrash
            let w = c.bagUV.z + 0.08 * sin(tt * 3.7) * c.thrash
            c.pos = nv!.bagPoint(u: u, v: v, w: w)
            // bursts of thrashing with short rests (a netted fish fights, stops, fights)
            c.thrash = 0.35 + 0.65 * max(0, sin(tt * 2.6)) + 0.2 * sin(tt * 11)
            c.yaw += h * 14 * sin(tt * 17) * c.thrash
            netAirTime = c.pos.y > waterline ? netAirTime + h : 0
            let net = nv!.net
            if c.plan == .wriggleFree && simTime >= net.releaseTime - 0.8 {
                c.stage = .squirt; c.t = 0; c.from = c.pos
            } else if c.plan == .leapFromNet && c.pos.y <= waterline && simTime >= net.releaseTime {
                // QA (round 4): the release time came with the bag still under water. A leap from there never reached
                // the surface, so nothing caught it and the fish fell through the bed (seen at y -170 to -630, and out
                // through the front glass). Out over the rim under water instead, like wriggleFree.
                c.stage = .squirt; c.t = 0; c.from = c.pos
            } else if c.plan == .leapFromNet && ((c.pos.y > waterline + 0.5 && netAirTime > 0.12) || simTime >= net.releaseTime) {
                // as soon as the bag clears the water it flips out, off toward open water, turning over two or three
                // times on the way. The arc is kept low (6 to 10 cm): from this camera everything more than about 2 cm
                // above the waterline is behind the tank's top frame and light bar (a 15 to 20 cm arc was invisible)
                c.stage = .air; c.t = 0
                var out = SIMD3<Float>(net.hoopCenter.x > 0 ? -1 : 1, 0, 0.35)
                out = simd_normalize(out)
                // the arc scales with the air in view above the water: from the camera's top edge at the fish's depth
                // (or the tank's top rim, whichever is lower) down to the waterline (lower the waterline, see more leap)
                let vd = scene?.viewDistance ?? 350
                let camTop = tank.height / 2 + (tank.height / 2) * (vd - c.pos.z) / vd
                let air = max(0, min(camTop, tank.height - 1.5) - waterline)
                let apex = max(2, min(20, air * 0.75 * rng.range(0.85, 1.15)))
                c.vel = out * rng.range(40, 55) + SIMD3(0, (2 * 981 * apex).squareRoot(), 0)
                c.flips = Float(2 + Int(rng.unit() * 2))
            }
        case .squirt:
            let dur: Float = 0.42
            let k = min(1, c.t / dur)
            let rim = nv!.rimTop()
            let outward = simd_normalize(rim - nv!.net.hoopCenter + SIMD3(0, 1e-3, 0))
            let p1 = rim + outward * 2.5
            let p2 = rim + outward * 4 + nv!.fwd * 6 + SIMD3(0, -2, 0)
            let a = c.from + (p1 - c.from) * k, b = p1 + (p2 - p1) * k
            let np = a + (b - a) * k
            c.vel = (np - c.pos) / max(h, 1e-4)
            c.pos = np
            c.thrash = 1
            if k >= 1 { c.stage = .done }
        case .air:
            c.vel.y -= 981 * h
            c.pos += c.vel * h
            c.thrash = max(0, 1 - c.t * 2)
            // QA (round 4): inside the glass on every side, whatever the arc (it flew out through the front pane)
            netKeepInside(&c.pos, &c.vel, L)
            if c.pos.y < waterline && !wasAbove && c.vel.y < 0 {
                // under water and sinking without ever having cleared the surface: just swim on (no splash)
                c.stage = .dive; c.t = 0
                c.vel *= 0.45
            } else if c.pos.y < waterline && wasAbove {
                scene?.splashes.append(AquariumSplash(x: c.pos.x, z: c.pos.z, strength: 0.3, entering: true))
                c.stage = .dive; c.t = 0
                c.vel *= 0.45
            }
        case .dive:
            c.vel *= exp(-h / 0.25)
            c.pos += c.vel * h
            netKeepInside(&c.pos, &c.vel, L)
            if let sh = sandHeight { c.pos.y = max(c.pos.y, sh(c.pos.x, c.pos.z) + L * 0.3) }
            c.thrash = 0.3
            if c.t > 0.45 { c.stage = .done }
        }
        // QA (round 4): never in front of the glass, in any stage (the squirt over the rim aimed at the camera once)
        if c.stage != .marked { netKeepInside(&c.pos, &c.vel, L) }
        // the fish's own splash as it is lifted out in the bag
        if c.stage == .inBag && !c.exitSplashed && c.pos.y > waterline && !wasAbove {
            c.exitSplashed = true
            scene?.splashes.append(AquariumSplash(x: c.pos.x, z: c.pos.z, strength: 0.15, entering: false))
        }
        // pose: in the bag it twists about; in flight and in the dive its nose follows the way it goes
        m.pos = c.pos
        switch c.stage {
        case .air, .dive, .squirt:
            let vh = simd_length(SIMD2(c.vel.x, c.vel.z))
            if vh > 1 { c.yaw = atan2(-c.vel.z, c.vel.x) }
            c.pitch = atan2(c.vel.y, max(vh, 1))
            // flips: a tumble (roll) and a hard tail flex, slowing as it falls
            m.roll = c.stage == .air ? c.flipDir * 2 * .pi * c.flips * min(1, c.t / 0.45) : 0
            if c.stage == .air { c.pitch += 0.9 * sin(c.t * 26) * max(0, 1 - c.t * 2) }
        default:
            c.pitch = 0.5 * c.pitch + 0.5 * (0.35 * sin(c.t * 9))
            m.roll = 0.6 * sin(c.t * 7) * c.thrash
        }
        m.yaw = c.yaw; m.pitch = c.pitch
        m.vel = c.vel
        // the tail beats hard all the while (the motor runs on a thrashing intent)
        var it = FishIntent()
        it.direction = SIMD3(cos(c.yaw + 1.2 * sin(c.t * 13)), 0, -sin(c.yaw + 1.2 * sin(c.t * 13)))
        it.speed = species.cruiseBL * L * (1 + 3 * c.thrash)
        it.urgency = 1
        it.gait = species.gait
        fish[i].intent = it
        fish[i].motor = m
        if c.stage == .done {
            netRelease(i, vel: c.vel)
            netCatch = nil
        } else {
            netCatch = c
        }
    }

    /// QA (round 4): keep the caught fish inside the glass (x and z), turning its velocity back off a pane.
    private func netKeepInside(_ p: inout SIMD3<Float>, _ v: inout SIMD3<Float>, _ L: Float) {
        let mx = tank.width / 2 - L * 0.4, zFront = -L * 0.4, zBack = -tank.depth + L * 0.4
        if p.x > mx { p.x = mx; v.x = -abs(v.x) * 0.3 } else if p.x < -mx { p.x = -mx; v.x = abs(v.x) * 0.3 }
        if p.z > zFront { p.z = zFront; v.z = -abs(v.z) * 0.3 } else if p.z < zBack { p.z = zBack; v.z = abs(v.z) * 0.3 }
    }

    /// Back to its own brain: away from the net with a C-start, frightened for a long while (it hides, breathing
    /// fast, and comes back last).
    private func netRelease(_ i: Int, vel: SIMD3<Float>) {
        var m = fish[i].motor
        m.roll = 0
        m.pitch = max(-0.6, min(0.6, m.pitch))
        m.pos.y = min(m.pos.y, waterline - m.L * 0.5)
        m.vel = vel
        fish[i].motor = m
        var away = refuge - m.pos
        if let nv = netNow { away = nv.escape(m.pos, side: fish[i].side) * 30 + away * 0.3 }
        fish[i].motor.startle(awayYaw: atan2(-away.z, away.x), strength: 1)
        fish[i].motor.startle(awayYaw: atan2(-away.z, away.x), strength: 0.6)   // (twice: the exertion, fast breathing)
        fish[i].pendingStartle = nil
        fish[i].fear = 1
        fish[i].fearTau = rng.range(20, 32)
        fish[i].errand = .none
        if fish[i].node.parent !== node { node.addChildNode(fish[i].node) }
    }

    private func netEnd() {
        if let c = netCatch, c.stage != .marked && c.stage != .done { netRelease(c.fish, vel: c.vel) }
        netCatch = nil
    }

    /// Publish the caught fish for the net (bulge, shake, splashes) and keep its node in the air above the water.
    private func netPublish() {
        if netBrush > 0 { netBrush -= 1.0 / 30 }
        guard let scene else { return }
        if let c = netCatch, c.stage != .marked {
            let f = fish[c.fish]
            scene.netCatchedFishPublish(AquariumNetCaughtFish(position: c.pos, length: f.motor.L, thrash: min(1, c.thrash),
                                                              inBag: c.stage == .drawn || c.stage == .inBag))
            publishedCatch = true
            // above the water it is drawn in the air (true depth, no water medium scale), like the sleeve's air copy
            let above = c.pos.y > waterline
            let parent = above ? scene.airRoot : node
            if f.node.parent !== parent {
                if ProcessInfo.processInfo.environment["AQ_NET_DEBUG"] != nil {
                    print(String(format: "net: %@ fish %d caught, drawn by its own node under %@ (batched %d) y %.1f", species.id, c.fish, above ? "air" : "water", batch != nil ? 1 : 0, c.pos.y))
                }
                parent.addChildNode(f.node)
                f.node.categoryBitMask = above ? (AquariumScene.sleeveCategory | 1) : node.categoryBitMask
            }
        } else if netBrush > 0, fish.indices.contains(netBrushFish) {
            // a near miss: brushed by the hoop, it bolts (published while it is involved)
            let f = fish[netBrushFish]
            scene.netCatchedFishPublish(AquariumNetCaughtFish(position: f.motor.pos, length: f.motor.L, thrash: 1, inBag: false))
            publishedCatch = true
        } else if publishedCatch {
            publishedCatch = false
            scene.netCatchedFishPublish(nil)
        }
    }
}

extension AquariumScene {
    /// The fish code's one writer of `netCaughtFish` (round 4 contract).
    func netCatchedFishPublish(_ f: AquariumNetCaughtFish?) { netCaughtFish = f }
}


// MARK: - Round 4: aggression (owner: "if there are any fish that are aggressive, I'm OK with them sometime showing signs
// of that and nipping another fish either in their own species or other to show interactivity and interest")
//
// Short, occasional, never constant, no injuries. Tiger barbs chase and nip within their own group and harass slow
// long-finned fish (the angelfish, the gouramis); rams hold a small patch on the sand, charge a small fish that comes
// into it, and now and then the two lock lips and push. The fish nipped bolts (FishSociety.nips).

extension AquariumFishSchool {
    @inline(never)
    fileprivate func aggression(_ i: Int, _ me: FishMotor, dt: Float) -> SIMD3<Float>? {
        let id = species.id
        guard id == "tigerbarb" || id == "ram", let soc = society, alarm < 0.3, fish[i].fear < 0.3, !fish[i].visit.isVisiting else {
            fish[i].chaseLeft = 0; fish[i].lock = 0; fish[i].aggroStage = 0; return nil
        }
        let L = me.L
        if id == "ram" && fish[i].home == nil { fish[i].home = me.pos }
        // a lip-lock under way: nose to nose with the other ram, pushing to and fro
        if fish[i].lock > 0 {
            fish[i].lock -= dt
            let j = i == 0 ? 1 : 0
            guard fish.indices.contains(j) else { fish[i].lock = 0; return nil }
            let other = fish[j].motor.pos
            let to = other - me.pos
            let d = simd_length(to)
            let push = sin(Float(simTime) * 5 + Float(i) * 3)
            fish[i].motor.gapeBias = 0.6
            if fish[i].lock <= 0 { fish[i].motor.gapeBias = 0 }
            return simd_normalize(to + SIMD3(0, 1e-4, 0)) * (d > 0.9 * L ? 1 : 0.2 * push)
        }
        if fish[i].chaseLeft > 0 && fish[i].aggroStage == 0 {
            fish[i].chaseLeft -= dt
            let to = fish[i].chaseTarget - me.pos
            if simd_length(to) < 0.7 * L && meetSpot == nil {
                soc.nip(at: fish[i].chaseTarget, time: simTime)      // the nip
                fish[i].motor.gapeBias = 1; fish[i].gapeLeft = 0.2
                fish[i].chaseLeft = 0
                return nil
            }
            return simd_normalize(to + SIMD3(0, 1e-4, 0))
        }
        fish[i].aggroWait -= dt
        if id == "ram" {
            // lip-locking now and then
            lockWait -= dt / Float(max(1, fish.count))
            if lockWait <= 0 && fish.count >= 2 && i == 0 && meetSpot == nil {
                // first both swim out to open sand near the front glass, where it can be seen, then they lock lips
                lockWait = rng.range(70, 150)
                let x = max(-40, min(40, (fish[0].motor.pos.x + fish[1].motor.pos.x) * 0.5))
                let z: Float = -12
                meetSpot = SIMD3(x, (sandHeight?(x, z) ?? 3) + 2.2 * L, z)
                meetLeft = 12
            }
            if let ms = meetSpot, fish.count >= 2 {
                if i == 0 { meetLeft -= dt }
                let side = SIMD3<Float>(i == 0 ? -0.6 * L : 0.6 * L, 0, 0)
                let to = ms + side - me.pos
                if i == 1 && simd_length(fish[0].motor.pos - (ms - SIMD3(0.6 * L, 0, 0))) < 1.2 * L && simd_length(to) < 1.2 * L {
                    let dur = rng.range(2.5, 4)
                    fish[0].lock = dur; fish[1].lock = dur; meetSpot = nil
                    return nil
                }
                if meetLeft <= 0 { meetSpot = nil }
                fish[i].chaseLeft = 0.1
                fish[i].chaseTarget = ms + side
                return simd_normalize(to + SIMD3(0, 1e-4, 0))
            }
            // an intruder in its patch: a charge
            guard fish[i].aggroWait <= 0, let home = fish[i].home else { return nil }
            var target: FishBody?, bd: Float = 10 + 2 * L
            for b in soc.tetras + soc.schools.filter({ $0.key != "ram" && !FishSociety.bigSchoolIDs.contains($0.key) }).sorted(by: { $0.key < $1.key }).flatMap({ $0.value }) {
                let d = simd_length(b.position - home)
                if d < bd { bd = d; target = b }
            }
            if let t = target {
                fish[i].aggroWait = rng.range(6, 18)
                fish[i].chaseLeft = rng.range(0.6, 1.0) * species.timeScale
                fish[i].chaseTarget = t.position + t.velocity * 0.3
            }
            return nil
        }
        // tiger barbs, staged so it reads from the couch: one event at a time per school, 25 to 45 s apart, only in open
        // water in front of the plants. The aggressor flares (stops, fins up, colour up), makes a run-up of a body
        // length or two, darts in; the victim flinches (a C-start: the flank flashes) and bolts straight, the aggressor
        // chasing it for a second; then both settle.
        if i == 0 { aggroSchoolWait -= dt }
        switch fish[i].aggroStage {
        case 1:     // the flare: holding, facing the victim, fins spread, colour up
            fish[i].aggroT -= dt
            fish[i].motor.erect = 1
            fish[i].motor.flash = max(fish[i].motor.flash, 0.35)
            guard let v = victimPos(i) else { fish[i].aggroStage = 0; return nil }
            if fish[i].aggroT <= 0 { fish[i].aggroStage = 2; fish[i].aggroT = 4 }
            return simd_normalize(v - me.pos + SIMD3(0, 1e-4, 0)) * 0.15
        case 2:     // the run-up and the dart
            fish[i].aggroT -= dt
            guard let v = victimPos(i), fish[i].aggroT > 0 else { fish[i].aggroStage = 0; return nil }
            fish[i].chaseLeft = 0.2; fish[i].chaseTarget = v
            if simd_length(v - (me.pos + me.forward * 0.5 * L)) < 0.6 * L {
                soc.nip(at: v, time: simTime)          // contact: the victim flinches and bolts (FishSociety.nips)
                if ProcessInfo.processInfo.environment["AQ_AGGRO_LOG"] != nil { print(String(format: "aggro: %@ %d nips at t=%.1f (%.0f %.0f %.0f)", species.id, i, simTime, v.x, v.y, v.z)) }
                fish[i].motor.gapeBias = 1; fish[i].gapeLeft = 0.25
                fish[i].aggroStage = 3; fish[i].aggroT = 1.1; fish[i].chaseLeft = 0
            }
            return simd_normalize(v - me.pos + SIMD3(0, 1e-4, 0))
        case 3:     // a short chase after it, then it lets go
            fish[i].aggroT -= dt
            guard let v = victimPos(i), fish[i].aggroT > 0 else { fish[i].aggroStage = 0; return nil }
            fish[i].chaseLeft = 0.2; fish[i].chaseTarget = v
            return simd_normalize(v - me.pos + SIMD3(0, 1e-4, 0))
        default: break
        }
        guard aggroSchoolWait <= 0, fish[i].aggroWait <= 0 else { return nil }
        // in open water in front of the plants, where it can be seen
        guard me.pos.z > -32, abs(me.pos.x) < tank.width / 2 - 15, me.pos.y > 12 else { return nil }
        fish[i].aggroWait = rng.range(10, 35)
        var victim: Int? = nil, bigVictim: SIMD3<Float>? = nil
        if rng.unit() < 0.35 {
            for b in soc.angelfish + soc.gouramis where simd_length(b.position - me.pos) < 40 && b.position.z > -35 { bigVictim = b.position; break }
        }
        if bigVictim == nil {
            var bd: Float = 4 * L, best: Int? = nil
            for j in fish.indices where j != i && !fish[j].visit.isAway && fish[j].motor.pos.z > -34 {
                let d = simd_length(fish[j].motor.pos - me.pos)
                if d > 1.0 * L && d < bd { bd = d; best = j }
            }
            victim = best
        }
        guard victim != nil || bigVictim != nil else { return nil }
        aggroSchoolWait = rng.range(20, 35)
        fish[i].victim = victim ?? -1
        fish[i].bigVictim = bigVictim
        fish[i].aggroStage = 1; fish[i].aggroT = rng.range(0.6, 1.0)
        if ProcessInfo.processInfo.environment["AQ_AGGRO_LOG"] != nil { print(String(format: "aggro: %@ %d flares at t=%.1f (%.0f %.0f %.0f)", species.id, i, simTime, me.pos.x, me.pos.y, me.pos.z)) }
        return nil
    }

    /// Where the victim's tail is now (a group mate, or the trailing fins of the nearest long-finned fish).
    fileprivate func victimPos(_ i: Int) -> SIMD3<Float>? {
        let v = fish[i].victim
        if v >= 0, fish.indices.contains(v), !fish[v].visit.isAway {
            let m = fish[v].motor
            return m.pos - m.forward * (0.35 * m.L)
        }
        guard let soc = society, let last = fish[i].bigVictim else { return nil }
        let bodies = soc.angelfish + soc.gouramis
        guard let b = bodies.min(by: { simd_length($0.position - last) < simd_length($1.position - last) }),
              simd_length(b.position - last) < 30 else { return nil }
        fish[i].bigVictim = b.position
        return b.position - b.forward * b.radius * 0.9 + SIMD3(0, -b.radius * 0.3, 0)
    }
}


// MARK: - Round 4: a solid world (owner: "we have to make sure that these animals can't pass through each other or the
// environment"). The centre was kept out of wood, rock, sleeves and the glass; the nose and the tail were not, so a
// fish facing a stone or the glass put its head in it. Now both ends are checked every step, and big school fish (the
// discus) are kept from swimming into each other. `aquarium-render --solid-check s` counts what is left.

extension AquariumFishSchool {
    fileprivate func bodyResolve(_ p: inout SIMD3<Float>, _ v: inout SIMD3<Float>, forward f: SIMD3<Float>, L: Float, keel fishKeel: Float = 0.3) {
        let half = tank.width / 2
        // the centre itself deep in a stone (spawned or pushed there): out along the field, whatever it takes
        if let ob = obstacle {
            for _ in 0..<4 {
                let d = ob(p)
                guard d < 0.2 * L else { break }
                let e: Float = 0.4
                var g = SIMD3(ob(p + SIMD3(e, 0, 0)) - d, ob(p + SIMD3(0, e, 0)) - d, ob(p + SIMD3(0, 0, e)) - d)
                if simd_length(g) < 1e-5 { g = SIMD3(0, 1, 0) }
                p += simd_normalize(g) * (0.2 * L - d)
            }
        }
        // (a tall disc, the discus, keeps its lower edge off the sand: about half its length below the centre)
        let keel: Float = species.scull != nil ? 0.58 : fishKeel
        if let sh = sandHeight, p.y < sh(p.x, p.z) + keel * L { p.y = sh(p.x, p.z) + keel * L; v.y = max(v.y, 0) }
        for s in [Float(0.47), -0.47] {
            let q = p + f * (s * L)
            // the glass: front, back and the side panes
            if q.z > -0.4 { p.z -= q.z + 0.4; v.z = min(v.z, 0) }
            if q.z < -tank.depth + 0.4 { p.z += -tank.depth + 0.4 - q.z; v.z = max(v.z, 0) }
            if q.x > half - 0.4 { p.x -= q.x - (half - 0.4); v.x = min(v.x, 0) }
            if q.x < -half + 0.4 { p.x += -half + 0.4 - q.x; v.x = max(v.x, 0) }
            // wood and rock: step the end out along the field's gradient
            if let ob = obstacle {
                let d = ob(q)
                if d < 0.15 {
                    let e: Float = 0.4
                    var g = SIMD3(ob(q + SIMD3(e, 0, 0)) - d, ob(q + SIMD3(0, e, 0)) - d, ob(q + SIMD3(0, 0, e)) - d)
                    if simd_length(g) > 1e-5 {
                        g = simd_normalize(g)
                        p += g * (0.15 - d)
                        let vn = simd_dot(v, g)
                        if vn < 0 { v -= g * vn }
                    }
                }
            }
            if let sh = sandHeight, q.y < sh(q.x, q.z) + 0.2 { p.y += sh(q.x, q.z) + 0.2 - q.y; v.y = max(v.y, 0) }
        }
    }

    /// Big school fish (the discus) never overlap: a tall disc swimming into another read as one fish passing through.
    /// Look development (silverdollar round 2): `AQ_MOTION_FAST=<species id>` logs that species every 6 steps (0.05 s)
    /// instead of every 60, so a clip's frames can be cropped round one fish at 0.1 s.
    static let motionFastID = ProcessInfo.processInfo.environment["AQ_MOTION_FAST"]
    static func motionLogEvery(_ id: String) -> Int { id == motionFastID ? 6 : 60 }

    fileprivate func separateBig() {
        guard fish.count > 1 else { return }
        for a in fish.indices where !fish[a].visit.isAway {
            for b in fish.indices where b > a && !fish[b].visit.isAway {
                let d = fish[a].motor.pos - fish[b].motor.pos
                let l = simd_length(d)
                let need = species.hardSpacingBL * (fish[a].motor.L + fish[b].motor.L) * 0.5
                guard l < need else { continue }
                let n = l > 1e-3 ? d / l : SIMD3<Float>(1, 0, 0)
                let push = (need - l) * 0.5
                fish[a].motor.pos += n * push
                fish[b].motor.pos -= n * push
            }
        }
    }
}


// MARK: - Round 4: a fish carries the peeled sticker away (AquariumScene.looseSticker, written by the sleeve code)
//
// The boldest small fish near a loose sticker goes for it, bites its edge (`grip`), sets `claimedBy` and from then on
// writes `carriedTo` (its mouth) every frame; it swims off with it trailing like a flag, one or two of its school chase
// it a few seconds and tug at it, and it leaves through a door at the back (the sleeve code removes the sticker when
// `carriedTo` is within 4 cm of the back glass).

extension AquariumFishSchool {
    fileprivate var stickerID: Int { species.id.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 1000 } * 1000 }   // (deterministic)

    @inline(never)
    fileprivate func stickerSteer(_ i: Int, _ me: FishMotor, dt: Float) -> SIMD3<Float>? {
        guard let scene, let soc = society else { return nil }
        guard let st = scene.looseSticker else {
            if stickerCarrier != nil { stickerCarrier = nil; stickerHeld = false; stickerChasers = []; if soc.stickerClaim == species.id { soc.stickerClaim = nil } }
            return nil
        }
        // a carrier is chosen once (the boldest calm small fish within reach), by the first school to see it
        if stickerCarrier == nil, i == 0, st.claimedBy == nil, soc.stickerClaim == nil, species.lengthCM < 9, alarm < 0.2 {
            var best: Int?, bt: Float = 1e9
            for j in fish.indices where fish[j].visit.state == .present && fish[j].fear < 0.2 {
                let d = simd_length(fish[j].motor.pos - st.position)
                if d < 70 && fish[j].fearTau < bt { bt = fish[j].fearTau; best = j }
            }
            if let b = best {
                if ProcessInfo.processInfo.environment["AQ_STICKER_LOG"] != nil { print(String(format: "sticker: a %@ goes for it at t=%.1f", species.id, simTime)) }
                stickerCarrier = b; stickerHeld = false; stickerT = 0
                soc.stickerClaim = species.id
                stickerChasers = fish.indices.filter { $0 != b && fish[$0].visit.state == .present }
                    .sorted { simd_length(fish[$0].motor.pos - fish[b].motor.pos) < simd_length(fish[$1].motor.pos - fish[b].motor.pos) }
                    .prefix(1 + Int(rng.unit() * 2)).map { $0 }
            }
        }
        guard let c = stickerCarrier else { return nil }
        if i == c {
            stickerT += dt
            if !stickerHeld {
                // to the edge it will bite
                let nose = me.pos + me.forward * (0.5 * me.L)
                let to = st.grip - nose
                fish[i].fear = 0
                // (the edge may lie on the board or the gravel, which the fish's body is kept off: a bite at a short reach)
                if simd_length(to) < 1.1 * me.L + 2 && (st.claimedBy == nil || st.claimedBy == stickerID + i) {
                    stickerHeld = true; stickerT = 0
                    scene.looseSticker?.claimedBy = stickerID + i
                    if ProcessInfo.processInfo.environment["AQ_STICKER_LOG"] != nil { print(String(format: "sticker: a %@ took it at t=%.1f (%.0f %.0f %.0f)", species.id, simTime, me.pos.x, me.pos.y, me.pos.z)) }
                    // off to the back with it
                    let side: Float = me.pos.x > 0 ? 1 : -1
                    let door = SIMD3<Float>(side * rng.range(20, 55), max(me.pos.y, 25), -tank.depth + 2.5)
                    fish[i].visit.leave(door: door)
                } else if stickerT > 25 || st.claimedBy != nil {
                    if ProcessInfo.processInfo.environment["AQ_STICKER_LOG"] != nil { print(String(format: "sticker: gave up at %.1f cm (t=%.1f)", simd_length(to), simTime)) }
                    stickerCarrier = nil; soc.stickerClaim = nil     // someone else has it, or it gave up
                    return nil
                }
                return simd_normalize(to + SIMD3(0, 1e-4, 0))
            }
            return nil   // carrying: its visit steers it out through the door
        }
        if stickerHeld, stickerT < 7, stickerChasers.contains(i) {
            // chasing the carrier and tugging at the sticker trailing behind it
            let cm = fish[c].motor
            let tail = cm.pos - cm.forward * (0.9 * cm.L)
            return simd_normalize(tail - me.pos + SIMD3(0, 1e-4, 0))
        }
        return nil
    }

    fileprivate func stickerPublish() {
        guard let c = stickerCarrier, stickerHeld, let scene, scene.looseSticker != nil else { return }
        let m = fish[c].motor
        if fish[c].visit.isAway {
            scene.looseSticker?.carriedTo = nil
            stickerCarrier = nil; stickerHeld = false
            if society?.stickerClaim == species.id { society?.stickerClaim = nil }
            return
        }
        scene.looseSticker?.carriedTo = m.pos + m.forward * (0.5 * m.L)
        if ProcessInfo.processInfo.environment["AQ_STICKER_LOG"] != nil, stepIndex % 240 < 4 {
            print(String(format: "sticker: carried at (%.0f %.0f %.0f) %@ murk %.2f, sticker at (%.0f %.0f %.0f)", m.pos.x, m.pos.y, m.pos.z,
                         String(describing: fish[c].visit.state), fish[c].visit.murk, scene.looseSticker!.position.x, scene.looseSticker!.position.y, scene.looseSticker!.position.z))
        }
        // the carrier swims with purpose
        fish[c].intent.speed = max(fish[c].intent.speed, species.cruiseBL * 1.8 * m.L)
    }
}


// MARK: - Round 4: play (the bubbler's column, the treasure chest)
//
// Now and then a small fish swims into the bubble column (`equipment.bubbleColumn`), lets the upwelling lift it, peels
// off near the top and sometimes comes round for another go. When the chest opens (`scene.treasureChest`), the bold
// ones come to look from a few body lengths; the burst of bubbles scatters whoever is close.

extension AquariumFishSchool {
    fileprivate func stickerSteerFree(_ i: Int) -> Bool { stickerCarrier != i }

    @inline(never)
    fileprivate func play(_ i: Int, _ me: FishMotor, dt: Float) -> SIMD3<Float>? {
        guard let scene, alarm < 0.2, fish[i].fear < 0.2, !fish[i].visit.isVisiting, fish[i].aggroStage == 0, fish[i].feedSpeed <= 0 else {
            fish[i].ride = 0; return nil
        }
        let L = me.L
        // the chest: the burst scatters the close ones; an open lid draws the bold ones to look
        if let chest = scene.treasureChest {
            let c = chest.perch.point
            if let b = chest.lastBurst, b > burstSeen, simTime - b < 0.5, simTime >= b {
                if i == fish.count - 1 { burstSeen = b }
                let off = me.pos - c
                if simd_length(off) < 30, fish[i].pendingStartle == nil {
                    fish[i].pendingStartle = (simTime + Double(rng.range(0.02, 0.12)), atan2(-off.z, off.x), 0.8)
                    fish[i].fear = max(fish[i].fear, 0.4)
                    fish[i].ride = 0
                    return nil
                }
            }
            if chest.lidAngle > 25 && fish[i].fearTau < 9 && simd_length(me.pos - c) < 60 {
                let look = c + SIMD3(0, 5, 9)
                let to = look - me.pos
                if simd_length(to) > 2.5 * L { return simd_normalize(to + SIMD3(0, 1e-4, 0)) }
                return simd_normalize(c - me.pos + SIMD3(0, 1e-4, 0)) * 0.1   // hangs there, facing it
            }
        }
        // the bubble column
        guard L < 7.5, let col = scene.equipment?.bubbleColumn, col.radius > 0, col.speed > 2 else { fish[i].ride = 0; return nil }
        let axis = SIMD2(col.base.x, col.base.z)
        let h = SIMD2(me.pos.x, me.pos.z)
        let dAxis = simd_length(h - axis)
        switch fish[i].ride {
        case 0:
            if i == 0 { rideWait -= dt }
            guard rideWait <= 0, dAxis < 50, fish[i].dartLeft <= 0 else { return nil }
            rideWait = rng.range(12, 30)
            fish[i].ride = 1; fish[i].rideT = 0
            return nil
        case 1:     // into the column, low down
            fish[i].rideT += dt
            let target = SIMD3(col.base.x, max(col.base.y + 6, me.pos.y - 2), col.base.z)
            if dAxis < col.radius(atHeight: me.pos.y) + 0.5 { fish[i].ride = 2; fish[i].rideT = 0 }
            if fish[i].rideT > 12 { fish[i].ride = 0 }
            return simd_normalize(target - me.pos + SIMD3(0, 1e-4, 0))
        case 2:     // lifted: it lets the bubbles carry it, holding itself in the plume
            fish[i].rideT += dt
            if me.pos.y > col.top - 7 || fish[i].rideT > 10 { fish[i].ride = 3; fish[i].rideT = 0 }
            let back = SIMD3(col.base.x - me.pos.x, 0, col.base.z - me.pos.z)
            return SIMD3(0, 1.4, 0) + back * 0.15
        case 3:     // peels off sideways and down, and now and then comes round again
            fish[i].rideT += dt
            if fish[i].rideT > 1.6 {
                fish[i].ride = rng.unit() < 0.4 ? 1 : 0
                fish[i].rideT = 0
                return nil
            }
            var out = SIMD3(me.pos.x - col.base.x, 0, me.pos.z - col.base.z)
            if simd_length(out) < 1e-3 { out = SIMD3(1, 0, 0) }
            return simd_normalize(out) + SIMD3(0, -0.5, 0)
        default: fish[i].ride = 0; return nil
        }
    }
}
