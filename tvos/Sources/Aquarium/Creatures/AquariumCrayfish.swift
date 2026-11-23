import Foundation
import SceneKit
import simd

// The electric blue crayfish: one articulated animal on a small CPU controller (fixed 60 Hz steps from t = 0,
// seeded, so the same scene time gives the same pose).
//
// - Walking: four pairs of walking legs in a metachronal gait (a wave runs from the back pair to the front on
//   each side, the two sides half a cycle apart, duty factor 0.72, so never more than two feet in the air). A
//   planted foot keeps its world position until it lifts; a swinging foot is aimed at where its rest position
//   will be at touchdown, a little ahead, and set on the ground (sand, or the top of a low stone) found under
//   it. Two-bone IK per leg (knee high and out), the dactyl to the foot. The body rides on the planted feet:
//   height and pitch and roll from them, a little bob from the steps.
// - The chelipeds are posed forward (FK): carried low and ahead, raised, spread and opened in threat, held
//   together in a tail-flip, lowered to grip in a haul. The fingers open and close.
// - Antennae: verlet chains in water (stiff near the base, whippy at the tip), their bases swept on slow
//   rhythms and turned toward whatever the animal attends to; they trail when it moves and stream forward
//   in a tail-flip. Antennules flick, the third maxillipeds flutter, the abdomen breathes.
// - Behaviour: forage (walk a little, stop, pick at the sand with the first walking legs and lift the bits
//   to the mouth), face and threaten a fish that comes close (big fish fully, tetras a little), escape a
//   startle with a backward tail-flip (several fast flips, silt), run to the den, hide, re-emerge cautiously
//   later than the fish; and, some songs, haul the retired sleeve out of view (AquariumSleeveHauling).

public final class AquariumCrayfish: AquariumAnimals {
    /// Round 4: off. The old album leaves in the net, so there is never a retired sleeve to haul (the haul code is
    /// kept for now; the integration worker may delete it).
    public static var haulsRetiredSleeve = false
    public let node = SCNNode()
    let skeleton: SCNNode
    let bones: [SCNNode]
    let rig: CrayfishRig
    /// Rig cm to true cm (1 at 1.8x life).
    public let k: Float
    /// Albumfish: its memory of the album (FishAlbumFear; read for the trace: its own disturbance code already freezes
    /// with the claws up when the splash is far and tail-flips home when it is near).
    private var albumFear = FishAlbumFearState(label: "albumfear.crayfish")
    private let albumTemper = FishTemperament.named("crayfish")
    weak var scene: AquariumScene?
    let seed: UInt64
    public var society: FishSociety?
    /// critters2: the corydoras, so its antennae bend round them and it steps round them.
    public weak var corys: AquariumCorydoras?
    public var triangleCount: Int { rig.triangles }
    /// Hauling of the retired sleeve: chance per sleeve (seeded per sleeve id), and the wait after calm.
    public var haulChance: Float = 0.5
    public var haulDelay: ClosedRange<Float> = 14...26
    /// Look development: force the haul whatever the dice say.
    public var forceHaul = false
    /// Log behaviour changes (AQ_CRAY_LOG).
    public var log = ProcessInfo.processInfo.environment["AQ_CRAY_LOG"] != nil

    // ---- state
    enum Mode: String { case forage, pick, pause, threat, flip, flee, den, emerge, haulApproach, haulGrip, haul, haulRelease }
    struct Leg {
        var foot = SIMD3<Float>.zero          // world
        var swing = false
        var lift = SIMD3<Float>.zero
        var target = SIMD3<Float>.zero
        var phase: Float = 0
    }
    struct State {
        var pos = SIMD3<Float>.zero
        var yaw: Float = 0
        var pitch: Float = 0, roll: Float = 0
        var vel = SIMD3<Float>.zero           // world
        var vf: Float = 0                     // forward speed (cm/s), negative backwards
        var vs: Float = 0                     // sideways (cm/s, toward its left when positive turn)
        var yawRate: Float = 0
        var sideV: Float = 0
        var gait: Float = 0
        var legs = [Leg](repeating: Leg(), count: 8)
        var mode: Mode = .forage
        var modeT: Float = 0
        var goal = SIMD3<Float>.zero
        var faceTarget: SIMD3<Float>?
        var clawRaise: Float = 0, clawSpread: Float = 0, clawOpen: Float = 0.1, clawLow: Float = 0
        var clawRaiseT: Float = 0, clawSpreadT: Float = 0, clawOpenT: Float = 0.1, clawLowT: Float = 0
        var tuck: Float = 0
        var flex = [Float](repeating: 0, count: 7)
        var fan: Float = 0
        var airborne = false
        var flipsLeft = 0, flipT: Float = 0, flipPeriod: Float = 0.26, flipDir = SIMD3<Float>(1, 0, 0)
        var lastDisturb: Double = -1
        var calmSince: Double = 0
        var hideUntil: Double = 0
        /// Round 5: the scene time the fright clock lets it leave the den after a knock (nil: no knock hold).
        var knockRelease: Double?
        var flipBoost: Float = 1       // thrust multiplier: a knock flips harder, straight at cover
        /// Round 5: cover to run to instead of the den (a den the camera can still see into; nil: the den).
        var knockSpot: SIMD3<Float>?
        var pickT: Float = -1, pickSide = 0, picksLeft = 0, pickSpot = SIMD3<Float>.zero
        var antennae: [[SIMD3<Float>]] = []
        var antennaePrev: [[SIMD3<Float>]] = []
        var antennuleFlick: [Float] = [0, 0], antennuleNext: [Float] = [0.5, 0.9]
        var attend: SIMD3<Float>?
        var haulId: Int?, haulDest = SIMD3<Float>.zero, haulTug: Float = 0, haulDir = SIMD3<Float>(1, 0, 0)
        var haulDecided: [Int: Bool] = [:]
        var haulToHidden = false
        var haulEst = SIMD3<Float>.zero, haulReach: Float = 0
        var haulStart: Double = 0
        var gripWorld = SIMD3<Float>.zero, gripPrev = SIMD3<Float>.zero
        var lastBig: Double = -100
        var breath: Float = 0
    }
    var s = State()
    var frozen = false
    var rng: AquariumRandom
    var simTime: Double = 0
    var started = false
    let h: Float = 1.0 / 60
    var den: (mouth: SIMD3<Float>, inside: SIMD3<Float>, facing: SIMD3<Float>, cave: Bool) = (.zero, .zero, SIMD3(0, 0, 1), false)
    var hidden: [SIMD3<Float>] = []           // sand spots the camera cannot see (behind the hardscape)
    var start = SIMD3<Float>.zero
    var startYaw: Float = 0
    var tank: AquariumTankSpec
    var sandHeight: ((Float, Float) -> Float)?
    var hardscape: AquariumHardscape? { scene?.hardscape }
    /// Rest foot positions (body space, rig cm) per leg (side * 4 + pair).
    var rest = [SIMD3<Float>](repeating: .zero, count: 8)
    let duty: Float = 0.72
    var phaseOffset = [Float](repeating: 0, count: 8)
    /// What the render tool follows.
    public var position: SIMD3<Float> { s.pos }
    public var modeName: String { s.mode.rawValue }
    public private(set) var bodyHeight: Float = 0

    public init?(scene: AquariumScene, scale: Float, seed: UInt64, startAt: SIMD3<Float>? = nil) {
        self.scene = scene
        self.seed = seed
        self.tank = scene.tank
        self.k = scale / 1.8
        rng = scene.random.fork("crayfish.\(seed)")
        let built = CrayfishModel.build(medium: scene.medium, seed: UInt32(truncatingIfNeeded: seed &* 2654435761 &+ 7))
        skeleton = built.skeleton; bones = built.bones; rig = built.rig
        node.name = "crayfish"
        skeleton.addChildNode(built.node)
        node.addChildNode(skeleton)
        skeleton.simdScale = SIMD3(repeating: k)
        sandHeight = { [weak scene] x, z in scene?.sandHeight(x: x, z: z) ?? 2 }
        // legs: rest spread, and the gait's phase offsets (back to front wave, sides half a cycle apart)
        for si in 0..<2 {
            let sg: Float = si == 0 ? -1 : 1
            for i in 0..<4 {
                let hip = rig.legs[si][i].hip
                // critters2: feet in a fore-and-aft row close beside the body (front pairs reaching forward, back pairs
                // back), not a wide even ring round it: the old ring (out 4.9 to 5.8 cm past the hip) read as a spider
                let fwd: [Float] = rig.hybrid ? [2.6, 1.0, -0.9, -2.8] : [1.7, 0.7, -0.5, -1.9]
                let out: [Float] = rig.hybrid ? [2.5, 2.9, 2.9, 2.6] : [3.9, 4.5, 4.6, 4.2]
                rest[si * 4 + i] = SIMD3(hip.x + fwd[i], 0, sg * (abs(hip.z) + out[i]))
                phaseOffset[si * 4 + i] = (Float(3 - i) * 0.25 + Float(si) * 0.5).truncatingRemainder(dividingBy: 1)
            }
        }
        findDen()
        var r = rng
        let st = startAt ?? (den.cave ? den.mouth + den.facing * 16 : SIMD3(r.range(-30, 30), 0, r.range(-30, -16)))
        self.start = st
        // critters2: it starts out of the den side-on to the glass (a crayfish seen head-on reads as a spider)
        self.startYaw = den.cave ? atan2(-den.facing.z, den.facing.x) + (r.unit() < 0.5 ? 1.3 : -1.3) : (r.unit() < 0.5 ? r.range(-0.4, 0.4) : .pi + r.range(-0.4, 0.4))
        // look development: AQ_CRAY_START=x,z,yaw places it; AQ_CRAY_FREEZE=1 keeps it standing (no brain)
        if let v = ProcessInfo.processInfo.environment["AQ_CRAY_START"] {
            let p = v.split(separator: ",").compactMap { Float($0) }
            if p.count >= 2 { self.start = SIMD3(p[0], 0, p[1]) }
            if p.count >= 3 { self.startYaw = p[2] }
        }
        frozen = ProcessInfo.processInfo.environment["AQ_CRAY_FREEZE"] != nil
        rng = r
        reset()
    }

    // MARK: - World <-> body

    var orientation: simd_quatf {
        simd_quatf(angle: s.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: s.pitch, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: s.roll, axis: SIMD3(1, 0, 0))
    }
    var forward: SIMD3<Float> { SIMD3(cos(s.yaw), 0, -sin(s.yaw)) }
    var right: SIMD3<Float> { SIMD3(sin(s.yaw), 0, cos(s.yaw)) }
    func toWorld(_ b: SIMD3<Float>, q: simd_quatf? = nil) -> SIMD3<Float> { s.pos + (q ?? orientation).act(b * k) }
    func toBody(_ w: SIMD3<Float>, q: simd_quatf? = nil) -> SIMD3<Float> { (q ?? orientation).inverse.act(w - s.pos) / k }
    /// Yaw-only frame (for feet targets and the brain).
    func flatWorld(_ b: SIMD3<Float>, pos: SIMD3<Float>, yaw: Float) -> SIMD3<Float> {
        let f = SIMD3<Float>(cos(yaw), 0, -sin(yaw)), r = SIMD3<Float>(sin(yaw), 0, cos(yaw))
        return pos + (f * b.x + SIMD3(0, b.y, 0) + r * b.z) * k
    }

    // MARK: - Ground and space

    func sand(_ x: Float, _ z: Float) -> Float { sandHeight?(x, z) ?? 2 }
    /// Overnight motion pass: how far above the bed's height function the underside keeps (cm). The drawn gravel has
    /// grains standing proud of the height field; with no gap the shell sank among them and flickered behind them.
    static var groundClearance: Float = 0.35

    /// The surface under (x, z): the sand, or the top of a low stone or a log within `reach` above the probe.
    func ground(_ x: Float, _ z: Float, from y0: Float? = nil) -> Float {
        let sy = sand(x, z)
        guard let hs = hardscape else { return sy }
        var y = (y0 ?? sy + 6) + 1
        _ = hs
        // inside stone at the probe (a cave roof, an overhang): come down out of it first, then find the floor
        var inside = 0
        while y > sy && solidObjects(SIMD3(x, y, z)) < 0.3 && inside < 30 { y -= 0.4; inside += 1 }
        if y <= sy { return sy }
        var steps = 0
        while y > sy && steps < 24 {
            let d = solidObjects(SIMD3(x, y, z))
            if d < 0.25 { return y }
            y -= max(0.35, d * 0.8); steps += 1
        }
        return sy
    }

    /// Room around a point at body height: hardscape distance (true cm).
    func room(_ p: SIMD3<Float>) -> Float { hardscape?.distance(to: p) ?? 99 }

    // MARK: Solid world (round 4: nothing of it passes through stone, wood, the albums or the glass)

