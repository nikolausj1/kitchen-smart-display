import Foundation
import SceneKit
import simd

// A small red-orange octopus (round 4, `softbody`): mantle about 7 cm, arms 15 to 19 cm. It lives in a den (the
// layout's cave, the reef's published den, or the deepest crevice it can find in the hardscape), comes out now and
// then, tours, touches the album, sits on a rock, and goes home. See Creatures/README.md, "Soft bodies".
//
// Model (`OctopusModel` below): one skinned mesh (one draw call): eight tapering arms lofted as smooth tubes (23 rings
// each, two per segment, blended across the joints), a web between the arm bases, the head with raised eye bumps, the
// siphon, the mantle; two eye nodes (the horizontal slit pupil is kept level every frame). Skin in the surface shader
// (`AQOctopusShaders`): two rows of pale suckers on the underside of every arm (sized with the arm), colour that the
// controller drives (deep red settled, pale alarmed, mottled hunting, dark waves passing), papillae, a wet sheen.
//
// Arms: each is a chain of 12 points simulated in fixed 60 Hz steps: water drag, slight weight (they settle onto
// whatever is under them), pulled toward a target pose that the behaviour writes (reach, plant, pull, trail, coil,
// explore, bundle, parachute) with a travelling wave of its own, held to length from the root outward (a planted
// tip is solved from both ends), pushed out of the sand, the hardscape, the glass and the album, and kept off the
// other arms.

public final class AquariumOctopus: AquariumAnimals {
    public let node = SCNNode()
    public private(set) var triangleCount = 0
    /// What the render tool follows.
    public var position: SIMD3<Float> { s.crown + s.up * 2 }
    /// Deep in its den (shrunk right in): for the render tool's hidden count.
    public var inDen: Bool { s.mode == .den && s.hide > 0.8 }
    public var modeName: String { s.mode.rawValue }
    /// Integration: where the den is, if the tank publishes one (the reef's `scene.octopusDen`): mouth (the opening
    /// the eyes look out of) and inside (deeper in). Read once, at build.
    public static var denProvider: ((AquariumScene) -> (mouth: SIMD3<Float>, inside: SIMD3<Float>)?)?
    /// Look development.
    public var log = ProcessInfo.processInfo.environment["AQ_OCTO_LOG"] != nil
    /// Look development: start in this mode ("den", "crawl", "sit").
    public var startMode = ProcessInfo.processInfo.environment["AQ_OCTO_START"]

    weak var scene: AquariumScene?
    let seed: UInt64
    let h: Float = 1 / 60
    var simTime: Double = 0
    var started = false
    var rng: AquariumRandom
    let model: OctopusModel
    let skeleton: SCNNode
    let bones: [SCNNode]
    let eyes: [SCNNode]
    let material: SCNMaterial
    let eyeMaterial: SCNMaterial
    static let N = 16
    var den: (mouth: SIMD3<Float>, inside: SIMD3<Float>, open: SIMD3<Float>) = (.zero, .zero, SIMD3(0, 0, 1))
    var tank: AquariumTankSpec

    enum Mode: String { case den, peek, crawl, sit, touch, jet, parachute, flee, wrap, fetch, drop }
    enum ArmTask { case lie, reach, planted, trail, explore, coil, touch, bundle, umbrella, tuck, drape }

    struct Arm {
        var x = [SIMD3<Float>](repeating: .zero, count: AquariumOctopus.N)
        var xp = [SIMD3<Float>](repeating: .zero, count: AquariumOctopus.N)
        var n = [SIMD3<Float>](repeating: SIMD3(0, 1, 0), count: AquariumOctopus.N)   // dorsal, per point
        var task: ArmTask = .lie
        var taskT: Float = 0
        var anchor: SIMD3<Float>? = nil
        var anchorIdx = 11
        var reachTo = SIMD3<Float>.zero
        var phase: Float = 0
        var curl: Float = 0.3
        var curlTarget: Float = 0.3
        var len: Float = 17
        var seg: Float = 1.5
        var collide = true
        var twist: Float = 0          // roll of the outer arm about its axis (rad at the tip): shows the suckers
        func segLen(_ i: Int) -> Float { len * OctopusModel.segFrac(i) }
    }

    struct State {
        var mode: Mode = .den
        var modeT: Float = 0
        var modeDur: Float = 40
        var crown = SIMD3<Float>.zero
        var vel = SIMD3<Float>.zero
        var heading: Float = 0                         // yaw of the body's forward on the surface
        var up = SIMD3<Float>(0, 1, 0)
        var mantleDir = SIMD3<Float>(-0.6, 0.8, 0)     // world direction of the mantle from the head
        var goal = SIMD3<Float>.zero
        var goalKind = 0                               // 0 sand, 1 rock top, 2 album, 3 animal, 4 home
        var stops = 0
        var arms = [Arm]()
        var breath: Float = 0
        var breathRate: Float = 0.45
        var pale: Float = 0, mottle: Float = 0.2, papillae: Float = 0.3, wave: Float = 0.0
        var paleT: Float = 0, mottleT: Float = 0.2, papillaeT: Float = 0.3, waveT: Float = 0
        var lastDisturb: Double = -1
        var calm: Float = 0
        var jetDir = SIMD3<Float>(0, 0, -1)
        var look = SIMD3<Float>(0, 30, 10)
        /// Round 5: the scene time the fright clock lets it out of the den after a knock (nil: no knock hold).
        var knockRelease: Double?
        var hide: Float = 0.5                          // in the den: 0 at the mouth ... 1 all the way in
        var touchArm = 0
        var stride: Float = 0
        var walkPhase: Float = 0
        // the album climb (mode wrap): the face's frame and the corner it holds
        var fwdOverride: SIMD3<Float>? = nil
        var wrapFrom = SIMD3<Float>.zero
        var wrapSide: Float = 1
        // props: the one it is carrying (tucked under the web), the one it reaches for
        var carry: Int? = nil
        var propGoal = -1
        var touchTarget: SIMD3<Float>? = nil
        var coverBlend: Float = 0
        var stepN = 0
        var bestH: Float = 0
        var normalCache: SIMD3<Float>? = nil
    }

    /// Shells and pebbles round the den that it picks up, carries and sets down at its doorway (a midden).
    struct Prop { var node: SCNNode; var pos: SIMD3<Float>; var r: Float; var atMidden = false; var held = false }
    var props: [Prop] = []
    var propStart: [SIMD3<Float>] = []
    /// Integration: the album cover's mean colour (linear), if the sleeve publishes it. While it clings to the album
    /// the skin moves toward it. nil: it mottles and waves instead.
    public static var coverColour: ((AquariumScene) -> SIMD3<Float>?)? = { $0.coverColour }
    var s = State()

    public init(scene: AquariumScene, seed: UInt64) {
        self.scene = scene
        self.seed = seed
        self.tank = scene.tank
        rng = scene.random.fork("octopus.\(seed)")
        var r = rng
        let lengths = (0..<8).map { a -> Float in
            // the second and third pairs are the longest (front a0/a7, then a1/a6, a2/a5, a3/a4 at the back)
            let pair = min(a, 7 - a)
            return [16.0, 18.0, 17.5, 15.5][pair] * r.range(0.95, 1.05)
        }
        rng = r
        model = OctopusModel(armLengths: lengths)
        let built = model.build(medium: scene.medium)
        skeleton = built.skeleton; bones = built.bones; eyes = built.eyes
        material = built.material; eyeMaterial = built.eyeMaterial
        triangleCount = model.triangleCount
        node.name = "octopus"
        node.addChildNode(skeleton)
        skeleton.addChildNode(built.mesh)
        for e in eyes { node.addChildNode(e) }
        built.mesh.boundingBox = (SCNVector3(-scene.tank.width / 2 - 10, -5, -scene.tank.depth - 10), SCNVector3(scene.tank.width / 2 + 10, scene.tank.height, 10))
        findDen()
        makeProps(medium: scene.medium)
        scene.registerWarmup(node)   // after the props, so their material compiles at load too
        reset()
    }

    // MARK: - World

    func sand(_ x: Float, _ z: Float) -> Float { scene?.sandHeight(x: x, z: z) ?? 2 }
    var hardscape: AquariumHardscape? { scene?.hardscape }
    func sdf(_ p: SIMD3<Float>) -> Float { hardscape?.distance(to: p) ?? 99 }

    /// The surface under (x, z): the sand or the top of a stone within reach above the probe (as the crayfish).
    func ground(_ x: Float, _ z: Float, from y0: Float? = nil) -> Float {
        let sy = sand(x, z)
        guard let hs = hardscape else { return sy }
        var y = (y0 ?? sy + 14) + 1
        if hs.distance(to: SIMD3(x, y, z)) < 0.3 { return sy }
        var steps = 0
        while y > sy && steps < 30 {
            let d = hs.distance(to: SIMD3(x, y, z))
            if d < 0.25 { return y }
            y -= max(0.35, d * 0.8); steps += 1
        }
        return sy
    }

    func sdfGrad(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 0.4
        let g = SIMD3<Float>(sdf(p + SIMD3(e, 0, 0)) - sdf(p - SIMD3(e, 0, 0)),
                             sdf(p + SIMD3(0, e, 0)) - sdf(p - SIMD3(0, e, 0)),
                             sdf(p + SIMD3(0, 0, e)) - sdf(p - SIMD3(0, 0, e)))
        let l = simd_length(g)
        return l > 1e-5 ? g / l : SIMD3(0, 1, 0)
    }

    func occluded(_ p: SIMD3<Float>) -> Bool {
        guard let hs = hardscape else { return false }
        let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
        let dir = simd_normalize(cam - p)
        var t: Float = 1.2
        while t < 80 {
            let q = p + dir * t
            if q.z > 0 { return false }
            let d = hs.distance(to: q)
            if d < 0.2 { return true }
            t += max(0.4, d * 0.9)
        }
        return false
    }

    func findDen() {
        guard let sc = scene else { return }
        if let p = AquariumOctopus.denProvider?(sc) {
            var o = p.mouth - p.inside; o.y = 0
            den = (p.mouth, p.inside, simd_length(o) > 0.1 ? simd_normalize(o) : SIMD3(0, 0, 1))
            say("den (provided) mouth \(p.mouth)")
            return
        }
        // the tank's published den (the reef's cave under the arch)
        if let d = sc.octopusDen {
            var o = d.mouth - d.inside; o.y = 0
            let on = simd_length(o) > 0.1 ? simd_normalize(o) : SIMD3<Float>(0, 0, 1)
            den = (SIMD3(d.mouth.x, sand(d.mouth.x, d.mouth.z) + 1.5, d.mouth.z), SIMD3(d.inside.x, sand(d.inside.x, d.inside.z) + 1.5, d.inside.z), on)
            say("den: the tank's octopusDen")
            return
        }
        // the deepest crevice the eyes can still see out of: points close to the rock, enclosed in most directions,
        // open toward the front; or the layout's cave
        var best: (score: Float, p: SIMD3<Float>, open: SIMD3<Float>)?
        if hardscape != nil {
            var dirs = [SIMD3<Float>]()
            for i in 0..<16 {
                let a = Float(i) / 16 * 2 * .pi
                for el: Float in [-0.25, 0.35] { dirs.append(simd_normalize(SIMD3(cos(a), el, sin(a)))) }
            }
            dirs.append(SIMD3(0, 1, 0))
            var x: Float = -tank.width / 2 + 10
            while x <= tank.width / 2 - 10 {
                var z: Float = -tank.depth + 8
                while z <= -8 {
                    let g = sand(x, z)
                    for dy: Float in [1.6, 3.5, 6] {
                        let p = SIMD3<Float>(x, g + dy, z)
                        let d = sdf(p)
                        if d < 0.9 || d > 3.2 { continue }
                        var hits = 0
                        var open = SIMD3<Float>.zero
                        for dir in dirs {
                            var t: Float = d * 0.9, hit = false
                            while t < 9 { if sdf(p + dir * t) < 0.3 { hit = true; break }; t += 0.8 }
                            if hit { hits += 1 } else { open += dir }
                        }
                        let enc = Float(hits) / Float(dirs.count)
                        if enc < 0.45 || simd_length(open) < 0.1 { continue }
                        let on = simd_normalize(open)
                        if occluded(p + on * 1.5 + SIMD3(0, 1, 0)) { continue }
                        let score = enc + 0.35 * max(0, on.z) - 0.02 * abs(x) / 10 - 0.03 * dy
                        if best == nil || score > best!.score { best = (score, p, on) }
                    }
                    z += 2.5
                }
                x += 2.5
            }
        }
        // the layout's cave is the best den there is, unless the crayfish lives in it
        let crayfish = sc.animals.contains { $0 is AquariumCrayfish }
        if let sc2 = scene?.scape, sc2.cave.width > 0, !crayfish || best == nil {
            let c = sc2.cave
            var o = c.mouth - c.inside; o.y = 0
            let on = simd_length(o) > 0.1 ? simd_normalize(o) : SIMD3<Float>(0, 0, 1)
            den = (SIMD3(c.mouth.x, sand(c.mouth.x, c.mouth.z) + 1.5, c.mouth.z), SIMD3(c.inside.x, sand(c.inside.x, c.inside.z) + 1.5, c.inside.z), on)
            say("den: the layout's cave")
            return
        }
        if let b = best {
            var o = b.open; o.y = max(-0.2, min(0.4, o.y)); o = simd_normalize(o)
            den = (b.p + o * 0.5, b.p - o * 3, o)
            say(String(format: "den: crevice at (%.1f %.1f %.1f) open (%.2f %.2f %.2f) score %.2f", b.p.x, b.p.y, b.p.z, o.x, o.y, o.z, b.score))
            return
        }
        // a bare tank: the back left corner
        let p = SIMD3<Float>(-tank.width / 2 + 12, sand(-tank.width / 2 + 12, -tank.depth + 12) + 1.5, -tank.depth + 12)
        den = (p, p - SIMD3(4, 0, 4), simd_normalize(SIMD3(0.5, 0, 1)))
        say("den: bare tank corner")
    }

