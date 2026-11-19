import Foundation
import SceneKit
import simd

// Round 4 (critters): a peacock mantis shrimp (Odontodactylus scyllarus), 17 cm at 1.8x, for close-up detail. Hybrid like
// the crayfish: the generated body (`creatures/mantis`, Meshy: the green armour with orange and blue trim and the tail
// fan) on a carapace bone, four abdominal bones and the fan; procedural stalked eyes that turn independently (the
// trinocular eyes: a dark midband and three pseudopupils), antennules, flicking antennal scales, the red walking
// legs and the folded raptorial clubs.
//
// It lives in a burrow in the sand at the foot of the rock (a dark mouth ringed with rubble): most of the time only
// the eyes on their stalks show at the mouth, turning about. It comes out and scuttles round its patch, stops to
// tidy the doorway (pushes the gravel with its claws, a puff of silt), and now and then strikes: at a little shell
// near the burrow, or at the front glass (a cavitation flash and a tiny bubble). Frightened (the net, the album, a
// big animal coming straight at it) it shoots back into the burrow. Solid: the bed, the stone, the glass, the
// album, the net, the other animals. Fixed 30 Hz steps from t = 0, seeded.

public final class AquariumMantisShrimp: AquariumAnimals, AquariumCritterFollow {
    public let node = SCNNode()
    let world: CritterWorld
    let k: Float
    let seed: UInt64
    var rng: AquariumRandom
    let asset: CreatureAsset
    let tv: Bool
    public var log = ProcessInfo.processInfo.environment["AQ_MANTIS_LOG"] != nil
    public private(set) var triangleCount = 0

    // rig
    let model = SCNNode()
    let body = SCNNode()
    var bones: [SCNNode] = []
    var bindFrames: [simd_float3x3] = []
    var pivots: [SIMD3<Float>] = []
    let abdPivots: [SIMD3<Float>] = [SIMD3(0, 1.2, 0), SIMD3(-2.6, 1.0, 0), SIMD3(-5.2, 0.85, 0), SIMD3(-7.8, 0.7, 0), SIMD3(-9.9, 0.6, 0)]
    var legs: [(hip: SIMD3<Float>, upper: Int, lower: Int, side: Float, phase: Float)] = []
    var claws: [(base: SIMD3<Float>, merus: Int, club: Int, side: Float)] = []
    var scales: [(base: SIMD3<Float>, bone: Int, side: Float)] = []
    var antennules: [(base: SIMD3<Float>, bone: Int, side: Float)] = []
    var eyes: [(node: SCNNode, stalk: SCNNode, eye: CritterEye, base: SIMD3<Float>, side: Float)] = []
    var eyeWant: [SIMD3<Float>] = [SIMD3(1, 0.2, -0.4), SIMD3(1, 0.2, 0.4)]
    var nextSaccade: [Double] = [0, 0]
    var front: Float = 5
    var tail: Float = -12
    var belly: Float = 0.4

    // the burrow, the shell, the effects
    public private(set) var burrow = SIMD3<Float>.zero
    var burrowDir: Float = 0           // yaw the burrow mouth faces (out)
    var shell = SIMD3<Float>.zero
    let shellNode = SCNNode()
    let flash = SCNNode()
    let bubble = SCNNode()
    var silt: CrayfishSilt?

    enum Mode: String { case den, emerge, forage, walk, tidy, cock, strike, recoil, home, flee }
    var mode = Mode.den
    /// Round 5: after a knock, the scene time the fright clock lets it leave the burrow (nil: no knock hold), and the last knock seen.
    var knockRelease: Double?
    var lastKnock: Double = -1
    /// Sunk into the burrow (only the eyes show): for the render tool's hidden count.
    public var position: SIMD3<Float> { pos }
    public var inBurrow: Bool { mode == .den && sink > 0.9 }
    var t: Float = 0
    var pos = SIMD3<Float>.zero, vel = SIMD3<Float>.zero
    var yaw: Float = 0, pitch: Float = 0
    var yawWant: Float?
    var sink: Float = 1                // 1 in the burrow (eyes only) ... 0 out on the sand
    var goal = SIMD3<Float>.zero
    var strikeTarget = SIMD3<Float>.zero
    var strikes = 0
    var strikePhase: Float = 0
    var push: Float = 0
    var gait: Float = 0
    var scalePhase: Float = 0
    var flashT: Float = 9
    var bubbleT: Float = 9
    var bubblePos = SIMD3<Float>.zero
    var shellHome = SIMD3<Float>.zero
    var strikeAtShell = false
    var shellVel = SIMD3<Float>.zero, shellSpin: Float = 0, shellAngle: Float = 0
    var lastDisturb: Double = -1
    var simTime: Double = 0
    var sinceOut: Float = 0

    init?(scene: AquariumScene, scale: Float, seed: UInt64, world: CritterWorld) {
        guard let a = CreatureAsset.load("mantis") else { return nil }
        asset = a
        self.world = world
        k = scale / 1.8
        self.seed = seed
        rng = scene.random.fork("mantis.\(seed)")
        tv = scene.baseQuality.renderScale < 1
        node.name = "mantis"
        front = a.num("front") ?? 5; tail = a.num("tail") ?? -12; belly = a.num("bellyY") ?? 0.4
        guard placeBurrow(scene: scene) else { print("Aquarium: mantis: no burrow spot"); return nil }
        build()
        model.simdScale = SIMD3(repeating: k)
        body.addChildNode(model)
        node.addChildNode(body)
        node.addChildNode(burrowMouth())
        buildShell()
        buildEffects()
        let s = CrayfishSilt(random: rng.fork("silt"), medium: scene.medium)
        node.addChildNode(s.node)
        silt = s
        // the silt's sprites exist only after a first puff: make one now for the warm-up clone, then clear it
        s.puff(at: burrow + SIMD3(0, 0.3, 0), push: .zero, strength: 0.3, time: 0, count: 4)
        s.rebuild()
        scene.registerWarmup(s.node)
        reset()
    }

