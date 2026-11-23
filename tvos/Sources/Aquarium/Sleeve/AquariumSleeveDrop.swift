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

    /// Arrivals left out of the random mix per layout: anything that did not end readable on 10 of 10 seeds in
    /// `--sleeve-check` at the 47 cm sleeve with a sleeve already standing (round 3, 2026-11-11; it retires as the new
    /// one enters). Stack and knock are retired everywhere (one album in view); tumble is out everywhere (a thin
    /// board flutters, it does not turn over; see `chooseArrival`). They still run when forced.
    public static var excludedArrivals: [AquariumLayoutChoice: Set<Arrival>] = [
        // (round 3c, 2026-11-12: lean, glide and dive 10 of 10 everywhere except glide on A, 9: one fell back to
        // the weak wood spot and bedded unreadable)
        // (round 4, Justin 2026-11-12: "Don't be afraid to allow fish or layout to be in front of the album. Looks
        // more real if its not perfect every time": glide is back on A; tumble stays out for physics, stack and
        // knock for one album)
        .a: [.tumble, .stack, .knock],
        .c: [.tumble, .stack, .knock],
        .d: [.tumble, .stack, .knock],
        .e: [.tumble, .stack, .knock],
        .f: [.tumble, .stack, .knock],   // round 4 environments (the remote stream's sleeve check; see README)
        .g: [.tumble, .stack, .knock],
        .h: [.tumble, .stack, .knock],
        // album landing: the reef only takes dives. Its one spot is the spire's front under the host anemone: a lean or a
        // glide comes in at the crown's height from the side and passed through the tentacles, and came down 5 to 10 cm
        // in front of its spot (then stood on its foot with nothing behind it); a dive is let go over the spot and
        // comes straight down in front of the crown onto its foot
        .i: [.tumble, .stack, .knock, .lean, .glide],
        .j: [.tumble, .stack, .knock],
        .k: [.tumble, .stack, .knock],
    ]

    /// Authored spots that do not hold the 47 cm sleeve readable (round 3, `--sleeve-check`, 10 seeds): the plate
    /// beds in a few degrees flatter and a few cm deeper than planned and a twig or the anubias crosses the art
    /// (A's wood), or it never settles against the stone (E's centre stone). Used only while another spot is free.
    /// Round 4c: layouts where only the authored spots are used (no scanned extra lean spots).
    /// (Album landing: the reef scans as well. Its one authored spot leans on the spire under the host anemone, and a
    /// 47 cm card leaning there always has its top edge in the crown; the scanned spots are kept clear of every
    /// anemone, fan and cave mouth, `KeepOut`.)
    public static var authoredSpotsOnly: Set<AquariumLayoutChoice> = [.g]

    // (round 4: the weak spots are back in the mix; albumlook round 8: layout D's stone under the driftwood arch is weak
    // again: the arch wood over a board resting there leaves the tongs no grip, and the old album left by the invisible
    // pull, 3 of 13 Bright Water exits; it is taken only when no other spot is free)
    public static var weakSpots: [AquariumLayoutChoice: Set<String>] = [.d: ["lean on the stone under the arch"]]

    /// How a sleeve flies on the way down (set from the arrival).
    struct FallStyle {
        /// Falling-leaf swing: amplitude (rad) and period (s) ranges.
        // round 3b: a 47 cm board 4 mm thick with a record in it flutters slowly: the pendulum-like estimate
        // 2 pi sqrt(L / g') with g' the reduced gravity (about 265 cm/s2) gives about 2.6 s; it was 1.4 to 2 s
        var swayAmp: ClosedRange<Float> = 0.34...0.48
        var swayPeriod: ClosedRange<Float> = 2.2...2.8
        /// Release pitch range (rad from horizontal) and roll range about the normal.
        var pitch: ClosedRange<Float> = 0.45...1.2
        var roll: ClosedRange<Float> = -0.4...0.4
        /// Held roll about the normal until touchdown (corner first), and the steepest the glide may go.
        var cornerRoll: Float = 0
        var minGlide: Float = 26 * .pi / 180   // (round 3c: was 40; flatter, so the board shows edge-on as it sinks)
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
            case .lean:
                // (round 3c: let go nearly flat, so it sinks with its face foreshortened and planes, edge-first,
                // pitching up into its lean only over the last 20 cm; released steep it fell face-on)
                f.pitch = 0.22...0.55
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
    /// Round 4: the random term in the pose score (was 1.2): variety over the best view; a board may rest partly
    /// behind a stone, a branch or plants. AQ_SLEEVE_VARIETY=x overrides.
    public var variety: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_VARIETY"] ?? "") ?? 3.5
    /// Round 4: how much of the art may be behind the layout (rays of 49 that meet stone, wood or anubias) and what
    /// that costs in the pose score (against `variety`, the random term).
    public var partlyHiddenAllow = 18
    /// Round 4 (stutter): at most one costly cover check per update across all sleeves.
    private var hideChecksLeft = 1
    public var partlyHiddenCost: Float = 0.8
    /// Off for cost checks (AQ_OFF=silt).
    public var siltEnabled: Bool { get { silt.enabled } set { silt.enabled = newValue } }
    public private(set) var events: [Event] = []
    /// Log events to stdout (look development).
    public var log = ProcessInfo.processInfo.environment["AQ_SLEEVE_LOG"] != nil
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
    private lazy var flowCache = AquariumFlowCache(tank: tank)
    private var baseAmbHigh = SIMD4<Float>(repeating: 0), baseAmbLow = SIMD4<Float>(repeating: 0)

    /// QA D8: the particles (silt, bubbles, grains) and the drops are lit by uniforms, not by SceneKit's lights, so
    /// they did not follow the tank's mood: in the dark tanks the silt glowed white. Each update they take the key's
    /// current strength, the surround's level for their ambient, and the water's haze.
    private func followMood() {
        guard let sc = scene else { return }
        let k = Float(sc.lighting.key.intensity) / 1000
        fx.uniforms.key.x = 1.0 * k; fx.uniforms.key.y = 0.975 * k; fx.uniforms.key.z = 0.94 * k
        // (the surround's level times the key's: in the moonlit and actinic tanks the camera does not lift the
        // sprites, so their ambient must fall with the light as the lit materials' does)
        let level = max(0.12, min(1, k / 1.5))
        let amb = Float(sc.scene.lightingEnvironment.intensity) / 2.4 * level
        fx.uniforms.ambHigh = SIMD4(baseAmbHigh.x * amb, baseAmbHigh.y * amb, baseAmbHigh.z * amb, baseAmbHigh.w)
        fx.uniforms.ambLow = SIMD4(baseAmbLow.x * amb, baseAmbLow.y * amb, baseAmbLow.z * amb, baseAmbLow.w)
        fx.uniforms.haze = SIMD4(sc.medium.haze, tank.waterline)
        net.drops.lightLevel = min(1, max(0.05, k / 1.5 * 0.7 + amb * 0.3))
        // the cloud's sunlit side scaled by the level once more (silt.w): its caustic-lit top still read as a lamp under
        // the moonlit and actinic moods
        fx.uniforms.silt.w = level
        if ProcessInfo.processInfo.environment["AQ_MOOD_DEBUG"] != nil, Int(simTime) % 5 == 0, Int(simTime * 30) % 30 == 0 {
            print(String(format: "mood dbg t=%.1f key %.3f env %.3f level %.3f silt %d", simTime, k, amb, level, silt.particles.count))
        }
    }
    private var siltTick = 0
    private var solverSteps = 0, solverReportAt: Float = 0
    /// Round 4: the net that lifts the old album out (AquariumNet.swift).
    let net: AquariumNet
    /// Overnight build: the other exit, no net: the album pulled straight out by an invisible grip
    /// (AquariumSleevePull.swift). Which one takes each old album: `AquariumSleeveExit`.
    let pull: AquariumSleevePull
    /// 2026-11-22: the default exit, long green tongs held by an unseen hand (AquariumSleeveTongs.swift).
    let tongs: AquariumSleeveTongs
    /// The net's share of the last update (ms): its step, its visuals (AQ_SLEEVE_HITCH prints them).
    public private(set) var netStepMs: Double = 0, netVisMs: Double = 0
    /// QA invariants: albums removed while still in view (should stay 0).
    public private(set) var removedInView = 0
    /// Tongs visits that found no grip and fell back to the pull (expected 0).
    public private(set) var tongsFallbacks = 0
    private let dents: AquariumSandDents
    private let baseSand: AquariumHeightGrid
    private let buildVisuals: Bool
    private var rng: AquariumRandom
    private var sleeves: [Sleeve] = []
    private var pending: [(time: Float, sleeve: Sleeve)] = []
    private var bigWait: [Int: Float] = [:]   // (albumfish r5: when each pending album began waiting for the big animals)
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
    /// Live: `place` puts the sleeve at rest (round 2 behaviour) instead of dropping it in.
    public var placeAtRestLive = false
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
        /// Albumlook round 7: the animals longer than about 8 cm (true cm position, length), as they were when the plan
        /// was asked for: a landing whose way down or rest pose holds one costs more (it goes elsewhere when it can).
        var bigAnimals: [(p: SIMD3<Float>, L: Float)] = []
        init(sleeves: [Sleeve], rng: AquariumRandom) { self.sleeves = sleeves; self.rng = rng }
        var visible: [Sleeve] { sleeves.filter { $0.state != .buried && $0.state != .netted } }
        func occupants(_ spot: Int) -> [Sleeve] { visible.filter { $0.spot == spot && ($0.state == .resting || $0.state == .falling) } }
    }

    final class Sleeve {
        let id: Int
        var track: Track
        var model: AquariumSleeveModel?
        let body: AquariumSleeveBody
        var arrival: Arrival = .lean
        enum State { case falling, resting, knocked, propped, netted, buried }   // (round 4: retiring, flat and hauled went with the burial)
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
        var vLow = SIMD3<Float>(repeating: 0)
        var siltAmount: Float = 0
        var deposit: Float = 0
        var dropTime: Float = 0
        var hitCooldown: [Float]
        var squeezeClock: Float = 0
        var bracedTime: Float = -1
        /// The plan had to settle for a pose that is not fully readable, or a different arrival.
        var fallback = false
        var style = FallStyle()
        /// Knock: the standing sleeve this one strikes, and where that one will end (propped low, aside).
        weak var knockVictim: Sleeve?
        var propTarget: (center: SIMD3<Float>, q: simd_quatf)?
        /// Round 4: when the net took it (-1 while it stands), and when its face was turned away from the room
        /// for good (the one-album check, `--sleeve-check`'s netted= and hidden=).
        var retireStart: Float = -1
        var shadeStamped = false
        var shadeLine: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) = (.zero, .zero, .zero)
        /// When the old cover stopped facing the room for good (or went under): the one-album check.
        var hiddenTime: Float = -1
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
        /// Round 4 (owner: "not perfect every time"): about one landing in three is not the textbook lean: a shallow
        /// or a steep lean, turned well off the glass, set deep among the plants or behind a stone's edge, part of the
        /// art crossed by leaves or rock (most of it still seen). Seeded per song; AQ_SLEEVE_IMPERFECT=1|0 forces it.
        var imperfect = false
        var imperfectOff = false
        /// Imperfect, flat: it ends nearly flat on the gravel, face up (about one imperfect landing in three).
        var flat = false
        /// Round 4 (stutter): the rest checks are rate limited and the ease off a stone is spread over updates.
        var lastHideCheck: Float = -10
        var easeLeft = 0
        /// Album landing: caught on the rock above its spot (still, touching the hardscape, well above its resting
        /// height) since this time; after a moment the steering lets go and the contacts and gravity decide.
        var stuckSince: Float = -1
        var handOff = false
        var handOffTime: Float = -1
        /// Albumlook round 7: spots this song will not take (a big animal stayed in the way: re-planned), the old album's
        /// spot(s) as of the first plan, and how many re-plans so far.
        var bannedSpots = Set<Int>()
        var leavingSpots = Set<Int>()
        var replans = 0
        var replanSeen: Float = -1
        /// Albumlook round 2: held in view above the water for a moment before it is let go (a hand above the frame):
        /// until `holdUntil` the body sits at its planned release pose plus a small hand sway, asleep (no physics, zero
        /// velocity published); then the planned release state is restored exactly and it falls as planned.
        var holdStart: Float = -1, holdUntil: Float = -1
        var release: (x: SIMD3<Float>, q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>)?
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
        net = AquariumNet(scene: scene, buildVisuals: buildVisuals)
        pull = AquariumSleevePull(tank: scene.tank, drops: net.drops)
        tongs = AquariumSleeveTongs(scene: scene, drops: net.drops, buildVisuals: buildVisuals)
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
        baseAmbHigh = fx.uniforms.ambHigh; baseAmbLow = fx.uniforms.ambLow
        // (QA D8: the silt takes the colour of the bed it comes from: white coral sand on the reef, the dark floor of
        // the jelly tank, grey-brown gravel elsewhere)
        switch scene.options.layout {
        case .i: fx.uniforms.silt = SIMD4(0.78, 0.75, 0.68, 1)
        case .j: fx.uniforms.silt = SIMD4(0.16, 0.15, 0.15, 1)
        default: fx.uniforms.silt = SIMD4(0.46, 0.42, 0.36, 1)
        }
        // the one-time scan for extra lean spots runs here, at scene build, not at the first drop
        _ = ground
        _ = spots
        if ProcessInfo.processInfo.environment["AQ_SLEEVE_FLATSCAN"] != nil { flatScan() }
        if asynchronous && buildVisuals {
            let m = AquariumSleeveModel(cover: nil, title: "Aquarium", artist: "", physics: physics, seed: 1, scene: scene)
            m.node.simdPosition = SIMD3(0, scene.sandHeight(x: 0, z: -30) - 2, -30)
            m.node.simdOrientation = AquariumSleevePose.flat(yaw: 0)
            node.addChildNode(m.node)
            scene.markSleeve(m.node)
            primerModel = m
        }
        installNet(scene: scene)
        // the flow cache filled at build (not in the first update)
        flowCache.refresh(time: 0, budget: 0) { [weak scene] p, tt in scene?.flowField.flow(at: p, time: TimeInterval(tt)) ?? .zero }
    }

    // MARK: public API

    /// Schedule a drop of `track` at scene time `time` (seconds). The art is prepared now, so the sleeve
    /// is ready the moment it enters. `arrival` nil chooses by the track's hash.
    public func drop(_ track: Track, at time: TimeInterval, arrival: Arrival? = nil) {
        if ProcessInfo.processInfo.environment["AQ_SLEEVE_MEMLOG"] != nil {
            print("sleeves: " + sleeves.map { "\($0.id):\($0.state)\($0.model == nil ? "" : "+m")" }.joined(separator: " "))
        }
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
            // live (the app): the first sleeve no longer pops in at rest when its art is ready; it drops in
            // properly a moment after the tank has faded in (round 3). `placeImmediately` keeps the old way.
            s.placeOnly = placeAtRestLive
            s.dropTime = simTime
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
        // QA (round 4, D21): Night Reef's arrival album found no free lean and had nothing to stack on, so place()
        // returned false and the tank showed no album until the next song. The same fallbacks as a drop: any lean
        // spot (taken or not), then lying nearly flat on the gravel.
        if plan == nil { plan = planLean(ctx: ctx, for: s, preferFree: false) }
        if plan == nil, let pose = planFlat(ctx: ctx, for: s, ignore: []) { plan = (-1, pose) }
        guard let (spot, pose) = plan else { if log { print("  place: no pose at all") }; return false }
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
        if s.state == .resting { s.settledTime = simTime }
        s.contactTime = 0
        s.entered = true; s.fullyIn = true
        s.body.immersion = 1
        activate(s)
    }

    /// AQ_SLEEVE_HITCH=ms: print every update slower than that, split into physics, visuals and effects.
    let noWalls = ProcessInfo.processInfo.environment["AQ_NOWALLS"] != nil
    let hitchMs = Double(ProcessInfo.processInfo.environment["AQ_SLEEVE_HITCH"] ?? "")

    public func update(context: AquariumContext) {
        let h0 = hitchMs != nil ? DispatchTime.now().uptimeNanoseconds : 0
        var hPhys: UInt64 = 0, hVis: UInt64 = 0
        var hSolver: UInt64 = 0, hPost: UInt64 = 0, hPart: UInt64 = 0, hPend: UInt64 = 0, hPre: UInt64 = 0, hSilt: UInt64 = 0
        defer {
            if let lim = hitchMs {
                let tot = Double(DispatchTime.now().uptimeNanoseconds - h0) / 1e6
                if tot > lim { print(String(format: "sleeve hitch t=%.2f: %.1f ms (physics %.1f: splashes+ease %.1f, pending %.1f, solver %.1f, post %.1f, bubbles %.1f, silt %.1f, net %.1f; sleeve visuals %.1f incl. net %.1f, effects %.1f)", context.time, tot, Double(hPhys - h0) / 1e6, Double(hPre) / 1e6, Double(hPend) / 1e6, Double(hSolver) / 1e6, Double(hPost) / 1e6, Double(hPart) / 1e6, Double(hSilt) / 1e6, netStepMs, Double(hVis - hPhys) / 1e6, netVisMs, tot - Double(hVis - h0) / 1e6)) }
            }
        }
        let t = Float(context.time)
        let flowField = context.flow
        // (AQ_SLEEVE_LOG in the app: stdout is block-buffered and lost when the harness terminates the app)
        defer { if log { fflush(stdout) } }
        if t < simTime - 1e-4 { return }
        buildKeepOut()   // no rewinding: the drop is integrated state
        // (round 3: the primer stays, shrunk to a few millimetres under the sand: with no sleeve in the mirror
        // passes SceneKit drops their compiled sleeve pipelines, and the next sleeve to appear stalled them for
        // 0.3 to 0.8 s at its entry; one tiny buried draw keeps them warm)
        if let pm = primerModel, t > 3, pm.node.simdScale.x > 0.5 { pm.node.simdScale = SIMD3(repeating: 0.02) }
        // the silt stays out of the mirror passes (cost; attaching the component marked it reflected)
        if silt.node.categoryBitMask != 1 { silt.node.categoryBitMask = 1; siltCopies.forEach { $0.categoryBitMask = 1 } }
        let dt = physics.substep
        var world = AquariumSleeveWorld(
            tank: tank,
            sand: { [baseSand, dents] x, z in baseSand.height(x, z) + dents.offset(x: x, z: z) },
            hardscape: { [weak self] p in self?.groundDistance(p) ?? 1e3 },
            flow: { [weak self] p in flowField.flow(at: p, time: TimeInterval(self?.simTime ?? 0)) },
            dig: { [dents] x, z, d in dents.dig(x: x, z: z, depth: d) })
        if noWalls { world.walls = false }
        currentWorld = world
        // the particles, the silt and the loose sticker read the flow from a coarse cache refreshed a little each
        // update (round 4, the stutter: on F and H a flow sample is costly, and the silt step alone took up to 22 ms)
        flowCache.refresh(time: t, budget: 24) { p, tt in flowField.flow(at: p, time: TimeInterval(tt)) }
        let cachedFlow: (SIMD3<Float>) -> SIMD3<Float> = { [flowCache] p in flowCache.sample(p) }
        let pre0 = DispatchTime.now().uptimeNanoseconds
        consumeSplashes(world: world)
        hideChecksLeft = 1
        // the ease off a stone the baked field let the board sink into: one cheap twig test per update
        if let e = sleeves.first(where: { $0.easeLeft > 0 && $0.state == .resting }) {
            e.easeLeft -= 1
            let th = throughAt(e.body.x, e.body.q)
            if th.hit {
                // album landing: stood up a little about its foot (it stays on the bed) rather than slid off its foot
                // along its face: on the reef the spire's rock showed through the card's face near its top
                // (-0.6 cm on the exact rock), and 12 slides of 0.25 cm were not enough
                // (albumlook round 4: a stone through the LOWER half barely moves when the board stands up about its foot,
                // and 30 steps ran out with a rock tip through the cover on Cardinal Stream: low hits slide the whole board
                // forward along its face normal instead, the foot on the bed; up to 80 steps)
                let b = e.body
                if th.ly > -physics.half * 0.2 && leanDegrees(b) < 84 {
                    let foot = b.x - b.up * physics.half
                    let r = simd_quatf(angle: 0.6 * .pi / 180, axis: b.right)
                    b.x = foot + r.act(b.x - foot); b.q = simd_normalize(r * b.q)
                } else {
                    var fwd = SIMD3<Float>(b.normal.x, 0, b.normal.z)
                    fwd = simd_length(fwd) > 1e-3 ? simd_normalize(fwd) : SIMD3(0, 0, 1)
                    b.x += fwd * 0.25
                }
                if e.easeLeft == 0 { logClearance(e, "still through after easing") }
            } else {
                e.easeLeft = 0; logClearance(e, "at rest")
                if !tongsCanGrip(center: e.body.x, q: e.body.q) { print("Aquarium: album \(e.id) at rest: WARNING no edge the tongs can take (wood or rock over every edge)") }
            }
        }
        hPre = DispatchTime.now().uptimeNanoseconds - pre0
        while simTime + dt <= t + 1e-6 {
            simTime += dt
            let pe0 = DispatchTime.now().uptimeNanoseconds
            entering: while let first = pending.first, first.time <= simTime {
                let s = first.sleeve
                // a quick skip: a newer song is due already, so this one never drops (one net, one album)
                if pending.count > 1, pending[1].time <= simTime {
                    pending.removeFirst()
                    cancel(s)
                    continue
                }
                // planned now, while the old album still stands (so the new one goes to another spot)
                if !asynchronous {
                    if s.prep != .planned {
                        let ctx = PlanContext(sleeves: sleeves, rng: rng)
                        let ok = plan(s, ctx: ctx)
                        rng = ctx.rng
                        s.prep = ok ? .planned : .failed
                    }
                    if s.prep == .failed { pending.removeFirst(); continue }
                } else {
                    prepLock.lock(); let st = s.prep; prepLock.unlock()
                    if st == .failed { pending.removeFirst(); continue }
                    if st != .planned {
                        if !s.planRequested { requestPlan(s) }
                        break entering
                    }
                }
                // round 4: the old album leaves in the net first; this one is let go once the net is clear
                if !gateOpen(for: s) { break entering }
                // (round 7: a new plan is published to the fish for 0.3 s before the gate trusts their answer about it)
                if s.replans > 0 {
                    if s.replanSeen < 0 { s.replanSeen = simTime }
                    if simTime - s.replanSeen < 0.3 { break entering }
                }
                // albumfish r5: not let go while a big animal is in the planned way down (at most 4 s; it is still above the frame)
                if !s.placeOnly, let sc = scene, let fear = FishAlbumFear.of(sc), !fear.corridorClear() {
                    let w0 = bigWait[s.id] ?? simTime; bigWait[s.id] = w0
                    if FishAlbumFear.trace && w0 == simTime { FishAlbumFear.say(String(format: "albumfear: release held for a big animal t=%.2f", simTime)) }
                    if w0 == simTime { print(String(format: "Aquarium: album %d gate wait begins t=%.2f (spot '%@')", s.id, simTime, s.spot >= 0 ? spots[s.spot].name : "flat")) }
                    if simTime - w0 < 4 { break entering }
                    // albumlook round 7: still in the way after 4 s: this spot is not taken for this song; plan another
                    // (the board has not been shown, so the change is invisible), wait again; after two re-plans it goes
                    if asynchronous && s.replans < 2 {
                        s.replans += 1
                        if s.spot >= 0 { s.bannedSpots.insert(s.spot) }
                        s.bannedSpots.formUnion(s.leavingSpots)
                        print(String(format: "Aquarium: album %d re-planned (%d) t=%.2f: a big animal stayed in the way to '%@'", s.id, s.replans, simTime, s.spot >= 0 ? spots[s.spot].name : "flat"))
                        bigWait[s.id] = nil; s.replanSeen = -1
                        prepLock.lock(); s.prep = .built; prepLock.unlock()
                        s.planRequested = false
                        break entering
                    }
                    print(String(format: "Aquarium: album %d let go regardless t=%.2f (a big animal still in the way after %d re-plans)", s.id, simTime, s.replans))
                    if FishAlbumFear.trace { FishAlbumFear.say(String(format: "albumfear: release after the 4 s wait t=%.2f", simTime)) }
                }
                pending.removeFirst()
                if s.placeOnly { launchPlaced(s) } else { launch(s) }
            }
            if hitchMs != nil { hPend += DispatchTime.now().uptimeNanoseconds - pe0 }
            // albumlook round 2: the held album sways in the hand, then is let go in its exact planned release state
            for h in sleeves where h.holdUntil >= 0 {
                guard let r = h.release else { h.holdUntil = -1; continue }
                if simTime >= h.holdUntil {
                    h.body.x = r.x; h.body.q = r.q; h.body.v = r.v; h.body.w = r.w
                    h.body.asleep = false; h.body.restTime = 0
                    h.holdUntil = -1; h.release = nil
                } else {
                    let u = (simTime - h.holdStart) / max(0.01, h.holdUntil - h.holdStart)
                    let env = sin(Float.pi * u)   // eases in and out: exactly the release pose when it is let go
                    let ph = simTime * 6.3 + Float(h.id)
                    h.body.x = r.x + SIMD3(0.35 * sin(ph * 0.7), 0.25 * sin(ph * 1.3), 0.2 * sin(ph * 0.9)) * env
                    h.body.q = simd_normalize(simd_quatf(angle: 0.025 * sin(ph * 0.8) * env, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: 0.02 * sin(ph * 1.1) * env, axis: SIMD3(1, 0, 0)) * r.q)
                }
            }
            let live = sleeves.filter { $0.state != .buried && $0.state != .netted }
            let pt0 = (prof || hitchMs != nil) ? DispatchTime.now().uptimeNanoseconds : 0
            // (a sleeve being buried moves on its own, down into the bed: no contacts for it)
            let solid = live
            if solid.contains(where: { !$0.body.asleep }) {
                solverSteps += 1
                let steers: [AquariumSleeveSteer?] = solid.map { s in { [unowned self] b, time in self.steer(s, b, time) } }
                solver.step(solid.map(\.body), world: world, time: simTime, steer: steers)
            }
            let ps0 = DispatchTime.now().uptimeNanoseconds
            if hitchMs != nil { hSolver += ps0 - pt0 }
            if prof { profTimes[0] += Double(DispatchTime.now().uptimeNanoseconds - pt0) * 1e-6 }
            for s in live where s.holdUntil < 0 { postStep(s, world: world) }
            if hitchMs != nil { hPost += DispatchTime.now().uptimeNanoseconds - ps0 }
            particleClock += dt
            // (round 4, the stutter: the bubbles, grains and silt step at 60 Hz, was 120; half the cost, same look)
            let pdt: Float = 1.0 / 60
            if particleClock >= pdt {
                particleClock -= pdt
                let hosts: [AquariumSleeveBody?] = sleeves.map { $0.state == .buried ? nil : $0.body }
                let p1 = DispatchTime.now().uptimeNanoseconds
                particles.step(dt: pdt, flow: cachedFlow, sand: world.sand, hosts: hosts, half: physics.half, halfThick: physics.thickness / 2)
                let p2 = prof ? DispatchTime.now().uptimeNanoseconds : 0
                let ps1 = DispatchTime.now().uptimeNanoseconds
                if hitchMs != nil { hPart += ps1 - p1 }
                // (the silt at 30 Hz: slow, soft clouds; it was the largest share of the frames after a landing)
                siltTick += 1
                if siltTick % 2 == 0 {
                    silt.step(dt: pdt * 2, time: simTime, flow: cachedFlow, sand: world.sand) { [dents] x, z, m, r in dents.deposit(x: x, z: z, amount: m * 0.05, radius: r) }
                }
                let p3 = DispatchTime.now().uptimeNanoseconds
                if hitchMs != nil { hSilt += p3 - ps1 }
                depositOnSleeves(dt: pdt)
                if prof {
                    let p4 = DispatchTime.now().uptimeNanoseconds
                    profTimes[1] += Double(p2 - p1) * 1e-6; profTimes[2] += Double(p3 - p2) * 1e-6; profTimes[3] += Double(p4 - p3) * 1e-6
                }
            }
        }
        let n0 = DispatchTime.now().uptimeNanoseconds
        stepNet(t, world: world)
        stepPeel(t, world: world)
        netStepMs = Double(DispatchTime.now().uptimeNanoseconds - n0) / 1e6
        if hitchMs != nil { hPhys = DispatchTime.now().uptimeNanoseconds }
        // round 3: how much contact physics runs (sub-steps a second with any board awake), printed every 10 s, so a board
        // that never settles shows; and no board stays awake on the bed for more than 12 s after it landed: the steering
        // or a slow creep held three Bright Water boards awake at 600 Hz for a whole song
        // (round 4: only a board that is clear of stone and wood; one the contacts are still pushing out stays awake)
        for b in sleeves where b.state == .falling && b.landTime > 0 && simTime - b.landTime > 12 && !b.body.asleep && b.holdUntil < 0 && !throughAt(b.body.x, b.body.q).hit {
            b.body.asleep = true; b.body.v = .zero; b.body.w = .zero
            print(String(format: "Aquarium: album %d still awake 12 s after landing: put to rest", b.id))
        }
        if simTime - solverReportAt >= 10 {
            let awake = sleeves.filter { !$0.body.asleep && $0.state != .buried }.map { "\($0.id) \($0.state)" }
            print(String(format: "Aquarium: sleeve contacts %.0f sub-steps/s over the last 10 s; awake now: %@", Float(solverSteps) / (simTime - solverReportAt), awake.isEmpty ? "none" : awake.joined(separator: ", ")))
            solverSteps = 0; solverReportAt = simTime
        }
        // obstacles for the fish: every sleeve in the water
        // albumfish (read only): the next album's planned release point and rest pose, from the moment it is planned, so
        // the slow animals can drift off its way long before it is held over the water
        if let sc = scene, let fear = FishAlbumFear.of(sc) {
            var plan: FishAlbumFear.Plan? = nil
            if let s = pending.first?.sleeve, !s.placeOnly {
                prepLock.lock(); let ok = s.prep == .planned; prepLock.unlock()
                if ok, let t = s.target { plan = .init(release: s.body.x, rest: t.center, q: t.q, half: SIMD3(physics.half, physics.half, physics.thickness / 2 + 0.3)) }
            }
            fear.publishPlan(plan, time: Double(simTime))
        }
        scene?.movingObstacles = sleeves.compactMap { s in
            // (albumlook round 2: from the first frame it is in view: held over the water, and falling to it)
            guard s.state != .buried, s.body.immersion > 0.05 || (s.state == .falling && !s.entered) else { return nil }
            let moving = (s.state == .falling && s.contactTime < 0) || s.state == .knocked || s.state == .netted
            return AquariumMovingObstacle(center: s.body.x, orientation: s.body.q,
                                          half: SIMD3(physics.half, physics.half, physics.thickness / 2 + (moving ? 3.0 : 0.3)),   // (round 6: a falling board keeps fish 3 cm off its faces)
                                          // (a board carried by the tongs or the pull keeps `asleep` (out of the solver) but moves:
                                          // its real velocity, so animals can read its path)
                                          velocity: (s.body.asleep && s.state != .netted) ? .zero : s.body.v, falling: moving)
        } + (net.obstacle.map { [$0] } ?? []) + tongs.obstacles
        // the plants bend away from every sleeve in the water: five pushers over the plate (centre and the
        // middles of the four quarters), each reaching a little past its patch of board; a falling sleeve
        // carries its own velocity so leaves flick aside, a resting one holds them parted
        if let sc = scene {
            for s in sleeves where s.state != .buried && s.body.immersion > 0.05 {
                let b = s.body
                // (album landing: four, one over each quarter, each reaching its quarter's far corner: the TV has four
                // plant slots, so the fifth (the centre) took one and left a quarter of the card with nothing pushing
                // the leaves behind it aside; a leaf tip showed through a resting card in Bright Water)
                let q = physics.half * 0.5
                for l in [SIMD3<Float>(q, q, 0), SIMD3(-q, q, 0), SIMD3(q, -q, 0), SIMD3(-q, -q, 0)] {
                    let p = b.world(l)
                    sc.plantPushers.append(AquariumPlantPusher(position: p, radius: physics.half * 0.75 + 2.5,
                                                               velocity: (b.asleep && s.state != .netted) ? .zero : b.velocity(at: p)))
                }
                // album landing: the host anemone reads one body, the nearest; the five discs above miss the plate's
                // corners and edges, so a card brushing the crown is also handed over as its point nearest the crown
                // (the tentacles bend away from it and the crown pulls in, never through the card)
                if let reef = sc.plantBed?.reef {
                    func nearest(_ x: SIMD3<Float>) -> SIMD3<Float> {
                        var l = b.q.inverse.act(x - b.x)
                        l.x = max(-physics.half, min(physics.half, l.x)); l.y = max(-physics.half, min(physics.half, l.y)); l.z = 0
                        return b.world(l)
                    }
                    var extra = 0
                    if let hc = reef.hostCrown {
                        let p = nearest(hc.centre)
                        if simd_length(p - hc.centre) < hc.crownRadius + 8 {
                            sc.plantPushers.append(AquariumPlantPusher(position: p, radius: 6, velocity: b.asleep ? .zero : b.velocity(at: p)))
                            extra += 1
                        }
                    }
                    // every other anemone (and worm) the card is brushing
                    for o in reef.obstacles where o.softness > 0.01 && extra < 4 {
                        let c = o.base + SIMD3(0, o.height * 0.5, 0)
                        guard simd_length(c - b.x) < physics.half * 1.45 + o.radius + 8 else { continue }
                        let p = nearest(c)
                        if simd_length(p - c) < o.radius + 6 {
                            sc.plantPushers.append(AquariumPlantPusher(position: p, radius: 6, velocity: b.asleep ? .zero : b.velocity(at: p)))
                            extra += 1
                        }
                    }
                }
            }
        }
        if let sc = scene { sc.plantPushers += net.pushers + tongs.pushers }
        // visuals
        for s in sleeves {
            if s.retireStart >= 0 {
                let cd = simd_normalize(SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale) - s.body.x)
                if s.state == .buried { if s.hiddenTime < 0 { s.hiddenTime = t } }
                else if simd_dot(s.body.normal, cd) > -0.02 { s.hiddenTime = -1 } else if s.hiddenTime < 0 { s.hiddenTime = t }
            }
            guard let m = s.model else { continue }
            if s.state == .buried {
                // integration, round 3: a buried sleeve lets go of its model (geometry, art textures) and its cover
                // image; before, every song's sleeve stayed in memory (the app grew by about 45 MB a song)
                if m.node.parent != nil { m.node.removeFromParentNode() }
                m.airCopy?.removeFromParentNode()
                // and the images in its materials: SceneKit's texture caches otherwise keep the cover, sticker and
                // print images (about 30 MB a song) alive after the nodes are gone
                for root in [m.node, m.airCopy].compactMap({ $0 }) { AquariumSleeveDrop.releaseImages(root) }
                s.model = nil; s.track.cover = nil
                continue
            }
            m.node.simdPosition = s.body.x
            m.node.simdOrientation = s.body.q
            // round 5: the settle the eye expects: after it comes to rest the board rocks off its support once or twice,
            // about its foot, damped (drawn only: 2.2 degrees, gone in about 1.5 s)
            if AquariumSleeveModel.lookOn && s.state == .resting && s.settledTime > 0 && !s.flat && t - s.settledTime < 1.6 && t >= s.settledTime {
                let u = t - s.settledTime
                let ang = 2.2 * Float.pi / 180 * exp(-u / 0.42) * abs(sin(u * Float.pi / 0.62))
                let ft = s.body.x - s.body.up * physics.half
                let r = simd_quatf(angle: ang, axis: s.body.right)
                m.node.simdPosition = ft + r.act(s.body.x - ft)
                m.node.simdOrientation = simd_normalize(r * s.body.q)
            }
            // (albumlook: the sand under the foot, dent included, not under the centre: the foot is bedded in it)
            let foot = s.body.x - s.body.up * physics.half
            m.setBed(baseSand.height(foot.x, foot.z) + dents.offset(x: foot.x, z: foot.z))
            if let sc = scene { m.followLight(sc, bed: SIMD3(fx.uniforms.silt.x, fx.uniforms.silt.y, fx.uniforms.silt.z)) }
            // (attaching the component to the scene marks it reflected, which also adds bit 0: undo that)
            if m.node.categoryBitMask != AquariumScene.sleeveCategory | AquariumScene.reflectedCategory { scene?.markSleeve(m.node) }
            m.setSilt(s.siltAmount, bottomWeighted: s.state == .resting || s.state == .propped)

            // soaking: none while dry, then over a minute or so (placed sleeves have been in a while)
            // (albumlook: linear over a minute, so the soak creeping in from the edges shows within seconds)
            let wet: Float = !s.entered ? 0 : (s.entryTime < 0 ? 1 : (s.fullyIn ? min(1, max(0, t - s.entryTime) / 60) : 0))
            if abs(wet - s.wetShown) > 0.01 { m.setWet(wet); s.wetShown = wet }
            // above the water: the air copy (true depth, no haze), the water copy clipped at the surface
            // (round 4: and the old album lifted out in the net, from its top edge breaking the surface on)
            let crossing = (s.body.immersion < 0.999 && s.state == .falling && !s.fullyIn) || (s.state == .netted && netAboveWater(s))
            if crossing, let sc = scene {
                let air = m.makeAirCopy()
                if air.parent == nil { sc.airRoot.addChildNode(air); AquariumSleeveDrop.markAir(air); m.setWaterClip(true) }
                air.simdPosition = s.body.x
                air.simdOrientation = s.body.q
            } else if let air = m.airCopy, air.parent != nil {
                air.removeFromParentNode()
                m.setWaterClip(false)
            }
        }
        if hitchMs != nil { hVis = DispatchTime.now().uptimeNanoseconds }
        let n1 = DispatchTime.now().uptimeNanoseconds
        if buildVisuals, let sc = scene { net.updateVisuals(camera: sc.cameraNode.simdWorldPosition) }
        if buildVisuals, let sc = scene { tongs.updateVisuals(sc) }
        if buildVisuals, let pl = peel, !pl.gone, pl.stage != .resting || !peelDrawnAtRest { pl.updateGeometry(); peelDrawnAtRest = pl.stage == .resting }
        netVisMs = Double(DispatchTime.now().uptimeNanoseconds - n1) / 1e6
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
        followMood()
        if let c = scene?.caustics { c.ripples.removeAll { t - $0.t0 > 8 } }
    }

    /// AQ_SLEEVE_FLATSCAN=1: where a sleeve could lie flat on open sand (samples within 1.5 cm of the hardscape).
    private func flatScan() {
        var rows: [(Int, Float, Float, Float)] = []
        var x: Float = -tank.width / 2 + physics.half + 1
        while x <= tank.width / 2 - physics.half - 1 {
            for z: Float in stride(from: -tank.depth + physics.half + 1, through: -physics.half - 1, by: 2) {
                for yaw: Float in [0, 0.3, -0.3] {
                    let q = AquariumSleevePose.leaning(lean: .pi, yaw: yaw)
                    var hard = 0
                    for j in 0...6 { for i in 0...6 {
                        let l = SIMD3<Float>((Float(i) / 6 - 0.5) * physics.side * 0.95, (Float(j) / 6 - 0.5) * physics.side * 0.95, 0)
                        let p = SIMD3(x, 0, z) + q.act(l)
                        if groundDistance(SIMD3(p.x, baseSand.height(p.x, p.z) + 1.0, p.z)) < 1.5 { hard += 1 }
                    } }
                    rows.append((hard, x, z, yaw))
                }
            }
            x += 3
        }
        rows.sort { $0.0 < $1.0 }
        print("flat scan (hard samples of 49, x, z, yaw): " + rows.prefix(12).map { String(format: "%d @ (%.0f, %.0f, %.1f)", $0.0, $0.1, $0.2, $0.3) }.joined(separator: "; "))
    }

    /// The copy above the water (a fraction of a second, while it crosses the surface): lit like a sleeve but
    /// left out of the mirror passes (round 3: it made them compile a new variant at the moment of entry).
    static func markAir(_ node: SCNNode) {
        node.enumerateHierarchy { n, _ in n.categoryBitMask = AquariumScene.sleeveCategory | 1 }
    }

    /// Silt puffs right now (for cost reports).
    public var siltPuffCount: Int { silt.particles.count }
    public var siltPeak: Int { silt.peak }
    public var bubbleCount: Int { particles.bubbles.count }

    // MARK: ground and spots

    /// The ground, resolved once (round 3: the cast on every contact query was a tenth of the landing's cost).
    private var ground: AquariumSleeveGround? {
        if !groundResolved {
            groundResolved = true
            groundCache = (scene?.hardscape as? AquariumSleeveGround) ?? bareGround
            scapeCache = groundCache as? AquariumScape
        }
        return groundCache
    }
    private var groundResolved = false
    private var groundCache: AquariumSleeveGround?
    private var scapeCache: AquariumScape?

    /// Distance to the hardscape for contacts and the resting-pose solver (twigs included).
    private func groundDistance(_ p: SIMD3<Float>) -> Float {
        if let sc = scapeCache { return sc.contactDistance(to: p) - AquariumSleeveDrop.rockPad }
        return ground?.distance(to: p) ?? 1e3
    }
    /// Albumlook round 5: the drawn rock (and the reef's surface-net live rock) stands up to about a centimetre proud of
    /// the distance field the contacts, the pose solver and the planner use, so a board resting on the field showed rock
    /// chunks through its 5 to 8 mm face. Contacts and poses keep this far off the field (`AQ_SLEEVE_ROCKPAD`, cm).
    static let rockPad: Float = Float(ProcessInfo.processInfo.environment["AQ_SLEEVE_ROCKPAD"] ?? "") ?? 1.1

    /// The exact hardscape surface (twigs and rock tables), for checking solved poses.
    private func exactGroundDistance(_ p: SIMD3<Float>) -> Float {
        if let sc = scapeCache { return min(sc.exactDistance(to: p), sc.contactDistance(to: p)) - AquariumSleeveDrop.rockPad }
        return ground?.distance(to: p) ?? 1e3
    }

    /// Only used when the tank has no hardscape (`--bare`).
    private lazy var bareGround = AquariumOpenSandGround()

    /// The hardscape's authored spots, then the ones found by scanning it (built once, on first use).
    private var spots: [AquariumLandingSpot] {
        if let c = spotCache { return c }
        buildKeepOut()
        let authored = ground?.landingSpots ?? []
        // (round 7: no found spot on the reef's live rock: its drawn surface-net rock stands well proud of the contacts'
        // field, and boards there rested 2 to 6 mm inside it)
        let all = authored + discoverSpots(avoiding: authored).filter { !$0.name.contains("live rock") }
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
        // round 4c: layouts whose authored spots are the only ones (the reef: the album stands in the sand channel,
        // never on the host anemone's rock or in front of the reef)
        if let l = scene?.options.layout, AquariumSleeveDrop.authoredSpotsOnly.contains(l) { return [] }
        let t0 = Date()
        var found: [(score: Float, spot: AquariumLandingSpot)] = []
        var stats = [Int](repeating: 0, count: 5)
        var blockedBy: [String: Int] = [:]
        defer { if log && !blockedBy.isEmpty { print("  scanned lean poses refused for the keep-out: \(blockedBy.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))") } }
        let sand: (Float, Float) -> Float = { [baseSand] x, z in baseSand.height(x, z) }
        let support: (SIMD3<Float>) -> Float = { [weak self] p in self?.groundDistance(p) ?? 1e3 }
        let xMax = tank.width / 2 - physics.half - 2
        var x = -xMax
        while x <= xMax {
            // (album landing: where there are animals to keep clear of, also nearer the glass and further back, turned more)
            let yaws: [Float] = keepOut.isEmpty ? [-0.25, 0, 0.25] : [-0.5, -0.25, 0, 0.25, 0.5]
            let depths: [Float] = keepOut.isEmpty ? [physics.half * 0.9] : [physics.half * 0.55, physics.half * 0.9, physics.half * 1.25]
            for yaw in yaws { for depth in depths {
                let lean: Float = 72 * .pi / 180
                let base = SIMD3<Float>(x, 0, -depth)
                guard let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: physics.half * 0.8, physics: physics, sand: sand, support: support,
                                                                 exact: { [weak self] p in self?.exactGroundDistance(p) ?? 1e3 }) else { continue }
                stats[0] += 1
                guard insideTank(r.center, r.q) else { continue }
                if crushesAnemone(r.center, r.q) {
                    if log { blockedBy[keepOutBlocker(r.center, r.q) ?? "sand claim", default: 0] += 1 }
                    continue
                }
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
            } }
            x += 4
        }
        // best first, then thin out
        found.sort { $0.score < $1.score }
        var kept: [AquariumLandingSpot] = []
        // a found spot must leave a whole sleeve's width to every authored one and to the others it keeps: a
        // found spot between two authored ones would take both their places (the authored spots are what the
        // scape keeps clear of plants and decor, for the size the scene resolved)
        // album landing: where there are animals to keep clear of (the reef), the scanned spots only make room for the
        // authored lean spots that can still hold a card (the reef's centre rock cannot: its card always reaches into the
        // host's crown) and not for the open sand spot, or no scanned spot survives on a 144 cm tank
        var spacing = authored
        if !keepOut.isEmpty {
            spacing = authored.filter { a in
                guard a.kind.leans else { return false }
                let q = AquariumSleevePose.leaning(lean: a.leanAngle, yaw: a.yaw)
                let c = a.base + q.act(SIMD3<Float>(0, 1, 0)) * physics.half
                return !crushesAnemone(c, q)
            }
        }
        for f in found where !(spacing + kept).contains(where: { simd_length(SIMD2($0.base.x - f.spot.base.x, $0.base.z - f.spot.base.z)) < physics.side * 0.95 }) {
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
        s.body.warp = m.physicsWarp   // (albumlook: the drawn bow stays out of the physics)
        // live: shaders and textures ready before it enters (this runs on the preparation queue)
        if asynchronous {
            sc.markSleeve(m.node); sc.prepare(m.node)
            // round 3: the copy drawn above the water while it crosses the surface has its own shader variant
            // (no water medium); built and compiled here too, it was a 0.3 s stall at the moment of entry
            let air = m.makeAirCopy()
            AquariumSleeveDrop.markAir(air); sc.prepare(air)
        }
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
    /// Albumlook round 7: where the big animals are now (render thread): every visible animal geometry 8 to 60 cm long (a
    /// fish's body or fans; a school's batch, which spans the school, is longer and left out), in this node's true cm.
    private func bigAnimalSnapshot() -> [(p: SIMD3<Float>, L: Float)] {
        guard let sc = scene else { return [] }
        var out: [(p: SIMD3<Float>, L: Float)] = []
        for a in sc.animals {
            a.node.enumerateHierarchy { n, _ in
                guard n.geometry != nil, !n.isHidden, n.parent?.isHidden != true else { return }
                let (mn, mx) = n.boundingBox
                let wt = n.simdWorldTransform
                let sx = simd_length(SIMD3(wt.columns.0.x, wt.columns.0.y, wt.columns.0.z))
                let e = (SIMD3<Float>(mx) - SIMD3<Float>(mn)) * sx
                let L = max(e.x, max(e.y, e.z))
                guard L >= 8, L <= 60 else { return }
                let c = (SIMD3<Float>(mx) + SIMD3<Float>(mn)) / 2
                out.append((node.simdConvertPosition(n.simdConvertPosition(c, to: nil), from: nil), L))
            }
        }
        return out
    }

    /// Albumlook round 7: how close the nearest big animal is to a pose's rest slab or to its way down (the slab lifted
    /// straight up to the surface), less half its length (cm; 1e4 with none).
    private func bigAnimalRoom(_ ctx: PlanContext, center: SIMD3<Float>, q: simd_quatf) -> Float {
        guard !ctx.bigAnimals.isEmpty else { return 1e4 }
        let half = SIMD3<Float>(physics.half, physics.half, physics.thickness / 2 + 0.3)
        var d: Float = 1e4
        for k in 0...4 {
            let c = SIMD3(center.x, center.y + (tank.waterline - center.y) * Float(k) / 4, center.z)
            let box = AquariumMovingObstacle(center: c, orientation: q, half: half, velocity: .zero, falling: false)
            for a in ctx.bigAnimals { d = min(d, box.distance(to: a.p) - 0.5 * a.L) }
        }
        return d
    }

    /// Albumlook round 7 (tongs): can the tongs take this pose? Their jaws are 13 cm long and come down over an edge: the
    /// board needs one stretch of edge about 6 cm long with about 16 cm of open water over it, along the top edge (straight
    /// up) or the upper third of a side edge (outward along the board). Contacts' field, unpadded.
    private func tongsCanGrip(center: SIMD3<Float>, q: simd_quatf) -> Bool {
        guard let sc = scapeCache else { return true }
        let h = physics.half
        func open(_ p: SIMD3<Float>, _ dir: SIMD3<Float>) -> Bool {
            for k in 1...8 where sc.contactDistance(to: p + dir * (Float(k) * 2)) < 1.5 { return false }
            return true
        }
        func run(_ pts: [SIMD3<Float>], _ dir: (SIMD3<Float>) -> SIMD3<Float>) -> Bool {
            var n = 0
            for l in pts {
                if open(center + q.act(l), dir(l)) { n += 1; if n >= 4 { return true } } else { n = 0 }   // 4 samples 2 cm apart: 6 cm
            }
            return false
        }
        let top = stride(from: -h + 1, through: h - 1, by: 2).map { SIMD3<Float>($0, h, 0) }
        if run(top, { _ in SIMD3(0, 1, 0) }) { return true }
        for sx: Float in [-1, 1] {
            let side = stride(from: h / 3, through: h - 1, by: 2).map { SIMD3<Float>(sx * h, $0, 0) }
            if run(side, { _ in q.act(SIMD3(sx, 0, 0)) }) { return true }
        }
        return false
    }

    private func requestPlan(_ s: Sleeve) {
        s.planRequested = true
        let snapshot: [Sleeve] = sleeves.map { o in
            let b = AquariumSleeveBody(x: o.body.x, v: o.body.v, q: o.body.q, w: o.body.w)
            b.asleep = o.body.asleep; b.warp = o.body.warp
            let g = Sleeve(id: o.id, track: o.track, model: nil, body: b, samples: 0)
            g.state = o.state; g.spot = o.spot
            return g
        }
        let ctx = PlanContext(sleeves: snapshot, rng: AquariumRandom(seed: seed).fork("sleeve.plan.\(s.id)\(s.replans > 0 ? ".r\(s.replans)" : "")"))
        ctx.bigAnimals = bigAnimalSnapshot()
        prepQueue.async { [self] in
            let t0 = Date()
            let ok = s.placeOnly ? planPlace(s, ctx: ctx) : plan(s, ctx: ctx)
            prepLock.lock(); s.prep = ok ? .planned : .failed; prepLock.unlock()
            if log { print(String(format: "  planned off the render thread in %.0f ms", Date().timeIntervalSince(t0) * 1000)) }
        }
    }

    /// Empty every material property of a node tree (the buried sleeve's images, see the visuals loop).
    static func releaseImages(_ root: SCNNode) {
        root.enumerateHierarchy { n, _ in
            for mat in n.geometry?.materials ?? [] {
                for p in [mat.diffuse, mat.normal, mat.roughness, mat.metalness, mat.emission, mat.transparent,
                          mat.ambientOcclusion, mat.specular, mat.multiply, mat.clearCoat, mat.clearCoatNormal,
                          mat.clearCoatRoughness, mat.displacement, mat.selfIllumination, mat.reflective] { p.contents = nil }
                for k in ["sl_coat", "sl_caus"] where mat.value(forKey: k) != nil { mat.setValue(nil, forKey: k) }
            }
            n.geometry = nil
        }
    }

    private func activate(_ s: Sleeve) {
        sleeves.append(s)
        // the art is in the model's textures now: the decoded cover image is not needed again (integration)
        if s.model != nil { s.track.cover = nil }
        if let m = s.model {
            m.node.simdPosition = s.body.x
            m.node.simdOrientation = s.body.q
            node.addChildNode(m.node)
            scene?.markSleeve(m.node)
        }
    }

    private var visible: [Sleeve] { sleeves.filter { $0.state != .buried && $0.state != .netted } }

    /// Spots in use: the sleeves standing at each (front-most last).
    private func occupants(_ spot: Int) -> [Sleeve] { visible.filter { $0.spot == spot && ($0.state == .resting || $0.state == .falling) } }

    /// Choose a lean spot and solve its resting pose. Every candidate (each spot of the allowed kinds, a few
    /// leans, yaws and bases each) is solved and scored, and the best is taken: readable (nothing in front of
    /// the art, 60 degrees or steeper), a clear fall corridor above it (no branch to catch on the way down),
    /// clear of the other sleeves, near 70 degrees; a small random term keeps drops varied.
    private func planLean(ctx: PlanContext, for s: Sleeve, preferFree: Bool, only: Int? = nil, kinds: Set<AquariumLandingKind>? = nil, ignore: [Sleeve] = [], relaxed: Int = 0) -> (Int, (center: SIMD3<Float>, q: simd_quatf))? {
        let allowed = kinds ?? [.leanOnRock, .leanOnWood]
        var cands = spots.enumerated().filter { $0.element.kind.leans && allowed.contains($0.element.kind) }.map(\.offset)
        // spots that do not hold a 47 cm sleeve readable (round 3 checks): left out while another is left
        if relaxed < 2, let layout = scene?.options.layout, let bad = AquariumSleeveDrop.weakSpots[layout] {
            let kept = cands.filter { !bad.contains(spots[$0].name) }
            if !kept.isEmpty { cands = kept }
        }
        if let o = only { cands = [o] }
        // a lean at a spot that already has a sleeve would go through it: that is a stack, not a lean
        if preferFree && only == nil { cands = cands.filter { ctx.occupants($0).isEmpty } }
        if only == nil { cands = cands.filter { !ctx.banned.contains($0) } }
        var best: (score: Float, spot: Int, center: SIMD3<Float>, q: simd_quatf, strict: Bool)?
        let others = ctx.visible.filter { o in o !== s && o.state != .netted && !ignore.contains { $0 === o } }.map(\.body)
        for i in cands {
            let sp = spots[i]
            let right = SIMD3<Float>(cos(sp.yaw), 0, -sin(sp.yaw))
            // the plate settles a few degrees flatter than planned (the foot slides as it braces): plan steep
            let lo = max(65 * Float.pi / 180, min(sp.leanAngle, 74 * Float.pi / 180) - 0.10)
            // (albumlook: never steeper than 77 degrees from the floor, at least 13 back from upright: an upright board
            // read as a panel pasted on the picture; it settles a little flatter still)
            let hi = min(77 * Float.pi / 180, max(sp.leanAngle, 70 * Float.pi / 180) + 0.10)
            var nSolved = 0, nReadable = 0, nClear = 0
            defer { if log { print("  spot '\(sp.name)': \(nSolved) poses, \(nReadable) readable, \(nClear) with a clear corridor") } }
            // round 3b: never a billboard. Turned 6 to 20 degrees off the glass, toward the middle of the tank (the
            // room sees it in perspective, the edge and spine catch light), leaning back 15 to 24 degrees from
            // upright, and set back from the glass where the support allows (fish pass in front of it)
            let toward: Float = sp.base.x > 2 ? -1 : (sp.base.x < -2 ? 1 : (ctx.rng.unit() < 0.5 ? 1 : -1))
            var lo3 = max(lo - 0.06, 64 * Float.pi / 180), hi3 = min(hi, 76 * Float.pi / 180)
            var loG = lo, hiG = hi
            if s.imperfect {
                // shallow (52 to 62 degrees, it slid out a little) or steep (80 to 86, nearly upright against the stone)
                // (albumlook: the steep one is 72 to 77, no longer 80 to 86: nearly upright read as a billboard)
                if ctx.rng.unit() < 0.55 { lo3 = 52 * .pi / 180; hi3 = 62 * .pi / 180 } else { lo3 = 72 * .pi / 180; hi3 = 77 * .pi / 180 }
                loG = lo3; hiG = hi3
            }
            // (album landing: three times the tries where animals rule out most poses, the reef)
            for try_ in 0..<(keepOut.isEmpty ? 16 : 48) {
                let attempt = try_ % 16
                let wide: Float = attempt < 8 ? 1 : 0.5
                // (the last few tries are round 3a's gentle pose, so a spot that cannot take the turned, set-back
                // one still has a pose)
                let gentle = relaxed > 0 || s.arrival == .dive || s.arrival == .glide || attempt >= 12
                let lean = gentle ? ctx.rng.range(loG, hiG) : ctx.rng.range(lo3, max(lo3 + 0.02, hi3))
                // (a dive lands hard and a glide comes in wide: they end on a gentler turn, nearer the support's front)
                let brisk = gentle
                // (the penalties that keep a lean turned, set back and off-centre still score the gentle fallback
                // tries of a lean, so they win only when no turned pose does)
                let scoreGentle = relaxed > 0 || s.arrival == .dive || s.arrival == .glide
                // (round 3b checks: turned or set back, a dive's hard landing beds the board into the stone's edge,
                // the contacts' baked field, so dives and glides keep round 3a's pose)
                // (round 3c: turned either way; toward the middle on even tries, away on odd: a stone at the end of
                // the tank (D's feet, E's spire) often only takes a board turned away from the middle)
                let side: Float = attempt % 2 == 0 ? toward : -toward
                // (albumlook: the gentle pose of a dive or a glide is turned too, was within 6 degrees either
                // way: those were the square, upright rests in Night Reef and Bright Water; round 2: 15 to 21 degrees,
                // since a board the steering lets go settles a few degrees squarer than planned)
                // (round 3: at least 0.30 rad planned, about 17 degrees, every try: rests on the stone at the left foot
                // settled 6 to 8 degrees squarer than planned, an imperfect one from 0.2 rad to 3 degrees)
                var turn = brisk ? side * ctx.rng.range(0.30, 0.38) : side * ctx.rng.range(0.30, 0.42)
                if s.imperfect { turn = side * ctx.rng.range(0.32, 0.62) }
                let yaw = sp.yaw + turn
                let back = SIMD3<Float>(sin(yaw), 0, cos(yaw)) * -(s.imperfect ? ctx.rng.range(4, 16) : (brisk ? 0 : ctx.rng.range(2, 10)) * wide)
                let base = sp.base + right * ctx.rng.range(-5, 5) * wide + back
                guard let r = AquariumSleevePose.solveLean(base: base, lean: lean, yaw: yaw, reach: max(sp.reach, brisk ? 16 : 22), physics: physics,
                                                           sand: { [baseSand] x, z in baseSand.height(x, z) },
                                                           support: { [weak self] p in self?.groundDistance(p) ?? 1e3 },
                                                           exact: { [weak self] p in self?.exactGroundDistance(p) ?? 1e3 }) else { continue }
                if !insideTank(r.center, r.q) { continue }
                // (set back, but never slid deep in behind the stone, where plants and wood cross the art)
                if !gentle && !s.imperfect && (r.base.z < sp.base.z - 12 || r.center.z < -33) { continue }
                if s.imperfect && (r.base.z < sp.base.z - 22 || r.center.z < -40) { continue }
                if others.contains(where: { platesOverlap(r.center, r.q, $0) }) { continue }
                if crushesAnemone(r.center, r.q) { continue }
                // round 4 (owner: "Looks more real if its not perfect every time"): a stone, branch or leaves may
                // cross part of the art (up to about a third of it, a small cost, so it happens now and then); a
                // twig through the board stays a fault (physical)
                let why = coverHiddenReason(center: r.center, q: r.q)
                if why == 2 { continue }
                let readable = why == 0
                let mostlySeen = readable || coverHiddenReason(center: r.center, q: r.q, allow: partlyHiddenAllow) == 0
                let corridor = corridorClearance(center: r.center, q: r.q)
                nSolved += 1; nReadable += readable ? 1 : 0; nClear += corridor >= 1.5 ? 1 : 0
                var score = abs(lean * 180 / .pi - 73) * 0.12 + 0 + ctx.rng.unit() * variety + (sp.name.hasPrefix("found") ? 1.0 : 0)
                // set back from the glass (its foot 10 cm or more behind it) and turned off it
                score += scoreGentle ? 0 : max(0, r.base.z + 11) * 0.35
                let ry = abs(atan2(r.q.act(SIMD3(0, 0, 1)).x, r.q.act(SIMD3(0, 0, 1)).z))
                score += scoreGentle ? 0 : max(0, 0.15 - ry) * 25
                // composed off-centre like a photograph (a third of the way in, not dead centre)
                score += scoreGentle ? 0 : max(0, 22 - abs(r.center.x)) * 0.12
                if corridor < 1.5 { score += 6 + (1.5 - corridor) * 2 }
                // albumlook: square to the glass (under 10 degrees off it) or within 12 degrees of upright wins only when
                // no other pose exists
                if ry < 0.175 || lean > 78 * .pi / 180 { score += 15 }
                // round 7 (tongs): no rest pose the tongs cannot take (wood or rock within their reach over every edge)
                if !tongsCanGrip(center: r.center, q: r.q) { continue }
                // round 7: a big animal in the way down or on the spot (the lionfish beside Night Reef's centre rock): go
                // elsewhere when there is an elsewhere
                let room = bigAnimalRoom(ctx, center: r.center, q: r.q)
                if room < 10 { score += 12 + (10 - max(-10, room)) * 0.4 }
                if !readable { score += mostlySeen ? (s.imperfect ? -1.5 : partlyHiddenCost) : 50 }
                if s.imperfect && !scoreGentle {
                    // (none of the composition penalties: it lies as it fell)
                    score -= max(0, r.base.z + 11) * 0.35 + max(0, 0.15 - ry) * 25 + max(0, 22 - abs(r.center.x)) * 0.12
                }
                if best == nil || score < best!.score { best = (score, i, r.center, r.q, readable) }
            }
        }
        guard let b = best else {
            // (round 3b: never no song: try again with the weak spots and round 3a's gentle poses)
            if relaxed < 2 { return planLean(ctx: ctx, for: s, preferFree: preferFree, only: only, kinds: kinds, ignore: ignore, relaxed: relaxed + 1) }
            if log { print("  no lean spot has a resting pose within reach") }
            return nil
        }
        if !b.strict { s.fallback = true }
        if log { print(String(format: "  planned '%@' score %.2f%@", spots[b.spot].name, b.score, b.strict ? "" : " (not fully readable)")) }
        return (b.spot, (b.center, b.q))
    }

    /// A nearly flat resting pose on clear gravel, face up and tipped a few degrees toward the room (imperfect,
    /// round 4): a strip of open bed 47 cm deep is needed (the tank is 55), so it lies square to the glass, a little
    /// turned, in the middle depth band, where no stone or wood is under it and no other board.
    private func planFlat(ctx: PlanContext, for s: Sleeve, ignore: [Sleeve]) -> (center: SIMD3<Float>, q: simd_quatf)? {
        let others = ctx.visible.filter { o in o !== s && !ignore.contains { $0 === o } }.map(\.body)
        var best: (Float, SIMD3<Float>, simd_quatf)?
        var x = -tank.width / 2 + physics.half + 2
        while x <= tank.width / 2 - physics.half - 2 {
            for z: Float in [-physics.half - 1.5, -physics.half - 3.5] {
                let yaw = ctx.rng.range(-0.12, 0.12)
                let q = AquariumSleevePose.leaning(lean: ctx.rng.range(0.03, 0.09), yaw: yaw)
                var c = SIMD3<Float>(x, 0, z)
                var top: Float = -1e3, hard = 0
                for j in 0...4 { for i in 0...4 {
                    let l = SIMD3<Float>((Float(i) / 4 - 0.5) * physics.side * 0.96, (Float(j) / 4 - 0.5) * physics.side * 0.96, 0)
                    let p = c + q.act(l)
                    let h = baseSand.height(p.x, p.z)
                    top = max(top, h - q.act(l).y)
                    if groundDistance(SIMD3(p.x, h + 1.2, p.z)) < 2.0 { hard += 1 }
                } }
                if hard > 0 { continue }   // (only on clear gravel: over a stone's foot it ended up lying on the stones' tops)
                c.y = top + physics.thickness / 2 + 0.25
                if !insideTank(c, q) || others.contains(where: { platesOverlap(c, q, $0) }) || crushesAnemone(c, q) { continue }
                let score = ctx.rng.unit() * 4 + abs(abs(x) - 30) * 0.03
                if best == nil || score < best!.0 { best = (score, c, q) }
            }
            x += 5
        }
        if log { print(best.map { String(format: "  planned flat on the gravel at (%.1f, %.1f, %.1f)", $0.1.x, $0.1.y, $0.1.z) } ?? "  no clear gravel to lie flat on") }
        return best.map { ($0.1, $0.2) }
    }

    /// Claimed patches of bed from any animal component that adopts `AquariumSandClaims`.
    var sandClaims: [(center: SIMD3<Float>, radius: Float)] {
        (scene?.animals ?? []).compactMap { $0 as? AquariumSandClaims }.flatMap { $0.sandClaimDiscs }
    }

    /// Album landing (overnight): the soft and living things a card may never pass through or rest on, as simple
    /// shapes with their margin built in: the host anemone's whole tentacle crown (`reef.hostCrown`: the published
    /// `hostAnemone` radius is only its 6 cm core, so falls went straight through the tentacles), every reef anemone,
    /// urchin and worm (`reef.obstacles`), the sea fans (their flat lattice, as a box) and the mouths of the live rock's
    /// caves (a card leaning over the moray's den). Built once on the render thread (`buildKeepOut`).
    struct KeepOut {
        enum Shape { case sphere(SIMD3<Float>, Float), capsule(SIMD3<Float>, SIMD3<Float>, Float), box(SIMD3<Float>, simd_quatf, SIMD3<Float>),
                     ellipsoid(SIMD3<Float>, SIMD3<Float>) }
        let name: String
        let shape: Shape
        /// A resting card may lean into the outer part (the host's outer tentacles fold away from it and the crown
        /// pulls in); the way down keeps clear of all of it. 1: the whole shape for both.
        var restShrink: Float = 1
        /// Signed distance (cm) from `p` to the shape's surface (margin included); `rest` uses the shrunk shape.
        func distance(_ p: SIMD3<Float>, rest: Bool = false) -> Float {
            switch shape {
            case .sphere(let c, let r): return simd_length(p - c) - r
            case .ellipsoid(let c, let r0):
                let r = rest ? r0 * SIMD3(restShrink, 1, restShrink) : r0
                return (simd_length((p - c) / r) - 1) * min(r.x, min(r.y, r.z))
            case .capsule(let a, let b, let r):
                let ab = b - a
                let t = max(0, min(1, simd_dot(p - a, ab) / max(1e-4, simd_dot(ab, ab))))
                return simd_length(p - (a + ab * t)) - r
            case .box(let c, let q, let h):
                let l = q.inverse.act(p - c)
                let d = abs(l) - h
                return simd_length(simd_max(d, .zero)) + min(max(d.x, max(d.y, d.z)), 0)
            }
        }
        /// Rough reach (for a cheap first rejection).
        var bound: (c: SIMD3<Float>, r: Float) {
            switch shape {
            case .sphere(let c, let r): return (c, r)
            case .ellipsoid(let c, let r): return (c, max(r.x, max(r.y, r.z)))
            case .capsule(let a, let b, let r): return ((a + b) / 2, simd_length(b - a) / 2 + r)
            case .box(let c, _, let h): return (c, simd_length(h))
            }
        }
    }
    private var keepOutCache: [KeepOut]?
    private var keepOut: [KeepOut] { keepOutCache ?? [] }

    private func buildKeepOut() {
        guard keepOutCache == nil, let sc = scene else { return }
        var k: [KeepOut] = []
        if let reef = sc.plantBed?.reef {
            if let hc = reef.hostCrown {
                // the crown: a flat dome of fingers over the disc, the crown's radius across and about a tentacle high
                let c = hc.disc + hc.up * (hc.tentacleLength * 0.3)
                k.append(KeepOut(name: "host anemone crown", shape: .ellipsoid(c, SIMD3(hc.crownRadius + 2, hc.tentacleLength * 0.7 + 3, hc.crownRadius + 2)), restShrink: 0.62))
                if log { print(String(format: "  host crown: disc (%.1f, %.1f, %.1f), crown radius %.1f, tentacles %.1f", hc.disc.x, hc.disc.y, hc.disc.z, hc.crownRadius, hc.tentacleLength)) }
            }
            for o in reef.obstacles {
                if o.softness <= 0.01 {
                    // the urchin: rigid spines, kept clear of entirely
                    k.append(KeepOut(name: "urchin", shape: .capsule(o.base, o.base + SIMD3(0, o.height, 0), o.radius + 1.5)))
                } else {
                    // an anemone or a worm: its column and disc are kept clear of; the outer tentacles may be brushed
                    // (they bend away from the card and the animal pulls in: `anemonePushers`)
                    k.append(KeepOut(name: o.softness > 0.25 && o.softness < 0.35 ? "worm" : "anemone", shape: .capsule(o.base, o.base + SIMD3(0, o.height * 0.6, 0), o.radius * 0.5 + 1)))
                }
            }
            for f in reef.fans {
                let (lo, hi) = f.node.boundingBox
                let mn = SIMD3<Float>(lo), mx = SIMD3<Float>(hi)
                let c = f.node.simdPosition + f.node.simdOrientation.act((mn + mx) / 2)
                k.append(KeepOut(name: "sea fan", shape: .box(c, f.node.simdOrientation, (mx - mn) / 2 + SIMD3(1.5, 1.5, 2.0))))
            }
            for cv in reef.caves where cv.depth > 0 {
                k.append(KeepOut(name: cv.name, shape: .sphere(cv.mouth, max(cv.width, cv.height) * 0.5 + 2)))
            }
        }
        keepOutCache = k
        if log { print("  keep-out: \(k.count) shapes (\(k.map(\.name).joined(separator: ", ")))") }
    }

    /// Which keep-out shape a plate at (c, q) cuts into first (diagnostics).
    private func keepOutBlocker(_ c: SIMD3<Float>, _ q: simd_quatf) -> String? {
        for o in keepOut where simd_length(o.bound.c - c) < o.bound.r + physics.half * 1.45 + 2 {
            for j in 0...8 { for i in 0...8 {
                let p = c + q.act(SIMD3((Float(i) / 8 - 0.5) * physics.side, (Float(j) / 8 - 0.5) * physics.side, 0))
                if o.distance(p, rest: true) - physics.thickness / 2 < 0.5 { return o.name }
            } }
        }
        return nil
    }

    /// The least room (cm) between a plate at (c, q) and the keep-out shapes (9 x 9 samples over the board), 1e3 if
    /// none is near.
    private func keepOutRoom(_ c: SIMD3<Float>, _ q: simd_quatf, n: Int = 8, rest: Bool = false) -> Float {
        var m: Float = 1e3
        let near = keepOut.filter { simd_length($0.bound.c - c) < $0.bound.r + physics.half * 1.45 + 2 }
        guard !near.isEmpty else { return m }
        let fn = Float(n)
        for j in 0...n { for i in 0...n {
            let p = c + q.act(SIMD3((Float(i) / fn - 0.5) * physics.side, (Float(j) / fn - 0.5) * physics.side, 0))
            for o in near { m = min(m, o.distance(p, rest: rest) - physics.thickness / 2) }
        } }
        return m
    }

    /// The reef layout's big host anemone (`AquariumScene.hostAnemone`): no pose may rest on it or brush it (its
    /// radius plus 3 cm, sampled over the board).
    private func crushesAnemone(_ c: SIMD3<Float>, _ q: simd_quatf) -> Bool {
        // album landing: and nothing of the keep-out (the whole host crown, every anemone, the fans, the cave mouths)
        if keepOutRoom(c, q, rest: true) < 0.5 { return true }
        // (and the bed's claimed patches: the garden eels' colony, the seahorses' seagrass; AquariumSandClaims)
        for d in sandClaims where simd_length(SIMD2(c.x - d.center.x, c.z - d.center.z)) < physics.half * 1.5 + d.radius + 2 {
            for j in 0...6 { for i in 0...6 {
                let p = c + q.act(SIMD3((Float(i) / 6 - 0.5) * physics.side, (Float(j) / 6 - 0.5) * physics.side, 0))
                if simd_length(SIMD2(p.x - d.center.x, p.z - d.center.z)) < d.radius + 2 && p.y < d.center.y + 12 { return true }
            } }
        }
        guard let a = scene?.hostAnemone else { return false }
        if simd_length(c - a.position) > physics.half * 1.5 + a.radius + 3 { return false }
        for j in 0...6 { for i in 0...6 {
            let p = c + q.act(SIMD3((Float(i) / 6 - 0.5) * physics.side, (Float(j) / 6 - 0.5) * physics.side, 0))
            if simd_length(p - a.position) < a.radius + 3 { return true }
        } }
        return false
    }

    /// A twig or stone just in front of the cover (14 x 14 samples): the cheap half of `coverHiddenReason`.
    /// Albumlook round 4: like `twigThrough`, and how low on the board the lowest hit is (local y, cm).
    private func throughAt(_ center: SIMD3<Float>, _ q: simd_quatf) -> (hit: Bool, ly: Float) {
        guard let sc = ground as? AquariumScape else { return (false, 0) }
        var hit = false, low: Float = 1e3
        for j in 0...14 { for i in 0...14 {
            let l = SIMD3<Float>((Float(i) / 14 - 0.5) * physics.side * 0.96, (Float(j) / 14 - 0.5) * physics.side * 0.96, physics.thickness / 2 + 0.6)
            if sc.exactDistance(to: center + q.act(l)) < 0.9 { hit = true; low = min(low, l.y) }
        } }
        return (hit, low)
    }

    /// Albumlook round 4: at rest, the board's mid-plane against the exact hardscape (15 x 15 samples): the deepest
    /// penetration (cm, 0 when clear) and the least clearance in front of the cover (the drawn rock stands up to a
    /// centimetre proud of the field), printed once per landing.
    private func logClearance(_ s: Sleeve, _ what: String) {
        guard let sc = ground as? AquariumScape else { return }
        // (round 5: 29 x 29 samples, 1.6 cm apart, on both faces of the drawn board)
        let ht = AquariumSleeveModel.drawnHalfThick(physics)
        var back: Float = 1e3, front: Float = 1e3
        for j in 0...28 { for i in 0...28 {
            let u = (Float(i) / 28 - 0.5) * physics.side * 0.98, v = (Float(j) / 28 - 0.5) * physics.side * 0.98
            back = min(back, sc.exactDistance(to: s.body.world(SIMD3(u, v, -ht))))
            front = min(front, sc.exactDistance(to: s.body.world(SIMD3(u, v, ht))))
        } }
        print(String(format: "Aquarium: album %d %@: least distance to the hardscape field, back face %.1f mm, front face %.1f mm (the drawn rock stands up to ~10 mm proud), lean %.0f deg",
                     s.id, what, back * 10, front * 10, leanDegrees(s.body)))
    }

    private func twigThrough(_ center: SIMD3<Float>, _ q: simd_quatf) -> Bool {
        guard let sc = ground as? AquariumScape else { return false }
        for j in 0...14 { for i in 0...14 {
            let l = SIMD3<Float>((Float(i) / 14 - 0.5) * physics.side * 0.96, (Float(j) / 14 - 0.5) * physics.side * 0.96, physics.thickness / 2 + 0.6)
            // (album landing: 0.2 at 0.35 let the live rock show through the face: its drawn mesh (surface nets, 0.9 cm
            // cells) stands up to a centimetre proud of the field. A sample 0.6 cm in front of the face within 0.9 cm of
            // the field means the field is within 0.3 cm of the face, which a card resting on its back never is)
            if sc.exactDistance(to: center + q.act(l)) < 0.9 { return true }
        } }
        return false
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
            m = min(m, keepOutRoom(c, q, n: 4))
            dy += 4
        }
        return m
    }

    /// True when wood or rock sits between the cover and the camera (a twig across the art): the cover must
    /// end up readable, so such a pose is refused. Samples the face and walks each point toward
    /// the viewer to the front glass (7 x 7 grid, sphere-traced on the exact field).
    private func coverHidden(center: SIMD3<Float>, q: simd_quatf) -> Bool { coverHiddenReason(center: center, q: q) != 0 }

    /// 0 readable, 1 something between the cover and the camera, 2 a twig through the board.
    private func coverHiddenReason(center: SIMD3<Float>, q: simd_quatf, allow: Int = 3, twigN: Int = 28) -> Int {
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
        if hidden > allow { return 1 }   // a leaf tip over a corner is fine
        // a twig through the board (the contacts use the baked grid, which smooths the thin twigs away): it
        // would show on the front. Sampled just in front of the cover, where a sleeve leaning on its back
        // touches nothing; dense enough (1.1 cm) to catch a twig a few millimetres thick.
        let tn = Float(twigN)
        for j in 0...twigN { for i in 0...twigN {
            let l = SIMD3<Float>((Float(i) / tn - 0.5) * physics.side * 0.96, (Float(j) / tn - 0.5) * physics.side * 0.96, physics.thickness / 2 + 0.35)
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
        let elsewhere = ctx.visible.filter { o in o !== s && o.state != .netted && !others.contains { $0 === o.body } }.map(\.body)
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
        let others = ctx.visible.filter { $0 !== o && $0 !== newcomer && $0.state != .netted }.map(\.body) + [ghost]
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
        // Round 3, one album in view: stack and knock are retired (the old sleeve goes as the new one comes),
        // so every arrival leans; the old spot is taken until the old sleeve has gone, so a free one is always
        // another spot (the spot changes from song to song)
        _ = standing; _ = freeSpot
        // (tumble is out of the mix: a 47 cm board 4 mm thick has a dimensionless moment of inertia near 5e-4,
        // deep in the fluttering regime of falling plates (Field et al., Nature 1997); it rocks and glides, it
        // does not turn over. Forced, it still runs.)
        w += [(.lean, 3), (.glide, 2), (.dive, 2)]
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
        do {
            let env = ProcessInfo.processInfo.environment["AQ_SLEEVE_IMPERFECT"]
            s.imperfect = !s.imperfectOff && (env.map { $0 == "1" } ?? (AquariumSleeveSticker.hash(s.track.key + "#imperfect") % 1000 < 340))
            let fe = ProcessInfo.processInfo.environment["AQ_SLEEVE_FLAT"]
            s.flat = s.imperfect && (fe.map { $0 == "1" } ?? (AquariumSleeveSticker.hash(s.track.key + "#flat") % 100 < 30))
        }
        var forcedArrival: Arrival?
        ctx.banned.formUnion(s.bannedSpots)   // (round 7: spots a big animal kept, and the old album's)
        var chosen: (pick: (score: Float, x: SIMD3<Float>, q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>, time: Float, clearance: Float, att: Float), tgt: (center: SIMD3<Float>, q: simd_quatf), st: FallStyle, spot: Int, arrival: Arrival, fallback: Bool, sway: SIMD3<Float>, roll: Float)?
        // plan, then check the predicted way down against the hardscape: a release whose path still comes within
        // a centimetre of wood or stone (a branch over the spot, a stone top it would skid over) bans that spot
        // and plans again, twice at most
        for attempt in 0..<3 {
            s.spot = -1; s.target = nil; s.fallback = false; s.knockVictim = nil; s.propTarget = nil
            let standing = ctx.visible.filter { $0.state == .resting && $0.spot >= 0 }
            var arrival = forcedArrival ?? asked
            if log { print("  begin: asked \(arrival.rawValue), standing \(standing.count), sleeves \(sleeves.map { "\($0.state)" })") }
            // (stack and knock are retired: a forced one leans)
            if arrival == .stack || arrival == .knock { arrival = .lean }
            // everything still standing (or falling) goes when this one breaks the surface: plan as if it
            // had gone, but away from where it stands now (preferFree)
            let leaving = ctx.visible.filter { $0 !== s && ($0.state == .resting || $0.state == .falling || $0.state == .propped || $0.state == .knocked) }
            s.leavingSpots.formUnion(leaving.map(\.spot).filter { $0 >= 0 })

            func planLeanAny() -> Bool {
                if let (i, pose) = planLean(ctx: ctx, for: s, preferFree: true, ignore: leaving) { s.spot = i; s.target = pose; return true }
                // no other spot: the old one's own (it will have gone by the time this one lands)
                if let (i, pose) = planLean(ctx: ctx, for: s, preferFree: false, ignore: leaving) { s.spot = i; s.target = pose; return true }
                // album landing: never no album: no spot that holds it leaning, so it lies on clear sand
                if let pose = planFlat(ctx: ctx, for: s, ignore: leaving) { s.spot = -1; s.target = pose; s.flat = true; return true }
                return false
            }
            switch arrival {
            case .lean, .dive, .glide, .tumble, .stack, .knock:
                // imperfect, now and then: it misses the stones and ends nearly flat on the gravel, face up
                if s.flat, arrival != .dive, let pose = planFlat(ctx: ctx, for: s, ignore: leaving) { s.spot = -1; s.target = pose }
                else { s.flat = false; _ = planLeanAny() }
            case .fork:
                if let (i, pose) = planLean(ctx: ctx, for: s, preferFree: true, kinds: [.woodFork], ignore: leaving), !s.fallback { s.spot = i; s.target = pose }
                else { s.fallback = false; if planLeanAny() { arrival = .lean } }
            }
            _ = standing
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
            // (aimed 3.5 cm behind the planned foot: a plate comes down a little steeper than its rest and tips back
            // onto its support, and its foot skids forward by about that much as it does: every landing ended 4 to 6 cm
            // in front of the plan, its back off the stone)
            let tnF = tgt.q.act(SIMD3<Float>(0, 0, 1))
            let fwdF = simd_length(SIMD2(tnF.x, tnF.z)) > 0.1 ? simd_normalize(SIMD3(tnF.x, 0, tnF.z)) : SIMD3<Float>(0, 0, 1)
            let footT = tgt.center - tgt.q.act(SIMD3<Float>(0, 1, 0)) * physics.half - fwdF * 3.5
            var best: (score: Float, x: SIMD3<Float>, q: simd_quatf, v: SIMD3<Float>, w: SIMD3<Float>, time: Float, clearance: Float, att: Float)?
            var bestLane: Float = 0
            // album fixture (overnight): the new album is let go, and comes down past the light's height, in the open
            // strip in front of the light. A release whose predicted way down puts any of it behind the bar's front
            // face near its height scores badly; if none of the first 16 is clear, 16 more are tried held steeper and
            // squarer to the room (narrower front to back)
            for ci in 0..<32 {
                if ci == 16 && (best == nil || bestLane <= 0) { break }
                let alt = ci >= 16
                let pitch = alt ? ctx.rng.range(max(st.pitch.lowerBound, 0.7), max(st.pitch.upperBound, 1.05)) : ctx.rng.range(st.pitch.lowerBound, st.pitch.upperBound)   // the plate's lean from the horizontal on release
                // a dive is too quick to turn much on the way down: it is let go already facing the room
                let tn = tgt.q.act(SIMD3<Float>(0, 0, 1))
                let yaw = st.minGlide > 1 ? atan2(tn.x, tn.z) + ctx.rng.range(-0.12, 0.12)
                    : (alt ? ctx.rng.range(-0.2, 0.2) : ctx.rng.range(-0.7, 0.7))
                let roll = ctx.rng.range(st.roll.lowerBound, st.roll.upperBound) + s.cornerRoll
                var q = AquariumSleevePose.leaning(lean: pitch, yaw: yaw) * simd_quatf(angle: roll, axis: SIMD3(0, 0, 1))
                if ctx.rng.unit() < st.flipChance { q = q * simd_quatf(angle: Float.pi, axis: SIMD3(0, 1, 0)) }   // cover-down: it turns over on the way
                // (albumlook round 2: let go from a hand held just over the water, its lower part in view: a gentle
                // start, 12 to 28 cm/s down, was 25 to 55 from 8 cm up; the fish see it held before it drops)
                // (round 6: the hold is off by default, so the release is the pre-round-2 one again: from above the frame,
                // 25 to 55 cm/s down; with AQ_SLEEVE_HOLD=1 the round 2 low, gentle release)
                let holdOn = ProcessInfo.processInfo.environment["AQ_SLEEVE_HOLD"] == "1"
                var v = SIMD3<Float>(ctx.rng.range(-8, 8), holdOn ? -ctx.rng.range(12, 28) : -ctx.rng.range(25, 55), ctx.rng.range(-6, 6))
                if st.sideOffset > 0 { v.x = -glideSide * ctx.rng.range(6, 14) }
                let w = SIMD3<Float>(ctx.rng.gauss(), ctx.rng.gauss(), ctx.rng.gauss()) * 0.5
                var x = SIMD3<Float>(aim0.x + glideSide * st.sideOffset, tank.waterline + (holdOn ? 2.5 : 7) + physics.half * sin(pitch) + 1, aim0.z)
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
                    let miss = SIMD2<Float>(footT.x - pr.arrival.x, footT.z - pr.arrival.y)
                    var score = pr.att + 0.12 * simd_length(miss)
                    score += max(0, pr.time - 5.0) * 1.5 + max(0, 2.8 - pr.time) * 1.5
                    if pr.clearance < 2.5 { score += 4 + (2.5 - max(-2, pr.clearance)) * 3 }
                // still far from the resting attitude when it gets there (a tumble that has not finished turning
                // over, a plate coming in flat over a tall stone): it lands on a corner and skids off the spot
                score += max(0, pr.att - 0.35) * 8
                    if pr.lane > 0 { score += 30 + pr.lane * 4 }
                    if best == nil || score < best!.score { best = (score, x, q, v, w, pr.time, pr.clearance, pr.att); bestLane = pr.lane }
                    if simd_length(miss) < 1.5 { break }
                    x.x += miss.x * 0.85; x.z += miss.y * 0.85
                }
            }
            guard let pk = best else { break }
            if bestLane > 0 { print(String(format: "Aquarium: WARNING album %d: no release keeps clear of the light (best %.1f cm behind its front face)", s.id, bestLane)); fflush(stdout) }
            chosen = (pk, tgt, st, s.spot, s.arrival, s.fallback, s.sway, s.cornerRoll)
            if (pk.clearance >= 1.0 && pk.att < 0.55) || attempt == 2 || s.spot < 0 { break }
            // album landing: first try the same spot as a dive (let go over the spot, held steep: the cleanest way
            // down); only then ban it (on the reef the ban left no spot, and the plan kept a release that hung on the rock)
            if s.arrival != .dive && forcedArrival == nil {
                forcedArrival = .dive
                if log { print(String(format: "  the way down to '%@' comes within %.1f cm of the hardscape or an animal, %.0f deg off on arrival: planning it again as a dive", spots[s.spot].name, pk.clearance, pk.att * 180 / .pi)) }
                continue
            }
            if log { print(String(format: "  the way down to '%@' comes within %.1f cm of the hardscape, %.0f deg off on arrival: planning again without it", spots[s.spot].name, pk.clearance, pk.att * 180 / .pi)) }
            ctx.banned.insert(s.spot)
        }
        guard let c = chosen else {
            // (an imperfect pose found no way down: plan the textbook lean instead, never no song; layout J)
            if s.imperfect { s.imperfect = false; s.imperfectOff = true; ctx.banned.removeAll(); return plan(s, ctx: ctx) }
            // (round 7: the spots a big animal kept are all out: never no album; plan as if none were banned)
            if !s.bannedSpots.isEmpty { s.bannedSpots.removeAll(); ctx.banned.removeAll(); return plan(s, ctx: ctx) }
            return false
        }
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
        if let v = s.knockVictim, !sleeves.contains(where: { $0 === v }) { s.knockVictim = sleeves.first { $0.id == v.id } }
        if s.knockVictim != nil { solver.knockable.insert(ObjectIdentifier(s.body)) }
        s.body.asleep = false
        s.body.immersion = 0
        s.state = .falling
        s.steerStart = simTime
        // albumlook round 2: a beat in view first (0.5 to 0.8 s, seeded per song), then let go exactly as planned
        // (round 6: off by default, both reviewers read it as a sleeve appearing above the water held by nothing;
        // AQ_SLEEVE_HOLD=1 turns it on)
        if AquariumSleeveModel.lookOn && ProcessInfo.processInfo.environment["AQ_SLEEVE_HOLD"] == "1" {
            let u = Float((AquariumSleeveSticker.hash(s.track.key + "#hold") &* 0x9E37_79B9_7F4A_7C15) >> 54) / 1024
            s.release = (s.body.x, s.body.q, s.body.v, s.body.w)
            s.holdStart = simTime; s.holdUntil = simTime + 0.5 + 0.3 * u
            s.steerStart = s.holdUntil
            s.body.asleep = true; s.body.v = .zero; s.body.w = .zero
            print(String(format: "Aquarium: album %d held %.2f s above the water before it is let go", s.id, s.holdUntil - s.holdStart))
        }
        if log { print(String(format: "sleeve %d '%@' %@ at t=%.2f -> spot %d", s.id, s.track.title, s.arrival.rawValue, simTime, s.spot)) }
        activate(s)
    }

    /// Gentle steering toward the planned resting pose: the art kept upright (spin about the normal is
    /// cheap and natural), the attitude late in the fall, a light hand on the position in the last
    /// centimetres and for a few seconds after the first contact. Knocked sleeves are guided down flat.
    private func steer(_ s: Sleeve, _ b: AquariumSleeveBody, _ t: Float) -> (force: SIMD3<Float>, torque: SIMD3<Float>) {
        guard let tgt = s.target else { return (.zero, .zero) }
        switch s.state {
        case .falling where s.handOff:
            return glassCushion(b)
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
                var vdes = (AquariumSleeveDrop.fallAim(tgt, b, half: physics.half) - b.x) / tgo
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
            var r = AquariumSleeveDrop.steerPose(target: tgt, b, physics: physics, posW: k * 1.6, attW: k * 0.8)
            let c = glassCushion(b)
            r.force += c.force; r.torque += c.torque
            return r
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
        let aimC = fallAim(tgt, b, half: p.half)
        var posW = position ? aqSmoothstep(18, 5, h) : 0
        // (the attitude the hand leads to is itself the fluttering one, swing, pitch and turn included, so the
        // fall keeps its 3D see-saw; round 3b tried bringing the hand in later, 34 cm up: lean then arrived up to
        // 90 degrees off its pose on some releases and ended behind the stone)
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
            let w = aqSmoothstep(4, 20, h)
            att = AquariumSleevePose.leaning(lean: finalLean + (glide - finalLean) * w, yaw: yaw)
            // the falling-leaf swing of a card sinking edge-first: its descending edge tilts one way then
            // the other (in its own plane), so it swoops from side to side; fades out before it lands
            // round 3c: a seeded mix of pitch (the pendulum swing about the screen-horizontal axis, tilted 35 to 50
            // degrees at the ends, edge-first) and roll (the swing in the picture plane), never the same twice
            let pitchMix = 0.45 + 0.5 * (0.5 + 0.5 * sin(sway.z * 7.31 + sway.y * 3.7))
            let swing = sway.x * (1 - 0.55 * pitchMix) * sin(2 * Float.pi * time / sway.y + sway.z) * aqSmoothstep(7, 22, h)
            // a dive holds its corner down until the corner is in the sand
            // (rolling back level over the last few cm: a corner planted with the full roll pivots the plate
            // sideways off its planned pose, and the rest then ends half behind the rock)
            att = att * simd_quatf(angle: swing + cornerRoll * aqSmoothstep(8, 30, h), axis: SIMD3(0, 0, 1))
            // and the see-saw in 3D: the glide angle pitches and the board turns about the vertical as it rocks,
            // so the face foreshortens and the edge and spine catch the light (fading out before it lands)
            let fade = aqSmoothstep(14, 34, h)
            let ph = 2 * Float.pi * time / sway.y + sway.z
            let pitch = (0.22 + 0.62 * pitchMix) * sway.x / 0.4 * sin(ph + 1.3) * fade
            let turn = 0.30 * sway.x / 0.4 * sin(ph * 0.77 + 0.6) * fade
            att = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)) * att * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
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

    /// Album landing: where the falling plate's centre must be for its foot (the middle of its bottom edge) to come
    /// down on the planned foot. A plate arrives a little flatter than its resting lean, so aiming its centre at the
    /// resting centre put the foot 8 to 11 cm in front of the plan, 3 to 5 cm from the front glass, in every tank; it
    /// then stood on its foot there, its back on nothing. Blended in over the last 30 cm of height.
    static func fallAim(_ tgt: (center: SIMD3<Float>, q: simd_quatf), _ b: AquariumSleeveBody, half: Float) -> SIMD3<Float> {
        let h = b.x.y - tgt.center.y
        let w = aqSmoothstep(30, 6, h)
        guard w > 0 else { return tgt.center }
        let foot = tgt.center - tgt.q.act(SIMD3(0, 1, 0)) * half
        // (the plate's own up, levelled: a plate still steeper than 35 degrees off flat only)
        var up = b.up
        if up.y < 0.55 { up = simd_normalize(SIMD3(up.x, 0.55, up.z)) }
        let a = foot + up * half
        var r = tgt.center
        r.x += (a.x - r.x) * w; r.z += (a.z - r.z) * w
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
                             warp: @escaping (Float, Float) -> Float, sway: SIMD3<Float> = .zero, style: FallStyle = FallStyle(), cornerRoll: Float = 0) -> (arrival: SIMD2<Float>, att: Float, time: Float, clearance: Float, lane: Float)? {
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
        var lane: Float = 0
        let fixture = AquariumTank.fixture(tank)
        while t < 12 {
            free.step([b], world: world, time: t, steer: [{ [unowned self] body, time in self.steer(ghost, body, time) }])
            t += p.substep
            ghost.vLow += (b.v - ghost.vLow) * min(1, p.substep / 0.8)
            if entry < 0 && b.immersion > 0.01 { entry = t }
            if predictTrace && Int((t / p.substep).rounded()) % 60 == 0 {
                print(String(format: "      p t=%4.2f x=(%6.1f %5.1f %6.1f) v=(%6.1f %6.1f %6.1f) lean=%5.1f", t, b.x.x, b.x.y, b.x.z, b.v.x, b.v.y, b.v.z, asin(min(1, max(-1, b.up.y))) * 180 / Float.pi))
            }
            k += 1
            // album fixture: how far any of it is behind the light's front face while near the light's height
            if k % 4 == 0 && b.x.y - p.half < fixture.yTop + 4 {
                for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
                    lane = max(lane, fixture.intrusion(b.world(SIMD3(u * p.half, v * p.half, 0)) - SIMD3(0, 0, p.thickness / 2), margin: 1.5))
                }
            }
            if k % 24 == 0 && b.immersion > 0.5 && b.x.y > tgt.center.y + 10 {
                for j in 0...4 { for i in 0...4 {
                    let l = SIMD3<Float>((Float(i) / 4 - 0.5) * p.side * 0.96, (Float(j) / 4 - 0.5) * p.side * 0.96, 0)
                    clearance = min(clearance, groundDistance(b.world(l)) - p.thickness / 2)
                } }
                // album landing: and the anemones, fans and cave mouths (the fall went through the host's crown)
                clearance = min(clearance, keepOutRoom(b.x, b.q, n: 4))
            }
            // album landing: the arrival is where the foot comes down on the bed (it stays there: the plate pivots on
            // it onto its support), compared with the planned foot; it used to be the centre at the resting height
            let c0 = b.world(SIMD3(-p.half, -p.half, 0)), c1 = b.world(SIMD3(p.half, -p.half, 0))
            let foot = (c0 + c1) / 2
            if min(c0.y - baseSand.height(c0.x, c0.z), c1.y - baseSand.height(c1.x, c1.z)) <= 0.3 || b.x.y <= tgt.center.y - 4 {
                return (SIMD2(foot.x, foot.z), simd_length(AquariumSleeveDrop.rotationError(tgt.q, b.q)), t - max(0, entry), clearance, lane)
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
            // one album in view (round 4): the net has taken the old one before this one was let go. Anything
            // still standing here is a fault: it goes at once (logged) rather than two covers in view
            for o in sleeves where o !== s && (o.state == .falling || o.state == .resting || o.state == .propped || o.state == .knocked) {
                print("Aquarium: WARNING sleeve \(o.id) still in the tank as sleeve \(s.id) enters; removed")
                o.state = .buried
            }
            let hit = crossing(b, waterline: wl)
            raise(.entry, at: SIMD3(hit.p.x, wl, hit.p.z), strength: 1.0)
            if let c = scene?.caustics {
                let speed = simd_length(b.v)
                // a clear break: three rings along the edge that hit, then the slap of the plate going under
                // and the collapse of its cavity send out two slower, longer rings (seen in the surface
                // mirror from below and in the caustics on everything)
                // (round 3c: the caustics on the sand jump for a second: a harder slap)
                let a0 = 0.05 * min(1.6, max(0.6, speed / 70))
                for k in -1...1 {
                    let cpt = hit.p + hit.e * Float(k) * physics.half * 0.6
                    c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(cpt.x, cpt.z), t0: simTime + Float(abs(k)) * 0.05,
                                                             amp: a0, k: 2.2, speed: 22, decay: 2.0, width: 2.0))
                }
                c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(hit.p.x, hit.p.z), t0: simTime + 0.30, amp: a0 * 0.6, k: 1.5, speed: 26, decay: 2.8, width: 3.2))
                c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(hit.p.x, hit.p.z), t0: simTime + 0.75, amp: a0 * 0.4, k: 1.1, speed: 30, decay: 3.4, width: 4.0))
            }
            particles.emitSheet(host: sleeves.firstIndex { $0 === s } ?? 0, half: physics.half, halfThick: AquariumSleeveModel.drawnHalfThick(physics), count: 180)   // (albumlook: was 900 specks)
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
        // after it lands: the last of the air in the jacket works out of its open edge for several seconds, a
        // few bubbles at a time, irregularly (the record shifts inside as it settles)
        if s.landTime > 0 && (s.state == .falling || s.state == .resting) {
            let age = simTime - s.landTime
            if age < 9, rng.unit() < dt * 7 * exp(-age / 3.0) * (0.4 + 0.6 * max(0, sin(age * 2.3 + Float(s.id)))) {
                // the highest point of the open (right) edge
                let top = b.world(SIMD3(physics.half - 0.3, physics.half * rng.range(0.2, 0.9), 0.1))
                let n = 1 + rngCount(1.5)
                for _ in 0..<n {
                    particles.addBubble(p: top + SIMD3(rng.range(-0.3, 0.3), 0, rng.range(-0.2, 0.2)), v: SIMD3(0, 2, 0), r: rng.unit() < 0.7 ? rng.range(0.05, 0.12) : rng.range(0.12, 0.22))
                }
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
        if s.state == .falling, !s.handOff, s.bracedTime >= 0, simTime - s.bracedTime > 1.0, let tg = s.target, !b.asleep,
           simd_length(b.v) < 2.5, simd_length(b.w) < 0.12, simd_length(b.x - tg.center) < 6,
           simd_length(AquariumSleeveDrop.rotationError(tg.q, b.q)) < 5 * .pi / 180 {
            b.asleep = true; b.v = .zero; b.w = .zero
        }
        // or braced, nearly still and already standing readable (63 degrees or steeper, facing the room): let
        // it rest where it is rather than hold it for seconds more at 600 Hz while the hand straightens it
        // toward the plan (that slow righting read as a hand, and cost 2 to 6 ms a frame)
        if s.state == .falling, !s.handOff, s.bracedTime >= 0, simTime - s.bracedTime > 0.7, !b.asleep,
           simd_length(b.v) < 1.5, simd_length(b.w) < 0.06, leanDegrees(b) >= 63, b.normal.z > 0.5, restPoseOK(b) || simTime - s.bracedTime > 5 {
            b.asleep = true; b.v = .zero; b.w = .zero
        }
        // round 3: on the sand, nearly still, standing readable and its back within a centimetre of the stone
        // or wood (it rests on it): let it rest. The hand used to keep righting such a plate toward the plan for
        // seconds (5 to 6 s at 600 Hz contacts: the landing's cost, and a slow push that read as a hand)
        if s.state == .falling, !s.handOff, s.contactTime >= 0, simTime - s.contactTime > 0.6, !b.asleep, b.touchedSand,
           simd_length(b.v) < 1.2, simd_length(b.w) < 0.05, leanDegrees(b) >= 63, b.normal.z > 0.5, restPoseOK(b) || simTime - s.contactTime > 5,
           Int((simTime / physics.substep).rounded()) % 12 == 0, hideChecksLeft > 0, simTime - s.lastHideCheck > 0.4 {
            var gap: Float = 1e3
            for j in 1...4 { for i in 0...4 {
                let l = SIMD3<Float>((Float(i) / 4 - 0.5) * physics.side * 0.9, physics.half * (Float(j) / 4 - 0.1), -physics.thickness / 2)
                gap = min(gap, groundDistance(b.world(l)))
            } }
            // ...where it was meant to stand (a glide that came in wide is still carried to its spot) and with
            // nothing in front of its art (resting a few cm deeper than planned can put a twig across it)
            if gap < 1.0, let tg = s.target, simd_length(SIMD2(b.x.x - tg.center.x, b.x.z - tg.center.z)) < 4,
               simd_length(AquariumSleeveDrop.rotationError(tg.q, b.q)) < 10 * .pi / 180,
               ({ hideChecksLeft -= 1; s.lastHideCheck = simTime; return coverHiddenReason(center: b.x, q: b.q, allow: s.imperfect ? partlyHiddenAllow : 3, twigN: 14) == 0 })() {
                b.asleep = true; b.v = .zero; b.w = .zero
            }
        }
        // album landing: caught on a rock top or ledge above its spot (the reef's Paper Moons hung 15 cm up the rockwork
        // for 18 s, held there by the steering): after 0.8 s still and in contact, the hand lets go
        if s.state == .falling && s.landTime < 0 && !s.handOff, let tg = s.target {
            if b.x.y - tg.center.y > 6 && simd_length(b.v) < 4 {
                if s.stuckSince < 0 && b.touchedSupport { s.stuckSince = simTime }
                if s.stuckSince >= 0 && simTime - s.stuckSince > 0.8 {
                    s.handOff = true; s.handOffTime = simTime
                    print(String(format: "Aquarium: WARNING album %d caught on the hardscape at (%.1f, %.1f, %.1f), %.0f cm above its spot; the steering lets go", s.id, b.x.x, b.x.y, b.x.z, b.x.y - tg.center.y))
                }
            } else { s.stuckSince = -1 }
        }
        if b.touchedSand && s.landTime < 0 && (s.state == .falling || s.state == .knocked) {
            s.landTime = simTime
            let (pt, sp) = b.sandHits.max(by: { $0.1 < $1.1 }) ?? (b.x, 0)
            raise(.landing, at: pt, strength: min(0.8, 0.3 + sp / 40))
            landingBurst(s, speed: max(sp, simd_length(b.v)), world: world)
            coverLooseSticker(by: s)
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
        // album landing: a standing card must lean on something. The steering held the planned lean until the plate
        // was still, and it was then put to sleep standing on its foot with its back up to 3 cm off the stone (held by
        // nothing). Asleep without a support behind its upper part: it is woken, the steering lets go, and gravity
        // lays it back onto the stone (or wherever it really comes to rest; that second rest is accepted as it is)
        if b.asleep && s.state == .falling && !s.flat && b.up.y > 0.42 && (!s.handOff || simTime - s.handOffTime < 6) && supportGap(b) > 0.6 {
            // (and again after the hand has let go: the solver's sleep test caught a plate that had only begun to tip
            // back, still standing on its foot 4 cm off the stone; it is woken until it rests on something, lies
            // below 25 degrees, or six seconds have passed)
            b.asleep = false; b.restTime = 0
            if !s.handOff { s.handOffTime = simTime }
            s.handOff = true
            if log { print(String(format: "  t=%.2f: still at lean %.1f deg with nothing behind it (gap %.1f cm): the steering lets go", simTime, leanDegrees(b), supportGap(b))) }
        }
        if b.asleep {
            switch s.state {
            case .falling:
                s.state = .resting; s.settledTime = simTime
                // albumlook: every rest is logged (the app's console is captured): lean from the floor and from upright,
                // turn off the glass, the spot, the arrival
                do {
                    let ld = leanDegrees(b), td = abs(atan2(b.normal.x, b.normal.z)) * 180 / .pi
                    print(String(format: "Aquarium: album %d rests t=%.1f: lean %.0f deg (%.0f back from upright), turned %.0f deg off the glass, spot '%@', %@%@%@%@",
                                 s.id, simTime, ld, 90 - ld, td, s.spot >= 0 ? spots[s.spot].name : (s.flat ? "flat on the bed" : "none"), s.arrival.rawValue,
                                 s.imperfect ? ", imperfect" : "", s.handOff ? ", steering let go" : "", (ld > 78 || td < 10) && !s.flat ? ", OUTSIDE the pose rule" : ""))
                }
                // the contacts use the baked hardscape field: a hard landing can leave a stone's exact surface a few
                // millimetres through the board; ease it off along its face normal (round 3b; at most 3 cm)
                // (round 4, the stutter: this was a loop of full checks inside one update, up to 50 ms; now one
                // cheap twig test per update until it is clear, at most 12 steps of 0.25 cm)
                s.easeLeft = 80
                stampShade(s, 1)
                if log {
                    let foot = b.x - b.up * physics.half
                    // what holds it: the least gap between its back and the hardscape over its upper three quarters
                    var gap: Float = 1e3, at: Float = 0
                    for j in 1...8 { for i in 0...8 {
                        let l = SIMD3<Float>((Float(i) / 8 - 0.5) * physics.side * 0.95, physics.half * (Float(j) / 8 * 1.5 - 0.5), -physics.thickness / 2)
                        let d = exactGroundDistance(b.world(l))
                        if d < gap { gap = d; at = l.y + physics.half }
                    } }
                    print(String(format: "  rests t=%.2f, lean %.1f deg, cover facing z %.2f, centre (%.1f, %.1f, %.1f), foot (%.1f, %.1f, %.1f) sand %.1f, back gap %.2f cm at %.0f cm up (contacts %.2f), keep-out room %.1f%@", simTime, leanDegrees(b), b.normal.z,
                                 b.x.x, b.x.y, b.x.z, foot.x, foot.y, foot.z, baseSand.height(foot.x, foot.z), gap, at, supportGap(b), keepOutRoom(b.x, b.q), s.handOff ? ", steering let go" : ""))
                    if let tg = s.target { let tf = tg.center - tg.q.act(SIMD3(0, 1, 0)) * physics.half; print(String(format: "    planned foot (%.1f, %.1f, %.1f): off by (%.1f, %.1f)", tf.x, tf.y, tf.z, foot.x - tf.x, foot.z - tf.z)) }
                }
            case .knocked where s.knockGoal == .propped:
                s.state = .propped; s.settledTime = simTime
                if log { print(String(format: "  propped t=%.2f, lean %.1f deg, cover facing z %.2f", simTime, leanDegrees(b), b.normal.z)) }
            case .knocked:
                // (round 4: nothing is laid flat for burial any more; a stalled slide simply rests)
                s.state = .resting; s.settledTime = simTime
            default: break
            }
        }
        if s.state == .resting || s.state == .propped {
            s.siltAmount = min(0.35, s.deposit)
        }
    }

    /// Albumlook: a standing rest leans at least 12 degrees back from upright and stands at least about 9 degrees off the
    /// glass (the early rests used to accept any pose 63 degrees or steeper, so a board could settle square and upright).
    /// After 5 s braced the early rests accept any pose again (so a board never stays awake at 600 Hz for a whole song).
    private func restPoseOK(_ b: AquariumSleeveBody) -> Bool {
        leanDegrees(b) <= 78.5 && abs(atan2(b.normal.x, b.normal.z)) >= 0.16
    }

    /// The least gap (cm) between a standing plate's back and the hardscape (the contacts' field), over the upper
    /// three quarters of the board: under about half a centimetre, it is leaning on it.
    private func supportGap(_ b: AquariumSleeveBody) -> Float {
        var gap: Float = 1e3
        for j in 1...8 { for i in 0...8 {
            let l = SIMD3<Float>((Float(i) / 8 - 0.5) * physics.side * 0.95, physics.half * (Float(j) / 8 * 1.5 - 0.5), -physics.thickness / 2)
            gap = min(gap, groundDistance(b.world(l)))
        } }
        return gap
    }

    /// The soft shade in the crease where a resting sleeve's foot meets the sand (round 3b), and taken away again
    /// when it goes.
    private func stampShade(_ s: Sleeve, _ sign: Float) {
        if sign > 0 {
            let b = s.body
            let a = physics.half - 0.5
            let p0 = b.world(SIMD3(-a, -physics.half, 0)), p1 = b.world(SIMD3(a, -physics.half, 0))
            var back = SIMD2<Float>(-b.normal.x, -b.normal.z)
            back = simd_length(back) > 1e-3 ? simd_normalize(back) : SIMD2(0, -1)
            s.shadeLine = (SIMD2(p0.x, p0.z), SIMD2(p1.x, p1.z), back)
            s.shadeStamped = true
        } else {
            s.shadeStamped = false
        }
        dents.shadeLine(s.shadeLine.0, s.shadeLine.1, back: s.shadeLine.2, width: 4.2, amount: 1.3 * sign)   // (round 6: was 3.6, 1.0; round 5: 2.6, 0.75)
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
        silt.impact(from: p0, to: p1, out: out, twoSided: flat || rng.unit() < 0.3, strength: k * 0.5, sand: world.sand)
        // (round 5: and a fist-sized puff where the first corner struck, one more at the other end on a hard landing: the
        // band along the edge alone was invisible from the couch)
        let hitP = b.sandHits.max(by: { $0.1 < $1.1 })?.0 ?? (p0 + p1) / 2
        silt.puff(at: SIMD3(hitP.x, world.sand(hitP.x, hitP.z), hitP.z), out: out, strength: k)
        if k > 0.9 { let o = simd_distance(hitP, p0) < simd_distance(hitP, p1) ? p1 : p0; silt.puff(at: SIMD3(o.x, world.sand(o.x, o.z), o.z), out: out, strength: k * 0.6) }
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
        // (round 6: only for the landing's first 1.2 s: while the steering and the contacts crept the board into its
        // rest for up to 12 s these kept re-emitting, and a pale haze sat at the foot for 10 s and more)
        let settling = s.landTime > 0 && simTime - s.landTime > 1.2
        for (k, hit) in b.sandHits.enumerated() where !settling {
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
                silt.emit(at: pt + SIMD3(0, 0.6, 0) + dir * 0.8, velocity: v, radius: rng.range(1.2, 2.4), mass: min(0.8, 0.2 + sp / 50), short: true)
            }
            if sp > 3 { particles.emitGrains(at: pt, out: out, speed: min(40, sp * 1.4), count: rngCount(min(10, sp / 3))) }
        }
        // squeeze: a plate settling face-down onto the bed blows a ring of silt out from under it
        let n = b.normal
        if abs(n.y) > 0.75 && !b.asleep && !settling {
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
                              radius: rng.range(1.3, 2.2), mass: min(1.2, 0.3 + jet / 35), short: true)
                    if jet > 6 { particles.emitGrains(at: SIMD3(rim.x, y, rim.z), out: dir, speed: jet * 0.6, count: rngCount(2)) }
                }
            }
        }
    }

    /// Silt settling out of the cloud onto a sleeve lying flat (or onto the lower edge of a leaning one).
    private func depositOnSleeves(dt: Float) {
        for s in sleeves where s.state == .resting || s.state == .knocked || s.state == .propped {
            let acc = silt.haze(x: s.body.x.x, z: s.body.x.z, radius: physics.half * 1.3)
            s.deposit = min(0.45, s.deposit + acc * dt * 0.0009)
        }
    }

    private var currentWorld: AquariumSleeveWorld?

    private func leanDegrees(_ b: AquariumSleeveBody) -> Float { asin(min(1, max(-1, b.up.y))) * 180 / Float.pi }

    private func raise(_ kind: Event.Kind, at p: SIMD3<Float>, strength: Float) {
        events.append(Event(kind: kind, time: simTime, position: p, strength: strength))
        if strength > 0 { scene?.disturb(AquariumDisturbance(position: p, strength: strength, time: TimeInterval(simTime))) }
        if log { print(String(format: "  event %@ t=%.2f at (%.1f, %.1f, %.1f) strength %.2f", kind.rawValue, simTime, p.x, p.y, p.z, strength)) }
    }

    // MARK: the sticker peeling off (round 4)

    /// The peeling or loose sticker (one at a time; AquariumStickerPeel.swift).
    private var peel: AquariumStickerPeel?
    private var peelClock: Float = 0
    private var peelDrawnAtRest = false

    /// When `s`'s sticker lets go (scene seconds), or nil for a song where it holds: seeded per song, 2.5 to 4
    /// minutes under water on about 60 percent of songs. AQ_STICKER_PEEL=s forces it s seconds after it rests.
    private func peelTime(_ s: Sleeve) -> Float? {
        guard s.settledTime >= 0 else { return nil }
        if let f = ProcessInfo.processInfo.environment["AQ_STICKER_PEEL"].flatMap(Float.init) { return s.settledTime + f }
        let h = AquariumSleeveSticker.hash(s.track.key + "#peel")
        guard h % 100 < 60 else { return nil }
        return s.settledTime + 150 + Float((h >> 8) % 1000) / 1000 * 90
    }

    private func stepPeel(_ t: Float, world: AquariumSleeveWorld) {
        if ProcessInfo.processInfo.environment["AQ_PEEL_DEBUG"] != nil, Int(t * 2) != peelDbg {
            peelDbg = Int(t * 2)
            print("peel dbg t=\(t) sleeves " + sleeves.map { "\($0.id):\($0.state) settled \($0.settledTime) sticker \($0.model?.sticker != nil) peelAt \(peelTime($0) ?? -1)" }.joined(separator: ", ") + " peel \(peel.map { "\($0.stage)" } ?? "none")")
        }
        if peel == nil || peel!.gone {
            // start one: the album resting (not netted), its sticker still on, its time come
            if let s = sleeves.last(where: { $0.state == .resting }), let st = s.model?.sticker, !st.node.isHidden,
               let at = peelTime(s), t >= at, peelDoneFor != s.id {
                peelDoneFor = s.id
                let p = AquariumStickerPeel(sleeve: s, sticker: st, half: physics.half, halfThick: physics.thickness / 2, tank: tank, time: t,
                                            seed: seed &+ UInt64(s.id) &* 131)
                p.log = log
                node.addChildNode(p.node)
                scene?.markSleeve(p.node)
                peel = p
                peelClock = t
                peelDrawnAtRest = false
                if log { print(String(format: "  sticker: a corner lifts on sleeve %d t=%.2f", s.id, t)) }
            } else { scene?.looseSticker = nil; return }
        }
        guard let p = peel else { return }
        // the album taken by the net while it peels: it tears free and stays in the tank
        if let s = p.sleeve, s.state == .netted, !p.loose { p.release() }
        let held: SIMD3<Float>? = (scene?.looseSticker?.claimedBy != nil) ? scene?.looseSticker?.carriedTo : nil
        let h: Float = 1.0 / 60
        var k = 0
        while peelClock + h <= t && k < 30 {
            peelClock += h; k += 1
            p.step(dt: h, time: peelClock, flow: { [flowCache] q in flowCache.sample(q) }, sand: world.sand, held: held)
        }
        if peelClock < t - 0.5 { peelClock = t }
        // out through the back in a fish's mouth: gone
        if let c = held, c.z < -tank.depth + 4 {
            if log { print(String(format: "  sticker: carried out through the back t=%.2f", t)) }
            p.remove(); peel = nil; scene?.looseSticker = nil; return
        }
        scene?.looseSticker = p.loose ? p.publish(scene?.looseSticker) : nil
    }
    private var peelDoneFor = -1
    private var peelDbg = -1

    /// A new landing's silt covers a sticker lying on the bed (it is removed).
    private func coverLooseSticker(by s: Sleeve) {
        guard let p = peel, p.stage == .resting, p.sleeve !== s else { return }
        if log { print(String(format: "  sticker: covered by the new landing's silt t=%.2f", simTime)) }
        p.remove(); peel = nil; scene?.looseSticker = nil
    }

    // MARK: the net (round 4)

    /// Hook the net's effects to this component's particles, silt, caustics and the scene; the net's water node
    /// goes in with the sleeves (apparent depth), its air node (the handle above the water, drops) in `airRoot`.
    private func installNet(scene: AquariumScene) {
        node.addChildNode(net.waterNode)
        scene.airRoot.addChildNode(net.airNode)
        if buildVisuals { scene.markReflected(net.waterNode) }
        net.log = log
        net.siltImpact = { [unowned self] p0, p1, out, k in
            guard let w = currentWorld else { return }
            silt.impact(from: p0, to: p1, out: out, twoSided: true, strength: k, sand: w.sand)
        }
        // (round 6: short puffs, gone in a few seconds: the long 15 to 25 s haze from the exit sat at the new album's foot
        // like a fog sprite)
        net.siltPuff = { [unowned self] p, v, r, m in silt.emit(at: p, velocity: v, radius: r, mass: m, short: true) }
        net.grains = { [unowned self] p, out, sp, n in particles.emitGrains(at: p, out: out, speed: sp, count: n) }
        net.bubble = { [unowned self] p, v, r in particles.addBubble(p: p, v: v, r: r) }
        net.plume = { [unowned self] p, e, l, v, n in particles.emitPlume(at: p, along: e, length: l, velocity: v, count: n) }
        net.ripple = { [weak scene] r in scene?.caustics?.ripples.append(r) }
        net.disturb = { [unowned self, weak scene] p, k in scene?.disturb(AquariumDisturbance(position: p, strength: k, time: TimeInterval(simTime))) }
        net.splash = { [weak scene] sp in scene?.splashes.append(sp) }
        pull.log = log
        pull.siltImpact = net.siltImpact
        pull.siltPuff = net.siltPuff
        pull.grains = net.grains
        pull.bubble = net.bubble
        pull.plume = net.plume
        pull.disturb = net.disturb
        pull.splash = net.splash
        tongs.log = log
        tongs.siltImpact = net.siltImpact
        tongs.siltPuff = net.siltPuff
        tongs.grains = net.grains
        tongs.bubble = net.bubble
        tongs.plume = net.plume
        tongs.ripple = net.ripple
        tongs.disturb = net.disturb
        tongs.splash = net.splash
        tongs.onNoGrip = { [unowned self] o, seed in tongsNoGrip(o, seed: seed) }
        if let tm = tongs.model {
            node.addChildNode(tm.waterNode)
            scene.airRoot.addChildNode(tm.airNode)
            // (the water copy is in the sleeve category, lit like the album; AquariumTongsModel.followLight)
            if asynchronous && buildVisuals { scene.prepare(tm.waterNode); scene.prepare(tm.airNode) }
            if buildVisuals { tm.warmupNodes().forEach { scene.registerWarmup($0) } }
        }
        if asynchronous && buildVisuals { scene.prepare(net.waterNode); scene.prepare(net.airNode) }
        // round 4: every variant this component draws later goes in the scene's warm-up registry (drawn for the
        // first seconds under the bed, by the view and the mirrors): the net (wire, binding, bag in and above the
        // water, drops), a sleeve and its air copy (no medium), the particles and the silt
        if buildVisuals {
            net.warmupNodes().forEach { scene.registerWarmup($0) }
            let m = primerModel ?? AquariumSleeveModel(cover: nil, title: "Aquarium", artist: "", physics: physics, seed: 2, scene: scene)
            let body = m.node.clone(); scene.markSleeve(body); scene.registerWarmup(body)
            let air = m.makeAirCopy().clone(); AquariumSleeveDrop.markAir(air); scene.registerWarmup(air)
            scene.registerWarmup(particles.node); scene.registerWarmup(silt.node)
        }
    }

    /// A pending drop superseded by a newer song before it was let go: never drops; its art is let go.
    private func cancel(_ s: Sleeve) {
        if log { print(String(format: "sleeve %d '%@' skipped at t=%.2f (a newer song is due)", s.id, s.track.title, simTime)) }
        prepLock.lock(); let st = s.prep; prepLock.unlock()
        // (a model still being built off the render thread is simply dropped when that finishes)
        if st != .building, st != .planning, let m = s.model {
            for root in [m.node, m.airCopy].compactMap({ $0 }) { AquariumSleeveDrop.releaseImages(root) }
            s.model = nil
        }
        s.track.cover = nil
        s.state = .buried
    }

    /// May the due sleeve `s` be let go? Not while an old album stands, falls or rides the net (unless the net
    /// says it is clear: the old one face down in the bag and the net out of the water or well to the side).
    /// Starts the net for the old album when it is at rest.
    private func gateOpen(for s: Sleeve) -> Bool {
        let standing = sleeves.filter { $0 !== s && ($0.state == .resting || $0.state == .propped || $0.state == .knocked || $0.state == .falling) }
        let exitActive = net.active || pull.active || tongs.active || tongs.pending
        if standing.isEmpty && !exitActive { return true }
        if !exitActive, let o = standing.last {
            // (one still falling after a quick skip is taken once it is down, or after 12 s whatever it is doing)
            let down = o.state == .resting || o.state == .propped || o.body.asleep || simTime - o.steerStart > 12
            if down { startNet(o) }
            return false
        }
        if !standing.isEmpty { return false }
        return net.clearForDrop(targetX: s.target?.center.x) && pull.clearForDrop(targetX: s.target?.center.x)
            && tongs.clearForDrop(targetX: s.target?.center.x)
    }

    private func startNet(_ o: Sleeve) {
        if o.easeLeft > 0 { logClearance(o, "taken before its ease finished"); o.easeLeft = 0 }   // (albumlook round 4)
        if o.shadeStamped { stampShade(o, -1) }
        o.state = .netted
        o.retireStart = simTime
        o.spot = -1
        o.target = nil
        o.body.asleep = true; o.body.v = .zero; o.body.w = .zero
        let seed = AquariumSleeveSticker.hash(o.track.key) &+ UInt64(o.id) &* 0x9E37 &+ self.seed
        // which exit: the setting (alternate by default: the pull first after launch, then the net, ...); the net
        // takes it only when its whole visit checks out against this album's pose, else the pull does
        let want = AquariumSleeveExit.next()
        if want == .tongs {
            tongs.hard = { [unowned self] p in groundDistance(p) }
            // (the host anemone's crown and soft tentacles part round the jaws: its body and the firm reef bodies are avoided)
            // (round 3: soft things too, at their full reach: the host anemone's whole open crown to the tentacle tips,
            // the other anemones and worms; the board and the tool plan round them and the lift draws clear of them)
            var avoid: [(SIMD3<Float>, Float, Float)] = scene?.hostAnemone.map { [($0.position - SIMD3(0, $0.radius * 0.6, 0), $0.radius * 1.6, $0.radius * 0.85)] } ?? []
            if let hc = scene?.plantBed?.reef?.hostCrown {
                avoid.append((hc.disc - SIMD3(0, 2, 0), hc.tentacleLength * 1.1 + 4, hc.crownRadius))
            }
            avoid += (scene?.plantBed?.reef?.obstacles ?? []).filter { $0.softness < 0.5 }.map { ($0.base, $0.height, $0.softness > 0.1 ? $0.radius * 1.1 : $0.radius * 0.75) }
            tongs.avoid = avoid
            // round 2: planned off the render thread; the pull takes it if no grip passes (`tongsNoGrip`)
            tongs.begin(album: o, at: simTime, seed: seed, half: physics.half, thick: physics.thickness, mass: physics.mass, volume: physics.volume,
                        dents: { [dents] x, z in dents.offset(x: x, z: z) }, base: { [baseSand] x, z in baseSand.height(x, z) })
            return
        }
        if want == .net {
            net.sand = { [baseSand, dents] x, z in baseSand.height(x, z) + dents.offset(x: x, z: z) }
            net.hard = { [unowned self] p in groundDistance(p) }
            net.avoid = scene?.hostAnemone.map { [($0.position, $0.radius)] } ?? []
            if net.start(album: o, at: simTime, seed: seed, half: physics.half, thick: physics.thickness) {
                print(String(format: "Aquarium: album %d leaves in the net t=%.2f", o.id, simTime)); fflush(stdout)
                return
            }
            let u0 = o.body.up, r0 = o.body.right
            print(String(format: "Aquarium: the net has no clean way to album %d at (%.1f, %.1f, %.1f) up (%.3f, %.3f, %.3f) right (%.3f, %.3f, %.3f) (%@); the pull takes it", o.id, o.body.x.x, o.body.x.y, o.body.x.z, u0.x, u0.y, u0.z, r0.x, r0.y, r0.z, net.refusal)); fflush(stdout)
        }
        startPull(o, seed: seed)
    }

    private func startPull(_ o: Sleeve, seed: UInt64) {
        pull.sand = { [baseSand, dents] x, z in baseSand.height(x, z) + dents.offset(x: x, z: z) }
        pull.hard = { [unowned self] p in groundDistance(p) }
        pull.start(album: o, at: simTime, seed: seed, half: physics.half, thick: physics.thickness)
        print(String(format: "Aquarium: album %d leaves by the pull t=%.2f", o.id, simTime)); fflush(stdout)
    }

    /// The tongs found no grip anywhere (expected never): the pull takes the album, logged and counted.
    private func tongsNoGrip(_ o: Sleeve, seed: UInt64) {
        tongsFallbacks += 1
        AquariumSleeveTongs.say(String(format: "Aquarium: INVARIANT the tongs found no grip on album %d at (%.1f, %.1f, %.1f) (%@); the pull takes it (fallbacks %d)", o.id, o.body.x.x, o.body.x.y, o.body.x.z, tongs.refusal, tongsFallbacks))
        startPull(o, seed: seed)
    }

    /// The net's step (its own fixed 120 Hz clock), what it publishes, and the album it has taken.
    private func stepNet(_ t: Float, world: AquariumSleeveWorld) {
        let pulling = pull.active
        pull.update(time: t)
        tongs.update(time: t)
        guard net.active || pulling || tongs.active || tongs.pending || net.drops.count > 0 else { scene?.net = nil; return }
        if net.active || !pulling {
            net.sand = { [baseSand, dents] x, z in baseSand.height(x, z) + dents.offset(x: x, z: z) }
            net.hard = { [unowned self] p in groundDistance(p) }
            net.update(time: t, caught: scene?.netCaughtFish)
        } else {
            net.stepDrops(time: t)
        }
        scene?.net = net.state ?? pull.state ?? tongs.state
        for s in sleeves where s.state == .netted {
            let b = s.body
            b.immersion = max(0, min(1, (tank.waterline - b.x.y) / physics.half * 0.5 + 0.5))
            let inNet = net.active && net.album === s && !net.albumOut
            let inPull = pull.active && pull.album === s && !pull.albumOut
            let inTongs = (tongs.active || tongs.pending) && tongs.album === s && !tongs.albumOut
            if !inNet && !inPull && !inTongs {
                // (QA D11: nothing is removed while it can be seen: the camera sees up to the tank's top rim)
                var low: Float = 1e3
                for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { low = min(low, b.world(SIMD3(u * physics.half, v * physics.half, 0)).y) }
                if low < tank.height { removedInView += 1; print(String(format: "Aquarium: INVARIANT album %d removed in view (lowest corner y %.1f, t=%.2f)", s.id, low, simTime)) }
                // out of the top of the frame (or the visit ended): gone; the visuals loop lets go of its art
                s.state = .buried
                if s.hiddenTime < 0 { s.hiddenTime = simTime }
                if log { print(String(format: "  album %d out of the tank t=%.2f (taken at %.2f, out of the water at %.2f)", s.id, simTime, s.retireStart, max(net.albumHiddenTime, pull.albumHiddenTime, tongs.albumHiddenTime))) }
            }
        }
    }

    /// Any of the album above the waterline (the copy in the air draws it).
    private func netAboveWater(_ s: Sleeve) -> Bool {
        let a = physics.half
        for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] where s.body.world(SIMD3(u * a, v * a, 0)).y > tank.waterline - 0.3 { return true }
        return false
    }

    /// Everything that broke the surface since the last update (the net's hoop, the album, a fish leaping out or
    /// diving back): rings in the surface and the caustics, bubbles below for what went in, drops above, and for a
    /// strong one a small crown. The list is emptied.
    private func consumeSplashes(world: AquariumSleeveWorld) {
        guard let sc = scene, !sc.splashes.isEmpty else { return }
        let wl = tank.waterline
        for sp in sc.splashes {
            let k = max(0.1, min(1.2, sp.strength))
            if let c = sc.caustics {
                c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(sp.x, sp.z), t0: simTime, amp: 0.012 + 0.03 * k, k: 2.4, speed: 22, decay: 1.8, width: 1.6))
                c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(sp.x, sp.z), t0: simTime + 0.25, amp: (0.012 + 0.03 * k) * 0.5, k: 1.5, speed: 27, decay: 2.6, width: 2.8))
            }
            if sp.entering {
                particles.emitPlume(at: SIMD3(sp.x, wl - 0.8, sp.z), along: SIMD3(1, 0, 0), length: 2 + 6 * k,
                                    velocity: SIMD3(0, -18 - 30 * k, 0), count: Int(20 + 110 * k))
            } else {
                particles.emitPlume(at: SIMD3(sp.x, wl - 0.5, sp.z), along: SIMD3(1, 0, 0), length: 2 + 4 * k, velocity: SIMD3(0, 4, 0), count: Int(8 + 30 * k))
            }
            // above: drops thrown up, a crown for the strong ones
            let n = Int(6 + 40 * k) + (k > 0.55 ? Int(30 * k) : 0)
            for i in 0..<n {
                let a = Float(i) / Float(n) * 2 * .pi + rng.range(-0.2, 0.2)
                let crown = k > 0.55 && i % 2 == 0
                let out = (crown ? rng.range(25, 55) : rng.range(5, 30)) * k
                let up = (crown ? rng.range(60, 120) : rng.range(30, 110)) * (sp.entering ? 1 : 0.7) * k.squareRoot()
                let r0: Float = crown ? 1.0 + 1.5 * k : 0.6
                net.drops.emit(p: SIMD3(sp.x + cos(a) * r0, wl + 0.3, sp.z + sin(a) * r0 * 0.8),
                               v: SIMD3(cos(a) * out, up, sin(a) * out * 0.8), r: rng.unit() < 0.3 ? rng.range(0.14, 0.26) : rng.range(0.05, 0.14))
            }
            // (fish fix: a cory's gulp or a pinch of food (0.04 to 0.2) was floored to k 0.1 and startled the whole tank
            // at 0.35: every gulp sent the angelfish, the puffer and the discus off to hide. Small dimples are felt as
            // what they are; the net, the album and a leaping fish still scare.)
            let felt = sp.strength < 0.25 ? sp.strength : min(0.8, 0.3 + 0.5 * k)
            scene?.disturb(AquariumDisturbance(position: SIMD3(sp.x, wl - 2, sp.z), strength: felt, time: TimeInterval(simTime)))
        }
        sc.splashes.removeAll()
    }

    /// One-line summary of each sleeve, for checks: state, fall time, lean, where it rests.
    public func summary() -> [String] {
        let inv = String(format: "invariants: net faults %d, pull faults %d, tongs faults %d (fallbacks to the pull %d), removed in view %d", net.invariantFaults, pull.invariantFaults, tongs.invariantFaults, tongsFallbacks, removedInView)
        return [inv] + summaryLines()
    }

    private func summaryLines() -> [String] {
        (prof ? [String(format: "prof: solver %.0f ms, bubbles+grains %.0f ms, silt %.0f ms (peak %d particles), deposits %.0f ms, geometry %.0f ms", profTimes[0], profTimes[1], profTimes[2], silt.peak, profTimes[3], profTimes[4])] : []) +
        sleeves.map { s in
            let b = s.body
            let spotName = s.spot >= 0 && s.spot < spots.count ? spots[s.spot].name : "-"
            return String(format: "sleeve %d %@ state=%@ entry=%.2f land=%.2f fall=%.2fs settled=%.2f lean=%.1f normalZ=%.2f up=(%.2f,%.2f,%.2f) pos=(%.1f,%.1f,%.1f) readable=%@ spot='%@'%@",
                          s.id, s.arrival.rawValue, "\(s.state)", s.entryTime, s.landTime, s.landTime - s.entryTime, s.settledTime,
                          leanDegrees(b), b.normal.z, b.up.x, b.up.y, b.up.z, b.x.x, b.x.y, b.x.z,
                          readable(s) ? "yes" : "NO", spotName, s.fallback ? " FALLBACK" : "") + (s.imperfect ? (s.flat ? " imperfect flat" : " imperfect") : "") + ((s.state == .resting && coverHidden(center: b.x, q: b.q)) ? " partly-hidden" : "") +
                (s.retireStart >= 0 ? String(format: " netted=%.2f hidden=%.2f", s.retireStart, s.hiddenTime) : "")
        }
    }

    /// The outcome check (`--sleeve-check`): at rest, cover facing the viewer, 60 degrees or steeper (or the
    /// arrival's own propped angle for a knocked one), and nothing in front of the art.
    func readable(_ s: Sleeve) -> Bool {
        let b = s.body
        guard s.state == .resting || s.state == .propped else { return s.state == .buried || s.state == .netted }
        if s.flat && s.state == .resting { return s.body.normal.y > 0.85 }
        let minLean: Float = s.state == .propped ? 18 : (s.imperfect ? 45 : 60)
        return leanDegrees(b) >= minLean && b.normal.z > 0.35 && coverHiddenReason(center: b.x, q: b.q, allow: partlyHiddenAllow) == 0
    }
}

