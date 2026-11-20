import Foundation
import SceneKit
import simd

/// The classic aquarium ornament made to look like a real object in a real tank (round 4, rebuilt in the overnight
/// round): a sunken oak chest about 20 cm wide that has sat in the tank for months (planks, iron, brass, biofilm: see
/// `AquariumTreasureChestModel.swift`), half settled into the gravel at a slight tilt with the bed's own gravel banked
/// against its foot, driven off the bubbler's air line.
///
/// The opening is a small physical model, integrated in fixed steps: air gathers under the lid (a bubble or two
/// squeezes out of the seam) until its lift beats the lid's weight and the seal's grip; the seal lets go, the lid
/// swings up on its hinges, slowed by the water, to its stop and rocks there; the escaping air (what leaves per step)
/// becomes the bubbles, a big burst of mixed sizes that boils out and tapers to a thin stream as the pocket caught under
/// the open lid bleeds away; when that no longer holds it the lid sinks, slowly at first, shuts with a thud, bounces
/// a little and puffs silt off the gravel. Openings every 40 to 150 s (seeded, never on a beat); between them a single
/// bubble or two escapes the seam now and then. Bubbles: `AquariumChestBubbles` (its own system and budget).
///
/// For other code: it raises a disturbance at each burst (nearby fish startle; curious fish may read
/// `AquariumScene.treasureChest?.lastBurst` to come and look), it publishes its box as an obstacle every update
/// (`animalObstacles`, so plain steering goes round it and "the album" code ignores it) and a perch on the lid
/// (`perch`) for a crayfish or an octopus. A per-tank prop: `AquariumTankPreset.treasureChest`
/// (`AquariumStageConfig.treasureChest`; `AQ_CHEST=1|0` forces it, `AQ_CHEST_AT=t` forces the first opening).
/// Deterministic: fixed 30 Hz steps from t = 0 (the bubbles at 60 Hz).
///
/// Cost: about 60 k triangles in 7 draw calls while shut (wood, iron, brass for the body and the lid, the gravel bank)
/// plus 3 while open (coins, gems, pearls), opaque, in the shadow and mirror passes like the hardscape; the bubbles one
/// transparent draw. The update is a few microseconds plus the bubbles (at most 460 at the top tier, 220 below).
public final class AquariumTreasureChest: AquariumAnimals {
    public let node = SCNNode()
    private let lid = SCNNode()
    private weak var scene: AquariumScene?
    private let treasureMaterials: [SCNMaterial]
    private var treasureNodes: [SCNNode] = []
    /// Outside size (cm): width, body height, depth.
    public let size = SIMD3<Float>(16, 8.5, 10)
    /// Round 4b: drawn 1.25x (about 20 cm wide), so it reads from the couch.
    public let scale: Float = 1.25
    /// The lid's top in tank cm and its outward normal (closed): somewhere to sit.
    public private(set) var perch: (point: SIMD3<Float>, normal: SIMD3<Float>) = (.zero, SIMD3(0, 1, 0))
    /// Scene time of the last burst (nil before the first): curious fish come and look for a while after it.
    public private(set) var lastBurst: Double?
    /// The lid's angle now (degrees, 0 shut).
    public private(set) var lidAngle: Float = 0
    /// Seconds between openings.
    public var interval: ClosedRange<Float> = 40...150

    private enum Phase { case shut, charging, venting }
    private var phase: Phase = .shut
    private var phaseT: Float = 0
    private var nextOpen: Double = 0
    private var nextSeep: Double = 0
    private var simTime: Double = -1
    private var rng: AquariumRandom
    private let rng0: AquariumRandom
    private let silt: CrayfishSilt
    private let bubbles: AquariumChestBubbles
    private var basePos = SIMD3<Float>(0, 0, 0)
    private var orient = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    // the lid's dynamics: angle (rad) and rate, the air under it (1 = enough to lift it) and the pocket caught under
    // the open lid, the stop it swings to, the share of the escaping air the pocket keeps (sets the hold)
    private var theta: Float = 0, omega: Float = 0
    private var air: Float = 0, pocket: Float = 0
    private var stop: Float = 1.15
    private var keep: Float = 0.55
    private var wasOpen = false
    private var burstAcc: Float = 0, fizzAcc: Float = 0, streamAcc: Float = 0, seamAcc: Float = 0

