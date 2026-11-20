import Foundation
import SceneKit
import simd

// Overnight (worker "heroes"): the arowana, Bright Water's hero fish. A silver-gold arowana (Osteoglossum /
// Scleropages type), 46 cm at the cast's 1.3x: long, laterally compressed, armoured in very large mirror scales in
// clear rows edged with pink, a big upturned jaw with two chin barbels, long dorsal and anal fins set far back and a
// small rounded tail. Mesh, rig and textures from `scripts/aquarium/gen_heroes.py` (built in code); one skinned
// geometry (17 bones, two draws: skin and fins) and two moving eyes.
//
// Mechanics. The head swims a path; the body follows the head's own trail (the path, sampled every step), so a turn
// is a deep whole-body bend through the curve the head took and nothing cuts a corner; a travelling wave runs down
// the rear half on top of it (subcarangiform: the head nearly still, the amplitude grows over the last half, the
// beat rate with speed). The dorsal, anal and tail fins ride the rear bones as one paddle; the long pectorals scull
// slowly when it hovers and fold back when it hurries; the jaw breathes; the barbels trail and lag behind turns.
//
// Life. It patrols just under the surface in long passes from end to end, turning at the glass with a deep bend,
// now and then noses up to the surface (the jaw opens, a ring on the water) and glides back down. A startle (the
// album, the net, a knock, a fish coming fast) makes it bolt a few body lengths, then it settles back into its patrol.
//
// Never through anything: the head steers by sampling clearance along a fan of headings (hardscape SDF, the glass,
// the surface for the dorsal fin, the bed, the album, the net, the other animals' boxes and the big fish), the body
// only goes where the head went, and the head is put through `CritterWorld.resolve` every step. Fixed 30 Hz steps
// from t = 0, seeded; a seek backwards rebuilds the state.

public final class AquariumArowana: AquariumAnimals, AquariumCritterFollow, AquariumCritterSocial {
    public let node = SCNNode()
    let world: CritterWorld
    /// Size factor against the generated life-size mesh (46 cm at the cast's 1.3x).
    let k: Float
    /// Body length now, cm.
    let L: Float
    let seed: UInt64
    var rng: AquariumRandom
    public var log = ProcessInfo.processInfo.environment["AQ_AROWANA_LOG"] != nil
    public private(set) var triangleCount = 0
    public var critterSociety: FishSociety? { get { world.society } set { world.society = newValue } }

    // rig
    let root = SCNNode()
    let model = SCNNode()
    var bones: [SCNNode] = []
    var bindFrames: [simd_float3x3] = []
    var pivots: [SIMD3<Float>] = []
    var bindJoints: [SIMD3<Float>] = []       // 13, snout first (life cm)
    var arc: [Float] = []                      // distance of each joint behind the snout along the bind spine (life cm)
    var jointS: [Float] = []
    let NB = 12
    var jawBone = -1, pecR = -1, pecL = -1, barbR = -1, barbL = -1
    var eyes: [(eye: CritterEye, centre: SIMD3<Float>, side: Float)] = []
    let halfHeight: Float, halfWidth: Float, topAbove: Float
    let skinMaterial: SCNMaterial
    let finMaterial: SCNMaterial

    // state
    enum Mode: String { case cruise, surface, bolt }
    var mode = Mode.cruise
    var modeT: Float = 0
    var head = SIMD3<Float>.zero
    var heading: Float = 0
    var pitch: Float = 0
    var speed: Float = 0
    var yawRate: Float = 0
    var trail: [SIMD3<Float>] = []
    var goal = SIMD3<Float>.zero
    var passSide: Float = 1
    var wavePhase: Float = 0
    var pecPhase: Float = 0
    var gape: Float = 0, breath: Float = 0
    var barbLag = SIMD2<Float>.zero
    var nextSurface: Double = 30
    var lastDisturb: Double = -1
    var boltDir = SIMD3<Float>(1, 0, 0)
    var simTime: Double = 0
    var lastJoints: [SIMD3<Float>] = []
    var eyeTimer: Float = 0
    var eyeWant: [SIMD3<Float>] = [SIMD3(0.4, -0.1, 1), SIMD3(0.4, -0.1, -1)]

