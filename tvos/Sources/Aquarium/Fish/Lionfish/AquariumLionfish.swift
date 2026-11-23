import Foundation
import SceneKit
import simd

// Owner, round 4 ("Mandarin dragonet and lionfish for colour and fins"): one red lionfish. The generated mesh is the
// body (generated with its fins folded); everything that makes a lionfish is procedural and moves:
//  - the pectoral fans: 15 long separate rays a side, each a banded ribbon wide at the root (overlapping into a membrane)
//    and fine at the tip, fanned out sideways and back, each lagging the one before in a slow travelling flutter, the
//    tips curling; spread wide and swung forward when it herds;
//  - 13 tall banded dorsal spines along the back, swaying with a lag;
//  - the brain: hovering slowly nose down near the rocks, now and then herding the nearest small fish with its fans
//    spread and swung forward, then a lightning lunge (a few real tail beats, mouth open) that misses; a long rest after.
// No alpha cards: every ray is its own strip of geometry, shaded in its own shader (bands from the ray coordinate).

extension FishSpecies {
    public static var lionfish: FishSpecies {
        var s = FishSpecies.communityBase(id: "lionfish", lengthCM: 24)   // (a young adult: at 18 cm it was lost on the reef)
        s.lengthSpread = 0.02
        s.waveE0 = 0.04; s.tailAmp = 0.06; s.wavelength = 1.1; s.beatF0 = 1.2; s.beatF1 = 5
        s.thrustBL = 6; s.glideTau = 0.8
        s.turnHover = 0.32; s.turnBeat = 5; s.turnEscape = 20   // (overnight: it turns slowly, fans spread)
        s.pitchMax = 0.45
        s.cruiseBL = 0.18
        s.depthBand = 10...45
        s.eyeLook = FishEyeLook(inner: SIMD3(0.9, 0.35, 0.2), outer: SIMD3(0.55, 0.12, 0.08), pupil: 0.15)
        s.meshFinOpacity = 0.6
        // overnight (reeffish): the mesh's own folded pectorals were a stiff dark plate over the flank; the ray fans replace
        // them, so they shrink into the hinge. A little skin response so the maroon bands read under the actinic blue.
        s.meshPecScale = 0.04
        // (reefremake r3: fishlook dropped the folded fans left in the body group (meshPecSplit, opacity 0), but the
        // generated body has no flank under them, so the cut showed as a dark wedge-shaped slit behind the gill. They stay
        // in the body now, lying flat on the flank under the membranes.)
        s.meshSkinGlow = 0.2
        return s
    }
}

