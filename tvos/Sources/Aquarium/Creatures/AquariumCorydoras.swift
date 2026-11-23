import Foundation
import SceneKit
import simd

// Corydoras, a gang of five panda corys (Corydoras panda, about 5.5 cm in life, 10 cm at 1.8x). Each fish is one
// procedural skinned mesh (a deep armoured body with a flat belly and a sloping snout, two rows of plates, the
// panda's black eye mask, black dorsal fin and tail-spot, translucent fins, barbels), bent by a four-bone spine.
//
// Behaviour (fixed 30 Hz steps from t = 0, seeded): they shuffle along the sand in a loose gang, noses down,
// in short hops with tail beats, then stop to work the sand with their barbels (little puffs of grains); now
// and then the gang settles in a row and rests on its fins; every minute or two one dashes straight up to the
// surface for a gulp of air and darts back (sometimes setting off a second); a startle scatters them low and
// fast along the sand, and they are the first back.

public final class AquariumCorydoras: AquariumAnimals {
    public let node = SCNNode()
    weak var scene: AquariumScene?
    let L: Float
    let kk: Float
    var silt: CrayfishSilt?
    /// The reef's keep-out discs, read once (the reef does not move).
    lazy var keepOut: [(centre: SIMD3<Float>, radius: Float)] = scene?.plantBed?.reef?.keepOut ?? []

    struct Cory {
        let node: SCNNode
        let bones: [SCNNode]
        var pos = SIMD3<Float>.zero
        var vel = SIMD3<Float>.zero
        var yaw: Float = 0
        var pitch: Float = 0
        var roll: Float = 0
        var mode = Mode.forage
        var t: Float = 0            // time left in the current act
        var hop: Float = 0          // > 0 while hopping
        var target = SIMD3<Float>.zero
        var phase: Float = 0
        var beat: Float = 0         // tail beat amplitude
        var bend: Float = 0
        var pec: Float = 0
        var dig: Float = 0
        var nextAir: Float = 60
        var fear: Float = 0
        var offset = SIMD3<Float>.zero
        var puff: Float = 0
        /// Round 5: after a knock, when the fright clock lets it leave cover, and the cover it dashes to.
        var knockRelease: Double?
        var hideTo = SIMD3<Float>.zero
        /// Overnight motion pass: the air dash is swum (heading, thrust along the body, slip dies out), not lifted.
        /// Where it breaks the surface, where it lands, its yaw and pitch rates, how hard it is working.
        var airTo = SIMD3<Float>.zero
        var landAt = SIMD3<Float>.zero
        var yawRate: Float = 0
        var pitchRate: Float = 0
        var airEffort: Float = 0
        var airY: Float = 1e4
        var airClear: Float = 0
        var airStuck: Float = 0
        var descYaw: Float = 0      // fish fix: the heading of the dive back down (across the view)
    }
    enum Mode { case forage, rest, airUp, airGulp, airDown, flee, hide }
    var fish: [Cory] = []
    /// Albumfish: each cory's memory of the album (FishAlbumFear).
    private var albumFear: [FishAlbumFearState] = []
    private let albumTemper = FishTemperament.named("corydoras")
    var rng: AquariumRandom
    let seed: UInt64
    var simTime: Double = 0
    var patch = SIMD3<Float>(0, 0, -20)
    var patchT: Float = 0
    var restT: Float = 0
    var lastDisturb: Double = -1
    let spinePivots: [SIMD3<Float>] = [SIMD3(0.8, 0, 0), SIMD3(-0.6, 0, 0), SIMD3(-1.9, 0, 0), SIMD3(-2.85, 0, 0)]
    let pecPivot = SIMD3<Float>(2.6, -0.9, 0.9)
    let dorsalPivot = SIMD3<Float>(1.2, 2.0, 0)
    public var count: Int { fish.count }
    public var positions: [SIMD3<Float>] { fish.map(\.pos) }
    public var centroid: SIMD3<Float> { fish.reduce(SIMD3<Float>.zero) { $0 + $1.pos } / Float(max(1, fish.count)) }
    public private(set) var triangleCount = 0
    public var log = ProcessInfo.processInfo.environment["AQ_CORY_LOG"] != nil
    var asset: CreatureAsset?
    var meshMat: SCNMaterial?

    public init(scene: AquariumScene, scale: Float, count: Int = 5, seed: UInt64) {
        self.scene = scene
        self.seed = seed
        L = 5.5 * scale
        kk = L / 10
        rng = scene.random.fork("cory.\(seed)")
        node.name = "corydoras"
        let mats = AquariumCorydoras.materials(scene: scene)
        let asset = ProcessInfo.processInfo.environment["AQ_CORY_PROCEDURAL"] != nil ? nil : CreatureAsset.load("cory")
        if let a = asset {
            let m = mats.0.copy() as! SCNMaterial
            m.diffuse.contents = a.albedo
            m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
            m.metalness.contents = NSNumber(value: 0.05)
            m.roughness.contents = NSNumber(value: 0.38)
            // (critters2 round 2: under Bright Water's bright light the 0.6 clear coat washed them out pale; less film,
            // a slightly deeper albedo)
            m.clearCoat.contents = NSNumber(value: 0.25)
            m.diffuse.intensity = 0.82
            meshMat = m
        }
        self.asset = asset
        for i in 0..<count {
            let b = AquariumCorydoras.buildFish(seed: UInt32(i) &+ 41, bodyMat: meshMat ?? mats.0, finMat: mats.1, asset: asset)
            b.node.simdScale = SIMD3(repeating: kk)
            node.addChildNode(b.node)
            fish.append(Cory(node: b.node, bones: b.bones))
            triangleCount += b.tris
        }
        reset()
    }

    func sand(_ x: Float, _ z: Float) -> Float { scene?.sandHeight(x: x, z: z) ?? 2 }

    func reset() {
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("cory.\(seed)")
        simTime = 0
        patch = SIMD3(rng.range(-25, 25), 0, rng.range(-26, -14))
        patch = openSpot(near: patch)
        patchT = rng.range(20, 40)
        restT = rng.range(70, 140)
        for i in fish.indices {
            var f = fish[i]
            f.offset = SIMD3(rng.range(-16, 16), 0, rng.range(-8, 8))
            f.pos = patch + f.offset
            f.pos.y = sand(f.pos.x, f.pos.z) + 1.2 * kk
            f.yaw = rng.range(-3, 3)
            f.mode = .forage; f.t = rng.range(0.2, 2); f.hop = 0
            f.nextAir = rng.range(12, 70) + Float(i) * 9   // round 4: the air dash is seen more often (lower waterline)
            f.target = f.pos; f.fear = 0
            // look development: AQ_CORY_AIR="20,34" sends fish 0, 1, ... up for air at those scene times
            if let e = ProcessInfo.processInfo.environment["AQ_CORY_AIR"] {
                let ts = e.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
                if i < ts.count { f.nextAir = ts[i] } else { f.nextAir += 60 }
            }
            fish[i] = f
        }
    }

