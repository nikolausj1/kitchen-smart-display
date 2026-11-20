import Foundation
import SceneKit
import simd

// Overnight (worker "heroes"): a freshwater stingray (Potamotrygon motoro), Cardinal Stream's hero. A 30 cm disc
// at the cast's 1.3x: brown with orange-yellow ocelli ringed in black, eyes raised on turrets with the spiracles
// behind them (their lids pump as it breathes), a pale underside with the mouth, nostrils and five pairs of gill
// slits, pelvic fins and a thick spotted tail with its serrated spine. Mesh, rig and textures from
// `scripts/aquarium/gen_heroes.py` (built in code). Disc: one geometry, its swimming wave, flick and drape on the
// GPU (`StingrayShader`); tail: a skinned geometry on 8 bones; two moving eyes; two spiracle lids.
//
// Mechanics. A ray swims with its disc: a wave runs round each half of the margin from the snout to the tail, and
// it turns by running one side faster than the other (on the spot, too). It glides low over the gravel following the
// bed: every step the ground is sampled under the disc, a plane gives its tilt and a quadratic its drape, and the
// height is solved so no point of the underside (wave included, from the same function the shader uses) is below
// the bed plus a clearance: nearly touching while it glides, resting on it when it settles. It never floats up and
// never sinks in. Settled, it flicks the margin a few times (sand puffs off its edges, sand lies over the margin) and
// breathes through its spiracles; it lifts off in a puff of silt. Now and then it goes to the front glass and climbs
// it a little, pitched up to about 60 degrees with its pale underside to the room, the margin rippling against the
// glass, then slides back down and backs off.
//
// Where. A 2 cm grid of the bed (built once from the hardscape SDF, the plant stems and the walls) holds every place
// the disc's centre may be; paths are planned on it and smoothed, so the disc never reaches rock, wood or a stem; the
// margin is also checked against the SDF every step and pushed clear. A resting album, the net or another animal's box
// in the way is avoided the same way (a hard push, then a new path). Fixed 30 Hz steps from t = 0, seeded.

public final class AquariumStingray: AquariumAnimals, AquariumCritterFollow, AquariumCritterSocial, AquariumSandClaims {
    /// Where it lies, for the album's landing planner: no album is set down on the ray.
    public var sandClaimDiscs: [(center: SIMD3<Float>, radius: Float)] { [(SIMD3(pos.x, 0, pos.y), R0 * k + 4)] }
    public let node = SCNNode()
    let world: CritterWorld
    let k: Float
    let seed: UInt64
    var rng: AquariumRandom
    public var log = ProcessInfo.processInfo.environment["AQ_STINGRAY_LOG"] != nil
    public private(set) var triangleCount = 0
    public var critterSociety: FishSociety? { get { world.society } set { world.society = newValue } }

    // the model (model units are life cm; the model node scales by k)
    let R0: Float
    let root = SCNNode()
    let model = SCNNode()
    let discMaterial: SCNMaterial
    var tailBones: [SCNNode] = []
    var tailBind: [simd_float3x3] = []
    var tailPivots: [SIMD3<Float>] = []
    var tailSeg: [Float] = []
    var eyes: [(eye: CritterEye, centre: SIMD3<Float>, side: Float)] = []
    var lids: [(hinge: SCNNode, side: Float, base: SIMD3<Float>)] = []
    let eyeX: Float, eyeZ: Float, eyeY: Float, spirX: Float, spirZ: Float, spirY: Float
    let silt: CrayfishSilt

    // the ground under the disc (model units)
    var samples: [SIMD2<Float>] = []
    var sampleBot: [Float] = []

    // navigation (world cm)
    struct Grid {
        var x0: Float = -71, z0: Float = -55, cell: Float = 2
        var nx = 71, nz = 27
        var allowed: [Bool] = [], dist: [Float] = [], comp: [Int] = []
        var main = -1
        func idx(_ x: Float, _ z: Float) -> Int? {
            let ix = Int(floor((x - x0) / cell)), iz = Int(floor((z - z0) / cell))
            guard ix >= 0, ix < nx, iz >= 0, iz < nz else { return nil }
            return iz * nx + ix
        }
        func centre(_ i: Int) -> SIMD2<Float> { SIMD2(x0 + (Float(i % nx) + 0.5) * cell, z0 + (Float(i / nx) + 0.5) * cell) }
        func ok(_ x: Float, _ z: Float) -> Bool { idx(x, z).map { allowed[$0] && comp[$0] == main } ?? false }
    }
    var grid = Grid()
    var blockedTemp = Set<Int>()

    // state
    enum Mode: String { case glide, settle, rest, lift, toGlass, face, press, climb, hold, descend, backOff, flee }
    var mode = Mode.glide
    var modeT: Float = 0
    var modeLen: Float = 0
    var pos = SIMD2<Float>.zero          // disc centre x, z
    var heading: Float = 0
    var speed: Float = 0
    var yawRate: Float = 0
    var y0: Float = 0
    var tilt = SIMD2<Float>.zero         // ground slope (b, c) along local x, z
    var drape = SIMD3<Float>.zero        // world cm units (d, e, f)
    var climbPitch: Float = 0
    var clr: Float = 0.5
    var path: [SIMD2<Float>] = []
    var phase = SIMD2<Float>.zero        // left, right
    var amp = SIMD2<Float>(0.3, 0.3)
    var flick: Float = 0, flickPh: Float = 0
    var dust: Float = 0
    var spiracle: Float = 0
    var tail: [SIMD3<Float>] = []
    var tailPhase: Float = 0
    var simTime: Double = 0
    var lastDisturb: Double = -1
    var lastClimb: Double = -200
    var pressed = false
    var eyeTimer: Float = 0
    var eyeWant: [SIMD3<Float>] = [SIMD3(0.3, 0.8, 0.5), SIMD3(0.3, 0.8, -0.5)]
    var flicksDone = 0
    var lastQ = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    var bank: Float = 0
    var blockedT: Float = 0
    var wantReplan = false
    var lastPlan: Double = -10

