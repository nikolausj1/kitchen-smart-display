import Foundation
import SceneKit
import simd

// The betta (Betta splendens), one male veiltail. Remade 2026-11-21 (aqm/betta): the whole fish is one generated mesh
// (scripts/aquarium/README.md, "Betta"): a photoreal side plate with every fin spread, Meshy image-to-3D, the long fins
// split from the body by the packer and drawn with their own soft-edged alpha texture (the angelfish route), so their
// rays, colour and ragged rims come from the plate and they are attached along their whole root.
//
// What is the betta's own:
//  - the long fins move like cloth in water: every fin vertex knows its root on the body outline and its distance from
//    it (a vertex colour, computed here once). In the vertex shader the fin trails the body's own swim wave by a delay
//    that grows with that distance, a ripple travels out from the root to the free edge, the edges trail turns and
//    sweep back with speed (damped springs on the CPU, so they overshoot), and the fins flare (spread, stiff) or droop
//    (fold back, hang) with the fish's mood. The roots do not move off the body: at distance 0 every term is 0;
//  - the skin: the bake's royal blue scales with a structural-colour lobe (royal blue face on, turquoise toward
//    grazing; each scale's normal-map tilt makes rows catch it as the fish turns), not the tetra stripe detector of
//    the shared skin surface, which pulled the blue down to a dark metal (the "featureless dark body" of sweep 6) and
//    flashed it pale on a startle (`fs_flash`, the one-frame pink-white pop at 33.8 s);
//  - the brain: slow cruising legs between the plant tops and the upper water, hovers on fanning pectorals, a flare at
//    its reflection in a side glass, trips up for a gulp of air, a short rest on a leaf. Goals keep clear of the album
//    (FishAlbumKeepOut), and a watchdog moves it on if it lingers anywhere outside a hover or a rest.

extension FishSpecies {
    public static var betta: FishSpecies {
        // lengthCM is nose to caudal tip: the body (nose to tail base) is 0.65 of it, about 5.2 cm
        var s = FishSpecies.communityBase(id: "betta", lengthCM: 8.0)
        s.lengthSpread = 0.02
        s.waveE0 = 0.05; s.tailAmp = 0.06; s.wavelength = 1.0; s.beatF0 = 1.4; s.beatF1 = 3.2
        s.thrustBL = 3.5; s.glideTau = 0.7                    // the fins are heavy drag: slow, gliding
        s.quadDrag = 0.012
        s.turnHover = 0.9; s.turnBeat = 3
        s.cruiseBL = 0.55
        s.depthBand = 52...68
        // a dark eye with a thin gold-bronze ring (the plate's), the pupil large
        s.eyeLook = FishEyeLook(inner: SIMD3(0.62, 0.42, 0.16), outer: SIMD3(0.22, 0.12, 0.05), pupil: 0.24, iris: 0.5,
                                rim: SIMD3(0.12, 0.05, 0.05))
        s.meshFinOpacity = 0.92
        s.meshPecScale = 1.0          // the generated pectoral fan at its own size (the default shrinks school fish's)
        s.meshTailFlatten = 1.0       // the caudal is a thin generated sheet already
        s.pitchMax = 0.5
        return s
    }
}

/// Components the cast hands its FishSociety (the round 4 species with their own brains).
public protocol FishSocietyMember: AnyObject { var society: FishSociety? { get set } }

