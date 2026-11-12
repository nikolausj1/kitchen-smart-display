import Foundation
import SceneKit
import simd

/// The living decor: sea anemones, feather-duster tube worms and urchins on the rockwork, and a starfish
/// creeping over the front glass. Not a freshwater tank any more, on purpose: they make it alive.
///
/// - Anemones (bubble-tip style): a fleshy column, an oral disc and 40 to 70 tapered tentacles with a bulb
///   and a pale tip, each swaying on its own in the flow at the anemone. A disturbance (the sleeve's splash,
///   its landing) or a body close by makes them pull in partway within half a second, column squat and
///   tentacles short and curled to the middle; they reopen over eight to twelve seconds.
/// - Feather dusters: a papery tube out of a crevice and a banded double fan of feathery radioles. They snap
///   shut into the tube in a tenth of a second, stay in for a few seconds and unfurl over about five.
/// - Urchins: a dark test and long spines that wave slowly and turn toward a disturbance.
/// - In some layouts a starfish, 8 to 10 cm, lying draped over a flattish stone face low down, an arm tip
///   lifting now and then.
///
/// Each creature is its own small node (a few draw calls in all) with a geometry shader that does the sway
/// and the retraction from one or two uniforms; the CPU only integrates each creature's state in fixed steps
/// (deterministic: disturbances are replayed after a backwards seek). Placement is seeded per layout from
/// the rock surfaces, never in a landing spot's sleeve, in front of a cover or in the cave mouth.
public final class AquariumReef {
    public let node = SCNNode()
    public private(set) var triangleCount = 0
    public private(set) var drawCalls = 0
    /// Fraction of the creatures to build (TV preset: fewer).
    public var density: Float = 1
    /// The starfish is off: none of the attempts read as a real animal yet (see the design doc).
    public static var starfishEnabled = false
    /// What the fish should steer round (anemones and urchins are firm, worms soft).
    public private(set) var obstacles: [AquariumStemObstacle] = []

    enum Kind { case anemone, worm, urchin, starfish }