    init?(scene: AquariumScene, scale: Float, seed: UInt64, world: CritterWorld) {
        guard let a = HeroAsset.load("stingray"), let disc = a.part("disc"), let tailPart = a.part("tail"),
              let tj = a.rig["tailJoints"] as? [[Double]], tj.count >= 2 else { return nil }
        self.world = world
        self.seed = seed
        R0 = a.num("radius") ?? 15
        rng = scene.random.fork("stingray.\(seed)")
        // the size the tank has room for: the cast's scale if the bed holds a 30 cm disc, else smaller
        // (overnight motion pass: a juvenile, about 19 cm across, so it has room to roam the open bed and the front lane)
        var kk = min(scale / 1.3, 0.64)
        var g = Grid()
        // first keep off the low plant clumps too (a disc over them shows the leaves through it); if that leaves too
        // little room, glide over them; if still too little, a smaller ray
        search: for _ in 0..<5 {
            for plants in [true, false] {
                g = AquariumStingray.buildGrid(world: world, scene: scene, discR: R0 * kk * 1.04, plants: plants)
                let n = g.comp.indices.filter { g.comp[$0] == g.main }.count
                // room to roam, not just to lie: about 0.6 m2 of bed for its centre (a smaller ray if the layout has less)
                if n >= 150 { break search }
            }
            kk *= 0.86
        }
        k = kk
        grid = g
        let ey = a.rig["eyes"] as? [String: Any] ?? [:], sp = a.rig["spiracle"] as? [String: Any] ?? [:]
        eyeX = Float(ey["x"] as? Double ?? 4.2); eyeZ = Float(ey["z"] as? Double ?? 2); eyeY = Float(ey["y"] as? Double ?? 2.5)
        spirX = Float(sp["x"] as? Double ?? 3); spirZ = Float(sp["z"] as? Double ?? 2.2); spirY = Float(sp["y"] as? Double ?? 2.3)
        node.name = "stingray"

        // disc
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = a.image("albedo.jpg")
        m.normal.contents = a.image("normal.png")
        m.roughness.contents = a.image("rough.png")
        m.metalness.contents = NSNumber(value: 0)
        m.clearCoat.contents = NSNumber(value: 0.12)
        m.clearCoatRoughness.contents = NSNumber(value: 0.5)
        for p in [m.diffuse, m.normal, m.roughness] { p.wrapS = .clamp; p.wrapT = .clamp; p.mipFilter = .linear }
        scene.medium.apply(to: m, extra: [.geometry: StingrayShader.geometry, .surface: StingrayShader.surface])
        m.setValue(NSNumber(value: R0), forKey: "hr_R")
        discMaterial = m
        let dn = a.plain(disc, material: m, name: "stingray.disc")
        dn.castsShadow = true
        model.addChildNode(dn)
        triangleCount = disc.skin.count / 3

        // tail
        let tm = SCNMaterial()
        tm.lightingModel = .physicallyBased
        tm.diffuse.contents = a.image("tail_albedo.jpg")
        tm.normal.contents = a.image("tail_normal.png")
        tm.roughness.contents = NSNumber(value: 0.45)
        tm.clearCoat.contents = NSNumber(value: 0.3)
        tm.metalness.contents = NSNumber(value: 0)
        scene.medium.apply(to: tm)
        let built = a.skinned(tailPart, skin: tm, fin: nil, name: "stingray.tail")
        built.node.castsShadow = true
        model.addChildNode(built.skeleton)
        built.skeleton.addChildNode(built.node)
        tailBones = built.bones
        tailBind = a.bones.map { $0.frame }
        let tp = tj.map { SIMD3(Float($0[0]), Float($0[1]), Float($0[2])) }
        tailPivots = tp
        tailSeg = (0..<(tp.count - 1)).map { simd_distance(tp[$0], tp[$0 + 1]) }
        triangleCount += (tailPart.skin.count + tailPart.fin.count) / 3

        // eyes on their turrets, spiracle lids behind them
        let em = CritterEye.material(iris: SIMD3(0.62, 0.46, 0.20), ring: SIMD3(0.42, 0.32, 0.18), pupil: 0.30, glossy: 0.1)
        scene.medium.apply(to: em)
        let er = Float(ey["radius"] as? Double ?? 0.48)
        let lidMat = SCNMaterial()
        lidMat.lightingModel = .physicallyBased
        lidMat.diffuse.contents = AQColor.aq(0.30, 0.20, 0.13)
        lidMat.roughness.contents = NSNumber(value: 0.45)
        scene.medium.apply(to: lidMat)
        for side: Float in [1, -1] {
            let e = CritterEye(radius: er, material: em, segments: 18)
            model.addChildNode(e.node)
            eyes.append((e, SIMD3(eyeX, eyeY + er * 0.35, -side * eyeZ), side))   // side +1 = left (-z)
            let hinge = SCNNode()
            let lidG = SCNSphere(radius: 1)
            lidG.segmentCount = 16
            lidG.materials = [lidMat]
            let lid = SCNNode(geometry: lidG)
            lid.simdScale = SIMD3(0.62, 0.16, 0.36)
            lid.simdPosition = SIMD3(-0.55, 0, 0)
            hinge.addChildNode(lid)
            model.addChildNode(hinge)
            lids.append((hinge, side, SIMD3(spirX + 0.6, spirY + 0.02, -side * spirZ)))
            triangleCount += 18 * 18 + 16 * 16
        }
        silt = CrayfishSilt(random: rng.fork("silt"), medium: scene.medium)
        node.addChildNode(silt.node)

        // ground samples: the centre, a mid ring and the margin
        let r0 = R0
        var smp: [SIMD2<Float>] = [SIMD2(0, 0)]
        for i in 0..<6 { let t = Float(i) / 6 * 2 * .pi; smp.append(SIMD2(cos(t), -sin(t)) * 0.5 * AquariumStingray.outline(t, r0)) }
        for i in 0..<16 { let t = Float(i) / 16 * 2 * .pi; smp.append(SIMD2(cos(t), -sin(t)) * 0.97 * AquariumStingray.outline(t, r0)) }
        samples = smp
        sampleBot = smp.map { AquariumStingray.bottom($0.x, $0.y, r0) }

        model.simdScale = SIMD3(repeating: k)
        root.addChildNode(model)
        node.addChildNode(root)
        if log { print("stingray: scale \(k * 1.3) (cast \(scale)), \(grid.comp.filter { $0 == grid.main }.count) cells of room") }
        reset()
    }

