import Foundation
import SceneKit
import simd

/// The planted part of the aquascape: tall stems at the back and sides, swords and crypts mid-ground,
/// anubias on the wood, a hairgrass carpet, moss on the wood and floating plants at one end.
///
/// Every species is ONE merged mesh (one draw call) built from seeded instances, with per-vertex sway
/// attributes; all of them bend in the vertex shader from the one shared flow field
/// (`AQShaders.plantGeometry`, `AquariumFilterFlow`), nothing animates on the CPU except the drift of the
/// floating rosettes. Broad leaves use generated leaf scans (sword, crypt, anubias) mapped through the
/// leaf's own outline measured from the scan's alpha, so the geometry is the leaf shape; ribbons, stem
/// leaves, hairgrass and floaters are shaped and coloured procedurally. Thin leaves glow when backlit.
public final class AquariumPlantBed: AquariumPlants, AquariumPlantInteraction {
    public let node = SCNNode()
    public private(set) var coverPoints: [(position: SIMD3<Float>, radius: Float)] = []
    public private(set) var triangleCount = 0
    /// How much of a resting cover plants keep clear (cm added to the sleeve's half width; negative keeps only the
    /// middle). The owner (round 4, 23:30): plants in front of a cover's corner or edge, grass round its foot, a
    /// leaf leaning on it ground it in the tank; only never bury the whole cover.
    static let coverKeep: Float = -9
    public private(set) var drawCalls = 0
    /// Fraction of the dense instances (stems, carpet, ribbons) to build; set before `build`.
    public var density: Float = 1
    /// Pusher slots in the plant shader (0 switches the interaction off); set before `build`.
    public var pusherSlots = 8
    /// Fraction of the living decor (anemones, tube worms, urchins, starfish) to build; set before `build`.
    public var reefDensity: Float = 1
    /// Stems and clumps the fish weave around (AquariumPlantInteraction), built with the plants.
    public private(set) var stemObstacles: [AquariumStemObstacle] = []
    /// The living decor on the rocks (anemones, feather dusters, urchins, a starfish).
    public private(set) var reef: AquariumReef?
    private var pushers = AquariumPlantPushers(slots: 0)
    private var lastPushers: [AquariumPlantPusher] = []

    public func setPushers(_ p: [AquariumPlantPusher]) {
        lastPushers = p
        pushers.set(p)
    }

    let comp: AquariumComposition
    let tank: AquariumTankSpec
    let flow: AquariumFilterFlow
    private let sandHeight: (Float, Float) -> Float
    private weak var scape: AquariumScape?
    private var swayMaterials: [SCNMaterial] = []
    private var floaters: [(node: SCNNode, mat: SCNMaterial, p: SIMD2<Float>, v: SIMD2<Float>, yaw: Float, spin: Float, r: Float)] = []
    private var floaterTime: Double = -1
    private var r: AquariumRandom
    private var carpetClear: [SIMD4<Float>] = []
    /// Leaf points that pearl (stem tops, upper ribbons), and the pearls (`AquariumPlantPearls`).
    private var pearlSites: [SIMD3<Float>] = []
    private var pearls: AquariumPlantPearls?
    /// Pearls at full density (scaled by `density`; 0 switches pearling off). Set before `build`.
    public var pearlCount = 50

    init(composition: AquariumComposition, tank: AquariumTankSpec, flow: AquariumFilterFlow, scape: AquariumScape,
         random: AquariumRandom, sandHeight: @escaping (Float, Float) -> Float) {
        comp = composition
        self.tank = tank
        self.flow = flow
        self.scape = scape
        self.sandHeight = sandHeight
        r = random.fork("plants." + composition.choice.rawValue)
        node.name = "plants"
    }

    // MARK: - Build

    func build(medium: AquariumMedium) {
        let t0 = Date()
        pushers = AquariumPlantPushers(slots: pusherSlots)
        let clear = scape?.clearZones() ?? []
        carpetClear = scape?.clearZones(includeLeans: false) ?? []
        var meshes: [String: AQMesh] = [:]
        // take the mesh out of the dictionary while it grows (a copy left behind made every append copy it all)
        func mesh(_ k: String) -> AQMesh { var m = meshes.removeValue(forKey: k) ?? AQMesh(); m.withSway = true; return m }
        for zone in comp.plants {
            var mul: [Float] = []
            let pts = zone.kind == .vallisneria && zone.count >= 6 ? vallisGroups(zone, clear: clear, mul: &mul) : scatter(zone, clear: clear)
            for (i, p) in pts.enumerated() {
                let s = r.range(zone.scale.lowerBound, zone.scale.upperBound) * (i < mul.count ? mul[i] : 1)
                switch zone.kind {
                case .vallisneria:
                    var m = mesh("vallis"); vallisClump(&m, at: p, scale: s); meshes["vallis"] = m
                    coverPoints.append((SIMD3(p.x, 25, p.y), 7))
                    let b = SIMD3(p.x, sandHeight(p.x, p.y), p.y)
                    stemObstacles.append(AquariumStemObstacle(base: b, height: tank.waterline - b.y, radius: 2.2, softness: 0.85))
                    pushers.markPlant(x: p.x, z: p.y, r: 6, y: tank.waterline)
                case .rotala, .ludwigia:
                    // dome: taller in the middle of the zone
                    let cx = (zone.rect.x + zone.rect.y) / 2, hw = (zone.rect.y - zone.rect.x) / 2
                    let dome = 1 - 0.35 * pow(abs(p.x - cx) / max(hw, 1), 2)
                    var m = mesh("stems"); stem(&m, at: p, scale: s * dome, ludwigia: zone.kind == .ludwigia); meshes["stems"] = m
                    if i % 6 == 0 { coverPoints.append((SIMD3(p.x, 20, p.y), 6)) }
                    let b = SIMD3(p.x, sandHeight(p.x, p.y), p.y)
                    let H = min(tank.waterline - b.y - 2, 44 * s * dome)
                    stemObstacles.append(AquariumStemObstacle(base: b, height: H, radius: 1.6, softness: 0.35))
                    pushers.markPlant(x: p.x, z: p.y, r: 4, y: b.y + H)
                case .sword:
                    var m = mesh("sword"); rosette(&m, at: p, scale: s, kind: .sword); meshes["sword"] = m
                    coverPoints.append((SIMD3(p.x, sandHeight(p.x, p.y) + 10, p.y), 14))
                    let b = SIMD3(p.x, sandHeight(p.x, p.y), p.y)
                    stemObstacles.append(AquariumStemObstacle(base: b, height: 26 * s, radius: 5, softness: 0.6))
                    pushers.markPlant(x: p.x, z: p.y, r: 16, y: b.y + 30 * s)
                case .crypt:
                    var m = mesh("crypt"); rosette(&m, at: p, scale: s, kind: .crypt); meshes["crypt"] = m
                    coverPoints.append((SIMD3(p.x, sandHeight(p.x, p.y) + 4, p.y), 6))
                    let b = SIMD3(p.x, sandHeight(p.x, p.y), p.y)
                    stemObstacles.append(AquariumStemObstacle(base: b, height: 12 * s, radius: 3.5, softness: 0.7))
                    pushers.markPlant(x: p.x, z: p.y, r: 9, y: b.y + 14 * s)
                case .hairgrass:
                    var m = mesh("grass"); hairgrass(&m, at: p, zone: zone); meshes["grass"] = m
                    pushers.markPlant(x: p.x, z: p.y, r: 1.5, y: sandHeight(p.x, p.y) + 6)
                default: break
                }
            }
        }
        if let sc = scape, !comp.marine, comp.rockPlants {   // round 4d: no freshwater plants (crypts, ferns, anubias, moss) on a reef
            // round 4: planted around the stones, as a person does it: crypts and a small sword tucked against
            // the back and sides of each stone's foot, never in front of a cover or in the open sand
            for c in sc.contacts where c.r > 3.5 {
                if simd_distance(SIMD2(c.x, c.z), SIMD2(sc.cave.mouth.x, sc.cave.mouth.z)) < max(6, sc.cave.width) { continue }
                let k = Int(r.range(1, 3.99) * min(1, density + 0.2))
                for _ in 0..<k {
                    let a = r.range(Float.pi * 0.7, Float.pi * 2.3)       // the back half and the sides (z < 0 is back)
                    let d = c.r * r.range(0.85, 1.05) + r.range(0.5, 3.5)
                    let q = SIMD2<Float>(c.x + cos(a) * d, c.z + sin(a) * d)
                    if q.x < -tank.width / 2 + 3 || q.x > tank.width / 2 - 3 || q.y > -3 || q.y < -tank.depth + 2 { continue }
                    if clear.contains(where: { q.x > $0.x && q.x < $0.y && q.y > $0.z && q.y < $0.w }) { continue }
                    let y = sandHeight(q.x, q.y)
                    let isSword = r.unit() < 0.3
                    if sc.inSleeveVolume(SIMD3(q.x, y + 2, q.y), margin: AquariumPlantBed.coverKeep) { continue }
                    if sc.distance(to: SIMD3(q.x, y + 0.5, q.y)) < 0.8 { continue }
                    let sc0 = isSword ? r.range(0.55, 0.75) : r.range(0.7, 1.0)
                    var m = mesh(isSword ? "sword" : "crypt"); rosette(&m, at: q, scale: sc0, kind: isSword ? .sword : .crypt)
                    meshes[isSword ? "sword" : "crypt"] = m
                    let b = SIMD3(q.x, y, q.y)
                    coverPoints.append((SIMD3(q.x, y + 4, q.y), isSword ? 9 : 6))
                    stemObstacles.append(AquariumStemObstacle(base: b, height: (isSword ? 22 : 12) * sc0, radius: isSword ? 4 : 3.5, softness: 0.7))
                    pushers.markPlant(x: q.x, z: q.y, r: isSword ? 12 : 9, y: b.y + (isSword ? 24 : 14) * sc0)
                }
            }
            // Java fern on the stones: a rhizome gripping a sloping face, dark leathery leaves arching out
            var ferns = 0
            var usedRocks = Set<Int>()
            for a in sc.rockAnchors.shuffledDeterministic(&r) where ferns < 3 && a.n.y > 0.3 && a.n.z > -0.3 && !usedRocks.contains(a.rock) {
                if sc.inSleeveVolume(a.p, margin: AquariumPlantBed.coverKeep) || sc.inLandingColumn(a.p, margin: 2) { continue }
                if a.p.y > tank.waterline - 20 { continue }
                var m = mesh("fern"); javaFern(&m, at: a.p, n: a.n); meshes["fern"] = m
                pushers.markPlant(x: a.p.x, z: a.p.z, r: 10, y: a.p.y + 10)
                coverPoints.append((a.p + SIMD3(0, 3, 0), 5))
                usedRocks.insert(a.rock)
                ferns += 1
            }
            // round 4b: Java fern on the wood too (up-facing points on the branches, away from covers)
            var woodFerns = 0
            for spot in sc.mossSpots.shuffledDeterministic(&r) where woodFerns < 3 && spot.n.y > 0.5 && spot.r > 1.2 {
                if sc.inSleeveVolume(spot.p, margin: AquariumPlantBed.coverKeep) || sc.inLandingColumn(spot.p, margin: 2) || spot.p.y > tank.waterline - 15 { continue }
                var m = mesh("fern"); javaFern(&m, at: spot.p, n: spot.n); meshes["fern"] = m
                pushers.markPlant(x: spot.p.x, z: spot.p.z, r: 10, y: spot.p.y + 10)
                woodFerns += 1
            }
            var m = mesh("anubias")
            for (i, a) in sc.anubiasSpots.enumerated() {
                anubias(&m, at: a.p, seed: i)
                pushers.markPlant(x: a.p.x, z: a.p.z, r: 9, y: a.p.y + 9)
            }
            meshes["anubias"] = m
            var mm = mesh("moss")
            for spot in sc.mossSpots where r.unit() < 0.55 {
                mossTuft(&mm, at: spot.p, n: spot.n, branchR: spot.r)
                pushers.markPlant(x: spot.p.x, z: spot.p.z, r: 3, y: spot.p.y + 3)
            }
            meshes["moss"] = mm
            coverPoints.append((sc.cave.inside, max(5, sc.cave.width * 0.5)))
        }
        let geoShader = AQPlantShaders.geometry(tank: tank, slots: pusherSlots)
        // the folded ribbons need their crease in the normals
        if var v = meshes["vallis"] { v.recomputeNormals(); meshes["vallis"] = v }
        // and the stem leaves their cupping and midrib (they were shaded flat)
        if var v = meshes["stems"] { v.recomputeNormals(); meshes["stems"] = v }
        // key, texture, roughness (wet: low, varied in the surface modifier), translucency (key, back, ambient),
        // alpha cut, procedural leaf detail. Round 4: the scans are edge padded (leaf colour runs out under the
        // transparent border, so edges and mips never fringe dark) and the mesh follows each leaf's outline, so
        // the cut only drops the empty corners (0.1, was 0.4) and the soft antialiased rim of the scan stays.
        let specs: [(String, String?, Float, SIMD3<Float>, Float, Float)] = [
            ("vallis", nil, 0.36, SIMD3(0.48, 0.34, 0.08), 0, 1),
            ("stems", nil, 0.72, SIMD3(0.24, 0.09, 0.02), 0, 0.6),
            ("sword", "textures/sword_rgba.png", 0.38, SIMD3(0.42, 0.24, 0.025), 0.1, 0),
            ("crypt", "textures/crypt_rgba.png", 0.45, SIMD3(0.36, 0.22, 0.03), 0.1, 0),
            ("fern", "textures/javafern_rgba.png", 0.4, SIMD3(0.16, 0.08, 0.01), 0.1, 0),
            ("anubias", "textures/anubias_rgba.png", 0.3, SIMD3(0.10, 0.05, 0.0), 0.1, 0),
            ("grass", nil, 0.5, SIMD3(0.30, 0.14, 0.025), 0, 0.5),
            ("moss", "textures/moss_rgba.png", 0.75, SIMD3(0.25, 0.20, 0.06), 0.45, 0)
        ]
        for (key, tex, rough, trans, cut, detail) in specs {
            guard let m = meshes[key], m.vertexCount > 0 else { continue }
            let g = m.geometry()
            let mat = material(tex: tex, roughness: rough, trans: trans, cut: cut, geo: geoShader, medium: medium, detail: detail,
                               thinLeaf: key == "stems" || key == "vallis" || key == "grass")
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.name = "plants.\(key)"
            n.castsShadow = key != "grass"
            // vertices move in the shader: keep SceneKit from culling by the rest bounds
            n.boundingBox = (min: SCNVector3(SIMD3<Float>(-75, -2, -58)), max: SCNVector3(SIMD3<Float>(75, 82, 2)))
            node.addChildNode(n)
            triangleCount += m.triangleCount
            drawCalls += 1
            if ProcessInfo.processInfo.environment["AQ_STATS"] != nil { print("Aquarium: plants.\(key) \(m.triangleCount) tris") }
        }
        if !comp.marine { buildFloaters(medium: medium, geo: geoShader) }   // round 4c: no floating plants on a reef
        if !comp.marine { buildFallingLeaves(medium: medium, geo: geoShader) }   // round 4d
        var pr = r.fork("pearls")
        if !comp.marine, let pl = AquariumPlantPearls(sites: pearlSites, count: ProcessInfo.processInfo.environment["AQ_PEARLS"] == "0" ? 0 : Int(Float(pearlCount) * density), tank: tank, flow: flow, medium: medium, random: &pr) {
            node.addChildNode(pl.node)
            pearls = pl
            triangleCount += pl.triangleCount
            drawCalls += 1
        }
        if let sc = scape, reefDensity > 0 {
            let rf = AquariumReef(scape: sc, composition: comp, tank: tank, flow: flow, random: r.fork("reef"), sandHeight: sandHeight)
            rf.density = reefDensity
            rf.build(medium: medium)
            node.addChildNode(rf.node)
            stemObstacles += rf.obstacles
            reef = rf
            triangleCount += rf.triangleCount
            drawCalls += rf.drawCalls
        }
        print(String(format: "Aquarium: plants built in %.2f s (%d tris, %d draw calls)", Date().timeIntervalSince(t0), triangleCount, drawCalls))
    }