    func reset() {
        s = State()
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("octopus.run.\(seed)")
        s.crown = den.mouth
        s.heading = atan2(-den.open.z, den.open.x)
        s.hide = 0.55
        s.mode = .den
        s.modeDur = rng.range(14, 26)   // the first outing comes soon after the tank appears
        switch startMode {
        case "crawl": s.mode = .crawl; s.crown = den.mouth + den.open * 14; s.crown.y = ground(s.crown.x, s.crown.z) + 1.2; pickGoal()
        case "sit": s.mode = .sit; s.crown = SIMD3(0, 0, -16); s.crown.y = ground(0, -16) + 1.2; s.modeDur = 30
        case "peek": s.mode = .peek; s.modeDur = 12
        default: break
        }
        s.up = SIMD3(0, 1, 0)
        s.arms = []
        for a in 0..<8 {
            var arm = Arm()
            arm.len = model.armLengths[a]
            arm.seg = arm.len / Float(AquariumOctopus.N - 1)
            arm.phase = Float(a) * 0.37 + rng.range(0, 1)
            let o = outward(a)
            for i in 0..<AquariumOctopus.N {
                let p = rootWorld(a) + o * (OctopusModel.fracs[i] * arm.len * 0.6)
                arm.x[i] = p; arm.xp[i] = p
            }
            s.arms.append(arm)
        }
        simTime = 0
        started = true
        for i in props.indices { props[i].pos = propStart[i]; props[i].held = false; props[i].atMidden = false }
        setArmTasksForMode()   // every start mode (look development starts straight in crawl or sit)
    }

    // MARK: - Body frame

    var forward: SIMD3<Float> {
        let f = s.fwdOverride ?? SIMD3<Float>(cos(s.heading), 0, -sin(s.heading))
        return simd_normalize(f - s.up * simd_dot(f, s.up))
    }
    var right: SIMD3<Float> { simd_normalize(simd_cross(forward, s.up)) }
    /// Body rotation: bind +x forward, +y up, +z right.
    var bodyBasis: simd_float3x3 { simd_float3x3(columns: (forward, s.up, right)) }

    /// The direction arm a leaves the crown, on the body's plane.
    func outward(_ a: Int) -> SIMD3<Float> {
        let th = (Float(a) + 0.5) / 8 * 2 * .pi
        return simd_normalize(forward * cos(th) + right * sin(th))
    }
    func rootWorld(_ a: Int) -> SIMD3<Float> { s.crown + outward(a) * 0.55 + s.up * 0.3 }

    // MARK: - Update

    public func update(context: AquariumContext) {
        if context.time + 1e-9 < simTime || !started { reset() }
        tank = context.tank
        var steps = 0
        while simTime + Double(h) <= context.time + 1e-9 {
            simTime += Double(h)
            step(context, brain: steps % 3 == 0)
            steps += 1
            if steps > 60 * 600 { break }
        }
        apply()
        publish()
    }

    func say(_ m: String) { if log { print(String(format: "octopus t=%6.2f %@", simTime, m)) } }

    func setMode(_ m: Mode, dur: Float) {
        if s.mode != m { say("\(s.mode.rawValue) -> \(m.rawValue) (\(String(format: "%.0f", dur)) s)") }
        if m != .wrap { s.fwdOverride = nil }
        if m == .jet || m == .den, let c = s.carry { dropProp(c, at: s.crown) }
        s.mode = m; s.modeT = 0; s.modeDur = dur
        setArmTasksForMode()
    }

    func step(_ ctx: AquariumContext, brain: Bool) {
        s.stepN &+= 1
        if log && s.stepN % 120 == 0 { say(String(format: "%@ crown (%.1f %.1f %.1f) goal (%.1f %.1f %.1f) planted %d", s.mode.rawValue, s.crown.x, s.crown.y, s.crown.z, s.goal.x, s.goal.y, s.goal.z, s.arms.filter { $0.task == .planted }.count)) }
        s.modeT += h
        s.calm += h
        s.breath += h * s.breathRate * 2 * .pi
        s.breathRate += (((s.mode == .jet || s.mode == .parachute || s.mode == .flee) ? 1.1 : 0.42) - s.breathRate) * h * 0.4
        react(ctx)
        if brain { think(ctx) }
        moveBody(ctx)
        stepArms(ctx)
        // skin eases toward the mood
        let k = min(1, h * (s.mode == .jet ? 6 : 0.9))
        s.pale += (s.paleT - s.pale) * k
        s.mottle += (s.mottleT - s.mottle) * min(1, h * 0.5)
        s.papillae += (s.papillaeT - s.papillae) * min(1, h * 0.8)
        s.wave += (s.waveT - s.wave) * min(1, h * 0.5)
    }

    // MARK: Startles

    func react(_ ctx: AquariumContext) {
        var fear: Float = 0
        var from = SIMD3<Float>.zero
        var knocked = false
        for d in ctx.disturbances where d.time > s.lastDisturb && d.time <= simTime {
            s.lastDisturb = d.time
            let isKnock = d.glassTap != nil
            let d = d.felt(at: s.crown)   // tap the glass (AquariumTapGlass.swift)
            let dist = simd_length(d.position - s.crown)
            // round 5: a knock is a full scare wherever it is: jet straight home and hold until the fright clock lets go
            let f = isKnock ? 1 : d.strength * max(0, 1 - dist / 90)
            if isKnock, let sc = scene {
                knocked = true
                s.knockRelease = sc.frightRelease(id: Int(truncatingIfNeeded: seed), boldness: AquariumScene.boldness(id: Int(truncatingIfNeeded: seed))) ?? (simTime + 7)
            }
            if f > fear { fear = f; from = d.position }
        }
        if let n = scene?.net, n.phase != .leaving {
            let dist = simd_length(n.hoopCenter - s.crown)
            if dist < 32 { let f = (1 - dist / 32) * 0.9; if f > fear { fear = f; from = n.hoopCenter } }
        }
        guard fear > 0.2 else { return }
        s.calm = 0
        switch s.mode {
        case .den, .peek:
            // in the den: shrink right in, pale
            s.hide = 1; s.paleT = 0.6
            if s.mode == .peek { setMode(.den, dur: rng.range(30, 60)) }
        case .jet, .parachute: break
        default:
            if fear > 0.3 {
                var away = s.crown - from; away.y = 0
                if simd_length(away) < 0.1 { away = -forward }
                s.jetDir = simd_normalize(simd_normalize(away) + SIMD3(0, 0.55, 0))
                s.vel = s.jetDir * 46
                if knocked {
                    // aim the jet at the den, a little up, harder than a splash startle (it covers the open sand fast)
                    var toDen = den.mouth - s.crown; toDen.y = 0
                    if simd_length(toDen) > 1 { s.jetDir = simd_normalize(simd_normalize(toDen) * 0.8 + simd_normalize(away) * 0.2 + SIMD3(0, 0.35, 0)) }
                    s.vel = s.jetDir * 70
                }
                s.paleT = 0.95; s.papillaeT = 0; s.mottleT = 0; s.waveT = 0
                setMode(.jet, dur: knocked ? rng.range(1.3, 1.7) : rng.range(0.9, 1.4))
            } else {
                s.paleT = 0.5   // a blanch, and on with it
            }
        }
    }

    // MARK: Brain

    func think(_ ctx: AquariumContext) {
        switch s.mode {
        case .den:
            s.paleT = 0; s.mottleT = 0.15; s.papillaeT = 0.55; s.waveT = 0
            if let r = s.knockRelease {
                // held in the den (deep, pale) until the fright clock lets this one out, then the usual wary peek
                s.hide = 1; s.paleT = 0.45
                if simTime > r { s.knockRelease = nil; s.calm = 12; setMode(.peek, dur: rng.range(6, 12)) }
                break
            }
            if s.calm > 8 { s.hide += (0.45 - s.hide) * 0.01 }
            if s.modeT > s.modeDur && s.calm > 12 { setMode(.peek, dur: rng.range(6, 12)) }
        case .peek:
            s.hide += (0.0 - s.hide) * 0.02
            s.papillaeT = 0.4; s.mottleT = 0.35
            if s.modeT > s.modeDur {
                if rng.unit() < 0.85 { s.stops = Int(rng.range(1, 3.99)); pickGoal(); setMode(.crawl, dur: 60) }
                else { setMode(.den, dur: rng.range(30, 70)) }
            }
        case .crawl, .flee:
            s.paleT = s.mode == .flee ? 0.55 : 0.0
            s.mottleT = s.mode == .flee ? 0 : 0.65; s.papillaeT = s.mode == .flee ? 0 : 0.45; s.waveT = s.mode == .flee ? 0 : 0.25
            let d = s.goal - s.crown
            let flat = simd_length(SIMD2(d.x, d.z))
            let arrive: Float = s.goalKind == 2 ? 9 : (s.goalKind == 4 ? 2.5 : 3)
            if flat < arrive || s.modeT > 45 {
                if s.goalKind == 4 { setMode(.den, dur: rng.range(45, 110)); s.hide = 0.9; return }
                if s.goalKind == 2 { setMode(.touch, dur: rng.range(5, 9)); return }
                if s.goalKind == 6 { s.wrapFrom = s.crown; setMode(.wrap, dur: rng.range(18, 32)); return }
                if s.goalKind == 5 { setMode(.fetch, dur: 2.4); return }
                if s.goalKind == 7 { setMode(.drop, dur: 1.4); return }
                setMode(.sit, dur: s.goalKind == 1 ? rng.range(10, 20) : rng.range(5, 11))
            }
        case .sit, .touch:
            s.paleT = 0; s.mottleT = s.mode == .touch ? 0.3 : 0.5; s.papillaeT = s.mode == .touch ? 0.25 : 0.7
            s.waveT = s.mode == .touch ? 0.7 : 0.15
            if s.modeT > s.modeDur {
                s.stops -= 1
                if s.stops <= 0 { goHome(); setMode(.crawl, dur: 60) } else { pickGoal(); setMode(.crawl, dur: 60) }
            }
        case .wrap:
            // clinging to the album: mottled, then toward the cover's colours
            s.paleT = 0.15; s.mottleT = 0.8; s.papillaeT = 0.8; s.waveT = 0.35
            if s.modeT > s.modeDur { s.stops -= 1; if s.stops <= 0 { goHome() } else { pickGoal() }; setMode(.crawl, dur: 60) }
        case .fetch:
            if s.modeT > s.modeDur {
                if s.propGoal >= 0 && s.propGoal < props.count {
                    s.carry = s.propGoal; props[s.propGoal].held = true; props[s.propGoal].atMidden = false
                    s.goal = middenSpot(s.propGoal); s.goalKind = 7; say("carrying prop \(s.propGoal) to the doorway")
                } else { pickGoal() }
                setMode(.crawl, dur: 60)
            }
        case .drop:
            if s.modeT > s.modeDur {
                if let c = s.carry { dropProp(c, at: s.crown + forward * 1.5); props[c].atMidden = true }
                s.stops -= 1
                if s.stops <= 0 { goHome() } else { pickGoal() }
                setMode(.crawl, dur: 60)
            }
        case .jet:
            // after a knock there is no drifting down: it runs for the den
            if s.modeT > s.modeDur {
                if s.knockRelease != nil { goHome(); setMode(.flee, dur: 40) } else { setMode(.parachute, dur: 6) }
            }
        case .parachute:
            let g = ground(s.crown.x, s.crown.z)
            if s.crown.y < g + 1.6 || s.modeT > s.modeDur { goHome(); s.goalKind = 4; setMode(.flee, dur: 40) }
        }
    }

