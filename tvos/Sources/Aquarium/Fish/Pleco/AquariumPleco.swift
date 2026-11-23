import Foundation
import SceneKit
import simd

// The bristlenose pleco (Ancistrus sp.), round 3: an armoured suckermouth catfish that clings to the inside of
// the FRONT GLASS, so the viewer sees its pale belly, the round oral disc rasping at the glass and the gill
// openings pumping. It creeps a few centimetres at a time; now and then it lets go and wriggles to a new place
// (another patch of glass, a stone, the wood), where it is seen from the side or above. A sleeve landing close by
// sends it darting to a low stone face; it comes back to the glass when the tank is calm again.
//
// The body is the generated mesh (Meshy multi-image-to-3D from a side, top and ventral plate), decimated to 6 k
// triangles, with the ventral photo baked onto the belly (`scripts/aquarium/pleco_belly_bake.py`,
// `pack_pleco.py`). One node, one draw call. Model space as every fish: nose +X, length 1, up +Y, right side +Z.
//
// Placement rules (the brief): the belly sits ON the glass plane exactly (the shader clamps every vertex to the
// belly plane while it clings, so fins and lips lie flat and nothing pokes through), low or in a corner, never in
// front of the album, and at least 12 cm above the sand line (the snail's progress bar runs along the bottom of
// the glass).

public final class AquariumPleco: AquariumAnimals {
    public let node = SCNNode()
    public var society: FishSociety?
    public let lengthCM: Float
    /// Albumfish: its memory of the album (FishAlbumFear; read for the trace, its own `react` does the clamping).
    private var albumFear = FishAlbumFearState(label: "albumfear.pleco")
    private var planMoved = false
    private let albumTemper = FishTemperament.named("pleco")

    struct Landmarks: Decodable {
        var belly: Float
        var top: Float
        var disc: [Float]
        var discR: Float
        var gillX: Float
        var halfWidth: Float
    }

    /// A place to cling: the contact point (true cm), the surface's outward normal (into the water) and whether
    /// it is the front glass.
    struct Surface {
        var point: SIMD3<Float>
        var normal: SIMD3<Float>
        var glass: Bool
    }

    enum Mode: Equatable { case cling, lift, swim, settle }

    private weak var scene: AquariumScene?
    private let body: SCNNode
    private var eyes: PlecoEyes?
    private var eyeTime: Double = 0
    private let material: SCNMaterial
    private let marks: Landmarks
    private var rng: AquariumRandom
    private let rng0: AquariumRandom
    private var tank: AquariumTankSpec
    private var sandHeight: ((Float, Float) -> Float)?

