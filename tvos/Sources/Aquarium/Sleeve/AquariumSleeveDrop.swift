import Foundation
import SceneKit
import Metal
import simd

/// The album sleeve drop (docs/designs/aquarium.md, "The sleeve"): when a song starts, its 12 inch sleeve
/// falls in through the strip above the water, breaks the surface (ripples in the surface and the
/// caustics, a plume of entrained air, a sheet of micro-bubbles on its faces), flutters down as a real
/// plate in water does, lands, dents the sand and raises a silt cloud that billows, drifts and settles
/// over about half a minute. It comes to rest readable: cover to the glass, leaning on a rock (or the wood
/// later), on an earlier sleeve like records in a crate, or after knocking the earlier one flat, where
/// that one is slowly buried by silt and removed once it has gone under.
///
/// Everything is simulated at a fixed step from the scene clock and a seed: the same song gives the same
/// drop, every render. Startles go to the fish through `AquariumScene.disturb(_:)`.
public final class AquariumSleeveDrop: AquariumSleeve {
    public enum Arrival: String, CaseIterable {
        /// Lands on its bottom edge and leans back against a rock or the wood, cover to the glass.
        case lean
        /// Leans in front of an existing sleeve (a crate of up to three).
        case stack
        /// Knocks the previous sleeve flat onto the sand, then leans where it stood.
        case knock
    }

    public struct Track {
        public var cover: CGImage?
        public var title: String
        public var artist: String
        public init(cover: CGImage?, title: String, artist: String) { self.cover = cover; self.title = title; self.artist = artist }
        var key: String { title + "|" + artist }
    }

    /// A startle the sleeve raised (also sent to the scene's disturbance list).
    public struct Event {
        public enum Kind: String { case entry, landing, knock, flatten, buried }
        public var kind: Kind
        public var time: Float
        public var position: SIMD3<Float>
        public var strength: Float
    }

    public let node = SCNNode()
    public var physics: AquariumSleevePhysics
    /// Seconds a knocked-flat sleeve takes to disappear under the silt once it has settled.
    public var burialTime: Float = 70
    /// Off for cost checks (AQ_OFF=silt).
    public var siltEnabled: Bool { get { silt.enabled } set { silt.enabled = newValue } }
    public private(set) var events: [Event] = []
    /// Log events to stdout (look development).
    public var log = false
    /// Print the falling sleeves' state ten times a second (tuning).
    public var trace = ProcessInfo.processInfo.environment["AQ_SLEEVE_TRACE"] != nil
    var predictTrace = ProcessInfo.processInfo.environment["AQ_SLEEVE_PTRACE"] != nil

    private weak var scene: AquariumScene?
    private let tank: AquariumTankSpec
    private let solver: AquariumSleeveSolver
    private let fx: AquariumSleeveFX
    private let particles: AquariumSleeveParticles
    private let silt: AquariumSilt
    private let dents: AquariumSandDents
    private let baseSand: AquariumHeightGrid
    private let buildVisuals: Bool
    private var rng: AquariumRandom
    private var sleeves: [Sleeve] = []
    private var pending: [(time: Float, sleeve: Sleeve)] = []
    private var simTime: Float = 0
    private var particleClock: Float = 0
    private var nextID = 0

    final class Sleeve {
        let id: Int
        let track: Track
        let model: AquariumSleeveModel?
        let body: AquariumSleeveBody
        var arrival: Arrival = .lean
        enum State { case falling, resting, knocked, flat, buried }
        var state: State = .falling
        var target: (center: SIMD3<Float>, q: simd_quatf)?
        var spot: Int = -1
        var steerStart: Float = 0
        var contactTime: Float = -1
        var entered = false
        var fullyIn = false
        var entryTime: Float = -1
        var landTime: Float = -1
        var settledTime: Float = -1
        var flatTime: Float = -1
        var vLow = SIMD3<Float>(repeating: 0)
        var siltAmount: Float = 0
        var deposit: Float = 0
        var dropTime: Float = 0
        var hitCooldown: [Float]
        var squeezeClock: Float = 0
        var sunk: Float = 0
        var bracedTime: Float = -1
        /// Falling-leaf swing: amplitude (rad), period (s), phase.
        var sway = SIMD3<Float>(0.3, 1.7, 0)
        /// Knocked: the pose it slides to sideways, still leaning, before it falls back flat.
        var slide: (center: SIMD3<Float>, q: simd_quatf)?
        /// Knocked: the fall, driven as a pivot about its lower corner (start time, start pose, end pose,
        /// pivot). The free contact simulation could not make it fall reliably (friction on the bed and the
        /// support held it up on some seeds), so the fall is choreographed; it still collides as a static
        /// body while it goes over.
        var knockFall: (t0: Float, c0: SIMD3<Float>, q0: simd_quatf, cf: SIMD3<Float>, qf: simd_quatf, pivot: SIMD3<Float>)?
        init(id: Int, track: Track, model: AquariumSleeveModel?, body: AquariumSleeveBody, samples: Int) {
            self.id = id; self.track = track; self.model = model; self.body = body
            hitCooldown = [Float](repeating: 0, count: samples)
        }
    }

    /// `buildVisuals: false` runs the physics only (fast checks of falls and landings).
    public init(scene: AquariumScene, seed: UInt64 = 1, physics: AquariumSleevePhysics = AquariumSleevePhysics(), buildVisuals: Bool = true) {
        self.scene = scene
        self.tank = scene.tank
        self.physics = physics
        self.buildVisuals = buildVisuals
        rng = AquariumRandom(seed: seed).fork("sleeve.drop")
        solver = AquariumSleeveSolver(physics: physics)
        fx = AquariumSleeveFX(scene: scene)
        particles = AquariumSleeveParticles(fx: fx, tank: scene.tank, random: AquariumRandom(seed: seed))
        silt = AquariumSilt(fx: fx, random: AquariumRandom(seed: seed))
        dents = AquariumSandDents(tank: scene.tank, device: scene.caustics?.device)
        baseSand = AquariumHeightGrid(tank: scene.tank, step: 0.25) { [sand = scene.sand] x, z in sand.baseHeight(x: x, z: z) }
        node.name = "sleeveDrop"
        node.addChildNode(particles.node)
        node.addChildNode(silt.node)
        // the effects are not reflected (cost); the sleeves are (AquariumScene.attach marks them)
        let sand = scene.sand
        sand.heightOffset = { [dents] x, z in dents.offset(x: x, z: z) }
        dents.install(on: sand)
        let k = scene.lighting.key.intensity / 1000
        fx.uniforms.key = SIMD4(1.0 * Float(k), 0.975 * Float(k), 0.94 * Float(k), 0)
    }

    // MARK: public API

    /// Schedule a drop of `track` at scene time `time` (seconds). The art is prepared now, so the sleeve
    /// is ready the moment it enters. `arrival` nil chooses by the track's hash.
    public func drop(_ track: Track, at time: TimeInterval, arrival: Arrival? = nil) {
        let s = makeSleeve(track)
        s.dropTime = Float(time)
        if let a = arrival { s.arrival = a; s.spot = -2 } // -2: arrival forced, spot chosen at entry
        pending.append((Float(time), s))
        pending.sort { $0.time < $1.time }
    }

    /// Place `track` already resting (first appearance: no drop).
    public func place(_ track: Track) {
        let s = makeSleeve(track)
        var plan = planLean(for: s, preferFree: true)
        if plan == nil, let sp = visible.filter({ $0.state == .resting && $0.spot >= 0 }).map(\.spot).first,
           let pose = planStack(for: s, spot: sp) { plan = (sp, pose) }
        guard let (spot, pose) = plan else { return }
        s.spot = spot
        s.target = pose
        s.body.x = pose.center; s.body.q = pose.q
        s.body.v = .zero; s.body.w = .zero
        s.body.asleep = ProcessInfo.processInfo.environment["AQ_PLACE_AWAKE"] == nil
        s.state = s.body.asleep ? .resting : .falling
        s.contactTime = 0
        s.entered = true; s.fullyIn = true
        s.body.immersion = 1
        activate(s)
    }

