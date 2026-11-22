import Foundation
import SceneKit
import simd

// Reefremake (2026-11-21): the royal grammas' own brain. Replaces the two-fish AquariumFishSchool that swam them as a
// loose school in open water. A royal gramma (Gramma loreto) is a cave and ledge fish: each one keeps a small home on
// the rock, hovers a few centimetres off it on fanning pectorals, often tilted or upside down under an overhang (it
// keeps its belly toward the nearest rock), turns to look about, hops a short way to the next spot of its home, and
// darts back into the rock when a bigger fish comes close. At night (`scene.fishActivity` below 0.5) it tucks in tight.
//
// What it shares with the tang's brain (BlueTang/AquariumBlueTang.swift): the fixed 120 Hz step, the obstacle field
// (rock, firm stems and corals), the album keep-out (FishAlbumKeepOut: steer, dodge, resolve), the host anemone's crown
// as a solid, tap-the-glass hiding (FishHide), the murk shade, the society. Each fish is its own node with its own
// FishMotor (FishTemplate method C, the TV level, moving eyes, FishLook).
//
// The belly-to-rock roll: within about a body length of the rock the fish rolls so its belly faces the rock's surface
// (the rock's outward normal is its "up"). Under a ledge that is a full half turn; against a wall it is capped at about
// 30 degrees, so the flank (the colour) stays toward the room instead of showing the back.