    func inView(_ p: SIMD3<Float>) -> Bool {
        abs(p.x) < tank.width / 2 - 10 && p.z > -tank.depth + 8 && p.z < -6 && !occluded(p + SIMD3(0, 2, 0))
    }

    func pickGoal() {
        guard let sc = scene else { return }
        var r = rng
        defer { rng = r }
        var roll = r.unit()
        // look development: AQ_OCTO_GOAL=album|animal|rock|sand forces the next goal's kind
        var climb = r.unit() < 0.5
        switch ProcessInfo.processInfo.environment["AQ_OCTO_GOAL"] {
        case "album": roll = 0; climb = false
        case "climb": roll = 0; climb = true
        case "prop": roll = 0.36
        case "animal": roll = 0.55; case "rock": roll = 0.7; case "sand": roll = 0.9
        default: break }
        // the album standing (or leaning): climb it and cling to a top corner
        if roll < 0.35, climb, let o = sc.sleeveObstacles.first(where: { !$0.falling }), o.orientation.act(SIMD3(0, 1, 0)).y > 0.6 {
            let f = albumFrame(o)
            s.wrapSide = simd_dot(s.crown - o.center, f.right) > 0 ? 1 : -1
            let foot = o.center + f.right * (s.wrapSide * o.half.x * 0.6) + f.normal * (o.half.z + 6)
            s.goal = SIMD3(foot.x, ground(foot.x, foot.z), foot.z); s.goalKind = 6
            clampGoal(); say("goal: climb the album"); return
        }
        // a shell or a pebble that is not at the doorway yet: the one nearest an animal's nose, if one is close
        if roll >= 0.35 && roll < 0.5, let i = pickProp() {
            s.propGoal = i
            let p = props[i].pos
            let d = simd_normalize(SIMD3(s.crown.x - p.x, 0, s.crown.z - p.z) + SIMD3(1e-3, 0, 0))
            s.goal = p + d * 4; s.goal.y = ground(s.goal.x, s.goal.z); s.goalKind = 5
            clampGoal(); say("goal: prop \(i)"); return
        }
        // the album: touch it with an arm tip
        if roll < 0.35, let o = sc.sleeveObstacles.first(where: { !$0.falling }) {
            var p = o.center
            // stand at the foot of the board's face, on the side toward the den
            let toDen = den.mouth - p
            p += SIMD3(toDen.x, 0, toDen.z) * 0.0
            var side = o.orientation.act(SIMD3(0, 0, 1)); side.y = 0
            if simd_length(side) < 0.1 { side = SIMD3(0, 0, 1) }
            side = simd_normalize(side)
            if side.z < 0 { side = -side }
            let foot = SIMD3(p.x, 0, p.z) + side * 12
            s.goal = SIMD3(foot.x, ground(foot.x, foot.z), foot.z); s.goalKind = 2
            clampGoal(); say("goal: the album"); return
        }
        // an animal on the bottom (a shrimp, the crayfish)
        if roll < 0.6 {
            for a in sc.animals {
                if let c = a as? AquariumCrayfish { s.goal = c.position; s.goalKind = 3; break }
                if let sh = a as? AquariumShrimp, let p = sh.positions.first { s.goal = p; s.goalKind = 3; break }
            }
            if s.goalKind == 3 { s.goal.y = ground(s.goal.x, s.goal.z); clampGoal(); say("goal: an animal"); return }
        }
        // the top of a rock in view
        if roll < 0.85 {
            var best: SIMD3<Float>?
            var bh: Float = 3.5
            for _ in 0..<40 {
                let x = r.range(-tank.width / 2 + 14, tank.width / 2 - 14), z = r.range(-tank.depth + 12, -10)
                let g = ground(x, z), sy = sand(x, z)
                if g - sy > bh, g < 30, simd_length(SIMD2(x - s.crown.x, z - s.crown.z)) > 16, inView(SIMD3(x, g, z)) { bh = g - sy; best = SIMD3(x, g, z) }
            }
            if let b = best { s.goal = b; s.goalKind = 1; say("goal: a rock top"); return }
        }
        // open sand in view
        for _ in 0..<30 {
            let x = r.range(-tank.width / 2 + 14, tank.width / 2 - 14), z = r.range(-tank.depth * 0.6, -8)
            let p = SIMD3<Float>(x, sand(x, z), z)
            if sdf(p + SIMD3(0, 2, 0)) > 6, simd_length(SIMD2(x - s.crown.x, z - s.crown.z)) > 16, inView(p) { s.goal = p; s.goalKind = 0; say("goal: sand"); return }
        }
        s.goal = den.mouth + den.open * 20; s.goal.y = ground(s.goal.x, s.goal.z); s.goalKind = 0
    }

    func clampGoal() {
        s.goal.x = max(-tank.width / 2 + 10, min(tank.width / 2 - 10, s.goal.x))
        s.goal.z = max(-tank.depth + 8, min(-6, s.goal.z))
    }

    func goHome() { s.goal = den.mouth; s.goalKind = 4 }

    /// The standing album's frame: across, up the cover, and the face's normal toward the front glass.
    func albumFrame(_ o: AquariumMovingObstacle) -> (right: SIMD3<Float>, up: SIMD3<Float>, normal: SIMD3<Float>) {
        var n = o.orientation.act(SIMD3<Float>(0, 0, 1))
        if n.z < 0 { n = -n }
        return (o.orientation.act(SIMD3<Float>(1, 0, 0)), o.orientation.act(SIMD3<Float>(0, 1, 0)), n)
    }

    // MARK: Props

