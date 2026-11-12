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
/// - A starfish on the front glass, high in a corner (never across a cover), creeping a few millimetres a
///   second, its arm tips curling.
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

        let nAnem = max(0, Int((4 * density).rounded()))
        var placed = 0
        for a in anchors where placed < nAnem {
            let n = simd_normalize(a.n)
            guard n.y > 0.45, n.z > -0.25, usable(a.p, clear: 12), free(a.p, 16), open(a.p, n, 7) else { continue }
            let big = placed % 2 == 0
            let s: Float = big ? rng.range(1.15, 1.35) : rng.range(0.85, 1.05)
            addAnemone(at: a.p - n * 0.4, up: simd_normalize(n * 0.3 + SIMD3(0, 0.75, 0.12)), scale: s, palette: placed, medium: medium)
            taken.append((a.p, 14 * s))
            placed += 1
            // bubble tips clone: a smaller one next to the first, sometimes
            if placed < nAnem, rng.unit() < 0.5 {
                for b in anchors where simd_distance(b.p, a.p) > 8 && simd_distance(b.p, a.p) < 13 {
                    let nb = simd_normalize(b.n)
                    if nb.y > 0.4, nb.z > -0.2, usable(b.p, clear: 10), open(b.p, nb, 6) {
                        addAnemone(at: b.p - nb * 0.4, up: simd_normalize(nb * 0.3 + SIMD3(0, 0.75, 0.12)), scale: s * 0.7, palette: placed - 1, medium: medium)
                        taken.append((b.p, 10)); placed += 1
                        break
                    }
                }
            }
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
                addWorm(at: b.p - nb * 0.6, up: dir, scale: rng.range(0.8, 1.2), palette: sites, medium: medium)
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
        if density > 0.3 { addStarfish(medium: medium) }
        for c in creatures {
            c.node.enumerateHierarchy { n, _ in n.castsShadow = c.kind != .starfish }
        }
        stateAtZero = creatures.map { ($0.r, $0.memory, $0.hold) }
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
    private func addAnemone(at p: SIMD3<Float>, up: SIMD3<Float>, scale s: Float, palette: Int, medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        let palettes: [(body: SIMD3<Float>, tent: SIMD3<Float>, bulb: SIMD3<Float>, tip: SIMD3<Float>)] = [
            (SIMD3(0.50, 0.14, 0.10), SIMD3(0.80, 0.16, 0.16), SIMD3(0.90, 0.26, 0.24), SIMD3(0.40, 0.95, 0.45)),    // rose, green tips
            (SIMD3(0.40, 0.22, 0.12), SIMD3(0.30, 0.55, 0.12), SIMD3(0.55, 0.85, 0.15), SIMD3(0.95, 0.55, 0.70)),    // green, pink tips
            (SIMD3(0.50, 0.18, 0.05), SIMD3(0.92, 0.30, 0.04), SIMD3(1.0, 0.45, 0.08), SIMD3(1.0, 0.85, 0.55)),      // sunburst orange
            (SIMD3(0.40, 0.14, 0.14), SIMD3(0.75, 0.15, 0.20), SIMD3(0.85, 0.22, 0.28), SIMD3(0.95, 0.75, 0.85))     // deep red
        ]
        let pal = palettes[(palette + Int(rng.next() % 2)) % palettes.count]
        let Rc: Float = 2.6 * s, Hc: Float = 3.4 * s, Rd: Float = 4.0 * s
        // column: a soft flared cylinder, a little wrinkled
        let segs = 18, rings = 6
        var colRows = [UInt32]()
        for j in 0...rings {
            let f = Float(j) / Float(rings)
            let rad = Rc * (1 + 0.08 * sin(f * 9)) * (0.9 + 0.1 * f) + (Rd - Rc) * pow(f, 3)
            let y = Hc * f
            colRows.append(UInt32(m.vertexCount))
            for i in 0...segs {
                let a = Float(i) / Float(segs) * 2 * .pi
                let wob = 1 + 0.05 * sin(a * 5 + f * 3)
                let q = SIMD3<Float>(cos(a) * rad * wob, y, sin(a) * rad * wob)
                let c = pal.body * (0.75 + 0.35 * f) * (0.92 + 0.08 * sin(a * 11))
                m.add(q, simd_normalize(SIMD3(cos(a), 0.2, sin(a))), SIMD2(0, f), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
            }
        }
        for j in 0..<rings { for i in 0..<segs {
            let a = colRows[j] + UInt32(i), b = colRows[j + 1] + UInt32(i)
            m.quad(a, a + 1, b, b + 1)
        } }
        // oral disc (a shallow cone in to the mouth)
        let ctr = m.add(SIMD3(0, Hc - 0.5 * s, 0), SIMD3(0, 1, 0), SIMD2(0, 1), SIMD4(pal.body * 1.3, 1), h: 0, phase: 0, root: SIMD3(0, 1, 0), amp: 0)
        for i in 0..<segs { m.tri(ctr, colRows[rings] + UInt32(i + 1), colRows[rings] + UInt32(i)) }
        // tentacles in three rings, outer longest
        let nt = Int(rng.range(46, 70))
        for t in 0..<nt {
            let ringF = Float(t % 3) / 2            // 0 outer .. 1 inner
            let a = Float(t) * 2.39996 + rng.gauss() * 0.1
            let rr = Rd * (0.92 - 0.55 * ringF) * rng.range(0.92, 1.05)
            let root = SIMD3<Float>(cos(a) * rr, Hc - 0.15 - ringF * 0.4 * s, sin(a) * rr)
            let L = s * rng.range(5.5, 8.5) * (1 - 0.25 * ringF)
            let out = simd_normalize(SIMD3(cos(a), 0, sin(a)))
            let lift = rng.range(0.5, 2.4) + ringF * 1.0
            let dir0 = simd_normalize(out + SIMD3(0, lift, 0))
            let ph = rng.unit()
            let bend = rng.gauss() * 0.35
            let waveK = rng.range(1.5, 3.5), waveA = rng.range(0.1, 0.3), waveP = rng.range(0, 6.28)
            let tint = SIMD3<Float>(repeating: rng.range(0.88, 1.12))
            let nRing = 9, sides = 6
            var rowsT = [UInt32]()
            var pos = root
            var dir = dir0
            for i in 0...nRing {
                let h = Float(i) / Float(nRing)
                if i > 0 {
                    // droop outward and down toward the tip, a little curl of its own
                    let perp = simd_normalize(simd_cross(dir, out) + SIMD3(0.0001, 0, 0))
                    dir = simd_normalize(dir + out * 0.07 + SIMD3(0, -0.03, 0) + simd_cross(dir, SIMD3(0, 1, 0)) * bend * 0.15
                                         + perp * sin(h * .pi * waveK + waveP) * waveA)
                    pos += dir * (L / Float(nRing))
                }
                // tapered, with the bubble at 0.65 ... 0.9 and a narrow pale tip
                let bulb = exp(-pow((h - 0.78) / 0.11, 2))
                let rad = s * (0.27 * (1 - 0.35 * h) + 0.30 * bulb * rng.range(0.8, 1.2)) * (i == nRing ? 0.35 : 1)
                var col = simd_mix(pal.tent, pal.bulb, SIMD3(repeating: bulb))
                col = simd_mix(col, pal.tip, SIMD3(repeating: aqSmoothstep(0.86, 1, h)))
                col *= tint * (0.7 + 0.3 * aqSmoothstep(0, 0.3, h))
                let glow = aqSmoothstep(0.86, 1, h) * 0.6 + bulb * 0.25
                let side = simd_normalize(simd_cross(dir, SIMD3(0.3, 0.1, 1)))
                let bin = simd_cross(dir, side)
                rowsT.append(UInt32(m.vertexCount))
                for k in 0..<sides {
                    let ak = Float(k) / Float(sides) * 2 * .pi
                    let nn = side * cos(ak) + bin * sin(ak)
                    m.add(pos + nn * rad, nn, SIMD2(glow, h), SIMD4(col, 1), h: max(0.001, h), phase: ph, root: root, amp: L * 0.16)
                }
            }
            for i in 0..<nRing { for k in 0..<sides {
                let a0 = rowsT[i] + UInt32(k), a1 = rowsT[i] + UInt32((k + 1) % sides)
                let b0 = rowsT[i + 1] + UInt32(k), b1 = rowsT[i + 1] + UInt32((k + 1) % sides)
                m.quad(a0, a1, b0, b1)
            } }
        }
        let c = attach(m, kind: .anemone, at: p, up: up, size: s, trans: SIMD3(0.22, 0.14, 0.03), rough: 0.32, feather: 0, glow: 0.25, medium: medium)
        obstacles.append(AquariumStemObstacle(base: p, height: Hc + 6 * s, radius: Rd + 3 * s, softness: 0.2))
        _ = c
    }

    // MARK: - Feather duster

    private func addWorm(at p: SIMD3<Float>, up: SIMD3<Float>, scale s: Float, palette: Int, medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        let bands: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(0.55, 0.12, 0.16), SIMD3(0.92, 0.86, 0.80)),   // maroon and white
            (SIMD3(0.75, 0.40, 0.12), SIMD3(0.95, 0.90, 0.78)),   // tan and cream
            (SIMD3(0.40, 0.15, 0.40), SIMD3(0.90, 0.85, 0.92))    // violet and white
        ]
        let (c1, c2) = bands[palette % bands.count]
        let tubeL = s * rng.range(4.5, 8), tubeR = s * 0.5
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
                let col = SIMD3<Float>(0.40, 0.34, 0.26) * (0.88 + 0.12 * sin(f * 37)) * (0.6 + 0.4 * f)
                m.add(c + nn * tubeR * ringy * (1 + 0.15 * (1 - f)), nn, SIMD2(0, f), SIMD4(col, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
            }
        }
        for j in 0..<nr { for k in 0..<sides {
            let a = rings[j] + UInt32(k), b = rings[j + 1] + UInt32(k)
            m.quad(a, a + 1, b, b + 1)
        } }
        // crown: two half fans of radioles, a funnel opening ~60 degrees, banded, feathery (cut in the surface shader)
        let nRad = Int(rng.range(26, 36))
        let Lr = s * rng.range(3.4, 4.6)
        let ph = rng.unit()
        for i in 0..<nRad {
            let half = i % 2
            let a = (Float(i / 2) / Float(nRad / 2)) * .pi * 0.92 + Float(half) * .pi + rng.gauss() * 0.04
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            let open = rng.range(0.42, 0.62)
            let root = tubeTop + out * tubeR * 0.7
            var rows = [UInt32]()
            let n = 7
            for j in 0...n {
                let h = Float(j) / Float(n)
                let ang = open * (0.8 + 0.6 * h * h)        // a funnel, curling outward toward the tip
                let q = root + (out * sin(ang) + SIMD3(0, cos(ang), 0)) * (Lr * h)
                let tdir = simd_normalize(out * sin(ang) + SIMD3(0, cos(ang), 0))
                let side = simd_normalize(simd_cross(tdir, out))
                let w = s * 0.34 * (1 - 0.5 * h)
                let band = 0.5 + 0.5 * sin(h * 22 + Float(i) * 0.3)
                let col = simd_mix(c1, c2, SIMD3(repeating: aqSmoothstep(0.35, 0.65, band)))
                let nrm = simd_normalize(simd_cross(side, tdir))
                rows.append(m.add(q - side * w * 0.5, nrm, SIMD2(0, h * 18), SIMD4(col, 1), h: max(0.001, h), phase: ph + Float(i) * 0.013, root: root, amp: Lr * 0.12))
                m.add(q + side * w * 0.5, nrm, SIMD2(1, h * 18), SIMD4(col, 1), h: max(0.001, h), phase: ph + Float(i) * 0.013, root: root, amp: Lr * 0.12)
            }
            for j in 0..<n { let a0 = rows[j], b0 = rows[j + 1]; m.quad(a0, a0 + 1, b0, b0 + 1) }
        }
        let c = attach(m, kind: .worm, at: p, up: up, size: s, trans: SIMD3(0.4, 0.3, 0.08), rough: 0.45, feather: 1, glow: 0, medium: medium)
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

    // MARK: - Starfish (on the front glass)

    private func addStarfish(medium: AquariumMedium) {
        // a corner high on the front glass, outside every sleeve column; the left if the right has the thermometer
        let left = comp.thermometer.x > 0
        let x0: Float = left ? -66 : 50, x1: Float = left ? -48 : 66
        let y0: Float = 57, y1: Float = 69
        var m = AQMesh(); m.withSway = true
        let s = rng.range(0.95, 1.15)
        let arms: Float = 5
        let Ra = 7.0 * s, Rc = 2.4 * s
        let na = 160, nr = 14
        var rows = [UInt32]()
        let pal = rng.unit() < 0.5 ? SIMD3<Float>(0.90, 0.32, 0.10) : SIMD3<Float>(0.85, 0.20, 0.25)
        // local frame: y is the glass normal pointing into the tank, the body lies in x / z
        for j in 0...nr {
            let rho = Float(j) / Float(nr)
            rows.append(UInt32(m.vertexCount))
            for i in 0...na {
                let a = Float(i) / Float(na) * 2 * .pi
                // narrow tapering arms off a central disc
                let armF = pow(abs(cos(arms * a / 2)), 7)
                let R = Rc + (Ra - Rc) * armF
                let rad = R * rho
                // dome, thicker on the arms' midlines; knobbly
                // rows of knobs (tubercles) along each arm
                let kx = cos(a) * rad, kz = sin(a) * rad
                let knob = aqSmoothstep(0.6, 0.85, AQNoise3.value(SIMD3(kx * 1.9, 3.1, kz * 1.9), seed: 41)) * aqSmoothstep(1, 0.6, rho)
                let bump = 0.25 * s * knob
                let hgt = (1.3 * s * pow(1 - rho, 0.6) * (0.5 + 0.5 * armF) + bump) * (j == nr ? 0.25 : 1)
                let q = SIMD3<Float>(cos(a) * rad, hgt, sin(a) * rad)
                let armLen = R / Ra
                var col = pal * (0.65 + 0.25 * armF) * (0.85 + 0.15 * rho)
                col = simd_mix(col, SIMD3(0.98, 0.85, 0.62), SIMD3(repeating: knob * 0.7))
                m.add(q, SIMD3(0, 1, 0), SIMD2(0, rho), SIMD4(col, 1), h: max(0.001, rho * armLen), phase: a / (2 * .pi), root: .zero, amp: 1)
            }
        }
        for j in 0..<nr { for i in 0..<na {
            let a = rows[j] + UInt32(i), b = rows[j + 1] + UInt32(i)
            m.quad(a, a + 1, b, b + 1)
        } }
        m.recomputeNormals()
        let c = attach(m, kind: .starfish, at: SIMD3((x0 + x1) / 2, (y0 + y1) / 2, -0.25), up: SIMD3(0, 0, -1), size: s,
                       trans: SIMD3(0.15, 0.25, 0.04), rough: 0.55, feather: 0, glow: 0, medium: medium)
        c.path = (SIMD2(x0 + Ra, y0 + Ra), SIMD2(x1 - Ra, y1 - Ra), SIMD2(rng.range(0, 6.28), rng.range(0, 6.28)), .zero)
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
            if c.kind == .starfish {
                // a slow Lissajous wander inside its corner, a few mm a second, turning as it goes
                let (lo, hi, ph, _) = c.path
                let u = SIMD2<Float>(0.5 + 0.5 * sin(t * 0.021 + ph.x), 0.5 + 0.5 * sin(t * 0.017 + ph.y))
                let q = lo + (hi - lo) * u
                c.node.simdPosition = SIMD3(q.x, q.y, -0.25)
                c.node.simdOrientation = frame(SIMD3(0, 0, -1), spin: 0.25 * sin(t * 0.013 + ph.x * 2))
            }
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
                    let sgain: Float = c.kind == .worm ? 1.6 : 1.0
                    let s = d.strength * exp(-dist / 55) * sgain
                    stim = max(stim, s)
                    dirSum += (d.position - c.centre) / max(dist, 1) * s
                }
            }
            for p in pushers {
                let dist = simd_distance(p.position, c.centre) - p.radius
                let reach: Float = (c.kind == .worm ? 7 : 9) * c.size + simd_length(p.velocity) * 0.15
                if dist < reach { stim = max(stim, 0.25 + 0.75 * (1 - max(0, dist) / reach)) }
            }
            switch c.kind {
            case .anemone:
                c.memory = max(c.memory * exp(-h / 1.6), stim)
                let target = min(0.92, c.memory * 1.5) + 0.04 * (1 + sin(Float(time) * 0.21 + c.phase * 6))
                let k: Float = target > c.r ? 5.5 : 0.11
                c.r += (target - c.r) * min(1, k * h)
            case .worm:
                if stim > 0.06 { c.hold = c.holdDur }
                if c.hold > 0 {
                    c.r += (1 - c.r) * min(1, 18 * h)
                    c.hold -= h
                } else {
                    c.r = max(0, c.r - h / c.openDur)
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
            float3 sway = (F * 0.22 + float3(sin(t * w1 + ph * 6.2832 - h * 2.4), 0.25 * sin(t * 1.7 + ph * 9.0), cos(t * w2 + ph * 4.0 - h * 2.0)) * (0.6 + 0.1 * length(F)))
                          * am.x * h * h * (1.0 - 0.75 * r);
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
        // starfish: the arm tips curl off the glass a little and wave, each in its own time
        float lift = h * h * (0.35 + 0.35 * sin(t * 0.37 + ph * 31.4159));
        P.y += lift;
        P.xz *= 1.0 - 0.04 * h * sin(t * 0.29 + ph * 18.85);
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
        float side = abs(uv.x - 0.5) * 2.0;
        float comb = fract(uv.y * 3.0);
        if (side > 0.28 && comb > 0.5 + 0.35 * (1.0 - side)) { discard_fragment(); }
    }
    _surface.emission.rgb += _surface.diffuse.rgb * uv.x * aq_glow;
    """
}