// MARK: - Hauling: retired in round 4

/// Round 4 (the net, Justin 2026-11-12): the old album leaves in the green net every time, so nothing is left lying
/// in the tank for the crayfish to haul. The face stays (the crayfish and the render tool's `--haul` still compile
/// against it) but there is never a retired sleeve: `retiredSleeve` is always nil.
extension AquariumSleeveDrop: AquariumSleeveHauling {
    public var retiredSleeve: AquariumRetiredSleeve? { nil }
    public func beginHaul(id: Int) -> Bool { false }
    public func haul(id: Int, grip: SIMD3<Float>, velocity: SIMD3<Float>) {}
    public func endHaul(id: Int, outOfView: Bool) {}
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
    /// Contact shade (round 3b): where a resting sleeve's foot meets the sand, the crease is in its shadow.
    private var shade: [Float]
    private var dirty = false
    private var depositDirty = false
    private var uploads = 0
    let texture: MTLTexture?

    init(tank: AquariumTankSpec, device: MTLDevice?) {
        x0 = -tank.width / 2; z0 = -tank.depth
        W = Int(tank.width / step) + 1; H = Int(tank.depth / step) + 1
        h = [Float](repeating: 0, count: W * H)
        dep = [Float](repeating: 0, count: W * H)
        shade = [Float](repeating: 0, count: W * H)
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
        box = (0, W - 1, 0, H - 1)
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
        // the kernel (a dent about a centimetre across and the rim of displaced sand, about 2 cm out) is
        // tabulated once on the grid's own cells: no exp per cell (round 3: dig was a quarter of the landing's
        // physics cost); the dent centre snaps to the nearest cell (2.5 mm)
        let n = digN
        let ci = Int(((x - x0) / step).rounded()), cj = Int(((z - z0) / step).rounded())
        let j0 = max(0, cj - n), j1 = min(H - 1, cj + n), i0 = max(0, ci - n), i1 = min(W - 1, ci + n)
        guard j0 <= j1, i0 <= i1 else { return }
        let side = 2 * n + 1
        let w = W
        digKernel.withUnsafeBufferPointer { ker in
            h.withUnsafeMutableBufferPointer { hp in
                for j in j0...j1 {
                    let row = (j - cj + n) * side - ci + n
                    for i in i0...i1 {
                        let k = j * w + i
                        hp[k] = max(-1.0, min(0.45, hp[k] + depth * ker[row + i]))
                    }
                }
            }
        }
        dirty = true
        markBox(i0, i1, j0, j1)
    }