    static let whiteTexture: CGImage? = {
        let px = [UInt8](repeating: 255, count: 4 * 4 * 4)
        return AQBitmap.image(width: 4, height: 4, rgba: px)
    }()

    private func material(tex: String?, roughness: Float, trans: SIMD3<Float>, cut: Float, geo: String, medium: AquariumMedium, detail: Float = 0, thinLeaf: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        // round 4: Lambert, no specular. Under water a leaf barely reflects (leaf 1.45 against water 1.33: about
        // 0.2 percent at normal incidence, not the 4 percent of air), and the PBR sheen on every upturned
        // leaf washed the stems out to grey-white. AQ_PL_LM=pbr brings the old model back for comparison.
        m.lightingModel = ProcessInfo.processInfo.environment["AQ_PL_LM"] == "pbr" ? .physicallyBased : .lambert
        m.isDoubleSided = true
        if let t = tex, let img = AquariumAssets.image(t) {
            m.diffuse.contents = img
            m.diffuse.mipFilter = .linear
            m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp
        } else if detail > 0, let w = AquariumPlantBed.whiteTexture {
            // a white texture so the surface modifier gets the leaf's uv
            m.diffuse.contents = w
            m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
        } else {
            m.diffuse.contents = AQColor.white
        }
        m.roughness.contents = NSNumber(value: roughness)
        m.metalness.contents = NSNumber(value: 0)
        var extra: [SCNShaderModifierEntryPoint: String] = [.geometry: geo]
        if thinLeaf && ProcessInfo.processInfo.environment["AQ_PL_CAP"] != "0" {
            extra[.lightingModel] = AQPlantShaders.lighting
            m.setValue(NSNumber(value: 1.9), forKey: "aq_causticCap")
        }
        if cut > 0 { extra[.surface] = AQPlantShaders.surface }
        else if detail > 0 { extra[.surface] = AQPlantShaders.surfaceNoDiscard }
        medium.apply(to: m, fragment: AQPlantShaders.fragment, extra: extra)
        m.setValue(NSNumber(value: cut), forKey: "aq_alphaCut")
        m.setValue(NSNumber(value: detail), forKey: "aq_detail")
        for i in 0..<pusherSlots {
            m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_pu\(i)")
            m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_pv\(i)")
        }
        m.setValue(NSValue(scnVector3: SCNVector3(trans)), forKey: "aq_trans")
        // saturation kept, shaded-side blue, depth darkening (AQPlantShaders.fragment)
        m.setValue(NSValue(scnVector3: SCNVector3(0.88, 0.55, 1.0)), forKey: "aq_grade")
        m.setValue(NSNumber(value: 1.0), forKey: "aq_swayGain")
        m.setValue(NSValue(scnVector3: SCNVector3(0, 0, 0)), forKey: "aq_offset")
        flow.setUniforms(on: m, time: 0)
        swayMaterials.append(m)
        return m
    }

    public func update(context: AquariumContext) {
        for m in swayMaterials { flow.setUniforms(on: m, time: context.time) }
        if let pm = pearls?.material { flow.setUniforms(on: pm, time: context.time) }
        pushers.update(dt: context.dt, materials: swayMaterials)
        updateFloaters(time: context.time)
        updateFallingLeaves(time: context.time)
        reef?.update(context: context, pushers: lastPushers)
    }

    // MARK: - Placement

    /// Round 4b: a Vallisneria zone along a wall is three or four separate plants (stands) of different
    /// heights and densities with dark water between them, not one even curtain.
    private func vallisGroups(_ z0: AQPlantZone, clear: [SIMD4<Float>], mul: inout [Float]) -> [SIMD2<Float>] {
        var z = z0
        // the stands are the tank's mass: thinned less than the other dense species on the TV preset
        z.count = max(1, Int((Float(z.count) * max(density, 0.8)).rounded()))
        let wide = (z.rect.y - z.rect.x) >= (z.rect.w - z.rect.z)
        let span = wide ? z.rect.y - z.rect.x : z.rect.w - z.rect.z
        let k = max(2, min(5, Int(span / 8)))
        var weights = (0..<k).map { _ in r.range(0.4, 1.6) }
        let tot = weights.reduce(0, +); weights = weights.map { $0 / tot }
        var pts: [SIMD2<Float>] = []
        for g in 0..<k {
            let t = (Float(g) + 0.5 + r.gauss() * 0.15) / Float(k)
            let c = wide ? SIMD2(z.rect.x + span * t, r.range(z.rect.z, z.rect.w)) : SIMD2(r.range(z.rect.x, z.rect.y), z.rect.z + span * t)
            let hMul = r.range(0.72, 1.12)
            let n = max(1, Int((Float(z.count) * weights[g]).rounded()))
            let sig = span / Float(k) * 0.13   // tight stands, dark water between (round 4d)
            for _ in 0..<n {
                var q = c + SIMD2(r.gauss(), r.gauss()) * sig
                q.x = min(max(q.x, z.rect.x), z.rect.y); q.y = min(max(q.y, z.rect.z), z.rect.w)
                if clear.contains(where: { q.x > $0.x && q.x < $0.y && q.y > $0.z && q.y < $0.w }) { continue }
                let y = sandHeight(q.x, q.y)
                if let s = scape, s.inSleeveVolume(SIMD3(q.x, y + 2, q.y), margin: AquariumPlantBed.coverKeep) || s.distance(to: SIMD3(q.x, y + 0.5, q.y)) < 1.5 { continue }
                pts.append(q); mul.append(hMul * r.range(0.9, 1.05))
            }
        }
        return pts
    }