    init?(scene: AquariumScene, scale: Float, seed: UInt64, world: CritterWorld) {
        guard let a = HeroAsset.load("arowana"), let body = a.part("body"),
              let jp = a.rig["jointPositions"] as? [[Double]], jp.count == 13 else { return nil }
        self.world = world
        self.seed = seed
        k = scale / 1.3
        L = (a.num("length") ?? 46) * k
        halfHeight = (a.num("halfHeight") ?? 4.6) * k
        halfWidth = (a.num("halfWidth") ?? 2.2) * k
        topAbove = (a.num("topAboveAxis") ?? 6) * k
        rng = scene.random.fork("arowana.\(seed)")
        node.name = "arowana"
        bindJoints = jp.map { SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) }
        arc = [0]
        for i in 1..<bindJoints.count { arc.append(arc[i - 1] + simd_distance(bindJoints[i], bindJoints[i - 1])) }
        jointS = (a.rig["joints"] as? [Double])?.map { Float($0) } ?? []

        // materials
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = a.image("albedo.jpg")
        m.normal.contents = a.image("normal.png")
        m.roughness.contents = a.image("rough.png")
        m.metalness.contents = a.image("metal.png")
        for p in [m.diffuse, m.normal, m.roughness, m.metalness] { p.wrapS = .clamp; p.wrapT = .clamp; p.mipFilter = .linear }
        m.normal.intensity = 1
        scene.medium.apply(to: m, extra: [.surface: HeroShaders.armourSurface])
        m.setValue(NSNumber(value: 1.1), forKey: "fs_sheen")
        skinMaterial = m
        let f = SCNMaterial()
        f.lightingModel = .physicallyBased
        f.diffuse.contents = a.image("fins.png")
        f.diffuse.wrapS = .clamp; f.diffuse.wrapT = .clamp; f.diffuse.mipFilter = .linear
        f.roughness.contents = NSNumber(value: 0.42)
        f.metalness.contents = NSNumber(value: 0)
        f.blendMode = .alpha
        f.transparencyMode = .aOne
        f.writesToDepthBuffer = true   // else the depth of field blurs the fins with the background behind them
        f.isDoubleSided = false
        scene.medium.apply(to: f, extra: [.surface: HeroShaders.finSurface])
        f.setValue(NSNumber(value: 1.0), forKey: "fs_backlit")
        finMaterial = f

        let built = a.skinned(body, skin: m, fin: f, name: "arowana")
        built.node.castsShadow = true
        model.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        bones = built.bones
        let bl = a.bones
        bindFrames = bl.map { $0.frame }
        pivots = bl.map { $0.pivot }
        func idx(_ n: String) -> Int { bl.firstIndex { $0.name == n } ?? -1 }
        jawBone = idx("jaw"); pecR = idx("pecR"); pecL = idx("pecL"); barbR = idx("barbR"); barbL = idx("barbL")
        triangleCount = (body.skin.count + body.fin.count) / 3