    /// The part of the grid changed since the last upload (only that is sent to the texture).
    private var box = (i0: Int.max, i1: -1, j0: Int.max, j1: -1)
    private func markBox(_ i0: Int, _ i1: Int, _ j0: Int, _ j1: Int) {
        box = (min(box.i0, i0), max(box.i1, i1), min(box.j0, j0), max(box.j1, j1))
    }

    private var digN: Int { Int(2.0 * 1.6 / step) }
    private lazy var digKernel: [Float] = makeDigKernel()
    private func makeDigKernel() -> [Float] {
        let r: Float = 0.9, rimR: Float = 2.0
        let n = digN
        var k = [Float](repeating: 0, count: (2 * n + 1) * (2 * n + 1))
        for j in -n...n { for i in -n...n {
            let d2 = Float(i * i + j * j) * step * step
            k[(j + n) * (2 * n + 1) + i + n] = -exp(-d2 / (r * r)) + 0.42 * exp(-pow((sqrt(d2) - rimR) / 0.7, 2))
        } }
        return k
    }

    /// Add (or with a negative amount, take away) contact shade along the segment p0 to p1 on the bed: strongest
    /// on the line, falling off over `width` cm, more on the side `back` (behind the board, under its lean).
    func shadeLine(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, back: SIMD2<Float>, width: Float, amount: Float) {
        let lo = simd_min(p0, p1) - width * 2, hi = simd_max(p0, p1) + width * 2
        let i0 = max(0, Int((lo.x - x0) / step)), i1 = min(W - 1, Int((hi.x - x0) / step))
        let j0 = max(0, Int((lo.y - z0) / step)), j1 = min(H - 1, Int((hi.y - z0) / step))
        guard i0 <= i1, j0 <= j1 else { return }
        let ab = p1 - p0, L2 = max(simd_dot(ab, ab), 1e-4)
        for j in j0...j1 { for i in i0...i1 {
            let q = SIMD2<Float>(x0 + Float(i) * step, z0 + Float(j) * step)
            let t = max(0, min(1, simd_dot(q - p0, ab) / L2))
            let d = q - (p0 + ab * t)
            let behind = simd_dot(d, back) > 0
            let w = width * (behind ? 4.0 : 0.9)   // (albumlook: the leaning board shades the bed behind and under it; was 1.6 / 0.7)
            let k = j * W + i
            shade[k] = max(0, shade[k] + amount * exp(-simd_dot(d, d) / (w * w)))
        } }
        dirty = true
        markBox(i0, i1, j0, j1)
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
        markBox(i0, i1, j0, j1)
    }

