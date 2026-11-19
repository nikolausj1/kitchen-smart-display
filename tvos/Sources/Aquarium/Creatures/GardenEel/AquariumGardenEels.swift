import Foundation
import SceneKit
import simd

// Round 4 (critters): a colony of spotted garden eels (Heteroconger hassi), 6 to 10, in a patch of open sand of the
// marine tanks. The owner: "Garden eels swaying in the sand and ducking when something passes." Each rises up to
// about 18 cm out of its burrow, the upper body bent into a question mark with the head into the current, all of
// them facing the same way, swaying like grass with a wave that runs up the body, darting at drifting specks. When a
// fish, the album, the net or another animal comes near, the nearest sink smoothly into their burrows and the
// ducking spreads through the colony as a wave (each neighbour a moment later, by distance); they come back one by
// one, eyes first: a peek with only the head out, then a slow rise. One under the album stays down.
//
// Procedural: a lofted tube on a 14-bone chain per eel (one draw call each), cream with black spots and a dark eye,
// a dark burrow mouth on the sand. The part of the body below the sand line goes straight down the burrow (hidden).
// The colony publishes itself (`colonyCentre`, `colonyRadius`) and low boxes over the risen eels for the fish.

public final class AquariumGardenEels: AquariumAnimals, AquariumCritterFollow {
    public let node = SCNNode()
    let world: CritterWorld
    let k: Float
    let seed: UInt64
    var rng: AquariumRandom
    public var log = ProcessInfo.processInfo.environment["AQ_EEL_LOG"] != nil
    public private(set) var triangleCount = 0
    public private(set) var colonyCentre = SIMD3<Float>.zero
    public private(set) var colonyRadius: Float = 0
    let tv: Bool

    let NB = 14
    let total: Float            // body length (cm)
    let maxOut: Float           // longest part out of the sand
    enum Mode { case up, ducking, hidden, peek, rising }
    struct E {
        let root: SCNNode
        let bones: [SCNNode]
        let burrow: SIMD3<Float>
        var out: Float = 0          // length out of the sand
        var mode = Mode.up
        var t: Float = 0
        var wantOut: Float = 0
        var phase: Float = 0
        var duckAt: Double = -1     // a ducking wave reaches it at this time
        var lunge: Float = 0
        var nextLunge: Float = 5
        var look: Float = 0, lookWant: Float = 0
        var joints: [SIMD3<Float>] = []
        var hiddenUntil: Double = 0
        /// Round 5: after a knock, when the fright clock lets this one come back up (nil: no knock hold).
        var knockRelease: Double?
    }
    var eels: [E] = []
    var lastKnock: Double = -1
    /// How many eels are down their burrows (nothing but, at most, the head tip showing): for the render tool.
    public var burrowedCount: Int { eels.filter { $0.out < 1.0 * k }.count }
    public var eelCount: Int { eels.count }
    var simTime: Double = 0
    var bindFrames: [simd_float3x3] = []
    var bindPivots: [SIMD3<Float>] = []

    init?(scene: AquariumScene, scale: Float, count: Int, seed: UInt64, world: CritterWorld) {
        self.world = world
        k = scale / 1.8
        self.seed = seed
        rng = scene.random.fork("gardeneel.\(seed)")
        tv = scene.baseQuality.renderScale < 1
        total = 26 * k
        maxOut = 20 * k
        node.name = "gardeneels"
        guard let spots = AquariumGardenEels.colony(world: world, scene: scene, count: count, k: k, rng: &rng), !spots.isEmpty else {
            print("Aquarium: garden eels: no open sand"); return nil
        }
        colonyCentre = spots.reduce(.zero, +) / Float(spots.count)
        colonyRadius = spots.map { simd_distance($0, colonyCentre) }.max()! + 4 * k
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = AquariumGardenEels.spotTexture()
        mat.diffuse.wrapS = .repeat; mat.diffuse.wrapT = .repeat
        mat.roughness.contents = NSNumber(value: 0.38)
        mat.clearCoat.contents = NSNumber(value: 0.3)
        mat.metalness.contents = NSNumber(value: 0)
        for (i, b) in spots.enumerated() {
            let (root, bones, tris) = buildEel(index: i, material: mat)
            node.addChildNode(root)
            eels.append(E(root: root, bones: bones, burrow: b))
            triangleCount += tris
        }
        if log { print(String(format: "gardeneels: %d at (%.1f, %.1f) radius %.1f", spots.count, colonyCentre.x, colonyCentre.z, colonyRadius)) }
        let mouths = burrowMouths(spots)
        node.addChildNode(mouths)
        reset()
    }

