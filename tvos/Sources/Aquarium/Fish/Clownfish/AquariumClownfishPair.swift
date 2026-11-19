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

public final class AquariumClownfishPair: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    /// Where the host anemone is (true cm: crown centre, radius). Integration: `{ $0.hostAnemone }`.
    public static var hostProvider: ((AquariumScene) -> (position: SIMD3<Float>, radius: Float)?)?

    private struct Fish {
        var motor: FishMotor
        let node: SCNNode
        let geometry: SCNGeometry
        let masks: [FishUniformMask]
        var target = SIMD3<Float>.zero
        var retarget: Float = 0
        var excursion: Float = 0
        var excursionWait: Float = 8
        let female: Bool
        /// Tap the glass (AquariumHide.swift): it has bolted into the anemone and stays by the shared fright clock.
        var tapHide = false
        let frightID: Int
    }
    private var fish: [Fish] = []
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    public let species: FishSpecies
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

    /// The host: crown centre and radius (true cm).
    public var host: (position: SIMD3<Float>, radius: Float) {
        if let s = scene, let h = Self.hostProvider?(s) { return h }
        if let c = scene?.plantBed?.reef?.anemoneCrowns.first { return (c, 7) }
        return (SIMD3(30, 12, -30), 7)
    }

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
            f.excursionWait = rng.range(5, 18)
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
                fish[i].motor.step(h, intent: intent(i), flow: .zero)
                keepInside(&fish[i].motor)
            }
            simTime += Self.step; stepIndex += 1
        }
        var bodies: [FishBody] = []
        for f in fish {
            let m = f.motor
            f.node.simdPosition = m.pos
            f.node.simdOrientation = simd_quatf(angle: m.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: m.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: m.roll, axis: SIMD3(1, 0, 0))
            m.uniforms.apply(to: f.geometry, masks: f.masks)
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
        let hst = host
        let up = SIMD3<Float>(0, 1, 0)
        // the net or a falling album near: dive in
        if let n = scene?.net, simd_length(n.hoopCenter - hst.position) < 60 { hide = max(hide, 6) }
        if scene?.sleeveObstacles.contains(where: { $0.falling }) == true { hide = max(hide, 8) }
        hide = max(0, hide - dt)
        // the nearest other fish (what the female guards against)
        let others = (society?.tetras ?? []) + (society?.big ?? []) + (society?.community ?? []).filter { b in
            !fish.contains { simd_length($0.motor.pos - b.position) < 0.01 } }
        let intruder = others.min(by: { simd_length($0.position - hst.position) < simd_length($1.position - hst.position) })
        for i in fish.indices {
            fish[i].retarget -= dt
            fish[i].excursionWait -= dt
            let L = fish[i].motor.L
            if hide > 0 || fish[i].tapHide {
                // down among the tentacles
                fish[i].target = hst.position + SIMD3(rng.range(-0.25, 0.25), 0.08, rng.range(-0.25, 0.25)) * hst.radius
                fish[i].excursion = 0
                continue
            }
            if fish[i].excursion > 0 {
                fish[i].excursion -= dt
                if fish[i].excursion <= 0 { fish[i].retarget = 0 }
                continue
            }
            if fish[i].excursionWait <= 0 {
                // a dart out a body length or two, then straight back
                fish[i].excursionWait = rng.range(8, 25)
                fish[i].excursion = rng.range(1.2, 2.2)
                let a = rng.range(-Float.pi, Float.pi)
                fish[i].target = hst.position + SIMD3(cos(a), rng.range(0.2, 0.8), sin(a)) * (hst.radius + rng.range(1, 2) * L)
                fish[i].target.z = min(-3, fish[i].target.z)
                continue
            }
            if fish[i].retarget <= 0 {
                fish[i].retarget = rng.range(0.8, 2.5)
                var off = SIMD3<Float>(rng.range(-0.6, 0.6), rng.range(0.15, 0.55), rng.range(-0.6, 0.6)) * hst.radius
                if fish[i].female, let b = intruder, simd_length(b.position - hst.position) < 40 {
                    // she sits on the outer side, toward the nearest fish
                    var d = b.position - hst.position; d.y = 0
                    if simd_length(d) > 1e-3 { off = simd_normalize(d) * hst.radius * 0.75 + up * hst.radius * 0.35 }
                }
                fish[i].target = hst.position + off
            }
        }
    }

    private func intent(_ i: Int) -> FishIntent {
        let m = fish[i].motor
        var it = FishIntent()
        let to = fish[i].target - m.pos
        let d = simd_length(to)
        it.direction = d > 1e-3 ? to / d : m.forward
        let L = m.L
        if fish[i].excursion > 0 || hide > 0 || fish[i].tapHide {
            // (a knock: a real bolt, two to three body lengths a second, then it settles down in the tentacles)
            it.speed = fish[i].tapHide ? min(4 * L, d * 4) : min(species.cruiseBL * 3 * L, d * 2.5)
            it.gait = fish[i].tapHide && d < 0.5 * L ? .hover : .burstCoast
            it.urgency = fish[i].tapHide ? 1 : (hide > 0 ? 0.8 : 0.3)
        } else {
            // the waddle: slow, pectoral-driven, the nose often into the anemone
            it.speed = min(species.cruiseBL * L, d * 1.5)
            it.gait = d < 0.8 * L ? .hover : .burstCoast
            if d < 0.8 * L { it.direction = simd_normalize(host.position - m.pos + SIMD3(0, 0.001, 0)) }
        }
        return it
    }

    public var positions: [SIMD3<Float>] { fish.map { $0.motor.pos } }
    public var centroid: SIMD3<Float> { fish.reduce(.zero) { $0 + $1.motor.pos } / Float(max(1, fish.count)) }
}