    /// Two or three shells and a few pebbles scattered within about 25 cm of the den, in view.
    func makeProps(medium: AquariumMedium) {
        var r = (scene?.random ?? AquariumRandom(seed: seed)).fork("octopus.props.\(seed)")
        let side = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), den.open) + SIMD3(1e-4, 0, 0))
        for i in 0..<6 {
            let shell = false   // lead: gravel pebbles only (the shells read as blobs)
            var p = den.mouth
            for _ in 0..<30 {
                p = den.mouth + den.open * r.range(8, 26) + side * r.range(-18, 18)
                p.x = max(-tank.width / 2 + 8, min(tank.width / 2 - 8, p.x)); p.z = max(-tank.depth + 6, min(-5, p.z))
                p.y = sand(p.x, p.z)
                if sdf(p + SIMD3(0, 1, 0)) > 2.5 { break }
            }
            let rad: Float = shell ? 1.8 : r.range(0.55, 0.95)
            let g = (shell ? OctopusProps.shell(seed: UInt32(i * 17 + 3), len: r.range(3.6, 4.6)) : OctopusProps.pebble(seed: UInt32(i * 29 + 5), r: rad))
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = AQColor.white     // no texcoords on the props: the vertex colour is the colour
            m.roughness.contents = NSNumber(value: shell ? 0.35 : 0.7)
            m.metalness.contents = NSNumber(value: 0)
            medium.apply(to: m)
            g.materials = [m]
            let n = SCNNode(geometry: g)
            n.name = "octopus.prop\(i)"
            n.simdOrientation = simd_quatf(angle: r.range(0, 6.28), axis: SIMD3(0, 1, 0))
            node.addChildNode(n)
            p.y += rad * 0.5
            props.append(Prop(node: n, pos: p, r: rad))
        }
        propStart = props.map(\.pos)
    }

    func middenSpot(_ i: Int) -> SIMD3<Float> {
        let side = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), den.open) + SIMD3(1e-4, 0, 0))
        var p = den.mouth + den.open * 4 + side * (Float(i % 3) - 1) * 2.5 + den.open * Float(i / 3) * 2
        p.y = ground(p.x, p.z)
        return p
    }

    func dropProp(_ i: Int, at p0: SIMD3<Float>) {
        guard i < props.count else { return }
        var p = p0
        p.y = ground(p.x, p.z, from: p.y + 1) + props[i].r * 0.5
        props[i].pos = p; props[i].held = false
        if s.carry == i { s.carry = nil }
    }

    /// A prop not at the doorway: the one nearest a crayfish's or a shrimp's nose when one is within 25 cm (theft),
    /// else a random one.
    func pickProp() -> Int? {
        let free = props.indices.filter { !props[$0].atMidden && !props[$0].held }
        guard !free.isEmpty else { return nil }
        var noses = [SIMD3<Float>]()
        for a in scene?.animals ?? [] {
            if let c = a as? AquariumCrayfish { noses.append(c.position) }
            if let sh = a as? AquariumShrimp { noses += sh.positions }
        }
        var best: (Int, Float)?
        for i in free { for n in noses { let d = simd_length(props[i].pos - n); if d < 25, best == nil || d < best!.1 { best = (i, d) } } }
        if let b = best { return b.0 }
        return free[Int(rng.range(0, Float(free.count) - 0.001))]
    }

    // MARK: Body

    func moveBody(_ ctx: AquariumContext) {
        let breathe = sin(s.breath)
        switch s.mode {
        case .den, .peek:
            let target = den.mouth + (den.inside - den.mouth) * (s.mode == .peek ? s.hide * 0.6 : 0.25 + s.hide * 0.45) - den.open * 0.3
            s.crown += (target - s.crown) * min(1, h * 1.2)
            s.vel = .zero
            let wantH = atan2(-den.open.z, den.open.x)
            s.heading += angleDiff(wantH, s.heading) * min(1, h * 1.5)
            s.up += (SIMD3<Float>(0, 1, 0) - s.up) * min(1, h)
            s.up = simd_normalize(s.up)
            // the mantle goes in first, back into the den
            let md = simd_normalize(-den.open * 0.8 + SIMD3(0, 0.6, 0))
            s.mantleDir = simd_normalize(s.mantleDir + (md - s.mantleDir) * min(1, h * 1.5))
        case .crawl, .flee:
            let speedBase: Float = s.mode == .flee ? (s.knockRelease != nil ? 24 : 9) : 5
            var d = s.goal - s.crown; d.y = 0
            let dist = simd_length(d)
            if dist > 0.01 {
                let want = atan2(-d.z, d.x)
                // pick a heading near the goal's that does not climb a wall or run into stone
                var bestH = want, bestScore: Float = -1e9
                if s.stepN % 6 != 0 { bestH = s.bestH; bestScore = 1e9 }
                for k in [0, -1, 1, -2, 2, -3, 3] where bestScore < 1e8 {
                    let hh = want + Float(k) * 0.35
                    let f = SIMD3<Float>(cos(hh), 0, -sin(hh))
                    let probe = s.crown + f * 5
                    let rise = ground(probe.x, probe.z, from: s.crown.y + 4) - (s.crown.y - 1.2)
                    var sc: Float = -abs(Float(k)) * 0.5
                    if rise > 4.5 { sc -= 10 }
                    if sdf(probe + SIMD3(0, 1.5, 0)) < 1 { sc -= 6 }
                    if probe.z > -5 || probe.z < -tank.depth + 6 || abs(probe.x) > tank.width / 2 - 7 { sc -= 8 }
                    if sc > bestScore { bestScore = sc; bestH = hh }
                }
                s.bestH = bestH
                s.heading += angleDiff(bestH, s.heading) * min(1, h * 1.6)
            }
            // the body surges with the front arms' pulls
            var pull: Float = 0
            for arm in s.arms where arm.task == .planted { pull += 1 }
            s.stride += h
            let surge = 0.15 + 0.85 * min(1, pull / 2)
            let speed = speedBase * surge * min(1, dist / 4 + 0.25)
            let f = SIMD3<Float>(cos(s.heading), 0, -sin(s.heading))
            var p = s.crown + f * speed * h
            let g = ground(p.x, p.z, from: s.crown.y + 3)
            let rideY = g + 1.25 + 0.15 * breathe
            p.y += (rideY - p.y) * min(1, h * 4)
            p.z = min(p.z, -2.5); p.z = max(p.z, -tank.depth + 3)
            p.x = max(-tank.width / 2 + 3, min(tank.width / 2 - 3, p.x))
            s.vel = (p - s.crown) / h
            s.crown = p
            s.up = simd_normalize(s.up + (cachedNormal() - s.up) * min(1, h * 2))
            // the mantle trails behind and up
            let md = simd_normalize(-forward * 0.9 + s.up * 0.45)
            s.mantleDir = simd_normalize(s.mantleDir + (md - s.mantleDir) * min(1, h * 2))
        case .wrap:
            guard let o = scene?.sleeveObstacles.first(where: { !$0.falling }) else { setMode(.crawl, dur: 60); goHome(); return }
            let f = albumFrame(o)
            // the corner it holds: near the top, on its side; it climbs the face over the first 4 s
            let corner = o.center + f.right * (s.wrapSide * o.half.x * 0.5) + f.up * (o.half.y - 4) + f.normal * (o.half.z + 2.4)
            let k = aqSmoothstep(0, 9, s.modeT)
            let base = s.wrapFrom + (corner - s.wrapFrom) * k
            // a slow shift of its grip while it sits there
            let sway = f.right * (0.6 * sin(simTimeF * 0.31)) + f.up * (0.4 * sin(simTimeF * 0.23))
            s.vel = (base + sway - s.crown) / h
            s.crown = base + sway
            s.up = simd_normalize(s.up + (f.normal - s.up) * min(1, h * 1.5))
            s.fwdOverride = simd_normalize(f.up - s.up * simd_dot(f.up, s.up) + SIMD3(0, 1e-4, 0))
            let md = simd_normalize(-f.up * 0.6 + f.normal * 0.8)
            s.mantleDir = simd_normalize(s.mantleDir + (md - s.mantleDir) * min(1, h * 1.5))
        case .fetch, .drop:
            let g = ground(s.crown.x, s.crown.z, from: s.crown.y + 2)
            s.crown.y += (g + 1.1 + 0.15 * breathe - s.crown.y) * min(1, h * 3)
            s.vel = .zero
            if s.mode == .fetch, s.propGoal >= 0, s.propGoal < props.count {
                let d = props[s.propGoal].pos - s.crown
                s.heading += angleDiff(atan2(-d.z, d.x), s.heading) * min(1, h * 2)
            }
            s.up = simd_normalize(s.up + (cachedNormal() - s.up) * min(1, h * 2))
            let md = simd_normalize(-forward * 0.8 + s.up * 0.62)
            s.mantleDir = simd_normalize(s.mantleDir + (md - s.mantleDir) * min(1, h * 1.2))
        case .sit, .touch:
            let g = ground(s.crown.x, s.crown.z, from: s.crown.y + 2)
            s.crown.y += (g + 1.1 + 0.15 * breathe - s.crown.y) * min(1, h * 3)
            s.vel = .zero
            if s.mode == .touch, let o = scene?.sleeveObstacles.first(where: { !$0.falling }) {
                let d = o.center - s.crown
                s.heading += angleDiff(atan2(-d.z, d.x), s.heading) * min(1, h * 1.2)
            }
            s.up = simd_normalize(s.up + (cachedNormal() - s.up) * min(1, h * 2))
            // sitting up: the mantle stands higher, rocking slowly
            let md = simd_normalize(-forward * 0.8 + s.up * 0.62 + right * 0.15 * sin(simTimeF * 0.3))
            s.mantleDir = simd_normalize(s.mantleDir + (md - s.mantleDir) * min(1, h * 1.2))
        case .jet:
            // mantle first, arms streamlined behind; the thrust fades
            s.vel *= exp(-h * 1.6)
            s.vel.y -= 3 * h
            moveFree()
            s.mantleDir = simd_normalize(s.mantleDir + (s.jetDir - s.mantleDir) * min(1, h * 10))
            s.up = simd_normalize(s.up + (SIMD3<Float>(0, 1, 0) - s.up) * min(1, h))
        case .parachute:
            // spread like a parachute, sink slowly
            s.vel *= exp(-h * 3)
            s.vel.y += (-3.2 - s.vel.y) * min(1, h * 2)
            moveFree()
            let md = simd_normalize(SIMD3<Float>(0, 1, 0) - forward * 0.2)
            s.mantleDir = simd_normalize(s.mantleDir + (md - s.mantleDir) * min(1, h * 2.5))
            s.up = simd_normalize(s.up + (SIMD3<Float>(0, 1, 0) - s.up) * min(1, h * 2))
        }
    }

    var simTimeF: Float { Float(simTime.truncatingRemainder(dividingBy: 10000)) }

    func moveFree() {
        var p = s.crown + s.vel * h
        let g = ground(p.x, p.z, from: p.y + 2)
        if p.y < g + 1.2 { p.y = g + 1.2; s.vel.y = max(0, s.vel.y) }
        if sdf(p) < 1.5 { let n = sdfGrad(p); p += n * (1.5 - sdf(p)); s.vel -= n * min(0, simd_dot(s.vel, n)) }
        p.y = min(p.y, tank.waterline - 4)
        p.z = min(p.z, -2.5); p.z = max(p.z, -tank.depth + 3)
        p.x = max(-tank.width / 2 + 3, min(tank.width / 2 - 3, p.x))
        s.crown = p
    }

    /// The surface normal under the crown, refreshed every sixth step (it costs a dozen ground probes).
    func cachedNormal() -> SIMD3<Float> {
        if s.stepN % 6 == 0 || s.normalCache == nil { s.normalCache = surfaceNormal(s.crown) }
        return s.normalCache!
    }

    func surfaceNormal(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 2.5
        let hx = ground(p.x + e, p.z, from: p.y + 3) - ground(p.x - e, p.z, from: p.y + 3)
        let hz = ground(p.x, p.z + e, from: p.y + 3) - ground(p.x, p.z - e, from: p.y + 3)
        var n = simd_normalize(SIMD3(-hx / (2 * e), 1, -hz / (2 * e)))
        // never more than about 35 degrees off up (it crawls, it does not climb walls)
        if n.y < 0.82 { n = simd_normalize(SIMD3(n.x, 0, n.z) * 0.57 + SIMD3(0, 0.82, 0)) }
        return n
    }

    func angleDiff(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }

    // MARK: Arms

    /// Front arms are the two pairs nearest the way it is going.
    func isFront(_ a: Int) -> Bool { a == 0 || a == 7 || a == 1 || a == 6 }

    func setArmTasksForMode() {
        for a in 0..<8 {
            var arm = s.arms[a]
            arm.anchor = nil
            arm.taskT = rng.range(0, 1.2)
            switch s.mode {
            case .den: arm.task = .tuck
            case .peek: arm.task = (a == 0 || a == 7) ? .explore : .tuck
            case .crawl, .flee: arm.task = isFront(a) ? .reach : .trail
            case .sit: arm.task = (a == 0 || a == 6) ? .explore : .lie
            case .touch, .fetch, .drop: arm.task = .lie
            case .wrap: arm.task = .lie
            case .jet: arm.task = .bundle
            case .parachute: arm.task = .umbrella
            }
            s.arms[a] = arm
        }
        if s.mode == .den {
            // one arm tip stays out at the mouth, curling
            let a = Int(rng.range(0, 7.99))
            s.arms[a].task = .explore
        }
        s.touchTarget = nil
        if s.mode == .touch {
            // the front arm nearer the album reaches out to it
            s.touchArm = rng.unit() < 0.5 ? 0 : 7
            s.arms[s.touchArm].task = .touch
        }
        if s.mode == .fetch, s.propGoal >= 0, s.propGoal < props.count {
            // the front arm reaches for the shell and curls round it
            s.touchArm = 0
            s.touchTarget = props[s.propGoal].pos
            s.arms[0].task = .touch
        }
        if s.mode == .wrap {
            // the front arms go over the top edge and down the back; the rest spread over the face
            for a in [0, 7, 1] { s.arms[a].task = .drape }
        }
        if s.mode == .crawl || s.mode == .flee {
            // stagger the front arms' reach cycles
            for (k, a) in [0, 6, 7, 1].enumerated() { s.arms[a].taskT = Float(k) * 0.35 }
        }
    }

    /// Target pose of arm a (one point per chain point) and per-point stiffness (1/s).
    func armTarget(_ a: Int, _ arm: inout Arm) -> (targets: [SIMD3<Float>], k: [Float], weight: Float, collide: Bool) {
        let N = AquariumOctopus.N
        let root = rootWorld(a)
        let o = outward(a)
        let up = s.up
        let side = simd_normalize(simd_cross(up, o))
        let t = simTimeF
        var tg = [SIMD3<Float>](repeating: root, count: N)
        var k = [Float](repeating: 3, count: N)
        var weight: Float = 9          // cm/s^2 down: lying arms settle onto what is under them
        var collide = true
        /// A planar curve from the root along `dir` lifted by `lift`, curling ventrally (toward -up then back) from
        /// `cs` (fraction) by `curl` turns, waving sideways.
        func curve(dir: SIMD3<Float>, lift: Float, curl: Float, cs: Float, wave: Float, reach: Float) -> [SIMD3<Float>] {
            var pts = [root]
            var d = simd_normalize(dir + up * lift)
            var p = root
            let ax0 = simd_normalize(simd_cross(d, up) + SIMD3(1e-5, 0, 0))
            for i in 1..<N {
                let f = Float(i) / Float(N - 1)
                // ventral curl: rotate about the arm's side axis, growing toward the tip
                let kc = curl * 2 * .pi / Float(N - 1) * aqSmoothstep(cs, 1, f) * 1.5 * (0.6 + 0.4 * f)
                d = simd_quatf(angle: -kc, axis: ax0).act(d)
                // the travelling wave: a lateral bend running out along the arm
                let w = wave * (sin(f * 5.5 - t * 1.7 + arm.phase * 6.28) + 0.6 * sin(f * 2.3 - t * 0.53 + arm.phase * 3.1)) * (0.3 + f)
                let dw = simd_quatf(angle: w * 0.22, axis: up).act(d)
                p += dw * arm.segLen(i) * reach
                pts.append(p)
            }
            return pts
        }
        switch arm.task {
        case .lie:
            // spread on the surface, the tip curled a little and slowly curling and uncurling
            arm.curlTarget = 0.45 + 0.4 * sin(t * 0.21 + arm.phase * 5)
            let dir = simd_normalize(o + side * 0.45 * sin(t * 0.13 + arm.phase * 3))
            tg = curve(dir: dir, lift: s.mode == .wrap ? 0.02 : -0.25, curl: arm.curl, cs: 0.45, wave: 0.8, reach: (s.mode == .wrap ? 0.58 : 0.72) + 0.12 * sin(t * 0.17 + arm.phase * 2))
            k = (0..<N).map { 1.6 * (1 - 0.6 * Float($0) / Float(N - 1)) }
        case .trail:
            // the back arms trail behind on the sand and gather
            let back = simd_normalize(o * 0.7 - forward * 0.7)
            arm.curlTarget = 0.55 + 0.35 * sin(t * 0.8 + arm.phase * 4)
            tg = curve(dir: back, lift: -0.3, curl: arm.curl, cs: 0.35, wave: 1.3, reach: 0.6)
            k = (0..<N).map { 1.8 * (1 - 0.5 * Float($0) / Float(N - 1)) }
        case .reach, .planted:
            // the crawl: reach forward and out, plant the outer half, pull, let go when the root passes the anchor
            arm.taskT += h
            if arm.task == .reach {
                let fwd = simd_normalize(forward * 1.1 + o * 0.7)
                let ph = min(1, arm.taskT / 0.75)
                // the arm unrolls forward: lifted and curled at first, flattening out onto the surface
                tg = curve(dir: fwd, lift: 0.55 - 0.85 * ph, curl: 0.55 * (1 - ph) + 0.08, cs: 0.5, wave: 0.3, reach: 0.65 + 0.33 * ph)
                k = (0..<N).map { 3.5 + 3.0 * Float($0) / Float(N - 1) }
                weight = 3
                if arm.taskT > 0.75 {
                    // plant where the outer arm is now (on the surface under it)
                    let j = arm.anchorIdx
                    var p = arm.x[j]
                    p.y = ground(p.x, p.z, from: p.y + 2) + model.radius(j: j)
                    arm.anchor = p; arm.task = .planted; arm.taskT = 0
                }
            } else {
                tg = arm.x
                k = (0..<N).map { _ in 0.6 }
                if let an = arm.anchor {
                    let dr = simd_dot(an - root, forward)
                    if dr < 0.5 || simd_length(an - root) > arm.len * 0.95 || arm.taskT > 2.4 {
                        arm.anchor = nil; arm.task = .reach; arm.taskT = 0
                    }
                }
            }
        case .explore:
            // the tip lifts, feels about, coils and uncoils (in the den: one arm out of the mouth)
            let dirBase: SIMD3<Float> = s.mode == .den || s.mode == .peek ? simd_normalize(den.open + side * 0.4 * sin(t * 0.17 + arm.phase)) : simd_normalize(o + forward * 0.3)
            arm.curlTarget = 0.5 + 0.45 * sin(t * 0.37 + arm.phase * 4)
            let lift: Float = (s.mode == .sit ? 0.0 : 0.15) + 0.2 * sin(t * 0.29 + arm.phase * 2)
            tg = curve(dir: dirBase, lift: lift, curl: arm.curl, cs: 0.5, wave: 0.9, reach: s.mode == .den ? 0.75 : 0.9)
            k = (0..<N).map { 2.0 + 1.0 * Float($0) / Float(N - 1) }
            weight = 2
        case .coil:
            arm.curlTarget = 1.1
            tg = curve(dir: o, lift: -0.1, curl: arm.curl, cs: 0.35, wave: 0.2, reach: 0.9)
            k = (0..<N).map { _ in 2 }
        case .touch:
            // reach to the album's face and feel along it with the tip
            arm.taskT += h
            var target = root + forward * 10
            if let tt = s.touchTarget {
                target = tt + SIMD3(0, 0.6, 0)
            } else if let ob = scene?.sleeveObstacles.first(where: { !$0.falling }) {
                // the nearest point of the board to the root, a little above the sand
                var q = ob.orientation.inverse.act(root + SIMD3(0, 3, 0) - ob.center)
                q = simd_clamp(q, -ob.half, ob.half)
                target = ob.center + ob.orientation.act(q)
                target.y += 2 * sin(t * 0.6)
            }
            let toT = target - root
            let dist = simd_length(toT)
            arm.curlTarget = dist < arm.len * 0.8 ? 0.15 + 0.25 * (0.5 + 0.5 * sin(t * 0.9)) : 0.05
            tg = curve(dir: toT / max(dist, 0.01), lift: 0.05, curl: arm.curl, cs: 0.8, wave: 0.35, reach: min(1, dist / arm.len * 1.05))
            k = (0..<N).map { 2.5 + 2.0 * Float($0) / Float(N - 1) }
            weight = 1
        case .drape:
            // over the album's top edge: up the face, over the edge, down the back (the box keeps it on the board)
            if s.modeT > 9, let ob = scene?.sleeveObstacles.first(where: { !$0.falling }) {
                let f = albumFrame(ob)
                let lat = simd_dot(o, f.right) * 3
                let edge = ob.center + f.right * (simd_dot(root - ob.center, f.right) + lat) + f.up * (ob.half.y + 0.4)
                let toEdge = simd_length(edge - root)
                for i in 0..<N {
                    let d = OctopusModel.fracs[i] * arm.len * 0.95
                    tg[i] = d < toEdge ? root + (edge - root) * (d / max(toEdge, 0.01)) + f.normal * 0.3
                                       : edge - f.normal * (d - toEdge) * 0.4 - f.up * (d - toEdge) * 0.9
                }
                k = (0..<N).map { 2.0 + 1.5 * Float($0) / Float(N - 1) }
            } else {
                // still climbing: spread on the face like the others
                tg = curve(dir: o, lift: 0.02, curl: 0.4, cs: 0.5, wave: 0.6, reach: 0.6)
            }
            weight = 4
        case .bundle:
            // jetting: all arms together behind the head, streamlined
            let back = -s.jetDir
            for i in 0..<N {
                let f = Float(i) / Float(N - 1)
                tg[i] = s.crown + back * (0.6 + OctopusModel.fracs[i] * arm.len * 0.92) + o * 0.5 * (1 - f) * 0.8
            }
            k = (0..<N).map { _ in 9 }
            weight = 0
        case .umbrella:
            // the parachute: arms spread wide and a little up, the web stretched, tips curled under
            // spread wide, angled down like the ribs of an umbrella, tips curling in, gently pulsing
            let pulse = 0.12 * sin(t * 2.4)
            tg = curve(dir: o, lift: -0.45 + pulse, curl: 0.45, cs: 0.55, wave: 0.35, reach: 0.9)
            k = (0..<N).map { _ in 3.0 }
            weight = 0
        case .tuck:
            // in the den: arms folded back inside (hidden by the rock)
            let inward = simd_normalize(-den.open * 0.9 + o * 0.5)
            tg = curve(dir: inward, lift: 0.0, curl: 0.5, cs: 0.4, wave: 0.2, reach: 0.55)
            k = (0..<N).map { _ in 1.5 }
            weight = 0
            collide = false
        }
        // while it climbs the album the arms keep up with the body (they would otherwise trail far below it)
        if s.mode == .wrap && s.modeT < 10 { k = k.map { $0 * 4 } }
        arm.curl += (arm.curlTarget - arm.curl) * min(1, h * 1.2)
        // a slow roll of the outer arm in the relaxed tasks (lying, exploring, coiling, in the den)
        let twistT: Float = [.lie, .explore, .coil, .tuck, .trail].contains(arm.task) ? 1.9 * sin(t * 0.13 + arm.phase * 4.1) : 0
        arm.twist += (twistT - arm.twist) * min(1, h * 0.8)
        return (tg, k, weight, collide)
    }

    func stepArms(_ ctx: AquariumContext) {
        let N = AquariumOctopus.N
        let sleeves = scene?.sleeveObstacles ?? []
        let flowK = ctx.flow
        for a in 0..<8 {
            var arm = s.arms[a]
            let (tg, k, weight, collide) = armTarget(a, &arm)
            let root = rootWorld(a)
            // verlet with water drag, weight and the current
            let fl = flowK.flow(at: arm.x[N / 2], time: simTime) * 0.15 * h
            for i in 1..<N {
                let v = (arm.x[i] - arm.xp[i]) * 0.86
                arm.xp[i] = arm.x[i]
                var p = arm.x[i] + v + fl
                // weight: down, or into the surface it clings to (the album's face)
                p -= (s.mode == .wrap ? s.up : SIMD3<Float>(0, 1, 0)) * (weight * h * h * 6)
                p += (tg[i] - p) * (1 - exp(-k[i] * h))
                arm.x[i] = p
            }
            arm.x[0] = root; arm.xp[0] = root
            lengthPass(&arm, root: root)
            // a light smoothing pass (no kinks where the tip curls hard)
            for i in 2..<(N - 1) where arm.anchor == nil || abs(i - arm.anchorIdx) > 1 {
                let m = (arm.x[i - 1] + arm.x[i + 1]) * 0.5
                arm.x[i] += (m - arm.x[i]) * 0.3
            }
            lengthPass(&arm, root: root)
            arm.collide = collide
            s.arms[a] = arm
        }
        // arms keep off each other (and the head)
        for a in 0..<8 {
            for b in (a + 1)..<8 {
                for i in 2..<N {
                    let pa = s.arms[a].x[i]
                    for j in 2..<N {
                        let d = s.arms[b].x[j] - pa
                        let rr = model.radius(j: i) + model.radius(j: j) + 0.05
                        let l2 = simd_length_squared(d)
                        if l2 < rr * rr, l2 > 1e-8 {
                            let l = l2.squareRoot()
                            let push = d / l * (rr - l) * 0.35
                            s.arms[a].x[i] -= push; s.arms[b].x[j] += push
                        }
                    }
                }
            }
        }
        let head = s.crown + s.up * 1.3
        for a in 0..<8 {
            for i in 3..<N {
                let d = s.arms[a].x[i] - head
                let l = simd_length(d)
                if l < 1.7, l > 1e-4 { s.arms[a].x[i] += d / l * (1.7 - l) }
            }
            // the segments are rigid in the skin: end on exact lengths, in order from the root, then out of the
            // surfaces once more (lengths change by a hair; nothing ends inside stone, the bed or the album)
            var arm = s.arms[a]
            collideArm(&arm, sleeves: sleeves)
            lengthPass(&arm, root: rootWorld(a))
            collideArm(&arm, sleeves: sleeves)
            s.arms[a] = arm
        }
    }

    /// Surfaces: sand and stone (with the arm's radius), the glass, the album.
    func collideArm(_ arm: inout Arm, sleeves: [AquariumMovingObstacle]) {
        let N = AquariumOctopus.N
        let collide = arm.collide
            for i in 1..<N {
                let r = model.radius(j: i)
                var p = arm.x[i]
                let sy = sand(p.x, p.z) + r * 0.9
                if p.y < sy { p.y = sy; dampOnSurface(&arm, i, &p) }
                if collide {
                    let d = sdf(p)
                    if d < r {
                        let n = sdfGrad(p)
                        p += n * min(0.6, r - d)
                        dampOnSurface(&arm, i, &p)
                    }
                    for o in sleeves {
                        var dd = o.distance(to: p)
                        // clinging to the album: an arm (not one draped over the top) that ended up behind the board
                        // comes round to the front (it is hidden there, so the move is not seen)
                        if s.mode == .wrap && arm.task != .drape {
                            var q = o.orientation.inverse.act(p - o.center)
                            let front: Float = o.orientation.act(SIMD3<Float>(0, 0, 1)).z >= 0 ? 1 : -1
                            if q.z * front < 0 && abs(q.x) < o.half.x + 2 && abs(q.y) < o.half.y + 2 {
                                q.z = front * (o.half.z + r + 0.35)
                                p = o.center + o.orientation.act(q)
                                arm.xp[i] = p
                                dd = o.distance(to: p)
                            }
                        }
                        if dd < 0 {
                            // inside the board: always out through the face toward the front glass (never out the
                            // back, where the arm would vanish behind the cover)
                            var q = o.orientation.inverse.act(p - o.center)
                            let front: Float = o.orientation.act(SIMD3<Float>(0, 0, 1)).z >= 0 ? 1 : -1
                            q.z = front * (o.half.z + r + 0.35)
                            p = o.center + o.orientation.act(q)
                        } else if dd < r + 0.35 {
                            let e: Float = 0.3
                            let g = SIMD3<Float>(o.distance(to: p + SIMD3(e, 0, 0)) - o.distance(to: p - SIMD3(e, 0, 0)),
                                                 o.distance(to: p + SIMD3(0, e, 0)) - o.distance(to: p - SIMD3(0, e, 0)),
                                                 o.distance(to: p + SIMD3(0, 0, e)) - o.distance(to: p - SIMD3(0, 0, e)))
                            p += norm(g) * (r + 0.35 - dd)
                        }
                    }
                }
                p.z = min(p.z, -r - 0.15)
                p.z = max(p.z, -tank.depth + r + 0.15)
                p.x = max(-tank.width / 2 + r + 0.15, min(tank.width / 2 - r - 0.15, p.x))
                p.y = min(p.y, tank.waterline - 1)
                arm.x[i] = p
            }
    }

    /// Hold every segment to its length from the root outward; a planted arm is solved from both ends (FABRIK).
    func lengthPass(_ arm: inout Arm, root: SIMD3<Float>) {
        let N = AquariumOctopus.N
        arm.x[0] = root
        if let an = arm.anchor {
            let j = arm.anchorIdx
            for _ in 0..<4 {
                arm.x[j] = an
                for i in stride(from: j - 1, through: 0, by: -1) { arm.x[i] = arm.x[i + 1] + norm(arm.x[i] - arm.x[i + 1]) * arm.segLen(i + 1) }
                arm.x[0] = root
                for i in 1...j { arm.x[i] = arm.x[i - 1] + norm(arm.x[i] - arm.x[i - 1]) * arm.segLen(i) }
            }
            for i in (j + 1)..<N { arm.x[i] = arm.x[i - 1] + norm(arm.x[i] - arm.x[i - 1]) * arm.segLen(i) }
            if simd_length(arm.x[j] - an) > 1.5 { arm.anchor = nil; arm.task = .reach; arm.taskT = 0; say("arm let go (out of reach)") }
        } else {
            for i in 1..<N { arm.x[i] = arm.x[i - 1] + norm(arm.x[i] - arm.x[i - 1]) * arm.segLen(i) }
        }
    }

    /// Suckers grip: a point touching a surface keeps most of its place (friction).
    func dampOnSurface(_ arm: inout Arm, _ i: Int, _ p: inout SIMD3<Float>) {
        arm.xp[i] = simd_mix(arm.xp[i], p, SIMD3(repeating: 0.6))
    }

    @inline(__always) func norm(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let l = simd_length(v)
        return l > 1e-6 ? v / l : SIMD3(0, -1, 0)
    }

    // MARK: - Pose

    func apply() {
        let N = AquariumOctopus.N
        let B = bodyBasis
        let breathe = sin(s.breath)
        // crown and head
        let crownT = simd_float4x4(columns: (SIMD4(B.columns.0, 0), SIMD4(B.columns.1, 0), SIMD4(B.columns.2, 0), SIMD4(s.crown, 1)))
        bones[OctopusModel.crownBone].simdTransform = crownT
        bones[OctopusModel.headBone].simdTransform = crownT * simd_float4x4(octoTranslation: SIMD3(0, 1.25 + 0.04 * breathe, 0))
        // mantle: bind axis +y, now along mantleDir; swells with the breath (radially)
        let headTop = s.crown + B * SIMD3<Float>(0, 2.2, 0)
        let md = s.mantleDir
        let mFrame = creatureFrame(md, -forward + s.up * 0.01)      // x along the mantle, y toward the back
        let mBind = creatureFrame(SIMD3(0, 1, 0), SIMD3(-1, 0, 0))
        let R = mFrame * mBind.transpose
        let swell: Float = 1 + 0.10 * breathe
        // scale across the axis in the bind frame (x, z), along y: 1
        let S = simd_float3x3(diagonal: SIMD3(swell, 1 - 0.02 * breathe, swell))
        let RS = R * S
        let mantleBase = headTop - md * 0.15
        bones[OctopusModel.mantleBone].simdTransform = simd_float4x4(columns: (SIMD4(RS.columns.0, 0), SIMD4(RS.columns.1, 0), SIMD4(RS.columns.2, 0),
                                                                              SIMD4(mantleBase, 1)))
        // siphon: on the head's left side, pulsing with the breath
        let sp = 1 + 0.25 * max(0, -breathe)
        let sT = crownT * simd_float4x4(octoTranslation: OctopusModel.siphonPivot) * simd_float4x4(diagonal: SIMD4(sp, sp, sp, 1))
        bones[OctopusModel.siphonBone].simdTransform = sT
        // arms
        for a in 0..<8 {
            let arm = s.arms[a]
            var nPrev = s.up
            for i in 0..<N {
                let d = norm(arm.x[min(N - 1, i + 1)] - arm.x[max(0, i - 1)])
                // parallel transport of the dorsal direction, pulled gently back to the body's up
                var n = nPrev - d * simd_dot(nPrev, d)
                if simd_length(n) < 1e-3 { n = s.up - d * simd_dot(s.up, d) }
                n = norm(n)
                let upP = s.up - d * simd_dot(s.up, d)
                if simd_length(upP) > 0.2 && arm.task != .bundle { n = norm(n + norm(upP) * 0.08) }
                nPrev = n
                // the outer arm rolls (a curled tip shows its suckers); the roll is not carried down the chain
                let fr = OctopusModel.fracs[i]
                if arm.twist != 0 && fr > 0.35 {
                    n = simd_quatf(angle: arm.twist * pow((fr - 0.35) / 0.65, 1.4), axis: d).act(n)
                }
                let bind = model.armBind[a][i]
                let T = creatureBoneTransform(pivot: arm.x[i], bind: bind.frame, now: creatureFrame(d, n))
                bones[OctopusModel.armBone(a, i)].simdTransform = T
            }
        }
        // eyes: on the head bumps, the slit pupil level with the world whatever the head does, watching something
        let headT = bones[OctopusModel.headBone].simdTransform
        for (e, eye) in eyes.enumerated() {
            let bp = model.eyeBind[e]
            let p4 = headT * SIMD4(bp.pos - SIMD3(0, 1.25, 0), 1)
            let p = SIMD3(p4.x, p4.y, p4.z)
            var out = norm((headT * SIMD4(bp.out, 0)).xyz3)
            let toLook = norm(s.look - p)
            if simd_dot(toLook, out) > 0.2 { out = norm(out + toLook * 0.35) }
            var y = SIMD3<Float>(0, 1, 0) - out * out.y
            y = simd_length(y) < 1e-3 ? SIMD3(1, 0, 0) : norm(y)
            let x = simd_cross(y, out)
            eye.simdTransform = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(out, 0), SIMD4(p, 1)))
        }
        // what it watches: the album when it is out, the nearest fish-like thing it can find, else forward
        if let ob = scene?.sleeveObstacles.first, s.mode == .touch || s.mode == .sit || s.mode == .peek { s.look = ob.center }
        else { s.look = s.crown + forward * 20 + SIMD3(0, 6, 0) }
        // skin
        material.setValue(NSValue(scnVector4: SCNVector4(s.pale, s.mottle, s.papillae, simTimeF)), forKey: "aq_oskin")
        // while it clings to the album: the cover's colour (if published), blended in over 6 s
        var cov = SIMD4<Float>(s.wave, 0, 0, 0)
        if s.mode == .wrap, let sc = scene, let c = AquariumOctopus.coverColour?(sc) {
            s.coverBlend = min(1, s.coverBlend + 1.0 / 180)
            cov = SIMD4(s.wave, c.x, c.y, c.z) ; cov.x = s.wave
            material.setValue(NSNumber(value: s.coverBlend * 0.7), forKey: "aq_ocover")
        } else {
            s.coverBlend = max(0, s.coverBlend - 1.0 / 120)
            material.setValue(NSNumber(value: s.coverBlend * 0.7), forKey: "aq_ocover")
        }
        material.setValue(NSValue(scnVector4: SCNVector4(cov.x, cov.y, cov.z, cov.w)), forKey: "aq_owave")
        // props: where they lie, or tucked under the web while carried
        for i in props.indices {
            if props[i].held { props[i].pos = s.crown - s.up * 0.45 + forward * 0.5 }
            props[i].node.simdPosition = props[i].pos
        }
        eyeMaterial.setValue(NSValue(scnVector4: SCNVector4(s.pale, 0, 0, 0)), forKey: "aq_oskin")
    }

    /// The fish steer round it; it pushes the plants.
    func publish() {
        guard let sc = scene, s.mode != .den else { return }
        let c = s.crown + s.up * 2
        sc.animalObstacles.append(AquariumMovingObstacle(center: c, orientation: simd_quatf(angle: s.heading, axis: SIMD3(0, 1, 0)),
                                                         half: SIMD3(7, 3.5, 7), velocity: s.vel, falling: false, animal: true))
        sc.plantPushers.append(AquariumPlantPusher(position: c, radius: 9, velocity: s.vel))
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz3: SIMD3<Float> { SIMD3(x, y, z) }
}

