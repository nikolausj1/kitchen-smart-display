import Foundation
import SceneKit
import simd

// A surgeonfish with a brain of its own: the blue tang (and, on the same brain, the yellow tang). A constant cruiser:
// long sweeping legs end to end of the tank at varied heights and depths; every 25 to 60 s it goes to the rock and
// grazes along it; at night (`scene.fishActivity` below 0.5) it wedges itself low against the rock and barely moves.
//
// Overnight (reeffish), the body mechanics (Justin: "every now and then it just kind of warps around. If it hits a rock
// it doesn't quite feel real"). What warped, and what replaced it:
//  - rock: the old brain swam straight at its goal and, inside the rock, was lifted straight up out of it (a vertical
//    snap). Now it looks ahead along its path with the shared obstacle field (`FishObstacleField.steer`, the probes
//    reach about two body lengths at cruise), slows as the gap closes, slides along the surface or peels away, and the
//    hard limit (`resolve`) only ever nudges it out along the surface normal;
//  - the glass, the surface and the floor: no clamp at all before (a bolt could carry it through); now it steers off
//    them a body length out, with a soft clamp behind that;
//  - its heading: the wanted direction is low-passed (about a third of a second), so a new goal, an obstacle or a fish
//    in the way never swings it round in one frame;
//  - its body: tangs swim by rowing the pectorals with a stiff body (labriform) and use the tail only to burst. The
//    motor's steady gait gives the speed; the shader sees the tail wave and the turning bend cut to a third, and both
//    pectorals row together, harder with speed, the outer fin harder in a turn. A burst (the knock, a dash) gets the
//    whole tail back. It banks into its turns and stays nearly level (pitch capped);
//  - other fish: it gives the big fish (the lionfish, the other tang) room instead of swimming through them;
//  - grazing: it picks a spot on the rock, comes in slowly nose first, tilted over toward the surface, pecks, backs off a
//    little and moves a few centimetres along the rock to the next spot (each spot found from the rock's own distance
//    field, so it follows the surface).
// Built like the other species (FishTemplate method C with the TV level, moving eyes, FishLook); one fish, its own node.