    public func update(context: AquariumContext) {
        let t = Float(context.time)
        let flowField = context.flow
        if t < simTime - 1e-4 { return }   // no rewinding: the drop is integrated state
        let dt = physics.substep
        var world = AquariumSleeveWorld(
            tank: tank,
            sand: { [baseSand, dents] x, z in baseSand.height(x, z) + dents.offset(x: x, z: z) },
            hardscape: { [weak self] p in self?.groundDistance(p) ?? 1e3 },
            flow: { [weak self] p in flowField.flow(at: p, time: TimeInterval(self?.simTime ?? 0)) },
            dig: { [dents] x, z, d in dents.dig(x: x, z: z, depth: d) })
        if ProcessInfo.processInfo.environment["AQ_NOWALLS"] != nil { world.walls = false }
        while simTime + dt <= t + 1e-6 {
            simTime += dt
            while let first = pending.first, first.time <= simTime {
                pending.removeFirst()
                begin(first.sleeve)
            }
            let live = sleeves.filter { $0.state != .buried }
            if live.contains(where: { !$0.body.asleep }) {
                let steers: [AquariumSleeveSteer?] = live.map { s in { [unowned self] b, time in self.steer(s, b, time) } }
                solver.step(live.map(\.body), world: world, time: simTime, steer: steers)
            }
            for s in live where s.knockFall != nil { animateKnock(s) }
            for s in live { postStep(s, world: world) }
            particleClock += dt
            let pdt: Float = 1.0 / 120
            if particleClock >= pdt {
                particleClock -= pdt
                let hosts: [AquariumSleeveBody?] = sleeves.map { $0.state == .buried ? nil : $0.body }
                particles.step(dt: pdt, flow: world.flow, sand: world.sand, hosts: hosts, half: physics.half, halfThick: physics.thickness / 2)
                silt.step(dt: pdt, time: simTime, flow: world.flow, sand: world.sand) { [dents] x, z, m, r in dents.deposit(x: x, z: z, amount: m * 0.05, radius: r) }
                depositOnSleeves(dt: pdt)
            }
        }
        // obstacles for the fish: every sleeve in the water
        scene?.movingObstacles = sleeves.compactMap { s in
            guard s.state != .buried, s.body.immersion > 0.05 else { return nil }
            let moving = (s.state == .falling && s.contactTime < 0) || s.state == .knocked
            return AquariumMovingObstacle(center: s.body.x, orientation: s.body.q,
                                          half: SIMD3(physics.half, physics.half, physics.thickness / 2 + 0.3),
                                          velocity: s.body.asleep ? .zero : s.body.v, falling: moving)
        }
        // visuals
        for s in sleeves {
            guard let m = s.model else { continue }
            if s.state == .buried { if m.node.parent != nil { m.node.removeFromParentNode() }; continue }
            m.node.simdPosition = s.body.x
            m.node.simdOrientation = s.body.q
            // (attaching the component to the scene marks it reflected, which also adds bit 0: undo that)
            if m.node.categoryBitMask != AquariumScene.sleeveCategory | AquariumScene.reflectedCategory { scene?.markSleeve(m.node) }
            m.setSilt(s.siltAmount, bottomWeighted: s.state == .resting)
            // above the water: the air copy (true depth, no haze), the water copy clipped at the surface
            let crossing = s.body.immersion < 0.999 && s.state == .falling && !s.fullyIn
            if crossing, let sc = scene {
                let air = m.makeAirCopy()
                if air.parent == nil { sc.airRoot.addChildNode(air); sc.markSleeve(air); m.setWaterClip(true) }
                air.simdPosition = s.body.x
                air.simdOrientation = s.body.q
            } else if let air = m.airCopy, air.parent != nil {
                air.removeFromParentNode()
                m.setWaterClip(false)
            }
        }
        if buildVisuals {
            particles.updateGeometry()
            silt.updateGeometry(sand: world.sand)
            dents.upload()
        }
        fx.uniforms.key.w = t
        if let c = scene?.caustics { c.ripples.removeAll { t - $0.t0 > 8 } }
    }

    /// Silt puffs right now (for cost reports).
    public var siltPuffCount: Int { silt.puffs.count }
    public var bubbleCount: Int { particles.bubbles.count }

    // MARK: ground and spots

    private var ground: AquariumSleeveGround? {
        if let h = scene?.hardscape as? AquariumSleeveGround { return h }
        return bareGround
    }

    /// Distance to the hardscape for contacts and the resting-pose solver (twigs included).
    private func groundDistance(_ p: SIMD3<Float>) -> Float {
        if let sc = ground as? AquariumScape { return sc.contactDistance(to: p) }
        return ground?.distance(to: p) ?? 1e3
    }

    /// Only used when the tank has no hardscape (`--bare`).
    private lazy var bareGround = AquariumOpenSandGround()

    private var spots: [AquariumLandingSpot] { ground?.landingSpots ?? [] }