extension simd_float4x4 {
    init(octoTranslation t: SIMD3<Float>) {
        self.init(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(t, 1)))
    }
}

// MARK: - Model

/// The octopus's skinned mesh in bind pose (cm): crown at the origin, forward +x, up +y; arms straight out on the
/// plane y = 0.3 at 45 degree spacing; the head above the crown; the mantle straight up from the head (the controller
/// tilts it back). Bones: crown, head, mantle, siphon, then 12 per arm.
final class OctopusModel {
    static let crownBone = 0, headBone = 1, mantleBone = 2, siphonBone = 3
    static func armBone(_ a: Int, _ i: Int) -> Int { 4 + a * AquariumOctopus.N + i }
    static let mantlePivot = SIMD3<Float>(0, 2.05, 0)
    static let siphonPivot = SIMD3<Float>(-0.2, 1.6, -1.2)
    let armLengths: [Float]
    var armBind: [[(pivot: SIMD3<Float>, frame: simd_float3x3)]] = []
    var eyeBind: [(pos: SIMD3<Float>, out: SIMD3<Float>)] = []
    var triangleCount = 0
    let rootR: Float = 1.0

    init(armLengths: [Float]) { self.armLengths = armLengths }

    /// Arm radius at chain point j (shared taper; arm lengths differ by a few percent).
    func radius(j: Int) -> Float { radius(f: OctopusModel.fracs[j]) }
    func radius(f: Float) -> Float { rootR * pow(1 - 0.93 * f, 1.35) + 0.028 }
    /// Where each chain point sits along the arm (0 root ... 1 tip): segments shorten toward the tip (about a third
    /// of the first one's length at the end), so the curling tip has the points it needs.
    static let fracs: [Float] = {
        let n = AquariumOctopus.N
        var w = [Float](repeating: 0, count: n)
        for i in 1..<n { w[i] = w[i - 1] + (1 - 0.68 * (Float(i) - 0.5) / Float(n - 1)) }
        return w.map { $0 / w[n - 1] }
    }()
    /// Length of segment i (from point i - 1 to i) as a fraction of the arm.
    static func segFrac(_ i: Int) -> Float { fracs[i] - fracs[i - 1] }