    // MARK: - Place

    func placeBurrow(scene: AquariumScene) -> Bool {
        let keep = scene.plantBed?.reef?.keepOut ?? []
        // at the foot of a rock, on visible sand, facing the glass; clear of the anemones
        var best: (SIMD3<Float>, Float)?
        var x: Float = -60
        while x <= 60 {
            var z: Float = -34
            while z <= -7 {
                let p = SIMD3(x, world.sand(x, z), z)
                let d = world.sdf(p + SIMD3(0, 2, 0))
                if d > 2.5 && d < 14 && !keep.contains(where: { simd_length(SIMD2($0.centre.x - x, $0.centre.z - z)) < $0.radius + 5 })
                    && !world.occluded(p + SIMD3(0, 2, 0)) && !critterClaimed(x, z, margin: 9) {
                    // room in front of it (toward the glass) to forage
                    let open = world.sdf(p + SIMD3(0, 3, 6)) > 4
                    let score = (open ? 10 : 0) - abs(d - 5) * 0.5 - abs(z + 9) * 0.6 - abs(x) * 0.05 + rng.unit()
                    if best == nil || score > best!.1 { best = (p, score) }
                }
                z += 2
            }
            x += 3
        }
        guard let b = best else { return false }
        burrow = b.0
        burrowDir = -.pi / 2   // the mouth faces +z (the glass): nose +X turned to +Z
        // the shell lies a little in front and to one side
        let side: Float = rng.unit() < 0.5 ? -1 : 1
        shell = SIMD3(burrow.x + side * 9 * k, 0, burrow.z + 6 * k)
        shell.y = world.sand(shell.x, shell.z)
        shellHome = shell
        return true
    }

    // MARK: - Build