    /// Install a chest in the scene (needs the default aquascape for placement). Returns nil if there is no room.
    @discardableResult
    public static func install(in scene: AquariumScene, seed: UInt64) -> AquariumTreasureChest? {
        guard let c = AquariumTreasureChest(scene: scene, seed: seed) else { return nil }
        scene.addAnimals(c)
        scene.treasureChest = c
        return c
    }

    init?(scene: AquariumScene, seed: UInt64) {
        guard let hs = scene.scape else { return nil }
        self.scene = scene
        let r = AquariumRandom(seed: seed &+ 0xC4E57).fork("chest")
        rng0 = r; rng = r
        silt = CrayfishSilt(random: r.fork("silt"), medium: scene.medium)
        bubbles = AquariumChestBubbles(random: r.fork("bubbles"), medium: scene.medium, tank: scene.tank, caustics: scene.caustics, device: nil)
        treasureMaterials = [SCNMaterial(), SCNMaterial()]
        node.name = "prop.treasureChest"

        // placement: open gravel toward the back and a side, clear of the stones and wood, the album's spots, the
        // bubbler, the heater, the filter and the plants
        var pr = r.fork("place")
        let tank = scene.tank
        var best: SIMD3<Float>?, bestScore = Float.greatestFiniteMagnitude
        let bub = scene.equipment?.bubbleColumn.base
        let stems = scene.stemObstacles
        let reefKeep = scene.plantBed?.reef?.keepOut ?? []
        let covers = scene.plants?.coverPoints ?? []
        // Round 4b (lead): the chest must be SEEN. Hard rules (solid world) only: the chest's own turned box (lid
        // included) clear of stone and wood (it may sit against them), of every resting album's board volume (from its
        // foot to where it leans, plus 6 cm in front of the foot for the fall), of plant stems, the bubbler, the pipes
        // and the glass. Then score what the couch sees: rays from the camera to points on the chest, blocked by stone,
        // wood or plant stems; prefer the middle distance and the side away from the albums' spots.
        let S = scale
        let half = hs.sleeveSide / 2 + 3
        var passing = 0, nRock = 0, nBoard = 0, nStem = 0
        var yr = r.fork("yaw")
        let yawMag = yr.range(0.25, 0.55)
        // with three or more spots the chest may claim one (the album never lands there again)
        let claimable: [Int?] = hs.landingSpots.count >= 3 ? [nil] + hs.landingSpots.indices.map { Optional($0) } : [nil]
        var skip: Int? = nil
        var bestClaim: Int? = nil
        func inBoard(_ q: SIMD3<Float>) -> Bool {
            for (i, sp) in hs.landingSpots.enumerated() where i != skip {
                let lx = (q.x - sp.base.x) * cos(sp.yaw) - (q.z - sp.base.z) * sin(sp.yaw)
                let lz = (q.x - sp.base.x) * sin(sp.yaw) + (q.z - sp.base.z) * cos(sp.yaw)
                let back = hs.sleeveSide * cos(sp.leanAngle) + 3
                if abs(lx) < half && lz > -back && lz < 6 && q.y < sp.base.y + hs.sleeveSide + 3 { return true }
            }
            return false
        }
        let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)   // true cm (the z scale keeps lines straight)
        func occluded(_ q: SIMD3<Float>) -> Bool {
            let d = cam - q
            var t: Float = 0.04
            while true {
                let pt = q + d * t
                if pt.z > -0.5 { return false }
                if hs.exactDistance(to: pt) < 0.2 { return true }
                for st in stems where pt.y < st.base.y + st.height && pt.y > st.base.y {
                    let dx = pt.x - st.base.x, dz = pt.z - st.base.z
                    if dx * dx + dz * dz < st.radius * st.radius * 0.7 { return true }
                }
                t += 1.6 / simd_length(d)
            }
        }
        for claim in claimable {
        skip = claim
        for z in stride(from: Float(-40), through: -10, by: 3) {
            for ax in stride(from: Float(6), through: 60, by: 3) {
                for sx in [Float(-1), 1] {
                    let x = sx * ax
                    let y = scene.sandHeight(x: x, z: z)
                    let p = SIMD3(x, y, z)
                    let yawT = (x > 0 ? -1 : 1) * yawMag
                    let rot = simd_quatf(angle: yawT, axis: SIMD3(0, 1, 0))
                    var blocked = false
                    for bx in [Float(-8.4), 0, 8.4] { for bz in [Float(-5.4), 0, 5.4] { for by in [Float(2.6), 6, 11.5] where !blocked {
                        let q = p + rot.act(SIMD3(bx, by - 2.4, bz) * S)
                        if hs.exactDistance(to: q) < 0.15 { blocked = true; nRock += 1 } else if inBoard(q) { blocked = true; nBoard += 1 }
                    } } }
                    let wasBlocked = blocked
                    for st in stems where !blocked {
                        let lq = rot.inverse.act(SIMD3(st.base.x - x, 0, st.base.z - z)) / S
                        if abs(lq.x) < 8 + st.radius / S && abs(lq.z) < 5 + st.radius / S { blocked = true }
                    }
                    if blocked && !wasBlocked { nStem += 1 }
                    if let b = bub, simd_length(SIMD2(b.x - x, b.z - z)) < 12 * S { blocked = true }
                    if abs(x) > tank.width / 2 - 9.5 * S || z < -tank.depth + 6.5 * S || z > -6.5 * S { blocked = true }
                    if let eq = scene.equipment, eq.nearPipes(x: x, z: z, within: 11) { blocked = true }
                    if blocked { continue }
                    passing += 1
                    var hidden: Float = 0
                    let probes: [SIMD3<Float>] = [SIMD3(0, 11, 2), SIMD3(-6, 9, 5), SIMD3(6, 9, 5), SIMD3(0, 5, 5.2), SIMD3(-6, 4, 5.2), SIMD3(6, 4, 5.2)]
                    for pr0 in probes where occluded(p + rot.act((pr0 - SIMD3(0, 2.4, 0)) * S)) { hidden += 1 }
                    var score = hidden / Float(probes.count) * 100
                    for (i, spot) in hs.landingSpots.enumerated() where i != claim && abs(spot.base.x - x) < half + 6 { score += 12 }
                    if claim != nil { score += 15 }
                    for k in reefKeep where simd_length(SIMD2(k.centre.x - x, k.centre.z - z)) < k.radius + 10 * S { score += 25 }
                    score += abs(z + 24) * 0.4 + pr.unit() * 2
                    if score < bestScore { bestScore = score; best = p; bestClaim = claim }
                }
            }
        }
        }
        if ProcessInfo.processInfo.environment["AQ_CHEST_LOG"] != nil {
            var nHS = 0, nSV = 0
            for z in stride(from: Float(-44), through: -14, by: 3) { for x in stride(from: Float(-60), through: 60, by: 3) {
                let p = SIMD3(x, scene.sandHeight(x: x, z: z), z)
                if hs.exactDistance(to: p + SIMD3(0, 4, 0)) < 8.5 { nHS += 1 }
                if hs.inSleeveVolume(p + SIMD3(0, 4, 0), margin: 1.5) { nSV += 1 }
            } }
            for q in [SIMD3<Float>(0, 12, -30), SIMD3<Float>(0, 30, -30), SIMD3<Float>(40, 12, -20), SIMD3<Float>(-40, 12, -20)] {
                print("chest: probe \(q) grid \(hs.distance(to: q)) exact \(hs.exactDistance(to: q)) sand \(scene.sandHeight(x: q.x, z: q.z))")
            }
            print("chest: candidates blocked by hardscape \(nHS), by sleeve volumes \(nSV) of 451")
            print("chest: best \(String(describing: best)) score \(bestScore) passing \(passing) rock \(nRock) board \(nBoard) stem \(nStem) stems \(stems.count)") }
        _ = covers
        guard let place = best else { return nil }
        if let c = bestClaim {
            if ProcessInfo.processInfo.environment["AQ_CHEST_LOG"] != nil { print("chest: claims landing spot \(hs.landingSpots[c].name)") }
            hs.removeLandingSpot(named: hs.landingSpots[c].name)
        }
        _ = tank
        basePos = place
        // settled into the gravel at a slight tilt: turned a little to the room, leaning back or to a side
        let yaw = (place.x > 0 ? -1 : 1) * yawMag
        var tr = r.fork("tilt")
        let roll = tr.range(-0.09, 0.09), pitch = tr.range(-0.10, -0.04)
        orient = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: roll, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
        node.simdPosition = place - SIMD3(0, 2.4 * scale, 0)
        node.simdOrientation = orient
        node.simdScale = SIMD3(repeating: scale)

