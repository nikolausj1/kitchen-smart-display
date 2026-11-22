import Foundation
import simd

// How the species see each other. Each fish component publishes its bodies here at the end of its
// update; the others read them when they think (so what they react to is at most one frame old; the
// coupling runs at the frame rate, like the fish and the sleeve already do).
//
// - Tetras part round the angelfish and the puffer (a personal space that grows in front of a moving
//   big fish and round an inflated puffer), and are put to flight by a fish coming at them fast, as when
//   an angelfish chases them off its patch.
// - The angelfish keep clear of the puffer and, when calm, now and then posture to each other or chase a
//   tetra that loiters in front of them.
// - The puffer watches and follows whatever moves (tetras, the angelfish).

public struct FishBody {
    public var position: SIMD3<Float>
    public var velocity: SIMD3<Float>
    public var forward: SIMD3<Float>
    /// Half the body length plus half its girth for a puffed puffer (cm).
    public var radius: Float
    /// 0 going about its business ... 1 coming at others (a chase, an inflated puffer).
    public var threat: Float
    /// Motion 3: the body's half height and half width (cm, fins in the side view included in the height), for the solid
    /// body smaller fish are kept out of (`FishSociety.resolveBodies`); 0: from the radius (0.36 and 0.2 of it).
    public var halfHeight: Float = 0
    public var halfWidth: Float = 0
    public init(position: SIMD3<Float>, velocity: SIMD3<Float>, forward: SIMD3<Float>, radius: Float, threat: Float,
                halfHeight: Float = 0, halfWidth: Float = 0) {
        self.position = position; self.velocity = velocity; self.forward = forward; self.radius = radius; self.threat = threat
        self.halfHeight = halfHeight; self.halfWidth = halfWidth
    }
}

/// Motion 3: a bigger fish's body as an ellipsoid (centre, unit axes forward and up, and its three half axes in cm), the
/// solid a small fish may not swim into. Built once a frame by `FishSociety.bodySolids(longerThan:excluding:)`.
struct FishBodySolid {
    var c: SIMD3<Float>
    var f: SIMD3<Float>
    var u: SIMD3<Float>
    var s: SIMD3<Float>
    var axes: SIMD3<Float>      // half length, half height, half width
    var bound: Float            // largest half axis (a quick sphere test first)
}

public final class FishSociety {
    public var tetras: [FishBody] = []
    /// Round 4: the small community species (rummy-noses, harlequins, barbs, danios ...), keyed by species id, each
    /// school publishing its own list; `community` is all of them (what the eyes glance at).
    public var schools: [String: [FishBody]] = [:]
    public var community: [FishBody] { schools.keys.sorted().flatMap { schools[$0]! } }   // integration: sorted (determinism)
    public var angelfish: [FishBody] = []
    public var puffers: [FishBody] = []
    /// Round 3: the bristlenose pleco (on the glass, a stone or swimming between them) and the pearl gouramis.
    public var plecos: [FishBody] = []
    public var gouramis: [FishBody] = []
    /// Round 3: bodies other fish must never swim through, as capsules (the pleco on the glass: a tetra slipping
    /// between it and the glass was drawn over its belly).
    public var solids: [(a: SIMD3<Float>, b: SIMD3<Float>, r: Float)] = []
    /// Round 3 integration: the bottom crew on the sand (the crayfish), so the fish give it room like a big fish
    /// and its threat display has someone to face. Rewritten by the crayfish every update.
    public var bottom: [FishBody] = []
    /// Overnight (reefheroes): big open-water cruisers others give room to (the reef shark). Rewritten by each one.
    public var cruisers: [FishBody] = []
    /// Round 4: which component has the net's catch this visit ("puffer", "tetra"; nil: not decided). The bigger fish
    /// decide first (they are updated first); reset when the net is gone.
    public var netClaim: String?
    /// Round 4: the food at feeding time (AquariumFood), nil without one.
    public weak var food: AquariumFood?
    /// Round 4 (owner: "nipping another fish ... to show interactivity"): recent nips and snaps (where, when). A fish
    /// next to one bolts, pales (its fear) and hides a while. Each component appends; kept 1.5 s.
    public var nips: [(position: SIMD3<Float>, time: Double)] = []
    /// Round 4: which school has the loose sticker (one carrier in the tank at a time).
    public var stickerClaim: String?
    public func nip(at p: SIMD3<Float>, time: Double) {
        nips.removeAll { $0.time < time - 1.5 }
        nips.append((p, time))
    }
    public init() {}

