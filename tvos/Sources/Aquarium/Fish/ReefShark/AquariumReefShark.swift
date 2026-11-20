import Foundation
import SceneKit
import simd

// A juvenile blacktip reef shark (Carcharhinus melanopterus), Night Reef (overnight package "reefheroes", Justin:
// "patrols the open water in slow laps"). 50 cm, the biggest animal in the tank, in the middle water.
//
// Look: a short blunt snout, the head a little flattened, five gill slits over the pectoral fins, a ventral crescent
// mouth, round eyes set into the head; countershaded (grey-brown above, white below) with the white flank band running
// forward from the pelvic fins; falcate pectorals held out as planes; a tall first dorsal; a heterocercal tail (the long
// upper lobe carrying the spine, the short lower lobe); the black tips that name it on the first dorsal and the lower
// caudal lobe, dark tips on the pectorals, pelvics, anal and second dorsal, a dark trailing margin on the caudal. Every
// fin is a thin foil with a real thickness (no cards).
//
// Motion (how a shark cruises): stiff in front, the wave only in the back half, so the head yaws slightly opposite the
// tail; slow beats (under 1 Hz) with short glides between bouts; long gliding turns at the ends of the lap that the whole
// body follows (the spine runs along the head's own trail); a little bank into a turn; never stops. The lap is a closed
// loop through the middle water fitted to the rock at build time (pushed out of the rock's distance field and smoothed),
// kept off the glass; the shark lifts over the album and swings wide of the net; a knock on the glass sends it to the
// back of the tank, beating faster, until the fright clock lets it settle. Other fish read it as a big fish
// (`FishSociety.cruisers`) and as a moving body (an animal box).
//
// One skinned mesh (13 bones, one draw call) with a painted 2K skin and normal map, two eye balls.

public final class AquariumReefShark: AquariumAnimals, FishSocial {
    public let node = SCNNode()
    public var society: FishSociety?
    public private(set) var triangleCount = 0
    public static weak var current: AquariumReefShark?
    public var log = ProcessInfo.processInfo.environment["AQ_SHARK_LOG"] != nil
    public var position: SIMD3<Float> { spine.first ?? head }
    public private(set) var velocity = SIMD3<Float>.zero

    weak var scene: AquariumScene?
    let world: CritterWorld
    let seed: UInt64
    var rng: AquariumRandom
    let top: Bool
    let h: Float = 1 / 60
    var simTime: Double = 0
    var started = false

    static let TL: Float = 50
    static let fracs: [Float] = [0, 0.12, 0.22, 0.30, 0.38, 0.46, 0.54, 0.62, 0.69, 0.75, 0.81, 0.88, 0.95]
    let pivots: [Float]
    var boneNodes: [SCNNode] = []
    let skeleton = SCNNode()
    let material = SCNMaterial()
    var eyes: [CritterEye] = []

    // the lap
    var lap: [SIMD3<Float>] = []
    var lapArc: [Float] = []
    var lapLen: Float = 0
    var lapIdx = 0
    // state
    var head = SIMD3<Float>(0, 45, -25)
    var yaw: Float = 0, pitch: Float = 0, roll: Float = 0
    var yawRate: Float = 0
    var speed: Float = 14
    var tailPhase: Float = 0
    var beat: Float = 1, beatT: Float = 1
    var boutLeft: Float = 5
    var gliding = false
    var trail: [SIMD3<Float>] = []
    let ts: Float = 0.5
    var spine: [SIMD3<Float>] = []
    var lastDisturb: Double = -1
    var frightUntil: Double = 0
    var startle: Float = 0

    // MARK: - Build

