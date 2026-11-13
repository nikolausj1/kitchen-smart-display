import Foundation
import SceneKit
import Metal
import simd

/// The green aquarium net that lifts the old album out when a new song starts (round 4, Justin: "can we have
/// the old album be removed via a green fish tank net"). One net at a time, owned by `AquariumSleeveDrop`.
///
/// What it is: a rectangular hoop of plastic-coated twisted wire (25 x 19 cm), a long twisted handle up out of
/// the water and out of the frame (no hand is seen; the handle pivots about a hand somewhere above the tank),
/// and a soft bag of fine green mesh: a small verlet cloth (24 x 6 points and an apex) hung from the hoop. In
/// the water it is nearly weightless and dragged by the water, so it trails behind the hoop and billows; in the
/// air it falls under its own weight and drips.
///
/// What it does (a person tidying a tank): in through the surface beside the album, across to it with a hand's
/// ease and small corrections, hooks the top edge and pulls it off its lean, swings under it as it tips over
/// face down, gets the top edge into the bag and lifts: the album is twice the hoop's width, so it rides half in
/// the bag, hanging by its edge, its foot dragging on the gravel until it lifts clear, then up through the surface
/// with water streaming off it and out of the top of the frame. Seeded per song: from the left or the right, a
/// quick clean scoop, a slow careful one, a first hook that slips off, or an album that slides back out of the bag
/// once. Everything runs on a fixed 120 Hz step from the scene clock: the same song gives the same visit.
final class AquariumNet {
    enum Style: String, CaseIterable { case clean, careful, miss, slip }

    // The net (true cm). The hoop lies in local x/y, the handle continues from its top along local +y, the bag
    // hangs along local -z (the contract's frame, `AquariumNetState`).
    let hoopHalf = SIMD2<Float>(12.5, 9.5)
    let bagDepth: Float = 21
    let corner: Float = 3.2
    let wireR: Float = 0.25          // 5 mm coated wire
    let handleR: Float = 0.45        // the twisted double-wire handle, 9 mm across
    let handleLen: Float = 150

    // cloth
    static let ringN = 24
    static let rings = 6
    private var P: [SIMD3<Float>] = []
    private var Q: [SIMD3<Float>] = []      // previous positions (verlet)
    private var wet: [Float] = []           // seconds out of the water, per point (drips while young)
    private var rimLocal: [SIMD3<Float>] = []
    private var restLocal: [SIMD3<Float>] = []
    private var cons: [(Int32, Int32, Float, Float)] = []   // a, b, rest, stiffness
    private var uvs: [SIMD2<Float>] = []
    private var tris: [UInt32] = []

    // the visit
    private(set) var active = false
    private(set) var style: Style = .clean
    private(set) var side: Float = 1
    private(set) var catchPlan: AquariumNetState.CatchPlan = .none
    weak var album: AquariumSleeveDrop.Sleeve?
    private(set) var albumOut = false          // the album has left the top of the frame
    private(set) var albumHiddenTime: Float = -1
    private(set) var startTime: Float = 0
    private(set) var endTime: Float = -1
    private var clock: Float = 0               // the choreography's own time (slowed while a caught fish thrashes)
    private var holdUsed: Float = 0
    private var acc: Float = 0
    private var sceneTime: Float = 0
    private var rng = AquariumRandom(seed: 1)
    private var wob = [Float](repeating: 0, count: 12)

    // choreography (clock seconds)
    private var keys: [(t: Float, p: SIMD3<Float>, n: SIMD3<Float>, stop: Bool)] = []
    private var tTip0: Float = 0, tTip1: Float = 0, tCatch: Float = 0, tLift: Float = 0, tEnd: Float = 0
    private var tSlip: Float = -1, tCatch2: Float = -1
    private var tMissA: Float = -1, tMissB: Float = -1
    private var tPhaseLift: Float = 0, tPhaseLeave: Float = 0, tRelease: Float = 0
    private var c0 = SIMD3<Float>(repeating: 0), q0 = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    private var pivot = SIMD3<Float>(repeating: 0), tipAxis = SIMD3<Float>(1, 0, 0), dTip = SIMD3<Float>(0, 0, 1)
    private var thetaV: Float = 0.3, thetaC: Float = 1.4
    private var half: Float = 23.5, thick: Float = 0.55
    private var timeScale: Float = 1

    // the pose this step
    private(set) var hoopC = SIMD3<Float>(0, 300, -20)
    private(set) var hoopQ = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    private(set) var hoopV = SIMD3<Float>(repeating: 0)
    private var prevHoopC = SIMD3<Float>(0, 300, -20)
    private var hoopWasUnder = false
    private var albumWasCrossing = false
    private var footOnSand = true
    private var rippleClock: Float = 0
    private var siltClock: Float = 0
    private var attachBlendFrom: (x: SIMD3<Float>, q: simd_quatf)?

