import Foundation
import SceneKit
import simd

// Round 4 (critters): an axolotl (Ambystoma mexicanum), pink leucistic, about 21 cm. Hybrid: the generated body
// (`creatures/axolotl`, Meshy: the soft pink skin, the broad smiling head, the tail with its fin) on a 10-bone spine
// that follows its own path like a newt; procedural feathery gills (three stalks a side, fringed) that it flicks,
// and four stubby legs with little fingers that plant and step (a slow diagonal walk). The gills were cut from the
// generated mesh with the base of the head; a short procedural collar closes the gap under them.
//
// Life: it walks slowly along the bottom and stops (gills flicking, head turning to look); now and then it swims up
// for a gulp of air (legs folded back, the tail sculling), breaks the surface with its snout (a tiny splash) and
// drifts back down with its legs spread; it lunges clumsily at things passing in front of its face (a quick dart
// and a gape, usually a miss). A startle (the album, the net) sends it off in a few tail beats. Solid: the bed,
// stone, wood, glass, the album, the net, the other animals. Fixed 30 Hz steps from t = 0, seeded.

public final class AquariumAxolotl: AquariumAnimals, AquariumCritterFollow, AquariumCritterSocial {
    public let node = SCNNode()
    let world: CritterWorld
    let k: Float
    let seed: UInt64
    var rng: AquariumRandom
    let asset: CreatureAsset
    let tv: Bool
    public var log = ProcessInfo.processInfo.environment["AQ_AXOLOTL_LOG"] != nil
    public private(set) var triangleCount = 0
    public var critterSociety: FishSociety? { get { world.society } set { world.society = newValue } }

    // rig
    let NB = 10
    var spine: [SIMD3<Float>] = []        // bind pivots, head tip first
    var segLen: [Float] = []
    var bones: [SCNNode] = []
    var bindFrames: [simd_float3x3] = []
    var pivots: [SIMD3<Float>] = []
    struct Leg { var hip: SIMD3<Float>; var upper: Int; var lower: Int; var spineBone: Int; var side: Float; var front: Bool
                 var foot = SIMD3<Float>.zero; var swing: Float = -1; var from = SIMD3<Float>.zero; var to = SIMD3<Float>.zero }
    var legs: [Leg] = []
    struct Gill { var base: SIMD3<Float>; var bone: Int; var dir: SIMD3<Float>; var side: Float }
    var gills: [Gill] = []
    let root = SCNNode()
    let model = SCNNode()

    enum Mode: String { case walk, pause, rise, gulp, sink, lunge, dash, hide }
    var mode = Mode.pause
    var t: Float = 0
    var joints: [SIMD3<Float>] = []        // world joints, head first (NB + 1)
    var heading: Float = 0                 // yaw of the head's travel
    var pitch: Float = 0
    var speed: Float = 0
    var goal = SIMD3<Float>.zero
    var swimPhase: Float = 0
    var gait: Float = 0
    var flick: Float = 0, nextFlick: Float = 3
    var gape: Float = 0
    var headTurn: Float = 0, headTurnWant: Float = 0
    var legFold: Float = 0
    var simTime: Double = 0
    var lastDisturb: Double = -1
    /// Round 5: after a knock, when the fright clock lets it leave cover, and the cover it dashes to.
    var knockRelease: Double?
    var hideReached = false
    /// The head, for the render tool's hidden count.
    public var headPosition: SIMD3<Float> { joints.isEmpty ? .zero : joints[0] }