    private func scatter(_ z: AQPlantZone, clear: [SIMD4<Float>]) -> [SIMD2<Float>] {
        var z = z
        if z.count > 3 { z.count = max(1, Int((Float(z.count) * density).rounded())) }
        let area = (z.rect.y - z.rect.x) * (z.rect.w - z.rect.z)
        let minD = z.count > 1 ? sqrt(area / Float(z.count)) * (z.kind == .hairgrass ? 0.55 : 0.6) : 0
        var pts = [SIMD2<Float>]()
        var tries = 0
        // a hash grid of minD cells for the spacing test (the carpets run to thousands of tufts)
        let cell = max(minD, 0.5)
        var grid: [SIMD2<Int32>: [Int]] = [:]
        func key(_ q: SIMD2<Float>) -> SIMD2<Int32> { SIMD2(Int32(floor(q.x / cell)), Int32(floor(q.y / cell))) }
        func crowded(_ q: SIMD2<Float>) -> Bool {
            let k = key(q)
            for dy: Int32 in -1...1 { for dx: Int32 in -1...1 {
                if let l = grid[k &+ SIMD2(dx, dy)], l.contains(where: { simd_distance(pts[$0], q) < minD }) { return true }
            } }
            return false
        }
        while pts.count < z.count && tries < z.count * 40 {
            tries += 1
            let p = SIMD2<Float>(r.range(z.rect.x, z.rect.y), r.range(z.rect.z, z.rect.w))
            if minD > 0 && crowded(p) { continue }
            let y = sandHeight(p.x, p.y)
            if z.kind == .hairgrass {
                // the carpet may run under a lean spot (kept low there, see hairgrass), never into open sand or the cave
                if carpetClear.contains(where: { p.x > $0.x && p.x < $0.y && p.y > $0.z && p.y < $0.w }) { continue }
            } else {
                if clear.contains(where: { p.x > $0.x && p.x < $0.y && p.y > $0.z && p.y < $0.w }) { continue }
                // keep the plant's reach (leaves spread) out of a sleeve and the column in front of its cover
                let reach: Float = z.kind == .sword ? 14 : (z.kind == .crypt ? 8 : 4)
                if let s = scape, s.inSleeveVolume(SIMD3(p.x, y + 2, p.y), margin: AquariumPlantBed.coverKeep + reach * 0.3) { continue }
            }
            if let s = scape, s.distance(to: SIMD3(p.x, y + 0.5, p.y)) < (z.kind == .hairgrass ? 0.6 : 1.5) { continue }
            grid[key(p), default: []].append(pts.count)
            pts.append(p)
        }
        return pts
    }

    // MARK: - Vallisneria

    /// One Vallisneria plant and its runners: two to four crowns a few cm apart along a runner, each a fan of
    /// tape leaves. Leaves grow up with a slow twist and wander, bend over in a wide curve in the last few cm
    /// and trail along the surface with the filter current (flat there, no twist). Every leaf differs in
    /// length, width, twist, tone and age; inner and back leaves of a crown sit in its shade (baked AO).
    /// Now and then an old leaf has broken off and lies on the substrate beside the plant.
    private func vallisClump(_ m: inout AQMesh, at p: SIMD2<Float>, scale: Float) {
        // at the surface the ribbons trail with the current, but turn along the glass near an end wall
        let room = flow.side > 0 ? p.x + tank.width / 2 : tank.width / 2 - p.x
        let along = max(-0.2, min(1, (room - 8) / 30))
        let zs: Float = p.y < -tank.depth / 2 ? 1 : -1
        let surfaceDir = simd_normalize(SIMD2<Float>(-flow.side * along, zs * (1 - along) * 0.9 + r.gauss() * 0.25))
        // the plant's own green (olive, a little yellow or a little blue-green), leaves vary around it
        let clumpHue = SIMD3<Float>(r.range(0.92, 1.12), r.range(0.92, 1.05), r.range(0.75, 1.1))
        let crowns = Int(r.range(2, 4.99))
        let runA = r.range(0, 6.28)
        let runD = SIMD2<Float>(cos(runA), sin(runA))
        for c in 0..<crowns {
            let cp = p + runD * (Float(c) * r.range(2.0, 3.6)) + SIMD2(r.gauss(), r.gauss()) * 0.5
            // a runner never puts a crown into a sleeve's volume or the column in front of its cover
            if c > 0, let s = scape, s.inSleeveVolume(SIMD3(cp.x, sandHeight(cp.x, cp.y) + 2, cp.y), margin: AquariumPlantBed.coverKeep) { continue }
            if cp.x < -tank.width / 2 + 0.8 || cp.x > tank.width / 2 - 0.8 || cp.y > -1.5 || cp.y < -tank.depth + 0.6 { continue }
            let mother = c == 0
            let n = mother ? Int(r.range(5, 9.99)) : Int(r.range(2, 5.99))
            let crownScale = scale * (mother ? 1 : r.range(0.55, 0.9))
            let fanA = r.range(0, 6.28)
            for li in 0..<n {
                vallisLeaf(&m, crown: cp, index: li, of: n, fanA: fanA, scale: crownScale, surfaceDir: surfaceDir, clumpHue: clumpHue)
            }
        }
        if r.unit() < 0.3 { fallenLeaf(&m, near: p, clumpHue: clumpHue) }
    }

    private func vallisLeaf(_ m: inout AQMesh, crown cp: SIMD2<Float>, index li: Int, of n: Int, fanA: Float, scale: Float,
                            surfaceDir: SIMD2<Float>, clumpHue: SIMD3<Float>) {
        // leaves leave the crown in a flat fan (distichous), the inner (youngest) ones upright
        let inner = 1 - abs(Float(li) / Float(max(1, n - 1)) * 2 - 1)    // 1 = middle of the fan
        let root = SIMD3<Float>(cp.x + r.gauss() * 0.25, sandHeight(cp.x, cp.y) - 0.4, cp.y + r.gauss() * 0.25)
        // leaf condition: young (short, light), healthy, older (yellowing toward the tip), algae film and
        // pinholes, or a torn / melting tip
        let cls = r.unit()
        let young = cls < 0.14, old = cls >= 0.66 && cls < 0.84, algae = cls >= 0.84 && cls < 0.93, torn = cls >= 0.93
        // not a curtain: about a third stop well short of the surface, the rest reach it and trail
        let L = (r.unit() < 0.35 ? r.range(18, 55) : r.range(55, 110)) * scale * (young ? r.range(0.3, 0.55) : 1)
        // jungle val: 1 to 2 cm wide tapes (round 4b; the 0.5 to 1.1 cm leaves read as dark string on the TV)
        let W = r.range(0.95, 1.9) * (young ? 0.65 : 1) * (0.85 + 0.2 * inner)
        let age = young ? r.range(0, 0.1) : r.range(0.15, 1)
        let fanSide = (Float(li) / Float(max(1, n - 1)) - 0.5) * 2
        let lean = simd_normalize(SIMD2<Float>(cos(fanA), sin(fanA)) * fanSide + SIMD2(r.gauss(), r.gauss()) * 0.35 + SIMD2(0, 0.15))
        var leanAmt = min(0.38, r.range(0.05, 0.24) + 0.3 * abs(fanSide) * (1 - inner))
        let twist = r.gauss() * 1.1 + (r.unit() < 0.35 ? r.range(1.5, 3.2) : 0)   // some spiral (V. spiralis habit)
        let wave = r.range(0.4, 1.8), wf = r.range(0.8, 2.4)
        let phase = r.unit()
        let seg = max(14, min(44, Int(L / 2.2)))
        // olive greens: young light yellow-green, mature deeper, old yellowing to straw then brown at the tip
        let base = SIMD3<Float>(0.20, 0.29, 0.09), mature = SIMD3<Float>(0.13, 0.21, 0.07), oldC = SIMD3<Float>(0.33, 0.29, 0.11)
        var tint = simd_mix(base, mature, SIMD3(repeating: age)) * clumpHue
        if young { tint = SIMD3(0.26, 0.37, 0.12) * r.range(0.9, 1.08) }
        if algae { tint *= SIMD3(0.88, 0.82, 0.66) }
        tint *= r.range(0.8, 1.08)
        tint.x *= r.range(0.88, 1.2)
        // a crown's inner and back leaves are in its own shade
        let crownAO = 0.78 + 0.22 * (1 - inner) * (young ? 0.6 : 1)
        let yellowFrom: Float = old ? r.range(0.3, 0.65) : 2
        let tornAt: Float = torn ? r.range(0.55, 0.9) : 1
        let jag = r.range(0.2, 0.6)
        let top = tank.waterline - 0.8
        // the leaf starts to bow over a few cm under the surface (floats, buoyant tip), wider for wide leaves
        let bendFrom = top - r.range(8, 11)   // wide: a 1 to 2 cm tape needs room to turn without a fold
        let step = L / Float(seg)
        let rowsN = max(4, Int(Float(seg) * tornAt))
        let ub: Float = algae ? 2 : 0
        var sDir = surfaceDir
        func advance(_ i: Int, _ pos: inout SIMD3<Float>, _ dir: inout SIMD3<Float>) {
            let s = Float(i) / Float(seg)
            if pos.y >= bendFrom {
                // a wide arc into the current, then flat along the surface
                let k = aqSmoothstep(bendFrom, top, pos.y)
                let want = simd_normalize(SIMD3<Float>(sDir.x, -0.03 + 0.25 * (1 - k), sDir.y + lean.y * 0.25))
                dir = simd_normalize(simd_mix(dir, want, SIMD3(repeating: 0.07 + 0.2 * k * k)))   // eased over 8 to 10 cm, no kink
            } else {
                dir = simd_normalize(dir + SIMD3<Float>(sin(s * Float.pi * wf + phase * 6) * wave * 0.03, 0.004, cos(s * 4.3 + phase * 9) * 0.018))
            }
            pos += dir * step
            pos.y = min(pos.y, top + 0.15 * sin(s * 9 + phase * 5))
        }
        // keep every leaf out of a resting cover's face: walk the path first; if it enters a sleeve's volume
        // (with room for the sway), stand it up and trail it backward, and if that still fails drop the leaf
        if let sc = scape {
            var ok = false
            for attempt in 0..<3 {
                var q = root, d = simd_normalize(SIMD3<Float>(lean.x * leanAmt, 1, lean.y * leanAmt))
                var hit = false
                // nor lean out toward the front glass (a big ribbon close to the camera read as a paper strip)
                let frontLimit: Float = -14
                for i in 1...rowsN { advance(i, &q, &d); if q.z > frontLimit { hit = true; break } }   // (owner 23:30: a tape may cross a cover's edge)
                if !hit { ok = true; break }
                if attempt == 0 { leanAmt *= 0.3 } else { break }   // (standing it up and trailing it back made lone arcs)
            }
            if !ok { return }
        }
        var pos = root
        var dir = simd_normalize(SIMD3<Float>(lean.x * leanAmt, 1, lean.y * leanAmt))
        var rows = [UInt32]()
        var flatK: Float = 0
        var twK: Float = 0
        for i in 0...rowsN {
            let s = Float(i) / Float(seg)
            if i > 0 { advance(i, &pos, &dir) }
            if i == rowsN / 2 && li % 4 == 1 && pos.y < tank.waterline - 8 { pearlSites.append(pos) }
            flatK = max(flatK, aqSmoothstep(top - 5, top, pos.y))
            // a rounded tip (an ellipse over the last 7 percent), not a point or a square end
            var w = W * (s < 0.04 ? 0.55 + 11 * s : (s > 0.93 ? sqrt(max(0, 1 - pow((s - 0.93) / 0.07, 2))) * 0.97 + 0.03 : 1))
            if torn && i >= rowsN - 1 { w *= i == rowsN ? jag : 0.85 }   // ragged end where it tore or melted
            let ang = twist * s + phase * 6.28
            var side = simd_normalize(simd_cross(dir, SIMD3(0, 1, 0)) + SIMD3(0.001, 0, 0.001))
            // the twist unwinds over the whole bend (from 6 cm below it), not in the last few cm (that made bow-ties)
            twK = max(twK, aqSmoothstep(bendFrom - 6, top, pos.y))
            side = simd_normalize(side * cos(ang * (1 - twK)) + simd_cross(dir, side) * sin(ang * (1 - twK)))
            let nrm = simd_normalize(simd_cross(side, dir))
            // colour along the leaf: pale and dark where it leaves the substrate, a slow wander in tone,
            // yellowing and a brown tip on older leaves
            let ao = (0.42 + 0.58 * aqSmoothstep(0, 0.35, s)) * crownAO
            var c = tint * (1 + 0.1 * sin(s * 7.3 + phase * 11) + 0.05 * sin(s * 23 + phase * 3))
            c = simd_mix(c, SIMD3(0.36, 0.36, 0.24), SIMD3(repeating: (1 - aqSmoothstep(0, 0.05, s)) * 0.55))
            // yellowing in blotches along the leaf, not one flat straw colour
            c = simd_mix(c, oldC, SIMD3(repeating: aqSmoothstep(yellowFrom, yellowFrom + 0.3, s) * (0.35 + 0.25 * sin(s * 19 + phase * 7))))
            let tipBrown = aqSmoothstep(0.82, 1, s) * age * 0.9 + aqSmoothstep(0.95, 1, s) * 0.3 + (torn ? aqSmoothstep(tornAt - 0.1, tornAt, s) * 0.8 : 0)
            c = simd_mix(c, SIMD3(0.27, 0.21, 0.10), SIMD3(repeating: min(1, tipBrown) * 0.8)) * ao
            // the cross-section: a shallow V along the midrib (a keel), the edges curling a little forward;
            // flat where it floats
            let keel = w * 0.11 * (1 - 0.7 * flatK), curl = w * 0.15 * (1 - 0.6 * flatK)
            let v = s * L / 6
            let row = m.add(pos - side * w * 0.5 + nrm * curl, nrm, SIMD2(ub, v), SIMD4(c * 0.94, 1), h: s, phase: phase, root: root, amp: 2.4)
            _ = m.add(pos - side * w * 0.25 - nrm * keel * 0.4, nrm, SIMD2(ub + 0.25, v), SIMD4(c, 1), h: s, phase: phase, root: root, amp: 2.4)
            _ = m.add(pos - nrm * keel, nrm, SIMD2(ub + 0.5, v), SIMD4(c * SIMD3(1.08, 1.08, 1.0), 1), h: s, phase: phase, root: root, amp: 2.4)
            _ = m.add(pos + side * w * 0.25 - nrm * keel * 0.4, nrm, SIMD2(ub + 0.75, v), SIMD4(c, 1), h: s, phase: phase, root: root, amp: 2.4)
            _ = m.add(pos + side * w * 0.5 + nrm * curl, nrm, SIMD2(ub + 0.999, v), SIMD4(c * 0.94, 1), h: s, phase: phase, root: root, amp: 2.4)
            rows.append(row)
        }
        for i in 0..<rowsN {
            let a = rows[i], b = rows[i + 1]
            for k in UInt32(0)..<4 { m.quad(a + k, a + k + 1, b + k, b + k + 1) }
        }
    }

