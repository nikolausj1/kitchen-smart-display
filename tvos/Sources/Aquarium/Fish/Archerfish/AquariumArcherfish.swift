import Foundation
import SceneKit
import simd

// Owner, round 4: "archerfish that spit at the air strip". Two or three banded archerfish cruise just under the surface,
// backs to the meniscus and tilted a little up, eyes on the air above. Now and then (every 70 to 160 s) a tiny insect
// lands on the underside of the top frame above the water; one fish lines up under it, stops, tilts up, and spits a jet
// of water in an arc through the air; the insect falls, makes a small splash (`AquariumSplash`), and all of them race
// for it; the first takes it at the surface. Rare enough to be a treat. Built like every round 4 species (FishTemplate
// method C with a TV level, built moving eyes, FishLook), with this small brain of its own.

extension FishSpecies {
    public static var archerfish: FishSpecies {
        var s = FishSpecies.communityBase(id: "archerfish", lengthCM: 12)
        s.lengthSpread = 0.06
        s.tailAmp = 0.085; s.wavelength = 1.0; s.beatF0 = 2.2; s.beatF1 = 5
        s.thrustBL = 8; s.glideTau = 0.6
        s.turnHover = 1.0; s.turnBeat = 6
        s.pitchMax = 0.6
        s.cruiseBL = 0.6
        s.eyeLook = FishEyeLook(inner: SIMD3(0.95, 0.9, 0.7), outer: SIMD3(0.55, 0.5, 0.35), pupil: 0.15)
        s.meshFinOpacity = 0.85
        // fishlook: the pectorals and pelvics are inside the TV level's body group (they drew as opaque white paddles)
        s.meshPecSplit = SIMD3(0.02, 0.27, 0.082)   // (0.074 cut a notch of flank on the full level)
        return s
    }
}

