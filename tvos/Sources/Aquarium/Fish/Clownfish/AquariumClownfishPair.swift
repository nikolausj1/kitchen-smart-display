import Foundation
import SceneKit
import simd

// Owner, round 4 ("a really big one that host clown fish"): a pair of ocellaris clownfish living in one host anemone.
// Built like every round 4 species (FishTemplate method C, the generated mesh, TV level, built moving eyes, FishLook),
// with its own small brain:
//  - home is the host's crown: `AquariumClownfishPair.hostProvider` (integration wires it to `scene.hostAnemone`, which
//    the reef worker sets), else the first anemone of `AquariumReef`;
//  - nestling: each fish wiggles about just above and down among the tentacles, slow, nose often into the anemone,
//    turning on the spot with the pectorals (the clownfish waddle);
//  - excursions: now and then one darts out a body length or two and comes straight back;
//  - the larger female guards: she sits on the outer side, toward whatever fish is nearest, and faces it;
//  - a disturbance in reach, the net or a falling album: both dive into the tentacles and stay low for a while.
// Deterministic: fixed 1/120 s steps from forks of the scene's random stream.
//
// Overnight (reeffish; Justin: "The clownfish swimming mechanics are awful"): the old brain chased a new random point
// every 0.8 to 2.5 s with tail bursts, so they jerked about like tetras. Now:
//  - the host is one lookup (`hostAnemone`: centre, radius and the tentacle bed's height; the reef worker's giant
//    anemone replaces it through `hostProvider` / `hostTentacleProvider`);
//  - three states a fish moves between: nestled down among the tentacles (rocking, rubbing, 2 to 6 s), hovering just
//    over the crown (waddling on the spot, turning, 2 to 5 s), and a short dart out a body length or two that comes
//    straight back. It never goes further than about 2.5 body lengths from the crown;
//  - the waddle: the pectorals row alternately (left, right, a stroke each about three times a second), the body wags
//    with them (a slow tail wave and a small yaw and roll rock in time with the strokes), the heading eases toward where
//    it goes; the tail beats properly only in a dart or a bolt;
//  - colour: a skin response (`meshSkinGlow`) so they stay orange under the actinic blue.