    /// An old leaf that broke off: lies on the substrate near the plant, curled a little, browned and part
    /// melted. Barely moves.
    private func fallenLeaf(_ m: inout AQMesh, near p: SIMD2<Float>, clumpHue: SIMD3<Float>) {
        let a = r.range(0, 6.28)
        let q = p + SIMD2(cos(a), sin(a)) * r.range(3, 9)
        if let s = scape {
            if s.inSleeveVolume(SIMD3(q.x, sandHeight(q.x, q.y) + 1, q.y), margin: -10) { return }   // may lie at a cover's foot
            if s.distance(to: SIMD3(q.x, sandHeight(q.x, q.y) + 0.5, q.y)) < 2 { return }
        }
        if q.x < -tank.width / 2 + 2 || q.x > tank.width / 2 - 2 || q.y > -3 || q.y < -tank.depth + 2 { return }
        let L = r.range(7, 18), W = r.range(0.6, 1.1)
        let d0 = r.range(0, 6.28)
        let curve = r.gauss() * 0.06
        let seg = 10
        let c0 = simd_mix(SIMD3<Float>(0.30, 0.27, 0.11), SIMD3<Float>(0.22, 0.17, 0.08), SIMD3(repeating: r.unit())) * clumpHue
        var rows = [UInt32]()
        var pos = SIMD2<Float>(q.x, q.y)
        var ang = d0
        let phase = r.unit()
        for i in 0...seg {
            let s = Float(i) / Float(seg)
            if i > 0 { ang += curve; pos += SIMD2(cos(ang), sin(ang)) * (L / Float(seg)) }
            let y = sandHeight(pos.x, pos.y) + 0.12 + 0.35 * sin(s * Float.pi) * (1 - s * 0.5)
            let dir = SIMD3<Float>(cos(ang), 0, sin(ang))
            let side = SIMD3<Float>(-sin(ang), 0, cos(ang))
            let w = W * (s > 0.85 ? max(0.1, (1 - s) / 0.15) : 1)
            let c = c0 * (0.8 + 0.25 * sin(s * 5 + phase * 7)) * 0.8
            let up = SIMD3<Float>(0, 1, 0)
            let ctr = SIMD3(pos.x, y, pos.y)
            _ = dir
            let root = SIMD3(q.x, y, q.y)
            rows.append(m.add(ctr - side * w * 0.5 + up * w * 0.12, up, SIMD2(2, s * L / 6), SIMD4(c * 0.9, 1), h: 0.3, phase: phase, root: root, amp: 0.15))
            _ = m.add(ctr, up, SIMD2(2.5, s * L / 6), SIMD4(c, 1), h: 0.3, phase: phase, root: root, amp: 0.15)
            _ = m.add(ctr + side * w * 0.5 + up * w * 0.12, up, SIMD2(2.999, s * L / 6), SIMD4(c * 0.9, 1), h: 0.3, phase: phase, root: root, amp: 0.15)
        }
        for i in 0..<seg {
            let a = rows[i], b = rows[i + 1]
            m.quad(a, a + 1, b, b + 1); m.quad(a + 1, a + 2, b + 1, b + 2)
        }
    }

    // MARK: - Stem plants (rotala, ludwigia)

    /// A simple leaf: lanceolate (rotala) or broad oval (ludwigia), cupped, 3 across x 4 along.
    private func leaf(_ m: inout AQMesh, base: SIMD3<Float>, dir: SIMD3<Float>, up: SIMD3<Float>, length L: Float, width W: Float,
                      color: SIMD3<Float>, back: SIMD3<Float>, h: Float, phase: Float, root: SIMD3<Float>, amp: Float, oval: Bool) {
        let side = simd_normalize(simd_cross(dir, up))
        let nrm = simd_normalize(simd_cross(side, dir))
        var rows = [UInt32]()
        for i in 0...4 {
            let s = Float(i) / 4
            let prof: Float = oval ? pow(sin(Float.pi * min(1, s * 0.92 + 0.08)), 0.7) : sin(Float.pi * min(1, s * 0.85 + 0.1)) * (1 - 0.3 * s)
            let w = W * prof * 0.5
            let droop = s * s * L * 0.3   // the tip curls down
            let c = base + dir * (s * L) - nrm * droop
            // edges a little darker and toward the leaf's back colour, the midrib lighter, the base shaded
            let shade: Float = 0.82 + 0.18 * min(1, s * 3)
            let col = SIMD4(simd_mix(color, back, SIMD3(repeating: 0.3)) * 0.88 * shade, 1)
            let a = m.add(c - side * w + nrm * w * 0.45, nrm, SIMD2(0, s), col, h: h, phase: phase, root: root, amp: amp)
            _ = m.add(c - nrm * w * 0.12, nrm, SIMD2(0.5, s), SIMD4(color * 1.08 * shade, 1), h: h, phase: phase, root: root, amp: amp)
            _ = m.add(c + side * w + nrm * w * 0.45, nrm, SIMD2(1, s), col, h: h, phase: phase, root: root, amp: amp)
            rows.append(a)
        }
        for i in 0..<4 {
            let a = rows[i], b = rows[i + 1]
            m.quad(a, a + 1, b, b + 1); m.quad(a + 1, a + 2, b + 1, b + 2)
        }
    }

    /// A clump of stems from one planting spot (a real bush is many stems, each branching near the top
    /// after trimming), leaves in opposite pairs at 90 degrees, green below and coloured toward the light.
    private func stem(_ m: inout AQMesh, at p: SIMD2<Float>, scale: Float, ludwigia: Bool) {
        let n = Int(r.range(3, density < 1 ? 4.3 : 5.99))   // a bush, leaves overlapping (round 4b; a little thinner on the TV)
        for _ in 0..<n {
            let q = p + SIMD2(r.gauss() * 1.1, r.gauss() * 1.1)
            let root = SIMD3<Float>(q.x, sandHeight(q.x, q.y) - 0.3, q.y)
            let H = min(tank.waterline - root.y - 2, (ludwigia ? r.range(20, 44) : r.range(20, 50)) * scale)   // wider spread: a ragged top, not a hedge
            let phase = r.unit()
            // muted tips: Rotala goes pink-bronze toward the light, Ludwigia copper-red (real ones are far from
            // the saturated reds of a render)
            let style = StemStyle(ludwigia: ludwigia, redness: ludwigia ? r.range(0.3, 0.8) : r.range(0.1, 0.8), healthy: r.range(0.8, 1.08),
                                  tipC: ludwigia ? SIMD3<Float>(0.27, 0.09, 0.06) * r.range(0.8, 1.1) : SIMD3<Float>(0.44, 0.24, 0.17) * r.range(0.85, 1.1),
                                  root: root, height: H, phase: phase,
                                  // round 4c: each stem its own leaf size and tone, so stems separate from the couch
                                  leafK: r.range(0.78, 1.25),
                                  tone: SIMD3(r.range(0.82, 1.15), r.range(0.8, 1.12), r.range(0.8, 1.1)) * r.range(0.75, 1.15))
            let dir = simd_normalize(SIMD3<Float>(r.gauss() * 0.22, 1, r.gauss() * 0.2 + 0.05))
            growStem(&m, from: root, dir: dir, length: H, style: style, depth: 0)
        }
    }

