import Foundation
import SceneKit
import simd

/// The living decor: sea anemones, feather-duster tube worms and urchins on the rockwork, and a starfish
/// creeping over the front glass. Not a freshwater tank any more, on purpose: they make it alive.
///
/// - Anemones (`AquariumAnemone.swift`): four procedural species with dense, glassy crowns that stream in the
///   flow; a landing close by shuts them into a knobbly ball for a few seconds, then they reopen a few tentacles at
///   a time over 10 to 20 s.
/// - Feather dusters: a papery tube out of a crevice and a banded double fan of feathery radioles. They snap
///   shut into the tube in a tenth of a second, stay in for a few seconds and unfurl over about five.
/// - Urchins: a banded long-spine urchin whose spines sway one by one and turn toward a disturbance.
/// - In some layouts a starfish, 8 to 10 cm, lying draped over a flattish stone face low down, an arm tip
///   lifting now and then.
///
/// Each creature is its own small node (a few draw calls in all) with a geometry shader that does the sway
/// and the retraction from one or two uniforms; the CPU only integrates each creature's state in fixed steps
/// (deterministic: disturbances are replayed after a backwards seek). Placement is seeded per layout from
/// the rock surfaces, never in a landing spot's sleeve, in front of a cover or in the cave mouth.
public final class AquariumReef {
    public let node = SCNNode()
    public internal(set) var triangleCount = 0
    public internal(set) var drawCalls = 0
    /// Fraction of the creatures to build (TV preset: fewer).
    public var density: Float = 1
    /// The generated starfish (round 3; the procedural attempts were cut).
    public static var starfishEnabled = true
    /// Translucent shells over the anemone tentacles on the Mac preset (`AQ_REEF_SHELLS=0` turns them off).
    public static var anemoneShells = ProcessInfo.processInfo.environment["AQ_REEF_SHELLS"] != "0"
    /// Zoanthid colonies (round 3 experiment): off by default until they pass review (`AQ_REEF_ZOAS=1` turns them on).
    public static var zoanthidsEnabled = ProcessInfo.processInfo.environment["AQ_REEF_ZOAS"] == "1"
    /// What the fish should steer round (anemones and urchins are firm, worms soft).
    public internal(set) var obstacles: [AquariumStemObstacle] = []
    /// Round 4c: the host anemone (layouts with `reefHost`): the crown's centre (true cm) and radius.
    public internal(set) var host: (position: SIMD3<Float>, radius: Float)?
    /// Round 4e: sea fans (marine layouts): node, rest orientation, phase.
    var fans: [(node: SCNNode, base: simd_quatf, phase: Float)] = []
    /// Overnight: the densest geometry (the host's extra tentacles, the urchin's extra spines): drawn only at the
    /// governor's top tiers (hidden from tier 2 up, `applyTier`) and never in the mirror passes.
    var denseNodes: [SCNNode] = []
    private var denseMasked = false

    /// Overnight: the host anemone in detail, for the clownfish (true cm): the disc's centre and the crown's axis, the
    /// disc's radius, the open crown's radius (to the tentacle tips, horizontally), the mean tentacle length, and the
    /// centre of the tentacle mass. `host` is (tentacle-mass centre, nestle radius) for the scene's `hostAnemone`.
    public internal(set) var hostCrown: (disc: SIMD3<Float>, up: SIMD3<Float>, discRadius: Float, crownRadius: Float,
                                          tentacleLength: Float, centre: SIMD3<Float>)?
    /// Overnight: the live rock's hiding places (true cm): mouth centre, a point deep inside, mouth width and height,
    /// depth (0 for a swim-through arch) and the way the mouth faces. For the moray, the lionfish, the tang.
    public var caves: [(name: String, mouth: SIMD3<Float>, inside: SIMD3<Float>, width: Float, height: Float, depth: Float, facing: SIMD3<Float>)] {
        (scape?.liveRock?.caves ?? []).map { ($0.name, $0.mouth, $0.inside, $0.width, $0.height, $0.depth, $0.facing) }
    }

    /// The frame governor's tier (AquariumFrameGovernor.applyPerformanceTier): the dense layers go from tier 2 up.
    public func applyTier(_ tier: Int) {
        for n in denseNodes { n.isHidden = tier >= 2 }
    }

