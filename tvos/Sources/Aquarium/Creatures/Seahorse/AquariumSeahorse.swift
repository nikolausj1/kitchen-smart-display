import Foundation
import SceneKit
import simd

// Round 4 (critters): seahorses (Hippocampus kuda), 2 or 3, 21 cm from coronet to tail tip at 1.8x. The owner: "Seahorses
// holding on to seagrass by their tails." Hybrid like the crayfish: the generated body (`creatures/seahorse`, Meshy;
// the ringed armour, the horse head, the coronet) on a trunk bone, a head bone and a 14-bone tail; procedural dorsal
// fin (a fast flutter that reads as a blur), pectorals behind the head, and eyes that swivel independently.
//
// Life: the prehensile tail wraps a holdfast (a seagrass blade, `AquariumSeagrass`) in a helix and the rigid upright
// body sways from it with the current; now and then the head snaps up at a passing speck. After a while it lets go
// and drifts upright to another holdfast on its fluttering fin, tail loosely curled. Pairs greet (face each other,
// brighten, quiver) and sometimes link tails and drift together. Colour shifts slowly between yellow and an orange
// brown, darker when frightened. The album landing, the net or a big fish close by: it clutches (pulls in to its
// holdfast, turns away, darkens); one swimming hurries to the nearest holdfast. Bodies are solid: the bed, stone,
// glass, the album, the net, the other animals and each other. Fixed 30 Hz steps from t = 0, seeded.

public final class AquariumSeahorse: AquariumAnimals {
    public let node = SCNNode()
    let world: CritterWorld
    let grass: AquariumSeagrass
    let k: Float
    let seed: UInt64
    var rng: AquariumRandom
    let asset: CreatureAsset
    public var log = ProcessInfo.processInfo.environment["AQ_SEAHORSE_LOG"] != nil
    public private(set) var triangleCount = 0
    let tv: Bool

    // rig (model space, cm at 1.8x; the asset's)
    let NT = 14
    var tailPivots: [SIMD3<Float>] = []
    var tailBind: [simd_float3x3] = []
    var tailSeg: Float = 0.72
    var neck = SIMD3<Float>(0, 2.9, 0)
    var eyePos: [SIMD3<Float>] = []
    var finBase: [SIMD3<Float>] = []
    var pecBase: [SIMD3<Float>] = []
    var finBones: [Int] = []
    var pecBones: [Int] = []

    enum Mode: String { case hold, swim, link, hide }
    struct H {
        let root: SCNNode
        let model: SCNNode
        let bones: [SCNNode]
        let material: SCNMaterial
        let fin: SCNMaterial
        let eyes: [CritterEye]
        var pos = SIMD3<Float>.zero, vel = SIMD3<Float>.zero
        var yaw: Float = 0, yawWant: Float = 0
        var tilt = SIMD2<Float>.zero, tiltVel = SIMD2<Float>.zero
        var mode = Mode.hold
        var t: Float = 0
        var anchor = 0                 // blade index
        var anchorF: Float = 0.5       // height along the blade
        var tailBlade = 0              // what the tail holds (the old blade while it lets go, the new one once there)
        var tailF: Float = 0.5
        var grip: Float = 1            // 0 free ... 1 wrapped
        var target = SIMD3<Float>.zero
        var fear: Float = 0
        var hurry = false
        var snap: Float = 0            // head snap envelope
        var nextSnap: Float = 4
        var headYaw: Float = 0, headPitch: Float = 0
        var tone: Float = 0.3, toneWant: Float = 0.3
        var greet: Float = 0
        var partner = -1
        var linkPoint = SIMD3<Float>.zero
        var lastDisturb: Double = -1
        /// Round 5: after a knock, when the fright clock lets it leave cover, and the cover it tucks into.
        var knockRelease: Double?
        var hideTo = SIMD3<Float>.zero
        var curl: Float = 0.8
        var tail: [SIMD3<Float>] = []  // world joint positions (NT + 1)
        var finPhase: Float = 0
        var eyeWant: [SIMD3<Float>] = [SIMD3(0.3, 0, -1), SIMD3(0.3, 0, 1)]
        var nextSaccade: [Double] = [0, 0]
        var lastTone: Float = -1
    }
    var horses: [H] = []
    var simTime: Double = 0
    public var positions: [SIMD3<Float>] { horses.map { $0.pos } }

    init?(scene: AquariumScene, scale: Float, count: Int, seed: UInt64, grass: AquariumSeagrass, world: CritterWorld) {
        guard let a = CreatureAsset.load("seahorse"), !grass.blades.isEmpty else { return nil }
        asset = a
        self.world = world
        self.grass = grass
        k = scale / 1.8
        self.seed = seed
        rng = scene.random.fork("seahorse.\(seed)")
        tv = scene.baseQuality.renderScale < 1
        node.name = "seahorses"
        readRig()
        for i in 0..<count {
            let h = build(index: i)
            node.addChildNode(h.root)
            horses.append(h)
        }
        reset()
    }