public final class AquariumBlueTang: AquariumAnimals, FishSocietyMember {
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
    private let field: FishObstacleField
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private let start: SIMD3<Float>
    private enum Act { case cruise, graze, sleep }
    private var act = Act.cruise
    private var actLeft: Float = 8
    private var goal = SIMD3<Float>.zero
    /// The rock spot being grazed (or slept against) and the rock's outward normal there.
    private var rock: SIMD3<Float>?
    private var rockN = SIMD3<Float>(0, 1, 0)
    private var pickLeft: Float = 0
    private var side: Float = 1
    private var nextGraze: Float = 30
    private var tilt: Float = 0
    /// (reefremake) seconds spent out of sight behind an album
    private var hiddenFor: Float = 0
    // the smoothed steering and the body's look
    private var heading = SIMD3<Float>(1, 0, 0)
    private var speedWish: Float = 0
    private var rowPhase: Float = 0
    private var stiff: Float = 1
    // reefremake r2: the tail's own sweep (with every change of speed or direction) and the eased turn bend
    private var tailPhase: Float = 0
    private var tailAmp: Float = 0.03
    private var lastVf: Float = 0
    private var turnBend: Float = 0
    private var bank: Float = 0
    // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to its legs
    private var taps = FishTapWatch()
    private var hide: FishHide
    private var shade: FishShade?
    private var lastMurkT: Double = 0
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, scale: Float, species base: FishSpecies = .blueTang, label: String = "fish.bluetang") {
        let sp = base.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp
        baseRandom = scene.random.fork(label); rng = baseRandom
        hide = FishHide(label: label)
        field = FishObstacleField(scene: scene)
        let (n, g) = tp.instance(lengthCM: sp.lengthCM)
        fishNode = n; geometry = g; masks = tp.uniformMasks
        // (reefremake r2: a matte, leathery skin, not plastic or brass: no clear coat, no metal, rougher; on the skin
        // materials of this instance only)
        for m in g.materials where (m.shaderModifiers?.values.joined() ?? "").contains("fs_iridGlow") {
            m.clearCoat.contents = NSNumber(value: 0)
            m.metalness.contents = NSNumber(value: 0)
            m.roughness.contents = NSNumber(value: sp.id == "yellowtang" ? 0.72 : 0.62)
        }
        // a start in clear water (each tang its own, from its label's stream)
        var r0 = scene.random.fork(label + ".start")
        var s0 = SIMD3<Float>(-30, 40, -20)
        for _ in 0..<16 {
            // (reefremake: never in the middle, where the album stands between it and the couch)
            let p = SIMD3<Float>((r0.unit() < 0.5 ? -1 : 1) * r0.range(32, 56), r0.range(max(sp.depthBand.lowerBound, 26), min(sp.depthBand.upperBound, 56)), r0.range(-30, -14))
            if (scene.hardscape?.distance(to: p) ?? 99) > sp.lengthCM * 1.2 { s0 = p; break }
        }
        start = s0
        motor = FishMotor(species: sp, length: sp.lengthCM, position: s0, yaw: 0, rng: baseRandom.fork("motor"))
        node.addChildNode(fishNode)
        node.name = label
        shade = FishShade(node: fishNode)
        reset()
    }

    private func reset() {
        rng = baseRandom; simTime = 0; stepIndex = 0
        motor = FishMotor(species: species, length: species.lengthCM, position: start, yaw: start.x > 0 ? .pi : 0, rng: baseRandom.fork("motor"))
        act = .cruise; actLeft = 0; side = 1; nextGraze = rng.range(20, 40); tilt = 0; rock = nil; pickLeft = 0
        heading = motor.forward; speedWish = 0; rowPhase = 0; stiff = 1; bank = 0
        tailPhase = 0; tailAmp = 0.03; lastVf = 0; turnBend = 0
        goal = start
        taps.reset(); hide.end(); hide.murk = 0; lastMurkT = 0
    }

    private var halfW: Float { (scene?.tank.width ?? 144) / 2 - species.lengthCM * 1.1 }

    /// The rock's outward normal at p (central differences on the hardscape field).
    private func rockNormal(_ p: SIMD3<Float>) -> SIMD3<Float> {
        guard let hs = scene?.hardscape else { return SIMD3(0, 1, 0) }
        let e: Float = 0.6
        let g = SIMD3(hs.distance(to: p + SIMD3(e, 0, 0)) - hs.distance(to: p - SIMD3(e, 0, 0)),
                      hs.distance(to: p + SIMD3(0, e, 0)) - hs.distance(to: p - SIMD3(0, e, 0)),
                      hs.distance(to: p + SIMD3(0, 0, e)) - hs.distance(to: p - SIMD3(0, 0, e)))
        return simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
    }

    /// A point on the rock's surface to graze (or sleep against), on a face the fish can reach from open water and not
    /// against the back glass: down from a random spot until the rock is near, then onto its surface. nil without rock.
    private func rockPoint(low: Bool) -> SIMD3<Float>? {
        guard let hs = scene?.hardscape else { return nil }
        let L = species.lengthCM
        for _ in 0..<16 {
            var p = SIMD3<Float>(rng.range(-halfW, halfW), low ? 26 : 55, rng.range(-34, -10))
            while p.y > 4 {
                let d = hs.distance(to: p)
                if d < L * 0.5 {
                    let n = rockNormal(p)
                    let q = p - n * d            // on the surface
                    // a face it can come at: not a ceiling underneath, with room in front of it
                    if n.y > -0.3, hs.distance(to: q + n * L * 0.9) > L * 0.6, q.z < -L * 0.5, !inCrown(q, margin: L * 0.6),
                       !behindAlbum(q + n * L * 0.5), clearOfCoral(q + n * L * 0.5),
                       FishAlbumKeepOut.distance(scene, q) > 2.2 * L { return q }   // (r2: not at the album's edge)
                    break
                }
                p.y -= 1
            }
        }
        return nil
    }

    /// (reefremake) True when an album stands between the couch and p (the camera looks along -z): it grazed for ten
    /// seconds at a time on the rock behind the board, out of sight.
    private func behindAlbum(_ p: SIMD3<Float>) -> Bool {
        guard let sc = scene else { return false }
        var q = p
        while q.z < -1 {
            if FishAlbumKeepOut.distance(sc, q) < species.lengthCM * 0.3 { return true }
            q.z += 2
        }
        return false
    }

    /// (reefremake) No coral or stem within half a body of p: it grazed with a coral head through its belly.
    private func clearOfCoral(_ p: SIMD3<Float>) -> Bool {
        let r = species.lengthCM * 0.5
        guard let st = field.stems.nearest(p, reach: r, firmOnly: false) else { return true }
        return st.d > r
    }

    /// Room from the other big fish (the lionfish, the other tang, the moray or the shark when they come): a push away
    /// from whoever is closer than both bodies plus a margin, stronger the closer.
    private func fishRoom() -> SIMD3<Float> {
        guard let soc = society else { return .zero }
        var push = SIMD3<Float>.zero
        let me = motor.pos, L = motor.L
        for (k, list) in soc.schools where k != species.id {
            for b in list where b.radius > 0.25 * L {
                let d = me - b.position, l = simd_length(d)
                let need = b.radius + 0.6 * L + 0.5 * L
                guard l < need, l > 1e-3 else { continue }
                push += d / l * (1 - l / need) * 1.6
            }
        }
        for b in soc.big {
            let d = me - b.position, l = simd_length(d)
            let need = b.radius + 1.1 * L
            guard l < need, l > 1e-3 else { continue }
            push += d / l * (1 - l / need) * 1.6
        }
        return push
    }

    /// The giant host anemone's crown is an obstacle (the clownfish's home), never a bed: a sphere round the tentacle mass.
    private func inCrown(_ p: SIMD3<Float>, margin: Float) -> Bool {
        guard let hc = scene?.plantBed?.reef?.hostCrown else { return false }
        return simd_length(p - hc.centre) < hc.crownRadius + 0.5 * species.lengthCM + margin
    }
    private func crownRoom() -> SIMD3<Float> {
        guard let hc = scene?.plantBed?.reef?.hostCrown else { return .zero }
        let d = motor.pos - hc.centre, l = simd_length(d)
        let need = hc.crownRadius + motor.L * 1.6
        guard l < need, l > 1e-3 else { return .zero }
        return d / l * (1 - l / need) * 3
    }

    /// Off the glass, the surface and the sand a body length before it gets there.
    private func wallRoom() -> SIMD3<Float> {
        guard let t = scene?.tank else { return .zero }
        let p = motor.pos, m = motor.L * 1.1
        var push = SIMD3<Float>.zero
        let w = t.width / 2
        if p.x > w - m { push.x -= (p.x - (w - m)) / m }
        if p.x < -w + m { push.x += (-w + m - p.x) / m }
        if p.z > -m * 0.8 { push.z -= (p.z + m * 0.8) / m }
        if p.z < -t.depth + m * 0.8 { push.z += (-t.depth + m * 0.8 - p.z) / m }
        if p.y > t.waterline - m { push.y -= (p.y - (t.waterline - m)) / m }
        if p.y < m * 0.6 + 2 { push.y += (m * 0.6 + 2 - p.y) / m }
        return push * 1.5
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        let h = Float(Self.step)
        taps.ingest(context.disturbances)
        while simTime + Self.step <= context.time + 1e-7 {
            if let d = taps.next(at: simTime, position: motor.pos) { knocked(d) }
            if hide.active && !hide.holding(scene: scene, at: simTime) { release() }
            if stepIndex % 4 == 0 && !hide.active { think(h * 4) }
            let L = motor.L
            var it = FishIntent()
            var target = goal
            var near = false
            if act != .cruise, let r = rock {
                // stand off the surface by a little more than the snout, then come in to peck
                let stand: Float = act == .graze ? (pickLeft > 0.35 ? 0.42 : 0.62) : 0.5
                target = r + rockN * L * stand
                near = simd_length(target - motor.pos) < L * 1.4
            }
            let to = target - motor.pos, d = simd_length(to)
            var want = d > 1e-3 ? to / d : motor.forward
            var speed: Float
            switch act {
            case .cruise: speed = species.cruiseBL * L * min(1, 0.35 + d / (2.5 * L))
            case .graze: speed = near ? min(0.45 * L, d * 1.2) : min(species.cruiseBL * L, max(0.5 * L, d * 0.8))
            case .sleep: speed = min(0.4 * L, d * 0.6)
            }
            if near {
                // nose into the rock: face the surface (against its normal), a little along it so it is not square on
                let along = simd_normalize(simd_cross(rockN, SIMD3(0, 1, 0)) + SIMD3(0.001, 0, 0)) * side
                want = simd_normalize(-rockN * 0.8 + along * 0.35 + to * (0.6 / max(d, 0.5)))
            }
            // see the rock coming: the obstacle field bends the wish along the surface; slow down as the gap closes
            if !near {
                let probeAhead = field.probe(motor.pos + heading * (L * 1.4 + max(0, simd_dot(motor.vel, heading)) * 0.6),
                                             obstacles: [], normalWithin: 0, stemsToo: false).d
                let gap = probeAhead - 0.3 * L
                speed *= max(0.45, min(1, gap / (1.2 * L)))
                want = field.steer(position: motor.pos, velocity: motor.vel, forward: motor.forward, desire: want,
                                   length: L, radius: 0.3 * L, range: 2.2 * L, side: side)
            }
            want += fishRoom() + wallRoom() + crownRoom()
            if simd_length(want) < 1e-4 { want = motor.forward }
            want = simd_normalize(want)
            // the heading eases toward the wish (no swing in one frame)
            heading = simd_normalize(heading + (want - heading) * min(1, h * 3.2))
            speedWish += (speed - speedWish) * min(1, h * 1.5)
            // fish fix 2: round the album, its tall fins included
            it.direction = FishAlbumKeepOut.steer(scene, pos: motor.pos, dir: heading, reach: 0.42 * L, look: 1.2 * L)
            it.speed = speedWish
            // (and a quick swim out of the path of a board on the move: the album rising in the net swept it out of the
            // top front corner)
            if !hide.active, var dd = FishAlbumKeepOut.dodge(scene, pos: motor.pos, reach: 0.42 * L, L: L) {
                // (reefremake: mostly sideways; a tang does not climb vertically out of the way)
                dd.y *= 0.3; dd = simd_normalize(dd + SIMD3(0, 0, 1e-4))
                it.direction = dd; it.speed = 3 * L; it.urgency = 0.8; heading = dd; speedWish = 3 * L
            }
            it.gait = near || act == .sleep ? .hover : .steady
            if hide.active { it = hide.intent(for: motor) } else { albumFear.apply(scene, &it, &motor, 0) }   // albumfish
            // grazing: tilted over toward the rock; asleep: lying a little over
            let tiltT: Float = act == .graze && near ? 0.45 * side : (act == .sleep && near ? 0.4 * side : 0)
            tilt += (tiltT - tilt) * min(1, h * 1.6)
            // banking into the turn (the motor's own bank is slight at this speed)
            let bankT = max(-0.35, min(0.35, -motor.yawRate * 0.22 * min(1, max(0, simd_dot(motor.vel, motor.forward)) / (0.6 * L))))
            bank += (bankT - bank) * min(1, h * 4)
            motor.rollBias = tilt + bank
            pickLeft -= h
            motor.gapeBias = act == .graze && near && pickLeft > 0.35 ? max(0, sin(Float(simTime) * 9)) * 0.8 : 0
            let before = motor.pos
            motor.step(h, intent: it, flow: .zero)
            if hide.active { hide.drive(&motor, h) }
            // hard limits: the rock (out along its normal, never up through it) and the glass
            var p = motor.pos, v = motor.vel
            field.resolve(position: &p, velocity: &v, radius: L * 0.27)
            // fish fix 2: the whole body and its fins out of every album (the centre alone was kept 0.27 L off)
            // (reefremake: along the bent spine to the tail tip, motion 3's resolveBody)
            let pushedT = FishAlbumKeepOut.resolveBody(scene, pos: &p, vel: &v, forward: motor.forward, L: L, bend: motor.bend + motor.cstart,
                                                       amp: motor.amp, pivot: species.pivot, reach: 0.42 * L,
                                                       zMax: -L * 0.5 * 0.7, yMin: L * 0.5 * 0.6 + 1.5, xAbs: (scene?.tank.width ?? 144) / 2 - L * 0.5)
            if pushedT > 0.3 && hide.active { release() }
            if let hc = scene?.plantBed?.reef?.hostCrown {
                // (never into the host's crown: eased out of it, a few body lengths a second at most)
                let d = p - hc.centre, l = simd_length(d), need = hc.crownRadius + L * 0.5
                if l < need, l > 1e-3 { p += d / l * min(need - l, 3 * L * h); let vn = simd_dot(v, d / l); if vn < 0 { v -= d / l * vn } }
            }
            if let t = scene?.tank {
                let half = L * 0.5
                p.x = min(t.width / 2 - half, max(-t.width / 2 + half, p.x))
                p.z = min(-half * 0.7, max(-t.depth + half * 0.7, p.z))
                p.y = min(t.waterline - half * 0.8, max(half * 0.6 + 1.5, p.y))
            }
            // (and never more than a fast fish's step in one tick: nothing may jump)
            let dp = p - before, maxStep = 14 * L * h
            if simd_length(dp) > maxStep { p = before + simd_normalize(dp) * maxStep }
            motor.pos = p; motor.vel = v
            // the look: rowing pectorals and a stiff body; the tail and the full bend only in a burst
            let vf = max(0, simd_dot(motor.vel, motor.forward))
            let bursting = hide.active || motor.drive > 1.6 || it.urgency > 0.5
            stiff += ((bursting ? 1 : 0.32) - stiff) * min(1, h * (bursting ? 10 : 2))
            // (reefremake r2: a slower, larger stroke that reads at 150 px; the tail sweeps with every change of speed or
            // direction, a small sway even at a steady cruise)
            let rowHz = (1.4 + 0.9 * min(1.5, vf / L)) / species.timeScale
            let accel = abs(vf - lastVf) / h; lastVf = vf
            let tailT = 0.03 + 0.07 * min(1, accel / (1.5 * L)) + 0.06 * min(1, abs(motor.yawRate) / 1.2)
            tailAmp += (tailT - tailAmp) * min(1, h * (tailT > tailAmp ? 6 : 1.2))
            tailPhase += 2 * .pi * (1.9 + 1.2 * min(1, tailAmp / 0.1)) / species.timeScale * h
            if tailPhase > 2000 { tailPhase -= 2 * .pi * 300 }
            let bendT = max(-0.9, min(0.9, -motor.yawRate * 0.55))
            turnBend += (bendT - turnBend) * min(1, h * 5)
            rowPhase += 2 * .pi * rowHz * h
            if rowPhase > 2000 { rowPhase -= 2 * .pi * 300 }
            FishAlbumKeepOut.track(species.id, scene, pos: motor.pos, forward: motor.forward, halfLength: 0.4 * L, reach: 0.42 * L, t: simTime)
            simTime += Self.step; stepIndex += 1
        }
        hide.stepMurk(position: motor.pos, scene: scene, dt: Float(simTime - lastMurkT)); lastMurkT = simTime
        shade?.set(hide.murk)
        // (reefremake r2: the rowing bob: each stroke lifts the body a little and nods the head, as drawn)
        let bobK = min(1, max(0, (1 - stiff) / 0.68))
        fishNode.simdPosition = motor.pos + SIMD3(0, bobK * 0.03 * motor.L * sin(rowPhase - 0.7), 0)
        fishNode.simdOrientation = simd_quatf(angle: motor.yaw, axis: SIMD3(0, 1, 0))
            * simd_quatf(angle: motor.pitch + bobK * 0.05 * sin(rowPhase - 1.6), axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: motor.roll, axis: SIMD3(1, 0, 0))
        var u = motor.uniforms
        // (reefremake: still labriform, but never a rigid plank. r2: the tail sweeps on its own clock with every change of
        // speed or direction, and the body curves through a turn from the eased turn rate)
        if u.wave.y * max(stiff, 0.45) < tailAmp {
            u.wave.x = tailPhase; u.wave.y = tailAmp
        } else {
            u.wave.y *= max(stiff, 0.45)
        }
        u.bend.x = u.bend.x * (0.7 + 0.3 * stiff) + turnBend
        // both pectorals row together (a lift stroke), the outer one harder in a turn; folded back in a burst
        let L = motor.L
        let vf = max(0, simd_dot(motor.vel, motor.forward))
        let rowAmp = (0.5 + 0.3 * min(1, vf / (species.cruiseBL * L))) * min(1, (1 - stiff) / 0.68)   // (r2: 0.22 was a few pixels)
        let turn = max(-0.25, min(0.25, motor.yawRate * 0.15))
        let row = sin(rowPhase)
        let rowR = 0.75 + rowAmp * row + max(0, -turn), rowL = 0.75 + rowAmp * row + max(0, turn)
        let k = min(1, max(0, (1 - stiff) / 0.68))
        u.fins.x = u.fins.x * (1 - k) + rowR * k
        u.fins.y = u.fins.y * (1 - k) + rowL * k
        u.apply(to: geometry, masks: masks)
        society?.schools[species.id] = [FishBody(position: motor.pos, velocity: motor.vel, forward: motor.forward, radius: motor.L * 0.6, threat: 0)]
        scene?.pushPlants(at: motor.pos, radius: motor.L * 0.6, velocity: motor.vel)
    }

    /// A knock reached it: a C-start away, then a dash to the nearest cover that the couch cannot see. (Asleep at night
    /// it stays wedged where it is: that is its cover.)
    private func knocked(_ d: AquariumDisturbance) {
        guard let sc = scene, act != .sleep else { return }
        if !hide.active || !hide.arrived(motor.pos, within: motor.L) {
            hide.start(scene: sc, from: motor.pos, band: 4...40, reach: 85, bodyLength: motor.L, tall: true, at: simTime)
            motor.startle(awayYaw: hide.awayYaw(from: motor.pos), strength: 1)
        }
        act = .cruise; rock = nil; tilt = 0
    }

    /// The shared clock says it may come out: back to long legs from where it is.
    private func release() {
        hide.end()
        act = .cruise; actLeft = 0; goal = motor.pos
        heading = motor.forward; speedWish = max(0, simd_dot(motor.vel, motor.forward))
        nextGraze = max(nextGraze, rng.range(10, 25))
    }

    /// A clear goal at the other end of the tank, at a new height and depth.
    private func newLeg() {
        let wl = scene?.tank.waterline ?? 73
        let L = species.lengthCM
        let x0: Float = motor.pos.x > 0 ? -halfW : halfW
        for _ in 0..<12 {
            goal = SIMD3(x0 * rng.range(0.55, 1), rng.range(species.depthBand.lowerBound, min(species.depthBand.upperBound, wl - 10)), rng.range(-34, -10))
            if (scene?.hardscape?.distance(to: goal) ?? 99) > L * 1.3 && !inCrown(goal, margin: L)
                && FishAlbumKeepOut.distance(scene, goal) > 1.6 * L && !behindAlbum(goal) { break }
        }
        actLeft = rng.range(8, 14)
    }

    private func think(_ dt: Float) {
        actLeft -= dt
        nextGraze -= dt
        // (reefremake) out of sight behind the album for more than a few seconds (it was penned for whole songs between
        // the board, the rock and the host's crown): out to one side, in front of the rock, at its own height
        // (r2: also parked at the album's edge, half behind it: out after 2.5 s there)
        let atEdge = FishAlbumKeepOut.distance(scene, motor.pos) < 1.6 * motor.L
        hiddenFor = behindAlbum(motor.pos) ? hiddenFor + dt : (atEdge ? hiddenFor + dt * 1.6 : 0)
        if hiddenFor > 4 {
            let wl = scene?.tank.waterline ?? 73
            goal = SIMD3((motor.pos.x >= 0 ? 1 : -1) * halfW * 0.8, min(max(motor.pos.y, species.depthBand.lowerBound), wl - 10), -12)
            act = .cruise; rock = nil; actLeft = rng.range(6, 10); nextGraze = max(nextGraze, 15); hiddenFor = 0
            return
        }
        field.refreshStems()
        let night = (scene?.fishActivity ?? 1) < 0.5
        if night {
            if act != .sleep {
                act = .sleep; side = rng.unit() < 0.5 ? 1 : -1
                rock = rockPoint(low: true); if let r = rock { rockN = rockNormal(r + rockNormal(r) * 0.5) }
            }
            return
        }
        if act == .sleep { act = .cruise; actLeft = 0; rock = nil }
        switch act {
        case .cruise:
            if nextGraze <= 0, let r = rockPoint(low: false) {
                act = .graze; rock = r; rockN = rockNormal(r + rockNormal(r) * 0.5)
                actLeft = rng.range(7, 12); side = rng.unit() < 0.5 ? 1 : -1; pickLeft = rng.range(1.2, 2)
                return
            }
            if actLeft <= 0 || simd_length(goal - motor.pos) < motor.L * 1.5 { newLeg() }
        case .graze:
            if actLeft <= 0 {
                act = .cruise; rock = nil; nextGraze = rng.range(25, 60); newLeg()
                return
            }
            // the next spot a few centimetres along the rock, found on the surface again (it follows the rock)
            if let r = rock, pickLeft <= -0.6, simd_length(r + rockN * motor.L * 0.62 - motor.pos) < motor.L * 0.8,
               let hs = scene?.hardscape {
                let along = simd_normalize(simd_cross(rockN, SIMD3(0, 1, 0)) + SIMD3(0.001, 0, 0)) * side
                var q = r + along * rng.range(3, 6) + SIMD3(0, rng.range(-2, 2), 0) + rockN * 2
                for _ in 0..<3 { let n = rockNormal(q); q -= n * hs.distance(to: q) }
                let n = rockNormal(q + rockNormal(q) * 0.5)
                if n.y > -0.3, hs.distance(to: q + n * motor.L * 0.9) > motor.L * 0.5, clearOfCoral(q + n * motor.L * 0.5),
                   FishAlbumKeepOut.distance(scene, q) > 2.2 * motor.L {   // (r2: the next spot never toward the album's edge)
                    rock = q; rockN = n
                } else { side = -side }
                pickLeft = rng.range(1.2, 2.2)
            } else if pickLeft <= -2.5 {
                pickLeft = rng.range(1.2, 2.2)   // (could not reach that spot in time: peck from where it is)
            }
        case .sleep:
            break
        }
    }

    public var positions: [SIMD3<Float>] { [motor.pos] }
    public var centroid: SIMD3<Float> { motor.pos }
}
