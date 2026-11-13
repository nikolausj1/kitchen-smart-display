import Foundation
import SceneKit
import simd

/// Round 4 (extras): the classic aquarium ornament made to look like a real object in a real tank. A small
/// weathered wooden chest (about 16 cm wide) with corroded brass bands, half settled into the gravel at a slight
/// tilt, algae and silt on its top faces, driven off the bubbler's air line: air collects under the lid, a few
/// bubbles leak at the seam, the lid creaks open on its hinge at random intervals (40 to 150 s, seeded, never on a
/// beat), a big burst of bubbles of mixed sizes escapes into the bubbler's own system (they join the flow and burst
/// at the surface), a glint of gold coins and a string of pearls shows inside, and the lid drops shut with a small
/// puff of silt.
///
/// For other code: it raises a disturbance at each burst (nearby fish startle; curious fish may read
/// `AquariumScene.treasureChest?.lastBurst` to come and look), it publishes its box as an obstacle every update
/// (`animalObstacles`, so plain steering goes round it and "the album" code ignores it) and a perch on the lid
/// (`perch`) for a crayfish or an octopus. A per-tank prop: `AquariumTankPreset.treasureChest`
/// (`AquariumStageConfig.treasureChest`; `AQ_CHEST=1|0` forces it). Deterministic: fixed 30 Hz steps from t = 0.
///
/// Cost: about 20 k triangles in four draw calls (wood, brass, coins, pearls), opaque, in the shadow and mirror
/// passes like the hardscape; the update is a few microseconds.
public final class AquariumTreasureChest: AquariumAnimals {
    public let node = SCNNode()
    private let lid = SCNNode()
    private weak var scene: AquariumScene?
    private let goldMaterial: SCNMaterial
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