    /// Open sand in view for the colony: the layout's open-sand patch, clear of stone and anemones.
    static func colony(world: CritterWorld, scene: AquariumScene, count: Int, k: Float, rng: inout AquariumRandom) -> [SIMD3<Float>]? {
        let keep = scene.plantBed?.reef?.keepOut ?? []
        var centres: [SIMD2<Float>] = [SIMD2(18, -15), SIMD2(-14, -16), SIMD2(22, -11), SIMD2(-20, -12), SIMD2(5, -18)]
        for x in stride(from: Float(-45), through: 45, by: 6) { for z in stride(from: Float(-22), through: -9, by: 3) { centres.append(SIMD2(x, z)) } }
        var best: [SIMD3<Float>]?
        // the reef's open-sand patch first: the colony fills it (fewer eels if it is small)
        if let p = critterOpenSandPatch(scene) {
            var pts = [SIMD3<Float>]()
            var tries = 0
            let n = min(count, max(4, Int(p.radius * p.radius * 0.045)))
            while pts.count < n && tries < 600 {
                tries += 1
                let a = rng.range(0, 2 * .pi), r = sqrt(rng.unit()) * max(2, p.radius - 1.5)
                let x = p.center.x + cos(a) * r, z = p.center.z + sin(a) * r
                let q = SIMD3(x, world.sand(x, z), z)
                if world.sdf(q + SIMD3(0, 3, 0)) < 3 { continue }
                if pts.contains(where: { simd_length(SIMD2($0.x - x, $0.z - z)) < 5 * k }) { continue }
                pts.append(q)
            }
            if pts.count >= 4 { return pts }
        }
        for c in centres {
            var pts = [SIMD3<Float>]()
            var tries = 0
            while pts.count < count && tries < 400 {
                tries += 1
                let a = rng.range(0, 2 * .pi), r = sqrt(rng.unit()) * 13 * k
                let p2 = c + SIMD2(cos(a) * r * 1.3, sin(a) * r * 0.75)
                let y = world.sand(p2.x, p2.y)
                let p = SIMD3(p2.x, y, p2.y)
                if p.z > -6 || p.z < -40 { continue }
                if world.sdf(p + SIMD3(0, 3, 0)) < 5 * k || world.sdf(p + SIMD3(0, 14, 0)) < 5 * k { continue }
                if keep.contains(where: { simd_length(SIMD2($0.centre.x - p.x, $0.centre.z - p.z)) < $0.radius + 6 }) { continue }
                if critterClaimed(p.x, p.z, margin: 4) { continue }
                if pts.contains(where: { simd_length(SIMD2($0.x - p.x, $0.z - p.z)) < 6 * k }) { continue }
                pts.append(p)
            }
            if pts.count >= count { return pts }
            if pts.count > (best?.count ?? 0) { best = pts }
        }
        return (best?.count ?? 0) >= 4 ? best : nil
    }