    // the world (set by the owner each step)
    var sand: (Float, Float) -> Float = { _, _ in 0 }
    /// Distance to wood and stone (the owner's baked field), so the bag drapes over a branch instead of through it.
    var hard: (SIMD3<Float>) -> Float = { _ in 1e3 }
    private var tickN = 0
    private var hardSkip = [Int](repeating: 0, count: 256)
    private var clothTick = 0
    let tank: AquariumTankSpec
    /// Effects the owner provides (its particles, silt, caustics, disturbances).
    var siltImpact: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, Float) -> Void = { _, _, _, _ in }
    var siltPuff: (SIMD3<Float>, SIMD3<Float>, Float, Float) -> Void = { _, _, _, _ in }
    var grains: (SIMD3<Float>, SIMD3<Float>, Float, Int) -> Void = { _, _, _, _ in }
    var bubble: (SIMD3<Float>, SIMD3<Float>, Float) -> Void = { _, _, _ in }
    var plume: (SIMD3<Float>, SIMD3<Float>, Float, SIMD3<Float>, Int) -> Void = { _, _, _, _, _ in }
    var ripple: (AquariumCaustics.Ripple) -> Void = { _ in }
    var disturb: (SIMD3<Float>, Float) -> Void = { _, _ in }
    var splash: (AquariumSplash) -> Void = { _ in }
    var log = false
    let hitchLimit = Double(ProcessInfo.processInfo.environment["AQ_SLEEVE_HITCH"] ?? "")
    let trace = ProcessInfo.processInfo.environment["AQ_NET_TRACE"] != nil

    // visuals
    let waterNode = SCNNode()
    let airNode = SCNNode()
    private let buildVisuals: Bool
    private var wireWater: SCNNode?, wireAir: SCNNode?
    private var bagWater: SCNNode?, bagAir: SCNNode?
    private var meshWaterMat: SCNMaterial?, meshAirMat: SCNMaterial?
    let drops: AquariumAirDrops

    init(scene: AquariumScene, buildVisuals: Bool) {
        tank = scene.tank
        self.buildVisuals = buildVisuals
        drops = AquariumAirDrops(tank: scene.tank, device: scene.caustics?.device ?? AQSleeveTexture.device, visuals: buildVisuals)
        buildCloth()
        waterNode.name = "net.water"
        airNode.name = "net.air"
        airNode.addChildNode(drops.node)
        if buildVisuals { buildVisualNodes(scene: scene) }
        park()
    }

    // MARK: the visit

    /// Seeded choices for one song's visit (the owner passes the song's seed). Overrides for filming:
    /// AQ_NET_STYLE=clean|careful|miss|slip, AQ_NET_SIDE=1|-1, AQ_NET_CATCH=none|nearMiss|wriggleFree|leapFromNet.
    static func choose(seed: UInt64) -> (Style, Float, AquariumNetState.CatchPlan) {
        var r = AquariumRandom(seed: seed).fork("net.plan")
        let env = ProcessInfo.processInfo.environment
        let u = r.unit()
        var style: Style = u < 0.34 ? .clean : (u < 0.62 ? .careful : (u < 0.82 ? .miss : .slip))
        var side: Float = r.unit() < 0.5 ? 1 : -1
        let c = r.unit()
        var plan: AquariumNetState.CatchPlan = c < 0.42 ? .none : (c < 0.74 ? .nearMiss : (c < 0.9 ? .wriggleFree : .leapFromNet))
        if let s = env["AQ_NET_STYLE"].flatMap(Style.init(rawValue:)) { style = s }
        if let s = env["AQ_NET_SIDE"].flatMap(Float.init) { side = s < 0 ? -1 : 1 }
        switch env["AQ_NET_CATCH"] ?? "" {
        case "none": plan = .none
        case "nearMiss": plan = .nearMiss
        case "wriggleFree": plan = .wriggleFree
        case "leapFromNet": plan = .leapFromNet
        default: break
        }
        return (style, side, plan)
    }

    /// Start a visit for `album` (resting) at scene time `time`.
    func start(album s: AquariumSleeveDrop.Sleeve, at time: Float, seed: UInt64, half: Float, thick: Float) {
        album = s
        self.half = half; self.thick = thick
        let (st, sd, cp) = AquariumNet.choose(seed: seed)
        style = st; side = sd; catchPlan = cp
        rng = AquariumRandom(seed: seed).fork("net.motion")
        for i in wob.indices { wob[i] = rng.range(0, 6.283) }
        timeScale = style == .clean ? 0.62 : (style == .careful ? 0.85 : 0.68)
        active = true
        albumOut = false
        albumHiddenTime = -1
        maxGripGap = 0; gapReported = false
        startTime = time
        sceneTime = time
        endTime = -1
        clock = 0; holdUsed = 0; acc = 0
        attachBlendFrom = nil
        footOnSand = true
        hoopWasUnder = false
        albumWasCrossing = false
        c0 = s.body.x; q0 = s.body.q
        tips = []; tMissA = -1; tMissB = -1; tSlip = -1; tCatch2 = -1
        plan()
        // the hoop and the bag start above the water, the bag hanging
        let (c, q) = hoopPose(at: 0)
        hoopC = c; hoopQ = q; prevHoopC = c; hoopV = .zero
        for i in P.indices {
            let w = c + q.act(restLocal[i])
            P[i] = SIMD3(w.x, min(w.y, c.y - 1 - Float(i / AquariumNet.ringN) * 3), w.z)
            Q[i] = P[i]; wet[i] = 99
        }
        if log { print(String(format: "  net: %@ from %@, catch plan %d, album %d at (%.1f, %.1f, %.1f), t=%.2f; lift %.2f s, leaves %.2f s, end %.2f s",
                              style.rawValue, side > 0 ? "the right" : "the left", catchPlan.rawValue, s.id, c0.x, c0.y, c0.z, time,
                              tPhaseLift, tPhaseLeave, tEnd)) }
    }

    /// Between visits the net is not hidden but parked: shrunk to a few millimetres inside the sand, its bag a
    /// speck, so its pipelines stay compiled (round 3 found SceneKit drops a pipeline nothing draws, and the next
    /// first use stalls the frame) and nothing is ever seen.
    private func park() {
        hoopC = SIMD3(0, 400, -20)
        let spot = SIMD3<Float>(0, 1.0, -30)
        for n in [wireWater, wireAir] { n?.simdPosition = spot; n?.simdScale = SIMD3(repeating: 0.01); n?.isHidden = false }
        bagWater?.geometry = bagPrimer; bagAir?.geometry = bagPrimerAir
        waterNode.isHidden = false; airNode.isHidden = false
    }

    /// A speck of bag (three vertices inside the sand) with the mesh materials.
    private var bagPrimer: SCNGeometry?, bagPrimerAir: SCNGeometry?
    private var bagAirNeeded = false

    /// Plan the visit against the album's resting pose: which way it comes off its lean, where the hoop takes
    /// it, which way its face turns as it is lifted, the keys of the hoop's path.
    private func plan() {
        let k = timeScale
        let wl = tank.waterline
        let Y = SIMD3<Float>(0, 1, 0)
        let u0 = q0.act(Y), n0 = q0.act(SIMD3(0, 0, 1)), r0 = q0.act(SIMD3(1, 0, 0))
        var nh = SIMD3<Float>(n0.x, 0, n0.z); nh = simd_length(nh) > 0.1 ? simd_normalize(nh) : SIMD3(0, 0, 1)
        var rh = SIMD3<Float>(r0.x, 0, r0.z); rh = simd_length(rh) > 0.1 ? simd_normalize(rh) : SIMD3(1, 0, 0)
        self.nh = nh; self.rh = rh
        let F = c0 - u0 * half
        // the net's side: the seeded one, unless the album is near that end (the handle and the lift need room)
        if side > 0 && F.x > tank.width / 2 - 40 { side = -1 }
        if side < 0 && F.x < -tank.width / 2 + 40 { side = 1 }
        let s = side
        // off its lean: forward about its foot to just past upright, as far as the glass allows
        tipAxis = rh
        pivot = F
        let a0 = asin(max(-1, min(1, u0.y)))
        let topZUpright = F.z
        let past: Float = min(0.10, max(0, asin(max(0, min(1, (-2.5 - topZUpright) / (2 * half))))))
        // (it stops a few degrees short of upright: its face still tipped a little to the light from above; square
        // upright under the overhead bar the cover went nearly black)
        thetaV = (Float.pi / 2 - a0) - 0.07; _ = past
        // which way the face turns as it hangs: through the net's side and round toward the back
        yawTarget = s * (Float.pi * 0.66)
        if log { print(String(format: "  net plan: side %+.0f, lean %.0f deg, tip %.2f rad (past upright %.2f)", s, a0 * 180 / .pi, thetaV, past)) }

        var K: [(t: Float, p: SIMD3<Float>, n: SIMD3<Float>, stop: Bool)] = []
        func key(_ t: Float, _ p: SIMD3<Float>, _ n: SIMD3<Float>, stop: Bool = false) { K.append((t, p, simd_normalize(n), stop)) }
        // in through the surface beside the album, opening leading
        let start = SIMD3<Float>(F.x + s * 30, wl + 40, -14)
        let under = SIMD3<Float>(F.x + s * 27, wl - 9, -12)
        key(0, start, SIMD3(-s * 0.3, -1, 0.1), stop: true)
        key(0.8 * k, under, SIMD3(-s, -0.4, -0.3))
        // across to the top edge, a touch fast, a small overshoot and a correction
        let nHook = -nh + Y * 0.12 + rh * s * 0.15
        func hookCentre(_ th: Float) -> SIMD3<Float> {
            let (x, q) = tipPose(th)
            let top = x + q.act(SIMD3(s * half * gripOff, half, 0))
            return top + q.act(SIMD3(0, 0, 1)) * 1.4 + Y * (hoopHalf.y - 1.4)
        }
        let approach = hookCentre(0) + nh * 6 + Y * 4 + rh * s * 3
        if style == .careful {
            key(1.6 * k, approach + nh * 3 + Y * 3, nHook + rh * s * 0.3)
            key(2.1 * k, approach + nh * 1, nHook, stop: true)
        } else {
            let dir = simd_normalize(approach - under)
            key(1.5 * k, approach + dir * 1.8, nHook)
            key(1.9 * k, approach, nHook, stop: true)
        }
        var t = K.last!.t + 0.4 * k
        key(t, hookCentre(0), nHook, stop: true)
        if style == .miss {
            // the first pull: the rim slips off the edge, the album rocks and settles back; back off, again
            tMissA = t
            key(t + 0.45 * k, hookCentre(0.1) + nh * 1.5, nHook)
            key(t + 0.7 * k, hookCentre(0) + nh * 5 + Y * 3.5, nHook + Y * 0.2)
            key(t + 1.35 * k, hookCentre(0) + nh * 3 + Y * 1.5 - rh * s * 1.5, nHook, stop: true)
            tMissB = t + 0.9 * k
            t += 1.9 * k
            key(t, hookCentre(0), nHook, stop: true)
        }
        // the pull: off its lean to upright, the hoop riding its top edge; then over the edge, so the edge goes
        // into the bag
        let nTake = -nh * 0.5 + Y * 0.9 + rh * s * 0.2
        func take(_ t0: Float) -> Float {
            tips.append((t0, t0 + 1.0 * k))
            for i in 1...3 {
                let tt = t0 + 1.0 * k * Float(i) / 3
                key(tt, hookCentre(thetaV * pullCurve(Float(i) / 3)), nHook)
            }
            let up = hookCentre(thetaV)
            let topEdge = up - Y * (hoopHalf.y - 1.4)
            var hc = topEdge
            for _ in 0..<3 { let q = orient(hc, nTake, hand: handAt(hc)); hc = topEdge - q.act(pocketLocal) }
            key(t0 + 1.35 * k, (up + hc) / 2 + nh * 3 + Y * 2.5, (nHook + nTake) / 2)
            let tc = t0 + 1.8 * k
            key(tc, hc, nTake, stop: true)
            // a little work to seat it: down a touch, a wiggle, up
            key(tc + 0.35 * k, hc - Y * 1.2 + rh * s * 1.0, nTake)
            key(tc + 0.7 * k, hc + Y * 0.6, nTake, stop: true)
            catchC = hc
            return tc
        }
        tTip0 = t
        tCatch = take(t)
        tTip1 = tTip0 + 1.0 * k
        t = tCatch + 0.7 * k
        if style == .slip {
            // the first lift: it slides back out of the bag onto its stone; the net settles its grip, goes again
            key(t + 0.5 * k, catchC + Y * 4 - nh * 1, nTake)
            tSlip = t + 0.45 * k
            key(t + 0.95 * k, catchC + Y * 7 + nh * 6, nHook + Y * 0.3)
            key(t + 1.45 * k, hookCentre(0) + nh * 4 + Y * 2, nHook)
            let t2 = t + 1.5 * k
            key(t2, hookCentre(0), nHook, stop: true)
            tCatch2 = take(t2)
            t = tCatch2 + 0.7 * k
        }
        tLift = t
        // up: the foot leaves the gravel at once (it hangs from its top edge), the net turning its face away
        let liftK: Float = style == .careful ? 1.0 : (style == .clean ? 0.85 : 0.9)
        let x1 = max(-tank.width / 2 + 30, min(tank.width / 2 - 30, catchC.x + s * 4))
        let zl: Float = max(-34, min(-22, catchC.z - 4))   // (back from the glass: the hanging board pokes forward)
        key(tLift + 0.95 * k * liftK, SIMD3(x1, catchC.y + 12, zl), nTake + nh * 0.2)
        key(tLift + 1.85 * k * liftK, SIMD3(x1 + s * 3, wl - 4, zl - 1), nTake)
        // through the surface: slower, water pouring off it, then away up and out of the frame
        // leapFromNet: a fish starts flapping as the hoop clears the water, and a person pauses: the hoop holds just
        // above the surface, in frame, about a second (the fish leaps out in that beat), then carries on up
        var pause: Float = 0
        if catchPlan == .leapFromNet {
            pause = 1.0
            let hold = SIMD3<Float>(x1 + s * 4, wl + hoopHalf.y * 0.45, zl - 1.5)
            key(tLift + 2.2 * k * liftK, hold, nTake + Y * 0.2, stop: true)
            key(tLift + 2.2 * k * liftK + pause * 0.55, hold + SIMD3(-s * 0.8, 0.6, 0.3), nTake + Y * 0.25)
            key(tLift + 2.2 * k * liftK + pause, hold + SIMD3(-s * 0.4, 1.2, 0), nTake + Y * 0.3, stop: true)
            pauseStart = tLift + 2.2 * k * liftK
        }
        // (QA D11: a wet 12 inch board is heavy: slow as it breaks the surface, water streaming off, then up and out
        // at a steady pace, no last dash)
        key(tLift + 3.2 * k * liftK + pause, SIMD3(x1 + s * 5, wl + 20, zl - 2), nTake + Y * 0.3)
        key(tLift + 5.0 * k * liftK + pause, SIMD3(x1 + s * 9, wl + 75, zl - 3), nTake + Y * 0.3)
        key(tLift + 5.8 * k * liftK + pause, SIMD3(x1 + s * 10, wl + 100, zl - 3), nTake + Y * 0.3, stop: true)
        tEnd = tLift + 5.9 * k * liftK + pause
        // (the face starts to turn once the pull has it upright, while the rim works over the edge, and the turn runs
        // on through the first second and a half of the lift: no second of the cover square to the room, no snap)
        yawSpan = (tTip1, tLift + 1.5 * k * liftK)
        keys = K
        tPhaseLift = tLift
        tPhaseLeave = tLift + 2.15 * k * liftK
        tRelease = catchPlan == .leapFromNet ? pauseStart + 0.25 : tLift + 1.0 * k
    }

    private var nh = SIMD3<Float>(0, 0, 1), rh = SIMD3<Float>(1, 0, 0)
    private var yawTarget: Float = 2
    private var pauseStart: Float = 0
    private var jerkClock: Float = 0
    /// The checks QA asked for (`--sleeve-check`): the album's grip from the pocket while carried (largest, cm), and
    /// faults (off the pocket, the visit ended with the album in view).
    private(set) var maxGripGap: Float = 0
    private(set) var invariantFaults = 0
    private var gapReported = false
    /// The hanging album's swing (rad) about its grip, driven by the hoop's accelerations, damped by the water.
    private var pend: Float = 0, pendV: Float = 0
    private var prevHoopV = SIMD3<Float>(repeating: 0)
    private var jerk = SIMD3<Float>(repeating: 0)
    private var yawSpan: (Float, Float) = (0, 1)
    private var tips: [(Float, Float)] = []
    private var catchC = SIMD3<Float>(repeating: 0)
    /// Where the rim takes the top edge: off centre toward the net's side (so it hangs tilted).
    private let gripOff: Float = 0.42

    /// Bag pocket (where the album's edge sits), hoop local.
    private var pocketLocal: SIMD3<Float> { SIMD3(0, -hoopHalf.y * 0.15, -bagDepth * 0.5) }

    /// The pull off the stone: slow to start (it sticks), then it comes.
    private func pullCurve(_ u: Float) -> Float { let v = max(0, min(1, u)); return v * v * (3 - 2 * v) * (0.7 + 0.3 * v) / 1.0 }

    private func thetaAt(_ t: Float) -> Float {
        for (a, b) in tips where t >= a && t <= b + 2.5 { return t <= b ? thetaV * pullCurve((t - a) / (b - a)) : thetaV }
        return 0
    }

    /// The album turned forward by `th` about its foot (kept on the sand and off the glass).
    private func tipPose(_ th: Float) -> (SIMD3<Float>, simd_quatf) {
        let r = simd_quatf(angle: th, axis: tipAxis)
        let q = r * q0
        var x = pivot + r.act(c0 - pivot)
        var low: Float = 1e3, front: Float = -1e3
        for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
            let p = x + q.act(SIMD3(u * half, v * half, 0))
            low = min(low, p.y - sand(p.x, p.z) - thick / 2 - 0.1)
            front = max(front, p.z + thick / 2 + 0.6)
        }
        if low < 0 { x.y -= low }
        if front > 0 { x.z -= front }
        return (x, q)
    }

    /// The hand above the tank that holds the handle (never seen): it follows the hoop loosely, off to the
    /// net's side, so the handle stays steep and leans toward where the person stands.
    private func handAt(_ hc: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(hc.x * 0.6 + side * 34, 165, max(-12, min(-3, hc.z * 0.3)))
    }

    private func orient(_ hc: SIMD3<Float>, _ nHint: SIMD3<Float>, hand: SIMD3<Float>) -> simd_quatf {
        let H = simd_normalize(hand - hc)
        var N = nHint - H * simd_dot(nHint, H)
        if simd_length(N) < 1e-3 { N = SIMD3(0, 0, 1) - H * H.z }
        N = simd_normalize(N)
        let X = simd_normalize(simd_cross(H, N))
        return simd_quatf(simd_float3x3(columns: (X, H, simd_cross(X, H))))
    }

    /// The hoop at choreography time `t`: the spline through the keys, plus a hand's wobble.
    private func hoopPose(at t: Float) -> (SIMD3<Float>, simd_quatf) {
        let K = keys
        guard K.count > 1 else { return (hoopC, hoopQ) }
        // (past the last key, while the album is not yet out of view: on up, never stopping with it in sight)
        if t > K.last!.t {
            let p = K.last!.p + SIMD3(0, 32 * (t - K.last!.t), 0)
            return (p, orient(p, K.last!.n, hand: handAt(p)))
        }
        var i = 0
        while i < K.count - 2 && t >= K[i + 1].t { i += 1 }
        let a = K[i], b = K[i + 1]
        let h = max(1e-3, b.t - a.t)
        let u = max(0, min(1, (t - a.t) / h))
        func tangent(_ j: Int) -> SIMD3<Float> {
            if K[j].stop || j == 0 || j == K.count - 1 { return .zero }
            return (K[j + 1].p - K[j - 1].p) / max(1e-3, K[j + 1].t - K[j - 1].t)
        }
        let m0 = tangent(i) * h, m1 = tangent(i + 1) * h
        let u2 = u * u, u3 = u2 * u
        var p = a.p * (2 * u3 - 3 * u2 + 1) + m0 * (u3 - 2 * u2 + u) + b.p * (-2 * u3 + 3 * u2) + m1 * (u3 - u2)
        let su = u * u * (3 - 2 * u)
        let n = simd_normalize(a.n * (1 - su) + b.n * su)
        // a hand: slow drift, a little tremor (steadier while it holds the album's weight)
        let tt = t
        let w: Float = t > tLift && t < tPhaseLeave ? 0.7 : 1
        p += SIMD3(sin(tt * 4.4 + wob[0]) * 0.45 + sin(tt * 1.7 + wob[1]) * 0.35,
                   sin(tt * 3.9 + wob[2]) * 0.3 + sin(tt * 1.3 + wob[3]) * 0.25,
                   sin(tt * 4.1 + wob[4]) * 0.3) * w
        p += SIMD3(sin(tt * 31 + wob[5]), sin(tt * 27 + wob[6]), sin(tt * 35 + wob[7])) * 0.05
        var q = orient(p, n, hand: handAt(p))
        // the wrist turns the handle as it goes; and turns it round while the album hangs (its face turns away)
        let roll = sin(tt * 2.3 + wob[8]) * 0.035 + sin(tt * 0.9 + wob[9]) * 0.03 + yawAt(t) * 0.5
        q = simd_quatf(angle: roll, axis: q.act(SIMD3(0, 1, 0))) * q
        return (p, q)
    }

    private func yawAt(_ t: Float) -> Float { yawTarget * aqSmoothstep(yawSpan.0, yawSpan.1, t) }

    /// The album hanging from the bag pocket by its top edge, taken off centre (attached): it hangs tilted, its
    /// face turning away from the room as the net turns, the foot trailing on the gravel while it is low.
    private func hangPose(_ hc: SIMD3<Float>, _ hq: simd_quatf, t: Float) -> (SIMD3<Float>, simd_quatf) {
        let Y = SIMD3<Float>(0, 1, 0)
        let pocket = hc + hq.act(pocketLocal)
        let yaw = yawAt(t)
        let nYaw = simd_quatf(angle: yaw, axis: Y).act(nh)
        // the grip, album local: a hand's width below the top edge, so the album's top corner rides up inside the bag
        // (QA D11: held by its very edge it hung a whole board's length below the hoop and read as left behind)
        let lp = SIMD3<Float>(side * half * gripOff, half * 0.85, 0)
        let dl = simd_normalize(-lp)                                    // grip to centre, album local
        let reach = simd_length(lp)
        var q = q0
        var x = pocket
        // (the foot trails forward of the face, so the face tips down as it drags: hidden sooner)
        var beta: Float = 0.12 + pend
        // (the foot trails away from the glass: tilted toward it, the board was pushed off the glass and left the
        // pocket by up to 16 cm; QA D11)
        let trail = nYaw.z > 0.2 ? -nYaw : nYaw
        for _ in 0..<16 {
            let d = simd_normalize(-Y * cos(beta) + trail * sin(beta))
            var n = nYaw - d * simd_dot(nYaw, d); n = simd_normalize(n)
            let W = simd_float3x3(columns: (d, simd_cross(n, d), n))
            let Lm = simd_float3x3(columns: (dl, simd_cross(SIMD3(0, 0, 1), dl), SIMD3(0, 0, 1)))
            q = simd_quatf(W * Lm.transpose)
            x = pocket + d * reach
            var low: Float = 1e3
            for (a, b) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
                let p = x + q.act(SIMD3(a * half, b * half, 0))
                low = min(low, p.y - sand(p.x, p.z) - thick / 2 - 0.1)
            }
            if low >= 0 || beta > 1.5 { break }
            beta += 0.1
        }
        // never through the glass or the end walls
        var push = SIMD3<Float>.zero
        for (a, b) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
            let p = x + q.act(SIMD3(a * half, b * half, 0))
            push.z = min(push.z, -0.8 - p.z)
            push.x = max(push.x, -tank.width / 2 + 0.8 - p.x); push.x = min(push.x, tank.width / 2 - 0.8 - p.x)
            push.y = max(push.y, sand(p.x, p.z) + thick / 2 + 0.1 - p.y)
        }
        x += push
        return (x, q)
    }

    private func albumPose(at t: Float, hc: SIMD3<Float>, hq: simd_quatf) -> (SIMD3<Float>, simd_quatf, attached: Bool) {
        // the first hook that slips: a small rock forward and back
        if tMissA >= 0 && t >= tMissA && t < tMissB + 0.6 {
            let u = (t - tMissA) / (tMissB + 0.6 - tMissA)
            let th = 0.11 * sin(Float.pi * min(1, u * 1.6)) * (u < 0.62 ? 1 : max(0, 1 - (u - 0.62) / 0.38)) + 0.012 * sin(u * 30) * (1 - u)
            let (x, q) = tipPose(max(0, th)); return (x, q, false)
        }
        // upright, already turning a little about its foot (the hoop on its top edge twists it)
        func uprightAt(_ tt: Float) -> (SIMD3<Float>, simd_quatf) {
            let (x, q) = tipPose(thetaV)
            let yaw = max(-0.35, min(0.35, yawAt(tt)))
            let r = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            return (pivot + r.act(x - pivot), r * q)
        }
        let upright = uprightAt(min(t, (tCatch2 >= 0 && t >= tSlip) ? tCatch2 : tCatch))
        func attachedPose(_ since: Float) -> (SIMD3<Float>, simd_quatf) {
            let hp = hangPose(hc, hq, t: t)
            let b = aqSmoothstep(0, 0.8 * timeScale, since)
            return (upright.0 + (hp.0 - upright.0) * b, simd_slerp(upright.1, hp.1, b))
        }
        if tSlip >= 0 && t >= tSlip && t < tips[1].0 {
            // it slides back out and falls back onto its stone (a small bounce)
            let from = attachedPose(tSlip - tCatch)
            let u = min(1, (t - tSlip) / 0.65)
            let th = thetaV * (1 - u * u)
            let bounce: Float = u >= 1 ? 0.05 * exp(-(t - tSlip - 0.65) * 5) * abs(sin((t - tSlip - 0.65) * 14)) : 0
            let to = tipPose(th + bounce)
            let b = aqSmoothstep(0, 0.25, t - tSlip)
            return (from.0 + (to.0 - from.0) * b, simd_slerp(from.1, to.1, b), false)
        }
        // (after a slip the next catch is the second one: before it, the album is re-tipped, not carried; it jumped back
        // into the bag here during the second approach, found by the --sleeve-check invariant)
        let c = (tCatch2 >= 0 && t >= tSlip) ? tCatch2 : tCatch
        if t < c {
            let tipEnd = (tSlip >= 0 && t >= tSlip && tips.count > 1) ? tips[1].1 : tTip1
            if t >= tipEnd { let (x, q) = uprightAt(t); return (x, q, false) }
            let (x, q) = tipPose(thetaAt(t)); return (x, q, false)
        }
        let (x, q) = attachedPose(t - c)
        return (x, q, true)
    }


    // MARK: the step

    /// Advance to scene time `time` in fixed 1/120 s steps.
    func update(time: Float, caught: AquariumNetCaughtFish?) {
        guard active || drops.count > 0 else { return }
        let u0 = DispatchTime.now().uptimeNanoseconds
        defer {
            let ms = Double(DispatchTime.now().uptimeNanoseconds - u0) / 1e6
            if let lim = hitchLimit, ms > lim / 2 { print(String(format: "net slow t=%.2f: %.1f ms, clock %.2f, %@, drops %d, active %@", time, ms, clock, "\(state?.phase ?? .leaving)", drops.count, active ? "yes" : "no")) }
        }
        let h: Float = 1.0 / 120
        if time < sceneTime { return }
        acc += time - sceneTime
        sceneTime = time
        var n = 0
        while acc >= h && n < 2400 {
            acc -= h; n += 1
            if active { tick(h, now: sceneTime - acc, caught: caught) }
            drops.step(dt: h, waterline: tank.waterline) { [weak self] p, r in self?.dropHitsWater(p, r) }
        }
        if n == 2400 { acc = 0 }
    }

    private func dropHitsWater(_ p: SIMD3<Float>, _ r: Float) {
        // (a drop at a time: a ripple only now and then, the caustics carry a few dozen at most)
        if r > 0.12 && rng.unit() < 0.12 {
            ripple(AquariumCaustics.Ripple(center: SIMD2(p.x, p.z), t0: sceneTime, amp: 0.004 + r * 0.01, k: 3.2, speed: 18, decay: 1.6, width: 0.9))
        }
    }

    private func tick(_ dt: Float, now: Float, caught: AquariumNetCaughtFish?) {
        // a caught fish thrashing in the bag holds the lift a beat
        var rate: Float = 1
        if let f = caught, f.inBag, f.thrash > 0.45, clock > tLift - 0.3, clock < tPhaseLeave + 0.4, holdUsed < 1.3 {
            rate = 0.3; holdUsed += dt * 0.7
        }
        clock += dt * rate
        let wl = tank.waterline
        let (hc, hq) = hoopPose(at: clock)
        prevHoopC = hoopC
        hoopC = hc; hoopQ = hq
        hoopV = (hc - prevHoopC) / dt
        let H = hq.act(SIMD3(0, 1, 0))
        // the hoop through the surface: going in (a cut, a few bubbles dragged down), coming out (drips)
        let under = hc.y + hoopHalf.y < wl
        let crossing = hc.y - hoopHalf.y * 1.2 < wl && hc.y + hoopHalf.y * 1.2 > wl
        if crossing && !hoopWasUnder && hoopV.y < 0 && hc.y < wl + 2 {
            hoopWasUnder = true
            splash(AquariumSplash(x: hc.x, z: hc.z, strength: 0.45, entering: true))
            disturb(SIMD3(hc.x, wl - 3, hc.z), 0.6)
            for _ in 0..<70 {
                let l = SIMD3<Float>(rng.range(-1, 1) * hoopHalf.x, -hoopHalf.y, 0)
                bubble(hc + hq.act(l) + SIMD3(0, -1.5, 0), hoopV * rng.range(0.2, 0.6) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 4,
                       rng.unit() < 0.7 ? rng.range(0.03, 0.12) : rng.range(0.12, 0.3))
            }
        }
        // where the handle cuts the surface: small rings while it moves
        if hc.y < wl + 1, H.y > 0.2 {
            let s = (wl - (hc.y + hoopHalf.y)) / H.y
            let cut = hc + H * (hoopHalf.y + max(0, s))
            rippleClock -= dt
            let sp = simd_length(SIMD2(hoopV.x, hoopV.z))
            if rippleClock <= 0 && (sp > 3 || abs(hoopV.y) > 6) {
                rippleClock = 0.22
                ripple(AquariumCaustics.Ripple(center: SIMD2(cut.x, cut.z), t0: now, amp: min(0.03, 0.006 + sp * 0.0006 + abs(hoopV.y) * 0.0004), k: 2.6, speed: 20, decay: 1.6, width: 1.3))
            }
        }
        // the swing of the hanging album: a damped pendulum (about 0.55 s period in water) kicked by the hoop
        do {
            let acc = (hoopV - prevHoopV) / dt
            prevHoopV = hoopV
            let nY = simd_quatf(angle: yawAt(clock), axis: SIMD3(0, 1, 0)).act(nh)
            let a = -24 * pend - 3.2 * pendV - max(-400, min(400, simd_dot(acc, nY))) / 30
            pendV += a * dt; pend += pendV * dt
            pend = max(-0.45, min(0.45, pend))
        }
        // the album
        if let s = album, !albumOut {
            let (x, q, attached) = albumPose(at: clock, hc: hc, hq: hq)
            let b = s.body
            let v = (x - b.x) / dt
            b.x = x; b.q = q; b.v = v; b.w = .zero
            albumEffects(s, attached: attached, dt: dt, now: now)
            if attached && clock > (tCatch2 >= 0 && clock >= tSlip ? tCatch2 : tCatch) + 1.0 * timeScale {
                // (checked once it hangs free of the bed: while its foot still drags, it is pushed up off the gravel)
                var lowGap: Float = 1e3
                for (u, w) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { let p = b.world(SIMD3(u * half, w * half, 0)); lowGap = min(lowGap, p.y - sand(p.x, p.z)) }
                let grip = lowGap > 1.5 ? b.world(SIMD3(side * half * gripOff, half * 0.85, 0)) : hc + hq.act(pocketLocal)
                let gap = simd_length(grip - (hc + hq.act(pocketLocal)))
                maxGripGap = max(maxGripGap, gap)
                if gap > 14 && !gapReported { gapReported = true; invariantFaults += 1; print(String(format: "Aquarium: INVARIANT the album is %.1f cm off the net's pocket (t=%.2f)", gap, now)) }
            }
            let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
            if albumHiddenTime < 0 && attached && simd_dot(b.normal, simd_normalize(cam - b.x)) < 0.12 { albumHiddenTime = now }
            // out of the top of the frame: done with it
            var lowY: Float = 1e3
            for (u, w) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { lowY = min(lowY, b.world(SIMD3(u * half, w * half, 0)).y) }
            if lowY > tank.height + 6 { albumOut = true }
        }
        // the cloth at 60 Hz (half the choreography's rate: the bag's motion is slow and heavily damped)
        clothTick += 1
        if clothTick % 2 == 0 { stepCloth(dt * 2, caught: caught) }
        if trace && Int((clock / dt).rounded()) % 30 == 0 {
            let H = hq.act(SIMD3(0, 1, 0)), N = hq.act(SIMD3(0, 0, 1))
            var al = ""
            if let b = album?.body { al = String(format: " album (%5.1f %5.1f %5.1f) n=(%5.2f %5.2f %5.2f) u=(%5.2f %5.2f %5.2f)", b.x.x, b.x.y, b.x.z, b.normal.x, b.normal.y, b.normal.z, b.up.x, b.up.y, b.up.z) }
            print(String(format: "  net c=%5.2f %@ hoop (%5.1f %5.1f %5.1f) H=(%4.2f %4.2f %4.2f) N=(%4.2f %4.2f %4.2f) bag=(%5.1f %5.1f %5.1f)%@", clock, "\(state?.phase ?? .leaving)", hc.x, hc.y, hc.z, H.x, H.y, H.z, N.x, N.y, N.z, P.last!.x, P.last!.y, P.last!.z, al))
        }
        // (QA D11: the visit ends only once the album has left the frame; it was ended by the clock, and the album,
        // hanging below the hoop, was removed in view)
        if clock >= tEnd && hc.y > wl + 40 && (albumOut || album == nil || clock > tEnd + 12) {
            if !(albumOut || album == nil) { invariantFaults += 1; print(String(format: "Aquarium: INVARIANT the net ended with the album still in view (t=%.2f)", now)) }
            active = false
            endTime = now
            park()
            if log { print(String(format: "  net: gone t=%.2f (visit %.2f s)", now, now - startTime)) }
        }
    }

    /// Silt where the album and the hoop meet the gravel, the album breaking the surface, water off it.
    private func albumEffects(_ s: AquariumSleeveDrop.Sleeve, attached: Bool, dt: Float, now: Float) {
        let b = s.body
        let wl = tank.waterline
        // the lowest edge of the album
        let a = half
        let cs = [SIMD3<Float>(-a, -a, 0), SIMD3(a, -a, 0), SIMD3(a, a, 0), SIMD3(-a, a, 0)].map { b.world($0) }
        var lo = 0
        for i in 1..<4 where cs[i].y < cs[lo].y { lo = i }
        let lp = cs[lo]
        let gap = lp.y - sand(lp.x, lp.z)
        let onSand = gap < 1.2
        siltClock -= dt
        let sp = simd_length(b.v)
        if onSand && sp > 2 && siltClock <= 0 && lp.y < wl {
            // dragged or rocked on the gravel: puffs off the edge, a grain or two
            siltClock = 0.09
            let out = simd_normalize(SIMD3(b.v.x, 0, b.v.z) + SIMD3(1e-3, 0, 0))
            siltPuff(SIMD3(lp.x, sand(lp.x, lp.z) + 0.5, lp.z), out * min(8, sp * 0.5) + SIMD3(0, rng.range(0.5, 2.5), 0), rng.range(1.0, 2.2), min(0.6, 0.12 + sp / 50))
            if rng.unit() < 0.4 { grains(SIMD3(lp.x, sand(lp.x, lp.z), lp.z), out, sp * 0.4, 1) }
        }
        if footOnSand && !onSand && attached {
            // it leaves the gravel: the water rushing in under the edge lifts a puff along it
            let other = cs[(lo + 1) % 4].y < cs[(lo + 3) % 4].y ? cs[(lo + 1) % 4] : cs[(lo + 3) % 4]
            let p0 = SIMD3(lp.x, sand(lp.x, lp.z), lp.z), p1 = SIMD3(other.x, sand(other.x, other.z), other.z)
            var out = SIMD3<Float>(b.normal.x, 0, b.normal.z); out = simd_length(out) > 0.1 ? simd_normalize(out) : SIMD3(0, 0, 1)
            siltImpact(p0, p1, out, 0.55)
            disturb(lp, 0.3)
        }
        if !footOnSand && onSand && !attached && lp.y < wl {
            // fell back onto it (the slip): a slap of silt
            let other = cs[(lo + 1) % 4]
            siltImpact(SIMD3(lp.x, sand(lp.x, lp.z), lp.z), SIMD3(other.x, sand(other.x, other.z), other.z), SIMD3(0, 0, 1), 0.7)
            disturb(lp, 0.4)
        }
        footOnSand = onSand
        // breaking the surface: one splash as the top edge comes out, water streaming off the lower edges as it rises
        let hiY = cs.map(\.y).max()!
        let crossingNow = hiY > wl && lp.y < wl + 0.5
        if crossingNow && !albumWasCrossing && b.v.y > 0 {
            let top = cs.max { $0.y < $1.y }!
            splash(AquariumSplash(x: top.x, z: top.z, strength: 0.7, entering: false))
        }
        if albumWasCrossing && !crossingNow && lp.y > wl {
            splash(AquariumSplash(x: lp.x, z: lp.z, strength: 1.0, entering: false))
            disturb(SIMD3(lp.x, wl - 2, lp.z), 0.5)
        }
        albumWasCrossing = crossingNow
        if hiY > wl {
            // drips and streams from every part of the album above the water, most from its lowest edge and corner
            let outFor = max(0, lp.y - wl)
            let rate: Float = crossingNow ? 260 : 160 * exp(-outFor / 18)
            for _ in 0..<count(rate * dt) {
                // along the two lower edges, weighted to the lowest corner
                let e = rng.unit() < 0.5 ? (lo + 1) % 4 : (lo + 3) % 4
                let tt = pow(rng.unit(), 2.2)
                let p = lp + (cs[e] - lp) * tt * 0.9
                guard p.y > wl + 0.2 else { continue }
                drops.emit(p: p + b.normal * (rng.unit() < 0.5 ? 0.3 : -0.3), v: b.v * 0.9 + SIMD3(rng.gauss() * 2, rng.range(-6, 0), rng.gauss() * 2), r: rng.unit() < 0.25 ? rng.range(0.16, 0.3) : rng.range(0.06, 0.16))
            }
        }
    }

    private func count(_ x: Float) -> Int {
        guard x > 0, x.isFinite else { return 0 }
        let n = floor(min(x, 40)); return Int(n) + (rng.unit() < x - n ? 1 : 0)
    }

    // MARK: cloth

    private func buildCloth() {
        let R = AquariumNet.ringN, K = AquariumNet.rings
        // the rim: the rounded rectangle, sampled evenly by length
        var path: [SIMD3<Float>] = []
        let hx = hoopHalf.x, hy = hoopHalf.y, c = corner
        let segs = 64
        for i in 0..<segs {
            let t = Float(i) / Float(segs) * 2 * .pi
            let x = cos(t), y = sin(t)
            // superellipse-ish rounded rectangle
            let px = (hx - c) * (x >= 0 ? 1 : -1) * min(1, abs(x) * 3) + c * x
            let py = (hy - c) * (y >= 0 ? 1 : -1) * min(1, abs(y) * 3) + c * y
            path.append(SIMD3(px, py, 0))
        }
        rimLocal = resample(closed: roundedRect(hx, hy, c, 96), count: R)
        _ = path
        restLocal = []
        uvs = []
        let tile: Float = 0.8   // one weave tile (4 x 4 cells of 2 mm)
        var perim: [Float] = [0]
        for i in 1...R { perim.append(perim[i - 1] + simd_length(rimLocal[i % R] - rimLocal[i - 1])) }
        for k in 0...K {
            let f = Float(k) / Float(K)
            let shrink = 1 - 0.86 * pow(f, 1.1)   // a limp pocket narrowing to a seamed point
            for i in 0..<R {
                let r = rimLocal[i]
                restLocal.append(SIMD3(r.x * shrink, r.y * shrink - 2.2 * f * f, -bagDepth * f))
                let uu = perim[i] * shrink.squareRoot() / tile, vv = bagDepth * f / tile * 1.15
                // a diamond mesh, as aquarium nets are knotted: no thread runs round the bag, so the narrowing bottom
                // shows no concentric rows
                uvs.append(SIMD2(uu + vv, vv - uu) * 0.7071)
            }
        }
        restLocal.append(SIMD3(0, -3.0, -bagDepth * 1.08))
        do { let uu = perim[R / 2] * 0.5 / tile, vv = bagDepth * 1.1 / tile; uvs.append(SIMD2(uu + vv, vv - uu) * 0.7071) }
        let apex = restLocal.count - 1
        P = restLocal; Q = restLocal; wet = [Float](repeating: 99, count: P.count)
        func idx(_ k: Int, _ i: Int) -> Int { k * R + ((i % R) + R) % R }
        func add(_ a: Int, _ b: Int, _ s: Float, slack: Float = 1.0) { cons.append((Int32(a), Int32(b), simd_length(restLocal[a] - restLocal[b]) * slack, s)) }
        for k in 0...K {
            for i in 0..<R {
                // (a little slack: a real net bag is a size too big for its hoop and hangs soft)
                add(idx(k, i), idx(k, i + 1), 1.0, slack: 1.06)
                if k < K {
                    add(idx(k, i), idx(k + 1, i), 1.0, slack: 1.08)
                    add(idx(k, i), idx(k + 1, i + 1), 0.4, slack: 1.1)
                    add(idx(k, i + 1), idx(k + 1, i), 0.4, slack: 1.1)
                }
                if k < K - 1 { add(idx(k, i), idx(k + 2, i), 0.08, slack: 1.0) }
            }
        }
        for i in 0..<R { add(idx(K, i), apex, 1.0, slack: 1.1) }
        // triangles
        tris = []
        for k in 0..<K {
            for i in 0..<R {
                let a = UInt32(idx(k, i)), b = UInt32(idx(k, i + 1)), c = UInt32(idx(k + 1, i)), d = UInt32(idx(k + 1, i + 1))
                tris += [a, c, b, b, c, d]
            }
        }
        for i in 0..<R { tris += [UInt32(idx(K, i)), UInt32(apex), UInt32(idx(K, i + 1))] }
    }

    private func stepCloth(_ dt: Float, caught: AquariumNetCaughtFish?) {
        tickN += 1
        let R = AquariumNet.ringN
        let wl = tank.waterline
        // the rim rides the hoop
        for i in 0..<R { P[i] = hoopC + hoopQ.act(rimLocal[i]); Q[i] = P[i] }
        let dt2 = dt * dt
        let albumHeld = album != nil && !albumOut && clock >= tCatch && !(tSlip >= 0 && clock >= tSlip && clock < tCatch2)
        for i in R..<P.count {
            let p = P[i]
            var v = p - Q[i]
            let inWater = p.y < wl
            // in the water the mesh is nearly weightless and dragged hard (it trails, it billows); in the air it
            // hangs and swings
            let drag: Float = inWater ? 7.5 : 1.2
            v *= exp(-drag * dt)
            let g: Float = inWater ? -45 : -900
            if inWater { wet[i] = 0 } else { wet[i] += dt }
            Q[i] = p
            P[i] = p + v + SIMD3(0, g * dt2, 0)
            // the knit's memory of its shape: in the water the bag keeps loosely to its form behind the hoop (so a
            // fish in it is where the contract's frame says the bag is), still trailing and folding as it moves
            if inWater {
                let home = hoopC + hoopQ.act(restLocal[i])
                // (weaker toward the bottom, which is the softest part of a real bag, and while it holds the album)
                let ring = Float(i / AquariumNet.ringN) / Float(AquariumNet.rings)
                let k: Float = (albumHeld ? 0.2 : 0.45) * (1 - 0.7 * ring)
                P[i] += (home - P[i]) * min(1, dt * k)
            }
        }
        // a caught fish: the bag bulges round it and shakes as it thrashes
        var fishP: SIMD3<Float>?, fishR: Float = 0, thrash: Float = 0
        var fishL: Float = 0
        if let f = caught, f.inBag { fishP = f.position; fishR = max(1.2, f.length * 0.32); thrash = f.thrash; fishL = f.length }
        if let fp = fishP {
            // its weight sags the bag where it lies; each flap jerks the mesh round it (a new kick every 0.08 to
            // 0.2 s, stronger and wider for a bigger fish: a gourami, a puffed puffer)
            jerkClock -= dt
            if jerkClock <= 0 {
                jerkClock = rng.range(0.08, 0.2) * (1.2 - 0.5 * thrash)
                jerk = simd_normalize(SIMD3(rng.gauss(), rng.gauss() * 0.7 + 0.3, rng.gauss()) + SIMD3(1e-3, 0, 0)) * thrash * (0.25 + fishL * 0.06)
            }
            let reach = fishR * 3
            let inAir = fp.y > tank.waterline
            for i in R..<P.count {
                let d = simd_length(P[i] - fp)
                guard d < reach else { continue }
                let w = 1 - d / reach
                // sag: heavier out of the water
                P[i].y -= w * fishL * (inAir ? 0.012 : 0.003)
                // a flap: a displacement that the verlet carries on as velocity (it ripples out through the mesh)
                P[i] += jerk * w * w
            }
            jerk *= 0.6
        }
        let albumB = (album != nil && !albumOut) ? album!.body : nil
        for i in hardSkip.indices where hardSkip[i] > 0 { hardSkip[i] -= 1 }
        let hh = thick / 2 + 0.35
        for it in 0..<3 {
            for (a32, b32, rest, k) in cons {
                let a = Int(a32), b = Int(b32)
                let d = P[b] - P[a]
                let L = simd_length(d)
                guard L > 1e-5 else { continue }
                // stretch resists, squashing barely does (a soft bag folds)
                let diff = L > rest ? (L - rest) / L : (L - rest) / L * 0.08
                let wa: Float = a < R ? 0 : 1, wb: Float = b < R ? 0 : 1
                let w = wa + wb
                guard w > 0 else { continue }
                let corr = d * diff * k
                P[a] += corr * (wa / w)
                P[b] -= corr * (wb / w)
            }
            if it < 2 { continue }
            for i in R..<P.count {
                var p = P[i]
                // the album inside the bag: the mesh drapes over its faces and edge
                if let b = albumB {
                    let l = b.q.inverse.act(p - b.x)
                    if abs(l.x) < half + 0.4 && abs(l.y) < half + 0.4 && abs(l.z) < hh {
                        let lz: Float = l.z >= 0 ? hh : -hh
                        p = b.x + b.q.act(SIMD3(l.x, l.y, lz))
                    }
                }
                if let fp = fishP {
                    let d = p - fp
                    let L = simd_length(d)
                    if L < fishR { p = fp + (L > 1e-4 ? d / L : SIMD3(0, -1, 0)) * fishR }
                    if L < fishR * 2.2 && thrash > 0 {
                        p += SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * (0.02 * thrash)
                    }
                }
                let s = sand(p.x, p.z) + 0.15
                if p.y < s { p.y = s }
                // wood and stone (every other step: the baked field, a gradient by differences only when touching)
                if tickN % 2 == 0 && hardSkip[i] <= 0 {
                    let d = hard(p)
                    // (far from wood and stone: not asked again for a while; on F's root tangle the field is costly)
                    hardSkip[i] = d > 3 ? min(12, Int(d)) : 0
                    if d < 0.5 {
                        let e: Float = 0.6
                        var g = SIMD3<Float>(hard(p + SIMD3(e, 0, 0)) - d, hard(p + SIMD3(0, e, 0)) - d, hard(p + SIMD3(0, 0, e)) - d)
                        g = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
                        p += g * (0.5 - d)
                    }
                }
                p.z = min(p.z, -0.4); p.z = max(p.z, -tank.depth + 0.4)
                p.x = max(-tank.width / 2 + 0.4, min(tank.width / 2 - 0.4, p.x))
                P[i] = p
            }
        }
        // drips off the mesh once it is out (most from the lowest points), and air out of it as it goes in
        for i in R..<P.count {
            let p = P[i]
            if p.y > wl + 0.3 && wet[i] < 4 {
                let ring = i / R
                let lowW: Float = i == P.count - 1 ? 3 : Float(ring) / Float(AquariumNet.rings)
                if rng.unit() < dt * 2.8 * lowW * exp(-wet[i] / 1.4) {
                    drops.emit(p: p - SIMD3(0, 0.3, 0), v: (p - Q[i]) / dt * 0.6, r: rng.range(0.07, 0.17))
                }
            }
        }
    }

    // MARK: published state

    var state: AquariumNetState? {
        guard active else { return nil }
        let phase: AquariumNetState.Phase
        if clock < 0.95 * timeScale { phase = .entering }
        else if clock < tTip0 { phase = .reaching }
        else if clock < tPhaseLift { phase = .scooping }
        else if clock < tPhaseLeave { phase = .lifting }
        else { phase = .leaving }
        let phaseStart: Float = [0, 0.95 * timeScale, tTip0, tPhaseLift, tPhaseLeave][phase.rawValue]
        let release = clock < tRelease ? Double(sceneTime + (tRelease - clock)) : Double(sceneTime - (clock - tRelease))
        return AquariumNetState(phase: phase, phaseTime: clock - phaseStart, hoopCenter: hoopC, hoopOrientation: hoopQ, hoopHalf: hoopHalf,
                                bagDepth: bagDepth, velocity: hoopV, catchPlan: catchPlan, releaseTime: release)
    }

    /// Clear for the new album to drop: the old one is face down in the bag and either the net is out of the
    /// water or far enough to the side of where the new one comes down. Fallback: 25 s after the visit began.
    func clearForDrop(targetX: Float?) -> Bool {
        guard active else { return true }
        if sceneTime - startTime > 25 { return true }
        guard albumHiddenTime >= 0, clock > tPhaseLift else { return false }
        // (the album, not the hoop: it hangs well below the hoop, and the hoop pauses at the surface for a leaping fish)
        guard let b = album?.body, !albumOut else { return hoopC.y - hoopHalf.y > tank.waterline - 2 }
        var low: Float = 1e3
        for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { low = min(low, b.world(SIMD3(u * half, v * half, 0)).y) }
        if low > tank.waterline - 6 && hoopC.y - hoopHalf.y > tank.waterline - 2 { return true }
        // most of the way up and not over where the new one comes down (it falls from the surface for a second or two)
        if let x = targetX, low > tank.waterline - 22, abs(x - b.x.x) > 38, abs(x - hoopC.x) > 30 { return true }
        if let x = targetX, abs(x - b.x.x) > 55 && abs(x - hoopC.x) > 50 { return true }
        return false
    }

    /// Bodies the plants bend away from: the hoop and the bag.
    var pushers: [AquariumPlantPusher] {
        guard active, hoopC.y < tank.waterline + 5 else { return [] }
        let bag = P.count > 0 ? P[P.count - 1] : hoopC
        return [AquariumPlantPusher(position: hoopC, radius: hoopHalf.x + 2, velocity: hoopV),
                AquariumPlantPusher(position: bag, radius: 9, velocity: hoopV * 0.7)]
    }

    var obstacle: AquariumMovingObstacle? {
        guard active, hoopC.y - hoopHalf.y < tank.waterline else { return nil }
        let c = hoopC + hoopQ.act(SIMD3(0, -2, -bagDepth * 0.4))
        return AquariumMovingObstacle(center: c, orientation: hoopQ, half: SIMD3(hoopHalf.x + 1, hoopHalf.y + 1, bagDepth * 0.55), velocity: hoopV, falling: true)
    }

    // MARK: visuals

    private func roundedRect(_ hx: Float, _ hy: Float, _ c: Float, _ n: Int) -> [SIMD3<Float>] {
        // corners centred at (+-(hx-c), +-(hy-c)), walked counter-clockwise from the right middle
        var pts: [SIMD3<Float>] = []
        let per = n / 4
        let centres = [SIMD2<Float>(hx - c, hy - c), SIMD2(-(hx - c), hy - c), SIMD2(-(hx - c), -(hy - c)), SIMD2(hx - c, -(hy - c))]
        for q in 0..<4 {
            for j in 0..<per {
                let a = (Float(q) + Float(j) / Float(per)) * .pi / 2
                pts.append(SIMD3(centres[q].x + c * cos(a), centres[q].y + c * sin(a), 0))
            }
        }
        return pts
    }

    private func resample(closed pts: [SIMD3<Float>], count: Int) -> [SIMD3<Float>] {
        var cum: [Float] = [0]
        for i in 1...pts.count { cum.append(cum[i - 1] + simd_length(pts[i % pts.count] - pts[i - 1])) }
        let L = cum.last!
        var out: [SIMD3<Float>] = []
        var j = 0
        // start at the bottom middle so the seam sits under the hoop
        let off = L * 0.75
        for i in 0..<count {
            var s = off + L * Float(i) / Float(count)
            if s >= L { s -= L }
            j = 0
            while j < pts.count - 1 && cum[j + 1] < s { j += 1 }
            let f = (s - cum[j]) / max(1e-4, cum[j + 1] - cum[j])
            out.append(pts[j] + (pts[(j + 1) % pts.count] - pts[j]) * f)
        }
        return out
    }

    /// A twisted two-strand wire along a polyline: the cross-section has two lobes that turn along the length
    /// (one turn per `pitch` cm), so the plastic coating catches a spiral of highlights like the real thing.
    private func twistedTube(_ pts: [SIMD3<Float>], closed: Bool, radius: Float, pitch: Float, sides: Int,
                             into pos: inout [Float], _ nrm: inout [Float], _ uv: inout [Float], _ idx: inout [UInt32]) {
        let n = pts.count
        let base = UInt32(pos.count / 3)
        var along: Float = 0
        var prevNormal = SIMD3<Float>(0, 0, 1)
        for i in 0..<n {
            let p = pts[i]
            let a = closed ? pts[(i - 1 + n) % n] : pts[max(0, i - 1)]
            let b = closed ? pts[(i + 1) % n] : pts[min(n - 1, i + 1)]
            let T = simd_normalize(b - a)
            if i > 0 { along += simd_length(p - pts[i - 1]) }
            var N = prevNormal - T * simd_dot(prevNormal, T)
            if simd_length(N) < 1e-3 { N = simd_cross(T, SIMD3(0, 1, 0.3)) }
            N = simd_normalize(N); prevNormal = N
            let B = simd_cross(T, N)
            let tw = along / pitch * 2 * .pi
            for j in 0...sides {
                let th = Float(j) / Float(sides) * 2 * .pi
                // two strands: r(th) = R (1 + e cos 2(th - tw))
                let e: Float = 0.16
                let r = radius * (1 + e * cos(2 * (th - tw)))
                let dr = -radius * e * 2 * sin(2 * (th - tw))
                let dir = N * cos(th) + B * sin(th)
                let tan = -N * sin(th) + B * cos(th)
                let q = p + dir * r
                // normal of the lobed section: perpendicular to d(position)/d(theta) = dr dir + r tan, within the section
                let dq = dir * dr + tan * r
                var nn = simd_normalize(simd_cross(dq, T))
                if simd_dot(nn, dir) < 0 { nn = -nn }
                pos += [q.x, q.y, q.z]; nrm += [nn.x, nn.y, nn.z]
                uv += [along, Float(j) / Float(sides)]
            }
        }
        let ring = UInt32(sides + 1)
        let segs = closed ? n : n - 1
        for i in 0..<segs {
            let i0 = base + UInt32(i) * ring, i1 = base + UInt32((i + 1) % n) * ring
            for j in 0..<UInt32(sides) {
                idx += [i0 + j, i1 + j, i0 + j + 1, i0 + j + 1, i1 + j, i1 + j + 1]
            }
        }
    }

    private func buildVisualNodes(scene: AquariumScene) {
        // the wire: hoop, a short twisted neck where the two ends of the hoop wire meet and become the handle,
        // the handle (up out of the frame), and a small loop at the far end that no one sees
        var pos: [Float] = [], nrm: [Float] = [], uv: [Float] = [], idx: [UInt32] = []
        let hoop = resample(closed: roundedRect(hoopHalf.x, hoopHalf.y, corner, 160), count: 360)
        twistedTube(hoop, closed: true, radius: wireR, pitch: 0.9, sides: 8, into: &pos, &nrm, &uv, &idx)
        var handle: [SIMD3<Float>] = []
        let steps = Int(handleLen / 0.18)
        for i in 0...steps {
            let y = hoopHalf.y - 0.2 + Float(i) / Float(steps) * handleLen
            handle.append(SIMD3(0, y, 0))
        }
        twistedTube(handle, closed: false, radius: handleR, pitch: 1.1, sides: 8, into: &pos, &nrm, &uv, &idx)
        // the neck: a thicker sleeve where wire meets handle
        var neck: [SIMD3<Float>] = []
        for i in 0...20 { neck.append(SIMD3(0, hoopHalf.y - 0.4 + Float(i) * 0.12, 0)) }
        twistedTube(neck, closed: false, radius: handleR * 1.45, pitch: 0.6, sides: 10, into: &pos, &nrm, &uv, &idx)
        func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
            let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / c, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: c * 4)
        }
        let sources = [src(pos, .vertex, 3), src(nrm, .normal, 3), src(uv, .texcoord, 2)]
        let el = SCNGeometryElement(indices: idx, primitiveType: .triangles)
        func wireMaterial(clip: Float, water: Bool) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            // green PVC over the wire, wet: a mid saturated green (it must read against the dark water), glossy
            m.diffuse.contents = AQColor.aq(0.07, 0.36, 0.11)
            m.roughness.contents = NSNumber(value: 0.32)
            m.metalness.contents = NSNumber(value: 0)
            m.clearCoat.contents = NSNumber(value: water ? 0.7 : 0.9)
            m.clearCoatRoughness.contents = NSNumber(value: 0.08)
            let mods: [SCNShaderModifierEntryPoint: String] = [.surface: AquariumNet.clipSurface + AquariumNet.rimBody]
            if water { scene.medium.apply(to: m, extra: mods) } else { m.shaderModifiers = mods }
            m.setValue(NSNumber(value: clip), forKey: "nt_clip")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
            return m
        }
        // the fabric binding the mesh is sewn into, wrapped round the hoop: a matte green tape, thicker than the
        // wire, so the hoop's rectangle reads from the couch
        var bp: [Float] = [], bn: [Float] = [], bu: [Float] = [], bi: [UInt32] = []
        twistedTube(hoop, closed: true, radius: wireR * 1.75, pitch: 2.4, sides: 8, into: &bp, &bn, &bu, &bi)
        func bindingMaterial(clip: Float, water: Bool) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .lambert
            m.diffuse.contents = AQColor.aq(0.08, 0.40, 0.12)
            let mods: [SCNShaderModifierEntryPoint: String] = [.surface: AquariumNet.clipSurface + AquariumNet.rimBody]
            if water { scene.medium.apply(to: m, extra: mods) } else { m.shaderModifiers = mods }
            m.setValue(NSNumber(value: clip), forKey: "nt_clip")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
            return m
        }
        let bSources = [src(bp, .vertex, 3), src(bn, .normal, 3), src(bu, .texcoord, 2)]
        let bEl = SCNGeometryElement(indices: bi, primitiveType: .triangles)
        let gW = SCNGeometry(sources: sources, elements: [el]); gW.materials = [wireMaterial(clip: 1, water: true)]
        let gA = SCNGeometry(sources: sources, elements: [el]); gA.materials = [wireMaterial(clip: -1, water: false)]
        let ww = SCNNode(geometry: gW); ww.name = "net.wire"
        let wa = SCNNode(geometry: gA); wa.name = "net.wire.air"
        let bgW = SCNGeometry(sources: bSources, elements: [bEl]); bgW.materials = [bindingMaterial(clip: 1, water: true)]
        let bgA = SCNGeometry(sources: bSources, elements: [bEl]); bgA.materials = [bindingMaterial(clip: -1, water: false)]
        ww.addChildNode(SCNNode(geometry: bgW)); wa.addChildNode(SCNNode(geometry: bgA))
        waterNode.addChildNode(ww); airNode.addChildNode(wa)
        wireWater = ww; wireAir = wa
        // the mesh
        let weave = AquariumNet.weaveTexture(device: scene.caustics?.device ?? AQSleeveTexture.device)
        func meshMaterial(clip: Float, water: Bool) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .lambert   // matte nylon: no sheen, no specular
            m.diffuse.contents = weave ?? AQColor.aq(0.08, 0.32, 0.1)
            m.diffuse.mipFilter = .linear
            m.diffuse.maxAnisotropy = 16
            m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
            m.roughness.contents = NSNumber(value: 0.85)
            m.metalness.contents = NSNumber(value: 0)
            m.isDoubleSided = true
            m.blendMode = .alpha
            m.transparencyMode = .aOne
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = true
            let mods: [SCNShaderModifierEntryPoint: String] = [.surface: AquariumNet.meshSurface]
            if water { scene.medium.apply(to: m, fragment: AquariumNet.meshFragment, extra: mods) } else { m.shaderModifiers = mods }
            m.setValue(NSNumber(value: clip), forKey: "nt_clip")
            m.setValue(NSNumber(value: scene.tank.waterline), forKey: "nt_waterline")
            return m
        }
        meshWaterMat = meshMaterial(clip: 1, water: true)
        meshAirMat = meshMaterial(clip: -1, water: false)
        do {
            let v: [Float] = [0, 1, -30, 0.01, 1, -30, 0, 1.01, -30]
            let nn: [Float] = [0, 0, 1, 0, 0, 1, 0, 0, 1]
            let t: [Float] = [0, 0, 1, 0, 0, 1]
            func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
                let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
                return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / c, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: c * 4)
            }
            let cc: [Float] = [1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]   // (with a colour source, as the real bag: the same pipeline)
            let g = SCNGeometry(sources: [src(v, .vertex, 3), src(nn, .normal, 3), src(t, .texcoord, 2), src(cc, .color, 4)], elements: [SCNGeometryElement(indices: [UInt32(0), 1, 2], primitiveType: .triangles)])
            g.materials = [meshWaterMat!]
            bagPrimer = g
            let ga = g.copy() as! SCNGeometry
            ga.materials = [meshAirMat!]
            bagPrimerAir = ga
        }
        let bw = SCNNode(); bw.name = "net.bag"; bw.renderingOrder = 12; bw.castsShadow = false
        let ba = SCNNode(); ba.name = "net.bag.air"; ba.renderingOrder = 12; ba.castsShadow = false
        waterNode.addChildNode(bw); airNode.addChildNode(ba)
        bagWater = bw; bagAir = ba
        ww.castsShadow = true
        updateBagGeometry()
        // out of the mirror passes above the water (as the sleeve's air copy)
        airNode.enumerateHierarchy { n, _ in n.categoryBitMask = 1 }
    }

    /// Nodes for `AquariumScene.registerWarmup`: the wire and binding (water and air variants), the bag primers
    /// with both mesh materials, the drops primer.
    func warmupNodes() -> [SCNNode] {
        var out: [SCNNode] = []
        for w in [wireWater, wireAir].compactMap({ $0 }) { let c = w.clone(); c.simdScale = SIMD3(repeating: 1); out.append(c) }
        for g in [bagPrimer, bagPrimerAir].compactMap({ $0 }) { out.append(SCNNode(geometry: g)) }
        if let d = drops.primerGeometry { out.append(SCNNode(geometry: d)) }
        return out
    }

    /// Per-frame visuals: the hoop's transform, the bag's mesh, the drops.
    func updateVisuals(camera: SIMD3<Float>) {
        guard buildVisuals else { return }
        if active {
            for n in [wireWater, wireAir] { n?.simdPosition = hoopC; n?.simdOrientation = hoopQ; n?.simdScale = SIMD3(repeating: 1) }
            wireAir?.isHidden = false
            // the bag above the water only while some of it is
            bagAirNeeded = P.contains { $0.y > tank.waterline - 0.5 }
            updateBagGeometry()
        } else {
            if wireWater?.simdScale.x ?? 0 > 0.5 { park() }
        }
        drops.updateGeometry(camera: camera)
    }

    /// The bag's mesh: the cloth grid refined twice over (a four-point subdivision round the bag and down it, so
    /// the folds are smooth curves, not facets), smooth normals, the apex fan.
    private func updateBagGeometry() {
        let R = AquariumNet.ringN, K = AquariumNet.rings
        func fp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) -> SIMD3<Float> { (b + c) * (9.0 / 16) - (a + d) * (1.0 / 16) }
        func fp2(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) -> SIMD2<Float> { (b + c) * (9.0 / 16) - (a + d) * (1.0 / 16) }
        // round the bag (closed)
        let R2 = R * 2
        var A = [SIMD3<Float>](repeating: .zero, count: (K + 1) * R2)
        var Auv = [SIMD2<Float>](repeating: .zero, count: (K + 1) * R2)
        for k in 0...K {
            for i in 0..<R {
                let g = { (j: Int) -> Int in k * R + ((j % R) + R) % R }
                A[k * R2 + 2 * i] = P[g(i)]
                A[k * R2 + 2 * i + 1] = fp(P[g(i - 1)], P[g(i)], P[g(i + 1)], P[g(i + 2)])
                Auv[k * R2 + 2 * i] = uvs[g(i)]
                // (the seam: u runs on past the last point rather than back to 0)
                let u0 = uvs[g(i)], u1 = i == R - 1 ? SIMD2(uvs[g(i)].x + (uvs[g(i)].x - uvs[g(i - 1)].x), uvs[g(i)].y) : uvs[g(i + 1)]
                Auv[k * R2 + 2 * i + 1] = (u0 + u1) * 0.5
            }
        }
        // down the bag (open ends: clamped)
        let rows = 2 * K + 1
        let n = rows * R2 + 1
        var V = [SIMD3<Float>](repeating: .zero, count: n)
        var T = [SIMD2<Float>](repeating: .zero, count: n)
        for r in 0..<rows {
            for i in 0..<R2 {
                if r % 2 == 0 { V[r * R2 + i] = A[(r / 2) * R2 + i]; T[r * R2 + i] = Auv[(r / 2) * R2 + i]; continue }
                let k = r / 2
                let km = max(0, k - 1), kp = min(K, k + 2)
                V[r * R2 + i] = fp(A[km * R2 + i], A[k * R2 + i], A[(k + 1) * R2 + i], A[kp * R2 + i])
                T[r * R2 + i] = fp2(Auv[km * R2 + i], Auv[k * R2 + i], Auv[(k + 1) * R2 + i], Auv[kp * R2 + i])
            }
        }
        V[n - 1] = P[P.count - 1]; T[n - 1] = uvs[uvs.count - 1]
        if bagTris.isEmpty {
            for r in 0..<(rows - 1) {
                for i in 0..<R2 {
                    let a = UInt32(r * R2 + i), b = UInt32(r * R2 + (i + 1) % R2), c = UInt32((r + 1) * R2 + i), d = UInt32((r + 1) * R2 + (i + 1) % R2)
                    bagTris += [a, c, b, b, c, d]
                }
            }
            for i in 0..<R2 { bagTris += [UInt32((rows - 1) * R2 + i), UInt32(n - 1), UInt32((rows - 1) * R2 + (i + 1) % R2)] }
        }
        var acc = [SIMD3<Float>](repeating: .zero, count: n)
        var t = 0
        while t < bagTris.count {
            let a = Int(bagTris[t]), b = Int(bagTris[t + 1]), c = Int(bagTris[t + 2])
            let fn = simd_cross(V[b] - V[a], V[c] - V[a])
            acc[a] += fn; acc[b] += fn; acc[c] += fn
            t += 3
        }
        var pos = [Float](); pos.reserveCapacity(n * 3)
        var nrm = [Float](); nrm.reserveCapacity(n * 3)
        var uv = [Float](); uv.reserveCapacity(n * 2)
        for i in 0..<n {
            pos += [V[i].x, V[i].y, V[i].z]; uv += [T[i].x, T[i].y]
            let v = simd_length(acc[i]) > 1e-6 ? simd_normalize(acc[i]) : SIMD3<Float>(0, 1, 0)
            nrm += [v.x, v.y, v.z]
        }
        func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
            let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / c, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: c * 4)
        }
        // the two seams down the bag's sides (and the double-stitched bottom): darker, the mesh folded over
        if bagColors.isEmpty {
            for i in 0..<n {
                if i == n - 1 { bagColors += [0.6, 0.6, 0.6, 1]; continue }
                let col = i % R2
                let seam = col == 0 || col == R2 / 2 || col == 1 || col == R2 / 2 + 1 || col == R2 - 1 || col == R2 / 2 - 1
                let w: Float = (col == 0 || col == R2 / 2) ? 0.5 : 0.75
                let v: Float = seam ? w : 1
                bagColors += [v, v, v, 1]
            }
        }
        let sources = [src(pos, .vertex, 3), src(nrm, .normal, 3), src(uv, .texcoord, 2), src(bagColors, .color, 4)]
        let el = SCNGeometryElement(indices: bagTris, primitiveType: .triangles)
        if let m = meshWaterMat { let g = SCNGeometry(sources: sources, elements: [el]); g.materials = [m]; bagWater?.geometry = g }
        if let m = meshAirMat, bagAirNeeded { let g = SCNGeometry(sources: sources, elements: [el]); g.materials = [m]; bagAir?.geometry = g }
        else if bagAir?.geometry !== bagPrimerAir { bagAir?.geometry = bagPrimerAir }
    }
    private var bagTris: [UInt32] = []
    private var bagColors: [Float] = []

    /// The knitted mesh, one tile of 4 x 4 cells: thin round threads, a knot at each crossing, holes clear.
    /// Mipmapped (box-filtered down to a flat veil), so at couch size it is an even translucent green with no
    /// moire; near, the weave shows. Colour is the thread's in the holes too, so the filtering never darkens it.
    static func weaveTexture(device: MTLDevice?) -> MTLTexture? {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        let N = 128, cell = 32
        var px = [UInt8](repeating: 0, count: N * N * 4)
        for y in 0..<N {
            for x in 0..<N {
                let fx = Float(x % cell) + 0.5, fy = Float(y % cell) + 0.5
                // knitted mesh: the threads wander a little (a knit is not a grid)
                let cx = Float(x / cell), cy = Float(y / cell)
                let jx = 1.2 * sin(cy * 2.1 + Float(y) * 0.19), jy = 1.2 * sin(cx * 1.7 + Float(x) * 0.21)
                let dx = min(abs(fx - 2 - jx), abs(fx - Float(cell) - 2 - jx)), dy = min(abs(fy - 2 - jy), abs(fy - Float(cell) - 2 - jy))
                let w: Float = 2.9   // thread half-width (px of 32 per 2 mm cell: about 0.33 mm threads)
                let tv = max(0, 1 - dx / w), th = max(0, 1 - dy / w)
                let knot = max(0, 1 - simd_length(SIMD2(dx, dy)) / (w * 1.9))
                var a = max(max(tv, th), knot)
                a = min(1, a * 1.6)
                // round thread: brighter along its middle
                let shade = 0.7 + 0.3 * max(tv * tv, th * th, knot)
                let var0 = 0.9 + 0.1 * sin(cx * 3.7 + cy * 5.3)
                let o = (y * N + x) * 4
                // linear albedo of dyed green nylon about (0.05, 0.30, 0.08)
                let r: Float = 0.022 * shade * var0, g: Float = 0.20 * shade * var0, b: Float = 0.045 * shade * var0
                func enc(_ v: Float) -> UInt8 { let s = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055; return UInt8(max(0, min(255, s * 255 + 0.5))) }
                px[o] = enc(r); px[o + 1] = enc(g); px[o + 2] = enc(b); px[o + 3] = UInt8(max(0, min(255, a * 255 + 0.5)))
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: N, height: N, mipmapped: true)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, N, N), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: N * 4) }
        if let cb = queue.makeCommandBuffer(), let bl = cb.makeBlitCommandEncoder() {
            bl.generateMipmaps(for: t); bl.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        return t
    }

    /// The water's medium for the see-through mesh (QA D15): the in-scattered haze is added in proportion to the
    /// mesh's coverage (the output is premultiplied). The opaque variant added all of it, so in the dark, hazy tanks
    /// (Jellyfish, Moon Pool) the bag read as an opaque dark blue sheet.
    static let meshFragment = AQShaders.mediumFunctions + "\n" + """

    #pragma arguments
    """
        + "\n" + AQShaders.mediumArguments + "\n" + """

    #pragma body
    """
        + "\n" + AQShaders.worldPos + "\n" + """
    float3 nt_h = aq_medium(float3(0.0), aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    float3 nt_t = aq_medium(float3(1.0), aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0) - nt_h;
    _output.color.rgb = _output.color.rgb * nt_t + nt_h * _output.color.a;
    """

    /// Wire: clip at the waterline (the copy in the water draws below it, the copy in the air above it).
    static let clipSurface = """
    #pragma arguments
    float nt_clip;
    float nt_waterline;
    #pragma body
    if (nt_clip != 0.0) {
        float nt_wy = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
        if (nt_clip * (nt_wy - nt_waterline) > 0.0) discard_fragment();
    }
    """

    /// A rim from the tank light along the silhouette of the wire and tape (appended to `clipSurface`'s body), so
    /// the frame and handle read against the dark water.
    static let rimBody = """

    {
        float nt_r = pow(1.0 - abs(dot(normalize(_surface.normal), normalize(_surface.view))), 2.5);
        _surface.emission.rgb += nt_r * float3(0.05, 0.16, 0.07);
    }
    """

    /// Mesh: clip, and the threads close up toward grazing (seen edge-on, a fine mesh is nearly opaque: the folds
    /// and the bag's outline read darker, as a real net does); a little wet sheen.
    static let meshSurface = """
    #pragma arguments
    float nt_clip;
    float nt_waterline;
    #pragma body
    if (nt_clip != 0.0) {
        float nt_wy = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
        if (nt_clip * (nt_wy - nt_waterline) > 0.0) discard_fragment();
    }
    {
        float nt_c = abs(dot(normalize(_surface.normal), normalize(_surface.view)));
        float nt_g = pow(1.0 - nt_c, 2.2);
        float nt_a = _surface.diffuse.a;
        _surface.diffuse.a = clamp(mix(nt_a, max(nt_a, 0.85), nt_g * 0.6), 0.0, 1.0);
    }
    """
}