    private func makeSleeve(_ track: Track) -> Sleeve {
        nextID += 1
        let seed = UInt32(truncatingIfNeeded: AquariumSleeveSticker.hash(track.key) &+ UInt64(nextID) &* 7919)
        let model: AquariumSleeveModel? = buildVisuals ? AquariumSleeveModel(cover: track.cover, title: track.title, artist: track.artist,
                                                                            physics: physics, seed: seed, scene: scene!) : nil
        let body = AquariumSleeveBody(x: SIMD3(0, 200, -20), v: .zero, q: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), w: .zero)
        if let m = model { body.warp = m.warp }
        return Sleeve(id: nextID, track: track, model: model, body: body, samples: solver.samples.count)
    }

    private func activate(_ s: Sleeve) {
        sleeves.append(s)
        if let m = s.model {
            m.node.simdPosition = s.body.x
            m.node.simdOrientation = s.body.q
            node.addChildNode(m.node)
            scene?.markSleeve(m.node)
        }
    }

    private var visible: [Sleeve] { sleeves.filter { $0.state != .buried } }

    /// Spots in use: the sleeves standing at each (front-most last).
    private func occupants(_ spot: Int) -> [Sleeve] { visible.filter { $0.spot == spot && ($0.state == .resting || $0.state == .falling) } }

    /// Choose a lean spot and solve its resting pose.
    private func planLean(for s: Sleeve, preferFree: Bool, only: Int? = nil) -> (Int, (center: SIMD3<Float>, q: simd_quatf))? {
        let cands = spots.enumerated().filter { $0.element.kind.leans }.map(\.offset)
        let keyed = (only.map { [$0] } ?? cands).map { ($0, preferFree ? Float(occupants($0).count) : 0, rng.unit()) }
        let order = keyed.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2 }.map(\.0)
        // first only poses where the cover is fully readable; if no spot has one, take any resting pose
        for strict in [true, false] {
        for i in order {
            let sp = spots[i]
            // a lean at a spot that already has a sleeve would go through it: that is a stack, not a lean
            if preferFree && only == nil && !occupants(i).isEmpty { continue }
            for attempt in 0..<8 {
                let lean = rng.range(sp.leanRange.lowerBound, sp.leanRange.upperBound)
                let yaw = sp.yaw + rng.range(-0.08, 0.08) * (attempt < 4 ? 1 : 0.3)
                let base = sp.base + SIMD3(rng.range(-2.5, 2.5) * (attempt < 4 ? 1 : 0.3), 0, 0)
                if let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: sp.reach, physics: physics,
                                                        sand: { [baseSand] x, z in baseSand.height(x, z) },
                                                        support: { [weak self] p in self?.groundDistance(p) ?? 1e3 }),
                   !strict || !coverHidden(center: r.center, q: r.q) {
                    return (i, (r.center, r.q))
                }
            }
            if log { print("  spot '\(sp.name)' has no \(strict ? "readable " : "")resting pose within reach") }
        }
        }
        return nil
    }

    /// True when wood or rock sits between the cover and the camera (a twig across the art): the cover must
    /// end up readable, so such a pose is refused. Samples the face and walks each point toward
    /// the viewer to the front glass (7 x 7 grid, sphere-traced on the exact field).
    private func coverHidden(center: SIMD3<Float>, q: simd_quatf) -> Bool {
        guard let g = ground else { return false }
        // the exact field: the baked grid smooths the thin twigs away
        // and the anubias on the wood counts too (its leaves are big and opaque)
        let anubias = (g as? AquariumScape)?.anubiasSpots.map(\.p) ?? []
        let dist: (SIMD3<Float>) -> Float = (g as? AquariumScape).map { sc in { p in
            var d = sc.exactDistance(to: p)
            for a in anubias { d = min(d, simd_length(p - a) - 4) }
            return d
        } } ?? { g.distance(to: $0) }
        let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
        var hidden = 0
        for j in 0..<7 { for i in 0..<7 {
            let l = SIMD3<Float>((Float(i) / 6 - 0.5) * physics.side * 0.9, (Float(j) / 6 - 0.5) * physics.side * 0.9, physics.thickness)
            var p = center + q.act(l)
            let d = simd_normalize(cam - p)
            p += d * 0.3
            while p.z < -0.5 {
                let e = dist(p)
                if e < 0.3 { hidden += 1; break }
                p += d * max(0.2, min(e, 3))
            }
        } }
        if hidden > 3 { return true }   // a leaf tip over a corner is fine
        // a twig through the board (the contacts use the baked grid, which smooths the thin twigs away): it
        // would show on the front. Sampled just in front of the cover, where a sleeve leaning on its back
        // touches nothing; dense enough (1.1 cm) to catch a twig a few millimetres thick.
        for j in 0...28 { for i in 0...28 {
            let l = SIMD3<Float>((Float(i) / 28 - 0.5) * physics.side * 0.96, (Float(j) / 28 - 0.5) * physics.side * 0.96, physics.thickness / 2 + 0.35)
            if dist(center + q.act(l)) < 0.2 { return true }
        } }
        return false
    }

    /// The pose in front of the front-most sleeve at `spot`, leaning on it (records in a crate): shifted
    /// sideways a little and turned a touch, so the ones behind still show an edge.
    private func planStack(for s: Sleeve, spot: Int) -> (center: SIMD3<Float>, q: simd_quatf)? {
        guard let front = occupants(spot).last else { return nil }
        let sp = spots[spot]
        let side: Float = (occupants(spot).count % 2 == 0 ? 1 : -1) * rng.range(4, 7)
        let yaw = sp.yaw + rng.range(-0.10, 0.10)
        let frontBase = front.body.x - front.body.up * (physics.half - physics.thickness / 2)
        let base = SIMD3<Float>(frontBase.x + side, 0, frontBase.z + 4)
        let others = occupants(spot).map(\.body)
        let support: (SIMD3<Float>) -> Float = { [weak self] p in
            var d = self?.groundDistance(p) ?? 1e3
            for o in others { d = min(d, o.distance(to: p, half: self!.physics.half, halfThick: self!.physics.thickness / 2)) }
            return d
        }
        var fallback: (center: SIMD3<Float>, q: simd_quatf)?
        for _ in 0..<6 {
            let lean = rng.range(66, 78) * Float.pi / 180
            if let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: 12, physics: physics,
                                                    sand: { [baseSand] x, z in baseSand.height(x, z) }, support: support) {
                if coverHidden(center: r.center, q: r.q) { fallback = fallback ?? (r.center, r.q); continue }
                return (r.center, r.q)
            }
        }
        return fallback
    }

    /// Pick the arrival for a new sleeve from the track hash and what is already in the tank.
    private func chooseArrival(_ s: Sleeve) -> Arrival {
        let standing = visible.filter { $0.state == .resting }
        if standing.isEmpty { return .lean }
        let h = AquariumSleeveSticker.hash(s.track.key)
        let freeSpot = spots.enumerated().contains { $0.element.kind.leans && occupants($0.offset).isEmpty }
        if standing.count >= 3 { return .knock }
        switch h % 3 {
        case 0: return freeSpot ? .lean : .stack
        case 1: return .stack
        default: return .knock
        }
    }

    // MARK: the drop

    private func begin(_ s: Sleeve) {
        if s.spot != -2 { s.arrival = chooseArrival(s) }
        s.spot = -1
        let standing = visible.filter { $0.state == .resting }
        var arrival = s.arrival
        if log { print("  begin: asked \(arrival.rawValue), standing \(standing.count), sleeves \(sleeves.map { "\($0.state)" })") }
        if (arrival == .stack || arrival == .knock) && standing.isEmpty { arrival = .lean }
        switch arrival {
        case .lean:
            if let (i, pose) = planLean(for: s, preferFree: true) { s.spot = i; s.target = pose }
            else if let sp = standing.map(\.spot).first(where: { $0 >= 0 }), occupants(sp).count < 3, let pose = planStack(for: s, spot: sp) {
                s.spot = sp; s.target = pose; arrival = .stack     // every lean spot taken: it stacks
            }
        case .stack:
            // the spot with the most sleeves that still has room
            let sp = standing.map(\.spot).filter { $0 >= 0 }.max { occupants($0).count < occupants($1).count }
            if let sp, occupants(sp).count < 3, let pose = planStack(for: s, spot: sp) { s.spot = sp; s.target = pose }
            else if let (i, pose) = planLean(for: s, preferFree: true) { s.spot = i; s.target = pose; arrival = .lean }
        case .knock:
            if log { print("  knock: victim spot \(standing.last?.spot ?? -9)") }
            // knock the front-most standing sleeve over, then lean where it stood
            if let victim = standing.last, victim.spot >= 0, let (i, pose) = planLean(for: s, preferFree: false, only: victim.spot) {
                s.spot = i; s.target = pose
                solver.knockable.insert(ObjectIdentifier(s.body))
            } else if let (i, pose) = planLean(for: s, preferFree: true) { s.spot = i; s.target = pose; arrival = .lean }
        }
        s.arrival = arrival
        guard let tgt = s.target else { return }
        if log, let g = ground {
            var gap = Float.infinity, gp = SIMD3<Float>.zero
            for j in 0...20 { for i in 0...20 {
                let l = SIMD3<Float>(-physics.half + physics.side * Float(i) / 20, -physics.half + physics.side * Float(j) / 20, 0)
                let pt = tgt.center + tgt.q.act(l)
                let d = g.distance(to: pt)
                if d < gap { gap = d; gp = pt }
            } }
            print(String(format: "  target centre (%.1f, %.1f, %.1f): nearest hardscape %.2f cm at (%.1f, %.1f, %.1f)", tgt.center.x, tgt.center.y, tgt.center.z, gap, gp.x, gp.y, gp.z))
        }
        // Choose how it is let go. The fall is deterministic and (away from the glass) the same anywhere in
        // the tank, so each candidate release is simulated once without contacts, and the release point is
        // shifted by the drift so that the natural fall ends at the spot: no hand pushes it sideways. The
        // candidate whose natural attitude on arrival is closest to the resting pose wins.
        s.sway = SIMD3(rng.range(0.28, 0.42), rng.range(1.4, 2.0), rng.range(0, 2 * Float.pi))
        var best: (score: Float, x: SIMD3<Float>, q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>, time: Float)?
        for _ in 0..<16 {
            let pitch = rng.range(0.45, 1.2)          // the plate's lean from the horizontal on release
            let yaw = rng.range(-0.7, 0.7)
            let roll = rng.range(-0.4, 0.4)
            var q = AquariumSleevePose.leaning(lean: pitch, yaw: yaw) * simd_quatf(angle: roll, axis: SIMD3(0, 0, 1))
            if rng.unit() < 0.15 { q = q * simd_quatf(angle: Float.pi, axis: SIMD3(0, 1, 0)) }   // cover-down: it turns over on the way
            let v = SIMD3<Float>(rng.range(-8, 8), -rng.range(25, 55), rng.range(-6, 6))
            let w = SIMD3<Float>(rng.gauss(), rng.gauss(), rng.gauss()) * 0.5
            var x = SIMD3<Float>(tgt.center.x, tank.waterline + 7 + physics.half * sin(pitch) + 1, tgt.center.z)
            // refine the release by the measured miss (the prediction is the real fall up to touchdown)
            for _ in 0..<4 {
                x.x = max(-tank.width / 2 + 20, min(tank.width / 2 - 20, x.x))
                x.z = max(-tank.depth + 17, min(-14, x.z))
                guard let pr = predictFall(q: q, v: v, w: w, x: x, target: tgt, warp: s.body.warp, sway: s.sway) else { break }
                let miss = SIMD2<Float>(tgt.center.x - pr.arrival.x, tgt.center.z - pr.arrival.y)
                var score = pr.att + 0.12 * simd_length(miss)
                score += max(0, pr.time - 5.0) * 1.5 + max(0, 2.8 - pr.time) * 1.5
                if best == nil || score < best!.score { best = (score, x, q, v, w, pr.time) }
                if simd_length(miss) < 1.5 { break }
                x.x += miss.x * 0.85; x.z += miss.y * 0.85
            }
        }
        guard let pick = best else { return }

        s.body.x = pick.x
        s.body.q = pick.q
        s.body.v = pick.v
        s.body.w = pick.w
        if ProcessInfo.processInfo.environment["AQ_SLEEVE_PCHOSEN"] != nil {
            predictTrace = true
            _ = predictFall(q: pick.q, v: pick.v, w: pick.w, x: pick.x, target: tgt, warp: s.body.warp, sway: s.sway)
            predictTrace = false
        }
        if log { print(String(format: "  release (%.1f, %.1f, %.1f), predicted fall %.2f s, score %.2f", pick.x.x, pick.x.y, pick.x.z, pick.time, pick.score)) }
        s.body.asleep = false
        s.body.immersion = 0
        s.state = .falling
        s.steerStart = simTime
        if log { print(String(format: "sleeve %d '%@' %@ at t=%.2f -> spot %d", s.id, s.track.title, arrival.rawValue, simTime, s.spot)) }
        activate(s)
    }

    /// Gentle steering toward the planned resting pose: the art kept upright (spin about the normal is
    /// cheap and natural), the attitude late in the fall, a light hand on the position in the last
    /// centimetres and for a few seconds after the first contact. Knocked sleeves are guided down flat.
    private func steer(_ s: Sleeve, _ b: AquariumSleeveBody, _ t: Float) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        guard let tgt = s.target else { return (.zero, .zero) }
        switch s.state {
        case .falling:
            var r = AquariumSleeveDrop.steerFall(target: tgt, b, physics: physics, contactAge: s.contactTime >= 0 ? t - s.contactTime : -1, position: true,
                                                 time: t - s.steerStart, sway: s.sway)
            if s.bracedTime >= 0 {
                let fade = max(0, 1 - (t - s.bracedTime) / 1.5)
                r.force *= fade; r.torque *= fade
            }
            if b.immersion > 0.3 && s.contactTime < 0 {
                // the mean drift (the swoops themselves are left alone): toward the spot over the time left
                let h = b.x.y - tgt.center.y
                let tgo = max(0.8, h / 14)
                var vdes = (tgt.center - b.x) / tgo
                vdes.y = 0
                let l = simd_length(vdes); if l > 10 { vdes *= 10 / l }
                var err = vdes - s.vLow; err.y = 0
                r.force += 2600 * err * aqSmoothstep(0, 8, h)
            }
            let c = glassCushion(b)
            r.force += c.force; r.torque += c.torque
            return r
        case .knocked where s.knockFall != nil:
            return (.zero, .zero)
        case .knocked:
            // slide sideways along the support while still leaning (in-plane, cheap), then fall back flat
            let age = t - s.steerStart
            let k = aqSmoothstep(0, 0.5, age) * max(0, 1 - (age - 6) / 2)
            if let sl = s.slide, abs(b.x.x - sl.center.x) > 6 && age < 3 {
                return AquariumSleeveDrop.steerPose(target: sl, b, physics: physics, posW: k * 0.9, attW: k * 0.6)
            }
            return AquariumSleeveDrop.steerPose(target: tgt, b, physics: physics, posW: k * 0.5, attW: k * 0.7)
        default:
            return (.zero, .zero)
        }
    }

    /// The water squeezed out between a plate and a pane it approaches pushes back (a squeeze film): a
    /// soft force on each corner and edge midpoint that comes within a few cm of the glass, which also
    /// turns the plate parallel to it, as a real one does when it sweeps along the glass.
    private func glassCushion(_ b: AquariumSleeveBody) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        var F = SIMD3<Float>.zero, T = SIMD3<Float>.zero
        let a = physics.half, range: Float = 4, k: Float = 1.1e4
        let W = tank.width / 2
        for (cx, cy) in [(Float(1), Float(1)), (1, -1), (-1, 1), (-1, -1), (1, 0), (-1, 0), (0, 1), (0, -1)] {
            let p = b.world(SIMD3(cx * a, cy * a, 0))
            var f = SIMD3<Float>.zero
            let gaps: [(Float, SIMD3<Float>)] = [(-p.z, SIMD3(0, 0, -1)), (p.z + tank.depth, SIMD3(0, 0, 1)), (W - p.x, SIMD3(-1, 0, 0)), (p.x + W, SIMD3(1, 0, 0))]
            for (g, n) in gaps where g < range {
                let d = range - max(0, g)
                let vn = simd_dot(b.velocity(at: p), -n)
                f += n * (k * d * d + (vn > 0 ? 300 * vn * d : 0))
            }
            F += f
            T += simd_cross(p - b.x, f)
        }
        return (F, T)
    }

    static func steerFall(target tgt: (center: SIMD3<Float>, q: simd_quatf), _ b: AquariumSleeveBody, physics p: AquariumSleevePhysics,
                          contactAge: Float, position: Bool, time: Float = 0, sway: SIMD3<Float> = .zero) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        guard b.immersion > 0.3 else { return (.zero, .zero) }
        let h = b.x.y - tgt.center.y
        var posW = position ? aqSmoothstep(18, 5, h) : 0
        var attW = aqSmoothstep(48, 30, h) * 0.8 + aqSmoothstep(16, 6, h) * 0.2
        if contactAge >= 0 {
            // after touchdown: hold until it is braced on the bed and the support, then let go over a
            // second and a half (contact friction and sleep take over); give up after six seconds
            let k = max(0, 1 - max(0, contactAge - 9) / 3)   // hold longer, let go slowly (B's rock let leans slide out)
            posW = position ? 0.7 * k : 0
            attW = 1.0 * k
        }
        // Glide steering: a steep plate sinks mostly edge-first along its own plane, moving forward by
        // cot(lean) per cm of drop, and it can hardly be pushed along its normal (the added mass). So the
        // attitude does the steering: the lean that makes the rest of the descent end over the spot,
        // easing into the resting lean over the last centimetres.
        var att = tgt.q
        if contactAge < 0 {
            let tn = tgt.q.act(SIMD3(0, 0, 1)), tu = tgt.q.act(SIMD3(0, 1, 0))
            let yaw = atan2(tn.x, tn.z)
            let finalLean = asin(min(1, max(-1, tu.y)))
            let f = SIMD3<Float>(sin(yaw), 0, cos(yaw))
            let ahead = simd_dot(tgt.center - b.x, f)
            var glide = max(40 * Float.pi / 180, min(125 * Float.pi / 180, atan2(max(h, 1), ahead * 1.3)))
            // pitching up from flat sweeps the plate forward (through the forward-gliding angles), so
            // while the spot is still well behind, stay flatter and let it slide back in its own plane
            let swoop = max(5, min(15, 0.4 * h))
            let flatW = aqSmoothstep(-swoop + 2, -swoop - 4, ahead)
            glide += (0.28 - glide) * flatW
            let w = aqSmoothstep(3, 12, h)
            att = AquariumSleevePose.leaning(lean: finalLean + (glide - finalLean) * w, yaw: yaw)
            // the falling-leaf swing of a card sinking edge-first: its descending edge tilts one way then
            // the other (in its own plane), so it swoops from side to side; fades out before it lands
            let swing = sway.x * sin(2 * Float.pi * time / sway.y + sway.z) * aqSmoothstep(7, 22, h)
            att = att * simd_quatf(angle: swing, axis: SIMD3(0, 0, 1))
        }
        var r = steerPose(target: (tgt.center, att), b, physics: p, posW: posW, attW: attW)
        let e = AquariumSleeveDrop.rotationError(tgt.q, b.q)
        let n = b.normal
        let Jz = 2 * p.mass * p.side * p.side / 12
        r.torque += 0.25 * Jz * (1.2 * simd_dot(e, n) * n - 2.0 * simd_dot(b.w, n) * n)
        return r
    }

    static func steerPose(target tgt: (center: SIMD3<Float>, q: simd_quatf), _ b: AquariumSleeveBody, physics p: AquariumSleevePhysics,
                          posW: Float, attW: Float) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        var F = SIMD3<Float>.zero, T = SIMD3<Float>.zero
        if posW > 0 {
            var d = tgt.center - b.x; d.y = 0
            var v = b.v; v.y = 0
            F += posW * (2600 * d - 1800 * v)
        }
        if attW > 0 {
            let J = p.mass * p.side * p.side / 12 + p.addedInertia
            let e = AquariumSleeveDrop.rotationError(tgt.q, b.q)
            let wn: Float = 3.8
            T += attW * J * (wn * wn * e - 2 * 0.9 * wn * b.w)
        }
        return (F, T)
    }

    /// The fall of a release in the real tank (the glass, its cushion, the flow and the same steering),
    /// without the bed and the hardscape: where the centre is when it reaches the resting height, how far
    /// its attitude is from the resting pose then, and how long it took after entering the water.
    private func predictFall(q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>, x: SIMD3<Float>, target tgt: (center: SIMD3<Float>, q: simd_quatf),
                             warp: @escaping (Float, Float) -> Float, sway: SIMD3<Float> = .zero) -> (arrival: SIMD2<Float>, att: Float, time: Float)? {
        let b = AquariumSleeveBody(x: x, v: v, q: q, w: w)
        b.warp = warp
        let ghost = Sleeve(id: -1, track: Track(cover: nil, title: "", artist: ""), model: nil, body: b, samples: 0)
        ghost.target = tgt
        ghost.state = .falling
        ghost.sway = sway
        ghost.steerStart = 0
        let world = AquariumSleeveWorld(tank: tank, sand: { _, _ in -1000 }, hardscape: { _ in 1000 },
                                        flow: { [weak self] p in self?.scene?.flowField.flow(at: p, time: 0) ?? .zero }, dig: { _, _, _ in })
        let free = AquariumSleeveSolver(physics: physics)
        let p = physics
        var t: Float = 0, entry: Float = -1
        while t < 12 {
            free.step([b], world: world, time: t, steer: [{ [unowned self] body, time in self.steer(ghost, body, time) }])
            t += p.substep
            ghost.vLow += (b.v - ghost.vLow) * min(1, p.substep / 0.8)
            if entry < 0 && b.immersion > 0.01 { entry = t }
            if predictTrace && Int((t / p.substep).rounded()) % 60 == 0 {
                print(String(format: "      p t=%4.2f x=(%6.1f %5.1f %6.1f) v=(%6.1f %6.1f %6.1f) lean=%5.1f", t, b.x.x, b.x.y, b.x.z, b.v.x, b.v.y, b.v.z, asin(min(1, max(-1, b.up.y))) * 180 / Float.pi))
            }
            if b.x.y <= tgt.center.y + 0.5 {
                return (SIMD2(b.x.x, b.x.z), simd_length(AquariumSleeveDrop.rotationError(tgt.q, b.q)), t - max(0, entry))
            }
        }
        return nil
    }

    /// The rotation (world axis times angle, shortest way) that takes `q` to `target`.
    static func rotationError(_ target: simd_quatf, _ q: simd_quatf) -> SIMD3<Float> {
        var d = target * q.inverse
        if d.real < 0 { d = simd_quatf(ix: -d.imag.x, iy: -d.imag.y, iz: -d.imag.z, r: -d.real) }
        let ang = 2 * acos(min(1, d.real))
        let im = d.imag
        let l = simd_length(im)
        return l > 1e-6 ? im / l * ang : .zero
    }

    /// After each sub-step: the splash, the plume, landings, knocks, silt and grains.
    private func postStep(_ s: Sleeve, world: AquariumSleeveWorld) {
        let b = s.body
        let dt = physics.substep
        s.vLow += (b.v - s.vLow) * min(1, dt / 0.8)
        if trace && !b.asleep && Int((simTime / dt).rounded()) % 60 == 0 {
            let tgt = s.target?.center ?? .zero
            if let tq = s.target {
                let st = steer(s, b, simTime)
                let e = AquariumSleeveDrop.rotationError(tq.q, b.q)
                print(String(format: "      steer |T|=%.2e T.e=%.2f e=(%.2f %.2f %.2f)", simd_length(st.torque), simd_dot(st.torque, e) / max(1e-6, simd_length(st.torque) * simd_length(e)), e.x, e.y, e.z))
            }
            print(String(format: "    silt %d bubbles %d grains", siltPuffCount, bubbleCount))
            print(String(format: "    t=%5.2f %@ x=(%6.1f %5.1f %6.1f) v=(%6.1f %6.1f %6.1f) |w|=%4.2f lean=%5.1f nz=%5.2f upY=%5.2f imm=%.2f tgt=(%5.1f %4.1f %5.1f)",
                         simTime, "\(s.state)", b.x.x, b.x.y, b.x.z, b.v.x, b.v.y, b.v.z, simd_length(b.w), leanDegrees(b), b.normal.z, b.up.y, b.immersion, tgt.x, tgt.y, tgt.z))
        }
        if s.state == .buried { return }
        let wl = tank.waterline
        // the surface: entry, the plume while it is crossing, the trailing cavity
        if !s.entered && b.immersion > 0.01 {
            s.entered = true
            s.entryTime = simTime
            let hit = crossing(b, waterline: wl)
            raise(.entry, at: SIMD3(hit.p.x, wl, hit.p.z), strength: 1.0)
            if let c = scene?.caustics {
                let speed = simd_length(b.v)
                // a clear break: three rings along the edge that hit, then the slap of the plate going under
                // and the collapse of its cavity send out two slower, longer rings (seen in the surface
                // mirror from below and in the caustics on everything)
                let a0 = 0.032 * min(1.6, max(0.6, speed / 70))
                for k in -1...1 {
                    let cpt = hit.p + hit.e * Float(k) * physics.half * 0.6
                    c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(cpt.x, cpt.z), t0: simTime + Float(abs(k)) * 0.05,
                                                             amp: a0, k: 2.2, speed: 22, decay: 2.0, width: 2.0))
                }
                c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(hit.p.x, hit.p.z), t0: simTime + 0.30, amp: a0 * 0.6, k: 1.5, speed: 26, decay: 2.8, width: 3.2))
                c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(hit.p.x, hit.p.z), t0: simTime + 0.75, amp: a0 * 0.4, k: 1.1, speed: 30, decay: 3.4, width: 4.0))
            }
            particles.emitSheet(host: sleeves.firstIndex { $0 === s } ?? 0, half: physics.half, halfThick: physics.thickness / 2, count: 900)
            // the burst of entrained air at the break: a broad spread of sizes, driven down a little way
            // with the plate, then rising; the fine ones linger for many seconds
            particles.emitPlume(at: SIMD3(hit.p.x, wl - 1.2, hit.p.z), along: hit.e, length: physics.side * 1.1,
                                velocity: SIMD3(b.v.x * 0.5, min(-20, b.v.y * 0.7), b.v.z * 0.5), count: 650)
        }
        if s.entered && !s.fullyIn {
            let hit = crossing(b, waterline: wl)
            let speed = simd_length(b.v)
            let n = Int(Float(rngCount(speed * dt * 26)))
            particles.emitPlume(at: SIMD3(hit.p.x, wl - 0.6, hit.p.z), along: hit.e, length: physics.side * 0.9, velocity: b.v, count: n)
            if b.immersion > 0.995 { s.fullyIn = true }
        }
        if s.fullyIn && s.state == .falling && simTime - s.entryTime < 0.9 {
            // the air cavity behind the trailing edge pinches off into a string of bubbles
            let trail = trailingEdge(b)
            let age = simTime - s.entryTime
            let n = rngCount(dt * 1300 * exp(-age / 0.35))
            particles.emitPlume(at: trail.p, along: trail.e, length: physics.side * 0.7, velocity: b.v * 0.6, count: n)
        }
        // contacts: the first touch of anything ends the free fall
        if (b.touchedSand || b.touchedSupport) && s.contactTime < 0 && s.state == .falling { s.contactTime = simTime }
        if b.touchedSand && b.touchedSupport && s.bracedTime < 0 && s.state == .falling { s.bracedTime = simTime }
        if b.touchedSand && s.landTime < 0 && (s.state == .falling || s.state == .knocked) {
            s.landTime = simTime
            let (pt, sp) = b.sandHits.max(by: { $0.1 < $1.1 }) ?? (b.x, 0)
            raise(.landing, at: pt, strength: min(0.8, 0.3 + sp / 40))
            landingBurst(s, speed: max(sp, simd_length(b.v)), world: world)
            if log { print(String(format: "  landed t=%.2f (fall %.2f s after entry) at (%.1f, %.1f, %.1f) speed %.1f cm/s", simTime, simTime - s.entryTime, pt.x, pt.y, pt.z, sp)) }
        }
        emitImpacts(s, world: world)
        b.sandHits.removeAll(keepingCapacity: true)
        // knock: a sleeping sleeve woken by the falling one
        for o in sleeves where o !== s && o.state == .resting && !o.body.asleep {
            o.state = .knocked
            o.steerStart = simTime
            o.landTime = -1
            o.contactTime = simTime
            o.target = flatPose(for: o, pushedBy: s)
            if let ft = o.target {
                // pivot about the bottom corner on the side it falls toward
                let b0 = o.body
                let side: Float = ft.center.x > b0.x.x ? 1 : -1
                let corner = b0.world(SIMD3(side * physics.half, -physics.half, 0))
                o.knockFall = (simTime, b0.x, b0.q, ft.center, ft.q, corner)
                b0.asleep = true; b0.v = .zero; b0.w = .zero
            }
            s.contactTime = simTime   // the newcomer gets a fresh hold once the way is clear
            o.spot = -1
            raise(.knock, at: o.body.x, strength: 0.5)
            solver.knockable.remove(ObjectIdentifier(s.body))
            if log { print(String(format: "  knocked sleeve %d at t=%.2f", o.id, simTime)) }
        }
        // settling
        if b.asleep {
            switch s.state {
            case .falling:
                s.state = .resting; s.settledTime = simTime
                if log { print(String(format: "  rests t=%.2f, lean %.1f deg, cover facing z %.2f", simTime, leanDegrees(b), b.normal.z)) }
            case .knocked where s.knockFall == nil:
                s.state = .flat; s.settledTime = simTime; s.flatTime = simTime
                raise(.flatten, at: b.x, strength: 0.25)
                if log { print(String(format: "  flat t=%.2f, normal y %.2f", simTime, b.normal.y)) }
            default: break
            }
        }
        // burial of a flat sleeve: silt from the cloud plus the slow rain of mulm; it sinks a few mm
        if s.state == .flat {
            let age = simTime - s.flatTime
            s.siltAmount = min(1.05, s.deposit + age / burialTime)
            let sink = physics.thickness * 0.9 * aqSmoothstep(0.3, 1.0, s.siltAmount)
            b.x.y -= sink - s.sunk
            s.sunk = sink
            if s.siltAmount >= 1.04 {
                s.state = .buried
                raise(.buried, at: b.x, strength: 0)
                if log { print(String(format: "  buried and removed t=%.2f", simTime)) }
            }
        } else if s.state == .resting {
            s.siltAmount = min(0.35, s.deposit)
        }
    }

    private func rngCount(_ x0: Float) -> Int {
        guard x0.isFinite, x0 > 0 else { return 0 }
        let x = min(x0, 60)
        let n = floor(x)
        return Int(n) + (rng.unit() < x - n ? 1 : 0)
    }

    /// Where the plate crosses the waterline: a point on the crossing line and its direction.
    private func crossing(_ b: AquariumSleeveBody, waterline: Float) -> (p: SIMD3<Float>, e: SIMD3<Float>) {
        let n = b.normal
        var u = SIMD3<Float>(0, 1, 0) - n.y * n
        if simd_length(u) < 1e-3 { u = b.up }
        u = simd_normalize(u)
        let s = u.y > 1e-3 ? (waterline - b.x.y) / u.y : 0
        let sc = max(-physics.half, min(physics.half, s))
        let e = simd_normalize(simd_cross(n, u) + SIMD3(1e-4, 0, 0))
        return (b.x + u * sc, e)
    }

    private func trailingEdge(_ b: AquariumSleeveBody) -> (p: SIMD3<Float>, e: SIMD3<Float>) {
        // the edge farthest back along the motion
        let v = simd_length(b.v) > 1 ? simd_normalize(b.v) : SIMD3<Float>(0, -1, 0)
        let cands: [(SIMD3<Float>, SIMD3<Float>)] = [(b.up, b.right), (-b.up, b.right), (b.right, b.up), (-b.right, b.up)]
        let best = cands.min { simd_dot($0.0, v) < simd_dot($1.0, v) }!
        return (b.x + best.0 * physics.half, best.1)
    }

    /// The impact: the plate drives the water under and beside it out along the bed on both sides of the
    /// edge that hit, a sheet of fine sediment rolling outward (a small turbidity current) with a puff
    /// thrown up behind it; sand grains and bits of detritus kick up and fall straight back.
    private func landingBurst(_ s: Sleeve, speed: Float, world: AquariumSleeveWorld) {
        let b = s.body
        let a = physics.half
        // the lowest edge
        let edges: [(SIMD3<Float>, SIMD3<Float>)] = [(SIMD3(-a, -a, 0), SIMD3(a, -a, 0)), (SIMD3(-a, a, 0), SIMD3(a, a, 0)),
                                                     (SIMD3(-a, -a, 0), SIMD3(-a, a, 0)), (SIMD3(a, -a, 0), SIMD3(a, a, 0))]
        let low = edges.min { (b.world($0.0).y + b.world($0.1).y) < (b.world($1.0).y + b.world($1.1).y) }!
        let p0 = b.world(low.0), p1 = b.world(low.1)
        let flat = abs(b.normal.y) > 0.75
        var out = SIMD3<Float>(b.normal.x, 0, b.normal.z)
        out = simd_length(out) > 0.1 ? simd_normalize(out) : SIMD3(0, 0, 1)
        let k = min(1.6, max(0.5, speed / 18))
        // a fast, low front of fine sediment rolling out along the bed on both sides of the edge (a small
        // turbidity current), fewer, flatter puffs than a cloud; the taller billow comes up behind it a
        // moment later, as the front slows and turns over
        let n = Int(26 * k)
        for i in 0..<n {
            let t = (Float(i) + rng.unit()) / Float(n)
            var p = p0 + (p1 - p0) * t
            p.y = world.sand(p.x, p.z) + 0.8
            let side: Float = flat ? (rng.unit() < 0.5 ? 1 : -1) : (rng.unit() < 0.62 ? 1 : -1)
            var dir = out * side
            let along = simd_normalize(p1 - p0)
            dir += along * rng.gauss() * 0.3
            dir.y = 0; dir = simd_normalize(dir)
            let v = dir * rng.range(22, 42) * k + SIMD3(0, rng.range(0.2, 1.2) * k, 0)
            silt.emit(at: p + dir * 1.0 - SIMD3(0, 0.3, 0), velocity: v, radius: rng.range(3.2, 4.4), mass: rng.range(0.8, 1.3) * k)
        }
        // the slower, taller puff that rises off the impact line and hangs
        for _ in 0..<Int(8 * k) {
            let t = rng.unit()
            var p = p0 + (p1 - p0) * t
            let side: Float = rng.unit() < 0.5 ? 1 : -1
            p += out * side * rng.range(4, 10)
            p.y = world.sand(p.x, p.z) + 1.2
            silt.emit(at: p, velocity: SIMD3(rng.gauss() * 2, rng.range(3, 6) * k, rng.gauss() * 2) + out * side * 4,
                      radius: rng.range(3.5, 5), mass: rng.range(1.0, 1.7) * k, delay: rng.range(0.3, 0.8))
        }
        for _ in 0..<6 {
            let t = rng.unit()
            let p = p0 + (p1 - p0) * t
            particles.emitGrains(at: SIMD3(p.x, world.sand(p.x, p.z), p.z), out: out * (rng.unit() < 0.5 ? 1 : -1), speed: 14 * k, count: rngCount(4 * k))
        }
    }

    /// Silt, grains and the squeeze jets where the plate meets the bed.
    private func emitImpacts(_ s: Sleeve, world: AquariumSleeveWorld) {
        let b = s.body
        let dt = physics.substep
        for i in s.hitCooldown.indices where s.hitCooldown[i] > 0 { s.hitCooldown[i] -= dt }
        var centroid = SIMD3<Float>(repeating: 0); var wsum: Float = 0
        for (pt, sp) in b.sandHits { centroid += pt * sp; wsum += sp }
        if wsum > 0 { centroid /= wsum }
        for (k, hit) in b.sandHits.enumerated() {
            let (pt, sp) = hit
            guard sp > 2.0 else { continue }
            let slot = k % s.hitCooldown.count
            if s.hitCooldown[slot] > 0 { continue }
            s.hitCooldown[slot] = 0.06
            // the water driven out of the gap and the plate's wake rolling against the bed: outward
            // along the bottom, perpendicular to the plate where it meets the bed
            var out = SIMD3<Float>(b.normal.x, 0, b.normal.z)
            if simd_length(out) < 0.2 { out = SIMD3(pt.x - b.x.x, 0, pt.z - b.x.z) }
            out = simd_length(out) > 1e-3 ? simd_normalize(out) : SIMD3(1, 0, 0)
            let sides: [Float] = abs(b.normal.y) > 0.7 ? [1] : [1, -1]
            for sgn in sides where rng.unit() < min(1, sp / 25) * 0.55 {
                let dir = out * sgn
                let lateral = simd_normalize(simd_cross(SIMD3(0, 1, 0), dir) + SIMD3(1e-4, 0, 0)) * rng.gauss() * 0.35
                let speed = min(38, sp * rng.range(0.8, 1.6))
                let v = (dir + lateral) * speed + SIMD3(0, rng.range(1.5, 6) * min(1.5, sp / 15), 0)
                silt.emit(at: pt + SIMD3(0, 0.6, 0) + dir * 0.8, velocity: v, radius: rng.range(1.2, 2.4), mass: min(1.4, 0.35 + sp / 30))
            }
            if sp > 3 { particles.emitGrains(at: pt, out: out, speed: min(40, sp * 1.4), count: rngCount(min(10, sp / 3))) }
        }
        // squeeze: a plate settling face-down onto the bed blows a ring of silt out from under it
        let n = b.normal
        if abs(n.y) > 0.75 && !b.asleep {
            let gap = b.x.y - world.sand(b.x.x, b.x.z) - physics.thickness / 2
            let vn = -b.v.y
            s.squeezeClock -= dt
            if gap < 4 && vn > 1.5 && s.squeezeClock <= 0 {
                s.squeezeClock = 0.05
                let jet = min(42, vn * physics.half / max(gap, 0.6) * 0.18)
                for _ in 0..<3 {
                    let a = rng.range(0, 2 * Float.pi)
                    let dir = SIMD3<Float>(cos(a), 0, sin(a))
                    let rim = b.x + dir * physics.half * 1.02
                    let y = world.sand(rim.x, rim.z)
                    silt.emit(at: SIMD3(rim.x, y + 0.8, rim.z), velocity: dir * jet * rng.range(0.7, 1.2) + SIMD3(0, rng.range(1, 4), 0),
                              radius: rng.range(1.3, 2.2), mass: min(1.2, 0.3 + jet / 35))
                    if jet > 6 { particles.emitGrains(at: SIMD3(rim.x, y, rim.z), out: dir, speed: jet * 0.6, count: rngCount(2)) }
                }
            }
        }
    }

    /// Silt settling out of the cloud onto a sleeve lying flat (or onto the lower edge of a leaning one).
    private func depositOnSleeves(dt: Float) {
        for s in sleeves where s.state == .flat || s.state == .resting || s.state == .knocked {
            var acc: Float = 0
            for q in silt.puffs {
                let d = simd_length(SIMD2(q.p.x - s.body.x.x, q.p.z - s.body.x.z))
                if d < physics.half + q.R { acc += q.mass / q.settle * exp(-max(0, d - physics.half) / q.R) }
            }
            s.deposit = min(0.45, s.deposit + acc * dt * (s.state == .resting ? 0.008 : 0.02))
        }
    }

    /// The knocked sleeve going over: an accelerating fall (as a toppling plate does) about its lower
    /// corner, a small bounce on the sand, then it lies still (asleep) and the burial starts.
    private func animateKnock(_ s: Sleeve) {
        guard let k = s.knockFall else { return }
        let b = s.body
        let dur: Float = 1.25
        let u = (simTime - k.t0) / dur
        let e: Float
        if u < 1 { e = u * u * (1.6 - 0.6 * u) } else { e = 1 + 0.04 * sin(min(1, (u - 1) / 0.25) * .pi) * max(0, 1 - (u - 1) / 0.25) }
        let ee = min(e, 1.04)
        let dq = k.qf * k.q0.inverse
        let rot = simd_slerp(simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), dq, min(ee, 1))
        var c = k.pivot + rot.act(k.c0 - k.pivot)
        // where the pure pivot would put it versus where it must lie: blend the difference in
        let endPivot = k.pivot + dq.act(k.c0 - k.pivot)
        c += (k.cf - endPivot) * aqSmoothstep(0, 1, min(ee, 1))
        if ee > 1 { c.y += (ee - 1) * 6 }
        b.x = c
        b.q = rot * k.q0
        b.v = .zero; b.w = .zero
        b.asleep = true
        if u >= 1.3 {
            s.knockFall = nil
            b.x = k.cf; b.q = k.qf
            raise(.landing, at: k.cf, strength: 0.3)
            landingBurst(s, speed: 22, world: AquariumSleeveWorld(tank: tank, sand: { [baseSand, dents] x, z in baseSand.height(x, z) + dents.offset(x: x, z: z) },
                                                                   hardscape: { [weak self] p in self?.groundDistance(p) ?? 1e3 },
                                                                   flow: { _ in .zero }, dig: { [dents] x, z, d in dents.dig(x: x, z: z, depth: d) }))
        }
    }

    /// Where a knocked sleeve ends: struck on its upper corner by the newcomer, it tips sideways over its
    /// lower side edge (it cannot fall back through the support, and there is rarely a sleeve's length of
    /// sand between the support and the front glass) and lands on its back in the open sand beside.
    private func flatPose(for o: Sleeve, pushedBy s: Sleeve) -> (center: SIMD3<Float>, q: simd_quatf) {
        // try both sides; take the one that stays clear of the hardscape nearest the front (in view)
        var best: (score: Float, c: SIMD3<Float>, side: Float)?
        for side: Float in [o.body.x.x > 0 ? -1 : 1, o.body.x.x > 0 ? 1 : -1] {
            var c = o.body.x + SIMD3(side * physics.side * 0.85, 0, -physics.half * 0.35)
            c.x = max(-tank.width / 2 + physics.half + 1.5, min(tank.width / 2 - physics.half - 1.5, c.x))
            c.z = max(-tank.depth + physics.half + 1.5, min(-physics.half - 1.5, c.z))
            var clear = false
            for _ in 0..<14 {
                clear = true
                for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1), (0, 0), (1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let p = c + SIMD3(u * physics.half, 0, v * physics.half)
                    if (ground?.distance(to: SIMD3(p.x, baseSand.height(p.x, p.z) + 0.5, p.z)) ?? 10) < 1.0 { clear = false }
                }
                if clear { break }
                c.x += side * 2.0
                c.x = max(-tank.width / 2 + physics.half + 1.5, min(tank.width / 2 - physics.half - 1.5, c.x))
                c.z = max(-tank.depth + physics.half + 1.5, c.z - 1.2)
            }
            let score = (clear ? 0 : 100) - c.z + abs(c.x - o.body.x.x) * 0.1
            if best == nil || score < best!.score { best = (score, c, side) }
        }
        var c = best!.c
        c.y = baseSand.height(c.x, c.z) + physics.thickness / 2 + 0.15
        return (c, AquariumSleevePose.flat(yaw: best!.side * rng.range(0.15, 0.45)))
    }


    private func leanDegrees(_ b: AquariumSleeveBody) -> Float { asin(min(1, max(-1, b.up.y))) * 180 / Float.pi }

    private func raise(_ kind: Event.Kind, at p: SIMD3<Float>, strength: Float) {
        events.append(Event(kind: kind, time: simTime, position: p, strength: strength))
        if strength > 0 { scene?.disturb(AquariumDisturbance(position: p, strength: strength, time: TimeInterval(simTime))) }
        if log { print(String(format: "  event %@ t=%.2f at (%.1f, %.1f, %.1f) strength %.2f", kind.rawValue, simTime, p.x, p.y, p.z, strength)) }
    }

    /// One-line summary of each sleeve, for checks: state, fall time, lean, where it rests.
    public func summary() -> [String] {
        sleeves.map { s in
            let b = s.body
            return String(format: "sleeve %d %@ state=%@ entry=%.2f land=%.2f fall=%.2fs settled=%.2f lean=%.1f normalZ=%.2f up=(%.2f,%.2f,%.2f) pos=(%.1f,%.1f,%.1f)",
                          s.id, s.arrival.rawValue, "\(s.state)", s.entryTime, s.landTime, s.landTime - s.entryTime, s.settledTime,
                          leanDegrees(b), b.normal.z, b.up.x, b.up.y, b.up.z, b.x.x, b.x.y, b.x.z)
        }
    }
}