    /// Hook the bed's material: geometry follows the dents, surface darkens turned sand and shows the film.
    func install(on sand: AquariumSand) {
        if ProcessInfo.processInfo.environment["AQ_NO_DENTS"] != nil { return }   // integration diagnosis
        guard let bed = sand.node.childNode(withName: "sand.bed", recursively: false), let m = bed.geometry?.firstMaterial, let t = texture else { return }
        var mods = m.shaderModifiers ?? [:]
        mods[.geometry] = AQSleeveShaders.sandGeometry
        // round 4 (gravel): merged after the gravel's own surface modifier instead of replacing it
        if !(mods[.surface] ?? "").contains("sl_dents2") { mods[.surface] = AquariumSand.mergeSurface(mods[.surface], AQSleeveShaders.sandSurface) }
        m.shaderModifiers = mods
        let prop = SCNMaterialProperty(contents: t)
        let rect = SCNVector4(SIMD4<Float>(x0 - step / 2, z0 - step / 2, 1 / (Float(W) * step), 1 / (Float(H) * step)))
        m.setValue(prop, forKey: "sl_dents")
        m.setValue(NSValue(scnVector4: rect), forKey: "sl_dentRect")
        m.setValue(NSNumber(value: step), forKey: "sl_dentStep")
        m.setValue(SCNMaterialProperty(contents: t), forKey: "sl_dents2")
        m.setValue(NSValue(scnVector4: rect), forKey: "sl_dentRect2")
        sand.bindDents(t, rect: rect)   // round 6: the gravel's stone layer rides the dents too
        upload()
    }