public final class AquariumLionfish: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    private var motor: FishMotor
    private let fishNode: SCNNode
    private let geometry: SCNGeometry
    private let masks: [FishUniformMask]
    private let finMaterial: SCNMaterial
    private let webMaterial: SCNMaterial
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private let start: SIMD3<Float>
    // brain
    private enum Act { case hover, herd, lunge, rest }
    private var act = Act.hover
    private var actLeft: Float = 10
    private var goal = SIMD3<Float>.zero
    private var prey: SIMD3<Float>?
    /// Motion 3 ("stays at the same spot ... mostly facing straight at the glass ... a 45 s head-on hold"): the heading it
    /// hovers on, mostly side-on or three-quarter to the room, a new one every 9 to 18 s, drifting slowly along it
    private var hoverYaw: Float = 0
    private var hoverYawLeft: Float = 0
    // fins
    private var fanPhase: Float = 0
    private var spread: Float = 0.7
    private var swing: Float = 0
    private var gape: Float = 0
    // overnight: the head-down stalking tilt (rad, visual, on top of the motor's pitch), the rays' flow (forward speed
    // and turn rate as the fins feel them, eased so the rays trail and lag) and a slow idle sway
    private var stalkTilt: Float = 0.06
    private var flowF: Float = 0
    private var flowTurn: Float = 0
    private var flowLift: Float = 0
    // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to hovering
    private var taps = FishTapWatch()
    private var hide: FishHide
    private var shade: FishShade?
    private var lastMurkT: Double = 0
    public static let step: Double = 1.0 / 120.0

    /// Fish fix 2: the way out of the path of a moving board (rising in the net, falling, knocked), when one will reach
    /// its fans within about half a second; nil when none threatens.
    private var boardDodge: SIMD3<Float>?
    private var boardDodgeT: Float = 0
    private func dodgeDirection() -> SIMD3<Float>? {
        guard let obs = scene?.sleeveObstacles else { return nil }
        let halfW = (scene?.tank.width ?? 144) / 2
        for o in obs where o.falling && simd_length(o.velocity) > 3 {
            var d: Float = 1e4
            for k in 0...3 { d = min(d, o.distance(to: motor.pos, ahead: Float(k) * 0.18)) }
            guard d - finReach < 6 else { continue }
            let vh = simd_normalize(o.velocity)
            var away = motor.pos - o.center
            away -= vh * simd_dot(away, vh)
            away.y *= 0.3
            if simd_length(away) < 1e-3 { away = SIMD3(motor.pos.x > 0 ? -1 : 1, 0, 0) }
            away = simd_normalize(away)
            // (never into the end glass: along it the other way, toward the middle)
            if abs(motor.pos.x) > halfW - 0.9 * motor.L && away.x * motor.pos.x > 0 { away.x = -away.x }
            if motor.pos.z > -0.9 * motor.L && away.z > 0 { away.z = -abs(away.z) - 0.3 }
            return simd_normalize(away + SIMD3(0, -0.15, 0))
        }
        return nil
    }

    /// Fish fix 2: how far its spread fans and spines reach from the body's axis (cm): the pectoral rays run 0.4 to 0.56
    /// body lengths from a hinge just behind the head, out to the side and down; folded (bolting, hiding) about a third.
    /// Reefremake r3 ("its body swims into the pink anemone"): the reef's keep-out shapes (every coral and anemone
    /// publishes a vertical capsule in `scene.stemObstacles`, the host's crown a sphere), inflated by the tentacles'
    /// reach. Distance and outward direction from p (cm).
    private var reefObs: [AquariumStemObstacle] = []
    private var reefLow: [Int: Float] = [:]
    private var reefLogT: Double = 0
    private var reefNoCrown = false
    private func reefGap(_ p: SIMD3<Float>) -> (d: Float, n: SIMD3<Float>) {
        var best: Float = 1e4, bn = SIMD3<Float>(0, 1, 0)
        for o in reefObs {
            let top = o.base.y + o.height
            var h = SIMD2(p.x - o.base.x, p.z - o.base.z)
            let hl = simd_length(h)
            if hl > 1e-4 { h /= hl } else { h = SIMD2(1, 0) }
            let dr = hl - (o.radius + 2.5)
            let dy: Float = p.y > top + 2.5 ? p.y - (top + 2.5) : (p.y < o.base.y ? o.base.y - p.y : 0)
            let d: Float, n: SIMD3<Float>
            if dy > 0 && dr > 0 { d = sqrt(dr * dr + dy * dy); n = simd_normalize(SIMD3(h.x * dr, p.y > top ? dy : -dy, h.y * dr)) }
            else if dy > 0 { d = dy; n = SIMD3(0, p.y > top ? 1 : -1, 0) }
            else { d = dr; n = SIMD3(h.x, 0, h.y) }
            if d < best { best = d; bn = n }
        }
        if !reefNoCrown, let hc = scene?.plantBed?.reef?.hostCrown {
            let v = p - hc.centre, l = simd_length(v)
            let d = l - hc.crownRadius - 2
            if d < best { best = d; bn = l > 1e-4 ? v / l : SIMD3(0, 1, 0) }
        }
        return (best, bn)
    }
    /// The body's test points: nose, middle, tail on the axis (radius about a fifth of a length) and the two spread fans
    /// below and to each side (the drawn bob and yaw drift included in the margin).
    private func bodyPoints() -> [(SIMD3<Float>, Float)] {
        let L = motor.L, f = motor.forward
        var side = simd_cross(f, SIMD3<Float>(0, 1, 0)); side = simd_length(side) > 1e-4 ? simd_normalize(side) : SIMD3(0, 0, 1)
        let fr = finReach * 0.8
        return [(motor.pos + f * 0.42 * L, 0.14 * L), (motor.pos, 0.22 * L), (motor.pos - f * 0.42 * L, 0.14 * L),
                (motor.pos - f * 0.1 * L + side * fr - SIMD3(0, 0.25 * L, 0), 0.08 * L),
                (motor.pos - f * 0.1 * L - side * fr - SIMD3(0, 0.25 * L, 0), 0.08 * L)]
    }
    /// The least clearance of the whole fish (body and fans) from the reef's corals and anemones (cm), for the log.
    var reefClearance: Float { bodyPoints().map { reefGap($0.0).d - $0.1 }.min() ?? 1e4 }

    private var finReach: Float { motor.L * (0.18 + 0.36 * min(1, spread)) }

    public init?(scene: AquariumScene, scale: Float, start: SIMD3<Float> = SIMD3(-20, 42, -12), label: String = "fish.lionfish") {
        let sp = FishSpecies.lionfish.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp; self.start = start
        baseRandom = scene.random.fork(label); rng = baseRandom
        hide = FishHide(label: label)
        let (n, g) = tp.instance(lengthCM: sp.lengthCM)
        fishNode = n; geometry = g; masks = tp.uniformMasks
        motor = FishMotor(species: sp, length: sp.lengthCM, position: start, yaw: 0.4, rng: baseRandom.fork("motor"))
        // the rays and spines, in the fish's model space (length 1), riding its pose
        let info = AquariumFishAssets.info(sp.id)
        let fins = Self.finGeometry(outline: info.map { FishOutline($0) })
        finMaterial = Self.material(medium: scene.medium)
        fins.materials = [finMaterial]
        let fn = SCNNode(geometry: fins)
        fn.name = "fish.lionfish.rays"
        fishNode.addChildNode(fn)
        // the membranes between the rays: their own see-through material (no depth write) in a second node
        let webs = Self.finGeometry(outline: info.map { FishOutline($0) }, webs: true)
        webMaterial = Self.material(medium: scene.medium, web: true)
        webs.materials = [webMaterial]
        let wn = SCNNode(geometry: webs)
        wn.name = "fish.lionfish.webs"
        wn.renderingOrder = 1
        fishNode.addChildNode(wn)
        node.addChildNode(fishNode)
        node.name = label
        shade = FishShade(node: fishNode)
        reset()
    }

    private func reset() {
        rng = baseRandom; simTime = 0; stepIndex = 0
        motor = FishMotor(species: species, length: species.lengthCM, position: start, yaw: 0.4, rng: baseRandom.fork("motor"))
        act = .hover; actLeft = rng.range(8, 16); goal = start; prey = nil
        fanPhase = 0; spread = 0.7; swing = 0; gape = 0
        stalkTilt = 0.06; flowF = 0; flowTurn = 0; flowLift = 0
        taps.reset(); hide.end(); hide.murk = 0; lastMurkT = 0
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        let h = Float(Self.step)
        taps.ingest(context.disturbances)
        while simTime + Self.step <= context.time + 1e-7 {
            if let d = taps.next(at: simTime, position: motor.pos) { knocked(d) }
            if hide.active && !hide.holding(scene: scene, at: simTime) { release() }
            if stepIndex % 60 == 0 || reefObs.isEmpty { reefObs = scene?.stemObstacles ?? [] }   // (r3: the reef's shapes, twice a second)
            if stepIndex % 4 == 0 && !hide.active { think(h * 4) }
            var it = FishIntent()
            let to = goal - motor.pos, d = simd_length(to)
            it.direction = d > 1e-3 ? to / d : motor.forward
            switch act {
            case .lunge:
                it.speed = 6 * motor.L; it.gait = .burstCoast; it.urgency = 1
            case .herd:
                // stalking: a slow creep, fans spread forward, head down
                it.speed = min(0.16 * motor.L, d * 0.35); it.gait = .hover
            default:
                // overnight: it hovers almost still and drifts (no tail bursts to get about: Justin, "realism"); a slow
                // drift toward the next spot, the body turning slowly to follow
                // motion 3: within a few centimetres of its spot it turns to its own hover heading (side-on or three-quarter,
                // never held head-on) and creeps along it, so it shows its flank and works along the rock face
                let hy = SIMD3<Float>(cos(hoverYaw), -0.05, -sin(hoverYaw))
                let near = 1 - min(1, max(0, (d - 3) / 10))
                it.direction = simd_normalize(it.direction * (1 - near) + hy * near + SIMD3(0, -0.05, 0))
                // (and off the rock: on Night Reef's left it pressed into the rock behind it, the rock's push holding it at
                // the front clamp, facing the glass for the whole clip)
                if let hs = scene?.hardscape {
                    let dr = hs.distance(to: motor.pos)
                    if dr < 0.75 * motor.L {
                        let e: Float = 0.5, p = motor.pos
                        var g = SIMD3(hs.distance(to: p + SIMD3(e, 0, 0)) - dr, hs.distance(to: p + SIMD3(0, e, 0)) - dr, hs.distance(to: p + SIMD3(0, 0, e)) - dr)
                        g.z = min(g.z, 0)   // (never toward the front glass)
                        if simd_length(g) > 1e-4 { it.direction = simd_normalize(it.direction + simd_normalize(g) * (1 - dr / (0.75 * motor.L)) * 1.5) }
                    }
                }
                it.speed = max(min(0.1 * motor.L, d * 0.2), 0.035 * motor.L * near); it.gait = .hover
            }
            motor.gapeBias = gape
            // fish fix 2: round the album (its fans reach half a body to each side), never into it; and out of the way of a
            // board on the move (the old album rising in the net swept through it in the corner): fans folded, a few
            // real tail beats across the board's path
            // (reefremake r3: off the corals and anemones, its fans included, a body length before it gets there)
            if !hide.active && act != .lunge {
                var push = SIMD3<Float>.zero
                for (q, r) in bodyPoints() {
                    let g = reefGap(q + it.direction * 0.4 * motor.L)
                    let room = g.d - r, care = 0.6 * motor.L
                    if room < care { push += g.n * (1 - max(0, room) / care) * 2 }
                }
                if simd_length(push) > 1e-4 {
                    it.direction = simd_normalize(it.direction + push)
                    it.speed = max(it.speed, 0.12 * motor.L)
                }
            }
            if !hide.active { it.direction = FishAlbumKeepOut.steer(scene, pos: motor.pos, dir: it.direction, reach: finReach, look: 0.9 * motor.L) }
            if !hide.active, stepIndex % 4 == 0 { boardDodge = dodgeDirection() ?? (boardDodgeT > 0 ? boardDodge : nil); if boardDodge != nil && boardDodgeT <= 0 { boardDodgeT = 0.8 } }
            if boardDodgeT > 0 { boardDodgeT -= h }
            if let bd = boardDodge, boardDodgeT > 0, !hide.active {
                it.direction = bd; it.speed = 2.6 * motor.L; it.gait = .burstCoast; it.urgency = 0.8
            } else if boardDodgeT <= 0 { boardDodge = nil }
            if hide.active { it = hide.intent(for: motor) }
            if hide.active || boardDodgeT > 0 {
                // (r3: a bolt or a dodge bends round the corals too)
                var push = SIMD3<Float>.zero
                for (q, r) in bodyPoints() {
                    let g = reefGap(q + it.direction * 0.4 * motor.L)
                    if g.d - r < 0.5 * motor.L { push += g.n * (1 - max(0, g.d - r) / (0.5 * motor.L)) * 2 }
                }
                if simd_length(push) > 1e-4 { it.direction = simd_normalize(it.direction + push) }
            }
            if !hide.active { albumFear.apply(scene, &it, &motor, 0) }   // albumfish: it hardly bothers, but keeps a berth
            motor.step(h, intent: it, flow: .zero)
            if hide.active { hide.drive(&motor, h) }
            if let hs = scene?.hardscape {
                // out of the rock along its field's gradient (straight up had carried it over the towers to the surface)
                let r = motor.L * 0.3, dd = hs.distance(to: motor.pos)
                if dd < r {
                    let e: Float = 0.3, p = motor.pos
                    let g = SIMD3(hs.distance(to: p + SIMD3(e, 0, 0)) - hs.distance(to: p - SIMD3(e, 0, 0)),
                                  hs.distance(to: p + SIMD3(0, e, 0)) - hs.distance(to: p - SIMD3(0, e, 0)),
                                  hs.distance(to: p + SIMD3(0, 0, e)) - hs.distance(to: p - SIMD3(0, 0, e)))
                    let n = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3<Float>(0, 1, 0)
                    motor.pos += n * (r - dd)
                    let vn = simd_dot(motor.vel, n); if vn < 0 { motor.vel -= n * vn }
                }
            }
            // (reefremake r3: and never inside a coral or anemone: the deepest overlap of any test point pushes the whole fish
            // out along that shape's normal, at most three body lengths a second, the speed into it taken away; also while
            // it bolts for cover or dodges a board: the log showed every overlap came from a bolt or a dodge)
            do {
                var worst: Float = 0, wn = SIMD3<Float>(0, 1, 0)
                for (q, r) in bodyPoints() { let g = reefGap(q); if r - g.d > worst { worst = r - g.d; wn = g.n } }
                if worst > 0 {
                    // (a bolt for cover sets its position along the bolt's own path every step, so a capped push never kept
                    // up: the log's one overlap, at the start-up bolt; while it bolts the push is whole, and it still changes
                    // continuously with the overlap, so nothing jumps)
                    motor.pos += wn * (hide.active || boardDodgeT > 0 ? worst : min(worst, 4 * motor.L * h))
                    let vn = simd_dot(motor.vel, wn); if vn < 0 { motor.vel -= wn * vn }
                }
            }
            // fish fix 2: no part of it inside an album (it drifted into a resting album's edge and was sliced by it)
            var lp = motor.pos, lv = motor.vel
            let halfT = motor.L * (hide.active ? 0.35 : 0.6)
            let pushed = FishAlbumKeepOut.resolve(scene, pos: &lp, vel: &lv, forward: motor.forward, halfLength: 0.42 * motor.L, reach: finReach,
                                                  zMax: -halfT * 0.6, yMin: halfT + (hide.active ? 2 : 4), xAbs: (scene?.tank.width ?? 144) / 2 - halfT)
            motor.pos = lp; motor.vel = lv
            // (an album coming down on its hiding place: it gives the place up and swims clear, the hide's pin would hold
            // it inside the falling board)
            if pushed > 0.3 && hide.active { release() }
            if let t = scene?.tank {
                // (while it hides it may squeeze in closer to the walls and the floor: the fans are folded)
                let half = motor.L * (hide.active ? 0.35 : 0.6)
                motor.pos.y = min(t.waterline - motor.L * 0.7, max(half + (hide.active ? 2 : 4), motor.pos.y))
                motor.pos.x = min(t.width / 2 - half, max(-t.width / 2 + half, motor.pos.x))
                motor.pos.z = min(-half * 0.6, max(-t.depth + half, motor.pos.z))
            }
            // fins: a slow flutter travelling across the fan; spread and swing ease toward the act's pose
            let spreadT: Float = act == .herd ? 1.0 : (act == .lunge || hide.active || boardDodgeT > 0 ? 0.3 : 0.88)   // (held open most of the time, folded while it bolts)
            let swingT: Float = act == .herd ? 0.35 : (act == .lunge ? -0.4 : 0)
            spread += (spreadT - spread) * min(1, h * (act == .lunge ? 8 : 1.2))
            swing += (swingT - swing) * min(1, h * (act == .lunge ? 8 : 1.0))
            // (motion 3: the big pectorals undulate a little faster at the hover, 0.45 Hz from 0.35, and quicken while it turns)
            fanPhase += h * 2 * .pi * (act == .herd ? 0.7 : 0.62 + 0.4 * min(1, abs(motor.yawRate)))   // (reefremake r2: 0.62 Hz, it read frozen)
            gape += ((act == .lunge ? 1 : 0) - gape) * min(1, h * 12)
            // head down when it stalks (and a little at rest), level for the lunge; a slow sway of its own
            let tiltT: Float = act == .herd ? 0.42 : (act == .lunge || hide.active ? 0.05 : 0.1 + 0.05 * sin(Float(simTime) * 0.23))
            stalkTilt += (tiltT - stalkTilt) * min(1, h * (act == .lunge ? 6 : 0.6))
            // what the rays feel: speed through the water and the turn, eased (the rays lag the body)
            let vfw = simd_dot(motor.vel, motor.forward) / motor.L
            flowF += (vfw - flowF) * min(1, h * 3)
            flowTurn += (motor.yawRate - flowTurn) * min(1, h * 2.5)
            flowLift += (motor.vel.y / motor.L - flowLift) * min(1, h * 2.5)
            if AQMotionLog.on && stepIndex % 60 == 0 {
                AQMotionLog.write(simTime, "lionfish", String(format: "big act %@ speed %.1f yaw %.2f hoveryaw %.2f yawrate %.2f fan %.2f", "\(act)", simd_length(motor.vel), motor.yaw, hoverYaw, motor.yawRate, spread), motor.pos)
            }
            if AQMotionLog.on && stepIndex % 12 == 0 {
                // (r3: the closest approach of the whole fish to each coral and anemone, one line per shape every 10 s)
                let pts = bodyPoints()
                for (k, o) in reefObs.enumerated() {
                    let one = [o]
                    let keep = reefObs; reefObs = one; reefNoCrown = true
                    let c = pts.map { reefGap($0.0).d - $0.1 }.min() ?? 1e4
                    reefObs = keep; reefNoCrown = false
                    reefLow[k] = min(reefLow[k] ?? 1e4, c)
                }
                if simTime - reefLogT >= 10 {
                    reefLogT = simTime
                    for (k, v) in reefLow.sorted(by: { $0.key < $1.key }) where k < reefObs.count {
                        let o = reefObs[k]
                        AQMotionLog.write(simTime, "lionfish", String(format: "reef shape %d r %.1f h %.1f least clearance %.1f cm", k, o.radius, o.height, v), o.base)
                    }
                }
            }
            simTime += Self.step; stepIndex += 1
        }
        FishAlbumKeepOut.track("lionfish", scene, pos: motor.pos, forward: motor.forward, halfLength: 0.42 * motor.L, reach: finReach, t: simTime)
        hide.stepMurk(position: motor.pos, scene: scene, dt: Float(simTime - lastMurkT)); lastMurkT = simTime
        shade?.set(hide.murk)
        // (reefremake r2: a hovering lionfish is never still: a slow bob and yaw drift on top of the motor's pose, as drawn)
        let tt = Float(simTime)
        let calm: Float = act == .lunge || hide.active ? 0 : 1
        fishNode.simdPosition = motor.pos + SIMD3(0, calm * 0.025 * motor.L * sin(tt * 0.9), 0)
        fishNode.simdOrientation = simd_quatf(angle: motor.yaw + calm * (0.1 * sin(tt * 0.31) + 0.04 * sin(tt * 0.83)), axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: motor.pitch - stalkTilt + calm * 0.04 * sin(tt * 0.9 + 1.2), axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: motor.roll, axis: SIMD3(1, 0, 0))
        var u = motor.uniforms
        u.wave.y *= act == .lunge || hide.active ? 1 : 0.5   // (hovering: the tail only sways)
        u.apply(to: geometry, masks: masks)
        let fan = NSValue(scnVector4: SCNVector4(SIMD4<Float>(fanPhase, spread, swing, Float(simTime))))
        let flow = NSValue(scnVector4: SCNVector4(SIMD4<Float>(flowF, flowTurn, flowLift, 0)))
        for m in [finMaterial, webMaterial] { m.setValue(fan, forKey: "lf_fan"); m.setValue(flow, forKey: "lf_flow") }
        society?.schools[species.id] = [FishBody(position: motor.pos, velocity: motor.vel, forward: motor.forward,
                                                 radius: motor.L * 0.7, threat: act == .lunge ? 1 : 0.3)]
        scene?.pushPlants(at: motor.pos, radius: motor.L * 0.6, velocity: motor.vel)
    }

    /// A knock reached it: a C-start away and a dash into cover the couch cannot see, fans folded back.
    private func knocked(_ d: AquariumDisturbance) {
        guard let sc = scene else { return }
        if !hide.active || !hide.arrived(motor.pos, within: motor.L) {
            hide.start(scene: sc, from: motor.pos, band: 13...45, reach: 90, bodyLength: motor.L, inset: 0.35 * motor.L, minY: 0.35 * motor.L + 2, at: simTime)
            motor.startle(awayYaw: hide.awayYaw(from: motor.pos), strength: 1)
        }
        act = .rest; prey = nil
    }

    /// The shared clock says it may come out: hover and drift on from where it is.
    private func release() {
        hide.end()
        act = .hover; actLeft = rng.range(4, 9); goal = motor.pos; prey = nil
    }

    private func think(_ dt: Float) {
        actLeft -= dt
        if act == .hover || act == .rest { goal.z = min(goal.z, -16) }   // (motion 3: a spot it can reach, off the front glass)
        hoverYawLeft -= dt
        if hoverYawLeft <= 0 {
            hoverYawLeft = rng.range(9, 18)
            // side-on to the room (yaw 0 or pi) give or take 0.5 rad toward the back, toward the middle of the tank more often
            let towardMiddle: Float = motor.pos.x > 0 ? .pi : 0
            let base: Float = rng.unit() < 0.7 ? towardMiddle : (.pi - towardMiddle)
            hoverYaw = aqWrap(base + (base == 0 ? 1 : -1) * rng.range(-0.15, 0.5))
        }
        let tank = scene?.tank
        let halfW = (tank?.width ?? 144) / 2 - 20
        switch act {
        case .hover, .rest:
            if actLeft <= 0 {
                // herd the nearest small fish if one is in reach, else drift to a new spot low by the rocks
                let small = smallFish()
                if act == .hover, let p = small.min(by: { simd_length($0.position - motor.pos) < simd_length($1.position - motor.pos) }),
                   simd_length(p.position - motor.pos) < 45 {
                    act = .herd; actLeft = rng.range(6, 10); prey = p.position
                } else {
                    act = .hover; actLeft = rng.range(10, 22)
                    // open water in front (not behind the rock towers of the reef, where it was lost), clear of the rock
                    for _ in 0..<10 {
                        // (motion 3: z -34 to -16, was -22 to -9: the front clamp holds its centre at about -11, so goals in front
                        // of it were never reached and it hung pressed to the front glass facing the room, 45 s head-on)
                        goal = SIMD3(rng.range(-halfW, halfW), rng.range(24, 48), rng.range(-34, -16))
                        if (scene?.hardscape?.distance(to: goal) ?? 99) > motor.L * 0.9 && FishAlbumKeepOut.distance(scene, goal) > motor.L * 0.9 && (FishAlbumFear.of(scene)?.planClearance(goal) ?? 1e4) > motor.L && (FishAlbumFear.of(scene)?.wedge(goal, L: motor.L).w ?? 0) <= 0
                            && reefGap(goal).d > motor.L * 1.1 { break }   // (r3: and clear of the corals)
                    }
                }
            }
        case .herd:
            if let p = smallFish().min(by: { simd_length($0.position - motor.pos) < simd_length($1.position - motor.pos) }) {
                prey = p.position
            }
            if let p = prey {
                goal = p - motor.forward * motor.L * 0.9
                if simd_length(p - motor.pos) < motor.L * 1.3 || actLeft <= 0 {
                    // the lightning gulp: a short lunge past where the fish was (it misses)
                    act = .lunge; actLeft = 0.35 * species.timeScale
                    goal = p + simd_normalize(p - motor.pos + SIMD3(0.001, 0, 0)) * motor.L
                    scene?.disturb(AquariumDisturbance(position: p, strength: 0.5, time: simTime))
                }
            }
        case .lunge:
            // (motion 3: a 15 to 30 s rest, was 40 to 80 s, and it drifts on along its heading meanwhile)
            if actLeft <= 0 {
                act = .rest; actLeft = rng.range(15, 30); hoverYawLeft = min(hoverYawLeft, 2)
                let halfW = (scene?.tank.width ?? 144) / 2 - 20
                goal = motor.pos
                for _ in 0..<10 {
                    let g = SIMD3<Float>(max(-halfW, min(halfW, motor.pos.x + rng.range(-25, 25))), rng.range(24, 48), rng.range(-34, -16))
                    if (scene?.hardscape?.distance(to: g) ?? 99) > motor.L * 0.9 && FishAlbumKeepOut.distance(scene, g) > motor.L * 0.9 && (FishAlbumFear.of(scene)?.planClearance(g) ?? 1e4) > motor.L && (FishAlbumFear.of(scene)?.wedge(g, L: motor.L).w ?? 0) <= 0
                        && reefGap(g).d > motor.L * 1.1 { goal = g; break }   // (r3: and clear of the corals)
                }
                goal.z = min(goal.z, -16)
            }
        }
    }

    /// The small fish it may stalk (overnight: the community lists include the lionfish itself and the big fish; it used
    /// to pick itself, at distance 0, and lunge at nothing straight away).
    private func smallFish() -> [FishBody] {
        guard let soc = society else { return [] }
        var out = soc.tetras
        for (k, list) in soc.schools where k != species.id { out += list.filter { $0.radius < 0.45 * motor.L } }
        return out.filter { simd_length($0.position - motor.pos) > 0.5 }
    }

    public var positions: [SIMD3<Float>] { [motor.pos] }
    public var centroid: SIMD3<Float> { motor.pos }

    // MARK: the rays

    static let pecRays = 15, dorsalSpines = 13

    /// Rays as ribbons in a canonical frame: each vertex carries uv = (t along the ray, ray code), the ray's own
    /// hinge in the position and its length and half width in the vertex colour (the shader builds the pose).
    /// Codes: pectoral right 0...14 -> 0.0...0.98, pectoral left 1.0...1.98, dorsal 2.0...2.98.
    /// Overnight: `webs` builds the membranes instead: a strip between each pair of neighbouring rays whose vertices sit
    /// on the two rays' centre lines (same codes, width 0, u = 2 + t), so the shader poses them with the rays exactly and
    /// the membrane follows every flex. The surface shader cuts the scalloped free edge (the rays run on past it).
    static func finGeometry(outline: FishOutline?, webs: Bool = false) -> SCNGeometry {
        var p = [SCNVector3](), n = [SCNVector3](), uv = [CGPoint](), idx = [UInt32](), col = [SIMD4<Float>]()
        struct Ray { var hinge: SIMD3<Float>; var len: Float; var width: Float; var code: Float }
        var rays = [[Ray]]()   // per fin, in order
        // pectorals: a hinge low behind the gill cover, each side
        for side in 0..<2 {
            let z: Float = side == 0 ? 0.06 : -0.06
            var fin = [Ray]()
            for k in 0..<pecRays {
                let f = Float(k) / Float(pecRays - 1)
                // the middle rays longest, the lowest ones short and stout (Pterois volitans)
                fin.append(Ray(hinge: SIMD3(0.5 - 0.3 - 0.012 * f, -0.03 - 0.03 * f, z),
                               len: 0.4 + 0.16 * sin(f * .pi) - 0.12 * f - 0.08 * (1 - f) * (1 - f), width: 0.012,
                               code: Float(side) + f * 0.98))
            }
            rays.append(fin)
        }
        // dorsal spines along the back
        var dfin = [Ray]()
        for k in 0..<dorsalSpines {
            let f = Float(k) / Float(dorsalSpines - 1)
            let s = 0.2 + 0.4 * f
            let top = (outline.map { $0.top(s) } ?? 0.12) - 0.01
            let len: Float = 0.26 * (1 - 0.5 * f) + 0.05 + 0.03 * sin(Float(k) * 2.3)
            dfin.append(Ray(hinge: SIMD3(0.5 - s, top, 0), len: len, width: 0.008, code: 2 + f * 0.98))
        }
        rays.append(dfin)
        if !webs {
            for fin in rays {
                for r in fin {
                    let seg = 16
                    let base = UInt32(p.count)
                    for i in 0...seg {
                        let t = Float(i) / Float(seg)
                        let w = r.width * (1 - 0.84 * pow(t, 0.6))
                        for side: Float in [-1, 1] {
                            p.append(SCNVector3(r.hinge.x, r.hinge.y, r.hinge.z))
                            n.append(SCNVector3(0, 0, 1))
                            col.append(SIMD4(r.len, side * w, 0, 1))
                            uv.append(CGPoint(x: CGFloat(t), y: CGFloat(r.code)))
                        }
                    }
                    for i in 0..<seg {
                        let a = base + UInt32(i * 2)
                        idx += [a, a + 2, a + 1, a + 1, a + 2, a + 3]
                    }
                }
            }
        } else {
            for (fi, fin) in rays.enumerated() {
                // the pectoral membranes reach about two thirds out, the dorsal's only the lowest third
                let tMax: Float = fi < 2 ? 0.74 : 0.42
                let seg = fi < 2 ? 10 : 6
                for k in 0..<(fin.count - 1) {
                    let a = fin[k], b = fin[k + 1]
                    let base = UInt32(p.count)
                    for i in 0...seg {
                        let t = tMax * Float(i) / Float(seg)
                        for r in [a, b] {
                            p.append(SCNVector3(r.hinge.x, r.hinge.y, r.hinge.z))
                            n.append(SCNVector3(0, 0, 1))
                            col.append(SIMD4(r.len, 0, 0, 1))
                            uv.append(CGPoint(x: CGFloat(2 + t), y: CGFloat(r.code)))
                        }
                    }
                    for i in 0..<seg {
                        let q = base + UInt32(i * 2)
                        idx += [q, q + 2, q + 1, q + 1, q + 2, q + 3]
                    }
                }
            }
        }
        let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: col.count, usesFloatComponents: true, componentsPerVector: 4,
                                   bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        return SCNGeometry(sources: [SCNGeometrySource(vertices: p), SCNGeometrySource(normals: n), SCNGeometrySource(textureCoordinates: uv), cs],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    static func material(medium: AquariumMedium, web: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.isDoubleSided = true
        m.roughness.contents = NSNumber(value: web ? 0.6 : 0.45)
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = !web
        // fishlook: the membranes take the translucent medium (the haze weighted by their coverage; the opaque variant laid
        // the full haze over the see-through sheet, so the fans read as solid smoky plates)
        medium.apply(to: m, fragment: web ? FishSwimShader.translucentFragment : AQShaders.mediumFragment,
                     extra: [.geometry: geometryShader, .surface: web ? webSurfaceShader : surfaceShader])
        m.setValue(NSValue(scnVector4: SCNVector4(0, 0.7, 0, 0)), forKey: "lf_fan")
        m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "lf_flow")
        return m
    }

    /// The pose of every ray (and of the membranes, whose vertices sit on the rays). lf_fan: flutter phase, spread,
    /// forward swing, time. lf_flow (overnight): forward speed (body lengths/s), turn rate (rad/s), vertical speed
    /// (body lengths/s), eased in Swift so the rays lag the body: they trail back with speed, the tips most, bow
    /// against a turn and lift or droop as it sinks or rises; each ray its own flutter and a slow breathing of the fan.
    static let geometryShader = """
    #pragma arguments
    float4 lf_fan;
    float4 lf_flow;
    #pragma body
    float3 H = _geometry.position.xyz;
    float len = _geometry.color.x;
    float wofs = _geometry.color.y;
    float tRaw = _geometry.texcoords[0].x;
    float t = tRaw > 1.5 ? tRaw - 2.0 : tRaw;
    float code = _geometry.texcoords[0].y;
    float part = floor(code + 0.001);
    float f = clamp((code - part) / 0.98, 0.0, 1.0);
    float3 dir, wdir;
    float ph = lf_fan.x;
    float flutter = sin(ph - f * 2.4 - t * 2.2) + 0.35 * sin(ph * 1.7 + f * 5.3 - t * 3.1 + part * 1.3);
    float trail = clamp(lf_flow.x, -0.5, 2.5);
    float turn = clamp(lf_flow.y, -1.5, 1.5);
    float lift = clamp(lf_flow.z, -1.0, 1.0);
    float t2 = t * t;
    if (part < 1.5) {
        float side = part < 0.5 ? 1.0 : -1.0;
        // the fan: from pointing down and back (f 0) to up and back (f 1), spread with lf_fan.y, swung forward with .z;
        // it breathes slowly (the rays part and close a little)
        float breathe = 0.06 * sin(lf_fan.w * 0.9 + side);
        float a = mix(-1.0, 0.82, f) * (0.55 + 0.45 * lf_fan.y + breathe)
                + 0.13 * sin(ph * 0.8 - f * 2.0 + side * 0.9);   // (reefremake r2: the whole fan rows slowly, each ray behind the last)
        // overnight: held at about 45 degrees out from the flank (it was near square to the body: edge on to the room
        // it read as a striped plate hanging down), wider and forward when it herds
        float yawOut = (0.42 + 0.42 * lf_fan.y) + lf_fan.z;
        // the outer fan in a turn opens, the inner one closes; moving forward folds both back a little
        yawOut += -side * turn * 0.25 - trail * 0.12;
        float droop = -0.42 * t2 + 0.3 * flutter * t - 0.25 * lift * t2;   // (reefremake r2: 0.12 was invisible on screen)
        float3 back = float3(-1.0, 0.0, 0.0);
        float3 out = float3(0.0, 0.0, side);
        float3 up = float3(0.0, 1.0, 0.0);
        float3 d0 = normalize(back * cos(yawOut) + out * sin(yawOut));
        dir = normalize(d0 * cos(a) + up * sin(a) + up * droop + out * (0.2 * flutter * t)
                        + back * (0.35 * trail * t2) + float3(0.0, 0.0, -1.0) * (0.22 * turn * t2));
        wdir = normalize(cross(dir, out));
    } else {
        // dorsal spines: up and back, raked more toward the rear, curving back toward the tip, swaying with a lag; they
        // lay back with speed and lean out of a turn
        float rake = 0.48 + 0.55 * f - 0.2 * lf_fan.y + 0.35 * t2 + 0.3 * trail * t2 + 0.12 * sin(ph * 0.9 - f * 4.0) * t;
        float sway = 0.2 * sin(ph * 0.7 - f * 3.0) * t - 0.25 * turn * t2;   // (reefremake r2: each spine out of phase, visibly)
        dir = normalize(float3(-sin(rake), cos(rake), sway));
        wdir = float3(1.0, 0.0, 0.0);
    }
    float3 pos = H + dir * (t * len) + wdir * wofs;
    _geometry.position.xyz = pos;
    _geometry.normal = normalize(cross(dir, wdir));
    """

    /// The rays: irregular maroon and cream bands (each ray its own phase and spacing, about nine bands on a pectoral
    /// ray, the pale bands narrower), a solid spine at the tip, the dorsal spines' tips pale.
    static let surfaceShader = """
    #pragma body
    float t = _surface.diffuseTexcoord.x;
    float code = _surface.diffuseTexcoord.y;
    float part = floor(code + 0.001);
    float f = fract(code);
    float bt = t * (part < 1.5 ? 9.0 : 7.0) * (0.85 + 0.3 * fract(f * 7.31)) + f * 3.7 + 0.25 * sin(t * 9.0 + f * 11.0);
    float bands = smoothstep(0.42, 0.72, abs(fract(bt) - 0.5) * 2.0);
    float3 maroon = mix(float3(0.58, 0.08, 0.05), float3(0.36, 0.06, 0.05), fract(f * 3.1)), cream = float3(0.95, 0.9, 0.84);
    float3 c = mix(maroon, cream, bands);
    if (part > 1.5) { c = mix(c, cream, smoothstep(0.8, 0.97, t)); }
    float alpha = mix(0.75, 0.97, smoothstep(0.0, 0.3, t));
    _surface.diffuse = float4(c * alpha, alpha);
    _surface.ambientOcclusion = 1.0;
    _surface.emission.rgb += c * 0.14 * alpha;   // (the bands still read under the actinic mood)
    """

    /// The membranes: thin and see-through, the ray bands carried faintly across them, spotted near the root, a
    /// scalloped free edge that dips between the rays (the rays run on past it), clearer toward the edge.
    static let webSurfaceShader = """
    #pragma body
    float t = _surface.diffuseTexcoord.x - 2.0;
    float code = _surface.diffuseTexcoord.y;
    float part = floor(code + 0.001);
    float f = clamp((code - part) / 0.98, 0.0, 1.0);
    float nRays = part < 1.5 ? 14.0 : 12.0;
    float across = fract(f * nRays + 0.0001);
    float sc = sin(3.14159 * across);
    float tMax = part < 1.5 ? 0.8 : 0.42;   // (r3: the membrane reaches 80 percent up the rays; the rest are free spines)
    float edge = tMax * (1.0 - (part < 1.5 ? 0.42 : 0.55) * sc);
    float inside = 1.0 - smoothstep(edge - 0.06, edge, t);
    float bt = t * (part < 1.5 ? 9.0 : 7.0) + f * 3.7;
    float bands = smoothstep(0.42, 0.72, abs(fract(bt) - 0.5) * 2.0);
    // (reefremake r3: a membrane you can see, tinted like the fish: a smoky maroon-brown, darker toward the root, the
    // ray bands only faint across it; the rays on top stay the stronger element)
    float3 tint = mix(float3(0.5, 0.34, 0.36), float3(0.8, 0.68, 0.7), smoothstep(0.0, 0.6, t));   // (the body's own greyed mauve)
    float3 c = mix(tint, mix(float3(0.5, 0.12, 0.08), float3(0.82, 0.76, 0.7), bands), 0.3);
    // dark speckles near the root of the pectoral membranes
    float sp = step(0.82, fract(sin(dot(float2(floor(t * 40.0), floor(across * 6.0 + f * 90.0)), float2(12.99, 78.23))) * 43758.5));
    c = mix(c, float3(0.15, 0.05, 0.05), sp * (1.0 - smoothstep(0.1, 0.35, t)) * (part < 1.5 ? 0.8 : 0.0));
    float alpha = inside * mix(0.8, 0.5, smoothstep(0.0, edge, t));   // (r3: 0.3 to 0.1 left the rays floating in nothing)
    _surface.diffuse = float4(c * alpha, alpha);
    _surface.ambientOcclusion = 1.0;
    _surface.emission.rgb += c * 0.03 * alpha;   // (r3: lit by the tank, little light of its own)
    """
}