    // MARK: - Shape (model units)

    static func outline(_ th: Float, _ R: Float) -> Float { R * (1 + 0.035 * cos(2 * th) - 0.018 * cos(th) - 0.012 * cos(3 * th)) }
    static func bottom(_ x: Float, _ z: Float, _ R: Float) -> Float {
        let r = min(1, sqrt(x * x + z * z) / R)
        let rb = sqrt(pow((x + 0.02 * R) / (0.55 * R), 2) + pow(z / (0.42 * R), 2))
        return -(0.12 + 0.95 * exp(-pow(rb, 2.2)) + 0.22 * pow(max(0, 1 - r * r), 1.5))
    }
    /// The shader's displacement (`StingrayShader.hr_disp`) at a model point: wave, flick and drape (model units).
    func discOffset(_ x: Float, _ z: Float) -> Float {
        let r = sqrt(x * x + z * z)
        let th = atan2(-z, x)
        let rn = r / AquariumStingray.outline(th, R0)
        var env = critterSmooth((rn - 0.3) / 0.7); env *= env
        let u = abs(th) / .pi
        let left = th >= 0
        let ph = left ? phase.x : phase.y, a = left ? amp.x : amp.y
        let ends = critterSmooth(u / 0.14) * (1 - 0.85 * critterSmooth((u - 0.84) / 0.16))
        let w = sin(u * waves * 2 * .pi - ph) * a * env * ends
        let f = flick * env * env * (0.78 + 0.22 * sin(u * 11 + flickPh))
        let dm = drape * k   // world cm coefficients to model units
        return w + f + dm.x * x * x + dm.y * z * z + dm.z * x * z
    }
    let waves: Float = 1.6
    /// Look development: `AQ_STINGRAY_CLIMB=t` climbs the glass at the first stop after t seconds.
    static let forceClimb = ProcessInfo.processInfo.environment["AQ_STINGRAY_CLIMB"].flatMap(Double.init)

    // MARK: - The bed grid