/// A cached height field (bilinear) of a costly height function, for the contacts.
final class AquariumHeightGrid {
    let x0: Float, z0: Float, step: Float
    let W: Int, H: Int
    private var h: [Float]

    init(tank: AquariumTankSpec, step: Float, f: (Float, Float) -> Float) {
        self.step = step
        x0 = -tank.width / 2; z0 = -tank.depth
        W = Int(tank.width / step) + 1; H = Int(tank.depth / step) + 1
        h = [Float](repeating: 0, count: W * H)
        for j in 0..<H { for i in 0..<W { h[j * W + i] = f(x0 + Float(i) * step, z0 + Float(j) * step) } }
    }

    func height(_ x: Float, _ z: Float) -> Float {
        let fx = max(0, min(Float(W - 1) - 1e-3, (x - x0) / step)), fz = max(0, min(Float(H - 1) - 1e-3, (z - z0) / step))
        let i = Int(fx), j = Int(fz)
        let tx = fx - Float(i), tz = fz - Float(j)
        let a = h[j * W + i], b = h[j * W + i + 1], c = h[(j + 1) * W + i], d = h[(j + 1) * W + i + 1]
        return (a + (b - a) * tx) * (1 - tz) + (c + (d - c) * tx) * tz
    }
}

/// Dents and rims pressed into the sand, and the film of silt that settles out of the cloud: a grid over
/// the floor (true cm), mirrored to a texture the bed's geometry and surface modifiers read.
final class AquariumSandDents {
    let x0: Float, z0: Float
    let step: Float = 0.25
    let W: Int, H: Int
    private var h: [Float]
    private var dep: [Float]
    private var dirty = false
    private var depositDirty = false
    private var uploads = 0
    let texture: MTLTexture?