public final class AquariumClownfishPair: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    /// Where the host anemone is (true cm: crown centre, radius). Integration: `{ $0.hostAnemone }`.
    public static var hostProvider: ((AquariumScene) -> (position: SIMD3<Float>, radius: Float)?)?
    /// The height of the tentacle bed above the crown centre (cm), when the host knows it (the reef worker's giant
    /// anemone); else a share of the radius.
    public static var hostTentacleProvider: ((AquariumScene) -> Float?)?

    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let masks: [FishUniformMask]
        var target = SIMD3<Float>.zero
        var retarget: Float = 0
        var excursion: Float = 0
        var excursionWait: Float = 8
        /// Overnight: nestled in the tentacles (true) or hovering over them (false), and for how much longer.
        var nestled = false
        var stateLeft: Float = 3
        var heading = SIMD3<Float>(1, 0, 0)
        var speedWish: Float = 0
        var waddle: Float = 0
        var wag: Float = 0
        let female: Bool
        /// Tap the glass (AquariumHide.swift): it has bolted into the anemone and stays by the shared fright clock.
        var tapHide = false
        let frightID: Int
    }
    private var fish: [Fish] = []
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private var hide: Float = 0
    private let label: String
    private var seen: Set<String> = []
    private var external: [AquariumDisturbance] = []
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, species: FishSpecies, label: String = "fish.clownfish") {
        guard let tp = FishTemplate.make(species, method: .mesh, scene: scene) else { return nil }
        self.scene = scene; self.species = species; template = tp; self.label = label
        baseRandom = scene.random.fork(label); rng = baseRandom
        node.name = label
        reset()
    }

    /// The host anemone, the ONE lookup everything here uses: crown centre and radius (true cm), and the height of its
    /// tentacle bed above the centre.
    public struct HostAnemone { public var position: SIMD3<Float>; public var radius: Float; public var tentacles: Float }
    public var hostAnemone: HostAnemone {
        // the reef's giant host anemone in detail (the disc, the open crown's radius, the tentacles' length): the fish
        // live in and just over its crown
        if let hc = scene?.plantBed?.reef?.hostCrown {
            return HostAnemone(position: hc.disc, radius: hc.crownRadius * 0.85, tentacles: hc.tentacleLength * 0.75)
        }
        let pr: (position: SIMD3<Float>, radius: Float)
        if let s = scene, let h = Self.hostProvider?(s) { pr = h }
        else if let c = scene?.plantBed?.reef?.anemoneCrowns.first { pr = (c, 7) }
        else { pr = (SIMD3(30, 12, -30), 7) }
        let tent = scene.flatMap { Self.hostTentacleProvider?($0) } ?? pr.radius * 0.55
        return HostAnemone(position: pr.position, radius: pr.radius, tentacles: tent)
    }
    /// The host: crown centre and radius (true cm).
    public var host: (position: SIMD3<Float>, radius: Float) { let a = hostAnemone; return (a.position, a.radius) }

    private func reset() {
        for f in fish { f.node.removeFromParentNode() }
        fish.removeAll()
        rng = baseRandom; simTime = 0; stepIndex = 0; hide = 0
        seen.removeAll(); external.removeAll()
        let h = host
        for i in 0..<2 {
            let female = i == 0
            let L = species.lengthCM * (female ? 1.12 : 0.9)
            let (n, g) = template.instance(lengthCM: L)
            node.addChildNode(n)
            let p = h.position + SIMD3(rng.range(-0.5, 0.5), 0.3, rng.range(-0.5, 0.5)) * h.radius
            var f = Fish(motor: FishMotor(species: species, length: L, position: p, yaw: rng.range(-3, 3), rng: rng.fork("clown\(i)")),
                         node: n, geometry: g, masks: template.uniformMasks, female: female,
                         frightID: FishPanic.id(label) &+ i &* 7919)
            f.excursionWait = rng.range(6, 18)
            f.nestled = i == 1; f.stateLeft = rng.range(1, 4)
            f.heading = f.motor.forward
            f.waddle = rng.range(0, 2 * .pi)
            fish.append(f)
        }
        let mask = node.categoryBitMask
        for f in fish { f.node.categoryBitMask = mask }
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        for d in context.disturbances {
            let key = String(format: "%.4f:%.2f:%.2f", d.time, d.position.x, d.position.y)
            if !seen.contains(key) { seen.insert(key); external.append(d) }
        }
        let h = Float(Self.step)
        while simTime + Self.step <= context.time + 1e-7 {
            external.sort { $0.time < $1.time }
            while let d = external.first, d.time <= simTime + Self.step {
                external.removeFirst()
                if d.glassTap != nil {
                    // round 5: a knock sends both into the anemone at once; each comes out by the shared fright clock
                    for i in fish.indices where !fish[i].tapHide {
                        fish[i].tapHide = true
                        let to = host.position - fish[i].motor.pos
                        fish[i].motor.startle(awayYaw: atan2(-to.z, to.x), strength: 1)
                    }
                    continue
                }
                let d = d.felt(at: host.position)
                if simd_length(d.position - host.position) < 60 + 50 * d.strength { hide = max(hide, 10 + 8 * d.strength) }
            }
            for i in fish.indices where fish[i].tapHide && !(scene?.isFrightened(id: fish[i].frightID, boldness: AquariumScene.boldness(id: fish[i].frightID), at: simTime) ?? false) {
                fish[i].tapHide = false
            }
            if stepIndex % 4 == 0 { think(h * 4) }
            for i in fish.indices {
                var it = intent(i, h)
                let before = fish[i].motor.pos
                // fish fix 2: the album is a solid for the pair too (they knew of it only as a reason to hide): round it,
                // and nothing of either fish inside it
                let Lc = fish[i].motor.L
                // albumfish: off into the anemone is their own answer to a scare (`hide`); the rest is FishAlbumFear
                if hide <= 0 && !fish[i].tapHide { albumFear.apply(scene, &it, &fish[i].motor, i) }
                it.direction = FishAlbumKeepOut.steer(scene, pos: fish[i].motor.pos, dir: it.direction, reach: 0.32 * Lc, look: 1.2 * Lc)
                fish[i].motor.step(h, intent: it, flow: .zero)
                keepInside(&fish[i].motor)
                var cp = fish[i].motor.pos, cv = fish[i].motor.vel
                FishAlbumKeepOut.resolve(scene, pos: &cp, vel: &cv, forward: fish[i].motor.forward, halfLength: 0.4 * Lc, reach: 0.32 * Lc)
                fish[i].motor.pos = cp; fish[i].motor.vel = cv
                FishAlbumKeepOut.track("clownfish\(i)", scene, pos: fish[i].motor.pos, forward: fish[i].motor.forward, halfLength: 0.4 * Lc, reach: 0.32 * Lc, t: simTime)
                // (nothing may jump: never more than a bolting fish's step in one tick)
                let dp = fish[i].motor.pos - before, mx = 12 * fish[i].motor.L * h
                if simd_length(dp) > mx { fish[i].motor.pos = before + simd_normalize(dp) * mx }
                // the waddle keeps time with the tail's own beat (the motor's phase, about three strokes a second)
                let vf = max(0, simd_dot(fish[i].motor.vel, fish[i].motor.forward)) / fish[i].motor.L
                fish[i].waddle = fish[i].motor.phase
                let wagT: Float = it.gait == .burstCoast && it.urgency > 0.5 ? 0 : (0.35 + 0.65 * min(1, vf / 0.8))
                fish[i].wag += (wagT - fish[i].wag) * min(1, h * 4)
            }
            simTime += Self.step; stepIndex += 1
        }
        var bodies: [FishBody] = []
        for f in fish {
            let m = f.motor
            f.node.simdPosition = m.pos
            // the waddle: the body rocks in yaw and roll with the alternating strokes
            let w = sin(f.waddle), wy = 0.07 * f.wag * w, wr = 0.06 * f.wag * sin(f.waddle - 0.6)
            f.node.simdOrientation = simd_quatf(angle: m.yaw + wy, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: m.roll + wr, axis: SIMD3(1, 0, 0))
            var u = m.uniforms
            // alternating pectoral strokes (right then left); the tail wags in time with them unless it is bolting
            let k = f.wag
            u.fins.x = u.fins.x * (1 - k) + (0.62 + 0.42 * w) * k
            u.fins.y = u.fins.y * (1 - k) + (0.62 - 0.42 * w) * k
            if k > 0.05 { u.wave.y = max(u.wave.y * (1 - 0.5 * k), species.tailAmp * 0.5 * k) }
            u.apply(to: f.geometry, masks: f.masks)
            bodies.append(FishBody(position: m.pos, velocity: m.vel, forward: m.forward, radius: m.L * 0.5, threat: 0))
            scene?.pushPlants(at: m.pos, radius: m.L * 0.55, velocity: m.vel)
        }
        society?.schools[species.id] = bodies
    }

    /// QA (round 4): never inside the live rock under the host, never through the glass. The hardscape's distance field
    /// pushes the fish out to a body radius above the rock; the tank's walls clamp it.
    private func keepInside(_ m: inout FishMotor) {
        guard let sc = scene else { return }
        let r = m.L * 0.3
        if let hs = sc.hardscape {
            for _ in 0..<3 {
                let d = hs.distance(to: m.pos)
                guard d < r else { break }
                // out along the field's gradient (mostly up off the rock)
                let e: Float = 0.25
                let g = SIMD3(hs.distance(to: m.pos + SIMD3(e, 0, 0)) - hs.distance(to: m.pos - SIMD3(e, 0, 0)),
                              hs.distance(to: m.pos + SIMD3(0, e, 0)) - hs.distance(to: m.pos - SIMD3(0, e, 0)),
                              hs.distance(to: m.pos + SIMD3(0, 0, e)) - hs.distance(to: m.pos - SIMD3(0, 0, e)))
                let n = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3<Float>(0, 1, 0)
                m.pos += n * (r - d)
                let vn = simd_dot(m.vel, n); if vn < 0 { m.vel -= n * vn }
            }
        }
        let t = sc.tank, half = m.L * 0.55
        m.pos.x = min(t.width / 2 - half, max(-t.width / 2 + half, m.pos.x))
        m.pos.z = min(-half, max(-t.depth + half, m.pos.z))
        m.pos.y = min(t.waterline - half, max(half + 2, m.pos.y))
    }

    private func think(_ dt: Float) {
        let ha = hostAnemone
        let hst = (position: ha.position, radius: ha.radius)
        let up = SIMD3<Float>(0, 1, 0)
        // the net or a falling album near: dive in
        if let n = scene?.net, simd_length(n.hoopCenter - hst.position) < 60 { hide = max(hide, 6) }
        if scene?.sleeveObstacles.contains(where: { $0.falling }) == true { hide = max(hide, 8) }
        hide = max(0, hide - dt)
        // the nearest other fish (what the female guards against)
        let others = (society?.tetras ?? []) + (society?.big ?? []) + (society?.community ?? []).filter { b in
            !fish.contains { simd_length($0.motor.pos - b.position) < 0.01 } }
        let intruder = others.min(by: { simd_length($0.position - hst.position) < simd_length($1.position - hst.position) })
        /// A point in the tentacle bed (down among them) or just over it, inside the crown's ring, on the room's side.
        func spot(nestle: Bool, toward: SIMD3<Float>? = nil) -> SIMD3<Float> {
            var a = rng.range(-Float.pi, Float.pi)
            if let t = toward { var d = t - hst.position; d.y = 0; if simd_length(d) > 1e-3 { a = atan2(d.z, d.x) + rng.range(-0.5, 0.5) } }
            let r = hst.radius * (nestle ? rng.range(0.1, 0.55) : rng.range(0.15, 0.75))
            let y = nestle ? ha.tentacles * rng.range(0.3, 0.7) : ha.tentacles + rng.range(0.15, 0.6) * hst.radius
            var p = hst.position + SIMD3(cos(a) * r, y, sin(a) * r)
            p.z = min(p.z, -3)
            return p
        }
        for i in fish.indices {
            fish[i].retarget -= dt
            fish[i].excursionWait -= dt
            fish[i].stateLeft -= dt
            let L = fish[i].motor.L
            if hide > 0 || fish[i].tapHide {
                // down among the tentacles (a new spot only now and then, so it settles there)
                if !fish[i].nestled || fish[i].retarget <= 0 {
                    fish[i].target = spot(nestle: true); fish[i].retarget = rng.range(2, 4)
                }
                fish[i].nestled = true; fish[i].stateLeft = max(fish[i].stateLeft, 2)
                fish[i].excursion = 0
                continue
            }
            if fish[i].excursion > 0 {
                fish[i].excursion -= dt
                if fish[i].excursion <= 0 {
                    // straight back over the crown
                    fish[i].nestled = false; fish[i].stateLeft = rng.range(1.5, 3); fish[i].target = spot(nestle: false)
                }
                continue
            }
            if fish[i].excursionWait <= 0 && !fish[i].nestled {
                // a dart out a body length or two, then straight back
                fish[i].excursionWait = rng.range(9, 26)
                fish[i].excursion = rng.range(1.0, 1.8)
                let a = rng.range(-Float.pi, Float.pi)
                var t = hst.position + SIMD3(cos(a), 0, sin(a)) * (hst.radius * 0.7 + rng.range(0.6, 1.4) * L) + up * (ha.tentacles + rng.range(0.3, 1.0) * L)
                t.z = min(-L * 0.6, max(-(scene?.tank.depth ?? 60) + L, t.z))
                if let hs = scene?.hardscape, hs.distance(to: t) < L * 0.6 { t = hst.position + up * (ha.tentacles + 1.6 * L) }
                fish[i].target = t
                continue
            }
            if fish[i].stateLeft <= 0 {
                // nestle down into the tentacles, or pop back out over them
                fish[i].nestled.toggle()
                fish[i].stateLeft = fish[i].nestled ? rng.range(1.5, 4) : rng.range(3, 7)
                fish[i].target = spot(nestle: fish[i].nestled)
                fish[i].retarget = rng.range(1.5, 3.5)
                continue
            }
            if fish[i].retarget <= 0 {
                fish[i].retarget = fish[i].nestled ? rng.range(1.2, 2.5) : rng.range(1.8, 4)
                var p = spot(nestle: fish[i].nestled)
                if !fish[i].nestled, fish[i].female, let b = intruder, simd_length(b.position - hst.position) < 40 {
                    // she sits on the outer side, toward the nearest fish
                    p = spot(nestle: false, toward: b.position)
                }
                // a small move from where it is: it shuffles about in the anemone, it does not cross it every time
                let cur = fish[i].target
                fish[i].target = cur + (p - cur) * 0.6
            }
        }
    }

    private func intent(_ i: Int, _ h: Float) -> FishIntent {
        let m = fish[i].motor
        var it = FishIntent()
        let to = fish[i].target - m.pos
        let d = simd_length(to)
        let L = m.L
        var want = d > 1e-3 ? to / d : m.forward
        var speed: Float
        if fish[i].tapHide || hide > 0 {
            // (a knock: a real bolt, two to three body lengths a second, then it settles down in the tentacles)
            speed = fish[i].tapHide ? min(3.5 * L, d * 4) : min(2.5 * L, d * 2.5)
            it.gait = d < 0.6 * L ? .hover : .burstCoast
            it.urgency = fish[i].tapHide ? 1 : 0.8
            fish[i].heading = want; fish[i].speedWish = speed
            it.direction = want; it.speed = speed
            return it
        }
        if fish[i].excursion > 0 {
            speed = min(2.2 * L, d * 2.2)
            it.urgency = 0.4
        } else {
            // the waddle: slow, pectoral-driven; close to its spot it turns to face the anemone's middle (nose in)
            speed = min((fish[i].nestled ? 0.35 : 0.6) * L, d * 1.2)
            if d < 0.5 * L {
                var c = hostAnemone.position - m.pos; c.y *= 0.3
                if simd_length(c) > 1e-3 { want = simd_normalize(simd_normalize(c) + want * 0.5 + SIMD3(0, 0.001, 0)) }
            }
        }
        // the heading and speed ease (it never swings round in a frame)
        let k = min(1, h * (fish[i].excursion > 0 ? 6 : 3))
        fish[i].heading = simd_normalize(fish[i].heading + (want - fish[i].heading) * k + SIMD3(0, 1e-5, 0))
        fish[i].speedWish += (speed - fish[i].speedWish) * min(1, h * 3)
        it.direction = fish[i].heading
        it.speed = fish[i].speedWish
        // a short dart: tail beats; otherwise it rows (a steady, low drive) or holds on the spot
        it.gait = fish[i].excursion > 0 ? .burstCoast : (d < 0.35 * L ? .hover : .steady)
        return it
    }

    public var positions: [SIMD3<Float>] { fish.map { $0.motor.pos } }
    public var centroid: SIMD3<Float> { fish.reduce(.zero) { $0 + $1.motor.pos } / Float(max(1, fish.count)) }
}