public final class AquariumRoyalGramma: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    private let field: FishObstacleField
    private var fish: [Gramma] = []
    private var simTime: Double = 0
    private var stepIndex = 0
    public static let step: Double = 1.0 / 120.0

    private enum Act { case hover, hop, dart, sleep, sortie }
    /// Reefremake r2: the mandarins on the same brain: stations on top of the rock and the sand (`bottom`), a hover a
    /// few centimetres up, short hops, frequent pecks, never open water.
    private let bottom: Bool
    private var finPhase: [Float] = []

    private final class Gramma {
        let index: Int
        let node: SCNNode
        let geometry: SCNGeometry
        let baseRandom: AquariumRandom
        var rng: AquariumRandom
        var motor: FishMotor
        let start: SIMD3<Float>
        let home: SIMD3<Float>
        var act = Act.hover
        var actLeft: Float = 4
        var station: SIMD3<Float>
        var stationN = SIMD3<Float>(0, 1, 0)
        var heading = SIMD3<Float>(1, 0, 0)
        var lookDir = SIMD3<Float>(1, 0, 0)
        var lookLeft: Float = 2
        var speedWish: Float = 0
        var bellyRoll: Float = 0
        var bank: Float = 0
        var driftPhase: Float = 0
        var peckLeft: Float = 0
        var dartWait: Float = 0
        var rehomeWait: Float = 0
        var sortieTo = SIMD3<Float>.zero
        var taps = FishTapWatch()
        var hide: FishHide
        var shade: FishShade?
        var lastMurkT: Double = 0
        init(index: Int, node: SCNNode, geometry: SCNGeometry, rng: AquariumRandom, motor: FishMotor, start: SIMD3<Float>,
             home: SIMD3<Float>, label: String) {
            self.index = index; self.node = node; self.geometry = geometry; baseRandom = rng; self.rng = rng
            self.motor = motor; self.start = start; self.home = home; station = start
            hide = FishHide(label: label, salt: index)
        }
    }

    public init?(scene: AquariumScene, scale: Float, count: Int, label: String = "fish.royalgramma",
                 species base: FishSpecies = .royalGramma, bottom: Bool = false) {
        self.bottom = bottom
        var sp0 = base
        let wl = scene.tank.waterline
        if sp0.depthBand.upperBound > wl - 10 { sp0.depthBand = sp0.depthBand.lowerBound...(wl - 10) }
        let sp = sp0.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp
        field = FishObstacleField(scene: scene)
        node.name = label
        // each its own home on the rock, either side of the album (which stands in the middle of the front)
        var r0 = scene.random.fork(label + ".homes")
        let leftFirst = r0.unit() < 0.5
        let halfW = scene.tank.width / 2
        for i in 0..<max(1, count) {
            let sideSign: Float = (i % 2 == 0) == leftFirst ? -1 : 1
            let hx = sideSign * r0.range(0.45, 0.8) * halfW
            let home = SIMD3<Float>(hx, r0.range(max(6, sp.depthBand.lowerBound), min(sp.depthBand.upperBound, 26)), r0.range(-26, -16))
            var s0 = home
            for _ in 0..<24 {
                let p = home + SIMD3(r0.range(-12, 12), r0.range(-4, 8), r0.range(-4, 6))
                if (scene.hardscape?.distance(to: p) ?? 99) > sp.lengthCM * 0.9 && FishAlbumKeepOut.distance(scene, p) > sp.lengthCM * 1.5 {
                    s0 = p; break
                }
            }
            let rng = scene.random.fork(label + ".\(i)")
            let len = sp.lengthCM * (1 + sp.lengthSpread * (r0.unit() * 2 - 1))
            let (n, g) = tp.instance(lengthCM: len)
            let m = FishMotor(species: sp, length: len, position: s0, yaw: hx > 0 ? .pi : 0, rng: rng.fork("motor"))
            let f = Gramma(index: i, node: n, geometry: g, rng: rng, motor: m, start: s0, home: home, label: label)
            finPhase.append(r0.range(0, 6))
            f.shade = FishShade(node: n)
            node.addChildNode(n)
            fish.append(f)
        }
        reset()
    }

    private func reset() {
        simTime = 0; stepIndex = 0
        for f in fish {
            f.rng = f.baseRandom
            f.motor = FishMotor(species: species, length: f.motor.L, position: f.start, yaw: f.home.x > 0 ? .pi : 0, rng: f.baseRandom.fork("motor"))
            f.act = .hop; f.actLeft = 0; f.station = f.start; f.stationN = SIMD3(0, 1, 0)
            f.heading = f.motor.forward; f.lookDir = f.motor.forward; f.lookLeft = 1; f.speedWish = 0
            f.bellyRoll = 0; f.bank = 0; f.driftPhase = f.rng.range(0, 6); f.peckLeft = 0; f.dartWait = 0
            f.taps.reset(); f.hide.end(); f.hide.murk = 0; f.lastMurkT = 0
            if let s = findStation(f, near: f.home, radius: 14, ledge: !bottom && f.rng.unit() < 0.4) {
                f.station = s.p; f.stationN = s.n
                // (r2: it starts at its spot, not in open water)
                f.motor = FishMotor(species: species, length: f.motor.L, position: s.p, yaw: f.home.x > 0 ? .pi : 0, rng: f.baseRandom.fork("motor"))
                f.heading = f.motor.forward; f.lookDir = f.motor.forward
            }
        }
    }

    // MARK: - the rock

    private func rockNormal(_ p: SIMD3<Float>) -> SIMD3<Float> {
        guard let hs = scene?.hardscape else { return SIMD3(0, 1, 0) }
        let e: Float = 0.6
        let g = SIMD3(hs.distance(to: p + SIMD3(e, 0, 0)) - hs.distance(to: p - SIMD3(e, 0, 0)),
                      hs.distance(to: p + SIMD3(0, e, 0)) - hs.distance(to: p - SIMD3(0, e, 0)),
                      hs.distance(to: p + SIMD3(0, 0, e)) - hs.distance(to: p - SIMD3(0, 0, e)))
        return simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
    }

    private func inCrown(_ p: SIMD3<Float>, margin: Float) -> Bool {
        guard let hc = scene?.plantBed?.reef?.hostCrown else { return false }
        return simd_length(p - hc.centre) < hc.crownRadius + margin
    }

    /// A hovering spot just off the rock near `c`: under an overhang (march up from open water until the rock is
    /// overhead) or before a face toward the back and down. Clear of the album, the host's crown, the corals and stems.
    private func findStation(_ f: Gramma, near c: SIMD3<Float>, radius r: Float, ledge: Bool) -> (p: SIMD3<Float>, n: SIMD3<Float>)? {
        guard let sc = scene, let hs = sc.hardscape else { return nil }
        let L = f.motor.L, t = sc.tank
        for attempt in 0..<28 {
            let wantLedge = !bottom && ledge && attempt < 18
            var p = c + SIMD3(f.rng.range(-r, r), f.rng.range(-r * 0.4, r * 0.4), f.rng.range(-6, 6))
            p.y = min(t.waterline - 12, max(4, p.y)); p.z = min(-L, max(-t.depth + L, p.z))
            guard hs.distance(to: p) > 0.6 * L else { continue }
            let dir = bottom ? SIMD3<Float>(0, -1, 0)
                : (wantLedge ? SIMD3<Float>(0, 1, 0) : simd_normalize(SIMD3<Float>(f.rng.range(-0.4, 0.4), -0.45, -1)))
            var q = p, hit = false
            for _ in 0..<60 {
                q += dir * 0.8
                if hs.distance(to: q) < 0.35 * L { hit = true; break }
                // (bottom: the sand counts as a floor too)
                if bottom, q.y < (sc.sandHeight(x: q.x, z: q.z)) + 0.35 * L {
                    let sy = sc.sandHeight(x: q.x, z: q.z)
                    let st = SIMD3(q.x, sy + 0.32 * L, q.z)
                    if hs.distance(to: st) > 0.3 * L, FishAlbumKeepOut.distance(sc, st) > 1.3 * L, !inCrown(st, margin: L),
                       abs(st.x) < t.width / 2 - L, st.z < -0.7 * L, st.z > -t.depth + 0.7 * L, !behindAlbum(st), seen(st) {
                        return (st, SIMD3(0, 1, 0))
                    }
                    break
                }
            }
            guard hit else { continue }
            if bottom && rockNormal(q).y < 0.55 { continue }   // (the top of a rock, not its face)
            let d = hs.distance(to: q)
            let n = rockNormal(q)
            if wantLedge && n.y > -0.35 { continue }
            let surf = q - n * d
            let s = surf + n * (bottom ? 0.3 : (wantLedge ? 0.34 : 0.45)) * L
            guard hs.distance(to: s) > 0.26 * L,
                  field.probe(s, obstacles: sc.movingObstacles, normalWithin: 0, firmStemsOnly: true).d > 0.4 * L,   // (the critters' boxes too)
                  FishAlbumKeepOut.distance(sc, s) > 1.3 * L,
                  !inCrown(s, margin: L),
                  s.z < -0.7 * L, s.z > -t.depth + 0.7 * L,
                  s.y > 3, s.y < t.waterline - 10,
                  abs(s.x) < t.width / 2 - L, !behindAlbum(s), seen(s) else { continue }   // (r2: and in sight)
            return (s, n)
        }
        return nil
    }

    /// Reefremake r2 ("mostly hidden in the rock"): can the couch see p past the rock? A ray march toward the camera.
    private func seen(_ p: SIMD3<Float>) -> Bool {
        guard let hs = scene?.hardscape else { return true }
        let cam = SIMD3<Float>(0, 40.5, 350 / 0.75)
        let dir = simd_normalize(cam - p)
        var t: Float = 1.2
        while t < 70 {
            let q = p + dir * t
            if q.z > 0 { return true }
            let d = hs.distance(to: q)
            if d < 0.3 { return false }
            t += max(0.5, d * 0.9)
        }
        return true
    }

    /// An album between the couch and p (the camera looks along -z).
    private func behindAlbum(_ p: SIMD3<Float>) -> Bool {
        guard let sc = scene else { return false }
        var q = p
        while q.z < -1 {
            if FishAlbumKeepOut.distance(sc, q) < 1.5 { return true }
            q.z += 2
        }
        return false
    }

    // MARK: - others

    /// The nearest bigger fish coming close (the tangs, the clownfish, the lionfish, the visitors): the push away
    /// from it and whether it is close enough to send the gramma back into the rock.
    private func threat(_ f: Gramma) -> (push: SIMD3<Float>, scare: Bool) {
        guard let soc = society else { return (.zero, false) }
        let me = f.motor.pos, L = f.motor.L
        var push = SIMD3<Float>.zero, scare = false
        func see(_ b: FishBody) {
            let d = me - b.position, l = simd_length(d)
            let need = b.radius + 1.8 * L
            guard l < need, l > 1e-3 else { return }
            push += d / l * (1 - l / need) * 1.4
            // coming toward it, or very close
            if l < b.radius + 0.9 * L || simd_dot(b.velocity, d / l) > 0.8 * L { scare = true }
        }
        for (k, list) in soc.schools where k != species.id { for b in list where b.radius > 0.3 * L { see(b) } }
        for b in soc.big { see(b) }
        // its own kind: room, never a scare
        for o in fish where o !== f {
            let d = me - o.motor.pos, l = simd_length(d)
            if l < 1.6 * L, l > 1e-3 { push += d / l * (1 - l / (1.6 * L)) * 1.2 }
        }
        return (push, scare)
    }

    private func wallRoom(_ f: Gramma) -> SIMD3<Float> {
        guard let t = scene?.tank else { return .zero }
        let p = f.motor.pos, m = f.motor.L * 1.1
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

    private func crownRoom(_ f: Gramma) -> SIMD3<Float> {
        guard let hc = scene?.plantBed?.reef?.hostCrown else { return .zero }
        let d = f.motor.pos - hc.centre, l = simd_length(d)
        let need = hc.crownRadius + f.motor.L * 1.4
        guard l < need, l > 1e-3 else { return .zero }
        return d / l * (1 - l / need) * 3
    }

    // MARK: - update

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        let h = Float(Self.step)
        for f in fish { f.taps.ingest(context.disturbances) }
        while simTime + Self.step <= context.time + 1e-7 {
            if stepIndex % 4 == 0 { field.refreshStems() }
            for f in fish { stepFish(f, h) }
            simTime += Self.step; stepIndex += 1
        }
        var bodies: [FishBody] = []
        for f in fish {
            f.hide.stepMurk(position: f.motor.pos, scene: scene, dt: Float(simTime - f.lastMurkT)); f.lastMurkT = simTime
            f.shade?.set(f.hide.murk)
            f.node.simdPosition = f.motor.pos
            f.node.simdOrientation = simd_quatf(angle: f.motor.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: f.motor.pitch, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: f.motor.roll, axis: SIMD3(1, 0, 0))
            // (reefremake r2: the fins never still while it holds station: the pectorals quiver, a mandarin's a blur, and
            // the tail sways a little; the motor's hover scull alone was a few pixels)
            var u = f.motor.uniforms
            if f.act == .hover || f.act == .sleep || f.act == .hop {
                let hz: Float = bottom ? 6.3 : 4.2, amp: Float = bottom ? 0.55 : 0.6
                let ph = Float(simTime) * 2 * .pi * hz + finPhase[f.index]
                let jit = 1 + 0.25 * sin(Float(simTime) * 1.7 + finPhase[f.index])
                u.fins.x = 0.85 + amp * jit * sin(ph); u.fins.y = 0.85 + amp * jit * sin(ph + 2.4)
                if u.wave.y < 0.025 { u.wave.x = Float(simTime) * 2 * .pi * 1.4 + finPhase[f.index]; u.wave.y = 0.025 }
            }
            u.apply(to: f.geometry, masks: template.uniformMasks)
            bodies.append(FishBody(position: f.motor.pos, velocity: f.motor.vel, forward: f.motor.forward, radius: f.motor.L * 0.45, threat: 0))
            scene?.pushPlants(at: f.motor.pos, radius: f.motor.L * 0.5, velocity: f.motor.vel)
        }
        society?.schools[species.id] = bodies
    }

    private func stepFish(_ f: Gramma, _ h: Float) {
        guard let sc = scene else { return }
        if let d = f.taps.next(at: simTime, position: f.motor.pos) { knocked(f, d) }
        if f.hide.active && !f.hide.holding(scene: scene, at: simTime) { f.hide.end(); f.act = .hover; f.actLeft = f.rng.range(8, 14) }
        if stepIndex % 4 == 0 && !f.hide.active { think(f, h * 4) }
        let L = f.motor.L
        let room = threat(f)
        // where it wants to be: its station, with a slow drift round it while hovering
        f.driftPhase += h * 0.9
        var target = f.station
        if f.act == .hover || f.act == .sleep {
            let a: Float = f.act == .sleep ? 0.06 : 0.22
            target += SIMD3(sin(f.driftPhase * 0.7) * a * L, sin(f.driftPhase * 1.1 + 1.3) * a * 0.6 * L, sin(f.driftPhase * 0.5 + 2.1) * a * 0.5 * L)
            // a peck: the nose in toward the rock and back
            if f.peckLeft > 0 { target -= f.stationN * 0.18 * L * sin(.pi * min(1, f.peckLeft / 0.5)) }
        }
        let to = target - f.motor.pos, d = simd_length(to)
        var want: SIMD3<Float>
        var speed: Float
        var it = FishIntent()
        switch f.act {
        case .hover, .sleep:
            // it faces where it looks (out from the rock, or along it) and holds its place on the pectorals
            want = f.lookDir + to * (0.8 / max(L, 1e-3))
            speed = min((f.act == .sleep ? 0.15 : 0.45) * L, d * 1.6)
            it.gait = .hover
            if simd_dot(to, f.motor.forward) < -0.15 * L && d < 0.8 * L { it.back = min(0.4 * L, d * 1.2) }
        case .hop:
            want = d > 1e-3 ? to / d : f.motor.forward
            speed = species.cruiseBL * L * min(1, 0.35 + d / (2 * L))
            it.gait = d < 1.2 * L ? .hover : .burstCoast
        case .dart:
            want = d > 1e-3 ? to / d : f.motor.forward
            speed = min(species.dartSpeed * species.cruiseBL * L * 2.2, max(0.6 * L, d * 3))
            it.gait = .burstCoast; it.urgency = d > L ? 0.7 : 0.2
        case .sortie:
            // (r2) a short dart out from its spot into the open, then straight back
            let so = f.sortieTo - f.motor.pos, sd = simd_length(so)
            want = sd > 1e-3 ? so / sd : f.motor.forward
            speed = min(species.cruiseBL * L * 2.4, max(0.6 * L, sd * 3))
            it.gait = .burstCoast; it.urgency = 0.3
            if sd < 0.4 * L { f.act = .dart; f.actLeft = 0 }
        }
        // round the rock, the corals and the stems on the way (not at the station: it lives there)
        if f.act == .hop || f.act == .dart || f.act == .sortie {
            want = field.steer(position: f.motor.pos, velocity: f.motor.vel, forward: f.motor.forward, desire: simd_normalize(want + SIMD3(0, 1e-4, 0)),
                               length: L, radius: 0.22 * L, range: 1.6 * L, side: f.index % 2 == 0 ? 1 : -1)
        }
        want += room.push + wallRoom(f) + crownRoom(f)
        // the animals on the rock (their published boxes) and the stems: eased off them while it hovers, never through
        if f.act == .hover || f.act == .sleep {
            let p0 = f.motor.pos
            for o in sc.movingObstacles {
                let d = o.distance(to: p0, ahead: 0)
                guard d < 0.8 * L else { continue }
                let e: Float = 0.5
                var n = SIMD3(o.distance(to: p0 + SIMD3(e, 0, 0), ahead: 0) - o.distance(to: p0 - SIMD3(e, 0, 0), ahead: 0),
                              o.distance(to: p0 + SIMD3(0, e, 0), ahead: 0) - o.distance(to: p0 - SIMD3(0, e, 0), ahead: 0),
                              o.distance(to: p0 + SIMD3(0, 0, e), ahead: 0) - o.distance(to: p0 - SIMD3(0, 0, e), ahead: 0))
                n = simd_length(n) > 1e-5 ? simd_normalize(n) : SIMD3(0, 1, 0)
                want += n * (1 - max(0, d) / (0.8 * L)) * 2.5
            }
        }
        if simd_length(want) < 1e-4 { want = f.motor.forward }
        want = simd_normalize(want)
        // the heading eases toward the wish: quick in a dart, unhurried when it hovers (it turns its head, not spins)
        let turnRate: Float = f.act == .dart || f.act == .sortie ? 8 : (f.act == .hop ? 4.5 : 2.2)
        f.heading = simd_normalize(f.heading + (want - f.heading) * min(1, h * turnRate))
        f.speedWish += (speed - f.speedWish) * min(1, h * (f.act == .dart ? 6 : 2))
        it.direction = FishAlbumKeepOut.steer(scene, pos: f.motor.pos, dir: f.heading, reach: 0.32 * L, look: 1.2 * L)
        it.speed = f.speedWish
        if !f.hide.active, var dd = FishAlbumKeepOut.dodge(scene, pos: f.motor.pos, reach: 0.32 * L, L: L) {
            // (out of the board's path mostly sideways: straight up, it stood on its tail and shot off like a rocket)
            dd.y *= 0.3; dd = simd_normalize(dd + SIMD3(0, 0, 1e-4))
            it.direction = dd; it.speed = 3 * L; it.urgency = 0.8; f.heading = dd; f.speedWish = 3 * L
        }
        if f.hide.active { it = f.hide.intent(for: f.motor) }
        // belly to the rock: the rock's normal is its up, all the way round under a ledge, a little against a wall
        var rollT: Float = 0
        if let hs = sc.hardscape {
            let dist = hs.distance(to: f.motor.pos)
            if dist < 1.4 * L {
                let n = rockNormal(f.motor.pos)
                var fw = f.motor.forward; fw.y = 0
                if simd_length(fw) > 1e-3 {
                    fw = simd_normalize(fw)
                    let up = SIMD3<Float>(0, 1, 0)
                    var th = atan2(simd_dot(n, simd_cross(fw, up)), simd_dot(n, up))
                    let under = max(0, min(1, (-n.y - 0.25) / 0.4))
                    let cap: Float = 0.5 + (Float.pi - 0.5) * under * under * (3 - 2 * under)
                    th = max(-cap, min(cap, th))
                    let w = 1 - max(0, min(1, (dist - 0.55 * L) / (0.85 * L)))
                    rollT = th * w * w * (3 - 2 * w)
                }
            }
        }
        if f.act == .dart || f.hide.active { rollT *= 0.4 }
        var delta = rollT - f.bellyRoll
        delta = delta - 2 * .pi * (delta / (2 * .pi)).rounded()
        f.bellyRoll += delta * min(1, h * 1.8)
        let vf = max(0, simd_dot(f.motor.vel, f.motor.forward))
        let bankT = max(-0.3, min(0.3, -f.motor.yawRate * 0.18 * min(1, vf / (0.6 * L))))
        f.bank += (bankT - f.bank) * min(1, h * 4)
        f.motor.rollBias = f.bellyRoll + f.bank * cos(f.bellyRoll)
        f.peckLeft -= h
        f.motor.gapeBias = f.peckLeft > 0 ? max(0, sin(.pi * f.peckLeft / 0.5)) * 0.7 : 0
        // a long body under a ledge pitches with the ceiling's slope a little, never steeply
        it.pitchLimit = species.pitchMax
        let before = f.motor.pos
        if !f.hide.active { albumFear.apply(scene, &it, &f.motor, f.index) }   // albumfish (FishAlbumFear)
        f.motor.step(h, intent: it, flow: .zero)
        if f.hide.active { f.hide.drive(&f.motor, h) }
        var p = f.motor.pos, v = f.motor.vel
        field.resolve(position: &p, velocity: &v, radius: L * 0.2)
        FishAlbumKeepOut.resolveBody(scene, pos: &p, vel: &v, forward: f.motor.forward, L: L, bend: f.motor.bend + f.motor.cstart,
                                     amp: f.motor.amp, pivot: species.pivot, reach: 0.3 * L,
                                     zMax: -L * 0.35, yMin: L * 0.3 + 1, xAbs: sc.tank.width / 2 - L * 0.5)
        if let hc = sc.plantBed?.reef?.hostCrown {
            let dd = p - hc.centre, l = simd_length(dd), need = hc.crownRadius + L * 0.45
            if l < need, l > 1e-3 { p += dd / l * min(need - l, 3 * L * h); let vn = simd_dot(v, dd / l); if vn < 0 { v -= dd / l * vn } }
        }
        let t = sc.tank, half = L * 0.5
        p.x = min(t.width / 2 - half, max(-t.width / 2 + half, p.x))
        p.z = min(-half * 0.7, max(-t.depth + half * 0.7, p.z))
        p.y = min(t.waterline - half * 0.8, max(half * 0.6 + 1.5, p.y))
        let dp = p - before, maxStep = 14 * L * h
        if simd_length(dp) > maxStep { p = before + simd_normalize(dp) * maxStep }
        f.motor.pos = p; f.motor.vel = v
        FishAlbumKeepOut.track(species.id + "\(f.index)", scene, pos: f.motor.pos, forward: f.motor.forward, halfLength: 0.42 * L, reach: 0.3 * L, t: simTime)
        if room.scare && f.act != .dart && f.dartWait <= 0 && !f.hide.active { startDart(f) }
    }

    private func startDart(_ f: Gramma) {
        f.act = .dart; f.actLeft = 0; f.dartWait = f.rng.range(3, 6)
        // back to the rock: the station, pulled in tighter
        f.station = f.station - f.stationN * 0.08 * f.motor.L
        let away = f.station - f.motor.pos
        if simd_length(away) > 0.5 * f.motor.L {
            f.motor.startle(awayYaw: atan2(-away.z, away.x), strength: 0.45)
        }
    }

    private func knocked(_ f: Gramma, _ d: AquariumDisturbance) {
        guard let sc = scene, f.act != .sleep else { return }
        if !f.hide.active || !f.hide.arrived(f.motor.pos, within: f.motor.L) {
            f.hide.start(scene: sc, from: f.motor.pos, band: 3...30, reach: 40, bodyLength: f.motor.L, tall: false, at: simTime)
            f.motor.startle(awayYaw: f.hide.awayYaw(from: f.motor.pos), strength: 1)
        }
        f.act = .hover
    }

    private func newLook(_ f: Gramma) {
        // out from the rock toward the room (mostly), or along the rock either way
        var out = f.stationN; out.y = 0
        if simd_length(out) < 0.2 { out = SIMD3(f.home.x > 0 ? -1 : 1, 0, 0.6) }
        out = simd_normalize(out + SIMD3(0, 0, 0.5))
        let along = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), out) + SIMD3(0, 0, 1e-3))
        let r = f.rng.unit()
        var dir: SIMD3<Float>
        if bottom {
            // (a mandarin: along the reef top, either way, side on to the room)
            dir = (r < 0.5 ? along : -along) + out * f.rng.range(-0.3, 0.4)
        } else if r < 0.4 {
            // (r2: facing the rock, side on to the room, as a gramma holds outside its hole)
            dir = (f.rng.unit() < 0.5 ? along : -along) - out * 0.6
        } else if r < 0.65 { dir = out + along * f.rng.range(-0.6, 0.6) }
        else if r < 0.83 { dir = along + out * 0.3 }
        else { dir = -along + out * 0.3 }
        dir.y = bottom ? f.rng.range(-0.15, 0.05) : f.rng.range(-0.25, 0.2)
        f.lookDir = simd_normalize(dir)
        f.lookLeft = f.rng.range(1.2, 4.5)
    }

    private func think(_ f: Gramma, _ dt: Float) {
        f.actLeft -= dt; f.lookLeft -= dt; f.dartWait -= dt; f.rehomeWait -= dt
        let night = (scene?.fishActivity ?? 1) < 0.5
        if night {
            if f.act != .sleep {
                f.act = .sleep
                if let s = findStation(f, near: f.home, radius: 10, ledge: true) { f.station = s.p - s.n * 0.06 * f.motor.L; f.stationN = s.n }
            }
            if f.lookLeft <= 0 { newLook(f); f.lookLeft *= 3 }
            return
        }
        if f.act == .sleep { f.act = .hover; f.actLeft = 2 }
        // a new album came down on its spot or in front of it: off to another spot of its home
        if f.act != .dart, f.rehomeWait <= 0, let sc = scene {
            f.rehomeWait = 0.5
            if FishAlbumKeepOut.distance(sc, f.station) < 1.3 * f.motor.L || behindAlbum(f.station) {
                if let s = findStation(f, near: f.home, radius: 22, ledge: f.rng.unit() < 0.5) { f.station = s.p; f.stationN = s.n; f.act = .hop; f.actLeft = 8 }
                else { f.rehomeWait = 2 }
            }
        }
        let arrived = simd_length(f.station - f.motor.pos) < 0.5 * f.motor.L
        switch f.act {
        case .hover:
            if f.lookLeft <= 0 { newLook(f) }
            if f.peckLeft < -2, arrived, f.rng.unit() < dt / (bottom ? 1.8 : 6) { f.peckLeft = 0.5 }
            // (r2) a gramma darts out a little way and back every so often
            if !bottom, arrived, f.dartWait <= 0, f.rng.unit() < dt / 7 {
                var out = f.stationN; out.y = 0
                if simd_length(out) < 0.2 { out = SIMD3(0, 0, 1) }
                out = simd_normalize(out + SIMD3(0, 0, 0.6))
                let to = f.station + out * f.rng.range(1.2, 2.2) * f.motor.L + SIMD3(0, f.rng.range(-0.2, 0.5) * f.motor.L, 0)
                if (scene?.hardscape?.distance(to: to) ?? 99) > 0.6 * f.motor.L, let sc = scene, FishAlbumKeepOut.distance(sc, to) > 1.2 * f.motor.L,
                   to.z < -f.motor.L {
                    f.sortieTo = to; f.act = .sortie; f.actLeft = 3; f.dartWait = 4
                }
            }
            if f.actLeft <= 0 {
                // the next spot: mostly a short hop along the rock near where it is, now and then across its home
                let far = f.rng.unit() < (bottom ? 0.15 : 0.3)
                let r: Float = bottom ? (far ? 14 : 6) : (far ? 22 : 12)
                if let s = findStation(f, near: far ? f.home : f.station, radius: r, ledge: !bottom && f.rng.unit() < 0.4),
                   simd_length(s.p - f.station) > 0.8 * f.motor.L {
                    f.station = s.p; f.stationN = s.n; f.act = .hop; f.actLeft = 8
                } else {
                    f.actLeft = f.rng.range(2, 5)
                }
            }
        case .hop:
            if arrived || f.actLeft <= 0 { f.act = .hover; f.actLeft = bottom ? f.rng.range(1.2, 4.5) : f.rng.range(5, 14); newLook(f) }
        case .dart:
            if arrived || f.actLeft <= -6 { f.act = .hover; f.actLeft = f.rng.range(8, 16); newLook(f) }
        case .sortie:
            if f.actLeft <= 0 { f.act = .dart; f.actLeft = 0 }
        case .sleep:
            break
        }
    }

    public var positions: [SIMD3<Float>] { fish.map { $0.motor.pos } }
    public var centroid: SIMD3<Float> { fish.isEmpty ? .zero : fish.map { $0.motor.pos }.reduce(.zero, +) / Float(fish.count) }
}