    func build(medium: AquariumMedium) -> (mesh: SCNNode, skeleton: SCNNode, bones: [SCNNode], eyes: [SCNNode], material: SCNMaterial, eyeMaterial: SCNMaterial) {
        let N = AquariumOctopus.N
        var m = CreatureMesh()
        _ = m.bone("crown", .zero)
        _ = m.bone("head", SIMD3(0, 1.25, 0))
        _ = m.bone("mantle", OctopusModel.mantlePivot)
        _ = m.bone("siphon", OctopusModel.siphonPivot)
        armBind = []
        for a in 0..<8 {
            let th = (Float(a) + 0.5) / 8 * 2 * .pi
            let o = SIMD3<Float>(cos(th), 0, sin(th))
            var binds: [(SIMD3<Float>, simd_float3x3)] = []
            for i in 0..<N {
                let p = o * (0.55 + armLengths[a] * OctopusModel.fracs[i]) + SIMD3(0, 0.3, 0)
                _ = m.bone("arm\(a).\(i)", p)
                binds.append((p, creatureFrame(o, SIMD3(0, 1, 0))))
            }
            armBind.append(binds.map { (pivot: $0.0, frame: $0.1) })
        }
        let white = SIMD4<Float>(1, 1, 1, 1)
        func setUV(from start: Int, _ f: (Int) -> SIMD2<Float>) { for v in start..<m.pos.count { let val = f(v); m.uv[v] = val } }

        // head: crown to the neck, eye level wide
        do {
            let start = m.pos.count
            let prof: [(Float, Float)] = [(-0.15, 0.5), (0.0, 1.0), (0.35, 1.4), (0.8, 1.55), (1.3, 1.5), (1.8, 1.32), (2.15, 1.18), (2.45, 0.9), (2.65, 0.4)]
            var rings = [CreatureMesh.Ring]()
            for (y, r) in prof {
                let wHead = aqSmoothstep(0.2, 0.9, y)
                rings.append(CreatureMesh.Ring(c: SIMD3(0.05, y, 0), side: SIMD3(0, 0, 1), up: SIMD3(1, 0, 0), rs: r, ru: r * 1.08,
                                               color: white, b0: OctopusModel.crownBone, b1: OctopusModel.headBone, w1: wHead, bumps: 0.05 * r))
            }
            m.tube(rings, sides: 18, capStart: true, capEnd: true)
            let total: Float = 2.65
            setUV(from: start) { v in SIMD2(max(0, (m.pos[v].y + 0.15) / total) * 0.35, m.uv[v].y) }
        }
        // eye bumps, raised on the sides
        eyeBind = []
        for sg: Float in [-1, 1] {
            let start = m.pos.count
            let c = SIMD3<Float>(0.45, 1.5, sg * 1.25)
            let out = simd_normalize(SIMD3<Float>(0.25, 0.35, sg))
            var rings = [CreatureMesh.Ring]()
            let sd = simd_normalize(simd_cross(out, SIMD3(0, 1, 0))), upv = simd_cross(sd, out)
            for (k, f) in [Float(-0.6), -0.3, 0, 0.3, 0.55].enumerated() {
                let r: Float = 0.62 * sqrt(max(0.05, 1 - f * f / 0.4))
                _ = k
                rings.append(CreatureMesh.Ring(c: c + out * f, side: sd, up: upv, rs: r, ru: r, color: white, b0: OctopusModel.headBone, b1: OctopusModel.headBone))
            }
            m.tube(rings, sides: 12)
            setUV(from: start) { v in SIMD2(0.12, m.uv[v].y) }
            eyeBind.append((c + out * 0.34, out))
            // a papilla "horn" over each eye (the supra-ocular cirrus)
            let hs = m.pos.count
            let hb = c + SIMD3<Float>(0, 0.5, 0) + out * 0.05
            let hd = simd_normalize(SIMD3<Float>(-0.2, 1, sg * 0.3))
            m.limb([hb, hb + hd * 0.25, hb + hd * 0.5], radii: [SIMD2(0.16, 0.16), SIMD2(0.09, 0.09), SIMD2(0.03, 0.03)], up: SIMD3(1, 0, 0),
                   color: { _ in white }, bones: { _ in (OctopusModel.headBone, OctopusModel.headBone, 0) }, sides: 6)
            setUV(from: hs) { v in SIMD2(0.13, m.uv[v].y) }
        }
        // siphon: a short tube on the left side under the mantle opening
        do {
            let start = m.pos.count
            let p0 = SIMD3<Float>(-0.4, 2.0, -0.9), p1 = OctopusModel.siphonPivot + SIMD3(0.1, -0.35, -0.55)
            m.limb([p0, (p0 + p1) / 2, p1], radii: [SIMD2(0.42, 0.42), SIMD2(0.32, 0.32), SIMD2(0.25, 0.25)], up: SIMD3(0, 1, 0),
                   color: { _ in white }, bones: { _ in (OctopusModel.siphonBone, OctopusModel.siphonBone, 0) }, sides: 10)
            setUV(from: start) { v in SIMD2(0.3, m.uv[v].y) }
        }
        // mantle: an egg up from the head, widest past half, a rounded end
        do {
            let start = m.pos.count
            let ML: Float = 7
            var rings = [CreatureMesh.Ring]()
            let nr = 16
            for i in 0...nr {
                let f = Float(i) / Float(nr)
                let y = OctopusModel.mantlePivot.y + f * ML
                var r: Float
                if f < 0.6 { r = 1.15 + (2.35 - 1.15) * sin(f / 0.6 * .pi / 2) } else { r = 2.35 * sqrt(max(0.0, 1 - pow((f - 0.6) / 0.4, 2))) }
                r = max(r, 0.05)
                // soft and a little saggy: the tip droops toward the belly, the section is wider than deep and
                // flatter underneath, the surface lumpy (real displacement, not shading)
                let sag = 0.45 * pow(f, 2.2)
                rings.append(CreatureMesh.Ring(c: SIMD3(-0.1 * f + sag, y, 0.12 * sin(f * 3.1)), side: SIMD3(0, 0, 1), up: SIMD3(-1, 0, 0), rs: r * 1.04, ru: r * 0.86,
                                               color: white, b0: OctopusModel.mantleBone, b1: OctopusModel.mantleBone, flatBelow: 0.3, bumps: 0.09 * r))
            }
            m.tube(rings, sides: AquariumSoftBodies.full ? 24 : 14, capStart: false, capEnd: true, seed: 0x0C70)
            setUV(from: start) { v in SIMD2(0.35 + 0.65 * (m.pos[v].y - OctopusModel.mantlePivot.y) / ML, m.uv[v].y) }
        }
        // arms: 23 rings each (one at every chain point, one between, blended), flattened below
        for a in 0..<8 {
            let start = m.pos.count
            let th = (Float(a) + 0.5) / 8 * 2 * .pi
            let o = SIMD3<Float>(cos(th), 0, sin(th))
            let side = simd_normalize(simd_cross(o, SIMD3(0, 1, 0)))
            var rings = [CreatureMesh.Ring]()
            let nR = 3 * (N - 1) + 1
            for j in 0..<nR {
                let fi = Float(j) / 3
                let i0 = Int(fi), w = fi - Float(i0)
                let f = OctopusModel.fracs[i0] + (OctopusModel.fracs[min(N - 1, i0 + 1)] - OctopusModel.fracs[i0]) * w
                let c = o * (0.55 + armLengths[a] * f) + SIMD3(0, 0.3, 0)
                let r = radius(f: f)
                let ao = 0.8 + 0.2 * aqSmoothstep(0, 0.2, f)
                rings.append(CreatureMesh.Ring(c: c, side: side, up: SIMD3(0, 1, 0), rs: r, ru: r * 0.9,
                                               color: SIMD4(ao, ao, ao, 1), b0: OctopusModel.armBone(a, i0), b1: OctopusModel.armBone(a, min(N - 1, i0 + 1)),
                                               w1: w, flatBelow: 0.35))
            }
            m.tube(rings, sides: AquariumSoftBodies.full ? 14 : 8, capStart: false, capEnd: true)
            let L = armLengths[a]
            setUV(from: start) { v in
                let f = max(0, min(1, (simd_length(SIMD2(m.pos[v].x, m.pos[v].z)) - 0.55) / L))
                return SIMD2(f, 20 + Float(a) * 10 + m.uv[v].y)
            }
        }
        // the web between neighbouring arms, over the first third
        for a in 0..<8 where ProcessInfo.processInfo.environment["AQ_OCTO_NOWEB"] == nil {
            let b = (a + 1) % 8
            let start = m.pos.count
            let nW = 3
            var base = [SIMD3<Float>](), tip = [SIMD3<Float>]()
            for i in 0..<nW {
                base.append(armBind[a][i].pivot); tip.append(armBind[b][i].pivot)
            }
            m.membrane(base: base, tip: tip, normal: SIMD3(0, 1, 0), color: { _, _ in white },
                       bones: { i, f in (OctopusModel.armBone(a, i), OctopusModel.armBone(b, i), f) }, steps: 4)
            setUV(from: start) { v in SIMD2(0.0, 10 + m.uv[v].y * 0.99) }
        }
        triangleCount = m.triangleCount

        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        mat.roughness.contents = NSNumber(value: 0.5)
        mat.metalness.contents = NSNumber(value: 0)
        mat.clearCoat.contents = NSNumber(value: 0.1)
        mat.clearCoatRoughness.contents = NSNumber(value: 0.45)   // wet but soft: a broad sheen, not a plastic highlight
        mat.isDoubleSided = true
        medium.apply(to: mat, fragment: AQOctopusShaders.fragment, extra: [.surface: AQOctopusShaders.surface])
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0.3, 0.3, 0)), forKey: "aq_oskin")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_owave")
        mat.setValue(NSNumber(value: 0), forKey: "aq_ocover")
        let built = m.build(material: mat, name: "octopus")

        // the eyes
        let em = SCNMaterial()
        em.lightingModel = .physicallyBased
        em.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        em.roughness.contents = NSNumber(value: 0.2)
        em.metalness.contents = NSNumber(value: 0)
        em.clearCoat.contents = NSNumber(value: 0.8)
        em.clearCoatRoughness.contents = NSNumber(value: 0.08)
        medium.apply(to: em, extra: [.surface: AQOctopusShaders.eyeSurface])
        em.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_oskin")
        let eg = OctopusModel.eyeGeometry(r: 0.36)
        triangleCount += 2 * eg.1
        var eyes = [SCNNode]()
        for i in 0..<2 {
            let g = eg.0.copy() as! SCNGeometry
            g.materials = [em]
            let n = SCNNode(geometry: g)
            n.name = "octopus.eye\(i)"
            eyes.append(n)
        }
        return (built.node, built.skeleton, built.bones, eyes, mat, em)
    }

    /// A sphere whose texcoord is the position over the front (+z) half (x, y in -1...1), colour r = 1 on the front.
    static func eyeGeometry(r: Float) -> (SCNGeometry, Int) {
        var pos = [SCNVector3](), nrm = [SCNVector3](), uv = [CGPoint](), col = [SIMD4<Float>]()
        var idx = [UInt32]()
        let nu = 18, nv = 12
        for j in 0...nv {
            let v = Float(j) / Float(nv) * .pi
            for i in 0...nu {
                let u = Float(i) / Float(nu) * 2 * .pi
                let n = SIMD3<Float>(sin(v) * cos(u), cos(v), sin(v) * sin(u))
                // the front is +z
                pos.append(SCNVector3(n * r)); nrm.append(SCNVector3(n))
                uv.append(CGPoint(x: CGFloat(n.x), y: CGFloat(n.y)))
                col.append(SIMD4(n.z > 0 ? 1 : 0, 1, 1, 1))
            }
        }
        let rs = UInt32(nu + 1)
        for j in 0..<UInt32(nv) { for i in 0..<UInt32(nu) {
            let a = j * rs + i, b = a + 1, c = a + rs, d = c + 1
            idx += [a, b, c, b, d, c]
        } }
        let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: col.count, usesFloatComponents: true,
                                   componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm), SCNGeometrySource(textureCoordinates: uv), cs],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        return (g, idx.count / 3)
    }
}