    func build() {
        var m = CreatureMesh()
        bindFrames = []; pivots = []
        func bone(_ n: String, _ p: SIMD3<Float>, _ d: SIMD3<Float>, _ up: SIMD3<Float> = SIMD3(0, 1, 0)) -> Int {
            let i = m.bone(n, p); bindFrames.append(creatureFrame(d, up)); pivots.append(p); return i
        }
        let car = bone("carapace", .zero, SIMD3(1, 0, 0))
        var abd = [Int]()
        for (j, p) in abdPivots.enumerated() { abd.append(bone("abd\(j)", p, SIMD3(-1, 0, 0))) }
        let map = [car] + abd
        m.addImported(asset) { map[min(5, $0)] }
        let mc = asset.color("meanColor") ?? SIMD4(0.2, 0.4, 0.1, 1)
        _ = mc
        m.toSecond = true
        let red = SIMD4<Float>(0.75, 0.12, 0.05, 1)
        // walking legs: three pairs under the back of the thorax, red, two segments
        let half = asset.num("halfWidth") ?? 1.6
        for (pi, x) in [Float(-0.6), -1.6, -2.6].enumerated() {
            for sg: Float in [-1, 1] {
                let hip = SIMD3<Float>(x, belly + 0.35, sg * half * 0.6)
                let out = simd_normalize(SIMD3<Float>(0, 0, sg))
                let bu = bone("legU\(pi)\(sg)", hip, out), bl = bone("legL\(pi)\(sg)", hip + out * 1.3, SIMD3(0, -1, 0), SIMD3(1, 0, 0))
                legs.append((hip, bu, bl, sg, Float(pi) * 2.1 + (sg > 0 ? .pi : 0)))
                m.limb([hip, hip + out * 0.65, hip + out * 1.3], radii: [SIMD2(0.16, 0.16), SIMD2(0.14, 0.14), SIMD2(0.12, 0.12)], up: SIMD3(0, 1, 0),
                       color: { _ in red }, bones: { _ in (bu, bu, 0) }, sides: 5)
                let kn = hip + out * 1.3
                m.limb([kn, kn + SIMD3(0, -0.7, 0), kn + SIMD3(0, -1.4, 0)], radii: [SIMD2(0.12, 0.12), SIMD2(0.1, 0.1), SIMD2(0.04, 0.04)], up: SIMD3(1, 0, 0),
                       color: { _ in SIMD4(0.85, 0.25, 0.1, 1) }, bones: { _ in (bl, bl, 0) }, sides: 5)
            }
        }
        // raptorial clubs: folded under the head (merus back and down, the club folded forward under it)
        for sg: Float in [-1, 1] {
            let base = SIMD3<Float>(front - 1.4, belly + 0.6, sg * 0.55)
            let mer = bone("merus\(sg)", base, SIMD3(1, 0, 0))
            let club = bone("club\(sg)", base + SIMD3(1.9, 0, 0), SIMD3(1, 0, 0))
            claws.append((base, mer, club, sg))
            m.limb([base, base + SIMD3(0.95, 0.05, 0), base + SIMD3(1.9, 0, 0)], radii: [SIMD2(0.26, 0.3), SIMD2(0.3, 0.36), SIMD2(0.26, 0.3)],
                   up: SIMD3(0, 1, 0), color: { i in i == 1 ? SIMD4(0.9, 0.35, 0.12, 1) : SIMD4(0.8, 0.2, 0.08, 1) }, bones: { _ in (mer, mer, 0) }, sides: 7)
            let c0 = base + SIMD3(1.9, 0, 0)
            m.limb([c0, c0 + SIMD3(0.6, 0, 0), c0 + SIMD3(1.3, 0.05, 0), c0 + SIMD3(1.7, 0.0, 0)],
                   radii: [SIMD2(0.24, 0.28), SIMD2(0.38, 0.42), SIMD2(0.34, 0.36), SIMD2(0.14, 0.14)], up: SIMD3(0, 1, 0),
                   color: { i in i >= 2 ? SIMD4(0.95, 0.75, 0.7, 1) : SIMD4(0.95, 0.42, 0.2, 1) }, bones: { _ in (club, club, 0) }, sides: 8, bumps: 0.03)
        }
        // antennal scales: flat orange paddles with a blue edge at the sides of the head
        for sg: Float in [-1, 1] {
            let b = SIMD3<Float>(front - 0.6, 2.2, sg * 0.75)
            let bi = bone("scale\(sg)", b, SIMD3(1, 0, 0))
            scales.append((b, bi, sg))
            let base = [b, b + SIMD3(0.15, 0.05, sg * 0.05)]
            let tip = [b + SIMD3(1.6, 0.35, sg * 0.75), b + SIMD3(1.5, 0.6, sg * 0.45)]
            m.membrane(base: base, tip: tip, normal: SIMD3(0, 1, 0), color: { _, f in f > 0.75 ? SIMD4(0.1, 0.3, 0.8, 1) : SIMD4(0.95, 0.45, 0.12, 1) },
                       bones: { _, _ in (bi, bi, 0) }, steps: 4)
            // antennules: thin, forward and up, three short flagella read as one
            let ab = SIMD3<Float>(front - 0.2, 2.5, sg * 0.35)
            let ai = bone("antennule\(sg)", ab, SIMD3(1, 0.4, 0))
            antennules.append((ab, ai, sg))
            let d = simd_normalize(SIMD3<Float>(1, 0.45, sg * 0.25))
            m.limb([ab, ab + d * 1.5, ab + d * 3.0, ab + d * 4.2], radii: [SIMD2(0.08, 0.08), SIMD2(0.06, 0.06), SIMD2(0.04, 0.04), SIMD2(0.015, 0.015)],
                   up: SIMD3(0, 1, 0), color: { _ in SIMD4(0.85, 0.5, 0.2, 1) }, bones: { _ in (ai, ai, 0) }, sides: 4)
        }
        m.toSecond = false
        triangleCount = m.triangleCount
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = asset.albedo
        mat.diffuse.wrapS = .clamp; mat.diffuse.wrapT = .clamp
        mat.roughness.contents = NSNumber(value: 0.32)
        mat.clearCoat.contents = NSNumber(value: 0.45)
        mat.metalness.contents = NSNumber(value: 0)
        let limbs = SCNMaterial()
        limbs.lightingModel = .physicallyBased
        limbs.diffuse.contents = AQColor.white
        limbs.roughness.contents = NSNumber(value: 0.4)
        limbs.clearCoat.contents = NSNumber(value: 0.3)
        limbs.isDoubleSided = true
        let built = m.build(material: mat, second: limbs, name: "mantis")
        built.node.castsShadow = true
        model.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        bones = built.bones
        // the eyes: stalks from the front of the head, big balls with the midband
        let eb = asset.vec(asset.rig["eyeBase"]) ?? SIMD3(front - 0.5, 3.6, 0)
        let eyeMat = AquariumMantisShrimp.eyeMaterial()
        let stalkMat = SCNMaterial()
        stalkMat.lightingModel = .physicallyBased
        stalkMat.diffuse.contents = AQColor(red: 0.25, green: 0.5, blue: 0.55, alpha: 1)
        stalkMat.roughness.contents = NSNumber(value: 0.4)
        for sg: Float in [-1, 1] {
            let n = SCNNode()
            let base = SIMD3<Float>(eb.x - 0.3, eb.y - 0.4, sg * 0.42)
            n.simdPosition = base
            let cyl = SCNCylinder(radius: 0.22, height: 1.25)
            cyl.radialSegmentCount = 8
            cyl.materials = [stalkMat]
            let stalk = SCNNode(geometry: cyl)
            stalk.simdPosition = SIMD3(0, 0.62, 0)
            n.addChildNode(stalk)
            let e = CritterEye(radius: 0.6, material: eyeMat, segments: tv ? 12 : 18)
            e.node.simdPosition = SIMD3(0, 1.35, 0)
            e.ball.simdScale = SIMD3(1.0, 1.0, 0.92)
            n.addChildNode(e.node)
            model.addChildNode(n)
            eyes.append((n, stalk, e, base, sg))
        }
    }