    final class Creature {
        let kind: Kind
        let node: SCNNode
        let material: SCNMaterial
        let centre: SIMD3<Float>
        let up: SIMD3<Float>
        let latency: Float
        let size: Float
        var r: Float = 0
        var memory: Float = 0
        var hold: Float = 0
        var toward = SIMD3<Float>.zero
        let holdDur: Float, openDur: Float
        let phase: Float
        // starfish
        var path: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>) = (.zero, .zero, .zero, .zero)
        init(kind: Kind, node: SCNNode, material: SCNMaterial, centre: SIMD3<Float>, up: SIMD3<Float>, size: Float, rng: inout AquariumRandom) {
            self.kind = kind; self.node = node; self.material = material; self.centre = centre; self.up = up; self.size = size
            latency = rng.range(0.03, 0.28)
            holdDur = rng.range(2.5, 5.5)
            openDur = rng.range(4.0, 6.5)
            phase = rng.unit()
        }
    }

    private(set) var creatures: [Creature] = []
    private weak var scape: AquariumScape?
    private let comp: AquariumComposition
    private let tank: AquariumTankSpec
    private let flow: AquariumFilterFlow
    private var rng: AquariumRandom
    private let sandHeight: (Float, Float) -> Float
    private var simTime: Double = -1
    private var stateAtZero: [(Float, Float, Float)] = []

    init(scape: AquariumScape, composition: AquariumComposition, tank: AquariumTankSpec, flow: AquariumFilterFlow,
         random: AquariumRandom, sandHeight: @escaping (Float, Float) -> Float) {
        self.scape = scape
        comp = composition
        self.tank = tank
        self.flow = flow
        rng = random
        self.sandHeight = sandHeight
        node.name = "reef"
    }

    // MARK: - Placement

    private func usable(_ p: SIMD3<Float>, clear: Float) -> Bool {
        guard let sc = scape else { return false }
        if sc.inFrontOfSleeve(p, margin: clear) { return false }
        if sc.cave.width > 0 && simd_distance(SIMD2(p.x, p.z), SIMD2(sc.cave.mouth.x, sc.cave.mouth.z)) < sc.cave.width * 0.5 + clear + 4 { return false }
        if p.z > -3 || p.z < -50 || abs(p.x) > 68 || p.y > tank.waterline - 12 { return false }
        return true
    }

    func build(medium: AquariumMedium) {
        guard let sc = scape else { return }
        let t0 = Date()
        var anchors = sc.rockAnchors
        // shuffle (seeded) so picks spread over the stones
        for i in stride(from: anchors.count - 1, to: 0, by: -1) { anchors.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
        var taken: [(SIMD3<Float>, Float)] = []
        func free(_ p: SIMD3<Float>, _ r: Float) -> Bool { !taken.contains { simd_distance($0.0, p) < $0.1 + r } }
        // open water around the spot (no stone right over it)
        func open(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ d: Float) -> Bool { sc.exactDistance(to: p + n * d) > d * 0.7 }

        // how enclosed a spot is: rock on how many sides of a ring just above it (a crevice holds a foot)
        func enclosure(_ p: SIMD3<Float>, _ n: SIMD3<Float>) -> Int {
            let t1 = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
            let t2 = simd_cross(n, t1)
            var c = 0
            for i in 0..<10 {
                let a = Float(i) / 10 * 2 * .pi
                if sc.exactDistance(to: p + n * 1.5 + (t1 * cos(a) + t2 * sin(a)) * 4.5) < 1.5 { c += 1 }
            }
            return c
        }
        let nAnem = max(0, Int((4 * density).rounded()))
        var placed = 0
        // seats: low to mid height, facing up and forward, with rock on two to six sides (a gap, a stone's edge)
        var seats: [(p: SIMD3<Float>, n: SIMD3<Float>, score: Float)] = []
        for a in anchors {
            let n = simd_normalize(a.n)
            let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
            guard n.y > 0.25, n.z > -0.3, hgt < 26, usable(a.p, clear: 12), open(a.p, n, 5) else { continue }
            let e = enclosure(a.p, n)
            guard e >= 2 && e <= 7 else { continue }
            seats.append((a.p, n, Float(e) + rng.unit() * 2))
            if seats.count > 60 { break }
        }
        seats.sort { $0.score > $1.score }
        for st in seats where placed < nAnem {
            guard free(st.p, 15) else { continue }
            let big = placed % 2 == 0
            let sz: Float = big ? rng.range(1.15, 1.35) : rng.range(0.85, 1.05)
            // the foot sinks into the gap; the mop opens up and a little toward the light and the room
            addAnemone(at: st.p - st.n * 1.2, up: simd_normalize(st.n * 0.2 + SIMD3(0, 0.9, 0.15)), scale: sz, palette: placed, medium: medium)
            taken.append((st.p, 13 * sz))
            placed += 1
        }
        // feather dusters: out of crevices low on the stones, facing out and up, in twos and threes
        let nWormSites = max(0, Int((3 * density).rounded()))
        var sites = 0
        for a in anchors where sites < nWormSites {
            let n = simd_normalize(a.n)
            let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
            guard n.z > 0.15, n.y > -0.1, n.y < 0.75, hgt < 18, usable(a.p, clear: 8), free(a.p, 10), open(a.p, n, 5) else { continue }
            let k = rng.unit() < 0.5 ? 2 : 3
            var made = 0
            for b in anchors where made < k && simd_distance(b.p, a.p) < 6 {
                let nb = simd_normalize(b.n)
                guard nb.z > 0.0, nb.y > -0.2, usable(b.p, clear: 6), !taken.contains(where: { simd_distance($0.0, b.p) < 3.2 }) else { continue }
                let dir = simd_normalize(nb * 0.55 + SIMD3(0, 0.6, 0.25) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 0.12)
                addWorm(at: b.p - nb * 0.3, up: dir, scale: rng.range(0.8, 1.2), palette: sites, medium: medium)
                taken.append((b.p, 3)); made += 1
            }
            if made > 0 { sites += 1; taken.append((a.p, 9)) }
        }
        // urchins: a stone's foot, on the sand, or a low ledge
        let nUrch = max(0, Int((2 * density).rounded()))
        var u = 0
        for a in anchors where u < nUrch {
            let n = simd_normalize(a.n)
            let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
            guard n.y > 0.55, hgt < 14, usable(a.p, clear: 9), free(a.p, 12), open(a.p, n, 6) else { continue }
            addUrchin(at: a.p + n * 1.2, up: n, scale: rng.range(0.9, 1.15), medium: medium)
            taken.append((a.p, 10)); u += 1
        }
        // a starfish in some layouts, lying on a flattish stone face low down
        // (cut by default after review: draped on a stone it read as a crumpled flake; on the glass, as a toy)
        if AquariumReef.starfishEnabled && density > 0.3 && rng.unit() < 0.6 {
            for a in anchors {
                let n = simd_normalize(a.n)
                let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
                guard n.y > 0.7, hgt > 1.5, hgt < 22, usable(a.p, clear: 6), free(a.p, 8), open(a.p, n, 3), a.p.z > -44 else { continue }
                addStarfish(at: a.p, up: n, medium: medium)
                taken.append((a.p, 7))
                break
            }
        }
        for c in creatures {
            c.node.enumerateHierarchy { n, _ in n.castsShadow = c.kind != .starfish }
        }
        stateAtZero = creatures.map { ($0.r, $0.memory, $0.hold) }
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil {
            for c in creatures {
                // where it sits on the 16:9 frame (fractions, y down), for look-development crops (--zoom)
                let dz = 350 - c.centre.z * tank.apparentDepthScale
                let u = 0.5 + 0.5 * c.centre.x / 72 * 350 / dz, v = 0.5 - 0.5 * (c.centre.y - 40.5) / 40.5 * 350 / dz
                print(String(format: "reef: %@ at (%.1f, %.1f, %.1f) frame %.3f,%.3f", "\(c.kind)", c.centre.x, c.centre.y, c.centre.z, u, v))
            }
        }
        print(String(format: "Aquarium: reef built in %.2f s (%d anemones, %d worms, %d urchins, %d starfish; %d tris)",
                     Date().timeIntervalSince(t0), creatures.filter { $0.kind == .anemone }.count, creatures.filter { $0.kind == .worm }.count,
                     creatures.filter { $0.kind == .urchin }.count, creatures.filter { $0.kind == .starfish }.count, triangleCount))
    }

    private func frame(_ up: SIMD3<Float>, spin: Float) -> simd_quatf {
        let q = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(up))
        return q * simd_quatf(angle: spin, axis: SIMD3(0, 1, 0))
    }

    private func attach(_ m: AQMesh, kind: Kind, at p: SIMD3<Float>, up: SIMD3<Float>, size: Float, trans: SIMD3<Float>, rough: Float,
                        feather: Float, glow: Float, medium: AquariumMedium) -> Creature {
        let g = m.geometry()
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.isDoubleSided = true
        mat.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        mat.roughness.contents = NSNumber(value: rough)
        mat.metalness.contents = NSNumber(value: 0)
        medium.apply(to: mat, fragment: AQPlantShaders.fragment, extra: [.geometry: AQReefShaders.geometry, .surface: AQReefShaders.surface])
        mat.setValue(NSValue(scnVector3: SCNVector3(trans)), forKey: "aq_trans")
        mat.setValue(NSNumber(value: feather), forKey: "aq_feather")
        mat.setValue(NSNumber(value: glow), forKey: "aq_glow")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_state")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_flowL")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 1)), forKey: "aq_mouth")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_toward")
        mat.setValue(NSNumber(value: Float(kind == .anemone ? 0 : (kind == .worm ? 1 : (kind == .urchin ? 2 : 3)))), forKey: "aq_kind")
        g.materials = [mat]
        let n = SCNNode(geometry: g)
        n.name = "reef.\(kind)"
        n.simdPosition = p
        n.simdOrientation = frame(up, spin: rng.range(0, 6.28))
        let ext = size * 18
        n.boundingBox = (min: SCNVector3(SIMD3<Float>(-ext, -ext, -ext)), max: SCNVector3(SIMD3<Float>(ext, ext, ext)))
        node.addChildNode(n)
        triangleCount += m.triangleCount
        drawCalls += 1
        let c = Creature(kind: kind, node: n, material: mat, centre: p, up: up, size: size, rng: &rng)
        creatures.append(c)
        return c
    }

    // MARK: - Anemone

    /// Attribute use (AQReefShaders): texcoord0 (glow, along), texcoord1 (h along a tentacle, phase),
    /// texcoord2 (tentacle root x, z), texcoord3 (sway amplitude, root y). Column vertices: h = 0, amp = 0,
    /// texcoord3.y = height fraction on the column.
    ///
    /// A bubble tip as it looks in a home tank: a dense mop of 150 to 240 slender, soft tentacles that overlap
    /// and drape outward over a short column whose foot sits in a crevice; each tentacle swells into a bulb
    /// below a pale tip; muted olive, brown or dusty rose, tips pinkish or green, mottled from one tentacle to
    /// the next. Subsurface glow when backlit (plant fragment translucency), a wet sheen (low roughness).
    private func addAnemone(at p: SIMD3<Float>, up: SIMD3<Float>, scale s: Float, palette: Int, medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        let palettes: [(body: SIMD3<Float>, base: SIMD3<Float>, bulb: SIMD3<Float>, tip: SIMD3<Float>)] = [
            (SIMD3(0.30, 0.24, 0.14), SIMD3(0.27, 0.27, 0.12), SIMD3(0.36, 0.35, 0.15), SIMD3(0.72, 0.46, 0.48)),   // olive, pink tips
            (SIMD3(0.40, 0.22, 0.18), SIMD3(0.48, 0.25, 0.24), SIMD3(0.60, 0.33, 0.31), SIMD3(0.82, 0.66, 0.62)),   // dusty rose
            (SIMD3(0.30, 0.20, 0.12), SIMD3(0.33, 0.23, 0.12), SIMD3(0.42, 0.31, 0.15), SIMD3(0.50, 0.70, 0.38)),   // brown, green tips
            (SIMD3(0.36, 0.20, 0.14), SIMD3(0.42, 0.24, 0.16), SIMD3(0.55, 0.30, 0.18), SIMD3(0.80, 0.55, 0.40))    // rust
        ]
        var pal = palettes[(palette + Int(rng.next() % 3)) % palettes.count]
        pal.base *= 0.82; pal.bulb *= 0.82; pal.tip *= 0.9
        let Rc: Float = 1.3 * s, Hc: Float = 1.8 * s, Rd: Float = 3.0 * s
        // column: a short stub flaring into the disc (mostly hidden under the tentacles and in the crevice)
        let segs = 14, rings = 4
        var colRows = [UInt32]()
        for j in 0...rings {
            let f = Float(j) / Float(rings)
            let rad = Rc * (1 + 0.06 * sin(f * 9)) + (Rd - Rc) * pow(f, 2.5)
            colRows.append(UInt32(m.vertexCount))
            for i in 0...segs {
                let a = Float(i) / Float(segs) * 2 * .pi
                let wob = 1 + 0.07 * sin(a * 5 + f * 3)
                // sunk: the rim sits under the tentacle roots, the rest down in the crevice
                let q = SIMD3<Float>(cos(a) * rad * wob, Hc * f - 2.6 * s, sin(a) * rad * wob)
                let c = pal.body * (0.45 + 0.4 * f) * (0.9 + 0.1 * sin(a * 11 + f * 5))
                m.add(q, simd_normalize(SIMD3(cos(a), 0.3, sin(a))), SIMD2(0, f), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
            }
        }
        for j in 0..<rings { for i in 0..<segs {
            let a = colRows[j] + UInt32(i), b = colRows[j + 1] + UInt32(i)
            m.quad(a, a + 1, b, b + 1)
        } }
        let ctr = m.add(SIMD3(0, Hc - 2.9 * s, 0), SIMD3(0, 1, 0), SIMD2(0, 1), SIMD4(pal.body * 1.1, 1), h: 0, phase: 0, root: SIMD3(0, 1, 0), amp: 0)
        for i in 0..<segs { m.tri(ctr, colRows[rings] + UInt32(i + 1), colRows[rings] + UInt32(i)) }
        // the mop
        let nt = Int(rng.range(200, 280) * max(0.45, min(1, density)))
        for t in 0..<nt {
            let rn = sqrt(rng.range(0.03, 1))                 // even over the disc
            let a = Float(t) * 2.39996 + rng.gauss() * 0.2
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            let root = SIMD3<Float>(cos(a) * Rd * rn * 0.95, Hc - 2.6 * s - rn * rn * 0.4 * s, sin(a) * Rd * rn * 0.95)
            let L = s * rng.range(3.6, 6.2) * (0.8 + 0.35 * rn)
            // inner ones stand up, outer ones lean out and drape over the edge
            let th0 = 0.1 + 0.8 * rn + rng.gauss() * 0.15
            let droop = rng.range(0.2, 0.9) * (0.3 + rn)
            let side = simd_normalize(simd_cross(out, SIMD3(0, 1, 0)))
            let wav = rng.range(0.0, 0.35), wk = rng.range(1.0, 2.5), wp = rng.range(0, 6.28)
            let ph = rng.unit()
            let tint = SIMD3<Float>(rng.range(0.85, 1.12), rng.range(0.88, 1.1), rng.range(0.85, 1.12)) * rng.range(0.85, 1.1)
            let bulbAt = rng.range(0.62, 0.74), bulbR = rng.range(0.15, 0.22)
            let nRing = 12, sides = 6
            var rowsT = [UInt32]()
            var pos = root, prev = root
            var sdT = simd_normalize(simd_cross(out, SIMD3(0, 1, 0)) + SIMD3(0.001, 0.002, 0))
            for i in 0...nRing {
                let h = Float(i) / Float(nRing)
                let th = th0 + droop * pow(h, 1.4)
                let dir = simd_normalize(out * sin(th) + SIMD3(0, cos(th), 0) + side * sin(h * wk * .pi + wp) * wav)
                if i > 0 { prev = pos; pos += dir * (L / Float(nRing)) }
                // slender stalk, a soft swelling, then a narrow nipple to a rounded tip
                let bulb = exp(-pow((h - bulbAt) / 0.15, 2))
                var rad = s * (0.13 - 0.03 * h + bulbR * bulb)
                rad *= 1 - 0.26 * aqSmoothstep(bulbAt + 0.1, bulbAt + 0.26, h)
                if i == nRing { rad *= 0.92 }
                var col = simd_mix(pal.base, pal.bulb, SIMD3(repeating: bulb))
                col = simd_mix(col, pal.tip, SIMD3(repeating: aqSmoothstep(bulbAt + 0.06, 0.97, h)))
                col *= tint * (0.62 + 0.38 * aqSmoothstep(0, 0.35, h)) * (0.94 + 0.06 * sin(h * 17 + ph * 9))
                let glow = aqSmoothstep(bulbAt + 0.12, 1, h) * 0.5 + bulb * 0.08
                // parallel transport (no twist, so no pinched quads)
                sdT = simd_normalize(sdT - dir * simd_dot(sdT, dir))
                let sd = sdT
                let bn = simd_cross(dir, sd)
                rowsT.append(UInt32(m.vertexCount))
                for k in 0..<sides {
                    let ak = Float(k) / Float(sides) * 2 * .pi
                    let nn = sd * cos(ak) + bn * sin(ak)
                    // faint lengthwise stripes
                    m.add(pos + nn * rad, nn, SIMD2(glow, h), SIMD4(col * (0.93 + 0.07 * cos(ak * 3)), 1), h: max(0.001, h), phase: ph, root: root, amp: L * 0.2)
                }
            }
            for i in 0..<nRing { for k in 0..<sides {
                let a0 = rowsT[i] + UInt32(k), a1 = rowsT[i] + UInt32((k + 1) % sides)
                let b0 = rowsT[i + 1] + UInt32(k), b1 = rowsT[i + 1] + UInt32((k + 1) % sides)
                m.quad(a0, a1, b0, b1)
            } }
            // a rounded cap on the tip
            let tipDir = simd_normalize(pos - prev + SIMD3(0, 1e-5, 0))
            let cap = m.add(pos + tipDir * s * 0.12, tipDir, SIMD2(0.5, 1), SIMD4(pal.tip * tint, 1), h: 1, phase: ph, root: root, amp: L * 0.2)
            for k in 0..<sides { m.tri(rowsT[nRing] + UInt32(k), rowsT[nRing] + UInt32((k + 1) % sides), cap) }
        }
        _ = attach(m, kind: .anemone, at: p, up: up, size: s, trans: SIMD3(0.40, 0.28, 0.14), rough: 0.42, feather: 0, glow: 0.22, medium: medium)
        obstacles.append(AquariumStemObstacle(base: p, height: Hc + 5 * s, radius: Rd + 3.5 * s, softness: 0.25))
    }

    // MARK: - Feather duster

    private func addWorm(at p: SIMD3<Float>, up: SIMD3<Float>, scale s: Float, palette: Int, medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        let bands: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(0.42, 0.13, 0.14), SIMD3(0.80, 0.74, 0.66)),   // maroon and cream
            (SIMD3(0.55, 0.32, 0.14), SIMD3(0.82, 0.76, 0.62)),   // tan and cream
            (SIMD3(0.32, 0.14, 0.28), SIMD3(0.78, 0.72, 0.76))    // plum and white
        ]
        let (c1, c2) = bands[palette % bands.count]
        // only a short collar of tube shows out of the crevice; the crown is much wider than it
        let tubeL = s * rng.range(2.0, 3.6), tubeR = s * 0.42
        // tube: a slightly bent papery cylinder with growth rings
        let bendDir = simd_normalize(SIMD3(rng.gauss(), 0, rng.gauss()) + SIMD3(0.001, 0, 0))
        var tubeTop = SIMD3<Float>(0, tubeL, 0)
        var rings = [UInt32]()
        let nr = 10, sides = 8
        for j in 0...nr {
            let f = Float(j) / Float(nr)
            let c = SIMD3<Float>(0, tubeL * f, 0) + bendDir * (f * f * tubeL * 0.18)
            if j == nr { tubeTop = c }
            let ringy = 1 + 0.06 * sin(f * 37)
            rings.append(UInt32(m.vertexCount))
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * .pi
                let nn = SIMD3<Float>(cos(a), 0, sin(a))
                let col = SIMD3<Float>(0.15, 0.12, 0.09) * (0.85 + 0.15 * sin(f * 37 + Float(k) * 1.3)) * (0.55 + 0.45 * f)
                m.add(c + nn * tubeR * ringy * (1 + 0.15 * (1 - f)), nn, SIMD2(0.5, f), SIMD4(col, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
            }
        }
        for j in 0..<nr { for k in 0..<sides {
            let a = rings[j] + UInt32(k), b = rings[j + 1] + UInt32(k)
            m.quad(a, a + 1, b, b + 1)
        } }
        let bottom = m.add(.zero, SIMD3(0, -1, 0), SIMD2(0.5, 0), SIMD4(0.1, 0.08, 0.06, 1), h: 0, phase: 0, root: .zero, amp: 0)
        for k in 0..<sides { m.tri(rings[0] + UInt32(k + 1), rings[0] + UInt32(k), bottom) }
        // crown: two half fans of radioles, a funnel opening ~60 degrees, banded, feathery (cut in the surface shader)
        let nRad = Int(rng.range(36, 48))
        let Lr = s * rng.range(4.0, 5.4)
        let ph = rng.unit()
        for i in 0..<nRad {
            let half = i % 2
            let a = (Float(i / 2) / Float(nRad / 2)) * .pi * 0.92 + Float(half) * .pi + rng.gauss() * 0.04
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            let open = rng.range(0.55, 0.75)
            let root = tubeTop + out * tubeR * 0.7
            var rows = [UInt32]()
            let n = 7
            for j in 0...n {
                let h = Float(j) / Float(n)
                let ang = open * (0.8 + 0.6 * h * h)        // a funnel, curling outward toward the tip
                let q = root + (out * sin(ang) + SIMD3(0, cos(ang), 0)) * (Lr * h)
                let tdir = simd_normalize(out * sin(ang) + SIMD3(0, cos(ang), 0))
                let side = simd_normalize(simd_cross(tdir, out))
                let w = s * 0.46 * (1 - 0.45 * h)
                let band = 0.5 + 0.5 * sin(h * 22 + Float(i) * 0.3)
                let col = simd_mix(c1, c2, SIMD3(repeating: aqSmoothstep(0.35, 0.65, band))) * rng.range(0.9, 1.05)
                let nrm = simd_normalize(simd_cross(side, tdir))
                rows.append(m.add(q - side * w * 0.5, nrm, SIMD2(0, h * 18), SIMD4(col, 1), h: max(0.001, h), phase: ph + Float(i) * 0.013, root: root, amp: Lr * 0.12))
                m.add(q + side * w * 0.5, nrm, SIMD2(1, h * 18), SIMD4(col, 1), h: max(0.001, h), phase: ph + Float(i) * 0.013, root: root, amp: Lr * 0.12)
            }
            for j in 0..<n { let a0 = rows[j], b0 = rows[j + 1]; m.quad(a0, a0 + 1, b0, b0 + 1) }
        }
        let c = attach(m, kind: .worm, at: p, up: up, size: s, trans: SIMD3(0.55, 0.42, 0.10), rough: 0.45, feather: 1, glow: 0, medium: medium)
        // the shader folds the crown into the tube mouth: hand it over (local)
        c.material.setValue(NSValue(scnVector4: SCNVector4(tubeTop.x, tubeTop.y, tubeTop.z, Lr)), forKey: "aq_mouth")
        obstacles.append(AquariumStemObstacle(base: p, height: tubeL + Lr, radius: Lr * 0.8, softness: 0.3))
    }

    // MARK: - Urchin

    private func addUrchin(at p: SIMD3<Float>, up: SIMD3<Float>, scale s: Float, medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        let R = 2.3 * s
        let ico = AquariumScape.icosphere(2)
        let base = UInt32(m.vertexCount)
        for v in ico.v {
            let q = SIMD3<Float>(v.x * R, max(v.y, -0.55) * R * 0.75 + R * 0.4, v.z * R)
            m.add(q, v, SIMD2(0, 0), SIMD4(SIMD3<Float>(0.13, 0.05, 0.12) * (0.9 + 0.2 * v.y), 1), h: 0, phase: 0, root: SIMD3(0, 0.5, 0), amp: 0)
        }
        for i in stride(from: 0, to: ico.f.count, by: 3) { m.tri(base + ico.f[i], base + ico.f[i + 1], base + ico.f[i + 2]) }
        // spines from the upper body, long and fine, a few short ones
        let ns = Int(130 * max(0.5, density))
        for i in 0..<ns {
            // golden-spiral directions over the upper 80 percent
            let f = (Float(i) + 0.5) / Float(ns)
            let y = 1 - f * 1.35
            let rr = sqrt(max(0, 1 - y * y))
            let a = Float(i) * 2.39996
            let d = simd_normalize(SIMD3(cos(a) * rr, y, sin(a) * rr))
            let root = SIMD3<Float>(d.x * R * 0.95, max(d.y, -0.55) * R * 0.75 * 0.95 + R * 0.4, d.z * R * 0.95)
            let L = s * rng.range(3.5, 6.5) * (rng.unit() < 0.2 ? 0.45 : 1)
            let side = simd_normalize(simd_cross(d, SIMD3(0.2, 0.9, 0.3)))
            let bin = simd_cross(d, side)
            let w: Float = 0.11 * s
            let ph = rng.unit()
            let col = SIMD4<Float>(0.16, 0.07, 0.15, 1)
            let i0 = m.add(root + side * w, side, SIMD2(0, 0), col, h: 0.001, phase: ph, root: root, amp: L * 0.5)
            m.add(root + bin * w, bin, SIMD2(0, 0), col, h: 0.001, phase: ph, root: root, amp: L * 0.5)
            m.add(root - side * w, -side, SIMD2(0, 0), col, h: 0.001, phase: ph, root: root, amp: L * 0.5)
            m.add(root - bin * w, -bin, SIMD2(0, 0), col, h: 0.001, phase: ph, root: root, amp: L * 0.5)
            let tip = m.add(root + d * L, d, SIMD2(0.2, 1), SIMD4(0.32, 0.18, 0.28, 1), h: 1, phase: ph, root: root, amp: L * 0.5)
            for k in UInt32(0)..<4 { m.tri(i0 + k, i0 + (k + 1) % 4, tip) }
        }
        _ = attach(m, kind: .urchin, at: p, up: up, size: s, trans: SIMD3(0.05, 0.02, 0.0), rough: 0.4, feather: 0, glow: 0, medium: medium)
        obstacles.append(AquariumStemObstacle(base: p, height: R * 2 + 4 * s, radius: R + 4.5 * s, softness: 0))
    }

    // MARK: - Starfish (low on a stone)

    /// A real-sized starfish (8 to 10 cm across) lying on a flattish stone face low down: five slightly unequal
    /// arms, each with a bend of its own, a domed central disc, the upper skin covered in tubercles over a
    /// darker net, muted colour. The body is draped onto the stone (each vertex dropped along the stone's normal
    /// to the surface), so the arms follow it. Not in every layout.
    private func addStarfish(at p: SIMD3<Float>, up n: SIMD3<Float>, medium: AquariumMedium) {
        guard let sc = scape else { return }
        var m = AQMesh(); m.withSway = true
        let s = rng.range(0.9, 1.05)
        let pal = [SIMD3<Float>(0.58, 0.34, 0.20), SIMD3<Float>(0.52, 0.26, 0.20), SIMD3<Float>(0.55, 0.42, 0.26)][Int(rng.next() % 3)]
        let spin = rng.range(0, 6.28)
        let q = frame(n, spin: spin)
        let Rc: Float = 1.3 * s
        var verts: [(SIMD3<Float>, Float, Float)] = []   // local position, h along the arm, phase
        func addSkin(_ lp: SIMD3<Float>, _ nrm: SIMD3<Float>, top: Float, h: Float, ph: Float) -> UInt32 {
            // tubercles on top, a darker net between them, pale underside
            let k = AQNoise3.value(SIMD3(lp.x * 3.1, 0.7, lp.z * 3.1), seed: 77)
            let knob = aqSmoothstep(0.58, 0.8, k) * top
            let net = aqSmoothstep(0.45, 0.25, AQNoise3.value(SIMD3(lp.x * 1.4, 2.3, lp.z * 1.4), seed: 78))
            var c = pal * (0.8 + 0.25 * AQNoise3.value(SIMD3(lp.x * 0.6, 5, lp.z * 0.6), seed: 79))
            c = simd_mix(c, c * 0.55, SIMD3(repeating: net * 0.5 * top))
            c = simd_mix(c, SIMD3(0.80, 0.68, 0.52), SIMD3(repeating: knob * 0.55))
            c = simd_mix(SIMD3(0.70, 0.60, 0.48), c, SIMD3(repeating: top))
            let pp = lp + nrm * (knob * 0.12 * s)
            verts.append((pp, h, ph))
            return m.add(pp, nrm, SIMD2(0, h), SIMD4(c, 1), h: max(0.001, h), phase: ph, root: .zero, amp: 1)
        }
        let a0 = rng.range(0, 6.28)
        for k in 0..<5 {
            let ak = a0 + Float(k) * 2 * .pi / 5 + rng.gauss() * 0.06
            let len = s * 4.6 * rng.range(0.84, 1.08)
            let bend = rng.gauss() * 0.28, bend2 = rng.gauss() * 0.15
            let ph = rng.unit()
            let nl = 22, na = 12
            var rows = [UInt32]()
            for i in 0...nl {
                let t = Float(i) / Float(nl)
                let ang = ak + bend * t * t + bend2 * sin(t * 3.0)
                let dirA = SIMD3<Float>(cos(ang), 0, sin(ang))
                let sideA = SIMD3<Float>(-sin(ang), 0, cos(ang))
                let c = dirA * (Rc * 0.6 + (len - Rc * 0.6) * t)
                let w = s * (0.95 * (1 - 0.72 * t) + 0.1) * (t > 0.96 ? 0.6 : 1)
                let hgt = s * (0.75 * (1 - 0.55 * t) + 0.08)
                rows.append(UInt32(m.vertexCount))
                for j in 0...na {
                    let b = Float(j) / Float(na) * .pi          // 0 .. pi over the top
                    let lp = c + sideA * (cos(b) * w) + SIMD3(0, sin(b) * hgt, 0)
                    let nrm = simd_normalize(sideA * cos(b) / max(w, 0.01) + SIMD3(0, sin(b) / max(hgt, 0.01), 0))
                    _ = addSkin(lp, nrm, top: min(1, sin(b) * 1.6), h: t, ph: ph)
                }
            }
            for i in 0..<nl { for j in 0..<na {
                let a = rows[i] + UInt32(j), b = rows[i + 1] + UInt32(j)
                m.quad(a, a + 1, b, b + 1)
            } }
        }
        // the central disc: a dome over the arm roots
        let nr = 6, nseg = 30
        var drows = [UInt32]()
        for i in 0...nr {
            let r = Float(i) / Float(nr)
            drows.append(UInt32(m.vertexCount))
            for j in 0...nseg {
                let a = Float(j) / Float(nseg) * 2 * .pi
                let lp = SIMD3<Float>(cos(a) * Rc * 1.15 * r, s * 0.95 * sqrt(max(0, 1 - r * r)) + 0.05, sin(a) * Rc * 1.15 * r)
                _ = addSkin(lp, simd_normalize(SIMD3(cos(a) * r, 1.2, sin(a) * r)), top: 1, h: 0, ph: 0)
            }
        }
        for i in 0..<nr { for j in 0..<nseg {
            let a = drows[i] + UInt32(j), b = drows[i + 1] + UInt32(j)
            m.quad(a, a + 1, b, b + 1)
        } }
        // drape on the stone: drop every vertex along -n to the surface under it
        var cache: [SIMD2<Int32>: Float] = [:]
        for vi in 0..<m.pos.count {
            let lp = m.pos[vi]
            let key = SIMD2<Int32>(Int32((lp.x * 4).rounded()), Int32((lp.z * 4).rounded()))
            var drop: Float
            if let d = cache[key] { drop = d } else {
                var y: Float = 3
                for _ in 0..<40 {
                    let d = sc.exactDistance(to: p + q.act(SIMD3(lp.x, y, lp.z)))
                    if d < 0.04 { break }
                    y -= max(0.04, d)
                    if y < -4 { break }
                }
                drop = max(-4, y)
                cache[key] = drop
            }
            m.pos[vi].y += drop - 0.05
        }
        m.recomputeNormals()
        _ = attach(m, kind: .starfish, at: p, up: n, size: s, trans: SIMD3(0.06, 0.04, 0.01), rough: 0.6, feather: 0, glow: 0, medium: medium)
        creatures.last?.node.simdOrientation = q
    }

    // MARK: - Update

    /// Advance every creature to `context.time`: reactions to disturbances and nearby pushers, sway in the
    /// local flow, the starfish's creep. Fixed 1/30 s steps; a backwards seek replays from t = 0.
    func update(context: AquariumContext, pushers: [AquariumPlantPusher]) {
        let time = context.time
        if simTime < 0 || time < simTime - 1e-6 {
            simTime = 0
            for (c, s0) in zip(creatures, stateAtZero) { c.r = s0.0; c.memory = s0.1; c.hold = s0.2; c.toward = .zero }
        }
        let h: Float = 1.0 / 30
        while simTime + Double(h) <= time + 1e-9 {
            simTime += Double(h)
            step(h, at: simTime, disturbances: context.disturbances, pushers: pushers)
        }
        let t = Float(time)
        for c in creatures {
            let fl = flow.flow(at: c.centre + c.up * 4, time: time)
            let lf = c.node.simdOrientation.inverse.act(fl)
            c.material.setValue(NSValue(scnVector4: SCNVector4(lf.x, lf.y, lf.z, 0)), forKey: "aq_flowL")
            let lt = c.node.simdOrientation.inverse.act(c.toward)
            c.material.setValue(NSValue(scnVector4: SCNVector4(c.r, t, c.phase, 0)), forKey: "aq_state")
            if c.kind == .urchin { c.material.setValue(NSValue(scnVector4: SCNVector4(lt.x, lt.y, lt.z, 0)), forKey: "aq_toward") }
        }
    }

    private func step(_ h: Float, at time: Double, disturbances: [AquariumDisturbance], pushers: [AquariumPlantPusher]) {
        for c in creatures where c.kind != .starfish {
            // stimulus: a disturbance arriving now (pressure wave ~2 m/s plus the animal's latency), a body close by
            var stim: Float = 0
            var dirSum = SIMD3<Float>.zero
            for d in disturbances {
                let dist = simd_distance(d.position, c.centre)
                let arrive = d.time + Double(dist / 200 + c.latency)
                if time >= arrive && time < arrive + Double(h) * 1.5 {
                    let sgain: Float = c.kind == .worm ? 3.2 : 1.0   // (worms snap shut at 0.35, see below)
                    let s = d.strength * exp(-dist / 55) * sgain
                    stim = max(stim, s)
                    dirSum += (d.position - c.centre) / max(dist, 1) * s
                }
            }
            for p in pushers {
                let dist = simd_distance(p.position, c.centre) - p.radius
                let reach: Float = (c.kind == .worm ? 7 : 9) * c.size + simd_length(p.velocity) * 0.15
                // graded by how close and how big: a tetra flicking past gives a twitch, a big fish brushing the
                // tips a small flinch, a body pressing into it (a sleeve, the puffer nosing in) the full retract
                if dist < reach {
                    let prox = 1 - max(0, dist) / reach
                    let big = aqSmoothstep(3, 12, p.radius)
                    stim = max(stim, prox * prox * (0.12 + 0.88 * big))
                }
            }
            switch c.kind {
            case .anemone:
                c.memory = max(c.memory * exp(-h / 1.6), stim)
                let target = min(0.92, c.memory * 1.5) + 0.04 * (1 + sin(Float(time) * 0.21 + c.phase * 6))
                let k: Float = target > c.r ? 5.5 : 0.11
                c.r += (target - c.r) * min(1, k * h)
            case .worm:
                // a strong stimulus snaps the crown into the tube and holds it there; a light one is a partial
                // flinch that opens again within a second or two
                if stim > 0.35 { c.hold = c.holdDur }
                c.memory = max(c.memory * exp(-h / 0.7), stim > 0.35 ? 0 : min(0.6, stim * 1.8))
                if c.hold > 0 {
                    c.r += (1 - c.r) * min(1, 18 * h)
                    c.hold -= h
                } else if c.r < c.memory {
                    c.r += (c.memory - c.r) * min(1, 18 * h)
                } else {
                    c.r = max(c.memory, c.r - h / c.openDur)
                }
            case .urchin:
                if simd_length(dirSum) > 0.05 { c.toward = simd_normalize(dirSum) * min(1, simd_length(dirSum) * 2) }
                c.toward *= exp(-h / 9)
                c.r = simd_length(c.toward)
            case .starfish: break
            }
        }
    }
}