    // state (fixed steps from t = 0)
    private static let step = 1.0 / 60
    private var simTime = 0.0
    private var started = false
    private var mode: Mode = .cling
    private var surface: Surface
    private var startSurface: Surface
    private var heading: SIMD3<Float> = SIMD3(0, 1, 0)       // the nose's way along the surface
    private var pos = SIMD3<Float>.zero                       // the belly contact point
    private var fwd = SIMD3<Float>(0, 1, 0), up = SIMD3<Float>(0, 0, -1)
    private var vel = SIMD3<Float>.zero
    private var cling: Float = 1
    // creeping
    private var creepWait: Float = 2
    private var creepLeft: Float = 0, creepDur: Float = 1, creepFrom = SIMD3<Float>.zero, creepTo = SIMD3<Float>.zero
    private var creepTurn: Float = 0
    private var stayLeft: Float = 60
    private var rasping = true
    private var raspPhase: Float = 0, breathPhase: Float = 0, wavePhase: Float = 0
    private var waveAmp: Float = 0, bend: Float = 0, finScull: Float = 0
    private var tailIdle: Float = 0
    /// Motion 3: the resting fin fan's clock and its stroke phase (the fins scull on their own phase while it clings).
    private var idleT: Float = 0
    private var idleFan: Float = 0
    // the swim between surfaces: a cubic Bezier
    private var path: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) = (.zero, .zero, .zero, .zero)
    private var pathT: Float = 0, pathDur: Float = 1, liftT: Float = 0
    private var target: Surface?
    private var fromSurface: Surface?
    private var hideUntil: Double = -1
    private var coveredT: Float = 0
    /// How high it may creep on the glass here (34 cm; higher if it settled on a high side strip).
    private var glassTop: Float = 34
    private var calmUntil: Double = -1
    // surfaces it can use
    private var glassSpots: [SIMD2<Float>] = []
    private var rockSpots: [Surface] = []
    private var seen = Set<String>()
    private var external: [AquariumDisturbance] = []
    // tap the glass (AquariumHide.swift): it always dives to a low hidden spot and stays by the shared fright clock
    private let fid: Int
    private var tapHide = false
    private var tapPending: Double?
    private var quick = false            // a bolt: a short lift and settle
    private var liftDur: Float = 0.35, settleDur: Float = 0.6
    // Overnight motion pass: the swim is paced along the curve's length (it speeds up off the surface, slows on the
    // way in) and the arrival is a landing, not a placement: it comes in at an angle, mouth first, the disc grips,
    // the body swings down onto the surface after it, and the tail keeps working for a moment.
    private var arc: [Float] = []
    private var pathLen: Float = 1, pathS: Float = 0, pathV: Float = 0, vMax: Float = 1
    private var landHd = SIMD3<Float>(0, 1, 0)
    private var landMouth = SIMD3<Float>.zero
    private var landA0: Float = 0.4
    private var settleM0 = SIMD3<Float>.zero, settleV0 = SIMD3<Float>.zero, settleA: Float = 0.4, settleUp0 = SIMD3<Float>(0, 1, 0)
    private var tailT: Float = 0
    private var settleHd0 = SIMD3<Float>(0, 1, 0)
    /// How far the oral disc sits ahead of the belly's contact point (true cm).
    private var discAhead: Float { max(0.2, min(0.46, marks.disc.first ?? 0.36)) * lengthCM }

    /// Round 4 (extras): the oral disc's contact point while it clings to the front glass and rasps (nil otherwise),
    /// for the glass algae (`AquariumGlassGrazer`, adopted in AquariumGlassFilm.swift).
    public var glassRaspPoint: SIMD3<Float>? { mode == .cling && surface.glass && rasping ? surface.point : nil }
    /// Look development: hold on the glass at this contact point (x, y), heading up.
    public var pinGlass: SIMD2<Float>?
    /// Look development: let go at these times (s).
    public var forcedMoves: [Double] = []

    public init?(scene: AquariumScene, scale: Float, seed: String = "fish.pleco", start: SIMD2<Float>? = nil) {
        guard let meshURL = AquariumFishAssets.url("pleco", "mesh.bin"), let data = try? Data(contentsOf: meshURL),
              let jURL = AquariumFishAssets.url("pleco", "pleco.json"), let jd = try? Data(contentsOf: jURL),
              let lm = try? JSONDecoder().decode(Landmarks.self, from: jd),
              let geo = AquariumPleco.geometry(data) else { return nil }
        self.scene = scene
        self.tank = scene.tank
        self.marks = lm
        self.lengthCM = 12 * scale
        fid = FishPanic.id(seed)
        rng = scene.random.fork(seed)
        rng0 = rng
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AquariumFishAssets.image("pleco", "albedo.jpg")
        m.diffuse.mipFilter = .linear
        m.roughness.contents = NSNumber(value: 0.55)
        m.metalness.contents = NSNumber(value: 0.02)
        m.clearCoat.contents = NSNumber(value: 0.18)
        m.clearCoatRoughness.contents = NSNumber(value: 0.35)
        m.isDoubleSided = false
        scene.medium.apply(to: m, extra: [.geometry: PlecoShader.geometry, .surface: PlecoShader.surface(scene)])   // (fishlook: surface)
        PlecoShader.bindSurface(m, scene: scene)
        material = m
        geo.materials = [m]
        body = SCNNode(geometry: geo)
        body.castsShadow = true
        node.name = "fish.pleco"
        node.addChildNode(body)
        // round 4: real eyes over the painted ones (PlecoEyes.swift)
        eyes = PlecoEyes(parent: body, medium: scene.medium, rng: rng.fork("eyes"))
        surface = Surface(point: SIMD3(-52, 24, -0.12), normal: SIMD3(0, 0, -1), glass: true)
        startSurface = surface
        PlecoShader.setConstants(on: m, marks: lm)
        buildSpots(scene)
        if let s = start { surface.point = SIMD3(s.x, s.y, AquariumPleco.glassZ) }
        else { surface = pickGlass(awayFrom: nil) }
        startSurface = surface
        // look development: AQ_PLECO_MOVES="20,45" lets go at those scene times (AQ_PLECO_GLASS=1: to the glass)
        if let e = ProcessInfo.processInfo.environment["AQ_PLECO_MOVES"] {
            forcedMoves = e.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.sorted()
        }
        reset()
    }

    /// The contact plane on the front glass (true cm): a hair inside its inner face, so the flattened belly
    /// lies on it without z-fighting.
    static let glassZ: Float = -0.12

    // MARK: assets

    private static func geometry(_ d: Data) -> SCNGeometry? {
        d.withUnsafeBytes { raw -> SCNGeometry? in
            guard raw.count > 20, raw[0] == 65, raw[1] == 81, raw[2] == 70, raw[3] == 77 else { return nil }
            func u32(_ o: Int) -> Int { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))) }
            let n = u32(8), g = u32(12)
            guard g >= 1 else { return nil }
            let count = u32(16)
            var o = 16 + 4 * g
            guard raw.count >= o + n * 32 + count * 4 else { return nil }
            var p = [SCNVector3](), nm = [SCNVector3](), uv = [CGPoint]()
            p.reserveCapacity(n); nm.reserveCapacity(n); uv.reserveCapacity(n)
            for _ in 0..<n {
                func f(_ k: Int) -> Float { raw.loadUnaligned(fromByteOffset: o + 4 * k, as: Float.self) }
                p.append(SCNVector3(f(0), f(1), f(2))); nm.append(SCNVector3(f(3), f(4), f(5))); uv.append(CGPoint(x: CGFloat(f(6)), y: CGFloat(f(7))))
                o += 32
            }
            var idx = [UInt32](repeating: 0, count: count)
            for k in 0..<count { idx[k] = raw.loadUnaligned(fromByteOffset: o + 4 * k, as: UInt32.self) }
            let el = SCNGeometryElement(indices: idx, primitiveType: .triangles)
            return SCNGeometry(sources: [SCNGeometrySource(vertices: p), SCNGeometrySource(normals: nm), SCNGeometrySource(textureCoordinates: uv)],
                               elements: [el])
        }
    }

    public var triangleCount: Int { body.geometry?.elements.reduce(0) { $0 + $1.primitiveCount } ?? 0 }

    // MARK: places

    /// Lowest the contact point may sit on the glass at x for a body heading `h` (the whole fish 12 cm above the
    /// sand line, plus a centimetre).
    private func glassFloor(_ x: Float, heading h: SIMD3<Float>) -> Float {
        let L = lengthCM
        let sand = sandHeight?(x, -1) ?? scene?.sandHeight(x: x, z: -1) ?? 4
        let reach = 0.5 * L * abs(h.y) + 0.24 * L * abs(h.x)
        return sand + 13 + reach
    }

    private func buildSpots(_ scene: AquariumScene) {
        // the glass: the lower corners and the low side thirds (never the middle, where the album stands)
        var r = rng.fork("spots")
        glassSpots = []
        for k in 0..<10 {
            let side: Float = k % 2 == 0 ? -1 : 1
            let x = side * r.range(44, 66 - 0.3 * lengthCM)
            let y = r.range(0, 1)
            glassSpots.append(SIMD2(x, y))   // y is a 0...1 fraction of the allowed band, resolved when chosen
        }
        // and the side strips higher up, by the frame (for when albums stand in front of both lower corners); a
        // fraction above 1 reaches up to 56 cm
        for k in 0..<6 {
            let side: Float = k % 2 == 0 ? -1 : 1
            glassSpots.append(SIMD2(side * r.range(66 - 0.45 * lengthCM, 66 - 0.3 * lengthCM), r.range(1.2, 2.0)))
        }
        // stones and wood: surfaces facing up or toward the room, low in the tank, out of the sleeves' spots
        rockSpots = []
        guard let hs = scene.hardscape else { return }
        for _ in 0..<900 where rockSpots.count < 24 {
            var p = SIMD3<Float>(r.range(-62, 62), r.range(6, 38), r.range(-46, -8))
            var ok = false
            for _ in 0..<24 {
                let d = hs.distance(to: p)
                if abs(d) < 0.3 { ok = true; break }
                let g = gradient(hs, p)
                p -= g * d
            }
            guard ok else { continue }
            let n = gradient(hs, p)
            guard n.y > 0.35 || n.z > 0.55 else { continue }
            guard p.y < 40, p.z < -6 else { continue }
            if let sc = scene.scape, sc.inSleeveVolume(p, margin: 6) || sc.inFrontOfSleeve(p, margin: 4) { continue }
            // not on an anemone, a worm or an urchin, nor in a stem clump
            if scene.stemObstacles.contains(where: { st in
                st.softness <= 0.3 && simd_length(SIMD2(p.x - st.base.x, p.z - st.base.z)) < st.radius + 0.35 * lengthCM
                    && p.y < st.base.y + st.height + 4 && p.y > st.base.y - 6
            }) { continue }
            // room for the body: the water above the surface must be clear for a body length
            if hs.distance(to: p + n * 0.5 * lengthCM) < 0.3 * lengthCM { continue }
            // flat enough under the body: the surface a half length either way along it is within 2 cm
            let t = simd_normalize(simd_cross(n, abs(n.y) > 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)))
            let a = hs.distance(to: p + t * 0.4 * lengthCM), b = hs.distance(to: p - t * 0.4 * lengthCM)
            if abs(a) > 3.5 || abs(b) > 3.5 { continue }
            if p.y < scene.sandHeight(x: p.x, z: p.z) + 0.3 * lengthCM { continue }    // a stone face, not the sand at its foot
            rockSpots.append(Surface(point: p, normal: n, glass: false))
        }
        if ProcessInfo.processInfo.environment["AQ_PLECO_LOG"] != nil { print("pleco: \(rockSpots.count) stone and wood spots") }
    }

    private func gradient(_ hs: AquariumHardscape, _ p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 0.6
        let d = hs.distance(to: p)
        let g = SIMD3(hs.distance(to: p + SIMD3(e, 0, 0)) - d, hs.distance(to: p + SIMD3(0, e, 0)) - d, hs.distance(to: p + SIMD3(0, 0, e)) - d)
        return simd_length(g) > 1e-6 ? simd_normalize(g) : SIMD3(0, 1, 0)
    }

    /// Whether a contact point on the glass would cover a resting sleeve on the TV.
    private func coversSleeve(_ p: SIMD3<Float>) -> Bool { coverDepth(p) > 0 }

    /// How far (cm) the pleco's disc at p reaches into a resting sleeve's box on the TV (0: clear of every album).
    private func coverDepth(_ p: SIMD3<Float>) -> Float {
        let q = SIMD2<Float>(p.x, p.y - 40.5)
        let r = 0.42 * lengthCM
        var worst: Float = 0
        for o in scene?.sleeveObstacles ?? [] {
            var lo = SIMD2<Float>(repeating: 1e4), hi = SIMD2<Float>(repeating: -1e4)
            for k in 0..<8 {
                let c = SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * o.half
                let sp = FishSociety.screen(o.center + o.orientation.act(c))
                lo = simd_min(lo, sp); hi = simd_max(hi, sp)
            }
            let dx = max(lo.x - q.x, q.x - hi.x), dy = max(lo.y - q.y, q.y - hi.y)
            let outside = max(dx, dy)            // < 0 inside the box
            worst = max(worst, r - outside)
        }
        return max(0, worst)
    }

    private func coversSleeveOld(_ p: SIMD3<Float>) -> Bool {
        // the sleeve's box as the TV shows it (its eight corners projected), against the pleco's disc
        let q = SIMD2<Float>(p.x, p.y - 40.5)
        let r = 0.42 * lengthCM
        for o in scene?.sleeveObstacles ?? [] {
            var lo = SIMD2<Float>(repeating: 1e4), hi = SIMD2<Float>(repeating: -1e4)
            for k in 0..<8 {
                let c = SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * o.half
                let sp = FishSociety.screen(o.center + o.orientation.act(c))
                lo = simd_min(lo, sp); hi = simd_max(hi, sp)
            }
            if q.x > lo.x - r && q.x < hi.x + r && q.y > lo.y - r && q.y < hi.y + r { return true }
        }
        return false
    }

    private func pickGlass(awayFrom danger: SIMD3<Float>?) -> Surface {
        var best = surface, bestScore = -Float.infinity
        for (k, g) in glassSpots.enumerated() {
            let h = SIMD3<Float>(0, 1, 0)
            let lo = glassFloor(g.x, heading: h), hi = max(lo + 1, 30)
            let y = g.y <= 1 ? lo + (hi - lo) * g.y : hi + (56 - hi) * (g.y - 1)
            let p = SIMD3(g.x, y, AquariumPleco.glassZ)
            var score = rng.range(0, 10) - Float(k % 3)
            score -= min(100, coverDepth(p) * 4) + (coversSleeve(p) ? 20 : 0)
            if g.y > 1 { score -= 6 }      // the high strips only when the low ones are taken
            if let d = danger { score += min(80, simd_length(p - d)) * 0.5 }
            if simd_length(p - pos) < 10 { score -= 30 }
            if danger == nil { score -= simd_length(p - pos) * 0.12 }      // a near patch of glass, mostly
            if score > bestScore { bestScore = score; best = Surface(point: p, normal: SIMD3(0, 0, -1), glass: true) }
        }
        return best
    }

    private func pickRock(awayFrom danger: SIMD3<Float>?, low: Bool) -> Surface? {
        guard !rockSpots.isEmpty else { return nil }
        var best: Surface?, bestScore = -Float.infinity
        for s in rockSpots {
            if let sc = scene?.scape, sc.inSleeveVolume(s.point, margin: 6) { continue }
            if (scene?.sleeveObstacles ?? []).contains(where: { $0.distance(to: s.point) < 0.6 * lengthCM }) { continue }
            let dist = simd_length(s.point - pos)
            if danger == nil && dist > 70 { continue }     // it does not cross the whole tank in open water
            var score = rng.range(0, 12) - dist * 0.4
            if low { score -= s.point.y * 0.8 + max(0, s.normal.z) * 10 }    // hiding: low, facing away from the room
            if let d = danger { score += min(80, simd_length(s.point - d)) * 0.6 }
            if score > bestScore { bestScore = score; best = s }
        }
        return best
    }

    // MARK: pose

    private func basis(for s: Surface, heading h: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let n = s.normal
        var f = h - n * simd_dot(h, n)
        if simd_length(f) < 1e-3 { f = simd_cross(n, SIMD3(1, 0, 0)) }
        return (simd_normalize(f), n)
    }

    private func reset() {
        rng = rng0
        _ = rng.fork("spots")
        simTime = 0
        mode = .cling
        cling = 1
        surface = startSurface
        if let pg = pinGlass { surface = Surface(point: SIMD3(pg.x, pg.y, AquariumPleco.glassZ), normal: SIMD3(0, 0, -1), glass: true) }
        heading = simd_normalize(SIMD3(surface.point.x > 0 ? -0.35 : 0.35, 1, 0))
        pos = surface.point
        glassTop = max(34, pos.y + 3)
        (fwd, up) = basis(for: surface, heading: heading)
        stayLeft = pinGlass != nil ? 1e9 : rng.range(40, 90)
        creepWait = rng.range(1, 3)
        creepLeft = 0
        hideUntil = -1; calmUntil = -1
        tapHide = false; tapPending = nil; quick = false; liftDur = 0.35; settleDur = 0.6
        tailT = 0
        coveredT = 0
        external = []
        seen = []
        started = true
    }

    // MARK: update

    public func update(context: AquariumContext) {
        sandHeight = context.sandHeight
        if !started || context.time + 1e-6 < simTime { reset() }
        for d in context.disturbances {
            let key = String(format: "%.4f:%.2f:%.2f:%.2f", d.time, d.position.x, d.position.y, d.position.z)
            if !seen.contains(key) { seen.insert(key); external.append(d) }
        }
        let h = Float(Self.step)
        while simTime + Self.step <= context.time + 1e-7 {
            external.sort { $0.time < $1.time }
            while let d = external.first, d.time <= simTime + Self.step { external.removeFirst(); react(to: d) }
            if let t = tapPending, t <= simTime { tapPending = nil; tapBolt() }
            if let t = forcedMoves.first, t <= simTime {
                forcedMoves.removeFirst()
                // (look development, round 4: AQ_PLECO_ROCK=1 sends a forced move to a stone, to see it side on)
                let env = ProcessInfo.processInfo.environment
                let rock = env["AQ_PLECO_GLASS"] == nil && (env["AQ_PLECO_ROCK"] != nil || rng.unit() < 0.5)
                letGo(to: rock ? pickRock(awayFrom: nil, low: false) : nil)
            }
            stepOnce(h, flow: context.flow.flow(at: pos, time: simTime))
            if FishAlbumFear.trace || FishAlbumFear.needs(scene, albumFear) {
                FishAlbumFear.read(scene, &albumFear, pos: pos, L: lengthCM, speed: simd_length(vel), albumTemper, kind: "pleco")
                // albumfish r4: off the next album's way down and landing spot (glass in front of it included) as soon as it
                // is planned, at its usual pace to another surface; never ridden past by a falling board
                if FishAlbumFear.enabled && albumFear.avoid > 0.1 && mode == .cling && !planMoved {
                    planMoved = true
                    letGo(to: pickRock(awayFrom: pos - albumFear.avoidDir * 30, low: false), danger: pos - albumFear.avoidDir * 30)
                }
                if albumFear.avoid <= 0 { planMoved = false }
            }
            // fish fix 2 (audit): how close its body comes to an album (the swim path is lifted over them when planned)
            FishAlbumKeepOut.track("pleco", scene, pos: pos + fwd * (0.1 * lengthCM), forward: fwd, halfLength: 0.4 * lengthCM, reach: 0.18 * lengthCM, t: simTime)
            if AQMotionLog.on && mode == .cling && tailT <= 0 && Int(simTime * 60) % 30 == 0 {
                // motion 3: the resting pleco's idle life (fin fan, tail sway, creeping) and where it is
                AQMotionLog.write(simTime, "pleco", String(format: "idle fan %.2f wave %.3f bend %.3f creep %d glass %d", finScull, waveAmp, bend, creepLeft > 0 ? 1 : 0, surface.glass ? 1 : 0), pos)
            }
            if AQMotionLog.on && (mode != .cling || tailT > 0) && Int(simTime * 60) % 6 == 0 {
                AQMotionLog.write(simTime, "pleco", String(format: "%@ cling %.2f speed %.1f", "\(mode)", cling, simd_length(vel)), pos)
            }
            simTime += Self.step
        }
        apply()
        // round 4: the eyes jump on their own (quicker while it is wary)
        if eyeTime > simTime { eyes?.reset(); eyeTime = 0 }
        eyes?.update(dt: Float(simTime - eyeTime), alert: simTime < calmUntil ? 1 : 0)
        eyeTime = simTime
    }

    private func react(to d: AquariumDisturbance) {
        if d.glassTap != nil { tapPending = d.felt(at: pos).time + 0.06; return }   // round 5: always a full scare
        let d = d.felt(at: pos)   // tap the glass (AquariumTapGlass.swift)
        let r = simd_length(d.position - pos)
        let reach = (35 + 50 * d.strength) * sqrt(lengthCM / 12)
        guard r < reach, mode == .cling || mode == .settle else { return }
        // albumfish: an album event (no knock, strength >= 0.5): a pleco clamps down and sits tight; only one right under
        // the splash lets go, and it is out again in 10 to 20 s (it is a bottom fish, not a bolter)
        let album = d.strength >= 0.5 && FishAlbumFear.enabled
        calmUntil = simTime + Double(album ? rng.range(4, 9) : rng.range(6, 12))
        // far away: it clamps down and keeps still; close: it lets go and darts to a low stone
        if r < reach * (album ? 0.3 : 0.55) && pinGlass == nil {
            hideUntil = simTime + Double(album ? rng.range(10, 20) : rng.range(25, 50))
            letGo(to: pickRock(awayFrom: d.position, low: true), danger: d.position, fast: true)
        } else {
            rasping = false
            creepLeft = 0
            creepWait = Float(calmUntil - simTime)
        }
    }

    /// A knock reached it: dive to a low spot the couch cannot see (a stone's foot, a thicket, the cave), whatever it was
    /// doing and wherever it is, and keep still until the shared fright clock lets it out.
    private func tapBolt() {
        guard let sc = scene else { return }
        let L = lengthCM
        if let r = sc.frightRelease(id: fid, boldness: AquariumScene.boldness(id: fid)) { calmUntil = max(calmUntil, r) }
        // already tucked away (a second knock): stay put, the clock has restarted
        if tapHide && mode == .cling && !surface.glass && sc.hiddenFromCouch(pos + up * (0.15 * L)) { return }
        tapHide = true
        creepLeft = 0
        rasping = false
        var dest: Surface?
        if let s = sc.hideSpot(from: pos, aboveSand: 0...6, reach: 90, claim: fid) {
            let sand = sc.sandHeight(x: s.position.x, z: s.position.z)
            dest = Surface(point: SIMD3(s.position.x, max(sand + 0.3, s.position.y - 0.15 * L), s.position.z), normal: SIMD3(0, 1, 0), glass: false)
        }
        // its own stone, if that hides it and is no further than the open spot
        if let r = pickRock(awayFrom: sc.fright?.tap.knock, low: true), sc.hiddenFromCouch(r.point + r.normal * (0.15 * L)) {
            if dest == nil || simd_length(r.point - pos) < simd_length(dest!.point - pos) + 10 { dest = r }
        }
        if dest == nil {
            let kx = sc.fright?.tap.knock.x ?? 0
            let x = (kx > 0 ? -1 : 1) * (tank.width / 2 - 12), z = -tank.depth + 8
            dest = Surface(point: SIMD3(x, sc.sandHeight(x: x, z: z) + 0.3, z), normal: SIMD3(0, 1, 0), glass: false)
        }
        // from mid-swim: lift off from where it is
        surface.point = pos
        if mode != .cling { surface.normal = up }
        quick = true; liftDur = 0.18; settleDur = 0.3
        letGo(to: dest, danger: sc.fright?.tap.knock, fast: true)
    }

    private func letGo(to dest: Surface?, danger: SIMD3<Float>? = nil, fast: Bool = false) {
        var to = dest ?? pickGlass(awayFrom: danger)
        if to.glass && coversSleeve(to.point), let r = pickRock(awayFrom: danger, low: false) { to = r }   // all glass taken by albums
        fromSurface = surface
        target = to
        creepLeft = 0       // (a creep that began the same step must not carry on from the old spot after the swim)
        mode = .lift
        liftT = 0
        let L = lengthCM
        let a = pos + surface.normal * (0.35 * L)
        // the landing: the nose's way along the new surface (the way it is travelling, laid onto it; up the glass if
        // it comes straight at it), the angle it comes in at, and the belly point when the mouth first touches
        let n = to.normal
        var hd = (to.point - a) - n * simd_dot(to.point - a, n)
        if simd_length(hd) < 0.2 * L { hd = SIMD3(0, 1, 0) - n * n.y }
        if to.glass { hd.y = max(hd.y, 0.45 * simd_length(hd)) }      // on the glass it lands nose up or across, never head down
        hd = simd_length(hd) > 1e-4 ? simd_normalize(hd) : simd_normalize(simd_cross(n, SIMD3(1, 0, 0)))
        landHd = hd
        landA0 = quick ? 0.28 : rng.range(0.36, 0.5)
        let fwdA = simd_normalize(hd * cos(landA0) - n * sin(landA0))
        landMouth = to.point + hd * discAhead
        let dEnd = landMouth - fwdA * discAhead
        let dist = simd_length(dEnd - a)
        var c1 = a + surface.normal * (0.3 * L + 0.15 * dist) + SIMD3(0, 0.1 * dist, 0)
        // (the curve's last tangent is the approach: it comes in along fwdA, head first and slanted into the surface)
        var c2 = dEnd - fwdA * (0.35 * L + 0.2 * dist) + n * (0.08 * dist)
        // lift the curve over wood, stone and sleeves
        if let hs = scene?.hardscape {
            for _ in 0..<5 {
                var clear = true
                for k in 1..<12 {
                    let q = bez(a, c1, c2, dEnd, Float(k) / 12)
                    if hs.distance(to: q) < 0.3 * L || (scene?.sleeveObstacles ?? []).contains(where: { $0.distance(to: q) < 0.3 * L }) { clear = false; break }
                }
                if clear { break }
                c1 += SIMD3(0, 9, 4); c2 += SIMD3(0, 9, 4)
            }
        }
        c1.z = min(c1.z, -0.4 * L); c2.z = min(c2.z, -0.4 * L)
        // QA (round 4): the lift over wood and stone raised the control points up to 45 cm, so the swim arced out of
        // the water (seen at y 73 to 84, above the 81 cm tank top). A cubic Bezier stays inside its control points'
        // hull: keeping both controls under the surface keeps the whole swim in the water.
        let top = tank.waterline - 0.5 * L
        c1.y = min(c1.y, top); c2.y = min(c2.y, top)
        path = (a, c1, c2, dEnd)
        let speed = (quick ? 6.5 : (fast ? 2.6 : 1.1)) * L / sqrt(L / 12)     // body lengths per second, dynamically similar
        pathDur = max(quick ? 0.3 : 0.8, bezLength() / speed)
        pathT = 0
        // the arc-length table (for pacing by distance) and the speed it reaches between the easy start and the slowing in
        arc = [0]
        var prev = path.0
        for k in 1...32 { let q = bez(path.0, path.1, path.2, path.3, Float(k) / 32); arc.append(arc[k - 1] + simd_length(q - prev)); prev = q }
        pathLen = max(0.01, arc[32])
        vMax = speed * 1.15
        pathS = 0; pathV = 0.15 * vMax
        rasping = false
    }

    /// The curve parameter at distance `sd` along it (from the arc-length table).
    private func pathParam(_ sd: Float) -> Float {
        guard arc.count == 33 else { return min(1, sd / pathLen) }
        var k = 1
        while k < 32 && arc[k] < sd { k += 1 }
        let a = arc[k - 1], b = arc[k]
        return (Float(k - 1) + (b > a ? max(0, min(1, (sd - a) / (b - a))) : 1)) / 32
    }

    private func bez(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        let u = 1 - t
        return a * (u * u * u) + b * (3 * u * u * t) + c * (3 * u * t * t) + d * (t * t * t)
    }

    private func bezLength() -> Float {
        var l: Float = 0, prev = path.0
        for k in 1...16 { let q = bez(path.0, path.1, path.2, path.3, Float(k) / 16); l += simd_length(q - prev); prev = q }
        return l
    }

    private func stepOnce(_ h: Float, flow: SIMD3<Float>) {
        let L = lengthCM
        let ts = sqrt(L / 12)
        breathPhase += 2 * .pi * (1.1 + 0.9 * min(1, simd_length(vel) / L)) / ts * h
        switch mode {
        case .cling:
            cling = min(1, cling + h * 2)
            if tailT > 0 {
                // just landed: the tail still sweeps a few times, slower and smaller, the pectorals settling flat
                tailT -= h
                let k = max(0, tailT) / 1.6
                waveAmp += (0.06 * k - waveAmp) * min(1, h * 4)
                wavePhase += 2 * .pi * (0.9 + 1.2 * k) / ts * h
                finScull += (0.5 * k - finScull) * min(1, h * 3)
            } else {
                // motion 3 ("reads as a flat decal ... nothing moves at all"): a resting pleco is never quite still. Now and
                // then (every few seconds, on its own uneven clock) the pectorals and pelvics fan a few strokes and settle,
                // and the tail sways slowly to one side and back; between those only the gills and the disc work
                idleT += h
                let fan = min(1, max(0, AQNoise.value(idleT * 0.31, 3.7, seed: 81) * 2.4 - 1.05))
                let sway = max(0, AQNoise.value(idleT * 0.17, 9.1, seed: 83) * 2 - 1)
                waveAmp += (0.022 * sway - waveAmp) * min(1, h * 3)
                if sway > 0 { wavePhase += 2 * .pi * 0.7 / ts * h }
                finScull += (fan - finScull) * min(1, h * 4)
                if fan > 0 { idleFan += 2 * .pi * 1.6 / ts * h }
            }
            stayLeft -= h
            if simTime > calmUntil { rasping = true }
            // the shared fright clock lets it out: back to the glass like any pleco that has finished a rest
            if tapHide && !(scene?.isFrightened(id: fid, boldness: AquariumScene.boldness(id: fid), at: simTime) ?? false) {
                tapHide = false; calmUntil = simTime; stayLeft = 0; hideUntil = -1
            }
            // the idle tail: now and then a slow fan to one side and back
            tailIdle += h
            bend = 0.12 * sin(tailIdle * 0.5 / ts) * max(0, sin(tailIdle * 0.13))   // (motion 3: 0.12 from 0.05, so the fan of the tail reads)
            if rasping { raspPhase += 2 * .pi * 2.4 / ts * h }
            if creepLeft > 0 {
                // a creep: the disc lets go and grips again a few centimetres on; the tail gives a stroke or two
                creepLeft -= h
                let u = 1 - max(0, creepLeft) / creepDur
                let e = u * u * (3 - 2 * u)
                pos = creepFrom + (creepTo - creepFrom) * e
                let turn = creepTurn * h / creepDur
                heading = rotate(heading, about: surface.normal, by: turn)
                waveAmp = 0.05 * sin(.pi * u)
                wavePhase += 2 * .pi * 1.6 / ts * h
                rasping = false
                if creepLeft <= 0 { rasping = simTime > calmUntil; creepWait = rng.range(2.5, 9) }
            } else {
                creepWait -= h
                if creepWait <= 0 && simTime > calmUntil {
                    creepDur = rng.range(1.2, 2.4) * ts
                    creepLeft = creepDur
                    creepFrom = pos
                    var dir = heading
                    if surface.glass {
                        // turn away from the floor band, the middle and the side frames
                        let lo = glassFloor(pos.x, heading: heading)
                        if pos.y < lo + 2 && heading.y < 0.3 { creepTurn = (heading.x > 0 ? 1 : -1) * rng.range(0.6, 1.1) }
                        else if pos.y > glassTop - 2 && heading.y > -0.3 { creepTurn = (heading.x > 0 ? -1 : 1) * rng.range(0.6, 1.1) }
                        else if abs(pos.x) < 42 && heading.x * pos.x < 0 { creepTurn = (heading.y > 0 ? 1 : -1) * (pos.x > 0 ? 1 : -1) * rng.range(0.5, 1) }
                        else if abs(pos.x) > tank.width / 2 - 0.45 * L && heading.x * pos.x > 0 { creepTurn = (heading.y > 0 ? -1 : 1) * (pos.x > 0 ? 1 : -1) * rng.range(0.5, 1) }
                        else { creepTurn = rng.range(-0.45, 0.45) }
                    } else { creepTurn = rng.range(-0.5, 0.5) }
                    dir = rotate(heading, about: surface.normal, by: creepTurn * 0.5)
                    // motion 3: most creeps a few centimetres; every third or so a shuffle of most of a body length
                    let shuffle = rng.unit() < 0.35
                    if shuffle { creepDur *= 1.8; creepLeft = creepDur }
                    var to = pos + dir * (shuffle ? rng.range(0.6, 0.95) * L : rng.range(1, 3) * ts)
                    if surface.glass {
                        to.x = max(-tank.width / 2 + 0.45 * L, min(tank.width / 2 - 0.45 * L, to.x))
                        to.y = max(glassFloor(to.x, heading: heading), min(glassTop, to.y))
                        if abs(to.x) < 40 { to.x = (pos.x > 0 ? 40 : -40) }
                        if coversSleeve(to) { to = pos }
                        to.z = AquariumPleco.glassZ
                    } else if let hs = scene?.hardscape {
                        // stay on the stone: project back onto its surface
                        let d = hs.distance(to: to)
                        to -= gradient(hs, to) * d
                        if abs(hs.distance(to: to + surface.normal * 0.5 * L)) < 0.25 * L { to = pos }
                        // stay on the stone: not down onto the sand, not round onto a face turned away
                        let sand = sandHeight?(to.x, to.z) ?? scene?.sandHeight(x: to.x, z: to.z) ?? 3
                        if to.y < sand + 0.3 * L || simd_dot(gradient(hs, to), surface.normal) < 0.6 { to = pos; creepTurn += .pi * 0.5 }
                        surface.normal = simd_normalize(surface.normal * 0.7 + gradient(hs, to) * 0.3)
                    }
                    creepTo = to
                }
            }
            surface.point = pos
            // never in front of the album: a sleeve that came to rest behind it (or the first one, placed after the
            // scene was built) sends it elsewhere after a moment
            if surface.glass && pinGlass == nil && coversSleeve(pos) { coveredT += h } else { coveredT = 0 }
            if coveredT > 1.5 {
                coveredT = 0
                var dest = pickGlass(awayFrom: nil)
                if coversSleeve(dest.point), let r = pickRock(awayFrom: nil, low: false) { dest = r }
                if dest.glass && coverDepth(dest.point) > coverDepth(pos) - 3 {
                    coveredT = -40      // nowhere free (albums in front of every patch of glass it may use): stay put
                } else {
                    letGo(to: dest)
                    stayLeft = rng.range(45, 120)
                    break
                }
            }
            if stayLeft <= 0 && simTime > calmUntil && pinGlass == nil {
                // time to move on: from a stone back to the glass mostly, from the glass to a stone or glass
                if simTime < hideUntil { stayLeft = rng.range(8, 15); break }
                let dest: Surface? = surface.glass ? (rng.unit() < 0.35 ? pickRock(awayFrom: nil, low: false) : nil) : nil
                letGo(to: dest)
                stayLeft = rng.range(45, 120)
            }
            (fwd, up) = basis(for: surface, heading: heading)
        case .lift:
            // it lets go: a wriggle, the body comes off the surface and the nose swings toward the way
            liftT += h
            cling = max(0, cling - h * 4)
            waveAmp += (0.13 - waveAmp) * min(1, h * 8)
            wavePhase += 2 * .pi * 3.2 / ts * h
            finScull = 1
            let u = min(1, liftT / liftDur)
            let e = u * u * (3 - 2 * u)
            pos = (fromSurface?.point ?? pos) + (path.0 - (fromSurface?.point ?? pos)) * e
            let tan0 = simd_normalize(path.1 - path.0 + SIMD3(0, 1e-4, 0))
            fwd = simd_normalize(fwd + (tan0 - fwd) * min(1, h * 5))
            up = simd_normalize(up + (SIMD3(0, 1, 0) - up) * min(1, h * 3))
            if liftT >= liftDur { mode = .swim }
        case .swim:
            // paced along the curve: eases up to speed off the surface, slows as it comes in (to about half a body
            // length a second at the touch), the tail working with the speed
            let remaining = max(0, pathLen - pathS)
            let vEnd = (quick ? 1.8 : 0.5) * L / ts
            let acc = vMax / (quick ? 0.12 : 0.55)
            let dec = max(vMax / 1.4, (vMax * vMax - vEnd * vEnd) / (2 * max(0.01, 0.42 * pathLen)))
            let vT = min(vMax, (vEnd * vEnd + 2 * dec * remaining).squareRoot())
            pathV += max(-dec * h * 1.4, min(acc * h, vT - pathV))
            pathS = min(pathLen, pathS + max(0.05 * vEnd, pathV) * h)
            let t = pathParam(pathS)
            pathT = t
            var q = bez(path.0, path.1, path.2, path.3, t)
            // fish fix 2: an album that came down across the planned swim (it was planned before the album fell) is
            // a solid: the body is moved out of it and the rest of the curve moved with it, so the swim bends round
            var qv = SIMD3<Float>.zero
            let fq = simd_normalize(bez(path.0, path.1, path.2, path.3, min(1, t + 0.02)) - q + SIMD3(0, 1e-5, 0))
            let q0 = q
            if FishAlbumKeepOut.resolve(scene, pos: &q, vel: &qv, forward: fq, halfLength: 0.4 * lengthCM, reach: 0.18 * lengthCM) > 0 {
                let dq = q - q0
                path.0 += dq; path.1 += dq; path.2 += dq
            }
            vel = (q - pos) / h
            pos = q
            let tn = simd_normalize(bez(path.0, path.1, path.2, path.3, min(1, t + 0.02)) - bez(path.0, path.1, path.2, path.3, max(0, t - 0.005)) + SIMD3(0, 1e-5, 0))
            fwd = simd_normalize(fwd + (tn - fwd) * min(1, h * 6))
            // the last third: it rolls its belly toward the surface it is about to take
            var wantUp = SIMD3<Float>(0, 1, 0)
            if t > 0.55, let n = target?.normal {
                let k = min(1, (t - 0.55) / 0.35)
                let nPerp = n - fwd * simd_dot(n, fwd)
                if simd_length(nPerp) > 1e-3 { wantUp = simd_normalize(wantUp * (1 - k) + simd_normalize(nPerp) * k + SIMD3(0, 1e-4, 0)) }
            }
            up = simd_normalize(up + (wantUp - up) * min(1, h * 4))
            up = simd_normalize(up - fwd * simd_dot(up, fwd) + SIMD3(0, 1e-5, 0))
            let effort = min(1, pathV / max(0.01, vMax))
            waveAmp += ((0.05 + 0.08 * effort) - waveAmp) * min(1, h * 6)
            wavePhase += 2 * .pi * (1.6 + 1.8 * effort) / ts * h
            bend = -0.6 * simd_dot(simd_cross(fwd, tn), up)
            finScull = 0.6 + 0.4 * (1 - effort)       // the pectorals work harder as it slows to land
            if pathS >= pathLen - 1e-3 {
                mode = .settle; liftT = 0
                settleM0 = pos + fwd * discAhead
                settleV0 = tn * pathV          // (not the last step's displacement: that step only covers the remainder)
                settleUp0 = up
                if let to = target {
                    let n = to.normal
                    settleA = max(0.05, min(1.1, asin(max(-1, min(1, -simd_dot(fwd, n))))))
                    // (the landing starts from the body as it is: its own heading over the surface, and the mouth comes
                    // down where it points, so nothing jumps on the first step of the landing)
                    var h0 = fwd - n * simd_dot(fwd, n)
                    h0 = simd_length(h0) > 1e-3 ? simd_normalize(h0) : landHd
                    settleHd0 = h0
                    let mProj = settleM0 - n * simd_dot(settleM0 - to.point, n)
                    landMouth = mProj + n * 0.0
                }
            }
        case .settle:
            // the landing: the mouth reaches the surface and the disc grips (its last bit of way brakes to nothing), then
            // the body swings down onto the surface about the mouth, a little rock as it beds in, the tail still working
            liftT += h
            guard let to = target else { mode = .cling; break }
            let dur: Float = quick ? 0.45 : 1.3 * ts
            let u = min(1, liftT / dur)
            let n = to.normal
            // the heading swings from the way it came in to its resting heading over the first half
            let uh = min(1, liftT / dur / 0.5)
            let hd = simd_normalize(settleHd0 * (1 - uh * uh * (3 - 2 * uh)) + landHd * (uh * uh * (3 - 2 * uh)) + SIMD3(0, 0, 1e-5))
            // the mouth: from where it is, carrying its speed, onto its spot (a Hermite curve that ends at rest)
            let ua = min(1, u / 0.3)
            let h00 = 2 * ua * ua * ua - 3 * ua * ua + 1, h10 = ua * ua * ua - 2 * ua * ua + ua, h01 = -2 * ua * ua * ua + 3 * ua * ua
            let M = settleM0 * h00 + settleV0 * (0.3 * dur) * h10 + landMouth * h01
            // the body's angle to the surface: from its approach angle down to flat, easing out, one small rock
            let ub = max(0, min(1, (u - 0.1) / 0.9))
            let eb = 1 - (1 - ub) * (1 - ub) * (1 - ub)
            let ang = settleA * (1 - eb) + 0.06 * settleA * sin(ub * 2 * .pi) * (1 - ub)
            let prev = pos
            fwd = simd_normalize(hd * cos(ang) - n * sin(ang))
            let upIdeal = simd_normalize(n * cos(ang) + hd * sin(ang))
            let ur = min(1, u / 0.5)
            up = simd_normalize(settleUp0 * (1 - ur * ur * (3 - 2 * ur)) + upIdeal * (ur * ur * (3 - 2 * ur)) + SIMD3(0, 1e-5, 0))
            up = simd_normalize(up - fwd * simd_dot(up, fwd) + SIMD3(0, 1e-5, 0))
            pos = M - fwd * discAhead
            vel = (pos - prev) / h
            heading = hd
            func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
            cling = ss(0.12, 0.95, u)
            waveAmp += (0.07 - waveAmp) * min(1, h * 5)
            wavePhase += 2 * .pi * 2.0 / ts * h
            bend += (0.1 * sin(wavePhase * 0.5) * (1 - u) - bend) * min(1, h * 6)
            finScull = 1 - 0.5 * ss(0.3, 1, u)
            if u >= 1 {
                surface = to
                surface.point = pos
                glassTop = max(34, pos.y + 3)
                quick = false; liftDur = 0.35; settleDur = 0.6
                mode = .cling
                tailT = 1.6
                creepWait = rng.range(2.5, 5)
                (fwd, up) = basis(for: surface, heading: heading)
            }
        }
        if mode == .cling { vel = .zero }
    }

    private func rotate(_ v: SIMD3<Float>, about n: SIMD3<Float>, by a: Float) -> SIMD3<Float> {
        simd_normalize(simd_quatf(angle: a, axis: n).act(v))
    }

    private func apply() {
        let L = lengthCM
        let right = simd_normalize(simd_cross(fwd, up))
        let u = simd_normalize(simd_cross(right, fwd))
        // node origin = model origin; the belly plane (model y = belly) on the contact point
        let origin = pos - u * (marks.belly * L)
        body.simdTransform = simd_float4x4(columns: (SIMD4(fwd * L, 0), SIMD4(u * L, 0), SIMD4(right * L, 0), SIMD4(origin, 1)))
        let rasp: Float = rasping && mode == .cling ? 0.5 + 0.5 * sin(raspPhase) : 0.15
        PlecoShader.set(on: material, wavePhase: wavePhase, waveAmp: waveAmp, cling: cling, rasp: rasp,
                        breath: sin(breathPhase), scull: finScull * sin(mode == .cling && tailT <= 0 && creepLeft <= 0 ? idleFan : wavePhase * 0.5), bend: bend, time: Float(simTime))
        let speed = simd_length(vel)
        society?.plecos = [FishBody(position: pos + u * (0.15 * L), velocity: vel, forward: fwd, radius: 0.45 * L, threat: 0)]
        // its body as a solid for the other fish (a capsule along the spine, a little proud of the back)
        let mid = pos + u * (0.11 * L)
        society?.solids = [(mid - fwd * (0.36 * L), mid + fwd * (0.36 * L), 0.15 * L)]
        if speed > 0.3 * L { scene?.pushPlants(at: pos + u * (0.15 * L), radius: 0.45 * L, velocity: vel) }
    }

    /// Look development: where it is (true cm), its mode and whether it is on the glass.
    public var position: SIMD3<Float> { pos }
    public var debugMode: String { "\(mode)\(surface.glass ? " glass" : " stone")" }
}