    private enum Phase { case shut, leaking, opening, open, closing, settle }
    private var phase: Phase = .shut
    private var phaseT: Float = 0
    private var nextOpen: Double = 0
    private var target: Float = 65
    private var holdFor: Float = 2
    private var simTime: Double = -1
    private var rng: AquariumRandom
    private let rng0: AquariumRandom
    private var leakAcc: Float = 0
    private let silt: CrayfishSilt
    private var basePos = SIMD3<Float>(0, 0, 0)
    private var orient = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))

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
        goldMaterial = SCNMaterial()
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
        node.addChildNode(silt.node)
        silt.node.simdTransform = simd_inverse(node.simdTransform)   // the silt works in tank cm
        var fr = r.fork("first")
        nextOpen = Double(fr.range(12, 40))
        let top = node.simdTransform * SIMD4(0, size.y + 3.0, 0, 1)
        perch = (SIMD3(top.x, top.y, top.z), orient.act(SIMD3(0, 1, 0)))
        // solid from now on: fish steer round it, sleeves land against it (part of the scape's distance field)
        let hTop = size.y + 3.2
        let cw = node.simdTransform * SIMD4(0, hTop / 2, 0, 1)
        hs.addPropBox(center: SIMD3(cw.x, cw.y, cw.z), orientation: orient, half: SIMD3(size.x / 2 + 0.2, hTop / 2, size.z / 2 + 0.2) * scale)
    }

    // MARK: Model

    private func buildModel(medium: AquariumMedium) {
        let W = size.x, Hb = size.y, D = size.z
        var wood = AQMesh(), brass = AQMesh(), gold = AQMesh(), pearl = AQMesh()
        var lidWood = AQMesh(), lidBrass = AQMesh()
        var cr = rng0.fork("colour")
        let woodSeed = UInt32(truncatingIfNeeded: cr.next())
        // weathered oak gone grey-brown in water, algae and silt on what faces up
        func woodColour(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ tone: Float) -> SIMD3<Float> {
            let grain = AQNoise3.value(SIMD3(p.x * 0.35, p.y * 4, p.z * 4), seed: woodSeed)
            let rot = AQNoise3.value(p * 0.45 + 7, seed: woodSeed &+ 5)
            let fine = AQNoise3.value(SIMD3(p.x * 0.9, p.y * 14, p.z * 14), seed: woodSeed &+ 11)
            var c = SIMD3<Float>(0.085, 0.052, 0.030) * (0.45 + 0.8 * grain) * (0.8 + 0.4 * fine) * tone * (0.7 + 0.5 * rot)
            // the inside faces: dark, out of the light
            let inward = simd_dot(n, -simd_normalize(SIMD3(p.x, 0, p.z) + SIMD3(0.001, 0, 0)))
            if inward > 0.6 && p.y > 0.9 { c *= 0.35 }
            // worn, lighter edges where the stain has gone
            let edge = max(aqSmoothstep(W / 2 - 0.5, W / 2, abs(p.x)), aqSmoothstep(D / 2 - 0.5, D / 2, abs(p.z)))
            c = simd_mix(c, SIMD3(0.16, 0.12, 0.08), SIMD3(repeating: edge * 0.45 * (0.5 + 0.5 * fine)))
            let up = aqSmoothstep(0.35, 0.9, n.y)
            let blot = AQNoise3.value(p * 0.9, seed: woodSeed &+ 3)
            c = simd_mix(c, simd_mix(SIMD3(0.07, 0.11, 0.035), SIMD3(0.15, 0.13, 0.085), SIMD3(repeating: blot)), SIMD3(repeating: up * (0.55 + 0.4 * blot)))
            // green streaks down the sides from the top, darker near the gravel
            let side = (1 - abs(n.y)) * aqSmoothstep(Hb * 0.55, Hb, p.y) * aqSmoothstep(0.55, 0.8, blot)
            c = simd_mix(c, SIMD3(0.08, 0.12, 0.05), SIMD3(repeating: side * 0.5))
            c *= 0.7 + 0.3 * aqSmoothstep(0, 3.5, p.y)
            return c
        }
        func brassColour(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> SIMD3<Float> {
            let v = AQNoise3.value(p * 1.4, seed: woodSeed &+ 9)
            let base = SIMD3<Float>(0.36, 0.27, 0.12)       // old brass, dark
            let verd = SIMD3<Float>(0.17, 0.22, 0.16)       // verdigris under silt
            var c = simd_mix(base * 0.65, verd, SIMD3(repeating: aqSmoothstep(0.45, 0.8, v) * 0.7))
            c = simd_mix(c, SIMD3(0.12, 0.10, 0.07), SIMD3(repeating: aqSmoothstep(0.5, 0.9, n.y) * 0.4))
            // rust run down from the studs and edges
            let streak = aqSmoothstep(0.6, 0.85, AQNoise3.value(SIMD3(p.x * 6, p.y * 0.6, p.z * 6), seed: woodSeed &+ 13))
            c = simd_mix(c, SIMD3(0.20, 0.09, 0.04), SIMD3(repeating: streak * 0.6))
            return c
        }
        // body planks: three per wall, small gaps, each its own tone
        let t: Float = 0.8
        for k in 0..<3 {
            let y0 = Float(k) * Hb / 3, h = Hb / 3 - 0.12
            for (zc, nz) in [(D / 2 - t / 2, Float(1)), (-D / 2 + t / 2, -1)] {
                let tone = cr.range(0.8, 1.15)
                AquariumTreasureChest.box(&wood, centre: SIMD3(0, y0 + h / 2, zc), half: SIMD3(W / 2, h / 2, t / 2), sub: 6) { p, n in woodColour(p, n, tone) }
                _ = nz
            }
            for xc in [-W / 2 + t / 2, W / 2 - t / 2] {
                let tone = cr.range(0.8, 1.15)
                AquariumTreasureChest.box(&wood, centre: SIMD3(xc, y0 + h / 2, 0), half: SIMD3(t / 2, h / 2, D / 2 - t), sub: 4) { p, n in woodColour(p, n, tone) }
            }
        }
        AquariumTreasureChest.box(&wood, centre: SIMD3(0, t / 2, 0), half: SIMD3(W / 2 - t, t / 2, D / 2 - t), sub: 4) { p, n in woodColour(p, n, 0.6) }
        // brass: two vertical bands round the body, corner brackets, the lock plate
        for bx in [-W * 0.32, 0, W * 0.32] {
            for zc in [D / 2 + 0.08, -D / 2 - 0.08] {
                AquariumTreasureChest.box(&brass, centre: SIMD3(bx, Hb / 2, zc), half: SIMD3(0.45, Hb / 2, 0.1), sub: 3) { p, n in brassColour(p, n) }
            }
        }
        for xs in [Float(-1), 1] { for zs in [Float(-1), 1] {
            AquariumTreasureChest.box(&brass, centre: SIMD3(xs * (W / 2 - 0.2), Hb / 2, zs * (D / 2 - 0.2)), half: SIMD3(0.35, Hb / 2 + 0.05, 0.35), sub: 2) { p, n in brassColour(p, n) }
        } }
        AquariumTreasureChest.box(&brass, centre: SIMD3(0, Hb - 1.5, D / 2 + 0.22), half: SIMD3(1.1, 1.3, 0.12), sub: 3) { p, n in brassColour(p, n) * 0.9 }
        // studs along the bands and the corner caps
        for bx in [-W * 0.32, W * 0.32] { for sy in stride(from: Float(1.2), through: Hb - 0.8, by: 2.3) {
            AquariumTreasureChest.sphere(&brass, centre: SIMD3(bx, sy, D / 2 + 0.2), radius: 0.16, colour: SIMD3(0.24, 0.20, 0.12))
        } }
        for xs in [Float(-1), 1] { for zs in [Float(-1), 1] {
            AquariumTreasureChest.box(&brass, centre: SIMD3(xs * (W / 2 - 0.5), Hb - 0.6, zs * (D / 2 - 0.5)), half: SIMD3(0.7, 0.7, 0.7), sub: 2) { p, n in brassColour(p, n) * 0.85 }
        } }
        // gravel heaped against the foot (the chest stands 2.4 cm deep: sand level is local y 2.4)
        var gravel = AQMesh()
        var grr = rng0.fork("heap")
        let segs = 56
        for i in 0...segs {
            let a = Float(i) / Float(segs) * 2 * Float.pi
            let dir = SIMD3<Float>(cos(a), 0, sin(a))
            // a rounded rectangle round the box
            let ex = W / 2 + 0.1, ez = D / 2 + 0.1
            let tq = max(abs(cos(a)) / ex, abs(sin(a)) / ez)
            let edgeP = dir / tq
            for (k, (out, h)) in [(Float(0), Float(3.3)), (1.2, 2.95), (2.8, 2.45)].enumerated() {
                let p = edgeP + dir * out + SIMD3(0, h + grr.range(-0.12, 0.12), 0)
                let tone = grr.range(0.6, 1.1)
                let col = simd_mix(SIMD3<Float>(0.30, 0.25, 0.18), SIMD3(0.20, 0.20, 0.19), SIMD3(repeating: grr.unit())) * tone
                gravel.add(p, simd_normalize(SIMD3(dir.x * 0.6, 1, dir.z * 0.6)), SIMD2(0, 0), SIMD4(col, 1))
                _ = k
            }
        }
        for i in 0..<segs { for k in 0..<2 {
            let a = UInt32(i * 3 + k), b = UInt32((i + 1) * 3 + k)
            gravel.quad(a, a + 1, b, b + 1)
        } }
        wood.append(gravel)
        AquariumTreasureChest.box(&brass, centre: SIMD3(0, Hb - 1.6, D / 2 + 0.26), half: SIMD3(0.25, 0.4, 0.05), sub: 1) { _, _ in SIMD3(0.04, 0.04, 0.035) }
        // the lid: a shallow barrel arc of slats hinged at the back top edge; built in the lid's frame (origin at
        // the hinge, closed pose), so the hinge is a rotation about x
        let rise: Float = 3.2, slats = 7
        let R = (D * D / 4 + rise * rise) / (2 * rise)
        let phi = asin(D / 2 / R)
        func arcPoint(_ a: Float, _ rr: Float) -> SIMD3<Float> {   // a: -phi (back) ... phi (front)
            SIMD3(0, Hb - (R - rise) + rr * cos(a), rr * sin(a))
        }
        let hinge = SIMD3<Float>(0, Hb, -D / 2)
        for s in 0..<slats {
            let a0 = -phi + 2 * phi * Float(s) / Float(slats), a1 = -phi + 2 * phi * Float(s + 1) / Float(slats)
            let am = (a0 + a1) / 2
            let c = arcPoint(am, R - t / 2) - hinge
            let nrm = SIMD3<Float>(0, cos(am), sin(am))
            let tang = SIMD3<Float>(0, -sin(am), cos(am))
            let len = 2 * R * sin((a1 - a0) / 2) - 0.1
            let tone = cr.range(0.8, 1.15)
            AquariumTreasureChest.orientedBox(&lidWood, centre: c, axes: (SIMD3(1, 0, 0), nrm, tang), half: SIMD3(W / 2, t / 2, len / 2), sub: 5) { p, n in
                woodColour(p + hinge, n, tone)
            }
            for bx in [-W * 0.3, W * 0.3] {
                AquariumTreasureChest.orientedBox(&lidBrass, centre: c + nrm * (t / 2 + 0.08) + SIMD3(bx, 0, 0), axes: (SIMD3(1, 0, 0), nrm, tang),
                                                  half: SIMD3(0.45, 0.1, len / 2 + 0.06), sub: 2) { p, n in brassColour(p + hinge, n) }
            }
        }
        // the lid's end boards
        for xs in [Float(-1), 1] {
            AquariumTreasureChest.box(&lidWood, centre: SIMD3(xs * (W / 2 - t / 2), rise * 0.45, D / 2) , half: SIMD3(t / 2, rise * 0.45, D / 2 - 0.2), sub: 3) { p, n in
                woodColour(p + hinge, n, 0.9)
            }
        }
        // the hasp on the lid's front edge
        let front = arcPoint(phi, R) - hinge
        AquariumTreasureChest.box(&lidBrass, centre: front + SIMD3(0, -0.9, 0.15), half: SIMD3(0.5, 1.1, 0.1), sub: 2) { p, n in brassColour(p, n) }
        // inside: a heap of coins and a string of pearls draped over the front
        var gr = rng0.fork("coins")
        for _ in 0..<36 {
            let u = gr.range(-1, 1), v = gr.range(-1, 1)
            let hgt = (1 - 0.7 * (u * u + v * v)) * 3.0
            let c = SIMD3(u * (W / 2 - 1.8), Hb - 1.8 + hgt + gr.range(-0.3, 0.3), v * (D / 2 - 1.8))
            let n = simd_normalize(SIMD3(gr.gauss() * 0.35, 1, gr.gauss() * 0.35))
            AquariumTreasureChest.disc(&gold, centre: c, normal: n, radius: gr.range(0.55, 0.75), thick: 0.14, colour: SIMD3(0.95, 0.72, 0.32) * gr.range(0.8, 1.05))
        }
        for k in 0..<22 {
            let f = Float(k) / 21
            let x = -3 + 6 * f
            let sag = sin(f * Float.pi)
            let c = SIMD3<Float>(x, Hb - 0.1 - 1.6 * sag + (f > 0.45 && f < 0.75 ? 0.0 : 0.5), D / 2 - 0.9 + 0.9 * sag)
            AquariumTreasureChest.sphere(&pearl, centre: c, radius: 0.34, colour: SIMD3(0.88, 0.84, 0.80))
        }

        func node(_ m: AQMesh, _ mat: SCNMaterial, _ name: String, parent: SCNNode) {
            var mm = m
            if mm.vertexCount == 0 { return }
            let g = mm.geometry()
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.name = name
            parent.addChildNode(n)
        }
        let wm = SCNMaterial(); wm.lightingModel = .physicallyBased; wm.diffuse.contents = AQColor.white
        wm.roughness.contents = NSNumber(value: 0.85); wm.metalness.contents = NSNumber(value: 0)
        wm.isDoubleSided = true
        medium.apply(to: wm)
        let bm = SCNMaterial(); bm.lightingModel = .physicallyBased; bm.diffuse.contents = AQColor.white
        bm.roughness.contents = NSNumber(value: 0.6); bm.metalness.contents = NSNumber(value: 0.55)
        bm.isDoubleSided = true
        medium.apply(to: bm)
        let gm = goldMaterial; gm.lightingModel = .physicallyBased; gm.diffuse.contents = AQColor.white
        gm.roughness.contents = NSNumber(value: 0.28); gm.metalness.contents = NSNumber(value: 1)
        gm.emission.contents = AQColor.aq(0.9, 0.65, 0.25); gm.emission.intensity = 0
        medium.apply(to: gm)
        let pm = SCNMaterial(); pm.lightingModel = .physicallyBased; pm.diffuse.contents = AQColor.white
        pm.roughness.contents = NSNumber(value: 0.22); pm.metalness.contents = NSNumber(value: 0.1)
        medium.apply(to: pm)
        node(wood, wm, "chest.wood", parent: self.node)
        node(brass, bm, "chest.brass", parent: self.node)
        node(gold, gm, "chest.coins", parent: self.node)
        node(pearl, pm, "chest.pearls", parent: self.node)
        lid.name = "chest.lid"
        lid.simdPosition = hinge
        node(lidWood, wm, "chest.lid.wood", parent: lid)
        node(lidBrass, bm, "chest.lid.brass", parent: lid)
        self.node.addChildNode(lid)
    }

    // MARK: Motion

    public func update(context: AquariumContext) {
        let t = context.time
        if t < simTime || simTime < 0 {
            simTime = 0; rng = rng0; phase = .shut; phaseT = 0; lidAngle = 0; lastBurst = nil
            var fr = rng0.fork("first"); nextOpen = forcedFirst ?? Double(fr.range(12, 40)); silt.reset()
        }
        let h = 1.0 / 30
        while simTime + h <= t + 1e-9 {
            simTime += h
            step(Float(h), time: simTime, context: context)
        }
        lid.simdEulerAngles = SIMD3(-lidAngle * Float.pi / 180, 0, 0)
        let open = phase == .open || phase == .opening
        goldMaterial.emission.intensity = open ? CGFloat(0.12 + 0.22 * pow(max(0, sin(Float(t) * 7.3) * sin(Float(t) * 3.1)), 2)) : 0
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

    private func step(_ dt: Float, time: Double, context: AquariumContext) {
        phaseT += dt
        let seam = world(SIMD3(0, size.y + 0.3, size.z / 2 - 0.3))
        switch phase {
        case .shut:
            lidAngle = 0
            if time >= nextOpen - 2.5 { phase = .leaking; phaseT = 0 }
        case .leaking:
            // the lid lifts a hair as the air gathers; a few bubbles squeeze out of the seam
            lidAngle = 0.6 * phaseT / 2.5 + 0.5 * sin(phaseT * 23) * phaseT / 2.5
            leakAcc += dt * (1.5 + 3 * phaseT)
            while leakAcc >= 1 {
                leakAcc -= 1
                scene?.equipment?.releaseBurst(at: seam + SIMD3(rng.range(-5, 5), 0, 0), count: 1, sizes: 0.03...0.09, spread: 0.3)
            }
            if phaseT >= 2.5 {
                phase = .opening; phaseT = 0
                target = rng.range(52, 72); holdFor = rng.range(1.2, 2.4)
            }
        case .opening:
            // creaks open: fast, a little past, back (underdamped)
            // heavy: it hesitates as the seam lets go, then the air shoves it up and it swings past and back
            let k = min(1, phaseT / 0.7)
            let e = k < 0.2 ? 0.04 * (k / 0.2) : 1 - pow(1 - (k - 0.2) / 0.8, 2.4)
            lidAngle = target * e + (k >= 1 ? 0 : 6 * sin(k * Float.pi) * (1 - k))
            if phaseT >= 0.14 && phaseT < 0.14 + dt * 1.5 {
                // the burst: most of the air at once, mixed sizes
                let inside = world(SIMD3(0, size.y - 0.5, 0.5))
                scene?.equipment?.releaseBurst(at: inside, count: 55, sizes: 0.04...0.42, spread: 3.2)
                lastBurst = time
                scene?.disturb(AquariumDisturbance(position: inside, strength: 0.35, time: time))
            }
            if phaseT >= 0.7 { phase = .open; phaseT = 0 }
        case .open:
            lidAngle = target + 3 * sin(phaseT * 2.6) * exp(-phaseT * 1.2) + 0.8 * sin(phaseT * 9.0) * exp(-phaseT * 2.5)
            if phaseT < 0.8, rng.unit() < dt * 30 {
                scene?.equipment?.releaseBurst(at: world(SIMD3(rng.range(-5, 5), size.y - 0.5, rng.range(-2, 3))), count: 2, sizes: 0.03...0.2, spread: 1.5)
            }
            if phaseT >= holdFor { phase = .closing; phaseT = 0 }
        case .closing:
            // drops shut under its own weight
            let k = min(1, phaseT / 0.38)
            lidAngle = target * (1 - k * k * k)
            if k >= 1 {
                phase = .settle; phaseT = 0
                let foot = world(SIMD3(0, 0.5, size.z / 2 + 1))
                silt.puff(at: foot, push: orient.act(SIMD3(0, 2, 6)), strength: 0.8, time: time, count: 16)
                silt.puff(at: world(SIMD3(size.x / 2 + 0.5, 0.5, 0)), push: orient.act(SIMD3(5, 2, 0)), strength: 0.5, time: time, count: 10)
                silt.puff(at: world(SIMD3(-size.x / 2 - 0.5, 0.5, 0)), push: orient.act(SIMD3(-5, 2, 0)), strength: 0.5, time: time, count: 10)
                scene?.disturb(AquariumDisturbance(position: foot, strength: 0.15, time: time))
            }
        case .settle:
            lidAngle = 3.5 * exp(-phaseT * 11) * abs(sin(phaseT * 22))
            if phaseT > 0.6 {
                phase = .shut; phaseT = 0; lidAngle = 0
                nextOpen = time + Double(rng.range(interval.lowerBound, interval.upperBound))
            }
        }
        if silt.count > 0 {
            silt.step(dt: dt, flow: { p in context.flow.flow(at: p, time: time) }, sand: context.sandHeight)
        }
    }

    /// Force the next opening at scene time `t` (look development, `AQ_CHEST_AT`).
    public func openAt(_ t: Double) { nextOpen = t; forcedFirst = t }
    private var forcedFirst: Double?

    // MARK: Mesh helpers

    /// An axis-aligned box with each face subdivided `sub` times, coloured per vertex.
    static func box(_ m: inout AQMesh, centre: SIMD3<Float>, half: SIMD3<Float>, sub: Int, colour: (SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float>) {
        orientedBox(&m, centre: centre, axes: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), half: half, sub: sub, colour: colour)
    }

    static func orientedBox(_ m: inout AQMesh, centre: SIMD3<Float>, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), half: SIMD3<Float>, sub: Int,
                            colour: (SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float>) {
        let A = [axes.0, axes.1, axes.2]
        let n = max(1, sub)
        // faces: normal axis index and sign
        for (ai, s) in [(0, Float(1)), (0, -1), (1, 1), (1, -1), (2, 1), (2, -1)] {
            let u = (ai + 1) % 3, v = (ai + 2) % 3
            let nrm = A[ai] * s
            let base = UInt32(m.vertexCount)
            for j in 0...n { for i in 0...n {
                let fu = Float(i) / Float(n) * 2 - 1, fv = Float(j) / Float(n) * 2 - 1
                let p = centre + A[ai] * (s * half[ai]) + A[u] * (fu * half[u]) + A[v] * (fv * half[v] * s)
                m.add(p, nrm, SIMD2(Float(i) / Float(n), Float(j) / Float(n)), SIMD4(colour(p, nrm), 1))
            } }
            for j in 0..<n { for i in 0..<n {
                let a = base + UInt32(j * (n + 1) + i)
                m.quad(a, a + 1, a + UInt32(n + 1), a + UInt32(n + 2))
            } }
        }
    }

    static func disc(_ m: inout AQMesh, centre: SIMD3<Float>, normal: SIMD3<Float>, radius: Float, thick: Float, colour: SIMD3<Float>) {
        let t1 = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        let t2 = simd_cross(normal, t1)
        let sides = 10
        let top = UInt32(m.vertexCount)
        m.add(centre + normal * thick / 2, normal, SIMD2(0.5, 0.5), SIMD4(colour, 1))
        for k in 0...sides {
            let a = Float(k) / Float(sides) * 2 * Float.pi
            m.add(centre + normal * thick / 2 + (t1 * cos(a) + t2 * sin(a)) * radius, normal, SIMD2(0.5, 0.5), SIMD4(colour, 1))
        }
        for k in 0..<sides { m.tri(top, top + UInt32(k + 1), top + UInt32(k + 2)) }
        let ring = UInt32(m.vertexCount)
        for k in 0...sides {
            let a = Float(k) / Float(sides) * 2 * Float.pi
            let r = t1 * cos(a) + t2 * sin(a)
            m.add(centre + normal * thick / 2 + r * radius, r, SIMD2(0, 0), SIMD4(colour * 0.8, 1))
            m.add(centre - normal * thick / 2 + r * radius, r, SIMD2(0, 1), SIMD4(colour * 0.8, 1))
        }
        for k in 0..<sides { let a = ring + UInt32(k * 2); m.quad(a, a + 2, a + 1, a + 3) }
    }

    static func sphere(_ m: inout AQMesh, centre: SIMD3<Float>, radius: Float, colour: SIMD3<Float>) {
        let rings = 6, segs = 10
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