    /// Signed distance (cm) to stone, wood and the standing or lying albums (`sleeveObstacles`); no bed, no glass.
    /// The anemones, urchins and feather dusters on the bed (keep-out discs, as the corydoras use them), seen as
    /// low domes: the crayfish walks round them, never through.
    lazy var reefDomes: [(centre: SIMD3<Float>, radius: Float)] = scene?.plantBed?.reef?.keepOut ?? []
    func solidObjects(_ p: SIMD3<Float>, sleeves: Bool = true) -> Float {
        var d = hardscape?.distance(to: p) ?? 99
        for r in reefDomes {
            var off = p - r.centre; off.y *= 1.6
            d = min(d, simd_length(off) - r.radius * 0.75)
        }
        if sleeves { for o in scene?.sleeveObstacles ?? [] { d = min(d, o.distance(to: p)) } }
        if let n = scene?.net { d = min(d, AquariumBottomCrew.netDistance(n, p), AquariumBottomCrew.netDistance(n, p, ahead: 0.05)) }   // where it is and where it will be next frame (the net moves after the crew)
        return d
    }
    /// The same plus the glass panes (front, back, ends).
    func solid3D(_ p: SIMD3<Float>, sleeves: Bool = true) -> Float {
        min(solidObjects(p, sleeves: sleeves), tank.width / 2 - abs(p.x), -p.z, tank.depth + p.z)
    }
    func solidGrad(_ p: SIMD3<Float>, sleeves: Bool = true) -> SIMD3<Float> {
        let e: Float = 0.25
        let g = SIMD3<Float>(solid3D(p + SIMD3(e, 0, 0), sleeves: sleeves) - solid3D(p - SIMD3(e, 0, 0), sleeves: sleeves),
                             solid3D(p + SIMD3(0, e, 0), sleeves: sleeves) - solid3D(p - SIMD3(0, e, 0), sleeves: sleeves),
                             solid3D(p + SIMD3(0, 0, e), sleeves: sleeves) - solid3D(p - SIMD3(0, 0, e), sleeves: sleeves))
        let l = simd_length(g)
        return l > 1e-5 ? g / l : SIMD3(0, 1, 0)
    }
    /// Move a point out of everything solid (bed included) to `margin` cm clear.
    func pushOut(_ p: inout SIMD3<Float>, margin: Float, sleeves: Bool = true) {
        for _ in 0..<6 {
            let d = solid3D(p, sleeves: sleeves)
            if d >= margin { break }
            p += solidGrad(p, sleeves: sleeves) * (margin - d + 0.02)
        }
        let gy = sand(p.x, p.z) + margin * 0.5
        if p.y < gy { p.y = gy }
    }
    /// The last word on the body (round 4): whatever the mode (walking, a tail-flip, the den), the carapace, head,
    /// tail and the shoulders of the legs end up clear of stone, wood, the albums and the glass.
    func holdOutOfSolids() {
        let den0 = s.mode == .den && den.cave
        let probes: [(SIMD3<Float>, Float)] = [(SIMD3(6, 0, 0), 1.0), (SIMD3(0, 0, 0), 1.4), (SIMD3(-5, 0, 0), 1.2), (SIMD3(-10, -0.2, 0), 0.8), (SIMD3(-12.5, -0.3, 0), 0.6),
                                               (SIMD3(1, 0, 3.4), 0.8), (SIMD3(1, 0, -3.4), 0.8), (SIMD3(-3, 0, 3.2), 0.8), (SIMD3(-3, 0, -3.2), 0.8)]
        for _ in 0..<3 {
            var moved = false
            for (b, r0) in probes {
                let p = toWorld(b)
                let r = (den0 ? 0.35 : r0) * k
                let d = solid3D(p)
                if d < r {
                    var n = solidGrad(p)
                    if s.mode != .flip && !den0 { n.y = max(0, n.y) }   // (in the cave the roof pushes it down, not out)
                    if simd_length(n) < 1e-4 { continue }
                    s.pos += simd_normalize(n) * (r - d)
                    moved = true
                }
            }
            if !moved { break }
        }
        // the underside along its whole length (head, carapace, the abdomen to the fan) stays on top of the gravel, not
        // just the middle: on a slope the head or the tail used to dip into it
        var lift: Float = 0
        // (not in a tail flip: the abdomen curls under and the nose rises, so the whole-length probes held it up in the
        // water, tumbling, long after it should have landed)
        let under: [SIMD3<Float>] = s.mode == .flip ? [SIMD3(0, -0.6, 0)]
            : [SIMD3(5.5, -0.75, 0), SIMD3(0, -0.6, 0), SIMD3(-4.5, -0.6, 0), SIMD3(-8.5, -0.5, 0), SIMD3(-11.5, -0.45, 0)]
        for b in under {
            let c = toWorld(b)
            lift = max(lift, sand(c.x, c.z) + Self.groundClearance - c.y)
        }
        if lift > 0 { s.pos.y += lift }
        // last resort: head, claws' reach, sides and the tail fan inside the tank's glass, whatever happened above
        for b in [SIMD3<Float>(11, 0, 3), SIMD3(11, 0, -3), SIMD3(-13, -0.3, 0), SIMD3(0, 0, 4), SIMD3(0, 0, -4)] {
            let p = toWorld(b)
            let m: Float = 0.4
            if p.z > -m { s.pos.z -= p.z + m }
            if p.z < -tank.depth + m { s.pos.z += (-tank.depth + m) - p.z }
            if p.x > tank.width / 2 - m { s.pos.x -= p.x - (tank.width / 2 - m) }
            if p.x < -tank.width / 2 + m { s.pos.x += (-tank.width / 2 + m) - p.x }
        }
    }

    /// Penetration probes for the render tool's `--solid-check` (world): feet, claw tips and mid points, the
    /// antennae, the body and the tail. Filled by `apply()`.
    public private(set) var limbPoints: [SIMD3<Float>] = []
    var hauling: Bool { s.mode == .haul || s.mode == .haulGrip || s.mode == .haulRelease || s.mode == .haulApproach }

    /// The camera cannot see this point (a straight line to it passes through wood or stone).
    func occluded(_ p: SIMD3<Float>) -> Bool {
        guard let hs = hardscape else { return false }
        let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
        let dir = simd_normalize(cam - p)
        var t: Float = 1.5
        while t < 80 {
            let q = p + dir * t
            if q.z > 0 { return false }
            let d = hs.distance(to: q)
            if d < 0.3 { return true }
            t += max(0.5, d * 0.9)
        }
        return false
    }

    func findDen() {
        let sx = { (x: Float, z: Float) in self.sand(x, z) }
        if let sc = scene?.scape, sc.cave.width > 0 {
            let c = sc.cave
            var facing = SIMD3<Float>(c.mouth.x - c.inside.x, 0, c.mouth.z - c.inside.z)
            if simd_length(facing) < 0.5 { facing = SIMD3(0, 0, 1) }
            den = (SIMD3(c.mouth.x, sx(c.mouth.x, c.mouth.z), c.mouth.z), SIMD3(c.inside.x, sx(c.inside.x, c.inside.z), c.inside.z), simd_normalize(facing), true)
        }
        // hidden sand behind the hardscape, with room for the animal (for dens without a cave, and the haul)
        var spots = [SIMD3<Float>]()
        var x: Float = -62
        while x <= 62 {
            var z: Float = -48
            while z <= -12 {
                let g = sx(x, z)
                let p = SIMD3<Float>(x, g + 2.5, z)
                if room(p) > 5, room(p) < 14, occluded(p), occluded(p + SIMD3(0, 2, 0)) { spots.append(SIMD3(x, g, z)) }
                z += 3
            }
            x += 3
        }
        hidden = spots
        if !den.cave {
            // the hidden spot nearest the middle of the front sand, nose out
            let pick = spots.min { simd_length(SIMD2($0.x, $0.z + 20)) < simd_length(SIMD2($1.x, $1.z + 20)) }
            if let p = pick {
                // face the way out: toward the nearest open, visible sand
                let out = simd_normalize(SIMD3<Float>(-p.x * 0.3, 0, 22) + SIMD3(0, 0, 1e-3))
                den = (p + out * 6, p, out, false)
            } else {
                den = (SIMD3(-50, sx(-50, -40), -40), SIMD3(-55, sx(-55, -45), -45), SIMD3(0.6, 0, 0.8), false)
            }
        }
        if log { print(String(format: "crayfish: den %@ mouth (%.1f %.1f %.1f) inside (%.1f %.1f %.1f), %d hidden spots", den.cave ? "cave" : "behind hardscape",
                              den.mouth.x, den.mouth.y, den.mouth.z, den.inside.x, den.inside.y, den.inside.z, hidden.count)) }
    }

    func reset() {
        s = State()
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("crayfish.\(seed)")
        s.pos = start; s.yaw = startYaw
        // (overnight motion pass: a start in front of the glass was pulled in over the first seconds)
        s.pos.z = min(s.pos.z, -9 * k); s.pos.x = max(-tank.width / 2 + 10 * k, min(tank.width / 2 - 10 * k, s.pos.x))
        s.pos.y = ground(s.pos.x, s.pos.z) + rig.rideHeight * k
        for i in 0..<8 {
            var f = flatWorld(rest[i], pos: s.pos, yaw: s.yaw)
            f.y = ground(f.x, f.z)
            s.legs[i].foot = f
        }
        s.goal = s.pos
        s.antennae = []
        for si in 0..<2 {
            s.antennae.append(rig.antennaRest[si].map { toWorld($0) })
        }
        s.antennaePrev = s.antennae
        siltNode?.reset()
        s.flex = rig.hybrid ? [Float](repeating: 0, count: 7) : [0.02, 0.025, 0.03, 0.03, 0.035, 0.04, -0.06]
        simTime = 0
        started = true
    }

    // MARK: - Update

    public func update(context: AquariumContext) {
        if context.time + 1e-9 < simTime || !started { reset() }
        sandHeight = context.sandHeight
        tank = context.tank
        var steps = 0
        while simTime + Double(h) <= context.time + 1e-9 {
            simTime += Double(h)
            step(context, brain: steps % 3 == 0)
            steps += 1
            if steps > 60 * 600 { break }
        }
        apply()
        siltNode?.rebuild()
        publish()
        feedHaul(dt: Float(context.dt))
    }

    func say(_ m: String) {
        if log { print(String(format: "crayfish t=%6.2f %@", simTime, m)) }
        if let f = Self.logFile { fputs(String(format: "crayfish t=%6.2f %@\n", simTime, m), f); fflush(f) }
        AQMotionLog.write(simTime, "crayfish", m, s.pos)
    }
    /// Look development (overnight motion pass): AQ_CRAY_LOGFILE=/abs/path appends the behaviour log there (the app's
    /// stdout is lost in the harness), plus a line a second with the mode and the height over the gravel.
    static let logFile: UnsafeMutablePointer<FILE>? = ProcessInfo.processInfo.environment["AQ_CRAY_LOGFILE"].flatMap { fopen($0, "a") }

    func setMode(_ m: Mode) {
        if s.mode != m { say("\(s.mode.rawValue) -> \(m.rawValue)") }
        if m == .den && s.mode != .den { denTwist = (rng.unit() < 0.5 ? 1 : -1) * rng.range(0.45, 0.65) }
        s.mode = m; s.modeT = 0
    }

    func step(_ ctx: AquariumContext, brain: Bool) {
        s.modeT += h
        s.breath += h
        reactToDisturbances(ctx)
        dodgeFallingAlbum()
        if FishAlbumFear.trace || FishAlbumFear.needs(scene, albumFear) {
            FishAlbumFear.read(scene, &albumFear, pos: s.pos, L: 10 * k, speed: simd_length(s.vel), albumTemper, kind: "crayfish")
            // albumfish r4: off the next album's way down and landing spot at a walk, long before it comes
            if FishAlbumFear.enabled && albumFear.avoid > 0.15 && (s.mode == .forage || s.mode == .pause || s.mode == .pick) {
                var g = s.pos + albumFear.avoidDir * 25 * k
                g.y = sand(g.x, g.z)
                if s.mode != .forage { setMode(.forage) }
                s.goal = g; s.modeT = 0
            }
        }
        if Self.logFile != nil || AQMotionLog.on, Int(simTime * 60) % 30 == 0 {
            say(String(format: "%@ pos (%.1f %.1f %.1f) over sand %.2f pitch %.2f", s.mode.rawValue, s.pos.x, s.pos.y, s.pos.z, s.pos.y - sand(s.pos.x, s.pos.z), s.pitch))
        }
        if brain && !frozen { think(ctx) }
        unstick()
        if s.mode == .flip { stepFlip(ctx) } else { stepWalk(ctx) }
        holdOutOfSolids()
        stepAppendages(ctx)
        siltNode?.step(dt: h, flow: { ctx.flow.flow(at: $0, time: self.simTime) }, sand: { self.sand($0, $1) })
    }

    // MARK: Disturbances

