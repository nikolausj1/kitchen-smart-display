import Foundation
import SceneKit
import simd

// Round 4: back-of-tank traffic. More fish live in the tank than are in view: with the black film and the
// water's haze the back of the tank is dark, so a fish that swims to the back fades into the murk and is gone,
// and others come out of it the same way. The mix in front of the glass changes slowly over minutes.
//
// - `AquariumCommunity`: the roster as data (species, how many exist, how many may be in view, how long a
//   visit lasts). `AquariumCast.install(community:)` builds every member and the swipe presets can pass
//   their own. A species added later registers a builder in `AquariumCast.speciesBuilders`.
// - `FishVisit`: one fish's leaving and arriving (its steering, its murk). Each brain embeds one per fish.
// - `FishShade`: darkens a fish's own material copies with its murk (the haze of the medium still adds
//   in front of it, so a fully murked fish at the back is the colour of the back glass behind it: no alpha,
//   no ghost, no pop).
// - `AquariumPopulation`: the manager. Once a second it decides, from seeded random streams and the scene
//   state only (deterministic), whether someone leaves or arrives.

/// A named list of species with counts (the swipe presets feed these).
public struct AquariumCommunity {
    public struct Member {
        /// Species key: "tetra", "angelfish", "puffer", "gourami", "pleco", or a key in `AquariumCast.speciesBuilders`.
        public var species: String
        /// Individuals that exist (in view or out at the back).
        public var count: Int
        /// How many may be in view at once. `lowerBound == count` makes it a resident that never leaves.
        public var inView: ClosedRange<Int>
        /// Seconds between changes of this member's wanted number in view (a visit's length).
        public var dwell: ClosedRange<Float>
        /// Schooling fish come and go in small groups (a school passing through); others one at a time
        /// (a pair as a pair).
        public var groupSize: ClosedRange<Int>
        /// Rough size on screen (tetra = 1), for the "never crowded" budget.
        public var weight: Float
        /// For members that come and go whole (a pair, a single fish): the share of the time they are in view.
        public var presence: Float
        public init(species: String, count: Int, inView: ClosedRange<Int>, dwell: ClosedRange<Float>,
                    groupSize: ClosedRange<Int> = 1...1, weight: Float = 1, presence: Float = 0.7) {
            self.species = species; self.count = count; self.inView = inView; self.dwell = dwell
            self.groupSize = groupSize; self.weight = weight; self.presence = presence
        }
        /// Comes and goes whole (all of it at once), not a few at a time.
        var whole: Bool { groupSize.lowerBound >= count || count == 1 }
    }
    public var name: String
    public var members: [Member]
    /// Screen budget (sum of weights in view) and the floor (never an empty tank).
    public var maxWeight: Float
    public var minWeight: Float
    public init(name: String, members: [Member], maxWeight: Float = 62, minWeight: Float = 18) {
        self.name = name; self.members = members; self.maxWeight = maxWeight; self.minWeight = minWeight
    }

    public func member(_ species: String) -> Member? { members.first { $0.species == species } }

    /// The standard planted community at 1.3x (round 4).
    public static let standard = AquariumCommunity(name: "planted", members: [
        Member(species: "tetra", count: 42, inView: 20...36, dwell: 50...140, groupSize: 4...9, weight: 1),
        Member(species: "angelfish", count: 2, inView: 0...2, dwell: 60...200, groupSize: 2...2, weight: 6, presence: 0.75),
        Member(species: "puffer", count: 1, inView: 0...1, dwell: 70...220, weight: 8, presence: 0.7),
        Member(species: "gourami", count: 2, inView: 0...2, dwell: 50...160, groupSize: 2...2, weight: 4, presence: 0.6),
        Member(species: "pleco", count: 1, inView: 1...1, dwell: 1e6...1e6, weight: 0),
    ])
    /// Everyone always in view (the round 3 behaviour; look development).
    public static let everyone = AquariumCommunity(name: "everyone", members: [
        Member(species: "tetra", count: 30, inView: 30...30, dwell: 1e6...1e6, weight: 1),
        Member(species: "angelfish", count: 2, inView: 2...2, dwell: 1e6...1e6, weight: 6),
        Member(species: "puffer", count: 1, inView: 1...1, dwell: 1e6...1e6, weight: 8),
        Member(species: "gourami", count: 2, inView: 2...2, dwell: 1e6...1e6, weight: 4),
        Member(species: "pleco", count: 1, inView: 1...1, dwell: 1e6...1e6, weight: 0),
    ])
}

public enum FishVisitState: Int { case present, leaving, away, arriving }