    func readRig() {
        if let tp = asset.rig["tailPivots"] as? [[Double]] { tailPivots = tp.map { SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) } }
        while tailPivots.count < NT { tailPivots.append((tailPivots.last ?? .zero) + SIMD3(0, -0.7, 0)) }
        if let l = asset.num("tailLength") { tailSeg = l / Float(NT) }
        neck = asset.vec(asset.rig["neck"]) ?? neck
        // eyes: the generated spots are noisy; one symmetric pair from the two
        let l = asset.vec(asset.rig["eyeL"]) ?? SIMD3(2.2, 6.4, -0.65), r = asset.vec(asset.rig["eyeR"]) ?? SIMD3(2.2, 6.4, 0.65)
        let ex = min(l.x, r.x) + 0.15, ey = (l.y + r.y) * 0.5, ez = max(abs(l.z), abs(r.z)) * 0.95
        eyePos = [SIMD3(ex, ey, -ez), SIMD3(ex, ey, ez)]
        let fin = asset.rig["fin"] as? [String: Any]
        let yr = (fin?["yRange"] as? [Double]).map { ($0[0], $0[1]) } ?? (-1.7, 1.7)
        let bx = Float(fin?["backX"] as? Double ?? -1.3)
        finBase = (0..<6).map { i in let f = Float(i) / 5; return SIMD3(bx + 0.35, Float(yr.0) + (Float(yr.1) - Float(yr.0)) * (0.1 + 0.8 * f), 0) }
        pecBase = [SIMD3(ex - 2.2, ey - 1.6, -ez * 0.9), SIMD3(ex - 2.2, ey - 1.6, ez * 0.9)]
        for i in 0..<NT {
            let d = i + 1 < NT ? tailPivots[i + 1] - tailPivots[i] : tailPivots[i] - tailPivots[i - 1]
            tailBind.append(creatureFrame(d, SIMD3(1, 0, 0)))
        }
    }

    // MARK: - Build

    func build(index: Int) -> H {
        var m = CreatureMesh()
        let trunk = m.bone("trunk", .zero)
        let head = m.bone("head", neck)
        var tailB = [Int]()
        for i in 0..<NT { tailB.append(m.bone("tail\(i)", tailPivots[i])) }
        m.addImported(asset) { l in l == 0 ? trunk : (l == 1 ? head : tailB[min(NT - 1, l - 2)]) }
        // the tail beyond the generated part: ringed, tapering to a fine tip, on the same tail bones (skin uvs copied from
        // the generated tail near the cut, so it takes the same colour and speckle)
        let cut = asset.num("tailCut") ?? tailSeg * Float(NT) * 0.45
        let r0 = (asset.num("tailCutRadius") ?? 0.65) * 1.02
        let L = tailSeg * Float(NT) + 0.3
        func along(_ a: Float) -> SIMD3<Float> {
            let f = a / tailSeg, i = min(NT - 1, Int(f)), fr = f - Float(i)
            let p0 = tailPivots[i], p1 = i + 1 < NT ? tailPivots[i + 1] : tailPivots[i] + (tailPivots[i] - tailPivots[i - 1])
            return p0 + (p1 - p0) * fr
        }
        let cutP = along(cut)
        var uvs = [SIMD2<Float>]()
        // one texel of plain skin: the generated vertex nearest the cut on the tail's front
        if let vi = asset.pos.indices.min(by: { simd_distance(asset.pos[$0], cutP + SIMD3(0.5, 0.3, 0)) < simd_distance(asset.pos[$1], cutP + SIMD3(0.5, 0.3, 0)) }) {
            uvs = [asset.uv[vi]]
        } else { uvs = [asset.uv[0]] }
        let v0 = UInt32(m.pos.count)
        let ringsN = 44, sidesN = tv ? 7 : 9
        for q in 0...ringsN {
            let u = Float(q) / Float(ringsN)
            let a = cut - 0.25 + (L - cut + 0.25) * u
            let c = along(min(a, tailSeg * Float(NT) + 0.25))
            let t = simd_normalize(along(min(a + 0.2, L)) - along(max(0, a - 0.2)) + SIMD3(0, -1e-4, 0))
            var side = simd_cross(t, SIMD3<Float>(1, 0, 0)); if simd_length(side) < 1e-3 { side = SIMD3(0, 0, 1) }; side = simd_normalize(side)
            let up = simd_normalize(simd_cross(side, t))
            let ring = 1 + 0.14 * max(0, sin(a / 0.62 * 2 * .pi))
            let r = (r0 * pow(max(0, 1 - u), 0.75) * 0.88 + 0.14) * ring   // a thicker tip: reads from the couch
            let f = a / tailSeg
            let b0 = min(NT - 1, max(0, Int(f - 0.5))), b1 = min(NT - 1, b0 + 1)
            let w1 = min(1, max(0, f - 0.5 - Float(b0)))
            for kk in 0...sidesN {
                let ang = Float(kk) / Float(sidesN) * 2 * .pi
                // a squarish section (the tail's four ridges)
                let sq = 1 + 0.1 * cos(ang * 4)
                let n = side * cos(ang) + up * sin(ang)
                m.pos.append(c + n * r * sq); m.nrm.append(n)
                m.uv.append(uvs[(q * 7 + kk * 3) % uvs.count])
                let groove: Float = (ring > 1.05 ? 1 : 0.78) * (0.92 + 0.08 * cos(ang * 4))
                m.col.append(SIMD4(groove, groove, groove, 1))
                m.bi.append(SIMD2(UInt16(tailB[b0]), UInt16(tailB[b1]))); m.bw.append(SIMD2(1 - w1, w1))
            }
        }
        let rsN = UInt32(sidesN + 1)
        for q in 0..<UInt32(ringsN) { for kk in 0..<UInt32(sidesN) {
            let a0 = v0 + q * rsN + kk, a1 = a0 + 1, c0 = a0 + rsN, c1 = c0 + 1
            m.idx += [a0, c0, a1, a1, c0, c1]
        } }
        triangleCount = m.triangleCount
        // the dorsal fin: a membrane of rays, each on its own bone (the flutter), translucent
        m.toSecond = true
        finBones = finBase.enumerated().map { m.bone("fin\($0.offset)", $0.element) }
        let finTip = finBase.enumerated().map { i, b -> SIMD3<Float> in
            let f = Float(i) / Float(finBase.count - 1)
            return b + SIMD3(-(0.25 + 0.8 * sin(f * .pi)), 0.35 * (f - 0.5), 0)
        }
        let fb = finBones
        m.membrane(base: finBase, tip: finTip, normal: SIMD3(0, 0, 1), color: { i, f in let ray: Float = i % 2 == 0 ? 1 : 0.8; return SIMD4(ray, ray * 0.9, ray * 0.75, 1 - 0.5 * f) },
                   bones: { i, _ in (fb[i], fb[i], 0) }, steps: 3)
        // pectorals: small fans behind the eyes
        pecBones = []
        for (si, b) in pecBase.enumerated() {
            let sg: Float = si == 0 ? -1 : 1
            let pb = m.bone("pec\(si)", b)
            pecBones.append(pb)
            let base = [b + SIMD3(0.12, 0.22, 0), b, b + SIMD3(-0.12, -0.22, 0)]
            let tip = base.enumerated().map { $0.element + SIMD3(-0.45 + 0.1 * Float($0.offset == 1 ? -1 : 0), 0, sg * 0.25) }
            m.membrane(base: base, tip: tip, normal: SIMD3(0, 0, sg), color: { _, f in SIMD4(1, 0.9, 0.7, 0.9 - 0.5 * f) }, bones: { _, _ in (pb, pb, 0) }, steps: 2)
        }
        m.toSecond = false
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = asset.albedo
        mat.diffuse.wrapS = .clamp; mat.diffuse.wrapT = .clamp
        mat.roughness.contents = NSNumber(value: 0.5)
        mat.clearCoat.contents = NSNumber(value: 0.15)
        mat.metalness.contents = NSNumber(value: 0)
        mat.multiply.contents = AQColor.white
        let fin = SCNMaterial()
        fin.lightingModel = .physicallyBased
        let mc = asset.color("meanColor") ?? SIMD4(0.6, 0.3, 0.03, 1)
        fin.diffuse.contents = AQColor(red: CGFloat(min(1, mc.x * 1.2)), green: CGFloat(min(1, mc.y * 1.2)), blue: CGFloat(mc.z), alpha: 1)
        fin.roughness.contents = NSNumber(value: 0.4)
        fin.transparency = 0.2
        fin.blendMode = .alpha
        fin.writesToDepthBuffer = false
        fin.isDoubleSided = true
        let built = m.build(material: mat, second: fin, name: "seahorse\(index)")
        built.node.castsShadow = !tv
        let model = SCNNode()
        model.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        model.simdScale = SIMD3(repeating: k)
        let root = SCNNode()
        root.name = "seahorse\(index)"
        root.addChildNode(model)
        // eyes: gold-ringed, dark pupil, each on its own swivel (children of the model, posed with the head)
        let eyeMat = CritterEye.material(iris: SIMD3(0.55, 0.42, 0.12), ring: SIMD3(0.75, 0.55, 0.12), pupil: 0.3)
        var eyes = [CritterEye]()
        for _ in 0..<2 {
            let e = CritterEye(radius: 0.42, material: eyeMat, segments: tv ? 10 : 14)
            model.addChildNode(e.node)
            eyes.append(e)
        }
        return H(root: root, model: model, bones: built.bones, material: mat, fin: fin, eyes: eyes)
    }

    // MARK: - Reset and stepping

    func reset() {
        rng = (world.scene?.random ?? AquariumRandom(seed: seed)).fork("seahorse.\(seed)")
        simTime = 0
        var used = Set<Int>()
        for i in horses.indices {
            var a = Int(rng.unit() * Float(grass.blades.count)) % grass.blades.count
            for _ in 0..<8 where used.contains(a) { a = Int(rng.unit() * Float(grass.blades.count)) % grass.blades.count }
            used.insert(a)
            horses[i].anchor = a
            horses[i].anchorF = rng.range(0.5, 0.7)
            horses[i].tailBlade = a; horses[i].tailF = horses[i].anchorF
            horses[i].mode = .hold
            horses[i].grip = 1
            horses[i].t = rng.range(15, 50)
            horses[i].yaw = rng.unit() < 0.5 ? rng.range(-0.5, 0.5) : .pi + rng.range(-0.5, 0.5)
            horses[i].yawWant = horses[i].yaw
            horses[i].tone = rng.range(0.1, 0.8); horses[i].toneWant = horses[i].tone
            horses[i].nextSnap = rng.range(2, 8)
            horses[i].fear = 0; horses[i].partner = -1; horses[i].greet = 0
            horses[i].lastDisturb = -1
            let ap = grass.point(blade: a, at: horses[i].anchorF).p
            horses[i].pos = ap + SIMD3(0, (tailSeg * Float(NT) * 0.5 + 2) * k, 0)
            horses[i].vel = .zero
            horses[i].tail = []
        }
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        world.beginFrame()
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            simTime += 1.0 / 30
            grass.update(time: simTime, h: 1.0 / 30, flow: context.flow)
            step(context, h: 1.0 / 30)
            n += 1
        }
        for i in horses.indices { pose(i, context: context) }
        for h in horses {
            let q = simd_quatf(angle: h.yaw, axis: SIMD3(0, 1, 0))
            world.publish(center: h.pos + SIMD3(0, 1, 0) * k, half: SIMD3(3, 7, 2.2) * k, orientation: q, velocity: h.vel)
        }
    }

    /// Holdfast candidates: blades and heights, not taken by another seahorse.
    func pickAnchor(for i: Int, near: SIMD3<Float>?, minD: Float, maxD: Float) -> (Int, Float)? {
        var best: (Int, Float, Float)?
        for b in grass.blades.indices {
            let f = rng.range(0.5, 0.72)
            let p = grass.point(blade: b, at: f).p
            let d = simd_distance(p, horses[i].pos)
            if let nr = near { if simd_distance(p, nr) > maxD { continue } } else if d < minD || d > maxD { continue }
            if horses.indices.contains(where: { $0 != i && horses[$0].anchor == b && horses[$0].mode == .hold }) { continue }
            let score = rng.unit() + (near != nil ? -d / 100 : 0)
            if best == nil || score > best!.2 { best = (b, f, score) }
        }
        return best.map { ($0.0, $0.1) }
    }

    func step(_ ctx: AquariumContext, h: Float) {
        let solids = world.movingSolids()
        let now = simTime
        for i in horses.indices {
            var s = horses[i]
            s.t -= h
            s.finPhase += h
            // round 5: a knock sends it into real cover (a hidden spot, deep in plants or stone) until the fright clock lets go
            for d in ctx.disturbances where d.glassTap != nil && d.time > s.lastDisturb && d.time <= now {
                s.lastDisturb = d.time
                guard let sc = world.scene else { continue }
                let id = Int(truncatingIfNeeded: seed) &* 16 &+ i
                s.knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (now + 7)
                if let sp = sc.hideSpot(from: s.pos, aboveSand: 4...26, reach: 110, claim: id) { s.hideTo = sp.position }
                else { s.hideTo = SIMD3(s.pos.x > 0 ? -58 : 58, world.sand(s.pos.x, -48) + 8 * k, -48) }   // nothing in reach: the back corner
                if s.mode == .link { s.mode = .swim; s.grip = 0; if s.partner >= 0 { horses[s.partner].partner = -1 }; s.partner = -1 }
                s.mode = .hide; s.greet = 0; s.hurry = true
                s.fear = 1
            }
            // threats: the net, the album, a big fish, a startle
            let th = world.threat(at: s.pos, reach: 24 * k, fishReach: 7 * k, disturbances: ctx.disturbances, now: now, fishMin: 2.5)
            if th.level > s.fear { s.fear = th.level } else { s.fear = max(0, s.fear - h * 0.12) }
            if s.fear > 0.35 {
                // turn away from it
                let away = s.pos - th.from
                s.yawWant = atan2(-away.z, away.x)
                if s.mode == .swim && !s.hurry, let a = pickAnchor(for: i, near: s.pos, minD: 0, maxD: 60) {
                    s.anchor = a.0; s.anchorF = a.1; s.hurry = true
                }
                if s.mode == .link { s.mode = .swim; s.t = 0; s.grip = 0; if s.partner >= 0 { horses[s.partner].partner = -1 }; s.partner = -1 }
            }
            switch s.mode {
            case .hide:
                // quick drift on the fin to cover, then tucked in, tail curled, dark, until released
                s.grip = max(0, s.grip - h / 0.5)
                var d = s.hideTo - s.pos
                let dist = simd_length(d)
                d = dist > 1e-3 ? d / dist : .zero
                let wantV = d * min(14 * k, dist * 1.5 + 1)
                s.vel += (wantV - s.vel) * min(1, h * 3)
                s.pos += s.vel * h
                if dist > 2 * k { s.yawWant = atan2(-d.z, d.x) }
                let lean = SIMD2<Float>(-s.vel.x, s.vel.z) * 0.035 / k
                s.tilt += (lean - s.tilt) * min(1, h * 2); s.tiltVel = .zero
                s.curl = 0.95
                s.fear = max(s.fear, 0.9)
                if let r = s.knockRelease, now >= r {
                    s.knockRelease = nil; s.fear = 0.5
                    if let a = pickAnchor(for: i, near: s.pos, minD: 0, maxD: 90) ?? pickAnchor(for: i, near: nil, minD: 0, maxD: 400) { s.anchor = a.0; s.anchorF = a.1 }
                    s.mode = .swim; s.hurry = false
                }
            case .hold:
                s.grip = min(1, s.grip + h / 1.2)
                let ap = grass.point(blade: s.anchor, at: s.anchorF)
                // the body rests above the holdfast, upright, a little to its side; clutches in when frightened
                let tether = holdTether(fear: s.fear)
                // a little off the blade, belly toward it (the blade is beside the body, not through it)
                let side = SIMD3<Float>(-cos(s.yaw), 0, sin(s.yaw)) * (1.6 * k)
                let want = ap.p + SIMD3(0, tether, 0) + side
                // spring-damper toward it plus the flow: the sway from the anchor
                let fl = ctx.flow.flow(at: s.pos, time: now)
                let acc = (want - s.pos) * 2.2 - s.vel * 2.4 + SIMD3(fl.x, fl.y * 0.3, fl.z) * 0.5
                s.vel += acc * h
                s.pos += s.vel * h
                // pull on the blade (it bends a little toward the body)
                grass.blades[s.anchor].load += SIMD3(s.pos.x - ap.p.x, 0, s.pos.z - ap.p.z) * 0.03
                // pendulum tilt: the body leans with its horizontal offset from the anchor, quivering in a greeting
                let off = s.pos - ap.p
                var tw = SIMD2<Float>(-off.x, off.z) * (0.06 / k)
                if s.greet > 0 { tw += SIMD2(sin(Float(now) * 11), cos(Float(now) * 9)) * 0.04 * s.greet }
                s.tiltVel += ((tw - s.tilt) * 6 - s.tiltVel * 3) * h
                s.tilt += s.tiltVel * h
                s.curl = 0.9
                // snaps at passing specks
                s.nextSnap -= h
                if s.nextSnap <= 0 { s.snap = 1; s.nextSnap = rng.range(3, 10) * (s.fear > 0.3 ? 3 : 1) }
                // look round now and then (face the glass sideways, mostly in profile)
                if rng.unit() < h / 9 && s.fear < 0.2 { s.yawWant = rng.unit() < 0.5 ? rng.range(-0.6, 0.6) : .pi + rng.range(-0.6, 0.6) }
                // greetings: a neighbour holding close by
                if s.greet <= 0 && s.fear < 0.2 && rng.unit() < h / 50 {
                    if let j = horses.indices.first(where: { $0 != i && horses[$0].mode == .hold && simd_distance(horses[$0].pos, s.pos) < 22 * k && horses[$0].fear < 0.2 }) {
                        s.greet = 1; horses[j].greet = 1
                        let d = horses[j].pos - s.pos
                        s.yawWant = atan2(-d.z, d.x); horses[j].yawWant = atan2(d.z, -d.x)
                        s.toneWant = 0.0; horses[j].toneWant = 0.0
                        // sometimes they link tails and drift off together
                        if rng.unit() < 0.45 {
                            s.mode = .link; s.partner = j; s.t = rng.range(14, 22); s.grip = 0
                            horses[j].mode = .link; horses[j].partner = i; horses[j].t = s.t; horses[j].grip = 0
                            let mid = (s.pos + horses[j].pos) * 0.5 + SIMD3(0, 3 * k, 0)
                            s.linkPoint = mid; horses[j].linkPoint = mid
                            if log { print(String(format: "seahorse %d+%d: link tails at %.1f", i, j, now)) }
                        } else if log { print(String(format: "seahorse %d+%d: greet at %.1f", i, j, now)) }
                    }
                }
                if s.t <= 0 && s.fear < 0.3 {
                    if let a = pickAnchor(for: i, near: nil, minD: 10 * k, maxD: 70 * k) {
                        s.anchor = a.0; s.anchorF = a.1; s.mode = .swim; s.hurry = false; s.grip = 1
                        if log { print(String(format: "seahorse %d: lets go at %.1f for blade %d", i, now, a.0)) }
                    } else { s.t = rng.range(10, 20) }
                }
            case .swim:
                // drift upright on the fin toward the next holdfast: rise, cross, settle
                s.grip = max(0, s.grip - h / 0.8)
                let ap = grass.point(blade: s.anchor, at: s.anchorF)
                let tether = holdTether(fear: 0)
                let goal = ap.p + SIMD3(0, tether, 0) + SIMD3<Float>(-cos(s.yaw), 0, sin(s.yaw)) * (1.6 * k)
                var d = goal - s.pos
                let dist = simd_length(d)
                // arc over: aim above the goal while far
                if dist > 8 * k { d.y += min(10, dist * 0.25) * k }
                let speed = (s.hurry ? 5.5 : 2.6) * k * min(1, dist / (4 * k) + 0.25)
                let wantV = dist > 1e-3 ? simd_normalize(d) * speed : .zero
                s.vel += (wantV - s.vel) * min(1, h * 1.2)
                s.vel.y += sin(Float(now) * 1.7 + Float(i)) * 0.4 * h
                s.pos += s.vel * h
                if simd_length(SIMD2(d.x, d.z)) > 1 * k { s.yawWant = atan2(-d.z, d.x) }
                let lean = SIMD2<Float>(-s.vel.x, s.vel.z) * 0.035 / k
                s.tilt += (lean - s.tilt) * min(1, h * 2); s.tiltVel = .zero
                s.curl = 0.75
                if dist < 1.6 * k {
                    s.mode = .hold; s.t = rng.range(25, 75); s.hurry = false
                    s.tailBlade = s.anchor; s.tailF = s.anchorF; s.grip = 0
                    if log { print(String(format: "seahorse %d: holds blade %d at %.1f", i, s.anchor, now)) }
                }
            case .link:
                // drifting together, tails twined round a shared point that wanders slowly
                let j = s.partner
                s.grip = min(1, s.grip + h / 2)
                if i < j || j < 0 {
                    let wander = SIMD3<Float>(sin(Float(now) * 0.21 + Float(i)), 0.4 * sin(Float(now) * 0.33), cos(Float(now) * 0.17)) * (1.6 * k * h)
                    s.linkPoint = world.resolve(s.linkPoint + wander, radius: 9 * k, solids: solids)
                    if j >= 0 { horses[j].linkPoint = s.linkPoint }
                }
                let tether = holdTether(fear: 0)
                let side: Float = (j >= 0 && i < j) ? -1 : 1
                // side by side across the view, facing each other a little
                let want = s.linkPoint + SIMD3(side * 2.4 * k, tether, 0)
                s.vel += ((want - s.pos) * 1.6 - s.vel * 2.0) * h
                s.pos += s.vel * h
                s.yawWant = side < 0 ? 0.35 : .pi - 0.35
                s.tilt += (SIMD2(side * 0.12, 0) - s.tilt) * min(1, h)
                s.curl = 0.9
                if s.t <= 0 {
                    s.mode = .swim; s.partner = -1; s.grip = 0
                    if let a = pickAnchor(for: i, near: nil, minD: 0, maxD: 90 * k) { s.anchor = a.0; s.anchorF = a.1 }
                }
            }
            s.greet = max(0, s.greet - h / 7)
            if s.greet <= 0 && rng.unit() < h / 30 { s.toneWant = rng.range(0.1, 0.9) }
            if s.fear > 0.4 { s.toneWant = 1.0 }
            s.tone += (s.toneWant - s.tone) * min(1, h * (s.greet > 0 ? 0.5 : 0.08))
            s.yaw += critterAngle(s.yawWant, s.yaw) * min(1, h * (s.fear > 0.4 ? 1.2 : 0.45))
            s.snap = max(0, s.snap - h * 2.2)
            // solid: trunk and head spheres against everything, and the other seahorses
            let up = SIMD3<Float>(0, 1, 0)
            var c = s.pos
            let before = c
            c = world.resolve(c, radius: 2.4 * k, solids: solids)
            let headC = world.resolve(c + up * 5.5 * k, radius: 1.8 * k, solids: solids)
            c += headC - (c + up * 5.5 * k)
            for j in horses.indices where j != i {
                let o = horses[j].pos
                let dd = c - o
                let l = simd_length(SIMD3(dd.x, dd.y * 0.5, dd.z))
                let minD: Float = 4.6 * k
                if l < minD && l > 1e-4 { c += simd_normalize(SIMD3(dd.x, 0, dd.z) + SIMD3(1e-4, 0, 0)) * (minD - l) * 0.5 }
            }
            if simd_distance(c, before) > 1e-4 { s.vel += (c - before) / h * 0.3 }
            s.pos = c
            // knocked too far from the holdfast (the net, the album): it lets go
            if s.mode == .hold {
                let ap = grass.point(blade: s.anchor, at: s.anchorF).p
                if simd_distance(ap, s.pos) > tailSeg * Float(NT) * 1.25 * k {
                    s.mode = .swim; s.hurry = true
                    if let a = pickAnchor(for: i, near: s.pos, minD: 0, maxD: 80) { s.anchor = a.0; s.anchorF = a.1 }
                    if log { print(String(format: "seahorse %d: knocked off at %.1f", i, now)) }
                }
            }
            // eyes: each picks its own target now and then (model space; the head's turn is ignored)
            for ei in 0..<2 where now >= s.nextSaccade[ei] {
                let sg: Float = ei == 0 ? -1 : 1
                s.nextSaccade[ei] = now + Double(rng.range(0.5, 2.6))
                let rot = bodyRotation(s)
                let toModel: (SIMD3<Float>) -> SIMD3<Float> = { p in rot.inverse.act(p - s.pos) / self.k }
                var want = SIMD3<Float>(rng.range(0.1, 1), rng.range(-0.5, 0.6), sg * rng.range(0.4, 1))
                if let soc = world.society {
                    let near = (soc.tetras + soc.angelfish + soc.puffers + soc.gouramis + soc.bottom + soc.community).min { simd_distance($0.position, s.pos) < simd_distance($1.position, s.pos) }
                    if let f = near, simd_distance(f.position, s.pos) < 30 * k, rng.unit() < 0.6 { want = toModel(f.position) - eyePos[ei] }
                }
                if s.partner >= 0 || s.greet > 0, let j = horses.indices.first(where: { $0 != i && simd_distance(horses[$0].pos, s.pos) < 25 * k }), rng.unit() < 0.7 {
                    want = toModel(horses[j].pos + SIMD3(0, 4 * k, 0)) - eyePos[ei]
                }
                if s.snap > 0.5 || rng.unit() < 0.2 { want = SIMD3(1, 0.3, sg * 0.25) }
                if rng.unit() < 0.1 { want = toModel(SIMD3(0, 40, 400)) - eyePos[ei] }   // at the viewer
                var w = simd_normalize(want)
                if w.z * sg < 0.1 { w.z = sg * 0.1; w = simd_normalize(w) }
                s.eyeWant[ei] = w
            }
            if s.mode != .hold, let sc = world.scene { sc.plantPushers.append(AquariumPlantPusher(position: s.pos, radius: 3 * k, velocity: s.vel)) }
            horses[i] = s
        }
    }

    // MARK: - Pose

    func bodyRotation(_ s: H) -> simd_quatf {
        let qy = simd_quatf(angle: s.yaw, axis: SIMD3(0, 1, 0))
        // tilt in world x (about z) and z (about x)
        let qt = simd_quatf(angle: s.tilt.x, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: s.tilt.y, axis: SIMD3(1, 0, 0))
        return qt * qy
    }

    /// The tail as world points: a loose forward curl (swimming) blended into a helix round the holdfast (gripping).
    func tailPath(_ s: H, root: SIMD3<Float>, rot: simd_quatf, time: Float) -> [SIMD3<Float>] {
        let seg = tailSeg * k
        // free curl in the body's own plane (forward is +X in the model)
        var free = [SIMD3<Float>]()
        var p = root, ang: Float = 0
        free.append(p)
        for j in 0..<NT {
            let f = Float(j) / Float(NT)
            ang += s.curl * (0.04 + 0.62 * pow(f, 1.6)) + 0.03 * sin(time * 0.9 + Float(j) * 0.6)
            let d = rot.act(SIMD3<Float>(sin(ang), -cos(ang), 0))
            p += d * seg
            free.append(p)
        }
        if s.grip <= 0.001 { return free }
        var s = s
        // the holdfast: a point and an axis
        let (A, axis): (SIMD3<Float>, SIMD3<Float>) = {
            if s.mode == .link { return (s.linkPoint, SIMD3(0, 1, 0)) }
            let ap = grass.point(blade: s.tailBlade, at: s.tailF)
            return (ap.p, ap.t)
        }()
        let reach = tailSeg * Float(NT) * k
        let far = simd_distance(A, root)
        if far > reach * 0.95 { s.grip *= max(0, 1 - (far - reach * 0.95) / (reach * 0.3)) }
        if s.grip <= 0.001 { return free }
        let rc: Float = (s.mode == .link ? 0.8 : 0.62) * k   // the blade half width (0.48) plus the fine tail tip: 1.5 turns
        let wrapN = 9
        let approachN = NT - wrapN
        // circle frame round the axis, starting on the side facing the tail root
        var e1 = root - A; e1 -= axis * simd_dot(e1, axis)
        if simd_length(e1) < 1e-4 { e1 = SIMD3(1, 0, 0) }
        e1 = simd_normalize(e1)
        let e2 = simd_cross(axis, e1)
        // a conical coil: each turn's radius is the blade's half width plus the tail's own thickness there (thick at the
        // start, a fine tip), and it climbs down the blade by about a tail's width per turn, so the turns lie side by side
        var helix = [SIMD3<Float>]()
        var th: Float = 0, dn: Float = 0
        for j in 0...wrapN {
            let f = Float(j) / Float(wrapN)
            let tr = (0.45 * (1 - f) + 0.16) * k
            let r = (s.mode == .link ? 0.35 * k : 0.64 * k) + tr + 0.3 * k   // snug round the blade (1.25 cm wide since the plants pass): bands across it
            helix.append(A + (e1 * cos(th) + e2 * sin(th)) * r - axis * (dn - 0.9 * k))
            th += seg / r
            dn += (2.6 * tr + 0.55 * k) * (seg / r) / (2 * .pi)   // an open spiral: reads from the couch   // turn beside turn down the blade
        }
        _ = rc
        let h0 = helix[0], ht = simd_normalize(helix[1] - helix[0])
        // approach: a cubic from the root (heading down the body) to the helix start
        let t0 = rot.act(SIMD3<Float>(0, -1, 0))
        let L = simd_distance(root, h0)
        let c1 = root + t0 * (L * 0.45), c2 = h0 - ht * (L * 0.45)
        var curve = [SIMD3<Float>]()
        let samples = 24
        for q in 0...samples {
            let u = Float(q) / Float(samples), v = 1 - u
            curve.append(root * (v * v * v) + c1 * (3 * v * v * u) + c2 * (3 * v * u * u) + h0 * (u * u * u))
        }
        var arc: [Float] = [0]
        for q in 1..<curve.count { arc.append(arc[q - 1] + simd_distance(curve[q], curve[q - 1])) }
        var held = [SIMD3<Float>]()
        for j in 0...approachN {
            let want = arc.last! * Float(j) / Float(approachN)
            var q = 1
            while q < arc.count - 1 && arc[q] < want { q += 1 }
            let f = (want - arc[q - 1]) / max(1e-5, arc[q] - arc[q - 1])
            held.append(curve[q - 1] + (curve[q] - curve[q - 1]) * min(1, max(0, f)))
        }
        held += helix.dropFirst()
        let g = critterSmooth(s.grip)
        return zip(free, held).map { $0 + ($1 - $0) * g }
    }

    func pose(_ i: Int, context: AquariumContext) {
        var s = horses[i]
        let rot = bodyRotation(s)
        s.root.simdPosition = s.pos
        s.root.simdOrientation = rot
        let b = s.bones
        let time = Float(simTime) + Float(i) * 7.1
        b[0].simdTransform = matrix_identity_float4x4
        // head: idle looking about, the snap (a quick upward flick of the head), nods while swimming
        let hp = 0.08 * sin(time * 0.37) + s.snap * s.snap * 0.42 - (s.mode == .swim ? 0.05 : 0)
        let hy = 0.12 * sin(time * 0.23 + 1.3)
        let rh = simd_float3x3(simd_quatf(angle: hy, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: hp, axis: SIMD3(0, 0, 1)))
        b[1].simdTransform = creatureBoneTransform(pivot: neck, bind: matrix_identity_float3x3, now: rh)
        // tail
        // the path in tank cm (the root's parent space is the water root, true cm)
        let rootP = s.pos + rot.act(tailPivots[0] * k)
        var pts = tailPath(s, root: rootP, rot: rot, time: time)
        // solid tail: joints out of the bed, stone and glass (cheap: bed and glass for all, stone for the free ones)
        for j in 1..<pts.count {
            let r = (0.55 - 0.4 * Float(j) / Float(NT)) * k
            pts[j] = world.resolve(pts[j], radius: r, solids: [], floorOnly: s.grip > 0.5)
        }
        s.tail = pts
        // to model space: (inverse root) then / k
        let toModel: (SIMD3<Float>) -> SIMD3<Float> = { p in
            let q = rot.inverse.act(p - s.pos) / self.k
            return q
        }
        var prevN = SIMD3<Float>(1, 0, 0)
        for j in 0..<NT {
            let a = toModel(pts[j]), c = toModel(pts[j + 1])
            let d = c - a
            // ventral side toward the curl's centre (the holdfast)
            var nrm = prevN
            if j > 0 && j < NT {
                let pm = toModel(pts[j - 1])
                let cv = (pm + c) * 0.5 - a
                if simd_length(cv) > 0.02 { nrm = simd_normalize(cv) }
                if simd_dot(nrm, prevN) < 0 { nrm = -nrm }
            }
            nrm = simd_normalize(prevN * 0.6 + nrm * 0.4)
            prevN = nrm
            b[2 + j].simdTransform = creatureBoneTransform(pivot: a, bind: tailBind[j], now: creatureFrame(d, nrm))
        }
        // the dorsal fin: a fast wave along the rays (a blur at 30 fps: each frame a different phase)
        let flutterAmp: Float = s.mode == .hold ? (0.45 + 0.2 * s.fear) : 0.9
        let ph = Float(Int(simTime * 30) % 7) * 0.9 + time * 3
        for (r, fbi) in finBones.enumerated() {
            let a = flutterAmp * sin(ph - Float(r) * 0.9)
            let R = simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 1, 0)))
            b[fbi].simdTransform = creatureBoneTransform(pivot: finBase[r], bind: matrix_identity_float3x3, now: R)
        }
        for (si, pbi) in pecBones.enumerated() {
            let sg: Float = si == 0 ? -1 : 1
            let a = sg * (0.35 + (s.mode == .hold ? 0.25 : 0.6) * sin(ph * 1.3 + Float(si)))
            let R = simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 1, 0)))
            let piv = rh * (pecBase[si] - neck) + neck
            b[pbi].simdTransform = creatureBoneTransform(pivot: piv, bind: matrix_identity_float3x3, now: rh * R)
        }
        // eyes: each on its own, with the head
        let h: Float = Float(max(1.0 / 60, min(0.1, context.dt > 0 ? context.dt : 1.0 / 30)))
        for (ei, e) in s.eyes.enumerated() {
            let sg: Float = ei == 0 ? -1 : 1
            e.node.simdPosition = rh * (eyePos[ei] - neck) + neck
            e.target = s.eyeWant[ei]
            e.look(rh * e.target, h: h)
        }
        // colour: yellow ... orange-brown, darker with fear
        let tone = s.tone
        // each its own colour (yellow, orange, a dark one), shifting a little with mood and darker with fear
        let base = AquariumSeahorse.palette[i % AquariumSeahorse.palette.count]
        let c = base * (1.08 - 0.3 * tone)
        if abs(tone - s.lastTone) > 0.004 {
            s.lastTone = tone
            s.material.multiply.contents = AQColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        }
        horses[i] = s
    }

    /// How far above its holdfast the body hangs: the approach part of the tail (the rest coils), plus the tail root.
    func holdTether(fear: Float) -> Float {
        (tailSeg * Float(NT - 9) * (0.85 - 0.2 * fear) + abs(tailPivots[0].y) + 0.3) * k
    }

    /// Multipliers on the yellow generated skin: yellow, orange, a dark brown one.
    static let palette: [SIMD3<Float>] = [SIMD3(1, 0.96, 0.88), SIMD3(1.0, 0.6, 0.36), SIMD3(0.42, 0.3, 0.22), SIMD3(0.95, 0.78, 0.55)]

    /// A node to register for the warm-up (one seahorse's hierarchy: its two materials and the eyes).
    var warmupNode: SCNNode? { horses.first?.root }
}