enum AQOctopusShaders {
    /// Skin. texcoord0 = (along 0..1, part * 10 + around): part 0 head and mantle (along 0 crown ... 1 mantle tip),
    /// 1 web, 2 + a arm a (around 0.75 is the underside). aq_oskin = (pale, mottle, papillae, time); aq_owave.x =
    /// passing dark waves.
    static let surface = """
    float oc_h21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    float oc_vn(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(oc_h21(i), oc_h21(i + float2(1.0, 0.0)), f.x), mix(oc_h21(i + float2(0.0, 1.0)), oc_h21(i + float2(1.0, 1.0)), f.x), f.y);
    }

    #pragma arguments
    float4 aq_oskin;
    float4 aq_owave;
    float aq_ocover;

    #pragma body
    float2 ocUV = _surface.diffuseTexcoord;
    float ocPart = floor(ocUV.y / 10.0 + 0.001);
    float ocA = ocUV.y - ocPart * 10.0;
    float ocF = ocUV.x;
    float ocAO = _surface.diffuse.r;
    float ocPale = aq_oskin.x, ocMot = aq_oskin.y, ocPap = aq_oskin.z, ocT = aq_oskin.w;
    // colours: settled deep red-orange, the paler orange of the arms' sides, alarmed pale cream-pink
    float3 ocDeep = float3(0.15, 0.010, 0.005);
    float3 ocOr = float3(0.40, 0.045, 0.010);
    float3 ocPaleC = float3(0.72, 0.42, 0.30);
    float2 ocP;     // a 2D skin coordinate for the patterns (cm-ish)
    float ocVent = 0.0;
    if (ocPart >= 2.0) {
        float ocArm = ocPart - 2.0;
        ocP = float2(ocA * 3.2 + ocArm * 7.3, ocF * 17.0);   // roughly cm round and along (no streaks)
        // the underside (around 0.75) is paler
        float ocDA = abs(ocA - 0.75);
        ocVent = smoothstep(0.24, 0.12, ocDA);
    } else if (ocPart >= 1.0) {
        ocP = float2(ocA * 8.0 + 50.0, ocF * 4.0);
    } else {
        ocP = float2(ocA * 14.0, ocF * 11.0);
    }
    // the pattern drifts slowly (chromatophores never hold still)
    float2 ocDr = float2(ocT * 0.035, ocT * -0.02);
    float ocN1 = oc_vn(ocP * 0.35 + ocDr);
    float ocN2 = oc_vn(ocP * 0.8 + 17.0 - ocDr * 1.7);
    float3 ocC = mix(ocOr, ocDeep, 0.5 + 0.7 * (ocN1 - 0.5));
    // reticulation: a network of dark lines between paler patches (the noise's level set), always faintly there
    float ocRet = smoothstep(0.09, 0.0, abs(ocN2 - 0.5));
    ocC = mix(ocC, ocDeep * 0.45, ocRet * (0.35 + 0.55 * ocMot));
    // patches inside the network go paler when it mottles
    ocC = mix(ocC, mix(ocOr, ocPaleC, 0.45), smoothstep(0.62, 0.8, ocN2) * ocMot * 0.6);
    // scattered pale spots (a red octopus's white spots), a few per cm2, stronger when mottled
    // pale blotches in irregular clusters: a coarse mask that decides where they gather, times finer noise for the
    // blotches themselves, plus a few small specks
    float ocClu = smoothstep(0.45, 0.75, oc_vn(ocP * 0.22 + 31.0 + ocDr * 0.5));
    float ocBl = smoothstep(0.66, 0.8, oc_vn(ocP * 2.2 + 7.0)) * ocClu;
    float ocSk = smoothstep(0.86, 0.93, oc_vn(ocP * 4.1 + 3.0)) * (0.4 + 0.6 * ocClu);
    ocC = mix(ocC, ocPaleC * 1.05, clamp(ocBl * (0.35 + 0.5 * ocMot) + ocSk * 0.35, 0.0, 0.85));
    // passing clouds: dark bands drifting over the mantle and arms
    float ocW = smoothstep(0.55, 1.0, sin(ocP.y * 0.45 + ocP.x * 0.2 - ocT * 2.4));
    ocC *= 1.0 - 0.45 * ocW * aq_owave.x;
    // paler underneath, paler when alarmed (chromatophores closing)
    ocC = mix(ocC, mix(ocPaleC, float3(0.95, 0.80, 0.72), 0.5), ocVent * 0.7);
    ocC = mix(ocC, ocPaleC, ocPale * 0.85);
    // papillae: little raised bumps with pale tips
    float2 ocG = ocP * 1.6;
    float2 ocCell = floor(ocG);
    float ocHs = oc_h21(ocCell + 3.7);
    float2 ocOff = fract(ocG) - 0.5 - (float2(fract(ocHs * 7.1), fract(ocHs * 13.7)) - 0.5) * 0.4;
    float ocBump = smoothstep(0.42, 0.0, length(ocOff)) * step(0.45, ocHs) * ocPap * (1.0 - ocVent);
    ocC = mix(ocC, ocPaleC * 0.9, ocBump * 0.3);
    float3 ocN = normalize(_surface.normal);
    float3 ocT1 = normalize(cross(ocN, float3(0.0, 1.0, 0.1)));
    float3 ocT2 = cross(ocN, ocT1);
    // fine skin texture: small bumps everywhere (a procedural normal map from the noise's slope)
    float ocE = 0.08;
    float2 ocQ = ocP * 6.0;
    float ocH0 = oc_vn(ocQ), ocHx = oc_vn(ocQ + float2(ocE, 0.0)), ocHy = oc_vn(ocQ + float2(0.0, ocE));
    ocN = normalize(ocN - (ocT1 * (ocHx - ocH0) + ocT2 * (ocHy - ocH0)) / ocE * 0.06);
    // papillae: shaded as small domes (bent normal, a dark ring at the foot)
    ocN = normalize(ocN + (ocT1 * ocOff.x + ocT2 * ocOff.y) * ocBump * 1.1);
    ocC *= 1.0 - 0.08 * smoothstep(0.3, 0.42, length(ocOff)) * smoothstep(0.5, 0.42, length(ocOff)) * step(0.45, ocHs) * ocPap;
    // suckers: two staggered rows under every arm, sized with the arm
    if (ocPart >= 2.0) {
        float ocX = (ocA - 0.75) * 6.2832;                 // across the underside, in arm radii
        float ocW2 = -log(max(0.05, 1.0 - 0.9 * ocF)) * 24.0;   // sucker index along the arm (spacing ~ radius)
        float ocRow = ocX > 0.0 ? 0.5 : 0.0;
        float ocV = fract(ocW2 + ocRow) - 0.5;
        float ocU = abs(ocX) - 0.58;
        float ocD = length(float2(ocU, ocV * 1.05));
        float ocS = smoothstep(0.46, 0.36, ocD) * step(abs(ocX), 1.35) * step(0.015, ocF);
        float ocCup = smoothstep(0.22, 0.14, ocD);
        float3 ocSuck = mix(float3(1.0, 0.88, 0.80), float3(0.70, 0.40, 0.34), ocCup * 0.85);
        ocC = mix(ocC, ocSuck, ocS);
        // the sucker's dome catches the light: bend the normal out from its centre
        ocN = normalize(ocN + (ocT1 * ocU + ocT2 * ocV) * ocS * (1.0 - ocCup) * 1.6);
        ocC *= 1.0 - 0.25 * smoothstep(0.31, 0.40, ocD) * smoothstep(0.48, 0.40, ocD) * step(abs(ocX), 1.2);
    }
    // the web between the arm bases: thinner, paler skin
    if (ocPart >= 1.0 && ocPart < 2.0) { ocC *= 0.92; }
    // camouflage on the album: toward the cover's colour (keeping the mottle's light and dark)
    float ocL = dot(ocC, float3(0.3, 0.5, 0.2));
    ocC = mix(ocC, aq_owave.yzw * (0.6 + 1.6 * ocL), aq_ocover * (1.0 - ocVent * 0.5));
    ocC *= ocAO;
    _surface.diffuse.rgb = ocC;
    _surface.clearCoatNormal = normalize(_surface.normal);
    _surface.normal = ocN;
    _surface.roughness = 0.62;
    // the skin scatters a little red light (it is not plastic)
    float ocNV = abs(dot(ocN, normalize(_surface.view)));
    _surface.emission.rgb += ocC * (0.03 + 0.10 * pow(max(0.0, 1.0 - ocNV), 2.0)) * float3(1.0, 0.4, 0.3);
    """

