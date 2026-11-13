import Foundation
import SceneKit
import simd

// Round 4 (critters): what every new animal asks of the tank, in one place. The owner's rule for tonight: "we have
// to make sure that these animals can't pass through each other or the environment": every body, foot and tail
// point goes through `resolve`, which pushes it out of the bed, the hardscape, the glass, the album, the net and the
// other animals' boxes (published last frame in `movingObstacles`, flagged `animal`).

final class CritterWorld {
    weak var scene: AquariumScene?
    let scape: AquariumScape?
    let waterline: Float
    weak var society: FishSociety?
    /// The boxes this component published last frame (skipped when it resolves against the animals' boxes).
    var ownBoxes: [SIMD3<Float>] = []
    var published: [SIMD3<Float>] = []

    init(scene: AquariumScene) {
        self.scene = scene
        scape = scene.hardscape as? AquariumScape
        waterline = scene.tank.waterline
    }

    func sand(_ x: Float, _ z: Float) -> Float { scene?.sandHeight(x: x, z: z) ?? 2 }
    func sdf(_ p: SIMD3<Float>) -> Float { scape?.distance(to: p) ?? 1e3 }
    func normal(_ p: SIMD3<Float>) -> SIMD3<Float> { scape?.normal(at: p) ?? SIMD3(0, 1, 0) }

    /// The highest surface (sand or stone) under (x, z) below `from`, and its normal.
    func ground(_ x: Float, _ z: Float, from: Float = 80) -> (y: Float, n: SIMD3<Float>) {
        let s = sand(x, z)
        if let hs = scape {
            var y = from
            while y > s {
                let d = hs.distance(to: SIMD3(x, y, z))
                if d < 0.25 { let q = SIMD3(x, y, z); return (y, hs.normal(at: q)) }
                y -= max(0.3, d * 0.8)
            }
        }
        return (s, SIMD3(0, 1, 0))
    }

    /// The net's hoop and bag as one box (nil: no net in the tank).
    var netBox: AquariumMovingObstacle? {
        guard let n = scene?.net else { return nil }
        let c = n.hoopCenter + n.hoopOrientation.act(SIMD3(0, 0, -n.bagDepth * 0.5))
        return AquariumMovingObstacle(center: c, orientation: n.hoopOrientation,
                                      half: SIMD3(n.hoopHalf.x, n.hoopHalf.y, max(1, n.bagDepth * 0.5)), velocity: n.velocity, falling: false)
    }

    /// Everything solid that moves: the album(s), the net, the other animals (not our own boxes).
    func movingSolids() -> [AquariumMovingObstacle] {
        guard let sc = scene else { return [] }
        var out = sc.sleeveObstacles
        if let n = netBox { out.append(n) }
        for o in sc.movingObstacles where o.animal {
            if ownBoxes.contains(where: { simd_distance_squared($0, o.center) < 1e-4 }) { continue }
            out.append(o)
        }
        return out
    }

    /// Pushes a sphere (centre p, radius r) out of everything solid. `solids` from `movingSolids()` (once per step).
    /// `floorOnly`: only the bed, glass and water surface (cheap; for thin parts that ride on a resolved body).
    func resolve(_ p: SIMD3<Float>, radius r: Float, solids: [AquariumMovingObstacle], floorOnly: Bool = false) -> SIMD3<Float> {
        var q = p
        if !floorOnly {
            for o in solids {
                let d = o.distance(to: q)
                if d < r {
                    // out along the box's local gradient
                    let e: Float = 0.05
                    var g = SIMD3<Float>(o.distance(to: q + SIMD3(e, 0, 0)) - o.distance(to: q - SIMD3(e, 0, 0)),
                                         o.distance(to: q + SIMD3(0, e, 0)) - o.distance(to: q - SIMD3(0, e, 0)),
                                         o.distance(to: q + SIMD3(0, 0, e)) - o.distance(to: q - SIMD3(0, 0, e)))
                    if simd_length(g) < 1e-6 { g = SIMD3(0, 1, 0) }
                    q += simd_normalize(g) * (r - d)
                }
            }
            if let hs = scape {
                for _ in 0..<3 {
                    let d = hs.distance(to: q)
                    if d >= r { break }
                    q += hs.normal(at: q) * (r - d + 0.02)
                }
            }
        }
        q.x = min(72 - 0.8 - r, max(-72 + 0.8 + r, q.x))
        q.z = min(-0.8 - r, max(-55 + 0.8 + r, q.z))
        q.y = min(waterline - r, max(sand(q.x, q.z) + r, q.y))
        return q
    }

