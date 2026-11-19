import Foundation
import SceneKit
import simd

// The blue tang with a brain of its own (QA: as a school of one it hovered in a top corner). A constant cruiser: long
// sweeping legs end to end of the tank at varied heights and depths, never still for long; every 25 to 60 s it goes to
// the rock and grazes, tilted on its side with its mouth on the surface, picking a few times; at night
// (`scene.fishActivity` below 0.5) it wedges itself low against the rock, on its side, and barely moves. Built like the
// other species (FishTemplate method C with the TV level, moving eyes, FishLook); one fish, its own node.

public final class AquariumBlueTang: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    public let species: FishSpecies
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    private var motor: FishMotor
    private let fishNode: SCNNode
    private let geometry: SCNGeometry
    private let masks: [FishUniformMask]
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private enum Act { case cruise, graze, sleep }
    private var act = Act.cruise
    private var actLeft: Float = 8
    private var goal = SIMD3<Float>.zero
    private var rock: SIMD3<Float>?
    private var side: Float = 1
    private var nextGraze: Float = 30
    private var tilt: Float = 0
    // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to its legs
    private var taps = FishTapWatch()
    private var hide: FishHide
    private var shade: FishShade?
    private var lastMurkT: Double = 0
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, scale: Float, label: String = "fish.bluetang") {
        let sp = FishSpecies.blueTang.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp
        baseRandom = scene.random.fork(label); rng = baseRandom
        hide = FishHide(label: label)
        let (n, g) = tp.instance(lengthCM: sp.lengthCM)
        fishNode = n; geometry = g; masks = tp.uniformMasks
        motor = FishMotor(species: sp, length: sp.lengthCM, position: SIMD3(-30, 40, -20), yaw: 0, rng: baseRandom.fork("motor"))
        node.addChildNode(fishNode)
        node.name = label
        shade = FishShade(node: fishNode)
        reset()
    }

    private func reset() {
        rng = baseRandom; simTime = 0; stepIndex = 0
        motor = FishMotor(species: species, length: species.lengthCM, position: SIMD3(-30, 40, -20), yaw: 0, rng: baseRandom.fork("motor"))
        act = .cruise; actLeft = 0; side = 1; nextGraze = rng.range(20, 40); tilt = 0; rock = nil
        taps.reset(); hide.end(); hide.murk = 0; lastMurkT = 0
    }

    private var halfW: Float { (scene?.tank.width ?? 144) / 2 - species.lengthCM * 0.8 }

    /// A point on the rock to graze (or sleep against): straight down from a random spot until the hardscape is a body
    /// half-width away; nil when there is no rock under it.
    private func rockPoint(low: Bool) -> SIMD3<Float>? {
        guard let hs = scene?.hardscape else { return nil }
        let L = species.lengthCM
        for _ in 0..<12 {
            var p = SIMD3<Float>(rng.range(-halfW, halfW), low ? 26 : 55, rng.range(-34, -12))
            while p.y > 4 {
                if hs.distance(to: p) < L * 0.3 { return p + SIMD3(0, L * 0.05, 0) }
                p.y -= 1
            }
        }
        return nil
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        let h = Float(Self.step)
        taps.ingest(context.disturbances)
        while simTime + Self.step <= context.time + 1e-7 {
            if let d = taps.next(at: simTime, position: motor.pos) { knocked(d) }
            if hide.active && !hide.holding(scene: scene, at: simTime) { release() }
            if stepIndex % 4 == 0 && !hide.active { think(h * 4) }
            var it = FishIntent()
            var target = goal
            if act != .cruise, let r = rock { target = r + SIMD3(0, species.lengthCM * 0.25, 0) }
            let to = target - motor.pos, d = simd_length(to)
            it.direction = d > 1e-3 ? to / d : motor.forward
            switch act {
            case .cruise:
                it.speed = species.cruiseBL * motor.L; it.gait = .burstCoast
            case .graze:
                it.speed = min(species.cruiseBL * motor.L, d * 1.5); it.gait = d < motor.L ? .hover : .burstCoast
            case .sleep:
                it.speed = min(0.4 * motor.L, d * 0.6); it.gait = .hover
            }
            if hide.active { it = hide.intent(for: motor) }
            // on its side at the rock (grazing: tilted toward it, pecking; asleep: lying a little over)
            let near = rock.map { simd_length($0 - motor.pos) < motor.L * 1.2 } ?? false
            let tiltT: Float = act == .graze && near ? 0.9 * side : (act == .sleep && near ? 0.45 * side : 0)
            tilt += (tiltT - tilt) * min(1, h * 2)
            motor.rollBias = tilt
            motor.gapeBias = act == .graze && near ? max(0, sin(Float(simTime) * 7)) * 0.8 : 0
            motor.step(h, intent: it, flow: .zero)
            if hide.active { hide.drive(&motor, h) }
            if let hs = scene?.hardscape {
                // never into the rock
                let r = motor.L * 0.25, dd = hs.distance(to: motor.pos)
                if dd < r { motor.pos.y += r - dd; motor.vel.y = max(0, motor.vel.y) }
            }
            simTime += Self.step; stepIndex += 1
        }
        hide.stepMurk(position: motor.pos, scene: scene, dt: Float(simTime - lastMurkT)); lastMurkT = simTime
        shade?.set(hide.murk)
        fishNode.simdPosition = motor.pos
        fishNode.simdOrientation = simd_quatf(angle: motor.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: motor.pitch, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: motor.roll, axis: SIMD3(1, 0, 0))
        motor.uniforms.apply(to: geometry, masks: masks)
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
        nextGraze = max(nextGraze, rng.range(10, 25))
    }

    private func think(_ dt: Float) {
        actLeft -= dt
        nextGraze -= dt
        let night = (scene?.fishActivity ?? 1) < 0.5
        if night {
            if act != .sleep { act = .sleep; rock = rockPoint(low: true); side = rng.unit() < 0.5 ? 1 : -1 }
            return
        }
        if act == .sleep { act = .cruise; actLeft = 0; rock = nil }
        switch act {
        case .cruise:
            if nextGraze <= 0, let r = rockPoint(low: false) {
                act = .graze; rock = r; actLeft = rng.range(5, 9); side = rng.unit() < 0.5 ? 1 : -1
                return
            }
            if actLeft <= 0 || simd_length(goal - motor.pos) < motor.L {
                // a long leg to the other end, at a new height and depth
                let x: Float = motor.pos.x > 0 ? -halfW : halfW
                let wl = scene?.tank.waterline ?? 73
                goal = SIMD3(x * rng.range(0.7, 1), rng.range(species.depthBand.lowerBound, min(species.depthBand.upperBound, wl - 8)), rng.range(-34, -10))
                actLeft = rng.range(8, 14)
            }
        case .graze:
            if actLeft <= 0 { act = .cruise; actLeft = 0; rock = nil; nextGraze = rng.range(25, 60) }
        case .sleep:
            break
        }
    }

    public var positions: [SIMD3<Float>] { [motor.pos] }
    public var centroid: SIMD3<Float> { motor.pos }
}