        // eyes: gold irises, big pupils
        if let e = a.rig["eyes"] as? [String: Any], let r = HeroAsset.vec(e["right"]), let rad = (e["radius"] as? Double).map({ Float($0) }) {
            let em = CritterEye.material(iris: SIMD3(0.20, 0.15, 0.08), ring: SIMD3(0.80, 0.66, 0.38), pupil: 0.62, glossy: 0.05)   // a big dark eye in a gold ring
            scene.medium.apply(to: em)
            for side: Float in [1, -1] {
                let ce = CritterEye(radius: rad, material: em, segments: 24)
                let c = SIMD3(r.x, r.y, r.z * side)
                model.addChildNode(ce.node)
                eyes.append((ce, c, side))
                triangleCount += 24 * 24
            }
        }
        model.simdScale = SIMD3(repeating: k)
        root.addChildNode(model)
        node.addChildNode(root)
        reset()
    }

    // MARK: - Simulation

    var waterline: Float { world.waterline }
    /// The patrol band (the head's height): just under the surface, the dorsal fin below the meniscus.
    var bandTop: Float { waterline - topAbove - 1.2 }
    var bandLow: Float { max(waterline - topAbove - 12 * k, waterline * 0.6) }

    func reset() {
        rng = (world.scene?.random ?? AquariumRandom(seed: seed)).fork("arowana.\(seed)")
        simTime = 0
        passSide = rng.unit() < 0.5 ? 1 : -1
        // start mid-tank, heading along the glass, in free water
        var start = SIMD3<Float>(-passSide * 20, (bandTop + bandLow) / 2, -26)
        for _ in 0..<40 {
            let p = SIMD3<Float>(rng.range(-30, 30), rng.range(bandLow, bandTop), rng.range(-36, -18))
            if clearance(p, surfaceOK: false) > 3 && clearance(p - SIMD3(passSide, 0, 0) * L, surfaceOK: false) > 3 { start = p; break }
        }
        head = start
        heading = passSide > 0 ? 0 : .pi
        pitch = 0; speed = 0.22 * L; yawRate = 0
        let back = SIMD3<Float>(-cos(heading), 0, sin(heading))
        trail = (0...12).reversed().map { head + back * (Float($0) / 12 * arc.last! * k * 1.2) }
        goal = nextGoal()
        mode = .cruise; modeT = 0
        wavePhase = 0; pecPhase = 0; gape = 0; breath = 0; barbLag = .zero
        nextSurface = ProcessInfo.processInfo.environment["AQ_AROWANA_SURFACE"].flatMap(Double.init) ?? Double(rng.range(18, 45))   // look development: force the first nosing-up
        lastDisturb = -1
        lastJoints = bodyJoints()
    }

    func nextGoal() -> SIMD3<Float> {
        passSide = -passSide
        let x = passSide * (72 - 0.30 * L - 7)
        return SIMD3(x, rng.range(bandLow, bandTop), rng.range(-40, -14))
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
        let J = bodyJoints()
        lastJoints = J
        pose(J)
        // a soft solid for everyone else: three boxes along the body
        let vel = forward * speed
        for (a, b) in [(0, 3), (3, 7), (7, 11)] {
            let c = (J[a] + J[b]) * 0.5
            let d = J[a] - J[b]
            let yaw = atan2(-d.z, d.x)
            world.publish(center: c, half: SIMD3(simd_length(d) * 0.5 + 1, halfHeight * 1.15, halfWidth + 1.2),
                          orientation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)), velocity: vel)
        }
        world.scene?.pushPlants(at: J[3], radius: halfHeight * 1.6, velocity: vel)
        world.scene?.pushPlants(at: J[8], radius: halfHeight * 1.4, velocity: vel)
        if let sc = world.scene { HeroCam.follow("arowana", scene: sc, point: J[4], h: Float(max(context.dt, 1.0 / 60))) }
    }

    var forward: SIMD3<Float> { SIMD3(cos(heading) * cos(pitch), sin(pitch), -sin(heading) * cos(pitch)) }

    func say(_ s: String) { if log { print(String(format: "arowana %.1f: ", simTime) + s) } }

    /// Free room round a point for the body (cm; negative inside something). `surfaceOK` lets the snout reach the
    /// meniscus (nosing up).
    func clearance(_ p: SIMD3<Float>, surfaceOK: Bool, solids: [AquariumMovingObstacle] = []) -> Float {
        var c = world.sdf(p) - (halfHeight * 0.8 + 1.5)
        c = min(c, 72 - abs(p.x) - (halfWidth + 3))
        c = min(c, -p.z - (halfWidth + 3), p.z + 55 - (halfWidth + 3))
        c = min(c, (surfaceOK ? waterline - 0.8 : waterline - topAbove - 0.6) - p.y)
        c = min(c, p.y - world.sand(p.x, p.z) - (halfHeight * 1.4 + 2))
        for o in solids { c = min(c, o.distance(to: p) - (halfHeight + 1.5)) }
        if let s = world.society {
            for b in s.big where b.radius > 3 {
                c = min(c, simd_distance(b.position, p) - (b.radius + halfHeight + 2))
            }
        }
        if let sc = world.scene {
            for st in sc.stemObstacles where p.y < st.base.y + st.height {
                let d = simd_length(SIMD2(p.x - st.base.x, p.z - st.base.z)) - st.radius - halfWidth - 1
                c = min(c, d + st.softness * 2)
            }
        }
        return c
    }

    func step(_ ctx: AquariumContext, h: Float) {
        let now = simTime
        modeT += h
        let solids = world.movingSolids()

        // ---- startles: the album, the net, a knock, something coming fast
        let th = world.threat(at: head, reach: 34 * k, fishReach: 3 * k, disturbances: ctx.disturbances, now: now, fishMin: 6)
        var knocked = false
        for d in ctx.disturbances where d.time > lastDisturb && d.time <= now && (d.glassTap != nil || d.strength > 0.6) {
            lastDisturb = d.time
            if d.glassTap != nil || simd_distance(d.position, head) < 60 * k { knocked = true; boltDir = head - d.position }
        }
        if (th.level > 0.55 || knocked) && mode != .bolt {
            if !knocked { boltDir = head - th.from }
            boltDir.y = 0
            if simd_length(boltDir) < 1e-3 { boltDir = forward }
            boltDir = simd_normalize(boltDir)
            mode = .bolt; modeT = 0
            say("bolt")
        }

        // ---- what it wants
        var desired = goal - head
        var wantSpeed: Float = 0.24 * L
        var surfaceOK = false
        switch mode {
        case .cruise:
            if simd_length(SIMD2(desired.x, desired.z)) < 0.22 * L || abs(head.x) > 72 - 0.3 * L - 4 && head.x * passSide > 0 {
                goal = nextGoal(); desired = goal - head
                say("turn for the other end")
            }
            // a long pass is slow; the turn slower still
            wantSpeed = (0.22 + 0.05 * sin(Float(now) * 0.07 + Float(seed % 7))) * L
            if now > nextSurface && abs(head.x) < 34 && abs(critterAngle(atan2(-desired.z, desired.x), heading)) < 0.5 {
                mode = .surface; modeT = 0
                say("nose to the surface")
            }
        case .surface:
            surfaceOK = true
            // up at a shallow angle, the snout to the meniscus, a look, a gape, down again
            let up = modeT < 2.6
            desired = SIMD3(cos(heading), 0, -sin(heading)) * L * 0.6
            desired.y = up ? (waterline - 0.7 - head.y) * 2.2 : ((bandTop + bandLow) / 2 - head.y) * 1.2
            wantSpeed = 0.17 * L
            if up && head.y > waterline - 1.6 && gape < 0.2 {
                gape = 0.85
                world.scene?.splashes.append(AquariumSplash(x: head.x, z: head.z, strength: 0.06, entering: false))
            }
            if modeT > 6 { mode = .cruise; modeT = 0; nextSurface = now + Double(rng.range(28, 70)) }
        case .bolt:
            desired = boltDir * L + SIMD3(0, ((bandTop + bandLow) / 2 - 3 - head.y), 0)
            wantSpeed = (modeT < 1.4 ? 1.25 : 0.5) * L
            if modeT > 3.2 {
                mode = .cruise; modeT = 0
                if goal.x * boltDir.x < 0 { goal = nextGoal() }
            }
        }

        // ---- steer: the clearest heading near the wanted one (a fan of yaw x pitch, sampled ahead)
        if simd_length(desired) < 1e-3 { desired = forward }
        let want = simd_normalize(desired)
        let wantYaw = atan2(-want.z, want.x)
        let wantPitch = asin(max(-0.6, min(0.6, want.y)))
        var bestScore: Float = -1e9
        var bestYaw = heading, bestPitch = pitch
        let reach: [Float] = [0.12, 0.3, 0.55, 0.85].map { $0 * L * (0.8 + min(1.2, speed / (0.25 * L)) * 0.25) }
        for dyi in -10...10 {
            let yaw = heading + Float(dyi) * 0.16
            for pt: Float in [-0.22, 0, 0.22] {
                let pch = max(-0.45, min(surfaceOK ? 0.55 : 0.3, wantPitch * 0.6 + pt))
                let d = SIMD3<Float>(cos(yaw) * cos(pch), sin(pch), -sin(yaw) * cos(pch))
                var minC: Float = 1e3
                for r in reach {
                    let q = head + d * r
                    minC = min(minC, clearance(q, surfaceOK: surfaceOK && r < 0.3 * L, solids: solids))
                    if minC < -4 { break }
                }
                let align = cos(critterAngle(wantYaw, yaw)) + 0.5 * cos(wantPitch - pch)
                var score = align + min(minC, 8) / 8 * 0.7 - abs(Float(dyi)) * 0.025
                if minC < 0 { score = -10 + minC * 0.2 }
                if score > bestScore { bestScore = score; bestYaw = yaw; bestPitch = pch }
            }
        }
        // turn: the rate a long fish can bend (a radius of about 0.3 L at speed), never on the spot
        let err = critterAngle(bestYaw, heading)
        let maxRate = max(0.35, speed / (0.30 * L)) * (mode == .bolt ? 1.6 : 1)
        let wantRate = max(-maxRate, min(maxRate, err * 1.6))
        yawRate += (wantRate - yawRate) * min(1, h * 3)
        heading += yawRate * h
        pitch += (bestPitch - pitch) * min(1, h * (mode == .surface ? 1.2 : 0.8))
        // it slows into a turn
        wantSpeed *= 1 - 0.45 * min(1, abs(err) / 1.6)
        if bestScore < -5 { wantSpeed = 0.12 * L }   // boxed in: creep while the head swings out
        speed += (wantSpeed - speed) * min(1, h * (mode == .bolt ? 3.5 : 0.7))
        speed = max(speed, 0.08 * L)

        // ---- move the head; it never goes into anything
        var p = head + forward * speed * h
        p = world.resolve(p, radius: halfWidth + 0.5, solids: solids)
        let ceiling = surfaceOK ? waterline - 0.6 : bandTop + 1.5
        if p.y > ceiling { p.y = max(ceiling, min(p.y, head.y - 2.5 * h)) }   // back under the band gently, never a jump
        p.y = min(p.y, waterline - 0.6)
        p.y = max(p.y, world.sand(p.x, p.z) + halfHeight * 1.4 + 1)
        head = p
        if let last = trail.last, simd_distance(last, head) > 0.35 { trail.append(head) } else { trail[trail.count - 1] = head }
        // keep about one and a half body lengths of trail
        var total: Float = 0
        var cut = 0
        for i in stride(from: trail.count - 1, to: 0, by: -1) {
            total += simd_distance(trail[i], trail[i - 1])
            if total > arc.last! * k * 1.5 { cut = i - 1; break }
        }
        if cut > 0 { trail.removeFirst(cut) }

        // ---- the swimming clock and the small life
        let beatHz = 0.42 + 1.15 * speed / L
        wavePhase += 2 * .pi * beatHz * h
        pecPhase += 2 * .pi * (0.5 + 0.4 * (1 - min(1, speed / (0.4 * L)))) * h
        breath += 2 * .pi * 0.75 * h
        gape = max(0, gape - h * 0.6)
        // barbels lag behind turns and stream back with speed
        let lagWant = SIMD2<Float>(-yawRate * 0.35, -min(1, speed / L) * 0.25 - pitch * 0.4)
        barbLag += (lagWant - barbLag) * min(1, h * 2.2)
        // eyes: slow saccades, lateral and a little down, glancing at a threat
        eyeTimer -= h
        if eyeTimer <= 0 {
            eyeTimer = rng.range(0.8, 2.6)
            for i in 0..<2 {
                let s: Float = i == 0 ? 1 : -1
                eyeWant[i] = SIMD3(rng.range(0.1, 0.8), rng.range(-0.5, 0.25), s)
            }
        }
    }

    /// The 13 joints in the tank: the snout, then points behind it along the head's trail at the bind spacing.
    func bodyJoints() -> [SIMD3<Float>] {
        var out = [SIMD3<Float>]()
        out.reserveCapacity(13)
        var i = trail.count - 1
        var acc: Float = 0
        var segStart = trail[i]
        for j in 0..<13 {
            let want = arc[j] * k
            while i > 0 && acc + simd_distance(segStart, trail[i - 1]) < want {
                acc += simd_distance(segStart, trail[i - 1])
                segStart = trail[i - 1]
                i -= 1
            }
            if i > 0 {
                let seg = trail[i - 1] - segStart
                let l = simd_length(seg)
                out.append(segStart + (l > 1e-5 ? seg / l : SIMD3(-1, 0, 0)) * (want - acc))
            } else {
                // past the end of the trail: straight on from the last segment
                let dir = trail.count > 1 ? simd_normalize(trail[0] - trail[1] + SIMD3(1e-6, 0, 0)) : -forward
                out.append(trail[0] + dir * (want - acc))
            }
        }
        return out
    }

    // MARK: - Pose

    func pose(_ trailJoints: [SIMD3<Float>]) {
        // the travelling wave across the trail, growing over the rear half (head nearly still)
        let amp = L * (0.030 + 0.045 * min(1, speed / (0.6 * L)))
        let lambda: Float = 0.95
        var J = trailJoints
        for i in 0..<13 {
            let s = jointS.count == 13 ? jointS[i] : Float(i) / 12
            let a = i == 0 ? 0 : (i < 12 ? i : 11)
            let t = simd_normalize(trailJoints[max(0, a - 1)] - trailJoints[min(12, a + 1)] + SIMD3(1e-6, 0, 0))
            var side = SIMD3<Float>(-t.z, 0, t.x)
            if simd_length(side) < 1e-4 { side = SIMD3(0, 0, 1) }
            side = simd_normalize(side)
            let env = 0.06 + 0.94 * pow(critterSmooth((s - 0.25) / 0.75), 1.5)
            J[i] += side * (sin(wavePhase - 2 * .pi * s / lambda) * amp * env)
        }
        // the root: at the snout, along the trunk (joints 1 to 4), banked into the turn
        let d = J[1] - J[4]
        let yaw = atan2(-d.z, d.x)
        let pch = atan2(d.y, max(1e-3, simd_length(SIMD2(d.x, d.z))))
        let bank = max(-0.35, min(0.35, yawRate * 0.30))
        let rot = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pch, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: -bank, axis: SIMD3(1, 0, 0))
        let rootP = J[0] - rot.act(bindJoints[0] * k)
        root.simdPosition = rootP
        root.simdOrientation = rot
        let inv = rot.inverse
        func toModel(_ p: SIMD3<Float>) -> SIMD3<Float> { inv.act(p - rootP) / k }
        let upM = inv.act(rot.act(SIMD3(0, 1, 0)))   // the body's own up (banked) in model space is +y
        var M = [simd_float4x4](repeating: matrix_identity_float4x4, count: bones.count)
        for i in 0..<NB {
            let a = toModel(J[i]), b = toModel(J[i + 1])
            let m = creatureBoneTransform(pivot: a, bind: bindFrames[i], now: creatureFrame(b - a, upM))
            bones[i].simdTransform = m
            M[i] = m
        }
        func carry(_ bi: Int, _ p: SIMD3<Float>) -> SIMD3<Float> {
            let q = M[bi] * SIMD4(p - pivots[bi], 1); return SIMD3(q.x, q.y, q.z)
        }
        func carryR(_ bi: Int) -> simd_float3x3 {
            simd_float3x3(SIMD3(M[bi].columns.0.x, M[bi].columns.0.y, M[bi].columns.0.z), SIMD3(M[bi].columns.1.x, M[bi].columns.1.y, M[bi].columns.1.z),
                          SIMD3(M[bi].columns.2.x, M[bi].columns.2.y, M[bi].columns.2.z)) * bindFrames[bi].transpose
        }
        // jaw: breathing (a few degrees) and the gape at the surface; rides the head
        if jawBone >= 0 {
            let open = 0.035 * (0.5 + 0.5 * sin(breath)) + 0.24 * gape * gape
            let R1 = carryR(1)
            let q = simd_quatf(angle: -open, axis: SIMD3(0, 0, 1))
            let fr = bindFrames[jawBone]
            let dir = R1 * q.act(fr.columns.0), up = R1 * q.act(fr.columns.1)
            let mj = creatureBoneTransform(pivot: carry(1, pivots[jawBone]), bind: fr, now: creatureFrame(dir, up))
            bones[jawBone].simdTransform = mj
            M[jawBone] = mj
            // barbels: on the jaw tip, trailing and lagging
            for (bi, sgn) in [(barbR, Float(1)), (barbL, Float(-1))] where bi >= 0 {
                let Rj = carryR(jawBone)
                let tm = Float(simTime)
                let swing = simd_quatf(angle: barbLag.x + 0.10 * sin(tm * 1.3 + sgn * 1.7), axis: SIMD3(0, 1, 0))
                    * simd_quatf(angle: barbLag.y + 0.06 * sin(tm * 0.9 + sgn), axis: SIMD3(0, 0, 1))
                let fb = bindFrames[bi]
                let mb = creatureBoneTransform(pivot: carry(jawBone, pivots[bi]), bind: fb, now: creatureFrame(Rj * swing.act(fb.columns.0), Rj * swing.act(fb.columns.1)))
                bones[bi].simdTransform = mb
            }
        }
        // pectorals: slow sculling when it hovers, folded back along the body when it hurries
        let hurry = min(1, max(0, (speed / L - 0.3) / 0.6))
        for (bi, sgn) in [(pecR, Float(1)), (pecL, Float(-1))] where bi >= 0 {
            let R2 = carryR(2)
            let scull = (0.28 * (1 - hurry)) * sin(pecPhase + (sgn > 0 ? 0 : 0.5))
            let fold = -0.35 * hurry + 0.15 * min(1, abs(yawRate)) * sgn * (yawRate > 0 ? -1 : 1)
            let q = simd_quatf(angle: (scull + fold) * sgn, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: 0.12 * sin(pecPhase * 0.5), axis: SIMD3(1, 0, 0))
            let fp = bindFrames[bi]
            bones[bi].simdTransform = creatureBoneTransform(pivot: carry(2, pivots[bi]), bind: fp, now: creatureFrame(R2 * q.act(fp.columns.0), R2 * q.act(fp.columns.1)))
        }
        // eyes: ride the head, turn toward what they look at (in model space)
        let R0 = carryR(0)
        for i in eyes.indices {
            let e = eyes[i]
            e.eye.node.simdPosition = carry(0, e.centre)
            var w = eyeWant[e.side > 0 ? 0 : 1]
            w.z = abs(w.z) * e.side
            e.eye.look(R0 * w, h: 1.0 / 30, speed: 9)
        }
    }

    public func followPoint(_ index: Int) -> SIMD3<Float> { lastJoints.count > 4 ? lastJoints[4] : head }
}