    /// The strongest threat near p: the net, a falling or moving album, a fish or another animal coming close, a
    /// startle. 0 nothing ... 1 right on top of it; `from` is where it comes from.
    func threat(at p: SIMD3<Float>, reach: Float, fishReach: Float, disturbances: [AquariumDisturbance], now: Double,
                fishMin: Float = 0) -> (level: Float, from: SIMD3<Float>) {
        var best: (Float, SIMD3<Float>) = (0, p + SIMD3(0, 10, 0))
        func offer(_ l: Float, _ at: SIMD3<Float>) { if l > best.0 { best = (min(1, l), at) } }
        if let n = netBox {
            let d = n.distance(to: p, ahead: 0.6)
            offer(1.2 * (1 - d / (reach * 1.6)), n.center)
        }
        if let sc = scene {
            for o in sc.sleeveObstacles {
                let sp = simd_length(o.velocity)
                if o.falling || sp > 2 { offer(1.1 * (1 - o.distance(to: p, ahead: 0.5) / reach), o.center) }
            }
            for o in sc.movingObstacles where o.animal {
                if ownBoxes.contains(where: { simd_distance_squared($0, o.center) < 1e-4 }) { continue }
                let sp = simd_length(o.velocity)
                if sp > 3 { offer(0.9 * (1 - o.distance(to: p, ahead: 0.5) / fishReach), o.center) }
            }
        }
        if let s = society {
            for f in s.tetras + s.angelfish + s.puffers + s.plecos + s.gouramis + s.bottom + s.community where f.radius >= fishMin {
                let d = simd_distance(f.position + f.velocity * 0.4, p) - f.radius * 0.4
                offer(1 - d / fishReach, f.position)
            }
        }
        for d in disturbances where now - d.time < 1.5 && d.time <= now {
            let d = d.felt(at: p)   // tap the glass (AquariumTapGlass.swift): eels duck, seahorses turn away, all at once
            let dist = simd_distance(d.position, p)
            offer(d.strength * (1 - dist / (reach * 2.5)) * Float(1 - (now - d.time) / 0.8), d.position)
        }
        return (max(0, best.0), best.1)
    }

    /// Publish a soft obstacle for the fish (and the other animals) this frame.
    func publish(center: SIMD3<Float>, half: SIMD3<Float>, orientation: simd_quatf = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)),
                 velocity: SIMD3<Float>) {
        guard let sc = scene else { return }
        // a tiny upward velocity keeps it out of the puffer's new-sleeve list (as the crayfish does)
        sc.animalObstacles.append(AquariumMovingObstacle(center: center, orientation: orientation, half: half,
                                                         velocity: velocity + SIMD3(0, 0.01, 0), falling: false, animal: true))
        published.append(center)
    }

    /// Call at the start of each update: last frame's published boxes become `ownBoxes`.
    func beginFrame() { ownBoxes = published; published.removeAll(keepingCapacity: true) }

    /// Is p hidden from the couch camera by the hardscape?
    func occluded(_ p: SIMD3<Float>) -> Bool {
        guard let hs = scape else { return false }
        let cam = SIMD3<Float>(0, 40.5, 350 / 0.75)
        let dir = simd_normalize(cam - p)
        var t: Float = 1
        while t < 70 {
            let q = p + dir * t
            if q.z > 0 { return false }
            let d = hs.distance(to: q)
            if d < 0.3 { return true }
            t += max(0.5, d * 0.9)
        }
        return false
    }
}