    /// An open patch of sand near p (room from the hardscape, not under a sleeve).
    func openSpot(near p: SIMD3<Float>) -> SIMD3<Float> {
        var best = p, bestRoom: Float = -1
        var r = rng
        for k in 0..<16 {
            var q = k == 0 ? p : p + SIMD3(r.range(-18, 18), 0, r.range(-10, 10))
            q.x = min(56, max(-56, q.x)); q.z = min(-8, max(-42, q.z))
            q.y = sand(q.x, q.z)
            var room = scene?.hardscape?.distance(to: q + SIMD3(0, 2, 0)) ?? 50
            for o in scene?.sleeveObstacles ?? [] { room = min(room, o.distance(to: q + SIMD3(0, 2, 0))) }   // (not under an album)
            if room > 10 { rng = r; return q }
            if room > bestRoom { bestRoom = room; best = q }
        }
        rng = r
        return best
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            simTime += 1.0 / 30
            step(context, h: 1.0 / 30)
            n += 1
        }
        for i in fish.indices { pose(i) }
        // the leaves part round them; the crayfish and the fish see nothing of them (small)
        if let sc = scene { for f in fish { sc.plantPushers.append(AquariumPlantPusher(position: f.pos, radius: 0.45 * L, velocity: f.vel)) } }
    }

    func step(_ ctx: AquariumContext, h: Float) {
        let now = simTime
        // startles: scatter low and fast
        for d in ctx.disturbances where d.time > lastDisturb && d.time <= now {
            lastDisturb = d.time
            for i in fish.indices {
                if d.glassTap != nil, let sc = scene {
                    // round 5: dash low to a hidden spot, hold until the fright clock lets go (even from an air dash)
                    let id = Int(truncatingIfNeeded: seed) &* 16 &+ i
                    fish[i].knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (now + 7)
                    if let sp = sc.hideSpot(from: fish[i].pos, aboveSand: 0...5, reach: 110, claim: id) { fish[i].hideTo = sp.position }
                    else { fish[i].hideTo = SIMD3(fish[i].pos.x > 0 ? -60 : 60, 0, -46) }   // nothing in reach: the far back corner
                    fish[i].mode = .flee; fish[i].t = 1; fish[i].fear = 1
                    fish[i].vel = SIMD3(fish[i].vel.x, 0, fish[i].vel.z)
                    continue
                }
                if d.strength >= 0.5 && FishAlbumFear.enabled { continue }   // albumfish: the album's events come through FishAlbumFear below
                let d = d.felt(at: fish[i].pos)   // tap the glass (AquariumTapGlass.swift)
                let dist = simd_length(fish[i].pos - d.position)
                let fear = d.strength * max(0, 1 - dist / 80)
                if fear > 0.12 && fish[i].mode != .airUp && fish[i].mode != .airGulp && fish[i].mode != .airDown {   // (on its way down it just keeps going)
                    var away = fish[i].pos - d.position; away.y = 0
                    away = simd_length(away) > 1e-3 ? simd_normalize(away) : SIMD3(1, 0, 0)
                    away = simd_normalize(away + SIMD3(rng.range(-0.5, 0.5), 0, rng.range(-0.4, 0.4)))
                    fish[i].vel = away * (26 + 14 * fear) * kk.squareRoot()
                    fish[i].mode = .flee; fish[i].t = rng.range(0.7, 1.2)
                    fish[i].fear = fear
                }
            }
        }
        // round 4: an album coming down on them (the sleeve publishes it while it falls): dart out from under it,
        // sideways, before it lands; and the net's hoop sweeping close does the same
        var threats: [(SIMD3<Float>, Float)] = []
        for o in scene?.movingObstacles ?? [] where o.falling && !o.animal { threats.append((o.center, 0)) }
        for i in fish.indices where fish[i].mode != .flee && fish[i].mode != .airUp && fish[i].mode != .airGulp {
            var hit: SIMD3<Float>? = nil
            for o in scene?.movingObstacles ?? [] where o.falling && !o.animal {
                if o.distance(to: fish[i].pos, ahead: 0.6) < 0.5 * L + 2 || o.distance(to: fish[i].pos) < 0.5 * L + 2 { hit = o.center; break }
            }
            if hit == nil, let n = scene?.net, n.phase == .reaching || n.phase == .scooping,
               simd_length(n.hoopCenter - fish[i].pos) < max(n.hoopHalf.x, n.hoopHalf.y) + 6 { hit = n.hoopCenter }
            if let c = hit {
                var away = fish[i].pos - c; away.y = 0
                away = simd_length(away) > 1e-3 ? simd_normalize(away) : SIMD3(1, 0, 0)
                if fish[i].mode == .airDown {
                    // fish fix: diving, it keeps swimming its slanted dive and just bends it away (a flee here was a
                    // straight servo drop, nose down)
                    fish[i].landAt = openSpot(near: fish[i].pos + away * 25)
                    continue
                }
                fish[i].vel = away * 34 * kk.squareRoot()
                fish[i].mode = .flee; fish[i].t = rng.range(0.6, 1.0); fish[i].fear = 0.8
            }
        }
        _ = threats
        // albumfish (FishAlbumFear): a cory does not bolt across the tank from a splash: the near ones skitter a body length
        // or three along the sand and settle; a board coming down on one sends it out sideways ahead of time
        while albumFear.count < fish.count { albumFear.append(FishAlbumFearState(label: "albumfear.cory\(albumFear.count)")) }
        if FishAlbumFear.needs(scene, albumFear[0]) || albumFear.contains(where: { !$0.calm }) {
            for i in fish.indices {
                FishAlbumFear.read(scene, &albumFear[i], pos: fish[i].pos, L: L, speed: simd_length(fish[i].vel), albumTemper, kind: "corydoras")
                guard FishAlbumFear.enabled, fish[i].mode != .airUp && fish[i].mode != .airGulp && fish[i].mode != .airDown else { albumFear[i].startle = nil; continue }
                let st = albumFear[i]
                // round 3: the gang's patch moves off the next album's way down and landing spot, long before it comes
                if st.avoid > 0.15 && fish[i].mode != .flee {
                    patch = openSpot(near: fish[i].pos + st.avoidDir * 35); patchT = max(patchT, 20)
                    // (r4: a resting cory gets up and goes too)
                    if fish[i].mode == .rest { fish[i].mode = .forage; fish[i].target = openSpot(near: fish[i].pos + st.avoidDir * 25); fish[i].t = rng.range(2, 4) }
                }
                if st.berth > 0.25 && fish[i].mode != .flee {
                    var a = st.berthDir; a.y = 0
                    if simd_length(a) > 1e-3 { fish[i].vel = simd_normalize(a) * (16 + 22 * st.berth) * kk.squareRoot(); fish[i].mode = .flee; fish[i].t = 0.5; fish[i].fear = 0.8 }
                } else if let sk = st.startle, sk.strength > 0 {
                    var a = st.fleeDir; a.y = 0
                    a = simd_length(a) > 1e-3 ? simd_normalize(a + SIMD3(rng.range(-0.4, 0.4), 0, rng.range(-0.3, 0.3))) : SIMD3(1, 0, 0)
                    fish[i].vel = a * (10 + 14 * sk.strength) * kk.squareRoot()
                    fish[i].mode = .flee; fish[i].t = rng.range(0.35, 0.6); fish[i].fear = sk.strength
                }
                albumFear[i].startle = nil
            }
        }
        // the gang's patch drifts over the sand
        patchT -= h
        if patchT <= 0 {
            patch = openSpot(near: patch + SIMD3(rng.range(-30, 30), 0, rng.range(-10, 10)))
            patchT = rng.range(25, 45)
            if log { print(String(format: "cory t=%.1f patch -> (%.1f %.1f)", now, patch.x, patch.z)) }
        }
        restT -= h
        if restT <= 0 && fish.allSatisfy({ $0.mode == .forage }) {
            // settle in a row for a while
            let line = openSpot(near: patch)
            let dir = SIMD3<Float>(1, 0, rng.range(-0.3, 0.3))
            let yaw = rng.range(-0.5, 0.5) + (rng.unit() < 0.5 ? 0 : .pi)
            for i in fish.indices {
                fish[i].mode = .rest
                fish[i].target = line + dir * (Float(i) - 2) * 0.75 * L + SIMD3(rng.range(-1, 1), 0, rng.range(-1.5, 1.5))
                fish[i].t = rng.range(16, 28)
                fish[i].offset.y = yaw + rng.range(-0.3, 0.3)
            }
            restT = rng.range(110, 200)
            if log { print(String(format: "cory t=%.1f rest in a row", now)) }
        }
        var startAir: Int?
        for i in fish.indices {
            var f = fish[i]
            f.t -= h
            f.nextAir -= h
            var want = SIMD3<Float>.zero         // horizontal velocity wanted
            var wantY: Float? = nil               // height above sand wanted (nil: free, air dash)
            var pitchT: Float = 0
            switch f.mode {
            case .forage:
                if f.nextAir <= 0 && f.fear < 0.05 {
                    f.mode = .airUp; startAir = i; f.nextAir = rng.range(45, 110)
                    // a slanted climb (a real cory shoots up at 60 to 75 degrees, drifting forward), not an elevator
                    let wl = scene?.tank.waterline ?? 77
                    let rise = wl - 0.3 * L - f.pos.y
                    let run = rise * rng.range(0.5, 0.75)   // (fish fix: 53 to 63 degrees, a slant, not a lift)
                    let ang = acrossYaw(f.yaw + rng.range(-0.7, 0.7), at: f.pos, need: run + rise * 1.4)
                    var to = f.pos + SIMD3(cos(ang), 0, -sin(ang)) * run
                    to.x = min(60, max(-60, to.x)); to.z = min(-6, max(-44, to.z))
                    f.airTo = SIMD3(to.x, wl - 0.3 * L, to.z)
                    f.yawRate = 0; f.pitchRate = 0; f.t = 0
                    break
                }
                // round 4 (fishlife, feeding time): a bit on the sand nearby is the next hop; one at the mouth is eaten
                if let food = AquariumFood.current, let b = food.nearest(to: f.pos, within: 45 * kk, where: { $0.state == .bottom }) {
                    let mouth = f.pos + forward(f.yaw) * 0.45 * L
                    if simd_length(SIMD2(b.pos.x - mouth.x, b.pos.z - mouth.z)) < 0.45 * L { food.eat(b.id); f.t = rng.range(0.6, 1.4) }
                    else if f.hop <= 0 && f.t > 0.4 { f.t = 0.4 }
                    if f.hop <= 0 && f.t <= 0 {
                        f.target = SIMD3(b.pos.x, f.pos.y, b.pos.z) - forward(f.yaw) * 0.4 * L
                        f.hop = 1.6; f.dig = 0; f.t = 0.5
                    }
                }
                if f.hop > 0 {
                    f.hop -= h
                    var to = f.target - f.pos; to.y = 0
                    let d = simd_length(to)
                    want = d > 0.5 ? to / d * min(9 * kk.squareRoot(), d * 3) : .zero
                    pitchT = -0.18
                    if d < 0.6 || f.hop <= 0 { f.hop = 0; f.t = rng.range(0.8, 2.6) }
                } else {
                    // nose in the sand, barbels working
                    pitchT = -0.38 - 0.08 * sin(Float(now) * 9 + Float(i))
                    f.dig = 1
                    f.puff -= h
                    if f.puff <= 0 {
                        f.puff = rng.range(0.35, 0.9)
                        let mouth = f.pos + forward(f.yaw) * 0.45 * L
                        silt?.puff(at: SIMD3(mouth.x, sand(mouth.x, mouth.z) + 0.15, mouth.z), push: forward(f.yaw) * 4 + SIMD3(0, 4, 0), strength: 0.25, time: now, count: 12)
                    }
                    if f.t <= 0 {
                        // the next hop: toward its place in the gang, a little wander
                        let goal = patch + f.offset * (0.7 + 0.3 * sin(Float(now) * 0.05 + Float(i)))
                        var dir = goal - f.pos; dir.y = 0
                        let dist = simd_length(dir)
                        dir = dist > 1e-3 ? dir / dist : forward(f.yaw)
                        let ang = rng.range(-0.9, 0.9)
                        dir = simd_normalize(SIMD3(dir.x * cos(ang) - dir.z * sin(ang), 0, dir.x * sin(ang) + dir.z * cos(ang)))
                        f.target = f.pos + dir * min(max(2.5, dist * 0.5), rng.range(3, 8)) * kk
                        // critters2: never a hop into the crayfish (its boxes, legs included): the other way instead
                        if animalD(f.target) < 0.5 * L || animalD((f.pos + f.target) / 2) < 0.4 * L {
                            f.target = f.pos - dir * rng.range(3, 6) * kk
                        }
                        f.hop = 1.6
                        f.dig = 0
                    }
                }
                wantY = 1.2 * kk
            case .rest:
                var to = f.target - f.pos; to.y = 0
                let d = simd_length(to)
                if d > 0.8 { want = to / d * min(6 * kk.squareRoot(), d * 2.5); pitchT = -0.12 }
                else {
                    // resting on its fins, facing the line's way
                    let dy = angleDiff(f.offset.y, f.yaw)
                    f.yaw += max(-1, min(1, dy * 2)) * h
                    pitchT = 0.05
                }
                wantY = 1.05 * kk
                if f.t <= 0 { f.mode = .forage; f.t = rng.range(0.5, 2) }
            case .airUp:
                // overnight motion pass: swum. The nose comes up first, the tail drives it along its own axis up a slant
                // to the surface, slowing as it gets there
                let wl = scene?.tank.waterline ?? 77
                let to = f.airTo - f.pos
                let dist = simd_length(to)
                let sp = min(40 * kk.squareRoot(), 7 + dist * 2.6)
                airSwim(&f, toward: to, speed: sp, pitchLimit: 1.1, h: h)
                pitchT = f.pitch
                let nose = f.pos.y + sin(f.pitch) * 0.45 * L
                if nose > wl - 0.12 * L || f.t < -6 { f.mode = .airGulp; f.t = rng.range(0.28, 0.45) }
            case .airGulp:
                // the gulp at the surface: it hangs nose up for a moment, the push dying away
                f.vel *= exp(-h * 7)
                f.pitchRate *= exp(-h * 6)
                f.pitch += f.pitchRate * h
                f.pitch += (1.3 - f.pitch) * min(1, h * 3)
                f.airEffort += (0.15 - f.airEffort) * min(1, h * 6)
                pitchT = f.pitch
                if f.t <= 0 {
                    f.mode = .airDown
                    // it lands ahead of where it turns over (a curve down, not a U-turn or a corkscrew round a point),
                    // leaning toward the gang
                    // fish fix: a real cory comes down in a fast slanted dart (body at most about 40 degrees), so the
                    // spot is well ahead (1.3 to 1.7 times the drop), on a heading across the view: from the couch a dive
                    // along z read as a straight drop
                    let drop = f.pos.y - sand(f.pos.x, f.pos.z)
                    let run = drop * rng.range(1.3, 1.7)
                    let y0 = acrossYaw(f.yaw + rng.range(-0.35, 0.35), at: f.pos, need: run)
                    // the first heading whose slanted path down is clear of albums, stone and wood (it ran into the
                    // standing album and was pushed back up)
                    var pick = y0, best: Float = -1e9
                    for dy in [Float(0), .pi, 0.45, -0.45, .pi + 0.45, .pi - 0.45] {
                        let yw = y0 + dy
                        let fw = forward(yw)
                        var lo: Float = 1e9
                        for k in 1...8 {
                            let s = Float(k) / 8
                            var q = f.pos + fw * run * s
                            q.y = f.pos.y - drop * (1 - (1 - s) * (1 - s)) + 1   // (steep first, flattening)
                            lo = min(lo, solidD(q))
                        }
                        let x1 = f.pos.x + fw.x * run, z1 = f.pos.z + fw.z * run
                        if abs(x1) > 58 || z1 > -6 || z1 < -46 { lo -= 6 }
                        if lo > 0.8 * L { pick = yw; best = lo; break }
                        if lo > best { best = lo; pick = yw }
                    }
                    f.descYaw = pick
                    var ahead = f.pos + forward(f.descYaw) * run
                    ahead.x = min(56, max(-56, ahead.x)); ahead.z = min(-8, max(-42, ahead.z))
                    f.landAt = openSpot(near: SIMD3(ahead.x, 0, ahead.z) * 0.85 + (patch + f.offset) * 0.15)
                    f.t = 0; f.airY = 1e4; f.airStuck = 0
                    // round 4: the gulp dimples the surface (the water worker turns splashes into rings)
                    let nose = f.pos + forward(f.yaw) * cos(f.pitch) * 0.45 * L
                    scene?.splashes.append(AquariumSplash(x: nose.x, z: nose.z, strength: 0.05, entering: false))
                }
            case .airDown:
                // it tips over and swims back down head first in a curve, steeper at first, then flattens out over the
                // sand and glides in to land (no straight drop)
                let floorY = sand(f.pos.x, f.pos.z) + 1.2 * kk
                let above = f.pos.y - floorY
                var to = f.landAt - f.pos; to.y = 0
                let horiz = simd_length(to)
                // (close over the spot it no longer chases it round: it keeps its heading and lands where it comes down)
                var dir = horiz > max(0.8 * L, 0.35 * above) ? to / horiz : forward(f.yaw)
                // stuck (on an album, against wood): a new spot, out from under whatever holds it
                // no progress down (held up by an album, wood, the glass): a new spot; near the bottom, it just settles
                // (fish fix: sliding slowly down the face of the wood with no way on counts as held up too)
                let wayOn = simd_length(SIMD2(f.vel.x, f.vel.z)) > 6 * kk.squareRoot() || above < 1.0 * L || f.t > -1.2
                if (f.pos.y < f.airY - 1 && wayOn) || f.airClear > 0 { f.airY = f.pos.y; f.airStuck = 0 } else { f.airStuck += h * (wayOn ? 1 : 2) }
                if f.airStuck > 1.0 && above < 1.0 * L { f.mode = .forage; f.t = rng.range(1, 2); f.hop = 0; f.vel.y = 0; f.airStuck = 0 }
                else if f.airStuck > 1.0 {
                    f.airY = f.pos.y
                    f.landAt = openSpot(near: f.pos + forward(f.yaw + rng.range(-1.5, 1.5)) * 20); f.airStuck = 0
                    f.airClear = 1.4          // (swims level off whatever it is sitting on before it dives again)
                    dir = SIMD3(f.landAt.x - f.pos.x, 0, f.landAt.z - f.pos.z)
                    dir = simd_length(dir) > 1e-3 ? simd_normalize(dir) : forward(f.yaw)
                }
                // fish fix: the path bends away from the glass ahead (a curve, never a drop at the pane)
                let la = f.pos + dir * 14
                var push = SIMD3<Float>.zero
                if la.x > 58 { push.x -= (la.x - 58) / 10 }
                if la.x < -58 { push.x += (-58 - la.x) / 10 }
                if la.z > -7 { push.z -= (la.z + 7) / 10 }
                if la.z < -44 { push.z += (-44 - la.z) / 10 }
                if simd_length(push) > 1e-3 { dir = simd_normalize(dir + push * 1.5) }
                // and round an album, stone or wood ahead (sideways, keeping its slant)
                let ahead3 = f.pos + (dir * 0.77 + SIMD3(0, -0.63, 0)) * 10
                let dA = solidD(ahead3)
                if dA < 0.9 * L {
                    let e: Float = 0.6
                    var g = SIMD3<Float>(solidD(ahead3 + SIMD3(e, 0, 0)) - solidD(ahead3 - SIMD3(e, 0, 0)), 0,
                                         solidD(ahead3 + SIMD3(0, 0, e)) - solidD(ahead3 - SIMD3(0, 0, e)))
                    if simd_length(g) > 1e-4 {
                        g = simd_normalize(g)
                        dir = simd_normalize(dir + g * (1.5 * (0.9 * L - dA) / (0.9 * L) + 0.3))
                        if f.airClear <= 0 { f.landAt = f.pos + dir * max(8, horiz) }
                    }
                }
                let flare = 1 - min(1, max(0, (above - 0.25 * L) / (1.1 * L)))
                // body pitched at most 0.68 rad (39 degrees), steeper at first, flattening over the bed
                let steep = max(0.3, min(Self.maxDive, atan2(above, max(4, horiz)) + 0.12))
                var pitchWant = -steep * (1 - flare) - 0.17 * flare
                if f.airClear > 0 { f.airClear -= h; pitchWant = 0.12 }
                dir = dir * cos(pitchWant) + SIMD3(0, sin(pitchWant), 0)
                var sp = (26 - 16 * flare) * kk.squareRoot()
                // while it tips over and turns onto its new heading it hardly drives (it had swum on along the climb's
                // heading into the back glass and slid down it, end-on to the couch like a dropped pin)
                let yawErr = abs(angleDiff(atan2(-dir.z, dir.x), f.yaw))
                if f.pitch > -0.25 || yawErr > 0.7 { sp = min(sp, 6 * kk.squareRoot()) }
                airSwim(&f, toward: dir, speed: sp, pitchLimit: Self.maxDive, h: h)
                f.pitch = max(f.pitch, -Self.maxDive - 0.04)
                // the sink is the swim: never faster down than the body's slant carries it
                let along = max(0, simd_length(SIMD2(f.vel.x, f.vel.z)))
                f.vel.y = max(f.vel.y, -(along * tan(Self.maxDive + 0.04) + 1))
                pitchT = f.pitch
                if above < 0.55 || f.t < -14 { f.mode = .forage; f.t = rng.range(1, 2); f.hop = 0; f.vel.y = min(0, f.vel.y) }
            case .flee where f.knockRelease != nil:
                // the dash to cover (a low hop-run, tail beating hard)
                var to = f.hideTo - f.pos; to.y = 0
                let d = simd_length(to)
                want = d > 0.3 ? to / d * min(30 * kk.squareRoot(), d * 5) : .zero
                pitchT = 0
                wantY = max(1.5 * kk, f.hideTo.y - sand(f.hideTo.x, f.hideTo.z))   // (a spot a few cm up, under a ledge, lifts it)
                if d < 1.2 || f.t < -6 { f.mode = .hide; f.vel *= 0.3 }
            case .flee:
                want = SIMD3(f.vel.x, 0, f.vel.z)
                pitchT = 0
                wantY = 1.6 * kk
                if f.t <= 0 { f.mode = .hide; f.t = rng.range(4, 8) * (0.5 + f.fear); f.vel *= 0.3 }
            case .hide:
                want = .zero
                pitchT = -0.05
                wantY = 1.1 * kk
                if let r = f.knockRelease {
                    wantY = max(1.1 * kk, f.hideTo.y - sand(f.hideTo.x, f.hideTo.z))
                    // held in cover (tucked down, still) until the fright clock lets this one out
                    f.t = 1
                    if now >= r { f.knockRelease = nil; f.mode = .forage; f.fear = 0.5; f.t = rng.range(0.3, 1) }
                } else if f.t <= 0 { f.mode = .forage; f.fear = 0; f.t = rng.range(0.3, 1) }
            }
            // critters2: they go round the crayfish, not into it: a soft push away from its boxes (legs included)
            // well before the hard push-out below, so they veer instead of being shoved along its side
            if !inAirMode(f.mode) {
                let reach: Float = 1.1 * L
                let d = animalD(f.pos)
                if d < reach {
                    let e: Float = 0.4
                    var g = SIMD3<Float>(animalD(f.pos + SIMD3(e, 0, 0)) - animalD(f.pos - SIMD3(e, 0, 0)), 0,
                                         animalD(f.pos + SIMD3(0, 0, e)) - animalD(f.pos - SIMD3(0, 0, e)))
                    if simd_length(g) > 1e-4 { g = simd_normalize(g); want += g * (reach - d) * 4 }
                }
            }
            // separation from the others
            for j in fish.indices where j != i {
                var off = f.pos - fish[j].pos; off.y = 0
                let d = simd_length(off)
                if d < 1.0 * L && d > 1e-3 { want += off / d * (1.0 * L - d) * 3 }
            }
            // horizontal motion: hops accelerate with tail beats, stops brake on the fins
            let horiz = SIMD3(f.vel.x, 0, f.vel.z)
            let inAir = f.mode == .airUp || f.mode == .airGulp || f.mode == .airDown
            // fish fix: caught high (a startle, a timed-out dive), it swims down at a slant: forward way on, never a
            // vertical sink
            var high: Float = 0
            if let wy = wantY, !inAir {
                high = f.pos.y - (sand(f.pos.x, f.pos.z) + wy)
                let hs = simd_length(SIMD2(want.x, want.z))
                let needH: Float = 12 * kk.squareRoot()
                if high > 2.5 && hs < needH { want += forward(f.yaw) * (needH - hs) }
            }
            let k: Float = f.mode == .flee ? (f.knockRelease != nil ? 5 : 1.5) : (f.hop > 0 ? 5 : 3.5)
            var nv = inAir ? horiz + want * h : horiz + (want - horiz) * min(1, h * k)
            // obstacles: stone and wood, the glass, the sleeves (and the crayfish, a moving box)
            var np = f.pos + (nv + SIMD3(0, f.vel.y, 0)) * h
            if let hs = scene?.hardscape {
                let probe = np + forward(f.yaw) * 0.4 * L
                let d = hs.distance(to: probe)
                if d < 0.35 * L, let sc = hs as? AquariumScape {
                    var nn = sc.normal(at: probe); nn.y = 0
                    if simd_length(nn) > 1e-3 { nn = simd_normalize(nn); np += nn * (0.35 * L - d) * 0.6; let vn = simd_dot(nv, nn); if vn < 0 { nv -= nn * vn } }
                }
            }
            // round the anemones, urchins and feather dusters on the sand (integration, round 3)
            for ko in keepOut {
                var off = np - ko.centre; off.y = 0
                let d = simd_length(off), need = ko.radius + 0.3 * L
                if d < need && d > 1e-3 && abs(np.y - ko.centre.y) < ko.radius + 4 {
                    let nn = off / d
                    np += nn * (need - d)
                    let vn = simd_dot(nv, nn); if vn < 0 { nv -= nn * vn }
                }
            }
            for o in scene?.movingObstacles ?? [] {
                let d = o.distance(to: np)
                if d < 0.3 * L {
                    let e: Float = 0.5
                    var nn = SIMD3(o.distance(to: np + SIMD3(e, 0, 0)) - o.distance(to: np - SIMD3(e, 0, 0)), 0,
                                   o.distance(to: np + SIMD3(0, 0, e)) - o.distance(to: np - SIMD3(0, 0, e)))
                    if simd_length(nn) > 1e-4 { nn = simd_normalize(nn); np += nn * (0.3 * L - d) }
                }
            }
            np.x = min(66, max(-66, np.x)); np.z = min(-0.25 * L, max(-50, np.z))
            if let wy = wantY {
                let gy = sand(np.x, np.z) + wy
                // (overnight motion pass: a cory caught high by a startle swims down to the sand nose first at a fish's
                // speed; the old servo dropped it from mid-water in half a second)
                let maxV: Float = 24 * kk.squareRoot()
                // (down no faster than the forward way carries it at a 35 degree slant)
                let hs = simd_length(SIMD2(nv.x, nv.z))
                let maxDown = high > 1 ? min(maxV, max(1.5, hs * 0.7)) : maxV
                np.y += max(-maxDown * h, min(maxV * h, (gy - np.y) * min(1, h * 6)))
                if np.y - gy > 2.5 { f.pitch += (-0.55 - f.pitch) * min(1, h * 4) }
                f.vel.y = 0
            } else {
                np.y = max(np.y, sand(np.x, np.z) + 1.0 * kk)
                np.y = min(np.y, (scene?.tank.waterline ?? 77) - 0.28 * L)
            }
            f.vel = SIMD3(nv.x, f.vel.y, nv.z)
            f.pos = np
            // heading follows the motion; the body wave follows the effort
            let sp = simd_length(SIMD2(nv.x, nv.z))
            if inAir {
                f.bend += (max(-0.5, min(0.5, -f.yawRate * 0.25)) - f.bend) * min(1, h * 8)
            } else if sp > 0.6 && f.mode != .rest {
                let wy = atan2(-nv.z, nv.x)
                f.yaw += max(-4, min(4, angleDiff(wy, f.yaw) * 6)) * h
                f.bend = max(-0.5, min(0.5, angleDiff(wy, f.yaw) * 0.6))
            } else { f.bend *= 0.9 }
            let effort: Float = inAir ? f.airEffort : (f.mode == .flee ? 1 : min(1, sp / (9 * kk.squareRoot()) + (f.hop > 0 ? 0.35 : 0)))
            f.beat += (effort - f.beat) * min(1, h * 6)
            f.phase += h * (4 + 10 * f.beat) * 2 * .pi / sqrt(kk)
            if !inAir { f.pitch += (pitchT - f.pitch) * min(1, h * 5) }
            f.pec = f.mode == .rest || f.hop <= 0 ? 0.6 : 0.2
            solidify(&f)
            if AQMotionLog.on && (((inAir || high > 2.5) && Int((now * 30).rounded()) % 5 == 0) || f.mode != fish[i].mode) {
                let hsp = simd_length(SIMD2(f.vel.x, f.vel.z))
                AQMotionLog.write(now, "cory\(i)", String(format: "%@ pitch %.2f vel (%.1f %.1f %.1f) hspeed %.1f slope %.0fdeg above %.1f", "\(f.mode)", f.pitch, f.vel.x, f.vel.y, f.vel.z, hsp, atan2(-f.vel.y, max(0.01, hsp)) * 180 / .pi, f.pos.y - sand(f.pos.x, f.pos.z)), f.pos)
            }
            fish[i] = f
        }
        if let a = startAir {
            if log { print(String(format: "cory t=%.1f fish %d dashes up for air", now, a)) }
            // sometimes another follows it up
            if rng.unit() < 0.35, let j = fish.indices.filter({ $0 != a && fish[$0].mode == .forage }).randomElement(using: &rng) {
                fish[j].nextAir = rng.range(0.3, 1.2)
            }
        }
    }

    func forward(_ yaw: Float) -> SIMD3<Float> { SIMD3(cos(yaw), 0, -sin(yaw)) }
    func inAirMode(_ m: Mode) -> Bool { m == .airUp || m == .airGulp || m == .airDown }
    /// critters2: distance to the nearest animal box (the crayfish's carapace with its legs, tail, claws), 99 if none.
    func animalD(_ p: SIMD3<Float>) -> Float {
        var d: Float = 99
        for o in scene?.movingObstacles ?? [] where o.animal { d = min(d, o.distance(to: p)) }
        return d
    }

    /// Fish fix: the steepest a cory's body dives (rad, about 39 degrees).
    static let maxDive: Float = 0.68

    /// Fish fix: a heading mostly across the view (along x), turned toward the end with `need` cm of room when the
    /// near one is short. Seen from the couch, a dash toward or away from the glass reads as a straight rise or drop.
    func acrossYaw(_ yaw: Float, at p: SIMD3<Float>, need: Float) -> Float {
        var fx = cos(yaw), fz = -sin(yaw)
        let minX: Float = 0.85
        if abs(fx) < minX { fx = (fx < 0 ? -1 : 1) * minX; fz = (fz < 0 ? -1 : 1) * (1 - minX * minX).squareRoot() }
        let ahead = fx > 0 ? 58 - p.x : p.x + 58, behind = fx > 0 ? p.x + 58 : 58 - p.x
        if ahead < need && behind > ahead { fx = -fx }
        // (and toward the middle in depth, so the run stays clear of the front and back glass)
        if (p.z > -18 && fz > 0) || (p.z < -30 && fz < 0) { fz = -fz }
        return atan2(-fz, fx)
    }

    /// Overnight motion pass: one step of a swum 3D path (the air dash). The head turns first (yaw and pitch toward
    /// `toward`, rate and acceleration limited), the tail's thrust acts along the body's own axis, sideways and
    /// vertical slip die out quickly, and the armoured body sinks a little; so the path follows the body like a fish's
    /// and never rises or drops like a lift. Sets `airEffort` (the tail's work) for the body wave.
    func airSwim(_ f: inout Cory, toward: SIMD3<Float>, speed: Float, pitchLimit: Float, h: Float) {
        let d = simd_length(toward) > 1e-4 ? simd_normalize(toward) : forward(f.yaw) * cos(f.pitch) + SIMD3(0, sin(f.pitch), 0)
        // heading: yaw only matters while the body is not near vertical
        let horiz = simd_length(SIMD2(d.x, d.z))
        if horiz > 0.05 {
            let err = angleDiff(atan2(-d.z, d.x), f.yaw)
            let want = max(-3, min(3, err * 4)) * min(1, horiz * 3)
            f.yawRate += max(-14 * h, min(14 * h, want - f.yawRate))
        } else { f.yawRate *= exp(-h * 6) }
        f.yaw += f.yawRate * h
        let pw = max(-pitchLimit, min(pitchLimit, asin(max(-1, min(1, d.y)))))
        // a damped spring on the pitch: the nose lifts or drops over a few tenths of a second, no snap
        f.pitchRate += ((pw - f.pitch) * 26 - f.pitchRate * 8.5) * h
        f.pitchRate = max(-3.2, min(3.2, f.pitchRate))
        f.pitch = max(-1.42, min(1.42, f.pitch + f.pitchRate * h))
        let body = forward(f.yaw) * cos(f.pitch) + SIMD3(0, sin(f.pitch), 0)
        // thrust along the body toward the wanted speed (the tail), drag on the rest
        var v = f.vel
        let along = simd_dot(v, body)
        let aMax: Float = 95 * kk.squareRoot()
        let thrust = max(-0.4 * aMax, min(aMax, (speed - along) * 6))
        f.airEffort += (min(1, max(0.15, thrust / aMax * 1.3)) - f.airEffort) * min(1, h * 8)
        v += body * thrust * h
        let a2 = simd_dot(v, body)
        var lat = v - body * a2
        lat *= exp(-h / 0.09)
        v = body * (a2 - a2 * h / 1.4) + lat
        v.y -= 3.5 * h                        // heavier than water: a little sink
        f.vel = v
    }

    // MARK: Solid world (round 4)

    /// Signed distance to stone, wood, the albums, the crayfish's box and the glass.
    func solidD(_ p: SIMD3<Float>) -> Float {
        var d = scene?.hardscape?.distance(to: p) ?? 99
        for o in scene?.movingObstacles ?? [] { d = min(d, o.distance(to: p)) }
        if let n = scene?.net { d = min(d, AquariumBottomCrew.netDistance(n, p), AquariumBottomCrew.netDistance(n, p, ahead: 0.05)) }
        let tk = scene?.tank
        return min(d, (tk?.width ?? 144) / 2 - abs(p.x), -p.z, (tk?.depth ?? 55) + p.z)
    }

    /// Nothing of the fish inside anything: snout, middle and tail pushed out of stone, wood, albums and glass
    /// (the whole fish moves), and the pitch limited so the snout and tail stay on the gravel, never in it.
    func solidify(_ f: inout Cory) {
        // resting or hiding on the bottom it lies level (a nose-up cory belongs to the air dash only)
        if f.mode == .rest || f.mode == .hide || f.mode == .forage { f.pitch = max(-0.45, min(0.22, f.pitch)) }
        bedClamp(&f)
        let margin: Float = 0.17 * L
        for _ in 0..<4 {
            let fw = forward(f.yaw) * cos(f.pitch) + SIMD3(0, sin(f.pitch), 0)
            var worst: Float = margin, at = f.pos
            for p in [f.pos + fw * 0.45 * L, f.pos, f.pos - fw * 0.45 * L] {
                let d = solidD(p)
                if d < worst { worst = d; at = p }
            }
            if worst >= margin { break }
            let e: Float = 0.3
            var g = SIMD3<Float>(solidD(at + SIMD3(e, 0, 0)) - solidD(at - SIMD3(e, 0, 0)),
                                 solidD(at + SIMD3(0, e, 0)) - solidD(at - SIMD3(0, e, 0)),
                                 solidD(at + SIMD3(0, 0, e)) - solidD(at - SIMD3(0, 0, e)))
            if simd_length(g) < 1e-5 { g = SIMD3(0, 1, 0) }
            g = simd_normalize(g)
            // squeezed between a lying album and the gravel (the way out is not down into the bed): slide out sideways
            if g.y < -0.3 || (g.y > 0.6 && worst < 0 && at.y < sand(at.x, at.z) + 0.6 * L) {
                var side = SIMD3<Float>(g.x, 0, g.z)
                if simd_length(side) < 0.1, let o = (scene?.movingObstacles ?? []).min(by: { $0.distance(to: at) < $1.distance(to: at) }) {
                    side = at - o.center; side.y = 0
                }
                if simd_length(side) > 1e-4 { g = simd_normalize(side) }
            }
            f.pos += g * (margin - worst + 0.02)
        }
        bedClamp(&f)
    }

    func bedClamp(_ f: inout Cory) {
        // the bed: the belly rests on it, the snout and tail may touch it but not dig in
        let belly = sand(f.pos.x, f.pos.z) + 0.14 * L
        if f.pos.y < belly { f.pos.y = belly }
        let fwf = forward(f.yaw)
        let sn = f.pos + fwf * 0.45 * L, tl = f.pos - fwf * 0.45 * L
        let hi = (f.pos.y - sand(tl.x, tl.z) - 0.05) / (0.45 * L)
        if hi > -1 && hi < 1 { f.pitch = min(f.pitch, asin(hi)) }
        // the snout wins over the tail (on a ridge both cannot touch: the fish rises)
        var lo = (sand(sn.x, sn.z) + 0.05 - f.pos.y) / (0.45 * L)
        if lo > 0.7 { f.pos.y += (lo - 0.7) * 0.45 * L; lo = 0.7 }   // a steep bank ahead: rise onto it
        if lo > -1 { f.pitch = max(f.pitch, asin(lo)) }
        let tl2 = f.pos - (fwf * cos(f.pitch) + SIMD3(0, sin(f.pitch), 0)) * 0.45 * L
        let tg = sand(tl2.x, tl2.z) + 0.05
        if tl2.y < tg { f.pos.y += tg - tl2.y }
    }

    /// Penetration probes for the render tool's `--solid-check` (round 4): snout, belly, tail of each fish.
    public var limbPoints: [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        for f in fish {
            let fw = forward(f.yaw) * cos(f.pitch) + SIMD3(0, sin(f.pitch), 0)
            out += [f.pos + fw * 0.45 * L, f.pos - SIMD3(0, 0.12 * L, 0), f.pos - fw * 0.45 * L]
        }
        return out
    }
    func angleDiff(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }

    func pose(_ i: Int) {
        let f = fish[i]
        f.node.simdPosition = f.pos
        f.node.simdOrientation = simd_quatf(angle: f.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: f.pitch, axis: SIMD3(0, 0, 1))
        func mat(_ r: simd_float3x3, _ p: SIMD3<Float>) -> simd_float4x4 {
            simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(p, 1)))
        }
        func ry(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 1, 0))) }
        func rz(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 0, 1))) }
        func rx(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(1, 0, 0))) }
        let t = Float(simTime)
        // spine: the travelling wave, larger toward the tail, plus the turn
        let amp = 0.06 + 0.22 * f.beat
        let digW = f.dig * 0.05 * sin(t * 13 + Float(i))
        var R = matrix_identity_float3x3
        var piv = spinePivots[0]
        for j in 0..<4 {
            if j > 0 { piv = piv + R * (spinePivots[j] - spinePivots[j - 1]) }
            let a: Float = j == 0 ? digW * 0.5 : amp * Float(j) / 3 * sin(f.phase - Float(j) * 1.2) + f.bend * 0.35 + digW
            R = R * ry(a)
            if j == 0 {
                // round 4: the gill covers pump (a slight flare of the head's width, about 2 a second, faster after a dash)
                let pump = 0.03 * max(0, sin(t * (4.2 + 3 * f.beat) + Float(i) * 1.3))
                f.bones[j].simdTransform = mat(R * simd_float3x3(diagonal: SIMD3(1, 1 + pump * 0.4, 1 + pump)), piv)
            } else {
                f.bones[j].simdTransform = mat(R, piv)
            }
        }
        // pectorals: spread when stopped or resting, folded in a hop, flicking
        let flick = 0.15 * sin(t * 3.1 + Float(i) * 1.7) * (f.mode == .rest ? 1.5 : 1)
        for (s, b) in [(Float(1), 4), (-1, 5)] {
            let p = SIMD3(pecPivot.x, pecPivot.y, pecPivot.z * s)
            let r = ry(s * (-0.4 + 0.5 * f.pec + flick)) * rx(s * 0.15 * f.pec)
            f.bones[b].simdTransform = mat(r, p)
        }
        // dorsal: raised, laid back in a dash
        let fold: Float = (f.mode == .airUp || f.mode == .flee) ? -0.5 : -0.05 * sin(t * 0.7 + Float(i))
        f.bones[6].simdTransform = mat(rz(fold), dorsalPivot)
    }

    // MARK: - Model

    static func materials(scene: AquariumScene) -> (SCNMaterial, SCNMaterial) {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.roughness.contents = NSNumber(value: 0.42)
        m.metalness.contents = NSNumber(value: 0.15)
        m.clearCoat.contents = NSNumber(value: 0.6)
        m.clearCoatRoughness.contents = NSNumber(value: 0.25)
        scene.applyWater(to: m)
        let fm = SCNMaterial()
        fm.lightingModel = .physicallyBased
        fm.roughness.contents = NSNumber(value: 0.6)
        fm.transparency = 0.38
        fm.blendMode = .alpha
        fm.writesToDepthBuffer = false
        fm.isDoubleSided = true
        return (m, fm)
    }

    static func buildFish(seed: UInt32, bodyMat: SCNMaterial, finMat: SCNMaterial, asset: CreatureAsset? = nil) -> (node: SCNNode, bones: [SCNNode], tris: Int) {
        var m = CreatureMesh()
        let piv: [SIMD3<Float>] = [SIMD3(0.8, 0, 0), SIMD3(-0.6, 0, 0), SIMD3(-1.9, 0, 0), SIMD3(-2.85, 0, 0)]
        let b0 = m.bone("front", piv[0]), b1 = m.bone("mid", piv[1]), b2 = m.bone("rear", piv[2]), b3 = m.bone("tail", piv[3])
        let pr = m.bone("pecR", SIMD3(2.6, -0.9, 0.9)), pl = m.bone("pecL", SIMD3(2.6, -0.9, -0.9))
        let bd = m.bone("dorsal", SIMD3(1.2, 2.0, 0))
        if var a = asset {
            // the generated fish (fins and barbels included), bent by the same four spine bones; its belly where the
            // procedural one was
            let yr = a.rig["yRange"] as? [Double] ?? [-1.5, 2]
            let dy = Float(-1.45 - yr[0])
            a.pos = a.pos.map { $0 + SIMD3(0, dy, 0) }
            let map = [b0, b1, b2, b3]
            m.addImported(a) { map[min(3, $0)] }
            _ = (pr, pl, bd)
            let tris = m.triangleCount
            let built = m.build(material: bodyMat, name: "cory")
            let root = SCNNode()
            root.addChildNode(built.skeleton)
            built.skeleton.addChildNode(built.node)
            return (root, built.bones, tris)
        }
        func lerpT(_ x: Float, _ t: [(Float, Float)]) -> Float {
            if x >= t[0].0 { return t[0].1 }
            for k in 1..<t.count where x >= t[k].0 {
                let (x0, v0) = t[k - 1], (x1, v1) = t[k]
                let f = (x - x0) / (x1 - x0); return v0 + (v1 - v0) * f
            }
            return t.last!.1
        }
        let top: [(Float, Float)] = [(5.0, -0.05), (4.65, 0.55), (3.8, 1.35), (2.6, 1.95), (1.3, 2.15), (0.2, 1.85), (-1, 1.25), (-2, 0.72), (-2.95, 0.45)]
        let bot: [(Float, Float)] = [(5.0, -0.42), (4.6, -0.88), (3.6, -1.12), (2.0, -1.2), (0, -1.12), (-1, -0.85), (-2, -0.5), (-2.95, -0.36)]
        let hw: [(Float, Float)] = [(5.0, 0.12), (4.6, 0.55), (3.6, 0.95), (2.0, 1.12), (0, 0.95), (-1, 0.68), (-2, 0.38), (-2.95, 0.2)]
        func bindAt(_ x: Float) -> (Int, Int, Float) {
            // blended across each spine pivot (one cm either side)
            let bs = [b0, b1, b2, b3]
            for j in stride(from: 3, through: 1, by: -1) {
                let p = piv[j].x
                if x < p - 0.5 { return (bs[j], bs[j], 0) }
                if x < p + 0.5 { return (bs[j - 1], bs[j], (p + 0.5 - x)) }
            }
            return (b0, b0, 0)
        }
        let cream = SIMD4<Float>(0.86, 0.80, 0.73, 1)
        var rings = [CreatureMesh.Ring]()
        var x: Float = 5.0
        while x >= -2.96 {
            let tp = lerpT(x, top), bt = lerpT(x, bot)
            let b = bindAt(x)
            rings.append(.init(c: SIMD3(x, (tp + bt) / 2, 0), side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: lerpT(x, hw), ru: (tp - bt) / 2,
                               color: cream, b0: b.0, b1: b.1, w1: b.2, flatBelow: 0.75))
            x -= 0.22
        }
        let start = m.pos.count
        m.tube(rings, sides: 16, seed: seed)
        // panda markings, plates, a darker back, pale belly
        for i in start..<m.pos.count {
            let p = m.pos[i], n = m.nrm[i]
            var c = SIMD3<Float>(0.90, 0.80, 0.74)
            if n.y > 0.3 { c = c * (1 - 0.25 * (n.y - 0.3)) + SIMD3(-0.02, 0, 0.02) }
            if n.y < -0.4 { c = SIMD3(0.92, 0.88, 0.84) }
            // the plates: two rows of scutes with dark seams; a faint pink flush on the flank
            let seam = abs(sin(p.x / 0.42 * .pi))
            if seam < 0.18 && abs(n.y) < 0.85 && p.x < 3.4 { c *= 0.82 }
            let mid = (lerpT(p.x, top) + lerpT(p.x, bot)) / 2
            if abs(p.y - mid) < 0.07 && abs(n.z) > 0.5 && p.x < 3.2 { c *= 0.8 }
            c += SIMD3(0.05, -0.02, 0.0) * max(0, n.z * n.z - 0.4)
            // fine pores on the plates
            if AQNoise3.value(p * 11, seed: seed &+ 3) > 0.8 { c *= 0.9 }
            // the eye mask: a black band over the head through the eye
            let eyeX: Float = 3.75
            if abs(p.x - eyeX) < 0.38 + 0.1 * max(0, p.y) && p.y > -0.25 { c = SIMD3(0.05, 0.045, 0.045) }
            // the round spot at the base of the tail, on each flank
            let spot = simd_length(SIMD2((p.x + 2.35) / 0.55, (p.y - 0.18) / 0.42))
            if spot < 1 && abs(n.z) > 0.25 { c = SIMD3(0.06, 0.055, 0.05) }
            let mot = AQNoise3.value(p * 3.2, seed: seed) - 0.5
            c *= 1 + mot * 0.12
            m.col[i] = SIMD4(c, 1)
        }
        // eyes: big, high on the head, inside the mask
        for s: Float in [-1, 1] {
            let e0 = SIMD3<Float>(3.75, 0.7, 0.62 * s)
            m.limb([e0 - SIMD3(0, 0, 0.12 * s), e0 + SIMD3(0, 0, 0.12 * s), e0 + SIMD3(0, 0, 0.2 * s)],
                   radii: [SIMD2(0.3, 0.3), SIMD2(0.34, 0.34), SIMD2(0.12, 0.12)], up: SIMD3(0, 1, 0),
                   color: { k in k == 2 ? SIMD4(0.02, 0.02, 0.02, 1) : SIMD4(0.12, 0.11, 0.1, 1) }, bones: { _ in (b0, b0, 0) }, sides: 10)
        }
        // barbels: three short pairs at the mouth, pointing down and forward
        for s: Float in [-1, 1] {
            for (j, zz) in [Float(0.12), 0.28, 0.42].enumerated() {
                let r0 = SIMD3<Float>(4.75 - Float(j) * 0.15, -0.45, zz * s)
                let d = simd_normalize(SIMD3<Float>(0.5, -1, 0.35 * s))
                m.limb([r0, r0 + d * 0.35, r0 + d * 0.62], radii: [SIMD2(0.05, 0.05), SIMD2(0.035, 0.035), SIMD2(0.01, 0.01)], up: SIMD3(1, 0, 0),
                       color: { _ in SIMD4(0.9, 0.85, 0.78, 1) }, bones: { _ in (b0, b0, 0) }, sides: 5)
            }
        }
        // fins (the translucent element)
        m.toSecond = true
        let black = SIMD4<Float>(0.04, 0.04, 0.045, 1), clear = SIMD4<Float>(0.92, 0.9, 0.86, 1)
        // dorsal: black, a stiff spine at the front
        m.membrane(base: [SIMD3(1.7, 2.05, 0), SIMD3(1.1, 2.12, 0), SIMD3(0.5, 1.98, 0), SIMD3(0.0, 1.8, 0)],
                   tip: [SIMD3(1.2, 3.6, 0), SIMD3(0.6, 3.4, 0), SIMD3(0.05, 2.85, 0), SIMD3(-0.3, 2.15, 0)],
                   normal: SIMD3(0, 0, 1), color: { i, f in i == 0 ? black : black * (1 - 0.15 * f) }, bones: { _, _ in (bd, bd, 0) })
        // caudal: forked, clear with faint rays
        var cb = [SIMD3<Float>](), ct = [SIMD3<Float>]()
        for k in 0..<9 {
            let f = Float(k) / 8
            cb.append(SIMD3(-2.85, 0.38 - f * 0.76, 0))
            let tipY: Float = 1.45 - f * 2.9
            let notch = 1 - abs(f - 0.5) * 2
            ct.append(SIMD3(-5.0 + notch * 0.75, tipY * (1 - 0.15 * notch), 0))
        }
        m.membrane(base: cb, tip: ct, normal: SIMD3(0, 0, 1), color: { i, _ in i % 2 == 0 ? clear * 0.8 : clear }, bones: { _, _ in (b3, b3, 0) })
        // anal and adipose
        m.membrane(base: [SIMD3(-1.0, -0.82, 0), SIMD3(-1.7, -0.6, 0)], tip: [SIMD3(-1.5, -1.6, 0), SIMD3(-2.0, -1.1, 0)],
                   normal: SIMD3(0, 0, 1), color: { _, _ in clear }, bones: { _, _ in (b2, b2, 0) })
        m.membrane(base: [SIMD3(-1.5, 1.05, 0), SIMD3(-2.1, 0.75, 0)], tip: [SIMD3(-1.75, 1.5, 0), SIMD3(-2.25, 1.05, 0)],
                   normal: SIMD3(0, 0, 1), color: { _, _ in clear }, bones: { _, _ in (b2, b2, 0) })
        // pelvics and pectorals, a pair each
        for s: Float in [-1, 1] {
            m.membrane(base: [SIMD3(0.8, -1.05, 0.35 * s), SIMD3(0.2, -1.02, 0.4 * s)], tip: [SIMD3(0.2, -1.4, 1.05 * s), SIMD3(-0.5, -1.3, 0.8 * s)],
                       normal: SIMD3(0, 1, 0), color: { _, _ in clear }, bones: { _, _ in (b1, b1, 0) })
            let pb = s > 0 ? pr : pl
            m.membrane(base: [SIMD3(2.85, -0.9, 0.85 * s), SIMD3(2.3, -0.95, 0.95 * s)], tip: [SIMD3(1.9, -1.15, 2.5 * s), SIMD3(1.0, -1.05, 2.0 * s)],
                       normal: SIMD3(0, 1, 0), color: { i, _ in i == 0 ? clear * 0.7 : clear }, bones: { _, _ in (pb, pb, 0) })
        }
        let tris = m.triangleCount
        let built = m.build(material: bodyMat, second: finMat, name: "cory")
        let root = SCNNode()
        root.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        return (root, built.bones, tris)
    }
}
