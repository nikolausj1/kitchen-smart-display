import Foundation
import SceneKit
import Metal
import simd

/// The aquarium net that scoops the old album out when a new song starts (round 4; rebuilt in the overnight build,
/// Justin 2026-11-20: "The net is way too small to make it look realistic that it's actually pulling that album out
/// of the water... Making a bigger, more realistic net that actually does get the album inside the net").
///
/// What it is: a big rectangular net scaled to the album: a 56 x 53 cm hoop of plastic-coated wire in a fabric
/// binding (the album is 47 cm square, so the frame is clearly wider than it on every side), a short neck where the
/// two ends of the wire twist into the handle, bent 22 degrees toward the bag side (as on the big angled pond and
/// tank nets: the hoop can be laid back over something on the bottom while the handle still leaves steeply through
/// the top of the picture), and a soft, deep bag of fine green mesh: a verlet cloth (40 points round x 8 rings and an
/// apex) hung from the hoop. In the water it is nearly weightless and dragged by the water, so it trails and billows;
/// in the air it hangs under its own weight and the album's, and drips.
///
/// What it does (a person scooping a board off the bottom), every step checked so nothing passes through anything:
/// 1. in through the surface in front of the album, the hoop facing it;
/// 2. over its top edge: the top bar goes over and behind the edge, the hoop leaning back over the album like a lid,
///    its bottom bar on the gravel in front of the album's foot (the top of the album is in the bag);
/// 3. the pull: the hoop draws the top edge forward, the album comes off its lean about its foot to just past upright;
/// 4. the scoop: the hoop swings up toward upright while its bottom bar scrapes back along the gravel (silt puffs) and
///    slides under the album's foot, which rides up onto the bar: the whole album is now in the bag;
/// 5. the lift: up, the album sliding forward off the bar and down into the bag, its foot swinging forward, the mesh
///    stretched round it and sagging under its weight; through the surface with the bag streaming and the album in it,
///    and out of the top of the frame.
/// The whole visit is planned and checked against the album, the gravel, wood and stone and the glass when it starts
/// (`plan`): the hoop, the binding and the handle under the water never meet any of them, and the album never meets the
/// frame. If no plan passes (a flat album, one too close to the front glass or a wall, a stone in the way), `start`
/// returns false and the owner takes the album with the pull instead. Seeded per song: how far it leans the hoop, the
/// pace, a hand's drift and tremor. Everything runs on a fixed 120 Hz step from the scene clock.
final class AquariumNet {
    enum Style: String, CaseIterable { case clean, careful }

    // The net (true cm). The hoop lies in local x/y (x the long side, y toward the handle), the bag hangs along local
    // -z (the contract's frame, `AquariumNetState`), the mouth faces +z.
    let hoopHalf = SIMD2<Float>(28, 26.5)
    let bagDepth: Float = 30
    let corner: Float = 3.0
    let wireR: Float = 0.3            // 6 mm coated wire
    var bindR: Float { wireR * 1.9 }  // the fabric binding round it, about 11 mm
    let handleR: Float = 0.6          // the twisted handle, 12 mm across
    let handleLen: Float = 170
    /// The neck: the handle leaves the top bar this far (rad) out of the hoop's plane, toward the bag side.
    let neck: Float = 0.38

    // cloth
    static let ringN = 40
    static let rings = 8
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
    /// Why the last `start` refused (for the log).
    private(set) var refusal = ""