    init?(scene: AquariumScene, label: String) {
        self.scene = scene
        world = CritterWorld(scene: scene)
        seed = label.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 } % 100_000
        rng = scene.random.fork("reefshark.\(seed)")
        top = RHKit.topTier(scene)
        pivots = Self.fracs.map { $0 * Self.TL }
        node.name = "reefshark"
        RHKit.note("shark: init")
        guard buildLap() else { print("Aquarium: reef shark: no open water for a lap, not built"); return nil }
        let (mesh, tris) = buildMesh()
        triangleCount = tris
        let m = material
        m.lightingModel = .physicallyBased
        let skins = Self.skinCache[top] ?? Self.skin(top: top)
        Self.skinCache[top] = skins
        m.diffuse.contents = skins.albedo; RHKit.prep(m.diffuse)
        m.normal.contents = skins.normal; RHKit.prep(m.normal)
        m.normal.intensity = 0.7
        m.roughness.contents = NSNumber(value: 0.42)      // a satin skin (dermal denticles), not wet-glossy
        m.metalness.contents = NSNumber(value: 0)
        m.clearCoat.contents = NSNumber(value: 0.12)
        m.clearCoatRoughness.contents = NSNumber(value: 0.35)
        scene.medium.apply(to: m, extra: [.surface: Self.surfaceShader])
        let built = mesh.build(material: m, name: "reefshark")
        boneNodes = built.bones
        built.node.castsShadow = true
        skeleton.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        node.addChildNode(skeleton)
        // eyes: round, dark, set into the sides of the head just above the line of the mouth
        let em = RHKit.eyeMaterial(iris: SIMD3(0.42, 0.46, 0.3), ring: SIMD3(0.12, 0.12, 0.1), pupil: 0.62, slit: true)
        let sf: Float = 0.085
        for sg: Float in [-1, 1] {
            let e = CritterEye(radius: 0.48, material: em, segments: top ? 24 : 16)
            let a: Float = sg > 0 ? 0.42 : .pi - 0.42
            let p = Self.sectionPoint(sf * Self.TL, a)
            let n = simd_normalize(SIMD3(0, p.y * 0.6, p.z))
            e.node.simdPosition = p - n * 0.2 - SIMD3(0, Self.profile(0).cy, 0)
            boneNodes[0].addChildNode(e.node)
            e.look(SIMD3(0.35, 0.05, sg), h: 1, speed: 1)
            eyes.append(e)
        }
        scene.registerWarmup(node)
        Self.current = self
        reset()
    }

    /// Body sections as fractions of TL: half width, height above and below the axis.
    static func profile(_ s: Float) -> (w: Float, a: Float, b: Float, cy: Float) {
        let k: [(Float, Float, Float, Float)] = [
            (0, 0, 0, 0), (0.012, 0.024, 0.017, 0.015), (0.03, 0.042, 0.031, 0.027), (0.06, 0.059, 0.046, 0.04), (0.10, 0.072, 0.058, 0.052),
            (0.16, 0.082, 0.07, 0.062), (0.22, 0.087, 0.08, 0.069), (0.30, 0.087, 0.088, 0.072), (0.38, 0.082, 0.085, 0.068),
            (0.46, 0.072, 0.075, 0.06), (0.54, 0.058, 0.06, 0.048), (0.62, 0.043, 0.046, 0.036), (0.70, 0.03, 0.032, 0.026),
            (0.76, 0.022, 0.024, 0.02), (0.80, 0.016, 0.02, 0.016), (0.83, 0, 0.004, 0.004)]
        let x = max(0, min(0.83, s / TL))
        var i = 0
        while i < k.count - 2 && x > k[i + 1].0 { i += 1 }
        let p0 = k[max(0, i - 1)], p1 = k[i], p2 = k[i + 1], p3 = k[min(k.count - 1, i + 2)]
        let t = (x - p1.0) / max(1e-5, p2.0 - p1.0)
        func cr(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
            let t2 = t * t, t3 = t2 * t
            return 0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
        }
        var w = max(0, cr(p0.1, p1.1, p2.1, p3.1)), a = max(0, cr(p0.2, p1.2, p2.2, p3.2)), b = max(0, cr(p0.3, p1.3, p2.3, p3.3))
        if x < 0.012 { let f = sqrt(x / 0.012); w = 0.024 * f; a = 0.017 * f; b = 0.015 * f }      // a blunt, rounded snout
        if x > 0.80 { let f = sqrt(max(0, (0.83 - x) / 0.03)); w = 0.016 * f; a = max(0.004, 0.02 * f); b = max(0.004, 0.016 * f) }
        let cy: Float = -0.006 * (1 - aqSmoothstep(0, 0.12, x)) + 0.006 * aqSmoothstep(0.7, 0.83, x)
        return (w * TL, a * TL, b * TL, cy * TL)
    }

    static func sectionPoint(_ s: Float, _ ang: Float) -> SIMD3<Float> {
        let p = profile(s)
        let c = cos(ang), sn = sin(ang)
        let e: Float = 2.0 / 2.25
        let z = p.w * (c >= 0 ? 1 : -1) * pow(abs(c), e)
        // the head is flattened above (a depressed snout), the belly flatter than the back
        let y = p.cy + (sn >= 0 ? p.a : p.b) * (sn >= 0 ? 1 : -1) * pow(abs(sn), sn >= 0 ? e : e * 1.15)
        return SIMD3(-s, y, z)
    }

    func buildMesh() -> (CreatureMesh, Int) {
        var m = CreatureMesh()
        for (i, s) in pivots.enumerated() { _ = m.bone("b\(i)", SIMD3(-s, Self.profile(s).cy, 0)) }
        let TL = Self.TL
        let S = top ? 36 : 22
        let nr = top ? 140 : 80
        let sEnd: Float = 0.83 * TL
        var secs = [[SIMD3<Float>]](), ss = [Float]()
        for i in 0...nr {
            // denser rings at the snout
            let f = Float(i) / Float(nr)
            let s = sEnd * (0.35 * f * f + 0.65 * f)
            ss.append(s)
            secs.append((0...S).map { k in Self.sectionPoint(s, Float(k) / Float(S) * 2 * .pi) })
        }
        func bones(_ s: Float) -> (Int, Int, Float) { RHKit.chain(s, pivots) }
        RHKit.loft(&m, sections: secs, uv: { i, k in SIMD2(ss[i] / sEnd, Float(k) / Float(S)) }, bones: { i in bones(ss[i]) })
        // fins
        func topAt(_ f: Float) -> Float { let p = Self.profile(f * TL); return p.cy + p.a }
        func botAt(_ f: Float) -> Float { let p = Self.profile(f * TL); return p.cy - p.b }
        let nu = top ? 14 : 9, nv = top ? 12 : 7
        let fb: (SIMD3<Float>) -> (Int, Int, Float) = { p in bones(-p.x) }
        // first dorsal: tall, falcate, the free rear tip
        RHKit.foil(&m, rootLE: SIMD3(-0.285 * TL, topAt(0.285) - 0.004 * TL, 0), rootTE: SIMD3(-0.39 * TL, topAt(0.39) - 0.004 * TL, 0),
                   tip: SIMD3(-0.375 * TL, topAt(0.33) + 0.112 * TL, 0), normal: SIMD3(0, 0, 1), bulge: 0.22, hollow: 0.32,
                   thick: 0.013 * TL, id: 1, nu: nu, nv: nv, bones: fb)
        // pectorals: falcate, held out and a little down, like planes
        for sg: Float in [-1, 1] {
            let pa = Self.profile(0.21 * TL), pb = Self.profile(0.275 * TL)
            let le = SIMD3<Float>(-0.21 * TL, pa.cy - 0.42 * pa.b, sg * 0.78 * pa.w)
            let te = SIMD3<Float>(-0.275 * TL, pb.cy - 0.5 * pb.b, sg * 0.72 * pb.w)
            let tip = SIMD3<Float>(-0.36 * TL, pa.cy - 0.115 * TL, sg * 0.205 * TL)
            var n = simd_normalize(simd_cross(tip - le, te - le)); if n.y < 0 { n = -n }
            RHKit.foil(&m, rootLE: le, rootTE: te, tip: tip, normal: n, bulge: 0.2, hollow: 0.28, thick: 0.012 * TL, id: 2, nu: nu, nv: nv,
                       tipCurl: 0.05, bones: fb)
            // pelvics
            let qa = Self.profile(0.5 * TL), qb = Self.profile(0.56 * TL)
            let le2 = SIMD3<Float>(-0.5 * TL, qa.cy - 0.82 * qa.b, sg * 0.45 * qa.w)
            let te2 = SIMD3<Float>(-0.56 * TL, qb.cy - 0.8 * qb.b, sg * 0.32 * qb.w)
            let tip2 = SIMD3<Float>(-0.59 * TL, qa.cy - qa.b - 0.03 * TL, sg * 0.07 * TL)
            var n2 = simd_normalize(simd_cross(tip2 - le2, te2 - le2)); if n2.y < 0 { n2 = -n2 }
            RHKit.foil(&m, rootLE: le2, rootTE: te2, tip: tip2, normal: n2, bulge: 0.12, hollow: 0.2, thick: 0.008 * TL, id: 3,
                       nu: max(6, nu / 2), nv: max(5, nv / 2), bones: fb)
        }
        // second dorsal and anal: small, with long free rear tips
        RHKit.foil(&m, rootLE: SIMD3(-0.615 * TL, topAt(0.615) - 0.002 * TL, 0), rootTE: SIMD3(-0.665 * TL, topAt(0.665) - 0.002 * TL, 0),
                   tip: SIMD3(-0.672 * TL, topAt(0.64) + 0.032 * TL, 0), normal: SIMD3(0, 0, 1), bulge: 0.12, hollow: 0.25,
                   thick: 0.006 * TL, id: 4, nu: max(6, nu / 2), nv: max(5, nv / 2), bones: fb)
        RHKit.foil(&m, rootLE: SIMD3(-0.625 * TL, botAt(0.625) + 0.002 * TL, 0), rootTE: SIMD3(-0.675 * TL, botAt(0.675) + 0.002 * TL, 0),
                   tip: SIMD3(-0.685 * TL, botAt(0.65) - 0.032 * TL, 0), normal: SIMD3(0, 0, 1), bulge: 0.12, hollow: 0.25,
                   thick: 0.006 * TL, id: 5, nu: max(6, nu / 2), nv: max(5, nv / 2), bones: fb)
        // the heterocercal tail: the long upper lobe carries the spine up and back; the short lower lobe
        RHKit.foil(&m, rootLE: SIMD3(-0.735 * TL, topAt(0.735) - 0.003 * TL, 0), rootTE: SIMD3(-0.82 * TL, Self.profile(0.82 * TL).cy, 0),
                   tip: SIMD3(-1.0 * TL, 0.158 * TL, 0), normal: SIMD3(0, 0, 1), bulge: 0.06, hollow: 0.16,
                   thick: 0.016 * TL, id: 6, nu: nu, nv: nv + 4, bones: fb)
        RHKit.foil(&m, rootLE: SIMD3(-0.75 * TL, botAt(0.75) + 0.003 * TL, 0), rootTE: SIMD3(-0.825 * TL, Self.profile(0.82 * TL).cy + 0.004 * TL, 0),
                   tip: SIMD3(-0.9 * TL, -0.108 * TL, 0), normal: SIMD3(0, 0, 1), bulge: 0.16, hollow: 0.22,
                   thick: 0.013 * TL, id: 7, nu: nu, nv: nv, bones: fb)
        RHKit.smoothNormals(&m)
        return (m, m.triangleCount)
    }

    // MARK: - The lap

    /// A closed loop through the middle water: a stadium pushed out of the rock's field, kept off the glass and the
    /// sand, smoothed. Several heights are tried; the clearest wins.
    func buildLap() -> Bool {
        guard let sc = scene else { return false }
        let wl = sc.tank.waterline
        let need: Float = 13
        var best: ([SIMD3<Float>], Float)?
        let close = ProcessInfo.processInfo.environment["AQ_REEFHERO_CLOSE"] != nil
        for yc: Float in [46, 52, 40, 57] {
            var pts = [SIMD3<Float>]()
            let n = 180
            let hx: Float = 44, rz: Float = 12.5, zc: Float = close ? -21 : -26.5
            let straight = 2 * hx, arc = Float.pi * rz
            let per = 2 * straight + 2 * arc
            for i in 0..<n {
                let a = Float(i) / Float(n) * per
                var p: SIMD3<Float>
                if a < straight { p = SIMD3(-hx + a, 0, zc + rz) }
                else if a < straight + arc { let t = (a - straight) / rz; p = SIMD3(hx + sin(t) * rz, 0, zc + cos(t) * rz) }
                else if a < 2 * straight + arc { p = SIMD3(hx - (a - straight - arc), 0, zc - rz) }
                else { let t = (a - 2 * straight - arc) / rz; p = SIMD3(-hx - sin(t) * rz, 0, zc - cos(t) * rz) }
                p.y = yc + 4 * sin(Float(i) / Float(n) * 4 * .pi + 0.6)
                pts.append(p)
            }
            for _ in 0..<80 {
                for i in pts.indices {
                    var p = pts[i]
                    let d = world.sdf(p)
                    if d < need {
                        let e: Float = 0.6
                        var g = SIMD3<Float>(world.sdf(p + SIMD3(e, 0, 0)) - world.sdf(p - SIMD3(e, 0, 0)),
                                             world.sdf(p + SIMD3(0, e, 0)) - world.sdf(p - SIMD3(0, e, 0)),
                                             world.sdf(p + SIMD3(0, 0, e)) - world.sdf(p - SIMD3(0, 0, e)))
                        if simd_length(g) < 1e-4 { g = SIMD3(0, 1, 0) }
                        p += simd_normalize(g) * (need - d) * 0.5
                    }
                    // the giant host anemone on the spire shelf: keep well clear of its crown
                    if let ha = sc.hostAnemone {
                        let away = p - ha.position
                        let dd = simd_length(away)
                        let want = ha.radius + 16
                        if dd < want && dd > 1e-3 { p += away / dd * (want - dd) * 0.5 }
                    }
                    p.x = max(-58, min(58, p.x))
                    p.z = max(-45, min(-11, p.z))
                    p.y = max(world.sand(p.x, p.z) + 15, min(wl - 12, p.y))
                    pts[i] = p
                }
                var sm = pts
                for i in pts.indices {
                    let a = pts[(i + pts.count - 1) % pts.count], b = pts[(i + 1) % pts.count]
                    sm[i] = pts[i] * 0.5 + (a + b) * 0.25
                }
                pts = sm
            }
            let minClear = pts.map { world.sdf($0) }.min() ?? 0
            RHKit.note(String(format: "shark lap y %.0f: clearance %.1f", yc, minClear))
            if best == nil || minClear > best!.1 + 0.5 { best = (pts, minClear) }
            if minClear >= need - 1 { break }
        }
        guard let b = best, b.1 > 6 else { return false }
        lap = b.0
        lapArc = [0]
        for i in 1..<lap.count { lapArc.append(lapArc[i - 1] + simd_distance(lap[i], lap[i - 1])) }
        lapLen = lapArc[lap.count - 1] + simd_distance(lap[0], lap[lap.count - 1])
        return true
    }

    func lapPoint(_ a: Float) -> SIMD3<Float> {
        var x = a.truncatingRemainder(dividingBy: lapLen); if x < 0 { x += lapLen }
        var lo = 0, hi = lap.count - 1
        if x >= lapArc[hi] {
            let f = (x - lapArc[hi]) / max(1e-4, lapLen - lapArc[hi])
            return lap[hi] + (lap[0] - lap[hi]) * f
        }
        while hi - lo > 1 { let m = (lo + hi) / 2; if lapArc[m] <= x { lo = m } else { hi = m } }
        let f = (x - lapArc[lo]) / max(1e-4, lapArc[hi] - lapArc[lo])
        return lap[lo] + (lap[hi] - lap[lo]) * f
    }

    // MARK: - Update

    var forward: SIMD3<Float> { SIMD3(cos(yaw) * cos(pitch), sin(pitch), -sin(yaw) * cos(pitch)) }

    func reset() {
        rng = (scene?.random ?? AquariumRandom(seed: seed)).fork("reefshark.run.\(seed)")
        simTime = 0
        let a0 = rng.range(0, lapLen)
        lapIdx = 0
        head = lapPoint(a0)
        let ahead = lapPoint(a0 + 2) - head
        yaw = atan2(-ahead.z, ahead.x); pitch = 0; roll = 0; yawRate = 0
        speed = 14; tailPhase = rng.range(0, 6); beat = 1; beatT = 1; boutLeft = rng.range(3, 6); gliding = false
        trail = []
        var a = a0 - (Self.TL + 8)
        while a < a0 { trail.append(lapPoint(a)); a += ts }
        lastDisturb = -1; frightUntil = 0; startle = 0
        started = true
        computeSpine()
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-9 < simTime || !started { reset() }
        world.beginFrame()
        var n = 0
        while simTime + Double(h) <= context.time + 1e-9 && n < 60 * 600 {
            simTime += Double(h)
            step(context)
            n += 1
        }
        computeSpine()
        pose()
        publish()
    }

    func nearestLap(_ p: SIMD3<Float>) -> Int {
        var best = lapIdx, bd = Float.infinity
        for k in -12...24 {
            let i = (lapIdx + k + lap.count) % lap.count
            let d = simd_distance_squared(lap[i], p)
            if d < bd { bd = d; best = i }
        }
        if bd > 400 { for i in lap.indices { let d = simd_distance_squared(lap[i], p); if d < bd { bd = d; best = i } } }
        return best
    }

    func step(_ ctx: AquariumContext) {
        guard let sc = scene else { return }
        // a knock: a startled burst to the back of the tank, beating harder until the fright clock lets it settle
        for d in ctx.disturbances where d.time > lastDisturb && d.time <= simTime {
            lastDisturb = d.time
            if d.glassTap != nil {
                let id = Int(truncatingIfNeeded: seed)
                frightUntil = sc.frightRelease(id: id, boldness: 0.9) ?? (simTime + 7)
                startle = 1
                beatT = 1; gliding = false; boutLeft = 4
            }
        }
        startle = max(0, startle - h * 0.5)
        let frightened = simTime < frightUntil
        lapIdx = nearestLap(head)
        var target = lapPoint(lapArc[lapIdx] + 26)
        target.y += 3.5 * sin(Float(simTime) * 0.07 + 1)
        if frightened { target.z = max(-45, target.z - 9) }
        // the album: over it, never across its face
        for o in sc.sleeveObstacles where !o.falling {
            let r = max(o.half.x, o.half.y)
            if abs(target.x - o.center.x) < r + 18 && target.z > o.center.z - 18 {
                target.y = max(target.y, min(sc.tank.waterline - 10, o.center.y + r + 14))
            }
        }
        // the net: wide of it and under it
        if let nb = world.netBox {
            let probe = head + forward * 15
            let d = nb.distance(to: probe)
            if d < 22 {
                var away = probe - nb.center; away.y = 0
                if simd_length(away) < 1e-3 { away = SIMD3(1, 0, 0) }
                target += simd_normalize(away) * (22 - d) * 1.5
                target.y = min(target.y, nb.center.y - nb.half.y - 16)
            }
        }
        // steering: a rate-limited, smoothly building turn (long gliding turns)
        let to = target - head
        let wantYaw = atan2(-to.z, to.x)
        let wantPitch = max(-0.28, min(0.28, atan2(to.y, simd_length(SIMD2(to.x, to.z)))))
        let maxRate = speed / 14
        let rateWant = max(-maxRate, min(maxRate, critterAngle(wantYaw, yaw) * 1.1))
        yawRate += (rateWant - yawRate) * min(1, h * 1.6)
        yaw += yawRate * h
        pitch += (wantPitch - pitch) * min(1, h * 0.9)
        roll += ((-yawRate * 0.28) - roll) * min(1, h * 1.5)
        roll = max(-0.3, min(0.3, roll))
        // bouts of beats and short glides
        boutLeft -= h
        if boutLeft <= 0 {
            if gliding || frightened { gliding = false; boutLeft = rng.range(4, 8) } else { gliding = true; boutLeft = rng.range(1.2, 2.6) }
        }
        beatT = gliding ? 0.3 : 1
        beat += (beatT - beat) * min(1, h * (gliding ? 0.9 : 1.6))
        let freq: Float = 0.72 + 0.25 * beat + 0.9 * startle
        tailPhase += h * 2 * .pi * freq
        let wantSpeed: Float = (frightened ? 19 : 13.5) * (0.78 + 0.22 * beat) + 10 * startle
        speed += (wantSpeed - speed) * min(1, h * 0.5)
        let old = head
        head += forward * speed * h
        // hard limits: never into rock, the sand, the glass or the surface
        let dr = world.sdf(head)
        if dr < 5 {
            let e: Float = 0.5
            var g = SIMD3<Float>(world.sdf(head + SIMD3(e, 0, 0)) - world.sdf(head - SIMD3(e, 0, 0)),
                                 world.sdf(head + SIMD3(0, e, 0)) - world.sdf(head - SIMD3(0, e, 0)),
                                 world.sdf(head + SIMD3(0, 0, e)) - world.sdf(head - SIMD3(0, 0, e)))
            if simd_length(g) < 1e-4 { g = SIMD3(0, 1, 0) }
            head += simd_normalize(g) * (5 - dr)
        }
        for o in sc.sleeveObstacles where o.distance(to: head) < 5 {
            head.y += min(1, 5 - o.distance(to: head))
        }
        head.x = max(-64, min(64, head.x))
        head.z = max(-49, min(-7, head.z))
        head.y = max(world.sand(head.x, head.z) + 9, min(sc.tank.waterline - 7, head.y))
        velocity = (head - old) / h
        // the trail the body follows
        if let last = trail.last {
            var l = last
            var d = simd_distance(head, l)
            while d >= ts {
                l = l + (head - l) * (ts / d)
                trail.append(l)
                d = simd_distance(head, l)
            }
        } else { trail.append(head) }
        let keep = Int((Self.TL + 10) / ts)
        if trail.count > keep + 40 { trail.removeFirst(trail.count - keep) }
    }

    func trailPoint(_ s: Float) -> SIMD3<Float> {
        guard let last = trail.last else { return head - forward * s }
        let gap = simd_distance(head, last)
        if s <= gap { return gap > 1e-5 ? head + (last - head) * (s / gap) : head }
        let k = (s - gap) / ts
        let i = Int(k)
        let fr = k - Float(i)
        let n = trail.count
        let a = trail[max(0, n - 1 - i)], b = trail[max(0, n - 2 - i)]
        if n - 2 - i < 0 { return trail[0] - simd_normalize(trail[min(1, n - 1)] - trail[0] + SIMD3(1e-5, 0, 0)) * ((s - gap) - Float(n - 1) * ts) }
        return a + (b - a) * fr
    }

    func computeSpine() {
        let TL = Self.TL
        var pts = pivots.map { trailPoint($0) }
        // the swimming wave: stiff in front, growing to the tail; the head yaws against the tail
        let At = 0.06 * TL * beat * (1 + 0.4 * startle)
        let lambda = 0.95 * TL
        let tailNow = sin(2 * .pi * TL / lambda - tailPhase)
        for i in pts.indices {
            let s = pivots[i]
            let tng = simd_normalize(trailPoint(max(0, s - 1)) - trailPoint(s + 1) + SIMD3(1e-5, 0, 0))
            var side = simd_cross(SIMD3<Float>(0, 1, 0), tng)
            if simd_length(side) < 1e-3 { side = SIMD3(0, 0, 1) }
            side = simd_normalize(side)
            let f = s / TL
            var lat = At * (0.04 + 0.96 * pow(f, 2.3)) * sin(2 * .pi * s / lambda - tailPhase)
            if f < 0.3 { lat -= 0.011 * TL * beat * pow(1 - f / 0.3, 2) * tailNow }
            pts[i] += side * lat
        }
        spine = pts
    }

    func pose() {
        guard spine.count == pivots.count else { return }
        let root = spine[0]
        skeleton.simdPosition = root
        for i in spine.indices {
            var fwd = spine[max(0, i - 1)] - spine[min(spine.count - 1, i + 1)]
            if i <= 1 { fwd = spine[0] - spine[2] }
            fwd = simd_normalize(fwd + SIMD3(1e-6, 0, 0))
            // the bank into a turn, less toward the tail
            var up = SIMD3<Float>(0, 1, 0)
            let side = simd_normalize(simd_cross(fwd, up) + SIMD3(0, 0, 1e-6))
            let r = roll * (1 - 0.4 * pivots[i] / Self.TL)
            up = up * cos(r) + side * sin(r)
            let f = creatureFrame(fwd, up)
            boneNodes[i].simdTransform = creatureBoneTransform(pivot: spine[i] - root, bind: matrix_identity_float3x3, now: f)
        }
    }

    func publish() {
        guard let sc = scene, spine.count > 6 else { return }
        let c = spine[4]
        let dir = simd_normalize(spine[1] - spine[8])
        let q = simd_quatf(from: SIMD3(1, 0, 0), to: dir)
        world.publish(center: c, half: SIMD3(0.36 * Self.TL, 0.1 * Self.TL, 0.14 * Self.TL), orientation: q, velocity: velocity)
        society?.cruisers = [FishBody(position: spine[3], velocity: velocity, forward: dir, radius: 0.45 * Self.TL, threat: frightUntil > simTime ? 0.6 : 0.25)]
        _ = sc
    }

    /// Distance from p to the shark's body (cm, its surface roughly), for the others' fear of it.
    public func distanceToBody(_ p: SIMD3<Float>) -> Float {
        guard spine.count > 2 else { return simd_distance(p, head) }
        var best = Float.infinity
        for i in 0..<(spine.count - 1) {
            let a = spine[i], b = spine[i + 1]
            let ab = b - a
            let t = max(0, min(1, simd_dot(p - a, ab) / max(1e-5, simd_dot(ab, ab))))
            best = min(best, simd_distance(p, a + ab * t))
        }
        return best - 0.06 * Self.TL
    }

    // MARK: - Skin

    /// The body skin (u along the body from the snout, v round it: 0 the right side, 0.25 the back, 0.75 the belly):
    /// countershading with a soft wavy line, the white flank band reaching forward from the pelvic fins, the five gill
    /// slits, the mouth's crescent and the nostrils under the snout, the pores on the snout, a faint lateral line.
    /// Painted once per process and quality level (a tank swap reuses them).
    static var skinCache: [Bool: (albedo: CGImage?, normal: CGImage?)] = [:]
    static func skin(top: Bool) -> (albedo: CGImage?, normal: CGImage?) {
        let W = top ? 2048 : 1024, H = top ? 1024 : 512
        let TL = Self.TL, sEnd: Float = 0.83 * TL
        var px = [SIMD3<Float>](repeating: .zero, count: W * H)
        var hgt = [Float](repeating: 0, count: W * H)
        let back = SIMD3<Float>(0.47, 0.44, 0.38), belly = SIMD3<Float>(0.93, 0.93, 0.91)
        var rng = AquariumRandom(seed: 0x5A4C)
        var pores = [(Float, Float)]()
        for _ in 0..<(top ? 260 : 160) { pores.append((rng.range(0.004, 0.1), rng.unit())) }
        for y in 0..<H {
            let v = (Float(y) + 0.5) / Float(H)
            let ang = v * 2 * .pi
            let sn = sin(ang), cs = cos(ang)
            for x in 0..<W {
                let u = (Float(x) + 0.5) / Float(W)
                let f = u * sEnd / TL          // fraction of TL
                // countershading: the line sits a little below the side, wavy
                let wav = 0.06 * (AQNoise.fbm(f * 14, cs > 0 ? 1 : 5, octaves: 2, seed: 3) - 0.5)
                var line: Float = -0.12 + wav + 0.18 * aqSmoothstep(0.1, 0.0, f)
                // the flank band: white reaching up and forward from the pelvic fins
                let band = aqSmoothstep(0.33, 0.5, f) * (1 - aqSmoothstep(0.53, 0.62, f))
                line += 0.36 * band * (0.8 + 0.2 * aqSmoothstep(0.34, 0.5, f))
                let whiteK = aqSmoothstep(line + 0.05, line - 0.05, sn)
                var c = simd_mix(back, belly, SIMD3(repeating: whiteK))
                // the darker edge of the back along the band's top, the back darker along the midline
                c *= 1 - 0.18 * aqSmoothstep(0.08, 0.0, abs(sn - line - 0.06)) * band
                c *= 1 - 0.1 * aqSmoothstep(0.5, 1.0, sn)
                c *= 0.95 + 0.08 * AQNoise.fbm(f * 60, v * 30, octaves: 3, seed: 9)
                var hh: Float = 0.15 * (AQNoise.fbm(f * 220, v * 110, octaves: 2, seed: 13) - 0.5)   // denticle grain
                // gill slits: five vertical slits each side above the pectorals, the last shortest
                for (gi, gf) in [Float(0.172), 0.188, 0.204, 0.22, 0.235].enumerated() {
                    let top0: Float = 0.36 - Float(gi) * 0.03, bot0: Float = -0.3 + Float(gi) * 0.02
                    if sn > bot0 && sn < top0 {
                        let df = abs(f - gf - 0.004 * sn) * TL
                        let ends = aqSmoothstep(bot0, bot0 + 0.08, sn) * aqSmoothstep(top0, top0 - 0.08, sn)
                        let slit = aqSmoothstep(0.09, 0.02, df) * ends
                        c = simd_mix(c, c * 0.32, SIMD3(repeating: slit))
                        hh -= 1.5 * aqSmoothstep(0.14, 0.0, df) * ends
                        hh += 0.5 * aqSmoothstep(0.3, 0.14, df) * ends
                    }
                }
                // the mouth: a crescent under the head, dark lips; the nostrils ahead of it
                if sn < -0.4 {
                    let lat = cs / max(0.3, -sn)
                    let mf = 0.062 + 0.034 * min(1, lat * lat / 0.5)
                    if abs(lat) < 0.75 {
                        let dm = abs(f - mf) * TL
                        c = simd_mix(c, SIMD3(0.12, 0.1, 0.1), SIMD3(repeating: aqSmoothstep(0.12, 0.03, dm)))
                        hh -= 1.6 * aqSmoothstep(0.16, 0.0, dm)
                    }
                    for nx: Float in [-0.42, 0.42] {
                        let dn = sqrt(pow((f - 0.027) * TL / 0.18, 2) + pow((lat - nx) * 2.2, 2))
                        c = simd_mix(c, SIMD3(0.18, 0.16, 0.15), SIMD3(repeating: aqSmoothstep(1.0, 0.6, dn)))
                        hh -= 0.8 * aqSmoothstep(1.1, 0.5, dn)
                    }
                }
                // pores on the snout (ampullae), fine dark dots
                if f < 0.11 {
                    for p in pores {
                        var dv = abs(v - p.1); dv = min(dv, 1 - dv)
                        let dd = sqrt(pow((f - p.0) * TL, 2) + pow(dv * 9, 2))
                        if dd < 0.07 { c *= 0.75; hh -= 0.4 }
                    }
                }
                // the lateral line: a faint pale thread along the upper flank
                let ll = aqSmoothstep(0.012, 0.0, abs(sn - (0.3 - 0.1 * f))) * aqSmoothstep(0.2, 0.3, f)
                c = simd_mix(c, c * 1.18, SIMD3(repeating: ll * 0.5))
                px[y * W + x] = c
                hgt[y * W + x] = hh
            }
        }
        return (RHKit.image(W, H, px), RHKit.normalMap(W, H, hgt, strength: top ? 1.4 : 0.9))
    }

    /// The fins (uv.x >= 10: 10 * id + chord, uv.y span, +2 on the underside): grey-brown above, white under the paired
    /// fins, the black tips and the caudal's dark trailing margin, faint fin rays.
    static let surfaceShader = """
    #pragma body
    float2 shUV = _surface.diffuseTexcoord;
    if (shUV.x > 9.5) {
        float shId = floor(shUV.x / 10.0 + 0.001);
        float shU = shUV.x - shId * 10.0;
        float shUnder = shUV.y > 1.5 ? 1.0 : 0.0;
        float shV = shUV.y - shUnder * 2.0;
        float3 shBack = float3(0.47, 0.44, 0.38);
        float3 shC = shBack;
        bool shPaired = (shId > 1.5 && shId < 3.5);
        if (shPaired && shUnder > 0.5) { shC = mix(float3(0.9, 0.9, 0.88), shBack, smoothstep(0.75, 1.0, shU) * 0.4); }
        float shTip = 1.0;
        float shEdge = 0.0;
        if (shId < 1.5) { shTip = 0.70 + 0.06 * shU; }
        else if (shId < 2.5) { shTip = 0.80 - 0.05 * shU; }
        else if (shId < 3.5) { shTip = 0.74; }
        else if (shId < 4.5) { shTip = 0.62; }
        else if (shId < 5.5) { shTip = 0.55; }
        else if (shId < 6.5) { shTip = 0.84; shEdge = smoothstep(0.80, 0.95, shU) * smoothstep(0.15, 0.4, shV); }
        else { shTip = 0.58; }
        float shBlack = max(smoothstep(shTip - 0.025, shTip + 0.025, shV), shEdge);
        // the pale band under the dorsal's black tip
        if (shId < 1.5) { shC = mix(shC, float3(0.74, 0.71, 0.64), smoothstep(shTip - 0.16, shTip - 0.06, shV) * (1.0 - shBlack) * 0.8); }
        // fin rays (ceratotrichia), very faint
        shC *= 0.96 + 0.05 * sin(shU * 90.0 + shV * 8.0);
        shC = mix(shC, float3(0.025, 0.025, 0.03), shBlack);
        _surface.diffuse.rgb = shC;
        _surface.roughness = 0.45;
    }
    """
}