    /// A compound eye: blue-grey green, a dark midband through the front and three pseudopupils on it.
    static func eyeMaterial() -> SCNMaterial {
        let w = 64, h = 64
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let u = Float(x) / Float(w), v = Float(y) / Float(h - 1)
            var c = SIMD3<Float>(0.38, 0.55, 0.52) * (0.85 + 0.15 * sin(Float(x) * 2.1) * sin(Float(y) * 1.7))
            // the midband: a strip along the meridian through the front pole (u near 0 and 0.5)
            let band = min(abs(u - 0.0), abs(u - 0.5), abs(u - 1.0))
            if band < 0.035 && v < 0.75 { c = SIMD3(0.12, 0.1, 0.12) }
            // three pseudopupils on the band and either side of the front
            for (pu, pv) in [(Float(0.0), Float(0.0)), (0.25, 0.22), (0.75, 0.22)] {
                let du = min(abs(u - pu), 1 - abs(u - pu)) * max(0.2, sin(max(0.05, v) * .pi)) * 6.3
                let dv = (v - pv) * 3.14
                if sqrt(du * du + dv * dv) < 0.14 { c = SIMD3(0.02, 0.02, 0.03) }
            }
            if v > 0.82 { c *= 0.7 }
            let o = (y * w + x) * 4
            px[o] = UInt8(min(255, c.x * 255)); px[o + 1] = UInt8(min(255, c.y * 255)); px[o + 2] = UInt8(min(255, c.z * 255)); px[o + 3] = 255
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = ctx.makeImage()
        m.roughness.contents = NSNumber(value: 0.12)
        m.clearCoat.contents = NSNumber(value: 0.8)
        return m
    }

    func burrowMouth() -> SCNNode {
        // a dark mouth ringed with rubble (a few small stones)
        let root = SCNNode()
        root.name = "mantis.burrow"
        let hole = SCNCylinder(radius: CGFloat(2.3 * k), height: 0.1)
        let hm = SCNMaterial(); hm.lightingModel = .physicallyBased; hm.diffuse.contents = AQColor(red: 0.02, green: 0.018, blue: 0.015, alpha: 1); hm.roughness.contents = NSNumber(value: 1)
        hole.materials = [hm]
        let hn = SCNNode(geometry: hole)
        hn.simdPosition = burrow + SIMD3(0, 0.06, 0)
        hn.simdScale = SIMD3(1, 1, 0.75)
        root.addChildNode(hn)
        let sm = SCNMaterial(); sm.lightingModel = .physicallyBased; sm.diffuse.contents = AQColor(red: 0.62, green: 0.58, blue: 0.52, alpha: 1); sm.roughness.contents = NSNumber(value: 0.85)
        var r = rng.fork("rubble")
        for q in 0..<9 {
            let a = Float(q) / 9 * 2 * .pi + r.range(-0.2, 0.2)
            let s = SCNSphere(radius: CGFloat(r.range(0.45, 0.9) * k)); s.segmentCount = 8; s.materials = [sm]
            let n = SCNNode(geometry: s)
            let x = burrow.x + cos(a) * 2.9 * k, z = burrow.z + sin(a) * 2.3 * k
            n.simdPosition = SIMD3(x, world.sand(x, z) + 0.1, z)
            n.simdScale = SIMD3(r.range(0.8, 1.3), r.range(0.45, 0.7), r.range(0.8, 1.2))
            n.simdOrientation = simd_quatf(angle: r.range(0, 3), axis: SIMD3(0, 1, 0))
            root.addChildNode(n)
        }
        root.enumerateHierarchy { n, _ in n.castsShadow = false }
        // one draw call for the rubble and one for the mouth
        let flat = root.flattenedClone()
        flat.name = "mantis.burrow"
        flat.castsShadow = false
        return flat
    }

    func buildShell() {
        // a small spired snail shell lying on the sand (a tight helical loft, banded)
        var m = CreatureMesh()
        let b = m.bone("s", .zero)
        var rings = [CreatureMesh.Ring]()
        let turns: Float = 3.2
        let steps = 40
        for q in 0...steps {
            let f = Float(q) / Float(steps)
            let a = f * turns * 2 * .pi
            let r = 0.15 + 1.1 * f
            let c = SIMD3<Float>(cos(a) * r * 0.6, (1 - f) * 2.2, sin(a) * r * 0.6)
            let tng = simd_normalize(SIMD3<Float>(-sin(a), -0.35, cos(a)))
            let up = simd_normalize(SIMD3<Float>(cos(a), 0.4, sin(a)))
            let side = simd_normalize(simd_cross(tng, up))
            let band: Float = sin(a * 1.0) > 0.6 ? 0.55 : 1
            rings.append(.init(c: c, side: side, up: simd_normalize(simd_cross(side, tng)), rs: r * 0.55, ru: r * 0.55,
                               color: SIMD4(0.62 * band, 0.42 * band, 0.26 * band, 1), b0: b, b1: b))
        }
        m.tube(rings, sides: 9)
        let mat = SCNMaterial(); mat.lightingModel = .physicallyBased; mat.diffuse.contents = AQColor.white
        mat.roughness.contents = NSNumber(value: 0.35); mat.clearCoat.contents = NSNumber(value: 0.4)
        let built = m.build(material: mat, name: "mantis.shell")
        built.node.skinner = nil
        shellNode.addChildNode(built.node)
        shellNode.simdScale = SIMD3(repeating: k * 0.9)
        shellNode.simdPosition = shell + SIMD3(0, 0.5 * k, 0)
        shellNode.simdOrientation = simd_quatf(angle: 1.35, axis: SIMD3(0, 0, 1)) * simd_quatf(angle: rng.range(0, 6), axis: SIMD3(0, 1, 0))
        node.addChildNode(shellNode)
    }