    func reactToDisturbances(_ ctx: AquariumContext) {
        for d in ctx.disturbances where d.time > s.lastDisturb && d.time <= simTime {
            s.lastDisturb = d.time
            let knock = d.glassTap != nil
            let d = d.felt(at: s.pos)   // tap the glass (AquariumTapGlass.swift)
            let dist = simd_length(d.position - s.pos)
            // the wave reaches it (2 m/s) after the event; stronger and nearer is scarier
            // round 5: a knock is always a full scare (no soft-tap freeze): tail-flip home, stay until the fright clock lets go
            var fear = d.strength * max(0, 1 - dist / 95)
            if knock { fear = 1 }
            // critters2: only a disturbance it feels resets its calm clock (every fin flick and sleeve settle did, so
            // after one fright it sat in the den for the whole song)
            if fear < 0.12 { continue }
            s.calmSince = simTime
            if knock, let sc = scene {
                let rel = sc.frightRelease(id: Int(truncatingIfNeeded: seed), boldness: AquariumScene.boldness(id: Int(truncatingIfNeeded: seed))) ?? (simTime + 7)
                s.knockRelease = rel
                s.calmSince = rel - 18      // the usual 18 s calm wait is the clock's job now
                s.knockSpot = nil
                if !den.cave, !sc.hiddenFromCouch(den.inside + SIMD3(0, 3 * k, 0)),
                   let sp = sc.hideSpot(from: s.pos, aboveSand: 0...3, reach: 70, claim: Int(truncatingIfNeeded: seed)) {
                    s.knockSpot = SIMD3(sp.position.x, sand(sp.position.x, sp.position.z), sp.position.z)
                }
            }
            if s.mode == .den {
                s.hideUntil = knock ? max(s.hideUntil, s.knockRelease ?? 0) : max(s.hideUntil, simTime + Double(rng.range(8, 14)))
                continue
            }
            if case .haul = s.mode { endHaul(outOfView: false) }
            if s.mode == .haulGrip || s.mode == .haulApproach { endHaul(outOfView: false) }
            if fear < 0.3 && dist > 30 && !knock {
                // far off: it freezes with the claws up for a moment where it stands, then carries on (critters2: it
                // used to walk home and hide for half a minute at every distant splash)
                s.faceTarget = nil; s.clawRaiseT = 0.7; s.clawSpreadT = 0.6; s.clawOpenT = 0.5
                s.vf = 0; s.yawRate = 0
                if s.mode == .forage || s.mode == .pause || s.mode == .pick { setMode(.threat) }   // (held 1.5 s, then a pause)
                continue
            }
            // the tail flip: away from the disturbance, toward the den where possible
            var away = s.pos - d.position; away.y = 0
            if simd_length(away) < 1e-3 { away = -forward }
            away = simd_normalize(away)
            var toDen = den.mouth - s.pos; toDen.y = 0
            if simd_length(toDen) > 1 { toDen = simd_normalize(toDen); if simd_dot(toDen, away) > -0.2 { away = simd_normalize(away * 0.6 + toDen * 0.4) } }
            s.flipDir = away
            s.flipBoost = 1
            s.flipsLeft = Int(3 + min(2, fear * 3)) + (rng.unit() < 0.4 ? 1 : 0)
            if knock {
                // straight at cover (it swims backwards, the flip carries it tail first), hard, as many flips as the distance needs
                let goal = s.knockSpot ?? den.inside
                var to = goal - s.pos; to.y = 0
                let dist = simd_length(to)
                if dist > 1 { s.flipDir = to / dist }
                s.flipBoost = 1.7
                s.flipsLeft = max(2, min(7, Int((dist / (10 * k.squareRoot())).rounded(.up))))
            }
            s.flipT = -rng.range(0.04, 0.12)     // latency
            s.flipPeriod = rng.range(0.22, 0.29)
            s.hideUntil = knock ? (s.knockRelease ?? simTime + 7) : simTime + Double(rng.range(10, 18))
            setMode(.flip)
        }
        // round 4: the net coming down close is the classic startle: the tail-flip away from the hoop
        if let n = scene?.net, n.phase == .reaching || n.phase == .scooping, s.mode != .flip, s.mode != .den, simTime > netFlipUntil {
            let dist = simd_length(n.hoopCenter - s.pos) - max(n.hoopHalf.x, n.hoopHalf.y)
            if dist < 14 {
                netFlipUntil = simTime + 25
                if case .haul = s.mode { endHaul(outOfView: false) }
                if s.mode == .haulGrip || s.mode == .haulApproach { endHaul(outOfView: false) }
                var away = s.pos - n.hoopCenter; away.y = 0
                if simd_length(away) < 1e-3 { away = -forward }
                s.flipDir = simd_normalize(away); s.flipBoost = 1
                s.flipsLeft = Int(rng.range(3, 6))
                s.flipT = -rng.range(0.04, 0.1)
                s.flipPeriod = rng.range(0.22, 0.28)
                s.hideUntil = simTime + Double(rng.range(25, 40))
                s.calmSince = simTime
                setMode(.flip)
                say("net close: tail-flip")
            }
        }
    }
    var netFlipUntil: Double = -1

    /// critters2 round 2: an album coming down on it (falling, or knocked) within about half a second: the tail-flip out
    /// of its path (FishAlbumKeepOut.dodge, the fish's own test). Called every step.
    func dodgeFallingAlbum() {
        guard s.mode != .flip, simTime > albumFlipUntil,
              let away = FishAlbumKeepOut.dodge(scene, pos: s.pos + SIMD3(0, 1.5 * k, 0), reach: 10 * k, L: 18 * k) else { return }
        albumFlipUntil = simTime + 3
        if case .haul = s.mode { endHaul(outOfView: false) }
        if s.mode == .haulGrip || s.mode == .haulApproach { endHaul(outOfView: false) }
        var a = away; a.y = 0
        if simd_length(a) < 1e-3 { a = -forward }
        s.flipDir = simd_normalize(a); s.flipBoost = 1.2
        s.flipsLeft = Int(rng.range(2, 4))
        s.flipT = -rng.range(0.02, 0.06)
        s.flipPeriod = rng.range(0.22, 0.27)
        s.hideUntil = simTime + Double(rng.range(10, 18))
        s.calmSince = simTime
        setMode(.flip)
        say("album falling: tail-flip out of its way")
    }
    var albumFlipUntil: Double = -1
    var lastMorsel: Double = -10

    // MARK: Brain

    func think(_ ctx: AquariumContext) {
        let now = simTime
        // fish close to the claws: face them; big fish get the full display
        var threat: (SIMD3<Float>, Float)?
        if let so = society, s.mode != .flip, s.mode != .den, now > threatCalmUntil {
            let head = toWorld(SIMD3(8, 0, 0))
            for b in so.angelfish + so.puffers + so.gouramis where b.position != s.pos {
                let d = simd_length(b.position - head) - b.radius
                if d < 20 * k && b.position.y < s.pos.y + 30 { if threat == nil || d < threat!.1 { threat = (b.position, d) } }
            }
            if threat == nil {
                for b in so.tetras {
                    let d = simd_length(b.position - head)
                    if d < 7 * k && b.position.y < s.pos.y + 10 { threat = (b.position, d + 100); break }
                }
            }
        }
        switch s.mode {
        case .flip: return
        case .flee:
            // run home to the den
            if s.modeT < 0.6 { s.vf = 0; return }
            denHere = false
            approachingDen = true
            defer { approachingDen = false }
            // (after a knock it runs flat out, and to real cover if the den is in view)
            walkToward(s.knockSpot ?? (den.cave ? den.mouth + den.facing * 1 : den.inside), speed: (s.knockRelease != nil ? 26 : 7.5) * k.squareRoot(), arrive: 3) {
                self.s.faceTarget = nil
                if self.s.knockSpot != nil || (self.s.knockRelease != nil && !self.den.cave) { self.denHere = true }   // (held where it stands: that is the hidden spot)
                self.setMode(.den)
            }
            if log && Int(s.modeT * 20) % 60 == 0 { say(String(format: "flee: at (%.1f %.1f %.1f) den mouth (%.1f %.1f %.1f)", s.pos.x, s.pos.y, s.pos.z, den.mouth.x, den.mouth.y, den.mouth.z)) }
            // cannot get home (blocked, or too far): press down where it is, claws up, and wait it out
            // (or wedged twice on the way: the slope up to layout E's ledge den can hold it; integration, round 3)
            if s.mode == .flee && (s.modeT > 22 || fleeWedges >= 2) { fleeWedges = 0; denHere = true; s.faceTarget = nil; setMode(.den); say("hides where it is") }
            return
        case .den:
            settleInDen()
            if now > s.hideUntil, now - s.calmSince > (s.knockRelease != nil ? 18 : 8) { s.knockSpot = nil; s.knockRelease = nil; denHere = false; setMode(.emerge); s.goal = emergeGoal() }
            // hiding in the open in front of the album on show (the new sleeve landed behind it): once things calm,
            // it creeps off to one side instead (integration, round 3: one album in view)
            else if denHere, s.modeT > 8, now - lastArtCheck > 1, ({ lastArtCheck = now; return true })(), inFrontOfArt(s.pos) {
                denHere = false; setMode(.forage); s.goal = forageGoal(); say("creeps out from in front of the album")
            }
            return
        case .emerge:
            // creep out: short legs, long stops, antennae forward
            let leg = Int(s.modeT / 2.2) % 2
            if leg == 1 && s.modeT < 14 { s.vf = 0; s.yawRate = 0 }
            else { walkToward(s.goal, speed: 2.2 * k.squareRoot(), arrive: 3) { self.setMode(.forage) } }
            if s.modeT > 18 { setMode(.forage) }
            return
        case .haulApproach, .haulGrip, .haul, .haulRelease:
            stepHaulBrain(ctx); return
        default: break
        }
        if s.mode == .threat && s.modeT > 9 {
            // it has made its point: habituates for a while (a puffer that stays to watch is ignored)
            threatCalmUntil = now + Double(rng.range(25, 45)); threat = nil
        }
        if let (p, d) = threat {
            if s.mode != .threat { setMode(.threat) }
            s.faceTarget = p
            let big = d < 100
            s.clawRaiseT = big ? 1 : 0.45; s.clawSpreadT = big ? 0.95 : 0.4; s.clawOpenT = big ? 0.75 : 0.35
            if big { s.lastBig = now }
            s.vf = big && d < 9 * k ? -1.5 : 0
            return
        }
        if s.mode == .threat {
            if s.modeT < 1.5 { return }   // holds the pose a moment after the fish passes
            s.faceTarget = nil
            s.clawRaiseT = 0; s.clawSpreadT = 0; s.clawOpenT = 0.1
            setMode(.pause)
        }
        // the haul: a retired sleeve lies loose, things have been calm long enough, and the dice say yes
        // (round 4: the old album leaves in the net, so the haul is inert: `haulsRetiredSleeve` is off)
        if AquariumCrayfish.haulsRetiredSleeve, let hl = scene?.sleeveHauling, let rs = hl.retiredSleeve, rs.buried < 0.6 {
            var decided = false
            if let d = s.haulDecided[rs.id] { decided = d } else {
                var r = AquariumRandom(seed: seed &+ UInt64(truncatingIfNeeded: rs.id) &* 0x9E37)
                decided = forceHaul || r.unit() < haulChance
                s.haulDecided[rs.id] = decided
                say("retired sleeve \(rs.id): \(decided ? "will haul it" : "leaves it")")
            }
            var wr = AquariumRandom(seed: seed &+ UInt64(truncatingIfNeeded: rs.id))
            let wait = Double(haulDelay.lowerBound + (haulDelay.upperBound - haulDelay.lowerBound) * wr.unit())
            if decided, now - s.calmSince > wait, s.mode == .forage || s.mode == .pause || s.mode == .pick {
                if beginHaulApproach(rs) { return }
            }
        }
        switch s.mode {
        case .forage:
            // round 4 (fishlife, feeding time): food on the sand within reach of its nose is the goal
            var foodGoal = false
            if let food = AquariumFood.current, let b = food.nearest(to: s.pos, within: 110 * k, where: { $0.state == .bottom }) {   // a crayfish smells food across the tank
                // round 4: walk up until the morsel lies under the mouth parts, not under the belly
                var back = s.pos - b.pos; back.y = 0
                s.goal = b.pos + (simd_length(back) > 1e-3 ? simd_normalize(back) : -forward) * 7.4 * k
                foodGoal = true
            }
            walkToward(s.goal, speed: (foodGoal ? 4.4 : 3.6) * k.squareRoot(), arrive: foodGoal ? 1.2 : 2.5) {
                if foodGoal || self.rng.unit() < 0.6 { self.startPick() } else { self.setMode(.pause); self.s.modeT = -self.rng.range(1, 4) }
            }
            if s.modeT > 25 { s.goal = forageGoal() ; s.modeT = 0 }
        case .pause:
            s.vf = 0; s.yawRate = sideOnYawRate()
            if s.modeT > 2 { s.goal = forageGoal(); setMode(.forage) }
        case .pick:
            s.vf = 0; s.yawRate = sideOnYawRate()
            // round 4 (fishlife): the claws take any food bit in front of it
            // round 4: the picking leg takes the morsel when it reaches the gravel and carries it to the mouth: it is
            // eaten as the leg arrives there (pickT 0.6), so the bit vanishes at the mouth, not on the ground
            if let food = AquariumFood.current, s.pickT >= 0 {
                let sg: Float = s.pickSide == 0 ? -1 : 1
                let reach = toWorld(SIMD3<Float>(7.4, 0, sg * 1.6))
                if let b = food.nearest(to: reach, within: 5 * k, where: { $0.state == .bottom }) {
                    if s.pickT >= 0.6 && simTime - lastMorsel > 1.2 {   // one morsel per lift to the mouth
                        _ = food.eat(b.id); lastMorsel = simTime; s.picksLeft = max(s.picksLeft, 1); say("ate a morsel")
                    }
                } else if let b = food.nearest(to: s.pos, within: 16 * k, where: { $0.state == .bottom }) {
                    // the morsel is beside or ahead: turn to it (and creep up) between picks, pick with that leg
                    var to = b.pos - s.pos; to.y = 0
                    s.yawRate = max(-0.9, min(0.9, angleDiff(atan2(-to.z, to.x), s.yaw) * 2))
                    if simd_length(to) > 8.5 * k { s.vf = 1.2 * k.squareRoot() }
                    if s.pickT < 0.05 { s.pickSide = simd_dot(b.pos - s.pos, right) > 0 ? 1 : 0 }
                    s.picksLeft = max(s.picksLeft, 1)
                }
            }
            if s.pickT < 0 {
                if s.picksLeft > 0 { s.picksLeft -= 1; s.pickT = 0; s.pickSide = 1 - s.pickSide }
                else { s.goal = forageGoal(); setMode(rng.unit() < 0.3 ? .pause : .forage) }
            }
        default: break
        }
    }

