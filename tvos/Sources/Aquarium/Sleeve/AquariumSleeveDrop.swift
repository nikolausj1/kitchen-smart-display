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
        /// Strikes the front-most standing sleeve, which slides aside and down to rest propped low against
        /// the hardscape (cover up, tilted to the viewer); the newcomer leans where it stood.
        case knock
        /// Edge-first dive: the plate falls steep and corner-first, plants the corner in the sand (a dent and
        /// a spurt of silt), then rocks over onto its bottom edge and settles back against its support.
        case dive
        /// A long falling-leaf swoop: let go well off to one side, it swings across the tank in wide arcs and
        /// ends leaning.
        case glide
        /// Let go cover-down: it turns over on the way down (a slow half roll as it sinks) and lands leaning.
        case tumble
        /// Comes down through the driftwood to lean at the foot of its fork (layouts with a fork spot).
        /// Forced only: the way down passes close to branches and it is not drawn by the hash.
        case fork
    }

    /// Arrivals left out of the random mix per layout: the ones that did not come to rest readable on 9 of 10
    /// seeds in `--sleeve-check` at the default 41 cm sleeve (round 2 integration; see the README). They
    /// still run when forced (`drop(_:at:arrival:)`).
    /// Measured 2026-11-11 (10 seeds per cell; stack is still used as the fallback when no lean spot is free).
    public static var excludedArrivals: [AquariumLayoutChoice: Set<Arrival>] = [
        .a: [.dive, .glide, .stack],
        .c: [.dive, .stack],
        .d: [.tumble, .stack],
        .e: [.dive, .stack],
    ]

    /// How a sleeve flies on the way down (set from the arrival).
    struct FallStyle {
        /// Falling-leaf swing: amplitude (rad) and period (s) ranges.
        var swayAmp: ClosedRange<Float> = 0.28...0.42
        var swayPeriod: ClosedRange<Float> = 1.4...2.0
        /// Release pitch range (rad from horizontal) and roll range about the normal.
        var pitch: ClosedRange<Float> = 0.45...1.2
        var roll: ClosedRange<Float> = -0.4...0.4
        /// Held roll about the normal until touchdown (corner first), and the steepest the glide may go.
        var cornerRoll: Float = 0
        var minGlide: Float = 40 * .pi / 180
        /// Release this far to the side of the spot (cm), and the cap on the guided mean drift (cm/s).
        var sideOffset: Float = 0
        var driftCap: Float = 10
        var flipChance: Float = 0.15

        static func of(_ a: Arrival) -> FallStyle {
            var f = FallStyle()
            switch a {
            case .dive:
                f.swayAmp = 0.05...0.10; f.pitch = 1.25...1.42; f.roll = -0.1...0.1
                f.cornerRoll = 0.15; f.minGlide = 66 * .pi / 180; f.flipChance = 0
            case .tumble:
                f.swayAmp = 0.2...0.3; f.pitch = 0.3...0.6; f.flipChance = 1
            case .glide:
                f.swayAmp = 0.55...0.72; f.swayPeriod = 2.3...2.9; f.pitch = 0.35...0.6
                f.sideOffset = 30; f.driftCap = 26; f.flipChance = 0
            default: break
            }
            return f
        }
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
    /// AQ_SLEEVE_PROF=1: CPU time spent in the solver, bubbles and grains, silt, and deposits (ms, summed).
    let prof = ProcessInfo.processInfo.environment["AQ_SLEEVE_PROF"] != nil
    public private(set) var profTimes = [Double](repeating: 0, count: 5)
    var debugHidden = ProcessInfo.processInfo.environment["AQ_SLEEVE_HIDDEN"] != nil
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
    private var siltCopies: [SCNNode] = []
    private let seed: UInt64
    /// Live rendering (the app, `AquariumScene.live`): the art, mesh and sticker of a new sleeve are built and
    /// its drop planned on a background queue, and the sleeve is handed to the update when ready, so the
    /// update never blocks on them (the drop starts a fraction of a second to a second after its time).
    /// Offline (the render tool, default) all of it runs in the update, synchronously and deterministically.
    public var asynchronous = false
    private let prepQueue = DispatchQueue(label: "aquarium.sleeve.prep", qos: .userInitiated)
    private let prepLock = NSLock()
    /// Live: a sleeve lying under the sand for the first seconds, so the sleeve's materials are compiled when
    /// the scene is prepared and warmed (by the view and by each mirror pass), not when the first song drops.
    private var primerModel: AquariumSleeveModel?

    /// What a plan reads of the running drop: the sleeves (the live ones, or copies for a plan made off the
    /// render thread), its own random stream, the spots banned while it plans.
    final class PlanContext {
        let sleeves: [Sleeve]
        var rng: AquariumRandom
        var banned = Set<Int>()
        init(sleeves: [Sleeve], rng: AquariumRandom) { self.sleeves = sleeves; self.rng = rng }
        var visible: [Sleeve] { sleeves.filter { $0.state != .buried } }
        func occupants(_ spot: Int) -> [Sleeve] { visible.filter { $0.spot == spot && ($0.state == .resting || $0.state == .falling) } }
    }

    final class Sleeve {
        let id: Int
        let track: Track
        var model: AquariumSleeveModel?
        let body: AquariumSleeveBody
        var arrival: Arrival = .lean
        enum State { case falling, resting, knocked, propped, flat, buried }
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
        /// Burial: the way it sinks (down its own plane, so a sleeve still leaning on a stone never cuts into
        /// it; straight down when it lies flat), how far until its highest point is under the sand, and where
        /// it started.
        var sinkDir = SIMD3<Float>(0, -1, 0)
        var sinkNeed: Float = 0
        var sinkFrom = SIMD3<Float>(repeating: 0)
        var bracedTime: Float = -1
        /// The plan had to settle for a pose that is not fully readable, or a different arrival.
        var fallback = false
        var style = FallStyle()
        /// Knock: the standing sleeve this one strikes, and where that one will end (propped low, aside).
        weak var knockVictim: Sleeve?
        var propTarget: (center: SIMD3<Float>, q: simd_quatf)?
        /// An old sleeve this one's landing retires (lies it down to be buried), keeping three in view.
        weak var retire: Sleeve?
        /// Held roll about the normal while falling (radians, signed).
        var cornerRoll: Float = 0
        var wetShown: Float = -1
        /// Falling-leaf swing: amplitude (rad), period (s), phase.
        var sway = SIMD3<Float>(0.3, 1.7, 0)
        /// Knocked: where it is going (propped low beside its old spot, or flat to be buried).
        enum KnockGoal { case propped, flat }
        var knockGoal = KnockGoal.flat
        /// Live (asynchronous) preparation: the art is built and the plan made off the render thread.
        enum Prep { case none, building, built, planning, planned, failed }
        var prep = Prep.none
        var planRequested = false
        var placeOnly = false
        init(id: Int, track: Track, model: AquariumSleeveModel?, body: AquariumSleeveBody, samples: Int) {
            self.id = id; self.track = track; self.model = model; self.body = body
            hitCooldown = [Float](repeating: 0, count: samples)
        }
    }

    /// `buildVisuals: false` runs the physics only (fast checks of falls and landings). `physics` nil builds
    /// the sleeves at the size the scene's spots were resolved for (`AquariumOptions.sleeveScale`).
    public init(scene: AquariumScene, seed: UInt64 = 1, physics: AquariumSleevePhysics? = nil, buildVisuals: Bool = true) {
        let physics = physics ?? AquariumSleevePhysics(scale: scene.options.sleeveScale)
        if abs(physics.scale - scene.options.sleeveScale) > 1e-3 {
            print(String(format: "Aquarium: WARNING sleeve scale %.2f, but the scene's spots and clear zones were resolved for %.2f (set AquariumOptions.sleeveScale)", physics.scale, scene.options.sleeveScale))
        }
        self.scene = scene
        self.tank = scene.tank
        self.physics = physics
        self.buildVisuals = buildVisuals
        self.seed = seed
        asynchronous = scene.live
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
        let copies = Int(ProcessInfo.processInfo.environment["AQ_SILT_X"] ?? "1") ?? 1
        for _ in 1..<max(1, copies) {
            let c = SCNNode(); c.renderingOrder = silt.node.renderingOrder; c.castsShadow = false
            siltCopies.append(c); node.addChildNode(c)
        }
        // the effects are not reflected (cost); the sleeves are (AquariumScene.attach marks them)
        let sand = scene.sand
        sand.heightOffset = { [dents] x, z in dents.offset(x: x, z: z) }
        dents.install(on: sand)
        let k = scene.lighting.key.intensity / 1000
        fx.uniforms.key = SIMD4(1.0 * Float(k), 0.975 * Float(k), 0.94 * Float(k), 0)
        // the one-time scan for extra lean spots runs here, at scene build, not at the first drop
        _ = spots
        if asynchronous && buildVisuals {
            let m = AquariumSleeveModel(cover: nil, title: "Aquarium", artist: "", physics: physics, seed: 1, scene: scene)
            m.node.simdPosition = SIMD3(0, scene.sandHeight(x: 0, z: -30) - 2, -30)
            m.node.simdOrientation = AquariumSleevePose.flat(yaw: 0)
            node.addChildNode(m.node)
            scene.markSleeve(m.node)
            primerModel = m
        }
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

    /// Place `track` already resting (first appearance: no drop). Live, it appears once its art is built.
    public func place(_ track: Track) {
        let s = makeSleeve(track)
        if asynchronous {
            s.placeOnly = true
            pending.insert((simTime, s), at: 0)
            return
        }
        let ctx = PlanContext(sleeves: sleeves, rng: rng)
        let ok = planPlace(s, ctx: ctx)
        rng = ctx.rng
        if ok { launchPlaced(s) }
    }

    private func planPlace(_ s: Sleeve, ctx: PlanContext) -> Bool {
        var plan = planLean(ctx: ctx, for: s, preferFree: true)
        if plan == nil, let sp = ctx.visible.filter({ $0.state == .resting && $0.spot >= 0 }).map(\.spot).first,
           let pose = planStack(ctx: ctx, for: s, spot: sp) { plan = (sp, pose) }
        guard let (spot, pose) = plan else { return false }
        s.spot = spot
        s.target = pose
        return true
    }

    private func launchPlaced(_ s: Sleeve) {
        guard let pose = s.target else { return }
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
        if let pm = primerModel, t > 3 { pm.node.removeFromParentNode(); primerModel = nil }
        // the silt stays out of the mirror passes (cost; attaching the component marked it reflected)
        if silt.node.categoryBitMask != 1 { silt.node.categoryBitMask = 1; siltCopies.forEach { $0.categoryBitMask = 1 } }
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
            entering: while let first = pending.first, first.time <= simTime {
                let s = first.sleeve
                if !asynchronous {
                    pending.removeFirst()
                    begin(s)
                    continue
                }
                prepLock.lock(); let st = s.prep; prepLock.unlock()
                switch st {
                case .planned:
                    pending.removeFirst()
                    if s.placeOnly { launchPlaced(s) } else { launch(s) }
                case .failed:
                    pending.removeFirst()
                default:
                    if !s.planRequested { requestPlan(s) }
                    break entering
                }
            }
            let live = sleeves.filter { $0.state != .buried }
            let pt0 = prof ? DispatchTime.now().uptimeNanoseconds : 0
            // (a sleeve being buried moves on its own, down into the bed: no contacts for it)
            let solid = live.filter { $0.state != .flat }
            if solid.contains(where: { !$0.body.asleep }) {
                let steers: [AquariumSleeveSteer?] = solid.map { s in { [unowned self] b, time in self.steer(s, b, time) } }
                solver.step(solid.map(\.body), world: world, time: simTime, steer: steers)
            }
            if prof { profTimes[0] += Double(DispatchTime.now().uptimeNanoseconds - pt0) * 1e-6 }
            for s in live { postStep(s, world: world) }
            particleClock += dt
            let pdt: Float = 1.0 / 120
            if particleClock >= pdt {
                particleClock -= pdt
                let hosts: [AquariumSleeveBody?] = sleeves.map { $0.state == .buried ? nil : $0.body }
                let p1 = prof ? DispatchTime.now().uptimeNanoseconds : 0
                particles.step(dt: pdt, flow: world.flow, sand: world.sand, hosts: hosts, half: physics.half, halfThick: physics.thickness / 2)
                let p2 = prof ? DispatchTime.now().uptimeNanoseconds : 0
                silt.step(dt: pdt, time: simTime, flow: world.flow, sand: world.sand) { [dents] x, z, m, r in dents.deposit(x: x, z: z, amount: m * 0.05, radius: r) }
                let p3 = prof ? DispatchTime.now().uptimeNanoseconds : 0
                depositOnSleeves(dt: pdt)
                if prof {
                    let p4 = DispatchTime.now().uptimeNanoseconds
                    profTimes[1] += Double(p2 - p1) * 1e-6; profTimes[2] += Double(p3 - p2) * 1e-6; profTimes[3] += Double(p4 - p3) * 1e-6
                }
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
        // the plants bend away from every sleeve in the water: five pushers over the plate (centre and the
        // middles of the four quarters), each reaching a little past its patch of board; a falling sleeve
        // carries its own velocity so leaves flick aside, a resting one holds them parted
        if let sc = scene {
            for s in sleeves where s.state != .buried && s.body.immersion > 0.05 {
                let b = s.body
                let q = physics.half * 0.5
                for l in [SIMD3<Float>(0, 0, 0), SIMD3(q, q, 0), SIMD3(-q, q, 0), SIMD3(q, -q, 0), SIMD3(-q, -q, 0)] {
                    let p = b.world(l)
                    sc.plantPushers.append(AquariumPlantPusher(position: p, radius: physics.half * 0.62 + 2,
                                                               velocity: b.asleep ? .zero : b.velocity(at: p)))
                }
            }
        }
        // visuals
        for s in sleeves {
            guard let m = s.model else { continue }
            if s.state == .buried { if m.node.parent != nil { m.node.removeFromParentNode() }; continue }
            m.node.simdPosition = s.body.x
            m.node.simdOrientation = s.body.q
            // (attaching the component to the scene marks it reflected, which also adds bit 0: undo that)
            if m.node.categoryBitMask != AquariumScene.sleeveCategory | AquariumScene.reflectedCategory { scene?.markSleeve(m.node) }
            m.setSilt(s.siltAmount, bottomWeighted: s.state == .resting || s.state == .propped)
            // soaking: none while dry, then over a minute or so (placed sleeves have been in a while)
            let wet: Float = !s.entered ? 0 : (s.entryTime < 0 ? 1 : (s.fullyIn ? aqSmoothstep(0, 70, t - s.entryTime) : 0))
            if abs(wet - s.wetShown) > 0.01 { m.setWet(wet); s.wetShown = wet }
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
            let g0 = prof ? DispatchTime.now().uptimeNanoseconds : 0
            particles.updateGeometry()
            silt.updateGeometry(sand: world.sand)
            // AQ_SILT_X=N (cost checks only): draw the silt N times, so its GPU cost stands out of the noise
            for c in siltCopies { c.geometry = silt.node.geometry }
            dents.upload()
            if prof { profTimes[4] += Double(DispatchTime.now().uptimeNanoseconds - g0) * 1e-6 }
        }
        fx.uniforms.key.w = t
        if let c = scene?.caustics { c.ripples.removeAll { t - $0.t0 > 8 } }
    }

    /// Silt puffs right now (for cost reports).
    public var siltPuffCount: Int { silt.particles.count }
    public var siltPeak: Int { silt.peak }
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

    /// The exact hardscape surface (twigs and rock tables), for checking solved poses.
    private func exactGroundDistance(_ p: SIMD3<Float>) -> Float {
        if let sc = ground as? AquariumScape { return min(sc.exactDistance(to: p), sc.contactDistance(to: p)) }
        return ground?.distance(to: p) ?? 1e3
    }

    /// Only used when the tank has no hardscape (`--bare`).
    private lazy var bareGround = AquariumOpenSandGround()

    /// The hardscape's authored spots, then the ones found by scanning it (built once, on first use).
    private var spots: [AquariumLandingSpot] {
        if let c = spotCache { return c }
        let authored = ground?.landingSpots ?? []
        let all = authored + discoverSpots(avoiding: authored)
        spotCache = all
        return all
    }
    private var spotCache: [AquariumLandingSpot]?

    /// Lean spots found by scanning the front of the hardscape: a sleeve stood on the sand at bases across
    /// the tank (three facings each) and tipped back until it touches; kept where it rests between 64 and 80
    /// degrees, the cover is readable and the way down from the surface is clear. The authored spots are
    /// tried first; these make any layout work with any sleeve size (the authored ones were resolved for a
    /// real 31.4 cm sleeve). Spots closer than half a sleeve to an earlier one are dropped.
    private func discoverSpots(avoiding authored: [AquariumLandingSpot]) -> [AquariumLandingSpot] {
        guard let g = ground, !(g is AquariumOpenSandGround) else { return [] }
        let t0 = Date()
        var found: [(score: Float, spot: AquariumLandingSpot)] = []
        var stats = [Int](repeating: 0, count: 5)
        let sand: (Float, Float) -> Float = { [baseSand] x, z in baseSand.height(x, z) }
        let support: (SIMD3<Float>) -> Float = { [weak self] p in self?.groundDistance(p) ?? 1e3 }
        let xMax = tank.width / 2 - physics.half - 2
        var x = -xMax
        while x <= xMax {
            for yaw: Float in [-0.25, 0, 0.25] {
                let lean: Float = 72 * .pi / 180
                let base = SIMD3<Float>(x, 0, -physics.half * 0.9)
                guard let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: physics.half * 0.8, physics: physics, sand: sand, support: support,
                                                                 exact: { [weak self] p in self?.exactGroundDistance(p) ?? 1e3 }) else { continue }
                stats[0] += 1
                guard insideTank(r.center, r.q) else { continue }
                stats[1] += 1
                let hid = coverHiddenReason(center: r.center, q: r.q)
                if hid == 1 { stats[4] += 1 }
                guard hid == 0 else { continue }
                stats[2] += 1
                let corridor = corridorClearance(center: r.center, q: r.q)
                guard corridor >= 1.5 else { continue }
                stats[3] += 1
                // where it touches: the support point nearest the plate's back
                var touch = r.center, dmin: Float = 1e3
                for j in 2...10 { for i in 0...8 {
                    let l = SIMD3<Float>(-physics.half + 1 + (physics.side - 2) * Float(i) / 8, -physics.half + (physics.side - 1) * Float(j) / 10, -physics.thickness / 2)
                    let p = r.center + r.q.act(l)
                    let d = support(p)
                    if d < dmin { dmin = d; touch = p }
                } }
                // a support high on the back holds a leaning plate better than one near its foot
                let touchHeight = simd_dot(touch - r.center, r.q.act(SIMD3(0, 1, 0))) / physics.half
                let piece = (g as? AquariumScape)?.nearestPiece(touch) ?? "rock"
                let kind: AquariumLandingKind = piece.hasPrefix("wood") ? .leanOnWood : .leanOnRock
                var sp = AquariumLandingSpot(name: "found: \(piece) x \(Int(x.rounded()))", kind: kind, base: r.base, yaw: yaw, leanAngle: lean,
                                             support: touch, supportNormal: SIMD3(0, 0, 1), surface: piece)
                sp.reach = 8
                found.append((abs(yaw) * 2 - touchHeight + min(corridor, 6) * -0.1 - r.center.z * 0.02, sp))
            }
            x += 4
        }
        // best first, then thin out
        found.sort { $0.score < $1.score }
        var kept: [AquariumLandingSpot] = []
        // a found spot must leave a whole sleeve's width to every authored one and to the others it keeps: a
        // found spot between two authored ones would take both their places (the authored spots are what the
        // scape keeps clear of plants and decor, for the size the scene resolved)
        for f in found where !(authored + kept).contains(where: { simd_length(SIMD2($0.base.x - f.spot.base.x, $0.base.z - f.spot.base.z)) < physics.side * 0.95 }) {
            kept.append(f.spot)
            if kept.count >= 6 { break }
        }
        if log {
            print(String(format: "  found %d lean spots by scanning in %.0f ms (solved %d, inside %d, readable %d (hidden by a piece %d), clear %d)", kept.count, Date().timeIntervalSince(t0) * 1000, stats[0], stats[1], stats[2], stats[4], stats[3]))
            for k in kept { print(String(format: "    %@ base (%.1f, %.1f, %.1f) yaw %.2f", k.name, k.base.x, k.base.y, k.base.z, k.yaw)) }
        }
        return kept
    }

    private func makeSleeve(_ track: Track) -> Sleeve {
        nextID += 1
        let body = AquariumSleeveBody(x: SIMD3(0, 200, -20), v: .zero, q: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), w: .zero)
        let s = Sleeve(id: nextID, track: track, model: nil, body: body, samples: solver.samples.count)
        if asynchronous {
            s.prep = .building
            prepQueue.async { [self] in
                buildModel(s)
                prepLock.lock(); s.prep = .built; prepLock.unlock()
            }
        } else {
            buildModel(s)
        }
        return s
    }

    /// The art, mesh, sticker and materials (the costly part: a few hundred ms). The board's warp feeds the
    /// physics, so the plan waits for it.
    private func buildModel(_ s: Sleeve) {
        guard buildVisuals, let sc = scene else { return }
        let seed = UInt32(truncatingIfNeeded: AquariumSleeveSticker.hash(s.track.key) &+ UInt64(s.id) &* 7919)
        let m = AquariumSleeveModel(cover: s.track.cover, title: s.track.title, artist: s.track.artist, physics: physics, seed: seed, scene: sc)
        s.model = m
        s.body.warp = m.warp
        // live: shaders and textures ready before it enters (this runs on the preparation queue)
        if asynchronous { sc.markSleeve(m.node); sc.prepare(m.node) }
    }

    /// Offline: plan and let go in this update.
    private func begin(_ s: Sleeve) {
        let ctx = PlanContext(sleeves: sleeves, rng: rng)
        let ok = plan(s, ctx: ctx)
        rng = ctx.rng
        if ok { launch(s) }
    }

    /// Live: plan on the background queue (after the art, which the same serial queue builds first) against a
    /// copy of the sleeves as they are now, with the sleeve's own random stream.
    private func requestPlan(_ s: Sleeve) {
        s.planRequested = true
        let snapshot: [Sleeve] = sleeves.map { o in
            let b = AquariumSleeveBody(x: o.body.x, v: o.body.v, q: o.body.q, w: o.body.w)
            b.asleep = o.body.asleep; b.warp = o.body.warp
            let g = Sleeve(id: o.id, track: o.track, model: nil, body: b, samples: 0)
            g.state = o.state; g.spot = o.spot
            return g
        }
        let ctx = PlanContext(sleeves: snapshot, rng: AquariumRandom(seed: seed).fork("sleeve.plan.\(s.id)"))
        prepQueue.async { [self] in
            let t0 = Date()
            let ok = s.placeOnly ? planPlace(s, ctx: ctx) : plan(s, ctx: ctx)
            prepLock.lock(); s.prep = ok ? .planned : .failed; prepLock.unlock()
            if log { print(String(format: "  planned off the render thread in %.0f ms", Date().timeIntervalSince(t0) * 1000)) }
        }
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

    /// Choose a lean spot and solve its resting pose. Every candidate (each spot of the allowed kinds, a few
    /// leans, yaws and bases each) is solved and scored, and the best is taken: readable (nothing in front of
    /// the art, 60 degrees or steeper), a clear fall corridor above it (no branch to catch on the way down),
    /// clear of the other sleeves, near 70 degrees; a small random term keeps drops varied.
    private func planLean(ctx: PlanContext, for s: Sleeve, preferFree: Bool, only: Int? = nil, kinds: Set<AquariumLandingKind>? = nil, ignore: [Sleeve] = []) -> (Int, (center: SIMD3<Float>, q: simd_quatf))? {
        let allowed = kinds ?? [.leanOnRock, .leanOnWood]
        var cands = spots.enumerated().filter { $0.element.kind.leans && allowed.contains($0.element.kind) }.map(\.offset)
        if let o = only { cands = [o] }
        // a lean at a spot that already has a sleeve would go through it: that is a stack, not a lean
        if preferFree && only == nil { cands = cands.filter { ctx.occupants($0).isEmpty } }
        if only == nil { cands = cands.filter { !ctx.banned.contains($0) } }
        var best: (score: Float, spot: Int, center: SIMD3<Float>, q: simd_quatf, strict: Bool)?
        let others = ctx.visible.filter { o in o !== s && o.state != .flat && !ignore.contains { $0 === o } }.map(\.body)
        for i in cands {
            let sp = spots[i]
            let right = SIMD3<Float>(cos(sp.yaw), 0, -sin(sp.yaw))
            // the plate settles a few degrees flatter than planned (the foot slides as it braces): plan steep
            let lo = max(65 * Float.pi / 180, min(sp.leanAngle, 74 * Float.pi / 180) - 0.10)
            let hi = min(81 * Float.pi / 180, max(sp.leanAngle, 70 * Float.pi / 180) + 0.10)
            var nSolved = 0, nReadable = 0, nClear = 0
            defer { if log { print("  spot '\(sp.name)': \(nSolved) poses, \(nReadable) readable, \(nClear) with a clear corridor") } }
            for attempt in 0..<14 {
                let wide: Float = attempt < 7 ? 1 : 0.4
                let lean = ctx.rng.range(lo, hi)
                let yaw = sp.yaw + ctx.rng.range(-0.10, 0.10) * wide
                let base = sp.base + right * ctx.rng.range(-5, 5) * wide
                guard let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: max(sp.reach, 16), physics: physics,
                                                           sand: { [baseSand] x, z in baseSand.height(x, z) },
                                                           support: { [weak self] p in self?.groundDistance(p) ?? 1e3 },
                                                           exact: { [weak self] p in self?.exactGroundDistance(p) ?? 1e3 }) else { continue }
                if !insideTank(r.center, r.q) { continue }
                if others.contains(where: { platesOverlap(r.center, r.q, $0) }) { continue }
                let readable = !coverHidden(center: r.center, q: r.q)
                let corridor = corridorClearance(center: r.center, q: r.q)
                nSolved += 1; nReadable += readable ? 1 : 0; nClear += corridor >= 1.5 ? 1 : 0
                var score = abs(lean * 180 / .pi - 73) * 0.12 + ctx.rng.unit() * 1.2 + (sp.name.hasPrefix("found") ? 1.0 : 0)
                if corridor < 1.5 { score += 6 + (1.5 - corridor) * 2 }
                if !readable { score += 50 }
                if best == nil || score < best!.score { best = (score, i, r.center, r.q, readable) }
            }
        }
        guard let b = best else {
            if log { print("  no lean spot has a resting pose within reach") }
            return nil
        }
        if !b.strict { s.fallback = true }
        if log { print(String(format: "  planned '%@' score %.2f%@", spots[b.spot].name, b.score, b.strict ? "" : " (not fully readable)")) }
        return (b.spot, (b.center, b.q))
    }

    /// The plate stays inside the glass with a little room.
    private func insideTank(_ c: SIMD3<Float>, _ q: simd_quatf) -> Bool {
        for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
            let p = c + q.act(SIMD3(u * physics.half, v * physics.half, 0))
            if abs(p.x) > tank.width / 2 - 1.0 || p.z > -0.8 || p.z < -tank.depth + 1.0 || p.y > tank.waterline - 2 { return false }
        }
        return true
    }

    /// Does a plate at (c, q) cut through sleeve `o`?
    private func platesOverlap(_ c: SIMD3<Float>, _ q: simd_quatf, _ o: AquariumSleeveBody) -> Bool {
        if simd_length(c - o.x) > physics.side * 1.45 { return false }
        for j in 0...6 { for i in 0...6 {
            let l = SIMD3<Float>((Float(i) / 6 - 0.5) * physics.side * 0.94, (Float(j) / 6 - 0.5) * physics.side * 0.94, 0)
            if o.distance(to: c + q.act(l), half: physics.half, halfThick: physics.thickness / 2) < physics.thickness * 0.6 { return true }
        } }
        return false
    }

    /// The free room (cm) around the plate on its way into the pose from above: the pose lifted in steps up
    /// to the surface (and drawn a little forward, as the last glide comes in), against the hardscape with
    /// its twigs. A small value means a branch over the spot that a falling sleeve would catch on.
    private func corridorClearance(center: SIMD3<Float>, q: simd_quatf) -> Float {
        let n = q.act(SIMD3(0, 0, 1))
        let fwd = simd_length(SIMD2(n.x, n.z)) > 0.1 ? simd_normalize(SIMD3(n.x, 0, n.z)) : SIMD3<Float>(0, 0, 1)
        var m: Float = 1e3
        var dy: Float = 8
        while center.y + dy < tank.waterline + physics.half {
            let c = center + SIMD3(0, dy, 0) + fwd * min(dy * 0.25, 8)
            for j in 0...4 { for i in 0...4 {
                let l = SIMD3<Float>((Float(i) / 4 - 0.5) * physics.side * 0.96, (Float(j) / 4 - 0.5) * physics.side * 0.96, 0)
                m = min(m, groundDistance(c + q.act(l)) - physics.thickness / 2)
            } }
            dy += 4
        }
        return m
    }

    /// True when wood or rock sits between the cover and the camera (a twig across the art): the cover must
    /// end up readable, so such a pose is refused. Samples the face and walks each point toward
    /// the viewer to the front glass (7 x 7 grid, sphere-traced on the exact field).
    private func coverHidden(center: SIMD3<Float>, q: simd_quatf) -> Bool { coverHiddenReason(center: center, q: q) != 0 }

    /// 0 readable, 1 something between the cover and the camera, 2 a twig through the board.
    private func coverHiddenReason(center: SIMD3<Float>, q: simd_quatf) -> Int {
        guard let g = ground else { return 0 }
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
        if hidden > 3 { return 1 }   // a leaf tip over a corner is fine
        // a twig through the board (the contacts use the baked grid, which smooths the thin twigs away): it
        // would show on the front. Sampled just in front of the cover, where a sleeve leaning on its back
        // touches nothing; dense enough (1.1 cm) to catch a twig a few millimetres thick.
        for j in 0...28 { for i in 0...28 {
            let l = SIMD3<Float>((Float(i) / 28 - 0.5) * physics.side * 0.96, (Float(j) / 28 - 0.5) * physics.side * 0.96, physics.thickness / 2 + 0.35)
            if dist(center + q.act(l)) < 0.2 {
                if debugHidden, let sc = g as? AquariumScape { print(String(format: "    twig through at local (%.1f, %.1f): %@", l.x, l.y, sc.nearestPiece(center + q.act(l)))) }
                return 2
            }
        } }
        return 0
    }

    /// The pose in front of the front-most sleeve at `spot`, leaning on it (records in a crate): shifted
    /// sideways a little and turned a touch, so the ones behind still show an edge.
    private func planStack(ctx: PlanContext, for s: Sleeve, spot: Int) -> (center: SIMD3<Float>, q: simd_quatf)? {
        guard let front = ctx.occupants(spot).last else { return nil }
        let sp = spots[spot]
        let right = SIMD3<Float>(cos(sp.yaw), 0, -sin(sp.yaw))
        let facing = SIMD3<Float>(sin(sp.yaw), 0, cos(sp.yaw))
        let frontBase = front.body.x - front.body.up * (physics.half - physics.thickness / 2)
        let others = ctx.occupants(spot).map(\.body)
        let elsewhere = ctx.visible.filter { o in o !== s && o.state != .flat && !others.contains { $0 === o.body } }.map(\.body)
        let support: (SIMD3<Float>) -> Float = { [weak self] p in
            var d = self?.groundDistance(p) ?? 1e3
            for o in others { d = min(d, o.distance(to: p, half: self!.physics.half, halfThick: self!.physics.thickness / 2)) }
            return d
        }
        let exact: (SIMD3<Float>) -> Float = { [weak self] p in
            var d = self?.exactGroundDistance(p) ?? 1e3
            for o in others { d = min(d, o.distance(to: p, half: self!.physics.half, halfThick: self!.physics.thickness / 2)) }
            return d
        }
        var fallback: (center: SIMD3<Float>, q: simd_quatf)?
        let alt: Float = ctx.occupants(spot).count % 2 == 0 ? 1 : -1
        for attempt in 0..<10 {
            // shifted sideways a little (alternating), so the ones behind still show an edge
            let side = (attempt < 5 ? alt : -alt) * ctx.rng.range(4, 8) * physics.scale
            let yaw = sp.yaw + ctx.rng.range(-0.10, 0.10)
            let base = frontBase + right * side + facing * 4
            let lean = ctx.rng.range(67, 79) * Float.pi / 180
            guard let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: 14, physics: physics,
                                                       sand: { [baseSand] x, z in baseSand.height(x, z) }, support: support, exact: exact),
                  insideTank(r.center, r.q), !elsewhere.contains(where: { platesOverlap(r.center, r.q, $0) }) else { continue }
            if coverHidden(center: r.center, q: r.q) { fallback = fallback ?? (r.center, r.q); continue }
            return (r.center, r.q)
        }
        if fallback != nil { s.fallback = true }
        return fallback
    }

    /// Where a struck sleeve ends: slid aside along its support and down, its foot kicked forward, resting
    /// propped low (24 to 40 degrees) against the hardscape, cover up and tilted to the viewer, clear of the
    /// newcomer's pose and the other sleeves, with nothing in front of its art. Nil if there is no such pose
    /// (then there is no knock).
    private func planPropped(ctx: PlanContext, _ o: Sleeve, clearOf newPose: (center: SIMD3<Float>, q: simd_quatf), newcomer: Sleeve) -> (center: SIMD3<Float>, q: simd_quatf)? {
        guard o.spot >= 0 else { return nil }
        let sp = spots[o.spot]
        let right = SIMD3<Float>(cos(sp.yaw), 0, -sin(sp.yaw))
        let facing = SIMD3<Float>(sin(sp.yaw), 0, cos(sp.yaw))
        let oldBase = o.body.x - o.body.up * (physics.half - physics.thickness / 2)
        let ghost = AquariumSleeveBody(x: newPose.center, v: .zero, q: newPose.q, w: .zero)
        let others = ctx.visible.filter { $0 !== o && $0 !== newcomer && $0.state != .flat }.map(\.body) + [ghost]
        var best: (score: Float, c: SIMD3<Float>, q: simd_quatf)?
        for side: Float in [1, -1] {
            for shift: Float in [0.9, 1.05, 1.2, 1.4, 1.6] {
                for leanDeg: Float in [40, 34, 28, 23] {
                    let lean = leanDeg * .pi / 180
                    // turned toward whatever it slides against, but the cover still to the room
                    let yaw = sp.yaw + side * ctx.rng.range(0.05, 0.55)
                    // the foot comes forward as the top slides down
                    var base = oldBase + right * side * shift * physics.side + facing * physics.side * ctx.rng.range(0.1, 0.45)
                    base.y = 0
                    guard let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: physics.half * 1.4, physics: physics,
                                                               sand: { [baseSand] x, z in baseSand.height(x, z) },
                                                               support: { [weak self] p in self?.groundDistance(p) ?? 1e3 },
                                                               exact: { [weak self] p in self?.exactGroundDistance(p) ?? 1e3 }) else { continue }
                    guard insideTank(r.center, r.q), r.q.act(SIMD3(0, 0, 1)).z > 0.3 else { continue }
                    if others.contains(where: { platesOverlap(r.center, r.q, $0) }) { continue }
                    if coverHidden(center: r.center, q: r.q) { continue }
                    // steeper reads better; a short slide looks more natural
                    let score = -leanDeg * 0.1 + shift * 2 + ctx.rng.unit() * 0.5
                    if best == nil || score < best!.score { best = (score, r.center, r.q) }
                }
            }
        }
        if log { print(best == nil ? "  knock: no propped pose for the struck sleeve" : String(format: "  knock: struck sleeve will rest propped at (%.1f, %.1f, %.1f)", best!.c.x, best!.c.y, best!.c.z)) }
        return best.map { ($0.c, $0.q) }
    }

    /// Pick the arrival for a new sleeve from the track hash and what is already in the tank: a weighted draw
    /// over the styles that are possible right now, weighted toward the ones that read best (lean, stack),
    /// then the livelier ones. The plan in `begin` still falls back if the chosen style finds no readable pose.
    private func chooseArrival(ctx: PlanContext, _ s: Sleeve) -> Arrival {
        let standing = ctx.visible.filter { $0.state == .resting && $0.spot >= 0 }
        let freeSpot = spots.enumerated().contains { $0.element.kind.leans && $0.element.kind != .woodFork && ctx.occupants($0.offset).isEmpty }
        let hasFork = spots.contains { $0.kind == .woodFork } && ctx.visible.allSatisfy { $0.spot < 0 || spots[$0.spot].kind != .woodFork }
        var w: [(Arrival, Float)] = []
        if freeSpot { w += [(.lean, 3), (.glide, 2), (.tumble, 2), (.dive, 1)] }
        // (knock is forced only for now: the struck sleeve's guided slide to its propped pose fails on most
        // seeds, friction holds it or it ends behind the newcomer; see the README)
        if !standing.isEmpty { w += [(.stack, 3)] }
        if let layout = scene?.options.layout, let ex = AquariumSleeveDrop.excludedArrivals[layout] { w.removeAll { ex.contains($0.0) } }
        _ = hasFork   // (the fork is not drawn: see Arrival.fork)
        if w.isEmpty { return .lean }
        let total = w.reduce(0) { $0 + $1.1 }
        var u = Float(AquariumSleeveSticker.hash(s.track.key + "#arrival") % 10_000) / 10_000 * total
        for (a, x) in w { if u < x { return a }; u -= x }
        return w.last!.0
    }

    // MARK: the drop

    /// Plan a drop: the arrival, the resting pose and the release (no state of the running drop is touched:
    /// the other sleeves are read from `ctx`, which may be a snapshot). Returns false if there is no plan.
    private func plan(_ s: Sleeve, ctx: PlanContext) -> Bool {
        let beginT0 = Date()
        defer { if log { print(String(format: "  planned the drop in %.0f ms", Date().timeIntervalSince(beginT0) * 1000)) } }
        if s.spot != -2 { s.arrival = chooseArrival(ctx: ctx, s) }
        s.spot = -1
        let asked = s.arrival
        var chosen: (pick: (score: Float, x: SIMD3<Float>, q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>, time: Float, clearance: Float, att: Float), tgt: (center: SIMD3<Float>, q: simd_quatf), st: FallStyle, spot: Int, arrival: Arrival, fallback: Bool, sway: SIMD3<Float>, roll: Float)?
        // plan, then check the predicted way down against the hardscape: a release whose path still comes within
        // a centimetre of wood or stone (a branch over the spot, a stone top it would skid over) bans that spot
        // and plans again, twice at most
        for attempt in 0..<3 {
            s.spot = -1; s.target = nil; s.fallback = false; s.knockVictim = nil; s.propTarget = nil
            let standing = ctx.visible.filter { $0.state == .resting && $0.spot >= 0 }
            var arrival = asked
            if log { print("  begin: asked \(arrival.rawValue), standing \(standing.count), sleeves \(sleeves.map { "\($0.state)" })") }
            if (arrival == .stack || arrival == .knock) && standing.isEmpty { arrival = .lean }

            func planStackAny() -> Bool {
                // the spot with the most sleeves that still has room
                let sps = Set(standing.map(\.spot)).sorted { ctx.occupants($0).count > ctx.occupants($1).count }
                for sp in sps where ctx.occupants(sp).count < 3 {
                    if ctx.banned.contains(sp) { continue }
                if let pose = planStack(ctx: ctx, for: s, spot: sp) { s.spot = sp; s.target = pose; return true }
                }
                return false
            }
            func planLeanAny() -> Bool {
                if let (i, pose) = planLean(ctx: ctx, for: s, preferFree: true) { s.spot = i; s.target = pose; return true }
                return false
            }
            switch arrival {
            case .lean, .dive, .glide, .tumble:
                if !planLeanAny() { if planStackAny() { arrival = .stack } }
            case .fork:
                if let (i, pose) = planLean(ctx: ctx, for: s, preferFree: true, kinds: [.woodFork]), !s.fallback { s.spot = i; s.target = pose }
                else { s.fallback = false; if planLeanAny() { arrival = .lean } else if planStackAny() { arrival = .stack } }
            case .stack:
                if !planStackAny() { if planLeanAny() { arrival = .lean } }
            case .knock:
                // strike the front-most standing sleeve: it slides aside and down, propped low; the newcomer
                // takes its place. Only if both poses are good; otherwise stack or lean instead.
                var done = false
                if let victim = standing.last, let (i, pose) = planLean(ctx: ctx, for: s, preferFree: false, only: victim.spot, ignore: [victim]), !s.fallback,
                   let prop = planPropped(ctx: ctx, victim, clearOf: pose, newcomer: s) {
                    s.spot = i; s.target = pose
                    s.knockVictim = victim
                    s.propTarget = prop
                        done = true
                }
                if !done {
                    s.fallback = false
                    if planStackAny() { arrival = .stack } else if planLeanAny() { arrival = .lean }
                }
            }
            // a stack or lean that could only find a partly hidden pose: try the other before settling
            if s.fallback {
                let keep = (s.spot, s.target, arrival)
                s.fallback = false
                if arrival != .stack, planStackAny(), !s.fallback { arrival = .stack }
                else { s.fallback = true; (s.spot, s.target, arrival) = keep }
            }
            // three in view already: the oldest one lies down when this one lands, and is buried
            let inView = ctx.visible.filter { $0.state == .resting || $0.state == .propped }.filter { $0 !== s.knockVictim }
            if inView.count >= 3 {
                // never one that another sleeve leans on (the stack in front would collapse): the front-most of
                // its spot, oldest first
                let free = inView.filter { o in o.spot < 0 || ctx.occupants(o.spot).last === o }
                s.retire = free.first(where: { $0.state == .propped }) ?? free.first
            }
            if arrival != s.arrival { s.fallback = true }
            s.arrival = arrival
            guard let tgt = s.target else { break }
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
            let st = FallStyle.of(arrival)
            s.style = st
            s.sway = SIMD3(ctx.rng.range(st.swayAmp.lowerBound, st.swayAmp.upperBound), ctx.rng.range(st.swayPeriod.lowerBound, st.swayPeriod.upperBound), ctx.rng.range(0, 2 * Float.pi))
            s.cornerRoll = st.cornerRoll * (ctx.rng.unit() < 0.5 ? 1 : -1)
            // a glide comes in from the side with more open water (toward the middle of the tank)
            let glideSide: Float = tgt.center.x > 0 ? -1 : 1
            let aim0 = AquariumSleeveDrop.diveAim(tgt, cornerRoll: s.cornerRoll, half: physics.half)
            var best: (score: Float, x: SIMD3<Float>, q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>, time: Float, clearance: Float, att: Float)?
            for _ in 0..<16 {
                let pitch = ctx.rng.range(st.pitch.lowerBound, st.pitch.upperBound)   // the plate's lean from the horizontal on release
                // a dive is too quick to turn much on the way down: it is let go already facing the room
                let tn = tgt.q.act(SIMD3<Float>(0, 0, 1))
                let yaw = st.minGlide > 1 ? atan2(tn.x, tn.z) + ctx.rng.range(-0.12, 0.12) : ctx.rng.range(-0.7, 0.7)
                let roll = ctx.rng.range(st.roll.lowerBound, st.roll.upperBound) + s.cornerRoll
                var q = AquariumSleevePose.leaning(lean: pitch, yaw: yaw) * simd_quatf(angle: roll, axis: SIMD3(0, 0, 1))
                if ctx.rng.unit() < st.flipChance { q = q * simd_quatf(angle: Float.pi, axis: SIMD3(0, 1, 0)) }   // cover-down: it turns over on the way
                var v = SIMD3<Float>(ctx.rng.range(-8, 8), -ctx.rng.range(25, 55), ctx.rng.range(-6, 6))
                if st.sideOffset > 0 { v.x = -glideSide * ctx.rng.range(6, 14) }
                let w = SIMD3<Float>(ctx.rng.gauss(), ctx.rng.gauss(), ctx.rng.gauss()) * 0.5
                var x = SIMD3<Float>(aim0.x + glideSide * st.sideOffset, tank.waterline + 7 + physics.half * sin(pitch) + 1, aim0.z)
                // refine the release by the measured miss (the prediction is the real fall up to touchdown)
                for _ in 0..<4 {
                    x.x = max(-tank.width / 2 + physics.half + 4, min(tank.width / 2 - physics.half - 4, x.x))
                    if st.sideOffset > 0 {
                        // keep the long swoop: never let the refinement bring the release over the spot
                        let off = (x.x - tgt.center.x) * glideSide
                        if off < st.sideOffset * 0.7 { x.x = tgt.center.x + glideSide * st.sideOffset * 0.7 }
                    }
                    x.z = max(-tank.depth + physics.half * 1.1, min(-physics.half * 0.7, x.z))
                    guard let pr = predictFall(q: q, v: v, w: w, x: x, target: tgt, warp: s.body.warp, sway: s.sway, style: st, cornerRoll: s.cornerRoll) else { break }
                    let miss = SIMD2<Float>(aim0.x - pr.arrival.x, aim0.z - pr.arrival.y)
                    var score = pr.att + 0.12 * simd_length(miss)
                    score += max(0, pr.time - 5.0) * 1.5 + max(0, 2.8 - pr.time) * 1.5
                    if pr.clearance < 2.5 { score += 4 + (2.5 - max(-2, pr.clearance)) * 3 }
                // still far from the resting attitude when it gets there (a tumble that has not finished turning
                // over, a plate coming in flat over a tall stone): it lands on a corner and skids off the spot
                score += max(0, pr.att - 0.35) * 8
                    if best == nil || score < best!.score { best = (score, x, q, v, w, pr.time, pr.clearance, pr.att) }
                    if simd_length(miss) < 1.5 { break }
                    x.x += miss.x * 0.85; x.z += miss.y * 0.85
                }
            }
            guard let pk = best else { break }
            chosen = (pk, tgt, st, s.spot, s.arrival, s.fallback, s.sway, s.cornerRoll)
            if (pk.clearance >= 1.0 && pk.att < 0.55) || attempt == 2 || s.spot < 0 { break }
            if log { print(String(format: "  the way down to '%@' comes within %.1f cm of the hardscape, %.0f deg off on arrival: planning again without it", spots[s.spot].name, pk.clearance, pk.att * 180 / .pi)) }
            ctx.banned.insert(s.spot)
        }
        guard let c = chosen else { return false }
        let (pick, tgt, st) = (c.pick, c.tgt, c.st)
        // (a later attempt that found no pose at all keeps the earlier plan)
        s.spot = c.spot; s.target = tgt; s.arrival = c.arrival; s.fallback = c.fallback
        s.style = st; s.sway = c.sway; s.cornerRoll = c.roll

        s.body.x = pick.x
        s.body.q = pick.q
        s.body.v = pick.v
        s.body.w = pick.w
        if ProcessInfo.processInfo.environment["AQ_SLEEVE_PCHOSEN"] != nil {
            predictTrace = true
            _ = predictFall(q: pick.q, v: pick.v, w: pick.w, x: pick.x, target: tgt, warp: s.body.warp, sway: s.sway, style: st, cornerRoll: s.cornerRoll)
            predictTrace = false
        }
        if log { print(String(format: "  release (%.1f, %.1f, %.1f), predicted fall %.2f s, score %.2f, path clearance %.1f cm, attitude off %.0f deg on arrival", pick.x.x, pick.x.y, pick.x.z, pick.time, pick.score, pick.clearance, pick.att * 180 / .pi)) }
        return true
    }

    /// Let a planned sleeve go (render thread): the other sleeves a snapshot plan named are mapped back to
    /// the live ones.
    private func launch(_ s: Sleeve) {
        if let r = s.retire, !sleeves.contains(where: { $0 === r }) { s.retire = sleeves.first { $0.id == r.id } }
        if let v = s.knockVictim, !sleeves.contains(where: { $0 === v }) { s.knockVictim = sleeves.first { $0.id == v.id } }
        if s.knockVictim != nil { solver.knockable.insert(ObjectIdentifier(s.body)) }
        s.body.asleep = false
        s.body.immersion = 0
        s.state = .falling
        s.steerStart = simTime
        if log { print(String(format: "sleeve %d '%@' %@ at t=%.2f -> spot %d", s.id, s.track.title, s.arrival.rawValue, simTime, s.spot)) }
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
                                                 time: t - s.steerStart, sway: s.sway, style: s.style, cornerRoll: s.cornerRoll)
            // (the hold no longer lets go the moment it is braced: on a rounded rock or a soft foot the
            // plate then slid out to 50 degrees; it holds until the plate sleeps in the planned pose)
            if b.immersion > 0.3 && s.contactTime < 0 {
                // the mean drift (the swoops themselves are left alone): toward the spot over the time left
                let h = b.x.y - tgt.center.y
                // a glide carries its sideways momentum: it arrives with the swoop, not by a late correction
                let glide = s.style.sideOffset > 0
                let tgo = glide ? max(0.6, h / 22) : max(0.8, h / 14)
                var vdes = (AquariumSleeveDrop.diveAim(tgt, cornerRoll: s.cornerRoll, half: physics.half) - b.x) / tgo
                vdes.y = 0
                let cap = s.style.driftCap
                let l = simd_length(vdes); if l > cap { vdes *= cap / l }
                var err = vdes - s.vLow; err.y = 0
                r.force += (glide ? 5200 : 2600) * physics.forceGain * err * aqSmoothstep(0, 8, h)
            }
            let c = glassCushion(b)
            r.force += c.force; r.torque += c.torque
            return r
        case .knocked:
            // struck (or jolted): guided down to its new pose, the contacts doing the sliding; the hand lets
            // go after a few seconds
            let age = t - s.steerStart
            let k = aqSmoothstep(0, 0.35, age) * max(0, 1 - max(0, age - 7) / 2)
            return AquariumSleeveDrop.steerPose(target: tgt, b, physics: physics, posW: k * 1.6, attW: k * 0.8)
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
                          contactAge: Float, position: Bool, time: Float = 0, sway: SIMD3<Float> = .zero,
                          style: FallStyle = FallStyle(), cornerRoll: Float = 0) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        guard b.immersion > 0.3 else { return (.zero, .zero) }
        let h = b.x.y - tgt.center.y
        let aimC = diveAim(tgt, cornerRoll: cornerRoll, half: p.half)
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
            // the last few centimetres are flown at the resting lean, which carries the plate forward by
            // cot(lean) per cm of drop: aim the glide short of the spot by that much
            let ahead = simd_dot(aimC - b.x, f) - min(max(h, 0), 8) / max(0.2, tan(finalLean))
            var glide = max(style.minGlide, min(125 * Float.pi / 180, atan2(max(h, 1), ahead * 1.3)))
            // pitching up from flat sweeps the plate forward (through the forward-gliding angles), so
            // while the spot is still well behind, stay flatter and let it slide back in its own plane
            let swoop = max(5, min(15, 0.4 * h))
            let flatW = aqSmoothstep(-swoop + 2, -swoop - 4, ahead)
            if style.minGlide < 1 { glide += (0.28 - glide) * flatW }
            let w = aqSmoothstep(3, 12, h)
            att = AquariumSleevePose.leaning(lean: finalLean + (glide - finalLean) * w, yaw: yaw)
            // the falling-leaf swing of a card sinking edge-first: its descending edge tilts one way then
            // the other (in its own plane), so it swoops from side to side; fades out before it lands
            let swing = sway.x * sin(2 * Float.pi * time / sway.y + sway.z) * aqSmoothstep(7, 22, h)
            // a dive holds its corner down until the corner is in the sand
            // (rolling back level over the last few cm: a corner planted with the full roll pivots the plate
            // sideways off its planned pose, and the rest then ends half behind the rock)
            att = att * simd_quatf(angle: swing + cornerRoll * aqSmoothstep(8, 30, h), axis: SIMD3(0, 0, 1))
        }
        // the position hand reads as the water, not a hand: a soft spring under heavy damping (the plate is
        // carried toward the spot and its sideways speed bleeds off, like drag), and never more than a few
        // percent of the plate's weight in water, eased in over the last 18 cm and after touchdown
        let weight = p.excessMass * p.scale * p.scale * p.gravity
        let cap = (contactAge < 0 ? 0.10 : 0.15) * weight
        var r = steerPose(target: (contactAge < 0 ? aimC : tgt.center, att), b, physics: p, posW: posW, attW: attW, soft: true, maxForce: cap)
        let e = AquariumSleeveDrop.rotationError(tgt.q, b.q)
        let n = b.normal
        let Jz = 2 * p.mass * p.side * p.side / 12
        r.torque += 0.25 * Jz * (1.2 * simd_dot(e, n) * n - 2.0 * simd_dot(b.w, n) * n)
        return r
    }

    /// Where a corner-first dive must aim its centre: the corner that lands is the one the plate then rocks
    /// over onto its bottom edge, so the fall aims that corner at the resting pose's corner.
    static func diveAim(_ tgt: (center: SIMD3<Float>, q: simd_quatf), cornerRoll: Float, half: Float) -> SIMD3<Float> {
        // the roll is levelled before touchdown (see steerFall), so the corner lands at the planned corner with
        // the centre over the planned centre: no offset (a full-roll pivot moved the plate 5 to 10 cm off)
        tgt.center
    }

    static func steerPose(target tgt: (center: SIMD3<Float>, q: simd_quatf), _ b: AquariumSleeveBody, physics p: AquariumSleevePhysics,
                          posW: Float, attW: Float, soft: Bool = false, maxForce: Float = .infinity) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        var F = SIMD3<Float>.zero, T = SIMD3<Float>.zero
        if posW > 0 {
            var d = tgt.center - b.x; d.y = 0
            var v = b.v; v.y = 0
            F += posW * p.forceGain * (soft ? (1500 * d - 2200 * v) : (2600 * d - 1800 * v))
            let l = simd_length(F)
            if l > maxForce { F *= maxForce / l }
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
                             warp: @escaping (Float, Float) -> Float, sway: SIMD3<Float> = .zero, style: FallStyle = FallStyle(), cornerRoll: Float = 0) -> (arrival: SIMD2<Float>, att: Float, time: Float, clearance: Float)? {
        let b = AquariumSleeveBody(x: x, v: v, q: q, w: w)
        b.warp = warp
        let ghost = Sleeve(id: -1, track: Track(cover: nil, title: "", artist: ""), model: nil, body: b, samples: 0)
        ghost.target = tgt
        ghost.state = .falling
        ghost.sway = sway
        ghost.style = style
        ghost.cornerRoll = cornerRoll
        ghost.steerStart = 0
        let world = AquariumSleeveWorld(tank: tank, sand: { _, _ in -1000 }, hardscape: { _ in 1000 },
                                        flow: { [weak self] p in self?.scene?.flowField.flow(at: p, time: 0) ?? .zero }, dig: { _, _, _ in })
        let free = AquariumSleeveSolver(physics: physics)
        let p = physics
        var t: Float = 0, entry: Float = -1
        // the room the predicted plate has from the hardscape (twigs included) on its way down, sampled at 25 Hz
        // while it is more than 10 cm above its resting height: the prediction flies without contacts, so a
        // release whose path cuts a branch or a stone top looks fine here and hangs up or skids in the tank
        var clearance: Float = 1e3, k = 0
        while t < 12 {
            free.step([b], world: world, time: t, steer: [{ [unowned self] body, time in self.steer(ghost, body, time) }])
            t += p.substep
            ghost.vLow += (b.v - ghost.vLow) * min(1, p.substep / 0.8)
            if entry < 0 && b.immersion > 0.01 { entry = t }
            if predictTrace && Int((t / p.substep).rounded()) % 60 == 0 {
                print(String(format: "      p t=%4.2f x=(%6.1f %5.1f %6.1f) v=(%6.1f %6.1f %6.1f) lean=%5.1f", t, b.x.x, b.x.y, b.x.z, b.v.x, b.v.y, b.v.z, asin(min(1, max(-1, b.up.y))) * 180 / Float.pi))
            }
            k += 1
            if k % 24 == 0 && b.immersion > 0.5 && b.x.y > tgt.center.y + 10 {
                for j in 0...4 { for i in 0...4 {
                    let l = SIMD3<Float>((Float(i) / 4 - 0.5) * p.side * 0.96, (Float(j) / 4 - 0.5) * p.side * 0.96, 0)
                    clearance = min(clearance, groundDistance(b.world(l)) - p.thickness / 2)
                } }
            }
            if b.x.y <= tgt.center.y + 0.5 {
                return (SIMD2(b.x.x, b.x.z), simd_length(AquariumSleeveDrop.rotationError(tgt.q, b.q)), t - max(0, entry), clearance)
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
        if s.fullyIn && s.state == .falling && simTime - s.entryTime < 3.5 {
            // air trapped inside the jacket escapes from its open edge (the right side) as it falls
            let age = simTime - s.entryTime
            for _ in 0..<rngCount(dt * 26 * exp(-age / 1.1)) {
                let l = SIMD3<Float>(physics.half - 0.4, rng.range(-0.85, 0.85) * physics.half, rng.range(-0.1, 0.1))
                let p = b.world(l)
                particles.addBubble(p: p, v: b.velocity(at: p) * 0.8 + b.right * 4, r: rng.unit() < 0.8 ? rng.range(0.04, 0.12) : rng.range(0.12, 0.28))
            }
        }
        if s.fullyIn && s.state == .falling && simTime - s.entryTime < 0.9 {
            // the air cavity behind the trailing edge pinches off into a string of bubbles
            let trail = trailingEdge(b)
            let age = simTime - s.entryTime
            let n = rngCount(dt * 1300 * exp(-age / 0.35))
            particles.emitPlume(at: trail.p, along: trail.e, length: physics.side * 0.7, velocity: b.v * 0.6, count: n)
        }
        // contacts: the first touch of anything ends the free fall
        let nearRest = s.target.map { b.x.y - $0.center.y < physics.half * 0.6 } ?? true
        if (b.touchedSand || (b.touchedSupport && nearRest)) && s.contactTime < 0 && s.state == .falling {
            s.contactTime = simTime
            if log, let tg = s.target {
                print(String(format: "  first contact t=%.2f miss (%.1f, %.1f) cm, attitude off %.1f deg, lean %.1f", simTime, b.x.x - tg.center.x, b.x.z - tg.center.z,
                             simd_length(AquariumSleeveDrop.rotationError(tg.q, b.q)) * 180 / .pi, leanDegrees(b)))
            }
        }
        if b.touchedSand && b.touchedSupport && s.bracedTime < 0 && s.state == .falling { s.bracedTime = simTime }
        // braced, slow and in the planned pose: it has come to rest (static friction holds it from here)
        if s.state == .falling, s.bracedTime >= 0, simTime - s.bracedTime > 1.0, let tg = s.target, !b.asleep,
           simd_length(b.v) < 2.5, simd_length(b.w) < 0.12, simd_length(b.x - tg.center) < 6,
           simd_length(AquariumSleeveDrop.rotationError(tg.q, b.q)) < 5 * .pi / 180 {
            b.asleep = true; b.v = .zero; b.w = .zero
        }
        // or braced, nearly still and already standing readable (63 degrees or steeper, facing the room): let
        // it rest where it is rather than hold it for seconds more at 600 Hz while the hand straightens it
        // toward the plan (that slow righting read as a hand, and cost 2 to 6 ms a frame)
        if s.state == .falling, s.bracedTime >= 0, simTime - s.bracedTime > 0.7, !b.asleep,
           simd_length(b.v) < 1.5, simd_length(b.w) < 0.06, leanDegrees(b) >= 63, b.normal.z > 0.5 {
            b.asleep = true; b.v = .zero; b.w = .zero
        }
        if b.touchedSand && s.landTime < 0 && (s.state == .falling || s.state == .knocked) {
            s.landTime = simTime
            let (pt, sp) = b.sandHits.max(by: { $0.1 < $1.1 }) ?? (b.x, 0)
            raise(.landing, at: pt, strength: min(0.8, 0.3 + sp / 40))
            landingBurst(s, speed: max(sp, simd_length(b.v)), world: world)
            // keep three in view: the landing's jolt lays the oldest one down, to be buried
            if let r = s.retire, r.state == .resting || r.state == .propped {
                r.state = .knocked
                r.knockGoal = .flat
                r.target = flatPose(for: r, pushedBy: s)
                r.steerStart = simTime; r.contactTime = simTime; r.landTime = simTime
                r.spot = -1
                r.body.asleep = false; r.body.restTime = 0
                s.retire = nil
                if log { print(String(format: "  retiring sleeve %d at t=%.2f: it lies down to be buried", r.id, simTime)) }
            }
            if log { print(String(format: "  landed t=%.2f (fall %.2f s after entry) at (%.1f, %.1f, %.1f) speed %.1f cm/s", simTime, simTime - s.entryTime, pt.x, pt.y, pt.z, sp)) }
        }
        emitImpacts(s, world: world)
        b.sandHits.removeAll(keepingCapacity: true)
        // knock: the planned victim, struck by this one (woken by a hard contact, or once this one is upon it)
        if let o = s.knockVictim, o.state == .resting, s.state == .falling {
            var hit = !o.body.asleep
            if !hit, let tg = s.target, b.x.y - tg.center.y < physics.half * 1.6 {
                let a = physics.half
                for (u, v) in [(Float(-1), Float(1)), (0, 1), (1, 1), (-1, 0), (1, 0), (-1, -1), (0, -1), (1, -1), (0, 0)] {
                    if o.body.distance(to: b.world(SIMD3(u * a, v * a, 0)), half: physics.half, halfThick: physics.thickness / 2) < 0.6 { hit = true; break }
                }
            }
            if hit, let prop = s.propTarget {
                o.state = .knocked
                o.knockGoal = .propped
                o.steerStart = simTime
                o.contactTime = simTime
                o.landTime = simTime
                o.target = prop
                o.spot = -1
                o.body.asleep = false; o.body.restTime = 0
                s.knockVictim = nil
                solver.knockable.remove(ObjectIdentifier(s.body))
                raise(.knock, at: o.body.x, strength: 0.5)
                if log { print(String(format: "  knocked sleeve %d at t=%.2f: it slides aside to rest propped", o.id, simTime)) }
            }
        }
        // a guided slide that stalls (friction, a support in the way) ends where it is after eight seconds
        if s.state == .knocked && !b.asleep && simTime - s.steerStart > 8 { b.asleep = true; b.v = .zero; b.w = .zero }
        // settling
        if b.asleep {
            switch s.state {
            case .falling:
                s.state = .resting; s.settledTime = simTime
                if log { print(String(format: "  rests t=%.2f, lean %.1f deg, cover facing z %.2f", simTime, leanDegrees(b), b.normal.z)) }
            case .knocked where s.knockGoal == .propped:
                s.state = .propped; s.settledTime = simTime
                if log { print(String(format: "  propped t=%.2f, lean %.1f deg, cover facing z %.2f", simTime, leanDegrees(b), b.normal.z)) }
            case .knocked:
                s.state = .flat; s.settledTime = simTime; s.flatTime = simTime
                planBurial(s, world: world)
                raise(.flatten, at: b.x, strength: 0.25)
                if log { print(String(format: "  flat t=%.2f, normal y %.2f", simTime, b.normal.y)) }
            default: break
            }
        }
        // burial of a retired sleeve: silt from the cloud plus the slow rain of mulm covers it while it sinks,
        // slowly and without a stop, until its highest point is under the sand; only then is it removed (no pop,
        // whether it lies flat or its slide stalled against a stone)
        if s.state == .flat {
            let age = simTime - s.flatTime
            s.siltAmount = min(1.05, s.deposit + age / burialTime)
            let sink = s.sinkNeed * aqSmoothstep(0.2, 1.03, s.siltAmount)
            b.x = s.sinkFrom + s.sinkDir * sink
            s.sunk = sink
            if s.siltAmount >= 1.04 {
                s.state = .buried
                raise(.buried, at: b.x, strength: 0)
                if log { print(String(format: "  buried and removed t=%.2f", simTime)) }
            }
        } else if s.state == .resting || s.state == .propped {
            s.siltAmount = min(0.35, s.deposit)
        }
    }

    /// How a retired sleeve will sink out of sight: down its own plane (or straight down if it lies flat),
    /// far enough that every point of the board ends at least 0.6 cm under the bed.
    private func planBurial(_ s: Sleeve, world: AquariumSleeveWorld) {
        let b = s.body
        let n = b.normal
        var d = SIMD3<Float>(0, -1, 0) - n * simd_dot(SIMD3<Float>(0, -1, 0), n)
        d = simd_length(d) > 0.35 ? simd_normalize(d) : SIMD3(0, -1, 0)
        var need: Float = 0
        for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1), (0, 1), (0, -1), (1, 0), (-1, 0)] {
            for z: Float in [-1, 1] {
                let p = b.world(SIMD3(u * physics.half, v * physics.half, z * physics.thickness / 2))
                let above = p.y - world.sand(p.x, p.z) + 0.6
                need = max(need, above / max(0.2, -d.y))
            }
        }
        s.sinkDir = d; s.sinkNeed = need; s.sinkFrom = b.x; s.sunk = 0
        b.asleep = true; b.v = .zero; b.w = .zero
        if log { print(String(format: "  burial: sinks %.1f cm along (%.2f, %.2f, %.2f)", need, d.x, d.y, d.z)) }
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
        let k = min(1.6, max(0.5, speed / 18)) * min(1.6, physics.scale)
        // a fast, low, sand-coloured front rolling out along the bed (the water squeezed out from under the
        // plate), coarse sand falling back out of it within a second or two, the fine part lifting a little
        // and hanging as haze on the current (AquariumSilt)
        silt.impact(from: p0, to: p1, out: out, twoSided: flat || rng.unit() < 0.3, strength: k, sand: world.sand)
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
                silt.emit(at: pt + SIMD3(0, 0.6, 0) + dir * 0.8, velocity: v, radius: rng.range(1.2, 2.4), mass: min(0.8, 0.2 + sp / 50))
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
        for s in sleeves where s.state == .flat || s.state == .resting || s.state == .knocked || s.state == .propped {
            let acc = silt.haze(x: s.body.x.x, z: s.body.x.z, radius: physics.half * 1.3)
            s.deposit = min(0.45, s.deposit + acc * dt * (s.state == .flat ? 0.0025 : 0.0009))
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
        (prof ? [String(format: "prof: solver %.0f ms, bubbles+grains %.0f ms, silt %.0f ms (peak %d particles), deposits %.0f ms, geometry %.0f ms", profTimes[0], profTimes[1], profTimes[2], silt.peak, profTimes[3], profTimes[4])] : []) +
        sleeves.map { s in
            let b = s.body
            let spotName = s.spot >= 0 && s.spot < spots.count ? spots[s.spot].name : "-"
            return String(format: "sleeve %d %@ state=%@ entry=%.2f land=%.2f fall=%.2fs settled=%.2f lean=%.1f normalZ=%.2f up=(%.2f,%.2f,%.2f) pos=(%.1f,%.1f,%.1f) readable=%@ spot='%@'%@",
                          s.id, s.arrival.rawValue, "\(s.state)", s.entryTime, s.landTime, s.landTime - s.entryTime, s.settledTime,
                          leanDegrees(b), b.normal.z, b.up.x, b.up.y, b.up.z, b.x.x, b.x.y, b.x.z,
                          readable(s) ? "yes" : "NO", spotName, s.fallback ? " FALLBACK" : "")
        }
    }

    /// The outcome check (`--sleeve-check`): at rest, cover facing the viewer, 60 degrees or steeper (or the
    /// arrival's own propped angle for a knocked one), and nothing in front of the art.
    func readable(_ s: Sleeve) -> Bool {
        let b = s.body
        guard s.state == .resting || s.state == .propped else { return s.state == .buried || s.state == .flat }
        let minLean: Float = s.state == .propped ? 18 : 60
        return leanDegrees(b) >= minLean && b.normal.z > 0.35 && !coverHidden(center: b.x, q: b.q)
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