    func buildEffects() {
        // the cavitation flash: a small bright additive disc facing the camera, a couple of frames
        let p = SCNPlane(width: CGFloat(4.5 * k), height: CGFloat(4.5 * k))
        let fm = SCNMaterial()
        fm.lightingModel = .constant
        fm.diffuse.contents = AquariumMantisShrimp.glow()
        fm.blendMode = .add
        fm.writesToDepthBuffer = false
        fm.readsFromDepthBuffer = true
        p.materials = [fm]
        flash.geometry = p
        flash.isHidden = true
        flash.castsShadow = false
        let bc = SCNBillboardConstraint(); bc.freeAxes = .all
        flash.constraints = [bc]
        node.addChildNode(flash)
        let s = SCNSphere(radius: CGFloat(0.55 * k)); s.segmentCount = 12
        let bm = SCNMaterial(); bm.lightingModel = .physicallyBased
        bm.diffuse.contents = AQColor(white: 0.9, alpha: 1); bm.transparency = 0.35; bm.roughness.contents = NSNumber(value: 0.05)
        bm.clearCoat.contents = NSNumber(value: 1); bm.writesToDepthBuffer = false
        s.materials = [bm]
        bubble.geometry = s
        bubble.isHidden = true
        bubble.castsShadow = false
        node.addChildNode(bubble)
    }