    private struct StemStyle { var ludwigia: Bool; var redness: Float; var healthy: Float; var tipC: SIMD3<Float>; var root: SIMD3<Float>; var height: Float; var phase: Float; var leafK: Float = 1; var tone = SIMD3<Float>(1, 1, 1) }

    private func growStem(_ m: inout AQMesh, from start: SIMD3<Float>, dir d0: SIMD3<Float>, length: Float, style st: StemStyle, depth: Int) {
        let lud = st.ludwigia
        // internodes: Ludwigia 1.3 to 1.9 cm, Rotala 0.6 to 0.9 (closer near the top, where it grows)
        let nodeGap: Float = lud ? r.range(1.3, 1.9) : r.range(0.6, 0.9)
        let nNodes = max(2, Int(length / nodeGap))
        var pos = start
        var dir = d0
        var rot = r.range(0, Float.pi)
        // real leaf albedo is dark (green about 0.12); the tank light does the rest
        let green = lud ? SIMD3<Float>(0.13, 0.19, 0.06) : SIMD3<Float>(0.13, 0.24, 0.07)
        var stemPts = [SIMD3<Float>]()
        func hOf(_ q: SIMD3<Float>) -> Float { max(0, min(1, (q.y - st.root.y) / max(st.height, 1))) }
        for i in 0...nNodes {
            stemPts.append(pos)
            dir = simd_normalize(dir + SIMD3(r.gauss() * 0.04, depth == 0 ? 0.02 : 0.05, r.gauss() * 0.04))
            let s0 = hOf(pos)
            pos += dir * nodeGap * (1 - 0.3 * aqSmoothstep(0.75, 1, s0))
            let s = hOf(pos)
            // the lower stem has shed its leaves (shaded out), then a few leaves are missing here and there
            if depth == 0 && s < 0.2 { continue }
            if s < 0.4 && r.unit() < 0.35 { rot += Float.pi / 2; continue }
            rot += Float.pi / 2
            let topness = aqSmoothstep(0.5, 1, s)
            // colour comes in only near the light: green most of the way up, the tips copper or pink
            var c = simd_mix(green * st.healthy, st.tipC, SIMD3(repeating: aqSmoothstep(0.62, 1, s) * st.redness))
            c *= 0.38 + 0.62 * aqSmoothstep(0.12, 0.7, s)   // the bush shades its own lower leaves
            c *= 1 + 0.22 * topness * topness   // new growth at the top, near the light, lighter
            // leaf to leaf: a little tone wander, the odd yellowing or browning leaf low on the stem
            c *= SIMD3(r.range(0.88, 1.12), r.range(0.9, 1.1), r.range(0.85, 1.1))
            if s < 0.5 && r.unit() < 0.12 { c = simd_mix(c, SIMD3(0.34, 0.29, 0.11), SIMD3(repeating: r.range(0.5, 0.9))) }
            c *= st.tone
            let L = (lud ? 2.7 : 1.6) * (1 - 0.45 * topness * topness) * r.range(0.8, 1.15) * st.leafK
            let W = lud ? L * r.range(0.5, 0.62) : L * r.range(0.22, 0.3)
            // low leaves held out and drooping, the top ones turned up toward the light (rotala tops close up)
            let up = (lud ? 0.0 : 0.25) + (lud ? 0.8 : 1.4) * topness * topness
            for k in 0..<2 {
                let a = rot + Float(k) * Float.pi + r.gauss() * 0.35
                let out = simd_normalize(SIMD3<Float>(cos(a), up + r.gauss() * 0.25, sin(a)))
                if topness > 0.4 && r.unit() < 0.02 { pearlSites.append(pos + out * L * 0.8) }
                leaf(&m, base: pos, dir: out, up: dir, length: L * r.range(0.9, 1.1), width: W, color: c,
                     back: lud ? c * SIMD3(1.25, 0.7, 0.75) : c * SIMD3(1.1, 0.85, 0.85),
                     h: s, phase: st.phase, root: st.root, amp: 1.2, oval: lud)
            }
            // side shoots in the upper half (trimmed stems branch)
            if depth < 2 && s > 0.35 && s < 0.85 && r.unit() < (depth == 0 ? 0.11 : 0.05) {
                let a = r.range(0, 6.28)
                let sd = simd_normalize(dir + SIMD3(cos(a), 0, sin(a)) * 0.55)
                growStem(&m, from: pos, dir: sd, length: (1 - s) * st.height * r.range(0.5, 0.95), style: st, depth: depth + 1)
            }
        }
        let sr: Float = (lud ? 0.13 : 0.085) * (depth == 0 ? 1 : 0.75)
        var rings = [UInt32]()
        for c in stemPts {
            let s = hOf(c)
            let col = SIMD4(simd_mix(SIMD3<Float>(0.24, 0.24, 0.12), st.tipC * 0.8, SIMD3(repeating: aqSmoothstep(0.5, 1, s) * st.redness)) * (0.6 + 0.4 * s), 1)
            rings.append(UInt32(m.vertexCount))
            for k in 0..<4 {
                let a = Float(k) * Float.pi / 2
                let nn = SIMD3<Float>(cos(a), 0, sin(a))
                m.add(c + nn * sr, nn, SIMD2(Float(k) / 4, s), col, h: s, phase: st.phase, root: st.root, amp: 1.2)
            }
        }
        for i in 0..<(rings.count - 1) {
            for k in 0..<4 {
                let a = rings[i] + UInt32(k), b = rings[i] + UInt32((k + 1) % 4)
                m.quad(a, b, rings[i + 1] + UInt32(k), rings[i + 1] + UInt32((k + 1) % 4))
            }
        }
    }

    // MARK: - Leaf scans (sword, crypt, anubias)

    enum Rosette { case sword, crypt }

    private struct LeafProfile { var rows: [(u0: Float, u1: Float)]; var aspect: Float; var stalkV: Float }
    private var profiles: [String: LeafProfile] = [:]

    /// Outline of a cut-out leaf scan: for each of `n` rows from the stalk (v = 1) to the tip (v = 0), the
    /// u range where the leaf is.
    private func profile(_ tex: String) -> LeafProfile {
        if let p = profiles[tex] { return p }
        var rows = [(Float, Float)]()
        var aspect: Float = 0.3, stalkV: Float = 0.97
        if let img = AquariumAssets.image(tex) {
            let (w, h, px) = AquariumAssets.pixels(img)
            aspect = Float(w) / Float(h)
            let n = 24
            for i in 0...n {
                let v = 1 - Float(i) / Float(n)                   // 1 = bottom row (stalk), 0 = top (tip)
                let y = min(h - 1, max(0, Int(v * Float(h - 1))))
                var lo = -1, hi = -1
                for x in 0..<w where px[(y * w + x) * 4 + 3] > 110 { if lo < 0 { lo = x }; hi = x }
                rows.append(lo < 0 ? (0.5, 0.5) : (Float(lo) / Float(w - 1), Float(hi) / Float(w - 1)))
            }
            stalkV = 0.985
        } else {
            for i in 0...24 { let s = Float(i) / 24; let w = 0.5 * sin(Float.pi * s) * 0.9; rows.append((0.5 - w, 0.5 + w)) }
        }
        let p = LeafProfile(rows: rows, aspect: aspect, stalkV: stalkV)
        profiles[tex] = p
        return p
    }

    /// One scanned leaf along a curved path: `path(s)` gives the midrib point and frame for s in 0...1.
    private func scannedLeaf(_ m: inout AQMesh, profile pf: LeafProfile, length L: Float, cupping: Float, ruffle: Float, tint: SIMD3<Float>,
                             path: (Float) -> (p: SIMD3<Float>, side: SIMD3<Float>, n: SIMD3<Float>),
                             h: (Float) -> Float, phase: Float, root: SIMD3<Float>, amp: Float) {
        // the TV preset (density < 1) builds the scanned leaves at 4 across and every other outline row
        let K = density < 1 ? 4 : 6
        let stride = density < 1 ? 2 : 1
        var rows = [UInt32]()
        let n = (pf.rows.count - 1) / stride
        for i in 0...n {
            let s = Float(i) / Float(n)
            let (u0, u1) = pf.rows[min(pf.rows.count - 1, i * stride)]
            let f = path(s)
            let v = 1 - s
            rows.append(UInt32(m.vertexCount))
            for k in 0...K {
                let ku = Float(k) / Float(K)
                let u = u0 + (u1 - u0) * ku
                let x = (u - 0.5) * L * pf.aspect
                let e = (ku * 2 - 1)
                let cup = cupping * e * e * L * pf.aspect * 0.5 - cupping * 0.15
                let wav = ruffle * sin(s * 40 + e * 3) * abs(e) * L * 0.012
                let pnt = f.p + f.side * x + f.n * (cup + wav)
                m.add(pnt, f.n, SIMD2(u, v), SIMD4(tint, 1), h: h(s), phase: phase, root: root, amp: amp)
            }
        }
        for i in 0..<n {
            for k in 0..<K {
                let a = rows[i] + UInt32(k), b = rows[i + 1] + UInt32(k)
                m.quad(a, a + 1, b, b + 1)
            }
        }
    }

    /// A thin petiole strip sampling the stalk colour of the scan.
    private func petiole(_ m: inout AQMesh, from a: SIMD3<Float>, to b: SIMD3<Float>, bow: SIMD3<Float>, width: Float, stalkV: Float, tint: SIMD3<Float>,
                         h0: Float, h1: Float, phase: Float, root: SIMD3<Float>, amp: Float) {
        let n = 6
        var rows = [UInt32]()
        for i in 0...n {
            let s = Float(i) / Float(n)
            let p = a + (b - a) * s + bow * (4 * s * (1 - s))
            let d = simd_normalize((b - a) + bow * (4 - 8 * s))
            let side = simd_normalize(simd_cross(d, SIMD3(0.2, 0.1, 1)))
            let nn = simd_normalize(simd_cross(side, d))
            rows.append(m.add(p - side * width * 0.5, nn, SIMD2(0.49, stalkV), SIMD4(tint, 1), h: h0 + (h1 - h0) * s, phase: phase, root: root, amp: amp))
            m.add(p + side * width * 0.5, nn, SIMD2(0.51, stalkV), SIMD4(tint, 1), h: h0 + (h1 - h0) * s, phase: phase, root: root, amp: amp)
        }
        for i in 0..<n { let a = rows[i], b = rows[i + 1]; m.quad(a, a + 1, b, b + 1) }
    }