    // the plan
    private var c0 = SIMD3<Float>(repeating: 0), q0 = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    private var pivot = SIMD3<Float>(repeating: 0), tipAxis = SIMD3<Float>(1, 0, 0)
    private var nh = SIMD3<Float>(0, 0, 1), rh = SIMD3<Float>(1, 0, 0)
    private var half: Float = 23.5, thick: Float = 0.55
    private var timeScale: Float = 1
    private var delta: Float = 0.21
    /// The second way (the album's foot close to the front glass leaves no room for a hoop laid back in front of it):
    /// the bottom bar catches the top edge from above, pulls it upright, then the hoop slides down behind the album
    /// and its bottom bar comes forward under the foot.
    private var behind = false
    /// Hook and scoop (lead, overnight follow-up): the album rests too close to the front glass for the hoop to get
    /// round it, so the rim hooks its top edge, tips it off its lean and drags it, hanging from the rim, out to an
    /// open-water point (`sIdx` picks one), where the hoop slides down behind it and under it.
    private var scoopOpen = false
    private var sIdx = 0
    private var tC: Float = 0
    private var carryFrom = (B: SIMD3<Float>(repeating: 0), b: Float(1.5))
    private var carryTo = (B: SIMD3<Float>(repeating: 0), b: Float(1.5))
    private var relCarry0 = (x: SIMD3<Float>(repeating: 0), q: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
    private var relHang = (x: SIMD3<Float>(repeating: 0), q: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
    /// The hoop off centre along the album's width (cm, at most 3.4: the album still clears the side bars), so it
    /// keeps off an end wall.
    private var lat: Float = 0
    private let slide: Float = 5
    private var eRock: Float = 0.8
    private var thetaUp: Float = 0
    private var tA: Float = 0, tH0: Float = 0, tH: Float = 0, tP0: Float = 0, tP1: Float = 0
    private var tS0: Float = 0, tS1: Float = 0, tL0: Float = 0, tEnd: Float = 0
    private var keys: [(t: Float, p: SIMD3<Float>, b: Float, stop: Bool)] = []
    private var pullEnd = (B: SIMD3<Float>(repeating: 0), b: Float(1.4))
    private var scoopEnd = (B: SIMD3<Float>(repeating: 0), b: Float(1.5))
    private var albumUp = (x: SIMD3<Float>(repeating: 0), q: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
    private var liftScoop: Float = 0           // the album raised onto the bottom bar at the end of the scoop (cm)
    private var relScoop = (x: SIMD3<Float>(repeating: 0), q: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)))
    private var hangGamma: Float = 0.3         // the hanging album's foot swung toward the bag side (rad)
    private var liftBack: Float = 0            // net-3: drawn back from the front glass as the lift starts (cm)
    private let hangFwd: Float = 3.5           // off the bar into the bag (cm)
    private let hangSag: Float = 13             // down into the bag in the water (cm); more in the air
    private var liftSpeed: Float = 30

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
    private var scrapeClock: Float = 0
    private var prevAlbum: (x: SIMD3<Float>, q: simd_quatf)?

    // the world (set by the owner each step)
    var sand: (Float, Float) -> Float = { _, _ in 0 }
    /// Distance to wood and stone (the owner's baked field), so the bag drapes over a branch instead of through it.
    var hard: (SIMD3<Float>) -> Float = { _ in 1e3 }
    /// Soft bodies the visit must keep clear of (the reef's host anemone): centre, radius.
    var avoid: [(SIMD3<Float>, Float)] = []
    private var tickN = 0
    private var hardSkip = [Int](repeating: 0, count: 512)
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

    /// The light over the tank: the visit keeps in front of it (`validate`).
    let fixture: AquariumTank.Fixture

    init(scene: AquariumScene, buildVisuals: Bool) {
        tank = scene.tank
        fixture = AquariumTank.fixture(scene.tank)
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

    /// Seeded choices for one song's visit. Overrides for filming: AQ_NET_STYLE=clean|careful, AQ_NET_SIDE=1|-1,
    /// AQ_NET_CATCH=none|nearMiss. (The big net catches no fish in its bag: the plan is none or a near miss.)
    static func choose(seed: UInt64) -> (Style, Float, AquariumNetState.CatchPlan) {
        var r = AquariumRandom(seed: seed).fork("net.plan")
        let env = ProcessInfo.processInfo.environment
        var style: Style = r.unit() < 0.55 ? .clean : .careful
        var side: Float = r.unit() < 0.5 ? 1 : -1
        var plan: AquariumNetState.CatchPlan = r.unit() < 0.55 ? .none : .nearMiss
        if let s = env["AQ_NET_STYLE"].flatMap(Style.init(rawValue:)) { style = s }
        if let s = env["AQ_NET_SIDE"].flatMap(Float.init) { side = s < 0 ? -1 : 1 }
        switch env["AQ_NET_CATCH"] ?? "" {
        case "none": plan = .none
        case "nearMiss": plan = .nearMiss
        default: break
        }
        return (style, side, plan)
    }

    /// Start a visit for `album` (resting) at scene time `time`. False (and nothing changes) when no checked plan
    /// exists for this album: the owner uses the pull instead.
    func start(album s: AquariumSleeveDrop.Sleeve, at time: Float, seed: UInt64, half: Float, thick: Float) -> Bool {
        self.half = half; self.thick = thick
        pend = 0; pendV = 0
        let (st, sd, cp) = AquariumNet.choose(seed: seed)
        style = st; side = sd; catchPlan = cp
        rng = AquariumRandom(seed: seed).fork("net.motion")
        for i in wob.indices { wob[i] = rng.range(0, 6.283) }
        timeScale = style == .clean ? rng.range(0.9, 1.0) : rng.range(1.08, 1.2)
        liftSpeed = style == .clean ? 31 : 26
        c0 = s.body.x; q0 = s.body.q
        // try the seeded lean of the hoop first, then the others
        let first = rng.range(0.17, 0.24)
        var ok = false
        refusal = ""
        var why: [String] = []
        // 1. scooped where it lies from the front; 2. from above and behind: the bottom bar over the top edge tips
        // it upright on its foot, the hoop slides down behind it and the bar comes under its foot. (net-3, lead's
        // rule: the album moves only while the rim or the bag is visibly on it, and never rises above what holds
        // it. The old hook-and-scoop carry, the album hanging under the bottom bar by its top edge and drifting up
        // to a hoop that waited near the surface, broke that rule and is no longer tried.)
        let tries: [(Bool, Float, Int)] = [(false, first, -1), (false, 0.13, -1), (true, first, -1), (true, 0.13, -1)]
        for (bh, d, si) in tries {
            behind = bh; delta = d; scoopOpen = si >= 0; sIdx = max(0, si)
            if plan() && validate() { ok = true; break }
            why.append((bh ? "from behind: " : "from the front: ") + refusal)
        }
        refusal = why.joined(separator: "; ")
        if !ok {
            if log { print(String(format: "  net: no clean plan for album %d at (%.1f, %.1f, %.1f): %@; the pull takes it", s.id, c0.x, c0.y, c0.z, refusal)) }
            return false
        }
        album = s
        active = true
        albumOut = false
        albumHiddenTime = -1
        maxGripGap = 0
        startTime = time
        sceneTime = time
        endTime = -1
        clock = 0; holdUsed = 0; acc = 0
        footOnSand = true
        hoopWasUnder = false
        albumWasCrossing = false
        prevAlbum = nil
        pend = 0; pendV = 0; prevHoopV = .zero
        // the hoop and the bag start above the water, the bag hanging
        let p0 = poseAt(0)
        hoopC = p0.hc; hoopQ = p0.hq; prevHoopC = p0.hc; hoopV = .zero
        for i in P.indices {
            let w = p0.hc + p0.hq.act(restLocal[i])
            P[i] = SIMD3(w.x, min(w.y, p0.hc.y - hoopHalf.y - 1 - Float(i / AquariumNet.ringN) * 3), w.z)
            Q[i] = P[i]; wet[i] = 99
        }
        print(String(format: "Aquarium: net plan %@, album %d at (%.1f, %.1f, %.1f), t=%.2f; hook %.2f s, pull %.2f, scoop %.2f, lift %.2f, end %.2f s (hoop lean %.0f deg off the album, top bar %.1f cm over its edge)",
                     style.rawValue + (behind ? " from behind" : " from the front"), s.id, c0.x, c0.y, c0.z, time, tH, tP1, tS1, tL0, tEnd, delta * 180 / .pi, eRock))
        fflush(stdout)
        return true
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

    // MARK: geometry of the plan

    private let Y = SIMD3<Float>(0, 1, 0)

    /// The hoop's frame for a lean `b` (rad from horizontal, toward the back for b < pi/2) facing the album: x the
    /// long side, y in the hoop's plane toward the handle, z (the mouth) toward the album.
    private func hoopFrame(_ b: Float, yaw: Float = 0) -> simd_quatf {
        var f = nh
        if yaw != 0 { f = simd_quatf(angle: yaw, axis: Y).act(f) }
        let Yh = -f * cos(b) + Y * sin(b)
        let Zh = -f * sin(b) - Y * cos(b)
        let X = simd_cross(Yh, Zh)
        let q = simd_quatf(simd_float3x3(columns: (X, Yh, Zh)))
        // turned in its own plane with the album's roll (it rests with one corner a little lower on the gravel)
        return roll == 0 ? q : simd_quatf(angle: roll, axis: Zh) * q
    }
    private var roll: Float = 0

    /// The handle's direction (hoop local): out of the top bar, leaning toward the bag side by the neck's bend.
    var handleLocal: SIMD3<Float> { SIMD3(0, cos(neck), -sin(neck)) }

    /// The album turned forward by `th` about its foot (kept on the sand and off the glass).
    private func tipPose(_ th: Float) -> (SIMD3<Float>, simd_quatf) {
        let r = simd_quatf(angle: th, axis: tipAxis)
        let q = r * q0
        var x = pivot + r.act(c0 - pivot)
        // from behind, the pull also drags its foot a few cm toward the room (off the stone it leaned on)
        // (net-3: not when the foot is already close to the front glass: there it only puts the album on it)
        if behind && !scoopOpen && thetaUp > 0.01 {
            let footZ = (pivot.z)
            let room = Swift.max(0, Swift.min(slide, -footZ - 8))
            x += nh * (room * aqSmoothstep(0.25, 1.0, th / thetaUp))
        }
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

    /// The highest gravel under the hoop's bottom bar (it lies along the album's width), so no part of the bar is in it.
    private func barSand(_ B: SIMD3<Float>) -> Float {
        var m: Float = -1e3
        for i in 0...8 {
            let s = (Float(i) / 8 * 2 - 1) * (hoopHalf.x - corner * 0.5)
            let p = B + rh * (s + lat)
            m = max(m, sand(p.x, p.z))
        }
        return m
    }

    /// The album's lean (rad from horizontal; pi/2 upright, more once it is past upright toward the room).
    private func leanOf(_ q: simd_quatf) -> Float {
        let u = q.act(Y)
        return atan2(u.y, -simd_dot(u, nh))
    }

    /// The hoop during the pull, hooked over the album's top edge at tip `th`: its top bar behind and `eLow` or more
    /// above the edge, leaning back `delta` less than the album, or steeper where the front glass needs it, its
    /// bottom bar on the gravel or above it. `ok` false when the glass leaves no lean that keeps the top in the bag.
    private func pullHoop(_ th: Float, eLow: Float) -> (B: SIMD3<Float>, b: Float, ok: Bool) {
        let (x, q) = tipPose(th)
        let u = q.act(Y), n = q.act(SIMD3(0, 0, 1))
        let T = x + u * half
        let a = leanOf(q)
        let ht0 = T - n * (bindR + 0.5)
        let L = 2 * hoopHalf.y
        let zlim: Float = -1.2 - bindR - abs(rh.z) * hoopHalf.x
        var bGlass: Float = 0
        if nh.z > 1e-3 {
            let c = (zlim - ht0.z) / (L * nh.z)
            bGlass = c >= 1 ? 0 : (c <= -1 ? .pi : acos(c))
        }
        let b = max(a - delta, bGlass)
        let ok = b <= a - 0.02
        let bxz = ht0 + nh * (L * cos(b))
        let sB = barSand(bxz)
        let eG = (sB + bindR + 0.3 + L * sin(b)) - ht0.y
        let e = max(eLow, eG)
        let ht = ht0 + Y * e
        let B = ht + nh * (L * cos(b)) - Y * (L * sin(b))
        return (B, b, ok)
    }

    /// From behind: the bottom bar sits just over the album's top edge (`eLow` above it), the hoop above the album
    /// leaning back `delta` less than it would to lie along it (so its top stays off the stone behind).
    private func pullHoopB(_ th: Float, eLow: Float) -> (B: SIMD3<Float>, b: Float, ok: Bool) {
        let (x, q) = tipPose(th)
        let u = q.act(Y), n = q.act(SIMD3(0, 0, 1))
        let T = x + u * half
        let a = leanOf(q)
        // (net-3: the bar sits on the edge's back corner, a few millimetres off, so it is seen pushing it over)
        let B = T + u * (bindR + 0.25 + eLow) - n * (thick / 2 + bindR * 0.5)
        // (net-3: held between 77 and 85 degrees, leaning back a little: never forward over the front glass, and
        // steep enough that its top bar stays in the open strip in front of the light)
        let b = max(1.35, min(1.48, a + delta * 0.5))
        return (B, b, true)
    }

    private func pullPose(_ th: Float, eLow: Float) -> (B: SIMD3<Float>, b: Float, ok: Bool) {
        behind ? pullHoopB(th, eLow: eLow) : pullHoop(th, eLow: eLow)
    }

    /// Plan the visit against the album's resting pose. False when the album cannot be scooped (flat, or the glass).
    private func plan() -> Bool {
        let k = timeScale
        let wl = tank.waterline
        let u0 = q0.act(Y), n0 = q0.act(SIMD3(0, 0, 1)), r0 = q0.act(SIMD3(1, 0, 0))
        // (a flat album has no top edge to hook: the pull takes it)
        guard u0.y > 0.55, n0.z > 0.05 else { refusal = "flat or facing away"; return false }
        // (the host anemone's tentacle crown spreads well past its published radius: near it, the pull takes the
        // album; seen on Night Reef, where the hoop brushed the crown on the spire behind the album)
        for (ac, ar) in avoid where simd_length(SIMD2(ac.x - c0.x, ac.z - c0.z)) < ar + 45 { refusal = "the host anemone is next to the album"; return false }
        var nn = SIMD3<Float>(n0.x, 0, n0.z); nn = simd_length(nn) > 0.1 ? simd_normalize(nn) : SIMD3(0, 0, 1)
        var rr = SIMD3<Float>(r0.x, 0, r0.z); rr = simd_length(rr) > 0.1 ? simd_normalize(rr) : SIMD3(1, 0, 0)
        nh = nn; rh = rr
        tipAxis = rh
        roll = 0
        if !behind { do {
            let X = hoopFrame(1.2).act(SIMD3(1, 0, 0)), Zh = hoopFrame(1.2).act(SIMD3(0, 0, 1))
            var r = r0 - Zh * simd_dot(r0, Zh)
            if simd_dot(r, X) < 0 { r = -r }
            if simd_length(r) > 0.1 { r = simd_normalize(r); roll = max(-0.2, min(0.2, atan2(simd_dot(simd_cross(X, r), Zh), simd_dot(X, r)))) }
        } }   // (net-3: from behind the hoop stays level: rolled, its low corner dug into the gravel behind the album)
        pivot = c0 - u0 * half
        let a0 = asin(max(-1, min(1, u0.y)))
        // just past upright (2 degrees toward the room): it falls toward the bag, not back onto its stone
        thetaUp = (Float.pi / 2 - a0) + 0.035
        // (hook and scoop: tipped only part way off its lean before it is drawn out)
        if scoopOpen { thetaUp = (Float.pi / 2 - a0) * 0.45 }
        // the hook: the top bar over the edge, raised until it is clear of the stone the album leans on
        eRock = -1
        var e: Float = behind ? 0 : 0.8
        while e <= 14 {
            let h = pullPose(0, eLow: e)
            if !h.ok { refusal = "front glass at the hook"; return false }
            let q = hoopFrame(h.b)
            let ht = behind ? h.B : h.B + q.act(SIMD3(0, 2 * hoopHalf.y, 0))
            var clear = true
            for i in 0...8 {
                let s = (Float(i) / 8 * 2 - 1) * (hoopHalf.x - corner)
                if hard(ht + q.act(SIMD3(s, 0, 0))) < bindR + 0.25 { clear = false; break }
            }
            if clear { eRock = e; break }
            e += 0.5
        }
        if eRock < 0 { refusal = "stone over the top edge"; return false }
        let hook = pullPose(0, eLow: eRock)
        let qHook = hoopFrame(hook.b)
        let cHook = hook.B + qHook.act(SIMD3(0, hoopHalf.y, 0))
        // the end of the pull, and the end of the scoop: the bottom bar under the album's foot
        let pe = pullPose(thetaUp, eLow: behind ? 0 : 0.8)
        if !pe.ok { refusal = "front glass at the end of the pull"; return false }
        pullEnd = (pe.B, pe.b)
        albumUp = tipPose(thetaUp)
        if scoopOpen {
            // carried from the end of the tip, hanging from the bottom bar by its top edge, to the open-water point
            carryFrom = pullEnd
            let qPf = hoopFrame(pullEnd.b)
            relCarry0 = (qPf.inverse.act(albumUp.x - pullEnd.B), qPf.inverse * albumUp.q)
            let qUp = simd_quatf(angle: Float.pi / 2 - leanOf(albumUp.q), axis: rh) * albumUp.q
            let dir: Float = c0.x > 0 ? -1 : 1
            let dx: Float = [0, 14, 28][sIdx % 3]
            let dz: Float = [-24, -20, -28, -17, -14, -11][min(5, sIdx / 3)]
            var ac = SIMD3<Float>(c0.x + dir * dx, 0, dz)
            ac.y = sand(ac.x, ac.z) + half + 14
            let bSh: Float = 1.50
            let qSh = hoopFrame(bSh)
            let bAt = ac + Y * (half + bindR + 0.3) - nh * 0.4
            relHang = (qSh.inverse.act(ac - bAt), qSh.inverse * qUp)
            carryTo = (bAt, bSh)
            albumUp = (ac, qUp)
            pullEnd = carryTo
        }
        let uU = albumUp.q.act(Y), nU = albumUp.q.act(SIMD3(0, 0, 1))
        let foot = albumUp.x - uU * half
        var bs = foot - nU * (thick / 2 + 0.15)
        if scoopOpen { bs -= uU * (bindR + 0.35) } else { bs.y = barSand(bs) + bindR + 0.05 }
        // (net-3: from behind the hoop ends leaning back a little, so the handle, bent toward the room at the neck,
        // still leaves through the top of the tank and not the front glass)
        let bS = behind ? Swift.min(1.40, leanOf(albumUp.q) - 0.10) : leanOf(albumUp.q) - 0.10
        scoopEnd = (bs, bS)
        // (the album's lowest edge rests on the bar)
        var lowY: Float = 1e3
        for (uu, vv) in [(Float(-1), Float(-1)), (1, -1)] { lowY = min(lowY, (albumUp.x + albumUp.q.act(SIMD3(uu * half, vv * half, 0))).y) }
        liftScoop = scoopOpen ? 0 : max(0, bs.y + bindR + 0.4 - (lowY - thick / 2))
        // the album relative to the hoop at the end of the scoop
        let qS = hoopFrame(bS)
        let cS = bs + qS.act(SIMD3(0, hoopHalf.y, 0))
        let xS = albumUp.x + Y * liftScoop
        relScoop = (qS.inverse.act(xS - cS), qS.inverse * albumUp.q)
        // how far the hanging album's foot may swing toward the room (the front glass)
        hangGamma = 0.32
        while hangGamma > 0 {
            let (x, q) = hangPose(c: cS, q: qS, fwdK: 1, sagK: 1, extraSag: 0, swing: 0)
            var front: Float = -1e3
            for (uu, vv) in [(Float(-1), Float(-1)), (1, -1)] { front = max(front, (x + q.act(SIMD3(uu * half, vv * half, 0))).z) }
            if front < -4.5 { break }
            hangGamma -= 0.04
        }
        hangGamma = max(0, hangGamma)
        // (net-3: when even hanging straight down the album would be within 4.5 cm of the front glass, the lift
        // draws the net back from the glass as it starts to rise, by just that much)
        do {
            let (x, q) = hangPose(c: cS, q: qS, fwdK: 1, sagK: 1, extraSag: 0, swing: 0)
            var front: Float = -1e3
            for (uu, vv) in [(Float(-1), Float(-1)), (1, -1), (-1, -1), (1, 1), (-1, 1)] { front = max(front, (x + q.act(SIMD3(uu * half, vv * half, 0))).z + thick / 2) }
            liftBack = Swift.max(0, Swift.min(8, front + 4.5))
        }
        // the timeline
        tA = 1.3 * k
        tH0 = tA + 0.45 * k
        tH = tH0 + 0.45 * k
        tP0 = tH + 0.3 * k
        tP1 = tP0 + 1.45 * k
        tS0 = tP1 + 0.25 * k
        tS1 = tS0 + 1.35 * k
        tL0 = tS1 + 0.35 * k
        if scoopOpen {
            tP1 = tP0 + 1.0 * k
            tC = tP1 + 1.9 * k
            tS0 = tC + 0.2 * k
            tS1 = tS0 + 1.4 * k
            tL0 = tS1 + 0.3 * k
        }
        // off an end wall
        let room = tank.width / 2 - 2.0 - hoopHalf.x * abs(rh.x) - hoopHalf.y * abs(rh.z)
        let cx = c0.x
        lat = 0
        if cx > room { lat = (room - cx) / max(0.3, rh.x) } else if cx < -room { lat = (-room - cx) / max(0.3, rh.x) }
        if abs(lat) > 3.4 { refusal = "too close to an end wall"; return false }
        // the way in: from above the water in front of the album, off to the net's side, in through the surface, to
        // above and in front of the hook, over the edge, down onto it
        let hx0 = cHook.x + lat * rh.x
        if abs(hx0 + side * 20 * rh.x) > room - 2 { side = -side }
        let s: Float = abs(hx0 + side * 20 * rh.x) > room - 2 ? 0 : side
        let above = cHook + Y * (behind ? 6 : 9)
        var approach = above + nh * (behind ? 3 : 9)
        var startC = approach + rh * (s * 20) + nh * 4
        startC.y = wl + hoopHalf.y + 16
        let bHook = hook.b
        let bStart = min(1.5, bHook + 0.22)
        // (both kept off the front glass: an album close to it leaves little room in front)
        let rim = resample(closed: roundedRect(hoopHalf.x, hoopHalf.y, corner, 64), count: 24)
        func frontZ(_ c: SIMD3<Float>, _ b: Float) -> Float { let q = hoopFrame(b); return rim.map { (c + q.act($0)).z }.max() ?? 0 }
        var n = 0
        while frontZ(approach, bHook) > -2.2 && n < 30 { approach -= nh * 0.5; n += 1 }
        n = 0
        while frontZ(startC, bStart) > -2.2 && n < 40 { startC -= nh * 0.5; n += 1 }
        var mid = (startC + approach) * 0.5
        mid.y = wl - hoopHalf.y * 0.6
        // (from behind the whole way in is above the album's top edge)
        if behind { mid.y = max(mid.y, above.y + 2) }
        keys = [(0, startC, bStart, true),
                (tA * 0.55, mid, (bStart + bHook) / 2, false),
                (tA, approach, bHook, false),
                (tH0, above, bHook, false),
                (tH, cHook, bHook, true)]
        // the end: once the album's lowest corner is above the frame (found by stepping the lift)
        var tt = tL0
        while tt < tL0 + 14 {
            let p = poseAt(tt)
            var low: Float = 1e3
            for (uu, vv) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { low = min(low, (p.ax + p.aq.act(SIMD3(uu * half, vv * half, 0))).y) }
            if low > tank.height + 6 && p.hc.y - hoopHalf.y > tank.height + 4 { break }
            tt += 0.1
        }
        tEnd = tt + 0.2
        return true
    }

    /// The album hanging in the bag: off the bar toward the bag side, down into the bag, its foot swung toward the room
    /// about its top edge (all blended in by fwdK, sagK); kept off the gravel.
    private func hangPose(c: SIMD3<Float>, q: simd_quatf, fwdK: Float, sagK: Float, extraSag: Float, swing: Float) -> (SIMD3<Float>, simd_quatf) {
        let lq0 = relScoop.q, lx0 = relScoop.x
        // the pivot (the album's top edge, hoop local) and the swing about the hoop's long axis
        let topL = lx0 + lq0.act(SIMD3(0, half, 0))
        let g = (hangGamma + swing) * sagK
        let r = simd_quatf(angle: g, axis: SIMD3(1, 0, 0))
        var lx = topL + r.act(lx0 - topL)
        let lq = r * lq0
        lx += SIMD3(0, -(hangSag + extraSag) * sagK, -hangFwd * fwdK)
        var x = c + q.act(lx)
        let aq = q * lq
        // on the gravel until the hoop has lifted it clear (it drags in the bag)
        var low: Float = 1e3
        for (uu, vv) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
            let p = x + aq.act(SIMD3(uu * half, vv * half, 0))
            low = min(low, p.y - sand(p.x, p.z) - thick / 2 - 0.15)
        }
        if low < 0 { x.y -= low }
        return (x, aq)
    }

    struct Pose { var hc: SIMD3<Float>; var hq: simd_quatf; var ax: SIMD3<Float>; var aq: simd_quatf; var attached: Bool; var bottomBar: SIMD3<Float> }

    /// A hand's drift and tremor (cm), smaller while it works close to the album.
    private func wobble(_ t: Float, _ w: Float) -> SIMD3<Float> {
        var p = SIMD3<Float>(sin(t * 4.4 + wob[0]) * 0.45 + sin(t * 1.7 + wob[1]) * 0.35,
                             sin(t * 3.9 + wob[2]) * 0.3 + sin(t * 1.3 + wob[3]) * 0.25,
                             sin(t * 4.1 + wob[4]) * 0.3)
        p += SIMD3(sin(t * 31 + wob[5]), sin(t * 27 + wob[6]), sin(t * 35 + wob[7])) * 0.05
        return p * w
    }

    private func pullCurve(_ u: Float) -> Float { let v = max(0, min(1, u)); return v * v * (3 - 2 * v) * (0.7 + 0.3 * v) }

    /// Everything at choreography time `t`: the hoop, the album, whether the album rides the net.
    func poseAt(_ t: Float) -> Pose {
        var p = poseRaw(t)
        if lat != 0 {
            p.hc += rh * lat; p.bottomBar += rh * lat
        }
        return p
    }

    private func poseRaw(_ t: Float) -> Pose {
        let L = hoopHalf.y
        let rest = (x: c0, q: q0)
        if t < tH {
            // the way in: a spline through the keys
            let K = keys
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
            let bb = a.b + (b.b - a.b) * u * u * (3 - 2 * u)
            p += wobble(t, t < tA ? 1 : 0.5)
            let q = hoopFrame(bb, yaw: sin(t * 1.1 + wob[8]) * 0.02)
            return Pose(hc: p, hq: q, ax: rest.x, aq: rest.q, attached: false, bottomBar: p - q.act(SIMD3(0, L, 0)))
        }
        if scoopOpen && t >= tP1 && t < tS0 {
            // drawn out into open water, hanging from the rim by its top edge: first up off its foot (it pivots on its
            // bottom edge, then lifts clear), then across and back to the open-water point
            let u = aqSmoothstep(tP1, tC, t)
            let B0 = carryFrom.B, B1 = carryFrom.B + Y * 8, B2 = carryTo.B
            let B = u < 0.3 ? B0 + (B1 - B0) * aqSmoothstep(0, 0.3, u) : B1 + (B2 - B1) * aqSmoothstep(0.3, 1, u)
            let b = carryFrom.b + (carryTo.b - carryFrom.b) * u
            let q = hoopFrame(b)
            let rk = aqSmoothstep(0.05, 0.75, u)
            let lx = relCarry0.x + (relHang.x - relCarry0.x) * rk
            let lq = simd_slerp(relCarry0.q, relHang.q, rk)
            var ax = B + q.act(lx)
            let aq = q * lq
            var low: Float = 1e3
            for (uu, vv) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
                let c = ax + aq.act(SIMD3(uu * half, vv * half, 0))
                low = min(low, c.y - sand(c.x, c.z) - thick / 2 - 0.1)
            }
            if low < 0 { ax.y -= low }
            let c = B + q.act(SIMD3(0, L, 0)) + wobble(t, 0.12)
            return Pose(hc: c, hq: q, ax: ax, aq: aq, attached: true, bottomBar: B)
        }
        if t < tS0 {
            // hooked, then the pull (the hoop draws the top edge forward; the album turns about its foot)
            let pr = max(0, (t - tP0) / (tP1 - tP0))
            let th = thetaUp * pullCurve(pr)
            let e0: Float = behind ? 0 : 0.8
            let eLow = e0 + (eRock - e0) * (1 - aqSmoothstep(0, 0.6, pr))
            let h = pullPose(th, eLow: eLow)
            let q = hoopFrame(h.b)
            let c = h.B + q.act(SIMD3(0, L, 0)) + wobble(t, 0.12)
            let (x, aq) = tipPose(th)
            return Pose(hc: c, hq: q, ax: x, aq: aq, attached: false, bottomBar: h.B)
        }
        if t < tL0 {
            // the scoop: up toward upright, the bottom bar back along the gravel and under the foot
            let u = aqSmoothstep(tS0, tS1, t)
            var B: SIMD3<Float>
            let lift: Float
            let nU = albumUp.q.act(SIMD3(0, 0, 1))
            if behind {
                // back over the top edge, down behind the album, forward under its foot
                let s = max(0, min(1, (t - tS0) / (tS1 - tS0)))
                let uU = albumUp.q.act(Y)
                let gapB = thick / 2 + bindR + 0.45
                let T = albumUp.x + uU * half
                let B1 = T - nU * gapB + uU * (bindR + 0.4)
                var B2 = albumUp.x - uU * half - nU * gapB
                if scoopOpen { B2 -= uU * (bindR + 0.35) } else { B2.y = barSand(B2) + bindR + 0.05 }
                if s < 0.22 { B = pullEnd.B + (B1 - pullEnd.B) * aqSmoothstep(0, 0.22, s) }
                else if s < 0.84 { B = B1 + (B2 - B1) * aqSmoothstep(0.22, 0.84, s) }
                else { B = B2 + (scoopEnd.B - B2) * aqSmoothstep(0.84, 1, s) }
                lift = liftScoop * aqSmoothstep(0.78, 0.87, s)
            } else {
                B = pullEnd.B + (scoopEnd.B - pullEnd.B) * u
                // the foot rides up onto the bar as it comes under
                let dist = simd_dot(B - albumUp.x, nU)
                lift = liftScoop * (1 - aqSmoothstep(bindR + thick / 2 + 0.1, bindR + thick / 2 + 2.6, dist))
            }
            B.y = max(B.y, barSand(B) + bindR + 0.05)
            let ub = behind ? aqSmoothstep(tS0, tS0 + 0.3 * (tS1 - tS0), t) : u
            let b = pullEnd.b + (scoopEnd.b - pullEnd.b) * ub
            let q = hoopFrame(b)
            let c = B + q.act(SIMD3(0, L, 0)) + wobble(t, 0.1)
            let x = albumUp.x + Y * lift
            return Pose(hc: c, hq: q, ax: x, aq: albumUp.q, attached: true, bottomBar: B)
        }
        // the lift: up (a slow start as it takes the weight), the hoop righting a little; the album off the bar and
        // down into the bag, swinging
        let tau = t - tL0
        let v = liftSpeed
        let rise = tau < 0.8 ? v * tau * tau / 1.6 : v * (tau - 0.4)
        let b = scoopEnd.b + (min(1.53, scoopEnd.b + 0.05) - scoopEnd.b) * aqSmoothstep(0, 1.2, tau)
        let q = hoopFrame(b)
        var B = scoopEnd.B + Y * rise - nh * (liftBack * aqSmoothstep(0, 0.9, tau))
        B.y = max(B.y, barSand(B) + bindR + 0.05)
        let c = B + q.act(SIMD3(0, L, 0)) + wobble(t, aqSmoothstep(0.5, 2.0, tau) * 0.5)
        let inAir = c.y - L > tank.waterline
        let (x, aq) = hangPose(c: c, q: q, fwdK: aqSmoothstep(0, 0.5, tau), sagK: aqSmoothstep(0.35, 1.5, tau),
                               extraSag: inAir ? 3.5 : 0, swing: max(-0.06, min(0.06, pend)))
        return Pose(hc: c, hq: q, ax: x, aq: aq, attached: true, bottomBar: B)
    }

    /// Check the whole planned visit (15 samples a second): the hoop, its binding and the handle never meet the album,
    /// the gravel, wood and stone or the glass; the album stays off the glass. Sets `refusal` when it fails.
    private func validate() -> Bool {
        let hx = hoopHalf.x, hy = hoopHalf.y
        let rim = resample(closed: roundedRect(hx, hy, corner, 96), count: 44)
        let wl = tank.waterline
        let hl = handleLocal
        let savedPend = pend
        pend = 0
        defer { pend = savedPend }
        var t: Float = 0
        while t <= tEnd {
            let p = poseAt(t)
            let aInv = p.aq.inverse
            func hitsAlbum(_ w: SIMD3<Float>, _ r: Float) -> Bool {
                let l = aInv.act(w - p.ax)
                return abs(l.x) < half + r && abs(l.y) < half + r && abs(l.z) < thick / 2 + r
            }
            var pts: [SIMD3<Float>] = rim.map { p.hc + p.hq.act($0) }
            // the handle under the top of the tank
            let top = p.hc + p.hq.act(SIMD3(0, hy, 0))
            let hd = p.hq.act(hl)
            var s: Float = 2
            while s < 120 {
                let w = top + hd * s
                if w.y > tank.height + 1 { break }
                pts.append(w)
                s += 3
            }
            // album fixture (overnight): the hoop, the handle up past the light's height and the album all keep to the
            // open strip in front of the light whenever they are near its height (in, out, and while it works)
            do {
                var hs: [SIMD3<Float>] = []
                var s2: Float = 0
                while s2 < handleLen {
                    let w = top + hd * s2
                    if w.y > fixture.yTop + 4 { break }
                    hs.append(w)
                    s2 += 2
                }
                let al = [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)].map { p.ax + p.aq.act(SIMD3($0.0 * half, $0.1 * half, 0)) }
                let rimHit = rim.contains { fixture.intrusion(p.hc + p.hq.act($0), margin: bindR + 1.5) > 0 }
                if rimHit || hs.contains(where: { fixture.intrusion($0, margin: handleR + 1.5) > 0 })
                    || al.contains(where: { fixture.intrusion($0, margin: thick / 2 + 1.5) > 0 }) {
                    refusal = String(format: "the light fixture at t=%.2f", t); return false
                }
            }
            // the handle leaves through the top of the picture, not the front glass or the end walls
            if hd.y <= 0.05 { refusal = String(format: "handle not rising at t=%.2f", t); return false }
            let toTop = (tank.height + 1 - top.y) / hd.y
            if toTop > 0 {
                let exitP = top + hd * toTop
                if exitP.z > -0.6 || exitP.z < -tank.depth + 0.6 || abs(exitP.x) > tank.width / 2 - 0.6 { refusal = String(format: "handle through the glass at t=%.2f", t); return false }
            }
            for (i, w) in pts.enumerated() {
                let r = i < rim.count ? bindR : handleR
                // (above the tank's top the net is out over the rim: no glass there)
                if w.y < tank.height && (w.z > -r - 0.2 || w.z < -tank.depth + r + 0.2 || abs(w.x) > tank.width / 2 - r - 0.2) { refusal = String(format: "glass at t=%.2f", t); return false }
                if w.y < tank.height {
                    if w.y - sand(w.x, w.z) < r - 0.12 { refusal = String(format: "gravel at t=%.2f", t); return false }
                    if w.y < wl + 2, hard(w) < r - 0.1 { refusal = String(format: "stone or wood at t=%.2f", t); return false }
                    if hitsAlbum(w, r) { refusal = String(format: "the frame through the album at t=%.2f", t); return false }
                    for (ac, ar) in avoid where simd_length(w - ac) < ar + r + 10 { refusal = String(format: "the host anemone at t=%.2f", t); return false }
                }
            }
            // the album off the glass (and off the anemone)
            for (uu, vv) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1), (0, 0), (0, -1), (0, 1), (-1, 0), (1, 0)] {
                let c = p.ax + p.aq.act(SIMD3(uu * half, vv * half, 0))
                for (ac, ar) in avoid where simd_length(c - ac) < ar + 10 { refusal = String(format: "album at the host anemone at t=%.2f", t); return false }
                if c.z > -0.3 || c.z < -tank.depth + 0.3 || abs(c.x) > tank.width / 2 - 0.3 { refusal = String(format: "album at the glass at t=%.2f", t); return false }
            }
            t += 1.0 / 15
        }
        return true
    }

    private var pend: Float = 0, pendV: Float = 0
    private var prevHoopV = SIMD3<Float>(repeating: 0)
    private var jerkClock: Float = 0
    private var jerk = SIMD3<Float>(repeating: 0)
    /// The checks QA asked for (`--sleeve-check`): the largest gap (cm) between the album and the hoop's frame while
    /// it rides the net (kept for the summary line), and faults (the visit ended with the album in view).
    private(set) var maxGripGap: Float = 0
    private(set) var invariantFaults = 0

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

    /// Advance the drops alone (when the pull owns the visit).
    func stepDrops(time: Float) {
        let h: Float = 1.0 / 120
        if time < sceneTime || time - sceneTime > 0.5 { sceneTime = time; acc = 0; return }
        acc += time - sceneTime
        sceneTime = time
        var n = 0
        while acc >= h && n < 2400 {
            acc -= h; n += 1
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
        if let f = caught, f.inBag, f.thrash > 0.45, clock > tL0 - 0.3, clock < tL0 + 2.4, holdUsed < 1.3 {
            rate = 0.3; holdUsed += dt * 0.7
        }
        clock += dt * rate
        let wl = tank.waterline
        // the swing of the hanging album: a damped pendulum (about 0.9 s in the bag) kicked by the hoop
        do {
            let a = (hoopV - prevHoopV) / dt
            prevHoopV = hoopV
            let k = -26 * pend - 3.4 * pendV - max(-400, min(400, simd_dot(a, nh))) / 34
            pendV += k * dt; pend += pendV * dt
            pend = max(-0.3, min(0.3, pend))
        }
        let p = poseAt(clock)
        prevHoopC = hoopC
        hoopC = p.hc; hoopQ = p.hq
        hoopV = (p.hc - prevHoopC) / dt
        let hd = p.hq.act(handleLocal)
        // the hoop through the surface: going in (a cut, bubbles dragged down)
        let crossing = p.hc.y - hoopHalf.y < wl && p.hc.y + hoopHalf.y > wl
        if crossing && !hoopWasUnder && hoopV.y < 0 && p.hc.y < wl + hoopHalf.y * 0.4 {
            hoopWasUnder = true
            splash(AquariumSplash(x: p.hc.x, z: p.hc.z, strength: 0.55, entering: true))
            disturb(SIMD3(p.hc.x, wl - 3, p.hc.z), 0.7)
            for _ in 0..<110 {
                let l = SIMD3<Float>(rng.range(-1, 1) * hoopHalf.x, -hoopHalf.y, 0)
                bubble(p.hc + p.hq.act(l) + SIMD3(0, -1.5, 0), hoopV * rng.range(0.2, 0.6) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 4,
                       rng.unit() < 0.7 ? rng.range(0.03, 0.12) : rng.range(0.12, 0.3))
            }
        }
        // where the handle cuts the surface: small rings while it moves
        let top = p.hc + p.hq.act(SIMD3(0, hoopHalf.y, 0))
        if top.y < wl, hd.y > 0.2 {
            let cut = top + hd * ((wl - top.y) / hd.y)
            rippleClock -= dt
            let sp = simd_length(SIMD2(hoopV.x, hoopV.z))
            if rippleClock <= 0 && (sp > 3 || abs(hoopV.y) > 6) {
                rippleClock = 0.22
                ripple(AquariumCaustics.Ripple(center: SIMD2(cut.x, cut.z), t0: now, amp: min(0.03, 0.006 + sp * 0.0006 + abs(hoopV.y) * 0.0004), k: 2.6, speed: 20, decay: 1.6, width: 1.3))
            }
        }
        // the bottom bar scraping the gravel: puffs off it as it slides
        scrapeClock -= dt
        let B = p.bottomBar
        if scrapeClock <= 0, B.y - sand(B.x, B.z) < bindR + 0.4, B.y < wl {
            let hv = SIMD3<Float>(hoopV.x, 0, hoopV.z)
            let sp = simd_length(hv)
            if sp > 2.5 {
                scrapeClock = 0.08
                let X = p.hq.act(SIMD3(1, 0, 0))
                let at = B + X * (rng.range(-1, 1) * (hoopHalf.x - corner))
                siltPuff(SIMD3(at.x, sand(at.x, at.z) + 0.5, at.z), hv * 0.6 + SIMD3(0, rng.range(0.8, 3), 0), rng.range(1.0, 2.0), min(0.55, 0.15 + sp / 40))
                if rng.unit() < 0.35 { grains(SIMD3(at.x, sand(at.x, at.z), at.z), simd_normalize(hv), sp * 0.5, 1) }
            }
        }
        // the album
        if let s = album, !albumOut {
            let b = s.body
            let v = (p.ax - b.x) / dt
            b.x = p.ax; b.q = p.aq; b.v = v; b.w = .zero
            albumEffects(s, attached: p.attached, dt: dt, now: now)
            // out of the water for good: the gate may let the next one go
            var lowY: Float = 1e3
            for (u, w) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { lowY = min(lowY, b.world(SIMD3(u * half, w * half, 0)).y) }
            if albumHiddenTime < 0 && p.attached && lowY > wl + 0.5 { albumHiddenTime = now }
            if lowY > tank.height + 6 { albumOut = true }
        }
        // the cloth at 60 Hz (half the choreography's rate: the bag's motion is slow and heavily damped)
        clothTick += 1
        if clothTick % 2 == 0 { stepCloth(dt * 2, caught: caught) }
        if trace && Int((clock / dt).rounded()) % 30 == 0 {
            let H = p.hq.act(SIMD3(0, 1, 0)), N = p.hq.act(SIMD3(0, 0, 1))
            var al = ""
            if let b = album?.body { al = String(format: " album (%5.1f %5.1f %5.1f) n=(%5.2f %5.2f %5.2f) u=(%5.2f %5.2f %5.2f)", b.x.x, b.x.y, b.x.z, b.normal.x, b.normal.y, b.normal.z, b.up.x, b.up.y, b.up.z) }
            print(String(format: "  net c=%5.2f %@ hoop (%5.1f %5.1f %5.1f) H=(%4.2f %4.2f %4.2f) N=(%4.2f %4.2f %4.2f) bag=(%5.1f %5.1f %5.1f)%@", clock, "\(state?.phase ?? .leaving)", p.hc.x, p.hc.y, p.hc.z, H.x, H.y, H.z, N.x, N.y, N.z, P.last!.x, P.last!.y, P.last!.z, al))
        }
        // the visit ends only once the album has left the frame
        if clock >= tEnd && p.hc.y - hoopHalf.y > tank.height && (albumOut || album == nil || clock > tEnd + 8) {
            if !(albumOut || album == nil) { invariantFaults += 1; print(String(format: "Aquarium: INVARIANT the net ended with the album still in view (t=%.2f)", now)) }
            active = false
            endTime = now
            park()
            if log { print(String(format: "  net: gone t=%.2f (visit %.2f s)", now, now - startTime)) }
        }
    }

    /// Silt where the album meets the gravel, the album breaking the surface, water off it.
    private func albumEffects(_ s: AquariumSleeveDrop.Sleeve, attached: Bool, dt: Float, now: Float) {
        let b = s.body
        let wl = tank.waterline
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
            let outFor = max(0, lp.y - wl)
            let rate: Float = crossingNow ? 260 : 160 * exp(-outFor / 18)
            for _ in 0..<count(rate * dt) {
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
        rimLocal = resample(closed: roundedRect(hoopHalf.x, hoopHalf.y, corner, 128), count: R)
        restLocal = []
        uvs = []
        let tile: Float = 1.1   // one weave tile (4 x 4 cells of about 2.8 mm)
        var perim: [Float] = [0]
        for i in 1...R { perim.append(perim[i - 1] + simd_length(rimLocal[i % R] - rimLocal[i - 1])) }
        for k in 0...K {
            let f = Float(k) / Float(K)
            let shrink = 1 - 0.8 * pow(f, 1.2)   // a soft pocket narrowing to a seamed point
            for i in 0..<R {
                let r = rimLocal[i]
                restLocal.append(SIMD3(r.x * shrink, r.y * shrink - 4 * f * f, -bagDepth * f))
                let uu = perim[i] * shrink.squareRoot() / tile, vv = bagDepth * f / tile * 1.15
                // a diamond mesh, as aquarium nets are knotted: no thread runs round the bag
                uvs.append(SIMD2(uu + vv, vv - uu) * 0.7071)
            }
        }
        restLocal.append(SIMD3(0, -5, -bagDepth * 1.06))
        do { let uu = perim[R / 2] * 0.5 / tile, vv = bagDepth * 1.1 / tile; uvs.append(SIMD2(uu + vv, vv - uu) * 0.7071) }
        let apex = restLocal.count - 1
        P = restLocal; Q = restLocal; wet = [Float](repeating: 99, count: P.count)
        func idx(_ k: Int, _ i: Int) -> Int { k * R + ((i % R) + R) % R }
        func add(_ a: Int, _ b: Int, _ s: Float, slack: Float = 1.0) { cons.append((Int32(a), Int32(b), simd_length(restLocal[a] - restLocal[b]) * slack, s)) }
        for k in 0...K {
            for i in 0..<R {
                // (slack: a real net bag is a size too big for its hoop and hangs soft)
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
        let albumHeld = album != nil && !albumOut && clock >= tS0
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
            // the knit's memory of its shape: in the water the bag keeps loosely to its form behind the hoop
            if inWater {
                let home = hoopC + hoopQ.act(restLocal[i])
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
                P[i].y -= w * fishL * (inAir ? 0.012 : 0.003)
                P[i] += jerk * w * w
            }
            jerk *= 0.6
        }
        // the album as a box the mesh cannot pass: each point is pushed out of it through the side it came from (its
        // previous position against the album's previous pose), so the bag wraps the album's faces and edges and
        // goes under its foot as the album sinks into it
        let albumB = (album != nil && !albumOut) ? album!.body : nil
        let aNow = albumB.map { (x: $0.x, q: $0.q) }
        let aPrev = prevAlbum ?? aNow
        for i in hardSkip.indices where hardSkip[i] > 0 { hardSkip[i] -= 1 }
        let hh = thick / 2 + 0.35
        let ext = half + 0.5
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
                if let an = aNow, let ap = aPrev {
                    let inv = an.q.inverse
                    var l = inv.act(p - an.x)
                    if abs(l.x) < ext && abs(l.y) < ext && abs(l.z) < hh {
                        let lp = ap.q.inverse.act(Q[i] - ap.x)
                        if lp.y < -ext + 0.2 { l.y = -ext }
                        else if lp.y > ext - 0.2 { l.y = ext }
                        else if abs(lp.x) > ext - 0.2 { l.x = lp.x > 0 ? ext : -ext }
                        else { l.z = lp.z >= 0 ? hh : -hh }
                        p = an.x + an.q.act(l)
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
        prevAlbum = aNow
        // drips off the mesh once it is out (most from the lowest points)
        for i in R..<P.count {
            let p = P[i]
            if p.y > wl + 0.3 && wet[i] < 4 {
                let ring = i / R
                let lowW: Float = i == P.count - 1 ? 3 : Float(ring) / Float(AquariumNet.rings)
                if rng.unit() < dt * 2.0 * lowW * exp(-wet[i] / 1.4) {
                    drops.emit(p: p - SIMD3(0, 0.3, 0), v: (p - Q[i]) / dt * 0.6, r: rng.range(0.07, 0.17))
                }
            }
        }
    }

    // MARK: published state

    var state: AquariumNetState? {
        guard active else { return nil }
        let phase: AquariumNetState.Phase
        if clock < tA { phase = .entering }
        else if clock < tP0 { phase = .reaching }
        else if clock < tS1 { phase = .scooping }
        else if clock < tL0 + 2.2 { phase = .lifting }
        else { phase = .leaving }
        let phaseStart: Float = [0, tA, tP0, tS1, tL0 + 2.2][phase.rawValue]
        return AquariumNetState(phase: phase, phaseTime: clock - phaseStart, hoopCenter: hoopC, hoopOrientation: hoopQ, hoopHalf: hoopHalf,
                                bagDepth: bagDepth, velocity: hoopV, catchPlan: catchPlan, releaseTime: Double(sceneTime + 1e4))
    }

    /// Clear for the new album to drop: the old one is out of the water and the hoop above the surface, or the
    /// album most of the way up and well to the side of where the new one comes down. Fallback: 30 s after the start.
    func clearForDrop(targetX: Float?) -> Bool {
        guard active else { return true }
        if sceneTime - startTime > 30 { return true }
        guard clock > tL0 else { return false }
        guard let b = album?.body, !albumOut else { return hoopC.y - hoopHalf.y > tank.waterline - 2 }
        var low: Float = 1e3
        for (u, v) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] { low = min(low, b.world(SIMD3(u * half, v * half, 0)).y) }
        if low > tank.waterline - 4 && hoopC.y - hoopHalf.y > tank.waterline - 2 { return true }
        if let x = targetX, low > tank.waterline - 22, abs(x - b.x.x) > 45, abs(x - hoopC.x) > 45 { return true }
        return false
    }

    /// Bodies the plants bend away from: the hoop and the bag.
    var pushers: [AquariumPlantPusher] {
        guard active, hoopC.y - hoopHalf.y < tank.waterline + 5 else { return [] }
        let bag = P.count > 0 ? P[P.count - 1] : hoopC
        return [AquariumPlantPusher(position: hoopC, radius: hoopHalf.x + 2, velocity: hoopV),
                AquariumPlantPusher(position: bag, radius: 14, velocity: hoopV * 0.7)]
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
        let hoop = resample(closed: roundedRect(hoopHalf.x, hoopHalf.y, corner, 192), count: 900)
        twistedTube(hoop, closed: true, radius: wireR, pitch: 0.9, sides: 8, into: &pos, &nrm, &uv, &idx)
        // the handle: out of the top bar's middle, bending through the neck (over about 5 cm) to lean `neck` toward
        // the bag side, then straight up out of the frame
        var handle: [SIMD3<Float>] = []
        let bendLen: Float = 5
        let dEnd = handleLocal
        var hp = SIMD3<Float>(0, hoopHalf.y - 0.2, 0)
        let steps = Int(handleLen / 0.18)
        for i in 0...steps {
            handle.append(hp)
            let s = Float(i) / Float(steps) * handleLen
            let k = min(1, s / bendLen)
            let ang = neck * k * k * (3 - 2 * k)
            hp += SIMD3(0, cos(ang), -sin(ang)) * (handleLen / Float(steps))
        }
        _ = dEnd
        twistedTube(handle, closed: false, radius: handleR, pitch: 1.1, sides: 8, into: &pos, &nrm, &uv, &idx)
        // the neck: a thicker sleeve where the two ends of the hoop wire are twisted into the handle
        var neckPts: [SIMD3<Float>] = []
        for i in 0...40 { neckPts.append(handle[min(handle.count - 1, i)]) }
        twistedTube(neckPts, closed: false, radius: handleR * 1.45, pitch: 0.6, sides: 10, into: &pos, &nrm, &uv, &idx)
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
        twistedTube(hoop, closed: true, radius: bindR, pitch: 2.4, sides: 8, into: &bp, &bn, &bu, &bi)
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
            if water { scene.medium.apply(to: m, fragment: AquariumNet.meshFragment, extra: mods) }
            else { var am = mods; am[.fragment] = AquariumNet.meshAirFragment; m.shaderModifiers = am }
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
        + "\n" + AQShaders.worldPos + "\n" + clothCap + "\n" + """
    float3 nt_h = aq_medium(float3(0.0), aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    float3 nt_t = aq_medium(float3(1.0), aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0) - nt_h;
    _output.color.rgb = _output.color.rgb * nt_t + nt_h * _output.color.a;
    """

    /// net-3: the mesh lit as dyed nylon cloth, not as a glow. Folds seen edge-on stack up the threads (the surface
    /// modifier raises their alpha), and under the key light and the bar they came out as bright neon streaks across
    /// the album's face. Cap the lit colour to what green cloth under this light reaches and take some of the
    /// saturation out (the output is premultiplied).
    static let clothCap = """
    {
        float nt_ca = max(_output.color.a, 1e-3);
        float3 nt_cc = _output.color.rgb / nt_ca;
        float nt_cl = dot(nt_cc, float3(0.2126, 0.7152, 0.0722));
        nt_cc = mix(float3(nt_cl), nt_cc, 0.7);
        nt_cc *= min(1.0, 0.075 / max(nt_cl, 1e-4));
        _output.color.rgb = nt_cc * _output.color.a;
    }
    """
    static let meshAirFragment = "#pragma body\n" + clothCap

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