    /// critters2: stopped, it turns slowly (stepping round) to stand side-on or three-quarter to the glass rather
    /// than head-on (a spider) or tail-on: the heading's z part is kept within half a turn's sine of 0.5.
    func sideOnYawRate() -> Float {
        let sn = sin(s.yaw)
        guard abs(sn) > 0.5 else { return 0 }
        let c = max(-0.45, min(0.45, sn))
        let target = cos(s.yaw) >= 0 ? asin(c) : Float.pi - asin(c)
        return max(-0.45, min(0.45, angleDiff(target, s.yaw) * 1.2))
    }

    func startPick() {
        setMode(.pick)
        s.picksLeft = Int(rng.range(2, 6))
        s.pickT = 0; s.pickSide = rng.unit() < 0.5 ? 0 : 1
    }

    func forageGoal() -> SIMD3<Float> {
        // in front of the album on show: out past the art's nearest side edge first
        if let ex = FishSociety.artExit(s.pos + SIMD3(0, 2, 0), radius: 7 * k, obstacles: scene?.sleeveObstacles ?? [], margin: 0) {
            var d = ex.dir; d.y = 0
            if simd_length(d) < 1e-3 { d = SIMD3(s.pos.x >= 0 ? 1 : -1, 0, 0) }
            d = simd_normalize(d)
            for extra: Float in [10, 16, 24] {
                var g = s.pos + d * (ex.depth + extra)
                g.x = min(58, max(-58, g.x)); g.z = min(-9, max(-44, g.z)); g.y = sand(g.x, g.z)
                if room(g + SIMD3(0, 3, 0)) > 6 && !blockedByObstacles(g) && !inFrontOfArt(g) { return g }
            }
        }
        for _ in 0..<40 {
            var g = s.pos + SIMD3(rng.range(-28, 28), 0, rng.range(-14, 14))
            g.x = min(58, max(-58, g.x)); g.z = min(-9, max(-44, g.z))
            g.y = sand(g.x, g.z)
            let r = room(g + SIMD3(0, 3, 0))
            // one album in view (integration, round 3): no goal in front of the resting cover's art
            if r > 6 && !blockedByObstacles(g) && !inFrontOfArt(g) { return g }
        }
        for _ in 0..<10 {
            var g = s.pos + SIMD3(rng.range(-28, 28), 0, rng.range(-14, 14))
            g.x = min(58, max(-58, g.x)); g.z = min(-9, max(-44, g.z)); g.y = sand(g.x, g.z)
            if room(g + SIMD3(0, 3, 0)) > 6 && !blockedByObstacles(g) { return g }
        }
        // a cramped corner (between stones, nothing open within reach): anywhere open in the tank, so it does not
        // pick and pause on one spot for minutes (integration, round 3)
        for _ in 0..<30 {
            var g = SIMD3<Float>(rng.range(-56, 56), 0, rng.range(-42, -10)); g.y = sand(g.x, g.z)
            if room(g + SIMD3(0, 3, 0)) > 5 && !blockedByObstacles(g) && !inFrontOfArt(g) { if log { say("forage: far goal") }; return g }
        }
        return s.pos
    }

    func emergeGoal() -> SIMD3<Float> {
        // critters2: out of the mouth and off to one side along the glass, so it walks side-on, not at the camera
        var side = SIMD3<Float>(-den.facing.z, 0, den.facing.x)
        if simd_length(side) < 1e-3 { side = SIMD3(1, 0, 0) }
        side = simd_normalize(side) * (rng.unit() < 0.5 ? 1 : -1)
        if abs(den.mouth.x + side.x * 20) > 52 { side = -side }
        var g = den.mouth + den.facing * rng.range(10, 14) + side * rng.range(8, 14)
        g.z = min(-9, max(-44, g.z)); g.x = min(58, max(-58, g.x))
        g.y = sand(g.x, g.z)
        return g
    }

    func inFrontOfArt(_ p: SIMD3<Float>) -> Bool {
        FishSociety.artExit(p + SIMD3(0, 2, 0), radius: 7 * k, obstacles: scene?.sleeveObstacles ?? [], margin: 0) != nil
    }

    func blockedByObstacles(_ p: SIMD3<Float>) -> Bool {
        for o in scene?.sleeveObstacles ?? [] where o.half.x > 10 && o.distance(to: p + SIMD3(0, 2, 0)) < 4 { return true }
        return false
    }

    /// critters2: the turn it settles at in the den (set on each entry).
    var denTwist: Float = 0.5

    func settleInDen() {
        if denHere {
            s.vf = 0; s.yawRate = 0
            s.clawRaiseT = 0.25; s.clawSpreadT = 0.3; s.clawOpenT = 0.2
            return
        }
        if den.cave {
            // back into the cave: turn to face out, then walk backwards in until the head is in the mouth
            let target = den.inside
            var toIn = target - s.pos; toIn.y = 0
            let faceOut = den.facing
            // critters2: it settles a little turned (three-quarter to the glass), not square to it: head-on it read as a spider
            let ang = angleDiff(atan2(-faceOut.z, faceOut.x) + denTwist, s.yaw)
            if abs(ang) > 0.2 { s.yawRate = max(-1.2, min(1.2, ang * 2)); s.vf = 0; return }
            s.yawRate = ang * 2
            let d = simd_dot(toIn, -faceOut)
            // round 4: it stops a few cm short of the back (head and claws in the mouth, legs clear of the walls)
            // overnight motion pass: and as soon as the tail fan or the back of the shell meets the rock, wherever the
            // cave's "inside" point is: backing on into the rock pushed it up the wall and out again, over and over
            // (Justin: "the lobster still seems to be going behind, like glitching out")
            let tailRoom = solidObjects(toWorld(SIMD3(-13, 0.4, 0)), sleeves: false)
            let roofRoom = min(solidObjects(toWorld(SIMD3(-4, 2.2, 0)), sleeves: false), solidObjects(toWorld(SIMD3(1, 2.4, 0)), sleeves: false))
            let fits = tailRoom > 1.2 * k && roofRoom > 0.8 * k
            s.vf = fits && d > (s.knockRelease != nil ? 2.5 : 3.5) * k ? -(s.knockRelease != nil ? 14 : 2.4) * k.squareRoot() : 0
        } else {
            var toIn = den.inside - s.pos; toIn.y = 0
            // (held after a knock: it settles within 3 cm of the back and stays put, not nosing about the rock)
            if simd_length(toIn) > (s.knockRelease != nil ? 3 : 2) { steerTo(den.inside, speed: s.knockRelease != nil ? 6 : 3); return }
            let ang = angleDiff(atan2(-den.facing.z, den.facing.x), s.yaw)
            s.yawRate = max(-1, min(1, ang * 2)); s.vf = 0
        }
    }

    // MARK: Steering

    func angleDiff(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }

    func walkToward(_ g: SIMD3<Float>, speed: Float, arrive: Float, done: () -> Void) {
        var to = g - s.pos; to.y = 0
        if simd_length(to) < arrive { s.vf = 0; s.yawRate = 0; done(); return }
        steerTo(g, speed: speed)
    }

    /// Head for a point, slowing to turn, sliding round stone, wood, sleeves and firm stems.
    func steerTo(_ g: SIMD3<Float>, speed: Float) {
        var want = g - s.pos; want.y = 0
        let dist = simd_length(want)
        if dist < 1e-3 { s.vf = 0; return }
        want /= dist
        // obstacles at body height ahead (fading out near a goal that is itself against the rock: the den)
        let gy = s.pos.y
        let nearGoal: Float = approachingDen ? min(1, dist / 12) : 1
        for (ahead, w) in [(Float(7), Float(1)), (11, 0.6), (4, 1)] {
            let p = s.pos + forward * ahead * k + SIMD3(0, 0.6 * k, 0)
            let probe = SIMD3(p.x, max(gy, ground(p.x, p.z) + 1.4 * k), p.z)
            let d = room(probe)
            if d < 3.5 * k, let hs = hardscape as? AquariumScape {
                var n = hs.normal(at: probe); n.y = 0
                if simd_length(n) > 1e-3 {
                    n = simd_normalize(n)
                    want = want - n * min(0, simd_dot(want, n)) * nearGoal + n * (1 - d / (3.5 * k)) * w * 1.4 * nearGoal
                }
            }
            for o in scene?.sleeveObstacles ?? [] where o.half.x > 10 && !overSleeves {
                let dd = o.distance(to: probe)
                if dd < 4 {
                    let e: Float = 0.5
                    var n = SIMD3(o.distance(to: probe + SIMD3(e, 0, 0)) - o.distance(to: probe - SIMD3(e, 0, 0)), 0,
                                  o.distance(to: probe + SIMD3(0, 0, e)) - o.distance(to: probe - SIMD3(0, 0, e)))
                    if simd_length(n) > 1e-4 { n = simd_normalize(n); want += n * (1 - dd / 4) * 1.5 }
                }
            }
        }
        if let stems = scene?.stemObstacles {
            for st in stems where st.softness < 0.5 {
                let off = SIMD2(s.pos.x - st.base.x, s.pos.z - st.base.z)
                let d = simd_length(off) - st.radius
                if d < 6 * k && d > 1e-3 { want += SIMD3(off.x, 0, off.y) / (d + st.radius) * (1 - d / (6 * k)) * 0.8 }
            }
        }
        // critters2 round 2: bend the wish along an album ahead before the probes have to push (the fish's own helper)
        want = FishAlbumKeepOut.steer(scene, pos: s.pos + SIMD3(0, 1.5 * k, 0), dir: want, reach: 9 * k, look: 10 * k)
        // critters2: corydoras ahead: step round them
        if let cs = corys {
            let head = s.pos + forward * 6 * k
            for c in cs.fish {
                var off = head - c.pos; off.y = 0
                let d = simd_length(off)
                if d < 9 * k && d > 1e-3 && abs(c.pos.y - s.pos.y) < 6 { want += off / d * (1 - d / (9 * k)) * 0.9 }
            }
        }
        // glass
        let mx = tank.width / 2 - 12 * k
        if s.pos.x > mx { want.x -= (s.pos.x - mx) * 0.3 }
        if s.pos.x < -mx { want.x += (-mx - s.pos.x) * 0.3 }
        if s.pos.z > -7 * k { want.z -= 0.6 }
        if s.pos.z < -tank.depth + 10 * k { want.z += 0.6 }
        if simd_length(want) < 1e-4 { want = forward }
        let wy = atan2(-want.z, want.x)
        let ang = angleDiff(wy, s.yaw)
        // an animal steps round in an arc (it keeps walking a little while it turns) and sidles a step toward the
        // side it turns to, rather than pivoting on the spot like a tank
        s.yawRate = max(-0.7, min(0.7, ang * 1.4))
        s.vf = speed * max(0.3, cos(min(abs(ang), 1.5))) * min(1, dist / 6 + 0.3)
        s.vs = speed * 0.35 * max(-1, min(1, ang)) * min(1, dist / 6)
    }

    // MARK: Walking

    /// Overnight motion pass: in (or backing into) the cave den.
    var inCave: Bool { s.mode == .den && den.cave && simd_length(SIMD2(s.pos.x - den.mouth.x, s.pos.z - den.mouth.z)) < 16 * k }