    /// critters2 round 2 (2026-11-21): an Amazon sword planted close behind a cover's landing spot leans a leaf on the
    /// album, and its sway carries the tip through the thin board: seen from the couch, a dark edge-on line with a green
    /// triangle on the front of the card, in the same place under every cover (an outside reviewer: "green-tailed sliver
    /// in front of the card, a flat cut-out seen edge-on", 3/10; found by a hit test: `plants.sword` 0.2 cm behind the
    /// board). No sword is planted across a landing spot's width plus 6 cm, from its front to 12 cm behind its board, now. `AQ_SWORD_BY_COVER=1` (or
    /// `swordsByCovers = true`) plants them as before.
    static var swordsByCovers = ProcessInfo.processInfo.environment["AQ_SWORD_BY_COVER"] == "1"

    private func rosette(_ m: inout AQMesh, at p: SIMD2<Float>, scale: Float, kind: Rosette) {
        let sword = kind == .sword
        // (critters2 round 3: crypts too: their dark wavy leaves showed through the card as "loose leaf shreds")
        if !AquariumPlantBed.swordsByCovers, let sc = scape {
            // every landing spot, whatever its kind (inSleeveVolume only asks the leaning ones; this one stood on the sand)
            for l in sc.landingSpots {
                let lx = (p.x - l.base.x) * cos(l.yaw) - (p.y - l.base.z) * sin(l.yaw)
                let lz = (p.x - l.base.x) * sin(l.yaw) + (p.y - l.base.z) * cos(l.yaw)
                // (albumlook round 3: reach as far back as a rest leaning 55 degrees, a little wider)
                if abs(lx) < sc.sleeveSide / 2 + 9 && lz > -(sc.sleeveSide * cos(l.leanAngle > 0 ? min(l.leanAngle, 55 * Float.pi / 180) : l.leanAngle) + 12) { return }
            }
        }
        let pf = profile(sword ? "textures/sword_rgba.png" : "textures/crypt_rgba.png")
        let root = SIMD3<Float>(p.x, sandHeight(p.x, p.y) - 0.2, p.y)
        let n = sword ? Int(r.range(18, 25.99)) : Int(r.range(11, 18))
        let phase = r.unit()
        let golden: Float = 2.39996
        let a0 = r.range(0, 6.28)
        for i in 0..<n {
            let f = Float(i) / Float(n - 1)        // 0 = outer, oldest .. 1 = inner, youngest
            let a = a0 + Float(i) * golden
            let outward = SIMD3<Float>(cos(a), 0, sin(a) * 0.85 + 0.15).normalizedSafe
            let spread = sword ? (1.15 - 0.85 * f) : (1.25 - 0.7 * f)   // radians from vertical
            let L = (sword ? r.range(16, 24) : r.range(7, 12)) * scale * (0.75 + 0.35 * (1 - abs(f - 0.55)))
            let petL = sword ? L * r.range(0.5, 0.75) : L * r.range(0.25, 0.4)
            let start = root + outward * 0.4
            let petDir = simd_normalize(outward * sin(spread * 0.8) + SIMD3(0, cos(spread * 0.8), 0))
            let petEnd = start + petDir * petL
            let age = 1 - f
            var tint = SIMD3<Float>(repeating: r.range(0.85, 1.08))
            if sword {
                // new leaves lighter and yellower, the outer old ones darker, the oldest yellowing
                tint *= simd_mix(SIMD3(1.12, 1.12, 0.86), SIMD3(0.8, 0.86, 0.72), SIMD3(repeating: age * 0.85))
                if age > 0.8 && r.unit() < 0.45 { tint *= SIMD3(1.25, 1.1, 0.55) }
            } else {
                tint *= simd_mix(SIMD3(1.0, 1.04, 0.95), SIMD3(0.9, 0.82, 0.78), SIMD3(repeating: age * 0.6))
                tint *= SIMD3(r.range(0.9, 1.15), r.range(0.9, 1.08), r.range(0.9, 1.1))
            }
            // the scans are lime (sword) and bright: olive them toward a submerged leaf
            tint *= sword ? SIMD3(0.52, 0.55, 0.36) : SIMD3(0.95, 0.92, 0.88)
            // (round 4c: the sword was the most plastic thing in the tank from the couch: darker, and each leaf
            // its own olive, the outer ones dulled and some browned)
            if sword { tint *= SIMD3(r.range(0.85, 1.15), r.range(0.88, 1.08), r.range(0.8, 1.1)) * (1 - 0.25 * age) }
            let petTint = sword ? SIMD3<Float>(0.75, 0.85, 0.6) : SIMD3<Float>(0.9, 0.62, 0.55)
            petiole(&m, from: start, to: petEnd, bow: SIMD3(0, 0.15, 0) * petL, width: sword ? 0.28 : 0.18, stalkV: pf.stalkV, tint: petTint,
                    h0: 0, h1: 0.35, phase: phase, root: root, amp: 0.9)
            let droop = sword ? 0.9 + 0.5 * age : 0.7 + 0.4 * age
            let twist = r.gauss() * 0.4
            scannedLeaf(&m, profile: pf, length: L, cupping: sword ? 0.18 : 0.1, ruffle: sword ? 0.15 : 1.0, tint: tint, path: { s in
                // arc: starts along the petiole, bends outward and down with age
                let ang = spread * 0.8 + s * droop * (0.6 + 0.4 * s)
                let d = simd_normalize(outward * sin(ang) + SIMD3(0, cos(ang), 0))
                // integrate approximately: midpoint of the arc
                let angM = spread * 0.8 + s * 0.5 * droop * 0.8
                let dm = simd_normalize(outward * sin(angM) + SIMD3(0, cos(angM), 0))
                let pp = petEnd + dm * (s * L)
                var side = simd_normalize(simd_cross(d, outward) + SIMD3(0.0001, 0, 0))
                let nn0 = simd_normalize(simd_cross(side, d))
                side = simd_normalize(side * cos(twist * s) + nn0 * sin(twist * s))
                let nn = simd_normalize(simd_cross(side, d))
                return (pp, side, nn)
            }, h: { s in 0.35 + 0.65 * s }, phase: phase + f, root: root, amp: sword ? 1.0 : 0.7)
        }
    }

    private func anubias(_ m: inout AQMesh, at p: SIMD3<Float>, seed: Int) {
        let pf = profile("textures/anubias_rgba.png")
        let n = Int(r.range(9, 14.99))
        let phase = r.unit()
        let root = p
        let a0 = r.range(0, 6.28)
        for i in 0..<n {
            let a = a0 + Float(i) * 2.2 + r.gauss() * 0.3
            let outward = SIMD3<Float>(cos(a), 0, sin(a) * 0.7 + 0.3).normalizedSafe
            let start = p + SIMD3(r.gauss() * 1.2, 0, r.gauss() * 0.6)
            let tilt = r.range(0.35, 1.0)
            let petL = r.range(2.5, 4.5)
            let petEnd = start + simd_normalize(outward * sin(tilt) + SIMD3(0, cos(tilt), 0)) * petL
            let L = r.range(7, 11)
            let tint = SIMD3<Float>(repeating: r.range(0.62, 0.85)) * SIMD3(0.95, 1, 0.9)
            petiole(&m, from: start, to: petEnd, bow: SIMD3(0, 0.3, 0), width: 0.3, stalkV: pf.stalkV, tint: SIMD3(0.8, 0.85, 0.7),
                    h0: 0, h1: 0.4, phase: phase, root: root, amp: 0.25)
            let ang = tilt + r.range(0.1, 0.5)
            scannedLeaf(&m, profile: pf, length: L, cupping: 0.08, ruffle: 0, tint: tint, path: { s in
                let a2 = ang + s * 0.35
                let d = simd_normalize(outward * sin(a2) + SIMD3(0, cos(a2), 0))
                let pp = petEnd + d * (s * L)
                let side = simd_normalize(simd_cross(d, outward) + SIMD3(0.0001, 0, 0))
                return (pp, side, simd_normalize(simd_cross(side, d)))
            }, h: { s in 0.4 + 0.6 * s }, phase: phase, root: root, amp: 0.25)
        }
        // the rhizome
        let rr: Float = 0.45
        var rings = [UInt32]()
        let dirx = SIMD3<Float>(1, 0, 0.2).normalizedSafe
        for i in 0...4 {
            let c = p + dirx * (Float(i) - 2) * 1.0
            rings.append(UInt32(m.vertexCount))
            for k in 0..<6 {
                let a = Float(k) / 6 * 2 * Float.pi
                let nn = SIMD3<Float>(0, cos(a), sin(a))
                m.add(c + nn * rr, nn, SIMD2(0.5, pf.stalkV), SIMD4(0.55, 0.5, 0.35, 1), h: 0, phase: 0, root: root, amp: 0)
            }
        }
        for i in 0..<4 { for k in 0..<6 {
            let a = rings[i] + UInt32(k), b = rings[i] + UInt32((k + 1) % 6)
            m.quad(a, b, rings[i + 1] + UInt32(k), rings[i + 1] + UInt32((k + 1) % 6))
        } }
        coverPoints.append((p, 4))
    }