    init?(scene: AquariumScene, scale: Float, seed: UInt64, world: CritterWorld) {
        guard let a = CreatureAsset.load("axolotl"), let sp = a.rig["spine"] as? [[Double]], sp.count >= 10 else { return nil }
        asset = a
        self.world = world
        k = scale / 1.8
        self.seed = seed
        rng = scene.random.fork("axolotl.\(seed)")
        tv = scene.baseQuality.renderScale < 1
        node.name = "axolotl"
        spine = sp.prefix(10).map { SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) }
        // the last bone ends at the tail tip
        let tipX = spine[9].x - (spine[8].x - spine[9].x) * 0.9
        spine.append(SIMD3(tipX, spine[9].y, spine[9].z + (spine[9].z - spine[8].z) * 0.9))
        segLen = (0..<NB).map { simd_distance(spine[$0], spine[$0 + 1]) }
        build()
        model.simdScale = SIMD3(repeating: k)
        root.addChildNode(model)
        node.addChildNode(root)
        reset()
    }

    // MARK: - Build

    func build() {
        var m = CreatureMesh()
        bindFrames = []; pivots = []
        func bone(_ n: String, _ p: SIMD3<Float>, _ d: SIMD3<Float>, _ up: SIMD3<Float> = SIMD3(0, 1, 0)) -> Int {
            let i = m.bone(n, p); bindFrames.append(creatureFrame(d, up)); pivots.append(p); return i
        }
        var sb = [Int]()
        for i in 0..<NB { sb.append(bone("spine\(i)", spine[i], spine[i + 1] - spine[i])) }
        m.addImported(asset) { sb[min(NB - 1, $0)] }
        let mc = asset.color("meanColor") ?? SIMD4(0.55, 0.36, 0.34, 1)
        let skin = SIMD4<Float>(min(1, mc.x * 1.02), mc.y, mc.z, 1)
        // the collar under the gills (between the head and the trunk), on the spine bones 1 and 2
        let secs = (asset.rig["sections"] as? [[Double]])?.map { $0.map { Float($0) } } ?? []
        func sec(_ x: Float) -> (SIMD3<Float>, Float, Float) {
            let good = secs.filter { $0[5] >= 15 }
            guard let a = good.last(where: { $0[0] <= x }) ?? good.first, let b = good.first(where: { $0[0] >= x }) ?? good.last else { return (SIMD3(x, 1.8, 0.6), 1.7, 1.2) }
            let f = b[0] > a[0] ? (x - a[0]) / (b[0] - a[0]) : 0
            func l(_ i: Int) -> Float { a[i] + (b[i] - a[i]) * f }
            return (SIMD3(x, l(1), l(2)), l(3), l(4))
        }
        var rings = [CreatureMesh.Ring]()
        for q in 0...10 {
            let x = 3.3 + Float(q) / 10 * 4.6
            let (c, hw, hh) = sec(x)
            let b0 = x > spine[2].x ? sb[1] : sb[2]
            let w1: Float = x > spine[2].x ? max(0, min(1, (spine[1].x - x) / max(0.1, spine[1].x - spine[2].x))) : 0
            rings.append(.init(c: c, side: SIMD3(0, 0, 1), up: SIMD3(0, 1, 0), rs: hw * 0.9, ru: hh * 0.95, color: skin,
                               b0: b0, b1: x > spine[2].x ? sb[2] : sb[2], w1: x > spine[2].x ? w1 : 0, flatBelow: 0.3))
        }
        m.tube(rings, sides: tv ? 12 : 16, capStart: false, capEnd: false)
        m.toSecond = true
        // legs: stubby, two segments, a small hand with four fingers (front) or five (back)
        let hw = (asset.num("halfWidth") ?? 2.0) * 0.55
        let hipSpec: [(Float, Bool)] = [(3.0, true), (-3.4, false)]
        for (x, front) in hipSpec {
            let (c, _, _) = sec(max(1.0, x))
            let cy = x < 1 ? 1.5 : c.y - 0.3
            for sg: Float in [-1, 1] {
                let hip = SIMD3<Float>(x, cy, (x < 1 ? 0 : c.z) + sg * hw)
                let out = SIMD3<Float>(0, -0.3, sg)
                let up1 = bone("legU\(front)\(sg)", hip, out), lo1 = bone("legL\(front)\(sg)", hip + simd_normalize(out) * 1.4, SIMD3(0, -1, 0), SIMD3(1, 0, 0))
                let spb = front ? sb[2] : sb[5]
                legs.append(Leg(hip: hip, upper: up1, lower: lo1, spineBone: spb, side: sg, front: front))
                let o = simd_normalize(out)
                m.limb([hip, hip + o * 0.7, hip + o * 1.4], radii: [SIMD2(0.42, 0.38), SIMD2(0.36, 0.33), SIMD2(0.3, 0.28)], up: SIMD3(0, 1, 0),
                       color: { _ in skin }, bones: { _ in (up1, up1, 0) }, sides: 7)
                let kn = hip + o * 1.4
                m.limb([kn, kn + SIMD3(0, -0.7, 0), kn + SIMD3(0, -1.3, 0)], radii: [SIMD2(0.3, 0.28), SIMD2(0.24, 0.22), SIMD2(0.22, 0.16)], up: SIMD3(1, 0, 0),
                       color: { _ in skin }, bones: { _ in (lo1, lo1, 0) }, sides: 7)
                // fingers fanned on the ground
                let wrist = kn + SIMD3(0, -1.3, 0)
                let nf = front ? 4 : 5
                for f in 0..<nf {
                    let a = (Float(f) / Float(nf - 1) - 0.5) * 1.6
                    let d = simd_normalize(SIMD3<Float>(cos(a) * 0.9, -0.15, sg * sin(a + 0.4) * 0.9 + sg * 0.2))
                    m.limb([wrist, wrist + d * 0.35, wrist + d * 0.6], radii: [SIMD2(0.11, 0.09), SIMD2(0.08, 0.07), SIMD2(0.06, 0.05)], up: SIMD3(0, 1, 0),
                           color: { _ in skin * 1.02 }, bones: { _ in (lo1, lo1, 0) }, sides: 4)
                }
            }
        }
        // gills: three stalks a side, each fringed with fine filaments along its back; deep pink-red
        let gl = asset.vec(asset.rig["gillL"]) ?? SIMD3(5.9, 3.0, -1.2), gr = asset.vec(asset.rig["gillR"]) ?? SIMD3(5.9, 3.0, 1.2)
        let (hc, hhw, _) = sec(6.2)
        let gx = (gl.x + gr.x) * 0.5 - 0.2
        let red = SIMD4<Float>(0.62, 0.06, 0.12, 1), tipRed = SIMD4<Float>(0.75, 0.16, 0.24, 1)
        var gseed: UInt32 = 5
        func gr01() -> Float { gseed = gseed &* 1664525 &+ 1013904223; return Float(gseed >> 8) / Float(1 << 24) }
        for sg: Float in [-1, 1] {
            for (si, spec) in [(Float(0.6), SIMD3<Float>(-0.55, 0.85, 0.35)), (0.15, SIMD3<Float>(-0.6, 0.35, 0.75)), (-0.3, SIMD3<Float>(-0.55, -0.15, 0.85))].enumerated() {
                let base = SIMD3<Float>(gx - Float(si) * 0.25, hc.y + spec.0, hc.z + sg * (hhw * 0.85))
                let dir = simd_normalize(SIMD3(spec.1.x, spec.1.y, spec.1.z * sg))
                let len: Float = si == 1 ? 2.9 : 2.5
                let bi = bone("gill\(sg)\(si)", base, dir)
                gills.append(Gill(base: base, bone: bi, dir: dir, side: sg))
                // the stalk
                m.limb([base, base + dir * len * 0.5, base + dir * len], radii: [SIMD2(0.2, 0.2), SIMD2(0.15, 0.15), SIMD2(0.07, 0.07)], up: SIMD3(0, 1, 0),
                       color: { i in i == 2 ? tipRed : red }, bones: { _ in (bi, bi, 0) }, sides: 5)
                // the fringe: filaments off the back and sides of the stalk, longest in the middle
                let side = simd_normalize(simd_cross(dir, SIMD3(0, 0, 1) * sg + SIMD3(0, 0.001, 0)))
                let nfil = tv ? 9 : 14
                for f in 0..<nfil {
                    let u = 0.12 + 0.86 * Float(f) / Float(nfil - 1)
                    let p0 = base + dir * (len * u)
                    for e: Float in [-1, 1] {
                        let fl = (0.35 + 0.55 * sin(u * .pi)) * (0.85 + 0.3 * gr01())
                        let fd = simd_normalize(side * e * 0.8 + dir * 0.45 + SIMD3(-0.35, 0, 0))
                        m.limb([p0, p0 + fd * fl * 0.5, p0 + fd * fl], radii: [SIMD2(0.045, 0.045), SIMD2(0.035, 0.035), SIMD2(0.015, 0.015)],
                               up: SIMD3(0, 1, 0), color: { i in i == 2 ? tipRed : red }, bones: { _ in (bi, bi, 0) }, sides: 3)
                    }
                }
            }
        }
        m.toSecond = false
        triangleCount = m.triangleCount
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = asset.albedo
        mat.diffuse.wrapS = .clamp; mat.diffuse.wrapT = .clamp
        mat.roughness.contents = NSNumber(value: 0.42)
        mat.clearCoat.contents = NSNumber(value: 0.35)
        mat.metalness.contents = NSNumber(value: 0)
        let parts = SCNMaterial()
        parts.lightingModel = .physicallyBased
        parts.diffuse.contents = AQColor.white
        parts.roughness.contents = NSNumber(value: 0.45)
        parts.clearCoat.contents = NSNumber(value: 0.25)
        let built = m.build(material: mat, second: parts, name: "axolotl")
        built.node.castsShadow = true
        model.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        bones = built.bones
    }

    // MARK: - Simulation

    func reset() {
        rng = (world.scene?.random ?? AquariumRandom(seed: seed)).fork("axolotl.\(seed)")
        simTime = 0
        let start = pickSpot() ?? SIMD3(-20, 0, -16)
        heading = rng.range(-0.6, 0.6) + (start.x > 0 ? .pi : 0)
        let fwd = SIMD3<Float>(cos(heading), 0, -sin(heading))
        joints = []
        var p = start + SIMD3(0, 1.0 * k, 0) + fwd * (spine[0].x * k)
        for i in 0...NB { joints.append(p); if i < NB { p -= fwd * (segLen[i] * k) } }
        mode = .pause; t = rng.range(2, 5)
        speed = 0; legFold = 0; gape = 0; flick = 0
        for i in legs.indices { legs[i].swing = -1; legs[i].foot = .zero }
        lastDisturb = -1
        knockRelease = nil; hideReached = false
    }

    func pickSpot() -> SIMD3<Float>? {
        for _ in 0..<60 {
            let x = rng.range(-55, 55), z = rng.range(-30, -7)
            let y = world.ground(x, z, from: 30).y
            let p = SIMD3(x, y, z)
            if world.sdf(p + SIMD3(0, 2.5, 0)) > 5 && !critterClaimed(x, z, margin: 3) && !world.occluded(p + SIMD3(0, 2, 0)) { return p }
        }
        return nil
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        world.beginFrame()
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            simTime += 1.0 / 30
            step(context, h: 1.0 / 30)
            n += 1
        }
        pose()
        let mid = joints[NB / 2 - 1]
        world.publish(center: mid, half: SIMD3(11, 2.5, 3) * k, orientation: simd_quatf(angle: heading, axis: SIMD3(0, 1, 0)),
                      velocity: SIMD3(cos(heading), 0, -sin(heading)) * speed)
    }

    func floorYAt(_ p: SIMD3<Float>) -> Float { world.ground(p.x, p.z, from: p.y + 3).y + 1.25 * k }
    func say(_ s: String) { if log { print(String(format: "axolotl %.1f: ", simTime) + s) } }
    func setMode(_ m: Mode, _ d: Float) { mode = m; t = d; say(m.rawValue) }

    func step(_ ctx: AquariumContext, h: Float) {
        let now = simTime
        t -= h
        let solids = world.movingSolids()
        var head = joints[0]
        let th = world.threat(at: head, reach: 22 * k, fishReach: 4 * k, disturbances: ctx.disturbances, now: now, fishMin: 3)
        // round 5: a knock sends it to a hidden spot, held until the fright clock lets go (then the usual pause)
        for d in ctx.disturbances where d.glassTap != nil && d.time > lastDisturb && d.time <= now {
            lastDisturb = d.time
            guard let sc = world.scene else { continue }
            let id = Int(truncatingIfNeeded: seed)
            knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (now + 7)
            if let sp = sc.hideSpot(from: head, aboveSand: 0...6, reach: 110, claim: id) { goal = SIMD3(sp.position.x, world.ground(sp.position.x, sp.position.z, from: 30).y + 1.2 * k, sp.position.z) }
            else { goal = SIMD3(head.x > 0 ? -58 : 58, floorYAt(head), -46) }   // nothing in reach: the far back corner
            hideReached = false
            setMode(.hide, 30)
        }
        if th.level > 0.5 && mode != .dash && mode != .gulp && mode != .hide {
            let away = head - th.from
            goal = head + simd_normalize(SIMD3(away.x, 0, away.z) + SIMD3(0.01, 0, 0)) * 22 * k
            goal.y = world.ground(goal.x, goal.z, from: 30).y + 1.2 * k
            setMode(.dash, 2.2)
        }
        var wantSpeed: Float = 0
        var wantY: Float? = nil
        let floorY = world.ground(head.x, head.z, from: head.y + 3).y + 1.25 * k
        switch mode {
        case .pause:
            if rng.unit() < h / 2 { headTurnWant = rng.range(-0.35, 0.35) }
            // something small in front of the face: a lunge
            if let soc = world.society, let f = (soc.tetras + soc.bottom).first(where: { simd_distance($0.position, head + forwardV * 3 * k) < 5 * k }) {
                goal = f.position; setMode(.lunge, 0.5)
            } else if t <= 0 {
                let r = rng.unit()
                if r < 0.12 { setMode(.rise, 20) }
                else if r < 0.22 { goal = head + forwardV * 4 * k; setMode(.lunge, 0.5) }
                else if let p = pickSpot(), simd_distance(p, head) < 60 { goal = p; setMode(.walk, 25) }
                else { t = rng.range(2, 5) }
            }
            wantY = floorY
        case .walk:
            let d = SIMD3(goal.x - head.x, 0, goal.z - head.z)
            let dist = simd_length(d)
            let want = atan2(-d.z, d.x)
            heading += critterAngle(want, heading) * min(1, h * 0.9)
            wantSpeed = 2.2 * k * max(0.2, cos(critterAngle(want, heading))) * min(1, dist / (3 * k) + 0.2)
            wantY = floorY
            if dist < 1.5 * k || t <= 0 { setMode(.pause, rng.range(4, 14)) }
        case .rise:
            // up for a gulp of air: tail sculling, legs back, a slanting climb toward the surface
            legFold = min(1, legFold + h * 1.5)
            wantSpeed = 5 * k
            wantY = world.waterline - 0.6 * k
            if rng.unit() < h / 3 { heading += rng.range(-0.3, 0.3) }
            if head.y > world.waterline - 1.6 * k {
                world.scene?.splashes.append(AquariumSplash(x: head.x, z: head.z, strength: 0.12, entering: false))
                setMode(.gulp, 1.0); gape = 1
            }
            if t <= 0 { setMode(.sink, 20) }
        case .gulp:
            wantY = world.waterline - 0.4 * k
            wantSpeed = 0.4 * k
            if t <= 0 { setMode(.sink, 30); world.scene?.splashes.append(AquariumSplash(x: head.x, z: head.z, strength: 0.08, entering: true)) }
        case .sink:
            // drifting back down, legs spread, a slow spiral
            legFold = max(-0.6, legFold - h * 1.2)
            wantSpeed = 0.8 * k
            heading += h * 0.15
            head.y -= 3.2 * k * h
            if head.y <= floorY + 0.2 { setMode(.pause, rng.range(3, 8)) }
        case .lunge:
            // a clumsy dart: the head shoots forward, the mouth gapes, then it settles (usually empty-mouthed)
            let d = goal - head
            heading += critterAngle(atan2(-d.z, d.x), heading) * min(1, h * 6)
            wantSpeed = t > 0.25 ? 14 * k : 0
            gape = min(1, gape + h * 8)
            wantY = floorY
            if t <= 0 { setMode(.pause, rng.range(2, 5)); headTurnWant = rng.range(-0.5, 0.5) }
        case .hide:
            // dash (legs folded, tail beating) to cover, then lie still until released
            let d = SIMD3(goal.x - head.x, 0, goal.z - head.z)
            if !hideReached {
                heading += critterAngle(atan2(-d.z, d.x), heading) * min(1, h * 5)
                wantSpeed = 17 * k * min(1, simd_length(d) / (3 * k) + 0.25)
                legFold = min(1, legFold + h * 4)
                if simd_length(d) < 1.6 * k { hideReached = true }
                t = max(t, 5)
            } else { wantSpeed = 0 }
            wantY = floorY
            if let r = knockRelease, now >= r, hideReached { knockRelease = nil; setMode(.pause, rng.range(3, 6)) }
            else if knockRelease == nil { setMode(.pause, rng.range(3, 6)) }
        case .dash:
            let d = SIMD3(goal.x - head.x, 0, goal.z - head.z)
            heading += critterAngle(atan2(-d.z, d.x), heading) * min(1, h * 4)
            wantSpeed = 16 * k
            legFold = min(1, legFold + h * 4)
            wantY = floorY + 2 * k
            if t <= 0 || simd_length(d) < 2 { setMode(.pause, rng.range(5, 10)) }
        }
        if mode != .rise && mode != .dash && mode != .sink && !(mode == .hide && !hideReached) { legFold += (0 - legFold) * min(1, h * 2) }
        speed += (wantSpeed - speed) * min(1, h * (mode == .lunge || mode == .dash || mode == .hide ? 8 : 1.5))
        gape = max(0, gape - h * 1.5)
        flick = max(0, flick - h * 2.5)
        nextFlick -= h
        if nextFlick <= 0 { flick = 1; nextFlick = rng.range(2, 9) }
        headTurn += (headTurnWant - headTurn) * min(1, h * 2)
        // the head moves; the body follows its path
        let fwd = forwardV
        head += fwd * speed * h
        if let wy = wantY { head.y += (wy - head.y) * min(1, h * (mode == .rise ? 0.8 : 3)) }
        if mode == .rise { head.y += 2.5 * k * h }
        pitch = mode == .rise ? 0.5 : (mode == .sink ? -0.15 : 0)
        swimPhase += h * (speed / max(0.5, 3 * k)) * 2 * .pi * (mode == .walk ? 0.35 : 1)
        gait += speed * h / (2.6 * k)
        // solid
        head = world.resolve(head, radius: 1.5 * k, solids: solids)
        joints[0] = head
        // follow the leader, with the swimming wave across the trail
        let swimming = mode == .rise || mode == .dash || mode == .sink || mode == .gulp || (mode == .hide && !hideReached)
        for i in 1...NB {
            let L = segLen[i - 1] * k
            var d = joints[i] - joints[i - 1]
            if simd_length(d) < 1e-4 { d = -fwd }
            var p = joints[i - 1] + simd_normalize(d) * L
            // a gentle S while walking (with the diagonal gait), a stronger wave down the tail while swimming
            let u = Float(i) / Float(NB)
            let side = SIMD3<Float>(-fwd.z, 0, fwd.x)
            let amp: Float = swimming ? 0.5 * u * u : (mode == .walk ? 0.12 : 0.0)
            p += side * (sin(swimPhase - u * 5) * amp * k * h * 12)
            if !swimming { p.y += (world.ground(p.x, p.z, from: p.y + 3).y + 1.1 * k - p.y) * min(1, h * 6) }
            p = world.resolve(p, radius: (1.3 - 0.8 * u) * k, solids: i < 6 ? solids : [], floorOnly: i >= 6)
            joints[i] = p
        }
        // feet: planted in the world while walking, stepping when they trail too far
        let rot = bodyRotation()
        let rootP = joints[0] - rot.act(spine[0] * k)
        for li in legs.indices {
            var l = legs[li]
            let hipW = rootP + rot.act(l.hip * k)
            let rest = SIMD3<Float>(hipW.x, 0, hipW.z) + rot.act(SIMD3(0.3, 0, l.side * 1.6)) * k
            let restG = SIMD3(rest.x, world.ground(rest.x, rest.z, from: hipW.y + 2).y, rest.z)
            if l.foot == .zero { l.foot = restG }
            if swimming || legFold > 0.3 {
                l.foot = hipW + rot.act(SIMD3(-1.6, -0.6, l.side * 0.9)) * k
                l.swing = -1
            } else if l.swing >= 0 {
                l.swing += h / 0.45
                let s = min(1, l.swing)
                l.foot = l.from + (l.to - l.from) * s + SIMD3(0, sin(s * .pi) * 0.9 * k, 0)
                if s >= 1 { l.swing = -1; l.foot = l.to }
            } else {
                let partnerSwinging = legs.indices.contains { $0 != li && legs[$0].swing >= 0 && (legs[$0].front == l.front || legs[$0].side == l.side) }
                if simd_distance(SIMD2(l.foot.x, l.foot.z), SIMD2(restG.x, restG.z)) > 1.3 * k && !partnerSwinging {
                    l.swing = 0; l.from = l.foot
                    l.to = restG + fwd * min(1.2 * k, speed * 0.4)
                    l.to.y = world.ground(l.to.x, l.to.z, from: hipW.y + 2).y
                }
            }
            legs[li] = l
        }
    }

    var forwardV: SIMD3<Float> { SIMD3(cos(heading), 0, -sin(heading)) }

    func bodyRotation() -> simd_quatf {
        // the trunk's direction (joints 2 to 5)
        let d = joints[2] - joints[5]
        let yaw = atan2(-d.z, d.x)
        let p = atan2(d.y, max(1e-3, simd_length(SIMD2(d.x, d.z))))
        return simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: p, axis: SIMD3(0, 0, 1))
    }

    // MARK: - Pose

    func pose() {
        let rot = bodyRotation()
        let rootP = joints[0] - rot.act(spine[0] * k)
        root.simdPosition = rootP
        root.simdOrientation = rot
        let inv = rot.inverse
        func toModel(_ p: SIMD3<Float>) -> SIMD3<Float> { inv.act(p - rootP) / k }
        var M = [simd_float4x4]()
        for i in 0..<NB {
            let a = toModel(joints[i]), b = toModel(joints[i + 1])
            var d = b - a
            var up = SIMD3<Float>(0, 1, 0)
            if i <= 1 {
                // the head: its turn and the gape (a nod up), the gulp
                let q = simd_quatf(angle: headTurn, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -gape * 0.22, axis: SIMD3(0, 0, 1))
                d = q.act(d); up = q.act(up)
            }
            let m = creatureBoneTransform(pivot: a, bind: bindFrames[i], now: creatureFrame(d, up))
            bones[i].simdTransform = m
            M.append(m)
        }
        // through the spine bone's current transform: a point bound in bind space follows that bone
        func carry(_ bi: Int, _ p: SIMD3<Float>) -> SIMD3<Float> {
            let q = M[bi] * SIMD4(p - pivots[bi], 1); return SIMD3(q.x, q.y, q.z)
        }
        func carryR(_ bi: Int) -> simd_float3x3 {
            simd_float3x3(SIMD3(M[bi].columns.0.x, M[bi].columns.0.y, M[bi].columns.0.z), SIMD3(M[bi].columns.1.x, M[bi].columns.1.y, M[bi].columns.1.z),
                          SIMD3(M[bi].columns.2.x, M[bi].columns.2.y, M[bi].columns.2.z)) * bindFrames[bi].transpose
        }
        // legs: two-bone reach from the hip to the foot (knee out and up)
        for l in legs {
            let sbi = l.front ? 2 : 5
            let hip = carry(sbi, l.hip)
            let foot = toModel(l.foot)
            let L1: Float = 1.4, L2: Float = 1.3
            var d = foot - hip
            let dist = min(L1 + L2 - 0.01, max(0.3, simd_length(d)))
            d = simd_normalize(d)
            let a = acos(max(-1, min(1, (L1 * L1 + dist * dist - L2 * L2) / (2 * L1 * dist))))
            var bendAxis = simd_cross(d, SIMD3(0, 1, 0) * 1 + SIMD3(0, 0, 0))
            if simd_length(bendAxis) < 1e-3 { bendAxis = SIMD3(1, 0, 0) }
            bendAxis = simd_normalize(bendAxis) * (l.side > 0 ? 1 : -1)
            let upper = simd_quatf(angle: -a, axis: bendAxis).act(d)
            let knee = hip + upper * L1
            let lower = foot - knee
            bones[l.upper].simdTransform = creatureBoneTransform(pivot: hip, bind: bindFrames[l.upper], now: creatureFrame(upper, SIMD3(0, 1, 0)))
            bones[l.lower].simdTransform = creatureBoneTransform(pivot: knee, bind: bindFrames[l.lower], now: creatureFrame(lower, SIMD3(1, 0, 0)))
        }
        // gills: ride the head, sway with a slow pulse, flick forward now and then
        let tm = Float(simTime)
        let Rh = carryR(1)
        for (gi, g) in gills.enumerated() {
            let base = carry(1, g.base)
            let sway = 0.08 * sin(tm * 1.3 + Float(gi))
            let fl = flick * flick
            let swimBack: Float = (mode == .rise || mode == .dash) ? 0.35 : 0
            let q = simd_quatf(angle: (sway - fl * 0.55 + swimBack) * g.side, axis: SIMD3(0, 1, 0))
            let dir = Rh * q.act(g.dir)
            bones[g.bone].simdTransform = creatureBoneTransform(pivot: base, bind: bindFrames[g.bone], now: creatureFrame(dir, Rh * SIMD3(0, 1, 0)))
        }
    }

    public func followPoint(_ index: Int) -> SIMD3<Float> { joints.isEmpty ? .zero : joints[2] + SIMD3(0, 2 * k, 0) }
}