enum AQReefShaders {
    /// aq_state: (retract 0..1, time, phase, -), aq_flowL: the flow at the animal in its local frame (cm/s),
    /// aq_kind: 0 anemone, 1 worm, 2 urchin, 3 starfish; aq_mouth (worms): tube mouth (local) and crown length;
    /// aq_toward (urchins): direction the spines lean (local, scaled by how much).
    static let geometry = """
    #pragma arguments
    float4 aq_state;
    float4 aq_flowL;
    float aq_kind;
    float4 aq_mouth;
    float4 aq_toward;

    #pragma body
    float2 sw = _geometry.texcoords[1];
    float2 rt = _geometry.texcoords[2];
    float2 am = _geometry.texcoords[3];
    float3 P = _geometry.position.xyz;
    float r = aq_state.x;
    float t = aq_state.y;
    float h = sw.x;
    float ph = sw.y;
    float3 F = aq_flowL.xyz;
    if (aq_kind < 0.5) {
        // anemone: the column squats and narrows toward the rim; tentacles shorten and curl in
        float squat = 1.0 - 0.32 * r;
        if (am.x <= 0.0) {
            float f = am.y;
            P.xz *= 1.0 - 0.28 * r * f;
            P.y *= squat;
        } else {
            float3 root = float3(rt.x, am.y, rt.y);
            float3 rel = P - root;
            float3 root2 = float3(root.x * (1.0 - 0.3 * r), root.y * squat, root.z * (1.0 - 0.3 * r));
            float shrink = 1.0 - 0.62 * r;
            float2 inward = -normalize(root.xz + 0.0001);
            float3 curl = float3(inward.x, 0.35, inward.y) * (h * h * r * am.x * 3.2);
            float w1 = 0.9 + 0.8 * fract(ph * 7.3), w2 = 0.7 + 0.6 * fract(ph * 3.1);
            // soft bodies: the wave runs from base to tip with a lag, the tip moving most
            float3 sway = (F * 0.2 + float3(sin(t * w1 + ph * 6.2832 - h * 3.6), 0.3 * sin(t * 1.3 + ph * 9.0 - h * 2.5), cos(t * w2 + ph * 4.0 - h * 3.2)) * (0.55 + 0.1 * length(F)))
                          * am.x * pow(h, 2.2) * (1.0 - 0.75 * r);
            P = root2 + rel * shrink + curl + sway;
        }
    } else if (aq_kind < 1.5) {
        // feather duster: the radioles fold to the axis and the crown pulls down into the tube
        if (am.x > 0.0) {
            float3 mouth = aq_mouth.xyz;
            float rr = smoothstep(0.0, 1.0, r);
            float3 rel = P - mouth;
            float along = rel.y;
            float3 rad = float3(rel.x, 0.0, rel.z);
            float len = length(rel);
            float3 sway = (F * 0.12 + float3(sin(t * 1.3 + ph * 6.2832 - h * 2.0), 0.0, cos(t * 1.1 + ph * 5.0 - h * 1.7)) * 0.35) * am.x * h * h * (1.0 - rr);
            float3 folded = rad * (1.0 - rr) * (1.0 - 0.15 * rr) + float3(0.0, mix(along, len, rr), 0.0);
            P = mouth + folded + sway - float3(0.0, rr * (aq_mouth.w + 1.2), 0.0);
            P.xz *= 1.0 - 0.0 * rr;
        }
    } else if (aq_kind < 2.5) {
        // urchin: spines wave slowly, lean toward a disturbance
        if (am.x > 0.0) {
            float3 root = float3(rt.x, am.y, rt.y);
            float3 wob = float3(sin(t * 0.7 + ph * 6.2832), 0.0, cos(t * 0.53 + ph * 4.1)) * 0.12;
            P += (wob + aq_toward.xyz * 0.45) * am.x * h;
        }
    } else {
        // starfish: an arm tip lifts a few millimetres now and then, each in its own time
        float lift = pow(h, 3.0) * 0.35 * max(0.0, sin(t * 0.21 + ph * 31.4159));
        P.y += lift;
    }
    _geometry.position.xyz = P;
    """

    /// Feather cut for the radioles (pinnules), fluorescent glow on anemone tips and bulbs (uv.x).
    static let surface = """
    #pragma arguments
    float aq_feather;
    float aq_glow;

    #pragma body
    float2 uv = _surface.diffuseTexcoord;
    if (aq_feather > 0.5) {
        // a radiole: a thin rachis and fine pinnules slanting out along it, thinning to the edge
        float side = abs(uv.x - 0.5) * 2.0;
        float pin = fract(uv.y * 2.4 - side * 0.9);
        float keep = side < 0.14 ? 1.0 : step(pin, 0.24 * (1.15 - side));
        if (keep < 0.5) { discard_fragment(); }
    }
    _surface.emission.rgb += _surface.diffuse.rgb * uv.x * aq_glow;
    """
}