    static let fragment = AQShaders.mediumFragment

    /// The eye: gold iris with fine radial lines, the horizontal slit pupil (the node keeps it level), the skin of
    /// the bump round it.
    static let eyeSurface = """
    #pragma arguments
    float4 aq_oskin;

    #pragma body
    float2 eyE = _surface.diffuseTexcoord;
    float eyFront = _surface.diffuse.r;
    float eyR = length(eyE);
    float3 eySkin = mix(float3(0.62, 0.20, 0.07), float3(0.86, 0.62, 0.50), aq_oskin.x);
    float eyIris = smoothstep(0.93, 0.86, eyR) * eyFront;
    float eyAng = atan2(eyE.y, eyE.x);
    float3 eyIrisC = mix(float3(0.30, 0.17, 0.05), float3(0.72, 0.50, 0.18), 0.5 + 0.3 * sin(eyAng * 37.0) + 0.25 * eyR);
    float3 eyC = mix(eySkin, eyIrisC, eyIris);
    float eyPupil = smoothstep(1.0, 0.78, length(float2(eyE.x / 0.7, eyE.y / 0.2))) * eyFront;
    eyC = mix(eyC, float3(0.01, 0.008, 0.006), eyPupil);
    _surface.diffuse.rgb = eyC;
    _surface.roughness = mix(0.6, 0.15, eyIris);
    """
}


/// The octopus's props: a small conch shell (a spiral cone with a flared lip) and pebbles.
enum OctopusProps {
    static func build(_ pos: [SIMD3<Float>], _ nrm: [SIMD3<Float>], _ col: [SIMD4<Float>], _ idx: [UInt32]) -> SCNGeometry {
        let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: col.count, usesFloatComponents: true,
                                   componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos.map { SCNVector3($0) }), SCNGeometrySource(normals: nrm.map { SCNVector3($0) }), cs],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    static func shell(seed: UInt32, len: Float) -> SCNGeometry {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        let n = 40, sides = 10
        let turns: Float = 3.2
        for i in 0...n {
            let f = Float(i) / Float(n)
            let a = f * turns * 2 * .pi
            let rr = len * 0.28 * pow(f, 1.2)             // whorl radius grows toward the aperture
            let tube = len * 0.05 + len * 0.20 * pow(f, 1.6) * (1 + 0.25 * aqSmoothstep(0.92, 1, f))
            let c = SIMD3<Float>(cos(a) * rr, len * 0.45 * (1 - f), sin(a) * rr)
            let t = simd_normalize(SIMD3<Float>(-sin(a) * rr * turns * 2 * .pi, -len * 0.45, cos(a) * rr * turns * 2 * .pi) + SIMD3(1e-4, 0, 0))
            let sd = simd_normalize(simd_cross(t, SIMD3(0, 1, 0)) + SIMD3(0, 0, 1e-4)), up = simd_cross(sd, t)
            for k in 0...sides {
                let b = Float(k) / Float(sides) * 2 * .pi
                let nn = sd * cos(b) + up * sin(b)
                pos.append(c + nn * tube); nrm.append(nn)
                // cream with brown bands that follow the growth lines
                let band = 0.5 + 0.5 * sin(f * 60 + Float(seed % 7))
                let base = SIMD3<Float>(0.62, 0.52, 0.40)
                let brown = SIMD3<Float>(0.30, 0.16, 0.08)
                col.append(SIMD4(simd_mix(base, brown, SIMD3(repeating: band * 0.55 * aqSmoothstep(0.2, 0.6, f))), 1))
            }
        }
        let rs = UInt32(sides + 1)
        for i in 0..<UInt32(n) { for k in 0..<UInt32(sides) { let a = i * rs + k, b = a + 1, c = a + rs, d = c + 1; idx += [a, b, c, b, d, c, a, c, b, b, c, d] } }
        // lie on its side
        let q = simd_quatf(angle: 1.35, axis: SIMD3(1, 0, 0))
        return build(pos.map { q.act($0) }, nrm.map { q.act($0) }, col, idx)
    }

    /// Half a clam shell lying cup down: a ridged dome with growth bands, greyish cream.
    static func clam(seed: UInt32, r: Float) -> SCNGeometry {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        let nu = 28, nv = 8
        for j in 0...nv {
            let v = Float(j) / Float(nv)                 // 0 at the hinge (umbo) ... 1 at the rim
            for i in 0...nu {
                let u = Float(i) / Float(nu)
                let a = (u - 0.5) * 2.6                  // fan angle
                let ridge = 1 + 0.04 * sin(u * 70) * v
                let rr = r * v * ridge
                let p = SIMD3<Float>(sin(a) * rr, r * 0.45 * (1 - v * v) * ridge, cos(a) * rr - r * 0.5)
                pos.append(p)
                nrm.append(simd_normalize(SIMD3(sin(a) * v, 1.2 * (1 - v) + 0.3, cos(a) * v)))
                let band = 0.5 + 0.5 * sin(v * 26)
                col.append(SIMD4(simd_mix(SIMD3<Float>(0.62, 0.58, 0.50), SIMD3<Float>(0.36, 0.32, 0.30), SIMD3(repeating: band * 0.6)), 1))
            }
        }
        let rs = UInt32(nu + 1)
        for j in 0..<UInt32(nv) { for i in 0..<UInt32(nu) { let a = j * rs + i, b = a + 1, c = a + rs, d = c + 1; idx += [a, b, c, b, d, c, a, c, b, b, c, d] } }
        return build(pos, nrm, col, idx)
    }

    static func pebble(seed: UInt32, r: Float) -> SCNGeometry {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), col = [SIMD4<Float>](), idx = [UInt32]()
        let nu = 14, nv = 9
        let tint = SIMD3<Float>(0.20, 0.18, 0.16) * (0.7 + 0.6 * AQNoise3.value(SIMD3(Float(seed), 0, 0), seed: seed))
        for j in 0...nv {
            let v = Float(j) / Float(nv) * .pi
            for i in 0...nu {
                let u = Float(i) / Float(nu) * 2 * .pi
                let d = SIMD3<Float>(sin(v) * cos(u), cos(v), sin(v) * sin(u))
                let bump = 1 + 0.12 * (AQNoise3.value(d * 1.7, seed: seed) - 0.5)
                pos.append(d * SIMD3(r * 1.2, r * 0.6, r) * bump); nrm.append(simd_normalize(d / SIMD3(1.2, 0.6, 1)))
                col.append(SIMD4(tint * (0.85 + 0.3 * AQNoise3.value(d * 5, seed: seed &+ 1)), 1))
            }
        }
        let rs = UInt32(nu + 1)
        for j in 0..<UInt32(nv) { for i in 0..<UInt32(nu) { let a = j * rs + i, b = a + 1, c = a + rs, d = c + 1; idx += [a, b, c, b, d, c] } }
        return build(pos, nrm, col, idx)
    }
}
