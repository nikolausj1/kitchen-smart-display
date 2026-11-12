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
    /// The generated starfish (round 3; the procedural attempts were cut).
    public static var starfishEnabled = true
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
        // generated mesh creatures: shape uniform (disc, top, column, size cm); the starfish's creep frame
        var mesh = false
        var shape = SIMD4<Float>.zero
        var breathe: Float = 0.45
        var openK: Float = 0.26
        var creepT1 = SIMD3<Float>.zero, creepT2 = SIMD3<Float>.zero
        var creepA: Float = 0, creepW = SIMD2<Float>.zero
        var baseOrient = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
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
        // camera line of sight (the camera sits on the centre line; waterRoot compresses z by apparentDepthScale,
        // so in true cm the camera is at z = 350 / scale): march the baked rock field toward it
        let camTrue = SIMD3<Float>(0, tank.height / 2, 350 / max(0.1, tank.apparentDepthScale))
        func visible(_ p: SIMD3<Float>) -> Bool {
            let dir = simd_normalize(camTrue - p)
            var s: Float = 1.0
            while true {
                let q = p + dir * s
                if q.z > 0 { return true }
                let d = sc.distance(to: q)
                if d < 0.4 { return false }
                s += max(0.5, d * 0.9)
            }
        }
        // the showpiece anemones: 15 to 25 cm across, two to four per layout (by density)
        let forceProcedural = ProcessInfo.processInfo.environment["AQ_REEF_ANEMONE"] == "procedural"
        let nAnem = max(density > 0.2 ? 2 : 0, min(4, Int((3 * density + rng.unit() * 0.9).rounded(.down))))
        var placed = 0
        // seats: low to mid height, facing up and forward, rock on two to seven sides of a ring (a crevice holds the
        // foot, a shoulder carries it), open water over the crown, and the crown seen from the couch
        var seats: [(p: SIMD3<Float>, n: SIMD3<Float>, score: Float)] = []
        var rej = [Int](repeating: 0, count: 5)
        for a in anchors {
            let n = simd_normalize(a.n)
            let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
            guard n.y > 0.35, n.z > -0.3, hgt < 32, a.p.z < -8, a.p.z > -45, abs(a.p.x) < 58 else { continue }
            rej[0] += 1
            guard usable(a.p, clear: 7) else { continue }
            rej[1] += 1
            guard open(a.p, n, 5) else { continue }
            rej[2] += 1
            let e = enclosure(a.p, n)
            guard e <= 8 else { continue }
            rej[3] += 1
            // the crown (centre and four points round it, 6 cm up) must mostly be in view
            let up = simd_normalize(n * 0.3 + SIMD3(0, 0.95, 0.1))
            let t1 = simd_normalize(simd_cross(up, SIMD3(0, 0, 1))), t2 = simd_cross(up, t1)
            var seen = visible(a.p + up * 6) ? 1 : 0
            for k in 0..<4 {
                let ang = Float(k) * .pi / 2
                if visible(a.p + up * 5 + (t1 * cos(ang) + t2 * sin(ang)) * 7) { seen += 1 }
            }
            guard seen >= 4 else { continue }
            rej[4] += 1
            // prefer a crevice, the front half of the tank and a spot not too low behind the carpet
            // behind a resting cover it is hidden while a sleeve stands there: allowed, but the last choice
            let behind: Float = sc.inSleeveVolume(a.p, margin: 4) ? 5 : 0
            let score = Float(min(e, 5)) + Float(seen) * 0.5 + (a.p.z + 50) * 0.12 + rng.unit() * 2 - behind
            seats.append((a.p, n, score))
            if seats.count > 400 { break }
        }
        seats.sort { $0.score > $1.score }
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil { print("reef: anchors \(anchors.count), anemone seat funnel \(rej)") }
        var rej2 = [0, 0, 0, 0]
        var meshNames = ["bta_rose", "bta_green", "magnifica"]
        for i in stride(from: meshNames.count - 1, to: 0, by: -1) { meshNames.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
        // three passes: first only seats no resting sleeve can hide (outside every resolved spot's sleeve volume at
        // the scene's sleeve size) and at least 30 cm along the glass from an anemone already placed, so two or more
        // stay in view whatever stands at the spots and they do not bunch on one side; then unhidden ones closer
        // together; then the rest
        for pass in 0..<3 { for st in seats where placed < nAnem {
            if taken.contains(where: { simd_distance($0.0, st.p) < 0.01 }) { continue }
            if pass < 2 {
                if sc.inSleeveVolume(st.p, margin: 6) || sc.inFrontOfSleeve(st.p + SIMD3(0, 6, 0), margin: 6) { continue }
                // nor anywhere a resting sleeve stands between it and the couch (behind a cover, however far back)
                if sc.hiddenBySleeve(st.p + SIMD3(0, 5, 0), camera: camTrue) || sc.hiddenBySleeve(st.p + SIMD3(0, 1, 0), camera: camTrue) { continue }
                if pass == 0 && taken.contains(where: { abs($0.0.x - st.p.x) < 25 }) { continue }
            }
            let name = meshNames[placed % meshNames.count]
            // magnificent anemones are the big ones; bubble tips 17 to 22 cm
            let D: Float = name == "magnifica" ? rng.range(22, 25) : rng.range(17, 22)
            guard free(st.p, D * 0.42 + 2) else { rej2[0] += 1; continue }
            guard usable(st.p, clear: D * 0.4) else { rej2[1] += 1; continue }
            guard abs(st.p.x) + D * 0.5 < 70 else { rej2[2] += 1; continue }
            // the disc follows the face it is stuck to (half way to upright): a real one tilts with its stone
            // (low down by the sand it stands up: half buried and leaning it read as a wedge)
            let low = st.p.y - sandHeight(st.p.x, st.p.z) < 6
            let up = simd_normalize(st.n * (low ? 0.15 : 0.45) + SIMD3(0, 0.75, 0.08))
            // carried: settle it into its seat until rock (or sand) closes round the column (radius 0.3 D) on at least
            // eight of ten sides, so nothing hangs in open water; a seat that needs more than 3.6 cm is no seat
            let t1 = simd_normalize(simd_cross(up, SIMD3(0, 0, 1))), t2 = simd_cross(up, t1)
            var sink: Float = -1
            for sv in [Float(0.6), 1.2, 1.8, 2.4, 3.0, 3.6] {
                var held = 0
                for k in 0..<10 {
                    let ang = Float(k) / 10 * 2 * .pi
                    let q = st.p + (t1 * cos(ang) + t2 * sin(ang)) * (D * 0.3) - up * (sv + 0.6)
                    if sc.exactDistance(to: q) < 0.2 || q.y < sandHeight(q.x, q.z) + 0.1 { held += 1 }
                }
                if held >= 8 { sink = sv; break }
            }
            guard sink > 0 else { rej2[3] += 1; continue }
            // the open crown must clear the stone: a ring at the crown's edge, a few cm above the disc, out of rock on
            // eight of ten sides (a crown leaning into a face pushed tentacle tips through it)
            var clearSides = 0
            for k in 0..<10 {
                let ang = Float(k) / 10 * 2 * .pi
                let q = st.p + up * (4 - sink) + (t1 * cos(ang) + t2 * sin(ang)) * (D * 0.46)
                if sc.exactDistance(to: q) > 0.4 { clearSides += 1 }
            }
            guard clearSides >= 8 else { rej2[3] += 1; continue }
            // bubble tips are hybrids (the generated column under procedural tentacles); the magnificent's generated column
            // showed as a red plastic wedge wherever its seat let the flare out, so its column is procedural
            let column = forceProcedural || name == "magnifica" ? nil : AQReefMeshLibrary.asset(name)
            addAnemone(seat: st.p, up: up, diameter: D, sink: sink, species: name, column: column, medium: medium)
            taken.append((st.p, D * 0.42))
            placed += 1
        } }
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil { print("reef: anemone seats rejected (near another, sleeve, wall, unsupported) \(rej2)") }
        // a starfish in about half the layouts: the generated chocolate chip star on a flattish stone face, low
        // down and in view, creeping a few centimetres over minutes
        let starRoll = rng.unit()
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil { print(String(format: "reef: starfish roll %.2f", starRoll)) }
        if AquariumReef.starfishEnabled && density > 0.3 && starRoll < 0.3, let star = AQReefMeshLibrary.asset("starfish") {
            var best: (p: SIMD3<Float>, n: SIMD3<Float>, score: Float)?
            var sf = [0, 0, 0, 0, 0, 0]
            for a in anchors {
                let n = simd_normalize(a.n)
                let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
                // facing the room (the camera looks almost level: a star on a stone's top is seen edge on)
                guard n.z > 0.45, n.y > -0.1, hgt > 2, hgt < 30, a.p.z > -44 else { continue }
                sf[0] += 1
                guard usable(a.p, clear: 8) else { continue }
                sf[1] += 1
                guard free(a.p, 9) else { continue }
                sf[2] += 1
                guard open(a.p, n, 2.5) else { continue }
                sf[3] += 1
                guard visible(a.p + n * 1.5) else { continue }
                sf[4] += 1
                // flat enough for a 12 cm star to lie on: the stone within a centimetre of the plane on a 6 cm ring
                let t1 = simd_normalize(simd_cross(n, SIMD3(0, 0, 1))), t2 = simd_cross(n, t1)
                var worst: Float = 0
                // every point of a 4.5 cm ring near the stone's surface (not over an edge: below it must be stone)
                for k in 0..<12 {
                    let ang = Float(k) / 12 * 2 * .pi
                    let q = a.p + (t1 * cos(ang) + t2 * sin(ang)) * 4.5
                    let d = sc.exactDistance(to: q)
                    worst = max(worst, d > 0 ? d : -d * 0.6)
                    if sc.exactDistance(to: q - n * 2.5) > 0.2 { worst = 99 }
                }
                guard worst < 1.3 else { continue }
                sf[5] += 1
                let score = -worst + n.y + rng.unit() * 0.5
                if best == nil || score > best!.score { best = (a.p, n, score) }
            }
            if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil { print("reef: starfish spot funnel \(sf)") }
            if let b = best {
                addMeshStarfish(star, at: b.p, up: b.n, span: rng.range(11, 13), medium: medium)
                taken.append((b.p, 7))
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
        for c in creatures {
            c.node.enumerateHierarchy { n, _ in n.castsShadow = c.kind != .starfish || c.mesh }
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
                        feather: Float, glow: Float, medium: AquariumMedium, orientation: simd_quatf? = nil) -> Creature {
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
        n.simdOrientation = orientation ?? frame(up, spin: rng.range(0, 6.28))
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

    /// One look per species, read off the generated reference photographs (linear vertex colours; the water
    /// mutes them). `bubble`: tentacles swell into a bulb below the tip (bubble tip); otherwise blunt fingers.
    struct AnemoneStyle {
        var base: SIMD3<Float>, bulb: SIMD3<Float>, tip: SIMD3<Float>, disc: SIMD3<Float>, mouth: SIMD3<Float>
        var bubble: Bool, count: Float, length: ClosedRange<Float>, radius: Float, glow: Float
        /// The procedural column's colour (the magnificent's is magenta red; the others match the disc).
        var column: SIMD3<Float>? = nil
        static func named(_ n: String) -> AnemoneStyle {
            switch n {
            case "bta_green":
                return AnemoneStyle(base: SIMD3(0.20, 0.27, 0.07), bulb: SIMD3(0.30, 0.40, 0.10), tip: SIMD3(0.62, 0.16, 0.40),
                                    disc: SIMD3(0.26, 0.26, 0.10), mouth: SIMD3(0.42, 0.14, 0.24), bubble: true, count: 135,
                                    length: 0.17...0.26, radius: 0.018, glow: 0.35)
            case "magnifica":
                return AnemoneStyle(base: SIMD3(0.30, 0.30, 0.09), bulb: SIMD3(0.40, 0.40, 0.12), tip: SIMD3(0.66, 0.62, 0.36),
                                    disc: SIMD3(0.28, 0.26, 0.09), mouth: SIMD3(0.55, 0.14, 0.20), bubble: false, count: 150,
                                    length: 0.16...0.24, radius: 0.0125, glow: 0.12, column: SIMD3(0.42, 0.06, 0.12))
            default:   // rose bubble tip
                return AnemoneStyle(base: SIMD3(0.58, 0.20, 0.16), bulb: SIMD3(0.76, 0.30, 0.25), tip: SIMD3(0.90, 0.64, 0.58),
                                    disc: SIMD3(0.50, 0.17, 0.15), mouth: SIMD3(0.30, 0.08, 0.08), bubble: true, count: 135,
                                    length: 0.17...0.26, radius: 0.018, glow: 0.25)
            }
        }
    }

    /// A showpiece anemone, `D` cm across the open crown, seated so its oral disc lies on the rock face.
    ///
    /// Hybrid (the comparison is in the design doc): the column and disc rim are the generated mesh with its baked
    /// skin (`column`, the Meshy model cut at the disc by `pack_reef_assets.py`); the oral disc, mouth and the 150 to
    /// 190 tentacles are procedural, because the mesh's own tentacles read as faceted shards close up. Tentacles are
    /// round 8-sided tubes with smooth normals, an S-curved droop (inner ones stand, outer ones arch out and the
    /// tips turn back up), a bulb below a rounded tip on bubble tips, blunt rounded fingers on the magnificent.
    /// Everything is one geometry and one material (the procedural parts sample a white strip of the baked
    /// texture and carry their colour per vertex). Without `column` (missing asset, `AQ_REEF_ANEMONE=procedural`)
    /// the column is procedural too.
    ///
    /// Attribute use (AQReefShaders): texcoord0 (uv; procedural parts: glow in the strip or (glow, along)),
    /// texcoord1 (h along a tentacle, phase), texcoord2 (tentacle root x, z), texcoord3 (sway amplitude, root y).
    /// Column and disc: h = 0, amp = 0, texcoord3.y = height fraction on the column (0 foot, 1 disc).
    private func addAnemone(seat p: SIMD3<Float>, up: SIMD3<Float>, diameter D: Float, sink: Float, species: String, column: AQReefMeshAsset?,
                            medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        let st = AnemoneStyle.named(species)
        // the tentacles reach for the light: world up in the animal's frame (a disc on a steep face still opens upward)
        let orient = frame(up, spin: rng.range(0, 6.28))
        let lift = orient.inverse.act(SIMD3<Float>(0, 1, 0))
        let hybrid = column != nil
        func uvP(_ glow: Float, _ h: Float) -> SIMD2<Float> { hybrid ? SIMD2(0.95 + 0.04 * min(1, max(0, glow)), 0.5) : SIMD2(glow, h) }
        let discY: Float, Rd: Float
        if let a = column {
            discY = a.disc * D; Rd = a.rim * D * 1.04
            for (i, q) in a.positions.enumerated() {
                let f = min(1, max(0, q.y / max(a.disc, 1e-3)))
                // narrowed a fifth so the column always stays under the disc and its tentacles
                m.add(SIMD3(q.x * 0.8, q.y, q.z * 0.8) * D, a.normals[i], a.uvs[i], SIMD4(1, 1, 1, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
            }
            m.idx += a.indices
        } else {
            discY = 0.05 * D; Rd = 0.32 * D
            let Rc = 0.2 * D, segs = 20, rings = 4
            var rows = [UInt32]()
            for j in 0...rings {
                let f = Float(j) / Float(rings)
                let rad = Rc + (Rd * 0.85 - Rc) * pow(f, 2.5)   // the flare stays inside the disc
                rows.append(UInt32(m.vertexCount))
                for i in 0...segs {
                    let a = Float(i) / Float(segs) * 2 * .pi
                    let wob = 1 + 0.05 * sin(a * 5 + f * 3)
                    let c = (st.column ?? st.disc) * (0.55 + 0.35 * f) * (0.92 + 0.08 * sin(a * 11 + f * 5))
                    m.add(SIMD3(cos(a) * rad * wob, discY * f, sin(a) * rad * wob), simd_normalize(SIMD3(cos(a), 0.4, sin(a))),
                          uvP(0, 0), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
                }
            }
            for j in 0..<rings { for i in 0..<segs { let a = rows[j] + UInt32(i), b = rows[j + 1] + UInt32(i); m.quad(a, a + 1, b, b + 1) } }
        }
        // the oral disc: a low dome over the rim, darker toward a slightly raised mouth
        do {
            let nr = 5, ns = 28
            var rows = [UInt32]()
            for i in 0...nr {
                let r = Float(i) / Float(nr)
                rows.append(UInt32(m.vertexCount))
                for j in 0..<ns {
                    let a = Float(j) / Float(ns) * 2 * .pi
                    let rr = Rd * (1.02 - 1.02 * r)
                    let y = discY + 0.25 + D * 0.012 * sin(r * .pi * 0.5) + (r > 0.85 ? D * 0.006 : 0)
                    let c = simd_mix(st.disc, st.mouth, SIMD3(repeating: aqSmoothstep(0.65, 0.95, r))) * (0.9 + 0.1 * sin(a * 7 + r * 9))
                    m.add(SIMD3(cos(a) * rr, y, sin(a) * rr), simd_normalize(SIMD3(cos(a) * (1 - r) * 0.3, 1, sin(a) * (1 - r) * 0.3)),
                          uvP(0, 0), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, 1, 0), amp: 0)
                }
            }
            for i in 0..<nr { for j in 0..<ns {
                let j1 = (j + 1) % ns
                m.quad(rows[i] + UInt32(j), rows[i] + UInt32(j1), rows[i + 1] + UInt32(j), rows[i + 1] + UInt32(j1))
            } }
        }
        // the tentacles
        let nt = Int(st.count * max(0.6, min(1, density)))
        let hs: [Float] = st.bubble ? [0, 0.25, 0.48, 0.64, 0.76, 0.87] : [0, 0.24, 0.46, 0.66, 0.82, 0.93]
        let sides = 8
        for t in 0..<nt {
            let rn = sqrt(rng.range(0.02, 1))
            let a = Float(t) * 2.39996 + rng.gauss() * 0.15
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            let root = SIMD3<Float>(cos(a) * Rd * rn * 0.96, discY + 0.25 + D * 0.012 * (1 - rn), sin(a) * Rd * rn * 0.96)
            let L = D * rng.range(st.length.lowerBound, st.length.upperBound) * (0.8 + 0.3 * rn)
            // S-curve: inner ones stand up, outer ones arch out and over; the tips turn back up a little
            let th0 = 0.04 + 0.5 * rn + rng.gauss() * 0.1
            let droop = rng.range(0.35, 0.9) * (0.2 + 0.8 * rn)
            let recurve = rng.range(0.2, 0.6) * rn
            let side = simd_normalize(simd_cross(out, SIMD3(0, 1, 0)))
            let wav = rng.range(0.0, 0.2), wp = rng.range(0, 6.28)
            let ph = rng.unit()
            let tint = SIMD3<Float>(rng.range(0.9, 1.08), rng.range(0.9, 1.08), rng.range(0.9, 1.08)) * rng.range(0.88, 1.08)
            let bulbAt = rng.range(0.6, 0.72)
            let r0 = D * st.radius * rng.range(0.85, 1.15)
            var rows = [UInt32]()
            var pos = root
            var dir = SIMD3<Float>(0, 1, 0)
            var sdT = simd_normalize(side + SIMD3(0.001, 0.002, 0))
            var prevH: Float = 0
            func ring(_ h: Float, _ rad: Float, _ col: SIMD3<Float>, _ glow: Float, tilt: Float = 0) {
                sdT = simd_normalize(sdT - dir * simd_dot(sdT, dir))
                let bn = simd_cross(dir, sdT)
                rows.append(UInt32(m.vertexCount))
                for k in 0..<sides {
                    let ak = Float(k) / Float(sides) * 2 * .pi
                    let nn = sdT * cos(ak) + bn * sin(ak)
                    m.add(pos + nn * rad, simd_normalize(nn * (1 - tilt) + dir * tilt), uvP(glow, h), SIMD4(col * (0.95 + 0.05 * cos(ak * 2)), 1), h: max(0.001, h), phase: ph, root: root, amp: L * 0.35)
                }
            }
            for h in hs {
                let th = th0 + droop * pow(h, 1.3) - recurve * pow(h, 3)
                dir = simd_normalize(out * sin(th) + SIMD3(0, cos(th), 0) + side * sin(h * 3 + wp) * wav + lift * (0.9 * h))
                pos += dir * (L * (h - prevH))
                prevH = h
                var rad: Float, bulb: Float = 0
                if st.bubble {
                    bulb = exp(-pow((h - bulbAt) / 0.16, 2))
                    rad = r0 * (1 - 0.2 * h + 0.75 * bulb) * (1 - 0.35 * aqSmoothstep(bulbAt + 0.08, bulbAt + 0.24, h))
                } else {
                    rad = r0 * (1.1 - 0.25 * h)
                }
                var col = simd_mix(st.base, st.bulb, SIMD3(repeating: st.bubble ? bulb : h))
                col = simd_mix(col, st.tip, SIMD3(repeating: aqSmoothstep(st.bubble ? bulbAt + 0.06 : 0.75, 0.95, h)))
                col *= tint * (0.7 + 0.3 * aqSmoothstep(0, 0.3, h))
                ring(h, rad, col, aqSmoothstep(0.6, 1, h) * 0.9 + bulb * 0.15)
            }
            // a rounded tip: one more ring and a pole, on a hemisphere
            let lastR = r0 * (st.bubble ? 0.55 : 0.85)
            let capC = pos
            let tipCol = st.tip * tint
            let hEnd: Float = 1
            pos = capC + dir * lastR * 0.55
            ring(hEnd, lastR * 0.8, tipCol, 1, tilt: 0.6)
            let pole = m.add(capC + dir * lastR, dir, uvP(1, 1), SIMD4(tipCol * 1.05, 1), h: 1, phase: ph, root: root, amp: L * 0.35)
            for i in 0..<(rows.count - 1) { for k in 0..<sides {
                let k1 = (k + 1) % sides
                m.quad(rows[i] + UInt32(k), rows[i] + UInt32(k1), rows[i + 1] + UInt32(k), rows[i + 1] + UInt32(k1))
            } }
            let lr = rows[rows.count - 1]
            for k in 0..<sides { m.tri(lr + UInt32(k), lr + UInt32((k + 1) % sides), pole) }
        }
        let c = attach(m, kind: .anemone, at: p - up * (discY + sink), up: up, size: D / 13, trans: SIMD3(0.40, 0.28, 0.14), rough: 0.35,
                       feather: hybrid ? -1 : 0, glow: st.glow, medium: medium, orientation: orient)
        c.node.name = "reef.anemone.\(species)"
        c.mesh = true      // the stronger pull-in (closes to a knob) and the 8 to 12 s reopening
        c.openK = rng.range(0.22, 0.3)
        if let a = column {
            c.material.diffuse.contents = a.albedo ?? AQColor.white
            if let n = a.normal { c.material.normal.contents = n; c.material.normal.intensity = 0.8 }
            if let r = a.rough { c.material.roughness.contents = r }
        }
        c.material.clearCoat.contents = NSNumber(value: 0.35)
        c.material.clearCoatRoughness.contents = NSNumber(value: 0.2)
        obstacles.append(AquariumStemObstacle(base: p, height: D * 0.35, radius: D * 0.45, softness: 0.2))
    }

    // MARK: - Generated creatures

    /// The generated starfish lying on a flattish stone face; it creeps a few centimetres over minutes (`update`).
    private func addMeshStarfish(_ a: AQReefMeshAsset, at p: SIMD3<Float>, up nrm: SIMD3<Float>, span: Float, medium: AquariumMedium) {
        guard let sc = scape else { return }
        let q = frame(nrm, spin: rng.range(0, 6.28))
        // drape the arms onto the stone at the resting pose: each column of vertices dropped along the stone normal
        // until the stone is under it (a 2 mm gap), in the star's unit space
        var pos = a.positions
        var drops = [Float](repeating: 0, count: pos.count)
        var cache: [SIMD2<Int32>: Float] = [:]
        for (i, v) in pos.enumerated() {
            let key = SIMD2<Int32>(Int32((v.x * 60).rounded()), Int32((v.z * 60).rounded()))
            if let d = cache[key] { drops[i] = d; continue }
            let w = p + q.act(SIMD3(v.x, 0, v.z) * span)
            var y: Float = 0.8     // from just above the plane (an overhang above must not lift the arm into it)
            for _ in 0..<24 {
                let d = sc.exactDistance(to: w + nrm * y)
                if d < 0.2 { break }
                y -= max(0.1, d - 0.2)
                if y < -3 { y = -3; break }
            }
            drops[i] = y
            cache[key] = y
        }
        for i in pos.indices { pos[i].y += max(-2.5, min(0.6, drops[i])) / span }
        // the drape is gentle: the baked normals stay smooth across the uv seams
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(a.normals, .normal),
                                      AQGeometry.source(a.uvs)], elements: [AQGeometry.element(a.indices)])
        let mat = meshMaterial(a, kind: 5, trans: SIMD3(0.04, 0.03, 0.01), glow: 0, coat: 0.25, tint: SIMD3(repeating: rng.range(0.92, 1.0)), medium: medium)
        g.materials = [mat]
        let n = SCNNode(geometry: g)
        n.name = "reef.starfish"
        n.simdPosition = p
        n.simdOrientation = q
        n.simdScale = SIMD3(repeating: span)
        n.boundingBox = (min: SCNVector3(-0.6, -0.1, -0.6), max: SCNVector3(0.6, 0.5, 0.6))
        node.addChildNode(n)
        triangleCount += a.triangles
        drawCalls += 1
        let c = Creature(kind: .starfish, node: n, material: mat, centre: p, up: nrm, size: span / 12, rng: &rng)
        c.mesh = true
        c.shape = SIMD4(0, a.top, 0, span)
        c.baseOrient = q
        c.creepT1 = simd_normalize(simd_cross(nrm, SIMD3(0, 0, 1)))
        c.creepT2 = simd_cross(nrm, c.creepT1)
        c.creepA = 1.2
        c.creepW = SIMD2(2 * .pi / rng.range(220, 280), 2 * .pi / rng.range(300, 380))
        mat.setValue(NSValue(scnVector4: SCNVector4(c.shape.x, c.shape.y, c.shape.z, c.shape.w)), forKey: "aq_shape")
        creatures.append(c)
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
                // dark, papery: grey-brown with uneven growth rings and a paler lip
                let col = SIMD3<Float>(0.075, 0.062, 0.048) * (0.75 + 0.25 * sin(f * 37 + Float(k) * 1.3)) * (0.6 + 0.4 * f) + SIMD3<Float>(0.05, 0.045, 0.035) * aqSmoothstep(0.85, 1, f)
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
        let c = attach(m, kind: .worm, at: p, up: up, size: s, trans: SIMD3(0.55, 0.42, 0.10), rough: 0.62, feather: 1, glow: 0, medium: medium)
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
            c.material.setValue(NSValue(scnVector4: SCNVector4(c.r, t, c.phase, c.breathe)), forKey: "aq_state")
            if c.kind == .starfish && c.mesh, let sc = scape {
                // the creep: a slow Lissajous wander over the stone face, turning a little with it, kept on the stone
                let a = c.phase * 6.28
                var pos = c.centre + c.creepT1 * (c.creepA * sin(c.creepW.x * t + a)) + c.creepT2 * (c.creepA * sin(c.creepW.y * t + 2 * a))
                pos -= c.up * (sc.distance(to: pos) - 0.15)
                c.node.simdPosition = pos
                c.node.simdOrientation = simd_quatf(angle: 0.18 * sin(c.creepW.x * 0.6 * t + a), axis: c.up) * c.baseOrient
            }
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
                    // anemones read the pressure wave with distance: the splash 60 cm up is a flinch, a landing
                    // close by a full close (worms and urchins keep the wider reach)
                    let s = c.kind == .anemone ? d.strength * exp(-dist / 30) : d.strength * exp(-dist / 55) * sgain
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
                let target = c.mesh ? min(1, c.memory * 1.9) + 0.025 * (1 + sin(Float(time) * 0.21 + c.phase * 6))
                                    : min(0.92, c.memory * 1.5) + 0.04 * (1 + sin(Float(time) * 0.21 + c.phase * 6))
                let k: Float = target > c.r ? 5.5 : c.openK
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
        // anemone. Closing (r -> 1): the tentacles shorten to stubs and fold over toward the mouth, their roots
        // gather in, the column squats and narrows: a closed knob at about half the open height and width.
        // Breathing: a slow swell of the disc and a lift of the crown (aq_state.w is the rate).
        float rr = r * r * (3.0 - 2.0 * r);
        float br = 0.5 + 0.5 * sin(t * aq_state.w + ph * 6.2832);
        float squat = 1.0 - 0.3 * rr;
        if (am.x <= 0.0) {
            float f = am.y;
            P.xz *= (1.0 - 0.38 * rr * f) * (1.0 + 0.03 * br * f);
            P.y *= squat;
        } else {
            float3 root = float3(rt.x, am.y, rt.y);
            float3 rel = P - root;
            float gather = 1.0 - 0.45 * rr;
            float3 root2 = float3(root.x * gather * (1.0 + 0.03 * br), root.y * squat, root.z * gather * (1.0 + 0.03 * br));
            float shrink = (1.0 - 0.68 * rr) * (1.0 + 0.04 * br);
            float2 inward = -normalize(root.xz + 0.0001);
            float3 curl = float3(inward.x, 0.25, inward.y) * (h * h * rr * am.x * 1.8);
            float w1 = 0.9 + 0.8 * fract(ph * 7.3), w2 = 0.7 + 0.6 * fract(ph * 3.1);
            // soft bodies: the wave runs from base to tip with a lag (phase falls behind along h), the tip moving
            // most; the local flow leans the whole crown downstream, more at the tips
            float3 wave = float3(sin(t * w1 + ph * 6.2832 - h * 3.6), 0.3 * sin(t * 1.3 + ph * 9.0 - h * 2.5), cos(t * w2 + ph * 4.0 - h * 3.2));
            float3 sway = (F * (0.16 + 0.05 * sin(t * 0.4 + ph * 5.0 - h * 2.0)) + wave * (0.5 + 0.06 * min(length(F), 8.0)))
                          * am.x * pow(h, 1.8) * (1.0 - 0.85 * rr);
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
    // glow amount: uv.x on procedural creatures; on hybrid anemones (aq_feather < 0) only the procedural parts glow,
    // their uv.x runs 0.95 ... 0.99 in the white strip of the baked texture
    float rfGlow = aq_feather < -0.5 ? (uv.x > 0.94 ? (uv.x - 0.95) / 0.04 : 0.0) : uv.x;
    _surface.emission.rgb += _surface.diffuse.rgb * rfGlow * aq_glow;
    """
}