public final class AquariumArcherfish: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let masks: [FishUniformMask]
        var goal = SIMD3<Float>.zero
        var goalWait: Float = 0
        // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to the surface
        var taps = FishTapWatch()
        var hide: FishHide
        var shade: FishShade?
        var lastMurkT: Double = 0
    }
    private var fish: [Fish] = []
    private let count: Int
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    // the shot
    private enum Phase { case idle, target, aim, spit, fall, race }
    private var phase = Phase.idle {
        didSet { if oldValue != phase, ProcessInfo.processInfo.environment["AQ_ARCHER_DEBUG"] != nil { print(String(format: "archer: %@ at %.2f s", "\(phase)", simTime)) } }
    }
    private var phaseT: Float = 0
    private var nextShot: Float = 40
    private var shooter = 0
    private var target = SIMD3<Float>.zero
    private var bug = SIMD3<Float>.zero
    private var bugV = SIMD3<Float>.zero
    private let bugNode: SCNNode
    private let jetNode: SCNNode
    private var jetFrom = SIMD3<Float>.zero
    private let field: FishObstacleField
    private let label: String
    /// Look development: force the first shot at this time (s).
    public var forcedShot: Float? { didSet { reset() } }
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, scale: Float, count: Int = 3, label: String = "fish.archerfish") {
        let sp = FishSpecies.archerfish.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp; self.count = count
        self.label = label
        field = FishObstacleField(scene: scene)
        baseRandom = scene.random.fork(label); rng = baseRandom
        // the insect: a tiny dark body with two pale wings
        let bug = SCNNode()
        let body = SCNCapsule(capRadius: 0.18, height: 0.7)
        body.firstMaterial?.diffuse.contents = AQColor.aq(0.08, 0.07, 0.05)
        let bn = SCNNode(geometry: body); bn.eulerAngles.z = .pi / 2
        bug.addChildNode(bn)
        for s: Float in [1, -1] {
            let w = SCNPlane(width: 0.6, height: 0.25)
            w.firstMaterial?.diffuse.contents = AQColor.aq(0.85, 0.88, 0.9)
            w.firstMaterial?.transparency = 0.55
            w.firstMaterial?.isDoubleSided = true
            let wn = SCNNode(geometry: w); wn.position = SCNVector3(0, 0.05, CGFloat(s) * 0.3); wn.eulerAngles.x = .pi / 2
            bug.addChildNode(wn)
        }
        bug.isHidden = true
        bug.simdScale = SIMD3(repeating: 1.7)   // a fly about a centimetre long
        bugNode = bug
        // the jet: a chain of small bright droplets along the arc
        let jet = SCNNode()
        let drop = SCNSphere(radius: 0.15)
        let dm = SCNMaterial(); dm.lightingModel = .physicallyBased
        dm.diffuse.contents = AQColor.aq(0.85, 0.92, 1.0); dm.transparency = 0.7
        dm.roughness.contents = NSNumber(value: 0.05); dm.emission.contents = AQColor.aq(0.2, 0.22, 0.25)
        drop.materials = [dm]
        for _ in 0..<44 { jet.addChildNode(SCNNode(geometry: drop)) }
        jet.isHidden = true
        jetNode = jet
        node.addChildNode(bug); node.addChildNode(jet)
        node.name = label
        reset()
    }

    private var waterline: Float { scene?.tank.waterline ?? 77 }

    private func reset() {
        for f in fish { f.node.removeFromParentNode() }
        fish.removeAll()
        rng = baseRandom; simTime = 0; stepIndex = 0
        phase = .idle; phaseT = 0; nextShot = forcedShot ?? rng.range(70, 160)
        bugNode.isHidden = true; jetNode.isHidden = true
        for i in 0..<count {
            let L = species.lengthCM * max(0.85, 1 + species.lengthSpread * rng.gauss())
            let (n, g) = template.instance(lengthCM: L)
            node.addChildNode(n)
            let p = SIMD3<Float>(rng.range(-40, 40), waterline - 0.45 * L, rng.range(-30, -10))
            fish.append(Fish(motor: FishMotor(species: species, length: L, position: p, yaw: rng.range(-3, 3), rng: rng.fork("archer\(i)")),
                             node: n, geometry: g, masks: template.uniformMasks, hide: FishHide(label: label, salt: i + 1), shade: FishShade(node: n)))
        }
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        let h = Float(Self.step)
        for i in fish.indices { fish[i].taps.ingest(context.disturbances) }
        while simTime + Self.step <= context.time + 1e-7 {
            for i in fish.indices {
                if let d = fish[i].taps.next(at: simTime, position: fish[i].motor.pos) { knocked(i, d) }
                if fish[i].hide.active && !fish[i].hide.holding(scene: scene, at: simTime) { release(i) }
            }
            stepShot(h)
            if stepIndex % 4 == 0 { think(h * 4) }
            if stepIndex % 4 == 0 { for i in fish.indices { fish[i].hide.stepMurk(position: fish[i].motor.pos, scene: scene, dt: h * 4) } }
            for i in fish.indices {
                var itA = fish[i].hide.active ? fish[i].hide.intent(for: fish[i].motor) : intent(i)
                // fish fix 2: the album is a solid under the surface too (it had no test for it outside a hide)
                if !fish[i].hide.active { itA.direction = FishAlbumKeepOut.steer(scene, pos: fish[i].motor.pos, dir: itA.direction, reach: 0.3 * fish[i].motor.L, look: 1.2 * fish[i].motor.L) }
                if !fish[i].hide.active { albumFear.apply(scene, &itA, &fish[i].motor, i) }   // albumfish (FishAlbumFear)
                fish[i].motor.step(h, intent: itA, flow: .zero)
                if fish[i].hide.active { var hd = fish[i].hide; hd.drive(&fish[i].motor, h); fish[i].hide = hd }
                if fish[i].hide.active {
                    // rock and stems off its body on the dash
                    var p = fish[i].motor.pos, v = fish[i].motor.vel
                    field.resolve(position: &p, velocity: &v, radius: fish[i].motor.L * 0.25)
                    fish[i].motor.pos = p; fish[i].motor.vel = v
                }
                let La = fish[i].motor.L
                var ap = fish[i].motor.pos, av = fish[i].motor.vel
                FishAlbumKeepOut.resolve(scene, pos: &ap, vel: &av, forward: fish[i].motor.forward, halfLength: 0.4 * La, reach: 0.3 * La)
                fish[i].motor.pos = ap; fish[i].motor.vel = av
                FishAlbumKeepOut.track("archerfish\(i)", scene, pos: fish[i].motor.pos, forward: fish[i].motor.forward, halfLength: 0.4 * La, reach: 0.3 * La, t: simTime)
                // never above the meniscus
                let top = waterline - 0.35 * fish[i].motor.L
                if fish[i].motor.pos.y > top { fish[i].motor.pos.y = top; fish[i].motor.vel.y = min(0, fish[i].motor.vel.y) }
            }
            // (silverdollar round 3) no two archers inside each other: they had no spacing at all, and three or four piled
            // onto the same spot under the surface (the race for a fallen bug, or a shared goal) with bodies stacked
            for a in fish.indices {
                for b in fish.indices where b > a {
                    let d = fish[a].motor.pos - fish[b].motor.pos
                    let l = simd_length(d)
                    // in line (nose to tail) a whole mean length, side by side a little over half (the body's height and
                    // fins): a flat 0.85 L still let two lined-up archers overlap by 2 cm on screen
                    var n = l > 1e-3 ? d / l : SIMD3<Float>(1, 0, 0)
                    let along = max(abs(simd_dot(n, fish[a].motor.forward)), abs(simd_dot(n, fish[b].motor.forward)))
                    let need = (0.55 + 0.5 * along) * (fish[a].motor.L + fish[b].motor.L) * 0.5
                    guard l < need else { continue }
                    n.y *= 0.3                     // (mostly sideways and in depth: they hold the surface band)
                    n = simd_normalize(n + SIMD3(0, 0, 1e-4))
                    let push = (need - l) * 0.5
                    fish[a].motor.pos += n * push; fish[b].motor.pos -= n * push
                }
            }
            if AQMotionLog.on && stepIndex % AquariumFishSchool.motionLogEvery(species.id) == 0 {   // (silverdollar round 3: spacing evidence)
                for (k, f) in fish.enumerated() {
                    let m = f.motor
                    AQMotionLog.write(simTime, "archerfish\(k)", String(format: "big L %.1f speed %.1f yaw %.2f yawrate %.2f bendpk %.2f amp %.3f roll %.2f", m.L, simd_length(m.vel), m.yaw, m.yawRate, m.bendPeak, m.amp, m.roll), m.pos)
                    fish[k].motor.bendPeak = 0
                }
            }
            simTime += Self.step; stepIndex += 1
        }
        var bodies: [FishBody] = []
        for f in fish {
            let m = f.motor
            f.node.simdPosition = m.pos
            f.shade?.set(f.hide.murk)
            f.node.simdOrientation = simd_quatf(angle: m.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: m.roll, axis: SIMD3(1, 0, 0))
            m.uniforms.apply(to: f.geometry, masks: f.masks)
            bodies.append(FishBody(position: m.pos, velocity: m.vel, forward: m.forward, radius: m.L * 0.5, threat: 0, halfHeight: 0.24 * m.L, halfWidth: 0.1 * m.L))
        }
        society?.schools[species.id] = bodies
        // the bug and the jet
        bugNode.isHidden = !(phase == .target || phase == .aim || phase == .spit || phase == .fall)
        bugNode.simdPosition = bug
        jetNode.isHidden = phase != .spit
        if phase == .spit {
            let k = min(1, phaseT / 0.22)     // the jet reaches the bug in about 0.2 s, then hangs a moment and breaks up
            for (j, c) in jetNode.childNodes.enumerated() {
                let u = Float(j) / Float(jetNode.childNodes.count - 1) * k
                var q = jetFrom + (target - jetFrom) * u
                q.y += sin(u * .pi) * 1.2            // a slight arc
                c.simdPosition = q
                // the tail of the jet falls back as droplets once it has hit
                if phaseT > 0.22 { q.y -= 490 * (phaseT - 0.22) * (phaseT - 0.22) * (1 - u) }
                c.simdScale = SIMD3(repeating: 0.6 + 0.7 * (1 - u))
            }
        }
    }

    /// A knock reached fish i: the shot is off (the bug and the jet go), and it bolts for cover the couch cannot see.
    private func knocked(_ i: Int, _ d: AquariumDisturbance) {
        guard let sc = scene else { return }
        if phase != .idle { phase = .idle; phaseT = 0; nextShot = rng.range(60, 120) }
        if !fish[i].hide.active || !fish[i].hide.arrived(fish[i].motor.pos, within: fish[i].motor.L) {
            fish[i].hide.start(scene: sc, from: fish[i].motor.pos, band: 8...61, reach: 100, bodyLength: fish[i].motor.L, at: simTime)
            fish[i].motor.startle(awayYaw: fish[i].hide.awayYaw(from: fish[i].motor.pos), strength: 1)
        }
    }

    /// The shared clock says it may come out: back up under the surface, a fresh goal.
    private func release(_ i: Int) {
        fish[i].hide.end()
        fish[i].goalWait = 0
    }

    private func stepShot(_ h: Float) {
        phaseT += h
        switch phase {
        case .idle:
            nextShot -= h
            // (no shot while any fish is in cover after a knock)
            if nextShot <= 0 && !fish.contains(where: { $0.hide.active }) {
                // a bug lands on the underside of the frame above the water
                target = SIMD3(rng.range(-50, 50), waterline + rng.range(3.5, 5.5), rng.range(-30, -8))
                bug = target; bugV = .zero
                shooter = fish.indices.min(by: { simd_length(fish[$0].motor.pos - target) < simd_length(fish[$1].motor.pos - target) }) ?? 0
                phase = .target; phaseT = 0
            }
        case .target:
            // the shooter lines up under it, a little to one side so it can tilt up at it
            let m = fish[shooter].motor
            let under = SIMD3(target.x - 6, waterline - 0.45 * m.L, target.z)
            if simd_length(SIMD2(m.pos.x - under.x, m.pos.z - under.z)) < 2.5 || phaseT > 20 { phase = .aim; phaseT = 0 }
        case .aim:
            if phaseT > 1.2 {
                let m = fish[shooter].motor
                jetFrom = m.pos + m.forward * m.L * 0.5
                jetFrom.y = min(jetFrom.y, waterline - 0.2)
                phase = .spit; phaseT = 0
                scene?.splashes.append(AquariumSplash(x: jetFrom.x, z: jetFrom.z, strength: 0.15, entering: false))
            }
        case .spit:
            if phaseT > 0.5 { phase = .fall; phaseT = 0; bugV = SIMD3(rng.range(-6, 6), 8, 0) }
        case .fall:
            bugV.y -= 981 * h
            bug += bugV * h
            if bug.y <= waterline {
                bug.y = waterline
                scene?.splashes.append(AquariumSplash(x: bug.x, z: bug.z, strength: 0.2, entering: true))
                scene?.disturb(AquariumDisturbance(position: bug, strength: 0.15, time: simTime))
                phase = .race; phaseT = 0
            }
        case .race:
            if phaseT > 2.5 || fish.contains(where: { simd_length($0.motor.pos - bug) < 0.6 * $0.motor.L }) {
                phase = .idle; phaseT = 0; nextShot = rng.range(70, 160)
            }
        }
    }

    private func think(_ dt: Float) {
        for i in fish.indices {
            fish[i].goalWait -= dt
            let m = fish[i].motor
            // motion 3 (the hairpin "folded into a sharp kink ... then swings end-on like a rigid shape on a pin"): a patrol
            // goal is replaced before the fish slows to a stop on it, and the next one lies ahead of it or to one side (the
            // first of six tries within 100 degrees of its heading), so the patrol runs in long arcs, not out-and-back legs
            let reached = simd_length(SIMD2(fish[i].goal.x - m.pos.x, fish[i].goal.z - m.pos.z)) < 1.6 * m.L
            if fish[i].goalWait <= 0 || reached {
                fish[i].goalWait = rng.range(5, 12)
                let halfW = (scene?.tank.width ?? 144) / 2 - 15
                var best = SIMD3<Float>(rng.range(-halfW, halfW), waterline - 0.45 * m.L, rng.range(-38, -8))
                let f2 = simd_normalize(SIMD2(m.forward.x, m.forward.z) + SIMD2(1e-4, 0))
                for _ in 0..<6 {
                    let g = SIMD3<Float>(rng.range(-halfW, halfW), waterline - 0.45 * m.L, rng.range(-38, -8))
                    let to = SIMD2(g.x - m.pos.x, g.z - m.pos.z)
                    if simd_length(to) > 2.5 * m.L && simd_dot(simd_normalize(to), f2) > -0.17 { best = g; break }
                }
                fish[i].goal = best
            }
        }
    }

    private func intent(_ i: Int) -> FishIntent {
        let m = fish[i].motor
        var it = FishIntent()
        var goal = fish[i].goal
        var speed = species.cruiseBL * m.L
        it.gait = .burstCoast
        if phase == .race { goal = bug; speed = 4 * m.L; it.urgency = 0.6 }
        if i == shooter {
            switch phase {
            case .target:
                goal = SIMD3(target.x - 6, waterline - 0.45 * m.L, target.z); speed = 1.5 * m.L
            case .aim, .spit:
                // hold still, nose up at the bug
                it.direction = simd_normalize(target - m.pos); it.speed = 0.05 * m.L; it.gait = .hover
                return it
            default: break
            }
        }
        let to = goal - m.pos, d = simd_length(to)
        it.direction = d > 1e-3 ? to / d : m.forward
        // motion 3: the others are steered round before the spacing push has to move them (the push moved bodies sideways
        // with no turn, and a fish squeezed out of its line turned back on itself); sideways and in depth, ahead counts more
        var sep = SIMD3<Float>.zero
        for (j, o) in fish.enumerated() where j != i {
            var off = m.pos - o.motor.pos; off.y *= 0.3
            let dl = simd_length(off), R = 1.7 * m.L
            guard dl < R, dl > 1e-3 else { continue }
            let ahead = max(0, simd_dot(-off / dl, m.forward))
            sep += off / dl * (1 - dl / R) * (1.2 + 1.5 * ahead)
        }
        if phase != .race { it.direction = simd_normalize(it.direction + sep + SIMD3(0, 1e-5, 0)) }
        // tilted a little up at the air, always
        it.direction = simd_normalize(it.direction + SIMD3(0, 0.25, 0))
        // (motion 3: never slowed to a standstill by its own patrol goal; only the shot's line-up eases in)
        it.speed = phase == .race || i == shooter ? min(speed, d * 1.2) : max(0.55 * speed, min(speed, d * 1.2))
        return it
    }

    public var positions: [SIMD3<Float>] { fish.map { $0.motor.pos } }
    public var centroid: SIMD3<Float> { fish.reduce(.zero) { $0 + $1.motor.pos } / Float(max(1, fish.count)) }
    /// Where the action is (the bug while it is out, else the school).
    public var focus: SIMD3<Float> { phase == .idle ? centroid : (phase == .race ? bug : (target + fish[shooter].motor.pos) / 2) }
}