    static func glow() -> CGImage? {
        let n = 64
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n { for x in 0..<n {
            let dx = Float(x) / Float(n - 1) * 2 - 1, dy = Float(y) / Float(n - 1) * 2 - 1
            let r = sqrt(dx * dx + dy * dy)
            let v = max(0, 1 - r) * max(0, 1 - r) + 0.6 * max(0, 1 - r * 4)
            let o = (y * n + x) * 4
            px[o] = UInt8(min(255, v * 255)); px[o + 1] = UInt8(min(255, v * 250)); px[o + 2] = UInt8(min(255, v * 230)); px[o + 3] = UInt8(min(255, v * 255))
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }

    // MARK: - Simulation

    func reset() {
        rng = (world.scene?.random ?? AquariumRandom(seed: seed)).fork("mantis.\(seed)")
        simTime = 0
        mode = .den; t = rng.range(6, 16)
        knockRelease = nil; lastKnock = -1
        pos = burrow; vel = .zero
        yaw = burrowDir + rng.range(-0.3, 0.3)
        sink = 1
        flashT = 9; bubbleT = 9
        shell = shellHome; shellVel = .zero; shellSpin = 0; shellAngle = 0
        lastDisturb = -1
        silt?.reset()
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        world.beginFrame()
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            simTime += 1.0 / 30
            step(context, h: 1.0 / 30)
            silt?.step(dt: 1.0 / 30, flow: { context.flow.flow(at: $0, time: self.simTime) }, sand: { self.world.sand($0, $1) })
            n += 1
        }
        silt?.rebuild()
        pose(context)
        if sink < 0.7 {
            let q = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            world.publish(center: pos + q.act(SIMD3(-3.5, 1.5, 0)) * k, half: SIMD3(9, 2, 2) * k, orientation: q, velocity: vel)
        }
    }

    var forward: SIMD3<Float> { SIMD3(cos(yaw), 0, -sin(yaw)) }

    func say(_ s: String) { if log { print(String(format: "mantis %.1f: ", simTime) + s) } }

    func setMode(_ m: Mode, _ dur: Float) { mode = m; t = dur; say(m.rawValue) }

    func step(_ ctx: AquariumContext, h: Float) {
        let now = simTime
        t -= h
        scalePhase += h
        let solids = world.movingSolids()
        // danger: run home (only the big things frighten it)
        let th = world.threat(at: pos + SIMD3(0, 2, 0), reach: 20 * k, fishReach: 9 * k, disturbances: ctx.disturbances, now: now, fishMin: 4)
        // round 5: a knock sends it into the burrow at once and keeps it there until the fright clock lets go
        for d in ctx.disturbances where d.glassTap != nil && d.time > lastKnock && d.time <= now {
            lastKnock = d.time
            guard let sc = world.scene else { continue }
            let id = Int(truncatingIfNeeded: seed)
            knockRelease = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (now + 7)
            if mode != .den { setMode(.flee, 14); goal = burrow }
        }
        if th.level > 0.55 && mode != .den && mode != .flee && sink < 0.9 { setMode(.flee, 6); goal = burrow }
        // covered (the album on the burrow): it stays in, out of sight
        let covered = solids.contains { $0.distance(to: burrow + SIMD3(0, 2 * k, 0)) < 2.5 * k }
        var speed: Float = 0
        switch mode {
        case .den:
            sink = min(1, sink + h * 0.8)
            if let r = knockRelease {
                if now >= r { knockRelease = nil; if !covered { setMode(.emerge, 2.2) } else { t = 0 } }
            } else if t <= 0 && !covered && th.level < 0.2 {
                setMode(.emerge, 2.2)
            }
            if sink > 0.9 && (yawWant == nil || rng.unit() < h / 6) { yawWant = burrowDir + rng.range(-0.5, 0.5) }
        case .emerge:
            sink = max(0, sink - h / 2.2)
            pos += forward * (2.0 * k * h)
            yawWant = nil
            if t <= 0 { setMode(.forage, rng.range(1, 3)); sinceOut = 0 }
        case .forage:
            // pauses, eyes busy, then a short scuttle, a tidy, a strike, or home
            sinceOut += h
            if t <= 0 {
                let r = rng.unit()
                if sinceOut > rng.range(40, 70) { setMode(.home, 30); goal = burrow }
                else if r >= 0.32 && r < 0.48 { setMode(.walk, 12); goal = burrow + SIMD3(0, 0, 3 * k); strikes = -1 }   // tidy: to the doorway
                else if r < 0.32 {
                    // strike: the shell or the glass
                    let glass = rng.unit() < 0.15
                    strikeAtShell = !glass
                    strikeTarget = glass ? SIMD3(pos.x + rng.range(-6, 6), 0, -1.0) : shell
                    if glass { strikeTarget.y = world.sand(strikeTarget.x, -3) + 1.6 * k }
                    // the shell is struck side on to the camera (along x); the glass head on
                    let sideX: Float = pos.x < strikeTarget.x ? -1 : 1
                    let approach = glass ? simd_normalize(SIMD3(strikeTarget.x - pos.x, 0, strikeTarget.z - pos.z) + SIMD3(0, 0, 1e-3)) : SIMD3<Float>(-sideX, 0, 0)
                    goal = strikeTarget - approach * (front + 1.6) * k
                    goal.z = min(goal.z, -2.2 - 0.6 * k)
                    strikes = Int(rng.range(1, 3.99))
                    setMode(.walk, 14)
                    say("strike plan: \(strikes) at \(glass ? "the glass" : "the shell")")
                } else {
                    let a = rng.range(-1.4, 1.4) + burrowDir
                    let r2 = rng.range(5, 22) * k
                    goal = burrow + SIMD3(cos(a), 0, -sin(a)) * r2
                    goal.z = min(goal.z, -4); strikes = 0
                    setMode(.walk, 10)
                }
            }
        case .walk, .home, .flee:
            let d = SIMD3(goal.x - pos.x, 0, goal.z - pos.z)
            let dist = simd_length(d)
            if dist > 0.4 {
                let want = atan2(-d.z, d.x)
                yaw += critterAngle(want, yaw) * min(1, h * (mode == .flee ? 6 : 2.2))
                let aligned = max(0, cos(critterAngle(want, yaw)))
                speed = (mode == .flee ? 16 : 5.5) * k * aligned * min(1, dist / (2 * k) + 0.3)
            }
            if dist < 0.6 * k || t <= 0 {
                if mode == .home || mode == .flee { setMode(.den, rng.range(25, 60)); yawWant = nil; break }
                if strikes < 0 { setMode(.tidy, rng.range(3.5, 5.5)); yawWant = burrowDir + .pi; push = 0 }   // face the mouth
                else if strikes > 0 {
                    let to = strikeTarget - pos
                    yawWant = atan2(-to.z, to.x)
                    setMode(.cock, 1.1)
                } else { setMode(.forage, rng.range(2, 7)) }
            }
        case .tidy:
            // shove the gravel at the doorway: lunge, claws sweeping forward, a puff each time
            let before = push
            push += h * 1.1
            if Int(push) != Int(before) {
                let mouth = pos + forward * (front + 1.0) * k
                silt?.puff(at: SIMD3(mouth.x, world.sand(mouth.x, mouth.z) + 0.2, mouth.z), push: forward * 6 + SIMD3(0, 3, 0), strength: 0.35, time: now, count: 14)
            }
            speed = (0.5 + 0.5 * sin(push * 2 * .pi)) * 2.0 * k
            if t <= 0 { setMode(.forage, rng.range(2, 6)); yawWant = nil }
        case .cock:
            strikePhase = min(1, strikePhase + h / 0.5)
            if t <= 0 { setMode(.strike, 0.1); strikePhase = 1 }
        case .strike:
            if t <= 0 {
                // the hit: flash and a bubble at the club tip
                let tip = pos + forward * (front + 2.6) * k + SIMD3(0, 1.2 * k, 0)
                var at = tip
                if strikeTarget.z > -2 { at.z = min(at.z, -1.4) }
                flashT = 0; bubbleT = 0; bubblePos = at
                // the shell hops away from the blow
                if strikeTarget.z <= -2 && simd_distance(SIMD2(shell.x, shell.z), SIMD2(at.x, at.z)) < 6 * k {
                    let away = simd_normalize(SIMD3(shell.x - pos.x, 0, shell.z - pos.z) + SIMD3(0, 0, 1e-3))
                    shellVel = away * 22 * k + SIMD3(0, 16 * k, 0); shellSpin = rng.range(-12, 12)
                }
                world.scene?.disturb(AquariumDisturbance(position: at, strength: 0.18, time: now))
                strikes -= 1
                setMode(.recoil, 0.5)
                say("strike at \(strikeTarget.z > -2 ? "the glass" : "the shell")")
            }
        case .recoil:
            strikePhase = max(0, strikePhase - h / 0.4)
            if t <= 0 { if strikes > 0 { setMode(.cock, rng.range(0.5, 1.4)) } else { setMode(.forage, rng.range(3, 8)); yawWant = nil } }
        }
        flashT += h
        bubbleT += h
        if simd_length(shellVel) > 0.01 || shell.y > world.sand(shell.x, shell.z) + 0.01 {
            shellVel.y -= 60 * k * h
            shellVel *= exp(-h / 0.5)
            shell += shellVel * h
            shellAngle += shellSpin * h; shellSpin *= exp(-h / 0.4)
            shell = world.resolve(shell, radius: 0.8 * k, solids: solids)
            let g = world.sand(shell.x, shell.z)
            if shell.y <= g + 0.02 { shell.y = g; shellVel.y = abs(shellVel.y) > 6 * k ? -shellVel.y * 0.3 : 0; shellVel.x *= 0.6; shellVel.z *= 0.6 }
            if simd_length(shellVel) < 0.3 * k && shell.y <= g + 0.05 { shellVel = .zero; shell.y = g }
            if strikeAtShell { strikeTarget = shell }
        }
        if let w = yawWant { yaw += critterAngle(w, yaw) * min(1, h * 2.5) }
        // move: ahead with the gait; never through stone, glass, the album, the net, other animals
        let v = forward * speed
        vel = v
        pos += v * h
        gait += speed * h / (1.6 * k)
        if sink < 0.95 {
            let c = world.resolve(pos + SIMD3(0, 1.4 * k, 0), radius: 1.6 * k, solids: solids)
            let headC = world.resolve(pos + forward * (front - 1) * k + SIMD3(0, 1.6 * k, 0), radius: 1.6 * k, solids: solids)
            let tailC = world.resolve(pos + forward * (tail + 3) * k + SIMD3(0, 1.0 * k, 0), radius: 1.4 * k, solids: solids)
            let corr = (c - (pos + SIMD3(0, 1.4 * k, 0))) + (headC - (pos + forward * (front - 1) * k + SIMD3(0, 1.6 * k, 0))) * 0.5
                + (tailC - (pos + forward * (tail + 3) * k + SIMD3(0, 1.0 * k, 0))) * 0.5
            pos.x += corr.x; pos.z += corr.z
        }
        let g = world.ground(pos.x, pos.z, from: pos.y + 4)
        pos.y = g.y
        let gf = world.ground(pos.x + forward.x * 6 * k, pos.z + forward.z * 6 * k, from: pos.y + 4).y
        let gb = world.ground(pos.x - forward.x * 6 * k, pos.z - forward.z * 6 * k, from: pos.y + 4).y
        pitch += (atan2(gf - gb, 12 * k) - pitch) * min(1, h * 4)
        if speed > 0.5, let sc = world.scene { sc.plantPushers.append(AquariumPlantPusher(position: pos + SIMD3(0, 1.5, 0), radius: 5 * k, velocity: vel)) }
        // eyes: independent targets, fast saccades
        for ei in 0..<2 where now >= nextSaccade[ei] {
            nextSaccade[ei] = now + Double(rng.range(0.3, 1.6))
            let sg: Float = ei == 0 ? -1 : 1
            var w = SIMD3<Float>(rng.range(0.2, 1), rng.range(-0.3, 0.7), sg * rng.range(0, 1))
            if mode == .cock || mode == .strike { w = SIMD3(1, -0.1, 0) }
            else if let soc = world.society, let f = (soc.tetras + soc.angelfish + soc.puffers + soc.gouramis + soc.bottom + soc.community).min(by: { simd_distance($0.position, pos) < simd_distance($1.position, pos) }),
                    simd_distance(f.position, pos) < 35 * k, rng.unit() < 0.5 {
                w = toModel(f.position) - SIMD3(front, 3, 0)
            } else if rng.unit() < 0.15 { w = toModel(SIMD3(0, 40, 400)) - SIMD3(front, 3, 0) }
            eyeWant[ei] = simd_normalize(w)
        }
    }

    func bodyRotation() -> simd_quatf {
        simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(0, 0, 1))
    }