    func upload() {
        uploads += 1
        guard let t = texture, dirty || (depositDirty && uploads % 15 == 0), box.i1 >= box.i0, box.j1 >= box.j0 else { return }   // the film builds slowly
        // only the rectangle that changed (a landing touches a few hundred cells of the 127 k)
        let bw = box.i1 - box.i0 + 1, bh = box.j1 - box.j0 + 1
        var px = [Float](repeating: 0, count: bw * bh * 2)
        for j in 0..<bh { for i in 0..<bw {
            let k = (box.j0 + j) * W + box.i0 + i
            // (round 6: the landing's own silt deposit cancelled the contact shade in the old dep - shade: the shade wins,
            // and no pale film sits under it)
            px[(j * bw + i) * 2] = h[k]; px[(j * bw + i) * 2 + 1] = shade[k] > 0.02 ? -shade[k] : dep[k]
        } }
        px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(box.i0, box.j0, bw, bh), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bw * 8) }
        dirty = false; depositDirty = false
        box = (Int.max, -1, Int.max, -1)
    }
}


/// The flow field sampled on a coarse grid (8 cm cells), refreshed a few cells per update (the whole grid every two
/// seconds or so at 60 fps), read trilinearly: for the particles, the silt and the loose sticker, which sample the flow
/// thousands of times a second and need only its broad currents (round 4, the stutter on the dense layouts).
final class AquariumFlowCache {
    let cell: Float = 8
    let nx: Int, ny: Int, nz: Int
    let origin: SIMD3<Float>
    private var v: [SIMD3<Float>]
    private var next = 0
    private var filled = false
    init(tank: AquariumTankSpec) {
        nx = Int((tank.width / cell).rounded(.up)) + 1
        ny = Int((tank.height / cell).rounded(.up)) + 1
        nz = Int((tank.depth / cell).rounded(.up)) + 1
        origin = SIMD3(-tank.width / 2, 0, -tank.depth)
        v = [SIMD3<Float>](repeating: .zero, count: nx * ny * nz)
    }
    func refresh(time: Float, budget: Int, flow: (SIMD3<Float>, Float) -> SIMD3<Float>) {
        let n = v.count
        let count = filled ? budget : n
        for _ in 0..<count {
            let i = next % nx, j = (next / nx) % ny, k = next / (nx * ny)
            v[next] = flow(origin + SIMD3(Float(i), Float(j), Float(k)) * cell, time)
            next = (next + 1) % n
        }
        filled = true
    }
    func sample(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let f = (p - origin) / cell
        let fx = max(0, min(Float(nx - 1) - 1e-3, f.x)), fy = max(0, min(Float(ny - 1) - 1e-3, f.y)), fz = max(0, min(Float(nz - 1) - 1e-3, f.z))
        let i = Int(fx), j = Int(fy), k = Int(fz)
        let u = fx - Float(i), w = fy - Float(j), t = fz - Float(k)
        func at(_ a: Int, _ b: Int, _ c: Int) -> SIMD3<Float> { v[(c * ny + b) * nx + a] }
        let c00 = at(i, j, k) * (1 - u) + at(i + 1, j, k) * u, c10 = at(i, j + 1, k) * (1 - u) + at(i + 1, j + 1, k) * u
        let c01 = at(i, j, k + 1) * (1 - u) + at(i + 1, j, k + 1) * u, c11 = at(i, j + 1, k + 1) * (1 - u) + at(i + 1, j + 1, k + 1) * u
        return (c00 * (1 - w) + c10 * w) * (1 - t) + (c01 * (1 - w) + c11 * w) * t
    }
}