/// The reef's open-sand patch for the eels and the seagrass (`AquariumScene.openSandPatch`, the reef worker's), read by
/// reflection so this branch builds with or without it. nil when the scene has none.
func critterOpenSandPatch(_ scene: AquariumScene) -> (center: SIMD3<Float>, radius: Float)? {
    for c in Mirror(reflecting: scene).children where c.label == "openSandPatch" {
        if let v = c.value as? (center: SIMD3<Float>, radius: Float)? { return v }
        if let v = c.value as? (center: SIMD3<Float>, radius: Float) { return v }
    }
    return nil
}

/// Ground the critters have taken (seagrass clumps, the eel colony, the mantis burrow): later builds keep clear.
/// Reset at the start of `AquariumCritters.install`.
var critterClaims: [(centre: SIMD2<Float>, radius: Float)] = []
func critterClaimed(_ x: Float, _ z: Float, margin: Float = 0) -> Bool {
    critterClaims.contains { simd_length($0.centre - SIMD2(x, z)) < $0.radius + margin }
}

@inline(__always) func critterAngle(_ a: Float, _ b: Float) -> Float {
    var d = a - b
    while d > .pi { d -= 2 * .pi }
    while d < -.pi { d += 2 * .pi }
    return d
}

@inline(__always) func critterSmooth(_ x: Float) -> Float { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

/// Eyes that look at things: a small glossy ball with an iris and a pupil (a procedural texture), turned
/// independently toward targets with saccades. Parent the node into the animal's hierarchy; set `look` each frame.
final class CritterEye {
    let node = SCNNode()
    let ball: SCNNode
    var dir = SIMD3<Float>(1, 0, 0)
    var target = SIMD3<Float>(1, 0, 0)
    var nextSaccade: Double = 0

    static func material(iris: SIMD3<Float>, ring: SIMD3<Float>, pupil: Float = 0.34, glossy: Float = 0.15) -> SCNMaterial {
        let n = 64
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            // equirect: u around, v from the +X pole (front) to the back
            let v = Float(y) / Float(n - 1)
            let r = v          // angular distance from the pupil centre (0 front ... 1 back)
            var c: SIMD3<Float>
            if r < pupil * 0.5 { c = SIMD3(0.01, 0.01, 0.012) }
            else if r < pupil { let f = (r - pupil * 0.5) / (pupil * 0.5); c = iris * (0.55 + 0.6 * f) + SIMD3(repeating: 0.03 * sin(Float(x) * 1.3)) }
            else if r < pupil * 1.25 { c = ring }
            else { c = ring * 0.85 }
            let o = (y * n + x) * 4
            px[o] = UInt8(max(0, min(255, c.x * 255))); px[o + 1] = UInt8(max(0, min(255, c.y * 255)))
            px[o + 2] = UInt8(max(0, min(255, c.z * 255))); px[o + 3] = 255
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = ctx.makeImage()
        m.roughness.contents = NSNumber(value: glossy)
        m.clearCoat.contents = NSNumber(value: 0.6)
        m.metalness.contents = NSNumber(value: 0)
        return m
    }

    /// A sphere of `radius` whose texture's v = 0 pole (the pupil) points down local +X once wrapped.
    init(radius: Float, material: SCNMaterial, segments: Int = 12) {
        let s = SCNSphere(radius: CGFloat(radius))
        s.segmentCount = segments
        s.materials = [material]
        ball = SCNNode(geometry: s)
        // SCNSphere's texture v runs from the +Y pole: turn +Y to +X
        ball.simdOrientation = simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 0, 1))
        node.addChildNode(ball)
        ball.castsShadow = false
    }

    /// Turn toward `want` (in the eye's parent space), quickly (a saccade) with a little lag.
    func look(_ want: SIMD3<Float>, h: Float, speed: Float = 14) {
        target = simd_normalize(want)
        dir = simd_normalize(dir + (target - dir) * min(1, h * speed))
        node.simdOrientation = simd_quatf(from: SIMD3(1, 0, 0), to: dir)
    }
}