    func buildEel(index: Int, material: SCNMaterial) -> (SCNNode, [SCNNode], Int) {
        var m = CreatureMesh()
        bindFrames = []; bindPivots = []
        let seg = total / Float(NB)
        var bones = [Int]()
        for j in 0..<NB {
            let p = SIMD3<Float>(0, seg * Float(j), 0)
            bones.append(m.bone("e\(j)", p)); bindFrames.append(creatureFrame(SIMD3(0, 1, 0), SIMD3(1, 0, 0))); bindPivots.append(p)
        }
        // rings along the body (y up in bind pose), the head at the top: a slightly broader head, a blunt snout
        let rings = tv ? 34 : 52
        let sides = tv ? 7 : 10
        var rr = [CreatureMesh.Ring]()
        let r0: Float = 0.6 * k
        for q in 0...rings {
            let f = Float(q) / Float(rings)
            let y = total * f
            let fromTop = total - y
            var r = r0 * (0.65 + 0.35 * min(1, f * 3))
            if fromTop < 2.6 * k { r *= 1.0 + 0.12 * sin(min(1, fromTop / (2.6 * k)) * .pi) }
            if fromTop < 0.9 * k { r *= max(0.25, fromTop / (0.9 * k)) * 0.85 + 0.15 }
            let segf = y / seg
            let b0 = min(NB - 1, Int(segf)), b1 = min(NB - 1, b0 + 1)
            let fr = segf - Float(b0)
            let w1: Float = b0 == b1 ? 0 : critterSmooth((fr - 0.5) * 1.0 + 0.5) * 0.5
            // colour: cream, a pale belly line toward the head; the eye ring drawn by the texture's v near the top
            rr.append(.init(c: SIMD3(0, y, 0), side: SIMD3(0, 0, 1), up: SIMD3(1, 0, 0), rs: r * 0.92, ru: r,
                            color: SIMD4(1, 1, 1, 1), b0: bones[b0], b1: bones[b1], w1: w1))
        }
        m.tube(rr, sides: sides, capStart: true, capEnd: true, seed: UInt32(index + 3), uScale: 1 / (4 * k))
        // the eyes: dark discs with a gold rim, either side of the head, as small domes (part of the mesh)
        let eyeY = total - 1.25 * k
        for sg: Float in [-1, 1] {
            let c = SIMD3<Float>(0.18 * k, eyeY, sg * r0 * 0.95)
            let b = bones[NB - 1]
            m.limb([c - SIMD3(0, 0, sg * 0.12 * k), c + SIMD3(0, 0, sg * 0.1 * k), c + SIMD3(0, 0, sg * 0.16 * k)],
                   radii: [SIMD2(0.26, 0.26) * k, SIMD2(0.24, 0.24) * k, SIMD2(0.12, 0.12) * k], up: SIMD3(0, 1, 0),
                   color: { i in i == 0 ? SIMD4(0.6, 0.5, 0.2, 1) : SIMD4(0.02, 0.02, 0.02, 1) }, bones: { _ in (b, b, 0) }, sides: 8)
        }
        let built = m.build(material: material, name: "eel\(index)")
        built.node.castsShadow = !tv
        let root = SCNNode()
        root.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        return (root, built.bones, m.triangleCount)
    }