    static func buildGrid(world: CritterWorld, scene: AquariumScene, discR: Float, plants: Bool) -> Grid {
        var g = Grid()
        let n = g.nx * g.nz
        var blocked = [Bool](repeating: false, count: n)
        let stems = scene.stemObstacles
        let low = (scene.plantBed?.coverPoints ?? []).filter { $0.position.y < world.sand($0.position.x, $0.position.z) + 12 }
        for i in 0..<n {
            let c = g.centre(i)
            let s = world.sand(c.x, c.y)
            let b = world.sdf(SIMD3(c.x, s + 1.0, c.y)) < 1.0 || world.sdf(SIMD3(c.x, s + 3.5, c.y)) < 1.2 || world.sdf(SIMD3(c.x, s + 7, c.y)) < 0.8
            let st = stems.contains { simd_length(SIMD2($0.base.x - c.x, $0.base.z - c.y)) < $0.radius + 0.6 && $0.base.y < s + 6 }
            let pl = plants && low.contains { simd_length(SIMD2($0.position.x - c.x, $0.position.z - c.y)) < $0.radius * 0.6 }
            blocked[i] = b || st || pl
        }
        let bl = (0..<n).filter { blocked[$0] }.map { g.centre($0) }
        g.dist = (0..<n).map { i in
            let c = g.centre(i)
            var d: Float = 1e3
            for b in bl { d = min(d, simd_length(b - c)) }
            return d - g.cell * 0.5
        }
        g.allowed = (0..<n).map { i in
            let c = g.centre(i)
            return !blocked[i] && g.dist[i] >= discR + 0.8 && abs(c.x) <= 72 - discR - 1 && c.y <= -discR - 1 && c.y >= -55 + discR + 1
        }
        // connected regions (4-neighbour); the biggest is where it lives
        g.comp = [Int](repeating: -1, count: n)
        var best = (-1, 0)
        var label = 0
        for s in 0..<n where g.allowed[s] && g.comp[s] < 0 {
            var stack = [s]; g.comp[s] = label; var size = 0
            while let i = stack.popLast() {
                size += 1
                let ix = i % g.nx, iz = i / g.nx
                for (dx, dz) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let jx = ix + dx, jz = iz + dz
                    guard jx >= 0, jx < g.nx, jz >= 0, jz < g.nz else { continue }
                    let j = jz * g.nx + jx
                    if g.allowed[j] && g.comp[j] < 0 { g.comp[j] = label; stack.append(j) }
                }
            }
            if size > best.1 { best = (label, size) }
            label += 1
        }
        g.main = best.0
        return g
    }

    var cells: [Int] { grid.comp.indices.filter { grid.comp[$0] == grid.main } }

    func plan(to goal: SIMD2<Float>) -> [SIMD2<Float>] {
        guard let s = nearestCell(pos), let t = nearestCell(goal) else { return [goal] }
        let n = grid.nx * grid.nz
        var dist = [Float](repeating: .infinity, count: n), prev = [Int](repeating: -1, count: n)
        var open = [s]; dist[s] = 0
        var done = [Bool](repeating: false, count: n)
        while !open.isEmpty {
            var bi = 0
            for i in 1..<open.count where dist[open[i]] < dist[open[bi]] { bi = i }
            let u = open.remove(at: bi)
            if u == t { break }
            if done[u] { continue }
            done[u] = true
            let ux = u % grid.nx, uz = u / grid.nx
            for dz in -1...1 { for dx in -1...1 where dx != 0 || dz != 0 {
                let vx = ux + dx, vz = uz + dz
                guard vx >= 0, vx < grid.nx, vz >= 0, vz < grid.nz else { continue }
                let v = vz * grid.nx + vx
                guard grid.allowed[v], grid.comp[v] == grid.main, !blockedTemp.contains(v), !done[v] else { continue }
                // prefer the middle of open sand
                let near = max(0, min(1, (R0 * k + 7 - grid.dist[v]) / 7))
                let c = (dx != 0 && dz != 0 ? 1.414 : 1) * grid.cell * (1 + 0.6 * near)
                if dist[u] + c < dist[v] { dist[v] = dist[u] + c; prev[v] = u; open.append(v) }
            } }
        }
        guard dist[t].isFinite else { return [] }
        var cellsPath = [t]
        while let p = cellsPath.last, prev[p] >= 0 { cellsPath.append(prev[p]) }
        let pts = cellsPath.reversed().map { grid.centre($0) } + [goal]
        // string-pull over the allowed cells
        var out: [SIMD2<Float>] = []
        var from = pos, i = 0
        while i < pts.count {
            var j = pts.count - 1
            while j > i && !lineFree(from, pts[j]) { j -= 1 }
            out.append(pts[j]); from = pts[j]; i = j + 1
        }
        return out
    }

    func lineFree(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool {
        let l = simd_length(b - a)
        let n = max(1, Int(l / 1.0))
        for s in 0...n {
            let p = a + (b - a) * (Float(s) / Float(n))
            guard let i = grid.idx(p.x, p.y), grid.allowed[i], grid.comp[i] == grid.main, !blockedTemp.contains(i) else { return false }
        }
        return true
    }

    func nearestCell(_ p: SIMD2<Float>) -> Int? {
        if let i = grid.idx(p.x, p.y), grid.allowed[i], grid.comp[i] == grid.main { return i }
        return cells.min { simd_length_squared(grid.centre($0) - p) < simd_length_squared(grid.centre($1) - p) }
    }

    func pickGoal(awayFrom: SIMD2<Float>? = nil) -> SIMD2<Float> {
        let cs = cells
        guard !cs.isEmpty else { return pos }
        var best = pos, bestScore: Float = -1e9
        for _ in 0..<40 {
            let c = grid.centre(cs[Int(rng.unit() * Float(cs.count)) % cs.count])
            let d = simd_length(c - pos)
            var s = min(d, 60) / 60 + (c.y > -34 ? 0.45 : 0) + rng.range(0, 0.5)
            if d < 18 { s -= 2 }
            if let a = awayFrom { s += simd_dot(simd_normalize(c - pos + SIMD2(1e-4, 0)), simd_normalize(pos - a + SIMD2(1e-4, 0))) * 1.5 }
            if s > bestScore { bestScore = s; best = c }
        }
        return best
    }

    /// A spot at the front glass to climb (the disc's centre, facing the glass), if one is free above too.
    func glassSpot() -> SIMD2<Float>? {
        var byX: [Int: Int] = [:]
        for i in cells { let ix = i % grid.nx; if byX[ix].map({ i / grid.nx > $0 / grid.nx }) ?? true { byX[ix] = i } }
        var cands: [SIMD2<Float>] = []
        let Rk = R0 * k
        for (_, i) in byX {
            let c = grid.centre(i)
            if abs(c.x) > 72 - Rk - 4 { continue }
            // the straight lane from this cell to the glass, the disc's width, clear of rock and wood (it may glide over
            // low plants on the way), and room above where it will climb
            var free = true
            var z = c.y
            while z < -1.5 && free {
                for dx: Float in [-0.85, -0.4, 0, 0.4, 0.85] {
                    let x = c.x + dx * Rk
                    if world.sdf(SIMD3(x, world.sand(x, z + Rk) + 1.5, min(-1.2, z + Rk * 0.9))) < 1.5 { free = false }
                }
                z += 2
            }
            for dx: Float in [-0.7, 0, 0.7] { for hgt: Float in [6, 14, 22] { for zz: Float in [-3, -9] {
                let q = SIMD3(c.x + dx * Rk, world.sand(c.x, zz) + hgt * k, zz)
                if world.sdf(q) < 2.5 { free = false }
            } } }
            if free { cands.append(c) }
        }
        guard !cands.isEmpty else { return nil }
        return cands.min { abs($0.x - pos.x) + rng.range(0, 20) < abs($1.x - pos.x) + rng.range(0, 20) }
    }

    // MARK: - Simulation

    func reset() {
        rng = (world.scene?.random ?? AquariumRandom(seed: seed)).fork("stingray.\(seed)")
        simTime = 0
        let cs = cells
        // start toward the front of its room, resting
        if !cs.isEmpty {
            let front = cs.sorted { grid.centre($0).y > grid.centre($1).y }
            pos = grid.centre(front[min(front.count - 1, Int(rng.unit() * Float(min(front.count, 30))))])
        } else { pos = SIMD2(0, -30) }
        heading = rng.range(-.pi, .pi)
        speed = 0; yawRate = 0
        tilt = .zero; drape = .zero; climbPitch = 0; clr = 0.08
        phase = .zero; amp = SIMD2(0.08, 0.08); flick = 0; dust = 0.35; spiracle = 0
        mode = .rest; modeT = 0; modeLen = rng.range(6, 14)
        path = []
        lastDisturb = -1; lastClimb = AquariumStingray.forceClimb != nil ? -1 : Double(-rng.range(0, 60))
        blockedTemp = []
        silt.reset()
        y0 = world.sand(pos.x, pos.y) + 2
        solvePose(h: 1, snap: true)
        tail = []
        let back = SIMD3<Float>(-cos(heading), 0, sin(heading))
        let base = tailBase()
        for i in 0..<tailPivots.count {
            var p = base + back * (tailPivots[0].x - tailPivots[i].x) * k
            p.y = world.sand(p.x, p.z) + tailRadius(i)
            tail.append(i == 0 ? base : p)
        }
    }

    func tailRadius(_ i: Int) -> Float { (1.15 * pow(1 - Float(i) / Float(max(1, tailPivots.count - 1)), 1.05) + 0.12) * k }

    func setMode(_ m: Mode, _ len: Float = 0) { mode = m; modeT = 0; modeLen = len; if log { print(String(format: "stingray %.1f: ", simTime) + m.rawValue) } }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        world.beginFrame()
        var n = 0
        while simTime + 1.0 / 30 <= context.time + 1e-9 && n < 30 * 900 {
            simTime += 1.0 / 30
            step(context, h: 1.0 / 30)
            n += 1
        }
        pose()
        silt.rebuild()
        let c = SIMD3(pos.x, y0, pos.y)
        world.publish(center: c + lastQ.act(SIMD3(0, 0.3, 0)), half: SIMD3(R0 * k, 1.6 * k, R0 * k * 0.95), orientation: lastQ,
                      velocity: SIMD3(cos(heading), 0, -sin(heading)) * speed)
        // the plants under the disc lie flat (pushed always, so they do not stand back up through a resting ray)
        world.scene?.pushPlants(at: c + SIMD3(0, 2 * k, 0), radius: R0 * k * 1.05, velocity: SIMD3(cos(heading), 0, -sin(heading)) * speed + SIMD3(0, -4, 0))
        if let sc = world.scene { HeroCam.follow("stingray", scene: sc, point: c + SIMD3(0, 3 * k, 0), h: Float(max(context.dt, 1.0 / 60))) }
    }

    func step(_ ctx: AquariumContext, h: Float) {
        let now = simTime
        modeT += h
        let solids = world.movingSolids()
        let centre = SIMD3(pos.x, y0, pos.y)

        // ---- startles
        let th = world.threat(at: centre + SIMD3(0, 2, 0), reach: 30 * k, fishReach: 2 * k, disturbances: ctx.disturbances, now: now, fishMin: 5)
        var knock: SIMD3<Float>?
        for d in ctx.disturbances where d.time > lastDisturb && d.time <= now && d.glassTap != nil {
            lastDisturb = d.time; knock = d.position
        }
        let calmModes: [Mode] = [.glide, .settle, .rest, .lift]
        // an album (or another animal) come to lie on or against it: it moves off
        if (mode == .rest || mode == .settle) && solids.contains(where: { $0.distance(to: centre + SIMD3(0, 1, 0)) < R0 * k * 0.9 }) {
            puffMargin(strength: 0.5)
            if let o = solids.min(by: { $0.distance(to: centre) < $1.distance(to: centre) }) {
                path = plan(to: pickGoal(awayFrom: SIMD2(o.center.x, o.center.z)))
            }
            setMode(.flee, 4)
        }
        if calmModes.contains(mode) && (th.level > 0.6 || (knock != nil && rng.unit() < 0.6)) {
            let from = knock ?? th.from
            if mode == .rest || mode == .settle { puffMargin(strength: 0.6) }
            let g = pickGoal(awayFrom: SIMD2(from.x, from.z))
            path = plan(to: g)
            setMode(.flee, 4)
        } else if knock != nil && (mode == .rest || mode == .settle) {
            // the other answer to a knock: flatten and keep still a little longer
            modeLen = max(modeLen, modeT + rng.range(8, 14)); clr = 0.03
        }

        // ---- the mode
        var wantSpeed: Float = 0
        var wantYawRate: Float = 0
        var clrWant: Float = 0.55
        var pitchWant: Float = 0
        var reverse = false
        func follow(_ cruise: Float) -> Bool {
            // overnight motion pass: it travels, it does not pivot. Pure pursuit on the farthest waypoint it can see in a
            // straight line, so the grid path's corners melt into long arcs; it keeps gliding through a turn (speed never
            // drops below about half its cruise while it turns) and the turn rate is limited by the speed (a turning circle
            // of about two disc widths), so every heading change is an arc with way on it.
            while let p = path.first, simd_length(p - pos) < 6 * k, path.count > 1 { path.removeFirst() }
            while path.count > 1, lineFree(pos, path[1]) { path.removeFirst() }
            guard let p = path.first else { return true }
            let d = p - pos
            let dist = simd_length(d)
            let want = atan2(-d.y, d.x)
            let err = critterAngle(want, heading)
            let last = path.count == 1
            wantSpeed = cruise * (0.6 + 0.4 * max(0, cos(err))) * (last ? min(1, dist / (10 * k) + 0.35) : 1)
            let rMin = 1.6 * R0 * k
            let cap = max(0.3, speed / rMin) * (blockedT > 0.6 ? 2 : 1)
            wantYawRate = max(-cap, min(cap, err * 1.4))
            return last && dist < 4 * k
        }
        switch mode {
        case .glide:
            if path.isEmpty && now - lastPlan > 0.5 { path = plan(to: pickGoal()); lastPlan = now }
            if follow(13 * k) {
                path = []
                let r = rng.unit()
                if (now - lastClimb > 70 && r < 0.35) || AquariumStingray.forceClimb.map({ now > $0 && lastClimb < 0 }) ?? false, let g = glassSpot() {
                    path = plan(to: g); setMode(.toGlass)
                } else if r < 0.5 { setMode(.settle, 1.6) }
                else { path = plan(to: pickGoal()); lastPlan = now }       // and on, a long glide to somewhere else
            }
        case .settle:
            clrWant = 0.05
            if modeT > modeLen { setMode(.rest, rng.range(14, 36)); flicksDone = 0 }
        case .rest:
            clrWant = 0.05
            // flicks in the first seconds: sand over the margin
            let times: [Float] = [0.3, 0.95, 1.7]
            if flicksDone < times.count && modeT > times[flicksDone] {
                flicksDone += 1
                flickPh = rng.range(0, 6.28)
                puffMargin(strength: 0.55)
            }
            if flicksDone > 0 { dust = min(0.4, dust + h * 0.3) }
            if modeT > modeLen { setMode(.lift, 0.9); puffMargin(strength: 0.4) }
        case .lift:
            clrWant = 0.55
            dust = max(0, dust - h * 0.8)
            if modeT > modeLen { path = plan(to: pickGoal()); setMode(.glide) }
        case .flee:
            dust = max(0, dust - h * 1.2)
            if follow(19 * k) || modeT > modeLen { path = []; setMode(.glide) }
        case .toGlass:
            if follow(7.5 * k) { path = []; setMode(.face) }
        case .face:
            let err = critterAngle(-.pi / 2, heading)
            wantYawRate = max(-0.8, min(0.8, err * 2))
            if abs(err) < 0.05 { setMode(.press); pressed = false }
            if modeT > 8 { setMode(.glide) }
        case .press:
            // forward slowly until the front of the disc meets the glass
            wantSpeed = 3.5 * k
            wantYawRate = max(-0.4, min(0.4, critterAngle(-.pi / 2, heading) * 2))
            if pressed { setMode(.climb, 4.5); lastClimb = now }
            if modeT > 10 { setMode(.glide) }
        case .climb:
            wantSpeed = 2.5 * k
            pitchWant = 1.05 * critterSmooth(modeT / modeLen)
            if modeT > modeLen { setMode(.hold, rng.range(5, 9)) }
        case .hold:
            wantSpeed = 1.5 * k
            pitchWant = 1.05 + 0.04 * sin(modeT * 0.9)
            if modeT > modeLen { setMode(.descend, 3.2) }
        case .descend:
            wantSpeed = 0.5 * k
            pitchWant = 1.05 * (1 - critterSmooth(modeT / modeLen))
            if modeT > modeLen { setMode(.backOff, 2.0) }
        case .backOff:
            reverse = true
            wantSpeed = 3.5 * k * critterSmooth(modeT / 0.6) * (1 - critterSmooth((modeT - 1.4) / 0.6))
            if modeT > modeLen { path = plan(to: pickGoal()); setMode(.glide) }
        }
        if [.glide, .flee, .toGlass, .face].contains(mode) { dust = max(0, dust - h * 0.5) }

        // ---- integrate
        yawRate += (wantYawRate - yawRate) * min(1, h * 3)
        speed += (wantSpeed - speed) * min(1, h * (mode == .flee ? 3 : 1.4))
        heading += yawRate * h
        climbPitch += (pitchWant - climbPitch) * min(1, h * 3)
        clr += (clrWant - clr) * min(1, h * (clrWant < clr ? 1.2 : 3))
        let fwd = SIMD2<Float>(cos(heading), -sin(heading))
        var np = pos + fwd * (reverse ? -speed : speed) * h
        // stay on the planned room (with a margin it may cross while it re-plans) and off everything solid
        np = keepClear(np, solids: solids)
        // held against something (the planned room's edge, a stone, an album): it rippled on the spot before; now it
        // turns harder and plans again
        let moved = simd_length(np - pos)
        if speed > 1.5 * k && moved < 0.35 * speed * h { blockedT += h } else { blockedT = max(0, blockedT - h) }
        if blockedT > 1.2 { if mode == .glide { path = [] } else { wantReplan = true }; blockedT = 0.7 }
        pos = np
        if wantReplan && now - lastPlan > 0.5 {
            wantReplan = false; lastPlan = now
            path = path.last.map { plan(to: $0) } ?? []
            if path.isEmpty && [.glide, .flee, .toGlass].contains(mode) { path = plan(to: pickGoal()) }
        }

        // ---- the disc's wave, flick, breath and the tail's sway
        let swim = min(1, speed / (8 * k))
        let resting = mode == .rest || mode == .settle
        let onGlass = [.climb, .hold, .descend, .press].contains(mode)
        // (overnight motion pass: the margin wave is the swim: its rate and size follow the speed, so it never slides
        // without rippling nor ripples on the spot; a turn adds only what the outer side's extra stroke needs)
        let f: Float = resting ? 0.35 : (onGlass ? 0.8 : 0.45 + 1.4 * swim + 0.5 * abs(yawRate))
        let a0: Float = resting ? 0.07 : (onGlass ? 0.32 : 0.09 + 0.62 * swim + 0.12 * min(1, abs(yawRate)))
        let turn = max(-1, min(1, yawRate / 0.9))
        let w = 2 * Float.pi * f * (reverse ? -1 : 1)
        phase.x += w * (1 - turn) * h
        phase.y += w * (1 + turn) * h
        amp += (SIMD2(a0 * (1 - 0.45 * turn), a0 * (1 + 0.45 * turn)) - amp) * min(1, h * 2)
        // a flick pulse after each flick event
        if mode == .rest && flicksDone > 0 {
            let times: [Float] = [0.3, 0.95, 1.7]
            let t0 = times[flicksDone - 1]
            let u = (modeT - t0) / 0.38
            flick = u >= 0 && u <= 1 ? 1.1 * sin(u * .pi) : max(0, flick - h * 4)
        } else { flick = max(0, flick - h * 4) }
        spiracle += 2 * .pi * (resting ? 0.75 : 1.25) * h
        tailPhase += 2 * .pi * (0.25 + 0.6 * swim) * h
        silt.step(dt: h, flow: { ctx.flow.flow(at: $0, time: self.simTime) }, sand: { self.world.sand($0, $1) })

        solvePose(h: h, snap: false)
        stepTail(h: h, solids: solids, gliding: !resting)
        if AQMotionLog.on && Int((simTime * 30).rounded()) % 10 == 0 {
            let sc = world.scene
            let bed = sc?.sandHeight(x: pos.x, z: pos.y) ?? 0
            AQMotionLog.write(simTime, "stingray", String(format: "%@ speed %.1f yawRate %.2f amp %.2f freq %.2f clear %.2f bank %.2f k %.2f",
                                                          mode.rawValue, speed, yawRate, (amp.x + amp.y) / 2, f, y0 - bed, bank, k), SIMD3(pos.x, y0, pos.y))
        }

        eyeTimer -= h
        if eyeTimer <= 0 {
            eyeTimer = rng.range(0.7, 2.4)
            for i in 0..<2 {
                let s: Float = i == 0 ? 1 : -1
                eyeWant[i] = SIMD3(rng.range(-0.1, 0.8), rng.range(0.5, 1.0), -s * rng.range(0.3, 0.9))
            }
        }
    }

    /// Keep the disc's centre on its room and every point of its margin out of the hardscape, the glass, the albums,
    /// the net and the other animals' boxes (horizontal pushes).
    func keepClear(_ p0: SIMD2<Float>, solids: [AquariumMovingObstacle]) -> SIMD2<Float> {
        var p = p0
        let Rk = R0 * k
        let onGlass = climbPitch > 0.02 || mode == .press
        // the room: if the next centre is off it (and it is not at the glass), stay put and re-plan
        // (a step that takes it toward open bed is always allowed, so a ray pushed off its room by an album walks back)
        let here = grid.idx(pos.x, pos.y).map { grid.dist[$0] } ?? 0
        if !onGlass && mode != .backOff, let i = grid.idx(p.x, p.y), !(grid.allowed[i] && grid.comp[i] == grid.main) && grid.dist[i] < Rk * 0.92 && grid.dist[i] < here - 0.01 {
            p = pos
            if !path.isEmpty, mode == .glide || mode == .flee || mode == .toGlass { wantReplan = true }
        }
        let q = lastQ
        for _ in 0..<2 {
            for s in samples.dropFirst(7) {
                let o = q.act(SIMD3(s.x, 0.3, s.y) * k)
                let w = SIMD3(p.x + o.x, y0 + o.y, p.y + o.z)
                let d = world.sdf(w)
                if d < 0.6 {
                    var nrm = world.normal(w); nrm.y = 0
                    if simd_length(nrm) > 1e-3 { nrm = simd_normalize(nrm); p += SIMD2(nrm.x, nrm.z) * (0.6 - d) }
                }
                for ob in solids {
                    let dd = ob.distance(to: w)
                    if dd < 0.5 {
                        let e: Float = 0.1
                        var g = SIMD2<Float>(ob.distance(to: w + SIMD3(e, 0, 0)) - ob.distance(to: w - SIMD3(e, 0, 0)),
                                             ob.distance(to: w + SIMD3(0, 0, e)) - ob.distance(to: w - SIMD3(0, 0, e)))
                        if simd_length(g) < 1e-5 { g = simd_normalize(SIMD2(p.x - ob.center.x, p.y - ob.center.z) + SIMD2(1e-4, 0)) }
                        p += simd_normalize(g) * (0.5 - dd)
                        speed *= 0.5
                        if mode == .glide && !wantReplan {
                            // a box in the way: keep its cells out until the next plan
                            for i in cells { let c = grid.centre(i); if ob.distance(to: SIMD3(c.x, world.sand(c.x, c.y) + 1, c.y)) < Rk * 0.95 { blockedTemp.insert(i) } }
                            wantReplan = true
                        }
                    }
                }
                // the glass and the side panes
                let lo = SIMD2<Float>(-72 + 0.9, -55 + 0.9), hi = SIMD2<Float>(72 - 0.9, -0.9)
                if w.x < lo.x { p.x += lo.x - w.x }
                if w.x > hi.x { p.x -= w.x - hi.x }
                if w.z < lo.y { p.y += lo.y - w.z }
                if w.z > hi.y { p.y -= w.z - hi.y; if mode == .press || onGlass { pressed = true } }
            }
        }
        // underside points (the most forward part when it pitches up) against the front glass
        if onGlass {
            for s in samples {
                let o = q.act(SIMD3(s.x, AquariumStingray.bottom(s.x, s.y, R0) - 0.2, s.y) * k)
                let wz = p.y + o.z
                if wz > -0.9 { p.y -= wz + 0.9; pressed = true }
            }
        }
        if simTime > 1, Int(simTime * 30) % 300 == 0 { blockedTemp.removeAll() }
        return p
    }

    /// The disc's orientation and height: tilt and drape fitted to the ground under it (flat on the glass), the
    /// height solved so no underside point is below the bed plus the clearance.
    func solvePose(h: Float, snap: Bool) {
        let qy = simd_quatf(angle: heading, axis: SIMD3(0, 1, 0))
        let Rk = R0 * k
        // ground under the samples (flat projection)
        var g = [Float](repeating: 0, count: samples.count)
        for (i, s) in samples.enumerated() {
            let o = qy.act(SIMD3(s.x, 0, s.y) * k)
            g[i] = world.sand(pos.x + o.x, pos.y + o.z)   // the bed only: the hardscape is kept away by the grid
        }
        // least squares: g = a + b x + c z + d x^2 + e z^2 + f x z (local, world cm)
        var A = [[Float]](repeating: [Float](repeating: 0, count: 7), count: 6)
        for (i, s) in samples.enumerated() {
            let x = s.x * k, z = s.y * k
            let row: [Float] = [1, x, z, x * x, z * z, x * z]
            for r in 0..<6 { for c in 0..<6 { A[r][c] += row[r] * row[c] }; A[r][6] += row[r] * g[i] }
        }
        for r in 0..<6 { A[r][r] += 1e-3 }
        for c in 0..<6 {
            var piv = c
            for r in c..<6 where abs(A[r][c]) > abs(A[piv][c]) { piv = r }
            A.swapAt(c, piv)
            let d = A[c][c]
            guard abs(d) > 1e-9 else { continue }
            for r in 0..<6 where r != c {
                let f = A[r][c] / d
                if f != 0 { for cc in c...6 { A[r][cc] -= f * A[c][cc] } }
            }
        }
        let sol = (0..<6).map { abs(A[$0][$0]) > 1e-9 ? A[$0][6] / A[$0][$0] : 0 }
        let onGlass = climbPitch > 0.02
        let lim = 1.0 / (Rk * Rk)
        var tiltWant = SIMD2<Float>(max(-0.35, min(0.35, sol[1])), max(-0.35, min(0.35, sol[2])))
        var drapeWant = SIMD3<Float>(max(-lim, min(lim, sol[3])), max(-lim, min(lim, sol[4])), max(-lim, min(lim, sol[5])))
        if onGlass { tiltWant *= max(0, 1 - climbPitch * 3); drapeWant *= max(0, 1 - climbPitch * 3) }
        let r = snap ? 1 : min(1, h * 2.5)
        tilt += (tiltWant - tilt) * r
        drape += (drapeWant - drape) * r
        let n = simd_normalize(SIMD3(-tilt.x, 1, -tilt.y))
        let Q = qy * simd_quatf(from: SIMD3(0, 1, 0), to: n) * simd_quatf(angle: climbPitch, axis: SIMD3(0, 0, 1))
        // height: every underside sample above the bed plus the clearance
        var need: Float = -1e3
        for (i, s) in samples.enumerated() {
            let off = discOffset(s.x, s.y)
            let o = Q.act(SIMD3(s.x, sampleBot[i] + off - 0.12, s.y) * k)
            let gy = onGlass ? world.sand(pos.x + o.x, pos.y + o.z) : g[i]
            need = max(need, gy + clr - o.y)
        }
        // the tail's root sits on the disc's rear: never let it dig in either
        if snap { y0 = need } else {
            y0 += (need - y0) * min(1, h * 5)
            y0 = max(y0, need - 0.02)
        }
        // banks gently into a turn (the inner wing down), more with speed
        let bankT = max(-0.16, min(0.16, -yawRate * speed / max(1, 8 * k) * 0.35))
        bank += (bankT - bank) * min(1, h * 2.5)
        let fwdW = SIMD3<Float>(cos(heading), 0, -sin(heading))
        lastQ = simd_quatf(angle: bank, axis: fwdW) * Q
    }

    func tailBase() -> SIMD3<Float> {
        let b = tailPivots[0]
        let o = lastQ.act(SIMD3(b.x, b.y + discOffset(b.x, b.z), b.z) * k)
        return SIMD3(pos.x, y0, pos.y) + o
    }

    func stepTail(h: Float, solids: [AquariumMovingObstacle], gliding: Bool) {
        guard tail.count == tailPivots.count else { return }
        tail[0] = tailBase()
        for i in 1..<tail.count {
            let L = tailSeg[i - 1] * k
            var d = tail[i] - tail[i - 1]
            if simd_length(d) < 1e-4 { d = SIMD3(-cos(heading), 0, sin(heading)) }
            var p = tail[i - 1] + simd_normalize(d) * L
            // it rests on the bed; held a little off it while swimming
            let r = tailRadius(i)
            let floorY = world.sand(p.x, p.z) + r
            let want = floorY + (gliding ? 0.35 * k * Float(i) / Float(tail.count) : 0)
            p.y += (want - p.y) * min(1, h * 4)
            p = world.resolve(p, radius: r, solids: i < 3 ? solids : [])
            p.y = max(p.y, floorY - 0.01)
            tail[i] = p
        }
    }

    // MARK: - Pose

    func pose() {
        let c = SIMD3(pos.x, y0, pos.y)
        root.simdPosition = c
        root.simdOrientation = lastQ
        discMaterial.setValue(NSValue(scnVector4: SCNVector4(phase.x, phase.y, amp.x, amp.y)), forKey: "hr_wave")
        discMaterial.setValue(NSValue(scnVector3: SCNVector3(flick, flickPh, waves)), forKey: "hr_flick")
        let dm = drape * k
        discMaterial.setValue(NSValue(scnVector3: SCNVector3(dm.x, dm.y, dm.z)), forKey: "hr_drape")
        discMaterial.setValue(NSNumber(value: dust), forKey: "hr_dust")
        let inv = lastQ.inverse
        func toModel(_ p: SIMD3<Float>) -> SIMD3<Float> { inv.act(p - c) / k }
        // tail: the simulated joints, a gentle sway across them, as bones
        if tail.count == tailPivots.count {
            var J = tail
            let sw = min(1, speed / (8 * k)) * 0.6 * k + 0.08 * k
            for i in 1..<J.count {
                let t = simd_normalize(J[i - 1] - J[i] + SIMD3(1e-6, 0, 0))
                var side = SIMD3<Float>(-t.z, 0, t.x)
                if simd_length(side) < 1e-4 { side = SIMD3(0, 0, 1) }
                let u = Float(i) / Float(J.count - 1)
                J[i] += simd_normalize(side) * sin(tailPhase - u * 2.4) * sw * u
            }
            for i in 0..<min(tailBones.count, J.count - 1) {
                let a = toModel(J[i]), b = toModel(J[i + 1])
                tailBones[i].simdTransform = creatureBoneTransform(pivot: a, bind: tailBind[i], now: creatureFrame(b - a, SIMD3(0, 1, 0)))
            }
        }
        // eyes ride the turrets (and the drape), looking up and around
        for e in eyes {
            var p = e.centre
            p.y += discOffset(p.x, p.z)
            e.eye.node.simdPosition = p
            var w = eyeWant[e.side > 0 ? 0 : 1]
            w.z = -abs(w.z) * e.side
            e.eye.look(w, h: 1.0 / 30, speed: 8)
        }
        // spiracle lids: open and close with each breath (the rear edge lifts)
        let open = 0.5 + 0.5 * sin(spiracle)
        for l in lids {
            var p = l.base
            p.y += discOffset(p.x, p.z)
            l.hinge.simdPosition = p
            l.hinge.simdOrientation = simd_quatf(angle: -0.55 * open, axis: SIMD3(0, 0, 1))
        }
    }

    func puffMargin(strength: Float) {
        let q = lastQ
        for i in 0..<10 {
            let t = Float(i) / 10 * 2 * .pi + rng.range(0, 0.4)
            if abs(critterAngle(t, .pi)) < 0.5 { continue }   // not over the tail
            let r = AquariumStingray.outline(t, R0) * 1.02
            let o = q.act(SIMD3(cos(t) * r, 0, -sin(t) * r) * k)
            let p = SIMD3(pos.x + o.x, 0, pos.y + o.z)
            let out = simd_normalize(SIMD3(o.x, 0, o.z) + SIMD3(1e-4, 0, 0))
            silt.puff(at: SIMD3(p.x, world.sand(p.x, p.z) + 0.3, p.z), push: out * 10 + SIMD3(0, 9, 0), strength: strength, time: simTime, count: 9)
        }
    }

    public func followPoint(_ index: Int) -> SIMD3<Float> { SIMD3(pos.x, y0 + 2 * k, pos.y) }
}