/// What a fish component offers the population manager (one per component; `i` indexes its fish).
public protocol AquariumVisitorGroup: AnyObject {
    var visitorCount: Int { get }
    func visitState(_ i: Int) -> FishVisitState
    /// Swim to `door` at the back, fade into the murk there, then be away (hidden, not simulated).
    func beginLeaving(_ i: Int, door: SIMD3<Float>)
    /// Come out of the murk at `door` and swim in toward `toward`.
    func beginArriving(_ i: Int, door: SIMD3<Float>, toward: SIMD3<Float>)
    /// Away at once (the starting line-up).
    func setAway(_ i: Int)
}

/// One fish's visit (embedded per fish by each brain).
public struct FishVisit {
    public var state: FishVisitState = .present
    /// 0 clear ... 1 gone into the dark at the back.
    public var murk: Float = 0
    var door = SIMD3<Float>.zero
    var toward = SIMD3<Float>.zero
    var clock: Float = 0
    public init() {}

    public var isAway: Bool { state == .away }
    /// Visible but on its way in or out: other fish should not react to it much.
    public var isVisiting: Bool { state == .leaving || state == .arriving }

    /// Advance the murk and give the steering (direction, speed in body lengths per second) while leaving or
    /// arriving; nil while present or away. `backZ` is the back glass (true cm, negative).
    public mutating func steer(position p: SIMD3<Float>, dt: Float, backZ: Float, cruiseBL: Float) -> (dir: SIMD3<Float>, speedBL: Float)? {
        switch state {
        case .present, .away: return nil
        case .leaving:
            clock += dt
            var to = door - p
            if simd_length(SIMD2(to.x, to.z)) < 8 {
                // at the door: keep swimming along the back glass (never hovering in place while it fades)
                door.x += (door.x > 0 ? -1 : 1) * 18
                to = door - p
            }
            // deep enough at the back, the murk closes over it; a fish that cannot get there fades anyway
            let deep = max(0, min(1, (backZ + 16 - p.z) / 12))
            murk = min(1, murk + dt * (deep * 0.42 + (clock > 22 ? 0.25 : 0)))
            if murk >= 1 { state = .away }
            return (simd_normalize(to + SIMD3(0, 1e-4, 0)), cruiseBL * (1.0 + 0.2 * murk))
        case .arriving:
            clock += dt
            let to = toward - p
            murk = max(0, murk - dt * (clock < 1.5 ? 0.15 : 0.32))
            if murk <= 0 && (simd_length(to) < 12 || clock > 9) { state = .present }
            return (simd_normalize(to + SIMD3(0, 1e-4, 0)), cruiseBL * 0.95)
        }
    }

    public mutating func leave(door: SIMD3<Float>) {
        guard state == .present || state == .arriving else { return }
        state = .leaving; self.door = door; clock = 0
    }
    public mutating func arrive(door: SIMD3<Float>, toward: SIMD3<Float>) {
        state = .arriving; self.door = door; self.toward = toward; clock = 0; murk = 1
    }
    public mutating func goAway() { state = .away; murk = 1 }
}

/// Darkens one fish's own material copies by its murk (multiply, a uniform: no shader change).
public final class FishShade {
    private var mats: [(SCNMaterial, SIMD3<Float>)] = []
    private weak var node: SCNNode?
    private var last: Float = 0
    public init(node: SCNNode) {
        self.node = node
        node.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] {
                var base = SIMD3<Float>(1, 1, 1)
                if let c = m.multiply.contents as? AQColor {
                    var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
                    #if os(macOS)
                    (c.usingColorSpace(.deviceRGB) ?? c).getRed(&r, green: &g, blue: &b, alpha: &a)
                    #else
                    c.getRed(&r, green: &g, blue: &b, alpha: &a)
                    #endif
                    base = SIMD3(Float(r), Float(g), Float(b))
                }
                mats.append((m, base))
            }
        }
    }
    /// The look of the murk (round 4, first pass: dimming all the way to black left a black silhouette in front
    /// of the lit plants and the film, darker than anything else at the back). The fish dims to about a third
    /// (with the medium's haze in front of it, about the tone of the back of the tank), and only the last part
    /// of the way, when it is already that dim, does it thin out.
    public static var darkest: Float = 0.32
    public func set(_ murk: Float) {
        guard abs(murk - last) > 0.004 || (murk == 0 && last != 0) || (murk == 1 && last != 1) else { return }
        last = murk
        func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        let k = 1 - (1 - Self.darkest) * ss(0, 0.7, murk)
        for (m, b) in mats { m.multiply.contents = AQColor.aq(Double(b.x * k), Double(b.y * k), Double(b.z * k)) }
        node?.opacity = CGFloat(1 - ss(0.62, 1, murk))
    }
}