    /// Java fern (Microsorum pteropus) on a stone: a creeping rhizome with fine roots on the rock face, 5 to 9
    /// narrow lanceolate leaves, dark and leathery, wavy edged, arching out and drooping with age; old ones
    /// browner. Uses the sword scan narrowed (same texture, so the sword's draw call).
    private func javaFern(_ m: inout AQMesh, at p: SIMD3<Float>, n: SIMD3<Float>) {
        // round 4b: its own generated leaf scan (art-src/aquarium/plants-gen), edge padded
        let pf = profile("textures/javafern_rgba.png")
        let leaves = Int(r.range(9, 15.99))   // enough to read from the couch (round 4b)
        let phase = r.unit()
        let along = simd_normalize(simd_cross(n, SIMD3(0, 0, 1)) + SIMD3(0.001, 0, 0))
        let root = p
        for i in 0..<leaves {
            let t = (Float(i) / Float(max(1, leaves - 1)) - 0.5) * r.range(3, 5)
            let start = p + along * t + n * 0.3
            let a = r.range(0, 6.28)
            let outward = simd_normalize(SIMD3<Float>(cos(a), 0, sin(a) * 0.7 + 0.35) + n * 0.6)
            let age = r.unit()
            let L = r.range(8, 16) * (age < 0.15 ? 0.55 : 1)
            let tilt = r.range(0.25, 0.7)
            let droop = 0.5 + 0.8 * age
            var tint = SIMD3<Float>(0.82, 0.86, 0.74) * r.range(0.8, 1.05)
            if age > 0.85 { tint = simd_mix(tint, SIMD3(0.55, 0.45, 0.25), SIMD3(repeating: 0.6)) }
            if age < 0.15 { tint *= SIMD3(1.15, 1.2, 1.0) }
            let twist = r.gauss() * 0.5
            scannedLeaf(&m, profile: pf, length: L, cupping: 0.12, ruffle: 0.7, tint: tint, path: { s in
                let ang = tilt + s * droop * (0.5 + 0.5 * s)
                let d = simd_normalize(outward * sin(ang) + SIMD3(0, cos(ang), 0))
                let angM = tilt + s * 0.5 * droop * 0.7
                let dm = simd_normalize(outward * sin(angM) + SIMD3(0, cos(angM), 0))
                let pp = start + dm * (s * L)
                var side = simd_normalize(simd_cross(d, outward) + SIMD3(0.0001, 0, 0))
                let nn0 = simd_normalize(simd_cross(side, d))
                side = simd_normalize(side * cos(twist * s) + nn0 * sin(twist * s))
                return (pp, side, simd_normalize(simd_cross(side, d)))
            }, h: { s in 0.2 + 0.8 * s }, phase: phase + Float(i) * 0.13, root: root, amp: 0.45)
        }
        // the rhizome: a dark brown creeping stem along the stone
        var rings = [UInt32]()
        let up = simd_normalize(simd_cross(along, n))
        for i in 0...5 {
            let c = p + along * (Float(i) - 2.5) * 1.0 + n * 0.15
            rings.append(UInt32(m.vertexCount))
            for k in 0..<5 {
                let aa = Float(k) / 5 * 2 * Float.pi
                let nn = n * cos(aa) + up * sin(aa)
                m.add(c + nn * 0.3, nn, SIMD2(0.5, pf.stalkV), SIMD4(0.25, 0.2, 0.14, 1), h: 0, phase: 0, root: root, amp: 0)
            }
        }
        for i in 0..<5 { for k in 0..<5 {
            let a = rings[i] + UInt32(k), b = rings[i] + UInt32((k + 1) % 5)
            m.quad(a, b, rings[i + 1] + UInt32(k), rings[i + 1] + UInt32((k + 1) % 5))
        } }
    }

    // MARK: - Hairgrass carpet

    private func hairgrass(_ m: inout AQMesh, at p: SIMD2<Float>, zone: AQPlantZone) {
        // ragged, natural patch edges: thin out near the rect border by noise
        let ex = min(p.x - zone.rect.x, zone.rect.y - p.x, p.y - zone.rect.z, zone.rect.w - p.y)
        let nz = AQNoise.fbm(p.x / 7, p.y / 7, octaves: 3, seed: 77)
        // round 4: not a lawn. Drifts and runners with the substrate showing between them, thickest near
        // stones and wood (where it was planted), thin and broken toward the open front
        if ex < 7 * nz && r.unit() < 0.85 { return }
        let near = scape.map { $0.distance(to: SIMD3(p.x, sandHeight(p.x, p.y) + 0.5, p.y)) } ?? 99
        let nearK = 1 - aqSmoothstep(3, 18, near)
        let gate = 0.5 - 0.22 * nearK + 0.12 * aqSmoothstep(-25, -4, p.y)
        if nz < gate + 0.06 { return }   // fewer, longer, lighter tufts (round 4b)
        if nz < gate + 0.08 && r.unit() < 0.6 { return }
        let backEdge = zone.rect.z + (zone.rect.w - zone.rect.z) * 0.4 * AQNoise.fbm(p.x / 9 + 4, 1.3, octaves: 3, seed: 91)
        if p.y < backEdge { return }
        let root = SIMD3<Float>(p.x, sandHeight(p.x, p.y) - 0.15, p.y)
        // taller toward the back of the patch, shorter at its front and edges
        let back = (p.y - zone.rect.w) / (zone.rect.z - zone.rect.w)
        let edge = min(p.x - zone.rect.x, zone.rect.y - p.x, (zone.rect.w - p.y) * 2) / 6
        var Hm = 1.5 * (2.2 + 3.6 * back) * min(1, 0.35 + max(0, edge)) * (0.6 + 0.8 * AQNoise.fbm(p.x / 5, p.y / 5, octaves: 2, seed: 93)) * r.range(0.75, 1.2)
        // short in front of a cover and under a sleeve (a trimmed lawn there; the cover stays readable)
        if let s = scape, s.inSleeveVolume(root, margin: -6) { Hm = min(Hm, 3.5) }   // grass around a cover's foot, short in the middle
        // fewer, fuller tufts (a real clump is 10 to 20 blades from one runner node)
        let n = Int(r.range(10, 19))
        let phase = r.unit()
        var g = SIMD3<Float>(0.30, 0.44, 0.14) * r.range(0.85, 1.12)   // lighter on the gravel (round 4c)
        g *= SIMD3(r.range(0.85, 1.2), r.range(0.92, 1.08), r.range(0.7, 1.1))
        let yellowTips = r.unit() < 0.35   // more straw tips: real hairgrass is never one green
        for _ in 0..<n {
            let a = r.range(0, 6.28)
            let lean = r.range(0.05, 0.45)
            let d = simd_normalize(SIMD3<Float>(cos(a) * lean, 1, sin(a) * lean))
            let H = Hm * r.range(0.6, 1.15)
            let w = r.range(0.06, 0.12)
            let side = simd_normalize(simd_cross(d, SIMD3(cos(a + 1.3), 0, sin(a + 1.3))))
            let b0 = root + SIMD3(r.gauss() * 0.25, 0, r.gauss() * 0.25)
            var rows = [UInt32]()
            for i in 0...3 {
                let s = Float(i) / 3
                let c = b0 + d * (s * H) + SIMD3(cos(a), 0, sin(a)) * (s * s * H * 0.25 * lean)
                let ww = w * (1 - s * 0.85)
                var cg = g * (0.68 + 0.5 * s) * SIMD3(1.05, 1.05, 1 - 0.3 * s)   // lighter at the foot: read as grass on the fine gravel (round 4c)
                if yellowTips { cg = simd_mix(cg, SIMD3(0.42, 0.40, 0.16), SIMD3(repeating: s * s * 0.6)) }
                let col = SIMD4(cg, 1)
                let nn = simd_normalize(simd_cross(side, d))
                rows.append(m.add(c - side * ww * 0.5, nn, SIMD2(0, s), col, h: s, phase: phase, root: root, amp: 0.55))
                m.add(c + side * ww * 0.5, nn, SIMD2(1, s), col, h: s, phase: phase, root: root, amp: 0.55)
            }
            for i in 0..<3 { let a = rows[i], b = rows[i + 1]; m.quad(a, a + 1, b, b + 1) }
        }
    }

    // MARK: - Moss

    private func mossTuft(_ m: inout AQMesh, at p: SIMD3<Float>, n: SIMD3<Float>, branchR: Float) {
        let size = r.range(2.2, 4.4) * (0.7 + 0.3 * min(2, branchR))
        let phase = r.unit()
        let tint = SIMD3<Float>(r.range(0.8, 1.05), r.range(0.85, 1.05), r.range(0.75, 0.95))
        let cards = 3
        for c in 0..<cards {
            // cards hug the wood: mostly tangent to the surface, lifted a little along the normal
            let a = r.range(0, 6.28) + Float(c) * 2.1
            var t1 = simd_normalize(simd_cross(n, SIMD3(cos(a), 0.3, sin(a))))
            let t2 = simd_normalize(simd_cross(n, t1))
            let tilt = r.range(0.15, 0.7)
            t1 = simd_normalize(t1 * cos(tilt) + n * sin(tilt))
            let centre = p + n * (0.25 + size * 0.12) + t2 * r.gauss() * 0.4
            let rot = r.range(0, 6.28)
            let (cs, sn) = (cos(rot), sin(rot))
            func uv(_ x: Float, _ y: Float) -> SIMD2<Float> {
                let xx = x - 0.5, yy = y - 0.5
                return SIMD2(0.5 + xx * cs - yy * sn, 0.5 + xx * sn + yy * cs)
            }
            let nn = simd_normalize(simd_cross(t1, t2))
            var idx = [UInt32]()
            for j in 0...2 { for i in 0...2 {
                let x = Float(i) / 2, y = Float(j) / 2
                let bulge = (1 - pow(x * 2 - 1, 2)) * (1 - pow(y * 2 - 1, 2)) * size * 0.15
                let q = centre + t1 * ((x - 0.5) * size) + t2 * ((y - 0.5) * size) + n * bulge
                let hh = 0.3 + 0.7 * min(1, simd_distance(q, p) / size)
                idx.append(m.add(q, simd_normalize(nn + n), uv(x, y) * 0.92 + 0.04, SIMD4(tint, 1), h: hh, phase: phase, root: p, amp: 0.35))
            } }
            for j in 0..<2 { for i in 0..<2 {
                let a = idx[j * 3 + i]
                m.quad(a, a + 1, a + 3, a + 4)
            } }
        }
    }

    // MARK: - Floating plants

    /// Floating plant rafts (frogbit rosettes with duckweed specks round them); 0 switches them off. Set before
    /// `build` (a preset can raise it for a jungle tank or lower it for a river).
    public var floaterCount = 12