    /// Black spots on cream (u along the body, v around), denser and smaller toward the head end is not needed at this size.
    static func spotTexture() -> CGImage? {
        let w = 128, h = 64
        var px = [UInt8](repeating: 0, count: w * h * 4)
        var seed: UInt32 = 11
        func rnd() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(seed >> 8) / Float(1 << 24) }
        var spots = [(Float, Float, Float)]()
        for _ in 0..<140 { spots.append((rnd() * Float(w), rnd() * Float(h), 1.2 + rnd() * 1.6)) }
        for y in 0..<h { for x in 0..<w {
            var c = SIMD3<Float>(0.93, 0.9, 0.82)
            // a paler belly band (v around 0.75 is the underside... the ring starts at +side)
            let v = Float(y) / Float(h)
            c *= 0.92 + 0.08 * cos((v - 0.25) * 2 * .pi)
            for s in spots {
                var dx = abs(Float(x) - s.0); dx = min(dx, Float(w) - dx)
                var dy = abs(Float(y) - s.1); dy = min(dy, Float(h) - dy)
                let d = sqrt(dx * dx + dy * dy)
                if d < s.2 { c = SIMD3(0.06, 0.05, 0.05) } else if d < s.2 + 0.8 { c *= 0.6 }
            }
            let o = (y * w + x) * 4
            px[o] = UInt8(c.x * 255); px[o + 1] = UInt8(c.y * 255); px[o + 2] = UInt8(c.z * 255); px[o + 3] = 255
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    /// One geometry: a dark crater with a slightly raised pale rim at every burrow.
    func burrowMouths(_ spots: [SIMD3<Float>]) -> SCNNode {
        var pos = [SCNVector3](), nrm = [SCNVector3](), col = [SIMD4<Float>](), idx = [UInt32]()
        let n = 14
        for p in spots {
            let b = UInt32(pos.count)
            pos.append(SCNVector3(p + SIMD3(0, -0.15, 0))); nrm.append(SCNVector3(0, 1, 0)); col.append(SIMD4(0.02, 0.018, 0.015, 1))
            for ring in 0..<3 {
                let r: Float = [0.6, 0.95, 1.5][ring] * k
                let lift: Float = [0.03, 0.08, 0.0][ring]
                let c: SIMD4<Float> = [SIMD4(0.03, 0.025, 0.02, 1), SIMD4(0.06, 0.05, 0.04, 0.55), SIMD4(0.2, 0.18, 0.15, 0)][ring]
                for q in 0..<n {
                    let a = Float(q) / Float(n) * 2 * .pi
                    let x = p.x + cos(a) * r, z = p.z + sin(a) * r
                    pos.append(SCNVector3(x, world.sand(x, z) + lift, z)); nrm.append(SCNVector3(0, 1, 0)); col.append(c)
                }
            }
            for q in 0..<UInt32(n) {
                let q1 = (q + 1) % UInt32(n)
                idx += [b, b + 1 + q1, b + 1 + q]
                for ring in 0..<2 {
                    let a0 = b + 1 + UInt32(ring * n), a1 = a0 + UInt32(n)
                    idx += [a0 + q, a0 + q1, a1 + q, a0 + q1, a1 + q1, a1 + q]
                }
            }
        }
        let cdata = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm),
                                      SCNGeometrySource(data: cdata, semantic: .color, vectorCount: col.count, usesFloatComponents: true,
                                                        componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.white
        m.roughness.contents = NSNumber(value: 0.9)
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        g.materials = [m]
        let node = SCNNode(geometry: g)
        node.name = "gardeneels.burrows"
        node.castsShadow = false
        return node
    }

    func reset() {
        rng = (world.scene?.random ?? AquariumRandom(seed: seed)).fork("gardeneel.\(seed)")
        simTime = 0
        for i in eels.indices {
            eels[i].phase = rng.range(0, 6.3)
            eels[i].wantOut = maxOut * rng.range(0.6, 1)
            eels[i].out = eels[i].wantOut
            eels[i].mode = .up
            eels[i].duckAt = -1
            eels[i].nextLunge = rng.range(2, 12)
            eels[i].hiddenUntil = 0
            eels[i].knockRelease = nil
        }
        lastKnock = -1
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
        for i in eels.indices { pose(i, context: context) }
        // the risen eels as one low box for the fish (only while some are up)
        let up = eels.filter { $0.out > 2 * k }
        if !up.isEmpty {
            let hgt = up.map { $0.out }.max()! * 0.8
            world.publish(center: colonyCentre + SIMD3(0, hgt * 0.5, 0), half: SIMD3(colonyRadius * 0.9, hgt * 0.5, colonyRadius * 0.6), velocity: .zero)
        }
    }

    func duck(_ i: Int, at t: Double, reason: String) {
        if eels[i].mode == .ducking || eels[i].mode == .hidden { eels[i].hiddenUntil = max(eels[i].hiddenUntil, t + Double(rng.range(1.5, 3))); return }
        eels[i].mode = .ducking
        eels[i].hiddenUntil = t + Double(rng.range(2.2, 4.5))
        if log { print(String(format: "eel %d: ducks at %.2f (%@)", i, t, reason)) }
        // the wave: neighbours follow, each a moment later by distance
        for j in eels.indices where j != i && (eels[j].mode == .up || eels[j].mode == .rising || eels[j].mode == .peek) {
            let d = simd_distance(eels[j].burrow, eels[i].burrow)
            if d < 20 * k {
                let at = t + Double(d / (32 * k)) + Double(rng.range(0, 0.08))
                if eels[j].duckAt < 0 || at < eels[j].duckAt { eels[j].duckAt = at }
            }
        }
    }

    func step(_ ctx: AquariumContext, h: Float) {
        let now = simTime
        let solids = world.movingSolids()
        // round 5: a knock ducks the whole colony (the wave from the struck glass, a few hundred ms across) and keeps
        // every eel down until its own fright clock lets go, so they rise one by one
        for d in ctx.disturbances where d.glassTap != nil && d.time > lastKnock && d.time <= now {
            lastKnock = d.time
            guard let sc = world.scene, let g = d.glassTap else { continue }
            for i in eels.indices {
                let id = Int(truncatingIfNeeded: seed) &* 32 &+ i
                eels[i].knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (now + 7)
                eels[i].duckAt = d.time + Double(simd_distance(eels[i].burrow, g.knock) / max(50, g.sweepSpeed))
            }
        }
        for i in eels.indices {
            var e = eels[i]
            e.t -= h
            let head = e.burrow + SIMD3(0, max(2, e.out * 0.8), 0)
            let th = world.threat(at: head, reach: 16 * k, fishReach: 9 * k, disturbances: ctx.disturbances, now: now, fishMin: 1.2)
            // the album, the net or an animal over the burrow: stay down
            let covered = solids.contains { $0.distance(to: e.burrow + SIMD3(0, 2.5 * k, 0)) < 2 * k }
            eels[i] = e
            if th.level > 0.45 || covered { duck(i, at: now, reason: covered ? "covered" : String(format: "threat %.2f from (%.0f, %.0f, %.0f)", th.level, th.from.x, th.from.y, th.from.z)) }
            e = eels[i]
            if e.duckAt >= 0 && now >= e.duckAt { e.duckAt = -1; eels[i] = e; duck(i, at: now, reason: "wave"); e = eels[i] }
            switch e.mode {
            case .up:
                // sway in place; a dart at a passing speck now and then; reach changes slowly
                e.nextLunge -= h
                if e.nextLunge <= 0 { e.lunge = 1; e.nextLunge = rng.range(3, 14) }
                if rng.unit() < h / 12 { e.wantOut = maxOut * rng.range(0.55, 1) }
                e.out += (e.wantOut - e.out) * min(1, h * 0.5)
            case .ducking:
                // smoothly down: fast at first, easing into the burrow
                e.out = max(0, e.out - h * max(10 * k, e.out * 7))
                if e.out <= 0.01 { e.mode = .hidden; e.out = 0 }
            case .hidden:
                if let r = e.knockRelease {
                    // held down, whatever the neighbours do, until the fright clock lets this one up
                    e.hiddenUntil = max(e.hiddenUntil, r)
                    if now >= r && !covered { e.knockRelease = nil; e.mode = .peek; e.t = rng.range(1.2, 2.8); e.wantOut = 2.1 * k }
                } else if now >= e.hiddenUntil && !covered && th.level < 0.32 {
                    e.mode = .peek; e.t = rng.range(1.2, 2.8)
                    e.wantOut = 2.1 * k
                    if log { print(String(format: "eel %d: peeks at %.2f", i, now)) }
                }
            case .peek:
                // eyes first: only the head out, looking about
                e.out += (e.wantOut - e.out) * min(1, h * 1.5)
                if rng.unit() < h * 1.2 { e.lookWant = rng.range(-1.2, 1.2) }
                if e.t <= 0 { e.mode = .rising; e.wantOut = maxOut * rng.range(0.6, 1) }
            case .rising:
                e.out += min(h * 5 * k, (e.wantOut - e.out) * h * 1.3 + h * 0.8 * k)
                if e.out >= e.wantOut - 0.3 * k { e.mode = .up }
            }
            e.lunge = max(0, e.lunge - h * 3)
            if e.mode != .peek && rng.unit() < h / 4 { e.lookWant = rng.range(-0.4, 0.4) }
            e.look += (e.lookWant - e.look) * min(1, h * 3)
            eels[i] = e
        }
        // the eels come back one at a time: hold back a hidden one while a neighbour is still peeking
        for i in eels.indices where eels[i].mode == .peek {
            // a neighbour about to come up waits a little longer, each by its own amount: they return one by one
            for j in eels.indices where j != i && eels[j].mode == .hidden && simd_distance(eels[i].burrow, eels[j].burrow) < 16 * k
                && eels[j].hiddenUntil < now + 0.05 {
                eels[j].hiddenUntil = now + Double(rng.range(0.3, 1.1))
            }
        }
    }

    func pose(_ i: Int, context: AquariumContext) {
        let e = eels[i]
        let t = Float(simTime)
        e.root.simdPosition = e.burrow
        // facing: into the current at the colony
        let fl = context.flow.flow(at: colonyCentre + SIMD3(0, 8, 0), time: simTime)
        var fwd = SIMD3<Float>(-fl.x, 0, -fl.z)
        if simd_length(fwd) < 0.05 { fwd = SIMD3(1, 0, 0.3) }
        fwd = simd_normalize(fwd + SIMD3(0, 0, 0.6))   // a little toward the glass: we see their faces
        let side = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), fwd))
        let seg = total / Float(NB)
        let below = total - e.out
        var p = SIMD3<Float>(0, -below, 0)
        var joints = [SIMD3<Float>]()
        let solidsNone: [AquariumMovingObstacle] = []
        for j in 0...NB {
            let s = Float(j) * seg
            joints.append(p)
            if j == NB { break }
            var d = SIMD3<Float>(0, 1, 0)
            if s + seg > below {
                // u along the risen part, 0 at the sand ... 1 at the head
                let u = max(0, (s - below)) / max(1e-3, e.out)
                let peekBend: Float = e.mode == .peek || e.out < 4 * k ? 0.3 : 1
                let curl = critterSmooth((u - 0.5) / 0.5) * 1.65 * peekBend + e.lunge * 0.5 * u
                let lean = 0.12 * u + 0.06 * sin(t * 0.4 + e.phase)
                let sway = (0.16 * sin(t * 1.1 - u * 2.4 + e.phase) + 0.05 * sin(t * 2.3 + e.phase * 1.7)) * u + 0.05 * e.look * u
                let th = curl + lean
                d = simd_normalize(SIMD3(0, cos(th), 0) + fwd * sin(th) + side * sway)
            }
            p += d * seg
        }
        // solid: no joint inside a stone or the glass (the eel bends away); under the sand it goes straight down
        for j in 1..<joints.count where joints[j].y > 0.2 {
            let w = joints[j] + e.burrow
            let r = world.resolve(w, radius: 0.5 * k, solids: solidsNone)
            joints[j] = r - e.burrow
        }
        eels[i].joints = joints
        for j in 0..<NB {
            let d = joints[j + 1] - joints[j]
            let nrm = simd_cross(side, simd_normalize(d))
            e.bones[j].simdTransform = creatureBoneTransform(pivot: joints[j], bind: bindFrames[j], now: creatureFrame(d, nrm))
        }
        // hide what is fully underground (no draw)
        e.root.isHidden = e.out < 0.02
    }

    public func followPoint(_ index: Int) -> SIMD3<Float> {
        guard eels.indices.contains(index) else { return colonyCentre + SIMD3(0, 8, 0) }
        return eels[index].burrow + SIMD3(0, 8 * k, 0)
    }
}