/// Water drops in the air above the tank: drips off the net and the album, the crown of a splash. Ballistic,
/// drawn as small streaks facing the camera (true depth, in `airRoot`); each one that falls back in is gone (a
/// ripple now and then, see `AquariumNet.dropHitsWater`).
final class AquariumAirDrops {
    struct Drop { var p: SIMD3<Float>; var v: SIMD3<Float>; var r: Float; var age: Float }
    private(set) var drops: [Drop] = []
    let node = SCNNode()
    private let material: SCNMaterial?
    private let tank: AquariumTankSpec
    /// One transparent quad inside the sand while there are no drops (the material stays compiled).
    private lazy var primer: SCNGeometry? = {
        guard let m = material else { return nil }
        let v: [Float] = [0, 1, -30, 0.01, 1, -30, 0, 1.01, -30, 0.01, 1.01, -30]
        let t: [Float] = [0, 0, 1, 0, 0, 1, 1, 1]
        let c: [Float] = [1, 1, 1, 0, 1, 1, 1, 0, 1, 1, 1, 0, 1, 1, 1, 0]
        func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ k: Int) -> SCNGeometrySource {
            let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / k, usesFloatComponents: true, componentsPerVector: k, bytesPerComponent: 4, dataOffset: 0, dataStride: k * 4)
        }
        let g = SCNGeometry(sources: [src(v, .vertex, 3), src(t, .texcoord, 2), src(c, .color, 4)], elements: [SCNGeometryElement(indices: [UInt32(0), 1, 2, 1, 3, 2], primitiveType: .triangles)])
        g.materials = [m]
        return g
    }()
    var primerGeometry: SCNGeometry? { primer }
    let maxDrops = 900
    var count: Int { drops.count }
    /// The tank's light (the mood): drops are self-lit sprites, dimmed with it (QA D8).
    var lightLevel: Float = 1

    init(tank: AquariumTankSpec, device: MTLDevice?, visuals: Bool) {
        self.tank = tank
        node.name = "net.drops"
        node.renderingOrder = 14
        node.castsShadow = false
        if visuals {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = AquariumAirDrops.dropTexture(device: device) ?? AQColor.aq(0.8, 0.9, 1)
            m.blendMode = .alpha
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = true
            m.isDoubleSided = true
            material = m
        } else { material = nil }
    }

    func emit(p: SIMD3<Float>, v: SIMD3<Float>, r: Float) {
        guard drops.count < maxDrops else { return }
        drops.append(Drop(p: p, v: v, r: r, age: 0))
    }

    func step(dt: Float, waterline: Float, hit: (SIMD3<Float>, Float) -> Void) {
        guard !drops.isEmpty else { return }
        var out: [Drop] = []; out.reserveCapacity(drops.count)
        for var d in drops {
            d.age += dt
            d.v.y -= 981 * dt
            d.v *= exp(-dt * 0.3)
            d.p += d.v * dt
            if d.p.y < waterline && d.v.y < 0 { hit(d.p, d.r); continue }
            if d.age > 3 || abs(d.p.x) > tank.width / 2 + 5 { continue }
            out.append(d)
        }
        drops = out
    }

    func updateGeometry(camera: SIMD3<Float>) {
        guard let m = material else { return }
        if drops.isEmpty { if node.geometry !== primer { node.geometry = primer }; return }
        var pos = [Float](), uv = [Float](), col = [Float]()
        pos.reserveCapacity(drops.count * 12); uv.reserveCapacity(drops.count * 8); col.reserveCapacity(drops.count * 16)
        var idx = [UInt32](); idx.reserveCapacity(drops.count * 6)
        for (i, d) in drops.enumerated() {
            let toCam = simd_normalize(camera - d.p)
            let sp = simd_length(d.v)
            // a streak along its motion (motion blur at 1/60 s), never shorter than the drop
            var along = sp > 1 ? d.v / sp : SIMD3<Float>(0, 1, 0)
            along -= toCam * simd_dot(along, toCam)
            along = simd_length(along) > 1e-3 ? simd_normalize(along) : SIMD3(0, 1, 0)
            let side = simd_normalize(simd_cross(along, toCam))
            let len = max(d.r * 2, sp / 60 * 0.9)
            let w = d.r
            let c0 = d.p - along * len * 0.5, c1 = d.p + along * len * 0.5
            for (q, uu, vv) in [(c0 - side * w, Float(0), Float(0)), (c0 + side * w, 1, 0), (c1 - side * w, 0, 1), (c1 + side * w, 1, 1)] {
                pos += [q.x, q.y, q.z]; uv += [uu, vv]
            }
            let a = min(1, d.age * 30) * (0.55 + 0.45 * min(1, d.r / 0.2)) * lightLevel
            for _ in 0..<4 { col += [1, 1, 1, a] }
            let b = UInt32(i * 4)
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
            let d = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: d, semantic: s, vectorCount: a.count / c, usesFloatComponents: true, componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: c * 4)
        }
        let g = SCNGeometry(sources: [src(pos, .vertex, 3), src(uv, .texcoord, 2), src(col, .color, 4)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        g.materials = [m]
        node.geometry = g
    }

    /// A drop seen against the dark: a bright rim and a highlight, clear in the middle (it refracts what is
    /// behind it), soft at the ends of its streak.
    static func dropTexture(device: MTLDevice?) -> MTLTexture? {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        let W = 32, Hh = 64
        var px = [UInt8](repeating: 0, count: W * Hh * 4)
        for y in 0..<Hh { for x in 0..<W {
            let u = (Float(x) + 0.5) / Float(W) * 2 - 1, v = (Float(y) + 0.5) / Float(Hh) * 2 - 1
            let r = abs(u)
            let ends = max(0, 1 - pow(abs(v), 3))
            let rim = exp(-pow((r - 0.75) / 0.18, 2))
            let hi = exp(-(pow((u + 0.3) / 0.22, 2) + pow((v + 0.35) / 0.3, 2)))
            let core = r < 1 ? 0.18 * (1 - r) : 0
            let a = min(1, (rim * 0.8 + hi + core) * ends) * (r < 1 ? 1 : 0)
            let o = (y * W + x) * 4
            let l = UInt8(min(255, 200 + 55 * hi))
            px[o] = l; px[o + 1] = l; px[o + 2] = UInt8(min(255, Int(l) + 10)); px[o + 3] = UInt8(a * 255)
        } }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: W, height: Hh, mipmapped: true)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, W, Hh), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: W * 4) }
        if let cb = queue.makeCommandBuffer(), let bl = cb.makeBlitCommandEncoder() { bl.generateMipmaps(for: t); bl.endEncoding(); cb.commit(); cb.waitUntilCompleted() }
        return t
    }
}