    func stepWalk(_ ctx: AquariumContext) {
        // turn toward a face target
        if let ft = s.faceTarget, s.mode == .threat || s.mode == .flee || s.mode == .haulRelease {
            var to = ft - s.pos; to.y = 0
            if simd_length(to) > 0.5 { s.yawRate = max(-1.6, min(1.6, angleDiff(atan2(-to.z, to.x), s.yaw) * 2.5)) }
        }
        // speed with a little hesitation: a walking crayfish surges with its power strokes
        let surge: Float = 0.8 + 0.2 * sin(s.gait * 4 * .pi)
        let vfE = s.vf * surge
        let curV = simd_dot(SIMD3(s.vel.x, 0, s.vel.z), forward)
        let accel: Float = 10 * k
        let v = curV + max(-accel * h, min(accel * h, vfE - curV))
        s.sideV += max(-accel * h, min(accel * h, s.vs - s.sideV))
        s.vs *= 0.96
        // positive yaw turns left (toward -right): sidle that way
        s.vel = forward * v - right * s.sideV
        s.yaw += s.yawRate * h
        var np = s.pos + s.vel * h
        // never into stone or wood: slide out along the surface
        do {
            let gNow = s.pos.y - 1.9 * k
            // body, head, tail and the reach of the claws (round 4: the albums and the glass are solid too)
            let probes: [(SIMD3<Float>, Float)] = [(SIMD3(5.5, 0.4, 0), 1.7), (SIMD3(0, 0.4, 0), 1.7), (SIMD3(-6.5, 0.2, 0), 1.5),
                                                   (SIMD3(9.5, 0.6, 2.6), 0.9), (SIMD3(9.5, 0.6, -2.6), 0.9), (SIMD3(-10, 0.2, 0), 1.0),
                                                   (SIMD3(12.5, 0.4, 2.9), 0.7), (SIMD3(12.5, 0.4, -2.9), 0.7),   // (critters2: the claw tips)
                                                   (SIMD3(2, 0.4, 3.8), 1.0), (SIMD3(2, 0.4, -3.8), 1.0), (SIMD3(-2.5, 0.4, 3.6), 1.0), (SIMD3(-2.5, 0.4, -3.6), 1.0)]
            for (b, rr) in probes {
                var p = flatWorld(b, pos: np, yaw: s.yaw)
                // round 4: a low stone or a slope it can step up (the foothold under the probe within 3 cm of the
                // one it stands on) is climbed, not pushed against: probe at body height over that foothold
                let g = ground(p.x, p.z, from: gNow + 3 * k)
                if g > gNow + 0.2 && g < gNow + 3 * k { p.y = max(p.y, g + 1.9 * k + b.y) }
                let d = solid3D(p, sleeves: !hauling)
                let r: Float = (s.mode == .den && den.cave ? 0.7 : rr) * k
                if d < r {
                    var n = solidGrad(p, sleeves: !hauling); n.y = 0
                    if simd_length(n) > 1e-3 { np += simd_normalize(n) * (r - d) * 0.6 }
                }
            }
        }
        np.x = min(tank.width / 2 - 9 * k, max(-tank.width / 2 + 9 * k, np.x))
        np.z = min(-6.5 * k, max(-tank.depth + 9 * k, np.z))
        s.pos.x = np.x; s.pos.z = np.z
        // legs
        let speed = abs(v) + abs(s.sideV) + abs(s.yawRate) * 4.5 * k
        let stride: Float = 2.7 * k
        var rate = speed / stride * (1 - duty) * 2.2
        var maxErr: Float = 0
        var anySwing = false
        for i in 0..<8 {
            let restW = flatWorld(rest[i], pos: s.pos, yaw: s.yaw)
            maxErr = max(maxErr, simd_length(SIMD2(restW.x - s.legs[i].foot.x, restW.z - s.legs[i].foot.z)))
            anySwing = anySwing || s.legs[i].swing
        }
        if rate < 0.05 && (anySwing || maxErr > 1.6 * k) { rate = max(rate, 0.55) }
        if s.mode == .pick || s.tuck > 0.05 { rate = max(rate, anySwing ? 0.6 : 0) }
        s.gait += rate * h
        let swingTime = (1 - duty) / max(rate, 0.3)
        for i in 0..<8 {
            var L = s.legs[i]
            let ph = (s.gait + phaseOffset[i]).truncatingRemainder(dividingBy: 1)
            let inSwing = ph >= duty && rate > 0.01
            if inSwing && !L.swing { L.swing = true; L.lift = L.foot }
            if L.swing {
                let u = rate > 0.01 ? min(1, max(0, (ph - duty) / (1 - duty))) : 1
                // where the rest position will be at touchdown, plus a little lead
                let tLeft = swingTime * (1 - u) + 0.35 * duty / max(rate, 0.3) * 0.5
                let py = s.yaw + s.yawRate * tLeft
                let pp = s.pos + s.vel * tLeft
                var tg = flatWorld(rest[i], pos: pp, yaw: py)
                tg.z = min(tg.z, -0.8)   // never through the front glass
                tg.y = ground(tg.x, tg.z, from: s.pos.y)
                if inCave { tg.y = min(tg.y, sand(tg.x, tg.z) + 0.8 * k) }   // (in the cave: on its floor, not up its walls)
                // not against the side of a stone or an album: step beside it
                var probeF = tg + SIMD3(0, 0.35, 0)
                if solid3D(probeF, sleeves: !hauling) < 0.3 {
                    pushOut(&probeF, margin: 0.35, sleeves: !hauling)
                    tg.x = probeF.x; tg.z = probeF.z; tg.y = ground(tg.x, tg.z, from: s.pos.y)
                }
                L.target = tg
                let e = u * u * (3 - 2 * u)
                var f = L.lift + (tg - L.lift) * e
                f.y += sin(u * .pi) * (0.9 + 0.3 * Float(i % 4 == 0 ? 1 : 0)) * k
                L.foot = f
                if !inSwing || u >= 1 { L.swing = false; L.foot = tg }
            }
            s.legs[i] = L
        }
        // body: height and attitude from the planted feet
        var fy: [Float] = [0, 0], fz: [Float] = [0, 0]
        var ly: Float = 0, ry: Float = 0
        for i in 0..<8 {
            let f = s.legs[i].foot.y
            if i % 4 < 2 { fy[0] += f / 4 } else { fy[1] += f / 4 }
            if i < 4 { ly += f / 4 } else { ry += f / 4 }
            _ = fz
        }
        let meanY = (fy[0] + fy[1]) / 2
        let centreG = inCave ? sand(s.pos.x, s.pos.z) : ground(s.pos.x, s.pos.z, from: s.pos.y)
        var targetY = max(meanY + rig.rideHeight * k, centreG + (rig.rideHeight - 0.4) * k) + 0.3   // round 4: feet stand 3 mm up on the stone tips
        // the steps lift the body a hair at each power stroke; picking dips the front
        targetY += 0.06 * k * sin(s.gait * 4 * .pi)
        if s.mode == .den && den.cave { targetY = min(targetY, centreG + 1.55 * k) }
        // (overnight motion pass: the body rises onto a bank as fast as its legs push it, and only settles slowly; the old
        // even 8/s lag let the carapace sink into rising ground for a moment and then be pushed out: the jitter)
        s.pos.y += (targetY - s.pos.y) * min(1, h * (targetY > s.pos.y ? 18 : 7))
        if s.mode != .haul { haulEffort = 0 }
        // heaving on the sleeve: the body leans back and the tail braces with each tug
        // (critters2: never steeper than about 25 degrees: stepping off the top of the arch with its front feet on
        // the gravel below it stood on its head down the rock face)
        let pitchT = max(-0.45, min(0.45, atan2(fy[0] - fy[1], 2.6 * k) * 0.8)) - (s.mode == .pick ? 0.08 : 0) + s.clawRaise * 0.06 + haulEffort * 0.1
        let rollT = atan2(ly - ry, 8 * k) * 0.8
        s.pitch += (pitchT - s.pitch) * min(1, h * 6)
        s.roll += (rollT - s.roll) * min(1, h * 6)
        s.airborne = false
        s.tuck += (0 - s.tuck) * min(1, h * 3)
        s.fan += (0 - s.fan) * min(1, h * 4)
        // abdomen: resting curve, a slow breath, flexes a little with the walk
        let base: [Float] = rig.hybrid ? [-0.01, -0.01, -0.01, -0.01, 0, 0, 0] : [0.02, 0.025, 0.03, 0.03, 0.035, 0.04, -0.06]
        for j in 0..<7 {
            let br = 0.015 * sin(s.breath * 1.3 + Float(j) * 0.5)
            s.flex[j] += (base[j] + br + haulEffort * 0.07 - s.flex[j]) * min(1, h * 5)
        }
    }

    // MARK: The tail flip

    func stepFlip(_ ctx: AquariumContext) {
        s.flipT += h
        s.tuck += (1 - s.tuck) * min(1, h * 14)
        s.clawRaiseT = 0.15; s.clawSpreadT = 0; s.clawOpenT = 0; s.clawLowT = 0
        let P = s.flipPeriod
        let backDir = s.flipDir                     // the way it shoots (tail first)
        if s.flipT >= 0 {
            let cyc = s.flipT.truncatingRemainder(dividingBy: P)
            let n = Int(s.flipT / P)
            let u = cyc / P
            // power stroke: the abdomen snaps under (35% of the cycle), then re-extends
            let curl: Float = u < 0.33 ? sin(u / 0.33 * .pi / 2) : 0.5 + 0.5 * cos((u - 0.33) / 0.67 * .pi)
            let amp: Float = n < s.flipsLeft ? 1 : 0
            for j in 0..<7 { s.flex[j] = 0.05 + amp * curl * [0.42, 0.5, 0.5, 0.48, 0.42, 0.36, 0.3][j] }
            s.fan = amp * (u < 0.4 ? 1 : 1 - (u - 0.4) / 0.6)
            if amp > 0 && u < 0.33 {
                // thrust: tail first, a little up
                let fade = 1 - Float(n) * 0.12
                // (critters2: less lift, 45 was 95: the flips threw it up onto the top of the cave's slab)
                // (critters2 round 3: no lift at all near the cave: it shot up under the slab and lay against the roof)
                let nearCave = den.cave && simd_length(SIMD2(s.pos.x - den.mouth.x, s.pos.z - den.mouth.z)) < 22 * k
                s.vel += (backDir * 520 * s.flipBoost + SIMD3(0, nearCave ? 0 : 45, 0)) * k.squareRoot() * fade * h
                // face away from where it is going (it swims backwards)
                let want = atan2(backDir.z, -backDir.x)
                s.yaw += angleDiff(want, s.yaw) * min(1, h * 10)
                if !s.airborne || u < 0.05 { kickSilt() }
            }
            // (or wedged against stone or wood in the air for 1.2 s after its last flip: it lands where it is, so a knock still gets it home)
            if n >= s.flipsLeft && ((s.pos.y <= ground(s.pos.x, s.pos.z) + 1.9 * k + 0.05 && simd_length(s.vel) < 6) || s.flipT > Float(s.flipsLeft) * P + 1.2) {
                // landed: on its feet, run home
                s.vel = .zero; s.airborne = false
                for i in 0..<8 { var f = flatWorld(rest[i], pos: s.pos, yaw: s.yaw); f.y = ground(f.x, f.z); s.legs[i].foot = f; s.legs[i].swing = false }
                s.vf = 0
                // after a knock the flip carried it tail first at the cave and it faces out: straight in, no walk round
                if s.knockRelease != nil, den.cave, s.knockSpot == nil, simd_length(SIMD2(s.pos.x - den.inside.x, s.pos.z - den.inside.z)) < 30 {
                    denHere = false; setMode(.den); return
                }
                if s.knockRelease != nil, !den.cave, s.knockSpot == nil, simd_length(SIMD2(s.pos.x - den.inside.x, s.pos.z - den.inside.z)) < 12 {
                    denHere = true; setMode(.den); return
                }
                setMode(.flee); s.modeT = 0.3
                return
            }
        }
        // water: heavy drag, negative buoyancy
        s.vel *= exp(-h / 0.16)
        s.vel.y -= 38 * h
        s.airborne = true
        var np = s.pos + s.vel * h
        let g = ground(np.x, np.z, from: s.pos.y)
        if np.y < g + 1.6 * k { np.y = g + 1.6 * k; if s.vel.y < 0 { s.vel.y = 0 }; s.vel.x *= 0.9; s.vel.z *= 0.9 }
        // (critters2 round 3: in or at the cave it stays low, under the roof, on the floor)
        if den.cave && simd_length(SIMD2(np.x - den.mouth.x, np.z - den.mouth.z)) < 18 * k {
            let floor = sand(np.x, np.z)
            if np.y > floor + 2.2 * k { np.y = floor + 2.2 * k; if s.vel.y > 0 { s.vel.y = 0 } }
        }
        if let hs = hardscape as? AquariumScape {
            for b in [SIMD3<Float>(0, 0, 0), SIMD3(-8, 0, 0), SIMD3(6, 0, 0)] {
                let p = np + orientation.act(b * k)
                let d = hs.distance(to: p)
                if d < 2.2 * k { let n = hs.normal(at: p); np += n * (2.2 * k - d); let vn = simd_dot(s.vel, n); if vn < 0 { s.vel -= n * vn * 1.3 } }
            }
        }
        np.x = min(tank.width / 2 - 9 * k, max(-tank.width / 2 + 9 * k, np.x))
        np.z = min(-5 * k, max(-tank.depth + 9 * k, np.z))
        s.pos = np
        // nose rises as the tail drives it backwards
        s.pitch += ((s.flex[2] - 0.05) * 0.5 - s.pitch) * min(1, h * 10)
        s.roll += (0 - s.roll) * min(1, h * 6)
        // feet ride with the body (tucked)
        for i in 0..<8 { s.legs[i].foot = toWorld(tuckPose(i)); s.legs[i].swing = false }
    }

    func tuckPose(_ i: Int) -> SIMD3<Float> {
        let si = i / 4, p = i % 4
        let sg: Float = si == 0 ? -1 : 1
        let hip = rig.legs[si][p].hip
        return SIMD3(hip.x + 2.4 - Float(p) * 0.2, -1.9, sg * (abs(hip.z) + 1.4))
    }

    // MARK: Silt (a few grains kicked up by the flips)

    public var siltHook: ((SIMD3<Float>, SIMD3<Float>, Float) -> Void)?
    var siltNode: CrayfishSilt?
    func kickSilt() {
        guard s.pos.y < ground(s.pos.x, s.pos.z) + 6 else { if log { say("silt: too high") }; return }
        // (critters2 round 3: none inside the cave: the puff filled the dark cave and glowed pale blue)
        if den.cave && simd_length(SIMD2(s.pos.x - den.inside.x, s.pos.z - den.inside.z)) < 12 * k { return }
        if log { say("silt puff, \(siltNode?.count ?? -1) grains") }
        let tail = toWorld(SIMD3(-8.5, -1.2, 0))
        siltNode?.puff(at: SIMD3(tail.x, sand(tail.x, tail.z) + 0.3, tail.z), push: -s.flipDir * 30 + SIMD3(0, 8, 0), strength: 1, time: simTime, count: 45)
    }