    /// Put a fish of body radius `radius` that got inside a solid back out; its velocity into it is removed.
    func resolveSolids(_ p: inout SIMD3<Float>, _ v: inout SIMD3<Float>, radius: Float) {
        for s in solids {
            let ab = s.b - s.a
            let t = max(0, min(1, simd_dot(p - s.a, ab) / max(simd_dot(ab, ab), 1e-6)))
            let c = s.a + ab * t
            let d = p - c
            let l = simd_length(d)
            let need = s.r + radius
            guard l < need else { continue }
            let n = l > 1e-4 ? d / l : SIMD3<Float>(0, 0, -1)
            p = c + n * need
            let vn = simd_dot(v, n)
            if vn < 0 { v -= n * vn }
        }
    }

    /// Motion 3 (a small fish vanished into a loach's body and came out behind it): the bodies of every fish in the
    /// society at least `longerThan` cm long, apart from the school `excluding`, as ellipsoids. A school calls this once a
    /// frame and tests its fish against the list (`resolveBody`). The plecos are already `solids`.
    func bodySolids(longerThan minL: Float, excluding id: String) -> [FishBodySolid] {
        var out: [FishBodySolid] = []
        func add(_ list: [FishBody]) {
            for b in list where 2 * b.radius >= minL {
                var f = b.forward
                if simd_length(f) < 1e-4 { f = SIMD3(1, 0, 0) }
                f = simd_normalize(f)
                var u = SIMD3<Float>(0, 1, 0) - f * f.y
                u = simd_length(u) > 1e-3 ? simd_normalize(u) : SIMD3(1, 0, 0)
                let sd = simd_cross(f, u)
                let hl = 0.92 * b.radius
                let hh = b.halfHeight > 0 ? b.halfHeight : 0.36 * b.radius
                let hw = b.halfWidth > 0 ? b.halfWidth : 0.2 * b.radius
                out.append(FishBodySolid(c: b.position, f: f, u: u, s: sd, axes: SIMD3(hl, hh, hw), bound: max(hl, hh)))
            }
        }
        add(angelfish); add(puffers); add(gouramis); add(cruisers)
        if id != "tetra" { add(tetras) }
        for k in schools.keys.sorted() where k != id { add(schools[k]!) }
        return out
    }

    /// Put a fish of radius `r` (its own half height, about) that got inside one of `solids` back out onto the
    /// surface, along the ellipsoid's own scaling (cheap, no iteration), and take away its speed into the body.
    @inline(__always)
    static func resolveBody(_ p: inout SIMD3<Float>, _ v: inout SIMD3<Float>, r: Float, solids: [FishBodySolid]) -> Float {
        var moved: Float = 0
        for b in solids {
            let d = p - b.c
            let reach = b.bound + r
            if simd_dot(d, d) >= reach * reach { continue }
            let a = b.axes + SIMD3(repeating: r)
            let q = SIMD3(simd_dot(d, b.f) / a.x, simd_dot(d, b.u) / a.y, simd_dot(d, b.s) / a.z)
            let k2 = simd_dot(q, q)
            guard k2 < 1 else { continue }
            let k = max(sqrt(k2), 0.05)
            // out along the scaled radius (the side nearer the flank wins, as the half width is the smallest axis)
            var qn = q / k
            if k2 < 0.0025 { qn = SIMD3(0, 0, 1) }
            let np = b.c + b.f * (qn.x * a.x) + b.u * (qn.y * a.y) + b.s * (qn.z * a.z)
            let push = np - p
            moved += simd_length(push)
            p = np
            let pl = simd_length(push)
            if pl > 1e-5 { let n = push / pl; let vn = simd_dot(v, n); if vn < 0 { v -= n * vn } }
        }
        return moved
    }

    /// The big fish others give room to.
    var big: [FishBody] { angelfish + puffers + plecos + gouramis + bottom + cruisers + bigSchools() }   // round 4: the discus is big
    /// Round 4: the big fish as a school of `id` sees them (the discus does not shy from its own group).
    func big(excluding id: String) -> [FishBody] { angelfish + puffers + plecos + gouramis + bottom + cruisers + bigSchools(excluding: id) }
    /// Overnight (brightfish): the schools of big discs (the discus, the silver dollars), which the other fish treat as
    /// big fish rather than as a school to mingle with or chase.
    public static let bigSchoolIDs = ["discus", "silverdollar"]
    func bigSchools(excluding id: String? = nil) -> [FishBody] { Self.bigSchoolIDs.filter { $0 != id }.flatMap { schools[$0] ?? [] } }