    init(tank: AquariumTankSpec, device: MTLDevice?) {
        x0 = -tank.width / 2; z0 = -tank.depth
        W = Int(tank.width / step) + 1; H = Int(tank.depth / step) + 1
        h = [Float](repeating: 0, count: W * H)
        dep = [Float](repeating: 0, count: W * H)
        if let d = device {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: W, height: H, mipmapped: false)
            td.usage = .shaderRead
            #if os(macOS)
            td.storageMode = .managed
            #else
            td.storageMode = .shared
            #endif
            texture = d.makeTexture(descriptor: td)
        } else { texture = nil }
        dirty = true
    }

    func offset(x: Float, z: Float) -> Float {
        let fx = (x - x0) / step, fz = (z - z0) / step
        if fx < 0 || fz < 0 || fx >= Float(W - 1) || fz >= Float(H - 1) { return 0 }
        let i = Int(fx), j = Int(fz)
        let tx = fx - Float(i), tz = fz - Float(j)
        let a = h[j * W + i], b = h[j * W + i + 1], c = h[(j + 1) * W + i], d = h[(j + 1) * W + i + 1]
        return (a + (b - a) * tx) * (1 - tz) + (c + (d - c) * tx) * tz
    }

    /// Press the bed down by `depth` at (x, z) in a soft dent about a centimetre across; the displaced
    /// sand heaps into a low rim around it (volume kept, roughly).
    func dig(x: Float, z: Float, depth: Float) {
        guard depth > 0 else { return }
        let r: Float = 0.9, rimR: Float = 2.0
        let ci = Int((x - x0) / step), cj = Int((z - z0) / step)
        let n = Int(rimR * 1.6 / step)
        let j0 = max(0, cj - n), j1 = min(H - 1, cj + n), i0 = max(0, ci - n), i1 = min(W - 1, ci + n)
        guard j0 <= j1, i0 <= i1 else { return }
        for j in j0...j1 { for i in i0...i1 {
            let dx = x0 + Float(i) * step - x, dz = z0 + Float(j) * step - z
            let d2 = dx * dx + dz * dz
            let dent = -depth * exp(-d2 / (r * r))
            let rim = depth * 0.42 * exp(-pow((sqrt(d2) - rimR) / 0.7, 2))
            let k = j * W + i
            h[k] = max(-1.0, min(0.45, h[k] + dent + rim))
        } }
        dirty = true
    }

    func deposit(x: Float, z: Float, amount: Float, radius: Float) {
        guard amount > 0 else { return }
        let ci = Int((x - x0) / step), cj = Int((z - z0) / step)
        let n = min(60, Int(radius * 1.5 / step))
        let norm = amount / max(0.5, radius * radius)
        let j0 = max(0, cj - n), j1 = min(H - 1, cj + n), i0 = max(0, ci - n), i1 = min(W - 1, ci + n)
        guard j0 <= j1, i0 <= i1 else { return }
        for j in j0...j1 { for i in i0...i1 {
            let dx = x0 + Float(i) * step - x, dz = z0 + Float(j) * step - z
            let k = j * W + i
            dep[k] = min(1, dep[k] + norm * exp(-(dx * dx + dz * dz) / (radius * radius)) * 6)
        } }
        depositDirty = true
    }

    /// Hook the bed's material: geometry follows the dents, surface darkens turned sand and shows the film.
    func install(on sand: AquariumSand) {
        guard let bed = sand.node.childNode(withName: "sand.bed", recursively: false), let m = bed.geometry?.firstMaterial, let t = texture else { return }
        var mods = m.shaderModifiers ?? [:]
        mods[.geometry] = AQSleeveShaders.sandGeometry
        mods[.surface] = AQSleeveShaders.sandSurface
        m.shaderModifiers = mods
        let prop = SCNMaterialProperty(contents: t)
        let rect = SCNVector4(SIMD4<Float>(x0 - step / 2, z0 - step / 2, 1 / (Float(W) * step), 1 / (Float(H) * step)))
        m.setValue(prop, forKey: "sl_dents")
        m.setValue(NSValue(scnVector4: rect), forKey: "sl_dentRect")
        m.setValue(NSNumber(value: step), forKey: "sl_dentStep")
        m.setValue(SCNMaterialProperty(contents: t), forKey: "sl_dents2")
        m.setValue(NSValue(scnVector4: rect), forKey: "sl_dentRect2")
        upload()
    }

    func upload() {
        uploads += 1
        guard let t = texture, dirty || (depositDirty && uploads % 15 == 0) else { return }   // the film builds slowly
        var px = [Float](repeating: 0, count: W * H * 2)
        for k in 0..<(W * H) { px[k * 2] = h[k]; px[k * 2 + 1] = dep[k] }
        px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: W * 8) }
        dirty = false; depositDirty = false
    }
}