    func toModel(_ p: SIMD3<Float>) -> SIMD3<Float> { bodyRotation().inverse.act(p - pos) / k }

    // MARK: - Pose

    func pose(_ ctx: AquariumContext) {
        let tm = Float(simTime)
        // in the burrow: sunk under the sand, nose up a little so the eyes come out at the mouth
        let sunk = critterSmooth(sink)
        var p = pos
        p.y -= sunk * 3.4 * k
        body.simdPosition = p
        // the generated body is posed head up a little: level it, then the burrow tilt
        body.simdOrientation = bodyRotation() * simd_quatf(angle: -0.13 + sunk * 0.5, axis: SIMD3(0, 0, 1))
        func mat(_ r: simd_float3x3, _ p: SIMD3<Float>) -> simd_float4x4 {
            simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(p, 1)))
        }
        func ry(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 1, 0))) }
        func rz(_ a: Float) -> simd_float3x3 { simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 0, 1))) }
        bones[0].simdTransform = matrix_identity_float4x4
        // abdomen: a gentle side-to-side with the gait, a lift of the fan, breathing
        let walking = mode == .walk || mode == .home || mode == .flee
        var R = matrix_identity_float3x3
        var piv = abdPivots[0]
        for j in 0..<abdPivots.count {
            if j > 0 { piv = piv + R * (abdPivots[j] - abdPivots[j - 1]) }
            let side: Float = walking ? 0.05 * sin(gait * 2 * .pi + Float(j) * 0.7) : 0.015 * sin(tm * 0.7 + Float(j))
            let lift: Float = (j == 4 ? 0.12 : 0.02) + 0.015 * sin(tm * 1.2 + Float(j)) + (mode == .cock ? 0.04 : 0)
            R = R * ry(side) * rz(lift)
            bones[1 + j].simdTransform = creatureBoneTransform(pivot: piv, bind: bindFrames[1 + j], now: R * creatureFrame(SIMD3(-1, 0, 0), SIMD3(0, 1, 0)))
        }
        // walking legs: a ripple from back to front, each foot planted on the ground (body space y 0 is the ground)
        for l in legs {
            let ph = gait * 2 * .pi + l.phase
            let swing = walking || mode == .tidy ? max(0, sin(ph)) : 0
            let fwd = walking ? 0.45 * cos(ph) : 0.1 * sin(tm * 0.6 + l.phase)
            let foot = SIMD3<Float>(l.hip.x + fwd, 0.05 + swing * 0.5, l.side * (abs(l.hip.z) + 1.4))
            let knee = l.hip + SIMD3(fwd * 0.4, 0.5, l.side * 0.9)
            let d1 = knee - l.hip, d2 = foot - knee
            bones[l.upper].simdTransform = creatureBoneTransform(pivot: l.hip, bind: bindFrames[l.upper], now: creatureFrame(d1, SIMD3(0, 1, 0)))
            bones[l.lower].simdTransform = creatureBoneTransform(pivot: knee, bind: bindFrames[l.lower], now: creatureFrame(d2, SIMD3(1, 0, 0)))
        }
        // raptorial clubs: folded (merus angled back and down, club forward under it), cocked (raised), struck (out)
        let cockA = critterSmooth(strikePhase)
        let striking = mode == .strike
        let tidyA: Float = mode == .tidy ? 0.5 + 0.5 * sin(push * 2 * .pi) : 0
        for c in claws {
            var merDir = simd_normalize(SIMD3<Float>(-0.55, -0.55, c.side * 0.12))
            var clubDir = simd_normalize(SIMD3<Float>(1, -0.15, c.side * 0.05))
            if striking {
                merDir = simd_normalize(SIMD3(0.75, -0.25, c.side * 0.12)); clubDir = simd_normalize(SIMD3(1, 0.05, 0))
            } else if cockA > 0 {
                merDir = simd_normalize(merDir + (SIMD3(-0.2, 0.2, c.side * 0.15) - merDir) * cockA)
                clubDir = simd_normalize(clubDir + (SIMD3(0.3, 0.9, 0) - clubDir) * cockA)
            } else if tidyA > 0 {
                merDir = simd_normalize(merDir + (SIMD3(0.6, -0.7, c.side * 0.25) - merDir) * tidyA)
                clubDir = simd_normalize(SIMD3(0.4, -0.9, c.side * 0.2))
            }
            bones[c.merus].simdTransform = creatureBoneTransform(pivot: c.base, bind: bindFrames[c.merus], now: creatureFrame(merDir, SIMD3(0, 1, 0)))
            let elbow = c.base + merDir * 1.9
            bones[c.club].simdTransform = creatureBoneTransform(pivot: elbow, bind: bindFrames[c.club], now: creatureFrame(clubDir, SIMD3(0, 1, 0)))
        }
        // antennal scales flick out and back in bursts; antennules sweep
        for s in scales {
            let burst = max(0, sin(scalePhase * 0.9 + s.side)) > 0.7 ? 1 : 0.25
            let a = s.side * (0.25 + 0.35 * Float(burst) * max(0, sin(scalePhase * 9 + s.side)))
            bones[s.bone].simdTransform = creatureBoneTransform(pivot: s.base, bind: bindFrames[s.bone], now: ry(-a))
        }
        for a in antennules {
            let d = simd_normalize(SIMD3<Float>(1, 0.45 + 0.2 * sin(tm * 1.7 + a.side), a.side * (0.25 + 0.15 * sin(tm * 1.1))))
            bones[a.bone].simdTransform = creatureBoneTransform(pivot: a.base, bind: bindFrames[a.bone], now: creatureFrame(d, SIMD3(0, 1, 0)))
        }
        // eyes: each stalk leans toward its gaze, the ball turns the rest of the way
        let h: Float = Float(max(1.0 / 60, min(0.1, ctx.dt > 0 ? ctx.dt : 1.0 / 30)))
        for (ei, e) in eyes.enumerated() {
            let w = eyeWant[ei]
            let lean = simd_normalize(SIMD3(0, 1, 0) + SIMD3(w.x, 0, w.z) * 0.5)
            e.node.simdOrientation = simd_slerp(e.node.simdOrientation, simd_quatf(from: SIMD3(0, 1, 0), to: lean), min(1, h * 10))
            let local = e.node.simdOrientation.inverse.act(w)
            e.eye.look(local, h: h, speed: 18)
        }
        // the flash and the bubble
        flash.isHidden = flashT > 0.3
        if !flash.isHidden { flash.simdPosition = bubblePos; flash.simdScale = SIMD3(repeating: (0.7 + flashT * 5) * (1 - max(0, flashT - 0.15) * 2.5)) }
        shellNode.simdPosition = shell + SIMD3(0, 0.5 * k, 0)
        shellNode.simdOrientation = simd_quatf(angle: shellAngle, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: 1.35, axis: SIMD3(0, 0, 1))
        bubble.isHidden = bubbleT > 2.5
        if !bubble.isHidden {
            let s = min(1, bubbleT * 6) * (1 - max(0, bubbleT - 2.2) / 0.3)
            bubble.simdPosition = bubblePos + SIMD3(0.4 * sin(bubbleT * 7), bubbleT * 6 * k, 0)
            bubble.simdScale = SIMD3(repeating: max(0.01, s))
        }
    }

    public func followPoint(_ index: Int) -> SIMD3<Float> { pos + SIMD3(0, 3 * k, 0) + forward * 2 * k }

    var warmupNodes: [SCNNode] { [body, flash, bubble, shellNode] }
}