    /// Round 3: territories. At 1.8x two 23 cm angelfish and a 36 cm puffer placed at random in a 144 x 81 cm
    /// picture overlap on screen about 45 percent of the time, so the big fish split the picture: the pair owns
    /// one half (and the upper water), the puffer the other (and the lower water). The halves swap every few
    /// minutes (the puffer goes along the bottom while the pair cross above it). A pure function of scene time.
    public static func angelSide(at t: Double) -> Float {
        let period = 330.0
        return (sin(2 * Double.pi * (t / period) + 0.7) >= 0 ? -1 : 1) * artFlip
    }
    /// Round 3: +1, or -1 when the album stands in the puffer's half (its lower water would be all cover art): the
    /// halves swap so the puffer lives on the side clear of it. Set by AquariumPuffer from the resting sleeves (a
    /// function of the scene state, so deterministic); reset when a scene is built.
    public static var artFlip: Float = 1

    /// Width (cm on the TV) of resting cover art over the lower water (y 8 to 40 cm) in each half: (left, right).
    public static func lowArtWidth(_ obstacles: [AquariumMovingObstacle]) -> (left: Float, right: Float) {
        var l: Float = 0, r: Float = 0
        for o in obstacles where !o.falling {
            guard let rc = artRect(o) else { continue }
            guard rc.lo.y < 40 - 40.5, rc.hi.y > 8 - 40.5 else { continue }
            l += max(0, min(rc.hi.x, 0) - max(rc.lo.x, -72))
            r += max(0, min(rc.hi.x, 72) - max(rc.lo.x, 0))
        }
        return (l, r)
    }
    /// How far a point is into the pair's half of the picture (cm, negative: in the puffer's half).
    public static func intoAngelHalf(_ x: Float, at t: Double) -> Float { x * angelSide(at: t) }

    /// Round 3, the album rule: the cover art is the focus of the show, so no large fish hovers across its face. If a
    /// fish at p (body radius r on screen) is in front of a resting sleeve's art and its screen disc reaches into the
    /// art's screen rectangle (the sleeve's real box, its eight corners projected, whatever its lean and yaw), this is
    /// the way out (true cm in x and y, the shortest of left, right or over the top) plus the depth of the overlap; nil
    /// when it is clear (or behind the sleeve, or the sleeve lies flat).
    /// The screen rectangle (true cm of front glass, y from the middle) of a sleeve's box, and whether its art faces
    /// the room (nil: lying flat).
    public static func artRect(_ o: AquariumMovingObstacle) -> (lo: SIMD2<Float>, hi: SIMD2<Float>, n: SIMD3<Float>)? {
        var n = o.orientation.act(SIMD3<Float>(0, 0, 1))
        if n.z < 0 { n = -n }
        guard n.z > 0.3 else { return nil }
        var lo = SIMD2<Float>(repeating: 1e4), hi = SIMD2<Float>(repeating: -1e4)
        for k in 0..<8 {
            let c = SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * o.half
            let sp = screen(o.center + o.orientation.act(c))
            lo = simd_min(lo, sp); hi = simd_max(hi, sp)
        }
        return (lo, hi, n)
    }

    /// Round 4 (Justin 2026-11-12: "Don't be afraid to allow fish or layout to be in front of the album. Looks more
    /// real if its not perfect every time"): the album rule is a soft preference. A big fish may cross, pause and
    /// linger in front of the cover; it is only moved off when it has been free to linger for a while, so it never parks
    /// over the art for most of a song. True while fish `salt` may stay where it is (about 70 percent of each 70 to 110 s
    /// cycle, its own phase); `artRuleStrict` restores the round 3 rule.
    public static var artRuleStrict = false
    public static func mayLinger(_ t: Double, salt: Int) -> Bool {
        if artRuleStrict { return false }
        let period = 70 + Double((salt * 37) % 40)
        let ph = (t / period + Double(salt) * 0.37).truncatingRemainder(dividingBy: 1)
        return ph < 0.7
    }