/// The population manager (an AquariumAnimals component with no geometry, added after the fish).
public final class AquariumPopulation: AquariumAnimals {
    public let node = SCNNode()
    public let community: AquariumCommunity
    private struct Group {
        let member: AquariumCommunity.Member
        let fish: AquariumVisitorGroup
        var want: Int
        var wantLeft: Float
    }
    private var groups: [Group] = []
    private weak var scene: AquariumScene?
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var tick: Double = -1
    private var nextEvent: Float = 0
    private var quietUntil: Double = 0
    private var started = false
    private var seenDisturb: Double = -1
    /// Look development: a log line per event (AQ_POP_LOG=1 prints them).
    public private(set) var log: [String] = []
    /// No arrivals for this long after a sleeve lands (or anything disturbs the tank).
    public var quietAfterLanding: Double = 14
    /// Look development: AQ_POP_FAST=k divides every dwell and the gap between events by k (to film the traffic).
    private let fast: Float = Float(ProcessInfo.processInfo.environment["AQ_POP_FAST"] ?? "") ?? 1

    public init(scene: AquariumScene, community: AquariumCommunity, label: String = "fish.population") {
        self.scene = scene
        self.community = community
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        node.name = label
    }

    /// Register a component under a member of the community (AquariumCast does this).
    public func add(_ fish: AquariumVisitorGroup, as member: AquariumCommunity.Member) {
        groups.append(Group(member: member, fish: fish, want: 0, wantLeft: 0))
    }

    public func inView(_ g: Int) -> Int {
        let f = groups[g].fish
        return (0..<f.visitorCount).filter { let s = f.visitState($0); return s == .present || s == .arriving }.count
    }
    /// How many of each species are in view now (look development).
    public var summary: String {
        groups.indices.map { "\(groups[$0].member.species) \(inView($0))/\(groups[$0].fish.visitorCount)" }.joined(separator: ", ")
    }

    /// A new wanted number in view for group g: a whole member is in or out (by its presence); a school picks
    /// any number in its range, nearer the middle.
    private func rollWant(_ g: Int, start: Bool) -> Int {
        let m = groups[g].member
        let hi = min(m.inView.upperBound, groups[g].fish.visitorCount)
        let lo = min(m.inView.lowerBound, hi)
        if m.whole { return rng.unit() < (start ? max(m.presence, 0.8) : m.presence) ? hi : lo }
        let mid = Float(lo + hi) * 0.5, half = Float(hi - lo) * 0.5
        return max(lo, min(hi, Int((mid + half * (rng.unit() * 2 - 1)).rounded())))
    }

    private func reset() {
        rng = baseRandom
        tick = -1; nextEvent = rng.range(14, 26); quietUntil = 0; seenDisturb = -1; log.removeAll()
        for g in groups.indices {
            let m = groups[g].member
            // the starting line-up: residents and most species in view, the rest out at the back
            groups[g].want = rollWant(g, start: true)
            groups[g].wantLeft = rng.range(m.dwell.lowerBound, m.dwell.upperBound) * (0.4 + 0.6 * rng.unit())
            let f = groups[g].fish
            for i in groups[g].want..<max(groups[g].want, f.visitorCount) { f.setAway(i) }
        }
        // never empty, never crowded at the start either
        balanceStart()
    }

    private func balanceStart() {
        var w = weightInView()
        for g in groups.indices.reversed() where w > community.maxWeight {
            let f = groups[g].fish
            while groups[g].want > groups[g].member.inView.lowerBound && w > community.maxWeight {
                let k = groups[g].member.whole ? groups[g].want - groups[g].member.inView.lowerBound : 1
                for _ in 0..<k { groups[g].want -= 1; f.setAway(groups[g].want); w -= groups[g].member.weight }
            }
        }
    }

    private func weightInView() -> Float { groups.indices.reduce(0) { $0 + Float(inView($1)) * groups[$1].member.weight } }

    public func update(context: AquariumContext) {
        guard let scene, !groups.isEmpty else { return }
        if !started || context.time + 1e-6 < tick { started = true; reset() }
        // a sleeve landing, a splash: no arrivals for a while (the newest disturbance at or before now)
        for d in context.disturbances where d.time <= context.time && d.time > seenDisturb { seenDisturb = d.time; quietUntil = max(quietUntil, d.time + quietAfterLanding) }
        if scene.movingObstacles.contains(where: { $0.falling }) { quietUntil = max(quietUntil, context.time + quietAfterLanding) }
        if scene.net != nil { quietUntil = max(quietUntil, context.time + quietAfterLanding) }
        while tick + 1 <= context.time + 1e-6 {
            tick += 1
            step(1, now: tick, netIn: scene.net != nil)
        }
    }