    enum Kind { case anemone, worm, urchin, starfish, zoanthid }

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
        /// Round 5 (tap the glass): the last knock this creature felt, and the scene time the fright clock lets it open again.
        var lastKnock: Double = -1
        var knockRelease: Double?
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
        /// Round 4c: xenia pulse period (s; 0 none): the polyps half close and open again, out of phase.
        var pulse: Float = 0
        /// Overnight: how far it may close (1 a ball; the host anemone only pulls in, so the clownfish can dive in).
        var maxClose: Float = 1
        /// Overnight: the urchin creeps over the rock (the starfish's Lissajous wander).
        var creeps = false
        var creepLift: Float = 0.15
        /// More materials driven by the same uniforms (the anemone's translucent shell)
        var extraMaterials: [SCNMaterial] = []
        func set(_ v: Any, _ key: String) { material.setValue(v, forKey: key); for m in extraMaterials { m.setValue(v, forKey: key) } }
        init(kind: Kind, node: SCNNode, material: SCNMaterial, centre: SIMD3<Float>, up: SIMD3<Float>, size: Float, rng: inout AquariumRandom) {
            self.kind = kind; self.node = node; self.material = material; self.centre = centre; self.up = up; self.size = size
            latency = rng.range(0.03, 0.28)
            holdDur = rng.range(2.5, 5.5)
            openDur = rng.range(4.0, 6.5)
            phase = rng.unit()
        }
    }

    private(set) var creatures: [Creature] = []
    /// Where each anemone's crown is (true cm), for the render tool's `--zoom anemoneN,scale`.
    public var anemoneCrowns: [SIMD3<Float>] { creatures.filter { $0.kind == .anemone }.map { $0.centre + $0.up * $0.size * 4 } }
    /// Integration (round 3): discs the bottom crew keep out of (the corydoras walk round them, no shrimp perches in
    /// them): every anemone and urchin, and the feather dusters' tubes (true cm, horizontal radius).
    public var keepOut: [(centre: SIMD3<Float>, radius: Float)] {
        creatures.compactMap { c in
            switch c.kind {
            case .anemone: return (c.centre, 8)
            case .urchin: return (c.centre, 7)
            case .worm: return (c.centre, 3)
            default: return nil
            }
        }
    }
    /// Every creature's kind and centre (true cm), for `--zoom urchinN|wormN|starfishN,scale`.
    public var creatureCentres: [(kind: String, centre: SIMD3<Float>)] { creatures.map { ("\($0.kind)", $0.centre + $0.up * $0.size * 1.5) } }
    weak var scape: AquariumScape?
    /// Round 5: the scene's fright clock (`AquariumScene.frightRelease(id:boldness:)`), set by the scene that owns the plant bed:
    /// `reef.frightClock = { [unowned scene] in scene.frightRelease(id: $0, boldness: $1) }`. Without it a knock holds 7 s.
    public var frightClock: ((_ id: Int, _ boldness: Float) -> TimeInterval?)?
    /// How many of the retracting creatures (anemones, feather dusters, urchins, zoanthids) are held shut by a knock right now.
    public var heldShutCount: Int { creatures.filter { $0.kind != .starfish && ($0.knockRelease ?? 0) > simTime }.count }
    public var retractorCount: Int { creatures.filter { $0.kind != .starfish }.count }
    private let comp: AquariumComposition
    let tank: AquariumTankSpec
    private let flow: AquariumFilterFlow
    var rng: AquariumRandom
    private let sandHeight: (Float, Float) -> Float
    private var simTime: Double = -1
    private var stateAtZero: [(Float, Float, Float)] = []
    private var lastPushers: [AquariumPlantPusher] = []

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

    /// critters2 round 2 (2026-11-21): sea anemones, urchins, the starfish, feather dusters and zoanthids are marine
    /// animals. In the freshwater tanks (Bright Water, Cardinal Stream and every other non-marine composition) an
    /// outside reviewer scored the long-spined urchin 3/10 as "a sea animal in a freshwater tank" and could not tell
    /// what the pink bubble-tip anemone on the sand was. So the reef builds nothing unless the composition is marine.
    /// To put them back in freshwater: launch with `AQ_FRESH_REEF=1`, or set `freshwaterReef` to true.
    public static var freshwaterReef = ProcessInfo.processInfo.environment["AQ_FRESH_REEF"] == "1"

    func build(medium: AquariumMedium) {
        guard let sc = scape else { return }
        if !comp.marine && !AquariumReef.freshwaterReef {
            print("Aquarium: reef skipped (freshwater composition; AQ_FRESH_REEF=1 builds it)")
            return
        }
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
        // round 4c: a layout may ask for more (the reef tank: seven, the TV preset scaling them down) or none
        let nAnem = comp.reefAnemones.map { n in n == 0 ? 0 : max(2, Int((Float(n) * min(1, density + 0.15)).rounded())) }
            ?? (max(density > 0.2 ? 2 : 0, min(4, Int((3 * density + rng.unit() * 0.9).rounded(.down)))) + (comp.choice == .d && density > 0.2 ? 1 : 0))
        var placed = 0
        // seats: low to mid height, facing up and forward, rock on two to seven sides of a ring (a crevice holds the
        // foot, a shoulder carries it), open water over the crown, and the crown seen from the couch
        var seats: [(p: SIMD3<Float>, n: SIMD3<Float>, score: Float)] = []
        var rej = [Int](repeating: 0, count: 5)
        for a in anchors {
            let n = simd_normalize(a.n)
            let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
            // round 4c: a reef tank's rockwork is taller and deeper (seats up to 46 cm, back to z -50, out to 62)
            let maxH: Float = comp.marine ? 46 : 32, minZ: Float = comp.marine ? -50 : -45, maxX: Float = comp.marine ? 62 : 58
            guard n.y > 0.35, n.z > -0.3, hgt < maxH, a.p.z < -8, a.p.z > minZ, abs(a.p.x) < maxX else { continue }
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
            // the disc itself in view (else the closed ball hides behind the rock): preferred strongly, not required
            let discSeen = [a.p + up * 2, a.p + up * 2.5 + t1 * 4, a.p + up * 2.5 - t1 * 4].filter { visible($0) }.count
            rej[4] += 1
            // prefer a crevice, the front half of the tank and a spot not too low behind the carpet
            // behind a resting cover it is hidden while a sleeve stands there: allowed, but the last choice
            let behind: Float = sc.inSleeveVolume(a.p, margin: 4) ? 5 : 0
            let score = Float(min(e, 5)) + Float(seen) * 0.5 + Float(discSeen) * 1.5 + (a.p.z + 50) * 0.12 + rng.unit() * 2 - behind
            seats.append((a.p, n, score))
            if seats.count > (comp.marine ? 1500 : 400) { break }
        }
        seats.sort { $0.score > $1.score }
        // round 4c: the host anemone's seat is the one nearest the layout's prime spot (front, low, never behind a
        // resting album), moved to the front of the list
        if let at = comp.reefHostAt, let i = seats.indices.min(by: {
            simd_distance(SIMD2(seats[$0].p.x, seats[$0].p.z), at) < simd_distance(SIMD2(seats[$1].p.x, seats[$1].p.z), at) }) {
            let s0 = seats.remove(at: i); seats.insert(s0, at: 0)
        }
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil { print("reef: anchors \(anchors.count), anemone seat funnel \(rej)") }
        // overnight: the live rock names its seats. The giant host anemone on the spire's top shelf, the pink bubble
        // tips where they show best; each found by dropping onto the rock from above the named point.
        func seatOn(_ at: SIMD3<Float>) -> (p: SIMD3<Float>, n: SIMD3<Float>)? {
            var q = SIMD3<Float>(at.x, sandHeight(at.x, at.z) + at.y, at.z)
            // started inside the rock: climb out first (the seat is the top of that piece)
            for _ in 0..<60 { let d = sc.exactDistance(to: q); if d > 0.5 { break }; q.y += max(0.3, -d + 0.5) }
            for _ in 0..<80 {
                let d = sc.exactDistance(to: q)
                if d < 0.15 { return (q, sc.normal(at: q)) }
                q.y -= max(0.1, d * 0.9)
                if q.y < sandHeight(q.x, q.z) { return nil }
            }
            return nil
        }
        if let lr = sc.liveRock, density > 0 {
            if let hs = lr.spec.hostSeat, let D = comp.reefHost, let seat = seatOn(hs) {
                let up = simd_normalize(seat.n * 0.2 + SIMD3(0, 1, 0) * 0.8)
                let sink: Float = 1.2
                let c = addAnemone(seat: seat.p, up: up, diameter: D, sink: sink, species: "host_giant", medium: medium, dense: 300)
                let look = AnemoneLook.named("host_giant")
                let Lm = D * (look.length.lowerBound + look.length.upperBound) * 0.5 * 1.0
                let discTop = c.node.simdPosition + up * (min(look.stalkH * D, 0.05 * D) + 0.2 + D * look.dome)
                let centre = discTop + up * (Lm * 0.38)
                hostCrown = (discTop, up, look.discR * D, look.discR * D + Lm * 0.75, Lm, centre)
                // the scene's `hostAnemone` (clownfish nestling, sleeve exclusion): the tentacle mass, its inner part
                host = (centre, 6)   // (6: the sleeve leaning on the spire may pass within 9 cm of the centre)
                taken.append((seat.p, D * 0.45))
                placed += 1
            }
            for show in lr.spec.showSeats where placed < nAnem {
                guard let seat = seatOn(show.at) else { continue }
                let up = simd_normalize(seat.n * 0.3 + SIMD3(0, 0.75, 0.08))
                addAnemone(seat: seat.p, up: up, diameter: show.diameter * (density < 0.9 ? 0.95 : 1), sink: 1.6 + 0.035 * show.diameter, species: show.species, medium: medium)
                taken.append((seat.p, show.diameter * 0.42))
                placed += 1
            }
        }
        var rej2 = [0, 0, 0, 0]
        var meshNames = ["bta_rose", "bta_green", "magnifica", "sebae"]
        for i in stride(from: meshNames.count - 1, to: 0, by: -1) { meshNames.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
        // AQ_REEF_SPECIES=bta_rose,sebae: force the species in seat order (look development)
        if let f = ProcessInfo.processInfo.environment["AQ_REEF_SPECIES"] { meshNames = f.split(separator: ",").map(String.init) }
        // three passes: first only seats no resting sleeve can hide (outside every resolved spot's sleeve volume at
        // the scene's sleeve size) and at least 30 cm along the glass from an anemone already placed, so two or more
        // stay in view whatever stands at the spots and they do not bunch on one side; then unhidden ones closer
        // together; then the rest
        // which lean spots' resting sleeves would hide a seat from the couch (one sleeve stands in the tank at a time)
        func hidingSpots(_ p: SIMD3<Float>) -> Set<Int> {
            var out = Set<Int>()
            for (i, sp) in sc.landingSpots.enumerated() where sp.kind.leans {
                let n0 = SIMD3<Float>(sin(sp.yaw), 0, cos(sp.yaw))
                let r = simd_normalize(simd_cross(SIMD3(0, 1, 0), n0))
                let u = -n0 * cos(sp.leanAngle) + SIMD3(0, 1, 0) * sin(sp.leanAngle)
                let n = simd_normalize(simd_cross(r, u))
                for q in [p + SIMD3(0, 1, 0), p + SIMD3(0, 5, 0)] {
                    let d = camTrue - q, den = simd_dot(d, n)
                    guard abs(den) > 1e-5 else { continue }
                    let t = simd_dot(sp.base - q, n) / den
                    guard t > 0, t < 1 else { continue }
                    let hit = q + d * t - sp.base
                    let x = simd_dot(hit, r), y = simd_dot(hit, u)
                    if abs(x) < sc.sleeveSide / 2 + 3 && y > -3 && y < sc.sleeveSide + 3 { out.insert(i) }
                }
            }
            return out
        }
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil {
            var hist = [0, 0, 0, 0, 0], vol = 0
            for st in seats { hist[min(4, hidingSpots(st.p).count)] += 1
                if sc.inFrontOfSleeve(st.p + SIMD3(0, 6, 0), margin: 3) { vol += 1 } }
            print("reef: seats hidden by 0/1/2/3/4+ spots \(hist), in a sleeve volume \(vol) of \(seats.count)")
        }
        var hiddenUsed = Set<Int>()
        var passLog: [Int] = []
        // pass 0: no sleeve can hide it, spread along the glass; 1: no sleeve can hide it; 2: no spot whose sleeve hides it
        // hides another anemone (so with one sleeve in the tank at most one anemone is hidden); 3: the rest
        for pass in 0..<4 { for st in seats where placed < nAnem {
            if taken.contains(where: { simd_distance($0.0, st.p) < 0.01 }) { continue }
            let hs = hidingSpots(st.p)
            // the last resort only to reach two anemones: a third that shares a sleeve with another is left out
            if pass == 3 && placed >= 2 && !comp.marine { break }   // round 4c: a reef may have them behind an album too
            let hostTurn = comp.reefHost != nil && host == nil
            if pass < 3 && !(hostTurn && comp.reefHostAt != nil) {
                // the crown must not reach through a resting sleeve (behind its plane, on the support stone, is fine)
                if sc.inFrontOfSleeve(st.p + SIMD3(0, 6, 0), margin: 3) { continue }
                if pass < 2 && !hs.isEmpty { continue }
                if pass == 2 && !hs.isDisjoint(with: hiddenUsed) { continue }
                if pass == 0 && taken.contains(where: { abs($0.0.x - st.p.x) < 25 }) { continue }
            }
            // round 4c: the host anemone first, in the best seat that holds it (a magnificent, `comp.reefHost` across)
            let hostNow = comp.reefHost != nil && host == nil
            // overnight: torch corals and bigger anemones (owner: "I would like the anemones to be bigger"); the pink
            // bubble tips have their own seats on the live rock
            let marineMix = sc.liveRock != nil
                // (anemones pass: no toadstool or xenia, they read as cups and bare cylinders)
                // (critters2 round 2, 2026-11-21: the four "mushroom" corals are out. Two outside reviews in a row could
                // not tell what they were: "a flat orange paper cut-out" (2/10), then after a rebuild as domed caps "an
                // orange-red lump on the rock ... it looks painted on" (3/10). To put them back, restore the entries:
                // ["torch", "bta_orange", "gsp", "bta_purple", "mushroom", "torch", "bta_green", "sebae", "mushroom",
                //  "gsp", "bta_cream", "torch", "mushroom", "bta_orange", "gsp", "bta_purple", "mushroom", "torch"];
                // their look, `AnemoneLook.named("mushroom")`, is kept.)
                ? ["torch", "bta_orange", "gsp", "bta_purple", "torch", "bta_green", "sebae",
                   "gsp", "bta_cream", "torch", "bta_orange", "gsp", "bta_purple", "torch"]
                : ["bta_rose", "toadstool", "bta_orange", "gsp", "mushroom", "sebae", "xenia", "bta_green", "mushroom", "bta_purple",
                   "gsp", "bta_cream", "mushroom", "xenia", "bta_rose", "magnifica", "gsp", "bta_orange", "mushroom", "toadstool", "bta_purple", "xenia"]
            let name = hostNow ? "magnifica" : (comp.marine ? marineMix[(placed - (comp.reefHost != nil ? 1 : 0)) % marineMix.count] : meshNames[placed % meshNames.count])
            // magnificent anemones are the big ones; bubble tips 17 to 22 cm (reef: 19 to 27)
            var D: Float = hostNow ? comp.reefHost! : (comp.marine ? rng.range(19, 27) : (name == "magnifica" ? rng.range(25, 29) : rng.range(21, 26)))
            if !hostNow && comp.marine {
                switch name {
                case "toadstool": D = rng.range(18, 23)
                case "xenia": D = rng.range(12, 16)
                case "gsp": D = rng.range(14, 19)
                case "mushroom": D = rng.range(5.5, 7.5)   // critters2: real Discosoma size (was 9 to 13, read as a paper cut-out)
                case "torch": D = rng.range(14, 19)
                default: break
                }
            }
            guard free(st.p, comp.marine ? D * 0.3 + 0.5 : D * 0.42 + 2) else { rej2[0] += 1; continue }   // a reef crowds them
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
            // on the sand the column goes down into it: only the disc rim lies on the grains (a band of column read as a pot)
            if low { sink += 0.05 * D }
            // the open crown must clear the stone: a ring at the crown's edge, a few cm above the disc, out of rock on
            // eight of ten sides (a crown leaning into a face pushed tentacle tips through it)
            var clearSides = 0
            for k in 0..<10 {
                let ang = Float(k) / 10 * 2 * .pi
                let q = st.p + up * (4 - sink) + (t1 * cos(ang) + t2 * sin(ang)) * (D * 0.46)
                if sc.exactDistance(to: q) > 0.4 { clearSides += 1 }
            }
            guard clearSides >= 8 else { rej2[3] += 1; continue }
            // and no rock knob may come up through the disc: the space just over the disc (centre and a ring at a
            // fifth of D) must be open water
            var knob = false
            for hh in [Float(2.0), 4.0] {
                if sc.exactDistance(to: st.p + up * hh) < 0.2 { knob = true }
                for k in 0..<6 where hh > 3 {
                    let ang = Float(k) / 6 * 2 * .pi
                    if sc.exactDistance(to: st.p + up * hh + (t1 * cos(ang) + t2 * sin(ang)) * (D * 0.15)) < 0.2 { knob = true }
                }
            }
            guard !knob else { rej2[3] += 1; continue }
            // (anemones pass: the foot goes a little deeper, so the disc's rim lies on the rock)
            let anem = !["gsp", "mushroom", "toadstool", "xenia"].contains(name)
            addAnemone(seat: st.p, up: up, diameter: D, sink: sink + (anem ? 0.035 * D : 0), species: name, medium: medium)
            if hostNow { host = (st.p + up * (3 - sink), D / 2) }
            hiddenUsed.formUnion(hs)
            passLog.append(pass)
            taken.append((st.p, D * 0.42))
            placed += 1
        } }
        if ProcessInfo.processInfo.environment["AQ_REEF_LOG"] != nil { print("reef: anemone seats rejected (near another, sleeve, wall, unsupported) \(rej2), placed in passes \(passLog)") }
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
        // zoanthids (experimental): one colony on a stone face turned to the room, in view
        if (AquariumReef.zoanthidsEnabled || comp.marine) && density > 0.3 {
            var zoaPlaced = 0
            for a in anchors {
                let n = simd_normalize(a.n)
                let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
                guard n.z > 0.35, n.y > 0.1, hgt > 3, hgt < 26, a.p.z > -40, usable(a.p, clear: 6), free(a.p, 8),
                      open(a.p, n, 3), visible(a.p + n * 1.5), !sc.inFrontOfSleeve(a.p, margin: 4) else { continue }
                addZoanthids(at: a.p, normal: n, medium: medium)
                taken.append((a.p, 7))
                // round 4e: a reef has mats of them on many faces (low down and at the front, large on screen)
                zoaPlaced += 1
                if !comp.marine || zoaPlaced >= Int(7 * max(0.6, density)) { break }
            }
        }
        // round 4e: one or two purple sea fans standing on rock tops in marine layouts, out of the album's way
        if comp.marine && comp.reefAnemones ?? 0 > 0 {
            var fansPlaced = 0
            for a in anchors where fansPlaced < 2 {
                let n = simd_normalize(a.n)
                let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
                guard n.y > 0.5, hgt > 4, hgt < 40, a.p.z > -50, a.p.z < -12, abs(a.p.x) > 24, abs(a.p.x) < 64,
                      free(a.p, 4), !sc.inFrontOfSleeve(a.p, margin: 4),
                      fans.allSatisfy({ abs($0.node.simdPosition.x - a.p.x) > 30 }) else { continue }
                addSeaFan(at: a.p, height: rng.range(24, 32), medium: medium)
                taken.append((a.p, 9))
                fansPlaced += 1
            }
        }
        // feather dusters: out of crevices low on the stones, facing out and up, in twos and threes
        // (anemones pass: the feather dusters read as grey fluff in the freshwater tanks; a reef keeps them)
        let nWormSites = comp.marine ? max(0, Int((6 * density).rounded())) : 0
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
        // (the live rock: one, on its named seat, else a lit front face at mid height, in view, with room for its spines)
        var lrUrch = sc.liveRock != nil
        if let us = sc.liveRock?.spec.urchinSeat, density > 0.3, let seat = seatOn(us) {
            addUrchin(at: seat.p + seat.n * 0.25, up: seat.n, scale: rng.range(0.95, 1.1), medium: medium)
            taken.append((seat.p, 10))
            lrUrch = false
        }
        let nUrch = sc.liveRock != nil ? (lrUrch && density > 0.3 ? 1 : 0) : max(0, Int((2 * density).rounded()))
        var u = 0
        for a in anchors where u < nUrch {
            let n = simd_normalize(a.n)
            let hgt = a.p.y - sandHeight(a.p.x, a.p.z)
            if lrUrch {
                guard n.y > 0.35, n.z > -0.2, hgt > 2, hgt < 30, a.p.z > -46, usable(a.p, clear: 8), free(a.p, 10),
                      open(a.p, n, 6), visible(a.p + n * 4), !sc.inFrontOfSleeve(a.p, margin: 4) else { continue }
            } else {
                guard n.y > 0.55, hgt < 14, usable(a.p, clear: 9), free(a.p, 12), open(a.p, n, 6) else { continue }
            }
            addUrchin(at: a.p + n * 0.25, up: n, scale: rng.range(0.95, 1.1), medium: medium)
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
        if creatures.contains(where: { $0.kind == .zoanthid }) { print("Aquarium: reef includes a zoanthid colony (experimental)") }
    }

    func frame(_ up: SIMD3<Float>, spin: Float) -> simd_quatf {
        let q = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(up))
        return q * simd_quatf(angle: spin, axis: SIMD3(0, 1, 0))
    }

    @discardableResult
    func attach(_ m: AQMesh, kind: Kind, at p: SIMD3<Float>, up: SIMD3<Float>, size: Float, trans: SIMD3<Float>, rough: Float,
                feather: Float, glow: Float, medium: AquariumMedium, orientation: simd_quatf? = nil,
                fragment: String = AQPlantShaders.fragment, surface: String = AQReefShaders.surface) -> Creature {
        let g = m.geometry()
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.isDoubleSided = true
        mat.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        mat.roughness.contents = NSNumber(value: rough)
        mat.metalness.contents = NSNumber(value: 0)
        medium.apply(to: mat, fragment: fragment, extra: [.geometry: AQReefShaders.geometry, .surface: surface])
        mat.setValue(NSValue(scnVector3: SCNVector3(trans)), forKey: "aq_trans")
        mat.setValue(NSNumber(value: feather), forKey: "aq_feather")
        mat.setValue(NSNumber(value: glow), forKey: "aq_glow")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_state")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_flowL")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 1)), forKey: "aq_mouth")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_toward")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_push")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_surge")
        mat.setValue(NSValue(scnVector3: SCNVector3(1, 1, 1)), forKey: "aq_wband")
        mat.setValue(NSNumber(value: 6), forKey: "aq_wbandN")
        mat.setValue(NSNumber(value: Float(kind == .anemone ? 0 : (kind == .worm ? 1 : (kind == .urchin ? 2 : (kind == .zoanthid ? 4 : 3))))), forKey: "aq_kind")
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
        let tk = rng.range(0.8, 0.92)
        // matte wet skin, warmer and a little darker than the bake (it read as a dry, glossy shell)
        let mat = meshMaterial(a, kind: 5, trans: SIMD3(0.04, 0.03, 0.01), glow: 0, coat: 0.08, tint: SIMD3(tk, tk * 0.86, tk * 0.7), medium: medium)
        mat.clearCoatRoughness.contents = NSNumber(value: 0.5)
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
        let tubeL = s * rng.range(1.5, 3.0), tubeR = s * 0.33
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
        let nRad = Int(rng.range(60, 80) * max(0.7, density))
        let Lr = s * rng.range(3.2, 4.4)
        let ph = rng.unit()
        for i in 0..<nRad {
            let half = i % 2
            let a = (Float(i / 2) / Float(nRad / 2)) * .pi * 0.92 + Float(half) * .pi + rng.gauss() * 0.04
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            let open = rng.range(0.48, 0.68)
            let root = tubeTop + out * tubeR * 0.7
            var rows = [UInt32]()
            let n = density >= 0.9 ? 7 : 5
            for j in 0...n {
                let h = Float(j) / Float(n)
                let ang = open * (0.7 + 1.1 * h * h * h)        // a funnel, curling outward toward the tip
                let q = root + (out * sin(ang) + SIMD3(0, cos(ang), 0)) * (Lr * h)
                let tdir = simd_normalize(out * sin(ang) + SIMD3(0, cos(ang), 0))
                let side = simd_normalize(simd_cross(tdir, out))
                let w = s * 0.30 * (1 - 0.5 * h)
                let col = c2 * rng.range(0.9, 1.05) * (0.55 + 0.45 * aqSmoothstep(0, 0.3, h))   // bands: surface shader (aq_wband)
                let nrm = simd_normalize(simd_cross(side, tdir))
                rows.append(m.add(q - side * w * 0.5, nrm, SIMD2(0, h * 30), SIMD4(col, 1), h: max(0.001, h), phase: ph + Float(i) * 0.013, root: root, amp: Lr * 0.12))
                m.add(q + side * w * 0.5, nrm, SIMD2(1, h * 30), SIMD4(col, 1), h: max(0.001, h), phase: ph + Float(i) * 0.013, root: root, amp: Lr * 0.12)
            }
            for j in 0..<n { let a0 = rows[j], b0 = rows[j + 1]; m.quad(a0, a0 + 1, b0, b0 + 1) }
        }
        let c = attach(m, kind: .worm, at: p, up: up, size: s, trans: SIMD3(0.55, 0.42, 0.10), rough: 0.62, feather: 1, glow: 0, medium: medium)
        // the shader folds the crown into the tube mouth: hand it over (local)
        c.material.setValue(NSValue(scnVector4: SCNVector4(tubeTop.x, tubeTop.y, tubeTop.z, Lr)), forKey: "aq_mouth")
        c.material.setValue(NSValue(scnVector3: SCNVector3(c1 / c2)), forKey: "aq_wband")
        c.material.setValue(NSNumber(value: rng.range(5, 8)), forKey: "aq_wbandN")
        obstacles.append(AquariumStemObstacle(base: p, height: tubeL + Lr, radius: Lr * 0.8, softness: 0.3))
    }

    // MARK: - Urchin

    /// Overnight rebuild (owner: "the spikes are so jagged that they're almost see-through... the colour is pretty
    /// lame"): a long-spined Diadema. A deep black-purple test with five rows of iridescent blue points and the orange
    /// ring round the anal cone; 170 to 290 fine, smooth, tapering spines (6 sided, 7 rings), long and radiating above
    /// the equator, short underneath, glossy black-violet with a thin-film blue sheen on the silhouette. The shader
    /// keeps every spine at least two thirds of a pixel wide (no shimmering, no see-through stipple) and pivots each one
    /// rigidly in its socket: a slow wander of its own, the flow, and all of them turning toward a disturbance. It
    /// creeps slowly over the rock (a few centimetres a minute). The extra fine spines are the dense layer.
    private func addUrchin(at p: SIMD3<Float>, up: SIMD3<Float>, scale s: Float, medium: AquariumMedium) {
        var m = AQMesh(); m.withSway = true
        var md = AQMesh(); md.withSway = true
        let R = 3.1 * s
        let ico = AquariumScape.icosphere(4)
        let base = UInt32(m.vertexCount)
        let seed = UInt32(truncatingIfNeeded: rng.next())
        func testPoint(_ v: SIMD3<Float>) -> SIMD3<Float> {
            let bump = AQNoise3.value(v * 9, seed: seed) * 0.03 + aqSmoothstep(0.55, 0.8, AQNoise3.value(v * 16, seed: seed &+ 3)) * 0.03
            return SIMD3<Float>(v.x * R, max(v.y, -0.55) * R * 0.66 + R * 0.38, v.z * R) * (1 + bump)
        }
        for v in ico.v {
            let ang = atan2(v.z, v.x)
            // five ambulacral rows of iridescent blue points (uv.x -1 marks them for the surface shader)
            let row = aqSmoothstep(0.93, 0.99, cos(ang * 5))
            let dots = aqSmoothstep(0.55, 0.85, sin(v.y * 26 + ang * 0.5)) * row * aqSmoothstep(-0.2, 0.3, v.y) * (1 - aqSmoothstep(0.85, 0.95, v.y))
            var c = SIMD3<Float>(0.020, 0.010, 0.030) * (0.8 + 0.4 * AQNoise3.value(v * 14, seed: seed &+ 3))
            // the orange ring round the anal cone at the top, the cone itself dark
            let ringK = aqSmoothstep(0.90, 0.94, v.y) * (1 - aqSmoothstep(0.965, 0.985, v.y))
            c = simd_mix(c, SIMD3(0.85, 0.30, 0.04), SIMD3(repeating: ringK))
            c = simd_mix(c, SIMD3(0.06, 0.20, 0.55), SIMD3(repeating: dots))
            m.add(testPoint(v), v, SIMD2(dots > 0.3 ? -1 : 0, 0), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, 0.5, 0), amp: 0)
        }
        for i in stride(from: 0, to: ico.f.count, by: 3) { m.tri(base + ico.f[i], base + ico.f[i + 1], base + ico.f[i + 2]) }
        let rich = density >= 0.9
        let nsCore = Int(140 * max(0.75, density))
        let nsDense = Int(100 * max(0.75, density))
        let sides = 6
        let hsRings: [Float] = [0, 0.08, 0.22, 0.42, 0.64, 0.84, 0.95]
        func spine(_ into: inout AQMesh, n0: SIMD3<Float>, lengthK: Float, widthK: Float) {
            // (critters2: an outside reviewer read the even golden-spiral spines as "evenly spaced rods ... looks built":
            // each spine leans further off its socket's normal, and they vary more in length)
            let d = simd_normalize(n0 + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 0.2 + SIMD3(0, 0.12, 0))
            let root = testPoint(n0) * 0.96
            let low = aqSmoothstep(0.15, -0.45, n0.y)
            let L = s * rng.range(5.0, 13) * (1 - 0.8 * low) * lengthK * (rng.unit() < 0.18 ? rng.range(0.4, 0.7) : 1)
            let w: Float = 0.19 * s * widthK * rng.range(0.85, 1.15)
            let side = simd_normalize(simd_cross(d, abs(d.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
            let bin = simd_cross(d, side)
            let ph = rng.unit()
            let tone = rng.range(0.8, 1.2)
            var rows = [UInt32]()
            for h in hsRings {
                rows.append(UInt32(into.vertexCount))
                let rad = w * (1 - 0.5 * h)
                // black-violet, a faint paler band near the root (juvenile banding all but gone), tips a touch paler
                let c = SIMD3<Float>(0.030, 0.016, 0.045) * tone * (1 + 0.6 * aqSmoothstep(0.7, 1, h)) + SIMD3<Float>(0.02, 0.012, 0.03) * aqSmoothstep(0.1, 0.0, abs(h - 0.12))
                for k in 0..<sides {
                    let ak = Float(k) / Float(sides) * 2 * .pi
                    let nn = side * cos(ak) + bin * sin(ak)
                    into.add(root + d * (L * h) + nn * rad, nn, SIMD2(max(0.001, rad), h), SIMD4(c, 1), h: max(0.001, h), phase: ph, root: root, amp: L)
                }
            }
            let tip = into.add(root + d * L, d, SIMD2(0.004, 1), SIMD4(SIMD3<Float>(0.05, 0.03, 0.07) * tone, 1), h: 1, phase: ph, root: root, amp: L)
            for j in 0..<(rows.count - 1) { for k in 0..<sides {
                let k1 = (k + 1) % sides
                into.quad(rows[j] + UInt32(k), rows[j] + UInt32(k1), rows[j + 1] + UInt32(k), rows[j + 1] + UInt32(k1))
            } }
            let lr = rows[rows.count - 1]
            for k in 0..<sides { into.tri(lr + UInt32(k), lr + UInt32((k + 1) % sides), tip) }
        }
        // spines over the body (golden spiral), down to just under the equator
        for i in 0..<nsCore {
            let f = (Float(i) + 0.5) / Float(nsCore)
            let y = 1 - f * 1.35
            let rr = sqrt(max(0, 1 - y * y))
            let a = Float(i) * 2.39996 + rng.gauss() * 0.25
            spine(&m, n0: simd_normalize(SIMD3(cos(a) * rr, y, sin(a) * rr)), lengthK: 1, widthK: 1)
        }
        for i in 0..<nsDense {
            let f = (Float(i) + 0.5) / Float(nsDense)
            let y = 1 - f * 1.4
            let rr = sqrt(max(0, 1 - y * y))
            let a = Float(i) * 2.39996 + 1.2
            spine(&md, n0: simd_normalize(SIMD3(cos(a) * rr, y, sin(a) * rr)), lengthK: 0.62, widthK: 0.75)
        }
        // tube feet: short translucent threads with a darker sucker, round the lower body (they hold it to the rock)
        for _ in 0..<Int(30 * max(0.6, density)) {
            let a = rng.range(0, 6.28), y = rng.range(-0.55, 0.1)
            let rr = sqrt(max(0, 1 - y * y))
            let n0 = SIMD3<Float>(cos(a) * rr, y, sin(a) * rr)
            let root = testPoint(n0)
            let d = simd_normalize(n0 + SIMD3(rng.gauss(), rng.gauss() - 0.6, rng.gauss()) * 0.3)
            let L = s * rng.range(0.6, 1.3)
            let side = simd_normalize(simd_cross(d, SIMD3(0.3, 0.9, 0.2))), bin = simd_cross(d, side)
            let ph = rng.unit()
            var rows = [UInt32]()
            for (h, c) in [(Float(0), SIMD3<Float>(0.06, 0.03, 0.06)), (0.85, SIMD3<Float>(0.12, 0.07, 0.11)), (1, SIMD3<Float>(0.04, 0.02, 0.04))] {
                rows.append(UInt32(m.vertexCount))
                let rad = 0.03 * s * (h > 0.95 ? 1.8 : 1)
                for k in 0..<4 {
                    let ak = Float(k) / 4 * 2 * .pi
                    let nn = side * cos(ak) + bin * sin(ak)
                    m.add(root + d * (L * h) + nn * rad, nn, SIMD2(rad, h), SIMD4(c, 1), h: max(0.001, h), phase: ph, root: root, amp: L)
                }
            }
            for j in 0..<2 { for k in 0..<4 {
                let k1 = (k + 1) % 4
                m.quad(rows[j] + UInt32(k), rows[j] + UInt32(k1), rows[j + 1] + UInt32(k), rows[j + 1] + UInt32(k1))
            } }
        }
        let c = attach(m, kind: .urchin, at: p, up: up, size: s, trans: SIMD3(0.03, 0.02, 0.04), rough: 0.3, feather: 0, glow: 0.35, medium: medium,
                       fragment: AQShaders.mediumFragment, surface: AQReefShaders.urchinSurface)
        c.material.clearCoat.contents = NSNumber(value: 0.25)
        c.material.clearCoatRoughness.contents = NSNumber(value: 0.3)
        if md.vertexCount > 0 {
            let g = md.geometry()
            g.materials = [c.material]
            let dn = SCNNode(geometry: g)
            dn.name = "reef.urchin.dense"
            dn.boundingBox = c.node.boundingBox
            c.node.addChildNode(dn)
            denseNodes.append(dn)
            triangleCount += md.triangleCount
            drawCalls += 1
        }
        _ = rich
        // the creep: a slow wander over the rock face (kept on the rock by the field)
        c.creeps = true
        c.creepLift = 0.25
        c.baseOrient = c.node.simdOrientation
        c.creepT1 = simd_normalize(simd_cross(up, SIMD3(0, 0, 1)))
        c.creepT2 = simd_cross(up, c.creepT1)
        c.creepA = 2.5
        c.creepW = SIMD2(2 * .pi / rng.range(260, 340), 2 * .pi / rng.range(380, 460))
        obstacles.append(AquariumStemObstacle(base: p, height: R * 2 + 10 * s, radius: R + 10 * s, softness: 0))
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
        lastPushers = pushers
        if !denseMasked {
            // after the scene marked everything reflected: the dense layers stay out of the mirror passes
            for n in denseNodes { n.categoryBitMask &= ~AquariumScene.reflectedCategory }
            denseMasked = true
        }
        swayFans(time: time)
        if simTime < 0 || time < simTime - 1e-6 {
            simTime = 0
            for (c, s0) in zip(creatures, stateAtZero) { c.r = s0.0; c.memory = s0.1; c.hold = s0.2; c.toward = .zero; c.lastKnock = -1; c.knockRelease = nil }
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
            c.set(NSValue(scnVector4: SCNVector4(lf.x, lf.y, lf.z, 0)), "aq_flowL")
            let lt = c.node.simdOrientation.inverse.act(c.toward)
            c.set(NSValue(scnVector4: SCNVector4(c.r, t, c.phase, c.breathe)), "aq_state")
            if (c.kind == .starfish && c.mesh) || c.creeps, let sc = scape {
                // the creep: a slow Lissajous wander over the stone face, turning a little with it, kept on the stone
                let a = c.phase * 6.28
                var pos = c.centre + c.creepT1 * (c.creepA * sin(c.creepW.x * t + a)) + c.creepT2 * (c.creepA * sin(c.creepW.y * t + 2 * a))
                pos -= c.up * (sc.exactDistance(to: pos) - c.creepLift)
                c.node.simdPosition = pos
                c.node.simdOrientation = simd_quatf(angle: 0.18 * sin(c.creepW.x * 0.6 * t + a), axis: c.up) * c.baseOrient
            }
            if c.kind == .anemone {
                // the nearest body within reach, in the animal's frame, bends the tentacles away (radius 0: none)
                var best: (SIMD3<Float>, Float)? = nil
                var bd: Float = .greatestFiniteMagnitude
                for p in lastPushers {
                    let d = simd_distance(p.position, c.centre) - p.radius
                    let reach = c.maxClose < 1 ? (hostCrown?.crownRadius ?? 14 * c.size) : 14 * c.size
                    if d < reach && d < bd { bd = d; best = (p.position, p.radius) }
                }
                if let (pp, pr) = best {
                    let lp = c.node.simdOrientation.inverse.act(pp - c.node.simdPosition)
                    c.set(NSValue(scnVector4: SCNVector4(lp.x, lp.y, lp.z, max(1, pr))), "aq_push")
                } else { c.set(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), "aq_push") }
            }
            if c.kind == .urchin { c.material.setValue(NSValue(scnVector4: SCNVector4(lt.x, lt.y, lt.z, 0)), forKey: "aq_toward") }
        }
    }

    private func step(_ h: Float, at time: Double, disturbances: [AquariumDisturbance], pushers: [AquariumPlantPusher]) {
        for (ci, c) in creatures.enumerated() where c.kind != .starfish {
            // round 5: a knock shuts every one of them when the wave reaches it and holds it shut until the fright clock lets go
            for d in disturbances where d.time > c.lastKnock {
                guard let g = d.glassTap else { continue }
                if time >= d.time + Double(simd_distance(c.centre, g.knock) / max(50, g.sweepSpeed)) + Double(c.latency) {
                    c.lastKnock = d.time
                    c.knockRelease = frightClock?(1000 + ci, AquariumScene.boldness(id: 1000 + ci)) ?? (d.time + 7)
                }
            }
            let held = (c.knockRelease ?? 0) > time
            // stimulus: a disturbance arriving now (pressure wave ~2 m/s plus the animal's latency), a body close by
            var stim: Float = 0
            var dirSum = SIMD3<Float>.zero
            for d in disturbances {
                let d = d.felt(at: c.centre)   // tap the glass (AquariumTapGlass.swift): every creature flinches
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
                // the host anemone does not flinch at every fish over it: only a body touching the crown
                if c.maxClose < 1, let hc = hostCrown {
                    let dc = simd_distance(p.position, hc.centre) - p.radius
                    if dc < hc.crownRadius * 0.55 { stim = max(stim, 0.6 * (1 - max(0, dc) / (hc.crownRadius * 0.55))) }
                    continue
                }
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
                // a hard stimulus (a landing close by) shuts it and holds it shut a few seconds; a light one is a flinch.
                // Closing takes about a second (the tentacles' own thresholds stagger it), reopening 10 to 20 s.
                c.memory = max(c.memory * exp(-h / 1.6), stim)
                if stim > 0.45 { c.hold = max(c.hold, c.holdDur * 0.8) }
                c.hold = max(0, c.hold - h)
                var target = min(1, c.memory * 1.9) + 0.02 * (1 + sin(Float(time) * 0.21 + c.phase * 6))
                if c.hold > 0 || held { target = 1 }
                target = min(target, c.maxClose)
                if c.pulse > 0 && !held { target = max(target, 0.42 * (0.5 + 0.5 * sin(Float(time) * 2 * .pi / c.pulse + c.phase * 6.28))) }
                let k: Float = target > c.r ? 2.2 : c.openK
                c.r += (target - c.r) * min(1, k * h)
            case .worm:
                // a strong stimulus snaps the crown into the tube and holds it there; a light one is a partial
                // flinch that opens again within a second or two
                if stim > 0.35 { c.hold = c.holdDur }
                c.memory = max(c.memory * exp(-h / 0.7), stim > 0.35 ? 0 : min(0.6, stim * 1.8))
                if c.hold > 0 || held {
                    c.r += (1 - c.r) * min(1, 18 * h)
                    if !held { c.hold -= h }
                } else if c.r < c.memory {
                    c.r += (c.memory - c.r) * min(1, 18 * h)
                } else {
                    c.r = max(c.memory, c.r - h / c.openDur)
                }
            case .urchin:
                if simd_length(dirSum) > 0.05 { c.toward = simd_normalize(dirSum) * min(1, simd_length(dirSum) * 2) }
                // held by a knock: the spines stay laid over, full, until released (then the usual slow ease)
                if held, simd_length(c.toward) > 0.05 { c.toward = simd_normalize(c.toward) } else { c.toward *= exp(-h / 9) }
                c.r = simd_length(c.toward)
            case .zoanthid:
                // shut fast on a close stimulus, hold, reopen slowly (each polyp's own threshold is in the shader)
                c.memory = max(c.memory * exp(-h / 1.2), stim)
                if stim > 0.4 { c.hold = max(c.hold, c.holdDur) }
                c.hold = max(0, c.hold - h)
                let target: Float = c.hold > 0 || held ? 1 : min(1, c.memory * 2)
                c.r += (target - c.r) * min(1, (target > c.r ? 4 : c.openK) * h)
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
    float4 aq_push;
    float4 aq_surge;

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
        // anemone (AquariumAnemone.swift). uv0.x = tentacle id + around; sw = (h, local radius); am = (length, root y).
        float2 uv0 = _geometry.texcoords[0];
        float tid = floor(uv0.x);
        float tph = fract(tid * 0.618034 + aq_state.z);
        float rr = r * r * (3.0 - 2.0 * r);
        float br = 0.5 + 0.5 * sin(t * aq_state.w + aq_state.z * 6.2832);
        // closing: everything moves onto a knobbly ball over the seat (aq_mouth: disc radius, disc top y)
        float Rd = max(aq_mouth.x, 0.5);
        float ang = atan2(P.z, P.x);
        float Rk = 0.6 * Rd;
        float3 bc = float3(0.0, aq_mouth.y + 0.15 * Rk, 0.0);
        if (am.x <= 0.0) {
            // column and disc
            float f = am.y;
            float th = (uv0.y < 0.0 && uv0.y > -1.5) ? (-uv0.y) * 1.75 : 1.75 + (1.0 - min(f, 1.0)) * 1.3;
            float wgt = (uv0.y < 0.0 && uv0.y > -1.5) ? 1.0 : smoothstep(0.45, 1.0, f);
            float knob = 1.0 + 0.07 * sin(ang * 5.0 + th * 4.0 + aq_state.z * 20.0) + 0.05 * sin(ang * 9.0 - th * 7.0 + aq_state.z * 7.0);
            float3 bp = bc + Rk * knob * float3(sin(th) * cos(ang), cos(th), sin(th) * sin(ang));
            P = mix(P, bp, rr * wgt);
            _geometry.normal = normalize(mix(_geometry.normal, normalize(bp - bc), rr * wgt));
            P.xz *= 1.0 + 0.02 * br * min(f, 1.0);
        } else {
            float L = am.x;
            float3 root = float3(rt.x, am.y, rt.y);
            // each tentacle has its own threshold: they go in unevenly and come out a few at a time, highest first
            float ai = 0.42 * fract(tph * 7.31 + 0.17);
            float ri = smoothstep(ai, ai + 0.55, r);
            float3 rel = P - root;
            float2 rxz = root.xz;
            float rth = min(1.0, length(rxz) / Rd) * 1.75;
            float rang = atan2(rxz.y, rxz.x);
            float3 bn = float3(sin(rth) * cos(rang), cos(rth), sin(rth) * sin(rang));
            float3 bp = bc + Rk * bn;
            float3 root2 = mix(root, bp, rr);
            // closed: a short, slightly deflated nub standing out of the ball along its surface normal, so the shut
            // anemone is a knobbly ball studded with tentacle tips; open: breathing
            float3 closedRel = bn * (h * L * (0.1 + 0.06 * fract(tph * 3.3))) + _geometry.normal * sw.y * 0.5;
            rel = mix(rel * (1.0 + 0.03 * br), closedRel, ri);
            float3 fold = float3(0.0);
            // the crown streams as one mass: a downstream lean, waves running through the crown along the flow,
            // each tentacle lagging root to tip with a beat of its own, the tip hooking now and then
            float fl = length(F);
            float3 fd = fl > 0.05 ? F / fl : float3(0.8, 0.0, 0.6);
            fd = normalize(float3(fd.x, 0.2 * fd.y, fd.z) + 0.0001);
            float3 pd = normalize(cross(fd, float3(0.0, 1.0, 0.0)) + 0.0001);
            float s = dot(rxz, fd.xz), q = dot(rxz, pd.xz);
            float spd = 1.0 + 0.06 * min(fl, 10.0);
            float w1 = sin(0.5 * s - t * 1.5 * spd + h * 2.2 + 0.7 * sin(q * 0.35 + t * 0.27));
            float w2 = sin(0.42 * q - t * 1.1 + h * 1.8 + tph * 1.5);
            float o1 = sin(t * (1.0 + 0.8 * fract(tph * 3.7)) + tph * 6.2832 - h * 3.0);
            float o2 = cos(t * (0.8 + 0.6 * fract(tph * 5.3)) + tph * 4.0 - h * 2.6);
            float lean = min(0.05 * fl, 0.35);
            // a big crown moves as one mass: less of each tentacle's own beat (aq_surge.w, coherence)
            float own = 1.0 - 0.65 * aq_surge.w;
            float3 disp = fd * (lean * (0.85 + 0.15 * w1) + 0.12 * w1) + pd * (0.08 * w2) + (pd * o1 + fd * o2) * (0.07 * own);
            // the surge (overnight): the water rocks to and fro through the crown and a wave runs across it, so the
            // tentacles on one side swing while the far side is still coming back; the tips lift on the forward stroke
            // (aq_surge: amplitude, rad/s, rad/cm, coherence)
            if (aq_surge.x > 0.0) {
                float sp = s, sq = q;
                float ph1 = aq_surge.y * t - aq_surge.z * sp - h * 1.4 + tph * 0.6 * own;
                float ph2 = aq_surge.y * 0.61 * t - aq_surge.z * 0.83 * sq + 1.7 - h * 1.1;
                float3 sg = fd * sin(ph1) + pd * (0.5 * sin(ph2)) + float3(0.0, 0.3, 0.0) * cos(ph1);
                disp += sg * aq_surge.x;
            }
            float hook = smoothstep(0.55, 1.0, h) * (0.5 + 0.5 * sin(t * 0.45 + tph * 12.0));
            disp *= L * pow(h, 1.7);
            disp += (float3(0.0, -0.5, 0.0) + fd * 0.4) * hook * L * 0.07;
            // a body close by bends them away (aq_push: local position, radius)
            if (aq_push.w > 0.0) {
                float3 dv = root2 + rel - aq_push.xyz;
                float d = length(dv);
                float k = smoothstep(aq_push.w + L, aq_push.w * 0.5, d);
                disp += dv / max(d, 0.5) * k * L * 0.45 * h * h;
            }
            // a tentacle pulled in (its own threshold, ri) no longer streams: the motion goes with it, not just with
            // the crown's average state
            disp *= (1.0 - 0.92 * rr) * (1.0 - ri);
            // keep the length: the bent vertex goes back onto the sphere of its rest distance from the root. (Fix,
            // "spider" spike: this was disp -= rel * |disp|^2 / (2 |rel|^2), unbounded as |rel| -> 0; a pulled-in
            // tentacle has |rel| under a centimetre while a passing shark's push still bent it, so single vertices
            // were thrown tens of centimetres out of the crown.)
            float rl = length(rel);
            float3 bent = rel + disp;
            float bl = length(bent);
            if (bl > 1e-3 && rl > 1e-3) { bent *= min(1.0, rl / bl); }
            // second line of defence: no vertex more than 0.6 L from where it rests, nor further than L from its root
            float3 off = bent - rel;
            float ol = length(off);
            float om = 0.6 * L;
            if (ol > om) { bent = rel + off * (om / ol); }
            float tl = length(bent);
            float tm = L * 1.05 + 1.5;
            if (tl > tm) { bent *= tm / tl; }
            P = root2 + bent + fold;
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
        // urchin (overnight): never thinner than two thirds of a pixel (uv0.x: the spine's radius here, cm), then each
        // spine pivots rigidly in its socket: a slow wander of its own, the flow, and a turn toward a disturbance
        if (am.x > 0.0) {
            float urR = _geometry.texcoords[0].x;
            if (urR > 0.0) {
                float4 urV = scn_node.modelViewTransform * float4(P, 1.0);
                float urVH = scn_frame.viewportSize.y > 1.0 ? scn_frame.viewportSize.y : 1080.0;
                float urPx = 2.0 * max(1.0, -urV.z) / (max(0.1, scn_frame.projectionTransform[1][1]) * urVH);
                float urWant = 0.75 * urPx;
                if (urR < urWant && h < 0.99) { P += _geometry.normal * (urWant - urR); }
            }
            float3 root = float3(rt.x, am.y, rt.y);
            float3 v = P - root;
            float3 vd = v / max(length(v), 0.0001);
            float wr = 0.22 + 0.45 * fract(ph * 7.7);
            float3 w = float3(sin(t * wr + ph * 6.2832), 0.6 * sin(t * wr * 0.73 + ph * 3.1), cos(t * wr * 0.81 + ph * 4.1)) * (0.05 + 0.04 * fract(ph * 3.3));
            w += cross(vd, aq_toward.xyz) * 0.55;
            w += cross(vd, F) * 0.006;
            float3 wv = cross(w, v);
            P = root + v + wv + 0.5 * cross(w, wv);
        }
    } else if (aq_kind > 3.5) {
        // zoanthids (AquariumReefZoanthids.swift): each polyp pinches shut into a nub at its own threshold
        float role = _geometry.texcoords[0].y;
        float3 ax = aq_toward.xyz;
        float3 base = float3(rt.x, am.y, rt.y);
        float H = am.x;
        float th0 = 0.3 * fract(ph * 5.3);
        float ri = smoothstep(th0, th0 + 0.6, r);
        float3 rel = P - base;
        float along = dot(rel, ax);
        float3 rad = rel - ax * along;
        if (role < 0.5) {
            along *= 1.0 - 0.45 * ri * clamp(along / max(H, 0.1), 0.0, 1.0);
            rad *= 1.0 - 0.4 * ri * clamp(along / max(H, 0.1), 0.0, 1.0);
        } else {
            rad *= 1.0 - 0.85 * ri;
            along = mix(along, H * 0.6, ri);
        }
        float3 zs = (F * 0.015 + float3(sin(t * 0.9 + ph * 6.2832), 0.0, cos(t * 0.7 + ph * 4.0)) * 0.035) * h * H * (1.0 - ri);
        P = base + ax * along + rad + zs;
    } else {
        // starfish: an arm tip lifts a few millimetres now and then, each in its own time
        float lift = pow(h, 3.0) * 0.35 * max(0.0, sin(t * 0.21 + ph * 31.4159));
        P.y += lift;
    }
    _geometry.position.xyz = P;
    """

    /// Overnight: the long-spined urchin. uv.x > 0 on spines and tube feet (the radius), -1 on the test's blue points.
    /// Glossy black-violet spines with a thin-film sheen at the silhouette (violet to blue as the angle changes) and
    /// the iridescent blue points glowing a little (more under actinic light, `aq_glow`).
    static let urchinSurface = """
    #pragma arguments
    float aq_feather;
    float aq_glow;
    float3 aq_wband;
    float aq_wbandN;

    #pragma body
    float2 urUV = _surface.diffuseTexcoord;
    float3 urN = normalize(_surface.normal), urV = normalize(_surface.view);
    float urNV = abs(dot(urN, urV));
    if (urUV.x > 0.0) {
        float3 urIri = 0.5 + 0.5 * cos(6.2832 * (float3(0.0, 0.33, 0.67) + urNV * 1.4 + urUV.y * 0.5 + 0.6));
        float urRim = pow(1.0 - urNV, 2.0);
        _surface.diffuse.rgb += urIri * float3(0.02, 0.02, 0.05) * urRim;
        _surface.emission.rgb += urIri * float3(0.12, 0.16, 0.5) * urRim * 0.15 * aq_glow;
        _surface.roughness = 0.5;
    } else if (urUV.x < -0.5) {
        _surface.emission.rgb += float3(0.10, 0.45, 1.0) * (0.3 + 0.7 * pow(1.0 - urNV, 1.5)) * aq_glow * 0.9;
        _surface.roughness = 0.2;
    } else {
        _surface.roughness = 0.45;
    }
    """

    /// Feather cut for the radioles (pinnules), fluorescent glow on anemone tips and bulbs (uv.x).
    static let surface = """
    #pragma arguments
    float aq_feather;
    float aq_glow;
    float3 aq_wband;
    float aq_wbandN;

    #pragma body
    float2 uv = _surface.diffuseTexcoord;
    if (aq_feather > 0.5) {
        // a radiole: a thin rachis and fine pinnules slanting out along it, thinning to the edge
        float side = abs(uv.x - 0.5) * 2.0;
        float pin = fract(uv.y * 2.4 - side * 0.9);
        float keep = side < 0.12 ? 1.0 : step(pin, 0.3 * (1.15 - side));
        if (keep < 0.5) { discard_fragment(); }
        // rings of colour across the crown (uv.y runs 0 to 30 along each radiole); dark at the base
        float wb = 0.5 + 0.5 * sin(uv.y / 30.0 * aq_wbandN * 6.2832);
        _surface.diffuse.rgb *= mix(aq_wband, float3(1.0), smoothstep(0.35, 0.65, wb));
    }
    // glow amount: uv.x on procedural creatures; on hybrid anemones (aq_feather < 0) only the procedural parts glow,
    // their uv.x runs 0.95 ... 0.99 in the white strip of the baked texture
    float rfGlow = aq_feather < -0.5 ? (uv.x > 0.94 ? (uv.x - 0.95) / 0.04 : 0.0) : uv.x;
    _surface.emission.rgb += _surface.diffuse.rgb * rfGlow * aq_glow;
    """
}