    public static func artExit(_ p: SIMD3<Float>, radius r: Float, obstacles: [AquariumMovingObstacle], margin: Float = 3,
                               ceiling: Float = 1e4, halfWidth: Float = 1e4, includeBehind: Bool = false) -> (dir: SIMD3<Float>, depth: Float)? {
        let q = screen(p)
        var best: (SIMD3<Float>, Float)?
        for o in obstacles where !o.falling {
            var n = o.orientation.act(SIMD3<Float>(0, 0, 1))
            if n.z < 0 { n = -n }
            guard n.z > 0.3 else { continue }                       // lying flat: no art to the room
            guard includeBehind || simd_dot(p - o.center, n) > -2 else { continue }   // behind it: hidden, not in the way
            var lo = SIMD2<Float>(repeating: 1e4), hi = SIMD2<Float>(repeating: -1e4)
            for k in 0..<8 {
                let c = SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * o.half
                let sp = screen(o.center + o.orientation.act(c))
                lo = simd_min(lo, sp); hi = simd_max(hi, sp)
            }
            let R = r + margin
            guard q.x > lo.x - R && q.x < hi.x + R && q.y > lo.y - R && q.y < hi.y + R else { continue }
            var left = q.x - (lo.x - R), right = (hi.x + R) - q.x, top = (hi.y + R) - q.y
            // a way out it cannot take (above its water, past a side wall) is not offered
            let kz = 350 / (350 - p.z * 0.75)
            if (hi.y + R) / kz + 40.5 > ceiling { top = 1e4 }
            if (lo.x - R) / kz < -halfWidth { left = 1e4 }
            if (hi.x + R) / kz > halfWidth { right = 1e4 }
            var d = SIMD3<Float>(-1, 0, 0), m = left
            if right < m { d = SIMD3(1, 0, 0); m = right }
            if top < m { d = SIMD3(0, 1, 0); m = top }
            if m > 1e3 { d = SIMD3(left < right ? -1 : 1, 0, 0); m = min(left, right, top, 60) }
            if best == nil || m > best!.1 { best = (d, m) }
        }
        return best.map { (dir: $0.0, depth: $0.1) }
    }

    /// Where a point lands on the TV, in centimetres of front glass (x right, y up from the middle): the fixed
    /// camera 350 cm back on the centre line, depth seen compressed to 0.75 (AquariumScene). Two fish whose
    /// screen discs overlap read as one blob however far apart they are in depth, so the big fish keep their
    /// room in this plane as well as in the tank.
    public static func screen(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let k = 350 / (350 - p.z * 0.75)
        return SIMD2(p.x * k, (p.y - 40.5) * k)
    }

    /// Round 3, the give-way rule: where `a` should head to clear `b`'s screen disc, or nil when the two discs
    /// (`ra`, `rb` true cm, plus `margin`) are apart. The way out is along the screen line between them, turned
    /// toward `prefer` (+1 up, -1 down, 0 either) and away from the side walls; the point is in true cm at a's depth.
    public static func giveWay(_ a: SIMD3<Float>, _ ra: Float, from b: SIMD3<Float>, _ rb: Float, margin: Float,
                               prefer: Float, halfWidth: Float) -> SIMD3<Float>? {
        let d = screen(a) - screen(b)
        let R = ra + rb + margin
        let l = simd_length(d)
        guard l < R else { return nil }
        var dir = l > 1e-3 ? d / l : SIMD2<Float>(a.x >= b.x ? 1 : -1, 0)
        dir.y += prefer * 0.6
        if abs(a.x) > halfWidth - 1.5 * ra && dir.x * a.x > 0 { dir.x = -dir.x * 0.5 }
        dir = simd_normalize(dir + SIMD2(1e-4, 0))
        let k = (350 - a.z * 0.75) / 350
        let gap = (R - l + 4) * k
        return a + SIMD3(dir.x, dir.y, 0) * gap
    }

    /// Screen-plane separation of two big fish, as a push for `a` (true cm in x and y, zero when their discs,
    /// `ra` and `rb` (true cm), plus `margin` do not touch).
    static func screenPush(_ a: SIMD3<Float>, _ ra: Float, from b: SIMD3<Float>, _ rb: Float, margin: Float) -> SIMD3<Float> {
        let d = screen(a) - screen(b)
        let R = ra + rb + margin
        let l = simd_length(d)
        guard l < R else { return .zero }
        let dir = l > 1e-3 ? d / l : SIMD2<Float>(a.x >= b.x ? 1 : -1, 0)
        let w = 1 - l / R
        return SIMD3(dir.x, dir.y, 0) * w
    }
}

extension AquariumScene {
    /// Bend the leaves round a fish (`AquariumPlantPusher`): the plants read the list at their next update.
    func pushPlants(at p: SIMD3<Float>, radius: Float, velocity: SIMD3<Float>) {
        plantPushers.append(AquariumPlantPusher(position: p, radius: radius, velocity: velocity))
    }
}