    private func buildFloaters(medium: AquariumMedium, geo: String) {
        let count = Int((Float(floaterCount) * (density < 1 ? 0.6 : 1)).rounded())   // each raft is a draw call: fewer on the TV
        let span = comp.floaterSpan
        for i in 0..<count {
            var m = AQMesh(); m.withSway = true
            let leaves = Int(r.range(5, 9.99))
            let R = r.range(1.4, 2.4)   // frogbit leaves 1.5 to 3 cm (round 4d: they read from the side)
            let phase = r.unit()
            let root = SIMD3<Float>(0, -0.5, 0)
            // domed round leaves with a notch, glossy green on top
            for l in 0..<leaves {
                let a = Float(l) / Float(leaves) * 2 * Float.pi + r.gauss() * 0.2
                let lr = R * r.range(0.75, 1.05)
                let c = SIMD3<Float>(cos(a), 0, sin(a)) * lr * 0.85
                let g = SIMD3<Float>(0.19, 0.31, 0.09) * r.range(0.85, 1.15)   // olive, not lime (round 4)
                let ctr = m.add(c + SIMD3(0, 0.12, 0), SIMD3(0, 1, 0), SIMD2(0.5, 0.5), SIMD4(g * 1.1, 1), h: 0.2, phase: phase, root: root, amp: 0.05)
                let seg = 14
                for k in 0...seg {
                    let b = Float(k) / Float(seg) * 2 * Float.pi * 0.94 + a + 0.19
                    let q = c + SIMD3(cos(b), 0, sin(b)) * lr * 0.95
                    m.add(q, SIMD3(0, 1, 0), SIMD2(0.5 + cos(b) * 0.5, 0.5 + sin(b) * 0.5), SIMD4(g * 0.92, 1), h: 0.2, phase: phase, root: root, amp: 0.05)
                }
                for k in 0..<seg { m.tri(ctr, ctr + UInt32(k + 2), ctr + UInt32(k + 1)) }
            }
            // duckweed (round 4d): 15 to 40 specks of 2 to 4 mm fronds round the raft, flat on the water, some in
            // little chains, a lighter yellow-green than the frogbit
            let nDuck = Int(r.range(15, 40))
            for _ in 0..<nDuck {
                let a = r.range(0, 6.28), d = R * r.range(0.9, 2.6)
                let c = SIMD3<Float>(cos(a) * d, 0.05, sin(a) * d)
                let fr = r.range(0.1, 0.2)
                let g = SIMD3<Float>(0.30, 0.48, 0.14) * r.range(0.8, 1.1)
                let ctr = m.add(c, SIMD3(0, 1, 0), SIMD2(0.5, 0.5), SIMD4(g, 1), h: 0.2, phase: phase, root: root, amp: 0.05)
                for k in 0...6 {
                    let b = Float(k) / 6 * 2 * Float.pi
                    m.add(c + SIMD3(cos(b) * fr * 1.3, 0, sin(b) * fr), SIMD3(0, 1, 0), SIMD2(0.5, 0.5), SIMD4(g * 0.9, 1), h: 0.2, phase: phase, root: root, amp: 0.05)
                }
                for k in 0..<6 { m.tri(ctr, ctr + UInt32(k + 2), ctr + UInt32(k + 1)) }
            }
            // dangling roots: thin strips hanging 4 to 15 cm, swaying in the flow
            let nr = Int(r.range(6, 14))
            for _ in 0..<nr {
                let len = r.range(3, 10)
                let off = SIMD3<Float>(r.gauss() * 0.5, -0.1, r.gauss() * 0.5)
                let w: Float = r.range(0.012, 0.025)
                let col = SIMD4<Float>(0.36, 0.31, 0.22, 1) * r.range(0.8, 1.1)
                var rows = [UInt32]()
                let curl = SIMD3<Float>(r.gauss(), 0, r.gauss()) * 0.08
                for j in 0...6 {
                    let s = Float(j) / 6
                    let q = off + SIMD3(0, -s * len, 0) + curl * (s * s * len)
                    rows.append(m.add(q - SIMD3(w, 0, 0), SIMD3(0, 0, 1), SIMD2(0, s), col, h: s, phase: phase + Float(j) * 0.01, root: off, amp: 1.6))
                    m.add(q + SIMD3(w, 0, 0), SIMD3(0, 0, 1), SIMD2(1, s), col, h: s, phase: phase, root: off, amp: 1.6)
                }
                for j in 0..<6 { let a = rows[j], b = rows[j + 1]; m.quad(a, a + 1, b, b + 1) }
            }
            m.recomputeNormals()
            let g = m.geometry()
            // little transmission: a frogbit leaf is thick and waxy; from below it reads as a dark disc against the bright surface
            let mat = material(tex: nil, roughness: 0.3, trans: SIMD3(0.12, 0.05, 0.01), cut: 0, geo: geo, medium: medium)
            g.materials = [mat]
            let nd = SCNNode(geometry: g)
            nd.name = "plants.floater\(i)"
            nd.castsShadow = true
            nd.boundingBox = (min: SCNVector3(SIMD3<Float>(-25, -20, -25)), max: SCNVector3(SIMD3<Float>(25, 3, 25)))
            node.addChildNode(nd)
            let p0 = SIMD2<Float>(r.range(span.lowerBound, span.upperBound), r.range(-50, -6))
            floaters.append((nd, mat, p0, .zero, r.range(0, 6.28), r.gauss() * 0.05, R * 1.8))
            triangleCount += m.triangleCount
            drawCalls += 1
        }
        updateFloaters(time: 0)
    }

    // MARK: - Leaves that break off (round 4d)

    private var falling: [(node: SCNNode, start: SIMD3<Float>, period: Double, offset: Double, spin: Float)] = []

    /// One or two old stem leaves let go now and then: each breaks off near a plant top, flutters down through the
    /// water over about a minute, drifting with a slow sway and turning, lies on the substrate, then decays away
    /// (shrinks over a few seconds) before its next cycle. A pure function of time (deterministic, seekable).
    private func buildFallingLeaves(medium: AquariumMedium, geo: String) {
        let tops = stemObstacles.filter { $0.softness < 0.5 && $0.height > 15 }
        guard !tops.isEmpty else { return }
        for i in 0..<2 {
            var m = AQMesh(); m.withSway = true
            let c = SIMD3<Float>(0.30, 0.25, 0.10) * r.range(0.8, 1.1)
            leaf(&m, base: .zero, dir: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0), length: 2.6, width: 1.3, color: c, back: c * 0.8,
                 h: 0, phase: 0, root: .zero, amp: 0, oval: true)
            m.recomputeNormals()
            let g = m.geometry()
            g.materials = [material(tex: nil, roughness: 0.7, trans: SIMD3(0.3, 0.15, 0.02), cut: 0, geo: geo, medium: medium, detail: 0.6, thinLeaf: true)]
            let n = SCNNode(geometry: g)
            n.name = "plants.fallingLeaf\(i)"
            node.addChildNode(n)
            let o = tops[Int(r.unit() * Float(tops.count)) % tops.count]
            falling.append((n, o.base + SIMD3(r.gauss(), o.height * r.range(0.6, 0.9), r.gauss()), Double(r.range(150, 260)), Double(r.range(0, 200)), r.range(0.5, 1.5)))
            triangleCount += m.triangleCount
            drawCalls += 1
        }
    }

    private func updateFallingLeaves(time: TimeInterval) {
        for f in falling {
            let ph = (time + f.offset).truncatingRemainder(dividingBy: f.period)
            let fall = Float(min(ph, 60) / 60)
            var p = f.start
            let ground = sandHeight(p.x, p.z) + 0.15
            let drift = SIMD3<Float>(sin(Float(ph) * 0.4 + f.spin) * 3, 0, cos(Float(ph) * 0.31) * 1.5) * min(1, fall * 3)
            p = SIMD3(p.x + drift.x + fall * 6, simd_mix(f.start.y, ground, aqSmoothstep(0, 1, fall)), min(-3, p.z + drift.z))
            p.y = max(p.y, sandHeight(p.x, p.z) + 0.15)
            let flutter = (1 - fall) * sin(Float(ph) * 2.3 + f.spin * 4)
            f.node.simdPosition = p
            f.node.simdEulerAngles = SIMD3(flutter * 0.9 + fall * 0.1, Float(ph) * 0.35 * f.spin * (1 - fall * 0.95), flutter * 0.5)
            // decays away in its last seconds on the substrate, then breaks off afresh near a plant top
            let left = f.period - ph
            let k = Float(min(1, max(0, left / 6))) * Float(min(1, ph / 1.5))
            f.node.simdScale = SIMD3(repeating: max(0.001, k))
        }
    }

    private var floaterStart: [(SIMD2<Float>, Float)] = []

    /// The rosettes drift on the surface current, collect at the far end, nudge each other and the glass.
    /// Integrated in fixed steps from t = 0 (deterministic; a backwards seek re-simulates).
    private func updateFloaters(time: TimeInterval) {
        if floaterStart.isEmpty { floaterStart = floaters.map { ($0.p, $0.yaw) } }
        if time < floaterTime || floaterTime < 0 {
            for i in floaters.indices { floaters[i].p = floaterStart[i].0; floaters[i].yaw = floaterStart[i].1; floaters[i].v = .zero }
            floaterTime = 0
        }
        let dt = 1.0 / 30
        let span = comp.floaterSpan
        while floaterTime + dt <= time + 1e-9 {
            floaterTime += dt
            for i in floaters.indices {
                var f = floaters[i]
                let fl = flow.flow(at: SIMD3(f.p.x, tank.waterline - 0.5, f.p.y), time: floaterTime)
                var acc = (SIMD2(fl.x, fl.z) * 0.5 - f.v) * 0.6
                // keep to their end of the tank (the outflow pushes them there) and off the glass
                if f.p.x > span.upperBound { acc.x -= (f.p.x - span.upperBound) * 0.02 }
                if f.p.x < -tank.width / 2 + f.r { acc.x += 0.3 }
                if f.p.y > -f.r - 1 { acc.y -= 0.3 }
                if f.p.y < -tank.depth + f.r { acc.y += 0.3 }
                for j in floaters.indices where j != i {
                    let d = f.p - floaters[j].p
                    let l = simd_length(d)
                    let minD = f.r + floaters[j].r * 0.7
                    if l < minD && l > 1e-3 { acc += d / l * (minD - l) * 0.15 }
                }
                // slow wander so they never settle into a fixed pattern
                acc += SIMD2(sin(Float(floaterTime) * 0.05 + Float(i) * 1.7), cos(Float(floaterTime) * 0.043 + Float(i) * 2.3)) * 0.03
                f.v += acc * Float(dt)
                f.p += f.v * Float(dt)
                // hard walls (round 4d: a raft drifted through the side glass with the pulled-back framing in view)
                let wx = tank.width / 2 - f.r * 1.4, wz0 = -tank.depth + f.r * 1.4, wz1 = -f.r * 1.4
                if f.p.x < -wx { f.p.x = -wx; f.v.x = abs(f.v.x) * 0.2 }
                if f.p.x > wx { f.p.x = wx; f.v.x = -abs(f.v.x) * 0.2 }
                if f.p.y < wz0 { f.p.y = wz0; f.v.y = abs(f.v.y) * 0.2 }
                if f.p.y > wz1 { f.p.y = wz1; f.v.y = -abs(f.v.y) * 0.2 }
                f.yaw += (f.spin + f.v.x * 0.05) * Float(dt)
                floaters[i] = f
            }
        }
        for f in floaters {
            let bob = 0.04 * sin(Float(time) * 1.3 + f.yaw * 3)
            // the leaves lie ON the surface (their dome's rim at the water line), riding its small waves
            f.node.simdPosition = SIMD3(f.p.x, tank.waterline - 0.06 + bob, f.p.y)
            f.node.simdEulerAngles = SIMD3(0.02 * sin(Float(time) * 0.9 + f.r), f.yaw, 0.02 * cos(Float(time) * 1.1 + f.r))
            f.mat.setValue(NSValue(scnVector3: SCNVector3(f.node.simdPosition)), forKey: "aq_offset")
        }
    }
}

extension Array {
    /// Fisher-Yates with the seeded generator (deterministic).
    func shuffledDeterministic(_ r: inout AquariumRandom) -> [Element] {
        var a = self
        if a.count < 2 { return a }
        for i in stride(from: a.count - 1, to: 0, by: -1) { a.swapAt(i, Int(r.unit() * Float(i + 1)) % (i + 1)) }
        return a
    }
}

extension SIMD3 where Scalar == Float {
    var normalizedSafe: SIMD3<Float> { simd_length(self) > 1e-6 ? simd_normalize(self) : SIMD3(0, 1, 0) }
}