        buildModel(medium: scene.medium)
        buildGravelBank(scene: scene)
        node.addChildNode(silt.node)
        silt.node.simdTransform = simd_inverse(node.simdTransform)   // the silt works in tank cm
        node.addChildNode(bubbles.node)
        bubbles.node.simdTransform = simd_inverse(node.simdTransform)   // so do the bubbles
        bubbles.rich = true
        // compile the pipelines that only show later (the treasure, the bubbles) at load, not at the first opening
        for n in treasureNodes { scene.registerWarmup(n) }
        if let w = bubbles.warmupNode { scene.registerWarmup(w) }
        var fr = r.fork("first")
        nextOpen = Double(fr.range(12, 40))
        nextSeep = Double(fr.range(4, 12))
        let top = node.simdTransform * SIMD4(0, size.y + 3.0, 0, 1)
        perch = (SIMD3(top.x, top.y, top.z), orient.act(SIMD3(0, 1, 0)))
        // solid from now on: fish steer round it, sleeves land against it (part of the scape's distance field)
        let hTop = size.y + 3.2
        let cw = node.simdTransform * SIMD4(0, hTop / 2, 0, 1)
        hs.addPropBox(center: SIMD3(cw.x, cw.y, cw.z), orientation: orient, half: SIMD3(size.x / 2 + 0.2, hTop / 2, size.z / 2 + 0.2) * scale)
    }


    // MARK: Model

    private func buildModel(medium: AquariumMedium) {
        let P = buildParts(seed: rng0)
        let wm = AquariumTreasureChest.chestMaterial(kind: 0, medium: medium)
        let im = AquariumTreasureChest.chestMaterial(kind: 1, medium: medium)
        let bm = AquariumTreasureChest.chestMaterial(kind: 2, medium: medium)
        let gm = treasureMaterials[0]
        gm.lightingModel = .physicallyBased
        gm.diffuse.contents = AQColor.white
        gm.roughness.contents = NSNumber(value: 0.3); gm.metalness.contents = NSNumber(value: 1)
        gm.isDoubleSided = true
        medium.apply(to: gm, fragment: AquariumTreasureChest.treasureFragment)
        gm.setValue(NSNumber(value: 0), forKey: "aq_glint"); gm.setValue(NSNumber(value: 0), forKey: "aq_gem")
        let jm = treasureMaterials[1]
        jm.lightingModel = .physicallyBased
        jm.diffuse.contents = AQColor.white
        jm.roughness.contents = NSNumber(value: 0.04); jm.metalness.contents = NSNumber(value: 0)
        jm.isDoubleSided = true
        medium.apply(to: jm, fragment: AquariumTreasureChest.treasureFragment)
        jm.setValue(NSNumber(value: 0), forKey: "aq_glint"); jm.setValue(NSNumber(value: 1), forKey: "aq_gem")
        let pm = SCNMaterial(); pm.lightingModel = .physicallyBased; pm.diffuse.contents = AQColor.white
        pm.roughness.contents = NSNumber(value: 0.22); pm.metalness.contents = NSNumber(value: 0.05)
        medium.apply(to: pm)

        func add(_ m: AQMesh, _ mat: SCNMaterial, _ name: String, parent: SCNNode) -> SCNNode? {
            if m.vertexCount == 0 { return nil }
            let g = m.geometry()
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.name = name
            parent.addChildNode(n)
            return n
        }
        _ = add(P.wood, wm, "chest.wood", parent: node)
        _ = add(P.iron, im, "chest.iron", parent: node)
        _ = add(P.brass, bm, "chest.brass", parent: node)
        treasureNodes = [add(P.gold, gm, "chest.coins", parent: node), add(P.gems, jm, "chest.gems", parent: node),
                         add(P.pearls, pm, "chest.pearls", parent: node)].compactMap { $0 }
        for n in treasureNodes { n.isHidden = true }
        lid.name = "chest.lid"
        lid.simdPosition = P.hinge
        _ = add(P.lidWood, wm, "chest.lid.wood", parent: lid)
        _ = add(P.lidIron, im, "chest.lid.iron", parent: lid)
        _ = add(P.lidBrass, bm, "chest.lid.brass", parent: lid)
        node.addChildNode(lid)
    }

    /// The bed's own gravel banked against the chest's foot: a patch of the bed (same grid, same material, same
    /// texcoords, so it is the same gravel) raised up to 1.6 cm against the walls and falling to the bed a few cm
    /// out, a touch below the bed at its fringe so the two never fight. Its vertex colour darkens it toward the chest:
    /// the contact shade (the bed's material multiplies it in).
    private func buildGravelBank(scene: AquariumScene) {
        let sand = scene.sand
        guard let bed = sand.node.childNode(withName: "sand.bed", recursively: false), let mat = bed.geometry?.firstMaterial else { return }
        let S = scale
        let tank = scene.tank
        // the footprint at the gravel line, in tank x, z
        let c4 = node.simdTransform * SIMD4(0, 2.4, 0, 1)
        let ctr = SIMD2(c4.x, c4.z)
        let ax4 = node.simdTransform * SIMD4(1, 0, 0, 0)
        let ax = simd_normalize(SIMD2(ax4.x, ax4.z))
        let az = SIMD2(-ax.y, ax.x)
        let half = SIMD2(size.x / 2 + 0.15, size.z / 2 + 0.15) * S
        var nr = rng0.fork("bank")
        let nseed = UInt32(truncatingIfNeeded: nr.next())
        func dist(_ x: Float, _ z: Float) -> (Float, Float) {
            let d = SIMD2(x, z) - ctr
            let l = SIMD2(simd_dot(d, ax), simd_dot(d, az))
            let q = abs(l) - half
            let outside = simd_length(simd_max(q, .zero)) + min(max(q.x, q.y), 0)
            return (outside, atan2(l.y, l.x))
        }
        func bank(_ x: Float, _ z: Float) -> Float {
            let (d, a) = dist(x, z)
            let n1 = AQNoise3.value(SIMD3(cos(a) * 2.2, sin(a) * 2.2, 0), seed: nseed)
            let n2 = AQNoise3.value(SIMD3(x * 0.9, 0, z * 0.9), seed: nseed &+ 5)
            let top = 1.0 + 0.6 * n1 + 0.15 * n2
            let reach = 3.2 + 2.2 * n1
            if d <= 0 { return top }
            let k = 1 - aqSmoothstep(0, reach, d)
            return top * pow(k, 1.5) + (n2 - 0.5) * 0.12 * k
        }
        let step: Float = 0.5
        let ext = max(half.x, half.y) + 6
        let i0 = max(0, Int(((ctr.x - ext) + tank.width / 2) / step)), i1 = min(Int(tank.width / step), Int(((ctr.x + ext) + tank.width / 2) / step) + 1)
        let j0 = max(0, Int(-(ctr.y + ext) / step)), j1 = min(Int(tank.depth / step), Int(-(ctr.y - ext) / step) + 1)
        guard i1 > i0 + 1, j1 > j0 + 1 else { return }
        let nx = i1 - i0 + 1
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), col = [SIMD4<Float>](), raised = [Bool]()
        for j in j0...j1 { for i in i0...i1 {
            let x = -tank.width / 2 + Float(i) * step, z = -Float(j) * step
            let b = bank(x, z)
            let y = sand.baseHeight(x: x, z: z, undulation: false) + b - 0.06
            pos.append(SIMD3(x, y, z))
            uv.append(SIMD2(x / 8, z / 8))   // the bed's texcoords: (x, z) / 8 cm
            let d = max(0, dist(x, z).0)
            let shade = 1 - 0.5 * exp(-d / 1.1)
            col.append(SIMD4(shade, shade, shade, 1))
            raised.append(b > 0.07)
        } }
        var idx = [UInt32]()
        for j in 0..<(j1 - j0) { for i in 0..<(i1 - i0) {
            let a = j * nx + i, b = a + 1, c = a + nx, d = c + 1
            if !(raised[a] || raised[b] || raised[c] || raised[d]) { continue }
            idx += [UInt32(a), UInt32(b), UInt32(c), UInt32(b), UInt32(d), UInt32(c)]
        } }
        guard !idx.isEmpty else { return }
        let nrm = AQGeometry.normals(pos, idx)
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv), AQGeometry.colors(col)],
                            elements: [AQGeometry.element(idx)])
        g.materials = [mat]
        let n = SCNNode(geometry: g)
        n.name = "chest.gravelBank"
        n.categoryBitMask = bed.categoryBitMask
        sand.node.addChildNode(n)
    }

    // MARK: Quality

    /// The frame governor's tier (`AquariumScene.applyPerformanceTier`): the full bubble counts and the refracting
    /// bubble shader only at the top tier. `AQ_CHEST_RICH=0|1` pins it for look development.
    public func applyPerformanceTier(_ tier: Int) {
        if let e = ProcessInfo.processInfo.environment["AQ_CHEST_RICH"] { bubbles.rich = e == "1"; return }
        bubbles.rich = tier == 0
    }

    // MARK: Motion

    public func update(context: AquariumContext) {
        let t = context.time
        if t < simTime || simTime < 0 {
            simTime = 0; rng = rng0; phase = .shut; phaseT = 0; lidAngle = 0; lastBurst = nil
            theta = 0; omega = 0; air = 0; pocket = 0; wasOpen = false
            burstAcc = 0; fizzAcc = 0; streamAcc = 0; seamAcc = 0
            var fr = rng0.fork("first"); nextOpen = forcedFirst ?? Double(fr.range(12, 40)); nextSeep = Double(fr.range(4, 12))
            silt.reset(); bubbles.reset()
            if let e = ProcessInfo.processInfo.environment["AQ_CHEST_RICH"] { bubbles.rich = e == "1" }
        }
        let h = 1.0 / 30
        while simTime + h <= t + 1e-9 {
            simTime += h
            step(Float(h), time: simTime, context: context)
        }
        lidAngle = theta * 180 / Float.pi
        lid.simdEulerAngles = SIMD3(-theta, 0, 0)
        let showTreasure = lidAngle > 1.2
        for n in treasureNodes where n.isHidden == showTreasure { n.isHidden = !showTreasure }
        let glint = NSNumber(value: aqSmoothstep(3, 35, lidAngle))
        for m in treasureMaterials { m.setValue(glint, forKey: "aq_glint") }
        bubbles.writeGeometry(time: simTime)
        // box for steering, every update
        if let sc = scene {
            let c = node.simdTransform * SIMD4(0, size.y / 2 + 0.8, 0, 1)
            sc.animalObstacles.append(AquariumMovingObstacle(center: SIMD3(c.x, c.y, c.z), orientation: orient,
                                                              half: SIMD3(size.x / 2 + 0.5, size.y / 2 + 2.2, size.z / 2 + 0.5) * scale,
                                                              velocity: .zero, falling: false, animal: true))
        }
    }

    private func world(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let w = node.simdTransform * SIMD4(p, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    // the lid's model (radians, seconds): lift per unit of air, submerged weight, the seal's extra grip, how fast air
    // leaves through the gap, water drag (quadratic and linear), the pocket's bleed time
    private static let lift: Float = 34, weight: Float = 9, airEscape: Float = 3.2, pocketBleed: Float = 3.6
    private static let dragQ: Float = 0.35, dragL: Float = 1.2

    /// Bubbles per unit of escaped air (the burst, the fizz of fine bubbles, the stream the pocket bleeds), by tier.
    private var burstPerAir: Float { bubbles.rich ? 520 : 260 }
    private var fizzPerAir: Float { bubbles.rich ? 60 : 20 }
    private var streamPerAir: Float { bubbles.rich ? 150 : 75 }

    private func seamPoint() -> SIMD3<Float> {
        world(SIMD3(rng.range(-size.x / 2 + 1.2, size.x / 2 - 1.2), size.y + 0.15, size.z / 2 + 0.15))
    }

    private func step(_ dt: Float, time: Double, context: AquariumContext) {
        phaseT += dt
        let flow: (SIMD3<Float>) -> SIMD3<Float> = { p in context.flow.flow(at: p, time: time) }
        switch phase {
        case .shut:
            theta = 0; omega = 0
            if time >= nextSeep {
                // between openings: a single bubble, now and then two, squeezes out of the seam
                let n = rng.unit() < 0.3 ? 2 : 1
                for _ in 0..<n { bubbles.emit(at: seamPoint(), count: 1, sizes: 0.05...0.12, spread: SIMD2(0.2, 0.1), kick: 1) }
                nextSeep = time + Double(rng.range(6, 22))
            }
            if time >= nextOpen - 2.4 {
                phase = .charging; phaseT = 0; air = 0
                stop = rng.range(56, 72) * Float.pi / 180
                keep = rng.range(0.68, 0.76)
            }
        case .charging:
            // air gathers; the lid lifts a hair and settles as bubbles squeeze out of the seam
            air = min(1.2, air + dt / 2.5)
            let k = min(1, phaseT / 2.4)
            theta = (0.45 * k + 0.25 * k * max(0, sin(phaseT * 19))) * Float.pi / 180
            seamAcc += dt * (1.0 + 4.0 * k)
            while seamAcc >= 1 {
                seamAcc -= 1
                bubbles.emit(at: seamPoint(), count: 1, sizes: 0.04...0.11, spread: SIMD2(0.3, 0.1), kick: 2)
            }
            if phaseT >= 2.4 {
                // the seal lets go: the burst
                phase = .venting; phaseT = 0; wasOpen = false
                omega = 0.6
                lastBurst = time
                let inside = world(SIMD3(0, size.y - 0.5, 0.5))
                scene?.disturb(AquariumDisturbance(position: inside, strength: 0.35, time: time))
                // the silt that settled on the lid shaken off as it jerks up
                silt.puff(at: world(SIMD3(0, size.y + 3.0, 0.5)), push: orient.act(SIMD3(0, 3, 1.5)), strength: 0.35, time: time, count: 10)
            }
        case .venting:
            let sub = 2
            let hh = dt / Float(sub)
            for _ in 0..<sub {
                let drive = AquariumTreasureChest.lift * (air + pocket)
                let acc = (drive - AquariumTreasureChest.weight) * cos(theta) - AquariumTreasureChest.dragQ * omega * abs(omega) - AquariumTreasureChest.dragL * omega
                omega += acc * hh
                theta += omega * hh
                if theta > stop { theta = stop; if omega > 0 { omega = -0.3 * omega } }
                if theta > 4 * Float.pi / 180 { wasOpen = true }
                if theta < 0 {
                    if wasOpen && omega < -0.25 { thud(time: time, strength: min(1, -omega / 2)) ; wasOpen = false }
                    theta = 0; omega = -0.15 * omega
                }
                let gap = 0.03 + sin(max(0, theta))
                let e = AquariumTreasureChest.airEscape * air * gap * hh
                air -= e
                pocket += keep * e
                let leak = pocket * hh / AquariumTreasureChest.pocketBleed
                pocket -= leak
                burstAcc += (1 - keep) * e * burstPerAir
                fizzAcc += e * fizzPerAir
                streamAcc += leak * streamPerAir
            }
            emitVented()
            if phaseT > 1, theta == 0, abs(omega) < 0.05, pocket < 0.03 {
                phase = .shut; phaseT = 0; air = 0; pocket = 0
                nextOpen = time + Double(rng.range(interval.lowerBound, interval.upperBound))
                nextSeep = time + Double(rng.range(5, 14))
            }
        }
        if silt.count > 0 {
            silt.step(dt: dt, flow: flow, sand: context.sandHeight)
        }
        if bubbles.count > 0 {
            bubbles.step(dt: dt / 2, time: time - Double(dt / 2), flow: flow)
            bubbles.step(dt: dt / 2, time: time, flow: flow)
        }
    }

    /// Turn the air that left this step into bubbles: from the front gap while the lid is barely up, from the whole
    /// opening once it is, from the seam again once it is shut.
    private func emitVented() {
        let deg = theta * 180 / Float.pi
        func vent() -> SIMD3<Float> {
            if deg < 4 { return seamPoint() }
            if deg < 22 { return world(SIMD3(rng.range(-size.x / 2 + 1.4, size.x / 2 - 1.4), size.y - 0.1, size.z / 2 - 0.9 + rng.range(-0.4, 0.4))) }
            return world(SIMD3(rng.range(-size.x / 2 + 1.6, size.x / 2 - 1.6), size.y - 0.2, rng.range(-size.z / 2 + 2.2, size.z / 2 - 1.2)))
        }
        let big = 0.26 + 0.34 * min(1, air * 1.3)
        var n = 0
        while burstAcc >= 1 && n < 30 {
            burstAcc -= 1; n += 1
            bubbles.emit(at: vent(), count: 1, sizes: 0.06...big, spread: SIMD2(0.8, 0.5), kick: 10, skew: 1.15)
        }
        n = 0
        while fizzAcc >= 1 && n < 16 {
            fizzAcc -= 1; n += 1
            bubbles.emit(at: vent(), count: 1, sizes: 0.012...0.03, spread: SIMD2(1.2, 0.8), kick: 5)
        }
        while streamAcc >= 1 {
            streamAcc -= 1
            bubbles.emit(at: vent(), count: 1, sizes: 0.05...0.16, spread: SIMD2(0.6, 0.4), kick: 3, skew: 1.2)
        }
    }

    /// The lid lands: silt off the gravel round the foot, a small startle.
    private func thud(time: Double, strength: Float) {
        let foot = world(SIMD3(0, 0.5, size.z / 2 + 1))
        silt.puff(at: foot, push: orient.act(SIMD3(0, 2, 6)), strength: 0.8 * strength + 0.2, time: time, count: 16)
        silt.puff(at: world(SIMD3(size.x / 2 + 0.5, 0.5, 0)), push: orient.act(SIMD3(5, 2, 0)), strength: 0.5 * strength + 0.1, time: time, count: 10)
        silt.puff(at: world(SIMD3(-size.x / 2 - 0.5, 0.5, 0)), push: orient.act(SIMD3(-5, 2, 0)), strength: 0.5 * strength + 0.1, time: time, count: 10)
        scene?.disturb(AquariumDisturbance(position: foot, strength: 0.15, time: time))
    }

    /// Force the next opening at scene time `t` (look development, `AQ_CHEST_AT`).
    public func openAt(_ t: Double) { nextOpen = t; forcedFirst = t }
    private var forcedFirst: Double?

    // MARK: Mesh helpers

    static func sphere(_ m: inout AQMesh, centre: SIMD3<Float>, radius: Float, colour: SIMD3<Float>) {
        let rings = 8, segs = 14
        let base = UInt32(m.vertexCount)
        for j in 0...rings {
            let th = Float(j) / Float(rings) * Float.pi
            for i in 0...segs {
                let ph = Float(i) / Float(segs) * 2 * Float.pi
                let n = SIMD3<Float>(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
                m.add(centre + n * radius, n, SIMD2(Float(i) / Float(segs), Float(j) / Float(rings)), SIMD4(colour, 1))
            }
        }
        for j in 0..<rings { for i in 0..<segs {
            let a = base + UInt32(j * (segs + 1) + i)
            m.quad(a, a + 1, a + UInt32(segs + 1), a + UInt32(segs + 2))
        } }
    }
}