    private func step(_ dt: Float, now: Double, netIn: Bool) {
        for g in groups.indices {
            groups[g].wantLeft -= dt * fast
            if groups[g].wantLeft <= 0 {
                let m = groups[g].member
                groups[g].want = rollWant(g, start: false)
                groups[g].wantLeft = rng.range(m.dwell.lowerBound, m.dwell.upperBound)
            }
        }
        nextEvent -= dt
        guard nextEvent <= 0, !netIn else { return }
        nextEvent = rng.range(6, 16) / fast
        let quiet = now < quietUntil
        let w = weightInView()
        // the member furthest from what it wants moves first (ties broken by the stream)
        var best = -1, bestScore: Float = 0
        for g in groups.indices {
            let d = Float(groups[g].want - inView(g))
            if d == 0 { continue }
            let dw = groups[g].member.weight * (groups[g].member.whole ? abs(d) : 1)
            if d > 0 && (quiet || w + dw > community.maxWeight) { continue }
            if d < 0 && w - dw < community.minWeight { continue }
            let s = abs(d) * groups[g].member.weight.squareRoot() * (0.6 + 0.8 * rng.unit())
            if s > bestScore { bestScore = s; best = g }
        }
        guard best >= 0 else { return }
        let g = best, m = groups[g].member, f = groups[g].fish
        let n = m.whole ? abs(groups[g].want - inView(g))
                        : min(abs(groups[g].want - inView(g)), m.groupSize.lowerBound + Int(rng.unit() * Float(m.groupSize.count)))
        let door = pickDoor(for: m)
        if groups[g].want > inView(g) {
            let away = (0..<f.visitorCount).filter { f.visitState($0) == .away }
            let toward = pickToward(from: door, member: m)
            for (k, i) in away.prefix(n).enumerated() {
                let jitter = SIMD3<Float>(Float(k % 3) * 3 - 3, Float(k / 3) * 2.5, 0)
                f.beginArriving(i, door: door + jitter, toward: toward + jitter * 1.5)
            }
            log.append(String(format: "t=%.0f %@ +%d (in view %d, want %d)", now, m.species, min(n, away.count), inView(g), groups[g].want))
        } else {
            let here = (0..<f.visitorCount).filter { f.visitState($0) == .present }
            // the ones nearest the back go (a school's tail peels off toward the dark)
            for i in here.suffix(n) { f.beginLeaving(i, door: door) }
            log.append(String(format: "t=%.0f %@ -%d (in view %d, want %d)", now, m.species, min(n, here.count), inView(g), groups[g].want))
        }
        if ProcessInfo.processInfo.environment["AQ_POP_LOG"] != nil, let l = log.last { print("population: " + l) }
    }

    /// A point at the back glass the member's fish leave by or come from: in its water, away from the
    /// hardscape (a door inside a stone is no door), toward the sides more than the middle (the album
    /// stands in the middle).
    private func pickDoor(for m: AquariumCommunity.Member) -> SIMD3<Float> {
        guard let scene else { return SIMD3(0, 40, -50) }
        let t = scene.tank
        let band: ClosedRange<Float>
        switch m.species {
        case "angelfish": band = 42...60
        case "gourami": band = 50...66
        case "puffer": band = 16...34
        default: band = 24...54
        }
        var best = SIMD3<Float>(0, (band.lowerBound + band.upperBound) / 2, -t.depth + 5), bestS: Float = -1e9
        for _ in 0..<10 {
            let side: Float = rng.unit() < 0.5 ? -1 : 1
            let x = side * rng.range(12, t.width / 2 - 10)
            let p = SIMD3<Float>(x, rng.range(band.lowerBound, band.upperBound), -t.depth + rng.range(4, 7))
            var s: Float = abs(x) * 0.05
            if let h = scene.hardscape { s += min(12, h.distance(to: p)) }
            if s > bestS { bestS = s; best = p }
        }
        return best
    }

    private func pickToward(from door: SIMD3<Float>, member m: AquariumCommunity.Member) -> SIMD3<Float> {
        guard let scene else { return SIMD3(0, 40, -25) }
        let t = scene.tank
        let x = door.x * rng.range(0.2, 0.7) + rng.range(-12, 12)
        return SIMD3(max(-t.width / 2 + 15, min(t.width / 2 - 15, x)), door.y + rng.range(-5, 5), -t.depth * rng.range(0.35, 0.55))
    }
}