public final class AquariumBetta: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    public let species: FishSpecies
    /// Albumfish: each animal's memory of the album and the species' temperament (FishAlbumFear).
    private lazy var albumFear = FishAlbumFearBank(species.id)
    private weak var scene: AquariumScene?
    private var motor: FishMotor
    private let fishNode: SCNNode
    private let geometry: SCNGeometry
    private let masks: [FishUniformMask]
    private let finMaterial: SCNMaterial?
    private let bodyMaterial: SCNMaterial?
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private let start: SIMD3<Float>
    private enum Act: String { case cruise, hover, flare, breathe, rest }
    private var act = Act.cruise
    private var actLeft: Float = 10
    private var goal = SIMD3<Float>.zero
    private var face: SIMD3<Float>?
    private var nextAir: Float = 30
    private var gulp: Float = 0          // > 0 while the mouth is at the surface
    private var lingerFrom = SIMD3<Float>.zero, lingerT: Float = 0
    private var nearAlbumT: Float = 0
    private var crowd = SIMD3<Float>.zero
    // the fins' springs and phases
    private var lat: Float = 0, latV: Float = 0
    private var sweep: Float = 0, sweepV: Float = 0
    private var flare: Float = 0.5, droop: Float = 0.2
    private var ripple: Float = 0
    private var rippleAmp: Float = 0.5
    private var prevSpeed: Float = 0
    private var shimmy: Float = 0
    // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to cruising
    private var taps = FishTapWatch()
    private var hide: FishHide
    private var shade: FishShade?
    private var lastMurkT: Double = 0
    private let field: FishObstacleField
    public static let step: Double = 1.0 / 120.0
    // look development (own switches, read here so the shared cast needs no edit):
    //  AQ_LINEUP_BETTA="x,y,z" pins it side-on there, nose to +x, hovering (AQ_LINEUP_TURN=1: it turns to and fro);
    //  AQ_BETTA_PATH="x,y,z;x,y,z" cruises it back and forth between two points (straight legs and turns to film);
    //  AQ_BETTA_FLARE=1 holds the flare.
    private static func envPoints(_ k: String) -> [SIMD3<Float>] {
        (ProcessInfo.processInfo.environment[k] ?? "").split(separator: ";").compactMap { q in
            let c = q.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            return c.count == 3 ? SIMD3(c[0], c[1], c[2]) : nil
        }
    }
    private let lineup = AquariumBetta.envPoints("AQ_LINEUP_BETTA").first
    private let lineupTurn = ProcessInfo.processInfo.environment["AQ_LINEUP_TURN"] == "1"
    private let path = AquariumBetta.envPoints("AQ_BETTA_PATH")
    private var pathLeg = 0
    private let holdFlare = ProcessInfo.processInfo.environment["AQ_BETTA_FLARE"] == "1"

    public init?(scene: AquariumScene, scale: Float, start: SIMD3<Float> = SIMD3(20, 55, -20), label: String = "fish.betta") {
        let sp = FishSpecies.betta.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene), let info = AquariumFishAssets.info(sp.id) else { return nil }
        species = sp; self.scene = scene; self.start = start
        baseRandom = scene.random.fork(label); rng = baseRandom
        hide = FishHide(label: label)
        field = FishObstacleField(scene: scene)
        let (n, g0) = tp.instance(lengthCM: sp.lengthCM)
        // the template's two elements: the body (with the built eyes, u + 2) and the fins (with the pectorals, u + 2)
        let bi = g0.materials.firstIndex { ($0.shaderModifiers?[.surface] ?? "").contains("fs_iridGlow") }
        let fi = g0.materials.indices.first { $0 != bi }
        let g = Self.withFinRoots(g0, outline: FishOutline(info), finElement: fi)
        if let bi {
            let m = g.materials[bi]
            var mods = m.shaderModifiers ?? [:]
            mods[.geometry] = (mods[.geometry] ?? "") + "\n_geometry.color = float4(1.0);\n"
            // (fishlook's FishSkinLight appended as on every fish skin: top light against the fill, caustic dapple; the
            // template material copy already carries its bound values)
            mods[.surface] = FishSkinLight.inject(FishLookShader.inject(Self.skinSurface), caustics: FishSkinLight.causticsOn(scene)) + "\n"
                + FishTemplate.mergedEyeSurface(FishTemplate.meshEyeLook(sp.eyeLook, bulge: sp.eyeBulge))
            m.shaderModifiers = mods
            m.metalness.contents = NSNumber(value: 0.04)
            m.clearCoat.contents = NSNumber(value: 0.18)
            m.clearCoatRoughness.contents = NSNumber(value: 0.3)
            m.setValue(NSNumber(value: Self.iridGlow), forKey: "bt_irid")
            m.setValue(NSNumber(value: Self.skinLift), forKey: "bt_lift")
            // (a dark iridescent fish: FishSkinLight's belly shade at 0.6 of the fill, not 0.45, or the flank went navy)
            m.setValue(NSNumber(value: 0.6), forKey: "fs_topShade")
            bodyMaterial = m
        } else { bodyMaterial = nil }
        if let fi {
            let m = g.materials[fi]
            var mods = m.shaderModifiers ?? [:]
            mods[.geometry] = Self.finGeometry(tp.constants)
            m.shaderModifiers = mods
            m.multiply.contents = AQColor.aq(1, 1, 1)
            m.setValue(NSNumber(value: Self.finBacklit), forKey: "fs_backlit")
            for k in ["bt_flow", "bt_pose"] { m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: k) }
            finMaterial = m
        } else { finMaterial = nil }
        n.geometry = g
        fishNode = n; geometry = g; masks = FishUniformMask.masks(for: g)
        motor = FishMotor(species: sp, length: sp.lengthCM, position: start, yaw: 0.3, rng: baseRandom.fork("motor"))
        node.addChildNode(fishNode)
        node.name = label
        shade = FishShade(node: fishNode)
        reset()
    }

    private func reset() {
        rng = baseRandom; simTime = 0; stepIndex = 0
        motor = FishMotor(species: species, length: species.lengthCM, position: start, yaw: 0.3, rng: baseRandom.fork("motor"))
        act = .cruise; actLeft = rng.range(8, 14); goal = start; face = nil
        nextAir = rng.range(20, 40); gulp = 0; lingerFrom = start; lingerT = 0; pathLeg = 0
        if let lp = lineup { motor.pos = lp }
        if let p0 = path.first { motor.pos = p0 }
        lat = 0; latV = 0; sweep = 0; sweepV = 0; flare = 0.5; droop = 0.2; ripple = 0; rippleAmp = 0.5; prevSpeed = 0; shimmy = 0
        taps.reset(); hide.end(); hide.murk = 0; lastMurkT = 0
        pickCruise()
    }

    private var L: Float { motor.L }
    private var waterline: Float { scene?.tank.waterline ?? 73 }

    /// Highest point of the fish above its centre (cm) at pitch p: the nose when nose-up, else the dorsal fin.
    private func topAbove(_ p: Float) -> Float {
        let s = sin(p), c = cos(p)
        return L * max(0.5 * s, 0.22 * c + 0.1 * s, 0.30 * c - 0.15 * s)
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
            let to = goal - motor.pos, d = simd_length(to)
            it.direction = d > 1e-3 ? to / d : motor.forward
            it.gait = .burstCoast
            switch act {
            case .cruise:
                // a steady slow cruise, slower still while it turns toward the goal (the burst-and-coast gait kicked
                // on every turn, so it circled a goal at 11 cm/s; first clip of this package)
                it.gait = .steady
                let al = simd_dot(simd_normalize(SIMD2(motor.forward.x, motor.forward.z) + 1e-5), simd_normalize(SIMD2(it.direction.x, it.direction.z) + 1e-5))
                it.speed = min(species.cruiseBL * L, d * 0.6) * max(0.3, 0.35 + 0.65 * al)
            case .hover, .rest:
                it.speed = min(0.08 * L, d * 0.3); it.gait = .hover
                if let f = face { it.direction = simd_normalize(f - motor.pos + SIMD3(0, 0.001, 0)) }
            case .flare:
                if d > 4 && !holdFlare {
                    // swim to the glass first (a cruise), then spread everything at the rival in it
                    it.gait = .steady; it.speed = min(species.cruiseBL * L, d * 0.6)
                } else {
                    it.speed = min(0.12 * L, d * 0.4); it.gait = .hover
                    if let f = face { it.direction = simd_normalize(f - motor.pos + SIMD3(0, 0.001, 0)) }
                }
            case .breathe:
                // nose up to the surface on the pectorals, a gulp, then away down
                it.gait = .hover; it.pitchLimit = 0.75
                it.speed = min(0.8 * L, d * 1.2)
                if gulp <= 0 { it.direction = simd_normalize(SIMD3(motor.forward.x * 0.5, 1, motor.forward.z * 0.5)) }
            }
            motor.gapeBias = act == .flare ? 0.5 : (gulp > 0 ? 1 : 0)
            // make way for the bigger fish it meets (the archers at the surface swam through it in the third clip):
            // turn away from any body whose reach meets its fins, and slide off a little where they overlap
            if stepIndex % 4 == 0 { crowd = crowding() }
            if simd_length(crowd) > 1e-4 && !hide.active {
                it.direction = simd_normalize(it.direction + crowd * 2.5)
            }
            // round the album, with the long fins' reach (fish fix 2)
            it.direction = FishAlbumKeepOut.steer(scene, pos: motor.pos, dir: it.direction, reach: Self.reach * L, look: 1.2 * L)
            if hide.active { it = hide.intent(for: motor) } else { albumFear.apply(scene, &it, &motor, 0) }   // albumfish
            motor.step(h, intent: it, flow: .zero)
            if hide.active { hide.drive(&motor, h) }
            if let lp = lineup {
                motor.pos = lp; motor.vel = .zero
                motor.yaw = lineupTurn ? 1.1 * sin(Float(simTime) * 0.9) : 0; motor.pitch = 0
            }
            // rock, wood and stems off the body (the fins part the leaves: the plants are pushed below)
            var p = motor.pos, v = motor.vel
            field.resolve(position: &p, velocity: &v, radius: L * 0.22)
            // never through the surface: the nose may just touch it on a gulp, the dorsal never breaks it
            let cap = waterline - topAbove(motor.pitch) + (act == .breathe ? 0.15 : -0.4)
            if p.y > cap { p.y = cap; v.y = min(0, v.y) }
            if let tank = scene?.tank {
                let hw = tank.width / 2 - 0.5 * L
                p.x = max(-hw, min(hw, p.x))
                p.z = max(-tank.depth + 0.45 * L, min(-0.45 * L, p.z))
            }
            if simd_length(crowd) > 1e-4 { p += crowd * min(1, 2 * h) * L * 0.6 }
            motor.pos = p; motor.vel = v
            var bp = motor.pos, bv = motor.vel
            // (along the bent spine to the caudal tip, motion 3's test: the long tail is where it would touch)
            FishAlbumKeepOut.resolveBody(scene, pos: &bp, vel: &bv, forward: motor.forward, L: L, bend: motor.bend + motor.cstart, amp: motor.amp,
                                         pivot: species.pivot, reach: Self.reach * L)
            motor.pos = bp; motor.vel = bv
            FishAlbumKeepOut.track("betta", scene, pos: motor.pos, forward: motor.forward, halfLength: Self.halfLength * L, reach: Self.reach * L, t: simTime)
            stepFins(h)
            if AQMotionLog.on && stepIndex % 30 == 0 {
                AQMotionLog.write(simTime, "betta", String(format: "act %@ speed %.1f yaw %.2f pitch %.2f goal (%.0f %.0f %.0f) album %.1f flare %.2f droop %.2f hide %d",
                                                         act.rawValue, simd_length(motor.vel), motor.yaw, motor.pitch, goal.x, goal.y, goal.z,
                                                         FishAlbumKeepOut.clearanceBody(scene, pos: motor.pos, forward: motor.forward, L: L, bend: motor.bend + motor.cstart, amp: motor.amp, pivot: species.pivot, reach: Self.reach * L),
                                                         flare, droop, hide.active ? 1 : 0), motor.pos)
            }
            simTime += Self.step; stepIndex += 1
        }
        hide.stepMurk(position: motor.pos, scene: scene, dt: Float(simTime - lastMurkT)); lastMurkT = simTime
        shade?.set(hide.murk)
        fishNode.simdPosition = motor.pos
        fishNode.simdOrientation = simd_quatf(angle: motor.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: motor.pitch, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: motor.roll + shimmy, axis: SIMD3(1, 0, 0))
        var u = motor.uniforms
        u.flash = 0                                           // (the shared startle glint: not on this skin)
        if act == .flare { u.fins.z = max(u.fins.z, 1.6) }     // the gill covers flared out
        u.apply(to: geometry, masks: masks)
        finMaterial?.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(lat, sweep, ripple, Self.lagRad))), forKey: "bt_flow")
        finMaterial?.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(flare, droop, rippleAmp, 0))), forKey: "bt_pose")
        society?.schools[species.id] = [FishBody(position: motor.pos, velocity: motor.vel, forward: motor.forward, radius: L * 0.6, threat: 0)]
        scene?.pushPlants(at: motor.pos, radius: L * 0.5, velocity: motor.vel)
    }

    // MARK: look constants
    static let halfLength: Float = 0.45      // capsule half length (nose to caudal tip is 1)
    static let reach: Float = 0.3            // fins above and below the axis
    static let lagRad: Float = 1.6           // the fin edge's delay behind the body wave (rad at a fin length of 0.3)
    static let iridGlow: Float = 0.55
    static let skinLift: Float = 1.42
    static let finBacklit: Float = 0.45

    private func stepFins(_ h: Float) {
        let ts = species.timeScale
        func spring(_ x: inout Float, _ v: inout Float, _ target: Float, hz: Float, zeta: Float) {
            let w = 2 * Float.pi * hz / ts
            v += (w * w * (target - x) - 2 * zeta * w * v) * h
            x += v * h
        }
        let speed = simd_dot(motor.vel, motor.forward) / max(1, L)
        // the edges trail the turn (opposite the turn) and the speed sweeps them back; light damping: they overshoot
        spring(&lat, &latV, max(-0.5, min(0.5, -0.5 * motor.yawRate)), hz: 0.6, zeta: 0.28)
        spring(&sweep, &sweepV, max(0, min(1, speed * 1.2)), hz: 0.45, zeta: 0.35)
        let flaring = act == .flare && (holdFlare || simd_length(goal - motor.pos) < 5)
        let flareT: Float = flaring ? 1 : (act == .rest ? 0.2 : (act == .hover ? 0.6 : 0.5))
        let droopT: Float = act == .rest ? 0.85 : (act == .flare ? 0 : (act == .hover ? 0.35 : 0.2))
        flare += (flareT - flare) * min(1, h * (flaring ? 3 : 0.7))
        droop += (droopT - droop) * min(1, h * 0.6)
        // the ripple: always a slow billow; more when the fish turns, and when it stops (the water it dragged goes on)
        let decel = max(0, prevSpeed - speed) / max(h, 1e-4); prevSpeed = speed
        // (motion 3 round 2, sweep 8 "fins barely stirring": a resting billow of 0.8, was 0.45)
        let ampT = 0.8 + 0.9 * min(1, abs(motor.yawRate) * 0.8) + 0.6 * min(1, decel * 0.6) + 0.3 * min(1, speed)
        rippleAmp += (min(1.8, ampT) - rippleAmp) * min(1, h * 1.5)
        ripple += h * 2 * .pi * (0.55 + 0.25 * speed + 0.15 * flare) / ts
        shimmy = flaring ? 0.1 * sin(Float(simTime) * 9) * flare : shimmy * 0.95
    }

    /// A knock reached it: a C-start away and a dash into cover the couch cannot see, fins clamped (the rest pose).
    private func knocked(_ d: AquariumDisturbance) {
        guard let sc = scene else { return }
        if !hide.active || !hide.arrived(motor.pos, within: L) {
            hide.start(scene: sc, from: motor.pos, band: 4...40, reach: 85, bodyLength: L, at: simTime)
            motor.startle(awayYaw: hide.awayYaw(from: motor.pos), strength: 0.8)
        }
        act = .rest; face = nil; shimmy = 0; gulp = 0
    }

    /// The shared clock says it may come out: cruise again from where it is.
    private func release() {
        hide.end()
        pickCruise()
        actLeft = rng.range(4, 8)
    }

    // MARK: the brain

    /// Away from the other species' bodies that overlap its reach (0 when none): summed unit pushes weighted by overlap.
    private func crowding() -> SIMD3<Float> {
        guard let soc = society else { return .zero }
        var push = SIMD3<Float>.zero
        for (id, bodies) in soc.schools where id != species.id {
            for b in bodies where b.radius >= 3 {   // (the small schoolers weave round it on their own)
                let d = motor.pos - b.position
                let r = simd_length(d), R = b.radius + 0.45 * L
                if r < R && r > 1e-3 { push += d / r * ((R - r) / R) }
            }
        }
        return push
    }

    private func albumClear(_ p: SIMD3<Float>, _ margin: Float) -> Bool { FishAlbumKeepOut.distance(scene, p) > margin }

    /// A cruising goal: along the plant tops or through the upper water, clear of the album, a fair way from here.
    private func pickCruise() {
        act = .cruise; face = nil; actLeft = rng.range(9, 16)
        let halfW = (scene?.tank.width ?? 144) / 2
        let cps = (scene?.plants?.coverPoints ?? []).filter { $0.position.z > -40 && $0.position.y > 15 }
        var best = motor.pos + SIMD3(motor.pos.x > 0 ? -30 : 30, 0, 0), bestScore: Float = -1e9
        for _ in 0..<10 {
            var g: SIMD3<Float>
            if !cps.isEmpty && rng.unit() < 0.55 {
                // over or beside a plant: a little above its top, in front of it
                let c = cps[min(cps.count - 1, Int(rng.unit() * Float(cps.count)))]
                g = SIMD3(c.position.x + rng.range(-6, 6), c.position.y + c.radius * 0.5 + rng.range(2, 8), c.position.z + rng.range(4, 10))
            } else {
                g = SIMD3(rng.range(-halfW + 14, halfW - 14), rng.range(species.depthBand.lowerBound, waterline - 5), rng.range(-34, -10))
            }
            // the upper water: plant tops below it lift the goal (the fifth clip spent half a minute at y 40, in front of
            // the album's upper half, where every way across ran along the card)
            g.y = max(species.depthBand.lowerBound, min(waterline - 5, g.y))
            g.z = max(-30, min(-9, g.z))   // (not behind the album, nor into the back stems: the fourth clip went to z -41)
            g.x = max(-halfW + 12, min(halfW - 12, g.x))
            let travel = simd_length(SIMD2(g.x - motor.pos.x, g.z - motor.pos.z))
            // a fair leg, and the other half of the tank preferred (the first clip kept it to the right half)
            var score = -abs(travel - 50) * 0.5 + 0.25 * abs(g.x - motor.pos.x)
            if !albumClear(g, 14) { score -= 200 }
            // and a leg that does not run into or along the album (the keep-out slid it along the card's top edge
            // for 18 s in the second clip of this package)
            for k in 1...8 { if !albumClear(motor.pos + (g - motor.pos) * (Float(k) / 8), 12) { score -= 60 } }
            if score > bestScore { bestScore = score; best = g }
        }
        goal = best
        lingerFrom = motor.pos; lingerT = 0
    }

    private func think(_ dt: Float) {
        if holdFlare { act = .flare; face = motor.pos + SIMD3(cos(motor.yaw), 0, -sin(motor.yaw)) * 10; if lineup == nil { goal = motor.pos }; return }
        if lineup != nil { act = .hover; return }
        if path.count >= 2 {
            act = .cruise; face = nil
            if simd_length(path[pathLeg] - motor.pos) < 4 { pathLeg = (pathLeg + 1) % path.count }
            goal = path[pathLeg]
            return
        }
        actLeft -= dt
        nextAir -= dt
        let halfW = (scene?.tank.width ?? 144) / 2
        // watchdog: anywhere but a hover, a rest or a gulp, it does not stay put for long (sweep 6: it sat at the top of
        // the album card for half a minute), and it does not hang about near the album
        if simd_length(motor.pos - lingerFrom) > 6 { lingerFrom = motor.pos; lingerT = 0 } else { lingerT += dt }
        // (by the bent body's clearance: the centre's distance stayed over 8 cm while the fins slid along the card)
        let clear = FishAlbumKeepOut.clearanceBody(scene, pos: motor.pos, forward: motor.forward, L: L, bend: motor.bend, amp: motor.amp,
                                                   pivot: species.pivot, reach: Self.reach * L)
        nearAlbumT = clear > 6 ? 0 : nearAlbumT + dt
        if (act == .cruise || act == .flare || act == .hover) && (lingerT > 7 || nearAlbumT > 2.5) { nearAlbumT = 0; pickCruise(); return }
        if act == .breathe {
            if gulp > 0 {
                gulp -= dt
                if gulp <= 0 {
                    // away down at an angle, back into the plants or the upper water
                    pickCruise(); goal.y = min(goal.y, waterline - 12); actLeft = rng.range(6, 10)
                }
            } else {
                let nose = motor.pos.y + topAbove(motor.pitch)
                if nose > waterline - 0.6 { gulp = 0.5 }
                else if actLeft < 0 { pickCruise() }   // (could not get up there: try later)
                goal = SIMD3(motor.pos.x + motor.forward.x * 2, waterline - 1, motor.pos.z + motor.forward.z * 2)
            }
            return
        }
        if act == .cruise && simd_length(goal - motor.pos) < 3 && actLeft > 2 { actLeft = min(actLeft, 1.5) }
        if actLeft > 0 { return }
        if nextAir < 0 && albumClear(motor.pos + SIMD3(0, 12, 0), 8) {
            act = .breathe; actLeft = 12; gulp = 0; face = nil; nextAir = rng.range(45, 90)
            goal = SIMD3(motor.pos.x, waterline - 1, motor.pos.z)
            return
        }
        let r = rng.unit()
        switch act {
        case .cruise:
            if r < 0.4 && albumClear(motor.pos, 12) {
                // hover on the fanning pectorals, looking about
                act = .hover; actLeft = rng.range(3, 6)
                goal = motor.pos + SIMD3(rng.range(-2, 2), rng.range(-1, 1), rng.range(-2, 2))
                face = motor.pos + SIMD3(cos(motor.yaw + rng.range(-1.2, 1.2)), 0, -sin(motor.yaw + rng.range(-1.2, 1.2))) * 10
            } else if r < 0.58 {
                // a flare at its reflection in the nearer side glass (it swims there first, then spreads everything)
                let side: Float = motor.pos.x > 0 ? 1 : -1
                face = SIMD3(side * halfW, motor.pos.y, motor.pos.z)
                goal = SIMD3(side * (halfW - 1.6 * L), motor.pos.y, motor.pos.z)
                if albumClear(goal, 10) { act = .flare; actLeft = rng.range(5, 8) } else { pickCruise() }
            } else if r < 0.68, case let leaves = (scene?.plants?.coverPoints ?? []).filter({ $0.position.z > -40 && $0.position.y > 38 }), !leaves.isEmpty {
                let leaf = leaves[min(leaves.count - 1, Int(rng.unit() * Float(leaves.count)))]
                // a rest on a leaf near the plant tops, fins hanging
                act = .rest; actLeft = rng.range(6, 10); face = nil
                goal = SIMD3(leaf.position.x, leaf.position.y + leaf.radius * 0.4, leaf.position.z + 5)
                if !albumClear(goal, 12) { pickCruise() }
            } else {
                pickCruise()
            }
        default:
            pickCruise()
        }
    }

    public var positions: [SIMD3<Float>] { [motor.pos] }
    public var centroid: SIMD3<Float> { motor.pos }

    // MARK: the fins' roots

    /// The template geometry with one more source: per vertex colour (distance from the fin's root on the body outline,
    /// the root's s, the root's height, code). Body vertices carry (0, 0, 0, -1): no cloth.
    static func withFinRoots(_ g0: SCNGeometry, outline o: FishOutline, finElement: Int?) -> SCNGeometry {
        guard let vs = g0.sources(for: .vertex).first, let ts = g0.sources(for: .texcoord).first else { return g0 }
        func read3(_ s: SCNGeometrySource, _ i: Int) -> SIMD3<Float> {
            s.data.withUnsafeBytes { raw -> SIMD3<Float> in
                let b = s.dataOffset + i * s.dataStride
                return SIMD3(raw.load(fromByteOffset: b, as: Float.self), raw.load(fromByteOffset: b + 4, as: Float.self),
                             raw.load(fromByteOffset: b + 8, as: Float.self))
            }
        }
        func readU(_ s: SCNGeometrySource, _ i: Int) -> Float {
            s.data.withUnsafeBytes { raw in raw.load(fromByteOffset: s.dataOffset + i * s.dataStride, as: Float.self) }
        }
        let nv = vs.vectorCount
        var col = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, -1), count: nv)
        let bf = o.bodyFrac
        // root curves in (s, y): dorsal and anal along the outline, the caudal across the tail base, the pelvics under the throat
        var roots: [(SIMD2<Float>, Float)] = []
        for i in 0...64 {
            let t = Float(i) / 64
            let sd = 0.36 + (bf - 0.36) * t; roots.append((SIMD2(sd, o.top(sd)), 0))
            let sa = 0.24 + (bf - 0.24) * t; roots.append((SIMD2(sa, -o.bottom(sa)), 1))
            let yc = -o.bottom(bf) + (o.top(bf) + o.bottom(bf)) * t; roots.append((SIMD2(bf, yc), 2))
            if i <= 16 { let sp = 0.15 + 0.07 * Float(i) / 16; roots.append((SIMD2(sp, -o.bottom(sp)), 3)) }
        }
        if let fi = finElement, fi < g0.elements.count {
            let e = g0.elements[fi]
            var verts = Set<Int>()
            e.data.withUnsafeBytes { raw in
                for k in 0..<(e.primitiveCount * 3) {
                    let v = e.bytesPerIndex == 4 ? Int(raw.load(fromByteOffset: k * 4, as: UInt32.self)) : Int(raw.load(fromByteOffset: k * 2, as: UInt16.self))
                    verts.insert(v)
                }
            }
            for v in verts where v < nv && readU(ts, v) < 1.5 {
                let p = read3(vs, v)
                let q = SIMD2(0.5 - p.x, p.y)
                var best: Float = 1e9, bp = SIMD2<Float>(0, 0), code: Float = 0
                for (r, c) in roots {
                    let d = simd_length_squared(q - r)
                    if d < best { best = d; bp = r; code = c }
                }
                col[v] = SIMD4(sqrt(best), bp.x, bp.y, code)
            }
        }
        let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: nv, usesFloatComponents: true, componentsPerVector: 4,
                                   bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        let g = SCNGeometry(sources: g0.sources + [cs], elements: g0.elements)
        g.materials = g0.materials
        g.name = g0.name
        return g
    }

    // MARK: shaders

    /// The fins' geometry modifier: the shared one (spine arc and travelling wave) with the betta's cloth in place of
    /// the median-fin pose; the pectorals (u + 2) keep the shared pectoral pose.
    static func finGeometry(_ c: FishShaderConstants) -> String {
        func f(_ v: Float) -> String { String(format: "%.5f", v) }
        let pec = FishSwimShader.preBlock(c, part: .pectoral)
        let cloth = """
        {
            float4 fd = _geometry.color;
            float r = fd.x;
            if (fd.w > -0.5 && r > 1e-4) {
                float flare = bt_pose.x, droop = bt_pose.y, amp = bt_pose.z;
                float2 R = float2(0.5 - fd.y, fd.z);
                float2 dd = p.xy - R;
                float rn = clamp(r / 0.3, 0.0, 1.6);
                bool caudal = fd.w > 1.5 && fd.w < 2.5;
                // flare spreads the fins away from the body; droop folds them back and lets them hang
                float spread = mix(0.8, 1.06, flare);
                if (caudal) { dd.y *= spread; dd.x *= mix(0.94, 1.0, flare); }
                else { dd.y *= spread; }
                dd.y -= droop * 0.32 * r * rn;
                dd.x -= (droop * 0.12 + bt_flow.y * 0.22) * r * rn;
                p.xy = R + dd;
                float2 dir = dd / max(length(dd), 1e-4);
                // the edge lags the body: the body's own wave as it was a little earlier, the delay growing with r
                float s1 = 0.5 - p.x;
                float A = fs_wave.y, k = fs_wave.z, e0 = \(f(c.e0));
                float env = e0 + (1.0 - e0) * s1 * s1;
                float a0 = k * s1 - fs_wave.x - fs_wave.w * smoothstep(\(f(c.bodyFrac - 0.08)), 1.0, s1);
                float lagd = bt_flow.w * rn * (1.15 - 0.4 * flare);
                float dz = A * env * (sin(a0 + lagd) - sin(a0));
                // the turn trails the edges, and a ripple travels out from the root to the free edge (a second, finer
                // one makes the rim billow); a flared fin is stiffer
                float soft = (1.0 - 0.45 * flare) * rn * rn;
                dz += bt_flow.x * soft * 0.11;
                float ph = bt_flow.z - r * 24.0 + fd.y * 9.0;
                float rip = sin(ph) * 0.016 + sin(bt_flow.z * 1.63 - r * 55.0 + fd.y * 21.0) * 0.005;
                dz += rip * amp * rn * (1.0 - 0.3 * flare);
                // the slope of the ripple tilts the membrane, so it shades as it waves
                float g = (cos(ph) * -24.0 * 0.016) * amp * rn * (1.0 - 0.3 * flare);
                float sg = n.z >= 0.0 ? 1.0 : -1.0;
                n = normalize(n + float3(-g * dir.x, -g * dir.y, 0.0) * sg * 0.6);
                p.z += dz;
                p.y += sin(bt_flow.z * 0.7 - r * 14.0 + fd.y * 5.0) * 0.004 * amp * rn;
                // motion 3 round 2: a slow wave in the fin's own plane, travelling out to the free edge and along it, so the
                // veil billows seen side-on too (the ripple above moves it sideways, toward the camera, where it hardly shows)
                float2 tn = float2(-dir.y, dir.x);
                float wv = sin(bt_flow.z * 0.8 - r * 16.0 + fd.y * 7.0);
                p.xy += (tn * wv * 0.026 + dir * sin(bt_flow.z * 0.6 - r * 11.0 + fd.y * 4.0) * 0.012) * amp * rn * rn * (1.0 - 0.4 * flare);
            }
        }
        """
        let merged = "if (_geometry.texcoords[0].x > 1.5) {\n" + pec + "\n} else {\n" + cloth + "\n}"
        var src = FishSwimShader.geometry(c, part: .medianFin, tangent: false, preOverride: merged)
        src = src.replacingOccurrences(of: "#pragma arguments\n", with: "#pragma arguments\nfloat4 bt_flow;\nfloat4 bt_pose;\n")
        return src + "\n_geometry.color = float4(1.0);\n"
    }

    /// The body: the bake's royal blue and maroon, with a structural-colour lobe on the blue scales (royal blue face on,
    /// turquoise toward grazing) and a little of it as light of its own, so the dark iridescent flank keeps its colour
    /// in the shade instead of going black; the red head and the eye are left as baked.
    static let skinSurface = """
    #pragma arguments
    float bt_irid;
    float bt_lift;

    #pragma body
    float3 c = _surface.diffuse.rgb;
    float mx = max(c.r, max(c.g, c.b));
    float blue = clamp((c.b - max(c.r, c.g)) / max(mx, 0.02) * 1.6 - 0.25, 0.0, 1.0);
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float ndv = clamp(dot(N, V), 0.0, 1.0);
    float3 irid = mix(float3(0.08, 0.62, 0.80), float3(0.10, 0.22, 1.0), smoothstep(0.1, 0.8, ndv));
    float l = dot(c, float3(0.3, 0.59, 0.11));
    _surface.diffuse.rgb = mix(c, irid * max(l, 0.03) * 2.0, blue * (0.3 - 0.1 * (1.0 - ndv))) * bt_lift;
    _surface.emission.rgb += irid * blue * bt_irid * (0.35 + 0.65 * (1.0 - ndv)) * smoothstep(0.015, 0.15, l) * 0.35 * (0.6 + 0.4 * ndv);   // (a softer turquoise edge-on: it glowed pale at three-quarter views)
    _surface.metalness = mix(_surface.metalness, 0.18, blue);
    _surface.roughness = mix(_surface.roughness, 0.34, blue);
    """
}