    // MARK: Appendages

    func stepAppendages(_ ctx: AquariumContext) {
        let t = Float(simTime)
        let rate = min(1, h * 5)
        s.clawRaise += (s.clawRaiseT - s.clawRaise) * min(1, h * (s.clawRaiseT > s.clawRaise ? 7 : 2.5))
        s.clawSpread += (s.clawSpreadT - s.clawSpread) * rate
        s.clawOpen += (s.clawOpenT - s.clawOpen) * min(1, h * 9)
        s.clawLow += (s.clawLowT - s.clawLow) * rate
        if s.mode == .forage || s.mode == .pause || s.mode == .pick || s.mode == .emerge {
            // the claws are never still: small independent drifts, a nip now and then
            // (overnight motion pass: smooth noise, not sines: the old nip came every 2.2 s like a clock)
            func nz(_ r: Float, _ k: Float) -> Float { AQNoise.value(t * r, k, seed: 211) * 2 - 1 }
            s.clawOpenT = 0.1 + 0.08 * max(0, nz(0.45, 1.3)) + (nz(1.7, 9.1) > 0.82 ? 0.3 : 0)
            s.clawLowT = s.mode == .pick ? 0.5 : 0.15 + 0.1 * nz(0.2, 4.4)
            s.clawRaiseT = 0
            s.clawSpreadT = 0.05 + 0.05 * nz(0.15, 7.7)
        }
        // picking with the first walking legs
        if s.mode == .pick && s.pickT >= 0 {
            let before = s.pickT
            s.pickT += h / 1.6
            // round 4: the leg's tip turns the gravel over: a tiny puff of mulm where it digs
            if before < 0.3 && s.pickT >= 0.3 {
                let sg: Float = s.pickSide == 0 ? -1 : 1
                let p = toWorld(SIMD3<Float>(7.4, 0, sg * 1.6))
                siltNode?.puff(at: SIMD3(p.x, sand(p.x, p.z) + 0.1, p.z), push: SIMD3(0, 2.5, 0) + forward * 1.5, strength: 0.15, time: simTime, count: 5)
            }
            if s.pickT >= 1 {
                s.pickT = -1
                let i = s.pickSide * 4
                var f = flatWorld(rest[i], pos: s.pos, yaw: s.yaw); f.y = ground(f.x, f.z)
                s.legs[i].foot = f; s.legs[i].swing = false
            }
        }
        // antennules: flick down fast, recover slowly
        for a in 0..<2 {
            s.antennuleNext[a] -= h
            if s.antennuleNext[a] <= 0 { s.antennuleFlick[a] = 1; s.antennuleNext[a] = rng.range(0.25, 1.4) * (s.mode == .den || s.mode == .emerge ? 0.6 : 1) }
            s.antennuleFlick[a] = max(0, s.antennuleFlick[a] - h * 5)
        }
        stepAntennae(ctx)
    }

    /// Where the antenna bases point (body space): a slow sweep, wider when calm, toward what it attends to.
    func antennaAim(_ si: Int) -> SIMD3<Float> {
        let t = Float(simTime)
        let sg: Float = si == 0 ? -1 : 1
        var yaw = 0.32 + 0.3 * sin(t * 0.37 + Float(si) * 2.1) + 0.12 * sin(t * 1.13 + Float(si))
        var elev: Float = 0.16 + 0.08 * sin(t * 0.29 + Float(si) * 1.3)
        switch s.mode {
        case .flip: yaw = 0.2; elev = 0.1
        case .threat: yaw = 0.55 + 0.1 * sin(t * 2 + Float(si)); elev = 0.35
        case .den: yaw = 0.15 + 0.2 * sin(t * 0.5 + Float(si)); elev = 0.05
        case .emerge: yaw = 0.18 + 0.15 * sin(t * 1.4 + Float(si)); elev = 0.2
        case .pick: yaw = 0.5 + 0.25 * sin(t * 0.8 + Float(si)); elev = 0.1
        default: break
        }
        if s.mode == .forage || s.mode == .pause {
            // one antenna reaches back along the flank now and then
            if AQNoise.value(t * 0.09, Float(si) * 5.3 + 2, seed: 223) > 0.86 { yaw = 1.6 }
        }
        return simd_normalize(SIMD3(cos(yaw) * cos(elev), sin(elev), sg * sin(yaw) * cos(elev)))
    }

    /// The antennae as follow-the-leader chains: each segment keeps its own heading through the water (drag),
    /// pulled toward the segment before it (stiff near the base, whippy at the tip) with a gentle outward-back curl;
    /// unit lengths always, so they bend smoothly and never kink. They trail when the animal moves and stream
    /// forward in a tail flip; the flow pushes the tips; the sand lifts them.
    func stepAntennae(_ ctx: AquariumContext) {
        let q = orientation
        for si in 0..<2 {
            var pts = s.antennae[si]
            let prev = s.antennaePrev[si]      // last step's points (for headings)
            let restP = rig.antennaRest[si]
            let n = pts.count
            let aim = q.act(antennaAim(si))
            let sg: Float = si == 0 ? -1 : 1
            let curl = q.act(simd_normalize(SIMD3<Float>(-0.3, -0.05, sg)))
            let flow = ctx.flow.flow(at: pts[n - 1], time: simTime)
            pts[0] = toWorld(restP[0], q: q)
            var dPrev = aim
            for j in 1..<n {
                let len = simd_length(restP[j] - restP[j - 1]) * k
                let oldDir = simd_normalize(prev[j] - prev[j - 1] + SIMD3(0, 1e-6, 0))
                let f = Float(j) / Float(n)
                let stiff: Float = j <= 3 ? 1 : 0.12 + 0.3 * (1 - f)
                let parent = j <= 3 ? dPrev : simd_normalize(dPrev + curl * 0.075)
                var d = oldDir * (1 - stiff) + parent * stiff
                d += flow * (0.002 * f) + SIMD3(0, -0.012 * f, 0)
                d = simd_normalize(d)
                var p = pts[j - 1] + d * len
                let gy = sand(p.x, p.z) + 0.15
                if p.y < gy || solid3D(p) < 0.12 {
                    // resting on the sand or against a stone, the album or the glass: slide along it
                    if p.y < gy { p.y = gy }
                    pushOut(&p, margin: 0.15)
                    d = simd_normalize(p - pts[j - 1])
                    p = pts[j - 1] + d * len
                }
                // critters2: a cory in the way: the whip slides over it (it used to pass through them)
                if let cs = corys {
                    let rr = cs.L * 0.32
                    for c in cs.fish {
                        let off = p - c.pos
                        let dd = simd_length(off)
                        if dd < rr && dd > 1e-4 { p = pts[j - 1] + simd_normalize(p + off / dd * (rr - dd) - pts[j - 1]) * len }
                    }
                }
                // the glass is flat and hard: the whip bends along it, never through it
                p.z = min(p.z, -0.15); p.z = max(p.z, -tank.depth + 0.15)
                p.x = max(-tank.width / 2 + 0.15, min(tank.width / 2 - 0.15, p.x))
                p.y = max(p.y, sand(p.x, p.z) + 0.1)
                pts[j] = p
                dPrev = d
            }
            s.antennaePrev[si] = s.antennae[si]
            s.antennae[si] = pts
        }
    }

    // MARK: - Pose (bones)

    func apply() {
        let q = orientation
        node.simdPosition = s.pos
        node.simdOrientation = q
        bodyHeight = s.pos.y
        let up = SIMD3<Float>(0, 1, 0)
        var T = [simd_float4x4](repeating: matrix_identity_float4x4, count: bones.count)
        func set(_ b: Int, _ pivot: SIMD3<Float>, _ dir: SIMD3<Float>, _ n: SIMD3<Float>) {
            T[b] = creatureBoneTransform(pivot: pivot, bind: rig.bind[b], now: creatureFrame(dir, n))
        }
        func mat(_ r: simd_float3x3, _ p: SIMD3<Float>) -> simd_float4x4 {
            simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(p, 1)))
        }
        func rz(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 0, 1))) }
        func ry(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 1, 0))) }
        let t = Float(simTime)
        var lp: [SIMD3<Float>] = []
        lp.reserveCapacity(48)
        // body
        T[rig.body] = matrix_identity_float4x4
        // abdomen chain
        var R = matrix_identity_float3x3
        var piv = rig.abdomenPivots[0]
        for j in 0..<rig.abdomen.count {
            if j > 0 { piv = piv + R * (rig.abdomenPivots[j] - rig.abdomenPivots[j - 1]) }
            R = R * rz(s.flex[j])
            T[rig.abdomen[j]] = mat(R, piv)
        }
        let Rt = R, telP = piv
        // the tail fan never digs into the gravel: the body rides up instead (a flip sweeps it low)
        do {
            let tw = toWorld(telP + R * SIMD3(-1.2, -0.4, 0), q: q)
            let deficit = sand(tw.x, tw.z) + 0.15 - tw.y
            if deficit > 0 { s.pos.y += deficit; node.simdPosition = s.pos }
        }
        lp.append(toWorld(telP, q: q))
        for (si, b) in rig.uropods.enumerated() {
            let sg: Float = si == 0 ? -1 : 1
            let p = telP + Rt * (rig.uropodPivots[si] - rig.abdomenPivots.last!)
            T[b] = mat(Rt * ry(sg * (0.05 + 0.4 * s.fan)), p)
        }
        // legs: IK in body space
        for si in 0..<2 {
            let sg: Float = si == 0 ? -1 : 1
            let out = SIMD3<Float>(0, 0, sg)
            for i in 0..<4 {
                let leg = rig.legs[si][i]
                let li = si * 4 + i
                var footW = s.legs[li].foot
                // a foot stands on the tips of the top stones (the dactyl's mesh runs a little past its bone, and the
                // gravel's crowns are the bed height): kept 3 mm up, a swinging foot passes over, never through
                footW.y = max(footW.y, sand(footW.x, footW.z) + 0.3)
                footW.z = min(footW.z, -0.3); footW.z = max(footW.z, -tank.depth + 0.3)
                footW.x = max(-tank.width / 2 + 0.3, min(tank.width / 2 - 0.3, footW.x))
                if solid3D(footW, sleeves: !hauling) < 0.08 { pushOut(&footW, margin: 0.12, sleeves: !hauling) }   // planted under an overhang
                var foot = toBody(footW, q: q)
                if s.mode == .pick && s.pickT >= 0 && s.pickSide == si && i == 0 { foot = pickPose(si) }
                let tuck = s.tuck
                if tuck > 0.01 && s.mode != .flip { foot = foot + (tuckPose(li) - foot) * tuck }
                // round 4: a picking or tucked foot obeys the same solids as a planted one
                do {
                    var fw2 = toWorld(foot, q: q)
                    let gy = sand(fw2.x, fw2.z) + 0.3
                    if fw2.y < gy { fw2.y = gy }
                    if solid3D(fw2) < 0.1 { pushOut(&fw2, margin: 0.18) }
                    foot = toBody(fw2, q: q)
                }
                let hip = leg.hip
                let L1 = leg.lens.x, L2 = leg.lens.y, L3 = leg.lens.z
                let ankle = foot + up * (L3 * 0.82) - out * (L3 * 0.45) + SIMD3(0, 0, 0)
                var d = ankle - hip
                var D = simd_length(d)
                let maxD = (L1 + L2) * 0.995
                if D > maxD { d *= maxD / D; D = maxD }
                D = max(D, abs(L1 - L2) + 0.05)
                let dn = d / max(D, 1e-4)
                let a = (L1 * L1 - L2 * L2 + D * D) / (2 * D)
                let hk = sqrt(max(0, L1 * L1 - a * a))
                var pole = up * 0.6 + out * 0.8   // critters2: knees out to the side, a little up (was straight up: spider arches)
                pole -= dn * simd_dot(pole, dn)
                pole = simd_length(pole) > 1e-4 ? simd_normalize(pole) : up
                var knee = hip + dn * a + pole * hk
                // round 4: a knee that would poke into stone, an album or the glass (under a leaning board, beside
                // a rock) folds out sideways and low instead, as a crayfish crouches
                // (critters2 round 2: or the shin, knee to foot, crosses one: the album board's edge showed legs through it)
                if solid3D(toWorld(knee, q: q)) < 0.25 || solid3D(toWorld((knee + foot) * 0.5, q: q)) < 0.15 {
                    var pole2 = out * 1.0 - up * 0.15
                    pole2 -= dn * simd_dot(pole2, dn)
                    if simd_length(pole2) > 1e-4 {
                        pole = simd_normalize(pole2)
                        knee = hip + dn * a + pole * hk
                    }
                    var kw = toWorld(knee, q: q)
                    if solid3D(kw) < 0.2 { pushOut(&kw, margin: 0.25); knee = toBody(kw, q: q) }
                }
                let ank = hip + dn * D
                set(leg.upper, hip, knee - hip, pole)
                set(leg.lower, knee, ank - knee, pole)
                set(leg.dactyl, ank, foot - ank, pole)
                lp.append(toWorld(foot, q: q)); lp.append(toWorld(knee, q: q))
            }
        }
        // chelipeds (FK)
        for si in 0..<2 {
            let sg: Float = si == 0 ? -1 : 1
            let c = rig.claws[si]
            if c.rigid {
                // the generated claw: one rigid arm swung at the shoulder (spread out, raised), the finger opening
                let raise = s.clawRaise, spread = s.clawSpread, low = s.clawLow
                // round 4: the two claws live apart: slow independent sweeps out and in, one lifting while the other
                // settles, and now and then one reaching down to probe the gravel (the bed clamp below stops it on the
                // stones, so it taps them)
                let calm: Float = (s.mode == .forage || s.mode == .pause || s.mode == .pick || s.mode == .emerge) ? 1 : 0.3
                let fs = Float(si)
                let wob = 0.04 * sin(t * 0.9 + fs * 2.2) + 0.03 * sin(t * 2.3 + fs) + calm * 0.16 * sin(t * 0.37 + fs * 2.1)
                let probe = calm * pow(max(0, sin(t * 0.29 + fs * 3.1)), 4)
                var yawFold: Float = 0
                var pitch = 0.75 * raise - 0.18 * low + 0.03 * sin(t * 0.7 + fs * 1.3) + calm * (0.1 * max(0, sin(t * 0.53 + fs * 1.7)) - 0.3 * probe)
                var R = matrix_identity_float3x3
                for _ in 0..<18 {
                    let yaw = sg * (-0.12 + 0.5 * spread + wob - yawFold)          // outward (folded in when blocked)
                    let qy = simd_quatf(angle: -yaw, axis: SIMD3(0, 1, 0))
                    let side = simd_normalize(simd_cross(qy.act(c.axis), up))
                    // critters2: +pitch raises the claw (it was -pitch, which lowered it: "lift the claw out of the sand"
                    // drove it deeper and round under the body until it pointed back along the tail, a claw on the
                    // wrong end, seen in the side-on frames)
                    let qp = simd_quatf(angle: min(1.25, max(-0.7, pitch)), axis: side)
                    R = simd_float3x3(qp * qy)
                    let tw = toWorld(c.hip + R * (c.tip - c.hip), q: q)
                    let tm = toWorld(c.hip + R * (c.tip - c.hip) * 0.55, q: q)
                    let gap = min(tw.y - (sand(tw.x, tw.z) + 0.35), tm.y - (sand(tm.x, tm.z) + 0.6))
                    // round 4: stone, wood, the album and the glass stop the claw too (not the sleeve it is hauling)
                    // (critters2 round 2: four points along the arm, not two: the thin album board slipped between
                    // them and a claw showed on the card's front, cut off from the body)
                    let t3 = toWorld(c.hip + R * (c.tip - c.hip) * 0.3, q: q), t8 = toWorld(c.hip + R * (c.tip - c.hip) * 0.8, q: q)
                    let wall = min(solid3D(tw, sleeves: !hauling) - 0.3, solid3D(tm, sleeves: !hauling) - 0.5,
                                   solid3D(t3, sleeves: !hauling) - 0.5, solid3D(t8, sleeves: !hauling) - 0.4)
                    if gap >= 0 && wall >= 0 { break }
                    if gap < 0 { pitch = min(1.2, pitch + min(0.4, -gap / (5 * k)) + 0.03) }
                    // (critters2: folded in at most about 50 degrees and raised at most 1.2 rad: blocked by a wall it
                    // swung on round to lie back along the tail, a claw on the wrong end)
                    if wall < 0 { pitch = min(1.2, pitch + 0.12); yawFold = min(0.85, yawFold + 0.18) }
                }
                T[c.merus] = mat(R, c.hip)
                lp.append(toWorld(c.hip + R * (c.tip - c.hip), q: q)); lp.append(toWorld(c.hip + R * (c.tip - c.hip) * 0.55, q: q))
                let fp = c.hip + R * (c.dactylPivot - c.hip)
                let open = s.clawOpen * 0.55
                let Rd = R * simd_float3x3(simd_quatf(angle: -sg * open, axis: SIMD3(0, 1, 0)))
                T[c.dactyl] = mat(Rd, fp)
                continue
            }
            let raise = s.clawRaise, spread = s.clawSpread, low = s.clawLow
            let wob = 0.04 * sin(t * 0.9 + Float(si) * 2.2)
            let a1 = 0.42 + 0.55 * spread + wob
            var p1 = -0.12 + 0.95 * raise - 0.3 * low
            let a2 = a1 - (1.05 - 0.35 * spread)
            let a3 = a2 - 0.2 + 0.35 * spread
            func dir(_ a: Float, _ p: Float) -> SIMD3<Float> { SIMD3(cos(p) * cos(a), sin(p), sg * cos(p) * sin(a)) }
            var dM = SIMD3<Float>(1, 0, 0), dC = dM, dP = dM
            // the claw never goes into the sand: lift the arm until the finger tips clear it
            for _ in 0..<6 {
                let p2 = p1 * 0.45 - 0.05 - 0.25 * low + 0.25 * raise
                let p3 = p2 - 0.1 + 0.25 * raise - 0.15 * low
                dM = dir(a1, p1); dC = dir(a2, p2); dP = dir(a3, p3)
                let tipB = c.hip + dM * c.lens.x + dC * c.lens.y + dP * (c.lens.z + 2.4)
                let tw = toWorld(tipB, q: q)
                let gap = tw.y - (sand(tw.x, tw.z) + 0.35)
                let wall = solid3D(tw, sleeves: !hauling) - 0.3
                if gap >= 0 && wall >= 0 { break }
                p1 += gap < 0 ? min(0.5, -gap / (6 * k)) : 0.15
            }
            let roll = sg * 0.35 * raise
            let upC = simd_normalize(up + SIMD3(0, 0, sg) * roll)
            lp.append(toWorld(c.hip + dM * c.lens.x + dC * c.lens.y + dP * (c.lens.z + 2.4), q: q))
            let elbow = c.hip + dM * c.lens.x
            let wrist = elbow + dC * c.lens.y
            set(c.merus, c.hip, dM, upC)
            set(c.carpus, elbow, dC, upC)
            set(c.propodus, wrist, dP, upC)
            // the finger: the palm's frame, opened outward about the palm's up axis
            let palm = creatureFrame(dP, upC)
            let local = c.dactylPivot - (c.hip + SIMD3(c.lens.x + c.lens.y, 0, 0))
            let fp = wrist + palm * local
            let open = s.clawOpen * 0.75
            let palmUp = palm.columns.1
            let dD = simd_quatf(angle: -sg * open, axis: palmUp).act(dP)
            set(c.dactyl, fp, dD, upC)
        }
        // antennae (from the simulation)
        for si in 0..<2 {
            let pts = s.antennae[si].map { toBody($0, q: q) }
            for (j, b) in rig.antennae[si].enumerated() {
                set(b, pts[j], pts[j + 1] - pts[j], up)
            }
            // antennules: peduncle sways, the whips flick down
            let sg: Float = si == 0 ? -1 : 1
            let base = rig.antennuleBase[si]
            let sway = 0.12 * sin(t * 1.7 + Float(si))
            let d0 = simd_normalize(SIMD3<Float>(1, 0.2 + sway, 0.1 * sg))
            set(rig.antennules[si][0], base, d0, up)
            let fl = s.antennuleFlick[si]
            let flick = fl > 0.8 ? (1 - fl) * 5 : fl / 0.8
            let d1 = simd_normalize(SIMD3<Float>(1, 0.35 - 0.9 * flick, 0.12 * sg))
            set(rig.antennules[si][1], base + d0 * 1.3, d1, up)
            // third maxillipeds: a steady flutter, faster when feeding
            let fast: Float = s.mode == .pick ? 1.6 : 1
            let extra: Float = s.mode == .pick ? 0.2 : 0
            let ang: Float = 0.18 * sin(t * 9 * fast + Float(si) * 2.4) + extra
            let dm = simd_normalize(SIMD3<Float>(1, -0.35 - ang, (0.08 + ang * 0.3) * sg))
            set(rig.maxillipeds[si], rig.mxpPivots[si], dm, up)
        }
        for (i, b) in bones.enumerated() { b.simdTransform = T[i] }
        for a in s.antennae { lp += a.dropFirst() }
        for b in [SIMD3<Float>(6, 0, 0), SIMD3(0, 0, 0), SIMD3(-5, 0, 0)] { lp.append(toWorld(b, q: q)) }
        limbPoints = lp
    }

    /// The first walking leg reaching down to the sand in front and lifting the morsel to the mouth.
    func pickPose(_ si: Int) -> SIMD3<Float> {
        let sg: Float = si == 0 ? -1 : 1
        let u = s.pickT
        // the gravel where the leg reaches (round 4: its own height, not the height under the body)
        let reachW = toWorld(SIMD3<Float>(7.4, 0, sg * 1.6))
        let gB = toBody(SIMD3(reachW.x, ground(reachW.x, reachW.z, from: s.pos.y) + 0.12, reachW.z)).y
        let sandPt = SIMD3<Float>(7.4, gB, sg * 1.6)
        let mouth = SIMD3<Float>(6.6, -0.7, sg * 0.5)
        let restB = SIMD3<Float>(rest[si * 4].x, gB, rest[si * 4].z)
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ f: Float) -> SIMD3<Float> { let e = f * f * (3 - 2 * f); return a + (b - a) * e }
        if u < 0.25 { return mix(restB, sandPt, u / 0.25) + SIMD3(0, sin(u / 0.25 * .pi) * 0.8, 0) }
        if u < 0.4 { return sandPt + SIMD3(0.2 * sin(u * 60), 0, 0) }
        if u < 0.65 { return mix(sandPt, mouth, (u - 0.4) / 0.25) }
        if u < 0.85 { return mouth + SIMD3(0, 0.1 * sin(u * 50), 0) }
        return mix(mouth, restB, (u - 0.85) / 0.15)
    }

    // MARK: - Publishing

    func publish() {
        guard let sc = scene else { return }
        let v = s.vel
        society?.bottom = [FishBody(position: s.pos + forward * 1.5 * k + SIMD3(0, 2, 0), velocity: v, forward: forward,
                                    radius: 9 * k, threat: 0.3)]
        // the leaves part round it
        sc.plantPushers.append(AquariumPlantPusher(position: s.pos + forward * 2 * k, radius: 7 * k, velocity: v))
        // the fish steer round it as round a moving box; flagged as an animal so nothing reads it as a sleeve
        // round 4: three boxes that follow the body instead of one coarse one (carapace, tail, the claws' reach), so a
        // cory or a shrimp can come close beside it without being "inside" it
        let q = simd_quatf(angle: s.yaw, axis: SIMD3(0, 1, 0))
        let vv = v + SIMD3(0, 1e-3, 0)
        // (critters2: the carapace box is as wide as the walking legs reach, 4.6 cm a side, so a cory goes round the
        // legs too; it slid through them)
        for (off, half) in [(SIMD3<Float>(1.0, -0.2, 0), SIMD3<Float>(5.2, 1.9, 4.6)), (SIMD3(-6.2, -0.1, 0), SIMD3(4.0, 1.3, 2.0)),
                            (SIMD3(9.2, -0.4, 0), SIMD3(3.6, 1.0, 3.6))] {
            sc.animalObstacles.append(AquariumMovingObstacle(center: s.pos + q.act(off * k), orientation: q, half: half * k,
                                                             velocity: vv, falling: false, animal: true))
        }
    }

    // MARK: - Haul

    func beginHaulApproach(_ rs: AquariumRetiredSleeve) -> Bool {
        // where it would like the sleeve to go: hidden sand behind the hardscape (the nearest with a clear run), else
        // the nearer end of the tank
        // (integration, round 3: never toward the album on show, the newest sleeve that is not this one)
        let album = (scene?.sleeveObstacles ?? []).last { simd_length(SIMD2($0.center.x - rs.position.x, $0.center.z - rs.position.z)) > 6 }
        func awayFromAlbum(_ p: SIMD3<Float>) -> Bool {
            guard let lv = album else { return true }
            let d0 = simd_length(SIMD2(rs.position.x - lv.center.x, rs.position.z - lv.center.z))
            let d1 = simd_length(SIMD2(p.x - lv.center.x, p.z - lv.center.z))
            return d1 > d0 + 5 && (p.x - lv.center.x) * (rs.position.x - lv.center.x) >= 0
        }
        var endX: Float = rs.position.x > 0 ? 62 : -62
        if let lv = album { endX = rs.position.x >= lv.center.x ? 62 : -62 }
        var dest = SIMD3<Float>(endX, 0, rs.position.z)
        // the back of the tank behind it, when the end is too close to stand in
        if abs(endX - rs.position.x) < rs.side / 2 + 24 * k {
            let back = SIMD3<Float>(rs.position.x, 0, max(-tank.depth + 6, rs.position.z - 30))
            if clearPath(rs.position, back, minRoom: 4) { dest = back }
        }
        var toHidden = false
        var bestD: Float = 1e9
        for p in hidden where awayFromAlbum(p) {
            let d = simd_length(SIMD2(p.x - rs.position.x, p.z - rs.position.z))
            if d > 12 && d < 70 && d < bestD && clearPath(rs.position, p, minRoom: 4) { bestD = d; dest = p; toHidden = true }
        }
        // which edge to take: the one facing the destination best, with room to stand behind it, not too far to walk
        var toD = dest - rs.position; toD.y = 0
        toD = simd_length(toD) > 1e-3 ? simd_normalize(toD) : SIMD3(1, 0, 0)
        var best: SIMD3<Float>?, bestScore: Float = -1e9
        for e in 0..<4 {
            let a = Float(e) * .pi / 2
            let localN = SIMD3<Float>(cos(a), sin(a), 0)
            var n = rs.orientation.act(localN)
            if abs(rs.orientation.act(SIMD3(0, 0, 1)).y) < 0.5 { n = rs.orientation.act(SIMD3(cos(a), 0, sin(a))) }
            n.y = 0
            guard simd_length(n) > 0.3 else { continue }
            n = simd_normalize(n)
            let stand = rs.position + n * (rs.side / 2 + 11.5 * k)
            if abs(stand.x) > tank.width / 2 - 9 * k || stand.z < -tank.depth + 9 * k || stand.z > -5 * k { continue }
            if room(SIMD3(stand.x, sand(stand.x, stand.z) + 2.5, stand.z)) < 4 { continue }
            let score = simd_dot(n, toD) * 30 - simd_length(SIMD2(stand.x - s.pos.x, stand.z - s.pos.z)) * 0.4
            if score > bestScore { bestScore = score; best = n }
        }
        guard let n = best else { say("haul: no edge to take hold of"); s.haulDecided[rs.id] = false; return false }
        if simd_dot(n, toD) < 0.3 {
            // the edge it can reach faces elsewhere: drag it that way, toward the glass end on that side
            dest = rs.position + n * 45
            dest.x = min(62, max(-62, dest.x)); dest.z = min(-8, max(-46, dest.z))
            toHidden = false
        }
        // one album in view (integration, round 3): never drag the old board toward the album on show (the newest
        // sleeve that is not this one) or across the middle when there is none; it stays and buries instead
        // AQ_HAUL_ANY_WAY=1 (look development only): skip this rule, to film the haul itself
        let towardAlbum = ProcessInfo.processInfo.environment["AQ_HAUL_ANY_WAY"] == nil
            && (album != nil ? !awayFromAlbum(dest) : abs(dest.x) < abs(rs.position.x) - 2)
        if towardAlbum {
            say(String(format: "haul: the only way drags it toward the album; leaves it (board %.0f %.0f, dest %.0f %.0f, album %.0f %.0f)", rs.position.x, rs.position.z, dest.x, dest.z, album?.center.x ?? 0, album?.center.z ?? 0)); s.haulDecided[rs.id] = false; return false
        }
        s.haulDest = SIMD3(dest.x, sand(dest.x, dest.z), dest.z)
        s.haulToHidden = toHidden
        s.haulId = rs.id
        s.haulDir = n
        setMode(.haulApproach)
        say(String(format: "haul: sleeve %d at (%.1f %.1f), edge toward (%.2f %.2f), aiming for (%.1f %.1f)%@", rs.id, rs.position.x, rs.position.z, n.x, n.z, s.haulDest.x, s.haulDest.z, toHidden ? " (hidden)" : " (tank end)"))
        return true
    }
    var haulDirScratch = SIMD3<Float>(1, 0, 0)
    var stuckCheck: (t: Double, p: SIMD3<Float>, want: Float) = (0, .zero, 0)
    var escapeUntil: Double = -1
    var escapeTurn: Float = 0

    /// Wedged (it wants to walk but has hardly moved for two seconds): back off a little, turning, then carry on.
    func unstick() {
        if simTime < escapeUntil { s.vf = -2.2 * k.squareRoot(); s.yawRate = escapeTurn; return }
        let walking = [Mode.forage, .flee, .emerge, .haulApproach].contains(s.mode)
        stuckCheck.want = max(stuckCheck.want, walking ? s.vf : 0)
        if simTime - stuckCheck.t >= 2 {
            let moved = simd_length(SIMD2(s.pos.x - stuckCheck.p.x, s.pos.z - stuckCheck.p.z))
            if stuckCheck.want > 1 && moved < 1.2 {
                escapeUntil = simTime + Double(rng.range(1.2, 2.2))
                escapeTurn = (rng.unit() < 0.5 ? -1 : 1) * rng.range(0.5, 0.9)
                if s.mode == .forage { s.goal = forageGoal() }
                if s.mode == .flee { fleeWedges += 1 } else { fleeWedges = 0 }
                say("wedged: backing off")
            }
            stuckCheck = (simTime, s.pos, 0)
        }
    }
    var overSleeves = false
    var denHere = false
    var threatCalmUntil: Double = 0
    var haulEffort: Float = 0
    var fleeWedges = 0
    var lastArtCheck: Double = -1e9
    /// Rim points of the towed board already in stone when it took hold (see the haul's stone guard).
    var haulStoneBase: UInt8 = 0
    var approachingDen = false

    func clearPath(_ a: SIMD3<Float>, _ b: SIMD3<Float>, minRoom: Float) -> Bool {
        let d = simd_length(SIMD2(b.x - a.x, b.z - a.z))
        let n = max(1, Int(d / 3))
        for i in 0...n {
            let p = a + (b - a) * (Float(i) / Float(n))
            if room(SIMD3(p.x, sand(p.x, p.z) + 3, p.z)) < minRoom { return false }
        }
        return true
    }

    /// The point of the rim on the destination side (world), and the sleeve's local frame.
    func rimPoint(_ rs: AquariumRetiredSleeve) -> SIMD3<Float> {
        let inv = rs.orientation.inverse
        let local = inv.act(s.haulDir)
        // the square's plane: the two local axes most horizontal
        var l = SIMD3<Float>(local.x, local.y, 0)
        if abs(rs.orientation.act(SIMD3(0, 0, 1)).y) < 0.5 { l = SIMD3(local.x, 0, local.z) }
        let half = rs.side / 2
        let m = max(abs(l.x), abs(l.y), abs(l.z), 1e-4)
        let edge = l / m * half
        var p = rs.position + rs.orientation.act(edge)
        p.y = max(p.y, sand(p.x, p.z) + 0.3)
        return p
    }

    /// The claw tip (world) as the pose currently places it, roughly: the right claw's finger tips.
    func clawTip() -> SIMD3<Float> {
        let c = rig.claws[1]
        let b = bones[c.propodus]
        let bindPivot = rig.pivots[c.propodus]
        let local = (c.rigid ? c.tip : c.dactylPivot + SIMD3(2.2, -0.1, -0.2)) - bindPivot
        let tip = b.simdTransform * SIMD4(local, 1)
        return toWorld(SIMD3(tip.x, tip.y, tip.z))
    }

    func stepHaulBrain(_ ctx: AquariumContext) {
        guard let hl = scene?.sleeveHauling, let id = s.haulId else { setMode(.forage); return }
        let rs = hl.retiredSleeve
        let held = s.mode == .haul || s.mode == .haulRelease
        if !held && (rs == nil || rs!.id != id) { say("haul: the sleeve is gone"); s.haulId = nil; s.clawLowT = 0; setMode(.forage); return }
        switch s.mode {
        case .haulApproach:
            guard let rs else { return }
            let rim = rimPoint(rs)
            // stand facing the sleeve (away from the destination), claw tip at the rim
            let faceYaw = atan2(s.haulDir.z, -s.haulDir.x)
            let stand = rim + s.haulDir * 11.5 * k
            var to = stand - s.pos; to.y = 0
            s.clawLowT = 0.6; s.clawOpenT = 0.7
            if simd_length(to) > 2.5 {
                // go round the sleeve, not over it
                overSleeves = true
                steerTo(stand, speed: 3.6 * k.squareRoot())
                overSleeves = false
            } else {
                let a = angleDiff(faceYaw, s.yaw)
                s.vf = simd_dot(to, forward) * 0.8
                s.yawRate = max(-0.8, min(0.8, a * 2))
                if abs(a) < 0.12 { setMode(.haulGrip) }
            }
            if log && Int(s.modeT * 20) % 100 == 0 { say(String(format: "haul approach: at (%.1f %.1f) stand (%.1f %.1f) yaw %.2f want %.2f", s.pos.x, s.pos.z, stand.x, stand.z, s.yaw, faceYaw)) }
            if s.modeT > 40 { say("haul: could not reach it"); s.haulId = nil; s.calmSince = simTime; setMode(.forage) }
        case .haulGrip:
            guard let rs else { return }
            s.vf = 0; s.yawRate = 0
            s.clawLowT = 0.95; s.clawOpenT = s.modeT < 0.8 ? 0.8 : 0
            if s.modeT > 1.3 {
                if hl.beginHaul(id: rs.id) {
                    s.gripWorld = rimPoint(rs); s.gripPrev = s.gripWorld; s.haulStart = simTime; s.haulTug = 0
                    s.haulEst = rs.position; s.haulReach = simd_length(SIMD2(rs.position.x - s.gripWorld.x, rs.position.z - s.gripWorld.z))
                    s.haulDecided[rs.id] = false   // once per sleeve
                    haulStoneBase = 0
                    say("haul: took hold"); setMode(.haul)
                } else { say("haul: refused"); s.haulId = nil; setMode(.forage) }
            }
        case .haul:
            // tugs: a quick heave backwards, a pause, again; heading kept facing the sleeve
            s.clawLowT = 0.95; s.clawOpenT = 0
            s.haulTug += h * 3
            let cyc = s.haulTug.truncatingRemainder(dividingBy: 1.6 + 0.4 * sin(s.haulTug * 0.7))
            let pulling = cyc < 0.7
            s.vf = pulling ? -4.2 * k.squareRoot() * sin(cyc / 0.7 * .pi) : 0
            haulEffort = pulling ? sin(cyc / 0.7 * .pi) : 0
            // steer the tail toward the destination
            var toD = s.haulDest - s.pos; toD.y = 0
            if simd_length(toD) > 1e-3 {
                let wantYaw = atan2(toD.z, -toD.x)   // facing away from the destination
                s.yawRate = max(-0.4, min(0.4, angleDiff(wantYaw, s.yaw) * 1.2))
            }
            do {
                // while held the sleeve is not listed: follow it as a towed board (it trails at the grip's distance)
                let tip = clawTip()
                var off = s.haulEst - tip; off.y = 0
                let l = simd_length(off)
                if l > s.haulReach && l > 1e-3 { s.haulEst = tip + off / l * s.haulReach }
                let est = s.haulEst
                let hiddenNow = occluded(est + SIMD3(0, 1.5, 0))
                // the dragged board does not collide with stone or wood: let go before its far rim would push
                // into the hardscape (eight points round the rim, a little ahead of where the board trails)
                // (only rim points that were clear when it took hold count: a board that toppled against a
                // stone may start with an edge under it)
                var intoStone = false
                do {
                    let rr = 0.85 * s.haulReach
                    let mv = simd_length(off) > 1e-3 ? -off / max(simd_length(off), 1e-3) : SIMD3<Float>.zero
                    let c = est + mv * 2
                    var blocked: UInt8 = 0
                    for i in 0..<8 {
                        let a = Float(i) * .pi / 4
                        let q = c + SIMD3(cos(a), 0, sin(a)) * rr
                        if room(SIMD3(q.x, sand(q.x, q.z) + 1.2, q.z)) < 0.5 { blocked |= 1 << UInt8(i) }
                    }
                    if simTime - s.haulStart < 0.5 { haulStoneBase |= blocked }
                    else if blocked & ~haulStoneBase != 0 { intoStone = true }
                }
                let arrived = simd_length(SIMD2(est.x - s.haulDest.x, est.z - s.haulDest.z)) < 8
                // or the crayfish itself cannot back any further (glass or stone behind it)
                let stuck = simTime - s.haulStart > 20 && simd_length(SIMD2(s.pos.x - s.haulDest.x, s.pos.z - s.haulDest.z)) < 14
                if hiddenNow || arrived || stuck || intoStone {
                    if intoStone && !hiddenNow { say("haul: the board would run into stone; lets go") }
                    endHaul(outOfView: hiddenNow || (arrived && s.haulToHidden))
                    return
                }
            }
            if simTime - s.haulStart > 90 { endHaul(outOfView: false); return }
        case .haulRelease:
            s.vf = 0; s.yawRate = 0
            s.clawOpenT = 0.7; s.clawLowT = 0.3
            if s.modeT > 1.5 { s.clawLowT = 0; s.goal = den.cave ? den.mouth + den.facing * 18 : forageGoal(); setMode(.forage) }
        default: break
        }
    }

    func endHaul(outOfView: Bool) {
        guard let id = s.haulId else { return }
        if s.mode == .haul || s.mode == .haulRelease { scene?.sleeveHauling?.endHaul(id: id, outOfView: outOfView) }
        say("haul: let go (\(outOfView ? "out of view" : "left where it lies"))")
        s.haulId = nil
        s.clawLowT = 0
        if s.mode == .haul { setMode(.haulRelease) }
    }

    /// Called after `apply` each update while hauling: tell the sleeve where the grip is (the claw as posed).
    func feedHaul(dt: Float) {
        guard s.mode == .haul, let id = s.haulId, let hl = scene?.sleeveHauling else { return }
        let tip = clawTip()
        let v = dt > 1e-4 ? (tip - s.gripPrev) / dt : .zero
        s.gripPrev = tip
        hl.haul(id: id, grip: tip, velocity: v)
    }
}
